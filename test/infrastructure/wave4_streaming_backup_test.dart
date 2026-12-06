import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/application/backup/backup.dart';
import 'package:pureread/application/bookshelf/bookshelf_controller.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/explore/explore_controller.dart';
import 'package:pureread/application/search/search_controller.dart';
import 'package:pureread/application/source_lab/replace_rules_controller.dart';
import 'package:pureread/application/source_lab/sources_controller.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/database/database.dart';
import 'package:pureread/infrastructure/database/drift_backup_repository.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/infrastructure/storage/storage.dart';

class _NoopPlatformBridge implements PlatformBridge {
  @override
  Future<List<String>> pickFiles({
    required List<String> extensions,
    bool allowMultiple = false,
  }) async => const <String>[];

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> setVolumeKeyPaging(bool enabled) async {}

  @override
  Stream<VolumeKeyDirection> get volumeKeyEvents =>
      const Stream<VolumeKeyDirection>.empty();

  @override
  Future<void> setImmersiveMode(bool enabled) async {}

  @override
  Future<void> bossKeyHide() async {}
}

Future<AppPathResolver> _createResolver(Directory root, String name) {
  final base = p.join(root.path, name);
  return AppPathResolver.resolve(
    executablePath: p.join(base, 'pureread.exe'),
    isWindowsOverride: false,
    supportDirProvider: () async => Directory(p.join(base, 'support')),
    cacheDirProvider: () async => Directory(p.join(base, 'cache')),
  );
}

Uint8List _buildValidBackupBytes({
  required DateTime exportedAt,
  Map<String, Object?>? extraManifestCounts,
  List<ArchiveFile> extraFiles = const <ArchiveFile>[],
}) {
  final counts = <String, int>{
    'book_groups': 0,
    'books': 0,
    'reading_progress': 0,
    'bookmarks': 0,
    'book_sources': 0,
    'replace_rules': 0,
    'reader_themes': 0,
    'app_settings': 0,
    ...?extraManifestCounts?.map((k, v) => MapEntry(k, (v as num).toInt())),
  };
  final archive = Archive()
    ..addFile(
      ArchiveFile.string(
        'manifest.json',
        jsonEncode({
          'formatVersion': 1,
          'appVersion': '1.0.0+1',
          'schemaVersion': 1,
          'exportedAt': exportedAt.toIso8601String(),
          'counts': counts,
        }),
      ),
    );
  for (final entry in DriftBackupRepository.requiredDataEntries) {
    archive.addFile(ArchiveFile.string(entry, '[]'));
  }
  for (final extra in extraFiles) {
    archive.addFile(extra);
  }
  final encoded = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
  archive.clearSync();
  return encoded;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pureread_w4_backup_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'inspectBackup reads ONLY manifest.json without decompressing corrupt font/data entries',
    () async {
      final resolver = await _createResolver(tempDir, 'manifest_only');
      final db = AppDatabase.inMemory();
      final backupRepo = DriftBackupRepository(db, resolver);
      addTearDown(db.close);

      final now = DateTime.utc(2026, 12, 5, 10, 0);
      const markerFontPayload = 'FONT_PAYLOAD_MARKER_BYTES_1234567890';
      final archiveBytes = _buildValidBackupBytes(
        exportedAt: now,
        extraManifestCounts: const <String, Object?>{'fonts': 1},
        extraFiles: <ArchiveFile>[
          ArchiveFile.noCompress(
            'fonts/sample.ttf',
            markerFontPayload.length,
            utf8.encode(markerFontPayload),
          ),
        ],
      );

      // Corrupt the stored font payload bytes directly inside the ZIP archive.
      // Because inspectBackup reads only central directory metadata +
      // manifest.json, inspectBackup succeeds while restoreBackup rejects the
      // CRC mismatch when decompressing fonts/sample.ttf.
      final markerBytes = utf8.encode('MARKER');
      var tampered = false;
      for (var i = 0; i <= archiveBytes.length - markerBytes.length; i++) {
        var matched = true;
        for (var j = 0; j < markerBytes.length; j++) {
          if (archiveBytes[i + j] != markerBytes[j]) {
            matched = false;
            break;
          }
        }
        if (matched) {
          archiveBytes[i] ^= 0xFF;
          tampered = true;
          break;
        }
      }
      expect(tampered, isTrue);

      final archivePath = p.join(tempDir.path, 'tampered_font.pureread.zip');
      await File(archivePath).writeAsBytes(archiveBytes, flush: true);

      final manifest = await backupRepo.inspectBackup(archivePath);
      expect(manifest.formatVersion, 1);
      expect(manifest.recordCounts['fonts'], 1);

      await expectLater(
        () => backupRepo.restoreBackup(archivePath),
        throwsA(isA<FileAccessFailure>()),
      );
    },
  );

  test(
    'streaming backup enforces symlink, entry count, declared entry size, and font extension security checks',
    () async {
      final resolver = await _createResolver(tempDir, 'security');
      final db = AppDatabase.inMemory();
      final backupRepo = DriftBackupRepository(db, resolver);
      addTearDown(db.close);
      final now = DateTime.utc(2026, 12, 5, 10, 0);

      // 1. Reject symlink entry
      final symlinkPath = p.join(tempDir.path, 'symlink.pureread.zip');
      await File(symlinkPath).writeAsBytes(
        _buildValidBackupBytes(
          exportedAt: now,
          extraFiles: <ArchiveFile>[
            ArchiveFile.symlink('fonts/link.ttf', '../../secret.ttf'),
          ],
        ),
        flush: true,
      );
      await expectLater(
        () => backupRepo.inspectBackup(symlinkPath),
        throwsA(isA<FileAccessFailure>()),
      );

      // 2. Reject unsupported font format
      final badFontExtPath = p.join(tempDir.path, 'bad_font.pureread.zip');
      await File(badFontExtPath).writeAsBytes(
        _buildValidBackupBytes(
          exportedAt: now,
          extraFiles: <ArchiveFile>[
            ArchiveFile.bytes('fonts/evil.exe', <int>[1, 2, 3]),
          ],
        ),
        flush: true,
      );
      await expectLater(
        () => backupRepo.inspectBackup(badFontExtPath),
        throwsA(isA<FileAccessFailure>()),
      );

      // 3. Reject excessive entry count (> 20,000)
      final manyPath = p.join(tempDir.path, 'too_many.pureread.zip');
      final manyExtras = List<ArchiveFile>.generate(
        19995,
        (i) => ArchiveFile.string('extra/$i.txt', ''),
      );
      await File(manyPath).writeAsBytes(
        _buildValidBackupBytes(exportedAt: now, extraFiles: manyExtras),
        flush: true,
      );
      await expectLater(
        () => backupRepo.inspectBackup(manyPath),
        throwsA(isA<FileAccessFailure>()),
      );

      // 4. Reject declared entry size > 256 MiB
      final oversizedBytes = _buildValidBackupBytes(exportedAt: now);
      final view = ByteData.sublistView(oversizedBytes);
      const oversized = 256 * 1024 * 1024 + 1;
      var patchedCentral = false;
      for (var i = 0; i + 28 <= oversizedBytes.length; i++) {
        if (oversizedBytes[i] == 0x50 &&
            oversizedBytes[i + 1] == 0x4b &&
            oversizedBytes[i + 2] == 0x01 &&
            oversizedBytes[i + 3] == 0x02) {
          view.setUint32(i + 24, oversized, Endian.little);
          patchedCentral = true;
          break;
        }
      }
      expect(patchedCentral, isTrue);
      final oversizedPath = p.join(tempDir.path, 'oversized.pureread.zip');
      await File(oversizedPath).writeAsBytes(oversizedBytes, flush: true);
      await expectLater(
        () => backupRepo.inspectBackup(oversizedPath),
        throwsA(isA<FileAccessFailure>()),
      );
    },
  );

  test(
    '_writeArchiveAtomically preserves existing archive via .bak rollback on failure and cleans .bak on success',
    () async {
      final targetPath = p.join(tempDir.path, 'atomic.pureread.zip');
      final targetFile = File(targetPath);
      final bakFile = File('$targetPath.bak');
      final tmpFile = File('$targetPath.tmp');
      await targetFile.writeAsString('ORIGINAL_BACKUP_BYTES', flush: true);

      expect(
        () => DriftBackupRepository.writeArchiveAtomicallyForTest(
          targetArchivePath: targetPath,
          writeTempArchive: (tmp) =>
              tmp.writeAsStringSync('NEW_BACKUP_BYTES', flush: true),
          onReplaceTarget: (_, _) =>
              throw const FileSystemException('Simulated target rename error'),
        ),
        throwsA(isA<FileAccessFailure>()),
      );

      expect(await targetFile.exists(), isTrue);
      expect(await targetFile.readAsString(), 'ORIGINAL_BACKUP_BYTES');
      expect(await bakFile.exists(), isFalse);
      expect(await tmpFile.exists(), isFalse);

      // Succeeding replacement deletes .bak and leaves new content.
      final returned = DriftBackupRepository.writeArchiveAtomicallyForTest(
        targetArchivePath: targetPath,
        writeTempArchive: (tmp) =>
            tmp.writeAsStringSync('UPDATED_BACKUP_BYTES', flush: true),
      );
      expect(returned, targetPath);
      expect(await targetFile.readAsString(), 'UPDATED_BACKUP_BYTES');
      expect(await bakFile.exists(), isFalse);
      expect(await tmpFile.exists(), isFalse);
    },
  );

  test(
    'BackupController.restoreBackup refreshes active bookshelf/sources/replaceRules and invalidates search/explore',
    () async {
      final srcResolver = await _createResolver(tempDir, 'src_ctrl');
      final dstResolver = await _createResolver(tempDir, 'dst_ctrl');
      final srcDb = AppDatabase.forFile(
        srcResolver.databaseFile,
        backupsDirPath: srcResolver.dbBackupsDir.path,
        useBackgroundIsolate: false,
      );
      final dstDb = AppDatabase.forFile(
        dstResolver.databaseFile,
        backupsDirPath: dstResolver.dbBackupsDir.path,
        useBackgroundIsolate: false,
      );

      final now = DateTime.utc(2026, 12, 5, 11, 0);
      final archivePath = p.join(tempDir.path, 'ctrl_restore.pureread.zip');

      try {
        await DriftBookRepository(srcDb).saveBook(
          Book(
            id: 'restored-book-1',
            providerType: ProviderType.localTxt,
            title: '恢复后书籍',
            author: '作者乙',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await DriftSourceRepository(srcDb).saveSource(
          BookSource(
            id: 'restored-src-1',
            name: '恢复后书源',
            engineType: SourceEngineType.legado,
            baseUrl: 'https://restored.example.com',
            rawDefinition: '{"bookSourceName":"恢复后书源"}',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await DriftSourceRepository(srcDb).saveReplaceRule(
          ReplaceRule(
            id: 'restored-rule-1',
            name: '恢复后规则',
            pattern: 'AD',
            replacement: '',
            updatedAt: now,
          ),
        );

        await DriftBackupRepository(
          srcDb,
          srcResolver,
        ).exportBackup(archivePath, includeCustomFonts: false);

        final container = ProviderContainer(
          overrides: [
            bookRepositoryProvider.overrideWithValue(
              DriftBookRepository(dstDb),
            ),
            sourceRepositoryProvider.overrideWithValue(
              DriftSourceRepository(dstDb),
            ),
            themeRepositoryProvider.overrideWithValue(
              DriftThemeRepository(dstDb),
            ),
            backupRepositoryProvider.overrideWithValue(
              DriftBackupRepository(dstDb, dstResolver),
            ),
            cacheManagementGatewayProvider.overrideWithValue(
              DirectoryCacheManagementGateway(
                chaptersCacheDir: dstResolver.chaptersCacheDir,
                tmpCacheDir: dstResolver.tmpCacheDir,
              ),
            ),
            platformBridgeProvider.overrideWithValue(_NoopPlatformBridge()),
          ],
        );
        addTearDown(container.dispose);

        final shelfSub = container.listen(bookshelfControllerProvider, (_, _) {});
        final srcSub = container.listen(sourcesControllerProvider, (_, _) {});
        final ruleSub = container.listen(
          replaceRulesControllerProvider,
          (_, _) {},
        );
        addTearDown(shelfSub.close);
        addTearDown(srcSub.close);
        addTearDown(ruleSub.close);

        await container.read(bookshelfControllerProvider.notifier).refresh();
        await container.read(sourcesControllerProvider.notifier).refresh();
        await container.read(replaceRulesControllerProvider.notifier).refresh();

        expect(container.read(bookshelfControllerProvider).books, isEmpty);
        expect(container.read(sourcesControllerProvider).sources, isEmpty);
        expect(container.read(replaceRulesControllerProvider).rules, isEmpty);

        // Seed stale search & explore selection to verify invalidation.
        container.read(searchControllerProvider.notifier).selectBook('stale');
        container
            .read(exploreControllerProvider.notifier)
            .setSourceFilterQuery('stale');
        expect(
          container.read(searchControllerProvider).selectedGroupKey,
          'stale',
        );
        expect(
          container.read(exploreControllerProvider).sourceFilterQuery,
          'stale',
        );

        final ok = await container
            .read(backupControllerProvider.notifier)
            .restoreBackup(
              mode: BackupRestoreMode.overwrite,
              archivePath: archivePath,
            );
        expect(ok, isTrue);

        expect(
          container
              .read(bookshelfControllerProvider)
              .books
              .map((b) => b.title),
          ['恢复后书籍'],
        );
        expect(
          container
              .read(sourcesControllerProvider)
              .sources
              .map((s) => s.name),
          ['恢复后书源'],
        );
        expect(
          container
              .read(replaceRulesControllerProvider)
              .rules
              .map((r) => r.name),
          ['恢复后规则'],
        );
        expect(
          container.read(searchControllerProvider).selectedGroupKey,
          isNull,
        );
        expect(
          container.read(exploreControllerProvider).sourceFilterQuery,
          isEmpty,
        );
      } finally {
        await srcDb.close();
        await dstDb.close();
      }
    },
  );

  test(
    'DirectoryCacheManagementGateway sums nested directory sizes in Isolate.run',
    () async {
      final chaptersDir = Directory(p.join(tempDir.path, 'chapters'));
      final tmpDir = Directory(p.join(tempDir.path, 'tmp'));
      await File(p.join(chaptersDir.path, 'b1', '0.txt')).create(recursive: true);
      await File(p.join(chaptersDir.path, 'b1', '0.txt')).writeAsBytes(
        List<int>.filled(100, 65),
      );
      await File(p.join(chaptersDir.path, 'b2', '1.txt')).create(recursive: true);
      await File(p.join(chaptersDir.path, 'b2', '1.txt')).writeAsBytes(
        List<int>.filled(250, 66),
      );
      await File(p.join(tmpDir.path, 'part.tmp')).create(recursive: true);
      await File(p.join(tmpDir.path, 'part.tmp')).writeAsBytes(
        List<int>.filled(50, 67),
      );

      final gateway = DirectoryCacheManagementGateway(
        chaptersCacheDir: chaptersDir,
        tmpCacheDir: tmpDir,
      );

      final stats = await gateway.getCacheStats();
      expect(stats.cachedFileCount, 2);
      expect(stats.chapterCacheBytes, 350);
      expect(stats.tempCacheBytes, 50);
      expect(stats.totalBytes, 400);

      final freed = await gateway.clearChapterCache();
      expect(freed, 400);
      final after = await gateway.getCacheStats();
      expect(after.totalBytes, 0);
      expect(after.cachedFileCount, 0);
    },
  );
}
