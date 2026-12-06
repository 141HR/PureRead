import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pureread/app/providers.dart';
import 'package:pureread/application/backup/backup.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/m2_providers.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/application/update/update.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/database/drift_backup_repository.dart';
import 'package:pureread/infrastructure/platform/platform_bridge.dart';
import 'package:pureread/infrastructure/storage/storage.dart';
import 'package:pureread/presentation/bookshelf/bookshelf_page.dart';
import 'package:pureread/presentation/explore/explore_page.dart';
import 'package:pureread/presentation/settings/settings_page.dart';
import 'package:pureread/presentation/sources/sources_page.dart';

class _SmokeBookRepo implements BookRepository {
  _SmokeBookRepo([this.books = const <Book>[]]);

  final List<Book> books;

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

class _SmokeSourceRepo implements SourceRepository {
  _SmokeSourceRepo(this._sources);

  final List<BookSource> _sources;

  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(_sources);

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async {
    if (!enabledOnly) return _sources;
    return _sources.where((s) => s.enabled).toList(growable: false);
  }

  @override
  Future<BookSource?> getSourceById(String sourceId) async {
    for (final s in _sources) {
      if (s.id == sourceId) return s;
    }
    return null;
  }

  @override
  Future<void> saveSource(BookSource source) async {}

  @override
  Future<void> saveSources(List<BookSource> list) async {}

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

class _SmokeExploreProvider implements ExplorableBookProvider {
  _SmokeExploreProvider(this.source);

  final BookSource source;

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
        ExploreCategory(title: '玄幻榜', url: '/rank/xuanhuan/{{page}}'),
      ],
      trace: const SourceDebugTrace(step: 'explore_categories', elapsedMs: 1),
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
          title: '烟花测试书',
          author: '烟花作者',
          latestChapterTitle: '第1章',
        ),
      ],
      trace: const SourceDebugTrace(step: 'explore', elapsedMs: 1),
    );
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async => (
    items: const <BookSearchItem>[],
    trace: const SourceDebugTrace(step: 'search', elapsedMs: 1),
  );

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async => (
    detail: BookDetail(
      sourceId: source.id,
      providerType: ProviderType.legado,
      bookUrl: bookUrl,
      tocUrl: '$bookUrl/toc',
      title: '烟花测试书',
      author: '烟花作者',
      intro: '烟花详情',
    ),
    trace: const SourceDebugTrace(step: 'detail', elapsedMs: 1),
  );

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async => (
    chapters: const <ChapterMeta>[],
    trace: const SourceDebugTrace(step: 'toc', elapsedMs: 1),
  );

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async => (
    content: ChapterContent(
      chapterIndex: 0,
      title: chapter.title,
      rawText: '正文',
      fetchedAt: DateTime.utc(2026, 12, 6),
    ),
    trace: const SourceDebugTrace(step: 'content', elapsedMs: 1),
  );
}

class _SmokeProviderFactory implements BookProviderFactoryGateway {
  @override
  BookProvider createProvider(BookSource source) =>
      _SmokeExploreProvider(source);
}

class _SmokeThemeRepo implements ThemeRepository {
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

class _SmokePlatformBridge implements PlatformBridge {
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

class _SmokeBackupRepo implements BackupRepository {
  @override
  Future<String> exportBackup(
    String targetArchivePath, {
    bool includeCustomFonts = true,
  }) async => targetArchivePath;

  @override
  Future<BackupManifest> inspectBackup(String archivePath) async => BackupManifest(
    formatVersion: 1,
    appVersion: kFallbackAppVersion,
    schemaVersion: 1,
    exportedAt: DateTime.utc(2026, 12, 6),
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

class _SmokeCacheGateway implements CacheManagementGateway {
  @override
  Future<int> clearChapterCache() async => 0;

  @override
  Future<CacheStats> getCacheStats() async =>
      const CacheStats(chapterCacheBytes: 0, cachedFileCount: 0);
}

class _SmokeFontGateway implements FontLoaderGateway {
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

class _SmokeUpdateRepo implements AppUpdateRepository {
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
  }) => throw UnimplementedError();

  @override
  Future<AppUpdateRelease> fetchLatestRelease({
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    CancellationToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<Map<String, String>> fetchSha256Checksums(
    AppUpdateAsset checksumAsset, {
    UpdateMirrorSettings mirrorSettings = const UpdateMirrorSettings(),
    List<String> downloadProxies = const <String>[],
    CancellationToken? cancelToken,
  }) => throw UnimplementedError();
}

class _ConfigurableUpdateBridge implements AppUpdatePlatformBridge {
  _ConfigurableUpdateBridge({
    this.runtimeInfo,
    this.error,
  });

  final AppRuntimeInfo? runtimeInfo;
  final Object? error;

  @override
  Future<AppRuntimeInfo> getRuntimeInfo() async {
    if (error != null) throw error!;
    return runtimeInfo ?? AppRuntimeInfo.fallback();
  }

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

Future<AppPathResolver> _createTempResolver(Directory tempDir, String name) {
  final root = p.join(tempDir.path, name);
  return AppPathResolver.resolve(
    executablePath: p.join(root, 'pureread.exe'),
    isWindowsOverride: false,
    supportDirProvider: () async => Directory(p.join(root, 'support')),
    cacheDirProvider: () async => Directory(p.join(root, 'cache')),
  );
}

void main() {
  final now = DateTime.utc(2026, 12, 6, 10, 0);
  final sampleSource = BookSource(
    id: 'smoke_src',
    name: '烟花书源',
    baseUrl: 'https://smoke.example.com',
    engineType: SourceEngineType.legado,
    enabled: true,
    weight: 10,
    groupName: '精品',
    rawDefinition:
        '{"bookSourceName":"烟花书源","exploreUrl":"玄幻榜::/rank/xuanhuan/{{page}}"}',
    createdAt: now,
    updatedAt: now,
    lastCheckStatus: SourceCheckStatus.ok,
  );

  testWidgets('Decomposed SourcesPage renders all tabs cleanly', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(
            _SmokeSourceRepo(<BookSource>[sampleSource]),
          ),
          bookRepositoryProvider.overrideWithValue(_SmokeBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(
            _SmokeProviderFactory(),
          ),
        ],
        child: const MaterialApp(home: SourcesPage()),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();

    expect(find.text('烟花书源'), findsOneWidget);

    await tester.tap(find.text('书源调试台'));
    await tester.pumpAndSettle();
    expect(find.text('1. 搜索 (search)'), findsOneWidget);

    await tester.tap(find.text('正文净化规则'));
    await tester.pumpAndSettle();
    expect(find.text('实时净化预览 (ContentSanitizer)'), findsOneWidget);
  });

  testWidgets('Decomposed BookshelfPage renders grid & list views cleanly', (
    tester,
  ) async {
    final sampleBook = Book(
      id: 'smoke_book',
      providerType: ProviderType.localTxt,
      sourceId: 'local_txt',
      title: '分解书架测试书',
      author: '测试作者',
      totalChapters: 12,
      createdAt: now,
      updatedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bookRepositoryProvider.overrideWithValue(
            _SmokeBookRepo(<Book>[sampleBook]),
          ),
          themeRepositoryProvider.overrideWithValue(_SmokeThemeRepo()),
          platformBridgeProvider.overrideWithValue(_SmokePlatformBridge()),
        ],
        child: const MaterialApp(home: BookshelfPage()),
      ),
    );
    await tester.pump();
    await tester.pump();

    // Grid mode with no coverPath renders placeholder cover art title + card title.
    expect(find.text('分解书架测试书'), findsNWidgets(2));
    await tester.tap(find.byTooltip('切换列表视图'));
    await tester.pump();
    // List mode compact cover renders single-character initial + single list title.
    expect(find.text('分解书架测试书'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Decomposed ExplorePage renders sources, categories, and items', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(
            _SmokeSourceRepo(<BookSource>[sampleSource]),
          ),
          bookRepositoryProvider.overrideWithValue(_SmokeBookRepo()),
          bookProviderFactoryProvider.overrideWithValue(
            _SmokeProviderFactory(),
          ),
        ],
        child: const MaterialApp(home: ExplorePage()),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();

    expect(find.text('玄幻榜'), findsOneWidget);
    expect(find.text('烟花测试书'), findsOneWidget);
  });

  testWidgets('Decomposed SettingsPage renders backup and about sections', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupRepositoryProvider.overrideWithValue(_SmokeBackupRepo()),
          cacheManagementGatewayProvider.overrideWithValue(
            _SmokeCacheGateway(),
          ),
          platformBridgeProvider.overrideWithValue(_SmokePlatformBridge()),
          themeRepositoryProvider.overrideWithValue(_SmokeThemeRepo()),
          fontLoaderGatewayProvider.overrideWithValue(_SmokeFontGateway()),
          appUpdateRepositoryProvider.overrideWithValue(_SmokeUpdateRepo()),
          appUpdatePlatformBridgeProvider.overrideWithValue(
            _ConfigurableUpdateBridge(
              runtimeInfo: AppRuntimeInfo(
                version: AppVersion.parse('0.8.0+42'),
                rawVersion: '0.8.0+42',
                platform: AppTargetPlatform.windows,
                supportedAbis: const <String>['x64'],
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();

    expect(find.text('本地整库备份与恢复'), findsOneWidget);
    expect(find.text('关于 PureRead（净读）'), findsOneWidget);
    expect(find.text('v0.8.0+42 (x64)'), findsOneWidget);
  });

  test(
    'resolveRuntimeAppVersion and bootstrapPureReadRuntime propagate runtime appVersion to DriftBackupRepository and backup manifest',
    () async {
      final tempDir = Directory.systemTemp.createTempSync('pureread_w5_ver_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final resolver = await _createTempResolver(tempDir, 'runtime');
      final customBridge = _ConfigurableUpdateBridge(
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.8.0+42'),
          rawVersion: '0.8.0+42',
          platform: AppTargetPlatform.windows,
          supportedAbis: const <String>['x64'],
        ),
      );
      expect(await resolveRuntimeAppVersion(customBridge), '0.8.0+42');

      final blankRawBridge = _ConfigurableUpdateBridge(
        runtimeInfo: AppRuntimeInfo(
          version: AppVersion.parse('0.9.1'),
          rawVersion: '   ',
          platform: AppTargetPlatform.windows,
        ),
      );
      expect(await resolveRuntimeAppVersion(blankRawBridge), '0.9.1');

      final failingBridge = _ConfigurableUpdateBridge(
        error: StateError('bridge unavailable'),
      );
      expect(
        await resolveRuntimeAppVersion(failingBridge),
        kFallbackAppVersion,
      );

      final runtime = await bootstrapPureReadRuntime(
        pathResolver: resolver,
        useBackgroundDatabaseIsolate: false,
        appUpdateBridge: customBridge,
      );
      addTearDown(runtime.dispose);

      expect(runtime.backupRepository.appVersion, '0.8.0+42');

      final archivePath = p.join(tempDir.path, 'propagated.pureread.zip');
      await runtime.backupRepository.exportBackup(archivePath);
      final manifest = await runtime.backupRepository.inspectBackup(
        archivePath,
      );
      expect(manifest.appVersion, '0.8.0+42');

      final fallbackResolver = await _createTempResolver(tempDir, 'fallback');
      final fallbackRuntime = await bootstrapPureReadRuntime(
        pathResolver: fallbackResolver,
        useBackgroundDatabaseIsolate: false,
        appUpdateBridge: failingBridge,
      );
      addTearDown(fallbackRuntime.dispose);
      expect(fallbackRuntime.backupRepository.appVersion, kFallbackAppVersion);

      final defaultRepo = DriftBackupRepository(
        fallbackRuntime.database,
        fallbackResolver,
      );
      expect(defaultRepo.appVersion, kFallbackAppVersion);
    },
  );
}
