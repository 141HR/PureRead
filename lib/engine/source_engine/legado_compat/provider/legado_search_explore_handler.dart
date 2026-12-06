import 'dart:convert';

import '../../../../domain/domain.dart';
import '../legado_explore_parser.dart';
import '../legado_source.dart';
import 'legado_book_list_parser.dart';
import 'legado_provider_context.dart';

/// Handles Legado `search`, `getExploreCategories`, and `explore` operations.
abstract final class LegadoSearchExploreHandler {
  static const String _exploreRawJsPrefix = '__PURE_EXPLORE_RAW__:';
  static final RegExp _atJsRegex = RegExp(r'@js:', caseSensitive: false);
  static final RegExp _jsTagBlockRegex = RegExp(
    r'<js>[\s\S]*?</js>',
    caseSensitive: false,
  );

  static Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    LegadoProviderContext ctx,
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    ctx.ensureSupported(stepName: 'search');
    final source = ctx.source;
    ctx.evaluator.guardUnsupportedRules(<String?>[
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
        sourceId: ctx.providerId,
      );
    }
    if (source.normalizedBaseUrl.isEmpty) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source has non-HTTP or malformed bookSourceUrl: "${source.bookSourceUrl}"',
        feature: 'malformed_base_url',
        sourceId: ctx.providerId,
      );
    }

    ctx.javaVars.clear();
    ctx.resetBookState();
    final session = ctx.createSession(searchKeyword: keyword);
    var succeeded = false;
    try {
      final baseHeaders = await ctx.evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );

      final req = await ctx.evaluator.parseUrlSpecAsync(
        rawSearchUrl,
        baseUrl: source.effectiveBaseUrl,
        defaultHeaders: baseHeaders,
        defaultCharset: source.charset,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      ctx.ensureSupported(stepWebView: req.webView, stepName: 'searchUrl');

      final resp = await ctx.performRequest(req, cancelToken: cancelToken);
      session.ruleUrl = resp.finalUrl;

      final blocksRes = await ctx.evaluator.evaluateListBlocks(
        resp.body,
        source.ruleSearch.bookList,
        baseUrl: resp.finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (blocksRes.items.isEmpty) {
        final redirected =
            LegadoProviderContext.canonicalUrlKey(resp.finalUrl) !=
            LegadoProviderContext.canonicalUrlKey(req.url);
        if (redirected || source.ruleBookInfo.name.trim().isNotEmpty) {
          final fallbackItem =
              await LegadoBookListParser.tryExtractRedirectDetailSearchItem(
                ctx,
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
          sourceId: ctx.providerId,
          step: 'search',
          rule: source.ruleSearch.bookList,
        );
      }

      final items = await LegadoBookListParser.extractBookListItems(
        ctx,
        blocks: blocksRes.items,
        reversed: blocksRes.reversed,
        rules: _searchRules(source),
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
        ctx.syncSession(session);
      } else {
        ctx.syncOnFailure(session);
      }
    }
  }

  static Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  getExploreCategories(
    LegadoProviderContext ctx, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    final source = ctx.source;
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

    final cached = ctx.cachedExploreCategories;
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
      ctx.evaluator.guardUnsupportedRules(<String?>[
        rawExploreUrl,
        source.rawHeader,
        source.jsLib,
      ]);
      final session = ctx.createSession();
      try {
        final wrappedRule = _wrapExploreJsRule(rawExploreUrl);
        final evaluated = await ctx.evaluator.evaluateString(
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
        ctx.syncSession(session);
      }
    }

    var specToParse = resolvedExploreSpec.trim();
    if (specToParse.startsWith('"') && specToParse.endsWith('"')) {
      try {
        final unwrapped = jsonDecode(specToParse);
        if (unwrapped is String) {
          specToParse = unwrapped;
        }
      } catch (_) {}
    }

    final parsed = List<ExploreCategory>.unmodifiable(
      LegadoExploreParser.parse(specToParse),
    );
    ctx.cachedExploreCategories = parsed;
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

  static Future<({List<BookSearchItem> items, SourceDebugTrace trace})> explore(
    LegadoProviderContext ctx,
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    final source = ctx.source;

    final rawExploreItemUrl = category.url.trim();
    if (rawExploreItemUrl.isEmpty) {
      throw SourceParseFailure(
        message:
            'ExploreCategory "${category.title}" has empty url (group headers cannot be explored directly)',
        sourceId: ctx.providerId,
        step: 'explore',
      );
    }

    final exploreWebView =
        source.ruleExplore.webView ||
        (source.ruleExplore.isEmpty && source.ruleSearch.webView);
    ctx.ensureSupported(stepWebView: exploreWebView, stepName: 'explore');

    final rules = _mergedExploreRules(source);
    ctx.evaluator.guardUnsupportedRules(<String?>[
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
        sourceId: ctx.providerId,
      );
    }

    if (page == 1 && rules.bookList.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'Legado ruleExplore.bookList is empty',
        sourceId: ctx.providerId,
        step: 'explore',
        rule: rules.bookList,
      );
    }

    ctx.resetBookState();
    final session = ctx.createSession();
    var succeeded = false;
    try {
      final baseHeaders = await ctx.evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );

      final req = await ctx.evaluator.parseUrlSpecAsync(
        rawExploreItemUrl,
        baseUrl: source.effectiveBaseUrl,
        defaultHeaders: baseHeaders,
        defaultCharset: source.charset,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      ctx.ensureSupported(stepWebView: req.webView, stepName: 'exploreUrl');

      final resp = await ctx.performRequest(req, cancelToken: cancelToken);
      session.ruleUrl = resp.finalUrl;

      final blocksRes = await ctx.evaluator.evaluateListBlocks(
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
          sourceId: ctx.providerId,
          step: 'explore',
          rule: rules.bookList,
        );
      }

      final items = await LegadoBookListParser.extractBookListItems(
        ctx,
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
        ctx.syncSession(session);
      } else {
        ctx.syncOnFailure(session);
      }
    }
  }

  static LegadoBookListRules _searchRules(LegadoBookSource source) => (
    bookList: source.ruleSearch.bookList,
    name: source.ruleSearch.name,
    author: source.ruleSearch.author,
    bookUrl: source.ruleSearch.bookUrl,
    coverUrl: source.ruleSearch.coverUrl,
    intro: source.ruleSearch.intro,
    lastChapter: source.ruleSearch.lastChapter,
    kind: source.ruleSearch.kind,
  );

  static LegadoBookListRules _mergedExploreRules(LegadoBookSource source) {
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
}
