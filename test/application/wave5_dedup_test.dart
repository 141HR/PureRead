import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/core_providers.dart';
import 'package:pureread/application/m2_providers.dart';
import 'package:pureread/application/search/book_detail_controller.dart';
import 'package:pureread/application/search/book_identity_normalizer.dart';
import 'package:pureread/application/search/change_source_controller.dart';
import 'package:pureread/application/search/search_controller.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/engine/reader_engine/platform_font_resolver.dart'
    as font_resolver;
import 'package:pureread/engine/reader_engine/reader_engine.dart';
import 'package:pureread/engine/source_engine/online_book_id.dart'
    as online_book_id;
import 'package:pureread/engine/source_engine/source_registry.dart'
    as source_registry;

class _FakeSourceRepo implements SourceRepository {
  _FakeSourceRepo(this.sources);

  final List<BookSource> sources;

  @override
  Future<void> deleteSource(String sourceId) async {}

  @override
  Future<BookSource?> getSourceById(String sourceId) async {
    for (final source in sources) {
      if (source.id == sourceId) return source;
    }
    return null;
  }

  @override
  Future<List<BookSource>> listSources({bool enabledOnly = false}) async {
    if (!enabledOnly) return sources;
    return sources.where((s) => s.enabled).toList(growable: false);
  }

  @override
  Future<void> saveSource(BookSource source) async {}

  @override
  Future<void> saveSources(List<BookSource> sources) async {}

  @override
  Future<List<ReplaceRule>> listReplaceRules({
    bool enabledOnly = false,
    String? sourceId,
    String? bookId,
  }) async => const <ReplaceRule>[];

  @override
  Future<void> saveReplaceRule(ReplaceRule rule) async {}

  @override
  Future<void> deleteReplaceRule(String ruleId) async {}

  @override
  Stream<List<BookSource>> watchSources() => Stream<List<BookSource>>.value(sources);
}

class _FakeBookProvider implements BookProvider {
  _FakeBookProvider(this.providerId, this.items);

  @override
  final String providerId;

  final List<BookSearchItem> items;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
    isLocal: false,
    supportsSearch: true,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
  );

  @override
  ProviderType get type => ProviderType.legado;

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    return (
      items: items,
      trace: SourceDebugTrace(
        step: 'search',
        elapsedMs: 1,
        requestUrl: 'https://example.com/search?q=$keyword',
      ),
    );
  }
}

class _FakeProviderFactory implements BookProviderFactoryGateway {
  _FakeProviderFactory(this.providers);

  final Map<String, BookProvider> providers;

  @override
  BookProvider createProvider(BookSource source) => providers[source.id]!;
}

void main() {
  group('BookIdentityNormalizer', () {
    test('normalizes titles across guillemets, whitespace, and ASCII case', () {
      expect(
        BookIdentityNormalizer.normalizeTitle(' 《诡秘 之主》 '),
        '诡秘之主',
      );
      expect(
        BookIdentityNormalizer.normalizeTitle('  The   Lord of Mysteries '),
        'thelordofmysteries',
      );
      expect(BookIdentityNormalizer.normalizeTitle(''), '');
    });

    test('normalizes authors across prefixes, suffixes, whitespace, and case', () {
      expect(
        BookIdentityNormalizer.normalizeAuthor(' 作者：爱潜水的乌贼 著 '),
        '爱潜水的乌贼',
      );
      expect(
        BookIdentityNormalizer.normalizeAuthor('作者:  CuttleFish 著'),
        'cuttlefish',
      );
      expect(BookIdentityNormalizer.normalizeAuthor('   '), '');
    });

    test('buildAggregationKey matches SearchController.buildAggregationKey', () {
      const titleA = '《凡人修仙传》';
      const authorA = '作者：忘语 著';
      const titleB = ' 凡人 修仙传 ';
      const authorB = '忘语';

      final keyA = BookIdentityNormalizer.buildAggregationKey(titleA, authorA);
      final keyB = BookIdentityNormalizer.buildAggregationKey(titleB, authorB);

      expect(keyA, '凡人修仙传||忘语');
      expect(keyB, keyA);
      expect(SearchController.buildAggregationKey(titleA, authorA), keyA);
      expect(SearchController.buildAggregationKey(titleB, authorB), keyA);
    });

    test('ChangeSourceController reuses normalized title and author matching', () async {
      final now = DateTime.utc(2026, 12, 1);
      final sourceA = BookSource(
        id: 'src_a',
        name: '源A',
        groupName: '默认',
        engineType: SourceEngineType.legado,
        baseUrl: 'https://a.example.com',
        rawDefinition: '{}',
        enabled: true,
        weight: 10,
        rateLimitMs: 0,
        createdAt: now,
        updatedAt: now,
      );
      final sourceB = BookSource(
        id: 'src_b',
        name: '源B',
        groupName: '默认',
        engineType: SourceEngineType.legado,
        baseUrl: 'https://b.example.com',
        rawDefinition: '{}',
        enabled: true,
        weight: 20,
        rateLimitMs: 0,
        createdAt: now,
        updatedAt: now,
      );

      final container = ProviderContainer(
        overrides: [
          sourceRepositoryProvider.overrideWithValue(
            _FakeSourceRepo(<BookSource>[sourceA, sourceB]),
          ),
          bookProviderFactoryProvider.overrideWithValue(
            _FakeProviderFactory(<String, BookProvider>{
              'src_a': _FakeBookProvider('src_a', const <BookSearchItem>[
                BookSearchItem(
                  sourceId: 'src_a',
                  providerType: ProviderType.legado,
                  bookUrl: 'https://a.example.com/book/1',
                  title: '《Deep Space》',
                  author: '作者: Alice 著',
                ),
              ]),
              'src_b': _FakeBookProvider('src_b', const <BookSearchItem>[
                BookSearchItem(
                  sourceId: 'src_b',
                  providerType: ProviderType.legado,
                  bookUrl: 'https://b.example.com/book/9',
                  title: 'deep space',
                  author: 'alice',
                ),
                BookSearchItem(
                  sourceId: 'src_b',
                  providerType: ProviderType.legado,
                  bookUrl: 'https://b.example.com/book/10',
                  title: 'deep space',
                  author: 'bob',
                ),
              ]),
            }),
          ),
        ],
      );
      addTearDown(container.dispose);

      final currentBook = Book(
        id: 'online_cur',
        sourceId: 'src_a',
        providerType: ProviderType.legado,
        originBookUrl: 'https://a.example.com/book/1',
        title: 'Deep Space',
        author: 'Alice',
        createdAt: now,
        updatedAt: now,
      );

      final ctrl = container.read(changeSourceControllerProvider.notifier);
      await ctrl.loadCandidates(
        book: currentBook,
        currentChapterIndex: 0,
        currentChapterTitle: '第一章',
      );

      final state = container.read(changeSourceControllerProvider);
      expect(state.candidates, hasLength(2));
      expect(state.candidates.first.source.id, 'src_b');
      expect(
        state.candidates.first.searchItem.bookUrl,
        'https://b.example.com/book/9',
      );
      expect(state.candidates.last.isCurrentSource, isTrue);
    });
  });

  group('resolveFontWeight', () {
    test('maps standard weights and bucket boundaries identically across engine exports', () {
      const expected = <int, FontWeight>{
        -100: FontWeight.w100,
        0: FontWeight.w100,
        100: FontWeight.w100,
        150: FontWeight.w100,
        151: FontWeight.w200,
        200: FontWeight.w200,
        250: FontWeight.w200,
        251: FontWeight.w300,
        300: FontWeight.w300,
        350: FontWeight.w300,
        351: FontWeight.w400,
        400: FontWeight.w400,
        450: FontWeight.w400,
        451: FontWeight.w500,
        500: FontWeight.w500,
        550: FontWeight.w500,
        551: FontWeight.w600,
        600: FontWeight.w600,
        650: FontWeight.w600,
        651: FontWeight.w700,
        700: FontWeight.w700,
        750: FontWeight.w700,
        751: FontWeight.w800,
        800: FontWeight.w800,
        850: FontWeight.w800,
        851: FontWeight.w900,
        900: FontWeight.w900,
        1000: FontWeight.w900,
      };

      for (final entry in expected.entries) {
        expect(font_resolver.resolveFontWeight(entry.key), entry.value);
        expect(resolveFontWeight(entry.key), entry.value);
        expect(
          TextPainterMetricsCache.resolveFontWeight(entry.key),
          entry.value,
        );
      }
    });
  });

  group('online_book_id', () {
    test('deriveOnlineBookId is deterministic, URL-safe, and shared with BookDetailController', () {
      final id1 = online_book_id.deriveOnlineBookId(
        'src_1',
        'https://example.com/books/凡人修仙传?id=42',
      );
      final id2 = online_book_id.deriveOnlineBookId(
        'src_1',
        'https://example.com/books/凡人修仙传?id=42',
      );
      final diffSource = online_book_id.deriveOnlineBookId(
        'src_2',
        'https://example.com/books/凡人修仙传?id=42',
      );
      final diffUrl = online_book_id.deriveOnlineBookId(
        'src_1',
        'https://example.com/books/凡人修仙传?id=43',
      );

      expect(id1, matches(RegExp(r'^online_[0-9a-f]+_[0-9a-f]+$')));
      expect(id2, id1);
      expect(diffSource, isNot(id1));
      expect(diffUrl, isNot(id1));
      expect(
        source_registry.deriveOnlineBookId(
          'src_1',
          'https://example.com/books/凡人修仙传?id=42',
        ),
        id1,
      );
      expect(
        BookDetailController.deriveOnlineBookId(
          'src_1',
          'https://example.com/books/凡人修仙传?id=42',
        ),
        id1,
      );
    });

    test('derivePrefixedStableId matches fallback SourceImportExportGateway IDs', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final gateway = container.read(sourceImportExportGatewayProvider);

      const legadoJson = '''
[
  {
    "bookSourceName": "测试书源",
    "bookSourceUrl": "https://book.example.com"
  }
]
''';
      final legadoRes = await gateway.parseImportText(
        legadoJson,
        fileName: 'sources.json',
      );
      expect(legadoRes.sources, hasLength(1));
      expect(
        legadoRes.sources.single.id,
        online_book_id.derivePrefixedStableId(
          'legado',
          'https://book.example.com',
        ),
      );

      const jsSource = '''
// @name DemoJS
// @url https://js.example.com
function search(keyword) { return []; }
''';
      final jsRes = await gateway.parseImportText(
        jsSource,
        fileName: 'demo.js',
      );
      expect(jsRes.sources, hasLength(1));
      expect(
        jsRes.sources.single.id,
        online_book_id.derivePrefixedStableId(
          'js',
          'DemoJS::https://js.example.com::${jsSource.trim()}',
        ),
      );
    });
  });
}
