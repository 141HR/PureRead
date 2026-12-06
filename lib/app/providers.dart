import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:path/path.dart' as p;

import '../application/backup/backup_providers.dart';
import '../application/bookshelf/local_epub_providers.dart';
import '../application/core_providers.dart';
import '../application/m2_providers.dart';
import '../application/reader/in_book_search_service.dart';
import '../application/reader/local_epub_reader_provider.dart';
import '../application/reader/tts_controller.dart';
import '../application/update/update.dart';
import '../domain/domain.dart';
import '../engine/reader_engine/reader_engine.dart';
import '../engine/source_engine/local_epub/local_epub.dart';
import '../engine/source_engine/local_txt/local_txt.dart';
import '../engine/source_engine/sanitizer/sanitizer.dart';
import '../engine/source_engine/source_registry.dart';
import '../infrastructure/database/database.dart';
import '../infrastructure/database/drift_backup_repository.dart';
import '../infrastructure/network/source_http_client.dart';
import '../infrastructure/platform/platform_bridge.dart';
import '../infrastructure/storage/chapter_cache_store.dart';
import '../infrastructure/storage/storage.dart';
import '../infrastructure/tts/tts.dart';
import '../infrastructure/update/update.dart';

/// Viewport width breakpoint separating mobile bottom-tab layout from desktop
/// side-rail layout.
const double kDesktopLayoutBreakpoint = 720.0;

/// Application metadata exposed to the presentation layer.
final appTitleProvider = Provider<String>((ref) => 'PureRead');

/// Long-lived runtime services owning the SQLite database, storage resolver,
/// background TXT isolate worker, local TXT & EPUB providers, font storage
/// service, online HTTP client, chapter cache store, source engine registry,
/// and backup repository.
class PureReadRuntime {
  factory PureReadRuntime({
    required AppPathResolver pathResolver,
    required AppDatabase database,
    required TxtIsolateWorker txtIsolateWorker,
    required LocalTxtProvider localTxtProvider,
    EpubIsolateWorker? epubIsolateWorker,
    LocalEpubProvider? localEpubProvider,
    required FontStorageService fontStorageService,
    SourceHttpClient? sourceHttpClient,
    ChapterCacheStore? chapterCacheStore,
    BookProviderFactory? bookProviderFactory,
    SourceImportExportService? sourceImportExportService,
    DriftBackupRepository? backupRepository,
    String appVersion = kFallbackAppVersion,
  }) {
    final resolvedHttpClient =
        sourceHttpClient ?? SourceHttpClient(blockPrivateHosts: true);
    final resolvedEpubProvider =
        localEpubProvider ??
        LocalEpubProvider(worker: epubIsolateWorker ?? EpubIsolateWorker());
    final resolvedEpubWorker =
        epubIsolateWorker ?? resolvedEpubProvider.worker;
    return PureReadRuntime._(
      pathResolver: pathResolver,
      database: database,
      txtIsolateWorker: txtIsolateWorker,
      localTxtProvider: localTxtProvider,
      epubIsolateWorker: resolvedEpubWorker,
      localEpubProvider: resolvedEpubProvider,
      fontStorageService: fontStorageService,
      sourceHttpClient: resolvedHttpClient,
      chapterCacheStore: chapterCacheStore ?? ChapterCacheStore(pathResolver),
      bookProviderFactory:
          bookProviderFactory ??
          BookProviderFactory(httpClient: resolvedHttpClient),
      sourceImportExportService:
          sourceImportExportService ?? const SourceImportExportService(),
      backupRepository:
          backupRepository ??
          DriftBackupRepository(
            database,
            pathResolver,
            appVersion: appVersion,
          ),
    );
  }

  PureReadRuntime._({
    required this.pathResolver,
    required this.database,
    required this.txtIsolateWorker,
    required this.localTxtProvider,
    required this.epubIsolateWorker,
    required this.localEpubProvider,
    required this.fontStorageService,
    required this.sourceHttpClient,
    required this.chapterCacheStore,
    required this.bookProviderFactory,
    required this.sourceImportExportService,
    required this.backupRepository,
  });

  final AppPathResolver pathResolver;
  final AppDatabase database;
  final TxtIsolateWorker txtIsolateWorker;
  final LocalTxtProvider localTxtProvider;
  final EpubIsolateWorker? epubIsolateWorker;
  final LocalEpubProvider localEpubProvider;
  final FontStorageService fontStorageService;
  final SourceHttpClient sourceHttpClient;
  final ChapterCacheStore chapterCacheStore;
  final BookProviderFactory bookProviderFactory;
  final SourceImportExportService sourceImportExportService;
  final DriftBackupRepository backupRepository;

  Future<void>? _disposeFuture;

  /// Whether [dispose] has already been initiated.
  bool get isDisposed => _disposeFuture != null;

  /// Idempotently closes the HTTP client, releases the TXT and EPUB
  /// providers/isolate workers, and closes the SQLite database.
  Future<void> dispose() {
    return _disposeFuture ??= _disposeInternal();
  }

  Future<void> _disposeInternal() async {
    sourceHttpClient.close();
    await localTxtProvider.dispose();
    await txtIsolateWorker.dispose();
    await localEpubProvider.dispose();
    await epubIsolateWorker?.dispose();
    await database.close();
  }
}

/// Resolves runtime `appVersion` via [AppUpdatePlatformBridge.getRuntimeInfo],
/// falling back cleanly to [kFallbackAppVersion] if native metadata is empty
/// or unavailable.
Future<String> resolveRuntimeAppVersion(AppUpdatePlatformBridge bridge) async {
  try {
    final runtimeInfo = await bridge.getRuntimeInfo();
    final raw = runtimeInfo.rawVersion.trim();
    if (raw.isNotEmpty) {
      return raw;
    }
    final canonical = runtimeInfo.version.canonical.trim();
    if (canonical.isNotEmpty) {
      return canonical;
    }
  } catch (error, stackTrace) {
    developer.log(
      'Failed to resolve runtime appVersion via AppUpdatePlatformBridge; falling back to $kFallbackAppVersion',
      name: 'bootstrap',
      error: error,
      stackTrace: stackTrace,
    );
  }
  return kFallbackAppVersion;
}

/// Resolves application directories, opens the SQLite database with backup
/// protection, and initializes production M1/M2/M3 runtime services.
Future<PureReadRuntime> bootstrapPureReadRuntime({
  AppPathResolver? pathResolver,
  bool useBackgroundDatabaseIsolate = true,
  AppUpdatePlatformBridge? appUpdateBridge,
}) async {
  final resolver = pathResolver ?? await AppPathResolver.resolve();
  final resolvedAppVersion = await resolveRuntimeAppVersion(
    appUpdateBridge ?? MethodChannelAppUpdateBridge(),
  );
  final database = AppDatabase.forFile(
    resolver.databaseFile,
    backupsDirPath: resolver.dbBackupsDir.path,
    useBackgroundIsolate: useBackgroundDatabaseIsolate,
  );
  final txtWorker = TxtIsolateWorker();
  final txtProvider = LocalTxtProvider(worker: txtWorker);
  final epubWorker = EpubIsolateWorker();
  final epubProvider = LocalEpubProvider(worker: epubWorker);
  final fontStorage = FontStorageService(resolver);
  final sourceHttpClient = SourceHttpClient(blockPrivateHosts: true);
  final chapterCacheStore = ChapterCacheStore(resolver);
  final bookProviderFactory = BookProviderFactory(httpClient: sourceHttpClient);
  const sourceImportExportService = SourceImportExportService();
  final backupRepository = DriftBackupRepository(
    database,
    resolver,
    appVersion: resolvedAppVersion,
  );

  try {
    // Trigger initial database opening, PRAGMA setup, and seed population
    // while mapping any SQLite startup failures into AppFailure.
    await DriftBookRepository(database).listGroups();
  } catch (error, stackTrace) {
    sourceHttpClient.close();
    await txtProvider.dispose();
    await txtWorker.dispose();
    await epubProvider.dispose();
    await epubWorker.dispose();
    await database.close();
    if (error is AppFailure) rethrow;
    throw DatabaseFailure(
      message: 'Failed to initialize PureRead database: $error',
      cause: error,
      stackTrace: stackTrace,
    );
  }

  return PureReadRuntime(
    pathResolver: resolver,
    database: database,
    txtIsolateWorker: txtWorker,
    localTxtProvider: txtProvider,
    epubIsolateWorker: epubWorker,
    localEpubProvider: epubProvider,
    fontStorageService: fontStorage,
    sourceHttpClient: sourceHttpClient,
    chapterCacheStore: chapterCacheStore,
    bookProviderFactory: bookProviderFactory,
    sourceImportExportService: sourceImportExportService,
    backupRepository: backupRepository,
  );
}

class _FontStorageGatewayAdapter implements FontLoaderGateway {
  const _FontStorageGatewayAdapter(this._storage);

  final FontStorageService _storage;

  @override
  Future<({String fontFamily, String relativeFontPath})> importAndRegisterFont(
    String sourcePath,
  ) {
    return _storage.importAndRegisterFont(sourcePath);
  }

  @override
  Future<void> ensureFontLoaded(
    String fontFamily,
    String? relativeFontPath,
  ) {
    return _storage.ensureFontLoaded(fontFamily, relativeFontPath);
  }
}

class _BookProviderFactoryGatewayAdapter implements BookProviderFactoryGateway {
  const _BookProviderFactoryGatewayAdapter(this._factory);

  final BookProviderFactory _factory;

  @override
  BookProvider createProvider(BookSource source) =>
      _factory.createProvider(source);
}

class _SourceImportExportGatewayAdapter implements SourceImportExportGateway {
  const _SourceImportExportGatewayAdapter(this._service);

  final SourceImportExportService _service;

  @override
  Future<SourceImportResult> parseImportText(
    String rawText, {
    String? fileName,
  }) async {
    final batch = await _service.importFromText(rawText, fileName: fileName);
    return _mapBatch(batch);
  }

  @override
  Future<SourceImportResult> parseImportFile(String filePath) async {
    final batch = await _service.importFromFile(filePath);
    return _mapBatch(batch);
  }

  @override
  Future<String> exportSources(List<BookSource> sources) async =>
      _service.exportSources(sources);

  static SourceImportResult _mapBatch(SourceImportBatch batch) {
    return SourceImportResult(
      sources: batch.sources,
      skippedNonTextCount: batch.skippedNonTextCount,
      invalidCount: batch.invalidCount,
      messages: batch.messages,
    );
  }
}

class _ChapterCacheGatewayAdapter implements ChapterCacheGateway {
  const _ChapterCacheGatewayAdapter(this._store, this._pathResolver);

  final ChapterCacheStore _store;
  final AppPathResolver _pathResolver;

  @override
  String buildCacheKey(String bookId, int chapterIndex) =>
      _pathResolver.chapterCacheKey(bookId, chapterIndex);

  @override
  Future<String?> readChapterText(String bookId, int chapterIndex) =>
      _store.readChapter(bookId, chapterIndex);

  @override
  Future<String> writeChapterText(
    String bookId,
    int chapterIndex,
    String rawText,
  ) => _store.writeChapter(bookId, chapterIndex, rawText);

  @override
  Future<void> deleteBookCache(String bookId) => _store.deleteBookCache(bookId);

  @override
  Future<int> getTotalCacheBytes() => _store.getTotalCacheBytes();

  @override
  Future<void> clearAllCache() async {
    await _store.clearAllCache();
  }
}

class _BookFileStorageGatewayAdapter implements BookFileStorageGateway {
  const _BookFileStorageGatewayAdapter(this._pathResolver);

  final AppPathResolver _pathResolver;

  @override
  Future<void> cleanupDeletedBookFiles({
    required List<Book> deletedBooks,
    required Set<String> referencedPaths,
  }) async {
    final importsRoot = p.canonicalize(_pathResolver.importsDir.path);
    final coversRoot = p.canonicalize(_pathResolver.coversDir.path);
    final referenced = referencedPaths.map(p.canonicalize).toSet();

    final candidates = <String>{};
    for (final book in deletedBooks) {
      final localPath = book.localFilePath?.trim();
      if (localPath != null && localPath.isNotEmpty) {
        candidates.add(localPath);
      }
      final coverPath = book.coverPath?.trim();
      if (coverPath != null && coverPath.isNotEmpty) {
        candidates.add(coverPath);
      }
    }

    for (final rawPath in candidates) {
      final canonical = p.canonicalize(rawPath);
      if (referenced.contains(canonical)) continue;
      final inImports = p.isWithin(importsRoot, canonical);
      final inCovers = p.isWithin(coversRoot, canonical);
      // Never touch files outside app-managed storage (e.g. the user's
      // original document picked on desktop).
      if (!inImports && !inCovers) continue;
      try {
        final file = File(canonical);
        if (await file.exists()) {
          await file.delete();
        }
        if (inImports) {
          final parent = file.parent;
          if (p.equals(p.dirname(parent.path), importsRoot) &&
              await parent.exists() &&
              await parent.list().isEmpty) {
            await parent.delete();
          }
        }
      } catch (error, stackTrace) {
        developer.log(
          'Failed to clean up deleted book file: $rawPath',
          name: 'bookshelf',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }
}

/// Builds production Riverpod [Override]s connecting the presentation and
/// application layers to Drift repositories, [IncrementalTextPaginator],
/// [ContentSanitizerImpl], [LocalTxtProvider], [LocalEpubProvider],
/// [FontStorageService], and M2 online/backup gateways.
List<Override> buildPureReadOverrides({
  required AppDatabase database,
  required AppPathResolver pathResolver,
  LocalTxtProvider? localTxtProvider,
  LocalEpubProvider? localEpubProvider,
  FontStorageService? fontStorageService,
  PlatformBridge? platformBridge,
  TtsEngine? ttsEngine,
  SourceHttpClient? sourceHttpClient,
  ChapterCacheStore? chapterCacheStore,
  BookProviderFactory? bookProviderFactory,
  SourceImportExportService? sourceImportExportService,
  DriftBackupRepository? backupRepository,
  AppUpdateRepository? appUpdateRepository,
  AppUpdatePlatformBridge? appUpdateBridge,
  WindowsUpdateInstaller? windowsUpdateInstaller,
  AppBeforeExitCallback? onBeforeAppExit,
  String appVersion = kFallbackAppVersion,
}) {
  final ownsTxtProvider = localTxtProvider == null;
  final txtProvider = localTxtProvider ?? LocalTxtProvider();
  final ownsEpubProvider = localEpubProvider == null;
  final EpubIsolateWorker? ownedEpubWorker =
      ownsEpubProvider ? EpubIsolateWorker() : null;
  final epubProvider =
      localEpubProvider ?? LocalEpubProvider(worker: ownedEpubWorker);
  final fontStorage = fontStorageService ?? FontStorageService(pathResolver);
  final fontGateway = _FontStorageGatewayAdapter(fontStorage);
  final cacheStore = chapterCacheStore ?? ChapterCacheStore(pathResolver);
  final importExportService =
      sourceImportExportService ?? const SourceImportExportService();
  final backupRepo =
      backupRepository ??
      DriftBackupRepository(
        database,
        pathResolver,
        appVersion: appVersion,
      );

  return <Override>[
    bookRepositoryProvider.overrideWithValue(DriftBookRepository(database)),
    themeRepositoryProvider.overrideWithValue(DriftThemeRepository(database)),
    sourceRepositoryProvider.overrideWithValue(DriftSourceRepository(database)),
    readerPaginatorProvider.overrideWith((ref) => IncrementalTextPaginator()),
    contentSanitizerProvider.overrideWith((ref) {
      final sanitizer = ContentSanitizerImpl(
        sourceRepository: ref.watch(sourceRepositoryProvider),
      );
      ref.onDispose(sanitizer.dispose);
      return sanitizer;
    }),
    txtBookImporterProvider.overrideWith((ref) {
      if (ownsTxtProvider) {
        ref.onDispose(() {
          unawaited(txtProvider.dispose());
        });
      }
      return txtProvider.importTxtFile;
    }),
    localTxtChapterReaderProvider.overrideWith((ref) {
      if (ownsTxtProvider) {
        ref.onDispose(() {
          unawaited(txtProvider.dispose());
        });
      }
      return (Book book, ChapterMeta chapter) async {
        final path = book.localFilePath;
        if (path == null || path.trim().isEmpty) {
          throw FileAccessFailure(
            message: '本地书籍《${book.title}》缺少本地文件路径',
            filePath: path,
          );
        }
        final rawEncoding = book.fileEncoding;
        final encoding = (rawEncoding != null && rawEncoding.trim().isNotEmpty)
            ? rawEncoding
            : 'utf-8';
        return txtProvider.readChapterText(
          filePath: path,
          encoding: encoding,
          chapter: chapter,
        );
      };
    }),
    epubBookImporterProvider.overrideWith((ref) {
      if (ownsEpubProvider) {
        ref.onDispose(() {
          unawaited(epubProvider.dispose());
          if (ownedEpubWorker != null) {
            unawaited(ownedEpubWorker.dispose());
          }
        });
      }
      return (String filePath) async {
        final imported = await epubProvider.importEpubFile(
          filePath,
          coverSaveDir: pathResolver.coversDir.path,
        );
        return (book: imported.book, chapters: imported.chapters);
      };
    }),
    localEpubChapterReaderProvider.overrideWith((ref) {
      if (ownsEpubProvider) {
        ref.onDispose(() {
          unawaited(epubProvider.dispose());
          if (ownedEpubWorker != null) {
            unawaited(ownedEpubWorker.dispose());
          }
        });
      }
      return (
        Book book,
        ChapterMeta chapter, {
        List<ChapterMeta>? chapters,
      }) async {
        final path = book.localFilePath;
        if (path == null || path.trim().isEmpty) {
          throw FileAccessFailure(
            message: '本地书籍《${book.title}》缺少本地文件路径',
            filePath: path,
          );
        }
        return epubProvider.readChapterText(
          filePath: path,
          chapter: chapter,
          chapters: chapters,
        );
      };
    }),
    localEpubImageReaderProvider.overrideWith((ref) {
      if (ownsEpubProvider) {
        ref.onDispose(() {
          unawaited(epubProvider.dispose());
          if (ownedEpubWorker != null) {
            unawaited(ownedEpubWorker.dispose());
          }
        });
      }
      return (Book book, String archivePath) async {
        final path = book.localFilePath;
        if (path == null || path.trim().isEmpty) {
          return null;
        }
        return epubProvider.readImageBytes(
          filePath: path,
          archivePath: archivePath,
        );
      };
    }),
    inBookSearchServiceProvider.overrideWith((ref) {
      if (ownsEpubProvider) {
        ref.onDispose(() {
          unawaited(epubProvider.dispose());
          if (ownedEpubWorker != null) {
            unawaited(ownedEpubWorker.dispose());
          }
        });
      }
      return InBookSearchService(
        cacheGateway: ref.watch(chapterCacheGatewayProvider),
        localTxtChapterReader: ref.watch(localTxtChapterReaderProvider),
        localEpubChapterReader: (book, chapter, {chapters}) async {
          final path = book.localFilePath;
          if (path == null || path.trim().isEmpty) {
            throw FileAccessFailure(
              message: '本地书籍《${book.title}》缺少本地文件路径',
              filePath: path,
            );
          }
          return epubProvider.readChapterText(
            filePath: path,
            chapter: chapter,
            chapters: chapters,
            extractImages: false,
          );
        },
        epubWorker: epubProvider.worker,
        contentSanitizer: ref.watch(contentSanitizerProvider),
      );
    }),
    fontLoaderGatewayProvider.overrideWithValue(fontGateway),
    bookProviderFactoryProvider.overrideWith((ref) {
      // Only build (and own) an HTTP client when the factory actually needs
      // one, so no spare client is created and left unclosed.
      final BookProviderFactory factory;
      if (bookProviderFactory != null) {
        factory = bookProviderFactory;
      } else {
        final client =
            sourceHttpClient ?? SourceHttpClient(blockPrivateHosts: true);
        if (sourceHttpClient == null) {
          ref.onDispose(client.close);
        }
        factory = BookProviderFactory(httpClient: client);
      }
      return _BookProviderFactoryGatewayAdapter(factory);
    }),
    sourceImportExportGatewayProvider.overrideWithValue(
      _SourceImportExportGatewayAdapter(importExportService),
    ),
    chapterCacheGatewayProvider.overrideWithValue(
      _ChapterCacheGatewayAdapter(cacheStore, pathResolver),
    ),
    bookFileStorageGatewayProvider.overrideWithValue(
      _BookFileStorageGatewayAdapter(pathResolver),
    ),
    backupRepositoryProvider.overrideWithValue(backupRepo),
    cacheManagementGatewayProvider.overrideWithValue(
      DirectoryCacheManagementGateway(
        chaptersCacheDir: pathResolver.chaptersCacheDir,
        tmpCacheDir: pathResolver.tmpCacheDir,
        onChapterCacheCleared: () async {
          await database
              .update(database.chapters)
              .write(
                const ChaptersCompanion(
                  isCached: Value(false),
                  cacheKey: Value(null),
                ),
              );
        },
      ),
    ),
    backupExportPathResolverProvider.overrideWithValue(
      (ts) async => p.join(
        pathResolver.dataRootDir.path,
        'exports',
        formatBackupArchiveFileName(ts),
      ),
    ),
    updatesCacheDirProvider.overrideWithValue(
      () async => pathResolver.updatesCacheDir,
    ),
    appUpdatePlatformBridgeProvider.overrideWithValue(
      appUpdateBridge ?? MethodChannelAppUpdateBridge(),
    ),
    windowsUpdateInstallerProvider.overrideWithValue(
      windowsUpdateInstaller ?? const WindowsUpdateInstaller(),
    ),
    if (appUpdateRepository != null)
      appUpdateRepositoryProvider.overrideWithValue(appUpdateRepository),
    if (onBeforeAppExit != null)
      appBeforeExitCallbackProvider.overrideWithValue(onBeforeAppExit),
    if (platformBridge != null)
      platformBridgeProvider.overrideWithValue(platformBridge),
    if (ttsEngine != null) ttsEngineProvider.overrideWithValue(ttsEngine),
  ];
}
