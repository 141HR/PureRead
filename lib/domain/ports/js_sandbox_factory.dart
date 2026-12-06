import '../services/js_runtime.dart';

/// Synchronous host callback exposed into a sandboxed [JsRuntime].
typedef JsHostSyncCallback = Object? Function(List<Object?> args);

/// Asynchronous host callback exposed into a sandboxed [JsRuntime].
typedef JsHostAsyncCallback = Future<Object?> Function(List<Object?> args);

/// Default heap limit for sandboxed JS runtimes (64 MiB).
const int kDefaultJsMemoryLimitBytes = 64 * 1024 * 1024;

/// Default stack size limit for sandboxed JS runtimes (512 KiB).
const int kDefaultJsMaxStackSizeBytes = 512 * 1024;

/// Extended [JsRuntime] capability for reusable VMs that track VM generation
/// and support clean runtime reset between untrusted scripts.
abstract interface class ManagedJsRuntime implements JsRuntime {
  /// Monotonically incremented whenever a fresh native JS VM is created.
  int get runtimeGeneration;

  /// Whether a live native JS VM is currently active and ready for reuse.
  bool get isRuntimeActive;

  /// Releases and resets the underlying JS VM cleanly.
  void resetRuntime();
}

/// Factory creating isolated [JsRuntime] instances configured with host
/// callbacks and resource ceilings.
typedef JsRuntimeFactory = JsRuntime Function({
  int memoryLimitBytes,
  int maxStackSizeBytes,
  bool enableEval,
  bool es6Proxy,
  String? sourceId,
  Map<String, JsHostSyncCallback> syncHostFunctions,
  Map<String, JsHostAsyncCallback> asyncHostFunctions,
});
