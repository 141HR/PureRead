import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/backup/backup_providers.dart';
import '../../application/update/update.dart';
import '../../domain/domain.dart';

/// Displays the responsive in-app update dialog bound to [appUpdateControllerProvider].
Future<void> showAppUpdateDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => const AppUpdateDialog(),
  );
}

/// Interactive dialog showing release notes, source/mirror telemetry, download
/// progress, SHA-256 verification state, and native Android/Windows install actions.
class AppUpdateDialog extends ConsumerWidget {
  const AppUpdateDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appUpdateControllerProvider);
    final controller = ref.read(appUpdateControllerProvider.notifier);
    final theme = Theme.of(context);
    final release = state.release;

    if (release == null) {
      return AlertDialog(
        title: const Text('应用更新'),
        content: const Text('当前暂无可展示的更新版本信息。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    }

    final asset = state.matchedAsset;
    final hasValidChecksum = isValidSha256Hex(state.expectedSha256);
    final isWindows = state.runtimeInfo.platform == AppTargetPlatform.windows;
    final notesText = release.body.trim().isEmpty
        ? '该版本暂未提供详细更新日志。'
        : release.body.trim();

    return PopScope(
      canPop: !state.isBusy,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.system_update_alt, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                state.hasUpdate
                    ? '发现新版本 ${release.version.displayTag}'
                    : 'PureRead ${release.version.displayTag}',
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '版本变更：${state.currentVersion.displayTag} → ${release.version.displayTag}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.dns_outlined, size: 16),
                      label: Text('清单：${release.manifestSourceLabel}'),
                    ),
                    if (asset != null)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.inventory_2_outlined, size: 16),
                        label: Text(
                          asset.sizeBytes > 0
                              ? '${asset.name} (${formatByteSize(asset.sizeBytes)})'
                              : asset.name,
                        ),
                      ),
                    if (state.activeDownloadSourceLabel != null)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.route_outlined, size: 16),
                        label: Text('线路：${state.activeDownloadSourceLabel}'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _IntegrityStatusBanner(
                  hasValidExpectedChecksum: hasValidChecksum,
                  verifiedSha256: state.verifiedSha256,
                ),
                const SizedBox(height: 12),
                Text(
                  '更新说明',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 190),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withAlpha(120),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      notesText,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
                if (state.phase == AppUpdatePhase.downloading ||
                    state.phase == AppUpdatePhase.verifying ||
                    state.phase == AppUpdatePhase.extracting ||
                    state.phase == AppUpdatePhase.installing) ...[
                  const SizedBox(height: 14),
                  LinearProgressIndicator(
                    value: state.phase == AppUpdatePhase.downloading
                        ? state.downloadFraction
                        : null,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          state.statusMessage ?? '处理中...',
                          style: theme.textTheme.bodySmall,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (state.phase == AppUpdatePhase.downloading) ...[
                        const SizedBox(width: 8),
                        Text(
                          _formatProgressCounts(state),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ] else if (state.phase == AppUpdatePhase.permissionRequired) ...[
                  const SizedBox(height: 12),
                  _MessageCallout(
                    isError: false,
                    icon: Icons.security_outlined,
                    text:
                        state.statusMessage ??
                        '请在系统设置中授予 PureRead「安装未知应用」权限后返回点击「已授权，继续安装」。',
                  ),
                ] else if (state.errorMessage != null) ...[
                  const SizedBox(height: 12),
                  _MessageCallout(
                    isError: true,
                    icon: Icons.error_outline,
                    text: state.errorMessage!,
                  ),
                ] else if (state.statusMessage != null) ...[
                  const SizedBox(height: 12),
                  _MessageCallout(
                    isError: false,
                    icon: Icons.check_circle_outline,
                    text: state.statusMessage!,
                  ),
                ],
                if (asset == null) ...[
                  const SizedBox(height: 12),
                  const _MessageCallout(
                    isError: true,
                    icon: Icons.info_outline,
                    text: '当前设备平台或 CPU 架构未匹配到自动安装包，请前往发布页手动选择下载。',
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: _buildActions(
          context: context,
          state: state,
          controller: controller,
          asset: asset,
          hasValidChecksum: hasValidChecksum,
          isWindows: isWindows,
        ),
      ),
    );
  }

  List<Widget> _buildActions({
    required BuildContext context,
    required AppUpdateState state,
    required AppUpdateController controller,
    required AppUpdateAsset? asset,
    required bool hasValidChecksum,
    required bool isWindows,
  }) {
    if (state.phase == AppUpdatePhase.downloading ||
        state.phase == AppUpdatePhase.checking) {
      return [
        OutlinedButton(
          onPressed: controller.cancelActiveTransfer,
          child: const Text('取消下载'),
        ),
      ];
    }

    if (state.phase == AppUpdatePhase.verifying ||
        state.phase == AppUpdatePhase.extracting ||
        state.phase == AppUpdatePhase.installing) {
      return const [
        TextButton(
          onPressed: null,
          child: Text('请稍候...'),
        ),
      ];
    }

    final actions = <Widget>[
      TextButton(
        onPressed: () {
          controller.openReleasePage(preferGitee: true);
        },
        child: const Text('Gitee 下载'),
      ),
      TextButton(
        onPressed: () {
          controller.openReleasePage(preferGitee: false);
        },
        child: const Text('GitHub 下载'),
      ),
    ];

    if (state.phase == AppUpdatePhase.permissionRequired) {
      actions.add(
        OutlinedButton(
          onPressed: controller.openUnknownSourcesSettings,
          child: const Text('前往授权'),
        ),
      );
      actions.add(
        FilledButton(
          onPressed: controller.installDownloadedUpdate,
          child: const Text('已授权，继续安装'),
        ),
      );
      return actions;
    }

    if (state.phase == AppUpdatePhase.readyToInstall &&
        state.downloadedFilePath != null) {
      if (isWindows) {
        actions.add(
          OutlinedButton(
            onPressed: controller.revealDownloadedFile,
            child: const Text('打开目录'),
          ),
        );
      }
      actions.add(
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后安装'),
        ),
      );
      actions.add(
        FilledButton.icon(
          onPressed: controller.installDownloadedUpdate,
          icon: const Icon(Icons.install_desktop_outlined, size: 18),
          label: Text(isWindows ? '安装并重启' : '立即安装'),
        ),
      );
      return actions;
    }

    if (state.hasUpdate) {
      actions.add(
        TextButton(
          onPressed: () async {
            await controller.skipCurrentRelease();
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          },
          child: const Text('忽略此版本'),
        ),
      );
    }

    actions.add(
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('关闭'),
      ),
    );

    if (state.hasUpdate && asset != null && hasValidChecksum) {
      actions.add(
        FilledButton.icon(
          onPressed: controller.downloadUpdate,
          icon: const Icon(Icons.download_outlined, size: 18),
          label: const Text('下载并更新'),
        ),
      );
    }

    return actions;
  }

  static String _formatProgressCounts(AppUpdateState state) {
    final received = formatByteSize(state.receivedBytes);
    if (state.totalBytes <= 0) return received;
    final pct = ((state.downloadFraction ?? 0) * 100).round();
    return '$received / ${formatByteSize(state.totalBytes)} ($pct%)';
  }
}

class _IntegrityStatusBanner extends StatelessWidget {
  final bool hasValidExpectedChecksum;
  final String? verifiedSha256;

  const _IntegrityStatusBanner({
    required this.hasValidExpectedChecksum,
    required this.verifiedSha256,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (verifiedSha256 != null && verifiedSha256!.isNotEmpty) {
      return Row(
        children: [
          Icon(
            Icons.verified_outlined,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'SHA-256 已通过本地完整性验证 (${verifiedSha256!.substring(0, 12)}…)',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
    }
    if (hasValidExpectedChecksum) {
      return Row(
        children: [
          Icon(
            Icons.shield_outlined,
            size: 16,
            color: theme.colorScheme.secondary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '已启用强制 SHA-256 防篡改校验，镜像异常将自动切换下一线路',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        Icon(
          Icons.warning_amber_outlined,
          size: 16,
          color: theme.colorScheme.error,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '未获取到有效 SHA-256 校验和，已禁止应用内安装；请前往官方发布页核验后手动下载',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      ],
    );
  }
}

class _MessageCallout extends StatelessWidget {
  final bool isError;
  final IconData icon;
  final String text;

  const _MessageCallout({
    required this.isError,
    required this.icon,
    required this.text,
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
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(color: fg),
            ),
          ),
        ],
      ),
    );
  }
}
