import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/reader/chapter_preload_scheduler.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/source_engine/js_plugin/js_plugin_provider.dart';
import 'package:pureread/engine/source_engine/legado_compat/legado_compat_provider.dart';
import 'package:pureread/engine/source_engine/legado_compat/legado_rule_evaluator.dart';
import 'package:pureread/engine/source_engine/legado_compat/legado_source.dart';
import 'package:pureread/engine/source_engine/parsing/jsoup_css_selector.dart';
import 'package:pureread/engine/source_engine/parsing/legado_selector_engine.dart';
import 'package:pureread/engine/source_engine/source_registry.dart';
import 'package:pureread/infrastructure/js/qjs_sandbox_runtime.dart';
import 'package:pureread/infrastructure/network/source_http_client.dart';

class _RoutingMockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _RoutingMockAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

class _InMemoryBookRepository implements BookRepository {
  final Map<String, int> cachedMarks = <String, int>{};

  @override
  Future<void> markChapterCached(
    String bookId,
    int chapterIndex,
    String cacheKey, {
    int? wordCount,
  }) async {
    cachedMarks['$bookId:$chapterIndex'] = wordCount ?? 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InMemoryCacheGateway implements ChapterCacheGateway {
  final Map<String, String> _cache = <String, String>{};

  @override
  String buildCacheKey(String bookId, int chapterIndex) =>
      '$bookId:$chapterIndex';

  @override
  Future<String?> readChapterText(String bookId, int chapterIndex) async =>
      _cache[buildCacheKey(bookId, chapterIndex)];

  @override
  Future<String> writeChapterText(
    String bookId,
    int chapterIndex,
    String rawText,
  ) async {
    final key = buildCacheKey(bookId, chapterIndex);
    _cache[key] = rawText;
    return key;
  }

  @override
  Future<void> deleteBookCache(String bookId) async {
    _cache.removeWhere((k, _) => k.startsWith('$bookId:'));
  }

  @override
  Future<int> getTotalCacheBytes() async =>
      _cache.values.fold<int>(0, (sum, v) => sum + v.length);

  @override
  Future<void> clearAllCache() async => _cache.clear();
}

class _FactoryGatewayBridge implements BookProviderFactoryGateway {
  final BookProviderFactory factory;

  _FactoryGatewayBridge(this.factory);

  @override
  FutureOr<BookProvider> createProvider(BookSource source) =>
      factory.createProvider(source);
}

class _MapSourceRepository implements SourceRepository {
  final Map<String, BookSource> sources;

  _MapSourceRepository(this.sources);

  @override
  Future<BookSource?> getSourceById(String id) async => sources[id];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('QjsSandboxRuntime sequential reuse & FFI fault isolation', () {
    test(
      'reuses one runtime across sequential calls and clears bindings cleanly',
      () async {
        final runtime = QjsSandboxRuntime(
          sourceId: 'qjs-reuse-test',
          syncHostFunctions: <String, HostSyncCallback>{
            'throwDart': (_) => throw const FormatException('bad host arg'),
            'echo': (args) => args.isNotEmpty ? args.first : '',
          },
        );
        try {
          for (var i = 0; i < 30; i++) {
            final res = await runtime.evaluate(
              'result + ":" + host.echo("tag$i")',
              bindings: <String, Object?>{'result': 'val$i'},
            );
            expect(res.value, 'val$i:tag$i');
            expect(runtime.runtimeGeneration, 1);
            expect(runtime.isRuntimeActive, isTrue);
          }

          // Transient binding `result` must not bleed to subsequent evaluations.
          final checkNoBleed = await runtime.evaluate('typeof result');
          expect(checkNoBleed.value, 'undefined');
          expect(runtime.runtimeGeneration, 1);

          // Sync host Dart exceptions must convert to JS exceptions without unwinding FFI.
          final caughtInJs = await runtime.evaluate(
            '(() => { try { host.throwDart(); return "missed"; } catch (e) { return "caught:" + e.message; } })()',
          );
          expect(caughtInJs.value, contains('caught:'));
          expect(caughtInJs.value, contains('bad host arg'));
          expect(runtime.runtimeGeneration, 1);

          await expectLater(
            runtime.evaluate('host.throwDart()'),
            throwsA(isA<JsExecutionFailure>()),
          );
          expect(runtime.runtimeGeneration, 1);

          // Timeout must reset the VM cleanly for subsequent evaluations.
          await expectLater(
            runtime.evaluate(
              'while (true) {}',
              timeout: const Duration(milliseconds: 50),
            ),
            throwsA(
              isA<JsExecutionFailure>().having(
                (e) => e.isTimeout,
                'isTimeout',
                isTrue,
              ),
            ),
          );
          expect(runtime.isRuntimeActive, isFalse);

          final afterTimeout = await runtime.evaluate('"recovered"');
          expect(afterTimeout.value, 'recovered');
          expect(runtime.runtimeGeneration, 2);
          expect(runtime.isRuntimeActive, isTrue);

          // Cancellation during async call must reset VM cleanly.
          final cancelToken = CancellationToken();
          Timer(const Duration(milliseconds: 25), cancelToken.cancel);
          await expectLater(
            runtime.evaluate(
              'new Promise(() => {})',
              cancelToken: cancelToken,
              timeout: const Duration(seconds: 2),
            ),
            throwsA(isA<CancelledFailure>()),
          );
          expect(runtime.isRuntimeActive, isFalse);
          final afterCancel = await runtime.evaluate('"post-cancel"');
          expect(afterCancel.value, 'post-cancel');
          expect(runtime.runtimeGeneration, 3);
        } finally {
          await runtime.dispose();
        }
      },
    );
  });

  group('JsPluginProvider scoped runtime reuse & deferred dispose', () {
    test(
      'reuses single VM across search, detail, toc, and content with const top-level',
      () async {
        final dio = Dio(BaseOptions(responseType: ResponseType.bytes));
        dio.httpClientAdapter = _RoutingMockAdapter((options) async {
          return ResponseBody.fromString(
            'payload:${options.uri.path}',
            200,
            headers: <String, List<String>>{
              Headers.contentTypeHeader: <String>['text/plain; charset=utf-8'],
            },
          );
        });
        final httpClient = SourceHttpClient(dio: dio);

        const pluginScript = '''
const PREFIX = 'B:';
async function search(kw, page) {
  const r = await host.httpGet('/search');
  return JSON.stringify([{ bookUrl: 'https://p.test/b1', title: PREFIX + kw + ':' + page + ':' + r.body }]);
}
function detail(bookUrl) {
  return JSON.stringify({ bookUrl, title: PREFIX + 'Detail', author: 'Auth' });
}
function toc(tocUrl) {
  return JSON.stringify([{ url: 'https://p.test/c1', title: 'Ch1' }]);
}
function content(chapterUrl) {
  return 'Body for ' + chapterUrl + ' on ' + baseUrl;
}
''';
        final provider = JsPluginProvider(
          providerId: 'js-reuse-src',
          sourceName: 'ReuseSource',
          baseUrl: 'https://p.test',
          pluginScript: pluginScript,
          httpClient: httpClient,
          jsRuntimeFactory: createQjsSandboxRuntime,
        );

        try {
          final searchRes = await provider.search('hero', page: 2);
          expect(searchRes.items.single.title, 'B:hero:2:payload:/search');
          final gen = provider.jsRuntimeGeneration;
          expect(gen, 1);

          final detailRes = await provider.getBookDetail('https://p.test/b1');
          expect(detailRes.detail.title, 'B:Detail');
          expect(provider.jsRuntimeGeneration, gen);

          final tocRes = await provider.getToc('https://p.test/b1');
          expect(tocRes.chapters.single.title, 'Ch1');
          expect(provider.jsRuntimeGeneration, gen);

          final contentRes = await provider.getChapterContent(
            tocRes.chapters.single,
          );
          expect(contentRes.content.rawText, 'Body for https://p.test/c1 on https://p.test');
          expect(provider.jsRuntimeGeneration, gen);
        } finally {
          await provider.dispose();
          httpClient.close();
        }
        expect(provider.isDisposed, isTrue);
        expect(provider.hasActiveJsRuntime, isFalse);
      },
    );

    test('dispose waits cleanly for in-flight async plugin call', () async {
      final firstRequestGate = Completer<void>();
      final dio = Dio(BaseOptions(responseType: ResponseType.bytes));
      dio.httpClientAdapter = _RoutingMockAdapter((options) async {
        await firstRequestGate.future;
        return ResponseBody.fromString('[]', 200);
      });
      final httpClient = SourceHttpClient(dio: dio);

      final provider = JsPluginProvider(
        providerId: 'js-defer-dispose',
        sourceName: 'Defer',
        baseUrl: 'https://p.test',
        pluginScript:
            'async function search(kw) { const r = await host.httpGet("/s"); return r.body; }',
        httpClient: httpClient,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );

      final inFlight = provider.search('test');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      var disposeFinished = false;
      final disposeFuture = provider.dispose().then((_) {
        disposeFinished = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(disposeFinished, isFalse);

      firstRequestGate.complete();
      final res = await inFlight;
      expect(res.items, isEmpty);
      await disposeFuture;
      expect(disposeFinished, isTrue);
      expect(provider.hasActiveJsRuntime, isFalse);
      httpClient.close();
    });
  });

  group('LegadoRuleEvaluator & LegadoCompatProvider scoped reuse', () {
    test(
      'const evaluator reuses one VM without bleed, preserves if/else & const blocks',
      () async {
        const evaluator = LegadoRuleEvaluator(
          sourceId: 'legado-reuse',
          jsRuntimeFactory: createQjsSandboxRuntime,
        );
        final session = LegadoEvalSession();

        try {
          // 1. Top-level const redeclaration in sequential calls is block-isolated.
          final c1 = await evaluator.evaluateString(
            'in1',
            '@js:const x = 10; var leaked = 99; undeclared = 88; x + ":" + result;',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(c1, '10:in1');
          final gen = evaluator.jsRuntimeGeneration;
          expect(gen, 1);

          final c2 = await evaluator.evaluateString(
            'in2',
            '@js:const x = 20; [x, typeof leaked, typeof undeclared, result].join(",");',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(c2, '20,undefined,undefined,in2');
          expect(evaluator.jsRuntimeGeneration, gen);

          // 2. ES completion value for if/else branches stays intact.
          final branchRes = await evaluator.evaluateString(
            'ok',
            '@js:if (result === "ok") { "branch-yes"; } else { "branch-no"; }',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(branchRes, 'branch-yes');
          expect(evaluator.jsRuntimeGeneration, gen);

          // 3. CryptoJS shim -> inline CryptoJS transitions cleanly without short-circuit.
          final shimDigest = await evaluator.evaluateString(
            'hello',
            '@js:CryptoJS.MD5(result).toString()',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(shimDigest, '5d41402abc4b2a76b9719d911017c592');

          final inlineOverride = await evaluator.evaluateString(
            'hello',
            '@js:var CryptoJS = CryptoJS || { custom: false }; typeof CryptoJS.MD5',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(inlineOverride, 'undefined');

          // 4. Subsequent shim call reinstalls shim cleanly on the same runtime.
          final shimAgain = await evaluator.evaluateString(
            'hello',
            '@js:CryptoJS.MD5(result).toString()',
            baseUrl: 'https://l.test',
            session: session,
          );
          expect(shimAgain, '5d41402abc4b2a76b9719d911017c592');
          expect(evaluator.jsRuntimeGeneration, gen);
        } finally {
          await evaluator.dispose();
        }
        expect(evaluator.hasActiveJsRuntime, isFalse);
      },
    );

    test(
      'LegadoCompatProvider reuses evaluator runtime across search/detail/toc/content and disposes',
      () async {
        final httpClient = SourceHttpClient();
        final legadoSource = LegadoBookSource.fromJson(<String, Object?>{
          'bookSourceName': 'JS Reusable Legado',
          'bookSourceUrl': 'https://l.test',
          'jsLib': 'function tagValue(v) { return "LIB:" + v; }',
          'searchUrl': 'data:text/html,<ul><li><a href="data:text/html,detail">Book1</a></li></ul>',
          'ruleSearch': <String, Object?>{
            'bookList': 'li',
            'name': 'a@text@js:tagValue(result)',
            'bookUrl': 'a@href',
          },
          'ruleBookInfo': <String, Object?>{
            'name': '@js:const x = "Title"; tagValue(x)',
            'tocUrl': '@js:"data:text/html,<div class=c><a href=\'data:text/html,BodyHere\'>Ch1</a></div>"',
          },
          'ruleToc': <String, Object?>{
            'chapterList': 'div.c a',
            'chapterName': 'a@text@js:tagValue(result)',
            'chapterUrl': 'a@href',
          },
          'ruleContent': <String, Object?>{
            'content': '@js:tagValue(result.replace(/<[^>]+>/g, ""))',
          },
        });
        final provider = LegadoCompatProvider(
          providerId: 'legado-provider-reuse',
          source: legadoSource,
          httpClient: httpClient,
          jsRuntimeFactory: createQjsSandboxRuntime,
        );

        try {
          final searchRes = await provider.search('kw');
          expect(searchRes.items.single.title, 'LIB:Book1');
          final gen = provider.jsRuntimeGeneration;
          expect(gen, 1);

          final detailRes = await provider.getBookDetail(
            searchRes.items.single.bookUrl,
          );
          expect(detailRes.detail.title, 'LIB:Title');
          expect(provider.jsRuntimeGeneration, gen);

          final tocRes = await provider.getToc(detailRes.detail.tocUrl);
          expect(tocRes.chapters.single.title, 'LIB:Ch1');
          expect(provider.jsRuntimeGeneration, gen);

          final contentRes = await provider.getChapterContent(
            tocRes.chapters.single,
          );
          expect(contentRes.content.rawText, 'LIB:BodyHere');
          expect(provider.jsRuntimeGeneration, gen);
        } finally {
          await provider.dispose();
          httpClient.close();
        }
        expect(provider.isDisposed, isTrue);
        expect(provider.hasActiveJsRuntime, isFalse);
      },
    );
  });

  group('BookProviderFactory 32-entry LRU cache & scheduler reuse', () {
    BookSource buildJsSource(int index, {DateTime? updatedAt, String? tag}) {
      final now = DateTime.utc(2026, 1, 1);
      return BookSource(
        id: 'src-$index',
        name: 'Source $index',
        baseUrl: 'https://s$index.example.com',
        engineType: SourceEngineType.jsPlugin,
        rawDefinition: '''
function search(kw) { return JSON.stringify([]); }
function detail(u) { return JSON.stringify({ bookUrl: u, title: "t-${tag ?? index}" }); }
function toc(u) { return JSON.stringify([]); }
function content(u) { return "c-${tag ?? index}"; }
''',
        createdAt: now,
        updatedAt: updatedAt ?? now,
      );
    }

    test(
      'caches by (id, updatedAt, rawDefinition.hashCode), evicts LRU at 32 & disposes',
      () async {
        final httpClient = SourceHttpClient();
        final factory = BookProviderFactory(
          httpClient: httpClient,
          jsRuntimeFactory: createQjsSandboxRuntime,
        );
        try {
          final s0 = buildJsSource(0);
          final p0 = factory.createProvider(s0) as JsPluginProvider;
          final p0Again = factory.createProvider(s0);
          expect(identical(p0, p0Again), isTrue);
          expect(factory.cachedProviderCount, 1);

          // Changing updatedAt invalidates the cache key.
          final s0NewTs = buildJsSource(
            0,
            updatedAt: DateTime.utc(2026, 1, 2),
          );
          final p0NewTs = factory.createProvider(s0NewTs);
          expect(identical(p0, p0NewTs), isFalse);
          expect(factory.cachedProviderCount, 2);

          // Changing rawDefinition also produces a distinct cached entry.
          final s0NewDef = buildJsSource(0, tag: 'v2');
          final p0NewDef = factory.createProvider(s0NewDef);
          expect(identical(p0, p0NewDef), isFalse);
          expect(factory.cachedProviderCount, 3);

          // Clear and verify true 32-entry LRU eviction + DisposableBookProvider.dispose().
          await factory.clear();
          expect(p0.isDisposed, isTrue);
          expect(factory.cachedProviderCount, 0);

          final created = <JsPluginProvider>[];
          final sources = <BookSource>[];
          for (var i = 0; i < 32; i++) {
            final s = buildJsSource(i);
            sources.add(s);
            created.add(factory.createProvider(s) as JsPluginProvider);
          }
          expect(factory.cachedProviderCount, 32);

          // Promote src-0 to MRU before adding 33rd and 34th sources.
          expect(identical(factory.createProvider(sources[0]), created[0]), isTrue);

          final p32 = factory.createProvider(buildJsSource(32)) as JsPluginProvider;
          final p33 = factory.createProvider(buildJsSource(33)) as JsPluginProvider;
          await Future<void>.delayed(Duration.zero);

          expect(factory.cachedProviderCount, 32);
          expect(created[0].isDisposed, isFalse);
          expect(created[1].isDisposed, isTrue);
          expect(created[2].isDisposed, isTrue);
          expect(created[3].isDisposed, isFalse);
          expect(p32.isDisposed, isFalse);
          expect(p33.isDisposed, isFalse);

          await factory.dispose();
          expect(factory.cachedProviderCount, 0);
          expect(created[0].isDisposed, isTrue);
          expect(p32.isDisposed, isTrue);
        } finally {
          httpClient.close();
        }
      },
    );

    test(
      'ChapterPreloadScheduler reuses cached provider across chapter fetches without leaking',
      () async {
        final httpClient = SourceHttpClient();
        final factory = BookProviderFactory(
          httpClient: httpClient,
          jsRuntimeFactory: createQjsSandboxRuntime,
        );
        final legadoDef = jsonEncode(<String, Object?>{
          'bookSourceName': 'Preload Reuse Source',
          'bookSourceUrl': 'https://pre.test',
          'ruleContent': <String, Object?>{
            'content': '@js:result.trim() + " [" + chapter.title + "]"',
          },
        });
        final now = DateTime.utc(2026, 2, 1);
        final source = BookSource(
          id: 'pre-src',
          name: 'Preload Reuse Source',
          baseUrl: 'https://pre.test',
          engineType: SourceEngineType.legado,
          rawDefinition: legadoDef,
          createdAt: now,
          updatedAt: now,
        );

        final bookRepo = _InMemoryBookRepository();
        final cacheGateway = _InMemoryCacheGateway();
        final sourceRepo = _MapSourceRepository(<String, BookSource>{
          'pre-src': source,
        });
        final scheduler = ChapterPreloadScheduler(
          cacheGateway: cacheGateway,
          bookRepository: bookRepo,
          sourceRepository: sourceRepo,
          providerFactory: _FactoryGatewayBridge(factory),
        );

        final book = Book(
          id: 'b1',
          title: 'Test',
          author: 'A',
          sourceId: 'pre-src',
          originBookUrl: 'https://pre.test/b',
          tocUrl: 'https://pre.test/toc',
          providerType: ProviderType.legado,
          createdAt: now,
          updatedAt: now,
        );
        final chapters = List<ChapterMeta>.generate(
          4,
          (i) => ChapterMeta(
            bookId: 'b1',
            chapterIndex: i,
            title: 'Ch$i',
            url: 'data:text/plain,Text$i',
            updatedAt: now,
          ),
        );

        try {
          final text0 = await scheduler.fetchActiveChapter(
            book: book,
            chapter: chapters[0],
          );
          expect(text0, 'Text0 [Ch0]');

          await scheduler.scheduleAhead(
            book: book,
            chapters: chapters,
            currentChapterIndex: 0,
            lookAheadCount: 2,
          );
          expect(await cacheGateway.readChapterText('b1', 1), 'Text1 [Ch1]');
          expect(await cacheGateway.readChapterText('b1', 2), 'Text2 [Ch2]');
          expect(factory.cachedProviderCount, 1);

          final cachedProvider =
              factory.createProvider(source) as LegadoCompatProvider;
          expect(cachedProvider.isDisposed, isFalse);
          expect(cachedProvider.jsRuntimeGeneration, 1);
        } finally {
          scheduler.dispose();
          await factory.dispose();
          httpClient.close();
        }
      },
    );
  });

  group('Selector, Regex, JSONPath & DOM LRU caches + immutability', () {
    test(
      'JsoupCssSelector caches parsed groups immutably with 256-entry LRU bound',
      () {
        JsoupCssSelector.clearCaches();
        final group = JsoupCssSelector.debugCachedSelectorGroupForTesting(
          'div.book > a.link, span#title',
        );
        expect(group, isNotNull);
        expect(group!.length, 2);
        expect(group.clear, throwsUnsupportedError);
        expect(group.first.clear, throwsUnsupportedError);

        for (var i = 0; i < 270; i++) {
          JsoupCssSelector.debugCachedSelectorGroupForTesting(
            'div.c$i > span[data-idx="$i"]',
          );
        }
        expect(
          JsoupCssSelector.cachedSelectorGroupCount,
          JsoupCssSelector.maxCachedSelectorGroups,
        );
        JsoupCssSelector.clearCaches();
      },
    );

    test(
      'LegadoSelectorEngine caches regexes, JSONPath, HTML DOM, and JSON payloads with bounded LRU',
      () {
        LegadoSelectorEngine.clearCaches();
        final r1 = LegadoSelectorEngine.compileLegadoRegex(r'(?is)chapter\s+(\d+)');
        final r2 = LegadoSelectorEngine.compileLegadoRegex(r'(?is)chapter\s+(\d+)');
        expect(identical(r1, r2), isTrue);

        for (var i = 0; i < 270; i++) {
          LegadoSelectorEngine.compileLegadoRegex('pat_$i');
        }
        expect(
          LegadoSelectorEngine.cachedRegexCount,
          LegadoSelectorEngine.maxCachedCompiledRegexes,
        );

        const sampleJson = '{"book":{"name":"Dune","author":"Herbert"}}';
        expect(
          LegadoSelectorEngine.selectJsonPath(sampleJson, r'$.book.name'),
          <String>['Dune'],
        );
        expect(
          LegadoSelectorEngine.selectJsonPath(sampleJson, r'$.book.author'),
          <String>['Herbert'],
        );
        expect(LegadoSelectorEngine.cachedJsonDecodeCount, 1);

        for (var i = 0; i < 270; i++) {
          LegadoSelectorEngine.selectJsonPath(sampleJson, '\$.k$i');
        }
        expect(
          LegadoSelectorEngine.cachedJsonPathCount,
          LegadoSelectorEngine.maxCachedJsonPaths,
        );

        const sampleHtml =
            '<html><body><h1>Title</h1><p class="a">One</p><p class="b">Two</p></body></html>';
        expect(LegadoSelectorEngine.selectOne(sampleHtml, 'h1@text'), 'Title');
        expect(
          LegadoSelectorEngine.selectOne(sampleHtml, 'p.b@text'),
          'Two',
        );
        expect(LegadoSelectorEngine.cachedHtmlDomCount, 1);

        for (var i = 0; i < 40; i++) {
          LegadoSelectorEngine.selectOne('<div>Item $i</div>', 'div@text');
          LegadoSelectorEngine.selectJsonPath('{"v":$i}', r'$.v');
        }
        expect(
          LegadoSelectorEngine.cachedHtmlDomCount,
          LegadoSelectorEngine.maxCachedDocuments,
        );
        expect(
          LegadoSelectorEngine.cachedJsonDecodeCount,
          LegadoSelectorEngine.maxCachedDocuments,
        );
        LegadoSelectorEngine.clearCaches();
      },
    );
  });
}
