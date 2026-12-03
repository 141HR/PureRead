import '../entities/app_update.dart';
import '../value_objects/cancellation_token.dart';

/// Official repository identifiers used to construct release & mirror endpoints.
const String kGithubOwner = '141HR';
const String kGithubRepo = 'PureRead';
const String kGiteeOwner = 'rui141';
const String kGiteeRepo = 'PureRead';

const String kGithubReleasesPageUrl =
    'https://github.com/$kGithubOwner/$kGithubRepo/releases';
const String kGiteeReleasesPageUrl =
    'https://gitee.com/$kGiteeOwner/$kGiteeRepo/releases';

/// Repository abstraction for checking releases, fetching SHA-256 manifests,
/// and downloading + verifying update binaries across mirror/CDN fallbacks.
abstract interface class AppUpdateRepository {
  /// Fetches the latest stable release metadata using the configured mirror
  /// strategy and automatic failover across Gitee/jsDelivr/GitHub sources.
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  });

  /// Fetches and parses `SHA256SUMS.txt` when an asset's `sha256` was not
  /// already embedded in `latest.json`.
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  });

  /// Downloads [asset] to [targetFilePath] across candidate routes and verifies
  /// its SHA-256 digest against [expectedSha256] inside a background Isolate.
  ///
  /// Implementations MUST fail closed when [expectedSha256] is invalid or
  /// verification fails across all candidate routes.
  Future<({String filePath, String verifiedSha256, String sourceLabel})>
  downloadAndVerifyAsset({
    required AppUpdateAsset asset,
    required String targetFilePath,
    required String expectedSha256,
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    CancellationToken? cancelToken,
  });
}

/// Zero-plugin native host bridge over `com.pureread.app/update`.
abstract interface class AppUpdatePlatformBridge {
  /// Reads native host version, ABI list, install permission, and executable path.
  Future<AppRuntimeInfo> getRuntimeInfo();

  /// Opens an `https://` URL in the OS default browser.
  Future<bool> openExternalUrl(String url);

  /// Launches the Android system package installer for a verified local APK.
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath);

  /// Opens Android's "Install unknown apps" permission page for PureRead.
  Future<bool> openUnknownSourcesSettings();

  /// Spawns the detached Windows updater PowerShell script (with optional UAC).
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  });

  /// Reveals a local downloaded file in the OS file manager (Windows Explorer).
  Future<bool> revealFileInExplorer(String filePath);

  /// Requests graceful window closure so OS locks on binaries/DB are released.
  Future<void> requestAppExit();
}

/// Validates and normalizes an update endpoint or proxy URL.
///
/// Enforces `https://` in production; loopback `http://` (`127.0.0.1`,
/// `localhost`, `::1`) is accepted only when [allowLoopbackHttp] is true for tests.
String? normalizeUpdateEndpointUrl(
  String raw, {
  bool allowLoopbackHttp = false,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;

  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') {
    return uri.toString();
  }
  if (allowLoopbackHttp && scheme == 'http' && _isLoopbackHost(uri.host)) {
    return uri.toString();
  }
  return null;
}

/// Returns true if [raw] is a valid 64-character hexadecimal SHA-256 digest.
bool isValidSha256Hex(String? raw) {
  if (raw == null) return false;
  return _sha256HexPattern.hasMatch(raw.trim());
}

/// Parses `SHA256SUMS.txt` content (`<hex>  <filename>` or `<hex> *<filename>`)
/// into a `{normalizedBasename: lowercaseHex}` lookup table.
Map<String, String> parseSha256Sums(String rawContent) {
  final result = <String, String>{};
  final lines = rawContent.split(RegExp(r'\r?\n'));
  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final match = _sha256LinePattern.firstMatch(line);
    if (match == null) continue;

    final hex = match.group(1)!.toLowerCase();
    var fileName = match.group(2)!.trim();
    if (fileName.startsWith('*')) {
      fileName = fileName.substring(1).trim();
    }
    fileName = fileName.replaceAll(r'\', '/');
    if (fileName.contains('/')) {
      fileName = fileName.substring(fileName.lastIndexOf('/') + 1);
    }
    if (fileName.isNotEmpty) {
      result[fileName] = hex;
      result[fileName.toLowerCase()] = hex;
    }
  }
  return Map<String, String>.unmodifiable(result);
}

/// Selects the matching downloadable installer asset for the current [runtime].
AppUpdateAsset? selectMatchingUpdateAsset(
  AppUpdateRelease release,
  AppRuntimeInfo runtime,
) {
  final assets = release.assets;
  if (assets.isEmpty) return null;

  switch (runtime.platform) {
    case AppTargetPlatform.windows:
      for (final asset in assets) {
        if (asset.name.toLowerCase() == 'pureread-windows-x64.zip') {
          return asset;
        }
      }
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.endsWith('.zip') &&
            lower.contains('windows') &&
            (lower.contains('x64') || lower.contains('amd64'))) {
          return asset;
        }
      }
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.endsWith('.zip') && lower.contains('windows')) {
          return asset;
        }
      }
      return null;

    case AppTargetPlatform.android:
      final abis = runtime.supportedAbis
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      for (final abi in abis) {
        final exactName = 'pureread-android-$abi.apk';
        for (final asset in assets) {
          if (asset.name.toLowerCase() == exactName) {
            return asset;
          }
        }
        for (final asset in assets) {
          final lower = asset.name.toLowerCase();
          if (lower.endsWith('.apk') && lower.contains(abi)) {
            return asset;
          }
        }
      }
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower == 'pureread-android.apk' ||
            lower == 'pureread-android-universal.apk') {
          return asset;
        }
      }
      final apkAssets = assets
          .where((a) => a.name.toLowerCase().endsWith('.apk'))
          .toList(growable: false);
      if (apkAssets.length == 1) {
        return apkAssets.first;
      }
      return null;

    case AppTargetPlatform.unsupported:
      return null;
  }
}

/// Builds a proxied URL given a [proxyPrefix] (either path-append like
/// `https://gh-proxy.com/` or query-style like `https://p.example.com/?url=`).
String? buildProxiedUrl(
  String proxyPrefix,
  String targetUrl, {
  bool allowLoopbackHttp = false,
}) {
  final normalizedProxy = normalizeUpdateEndpointUrl(
    proxyPrefix,
    allowLoopbackHttp: allowLoopbackHttp,
  );
  final normalizedTarget = normalizeUpdateEndpointUrl(
    targetUrl,
    allowLoopbackHttp: allowLoopbackHttp,
  );
  if (normalizedProxy == null || normalizedTarget == null) return null;
  if (normalizedTarget.startsWith(normalizedProxy)) {
    return normalizedTarget;
  }

  final proxyUri = Uri.parse(normalizedProxy);
  final targetUri = Uri.parse(normalizedTarget);
  if (proxyUri.host.toLowerCase() == targetUri.host.toLowerCase() &&
      proxyUri.port == targetUri.port) {
    return null;
  }

  if (normalizedProxy.endsWith('=') || normalizedProxy.endsWith('/')) {
    return '$normalizedProxy$normalizedTarget';
  }
  return '$normalizedProxy/$normalizedTarget';
}

/// Returns whether [rawUrl] points to a custom manifest JSON file rather than
/// a proxy prefix.
bool isManifestJsonEndpoint(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null) return false;
  return uri.path.toLowerCase().endsWith('.json');
}

/// Generates ordered, deduplicated download route candidates for [asset].
List<UpdateDownloadCandidate> buildCandidateDownloadUrls({
  required AppUpdateAsset asset,
  required UpdateMirrorSettings mirrorSettings,
  List<String> dynamicProxies = const <String>[],
  List<String> fallbackProxies = const <String>[],
  bool allowLoopbackHttp = false,
}) {
  final candidates = <UpdateDownloadCandidate>[];
  final seen = <String>{};

  void addCandidate(String? rawUrl, String label, {required bool isMirror}) {
    if (rawUrl == null) return;
    final normalized = normalizeUpdateEndpointUrl(
      rawUrl,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    if (normalized == null || !seen.add(normalized)) return;
    candidates.add(
      UpdateDownloadCandidate(
        url: normalized,
        sourceLabel: label,
        isMirror: isMirror,
      ),
    );
  }

  final customRaw = mirrorSettings.customMirrorUrl.trim();
  final customNormalized = normalizeUpdateEndpointUrl(
    customRaw,
    allowLoopbackHttp: allowLoopbackHttp,
  );

  void addProxiedGithubUrl(String proxyPrefix, String label) {
    if (!_shouldWrapWithGithubProxy(
      asset.downloadUrl,
      allowLoopbackHttp: allowLoopbackHttp,
    )) {
      return;
    }
    final proxied = buildProxiedUrl(
      proxyPrefix,
      asset.downloadUrl,
      allowLoopbackHttp: allowLoopbackHttp,
    );
    addCandidate(proxied, label, isMirror: true);
  }

  void addMirrorUrls() {
    final giteeMirrors = <String>[];
    final otherMirrors = <String>[];
    for (final raw in asset.mirrorUrls) {
      final normalized = normalizeUpdateEndpointUrl(
        raw,
        allowLoopbackHttp: allowLoopbackHttp,
      );
      if (normalized == null) continue;
      final host = Uri.parse(normalized).host.toLowerCase();
      if (host == 'gitee.com' || host.endsWith('.gitee.com')) {
        giteeMirrors.add(normalized);
      } else {
        otherMirrors.add(normalized);
      }
    }
    for (final url in giteeMirrors) {
      addCandidate(url, 'Gitee 国内镜像', isMirror: true);
    }
    for (final url in otherMirrors) {
      final host = Uri.parse(url).host;
      addCandidate(url, '镜像直链 ($host)', isMirror: true);
    }
  }

  void addCustomRoute() {
    if (customNormalized == null) return;
    if (isManifestJsonEndpoint(customNormalized)) {
      final manifestUri = Uri.parse(customNormalized);
      final siblingUrl = manifestUri.resolve(asset.name).toString();
      addCandidate(
        siblingUrl,
        '自定义镜像 (${manifestUri.host})',
        isMirror: true,
      );
    } else {
      final proxyHost = Uri.parse(customNormalized).host;
      addProxiedGithubUrl(customNormalized, '自定义代理 ($proxyHost)');
    }
  }

  switch (mirrorSettings.mode) {
    case UpdateMirrorMode.officialOnly:
      addCandidate(
        asset.downloadUrl,
        _officialLabelForUrl(asset.downloadUrl),
        isMirror: false,
      );
      return List<UpdateDownloadCandidate>.unmodifiable(candidates);

    case UpdateMirrorMode.custom:
      addCustomRoute();
      addMirrorUrls();
      addCandidate(
        asset.downloadUrl,
        _officialLabelForUrl(asset.downloadUrl),
        isMirror: false,
      );
      return List<UpdateDownloadCandidate>.unmodifiable(candidates);

    case UpdateMirrorMode.auto:
      addMirrorUrls();
      addCustomRoute();
      for (final proxy in dynamicProxies) {
        final uri = Uri.tryParse(proxy.trim());
        final host = (uri != null && uri.host.isNotEmpty) ? uri.host : '加速代理';
        addProxiedGithubUrl(proxy, '加速代理 ($host)');
      }
      for (final proxy in fallbackProxies) {
        final uri = Uri.tryParse(proxy.trim());
        final host = (uri != null && uri.host.isNotEmpty) ? uri.host : '备用代理';
        addProxiedGithubUrl(proxy, '备用代理 ($host)');
      }
      addCandidate(
        asset.downloadUrl,
        _officialLabelForUrl(asset.downloadUrl),
        isMirror: false,
      );
      return List<UpdateDownloadCandidate>.unmodifiable(candidates);
  }
}

final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _sha256LinePattern = RegExp(
  r'^([0-9a-fA-F]{64})\s+\*?(.+)$',
);

bool _isLoopbackHost(String host) {
  final lower = host.toLowerCase();
  return lower == '127.0.0.1' || lower == 'localhost' || lower == '::1';
}

bool _shouldWrapWithGithubProxy(
  String rawUrl, {
  required bool allowLoopbackHttp,
}) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.host.isEmpty) return false;
  final host = uri.host.toLowerCase();
  if (host == 'github.com' ||
      host.endsWith('.github.com') ||
      host.endsWith('.githubusercontent.com')) {
    return true;
  }
  if (allowLoopbackHttp && _isLoopbackHost(host)) {
    return true;
  }
  return false;
}

String _officialLabelForUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  final host = uri?.host.toLowerCase() ?? '';
  if (host == 'gitee.com' || host.endsWith('.gitee.com')) {
    return 'Gitee 官方源';
  }
  if (host.contains('github')) {
    return 'GitHub 官方直连';
  }
  return host.isEmpty ? '官方直连' : '直连 ($host)';
}
