import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';
import 'package:pureread/infrastructure/update/update.dart';

String _computeSyncSha256Hex(List<int> bytes) {
  final digest = Sha256Digest()..add(bytes);
  return digest.finishHex();
}

void main() {

  group('Streaming Sha256Digest', () {
    test('matches NIST vectors across odd chunk boundaries and large files', () async {
      expect(
        _computeSyncSha256Hex(const <int>[]),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        _computeSyncSha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );

      final incremental = Sha256Digest()
        ..add(utf8.encode('a'))
        ..add(utf8.encode('b'))
        ..add(utf8.encode('c'));
      expect(
        incremental.finishHex(),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );

      final payload = Uint8List.fromList(
        List<int>.generate(1024 * 1024 + 137, (i) => (i * 31) & 0xFF),
      );
      final expectedHex = JsCryptoHelpers.digestHex(payload, 'SHA-256');
      final tempDir = await Directory.systemTemp.createTemp('pureread_sha_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final testFile = File(p.join(tempDir.path, 'payload.bin'));
      await testFile.writeAsBytes(payload, flush: true);

      final fileHex = await computeFileSha256Hex(testFile.path);
      expect(fileHex, expectedHex);
    });
  });

  group('MultiSourceUpdateClient (loopback E2E)', () {
    test('fails over across manifest sources, skips prereleases, fails over on HTML/tampered mirrors, and caches verified file', () async {
      final payloadBytes = Uint8List.fromList(
        List<int>.generate(256 * 1024, (i) => (i * 7 + 3) & 0xFF),
      );
      final validSha256 = _computeSyncSha256Hex(payloadBytes);
      final tamperedBytes = Uint8List.fromList(
        List<int>.from(payloadBytes)..[100] ^= 0xFF,
      );

      var mirrorHits = 0;
      var badProxyHits = 0;
      var goodSourceHits = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';

      server.listen((req) async {
        final path = req.uri.path;
        if (path == '/fail-manifest') {
          req.response.statusCode = 502;
          await req.response.close();
          return;
        }
        if (path == '/prerelease-manifest') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'tag_name': 'v0.8.0-beta.1',
                'prerelease': true,
                'assets': <Object>[],
              }),
            );
          await req.response.close();
          return;
        }
        if (path == '/latest.json') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'schemaVersion': 1,
                'tagName': 'v0.7.0',
                'version': '0.7.0',
                'name': 'PureRead v0.7.0',
                'htmlUrl': 'https://gitee.com/rui141/PureRead/releases/tag/v0.7.0',
                'body': 'Release notes',
                'assets': [
                  {
                    'name': 'pureread-windows-x64.zip',
                    'size': payloadBytes.length,
                    'sha256': validSha256,
                    'downloadUrl': '$base/good/pureread-windows-x64.zip',
                    'mirrorUrls': [
                      '$base/html-mirror/pureread-windows-x64.zip',
                      '$base/tampered-mirror/pureread-windows-x64.zip',
                    ],
                  },
                ],
              }),
            );
          await req.response.close();
          return;
        }
        if (path.startsWith('/html-mirror/')) {
          mirrorHits++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.html
            ..write('<html><body>Login Required</body></html>');
          await req.response.close();
          return;
        }
        if (path.startsWith('/tampered-mirror/')) {
          badProxyHits++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.binary
            ..add(tamperedBytes);
          await req.response.close();
          return;
        }
        if (path.startsWith('/good/')) {
          goodSourceHits++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.binary
            ..headers.set(HttpHeaders.contentLengthHeader, payloadBytes.length)
            ..add(payloadBytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final client = MultiSourceUpdateClient(
        allowLoopbackHttp: true,
        metadataTimeout: const Duration(seconds: 3),
        defaultDownloadProxies: const <String>[],
        manifestSources: <ManifestSourceEndpoint>[
          (label: 'Down Node', url: '$base/fail-manifest'),
          (label: 'Prerelease Node', url: '$base/prerelease-manifest'),
          (label: 'Healthy CDN', url: '$base/latest.json'),
        ],
      );
      addTearDown(client.close);

      final release = await client.fetchLatestRelease();
      expect(release.tagName, 'v0.7.0');
      expect(release.manifestSourceLabel, 'Healthy CDN');
      expect(release.assets, hasLength(1));

      final tempDir = await Directory.systemTemp.createTemp('pureread_dl_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final targetPath = p.join(tempDir.path, 'pureread-windows-x64.zip');

      final progressEvents = <AppUpdateDownloadProgress>[];
      final res = await client.downloadAndVerifyAsset(
        asset: release.assets.first,
        targetFilePath: targetPath,
        expectedSha256: validSha256,
        onProgress: progressEvents.add,
      );

      expect(mirrorHits, 1);
      expect(badProxyHits, 1);
      expect(goodSourceHits, 1);
      expect(res.filePath, targetPath);
      expect(res.verifiedSha256, validSha256);
      expect(File(targetPath).existsSync(), isTrue);
      expect(File('$targetPath.part').existsSync(), isFalse);
      expect(progressEvents, isNotEmpty);

      // Re-downloading verifies local cache and skips network transfer.
      final cachedRes = await client.downloadAndVerifyAsset(
        asset: release.assets.first,
        targetFilePath: targetPath,
        expectedSha256: validSha256,
      );
      expect(cachedRes.sourceLabel, '本地已校验缓存');
      expect(goodSourceHits, 1);
    });

    test('supports custom proxy forwarding and cancels cleanly with .part cleanup', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';

      final proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxyServer.close(force: true));
      final proxyBase = 'http://127.0.0.1:${proxyServer.port}/';

      final releaseHold = Completer<void>();
      addTearDown(() {
        if (!releaseHold.isCompleted) {
          releaseHold.complete();
        }
      });

      var proxyServedManifest = false;
      proxyServer.listen((req) async {
        final rawPath = req.uri.path.substring(1);
        if (rawPath.startsWith('http://127.0.0.1:${server.port}/manifest.json')) {
          proxyServedManifest = true;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'schemaVersion': 1,
                'tagName': 'v0.7.0',
                'version': '0.7.0',
                'assets': [
                  {
                    'name': 'pureread-android-arm64-v8a.apk',
                    'size': 2000000,
                    'sha256':
                        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                    'downloadUrl': '$base/slow.apk',
                  },
                ],
              }),
            );
          await req.response.close();
          return;
        }
        // Slow chunked download to test cancellation mid-transfer.
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.binary
          ..headers.set(HttpHeaders.contentLengthHeader, 1024 * 1024);
        req.response.add(Uint8List(16 * 1024));
        await req.response.flush();
        await releaseHold.future;
        try {
          await req.response.close();
        } catch (_) {}
      });

      final client = MultiSourceUpdateClient(
        allowLoopbackHttp: true,
        rawGithubManifestUrl: '$base/manifest.json',
        manifestSources: const <ManifestSourceEndpoint>[],
      );
      addTearDown(client.close);

      final release = await client.fetchLatestRelease(
        mirrorSettings: UpdateMirrorSettings(
          mode: UpdateMirrorMode.custom,
          customMirrorUrl: proxyBase,
        ),
      );
      expect(proxyServedManifest, isTrue);
      expect(release.tagName, 'v0.7.0');

      final tempDir = await Directory.systemTemp.createTemp('pureread_cancel_');
      addTearDown(() => tempDir.delete(recursive: true));
      final targetPath = p.join(tempDir.path, 'slow.apk');
      final cancelToken = CancellationToken();

      await expectLater(
        () => client.downloadAndVerifyAsset(
          asset: release.assets.first,
          targetFilePath: targetPath,
          expectedSha256: release.assets.first.sha256!,
          mirrorSettings: UpdateMirrorSettings(
            mode: UpdateMirrorMode.custom,
            customMirrorUrl: proxyBase,
          ),
          cancelToken: cancelToken,
          onProgress: (_) => cancelToken.cancel(),
        ),
        throwsA(isA<CancelledFailure>()),
      );
      if (!releaseHold.isCompleted) {
        releaseHold.complete();
      }
      expect(File('$targetPath.part').existsSync(), isFalse);
      expect(File(targetPath).existsSync(), isFalse);
    });
  });

  group('WindowsUpdateInstaller', () {
    Future<String> writeTestZip(
      Directory dir,
      String fileName,
      List<ArchiveFile> files,
    ) async {
      final archive = Archive();
      for (final f in files) {
        archive.addFile(f);
      }
      final bytes = ZipEncoder().encode(archive);
      final outPath = p.join(dir.path, fileName);
      await File(outPath).writeAsBytes(bytes, flush: true);
      return outPath;
    }

    test('extracts valid bundle and rejects zip-slip or portable paths', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_win_zip_');
      addTearDown(() => tempDir.delete(recursive: true));

      final goodZip = await writeTestZip(tempDir, 'good.zip', <ArchiveFile>[
        ArchiveFile.string('pureread.exe', 'MZ_FAKE_BINARY'),
        ArchiveFile.string('data/flutter_assets/test.txt', 'hello'),
      ]);
      final stagingDir = Directory(p.join(tempDir.path, 'staged'));
      await WindowsUpdateInstaller.extractZipSafely(
        zipPath: goodZip,
        stagingDirPath: stagingDir.path,
      );
      expect(File(p.join(stagingDir.path, 'pureread.exe')).existsSync(), isTrue);
      expect(
        File(
          p.join(stagingDir.path, 'data', 'flutter_assets', 'test.txt'),
        ).readAsStringSync(),
        'hello',
      );

      final evilZip = await writeTestZip(tempDir, 'evil.zip', <ArchiveFile>[
        ArchiveFile.string('../escape.txt', 'bad'),
        ArchiveFile.string('pureread.exe', 'MZ'),
      ]);
      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: evilZip,
          stagingDirPath: p.join(tempDir.path, 'evil_staged'),
        ),
        throwsA(isA<FileAccessFailure>()),
      );
      expect(File(p.join(tempDir.path, 'escape.txt')).existsSync(), isFalse);

      final portableZip = await writeTestZip(tempDir, 'portable.zip', <ArchiveFile>[
        ArchiveFile.string('pureread.exe', 'MZ'),
        ArchiveFile.string('portable/data/db/pureread.db', 'overwrite'),
      ]);
      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: portableZip,
          stagingDirPath: p.join(tempDir.path, 'portable_staged'),
        ),
        throwsA(isA<FileAccessFailure>()),
      );
    });

    test('generates plan & BOM script, skips onBeforeExit when elevation declined, and calls it after launch', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_win_plan_');
      addTearDown(() => tempDir.delete(recursive: true));

      final installDir = Directory(p.join(tempDir.path, 'install'))..createSync();
      final updatesDir = Directory(p.join(tempDir.path, 'updates'))..createSync();
      final exeFile = File(p.join(installDir.path, 'pureread.exe'))
        ..writeAsStringSync('OLD_EXE');
      final zipPath = await writeTestZip(tempDir, 'release.zip', <ArchiveFile>[
        ArchiveFile.string('pureread.exe', 'NEW_EXE_BINARY'),
        ArchiveFile.string('data/app.so', 'NEW_SO'),
      ]);

      const installer = WindowsUpdateInstaller();
      var beforeExitCount = 0;

      final declinedBridge = _StubWinBridge(
        launchOutcome: AppUpdateInstallOutcome.elevationDeclined,
      );
      final declinedRes = await installer.prepareAndLaunch(
        zipPath: zipPath,
        targetVersion: AppVersion.parse('0.7.0'),
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.windows,
          executablePath: exeFile.path,
          pid: 4242,
        ),
        updatesDirPath: updatesDir.path,
        bridge: declinedBridge,
        onBeforeExit: () async {
          beforeExitCount++;
        },
      );
      expect(declinedRes.outcome, AppUpdateInstallOutcome.elevationDeclined);
      expect(beforeExitCount, 0);
      expect(declinedBridge.exitRequested, isFalse);

      final okBridge = _StubWinBridge(
        launchOutcome: AppUpdateInstallOutcome.launched,
      );
      final okRes = await installer.prepareAndLaunch(
        zipPath: zipPath,
        targetVersion: AppVersion.parse('0.7.0'),
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.6.0'),
          rawVersion: '0.6.0',
          platform: AppTargetPlatform.windows,
          executablePath: exeFile.path,
          pid: 4242,
        ),
        updatesDirPath: updatesDir.path,
        bridge: okBridge,
        onBeforeExit: () async {
          beforeExitCount++;
        },
      );
      expect(okRes.outcome, AppUpdateInstallOutcome.launched);
      expect(beforeExitCount, 1);
      expect(okBridge.exitRequested, isTrue);

      final planMap =
          jsonDecode(File(okBridge.lastConfigPath!).readAsStringSync())
              as Map<String, dynamic>;
      expect(planMap['pid'], 4242);
      expect(planMap['targetVersion'], 'v0.7.0');
      final psBytes = File(okBridge.lastScriptPath!).readAsBytesSync();
      expect(psBytes.sublist(0, 3), equals(<int>[0xEF, 0xBB, 0xBF]));

      // Consume rollback result & cleanup obsolete files.
      await File(
        p.join(updatesDir.path, WindowsUpdateInstaller.lastResultFileName),
      ).writeAsString(
        jsonEncode(<String, String>{
          'status': 'rolled_back',
          'targetVersion': 'v0.7.0',
          'error': 'File locked',
        }),
      );
      final last = await installer.consumeLastUpdateResult(updatesDir.path);
      expect(last?.isRolledBack, isTrue);
      expect(last?.errorMessage, 'File locked');
      expect(
        File(
          p.join(updatesDir.path, WindowsUpdateInstaller.lastResultFileName),
        ).existsSync(),
        isFalse,
      );

      final oldFile = File(p.join(updatesDir.path, 'v0.5.0_pureread-windows-x64.zip'))
        ..writeAsStringSync('old');
      final partFile = File(p.join(updatesDir.path, 'v0.7.0.zip.part'))
        ..writeAsStringSync('partial');
      await installer.cleanupObsoleteUpdateFiles(
        updatesDir.path,
        AppVersion.parse('0.6.0'),
      );
      expect(oldFile.existsSync(), isFalse);
      expect(partFile.existsSync(), isFalse);
      expect(Directory(p.join(updatesDir.path, 'work_v0.7.0')).existsSync(), isTrue);
    });
  });
}

class _StubWinBridge implements AppUpdatePlatformBridge {
  final AppUpdateInstallOutcome launchOutcome;
  String? lastScriptPath;
  String? lastConfigPath;
  bool exitRequested = false;

  _StubWinBridge({required this.launchOutcome});

  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async => AppRuntimeInfo.fallback();

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async =>
      const AppUpdateInstallResult(outcome: AppUpdateInstallOutcome.unsupported);

  @override
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  }) async {
    lastScriptPath = scriptPath;
    lastConfigPath = configPath;
    return AppUpdateInstallResult(outcome: launchOutcome);
  }

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<bool> openUnknownSourcesSettings() async => true;

  @override
  Future<void> requestAppExit() async {
    exitRequested = true;
  }

  @override
  Future<bool> revealFileInExplorer(String filePath) async => true;
}
