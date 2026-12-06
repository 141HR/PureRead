import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../domain/domain.dart';

/// Callback resolving the staging directory (`cache/updates/`) for update downloads.
typedef UpdatesCacheDirResolver = Future<Directory> Function();

/// Hook invoked right before the app exits to apply a Windows self-update so
/// SQLite WAL checkpoints and file locks are released cleanly.
typedef AppBeforeExitCallback = Future<void> Function();

/// In-app update release fetch and verified asset download repository slot.
final appUpdateRepositoryProvider = Provider<AppUpdateRepository>(
  (ref) => const _UnconfiguredAppUpdateRepository(),
);

/// Platform bridge slot for runtime info, APK installation, and updater launch.
final appUpdatePlatformBridgeProvider = Provider<AppUpdatePlatformBridge>(
  (ref) => const _NoopAppUpdatePlatformBridge(),
);

/// Staging directory resolver slot for update packages.
final updatesCacheDirProvider = Provider<UpdatesCacheDirResolver>((ref) {
  return () async => Directory(
    p.join(Directory.systemTemp.path, 'pureread_updates'),
  );
});

/// Windows self-update script preparation and launcher port slot.
final windowsUpdateInstallerProvider = Provider<WindowsUpdateInstallerPort>(
  (ref) => const _NoopWindowsUpdateInstallerPort(),
);

/// Pre-exit cleanup hook invoked before Windows self-update exit.
final appBeforeExitCallbackProvider = Provider<AppBeforeExitCallback>(
  (ref) => () async {},
);

class _UnconfiguredAppUpdateRepository implements AppUpdateRepository {
  const _UnconfiguredAppUpdateRepository();

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) async {
    throw const NetworkFailure(message: '应用更新仓库尚未装配');
  }

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) async {
    throw const NetworkFailure(message: '应用更新仓库尚未装配');
  }

  @override
  Future<({String filePath, String verifiedSha256, String sourceLabel})>
  downloadAndVerifyAsset({
    required AppUpdateAsset asset,
    required String targetFilePath,
    required String expectedSha256,
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    CancellationToken? cancelToken,
  }) async {
    throw const NetworkFailure(message: '应用更新仓库尚未装配');
  }
}

class _NoopAppUpdatePlatformBridge implements AppUpdatePlatformBridge {
  const _NoopAppUpdatePlatformBridge();

  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async => AppRuntimeInfo.fallback();

  @override
  Future<bool> openExternalUrl(String url) async => false;

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async =>
      const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.unsupported,
        message: '应用更新平台桥接尚未装配',
      );

  @override
  Future<bool> openUnknownSourcesSettings() async => false;

  @override
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  }) async => const AppUpdateInstallResult(
    outcome: AppUpdateInstallOutcome.unsupported,
    message: '应用更新平台桥接尚未装配',
  );

  @override
  Future<bool> revealFileInExplorer(String filePath) async => false;

  @override
  Future<void> requestAppExit() async {}
}

class _NoopWindowsUpdateInstallerPort implements WindowsUpdateInstallerPort {
  const _NoopWindowsUpdateInstallerPort();

  @override
  Future<WindowsUpdateLastResult?> consumeLastUpdateResult(
    String updatesDirPath,
  ) async => null;

  @override
  Future<void> cleanupObsoleteUpdateFiles(
    String updatesDirPath,
    AppVersion currentVersion,
  ) async {}

  @override
  Future<AppUpdateInstallResult> prepareAndLaunch({
    required String zipPath,
    required AppVersion targetVersion,
    required AppRuntimeInfo runtimeInfo,
    required String updatesDirPath,
    required AppUpdatePlatformBridge bridge,
    Future<void> Function()? onBeforeExit,
  }) async => const AppUpdateInstallResult(
    outcome: AppUpdateInstallOutcome.unsupported,
    message: 'Windows 更新安装器尚未装配',
  );
}
