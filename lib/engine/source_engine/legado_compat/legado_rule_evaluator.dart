import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:html/parser.dart' as html_parser;

import '../../../domain/domain.dart';
import '../../../infrastructure/js/js_crypto_helpers.dart';
import '../../../infrastructure/js/qjs_sandbox_runtime.dart';
import '../../../infrastructure/network/source_http_client.dart';
import '../parsing/legado_jsoup_bridge.dart';
import '../parsing/legado_selector_engine.dart';
import 'legado_cryptojs_shim.dart';
import 'legado_js_async_rewriter.dart';
import 'legado_rhino_compat_prelude.dart';
import 'legado_source.dart';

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
    SourceHttpClient httpClient,
    List<String> urls,
  ) async {
    for (final raw in urls) {
      final uri = SourceHttpClient.tryNormalizeHttpUri(raw);
      if (uri == null) continue;
      final hostKey = HostIsolatedCookieJar.hostKeyForUri(uri);
      if (cookieSnapshotByHost.containsKey(hostKey)) continue;
      cookieSnapshotByHost[hostKey] = await httpClient.getCookie(uri.toString());
    }
  }

  String getCookieSync(String urlOrDomain) {
    final uri = SourceHttpClient.tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return '';
    return cookieSnapshotByHost[HostIsolatedCookieJar.hostKeyForUri(uri)] ?? '';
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
    final uri = SourceHttpClient.tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = HostIsolatedCookieJar.hostKeyForUri(uri);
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
    final uri = SourceHttpClient.tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = HostIsolatedCookieJar.hostKeyForUri(uri);
    cookieSnapshotByHost[hostKey] = '';
    _pendingCookieOps.add((type: 'remove', url: uri.toString(), value: ''));
  }

  Future<void> flushCookies(SourceHttpClient httpClient) async {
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
/// templates, and embedded `<js>` / `@js:` scripts inside [QjsSandboxRuntime].
class LegadoRuleEvaluator {
  /// Upper bound for `java.ajaxAll` batches so a book source cannot fan out an
  /// unbounded number of concurrent requests.
  static const int maxAjaxAllBatchSize = 50;

  static const int maxCachedAsyncRewrites = 64;

  static final Expando<_ScopedJsRuntimeState> _runtimeScopes =
      Expando<_ScopedJsRuntimeState>('legadoRuleEvaluatorRuntime');

  static final _AsyncRewriteLruCache _asyncRewriteCache =
      _AsyncRewriteLruCache(maxCachedAsyncRewrites);

  static final RegExp _exactGetRegex = RegExp(
    r'^@get\s*:\s*\{([^}]+)\}(?:##([\s\S]*))?$',
    caseSensitive: false,
  );
  static final RegExp _putBlockStartRegex = RegExp(
    r'@put\s*:\s*\{',
    caseSensitive: false,
  );
  static final RegExp _getBlockStartRegex = RegExp(
    r'@get\s*:\s*\{',
    caseSensitive: false,
  );
  static final RegExp _jsTagBlockRegex = RegExp(
    r'<js>[\s\S]*?</js>',
    caseSensitive: false,
  );
  static final RegExp _jsTagCaptureRegex = RegExp(
    r'<js>([\s\S]*?)</js>',
    caseSensitive: false,
  );
  static final RegExp _mustacheGetVarRegex = RegExp(
    r'^@get\s*:\s*\{([^}]+)\}$',
    caseSensitive: false,
  );
  static final RegExp _mustacheJavaGetRegex = RegExp(
    r'^java\.get\(\s*([\s\S]+?)\s*\)$',
  );
  static final RegExp _mustacheCaptureRegex = RegExp(r'^\$\{?(\d+)\}?$');
  static final RegExp _signedIntRegex = RegExp(r'^[+-]?\d+$');
  static final RegExp _cryptoJsWordRegex = RegExp(r'\bCryptoJS\b');
  static final RegExp _javaWebViewCallRegex = RegExp(
    r'\bjava\.webView\b(?!UA)',
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _chineseChapterNumRegex = RegExp(
    r'第([零一二两三四五六七八九十百千万〇]+)(章|节|回|卷|话|部)',
  );
  static final RegExp _inlineSingleBracePlaceholderRegex = RegExp(
    r'\{(?:\$\.[^}]+|@@[^}]+)\}',
  );
  static final RegExp _cssAttrPlaceholderStartRegex = RegExp(
    r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*\[[^\]]*\]|\[[a-zA-Z_-][a-zA-Z0-9_-]*(?:[~|^$*]?=[^\]]*)?\])',
  );
  static final RegExp _cssClassIdPseudoPlaceholderRegex = RegExp(
    r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*(?:\.[a-zA-Z_-]|#[a-zA-Z_-]|:(?!//)[a-zA-Z-])|(?:[a-zA-Z*#.\[][^\s]*\s*>\s*[a-zA-Z*#.\[:]))',
  );
  static final RegExp _brTagRegex = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _blockTagBreakRegex = RegExp(
    r'</?(?:p|div|li|tr|h[1-6]|blockquote)\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _horizontalSpaceRegex = RegExp(r'[ \t]+');

  final String sourceId;
  final LegadoBookSource? source;
  final SourceHttpClient? httpClient;
  final Duration jsTimeout;
  final int memoryLimitBytes;

  const LegadoRuleEvaluator({
    required this.sourceId,
    this.source,
    this.httpClient,
    this.jsTimeout = const Duration(seconds: 5),
    this.memoryLimitBytes = QjsSandboxRuntime.defaultMemoryLimitBytes,
  });

  /// Whether this evaluator currently retains an active QuickJS VM.
  bool get hasActiveJsRuntime =>
      _runtimeScopes[this]?.runtime?.isRuntimeActive ?? false;

  /// Generation counter of the scoped QuickJS VM, or `-1` if uninitialized.
  int get jsRuntimeGeneration =>
      _runtimeScopes[this]?.runtime?.runtimeGeneration ?? -1;

  /// Disposes any scoped [QjsSandboxRuntime] held for this evaluator instance.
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
  }) {
    final normalizedBase =
        SourceHttpClient.tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl;

    var interpolated = rawSpec.trim();
    if (page != null) {
      interpolated = LegadoSelectorEngine.resolvePageConditionals(
        interpolated,
        page,
      );
    }

    var urlPart = interpolated;
    Map<String, dynamic>? optionJson;

    final split = _splitUrlAndOptions(interpolated);
    if (split != null &&
        !(split.urlPart.trimLeft().toLowerCase().startsWith('data:') &&
            !split.urlPart.contains(','))) {
      urlPart = split.urlPart;
      optionJson = LegadoBookSource.tryParseLenientJsonMap(split.optionsPart);
    }

    final mergedHeaders = <String, String>{...defaultHeaders};
    if (optionJson != null && optionJson['headers'] != null) {
      final rawOptHeaders = optionJson['headers'];
      if (rawOptHeaders is Map) {
        for (final entry in rawOptHeaders.entries) {
          final v = _interpolateUrlString(
            entry.value?.toString() ?? '',
            keyword: keyword,
            page: page,
            charset: defaultCharset,
            isJsonContext: true,
          );
          mergedHeaders[entry.key.toString()] = v;
        }
      } else if (rawOptHeaders is String && rawOptHeaders.trim().isNotEmpty) {
        final parsedHdrs = LegadoBookSource.parseStaticHeaderField(
          _interpolateUrlString(
            rawOptHeaders,
            keyword: keyword,
            page: page,
            charset: defaultCharset,
            isJsonContext: true,
          ),
        );
        mergedHeaders.addAll(parsedHdrs);
      }
    }

    final rawMethod =
        optionJson?['method']?.toString().trim().toUpperCase() ?? 'GET';
    final method = rawMethod.isEmpty ? 'GET' : rawMethod;
    final rawCharset = optionJson?['charset']?.toString().trim();
    final charset = (rawCharset != null && rawCharset.isNotEmpty)
        ? rawCharset
        : defaultCharset;
    final webView = optionJson?['webView'] == true;

    urlPart = _interpolateUrlString(
      urlPart,
      keyword: keyword,
      page: page,
      charset: charset,
      isJsonContext: false,
    ).trim();

    final rawBody = optionJson?['body'];
    String? body;
    var structuredJsonBody = false;
    if (rawBody is Map || rawBody is List) {
      body = jsonEncode(rawBody);
      structuredJsonBody = true;
      final hasContentType = mergedHeaders.keys.any(
        (k) => k.toLowerCase() == 'content-type',
      );
      if (!hasContentType) {
        mergedHeaders['Content-Type'] = 'application/json';
      }
    } else if (rawBody != null) {
      body = rawBody.toString();
    }

    if (body != null) {
      final contentType = mergedHeaders.entries
          .where((e) => e.key.toLowerCase() == 'content-type')
          .map((e) => e.value.toLowerCase())
          .firstOrNull;
      final isJsonBody =
          structuredJsonBody ||
          body.trimLeft().startsWith('{') ||
          body.trimLeft().startsWith('[') ||
          (contentType?.contains('json') ?? false);
      body = _interpolateUrlString(
        body,
        keyword: keyword,
        page: page,
        charset: charset,
        isJsonContext: isJsonBody,
      );
    }

    final resolvedUrl = SourceHttpClient.resolveUrl(urlPart, normalizedBase);

    return LegadoRequestSpec(
      url: resolvedUrl,
      method: method,
      body: body,
      headers: mergedHeaders,
      charset: charset,
      webView: webView,
    );
  }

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
  }) async {
    cancelToken?.throwIfCancelled();
    final trimmed = rawSpec.trim();
    _guardUnsupportedFeatures(trimmed);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    var working = trimmed;
    final stages = _parseStages(working);
    final hasJsStage = stages.any((s) => s is _JsStage);

    if (hasJsStage) {
      var current = '';
      for (final stage in stages) {
        switch (stage) {
          case _SelectorStage(:final rule):
            current = await _resolveMustacheInRule(
              rule,
              input: current,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
          case _JsStage(:final code):
            var jsInput = code;
            if (jsInput.contains('{{') && jsInput.contains('}}')) {
              jsInput = await _resolveMustacheExpressionsOnly(
                jsInput,
                input: current,
                baseUrl: baseUrl,
                keyword: keyword,
                page: page,
                session: activeSession,
                preserveKeyPage: true,
                isJsCode: true,
                cancelToken: cancelToken,
              );
            }
            jsInput = _interpolateKeyPageLiterals(
              jsInput,
              keyword: keyword,
              page: page,
              isJsCode: true,
            );
            current = await _runJsSnippet(
              jsInput,
              result: current,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
        }
      }
      working = current;
    } else if (working.contains('{{') && working.contains('}}')) {
      working = await _resolveMustacheForUrl(
        working,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: activeSession,
        cancelToken: cancelToken,
      );
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return parseUrlSpec(
      working,
      baseUrl: baseUrl,
      defaultHeaders: defaultHeaders,
      defaultCharset: defaultCharset,
      keyword: keyword,
      page: page,
    );
  }

  /// Resolves static, `{{...}}` template, `@get:`, or `<js>`/`@js:` dynamic
  /// `header` configuration into HTTP headers.
  Future<Map<String, String>> evaluateHeaders({
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    final src = source;
    if (src == null) return const <String, String>{};
    final rawHeader = src.rawHeader;
    if (rawHeader == null || rawHeader.trim().isEmpty) {
      return src.headers;
    }
    final lower = rawHeader.toLowerCase();
    final isDynamic =
        lower.contains('<js>') ||
        lower.contains('@js:') ||
        rawHeader.contains('{{') ||
        lower.contains('@get:');
    if (!isDynamic) {
      return src.headers;
    }
    final activeSession = session ?? LegadoEvalSession();
    final evaluated = await evaluateString(
      '',
      rawHeader,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: activeSession,
      cancelToken: cancelToken,
    );
    return LegadoBookSource.parseStaticHeaderField(evaluated);
  }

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
  }) async {
    cancelToken?.throwIfCancelled();
    var working = initRule.trim();
    if (working.isEmpty) return input;

    _guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    working = await _processPutAndGet(
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );
    if (working.isEmpty) {
      if (httpClient != null) {
        await activeSession.flushCookies(httpClient!);
      }
      return input;
    }

    final stages = _parseStages(working);
    var current = input;

    for (final stage in stages) {
      cancelToken?.throwIfCancelled();
      switch (stage) {
        case _SelectorStage(:final rule):
          final resolved = await _resolveMustacheInRule(
            rule,
            input: current,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
          final normalized = _normalizeRuleForInput(current, resolved);
          if (LegadoSelectorEngine.isRegexListRule(normalized)) {
            final items = LegadoSelectorEngine.selectElements(
              current,
              normalized,
            );
            current = items.isEmpty ? '' : items.first;
          } else {
            final elements = LegadoSelectorEngine.selectElements(
              current,
              normalized,
            );
            if (elements.isNotEmpty) {
              current = elements.first;
            } else {
              current = LegadoSelectorEngine.selectOne(current, normalized);
            }
          }
        case _JsStage(:final code):
          final resolvedCode =
              (code.contains('{{') && code.contains('}}'))
                  ? await _resolveMustacheExpressionsOnly(
                      code,
                      input: current,
                      baseUrl: baseUrl,
                      keyword: keyword,
                      page: page,
                      session: activeSession,
                      isJsCode: true,
                      cancelToken: cancelToken,
                    )
                  : code;
          current = await _runJsSnippet(
            resolvedCode,
            result: current,
            src: input,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
      }
      if (current.isEmpty) break;
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }
    return current;
  }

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
  }) async {
    cancelToken?.throwIfCancelled();
    var workingRule = rule.trim();
    if (workingRule.isEmpty) return const <String>[];

    _guardUnsupportedFeatures(workingRule);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    workingRule = await _processPutAndGet(
      workingRule,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = _parseStages(workingRule);
    var values = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];
      final isLastStage = i == stages.length - 1;
      final nextStageIsJs = i + 1 < stages.length && stages[i + 1] is _JsStage;

      switch (stage) {
        case _SelectorStage(:final rule):
          final nextValues = <String>[];
          for (final currentInput in values) {
            nextValues.addAll(
              await _evaluateSelectorStageList(
                currentInput,
                rule,
                baseUrl: baseUrl,
                keyword: keyword,
                page: page,
                session: activeSession,
                preserveRawHtmlForNextJs: nextStageIsJs,
                cancelToken: cancelToken,
              ),
            );
          }
          values = nextValues;

        case _JsStage(:final code):
          final nextValues = <String>[];
          final inputs = values.isEmpty ? const <String>[''] : values;
          for (final currentInput in inputs) {
            final resolvedCode =
                (code.contains('{{') && code.contains('}}'))
                    ? await _resolveMustacheExpressionsOnly(
                        code,
                        input: currentInput,
                        baseUrl: baseUrl,
                        keyword: keyword,
                        page: page,
                        session: activeSession,
                        isJsCode: true,
                        cancelToken: cancelToken,
                      )
                    : code;
            final jsOut = await _runJsSnippet(
              resolvedCode,
              result: currentInput,
              src: input,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
            if (jsOut.isEmpty) continue;
            final trimmedOut = jsOut.trim();
            if (isLastStage &&
                trimmedOut.startsWith('[') &&
                trimmedOut.endsWith(']')) {
              final unpacked = _tryDecodeJsonStringList(trimmedOut);
              if (unpacked != null) {
                nextValues.addAll(unpacked);
                continue;
              }
            }
            nextValues.add(jsOut);
          }
          values = nextValues;
      }
      if (values.isEmpty && stage is _SelectorStage) {
        break;
      }
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return values;
  }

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
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final stages = _parseStages(trimmed);
    if (stages.length == 1 && stages.first is _SelectorStage) {
      _guardUnsupportedFeatures(trimmed);
      final activeSession = session ?? LegadoEvalSession();
      final cleaned = await _processPutAndGet(
        trimmed,
        input: input,
        baseUrl: baseUrl,
        session: activeSession,
        cancelToken: cancelToken,
      );
      final resultStr = await _evaluateSingleStageString(
        input,
        cleaned,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: activeSession,
        joinSeparator: joinSeparator,
        cancelToken: cancelToken,
      );
      if (httpClient != null) {
        await activeSession.flushCookies(httpClient!);
      }
      return resultStr;
    }

    final list = await evaluateList(
      input,
      rule,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    return list.isEmpty ? '' : list.first;
  }

  Future<String> _evaluateSingleStageString(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required String joinSeparator,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = await _evaluateSingleStageString(
          input,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          joinSeparator: joinSeparator,
          cancelToken: cancelToken,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = await _evaluateSelectorStageList(
          input,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    final bareGet = _tryResolveBareGetRule(trimmed, session);
    if (bareGet != null) {
      return bareGet;
    }

    final regexGroups = LegadoSelectorEngine.decodeRegexMatch(input);
    if (regexGroups != null) {
      return _evaluateRegexMatchedOne(
        regexGroups,
        input,
        trimmed,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        joinSeparator: joinSeparator,
        cancelToken: cancelToken,
      );
    }

    final isTemplate = _isMustacheTemplateRule(trimmed);
    if (isTemplate) {
      final (:selectorPart, :regexSpec) =
          LegadoSelectorEngine.splitTrailingRegex(trimmed);
      final resolvedSelector = await _resolveMustacheInRule(
        selectorPart,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      if (regexSpec.isEmpty) return resolvedSelector;
      final resolvedRegexSpec = await _resolveMustacheInRule(
        regexSpec,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      return LegadoSelectorEngine.applyRegexSpec(
        resolvedSelector,
        resolvedRegexSpec,
      );
    }

    final resolved = await _resolveMustacheInRule(
      trimmed,
      input: input,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    final normalized = _normalizeRuleForInput(input, resolved);
    return LegadoSelectorEngine.selectOne(
      input,
      normalized,
      joinSeparator: joinSeparator,
      preserveRawHtml: _ruleHasTagRegexForHtml(normalized),
    );
  }

  /// Evaluates a list rule (`bookList`, `chapterList`) supporting Legado chained
  /// CSS, XPath, JSONPath, combinators, and `<js>`/`@js:` stages returning JSON
  /// arrays or HTML blocks.
  Future<({List<String> items, bool reversed})> evaluateListBlocks(
    String input,
    String rawListRule, {
    required String baseUrl,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var working = rawListRule.trim();
    if (working.isEmpty) {
      return (items: const <String>[], reversed: false);
    }

    var reversed = false;
    if (working.startsWith('-')) {
      reversed = true;
      working = working.substring(1).trim();
    } else if (working.startsWith('+')) {
      working = working.substring(1).trim();
    }

    _guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    working = await _processPutAndGet(
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = _parseStages(working);
    var blocks = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];

      switch (stage) {
        case _SelectorStage(:final rule):
          final next = <String>[];
          for (final current in blocks) {
            final resolved = await _resolveMustacheInRule(
              rule,
              input: current,
              baseUrl: baseUrl,
              session: activeSession,
              cancelToken: cancelToken,
            );
            final normalized = _normalizeRuleForInput(current, resolved);
            next.addAll(
              LegadoSelectorEngine.selectElements(current, normalized),
            );
          }
          blocks = next;

        case _JsStage(:final code):
          final next = <String>[];
          if (i > 0 &&
              blocks.isNotEmpty &&
              !LegadoSelectorEngine.isRegexMatchEnvelope(blocks.first) &&
              !_isJsonInput(blocks.first)) {
            final resolvedCode =
                (code.contains('{{') && code.contains('}}'))
                    ? await _resolveMustacheExpressionsOnly(
                        code,
                        input: input,
                        baseUrl: baseUrl,
                        session: activeSession,
                        isJsCode: true,
                        cancelToken: cancelToken,
                      )
                    : code;
            final jsOut = await _runJsSnippet(
              resolvedCode,
              result: input,
              src: input,
              elementBlocks: blocks,
              baseUrl: baseUrl,
              session: activeSession,
              cancelToken: cancelToken,
            );
            if (jsOut.isNotEmpty) {
              final trimmedOut = jsOut.trim();
              final hasFollowingJsonSelector = i + 1 < stages.length &&
                  stages[i + 1] is _SelectorStage &&
                  (_looksLikeJsonRule((stages[i + 1] as _SelectorStage).rule));
              if (!hasFollowingJsonSelector &&
                  trimmedOut.startsWith('[') &&
                  trimmedOut.endsWith(']')) {
                final unpacked = _tryDecodeJsonRawItems(trimmedOut);
                if (unpacked != null) {
                  next.addAll(unpacked);
                } else {
                  next.add(jsOut);
                }
              } else {
                next.add(jsOut);
              }
            }
          } else {
            final inputs = blocks.isEmpty ? const <String>[''] : blocks;
            for (final current in inputs) {
              final resolvedCode =
                  (code.contains('{{') && code.contains('}}'))
                      ? await _resolveMustacheExpressionsOnly(
                          code,
                          input: current,
                          baseUrl: baseUrl,
                          session: activeSession,
                          isJsCode: true,
                          cancelToken: cancelToken,
                        )
                      : code;
              final jsOut = await _runJsSnippet(
                resolvedCode,
                result: current,
                src: input,
                baseUrl: baseUrl,
                session: activeSession,
                cancelToken: cancelToken,
              );
              if (jsOut.isEmpty) continue;
              final trimmedOut = jsOut.trim();
              final hasFollowingJsonSelector = i + 1 < stages.length &&
                  stages[i + 1] is _SelectorStage &&
                  (_looksLikeJsonRule((stages[i + 1] as _SelectorStage).rule));
              if (!hasFollowingJsonSelector &&
                  trimmedOut.startsWith('[') &&
                  trimmedOut.endsWith(']')) {
                final unpacked = _tryDecodeJsonRawItems(trimmedOut);
                if (unpacked != null) {
                  next.addAll(unpacked);
                  continue;
                }
              }
              next.add(jsOut);
            }
          }
          blocks = next;
      }

      if (blocks.isEmpty && stage is _SelectorStage) {
        break;
      }
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return (items: blocks, reversed: reversed);
  }

  static String? _tryResolveBareGetRule(
    String rule,
    LegadoEvalSession session,
  ) {
    final trimmed = rule.trim();
    final match = _exactGetRegex.firstMatch(trimmed);
    if (match == null) return null;
    final key = _stripQuotes(match.group(1) ?? '');
    final value = session.getVarWithFallback(key);
    final regexSpec = match.group(2);
    if (regexSpec != null && regexSpec.isNotEmpty) {
      return LegadoSelectorEngine.applyRegexSpec(value, regexSpec);
    }
    return value;
  }

  Future<String> _processPutAndGet(
    String rule, {
    required String input,
    required String baseUrl,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    var out = rule;

    if (out.toLowerCase().contains('@put:')) {
      final jsRanges = _findJsBlockedRanges(out);
      final putPattern = _putBlockStartRegex;
      final removeSpans = <({int start, int end})>[];
      var cursor = 0;

      while (cursor < out.length) {
        final match = putPattern.firstMatch(out.substring(cursor));
        if (match == null) break;
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (_isInsideRanges(absStart, jsRanges)) {
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = _findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          cursor = openBrace + 1;
          continue;
        }
        final body = out.substring(openBrace + 1, closeBrace);
        final pairs = _parsePutPairs(body);
        for (final entry in pairs.entries) {
          final val = await evaluateString(
            input,
            entry.value,
            baseUrl: baseUrl,
            session: session,
            cancelToken: cancelToken,
          );
          session.javaVars[entry.key] = val;
        }
        removeSpans.add((start: absStart, end: closeBrace + 1));
        cursor = closeBrace + 1;
      }

      if (removeSpans.isNotEmpty) {
        final buf = StringBuffer();
        var prev = 0;
        for (final span in removeSpans) {
          buf.write(out.substring(prev, span.start));
          prev = span.end;
        }
        buf.write(out.substring(prev));
        out = buf.toString();
      }
    }

    if (out.toLowerCase().contains('@get:')) {
      final jsRanges = _findJsBlockedRanges(out);
      final mustacheRanges = _findMustacheExpressions(out)
          .map((m) => (m.start, m.end))
          .toList(growable: false);
      final getPattern = _getBlockStartRegex;
      final buf = StringBuffer();
      var cursor = 0;

      bool isStandaloneGetBranch(int startIdx, int endIdx) {
        final before = out.substring(0, startIdx).trimRight();
        final validBefore =
            before.isEmpty ||
            before.endsWith('||') ||
            before.endsWith('&&') ||
            before.endsWith('%%');
        if (!validBefore) return false;
        final after = out.substring(endIdx).trimLeft();
        return after.isEmpty ||
            after.startsWith('##') ||
            after.startsWith('||') ||
            after.startsWith('&&') ||
            after.startsWith('%%');
      }

      final branchRanges = _splitTopLevelBranchRanges(out, jsRanges);
      bool isTemplateGetBranch(int startIdx, int endIdx) {
        var branchStart = 0;
        var branchEnd = out.length;
        for (final r in branchRanges) {
          if (startIdx >= r.$1 && endIdx <= r.$2) {
            branchStart = r.$1;
            branchEnd = r.$2;
            break;
          }
        }
        final branchSlice = out.substring(branchStart, branchEnd);
        final candidateBuf = StringBuffer();
        var bCursor = 0;
        while (bCursor < branchSlice.length) {
          final m = getPattern.firstMatch(branchSlice.substring(bCursor));
          if (m == null) {
            candidateBuf.write(branchSlice.substring(bCursor));
            break;
          }
          final relStart = bCursor + m.start;
          final absPos = branchStart + relStart;
          final relOpen = bCursor + m.end - 1;
          if (_isInsideRanges(absPos, jsRanges) ||
              _isInsideRanges(absPos, mustacheRanges)) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          final absClose = _findMatchingSingleBraceClose(out, branchStart + relOpen);
          if (absClose == -1 || absClose >= branchEnd) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          candidateBuf.write(branchSlice.substring(bCursor, relStart));
          candidateBuf.write('{{@get:{_}}}');
          bCursor = (absClose - branchStart) + 1;
        }
        return _isMustacheTemplateRule(candidateBuf.toString());
      }

      while (cursor < out.length) {
        final match = getPattern.firstMatch(out.substring(cursor));
        if (match == null) {
          buf.write(out.substring(cursor));
          break;
        }
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (_isInsideRanges(absStart, jsRanges) ||
            _isInsideRanges(absStart, mustacheRanges)) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = _findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        if (isStandaloneGetBranch(absStart, closeBrace + 1)) {
          buf.write(out.substring(cursor, closeBrace + 1));
          cursor = closeBrace + 1;
          continue;
        }
        buf.write(out.substring(cursor, absStart));
        if (isTemplateGetBranch(absStart, closeBrace + 1)) {
          buf.write('{{');
          buf.write(out.substring(absStart, closeBrace + 1));
          buf.write('}}');
        } else {
          final key = _stripQuotes(out.substring(openBrace + 1, closeBrace));
          buf.write(session.getVarWithFallback(key));
        }
        cursor = closeBrace + 1;
      }
      out = buf.toString();
    }

    return out.trim();
  }

  static List<(int, int)> _splitTopLevelBranchRanges(
    String input,
    List<(int, int)> jsRanges,
  ) {
    final ranges = <(int, int)>[];
    var start = 0;
    var braceDepth = 0;
    var bracketDepth = 0;
    var inSingle = false;
    var inDouble = false;

    for (var i = 0; i < input.length; i++) {
      if (_isInsideRanges(i, jsRanges)) continue;
      final ch = input.codeUnitAt(i);
      if (inSingle) {
        if (ch == 0x5C) {
          i++;
        } else if (ch == 0x27) {
          inSingle = false;
        }
        continue;
      }
      if (inDouble) {
        if (ch == 0x5C) {
          i++;
        } else if (ch == 0x22) {
          inDouble = false;
        }
        continue;
      }
      if (ch == 0x27) {
        inSingle = true;
      } else if (ch == 0x22) {
        inDouble = true;
      } else if (ch == 0x7B) {
        braceDepth++;
      } else if (ch == 0x7D) {
        if (braceDepth > 0) braceDepth--;
      } else if (ch == 0x5B) {
        bracketDepth++;
      } else if (ch == 0x5D) {
        if (bracketDepth > 0) bracketDepth--;
      } else if (braceDepth == 0 &&
          bracketDepth == 0 &&
          i + 1 < input.length &&
          ((ch == 0x7C && input.codeUnitAt(i + 1) == 0x7C) ||
              (ch == 0x26 && input.codeUnitAt(i + 1) == 0x26) ||
              (ch == 0x25 && input.codeUnitAt(i + 1) == 0x25))) {
        ranges.add((start, i));
        i++;
        start = i + 1;
      }
    }
    ranges.add((start, input.length));
    return ranges;
  }

  static List<(int, int)> _findJsBlockedRanges(String rule) {
    final ranges = <(int, int)>[];
    for (final m in _jsTagBlockRegex.allMatches(rule)) {
      ranges.add((m.start, m.end));
    }
    final atJsIdx = _findAtJsIndexOutsideTags(rule);
    if (atJsIdx != -1) {
      ranges.add((atJsIdx, rule.length));
    }
    return ranges;
  }

  static bool _isInsideRanges(int pos, List<(int, int)> ranges) {
    for (final r in ranges) {
      if (pos >= r.$1 && pos < r.$2) return true;
    }
    return false;
  }

  static int _findMatchingSingleBraceClose(String input, int openIdx) {
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = openIdx; i < input.length; i++) {
      final ch = input.codeUnitAt(i);
      if (ch == 0x5C /* \ */) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x7B) {
          depth++;
        } else if (ch == 0x7D) {
          depth--;
          if (depth == 0) return i;
        }
      }
    }
    return -1;
  }

  Future<List<String>> _evaluateSelectorStageList(
    String currentInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    bool preserveRawHtmlForNextJs = false,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = await _evaluateSelectorStageList(
          currentInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final part in andParts) {
        combined.addAll(
          await _evaluateSelectorStageList(
            currentInput,
            part,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
            cancelToken: cancelToken,
          ),
        );
      }
      return combined;
    }

    final zipParts = LegadoSelectorEngine.splitTopLevel(trimmed, '%%');
    if (zipParts.length > 1) {
      final lists = <List<String>>[];
      var maxLen = 0;
      for (final part in zipParts) {
        final res = await _evaluateSelectorStageList(
          currentInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) {
          lists.add(res);
          if (res.length > maxLen) maxLen = res.length;
        }
      }
      if (lists.isEmpty) return const <String>[];
      final zipped = <String>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    final bareGet = _tryResolveBareGetRule(trimmed, session);
    if (bareGet != null) {
      return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
    }
    final regexGroups = LegadoSelectorEngine.decodeRegexMatch(currentInput);
    if (regexGroups != null) {
      return _evaluateRegexMatchedList(
        regexGroups,
        currentInput,
        trimmed,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
    }
    final isTemplate = _isMustacheTemplateRule(trimmed);
    if (isTemplate) {
      final (:selectorPart, :regexSpec) =
          LegadoSelectorEngine.splitTrailingRegex(trimmed);
      var value = await _resolveMustacheInRule(
        selectorPart,
        input: currentInput,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      if (regexSpec.isNotEmpty) {
        final resolvedRegexSpec = await _resolveMustacheInRule(
          regexSpec,
          input: currentInput,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        value = LegadoSelectorEngine.applyRegexSpec(value, resolvedRegexSpec);
      }
      return value.isEmpty ? const <String>[] : <String>[value];
    }
    final resolvedRule = await _resolveMustacheInRule(
      trimmed,
      input: currentInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    final normalized = _normalizeRuleForInput(currentInput, resolvedRule);
    return LegadoSelectorEngine.selectValues(
      currentInput,
      normalized,
      preserveRawHtml:
          preserveRawHtmlForNextJs || _ruleHasTagRegexForHtml(normalized),
    );
  }

  static bool _ruleHasTagRegexForHtml(String rule) {
    final lower = rule.toLowerCase();
    if (!lower.contains('@html') && !lower.contains('@all')) return false;
    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      rule,
    );
    if (regexSpec.isEmpty) return false;
    final spec = regexSpec.endsWith('###')
        ? regexSpec.substring(0, regexSpec.length - 3)
        : regexSpec;
    final sepIdx = spec.indexOf('##');
    final pat = sepIdx == -1 ? spec : spec.substring(0, sepIdx);
    return pat.contains('<') || pat.contains('>');
  }

  Future<String> _evaluateRegexMatchedOne(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required String joinSeparator,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = await _evaluateRegexMatchedOne(
          regexGroups,
          envelopeInput,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          joinSeparator: joinSeparator,
          cancelToken: cancelToken,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    final vals = await _evaluateRegexMatchedList(
      regexGroups,
      envelopeInput,
      trimmed,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    return vals.isEmpty ? '' : vals.first;
  }

  Future<List<String>> _evaluateRegexMatchedList(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final part in andParts) {
        combined.addAll(
          await _evaluateRegexMatchedList(
            regexGroups,
            envelopeInput,
            part,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            cancelToken: cancelToken,
          ),
        );
      }
      return combined;
    }

    final zipParts = LegadoSelectorEngine.splitTopLevel(trimmed, '%%');
    if (zipParts.length > 1) {
      final lists = <List<String>>[];
      var maxLen = 0;
      for (final part in zipParts) {
        final res = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) {
          lists.add(res);
          if (res.length > maxLen) maxLen = res.length;
        }
      }
      if (lists.isEmpty) return const <String>[];
      final zipped = <String>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    return _evaluateRegexMatchedLeaf(
      regexGroups,
      envelopeInput,
      trimmed,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
  }

  Future<List<String>> _evaluateRegexMatchedLeaf(
    List<String> regexGroups,
    String envelopeInput,
    String branch, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final bareGet = _tryResolveBareGetRule(branch, session);
    if (bareGet != null) {
      return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
    }

    final (:selectorPart, :regexSpec) =
        LegadoSelectorEngine.splitTrailingRegex(branch);
    final hasCaptureRef =
        LegadoSelectorEngine.containsCaptureGroupRef(selectorPart);

    if (hasCaptureRef || _isPureSingleMustache(selectorPart)) {
      var value = await _resolveMustacheInRule(
        selectorPart,
        input: envelopeInput,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        regexGroups: regexGroups,
        expandCaptures: true,
        cancelToken: cancelToken,
      );
      if (regexSpec.isNotEmpty) {
        final resolvedRegexSpec = await _resolveMustacheInRule(
          regexSpec,
          input: envelopeInput,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          regexGroups: regexGroups,
          cancelToken: cancelToken,
        );
        value = LegadoSelectorEngine.applyRegexSpec(value, resolvedRegexSpec);
      }
      return value.isEmpty ? const <String>[] : <String>[value];
    }

    final resolvedBranch = await _resolveMustacheInRule(
      branch,
      input: envelopeInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    );
    return LegadoSelectorEngine.selectValues(envelopeInput, resolvedBranch);
  }

  static bool _isPureSingleMustache(String selectorPart) {
    final trimmed = selectorPart.trim();
    if (!trimmed.startsWith('{{') || !trimmed.endsWith('}}')) return false;
    final matches = _findMustacheExpressions(trimmed);
    return matches.length == 1 &&
        matches.first.start == 0 &&
        matches.first.end == trimmed.length;
  }

  Future<String> _resolveMustacheInRule(
    String rule, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    bool expandCaptures = false,
    CancellationToken? cancelToken,
  }) async {
    String expandLiteral(String text) => expandCaptures && regexGroups != null
        ? LegadoSelectorEngine.expandCaptureGroups(text, regexGroups)
        : text;

    var out = rule;
    if (!expandCaptures &&
        page != null &&
        out.contains('<') &&
        out.contains(',')) {
      out = LegadoSelectorEngine.resolvePageConditionals(out, page);
    }
    if (out.contains('{{') && out.contains('}}')) {
      out = await _resolveMustacheExpressionsOnly(
        out,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        regexGroups: regexGroups,
        expandCaptures: expandCaptures,
        cancelToken: cancelToken,
      );
    } else {
      out = expandLiteral(out);
    }
    if (!expandCaptures && (out.contains(r'{$.') || out.contains('{@@'))) {
      final rawContext = (regexGroups != null && regexGroups.isNotEmpty)
          ? regexGroups[0]
          : input;
      out = LegadoSelectorEngine.resolveSingleBraceTemplates(
        out,
        contextInput: rawContext,
      );
    }
    return out;
  }

  Future<String> _resolveMustacheExpressionsOnly(
    String out, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    bool expandCaptures = false,
    bool preserveKeyPage = false,
    bool isJsCode = false,
    CancellationToken? cancelToken,
  }) async {
    String expandLiteral(String text) => expandCaptures && regexGroups != null
        ? LegadoSelectorEngine.expandCaptureGroups(text, regexGroups)
        : text;

    final matches = _findMustacheExpressions(out, isJsCode: isJsCode);
    if (matches.isEmpty) {
      return expandLiteral(out);
    }
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(expandLiteral(out.substring(cursor, m.start)));
      final expr = m.expr.trim();
      if (preserveKeyPage && (expr == 'key' || expr == 'page')) {
        buf.write(out.substring(m.start, m.end));
      } else {
        final replacement = await _evaluateMustacheExpression(
          expr,
          input: input,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          regexGroups: regexGroups,
          cancelToken: cancelToken,
        );
        buf.write(replacement);
      }
      cursor = m.end;
    }
    buf.write(expandLiteral(out.substring(cursor)));
    return buf.toString();
  }

  Future<String> _resolveMustacheForUrl(
    String urlSpec, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final matches = _findMustacheExpressions(urlSpec);
    if (matches.isEmpty) return urlSpec;
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(urlSpec.substring(cursor, m.start));
      final expr = m.expr.trim();
      if (expr == 'key' || expr == 'page') {
        // Keep `{{key}}` and `{{page}}` intact so `parseUrlSpec` encodes them
        // according to charset and JSON/form context.
        buf.write(urlSpec.substring(m.start, m.end));
      } else {
        final val = await _evaluateMustacheExpression(
          expr,
          input: '',
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        buf.write(val);
      }
      cursor = m.end;
    }
    buf.write(urlSpec.substring(cursor));
    return buf.toString();
  }

  Future<String> _evaluateMustacheExpression(
    String expr, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) async {
    final effectiveInput = (regexGroups != null && regexGroups.isNotEmpty)
        ? regexGroups[0]
        : (LegadoSelectorEngine.decodeRegexMatch(input)?[0] ?? input);
    final groups = regexGroups ?? LegadoSelectorEngine.decodeRegexMatch(input);

    if (expr == 'key') return keyword ?? '';
    if (expr == 'page') return (page ?? 1).toString();
    if (expr == 'baseUrl') return baseUrl;
    if (expr == 'result') return effectiveInput;
    if (expr == 'title' ||
        expr == 'chapter.title' ||
        expr == 'book.durChapterTitle') {
      return session.chapterTitle;
    }
    if (expr == 'chapter.index' || expr == 'book.durChapterIndex') {
      return session.chapterIndex.toString();
    }
    if (expr == 'chapter.url' || expr == 'book.durChapterUrl') {
      return session.chapterUrl;
    }
    if (expr == 'book.name') return session.bookName;
    if (expr == 'book.bookUrl') return session.bookUrl;
    if (expr == 'book.tocUrl') return session.tocUrl;
    if (expr == 'book.author') return session.bookAuthor;
    if (expr == 'book.kind') return session.bookKind;
    if (expr == 'book.intro') return session.bookIntro;
    if (expr == 'book.coverUrl') return session.bookCoverUrl;
    if (expr == 'book.customIntro') return session.bookCustomIntro;
    if (expr == 'book.lastChapterName') return session.bookLastChapterName;
    if (expr == 'book.canUpdate') return session.bookCanUpdate.toString();
    if (expr == 'book.totalChapterNum') {
      return session.totalChapterNum.toString();
    }
    if (expr == 'book.origin') {
      return source?.bookSourceUrl ?? baseUrl;
    }
    if (expr == 'book.type') {
      return (source?.bookSourceType ?? 0).toString();
    }
    if (expr == 'book.variable') {
      if (session.bookVariable.isNotEmpty) return session.bookVariable;
      if (session.bookVars.isNotEmpty) return jsonEncode(session.bookVars);
      return '';
    }
    if (expr == 'source.key' || expr == 'source.bookSourceUrl') {
      return source?.bookSourceUrl ?? baseUrl;
    }

    final getVarMatch = _mustacheGetVarRegex.firstMatch(expr);
    if (getVarMatch != null) {
      return session.getVarWithFallback(_stripQuotes(getVarMatch.group(1)!));
    }
    final javaGetMatch = _mustacheJavaGetRegex.firstMatch(expr);
    if (javaGetMatch != null) {
      return session.getVarWithFallback(_stripQuotes(javaGetMatch.group(1)!));
    }

    if (groups != null) {
      final captureMatch = _mustacheCaptureRegex.firstMatch(expr);
      if (captureMatch != null) {
        final idx = int.tryParse(captureMatch.group(1)!);
        if (idx != null && idx >= 0 && idx < groups.length) {
          return groups[idx];
        }
        return '';
      }
    }

    final lowerExpr = expr.toLowerCase();
    if (expr.startsWith(r'$.') ||
        expr.startsWith(r'$[') ||
        lowerExpr.startsWith('@json:')) {
      final clean = lowerExpr.startsWith('@json:')
          ? expr.substring(6).trim()
          : expr;
      return LegadoSelectorEngine.selectOne(effectiveInput, clean);
    }
    if (lowerExpr.startsWith('@css:') ||
        lowerExpr.startsWith('@xpath:') ||
        expr.startsWith('//') ||
        expr.startsWith('./') ||
        expr.startsWith('.//')) {
      return LegadoSelectorEngine.selectOne(effectiveInput, expr);
    }
    if (expr.startsWith('@@')) {
      final subRule = expr.substring(2).trim();
      return LegadoSelectorEngine.selectOne(
        effectiveInput,
        _normalizeRuleForInput(effectiveInput, subRule),
      );
    }
    if (expr.startsWith('@') && !lowerExpr.startsWith('@js:')) {
      final subRule = expr.substring(1).trim();
      return LegadoSelectorEngine.selectOne(
        effectiveInput,
        _normalizeRuleForInput(effectiveInput, subRule),
      );
    }

    final jsExpr = lowerExpr.startsWith('@js:')
        ? expr.substring(4).trim()
        : expr;
    return _runJsSnippet(
      jsExpr,
      result: input,
      src: effectiveInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: groups,
      cancelToken: cancelToken,
    );
  }

  Future<String> _runJsSnippet(
    String jsCode, {
    required String result,
    String? src,
    List<String>? elementBlocks,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    _guardUnsupportedFeatures(jsCode);
    final scope = _obtainRuntimeScope();
    return scope.runSnippet(
      jsCode,
      result: result,
      src: src,
      elementBlocks: elementBlocks,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    );
  }

  static String _formatTimeUTCFromArgs(List<Object?> args) {
    final ms = _coerceTimestampMs(args.isNotEmpty ? args[0] : null);
    var pattern = 'yyyy-MM-dd HH:mm:ss';
    var offsetRaw = 0;
    if (args.length == 2) {
      final second = args[1];
      final parsedNum = _tryParseInt(second);
      if (parsedNum != null &&
          (second is num ||
              _signedIntRegex.hasMatch(second.toString().trim()))) {
        offsetRaw = parsedNum;
      } else if (second != null && second.toString().trim().isNotEmpty) {
        pattern = second.toString();
      }
    } else if (args.length >= 3) {
      final second = args[1];
      if (second != null && second.toString().trim().isNotEmpty) {
        pattern = second.toString();
      }
      offsetRaw = _tryParseInt(args[2]) ?? 0;
    }
    final offsetMs = offsetRaw.abs() <= 24
        ? offsetRaw * 3600 * 1000
        : offsetRaw;
    return _formatTimestampWithPattern(
      ms + offsetMs,
      pattern: pattern,
      utc: true,
    );
  }

  static const Set<String> _regexPrefixKeywords = <String>{
    'return',
    'throw',
    'case',
    'delete',
    'void',
    'typeof',
    'in',
    'instanceof',
    'new',
    'else',
    'do',
    'await',
    'yield',
  };

  static bool _canStartJsRegexLiteral(String code, int slashIdx) {
    var k = slashIdx - 1;
    while (k >= 0 && _isWhitespaceChar(code.codeUnitAt(k))) {
      k--;
    }
    if (k < 0) return true;
    final prev = code.codeUnitAt(k);
    if (prev == 0x29 /* ) */ ||
        prev == 0x5D /* ] */ ||
        prev == 0x27 /* ' */ ||
        prev == 0x22 /* " */ ||
        prev == 0x60 /* ` */) {
      return false;
    }
    if ((prev == 0x2B /* + */ || prev == 0x2D /* - */) &&
        k > 0 &&
        code.codeUnitAt(k - 1) == prev) {
      return false;
    }
    if (_isJsIdentPart(prev)) {
      var start = k;
      while (start > 0 && _isJsIdentPart(code.codeUnitAt(start - 1))) {
        start--;
      }
      final token = code.substring(start, k + 1);
      return _regexPrefixKeywords.contains(token);
    }
    return true;
  }

  static int _findJsRegexLiteralEnd(String code, int slashIdx, int limit) {
    if (slashIdx + 1 >= limit || code[slashIdx] != '/') return -1;
    final next = code[slashIdx + 1];
    if (next == '/' || next == '*') return -1;
    if (!_canStartJsRegexLiteral(code, slashIdx)) return -1;

    var inCharClass = false;
    for (var j = slashIdx + 1; j < limit; j++) {
      final c = code[j];
      if (c == '\n' || c == '\r') return -1;
      if (c == r'\') {
        if (j + 1 >= limit) return -1;
        final escaped = code[j + 1];
        if (escaped == '\n' || escaped == '\r') return -1;
        j++;
        continue;
      }
      if (c == '[' && !inCharClass) {
        inCharClass = true;
      } else if (c == ']' && inCharClass) {
        inCharClass = false;
      } else if (c == '/' && !inCharClass) {
        var end = j + 1;
        while (end < limit && _isAsciiAlpha(code.codeUnitAt(end))) {
          end++;
        }
        return end;
      }
    }
    return -1;
  }

  static bool _isAsciiAlpha(int unit) =>
      (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

  static List<_RuleStage> _parseStages(String rule) {
    final stages = <_RuleStage>[];
    var working = rule;

    // Extract trailing `@js:...` if not inside `<js>...</js>`.
    String? trailingAtJs;
    final atJsIdx = _findAtJsIndexOutsideTags(working);
    if (atJsIdx != -1) {
      trailingAtJs = working.substring(atJsIdx + 4).trim();
      working = working.substring(0, atJsIdx).trim();
    }

    var cursor = 0;
    for (final m in _jsTagCaptureRegex.allMatches(working)) {
      final before = working.substring(cursor, m.start).trim();
      if (before.isNotEmpty) {
        stages.add(_SelectorStage(before));
      }
      final jsBody = (m.group(1) ?? '').trim();
      if (jsBody.isNotEmpty) {
        stages.add(_JsStage(jsBody));
      }
      cursor = m.end;
    }

    final remaining = working.substring(cursor).trim();
    if (remaining.isNotEmpty) {
      stages.add(_SelectorStage(remaining));
    }

    if (trailingAtJs != null && trailingAtJs.isNotEmpty) {
      final split = _splitTrailingRegexAfterAtJs(trailingAtJs);
      if (split.jsCode.isNotEmpty) {
        stages.add(_JsStage(split.jsCode));
      }
      if (split.trailingRegex.isNotEmpty) {
        stages.add(_SelectorStage(split.trailingRegex));
      }
    }
    return stages;
  }

  static ({String jsCode, String trailingRegex}) _splitTrailingRegexAfterAtJs(
    String jsBody,
  ) {
    var i = 0;
    var inSingle = false;
    var inDouble = false;
    var inLineComment = false;
    var inBlockComment = false;
    var inRegex = false;
    var inRegexClass = false;
    final templateDepths = <int>[];
    var braceDepth = 0;
    var prevSig = '';

    bool canStartRegex(String prev) {
      if (prev.isEmpty) return true;
      return const <String>{
        '(', '[', '{', ',', ';', ':', '=', '!', '?', '&', '|', '^', '~',
        '+', '-', '*', '%', '<', '>', '/', '\n',
      }.contains(prev);
    }

    while (i < jsBody.length) {
      final ch = jsBody.codeUnitAt(i);
      if (inLineComment) {
        if (ch == 0x0A || ch == 0x0D) {
          inLineComment = false;
          prevSig = '\n';
        }
        i++;
        continue;
      }
      if (inBlockComment) {
        if (ch == 0x2A && i + 1 < jsBody.length && jsBody.codeUnitAt(i + 1) == 0x2F) {
          inBlockComment = false;
          i += 2;
          continue;
        }
        i++;
        continue;
      }
      if (inSingle) {
        if (ch == 0x5C) {
          i += 2;
          continue;
        }
        if (ch == 0x27) {
          inSingle = false;
          prevSig = "'";
        }
        i++;
        continue;
      }
      if (inDouble) {
        if (ch == 0x5C) {
          i += 2;
          continue;
        }
        if (ch == 0x22) {
          inDouble = false;
          prevSig = '"';
        }
        i++;
        continue;
      }
      if (inRegex) {
        if (ch == 0x5C) {
          i += 2;
          continue;
        }
        if (ch == 0x5B) {
          inRegexClass = true;
        } else if (ch == 0x5D) {
          inRegexClass = false;
        } else if (!inRegexClass && ch == 0x2F) {
          inRegex = false;
          prevSig = 'r';
        }
        i++;
        continue;
      }
      if (templateDepths.isNotEmpty && templateDepths.last == braceDepth) {
        if (ch == 0x5C) {
          i += 2;
          continue;
        }
        if (ch == 0x60) {
          templateDepths.removeLast();
          prevSig = '`';
          i++;
          continue;
        }
        if (ch == 0x24 && i + 1 < jsBody.length && jsBody.codeUnitAt(i + 1) == 0x7B) {
          braceDepth++;
          prevSig = '{';
          i += 2;
          continue;
        }
        i++;
        continue;
      }

      if (ch == 0x27) {
        inSingle = true;
        i++;
        continue;
      }
      if (ch == 0x22) {
        inDouble = true;
        i++;
        continue;
      }
      if (ch == 0x60) {
        templateDepths.add(braceDepth);
        i++;
        continue;
      }
      if (ch == 0x2F && i + 1 < jsBody.length) {
        final next = jsBody.codeUnitAt(i + 1);
        if (next == 0x2F) {
          inLineComment = true;
          i += 2;
          continue;
        }
        if (next == 0x2A) {
          inBlockComment = true;
          i += 2;
          continue;
        }
        if (canStartRegex(prevSig)) {
          inRegex = true;
          inRegexClass = false;
          i++;
          continue;
        }
      }
      if (ch == 0x7B) {
        braceDepth++;
        prevSig = '{';
        i++;
        continue;
      }
      if (ch == 0x7D) {
        if (braceDepth > 0) braceDepth--;
        if (templateDepths.isNotEmpty && braceDepth == templateDepths.last) {
          // Exited `${...}` back into template string body.
          i++;
          continue;
        }
        prevSig = '}';
        i++;
        continue;
      }
      if (ch == 0x0A || ch == 0x0D) {
        // Check if the next non-horizontal-whitespace chars start with `##`.
        var look = i + 1;
        while (look < jsBody.length &&
            (jsBody.codeUnitAt(look) == 0x20 || jsBody.codeUnitAt(look) == 0x09 ||
             jsBody.codeUnitAt(look) == 0x0A || jsBody.codeUnitAt(look) == 0x0D)) {
          look++;
        }
        if (braceDepth == 0 &&
            templateDepths.isEmpty &&
            look + 1 < jsBody.length &&
            jsBody.codeUnitAt(look) == 0x23 &&
            jsBody.codeUnitAt(look + 1) == 0x23) {
          final before = jsBody.substring(0, i).trim();
          final after = jsBody.substring(look).trim();
          if (before.isNotEmpty && after.startsWith('##')) {
            return (jsCode: before, trailingRegex: after);
          }
        }
        prevSig = '\n';
        i++;
        continue;
      }
      if (ch != 0x20 && ch != 0x09) {
        prevSig = String.fromCharCode(ch);
      }
      i++;
    }
    return (jsCode: jsBody, trailingRegex: '');
  }

  static int _findAtJsIndexOutsideTags(String rule) {
    var cursor = 0;
    final blockedRanges = _jsTagBlockRegex
        .allMatches(rule)
        .map((m) => (m.start, m.end))
        .toList(growable: false);

    while (cursor < rule.length) {
      final idx = rule.indexOf('@js:', cursor);
      if (idx == -1) return -1;
      final insideTag = blockedRanges.any((r) => idx >= r.$1 && idx < r.$2);
      if (!insideTag) return idx;
      cursor = idx + 4;
    }
    return -1;
  }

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

  static String resolveUrlSpec(String rawSpec, String baseUrl) {
    final trimmed = rawSpec.trim();
    if (trimmed.isEmpty) return '';
    final split = _splitUrlAndOptions(trimmed);
    if (split == null) {
      return SourceHttpClient.resolveUrl(trimmed, baseUrl);
    }
    final resolvedUrl = SourceHttpClient.resolveUrl(split.urlPart, baseUrl);
    return '$resolvedUrl,${split.optionsPart}';
  }

  static ({String urlPart, String optionsPart})? _splitUrlAndOptions(
    String raw,
  ) {
    final trimmed = raw.trim();
    if (!trimmed.endsWith('}')) return null;

    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = trimmed.length - 1; i >= 0; i--) {
      final ch = trimmed[i];
      final escaped = i > 0 && trimmed[i - 1] == r'\';
      if (!escaped) {
        if (ch == "'" && !inDouble) {
          inSingle = !inSingle;
        } else if (ch == '"' && !inSingle) {
          inDouble = !inDouble;
        } else if (!inSingle && !inDouble) {
          if (ch == '}') {
            depth++;
          } else if (ch == '{') {
            depth--;
            if (depth == 0) {
              var before = i - 1;
              while (before >= 0 &&
                  (trimmed[before] == ' ' ||
                      trimmed[before] == '\t' ||
                      trimmed[before] == '\n' ||
                      trimmed[before] == '\r')) {
                before--;
              }
              if (before >= 0 && trimmed[before] == ',') {
                return (
                  urlPart: trimmed.substring(0, before).trim(),
                  optionsPart: trimmed.substring(i).trim(),
                );
              }
              return null;
            }
          }
        }
      }
    }
    return null;
  }

  static String _interpolateUrlString(
    String raw, {
    String? keyword,
    int? page,
    String? charset,
    required bool isJsonContext,
  }) {
    var out = raw;
    if (keyword != null) {
      final encodedKey = isJsonContext
          ? keyword
          : SourceHttpClient.encodeQueryComponentForCharset(
              keyword,
              charset: charset,
            );
      out = out.replaceAll('{{key}}', encodedKey);
    }
    if (page != null) {
      out = out.replaceAll('{{page}}', page.toString());
    }
    return out;
  }

  static String _interpolateKeyPageLiterals(
    String code, {
    String? keyword,
    int? page,
    required bool isJsCode,
  }) {
    if ((keyword == null && page == null) ||
        !code.contains('{{') ||
        !code.contains('}}')) {
      return code;
    }
    final matches = _findMustacheExpressions(code, isJsCode: isJsCode);
    if (matches.isEmpty) return code;

    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(code.substring(cursor, m.start));
      final expr = m.expr.trim();
      if (expr == 'key' && keyword != null) {
        buf.write(keyword);
      } else if (expr == 'page' && page != null) {
        buf.write(page.toString());
      } else {
        buf.write(code.substring(m.start, m.end));
      }
      cursor = m.end;
    }
    buf.write(code.substring(cursor));
    return buf.toString();
  }

  static List<({int start, int end, String expr})> _findMustacheExpressions(
    String input, {
    bool isJsCode = false,
  }) {
    if (!isJsCode) {
      final results = <({int start, int end, String expr})>[];
      var cursor = 0;
      while (cursor < input.length) {
        final open = input.indexOf('{{', cursor);
        if (open == -1) break;
        final close = _findMustacheClose(input, open + 2);
        if (close == -1) break;
        results.add((
          start: open,
          end: close + 2,
          expr: input.substring(open + 2, close),
        ));
        cursor = close + 2;
      }
      return results;
    }

    final results = <({int start, int end, String expr})>[];
    var inSingle = false;
    var inDouble = false;
    var inTemplate = false;
    final templateBraceStack = <int>[];

    var i = 0;
    while (i < input.length) {
      final ch = input.codeUnitAt(i);

      if (inSingle || inDouble || inTemplate) {
        if (ch == 0x5C /* \ */) {
          i += i + 1 < input.length ? 2 : 1;
          continue;
        }
        if (ch == 0x7B /* { */ &&
            i + 1 < input.length &&
            input.codeUnitAt(i + 1) == 0x7B) {
          final close = _findMustacheClose(input, i + 2);
          if (close != -1) {
            results.add((
              start: i,
              end: close + 2,
              expr: input.substring(i + 2, close),
            ));
            i = close + 2;
            continue;
          }
          i += 2;
          continue;
        }
        if (inTemplate &&
            ch == 0x24 /* $ */ &&
            i + 1 < input.length &&
            input.codeUnitAt(i + 1) == 0x7B /* { */) {
          templateBraceStack.add(1);
          inTemplate = false;
          i += 2;
          continue;
        }
        if (inSingle && ch == 0x27 /* ' */) {
          inSingle = false;
        } else if (inDouble && ch == 0x22 /* " */) {
          inDouble = false;
        } else if (inTemplate && ch == 0x60 /* ` */) {
          inTemplate = false;
        }
        i++;
        continue;
      }

      if (ch == 0x2F /* / */ && i + 1 < input.length) {
        final next = input.codeUnitAt(i + 1);
        if (next == 0x2F /* / */) {
          var end = i + 2;
          while (end < input.length &&
              input.codeUnitAt(end) != 0x0A &&
              input.codeUnitAt(end) != 0x0D) {
            end++;
          }
          i = end;
          continue;
        }
        if (next == 0x2A /* * */) {
          final end = input.indexOf('*/', i + 2);
          if (end == -1) break;
          i = end + 2;
          continue;
        }
        final regexEnd = _findJsRegexLiteralEnd(input, i, input.length);
        if (regexEnd != -1) {
          i = regexEnd;
          continue;
        }
      }

      if (ch == 0x27 /* ' */) {
        inSingle = true;
        i++;
        continue;
      }
      if (ch == 0x22 /* " */) {
        inDouble = true;
        i++;
        continue;
      }
      if (ch == 0x60 /* ` */) {
        inTemplate = true;
        i++;
        continue;
      }

      if (ch == 0x7B /* { */ &&
          i + 1 < input.length &&
          input.codeUnitAt(i + 1) == 0x7B) {
        final close = _findMustacheClose(input, i + 2);
        if (close != -1) {
          results.add((
            start: i,
            end: close + 2,
            expr: input.substring(i + 2, close),
          ));
          i = close + 2;
          continue;
        }
        i += 2;
        continue;
      }

      if (templateBraceStack.isNotEmpty) {
        if (ch == 0x7B /* { */) {
          templateBraceStack[templateBraceStack.length - 1]++;
        } else if (ch == 0x7D /* } */) {
          final remaining = templateBraceStack.last - 1;
          if (remaining == 0) {
            templateBraceStack.removeLast();
            inTemplate = true;
          } else {
            templateBraceStack[templateBraceStack.length - 1] = remaining;
          }
        }
      }

      i++;
    }
    return results;
  }

  static int _findMustacheClose(String input, int contentStart) {
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    var inTemplate = false;
    for (var i = contentStart; i < input.length - 1; i++) {
      final ch = input.codeUnitAt(i);
      if (ch == 0x5C /* \ */) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble && !inTemplate) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle && !inTemplate) {
        inDouble = !inDouble;
      } else if (ch == 0x60 && !inSingle && !inDouble) {
        inTemplate = !inTemplate;
      } else if (!inSingle && !inDouble && !inTemplate) {
        if (ch == 0x7B) {
          depth++;
        } else if (ch == 0x7D) {
          if (depth == 0 && input.codeUnitAt(i + 1) == 0x7D) {
            return i;
          }
          if (depth > 0) depth--;
        }
      }
    }
    return -1;
  }

  static Map<String, String> _parsePutPairs(String body) {
    final map = <String, String>{};
    final decoded = LegadoBookSource.tryParseLenientJsonMap('{$body}');
    if (decoded != null) {
      for (final e in decoded.entries) {
        map[e.key] = e.value?.toString() ?? '';
      }
      return map;
    }
    for (final pair in _splitTopLevelPutEntries(body)) {
      final idx = pair.indexOf(':');
      if (idx <= 0) continue;
      final k = _stripQuotes(pair.substring(0, idx));
      final v = _stripQuotes(pair.substring(idx + 1));
      if (k.isNotEmpty) map[k] = v;
    }
    return map;
  }

  static List<String> _splitTopLevelPutEntries(String body) {
    final entries = <String>[];
    var inSingle = false;
    var inDouble = false;
    var braceDepth = 0;
    var bracketDepth = 0;
    var parenDepth = 0;
    var start = 0;
    for (var i = 0; i < body.length; i++) {
      final ch = body.codeUnitAt(i);
      if (ch == 0x5C /* \ */) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x7B) {
          braceDepth++;
        } else if (ch == 0x7D && braceDepth > 0) {
          braceDepth--;
        } else if (ch == 0x5B) {
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (ch == 0x28) {
          parenDepth++;
        } else if (ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x2C &&
            braceDepth == 0 &&
            bracketDepth == 0 &&
            parenDepth == 0) {
          final seg = body.substring(start, i).trim();
          if (seg.isNotEmpty) entries.add(seg);
          start = i + 1;
        }
      }
    }
    final tail = body.substring(start).trim();
    if (tail.isNotEmpty) entries.add(tail);
    return entries;
  }

  static List<String>? _tryDecodeJsonStringList(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
    } catch (_) {}
    return null;
  }

  static List<String>? _tryDecodeJsonRawItems(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .where((e) => e != null)
            .map((e) => e is String ? e : jsonEncode(e))
            .toList(growable: false);
      }
    } catch (_) {}
    return null;
  }

  static bool _looksLikeJsonRule(String rule) {
    final trimmed = rule.trim();
    return trimmed.startsWith(r'$.') ||
        trimmed.startsWith(r'$[') ||
        trimmed.toLowerCase().startsWith('@json:');
  }

  static String _stripQuotes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length >= 2) {
      final first = trimmed[0];
      final last = trimmed[trimmed.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        return trimmed.substring(1, trimmed.length - 1);
      }
    }
    return trimmed;
  }

  static String _hexDecodeToUtf8(String hex) {
    final cleaned = hex.replaceAll(_whitespaceRegex, '');
    if (cleaned.isEmpty || cleaned.length.isOdd) return '';
    final bytes = <int>[];
    for (var i = 0; i < cleaned.length; i += 2) {
      final byte = int.tryParse(cleaned.substring(i, i + 2), radix: 16);
      if (byte == null) return '';
      bytes.add(byte);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _formatTimestamp(int ms, {required bool utc}) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: utc);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm:$ss';
  }

  /// Converts Chinese numerals inside chapter titles (e.g. `第十二章`) into
  /// Arabic numerals (`第12章`), matching Legado's `java.toNumChapter`.
  static String toNumChapter(String input) {
    return input.replaceAllMapped(_chineseChapterNumRegex, (m) {
        final numVal = _chineseToInt(m.group(1)!);
        if (numVal == null) return m.group(0)!;
        return '第$numVal${m.group(2)!}';
      },
    );
  }

  static int? _chineseToInt(String cn) {
    const digits = <String, int>{
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = <String, int>{'十': 10, '百': 100, '千': 1000, '万': 10000};

    var total = 0;
    var section = 0;
    var number = 0;
    for (var i = 0; i < cn.length; i++) {
      final ch = cn[i];
      if (digits.containsKey(ch)) {
        number = digits[ch]!;
      } else if (units.containsKey(ch)) {
        final unit = units[ch]!;
        if (unit == 10000) {
          section = (section + number) * unit;
          total += section;
          section = 0;
          number = 0;
        } else {
          if (number == 0 && unit == 10 && section == 0 && i == 0) {
            number = 1;
          }
          section += number * unit;
          number = 0;
        }
      } else {
        return null;
      }
    }
    return total + section + number;
  }

  static final RegExp _bareJsonPathPattern = RegExp(
    r'^[a-zA-Z_][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
  );
  static final RegExp _rootJsonBracketPattern = RegExp(
    r'^(?:\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])+(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
  );
  static final Random _secureRandom = Random.secure();

  static bool _isMustacheTemplateRule(String rule) {
    final trimmed = rule.trim();
    if (!trimmed.contains('{{') &&
        !trimmed.contains(r'{$.') &&
        !trimmed.contains('{@@')) {
      return false;
    }
    final (:selectorPart, :regexSpec) =
        LegadoSelectorEngine.splitTrailingRegex(trimmed);
    if (selectorPart.trim().isEmpty && regexSpec.isNotEmpty) {
      return false;
    }
    final matches = _findMustacheExpressions(selectorPart);
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(selectorPart.substring(cursor, m.start));
      cursor = m.end;
    }
    buf.write(selectorPart.substring(cursor));
    final stripped = buf
        .toString()
        .replaceAll(_inlineSingleBracePlaceholderRegex, '')
        .trim();
    if (stripped.isEmpty) return true;
    if (stripped.contains('@') ||
        stripped.startsWith('//') ||
        stripped.startsWith('./') ||
        stripped.startsWith(r'$.') ||
        stripped.startsWith(r'$[') ||
        stripped.startsWith('class.') ||
        stripped.startsWith('id.') ||
        stripped.startsWith('tag.') ||
        stripped.startsWith('text.') ||
        stripped.startsWith('children') ||
        stripped.startsWith('#') ||
        stripped.startsWith('.') ||
        _looksLikeCssSelectorWithPlaceholders(stripped)) {
      return false;
    }
    return true;
  }

  static bool _looksLikeCssSelectorWithPlaceholders(String stripped) {
    // Handles selectors like `a[href*="{{$.id}}"]`, `[data-id="{{$.id}}"]`,
    // `div.item-{{$.id}}`, `div#ch-{{$.id}}`, `div:eq({{page}})`, `ul > li[data]`.
    if (_cssAttrPlaceholderStartRegex.hasMatch(stripped)) {
      return true;
    }
    if (_cssClassIdPseudoPlaceholderRegex.hasMatch(stripped)) {
      return true;
    }
    return false;
  }

  static bool _isJsonInput(String input) =>
      LegadoSelectorEngine.isJsonContainer(input);

  static String _normalizeRuleForInput(String input, String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty || !_isJsonInput(input)) return rule;
    return _normalizeJsonCombinatorRule(trimmed);
  }

  static String _normalizeJsonCombinatorRule(String rule) {
    final orParts = LegadoSelectorEngine.splitTopLevel(rule, '||');
    if (orParts.length > 1) {
      return orParts.map(_normalizeJsonCombinatorRule).join('||');
    }
    final andParts = LegadoSelectorEngine.splitTopLevel(rule, '&&');
    if (andParts.length > 1) {
      return andParts.map(_normalizeJsonCombinatorRule).join('&&');
    }
    final zipParts = LegadoSelectorEngine.splitTopLevel(rule, '%%');
    if (zipParts.length > 1) {
      return zipParts.map(_normalizeJsonCombinatorRule).join('%%');
    }

    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      rule,
    );
    final sel = selectorPart.trim();
    if (sel.isEmpty ||
        sel.startsWith('class.') ||
        sel.startsWith('id.') ||
        sel.startsWith('tag.') ||
        sel.startsWith('text.') ||
        sel == 'children') {
      return rule;
    }
    if (_rootJsonBracketPattern.hasMatch(sel)) {
      final normalizedSel = '\$$sel';
      return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
    }
    if (!_bareJsonPathPattern.hasMatch(sel)) {
      return rule;
    }
    final normalizedSel = '\$.$sel';
    return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
  }

  static String _coerceJsTargetToString(Object? target) {
    if (target == null) return '';
    if (target is String) return target;
    if (target is List) {
      return target.map(_coerceJsTargetToString).join('\n');
    }
    if (target is Map) return jsonEncode(target);
    return target.toString();
  }

  static Map<String, Object?> _buildJsHttpResponseMap(
    HttpFetchResult resp, {
    required String requestedUrl,
  }) {
    var finalUrl = resp.finalUrl;
    final parsedFinal = Uri.tryParse(finalUrl);
    if (parsedFinal != null && parsedFinal.path.isEmpty) {
      finalUrl = parsedFinal.replace(path: '/').toString();
    }
    final hdrs = <String, String>{...resp.headers};
    if (!hdrs.containsKey('location')) {
      if (resp.redirectLocation != null && resp.redirectLocation!.isNotEmpty) {
        hdrs['location'] = resp.redirectLocation!;
      } else if (finalUrl.isNotEmpty &&
          Uri.tryParse(finalUrl) != Uri.tryParse(requestedUrl)) {
        hdrs['location'] = finalUrl;
      }
    }
    return <String, Object?>{
      'body': resp.body,
      'bodyBytes': resp.rawBytes,
      'status': resp.statusCode,
      'statusCode': resp.statusCode,
      'url': finalUrl,
      'charset': resp.detectedCharset,
      'headers': hdrs,
      'cookies': resp.cookies,
    };
  }

  static Future<void> _cancellableSleep(
    Duration duration, {
    CancellationToken? cancelToken,
  }) {
    cancelToken?.throwIfCancelled();
    final completer = Completer<void>();
    Timer? timer;
    void onCancel() {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(const CancelledFailure());
      }
    }

    cancelToken?.addListener(onCancel);
    timer = Timer(duration, () {
      cancelToken?.removeListener(onCancel);
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future.whenComplete(() {
      cancelToken?.removeListener(onCancel);
    });
  }

  static bool _isWhitespaceChar(int code) =>
      code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D;

  static bool _isJsIdentPart(int code) =>
      (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x30 && code <= 0x39) ||
      code == 0x5F ||
      code == 0x24;

  static int _coerceTimestampMs(Object? raw) {
    if (raw == null) return 0;
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.toInt() : 0;
    final text = raw.toString().trim();
    if (text.isEmpty) return 0;
    final asNum = num.tryParse(text);
    if (asNum != null && asNum.isFinite) return asNum.toInt();
    return DateTime.tryParse(text)?.millisecondsSinceEpoch ?? 0;
  }

  static int? _tryParseInt(Object? raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.toInt() : null;
    return num.tryParse(raw.toString().trim())?.toInt();
  }

  static String _formatTimestampWithPattern(
    int ms, {
    required String pattern,
    required bool utc,
  }) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: utc);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return pattern
        .replaceAll('yyyy', y)
        .replaceAll('MM', m)
        .replaceAll('dd', d)
        .replaceAll('HH', hh)
        .replaceAll('mm', mm)
        .replaceAll('ss', ss);
  }

  static String _generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = JsCryptoHelpers.hexEncode(bytes);
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// Strips HTML tags and normalizes block newlines and entities into readable
  /// plain text (`java.htmlFormat`).
  static String formatHtmlText(String rawHtml) {
    if (rawHtml.trim().isEmpty) return '';
    final normalized = rawHtml
        .replaceAll(_brTagRegex, '\n')
        .replaceAll(_blockTagBreakRegex, '\n');
    final frag = html_parser.parseFragment(normalized);
    final text = (frag.text ?? '')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final lines = text
        .split('\n')
        .map((l) => l.replaceAll(_horizontalSpaceRegex, ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    return lines.join('\n');
  }
}

class _LegadoJsEvalContext {
  final LegadoEvalSession session;
  final Map<String, HostSyncCallback> jsoupHandlers;
  final String rawSourceKey;
  final CancellationToken? cancelToken;
  String activeBaseUrl;
  String currentContent;

  _LegadoJsEvalContext({
    required this.session,
    required this.jsoupHandlers,
    required this.rawSourceKey,
    required this.activeBaseUrl,
    required this.currentContent,
    required this.cancelToken,
  });
}

class _AsyncRewriteLruCache {
  final int capacity;
  final LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>
  _map =
      LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>();

  _AsyncRewriteLruCache(this.capacity);

  ({String jsLib, String body, bool isAsync}) getOrPut(
    (String, String) key,
    ({String jsLib, String body, bool isAsync}) Function() compute,
  ) {
    if (_map.containsKey(key)) {
      final existing = _map.remove(key)!;
      _map[key] = existing;
      return existing;
    }
    final computed = compute();
    if (_map.length >= capacity && _map.isNotEmpty) {
      _map.remove(_map.keys.first);
    }
    _map[key] = computed;
    return computed;
  }
}

class _ScopedJsRuntimeState {
  final LegadoRuleEvaluator evaluator;
  final String _deviceId;
  final ({String sanitizedJsLib, bool requestsCryptoJs}) _parsedJsLib;

  QjsSandboxRuntime? runtime;
  Future<void>? _evalLock;
  _LegadoJsEvalContext? _activeCtx;
  int _activeCalls = 0;
  bool _disposed = false;
  Completer<void>? _disposeCompleter;

  int _staticInstalledGen = -1;
  int _rhinoInstalledGen = -1;
  int _cryptoJsInstalledGen = -1;
  String? _loadedJsLib;
  int _loadedJsLibGen = -1;

  _ScopedJsRuntimeState({required this.evaluator})
    : _deviceId = JsCryptoHelpers.digestHex(
        'PureRead:${evaluator.sourceId}',
        'SHA-256',
      ).substring(0, 16),
      _parsedJsLib = LegadoCryptoJsShim.parseJsLib(evaluator.source?.jsLib);

  static final List<String> _jsoupHostFunctionNames = () {
    final probe = LegadoJsoupBridge();
    final names = probe.buildSyncHostFunctions().keys.toList(growable: false);
    probe.dispose();
    return names;
  }();

  static const String _staticPreludeScript = '''
function __normCryptoArg(v) {
  if (v == null) return null;
  if (Array.isArray(v)) return v;
  if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(v)) {
    return Array.from(v);
  }
  return String(v);
}
function __coerceTarget(t) {
  if (t == null) return null;
  if (typeof t === "string") return t;
  if (typeof t.outerHtml === "function") return t.outerHtml();
  if (Array.isArray(t)) {
    const out = [];
    for (let i = 0; i < t.length; i++) {
      const item = t[i];
      out.push(item && typeof item.outerHtml === "function" ? item.outerHtml() : String(item));
    }
    return out;
  }
  return String(t);
}
function __buildRespCookies(rawCookies) {
  const out = {};
  if (rawCookies && typeof rawCookies === "object") {
    const ks = Object.keys(rawCookies);
    for (let i = 0; i < ks.length; i++) {
      const k = ks[i];
      out[k] = rawCookies[k] == null ? "" : String(rawCookies[k]);
    }
  }
  Object.defineProperty(out, "get", {
    value: function(name) {
      const key = name == null ? "" : String(name);
      return Object.prototype.hasOwnProperty.call(out, key) ? out[key] : null;
    },
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(out, "toString", {
    value: function() {
      const pairs = Object.keys(out).map(function(k) { return k + "=" + out[k]; });
      return "{" + pairs.join(", ") + "}";
    },
    enumerable: false,
    configurable: true
  });
  return out;
}
function __wrapResp(r) {
  const hdrs = (r && r.headers) ? r.headers : {};
  const cks = __buildRespCookies(r && r.cookies);
  const bodyStr = (r && r.body) ? String(r.body) : "";
  const respObj = {
    body: () => bodyStr,
    bodyAsBytes: () => Array.isArray(r && r.bodyBytes) ? r.bodyBytes.slice() : host.strToBytes(bodyStr),
    url: () => (r && r.url) ? String(r.url) : "",
    statusCode: () => (r && r.status) ? r.status : 0,
    code: () => (r && r.status) ? r.status : 0,
    header: (k) => {
      const lk = String(k).toLowerCase();
      return hdrs[lk] || hdrs[k] || "";
    },
    headers: (k) => {
      if (!k) return hdrs;
      const lk = String(k).toLowerCase();
      const v = hdrs[lk] || hdrs[k];
      return v ? [v] : [];
    },
    cookies: () => cks,
    cookie: (k) => cks.get(k),
    raw: () => ({ request: () => ({ url: () => (r && r.url) ? String(r.url) : "" }) })
  };
  Object.defineProperty(respObj, "toString", {
    value: function() { return bodyStr; },
    enumerable: false,
    configurable: true
  });
  Object.defineProperty(respObj, "toJSON", {
    value: function(key) {
      if (key === "") return { __pureReadOuterHtml: bodyStr };
      return bodyStr;
    },
    enumerable: false,
    configurable: true
  });
  return respObj;
}
${LegadoJsoupBridge.jsPrelude}
Object.defineProperty(org.jsoup.nodes.Element.prototype, "toJSON", {
  value: function(key) {
    if (key === "") return { __pureReadOuterHtml: this.outerHtml() };
    return this.outerHtml();
  },
  enumerable: false,
  configurable: true,
  writable: true
});
function __blocksToElements(blocks) {
  const els = new org.jsoup.select.Elements();
  if (!Array.isArray(blocks)) return els;
  for (let i = 0; i < blocks.length; i++) {
    const raw = String(blocks[i]);
    const tm = raw.match(/^\\s*<(tr|td|th|tbody|thead|tfoot)\\b/i);
    if (tm) {
      const leadTag = tm[1].toLowerCase();
      const tdoc = org.jsoup.Jsoup.parse("<table>" + raw + "</table>", baseUrl);
      const picked = tdoc.selectFirst(leadTag);
      if (picked) { els.push(picked); continue; }
    }
    const doc = org.jsoup.Jsoup.parse(raw, baseUrl);
    const bodyEl = doc.selectFirst("body");
    const kids = bodyEl ? bodyEl.children() : doc.children();
    if (kids && kids.length > 0) {
      for (let j = 0; j < kids.length; j++) {
        els.push(kids[j]);
      }
    } else {
      els.push(doc);
    }
  }
  return els;
}
var __deviceIdVal = host.javaDeviceId();
function __makeDeviceIdFn() {
  const fn = function() { return __deviceIdVal; };
  fn.toString = function() { return __deviceIdVal; };
  fn.valueOf = function() { return __deviceIdVal; };
  return fn;
}
function __pureReadMakeJava(cfg) {
  const j = {
    put: (k, v) => host.javaPut(String(k), v == null ? "" : String(v)),
    get: (k) => host.javaGetVar(String(k)),
    ruleUrl: cfg.ruleUrl,
    key: cfg.key,
    androidId: __makeDeviceIdFn(),
    deviceID: __makeDeviceIdFn(),
    deviceId: __makeDeviceIdFn(),
    initUrl: (u) => host.javaInitUrl(u == null ? null : String(u)),
    reGetBook: () => { host.javaReGetBook(); },
    refreshBookUrl: () => { host.javaRefreshBookUrl(); },
    startBrowser: (u, t) => { host.javaStartBrowser(u == null ? "" : String(u), t == null ? "" : String(t)); return null; },
    __asyncAjax: async (u) => await host.legadoAjax(String(u)),
    __asyncAjaxAll: async (urls) => (await host.legadoAjaxAll(Array.isArray(urls) ? urls.map(u => String(u)) : [])).map(__wrapResp),
    __asyncHttpGet: async (u, h) => __wrapResp(await host.legadoHttpGet(String(u), h || null)),
    __asyncHttpPost: async (u, b, h) => __wrapResp(await host.legadoHttpPost(String(u), b == null ? "" : String(b), h || null)),
    __asyncHttpHead: async (u, h) => __wrapResp(await host.legadoHttpHead(String(u), h || null)),
    __asyncHttpGetStrResponse: async (u, h) => __wrapResp(await host.legadoHttpGetStrResponse(u == null ? "" : String(u), h || null)),
    __asyncConnect: async (u, h) => __wrapResp(await host.legadoHttpGet(String(u), h || null)),
    ajax: (u) => "",
    ajaxAll: (urls) => [],
    connect: (u, h) => __wrapResp({}),
    post: (u, b, h) => __wrapResp({}),
    head: (u, h) => __wrapResp({}),
    getStrResponse: (u, h) => __wrapResp({}),
    setContent: (c, u) => { host.javaSetContent(c == null ? "" : String(c), u == null ? null : String(u)); },
    getString: (r, tOrBool, isUrlFlag) => {
      const ruleStr = r == null ? "" : String(r);
      let target = null;
      let isUrl = false;
      if (typeof tOrBool === "boolean") {
        isUrl = tOrBool;
      } else {
        target = __coerceTarget(tOrBool);
        isUrl = Boolean(isUrlFlag);
      }
      const res = host.javaGetString(ruleStr, target);
      return (isUrl && res) ? j.toURL(res).href : res;
    },
    getStringList: (r, tOrBool, isUrlFlag) => {
      const ruleStr = r == null ? "" : String(r);
      let target = null;
      let isUrl = false;
      if (typeof tOrBool === "boolean") {
        isUrl = tOrBool;
      } else {
        target = __coerceTarget(tOrBool);
        isUrl = Boolean(isUrlFlag);
      }
      let list = host.javaGetStringList(ruleStr, target);
      if (!Array.isArray(list)) list = [];
      if (isUrl) {
        list = list.map((item) => item ? j.toURL(item).href : "").filter((item) => item.length > 0);
      }
      return typeof __attachJavaListMethods === "function"
        ? __attachJavaListMethods(list)
        : list;
    },
    getElements: (r, t) => __blocksToElements(host.javaGetElements(r == null ? "" : String(r), __coerceTarget(t))),
    getElement: (r, t) => __blocksToElements(host.javaGetElement(r == null ? "" : String(r), __coerceTarget(t))),
    md5Encode: (s) => host.md5(s == null ? "" : String(s)),
    md5Encode16: (s) => host.md5Encode16(s == null ? "" : String(s)),
    base64Encode: (s) => {
      if (Array.isArray(s) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(s))) {
        return host.bytesToBase64(__normCryptoArg(s));
      }
      return host.base64Encode(s == null ? "" : String(s));
    },
    base64Decode: (s, flagsOrCharset) => {
      const str = s == null ? "" : String(s);
      if (typeof flagsOrCharset === "string" && flagsOrCharset.length > 0) {
        return host.bytesToUtf8(host.base64DecodeBytes(str), flagsOrCharset);
      }
      return host.base64Decode(str);
    },
    base64Decoder: (s, flagsOrCharset) => {
      const str = s == null ? "" : String(s);
      if (typeof flagsOrCharset === "string" && flagsOrCharset.length > 0) {
        return host.bytesToUtf8(host.base64DecodeBytes(str), flagsOrCharset);
      }
      return host.base64Decode(str);
    },
    digestHex: (d, alg) => host.digestHex(__normCryptoArg(d), alg == null ? "SHA-256" : String(alg)),
    digestBase64: (d, alg) => host.digestBase64(__normCryptoArg(d), alg == null ? "SHA-256" : String(alg)),
    sha256Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-256"),
    sha1Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-1"),
    sha512Encode: (s) => host.digestHex(s == null ? "" : String(s), "SHA-512"),
    hexEncodeToString: (s) => host.hexEncode(__normCryptoArg(s)),
    HMacHex: (d, alg, key) => host.hmacHex(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    HMacBase64: (d, alg, key) => host.hmacBase64(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    hmacHex: (d, alg, key) => host.hmacHex(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    hmacBase64: (d, alg, key) => host.hmacBase64(__normCryptoArg(d), __normCryptoArg(key), String(alg)),
    createDigest: (alg) => {
      const _alg = alg == null ? "SHA-256" : String(alg);
      return {
        digestHex: (d) => host.digestHex(__normCryptoArg(d), _alg),
        digestBase64: (d) => host.digestBase64(__normCryptoArg(d), _alg),
        digest: (d) => host.javaDigestBytes(__normCryptoArg(d), _alg),
      };
    },
    createHMac: (alg, key) => {
      const _alg = alg == null ? "HmacSHA256" : String(alg);
      const _k = __normCryptoArg(key);
      return {
        digestHex: (d) => host.hmacHex(__normCryptoArg(d), _k, _alg),
        digestBase64: (d) => host.hmacBase64(__normCryptoArg(d), _k, _alg),
        digest: (d) => host.javaHmacBytes(__normCryptoArg(d), _k, _alg),
      };
    },
    randomUUID: () => host.javaRandomUUID(),
    refreshTocUrl: () => {},
    toURL: (u, b) => {
      const parsed = host.javaToURL(u == null ? "" : String(u), b == null ? null : String(b));
      parsed.toString = () => parsed.href;
      return parsed;
    },
    htmlFormat: (h) => host.javaHtmlFormat(h == null ? "" : String(h)),
    strToBytes: (s) => host.strToBytes(s == null ? "" : String(s)),
    base64DecodeToByteArray: (s) => host.base64DecodeBytes(s == null ? "" : String(s)),
    hexDecodeToByteArray: (s) => host.hexDecodeBytes(s == null ? "" : String(s)),
    aesBase64DecodeToString: (str, key, transformation, iv) => host.aesDecodeBase64(str == null ? "" : String(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesDecodeToString: (data, key, transformation, iv) => host.symmetricCrypto("decryptStr", transformation == null ? null : String(transformation), __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(data)),
    aesBase64Encode: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesEncodeToString: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    aesEncodeToBase64String: (str, key, transformation, iv) => host.aesEncodeBase64(__normCryptoArg(str), __normCryptoArg(key), transformation == null ? null : String(transformation), __normCryptoArg(iv)),
    desEncodeToBase64String: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DES/CBC/PKCS5Padding" : "DES/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DES/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("encryptBase64", _t, __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(str)); },
    desBase64DecodeToString: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DES/CBC/PKCS5Padding" : "DES/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DES/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("decryptBase64Str", _t, __normCryptoArg(key), __normCryptoArg(iv), str == null ? "" : String(str)); },
    tripleDESEncodeBase64Str: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DESede/CBC/PKCS5Padding" : "DESede/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DESede/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("encryptBase64", _t, __normCryptoArg(key), __normCryptoArg(iv), __normCryptoArg(str)); },
    tripleDESDecodeBase64Str: (str, key, transformation, iv) => { const _s = transformation == null ? "" : String(transformation).trim(); const _h = _s.split("/")[0].toUpperCase(); const _t = !_s ? ((iv != null && String(iv).length > 0) ? "DESede/CBC/PKCS5Padding" : "DESede/ECB/PKCS5Padding") : ((_h === "ECB" || _h === "CBC") ? ("DESede/" + _s + (_s.indexOf("/") === -1 ? "/PKCS5Padding" : "")) : _s); return host.symmetricCrypto("decryptBase64Str", _t, __normCryptoArg(key), __normCryptoArg(iv), str == null ? "" : String(str)); },
    createSymmetricCrypto: (transformation, key, iv) => {
      const _t = transformation == null ? "AES/ECB/PKCS5Padding" : String(transformation);
      const _k = __normCryptoArg(key);
      const _iv = __normCryptoArg(iv);
      host.symmetricCrypto("validate", _t, _k, _iv, null);
      return {
        decryptStr: (data) => host.symmetricCrypto("decryptStr", _t, _k, _iv, __normCryptoArg(data)),
        decrypt: (data) => host.symmetricCrypto("decrypt", _t, _k, _iv, __normCryptoArg(data)),
        decryptBase64Str: (data) => host.symmetricCrypto("decryptBase64Str", _t, _k, _iv, data == null ? "" : String(data)),
        decryptHexStr: (data) => host.symmetricCrypto("decryptHexStr", _t, _k, _iv, data == null ? "" : String(data)),
        decryptBase64: (data) => host.symmetricCrypto("decryptBase64", _t, _k, _iv, data == null ? "" : String(data)),
        decryptHex: (data) => host.symmetricCrypto("decryptHex", _t, _k, _iv, data == null ? "" : String(data)),
        encryptBase64: (str) => host.symmetricCrypto("encryptBase64", _t, _k, _iv, __normCryptoArg(str)),
        encryptHex: (str) => host.symmetricCrypto("encryptHex", _t, _k, _iv, __normCryptoArg(str)),
        encrypt: (str) => host.symmetricCrypto("encrypt", _t, _k, _iv, __normCryptoArg(str)),
      };
    },
    hexDecodeToString: (s) => host.javaHexDecodeToString(s == null ? "" : String(s)),
    encodeURI: (s, enc) => host.javaEncodeURI(s == null ? "" : String(s), enc == null ? null : String(enc)),
    decodeURI: (s) => host.javaDecodeURI(s == null ? "" : String(s)),
    timeFormat: (ts) => host.javaTimeFormat((ts instanceof Date) ? ts.getTime() : (ts || 0)),
    timeFormatUTC: function(ts, fmtOrOff, off) {
      const _ts = (ts instanceof Date) ? ts.getTime() : (ts || 0);
      if (off === undefined) {
        return host.javaTimeFormatUTC(_ts, fmtOrOff == null ? 0 : fmtOrOff);
      }
      return host.javaTimeFormatUTC(_ts, fmtOrOff == null ? "yyyy-MM-dd HH:mm:ss" : String(fmtOrOff), off == null ? 0 : off);
    },
    toNumChapter: (s) => host.javaToNumChapter(s == null ? "" : String(s)),
    t2s: (s) => host.t2s(s == null ? "" : String(s)),
    s2t: (s) => host.s2t(s == null ? "" : String(s)),
    getWebViewUA: () => cfg.webViewUA,
    log: (msg) => { host.log(msg == null ? "" : String(msg)); },
    toast: (msg) => { host.javaToast(msg == null ? "" : String(msg)); },
    longToast: (msg) => { host.javaToast(msg == null ? "" : String(msg)); },
    getCookie: (u, k) => k ? host.cookieGetKey(String(u), String(k)) : host.cookieGetCookie(String(u))
  };
  if (globalThis.__legadoRhinoInstalled && globalThis.Packages && globalThis.Packages.java) {
    j.lang = globalThis.Packages.java.lang;
    j.util = globalThis.Packages.java.util;
  }
  return j;
}
function __pureReadMakeCookie() {
  return {
    getCookie: (u) => host.cookieGetCookie(String(u)),
    getKey: (u, k) => host.cookieGetKey(String(u), String(k)),
    setCookie: (u, v) => { host.cookieSetCookie(String(u), String(v)); },
    removeCookie: (u) => { host.cookieRemoveCookie(String(u)); }
  };
}
function __pureReadMakeBook(cfg) {
  return {
    get name() { return host.bookGetName(); },
    set name(v) { host.bookSetName(v == null ? "" : String(v)); },
    get bookUrl() { return host.bookGetBookUrl(); },
    set bookUrl(v) { host.bookSetBookUrl(v == null ? "" : String(v)); },
    get tocUrl() { return host.bookGetTocUrl(); },
    set tocUrl(v) { host.bookSetTocUrl(v == null ? "" : String(v)); },
    get author() { return host.bookGetAuthor(); },
    set author(v) { host.bookSetAuthor(v == null ? "" : String(v)); },
    get kind() { return host.bookGetKind(); },
    set kind(v) { host.bookSetKind(v == null ? "" : String(v)); },
    get intro() { return host.bookGetIntro(); },
    set intro(v) { host.bookSetIntro(v == null ? "" : String(v)); },
    get coverUrl() { return host.bookGetCoverUrl(); },
    set coverUrl(v) { host.bookSetCoverUrl(v == null ? "" : String(v)); },
    get customIntro() { return host.bookGetCustomIntro(); },
    set customIntro(v) { host.bookSetCustomIntro(v == null ? "" : String(v)); },
    get lastChapterName() { return host.bookGetLastChapterName(); },
    set lastChapterName(v) { host.bookSetLastChapterName(v == null ? "" : String(v)); },
    get canUpdate() { return host.bookGetCanUpdate(); },
    set canUpdate(v) { host.bookSetCanUpdate(Boolean(v)); },
    getCanUpdate: () => host.bookGetCanUpdate(),
    setCanUpdate: (v) => { host.bookSetCanUpdate(Boolean(v)); },
    origin: cfg.rawSourceKey,
    type: cfg.bookSourceType,
    durChapterTitle: cfg.chapterTitle,
    durChapterIndex: cfg.chapterIndex,
    durChapterUrl: cfg.chapterUrl,
    totalChapterNum: cfg.totalChapterNum,
    get variable() { return host.bookGetVariableStr(); },
    set variable(v) { host.bookSetVariableStr(v == null ? "" : String(v)); },
    getVariable: (k) => host.bookGetVar(k == null ? "" : String(k)),
    putVariable: (k, v) => host.bookPutVar(k == null ? "" : String(k), v == null ? "" : String(v)),
    getCustomVariable: () => host.bookGetCustomVariable(),
    putCustomVariable: (v) => host.bookPutCustomVariable(v == null ? "" : String(v)),
    setReverseToc: (v) => { host.bookSetReverseToc(Boolean(v)); },
    setUseReplaceRule: (v) => { host.bookSetUseReplaceRule(Boolean(v)); }
  };
}
function __pureReadMakeCache() {
  return {
    get: (k) => host.cacheGet(k == null ? "" : String(k)),
    put: (k, v, saveSeconds) => { host.cachePut(k == null ? "" : String(k), v == null ? "" : String(v), saveSeconds == null ? null : Number(saveSeconds)); },
    delete: (k) => { host.cacheDelete(k == null ? "" : String(k)); },
    getFromMemory: (k) => host.cacheGet(k == null ? "" : String(k)),
    putMemory: (k, v) => { host.cachePut(k == null ? "" : String(k), v == null ? "" : String(v), null); },
    deleteMemory: (k) => { host.cacheDelete(k == null ? "" : String(k)); },
    getFile: (k) => host.cacheGetFile(k == null ? "" : String(k)),
    putFile: (k, v, saveSeconds) => { host.cachePutFile(k == null ? "" : String(k), v == null ? "" : String(v), saveSeconds == null ? null : Number(saveSeconds)); },
    deleteFile: (k) => { host.cacheDeleteFile(k == null ? "" : String(k)); }
  };
}
function __pureReadMakeSource(cfg) {
  const s = {
    key: cfg.rawSourceKey,
    bookSourceUrl: cfg.rawSourceKey,
    bookSourceName: cfg.bookSourceName,
    bookSourceType: cfg.bookSourceType,
    bookSourceComment: cfg.bookSourceComment,
    variableComment: cfg.variableComment,
    header: cfg.rawHeader,
    loginUrl: cfg.loginUrl,
    getKey: () => cfg.rawSourceKey,
    getVariable: () => host.sourceGetVariable(),
    setVariable: (v) => { host.sourceSetVariable(v == null ? "" : String(v)); },
    put: (k, v) => host.javaPut(String(k), v == null ? "" : String(v)),
    get: (k) => host.javaGetVar(String(k)),
    getHeaderMap: () => {
      const h = cfg.headers || {};
      const out = {};
      const ks = Object.keys(h);
      for (let i = 0; i < ks.length; i++) out[ks[i]] = h[ks[i]];
      return out;
    },
    getLoginInfo: () => "",
    getLoginInfoMap: () => ({}),
    getLoginHeader: () => host.sourceGetLoginHeader(),
    putLoginHeader: (v) => host.sourcePutLoginHeader(v == null ? "" : (typeof v === "string" ? v : JSON.stringify(v))),
    getLoginHeaderMap: () => { try { const h = host.sourceGetLoginHeader(); return h ? JSON.parse(h) : {}; } catch(_) { return {}; } }
  };
  s.getSource = () => s;
  return s;
}
var __pureReadBaselineKeys = Object.create(null);
function __pureReadCaptureBaseline(transientKeys) {
  const skip = Object.create(null);
  if (Array.isArray(transientKeys)) {
    for (let i = 0; i < transientKeys.length; i++) {
      skip[transientKeys[i]] = true;
    }
  }
  const names = Object.getOwnPropertyNames(globalThis);
  for (let i = 0; i < names.length; i++) {
    const k = names[i];
    if (!skip[k]) {
      __pureReadBaselineKeys[k] = true;
    }
  }
}
function __pureReadPrepareEval(cfg) {
  if (cfg.clearCryptoJs) {
    if (Object.prototype.hasOwnProperty.call(globalThis, "CryptoJS")) {
      globalThis.CryptoJS = undefined;
    }
    delete globalThis.__legadoCryptoJsInstalled;
    delete __pureReadBaselineKeys.CryptoJS;
    delete __pureReadBaselineKeys.__legadoCryptoJsInstalled;
  }
  const keep = Object.create(null);
  keep.java = true;
  keep.cookie = true;
  keep.book = true;
  keep.cache = true;
  keep.source = true;
  if (cfg.clearCryptoJs) {
    keep.CryptoJS = true;
  }
  if (Array.isArray(cfg.keepKeys)) {
    for (let i = 0; i < cfg.keepKeys.length; i++) {
      keep[cfg.keepKeys[i]] = true;
    }
  }
  const allNames = Object.getOwnPropertyNames(globalThis);
  for (let i = 0; i < allNames.length; i++) {
    const k = allNames[i];
    if (k === "__pureReadBaselineKeys" || __pureReadBaselineKeys[k] || keep[k]) {
      continue;
    }
    if (!Reflect.deleteProperty(globalThis, k)) {
      globalThis[k] = undefined;
    }
  }
  if (Array.isArray(globalThis.__legadoResultBlocks)) {
    globalThis.result = __blocksToElements(globalThis.__legadoResultBlocks);
  }
  if (typeof globalThis.chapter === "object" && globalThis.chapter !== null) {
    globalThis.chapter.putVariable = function(k, v) {
      return host.chapterPutVar(k == null ? "" : String(k), v == null ? "" : String(v));
    };
    globalThis.chapter.getVariable = function(k) {
      return host.chapterGetVar(k == null ? "" : String(k));
    };
  }
  globalThis.java = __pureReadMakeJava(cfg);
  globalThis.cookie = __pureReadMakeCookie();
  globalThis.book = __pureReadMakeBook(cfg);
  globalThis.cache = __pureReadMakeCache();
  globalThis.source = __pureReadMakeSource(cfg);
}
''';

  QjsSandboxRuntime _obtainRuntime() {
    final existing = runtime;
    if (existing != null) return existing;

    final syncHost = <String, HostSyncCallback>{};
    for (final name in _jsoupHostFunctionNames) {
      syncHost[name] = (args) {
        final handler = _activeCtx?.jsoupHandlers[name];
        if (handler == null) {
          throw StateError('No active JSoup bridge for $name');
        }
        return handler(args);
      };
    }

    syncHost.addAll(<String, HostSyncCallback>{
      'javaPut': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.javaVars[k] = v;
        return v;
      },
      'javaGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return ctx.session.getVarWithFallback(k);
      },
      'chapterPutVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.chapterVars[k] = v;
        return v;
      },
      'chapterGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return ctx.session.chapterVars[k] ?? '';
      },
      'javaDeviceId': (_) => _deviceId,
      'javaInitUrl': (args) {
        final ctx = _activeCtx!;
        if (args.isNotEmpty && args[0] != null) {
          final nextUrl = args[0].toString().trim();
          if (nextUrl.isNotEmpty) {
            final resolved = SourceHttpClient.resolveUrl(
              nextUrl,
              ctx.activeBaseUrl,
            );
            ctx.activeBaseUrl =
                SourceHttpClient.tryNormalizeHttpUri(resolved)?.toString() ??
                resolved;
          }
        }
        return ctx.activeBaseUrl;
      },
      'javaReGetBook': (_) {
        _activeCtx!.session.logs.add('[compat] java.reGetBook()');
        return null;
      },
      'javaRefreshBookUrl': (_) {
        _activeCtx!.session.logs.add('[compat] java.refreshBookUrl()');
        return null;
      },
      'javaStartBrowser': (args) {
        final u = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final t = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        _activeCtx!.session.logs.add('[browser] ${t.isEmpty ? u : "$t: $u"}');
        return null;
      },
      'javaToast': (args) {
        final msg = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.logs.add('[toast] $msg');
        return null;
      },
      'javaSetContent': (args) {
        final ctx = _activeCtx!;
        ctx.currentContent = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        if (args.length > 1 && args[1] != null) {
          final nextBase = args[1].toString().trim();
          if (nextBase.isNotEmpty) {
            ctx.activeBaseUrl =
                SourceHttpClient.tryNormalizeHttpUri(nextBase)?.toString() ??
                nextBase;
          }
        }
        return null;
      },
      'javaGetString': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          for (final item in targetArg) {
            final itemStr = LegadoRuleEvaluator._coerceJsTargetToString(item);
            final val = LegadoSelectorEngine.selectOne(
              itemStr,
              LegadoRuleEvaluator._normalizeRuleForInput(itemStr, rule),
              preserveRawHtml: true,
            );
            if (val.isNotEmpty) return val;
          }
          return '';
        }
        final target = targetArg != null
            ? LegadoRuleEvaluator._coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectOne(
          target,
          LegadoRuleEvaluator._normalizeRuleForInput(target, rule),
          preserveRawHtml: true,
        );
      },
      'javaGetStringList': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          final out = <String>[];
          for (final item in targetArg) {
            final itemStr = LegadoRuleEvaluator._coerceJsTargetToString(item);
            out.addAll(
              LegadoSelectorEngine.selectValues(
                itemStr,
                LegadoRuleEvaluator._normalizeRuleForInput(itemStr, rule),
                preserveRawHtml: true,
              ),
            );
          }
          return out;
        }
        final target = targetArg != null
            ? LegadoRuleEvaluator._coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectValues(
          target,
          LegadoRuleEvaluator._normalizeRuleForInput(target, rule),
          preserveRawHtml: true,
        );
      },
      'javaGetElements': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          final out = <String>[];
          for (final item in targetArg) {
            final itemStr = LegadoRuleEvaluator._coerceJsTargetToString(item);
            out.addAll(
              LegadoSelectorEngine.selectElements(
                itemStr,
                LegadoRuleEvaluator._normalizeRuleForInput(itemStr, rule),
              ),
            );
          }
          return out;
        }
        final target = targetArg != null
            ? LegadoRuleEvaluator._coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectElements(
          target,
          LegadoRuleEvaluator._normalizeRuleForInput(target, rule),
        );
      },
      'javaGetElement': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        final target = targetArg != null
            ? LegadoRuleEvaluator._coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        final list = LegadoSelectorEngine.selectElements(
          target,
          LegadoRuleEvaluator._normalizeRuleForInput(target, rule),
        );
        return list.isEmpty ? const <String>[] : <String>[list.first];
      },
      'javaDigestBytes': (args) {
        final dataArg = args.isNotEmpty ? args[0] : null;
        final alg = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        return JsCryptoHelpers.digestBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          alg,
        );
      },
      'javaHmacBytes': (args) {
        final dataArg = args.isNotEmpty ? args[0] : null;
        final keyArg = args.length > 1 ? args[1] : null;
        final alg = args.length > 2 ? (args[2]?.toString() ?? '') : '';
        return JsCryptoHelpers.hmacBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          JsCryptoHelpers.coerceBytes(keyArg, name: 'key'),
          alg,
        );
      },
      'javaRandomUUID': (_) => LegadoRuleEvaluator._generateUuidV4(),
      'javaToURL': (args) {
        final ctx = _activeCtx!;
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawBase = args.length > 1 ? args[1]?.toString() : null;
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          (rawBase != null && rawBase.trim().isNotEmpty)
              ? rawBase
              : ctx.activeBaseUrl,
        );
        final uri = Uri.tryParse(resolved);
        if (uri == null) {
          return <String, Object?>{
            'host': '',
            'protocol': '',
            'path': '',
            'file': '',
            'query': '',
            'port': -1,
            'authority': '',
            'href': resolved,
          };
        }
        return <String, Object?>{
          'host': uri.host,
          'protocol': uri.scheme,
          'path': uri.path,
          'file': uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path,
          'query': uri.query,
          'port': uri.hasPort ? uri.port : -1,
          'authority': uri.authority,
          'href': uri.toString(),
        };
      },
      'javaHtmlFormat': (args) {
        final rawHtml = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return LegadoRuleEvaluator.formatHtmlText(rawHtml);
      },
      'javaHexDecodeToString': (args) {
        final hex = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return LegadoRuleEvaluator._hexDecodeToUtf8(hex);
      },
      'javaEncodeURI': (args) {
        final str = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final enc = args.length > 1 ? args[1]?.toString() : null;
        return SourceHttpClient.encodeQueryComponentForCharset(
          str,
          charset: enc,
        );
      },
      'javaDecodeURI': (args) {
        final str = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        try {
          return Uri.decodeComponent(str);
        } catch (_) {
          return str;
        }
      },
      'javaTimeFormat': (args) {
        final ms = LegadoRuleEvaluator._coerceTimestampMs(
          args.isNotEmpty ? args[0] : null,
        );
        return LegadoRuleEvaluator._formatTimestamp(ms, utc: false);
      },
      'javaTimeFormatUTC': LegadoRuleEvaluator._formatTimeUTCFromArgs,
      'javaToNumChapter': (args) {
        final s = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return LegadoRuleEvaluator.toNumChapter(s);
      },
      'cookieGetCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        return ctx.session.getCookieSync(u);
      },
      'cookieGetKey': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        final k = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        return ctx.session.getCookieKeySync(u, k);
      },
      'cookieSetCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.setCookieSync(u, v);
        return null;
      },
      'cookieRemoveCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        ctx.session.removeCookieSync(u);
        return null;
      },
      'sourceGetVariable': (_) => _activeCtx!.session.sourceVariable,
      'sourceSetVariable': (args) {
        _activeCtx!.session.sourceVariable = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : '';
        return null;
      },
      'sourceGetLoginHeader': (_) => _activeCtx!.session.loginHeader,
      'sourcePutLoginHeader': (args) {
        final val = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.loginHeader = val;
        return val;
      },
      'bookGetName': (_) => _activeCtx!.session.bookName,
      'bookSetName': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookName = v;
        return v;
      },
      'bookGetBookUrl': (_) => _activeCtx!.session.bookUrl,
      'bookSetBookUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookUrl = v;
        return v;
      },
      'bookGetTocUrl': (_) => _activeCtx!.session.tocUrl,
      'bookSetTocUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.tocUrl = v;
        return v;
      },
      'bookGetAuthor': (_) => _activeCtx!.session.bookAuthor,
      'bookSetAuthor': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookAuthor = v;
        return v;
      },
      'bookGetKind': (_) => _activeCtx!.session.bookKind,
      'bookSetKind': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookKind = v;
        return v;
      },
      'bookGetIntro': (_) => _activeCtx!.session.bookIntro,
      'bookSetIntro': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookIntro = v;
        return v;
      },
      'bookGetCoverUrl': (_) => _activeCtx!.session.bookCoverUrl,
      'bookSetCoverUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCoverUrl = v;
        return v;
      },
      'bookGetCustomIntro': (_) => _activeCtx!.session.bookCustomIntro,
      'bookSetCustomIntro': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCustomIntro = v;
        return v;
      },
      'bookGetLastChapterName': (_) => _activeCtx!.session.bookLastChapterName,
      'bookSetLastChapterName': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookLastChapterName = v;
        return v;
      },
      'bookGetCanUpdate': (_) => _activeCtx!.session.bookCanUpdate,
      'bookSetCanUpdate': (args) {
        final ctx = _activeCtx!;
        ctx.session.bookCanUpdate = args.isNotEmpty && args[0] == true;
        return ctx.session.bookCanUpdate;
      },
      'bookSetReverseToc': (args) {
        _activeCtx!.session.reverseToc = args.isNotEmpty && args[0] == true;
        return null;
      },
      'bookSetUseReplaceRule': (args) {
        _activeCtx!.session.useReplaceRule = args.isEmpty || args[0] != false;
        return null;
      },
      'bookGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        ctx.session.syncBookVarsFromVariable();
        return ctx.session.bookVars[k] ?? '';
      },
      'bookPutVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.syncBookVarsFromVariable();
        ctx.session.bookVars[k] = v;
        if (ctx.session.bookVariable.isEmpty ||
            ctx.session.bookVariable.trimLeft().startsWith('{')) {
          ctx.session.bookVariable = jsonEncode(ctx.session.bookVars);
        }
        return v;
      },
      'bookGetVariableStr': (_) {
        final session = _activeCtx!.session;
        if (session.bookVariable.isNotEmpty) return session.bookVariable;
        if (session.bookVars.isNotEmpty) return jsonEncode(session.bookVars);
        return '';
      },
      'bookSetVariableStr': (args) {
        final session = _activeCtx!.session;
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        session.bookVariable = v;
        if (v.trim().isEmpty) {
          session.bookVars.clear();
        } else if (v.trimLeft().startsWith('{')) {
          try {
            final decoded = jsonDecode(v);
            if (decoded is Map) {
              session.bookVars.clear();
              for (final e in decoded.entries) {
                session.bookVars[e.key.toString()] =
                    e.value?.toString() ?? '';
              }
            }
          } catch (_) {}
        }
        return null;
      },
      'bookGetCustomVariable': (_) {
        final session = _activeCtx!.session;
        if (session.bookCustomVariable.isNotEmpty) {
          return session.bookCustomVariable;
        }
        return session.bookVars['custom'] ?? '';
      },
      'bookPutCustomVariable': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCustomVariable = v;
        return v;
      },
      'cacheGet': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final entry = session.cacheEntries[k];
        if (entry == null) return null;
        if (entry.isExpired(DateTime.now().millisecondsSinceEpoch)) {
          session.cacheEntries.remove(k);
          return null;
        }
        return entry.value;
      },
      'cachePut': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        final saveSeconds = args.length > 2
            ? LegadoRuleEvaluator._tryParseInt(args[2])
            : null;
        final expiresAtMs = (saveSeconds != null && saveSeconds > 0)
            ? DateTime.now().millisecondsSinceEpoch + saveSeconds * 1000
            : null;
        session.cacheEntries[k] = LegadoCacheEntry(v, expiresAtMs);
        return null;
      },
      'cacheDelete': (args) {
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.cacheEntries.remove(k);
        return null;
      },
      'cacheGetFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final expEntry = session.cacheEntries['__file__:$k'];
        if (expEntry != null &&
            expEntry.isExpired(DateTime.now().millisecondsSinceEpoch)) {
          session.cacheEntries.remove('__file__:$k');
          session.cachedFiles.remove(k);
          return null;
        }
        return session.cachedFiles[k];
      },
      'cachePutFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        final saveSeconds = args.length > 2
            ? LegadoRuleEvaluator._tryParseInt(args[2])
            : null;
        session.cachedFiles[k] = v;
        if (saveSeconds != null && saveSeconds > 0) {
          session.cacheEntries['__file__:$k'] = LegadoCacheEntry(
            v,
            DateTime.now().millisecondsSinceEpoch + saveSeconds * 1000,
          );
        } else {
          session.cacheEntries.remove('__file__:$k');
        }
        return null;
      },
      'cacheDeleteFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        session.cachedFiles.remove(k);
        session.cacheEntries.remove('__file__:$k');
        return null;
      },
    });

    final bookSource = evaluator.source;
    final asyncHost = <String, HostAsyncCallback>{
      '__safeSleep': (args) async {
        final ctx = _activeCtx!;
        final rawMs =
            LegadoRuleEvaluator._tryParseInt(args.isNotEmpty ? args[0] : 0) ??
            0;
        final clampedMs = rawMs.clamp(0, 2000);
        if (clampedMs > 0) {
          await LegadoRuleEvaluator._cancellableSleep(
            Duration(milliseconds: clampedMs),
            cancelToken: ctx.cancelToken,
          );
        } else {
          ctx.cancelToken?.throwIfCancelled();
        }
        return null;
      },
      '__legadoHttpRequest': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': const <String, String>{},
            'cookies': const <String, String>{},
          };
        }
        final spec = args.isNotEmpty && args[0] is Map
            ? args[0] as Map
            : const <Object?, Object?>{};
        final rawUrl = spec['url']?.toString() ?? '';
        final method = (spec['method']?.toString() ?? 'GET').toUpperCase();
        final body = spec['body']?.toString();
        final timeoutMs = LegadoRuleEvaluator._tryParseInt(spec['timeoutMs']);
        final ignoreHttpErrors = spec['ignoreHttpErrors'] == true;
        final followRedirects = spec['followRedirects'] != false;
        final rawHeaders = spec['headers'];
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: method,
          data: body,
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          timeout: timeoutMs != null && timeoutMs > 0
              ? Duration(milliseconds: timeoutMs.clamp(1000, 15000))
              : null,
          followRedirects: followRedirects,
          ignoreHttpErrors: ignoreHttpErrors,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return LegadoRuleEvaluator._buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpHead': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': <String, String>{},
            'cookies': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'HEAD',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          ignoreHttpErrors: true,
          cancelToken: ctx.cancelToken,
        );
        return LegadoRuleEvaluator._buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpGetStrResponse': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': <String, String>{},
            'cookies': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = rawUrl.trim().isEmpty
            ? ctx.activeBaseUrl
            : SourceHttpClient.resolveUrl(rawUrl, ctx.activeBaseUrl);
        final resp = await client.request(
          resolved,
          method: 'GET',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return LegadoRuleEvaluator._buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoAjax': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) return '';
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final req = LegadoRuleEvaluator.parseUrlSpec(
          rawUrl,
          baseUrl: ctx.activeBaseUrl,
          defaultHeaders: bookSource?.headers ?? const <String, String>{},
          defaultCharset: bookSource?.charset,
        );
        if (req.webView) {
          throw UnsupportedLegadoRuleFailure(
            message: 'Legado java.ajax target requires webView: true',
            feature: 'webView',
            sourceId: evaluator.sourceId,
          );
        }
        final resp = await client.request(
          req.url,
          method: req.method,
          data: req.body,
          headers: req.headers,
          charsetOverride: req.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return resp.body;
      },
      'legadoAjaxAll': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        final rawList = args.isNotEmpty && args[0] is List
            ? args[0] as List
            : const <Object?>[];
        if (rawList.isEmpty) return const <Map<String, Object?>>[];
        if (rawList.length > LegadoRuleEvaluator.maxAjaxAllBatchSize) {
          throw UnsupportedLegadoRuleFailure(
            message:
                'Legado java.ajaxAll batch size ${rawList.length} exceeds the '
                'limit of ${LegadoRuleEvaluator.maxAjaxAllBatchSize}',
            feature: 'ajaxAll',
            sourceId: evaluator.sourceId,
          );
        }
        if (client == null) {
          return List<Map<String, Object?>>.generate(
            rawList.length,
            (_) => <String, Object?>{
              'body': '',
              'status': 0,
              'url': '',
              'headers': <String, String>{},
            },
          );
        }
        final results = List<Map<String, Object?>?>.filled(
          rawList.length,
          null,
        );
        var nextIdx = 0;
        const maxConcurrency = 4;
        final workerCount = rawList.length < maxConcurrency
            ? rawList.length
            : maxConcurrency;

        Future<void> runWorker() async {
          while (true) {
            ctx.cancelToken?.throwIfCancelled();
            final idx = nextIdx++;
            if (idx >= rawList.length) return;
            final rawUrl = rawList[idx]?.toString() ?? '';
            final req = LegadoRuleEvaluator.parseUrlSpec(
              rawUrl,
              baseUrl: ctx.activeBaseUrl,
              defaultHeaders: bookSource?.headers ?? const <String, String>{},
              defaultCharset: bookSource?.charset,
            );
            if (req.webView) {
              throw UnsupportedLegadoRuleFailure(
                message: 'Legado java.ajaxAll target requires webView: true',
                feature: 'webView',
                sourceId: evaluator.sourceId,
              );
            }
            final resp = await client.request(
              req.url,
              method: req.method,
              data: req.body,
              headers: req.headers,
              charsetOverride: req.charset,
              rateLimitMs: bookSource?.rateLimitMs ?? 0,
              useCookieJar: bookSource?.enabledCookieJar ?? true,
              cancelToken: ctx.cancelToken,
            );
            results[idx] = LegadoRuleEvaluator._buildJsHttpResponseMap(
              resp,
              requestedUrl: req.url,
            );
          }
        }

        await Future.wait(
          List<Future<void>>.generate(workerCount, (_) => runWorker()),
        );
        return results
            .whereType<Map<String, Object?>>()
            .toList(growable: false);
      },
      'legadoHttpGet': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'status': 0,
            'url': '',
            'headers': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'GET',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return LegadoRuleEvaluator._buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpPost': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'status': 0,
            'url': '',
            'headers': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final body = args.length > 1 ? args[1]?.toString() : null;
        final rawHeaders = args.length > 2 ? args[2] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'POST',
          data: body,
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return LegadoRuleEvaluator._buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
    };

    final created = QjsSandboxRuntime(
      sourceId: evaluator.sourceId,
      memoryLimitBytes: evaluator.memoryLimitBytes,
      syncHostFunctions: syncHost,
      asyncHostFunctions: asyncHost,
    );
    runtime = created;
    return created;
  }

  void _resetPreludeTracking() {
    _staticInstalledGen = -1;
    _rhinoInstalledGen = -1;
    _cryptoJsInstalledGen = -1;
    _loadedJsLib = null;
    _loadedJsLibGen = -1;
  }

  Future<String> runSnippet(
    String jsCode, {
    required String result,
    String? src,
    List<String>? elementBlocks,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) async {
    _activeCalls++;
    while (_evalLock != null) {
      await _evalLock;
    }
    final lockCompleter = Completer<void>();
    _evalLock = lockCompleter.future;

    final jsoupBridge = LegadoJsoupBridge();
    final bookSource = evaluator.source;
    final rawSourceKey = bookSource?.bookSourceUrl ?? baseUrl;
    final activeBaseUrl =
        SourceHttpClient.tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl;
    final resolvedGroups =
        regexGroups ?? LegadoSelectorEngine.decodeRegexMatch(result);
    final effectiveResult = (resolvedGroups != null && resolvedGroups.isNotEmpty)
        ? resolvedGroups[0]
        : result;
    final effectiveSrc = src ?? effectiveResult;

    final ctx = _LegadoJsEvalContext(
      session: session,
      jsoupHandlers: jsoupBridge.buildSyncHostFunctions(),
      rawSourceKey: rawSourceKey,
      activeBaseUrl: activeBaseUrl,
      currentContent: effectiveResult,
      cancelToken: cancelToken,
    );
    _activeCtx = ctx;

    try {
      cancelToken?.throwIfCancelled();

      final asyncRewrite = LegadoRuleEvaluator._asyncRewriteCache.getOrPut(
        (jsCode, _parsedJsLib.sanitizedJsLib),
        () => LegadoJsAsyncRewriter.rewrite(
          body: jsCode,
          jsLib: _parsedJsLib.sanitizedJsLib,
        ),
      );
      final prepared = asyncRewrite.body;
      final jsLibSource = asyncRewrite.jsLib;
      final hasInlineCryptoJs =
          LegadoCryptoJsShim.definesInlineCryptoJs(jsCode) ||
          LegadoCryptoJsShim.definesInlineCryptoJs(jsLibSource);
      final needsCryptoJs =
          !hasInlineCryptoJs &&
          (_parsedJsLib.requestsCryptoJs ||
              LegadoRuleEvaluator._cryptoJsWordRegex.hasMatch(jsCode) ||
              LegadoRuleEvaluator._cryptoJsWordRegex.hasMatch(jsLibSource));
      final needsRhino =
          LegadoRhinoCompatPrelude.needsPrelude(jsCode) ||
          LegadoRhinoCompatPrelude.needsPrelude(jsLibSource);

      final rt = _obtainRuntime();
      if (_loadedJsLibGen == rt.runtimeGeneration &&
          _loadedJsLib != null &&
          _loadedJsLib != jsLibSource) {
        rt.resetRuntime();
        _resetPreludeTracking();
      }
      if (!rt.isRuntimeActive || _staticInstalledGen != rt.runtimeGeneration) {
        _resetPreludeTracking();
      }

      final cfg = <String, Object?>{
        'ruleUrl': session.ruleUrl.isNotEmpty
            ? session.ruleUrl
            : ctx.activeBaseUrl,
        'key': keyword ?? session.searchKeyword,
        'webViewUA': SourceHttpClient.defaultUserAgent,
        'rawSourceKey': rawSourceKey,
        'bookSourceName': bookSource?.bookSourceName ?? '',
        'bookSourceType': bookSource?.bookSourceType ?? 0,
        'bookSourceComment': bookSource?.bookSourceComment ?? '',
        'variableComment': bookSource?.variableComment ?? '',
        'rawHeader': bookSource?.rawHeader ?? '',
        'loginUrl': bookSource?.loginUrl ?? '',
        'headers': bookSource?.headers ?? const <String, String>{},
        'chapterTitle': session.chapterTitle,
        'chapterIndex': session.chapterIndex,
        'chapterUrl': session.chapterUrl,
        'totalChapterNum': session.totalChapterNum,
        'clearCryptoJs': false,
      };

      final baseBindings = <String, Object?>{
        'result': effectiveResult,
        'src': effectiveSrc,
        'baseUrl': ctx.activeBaseUrl,
        'key': keyword ?? session.searchKeyword,
        'page': page ?? 1,
        'title': session.chapterTitle,
        'chapter': <String, Object?>{
          'title': session.chapterTitle,
          'url': session.chapterUrl,
          'index': session.chapterIndex,
        },
        '__legadoResultBlocks': ?elementBlocks,
        if (resolvedGroups != null)
          for (var idx = 0; idx < resolvedGroups.length; idx++)
            '\$$idx': resolvedGroups[idx],
      };
      final transientKeys = <String>[
        ...baseBindings.keys,
        '__pureReadCfg',
        '__pureReadTransientKeys',
      ];
      cfg['keepKeys'] = transientKeys;

      final gen = rt.runtimeGeneration;
      final needStatic = _staticInstalledGen != gen;
      final needRhino = needsRhino && _rhinoInstalledGen != gen;
      final needCrypto =
          needsCryptoJs && !hasInlineCryptoJs && _cryptoJsInstalledGen != gen;
      final needJsLib =
          jsLibSource.isNotEmpty &&
          (_loadedJsLibGen != gen || _loadedJsLib != jsLibSource);

      if (needStatic || needRhino || needCrypto || needJsLib) {
        final bootBuf = StringBuffer();
        if (needStatic) {
          bootBuf.writeln(_staticPreludeScript);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needRhino || needCrypto || needJsLib) {
          bootBuf.writeln('__pureReadPrepareEval(__pureReadCfg);');
        }
        if (needRhino) {
          bootBuf.writeln(LegadoRhinoCompatPrelude.jsPrelude);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needCrypto) {
          bootBuf.writeln(LegadoCryptoJsShim.jsPrelude);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needJsLib) {
          bootBuf.writeln(jsLibSource);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        final bootCfg = Map<String, Object?>.of(cfg)
          ..['clearCryptoJs'] = needCrypto;
        final bootBindings = <String, Object?>{
          ...baseBindings,
          '__pureReadTransientKeys': transientKeys,
          '__pureReadCfg': bootCfg,
        };
        try {
          final bootRes = await rt.evaluate(
            bootBuf.toString(),
            bindings: bootBindings,
            timeout: evaluator.jsTimeout,
            cancelToken: cancelToken,
          );
          session.logs.addAll(bootRes.logs);
          final activeGen = rt.runtimeGeneration;
          if (needStatic) _staticInstalledGen = activeGen;
          if (needRhino) _rhinoInstalledGen = activeGen;
          if (needCrypto) _cryptoJsInstalledGen = activeGen;
          if (needJsLib) {
            _loadedJsLib = jsLibSource;
            _loadedJsLibGen = activeGen;
          } else if (jsLibSource.isEmpty && _loadedJsLibGen != activeGen) {
            _loadedJsLib = '';
            _loadedJsLibGen = activeGen;
          }
        } catch (_) {
          rt.resetRuntime();
          _resetPreludeTracking();
          rethrow;
        }
      }

      final clearCryptoJs =
          hasInlineCryptoJs && _cryptoJsInstalledGen == rt.runtimeGeneration;
      cfg['clearCryptoJs'] = clearCryptoJs;
      if (clearCryptoJs) {
        _cryptoJsInstalledGen = -1;
      }

      final evalBindings = <String, Object?>{
        ...baseBindings,
        '__pureReadCfg': cfg,
      };
      final driver = asyncRewrite.isAsync
          ? '__pureReadPrepareEval(__pureReadCfg);\n$prepared'
          : '__pureReadPrepareEval(__pureReadCfg);\n{\n$prepared\n}';

      final res = await rt.evaluate(
        driver,
        bindings: evalBindings,
        timeout: evaluator.jsTimeout,
        cancelToken: cancelToken,
      );
      if (!rt.isRuntimeActive || _staticInstalledGen != rt.runtimeGeneration) {
        _resetPreludeTracking();
      }
      session.logs.addAll(res.logs);
      final rawOut = res.value.trim();
      if (rawOut.startsWith('{"__pureReadOuterHtml":')) {
        try {
          final decoded = jsonDecode(rawOut);
          if (decoded is Map && decoded.containsKey('__pureReadOuterHtml')) {
            return (decoded['__pureReadOuterHtml']?.toString() ?? '').trim();
          }
        } catch (_) {}
      }
      return rawOut;
    } finally {
      _activeCtx = null;
      jsoupBridge.dispose();
      if (identical(_evalLock, lockCompleter.future)) {
        _evalLock = null;
      }
      lockCompleter.complete();
      _activeCalls--;
      if (_activeCalls == 0 && _disposed) {
        await _disposeRuntimeNow();
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    if (_activeCalls > 0) {
      final completer = _disposeCompleter ??= Completer<void>();
      await completer.future;
      return;
    }
    await _disposeRuntimeNow();
  }

  Future<void> _disposeRuntimeNow() async {
    final rt = runtime;
    runtime = null;
    _resetPreludeTracking();
    if (rt != null) {
      await rt.dispose();
    }
    final completer = _disposeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _disposeCompleter = null;
  }
}
