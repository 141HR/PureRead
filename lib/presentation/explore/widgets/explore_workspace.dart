part of '../explore_page.dart';

class _ExploreTopProgressBar extends ConsumerWidget {
  const _ExploreTopProgressBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLoadingAny = ref.watch(
      exploreControllerProvider.select(
        (s) => s.isLoadingSources || s.isLoadingCategories || s.isLoadingBooks,
      ),
    );
    if (!isLoadingAny) {
      return const SizedBox.shrink();
    }
    return const LinearProgressIndicator(minHeight: 2);
  }
}

class _ExploreErrorBannerSection extends ConsumerWidget {
  const _ExploreErrorBannerSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final errorMessage = ref.watch(
      exploreControllerProvider.select((s) => s.errorMessage),
    );
    if (errorMessage == null || errorMessage.isEmpty) {
      return const SizedBox.shrink();
    }
    return _ExploreErrorBanner(
      message: errorMessage,
      onDismiss: ref.read(exploreControllerProvider.notifier).clearError,
    );
  }
}

class _ExploreContentGate extends ConsumerWidget {
  final VoidCallback onGoToSources;
  final Widget child;

  const _ExploreContentGate({
    required this.onGoToSources,
    required this.child,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gate = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          isLoadingSources: s.isLoadingSources,
          isEmptySources: s.exploreSources.isEmpty,
        ),
      ),
    );

    if (gate.isLoadingSources && gate.isEmptySources) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('正在加载支持发现功能的书源...'),
            ],
          ),
        ),
      );
    }

    if (!gate.isLoadingSources && gate.isEmptySources) {
      return _ExploreEmptySourcesView(onGoToSources: onGoToSources);
    }

    return child;
  }
}

class _MobileExploreScaffold extends ConsumerWidget {
  final bool mobileShowDetail;
  final VoidCallback onCloseMobileDetail;
  final VoidCallback onGoToSources;
  final Future<void> Function({int? initialChapterIndex}) onOpenReader;
  final Widget mobileContent;

  const _MobileExploreScaffold({
    required this.mobileShowDetail,
    required this.onCloseMobileDetail,
    required this.onGoToSources,
    required this.onOpenReader,
    required this.mobileContent,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasDetailBook = mobileShowDetail
        ? ref.watch(
            exploreBookDetailControllerProvider.select(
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
                  tooltip: '返回榜单',
                  onPressed: onCloseMobileDetail,
                  icon: const Icon(Icons.arrow_back),
                )
              : null,
          title: const Text('发现与排行榜'),
          actions: [
            if (!showingMobileDetail) const _ExploreRefreshSourcesAction(),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _ExploreTopProgressBar(),
            const _ExploreErrorBannerSection(),
            Expanded(
              child: showingMobileDetail
                  ? OnlineBookDetailPane(
                      detailProvider: exploreBookDetailControllerProvider,
                      onOpenReader: onOpenReader,
                      emptyPlaceholderText:
                          _ExplorePageState._emptyDetailPlaceholder,
                    )
                  : _ExploreContentGate(
                      onGoToSources: onGoToSources,
                      child: mobileContent,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExploreRankingWorkspace extends ConsumerWidget {
  final bool categoriesExpanded;
  final VoidCallback onToggleCategoriesExpanded;
  final ValueChanged<ExploreCategory> onSelectCategory;
  final ScrollController booksScrollController;
  final bool isMobile;
  final ValueChanged<BookSearchItem> onBookTap;

  const _ExploreRankingWorkspace({
    required this.categoriesExpanded,
    required this.onToggleCategoriesExpanded,
    required this.onSelectCategory,
    required this.booksScrollController,
    required this.isMobile,
    required this.onBookTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(exploreControllerProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ExploreWorkspaceHeader(
          categoriesExpanded: categoriesExpanded,
          onToggleCategoriesExpanded: onToggleCategoriesExpanded,
        ),
        if (categoriesExpanded)
          _ExploreCategorySection(
            maxHeight: isMobile ? 168 : 210,
            onSelectCategory: onSelectCategory,
          ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: controller.refreshCurrentCategory,
            child: _ExploreBooksArea(
              booksScrollController: booksScrollController,
              isMobile: isMobile,
              onBookTap: onBookTap,
            ),
          ),
        ),
      ],
    );
  }
}

class _ExploreWorkspaceHeader extends ConsumerWidget {
  final bool categoriesExpanded;
  final VoidCallback onToggleCategoriesExpanded;

  const _ExploreWorkspaceHeader({
    required this.categoriesExpanded,
    required this.onToggleCategoriesExpanded,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final controller = ref.read(exploreControllerProvider.notifier);
    final header = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          sourceName: s.selectedSource?.name,
          categoryTitle: s.selectedCategory?.title,
          lastTrace: s.lastTrace,
          isLoadingBooks: s.isLoadingBooks,
          hasSelectedCategory: s.selectedCategory != null,
          hasCategories: s.categories.isNotEmpty,
        ),
      ),
    );
    final sourceName = header.sourceName ?? '发现榜单';
    final categoryTitle = header.categoryTitle ?? '未选择分类';
    final traceSummary = _formatTraceSummary(header.lastTrace);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$sourceName · $categoryTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (traceSummary != null)
                  Tooltip(
                    message:
                        header.lastTrace?.matchedPreview ??
                        header.lastTrace?.requestUrl ??
                        traceSummary,
                    child: Text(
                      traceSummary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '刷新当前榜单',
            visualDensity: VisualDensity.compact,
            onPressed: header.isLoadingBooks || !header.hasSelectedCategory
                ? null
                : () => unawaited(controller.refreshCurrentCategory()),
            icon: const Icon(Icons.refresh, size: 19),
          ),
          if (header.hasCategories)
            IconButton(
              tooltip: categoriesExpanded ? '收起分类' : '展开分类',
              visualDensity: VisualDensity.compact,
              onPressed: onToggleCategoriesExpanded,
              icon: Icon(
                categoriesExpanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
              ),
            ),
        ],
      ),
    );
  }

  String? _formatTraceSummary(SourceDebugTrace? trace) {
    if (trace == null) return null;
    final parts = <String>[trace.step];
    if (trace.httpStatus != null) {
      parts.add('HTTP ${trace.httpStatus}');
    }
    parts.add('${trace.elapsedMs}ms');
    return parts.join(' · ');
  }
}

class _ExploreCategorySection extends ConsumerWidget {
  final double maxHeight;
  final ValueChanged<ExploreCategory> onSelectCategory;

  const _ExploreCategorySection({
    required this.maxHeight,
    required this.onSelectCategory,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          categories: s.categories,
          selectedCategory: s.selectedCategory,
          isLoadingCategories: s.isLoadingCategories,
        ),
      ),
    );
    return _ExploreCategoryPanel(
      categories: data.categories,
      selectedCategory: data.selectedCategory,
      isLoadingCategories: data.isLoadingCategories,
      maxHeight: maxHeight,
      onSelectCategory: onSelectCategory,
    );
  }
}

class _ExploreBooksArea extends ConsumerWidget {
  final ScrollController booksScrollController;
  final bool isMobile;
  final ValueChanged<BookSearchItem> onBookTap;

  const _ExploreBooksArea({
    required this.booksScrollController,
    required this.isMobile,
    required this.onBookTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final controller = ref.read(exploreControllerProvider.notifier);
    final data = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          items: s.items,
          currentPage: s.currentPage,
          isLoadingCategories: s.isLoadingCategories,
          isLoadingBooks: s.isLoadingBooks,
          isLoadingMore: s.isLoadingMore,
          hasMore: s.hasMore,
          hasSelectedCategory: s.selectedCategory != null,
          hasNoClickableCategories: s.clickableCategories.isEmpty,
        ),
      ),
    );

    if (data.items.isEmpty) {
      final Widget emptyContent;
      if (data.isLoadingCategories || data.isLoadingBooks) {
        emptyContent = const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在加载榜单书籍...'),
          ],
        );
      } else if (data.hasSelectedCategory) {
        emptyContent = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 8),
            Text(
              '当前榜单暂无书籍',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => unawaited(controller.refreshCurrentCategory()),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重新加载'),
            ),
          ],
        );
      } else {
        emptyContent = Text(
          data.hasNoClickableCategories
              ? '当前书源没有可浏览的排行榜分类'
              : '请选择上方分类查看排行榜',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        );
      }

      return LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: emptyContent,
                ),
              ),
            ),
          );
        },
      );
    }

    return ListView.separated(
      controller: booksScrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
      itemCount: data.items.length + 1,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        if (index == data.items.length) {
          return _ExplorePaginationFooter(
            itemCount: data.items.length,
            currentPage: data.currentPage,
            hasMore: data.hasMore,
            isLoadingMore: data.isLoadingMore,
            onLoadMore: () => unawaited(controller.loadNextPage()),
          );
        }

        final item = data.items[index];
        return _SelectableExploreBookCard(
          rank: index + 1,
          item: item,
          isMobile: isMobile,
          onTap: () => onBookTap(item),
        );
      },
    );
  }
}

class _SelectableExploreBookCard extends ConsumerWidget {
  final int rank;
  final BookSearchItem item;
  final bool isMobile;
  final VoidCallback onTap;

  const _SelectableExploreBookCard({
    required this.rank,
    required this.item,
    required this.isMobile,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSelected = isMobile
        ? false
        : ref.watch(
            exploreControllerProvider.select(
              (s) => s.selectedBookUrl == item.bookUrl,
            ),
          );
    return _ExploreBookCard(
      rank: rank,
      item: item,
      isSelected: isSelected,
      onTap: onTap,
    );
  }
}
