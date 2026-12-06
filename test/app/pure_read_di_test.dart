import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/app/providers.dart';
import 'package:pureread/application/backup/backup_providers.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/reader/in_book_search_service.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/source_engine/local_epub/local_epub.dart';
import 'package:pureread/engine/source_engine/local_txt/local_txt.dart';
import 'package:pureread/infrastructure/database/database.dart';
import 'package:pureread/infrastructure/network/source_http_client.dart';
import 'package:pureread/infrastructure/platform/method_channel_platform_bridge.dart';
import 'package:pureread/infrastructure/storage/storage.dart';
import 'package:pureread/infrastructure/tts/tts.dart';
import 'package:pureread/infrastructure/update/update.dart';

class _SpyDatabase extends AppDatabase {
  _SpyDatabase(this.log) : super(NativeDatabase.memory());

  final List<String> log;
  int closeCalls = 0;

  @override
  Future<void> close() async {
    closeCalls++;
    log.add('database');
    await super.close();
  }
}

class _SpyTxtWorker extends TxtIsolateWorker {
  _SpyTxtWorker(this.log);

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('txtWorker');
    await super.dispose();
  }
}

class _SpyTxtProvider extends LocalTxtProvider {
  _SpyTxtProvider(this.log, {required super.worker});

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('txtProvider');
    await super.dispose();
  }
}

class _SpyEpubWorker extends EpubIsolateWorker {
  _SpyEpubWorker(this.log);

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('epubWorker');
    await super.dispose();
  }
}

class _SpyEpubProvider extends LocalEpubProvider {
  _SpyEpubProvider(this.log, {required super.worker});

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('epubProvider');
    await super.dispose();
  }
}

class _SpySourceHttpClient extends SourceHttpClient {
  _SpySourceHttpClient(this.log);

  final List<String> log;
  int closeCalls = 0;

  @override
  void close() {
    closeCalls++;
    log.add('sourceHttpClient');
    super.close();
  }
}

class _SpyPlatformBridge extends MethodChannelPlatformBridge {
  _SpyPlatformBridge(this.log);

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('platformBridge');
    await super.dispose();
  }
}

class _SpyTtsEngine extends MethodChannelTtsEngine {
  _SpyTtsEngine(this.log);

  final List<String> log;
  int disposeCalls = 0;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    log.add('ttsEngine');
    await super.dispose();
  }
}

class _SpyUpdateClient extends MultiSourceUpdateClient {
  _SpyUpdateClient(this.log);

  final List<String> log;
  int closeCalls = 0;

  @override
  void close() {
    closeCalls++;
    log.add('appUpdateRepository');
    super.close();
  }
}

void main() {
  group('PureRead DI composition root', () {
    test(
      'PureReadRuntime.dispose releases all handles idempotently in reverse dependency order without interfering with external container',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pureread_di_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final resolver = AppPathResolver.fromRoots(
          dataRootDir: Directory(p.join(tempDir.path, 'data')),
          cacheRootDir: Directory(p.join(tempDir.path, 'cache')),
        );
        await resolver.ensureDirectoriesExist();

        final disposeLog = <String>[];
        final db = _SpyDatabase(disposeLog);
        final txtWorker = _SpyTxtWorker(disposeLog);
        final txtProvider = _SpyTxtProvider(disposeLog, worker: txtWorker);
        final epubWorker = _SpyEpubWorker(disposeLog);
        final epubProvider = _SpyEpubProvider(disposeLog, worker: epubWorker);
        final httpClient = _SpySourceHttpClient(disposeLog);
        final platformBridge = _SpyPlatformBridge(disposeLog);
        final ttsEngine = _SpyTtsEngine(disposeLog);
        final updateClient = _SpyUpdateClient(disposeLog);

        final runtime = PureReadRuntime(
          pathResolver: resolver,
          database: db,
          txtIsolateWorker: txtWorker,
          localTxtProvider: txtProvider,
          epubIsolateWorker: epubWorker,
          localEpubProvider: epubProvider,
          fontStorageService: FontStorageService(resolver),
          sourceHttpClient: httpClient,
          platformBridge: platformBridge,
          ttsEngine: ttsEngine,
          appUpdateRepository: updateClient,
          appUpdateBridge: MethodChannelAppUpdateBridge(),
        );

        final container = ProviderContainer(
          overrides: buildPureReadOverrides(
            database: runtime.database,
            pathResolver: runtime.pathResolver,
            localTxtProvider: runtime.localTxtProvider,
            localEpubProvider: runtime.localEpubProvider,
            fontStorageService: runtime.fontStorageService,
            platformBridge: runtime.platformBridge,
            ttsEngine: runtime.ttsEngine,
            sourceHttpClient: runtime.sourceHttpClient,
            chapterCacheStore: runtime.chapterCacheStore,
            bookProviderFactory: runtime.bookProviderFactory,
            sourceImportExportService: runtime.sourceImportExportService,
            backupRepository: runtime.backupRepository,
            appUpdateRepository: runtime.appUpdateRepository,
            appUpdateBridge: runtime.appUpdateBridge,
            onBeforeAppExit: runtime.dispose,
          ),
        );

        // Read every EPUB/TXT/platform/update port to ensure none of them
        // register duplicate disposal hooks on runtime-owned objects.
        container.read(txtBookImporterProvider);
        container.read(localTxtChapterReaderProvider);
        container.read(epubBookImporterProvider);
        container.read(localEpubChapterReaderProvider);
        container.read(localEpubImageReaderProvider);
        container.read(inBookSearchServiceProvider);
        container.read(bookProviderFactoryProvider);
        container.read(platformBridgeProvider);
        container.read(ttsEngineProvider);
        container.read(appUpdateRepositoryProvider);
        container.read(appBeforeExitCallbackProvider);

        container.dispose();
        expect(disposeLog, isEmpty);

        await Future.wait<void>(<Future<void>>[
          runtime.dispose(),
          runtime.dispose(),
        ]);

        expect(runtime.isDisposed, isTrue);
        expect(ttsEngine.disposeCalls, 1);
        expect(platformBridge.disposeCalls, 1);
        expect(updateClient.closeCalls, 1);
        expect(httpClient.closeCalls, 1);
        expect(txtProvider.disposeCalls, 1);
        expect(txtWorker.disposeCalls, 1);
        expect(epubProvider.disposeCalls, 1);
        expect(epubWorker.disposeCalls, 1);
        expect(db.closeCalls, 1);

        expect(
          disposeLog,
          equals(const <String>[
            'ttsEngine',
            'platformBridge',
            'appUpdateRepository',
            'sourceHttpClient',
            'txtProvider',
            'txtWorker',
            'epubProvider',
            'epubWorker',
            'database',
          ]),
        );
      },
    );

    test(
      'buildPureReadOverrides resets chapter cache flags via BookRepositoryExtension and cleanly disposes internally owned providers',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('pureread_di_int_');
        addTearDown(() {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        final resolver = AppPathResolver.fromRoots(
          dataRootDir: Directory(p.join(tempDir.path, 'data')),
          cacheRootDir: Directory(p.join(tempDir.path, 'cache')),
        );
        await resolver.ensureDirectoriesExist();

        final db = AppDatabase.inMemory();
        addTearDown(db.close);

        final container = ProviderContainer(
          overrides: buildPureReadOverrides(
            database: db,
            pathResolver: resolver,
          ),
        );

        final bookRepo = container.read(bookRepositoryProvider);
        final now = DateTime.utc(2026, 12, 6);
        await bookRepo.saveBook(
          Book(
            id: 'b_cache',
            providerType: ProviderType.legado,
            sourceId: 'src_1',
            originBookUrl: 'https://example.com/book',
            title: 'Test',
            createdAt: now,
            updatedAt: now,
          ),
        );
        await bookRepo.replaceChapters('b_cache', <ChapterMeta>[
          ChapterMeta(
            bookId: 'b_cache',
            chapterIndex: 0,
            title: 'Ch1',
            updatedAt: now,
          ),
        ]);
        await bookRepo.markChapterCached(
          'b_cache',
          0,
          'b_cache/0.txt',
          wordCount: 120,
        );

        var chapter = await bookRepo.getChapter('b_cache', 0);
        expect(chapter?.isCached, isTrue);

        await container.read(cacheManagementGatewayProvider).clearChapterCache();
        chapter = await bookRepo.getChapter('b_cache', 0);
        expect(chapter?.isCached, isFalse);
        expect(chapter?.cacheKey, isNull);

        // Read all internally-owned TXT/EPUB/search ports then dispose container.
        container.read(txtBookImporterProvider);
        container.read(localTxtChapterReaderProvider);
        container.read(epubBookImporterProvider);
        container.read(localEpubChapterReaderProvider);
        container.read(localEpubImageReaderProvider);
        container.read(inBookSearchServiceProvider);

        container.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      },
    );
  });
}
