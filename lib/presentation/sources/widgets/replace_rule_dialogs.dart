part of '../sources_page.dart';

class _RuleEditorDialog extends ConsumerStatefulWidget {
  final ReplaceRule? existing;

  const _RuleEditorDialog({this.existing});

  @override
  ConsumerState<_RuleEditorDialog> createState() => _RuleEditorDialogState();
}

class _RuleEditorDialogState extends ConsumerState<_RuleEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _groupCtrl;
  late final TextEditingController _patternCtrl;
  late final TextEditingController _replaceCtrl;
  late final TextEditingController _targetCtrl;
  late final TextEditingController _orderCtrl;

  late bool _isRegex;
  late RuleScopeType _scopeType;
  late bool _enabled;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _groupCtrl = TextEditingController(text: existing?.groupName ?? '通用');
    _patternCtrl = TextEditingController(text: existing?.pattern ?? '');
    _replaceCtrl = TextEditingController(text: existing?.replacement ?? '');
    _targetCtrl = TextEditingController(text: existing?.scopeTargetId ?? '');
    _orderCtrl = TextEditingController(text: '${existing?.sortOrder ?? 0}');
    _isRegex = existing?.isRegex ?? true;
    _scopeType = existing?.scopeType ?? RuleScopeType.global;
    _enabled = existing?.enabled ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _groupCtrl.dispose();
    _patternCtrl.dispose();
    _replaceCtrl.dispose();
    _targetCtrl.dispose();
    _orderCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return AlertDialog(
      title: Text(existing == null ? '新增净化规则' : '编辑净化规则'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '规则名称',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _patternCtrl,
                decoration: const InputDecoration(
                  labelText: '匹配模式（正则或纯文本）',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _replaceCtrl,
                decoration: const InputDecoration(
                  labelText: '替换为（留空即删除）',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<RuleScopeType>(
                      initialValue: _scopeType,
                      decoration: const InputDecoration(
                        labelText: '作用域',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: const <DropdownMenuItem<RuleScopeType>>[
                        DropdownMenuItem(
                          value: RuleScopeType.global,
                          child: Text('全局 (global)'),
                        ),
                        DropdownMenuItem(
                          value: RuleScopeType.source,
                          child: Text('指定书源 (source)'),
                        ),
                        DropdownMenuItem(
                          value: RuleScopeType.book,
                          child: Text('指定书籍 (book)'),
                        ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _scopeType = value);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 110,
                    child: TextField(
                      controller: _orderCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '排序权重',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              if (_scopeType != RuleScopeType.global) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _targetCtrl,
                  decoration: InputDecoration(
                    labelText: _scopeType == RuleScopeType.source
                        ? '目标书源 ID'
                        : '目标书籍 ID',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('正则表达式模式'),
                value: _isRegex,
                onChanged: (v) => setState(() => _isRegex = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('启用该规则'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              if (_validationError != null)
                Text(
                  _validationError!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () async {
            final err = ReplaceRulesController.validatePattern(
              _patternCtrl.text,
              isRegex: _isRegex,
            );
            if (_nameCtrl.text.trim().isEmpty) {
              setState(() => _validationError = '规则名称不能为空');
              return;
            }
            if (err != null) {
              setState(() => _validationError = err);
              return;
            }
            if (_scopeType != RuleScopeType.global &&
                _targetCtrl.text.trim().isEmpty) {
              setState(() => _validationError = '请输入目标作用域 ID');
              return;
            }
            final ok = await ref
                .read(replaceRulesControllerProvider.notifier)
                .saveRule(
                  id: existing?.id,
                  name: _nameCtrl.text,
                  groupName: _groupCtrl.text,
                  pattern: _patternCtrl.text,
                  replacement: _replaceCtrl.text,
                  isRegex: _isRegex,
                  scopeType: _scopeType,
                  scopeTargetId: _targetCtrl.text,
                  enabled: _enabled,
                  sortOrder: int.tryParse(_orderCtrl.text.trim()) ?? 0,
                );
            if (ok && context.mounted) {
              Navigator.of(context).pop(true);
            }
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _RuleCard extends StatelessWidget {
  final ReplaceRule rule;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _RuleCard({
    required this.rule,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scopeText = switch (rule.scopeType) {
      RuleScopeType.global => '全局',
      RuleScopeType.source => '书源:${rule.scopeTargetId ?? ''}',
      RuleScopeType.book => '书籍:${rule.scopeTargetId ?? ''}',
    };

    return Card(
      elevation: 0.5,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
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
                        rule.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      _TagChip(
                        label: scopeText,
                        color: theme.colorScheme.secondaryContainer,
                      ),
                      _TagChip(
                        label: rule.isRegex ? '正则' : '文本',
                        color: theme.colorScheme.surfaceContainerHighest,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${rule.pattern}  ->  ${rule.replacement.isEmpty ? "<删除>" : rule.replacement}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Switch(value: rule.enabled, onChanged: (_) => onToggle()),
            IconButton(
              tooltip: '编辑规则',
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 18),
            ),
            IconButton(
              tooltip: '删除规则',
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
