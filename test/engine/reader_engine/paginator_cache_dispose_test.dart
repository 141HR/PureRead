import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/reader_engine/reader_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TextPainterMetricsCache bounded LRU & dispose', () {
    test('dispose releases TextPainter idempotently', () {
      const config = PaginationConfig(columnWidth: 320, columnHeight: 600);
      final cache = TextPainterMetricsCache(config);

      expect(cache.isDisposed, isFalse);
      cache.runeWidth('测'.codeUnitAt(0));
      cache.tokenAdvances('Flutter');
      expect(cache.tokenCacheLength, 1);

      cache.dispose();
      expect(cache.isDisposed, isTrue);
      expect(cache.runeCacheLength, 0);
      expect(cache.tokenCacheLength, 0);

      // Idempotent second dispose does not throw.
      cache.dispose();
      expect(cache.isDisposed, isTrue);
    });

    test('bounds rune and token caches with true LRU eviction', () {
      const config = PaginationConfig(columnWidth: 320, columnHeight: 600);
      final cache = TextPainterMetricsCache(
        config,
        maxCachedRunes: 3,
        maxCachedTokens: 3,
      );
      addTearDown(cache.dispose);

      // Punctuation / ASCII runes are always stored in _runeWidths (even on uniform CJK fonts).
      final cpA = 'A'.codeUnitAt(0);
      final cpB = 'B'.codeUnitAt(0);
      final cpC = 'C'.codeUnitAt(0);
      final cpD = 'D'.codeUnitAt(0);

      cache.runeWidth(cpA);
      cache.runeWidth(cpB);
      cache.runeWidth(cpC);
      expect(cache.runeCacheLength, 3);

      // Touch A so B becomes least-recently-used.
      cache.runeWidth(cpA);
      cache.runeWidth(cpD);
      expect(cache.runeCacheLength, 3);

      // Multi-char ASCII tokens enforce LRU capacity 3.
      cache.tokenAdvances('alpha');
      cache.tokenAdvances('beta');
      cache.tokenAdvances('gamma');
      expect(cache.tokenCacheLength, 3);

      cache.tokenWidth('alpha');
      cache.tokenAdvances('delta');
      expect(cache.tokenCacheLength, 3);
    });
  });

  group('IncrementalTextPaginator metrics cache LRU & cancellation', () {
    test('evicts LRU typography profile and disposes evicted caches', () {
      final paginator = IncrementalTextPaginator(
        maxCachedTypographyProfiles: 2,
      );

      const cfgA = PaginationConfig(
        columnWidth: 340,
        columnHeight: 600,
        fontSize: 16,
      );
      const cfgB = PaginationConfig(
        columnWidth: 340,
        columnHeight: 600,
        fontSize: 18,
      );
      const cfgC = PaginationConfig(
        columnWidth: 340,
        columnHeight: 600,
        fontSize: 20,
      );

      final metricsA = paginator.metricsFor(cfgA);
      final metricsB = paginator.metricsFor(cfgB);
      expect(paginator.debugCachedProfileCount, 2);
      expect(metricsA.isDisposed, isFalse);
      expect(metricsB.isDisposed, isFalse);

      // Re-access A so B becomes least-recently-used.
      expect(identical(paginator.metricsFor(cfgA), metricsA), isTrue);

      // Adding C evicts and disposes B while keeping A alive.
      final metricsC = paginator.metricsFor(cfgC);
      expect(paginator.debugCachedProfileCount, 2);
      expect(metricsB.isDisposed, isTrue);
      expect(metricsA.isDisposed, isFalse);
      expect(metricsC.isDisposed, isFalse);

      paginator.dispose();
      expect(paginator.debugCachedProfileCount, 0);
      expect(metricsA.isDisposed, isTrue);
      expect(metricsC.isDisposed, isTrue);
    });

    test('aborts mid-chapter slicing cleanly when CancellationToken cancels', () async {
      final paginator = IncrementalTextPaginator(frameBudgetMicros: 1);
      addTearDown(paginator.dispose);

      final text = List<String>.generate(
        200,
        (i) => '第${i + 1}段：北凉风雪夜，测试增量分页与取消令牌响应。\n',
      ).join();
      const config = PaginationConfig(
        columnWidth: 320,
        columnHeight: 500,
        fontSize: 18,
      );
      final token = CancellationToken();
      var firstScreenCalls = 0;
      var yieldCount = 0;

      await expectLater(
        () => paginator.paginateChapterIncremental(
          chapterIndex: 0,
          sanitizedText: text,
          config: config,
          cancelToken: token,
          onFirstScreen: (_) {
            firstScreenCalls++;
          },
          yieldFrame: () async {
            yieldCount++;
            if (yieldCount == 1) {
              token.cancel();
            }
          },
        ),
        throwsA(isA<CancelledFailure>()),
      );

      expect(firstScreenCalls, 1);
      expect(yieldCount, 1);
    });
  });
}
