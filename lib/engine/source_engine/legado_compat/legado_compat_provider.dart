import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../../domain/domain.dart';
import '../../../infrastructure/js/qjs_sandbox_runtime.dart';
import '../../../infrastructure/network/source_http_client.dart';
import '../parsing/parsing.dart';
import '../source_registry.dart' show DisposableBookProvider;
import 'legado_explore_parser.dart';
import 'legado_rule_evaluator.dart';
import 'legado_source.dart';

typedef _BookListRules = ({
  String bookList,
  String name,
  String author,
  String bookUrl,
  String coverUrl,
  String intro,
  String lastChapter,
  String kind,
});

/// Progressive Legado v3 JSON book source driver (`ExplorableBookProvider`
/// implementation).
class LegadoCompatProvider
    implements ExplorableBookProvider, DisposableBookProvider {
  @override
  final String providerId;
  final LegadoBookSource source;
  final SourceHttpClient httpClient;
  final LegadoRuleEvaluator evaluator;
  final int? rateLimitMsOverride;
  final int maxTocPages;
  final int maxContentPages;
  final Map<String, LegadoCacheEntry> _cacheEntries =
      <String, LegadoCacheEntry>{};
  final Map<String, String> _cachedFiles = <String, String>{};
  final Map<String, String> _javaVars = <String, String>{};
  final Map<String, String> _bookVars = <String, String>{};
  final Map<String, Map<String, String>> _chapterVarsByUrl =
      <String, Map<String, String>>{};
  final Map<int, Map<String, String>> _chapterVarsByIndex =
      <int, Map<String, String>>{};
  String _sourceVariable = '';
  String _loginHeader = '';
  String _bookVariable = '';
  String _bookCustomVariable = '';
  int _activeCalls = 0;
  bool _disposed = false;
  Completer<void>? _disposeCompleter;

  static final RegExp _atJsRegex = RegExp(r'@js:', caseSensitive: false);
  static final RegExp _nonDigitRegex = RegExp(r'[^0-9]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  String _bookName = '';
  String _bookUrl = '';
  String _tocUrl = '';
  String _bookAuthor = '';
  String _bookKind = '';
  String _bookIntro = '';
  String _bookCoverUrl = '';
  String _bookCustomIntro = '';
  String _bookLastChapterName = '';
  bool _bookCanUpdate = true;
  int _totalChapterNum = 0;
  bool _reverseToc = false;
  bool _useReplaceRule = true;
  List<ExploreCategory>? _cachedExploreCategories;

  void _resetBookState() {
    _bookVars.clear();
    _chapterVarsByUrl.clear();
    _chapterVarsByIndex.clear();
    _bookVariable = '';
    _bookCustomVariable = '';
    _bookName = '';
    _bookUrl = '';
    _tocUrl = '';
    _bookAuthor = '';
    _bookKind = '';
    _bookIntro = '';
    _bookCoverUrl = '';
    _bookCustomIntro = '';
    _bookLastChapterName = '';
    _bookCanUpdate = true;
    _totalChapterNum = 0;
    _reverseToc = false;
    _useReplaceRule = true;
  }

  LegadoEvalSession _createSession({
    String? bookUrl,
    String? tocUrl,
    String chapterTitle = '',
    String chapterUrl = '',
    int chapterIndex = 0,
    Map<String, String>? chapterVars,
    String ruleUrl = '',
    String searchKeyword = '',
  }) {
    return LegadoEvalSession(
      sourceVariable: _sourceVariable,
      loginHeader: _loginHeader,
      bookName: _bookName,
      bookUrl: bookUrl ?? _bookUrl,
      tocUrl: tocUrl ?? _tocUrl,
      bookAuthor: _bookAuthor,
      bookKind: _bookKind,
      bookIntro: _bookIntro,
      bookCoverUrl: _bookCoverUrl,
      bookCustomIntro: _bookCustomIntro,
      bookLastChapterName: _bookLastChapterName,
      bookCanUpdate: _bookCanUpdate,
      bookVariable: _bookVariable,
      bookCustomVariable: _bookCustomVariable,
      chapterTitle: chapterTitle,
      chapterUrl: chapterUrl,
      chapterIndex: chapterIndex,
      totalChapterNum: _totalChapterNum,
      reverseToc: _reverseToc,
      useReplaceRule: _useReplaceRule,
      ruleUrl: ruleUrl,
      searchKeyword: searchKeyword,
      javaVars: _javaVars,
      bookVars: _bookVars,
      chapterVars: chapterVars,
      cacheEntries: _cacheEntries,
      cachedFiles: _cachedFiles,
    );
  }

  void _syncSession(LegadoEvalSession session) {
    _sourceVariable = session.sourceVariable;
    _loginHeader = session.loginHeader;
    _bookVariable = session.bookVariable;
    _bookCustomVariable = session.bookCustomVariable;
    _totalChapterNum = session.totalChapterNum;
    _reverseToc = session.reverseToc;
    _useReplaceRule = session.useReplaceRule;
    _bookName = session.bookName;
    _bookUrl = session.bookUrl;
    _tocUrl = session.tocUrl;
    _bookAuthor = session.bookAuthor;
    _bookKind = session.bookKind;
    _bookIntro = session.bookIntro;
    _bookCoverUrl = session.bookCoverUrl;
    _bookCustomIntro = session.bookCustomIntro;
    _bookLastChapterName = session.bookLastChapterName;
    _bookCanUpdate = session.bookCanUpdate;
  }

  int get effectiveRateLimitMs => rateLimitMsOverride ?? source.rateLimitMs;

  @override
  ProviderType get type => ProviderType.legado;

  @override
  ProviderCapabilities get capabilities => ProviderCapabilities(
    isLocal: false,
    supportsSearch: (source.searchUrl ?? '').trim().isNotEmpty,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
    supportsExplore: source.hasExplore,
  );

  LegadoCompatProvider({
    required this.providerId,
    required this.source,
    required this.httpClient,
    this.rateLimitMsOverride,
    Duration jsTimeout = const Duration(seconds: 5),
    int memoryLimitBytes = QjsSandboxRuntime.defaultMemoryLimitBytes,
    this.maxTocPages = 20,
    this.maxContentPages = 25,
  }) : evaluator = LegadoRuleEvaluator(
         sourceId: providerId,
         source: source,
         httpClient: httpClient,
         jsTimeout: jsTimeout,
         memoryLimitBytes: memoryLimitBytes,
       );

  /// Whether [dispose] has been called on this provider.
  bool get isDisposed => _disposed;

  /// Whether the scoped [LegadoRuleEvaluator] currently retains an active VM.
  bool get hasActiveJsRuntime => evaluator.hasActiveJsRuntime;

  /// Generation counter of the scoped QuickJS VM, or `-1` if uninitialized.
  int get jsRuntimeGeneration => evaluator.jsRuntimeGeneration;

  /// Disposes the retained JS runtime scope, deferring cleanly while any call
  /// is still in progress.
  @override
  Future<void> dispose() async {
    _disposed = true;
    if (_activeCalls > 0) {
      final completer = _disposeCompleter ??= Completer<void>();
      await completer.future;
      return;
    }
    await _disposeNow();
  }

  Future<void> _disposeNow() async {
    await evaluator.dispose();
    final completer = _disposeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _disposeCompleter = null;
  }

  Future<T> _trackCall<T>(Future<T> Function() action) async {
    _activeCalls++;
    try {
      return await action();
    } finally {
      _activeCalls--;
      if (_activeCalls == 0 && _disposed) {
        await _disposeNow();
      }
    }
  }

  void _ensureSupported({bool stepWebView = false, String? stepName}) {
    if (source.bookSourceType != 0) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source "${source.bookSourceName}" has bookSourceType=${source.bookSourceType}; only text sources (0) are supported.',
        feature: 'bookSourceType_${source.bookSourceType}',
        sourceId: providerId,
      );
    }
    if (source.webView || stepWebView) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source "${source.bookSourceName}" requires webView: true${stepName != null ? " ($stepName)" : ""}, which is unsupported in pure headless mode.',
        feature: 'webView',
        sourceId: providerId,
      );
    }
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => _searchImpl(keyword, page: page, cancelToken: cancelToken),
  );

  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> _searchImpl(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    _ensureSupported(stepName: 'search');
    evaluator.guardUnsupportedRules(<String?>[
      source.searchUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleSearch.bookList,
      source.ruleSearch.name,
      source.ruleSearch.bookUrl,
      source.ruleSearch.author,
      source.ruleSearch.coverUrl,
      source.ruleSearch.intro,
      source.ruleSearch.lastChapter,
      source.ruleSearch.kind,
    ]);

    final rawSearchUrl = source.searchUrl?.trim() ?? '';
    if (rawSearchUrl.isEmpty) {
      throw UnsupportedLegadoRuleFailure(
        message: 'Legado source has no searchUrl configured',
        feature: 'searchUrl',
        sourceId: providerId,
      );
    }
    if (source.normalizedBaseUrl.isEmpty) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source has non-HTTP or malformed bookSourceUrl: "${source.bookSourceUrl}"',
        feature: 'malformed_base_url',
        sourceId: providerId,
      );
    }

    _javaVars.clear();
    _resetBookState();
    final session = _createSession(searchKeyword: keyword);
    var succeeded = false;
    try {
      final baseHeaders = await evaluator.evaluateHeaders(
      baseUrl: source.effectiveBaseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );

    final req = await evaluator.parseUrlSpecAsync(
      rawSearchUrl,
      baseUrl: source.effectiveBaseUrl,
      defaultHeaders: baseHeaders,
      defaultCharset: source.charset,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    _ensureSupported(stepWebView: req.webView, stepName: 'searchUrl');

    final resp = await _performRequest(req, cancelToken: cancelToken);
    session.ruleUrl = resp.finalUrl;

    final blocksRes = await evaluator.evaluateListBlocks(
      resp.body,
      source.ruleSearch.bookList,
      baseUrl: resp.finalUrl,
      session: session,
      cancelToken: cancelToken,
    );
    if (blocksRes.items.isEmpty) {
      final redirected =
          _canonicalUrlKey(resp.finalUrl) != _canonicalUrlKey(req.url);
      if (redirected || source.ruleBookInfo.name.trim().isNotEmpty) {
        final fallbackItem = await _tryExtractRedirectDetailSearchItem(
          resp: resp,
          keyword: keyword,
          redirected: redirected,
          session: session,
          cancelToken: cancelToken,
        );
        if (fallbackItem != null) {
          succeeded = true;
          sw.stop();
          return (
            items: <BookSearchItem>[fallbackItem],
            trace: SourceDebugTrace(
              step: 'search',
              elapsedMs: sw.elapsedMilliseconds,
              httpStatus: resp.statusCode,
              requestUrl: resp.finalUrl,
              matchedPreview:
                  '1 items via redirect/detail fallback (charset=${resp.detectedCharset}, first=${fallbackItem.title})',
              logs: List<String>.unmodifiable(session.logs),
            ),
          );
        }
      }
      throw SourceParseFailure(
        message:
            'Legado ruleSearch.bookList matched 0 elements (${source.ruleSearch.bookList})',
        sourceId: providerId,
        step: 'search',
        rule: source.ruleSearch.bookList,
      );
    }

    final items = await _extractBookListItems(
      blocks: blocksRes.items,
      reversed: blocksRes.reversed,
      rules: _searchRules,
      baseUrl: resp.finalUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );

    succeeded = true;
    sw.stop();
    return (
      items: items,
      trace: SourceDebugTrace(
        step: 'search',
        elapsedMs: sw.elapsedMilliseconds,
        httpStatus: resp.statusCode,
        requestUrl: resp.finalUrl,
        matchedPreview: items.isEmpty
            ? '0 items'
            : '${items.length} items (charset=${resp.detectedCharset}, first=${items.first.title})',
        logs: List<String>.unmodifiable(session.logs),
      ),
    );
    } finally {
      if (succeeded) {
        _syncSession(session);
      } else {
        _sourceVariable = session.sourceVariable;
        _loginHeader = session.loginHeader;
        _resetBookState();
      }
    }
  }

  static const String _exploreRawJsPrefix = '__PURE_EXPLORE_RAW__:';

  @override
  Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  getExploreCategories({CancellationToken? cancelToken}) => _trackCall(
    () => _getExploreCategoriesImpl(cancelToken: cancelToken),
  );

  Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  _getExploreCategoriesImpl({CancellationToken? cancelToken}) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    if (!source.hasExplore) {
      sw.stop();
      return (
        categories: const <ExploreCategory>[],
        trace: SourceDebugTrace(
          step: 'explore_categories',
          elapsedMs: sw.elapsedMilliseconds,
          matchedPreview: '0 categories (explore disabled or unconfigured)',
        ),
      );
    }

    final cached = _cachedExploreCategories;
    if (cached != null) {
      sw.stop();
      return (
        categories: cached,
        trace: SourceDebugTrace(
          step: 'explore_categories',
          elapsedMs: sw.elapsedMilliseconds,
          matchedPreview: '${cached.length} categories (cached)',
        ),
      );
    }

    final rawExploreUrl = source.exploreUrl!.trim();
    final hasTopLevelJs = _isTopLevelExploreJs(rawExploreUrl);

    var resolvedExploreSpec = rawExploreUrl;
    var logs = const <String>[];
    if (hasTopLevelJs) {
      evaluator.guardUnsupportedRules(<String?>[
        rawExploreUrl,
        source.rawHeader,
        source.jsLib,
      ]);
      final session = _createSession();
      try {
        final wrappedRule = _wrapExploreJsRule(rawExploreUrl);
        final evaluated = await evaluator.evaluateString(
          '',
          wrappedRule,
          baseUrl: source.effectiveBaseUrl,
          session: session,
          cancelToken: cancelToken,
        );
        resolvedExploreSpec = evaluated.startsWith(_exploreRawJsPrefix)
            ? evaluated.substring(_exploreRawJsPrefix.length)
            : evaluated;
        logs = List<String>.unmodifiable(session.logs);
      } finally {
        _syncSession(session);
      }
    }

    var specToParse = resolvedExploreSpec.trim();
    if (specToParse.startsWith('"') && specToParse.endsWith('"')) {
      try {
        final unwrapped = jsonDecode(specToParse);
        if (unwrapped is String) {
          specToParse = unwrapped;
        }
      } catch (_) {
        // Keep original string if not JSON-string encoded.
      }
    }

    final parsed = List<ExploreCategory>.unmodifiable(
      LegadoExploreParser.parse(specToParse),
    );
    _cachedExploreCategories = parsed;
    sw.stop();
    return (
      categories: parsed,
      trace: SourceDebugTrace(
        step: 'explore_categories',
        elapsedMs: sw.elapsedMilliseconds,
        requestUrl: hasTopLevelJs ? source.effectiveBaseUrl : null,
        matchedPreview: '${parsed.length} categories',
        logs: logs,
      ),
    );
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> explore(
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => _exploreImpl(category, page: page, cancelToken: cancelToken),
  );

  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> _exploreImpl(
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();

    final rawExploreItemUrl = category.url.trim();
    if (rawExploreItemUrl.isEmpty) {
      throw SourceParseFailure(
        message:
            'ExploreCategory "${category.title}" has empty url (group headers cannot be explored directly)',
        sourceId: providerId,
        step: 'explore',
      );
    }

    final exploreWebView =
        source.ruleExplore.webView ||
        (source.ruleExplore.isEmpty && source.ruleSearch.webView);
    _ensureSupported(stepWebView: exploreWebView, stepName: 'explore');

    final rules = _mergedExploreRules;
    evaluator.guardUnsupportedRules(<String?>[
      rawExploreItemUrl,
      source.rawHeader,
      source.jsLib,
      rules.bookList,
      rules.name,
      rules.bookUrl,
      rules.author,
      rules.coverUrl,
      rules.intro,
      rules.lastChapter,
      rules.kind,
    ]);

    if (source.normalizedBaseUrl.isEmpty) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source has non-HTTP or malformed bookSourceUrl: "${source.bookSourceUrl}"',
        feature: 'malformed_base_url',
        sourceId: providerId,
      );
    }

    if (page == 1 && rules.bookList.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'Legado ruleExplore.bookList is empty',
        sourceId: providerId,
        step: 'explore',
        rule: rules.bookList,
      );
    }

    _resetBookState();
    final session = _createSession();
    var succeeded = false;
    try {
      final baseHeaders = await evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );

      final req = await evaluator.parseUrlSpecAsync(
        rawExploreItemUrl,
        baseUrl: source.effectiveBaseUrl,
        defaultHeaders: baseHeaders,
        defaultCharset: source.charset,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      _ensureSupported(stepWebView: req.webView, stepName: 'exploreUrl');

      final resp = await _performRequest(req, cancelToken: cancelToken);
      session.ruleUrl = resp.finalUrl;

      final blocksRes = await evaluator.evaluateListBlocks(
        resp.body,
        rules.bookList,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );

      if (blocksRes.items.isEmpty) {
        if (page > 1) {
          succeeded = true;
          sw.stop();
          return (
            items: const <BookSearchItem>[],
            trace: SourceDebugTrace(
              step: 'explore',
              elapsedMs: sw.elapsedMilliseconds,
              httpStatus: resp.statusCode,
              requestUrl: resp.finalUrl,
              matchedPreview:
                  '0 items (pagination end, charset=${resp.detectedCharset})',
              logs: List<String>.unmodifiable(session.logs),
            ),
          );
        }
        throw SourceParseFailure(
          message:
              'Legado ruleExplore.bookList matched 0 elements (${rules.bookList})',
          sourceId: providerId,
          step: 'explore',
          rule: rules.bookList,
        );
      }

      final items = await _extractBookListItems(
        blocks: blocksRes.items,
        reversed: blocksRes.reversed,
        rules: rules,
        baseUrl: resp.finalUrl,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );

      succeeded = true;
      sw.stop();
      return (
        items: items,
        trace: SourceDebugTrace(
          step: 'explore',
          elapsedMs: sw.elapsedMilliseconds,
          httpStatus: resp.statusCode,
          requestUrl: resp.finalUrl,
          matchedPreview: items.isEmpty
              ? '0 items'
              : '${items.length} items (charset=${resp.detectedCharset}, first=${items.first.title})',
          logs: List<String>.unmodifiable(session.logs),
        ),
      );
    } finally {
      if (succeeded) {
        _syncSession(session);
      } else {
        _sourceVariable = session.sourceVariable;
        _loginHeader = session.loginHeader;
        _resetBookState();
      }
    }
  }

  _BookListRules get _searchRules => (
    bookList: source.ruleSearch.bookList,
    name: source.ruleSearch.name,
    author: source.ruleSearch.author,
    bookUrl: source.ruleSearch.bookUrl,
    coverUrl: source.ruleSearch.coverUrl,
    intro: source.ruleSearch.intro,
    lastChapter: source.ruleSearch.lastChapter,
    kind: source.ruleSearch.kind,
  );

  _BookListRules get _mergedExploreRules {
    final e = source.ruleExplore;
    final s = source.ruleSearch;
    return (
      bookList: _pickNonEmpty(e.bookList, s.bookList),
      name: _pickNonEmpty(e.name, s.name),
      author: _pickNonEmpty(e.author, s.author),
      bookUrl: _pickNonEmpty(e.bookUrl, s.bookUrl),
      coverUrl: _pickNonEmpty(e.coverUrl, s.coverUrl),
      intro: _pickNonEmpty(e.intro, s.intro),
      lastChapter: _pickNonEmpty(e.lastChapter, s.lastChapter),
      kind: _pickNonEmpty(e.kind, s.kind),
    );
  }

  static String _pickNonEmpty(String primary, String fallback) =>
      primary.trim().isNotEmpty ? primary : fallback;

  static final RegExp _jsTagBlockRegex = RegExp(
    r'<js>[\s\S]*?</js>',
    caseSensitive: false,
  );

  static bool _isTopLevelExploreJs(String rawExploreUrl) {
    final trimmed = rawExploreUrl.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('@js:')) return true;
    if (!lower.startsWith('<js>')) return false;
    final withoutJsTags = trimmed.replaceAll(_jsTagBlockRegex, '').trim();
    if (withoutJsTags.isEmpty) return true;
    return withoutJsTags.toLowerCase().startsWith('@js:');
  }

  static String _wrapExploreJsRule(String raw) {
    var working = raw.trim();
    final blockedRanges = _jsTagBlockRegex
        .allMatches(working)
        .map((m) => (m.start, m.end))
        .toList(growable: false);

    for (final m in _atJsRegex.allMatches(working)) {
      final insideTag = blockedRanges.any(
        (r) => m.start >= r.$1 && m.start < r.$2,
      );
      if (!insideTag) {
        final before = working.substring(0, m.start).trim();
        final jsBody = working.substring(m.end).trim();
        working = '$before<js>$jsBody\n</js>';
        break;
      }
    }
    return '$working<js>"$_exploreRawJsPrefix" + (result == null ? "" : ((Array.isArray(result) || (typeof result === "object" && result !== null)) ? JSON.stringify(result) : String(result)))</js>';
  }

  Future<List<BookSearchItem>> _extractBookListItems({
    required List<String> blocks,
    required bool reversed,
    required _BookListRules rules,
    required String baseUrl,
    required LegadoEvalSession session,
    String? keyword,
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    final orderedBlocks = reversed
        ? blocks.reversed.toList(growable: false)
        : blocks;

    final items = <BookSearchItem>[];
    for (final block in orderedBlocks) {
      cancelToken?.throwIfCancelled();

      Future<String> evalField(String rule) {
        if (rule.trim().isEmpty) return Future<String>.value('');
        return evaluator.evaluateString(
          block,
          rule,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
      }

      final title = await evalField(rules.name);
      final rawBookUrl = rules.bookUrl.trim().isEmpty
          ? baseUrl
          : await evalField(rules.bookUrl);
      if (title.isEmpty || rawBookUrl.isEmpty) {
        continue;
      }

      final author = await evalField(rules.author);
      final rawCover = await evalField(rules.coverUrl);
      final coverUrl =
          rules.coverUrl.trim().isEmpty ? null : _resolveOptional(rawCover, baseUrl);
      final intro = await evalField(rules.intro);
      final lastChapter = await evalField(rules.lastChapter);
      final rawKind = await evalField(rules.kind);
      final kind =
          rules.kind.trim().isEmpty ? null : _nullableTrimmed(rawKind);

      items.add(
        BookSearchItem(
          sourceId: providerId,
          providerType: type,
          bookUrl: LegadoRuleEvaluator.resolveUrlSpec(rawBookUrl, baseUrl),
          title: title,
          author: author,
          coverUrl: coverUrl,
          intro: intro,
          latestChapterTitle: lastChapter,
          kind: kind,
        ),
      );
    }
    return items;
  }

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => _getBookDetailImpl(bookUrl, cancelToken: cancelToken),
  );

  Future<({BookDetail detail, SourceDebugTrace trace})> _getBookDetailImpl(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    _ensureSupported(
      stepWebView: source.ruleBookInfo.webView,
      stepName: 'ruleBookInfo',
    );
    evaluator.guardUnsupportedRules(<String?>[
      bookUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleBookInfo.init,
      source.ruleBookInfo.name,
      source.ruleBookInfo.author,
      source.ruleBookInfo.intro,
      source.ruleBookInfo.coverUrl,
      source.ruleBookInfo.tocUrl,
      source.ruleBookInfo.lastChapter,
      source.ruleBookInfo.kind,
      source.ruleBookInfo.wordCount,
    ]);

    if (_bookUrl.isEmpty ||
        _canonicalUrlKey(_bookUrl) != _canonicalUrlKey(bookUrl)) {
      _resetBookState();
    } else {
      _chapterVarsByUrl.clear();
      _chapterVarsByIndex.clear();
    }

    final session = _createSession(bookUrl: bookUrl, ruleUrl: bookUrl);
    var succeeded = false;
    try {
      final baseHeaders = await evaluator.evaluateHeaders(
      baseUrl: source.effectiveBaseUrl,
      session: session,
      cancelToken: cancelToken,
    );

    final req = await evaluator.parseUrlSpecAsync(
      bookUrl,
      baseUrl: source.effectiveBaseUrl,
      defaultHeaders: baseHeaders,
      defaultCharset: source.charset,
      session: session,
      cancelToken: cancelToken,
    );
    _ensureSupported(stepWebView: req.webView, stepName: 'bookUrl');

    final resp = await _performRequest(req, cancelToken: cancelToken);
    session.ruleUrl = resp.finalUrl;
    session.bookUrl = resp.finalUrl;
    session.bookName = '';
    session.bookAuthor = '';
    session.bookKind = '';
    session.bookIntro = '';
    session.bookCoverUrl = '';
    session.bookCustomIntro = '';
    session.bookLastChapterName = '';
    session.bookCanUpdate = true;
    session.tocUrl = '';
    session.totalChapterNum = 0;
    session.reverseToc = false;
    session.useReplaceRule = true;

    var infoInput = resp.body;
    if (source.ruleBookInfo.init.trim().isNotEmpty) {
      final initVal = await evaluator.evaluateInitRule(
        infoInput,
        source.ruleBookInfo.init,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (initVal.isNotEmpty) {
        infoInput = initVal;
      }
    }

    var title = source.ruleBookInfo.name.trim().isEmpty
        ? session.bookName
        : await evaluator.evaluateString(
            infoInput,
            source.ruleBookInfo.name,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
    if (title.isEmpty && source.ruleBookInfo.name.trim().isNotEmpty) {
      throw SourceParseFailure(
        message: 'Legado ruleBookInfo.name returned empty string',
        sourceId: providerId,
        step: 'detail',
        rule: source.ruleBookInfo.name,
      );
    }
    if (title.isEmpty) {
      title = await evaluator.evaluateString(
        resp.body,
        'title@text',
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (title.isEmpty) title = '未命名书籍';
    }
    session.bookName = title;

    var author = '';
    if (source.ruleBookInfo.author.trim().isNotEmpty) {
      author = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.author,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (author.isEmpty && session.bookAuthor.isNotEmpty) {
        author = session.bookAuthor;
      }
    } else {
      author = session.bookAuthor;
    }
    session.bookAuthor = author;

    String? kind;
    if (source.ruleBookInfo.kind.trim().isNotEmpty) {
      final rawKind = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.kind,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      kind = _nullableTrimmed(rawKind) ?? _nullableTrimmed(session.bookKind);
    } else {
      kind = _nullableTrimmed(session.bookKind);
    }
    session.bookKind = kind ?? '';

    var lastChapter = '';
    if (source.ruleBookInfo.lastChapter.trim().isNotEmpty) {
      lastChapter = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.lastChapter,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (lastChapter.isEmpty && session.bookLastChapterName.isNotEmpty) {
        lastChapter = session.bookLastChapterName;
      }
    } else {
      lastChapter = session.bookLastChapterName;
    }
    session.bookLastChapterName = lastChapter;

    var intro = '';
    if (source.ruleBookInfo.intro.trim().isNotEmpty) {
      final rawIntro = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.intro,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      intro = _postProcessHtmlIfNeeded(rawIntro, source.ruleBookInfo.intro);
      if (intro.isEmpty && session.bookIntro.isNotEmpty) {
        intro = session.bookIntro;
      }
    } else {
      intro = session.bookIntro;
    }
    session.bookIntro = intro;

    String? coverUrl;
    if (source.ruleBookInfo.coverUrl.trim().isNotEmpty) {
      final rawCover = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.coverUrl,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      coverUrl = _resolveOptional(
        rawCover.trim().isNotEmpty ? rawCover : session.bookCoverUrl,
        resp.finalUrl,
      );
    } else {
      coverUrl = _resolveOptional(session.bookCoverUrl, resp.finalUrl);
    }
    session.bookCoverUrl = coverUrl ?? '';

    final wordCountStr = source.ruleBookInfo.wordCount.trim().isEmpty
        ? ''
        : await evaluator.evaluateString(
            infoInput,
            source.ruleBookInfo.wordCount,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
    var rawTocUrl = '';
    if (source.ruleBookInfo.tocUrl.trim().isNotEmpty) {
      rawTocUrl = await evaluator.evaluateString(
        infoInput,
        source.ruleBookInfo.tocUrl,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (rawTocUrl.isEmpty && session.tocUrl.isNotEmpty) {
        rawTocUrl = session.tocUrl;
      }
    } else {
      rawTocUrl = session.tocUrl;
    }
    final tocUrl = rawTocUrl.isEmpty
        ? resp.finalUrl
        : LegadoRuleEvaluator.resolveUrlSpec(rawTocUrl, resp.finalUrl);
    session.bookUrl = resp.finalUrl;
    session.tocUrl = tocUrl;

    succeeded = true;
    sw.stop();
    return (
      detail: BookDetail(
        sourceId: providerId,
        providerType: type,
        bookUrl: resp.finalUrl,
        tocUrl: tocUrl,
        title: title,
        author: author,
        coverUrl: coverUrl,
        intro: intro,
        latestChapterTitle: lastChapter,
        kind: kind,
        wordCount: _parseWordCount(wordCountStr),
      ),
      trace: SourceDebugTrace(
        step: 'detail',
        elapsedMs: sw.elapsedMilliseconds,
        httpStatus: resp.statusCode,
        requestUrl: resp.finalUrl,
        matchedPreview: '$title / $author (charset=${resp.detectedCharset})',
        logs: List<String>.unmodifiable(session.logs),
      ),
    );
    } finally {
      if (succeeded) {
        _syncSession(session);
      } else {
        _sourceVariable = session.sourceVariable;
        _loginHeader = session.loginHeader;
        _resetBookState();
      }
    }
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) => _trackCall(() => _getTocImpl(tocUrl, cancelToken: cancelToken));

  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> _getTocImpl(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    _ensureSupported(
      stepWebView: source.ruleToc.webView,
      stepName: 'ruleToc',
    );
    evaluator.guardUnsupportedRules(<String?>[
      tocUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleToc.chapterList,
      source.ruleToc.chapterName,
      source.ruleToc.chapterUrl,
      source.ruleToc.nextTocUrl,
      source.ruleToc.preUpdateJs,
      source.ruleToc.isVolume,
      source.ruleToc.formatJs,
    ]);

    _chapterVarsByUrl.clear();
    _chapterVarsByIndex.clear();
    final session = _createSession(tocUrl: tocUrl, ruleUrl: tocUrl);
    try {
      final baseHeaders = await evaluator.evaluateHeaders(
      baseUrl: source.effectiveBaseUrl,
      session: session,
      cancelToken: cancelToken,
    );

    final visitedUrls = <String>{};
    final chapters = <ChapterMeta>[];
    final chapterVarsList = <Map<String, String>>[];
    final now = DateTime.now().toUtc();
    var pageCount = 0;
    var firstStatus = 200;
    var firstFinalUrl = tocUrl;
    var detectedCharset = 'utf-8';
    var reverseAll = false;

    final pendingQueue = <String>[tocUrl];

    while (pendingQueue.isNotEmpty && pageCount < maxTocPages) {
      cancelToken?.throwIfCancelled();
      final currentSpec = pendingQueue.removeAt(0);
      final req = await evaluator.parseUrlSpecAsync(
        currentSpec,
        baseUrl: source.effectiveBaseUrl,
        defaultHeaders: baseHeaders,
        defaultCharset: source.charset,
        session: session,
        cancelToken: cancelToken,
      );
      _ensureSupported(stepWebView: req.webView, stepName: 'tocUrl');

      final canonicalKey = _canonicalUrlKey(req.url);
      if (visitedUrls.contains(canonicalKey)) {
        continue;
      }
      visitedUrls.add(canonicalKey);
      pageCount++;

      final resp = await _performRequest(req, cancelToken: cancelToken);
      session.ruleUrl = resp.finalUrl;
      if (pageCount == 1) {
        firstStatus = resp.statusCode;
        firstFinalUrl = resp.finalUrl;
        detectedCharset = resp.detectedCharset;
        visitedUrls.add(_canonicalUrlKey(resp.finalUrl));
      }

      final preUpdateRaw = source.ruleToc.preUpdateJs.trim();
      if (preUpdateRaw.isNotEmpty) {
        final preUpdateRule =
            preUpdateRaw.contains('<js>') ||
                preUpdateRaw.toLowerCase().startsWith('@js:')
            ? preUpdateRaw
            : '@js:$preUpdateRaw';
        await evaluator.evaluateString(
          resp.body,
          preUpdateRule,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
      }

      final blocksRes = await evaluator.evaluateListBlocks(
        resp.body,
        source.ruleToc.chapterList,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (blocksRes.reversed) {
        reverseAll = true;
      }
      if (pageCount == 1 && blocksRes.items.isEmpty) {
        throw SourceParseFailure(
          message:
              'Legado ruleToc.chapterList matched 0 elements (${source.ruleToc.chapterList})',
          sourceId: providerId,
          step: 'toc',
          rule: source.ruleToc.chapterList,
        );
      }

      final isVolumeRule = source.ruleToc.isVolume.trim();
      final formatJsRaw = source.ruleToc.formatJs.trim();
      for (final block in blocksRes.items) {
        cancelToken?.throwIfCancelled();
        session.chapterVars.clear();
        session.chapterTitle = '';
        session.chapterUrl = '';
        session.chapterIndex = chapters.length;

        if (isVolumeRule.isNotEmpty) {
          final volVal = (await evaluator.evaluateString(
            block,
            isVolumeRule,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          )).trim().toLowerCase();
          if (volVal.isNotEmpty &&
              volVal != 'false' &&
              volVal != '0' &&
              volVal != 'null' &&
              volVal != 'undefined') {
            continue;
          }
        }

        var title = await evaluator.evaluateString(
          block,
          source.ruleToc.chapterName,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (title.isEmpty) continue;

        if (formatJsRaw.isNotEmpty) {
          session.chapterTitle = title;
          final formatRule =
              formatJsRaw.contains('<js>') ||
                  formatJsRaw.toLowerCase().startsWith('@js:')
              ? formatJsRaw
              : '@js:$formatJsRaw';
          final formatted = (await evaluator.evaluateString(
            title,
            formatRule,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          )).trim();
          if (formatted.isNotEmpty) {
            title = formatted;
          }
        }
        session.chapterTitle = title;

        final rawUrl = source.ruleToc.chapterUrl.trim().isEmpty
            ? ''
            : await evaluator.evaluateString(
                block,
                source.ruleToc.chapterUrl,
                baseUrl: resp.finalUrl,
                session: session,
                cancelToken: cancelToken,
              );
        final resolvedUrl = rawUrl.isEmpty
            ? resp.finalUrl
            : (_isBareNonHttpIdentifier(rawUrl) &&
                      _startsWithJsRule(source.ruleContent.content))
                  ? rawUrl.trim()
                  : LegadoRuleEvaluator.resolveUrlSpec(rawUrl, resp.finalUrl);
        chapters.add(
          ChapterMeta(
            bookId: firstFinalUrl,
            chapterIndex: chapters.length,
            title: title,
            url: resolvedUrl,
            updatedAt: now,
          ),
        );
        chapterVarsList.add(Map<String, String>.from(session.chapterVars));
      }
      session.chapterVars.clear();

      final nextTocRule = source.ruleToc.nextTocUrl.trim();
      if (nextTocRule.isNotEmpty) {
        final nextRawUrls = await evaluator.evaluateList(
          resp.body,
          nextTocRule,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        for (final rawNext in nextRawUrls) {
          final trimmedNext = rawNext.trim();
          if (trimmedNext.isEmpty) continue;
          final resolvedNext = LegadoRuleEvaluator.resolveUrlSpec(
            trimmedNext,
            resp.finalUrl,
          );
          final key = _canonicalUrlKey(resolvedNext);
          if (!visitedUrls.contains(key) &&
              !pendingQueue.any((u) => _canonicalUrlKey(u) == key)) {
            pendingQueue.add(resolvedNext);
          }
        }
      }
    }

    final shouldReverse = reverseAll || session.reverseToc;
    final finalChapters = shouldReverse
        ? _reindexChapters(chapters.reversed.toList(growable: false))
        : chapters;
    final orderedVars = shouldReverse
        ? chapterVarsList.reversed.toList(growable: false)
        : chapterVarsList;
    for (var i = 0; i < finalChapters.length; i++) {
      final v = orderedVars[i];
      if (v.isNotEmpty) {
        _chapterVarsByIndex[i] = v;
        final u = finalChapters[i].url;
        if (u != null && u.isNotEmpty) {
          _chapterVarsByUrl[_canonicalUrlKey(u)] = v;
        }
      }
    }
    session.totalChapterNum = finalChapters.length;

    sw.stop();
    return (
      chapters: finalChapters,
      trace: SourceDebugTrace(
        step: 'toc',
        elapsedMs: sw.elapsedMilliseconds,
        httpStatus: firstStatus,
        requestUrl: firstFinalUrl,
        matchedPreview: finalChapters.isEmpty
            ? '0 chapters'
            : '${finalChapters.length} chapters across $pageCount page(s) (charset=$detectedCharset)',
        logs: List<String>.unmodifiable(session.logs),
      ),
    );
    } finally {
      _syncSession(session);
    }
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => _getChapterContentImpl(chapter, cancelToken: cancelToken),
  );

  Future<({ChapterContent content, SourceDebugTrace trace})>
  _getChapterContentImpl(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    _ensureSupported(
      stepWebView: source.ruleContent.webView,
      stepName: 'ruleContent',
    );

    final rawChapterUrl = chapter.url;
    if (rawChapterUrl == null || rawChapterUrl.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'ChapterMeta.url is empty for ${chapter.title}',
        sourceId: providerId,
        step: 'content',
      );
    }
    evaluator.guardUnsupportedRules(<String?>[
      rawChapterUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleContent.content,
      source.ruleContent.title,
      source.ruleContent.nextContentUrl,
      source.ruleContent.replaceRegex,
    ]);

    final urlKey = _canonicalUrlKey(rawChapterUrl);
    final seededChapterVars =
        _chapterVarsByIndex[chapter.chapterIndex] ?? _chapterVarsByUrl[urlKey];
    final session = _createSession(
      chapterTitle: chapter.title,
      chapterUrl: rawChapterUrl,
      chapterIndex: chapter.chapterIndex,
      chapterVars: seededChapterVars != null
          ? Map<String, String>.from(seededChapterVars)
          : <String, String>{},
      ruleUrl: rawChapterUrl,
    );
    try {
      final baseHeaders = await evaluator.evaluateHeaders(
      baseUrl: source.effectiveBaseUrl,
      session: session,
      cancelToken: cancelToken,
    );

    final visitedUrls = <String>{};
    final pageTexts = <String>[];
    final pendingQueue = <String>[rawChapterUrl];
    var pageCount = 0;
    var firstStatus = 200;
    var firstFinalUrl = rawChapterUrl;
    var detectedCharset = 'utf-8';
    var resolvedChapterTitle = chapter.title;

    final contentRule = source.ruleContent.content;
    final contentTitleRule = source.ruleContent.title.trim();
    final contentStartsWithJs = _startsWithJsRule(contentRule);

    while (pendingQueue.isNotEmpty && pageCount < maxContentPages) {
      cancelToken?.throwIfCancelled();
      final currentSpec = pendingQueue.removeAt(0);
      final isBareJsChapterId =
          contentStartsWithJs && _isBareNonHttpIdentifier(currentSpec);

      final String pageInput;
      final String evalBaseUrl;
      if (isBareJsChapterId) {
        final bareId = currentSpec.trim();
        if (!visitedUrls.add(bareId)) continue;
        pageCount++;
        if (pageCount == 1) {
          firstStatus = 200;
          firstFinalUrl = bareId;
          detectedCharset = 'direct-js';
        }
        pageInput = bareId;
        evalBaseUrl = source.effectiveBaseUrl;
      } else {
        final req = await evaluator.parseUrlSpecAsync(
          currentSpec,
          baseUrl: source.effectiveBaseUrl,
          defaultHeaders: baseHeaders,
          defaultCharset: source.charset,
          session: session,
          cancelToken: cancelToken,
        );
        _ensureSupported(stepWebView: req.webView, stepName: 'chapterUrl');

        final key = _canonicalUrlKey(req.url);
        if (visitedUrls.contains(key)) continue;
        visitedUrls.add(key);
        pageCount++;

        final resp = await _performRequest(req, cancelToken: cancelToken);
        session.ruleUrl = resp.finalUrl;

        if (pageCount == 1) {
          firstStatus = resp.statusCode;
          firstFinalUrl = resp.finalUrl;
          detectedCharset = resp.detectedCharset;
          visitedUrls.add(_canonicalUrlKey(resp.finalUrl));
        }
        pageInput = resp.body;
        evalBaseUrl = resp.finalUrl;
      }

      if (pageCount == 1 && contentTitleRule.isNotEmpty) {
        final extractedTitle = (await evaluator.evaluateString(
          pageInput,
          contentTitleRule,
          baseUrl: evalBaseUrl,
          session: session,
          cancelToken: cancelToken,
        )).trim();
        if (extractedTitle.isNotEmpty) {
          resolvedChapterTitle = extractedTitle;
          session.chapterTitle = extractedTitle;
        }
      }

      final pageText = await evaluator.evaluateString(
        pageInput,
        contentRule,
        baseUrl: evalBaseUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (pageText.trim().isNotEmpty) {
        pageTexts.add(pageText.trim());
      }

      final nextContentRule = source.ruleContent.nextContentUrl.trim();
      if (nextContentRule.isNotEmpty) {
        final nextRawUrls = await evaluator.evaluateList(
          pageInput,
          nextContentRule,
          baseUrl: evalBaseUrl,
          session: session,
          cancelToken: cancelToken,
        );
        for (final rawNext in nextRawUrls) {
          final trimmedNext = rawNext.trim();
          if (trimmedNext.isEmpty) continue;
          final resolvedNext =
              contentStartsWithJs && _isBareNonHttpIdentifier(trimmedNext)
              ? trimmedNext
              : LegadoRuleEvaluator.resolveUrlSpec(trimmedNext, evalBaseUrl);
          final nextKey = _canonicalUrlKey(resolvedNext);
          if (!visitedUrls.contains(nextKey) &&
              !pendingQueue.any((u) => _canonicalUrlKey(u) == nextKey)) {
            pendingQueue.add(resolvedNext);
          }
        }
      }
    }

    var text = pageTexts.join('\n');

    final replaceRegexRaw = source.ruleContent.replaceRegex.trim();
    if (session.useReplaceRule &&
        replaceRegexRaw.isNotEmpty &&
        text.isNotEmpty) {
      final lowerReplace = replaceRegexRaw.toLowerCase();
      final isJsReplace =
          lowerReplace.startsWith('@js:') || lowerReplace.startsWith('<js>');
      final spec = (replaceRegexRaw.startsWith('##') || isJsReplace)
          ? replaceRegexRaw
          : '##$replaceRegexRaw';
      final replaceBaseUrl =
          SourceHttpClient.tryNormalizeHttpUri(firstFinalUrl) != null
          ? firstFinalUrl
          : source.effectiveBaseUrl;
      text = await evaluator.evaluateString(
        text,
        spec,
        baseUrl: replaceBaseUrl,
        session: session,
        cancelToken: cancelToken,
      );
    }

    text = _postProcessHtmlIfNeeded(text, contentRule);

    if (text.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'Legado ruleContent.content extracted empty text',
        sourceId: providerId,
        step: 'content',
        rule: source.ruleContent.content,
      );
    }

    sw.stop();
    return (
      content: ChapterContent(
        chapterIndex: chapter.chapterIndex,
        title: resolvedChapterTitle,
        rawText: text,
        sourceUrl: firstFinalUrl,
        fetchedAt: DateTime.now().toUtc(),
      ),
      trace: SourceDebugTrace(
        step: 'content',
        elapsedMs: sw.elapsedMilliseconds,
        httpStatus: firstStatus,
        requestUrl: firstFinalUrl,
        matchedPreview:
            '(${pageCount}p, $detectedCharset) ${text.length > 50 ? "${text.substring(0, 50)}..." : text}',
        logs: List<String>.unmodifiable(session.logs),
      ),
    );
    } finally {
      if (session.chapterVars.isNotEmpty) {
        final saved = Map<String, String>.from(session.chapterVars);
        _chapterVarsByIndex[chapter.chapterIndex] = saved;
        _chapterVarsByUrl[urlKey] = saved;
      }
      _syncSession(session);
    }
  }

  Future<BookSearchItem?> _tryExtractRedirectDetailSearchItem({
    required HttpFetchResult resp,
    required String keyword,
    required bool redirected,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final infoRule = source.ruleBookInfo;
    if (infoRule.webView) return null;
    if (infoRule.name.trim().isEmpty && infoRule.init.trim().isEmpty) {
      return null;
    }

    try {
      session.bookUrl = resp.finalUrl;
      var infoInput = resp.body;
      if (infoRule.init.trim().isNotEmpty) {
        final initVal = await evaluator.evaluateInitRule(
          infoInput,
          infoRule.init,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (initVal.isNotEmpty) {
          infoInput = initVal;
        }
      }

      var title = infoRule.name.trim().isEmpty
          ? session.bookName.trim()
          : (await evaluator.evaluateString(
              infoInput,
              infoRule.name,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            )).trim();
      if (title.isEmpty && infoRule.name.trim().isEmpty) {
        title = session.bookName.trim();
      }
      if (title.isEmpty) return null;
      session.bookName = title;

      var author = infoRule.author.trim().isEmpty
          ? session.bookAuthor.trim()
          : (await evaluator.evaluateString(
              infoInput,
              infoRule.author,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            )).trim();
      if (author.isEmpty && session.bookAuthor.trim().isNotEmpty) {
        author = session.bookAuthor.trim();
      }
      session.bookAuthor = author;

      String? kind;
      if (infoRule.kind.trim().isNotEmpty) {
        final rawKind = await evaluator.evaluateString(
          infoInput,
          infoRule.kind,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        kind = _nullableTrimmed(rawKind) ?? _nullableTrimmed(session.bookKind);
      } else {
        kind = _nullableTrimmed(session.bookKind);
      }
      session.bookKind = kind ?? '';

      var lastChapter = '';
      if (infoRule.lastChapter.trim().isNotEmpty) {
        lastChapter = await evaluator.evaluateString(
          infoInput,
          infoRule.lastChapter,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (lastChapter.isEmpty && session.bookLastChapterName.isNotEmpty) {
          lastChapter = session.bookLastChapterName;
        }
      } else {
        lastChapter = session.bookLastChapterName;
      }
      session.bookLastChapterName = lastChapter;

      var intro = '';
      if (infoRule.intro.trim().isNotEmpty) {
        final rawIntro = await evaluator.evaluateString(
          infoInput,
          infoRule.intro,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        intro = _postProcessHtmlIfNeeded(rawIntro, infoRule.intro);
        if (intro.isEmpty && session.bookIntro.isNotEmpty) {
          intro = session.bookIntro;
        }
      } else {
        intro = session.bookIntro;
      }
      session.bookIntro = intro;

      String? coverUrl;
      if (infoRule.coverUrl.trim().isNotEmpty) {
        final rawCover = await evaluator.evaluateString(
          infoInput,
          infoRule.coverUrl,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        coverUrl = _resolveOptional(
          rawCover.trim().isNotEmpty ? rawCover : session.bookCoverUrl,
          resp.finalUrl,
        );
      } else {
        coverUrl = _resolveOptional(session.bookCoverUrl, resp.finalUrl);
      }
      session.bookCoverUrl = coverUrl ?? '';

      var rawTocUrl = infoRule.tocUrl.trim().isEmpty
          ? session.tocUrl.trim()
          : (await evaluator.evaluateString(
              infoInput,
              infoRule.tocUrl,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            )).trim();
      if (rawTocUrl.isEmpty && session.tocUrl.trim().isNotEmpty) {
        rawTocUrl = session.tocUrl.trim();
      }

      final matchedCondition =
          redirected ||
          (keyword.trim().isNotEmpty && title.contains(keyword.trim())) ||
          rawTocUrl.isNotEmpty ||
          author.isNotEmpty;
      if (!matchedCondition) return null;

      session.tocUrl = rawTocUrl.isEmpty
          ? resp.finalUrl
          : LegadoRuleEvaluator.resolveUrlSpec(rawTocUrl, resp.finalUrl);

      return BookSearchItem(
        sourceId: providerId,
        providerType: type,
        bookUrl: resp.finalUrl,
        title: title,
        author: author,
        coverUrl: coverUrl,
        intro: intro,
        latestChapterTitle: lastChapter,
        kind: kind,
      );
    } on JsExecutionFailure {
      return null;
    }
  }

  static List<ChapterMeta> _reindexChapters(List<ChapterMeta> chapters) {
    return List<ChapterMeta>.generate(
      chapters.length,
      (i) => chapters[i].copyWith(chapterIndex: i),
      growable: false,
    );
  }

  static String _canonicalUrlKey(String url) {
    final normalized = SourceHttpClient.tryNormalizeHttpUri(url);
    if (normalized == null) return url.trim();
    return normalized.toString();
  }

  static String? _resolveOptional(String rawUrl, String baseUrl) {
    if (rawUrl.trim().isEmpty) return null;
    return SourceHttpClient.resolveUrl(rawUrl, baseUrl);
  }

  static String? _nullableTrimmed(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static final RegExp _urlOptionsSuffixPattern = RegExp(r',\s*\{[\s\S]*\}$');
  static final RegExp _relativeWebFileExtPattern = RegExp(
    r'\.(?:s?html?|xhtml|php\d*|aspx?|jsp|jspx|do|action|json|xml|txt|cgi|py|rb|pl|cfm)$',
    caseSensitive: false,
  );

  static bool _startsWithJsRule(String rule) {
    final lower = rule.trimLeft().toLowerCase();
    return lower.startsWith('@js:') || lower.startsWith('<js>');
  }

  static bool _isBareNonHttpIdentifier(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        trimmed.contains('://') ||
        trimmed.startsWith('//')) {
      return false;
    }
    if (trimmed.contains('/') || trimmed.contains(r'\')) {
      return false;
    }
    if (trimmed.contains('?') || trimmed.contains('#')) {
      return false;
    }
    if (lower.startsWith('@js:') ||
        lower.contains('<js>') ||
        (trimmed.contains('{{') && trimmed.contains('}}'))) {
      return false;
    }
    if (_urlOptionsSuffixPattern.hasMatch(trimmed)) {
      return false;
    }
    if (_relativeWebFileExtPattern.hasMatch(trimmed)) {
      return false;
    }
    if (SourceHttpClient.tryNormalizeHttpUri(trimmed) != null) {
      return false;
    }
    return true;
  }

  static int? _parseWordCount(String raw) {
    final cleaned = raw.replaceAll(_nonDigitRegex, '');
    if (cleaned.isEmpty) return null;
    return int.tryParse(cleaned);
  }

  static final RegExp _htmlTagOrEntityPattern = RegExp(
    r'<(?:/?[a-zA-Z][a-zA-Z0-9]*\b[^>]*>|br\s*/?>)|&(?:#\d+|#x[0-9a-fA-F]+|nbsp|amp|lt|gt|quot|apos|ldquo|rdquo|mdash|hellip);',
  );

  static String _postProcessHtmlIfNeeded(String text, String rule) {
    if (text.isEmpty || rule.trim().isEmpty) return text;
    final lower = rule.toLowerCase();
    final hasRawHtml = lower.contains('@html') || lower.contains('@all');
    if (!hasRawHtml) return text;
    final hasPostProc =
        rule.contains('##') || lower.contains('<js>') || lower.contains('@js:');
    if (!hasPostProc) return text;
    if (!_htmlTagOrEntityPattern.hasMatch(text)) return text;
    return LegadoSelectorEngine.htmlToParagraphs(text);
  }

  Future<HttpFetchResult> _performRequest(
    LegadoRequestSpec req, {
    CancellationToken? cancelToken,
  }) async {
    final trimmedUrl = req.url.trim();
    if (trimmedUrl.length >= 5 &&
        trimmedUrl.substring(0, 5).toLowerCase() == 'data:') {
      return _decodeDataUrl(trimmedUrl, explicitCharset: req.charset);
    }
    return httpClient.request(
      req.url,
      method: req.method,
      data: req.body,
      headers: req.headers,
      charsetOverride: req.charset,
      rateLimitMs: effectiveRateLimitMs,
      useCookieJar: source.enabledCookieJar,
      cancelToken: cancelToken,
    );
  }

  HttpFetchResult _decodeDataUrl(String dataUrl, {String? explicitCharset}) {
    final rest = dataUrl.substring(5);
    final commaIdx = rest.indexOf(',');
    if (commaIdx == -1) {
      throw SourceParseFailure(
        message: 'Malformed data: URL missing comma separator',
        sourceId: providerId,
        step: 'request',
      );
    }

    final metaRaw = rest.substring(0, commaIdx);
    final payload = rest.substring(commaIdx + 1);
    final metaParts = metaRaw.split(';');
    var isBase64 = false;
    String? urlCharset;
    final mediaParts = <String>[];
    for (var i = 0; i < metaParts.length; i++) {
      final part = metaParts[i].trim();
      if (part.isEmpty) continue;
      final lower = part.toLowerCase();
      if (i == metaParts.length - 1 && lower == 'base64') {
        isBase64 = true;
        continue;
      }
      if (lower.startsWith('charset=')) {
        urlCharset = part.substring('charset='.length).trim();
      }
      mediaParts.add(part);
    }
    final mediaType = mediaParts.join(';');

    final Uint8List rawBytes;
    if (isBase64) {
      var b64 = payload.replaceAll(_whitespaceRegex, '');
      if (b64.contains('%')) {
        try {
          b64 = Uri.decodeComponent(b64).replaceAll(_whitespaceRegex, '');
        } catch (_) {}
      }
      final rem = b64.length % 4;
      if (rem != 0) {
        b64 = b64 + ('=' * (4 - rem));
      }
      rawBytes = Uint8List.fromList(base64.decode(b64));
    } else {
      final effectiveCharset =
          (explicitCharset ?? urlCharset ?? '').trim();
      final builder = BytesBuilder(copy: false);
      var i = 0;
      while (i < payload.length) {
        final cu = payload.codeUnitAt(i);
        if (cu == 0x25 /* % */ && i + 2 < payload.length) {
          final hi = _hexNibble(payload.codeUnitAt(i + 1));
          final lo = _hexNibble(payload.codeUnitAt(i + 2));
          if (hi >= 0 && lo >= 0) {
            builder.addByte((hi << 4) | lo);
            i += 3;
            continue;
          }
        }
        // Preserve surrogate pairs / multi-byte non-ASCII chars cleanly in declared charset.
        if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < payload.length) {
          final low = payload.codeUnitAt(i + 1);
          if (low >= 0xDC00 && low <= 0xDFFF) {
            builder.add(
              SourceHttpClient.encodeTextBytes(
                payload.substring(i, i + 2),
                charset: effectiveCharset,
              ),
            );
            i += 2;
            continue;
          }
        }
        if (cu < 0x80) {
          builder.addByte(cu);
        } else {
          builder.add(
            SourceHttpClient.encodeTextBytes(
              payload.substring(i, i + 1),
              charset: effectiveCharset,
            ),
          );
        }
        i++;
      }
      rawBytes = builder.toBytes();
    }

    final decoded = SourceHttpClient.decodeResponseBytes(
      rawBytes,
      explicitCharset: explicitCharset ?? urlCharset,
      contentTypeHeader: mediaType,
    );
    return HttpFetchResult(
      statusCode: 200,
      finalUrl: dataUrl,
      body: decoded.text,
      rawBytes: rawBytes,
      detectedCharset: decoded.charsetName,
      headers: const <String, String>{},
    );
  }

  static int _hexNibble(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    return -1;
  }
}
