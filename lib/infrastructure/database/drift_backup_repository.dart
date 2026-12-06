import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../domain/domain.dart';
import '../storage/app_path_resolver.dart';
import 'app_database.dart';
import 'database_backup_guard.dart';
import 'drift_mappers.dart';

/// Hard limits guarding backup restore against decompression bombs.
const int _maxEntryCount = 20000;
const int _maxEntryBytes = 256 * 1024 * 1024;
const int _maxTotalBytes = 1024 * 1024 * 1024;
const int _maxArchiveBytes = 512 * 1024 * 1024;

/// Drift + `package:archive` implementation of [BackupRepository] handling
/// `.pureread.zip` export, archive/manifest validation, pre-restore database
/// snapshots via [DatabaseBackupGuard], transactional merge/overwrite restore,
/// and rolling DB snapshot listing.
class DriftBackupRepository implements BackupRepository {
  static const int supportedFormatVersion = 1;
  static const String manifestEntryPath = 'manifest.json';

  static const String bookGroupsEntryPath = 'data/book_groups.json';
  static const String booksEntryPath = 'data/books.json';
  static const String readingProgressEntryPath = 'data/reading_progress.json';
  static const String bookmarksEntryPath = 'data/bookmarks.json';
  static const String bookSourcesEntryPath = 'data/book_sources.json';
  static const String replaceRulesEntryPath = 'data/replace_rules.json';
  static const String readerThemesEntryPath = 'data/reader_themes.json';
  static const String appSettingsEntryPath = 'data/app_settings.json';

  static const List<String> requiredDataEntries = <String>[
    bookGroupsEntryPath,
    booksEntryPath,
    readingProgressEntryPath,
    bookmarksEntryPath,
    bookSourcesEntryPath,
    replaceRulesEntryPath,
    readerThemesEntryPath,
    appSettingsEntryPath,
  ];

  static const Set<String> _supportedFontExtensions = <String>{'.ttf', '.otf'};

  final AppDatabase _db;
  final AppPathResolver _pathResolver;
  final DatabaseBackupGuard _backupGuard;
  final String appVersion;
  final DateTime Function() _nowProvider;

  DriftBackupRepository(
    this._db,
    this._pathResolver, {
    DatabaseBackupGuard? backupGuard,
    this.appVersion = kFallbackAppVersion,
    DateTime Function()? nowProvider,
  }) : _backupGuard =
           backupGuard ??
           _db.backupGuard ??
           DatabaseBackupGuard(backupsDirPath: _pathResolver.dbBackupsDir.path),
       _nowProvider = nowProvider ?? _defaultNow;

  static DateTime _defaultNow() => DateTime.now().toUtc();

  @override
  Future<BackupManifest> inspectBackup(String archivePath) {
    return _runInspectInIsolate(
      archivePath: archivePath,
      maxSupportedSchemaVersion: _db.schemaVersion,
      fontsDirPath: _pathResolver.fontsDir.path,
      dataRootPath: _pathResolver.dataRootDir.path,
      cacheRootPath: _pathResolver.cacheRootDir.path,
      isPortable: _pathResolver.isPortable,
    );
  }

  static Future<BackupManifest> _runInspectInIsolate({
    required String archivePath,
    required int maxSupportedSchemaVersion,
    required String fontsDirPath,
    required String dataRootPath,
    required String cacheRootPath,
    required bool isPortable,
  }) {
    return Isolate.run(
      () => _inspectBackupArchiveSync(
        archivePath: archivePath,
        maxSupportedSchemaVersion: maxSupportedSchemaVersion,
        fontsDirPath: fontsDirPath,
        dataRootPath: dataRootPath,
        cacheRootPath: cacheRootPath,
        isPortable: isPortable,
      ),
    );
  }

  @override
  Future<String> exportBackup(
    String targetArchivePath, {
    bool includeCustomFonts = true,
  }) async {
    if (targetArchivePath.trim().isEmpty) {
      throw FileAccessFailure(
        message: '备份导出路径不能为空',
        filePath: targetArchivePath,
      );
    }

    final snapshot = await guardDbCall('exportBackup.query', () async {
      return _db.transaction(() async {
        final groupRows =
            await (_db.select(_db.bookGroups)..orderBy([
                  (g) => OrderingTerm.asc(g.sortOrder),
                  (g) => OrderingTerm.asc(g.createdAt),
                  (g) => OrderingTerm.asc(g.id),
                ]))
                .get();
        final bookRows =
            await (_db.select(_db.books)..orderBy([
                  (b) => OrderingTerm.asc(b.createdAt),
                  (b) => OrderingTerm.asc(b.id),
                ]))
                .get();
        final progressRows =
            await (_db.select(_db.readingProgressRecords)..orderBy([
                  (p) => OrderingTerm.asc(p.bookId),
                ]))
                .get();
        final bookmarkRows =
            await (_db.select(_db.bookmarks)..orderBy([
                  (bm) => OrderingTerm.asc(bm.bookId),
                  (bm) => OrderingTerm.asc(bm.chapterIndex),
                  (bm) => OrderingTerm.asc(bm.charOffset),
                  (bm) => OrderingTerm.asc(bm.id),
                ]))
                .get();
        final sourceRows =
            await (_db.select(_db.bookSources)..orderBy([
                  (s) => OrderingTerm.desc(s.weight),
                  (s) => OrderingTerm.asc(s.id),
                ]))
                .get();
        final ruleRows =
            await (_db.select(_db.replaceRules)..orderBy([
                  (r) => OrderingTerm.asc(r.scopeType),
                  (r) => OrderingTerm.asc(r.sortOrder),
                  (r) => OrderingTerm.asc(r.id),
                ]))
                .get();
        final themeRows =
            await (_db.select(_db.readerThemes)..orderBy([
                  (t) => OrderingTerm.desc(t.isBuiltin),
                  (t) => OrderingTerm.asc(t.id),
                ]))
                .get();
        final settingRows =
            await (_db.select(_db.appSettings)..orderBy([
                  (s) => OrderingTerm.asc(s.key),
                ]))
                .get();

        return (
          groups: groupRows.map(bookGroupFromRow).toList(growable: false),
          books: bookRows.map(bookFromRow).toList(growable: false),
          progress: progressRows
              .map(readingProgressFromRow)
              .toList(growable: false),
          bookmarks: bookmarkRows.map(bookmarkFromRow).toList(growable: false),
          sources: sourceRows.map(bookSourceFromRow).toList(growable: false),
          rules: ruleRows.map(replaceRuleFromRow).toList(growable: false),
          themes: themeRows.map(readerThemeFromRow).toList(growable: false),
          settings: settingRows.map(appSettingFromRow).toList(growable: false),
        );
      });
    });

    final now = _nowProvider().toUtc();
    return _runExportInIsolate(
      targetArchivePath: targetArchivePath,
      includeCustomFonts: includeCustomFonts,
      fontsDirPath: _pathResolver.fontsDir.path,
      appVersion: appVersion,
      schemaVersion: _db.schemaVersion,
      exportedAt: now,
      snapshot: snapshot,
    );
  }

  static Future<String> _runExportInIsolate({
    required String targetArchivePath,
    required bool includeCustomFonts,
    required String fontsDirPath,
    required String appVersion,
    required int schemaVersion,
    required DateTime exportedAt,
    required ({
      List<BookGroup> groups,
      List<Book> books,
      List<ReadingProgress> progress,
      List<Bookmark> bookmarks,
      List<BookSource> sources,
      List<ReplaceRule> rules,
      List<ReaderTheme> themes,
      List<AppSetting> settings,
    })
    snapshot,
  }) {
    return Isolate.run(
      () => _exportBackupArchiveSync(
        targetArchivePath: targetArchivePath,
        includeCustomFonts: includeCustomFonts,
        fontsDirPath: fontsDirPath,
        appVersion: appVersion,
        schemaVersion: schemaVersion,
        exportedAt: exportedAt,
        snapshot: snapshot,
      ),
    );
  }

  @override
  Future<void> restoreBackup(
    String archivePath, {
    BackupRestoreMode mode = BackupRestoreMode.merge,
  }) async {
    // Validate archive integrity, manifest, and JSON payloads before mutating
    // the database or rotating snapshots.
    final parsed = await _readAndValidateArchive(archivePath);

    // Ensure the database file is initialized before creating a snapshot.
    await guardDbCall('restoreBackup.ensureOpen', () async {
      await _db.customSelect('SELECT 1;').get();
    });

    String? preRestoreSnapshotPath;
    final dbPath = _db.dbFilePath;
    if (dbPath != null) {
      preRestoreSnapshotPath = await _backupGuard.backupBeforeUpgrade(
        dbFilePath: dbPath,
        oldVersion: _db.schemaVersion,
        checkpointWal: () =>
            _db.customStatement('PRAGMA wal_checkpoint(TRUNCATE);'),
      );
    }

    try {
      await _db.transaction(() async {
        if (mode == BackupRestoreMode.overwrite) {
          await _db.delete(_db.bookmarks).go();
          await _db.delete(_db.readingProgressRecords).go();
          await _db.delete(_db.chapters).go();
          await _db.delete(_db.books).go();
          await _db.delete(_db.bookGroups).go();
          await _db.delete(_db.bookSources).go();
          await _db.delete(_db.replaceRules).go();
          await _db.delete(_db.readerThemes).go();
          await _db.delete(_db.appSettings).go();
        }

        if (parsed.bookGroups.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.bookGroups,
              parsed.bookGroups
                  .map(bookGroupToCompanion)
                  .toList(growable: false),
            );
          });
        }

        final existingGroupIds = (await _db.select(
          _db.bookGroups,
        ).get()).map((g) => g.id).toSet();

        final sanitizedBooks = parsed.books
            .map((book) {
              if (book.groupId != null &&
                  !existingGroupIds.contains(book.groupId)) {
                return book.copyWith(clearGroupId: true);
              }
              return book;
            })
            .toList(growable: false);

        if (sanitizedBooks.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.books,
              sanitizedBooks.map(bookToCompanion).toList(growable: false),
            );
          });
        }

        final existingBookIds = (await _db.select(
          _db.books,
        ).get()).map((b) => b.id).toSet();

        final validProgress = parsed.readingProgress
            .where((progress) => existingBookIds.contains(progress.bookId))
            .toList(growable: false);
        if (validProgress.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.readingProgressRecords,
              validProgress
                  .map(readingProgressToCompanion)
                  .toList(growable: false),
            );
          });
        }

        final validBookmarks = parsed.bookmarks
            .where((bookmark) => existingBookIds.contains(bookmark.bookId))
            .toList(growable: false);
        if (validBookmarks.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.bookmarks,
              validBookmarks.map(bookmarkToCompanion).toList(growable: false),
            );
          });
        }

        if (parsed.bookSources.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.bookSources,
              parsed.bookSources
                  .map(bookSourceToCompanion)
                  .toList(growable: false),
            );
          });
        }

        if (parsed.replaceRules.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.replaceRules,
              parsed.replaceRules
                  .map(replaceRuleToCompanion)
                  .toList(growable: false),
            );
          });
        }

        if (parsed.readerThemes.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.readerThemes,
              parsed.readerThemes
                  .map(readerThemeToCompanion)
                  .toList(growable: false),
            );
          });
        }

        if (parsed.appSettings.isNotEmpty) {
          await _db.batch((b) {
            b.insertAllOnConflictUpdate(
              _db.appSettings,
              parsed.appSettings
                  .map(appSettingToCompanion)
                  .toList(growable: false),
            );
          });
        }
      });
    } catch (error, stackTrace) {
      if (error is DatabaseFailure) {
        if (error.backupSnapshotPath != null ||
            preRestoreSnapshotPath == null) {
          rethrow;
        }
        throw DatabaseFailure(
          message: error.message,
          backupSnapshotPath: preRestoreSnapshotPath,
          cause: error.cause ?? error,
          stackTrace: error.stackTrace ?? stackTrace,
        );
      }
      throw DatabaseFailure(
        message: '恢复备份数据库事务失败：$error',
        backupSnapshotPath: preRestoreSnapshotPath,
        cause: error,
        stackTrace: stackTrace,
      );
    }

    await _restoreCustomFonts(parsed.fonts);
  }

  @override
  Future<List<String>> listDatabaseSnapshots() {
    return _backupGuard.listBackups();
  }

  Future<_ParsedBackupArchive> _readAndValidateArchive(
    String archivePath,
  ) {
    return _runReadAndValidateInIsolate(
      archivePath: archivePath,
      maxSupportedSchemaVersion: _db.schemaVersion,
      fontsDirPath: _pathResolver.fontsDir.path,
      dataRootPath: _pathResolver.dataRootDir.path,
      cacheRootPath: _pathResolver.cacheRootDir.path,
      isPortable: _pathResolver.isPortable,
    );
  }

  static Future<_ParsedBackupArchive> _runReadAndValidateInIsolate({
    required String archivePath,
    required int maxSupportedSchemaVersion,
    required String fontsDirPath,
    required String dataRootPath,
    required String cacheRootPath,
    required bool isPortable,
  }) {
    return Isolate.run(
      () => _readAndValidateArchiveSync(
        archivePath: archivePath,
        maxSupportedSchemaVersion: maxSupportedSchemaVersion,
        fontsDirPath: fontsDirPath,
        dataRootPath: dataRootPath,
        cacheRootPath: cacheRootPath,
        isPortable: isPortable,
      ),
    );
  }

  /// Exposes [_writeArchiveAtomically] for regression testing of `.bak`
  /// preservation and rollback semantics on replacement failures.
  static String writeArchiveAtomicallyForTest({
    required String targetArchivePath,
    required void Function(File tempFile) writeTempArchive,
    void Function(File tempFile, File targetFile)? onReplaceTarget,
  }) {
    return _writeArchiveAtomically(
      targetArchivePath: targetArchivePath,
      writeTempArchive: writeTempArchive,
      onReplaceTarget: onReplaceTarget,
    );
  }

  static String _exportBackupArchiveSync({
    required String targetArchivePath,
    required bool includeCustomFonts,
    required String fontsDirPath,
    required String appVersion,
    required int schemaVersion,
    required DateTime exportedAt,
    required ({
      List<BookGroup> groups,
      List<Book> books,
      List<ReadingProgress> progress,
      List<Bookmark> bookmarks,
      List<BookSource> sources,
      List<ReplaceRule> rules,
      List<ReaderTheme> themes,
      List<AppSetting> settings,
    })
    snapshot,
  }) {
    final fontFiles = includeCustomFonts
        ? _collectCustomFontFilePathsSync(fontsDirPath)
        : const <({String entryPath, String filePath})>[];

    final counts = <String, int>{
      'book_groups': snapshot.groups.length,
      'books': snapshot.books.length,
      'reading_progress': snapshot.progress.length,
      'bookmarks': snapshot.bookmarks.length,
      'book_sources': snapshot.sources.length,
      'replace_rules': snapshot.rules.length,
      'reader_themes': snapshot.themes.length,
      'app_settings': snapshot.settings.length,
      'fonts': fontFiles.length,
    };

    final manifestMap = <String, Object?>{
      'formatVersion': supportedFormatVersion,
      'appVersion': appVersion,
      'schemaVersion': schemaVersion,
      'exportedAt': exportedAt.toIso8601String(),
      'counts': counts,
    };

    const jsonEncoder = JsonEncoder.withIndent('  ');
    try {
      return _writeArchiveAtomically(
        targetArchivePath: targetArchivePath,
        writeTempArchive: (tempFile) {
          final encoder = ZipFileEncoder();
          final outputStream = OutputFileStream(tempFile.path);
          var encoderCreated = false;
          var closedNormally = false;
          try {
            encoder.createWithStream(
              outputStream,
              level: ZipFileEncoder.gzip,
              modified: exportedAt,
            );
            encoderCreated = true;

            encoder.addArchiveFile(
              ArchiveFile.string(
                manifestEntryPath,
                jsonEncoder.convert(manifestMap),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                bookGroupsEntryPath,
                jsonEncoder.convert(
                  snapshot.groups.map(_bookGroupToJson).toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                booksEntryPath,
                jsonEncoder.convert(
                  snapshot.books.map(_bookToJson).toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                readingProgressEntryPath,
                jsonEncoder.convert(
                  snapshot.progress
                      .map(_readingProgressToJson)
                      .toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                bookmarksEntryPath,
                jsonEncoder.convert(
                  snapshot.bookmarks
                      .map(_bookmarkToJson)
                      .toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                bookSourcesEntryPath,
                jsonEncoder.convert(
                  snapshot.sources
                      .map(_bookSourceToJson)
                      .toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                replaceRulesEntryPath,
                jsonEncoder.convert(
                  snapshot.rules
                      .map(_replaceRuleToJson)
                      .toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                readerThemesEntryPath,
                jsonEncoder.convert(
                  snapshot.themes
                      .map(_readerThemeToJson)
                      .toList(growable: false),
                ),
              ),
            );
            encoder.addArchiveFile(
              ArchiveFile.string(
                appSettingsEntryPath,
                jsonEncoder.convert(
                  snapshot.settings
                      .map(_appSettingToJson)
                      .toList(growable: false),
                ),
              ),
            );

            for (final font in fontFiles) {
              encoder.addFileSync(File(font.filePath), font.entryPath);
            }

            encoder.closeSync();
            closedNormally = true;
          } finally {
            if (!closedNormally && encoderCreated) {
              try {
                outputStream.closeSync();
              } catch (_) {}
            }
          }
        },
      );
    } catch (error, stackTrace) {
      if (error is AppFailure) rethrow;
      throw FileAccessFailure(
        message: '导出备份文件失败：$error',
        filePath: targetArchivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  static List<({String entryPath, String filePath})>
  _collectCustomFontFilePathsSync(String fontsDirPath) {
    final fontsDir = Directory(fontsDirPath);
    if (!fontsDir.existsSync()) {
      return const <({String entryPath, String filePath})>[];
    }

    final collected = <({String entryPath, String filePath})>[];
    try {
      for (final entity in fontsDir.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (!_supportedFontExtensions.contains(ext)) continue;

        final rel = p.relative(entity.path, from: fontsDir.path);
        final relPosix = p.posix.joinAll(p.split(rel));
        if (relPosix.isEmpty || relPosix == '.' || relPosix.startsWith('..')) {
          continue;
        }
        collected.add((entryPath: 'fonts/$relPosix', filePath: entity.path));
      }
      collected.sort((a, b) => a.entryPath.compareTo(b.entryPath));
      return collected;
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '读取自定义字体文件失败：$error',
        filePath: fontsDir.path,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  static String _writeArchiveAtomically({
    required String targetArchivePath,
    required void Function(File tempFile) writeTempArchive,
    void Function(File tempFile, File targetFile)? onReplaceTarget,
  }) {
    final targetFile = File(targetArchivePath);
    final tempFile = File('$targetArchivePath.tmp');
    final backupFile = File('$targetArchivePath.bak');
    var movedTargetToBackup = false;
    try {
      if (!targetFile.parent.existsSync()) {
        targetFile.parent.createSync(recursive: true);
      }
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
      writeTempArchive(tempFile);

      if (targetFile.existsSync()) {
        if (backupFile.existsSync()) {
          backupFile.deleteSync();
        }
        targetFile.renameSync(backupFile.path);
        movedTargetToBackup = true;
      }

      if (onReplaceTarget != null) {
        onReplaceTarget(tempFile, targetFile);
      } else {
        tempFile.renameSync(targetFile.path);
      }

      if (movedTargetToBackup && backupFile.existsSync()) {
        try {
          backupFile.deleteSync();
        } catch (_) {
          // Best-effort .bak cleanup after successful replacement.
        }
      }
      return targetFile.path;
    } catch (error, stackTrace) {
      if (movedTargetToBackup &&
          !targetFile.existsSync() &&
          backupFile.existsSync()) {
        try {
          backupFile.renameSync(targetFile.path);
        } catch (_) {
          // Best-effort rollback if target rename failed.
        }
      }
      if (tempFile.existsSync()) {
        try {
          tempFile.deleteSync();
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
      if (error is AppFailure) rethrow;
      throw FileAccessFailure(
        message: '写入备份文件失败：$error',
        filePath: targetArchivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _restoreCustomFonts(
    List<({String relativePath, Uint8List bytes})> fonts,
  ) {
    if (fonts.isEmpty) return Future<void>.value();
    return _runRestoreCustomFontsInIsolate(
      fonts: fonts,
      dataRootPath: _pathResolver.dataRootDir.path,
      cacheRootPath: _pathResolver.cacheRootDir.path,
      isPortable: _pathResolver.isPortable,
      fontsDirPath: _pathResolver.fontsDir.path,
    );
  }

  static Future<void> _runRestoreCustomFontsInIsolate({
    required List<({String relativePath, Uint8List bytes})> fonts,
    required String dataRootPath,
    required String cacheRootPath,
    required bool isPortable,
    required String fontsDirPath,
  }) {
    return Isolate.run(() {
      final resolver = AppPathResolver.fromRoots(
        dataRootDir: Directory(dataRootPath),
        cacheRootDir: Directory(cacheRootPath),
        isPortable: isPortable,
      );
      try {
        final fontsDir = Directory(fontsDirPath);
        if (!fontsDir.existsSync()) {
          fontsDir.createSync(recursive: true);
        }
        final fontsCanonical = p.normalize(p.absolute(fontsDir.path));

        for (final font in fonts) {
          final destFile = resolver.resolveDataRelativeFile(font.relativePath);
          final destCanonical = p.normalize(p.absolute(destFile.path));
          if (!p.isWithin(fontsCanonical, destCanonical)) {
            throw FileAccessFailure(
              message: '非法字体路径：${font.relativePath}',
              filePath: font.relativePath,
            );
          }
          if (!destFile.parent.existsSync()) {
            destFile.parent.createSync(recursive: true);
          }
          destFile.writeAsBytesSync(font.bytes, flush: true);
        }
      } catch (error, stackTrace) {
        if (error is FileAccessFailure) rethrow;
        throw FileAccessFailure(
          message: '写入恢复字体文件失败：$error',
          filePath: fontsDirPath,
          cause: error,
          stackTrace: stackTrace,
        );
      }
    });
  }

  static ({
    ZipFileHeader manifestHeader,
    Map<String, ZipFileHeader> requiredHeaders,
    List<({String relativePath, ZipFileHeader header})> fontHeaders,
  })
  _scanAndValidateZipDirectorySync({
    required InputFileStream input,
    required String archivePath,
    required AppPathResolver pathResolver,
    required String fontsDirPath,
    required bool collectPayloadHeaders,
  }) {
    final directory = ZipDirectory();
    final fontsCanonical = p.normalize(p.absolute(fontsDirPath));
    final seenEntries = <String>{};
    ZipFileHeader? manifestHeader;
    final dataHeaders = <String, ZipFileHeader>{};
    final fontHeaderMap = <String, ZipFileHeader>{};

    var entryCount = 0;
    var totalDeclaredBytes = 0;

    try {
      for (final header in directory.headers(
        input,
        verify: true,
        files: true,
      )) {
        if (++entryCount > _maxEntryCount) {
          throw FileAccessFailure(
            message: '备份包条目数超过上限 $_maxEntryCount',
            filePath: archivePath,
          );
        }
        final mode = header.externalFileAttributes;
        final entryMode = mode >> 16;
        final isSymlink =
            (header.versionMadeBy >> 8) == 3 && (entryMode & 0xf000) == 0xa000;
        if (isSymlink) {
          throw FileAccessFailure(
            message: '备份包禁止包含符号链接或硬链接条目：${header.filename}',
            filePath: archivePath,
          );
        }
        final isDirectory =
            header.filename.endsWith('/') ||
            header.filename.endsWith('\\') ||
            ((header.versionMadeBy >> 8) == 0 && (mode & 0x10) != 0) ||
            ((header.versionMadeBy >> 8) == 3 &&
                (entryMode & 0xf000) == 0x4000);
        if (isDirectory) {
          continue;
        }
        if (header.uncompressedSize < 0 ||
            header.uncompressedSize > _maxEntryBytes) {
          throw FileAccessFailure(
            message: '备份包内单个文件超过上限：${header.filename}',
            filePath: archivePath,
          );
        }
        if (header.uncompressedSize > _maxTotalBytes - totalDeclaredBytes) {
          throw FileAccessFailure(
            message: '备份包解压总大小超过上限',
            filePath: archivePath,
          );
        }
        totalDeclaredBytes += header.uncompressedSize;

        final normalized = _normalizeEntryPath(header.filename);
        if (normalized == null) {
          throw FileAccessFailure(
            message: '备份包包含非法条目路径：${header.filename}',
            filePath: archivePath,
          );
        }
        seenEntries.add(normalized);

        if (normalized == manifestEntryPath) {
          manifestHeader = header;
        } else if (requiredDataEntries.contains(normalized)) {
          if (collectPayloadHeaders) {
            dataHeaders[normalized] = header;
          }
        } else if (normalized.startsWith('fonts/')) {
          final subPath = normalized.substring('fonts/'.length);
          if (subPath.isEmpty || subPath.contains(':')) {
            throw FileAccessFailure(
              message: '备份包包含非法字体路径：$normalized',
              filePath: archivePath,
            );
          }
          final resolved = pathResolver.resolveDataRelativeFile(normalized);
          if (!p.isWithin(
            fontsCanonical,
            p.normalize(p.absolute(resolved.path)),
          )) {
            throw FileAccessFailure(
              message: '备份包字体路径越界：$normalized',
              filePath: archivePath,
            );
          }
          final ext = p.extension(normalized).toLowerCase();
          if (!_supportedFontExtensions.contains(ext)) {
            throw FileAccessFailure(
              message: '备份包包含不支持的字体格式：$normalized',
              filePath: archivePath,
            );
          }
          if (collectPayloadHeaders) {
            fontHeaderMap[normalized] = header;
          }
        }
      }

      if (directory.filePosition < 0) {
        throw FileAccessFailure(
          message: '备份压缩包损坏或格式无效：缺少 ZIP 中央目录',
          filePath: archivePath,
        );
      }
    } on FileAccessFailure {
      rethrow;
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '备份压缩包损坏或格式无效：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }

    if (manifestHeader == null) {
      throw FileAccessFailure(
        message: '备份包缺少 manifest.json',
        filePath: archivePath,
      );
    }

    for (final requiredEntry in requiredDataEntries) {
      if (!seenEntries.contains(requiredEntry)) {
        throw FileAccessFailure(
          message: '备份包缺少数据文件：$requiredEntry',
          filePath: archivePath,
        );
      }
    }

    final fontHeaders = fontHeaderMap.entries
        .map((e) => (relativePath: e.key, header: e.value))
        .toList(growable: false);

    return (
      manifestHeader: manifestHeader,
      requiredHeaders: dataHeaders,
      fontHeaders: fontHeaders,
    );
  }

  static void _validateArchiveFileBeforeOpenSync(String archivePath) {
    if (archivePath.trim().isEmpty) {
      throw FileAccessFailure(message: '备份文件路径不能为空', filePath: archivePath);
    }

    final file = File(archivePath);
    if (!file.existsSync()) {
      throw FileAccessFailure(
        message: '备份文件不存在：$archivePath',
        filePath: archivePath,
      );
    }

    final int length;
    try {
      length = file.lengthSync();
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '读取备份文件失败：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }

    if (length <= 0) {
      throw FileAccessFailure(
        message: '备份文件为空：$archivePath',
        filePath: archivePath,
      );
    }
    if (length > _maxArchiveBytes) {
      throw FileAccessFailure(
        message: '备份文件超过上限（$_maxArchiveBytes 字节）：$archivePath',
        filePath: archivePath,
      );
    }
  }

  static BackupManifest _inspectBackupArchiveSync({
    required String archivePath,
    required int maxSupportedSchemaVersion,
    required String fontsDirPath,
    required String dataRootPath,
    required String cacheRootPath,
    required bool isPortable,
  }) {
    _validateArchiveFileBeforeOpenSync(archivePath);
    final resolver = AppPathResolver.fromRoots(
      dataRootDir: Directory(dataRootPath),
      cacheRootDir: Directory(cacheRootPath),
      isPortable: isPortable,
    );
    final input = InputFileStream(archivePath);
    try {
      final scanned = _scanAndValidateZipDirectorySync(
        input: input,
        archivePath: archivePath,
        pathResolver: resolver,
        fontsDirPath: fontsDirPath,
        collectPayloadHeaders: false,
      );

      final budget = _BackupByteBudget(_maxTotalBytes);
      final manifestBytes = _readHeaderBytesBounded(
        scanned.manifestHeader,
        archivePath,
        manifestEntryPath,
        budget,
      );
      return _parseManifest(
        _decodeJsonMapBytes(manifestBytes, archivePath, manifestEntryPath),
        archivePath,
        maxSupportedSchemaVersion,
      );
    } on FileAccessFailure {
      rethrow;
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '备份包解析校验失败：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    } finally {
      input.closeSync();
    }
  }

  static _ParsedBackupArchive _readAndValidateArchiveSync({
    required String archivePath,
    required int maxSupportedSchemaVersion,
    required String fontsDirPath,
    required String dataRootPath,
    required String cacheRootPath,
    required bool isPortable,
  }) {
    _validateArchiveFileBeforeOpenSync(archivePath);
    final resolver = AppPathResolver.fromRoots(
      dataRootDir: Directory(dataRootPath),
      cacheRootDir: Directory(cacheRootPath),
      isPortable: isPortable,
    );
    final input = InputFileStream(archivePath);
    try {
      final scanned = _scanAndValidateZipDirectorySync(
        input: input,
        archivePath: archivePath,
        pathResolver: resolver,
        fontsDirPath: fontsDirPath,
        collectPayloadHeaders: true,
      );

      final budget = _BackupByteBudget(_maxTotalBytes);
      final manifestBytes = _readHeaderBytesBounded(
        scanned.manifestHeader,
        archivePath,
        manifestEntryPath,
        budget,
      );
      final manifest = _parseManifest(
        _decodeJsonMapBytes(manifestBytes, archivePath, manifestEntryPath),
        archivePath,
        maxSupportedSchemaVersion,
      );

      final requiredHeaders = scanned.requiredHeaders;
      final groups = _parseList(
        requiredHeaders[bookGroupsEntryPath]!,
        archivePath,
        bookGroupsEntryPath,
        budget,
        _bookGroupFromJson,
      );
      final books = _parseList(
        requiredHeaders[booksEntryPath]!,
        archivePath,
        booksEntryPath,
        budget,
        _bookFromJson,
      );
      final progress = _parseList(
        requiredHeaders[readingProgressEntryPath]!,
        archivePath,
        readingProgressEntryPath,
        budget,
        _readingProgressFromJson,
      );
      final bookmarks = _parseList(
        requiredHeaders[bookmarksEntryPath]!,
        archivePath,
        bookmarksEntryPath,
        budget,
        _bookmarkFromJson,
      );
      final sources = _parseList(
        requiredHeaders[bookSourcesEntryPath]!,
        archivePath,
        bookSourcesEntryPath,
        budget,
        _bookSourceFromJson,
      );
      final rules = _parseList(
        requiredHeaders[replaceRulesEntryPath]!,
        archivePath,
        replaceRulesEntryPath,
        budget,
        _replaceRuleFromJson,
      );
      final themes = _parseList(
        requiredHeaders[readerThemesEntryPath]!,
        archivePath,
        readerThemesEntryPath,
        budget,
        _readerThemeFromJson,
      );
      final settings = _parseList(
        requiredHeaders[appSettingsEntryPath]!,
        archivePath,
        appSettingsEntryPath,
        budget,
        _appSettingFromJson,
      );

      final actualCounts = <String, int>{
        'book_groups': groups.length,
        'books': books.length,
        'reading_progress': progress.length,
        'bookmarks': bookmarks.length,
        'book_sources': sources.length,
        'replace_rules': rules.length,
        'reader_themes': themes.length,
        'app_settings': settings.length,
      };
      for (final entry in actualCounts.entries) {
        final declared = manifest.recordCounts[entry.key];
        if (declared != null && declared != entry.value) {
          throw FileAccessFailure(
            message:
                '备份包校验失败：${entry.key} 声明数量 ($declared) 与实际记录数 (${entry.value}) 不一致',
            filePath: archivePath,
          );
        }
      }

      final fonts = <({String relativePath, Uint8List bytes})>[];
      for (final fontEntry in scanned.fontHeaders) {
        final fontBytes = _readHeaderBytesBounded(
          fontEntry.header,
          archivePath,
          fontEntry.relativePath,
          budget,
        );
        if (fontBytes.isEmpty) {
          throw FileAccessFailure(
            message: '备份包中的字体文件为空：${fontEntry.relativePath}',
            filePath: archivePath,
          );
        }
        fonts.add((relativePath: fontEntry.relativePath, bytes: fontBytes));
      }

      final declaredFonts = manifest.recordCounts['fonts'];
      if (declaredFonts != null && declaredFonts != fonts.length) {
        throw FileAccessFailure(
          message:
              '备份包校验失败：fonts 声明数量 ($declaredFonts) 与实际文件数 (${fonts.length}) 不一致',
          filePath: archivePath,
        );
      }

      return _ParsedBackupArchive(
        manifest: manifest,
        bookGroups: groups,
        books: books,
        readingProgress: progress,
        bookmarks: bookmarks,
        bookSources: sources,
        replaceRules: rules,
        readerThemes: themes,
        appSettings: settings,
        fonts: fonts,
      );
    } on FileAccessFailure {
      rethrow;
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '备份包解析校验失败：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    } finally {
      input.closeSync();
    }
  }

  static String? _normalizeEntryPath(String rawName) {
    var normalized = rawName.replaceAll('\\', '/').trim();
    while (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.contains('\u0000')) {
      return null;
    }
    final segments = normalized.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return null;
      }
    }
    return normalized;
  }

  static Uint8List _readHeaderBytesBounded(
    ZipFileHeader header,
    String archivePath,
    String entryPath,
    _BackupByteBudget budget,
  ) {
    try {
      final zf = header.file;
      if (zf == null) {
        throw FileAccessFailure(
          message: '无法读取压缩包条目：$entryPath',
          filePath: archivePath,
        );
      }
      zf.verify = true;
      zf.throwOnError = true;
      final archiveFile = ArchiveFile.file(
        header.filename,
        zf.uncompressedSize,
        zf,
      )..compression = zf.compressionMethod;
      final initialReserve =
          (header.uncompressedSize > 0 && header.uncompressedSize <= 1 << 20)
          ? header.uncompressedSize
          : null;
      final memOut = OutputMemoryStream(size: initialReserve);
      final bounded = _BoundedMemoryOutputStream(
        delegate: memOut,
        maxEntryBytes: _maxEntryBytes,
        totalBudget: budget,
        entryPath: entryPath,
        archivePath: archivePath,
      );
      archiveFile.writeContent(bounded, freeMemory: true);
      archiveFile.clear();
      return memOut.getBytes();
    } catch (error, stackTrace) {
      if (error is FileAccessFailure) rethrow;
      throw FileAccessFailure(
        message: '备份条目损坏 ($entryPath)：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  static Map<String, Object?> _decodeJsonMapBytes(
    Uint8List bytes,
    String archivePath,
    String entryPath,
  ) {
    try {
      final text = utf8.decode(bytes, allowMalformed: false);
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        throw const FormatException('Expected JSON object');
      }
      return Map<String, Object?>.from(decoded);
    } catch (error, stackTrace) {
      throw FileAccessFailure(
        message: '无效的 JSON 对象 ($entryPath)：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  static List<T> _parseList<T>(
    ZipFileHeader header,
    String archivePath,
    String entryPath,
    _BackupByteBudget budget,
    T Function(Map<String, Object?> json) mapper,
  ) {
    final bytes = _readHeaderBytesBounded(
      header,
      archivePath,
      entryPath,
      budget,
    );
    try {
      final text = utf8.decode(bytes, allowMalformed: false);
      final decoded = jsonDecode(text);
      if (decoded is! List) {
        throw const FormatException('Expected JSON array');
      }
      final items = <T>[];
      for (final element in decoded) {
        if (element is! Map) {
          throw const FormatException('Expected JSON object item in array');
        }
        items.add(mapper(Map<String, Object?>.from(element)));
      }
      return items;
    } catch (error, stackTrace) {
      if (error is FileAccessFailure) rethrow;
      throw FileAccessFailure(
        message: '解析数据表 $entryPath 失败：$error',
        filePath: archivePath,
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  static BackupManifest _parseManifest(
    Map<String, Object?> json,
    String archivePath,
    int maxSupportedSchemaVersion,
  ) {
    final formatVersion = _requireInt(json, 'formatVersion');
    if (formatVersion < 1 || formatVersion > supportedFormatVersion) {
      throw FileAccessFailure(
        message: '不支持的备份格式版本：v$formatVersion',
        filePath: archivePath,
      );
    }

    final appVersion = _requireNonEmptyString(json, 'appVersion');
    final schemaVersion = _requireInt(json, 'schemaVersion');
    if (schemaVersion < 1 || schemaVersion > maxSupportedSchemaVersion) {
      throw FileAccessFailure(
        message:
            '备份数据库 Schema 版本 (v$schemaVersion) 高于当前应用支持版本 (v$maxSupportedSchemaVersion)',
        filePath: archivePath,
      );
    }

    final exportedAt = _requireDateTime(json, 'exportedAt');
    final rawCounts = json['counts'] ?? json['recordCounts'];
    if (rawCounts is! Map) {
      throw FileAccessFailure(
        message: 'manifest.json 缺少有效的 counts 字段',
        filePath: archivePath,
      );
    }

    final counts = <String, int>{};
    for (final entry in rawCounts.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! num) {
        throw FileAccessFailure(
          message: 'manifest.json counts 字段格式无效',
          filePath: archivePath,
        );
      }
      counts[key] = value.toInt();
    }

    return BackupManifest(
      formatVersion: formatVersion,
      appVersion: appVersion,
      schemaVersion: schemaVersion,
      exportedAt: exportedAt,
      recordCounts: counts,
    );
  }
}

class _BackupByteBudget {
  _BackupByteBudget(this.maxTotalBytes);

  final int maxTotalBytes;
  int _written = 0;

  int get remaining => maxTotalBytes - _written;

  void consume(int count) {
    _written += count;
  }
}

class _BoundedMemoryOutputStream implements OutputStream {
  _BoundedMemoryOutputStream({
    required this.delegate,
    required this.maxEntryBytes,
    required this.totalBudget,
    required this.entryPath,
    required this.archivePath,
  });

  final OutputMemoryStream delegate;
  final int maxEntryBytes;
  final _BackupByteBudget totalBudget;
  final String entryPath;
  final String archivePath;
  int _entryWritten = 0;

  @override
  ByteOrder get byteOrder => delegate.byteOrder;

  @override
  set byteOrder(ByteOrder value) => delegate.byteOrder = value;

  @override
  int get length => delegate.length;

  @override
  bool get isOpen => delegate.isOpen;

  @override
  void open() => delegate.open();

  @override
  Future<void> close() => delegate.close();

  @override
  void closeSync() => delegate.closeSync();

  @override
  void clear() => delegate.clear();

  @override
  void flush() => delegate.flush();

  @override
  void reserve(int total) {
    if (total > 0) {
      _ensureAvailable(total);
      delegate.reserve(total);
    }
  }

  @override
  void writeByte(int value) {
    _consume(1);
    delegate.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _consume(count);
    delegate.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    final count = end - start;
    _consume(count);
    delegate.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    if (stream is InputDecodeStream) {
      final held = stream.position;
      final chunk = Uint8List(16 * 1024);
      try {
        while (!stream.isEOS) {
          final got = stream.readInto(chunk, 0, chunk.length);
          if (got <= 0) return;
          _consume(got);
          delegate.writeBytes(chunk, length: got);
        }
      } finally {
        stream.setPosition(held);
      }
      return;
    }

    var left = stream.length;
    if (left <= 0) return;
    _ensureAvailable(left);
    final held = stream.position;
    const maxChunkSize = 1 << 20;
    final chunk = Uint8List(left < maxChunkSize ? left : maxChunkSize);
    try {
      while (left > 0) {
        final toRead = left < chunk.length ? left : chunk.length;
        final got = stream.readInto(chunk, 0, toRead);
        if (got <= 0) return;
        _consume(got);
        delegate.writeBytes(chunk, length: got);
        left -= got;
      }
    } finally {
      stream.setPosition(held);
    }
  }

  @override
  void writeUint16(int value) {
    _consume(2);
    delegate.writeUint16(value);
  }

  @override
  void writeUint32(int value) {
    _consume(4);
    delegate.writeUint32(value);
  }

  @override
  void writeUint64(int value) {
    _consume(8);
    delegate.writeUint64(value);
  }

  @override
  void writeBackReference(int distance, int count) {
    _consume(count);
    delegate.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => delegate.subset(start, end);

  @override
  Uint8List getBytes() => delegate.getBytes();

  void _ensureAvailable(int count) {
    if (count <= 0) return;
    if (count > maxEntryBytes - _entryWritten) {
      throw FileAccessFailure(
        message: '备份包内单个文件超过上限：$entryPath',
        filePath: archivePath,
      );
    }
    if (count > totalBudget.remaining) {
      throw FileAccessFailure(
        message: '备份包解压总大小超过上限',
        filePath: archivePath,
      );
    }
  }

  void _consume(int count) {
    if (count <= 0) return;
    _ensureAvailable(count);
    _entryWritten += count;
    totalBudget.consume(count);
  }
}

class _ParsedBackupArchive {
  final BackupManifest manifest;
  final List<BookGroup> bookGroups;
  final List<Book> books;
  final List<ReadingProgress> readingProgress;
  final List<Bookmark> bookmarks;
  final List<BookSource> bookSources;
  final List<ReplaceRule> replaceRules;
  final List<ReaderTheme> readerThemes;
  final List<AppSetting> appSettings;
  final List<({String relativePath, Uint8List bytes})> fonts;

  const _ParsedBackupArchive({
    required this.manifest,
    required this.bookGroups,
    required this.books,
    required this.readingProgress,
    required this.bookmarks,
    required this.bookSources,
    required this.replaceRules,
    required this.readerThemes,
    required this.appSettings,
    required this.fonts,
  });
}

Map<String, Object?> _bookGroupToJson(BookGroup group) {
  return <String, Object?>{
    'id': group.id,
    'name': group.name,
    'sort_order': group.sortOrder,
    'created_at': toEpochMs(group.createdAt),
    'updated_at': toEpochMs(group.updatedAt),
  };
}

BookGroup _bookGroupFromJson(Map<String, Object?> json) {
  return BookGroup(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    sortOrder: _optionalInt(json, 'sort_order') ?? 0,
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _bookToJson(Book book) {
  return <String, Object?>{
    'id': book.id,
    'source_id': book.sourceId,
    'provider_type': providerTypeToDb(book.providerType),
    'origin_book_url': book.originBookUrl,
    'toc_url': book.tocUrl,
    'title': book.title,
    'author': book.author,
    'cover_path': book.coverPath,
    'intro': book.intro,
    'local_file_path': book.localFilePath,
    'file_encoding': book.fileEncoding,
    'file_size_bytes': book.fileSizeBytes,
    'file_hash': book.fileHash,
    'group_id': book.groupId,
    'is_pinned': book.isPinned,
    'total_chapters': book.totalChapters,
    'unread_count': book.unreadCount,
    'last_chapter_title': book.lastChapterTitle,
    'last_read_at': toEpochMsNullable(book.lastReadAt),
    'latest_chapter_at': toEpochMsNullable(book.latestChapterAt),
    'created_at': toEpochMs(book.createdAt),
    'updated_at': toEpochMs(book.updatedAt),
  };
}

Book _bookFromJson(Map<String, Object?> json) {
  return Book(
    id: _requireNonEmptyString(json, 'id'),
    sourceId: _optionalString(json, 'source_id'),
    providerType: providerTypeFromDb(_requireString(json, 'provider_type')),
    originBookUrl: _optionalString(json, 'origin_book_url'),
    tocUrl: _optionalString(json, 'toc_url'),
    title: _requireString(json, 'title'),
    author: _optionalString(json, 'author') ?? '',
    coverPath: _optionalString(json, 'cover_path'),
    intro: _optionalString(json, 'intro') ?? '',
    localFilePath: _optionalString(json, 'local_file_path'),
    fileEncoding: _optionalString(json, 'file_encoding'),
    fileSizeBytes: _optionalInt(json, 'file_size_bytes'),
    fileHash: _optionalString(json, 'file_hash'),
    groupId: _optionalString(json, 'group_id'),
    isPinned: _optionalBool(json, 'is_pinned') ?? false,
    totalChapters: _optionalInt(json, 'total_chapters') ?? 0,
    unreadCount: _optionalInt(json, 'unread_count') ?? 0,
    lastChapterTitle: _optionalString(json, 'last_chapter_title') ?? '',
    lastReadAt: _optionalDateTime(json, 'last_read_at'),
    latestChapterAt: _optionalDateTime(json, 'latest_chapter_at'),
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _readingProgressToJson(ReadingProgress progress) {
  return <String, Object?>{
    'book_id': progress.bookId,
    'chapter_index': progress.chapterIndex,
    'char_offset': progress.charOffset,
    'chapter_title_snapshot': progress.chapterTitleSnapshot,
    'progress_percent': progress.progressPercent,
    'reading_duration_sec': progress.readingDurationSec,
    'updated_at': toEpochMs(progress.updatedAt),
    'device_id': progress.deviceId,
  };
}

ReadingProgress _readingProgressFromJson(Map<String, Object?> json) {
  return ReadingProgress(
    bookId: _requireNonEmptyString(json, 'book_id'),
    chapterIndex: _optionalInt(json, 'chapter_index') ?? 0,
    charOffset: _optionalInt(json, 'char_offset') ?? 0,
    chapterTitleSnapshot: _optionalString(json, 'chapter_title_snapshot') ?? '',
    progressPercent: _optionalDouble(json, 'progress_percent') ?? 0.0,
    readingDurationSec: _optionalInt(json, 'reading_duration_sec') ?? 0,
    updatedAt: _requireDateTime(json, 'updated_at'),
    deviceId: _optionalString(json, 'device_id') ?? '',
  );
}

Map<String, Object?> _bookmarkToJson(Bookmark bookmark) {
  return <String, Object?>{
    'id': bookmark.id,
    'book_id': bookmark.bookId,
    'chapter_index': bookmark.chapterIndex,
    'char_offset': bookmark.charOffset,
    'excerpt': bookmark.excerpt,
    'note': bookmark.note,
    'created_at': toEpochMs(bookmark.createdAt),
  };
}

Bookmark _bookmarkFromJson(Map<String, Object?> json) {
  return Bookmark(
    id: _requireNonEmptyString(json, 'id'),
    bookId: _requireNonEmptyString(json, 'book_id'),
    chapterIndex: _requireInt(json, 'chapter_index'),
    charOffset: _requireInt(json, 'char_offset'),
    excerpt: _requireString(json, 'excerpt'),
    note: _optionalString(json, 'note') ?? '',
    createdAt: _requireDateTime(json, 'created_at'),
  );
}

Map<String, Object?> _bookSourceToJson(BookSource source) {
  return <String, Object?>{
    'id': source.id,
    'name': source.name,
    'group_name': source.groupName,
    'engine_type': sourceEngineTypeToDb(source.engineType),
    'base_url': source.baseUrl,
    'raw_definition': source.rawDefinition,
    'enabled': source.enabled,
    'weight': source.weight,
    'rate_limit_ms': source.rateLimitMs,
    'last_check_status': sourceCheckStatusToDb(source.lastCheckStatus),
    'last_error_summary': source.lastErrorSummary,
    'created_at': toEpochMs(source.createdAt),
    'updated_at': toEpochMs(source.updatedAt),
  };
}

BookSource _bookSourceFromJson(Map<String, Object?> json) {
  return BookSource(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    groupName: _optionalString(json, 'group_name') ?? '默认',
    engineType: sourceEngineTypeFromDb(_requireString(json, 'engine_type')),
    baseUrl: _requireString(json, 'base_url'),
    rawDefinition: _requireString(json, 'raw_definition'),
    enabled: _optionalBool(json, 'enabled') ?? true,
    weight: _optionalInt(json, 'weight') ?? 0,
    rateLimitMs: _optionalInt(json, 'rate_limit_ms') ?? 500,
    lastCheckStatus: sourceCheckStatusFromDb(
      _optionalString(json, 'last_check_status') ?? 'unknown',
    ),
    lastErrorSummary: _optionalString(json, 'last_error_summary'),
    createdAt: _requireDateTime(json, 'created_at'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _replaceRuleToJson(ReplaceRule rule) {
  return <String, Object?>{
    'id': rule.id,
    'name': rule.name,
    'group_name': rule.groupName,
    'pattern': rule.pattern,
    'replacement': rule.replacement,
    'is_regex': rule.isRegex,
    'scope_type': ruleScopeTypeToDb(rule.scopeType),
    'scope_target_id': rule.scopeTargetId,
    'enabled': rule.enabled,
    'sort_order': rule.sortOrder,
    'updated_at': toEpochMs(rule.updatedAt),
  };
}

ReplaceRule _replaceRuleFromJson(Map<String, Object?> json) {
  return ReplaceRule(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    groupName: _optionalString(json, 'group_name') ?? '通用',
    pattern: _requireString(json, 'pattern'),
    replacement: _optionalString(json, 'replacement') ?? '',
    isRegex: _optionalBool(json, 'is_regex') ?? true,
    scopeType: ruleScopeTypeFromDb(
      _optionalString(json, 'scope_type') ?? 'global',
    ),
    scopeTargetId: _optionalString(json, 'scope_target_id'),
    enabled: _optionalBool(json, 'enabled') ?? true,
    sortOrder: _optionalInt(json, 'sort_order') ?? 0,
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _readerThemeToJson(ReaderTheme theme) {
  return <String, Object?>{
    'id': theme.id,
    'name': theme.name,
    'is_builtin': theme.isBuiltin,
    'is_dark': theme.isDark,
    'bg_color': theme.bgColor,
    'text_color': theme.textColor,
    'secondary_text_color': theme.secondaryTextColor,
    'bg_texture_path': theme.bgTexturePath,
    'font_family': theme.fontFamily,
    'font_path': theme.fontPath,
    'font_size': theme.fontSize,
    'font_weight': theme.fontWeight,
    'line_height': theme.lineHeight,
    'paragraph_spacing': theme.paragraphSpacing,
    'letter_spacing': theme.letterSpacing,
    'paragraph_indent_chars': theme.paragraphIndentChars,
    'margin_horizontal': theme.marginHorizontal,
    'margin_vertical': theme.marginVertical,
    'column_mode': columnModeToDb(theme.columnMode),
    'max_content_width': theme.maxContentWidth,
    'page_turn_mode': pageTurnModeToDb(theme.pageTurnMode),
    'enable_punctuation_hanging': theme.enablePunctuationHanging,
    'enable_cjk_spacing': theme.enableCjkSpacing,
    'updated_at': toEpochMs(theme.updatedAt),
  };
}

ReaderTheme _readerThemeFromJson(Map<String, Object?> json) {
  return ReaderTheme(
    id: _requireNonEmptyString(json, 'id'),
    name: _requireString(json, 'name'),
    isBuiltin: _optionalBool(json, 'is_builtin') ?? false,
    isDark: _optionalBool(json, 'is_dark') ?? false,
    bgColor: _requireInt(json, 'bg_color'),
    textColor: _requireInt(json, 'text_color'),
    secondaryTextColor: _requireInt(json, 'secondary_text_color'),
    bgTexturePath: _optionalString(json, 'bg_texture_path'),
    fontFamily: _optionalString(json, 'font_family') ?? 'system',
    fontPath: _optionalString(json, 'font_path'),
    fontSize: _optionalDouble(json, 'font_size') ?? 18.0,
    fontWeight: _optionalInt(json, 'font_weight') ?? 400,
    lineHeight: _optionalDouble(json, 'line_height') ?? 1.65,
    paragraphSpacing: _optionalDouble(json, 'paragraph_spacing') ?? 12.0,
    letterSpacing: _optionalDouble(json, 'letter_spacing') ?? 0.2,
    paragraphIndentChars: _optionalInt(json, 'paragraph_indent_chars') ?? 2,
    marginHorizontal: _optionalDouble(json, 'margin_horizontal') ?? 20.0,
    marginVertical: _optionalDouble(json, 'margin_vertical') ?? 24.0,
    columnMode: columnModeFromDb(
      _optionalString(json, 'column_mode') ?? 'auto',
    ),
    maxContentWidth: _optionalDouble(json, 'max_content_width') ?? 760.0,
    pageTurnMode: pageTurnModeFromDb(
      _optionalString(json, 'page_turn_mode') ?? 'cover',
    ),
    enablePunctuationHanging:
        _optionalBool(json, 'enable_punctuation_hanging') ?? true,
    enableCjkSpacing: _optionalBool(json, 'enable_cjk_spacing') ?? true,
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

Map<String, Object?> _appSettingToJson(AppSetting setting) {
  return <String, Object?>{
    'key': setting.key,
    'value': setting.value,
    'updated_at': toEpochMs(setting.updatedAt),
  };
}

AppSetting _appSettingFromJson(Map<String, Object?> json) {
  return AppSetting(
    key: _requireNonEmptyString(json, 'key'),
    value: _requireString(json, 'value'),
    updatedAt: _requireDateTime(json, 'updated_at'),
  );
}

String _requireString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('Missing or invalid string field "$key"');
  }
  return value;
}

String _requireNonEmptyString(Map<String, Object?> json, String key) {
  final value = _requireString(json, key);
  if (value.trim().isEmpty) {
    throw FormatException('Field "$key" must not be empty');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Invalid string field "$key"');
  }
  return value;
}

int _requireInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is int) return value;
  if (value is num && value == value.roundToDouble()) return value.toInt();
  throw FormatException('Missing or invalid integer field "$key"');
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is int) return value;
  if (value is num && value == value.roundToDouble()) return value.toInt();
  throw FormatException('Invalid integer field "$key"');
}

double? _optionalDouble(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is num) return value.toDouble();
  throw FormatException('Invalid numeric field "$key"');
}

bool? _optionalBool(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is bool) return value;
  if (value is int && (value == 0 || value == 1)) return value == 1;
  throw FormatException('Invalid boolean field "$key"');
}

DateTime _requireDateTime(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is int) {
    return fromEpochMs(value);
  }
  if (value is String) {
    return DateTime.parse(value).toUtc();
  }
  throw FormatException('Missing or invalid timestamp field "$key"');
}

DateTime? _optionalDateTime(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is int) {
    return fromEpochMs(value);
  }
  if (value is String) {
    return DateTime.parse(value).toUtc();
  }
  throw FormatException('Invalid timestamp field "$key"');
}
