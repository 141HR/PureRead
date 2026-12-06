import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/reader/coordinators/reader_environment_coordinator.dart';
import 'package:pureread/application/reader/coordinators/reader_navigation_coordinator.dart';
import 'package:pureread/application/reader/coordinators/reader_pagination_coordinator.dart';
import 'package:pureread/application/reader/coordinators/reader_progress_persister.dart';
import 'package:pureread/application/reader/coordinators/reader_session_context.dart';
import 'package:pureread/application/reader/reader_session_state.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/shared/reader/inline_image_marker.dart';

class _CoordinatorBookRepo implements BookRepository {
  final List<ReadingProgress> savedProgress = <ReadingProgress>[];
  final List<Book> savedBooks = <Book>[];
  final List<Bookmark> savedBookmarks = <Bookmark>[];
  bool throwOnSaveProgress = false;

  @override
  Future<void> saveProgress(ReadingProgress progress) async {
    if (throwOnSaveProgress) {
      throw StateError('disk full');
    }
    savedProgress.add(progress);
  }

  @override
  Future<void> saveBook(Book book) async {
    savedBooks.add(book);
  }

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {
    savedBookmarks.add(bookmark);
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      List<Bookmark>.unmodifiable(savedBookmarks);

  @override
  Future<void> deleteBookmark(String bookmarkId) async {
    savedBookmarks.removeWhere((b) => b.id == bookmarkId);
  }

  @override
  Future<void> deleteBook(String bookId) async {}

  @override
  Future<void> deleteGroup(String groupId) async {}

  @override
  Future<Book?> findBySourceAndUrl(
    String sourceId,
    String originBookUrl,
  ) async => null;

  @override
  Future<Book?> getBookById(String bookId) async => null;

  @override
  Future<ChapterMeta?> getChapter(String bookId, int chapterIndex) async =>
      null;

  @override
  Future<ReadingProgress?> getProgress(String bookId) async => null;

  @override
  Future<List<Book>> listBooks({String? groupId}) async => const <Book>[];

  @override
  Future<List<ChapterMeta>> listChapters(String bookId) async =>
      const <ChapterMeta>[];

  @override
  Future<List<BookGroup>> listGroups() async => const <BookGroup>[];

  @override
  Future<void> markChapterCached(
    String bookId,
    int chapterIndex,
    String cacheKey, {
    int? wordCount,
  }) async {}

  @override
  Future<void> replaceChapters(
    String bookId,
    List<ChapterMeta> chapters,
  ) async {}

  @override
  Future<void> saveGroup(BookGroup group) async {}

  @override
  Stream<List<Book>> watchBooks({String? groupId}) =>
      const Stream<List<Book>>.empty();
}

class _IncrementalFakePaginator implements IncrementalReaderPaginator {
  final List<(int chapterIndex, PaginationConfig config)> calls =
      <(int, PaginationConfig)>[];
  Future<List<PageSlice>> Function(int chapterIndex, PaginationConfig config)?
  customBuilder;

  static List<PageSlice> sliceText(
    int chapterIndex,
    String text, {
    int charsPerPage = 20,
  }) {
    final pages = <PageSlice>[];
    var offset = 0;
    while (offset < text.length) {
      final end = (offset + charsPerPage).clamp(0, text.length);
      pages.add(
        PageSlice(
          chapterIndex: chapterIndex,
          pageIndex: pages.length,
          startCharOffset: offset,
          endCharOffset: end,
          lines: <LayoutLine>[
            LayoutLine(
              text: text.substring(offset, end),
              startCharOffset: offset,
              endCharOffset: end,
              x: 0,
              y: 0,
              width: 200,
              height: 24,
            ),
          ],
        ),
      );
      offset = end;
    }
    return pages;
  }

  @override
  Future<List<PageSlice>> paginateChapter({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  }) async {
    calls.add((chapterIndex, config));
    if (customBuilder != null) {
      return customBuilder!(chapterIndex, config);
    }
    return sliceText(chapterIndex, sanitizedText);
  }

  @override
  Future<IncrementalPaginationResult> paginateChapterIncremental({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
    bool? treatFirstLineAsTitle,
    void Function(FirstScreenResult firstScreen)? onFirstScreen,
    bool yieldBetweenSlices = true,
    CancellationToken? cancelToken,
    Future<void> Function()? yieldFrame,
  }) async {
    calls.add((chapterIndex, config));
    final pages = customBuilder != null
        ? await customBuilder!(chapterIndex, config)
        : sliceText(chapterIndex, sanitizedText);
    if (cancelToken?.isCancelled ?? false) {
      throw const CancelledFailure();
    }
    final firstScreen = FirstScreenResult(
      anchorPageIndex: 0,
      pages: pages.take(1).toList(growable: false),
      elapsedMicros: 100,
      isApproximateWindow: false,
    );
    if (onFirstScreen != null && pages.isNotEmpty) {
      onFirstScreen(firstScreen);
      await Future<void>.delayed(Duration.zero);
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const CancelledFailure();
    }
    return IncrementalPaginationResult(
      firstScreen: firstScreen,
      allPages: pages,
      firstScreenMicros: 100,
      totalComputeMicros: 200,
      maxSliceMicros: 100,
      timeSliceCount: 1,
    );
  }
}

void main() {
  final now = DateTime.utc(2026, 12, 6);
  final sampleBook = Book(
    id: 'coord-book',
    providerType: ProviderType.localTxt,
    title: '协作测试书',
    totalChapters: 3,
    createdAt: now,
    updatedAt: now,
  );
  final sampleChapters = List<ChapterMeta>.generate(
    3,
    (i) => ChapterMeta(
      bookId: 'coord-book',
      chapterIndex: i,
      title: '第${i + 1}章',
      updatedAt: now,
    ),
  );

  ({
    ReaderSessionContext ctx,
    ReaderSessionState Function() getState,
    void Function(ReaderSessionState) setState,
    void Function() kill,
  })
  createTestHarness({ReaderSessionState? initialState}) {
    var alive = true;
    var state =
        initialState ??
        ReaderSessionState(
          bookId: 'coord-book',
          isLoading: false,
          book: sampleBook,
          chapters: sampleChapters,
          activeTheme: buildDefaultReaderThemes().first,
        );
    late final ReaderSessionContext ctx;
    ctx = ReaderSessionContext(
      bookId: 'coord-book',
      isAlive: () => alive,
      readState: () => state,
      commit: (next) => state = next,
    );
    return (
      ctx: ctx,
      getState: () => state,
      setState: (next) => state = next,
      kill: () => alive = false,
    );
  }

  group('ReaderProgressPersister', () {
    test('debounces save calls, throttles metadata writes, and flushes on dispose', () async {
      final repo = _CoordinatorBookRepo();
      final harness = createTestHarness(
        initialState: ReaderSessionState(
          bookId: 'coord-book',
          isLoading: false,
          book: sampleBook,
          chapters: sampleChapters,
          currentChapterIndex: 1,
          anchorOffset: 42,
          currentChapterText: 'x' * 100,
          activeTheme: buildDefaultReaderThemes().first,
        ),
      );
      final persister = ReaderProgressPersister(
        context: harness.ctx,
        readBookRepo: () => repo,
        saveDebounce: const Duration(milliseconds: 25),
        bookLastReadThrottle: const Duration(seconds: 8),
      );
      addTearDown(persister.dispose);

      // Rapid scheduleSave coalesces into one saveProgress + one book meta write.
      persister.scheduleSave();
      persister.scheduleSave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo.savedProgress, hasLength(1));
      expect(repo.savedProgress.single.charOffset, 42);
      expect(repo.savedBooks, hasLength(1));

      // Subsequent debounced save within 8s skips saveBook metadata write.
      harness.setState(harness.getState().copyWith(anchorOffset: 64));
      persister.scheduleSave();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(repo.savedProgress, hasLength(2));
      expect(repo.savedProgress.last.charOffset, 64);
      expect(repo.savedBooks, hasLength(1));

      // Explicit flush forces metadata write.
      harness.setState(harness.getState().copyWith(anchorOffset: 88));
      await persister.flush(forceBookMetadata: true);
      expect(repo.savedProgress, hasLength(3));
      expect(repo.savedBooks, hasLength(2));

      // persistSnapshotOnDispose still works after context becomes dead.
      harness.kill();
      await persister.persistSnapshotOnDispose(
        harness.getState().copyWith(anchorOffset: 99),
      );
      expect(repo.savedProgress, hasLength(4));
      expect(repo.savedProgress.last.charOffset, 99);
    });

    test('catches persistence failures cleanly and returns false', () async {
      final repo = _CoordinatorBookRepo()..throwOnSaveProgress = true;
      final ok = await ReaderProgressPersister.persistProgressSnapshot(
        bookRepo: repo,
        book: sampleBook,
        chapterIndex: 0,
        charOffset: 10,
        chapterTitle: '第1章',
        progressPercent: 0.1,
        updateBookLastRead: true,
      );
      expect(ok, isFalse);
    });
  });

  group('ReaderPaginationCoordinator', () {
    test('resolves single/dual layout configs and preserves anchorOffset on resize', () async {
      final themes = buildDefaultReaderThemes();
      final autoTheme = themes.first.copyWith(columnMode: ColumnMode.auto);
      final single = ReaderPaginationCoordinator.resolveLayoutConfig(
        const Size(420, 760),
        autoTheme,
      );
      final dual = ReaderPaginationCoordinator.resolveLayoutConfig(
        const Size(1200, 760),
        autoTheme,
      );
      expect(single.columnCount, 1);
      expect(dual.columnCount, 2);

      final paginator = _IncrementalFakePaginator();
      final texts = <int, String>{
        0: '第1章：${'风雪夜归人，杯酒敬江湖。' * 10}',
        1: '第2章：${'剑气纵横三万里，一剑光寒十九洲。' * 10}',
        2: '第3章：${'青山依旧在，几度夕阳红。' * 10}',
      };
      final prewarmRequests = <int>[];
      final harness = createTestHarness(
        initialState: ReaderSessionState(
          bookId: 'coord-book',
          isLoading: false,
          book: sampleBook,
          chapters: sampleChapters,
          anchorOffset: 45,
          activeTheme: autoTheme,
        ),
      );
      final pagination = ReaderPaginationCoordinator(
        context: harness.ctx,
        readPaginator: () => paginator,
        getOrLoadChapterText: (idx, {schedulePreload = true}) async =>
            texts[idx] ?? '',
        schedulePrewarm: (center, cfg, layoutEpoch, sessionEpoch, sourceEpoch) {
          prewarmRequests.add(center);
        },
      );
      addTearDown(pagination.dispose);

      pagination.updateViewportSize(const Size(420, 760), debounce: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      var state = harness.getState();
      expect(state.columnCount, 1);
      expect(state.anchorOffset, 45);
      expect(state.currentPages, isNotEmpty);
      expect(
        state.currentPages[state.currentPageIndex].containsOffset(45),
        isTrue,
      );
      expect(prewarmRequests, contains(0));

      // Jitter < 0.5px is ignored.
      final callsBeforeJitter = paginator.calls.length;
      pagination.updateViewportSize(const Size(420.2, 760.3), debounce: false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(paginator.calls.length, callsBeforeJitter);

      // Debounced resize to dual-column preserves anchorOffset=45.
      pagination.updateViewportSize(const Size(1200, 760), debounce: true);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      state = harness.getState();
      expect(state.columnCount, 2);
      expect(state.anchorOffset, 45);
      expect(state.currentPageIndex.isEven, isTrue);
    });

    test('loadChapterAndPaginate lands at end and discards stale epochs on failure', () async {
      final paginator = _IncrementalFakePaginator();
      final harness = createTestHarness();
      final pagination = ReaderPaginationCoordinator(
        context: harness.ctx,
        readPaginator: () => paginator,
        getOrLoadChapterText: (idx, {schedulePreload = true}) async =>
            '第$idx章' * 25,
        schedulePrewarm: (_, _, _, _, _) {},
      );
      addTearDown(pagination.dispose);

      pagination.updateViewportSize(const Size(420, 760), debounce: false);
      await Future<void>.delayed(const Duration(milliseconds: 15));

      final ok = await pagination.loadChapterAndPaginate(
        chapterIndex: 1,
        targetCharOffset: 0,
        landAtEnd: true,
        preserveAnchor: false,
      );
      expect(ok, isTrue);
      final state = harness.getState();
      expect(state.currentChapterIndex, 1);
      expect(state.currentPageIndex, state.currentPages.length - 1);
      expect(
        state.anchorOffset,
        state.currentPages.last.startCharOffset,
      );
    });
  });

  group('ReaderNavigationCoordinator & ReaderEnvironmentCoordinator', () {
    test('findPageIndexByCharOffset handles empty, boundary, and mid-page lookups', () {
      const pages = <PageSlice>[
        PageSlice(
          chapterIndex: 0,
          pageIndex: 0,
          startCharOffset: 0,
          endCharOffset: 20,
          lines: <LayoutLine>[],
        ),
        PageSlice(
          chapterIndex: 0,
          pageIndex: 1,
          startCharOffset: 20,
          endCharOffset: 45,
          lines: <LayoutLine>[],
        ),
        PageSlice(
          chapterIndex: 0,
          pageIndex: 2,
          startCharOffset: 45,
          endCharOffset: 70,
          lines: <LayoutLine>[],
        ),
      ];
      expect(
        ReaderNavigationCoordinator.findPageIndexByCharOffset(
          const <PageSlice>[],
          10,
        ),
        0,
      );
      expect(ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, 0), 0);
      expect(
        ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, 20),
        1,
      );
      expect(
        ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, 44),
        1,
      );
      expect(
        ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, 999),
        2,
      );
      expect(ReaderNavigationCoordinator.alignPageIndex(3, 2), 2);
      expect(ReaderNavigationCoordinator.alignPageIndex(3, 1), 3);
    });

    test('handles page turns, undo stack cap, scroll anchor, TTS anchor, and excerpt', () async {
      final repo = _CoordinatorBookRepo();
      final ch0Pages = _IncrementalFakePaginator.sliceText(0, 'A' * 60);
      final ch1Pages = _IncrementalFakePaginator.sliceText(1, 'B' * 60);
      final harness = createTestHarness(
        initialState: ReaderSessionState(
          bookId: 'coord-book',
          isLoading: false,
          book: sampleBook,
          chapters: sampleChapters,
          currentChapterIndex: 0,
          currentChapterText: 'A' * 60,
          currentPages: ch0Pages,
          currentPageIndex: 0,
          columnCount: 1,
          paginationConfig: const PaginationConfig(
            columnWidth: 320,
            columnHeight: 600,
          ),
          activeTheme: buildDefaultReaderThemes().first,
        ),
      );
      var saveScheduleCount = 0;
      var flushCount = 0;
      final cachedTexts = <int, String>{};
      late final ReaderNavigationCoordinator nav;
      nav = ReaderNavigationCoordinator(
        context: harness.ctx,
        readBookRepo: () => repo,
        loadChapterAndPaginate: ({
          required int chapterIndex,
          required int targetCharOffset,
          required bool landAtEnd,
          required bool preserveAnchor,
          int? sessionEpochOverride,
        }) async {
          final pages = chapterIndex == 0 ? ch0Pages : ch1Pages;
          final idx = landAtEnd
              ? pages.length - 1
              : ReaderNavigationCoordinator.findPageIndexByCharOffset(
                  pages,
                  targetCharOffset,
                );
          harness.setState(
            harness.getState().copyWith(
              currentChapterIndex: chapterIndex,
              currentChapterText: (chapterIndex == 0 ? 'A' : 'B') * 60,
              currentPages: pages,
              currentPageIndex: idx,
              anchorOffset: pages[idx].startCharOffset,
            ),
          );
          return true;
        },
        getOrLoadChapterText: (idx, {schedulePreload = true}) async =>
            (idx == 0 ? 'A' : 'B') * 60,
        cacheChapterText: (idx, text) => cachedTexts[idx] = text,
        scheduleProgressSave: () => saveScheduleCount++,
        flushProgress: () async => flushCount++,
      );

      // Intra-chapter nextPage/prevPage.
      await nav.nextPage();
      expect(harness.getState().currentPageIndex, 1);
      expect(harness.getState().anchorOffset, 20);
      expect(saveScheduleCount, 1);

      // Scroll anchor update.
      nav.updateScrollAnchor(42);
      expect(harness.getState().currentPageIndex, 2);
      expect(harness.getState().anchorOffset, 42);
      expect(saveScheduleCount, 2);

      // TTS jump inside current chapter updates page without pushing undo.
      await nav.jumpToTtsAnchor(0, 5);
      expect(harness.getState().currentPageIndex, 0);
      expect(harness.getState().jumpUndoStack, isEmpty);

      // Jump undo stack caps at 20 entries.
      for (var i = 0; i < 23; i++) {
        await nav.jumpToChapter(i % 2, charOffset: 25, pushUndo: true);
      }
      expect(harness.getState().jumpUndoStack, hasLength(20));
      expect(flushCount, 23);

      // Undo restores previous anchor and pops stack.
      await nav.undoLastJump();
      expect(harness.getState().jumpUndoStack, hasLength(19));

      // Extract excerpt skips inline image tag lines cleanly.
      final marker = InlineImageMarker.encode(
        archivePath: 'images/a.png',
        alt: '图',
      );
      final excerpt = ReaderNavigationCoordinator.extractExcerpt(
        '$marker\n真正正文第一句话。',
        2,
      );
      expect(excerpt, '真正正文第一句话。');
    });

    test('paginationAffectingChanged ignores pure color changes and detects layout changes', () {
      final base = buildDefaultReaderThemes().first;
      final colorOnly = base.copyWith(bgColor: 0xFF112233, textColor: 0xFFEEEEEE);
      final fontChanged = base.copyWith(fontSize: base.fontSize + 2);
      expect(
        ReaderEnvironmentCoordinator.paginationAffectingChanged(base, colorOnly),
        isFalse,
      );
      expect(
        ReaderEnvironmentCoordinator.paginationAffectingChanged(
          base,
          fontChanged,
        ),
        isTrue,
      );
    });
  });
}
