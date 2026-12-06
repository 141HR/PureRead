part of '../sources_page.dart';

class _SourcesManageTab extends ConsumerStatefulWidget {
  final void Function(String sourceId) onDebugSource;

  const _SourcesManageTab({required this.onDebugSource});

  @override
  ConsumerState<_SourcesManageTab> createState() => _SourcesManageTabState();
}

class _SourcesManageTabState extends ConsumerState<_SourcesManageTab> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(
      sourcesControllerProvider.select(
        (s) => (
          sources: s.sources,
          selectedGroup: s.selectedGroup,
          searchQuery: s.searchQuery,
          enabledFilter: s.enabledFilter,
          healthFilter: s.healthFilter,
          selectedIds: s.selectedIds,
          isLoading: s.isLoading,
          isImporting: s.isImporting,
          isCheckingHealth: s.isCheckingHealth,
          statusMessage: s.statusMessage,
          errorMessage: s.errorMessage,
        ),
      ),
    );
    final state = SourcesState(
      sources: selected.sources,
      selectedGroup: selected.selectedGroup,
      searchQuery: selected.searchQuery,
      enabledFilter: selected.enabledFilter,
      healthFilter: selected.healthFilter,
      selectedIds: selected.selectedIds,
      isLoading: selected.isLoading,
      isImporting: selected.isImporting,
      isCheckingHealth: selected.isCheckingHealth,
      statusMessage: selected.statusMessage,
      errorMessage: selected.errorMessage,
    );
    final controller = ref.read(sourcesControllerProvider.notifier);
    final theme = Theme.of(context);
    final visibleSources = state.filteredSources;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 260,
                child: TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜索书源名称、域名或分组...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    border: const OutlineInputBorder(),
                    suffixIconConstraints: const BoxConstraints(
                      minWidth: 0,
                      minHeight: 0,
                    ),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _searchController,
                      builder: (context, value, _) {
                        if (value.text.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IconButton(
                          tooltip: '清空',
                          onPressed: () {
                            _searchController.clear();
                            controller.setSearchQuery('');
                          },
                          icon: const Icon(Icons.close, size: 16),
                        );
                      },
                    ),
                  ),
                  onChanged: controller.setSearchQuery,
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: state.isImporting
                    ? null
                    : () => unawaited(controller.importFromFiles()),
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: const Text('导入文件'),
              ),
              OutlinedButton.icon(
                onPressed: state.isImporting ? null : _showPasteImportDialog,
                icon: const Icon(Icons.content_paste_outlined, size: 18),
                label: const Text('粘贴导入'),
              ),
              OutlinedButton.icon(
                onPressed: visibleSources.isEmpty ? null : _showExportDialog,
                icon: const Icon(Icons.ios_share_outlined, size: 18),
                label: const Text('导出'),
              ),
              if (state.isCheckingHealth)
                FilledButton.tonalIcon(
                  onPressed: controller.cancelBatchHealthCheck,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止测活'),
                )
              else
                OutlinedButton.icon(
                  onPressed: state.isImporting || visibleSources.isEmpty
                      ? null
                      : () => unawaited(controller.startBatchHealthCheck()),
                  icon: const Icon(Icons.health_and_safety_outlined, size: 18),
                  label: const Text('批量测活'),
                ),
            ],
          ),
        ),
        if (state.isImporting) const LinearProgressIndicator(minHeight: 2),
        const _HealthCheckProgressBanner(),
        if (state.statusMessage != null || state.errorMessage != null)
          _InlineBanner(
            errorMessage: state.errorMessage,
            statusMessage: state.statusMessage,
            onDismiss: controller.clearBanner,
          ),
        _SourceGroupFilterBar(
          state: state,
          onSelectGroup: controller.selectGroup,
        ),
        if (state.sources.isNotEmpty)
          _SourceHealthFilterBar(
            state: state,
            onSelectFilter: controller.setHealthFilter,
            onDisableFailed: () => unawaited(controller.disableFailedSources()),
            onDeleteFailed: () =>
                unawaited(_confirmDeleteFailedSources(controller, state.failedCount)),
          ),
        if (state.selectedIds.isNotEmpty)
          Material(
            color: theme.colorScheme.primaryContainer.withAlpha(110),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '已选 ${state.selectedIds.length} 项',
                    style: theme.textTheme.labelLarge,
                  ),
                  TextButton(
                    onPressed: controller.toggleSelectAllVisible,
                    child: const Text('全选/反选'),
                  ),
                  TextButton(
                    onPressed: () =>
                        unawaited(controller.setSelectedEnabled(true)),
                    child: const Text('批量启用'),
                  ),
                  TextButton(
                    onPressed: () =>
                        unawaited(controller.setSelectedEnabled(false)),
                    child: const Text('批量禁用'),
                  ),
                  TextButton(
                    onPressed: () => unawaited(controller.deleteSelected()),
                    child: Text(
                      '批量删除',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: _buildSourceList(
            context,
            theme,
            state,
            controller,
            visibleSources,
          ),
        ),
      ],
    );
  }

  Widget _buildSourceList(
    BuildContext context,
    ThemeData theme,
    SourcesState state,
    SourcesController controller,
    List<BookSource> visibleSources,
  ) {
    if (state.isLoading && state.sources.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.extension_outlined,
                size: 48,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                '暂无在线书源',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '支持批量导入 Legado JSON 书源集合或轻量化 JS 插件书源 (.json / .js)。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () => unawaited(controller.importFromFiles()),
                    icon: const Icon(Icons.file_open_outlined, size: 18),
                    label: const Text('导入本地书源'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _showPasteImportDialog,
                    icon: const Icon(Icons.content_paste_outlined, size: 18),
                    label: const Text('粘贴规则文本'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (visibleSources.isEmpty) {
      return Center(
        child: Text(
          '当前筛选条件下无匹配书源',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: visibleSources.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final source = visibleSources[index];
        final isSelected = state.selectedIds.contains(source.id);
        return Card(
          key: ValueKey<String>(source.id),
          elevation: 0.5,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Checkbox(
                      value: isSelected,
                      onChanged: (_) => controller.toggleSelection(source.id),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                source.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              _TagChip(
                                label:
                                    source.engineType ==
                                        SourceEngineType.jsPlugin
                                    ? 'JS'
                                    : 'Legado',
                                color: theme.colorScheme.secondaryContainer,
                              ),
                              ..._buildGroupTagChips(
                                source.groupName,
                                theme.colorScheme.surfaceContainerHighest,
                              ),
                              _CheckStatusChip(
                                status: source.lastCheckStatus,
                                errorSummary: source.lastErrorSummary,
                              ),
                            ],
                          ),
                          if (source.baseUrl.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              source.baseUrl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (source.lastCheckStatus != SourceCheckStatus.ok &&
                              source.lastErrorSummary != null &&
                              source.lastErrorSummary!.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              source.lastErrorSummary!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color:
                                    source.lastCheckStatus ==
                                        SourceCheckStatus.error
                                    ? theme.colorScheme.error
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Switch(
                      value: source.enabled,
                      onChanged: (_) =>
                          unawaited(controller.toggleEnabled(source.id)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ActionChip(
                      label: Text('权重 ${source.weight}'),
                      onPressed: () => _showWeightDialog(source),
                    ),
                    TextButton.icon(
                      onPressed: () => widget.onDebugSource(source.id),
                      icon: const Icon(Icons.bug_report_outlined, size: 16),
                      label: const Text('调试'),
                    ),
                    IconButton(
                      tooltip: '删除书源',
                      onPressed: () =>
                          unawaited(controller.deleteSource(source.id)),
                      icon: const Icon(Icons.delete_outline, size: 18),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmDeleteFailedSources(
    SourcesController controller,
    int failedCount,
  ) async {
    if (failedCount <= 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清理失效书源'),
        content: Text('确定要永久删除全部 $failedCount 个失效书源吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await controller.deleteFailedSources();
    }
  }

  Future<void> _showPasteImportDialog() async {
    final submitted = await showDialog<String>(
      context: context,
      builder: (_) => const _PasteImportDialog(),
    );
    if (submitted != null && mounted) {
      await ref
          .read(sourcesControllerProvider.notifier)
          .importFromText(submitted);
    }
  }

  Future<void> _showWeightDialog(BookSource source) async {
    final parsed = await showDialog<int>(
      context: context,
      builder: (_) => _WeightEditDialog(source: source),
    );
    if (parsed != null && mounted) {
      await ref
          .read(sourcesControllerProvider.notifier)
          .updateWeight(source.id, parsed);
    }
  }

  Future<void> _showExportDialog() async {
    final exported = await ref
        .read(sourcesControllerProvider.notifier)
        .exportSources();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导出书源内容'),
        content: SizedBox(
          width: 520,
          height: 320,
          child: SingleChildScrollView(
            child: SelectableText(
              exported,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: exported));
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制'),
          ),
        ],
      ),
    );
  }
}

class _PasteImportDialog extends StatefulWidget {
  const _PasteImportDialog();

  @override
  State<_PasteImportDialog> createState() => _PasteImportDialogState();
}

class _PasteImportDialogState extends State<_PasteImportDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('粘贴导入书源'),
      content: SizedBox(
        width: 480,
        child: TextField(
          controller: _controller,
          minLines: 6,
          maxLines: 12,
          decoration: const InputDecoration(
            hintText: '粘贴 Legado JSON 数组/对象 或 JS 插件代码...',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('导入'),
        ),
      ],
    );
  }
}

class _WeightEditDialog extends StatefulWidget {
  final BookSource source;

  const _WeightEditDialog({required this.source});

  @override
  State<_WeightEditDialog> createState() => _WeightEditDialogState();
}

class _WeightEditDialogState extends State<_WeightEditDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${widget.source.weight}');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('调整权重 · ${widget.source.name}'),
      content: TextField(
        controller: _controller,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(
          labelText: '优先级权重（整数越大越靠前）',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final value = int.tryParse(_controller.text.trim());
            Navigator.of(context).pop(value);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
