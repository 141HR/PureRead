import 'dart:async';
import 'dart:math' as math;

import '../../../domain/domain.dart';
import '../../../shared/reader/inline_image_marker.dart';
import 'reader_session_context.dart';

typedef LoadChapterAndPaginateFn =
    Future<bool> Function({
      required int chapterIndex,
      required int targetCharOffset,
      required bool landAtEnd,
      required bool preserveAnchor,
      int? sessionEpochOverride,
    });

/// Coordinates intra- and cross-chapter page turns, progress ratio seeks,
/// jump-undo history, scroll anchor syncing, bookmarks, search/TTS anchor jumps,
/// and character-offset page binary lookup.
class ReaderNavigationCoordinator {
  ReaderNavigationCoordinator({
    required this._context,
    required this._readBookRepo,
    required this._loadChapterAndPaginate,
    required this._getOrLoadChapterText,
    required this._cacheChapterText,
    required this._scheduleProgressSave,
    required this._flushProgress,
  });

  final ReaderSessionContext _context;
  final BookRepository Function() _readBookRepo;
  final LoadChapterAndPaginateFn _loadChapterAndPaginate;
  final Future<String> Function(int chapterIndex, {bool schedulePreload})
  _getOrLoadChapterText;
  final void Function(int chapterIndex, String text) _cacheChapterText;
  final void Function() _scheduleProgressSave;
  final Future<void> Function() _flushProgress;

  /// Advances forward by one page/spread or moves to the next chapter.
  Future<void> nextPage() async {
    final state = _context.state;
    if (!_context.isAlive || state.isLoading) return;
    final pages = state.currentPages;
    final targetIdx = state.currentPageIndex + state.columnCount;

    if (pages.isNotEmpty && targetIdx < pages.length) {
      final aligned = alignPageIndex(targetIdx, state.columnCount);
      final newAnchor = pages[aligned].startCharOffset;
      _context.commit(
        state.copyWith(
          currentPageIndex: aligned,
          anchorOffset: newAnchor,
        ),
      );
      _scheduleProgressSave();
      return;
    }

    if (state.currentChapterIndex + 1 < state.chapters.length) {
      await _loadChapterAndPaginate(
        chapterIndex: state.currentChapterIndex + 1,
        targetCharOffset: 0,
        landAtEnd: false,
        preserveAnchor: false,
      );
      if (!_context.isAlive) return;
      _scheduleProgressSave();
    }
  }

  /// Steps backward by one page/spread or lands on the previous chapter's end.
  Future<void> prevPage() async {
    final state = _context.state;
    if (!_context.isAlive || state.isLoading) return;
    final pages = state.currentPages;

    if (pages.isNotEmpty && state.currentPageIndex > 0) {
      final rawTarget = math.max(0, state.currentPageIndex - state.columnCount);
      final aligned = alignPageIndex(rawTarget, state.columnCount);
      final newAnchor = pages[aligned].startCharOffset;
      _context.commit(
        state.copyWith(
          currentPageIndex: aligned,
          anchorOffset: newAnchor,
        ),
      );
      _scheduleProgressSave();
      return;
    }

    if (state.currentChapterIndex > 0) {
      await _loadChapterAndPaginate(
        chapterIndex: state.currentChapterIndex - 1,
        targetCharOffset: 0,
        landAtEnd: true,
        preserveAnchor: false,
      );
      if (!_context.isAlive) return;
      _scheduleProgressSave();
    }
  }

  /// Jumps directly to [chapterIndex] at [charOffset], optionally pushing undo.
  Future<void> jumpToChapter(
    int chapterIndex, {
    int charOffset = 0,
    bool pushUndo = true,
  }) async {
    final state = _context.state;
    if (!_context.isAlive || state.chapters.isEmpty) return;
    final target = chapterIndex.clamp(0, state.chapters.length - 1);
    if (pushUndo) {
      _pushJumpUndoAnchor();
    }
    await _loadChapterAndPaginate(
      chapterIndex: target,
      targetCharOffset: charOffset,
      landAtEnd: false,
      preserveAnchor: false,
    );
    if (!_context.isAlive) return;
    await _flushProgress();
  }

  /// Seeks to overall reading progress [ratio] (`0.0..1.0`) and pushes undo.
  Future<void> jumpToProgressRatio(double ratio) async {
    final state = _context.state;
    if (!_context.isAlive || state.chapters.isEmpty) return;
    final clamped = ratio.clamp(0.0, 1.0);
    final sessionEpoch = ++_context.sessionEpoch;
    final sourceEpoch = _context.sourceEpoch;
    _context.cancelPaginationTokens();

    final scaled = clamped * state.chapters.length;
    final targetChapter = scaled.floor().clamp(0, state.chapters.length - 1);
    final intraRatio = (scaled - targetChapter).clamp(0.0, 0.9999);

    try {
      final text = await _getOrLoadChapterText(
        targetChapter,
        schedulePreload: false,
      );
      if (!_context.isAlive ||
          sessionEpoch != _context.sessionEpoch ||
          sourceEpoch != _context.sourceEpoch) {
        return;
      }
      final targetOffset = text.isEmpty
          ? 0
          : (text.length * intraRatio).floor().clamp(0, text.length - 1);

      _pushJumpUndoAnchor();
      final loaded = await _loadChapterAndPaginate(
        chapterIndex: targetChapter,
        targetCharOffset: targetOffset,
        landAtEnd: false,
        preserveAnchor: false,
        sessionEpochOverride: sessionEpoch,
      );
      if (!loaded ||
          !_context.isAlive ||
          sessionEpoch != _context.sessionEpoch ||
          sourceEpoch != _context.sourceEpoch) {
        return;
      }
      await _flushProgress();
    } catch (error) {
      if (!_context.isAlive ||
          sessionEpoch != _context.sessionEpoch ||
          sourceEpoch != _context.sourceEpoch) {
        return;
      }
      _context.commit(
        _context.state.copyWith(
          isPaginating: false,
          errorMessage: ReaderSessionContext.formatError(error),
        ),
      );
    }
  }

  /// Restores the most recent pre-jump anchor from `jumpUndoStack`.
  Future<void> undoLastJump() async {
    final state = _context.state;
    if (!_context.isAlive || state.jumpUndoStack.isEmpty) return;
    final stack = List<ReadingAnchor>.from(state.jumpUndoStack);
    final targetAnchor = stack.removeLast();
    _context.commit(state.copyWith(jumpUndoStack: stack));

    await _loadChapterAndPaginate(
      chapterIndex: targetAnchor.chapterIndex,
      targetCharOffset: targetAnchor.charOffset,
      landAtEnd: false,
      preserveAnchor: false,
    );
    if (!_context.isAlive) return;
    await _flushProgress();
  }

  /// Updates the active anchor while continuously scrolling in scroll mode.
  void updateScrollAnchor(int charOffset) {
    final state = _context.state;
    if (!_context.isAlive || state.currentChapterText.isEmpty) return;
    final clamped = charOffset.clamp(0, state.currentChapterText.length - 1);
    final pageIdx = findPageIndexByCharOffset(state.currentPages, clamped);
    if (clamped == state.anchorOffset && pageIdx == state.currentPageIndex) {
      return;
    }
    _context.commit(
      state.copyWith(anchorOffset: clamped, currentPageIndex: pageIdx),
    );
    _scheduleProgressSave();
  }

  /// Adds a bookmark at the current reading anchor.
  Future<void> addBookmark({String note = ''}) async {
    final state = _context.state;
    if (!_context.isAlive || state.book == null) return;
    final bookRepo = _readBookRepo();
    final excerpt = extractExcerpt(state.currentChapterText, state.anchorOffset);
    final now = DateTime.now();
    final bookmark = Bookmark(
      id: 'bm_${_context.bookId}_${state.currentChapterIndex}_${state.anchorOffset}_${now.microsecondsSinceEpoch}',
      bookId: _context.bookId,
      chapterIndex: state.currentChapterIndex,
      charOffset: state.anchorOffset,
      excerpt: excerpt.isEmpty ? state.currentChapterTitle : excerpt,
      note: note.trim(),
      createdAt: now,
    );
    try {
      await bookRepo.saveBookmark(bookmark);
      if (!_context.isAlive) return;
      final updated = await bookRepo.listBookmarks(_context.bookId);
      if (!_context.isAlive) return;
      _context.commit(_context.state.copyWith(bookmarks: updated));
    } catch (error) {
      if (!_context.isAlive) return;
      _context.commit(
        _context.state.copyWith(
          errorMessage: ReaderSessionContext.formatError(error),
        ),
      );
    }
  }

  /// Deletes bookmark [bookmarkId].
  Future<void> deleteBookmark(String bookmarkId) async {
    if (!_context.isAlive) return;
    final bookRepo = _readBookRepo();
    try {
      await bookRepo.deleteBookmark(bookmarkId);
      if (!_context.isAlive) return;
      final updated = await bookRepo.listBookmarks(_context.bookId);
      if (!_context.isAlive) return;
      _context.commit(_context.state.copyWith(bookmarks: updated));
    } catch (error) {
      if (!_context.isAlive) return;
      _context.commit(
        _context.state.copyWith(
          errorMessage: ReaderSessionContext.formatError(error),
        ),
      );
    }
  }

  /// Jumps to a saved [bookmark], recording the previous anchor onto undo stack.
  Future<void> jumpToBookmark(Bookmark bookmark) => jumpToChapter(
    bookmark.chapterIndex,
    charOffset: bookmark.charOffset,
    pushUndo: true,
  );

  /// Jumps to a search match at [chapterIndex] and [charOffset] with undo.
  Future<void> jumpToSearchAnchor(int chapterIndex, int charOffset) async {
    final state = _context.state;
    if (!_context.isAlive || state.chapters.isEmpty) return;
    final targetChapter = chapterIndex.clamp(0, state.chapters.length - 1);
    final safeOffset = math.max(0, charOffset);
    _pushJumpUndoAnchor();

    if (targetChapter == state.currentChapterIndex &&
        state.currentChapterText.isNotEmpty) {
      _cacheChapterText(targetChapter, state.currentChapterText);
    }

    await _loadChapterAndPaginate(
      chapterIndex: targetChapter,
      targetCharOffset: safeOffset,
      landAtEnd: false,
      preserveAnchor: false,
    );
    if (!_context.isAlive) return;
    await _flushProgress();
  }

  /// Jumps to a TTS speaking anchor without adding to `jumpUndoStack`.
  Future<void> jumpToTtsAnchor(int chapterIndex, int charOffset) async {
    final state = _context.state;
    if (!_context.isAlive || state.chapters.isEmpty) return;
    final targetChapter = chapterIndex.clamp(0, state.chapters.length - 1);
    final safeOffset = math.max(0, charOffset);

    if (targetChapter == state.currentChapterIndex &&
        state.currentChapterText.isNotEmpty &&
        state.currentPages.isNotEmpty &&
        state.paginationConfig != null) {
      final clampedOffset = safeOffset.clamp(
        0,
        state.currentChapterText.length - 1,
      );
      final pageIdx = findPageIndexByCharOffset(
        state.currentPages,
        clampedOffset,
      );
      final displayIdx = alignPageIndex(pageIdx, state.columnCount);
      if (displayIdx != state.currentPageIndex ||
          clampedOffset != state.anchorOffset) {
        _context.commit(
          state.copyWith(
            currentPageIndex: displayIdx,
            anchorOffset: clampedOffset,
          ),
        );
        _scheduleProgressSave();
      }
      return;
    }

    if (targetChapter == state.currentChapterIndex &&
        state.currentChapterText.isNotEmpty) {
      _cacheChapterText(targetChapter, state.currentChapterText);
    }

    await _loadChapterAndPaginate(
      chapterIndex: targetChapter,
      targetCharOffset: safeOffset,
      landAtEnd: false,
      preserveAnchor: false,
    );
    if (!_context.isAlive) return;
    await _flushProgress();
  }

  void _pushJumpUndoAnchor() {
    if (!_context.isAlive) return;
    final state = _context.state;
    final anchor = ReadingAnchor(
      chapterIndex: state.currentChapterIndex,
      charOffset: state.anchorOffset,
      chapterTitleSnapshot: state.currentChapterTitle,
    );
    final next = <ReadingAnchor>[...state.jumpUndoStack, anchor];
    if (next.length > 20) {
      next.removeAt(0);
    }
    _context.commit(state.copyWith(jumpUndoStack: next));
  }

  /// Binary-searches [pages] for the slice containing [charOffset].
  static int findPageIndexByCharOffset(
    List<PageSlice> pages,
    int charOffset,
  ) {
    if (pages.isEmpty) return 0;
    if (charOffset <= pages.first.startCharOffset) return 0;
    if (charOffset >= pages.last.endCharOffset) return pages.length - 1;

    var low = 0;
    var high = pages.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final page = pages[mid];
      if (charOffset < page.startCharOffset) {
        high = mid - 1;
      } else if (charOffset >= page.endCharOffset &&
          page.startCharOffset != page.endCharOffset) {
        low = mid + 1;
      } else {
        return mid;
      }
    }
    return low.clamp(0, pages.length - 1);
  }

  /// Aligns [pageIndex] to the left page of a two-column spread when needed.
  static int alignPageIndex(int pageIndex, int columnCount) {
    if (pageIndex <= 0) return 0;
    if (columnCount == 2) {
      return pageIndex & ~1;
    }
    return pageIndex;
  }

  /// Extracts a clean bookmark excerpt near [offset], skipping inline image tags.
  static String extractExcerpt(String text, int offset) {
    if (text.isEmpty) return '';
    var start = offset.clamp(0, text.length - 1);
    if (text.contains(InlineImageMarker.prefix)) {
      final prevNl = text.lastIndexOf('\n', start);
      final lineStart = prevNl < 0 ? 0 : prevNl + 1;
      final nextNl = text.indexOf('\n', start);
      final lineEnd = nextNl < 0 ? text.length : nextNl;
      if (InlineImageMarker.isImageLine(text.substring(lineStart, lineEnd))) {
        start = math.min(text.length, lineEnd + 1);
        if (start >= text.length) return '';
      }

      var rawEnd = math.min(text.length, start + 48);
      while (rawEnd < text.length) {
        final endNl = text.indexOf('\n', rawEnd);
        final lineCeiling = endNl < 0 ? text.length : endNl;
        final curLineStart = rawEnd == 0
            ? 0
            : text.lastIndexOf('\n', rawEnd - 1) + 1;
        final lineSlice = text.substring(curLineStart, lineCeiling);
        if (!lineSlice.contains(InlineImageMarker.prefix)) {
          rawEnd = lineCeiling;
          break;
        }
        rawEnd = math.min(text.length, lineCeiling + 1 + 48);
      }

      final cleaned = InlineImageMarker.stripMarkers(
        text.substring(start, rawEnd),
      ).replaceAll('\n', ' ').trim();
      if (cleaned.length <= 48) return cleaned;
      var cut = 48;
      final cu = cleaned.codeUnitAt(cut);
      if (cu >= 0xDC00 && cu <= 0xDFFF) {
        cut--;
      }
      return cleaned.substring(0, cut).trim();
    }
    final end = math.min(text.length, start + 48);
    return text.substring(start, end).replaceAll('\n', ' ').trim();
  }
}
