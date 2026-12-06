part of '../settings_page.dart';

class _SectionCardShell extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  const _SectionCardShell({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: theme.colorScheme.primary, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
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
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

class _BackupSectionCard extends StatelessWidget {
  final BackupState state;
  final ValueChanged<bool> onToggleIncludeFonts;
  final Future<String?> Function() onExport;
  final VoidCallback onExportToPath;
  final VoidCallback onPickAndInspect;

  const _BackupSectionCard({
    required this.state,
    required this.onToggleIncludeFonts,
    required this.onExport,
    required this.onExportToPath,
    required this.onPickAndInspect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _SectionCardShell(
      icon: Icons.archive_outlined,
      title: '本地整库备份与恢复',
      subtitle: '导出或校验导入 .pureread.zip 本地整库备份包',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withAlpha(140),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '备份范围说明',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '包含：书架元数据、分组、阅读进度 (charOffset)、书签、书源、净化规则、阅读主题与设置。',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  '不包含：在线章节正文缓存及本地超大 TXT / EPUB 原始文件本身；恢复后若原本地路径变更，可在书架重新关联源文件，原阅读进度与书签完整保留。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('导出时打包自定义字体 (.ttf / .otf)'),
            value: state.includeCustomFonts,
            onChanged: state.isBusy ? null : onToggleIncludeFonts,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: state.isBusy ? null : onExport,
                icon: const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('导出备份'),
              ),
              OutlinedButton.icon(
                onPressed: state.isBusy ? null : onPickAndInspect,
                icon: const Icon(Icons.file_upload_outlined, size: 18),
                label: const Text('导入并校验'),
              ),
              TextButton.icon(
                onPressed: state.isBusy ? null : onExportToPath,
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text('指定路径导出'),
              ),
            ],
          ),
          if (state.lastExportedPath != null) ...[
            const SizedBox(height: 12),
            Text(
              '最近导出：${state.lastExportedPath}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SnapshotsSectionCard extends StatelessWidget {
  final List<String> snapshots;

  const _SnapshotsSectionCard({required this.snapshots});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _SectionCardShell(
      icon: Icons.history_outlined,
      title: '数据库自动快照',
      subtitle: '升级迁移或执行备份恢复前自动生成，滚动保留最近 3 份安全快照',
      child: snapshots.isEmpty
          ? Text(
              '暂无历史快照（执行数据库升级或备份恢复前将自动生成）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : Column(
              children: [
                for (var i = 0; i < snapshots.length; i++)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.storage_outlined,
                      size: 20,
                      color: theme.colorScheme.primary,
                    ),
                    title: Text(
                      _displayFileName(snapshots[i]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      snapshots[i],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: i == 0
                        ? Chip(
                            label: const Text('最新'),
                            visualDensity: VisualDensity.compact,
                            labelStyle: theme.textTheme.labelSmall,
                          )
                        : null,
                  ),
              ],
            ),
    );
  }
}

class _CacheSectionCard extends StatelessWidget {
  final CacheStats cacheStats;
  final bool isBusy;
  final VoidCallback onClearCache;

  const _CacheSectionCard({
    required this.cacheStats,
    required this.isBusy,
    required this.onClearCache,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sizeLabel = formatByteSize(cacheStats.totalBytes);

    return _SectionCardShell(
      icon: Icons.cleaning_services_outlined,
      title: '章节缓存管理',
      subtitle: '清理在线章节正文缓存与临时文件，不影响书架、阅读进度与书签',
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sizeLabel,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '已缓存 ${cacheStats.cachedFileCount} 个在线章节文件',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton.icon(
            onPressed: isBusy ? null : onClearCache,
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: const Text('清理章节缓存'),
          ),
        ],
      ),
    );
  }
}

class _ThemeAndFontCard extends StatelessWidget {
  final BackupState state;
  final ValueChanged<String> onSelectTheme;
  final VoidCallback onImportFont;
  final VoidCallback onResetFont;

  const _ThemeAndFontCard({
    required this.state,
    required this.onSelectTheme,
    required this.onImportFont,
    required this.onResetFont,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = state.activeTheme;
    final currentFontLabel = (active == null || active.fontFamily == 'system')
        ? '系统默认字体'
        : active.fontFamily;

    return _SectionCardShell(
      icon: Icons.palette_outlined,
      title: '阅读主题与字体',
      subtitle: '预设阅读配色、排版主题切换与本地自定义字体管理',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (state.availableThemes.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final item in state.availableThemes)
                  ChoiceChip(
                    selected: item.id == active?.id,
                    avatar: CircleAvatar(
                      backgroundColor: Color(item.bgColor),
                      radius: 9,
                    ),
                    label: Text(item.name),
                    onSelected: state.isBusy
                        ? null
                        : (_) => onSelectTheme(item.id),
                  ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前主题：${active?.name ?? '米白护眼'}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '当前字体：$currentFontLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: state.isBusy ? null : onImportFont,
                    icon: const Icon(Icons.font_download_outlined, size: 18),
                    label: const Text('导入字体'),
                  ),
                  if (active != null && active.fontFamily != 'system')
                    TextButton(
                      onPressed: state.isBusy ? null : onResetFont,
                      child: const Text('恢复默认'),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoKeyValueRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoKeyValueRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
