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

part 'backup_archive_codec.dart';
part 'backup_json_mappers.dart';
part 'backup_streaming_io.dart';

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
      () => _inspectBackupArchiveSyncImpl(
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
      () => _exportBackupArchiveSyncImpl(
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

  Future<_ParsedBackupArchive> _readAndValidateArchive(String archivePath) {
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
      () => _readAndValidateArchiveSyncImpl(
        archivePath: archivePath,
        maxSupportedSchemaVersion: maxSupportedSchemaVersion,
        fontsDirPath: fontsDirPath,
        dataRootPath: dataRootPath,
        cacheRootPath: cacheRootPath,
        isPortable: isPortable,
      ),
    );
  }

  /// Exposes [_writeArchiveAtomicallyImpl] for regression testing of `.bak`
  /// preservation and rollback semantics on replacement failures.
  static String writeArchiveAtomicallyForTest({
    required String targetArchivePath,
    required void Function(File tempFile) writeTempArchive,
    void Function(File tempFile, File targetFile)? onReplaceTarget,
  }) {
    return _writeArchiveAtomicallyImpl(
      targetArchivePath: targetArchivePath,
      writeTempArchive: writeTempArchive,
      onReplaceTarget: onReplaceTarget,
    );
  }

  Future<void> _restoreCustomFonts(
    List<({String relativePath, Uint8List bytes})> fonts,
  ) {
    if (fonts.isEmpty) return Future<void>.value();
    return _runRestoreCustomFontsInIsolateImpl(
      fonts: fonts,
      dataRootPath: _pathResolver.dataRootDir.path,
      cacheRootPath: _pathResolver.cacheRootDir.path,
      isPortable: _pathResolver.isPortable,
      fontsDirPath: _pathResolver.fontsDir.path,
    );
  }
}
