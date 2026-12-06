import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/reader/auto_read_state.dart';
import 'package:pureread/application/reader/epub_image_cache.dart';
import 'package:pureread/application/reader/reader_session_controller.dart';
import 'package:pureread/application/reader/reader_session_state.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/reader/tts_controller.dart';
import 'package:pureread/application/reader/tts_state.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/reader_engine/paginator_impl.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/infrastructure/tts/tts.dart';
import 'package:pureread/presentation/reader/reader_auto_read_overlay.dart';
import 'package:pureread/presentation/reader/reader_page.dart';
import 'package:pureread/presentation/reader/reader_page_painter.dart';
import 'package:pureread/presentation/reader/reader_page_turn_view.dart';
import 'package:pureread/presentation/reader/reader_settings_sheet.dart';
import 'package:pureread/presentation/reader/reader_toc_drawer.dart';
import 'package:pureread/presentation/reader/reader_tts_bar.dart';

class _TrackingBookRepo implements BookRepository {
  _TrackingBookRepo(this.book, this.chapters);

  Book book;
  final List<ChapterMeta> chapters;
  ReadingProgress? progress;
  int saveBookCalls = 0;
  int saveProgressCalls = 0;

  @override
  Stream<List<Book>> watchBooks({String? groupId}) =>
      Stream<List<Book>>.value(<Book>[book]);

  @override
  Future<List<Book>> listBooks({String? groupId}) async => <Book>[book];

  @override
  Future<Book?> getBookById(String bookId) async =>
      book.id == bookId ? book : null;

  @override
  Future<Book?> findBySourceAndUrl(
    String sourceId,
    String originBookUrl,
  ) async => null;

  @override
  Future<void> saveBook(Book b) async {
    saveBookCalls++;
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
  Future<ChapterMeta?> getChapter(String bookId, int chapterIndex) async =>
      chapters[chapterIndex];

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
  Future<ReadingProgress?> getProgress(String bookId) async => progress;

  @override
  Future<void> saveProgress(ReadingProgress p) async {
    saveProgressCalls++;
    progress = p;
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      const <Bookmark>[];

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {}

  @override
  Future<void> deleteBookmark(String bookmarkId) async {}
}

class _FakeThemeRepo implements ThemeRepository {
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
  Future<void> saveTheme(ReaderTheme theme) async => themes[theme.id] = theme;

  @override
  Future<void> deleteTheme(String themeId) async => themes.remove(themeId);

  @override
  Future<AppSetting?> getSetting(String key) async => settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async =>
      settings[setting.key] = setting;
}

class _FakePlatformBridge implements PlatformBridge {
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

class _TestEpubImageCache extends EpubImageCache {
  _TestEpubImageCache() : super(imageReader: (_, _) async => null);

  void pingListeners() => notifyListeners();
}

class _FakeTtsEngine implements TtsEngine {
  final StreamController<TtsEvent> _events =
      StreamController<TtsEvent>.broadcast();

  @override
  Future<TtsInitResult> initialize() async =>
      const TtsInitResult(available: true, engine: 'fake');

  @override
  Future<List<TtsEngineInfo>> getEngines() async => const <TtsEngineInfo>[
    TtsEngineInfo(id: 'fake', label: 'Fake', isDefault: true),
  ];

  @override
  Future<bool> setEngine(String engineId) async => true;

  @override
  Future<List<TtsVoiceInfo>> getVoices() async => const <TtsVoiceInfo>[
    TtsVoiceInfo(id: 'zh_1', name: '晓晓', locale: 'zh-CN'),
  ];

  @override
  Future<bool> setVoice(String voiceId) async => true;

  @override
  Future<void> setSpeechRate(double rate) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<bool> speak({
    required String text,
    required String utteranceId,
    String? bookTitle,
    String? chapterTitle,
  }) async => true;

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

class _BuildCounterBox extends StatelessWidget {
  const _BuildCounterBox({
    required this.onBuild,
    required this.label,
  });

  final VoidCallback onBuild;
  final String label;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return ColoredBox(
      color: const Color(0xFFF7F4EC),
      child: Center(child: Text(label)),
    );
  }
}

List<PageSlice> _samplePages({int count = 4}) {
  return List<PageSlice>.generate(count, (i) {
    final start = i * 10;
    return PageSlice(
      chapterIndex: 0,
      pageIndex: i,
      startCharOffset: start,
      endCharOffset: start + 10,
      lines: <LayoutLine>[
        LayoutLine(
          text: '第${i + 1}页正文内容测试。',
          startCharOffset: start,
          endCharOffset: start + 10,
          x: 0,
          y: 0,
          width: 180,
          height: 28,
          charXOffsets: const <double>[
            0,
            18,
            36,
            54,
            72,
            90,
            108,
            126,
            144,
            162,
          ],
        ),
      ],
    );
  });
}

void main() {
  group('ReaderPagePainter pre-baked grain & 4096-entry glyph cache', () {
    setUp(ReaderPagePainter.debugResetCaches);
    tearDown(ReaderPagePainter.debugResetCaches);

    test('bakes at most one 192x192 tile per luminance tier and paints single-column grain', () {
      const config = PaginationConfig(
        columnWidth: 360,
        columnHeight: 600,
        columnCount: 1,
        fontSize: 18,
      );
      final page = _samplePages(count: 1).single;

      for (final (bg, expectedTiles) in const <(Color, int)>[
        (Color(0xFF000000), 1), // OLED (< 0.02 luminance)
        (Color(0xFF3E4246), 2), // Mid-dark (0.02 <= luminance < 0.3)
        (Color(0xFFF7F4EC), 3), // Light (>= 0.3 luminance)
        (Color(0xFFE3EDCD), 3), // Another light -> reuses light tier
      ]) {
        final enhanced = ReaderPagePainter(
          config: config,
          leftPage: page,
          backgroundColor: bg,
          textColor: const Color(0xFF2C2A26),
          secondaryTextColor: const Color(0xFF78736A),
          enablePaperGrain: true,
          enableSpineShadow: false,
        );
        final plain = ReaderPagePainter(
          config: config,
          leftPage: page,
          backgroundColor: bg,
          textColor: const Color(0xFF2C2A26),
          secondaryTextColor: const Color(0xFF78736A),
          enablePaperGrain: false,
          enableSpineShadow: false,
        );

        final recEnhanced = ui.PictureRecorder();
        enhanced.paint(Canvas(recEnhanced), const Size(420, 700));
        final picEnhanced = recEnhanced.endRecording();

        final recPlain = ui.PictureRecorder();
        plain.paint(Canvas(recPlain), const Size(420, 700));
        final picPlain = recPlain.endRecording();

        expect(ReaderPagePainter.debugPaperGrainTileCount, expectedTiles);
        expect(
          picEnhanced.approximateBytesUsed,
          greaterThan(picPlain.approximateBytesUsed),
        );

        picEnhanced.dispose();
        picPlain.dispose();
      }
    });

    test('expands glyph cache to 4096 entries with style buckets and disposes LRU evictions', () {
      expect(ReaderPagePainter.debugGlyphCacheMaxEntries, 4096);

      const config = PaginationConfig(
        columnWidth: 500,
        columnHeight: 800,
        columnCount: 1,
        fontSize: 18,
      );

      // Build synthetic slice containing > 4096 unique glyphs across lines.
      const totalGlyphs = 4200;
      const chunkLen = 50;
      final lines = <LayoutLine>[];
      var offset = 0;
      while (offset < totalGlyphs) {
        final end = (offset + chunkLen).clamp(0, totalGlyphs);
        final len = end - offset;
        final text = String.fromCharCodes(
          List<int>.generate(len, (k) => 0x4E00 + offset + k),
        );
        lines.add(
          LayoutLine(
            text: text,
            startCharOffset: offset,
            endCharOffset: end,
            x: 0,
            y: 0,
            width: len * 18.0,
            height: 24,
            isChapterTitle: offset == 0,
            charXOffsets: List<double>.generate(len, (k) => k * 18.0),
          ),
        );
        offset = end;
      }

      final page = PageSlice(
        chapterIndex: 0,
        pageIndex: 0,
        startCharOffset: 0,
        endCharOffset: totalGlyphs,
        lines: lines,
      );

      final painter = ReaderPagePainter(
        config: config,
        leftPage: page,
        backgroundColor: const Color(0xFFF7F4EC),
        textColor: const Color(0xFF2C2A26),
        secondaryTextColor: const Color(0xFF78736A),
        headerText: 'Header',
        footerLeftText: '1 / 1',
        footerRightText: '100%',
      );

      final rec = ui.PictureRecorder();
      painter.paint(Canvas(rec), const Size(520, 820));
      final pic = rec.endRecording();
      pic.dispose();

      // Bounded strictly at 4096 with 2 style buckets (title + regular).
      expect(ReaderPagePainter.debugGlyphCacheLength, 4096);
      expect(ReaderPagePainter.debugGlyphStyleBucketCount, 2);
    });
  });

  group('ReaderPageTurnView RepaintBoundary & SliverFixedExtentList', () {
    testWidgets('wraps slide and cover animated pages with RepaintBoundary', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.reset);

      const config = PaginationConfig(columnWidth: 380, columnHeight: 700);
      final pages = _samplePages(count: 4);

      for (final mode in const <PageTurnMode>[
        PageTurnMode.slide,
        PageTurnMode.cover,
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ReaderPageTurnView(
                mode: mode,
                columnCount: 1,
                config: config,
                pages: pages,
                currentPageIndex: 0,
                currentChapterIndex: 0,
                canGoPrev: false,
                canGoNext: true,
                backgroundColor: const Color(0xFFF7F4EC),
                textColor: const Color(0xFF2C2A26),
                secondaryTextColor: const Color(0xFF78736A),
                showOverlay: false,
                onNextPage: () async {},
                onPrevPage: () async {},
                onToggleOverlay: () {},
                onScrollOffsetChanged: (_) {},
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(const Offset(300, 380));
        await gesture.moveBy(const Offset(-30, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(-90, 0));
        await tester.pump();

        final boundaries = find.descendant(
          of: find.byType(ReaderPageTurnView),
          matching: find.byType(RepaintBoundary),
        );
        expect(boundaries, findsAtLeastNWidgets(2));

        await gesture.up();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('scroll mode uses SliverFixedExtentList without per-item LayoutBuilder', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(960, 760);
      addTearDown(tester.view.reset);

      const config = PaginationConfig(
        columnWidth: 400,
        columnHeight: 620,
        columnCount: 2,
      );
      final pages = _samplePages(count: 6);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderPageTurnView(
              mode: PageTurnMode.scroll,
              columnCount: 2,
              config: config,
              pages: pages,
              currentPageIndex: 0,
              currentChapterIndex: 0,
              canGoPrev: true,
              canGoNext: true,
              backgroundColor: const Color(0xFFF7F4EC),
              textColor: const Color(0xFF2C2A26),
              secondaryTextColor: const Color(0xFF78736A),
              showOverlay: false,
              onNextPage: () async {},
              onPrevPage: () async {},
              onToggleOverlay: () {},
              onScrollOffsetChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.byType(CustomScrollView), findsOneWidget);
      final sliverListFinder = find.byType(SliverFixedExtentList);
      expect(sliverListFinder, findsOneWidget);
      final sliverList = tester.widget<SliverFixedExtentList>(sliverListFinder);
      expect(sliverList.itemExtent, closeTo(620.0 + 24.0, 0.01));

      // No per-item LayoutBuilder inside SliverFixedExtentList.
      expect(
        find.descendant(
          of: sliverListFinder,
          matching: find.byType(LayoutBuilder),
        ),
        findsNothing,
      );
    });
  });

  group('ReaderAutoReadOverlay RepaintBoundary & child hoisting', () {
    testWidgets('does not rebuild static current/next page children on animation frames', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(tester.view.reset);

      var currentBuilds = 0;
      var nextBuilds = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 800,
              child: ReaderAutoReadOverlay(
                currentPageChild: _BuildCounterBox(
                  onBuild: () => currentBuilds++,
                  label: '当前页',
                ),
                nextPageChild: _BuildCounterBox(
                  onBuild: () => nextBuilds++,
                  label: '下一页',
                ),
                state: const AutoReadState(
                  mode: AutoReadMode.scroll,
                  status: AutoReadStatus.running,
                  scrollSeconds: 10,
                ),
                canGoNext: true,
                accentColor: const Color(0xFF4A6B53),
                dividerColor: const Color(0xFF78736A),
                onAdvancePage: () async {},
                onToggleControls: () {},
              ),
            ),
          ),
        ),
      );

      expect(currentBuilds, 1);
      expect(nextBuilds, 1);
      expect(
        find.descendant(
          of: find.byType(ReaderAutoReadOverlay),
          matching: find.byType(RepaintBoundary),
        ),
        findsAtLeastNWidgets(2),
      );

      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(currentBuilds, 1);
      expect(nextBuilds, 1);
    });
  });

  group('ReaderSettingsSheet & ReaderTocDrawer rebuild optimizations', () {
    testWidgets('debounces slider repagination and persists theme only on onChangeEnd', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 780);
      addTearDown(tester.view.reset);

      final themes = buildDefaultReaderThemes();
      var activeTheme = themes.first;
      final previewUpdates = <ReaderTheme>[];
      final persistUpdates = <ReaderTheme>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ReaderSettingsSheet(
                  state: ReaderSessionState(
                    bookId: 'b1',
                    isLoading: false,
                    availableThemes: themes,
                    activeTheme: activeTheme,
                  ),
                  onSelectTheme: (_) async {},
                  onPreviewTheme: (next) async {
                    previewUpdates.add(next);
                    setState(() => activeTheme = next);
                  },
                  onUpdateTheme: (next) async {
                    persistUpdates.add(next);
                    setState(() => activeTheme = next);
                  },
                  onImportCustomFont: () async {},
                  onToggleKeepScreenOn: () async {},
                  onToggleVolumeKeyPaging: () async {},
                  onToggleSafeArea: () async {},
                  onToggleImmersive: () async {},
                );
              },
            ),
          ),
        ),
      );

      final sliderFinder = find.byType(Slider).first;
      final center = tester.getCenter(sliderFinder);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 16));

      // No SQLite persistence or eager per-tick repagination during rapid ticks.
      expect(persistUpdates, isEmpty);
      expect(previewUpdates, isEmpty);

      // Pause past 120ms debounce -> triggers preview repagination without persistence.
      await tester.pump(const Duration(milliseconds: 140));
      expect(previewUpdates, hasLength(1));
      expect(persistUpdates, isEmpty);

      // Release -> persists once via onChangeEnd.
      await gesture.up();
      await tester.pumpAndSettle();
      expect(persistUpdates, hasLength(1));
    });

    testWidgets('ReaderTocDrawer memoizes filtered chapters cleanly across builds', (
      tester,
    ) async {
      final now = DateTime.utc(2026, 12, 5);
      final chapters = List<ChapterMeta>.generate(
        20,
        (i) => ChapterMeta(
          bookId: 'b1',
          chapterIndex: i,
          title: '第${i + 1}章 测试标题',
          updatedAt: now,
        ),
      );

      var currentIdx = 0;
      late StateSetter updateParent;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              updateParent = setState;
              return Scaffold(
                body: ReaderTocDrawer(
                  bookTitle: '测试书',
                  chapters: chapters,
                  currentChapterIndex: currentIdx,
                  isReversed: false,
                  onToggleReverse: () {},
                  onSelectChapter: (_) {},
                ),
              );
            },
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), '第1');
      await tester.pump();
      expect(find.text('第1章 测试标题'), findsOneWidget);
      expect(find.text('第2章 测试标题'), findsNothing);

      // Rebuild with new currentChapterIndex while chapters/query unchanged.
      updateParent(() => currentIdx = 9);
      await tester.pump();
      expect(find.text('第1章 测试标题'), findsOneWidget);
      expect(find.text('第10章 测试标题'), findsOneWidget);
      expect(find.text('第2章 测试标题'), findsNothing);
    });
  });

  group('ReaderPage scoping & ReaderSessionController Wave 2/4 behavior', () {
    test('throttles books.lastReadAt during rapid turns while flushProgress writes final timestamp', () async {
      final now = DateTime.utc(2026, 12, 5);
      final bookRepo = _TrackingBookRepo(
        Book(
          id: 'b-throttle',
          providerType: ProviderType.localTxt,
          title: '节流测试',
          totalChapters: 2,
          createdAt: now,
          updatedAt: now,
        ),
        <ChapterMeta>[
          ChapterMeta(
            bookId: 'b-throttle',
            chapterIndex: 0,
            title: '第一章',
            updatedAt: now,
          ),
          ChapterMeta(
            bookId: 'b-throttle',
            chapterIndex: 1,
            title: '第二章',
            updatedAt: now,
          ),
        ],
      );
      final paginator = IncrementalTextPaginator();
      addTearDown(paginator.dispose);

      final container = ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(bookRepo),
          themeRepositoryProvider.overrideWithValue(_FakeThemeRepo()),
          platformBridgeProvider.overrideWithValue(_FakePlatformBridge()),
          readerPaginatorProvider.overrideWithValue(paginator),
          localTxtChapterReaderProvider.overrideWithValue(
            (_, ch) async => '测试章节${ch.chapterIndex}。' * 120,
          ),
        ],
      );
      final sub = container.listen(
        readerSessionControllerProvider('b-throttle'),
        (_, _) {},
      );
      addTearDown(() {
        sub.close();
        container.dispose();
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final controller = container.read(
        readerSessionControllerProvider('b-throttle').notifier,
      );
      controller.updateViewportSize(const Size(400, 700), debounce: false);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final initialSaveBookCalls = bookRepo.saveBookCalls;
      expect(bookRepo.saveProgressCalls, 0);

      // 3 rapid page turns, waiting 420ms after each so 350ms progress save fires.
      for (var i = 0; i < 3; i++) {
        await controller.nextPage();
        await Future<void>.delayed(const Duration(milliseconds: 420));
      }

      // ReadingProgress updated each time, while books.lastReadAt wrote at most once!
      expect(bookRepo.saveProgressCalls, 3);
      expect(bookRepo.saveBookCalls - initialSaveBookCalls, 1);

      // Explicit flushProgress always writes final books.lastReadAt.
      await controller.flushProgress();
      expect(bookRepo.saveProgressCalls, 4);
      expect(bookRepo.saveBookCalls - initialSaveBookCalls, 2);
    });

    test('cancels stale incremental pagination cleanly when jumping chapters', () async {
      final now = DateTime.utc(2026, 12, 5);
      final bookRepo = _TrackingBookRepo(
        Book(
          id: 'b-cancel',
          providerType: ProviderType.localTxt,
          title: '取消分页测试',
          totalChapters: 2,
          createdAt: now,
          updatedAt: now,
        ),
        <ChapterMeta>[
          ChapterMeta(
            bookId: 'b-cancel',
            chapterIndex: 0,
            title: '第一章',
            updatedAt: now,
          ),
          ChapterMeta(
            bookId: 'b-cancel',
            chapterIndex: 1,
            title: '第二章',
            updatedAt: now,
          ),
        ],
      );
      final paginator = IncrementalTextPaginator(frameBudgetMicros: 1);
      addTearDown(paginator.dispose);

      final container = ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(bookRepo),
          themeRepositoryProvider.overrideWithValue(_FakeThemeRepo()),
          platformBridgeProvider.overrideWithValue(_FakePlatformBridge()),
          readerPaginatorProvider.overrideWithValue(paginator),
          localTxtChapterReaderProvider.overrideWithValue(
            (_, ch) async => List<String>.generate(
              150,
              (i) => '第${ch.chapterIndex}章 第$i段：测试并发翻页增量取消。\n',
            ).join(),
          ),
        ],
      );
      final sub = container.listen(
        readerSessionControllerProvider('b-cancel'),
        (_, _) {},
      );
      addTearDown(() {
        sub.close();
        container.dispose();
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final controller = container.read(
        readerSessionControllerProvider('b-cancel').notifier,
      );
      controller.updateViewportSize(const Size(400, 700), debounce: false);
      await Future<void>.delayed(Duration.zero);

      // Supersede chapter 0 pagination immediately with chapter 1 jump.
      await controller.jumpToChapter(1);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final state = container.read(readerSessionControllerProvider('b-cancel'));
      expect(state.currentChapterIndex, 1);
      expect(state.errorMessage, isNull);
      expect(state.isPaginating, isFalse);
    });

    testWidgets('TTS 1-second sleep timer and seek slider drag do not rebuild ReaderPageTurnView', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.reset);

      final now = DateTime.utc(2026, 12, 5);
      final bookRepo = _TrackingBookRepo(
        Book(
          id: 'b-scope',
          providerType: ProviderType.localTxt,
          title: '作用域测试',
          totalChapters: 2,
          createdAt: now,
          updatedAt: now,
        ),
        <ChapterMeta>[
          ChapterMeta(
            bookId: 'b-scope',
            chapterIndex: 0,
            title: '第一章',
            updatedAt: now,
          ),
          ChapterMeta(
            bookId: 'b-scope',
            chapterIndex: 1,
            title: '第二章',
            updatedAt: now,
          ),
        ],
      );
      final fakeTts = _FakeTtsEngine();
      addTearDown(fakeTts.dispose);
      final testImageCache = _TestEpubImageCache();
      addTearDown(testImageCache.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bookRepositoryProvider.overrideWithValue(bookRepo),
            themeRepositoryProvider.overrideWithValue(_FakeThemeRepo()),
            platformBridgeProvider.overrideWithValue(_FakePlatformBridge()),
            ttsEngineProvider.overrideWithValue(fakeTts),
            epubImageCacheProvider.overrideWithValue(testImageCache),
            localTxtChapterReaderProvider.overrideWithValue(
              (_, ch) async => '第${ch.chapterIndex}章第一句。第二句。第三句。' * 25,
            ),
          ],
          child: const MaterialApp(home: ReaderPage(bookId: 'b-scope')),
        ),
      );
      await tester.pumpAndSettle();

      // Verify no ListenableBuilder wraps ReaderPage for EpubImageCache and
      // notifying EpubImageCache does not rebuild ReaderPageTurnView.
      expect(
        find.byWidgetPredicate(
          (w) => w is ListenableBuilder && w.listenable is EpubImageCache,
        ),
        findsNothing,
      );
      final turnViewBeforeCachePing = tester.widget<ReaderPageTurnView>(
        find.byType(ReaderPageTurnView),
      );
      testImageCache.pingListeners();
      await tester.pump();
      expect(
        identical(
          turnViewBeforeCachePing,
          tester.widget<ReaderPageTurnView>(find.byType(ReaderPageTurnView)),
        ),
        isTrue,
      );

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReaderPage)),
        listen: false,
      );
      final host = TtsReaderHost(
        loadChapterText: (_) async => '第一句。第二句。第三句。',
        navigateToPosition: (_, _) async {},
        getChapterTitle: (_) => '第一章',
        getChapterCount: () => 2,
      );
      await container
          .read(ttsControllerProvider.notifier)
          .start(
            bookId: 'b-scope',
            bookTitle: '作用域测试',
            host: host,
            chapterIndex: 0,
            chapterText: '第一句。第二句。第三句。',
          );
      container
          .read(ttsControllerProvider.notifier)
          .setSleepTimer(TtsSleepTimerMode.minutes15);
      await tester.pump();

      expect(find.byType(ReaderTtsBar), findsOneWidget);
      expect(find.text('15:00'), findsOneWidget);

      final turnViewBeforeTicks = tester.widget<ReaderPageTurnView>(
        find.byType(ReaderPageTurnView),
      );

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('14:57'), findsOneWidget);

      // ReaderPage did NOT rebuild on 1s sleepTimerRemainingSec ticks!
      final turnViewAfterTicks = tester.widget<ReaderPageTurnView>(
        find.byType(ReaderPageTurnView),
      );
      expect(identical(turnViewBeforeTicks, turnViewAfterTicks), isTrue);

      // Stop TTS cleanly so no periodic sleep timer remains pending at end of test.
      await container.read(ttsControllerProvider.notifier).stop();
      await tester.pump();

      // Open overlay and drag seek Slider -> ReaderPageTurnView does NOT rebuild.
      await tester.tapAt(tester.getCenter(find.byType(ReaderPageTurnView)));
      await tester.pumpAndSettle();

      final sliderFinder = find.byType(Slider);
      expect(sliderFinder, findsOneWidget);
      final turnViewBeforeDrag = tester.widget<ReaderPageTurnView>(
        find.byType(ReaderPageTurnView),
      );

      final gesture = await tester.startGesture(tester.getCenter(sliderFinder));
      await gesture.moveBy(const Offset(60, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();

      final turnViewDuringDrag = tester.widget<ReaderPageTurnView>(
        find.byType(ReaderPageTurnView),
      );
      expect(identical(turnViewBeforeDrag, turnViewDuringDrag), isTrue);

      await gesture.up();
      await tester.pumpAndSettle();
    });
  });
}
