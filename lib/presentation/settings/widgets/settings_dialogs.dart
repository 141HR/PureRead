part of '../settings_page.dart';

Future<void> _handlePickAndInspectBackup(
  BuildContext context,
  WidgetRef ref,
) async {
  final controller = ref.read(backupControllerProvider.notifier);
  final manifest = await controller.pickAndInspectBackup();
  if (manifest == null || !context.mounted) return;

  final archivePath = ref.read(backupControllerProvider).inspectedArchivePath;
  if (archivePath == null) return;

  final mode = await showDialog<BackupRestoreMode>(
    context: context,
    builder: (dialogContext) => _RestorePreviewDialog(
      archivePath: archivePath,
      manifest: manifest,
    ),
  );

  if (!context.mounted) return;
  if (mode == null) {
    controller.clearInspectedBackup();
    return;
  }

  await controller.restoreBackup(mode: mode, archivePath: archivePath);
}

Future<void> _showCustomExportPathDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final pathResolver = ref.read(backupExportPathResolverProvider);
  final defaultPath = await pathResolver(DateTime.now().toUtc());
  if (!context.mounted) return;

  final textController = TextEditingController(text: defaultPath);
  String? chosenPath;
  try {
    chosenPath = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('指定备份导出路径'),
        content: TextField(
          controller: textController,
          decoration: const InputDecoration(
            labelText: '目标归档文件路径',
            border: OutlineInputBorder(),
          ),
          minLines: 1,
          maxLines: 2,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(textController.text.trim()),
            child: const Text('开始导出'),
          ),
        ],
      ),
    );
  } finally {
    textController.dispose();
  }

  if (chosenPath == null || chosenPath.isEmpty || !context.mounted) return;
  await ref
      .read(backupControllerProvider.notifier)
      .exportBackup(targetArchivePath: chosenPath);
}

class _RestorePreviewDialog extends StatelessWidget {
  final String archivePath;
  final BackupManifest manifest;

  const _RestorePreviewDialog({
    required this.archivePath,
    required this.manifest,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final counts = manifest.recordCounts;
    final exportedLocal = manifest.exportedAt.toLocal();
    final exportedText =
        '${exportedLocal.year.toString().padLeft(4, '0')}-'
        '${exportedLocal.month.toString().padLeft(2, '0')}-'
        '${exportedLocal.day.toString().padLeft(2, '0')} '
        '${exportedLocal.hour.toString().padLeft(2, '0')}:'
        '${exportedLocal.minute.toString().padLeft(2, '0')}:'
        '${exportedLocal.second.toString().padLeft(2, '0')}';

    final summaryEntries = <(String, int)>[
      ('书架分组', counts['book_groups'] ?? 0),
      ('书籍', counts['books'] ?? 0),
      ('阅读进度', counts['reading_progress'] ?? 0),
      ('书签', counts['bookmarks'] ?? 0),
      ('书源', counts['book_sources'] ?? 0),
      ('净化规则', counts['replace_rules'] ?? 0),
      ('阅读主题', counts['reader_themes'] ?? 0),
      ('全局设置', counts['app_settings'] ?? 0),
      ('自定义字体', counts['fonts'] ?? 0),
    ];

    return AlertDialog(
      title: const Text('备份包校验通过'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _displayFileName(archivePath),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              _InfoKeyValueRow(
                label: '格式版本',
                value: 'v${manifest.formatVersion}',
              ),
              const SizedBox(height: 4),
              _InfoKeyValueRow(label: '应用版本', value: manifest.appVersion),
              const SizedBox(height: 4),
              _InfoKeyValueRow(
                label: 'Schema',
                value: 'v${manifest.schemaVersion}',
              ),
              const SizedBox(height: 4),
              _InfoKeyValueRow(label: '导出时间', value: exportedText),
              const Divider(height: 20),
              Text(
                '包含记录统计',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in summaryEntries)
                    Chip(
                      label: Text('${entry.$1}: ${entry.$2}'),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '提示：执行恢复前将自动生成当前数据库的安全快照；覆盖恢复会清空本地现有书架与配置并替换为备份内容，合并恢复会保留本地其余记录并合并导入。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: () =>
              Navigator.of(context).pop(BackupRestoreMode.merge),
          child: const Text('合并恢复'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(BackupRestoreMode.overwrite),
          child: const Text('覆盖恢复'),
        ),
      ],
    );
  }
}
