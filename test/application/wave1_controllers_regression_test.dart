import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/m2_providers.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/search/change_source_controller.dart';
import 'package:pureread/application/search/search_controller.dart';
import 'package:pureread/application/source_lab/source_health_checker.dart';
import 'package:pureread/application/source_lab/sources_controller.dart';
import 'package:pureread/application/update/update.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';

class _MemBookRepo implements BookRepository {
  @override
  Stream<List<Book>> watchBooks({String? groupId}) =>
      Stream<List<Book>>.value(const <Book>[]);

  @override
  Future<List<Book>> listBooks({String? groupId}) async => const <Book>[];

  @override
  Future<Book?> getBookById(String bookId) async => null;

  @override
  Future<Book?> findBySourceAndUrl(
    String sourceId,
    String originBookUrl,
  ) async => null;

  @override
  Future<void> saveBook(Book book) async {}

  @override
  Future<void> deleteBook(String bookId) async {}

  @override
  Future<List<BookGroup>> listGroups() async => const <BookGroup>[];

  @override
  Future<void> saveGroup(BookGroup group) async {}

  @override
  Future<void> deleteGroup(String groupId) async {}

  @override
  Future<List<ChapterMeta>> listChapters(String bookId) async =>
      const <ChapterMeta>[];

  @override
  Future<ChapterMeta?> getChapter(String bookId, int chapterIndex) async =>
      null;

  @override
  Future<void> replaceChapters(String bookId, List<ChapterMeta> list) async {}

  @override
  Future<void> markChapterCached(
    String bookId,
    int chapterIndex,
    String cacheKey, {
    int? wordCount,
  }) async {}

  @override
  Future<ReadingProgress?> getProgress(String bookId) async => null;

  @override
  Future<void> saveProgress(ReadingProgress progress) async {}

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      const <Bookmark>[];

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {}

  @override
  Future<void> deleteBookmark(String bookmarkId) async {}
}

class _MemSourceRepo implements SourceRepository {
  final Map<String, BookSource> sources = <String, BookSource>{};
  int saveSourcesCalls = 0;
  bool failFirstSaveSources = false;

  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(sources.values.toList(growable: false));

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async {
    if (!enabledOnly) return sources.values.toList(growable: false);
    return sources.values.where((s) => s.enabled).toList(growable: false);
  }

  @override
  Future<BookSource?> getSourceById(String sourceId) async => sources[sourceId];

  @override
  Future<void> saveSource(BookSource source) async {
    sources[source.id] = source;
  }

  @override
  Future<void> saveSources(List<BookSource> list) async {
    saveSourcesCalls++;
    if (failFirstSaveSources && saveSourcesCalls == 1) {
      throw const DatabaseFailure(message: 'transient saveSources failure');
    }
    for (final s in list) {
      sources[s.id] = s;
    }
  }

  @override
  Future<void> deleteSource(String sourceId) async {
    sources.remove(sourceId);
  }

  @override
  Future<List<ReplaceRule>> listReplaceRules({
    bool enabledOnly = false,
    String? sourceId,
    String? bookId,
  }) async => const <ReplaceRule>[];

  @override
  Future<void> saveReplaceRule(ReplaceRule rule) async {}

  @override
  Future<void> deleteReplaceRule(String ruleId) async {}
}

class _FailingSettingsThemeRepo implements ThemeRepository {
  final Map<String, AppSetting> settings = <String, AppSetting>{};
  bool throwOnSaveSetting = false;

  @override
  Future<AppSetting?> getSetting(String key) async => settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async {
    if (throwOnSaveSetting) {
      throw const DatabaseFailure(message: 'disk full');
    }
    settings[setting.key] = setting;
  }

  @override
  Future<void> deleteTheme(String themeId) async {}

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => null;

  @override
  Future<List<ReaderTheme>> listThemes() async => buildDefaultReaderThemes();

  @override
  Future<void> saveTheme(ReaderTheme theme) async {}

  @override
  Stream<List<ReaderTheme>> watchThemes() =>
      Stream<List<ReaderTheme>>.value(buildDefaultReaderThemes());
}

class _StubBookProvider implements BookProvider {
  _StubBookProvider({
    required this.providerId,
    this.onSearch,
    this.onDetail,
    this.onToc,
  });

  @override
  final String providerId;
  final Future<List<BookSearchItem>> Function(
    String keyword,
    CancellationToken? cancelToken,
  )?
  onSearch;
  final Future<BookDetail> Function(String bookUrl)? onDetail;
  final Future<List<ChapterMeta>> Function(String tocUrl)? onToc;

  @override
  ProviderType get type => ProviderType.legado;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
    isLocal: false,
    supportsSearch: true,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
  );

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final items = onSearch == null
        ? const <BookSearchItem>[]
        : await onSearch!(keyword, cancelToken);
    return (
      items: items,
      trace: const SourceDebugTrace(step: 'search', elapsedMs: 1),
    );
  }

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final detail = onDetail == null
        ? BookDetail(
            sourceId: providerId,
            providerType: ProviderType.legado,
            bookUrl: bookUrl,
            tocUrl: bookUrl,
            title: 'Detail',
          )
        : await onDetail!(bookUrl);
    return (
      detail: detail,
      trace: const SourceDebugTrace(step: 'detail', elapsedMs: 1),
    );
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final chapters = onToc == null
        ? const <ChapterMeta>[]
        : await onToc!(tocUrl);
    return (
      chapters: chapters,
      trace: const SourceDebugTrace(step: 'toc', elapsedMs: 1),
    );
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) => throw UnimplementedError();
}

class _MapFactoryGateway implements BookProviderFactoryGateway {
  _MapFactoryGateway(this._providers);

  final Map<String, BookProvider> _providers;

  @override
  BookProvider createProvider(BookSource source) => _providers[source.id]!;
}

class _AsyncGatedUpdateRepo implements AppUpdateRepository {
  int fetchCalls = 0;
  int downloadCalls = 0;
  Completer<AppUpdateRelease>? fetchGate;
  Completer<({String filePath, String verifiedSha256, String sourceLabel})>?
  downloadGate;
  AppUpdateRelease? releaseToReturn;

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) async {
    fetchCalls++;
    if (fetchGate != null) {
      return fetchGate!.future;
    }
    return releaseToReturn!;
  }

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) async => const <String, String>{};

  @override
  Future<({String filePath, String verifiedSha256, String sourceLabel})>
  downloadAndVerifyAsset({
    required AppUpdateAsset asset,
    required String targetFilePath,
    required String expectedSha256,
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    void Function(AppUpdateDownloadProgress progress)? onProgress,
    CancellationToken? cancelToken,
  }) async {
    downloadCalls++;
    if (downloadGate != null) {
      return downloadGate!.future;
    }
    return (
      filePath: targetFilePath,
      verifiedSha256: expectedSha256.toLowerCase(),
      sourceLabel: 'Mirror',
    );
  }
}

class _StubUpdateBridge implements AppUpdatePlatformBridge {
  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async => AppRuntimeInfo(
    version: AppVersion.parse('0.6.0'),
    rawVersion: '0.6.0',
    platform: AppTargetPlatform.windows,
    supportedAbis: const <String>['x64'],
  );

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async =>
      const AppUpdateInstallResult(
        outcome: AppUpdateInstallOutcome.unsupported,
      );

  @override
  Future<AppUpdateInstallResult> launchWindowsUpdater({
    required String scriptPath,
    required String configPath,
    bool elevate = false,
  }) async =>
      const AppUpdateInstallResult(outcome: AppUpdateInstallOutcome.launched);

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<bool> openUnknownSourcesSettings() async => true;

  @override
  Future<void> requestAppExit() async {}

  @override
  Future<bool> revealFileInExplorer(String filePath) async => true;
}

class _ControllableHealthChecker extends SourceHealthChecker {
  _ControllableHealthChecker({
    required super.providerFactory,
    required super.sourceRepository,
  });

  final List<Completer<SourceHealthCheckSummary>> pendingRuns =
      <Completer<SourceHealthCheckSummary>>[];
  final List<void Function(SourceHealthCheckProgress)?> progressCallbacks =
      <void Function(SourceHealthCheckProgress)?>[];

  @override
  Future<SourceHealthCheckSummary> checkSources(
    List<BookSource> sources, {
    CancellationToken? cancelToken,
    void Function(SourceHealthCheckProgress progress)? onProgress,
  }) {
    final completer = Completer<SourceHealthCheckSummary>();
    pendingRuns.add(completer);
    progressCallbacks.add(onProgress);
    return completer.future;
  }
}

BookSource _makeSource(String id, {int weight = 0}) {
  final now = DateTime.utc(2026, 12, 1);
  return BookSource(
    id: id,
    name: 'Source_$id',
    engineType: SourceEngineType.legado,
    baseUrl: 'https://$id.example.com',
    rawDefinition: '{}',
    weight: weight,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  final now = DateTime.utc(2026, 12, 1);

  group('ChangeSourceController selectCandidate race', () {
    test('re-locates candidate by identity when concurrent search re-sorts candidates during await', () async {
      final bookRepo = _MemBookRepo();
      final sourceRepo = _MemSourceRepo()
        ..sources['low'] = _makeSource('low', weight: 1)
        ..sources['high'] = _makeSource('high', weight: 100);

      final highSearchGate = Completer<List<BookSearchItem>>();
      final lowDetailGate = Completer<BookDetail>();
      final lowTocGate = Completer<List<ChapterMeta>>();

      final providers = <String, BookProvider>{
        'low': _StubBookProvider(
          providerId: 'low',
          onSearch: (_, _) async => const <BookSearchItem>[
            BookSearchItem(
              sourceId: 'low',
              providerType: ProviderType.legado,
              bookUrl: 'https://low.example.com/book/1',
              title: '凡人修仙传',
              author: '忘语',
            ),
          ],
          onDetail: (_) => lowDetailGate.future,
          onToc: (_) => lowTocGate.future,
        ),
        'high': _StubBookProvider(
          providerId: 'high',
          onSearch: (_, _) => highSearchGate.future,
        ),
      };

      final container = ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(bookRepo),
          sourceRepositoryProvider.overrideWithValue(sourceRepo),
          bookProviderFactoryProvider.overrideWithValue(
            _MapFactoryGateway(providers),
          ),
          searchConcurrencyLimitProvider.overrideWithValue(2),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(changeSourceControllerProvider, (_, _) {});
      addTearDown(sub.close);

      final book = Book(
        id: 'book-1',
        sourceId: 'origin',
        providerType: ProviderType.legado,
        originBookUrl: 'https://origin.example.com/1',
        title: '凡人修仙传',
        author: '忘语',
        createdAt: now,
        updatedAt: now,
      );

      final ctrl = container.read(changeSourceControllerProvider.notifier);
      final searchFuture = ctrl.loadCandidates(
        book: book,
        currentChapterIndex: 0,
        currentChapterTitle: '第一章 山边小村',
      );

      // Wait until 'low' has finished search and sits at index 0.
      for (var i = 0; i < 20; i++) {
        if (container.read(changeSourceControllerProvider).candidates.length ==
            1) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        container
            .read(changeSourceControllerProvider)
            .candidates
            .single
            .source
            .id,
        'low',
      );

      // Select 'low' at index 0 while 'high' search is still in-flight.
      final selectFuture = ctrl.selectCandidate(0);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Now 'high' finishes with higher weight, moving 'low' from index 0 -> 1.
      highSearchGate.complete(const <BookSearchItem>[
        BookSearchItem(
          sourceId: 'high',
          providerType: ProviderType.legado,
          bookUrl: 'https://high.example.com/book/1',
          title: '凡人修仙传',
          author: '忘语',
        ),
      ]);
      await searchFuture;

      var state = container.read(changeSourceControllerProvider);
      expect(state.candidates.map((c) => c.source.id).toList(), <String>[
        'high',
        'low',
      ]);
      expect(state.selectedCandidateIndex, 1);
      expect(state.selectedCandidate?.source.id, 'low');

      // Unblock detail & TOC for 'low'; it must update index 1, never index 0.
      lowDetailGate.complete(
        const BookDetail(
          sourceId: 'low',
          providerType: ProviderType.legado,
          bookUrl: 'https://low.example.com/book/1',
          tocUrl: 'https://low.example.com/book/1/toc',
          title: '凡人修仙传',
          author: '忘语',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      lowTocGate.complete(<ChapterMeta>[
        ChapterMeta(
          bookId: '',
          chapterIndex: 0,
          title: '第一章 山边小村',
          url: 'https://low.example.com/c0',
          updatedAt: now,
        ),
        ChapterMeta(
          bookId: '',
          chapterIndex: 1,
          title: '第二章 青牛镇',
          url: 'https://low.example.com/c1',
          updatedAt: now,
        ),
      ]);
      await selectFuture;

      state = container.read(changeSourceControllerProvider);
      expect(state.selectedCandidateIndex, 1);
      expect(state.candidates[0].source.id, 'high');
      expect(state.candidates[0].chapters, isNull);
      expect(state.candidates[0].detail, isNull);
      expect(state.candidates[1].source.id, 'low');
      expect(state.candidates[1].isLoadingToc, isFalse);
      expect(state.candidates[1].chapters, hasLength(2));
      expect(state.selectedTargetChapterIndex, 0);
    });

    test('discards stale selectCandidate result gracefully when search restarts with empty results', () async {
      final bookRepo = _MemBookRepo();
      final sourceRepo = _MemSourceRepo()
        ..sources['s1'] = _makeSource('s1', weight: 10);

      final tocGate = Completer<List<ChapterMeta>>();
      var returnItems = true;
      final providers = <String, BookProvider>{
        's1': _StubBookProvider(
          providerId: 's1',
          onSearch: (_, _) async => returnItems
              ? const <BookSearchItem>[
                  BookSearchItem(
                    sourceId: 's1',
                    providerType: ProviderType.legado,
                    bookUrl: 'https://s1.example.com/1',
                    title: '凡人修仙传',
                    author: '忘语',
                  ),
                ]
              : const <BookSearchItem>[],
          onToc: (_) => tocGate.future,
        ),
      };

      final container = ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(bookRepo),
          sourceRepositoryProvider.overrideWithValue(sourceRepo),
          bookProviderFactoryProvider.overrideWithValue(
            _MapFactoryGateway(providers),
          ),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(changeSourceControllerProvider, (_, _) {});
      addTearDown(sub.close);

      final book = Book(
        id: 'book-2',
        sourceId: 'origin',
        providerType: ProviderType.legado,
        originBookUrl: 'https://origin.example.com/2',
        title: '凡人修仙传',
        author: '忘语',
        createdAt: now,
        updatedAt: now,
      );

      final ctrl = container.read(changeSourceControllerProvider.notifier);
      await ctrl.loadCandidates(
        book: book,
        currentChapterIndex: 0,
        currentChapterTitle: '第一章',
      );

      final pendingSelect = ctrl.selectCandidate(0);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Restart search with empty results; candidate disappears and token cancels.
      returnItems = false;
      await ctrl.loadCandidates(
        book: book,
        currentChapterIndex: 0,
        currentChapterTitle: '第一章',
      );
      tocGate.complete(<ChapterMeta>[
        ChapterMeta(
          bookId: '',
          chapterIndex: 0,
          title: '第一章',
          url: 'u0',
          updatedAt: now,
        ),
      ]);
      await pendingSelect;

      final state = container.read(changeSourceControllerProvider);
      expect(state.candidates, isEmpty);
      expect(state.selectedCandidateIndex, isNull);
    });
  });

  group('AppUpdateController concurrency & persistence resilience', () {
    test('guards overlapping checkForUpdates (including silent) and downloadUpdate calls', () async {
      final tempDir = await Directory.systemTemp.createTemp('pureread_upd_g_');
      addTearDown(() => tempDir.delete(recursive: true));

      final sha = JsCryptoHelpers.digestHex(<int>[1, 2, 3], 'SHA-256');
      final release = AppUpdateRelease(
        tagName: 'v0.7.0',
        version: AppVersion.parse('0.7.0'),
        name: 'PureRead v0.7.0',
        body: 'notes',
        htmlUrl: 'https://gitee.com/rui141/PureRead/releases/tag/v0.7.0',
        assets: <AppUpdateAsset>[
          AppUpdateAsset(
            name: 'pureread-windows-x64.zip',
            downloadUrl: 'https://example.com/pureread-windows-x64.zip',
            sizeBytes: 3,
            sha256: sha,
          ),
        ],
      );

      final fetchGate = Completer<AppUpdateRelease>();
      final downloadGate =
          Completer<
            ({String filePath, String verifiedSha256, String sourceLabel})
          >();
      final repo = _AsyncGatedUpdateRepo()
        ..fetchGate = fetchGate
        ..downloadGate = downloadGate
        ..releaseToReturn = release;
      final themeRepo = _FailingSettingsThemeRepo();

      final container = ProviderContainer(
        overrides: [
          appUpdateRepositoryProvider.overrideWithValue(repo),
          appUpdatePlatformBridgeProvider.overrideWithValue(
            _StubUpdateBridge(),
          ),
          themeRepositoryProvider.overrideWithValue(themeRepo),
          updatesCacheDirProvider.overrideWithValue(() async => tempDir),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(appUpdateControllerProvider.notifier);
      await ctrl.ensureInitialized();

      // Launch two concurrent silent checks + one non-silent check.
      final check1 = ctrl.checkForUpdates(silent: true);
      final check2 = ctrl.checkForUpdates(silent: true);
      final check3 = ctrl.checkForUpdates(silent: false);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(repo.fetchCalls, 1);
      expect(await check2, isNull);
      expect(await check3, isNull);

      fetchGate.complete(release);
      final res1 = await check1;
      expect(res1?.hasUpdate, isTrue);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.available,
      );

      // Launch concurrent downloadUpdate calls and a silent check while downloading.
      final dl1 = ctrl.downloadUpdate();
      final dl2 = ctrl.downloadUpdate();
      final duringDlCheck = ctrl.checkForUpdates(silent: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(repo.downloadCalls, 1);
      expect(repo.fetchCalls, 1);
      expect(await dl2, isFalse);
      expect(await duringDlCheck, isNull);

      downloadGate.complete((
        filePath: '${tempDir.path}/v0.7.0_pureread-windows-x64.zip',
        verifiedSha256: sha,
        sourceLabel: 'Mirror',
      ));
      expect(await dl1, isTrue);
      expect(
        container.read(appUpdateControllerProvider).phase,
        AppUpdatePhase.readyToInstall,
      );
    });

    test(
      'catches and logs saveSetting failures without unhandled exceptions',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'pureread_upd_s_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final repo = _AsyncGatedUpdateRepo()
          ..releaseToReturn = AppUpdateRelease(
            tagName: 'v0.8.0',
            version: AppVersion.parse('0.8.0'),
            name: 'PureRead v0.8.0',
            body: '',
            htmlUrl: 'https://example.com/v0.8.0',
            assets: const <AppUpdateAsset>[],
          );
        final themeRepo = _FailingSettingsThemeRepo()
          ..throwOnSaveSetting = true;

        final container = ProviderContainer(
          overrides: [
            appUpdateRepositoryProvider.overrideWithValue(repo),
            appUpdatePlatformBridgeProvider.overrideWithValue(
              _StubUpdateBridge(),
            ),
            themeRepositoryProvider.overrideWithValue(themeRepo),
            updatesCacheDirProvider.overrideWithValue(() async => tempDir),
          ],
        );
        addTearDown(container.dispose);

        final ctrl = container.read(appUpdateControllerProvider.notifier);
        await ctrl.ensureInitialized();

        await ctrl.setAutoCheckOnLaunch(true);
        expect(
          container.read(appUpdateControllerProvider).autoCheckOnLaunch,
          isTrue,
        );

        await ctrl.setMirrorMode(UpdateMirrorMode.custom);
        expect(
          container.read(appUpdateControllerProvider).mirrorSettings.mode,
          UpdateMirrorMode.custom,
        );

        final err = await ctrl.saveCustomMirrorUrl(
          'https://mirror.example.com/',
        );
        expect(err, isNull);
        expect(
          container
              .read(appUpdateControllerProvider)
              .mirrorSettings
              .customMirrorUrl,
          'https://mirror.example.com/',
        );

        final clearErr = await ctrl.saveCustomMirrorUrl('');
        expect(clearErr, isNull);
        expect(
          container
              .read(appUpdateControllerProvider)
              .mirrorSettings
              .customMirrorUrl,
          isEmpty,
        );

        await ctrl.checkForUpdates();
        await ctrl.skipCurrentRelease();
        final state = container.read(appUpdateControllerProvider);
        expect(state.skippedTag, 'v0.8.0');
        expect(state.hasUnhandledPrompt, isFalse);
      },
    );
  });

  group('SourceHealthChecker & SourcesController resilience', () {
    test(
      'SourceHealthChecker persistChain recovers after a failed batch write',
      () async {
        final repo = _MemSourceRepo()..failFirstSaveSources = true;
        final sources = List<BookSource>.generate(4, (i) => _makeSource('s$i'));

        final checker = SourceHealthChecker(
          providerFactory: _MapFactoryGateway(<String, BookProvider>{
            for (final s in sources)
              s.id: _StubBookProvider(
                providerId: s.id,
                onSearch: (kw, _) async => <BookSearchItem>[
                  BookSearchItem(
                    sourceId: s.id,
                    providerType: ProviderType.legado,
                    bookUrl: 'https://${s.id}.example.com/1',
                    title: kw,
                  ),
                ],
              ),
          }),
          sourceRepository: repo,
          concurrency: 1,
          persistBatchSize: 2,
        );

        final events = <SourceHealthCheckProgress>[];
        final summary = await checker.checkSources(
          sources,
          onProgress: events.add,
        );

        expect(summary.checkedCount, 4);
        expect(summary.okCount, 4);
        expect(repo.saveSourcesCalls, 2);
        // First batch failed, second batch still persisted cleanly.
        expect(repo.sources['s2']?.lastCheckStatus, SourceCheckStatus.ok);
        expect(repo.sources['s3']?.lastCheckStatus, SourceCheckStatus.ok);
        expect(events.last.isCompleted, isTrue);
      },
    );

    test('SourcesController.cancelBatchHealthCheck bumps epoch and discards late callbacks', () async {
      final repo = _MemSourceRepo();
      await repo.saveSources(<BookSource>[
        _makeSource('s0'),
        _makeSource('s1'),
        _makeSource('s2'),
      ]);

      final fakeChecker = _ControllableHealthChecker(
        providerFactory: _MapFactoryGateway(const <String, BookProvider>{}),
        sourceRepository: repo,
      );

      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(repo),
          sourceHealthCheckerProvider.overrideWithValue(fakeChecker),
        ],
      );
      addTearDown(container.dispose);

      final ctrl = container.read(sourcesControllerProvider.notifier);
      await ctrl.refresh();

      final firstRun = ctrl.startBatchHealthCheck();
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(sourcesControllerProvider).isCheckingHealth,
        isTrue,
      );
      expect(fakeChecker.pendingRuns, hasLength(1));

      ctrl.cancelBatchHealthCheck();
      var state = container.read(sourcesControllerProvider);
      expect(state.isCheckingHealth, isFalse);
      expect(state.statusMessage, contains('已停止测活'));

      // Late progress and completion from the cancelled run must be ignored.
      fakeChecker.progressCallbacks[0]?.call(
        const SourceHealthCheckProgress(
          totalCount: 3,
          checkedCount: 3,
          okCount: 3,
          failedCount: 0,
          timeoutCount: 0,
          unsupportedCount: 0,
          isCompleted: true,
        ),
      );
      fakeChecker.pendingRuns[0].complete(
        const SourceHealthCheckSummary(
          totalCount: 3,
          checkedCount: 3,
          okCount: 3,
          failedCount: 0,
          timeoutCount: 0,
          unsupportedCount: 0,
          isCancelled: false,
          results: <SourceHealthCheckItemResult>[],
          updatedSources: <BookSource>[],
        ),
      );
      await firstRun;

      state = container.read(sourcesControllerProvider);
      expect(state.isCheckingHealth, isFalse);
      expect(state.healthCheckedCount, 0);
      expect(state.healthOkCount, 0);
      expect(state.statusMessage, contains('已停止测活'));
    });
  });
}
