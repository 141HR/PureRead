import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../../../domain/failures/app_failure.dart';
import 'epub_archive_guard.dart';
import 'epub_container_parser.dart';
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

/// Package-internal background isolate entrypoint for [EpubIsolateWorker].
Future<void> epubWorkerMain(EpubWorkerInit init) async {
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
      if (msg is! EpubWorkerRequest) {
        continue;
      }

      try {
        final result = state.execute(msg.task);
        init.mainPort.send(EpubWorkerResponse(id: msg.id, value: result));
      } on AppFailure catch (failure, st) {
        init.mainPort.send(
          EpubWorkerResponse(
            id: msg.id,
            error: EpubWorkerError.fromAppFailure(failure, st),
          ),
        );
      } on FileSystemException catch (e, st) {
        init.mainPort.send(
          EpubWorkerResponse(
            id: msg.id,
            error: EpubWorkerError(
              kind: EpubWorkerErrorKind.fileAccess,
              message: e.message,
              filePath: e.path,
              stackTrace: st.toString(),
            ),
          ),
        );
      } catch (e, st) {
        final mapped = EpubArchiveSecurity.tryMapParseException(
          e,
          st,
          step: 'detail',
        );
        init.mainPort.send(
          EpubWorkerResponse(
            id: msg.id,
            error: mapped != null
                ? EpubWorkerError.fromAppFailure(mapped, st)
                : EpubWorkerError(
                    kind: EpubWorkerErrorKind.unknown,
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
  }) : maxCachedArchives = maxCachedArchives < 1 ? 1 : maxCachedArchives,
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

  Object? execute(EpubWorkerTask task) {
    switch (task) {
      case EpubParseFileTask():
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

      case EpubReadChapterTask():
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

      case EpubReadEntryBytesTask():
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

      case EpubEvictFileTask():
        _evict(_canonicalPathKey(task.filePath));
        return null;

      case EpubStatsTask():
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
    } catch (e, st) {
      final mapped = EpubArchiveSecurity.tryMapParseException(
        e,
        st,
        step: step,
        rule: rule,
      );
      if (mapped != null) {
        if (cached == null && (e is ArchiveException || e is RangeError)) {
          _evict(cacheKey);
        }
        throw mapped;
      }
      rethrow;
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

final class EpubWorkerInit {
  const EpubWorkerInit({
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

sealed class EpubWorkerTask {
  const EpubWorkerTask();
}

final class EpubParseFileTask extends EpubWorkerTask {
  const EpubParseFileTask({
    required this.filePath,
    required this.extractCover,
  });

  final String filePath;
  final bool extractCover;
}

final class EpubReadChapterTask extends EpubWorkerTask {
  const EpubReadChapterTask({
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

final class EpubReadEntryBytesTask extends EpubWorkerTask {
  const EpubReadEntryBytesTask({
    required this.filePath,
    required this.archivePath,
  });

  final String filePath;
  final String archivePath;
}

final class EpubEvictFileTask extends EpubWorkerTask {
  const EpubEvictFileTask({required this.filePath});

  final String filePath;
}

final class EpubStatsTask extends EpubWorkerTask {
  const EpubStatsTask();
}

final class EpubWorkerRequest {
  const EpubWorkerRequest({required this.id, required this.task});

  final int id;
  final EpubWorkerTask task;
}

final class EpubWorkerResponse {
  const EpubWorkerResponse({required this.id, this.value, this.error});

  final int id;
  final Object? value;
  final EpubWorkerError? error;
}

enum EpubWorkerErrorKind { fileAccess, sourceParse, cancelled, unknown }

final class EpubWorkerError {
  const EpubWorkerError({
    required this.kind,
    required this.message,
    this.filePath,
    this.step,
    this.rule,
    this.sourceId,
    this.cause,
    required this.stackTrace,
  });

  factory EpubWorkerError.fromAppFailure(AppFailure failure, StackTrace st) {
    return switch (failure) {
      FileAccessFailure() => EpubWorkerError(
          kind: EpubWorkerErrorKind.fileAccess,
          message: failure.message,
          filePath: failure.filePath,
          cause: failure.cause?.toString(),
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      SourceParseFailure() => EpubWorkerError(
          kind: EpubWorkerErrorKind.sourceParse,
          message: failure.message,
          step: failure.step,
          rule: failure.rule,
          sourceId: failure.sourceId,
          cause: failure.cause?.toString(),
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      CancelledFailure() => EpubWorkerError(
          kind: EpubWorkerErrorKind.cancelled,
          message: failure.message,
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
      _ => EpubWorkerError(
          kind: EpubWorkerErrorKind.unknown,
          message: failure.message,
          stackTrace: (failure.stackTrace ?? st).toString(),
        ),
    };
  }

  final EpubWorkerErrorKind kind;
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
      EpubWorkerErrorKind.fileAccess => FileAccessFailure(
          message: message,
          filePath: filePath,
          cause: cause,
          stackTrace: st,
        ),
      EpubWorkerErrorKind.sourceParse => SourceParseFailure(
          message: message,
          step: step ?? 'detail',
          rule: rule,
          sourceId: sourceId,
          cause: cause,
          stackTrace: st,
        ),
      EpubWorkerErrorKind.cancelled => CancelledFailure(
          message: message,
          stackTrace: st,
        ),
      EpubWorkerErrorKind.unknown => StateError(message),
    };
  }
}
