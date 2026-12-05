import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/m2_providers.dart';
import 'package:pureread/application/reader/chapter_preload_scheduler.dart';
import 'package:pureread/application/reader/reader_session_controller.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/reader/tts_controller.dart';
import 'package:pureread/application/reader/tts_state.dart';
import 'package:pureread/application/search/change_source_state.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/source_engine/sanitizer/regex_sandbox.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/infrastructure/tts/tts.dart';

class _TestBookRepository implements BookRepository {
  Book? book;
  List<ChapterMeta> chapters = <ChapterMeta>[];
  ReadingProgress? progress;
  final List<Bookmark> bookmarks = <Bookmark>[];
  Completer<Book?>? pendingGetBook;
  Object? getBookError;

  @override
  Stream<List<Book>> watchBooks({String? groupId}) =>
      Stream<List<Book>>.value(book == null ? const <Book>[] : <Book>[book!]);

  @override
  Future<List<Book>> listBooks({String? groupId}) async =>
      book == null ? const <Book>[] : <Book>[book!];

  @override
  Future<Book?> getBookById(String bookId) async {
    if (getBookError != null) {
      throw getBookError!;
    }
    if (pendingGetBook != null) {
      return pendingGetBook!.future;
    }
    return book?.id == bookId ? book : null;
  }

  @override
  Future<Book?> findBySourceAndUrl(
    String sourceId,
    String originBookUrl,
  ) async => null;

  @override
  Future<void> saveBook(Book b) async {
    book = b;
  }

  @override
  Future<void> deleteBook(String bookId) async {}

  @override
  Future<List<BookGroup>> listGroups() async => const <BookGroup>[];

  @override
  Future<void> saveGroup(BookGroup group) async {}

  @override
  Future<void> deleteGroup(String groupId) async {}

  @override
  Future<List<ChapterMeta>> listChapters(String bookId) async => chapters;

  @override
  Future<ChapterMeta?> getChapter(String bookId, int chapterIndex) async {
    for (final chapter in chapters) {
      if (chapter.chapterIndex == chapterIndex) return chapter;
    }
    return null;
  }

  @override
  Future<void> replaceChapters(String bookId, List<ChapterMeta> list) async {
    chapters = List<ChapterMeta>.from(list);
  }

  @override
  Future<void> markChapterCached(
    String bookId,
    int chapterIndex,
    String cacheKey, {
    int? wordCount,
  }) async {
    chapters = chapters
        .map(
          (ch) => ch.chapterIndex == chapterIndex
              ? ch.copyWith(
                  isCached: true,
                  cacheKey: cacheKey,
                  wordCount: wordCount ?? ch.wordCount,
                )
              : ch,
        )
        .toList();
  }

  @override
  Future<ReadingProgress?> getProgress(String bookId) async => progress;

  @override
  Future<void> saveProgress(ReadingProgress p) async {
    progress = p;
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      List<Bookmark>.unmodifiable(bookmarks);

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {
    bookmarks.add(bookmark);
  }

  @override
  Future<void> deleteBookmark(String bookmarkId) async {
    bookmarks.removeWhere((b) => b.id == bookmarkId);
  }
}

class _TestThemeRepository implements ThemeRepository {
  final Map<String, ReaderTheme> themes = <String, ReaderTheme>{
    for (final t in buildDefaultReaderThemes()) t.id: t,
  };
  final Map<String, AppSetting> settings = <String, AppSetting>{};

  @override
  Stream<List<ReaderTheme>> watchThemes() =>
      Stream<List<ReaderTheme>>.value(themes.values.toList(growable: false));

  @override
  Future<List<ReaderTheme>> listThemes() async =>
      themes.values.toList(growable: false);

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => themes[themeId];

  @override
  Future<void> saveTheme(ReaderTheme theme) async {
    themes[theme.id] = theme;
  }

  @override
  Future<void> deleteTheme(String themeId) async {
    themes.remove(themeId);
  }

  @override
  Future<AppSetting?> getSetting(String key) async => settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async {
    settings[setting.key] = setting;
  }
}

class _TestSourceRepository implements SourceRepository {
  final Map<String, BookSource> sources = <String, BookSource>{};

  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(sources.values.toList(growable: false));

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async =>
      sources.values.toList(growable: false);

  @override
  Future<BookSource?> getSourceById(String sourceId) async => sources[sourceId];

  @override
  Future<void> saveSource(BookSource source) async {
    sources[source.id] = source;
  }

  @override
  Future<void> saveSources(List<BookSource> list) async {
    for (final source in list) {
      sources[source.id] = source;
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

class _TestCacheGateway implements ChapterCacheGateway {
  final Map<String, String> files = <String, String>{};

  @override
  String buildCacheKey(String bookId, int chapterIndex) =>
      '$bookId/$chapterIndex.txt';

  @override
  Future<String?> readChapterText(String bookId, int chapterIndex) async =>
      files[buildCacheKey(bookId, chapterIndex)];

  @override
  Future<String> writeChapterText(
    String bookId,
    int chapterIndex,
    String rawText,
  ) async {
    final key = buildCacheKey(bookId, chapterIndex);
    files[key] = rawText;
    return key;
  }

  @override
  Future<void> deleteBookCache(String bookId) async {
    files.removeWhere((k, _) => k.startsWith('$bookId/'));
  }

  @override
  Future<int> getTotalCacheBytes() async => 0;

  @override
  Future<void> clearAllCache() async => files.clear();
}

class _TestBookProvider implements BookProvider {
  _TestBookProvider(this.providerId, this._onGetChapter);

  @override
  final String providerId;

  final Future<String> Function(ChapterMeta chapter) _onGetChapter;
  final List<int> requestedIndices = <int>[];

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
  }) async => throw UnimplementedError();

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async => throw UnimplementedError();

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async => throw UnimplementedError();

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    requestedIndices.add(chapter.chapterIndex);
    final rawText = await _onGetChapter(chapter);
    cancelToken?.throwIfCancelled();
    return (
      content: ChapterContent(
        chapterIndex: chapter.chapterIndex,
        title: chapter.title,
        rawText: rawText,
        sourceUrl: chapter.url,
        fetchedAt: DateTime.utc(2026, 12, 1),
      ),
      trace: const SourceDebugTrace(step: 'content', elapsedMs: 1),
    );
  }
}

class _TestFactoryGateway implements BookProviderFactoryGateway {
  _TestFactoryGateway(this._provider);

  final BookProvider _provider;

  @override
  BookProvider createProvider(BookSource source) => _provider;
}

class _TestPlatformBridge implements PlatformBridge {
  final StreamController<VolumeKeyDirection> volumeController =
      StreamController<VolumeKeyDirection>.broadcast();
  final List<bool> keepScreenOnCalls = <bool>[];
  final List<bool> volumePagingCalls = <bool>[];
  final List<bool> immersiveCalls = <bool>[];

  @override
  Future<List<String>> pickFiles({
    required List<String> extensions,
    bool allowMultiple = false,
  }) async => const <String>[];

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    keepScreenOnCalls.add(enabled);
  }

  @override
  Future<void> setVolumeKeyPaging(bool enabled) async {
    volumePagingCalls.add(enabled);
  }

  @override
  Stream<VolumeKeyDirection> get volumeKeyEvents => volumeController.stream;

  @override
  Future<void> setImmersiveMode(bool enabled) async {
    immersiveCalls.add(enabled);
  }

  @override
  Future<void> bossKeyHide() async {}

  Future<void> dispose() => volumeController.close();
}

class _DummyFontGateway implements FontLoaderGateway {
  @override
  Future<void> ensureFontLoaded(
    String fontFamily,
    String? relativeFontPath,
  ) async {}

  @override
  Future<({String fontFamily, String relativeFontPath})> importAndRegisterFont(
    String sourcePath,
  ) async => (fontFamily: 'Dummy', relativeFontPath: 'fonts/Dummy.ttf');
}

class _ControllablePaginator implements ReaderPaginator {
  Future<List<PageSlice>> Function({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  })?
  customPaginate;

  @override
  Future<List<PageSlice>> paginateChapter({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  }) async {
    final handler = customPaginate;
    if (handler != null) {
      return handler(
        chapterIndex: chapterIndex,
        sanitizedText: sanitizedText,
        config: config,
        priorityCharOffset: priorityCharOffset,
      );
    }
    return _sliceText(chapterIndex, sanitizedText);
  }

  static List<PageSlice> _sliceText(int chapterIndex, String text) {
    if (text.isEmpty) {
      return <PageSlice>[
        PageSlice(
          chapterIndex: chapterIndex,
          pageIndex: 0,
          startCharOffset: 0,
          endCharOffset: 0,
          lines: const <LayoutLine>[],
        ),
      ];
    }
    const pageLen = 20;
    final slices = <PageSlice>[];
    var offset = 0;
    while (offset < text.length) {
      final end = (offset + pageLen).clamp(0, text.length);
      final piece = text.substring(offset, end);
      slices.add(
        PageSlice(
          chapterIndex: chapterIndex,
          pageIndex: slices.length,
          startCharOffset: offset,
          endCharOffset: end,
          lines: <LayoutLine>[
            LayoutLine(
              text: piece,
              startCharOffset: offset,
              endCharOffset: end,
              x: 0,
              y: 0,
              width: 100,
              height: 24,
            ),
          ],
        ),
      );
      offset = end;
    }
    return slices;
  }
}

class _ControllableTtsEngine implements TtsEngine {
  final StreamController<TtsEvent> _events =
      StreamController<TtsEvent>.broadcast();

  int initializeCalls = 0;
  final List<String> setEngineCalls = <String>[];
  final List<String> setVoiceCalls = <String>[];
  final List<double> setRateCalls = <double>[];
  final List<double> setPitchCalls = <double>[];
  final List<String> spokenTexts = <String>[];

  Completer<List<TtsEngineInfo>>? getEnginesGate;
  Completer<List<TtsVoiceInfo>>? getVoicesGate;
  bool throwOnSetRate = false;
  bool throwOnSetPitch = false;
  bool returnFalseOnSetEngine = false;
  bool returnFalseOnSetVoice = false;

  @override
  Future<TtsInitResult> initialize() async {
    initializeCalls++;
    return const TtsInitResult(available: true, engine: 'engine_a');
  }

  @override
  Future<List<TtsEngineInfo>> getEngines() async {
    final gate = getEnginesGate;
    if (gate != null) {
      return gate.future;
    }
    return const <TtsEngineInfo>[
      TtsEngineInfo(id: 'engine_a', label: 'A', isDefault: true),
      TtsEngineInfo(id: 'engine_b', label: 'B'),
    ];
  }

  @override
  Future<bool> setEngine(String engineId) async {
    setEngineCalls.add(engineId);
    if (returnFalseOnSetEngine) return false;
    return true;
  }

  @override
  Future<List<TtsVoiceInfo>> getVoices() async {
    final gate = getVoicesGate;
    if (gate != null) {
      return gate.future;
    }
    return const <TtsVoiceInfo>[
      TtsVoiceInfo(id: 'zh_cn_1', name: '晓晓', locale: 'zh-CN'),
      TtsVoiceInfo(id: 'zh_tw_1', name: '曉臻', locale: 'zh-TW'),
    ];
  }

  @override
  Future<bool> setVoice(String voiceId) async {
    setVoiceCalls.add(voiceId);
    if (returnFalseOnSetVoice) return false;
    return true;
  }

  @override
  Future<void> setSpeechRate(double rate) async {
    setRateCalls.add(rate);
    if (throwOnSetRate) {
      throw StateError('rate failed');
    }
  }

  @override
  Future<void> setPitch(double pitch) async {
    setPitchCalls.add(pitch);
    if (throwOnSetPitch) {
      throw StateError('pitch failed');
    }
  }

  @override
  Future<bool> speak({
    required String text,
    required String utteranceId,
    String? bookTitle,
    String? chapterTitle,
  }) async {
    spokenTexts.add(text);
    return true;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> pauseNotification({
    String? bookTitle,
    String? chapterTitle,
  }) async {}

  @override
  Future<void> updateMetadata({
    String? bookTitle,
    String? chapterTitle,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> shutdown() async {}

  @override
  Stream<TtsEvent> get events => _events.stream;

  @override
  Future<void> dispose() => _events.close();
}

void main() {
  group('ChapterPreloadScheduler stale isCached recovery', () {
    late _TestBookRepository bookRepo;
    late _TestSourceRepository sourceRepo;
    late _TestCacheGateway cacheGateway;
    late Book book;
    late List<ChapterMeta> chapters;

    setUp(() {
      final now = DateTime.utc(2026, 12, 1);
      bookRepo = _TestBookRepository();
      sourceRepo = _TestSourceRepository()
        ..sources['s1'] = BookSource(
          id: 's1',
          name: 'Source 1',
          engineType: SourceEngineType.legado,
          baseUrl: 'https://example.com',
          rawDefinition: '{}',
          createdAt: now,
          updatedAt: now,
        );
      cacheGateway = _TestCacheGateway();
      book = Book(
        id: 'book_1',
        sourceId: 's1',
        providerType: ProviderType.legado,
        originBookUrl: 'https://example.com/book/1',
        title: 'Test Book',
        totalChapters: 4,
        createdAt: now,
        updatedAt: now,
      );
      chapters = List<ChapterMeta>.generate(
        4,
        (i) => ChapterMeta(
          bookId: 'book_1',
          chapterIndex: i,
          title: 'Ch $i',
          url: 'https://example.com/book/1/$i',
          updatedAt: now,
        ),
      );
      bookRepo.chapters = chapters;
    });

    test(
      'cacheRange re-fetches chapters marked isCached=true when disk cache file is missing',
      () async {
        // Ch 0: genuinely cached (metadata + file present).
        chapters[0] = chapters[0].copyWith(
          isCached: true,
          cacheKey: 'book_1/0.txt',
        );
        cacheGateway.files['book_1/0.txt'] = 'cached-0';

        // Ch 1: stale metadata (isCached=true, but file missing from disk).
        chapters[1] = chapters[1].copyWith(
          isCached: true,
          cacheKey: 'book_1/1.txt',
        );

        final provider = _TestBookProvider(
          's1',
          (ch) async => 'fetched-${ch.chapterIndex}',
        );
        final scheduler = ChapterPreloadScheduler(
          bookRepository: bookRepo,
          sourceRepository: sourceRepo,
          providerFactory: _TestFactoryGateway(provider),
          cacheGateway: cacheGateway,
        );
        addTearDown(scheduler.dispose);

        final result = await scheduler.cacheRange(
          book: book,
          chapters: chapters,
          startChapterIndex: 0,
          endChapterIndex: 2,
        );

        expect(result.total, 3);
        expect(result.skippedCachedCount, 1);
        expect(result.cachedCount, 2);
        expect(result.failedCount, 0);
        expect(provider.requestedIndices, equals(<int>[1, 2]));
        expect(cacheGateway.files['book_1/1.txt'], 'fetched-1');
        expect(cacheGateway.files['book_1/2.txt'], 'fetched-2');
      },
    );

    test(
      'scheduleAhead re-fetches chapters marked isCached=true when disk cache file is missing',
      () async {
        // Ch 1: stale metadata (isCached=true, disk file missing).
        chapters[1] = chapters[1].copyWith(
          isCached: true,
          cacheKey: 'book_1/1.txt',
        );
        // Ch 2: genuinely cached.
        chapters[2] = chapters[2].copyWith(
          isCached: true,
          cacheKey: 'book_1/2.txt',
        );
        cacheGateway.files['book_1/2.txt'] = 'cached-2';

        final provider = _TestBookProvider(
          's1',
          (ch) async => 'ahead-${ch.chapterIndex}',
        );
        final scheduler = ChapterPreloadScheduler(
          bookRepository: bookRepo,
          sourceRepository: sourceRepo,
          providerFactory: _TestFactoryGateway(provider),
          cacheGateway: cacheGateway,
        );
        addTearDown(scheduler.dispose);

        await scheduler.scheduleAhead(
          book: book,
          chapters: chapters,
          currentChapterIndex: 0,
          lookAheadCount: 2,
        );

        expect(provider.requestedIndices, equals(<int>[1]));
        expect(cacheGateway.files['book_1/1.txt'], 'ahead-1');
      },
    );
  });

  group('ReaderSessionController epoch, error safety & early-exit onDispose', () {
    late _TestBookRepository bookRepo;
    late _TestThemeRepository themeRepo;
    late _TestPlatformBridge platformBridge;
    late _ControllablePaginator paginator;
    late Map<int, String> chapterTexts;

    setUp(() {
      final now = DateTime.utc(2026, 12, 1);
      bookRepo = _TestBookRepository()
        ..book = Book(
          id: 'book-1',
          providerType: ProviderType.localTxt,
          title: 'Lifecycle Book',
          totalChapters: 3,
          createdAt: now,
          updatedAt: now,
        )
        ..chapters = List<ChapterMeta>.generate(
          3,
          (i) => ChapterMeta(
            bookId: 'book-1',
            chapterIndex: i,
            title: 'Chapter ${i + 1}',
            updatedAt: now,
          ),
        );
      chapterTexts = <int, String>{
        0: 'Chapter 0 text. ' * 20,
        1: 'Chapter 1 text. ' * 20,
        2: 'Chapter 2 text. ' * 20,
      };
      themeRepo = _TestThemeRepository();
      platformBridge = _TestPlatformBridge();
      paginator = _ControllablePaginator();
    });

    tearDown(() async {
      await platformBridge.dispose();
    });

    ProviderContainer createContainer({
      Future<String> Function(Book book, ChapterMeta chapter)? txtReader,
    }) {
      return ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(bookRepo),
          themeRepositoryProvider.overrideWithValue(themeRepo),
          platformBridgeProvider.overrideWithValue(platformBridge),
          fontLoaderGatewayProvider.overrideWithValue(_DummyFontGateway()),
          readerPaginatorProvider.overrideWithValue(paginator),
          localTxtChapterReaderProvider.overrideWithValue(
            txtReader ??
                (book, chapter) async =>
                    chapterTexts[chapter.chapterIndex] ?? '',
          ),
        ],
      );
    }

    test(
      'repaginate discards stale result when chapter jump or source switch occurs mid-await and catches errors',
      () async {
        final container = createContainer();
        addTearDown(container.dispose);
        final sub = container.listen(
          readerSessionControllerProvider('book-1'),
          (_, _) {},
        );
        addTearDown(sub.close);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        final controller = container.read(
          readerSessionControllerProvider('book-1').notifier,
        );
        controller.updateViewportSize(const Size(400, 700), debounce: false);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Hold repagination for chapter 0 on resize, then jump to chapter 1.
        final ch0ResizeGate = Completer<List<PageSlice>>();
        paginator.customPaginate = ({
          required int chapterIndex,
          required String sanitizedText,
          required PaginationConfig config,
          int? priorityCharOffset,
        }) {
          if (chapterIndex == 0 && config.columnWidth > 400) {
            return ch0ResizeGate.future;
          }
          return Future<List<PageSlice>>.value(
            _ControllablePaginator._sliceText(chapterIndex, sanitizedText),
          );
        };

        controller.updateViewportSize(const Size(1200, 720), debounce: false);
        await Future<void>.delayed(Duration.zero);

        await controller.jumpToChapter(1);
        expect(
          container
              .read(readerSessionControllerProvider('book-1'))
              .currentChapterIndex,
          1,
        );

        // Now resolve stale ch0 repagination: must NOT overwrite chapter 1.
        ch0ResizeGate.complete(
          _ControllablePaginator._sliceText(0, chapterTexts[0]!),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        var state = container.read(readerSessionControllerProvider('book-1'));
        expect(state.currentChapterIndex, 1);
        expect(state.currentPages.first.chapterIndex, 1);

        // Also test source switch invalidation during repagination.
        final ch1ResizeGate = Completer<List<PageSlice>>();
        paginator.customPaginate = ({
          required int chapterIndex,
          required String sanitizedText,
          required PaginationConfig config,
          int? priorityCharOffset,
        }) {
          if (chapterIndex == 1 && config.columnWidth < 400) {
            return ch1ResizeGate.future;
          }
          return Future<List<PageSlice>>.value(
            _ControllablePaginator._sliceText(chapterIndex, sanitizedText),
          );
        };

        controller.updateViewportSize(const Size(360, 640), debounce: false);
        await Future<void>.delayed(Duration.zero);

        await controller.applyChangeSourceResult(
          ChangeSourceSwitchResult(
            updatedBook: bookRepo.book!.copyWith(title: 'Switched Book'),
            chapters: bookRepo.chapters,
            targetChapterIndex: 2,
            targetChapterTitle: 'Chapter 3',
          ),
        );
        ch1ResizeGate.complete(
          _ControllablePaginator._sliceText(1, chapterTexts[1]!),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        state = container.read(readerSessionControllerProvider('book-1'));
        expect(state.currentChapterIndex, 2);
        expect(state.book?.title, 'Switched Book');

        // Error during repagination is caught cleanly without unhandled error.
        paginator.customPaginate = ({
          required int chapterIndex,
          required String sanitizedText,
          required PaginationConfig config,
          int? priorityCharOffset,
        }) => Future<List<PageSlice>>.error(StateError('layout failed'));

        controller.updateViewportSize(const Size(500, 800), debounce: false);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        state = container.read(readerSessionControllerProvider('book-1'));
        expect(state.isPaginating, isFalse);
        expect(state.errorMessage, contains('layout failed'));
      },
    );

    test(
      'jumpToProgressRatio discards stale load on concurrent jump and catches load errors',
      () async {
        final now = DateTime.utc(2026, 12, 1);
        bookRepo.book = bookRepo.book!.copyWith(totalChapters: 5);
        bookRepo.chapters = List<ChapterMeta>.generate(
          5,
          (i) => ChapterMeta(
            bookId: 'book-1',
            chapterIndex: i,
            title: 'Chapter ${i + 1}',
            updatedAt: now,
          ),
        );
        for (var i = 0; i < 5; i++) {
          chapterTexts[i] = 'Chapter $i text. ' * 20;
        }
        bookRepo.progress = ReadingProgress(
          bookId: 'book-1',
          chapterIndex: 1,
          charOffset: 0,
          updatedAt: now,
        );

        final stalledSeekGate = Completer<String>();
        var failCh4 = false;
        final container = createContainer(
          txtReader: (book, chapter) async {
            if (chapter.chapterIndex == 0 && !stalledSeekGate.isCompleted) {
              return stalledSeekGate.future;
            }
            if (chapter.chapterIndex == 4 && failCh4) {
              throw StateError('seek read failed');
            }
            return chapterTexts[chapter.chapterIndex] ?? '';
          },
        );
        addTearDown(container.dispose);
        final sub = container.listen(
          readerSessionControllerProvider('book-1'),
          (_, _) {},
        );
        addTearDown(sub.close);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final controller = container.read(
          readerSessionControllerProvider('book-1').notifier,
        );
        controller.updateViewportSize(const Size(420, 760), debounce: false);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Start slow progress seek to chapter 0 (ratio 0.05), then supersede with ch2.
        final staleSeekFuture = controller.jumpToProgressRatio(0.05);
        await Future<void>.delayed(Duration.zero);
        await controller.jumpToChapter(2);
        expect(
          container
              .read(readerSessionControllerProvider('book-1'))
              .currentChapterIndex,
          2,
        );

        stalledSeekGate.complete(chapterTexts[0]!);
        await staleSeekFuture;

        var state = container.read(readerSessionControllerProvider('book-1'));
        expect(state.currentChapterIndex, 2);
        // Only the completed jumpToChapter(2) should be on jumpUndoStack.
        expect(state.jumpUndoStack, hasLength(1));

        // Error in jumpToProgressRatio to chapter 4 is caught cleanly without unhandled error.
        failCh4 = true;
        await controller.jumpToChapter(1, pushUndo: false);
        await controller.jumpToProgressRatio(0.9);
        state = container.read(readerSessionControllerProvider('book-1'));
        expect(state.isPaginating, isFalse);
        expect(state.errorMessage, contains('seek read failed'));
      },
    );

    test(
      'onDispose resets keepScreenOn and volumeKeyPaging when init exits early or throws',
      () async {
        final now = DateTime.utc(2026, 12, 1);
        await themeRepo.saveSetting(
          AppSetting(
            key: 'reader_keep_screen_on',
            value: 'true',
            updatedAt: now,
          ),
        );
        await themeRepo.saveSetting(
          AppSetting(
            key: 'reader_volume_key_paging',
            value: 'true',
            updatedAt: now,
          ),
        );

        // Case 1: disposed mid-init while getBookById is still pending.
        bookRepo.pendingGetBook = Completer<Book?>();
        final container1 = createContainer();
        final sub1 = container1.listen(
          readerSessionControllerProvider('book-1'),
          (_, _) {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(platformBridge.keepScreenOnCalls, equals(<bool>[true]));
        expect(platformBridge.volumePagingCalls, equals(<bool>[true]));

        sub1.close();
        container1.dispose();
        expect(platformBridge.keepScreenOnCalls.last, isFalse);
        expect(platformBridge.volumePagingCalls.last, isFalse);
        bookRepo.pendingGetBook!.complete(bookRepo.book);

        // Case 2: getBookById throws during init, then user exits later.
        platformBridge.keepScreenOnCalls.clear();
        platformBridge.volumePagingCalls.clear();
        bookRepo.pendingGetBook = null;
        bookRepo.getBookError = StateError('db broken');

        final container2 = createContainer();
        final sub2 = container2.listen(
          readerSessionControllerProvider('book-1'),
          (_, _) {},
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          container2
              .read(readerSessionControllerProvider('book-1'))
              .errorMessage,
          contains('db broken'),
        );
        expect(platformBridge.keepScreenOnCalls, equals(<bool>[true]));
        expect(platformBridge.volumePagingCalls, equals(<bool>[true]));

        sub2.close();
        container2.dispose();
        expect(platformBridge.keepScreenOnCalls.last, isFalse);
        expect(platformBridge.volumePagingCalls.last, isFalse);
      },
    );
  });

  group('TtsController _engineInitialized ordering', () {
    late _ControllableTtsEngine engine;
    late _TestThemeRepository themeRepo;
    late ProviderContainer container;
    late TtsReaderHost host;

    setUp(() async {
      engine = _ControllableTtsEngine();
      themeRepo = _TestThemeRepository();
      final now = DateTime.utc(2026, 12, 1);
      await themeRepo.saveSetting(
        AppSetting(key: 'tts_engine_id', value: 'engine_b', updatedAt: now),
      );
      await themeRepo.saveSetting(
        AppSetting(key: 'tts_voice_id', value: 'zh_tw_1', updatedAt: now),
      );
      await themeRepo.saveSetting(
        AppSetting(key: 'tts_speech_rate', value: '1.6', updatedAt: now),
      );
      await themeRepo.saveSetting(
        AppSetting(key: 'tts_pitch', value: '1.2', updatedAt: now),
      );

      host = TtsReaderHost(
        loadChapterText: (_) async => '测试章节正文。',
        navigateToPosition: (_, _) async {},
        getChapterTitle: (_) => '第一章',
        getChapterCount: () => 1,
      );
      container = ProviderContainer(
        overrides: [
          ttsEngineProvider.overrideWithValue(engine),
          themeRepositoryProvider.overrideWithValue(themeRepo),
        ],
      );
    });

    tearDown(() {
      container.dispose();
    });

    test(
      'retries full engine/voice/rate/pitch setup after partial failure',
      () async {
        engine.throwOnSetPitch = true;
        final controller = container.read(ttsControllerProvider.notifier);

        await controller.start(
          bookId: 'b1',
          bookTitle: 'Book',
          host: host,
          chapterIndex: 0,
          chapterText: '第一句。第二句。',
        );

        expect(
          container.read(ttsControllerProvider).status,
          TtsStatus.error,
        );
        expect(engine.initializeCalls, 1);
        expect(engine.spokenTexts, isEmpty);

        // Clear transient failure and retry -> must re-run init and apply all persisted settings.
        engine.throwOnSetPitch = false;
        engine.setEngineCalls.clear();
        engine.setVoiceCalls.clear();
        engine.setRateCalls.clear();
        engine.setPitchCalls.clear();

        await controller.start(
          bookId: 'b1',
          bookTitle: 'Book',
          host: host,
          chapterIndex: 0,
          chapterText: '第一句。第二句。',
        );

        expect(
          container.read(ttsControllerProvider).status,
          TtsStatus.playing,
        );
        expect(engine.initializeCalls, 2);
        expect(engine.setEngineCalls, equals(<String>['engine_b']));
        expect(engine.setVoiceCalls, equals(<String>['zh_tw_1']));
        expect(engine.setRateCalls, equals(<double>[1.6]));
        expect(engine.setPitchCalls, equals(<double>[1.2]));
        expect(engine.spokenTexts, equals(<String>['第一句。']));
      },
    );

    test(
      'does not mark initialized when epoch changes mid-configuration',
      () async {
        final gate = Completer<List<TtsVoiceInfo>>();
        engine.getVoicesGate = gate;
        final controller = container.read(ttsControllerProvider.notifier);

        final firstStart = controller.start(
          bookId: 'b1',
          bookTitle: 'Book',
          host: host,
          chapterIndex: 0,
          chapterText: '第一句。',
        );
        await Future<void>.delayed(Duration.zero);

        // Stop mid-initialization to bump _playbackEpoch before voices/rate/pitch complete.
        await controller.stop();
        gate.complete(const <TtsVoiceInfo>[
          TtsVoiceInfo(id: 'zh_tw_1', name: '曉臻', locale: 'zh-TW'),
        ]);
        await firstStart;

        expect(engine.setRateCalls, isEmpty);
        expect(engine.setPitchCalls, isEmpty);

        // Next start must re-run configuration because previous epoch aborted early.
        engine.getVoicesGate = null;
        await controller.start(
          bookId: 'b1',
          bookTitle: 'Book',
          host: host,
          chapterIndex: 0,
          chapterText: '第二句。',
        );

        expect(
          container.read(ttsControllerProvider).status,
          TtsStatus.playing,
        );
        expect(engine.initializeCalls, 2);
        expect(engine.setEngineCalls, contains('engine_b'));
        expect(engine.setVoiceCalls, contains('zh_tw_1'));
        expect(engine.setRateCalls, contains(1.6));
        expect(engine.setPitchCalls, contains(1.2));
      },
    );
  });

  group('RegexSandbox lifecycle', () {
    testWidgets(
      'dispose cancels pending startup timer cleanly under FakeAsync',
      (tester) async {
        final sandbox = RegexSandbox(spawnTimeout: const Duration(seconds: 5));
        sandbox.warmUp();
        sandbox.dispose();
        await tester.pump();
        expect(sandbox.isUnavailable, isTrue);
      },
    );
  });
}
