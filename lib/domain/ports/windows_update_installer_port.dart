import '../entities/app_update.dart';
import '../services/app_update_service.dart';
import '../value_objects/app_version.dart';

/// Persisted result written by the Windows self-update script after replacing
/// executable/application files.
class WindowsUpdateLastResult {
  final String status;
  final String? targetVersion;
  final String? errorMessage;
  final DateTime? timestamp;

  const WindowsUpdateLastResult({
    required this.status,
    this.targetVersion,
    this.errorMessage,
    this.timestamp,
  });

  bool get isRolledBack => status == 'rolled_back' || status == 'failed';
}

/// Port interface abstracting Windows zip extraction, staging, rollback-safe
/// updater launch, and post-restart cleanup without leaking `dart:io` into
/// domain or application controllers.
abstract interface class WindowsUpdateInstallerPort {
  /// Reads and deletes `last_update_result.json` inside [updatesDirPath].
  Future<WindowsUpdateLastResult?> consumeLastUpdateResult(
    String updatesDirPath,
  );

  /// Removes downloaded installers and temporary staging folders inside
  /// [updatesDirPath] belonging to versions <= [currentVersion].
  Future<void> cleanupObsoleteUpdateFiles(
    String updatesDirPath,
    AppVersion currentVersion,
  );

  /// Stages [zipPath] under [updatesDirPath], spawns the Windows updater via
  /// [bridge], and invokes [onBeforeExit] before shutting down.
  Future<AppUpdateInstallResult> prepareAndLaunch({
    required String zipPath,
    required AppVersion targetVersion,
    required AppRuntimeInfo runtimeInfo,
    required String updatesDirPath,
    required AppUpdatePlatformBridge bridge,
    Future<void> Function()? onBeforeExit,
  });
}
