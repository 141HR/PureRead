import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/source_engine/legado_compat/legado_compat.dart';
import 'package:pureread/engine/source_engine/parsing/parsing.dart';
import 'package:pureread/infrastructure/js/js_crypto_helpers.dart';
import 'package:pureread/infrastructure/js/qjs_sandbox_runtime.dart';
import 'package:pureread/infrastructure/network/source_http_client.dart';

class _V4LoopbackServer {
  HttpServer? _server;
  int totalHttpHits = 0;
  String? lastSearchHeaderKeyword;
  String? lastExploreHeaderPage;
  String? lastHeadHeader;
  String? lastConnectCookie;
  String? lastConnectMethod;
  String? lastConnectBody;

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest req) async {
    totalHttpHits++;
    final path = req.uri.path;
    final method = req.method.toUpperCase();
    final bodyBytes = await req.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final reqBody = utf8.decode(bodyBytes, allowMalformed: true);

    if (path == '/search') {
      lastSearchHeaderKeyword = req.headers.value('x-kw');
      final q = req.uri.queryParameters['q'] ?? '';
      _sendHtml(
        req,
        '<ul><li data-kw="$q"><a class="name" href="/book/1">书名One</a><span class="author">作者甲</span></li></ul>',
      );
      return;
    }

    if (path == '/explore') {
      lastExploreHeaderPage = req.headers.value('x-page');
      _sendHtml(
        req,
        '<ul><li><a class="name" href="/book/2">发现书</a><span class="author">作者乙</span></li></ul>',
      );
      return;
    }

    if (path == '/head-probe') {
      lastHeadHeader = req.headers.value('x-probe');
      req.response.statusCode = 204;
      req.response.headers.set('x-head-reply', 'pong-head');
      await req.response.close();
      return;
    }

    if (path == '/cookie-bytes') {
      req.response.statusCode = 200;
      req.response.headers.set('set-cookie', 'sid=cookie-99; Path=/');
      req.response.headers.contentType = ContentType('application', 'octet-stream');
      final gzipped = gzip.encode(utf8.encode('GZIPPED-PAYLOAD-42'));
      req.response.add(gzipped);
      await req.response.close();
      return;
    }

    if (path == '/jsoup-connect') {
      lastConnectMethod = method;
      lastConnectCookie = req.headers.value('cookie');
      lastConnectBody = reqBody;
      req.response.statusCode = 200;
      req.response.headers.set('set-cookie', 'resp_tok=tok77; Path=/');
      req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
      req.response.write('<div class="echo">$method|$reqBody|${lastConnectCookie ?? ""}</div>');
      await req.response.close();
      return;
    }

    if (path == '/book/init') {
      _sendHtml(
        req,
        '''
        <html><body>
          <div id="wrap">
            <div class="meta" data-id="99">
              <h1>逆序测试书</h1>
              <span class="author">Author Init</span>
              <div class="intro"><p>Intro line 1</p><p>Intro&nbsp;line&nbsp;2</p></div>
              <a class="toc" href="/toc/rev">目录</a>
            </div>
          </div>
        </body></html>
        ''',
      );
      return;
    }

    if (path == '/toc/rev') {
      _sendHtml(
        req,
        '''
        <ul id="chapters">
          <li class="vol"><span>第一卷 起始</span></li>
          <li><a href="/ch/1" data-token="t-alpha">ch-one</a></li>
          <li><a href="/ch/2" data-token="t-beta">ch-two</a></li>
        </ul>
        ''',
      );
      return;
    }

    if (path == '/ch/1') {
      _sendHtml(
        req,
        '''
        <h2 class="ctitle">第一章 启程</h2>
        <div id="content">
          <p>第一章 启程</p>
          <p>正文一第一段。</p>
          <p>【广告去掉】</p>
          <p>正文一第二段。</p>
          <script>bad()</script>
        </div>
        ''',
      );
      return;
    }

    if (path == '/ch/2') {
      _sendHtml(
        req,
        '''
        <h2 class="ctitle">第二章 风云</h2>
        <div id="content">
          <p>正文二开篇。</p>
        </div>
        ''',
      );
      return;
    }

    req.response.statusCode = 404;
    await req.response.close();
  }

  void _sendHtml(HttpRequest req, String html) {
    req.response.statusCode = 200;
    req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
    req.response.write(html);
    unawaited(req.response.close());
  }
}

void main() {
  group('Component 1: JsoupCssSelector, Brackets, XPath, ### & preserveRawHtml', () {
    test('supports :nth-of-type, :nth-last-of-type, :has(> ...), and leading child combinators', () {
      const html = '''
      <html><body>
        <table><tbody><tr>
          <td class="info"><p>P0</p><span>S0</span><span>S1</span><b>B0</b></td>
          <td class="describe"><span>D0</span><div>Drop</div><b>KeepB</b></td>
        </tr></tbody></table>
      </body></html>
      ''';
      final doc = html_parser.parse(html);

      expect(
        JsoupCssSelector.select(doc, 'td[class="info"]>:eq(1)')
            .map((e) => e.text.trim())
            .toList(),
        <String>['S0'],
      );
      expect(
        JsoupCssSelector.select(doc, '[class^=describe]>:not(div)')
            .map((e) => e.text.trim())
            .toList(),
        <String>['D0', 'KeepB'],
      );
      expect(
        JsoupCssSelector.select(doc, 'td.info > span:nth-of-type(2)')
            .map((e) => e.text.trim())
            .toList(),
        <String>['S1'],
      );
      expect(
        JsoupCssSelector.select(doc, 'td.info > span:nth-last-of-type(2)')
            .map((e) => e.text.trim())
            .toList(),
        <String>['S0'],
      );
      expect(
        JsoupCssSelector.select(doc, 'td:has(> div)')
            .map((e) => e.attributes['class'])
            .toList(),
        <String?>['describe'],
      );
      // Fragment starting with leading combinator
      const tdFrag = '<p>A</p><span>B</span><em>C</em>';
      expect(
        LegadoSelectorEngine.selectValues(tdFrag, '>:eq(1)@text'),
        <String>['B'],
      );
    });

    test('supports bare table fragment wrapping tr/td/th/tbody', () {
      const trFrag = '<td class="a">CellA</td><td class="b">CellB</td>';
      expect(
        LegadoSelectorEngine.selectOne(trFrag, 'td.b@text'),
        'CellB',
      );
    });

    test('handles Legado bracket index/slice/exclude vs CSS attr selector, dot slice, and @@', () {
      const html = '''
      <ul id="l">
        <li>N0</li><li>N1</li><li>N2</li><li>N3</li><li>N4</li><li>N5</li>
      </ul>
      ''';

      expect(
        LegadoSelectorEngine.selectValues(html, '@@ul#l li[0,-1]@text'),
        <String>['N0', 'N5'],
      );
      expect(
        LegadoSelectorEngine.selectValues(html, 'ul#l li[1:4:2]@text'),
        <String>['N1', 'N3'],
      );
      expect(
        LegadoSelectorEngine.selectValues(html, 'ul#l li[!0,2:4]@text'),
        <String>['N1', 'N5'],
      );
      expect(
        LegadoSelectorEngine.selectValues(html, 'ul#l li[1:5:2]@text'),
        <String>['N1', 'N3', 'N5'],
      );
      expect(
        LegadoSelectorEngine.selectValues(html, 'ul#l@tag.li.1:5:2@text'),
        <String>['N1', 'N5', 'N2'],
      );
      // Must NOT misinterpret CSS attribute selector as index slice
      const attrHtml = '<div data-k="a:b">Hit</div><div>Miss</div>';
      expect(
        LegadoSelectorEngine.selectOne(attrHtml, '[data-k="a:b"]@text'),
        'Hit',
      );
    });

    test('implements authentic Legado trailing ### extraction and unmatched empty semantics', () {
      const html = '<div>书名（精校）end</div><div>没有括号</div>';
      expect(
        LegadoSelectorEngine.selectValues(html, 'div@text##（(.*?)）##[\$1]###'),
        <String>['[精校]'],
      );
      expect(
        LegadoSelectorEngine.applyRegexSpec('plain text without digits', r'##(\d+)##$1###'),
        '',
      );
    });

    test('handles relative XPath, @html/@text/@ownText/@textNodes, and position()/last()', () {
      const frag = '''
      <div class="box">Head<span>Skip</span>Tail
        <a href="/1">One</a>
        <a href="/2">Two</a>
        <a href="/3">Three</a>
        <p><b>Bold</b>Plain</p>
      </div>
      ''';
      expect(
        LegadoSelectorEngine.selectValues(frag, './/a[position()>1 and position()<last()]/@href'),
        <String>['/2'],
      );
      expect(
        LegadoSelectorEngine.selectValues(frag, 'a[position()=last()-1]/text()'),
        <String>['Two'],
      );
      expect(
        LegadoSelectorEngine.selectOne(frag, '//p@ownText'),
        'Plain',
      );
      expect(
        LegadoSelectorEngine.selectOne(frag, '//p@html'),
        'BoldPlain',
      );
      expect(
        LegadoSelectorEngine.selectOne(frag, '//p@html', preserveRawHtml: true),
        '<b>Bold</b>Plain',
      );
    });

    test('preserveRawHtml keeps script/style-stripped innerHtml only when enabled', () {
      const html = '<div id="c">Alpha<script>x=1</script><style>.a{}</style><br/>Beta</div>';
      expect(
        LegadoSelectorEngine.selectOne(html, '#c@html'),
        'Alpha\nBeta',
      );
      final raw = LegadoSelectorEngine.selectOne(
        html,
        '#c@html',
        preserveRawHtml: true,
      );
      expect(raw, contains('<br>'));
      expect(raw, isNot(contains('<script')));
      expect(raw, isNot(contains('<style')));
    });

    test('wires new Jsoup Element/Elements methods and Jsoup.connect in JS sandbox', () async {
      final server = _V4LoopbackServer();
      await server.start();
      addTearDown(server.close);

      final client = SourceHttpClient();
      final evalr = LegadoRuleEvaluator(
        sourceId: 'v4-jsoup',
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      const html = '<div class="wrap"><div class="a">A<script>x</script></div><div class="b" data-x="1">B<b>Sub</b>C</div></div>';
      final res = await evalr.evaluateString(
        html,
        '''<js>
          var doc = org.jsoup.Jsoup.parse(src);
          var b = doc.select("div.b");
          var bFirst = b.first();
          bFirst.removeAttr("data-x");
          var parentCls = bFirst.parents().size();
          var sibs = bFirst.siblingElements().size();
          var tNodes = bFirst.textNodes().size();
          var aEl = doc.select("div.a");
          aEl.empty();
          var bodyTag = doc.body().tagName();
          var resp = org.jsoup.Jsoup.connect("${server.baseUrl}/jsoup-connect")
            .method(org.jsoup.Connection.Method.POST)
            .requestBody("hello=world")
            .cookie("ck1", "v1")
            .execute();
          var rc = resp.cookie("resp_tok");
          var echoed = resp.parse().select("div.echo").text();
          parentCls + "|" + sibs + "|" + tNodes + "|" + aEl.text() + "|" + bodyTag + "|" + rc + "|" + echoed;
        </js>''',
        baseUrl: server.baseUrl,
      );
      expect(res, startsWith('3|1|2||body|tok77|POST|hello=world|ck1=v1'));
      expect(server.lastConnectMethod, 'POST');
      expect(server.lastConnectBody, 'hello=world');
    });
  });

  group('Component 2: Lexical Async Rewriter & CryptoJS Shim', () {
    test('leaves pure sync scripts unwrapped and skips strings/comments/regex', () {
      const pureSync = '''
        // java.ajax("https://ignored")
        var a = "java.ajax('ignored')";
        var r = /java\\.ajax\\(/g;
        var out = a + r.source;
        out
      ''';
      final res = LegadoJsAsyncRewriter.rewrite(body: pureSync);
      expect(res.isAsync, isFalse);
    });

    test('rewrites transitive async across jsLib, template literals, Jsoup.connect, and ASI trailing returns', () {
      const jsLib = '''
        function fetchInner(u) {
          var doc = Jsoup.connect(u).get();
          return doc.text();
        }
        function wrapper(u) {
          return `\${fetchInner(u)}!`;
        }
      ''';
      const body = '''
        var out = wrapper(baseUrl);
        if (out) {
          out = out.trim();
        }
        java.log(out)
        out
      ''';
      final res = LegadoJsAsyncRewriter.rewrite(body: body, jsLib: jsLib);
      expect(res.isAsync, isTrue);
      expect(res.jsLib, contains('async function fetchInner'));
      expect(res.jsLib, contains('await Jsoup.connect(u).get()'));
      expect(res.jsLib, contains('async function wrapper'));
      expect(res.jsLib, contains('(await fetchInner(u))'));
      expect(res.body, contains('(await wrapper(baseUrl))'));
      expect(res.body, contains('return (out)'));
    });

    test('parses JSON CDN map jsLib cleanly and runs pure-Dart CryptoJS shim', () async {
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'CryptoJsCdn',
        'bookSourceUrl': 'https://example.com',
        'bookSourceType': 0,
        'jsLib': jsonEncode(<String, String>{
          'CryptoJS': 'https://cdnjs.cloudflare.com/ajax/libs/crypto-js/4.1.1/crypto-js.min.js',
        }),
        'searchUrl': '/s',
        'ruleSearch': <String, Object?>{'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      });
      final evalr = LegadoRuleEvaluator(
        sourceId: 'v4-cryptojs',
        source: src,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final out = await evalr.evaluateString(
        'seed',
        '''<js>
          var key = CryptoJS.enc.Utf8.parse("1234567890123456");
          var iv = CryptoJS.enc.Utf8.parse("6543210987654321");
          var enc = CryptoJS.AES.encrypt("Hello Legado 中文", key, {
            iv: iv, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7
          }).toString();
          var dec = CryptoJS.AES.decrypt(enc, key, {
            iv: iv, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7
          }).toString(CryptoJS.enc.Utf8);
          var tdesKey = CryptoJS.enc.Utf8.parse("123456789012345678901234");
          var tdesEnc = CryptoJS.TripleDES.encrypt("Secret3DES", tdesKey, {
            mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.Pkcs7
          }).toString();
          var tdesDec = CryptoJS.TripleDES.decrypt(tdesEnc, tdesKey, {
            mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.Pkcs7
          }).toString(CryptoJS.enc.Utf8);
          var h = CryptoJS.HmacSHA256("msg", "sec").toString(CryptoJS.enc.Hex);
          var m = CryptoJS.MD5("abc").toString();
          dec + "|" + tdesDec + "|" + m + "|" + h.length;
        </js>''',
        baseUrl: 'https://example.com',
      );
      expect(out, 'Hello Legado 中文|Secret3DES|900150983cd24fb0d6963f7d28e17f72|64');
    });
  });

  group('Component 3: LegadoRuleEvaluator Hardening', () {
    test('evaluateInitRule preserves DOM outerHtml, JSON, regex captures, and @put', () async {
      const evalr = LegadoRuleEvaluator(
        sourceId: 'v4-init',
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final session = LegadoEvalSession();
      const html = '<div class="a">ignored</div><div class="box"><span>Hello</span></div>';
      final domOut = await evalr.evaluateInitRule(
        html,
        '@put:{tag:".box span@text"}div.box',
        baseUrl: 'https://example.com',
        session: session,
      );
      expect(domOut, contains('<div class="box">'));
      expect(domOut, contains('<span>Hello</span>'));
      expect(session.getVarWithFallback('tag'), 'Hello');

      const jsonInput = '{"data":{"book":{"name":"JSONBook"}}}';
      final jsonOut = await evalr.evaluateInitRule(
        jsonInput,
        r'$.data.book',
        baseUrl: 'https://example.com',
      );
      expect(jsonDecode(jsonOut), <String, Object?>{'name': 'JSONBook'});
    });

    test('supports negative JSONPath, + prefix list, per-branch combinators, CSS mustache, and headers', () async {
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'HdrTest',
        'bookSourceUrl': 'https://example.com',
        'header': jsonEncode(<String, String>{'x-kw': '{{key}}', 'x-pg': '{{page}}'}),
        'ruleSearch': <String, Object?>{'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      });
      final evalr = LegadoRuleEvaluator(
        sourceId: 'v4-hard',
        source: src,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final hdrs = await evalr.evaluateHeaders(
        baseUrl: 'https://example.com',
        keyword: '凡人',
        page: 3,
      );
      expect(hdrs['x-kw'], '凡人');
      expect(hdrs['x-pg'], '3');

      final listRes = await evalr.evaluateListBlocks(
        '<ul><li>One</li><li>Two</li></ul>',
        '+li',
        baseUrl: 'https://example.com',
      );
      expect(listRes.reversed, isFalse);
      expect(listRes.items, hasLength(2));

      const jsonStr = '{"items":[{"t":"A"},{"t":"B"},{"t":"C"}]}';
      expect(
        await evalr.evaluateString(jsonStr, r'$.items[-1].t', baseUrl: 'https://example.com'),
        'C',
      );

      final combOut = await evalr.evaluateString(
        '<div class="b">FallbackB</div>',
        '{{@@.a@text}}||{{@@.b@text}}',
        baseUrl: 'https://example.com',
      );
      expect(combOut, 'FallbackB');

      final cssMustache = await evalr.evaluateString(
        '<div class="t">TitleX</div>',
        'Prefix-{{@css:div.t@text}}',
        baseUrl: 'https://example.com',
      );
      expect(cssMustache, 'Prefix-TitleX');

      final spec = LegadoRuleEvaluator.parseUrlSpec(
        'https://example.com/api,{"method":"POST","headers":"{\\"x-s\\":\\"1\\"}","body":{"k":"{{key}}"}}',
        baseUrl: 'https://example.com',
        keyword: 'abc',
      );
      expect(spec.headers['x-s'], '1');
      expect(spec.headers['Content-Type'], 'application/json');
      expect(jsonDecode(spec.body!), <String, Object?>{'k': 'abc'});
    });

    test('preserveRawHtml enables automatically for @html followed by tag-regex or JS and keeps brace @put intact', () async {
      const evalr = LegadoRuleEvaluator(
        sourceId: 'v4-rawhtml',
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final session = LegadoEvalSession();
      final out = await evalr.evaluateString(
        '<div class="cnt"><span class="k">V9</span>Line1<br/>Line2<script>nope()</script></div>',
        '@put:{myk:".cnt span.k@text"}div.cnt@html##<br\\s*/?>##\n##<[^>]+>##',
        baseUrl: 'https://example.com',
        session: session,
      );
      expect(session.getVarWithFallback('myk'), 'V9');
      expect(out, contains('Line1\nLine2'));
      expect(out, isNot(contains('nope()')));

      // JS comment containing mustache does NOT trigger false template interpolation
      final jsCommentOut = await evalr.evaluateString(
        'ok',
        '<js>// {{nonExistentShouldNotCrash}}\n"clean-" + result</js>',
        baseUrl: 'https://example.com',
      );
      expect(jsCommentOut, 'clean-ok');
    });
  });

  group('Component 4: 3DES, Gzip, T2S, Bridges, Cache File & Safe Rhino Prelude', () {
    test('supports 3DES EDE3 16/24-byte keys, gzipBytes/unGzipBytes, and ChineseT2SConverter', () {
      final k24 = Uint8List.fromList(utf8.encode('123456789012345678901234'));
      final k16 = Uint8List.fromList(utf8.encode('1234567890123456'));
      final iv8 = Uint8List.fromList(utf8.encode('12345678'));
      final cipher24 = JsCryptoHelpers.encryptSymmetric(
        data: Uint8List.fromList(utf8.encode('PureRead 3DES Test')),
        key: k24,
        transformation: 'DESede/CBC/PKCS7Padding',
        iv: iv8,
      );
      final plain24 = JsCryptoHelpers.decryptSymmetric(
        data: cipher24,
        key: k24,
        transformation: 'DESede/CBC/PKCS7Padding',
        iv: iv8,
      );
      expect(utf8.decode(plain24), 'PureRead 3DES Test');

      final cipher16 = JsCryptoHelpers.encryptSymmetric(
        data: Uint8List.fromList(utf8.encode('16-byte 3DES key!')),
        key: k16,
        transformation: 'DESede/ECB/PKCS5Padding',
      );
      final plain16 = JsCryptoHelpers.decryptSymmetric(
        data: cipher16,
        key: k16,
        transformation: 'DESede/ECB/PKCS5Padding',
      );
      expect(utf8.decode(plain16), '16-byte 3DES key!');

      final gz = JsCryptoHelpers.gzipBytes(Uint8List.fromList(utf8.encode('gzip-roundtrip')));
      expect(utf8.decode(JsCryptoHelpers.unGzipBytes(gz)), 'gzip-roundtrip');

      expect(ChineseT2SConverter.traditionalToSimplified('繁體中文轉換'), '繁体中文转换');
      expect(ChineseT2SConverter.simplifiedToTraditional('简体中文'), '簡體中文');
    });

    test('executes DESede Cipher, Hutool ZipUtil/DigestUtil, android Base64/TextUtils & bridges', () async {
      final server = _V4LoopbackServer();
      await server.start();
      addTearDown(server.close);

      final client = SourceHttpClient();
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'BridgeAll',
        'bookSourceUrl': '${server.baseUrl}#tag',
        'bookSourceType': 0,
        'variableComment': 'v-hint',
      });
      final evalr = LegadoRuleEvaluator(
        sourceId: 'v4-bridges',
        source: src,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final session = LegadoEvalSession(
        chapterVars: <String, String>{'chKey': 'chVal'},
        bookVars: <String, String>{'bkKey': 'bkVal'},
      );
      final out = await evalr.evaluateString(
        '<div id="wrap"><a href="/rel/path">TitleText</a></div>',
        '''<js>
          var imp = new JavaImporter(
            Packages.javax.crypto,
            Packages.javax.crypto.spec,
            Packages.android.util,
            Packages.android.text
          );
          var desOut = "";
          with (imp) {
            var keySpec = new DESKeySpec(new java.lang.String("12345678").getBytes("UTF-8"));
            var kf = SecretKeyFactory.getInstance("DES");
            var sec = kf.generateSecret(keySpec);
            var cipher = Cipher.getInstance("DES/CBC/PKCS5Padding");
            var iv = new IvParameterSpec(new java.lang.String("abcdefgh").getBytes("UTF-8"));
            cipher.init(Cipher.ENCRYPT_MODE, sec, iv);
            var encBytes = cipher.doFinal(new java.lang.String("RhinoDES").getBytes("UTF-8"));
            var b64 = Base64.encodeToString(encBytes, Base64.NO_WRAP);
            cipher.init(Cipher.DECRYPT_MODE, sec, iv);
            var decBytes = cipher.doFinal(Base64.decode(b64, Base64.NO_WRAP));
            desOut = new java.lang.String(decBytes, "UTF-8") + ":" + TextUtils.isEmpty("");
          }
          var headResp = java.head("${server.baseUrl}/head-probe", {"x-probe": "yes"});
          var bytesResp = java.getStrResponse("${server.baseUrl}/cookie-bytes");
          var gunzipped = cn.hutool.core.util.ZipUtil.unGzip(bytesResp.bodyAsBytes(), "UTF-8");
          var md5Hex = java.hexEncodeToString(cn.hutool.crypto.digest.DigestUtil.md5("abc"));
          var absLink = java.getString("#wrap a@href", true);
          var els = java.getElements("#wrap a");
          var elTxt = els.select("a").text();
          var t2s = java.t2s("龍馬精神");
          var tdes = java.tripleDESEncodeBase64Str("Hi", "123456789012345678901234", "ECB", "");
          java.startBrowser("https://example.com/login", "Login");
          java.refreshBookUrl();
          java.reGetBook();
          source.putLoginHeader({"Authorization": "Bearer abc"});
          cache.putFile("f1", "file-payload", 60);
          var fc = cache.getFile("f1");
          chapter.putVariable("c2", "v2");
          var fallbackChain = java.get("chKey") + "/" + java.get("bkKey") + "/" + chapter.getVariable("c2");
          desOut + "|" + headResp.statusCode() + "|" + bytesResp.cookie("sid") + "|" +
            gunzipped + "|" + md5Hex.length + "|" + absLink + "|" + elTxt + "|" +
            t2s + "|" + (tdes.length > 0) + "|" + java.androidId().length + "|" +
            source.getSource().variableComment + "|" + source.getLoginHeaderMap().Authorization + "|" +
            fc + "|" + fallbackChain + "|" + (typeof java.initUrl) + "|" + (java.initUrl().length > 0);
        </js>''',
        baseUrl: server.baseUrl,
        session: session,
      );
      expect(
        out,
        startsWith(
          'RhinoDES:true|204|cookie-99|GZIPPED-PAYLOAD-42|32|${server.baseUrl}/rel/path|TitleText|龙马精神|true|',
        ),
      );
      expect(out, contains('|v-hint|Bearer abc|file-payload|chVal/bkVal/v2|function|true'));
      expect(server.lastHeadHeader, 'yes');
    });
  });

  group('Component 5: LegadoSource & LegadoCompatProvider E2E', () {
    test('supports data: URLs without HTTP, reverseToc, isVolume, formatJs, chapterVars, content.title & replaceRegex', () async {
      final server = _V4LoopbackServer();
      await server.start();
      addTearDown(server.close);

      final client = SourceHttpClient();
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'V4Full',
        'bookSourceUrl': server.baseUrl,
        'bookSourceType': 0,
        'enabledCookieJar': false,
        'bookUrlPattern': r'/book/\d+',
        'variableComment': 'token hint',
        'header': jsonEncode(<String, String>{
          'x-kw': '{{key}}',
          'x-page': '{{page}}',
        }),
        'searchUrl': '/search?q={{key}}',
        'exploreUrl': jsonEncode(<Object?>[
          jsonEncode(<String, Object?>{'title': '精选', 'url': '/explore'}),
        ]),
        'ruleSearch': <String, Object?>{
          'bookList': 'li',
          'name': 'a.name@text',
          'author': '.author@text',
          'bookUrl': 'a.name@href',
        },
        'ruleExplore': <String, Object?>{
          'bookList': 'li',
          'name': 'a.name@text',
          'author': '.author@text',
          'bookUrl': 'a.name@href',
        },
        'ruleBookInfo': <String, Object?>{
          'init': '.meta',
          'name': 'h1@text',
          'author': '.author@text',
          'intro': '.intro@html##<p>##',
          'tocUrl': 'a.toc@href',
        },
        'ruleToc': <String, Object?>{
          'preUpdateJs': 'book.setReverseToc(true);',
          'chapterList': '#chapters li',
          'isVolume': '.vol@text',
          'chapterName': 'a@text',
          'formatJs': 'result == "ch-one" ? "第一章 启程" : "第二章 风云"',
          'chapterUrl': '<js>chapter.putVariable("tok", java.getString("a@data-token")); java.getString("a@href")</js>',
        },
        'ruleContent': <String, Object?>{
          'title': '.ctitle@text',
          'content': '#content@html<js>result + "<p>TOK:" + chapter.getVariable("tok") + "</p>"</js>',
          'replaceRegex': r'##\s*({{ book.durChapterTitle }}|【广告去掉】)##',
        },
      });

      expect(src.enabledCookieJar, isFalse);
      expect(src.bookUrlPattern, r'/book/\d+');
      expect(src.variableComment, 'token hint');
      expect(src.ruleContent.title, '.ctitle@text');

      final provider = LegadoCompatProvider(
        providerId: 'v4-full',
        source: src,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );

      final searchRes = await provider.search('fanren');
      expect(searchRes.items.single.title, '书名One');
      expect(server.lastSearchHeaderKeyword, 'fanren');

      final cats = await provider.getExploreCategories();
      expect(cats.categories.single.title, '精选');
      final expRes = await provider.explore(cats.categories.single, page: 2);
      expect(expRes.items.single.title, '发现书');
      expect(server.lastExploreHeaderPage, '2');

      final detailRes = await provider.getBookDetail('${server.baseUrl}/book/init');
      expect(detailRes.detail.title, '逆序测试书');
      expect(detailRes.detail.intro, contains('Intro line 1'));
      expect(detailRes.detail.intro, isNot(contains('&nbsp;')));
      expect(detailRes.detail.intro, isNot(contains('<p>')));

      final tocRes = await provider.getToc(detailRes.detail.tocUrl);
      // Volume skipped; 2 chapters reversed due to book.setReverseToc(true)
      expect(tocRes.chapters, hasLength(2));
      expect(tocRes.chapters[0].title, '第二章 风云');
      expect(tocRes.chapters[0].chapterIndex, 0);
      expect(tocRes.chapters[1].title, '第一章 启程');
      expect(tocRes.chapters[1].chapterIndex, 1);

      final contentRes = await provider.getChapterContent(tocRes.chapters[1]);
      expect(contentRes.content.title, '第一章 启程');
      expect(contentRes.content.rawText, contains('正文一第一段。'));
      expect(contentRes.content.rawText, contains('TOK:t-alpha'));
      expect(contentRes.content.rawText, isNot(contains('第一章 启程')));
      expect(contentRes.content.rawText, isNot(contains('【广告去掉】')));
      expect(contentRes.content.rawText, isNot(contains('<p>')));

      // Offline data: URL evaluation triggers ZERO additional HTTP requests
      final hitsBeforeData = server.totalHttpHits;
      final dataSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'DataUriSource',
        'bookSourceUrl': 'https://offline.invalid',
        'searchUrl': 'data:text/html;charset=utf-8,<div class="item"><a href="data:text/html;base64,${base64.encode(utf8.encode('<p>DataBody 中文</p>'))}">DataBook</a></div>',
        'ruleSearch': <String, Object?>{
          'bookList': 'div.item',
          'name': 'a@text',
          'bookUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{'content': 'p@text'},
      });
      final dataProvider = LegadoCompatProvider(
        providerId: 'v4-data',
        source: dataSrc,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final dataSearch = await dataProvider.search('ignored');
      expect(dataSearch.items.single.title, 'DataBook');
      final dataContent = await dataProvider.getChapterContent(
        ChapterMeta(
          bookId: 'offline',
          chapterIndex: 0,
          title: 'ch0',
          url: dataSearch.items.single.bookUrl,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      expect(dataContent.content.rawText, 'DataBody 中文');
      expect(server.totalHttpHits, hitsBeforeData);
    });
  });

  group('Review fixes & regression coverage', () {
    test('CSS/Legado selector fixes: :has quote-paren, :matches([()), [-1:0], li[1]!0, ##pattern###', () {
      const html = '''
<html><body>
  <div class="box"><a href="/a">say "x)"</a></div>
  <div class="box"><span>plain</span></div>
  <p id="p1">(abc)</p>
  <p id="p2">abc</p>
  <ul>
    <li>zero</li>
    <li>one</li>
    <li>two</li>
    <li>three</li>
  </ul>
</body></html>''';

      expect(
        LegadoSelectorEngine.selectValues(
          html,
          '@css:div.box:has(a:contains("x)")) a@text',
        ),
        <String>['say "x)"'],
      );
      expect(
        LegadoSelectorEngine.selectValues(
          html,
          r'@css:p:matches([(])@text',
        ),
        <String>['(abc)'],
      );
      expect(
        LegadoSelectorEngine.selectValues(
          html,
          'ul@li[-1:0]@text',
        ),
        <String>['three', 'two', 'one', 'zero'],
      );
      expect(
        LegadoSelectorEngine.selectValues(
          html,
          'ul@li[1]!0@text',
        ),
        isEmpty,
      );
      expect(
        LegadoSelectorEngine.selectValues(
          html,
          'ul@li[1:3]!0@text',
        ),
        <String>['two', 'three'],
      );
      expect(
        LegadoSelectorEngine.applyRegexSpec('prefix 9876 suffix', r'##\d+###'),
        '9876',
      );
      expect(
        LegadoSelectorEngine.applyRegexSpec('no digits', r'##\d+###'),
        '',
      );
    });

    test('Rhino classifier ignores comments/JSON escapes and allows multiline importPackage', () {
      const multilineSnippet = '''@js:
var imp = new JavaImporter();
imp.importPackage(
    // comment with java.io.File
    Packages.java.lang,
    Packages.javax.crypto,
    Packages.javax.crypto.spec,
    Packages.java.util
);
with (imp) { "ok"; }''';
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'MultilineSafeRhino',
        'bookSourceUrl': 'https://example.invalid',
        'bookSourceComment': 'Previous crash log: java.net.SocketTimeoutException / java.io.File',
        'variableComment': 'Uses okhttp3 note in docs only',
        'searchUrl': '/s?q={{key}}',
        'ruleSearch': <String, Object?>{
          'bookList': 'li',
          'name': multilineSnippet,
          'bookUrl': 'a@href',
        },
      });
      final classification = LegadoSourceParser.classifySource(src, src.rawJson);
      expect(classification.compatibility, LegadoCompatibilityStatus.supported);
      expect(
        LegadoSourceParser.hasUnsupportedRhinoApi(multilineSnippet),
        isFalse,
      );

      final referencedCommentSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'CommentReferenced',
        'bookSourceUrl': 'https://example.invalid',
        'bookSourceComment': '<js>new java.io.File("/x")</js>',
        'searchUrl': '/s?q={{key}}',
        'ruleSearch': <String, Object?>{
          'bookList': 'li',
          'name': '@js:eval(String(source.bookSourceComment))',
          'bookUrl': 'a@href',
        },
      });
      expect(
        LegadoSourceParser.classifySource(
          referencedCommentSrc,
          referencedCommentSrc.rawJson,
        ).compatibility,
        LegadoCompatibilityStatus.unsupportedRhino,
      );
    });

    test('Rhino runtime extensions: JavaString 3/4-arg & valueOf, Cipher.doFinal 3-arg, Arrays.copyOf, ZEROBYTEPADDING, with(javaImport) fn', () async {
      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'RhinoExt',
        'bookSourceUrl': 'https://example.invalid',
      });
      final evaluator = LegadoRuleEvaluator(
        sourceId: 'rhino-ext',
        source: src,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final key24 = utf8.encode('123456789012345678901234');
      final iv8 = utf8.encode('12345678');
      final encrypted3Des = JsCryptoHelpers.encryptSymmetric(
        data: utf8.encode('abc'),
        key: key24,
        iv: iv8,
        transformation: 'DESede/CBC/ZEROBYTEPADDING',
      );
      final res = await evaluator.evaluateString(
        '',
        '''@js:
var imp = new JavaImporter(
  Packages.java.lang,
  Packages.javax.crypto,
  Packages.javax.crypto.spec,
  Packages.java.util
);
with (imp) {
  function dec3(b64) {
    var raw = Base64.getDecoder().decode(b64);
    var padded = Arrays.copyOf(raw, raw.length + 2);
    var kf = SecretKeyFactory.getInstance("DESede");
    var key = kf.generateSecret(new DESedeKeySpec(String("123456789012345678901234").getBytes()));
    var iv = IvParameterSpec(String("12345678").getBytes());
    var c = Cipher.getInstance("DESede/CBC/ZEROBYTEPADDING");
    c.init(2, key, iv);
    var plain = c.doFinal(padded, 0, raw.length);
    return String(plain, 0, plain.length, "UTF-8");
  }
  var sArr = Arrays.copyOf(["x", "y"], 4);
  var s4 = new String(String("hiZ").getBytes(), 0, 2, "UTF-8");
  dec3(${jsonEncode(base64.encode(encrypted3Des))}) + "|" + String.valueOf(sArr[3]) + "|" + s4 + "|" + (sArr.length);
}
''',
        baseUrl: 'https://example.invalid',
      );
      expect(res, 'abc|null|hi|4');
    });

    test('CryptoJS inline bundle bypasses shim & shim respects cfg.format (Hex)', () async {
      final evaluator = LegadoRuleEvaluator(
        sourceId: 'cryptojs-cfg',
        jsRuntimeFactory: createQjsSandboxRuntime,
        source: LegadoBookSource.fromJson(<String, Object?>{
          'bookSourceName': 'CryptoCfg',
          'bookSourceUrl': 'https://example.invalid',
        }),
      );

      final hexOut = await evaluator.evaluateString(
        '',
        '''@js:
var key = CryptoJS.enc.Utf8.parse("1234567890123456");
var iv = CryptoJS.enc.Utf8.parse("abcdef1234567890");
var enc = CryptoJS.AES.encrypt("hello-hex", key, {
  iv: iv,
  mode: CryptoJS.mode.CBC,
  padding: CryptoJS.pad.Pkcs7,
  format: CryptoJS.format.Hex
});
var hexStr = enc.toString();
var dec = CryptoJS.AES.decrypt(hexStr, key, {
  iv: iv,
  mode: CryptoJS.mode.CBC,
  padding: CryptoJS.pad.Pkcs7,
  format: CryptoJS.format.Hex
}).toString(CryptoJS.enc.Utf8);
(/^[0-9a-f]+\$/i.test(hexStr)) + "|" + dec;
''',
        baseUrl: 'https://example.invalid',
      );
      expect(hexOut, 'true|hello-hex');

      final inlineOut = await evaluator.evaluateString(
        '',
        '''@js:
var CryptoJS = CryptoJS || (function() {
  return { lib: { BlockCipherMode: { extend: function() { return { marker: "inline-ok" }; } } } };
})();
CryptoJS.lib.BlockCipherMode.extend().marker;
''',
        baseUrl: 'https://example.invalid',
      );
      expect(inlineOut, 'inline-ok');
    });

    test('Jsoup Elements/Java list methods & Response.headers(name) & __blocksToElements td/tr', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(() async {
        await for (final req in server) {
          req.response.headers.set('X-Trace', 'trace-99');
          req.response.write('<div id="p"><a href="/u1">A</a><span>B</span></div>');
          await req.response.close();
        }
      }());
      final base = 'http://127.0.0.1:${server.port}';
      final client = SourceHttpClient();
      addTearDown(client.close);
      final evaluator = LegadoRuleEvaluator(
        sourceId: 'jsoup-list',
        jsRuntimeFactory: createQjsSandboxRuntime,
        source: LegadoBookSource.fromJson(<String, Object?>{
          'bookSourceName': 'JsoupList',
          'bookSourceUrl': base,
        }),
        httpClient: client,
      );

      const html = '''
<table><tbody>
  <tr class="row"><td class="c1">T0</td><td class="c2">T1</td></tr>
</tbody></table>
<div id="items"><b>0</b><b>1</b><b>2</b><b>3</b></div>''';
      final jsOut = await evaluator.evaluateString(
        html,
        '''@js:
var doc = org.jsoup.Jsoup.parse(result);
var texts = doc.select('#items b').eachText();
var first = texts.get(0);
var has2 = texts.contains('2');
var attrs = doc.select('tr.row td').eachAttr('class');
var bs = doc.select('#items b');
var rem0 = bs.remove(0).text();
bs.subList(0, 1).clear();
var afterRem = bs.size() + ':' + bs.get(0).text() + ':' + bs.contains(bs.get(0));
var resp = org.jsoup.Jsoup.connect('$base/p').header('Accept', 'text/html').execute();
var hdrList = resp.headers('x-trace');
var strList = java.getStringList('#items b@text');
var domEls = java.getElements('tr.row td');
[first, texts.size(), has2, attrs.get(1), rem0, afterRem, hdrList.size() + ':' + hdrList.get(0), strList.size() + ':' + strList.get(2) + ':' + strList.contains('2'), domEls.get(0).tagName() + ':' + domEls.get(1).text()].join('|');
''',
        baseUrl: base,
      );
      expect(jsOut, '0|4|true|c2|0|2:2:true|1:trace-99|4:2:true|td:T1');
    });

    test('Rule evaluator: @get:{l}◎@get:{g}, a[href*="{{...}}"], 3-arg java.getString, var precedence, base64Decode gbk, @js trailing ##, conn chains, ES6 methods & IIFEs', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(() async {
        await for (final req in server) {
          req.response.write('ajax:${req.uri.path}');
          await req.response.close();
        }
      }());
      final base = 'http://127.0.0.1:${server.port}';
      final client = SourceHttpClient();
      addTearDown(client.close);
      final evaluator = LegadoRuleEvaluator(
        sourceId: 'eval-fixes',
        jsRuntimeFactory: createQjsSandboxRuntime,
        source: LegadoBookSource.fromJson(<String, Object?>{
          'bookSourceName': 'EvalFixes',
          'bookSourceUrl': base,
        }),
        httpClient: client,
      );
      final session = LegadoEvalSession()
        ..bookVars['l'] = 'Ch99'
        ..bookVars['g'] = '2026'
        ..bookVars['shared'] = 'bookVal'
        ..chapterVars['shared'] = 'chapterVal'
        ..javaVars['shared'] = 'javaVal';

      expect(
        await evaluator.evaluateString(
          '<div class="x"></div>',
          '@get:{l}◎@get:{g}',
          baseUrl: base,
          session: session,
        ),
        'Ch99◎2026',
      );
      expect(
        await evaluator.evaluateString(
          '{"id":"42"}',
          'a[href*="{{@.id}}"]',
          baseUrl: base,
          session: session,
        ),
        '',
      );
      expect(
        await evaluator.evaluateString(
          '<a href="/item/42">Target</a>',
          r'a[href*="{{java.get("shared")}}"]',
          baseUrl: base,
          session: LegadoEvalSession()..javaVars['shared'] = '42',
        ),
        'Target',
      );

      final gbkB64 = base64.encode(const <int>[0xD6, 0xD0, 0xCE, 0xC4]);
      const sampleHtml = '<div id="wrap"><a href="/sub/page">Go</a></div>';
      final jsMisc = await evaluator.evaluateString(
        sampleHtml,
        '''@js:
var el = org.jsoup.Jsoup.parse(result).selectFirst('#wrap');
var resolvedUrl = java.getString('a@href', el, true);
var shadow1 = java.get('shared');
java.put('shared', 'newJava');
var gbkDec = java.base64Decode('$gbkB64', 'gbk');
var cond = false;
var api = {
  load(p) {
    return java.ajax(p);
  }
};
var conn = org.jsoup.Jsoup.connect('$base/conn').header('X-A', '1');
var connBody = conn.header('X-B', '2').get().text();
var iife1 = (function() { return api.load('/i1'); })();
var iife2 = (() => java.ajax('/i2'))();
var prefix = [resolvedUrl, shadow1, gbkDec, connBody, iife1, iife2].join('|');
if (cond) {
  prefix = 'bad';
} else prefix = prefix + 'REMOVE_ME';
prefix;
##REMOVE_ME''',
        baseUrl: '$base/base/',
        session: session,
      );
      expect(
        jsMisc,
        '$base/sub/page|javaVal|中文|ajax:/conn|ajax:/i1|ajax:/i2',
      );
      final elseRewrite = LegadoJsAsyncRewriter.rewrite(
        body: 'if (false) { java.ajax("/x"); } else "no"',
      );
      expect(elseRewrite.isAsync, isTrue);
      expect(elseRewrite.body, isNot(contains('return (else')));
    });

    test('Provider: shared-URL chapterVars isolation by index, enabledCookieJar:false bypass, and GBK percent data: URL', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final receivedCookieHeaders = <String>[];
      unawaited(() async {
        await for (final req in server) {
          final cookieHdr = req.headers.value(HttpHeaders.cookieHeader) ?? '';
          receivedCookieHeaders.add('${req.uri.path}=$cookieHdr');
          if (req.uri.path == '/setcookie') {
            req.response.cookies.add(Cookie('sid', 'secret123')..path = '/');
            req.response.write('<ul><li><a href="/shared">c0</a></li><li><a href="/shared">c1</a></li></ul>');
          } else if (req.uri.path == '/shared') {
            req.response.write('<div id="body">ok</div>');
          } else {
            req.response.write('<p>empty</p>');
          }
          await req.response.close();
        }
      }());
      final base = 'http://127.0.0.1:${server.port}';

      // 1. CookieJar disabled on source must not persist or send Set-Cookie cookies.
      final noCookieClient = SourceHttpClient();
      addTearDown(noCookieClient.close);
      final noCookieSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'NoCookie',
        'bookSourceUrl': base,
        'enabledCookieJar': false,
        'ruleToc': <String, Object?>{
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '#body@text',
        },
      });
      final noCookieProvider = LegadoCompatProvider(
        providerId: 'no-cookie',
        source: noCookieSrc,
        httpClient: noCookieClient,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      await noCookieProvider.getToc('$base/setcookie');
      await noCookieProvider.getChapterContent(
        ChapterMeta(
          bookId: 'b',
          chapterIndex: 0,
          title: 'c0',
          url: '$base/shared',
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      expect(receivedCookieHeaders, <String>['/setcookie=', '/shared=']);

      // 2. Two chapters sharing identical URL retain distinct chapterVars by index.
      final sharedClient = SourceHttpClient();
      addTearDown(sharedClient.close);
      final sharedSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'SharedUrlChVars',
        'bookSourceUrl': base,
        'ruleToc': <String, Object?>{
          'chapterList': 'li',
          'chapterName': '@js:var t = org.jsoup.Jsoup.parse(result).text(); chapter.putVariable("token", "tok_" + t); t',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '@js:chapter.getVariable("token") + "|" + java.get("token")',
        },
      });
      final sharedProvider = LegadoCompatProvider(
        providerId: 'shared-vars',
        source: sharedSrc,
        httpClient: sharedClient,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final toc = await sharedProvider.getToc('$base/setcookie');
      expect(toc.chapters.length, 2);
      final ch0 = await sharedProvider.getChapterContent(toc.chapters[0]);
      final ch1 = await sharedProvider.getChapterContent(toc.chapters[1]);
      expect(ch0.content.rawText, 'tok_c0|tok_c0');
      expect(ch1.content.rawText, 'tok_c1|tok_c1');

      // 3. GBK percent-encoded & literal data: URL.
      final gbkDataSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'GbkDataUrl',
        'bookSourceUrl': 'https://offline.invalid',
        'searchUrl': 'data:text/html;charset=gbk,%3Cdiv%20class%3D%22b%22%3E%3Ca%20href%3D%22data%3Atext%2Fplain%3Bcharset%3Dgbk%2C%25D6%25D0%25CE%25C4%22%3E%D6%D0%CE%C4%CA%E9%3C%2Fa%3E%3C%2Fdiv%3E',
        'ruleSearch': <String, Object?>{
          'bookList': 'div.b',
          'name': 'a@text',
          'bookUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '@js:result',
        },
      });
      final gbkProvider = LegadoCompatProvider(
        providerId: 'gbk-data',
        source: gbkDataSrc,
        httpClient: sharedClient,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final gbkSearch = await gbkProvider.search('ignored');
      expect(gbkSearch.items.single.title, '中文书');
      expect(
        gbkSearch.items.single.bookUrl,
        'data:text/plain;charset=gbk,%D6%D0%CE%C4',
      );
      final gbkContent = await gbkProvider.getChapterContent(
        ChapterMeta(
          bookId: 'gbk',
          chapterIndex: 0,
          title: 'ch0',
          url: gbkSearch.items.single.bookUrl,
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      expect(gbkContent.content.rawText, '中文');
      final gbkLiteralContent = await gbkProvider.getChapterContent(
        ChapterMeta(
          bookId: 'gbk2',
          chapterIndex: 0,
          title: 'ch1',
          url: 'data:text/plain;charset=gbk,中文',
          updatedAt: DateTime.now().toUtc(),
        ),
      );
      expect(gbkLiteralContent.content.rawText, '中文');
    });

    test('exposes & syncs full book.* metadata in JS, Mustache, session, and across detail -> toc -> content', () async {
      final session = LegadoEvalSession(
        bookName: '合成测试书',
        bookUrl: 'https://example.invalid/book/1',
        tocUrl: 'https://example.invalid/toc/1',
        bookAuthor: '初始作者',
        bookKind: '科幻,连载',
        bookIntro: '初始简介',
        bookCoverUrl: 'https://example.invalid/c1.png',
        bookCustomIntro: '初始自定义简介',
        bookLastChapterName: '第10章 终局',
        bookCanUpdate: true,
        bookVariable: '{"tag":"v1"}',
        chapterTitle: '第1章 启航',
        chapterIndex: 0,
        chapterUrl: 'https://example.invalid/ch/1',
        totalChapterNum: 10,
      );
      final evaluator = LegadoRuleEvaluator(
        sourceId: 'book-meta-eval',
        jsRuntimeFactory: createQjsSandboxRuntime,
        source: LegadoBookSource.fromJson(<String, Object?>{
          'bookSourceName': 'BookMetaSource',
          'bookSourceUrl': 'https://example.invalid',
          'bookSourceType': 0,
        }),
      );

      final jsOut = await evaluator.evaluateString(
        '',
        '''
<js>
const initial = {
  author: book.author,
  kind: book.kind,
  intro: book.intro,
  coverUrl: book.coverUrl,
  customIntro: book.customIntro,
  lastChapterName: book.lastChapterName,
  canUpdate: book.canUpdate,
  canUpdateFn: book.getCanUpdate(),
  canUpdateType: typeof book.canUpdate,
};
book.customIntro = "脚本更新自定义简介";
book.intro = "脚本更新简介";
book.author = "新作者";
book.kind = "悬疑,完结";
book.coverUrl = "https://example.invalid/c2.png";
book.lastChapterName = "第11章 番外";
book.canUpdate = false;
JSON.stringify(initial);
</js>
''',
        baseUrl: 'https://example.invalid',
        session: session,
      );

      final decoded = jsonDecode(jsOut) as Map<String, dynamic>;
      expect(decoded['author'], '初始作者');
      expect(decoded['kind'], '科幻,连载');
      expect(decoded['intro'], '初始简介');
      expect(decoded['coverUrl'], 'https://example.invalid/c1.png');
      expect(decoded['customIntro'], '初始自定义简介');
      expect(decoded['lastChapterName'], '第10章 终局');
      expect(decoded['canUpdate'], isTrue);
      expect(decoded['canUpdateFn'], isTrue);
      expect(decoded['canUpdateType'], 'boolean');

      // Session sees all JS mutations from previous stage.
      expect(session.bookCustomIntro, '脚本更新自定义简介');
      expect(session.bookIntro, '脚本更新简介');
      expect(session.bookAuthor, '新作者');
      expect(session.bookKind, '悬疑,完结');
      expect(session.bookCoverUrl, 'https://example.invalid/c2.png');
      expect(session.bookLastChapterName, '第11章 番外');
      expect(session.bookCanUpdate, isFalse);

      // Mustache template resolves all {{book.*}} placeholders (and coexists with <first,next>).
      final mustacheOut = await evaluator.evaluateString(
        '',
        '<first,next>|{{book.name}}|{{book.author}}|{{book.kind}}|{{book.intro}}|{{book.coverUrl}}|{{book.customIntro}}|{{book.lastChapterName}}|{{book.canUpdate}}|{{book.bookUrl}}|{{book.tocUrl}}|{{book.variable}}|{{book.durChapterTitle}}',
        baseUrl: 'https://example.invalid',
        page: 2,
        session: session,
      );
      expect(
        mustacheOut,
        'next|合成测试书|新作者|悬疑,完结|脚本更新简介|https://example.invalid/c2.png|脚本更新自定义简介|第11章 番外|false|https://example.invalid/book/1|https://example.invalid/toc/1|{"tag":"v1"}|第1章 启航',
      );

      // setCanUpdate(true) restores boolean true in session and mustache.
      final toggled = await evaluator.evaluateString(
        '',
        '<js>book.setCanUpdate(true); book.canUpdate</js>',
        baseUrl: 'https://example.invalid',
        session: session,
      );
      expect(toggled, 'true');
      expect(session.bookCanUpdate, isTrue);

      // Loopback HTTP server for Provider E2E lifecycle:
      // 1) search redirect -> _tryExtractRedirectDetailSearchItem -> getToc
      // 2) getBookDetail(bookA) -> getToc -> getChapterContent
      // 3) getBookDetail(bookB) resets bookA metadata/canUpdate/customIntro
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(() async {
        await for (final req in server) {
          final path = req.uri.path;
          if (path == '/search-redir') {
            if (req.uri.queryParameters['q'] == 'list') {
              req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
              req.response.write('<ul><li class="row"><a href="/book/b">星港测试书B</a></li></ul>');
              await req.response.close();
              continue;
            }
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/book/a');
            await req.response.close();
            continue;
          }
          req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
          if (path == '/book/a') {
            req.response.write('''
<html><body>
  <h1 class="name">云帆测试书A</h1>
  <span class="author">作者Alpha</span>
  <span class="kind">玄幻,连载</span>
  <div class="intro">第一本书的合成简介。</div>
  <img class="cover" src="/img/a.jpg"/>
  <span class="latest">第2章 破晓</span>
  <a id="toc" href="/toc/a">目录</a>
</body></html>
''');
          } else if (path == '/toc/a') {
            req.response.write('''
<ul id="list">
  <li><a href="/ch/a1">第一章 起点</a></li>
</ul>
''');
          } else if (path == '/ch/a1') {
            req.response.write('<div id="cnt">正文内容A</div>');
          } else if (path == '/book/b') {
            req.response.write('''
<html><body>
  <h1 class="name">星港测试书B</h1>
  <span class="author">作者Beta</span>
  <span class="kind">都市</span>
  <div class="intro">第二本书的合成简介。</div>
  <img class="cover" src="/img/b.jpg"/>
  <span class="latest">第1章 初遇</span>
  <a id="toc" href="/toc/b">目录</a>
</body></html>
''');
          } else if (path == '/toc/b') {
            req.response.write('''
<ul id="list">
  <li><a href="/ch/b1">第一章 换书</a></li>
</ul>
''');
          } else if (path == '/ch/b1') {
            req.response.write('<div id="cnt">正文内容B</div>');
          } else if (path == '/explore-list') {
            req.response.write('<ul><li class="row"><a href="/book/b">星港测试书B</a></li></ul>');
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        }
      }());

      final base = 'http://127.0.0.1:${server.port}';
      final client = SourceHttpClient();
      addTearDown(client.close);

      final src = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'BookMetaE2E',
        'bookSourceUrl': base,
        'bookSourceType': 0,
        'searchUrl': '/search-redir?q={{key}}',
        'exploreUrl': '精选::/explore-list',
        'ruleSearch': <String, Object?>{
          'bookList': 'li.row',
          'name': 'a@text',
          'bookUrl': 'a@href',
        },
        'ruleBookInfo': <String, Object?>{
          'name': 'h1.name@text',
          'author': 'span.author@text',
          'kind': 'span.kind@text',
          'intro': 'div.intro@text',
          'coverUrl': 'img.cover@src',
          'lastChapter': 'span.latest@text',
          'tocUrl': 'a#toc@href<js>result + "?k=" + encodeURIComponent(book.kind)</js>',
        },
        'ruleToc': <String, Object?>{
          'preUpdateJs': '''
if (book.name === "云帆测试书A") {
  book.customIntro = "来自TOC的自定义简介:" + book.author + "|" + book.kind;
  book.canUpdate = false;
}
''',
          'chapterList': '#list li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '''
#cnt@text
<js>
[
  result,
  book.author,
  book.kind,
  book.intro,
  book.coverUrl,
  book.customIntro,
  book.lastChapterName,
  String(book.canUpdate),
  "{{book.author}}",
  "{{book.kind}}",
  "{{book.customIntro}}",
  "{{book.canUpdate}}"
].join("|");
</js>
''',
        },
      });

      final provider = LegadoCompatProvider(
        providerId: 'book-meta-e2e',
        source: src,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
        rateLimitMsOverride: 0,
      );

      // Redirect search fallback syncs book.* metadata directly into provider session.
      final redirSearch = await provider.search('云帆');
      expect(redirSearch.items.single.title, '云帆测试书A');
      expect(redirSearch.items.single.author, '作者Alpha');
      expect(redirSearch.items.single.kind, '玄幻,连载');
      expect(redirSearch.items.single.latestChapterTitle, '第2章 破晓');
      expect(redirSearch.items.single.coverUrl, '$base/img/a.jpg');

      // Calling getToc immediately after redirect search preserves synced book.* fields.
      final tocAfterRedir = await provider.getToc('$base/toc/a');
      final contentAfterRedir = await provider.getChapterContent(tocAfterRedir.chapters.single);
      expect(
        contentAfterRedir.content.rawText,
        '正文内容A|作者Alpha|玄幻,连载|第一本书的合成简介。|$base/img/a.jpg|来自TOC的自定义简介:作者Alpha|玄幻,连载|第2章 破晓|false|作者Alpha|玄幻,连载|来自TOC的自定义简介:作者Alpha|玄幻,连载|false',
      );

      // Full detail -> toc -> content for book A.
      final detailA = await provider.getBookDetail('$base/book/a');
      expect(detailA.detail.tocUrl, '$base/toc/a?k=${Uri.encodeComponent("玄幻,连载")}');
      final tocA = await provider.getToc(detailA.detail.tocUrl);
      final contentA = await provider.getChapterContent(tocA.chapters.single);
      expect(
        contentA.content.rawText,
        '正文内容A|作者Alpha|玄幻,连载|第一本书的合成简介。|$base/img/a.jpg|来自TOC的自定义简介:作者Alpha|玄幻,连载|第2章 破晓|false|作者Alpha|玄幻,连载|来自TOC的自定义简介:作者Alpha|玄幻,连载|false',
      );

      // Switching bookUrl in getBookDetail resets bookA metadata, customIntro, and canUpdate=true.
      final detailB = await provider.getBookDetail('$base/book/b');
      expect(detailB.detail.author, '作者Beta');
      expect(detailB.detail.kind, '都市');
      final tocB = await provider.getToc(detailB.detail.tocUrl);
      final contentB = await provider.getChapterContent(tocB.chapters.single);
      expect(
        contentB.content.rawText,
        '正文内容B|作者Beta|都市|第二本书的合成简介。|$base/img/b.jpg||第1章 初遇|true|作者Beta|都市||true',
      );

      // Re-populate bookA (customIntro & canUpdate=false), then verify explore() resets book state.
      await provider.getBookDetail('$base/book/a');
      await provider.getToc('$base/toc/a');
      final cats = await provider.getExploreCategories();
      final expRes = await provider.explore(cats.categories.single);
      expect(expRes.items.single.title, '星港测试书B');
      final tocAfterExplore = await provider.getToc('$base/toc/b');
      final contentAfterExplore = await provider.getChapterContent(tocAfterExplore.chapters.single);
      expect(
        contentAfterExplore.content.rawText,
        '正文内容B|||||||true||||true',
      );

      // Re-populate bookA again, then verify non-redirect search() resets book state.
      await provider.getBookDetail('$base/book/a');
      await provider.getToc('$base/toc/a');
      final listSearch = await provider.search('list');
      expect(listSearch.items.single.title, '星港测试书B');
      final tocAfterListSearch = await provider.getToc('$base/toc/b');
      final contentAfterListSearch = await provider.getChapterContent(tocAfterListSearch.chapters.single);
      expect(
        contentAfterListSearch.content.rawText,
        '正文内容B|||||||true||||true',
      );

      // Verify ruleBookInfo.init mutating book.* populates empty detail rules and flows to TOC/Content.
      final initDataSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'InitBookMeta',
        'bookSourceUrl': 'https://offline.invalid',
        'bookSourceType': 0,
        'ruleBookInfo': <String, Object?>{
          'init': '''
@js:
book.name = "初始化书名";
book.author = "初始化作者";
book.kind = "初始化分类";
book.intro = "初始化简介";
book.coverUrl = "https://offline.invalid/init-cover.jpg";
book.lastChapterName = "第99章 终";
book.customIntro = "初始化自定义";
book.tocUrl = 'data:text/html;charset=utf-8,<ul><li><a href="data:text/plain;charset=utf-8,正文Init">C1</a></li></ul>';
book.canUpdate = false;
book.putVariable("v", "val1");
result;
''',
        },
        'ruleToc': <String, Object?>{
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '{{result}}|{{book.name}}|{{book.author}}|{{book.kind}}|{{book.intro}}|{{book.coverUrl}}|{{book.customIntro}}|{{book.lastChapterName}}|{{book.canUpdate}}|{{book.variable}}',
        },
      });
      final initProvider = LegadoCompatProvider(
        providerId: 'init-book-meta',
        source: initDataSrc,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final initDetail = await initProvider.getBookDetail(
        'data:text/html;charset=utf-8,<div>stub</div>',
      );
      expect(initDetail.detail.title, '初始化书名');
      expect(initDetail.detail.author, '初始化作者');
      expect(initDetail.detail.kind, '初始化分类');
      expect(initDetail.detail.intro, '初始化简介');
      expect(initDetail.detail.coverUrl, 'https://offline.invalid/init-cover.jpg');
      expect(initDetail.detail.latestChapterTitle, '第99章 终');
      final initToc = await initProvider.getToc(initDetail.detail.tocUrl);
      final initContent = await initProvider.getChapterContent(initToc.chapters.single);
      expect(
        initContent.content.rawText,
        '正文Init|初始化书名|初始化作者|初始化分类|初始化简介|https://offline.invalid/init-cover.jpg|初始化自定义|第99章 终|false|{"v":"val1"}',
      );
    });

    test('hardens book.* edge cases: ## in mustache values, variable sync, headers/URLs, same-book refresh, and direct getToc -> getBookDetail reset', () async {
      // 1. Mustache {{book.intro}} containing `##` is preserved verbatim without false regex split,
      //    while trailing `##...##...` on the template rule itself still runs.
      final hashSession = LegadoEvalSession(
        bookAuthor: '作者：张三',
        bookIntro: '第一段##保留双井号##第二段',
        bookCustomIntro: '自定义##保留',
        bookVariable: '{"tag":"v1"}',
      );
      const evalr = LegadoRuleEvaluator(
        sourceId: 'book-edge',
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      expect(
        await evalr.evaluateString(
          '',
          '{{book.intro}}',
          baseUrl: 'https://example.invalid',
          session: hashSession,
        ),
        '第一段##保留双井号##第二段',
      );
      expect(
        await evalr.evaluateList(
          '',
          '{{book.customIntro}}',
          baseUrl: 'https://example.invalid',
          session: hashSession,
        ),
        <String>['自定义##保留'],
      );
      expect(
        await evalr.evaluateString(
          '',
          '{{book.author}}##^作者：##',
          baseUrl: 'https://example.invalid',
          session: hashSession,
        ),
        '张三',
      );

      // 2. Bidirectional book.variable / putVariable / getVariable sync.
      final varSyncOut = await evalr.evaluateString(
        '',
        '''
<js>
const initialTag = book.getVariable("tag");
book.putVariable("extra", "v2");
const mergedVar = book.variable;
JSON.stringify({ initialTag, mergedVar });
</js>
''',
        baseUrl: 'https://example.invalid',
        session: hashSession,
      );
      final varDecoded = jsonDecode(varSyncOut) as Map<String, dynamic>;
      expect(varDecoded['initialTag'], 'v1');
      expect(
        jsonDecode(varDecoded['mergedVar'] as String),
        <String, Object?>{'tag': 'v1', 'extra': 'v2'},
      );
      expect(
        jsonDecode(
          await evalr.evaluateString(
            '',
            '{{book.variable}}',
            baseUrl: 'https://example.invalid',
            session: hashSession,
          ),
        ),
        <String, Object?>{'tag': 'v1', 'extra': 'v2'},
      );
      final clearedOut = await evalr.evaluateString(
        '',
        '<js>book.variable = ""; book.variable;</js>',
        baseUrl: 'https://example.invalid',
        session: hashSession,
      );
      expect(clearedOut, '');
      expect(hashSession.bookVars, isEmpty);

      // 3. evaluateHeaders & parseUrlSpecAsync interpolation with book.author / book.kind (including spaces & CJK).
      final hdrUrlSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'HdrUrlBookMeta',
        'bookSourceUrl': 'https://example.invalid',
        'bookSourceType': 0,
        'header': jsonEncode(<String, String>{
          'X-Book-Author': '{{book.author}}',
          'X-Book-Kind': '{{book.kind}}',
        }),
      });
      final hdrEvaluator = LegadoRuleEvaluator(
        sourceId: 'book-hdr-url',
        source: hdrUrlSrc,
        jsRuntimeFactory: createQjsSandboxRuntime,
      );
      final urlSession = LegadoEvalSession(
        bookAuthor: 'Author Alpha',
        bookKind: '玄幻,连载',
      );
      final headers = await hdrEvaluator.evaluateHeaders(
        baseUrl: 'https://example.invalid',
        session: urlSession,
      );
      expect(headers['X-Book-Author'], 'Author Alpha');
      expect(headers['X-Book-Kind'], '玄幻,连载');

      final reqSpec = await hdrEvaluator.parseUrlSpecAsync(
        '/api/toc?author={{book.author}}&kind={{book.kind}}',
        baseUrl: 'https://example.invalid',
        defaultHeaders: headers,
        session: urlSession,
      );
      expect(
        reqSpec.url,
        'https://example.invalid/api/toc?author=Author%20Alpha&kind=%E7%8E%84%E5%B9%BB,%E8%BF%9E%E8%BD%BD',
      );
      expect(reqSpec.headers['X-Book-Author'], 'Author Alpha');

      // 4. Loopback provider edge cases:
      //    a) redirect search evaluates kind before tocUrl (syncing full ?k=... into session.tocUrl)
      //    b) direct getToc (when _bookUrl is empty) followed by getBookDetail resets stale book state
      //    c) re-fetching getBookDetail on same bookUrl resets stale preUpdateJs customIntro/canUpdate
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requestedTocQueries = <String>[];
      unawaited(() async {
        await for (final req in server) {
          final path = req.uri.path;
          if (path == '/redir-search') {
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/book/1');
            await req.response.close();
            continue;
          }
          req.response.headers.contentType = ContentType('text', 'html', charset: 'utf-8');
          if (path == '/book/1') {
            req.response.write('''
<html><body>
  <h1 class="n">书名一</h1>
  <span class="a">作者一</span>
  <span class="k">奇幻</span>
  <a id="t" href="/toc/1">目录</a>
</body></html>
''');
          } else if (path == '/book/2') {
            req.response.write('''
<html><body>
  <h1 class="n">书名二</h1>
  <a id="t" href="/toc/2">目录</a>
</body></html>
''');
          } else if (path == '/toc/1' || path == '/toc/2') {
            requestedTocQueries.add('$path?${req.uri.query}');
            req.response.write('<ul><li><a href="/ch/1">第一章</a></li></ul>');
          } else if (path == '/ch/1') {
            req.response.write('<div id="c">正文</div>');
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        }
      }());

      final base = 'http://127.0.0.1:${server.port}';
      final client = SourceHttpClient();
      addTearDown(client.close);
      final edgeSrc = LegadoBookSource.fromJson(<String, Object?>{
        'bookSourceName': 'EdgeProvider',
        'bookSourceUrl': base,
        'bookSourceType': 0,
        'searchUrl': '/redir-search?q={{key}}',
        'ruleSearch': <String, Object?>{
          'bookList': 'li.missing',
          'name': 'a@text',
          'bookUrl': 'a@href',
        },
        'ruleBookInfo': <String, Object?>{
          'name': 'h1.n@text',
          'author': 'span.a@text',
          'kind': 'span.k@text',
          'tocUrl': 'a#t@href<js>result + "?k=" + encodeURIComponent(book.kind)</js>',
        },
        'ruleToc': <String, Object?>{
          'preUpdateJs': '''
if (book.name === "" || book.name === "书名一") {
  book.customIntro = "toc-custom";
  book.canUpdate = false;
  book.putVariable("fromToc", "1");
}
''',
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': <String, Object?>{
          'content': '#c@text\n<js>[result, book.author, book.kind, book.customIntro, String(book.canUpdate), book.getVariable("fromToc"), book.tocUrl].join("|")</js>',
        },
      });

      final provider = LegadoCompatProvider(
        providerId: 'edge-provider',
        source: edgeSrc,
        httpClient: client,
        jsRuntimeFactory: createQjsSandboxRuntime,
        rateLimitMsOverride: 0,
      );

      // b) Direct getToc before any getBookDetail mutates customIntro/canUpdate/bookVars,
      //    then getBookDetail(book2) must reset all of them!
      final standaloneToc = await provider.getToc('$base/toc/1');
      final standaloneContent = await provider.getChapterContent(standaloneToc.chapters.single);
      expect(
        standaloneContent.content.rawText,
        '正文|||toc-custom|false|1|$base/toc/1',
      );

      final detail2 = await provider.getBookDetail('$base/book/2');
      expect(detail2.detail.author, '');
      expect(detail2.detail.kind, isNull);
      final toc2 = await provider.getToc(detail2.detail.tocUrl);
      final content2 = await provider.getChapterContent(toc2.chapters.single);
      expect(
        content2.content.rawText,
        '正文||||true||$base/toc/2?k=',
      );

      // a) Redirect search evaluates kind BEFORE tocUrl, syncing full tocUrl into session.
      final redir = await provider.search('书名一');
      expect(redir.items.single.kind, '奇幻');
      final chFromRedir = await provider.getChapterContent(
        ChapterMeta(
          bookId: 'r',
          chapterIndex: 0,
          title: 'c',
          url: '$base/ch/1',
          updatedAt: DateTime.utc(2026),
        ),
      );
      expect(
        chFromRedir.content.rawText,
        '正文|作者一|奇幻||true||$base/toc/1?k=${Uri.encodeComponent("奇幻")}',
      );

      // c) Re-fetch getBookDetail on the same bookUrl after getToc set customIntro/canUpdate=false:
      //    same-book refresh resets customIntro & canUpdate=true before ruleBookInfo runs.
      await provider.getToc('$base/toc/1');
      await provider.getBookDetail('$base/book/1');
      final afterRefresh = await provider.getChapterContent(
        ChapterMeta(
          bookId: 'r2',
          chapterIndex: 0,
          title: 'c',
          url: '$base/ch/1',
          updatedAt: DateTime.utc(2026),
        ),
      );
      expect(
        afterRefresh.content.rawText,
        '正文|作者一|奇幻||true|1|$base/toc/1?k=${Uri.encodeComponent("奇幻")}',
      );

      // d) Failed getBookDetail does not leave stale book1 state behind.
      await expectLater(
        () => provider.getBookDetail('$base/missing-404'),
        throwsA(isA<NetworkFailure>()),
      );
      final afterFailed = await provider.getChapterContent(
        ChapterMeta(
          bookId: 'r3',
          chapterIndex: 0,
          title: 'c',
          url: '$base/ch/1',
          updatedAt: DateTime.utc(2026),
        ),
      );
      expect(afterFailed.content.rawText, '正文||||true||');
      expect(requestedTocQueries, <String>['/toc/1?', '/toc/2?k=', '/toc/1?']);
    });
  });
}
