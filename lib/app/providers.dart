import 'dart:async';
import 'dart:developer' as developer;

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
import '../infrastructure/js/qjs_sandbox_runtime.dart';
import '../infrastructure/network/source_http_client.dart';
import '../infrastructure/platform/method_channel_platform_bridge.dart';
import '../infrastructure/storage/chapter_cache_store.dart';
import '../infrastructure/storage/storage.dart';
import '../infrastructure/tts/tts.dart';
import '../infrastructure/update/update.dart';
import 'runtime_adapters.dart';

export '../application/core_providers.dart' show appTitleProvider;
export '../presentation/theme/layout_breakpoints.dart'
    show kDesktopLayoutBreakpoint;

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
          BookProviderFactory(
            httpClient: resolvedHttpClient,
            jsRuntimeFactory: createQjsSandboxRuntime,
          ),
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
  final bookProviderFactory = BookProviderFactory(
    httpClient: sourceHttpClient,
    jsRuntimeFactory: createQjsSandboxRuntime,
  );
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
  WindowsUpdateInstallerPort? windowsUpdateInstaller,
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
        contentSanitizer: ref.watch(contentSanitizerProvider),
      );
    }),
    fontLoaderGatewayProvider.overrideWithValue(fontStorage),
    bookProviderFactoryProvider.overrideWith((ref) {
      // Only build (and own) an HTTP client when the factory actually needs
      // one, so no spare client is created and left unclosed.
      if (bookProviderFactory != null) {
        return bookProviderFactory;
      }
      final client =
          sourceHttpClient ?? SourceHttpClient(blockPrivateHosts: true);
      if (sourceHttpClient == null) {
        ref.onDispose(client.close);
      }
      return BookProviderFactory(
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
    }),
    sourceImportExportGatewayProvider.overrideWithValue(
      SourceImportExportGatewayAdapter(importExportService),
    ),
    chapterCacheGatewayProvider.overrideWithValue(cacheStore),
    bookFileStorageGatewayProvider.overrideWithValue(
      AppBookFileStorageGateway(pathResolver),
    ),
    backupRepositoryProvider.overrideWithValue(backupRepo),
    cacheManagementGatewayProvider.overrideWithValue(
      DirectoryCacheManagementGateway(
        chaptersCacheDir: pathResolver.chaptersCacheDir,
        tmpCacheDir: pathResolver.tmpCacheDir,
        onChapterCacheCleared: () async {
          await DriftBookRepository(database).clearAllChapterCacheFlags();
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
    appUpdateRepositoryProvider.overrideWith((ref) {
      if (appUpdateRepository != null) return appUpdateRepository;
      final client = MultiSourceUpdateClient();
      ref.onDispose(client.close);
      return client;
    }),
    if (onBeforeAppExit != null)
      appBeforeExitCallbackProvider.overrideWithValue(onBeforeAppExit),
    platformBridgeProvider.overrideWith((ref) {
      if (platformBridge != null) return platformBridge;
      final bridge = MethodChannelPlatformBridge();
      ref.onDispose(() {
        unawaited(bridge.dispose());
      });
      return bridge;
    }),
    ttsEngineProvider.overrideWith((ref) {
      if (ttsEngine != null) return ttsEngine;
      final engine = MethodChannelTtsEngine();
      ref.onDispose(() {
        unawaited(engine.dispose());
      });
      return engine;
    }),
  ];
}
