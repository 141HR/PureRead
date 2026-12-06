import 'package:flutter_riverpod/misc.dart';

import '../../application/di/update_port_providers.dart';
import '../../domain/domain.dart';
import '../../infrastructure/storage/storage.dart';
import '../../infrastructure/update/update.dart';

/// Builds app self-update repository, native update bridge, Windows updater
/// installer, staging directory, and exit callback Riverpod [Override]s.
List<Override> buildUpdateOverrides({
  required AppPathResolver pathResolver,
  AppUpdateRepository? appUpdateRepository,
  AppUpdatePlatformBridge? appUpdateBridge,
  WindowsUpdateInstallerPort? windowsUpdateInstaller,
  AppBeforeExitCallback? onBeforeAppExit,
}) {
  return <Override>[
    updatesCacheDirProvider.overrideWithValue(
      () async => pathResolver.updatesCacheDir,
    ),
    appUpdatePlatformBridgeProvider.overrideWithValue(
      appUpdateBridge ?? MethodChannelAppUpdateBridge(),
    ),
    windowsUpdateInstallerProvider.overrideWithValue(
      windowsUpdateInstaller ?? const WindowsUpdateInstaller(),
    ),
    appUpdateRepositoryProvider.overrideWith((ref) {
      if (appUpdateRepository != null) return appUpdateRepository;
      final client = MultiSourceUpdateClient();
      ref.onDispose(client.close);
      return client;
    }),
    if (onBeforeAppExit != null)
      appBeforeExitCallbackProvider.overrideWithValue(onBeforeAppExit),
  ];
}
