import '../value_objects/app_version.dart';

/// Host OS target supported by PureRead's in-app updater.
enum AppTargetPlatform { android, windows, unsupported }

/// User-selected download & manifest channel strategy.
enum UpdateMirrorMode {
  auto('auto'),
  officialOnly('officialOnly'),
  custom('custom');

  final String wireValue;

  const UpdateMirrorMode(this.wireValue);

  static UpdateMirrorMode fromWire(String? raw) {
    return switch (raw?.trim()) {
      'officialOnly' => UpdateMirrorMode.officialOnly,
      'custom' => UpdateMirrorMode.custom,
      _ => UpdateMirrorMode.auto,
    };
  }
}

/// Persisted mirror selection preferences (stored in `app_settings`).
class UpdateMirrorSettings {
  final UpdateMirrorMode mode;
  final String customMirrorUrl;

  const UpdateMirrorSettings({
    this.mode = UpdateMirrorMode.auto,
    this.customMirrorUrl = '',
  });

  UpdateMirrorSettings copyWith({
    UpdateMirrorMode? mode,
    String? customMirrorUrl,
  }) {
    return UpdateMirrorSettings(
      mode: mode ?? this.mode,
      customMirrorUrl: customMirrorUrl ?? this.customMirrorUrl,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UpdateMirrorSettings &&
          runtimeType == other.runtimeType &&
          mode == other.mode &&
          customMirrorUrl == other.customMirrorUrl;

  @override
  int get hashCode => Object.hash(mode, customMirrorUrl);
}

/// Native host runtime metadata used for version comparison and asset matching.
class AppRuntimeInfo {
  final AppVersion version;
  final String rawVersion;
  final int? versionCode;
  final AppTargetPlatform platform;
  final List<String> supportedAbis;
  final String? executablePath;
  final int? pid;
  final bool canRequestPackageInstalls;

  const AppRuntimeInfo({
    required this.version,
    required this.rawVersion,
    this.versionCode,
    required this.platform,
    this.supportedAbis = const <String>[],
    this.executablePath,
    this.pid,
    this.canRequestPackageInstalls = true,
  });

  factory AppRuntimeInfo.fallback() {
    return AppRuntimeInfo(
      version: AppVersion.parse(kFallbackAppVersion),
      rawVersion: kFallbackAppVersion,
      platform: AppTargetPlatform.unsupported,
    );
  }

  AppRuntimeInfo copyWith({
    AppVersion? version,
    String? rawVersion,
    int? versionCode,
    AppTargetPlatform? platform,
    List<String>? supportedAbis,
    String? executablePath,
    int? pid,
    bool? canRequestPackageInstalls,
  }) {
    return AppRuntimeInfo(
      version: version ?? this.version,
      rawVersion: rawVersion ?? this.rawVersion,
      versionCode: versionCode ?? this.versionCode,
      platform: platform ?? this.platform,
      supportedAbis: supportedAbis ?? this.supportedAbis,
      executablePath: executablePath ?? this.executablePath,
      pid: pid ?? this.pid,
      canRequestPackageInstalls:
          canRequestPackageInstalls ?? this.canRequestPackageInstalls,
    );
  }
}

/// Downloadable release artifact described by `latest.json` or GitHub/Gitee API.
class AppUpdateAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;
  final String? contentType;
  final String? sha256;
  final List<String> mirrorUrls;

  const AppUpdateAsset({
    required this.name,
    required this.downloadUrl,
    this.sizeBytes = 0,
    this.contentType,
    this.sha256,
    this.mirrorUrls = const <String>[],
  });
}

/// Published release descriptor returned by [AppUpdateRepository].
class AppUpdateRelease {
  final String tagName;
  final AppVersion version;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final bool isPrerelease;
  final List<AppUpdateAsset> assets;
  final AppUpdateAsset? checksumAsset;
  final List<String> downloadProxies;
  final String manifestSourceLabel;
  final String manifestSourceUrl;

  const AppUpdateRelease({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    this.publishedAt,
    this.isPrerelease = false,
    this.assets = const <AppUpdateAsset>[],
    this.checksumAsset,
    this.downloadProxies = const <String>[],
    this.manifestSourceLabel = 'GitHub',
    this.manifestSourceUrl = '',
  });
}

/// Ordered download route candidate for multi-source failover.
class UpdateDownloadCandidate {
  final String url;
  final String sourceLabel;
  final bool isMirror;

  const UpdateDownloadCandidate({
    required this.url,
    required this.sourceLabel,
    required this.isMirror,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is UpdateDownloadCandidate &&
          runtimeType == other.runtimeType &&
          url == other.url &&
          sourceLabel == other.sourceLabel &&
          isMirror == other.isMirror;

  @override
  int get hashCode => Object.hash(url, sourceLabel, isMirror);
}

/// Streaming download progress reported during artifact transfer.
class AppUpdateDownloadProgress {
  final int receivedBytes;
  final int totalBytes;
  final String sourceLabel;
  final String url;

  const AppUpdateDownloadProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.sourceLabel,
    required this.url,
  });

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// Native platform installer trigger outcomes.
enum AppUpdateInstallOutcome {
  launched,
  permissionRequired,
  elevationDeclined,
  unsupported,
  failed,
}

/// Result returned by native installer / elevation bridges.
class AppUpdateInstallResult {
  final AppUpdateInstallOutcome outcome;
  final String? message;

  const AppUpdateInstallResult({required this.outcome, this.message});
}

/// Combined outcome of an update check comparing runtime vs latest release.
class AppUpdateCheckResult {
  final AppVersion currentVersion;
  final AppUpdateRelease latestRelease;
  final AppUpdateAsset? matchedAsset;
  final String? expectedSha256;
  final bool hasUpdate;
  final DateTime checkedAt;

  const AppUpdateCheckResult({
    required this.currentVersion,
    required this.latestRelease,
    required this.matchedAsset,
    required this.expectedSha256,
    required this.hasUpdate,
    required this.checkedAt,
  });
}
