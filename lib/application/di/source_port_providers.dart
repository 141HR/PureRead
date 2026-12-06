import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/domain.dart';
import '../reader/chapter_preload_scheduler.dart';
import 'repository_providers.dart';

export '../../domain/domain.dart' show SourceImportResult;

/// Online book provider factory port slot.
final bookProviderFactoryProvider = Provider<BookProviderFactoryGateway>(
  (ref) => const _StubBookProviderFactoryGateway(),
);

/// Book source import/export parser port slot (overridden with
/// `SourceImportExportService` in `lib/app/di/`).
final sourceImportExportGatewayProvider = Provider<SourceImportExportGateway>(
  (ref) => const _StubSourceImportExportGateway(),
);

/// Online chapter disk cache port slot.
final chapterCacheGatewayProvider = Provider<ChapterCacheGateway>(
  (ref) => _InMemoryChapterCacheGateway(),
);

/// App-managed imported book/cover cleanup port slot.
final bookFileStorageGatewayProvider = Provider<BookFileStorageGateway>(
  (ref) => const _NoopBookFileStorageGateway(),
);

/// Priority-ordered chapter preload and batch download scheduler.
final chapterPreloadSchedulerProvider = Provider<ChapterPreloadScheduler>((
  ref,
) {
  final scheduler = ChapterPreloadScheduler(
    bookRepository: ref.watch(bookRepositoryProvider),
    sourceRepository: ref.watch(sourceRepositoryProvider),
    providerFactory: ref.watch(bookProviderFactoryProvider),
    cacheGateway: ref.watch(chapterCacheGatewayProvider),
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
});

class _NoopBookFileStorageGateway implements BookFileStorageGateway {
  const _NoopBookFileStorageGateway();

  @override
  Future<void> cleanupDeletedBookFiles({
    required List<Book> deletedBooks,
    required Set<String> referencedPaths,
  }) async {}
}

class _StubBookProviderFactoryGateway implements BookProviderFactoryGateway {
  const _StubBookProviderFactoryGateway();

  @override
  BookProvider createProvider(BookSource source) =>
      _UnconfiguredBookProvider(source);
}

class _UnconfiguredBookProvider implements BookProvider {
  const _UnconfiguredBookProvider(this._source);

  final BookSource _source;

  @override
  String get providerId => _source.id;

  @override
  ProviderType get type => _source.engineType == SourceEngineType.jsPlugin
      ? ProviderType.jsPlugin
      : ProviderType.legado;

  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
    isLocal: false,
    supportsSearch: true,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
  );

  SourceParseFailure _failure(String step) => SourceParseFailure(
    message: '在线书源引擎尚未装配，无法执行 $step 请求（${_source.name}）',
    sourceId: _source.id,
    step: step,
  );

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    throw _failure('search');
  }

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    throw _failure('detail');
  }

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    throw _failure('toc');
  }

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    throw _failure('content');
  }
}

class _StubSourceImportExportGateway implements SourceImportExportGateway {
  const _StubSourceImportExportGateway();

  @override
  Future<SourceImportResult> parseImportFile(String filePath) async {
    throw const SourceParseFailure(
      message: '书源导入导出服务尚未装配',
      step: 'import',
    );
  }

  @override
  Future<SourceImportResult> parseImportText(
    String rawText, {
    String? fileName,
  }) async {
    throw const SourceParseFailure(
      message: '书源导入导出服务尚未装配',
      step: 'import',
    );
  }

  @override
  Future<String> exportSources(List<BookSource> sources) async {
    throw const SourceParseFailure(
      message: '书源导入导出服务尚未装配',
      step: 'export',
    );
  }
}

class _InMemoryChapterCacheGateway implements ChapterCacheGateway {
  final Map<String, String> _cache = <String, String>{};

  @override
  String buildCacheKey(String bookId, int chapterIndex) =>
      '$bookId/$chapterIndex.txt';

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
    final prefix = '$bookId/';
    _cache.removeWhere((key, _) => key.startsWith(prefix));
  }

  @override
  Future<int> getTotalCacheBytes() async {
    var total = 0;
    for (final content in _cache.values) {
      total += utf8.encode(content).length;
    }
    return total;
  }

  @override
  Future<void> clearAllCache() async {
    _cache.clear();
  }
}
