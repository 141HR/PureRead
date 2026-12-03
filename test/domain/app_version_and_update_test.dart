import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/domain/domain.dart';

void main() {
  group('AppVersion', () {
    test('parses standard, prefixed, prerelease, and build-metadata strings', () {
      final v1 = AppVersion.parse('0.6.0+6');
      expect(v1.major, 0);
      expect(v1.minor, 6);
      expect(v1.patch, 0);
      expect(v1.buildMetadata, '6');
      expect(v1.isPrerelease, isFalse);
      expect(v1.canonical, '0.6.0');
      expect(v1.displayTag, 'v0.6.0');
      expect(v1.fullDisplay, 'v0.6.0+6');

      final v2 = AppVersion.parse('V1.2.3-beta.10+2006');
      expect(v2.major, 1);
      expect(v2.minor, 2);
      expect(v2.patch, 3);
      expect(v2.preRelease, ['beta', '10']);
      expect(v2.isPrerelease, isTrue);
      expect(v2.displayTag, 'v1.2.3-beta.10');

      final short = AppVersion.parse('2.5');
      expect(short.canonical, '2.5.0');

      expect(AppVersion.tryParse(''), isNull);
      expect(AppVersion.tryParse('v'), isNull);
      expect(AppVersion.tryParse('1.0.0-'), isNull);
      expect(AppVersion.tryParse('abc'), isNull);
    });

    test('follows SemVer 2.0.0 precedence and ignores split-APK build metadata', () {
      final base = AppVersion.parse('0.6.0+6');
      final splitAbiSameRelease = AppVersion.parse('0.6.0+2006');
      final nextRelease = AppVersion.parse('v0.7.0');
      final alpha = AppVersion.parse('0.7.0-alpha.1');
      final beta2 = AppVersion.parse('0.7.0-beta.2');
      final beta10 = AppVersion.parse('0.7.0-beta.10');

      expect(base.compareTo(splitAbiSameRelease), 0);
      expect(splitAbiSameRelease.isNewerThan(base), isFalse);
      expect(nextRelease.isNewerThan(base), isTrue);
      expect(nextRelease.isNewerThan(beta10), isTrue);
      expect(beta10.isNewerThan(beta2), isTrue);
      expect(beta2.isNewerThan(alpha), isTrue);
    });
  });

  group('SHA256 & URL Helpers', () {
    test('parseSha256Sums handles standard and binary formats', () {
      const hexWin =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      const hexApk =
          'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
      const content = '''
# comment
$hexWin  ./dist/pureread-windows-x64.zip
$hexApk *pureread-android-arm64-v8a.apk
invalid-line
''';

      final parsed = parseSha256Sums(content);
      expect(parsed['pureread-windows-x64.zip'], hexWin);
      expect(parsed['pureread-android-arm64-v8a.apk'], hexApk);
      expect(isValidSha256Hex(hexWin.toUpperCase()), isTrue);
      expect(isValidSha256Hex('not-hex'), isFalse);
    });

    test('normalizeUpdateEndpointUrl enforces https outside loopback override', () {
      expect(
        normalizeUpdateEndpointUrl(' https://gitee.com/rui141/PureRead '),
        'https://gitee.com/rui141/PureRead',
      );
      expect(
        normalizeUpdateEndpointUrl('http://insecure.example.com/latest.json'),
        isNull,
      );
      expect(
        normalizeUpdateEndpointUrl(
          'http://127.0.0.1:8080/latest.json',
          allowLoopbackHttp: false,
        ),
        isNull,
      );
      expect(
        normalizeUpdateEndpointUrl(
          'http://127.0.0.1:8080/latest.json',
          allowLoopbackHttp: true,
        ),
        'http://127.0.0.1:8080/latest.json',
      );
    });
  });

  group('Asset Matching & Mirror Candidate Ordering', () {
    final release = AppUpdateRelease(
      tagName: 'v0.7.0',
      version: AppVersion.parse('0.7.0'),
      name: 'PureRead v0.7.0',
      body: 'notes',
      htmlUrl: 'https://github.com/141HR/PureRead/releases/tag/v0.7.0',
      assets: const <AppUpdateAsset>[
        AppUpdateAsset(
          name: 'pureread-windows-x64.zip',
          downloadUrl:
              'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-windows-x64.zip',
          mirrorUrls: <String>[
            'https://gitee.com/rui141/PureRead/releases/download/v0.7.0/pureread-windows-x64.zip',
            'https://dl.example.com/pureread-windows-x64.zip',
          ],
        ),
        AppUpdateAsset(
          name: 'pureread-android-armeabi-v7a.apk',
          downloadUrl:
              'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-android-armeabi-v7a.apk',
        ),
        AppUpdateAsset(
          name: 'pureread-android-arm64-v8a.apk',
          downloadUrl:
              'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-android-arm64-v8a.apk',
        ),
      ],
    );

    test('selectMatchingUpdateAsset matches Windows x64 and Android ABI order', () {
      final winAsset = selectMatchingUpdateAsset(
        release,
        AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.windows,
          supportedAbis: const <String>['x64'],
        ),
      );
      expect(winAsset?.name, 'pureread-windows-x64.zip');

      final arm64Asset = selectMatchingUpdateAsset(
        release,
        AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.android,
          supportedAbis: const <String>['arm64-v8a', 'armeabi-v7a'],
        ),
      );
      expect(arm64Asset?.name, 'pureread-android-arm64-v8a.apk');

      final v7Fallback = selectMatchingUpdateAsset(
        release,
        AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.android,
          supportedAbis: const <String>['x86', 'armeabi-v7a'],
        ),
      );
      expect(v7Fallback?.name, 'pureread-android-armeabi-v7a.apk');
    });

    test('buildCandidateDownloadUrls orders domestic mirrors, proxies, and official URLs', () {
      final asset = release.assets.first;

      final autoCandidates = buildCandidateDownloadUrls(
        asset: asset,
        mirrorSettings: const UpdateMirrorSettings(mode: UpdateMirrorMode.auto),
        dynamicProxies: const <String>['https://dyn-proxy.example.com/'],
        fallbackProxies: const <String>['https://gh-proxy.com/'],
      );
      expect(autoCandidates.map((c) => c.sourceLabel).toList(), <String>[
        'Gitee 国内镜像',
        '镜像直链 (dl.example.com)',
        '加速代理 (dyn-proxy.example.com)',
        '备用代理 (gh-proxy.com)',
        'GitHub 官方直连',
      ]);
      expect(
        autoCandidates.any((c) => c.url.contains('gh-proxy.com/https://gitee.com')),
        isFalse,
      );

      final officialCandidates = buildCandidateDownloadUrls(
        asset: asset,
        mirrorSettings: const UpdateMirrorSettings(
          mode: UpdateMirrorMode.officialOnly,
        ),
        dynamicProxies: const <String>['https://dyn-proxy.example.com/'],
      );
      expect(officialCandidates, hasLength(1));
      expect(officialCandidates.first.sourceLabel, 'GitHub 官方直连');

      final customCandidates = buildCandidateDownloadUrls(
        asset: asset,
        mirrorSettings: const UpdateMirrorSettings(
          mode: UpdateMirrorMode.custom,
          customMirrorUrl: 'https://my-worker.example.com/',
        ),
      );
      expect(customCandidates.first.sourceLabel, '自定义代理 (my-worker.example.com)');
      expect(
        customCandidates.first.url,
        'https://my-worker.example.com/${asset.downloadUrl}',
      );
    });
  });
}
