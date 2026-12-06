import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:qjs/qjs.dart' as qjs;

import '../../domain/domain.dart';
import '../../shared/text/chinese_t2s_converter.dart';
import 'js_crypto_helpers.dart';

typedef HostSyncCallback = JsHostSyncCallback;
typedef HostAsyncCallback = JsHostAsyncCallback;

/// Top-level [JsRuntimeFactory] producing a hardened [QjsSandboxRuntime].
JsRuntime createQjsSandboxRuntime({
  int memoryLimitBytes = kDefaultJsMemoryLimitBytes, int maxStackSizeBytes = kDefaultJsMaxStackSizeBytes,
  bool enableEval = false, bool es6Proxy = false, String? sourceId,
  Map<String, JsHostSyncCallback> syncHostFunctions = const {}, Map<String, JsHostAsyncCallback> asyncHostFunctions = const {},
}) => QjsSandboxRuntime(
  memoryLimitBytes: memoryLimitBytes, maxStackSizeBytes: maxStackSizeBytes, enableEval: enableEval,
  es6Proxy: es6Proxy, sourceId: sourceId, syncHostFunctions: syncHostFunctions, asyncHostFunctions: asyncHostFunctions,
);

/// Sandboxed QuickJS runtime implementation backed by `package:qjs` (QuickJS-NG
/// via Dart Native Assets + `dart:ffi`).
///
/// Enforces:
/// - [JSRuntimeConfig.hardened] defaults (`enableEval: false`,
///   `es6Proxy: false`, 64 MiB heap, 512 KiB stack)
/// - Native C deadline interruption (`JS_SetInterruptHandler` via `setDeadline`)
/// - Async host Promise bridging (`JSPromise.fromAsyncFunction`) with host-side
///   [Timer] + [qjs.JSInterruptHandle.requestInterrupt] guard
/// - Cooperative [CancellationToken] via [qjs.JSInterruptHandle.requestInterrupt]
/// - Built-in pure-Dart RFC1321 MD5 (`host.md5`, `host.md5Encode16`),
///   FIPS-180-4 SHA-1/SHA-256/SHA-512 & RFC 2104 HMAC (`host.digestHex`,
///   `host.digestBase64`, `host.hmacHex`, `host.hmacBase64`), Base64/Hex
///   (`host.base64Encode`, `host.base64Decode`, `host.hexEncode`, global
///   `btoa`/`atob`), and FIPS-197 AES / FIPS-46 DES symmetric crypto
///   (`host.aesEncodeBase64`, `host.aesDecodeBase64`, `host.symmetricCrypto`)
///   helpers
class QjsSandboxRuntime implements ManagedJsRuntime {
  static const int defaultMemoryLimitBytes = kDefaultJsMemoryLimitBytes;
  static const int defaultMaxStackSizeBytes = kDefaultJsMaxStackSizeBytes;

  /// Host-side log caps preventing scripts from growing the Dart heap without
  /// bound through `console.*` / `host.log`.
  static const int maxLogEntries = 500;
  static const int maxLogChars = 128 * 1024;

  static const Set<String> _protectedGlobals = <String>{
    'JSON',
    'console',
    'btoa',
    'atob',
    'host',
  };

  final int memoryLimitBytes;
  final int maxStackSizeBytes;
  final bool enableEval;
  final bool es6Proxy;
  final Map<String, HostSyncCallback> _syncHostFunctions;
  final Map<String, HostAsyncCallback> _asyncHostFunctions;
  final String? sourceId;

  qjs.JSRuntime? _rt;
  qjs.JSFunction? _nativeStringify;
  qjs.JSValue? _nativeJsonValue;
  qjs.JSValue? _consoleObjValue;
  qjs.JSValue? _hostObjValue;
  qjs.JSValue? _btoaValue;
  qjs.JSValue? _atobValue;
  qjs.JSFunction? _reflectDeleteProperty;
  _LogBuffer? _activeLogs;
  int _runtimeGeneration = 0;
  void Function()? _abortActiveEvalOnDispose;
  Future<void>? _evaluateLock;
  bool _disposed = false;

  QjsSandboxRuntime({
    this.memoryLimitBytes = defaultMemoryLimitBytes,
    this.maxStackSizeBytes = defaultMaxStackSizeBytes,
    this.enableEval = false,
    this.es6Proxy = false,
    this.sourceId,
    Map<String, HostSyncCallback> syncHostFunctions = const {},
    Map<String, HostAsyncCallback> asyncHostFunctions = const {},
  }) : _syncHostFunctions = Map.of(syncHostFunctions),
       _asyncHostFunctions = Map.of(asyncHostFunctions);

  /// Monotonically incremented whenever a fresh native QuickJS VM is created.
  @override int get runtimeGeneration => _runtimeGeneration;

  /// Whether a native QuickJS VM is currently alive and ready for reuse.
  @override bool get isRuntimeActive => !_disposed && _rt != null && !_rt!.isReleased;

  qjs.JSRuntime _ensureRuntime() {
    if (_disposed) {
      throw StateError('QjsSandboxRuntime has already been disposed.');
    }
    if (_rt != null && !_rt!.isReleased) {
      return _rt!;
    }
    final config = (!enableEval && !es6Proxy)
        ? qjs.JSRuntimeConfig.hardened(memoryLimit: memoryLimitBytes, maxStackSize: maxStackSizeBytes)
        : qjs.JSRuntimeConfig(enableEval: enableEval, es6Proxy: es6Proxy, microtaskQueue: false, memoryLimit: memoryLimitBytes, maxStackSize: maxStackSizeBytes);
    final rt = qjs.JSRuntime.create(config);
    _rt = rt;
    _runtimeGeneration++;
    _initializeRuntimeGlobals(rt);
    return rt;
  }

  /// Resets the underlying QuickJS VM (used after an unrecoverable fault or to
  /// drop stale JS state between untrusted scripts).
  @override void resetRuntime() {
    final rt = _rt;
    _rt = null;
    _nativeStringify = null;
    _nativeJsonValue = null;
    _consoleObjValue = null;
    _hostObjValue = null;
    _btoaValue = null;
    _atobValue = null;
    _reflectDeleteProperty = null;
    _activeLogs = null;
    if (rt != null && !rt.isReleased) {
      rt.release();
    }
  }

  void _initializeRuntimeGlobals(qjs.JSRuntime rt) {
    _freezeNativeJson(rt);
    final reflectVal = rt.global['Reflect'];
    if (reflectVal.isObject) {
      _reflectDeleteProperty =
          reflectVal.asObject['deleteProperty'].asFunctionOrNull;
    }
    _installConsole(rt);
    _installCryptoGlobals(rt);
    _installHostNamespace(rt);
  }

  void _restoreRuntimeGlobals(qjs.JSRuntime rt) {
    if (_nativeJsonValue != null) {
      rt.global['JSON'] = _nativeJsonValue!;
    }
    if (_consoleObjValue != null) {
      rt.global['console'] = _consoleObjValue!;
    }
    if (_btoaValue != null) {
      rt.global['btoa'] = _btoaValue!;
    }
    if (_atobValue != null) {
      rt.global['atob'] = _atobValue!;
    }
    if (_hostObjValue != null) {
      rt.global['host'] = _hostObjValue!;
    }
  }

  void _clearGlobalBinding(qjs.JSRuntime rt, String key) {
    if (_protectedGlobals.contains(key)) return;
    final deleteFn = _reflectDeleteProperty;
    if (deleteFn != null) {
      final deleted = deleteFn([
        rt.global.asValue,
        qjs.JSValue.string(rt, key),
      ]);
      if (deleted.isBoolean && deleted.asBoolean) {
        return;
      }
    }
    rt.global[key] = qjs.JSValue.undefined(rt);
  }

  /// Captures the pristine `JSON` namespace and `JSON.stringify` before any
  /// untrusted script executes so overwriting `globalThis.JSON` cannot break
  /// host-side value conversion or later evaluations.
  void _freezeNativeJson(qjs.JSRuntime rt) {
    final jsonValue = rt.global['JSON'];
    if (!jsonValue.isObject) return;
    _nativeJsonValue = jsonValue;
    final stringify = jsonValue.asObject['stringify'].asFunctionOrNull;
    if (stringify != null) {
      _nativeStringify = stringify;
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final previous = _evaluateLock ?? Future<void>.value();
    final release = Completer<void>();
    final lockFuture = release.future;
    _evaluateLock = lockFuture;
    return previous
        .then((_) => action())
        .whenComplete(() {
          if (identical(_evaluateLock, lockFuture)) {
            _evaluateLock = null;
          }
          if (!release.isCompleted) {
            release.complete();
          }
        });
  }

  @override
  Future<JsExecutionResult> evaluate(
    String script, {
    Map<String, Object?> bindings = const {},
    Duration timeout = const Duration(seconds: 5),
    CancellationToken? cancelToken,
  }) {
    return _serialize(
      () => _evaluateExclusive(
        script,
        bindings: bindings,
        timeout: timeout,
        cancelToken: cancelToken,
      ),
    );
  }

  Future<JsExecutionResult> _evaluateExclusive(
    String script, {
    Map<String, Object?> bindings = const {},
    Duration timeout = const Duration(seconds: 5),
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (_disposed) {
      throw StateError('QjsSandboxRuntime has already been disposed.');
    }

    final sw = Stopwatch()..start();
    final logs = _LogBuffer();
    final qjs.JSRuntime rt;
    try {
      rt = _ensureRuntime();
    } on StateError {
      rethrow;
    } catch (e, st) {
      throw JsExecutionFailure(
        message: 'Failed to initialize QuickJS runtime: $e',
        sourceId: sourceId,
        cause: e,
        stackTrace: st,
      );
    }

    final completer = Completer<String>();
    Timer? asyncDeadlineTimer;
    var timedOutByHost = false;
    var cancelledByToken = false;
    var shouldResetRuntime = false;

    void completeErrorOnce(Object err, [StackTrace? st]) {
      if (!completer.isCompleted) {
        completer.completeError(err, st);
      }
    }

    final interruptHandle = rt.interruptHandle;
    void onCancel() {
      cancelledByToken = true;
      shouldResetRuntime = true;
      interruptHandle.requestInterrupt();
      completeErrorOnce(const CancelledFailure());
    }

    _abortActiveEvalOnDispose = () {
      shouldResetRuntime = true;
      interruptHandle.requestInterrupt();
      completeErrorOnce(
        StateError('QjsSandboxRuntime has already been disposed.'),
      );
    };

    cancelToken?.addListener(onCancel);

    _activeLogs = logs;
    _restoreRuntimeGlobals(rt);
    for (final entry in bindings.entries) {
      rt.global[entry.key] = _dartToJs(rt, entry.value);
    }

    rt.onUncaughtError = (Object error) {
      if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
        completeErrorOnce(const CancelledFailure());
        return;
      }
      completeErrorOnce(
        _mapJsObjectError(
          error,
          sourceId: sourceId,
          timedOutByHost: timedOutByHost,
        ),
      );
    };
    rt.onUnhandledRejection = (promise, reason, isHandled) {
      if (!isHandled) {
        if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
          completeErrorOnce(const CancelledFailure());
          return;
        }
        completeErrorOnce(
          _mapJsValueRejection(
            rt,
            reason,
            sourceId: sourceId,
            timedOutByHost: timedOutByHost,
          ),
        );
      }
    };

    try {
      rt.setDeadline(timeout);

      final result = rt.evaluateJavascript(script, sourceUrl: 'plugin.js');

      if (_isPromiseLike(result)) {
        final onResolve = qjs.JSFunction.createFromHostFunction(
          rt,
          (innerRt, _, args) {
            try {
              final out = args.isEmpty ? '' : _jsToString(innerRt, args.first);
              if (!completer.isCompleted) {
                completer.complete(out);
              }
              return qjs.JSValue.undefined(innerRt);
            } on qjs.JSException {
              rethrow;
            } on Object catch (e) {
              throw qjs.JSException(qjs.JSError.create(innerRt, e.toString()));
            }
          },
          name: '__pureReadResolve',
          length: 1,
        );
        final onReject = qjs.JSFunction.createFromHostFunction(
          rt,
          (innerRt, _, args) {
            try {
              if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
                completeErrorOnce(const CancelledFailure());
                return qjs.JSValue.undefined(innerRt);
              }
              final errVal = args.isEmpty
                  ? qjs.JSValue.string(innerRt, 'Unknown JS rejection')
                  : args.first;
              completeErrorOnce(
                _mapJsValueRejection(
                  innerRt,
                  errVal,
                  sourceId: sourceId,
                  timedOutByHost: timedOutByHost,
                ),
              );
              return qjs.JSValue.undefined(innerRt);
            } on qjs.JSException {
              rethrow;
            } on Object catch (e) {
              throw qjs.JSException(qjs.JSError.create(innerRt, e.toString()));
            }
          },
          name: '__pureReadReject',
          length: 1,
        );

        final thenFn = result.asObject['then'].asFunctionUnsafe;
        thenFn([onResolve.asValue, onReject.asValue], result);

        asyncDeadlineTimer = Timer(timeout, () {
          timedOutByHost = true;
          shouldResetRuntime = true;
          interruptHandle.requestInterrupt();
          completeErrorOnce(
            JsExecutionFailure(
              message:
                  'JavaScript async execution exceeded ${timeout.inMilliseconds}ms timeout',
              sourceId: sourceId,
              isTimeout: true,
            ),
          );
        });

        final asyncValue = await completer.future;
        sw.stop();
        return JsExecutionResult(
          value: asyncValue,
          logs: List.unmodifiable(logs.entries),
          elapsedMs: sw.elapsedMilliseconds,
        );
      }

      final syncValue = _jsToString(rt, result);
      sw.stop();
      return JsExecutionResult(
        value: syncValue,
        logs: List.unmodifiable(logs.entries),
        elapsedMs: sw.elapsedMilliseconds,
      );
    } on AppFailure {
      if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
        shouldResetRuntime = true;
      }
      rethrow;
    } on qjs.JSException catch (e, st) {
      if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
        shouldResetRuntime = true;
        throw CancelledFailure(cause: e, stackTrace: st);
      }
      final failure = _mapJsObjectError(
        e,
        sourceId: sourceId,
        timedOutByHost: timedOutByHost,
        stackTrace: st,
      );
      if (failure.isTimeout || failure.message.contains('out of memory')) {
        shouldResetRuntime = true;
      }
      throw failure;
    } on qjs.JSNativeException catch (e, st) {
      shouldResetRuntime = true;
      throw JsExecutionFailure(
        message: 'QuickJS native error: ${e.message}',
        sourceId: sourceId,
        cause: e,
        stackTrace: st,
      );
    } on StateError {
      shouldResetRuntime = true;
      rethrow;
    } catch (e, st) {
      shouldResetRuntime = true;
      if (cancelledByToken || (cancelToken?.isCancelled ?? false)) {
        throw CancelledFailure(cause: e, stackTrace: st);
      }
      throw JsExecutionFailure(
        message: 'QuickJS execution failed: $e',
        sourceId: sourceId,
        cause: e,
        stackTrace: st,
      );
    } finally {
      _abortActiveEvalOnDispose = null;
      asyncDeadlineTimer?.cancel();
      cancelToken?.removeListener(onCancel);
      _activeLogs = null;
      if (shouldResetRuntime) {
        // An interrupted or faulted VM can be left mid-execution; rebuild it
        // before the next script runs.
        resetRuntime();
      } else if (_rt != null && !_rt!.isReleased) {
        final activeRt = _rt!;
        for (final key in bindings.keys) {
          _clearGlobalBinding(activeRt, key);
        }
        _restoreRuntimeGlobals(activeRt);
        activeRt.clearDeadline();
        activeRt.onUncaughtError = null;
        activeRt.onUnhandledRejection = null;
      }
    }
  }

  void _installConsole(qjs.JSRuntime rt) {
    final consoleObj = qjs.JSObject.create(rt);
    for (final level in ['log', 'info', 'warn', 'error', 'debug']) {
      consoleObj[level] = qjs.JSFunction.createFromHostFunction(
        rt,
        (innerRt, _, args) {
          try {
            final text = args.map((a) => _jsToString(innerRt, a)).join(' ');
            _activeLogs?.add(level == 'log' ? text : '[$level] $text');
            return qjs.JSValue.undefined(innerRt);
          } on qjs.JSException {
            rethrow;
          } on Object catch (e) {
            throw qjs.JSException(qjs.JSError.create(innerRt, e.toString()));
          }
        },
        name: level,
      ).asValue;
    }
    _consoleObjValue = consoleObj.asValue;
    rt.global['console'] = _consoleObjValue!;
  }

  void _installCryptoGlobals(qjs.JSRuntime rt) {
    _btoaValue = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final raw = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.base64EncodeString(raw);
      }),
      name: 'btoa',
    ).asValue;
    rt.global['btoa'] = _btoaValue!;

    _atobValue = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final raw = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.base64DecodeString(raw);
      }),
      name: 'atob',
    ).asValue;
    rt.global['atob'] = _atobValue!;
  }

  void _installHostNamespace(qjs.JSRuntime rt) {
    final hostObj = qjs.JSObject.create(rt);

    hostObj['log'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) {
        try {
          final text = args.map((a) => _jsToString(innerRt, a)).join(' ');
          _activeLogs?.add(text);
          return qjs.JSValue.undefined(innerRt);
        } on qjs.JSException {
          rethrow;
        } on Object catch (e) {
          throw qjs.JSException(qjs.JSError.create(innerRt, e.toString()));
        }
      },
      name: 'log',
    ).asValue;

    hostObj['md5'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.md5Hex(input);
      }),
      name: 'md5',
    ).asValue;

    hostObj['md5Encode16'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.md5Hex16(input);
      }),
      name: 'md5Encode16',
    ).asValue;

    hostObj['base64Encode'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.base64EncodeString(input);
      }),
      name: 'base64Encode',
    ).asValue;

    hostObj['base64Decode'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.base64DecodeString(input);
      }),
      name: 'base64Decode',
    ).asValue;

    hostObj['strToBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args[0]);
        final charset = args.length > 1
            ? (_jsToOptionalString(innerRt, args[1]) ?? '').toLowerCase()
            : '';
        if (charset == 'iso-8859-1' || charset == 'latin1') {
          return Uint8List.fromList(latin1.encode(input));
        }
        if (charset == 'gbk' || charset == 'gb2312' || charset == 'gb18030') {
          return Uint8List.fromList(gbk.encode(input));
        }
        return Uint8List.fromList(utf8.encode(input));
      }),
      name: 'strToBytes',
    ).asValue;

    hostObj['bytesToUtf8'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final bytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
        final charset = args.length > 1
            ? (_jsToOptionalString(innerRt, args[1]) ?? '').toLowerCase()
            : '';
        if (charset == 'iso-8859-1' || charset == 'latin1') {
          return latin1.decode(bytes);
        }
        if (charset == 'gbk' || charset == 'gb2312' || charset == 'gb18030') {
          return gbk.decode(bytes);
        }
        return utf8.decode(bytes, allowMalformed: true);
      }),
      name: 'bytesToUtf8',
    ).asValue;

    hostObj['bytesToBase64'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final bytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
        return base64Encode(bytes);
      }),
      name: 'bytesToBase64',
    ).asValue;

    hostObj['gunzipBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final bytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
        return JsCryptoHelpers.unGzipBytes(bytes);
      }),
      name: 'gunzipBytes',
    ).asValue;

    hostObj['gzipBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final bytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
        return JsCryptoHelpers.gzipBytes(bytes);
      }),
      name: 'gzipBytes',
    ).asValue;

    hostObj['digestBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final algo = args.length > 1
            ? (_jsToOptionalString(innerRt, args[1]) ?? '')
            : '';
        return JsCryptoHelpers.digestBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          algo,
        );
      }),
      name: 'digestBytes',
    ).asValue;

    hostObj['hmacBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        final keyArg = args.length > 1 ? _jsToDart(innerRt, args[1]) : null;
        final algo = args.length > 2
            ? (_jsToOptionalString(innerRt, args[2]) ?? '')
            : '';
        if (keyArg == null) {
          throw ArgumentError('HMAC key must not be null or undefined.');
        }
        return JsCryptoHelpers.hmacBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          JsCryptoHelpers.coerceBytes(keyArg, name: 'key'),
          algo,
        );
      }),
      name: 'hmacBytes',
    ).asValue;

    hostObj['t2s'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return ChineseT2SConverter.traditionalToSimplified(input);
      }),
      name: 't2s',
    ).asValue;

    hostObj['s2t'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return ChineseT2SConverter.simplifiedToTraditional(input);
      }),
      name: 's2t',
    ).asValue;

    hostObj['base64DecodeBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.base64DecodeBytes(input);
      }),
      name: 'base64DecodeBytes',
    ).asValue;

    hostObj['hexDecodeBytes'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final input = args.isEmpty ? '' : _jsToString(innerRt, args.first);
        return JsCryptoHelpers.hexDecodeBytes(input);
      }),
      name: 'hexDecodeBytes',
    ).asValue;

    hostObj['hexEncode'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(innerRt, () {
        final dataArg = args.isNotEmpty ? _jsToDart(innerRt, args[0]) : null;
        return JsCryptoHelpers.hexEncodeString(dataArg);
      }),
      name: 'hexEncode',
    ).asValue;

    hostObj['digestHex'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateDigestHost(innerRt, args, outputBase64: false),
      ),
      name: 'digestHex',
    ).asValue;

    hostObj['digestBase64'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateDigestHost(innerRt, args, outputBase64: true),
      ),
      name: 'digestBase64',
    ).asValue;

    hostObj['hmacHex'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateHmacHost(innerRt, args, outputBase64: false),
      ),
      name: 'hmacHex',
    ).asValue;

    hostObj['hmacBase64'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateHmacHost(innerRt, args, outputBase64: true),
      ),
      name: 'hmacBase64',
    ).asValue;

    hostObj['aesEncodeBase64'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateAesHost(innerRt, args, encrypt: true, outputHex: false),
      ),
      name: 'aesEncodeBase64',
    ).asValue;

    hostObj['aesDecodeBase64'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateAesHost(innerRt, args, encrypt: false, outputHex: false),
      ),
      name: 'aesDecodeBase64',
    ).asValue;

    hostObj['aesEncodeHex'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateAesHost(innerRt, args, encrypt: true, outputHex: true),
      ),
      name: 'aesEncodeHex',
    ).asValue;

    hostObj['aesDecodeHex'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) => _runHostCrypto(
        innerRt,
        () => _evaluateAesHost(innerRt, args, encrypt: false, outputHex: true),
      ),
      name: 'aesDecodeHex',
    ).asValue;

    hostObj['symmetricCrypto'] = qjs.JSFunction.createFromHostFunction(
      rt,
      (innerRt, _, args) =>
          _runHostCrypto(innerRt, () => _evaluateSymmetricHost(innerRt, args)),
      name: 'symmetricCrypto',
    ).asValue;

    for (final entry in _syncHostFunctions.entries) {
      hostObj[entry.key] = qjs.JSFunction.createFromHostFunction(
        rt,
        (innerRt, _, args) => _runHostCrypto(innerRt, () {
          final dartArgs = args.map((a) => _jsToDart(innerRt, a)).toList();
          return entry.value(dartArgs);
        }),
        name: entry.key,
      ).asValue;
    }

    for (final entry in _asyncHostFunctions.entries) {
      hostObj[entry.key] = qjs.JSFunction.createFromHostFunction(
        rt,
        (innerRt, _, args) {
          try {
            final dartArgs = args.map((a) => _jsToDart(innerRt, a)).toList();
            return qjs.JSPromise.fromAsyncFunction(innerRt, () async {
              final res = await entry.value(dartArgs);
              if (innerRt.isReleased) {
                throw StateError('JSRuntime released');
              }
              return _dartToJs(innerRt, res);
            });
          } on qjs.JSException {
            rethrow;
          } on Object catch (e) {
            throw qjs.JSException(qjs.JSError.create(innerRt, e.toString()));
          }
        },
        name: entry.key,
      ).asValue;
    }

    hostObj.freeze();
    _hostObjValue = hostObj.asValue;
    rt.global['host'] = _hostObjValue!;
  }

  static qjs.JSValue _runHostCrypto(
    qjs.JSRuntime rt,
    Object? Function() action,
  ) {
    try {
      return _dartToJs(rt, action());
    } on qjs.JSException {
      rethrow;
    } on Object catch (e) {
      throw qjs.JSException(qjs.JSError.create(rt, e.toString()));
    }
  }

  String _evaluateDigestHost(
    qjs.JSRuntime rt,
    List<qjs.JSValue> args, {
    required bool outputBase64,
  }) {
    final dataArg = args.isNotEmpty ? _jsToDart(rt, args[0]) : null;
    final algorithm = args.length > 1
        ? (_jsToOptionalString(rt, args[1]) ?? '')
        : '';
    return outputBase64
        ? JsCryptoHelpers.digestBase64(dataArg, algorithm)
        : JsCryptoHelpers.digestHex(dataArg, algorithm);
  }

  String _evaluateHmacHost(
    qjs.JSRuntime rt,
    List<qjs.JSValue> args, {
    required bool outputBase64,
  }) {
    final dataArg = args.isNotEmpty ? _jsToDart(rt, args[0]) : null;
    final keyArg = args.length > 1 ? _jsToDart(rt, args[1]) : null;
    final algorithm = args.length > 2
        ? (_jsToOptionalString(rt, args[2]) ?? '')
        : '';
    if (keyArg == null) {
      throw ArgumentError('HMAC key must not be null or undefined.');
    }
    return outputBase64
        ? JsCryptoHelpers.hmacBase64(dataArg, keyArg, algorithm)
        : JsCryptoHelpers.hmacHex(dataArg, keyArg, algorithm);
  }

  Object? _evaluateAesHost(
    qjs.JSRuntime rt,
    List<qjs.JSValue> args, {
    required bool encrypt,
    required bool outputHex,
  }) {
    final dataArg = args.isNotEmpty ? _jsToDart(rt, args[0]) : '';
    final keyArg = args.length > 1 ? _jsToDart(rt, args[1]) : null;
    final rawTransformation = args.length > 2
        ? _jsToOptionalString(rt, args[2])
        : null;
    final ivArg = args.length > 3 ? _jsToDart(rt, args[3]) : null;

    if (keyArg == null) {
      throw ArgumentError('AES key must not be null or undefined.');
    }

    final keyBytes = JsCryptoHelpers.coerceBytes(keyArg, name: 'key');
    final ivBytes = ivArg == null
        ? null
        : JsCryptoHelpers.coerceBytes(ivArg, name: 'iv');
    final spec = SymmetricTransformation.parse(
      rawTransformation,
      defaultAlgorithm: SymmetricAlgorithm.aes,
      hasNonEmptyIv: ivBytes != null && ivBytes.isNotEmpty,
    );
    if (spec.algorithm != SymmetricAlgorithm.aes) {
      throw ArgumentError.value(
        rawTransformation,
        'transformation',
        'AES helper requires an AES transformation.',
      );
    }
    final transformation = spec.canonical;

    if (encrypt) {
      final plainBytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
      final cipher = JsCryptoHelpers.encryptSymmetric(
        data: plainBytes,
        key: keyBytes,
        transformation: transformation,
        iv: ivBytes,
      );
      return outputHex ? JsCryptoHelpers.hexEncode(cipher) : base64Encode(cipher);
    }

    final Uint8List cipherBytes;
    if (dataArg is List || dataArg is Map || dataArg is Uint8List) {
      cipherBytes = JsCryptoHelpers.coerceBytes(dataArg, name: 'data');
    } else {
      final text = (dataArg ?? '').toString();
      cipherBytes = outputHex
          ? JsCryptoHelpers.hexDecodeBytes(text)
          : JsCryptoHelpers.base64DecodeBytes(text);
    }
    final plain = JsCryptoHelpers.decryptSymmetric(
      data: cipherBytes,
      key: keyBytes,
      transformation: transformation,
      iv: ivBytes,
    );
    return utf8.decode(plain, allowMalformed: true);
  }

  Object? _evaluateSymmetricHost(
    qjs.JSRuntime rt,
    List<qjs.JSValue> args,
  ) {
    final op = args.isNotEmpty ? _jsToString(rt, args[0]) : '';
    final rawTransformation = args.length > 1
        ? _jsToOptionalString(rt, args[1])
        : null;
    final keyArg = args.length > 2 ? _jsToDart(rt, args[2]) : null;
    final ivArg = args.length > 3 ? _jsToDart(rt, args[3]) : null;
    final dataArg = args.length > 4 ? _jsToDart(rt, args[4]) : null;

    if (keyArg == null) {
      throw ArgumentError('Symmetric cipher key must not be null or undefined.');
    }

    final keyBytes = JsCryptoHelpers.coerceBytes(keyArg, name: 'key');
    final ivBytes = ivArg == null
        ? null
        : JsCryptoHelpers.coerceBytes(ivArg, name: 'iv');
    final spec = SymmetricTransformation.parse(
      rawTransformation,
      defaultAlgorithm: SymmetricAlgorithm.aes,
      hasNonEmptyIv: ivBytes != null && ivBytes.isNotEmpty,
    );
    final transformation = spec.canonical;
    JsCryptoHelpers.validateSymmetricConfig(
      key: keyBytes,
      transformation: transformation,
      iv: ivBytes,
    );

    if (op == 'validate') {
      return true;
    }

    if (op == 'encryptBase64' || op == 'encryptHex' || op == 'encrypt') {
      final cipher = JsCryptoHelpers.encryptSymmetric(
        data: JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
        key: keyBytes,
        transformation: transformation,
        iv: ivBytes,
      );
      return switch (op) {
        'encryptBase64' => base64Encode(cipher),
        'encryptHex' => JsCryptoHelpers.hexEncode(cipher),
        _ => cipher,
      };
    }

    final Uint8List cipherBytes;
    switch (op) {
      case 'decrypt':
      case 'decryptStr':
        cipherBytes = JsCryptoHelpers.decodeCiphertextInput(
          dataArg,
          blockSize: spec.blockSize,
        );
      case 'decryptBase64Str':
      case 'decryptBase64':
        cipherBytes = _isByteContainer(dataArg)
            ? JsCryptoHelpers.coerceBytes(dataArg, name: 'data')
            : JsCryptoHelpers.base64DecodeBytes((dataArg ?? '').toString());
      case 'decryptHexStr':
      case 'decryptHex':
        cipherBytes = _isByteContainer(dataArg)
            ? JsCryptoHelpers.coerceBytes(dataArg, name: 'data')
            : JsCryptoHelpers.hexDecodeBytes((dataArg ?? '').toString());
      default:
        throw ArgumentError.value(op, 'op', 'Unsupported symmetricCrypto op.');
    }

    final plain = JsCryptoHelpers.decryptSymmetric(
      data: cipherBytes,
      key: keyBytes,
      transformation: transformation,
      iv: ivBytes,
    );
    final wantsBytes =
        op == 'decrypt' || op == 'decryptBase64' || op == 'decryptHex';
    return wantsBytes ? plain : utf8.decode(plain, allowMalformed: true);
  }

  static bool _isByteContainer(Object? value) =>
      value is List || value is Map || value is Uint8List;

  String? _jsToOptionalString(qjs.JSRuntime rt, qjs.JSValue value) {
    if (value.isUndefined || value.isNull) return null;
    final text = _jsToString(rt, value).trim();
    return text.isEmpty ? null : text;
  }

  static bool _isPromiseLike(qjs.JSValue value) {
    if (!value.isObject) return false;
    final obj = value.asObject;
    if (!obj.hasProperty('then')) return false;
    return obj['then'].asFunctionOrNull != null;
  }

  static qjs.JSValue _dartToJs(qjs.JSRuntime rt, Object? value) {
    if (value == null) return qjs.JSValue.null_(rt);
    if (value is bool) return qjs.JSValue.boolean(rt, value);
    if (value is int) return qjs.JSValue.number(rt, value.toDouble());
    if (value is double) return qjs.JSValue.number(rt, value);
    if (value is String) return qjs.JSValue.string(rt, value);
    if (value is List || value is Map) {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(value)));
      return qjs.JSValue.fromJsonUtf8(rt, bytes);
    }
    return qjs.JSValue.string(rt, value.toString());
  }

  Object? _jsToDart(qjs.JSRuntime rt, qjs.JSValue value) {
    if (value.isUndefined || value.isNull) return null;
    if (value.isBoolean) return value.asBoolean;
    if (value.isNumber) {
      final numVal = value.asNumber;
      if (numVal.isFinite && numVal == numVal.truncateToDouble()) {
        return numVal.toInt();
      }
      return numVal;
    }
    if (value.isString) return value.asDartString;
    if (value.isObject) {
      final jsonStr = _stringifyObject(rt, value);
      if (jsonStr == 'undefined') return null;
      return jsonDecode(jsonStr);
    }
    return _jsToString(rt, value);
  }

  String _jsToString(qjs.JSRuntime rt, qjs.JSValue value) {
    if (value.isUndefined) return '';
    if (value.isNull) return 'null';
    if (value.isBoolean) return value.asBoolean.toString();
    if (value.isNumber) {
      final numVal = value.asNumber;
      if (numVal.isFinite && numVal == numVal.truncateToDouble()) {
        return numVal.toInt().toString();
      }
      return numVal.toString();
    }
    if (value.isString) return value.asDartString;
    if (value.isObject) {
      return _stringifyObject(rt, value);
    }
    return value.type.name;
  }

  String _stringifyObject(qjs.JSRuntime rt, qjs.JSValue value) {
    final stringify = _nativeStringify;
    if (stringify != null) {
      final res = stringify([value]);
      if (res.isString) return res.asDartString;
    }
    return value.asObject.toString();
  }

  static JsExecutionFailure _mapJsObjectError(
    Object error, {
    required String? sourceId,
    required bool timedOutByHost,
    StackTrace? stackTrace,
  }) {
    final msg = error.toString();
    final isInterrupted = msg.contains('interrupted');
    final isTimeout = timedOutByHost || isInterrupted;
    String? jsStack;
    if (error is qjs.JSException && error.value.isObject) {
      try {
        final stackProp = error.value.asObject.getProperty('stack');
        if (stackProp.isString) {
          jsStack = stackProp.asDartString;
        }
      } catch (_) {}
    }
    return JsExecutionFailure(
      message: isTimeout
          ? 'JavaScript execution interrupted due to timeout'
          : msg,
      sourceId: sourceId,
      jsStackTrace: jsStack,
      isTimeout: isTimeout,
      cause: error,
      stackTrace: stackTrace,
    );
  }

  JsExecutionFailure _mapJsValueRejection(
    qjs.JSRuntime rt,
    qjs.JSValue reason, {
    required String? sourceId,
    required bool timedOutByHost,
  }) {
    if (reason.isObject) {
      final obj = reason.asObject;
      var message = 'JS Promise rejected';
      String? stack;
      try {
        final m = obj.getProperty('message');
        if (m.isString) message = m.asDartString;
        final s = obj.getProperty('stack');
        if (s.isString) stack = s.asDartString;
      } catch (_) {}
      final isTimeout = timedOutByHost || message.contains('interrupted');
      return JsExecutionFailure(
        message: isTimeout
            ? 'JavaScript execution interrupted due to timeout'
            : message,
        sourceId: sourceId,
        jsStackTrace: stack,
        isTimeout: isTimeout,
      );
    }
    final text = _jsToString(rt, reason);
    final isTimeout = timedOutByHost || text.contains('interrupted');
    return JsExecutionFailure(
      message: isTimeout
          ? 'JavaScript execution interrupted due to timeout'
          : text,
      sourceId: sourceId,
      isTimeout: isTimeout,
    );
  }

  @override Future<void> dispose() async {
    _disposed = true;
    _evaluateLock = null;
    _abortActiveEvalOnDispose?.call();
    _abortActiveEvalOnDispose = null;
    resetRuntime();
  }
}

/// Bounded host-side log collector for a single script evaluation.
class _LogBuffer {
  final List<String> entries = <String>[];
  int _chars = 0;
  bool _truncated = false;

  void add(String text) {
    if (_truncated) return;
    if (entries.length >= QjsSandboxRuntime.maxLogEntries ||
        _chars + text.length > QjsSandboxRuntime.maxLogChars) {
      _truncated = true;
      entries.add('… 日志已截断（超出上限）');
      return;
    }
    _chars += text.length;
    entries.add(text);
  }
}
