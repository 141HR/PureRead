import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../../../domain/failures/app_failure.dart';
import 'epub_isolate_worker_runtime.dart';
import 'epub_models.dart';

export 'epub_isolate_worker_runtime.dart' show EpubWorkerStats;

/// Reusable long-lived background [Isolate] worker for EPUB container parsing,
/// chapter XHTML extraction, and embedded asset/image reads.
///
/// Caches validated central-directory headers (`ZipDirectory.headers(...,
/// files: false)`), resolved OPF paths, probed inline-image dimensions, bounded
/// inline-image bytes, and pooled `InputFileStream` handles per EPUB path so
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
      EpubParseFileTask(filePath: filePath, extractCover: extractCover),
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
      EpubReadChapterTask(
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
      EpubReadEntryBytesTask(filePath: filePath, archivePath: archivePath),
    );
  }

  /// Evicts cached central-directory state and closes any pooled file handle
  /// for [filePath].
  Future<void> evictFile(String filePath) async {
    if (_disposed || (_workerSendPort == null && _startFuture == null)) {
      return;
    }
    await _dispatch<void>(EpubEvictFileTask(filePath: filePath));
  }

  /// Returns current cache and handle statistics from the worker isolate.
  Future<EpubWorkerStats> debugStats() {
    return _dispatch<EpubWorkerStats>(const EpubStatsTask());
  }

  Future<T> _dispatch<T>(EpubWorkerTask task) async {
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

    workerPort.send(EpubWorkerRequest(id: id, task: task));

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
      if (message is EpubWorkerResponse) {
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
      final isolate = await Isolate.spawn<EpubWorkerInit>(
        epubWorkerMain,
        EpubWorkerInit(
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
