import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../domain/domain.dart';
import '../../infrastructure/update/update.dart';

/// Callback resolving the staging directory (`cache/updates/`) for update downloads.
typedef UpdatesCacheDirResolver = Future<Directory> Function();

/// Hook invoked right before the app exits to apply a Windows self-update so
/// SQLite WAL checkpoints and file locks are released cleanly.
typedef AppBeforeExitCallback = Future<void> Function();

final appUpdateRepositoryProvider = Provider<AppUpdateRepository>((ref) {
  final client = MultiSourceUpdateClient();
  ref.onDispose(client.close);
  return client;
});

final appUpdatePlatformBridgeProvider = Provider<AppUpdatePlatformBridge>(
  (ref) => MethodChannelAppUpdateBridge(),
);

final updatesCacheDirProvider = Provider<UpdatesCacheDirResolver>((ref) {
  return () async => Directory(
    p.join(Directory.systemTemp.path, 'pureread_updates'),
  );
});

final windowsUpdateInstallerProvider = Provider<WindowsUpdateInstaller>(
  (ref) => const WindowsUpdateInstaller(),
);

final appBeforeExitCallbackProvider = Provider<AppBeforeExitCallback>(
  (ref) => () async {},
);
