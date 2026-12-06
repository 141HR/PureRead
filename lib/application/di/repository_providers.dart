import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/domain.dart';

/// Repository slot for book metadata, groups, chapters, progress, and bookmarks.
final bookRepositoryProvider = Provider<BookRepository>((ref) {
  final repo = _InMemoryBookRepository();
  ref.onDispose(() {
    unawaited(repo.dispose());
  });
  return repo;
});

/// Repository slot for reader themes and key-value app settings.
final themeRepositoryProvider = Provider<ThemeRepository>((ref) {
  final repo = _InMemoryThemeRepository();
  ref.onDispose(() {
    unawaited(repo.dispose());
  });
  return repo;
});

/// Repository slot for online book sources and content replace rules.
final sourceRepositoryProvider = Provider<SourceRepository>(
  (ref) => _InMemorySourceRepository(),
);

/// Repository slot for `.pureread.zip` backup export, validation, and restore.
final backupRepositoryProvider = Provider<BackupRepository>(
  (ref) => const _StubBackupRepository(),
);

class _InMemoryBookRepository
    implements BookRepository, BookRepositoryExtension {
  final Map<String, Book> _books = <String, Book>{};
  final Map<String, BookGroup> _groups = <String, BookGroup>{};
  final Map<String, List<ChapterMeta>> _chapters = <String, List<ChapterMeta>>{};
  final Map<String, ReadingProgress> _progress = <String, ReadingProgress>{};
  final Map<String, List<Bookmark>> _bookmarks = <String, List<Bookmark>>{};
  final StreamController<List<Book>> _booksController =
      StreamController<List<Book>>.broadcast();

  void _emitBooks() {
    if (!_booksController.isClosed) {
      _booksController.add(_books.values.toList(growable: false));
    }
  }

  @override
  Stream<List<Book>> watchBooks({String? groupId}) async* {
    yield await listBooks(groupId: groupId);
    yield* _booksController.stream.map((books) {
      if (groupId == null) return books;
      return books.where((b) => b.groupId == groupId).toList(growable: false);
    });
  }

  @override
  Future<List<Book>> listBooks({String? groupId}) async {
    final all = _books.values.toList(growable: false);
    if (groupId == null) return all;
    return all.where((b) => b.groupId == groupId).toList(growable: false);
  }

  @override
  Future<Book?> getBookById(String bookId) async => _books[bookId];

  @override
  Future<Book?> findBySourceAndUrl(
    String sourceId,
    String originBookUrl,
  ) async {
    for (final book in _books.values) {
      if (book.sourceId == sourceId && book.originBookUrl == originBookUrl) {
        return book;
      }
    }
    return null;
  }

  @override
  Future<void> saveBook(Book book) async {
    _books[book.id] = book;
    _emitBooks();
  }

  @override
  Future<void> deleteBook(String bookId) async {
    _books.remove(bookId);
    _chapters.remove(bookId);
    _progress.remove(bookId);
    _bookmarks.remove(bookId);
    _emitBooks();
  }

  @override
  Future<void> deleteBooks(List<String> bookIds) async {
    final ids = bookIds.toSet();
    if (ids.isEmpty) return;
    for (final bookId in ids) {
      _books.remove(bookId);
      _chapters.remove(bookId);
      _progress.remove(bookId);
      _bookmarks.remove(bookId);
    }
    _emitBooks();
  }

  @override
  Future<void> moveBooksToGroup(List<String> bookIds, String? groupId) async {
    final ids = bookIds.toSet();
    if (ids.isEmpty) return;
    final now = DateTime.now().toUtc();
    var changed = false;
    for (final bookId in ids) {
      final existing = _books[bookId];
      if (existing == null) continue;
      _books[bookId] = groupId == null
          ? existing.copyWith(clearGroupId: true, updatedAt: now)
          : existing.copyWith(groupId: groupId, updatedAt: now);
      changed = true;
    }
    if (changed) {
      _emitBooks();
    }
  }

  @override
  Future<List<BookGroup>> listGroups() async =>
      _groups.values.toList(growable: false);

  @override
  Future<void> saveGroup(BookGroup group) async {
    _groups[group.id] = group;
  }

  @override
  Future<void> deleteGroup(String groupId) async {
    _groups.remove(groupId);
  }

  @override
  Future<List<ChapterMeta>> listChapters(String bookId) async =>
      List<ChapterMeta>.unmodifiable(_chapters[bookId] ?? const <ChapterMeta>[]);

  @override
  Future<ChapterMeta?> getChapter(String bookId, int chapterIndex) async {
    final list = _chapters[bookId];
    if (list == null) return null;
    for (final chapter in list) {
      if (chapter.chapterIndex == chapterIndex) return chapter;
    }
    return null;
  }

  @override
  Future<void> replaceChapters(String bookId, List<ChapterMeta> chapters) async {
    _chapters[bookId] = List<ChapterMeta>.from(chapters);
  }

  @override
  Future<void> markChapterCached(
    String bookId,
    int chapterIndex,
    String cacheKey, {
    int? wordCount,
  }) async {
    final list = _chapters[bookId];
    if (list == null) return;
    _chapters[bookId] = list
        .map(
          (ch) => ch.chapterIndex == chapterIndex
              ? ch.copyWith(
                  isCached: true,
                  cacheKey: cacheKey,
                  wordCount: wordCount ?? ch.wordCount,
                )
              : ch,
        )
        .toList();
  }

  @override
  Future<void> clearAllChapterCacheFlags() async {
    for (final bookId in _chapters.keys.toList()) {
      final list = _chapters[bookId];
      if (list == null) continue;
      _chapters[bookId] = list
          .map(
            (ch) => ChapterMeta(
              id: ch.id,
              bookId: ch.bookId,
              chapterIndex: ch.chapterIndex,
              title: ch.title,
              url: ch.url,
              byteStart: ch.byteStart,
              byteEnd: ch.byteEnd,
              epubHref: ch.epubHref,
              isCached: false,
              cacheKey: null,
              wordCount: ch.wordCount,
              updatedAt: ch.updatedAt,
            ),
          )
          .toList();
    }
  }

  @override
  Future<ReadingProgress?> getProgress(String bookId) async => _progress[bookId];

  @override
  Future<Map<String, ReadingProgress>> listAllProgress() async =>
      Map<String, ReadingProgress>.from(_progress);

  @override
  Future<void> saveProgress(ReadingProgress progress) async {
    _progress[progress.bookId] = progress;
  }

  @override
  Future<List<Bookmark>> listBookmarks(String bookId) async =>
      List<Bookmark>.unmodifiable(_bookmarks[bookId] ?? const <Bookmark>[]);

  @override
  Future<void> saveBookmark(Bookmark bookmark) async {
    final list = _bookmarks.putIfAbsent(bookmark.bookId, () => <Bookmark>[]);
    final idx = list.indexWhere((b) => b.id == bookmark.id);
    if (idx >= 0) {
      list[idx] = bookmark;
    } else {
      list.add(bookmark);
    }
  }

  @override
  Future<void> deleteBookmark(String bookmarkId) async {
    for (final list in _bookmarks.values) {
      list.removeWhere((b) => b.id == bookmarkId);
    }
  }

  Future<void> dispose() => _booksController.close();
}

class _InMemoryThemeRepository implements ThemeRepository {
  _InMemoryThemeRepository() {
    for (final theme in DefaultBuiltinDefaults.builtInThemes(
      DateTime.utc(2026, 1, 1),
    )) {
      _themes[theme.id] = theme;
    }
  }

  final Map<String, ReaderTheme> _themes = <String, ReaderTheme>{};
  final Map<String, AppSetting> _settings = <String, AppSetting>{};
  final StreamController<List<ReaderTheme>> _controller =
      StreamController<List<ReaderTheme>>.broadcast();

  void _emit() {
    if (!_controller.isClosed) {
      _controller.add(_themes.values.toList(growable: false));
    }
  }

  @override
  Stream<List<ReaderTheme>> watchThemes() async* {
    yield await listThemes();
    yield* _controller.stream;
  }

  @override
  Future<List<ReaderTheme>> listThemes() async =>
      _themes.values.toList(growable: false);

  @override
  Future<ReaderTheme?> getThemeById(String themeId) async => _themes[themeId];

  @override
  Future<void> saveTheme(ReaderTheme theme) async {
    _themes[theme.id] = theme;
    _emit();
  }

  @override
  Future<void> deleteTheme(String themeId) async {
    _themes.remove(themeId);
    _emit();
  }

  @override
  Future<AppSetting?> getSetting(String key) async => _settings[key];

  @override
  Future<List<AppSetting>> listSettings() async =>
      _settings.values.toList(growable: false);

  @override
  Future<void> saveSetting(AppSetting setting) async {
    _settings[setting.key] = setting;
  }

  Future<void> dispose() => _controller.close();
}

class _InMemorySourceRepository implements SourceRepository {
  final Map<String, BookSource> _sources = <String, BookSource>{};
  final Map<String, ReplaceRule> _rules = <String, ReplaceRule>{};

  @override
  Stream<List<BookSource>> watchSources() =>
      Stream<List<BookSource>>.value(_sources.values.toList(growable: false));

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async {
    final values = _sources.values;
    if (!enabledOnly) return values.toList(growable: false);
    return values.where((s) => s.enabled).toList(growable: false);
  }

  @override
  Future<BookSource?> getSourceById(String sourceId) async =>
      _sources[sourceId];

  @override
  Future<void> saveSource(BookSource source) async {
    _sources[source.id] = source;
  }

  @override
  Future<void> saveSources(List<BookSource> sources) async {
    for (final source in sources) {
      _sources[source.id] = source;
    }
  }

  @override
  Future<void> deleteSource(String sourceId) async {
    _sources.remove(sourceId);
  }

  @override
  Future<List<ReplaceRule>> listReplaceRules({
    bool enabledOnly = false,
    String? sourceId,
    String? bookId,
  }) async {
    return _rules.values.where((r) {
      if (enabledOnly && !r.enabled) return false;
      return switch (r.scopeType) {
        RuleScopeType.global => true,
        RuleScopeType.source =>
          sourceId != null && r.scopeTargetId == sourceId,
        RuleScopeType.book => bookId != null && r.scopeTargetId == bookId,
      };
    }).toList(growable: false);
  }

  @override
  Future<void> saveReplaceRule(ReplaceRule rule) async {
    _rules[rule.id] = rule;
  }

  @override
  Future<void> deleteReplaceRule(String ruleId) async {
    _rules.remove(ruleId);
  }
}

class _StubBackupRepository implements BackupRepository {
  const _StubBackupRepository();

  @override
  Future<BackupManifest> inspectBackup(String archivePath) async {
    throw FileAccessFailure(
      message: '备份服务尚未装配，无法校验：$archivePath',
      filePath: archivePath,
    );
  }

  @override
  Future<String> exportBackup(
    String targetArchivePath, {
    bool includeCustomFonts = true,
  }) async {
    throw FileAccessFailure(
      message: '备份服务尚未装配，无法导出：$targetArchivePath',
      filePath: targetArchivePath,
    );
  }

  @override
  Future<void> restoreBackup(
    String archivePath, {
    BackupRestoreMode mode = BackupRestoreMode.merge,
  }) async {
    throw FileAccessFailure(
      message: '备份服务尚未装配，无法恢复：$archivePath',
      filePath: archivePath,
    );
  }

  @override
  Future<List<String>> listDatabaseSnapshots() async => const <String>[];
}
