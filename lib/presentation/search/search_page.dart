import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/search/book_detail_controller.dart';
import '../../application/search/search_controller.dart';
import '../../application/search/search_state.dart';
import '../navigation/app_routes.dart';
import '../theme/layout_breakpoints.dart';
import 'online_book_detail_pane.dart';

/// Adaptive multi-source aggregated search page.
///
/// Renders a Desktop 2-pane workspace (`>= kDesktopLayoutBreakpoint`) with
/// live detail/TOC preview on the right, and a Mobile search-to-detail flow
/// on narrow screens.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _queryController = TextEditingController();
  bool _mobileShowDetail = false;

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  void _submitSearch() {
    final keyword = _queryController.text.trim();
    if (keyword.isEmpty) return;
    setState(() {
      _mobileShowDetail = false;
    });
    ref.read(searchControllerProvider.notifier).selectBook(null);
    unawaited(ref.read(searchControllerProvider.notifier).search(keyword));
  }

  void _selectResult(AggregatedSearchBook book, {required bool isDesktop}) {
    ref.read(searchControllerProvider.notifier).selectBook(book.groupKey);
    unawaited(
      ref.read(bookDetailControllerProvider.notifier).loadAggregatedBook(book),
    );
    if (!isDesktop) {
      setState(() {
        _mobileShowDetail = true;
      });
    }
  }

  void _closeMobileDetail() {
    setState(() {
      _mobileShowDetail = false;
    });
  }

  void _clearAll() {
    _queryController.clear();
    if (_mobileShowDetail) {
      setState(() {
        _mobileShowDetail = false;
      });
    }
    ref.read(searchControllerProvider.notifier).clearResults();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= kDesktopLayoutBreakpoint;
        if (isDesktop) {
          return Scaffold(
            appBar: AppBar(
              // Keep '多源聚合搜索' visible once on SearchPage (test/widget_test.dart).
              title: const Text('多源聚合搜索'),
              actions: [_ClearSearchAction(onClear: _clearAll)],
            ),
            body: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 400,
                  child: _SearchListPane(
                    queryController: _queryController,
                    isDesktop: true,
                    onSubmitSearch: _submitSearch,
                    onSelectResult: (book) =>
                        _selectResult(book, isDesktop: true),
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(
                  child: OnlineBookDetailPane(
                    onOpenReader: _openReader,
                    emptyPlaceholderText: _emptyDetailPlaceholder,
                  ),
                ),
              ],
            ),
          );
        }

        return _MobileSearchScaffold(
          mobileShowDetail: _mobileShowDetail,
          queryController: _queryController,
          onCloseMobileDetail: _closeMobileDetail,
          onClearAll: _clearAll,
          onSubmitSearch: _submitSearch,
          onSelectResult: (book) => _selectResult(book, isDesktop: false),
          onOpenReader: _openReader,
        );
      },
    );
  }

  static const String _emptyDetailPlaceholder = '选择左侧任意书籍以预览详情与章节目录';

  Future<void> _openReader({int? initialChapterIndex}) async {
    final detailController = ref.read(bookDetailControllerProvider.notifier);
    final bookId = await detailController.prepareForReader(
      initialChapterIndex: initialChapterIndex,
    );
    if (bookId != null && mounted) {
      await context.push(AppRoutes.readerForBook(bookId));
    }
  }
}

class _ClearSearchAction extends ConsumerWidget {
  final VoidCallback onClear;

  const _ClearSearchAction({required this.onClear});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canClear = ref.watch(
      searchControllerProvider.select(
        (s) => s.results.isNotEmpty || s.query.isNotEmpty,
      ),
    );
    if (!canClear) {
      return const SizedBox.shrink();
    }
    return IconButton(
      tooltip: '清空搜索',
      onPressed: onClear,
      icon: const Icon(Icons.clear_all),
    );
  }
}

class _MobileSearchScaffold extends ConsumerWidget {
  final bool mobileShowDetail;
  final TextEditingController queryController;
  final VoidCallback onCloseMobileDetail;
  final VoidCallback onClearAll;
  final VoidCallback onSubmitSearch;
  final ValueChanged<AggregatedSearchBook> onSelectResult;
  final Future<void> Function({int? initialChapterIndex}) onOpenReader;

  const _MobileSearchScaffold({
    required this.mobileShowDetail,
    required this.queryController,
    required this.onCloseMobileDetail,
    required this.onClearAll,
    required this.onSubmitSearch,
    required this.onSelectResult,
    required this.onOpenReader,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasDetailBook = mobileShowDetail
        ? ref.watch(
            bookDetailControllerProvider.select(
              (s) => s.aggregatedBook != null,
            ),
          )
        : false;
    final showingMobileDetail = mobileShowDetail && hasDetailBook;

    return PopScope(
      canPop: !showingMobileDetail,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && showingMobileDetail) {
          onCloseMobileDetail();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: showingMobileDetail
              ? IconButton(
                  tooltip: '返回搜索结果',
                  onPressed: onCloseMobileDetail,
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
          // Keep '多源聚合搜索' visible once on SearchPage (test/widget_test.dart).
          title: const Text('多源聚合搜索'),
          actions: [_ClearSearchAction(onClear: onClearAll)],
        ),
        body: showingMobileDetail
            ? OnlineBookDetailPane(
                onOpenReader: onOpenReader,
                emptyPlaceholderText: _SearchPageState._emptyDetailPlaceholder,
              )
            : _SearchListPane(
                queryController: queryController,
                isDesktop: false,
                onSubmitSearch: onSubmitSearch,
                onSelectResult: onSelectResult,
              ),
      ),
    );
  }
}

class _SearchListPane extends ConsumerWidget {
  final TextEditingController queryController;
  final bool isDesktop;
  final VoidCallback onSubmitSearch;
  final ValueChanged<AggregatedSearchBook> onSelectResult;

  const _SearchListPane({
    required this.queryController,
    required this.isDesktop,
    required this.onSubmitSearch,
    required this.onSelectResult,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: queryController,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: '输入书名或作者...',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIconConstraints: const BoxConstraints(
                      minWidth: 0,
                      minHeight: 0,
                    ),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: queryController,
                      builder: (context, value, _) {
                        if (value.text.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IconButton(
                          tooltip: '清空输入',
                          onPressed: queryController.clear,
                          icon: const Icon(Icons.close, size: 18),
                        );
                      },
                    ),
                  ),
                  onSubmitted: (_) => onSubmitSearch(),
                ),
              ),
              const SizedBox(width: 8),
              _SearchActionButton(onSubmitSearch: onSubmitSearch),
            ],
          ),
        ),
        const _SearchProgressIndicator(),
        const _SearchStatusBar(),
        const _SearchErrorBanner(),
        Expanded(
          child: _SearchResultsList(
            isDesktop: isDesktop,
            onSelectResult: onSelectResult,
          ),
        ),
      ],
    );
  }
}

class _SearchActionButton extends ConsumerWidget {
  final VoidCallback onSubmitSearch;

  const _SearchActionButton({required this.onSubmitSearch});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSearching = ref.watch(
      searchControllerProvider.select((s) => s.isSearching),
    );
    if (isSearching) {
      return OutlinedButton(
        onPressed: ref.read(searchControllerProvider.notifier).cancelSearch,
        child: const Text('取消'),
      );
    }
    return FilledButton(
      onPressed: onSubmitSearch,
      child: const Text('搜索'),
    );
  }
}

class _SearchProgressIndicator extends ConsumerWidget {
  const _SearchProgressIndicator();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSearching = ref.watch(
      searchControllerProvider.select((s) => s.isSearching),
    );
    if (!isSearching) {
      return const SizedBox.shrink();
    }
    return const LinearProgressIndicator(minHeight: 2);
  }
}

class _SearchStatusBar extends ConsumerWidget {
  const _SearchStatusBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(
      searchControllerProvider.select(
        (s) => (
          isSearching: s.isSearching,
          completedSources: s.completedSources,
          totalSources: s.totalSources,
          resultCount: s.results.length,
          hasQuery: s.query.isNotEmpty,
          sourceErrors: s.sourceErrors,
        ),
      ),
    );
    if (status.totalSources <= 0 && !status.hasQuery) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              status.isSearching
                  ? '正在检索 (${status.completedSources}/${status.totalSources} 源) · 已聚合 ${status.resultCount} 本'
                  : '已完成 ${status.completedSources}/${status.totalSources} 个书源 · 共 ${status.resultCount} 本结果',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (status.sourceErrors.isNotEmpty)
            Tooltip(
              message: status.sourceErrors.entries
                  .map((e) => '${e.key}: ${e.value}')
                  .join('\n'),
              child: Text(
                '${status.sourceErrors.length} 源异常',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SearchErrorBanner extends ConsumerWidget {
  const _SearchErrorBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final errorMessage = ref.watch(
      searchControllerProvider.select((s) => s.errorMessage),
    );
    if (errorMessage == null || errorMessage.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Text(
          errorMessage,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onErrorContainer,
          ),
        ),
      ),
    );
  }
}

class _SearchResultsList extends ConsumerWidget {
  final bool isDesktop;
  final ValueChanged<AggregatedSearchBook> onSelectResult;

  const _SearchResultsList({
    required this.isDesktop,
    required this.onSelectResult,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final data = ref.watch(
      searchControllerProvider.select(
        (s) => (
          query: s.query,
          isSearching: s.isSearching,
          results: s.results,
        ),
      ),
    );

    if (data.query.isEmpty && data.results.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.travel_explore_outlined,
                size: 52,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                '输入书名或作者，跨已启用书源实时聚合搜书',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (data.results.isEmpty && !data.isSearching) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '未找到与“${data.query}”相关的书籍',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      itemCount: data.results.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final book = data.results[index];
        return _SelectableAggregatedSearchCard(
          book: book,
          isDesktop: isDesktop,
          onTap: () => onSelectResult(book),
        );
      },
    );
  }
}

class _SelectableAggregatedSearchCard extends ConsumerWidget {
  final AggregatedSearchBook book;
  final bool isDesktop;
  final VoidCallback onTap;

  const _SelectableAggregatedSearchCard({
    required this.book,
    required this.isDesktop,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSelected = isDesktop
        ? ref.watch(
            searchControllerProvider.select(
              (s) => s.selectedGroupKey == book.groupKey,
            ),
          )
        : false;
    return _AggregatedSearchCard(
      book: book,
      isSelected: isSelected,
      onTap: onTap,
    );
  }
}

class _AggregatedSearchCard extends StatelessWidget {
  final AggregatedSearchBook book;
  final bool isSelected;
  final VoidCallback onTap;

  const _AggregatedSearchCard({
    required this.book,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: isSelected ? 2 : 0.5,
      color: isSelected
          ? theme.colorScheme.primaryContainer.withAlpha(110)
          : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OnlineBookCover(title: book.title, coverUrl: book.coverUrl),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '${book.sourceCount} 个书源',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      book.author.isEmpty ? '未知作者' : book.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (book.latestChapterTitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        '最新：${book.latestChapterTitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ],
                    if (book.intro.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        book.intro,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
