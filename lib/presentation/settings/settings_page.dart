import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../application/backup/backup.dart';
import '../../application/update/update.dart';
import '../../domain/domain.dart';
import 'app_update_dialog.dart';

part 'widgets/settings_about_section.dart';
part 'widgets/settings_cards.dart';
part 'widgets/settings_dialogs.dart';

const double _kSettingsTwoColumnBreakpoint = 820.0;

String _displayFileName(String rawPath) {
  final normalized = rawPath.replaceAll(r'\', '/');
  return p.posix.basename(normalized);
}

/// Adaptive PureRead settings, local `.pureread.zip` backup/restore, database
/// snapshot viewer, cache manager, theme/font entry, and MIT About page.
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(backupControllerProvider);
    final controller = ref.read(backupControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('设置与备份'),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            onPressed: state.isBusy ? null : controller.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (state.isLoading || state.isBusy) const LinearProgressIndicator(),
          if (state.errorMessage != null || state.statusMessage != null)
            _SettingsBanner(
              errorMessage: state.errorMessage,
              statusMessage: state.statusMessage,
              onDismiss: controller.clearBanner,
            ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1040),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final backupCard = _BackupSectionCard(
                        state: state,
                        onToggleIncludeFonts: controller.setIncludeCustomFonts,
                        onExport: controller.exportBackup,
                        onExportToPath: () =>
                            _showCustomExportPathDialog(context, ref),
                        onPickAndInspect: () =>
                            _handlePickAndInspectBackup(context, ref),
                      );
                      final snapshotsCard = _SnapshotsSectionCard(
                        snapshots: state.databaseSnapshots,
                      );
                      final cacheCard = _CacheSectionCard(
                        cacheStats: state.cacheStats,
                        isBusy: state.isBusy,
                        onClearCache: controller.clearChapterCache,
                      );
                      final themeFontCard = _ThemeAndFontCard(
                        state: state,
                        onSelectTheme: controller.selectTheme,
                        onImportFont: controller.importCustomFont,
                        onResetFont: controller.resetCustomFont,
                      );
                      const aboutCard = _AboutSectionCard();

                      if (constraints.maxWidth >=
                          _kSettingsTwoColumnBreakpoint) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                children: [
                                  backupCard,
                                  const SizedBox(height: 16),
                                  snapshotsCard,
                                ],
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                children: [
                                  cacheCard,
                                  const SizedBox(height: 16),
                                  themeFontCard,
                                  const SizedBox(height: 16),
                                  aboutCard,
                                ],
                              ),
                            ),
                          ],
                        );
                      }

                      return Column(
                        children: [
                          backupCard,
                          const SizedBox(height: 16),
                          snapshotsCard,
                          const SizedBox(height: 16),
                          cacheCard,
                          const SizedBox(height: 16),
                          themeFontCard,
                          const SizedBox(height: 16),
                          aboutCard,
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsBanner extends StatelessWidget {
  final String? errorMessage;
  final String? statusMessage;
  final VoidCallback onDismiss;

  const _SettingsBanner({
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
