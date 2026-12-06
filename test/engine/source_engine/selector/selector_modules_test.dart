import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/engine/source_engine/parsing/legado_selector_engine.dart';
import 'package:pureread/engine/source_engine/parsing/selector/selector_cache_pool.dart';
import 'package:pureread/engine/source_engine/parsing/selector/selector_expression_lexer.dart';
import 'package:pureread/engine/source_engine/parsing/selector/selector_json_eval.dart';
import 'package:pureread/engine/source_engine/parsing/selector/selector_regex_template_eval.dart';
import 'package:pureread/engine/source_engine/parsing/selector/selector_step_filter.dart';

void main() {
  group('Selector modular unit tests', () {
    setUp(LegadoSelectorEngine.clearCaches);
    tearDown(LegadoSelectorEngine.clearCaches);

    test('SelectorCachePool enforces entry and byte-size LRU bounds', () {
      final byteCache = ByteBoundedEngineLruCache<String, String>(
        maxEntries: 4,
        maxTotalChars: 10,
        sizeOf: (v) => v.length,
      );
      byteCache.getOrPut('a', () => '12345');
      byteCache.getOrPut('b', () => '67890');
      expect(byteCache.length, 2);
      // Touch 'a' so 'b' becomes LRU, then insert 4 chars forcing eviction of 'b'.
      expect(byteCache.getOrPut('a', () => 'miss'), '12345');
      byteCache.getOrPut('c', () => 'abcd');
      expect(byteCache.length, 2);
      expect(byteCache.getOrPut('a', () => 'miss'), '12345');
      expect(byteCache.getOrPut('b', () => 'recomputed'), 'recomputed');
    });

    test('SelectorExpressionLexer & SelectorStepFilter handle slices and combinators', () {
      expect(
        SelectorExpressionLexer.splitTopLevel(
          'a[title="x||y"]||b&&c[0]',
          '||',
        ),
        <String>['a[title="x||y"]', 'b&&c[0]'],
      );
      expect(
        SelectorExpressionLexer.splitTrailingRegex(
          'div.title@text##（(.*?)）##\$1###',
        ),
        (selectorPart: 'div.title@text', regexSpec: r'（(.*?)）##$1###'),
      );

      final parsed = SelectorStepFilterParser.parseLegadoStep('li[0:3]!1');
      expect(parsed.selector, 'li');
      expect(parsed.filters, hasLength(2));
      var items = <String>['a', 'b', 'c', 'd', 'e'];
      for (final f in parsed.filters) {
        items = f.apply(items);
      }
      expect(items, <String>['a', 'c', 'd']);
    });

    test('SelectorJsonEval detects containers and unpacks array elements', () {
      const payload = '{"data":{"list":[{"id":1},{"id":2}]},"ok":true}';
      expect(SelectorJsonEval.isJsonContainer(payload), isTrue);
      expect(SelectorJsonEval.isJsonContainer('<html></html>'), isFalse);
      expect(
        SelectorJsonEval.selectJsonElements(payload, r'$.data.list'),
        <String>['{"id":1}', '{"id":2}'],
      );
      expect(
        SelectorJsonEval.selectJsonPath(payload, r'$.ok'),
        <String>['true'],
      );
    });

    test('SelectorRegexTemplateEval translates flags, expands captures, and interpolates', () {
      final re = SelectorRegexTemplateEval.compileLegadoRegex(r'(?is)a.+?b');
      expect(re, isNotNull);
      expect(re!.hasMatch('A\nhello\nB'), isTrue);

      final encoded = SelectorRegexTemplateEval.encodeRegexMatch(<String>[
        'full',
        'ch1',
        'Title',
      ]);
      expect(SelectorRegexTemplateEval.isRegexMatchEnvelope(encoded), isTrue);
      expect(SelectorRegexTemplateEval.decodeRegexMatch(encoded), <String>[
        'full',
        'ch1',
        'Title',
      ]);
      expect(
        SelectorRegexTemplateEval.expandCaptureGroups(
          r'/$1?t=$2',
          const <String>['full', 'ch1', 'Title'],
        ),
        '/ch1?t=Title',
      );
      expect(
        LegadoSelectorEngine.interpolateTemplate(
          'https://example.com/<first,p{{page}}>.html?q={{key}}&n={{\$.name}}',
          key: 'hero',
          page: 2,
          contextInput: '{"name":"book"}',
        ),
        'https://example.com/p2.html?q=hero&n=book',
      );
    });
  });
}
