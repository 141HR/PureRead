import 'dart:async';

import '../../../domain/domain.dart';
import '../disposable_book_provider.dart';
import 'legado_rule_evaluator.dart';
import 'legado_source.dart';
import 'provider/legado_content_handler.dart';
import 'provider/legado_detail_handler.dart';
import 'provider/legado_provider_context.dart';
import 'provider/legado_search_explore_handler.dart';
import 'provider/legado_toc_handler.dart';

/// Progressive Legado v3 JSON book source driver (`ExplorableBookProvider`
/// implementation).
class LegadoCompatProvider
    implements ExplorableBookProvider, DisposableBookProvider {
  @override
  final String providerId;
  final LegadoBookSource source;
  final SourceHttpGateway httpClient;
  final LegadoRuleEvaluator evaluator;
  final int? rateLimitMsOverride;
  final int maxTocPages;
  final int maxContentPages;

  late final LegadoProviderContext _ctx;
  int _activeCalls = 0;
  bool _disposed = false;
  Completer<void>? _disposeCompleter;

  int get effectiveRateLimitMs => rateLimitMsOverride ?? source.rateLimitMs;

  @override
  ProviderType get type => ProviderType.legado;

  @override
  ProviderCapabilities get capabilities => ProviderCapabilities(
    isLocal: false,
    supportsSearch: (source.searchUrl ?? '').trim().isNotEmpty,
    supportsUpdateCheck: true,
    supportsChangeSource: true,
    supportsExplore: source.hasExplore,
  );

  LegadoCompatProvider({
    required this.providerId,
    required this.source,
    required this.httpClient,
    JsRuntimeFactory? jsRuntimeFactory,
    this.rateLimitMsOverride,
    Duration jsTimeout = const Duration(seconds: 5),
    int memoryLimitBytes = kDefaultJsMemoryLimitBytes,
    this.maxTocPages = 20,
    this.maxContentPages = 25,
  }) : evaluator = LegadoRuleEvaluator(
         sourceId: providerId,
         source: source,
         httpClient: httpClient,
         jsRuntimeFactory: jsRuntimeFactory,
         jsTimeout: jsTimeout,
         memoryLimitBytes: memoryLimitBytes,
       ) {
    _ctx = LegadoProviderContext(
      providerId: providerId,
      type: type,
      source: source,
      httpClient: httpClient,
      evaluator: evaluator,
      rateLimitMsOverride: rateLimitMsOverride,
      maxTocPages: maxTocPages,
      maxContentPages: maxContentPages,
    );
  }

  /// Whether [dispose] has been called on this provider.
  bool get isDisposed => _disposed;

  /// Whether the scoped [LegadoRuleEvaluator] currently retains an active VM.
  bool get hasActiveJsRuntime => evaluator.hasActiveJsRuntime;

  /// Generation counter of the scoped QuickJS VM, or `-1` if uninitialized.
  int get jsRuntimeGeneration => evaluator.jsRuntimeGeneration;

  /// Disposes the retained JS runtime scope, deferring cleanly while any call
  /// is still in progress.
  @override
  Future<void> dispose() async {
    _disposed = true;
    if (_activeCalls > 0) {
      final completer = _disposeCompleter ??= Completer<void>();
      await completer.future;
      return;
    }
    await _disposeNow();
  }

  Future<void> _disposeNow() async {
    await evaluator.dispose();
    final completer = _disposeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _disposeCompleter = null;
  }

  Future<T> _trackCall<T>(Future<T> Function() action) async {
    _activeCalls++;
    try {
      return await action();
    } finally {
      _activeCalls--;
      if (_activeCalls == 0 && _disposed) {
        await _disposeNow();
      }
    }
  }

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => LegadoSearchExploreHandler.search(
      _ctx,
      keyword,
      page: page,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<({List<ExploreCategory> categories, SourceDebugTrace trace})>
  getExploreCategories({CancellationToken? cancelToken}) => _trackCall(
    () => LegadoSearchExploreHandler.getExploreCategories(
      _ctx,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> explore(
    ExploreCategory category, {
    int page = 1,
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => LegadoSearchExploreHandler.explore(
      _ctx,
      category,
      page: page,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => LegadoDetailHandler.getBookDetail(
      _ctx,
      bookUrl,
      cancelToken: cancelToken,
    ),
  );

  @override
  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => LegadoTocHandler.getToc(_ctx, tocUrl, cancelToken: cancelToken),
  );

  @override
  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) => _trackCall(
    () => LegadoContentHandler.getChapterContent(
      _ctx,
      chapter,
      cancelToken: cancelToken,
    ),
  );
}
