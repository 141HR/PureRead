part of '../sources_page.dart';

class _ReplaceRulesTab extends ConsumerStatefulWidget {
  const _ReplaceRulesTab();

  @override
  ConsumerState<_ReplaceRulesTab> createState() => _ReplaceRulesTabState();
}

class _ReplaceRulesTabState extends ConsumerState<_ReplaceRulesTab> {
  final TextEditingController _searchController = TextEditingController();
  late final TextEditingController _previewInputController;

  @override
  void initState() {
    super.initState();
    _previewInputController = TextEditingController(
      text: kDefaultSanitizePreviewSample,
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    _previewInputController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(replaceRulesControllerProvider);
    final controller = ref.read(replaceRulesControllerProvider.notifier);
    final theme = Theme.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= kDesktopLayoutBreakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 5,
                child: _buildRulesColumn(context, theme, state, controller),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 5,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: _buildLivePreviewPanel(theme, state, controller),
                ),
              ),
            ],
          );
        }

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _buildRulesToolbar(context, state, controller),
            if (state.statusMessage != null || state.errorMessage != null) ...[
              const SizedBox(height: 8),
              _InlineBanner(
                errorMessage: state.errorMessage,
                statusMessage: state.statusMessage,
                onDismiss: controller.clearBanner,
              ),
            ],
            const SizedBox(height: 10),
            ..._buildRuleCards(context, theme, state, controller),
            const SizedBox(height: 16),
            _buildLivePreviewPanel(theme, state, controller),
          ],
        );
      },
    );
  }

  Widget _buildRulesColumn(
    BuildContext context,
    ThemeData theme,
    ReplaceRulesState state,
    ReplaceRulesController controller,
  ) {
    final rules = state.filteredRules;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: _buildRulesToolbar(context, state, controller),
        ),
        if (state.statusMessage != null || state.errorMessage != null)
          _InlineBanner(
            errorMessage: state.errorMessage,
            statusMessage: state.statusMessage,
            onDismiss: controller.clearBanner,
          ),
        Expanded(
          child: rules.isEmpty
              ? Center(
                  child: Text(
                    '暂无匹配的净化规则',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: rules.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => _RuleCard(
                    rule: rules[index],
                    onToggle: () =>
                        unawaited(controller.toggleRuleEnabled(rules[index].id)),
                    onEdit: () => _showRuleEditorDialog(existing: rules[index]),
                    onDelete: () =>
                        unawaited(controller.deleteRule(rules[index].id)),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildRulesToolbar(
    BuildContext context,
    ReplaceRulesState state,
    ReplaceRulesController controller,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: TextField(
                controller: _searchController,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '搜索规则名称或正则...',
                  prefixIcon: Icon(Icons.search, size: 18),
                  border: OutlineInputBorder(),
                ),
                onChanged: controller.setSearchQuery,
              ),
            ),
            FilledButton.icon(
              onPressed: _showRuleEditorDialog,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('新增规则'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: const Text('全部作用域'),
              selected: state.scopeFilter == null,
              onSelected: (_) => controller.setScopeFilter(null),
            ),
            ChoiceChip(
              label: const Text('全局'),
              selected: state.scopeFilter == RuleScopeType.global,
              onSelected: (_) => controller.setScopeFilter(RuleScopeType.global),
            ),
            ChoiceChip(
              label: const Text('指定书源'),
              selected: state.scopeFilter == RuleScopeType.source,
              onSelected: (_) => controller.setScopeFilter(RuleScopeType.source),
            ),
            ChoiceChip(
              label: const Text('指定书籍'),
              selected: state.scopeFilter == RuleScopeType.book,
              onSelected: (_) => controller.setScopeFilter(RuleScopeType.book),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _buildRuleCards(
    BuildContext context,
    ThemeData theme,
    ReplaceRulesState state,
    ReplaceRulesController controller,
  ) {
    final rules = state.filteredRules;
    if (rules.isEmpty) {
      return <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Center(
            child: Text(
              '暂无匹配的净化规则',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ];
    }
    return rules
        .map(
          (rule) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _RuleCard(
              rule: rule,
              onToggle: () => unawaited(controller.toggleRuleEnabled(rule.id)),
              onEdit: () => _showRuleEditorDialog(existing: rule),
              onDelete: () => unawaited(controller.deleteRule(rule.id)),
            ),
          ),
        )
        .toList(growable: false);
  }

  Widget _buildLivePreviewPanel(
    ThemeData theme,
    ReplaceRulesState state,
    ReplaceRulesController controller,
  ) {
    final validSourceIds = state.availableSources.map((s) => s.id).toSet();
    final validBookIds = state.availableBooks.map((b) => b.id).toSet();
    final selectedSourceId =
        state.previewSourceId != null &&
            validSourceIds.contains(state.previewSourceId)
        ? state.previewSourceId
        : null;
    final selectedBookId =
        state.previewBookId != null &&
            validBookIds.contains(state.previewBookId)
        ? state.previewBookId
        : null;

    return Card(
      elevation: 0.5,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '实时净化预览 (ContentSanitizer)',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: () => unawaited(controller.runPreview()),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                  label: const Text('运行净化'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: 220,
                  child: DropdownButtonFormField<String?>(
                    key: ValueKey<String?>('preview_src_$selectedSourceId'),
                    initialValue: selectedSourceId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '模拟书源作用域',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: <DropdownMenuItem<String?>>[
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('仅全局 / 不限书源'),
                      ),
                      ...state.availableSources.map(
                        (s) => DropdownMenuItem<String?>(
                          value: s.id,
                          child: Text(s.name, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      unawaited(
                        controller.updatePreviewContext(
                          sourceId: value,
                          clearSourceId: value == null,
                        ),
                      );
                    },
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: DropdownButtonFormField<String?>(
                    key: ValueKey<String?>('preview_book_$selectedBookId'),
                    initialValue: selectedBookId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '模拟书籍作用域',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: <DropdownMenuItem<String?>>[
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('不限书籍'),
                      ),
                      ...state.availableBooks.map(
                        (b) => DropdownMenuItem<String?>(
                          value: b.id,
                          child: Text(b.title, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      unawaited(
                        controller.updatePreviewContext(
                          bookId: value,
                          clearBookId: value == null,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _previewInputController,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '待净化原始文本',
                border: OutlineInputBorder(),
              ),
              onChanged: (text) =>
                  unawaited(controller.updatePreviewContext(rawText: text)),
            ),
            const SizedBox(height: 12),
            Text(
              '净化输出预览',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withAlpha(110),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                state.previewSanitizedText,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showRuleEditorDialog({ReplaceRule? existing}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _RuleEditorDialog(existing: existing),
    );
    if (saved == true && mounted) {
      await ref.read(replaceRulesControllerProvider.notifier).runPreview();
    }
  }
}
