import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/update/update.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';

class _FakeUpdateRepository implements AppUpdateRepository {
  int fetchCalls = 0;
  AppUpdateRelease? releaseToReturn;
  Object? fetchError;
  List<int> downloadBytes = const <int>[1, 2, 3, 4, 5, 6];
  String downloadSourceLabel = 'Gitee 国内镜像';

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) async {
    fetchCalls++;
    if (fetchError != null) throw fetchError!;
    return releaseToReturn!;
  }

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) async => const <String, String>{};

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
    onProgress?.call(
      AppUpdateDownloadProgress(
        receivedBytes: downloadBytes.length ~/ 2,
        totalBytes: downloadBytes.length,
        sourceLabel: downloadSourceLabel,
        url: asset.downloadUrl,
      ),
    );
    await File(targetFilePath).parent.create(recursive: true);
    await File(targetFilePath).writeAsBytes(downloadBytes, flush: true);
    onProgress?.call(
      AppUpdateDownloadProgress(
        receivedBytes: downloadBytes.length,
        totalBytes: downloadBytes.length,
        sourceLabel: downloadSourceLabel,
        url: asset.downloadUrl,
      ),
    );
    return (
      filePath: targetFilePath,
      verifiedSha256: expectedSha256.toLowerCase(),
      sourceLabel: downloadSourceLabel,
    );
  }
}

class _FakeUpdateBridge implements AppUpdatePlatformBridge {
  AppRuntimeInfo runtimeInfo;
  int androidInstallCalls = 0;
  AppUpdateInstallOutcome nextAndroidOutcome = AppUpdateInstallOutcome.launched;
  bool openedUnknownSources = false;
  String? revealedPath;

  _FakeUpdateBridge({required this.runtimeInfo});

  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async => runtimeInfo;

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async {
    androidInstallCalls++;
    return AppUpdateInstallResult(outcome: nextAndroidOutcome);
  }

  @override
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  }) async =>
      const AppUpdateInstallResult(outcome: AppUpdateInstallOutcome.launched);

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<bool> openUnknownSourcesSettings() async {
    openedUnknownSources = true;
    return true;
  }

  @override
  Future<void> requestAppExit() async {}

  @override
  Future<bool> revealFileInExplorer(String filePath) async {
    revealedPath = filePath;
    return true;
  }
}

class _FakeThemeSettingsRepo implements ThemeRepository {
  final Map<String, AppSetting> settings = <String, AppSetting>{};

  @override
  Future<AppSetting?> getSetting(String key) async => settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async {
    settings[setting.key] = setting;
  }

  @override
  Future<void> deleteTheme(String themeId) async {}

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => null;

  @override
  Future<List<ReaderTheme>> listThemes() async => buildDefaultReaderThemes();

  @override
  Future<void> saveTheme(ReaderTheme theme) async {}

  @override
  Stream<List<ReaderTheme>> watchThemes() =>
      Stream<List<ReaderTheme>>.value(buildDefaultReaderThemes());
}

void main() {
  group('AppUpdateController', () {
    test('defaults autoCheckOnLaunch to false and checks/downloads/installs on Android', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_ctrl_');
      addTearDown(() => tempDir.delete(recursive: true));

      final bytes = List<int>.generate(64, (i) => i);
      final sha = JsCryptoHelpers.digestHex(bytes, 'SHA-256');

      final repo = _FakeUpdateRepository()
        ..downloadBytes = bytes
        ..releaseToReturn = AppUpdateRelease(
          tagName: 'v0.7.0',
          version: AppVersion.parse('0.7.0'),
          name: 'PureRead v0.7.0',
          body: 'Bug fixes',
          htmlUrl: 'https://gitee.com/rui141/PureRead/releases/tag/v0.7.0',
          manifestSourceLabel: 'Gitee 国内清单',
          assets: <AppUpdateAsset>[
            AppUpdateAsset(
              name: 'pureread-android-arm64-v8a.apk',
              downloadUrl:
                  'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-android-arm64-v8a.apk',
              sizeBytes: bytes.length,
              sha256: sha,
            ),
          ],
        );
      final bridge = _FakeUpdateBridge(
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.6.0+6'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.android,
          supportedAbis: const <String>['arm64-v8a'],
        ),
      );
      final themeRepo = _FakeThemeSettingsRepo();

      final container = ProviderContainer(
        overrides: [
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdatePlatformBridgeProvider.overrideWithValue(bridge),
          themeRepositoryProvider.overrideWithValue(themeRepo),
          updatesCacheDirProvider.overrideWithValue(() async => tempDir),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(appUpdateControllerProvider.notifier);
      await controller.ensureInitialized();

      var state = container.read(appUpdateControllerProvider);
      expect(state.autoCheckOnLaunch, isFalse);
      expect(repo.fetchCalls, 0);

      // Persist settings changes
      await controller.setAutoCheckOnLaunch(true);
      expect(themeRepo.settings[kUpdateAutoCheckSettingKey]?.value, 'true');

      final invalidErr = await controller.saveCustomMirrorUrl(
        'http://not-https.example.com/',
      );
      expect(invalidErr, isNotNull);
      expect(themeRepo.settings[kUpdateCustomMirrorUrlSettingKey], isNull);

      final validErr = await controller.saveCustomMirrorUrl(
        'https://mirror.example.com/',
      );
      expect(validErr, isNull);
      await controller.setMirrorMode(UpdateMirrorMode.custom);
      expect(
        themeRepo.settings[kUpdateMirrorModeSettingKey]?.value,
        'custom',
      );

      // Check for updates
      final checkResult = await controller.checkForUpdates();
      expect(checkResult?.hasUpdate, isTrue);
      state = container.read(appUpdateControllerProvider);
      expect(state.phase, AppUpdatePhase.available);
      expect(state.matchedAsset?.name, 'pureread-android-arm64-v8a.apk');

      // Download & verify
      final ok = await controller.downloadUpdate();
      expect(ok, isTrue);
      state = container.read(appUpdateControllerProvider);
      expect(state.phase, AppUpdatePhase.readyToInstall);
      expect(state.verifiedSha256, sha);
      expect(File(state.downloadedFilePath!).existsSync(), isTrue);

      // Android permissionRequired -> authorize -> retry launch
      bridge.nextAndroidOutcome = AppUpdateInstallOutcome.permissionRequired;
      final permRes = await controller.installDownloadedUpdate();
      expect(permRes.outcome, AppUpdateInstallOutcome.permissionRequired);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.permissionRequired,
      );

      await controller.openUnknownSourcesSettings();
      expect(bridge.openedUnknownSources, isTrue);

      bridge.nextAndroidOutcome = AppUpdateInstallOutcome.launched;
      final launchRes = await controller.installDownloadedUpdate();
      expect(launchRes.outcome, AppUpdateInstallOutcome.launched);
      expect(bridge.androidInstallCalls, 2);

      // Re-checking detects verified local cache immediately.
      final secondCheck = await controller.checkForUpdates();
      expect(secondCheck?.hasUpdate, isTrue);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.readyToInstall,
      );
      expect(
        container.read(appUpdateControllerProvider).activeDownloadSourceLabel,
        '本地已校验缓存',
      );

      // Skip tag suppresses prompt on silent check.
      await controller.skipCurrentRelease();
      expect(
        themeRepo.settings[kUpdateSkippedTagSettingKey]?.value,
        'v0.7.0',
      );
      await controller.checkForUpdates(silent: true);
      expect(
        container.read(appUpdateControllerProvider).hasUnhandledPrompt,
        isFalse,
      );
    });

    test('fails closed when asset lacks valid SHA-256 and silently ignores network failure during startup check', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_fail_');
      addTearDown(() => tempDir.delete(recursive: true));

      final repo = _FakeUpdateRepository()
        ..fetchError = const NetworkFailure(message: 'Network down');
      final bridge = _FakeUpdateBridge(
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.windows,
          supportedAbis: const <String>['x64'],
          executablePath: p.join(tempDir.path, 'pureread.exe'),
          pid: 100,
        ),
      );
      final themeRepo = _FakeThemeSettingsRepo();

      final container = ProviderContainer(
        overrides: [
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdatePlatformBridgeProvider.overrideWithValue(bridge),
          themeRepositoryProvider.overrideWithValue(themeRepo),
          updatesCacheDirProvider.overrideWithValue(() async => tempDir),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(appUpdateControllerProvider.notifier);
      await controller.ensureInitialized();

      // Silent network failure stays idle with no error banner.
      final silentRes = await controller.checkForUpdates(silent: true);
      expect(silentRes, isNull);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.idle,
      );
      expect(container.read(appUpdateControllerProvider).errorMessage, isNull);

      // Release without SHA-256 blocks download cleanly.
      repo.fetchError = null;
      repo.releaseToReturn = AppUpdateRelease(
        tagName: 'v0.7.0',
        version: AppVersion.parse('0.7.0'),
        name: 'PureRead v0.7.0',
        body: '',
        htmlUrl: 'https://github.com/141HR/PureRead/releases/tag/v0.7.0',
        assets: const <AppUpdateAsset>[
          AppUpdateAsset(
            name: 'pureread-windows-x64.zip',
            downloadUrl:
                'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-windows-x64.zip',
          ),
        ],
      );

      await controller.checkForUpdates();
      final downloaded = await controller.downloadUpdate();
      expect(downloaded, isFalse);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.error,
      );
      expect(
        container.read(appUpdateControllerProvider).errorMessage,
        contains('SHA-256'),
      );
    });
  });
}
