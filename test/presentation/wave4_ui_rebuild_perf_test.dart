import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/application/backup/backup.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/explore/explore_controller.dart';
import 'package:pureread/application/m2_providers.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/search/search_controller.dart';
import 'package:pureread/application/search/search_state.dart';
import 'package:pureread/application/source_lab/sources_controller.dart';
import 'package:pureread/application/source_lab/sources_state.dart';
import 'package:pureread/application/update/update.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/presentation/bookshelf/bookshelf_page.dart';
import 'package:pureread/presentation/explore/explore_page.dart';
import 'package:pureread/presentation/search/online_book_detail_pane.dart';
import 'package:pureread/presentation/search/search_page.dart';
import 'package:pureread/presentation/settings/settings_page.dart';
import 'package:pureread/presentation/sources/sources_page.dart';

class _PerfBookRepo implements BookRepository {
  final List<Book> books;

  _PerfBookRepo([this.books = const <Book>[]]);

  @override
  Stream<List<Book>> watchBooks({String? groupId}) =>
      Stream<List<Book>>.value(books);

  @override
  Future<List<Book>> listBooks({String? groupId}) async => books;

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
  Future<void> replaceChapters(String bookId, List<ChapterMeta> chapters) async {}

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

class _CountingSourceRepo implements SourceRepository {
  final Map<String, BookSource> sources;
  int listSourcesCalls = 0;

  _CountingSourceRepo(List<BookSource> initial)
    : sources = <String, BookSource>{for (final s in initial) s.id: s};

  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(sources.values.toList(growable: false));

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async {
    listSourcesCalls++;
    final list = sources.values.toList(growable: false);
    if (!enabledOnly) return list;
    return list.where((s) => s.enabled).toList(growable: false);
  }

  @override
  Future<BookSource?> getSourceById(String sourceId) async => sources[sourceId];

  @override
  Future<void> saveSource(BookSource source) async {
    sources[source.id] = source;
  }

  @override
  Future<void> saveSources(List<BookSource> list) async {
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

class _PerfThemeRepo implements ThemeRepository {
  final Map<String, ReaderTheme> _themes = <String, ReaderTheme>{
    for (final t in buildDefaultReaderThemes()) t.id: t,
  };
  final Map<String, AppSetting> _settings = <String, AppSetting>{};

  @override
  Stream<List<ReaderTheme>> watchThemes() =>
      Stream<List<ReaderTheme>>.value(_themes.values.toList(growable: false));

  @override
  Future<List<ReaderTheme>> listThemes() async =>
      _themes.values.toList(growable: false);

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => _themes[themeId];

  @override
  Future<void> saveTheme(ReaderTheme theme) async => _themes[theme.id] = theme;

  @override
  Future<void> deleteTheme(String themeId) async => _themes.remove(themeId);

  @override
  Future<AppSetting?> getSetting(String key) async => _settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      _settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async =>
      _settings[setting.key] = setting;
}

class _PerfBackupRepo implements BackupRepository {
  @override
  Future<String> exportBackup(
    String targetArchivePath, {
    bool includeCustomFonts = true,
  }) async => targetArchivePath;

  @override
  Future<BackupManifest> inspectBackup(String archivePath) async => BackupManifest(
    formatVersion: 1,
    appVersion: '1.0.0+1',
    schemaVersion: 1,
    exportedAt: DateTime.utc(2026, 12, 5),
    recordCounts: const <String, int>{},
  );

  @override
  Future<List<String>> listDatabaseSnapshots() async => const <String>[];

  @override
  Future<void> restoreBackup(
    String archivePath, {
    BackupRestoreMode mode = BackupRestoreMode.merge,
  }) async {}
}

class _PerfCacheGateway implements CacheManagementGateway {
  @override
  Future<int> clearChapterCache() async => 0;

  @override
  Future<CacheStats> getCacheStats() async =>
      const CacheStats(chapterCacheBytes: 0, cachedFileCount: 0);
}

class _PerfFontGateway implements FontLoaderGateway {
  @override
  Future<void> ensureFontLoaded(
    String fontFamily,
    String? relativeFontPath,
  ) async {}

  @override
  Future<({String fontFamily, String relativeFontPath})> importAndRegisterFont(
    String sourcePath,
  ) async => (
    fontFamily: 'system',
    relativeFontPath: 'fonts/noop.ttf',
  );
}

class _PerfExploreProvider implements ExplorableBookProvider {
  _PerfExploreProvider(
    this.source, {
    this.detailCompleter,
    this.searchHandler,
  });

  final BookSource source;
  final Completer<BookDetail>? detailCompleter;
  final Future<({List<BookSearchItem> items, SourceDebugTrace trace})> Function(
    BookSource source,
    String keyword,
    CancellationToken? cancelToken,
  )?
  searchHandler;

  @override
  String get providerId => source.id;

  @override
  ProviderType get type => ProviderType.legado;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
    isLocal: false,
    supportsSearch: true,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
    supportsExplore: true,
  );

  @override
  Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  getExploreCategories({CancellationToken? cancelToken}) async {
    return (
      categories: const <ExploreCategory>[
        ExploreCategory(title: '热门榜', url: '/rank/hot/{{page}}'),
      ],
      trace: const SourceDebugTrace(step: 'explore_categories', elapsedMs: 2),
    );
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> explore(
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    return (
      items: <BookSearchItem>[
        BookSearchItem(
          sourceId: source.id,
          providerType: ProviderType.legado,
          bookUrl: 'https://${source.id}.example.com/book/1',
          title: '榜首之作',
          author: '青莲',
          latestChapterTitle: '第10章',
        ),
      ],
      trace: const SourceDebugTrace(step: 'explore', elapsedMs: 3),
    );
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    if (searchHandler != null) {
      return searchHandler!(source, keyword, cancelToken);
    }
    return (
      items: <BookSearchItem>[
        BookSearchItem(
          sourceId: source.id,
          providerType: ProviderType.legado,
          bookUrl: 'https://${source.id}.example.com/book/1',
          title: keyword,
          author: '忘语',
          latestChapterTitle: '第100章',
        ),
      ],
      trace: const SourceDebugTrace(step: 'search', elapsedMs: 2),
    );
  }

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    if (detailCompleter != null && !detailCompleter!.isCompleted) {
      final detail = await detailCompleter!.future;
      return (
        detail: detail,
        trace: const SourceDebugTrace(step: 'detail', elapsedMs: 4),
      );
    }
    return (
      detail: BookDetail(
        sourceId: source.id,
        providerType: ProviderType.legado,
        bookUrl: bookUrl,
        tocUrl: '$bookUrl/toc',
        title: '凡人修仙传',
        author: '忘语',
        intro: '详情',
      ),
      trace: const SourceDebugTrace(step: 'detail', elapsedMs: 4),
    );
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    return (
      chapters: <ChapterMeta>[
        ChapterMeta(
          bookId: '',
          chapterIndex: 0,
          title: '第一章',
          url: '$tocUrl/0',
          updatedAt: DateTime.utc(2026, 12, 5),
        ),
      ],
      trace: const SourceDebugTrace(step: 'toc', elapsedMs: 2),
    );
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    return (
      content: ChapterContent(
        chapterIndex: 0,
        title: chapter.title,
        rawText: '正文内容',
        fetchedAt: DateTime.utc(2026, 12, 5),
      ),
      trace: const SourceDebugTrace(step: 'content', elapsedMs: 2),
    );
  }
}

class _CountingProviderFactory implements BookProviderFactoryGateway {
  _CountingProviderFactory({
    this.detailCompleter,
    this.searchHandler,
  });

  final Completer<BookDetail>? detailCompleter;
  final Future<({List<BookSearchItem> items, SourceDebugTrace trace})> Function(
    BookSource source,
    String keyword,
    CancellationToken? cancelToken,
  )?
  searchHandler;
  final List<String> createdSourceIds = <String>[];

  @override
  BookProvider createProvider(BookSource source) {
    createdSourceIds.add(source.id);
    return _PerfExploreProvider(
      source,
      detailCompleter: detailCompleter,
      searchHandler: searchHandler,
    );
  }
}

class _TickingUpdateRepository implements AppUpdateRepository {
  _TickingUpdateRepository({
    required this.release,
    required this.bytes,
  });

  final AppUpdateRelease release;
  final List<int> bytes;
  final Completer<void> finishDownload = Completer<void>();
  void Function(AppUpdateDownloadProgress progress)? _onProgress;

  void emitProgress(int receivedBytes, int totalBytes) {
    _onProgress?.call(
      AppUpdateDownloadProgress(
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
        sourceLabel: 'Gitee 国内镜像',
        url: 'https://gitee.com/rui141/PureRead/releases/download/v0.7.0/app.zip',
      ),
    );
  }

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
    _onProgress = onProgress;
    await finishDownload.future;
    File(targetFilePath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes, flush: true);
    return (
      filePath: targetFilePath,
      verifiedSha256: expectedSha256.toLowerCase(),
      sourceLabel: 'Gitee 国内镜像',
    );
  }

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) async => release;

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) async => const <String, String>{};
}

class _PerfUpdateBridge implements AppUpdatePlatformBridge {
  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async => AppRuntimeInfo(
    version: AppVersion.parse('0.6.0+6'),
    rawVersion: '0.6.0+6',
    platform: AppTargetPlatform.windows,
    supportedAbis: const <String>['x64'],
  );

  @override
  Future<AppUpdateInstallResult> installAndroidApk(String apkPath) async =>
      const AppUpdateInstallResult(outcome: AppUpdateInstallOutcome.unsupported);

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

void main() {
  final now = DateTime.utc(2026, 12, 5, 10, 0);

  BookSource buildSource(
    String id, {
    String? name,
    int weight = 10,
    bool enabled = true,
    String groupName = '默认',
    SourceEngineType engineType = SourceEngineType.legado,
    SourceCheckStatus checkStatus = SourceCheckStatus.unknown,
    String rawDefinition = '{"bookSourceName":"Demo","searchUrl":"/s"}',
  }) {
    return BookSource(
      id: id,
      name: name ?? 'Source $id',
      baseUrl: 'https://$id.example.com',
      engineType: engineType,
      enabled: enabled,
      weight: weight,
      groupName: groupName,
      rawDefinition: rawDefinition,
      createdAt: now,
      updatedAt: now,
      lastCheckStatus: checkStatus,
    );
  }

  testWidgets(
    'OnlineBookCover configures DPR-bounded cacheWidth ResizeImage and gaplessPlayback',
    (tester) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(devicePixelRatio: 2.0),
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  OnlineBookCover(
                    title: '凡人修仙传',
                    coverUrl: 'https://example.com/small.jpg',
                    large: false,
                  ),
                  OnlineBookCover(
                    title: '雪中悍刀行',
                    coverUrl: 'https://example.com/large.jpg',
                    large: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));
      expect(images[0].gaplessPlayback, isTrue);
      expect(images[1].gaplessPlayback, isTrue);

      final smallResize = images[0].image as ResizeImage;
      final largeResize = images[1].image as ResizeImage;
      expect(smallResize.width, 104); // 52 * 2.0
      expect(largeResize.width, 144); // 72 * 2.0
    },
  );

  testWidgets(
    'BookshelfPage renders missing coverPath via errorBuilder without sync file check failures in grid and list modes',
    (tester) async {
      final missingCoverPath = p.join(
        Directory.systemTemp.path,
        'pureread_nonexistent_cover_12345.jpg',
      );
      final book = Book(
        id: 'b_missing_cover',
        providerType: ProviderType.localEpub,
        sourceId: 'local_epub',
        title: '缺失封面书籍',
        author: '作者甲',
        coverPath: missingCoverPath,
        createdAt: now,
        updatedAt: now,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bookRepositoryProvider.overrideWithValue(_PerfBookRepo(<Book>[book])),
            themeRepositoryProvider.overrideWithValue(_PerfThemeRepo()),
            platformBridgeProvider.overrideWithValue(_NoopPlatformBridge()),
          ],
          child: const MaterialApp(home: BookshelfPage()),
        ),
      );
      await tester.pump();
      // While the async file image is still decoding (frame == null), cover art
      // configures ResizeImage + gaplessPlayback without rendering duplicate text.
      expect(find.text('缺失封面书籍'), findsOneWidget);
      final gridImage = tester.widget<Image>(find.byType(Image).first);
      expect(gridImage.gaplessPlayback, isTrue);
      expect(gridImage.image, isA<ResizeImage>());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(find.byType(Image), findsNothing);
      expect(find.text('缺失封面书籍'), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('切换列表视图'));
      await tester.pump();
      expect(find.text('缺失封面书籍'), findsOneWidget);
      final listImage = tester.widget<Image>(find.byType(Image).first);
      expect(listImage.gaplessPlayback, isTrue);
      expect(listImage.image, isA<ResizeImage>());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(find.byType(Image), findsNothing);
      expect(find.text('缺失封面书籍'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'SearchController throttles rapid multi-source streaming emissions (~100ms) and flushes final results cleanly',
    () async {
      final sources = <BookSource>[
        for (var i = 0; i < 6; i++) buildSource('fast_$i', weight: 100 - i),
      ];
      final sourceRepo = _CountingSourceRepo(sources);
      final factory = _CountingProviderFactory(
        searchHandler: (source, keyword, _) async {
          final idx = int.parse(source.id.split('_').last);
          await Future<void>.delayed(Duration(milliseconds: 4 * idx));
          return (
            items: <BookSearchItem>[
              BookSearchItem(
                sourceId: source.id,
                providerType: ProviderType.legado,
                bookUrl: 'https://${source.id}.example.com/book/1',
                title: '凡人修仙传 $idx',
                author: '忘语',
              ),
            ],
            trace: const SourceDebugTrace(step: 'search', elapsedMs: 1),
          );
        },
      );

      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(sourceRepo),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(factory),
          searchConcurrencyLimitProvider.overrideWithValue(6),
        ],
      );
      addTearDown(container.dispose);

      final emissions = <SearchState>[];
      container.listen<SearchState>(
        searchControllerProvider,
        (_, next) => emissions.add(next),
      );

      await container.read(searchControllerProvider.notifier).search('凡人');

      final streamingResultStates = emissions
          .where((s) => s.isSearching && s.results.isNotEmpty)
          .length;
      // 6 sources finish within ~20ms; leading emit + 100ms throttle coalesces
      // intermediate updates instead of emitting 6 separate streaming rebuilds.
      expect(streamingResultStates, lessThanOrEqualTo(2));

      final finalState = container.read(searchControllerProvider);
      expect(finalState.isSearching, isFalse);
      expect(finalState.results, hasLength(6));
      expect(finalState.completedSources, 6);
    },
  );

  testWidgets(
    'SearchPage isolates list pane, ValueListenableBuilder clear icon, and OnlineBookDetailPane via .select()',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      final detailCompleter = Completer<BookDetail>();
      final sources = <BookSource>[buildSource('s1', name: '甲书源')];
      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(_CountingSourceRepo(sources)),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(
            _CountingProviderFactory(detailCompleter: detailCompleter),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SearchPage()),
        ),
      );
      await tester.pump();

      final detailPaneBeforeType = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );
      expect(find.byTooltip('清空输入'), findsNothing);

      await tester.enterText(find.byType(TextField), '凡人');
      await tester.pump();
      expect(find.byTooltip('清空输入'), findsOneWidget);
      final detailPaneAfterType = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );
      expect(identical(detailPaneAfterType, detailPaneBeforeType), isTrue);

      await tester.tap(find.text('搜索'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();

      expect(find.text('凡人'), findsAtLeastNWidgets(2));
      final listFieldBeforeSelect = tester.widget<TextField>(
        find.byType(TextField),
      );

      await tester.tap(find.byType(Card).first);
      await tester.pump();

      final listFieldAfterSelect = tester.widget<TextField>(
        find.byType(TextField),
      );
      expect(identical(listFieldAfterSelect, listFieldBeforeSelect), isTrue);

      final resultCardBeforeDetailLoad = tester.widget<Card>(
        find.byType(Card).first,
      );
      detailCompleter.complete(
        const BookDetail(
          sourceId: 's1',
          providerType: ProviderType.legado,
          bookUrl: 'https://s1.example.com/book/1',
          tocUrl: 'https://s1.example.com/book/1/toc',
          title: '凡人修仙传详情',
          author: '忘语',
          intro: '异步详情加载完成',
        ),
      );
      await tester.pump();
      await tester.pump();

      final resultCardAfterDetailLoad = tester.widget<Card>(
        find.byType(Card).first,
      );
      expect(
        identical(resultCardAfterDetailLoad, resultCardBeforeDetailLoad),
        isTrue,
      );
      expect(find.text('异步详情加载完成'), findsOneWidget);

      final detailPaneBeforeClearSearch = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );
      container.read(searchControllerProvider.notifier).clearResults();
      await tester.pump();

      final detailPaneAfterClearSearch = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );
      expect(
        identical(detailPaneAfterClearSearch, detailPaneBeforeClearSearch),
        isTrue,
      );
    },
  );

  test(
    'ExploreController probes lightweight metadata and skips QuickJS/provider creation for non-explorable and unselected sources',
    () async {
      final sources = <BookSource>[
        buildSource(
          'no_explore_json',
          weight: 50,
          rawDefinition: '{"bookSourceName":"NoExplore","searchUrl":"/s"}',
        ),
        buildSource(
          'disabled_explore_json',
          weight: 40,
          rawDefinition:
              '{"bookSourceName":"OffExplore","enabledExplore":false,"exploreUrl":"热榜::/hot"}',
        ),
        buildSource(
          'malformed_json',
          weight: 30,
          rawDefinition: '{not-valid-json',
        ),
        buildSource(
          'js_comment_only',
          weight: 25,
          engineType: SourceEngineType.jsPlugin,
          rawDefinition: '// function explore() { return []; }\nfunction search(k) { return []; }',
        ),
        buildSource(
          'js_no_explore',
          weight: 20,
          engineType: SourceEngineType.jsPlugin,
          rawDefinition: 'function search(k) { return []; }',
        ),
        buildSource(
          'explore_json',
          weight: 10,
          rawDefinition:
              '{"bookSourceName":"ValidExplore","enabledExplore":true,"exploreUrl":"热门榜::/rank/hot/{{page}}"}',
        ),
        buildSource(
          'explore_js',
          weight: 5,
          engineType: SourceEngineType.jsPlugin,
          rawDefinition:
              'async function exploreCategories() { return []; }\nasync function explore() { return []; }',
        ),
      ];

      final factory = _CountingProviderFactory();
      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(_CountingSourceRepo(sources)),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(factory),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(exploreControllerProvider.notifier)
          .loadExploreSources();

      final state = container.read(exploreControllerProvider);
      expect(
        state.exploreSources.map((s) => s.id).toList(),
        <String>['explore_json', 'explore_js'],
      );
      expect(state.selectedSourceId, 'explore_json');
      // Only the first selected source is instantiated to load its categories/items;
      // the 5 non-explorable sources and the unselected second explorable source
      // never incur QuickJS/provider instantiation!
      expect(
        factory.createdSourceIds.toSet(),
        <String>{'explore_json'},
      );
    },
  );

  testWidgets(
    'ExplorePage isolates source sidebar, detail pane, and filter ValueListenableBuilder via .select()',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      final detailCompleter = Completer<BookDetail>();
      final sources = <BookSource>[
        buildSource(
          'exp_1',
          name: '甲发现源',
          weight: 20,
          rawDefinition:
              '{"bookSourceName":"甲发现源","exploreUrl":"热门榜::/rank/hot/{{page}}"}',
        ),
        buildSource(
          'exp_2',
          name: '乙发现源',
          weight: 10,
          rawDefinition:
              '{"bookSourceName":"乙发现源","exploreUrl":"新书榜::/rank/new/{{page}}"}',
        ),
      ];
      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(_CountingSourceRepo(sources)),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(
            _CountingProviderFactory(detailCompleter: detailCompleter),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: ExplorePage()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();

      expect(find.text('榜首之作'), findsOneWidget);
      final filterFieldFinder = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == '筛选书源...',
      );
      final detailBeforeFilter = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );

      await tester.enterText(filterFieldFinder, '乙');
      await tester.pump();
      expect(find.byTooltip('清空筛选'), findsOneWidget);

      final detailAfterFilter = tester.widget<OnlineBookDetailPane>(
        find.byType(OnlineBookDetailPane),
      );
      expect(identical(detailAfterFilter, detailBeforeFilter), isTrue);

      final filterBeforeDetail = tester.widget<TextField>(filterFieldFinder);
      await tester.tap(find.text('榜首之作'));
      await tester.pump();
      detailCompleter.complete(
        const BookDetail(
          sourceId: 'exp_1',
          providerType: ProviderType.legado,
          bookUrl: 'https://exp_1.example.com/book/1',
          tocUrl: 'https://exp_1.example.com/book/1/toc',
          title: '榜首之作详情',
          author: '青莲',
          intro: '发现页详情就绪',
        ),
      );
      await tester.pump();
      await tester.pump();

      final filterAfterDetail = tester.widget<TextField>(filterFieldFinder);
      expect(identical(filterAfterDetail, filterBeforeDetail), isTrue);
      expect(find.text('发现页详情就绪'), findsOneWidget);
    },
  );

  test(
    'SourcesState memoizes groupCounts across copyWith updates and SourcesController avoids redundant listSources reloads on mutations',
    () async {
      final initialSources = <BookSource>[
        buildSource('s1', groupName: '男频,热榜', checkStatus: SourceCheckStatus.error),
        buildSource('s2', groupName: '---,女频', checkStatus: SourceCheckStatus.error),
        buildSource('s3', groupName: '男频', checkStatus: SourceCheckStatus.ok),
        buildSource('s4', groupName: '男频', checkStatus: SourceCheckStatus.ok),
      ];

      final sState1 = SourcesState(sources: initialSources);
      final sState2 = sState1.copyWith(
        selectedGroup: '男频',
        searchQuery: 's1',
        selectedIds: <String>{'s1'},
      );
      expect(identical(sState1.groupCounts, sState1.groupCounts), isTrue);
      expect(identical(sState1.groupCounts, sState2.groupCounts), isTrue);
      expect(identical(sState1.groups, sState2.groups), isTrue);
      expect(sState1.groupCounts['男频'], 3);
      expect(sState1.groupCounts['女频'], 1);

      final repo = _CountingSourceRepo(initialSources);
      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(repo),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(_CountingProviderFactory()),
        ],
      );
      addTearDown(container.dispose);

      // Let build()'s scheduled _initialize() microtask complete initial load.
      container.read(sourcesControllerProvider);
      await Future<void>.delayed(Duration.zero);
      expect(repo.listSourcesCalls, 1);
      repo.listSourcesCalls = 0;

      final ctrl = container.read(sourcesControllerProvider.notifier);
      await ctrl.toggleEnabled('s3');
      await ctrl.updateWeight('s3', 99);
      await ctrl.disableFailedSources();
      ctrl.toggleSelection('s2');
      await ctrl.setSelectedEnabled(true);
      await ctrl.deleteSource('s2');
      await ctrl.deleteFailedSources();
      ctrl.toggleSelection('s4');
      await ctrl.deleteSelected();

      expect(repo.listSourcesCalls, 0);
      final endState = container.read(sourcesControllerProvider);
      expect(endState.sources.map((s) => s.id).toList(), <String>['s3']);
      expect(endState.sources.single.enabled, isFalse);
      expect(endState.sources.single.weight, 99);
    },
  );

  testWidgets(
    'SourcesPage scopes _SourceDebugTab to sources via .select() and avoids rebuilds on filter/selection changes',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      final sources = <BookSource>[
        buildSource('d1', name: '调试源一', groupName: '男频'),
        buildSource('d2', name: '调试源二', groupName: '女频'),
      ];
      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(_CountingSourceRepo(sources)),
          bookRepositoryProvider.overrideWithValue(_PerfBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(_CountingProviderFactory()),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SourcesPage()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();

      await tester.tap(find.text('书源调试台'));
      await tester.pumpAndSettle();

      final debugDropdownFinder = find.byType(DropdownButtonFormField<String>);
      expect(debugDropdownFinder, findsOneWidget);
      final dropdownBefore = tester.widget<DropdownButtonFormField<String>>(
        debugDropdownFinder,
      );

      final ctrl = container.read(sourcesControllerProvider.notifier);
      ctrl.setSearchQuery('调试源一');
      ctrl.selectGroup('男频');
      ctrl.toggleSelection('d1');
      await tester.pump();

      final dropdownAfter = tester.widget<DropdownButtonFormField<String>>(
        debugDropdownFinder,
      );
      expect(identical(dropdownAfter, dropdownBefore), isTrue);
    },
  );

  testWidgets(
    'SettingsPage isolates AboutSectionCard from download byte progress ticks via .select()',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.reset);

      final tempDir = Directory.systemTemp.createTempSync('pureread_w4_upd_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final updateBytes = List<int>.generate(64, (i) => i);
      final updateSha = JsCryptoHelpers.digestHex(updateBytes, 'SHA-256');
      final updateRepo = _TickingUpdateRepository(
        bytes: updateBytes,
        release: AppUpdateRelease(
          tagName: 'v0.7.0',
          version: AppVersion.parse('0.7.0'),
          name: 'PureRead v0.7.0',
          body: '更新说明',
          htmlUrl: 'https://gitee.com/rui141/PureRead/releases/tag/v0.7.0',
          manifestSourceLabel: 'Gitee 国内清单',
          assets: <AppUpdateAsset>[
            AppUpdateAsset(
              name: 'pureread-windows-x64.zip',
              downloadUrl:
                  'https://github.com/141HR/PureRead/releases/download/v0.7.0/pureread-windows-x64.zip',
              sizeBytes: 4096,
              sha256: updateSha,
              mirrorUrls: const <String>[
                'https://gitee.com/rui141/PureRead/releases/download/v0.7.0/pureread-windows-x64.zip',
              ],
            ),
          ],
        ),
      );

      final container = ProviderContainer(
        overrides: [
          backupRepositoryProvider.overrideWithValue(_PerfBackupRepo()),
          cacheManagementGatewayProvider.overrideWithValue(_PerfCacheGateway()),
          platformBridgeProvider.overrideWithValue(_NoopPlatformBridge()),
          themeRepositoryProvider.overrideWithValue(_PerfThemeRepo()),
          fontLoaderGatewayProvider.overrideWithValue(_PerfFontGateway()),
          appUpdateRepositoryProvider.overrideWithValue(updateRepo),
          appUpdatePlatformBridgeProvider.overrideWithValue(_PerfUpdateBridge()),
          updatesCacheDirProvider.overrideWithValue(() async => tempDir),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();

      final updateController = container.read(appUpdateControllerProvider.notifier);
      await updateController.checkForUpdates();
      unawaited(updateController.downloadUpdate());
      await tester.pump();

      // Tick 1 enters downloading banner state ('正从 Gitee 国内镜像 下载...').
      updateRepo.emitProgress(1024, 4096);
      await tester.pump();

      final autoCheckTileFinder = find.ancestor(
        of: find.text('启动时静默检查更新'),
        matching: find.byType(SwitchListTile),
      );
      final tileAtTick1 = tester.widget<SwitchListTile>(autoCheckTileFinder);
      expect(find.text('1.0 KB / 4.0 KB'), findsOneWidget);

      // Subsequent byte ticks update ONLY _AboutDownloadProgressSection,
      // keeping _AboutSectionCard's SwitchListTile identical (zero full-card rebuilds).
      updateRepo.emitProgress(2048, 4096);
      await tester.pump();
      expect(find.text('2.0 KB / 4.0 KB'), findsOneWidget);
      final tileAtTick2 = tester.widget<SwitchListTile>(autoCheckTileFinder);
      expect(identical(tileAtTick2, tileAtTick1), isTrue);

      updateRepo.emitProgress(3072, 4096);
      await tester.pump();
      expect(find.text('3.0 KB / 4.0 KB'), findsOneWidget);
      final tileAtTick3 = tester.widget<SwitchListTile>(autoCheckTileFinder);
      expect(identical(tileAtTick3, tileAtTick1), isTrue);

      updateRepo.finishDownload.complete();
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    },
  );
}
