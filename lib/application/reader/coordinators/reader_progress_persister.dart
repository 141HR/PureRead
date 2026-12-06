import 'dart:async';
import 'dart:developer' as developer;

import '../../../domain/domain.dart';
import '../reader_session_state.dart';
import 'reader_session_context.dart';

/// Persists reading progress with 350ms turn debouncing, 8-second book-metadata
/// throttling, immediate explicit flushes, and dispose-safe snapshot writes.
class ReaderProgressPersister {
  ReaderProgressPersister({
    required this._context,
    required this._readBookRepo,
    this._saveDebounce = const Duration(milliseconds: 350),
    this._bookLastReadThrottle = const Duration(seconds: 8),
  });

  final ReaderSessionContext _context;
  final BookRepository Function() _readBookRepo;
  final Duration _saveDebounce;
  final Duration _bookLastReadThrottle;

  Timer? _saveDebounceTimer;
  DateTime? _lastBookMetaPersistedAt;

  /// Schedules a debounced progress save if a book is currently loaded.
  void scheduleSave() {
    if (!_context.isAlive || _context.state.book == null) return;
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(_saveDebounce, () {
      if (_context.isAlive) {
        unawaited(flush(forceBookMetadata: false));
      }
    });
  }

  /// Immediately persists the current reading anchor.
  Future<void> flush({bool forceBookMetadata = true}) async {
    cancelPending();
    if (!_context.isAlive || _context.state.book == null) return;
    final state = _context.state;
    final bookRepo = _readBookRepo();
    final now = DateTime.now();
    final shouldWriteBookMeta = forceBookMetadata ||
        _lastBookMetaPersistedAt == null ||
        now.difference(_lastBookMetaPersistedAt!) >= _bookLastReadThrottle;
    final persistedBookMeta = await persistProgressSnapshot(
      bookRepo: bookRepo,
      book: state.book!,
      chapterIndex: state.currentChapterIndex,
      charOffset: state.anchorOffset,
      chapterTitle: state.currentChapterTitle,
      progressPercent: state.overallProgressPercent,
      updateBookLastRead: shouldWriteBookMeta,
      nowOverride: now,
    );
    if (persistedBookMeta) {
      _lastBookMetaPersistedAt = now;
    }
  }

  /// Persists a plain-Dart [snapshot] during `onDispose` without touching `ref`.
  Future<void> persistSnapshotOnDispose(ReaderSessionState snapshot) {
    final book = snapshot.book;
    if (book == null) return Future<void>.value();
    return persistProgressSnapshot(
      bookRepo: _readBookRepo(),
      book: book,
      chapterIndex: snapshot.currentChapterIndex,
      charOffset: snapshot.anchorOffset,
      chapterTitle: snapshot.currentChapterTitle,
      progressPercent: snapshot.overallProgressPercent,
      updateBookLastRead: true,
    );
  }

  /// Cancels any pending debounced persistence timer.
  void cancelPending() {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
  }

  /// Resets timer and metadata throttle tracking for a new build.
  void reset() {
    cancelPending();
    _lastBookMetaPersistedAt = null;
  }

  /// Releases pending timers on disposal.
  void dispose() {
    cancelPending();
  }

  /// Writes [ReadingProgress] and optionally updates `Book.lastReadAt`.
  static Future<bool> persistProgressSnapshot({
    required BookRepository bookRepo,
    required Book book,
    required int chapterIndex,
    required int charOffset,
    required String chapterTitle,
    required double progressPercent,
    required bool updateBookLastRead,
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? DateTime.now();
    try {
      await bookRepo.saveProgress(
        ReadingProgress(
          bookId: book.id,
          chapterIndex: chapterIndex,
          charOffset: charOffset,
          chapterTitleSnapshot: chapterTitle,
          progressPercent: progressPercent,
          updatedAt: now,
        ),
      );
      if (updateBookLastRead) {
        await bookRepo.saveBook(
          book.copyWith(
            lastChapterTitle: chapterTitle,
            lastReadAt: now,
            updatedAt: now,
          ),
        );
        return true;
      }
      return false;
    } catch (error, stackTrace) {
      developer.log(
        'Failed to persist reading progress for book ${book.id}',
        name: 'ReaderSessionController',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }
}
