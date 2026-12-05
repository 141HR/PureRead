import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/app/router.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/update/app_update_providers.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/presentation/reader/reader_page.dart';

class _RouterTestBookRepo implements BookRepository {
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

class _RouterTestThemeRepo implements ThemeRepository {
  @override
  Stream<List<ReaderTheme>> watchThemes() =>
      Stream<List<ReaderTheme>>.value(buildDefaultReaderThemes());

  @override
  Future<List<ReaderTheme>> listThemes() async => buildDefaultReaderThemes();

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => null;

  @override
  Future<void> saveTheme(ReaderTheme theme) async {}

  @override
  Future<void> deleteTheme(String themeId) async {}

  @override
  Future<AppSetting?> getSetting(String key) async => null;

  @override
  Future<List<AppSetting>> listSettings() async => const <AppSetting>[];

  @override
  Future<void> saveSetting(AppSetting setting) async {}
}

class _RouterTestSourceRepo implements SourceRepository {
  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(const <BookSource>[]);

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async =>
      const <BookSource>[];

  @override
  Future<BookSource?> getSourceById(String sourceId) async => null;

  @override
  Future<void> saveSource(BookSource source) async {}

  @override
  Future<void> saveSources(List<BookSource> sources) async {}

  @override
  Future<void> deleteSource(String sourceId) async {}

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

class _RouterTestPlatformBridge implements PlatformBridge {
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

void main() {
  testWidgets(
    'routerProvider disposes GoRouter cleanly on ProviderContainer.dispose()',
    (tester) async {
      final container = ProviderContainer();
      final router = container.read(routerProvider);

      void noop() {}
      router.routerDelegate.addListener(noop);
      router.routerDelegate.removeListener(noop);

      container.dispose();

      expect(
        () => router.routerDelegate.addListener(noop),
        throwsA(isA<FlutterError>()),
      );
    },
  );

  testWidgets(
    'AppRoutes.readerForBook encodes special characters and GoRouter decodes pathParameters["bookId"]',
    (tester) async {
      const rawBookId = 'a/b?c#d%e';
      final encodedLocation = AppRoutes.readerForBook(rawBookId);
      expect(encodedLocation, '/reader/a%2Fb%3Fc%23d%25e');

      final tempDir = Directory.systemTemp.createTempSync('pureread_router_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final container = ProviderContainer(
        overrides: [
          bookRepositoryProvider.overrideWithValue(_RouterTestBookRepo()),
          themeRepositoryProvider.overrideWithValue(_RouterTestThemeRepo()),
          sourceRepositoryProvider.overrideWithValue(_RouterTestSourceRepo()),
          platformBridgeProvider.overrideWithValue(_RouterTestPlatformBridge()),
          updatesCacheDirProvider.overrideWithValue(() async => tempDir),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      final match = router.configuration.findMatch(Uri.parse(encodedLocation));
      expect(match.pathParameters['bookId'], rawBookId);

      router.go(encodedLocation);
      await tester.pumpAndSettle();

      final readerFinder = find.byType(ReaderPage);
      expect(readerFinder, findsOneWidget);
      expect(tester.widget<ReaderPage>(readerFinder).bookId, rawBookId);
    },
  );
}
