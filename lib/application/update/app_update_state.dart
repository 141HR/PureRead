import '../../domain/domain.dart';

/// Lifecycle phase of PureRead's in-app update workflow.
enum AppUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  extracting,
  installing,
  permissionRequired,
  error,
}

/// Immutable Riverpod UI state for application version checking, downloading,
/// SHA-256 verification, mirror configuration, and native installation.
class AppUpdateState {
  final bool isInitialized;
  final AppUpdatePhase phase;
  final AppRuntimeInfo runtimeInfo;
  final AppUpdateRelease? release;
  final AppUpdateAsset? matchedAsset;
  final String? expectedSha256;
  final String? verifiedSha256;
  final String? downloadedFilePath;
  final String? activeDownloadSourceLabel;
  final int receivedBytes;
  final int totalBytes;
  final bool autoCheckOnLaunch;
  final String? skippedTag;
  final UpdateMirrorSettings mirrorSettings;
  final DateTime? lastCheckedAt;
  final String? statusMessage;
  final String? errorMessage;
  final String? previousUpdateNotice;
  final bool hasUnhandledPrompt;

  AppUpdateState({
    this.isInitialized = false,
    this.phase = AppUpdatePhase.idle,
    AppRuntimeInfo? runtimeInfo,
    this.release,
    this.matchedAsset,
    this.expectedSha256,
    this.verifiedSha256,
    this.downloadedFilePath,
    this.activeDownloadSourceLabel,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.autoCheckOnLaunch = false,
    this.skippedTag,
    this.mirrorSettings = const UpdateMirrorSettings(),
    this.lastCheckedAt,
    this.statusMessage,
    this.errorMessage,
    this.previousUpdateNotice,
    this.hasUnhandledPrompt = false,
  }) : runtimeInfo = runtimeInfo ?? AppRuntimeInfo.fallback();

  AppVersion get currentVersion => runtimeInfo.version;

  bool get isBusy =>
      phase == AppUpdatePhase.checking ||
      phase == AppUpdatePhase.downloading ||
      phase == AppUpdatePhase.verifying ||
      phase == AppUpdatePhase.extracting ||
      phase == AppUpdatePhase.installing;

  bool get hasUpdate =>
      release != null && release!.version.isNewerThan(currentVersion);

  double? get downloadFraction {
    if (totalBytes <= 0) return null;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  AppUpdateState copyWith({
    bool? isInitialized,
    AppUpdatePhase? phase,
    AppRuntimeInfo? runtimeInfo,
    AppUpdateRelease? release,
    bool clearRelease = false,
    AppUpdateAsset? matchedAsset,
    bool clearMatchedAsset = false,
    String? expectedSha256,
    bool clearExpectedSha256 = false,
    String? verifiedSha256,
    bool clearVerifiedSha256 = false,
    String? downloadedFilePath,
    bool clearDownloadedFilePath = false,
    String? activeDownloadSourceLabel,
    bool clearActiveDownloadSourceLabel = false,
    int? receivedBytes,
    int? totalBytes,
    bool? autoCheckOnLaunch,
    String? skippedTag,
    bool clearSkippedTag = false,
    UpdateMirrorSettings? mirrorSettings,
    DateTime? lastCheckedAt,
    String? statusMessage,
    bool clearStatus = false,
    String? errorMessage,
    bool clearError = false,
    String? previousUpdateNotice,
    bool clearPreviousUpdateNotice = false,
    bool? hasUnhandledPrompt,
  }) {
    return AppUpdateState(
      isInitialized: isInitialized ?? this.isInitialized,
      phase: phase ?? this.phase,
      runtimeInfo: runtimeInfo ?? this.runtimeInfo,
      release: clearRelease ? null : (release ?? this.release),
      matchedAsset: clearMatchedAsset
          ? null
          : (matchedAsset ?? this.matchedAsset),
      expectedSha256: clearExpectedSha256
          ? null
          : (expectedSha256 ?? this.expectedSha256),
      verifiedSha256: clearVerifiedSha256
          ? null
          : (verifiedSha256 ?? this.verifiedSha256),
      downloadedFilePath: clearDownloadedFilePath
          ? null
          : (downloadedFilePath ?? this.downloadedFilePath),
      activeDownloadSourceLabel: clearActiveDownloadSourceLabel
          ? null
          : (activeDownloadSourceLabel ?? this.activeDownloadSourceLabel),
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      autoCheckOnLaunch: autoCheckOnLaunch ?? this.autoCheckOnLaunch,
      skippedTag: clearSkippedTag ? null : (skippedTag ?? this.skippedTag),
      mirrorSettings: mirrorSettings ?? this.mirrorSettings,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      statusMessage: clearStatus ? null : (statusMessage ?? this.statusMessage),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      previousUpdateNotice: clearPreviousUpdateNotice
          ? null
          : (previousUpdateNotice ?? this.previousUpdateNotice),
      hasUnhandledPrompt: hasUnhandledPrompt ?? this.hasUnhandledPrompt,
    );
  }
}
