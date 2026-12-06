part of '../explore_page.dart';

class _ExploreRefreshSourcesAction extends ConsumerWidget {
  const _ExploreRefreshSourcesAction();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLoadingSources = ref.watch(
      exploreControllerProvider.select((s) => s.isLoadingSources),
    );
    return IconButton(
      tooltip: '刷新发现书源',
      onPressed: isLoadingSources
          ? null
          : () => unawaited(
              ref
                  .read(exploreControllerProvider.notifier)
                  .loadExploreSources(forceRefresh: true),
            ),
      icon: const Icon(Icons.refresh),
    );
  }
}

class _ExploreSourceFilterField extends ConsumerWidget {
  final TextEditingController controller;
  final bool compact;

  const _ExploreSourceFilterField({
    required this.controller,
    required this.compact,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exploreController = ref.read(exploreControllerProvider.notifier);
    return TextField(
      controller: controller,
      decoration: InputDecoration(
        hintText: '筛选书源...',
        prefixIcon: const Icon(Icons.search, size: 18),
        isDense: true,
        contentPadding: compact
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
            : null,
        border: const OutlineInputBorder(),
        suffixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            if (value.text.isEmpty) {
              return const SizedBox.shrink();
            }
            return IconButton(
              tooltip: '清空筛选',
              onPressed: () {
                controller.clear();
                exploreController.setSourceFilterQuery('');
              },
              icon: const Icon(Icons.close, size: 18),
            );
          },
        ),
      ),
      onChanged: exploreController.setSourceFilterQuery,
    );
  }
}

class _ExploreSourceSidebar extends ConsumerWidget {
  final TextEditingController filterController;
  final ValueChanged<String> onSelectSource;

  const _ExploreSourceSidebar({
    required this.filterController,
    required this.onSelectSource,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final selected = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          exploreSources: s.exploreSources,
          selectedSourceId: s.selectedSourceId,
          sourceFilterQuery: s.sourceFilterQuery,
        ),
      ),
    );
    final query = selected.sourceFilterQuery.trim().toLowerCase();
    final sources = query.isEmpty
        ? selected.exploreSources
        : selected.exploreSources
              .where(
                (source) =>
                    source.name.toLowerCase().contains(query) ||
                    source.groupName.toLowerCase().contains(query),
              )
              .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ExploreSourceFilterField(
                controller: filterController,
                compact: false,
              ),
              const SizedBox(height: 8),
              Text(
                '发现书源 (${sources.length}/${selected.exploreSources.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: sources.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '没有匹配的书源',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  itemCount: sources.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
                  itemBuilder: (context, index) {
                    final source = sources[index];
                    final isSelected = source.id == selected.selectedSourceId;
                    return Material(
                      color: isSelected
                          ? theme.colorScheme.primaryContainer.withAlpha(140)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => onSelectSource(source.id),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                source.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? theme.colorScheme.onPrimaryContainer
                                      : null,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      source.groupName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '权重 ${source.weight}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ExploreMobileSourceStrip extends ConsumerWidget {
  final TextEditingController filterController;
  final bool showFilter;
  final VoidCallback onToggleFilter;
  final ValueChanged<String> onSelectSource;

  const _ExploreMobileSourceStrip({
    required this.filterController,
    required this.showFilter,
    required this.onToggleFilter,
    required this.onSelectSource,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final selected = ref.watch(
      exploreControllerProvider.select(
        (s) => (
          exploreSources: s.exploreSources,
          selectedSourceId: s.selectedSourceId,
          sourceFilterQuery: s.sourceFilterQuery,
        ),
      ),
    );
    final query = selected.sourceFilterQuery.trim().toLowerCase();
    final sources = query.isEmpty
        ? selected.exploreSources
        : selected.exploreSources
              .where(
                (source) =>
                    source.name.toLowerCase().contains(query) ||
                    source.groupName.toLowerCase().contains(query),
              )
              .toList(growable: false);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: '筛选发现书源',
                visualDensity: VisualDensity.compact,
                onPressed: onToggleFilter,
                icon: Icon(
                  showFilter || selected.sourceFilterQuery.isNotEmpty
                      ? Icons.filter_list_off
                      : Icons.filter_list,
                  size: 20,
                ),
              ),
              Expanded(
                child: sources.isEmpty
                    ? Text(
                        '没有匹配的发现书源',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      )
                    : SizedBox(
                        height: 40,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: sources.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, index) {
                            final source = sources[index];
                            final isSelected =
                                source.id == selected.selectedSourceId;
                            return ChoiceChip(
                              label: Text(source.name),
                              selected: isSelected,
                              onSelected: (_) => onSelectSource(source.id),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
          if (showFilter || selected.sourceFilterQuery.isNotEmpty) ...[
            const SizedBox(height: 8),
            _ExploreSourceFilterField(
              controller: filterController,
              compact: true,
            ),
          ],
        ],
      ),
    );
  }
}
