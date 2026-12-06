part of '../sources_page.dart';

List<Widget> _buildGroupTagChips(String rawGroupName, Color color) {
  final tags = SourcesState.parseGroupTags(rawGroupName);
  return <Widget>[
    for (final tag in tags.take(3)) _TagChip(label: tag, color: color),
    if (tags.length > 3) _TagChip(label: '+${tags.length - 3}', color: color),
  ];
}

class _SourceGroupFilterBar extends StatefulWidget {
  final SourcesState state;
  final void Function(String group) onSelectGroup;

  const _SourceGroupFilterBar({
    required this.state,
    required this.onSelectGroup,
  });

  @override
  State<_SourceGroupFilterBar> createState() => _SourceGroupFilterBarState();
}

class _SourceGroupFilterBarState extends State<_SourceGroupFilterBar> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && _scrollController.hasClients) {
      final delta = event.scrollDelta.dy != 0
          ? event.scrollDelta.dy
          : event.scrollDelta.dx;
      final target = (_scrollController.offset + delta).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(target);
    }
  }

  Future<void> _openAllGroupsDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _AllSourceGroupsDialog(
        state: widget.state,
        onSelectGroup: widget.onSelectGroup,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupCounts = widget.state.groupCounts;
    final groups = widget.state.groups;
    final selected = widget.state.selectedGroup;
    final displayGroups = <String>[
      if (groups.isNotEmpty) groups.first,
      if (selected != '全部' && groups.contains(selected)) selected,
      ...groups.skip(1).where((g) => g != selected),
    ];
    final showAllButton = groups.length > 6;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: Listener(
                  onPointerSignal: _handlePointerSignal,
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(
                      dragDevices: const <PointerDeviceKind>{
                        PointerDeviceKind.touch,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                      },
                    ),
                    child: ListView.separated(
                      controller: _scrollController,
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.fromLTRB(
                        16,
                        4,
                        showAllButton ? 8 : 16,
                        4,
                      ),
                      itemCount: displayGroups.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        final group = displayGroups[index];
                        final count = group == '全部'
                            ? widget.state.sources.length
                            : (groupCounts[group] ?? 0);
                        return ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 168),
                            child: Text(
                              '$group ($count)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          selected: selected == group,
                          onSelected: (_) => widget.onSelectGroup(group),
                        );
                      },
                    ),
                  ),
                ),
              ),
              if (showAllButton) ...[
                const VerticalDivider(width: 1, indent: 8, endIndent: 8),
                Padding(
                  padding: const EdgeInsets.only(left: 4, right: 12),
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                    ),
                    onPressed: () => unawaited(_openAllGroupsDialog(context)),
                    icon: const Icon(Icons.grid_view_outlined, size: 16),
                    label: Text('全部分组 (${groups.length - 1})'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _AllSourceGroupsDialog extends StatefulWidget {
  final SourcesState state;
  final void Function(String group) onSelectGroup;

  const _AllSourceGroupsDialog({
    required this.state,
    required this.onSelectGroup,
  });

  @override
  State<_AllSourceGroupsDialog> createState() => _AllSourceGroupsDialogState();
}

class _AllSourceGroupsDialogState extends State<_AllSourceGroupsDialog> {
  final TextEditingController _queryController = TextEditingController();

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final allGroups = widget.state.groups;
    final groupCounts = widget.state.groupCounts;
    final totalSourceCount = widget.state.sources.length;

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '选择书源分组',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _queryController,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '筛选分组名称...',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  border: const OutlineInputBorder(),
                  suffixIconConstraints: const BoxConstraints(
                    minWidth: 0,
                    minHeight: 0,
                  ),
                  suffixIcon: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _queryController,
                    builder: (context, value, _) {
                      if (value.text.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return IconButton(
                        tooltip: '清空',
                        onPressed: _queryController.clear,
                        icon: const Icon(Icons.close, size: 16),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _queryController,
                  builder: (context, value, _) {
                    final query = value.text.trim().toLowerCase();
                    final filteredGroups = query.isEmpty
                        ? allGroups
                        : allGroups
                              .where((g) => g.toLowerCase().contains(query))
                              .toList(growable: false);

                    if (filteredGroups.isEmpty) {
                      return Center(
                        child: Text(
                          '未找到匹配分组',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    }

                    return SingleChildScrollView(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final group in filteredGroups)
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                '$group (${group == '全部' ? totalSourceCount : (groupCounts[group] ?? 0)})',
                              ),
                              selected: widget.state.selectedGroup == group,
                              onSelected: (_) {
                                widget.onSelectGroup(group);
                                Navigator.of(context).pop();
                              },
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  final String label;
  final Color color;

  const _TagChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(6),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 168),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    );
  }
}

class _HealthCheckProgressBanner extends ConsumerWidget {
  const _HealthCheckProgressBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(
      sourcesControllerProvider.select(
        (s) => (
          isChecking: s.isCheckingHealth,
          checked: s.healthCheckedCount,
          total: s.healthTotalCount,
          ok: s.healthOkCount,
          failed: s.healthFailedCount,
        ),
      ),
    );
    if (!progress.isChecking) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final ratio = progress.total > 0
        ? (progress.checked / progress.total).clamp(0.0, 1.0)
        : null;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(value: ratio, minHeight: 3),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text(
              '测活进度 ${progress.checked}/${progress.total} · 正常 ${progress.ok} · 失效 ${progress.failed}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SourceHealthFilterBar extends StatelessWidget {
  final SourcesState state;
  final void Function(SourceHealthFilter filter) onSelectFilter;
  final VoidCallback onDisableFailed;
  final VoidCallback onDeleteFailed;

  const _SourceHealthFilterBar({
    required this.state,
    required this.onSelectFilter,
    required this.onDisableFailed,
    required this.onDeleteFailed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var okCount = 0;
    var failedCount = 0;
    var uncheckedCount = 0;
    for (final s in state.sources) {
      switch (s.lastCheckStatus) {
        case SourceCheckStatus.ok:
          okCount++;
        case SourceCheckStatus.error:
          failedCount++;
        case SourceCheckStatus.unknown:
          uncheckedCount++;
        case SourceCheckStatus.unsupported:
          break;
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                label: const Text('全部状态'),
                selected: state.healthFilter == SourceHealthFilter.all,
                onSelected: (_) => onSelectFilter(SourceHealthFilter.all),
              ),
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                label: Text('正常 ($okCount)'),
                selected: state.healthFilter == SourceHealthFilter.okOnly,
                onSelected: (_) => onSelectFilter(SourceHealthFilter.okOnly),
              ),
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                label: Text('失效 ($failedCount)'),
                selected: state.healthFilter == SourceHealthFilter.failedOnly,
                onSelected: (_) =>
                    onSelectFilter(SourceHealthFilter.failedOnly),
              ),
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                label: Text('未测 ($uncheckedCount)'),
                selected:
                    state.healthFilter == SourceHealthFilter.uncheckedOnly,
                onSelected: (_) =>
                    onSelectFilter(SourceHealthFilter.uncheckedOnly),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                ),
                onPressed: failedCount > 0 && !state.isCheckingHealth
                    ? onDisableFailed
                    : null,
                icon: const Icon(Icons.block_outlined, size: 16),
                label: const Text('禁用失效源'),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  foregroundColor: theme.colorScheme.error,
                ),
                onPressed: failedCount > 0 && !state.isCheckingHealth
                    ? onDeleteFailed
                    : null,
                icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                label: const Text('清理失效源'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _CheckStatusChip extends StatelessWidget {
  final SourceCheckStatus status;
  final String? errorSummary;

  const _CheckStatusChip({required this.status, this.errorSummary});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isTimeout =
        status == SourceCheckStatus.error &&
        errorSummary != null &&
        (errorSummary!.contains('超时') ||
            errorSummary!.toLowerCase().contains('timeout'));
    final (label, color) = switch (status) {
      SourceCheckStatus.ok => ('正常', theme.colorScheme.primaryContainer),
      SourceCheckStatus.error => (
        isTimeout ? '超时' : '异常',
        theme.colorScheme.errorContainer,
      ),
      SourceCheckStatus.unsupported => (
        '暂不支持',
        theme.colorScheme.tertiaryContainer,
      ),
      SourceCheckStatus.unknown => (
        '未测',
        theme.colorScheme.surfaceContainerHighest,
      ),
    };
    return _TagChip(label: label, color: color);
  }
}

class _InlineBanner extends StatelessWidget {
  final String? errorMessage;
  final String? statusMessage;
  final VoidCallback onDismiss;

  const _InlineBanner({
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(
              isError ? Icons.error_outline : Icons.check_circle_outline,
              color: fgColor,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: fgColor),
              ),
            ),
            IconButton(
              onPressed: onDismiss,
              icon: Icon(Icons.close, color: fgColor, size: 16),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}
