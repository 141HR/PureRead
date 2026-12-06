import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../../domain/failures/app_failure.dart';
import 'epub_container_parser.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';

/// Diagnostic counters reported by [EpubIsolateWorker.debugStats].
class EpubWorkerStats {
  const EpubWorkerStats({
    required this.cachedArchiveCount,
    required this.openHandleCount,
    required this.centralDirectoryParses,
    required this.fileOpens,
    required this.entryDecompressions,
  });

  final int cachedArchiveCount;
  final int openHandleCount;
  final int centralDirectoryParses;
  final int fileOpens;
  final int entryDecompressions;
}

/// Reusable long-lived background [Isolate] worker for EPUB container parsing,
/// chapter XHTML extraction, and embedded asset/image reads.
///
/// Caches validated central-directory headers (`ZipDirectory.headers(...,
/// files: false)`), resolved OPF paths, probed inline-image dimensions, bounded
/// inline-image bytes, and pooled [InputFileStream] handles per EPUB path so
/// repeated chapter turns, in-book searches, and image loads decompress only the
/// requested single ZIP entries without re-spawning isolates or full-decoding
/// the archive. Call [dispose] when shutting down to close handles and kill the
/// background isolate cleanly.
class EpubIsolateWorker {
  EpubIsolateWorker({
    this.maxCachedArchives = 8,
    this.maxOpenHandles = 4,
    this.maxCachedImageBytes = 8 * 1024 * 1024,
    this.retainFileHandles = true,
  });

  final int maxCachedArchives;
  final int maxOpenHandles;
  final int maxCachedImageBytes;
  final bool retainFileHandles;

  Isolate? _isolate;
  SendPort? _workerSendPort;
  Future<SendPort>? _startFuture;
  Completer<void>? _exitCompleter;

  ReceivePort? _replyPort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;

  StreamSubscription<Object?>? _replySub;
  StreamSubscription<Object?>? _errorSub;
  StreamSubscription<Object?>? _exitSub;

  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  int _nextRequestId = 1;
  bool _disposed = false;

  bool get isDisposed => _disposed;
  bool get isRunning => _workerSendPort != null && !_disposed;

  /// Parses an EPUB file at [filePath] inside the background worker isolate.
  Future<EpubParsedBook> parseFile(
    String filePath, {
    bool extractCover = true,
  }) {
    return _dispatch<EpubParsedBook>(
      _ParseFileTask(filePath: filePath, extractCover: extractCover),
    );
  }

  /// Extracts text for a single chapter [epubHref] inside the background worker
  /// isolate using cached central-directory headers and direct entry decoding.
  Future<String> readChapterText({
    required String filePath,
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    return _dispatch<String>(
      _ReadChapterTask(
        filePath: filePath,
        epubHref: epubHref,
        stopFragment: stopFragment,
        stopFragments: List<String>.unmodifiable(stopFragments),
        extractImages: extractImages,
      ),
    );
  }

  /// Reads raw bytes for a single archive entry [archivePath] from [filePath]
  /// inside the background worker isolate.
  Future<Uint8List?> readEntryBytes({
    required String filePath,
    required String archivePath,
  }) {
    return _dispatch<Uint8List?>(
      _ReadEntryBytesTask(filePath: filePath, archivePath: archivePath),
    );
  }

  /// Evicts cached central-directory state and closes any pooled file handle
  /// for [filePath].
  Future<void> evictFile(String filePath) async {
    if (_disposed || (_workerSendPort == null && _startFuture == null)) {
      return;
    }
    await _dispatch<void>(_EvictFileTask(filePath: filePath));
  }

  /// Returns current cache and handle statistics from the worker isolate.
  Future<EpubWorkerStats> debugStats() {
    return _dispatch<EpubWorkerStats>(const _StatsTask());
  }

  Future<T> _dispatch<T>(_WorkerTask task) async {
    if (_disposed) {
      throw StateError('EpubIsolateWorker has been disposed');
    }

    final workerPort = await _ensureStarted();
    if (_disposed) {
      throw StateError('EpubIsolateWorker has been disposed');
    }

    final id = _nextRequestId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;

    workerPort.send(_WorkerRequest(id: id, task: task));

    final result = await completer.future;
    return result as T;
  }

  Future<SendPort> _ensureStarted() {
    final existingPort = _workerSendPort;
    if (existingPort != null) {
      return Future<SendPort>.value(existingPort);
    }
    final existingFuture = _startFuture;
    if (existingFuture != null) {
      return existingFuture;
    }

    final startFuture = _spawnWorker();
    _startFuture = startFuture;
    return startFuture;
  }

  Future<SendPort> _spawnWorker() async {
    final replyPort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final exitCompleter = Completer<void>();

    _replyPort = replyPort;
    _errorPort = errorPort;
    _exitPort = exitPort;
    _exitCompleter = exitCompleter;

    final readyCompleter = Completer<SendPort>();

    _replySub = replyPort.listen((Object? message) {
      if (message is SendPort) {
        _workerSendPort = message;
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
        return;
      }
      if (message is _WorkerResponse) {
        final pending = _pending.remove(message.id);
        if (pending == null || pending.isCompleted) return;
        final error = message.error;
        if (error != null) {
          pending.completeError(
            error.toException(),
            StackTrace.fromString(error.stackTrace),
          );
        } else {
          pending.complete(message.value);
        }
      }
    });

    _errorSub = errorPort.listen((Object? err) {
      final failure = FileAccessFailure(
        message: 'EPUB worker isolate error: $err',
        cause: err,
      );
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(failure);
      }
      _failAllPending(failure);
    });

    _exitSub = exitPort.listen((Object? _) {
      if (!exitCompleter.isCompleted) {
        exitCompleter.complete();
      }
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(
          const CancelledFailure(
            message: 'EPUB worker isolate exited during startup',
          ),
        );
      }
      if (!_disposed) {
        _failAllPending(
          const CancelledFailure(
            message: 'EPUB worker isolate exited unexpectedly',
          ),
        );
        unawaited(_resetPorts());
      }
    });

    try {
      final isolate = await Isolate.spawn<_WorkerInit>(
        _workerMain,
        _WorkerInit(
          mainPort: replyPort.sendPort,
          maxCachedArchives: maxCachedArchives,
          maxOpenHandles: maxOpenHandles,
          maxCachedImageBytes: maxCachedImageBytes,
          retainFileHandles: retainFileHandles,
        ),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'PureReadEpubWorker',
      );
      _isolate = isolate;

      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
        await _resetPorts();
        throw StateError('EpubIsolateWorker was disposed during startup');
      }

      return await readyCompleter.future;
    } catch (_) {
      if (!_disposed) {
        await _resetPorts();
      }
      rethrow;
    }
  }

  void _failAllPending(Object error) {
    if (_pending.isEmpty) return;
    final entries = _pending.values.toList(growable: false);
    _pending.clear();
    for (final completer in entries) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  Future<void> _resetPorts() async {
    _workerSendPort = null;
    _startFuture = null;
    _isolate = null;
    _exitCompleter = null;

    await _replySub?.cancel();
    await _errorSub?.cancel();
    await _exitSub?.cancel();
    _replySub = null;
    _errorSub = null;
    _exitSub = null;

    _replyPort?.close();
    _errorPort?.close();
    _exitPort?.close();
    _replyPort = null;
    _errorPort = null;
    _exitPort = null;
  }

  /// Shuts down the background isolate, closes all pooled file handles, and
  /// cancels any pending operations.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    final startFuture = _startFuture;
    if (startFuture != null && _workerSendPort == null) {
      try {
        await startFuture;
      } catch (_) {
        // Startup failed or was cancelled during disposal.
      }
    }

    _failAllPending(
      const CancelledFailure(
        message: 'EpubIsolateWorker disposed before request completed',
      ),
    );

    final workerPort = _workerSendPort;
    final isolate = _isolate;
    final exitCompleter = _exitCompleter;

    if (workerPort != null) {
      workerPort.send(null);
      if (exitCompleter != null && !exitCompleter.isCompleted) {
        try {
          await exitCompleter.future.timeout(const Duration(milliseconds: 250));
        } on TimeoutException {
          isolate?.kill(priority: Isolate.immediate);
        }
      }
    } else {
      isolate?.kill(priority: Isolate.immediate);
    }

    await _resetPorts();
  }
}

Future<void> _workerMain(_WorkerInit init) async {
  final workerPort = ReceivePort();
  final state = _EpubWorkerState(
    maxCachedArchives: init.maxCachedArchives,
    maxOpenHandles: init.maxOpenHandles,
    maxCachedImageBytes: init.maxCachedImageBytes,
    retainFileHandles: init.retainFileHandles,
  );

  init.mainPort.send(workerPort.sendPort);

  try {
    await for (final Object? msg in workerPort) {
      if (msg == null) {
        break;
      }
      if (msg is! _WorkerRequest) {
        continue;
      }

      try {
        final result = state.execute(msg.task);
        init.mainPort.send(_WorkerResponse(id: msg.id, value: result));
      } on AppFailure catch (failure, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError.fromAppFailure(failure, st),
          ),
        );
      } on FileSystemException catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.fileAccess,
              message: e.message,
              filePath: e.path,
              stackTrace: st.toString(),
            ),
          ),
        );
      } on ArchiveException catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.sourceParse,
              message: 'Malformed or corrupted EPUB ZIP archive: ${e.message}',
              step: 'detail',
              cause: e.toString(),
              stackTrace: st.toString(),
            ),
          ),
        );
      } on XmlException catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.sourceParse,
              message: 'Malformed XML in EPUB package: ${e.message}',
              step: 'detail',
              cause: e.toString(),
              stackTrace: st.toString(),
            ),
          ),
        );
      } on FormatException catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.sourceParse,
              message: 'Malformed EPUB archive payload: ${e.message}',
              step: 'detail',
              cause: e.toString(),
              stackTrace: st.toString(),
            ),
          ),
        );
      } on RangeError catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.sourceParse,
              message: 'Truncated or corrupted EPUB ZIP structure: $e',
              step: 'detail',
              cause: e.toString(),
              stackTrace: st.toString(),
            ),
          ),
        );
      } catch (e, st) {
        init.mainPort.send(
          _WorkerResponse(
            id: msg.id,
            error: _WorkerError(
              kind: _WorkerErrorKind.unknown,
              message: e.toString(),
              stackTrace: st.toString(),
            ),
          ),
        );
      }
    }
  } finally {
    state.closeAll();
    workerPort.close();
  }
}

class _EpubWorkerState {
  _EpubWorkerState({
    required int maxCachedArchives,
    required int maxOpenHandles,
    required this.maxCachedImageBytes,
    required this.retainFileHandles,
  })  : maxCachedArchives = maxCachedArchives < 1 ? 1 : maxCachedArchives,
        maxOpenHandles = maxOpenHandles < 1 ? 1 : maxOpenHandles;

  final int maxCachedArchives;
  final int maxOpenHandles;
  final int maxCachedImageBytes;
  final bool retainFileHandles;

  final LinkedHashMap<String, EpubZipArchiveIndex> _archives =
      LinkedHashMap<String, EpubZipArchiveIndex>();
  final LinkedHashMap<String, InputFileStream> _openStreams =
      LinkedHashMap<String, InputFileStream>();

  int _centralDirectoryParses = 0;
  int _fileOpens = 0;
  int _retiredEntryDecompressions = 0;

  Object? execute(_WorkerTask task) {
    switch (task) {
      case _ParseFileTask():
        return _withArchive(
          task.filePath,
          step: 'detail',
          body: (index) {
            final hash = index.cachedFileHash ??=
                EpubPathUtils.computeFastFileHashSync(task.filePath);
            return EpubContainerParser.parseFromZipIndex(
              index,
              fileHash: hash,
              fileSizeBytes: index.fileSize,
              extractCover: task.extractCover,
            );
          },
        );

      case _ReadChapterTask():
        return _withArchive(
          task.filePath,
          step: 'content',
          rule: task.epubHref,
          body: (index) => EpubContainerParser.readChapterTextFromZipIndex(
            index,
            epubHref: task.epubHref,
            stopFragment: task.stopFragment,
            stopFragments: task.stopFragments,
            extractImages: task.extractImages,
          ),
        );

      case _ReadEntryBytesTask():
        _ensureReadableFileSync(task.filePath);
        if (task.archivePath.trim().isEmpty) return null;
        return _withArchive(
          task.filePath,
          step: 'content',
          rule: task.archivePath,
          body: (index) => EpubContainerParser.readEntryBytesFromZipIndex(
            index,
            archivePath: task.archivePath,
          ),
        );

      case _EvictFileTask():
        _evict(_canonicalPathKey(task.filePath));
        return null;

      case _StatsTask():
        var totalDecompressions = _retiredEntryDecompressions;
        for (final archive in _archives.values) {
          totalDecompressions += archive.entryDecompressionCount;
        }
        return EpubWorkerStats(
          cachedArchiveCount: _archives.length,
          openHandleCount: _openStreams.length,
          centralDirectoryParses: _centralDirectoryParses,
          fileOpens: _fileOpens,
          entryDecompressions: totalDecompressions,
        );
    }
  }

  T _withArchive<T>(
    String filePath, {
    required String step,
    String? rule,
    required T Function(EpubZipArchiveIndex index) body,
  }) {
    final cacheKey = _canonicalPathKey(filePath);
    final stat = _ensureReadableFileSync(
      filePath,
      onInvalid: () => _evict(cacheKey),
    );
    final fileSize = stat.size;
    final modifiedMs = stat.modified.millisecondsSinceEpoch;

    var cached = _archives.remove(cacheKey);
    if (cached != null &&
        (cached.fileSize != fileSize || cached.modifiedMs != modifiedMs)) {
      _retiredEntryDecompressions += cached.entryDecompressionCount;
      _closeStream(cacheKey);
      cached = null;
    }

    InputFileStream? stream;
    var ownsTemporaryStream = false;
    try {
      stream = _openStreams.remove(cacheKey);
      if (stream == null) {
        stream = InputFileStream(filePath);
        _fileOpens++;
        if (retainFileHandles) {
          _evictOldestStreamIfNeeded();
          _openStreams[cacheKey] = stream;
        } else {
          ownsTemporaryStream = true;
        }
      } else {
        _openStreams[cacheKey] = stream;
      }

      if (cached == null) {
        cached = EpubZipArchiveIndex.fromStream(
          stream,
          filePath: filePath,
          fileSize: fileSize,
          modifiedMs: modifiedMs,
          maxCachedImageBytes: maxCachedImageBytes,
        );
        _centralDirectoryParses++;
        _evictOldestArchiveIfNeeded();
      }
      _archives[cacheKey] = cached;

      return cached.runWithStream(stream, () => body(cached!));
    } on AppFailure {
      if (cached == null) {
        _evict(cacheKey);
      }
      rethrow;
    } on FileSystemException catch (e, st) {
      _evict(cacheKey);
      throw FileAccessFailure(
        message: 'Failed to read EPUB file: ${e.message}',
        filePath: filePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on ArchiveException catch (e, st) {
      if (cached == null) _evict(cacheKey);
      throw SourceParseFailure(
        message: 'Malformed or corrupted EPUB ZIP archive: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on XmlException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed XML in EPUB package: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed EPUB archive payload: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on RangeError catch (e, st) {
      if (cached == null) _evict(cacheKey);
      throw SourceParseFailure(
        message: 'Truncated or corrupted EPUB ZIP structure: $e',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      if (ownsTemporaryStream) {
        stream?.closeSync();
      }
    }
  }

  FileStat _ensureReadableFileSync(
    String filePath, {
    void Function()? onInvalid,
  }) {
    try {
      final type = FileSystemEntity.typeSync(filePath);
      if (type == FileSystemEntityType.notFound) {
        onInvalid?.call();
        throw FileAccessFailure(
          message: 'EPUB file does not exist: $filePath',
          filePath: filePath,
        );
      }
      if (type == FileSystemEntityType.directory) {
        onInvalid?.call();
        throw FileAccessFailure(
          message: 'Expected an EPUB file but found a directory: $filePath',
          filePath: filePath,
        );
      }
      return File(filePath).statSync();
    } on FileSystemException catch (e, st) {
      onInvalid?.call();
      throw FileAccessFailure(
        message: 'Cannot access EPUB file: ${e.message}',
        filePath: filePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    }
  }

  void _evictOldestArchiveIfNeeded() {
    while (_archives.length >= maxCachedArchives && _archives.isNotEmpty) {
      final oldestKey = _archives.keys.first;
      _evict(oldestKey);
    }
  }

  void _evictOldestStreamIfNeeded() {
    while (_openStreams.length >= maxOpenHandles && _openStreams.isNotEmpty) {
      final oldestKey = _openStreams.keys.first;
      _closeStream(oldestKey);
    }
  }

  void _evict(String cacheKey) {
    final removed = _archives.remove(cacheKey);
    if (removed != null) {
      _retiredEntryDecompressions += removed.entryDecompressionCount;
    }
    _closeStream(cacheKey);
  }

  void _closeStream(String cacheKey) {
    final stream = _openStreams.remove(cacheKey);
    if (stream != null) {
      try {
        stream.closeSync();
      } catch (_) {
        // Best-effort handle cleanup.
      }
    }
  }

  void closeAll() {
    for (final archive in _archives.values) {
      _retiredEntryDecompressions += archive.entryDecompressionCount;
    }
    _archives.clear();
    final streams = _openStreams.values.toList(growable: false);
    _openStreams.clear();
    for (final stream in streams) {
      try {
        stream.closeSync();
      } catch (_) {
        // Best-effort handle cleanup on isolate shutdown.
      }
    }
  }

  static String _canonicalPathKey(String filePath) {
    final normalized = p.normalize(File(filePath).absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}

final class _WorkerInit {
  const _WorkerInit({
    required this.mainPort,
    required this.maxCachedArchives,
    required this.maxOpenHandles,
    required this.maxCachedImageBytes,
    required this.retainFileHandles,
  });

  final SendPort mainPort;
  final int maxCachedArchives;
  final int maxOpenHandles;
  final int maxCachedImageBytes;
  final bool retainFileHandles;
}

sealed class _WorkerTask {
  const _WorkerTask();
}

final class _ParseFileTask extends _WorkerTask {
  const _ParseFileTask({
    required this.filePath,
    required this.extractCover,
  });

  final String filePath;
  final bool extractCover;
}

final class _ReadChapterTask extends _WorkerTask {
  const _ReadChapterTask({
    required this.filePath,
    required this.epubHref,
    required this.stopFragment,
    required this.stopFragments,
    required this.extractImages,
  });

  final String filePath;
  final String epubHref;
  final String? stopFragment;
  final List<String> stopFragments;
  final bool extractImages;
}

final class _ReadEntryBytesTask extends _WorkerTask {
  const _ReadEntryBytesTask({
    required this.filePath,
    required this.archivePath,
  });

  final String filePath;
  final String archivePath;
}

final class _EvictFileTask extends _WorkerTask {
  const _EvictFileTask({required this.filePath});

  final String filePath;
}

final class _StatsTask extends _WorkerTask {
  const _StatsTask();
}

final class _WorkerRequest {
  const _WorkerRequest({
    required this.id,
    required this.task,
  });

  final int id;
  final _WorkerTask task;
}

final class _WorkerResponse {
  const _WorkerResponse({
    required this.id,
    this.value,
    this.error,
  });

  final int id;
  final Object? value;
  final _WorkerError? error;
}

enum _WorkerErrorKind { fileAccess, sourceParse, cancelled, unknown }

final class _WorkerError {
  const _WorkerError({
    required this.kind,
    required this.message,
    this.filePath,
    this.step,
    this.rule,
    this.sourceId,
    this.cause,
    required this.stackTrace,
  });

  factory _WorkerError.fromAppFailure(AppFailure failure, StackTrace st) {
    return switch (failure) {
      FileAccessFailure() => _WorkerError(
          kind: _WorkerErrorKind.fileAccess,
          message: failure.message,
          filePath: failure.filePath,
          cause: failure.cause?.toString(),
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      SourceParseFailure() => _WorkerError(
          kind: _WorkerErrorKind.sourceParse,
          message: failure.message,
          step: failure.step,
          rule: failure.rule,
          sourceId: failure.sourceId,
          cause: failure.cause?.toString(),
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      CancelledFailure() => _WorkerError(
          kind: _WorkerErrorKind.cancelled,
          message: failure.message,
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      _ => _WorkerError(
          kind: _WorkerErrorKind.unknown,
          message: failure.message,
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
    };
  }

  final _WorkerErrorKind kind;
  final String message;
  final String? filePath;
  final String? step;
  final String? rule;
  final String? sourceId;
  final String? cause;
  final String stackTrace;

  Object toException() {
    final st = StackTrace.fromString(stackTrace);
    return switch (kind) {
      _WorkerErrorKind.fileAccess => FileAccessFailure(
          message: message,
          filePath: filePath,
          cause: cause,
          stackTrace: st,
        ),
      _WorkerErrorKind.sourceParse => SourceParseFailure(
          message: message,
          step: step ?? 'detail',
          rule: rule,
          sourceId: sourceId,
          cause: cause,
          stackTrace: st,
        ),
      _WorkerErrorKind.cancelled => CancelledFailure(
          message: message,
          stackTrace: st,
        ),
      _WorkerErrorKind.unknown => StateError(message),
    };
  }
}
