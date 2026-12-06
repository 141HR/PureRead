import 'dart:async';

import '../../domain/domain.dart';

/// Instantiates a [JsRuntime] using [factory], throwing a descriptive
/// [JsExecutionFailure] when no runtime factory has been wired (for example,
/// when a source engine is constructed without QuickJS runtime injection).
JsRuntime createJsRuntimeFromFactory(
  JsRuntimeFactory? factory, {
  required String sourceId,
  required int memoryLimitBytes,
  Map<String, JsHostSyncCallback> syncHostFunctions =
      const <String, JsHostSyncCallback>{},
  Map<String, JsHostAsyncCallback> asyncHostFunctions =
      const <String, JsHostAsyncCallback>{},
}) {
  if (factory == null) {
    throw JsExecutionFailure(
      message: 'JS runtime factory is not configured for "$sourceId"',
      sourceId: sourceId,
    );
  }
  return factory(
    sourceId: sourceId,
    memoryLimitBytes: memoryLimitBytes,
    syncHostFunctions: syncHostFunctions,
    asyncHostFunctions: asyncHostFunctions,
  );
}

/// Returns the generation counter of [runtime] when it implements
/// [ManagedJsRuntime], or `0` otherwise.
int jsRuntimeGenerationOf(JsRuntime runtime) =>
    runtime is ManagedJsRuntime ? runtime.runtimeGeneration : 0;

/// Returns whether [runtime] is active when it implements [ManagedJsRuntime],
/// or `true` otherwise.
bool isJsRuntimeActive(JsRuntime runtime) =>
    runtime is ManagedJsRuntime ? runtime.isRuntimeActive : true;

/// Resets [runtime] in place if it implements [ManagedJsRuntime], otherwise
/// detaches via [clearReference] and disposes it asynchronously.
void resetOrDisposeJsRuntime(
  JsRuntime? runtime,
  void Function() clearReference,
) {
  if (runtime == null) return;
  if (runtime is ManagedJsRuntime) {
    runtime.resetRuntime();
    return;
  }
  clearReference();
  unawaited(runtime.dispose());
}
