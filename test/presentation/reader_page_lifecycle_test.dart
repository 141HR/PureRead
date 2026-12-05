import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/reader/auto_read_controller.dart';
import 'package:pureread/application/reader/epub_image_cache.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/presentation/reader/reader_page.dart';

class _SpyEpubImageCache extends EpubImageCache {
  _SpyEpubImageCache({required super.imageReader, super.imageDecoder});

  int disposeCalls = 0;

  @override
  void dispose() {
    disposeCalls++;
    super.dispose();
  }
}

class _TestBookRepo implements BookRepository {
  _TestBookRepo(this.book, this.chapters);

  Book book;
  final List<ChapterMeta> chapters;
  ReadingProgress? progress;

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
  Future<void> saveBook(Book b) async => book = b;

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
  Future<void> saveProgress(ReadingProgress p) async => progress = p;

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      const <Bookmark>[];

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {}

  @override
  Future<void> deleteBookmark(String bookmarkId) async {}
}

class _TestThemeRepo implements ThemeRepository {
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

class _TestPlatformBridge implements PlatformBridge {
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
  Stream<VolumeKeyDirection> get volumeKeyEvents =>
      const Stream<VolumeKeyDirection>.empty();

  @override
  Future<void> setImmersiveMode(bool enabled) async {
    immersiveCalls.add(enabled);
  }

  @override
  Future<void> bossKeyHide() async {}
}

class _SharedViewerWatcher extends ConsumerWidget {
  const _SharedViewerWatcher();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(epubImageCacheProvider);
    return const SizedBox.shrink();
  }
}

Future<ui.Image> _createSolidTestImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 4, 4),
    Paint()..color = const Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(4, 4);
  picture.dispose();
  return image;
}

void main() {
  group('ReaderPage lifecycle & keepScreenOn coordination', () {
    late _TestBookRepo bookRepo;
    late _TestThemeRepo themeRepo;
    late _TestPlatformBridge platformBridge;
    late Book book;

    setUp(() {
      final now = DateTime.utc(2026, 12, 1);
      book = Book(
        id: 'novel-life',
        providerType: ProviderType.localTxt,
        title: 'Lifecycle Novel',
        totalChapters: 2,
        createdAt: now,
        updatedAt: now,
      );
      bookRepo = _TestBookRepo(book, <ChapterMeta>[
        ChapterMeta(
          bookId: 'novel-life',
          chapterIndex: 0,
          title: 'Chapter 1',
          updatedAt: now,
        ),
        ChapterMeta(
          bookId: 'novel-life',
          chapterIndex: 1,
          title: 'Chapter 2',
          updatedAt: now,
        ),
      ]);
      themeRepo = _TestThemeRepo();
      platformBridge = _TestPlatformBridge();
    });

    testWidgets(
      'exiting ReaderPage does not dispose shared epubImageCacheProvider',
      (tester) async {
        final testImage = await _createSolidTestImage();
        addTearDown(testImage.dispose);

        final spyCache = _SpyEpubImageCache(
          imageReader: (_, _) async => Uint8List.fromList(<int>[1, 2, 3, 4]),
          imageDecoder: (_) async => testImage.clone(),
        );
        addTearDown(spyCache.dispose);

        await spyCache.loadImage(book, 'images/cover.png');
        expect(spyCache.cachedCount, 1);

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              bookRepositoryProvider.overrideWithValue(bookRepo),
              themeRepositoryProvider.overrideWithValue(themeRepo),
              platformBridgeProvider.overrideWithValue(platformBridge),
              epubImageCacheProvider.overrideWithValue(spyCache),
              localTxtChapterReaderProvider.overrideWithValue(
                (_, ch) async => '正文内容第${ch.chapterIndex}章。' * 10,
              ),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              home: Scaffold(
                body: Column(
                  children: <Widget>[
                    const _SharedViewerWatcher(),
                    ElevatedButton(
                      onPressed: () {
                        unawaited(
                          navKey.currentState!.push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  const ReaderPage(bookId: 'novel-life'),
                            ),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);

        // Pop ReaderPage while _SharedViewerWatcher still uses the shared cache.
        navKey.currentState!.pop();
        await tester.pumpAndSettle();

        expect(find.byType(ReaderPage), findsNothing);
        expect(spyCache.disposeCalls, 0);
        expect(spyCache.getCached(book.id, 'images/cover.png'), isNotNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'exiting ReaderPage never leaves keepScreenOn enabled even when session keepScreenOn=true and autoRead was active',
      (tester) async {
        final now = DateTime.utc(2026, 12, 1);
        await themeRepo.saveSetting(
          AppSetting(
            key: 'reader_keep_screen_on',
            value: 'true',
            updatedAt: now,
          ),
        );

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              bookRepositoryProvider.overrideWithValue(bookRepo),
              themeRepositoryProvider.overrideWithValue(themeRepo),
              platformBridgeProvider.overrideWithValue(platformBridge),
              localTxtChapterReaderProvider.overrideWithValue(
                (_, ch) async => '正文内容第${ch.chapterIndex}章。' * 40,
              ),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () {
                      unawaited(
                        Navigator.of(context).push<void>(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                const ReaderPage(bookId: 'novel-life'),
                          ),
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderPage), findsOneWidget);
        expect(platformBridge.keepScreenOnCalls.last, isTrue);

        // Start Auto-Read so _autoReadKeepScreenOnApplied becomes true while
        // _lastSessionKeepScreenOn is also true.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(ReaderPage)),
          listen: false,
        );
        container.read(autoReadControllerProvider.notifier).start();
        await tester.pump();

        // Pause Auto-Read mid-session -> still restores sessionKeepScreenOn=true.
        container.read(autoReadControllerProvider.notifier).pause();
        await tester.pump();
        expect(platformBridge.keepScreenOnCalls.last, isTrue);

        // Resume Auto-Read, then exit via Navigator.pop().
        container.read(autoReadControllerProvider.notifier).resume();
        await tester.pump();

        navKey.currentState!.pop();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ReaderPage), findsNothing);
        expect(platformBridge.keepScreenOnCalls, isNotEmpty);
        expect(platformBridge.keepScreenOnCalls.last, isFalse);

        // Also verify unmounting the entire ProviderScope with Auto-Read + keepScreenOn active
        // (where container disposes synchronously alongside widget unmount) ends with false.
        platformBridge.keepScreenOnCalls.clear();
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final container2 = ProviderScope.containerOf(
          tester.element(find.byType(ReaderPage)),
          listen: false,
        );
        container2.read(autoReadControllerProvider.notifier).start();
        await tester.pump();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(platformBridge.keepScreenOnCalls, isNotEmpty);
        expect(platformBridge.keepScreenOnCalls.last, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
