import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';

/// Thrown when a single rule does not finish within its budget. The isolate
/// that was running it has already been killed when this surfaces.
class RegexSandboxTimeout implements Exception {
  const RegexSandboxTimeout(this.completedRules, this.partialText);

  /// Number of rules that completed before the stall.
  final int completedRules;

  /// Text produced by those completed rules.
  final String partialText;

  @override
  String toString() =>
      'RegexSandboxTimeout(completedRules: $completedRules)';
}

/// A regex replacement rule as seen by the sandbox isolate.
class RegexRuleSpec {
  const RegexRuleSpec(this.pattern, this.replacement);

  final String pattern;
  final String replacement;
}

/// Entry point of the sandbox isolate that evaluates user-supplied regexes.
///
/// Protocol (all messages are plain lists so they cross the isolate boundary
/// without touching domain classes):
/// - host -> worker on startup: the [SendPort] to reply on.
/// - worker -> host: its command [SendPort].
/// - host -> worker: `[requestId, text, [[pattern, replacement], ...]]`.
/// - worker -> host: `[requestId, 0, completedRules, text]` after every rule,
///   so the host can watch progress and kill a stalled worker.
Future<void> regexSandboxWorkerMain(SendPort hostPort) async {
  final commands = ReceivePort();
  hostPort.send(commands.sendPort);

  const maxCachedRegexes = 256;
  final cache = <String, RegExp?>{};

  await for (final Object? raw in commands) {
    if (raw is! List || raw.length != 3) continue;
    final requestId = raw[0];
    final text = raw[1];
    final rules = raw[2];
    if (requestId is! int || text is! String || rules is! List) continue;

    var current = text;
    for (var i = 0; i < rules.length; i++) {
      final rule = rules[i];
      if (rule is List && rule.length == 2) {
        final pattern = rule[0];
        final replacement = rule[1];
        if (pattern is String && replacement is String) {
          final regex = _compileCached(cache, pattern, maxCachedRegexes);
          if (regex != null) {
            try {
              current = current.replaceAll(regex, replacement);
            } catch (error, stackTrace) {
              // Skip faulty replacement evaluation so reading never crashes.
              developer.log(
                'Sandboxed replace rule failed: $error',
                name: 'PureRead.ContentSanitizer',
                error: error,
                stackTrace: stackTrace,
              );
            }
          }
        }
      }
      hostPort.send(<Object?>[requestId, 0, i + 1, current]);
    }
  }
}

RegExp? _compileCached(
  Map<String, RegExp?> cache,
  String pattern,
  int maxCachedRegexes,
) {
  // `null` is a cached verdict too (malformed pattern), so probe by key.
  if (cache.containsKey(pattern)) {
    final existing = cache.remove(pattern);
    // Re-insert so eviction below always drops the least recently used entry.
    cache[pattern] = existing;
    return existing;
  }
  RegExp? compiled;
  try {
    compiled = RegExp(pattern, multiLine: true);
  } on FormatException {
    compiled = null;
  }
  if (cache.length >= maxCachedRegexes) {
    cache.remove(cache.keys.first);
  }
  cache[pattern] = compiled;
  return compiled;
}

class _SandboxJob {
  _SandboxJob({
    required String text,
    required this.ruleCount,
    required this.ruleTimeout,
  }) : latestText = text;

  final int ruleCount;
  final Duration ruleTimeout;
  final Completer<({String text, int completedRules})> completer =
      Completer<({String text, int completedRules})>();
  int completedRules = 0;
  String latestText;
  Timer? deadline;
}

/// Host-side handle on the killable regex sandbox isolate.
///
/// A stalled evaluation cannot be interrupted in place (Dart exposes no
/// regex cancellation), so on timeout the whole isolate is killed and
/// restarted for the next request.
class RegexSandbox {
  RegexSandbox({this.spawnTimeout = const Duration(seconds: 5)});

  final Duration spawnTimeout;

  Isolate? _isolate;
  SendPort? _commands;
  ReceivePort? _port;
  StreamSubscription<Object?>? _portSub;
  StreamSubscription<Object?>? _exitSub;
  ReceivePort? _exitPort;
  Future<void>? _starting;
  Timer? _startupTimer;
  Completer<void>? _startupCancel;
  final Map<int, _SandboxJob> _jobs = <int, _SandboxJob>{};
  int _nextRequestId = 1;
  bool _spawnFailed = false;
  bool _disposed = false;

  /// Whether a worker isolate is ready to accept requests.
  bool get isReady => _commands != null;

  /// Whether no worker can ever be started (spawn failure or disposal).
  bool get isUnavailable => _spawnFailed || _disposed;

  /// Starts the worker if needed and resolves once it is ready.
  Future<void> ensureStarted() {
    if (_commands != null) return Future<void>.value();
    if (_disposed || _spawnFailed) {
      return Future<void>.error(
        StateError('RegexSandbox worker isolate is unavailable'),
      );
    }
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  /// Starts the worker in the background, ignoring failures.
  void warmUp() {
    if (_disposed || _spawnFailed || _commands != null) return;
    unawaited(
      ensureStarted().then<void>((_) {}, onError: (Object _) {}),
    );
  }

  /// Evaluates [rules] over [text] in order and returns the result. Each rule
  /// must finish within [ruleTimeout] of the previous progress report.
  Future<({String text, int completedRules})> run(
    String text,
    List<RegexRuleSpec> rules, {
    required Duration ruleTimeout,
  }) {
    final commands = _commands;
    if (_disposed || commands == null) {
      return Future<({String text, int completedRules})>.error(
        StateError('RegexSandbox worker isolate is not started'),
      );
    }
    final job = _SandboxJob(
      text: text,
      ruleCount: rules.length,
      ruleTimeout: ruleTimeout,
    );
    final id = _nextRequestId++;
    _jobs[id] = job;
    _armDeadline(id, job, ruleTimeout);
    commands.send(<Object?>[
      id,
      text,
      <Object?>[
        for (final rule in rules) <Object?>[rule.pattern, rule.replacement],
      ],
    ]);
    return job.completer.future;
  }

  /// Kills the worker and aborts pending jobs.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _startupTimer?.cancel();
    _startupTimer = null;
    final startupCancel = _startupCancel;
    _startupCancel = null;
    if (startupCancel != null && !startupCancel.isCompleted) {
      startupCancel.complete();
    }
    _abandon('disposed');
  }

  Future<void> _start() async {
    if (_disposed) {
      throw StateError('RegexSandbox worker isolate is unavailable');
    }

    final port = ReceivePort();
    final exitPort = ReceivePort();
    final ready = Completer<SendPort>();
    final aborted = Completer<void>();
    _startupCancel = aborted;

    Isolate? spawned;
    StreamSubscription<Object?>? portSub;
    var timedOut = false;

    void cancelStartupTimer() {
      _startupTimer?.cancel();
      _startupTimer = null;
    }

    _startupTimer?.cancel();
    _startupTimer = Timer(spawnTimeout, () {
      timedOut = true;
      if (!aborted.isCompleted) {
        aborted.complete();
      }
    });

    Future<T> awaitOrAbort<T>(Future<T> future) {
      final completer = Completer<T>();
      unawaited(
        future.then<void>(
          (value) {
            if (!completer.isCompleted) {
              completer.complete(value);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          },
        ),
      );
      unawaited(
        aborted.future.then<void>((_) {
          if (!completer.isCompleted) {
            completer.completeError(
              timedOut
                  ? TimeoutException(
                      'RegexSandbox startup timed out',
                      spawnTimeout,
                    )
                  : StateError('RegexSandbox aborted: disposed'),
            );
          }
        }),
      );
      return completer.future;
    }

    try {
      final spawnFuture = Isolate.spawn(
        regexSandboxWorkerMain,
        port.sendPort,
        debugName: 'pureread.content-sanitizer',
        onExit: exitPort.sendPort,
      );
      unawaited(
        spawnFuture.then(
          (isolate) {
            if (_disposed || timedOut) {
              isolate.kill(priority: Isolate.immediate);
            }
          },
          onError: (Object _) {},
        ),
      );

      final isolate = await awaitOrAbort(spawnFuture);
      spawned = isolate;
      if (_disposed || timedOut) {
        throw timedOut
            ? TimeoutException('RegexSandbox startup timed out', spawnTimeout)
            : StateError('RegexSandbox aborted: disposed');
      }

      portSub = port.listen(
        (Object? message) {
          if (!ready.isCompleted) {
            if (message is SendPort) ready.complete(message);
            return;
          }
          _onProgress(message);
        },
        onError: (Object error, StackTrace stackTrace) {
          developer.log(
            'Regex sandbox port error',
            name: 'PureRead.ContentSanitizer',
            error: error,
            stackTrace: stackTrace,
          );
        },
      );
      final commands = await awaitOrAbort(ready.future);
      if (_disposed || timedOut) {
        throw timedOut
            ? TimeoutException('RegexSandbox startup timed out', spawnTimeout)
            : StateError('RegexSandbox aborted: disposed');
      }

      cancelStartupTimer();
      _isolate = isolate;
      _commands = commands;
      _port = port;
      _portSub = portSub;
      _exitPort = exitPort;
      _exitSub = exitPort.listen((_) => _onWorkerExit(isolate));
    } catch (error, stackTrace) {
      cancelStartupTimer();
      if (!_disposed) {
        _spawnFailed = true;
        developer.log(
          'Failed to start the regex sandbox isolate; user regexes will be '
          'screened and run inline instead',
          name: 'PureRead.ContentSanitizer',
          error: error,
          stackTrace: stackTrace,
        );
      }
      unawaited(portSub?.cancel());
      port.close();
      exitPort.close();
      spawned?.kill(priority: Isolate.immediate);
      rethrow;
    } finally {
      cancelStartupTimer();
      if (identical(_startupCancel, aborted)) {
        _startupCancel = null;
      }
    }
  }

  void _armDeadline(int id, _SandboxJob job, Duration ruleTimeout) {
    job.deadline?.cancel();
    job.deadline = Timer(ruleTimeout, () {
      if (!_jobs.containsKey(id)) return;
      _jobs.remove(id);
      // The isolate is stuck inside the rule at index `completedRules`; it
      // cannot be interrupted, so drop it and let the next request respawn.
      _abandon('rule timeout');
      job.completer.completeError(
        RegexSandboxTimeout(job.completedRules, job.latestText),
      );
    });
  }

  void _onProgress(Object? raw) {
    if (raw is! List || raw.length != 4) return;
    final id = raw[0];
    if (id is! int) return;
    final job = _jobs[id];
    if (job == null) return; // Late report from an abandoned request.
    final completed = raw[2];
    final text = raw[3];
    if (completed is! int || text is! String) return;
    job.completedRules = completed;
    job.latestText = text;
    if (completed >= job.ruleCount) {
      job.deadline?.cancel();
      _jobs.remove(id);
      job.completer.complete((text: text, completedRules: completed));
      return;
    }
    // The next rule gets a fresh budget measured from this progress report.
    _armDeadline(id, job, job.ruleTimeout);
  }

  void _onWorkerExit(Isolate isolate) {
    if (identical(_isolate, isolate)) {
      _abandon('worker exited unexpectedly');
    }
  }

  void _abandon(String reason) {
    final isolate = _isolate;
    _isolate = null;
    _commands = null;
    unawaited(_portSub?.cancel());
    _portSub = null;
    _port?.close();
    _port = null;
    unawaited(_exitSub?.cancel());
    _exitSub = null;
    _exitPort?.close();
    _exitPort = null;
    isolate?.kill(priority: Isolate.immediate);

    final pending = List<_SandboxJob>.of(_jobs.values);
    _jobs.clear();
    for (final job in pending) {
      job.deadline?.cancel();
      job.completer.completeError(
        StateError('RegexSandbox aborted: $reason'),
      );
    }
  }
}
