import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import '../../../domain/domain.dart';
import '../chapter_preload_scheduler.dart';
import 'reader_session_context.dart';

/// Coordinates chapter text loading, local/online fetching, content
/// sanitization, missing TOC reconstruction, batch caching, and adjacent
/// chapter prewarming within a `{N-1, N, N+1}` sliding cache window.
class ChapterLoadingCoordinator {
  ChapterLoadingCoordinator({
    required this._context,
    required this._readBookRepo,
    required this._readSourceRepo,
    required this._readProviderFactory,
    required this._readEpubImporter,
    required this._readLocalTxtReader,
    required this._readLocalEpubReader,
    required this._readChapterCacheGateway,
    required this._readSanitizer,
    required this._readPreloadScheduler,
  });

  final ReaderSessionContext _context;
  final BookRepository Function() _readBookRepo;
  final SourceRepository Function() _readSourceRepo;
  final BookProviderFactoryGateway Function() _readProviderFactory;
  final EpubBookImporter Function() _readEpubImporter;
  final LocalTxtChapterReader Function() _readLocalTxtReader;
  final LocalEpubChapterReader Function() _readLocalEpubReader;
  final ChapterCacheGateway Function() _readChapterCacheGateway;
  final ContentSanitizer Function() _readSanitizer;
  final ChapterPreloadScheduler Function() _readPreloadScheduler;

  ChapterPreloadScheduler? _preloadScheduler;
  CancellationToken? _batchCacheCancelToken;
  final Map<int, String> _chapterTextCache = <int, String>{};
  final Map<int, Future<String>> _inFlightChapterLoads = <int, Future<String>>{};

  /// Lazily creates or returns the shared [ChapterPreloadScheduler].
  ChapterPreloadScheduler ensurePreloadScheduler() {
    final existing = _preloadScheduler;
    if (existing != null) return existing;
    final created = _readPreloadScheduler();
    _preloadScheduler = created;
    return created;
  }

  /// Cancels any queued or in-flight background preload tasks for [bookId].
  void cancelBookPreloads(String bookId) {
    _preloadScheduler?.cancelBookTasks(bookId);
  }

  /// Stores [text] in the sanitized chapter text cache if not already present.
  void cacheChapterTextIfAbsent(int chapterIndex, String text) {
    if (text.isEmpty) return;
    _chapterTextCache[chapterIndex] ??= text;
  }

  /// Clears cached text, in-flight loads, and active batch cache tokens.
  void clearForSourceSwitch() {
    _batchCacheCancelToken?.cancel();
    _batchCacheCancelToken = null;
    _chapterTextCache.clear();
    _inFlightChapterLoads.clear();
  }

  /// Resets caches and scheduler reference on `build()`.
  void reset() {
    _preloadScheduler = null;
    clearForSourceSwitch();
  }

  /// Releases pending batch cancellation tokens and load tracking on dispose.
  void dispose() {
    _batchCacheCancelToken?.cancel();
    _batchCacheCancelToken = null;
    _inFlightChapterLoads.clear();
  }

  /// Loads persisted chapters or reconstructs missing TOC for online/EPUB books.
  Future<List<ChapterMeta>> loadOrRebuildInitialChapters(Book book) async {
    final bookRepo = _readBookRepo();
    final chapters = await bookRepo.listChapters(_context.bookId);
    if (!_context.isAlive) return chapters;

    if (chapters.isEmpty && ReaderSessionContext.isOnlineBook(book)) {
      return _fetchAndPersistOnlineToc(book: book, bookRepo: bookRepo);
    }
    if (chapters.isEmpty && book.providerType == ProviderType.localEpub) {
      return _rebuildAndPersistLocalEpubToc(book: book, bookRepo: bookRepo);
    }
    return chapters;
  }

  Future<List<ChapterMeta>> _fetchAndPersistOnlineToc({
    required Book book,
    required BookRepository bookRepo,
  }) async {
    final sourceId = book.sourceId?.trim() ?? '';
    if (sourceId.isEmpty) return const <ChapterMeta>[];
    final source = await _readSourceRepo().getSourceById(sourceId);
    if (!_context.isAlive || source == null) return const <ChapterMeta>[];
    final provider = await _readProviderFactory().createProvider(source);
    if (!_context.isAlive) return const <ChapterMeta>[];

    var tocUrl = book.tocUrl?.trim() ?? '';
    if (tocUrl.isEmpty) {
      final originUrl = book.originBookUrl?.trim() ?? '';
      if (originUrl.isEmpty) return const <ChapterMeta>[];
      try {
        final detailRes = await provider.getBookDetail(originUrl);
        if (!_context.isAlive) return const <ChapterMeta>[];
        tocUrl = detailRes.detail.tocUrl.trim().isNotEmpty
            ? detailRes.detail.tocUrl.trim()
            : originUrl;
      } catch (_) {
        tocUrl = originUrl;
      }
    }

    final tocRes = await provider.getToc(tocUrl);
    if (!_context.isAlive) return const <ChapterMeta>[];
    return _normalizeAndPersistChapters(
      book: book,
      bookRepo: bookRepo,
      chapters: tocRes.chapters,
    );
  }

  Future<List<ChapterMeta>> _rebuildAndPersistLocalEpubToc({
    required Book book,
    required BookRepository bookRepo,
  }) async {
    final filePath = book.localFilePath?.trim() ?? '';
    if (filePath.isEmpty) return const <ChapterMeta>[];
    final imported = await _readEpubImporter()(filePath);
    if (!_context.isAlive) return const <ChapterMeta>[];
    return _normalizeAndPersistChapters(
      book: book,
      bookRepo: bookRepo,
      chapters: imported.chapters,
    );
  }

  Future<List<ChapterMeta>> _normalizeAndPersistChapters({
    required Book book,
    required BookRepository bookRepo,
    required List<ChapterMeta> chapters,
  }) async {
    final now = DateTime.now().toUtc();
    final normalized = chapters
        .asMap()
        .entries
        .map(
          (entry) => entry.value.copyWith(
            bookId: book.id,
            chapterIndex: entry.key,
            updatedAt: now,
          ),
        )
        .toList(growable: false);
    if (normalized.isNotEmpty) {
      await bookRepo.replaceChapters(book.id, normalized);
    }
    return normalized;
  }

  /// Returns sanitized chapter text from cache, in-flight load, or storage/network.
  Future<String> getOrLoadChapterText(
    int chapterIndex, {
    bool schedulePreload = true,
  }) {
    if (!_context.isAlive) return Future<String>.value('');
    final cached = _chapterTextCache[chapterIndex];
    if (cached != null) {
      if (schedulePreload) {
        _scheduleOnlineAheadIfNeeded(chapterIndex);
      }
      return Future<String>.value(cached);
    }

    final inFlight = _inFlightChapterLoads[chapterIndex];
    if (inFlight != null) {
      if (schedulePreload) {
        _scheduleOnlineAheadIfNeeded(chapterIndex);
      }
      return inFlight;
    }

    final future = _fetchAndSanitizeChapter(
      chapterIndex,
      schedulePreload: schedulePreload,
    );
    _inFlightChapterLoads[chapterIndex] = future;
    return future.whenComplete(() {
      if (identical(_inFlightChapterLoads[chapterIndex], future)) {
        _inFlightChapterLoads.remove(chapterIndex);
      }
    });
  }

  void _scheduleOnlineAheadIfNeeded(int chapterIndex) {
    if (!_context.isAlive) return;
    final state = _context.state;
    final book = state.book;
    final chapters = state.chapters;
    if (book == null ||
        !ReaderSessionContext.isOnlineBook(book) ||
        chapters.isEmpty) {
      return;
    }
    if (chapterIndex < 0 || chapterIndex >= chapters.length) return;
    final scheduler = ensurePreloadScheduler();
    unawaited(
      scheduler.scheduleAhead(
        book: book,
        chapters: chapters,
        currentChapterIndex: chapterIndex,
      ),
    );
  }

  Future<String> _fetchAndSanitizeChapter(
    int chapterIndex, {
    bool schedulePreload = true,
  }) async {
    if (!_context.isAlive) return '';

    final sourceEpoch = _context.sourceEpoch;
    final sanitizer = _readSanitizer();
    final state = _context.state;
    final book = state.book;
    final chapters = state.chapters;

    if (book == null ||
        chapterIndex < 0 ||
        chapterIndex >= chapters.length) {
      return '';
    }
    final chapter = chapters[chapterIndex];
    final String rawText;
    switch (book.providerType) {
      case ProviderType.localTxt:
        rawText = await _readLocalTxtReader()(book, chapter);
      case ProviderType.localEpub:
        rawText = await _readLocalEpubReader()(
          book,
          chapter,
          chapters: chapters,
        );
      case ProviderType.jsPlugin:
      case ProviderType.legado:
        final scheduler = ensurePreloadScheduler();
        rawText = await scheduler.fetchActiveChapter(
          book: book,
          chapter: chapter,
        );
        if (!_context.isAlive || sourceEpoch != _context.sourceEpoch) return '';
        if (schedulePreload) {
          unawaited(
            scheduler.scheduleAhead(
              book: book,
              chapters: chapters,
              currentChapterIndex: chapterIndex,
            ),
          );
        }
    }
    if (!_context.isAlive || sourceEpoch != _context.sourceEpoch) return '';

    final sanitized = await sanitizer.sanitize(
      rawText,
      SanitizeContext(
        bookId: _context.bookId,
        sourceId: book.sourceId,
        chapterTitle: chapter.title,
      ),
    );
    if (!_context.isAlive || sourceEpoch != _context.sourceEpoch) return '';
    _chapterTextCache[chapterIndex] = sanitized;
    return sanitized;
  }

  /// Returns already-loaded sanitized text for [chapterIndex] when resident.
  String? getLoadedChapterText(int chapterIndex) {
    final state = _context.state;
    if (chapterIndex == state.currentChapterIndex &&
        state.currentChapterText.isNotEmpty) {
      return state.currentChapterText;
    }
    return _chapterTextCache[chapterIndex];
  }

  /// Reads and sanitizes [chapterIndex] for in-book search without triggering
  /// ahead preloads, network fetches, or reading cache eviction.
  Future<String?> readChapterTextForSearch(int chapterIndex) async {
    final state = _context.state;
    if (!_context.isAlive || state.book == null) return null;
    if (chapterIndex < 0 || chapterIndex >= state.chapters.length) {
      return null;
    }
    final cached = getLoadedChapterText(chapterIndex);
    if (cached != null) return cached;

    final book = state.book!;
    final chapters = state.chapters;
    final chapter = chapters[chapterIndex];
    final sourceEpoch = _context.sourceEpoch;

    final String? rawText;
    switch (book.providerType) {
      case ProviderType.localTxt:
        rawText = await _readLocalTxtReader()(book, chapter);
      case ProviderType.localEpub:
        rawText = await _readLocalEpubReader()(
          book,
          chapter,
          chapters: chapters,
        );
      case ProviderType.jsPlugin:
      case ProviderType.legado:
        rawText = await _readChapterCacheGateway().readChapterText(
          book.id,
          chapter.chapterIndex,
        );
    }

    if (!_context.isAlive ||
        sourceEpoch != _context.sourceEpoch ||
        rawText == null) {
      return null;
    }

    return _readSanitizer().sanitize(
      rawText,
      SanitizeContext(
        bookId: _context.bookId,
        sourceId: book.sourceId,
        chapterTitle: chapter.title,
      ),
    );
  }

  /// Reads and sanitizes [chapterIndex] for TTS playback.
  Future<String?> readChapterTextForTts(int chapterIndex) async {
    final state = _context.state;
    if (!_context.isAlive || state.book == null) return null;
    if (chapterIndex < 0 || chapterIndex >= state.chapters.length) {
      return null;
    }
    if (chapterIndex == state.currentChapterIndex &&
        state.currentChapterText.isNotEmpty) {
      return state.currentChapterText;
    }
    try {
      final text = await getOrLoadChapterText(chapterIndex);
      if (!_context.isAlive) return null;
      return text;
    } catch (_) {
      return null;
    }
  }

  /// Batch-caches up to [count] chapters ahead via [ChapterPreloadScheduler].
  Future<PreloadBatchResult?> cacheChaptersAhead(
    int count, {
    void Function(PreloadBatchProgress progress)? onProgress,
  }) async {
    final state = _context.state;
    if (!_context.isAlive || state.book == null) {
      return null;
    }
    final book = state.book!;
    if (!ReaderSessionContext.isOnlineBook(book) ||
        state.chapters.isEmpty ||
        count <= 0) {
      return null;
    }
    final scheduler = ensurePreloadScheduler();
    _batchCacheCancelToken?.cancel();
    final token = CancellationToken();
    _batchCacheCancelToken = token;

    final start = state.currentChapterIndex.clamp(0, state.chapters.length - 1);
    final end = math.min(state.chapters.length - 1, start + count);
    try {
      return await scheduler.cacheRange(
        book: book,
        chapters: state.chapters,
        startChapterIndex: start,
        endChapterIndex: end,
        cancelToken: token,
        onProgress: onProgress,
      );
    } finally {
      if (identical(_batchCacheCancelToken, token)) {
        _batchCacheCancelToken = null;
      }
      token.dispose();
    }
  }

  /// Evicts chapter caches outside `{N-1, N, N+1}` and prewarms `N+1` and `N-1`.
  Future<void> prewarmAdjacentChapters({
    required int centerChapterIndex,
    required PaginationConfig config,
    required int layoutEpoch,
    required int sessionEpoch,
    required int sourceEpoch,
    required void Function(int centerChapterIndex) evictPagesOutsideWindow,
    required bool Function(int chapterIndex, PaginationConfig config)
    isPageCached,
    required Future<void> Function(
      int chapterIndex,
      String sanitizedText,
      PaginationConfig config,
      int? priorityCharOffset,
      int layoutEpoch,
      int sessionEpoch,
      int sourceEpoch,
    )
    paginateChapterForPrewarm,
  }) async {
    if (!_context.isAlive) return;
    _chapterTextCache.removeWhere(
      (idx, _) => (idx - centerChapterIndex).abs() > 1,
    );
    evictPagesOutsideWindow(centerChapterIndex);

    final targets = <int>[centerChapterIndex + 1, centerChapterIndex - 1];
    for (final targetIdx in targets) {
      if (!_context.isAlive ||
          layoutEpoch != _context.layoutEpoch ||
          sessionEpoch != _context.sessionEpoch ||
          sourceEpoch != _context.sourceEpoch) {
        return;
      }
      if (targetIdx < 0 || targetIdx >= _context.state.chapters.length) {
        continue;
      }
      if (isPageCached(targetIdx, config)) {
        continue;
      }
      try {
        final text = await getOrLoadChapterText(
          targetIdx,
          schedulePreload: false,
        );
        if (!_context.isAlive ||
            layoutEpoch != _context.layoutEpoch ||
            sessionEpoch != _context.sessionEpoch ||
            sourceEpoch != _context.sourceEpoch) {
          return;
        }
        await paginateChapterForPrewarm(
          targetIdx,
          text,
          config,
          targetIdx > centerChapterIndex ? 0 : null,
          layoutEpoch,
          sessionEpoch,
          sourceEpoch,
        );
      } on CancelledFailure {
        return;
      } catch (error, stackTrace) {
        developer.log(
          'Prewarm pagination failed for chapter $targetIdx',
          name: 'ReaderSessionController',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }
}
