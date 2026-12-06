import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/domain.dart';
import '../core_providers.dart';
import '../search/change_source_state.dart';
import 'chapter_preload_scheduler.dart';
import 'coordinators/chapter_loading_coordinator.dart';
import 'coordinators/reader_environment_coordinator.dart';
import 'coordinators/reader_navigation_coordinator.dart';
import 'coordinators/reader_pagination_coordinator.dart';
import 'coordinators/reader_progress_persister.dart';
import 'coordinators/reader_session_context.dart';
import 'reader_session_state.dart';
import 'reader_theme_x.dart';

const double kDualColumnBreakpoint =
    ReaderPaginationCoordinator.dualColumnBreakpoint;
const double kReaderColumnGap = ReaderPaginationCoordinator.readerColumnGap;

final readerSessionControllerProvider = NotifierProvider.autoDispose
    .family<ReaderSessionController, ReaderSessionState, String>(
      ReaderSessionController.new,
    );

/// Thin Riverpod facade coordinating chapter loading, anchor-preserving
/// pagination, navigation/bookmarks, debounced progress persistence, and
/// reader environment/hardware controls.
class ReaderSessionController extends Notifier<ReaderSessionState> {
  ReaderSessionController(this.bookId);

  final String bookId;

  bool _disposed = false;
  bool _initialized = false;
  late ReaderSessionState _snapshot;
  late ReaderSessionContext _ctx;
  late ReaderProgressPersister _persister;
  late ChapterLoadingCoordinator _loader;
  late ReaderPaginationCoordinator _pagination;
  late ReaderNavigationCoordinator _navigation;
  late ReaderEnvironmentCoordinator _environment;

  bool get _isAlive => !_disposed && ref.mounted;

  /// Whether this session controller has been disposed.
  bool get isDisposed => _disposed;

  void _commit(ReaderSessionState next) {
    if (!_isAlive) return;
    _snapshot = next;
    state = next;
  }

  @override
  ReaderSessionState build() {
    _disposed = false;
    _initialized = false;

    final bookRepo = ref.read(bookRepositoryProvider);
    final platform = ref.read(platformBridgeProvider);
    final defaultTheme = buildDefaultReaderThemes().first;

    final initial = ReaderSessionState(
      bookId: bookId,
      isLoading: true,
      activeTheme: defaultTheme,
    );
    _snapshot = initial;

    _ctx = ReaderSessionContext(
      bookId: bookId,
      isAlive: () => _isAlive,
      readState: () => state,
      commit: _commit,
    );

    _persister = ReaderProgressPersister(
      context: _ctx,
      readBookRepo: () => bookRepo,
    );

    _loader = ChapterLoadingCoordinator(
      context: _ctx,
      readBookRepo: () => bookRepo,
      readSourceRepo: () => ref.read(sourceRepositoryProvider),
      readProviderFactory: () => ref.read(bookProviderFactoryProvider),
      readEpubImporter: () => ref.read(epubBookImporterProvider),
      readLocalTxtReader: () => ref.read(localTxtChapterReaderProvider),
      readLocalEpubReader: () => ref.read(localEpubChapterReaderProvider),
      readChapterCacheGateway: () => ref.read(chapterCacheGatewayProvider),
      readSanitizer: () => ref.read(contentSanitizerProvider),
      readPreloadScheduler: () => ref.read(chapterPreloadSchedulerProvider),
    );

    _pagination = ReaderPaginationCoordinator(
      context: _ctx,
      readPaginator: () => ref.read(readerPaginatorProvider),
      getOrLoadChapterText: _loader.getOrLoadChapterText,
      schedulePrewarm: (center, config, layoutEpoch, sessionEpoch, sourceEpoch) {
        unawaited(
          _loader.prewarmAdjacentChapters(
            centerChapterIndex: center,
            config: config,
            layoutEpoch: layoutEpoch,
            sessionEpoch: sessionEpoch,
            sourceEpoch: sourceEpoch,
            evictPagesOutsideWindow: _pagination.evictPagesOutsideWindow,
            isPageCached: _pagination.isPageCached,
            paginateChapterForPrewarm: _pagination.paginateChapterForPrewarm,
          ),
        );
      },
    );

    _navigation = ReaderNavigationCoordinator(
      context: _ctx,
      readBookRepo: () => bookRepo,
      loadChapterAndPaginate: _pagination.loadChapterAndPaginate,
      getOrLoadChapterText: _loader.getOrLoadChapterText,
      cacheChapterText: _loader.cacheChapterTextIfAbsent,
      scheduleProgressSave: _persister.scheduleSave,
      flushProgress: () => _persister.flush(forceBookMetadata: true),
    );

    _environment = ReaderEnvironmentCoordinator(
      context: _ctx,
      readThemeRepo: () => ref.read(themeRepositoryProvider),
      readPlatform: () => platform,
      readFontGateway: () => ref.read(fontLoaderGatewayProvider),
      onNextPage: _navigation.nextPage,
      onPrevPage: _navigation.prevPage,
      onLayoutAffectingThemeChanged: _pagination.onLayoutAffectingThemeChanged,
      onFlushProgress: () => _persister.flush(forceBookMetadata: true),
    );

    ref.onDispose(() {
      _disposed = true;
      _persister.dispose();
      _pagination.dispose();
      _loader.dispose();
      _ctx.dispose();

      // Read cached plain-Dart snapshot rather than Riverpod `state`/`ref`
      // inside `onDispose` to comply with Riverpod 3 lifecycle assertions.
      final snap = _snapshot;
      if (snap.book != null) {
        if (ReaderSessionContext.isOnlineBook(snap.book!)) {
          _loader.cancelBookPreloads(snap.book!.id);
        }
        unawaited(_persister.persistSnapshotOnDispose(snap));
      }
      _environment.restoreDefaultsOnDispose(snap, platform);
    });

    Future<void>.microtask(_initialize);
    return initial;
  }

  Future<void> _initialize() async {
    if (!_isAlive || _initialized) return;
    _initialized = true;

    final bookRepo = ref.read(bookRepositoryProvider);
    final env = await _environment.initializeEnvironment();
    if (!_isAlive) return;

    try {
      final loadedBook = await bookRepo.getBookById(bookId);
      if (!_isAlive) return;

      if (loadedBook == null) {
        _commit(
          state.copyWith(
            isLoading: false,
            availableThemes: env.themes,
            activeTheme: env.activeTheme,
            keepScreenOn: env.keepScreenOn,
            volumeKeyPaging: env.volumeKeyPaging,
            safeAreaEnabled: env.safeAreaEnabled,
            errorMessage: '未找到指定书籍 ($bookId)。',
          ),
        );
        return;
      }

      var effectiveBook = loadedBook;
      if (ReaderSessionContext.isOnlineBook(loadedBook)) {
        _loader.ensurePreloadScheduler();
      }
      if (loadedBook.unreadCount > 0) {
        effectiveBook = loadedBook.copyWith(
          unreadCount: 0,
          updatedAt: DateTime.now().toUtc(),
        );
        try {
          await bookRepo.saveBook(effectiveBook);
        } catch (error, stackTrace) {
          developer.log(
            'Failed to persist unreadCount reset for book $bookId',
            name: 'ReaderSessionController',
            error: error,
            stackTrace: stackTrace,
          );
        }
        if (!_isAlive) return;
      }

      final chapters = await _loader.loadOrRebuildInitialChapters(effectiveBook);
      if (!_isAlive) return;
      final progress = await bookRepo.getProgress(bookId);
      if (!_isAlive) return;
      final bookmarks = await bookRepo.listBookmarks(bookId);
      if (!_isAlive) return;

      final initialChapter = chapters.isEmpty
          ? 0
          : (progress?.chapterIndex ?? 0).clamp(0, chapters.length - 1);
      final initialOffset = math.max(0, progress?.charOffset ?? 0);

      _commit(
        state.copyWith(
          isLoading: false,
          book: effectiveBook,
          chapters: chapters,
          currentChapterIndex: initialChapter,
          anchorOffset: initialOffset,
          availableThemes: env.themes,
          activeTheme: env.activeTheme,
          bookmarks: bookmarks,
          keepScreenOn: env.keepScreenOn,
          volumeKeyPaging: env.volumeKeyPaging,
          safeAreaEnabled: env.safeAreaEnabled,
        ),
      );

      if (chapters.isNotEmpty) {
        await _pagination.loadChapterAndPaginate(
          chapterIndex: initialChapter,
          targetCharOffset: initialOffset,
          landAtEnd: false,
          preserveAnchor: true,
        );
      }
    } catch (error) {
      if (!_isAlive) return;
      _commit(
        state.copyWith(
          isLoading: false,
          availableThemes: env.themes,
          activeTheme: env.activeTheme,
          keepScreenOn: env.keepScreenOn,
          volumeKeyPaging: env.volumeKeyPaging,
          safeAreaEnabled: env.safeAreaEnabled,
          errorMessage: ReaderSessionContext.formatError(error),
        ),
      );
    }
  }

  /// Updates the reader canvas viewport dimensions.
  void updateViewportSize(Size size, {bool debounce = true}) =>
      _pagination.updateViewportSize(size, debounce: debounce);

  /// Resolves [PaginationConfig] and column count for [viewportSize] and [theme].
  static ({PaginationConfig config, int columnCount}) resolveLayoutConfig(
    Size viewportSize,
    ReaderTheme theme,
  ) => ReaderPaginationCoordinator.resolveLayoutConfig(viewportSize, theme);

  /// Advances forward by one page/spread or moves to the next chapter.
  Future<void> nextPage() => _navigation.nextPage();

  /// Steps backward by one page/spread or lands on the previous chapter's end.
  Future<void> prevPage() => _navigation.prevPage();

  /// Jumps directly to [chapterIndex] at [charOffset], optionally pushing undo.
  Future<void> jumpToChapter(
    int chapterIndex, {
    int charOffset = 0,
    bool pushUndo = true,
  }) => _navigation.jumpToChapter(
    chapterIndex,
    charOffset: charOffset,
    pushUndo: pushUndo,
  );

  /// Seeks to overall reading progress [ratio] (`0.0..1.0`), pushing undo.
  Future<void> jumpToProgressRatio(double ratio) =>
      _navigation.jumpToProgressRatio(ratio);

  /// Restores the most recent pre-jump position from `jumpUndoStack`.
  Future<void> undoLastJump() => _navigation.undoLastJump();

  /// Updates the active anchor while continuously scrolling in scroll mode.
  void updateScrollAnchor(int charOffset) =>
      _navigation.updateScrollAnchor(charOffset);

  /// Adds a bookmark at the current reading anchor.
  Future<void> addBookmark({String note = ''}) =>
      _navigation.addBookmark(note: note);

  /// Deletes bookmark [bookmarkId].
  Future<void> deleteBookmark(String bookmarkId) =>
      _navigation.deleteBookmark(bookmarkId);

  /// Jumps to a saved [bookmark], pushing the current anchor onto undo stack.
  Future<void> jumpToBookmark(Bookmark bookmark) =>
      _navigation.jumpToBookmark(bookmark);

  /// Returns already-loaded sanitized text for [chapterIndex] when resident.
  String? getLoadedChapterText(int chapterIndex) =>
      _loader.getLoadedChapterText(chapterIndex);

  /// Reads and sanitizes [chapterIndex] for in-book search without triggering
  /// ahead preloads or mutating session caches.
  Future<String?> readChapterTextForSearch(int chapterIndex) =>
      _loader.readChapterTextForSearch(chapterIndex);

  /// Jumps directly to a search match at [chapterIndex] and [charOffset].
  Future<void> jumpToSearchAnchor(int chapterIndex, int charOffset) =>
      _navigation.jumpToSearchAnchor(chapterIndex, charOffset);

  /// Reads and sanitizes [chapterIndex] for TTS playback.
  Future<String?> readChapterTextForTts(int chapterIndex) =>
      _loader.readChapterTextForTts(chapterIndex);

  /// Jumps directly to a TTS speaking anchor without polluting undo history.
  Future<void> jumpToTtsAnchor(int chapterIndex, int charOffset) =>
      _navigation.jumpToTtsAnchor(chapterIndex, charOffset);

  /// Activates a saved/built-in theme by [themeId].
  Future<void> selectTheme(String themeId) =>
      _environment.selectTheme(themeId);

  /// Quickly toggles between a light day theme and a dark night theme.
  Future<void> toggleDayNightTheme() => _environment.toggleDayNightTheme();

  /// Updates typography or colors on [updated] via [ThemeRepository].
  Future<void> updateTheme(
    ReaderTheme updated, {
    bool persistTheme = true,
  }) => _environment.updateTheme(updated, persistTheme: persistTheme);

  /// Picks a local `.ttf` / `.otf` file, registers it, and applies it to theme.
  Future<void> importCustomFont() => _environment.importCustomFont();

  void toggleOverlay() => _environment.toggleOverlay();

  void setOverlayVisible(bool visible) =>
      _environment.setOverlayVisible(visible);

  void toggleTocReversed() => _environment.toggleTocReversed();

  Future<void> toggleKeepScreenOn() => _environment.toggleKeepScreenOn();

  Future<void> toggleVolumeKeyPaging() => _environment.toggleVolumeKeyPaging();

  Future<void> toggleImmersive() => _environment.toggleImmersive();

  Future<void> setImmersive(bool enabled) => _environment.setImmersive(enabled);

  Future<void> toggleSafeArea() => _environment.toggleSafeArea();

  Future<void> triggerBossKeyHide() => _environment.triggerBossKeyHide();

  /// Applies a confirmed source switch result and reloads at offset `0`.
  Future<void> applyChangeSourceResult(ChangeSourceSwitchResult result) async {
    if (!_isAlive) return;
    _persister.cancelPending();

    if (ReaderSessionContext.isOnlineBook(result.updatedBook)) {
      _loader.ensurePreloadScheduler().cancelBookTasks(result.updatedBook.id);
    }

    _ctx.sourceEpoch++;
    _ctx.layoutEpoch++;
    _ctx.cancelPaginationTokens();
    _loader.clearForSourceSwitch();
    _pagination.clearForSourceSwitch();

    final chapters = result.chapters;
    final targetIndex = chapters.isEmpty
        ? 0
        : result.targetChapterIndex.clamp(0, chapters.length - 1);

    _commit(
      state.copyWith(
        book: result.updatedBook,
        chapters: chapters,
        currentChapterIndex: targetIndex,
        anchorOffset: 0,
        currentChapterText: '',
        currentPages: const <PageSlice>[],
        currentPageIndex: 0,
        isPaginating: chapters.isNotEmpty,
        clearError: true,
      ),
    );

    if (chapters.isNotEmpty) {
      await _pagination.loadChapterAndPaginate(
        chapterIndex: targetIndex,
        targetCharOffset: 0,
        landAtEnd: false,
        preserveAnchor: false,
      );
      if (!_isAlive) return;
    }

    await flushProgress();
  }

  /// Batch-caches up to [count] chapters ahead via [ChapterPreloadScheduler].
  Future<PreloadBatchResult?> cacheChaptersAhead(
    int count, {
    void Function(PreloadBatchProgress progress)? onProgress,
  }) => _loader.cacheChaptersAhead(count, onProgress: onProgress);

  /// Flushes the current reading anchor to persistent storage immediately.
  Future<void> flushProgress() => _persister.flush(forceBookMetadata: true);

  /// Binary-searches [pages] for the slice containing [charOffset].
  static int findPageIndexByCharOffset(
    List<PageSlice> pages,
    int charOffset,
  ) => ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, charOffset);
}
