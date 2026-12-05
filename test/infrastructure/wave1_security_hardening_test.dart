import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/database/app_database.dart';
import 'package:pureread/infrastructure/database/drift_backup_repository.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';
import 'package:pureread/infrastructure/js/qjs_sandbox_runtime.dart';
import 'package:pureread/infrastructure/network/source_http_client.dart';
import 'package:pureread/infrastructure/storage/app_path_resolver.dart';
import 'package:pureread/infrastructure/update/windows_update_installer.dart';

class _StubHttpClientAdapter implements HttpClientAdapter {
  _StubHttpClientAdapter(this._onFetch);

  final Future<ResponseBody> Function(RequestOptions options) _onFetch;
  final List<Uri> requestedUris = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestedUris.add(options.uri);
    return _onFetch(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('SourceHttpClient security hardening', () {
    test('blocks localhost, loopback, decimal IPv4, link-local metadata, IPv6 loopback, and IPv4-mapped loopback while allowing RFC1918', () async {
      final adapter = _StubHttpClientAdapter((options) async {
        return ResponseBody.fromString('rfc1918-ok', 200);
      });
      final dio = Dio(
        BaseOptions(
          responseType: ResponseType.bytes,
          validateStatus: (status) => status != null && status < 500,
        ),
      )..httpClientAdapter = adapter;
      final client = SourceHttpClient(dio: dio, blockPrivateHosts: true);
      addTearDown(client.close);

      const blockedUrls = <String>[
        'http://localhost:8080/book',
        'http://127.0.0.1:8080/book',
        'http://2130706433/book',
        'http://169.254.169.254/latest/meta-data/',
        'http://[::1]:8080/book',
        'http://[::ffff:127.0.0.1]:8080/book',
      ];

      for (final url in blockedUrls) {
        await expectLater(
          () => client.request(url),
          throwsA(isA<NetworkFailure>()),
          reason: 'Expected SSRF block for $url',
        );
      }
      expect(adapter.requestedUris, isEmpty);

      // RFC1918 LAN endpoints stay permitted for self-hosted book sources.
      expect(SourceHttpClient.isPrivateHost('10.0.0.12'), isFalse);
      expect(SourceHttpClient.isPrivateHost('172.16.4.8'), isFalse);
      expect(SourceHttpClient.isPrivateHost('192.168.1.42'), isFalse);

      final lanRes = await client.request('http://192.168.1.42:8080/catalog');
      expect(lanRes.statusCode, 200);
      expect(lanRes.body, 'rfc1918-ok');
      expect(adapter.requestedUris, hasLength(1));
    });

    test(
      'blocks redirect hop pointing to loopback without issuing second request',
      () async {
        final adapter = _StubHttpClientAdapter((options) async {
          if (options.uri.host == 'public.example.com') {
            return ResponseBody.fromString(
              '',
              302,
              headers: <String, List<String>>{
                HttpHeaders.locationHeader: <String>[
                  'http://127.0.0.1:9000/internal',
                ],
              },
            );
          }
          return ResponseBody.fromString('should-not-reach', 200);
        });
        final dio = Dio(
          BaseOptions(
            responseType: ResponseType.bytes,
            validateStatus: (status) => status != null && status < 500,
          ),
        )..httpClientAdapter = adapter;
        final client = SourceHttpClient(dio: dio, blockPrivateHosts: true);
        addTearDown(client.close);

        await expectLater(
          () => client.request('https://public.example.com/start'),
          throwsA(
            isA<NetworkFailure>().having(
              (e) => e.message,
              'message',
              contains('127.0.0.1'),
            ),
          ),
        );
        expect(adapter.requestedUris.map((u) => u.toString()), <String>[
          'https://public.example.com/start',
        ]);
      },
    );

    test(
      'enforces maxResponseBytes against real loopback HttpServer',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          if (req.uri.path == '/small') {
            req.response
              ..statusCode = 200
              ..add(List<int>.filled(256, 0x41));
          } else {
            req.response
              ..statusCode = 200
              ..add(List<int>.filled(4096, 0x42));
          }
          await req.response.close();
        });

        final client = SourceHttpClient(
          blockPrivateHosts: false,
          maxResponseBytes: 1024,
        );
        addTearDown(client.close);

        final base = 'http://127.0.0.1:${server.port}';
        final smallRes = await client.request('$base/small');
        expect(smallRes.rawBytes, hasLength(256));

        await expectLater(
          () => client.request('$base/oversized'),
          throwsA(
            isA<NetworkFailure>().having(
              (e) => e.message,
              'message',
              contains('1024 bytes'),
            ),
          ),
        );
      },
    );
  });

  group('QjsSandboxRuntime security hardening', () {
    test('caps log entry count and total log characters', () async {
      final runtime = QjsSandboxRuntime(sourceId: 'qjs-log-cap');
      addTearDown(runtime.dispose);

      final manyLogs = await runtime.evaluate('''
        for (var i = 0; i < 700; i++) {
          console.log('line-' + i);
        }
        'done';
      ''');
      expect(manyLogs.value, 'done');
      expect(manyLogs.logs, hasLength(QjsSandboxRuntime.maxLogEntries + 1));
      expect(manyLogs.logs.last, contains('日志已截断'));

      final bigLogs = await runtime.evaluate('''
        var chunk = 'x'.repeat(32768);
        for (var j = 0; j < 10; j++) {
          host.log(chunk);
        }
        'done-chars';
      ''');
      expect(bigLogs.value, 'done-chars');
      expect(bigLogs.logs.length, lessThan(10));
      expect(bigLogs.logs.last, contains('日志已截断'));
    });

    test('preserves host object serialization when script overwrites globalThis.JSON', () async {
      final runtime = QjsSandboxRuntime(sourceId: 'qjs-frozen-json');
      addTearDown(runtime.dispose);

      final first = await runtime.evaluate('''
          globalThis.JSON = null;
          ({ ok: true, num: 7 });
        ''');
      expect(jsonDecode(first.value), <String, Object?>{'ok': true, 'num': 7});

      final second = await runtime.evaluate('''
          ({ stillWorks: 'yes' });
        ''');
      expect(jsonDecode(second.value), <String, Object?>{'stillWorks': 'yes'});
    });

    test('serializes concurrent evaluate() calls via mutex', () async {
      var inFlight = 0;
      var maxInFlight = 0;
      final firstEntered = Completer<void>();
      final allowFirstToFinish = Completer<void>();

      final runtime = QjsSandboxRuntime(
        sourceId: 'qjs-mutex',
        asyncHostFunctions: <String, HostAsyncCallback>{
          'probe': (args) async {
            inFlight++;
            if (inFlight > maxInFlight) maxInFlight = inFlight;
            try {
              final tag = args.isNotEmpty ? args.first.toString() : '';
              if (tag == 'first') {
                if (!firstEntered.isCompleted) {
                  firstEntered.complete();
                }
                await allowFirstToFinish.future;
              }
              return 'ack-$tag';
            } finally {
              inFlight--;
            }
          },
        },
      );
      addTearDown(runtime.dispose);

      final futureA = runtime.evaluate("host.probe('first')");
      await firstEntered.future;

      final futureB = runtime.evaluate("host.probe('second')");
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(inFlight, 1);

      allowFirstToFinish.complete();
      final results = await Future.wait<JsExecutionResult>(
        <Future<JsExecutionResult>>[futureA, futureB],
      );

      expect(maxInFlight, 1);
      expect(results[0].value, 'ack-first');
      expect(results[1].value, 'ack-second');
    });

    test('recovers cleanly after infinite-loop timeout', () async {
      final runtime = QjsSandboxRuntime(sourceId: 'qjs-timeout');
      addTearDown(runtime.dispose);

      await expectLater(
        () => runtime.evaluate(
          'while (true) {}',
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(
          isA<JsExecutionFailure>().having(
            (e) => e.isTimeout,
            'isTimeout',
            isTrue,
          ),
        ),
      );

      final recovered = await runtime.evaluate('20 + 22');
      expect(recovered.value, '42');
    });
  });

  group('JsCryptoHelpers & AppPathResolver hardening', () {
    test('JsCryptoHelpers.unGzipBytes enforces 16 MiB output cap', () {
      final okPayload = Uint8List.fromList(utf8.encode('hello-pureread'));
      final okCompressed = JsCryptoHelpers.gzipBytes(okPayload);
      expect(JsCryptoHelpers.unGzipBytes(okCompressed), okPayload);

      final oversizedPlain = Uint8List(16 * 1024 * 1024 + 1024);
      final bombCompressed = JsCryptoHelpers.gzipBytes(oversizedPlain);
      expect(
        () => JsCryptoHelpers.unGzipBytes(bombCompressed),
        throwsA(isA<FormatException>()),
      );
    });

    test('AppPathResolver.resolveDataRelativeFile rejects NUL, colons, empty segments, and traversal', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_path_');
      addTearDown(() => tempDir.delete(recursive: true));

      final resolver = AppPathResolver.fromRoots(
        dataRootDir: Directory(p.join(tempDir.path, 'data')),
        cacheRootDir: Directory(p.join(tempDir.path, 'cache')),
      );

      const rejected = <String>[
        '',
        'fonts/bad\u0000name.ttf',
        'fonts/file.ttf:stream',
        'C:relative.ttf',
        'C:/abs.ttf',
        '/leading/slash.ttf',
        'fonts//double.ttf',
        'fonts/trailing/',
        '../escape.txt',
        'fonts/../../escape.txt',
      ];
      for (final path in rejected) {
        expect(
          () => resolver.resolveDataRelativeFile(path),
          throwsA(isA<FileAccessFailure>()),
          reason: 'Expected FileAccessFailure for "$path"',
        );
      }

      final valid = resolver.resolveDataRelativeFile('fonts/custom/book.ttf');
      expect(
        p.isWithin(
          p.canonicalize(resolver.dataRootDir.path),
          p.canonicalize(valid.path),
        ),
        isTrue,
      );
    });
  });

  group('Archive symlink & entry-limit hardening', () {
    Future<String> writeZip(
      Directory dir,
      String name,
      List<ArchiveFile> files,
    ) async {
      final archive = Archive();
      for (final file in files) {
        archive.addFile(file);
      }
      final bytes = ZipEncoder().encode(archive);
      final outPath = p.join(dir.path, name);
      await File(outPath).writeAsBytes(bytes, flush: true);
      return outPath;
    }

    test('WindowsUpdateInstaller rejects symlink, traversal, and excessive entry count with zero staging writes', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'pureread_upd_sec_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final stageSymlink = p.join(tempDir.path, 'stage_symlink');
      final symlinkZip = await writeZip(tempDir, 'symlink.zip', <ArchiveFile>[
        ArchiveFile.string('pureread.exe', 'MZ'),
        ArchiveFile.symlink('data/link.txt', '../../secret.txt'),
      ]);
      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: symlinkZip,
          stagingDirPath: stageSymlink,
        ),
        throwsA(isA<FileAccessFailure>()),
      );
      expect(Directory(stageSymlink).existsSync(), isFalse);

      final stageTraversal = p.join(tempDir.path, 'stage_traversal');
      final traversalZip = await writeZip(
        tempDir,
        'traversal.zip',
        <ArchiveFile>[
          ArchiveFile.string('pureread.exe', 'MZ'),
          ArchiveFile.string('../evil.exe', 'MZ'),
        ],
      );
      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: traversalZip,
          stagingDirPath: stageTraversal,
        ),
        throwsA(isA<FileAccessFailure>()),
      );
      expect(Directory(stageTraversal).existsSync(), isFalse);

      final stageMany = p.join(tempDir.path, 'stage_many');
      final manyFiles = List<ArchiveFile>.generate(
        20001,
        (i) => ArchiveFile.string('d/$i', ''),
      );
      final tooManyZip = await writeZip(tempDir, 'many.zip', manyFiles);
      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: tooManyZip,
          stagingDirPath: stageMany,
        ),
        throwsA(isA<FileAccessFailure>()),
      );
      expect(Directory(stageMany).existsSync(), isFalse);
    });

    test('WindowsUpdateInstaller rejects oversized declared entry with zero staging writes', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'pureread_upd_size_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final archive = Archive()
        ..addFile(ArchiveFile.string('pureread.exe', 'MZ'));
      final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
      final view = ByteData.sublistView(bytes);
      const oversized = 256 * 1024 * 1024 + 1;
      var patchedLocal = false;
      var patchedCentral = false;
      for (var i = 0; i + 28 <= bytes.length; i++) {
        if (bytes[i] == 0x50 && bytes[i + 1] == 0x4b) {
          if (bytes[i + 2] == 0x03 && bytes[i + 3] == 0x04 && !patchedLocal) {
            view.setUint32(i + 22, oversized, Endian.little);
            patchedLocal = true;
          } else if (bytes[i + 2] == 0x01 &&
              bytes[i + 3] == 0x02 &&
              !patchedCentral) {
            view.setUint32(i + 24, oversized, Endian.little);
            patchedCentral = true;
          }
        }
      }
      expect(patchedLocal && patchedCentral, isTrue);

      final oversizedZip = p.join(tempDir.path, 'oversized.zip');
      await File(oversizedZip).writeAsBytes(bytes, flush: true);
      final stageOversized = p.join(tempDir.path, 'stage_oversized');

      await expectLater(
        () => WindowsUpdateInstaller.extractZipSafely(
          zipPath: oversizedZip,
          stagingDirPath: stageOversized,
        ),
        throwsA(isA<FileAccessFailure>()),
      );
      expect(Directory(stageOversized).existsSync(), isFalse);
    });

    test(
      'DriftBackupRepository rejects symlink entries and excessive entry count',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'pureread_bkp_sec_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final db = AppDatabase.inMemory();
        addTearDown(db.close);
        final resolver = AppPathResolver.fromRoots(
          dataRootDir: Directory(p.join(tempDir.path, 'data')),
          cacheRootDir: Directory(p.join(tempDir.path, 'cache')),
        );
        await resolver.ensureDirectoriesExist();
        final repo = DriftBackupRepository(db, resolver);

        final symlinkZip = await writeZip(
          tempDir,
          'backup_symlink.zip',
          <ArchiveFile>[
            ArchiveFile.symlink('fonts/evil.ttf', '../../outside.ttf'),
          ],
        );
        await expectLater(
          () => repo.inspectBackup(symlinkZip),
          throwsA(isA<FileAccessFailure>()),
        );

        final manyFiles = List<ArchiveFile>.generate(
          20001,
          (i) => ArchiveFile.string('f/$i', ''),
        );
        final tooManyZip = await writeZip(
          tempDir,
          'backup_many.zip',
          manyFiles,
        );
        await expectLater(
          () => repo.inspectBackup(tooManyZip),
          throwsA(isA<FileAccessFailure>()),
        );
      },
    );
  });
}
