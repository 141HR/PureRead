import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:html/parser.dart' as html_parser;

import '../../../domain/domain.dart';
import '../../../shared/crypto/pure_crypto.dart';
import '../../../shared/network/url_utils.dart';
import '../js_runtime_helpers.dart';
import '../parsing/legado_jsoup_bridge.dart';
import '../parsing/legado_selector_engine.dart';
import '../parsing/source_charset_codec.dart';
import 'legado_cryptojs_shim.dart';
import 'legado_js_async_rewriter.dart';
import 'legado_rhino_compat_prelude.dart';
import 'legado_source.dart';

part 'legado_rule_evaluator_js_runtime.dart';
part 'legado_rule_evaluator_pipeline.dart';
part 'legado_rule_evaluator_prelude.dart';
part 'legado_rule_evaluator_url.dart';

/// Parsed HTTP request specification derived from a Legado URL expression.
class LegadoRequestSpec {
  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;
  final bool webView;

  const LegadoRequestSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const <String, String>{},
    this.charset,
    this.webView = false,
  });
}

/// Cached entry stored by Legado `cache.put(key, value, saveSeconds?)`.
class LegadoCacheEntry {
  final String value;
  final int? expiresAtMs;

  const LegadoCacheEntry(this.value, this.expiresAtMs);

  bool isExpired(int nowMs) {
    final exp = expiresAtMs;
    return exp != null && nowMs > exp;
  }
}

/// Mutable per-operation / per-provider state shared across Legado rule and JS
/// evaluations (`java.put`/`java.get`, `book.putVariable`/`book.getVariable`,
/// `cache.get`/`cache.put`, `source.getVariable`/`setVariable`, cookie
/// mutations, and debug logs).
class LegadoEvalSession {
  final Map<String, String> javaVars;
  final Map<String, String> bookVars;
  final Map<String, String> chapterVars;
  final Map<String, LegadoCacheEntry> cacheEntries;
  final Map<String, String> cachedFiles;
  final Map<String, String> cookieSnapshotByHost = <String, String>{};
  final List<({String type, String url, String value})> _pendingCookieOps =
      <({String type, String url, String value})>[];
  final List<String> logs = <String>[];

  String sourceVariable;
  String loginHeader;
  String bookName;
  String bookUrl;
  String tocUrl;
  String bookAuthor;
  String bookKind;
  String bookIntro;
  String bookCoverUrl;
  String bookCustomIntro;
  String bookLastChapterName;
  bool bookCanUpdate;
  String bookVariable;
  String bookCustomVariable;
  String chapterTitle;
  String chapterUrl;
  int chapterIndex;
  int totalChapterNum;
  bool reverseToc;
  bool useReplaceRule;
  String ruleUrl;
  String searchKeyword;

  LegadoEvalSession({
    this.sourceVariable = '',
    this.loginHeader = '',
    this.bookName = '',
    this.bookUrl = '',
    this.tocUrl = '',
    this.bookAuthor = '',
    this.bookKind = '',
    this.bookIntro = '',
    this.bookCoverUrl = '',
    this.bookCustomIntro = '',
    this.bookLastChapterName = '',
    this.bookCanUpdate = true,
    this.bookVariable = '',
    this.bookCustomVariable = '',
    this.chapterTitle = '',
    this.chapterUrl = '',
    this.chapterIndex = 0,
    this.totalChapterNum = 0,
    this.reverseToc = false,
    this.useReplaceRule = true,
    this.ruleUrl = '',
    this.searchKeyword = '',
    Map<String, String>? javaVars,
    Map<String, String>? bookVars,
    Map<String, String>? chapterVars,
    Map<String, LegadoCacheEntry>? cacheEntries,
    Map<String, String>? cachedFiles,
  }) : javaVars = javaVars ?? <String, String>{},
       bookVars = bookVars ?? <String, String>{},
       chapterVars = chapterVars ?? <String, String>{},
       cacheEntries = cacheEntries ?? <String, LegadoCacheEntry>{},
       cachedFiles = cachedFiles ?? <String, String>{};

  /// Looks up a variable across `javaVars -> chapterVars -> bookVars`.
  String getVarWithFallback(String key) {
    if (javaVars.containsKey(key)) return javaVars[key] ?? '';
    if (chapterVars.containsKey(key)) return chapterVars[key] ?? '';
    syncBookVarsFromVariable();
    if (bookVars.containsKey(key)) return bookVars[key] ?? '';
    return '';
  }

  /// Lazily seeds [bookVars] from a JSON-object [bookVariable] string when
  /// [bookVars] has not yet been populated.
  void syncBookVarsFromVariable() {
    if (bookVars.isNotEmpty) return;
    final trimmed = bookVariable.trimLeft();
    if (!trimmed.startsWith('{')) return;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        for (final e in decoded.entries) {
          bookVars[e.key.toString()] = e.value?.toString() ?? '';
        }
      }
    } catch (_) {}
  }

  Future<void> preloadCookies(
    SourceHttpGateway httpClient,
    List<String> urls,
  ) async {
    for (final raw in urls) {
      final uri = tryNormalizeHttpUri(raw);
      if (uri == null) continue;
      final hostKey = hostKeyForUri(uri);
      if (cookieSnapshotByHost.containsKey(hostKey)) continue;
      cookieSnapshotByHost[hostKey] = await httpClient.getCookie(uri.toString());
    }
  }

  String getCookieSync(String urlOrDomain) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return '';
    return cookieSnapshotByHost[hostKeyForUri(uri)] ?? '';
  }

  String getCookieKeySync(String urlOrDomain, String key) {
    final raw = getCookieSync(urlOrDomain);
    if (raw.isEmpty || key.isEmpty) return '';
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      if (k == key) {
        return part.substring(idx + 1).trim();
      }
    }
    return '';
  }

  void setCookieSync(String urlOrDomain, String cookieValue) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = hostKeyForUri(uri);
    final existing = cookieSnapshotByHost[hostKey] ?? '';
    cookieSnapshotByHost[hostKey] = existing.isEmpty
        ? cookieValue
        : '$existing; $cookieValue';
    _pendingCookieOps.add((
      type: 'set',
      url: uri.toString(),
      value: cookieValue,
    ));
  }

  void removeCookieSync(String urlOrDomain) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = hostKeyForUri(uri);
    cookieSnapshotByHost[hostKey] = '';
    _pendingCookieOps.add((type: 'remove', url: uri.toString(), value: ''));
  }

  Future<void> flushCookies(SourceHttpGateway httpClient) async {
    if (_pendingCookieOps.isEmpty) return;
    final ops = List.of(_pendingCookieOps);
    _pendingCookieOps.clear();
    for (final op in ops) {
      if (op.type == 'remove') {
        await httpClient.removeCookie(op.url);
      } else if (op.type == 'set') {
        await httpClient.setCookie(op.url, op.value);
      }
    }
  }
}

sealed class _RuleStage {
  const _RuleStage();
}

final class _SelectorStage extends _RuleStage {
  final String rule;
  const _SelectorStage(this.rule);
}

final class _JsStage extends _RuleStage {
  final String code;
  const _JsStage(this.code);
}

/// Evaluates Legado v3 URL expressions, selectors, regex replacements, mustache
/// templates, and embedded `<js>` / `@js:` scripts inside [JsRuntime].
class LegadoRuleEvaluator {
  /// Upper bound for `java.ajaxAll` batches so a book source cannot fan out an
  /// unbounded number of concurrent requests.
  static const int maxAjaxAllBatchSize = 50;

  static const int maxCachedAsyncRewrites = 64;

  static final Expando<_ScopedJsRuntimeState> _runtimeScopes =
      Expando<_ScopedJsRuntimeState>('legadoRuleEvaluatorRuntime');

  static final _AsyncRewriteLruCache _asyncRewriteCache =
      _AsyncRewriteLruCache(maxCachedAsyncRewrites);

  static final RegExp _javaWebViewCallRegex = RegExp(
    r'\bjava\.webView\b(?!UA)',
  );

  final String sourceId;
  final LegadoBookSource? source;
  final SourceHttpGateway? httpClient;
  final JsRuntimeFactory? jsRuntimeFactory;
  final Duration jsTimeout;
  final int memoryLimitBytes;

  const LegadoRuleEvaluator({
    required this.sourceId,
    this.source,
    this.httpClient,
    this.jsRuntimeFactory,
    this.jsTimeout = const Duration(seconds: 5),
    this.memoryLimitBytes = kDefaultJsMemoryLimitBytes,
  });

  /// Whether this evaluator currently retains an active JS VM.
  bool get hasActiveJsRuntime {
    final rt = _runtimeScopes[this]?.runtime;
    if (rt is ManagedJsRuntime) return rt.isRuntimeActive;
    return rt != null;
  }

  /// Generation counter of the scoped [ManagedJsRuntime], or `-1` if
  /// uninitialized or not exposed by the runtime.
  int get jsRuntimeGeneration {
    final rt = _runtimeScopes[this]?.runtime;
    if (rt is ManagedJsRuntime) return rt.runtimeGeneration;
    return -1;
  }

  /// Disposes any scoped [JsRuntime] held for this evaluator instance.
  Future<void> dispose() async {
    final scope = _runtimeScopes[this];
    if (scope != null) {
      _runtimeScopes[this] = null;
      await scope.dispose();
    }
  }

  _ScopedJsRuntimeState _obtainRuntimeScope() =>
      _runtimeScopes[this] ??= _ScopedJsRuntimeState(evaluator: this);

  /// Synchronous static URL parser (supports `{{key}}`, `{{page}}`, `<a,b>`,
  /// lenient JS-object options, charset-aware query/form encoding, and `#fragment`
  /// baseUrl normalization).
  static LegadoRequestSpec parseUrlSpec(
    String rawSpec, {
    required String baseUrl,
    Map<String, String> defaultHeaders = const <String, String>{},
    String? defaultCharset,
    String? keyword,
    int? page,
  }) => _parseUrlSpecImpl(
    rawSpec,
    baseUrl: baseUrl,
    defaultHeaders: defaultHeaders,
    defaultCharset: defaultCharset,
    keyword: keyword,
    page: page,
  );

  /// Dynamic URL parser supporting embedded `<js>`/`@js:` scripts and `{{...}}`
  /// JS/cookie/source expressions before parsing URL + options.
  Future<LegadoRequestSpec> parseUrlSpecAsync(
    String rawSpec, {
    required String baseUrl,
    Map<String, String> defaultHeaders = const <String, String>{},
    String? defaultCharset,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => _parseUrlSpecAsyncImpl(
    rawSpec,
    baseUrl: baseUrl,
    defaultHeaders: defaultHeaders,
    defaultCharset: defaultCharset,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  /// Resolves static, `{{...}}` template, `@get:`, or `<js>`/`@js:` dynamic
  /// `header` configuration into HTTP headers.
  Future<Map<String, String>> evaluateHeaders({
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => _evaluateHeadersImpl(
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  /// Evaluates a Legado `init` rule (e.g. `ruleBookInfo.init`,
  /// `ruleSearch.bookList`, or container preprocessing), preserving matched DOM
  /// element `outerHtml`, extracted JSON objects/arrays, `:regex` capture-group
  /// envelopes, `@put:` variable assignments, and `<js>`/`@js:` transforms.
  Future<String> evaluateInitRule(
    String input,
    String initRule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => _evaluateInitRuleImpl(
    input,
    initRule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  /// Evaluates a Legado field rule supporting chained selectors, combinators,
  /// XPath, JSONPath, regex `##`, `@put:`/`@get:`, `{{...}}`, and `<js>`/`@js:`.
  Future<List<String>> evaluateList(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => _evaluateListImpl(
    input,
    rule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  /// Evaluates [rule] and returns a single string (joining `&&` branches with
  /// [joinSeparator] when applicable).
  Future<String> evaluateString(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    String joinSeparator = '\n',
    CancellationToken? cancelToken,
  }) => _evaluateStringImpl(
    input,
    rule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    joinSeparator: joinSeparator,
    cancelToken: cancelToken,
  );

  /// Evaluates a list rule (`bookList`, `chapterList`) supporting Legado chained
  /// CSS, XPath, JSONPath, combinators, and `<js>`/`@js:` stages returning JSON
  /// arrays or HTML blocks.
  Future<({List<String> items, bool reversed})> evaluateListBlocks(
    String input,
    String rawListRule, {
    required String baseUrl,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => _evaluateListBlocksImpl(
    input,
    rawListRule,
    baseUrl: baseUrl,
    session: session,
    cancelToken: cancelToken,
  );

  /// Checks all provided rule strings upfront and throws
  /// [UnsupportedLegadoRuleFailure] if any require interactive WebView or
  /// Rhino Java APIs.
  void guardUnsupportedRules(Iterable<String?> rules) {
    for (final rule in rules) {
      if (rule != null && rule.trim().isNotEmpty) {
        _guardUnsupportedFeatures(rule);
      }
    }
  }

  void _guardUnsupportedFeatures(String rule) {
    if (rule.contains('startBrowserAwait') ||
        _javaWebViewCallRegex.hasMatch(rule)) {
      throw UnsupportedLegadoRuleFailure(
        message: 'Legado rule requires interactive WebView ($rule)',
        feature: 'webView',
        sourceId: sourceId,
      );
    }
    if (LegadoSourceParser.hasUnsupportedRhinoApi(rule)) {
      throw UnsupportedLegadoRuleFailure(
        message: 'Legado rule uses unsupported Rhino Java API: $rule',
        feature: 'rhino_java_api',
        sourceId: sourceId,
      );
    }
  }

  static String resolveUrlSpec(String rawSpec, String baseUrl) =>
      _resolveUrlSpecImpl(rawSpec, baseUrl);

  /// Converts Chinese numerals inside chapter titles (e.g. `第十二章`) into
  /// Arabic numerals (`第12章`), matching Legado's `java.toNumChapter`.
  static String toNumChapter(String input) => _toNumChapterImpl(input);

  /// Strips HTML tags and normalizes block newlines and entities into readable
  /// plain text (`java.htmlFormat`).
  static String formatHtmlText(String rawHtml) => _formatHtmlTextImpl(rawHtml);
}
