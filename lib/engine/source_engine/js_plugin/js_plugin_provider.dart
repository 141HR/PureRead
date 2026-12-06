import 'dart:async';
import 'dart:convert';

import '../../../domain/domain.dart';
import '../../../shared/network/url_utils.dart';
import '../disposable_book_provider.dart';
import '../js_runtime_helpers.dart';
import '../legado_compat/legado_explore_parser.dart';
import '../parsing/legado_selector_engine.dart';

/// Executes a JavaScript book-source plugin (`search`, `detail`, `toc`,
/// `content`, and optional `exploreCategories` / `explore`) inside a reusable
/// scoped [JsRuntime].
class JsPluginProvider
    implements ExplorableBookProvider, DisposableBookProvider {
  @override
  final String providerId;

  final String sourceName;
  final String baseUrl;
  final String pluginScript;
  final SourceHttpGateway httpClient;
  final JsRuntimeFactory? jsRuntimeFactory;
  final int rateLimitMs;
  final Duration scriptTimeout;
  final int memoryLimitBytes;
  final bool _supportsExplore;

  JsRuntime? _runtime;
  int _loadedGeneration = -1;
  Future<void>? _evalLock;
  _JsPluginCallContext? _activeCall;
  int _activeCalls = 0;
  bool _disposed = false;
  Completer<void>? _disposeCompleter;

  /// Whether [dispose] has been called on this provider.
  bool get isDisposed => _disposed;

  /// Whether a live QuickJS runtime is currently retained by this provider.
  bool get hasActiveJsRuntime => _runtime != null && isJsRuntimeActive(_runtime!);

  /// Generation counter of the underlying [ManagedJsRuntime], or `-1` if none
  /// has been initialized yet or the runtime does not expose generations.
  int get jsRuntimeGeneration =>
      _runtime is ManagedJsRuntime ? (_runtime! as ManagedJsRuntime).runtimeGeneration : -1;

  /// Disposes the retained [JsRuntime], deferring teardown cleanly until
  /// any in-flight plugin call completes.
  @override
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
    final rt = _runtime;
    _runtime = null;
    _loadedGeneration = -1;
    if (rt != null) {
      await rt.dispose();
    }
    final completer = _disposeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _disposeCompleter = null;
  }

  @override
  ProviderType get type => ProviderType.jsPlugin;

  @override
  ProviderCapabilities get capabilities => ProviderCapabilities(
    isLocal: false,
    supportsSearch: true,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
    supportsExplore: _supportsExplore,
  );

  JsPluginProvider({
    required this.providerId,
    required this.sourceName,
    required this.baseUrl,
    required this.pluginScript,
    required this.httpClient,
    this.jsRuntimeFactory,
    this.rateLimitMs = 500,
    this.scriptTimeout = const Duration(seconds: 5),
    this.memoryLimitBytes = kDefaultJsMemoryLimitBytes,
  }) : _supportsExplore = _detectExploreSupport(pluginScript);

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    final res = await _invokePluginMethod(
      step: 'search',
      methodName: 'search',
      args: <Object?>[keyword, page],
      cancelToken: cancelToken,
    );
    return _parseBookSearchItemsResult(res, step: 'search');
  }

  @override
  Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  getExploreCategories({CancellationToken? cancelToken}) async {
    final res = await _invokePluginMethod(
      step: 'explore_categories',
      methodName: 'exploreCategories',
      args: const <Object?>[],
      cancelToken: cancelToken,
    );

    final categories = _decodeExploreCategories(res.value);
    return (
      categories: categories,
      trace: SourceDebugTrace(
        step: res.trace.step,
        elapsedMs: res.trace.elapsedMs,
        httpStatus: res.trace.httpStatus,
        requestUrl: res.trace.requestUrl,
        matchedPreview: categories.isEmpty
            ? '0 categories'
            : '${categories.length} categories (first: ${categories.first.title})',
        logs: res.trace.logs,
      ),
    );
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> explore(
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (category.url.trim().isEmpty) {
      throw SourceParseFailure(
        message:
            'ExploreCategory "${category.title}" has empty url (group headers cannot be explored directly)',
        sourceId: providerId,
        step: 'explore',
      );
    }

    final res = await _invokePluginMethod(
      step: 'explore',
      methodName: 'explore',
      args: <Object?>[category.url, page, category.title],
      cancelToken: cancelToken,
    );
    return _parseBookSearchItemsResult(res, step: 'explore');
  }

  ({List<BookSearchItem> items, SourceDebugTrace trace})
  _parseBookSearchItemsResult(
    ({String value, SourceDebugTrace trace}) res, {
    required String step,
  }) {
    final rawList = _decodeJsonList(res.value, step: step);
    final items = rawList
        .map((raw) {
          final map = _asStringMap(raw, step: step);
          final bookUrl = _resolveUrl(
            _readRequiredString(map, 'bookUrl', step),
          );
          return BookSearchItem(
            sourceId: providerId,
            providerType: type,
            bookUrl: bookUrl,
            title: _readRequiredString(map, 'title', step),
            author: (map['author'] ?? '').toString().trim(),
            coverUrl: _nullableResolvedUrl(map['coverUrl']?.toString()),
            intro: (map['intro'] ?? '').toString().trim(),
            latestChapterTitle: (map['latestChapterTitle'] ?? '')
                .toString()
                .trim(),
            kind: _nullableTrimmed(map['kind']?.toString()),
          );
        })
        .toList(growable: false);

    return (
      items: items,
      trace: SourceDebugTrace(
        step: res.trace.step,
        elapsedMs: res.trace.elapsedMs,
        httpStatus: res.trace.httpStatus,
        requestUrl: res.trace.requestUrl,
        matchedPreview: items.isEmpty
            ? '0 items'
            : '${items.length} items (first: ${items.first.title})',
        logs: res.trace.logs,
      ),
    );
  }

  List<ExploreCategory> _decodeExploreCategories(String rawValue) {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) return const <ExploreCategory>[];

    if (trimmed.startsWith('[')) {
      final rawList = _decodeJsonList(trimmed, step: 'explore_categories');
      if (rawList.every((item) => item is String)) {
        return LegadoExploreParser.parse(
          rawList.map((e) => e.toString()).join('\n'),
        );
      }
      final categories = <ExploreCategory>[];
      String? currentGroup;
      for (final raw in rawList) {
        final map = _asStringMap(raw, step: 'explore_categories');
        final title = _readRequiredString(map, 'title', 'explore_categories');
        final url = (map['url']?.toString() ?? '').trim();
        final explicitGroup = _nullableTrimmed(map['group']?.toString());
        final flex = LegadoExploreParser.extractFlexBasisPercent(map);
        if (url.isEmpty) {
          currentGroup = title;
          categories.add(
            ExploreCategory(
              title: title,
              url: '',
              group: explicitGroup,
              layoutFlexBasisPercent: flex,
            ),
          );
        } else {
          categories.add(
            ExploreCategory(
              title: title,
              url: url,
              group: explicitGroup ?? currentGroup,
              layoutFlexBasisPercent: flex,
            ),
          );
        }
      }
      return List<ExploreCategory>.unmodifiable(categories);
    }

    if (trimmed.startsWith('{')) {
      throw SourceParseFailure(
        message:
            'Expected JSON array or explore string from explore_categories, got object',
        sourceId: providerId,
        step: 'explore_categories',
      );
    }

    return LegadoExploreParser.parse(rawValue);
  }

  static final RegExp _exploreFunctionDeclPattern = RegExp(
    r'\b(?:async\s+)?function\s+(?:exploreCategories|explore)\s*\(',
  );
  static final RegExp _exploreVarAssignPattern = RegExp(
    r'\b(?:const|let|var)\s+(?:exploreCategories|explore)\s*=',
  );
  static final RegExp _exploreExportAssignPattern = RegExp(
    r'\b(?:exports|module\.exports|globalThis(?:\.plugin)?)\s*\.\s*(?:exploreCategories|explore)\s*=',
  );
  static final RegExp _exploreObjectMethodPattern = RegExp(
    r'(?:^|[{,;\s])(?:async\s+)?(?:exploreCategories|explore)\s*\([^)]*\)\s*\{',
  );
  static final RegExp _exploreObjectPropPattern = RegExp(
    r'''(?:^|[{,;\s])(?:["']?)(?:exploreCategories|explore)(?:["']?)\s*:\s*(?:async\b|function\b|\(|(?!(?:true|false|null|undefined)\b)[A-Za-z_$][\w$]*(?:\s*=>|\s*[,}\n]))''',
  );

  static bool _detectExploreSupport(String script) {
    final stripped = _stripJsComments(script);
    return _exploreFunctionDeclPattern.hasMatch(stripped) ||
        _exploreVarAssignPattern.hasMatch(stripped) ||
        _exploreExportAssignPattern.hasMatch(stripped) ||
        _exploreObjectMethodPattern.hasMatch(stripped) ||
        _exploreObjectPropPattern.hasMatch(stripped);
  }

  static String _stripJsComments(String script) {
    final out = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var inTemplate = false;

    for (var i = 0; i < script.length; i++) {
      final ch = script[i];
      if (inSingle || inDouble || inTemplate) {
        out.write(ch);
        if (ch == r'\' && i + 1 < script.length) {
          i++;
          out.write(script[i]);
        } else if (inSingle && ch == "'") {
          inSingle = false;
        } else if (inDouble && ch == '"') {
          inDouble = false;
        } else if (inTemplate && ch == '`') {
          inTemplate = false;
        }
        continue;
      }

      if (ch == '/' && i + 1 < script.length) {
        final next = script[i + 1];
        if (next == '/') {
          i += 2;
          while (i < script.length && script[i] != '\n') {
            i++;
          }
          out.write('\n');
          continue;
        }
        if (next == '*') {
          i += 2;
          while (i + 1 < script.length &&
              !(script[i] == '*' && script[i + 1] == '/')) {
            if (script[i] == '\n') out.write('\n');
            i++;
          }
          i++;
          continue;
        }
      }

      if (ch == "'") {
        inSingle = true;
      } else if (ch == '"') {
        inDouble = true;
      } else if (ch == '`') {
        inTemplate = true;
      }
      out.write(ch);
    }
    return out.toString();
  }

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    final resolvedBookUrl = _resolveUrl(bookUrl);
    final res = await _invokePluginMethod(
      step: 'detail',
      methodName: 'detail',
      args: <Object?>[resolvedBookUrl],
      cancelToken: cancelToken,
    );

    final map = _decodeJsonMap(res.value, step: 'detail');
    final rawTocUrl = map['tocUrl']?.toString().trim() ?? '';
    final tocUrl = _resolveUrl(
      rawTocUrl.isNotEmpty ? rawTocUrl : resolvedBookUrl,
    );
    final detail = BookDetail(
      sourceId: providerId,
      providerType: type,
      bookUrl: resolvedBookUrl,
      tocUrl: tocUrl,
      title: _readRequiredString(map, 'title', 'detail'),
      author: (map['author'] ?? '').toString().trim(),
      coverUrl: _nullableResolvedUrl(map['coverUrl']?.toString()),
      intro: (map['intro'] ?? '').toString().trim(),
      latestChapterTitle: (map['latestChapterTitle'] ?? '').toString().trim(),
      kind: _nullableTrimmed(map['kind']?.toString()),
      wordCount: int.tryParse(map['wordCount']?.toString() ?? ''),
    );

    return (
      detail: detail,
      trace: SourceDebugTrace(
        step: res.trace.step,
        elapsedMs: res.trace.elapsedMs,
        httpStatus: res.trace.httpStatus,
        requestUrl: res.trace.requestUrl,
        matchedPreview: '${detail.title} / ${detail.author}',
        logs: res.trace.logs,
      ),
    );
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    final resolvedTocUrl = _resolveUrl(tocUrl);
    final res = await _invokePluginMethod(
      step: 'toc',
      methodName: 'toc',
      args: <Object?>[resolvedTocUrl],
      cancelToken: cancelToken,
    );

    final rawList = _decodeJsonList(res.value, step: 'toc');
    final now = DateTime.now().toUtc();
    final chapters = <ChapterMeta>[];
    for (var i = 0; i < rawList.length; i++) {
      final map = _asStringMap(rawList[i], step: 'toc');
      final chapterUrl = _resolveUrl(_readRequiredString(map, 'url', 'toc'));
      chapters.add(
        ChapterMeta(
          bookId: resolvedTocUrl,
          chapterIndex: i,
          title: _readRequiredString(map, 'title', 'toc'),
          url: chapterUrl,
          updatedAt: now,
        ),
      );
    }

    return (
      chapters: chapters,
      trace: SourceDebugTrace(
        step: res.trace.step,
        elapsedMs: res.trace.elapsedMs,
        httpStatus: res.trace.httpStatus,
        requestUrl: res.trace.requestUrl,
        matchedPreview: chapters.isEmpty
            ? '0 chapters'
            : '${chapters.length} chapters (first: ${chapters.first.title})',
        logs: res.trace.logs,
      ),
    );
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    final chapterUrl = chapter.url;
    if (chapterUrl == null || chapterUrl.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'ChapterMeta.url is empty for chapter ${chapter.title}',
        sourceId: providerId,
        step: 'content',
      );
    }
    final resolvedUrl = _resolveUrl(chapterUrl);
    final res = await _invokePluginMethod(
      step: 'content',
      methodName: 'content',
      args: <Object?>[resolvedUrl],
      cancelToken: cancelToken,
    );

    String rawText;
    var title = chapter.title;
    final trimmed = res.value.trim();
    if (trimmed.startsWith('{')) {
      final map = _decodeJsonMap(trimmed, step: 'content');
      rawText = (map['text'] ?? map['content'] ?? '').toString();
      final overrideTitle = map['title']?.toString().trim() ?? '';
      if (overrideTitle.isNotEmpty) {
        title = overrideTitle;
      }
    } else {
      rawText = res.value;
    }

    if (rawText.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'JS plugin returned empty chapter text',
        sourceId: providerId,
        step: 'content',
      );
    }

    final content = ChapterContent(
      chapterIndex: chapter.chapterIndex,
      title: title,
      rawText: rawText,
      sourceUrl: resolvedUrl,
      fetchedAt: DateTime.now().toUtc(),
    );

    return (
      content: content,
      trace: SourceDebugTrace(
        step: res.trace.step,
        elapsedMs: res.trace.elapsedMs,
        httpStatus: res.trace.httpStatus,
        requestUrl: res.trace.requestUrl,
        matchedPreview: rawText.length > 60
            ? '${rawText.substring(0, 60)}...'
            : rawText,
        logs: res.trace.logs,
      ),
    );
  }

  static const String _invokeMethodDriverScript = '''
(() => {
  const fn = globalThis.__pureReadResolveMethod
    ? globalThis.__pureReadResolveMethod(__pureReadMethodName)
    : null;
  if (!fn) {
    throw new Error('Missing plugin method: ' + __pureReadMethodName);
  }
  return fn(...__pureReadArgs);
})();
''';

  JsRuntime _obtainRuntime() {
    final existing = _runtime;
    if (existing != null) return existing;
    final created = createJsRuntimeFromFactory(
      jsRuntimeFactory,
      sourceId: providerId,
      memoryLimitBytes: memoryLimitBytes,
      syncHostFunctions: <String, JsHostSyncCallback>{
        'cssSelect': (callArgs) {
          final html =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final rule =
              callArgs.length > 1 ? (callArgs[1]?.toString() ?? '') : '';
          return LegadoSelectorEngine.selectValues(html, rule);
        },
        'cssSelectOne': (callArgs) {
          final html =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final rule =
              callArgs.length > 1 ? (callArgs[1]?.toString() ?? '') : '';
          return LegadoSelectorEngine.selectOne(html, rule);
        },
        'cssElements': (callArgs) {
          final html =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final selector =
              callArgs.length > 1 ? (callArgs[1]?.toString() ?? '') : '';
          return LegadoSelectorEngine.selectElements(html, selector);
        },
        'xpath': (callArgs) {
          final html =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final expr =
              callArgs.length > 1 ? (callArgs[1]?.toString() ?? '') : '';
          return LegadoSelectorEngine.selectXPath(html, expr);
        },
        'jsonPath': (callArgs) {
          final jsonText =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final expr =
              callArgs.length > 1 ? (callArgs[1]?.toString() ?? '') : '';
          return LegadoSelectorEngine.selectJsonPath(jsonText, expr);
        },
      },
      asyncHostFunctions: <String, JsHostAsyncCallback>{
        'httpGet': (callArgs) async {
          final call = _activeCall;
          final rawUrl =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final url = _resolveUrl(rawUrl);
          final headers = _toStringHeaderMap(
            callArgs.length > 1 ? callArgs[1] : null,
          );
          final charset = callArgs.length > 2 ? callArgs[2]?.toString() : null;
          try {
            final resp = await httpClient.request(
              url,
              method: 'GET',
              headers: headers,
              charsetOverride: charset,
              rateLimitMs: rateLimitMs,
              cancelToken: call?.cancelToken,
            );
            if (call != null) {
              call.lastStatus = resp.statusCode;
              call.lastUrl = resp.finalUrl;
            }
            return <String, Object?>{
              'status': resp.statusCode,
              'url': resp.finalUrl,
              'charset': resp.detectedCharset,
              'headers': resp.headers,
              'body': resp.body,
            };
          } on AppFailure catch (e) {
            if (call != null) {
              call.hostFailure = e;
            }
            rethrow;
          }
        },
        'httpPost': (callArgs) async {
          final call = _activeCall;
          final rawUrl =
              callArgs.isNotEmpty ? (callArgs[0]?.toString() ?? '') : '';
          final url = _resolveUrl(rawUrl);
          final body = callArgs.length > 1 ? callArgs[1] : null;
          final headers = _toStringHeaderMap(
            callArgs.length > 2 ? callArgs[2] : null,
          );
          final charset = callArgs.length > 3 ? callArgs[3]?.toString() : null;
          try {
            final resp = await httpClient.request(
              url,
              method: 'POST',
              data: body,
              headers: headers,
              charsetOverride: charset,
              rateLimitMs: rateLimitMs,
              cancelToken: call?.cancelToken,
            );
            if (call != null) {
              call.lastStatus = resp.statusCode;
              call.lastUrl = resp.finalUrl;
            }
            return <String, Object?>{
              'status': resp.statusCode,
              'url': resp.finalUrl,
              'charset': resp.detectedCharset,
              'headers': resp.headers,
              'body': resp.body,
            };
          } on AppFailure catch (e) {
            if (call != null) {
              call.hostFailure = e;
            }
            rethrow;
          }
        },
      },
    );
    _runtime = created;
    _loadedGeneration = -1;
    return created;
  }

  String _buildBootstrapScript() => '''
var module = globalThis.module || { exports: {} };
var exports = module.exports;
globalThis.module = module;
globalThis.exports = exports;
$pluginScript
;(() => {
  const lexicalFns = {
    search: typeof search === 'function' ? search : null,
    detail: typeof detail === 'function' ? detail : null,
    toc: typeof toc === 'function' ? toc : null,
    content: typeof content === 'function' ? content : null,
    exploreCategories:
        typeof exploreCategories === 'function' ? exploreCategories : null,
    explore: typeof explore === 'function' ? explore : null,
  };
  globalThis.__pureReadResolveMethod = function(name) {
    if (Object.prototype.hasOwnProperty.call(lexicalFns, name) &&
        typeof lexicalFns[name] === 'function') {
      return lexicalFns[name];
    }
    if (typeof globalThis[name] === 'function') {
      return globalThis[name];
    }
    if (globalThis.plugin && typeof globalThis.plugin[name] === 'function') {
      return globalThis.plugin[name];
    }
    const exp = globalThis.module && globalThis.module.exports;
    if (exp && typeof exp[name] === 'function') {
      return exp[name];
    }
    return null;
  };
})();
''';

  Future<({String value, SourceDebugTrace trace})> _invokePluginMethod({
    required String step,
    required String methodName,
    required List<Object?> args,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (_disposed) {
      throw JsExecutionFailure(
        message: 'JS plugin provider "$providerId" has been disposed ($step)',
        sourceId: providerId,
      );
    }

    _activeCalls++;
    while (_evalLock != null) {
      await _evalLock;
    }
    final lockCompleter = Completer<void>();
    _evalLock = lockCompleter.future;

    final sw = Stopwatch()..start();
    final callContext = _JsPluginCallContext(cancelToken: cancelToken);
    _activeCall = callContext;

    try {
      cancelToken?.throwIfCancelled();
      if (_disposed) {
        throw JsExecutionFailure(
          message: 'JS plugin provider "$providerId" has been disposed ($step)',
          sourceId: providerId,
        );
      }

      final runtime = _obtainRuntime();
      final resolvedBaseUrl = tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl;

      final combinedLogs = <String>[];
      if (_loadedGeneration != jsRuntimeGenerationOf(runtime) || !isJsRuntimeActive(runtime)) {
        final bootstrapResult = await runtime.evaluate(
          _buildBootstrapScript(),
          bindings: <String, Object?>{'baseUrl': resolvedBaseUrl, 'sourceName': sourceName},
          timeout: scriptTimeout,
          cancelToken: cancelToken,
        );
        combinedLogs.addAll(bootstrapResult.logs);
        _loadedGeneration = jsRuntimeGenerationOf(runtime);
      }

      final result = await runtime.evaluate(
        _invokeMethodDriverScript,
        bindings: <String, Object?>{
          'baseUrl': resolvedBaseUrl,
          'sourceName': sourceName,
          '__pureReadMethodName': methodName,
          '__pureReadArgs': args,
        },
        timeout: scriptTimeout,
        cancelToken: cancelToken,
      );
      combinedLogs.addAll(result.logs);
      sw.stop();
      return (
        value: result.value,
        trace: SourceDebugTrace(
          step: step,
          elapsedMs: sw.elapsedMilliseconds,
          httpStatus: callContext.lastStatus,
          requestUrl: callContext.lastUrl,
          logs: combinedLogs,
        ),
      );
    } on AppFailure {
      if (callContext.hostFailure != null) {
        throw callContext.hostFailure!;
      }
      final rt = _runtime;
      if (rt != null && (!isJsRuntimeActive(rt) || _loadedGeneration != jsRuntimeGenerationOf(rt))) {
        _loadedGeneration = -1;
      } else if (_loadedGeneration == -1) {
        resetOrDisposeJsRuntime(_runtime, () => _runtime = null);
      }
      rethrow;
    } catch (_) {
      _loadedGeneration = -1;
      resetOrDisposeJsRuntime(_runtime, () => _runtime = null);
      rethrow;
    } finally {
      _activeCall = null;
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

  String _resolveUrl(String url) => resolveHttpUrl(url, baseUrl);

  String? _nullableResolvedUrl(String? url) {
    if (url == null || url.trim().isEmpty) return null;
    return _resolveUrl(url);
  }

  static String? _nullableTrimmed(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  static Map<String, String>? _toStringHeaderMap(Object? raw) {
    if (raw is! Map) return null;
    return raw.map((k, v) => MapEntry(k.toString(), v.toString()));
  }

  List<dynamic> _decodeJsonList(String raw, {required String step}) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List<dynamic>) return decoded;
      throw SourceParseFailure(
        message: 'Expected JSON array from $step, got ${decoded.runtimeType}',
        sourceId: providerId,
        step: step,
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Invalid JSON returned by JS plugin $step: ${e.message}',
        sourceId: providerId,
        step: step,
        cause: e,
        stackTrace: st,
      );
    }
  }

  Map<String, dynamic> _decodeJsonMap(String raw, {required String step}) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
      throw SourceParseFailure(
        message: 'Expected JSON object from $step, got ${decoded.runtimeType}',
        sourceId: providerId,
        step: step,
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Invalid JSON returned by JS plugin $step: ${e.message}',
        sourceId: providerId,
        step: step,
        cause: e,
        stackTrace: st,
      );
    }
  }

  Map<String, dynamic> _asStringMap(dynamic value, {required String step}) {
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    throw SourceParseFailure(
      message: 'Expected object item in $step list, got ${value.runtimeType}',
      sourceId: providerId,
      step: step,
    );
  }

  String _readRequiredString(
    Map<String, dynamic> map,
    String key,
    String step,
  ) {
    final val = map[key]?.toString().trim() ?? '';
    if (val.isEmpty) {
      throw SourceParseFailure(
        message: 'Missing required field "$key" in $step result',
        sourceId: providerId,
        step: step,
        rule: key,
      );
    }
    return val;
  }
}

class _JsPluginCallContext {
  final CancellationToken? cancelToken;
  int? lastStatus;
  String? lastUrl;
  AppFailure? hostFailure;

  _JsPluginCallContext({required this.cancelToken});
}
