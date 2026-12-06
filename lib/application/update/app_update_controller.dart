import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../domain/domain.dart';
import '../../infrastructure/update/update.dart';
import '../core_providers.dart';
import 'app_update_providers.dart';
import 'app_update_state.dart';

const String kUpdateAutoCheckSettingKey = 'update_auto_check';
const String kUpdateSkippedTagSettingKey = 'update_skipped_tag';
const String kUpdateMirrorModeSettingKey = 'update_mirror_mode';
const String kUpdateCustomMirrorUrlSettingKey = 'update_custom_mirror_url';

final appUpdateControllerProvider =
    NotifierProvider<AppUpdateController, AppUpdateState>(
      AppUpdateController.new,
    );

/// Coordinates PureRead release checking, Gitee/CDN/proxy failover downloading,
/// SHA-256 verification, and Android/Windows native update installation.
class AppUpdateController extends Notifier<AppUpdateState> {
  bool _disposed = false;
  bool _isTransferInFlight = false;
  Completer<void>? _initCompleter;
  CancellationToken? _activeCancelToken;
  DateTime? _lastProgressUiEmit;
  int _lastProgressPercent = -1;

  bool get _isAlive => !_disposed && ref.mounted;

  @override
  AppUpdateState build() {
    _disposed = false;
    _isTransferInFlight = false;
    final initCompleter = Completer<void>();
    _initCompleter = initCompleter;
    ref.onDispose(() {
      _disposed = true;
      _activeCancelToken?.cancel();
      _activeCancelToken?.dispose();
      _activeCancelToken = null;
      if (!initCompleter.isCompleted) {
        initCompleter.complete();
      }
    });
    Future<void>.microtask(() => _initialize(initCompleter));
    return AppUpdateState();
  }

  /// Waits until runtime info, settings, and previous update notices load.
  Future<void> ensureInitialized() async {
    final completer = _initCompleter;
    if (completer != null && !completer.isCompleted) {
      await completer.future;
    }
  }

  Future<void> _initialize(Completer<void> completer) async {
    try {
      if (!_isAlive) return;
      final bridge = ref.read(appUpdatePlatformBridgeProvider);
      final themeRepo = ref.read(themeRepositoryProvider);
      final resolveUpdatesDir = ref.read(updatesCacheDirProvider);
      final installer = ref.read(windowsUpdateInstallerProvider);

      AppRuntimeInfo runtimeInfo = AppRuntimeInfo.fallback();
      try {
        runtimeInfo = await bridge.getRuntimeInfo();
      } catch (error, stackTrace) {
        // Keep safe fallback runtime info if native channel is absent.
        developer.log(
          'Failed to read runtime info during update initialization',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!_isAlive) return;

      var autoCheck = false;
      String? skippedTag;
      var mirrorMode = UpdateMirrorMode.auto;
      var customMirrorUrl = '';

      try {
        final autoSetting = await themeRepo.getSetting(
          kUpdateAutoCheckSettingKey,
        );
        if (autoSetting != null) {
          autoCheck = autoSetting.value.trim().toLowerCase() == 'true';
        }
        final skippedSetting = await themeRepo.getSetting(
          kUpdateSkippedTagSettingKey,
        );
        if (skippedSetting != null && skippedSetting.value.trim().isNotEmpty) {
          skippedTag = skippedSetting.value.trim();
        }
        final modeSetting = await themeRepo.getSetting(
          kUpdateMirrorModeSettingKey,
        );
        if (modeSetting != null) {
          mirrorMode = UpdateMirrorMode.fromWire(modeSetting.value);
        }
        final customUrlSetting = await themeRepo.getSetting(
          kUpdateCustomMirrorUrlSettingKey,
        );
        if (customUrlSetting != null) {
          customMirrorUrl = customUrlSetting.value.trim();
        }
      } catch (error, stackTrace) {
        // Preserve safe defaults if settings repository is not ready.
        developer.log(
          'Failed to load update preferences; using defaults',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!_isAlive) return;

      String? previousNotice;
      try {
        final updatesDir = await resolveUpdatesDir();
        if (!_isAlive) return;
        if (runtimeInfo.platform == AppTargetPlatform.windows) {
          final lastResult = await installer.consumeLastUpdateResult(
            updatesDir,
          );
          if (lastResult != null && lastResult.isRolledBack) {
            final detail =
                (lastResult.errorMessage != null &&
                    lastResult.errorMessage!.isNotEmpty)
                ? '（${lastResult.errorMessage}）'
                : '';
            previousNotice =
                '上次升级至 ${lastResult.targetVersion ?? '新版本'} 未完成，已自动回滚到当前版本$detail';
          }
        }
        unawaited(
          installer.cleanupObsoleteUpdateFiles(updatesDir, runtimeInfo.version),
        );
      } catch (error, stackTrace) {
        // Best-effort cleanup and notice consumption.
        developer.log(
          'Failed to process update cache or rollback notice',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
      }

      if (!_isAlive) return;
      state = state.copyWith(
        isInitialized: true,
        runtimeInfo: runtimeInfo,
        autoCheckOnLaunch: autoCheck,
        skippedTag: skippedTag,
        mirrorSettings: UpdateMirrorSettings(
          mode: mirrorMode,
          customMirrorUrl: customMirrorUrl,
        ),
        previousUpdateNotice: previousNotice,
      );
    } finally {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  /// Checks for a newer stable release. When [silent] is true, network errors
  /// and skipped tags do not surface disruptive error banners or dialogs.
  Future<AppUpdateCheckResult?> checkForUpdates({bool silent = false}) async {
    if (!_isAlive || _isTransferInFlight || state.isBusy) return null;
    _isTransferInFlight = true;
    try {
      await ensureInitialized();
      if (!_isAlive || state.isBusy) return null;

      final repo = ref.read(appUpdateRepositoryProvider);
      final bridge = ref.read(appUpdatePlatformBridgeProvider);
      final resolveUpdatesDir = ref.read(updatesCacheDirProvider);

      final cancelToken = CancellationToken();
      _activeCancelToken = cancelToken;

      try {
        AppRuntimeInfo runtimeInfo = state.runtimeInfo;
        try {
          runtimeInfo = await bridge.getRuntimeInfo();
        } catch (error, stackTrace) {
          developer.log(
            'Failed to refresh runtime info before update check',
            name: 'app_update',
            error: error,
            stackTrace: stackTrace,
          );
        }
        if (!_isAlive || cancelToken.isCancelled) {
          if (_isAlive && !silent && cancelToken.isCancelled) {
            state = state.copyWith(phase: AppUpdatePhase.idle, clearError: true);
          }
          return null;
        }

        state = state.copyWith(
          runtimeInfo: runtimeInfo,
          phase: silent ? state.phase : AppUpdatePhase.checking,
          clearError: true,
          clearStatus: !silent,
        );

        final release = await repo.fetchLatestRelease(
          mirrorSettings: state.mirrorSettings,
          cancelToken: cancelToken,
        );
        if (!_isAlive || cancelToken.isCancelled) return null;

        final matchedAsset = selectMatchingUpdateAsset(release, runtimeInfo);
        String? expectedSha256 = matchedAsset?.sha256;
        if (matchedAsset != null &&
            !isValidSha256Hex(expectedSha256) &&
            release.checksumAsset != null) {
          try {
            final sums = await repo.fetchSha256Checksums(
              release.checksumAsset!,
              mirrorSettings: state.mirrorSettings,
              downloadProxies: release.downloadProxies,
              cancelToken: cancelToken,
            );
            expectedSha256 =
                sums[matchedAsset.name] ??
                sums[matchedAsset.name.toLowerCase()];
          } on CancelledFailure {
            rethrow;
          } catch (error, stackTrace) {
            // Handled as missing SHA-256 at download time (fail-closed).
            developer.log(
              'Failed to fetch SHA-256 checksums during update check',
              name: 'app_update',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
        if (!_isAlive || cancelToken.isCancelled) return null;

        final hasUpdate = release.version.isNewerThan(runtimeInfo.version);
        final now = DateTime.now().toUtc();
        final checkResult = AppUpdateCheckResult(
          currentVersion: runtimeInfo.version,
          latestRelease: release,
          matchedAsset: matchedAsset,
          expectedSha256: expectedSha256,
          hasUpdate: hasUpdate,
          checkedAt: now,
        );

        if (!hasUpdate) {
          state = state.copyWith(
            phase: silent ? AppUpdatePhase.idle : AppUpdatePhase.upToDate,
            release: release,
            clearMatchedAsset: true,
            clearExpectedSha256: true,
            clearVerifiedSha256: true,
            clearDownloadedFilePath: true,
            clearActiveDownloadSourceLabel: true,
            lastCheckedAt: now,
            hasUnhandledPrompt: false,
            statusMessage: silent
                ? null
                : '当前已是最新版本 (${runtimeInfo.version.displayTag})',
            clearStatus: silent,
          );
          return checkResult;
        }

        // Check if an already-downloaded file on disk passes SHA-256 check.
        String? cachedFilePath;
        String? cachedSourceLabel;
        if (matchedAsset != null && isValidSha256Hex(expectedSha256)) {
          try {
            final updatesDir = await resolveUpdatesDir();
            final candidatePath = _buildTargetFilePath(
              updatesDir: updatesDir,
              tagName: release.tagName,
              assetName: matchedAsset.name,
            );
            final candidateFile = File(candidatePath);
            if (candidateFile.existsSync()) {
              final actual = (await computeFileSha256Hex(
                candidatePath,
              )).toLowerCase();
              if (actual == expectedSha256!.trim().toLowerCase()) {
                cachedFilePath = candidatePath;
                cachedSourceLabel = '本地已校验缓存';
              } else {
                candidateFile.deleteSync();
              }
            }
          } catch (error, stackTrace) {
            developer.log(
              'Failed to inspect cached update package for ${release.tagName}',
              name: 'app_update',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
        if (!_isAlive || cancelToken.isCancelled) return null;

        final isSkippedBySilent = silent && state.skippedTag == release.tagName;
        final nextPhase = cachedFilePath != null
            ? AppUpdatePhase.readyToInstall
            : AppUpdatePhase.available;

        state = state.copyWith(
          phase: nextPhase,
          release: release,
          matchedAsset: matchedAsset,
          clearMatchedAsset: matchedAsset == null,
          expectedSha256: expectedSha256,
          clearExpectedSha256: expectedSha256 == null,
          verifiedSha256: cachedFilePath != null
              ? expectedSha256?.toLowerCase()
              : null,
          clearVerifiedSha256: cachedFilePath == null,
          downloadedFilePath: cachedFilePath,
          clearDownloadedFilePath: cachedFilePath == null,
          activeDownloadSourceLabel: cachedSourceLabel,
          clearActiveDownloadSourceLabel: cachedSourceLabel == null,
          receivedBytes: 0,
          totalBytes: matchedAsset?.sizeBytes ?? 0,
          lastCheckedAt: now,
          hasUnhandledPrompt: !isSkippedBySilent,
          statusMessage: isSkippedBySilent
              ? null
              : '发现新版本 ${release.version.displayTag}（来自 ${release.manifestSourceLabel}）',
          clearStatus: isSkippedBySilent,
          clearError: true,
        );
        return checkResult;
      } on CancelledFailure {
        if (!_isAlive) return null;
        if (!silent) {
          state = state.copyWith(phase: AppUpdatePhase.idle, clearError: true);
        }
        return null;
      } catch (error, stackTrace) {
        developer.log(
          'Update check failed (silent=$silent)',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
        if (!_isAlive) return null;
        if (silent) {
          return null;
        }
        state = state.copyWith(
          phase: AppUpdatePhase.error,
          errorMessage: _formatError(error),
          clearStatus: true,
        );
        return null;
      } finally {
        cancelToken.dispose();
        if (identical(_activeCancelToken, cancelToken)) {
          _activeCancelToken = null;
        }
      }
    } finally {
      _isTransferInFlight = false;
    }
  }

  /// Downloads and SHA-256 verifies the matched asset for the active release.
  Future<bool> downloadUpdate() async {
    if (!_isAlive || _isTransferInFlight || state.isBusy) return false;
    _isTransferInFlight = true;
    try {
      await ensureInitialized();
      final release = state.release;
      final asset = state.matchedAsset;
      if (!_isAlive || state.isBusy || release == null || asset == null) {
        return false;
      }

      final cancelToken = CancellationToken();
      _activeCancelToken = cancelToken;
      _lastProgressUiEmit = null;
      _lastProgressPercent = -1;

      try {
        var expectedSha256 = state.expectedSha256;
        if (!isValidSha256Hex(expectedSha256) &&
            release.checksumAsset != null) {
          try {
            final sums = await ref
                .read(appUpdateRepositoryProvider)
                .fetchSha256Checksums(
                  release.checksumAsset!,
                  mirrorSettings: state.mirrorSettings,
                  downloadProxies: release.downloadProxies,
                  cancelToken: cancelToken,
                );
            expectedSha256 = sums[asset.name] ?? sums[asset.name.toLowerCase()];
          } on CancelledFailure {
            rethrow;
          } catch (error, stackTrace) {
            developer.log(
              'Failed to fetch SHA-256 checksums before download',
              name: 'app_update',
              error: error,
              stackTrace: stackTrace,
            );
          }
          if (!_isAlive || cancelToken.isCancelled) return false;
        }

        if (!isValidSha256Hex(expectedSha256)) {
          state = state.copyWith(
            phase: AppUpdatePhase.error,
            errorMessage:
                '该版本缺少有效 SHA-256 校验摘要，为保障安全已禁止应用内下载，请前往 Release 页面手动核验下载。',
            clearStatus: true,
          );
          return false;
        }

        final resolveUpdatesDir = ref.read(updatesCacheDirProvider);
        final repo = ref.read(appUpdateRepositoryProvider);
        final updatesDir = await resolveUpdatesDir();
        if (!_isAlive || cancelToken.isCancelled) return false;

        final targetPath = _buildTargetFilePath(
          updatesDir: updatesDir,
          tagName: release.tagName,
          assetName: asset.name,
        );

        state = state.copyWith(
          phase: AppUpdatePhase.downloading,
          expectedSha256: expectedSha256!.toLowerCase(),
          clearVerifiedSha256: true,
          clearDownloadedFilePath: true,
          receivedBytes: 0,
          totalBytes: asset.sizeBytes,
          clearError: true,
          statusMessage: '正在准备下载 ${asset.name}...',
        );

        final result = await repo.downloadAndVerifyAsset(
          asset: asset,
          targetFilePath: targetPath,
          expectedSha256: expectedSha256,
          mirrorSettings: state.mirrorSettings,
          downloadProxies: release.downloadProxies,
          cancelToken: cancelToken,
          onProgress: (progress) {
            if (!_isAlive || cancelToken.isCancelled) return;
            final now = DateTime.now();
            final total = progress.totalBytes > 0
                ? progress.totalBytes
                : asset.sizeBytes;
            final pct = total > 0
                ? ((progress.receivedBytes * 100) ~/ total).clamp(0, 100)
                : -1;
            final elapsedOk =
                _lastProgressUiEmit == null ||
                now.difference(_lastProgressUiEmit!).inMilliseconds >= 80;
            final isComplete = total > 0 && progress.receivedBytes >= total;
            if (!elapsedOk && !isComplete && pct == _lastProgressPercent) {
              return;
            }
            _lastProgressUiEmit = now;
            _lastProgressPercent = pct;
            state = state.copyWith(
              phase: isComplete
                  ? AppUpdatePhase.verifying
                  : AppUpdatePhase.downloading,
              receivedBytes: progress.receivedBytes,
              totalBytes: total,
              activeDownloadSourceLabel: progress.sourceLabel,
              statusMessage: isComplete
                  ? '下载完成，正在验证 SHA-256 完整性...'
                  : '正从 ${progress.sourceLabel} 下载...',
            );
          },
        );
        if (!_isAlive || cancelToken.isCancelled) return false;

        state = state.copyWith(
          phase: AppUpdatePhase.readyToInstall,
          downloadedFilePath: result.filePath,
          verifiedSha256: result.verifiedSha256,
          activeDownloadSourceLabel: result.sourceLabel,
          receivedBytes: asset.sizeBytes > 0
              ? asset.sizeBytes
              : state.totalBytes,
          statusMessage: '已通过 ${result.sourceLabel} 下载并完成 SHA-256 安全校验',
          clearError: true,
        );
        return true;
      } on CancelledFailure {
        if (!_isAlive) return false;
        state = state.copyWith(
          phase: AppUpdatePhase.available,
          receivedBytes: 0,
          clearError: true,
          statusMessage: '已取消下载',
        );
        return false;
      } catch (error, stackTrace) {
        developer.log(
          'Update download failed',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
        if (!_isAlive) return false;
        state = state.copyWith(
          phase: AppUpdatePhase.error,
          clearDownloadedFilePath: true,
          clearVerifiedSha256: true,
          errorMessage: _formatError(error),
          clearStatus: true,
        );
        return false;
      } finally {
        cancelToken.dispose();
        if (identical(_activeCancelToken, cancelToken)) {
          _activeCancelToken = null;
        }
      }
    } finally {
      _isTransferInFlight = false;
    }
  }

  /// Cancels an active metadata fetch or binary download immediately.
  void cancelActiveTransfer() {
    _activeCancelToken?.cancel();
  }

  /// Installs the verified local APK (Android) or extracts and launches the
  /// detached rollback-safe updater script (Windows).
  Future<AppUpdateInstallResult> installDownloadedUpdate() async {
    await ensureInitialized();
    final filePath = state.downloadedFilePath;
    final release = state.release;
    if (!_isAlive ||
        state.isBusy ||
        filePath == null ||
        release == null ||
        !File(filePath).existsSync()) {
      const missing = AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.failed,
        message: '未找到已校验的安装包，请重新下载。',
      );
      if (_isAlive) {
        state = state.copyWith(
          phase: AppUpdatePhase.error,
          errorMessage: missing.message,
          clearDownloadedFilePath: true,
        );
      }
      return missing;
    }

    final bridge = ref.read(appUpdatePlatformBridgeProvider);
    final runtime = state.runtimeInfo;

    if (runtime.platform == AppTargetPlatform.android) {
      state = state.copyWith(
        phase: AppUpdatePhase.installing,
        statusMessage: '正在拉起 Android 系统安装器...',
        clearError: true,
      );
      final result = await bridge.installAndroidApk(filePath);
      if (!_isAlive) return result;

      switch (result.outcome) {
        case AppUpdateInstallOutcome.launched:
          state = state.copyWith(
            phase: AppUpdatePhase.readyToInstall,
            statusMessage: result.message ?? '已调起系统安装器，请按系统提示完成覆盖安装',
            clearError: true,
          );
        case AppUpdateInstallOutcome.permissionRequired:
          state = state.copyWith(
            phase: AppUpdatePhase.permissionRequired,
            statusMessage:
                result.message ?? '请在系统设置中允许 PureRead 安装未知应用，然后返回点击「继续安装」',
            clearError: true,
          );
        case AppUpdateInstallOutcome.elevationDeclined:
        case AppUpdateInstallOutcome.unsupported:
        case AppUpdateInstallOutcome.failed:
          state = state.copyWith(
            phase: AppUpdatePhase.error,
            errorMessage: result.message ?? '无法拉起系统安装器',
            clearStatus: true,
          );
      }
      return result;
    }

    if (runtime.platform == AppTargetPlatform.windows) {
      final installer = ref.read(windowsUpdateInstallerProvider);
      final resolveUpdatesDir = ref.read(updatesCacheDirProvider);
      final beforeExit = ref.read(appBeforeExitCallbackProvider);

      state = state.copyWith(
        phase: AppUpdatePhase.extracting,
        statusMessage: '正在安全校验并解压 Windows 更新包...',
        clearError: true,
      );

      try {
        final updatesDir = await resolveUpdatesDir();
        if (!_isAlive) {
          return const AppUpdateInstallResult(
            outcome: AppUpdateInstallOutcome.failed,
            message: '更新已中断',
          );
        }

        final result = await installer.prepareAndLaunch(
          zipPath: filePath,
          targetVersion: release.version,
          runtimeInfo: runtime,
          updatesCacheDir: updatesDir,
          bridge: bridge,
          onBeforeExit: beforeExit,
        );
        if (!_isAlive) return result;

        switch (result.outcome) {
          case AppUpdateInstallOutcome.launched:
            state = state.copyWith(
              phase: AppUpdatePhase.installing,
              statusMessage: '正在关闭应用并替换版本，稍后将自动重启...',
              clearError: true,
            );
          case AppUpdateInstallOutcome.elevationDeclined:
            state = state.copyWith(
              phase: AppUpdatePhase.readyToInstall,
              statusMessage: '已取消管理员权限授权，您可以重试或打开安装包所在目录手动替换',
              clearError: true,
            );
          case AppUpdateInstallOutcome.permissionRequired:
          case AppUpdateInstallOutcome.unsupported:
          case AppUpdateInstallOutcome.failed:
            state = state.copyWith(
              phase: AppUpdatePhase.error,
              errorMessage: result.message ?? '启动 Windows 更新程序失败',
              clearStatus: true,
            );
        }
        return result;
      } catch (error, stackTrace) {
        developer.log(
          'Windows update installation failed',
          name: 'app_update',
          error: error,
          stackTrace: stackTrace,
        );
        if (!_isAlive) {
          return AppUpdateInstallResult(
            outcome: AppUpdateInstallOutcome.failed,
            message: _formatError(error),
          );
        }
        final msg = _formatError(error);
        state = state.copyWith(
          phase: AppUpdatePhase.error,
          errorMessage: msg,
          clearStatus: true,
        );
        return AppUpdateInstallResult(
          outcome: AppUpdateInstallOutcome.failed,
          message: msg,
        );
      }
    }

    const unsupported = AppUpdateInstallResult(
      outcome: AppUpdateInstallOutcome.unsupported,
      message: '当前平台不支持应用内一键安装，请打开安装包所在目录或网页手动安装',
    );
    state = state.copyWith(
      phase: AppUpdatePhase.error,
      errorMessage: unsupported.message,
      clearStatus: true,
    );
    return unsupported;
  }

  Future<bool> openUnknownSourcesSettings() {
    return ref.read(appUpdatePlatformBridgeProvider).openUnknownSourcesSettings();
  }

  Future<bool> revealDownloadedFile() async {
    final path = state.downloadedFilePath;
    if (path == null || path.isEmpty) return false;
    return ref.read(appUpdatePlatformBridgeProvider).revealFileInExplorer(path);
  }

  Future<bool> openReleasePage({bool preferGitee = true}) {
    final release = state.release;
    final String url;
    if (preferGitee) {
      if (release != null && release.htmlUrl.contains('gitee.com')) {
        url = release.htmlUrl;
      } else if (release != null && release.tagName.isNotEmpty) {
        url = '$kGiteeReleasesPageUrl/tag/${release.tagName}';
      } else {
        url = kGiteeReleasesPageUrl;
      }
    } else {
      if (release != null && release.htmlUrl.contains('github.com')) {
        url = release.htmlUrl;
      } else if (release != null && release.tagName.isNotEmpty) {
        url = '$kGithubReleasesPageUrl/tag/${release.tagName}';
      } else {
        url = kGithubReleasesPageUrl;
      }
    }
    return ref.read(appUpdatePlatformBridgeProvider).openExternalUrl(url);
  }

  /// Persists the opt-in startup update check toggle (always defaults to false).
  Future<void> setAutoCheckOnLaunch(bool enabled) async {
    await ensureInitialized();
    if (!_isAlive) return;
    await _saveSettingSafely(
      kUpdateAutoCheckSettingKey,
      enabled ? 'true' : 'false',
    );
    if (!_isAlive) return;
    state = state.copyWith(autoCheckOnLaunch: enabled);
  }

  /// Updates the active download/manifest mirror mode and persists it.
  Future<void> setMirrorMode(UpdateMirrorMode mode) async {
    await ensureInitialized();
    if (!_isAlive) return;
    await _saveSettingSafely(kUpdateMirrorModeSettingKey, mode.wireValue);
    if (!_isAlive) return;
    state = state.copyWith(
      mirrorSettings: state.mirrorSettings.copyWith(mode: mode),
      clearError: true,
    );
  }

  /// Validates and persists a user-supplied custom HTTPS mirror/proxy URL.
  /// Returns a validation error message if invalid, or `null` when saved.
  Future<String?> saveCustomMirrorUrl(String rawUrl) async {
    await ensureInitialized();
    if (!_isAlive) return null;
    final trimmed = rawUrl.trim();
    if (trimmed.isNotEmpty) {
      final normalized = normalizeUpdateEndpointUrl(trimmed);
      if (normalized == null) {
        return '请输入有效的 https:// 加速代理前缀或 latest.json 清单地址';
      }
      await _saveSettingSafely(kUpdateCustomMirrorUrlSettingKey, normalized);
      if (!_isAlive) return null;
      state = state.copyWith(
        mirrorSettings: state.mirrorSettings.copyWith(
          customMirrorUrl: normalized,
        ),
        statusMessage: '已保存自定义镜像/代理地址',
        clearError: true,
      );
      return null;
    }

    await _saveSettingSafely(kUpdateCustomMirrorUrlSettingKey, '');
    if (!_isAlive) return null;
    state = state.copyWith(
      mirrorSettings: state.mirrorSettings.copyWith(customMirrorUrl: ''),
      statusMessage: '已清空自定义镜像地址',
      clearError: true,
    );
    return null;
  }

  /// Marks the currently discovered release tag as skipped for future silent checks.
  Future<void> skipCurrentRelease() async {
    await ensureInitialized();
    final release = state.release;
    if (!_isAlive || release == null) return;
    await _saveSettingSafely(kUpdateSkippedTagSettingKey, release.tagName);
    if (!_isAlive) return;
    state = state.copyWith(
      skippedTag: release.tagName,
      hasUnhandledPrompt: false,
      statusMessage: '已忽略版本 ${release.version.displayTag}',
      clearError: true,
    );
  }

  Future<void> _saveSettingSafely(String key, String value) async {
    try {
      await ref
          .read(themeRepositoryProvider)
          .saveSetting(
            AppSetting(
              key: key,
              value: value,
              updatedAt: DateTime.now().toUtc(),
            ),
          );
    } catch (error, stackTrace) {
      developer.log(
        'Failed to persist update setting "$key"',
        name: 'app_update',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void dismissUnhandledPrompt() {
    if (!_isAlive) return;
    state = state.copyWith(hasUnhandledPrompt: false);
  }

  void clearMessages() {
    if (!_isAlive) return;
    state = state.copyWith(
      clearStatus: true,
      clearError: true,
      clearPreviousUpdateNotice: true,
    );
  }

  static String _buildTargetFilePath({
    required Directory updatesDir,
    required String tagName,
    required String assetName,
  }) {
    final safeTag = tagName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final safeAsset = assetName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return p.join(updatesDir.path, '${safeTag}_$safeAsset');
  }

  static String _formatError(Object error) {
    if (error is AppFailure) return error.message;
    return error.toString();
  }
}
