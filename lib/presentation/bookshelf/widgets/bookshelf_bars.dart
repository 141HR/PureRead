part of '../bookshelf_page.dart';

class _GroupFilterBar extends StatelessWidget {
  final BookshelfState state;
  final ValueChanged<String?> onSelectGroup;
  final VoidCallback onCreateGroup;
  final VoidCallback onManageGroups;
  final VoidCallback? onToggleSelectionMode;

  const _GroupFilterBar({
    required this.state,
    required this.onSelectGroup,
    required this.onCreateGroup,
    required this.onManageGroups,
    this.onToggleSelectionMode,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLowest,
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: theme.colorScheme.outlineVariant.withAlpha(120),
            ),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('全部'),
                      selected: state.selectedGroupId == null,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => onSelectGroup(null),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('未分组'),
                      selected:
                          state.selectedGroupId == kUngroupedBookGroupFilterId,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          onSelectGroup(kUngroupedBookGroupFilterId),
                    ),
                    for (final group in state.groups) ...[
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: Text(group.name),
                        selected: state.selectedGroupId == group.id,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => onSelectGroup(group.id),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '新建分组',
              onPressed: onCreateGroup,
              icon: const Icon(Icons.create_new_folder_outlined, size: 20),
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              tooltip: '管理分组',
              onPressed: onManageGroups,
              icon: const Icon(Icons.folder_open_outlined, size: 20),
              visualDensity: VisualDensity.compact,
            ),
            if (onToggleSelectionMode != null)
              IconButton(
                tooltip: state.isSelectionMode ? '退出批量管理' : '批量管理',
                onPressed: onToggleSelectionMode,
                icon: Icon(
                  state.isSelectionMode
                      ? Icons.checklist_rtl
                      : Icons.checklist_outlined,
                  size: 20,
                ),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
      ),
    );
  }
}

class _ImportProgressBar extends StatelessWidget {
  final int done;
  final int total;

  const _ImportProgressBar({required this.done, required this.total});

  @override
  Widget build(BuildContext context) {
    final ratio = total > 0 ? done / total : null;
    return Material(
      color: Theme.of(context).colorScheme.primaryContainer.withAlpha(140),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '正在导入本地书籍 ($done / $total)...',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(value: ratio),
          ],
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final String? errorMessage;
  final String? statusMessage;
  final VoidCallback onDismiss;

  const _StatusBanner({
    this.errorMessage,
    this.statusMessage,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final isError = errorMessage != null && errorMessage!.isNotEmpty;
    final theme = Theme.of(context);
    final bgColor = isError
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.secondaryContainer;
    final fgColor = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSecondaryContainer;
    final text = isError ? errorMessage! : (statusMessage ?? '');

    return Material(
      color: bgColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: fgColor,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(color: fgColor),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              onPressed: onDismiss,
              icon: Icon(Icons.close, color: fgColor, size: 18),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}

class _BookshelfEmptyView extends StatelessWidget {
  final VoidCallback? onImportBooks;

  const _BookshelfEmptyView({
    required this.onImportBooks,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withAlpha(140),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  Icons.menu_book_outlined,
                  size: 44,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                '书架暂无书籍',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: onImportBooks,
                    icon: const Icon(Icons.add),
                    label: const Text('导入本地 TXT'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onImportBooks,
                    icon: const Icon(Icons.book_outlined),
                    label: const Text('导入 EPUB'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
