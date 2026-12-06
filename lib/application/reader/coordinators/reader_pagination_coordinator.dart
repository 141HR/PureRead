import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../../domain/domain.dart';
import 'reader_navigation_coordinator.dart';
import 'reader_session_context.dart';

typedef SchedulePrewarmFn =
    void Function(
      int centerChapterIndex,
      PaginationConfig config,
      int layoutEpoch,
      int sessionEpoch,
      int sourceEpoch,
    );

/// Coordinates viewport measurement debouncing, [PaginationConfig] resolution,
/// anchor-preserving repagination, chapter pagination orchestration, and
/// sliding-window page caching.
class ReaderPaginationCoordinator {
  ReaderPaginationCoordinator({
    required this._context,
    required this._readPaginator,
    required this._getOrLoadChapterText,
    required this._schedulePrewarm,
  });

  static const double dualColumnBreakpoint = 840.0;
  static const double readerColumnGap = 32.0;

  final ReaderSessionContext _context;
  final ReaderPaginator Function() _readPaginator;
  final Future<String> Function(int chapterIndex, {bool schedulePreload})
  _getOrLoadChapterText;
  final SchedulePrewarmFn _schedulePrewarm;

  Size? _viewportSize;
  Timer? _resizeDebounceTimer;
  final Map<int, List<PageSlice>> _chapterPagesCache = <int, List<PageSlice>>{};
  PaginationConfig? _cachedPagesConfig;

  /// Latest non-empty viewport size reported by the reader canvas.
  Size? get viewportSize => _viewportSize;

  /// Updates the reader canvas viewport dimensions, debouncing subsequent
  /// live window resizes by ~40ms while preserving `state.anchorOffset`.
  void updateViewportSize(Size size, {bool debounce = true}) {
    if (!_context.isAlive || size.width <= 0 || size.height <= 0) return;
    final previous = _viewportSize;
    if (previous != null &&
        (previous.width - size.width).abs() < 0.5 &&
        (previous.height - size.height).abs() < 0.5) {
      return;
    }

    _viewportSize = size;
    if (_context.isLoadingChapterInFlight || _context.state.isPaginating) {
      _context.layoutEpoch++;
      _context.cancelPaginationTokens();
    }
    if (previous == null ||
        !debounce ||
        _context.state.paginationConfig == null) {
      _resizeDebounceTimer?.cancel();
      unawaited(repaginateCurrentChapterPreservingAnchor());
      return;
    }

    _resizeDebounceTimer?.cancel();
    _resizeDebounceTimer = Timer(const Duration(milliseconds: 40), () {
      if (_context.isAlive) {
        unawaited(repaginateCurrentChapterPreservingAnchor());
      }
    });
  }

  /// Responds to pagination-affecting theme edits while keeping `anchorOffset`.
  Future<void> onLayoutAffectingThemeChanged() async {
    if (!_context.isAlive || _viewportSize == null) return;
    if (_context.isLoadingChapterInFlight) {
      _context.layoutEpoch++;
      _context.cancelPaginationTokens();
    } else {
      await repaginateCurrentChapterPreservingAnchor();
    }
  }

  /// Resolves [PaginationConfig] and column count for [viewportSize] and [theme].
  static ({PaginationConfig config, int columnCount}) resolveLayoutConfig(
    Size viewportSize,
    ReaderTheme theme,
  ) {
    final marginH = theme.marginHorizontal.clamp(8.0, 80.0);
    final marginV = theme.marginVertical.clamp(4.0, 64.0);
    final availableWidth = math.max(120.0, viewportSize.width - marginH * 2);
    final availableHeight = math.max(100.0, viewportSize.height - marginV * 2);

    final columnCount = switch (theme.columnMode) {
      ColumnMode.single => 1,
      ColumnMode.double => 2,
      ColumnMode.auto => viewportSize.width >= dualColumnBreakpoint ? 2 : 1,
    };

    final double logicalWidth;
    if (columnCount == 2) {
      final maxSpreadWidth = theme.maxContentWidth * 2 + readerColumnGap;
      final spreadWidth = math.min(availableWidth, maxSpreadWidth);
      logicalWidth = math.max(80.0, (spreadWidth - readerColumnGap) / 2);
    } else {
      logicalWidth = math.max(
        80.0,
        math.min(availableWidth, theme.maxContentWidth),
      );
    }

    final config = theme.toPaginationConfig(
      columnWidth: logicalWidth,
      columnHeight: availableHeight,
      columnCount: columnCount,
      columnGap: readerColumnGap,
    );
    return (config: config, columnCount: columnCount);
  }

  /// Repaginates the active chapter using current [_viewportSize] and theme,
  /// preserving `state.anchorOffset`.
  Future<void> repaginateCurrentChapterPreservingAnchor() async {
    final viewport = _viewportSize;
    final state = _context.state;
    if (!_context.isAlive || viewport == null || state.chapters.isEmpty) return;
    if (_context.isLoadingChapterInFlight) return;

    final resolved = resolveLayoutConfig(viewport, state.activeTheme);
    final newConfig = resolved.config;
    if (newConfig == state.paginationConfig &&
        state.currentPages.isNotEmpty &&
        state.currentChapterText.isNotEmpty &&
        !state.isPaginating) {
      return;
    }

    final sessionEpoch = _context.sessionEpoch;
    final sourceEpoch = _context.sourceEpoch;
    final layoutEpoch = ++_context.layoutEpoch;
    _context.cancelPaginationTokens();
    _invalidatePageCacheIfConfigChanged(newConfig);

    final chapterIdx = state.currentChapterIndex;
    if (chapterIdx < 0 || chapterIdx >= state.chapters.length) return;

    try {
      final text = state.currentChapterText.isNotEmpty
          ? state.currentChapterText
          : await _getOrLoadChapterText(chapterIdx, schedulePreload: false);
      if (!_context.matchesEpochs(layoutEpoch, sessionEpoch, sourceEpoch)) return;

      final pages = await _paginateChapterCached(
        chapterIndex: chapterIdx,
        sanitizedText: text,
        config: newConfig,
        priorityCharOffset: state.anchorOffset,
        layoutEpoch: layoutEpoch,
        sessionEpoch: sessionEpoch,
        sourceEpoch: sourceEpoch,
        onFirstScreen: _makeFirstScreenHandler(
          chapterIndex: chapterIdx,
          text: text,
          columnCount: resolved.columnCount,
          config: newConfig,
          anchorForFirstScreen: () => _context.state.anchorOffset,
        ),
      );
      if (!_context.matchesEpochs(layoutEpoch, sessionEpoch, sourceEpoch)) return;

      _commitPagedLayout(
        chapterIndex: chapterIdx,
        text: text,
        pages: pages,
        pageIndex: _displayIndexForOffset(
          pages,
          _context.state.anchorOffset,
          resolved.columnCount,
        ),
        columnCount: resolved.columnCount,
        config: newConfig,
        isPaginating: false,
      );
      _schedulePrewarm(chapterIdx, newConfig, layoutEpoch, sessionEpoch, sourceEpoch);
    } on CancelledFailure {
      return;
    } catch (error) {
      if (!_context.matchesEpochs(layoutEpoch, sessionEpoch, sourceEpoch)) return;
      _commitPaginationError(error);
    }
  }

  /// Loads chapter text for [chapterIndex], paginates against the active
  /// viewport, applies first-screen progressive results, and prewarms `N+-1`.
  Future<bool> loadChapterAndPaginate({
    required int chapterIndex,
    required int targetCharOffset,
    required bool landAtEnd,
    required bool preserveAnchor,
    int? sessionEpochOverride,
  }) async {
    final initialState = _context.state;
    if (!_context.isAlive || initialState.chapters.isEmpty) return false;
    final clampedChapter = chapterIndex.clamp(0, initialState.chapters.length - 1);
    final sessionEpoch = sessionEpochOverride ?? ++_context.sessionEpoch;
    if (sessionEpoch != _context.sessionEpoch) return false;
    final sourceEpoch = _context.sourceEpoch;

    _context.cancelPaginationTokens();
    _context.isLoadingChapterInFlight = true;
    _context.commit(_context.state.copyWith(isPaginating: true, clearError: true));

    try {
      final text = await _getOrLoadChapterText(clampedChapter);
      if (!_context.matchesSession(sessionEpoch, sourceEpoch)) return false;

      final clampedOffset =
          text.isEmpty ? 0 : targetCharOffset.clamp(0, text.length - 1);
      return await _paginateLoadedChapterWithRetry(
        chapterIndex: clampedChapter,
        text: text,
        clampedOffset: clampedOffset,
        landAtEnd: landAtEnd,
        preserveAnchor: preserveAnchor,
        sessionEpoch: sessionEpoch,
        sourceEpoch: sourceEpoch,
      );
    } on CancelledFailure {
      return false;
    } catch (error) {
      if (!_context.matchesSession(sessionEpoch, sourceEpoch)) return false;
      _commitPaginationError(error);
      return false;
    } finally {
      _context.isLoadingChapterInFlight = false;
    }
  }

  Future<bool> _paginateLoadedChapterWithRetry({
    required int chapterIndex,
    required String text,
    required int clampedOffset,
    required bool landAtEnd,
    required bool preserveAnchor,
    required int sessionEpoch,
    required int sourceEpoch,
  }) async {
    late ({PaginationConfig config, int columnCount}) resolved;
    late PaginationConfig config;
    late List<PageSlice> pages;
    late int layoutEpoch;
    var firstScreenApplied = false;

    while (true) {
      layoutEpoch = _context.layoutEpoch;
      final viewport = _viewportSize;
      if (viewport == null) {
        _context.commit(
          _context.state.copyWith(
            currentChapterIndex: chapterIndex,
            currentChapterText: text,
            anchorOffset: preserveAnchor ? _context.state.anchorOffset : clampedOffset,
            isPaginating: false,
          ),
        );
        return true;
      }
      resolved = resolveLayoutConfig(viewport, _context.state.activeTheme);
      config = resolved.config;
      _invalidatePageCacheIfConfigChanged(config);

      try {
        pages = await _paginateChapterCached(
          chapterIndex: chapterIndex,
          sanitizedText: text,
          config: config,
          priorityCharOffset: landAtEnd ? null : clampedOffset,
          layoutEpoch: layoutEpoch,
          sessionEpoch: sessionEpoch,
          sourceEpoch: sourceEpoch,
          onFirstScreen: landAtEnd
              ? null
              : _makeFirstScreenHandler(
                  chapterIndex: chapterIndex,
                  text: text,
                  columnCount: resolved.columnCount,
                  config: config,
                  anchorForFirstScreen: () => preserveAnchor
                      ? _context.state.anchorOffset
                      : clampedOffset,
                  updateAnchor: true,
                  onApplied: () => firstScreenApplied = true,
                ),
        );
      } on CancelledFailure {
        if (!_context.matchesSession(sessionEpoch, sourceEpoch)) return false;
        if (layoutEpoch != _context.layoutEpoch) {
          firstScreenApplied = false;
          continue;
        }
        return false;
      }

      if (!_context.matchesSession(sessionEpoch, sourceEpoch)) return false;
      if (layoutEpoch == _context.layoutEpoch) break;
      firstScreenApplied = false;
    }

    final keepExistingAnchor = preserveAnchor || firstScreenApplied;
    final activeAnchor =
        keepExistingAnchor ? _context.state.anchorOffset : clampedOffset;
    final rawPageIdx = landAtEnd
        ? (pages.isEmpty ? 0 : pages.length - 1)
        : ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, activeAnchor);
    final displayIdx =
        ReaderNavigationCoordinator.alignPageIndex(rawPageIdx, resolved.columnCount);
    final resolvedAnchor = keepExistingAnchor
        ? _context.state.anchorOffset
        : (landAtEnd && pages.isNotEmpty
              ? pages[displayIdx].startCharOffset
              : clampedOffset);

    _commitPagedLayout(
      chapterIndex: chapterIndex,
      text: text,
      pages: pages,
      pageIndex: displayIdx,
      anchorOffset: resolvedAnchor,
      columnCount: resolved.columnCount,
      config: config,
      isPaginating: false,
    );
    _schedulePrewarm(chapterIndex, config, layoutEpoch, sessionEpoch, sourceEpoch);
    return true;
  }

  /// Clears page caches on source switch.
  void clearForSourceSwitch() {
    _chapterPagesCache.clear();
    _cachedPagesConfig = null;
  }

  /// Evicts cached page slices outside `{center - 1, center, center + 1}`.
  void evictPagesOutsideWindow(int centerChapterIndex) {
    _chapterPagesCache.removeWhere((idx, _) => (idx - centerChapterIndex).abs() > 1);
  }

  /// Whether [chapterIndex] already has cached pages for [config].
  bool isPageCached(int chapterIndex, PaginationConfig config) =>
      _cachedPagesConfig == config && _chapterPagesCache.containsKey(chapterIndex);

  /// Paginates and caches an adjacent chapter during background prewarming.
  Future<void> paginateChapterForPrewarm(
    int chapterIndex,
    String sanitizedText,
    PaginationConfig config,
    int? priorityCharOffset,
    int layoutEpoch,
    int sessionEpoch,
    int sourceEpoch,
  ) async {
    await _paginateChapterCached(
      chapterIndex: chapterIndex,
      sanitizedText: sanitizedText,
      config: config,
      priorityCharOffset: priorityCharOffset,
      layoutEpoch: layoutEpoch,
      sessionEpoch: sessionEpoch,
      sourceEpoch: sourceEpoch,
      isPrewarm: true,
    );
  }

  /// Cancels any pending resize debounce timer on disposal.
  void dispose() {
    _resizeDebounceTimer?.cancel();
    _resizeDebounceTimer = null;
  }

  void Function(FirstScreenResult) _makeFirstScreenHandler({
    required int chapterIndex,
    required String text,
    required int columnCount,
    required PaginationConfig config,
    required int Function() anchorForFirstScreen,
    bool updateAnchor = false,
    void Function()? onApplied,
  }) {
    return (firstScreen) {
      if (firstScreen.pages.isEmpty) return;
      final anchor = anchorForFirstScreen();
      onApplied?.call();
      _commitPagedLayout(
        chapterIndex: chapterIndex,
        text: text,
        pages: firstScreen.pages,
        pageIndex: _displayIndexForOffset(firstScreen.pages, anchor, columnCount),
        anchorOffset: updateAnchor ? anchor : null,
        columnCount: columnCount,
        config: config,
        isPaginating: true,
      );
    };
  }

  void _commitPagedLayout({
    required int chapterIndex,
    required String text,
    required List<PageSlice> pages,
    required int pageIndex,
    required int columnCount,
    required PaginationConfig config,
    required bool isPaginating,
    int? anchorOffset,
  }) {
    _context.commit(
      _context.state.copyWith(
        currentChapterIndex: chapterIndex,
        currentChapterText: text,
        currentPages: pages,
        currentPageIndex: pageIndex,
        anchorOffset: anchorOffset,
        columnCount: columnCount,
        paginationConfig: config,
        isPaginating: isPaginating,
        clearError: true,
      ),
    );
  }

  void _commitPaginationError(Object error) {
    _context.commit(
      _context.state.copyWith(
        isPaginating: false,
        errorMessage: ReaderSessionContext.formatError(error),
      ),
    );
  }

  int _displayIndexForOffset(List<PageSlice> pages, int charOffset, int columnCount) {
    final pageIdx =
        ReaderNavigationCoordinator.findPageIndexByCharOffset(pages, charOffset);
    return ReaderNavigationCoordinator.alignPageIndex(pageIdx, columnCount);
  }

  void _invalidatePageCacheIfConfigChanged(PaginationConfig config) {
    if (_cachedPagesConfig != config) {
      _chapterPagesCache.clear();
      _cachedPagesConfig = config;
    }
  }

  Future<List<PageSlice>> _paginateChapterCached({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    required int? priorityCharOffset,
    required int layoutEpoch,
    required int sessionEpoch,
    required int sourceEpoch,
    bool isPrewarm = false,
    void Function(FirstScreenResult firstScreen)? onFirstScreen,
  }) async {
    if (!_context.isAlive) return const <PageSlice>[];
    if (_cachedPagesConfig == config) {
      final cached = _chapterPagesCache[chapterIndex];
      if (cached != null) return cached;
    }

    final paginator = _readPaginator();
    final List<PageSlice> pages;
    if (paginator is IncrementalReaderPaginator) {
      final token = _context.replacePaginationToken(isPrewarm: isPrewarm);
      var finished = false;
      try {
        final result = await paginator.paginateChapterIncremental(
          chapterIndex: chapterIndex,
          sanitizedText: sanitizedText,
          config: config,
          priorityCharOffset: priorityCharOffset,
          cancelToken: token,
          onFirstScreen: onFirstScreen == null
              ? null
              : (firstScreen) {
                  Future<void>.microtask(() {
                    if (finished ||
                        token.isCancelled ||
                        !_context.matchesEpochs(layoutEpoch, sessionEpoch, sourceEpoch)) {
                      return;
                    }
                    onFirstScreen(firstScreen);
                  });
                },
        );
        finished = true;
        pages = result.allPages;
      } finally {
        finished = true;
        _context.clearPaginationToken(token, isPrewarm: isPrewarm);
        token.dispose();
      }
    } else {
      pages = await paginator.paginateChapter(
        chapterIndex: chapterIndex,
        sanitizedText: sanitizedText,
        config: config,
        priorityCharOffset: priorityCharOffset,
      );
    }

    if (_context.matchesEpochs(layoutEpoch, sessionEpoch, sourceEpoch)) {
      _invalidatePageCacheIfConfigChanged(config);
      _chapterPagesCache[chapterIndex] = pages;
    }
    return pages;
  }
}
