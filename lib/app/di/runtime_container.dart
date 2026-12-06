import 'dart:async';
import 'dart:developer' as developer;

import '../../domain/domain.dart';
import '../../engine/source_engine/local_epub/local_epub.dart';
import '../../engine/source_engine/local_txt/local_txt.dart';
import '../../engine/source_engine/source_registry.dart';
import '../../infrastructure/database/database.dart';
import '../../infrastructure/database/drift_backup_repository.dart';
import '../../infrastructure/js/qjs_sandbox_runtime.dart';
import '../../infrastructure/network/source_http_client.dart';
import '../../infrastructure/platform/method_channel_platform_bridge.dart';
import '../../infrastructure/storage/chapter_cache_store.dart';
import '../../infrastructure/storage/storage.dart';
import '../../infrastructure/tts/tts.dart';
import '../../infrastructure/update/update.dart';

/// Single-owner runtime container holding and idempotently disposing all
/// long-lived PureRead services (database, storage resolver, isolate workers,
/// local TXT/EPUB providers, font storage, HTTP client, cache store, source
/// registry, backup repository, and optional platform/TTS/update handles).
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
    PlatformBridge? platformBridge,
    TtsEngine? ttsEngine,
    AppUpdateRepository? appUpdateRepository,
    AppUpdatePlatformBridge? appUpdateBridge,
    String appVersion = kFallbackAppVersion,
  }) {
    final resolvedHttpClient =
        sourceHttpClient ?? SourceHttpClient(blockPrivateHosts: true);
    final resolvedEpubProvider =
        localEpubProvider ??
        LocalEpubProvider(worker: epubIsolateWorker ?? EpubIsolateWorker());
    final resolvedEpubWorker = epubIsolateWorker ?? resolvedEpubProvider.worker;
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
      platformBridge: platformBridge,
      ttsEngine: ttsEngine,
      appUpdateRepository: appUpdateRepository,
      appUpdateBridge: appUpdateBridge,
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
    required this.platformBridge,
    required this.ttsEngine,
    required this.appUpdateRepository,
    required this.appUpdateBridge,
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
  final PlatformBridge? platformBridge;
  final TtsEngine? ttsEngine;
  final AppUpdateRepository? appUpdateRepository;
  final AppUpdatePlatformBridge? appUpdateBridge;

  Future<void>? _disposeFuture;

  /// Whether [dispose] has already been initiated.
  bool get isDisposed => _disposeFuture != null;

  /// Idempotently closes all owned handles in reverse dependency order.
  Future<void> dispose() {
    return _disposeFuture ??= _disposeHandles(
      database: database,
      sourceHttpClient: sourceHttpClient,
      localTxtProvider: localTxtProvider,
      txtIsolateWorker: txtIsolateWorker,
      localEpubProvider: localEpubProvider,
      epubIsolateWorker: epubIsolateWorker,
      platformBridge: platformBridge,
      ttsEngine: ttsEngine,
      appUpdateRepository: appUpdateRepository,
    );
  }
}

Future<void> _disposeHandles({
  required AppDatabase database,
  required SourceHttpClient sourceHttpClient,
  required LocalTxtProvider localTxtProvider,
  required TxtIsolateWorker txtIsolateWorker,
  required LocalEpubProvider localEpubProvider,
  required EpubIsolateWorker? epubIsolateWorker,
  PlatformBridge? platformBridge,
  TtsEngine? ttsEngine,
  AppUpdateRepository? appUpdateRepository,
}) async {
  // Dispose higher-level platform/update adapters and HTTP clients before
  // local isolate workers, and close SQLite last.
  await ttsEngine?.dispose();
  if (platformBridge is MethodChannelPlatformBridge) {
    await platformBridge.dispose();
  }
  if (appUpdateRepository is MultiSourceUpdateClient) {
    appUpdateRepository.close();
  }
  sourceHttpClient.close();
  await localTxtProvider.dispose();
  await txtIsolateWorker.dispose();
  await localEpubProvider.dispose();
  await epubIsolateWorker?.dispose();
  await database.close();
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
/// protection, and initializes production runtime services.
Future<PureReadRuntime> bootstrapPureReadRuntime({
  AppPathResolver? pathResolver,
  bool useBackgroundDatabaseIsolate = true,
  AppUpdatePlatformBridge? appUpdateBridge,
  PlatformBridge? platformBridge,
  TtsEngine? ttsEngine,
  AppUpdateRepository? appUpdateRepository,
}) async {
  final resolver = pathResolver ?? await AppPathResolver.resolve();
  final resolvedUpdateBridge =
      appUpdateBridge ?? MethodChannelAppUpdateBridge();
  final resolvedAppVersion = await resolveRuntimeAppVersion(
    resolvedUpdateBridge,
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
  final resolvedPlatformBridge =
      platformBridge ?? MethodChannelPlatformBridge();
  final resolvedTtsEngine = ttsEngine ?? MethodChannelTtsEngine();
  final resolvedUpdateRepo =
      appUpdateRepository ?? MultiSourceUpdateClient();

  try {
    // Trigger initial database opening, PRAGMA setup, and seed population
    // while mapping any SQLite startup failures into AppFailure.
    await DriftBookRepository(database).listGroups();
  } catch (error, stackTrace) {
    await _disposeHandles(
      database: database,
      sourceHttpClient: sourceHttpClient,
      localTxtProvider: txtProvider,
      txtIsolateWorker: txtWorker,
      localEpubProvider: epubProvider,
      epubIsolateWorker: epubWorker,
      platformBridge: platformBridge == null ? resolvedPlatformBridge : null,
      ttsEngine: ttsEngine == null ? resolvedTtsEngine : null,
      appUpdateRepository:
          appUpdateRepository == null ? resolvedUpdateRepo : null,
    );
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
    platformBridge: resolvedPlatformBridge,
    ttsEngine: resolvedTtsEngine,
    appUpdateRepository: resolvedUpdateRepo,
    appUpdateBridge: resolvedUpdateBridge,
  );
}
