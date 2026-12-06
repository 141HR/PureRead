part of '../explore_page.dart';

class _ExploreErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onDismiss;

  const _ExploreErrorBanner({
    required this.message,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Icon(
              Icons.error_outline,
              size: 18,
              color: theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭错误提示',
              visualDensity: VisualDensity.compact,
              onPressed: onDismiss,
              icon: Icon(
                Icons.close,
                size: 18,
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExploreEmptySourcesView extends StatelessWidget {
  final VoidCallback onGoToSources;

  const _ExploreEmptySourcesView({required this.onGoToSources});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.explore_off_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 14),
              Text(
                '暂无支持发现与排行榜的书源',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '当前已启用书源均未配置有效的 exploreUrl 发现规则或插件发现接口。请前往书源工作台导入或启用支持发现功能的书源。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: onGoToSources,
                icon: const Icon(Icons.extension_outlined, size: 18),
                label: const Text('前往书源管理'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategorySection {
  final String? header;
  final List<ExploreCategory> items;

  const _CategorySection({
    required this.header,
    required this.items,
  });
}

class _ExploreCategoryPanel extends StatelessWidget {
  final List<ExploreCategory> categories;
  final ExploreCategory? selectedCategory;
  final bool isLoadingCategories;
  final double maxHeight;
  final ValueChanged<ExploreCategory> onSelectCategory;

  const _ExploreCategoryPanel({
    required this.categories,
    required this.selectedCategory,
    required this.isLoadingCategories,
    required this.maxHeight,
    required this.onSelectCategory,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (categories.isEmpty) {
      if (isLoadingCategories) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        child: Text(
          '该书源未解析出发现分类',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final sections = _groupCategories(categories);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < sections.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              if (sections[i].header != null) ...[
                Text(
                  sections[i].header!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              if (sections[i].items.isNotEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final category in sections[i].items)
                      ChoiceChip(
                        label: Text(category.title),
                        selected: selectedCategory == category,
                        onSelected: (_) => onSelectCategory(category),
                      ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }

  static List<_CategorySection> _groupCategories(
    List<ExploreCategory> categories,
  ) {
    final sections = <_CategorySection>[];
    String? currentHeader;
    var currentItems = <ExploreCategory>[];

    void flush() {
      if (currentHeader != null || currentItems.isNotEmpty) {
        sections.add(
          _CategorySection(
            header: currentHeader,
            items: List<ExploreCategory>.unmodifiable(currentItems),
          ),
        );
      }
      currentHeader = null;
      currentItems = <ExploreCategory>[];
    }

    for (final category in categories) {
      if (category.isGroupHeader) {
        flush();
        final trimmed = category.title.trim();
        currentHeader = trimmed.isEmpty ? null : trimmed;
        continue;
      }

      final itemGroup = category.group?.trim();
      if (itemGroup != null && itemGroup.isNotEmpty) {
        if (currentHeader == null && currentItems.isEmpty) {
          currentHeader = itemGroup;
        } else if (currentHeader != itemGroup && currentItems.isNotEmpty) {
          flush();
          currentHeader = itemGroup;
        } else {
          currentHeader ??= itemGroup;
        }
      }
      currentItems.add(category);
    }
    flush();

    return sections;
  }
}

class _ExploreBookCard extends StatelessWidget {
  final int rank;
  final BookSearchItem item;
  final bool isSelected;
  final VoidCallback onTap;

  const _ExploreBookCard({
    required this.rank,
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = item.kind?.trim() ?? '';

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
              OnlineBookCover(title: item.title, coverUrl: item.coverUrl),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _RankBadge(rank: rank),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (kind.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 96),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                kind,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.author.isEmpty ? '未知作者' : item.author,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (item.latestChapterTitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        '最新：${item.latestChapterTitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ],
                    if (item.intro.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.intro,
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

class _RankBadge extends StatelessWidget {
  final int rank;

  const _RankBadge({required this.rank});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (Color bg, Color fg) = switch (rank) {
      1 => (const Color(0xFFD97706), Colors.white),
      2 => (const Color(0xFF5C6B7A), Colors.white),
      3 => (const Color(0xFFA0522D), Colors.white),
      _ => (
        theme.colorScheme.surfaceContainerHighest,
        theme.colorScheme.onSurfaceVariant,
      ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '#$rank',
        style: theme.textTheme.labelSmall?.copyWith(
          color: fg,
          fontWeight: rank <= 3 ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
    );
  }
}

class _ExplorePaginationFooter extends StatelessWidget {
  final int itemCount;
  final int currentPage;
  final bool hasMore;
  final bool isLoadingMore;
  final VoidCallback onLoadMore;

  const _ExplorePaginationFooter({
    required this.itemCount,
    required this.currentPage,
    required this.hasMore,
    required this.isLoadingMore,
    required this.onLoadMore,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (isLoadingMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Text(
              '正在加载第 ${currentPage + 1} 页...',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: OutlinedButton.icon(
            onPressed: onLoadMore,
            icon: const Icon(Icons.expand_more, size: 18),
            label: const Text('加载更多'),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Text(
          '已加载全部 $itemCount 本（第 $currentPage 页）',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
