import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/update/update.dart';
import '../settings/app_update_dialog.dart';
import '../theme/layout_breakpoints.dart';
import 'desktop_shell.dart';
import 'mobile_shell.dart';

/// Adaptive layout shell selecting [DesktopShell] on wide viewports (Windows)
/// and [MobileShell] on narrow viewports (Android).
class AdaptiveShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;

  const AdaptiveShell({
    super.key,
    required this.navigationShell,
  });

  @override
  ConsumerState<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends ConsumerState<AdaptiveShell> {
  bool _startupTasksDispatched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runStartupUpdateCheckIfEnabled());
    });
  }

  Future<void> _runStartupUpdateCheckIfEnabled() async {
    if (!mounted || _startupTasksDispatched) return;
    _startupTasksDispatched = true;

    final controller = ref.read(appUpdateControllerProvider.notifier);
    await controller.ensureInitialized();
    if (!mounted) return;

    final currentState = ref.read(appUpdateControllerProvider);
    if (currentState.previousUpdateNotice != null &&
        currentState.previousUpdateNotice!.isNotEmpty) {
      _showSnackBar(
        currentState.previousUpdateNotice!,
        actionLabel: '知道了',
        onAction: controller.clearMessages,
      );
    }

    if (!currentState.autoCheckOnLaunch) {
      return;
    }

    final result = await controller.checkForUpdates(silent: true);
    if (!mounted || result == null || !result.hasUpdate) return;

    final updatedState = ref.read(appUpdateControllerProvider);
    if (!updatedState.hasUnhandledPrompt) return;

    _showSnackBar(
      '发现 PureRead 新版本 ${result.latestRelease.version.displayTag}',
      actionLabel: '查看更新',
      onAction: () {
        controller.dismissUnhandledPrompt();
        if (mounted) {
          unawaited(showAppUpdateDialog(context));
        }
      },
    );
  }

  void _showSnackBar(
    String message, {
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(label: actionLabel, onPressed: onAction),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= kDesktopLayoutBreakpoint) {
          return DesktopShell(navigationShell: widget.navigationShell);
        }
        return MobileShell(navigationShell: widget.navigationShell);
      },
    );
  }
}
