import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../domain/domain.dart';

/// Semantic reader canvas tap zones for single-tap navigation and overlay toggle.
enum ReaderTapZone { prev, overlay, next }

/// Dispatches keyboard shortcuts, boss-key triggers, scroll-wheel paging,
/// tap-zone navigation, and volume-key paging events for the reader view.
class ReaderInputDispatcher extends StatelessWidget {
  const ReaderInputDispatcher({
    super.key,
    required this.focusNode,
    this.autofocus = true,
    required this.isLoading,
    required this.hasBook,
    required this.showOverlay,
    required this.isImmersive,
    required this.isTtsActiveForBook,
    required this.isAutoReadActive,
    required this.onBossKeyHide,
    required this.onOpenSearch,
    required this.onToggleImmersive,
    required this.onExitImmersive,
    required this.onHideOverlay,
    required this.onOpenToc,
    required this.onOpenSettings,
    required this.onToggleTtsPlayPause,
    required this.onToggleAutoReadPause,
    required this.onNextPage,
    required this.onPrevPage,
    required this.child,
  });

  final FocusNode focusNode;
  final bool autofocus;
  final bool isLoading;
  final bool hasBook;
  final bool showOverlay;
  final bool isImmersive;
  final bool isTtsActiveForBook;
  final bool isAutoReadActive;
  final Future<void> Function() onBossKeyHide;
  final Future<void> Function() onOpenSearch;
  final Future<void> Function() onToggleImmersive;
  final Future<void> Function() onExitImmersive;
  final VoidCallback onHideOverlay;
  final VoidCallback onOpenToc;
  final VoidCallback onOpenSettings;
  final Future<void> Function() onToggleTtsPlayPause;
  final VoidCallback onToggleAutoReadPause;
  final Future<void> Function() onNextPage;
  final Future<void> Function() onPrevPage;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: focusNode,
      autofocus: autofocus,
      onKeyEvent: (_, event) => _handleKeyEvent(event),
      child: child,
    );
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (isEditableTextFocused()) return KeyEventResult.ignored;

    final key = event.logicalKey;
    final isCtrl = HardwareKeyboard.instance.isControlPressed;

    if (isCtrl && key == LogicalKeyboardKey.keyH) {
      unawaited(onBossKeyHide());
      return KeyEventResult.handled;
    }
    if (isCtrl && key == LogicalKeyboardKey.keyF) {
      if (!isLoading && hasBook) {
        unawaited(onOpenSearch());
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f11) {
      unawaited(onToggleImmersive());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (showOverlay) {
        onHideOverlay();
        return KeyEventResult.handled;
      }
      if (isImmersive) {
        unawaited(onExitImmersive());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyT) {
      onOpenToc();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      onOpenSettings();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      if (isTtsActiveForBook) {
        unawaited(onToggleTtsPlayPause());
        return KeyEventResult.handled;
      }
      if (isAutoReadActive) {
        onToggleAutoReadPause();
        return KeyEventResult.handled;
      }
      unawaited(onNextPage());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown) {
      unawaited(onNextPage());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      unawaited(onPrevPage());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Whether primary focus currently resides inside an editable text field.
  static bool isEditableTextFocused() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// Classifies [localPosition] into previous, overlay, or next tap zone.
  static ReaderTapZone resolveTapZone(
    Offset localPosition,
    Size viewportSize, {
    double leftRatio = 0.30,
    double rightRatio = 0.70,
  }) {
    final width = viewportSize.width;
    if (localPosition.dx < width * leftRatio) return ReaderTapZone.prev;
    if (localPosition.dx > width * rightRatio) return ReaderTapZone.next;
    return ReaderTapZone.overlay;
  }

  /// Dispatches a canvas tap-up to prev/next page or overlay toggle.
  static void dispatchTapZone({
    required Offset localPosition,
    required Size viewportSize,
    required bool canGoPrev,
    required bool canGoNext,
    required Future<void> Function() onPrevPage,
    required Future<void> Function() onNextPage,
    required VoidCallback onToggleOverlay,
  }) {
    switch (resolveTapZone(localPosition, viewportSize)) {
      case ReaderTapZone.prev:
        if (canGoPrev) unawaited(onPrevPage());
      case ReaderTapZone.next:
        if (canGoNext) unawaited(onNextPage());
      case ReaderTapZone.overlay:
        onToggleOverlay();
    }
  }

  /// Throttles mouse-wheel scroll signals and returns the updated turn time.
  static DateTime dispatchScrollWheel({
    required PointerSignalEvent event,
    required DateTime lastTurnAt,
    required bool canGoPrev,
    required bool canGoNext,
    required Future<void> Function() onPrevPage,
    required Future<void> Function() onNextPage,
    Duration throttle = const Duration(milliseconds: 140),
  }) {
    if (event is! PointerScrollEvent) return lastTurnAt;
    final now = DateTime.now();
    if (now.difference(lastTurnAt) < throttle) return lastTurnAt;
    if (event.scrollDelta.dy > 0) {
      if (canGoNext) unawaited(onNextPage());
    } else if (event.scrollDelta.dy < 0) {
      if (canGoPrev) unawaited(onPrevPage());
    }
    return now;
  }

  /// Maps hardware volume-key events to page turns when enabled.
  static void dispatchVolumeKeyEvent({
    required VolumeKeyDirection direction,
    required bool enabled,
    required Future<void> Function() onPrevPage,
    required Future<void> Function() onNextPage,
  }) {
    if (!enabled) return;
    if (direction == VolumeKeyDirection.up) {
      unawaited(onPrevPage());
    } else {
      unawaited(onNextPage());
    }
  }
}
