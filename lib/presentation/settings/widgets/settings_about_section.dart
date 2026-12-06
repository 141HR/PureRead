part of '../settings_page.dart';

class _AboutSectionCard extends ConsumerStatefulWidget {
  const _AboutSectionCard();

  @override
  ConsumerState<_AboutSectionCard> createState() => _AboutSectionCardState();
}

class _AboutSectionCardState extends ConsumerState<_AboutSectionCard> {
  final TextEditingController _customMirrorController = TextEditingController();
  bool _customMirrorDirty = false;
  String? _customMirrorError;

  @override
  void dispose() {
    _customMirrorController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = ref.watch(
      appUpdateControllerProvider.select(
        (s) => (
          phase: s.phase,
          isBusy: s.isBusy,
          hasUpdate: s.hasUpdate,
          currentVersionDisplay: s.currentVersion.fullDisplay,
          primaryAbi: s.runtimeInfo.supportedAbis.isNotEmpty
              ? s.runtimeInfo.supportedAbis.first
              : null,
          releaseTag: s.release?.version.displayTag,
          previousUpdateNotice: s.previousUpdateNotice,
          errorMessage: s.errorMessage,
          statusMessage: s.statusMessage,
          mirrorMode: s.mirrorSettings.mode,
          customMirrorUrl: s.mirrorSettings.customMirrorUrl,
          autoCheckOnLaunch: s.autoCheckOnLaunch,
        ),
      ),
    );
    final updateController = ref.read(appUpdateControllerProvider.notifier);

    final persistedCustom = selected.customMirrorUrl;
    if (!_customMirrorDirty && _customMirrorController.text != persistedCustom) {
      _customMirrorController.text = persistedCustom;
    }

    final archLabel = selected.primaryAbi != null
        ? ' (${selected.primaryAbi})'
        : '';
    final versionDisplay = '${selected.currentVersionDisplay}$archLabel';
    final isChecking = selected.phase == AppUpdatePhase.checking;

    return _SectionCardShell(
      icon: Icons.verified_user_outlined,
      title: '关于 PureRead（净读）',
      subtitle: '专注纯本地极致单机阅读与安全可控数据主权',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _InfoKeyValueRow(label: '应用版本', value: versionDisplay),
          const SizedBox(height: 6),
          const _InfoKeyValueRow(
            label: '开源协议',
            value: 'MIT License',
          ),
          const Divider(height: 22),
          Row(
            children: [
              Text(
                '应用更新（正式版）',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              if (selected.hasUpdate && selected.releaseTag != null)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('新版本 ${selected.releaseTag}'),
                )
              else if (selected.phase == AppUpdatePhase.upToDate)
                const Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('已是最新'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (selected.previousUpdateNotice != null) ...[
            _InlineUpdateBanner(
              isError: true,
              text: selected.previousUpdateNotice!,
              onDismiss: updateController.clearMessages,
            ),
            const SizedBox(height: 8),
          ] else if (selected.errorMessage != null) ...[
            _InlineUpdateBanner(
              isError: true,
              text: selected.errorMessage!,
              onDismiss: updateController.clearMessages,
            ),
            const SizedBox(height: 8),
          ] else if (selected.statusMessage != null) ...[
            _InlineUpdateBanner(
              isError: false,
              text: selected.statusMessage!,
              onDismiss: updateController.clearMessages,
            ),
            const SizedBox(height: 8),
          ],
          const _AboutDownloadProgressSection(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (selected.hasUpdate && selected.releaseTag != null)
                FilledButton.icon(
                  onPressed: () => showAppUpdateDialog(context),
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text(
                    selected.phase == AppUpdatePhase.readyToInstall
                        ? '安装 ${selected.releaseTag}'
                        : '查看新版本 ${selected.releaseTag}',
                  ),
                ),
              OutlinedButton.icon(
                onPressed: selected.isBusy
                    ? null
                    : () async {
                        final res = await updateController.checkForUpdates();
                        if (res != null && res.hasUpdate && context.mounted) {
                          await showAppUpdateDialog(context);
                        }
                      },
                icon: Icon(
                  isChecking ? Icons.sync : Icons.update_outlined,
                  size: 18,
                ),
                label: Text(isChecking ? '正在检查...' : '检查更新'),
              ),
              TextButton.icon(
                onPressed: () =>
                    updateController.openReleasePage(preferGitee: true),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Gitee 发布页'),
              ),
              TextButton.icon(
                onPressed: () =>
                    updateController.openReleasePage(preferGitee: false),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('GitHub 发布页'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '更新下载线路',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                selected: selected.mirrorMode == UpdateMirrorMode.auto,
                label: const Text('自动优选（Gitee / CDN / 代理）'),
                onSelected: selected.isBusy
                    ? null
                    : (_) => updateController.setMirrorMode(
                        UpdateMirrorMode.auto,
                      ),
              ),
              ChoiceChip(
                selected: selected.mirrorMode == UpdateMirrorMode.officialOnly,
                label: const Text('仅 GitHub 官方'),
                onSelected: selected.isBusy
                    ? null
                    : (_) => updateController.setMirrorMode(
                        UpdateMirrorMode.officialOnly,
                      ),
              ),
              ChoiceChip(
                selected: selected.mirrorMode == UpdateMirrorMode.custom,
                label: const Text('自定义镜像 / 代理'),
                onSelected: selected.isBusy
                    ? null
                    : (_) => updateController.setMirrorMode(
                        UpdateMirrorMode.custom,
                      ),
              ),
            ],
          ),
          if (selected.mirrorMode == UpdateMirrorMode.custom ||
              persistedCustom.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _customMirrorController,
                    enabled: !selected.isBusy,
                    onChanged: (_) {
                      _customMirrorDirty = true;
                      if (_customMirrorError != null) {
                        setState(() => _customMirrorError = null);
                      }
                    },
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      labelText: '自定义加速代理前缀或 latest.json 地址',
                      hintText: 'https://proxy.example.com/',
                      errorText: _customMirrorError,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: selected.isBusy
                      ? null
                      : () async {
                          final err = await updateController
                              .saveCustomMirrorUrl(_customMirrorController.text);
                          if (!mounted) return;
                          setState(() {
                            _customMirrorError = err;
                            if (err == null) {
                              _customMirrorDirty = false;
                            }
                          });
                        },
                  child: const Text('保存'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('启动时静默检查更新'),
            subtitle: const Text('默认关闭；开启后仅在冷启动时静默查询正式版公开清单'),
            value: selected.autoCheckOnLaunch,
            onChanged: selected.isBusy
                ? null
                : updateController.setAutoCheckOnLaunch,
          ),
          const Divider(height: 18),
          Text(
            '零遥测与隐私承诺：PureRead 100% 本地运行，内置零第三方统计或遥测上报；除您自行配置并主动触发的在线书源请求，以及您手动检查更新或主动开启「启动时静默检查更新」后的版本清单查询外，绝不主动发起任何外部联网通信。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '合规声明：本软件为纯本地阅读与规则解析工具，不内置任何小说内容与默认书源。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _AboutDownloadProgressSection extends ConsumerWidget {
  const _AboutDownloadProgressSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(
      appUpdateControllerProvider.select(
        (s) => (
          isDownloading: s.phase == AppUpdatePhase.downloading,
          receivedBytes: s.receivedBytes,
          totalBytes: s.totalBytes,
          downloadFraction: s.downloadFraction,
        ),
      ),
    );
    if (!progress.isDownloading) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final counter = progress.totalBytes > 0
        ? '${formatByteSize(progress.receivedBytes)} / ${formatByteSize(progress.totalBytes)}'
        : formatByteSize(progress.receivedBytes);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(value: progress.downloadFraction, minHeight: 3),
          const SizedBox(height: 4),
          Text(
            counter,
            textAlign: TextAlign.end,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineUpdateBanner extends StatelessWidget {
  final bool isError;
  final String text;
  final VoidCallback onDismiss;

  const _InlineUpdateBanner({
    required this.isError,
    required this.text,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg = isError
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.secondaryContainer;
    final fg = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSecondaryContainer;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 16,
            color: fg,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: fg),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            onPressed: onDismiss,
            icon: Icon(Icons.close, size: 16, color: fg),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
