import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/reader/auto_read_controller.dart';
import '../../../application/reader/auto_read_state.dart';
import '../../../application/reader/reader_session_controller.dart';
import '../../../application/reader/reader_session_state.dart';
import '../../../application/reader/tts_controller.dart';
import '../../../application/reader/tts_state.dart';
import '../reader_auto_read_bar.dart';
import '../reader_tts_bar.dart';
import '../reader_tts_settings_sheet.dart';
import 'reader_overlay_actions.dart';

/// Hosts the reader's top/bottom overlay bars, floating TTS/auto-read bars,
/// and sheet/drawer trigger actions without leaking rebuilds to the canvas.
class ReaderOverlayHost extends ConsumerStatefulWidget {
  const ReaderOverlayHost({
    super.key,
    required this.bookId,
    required this.state,
    required this.controller,
    required this.actions,
    required this.scaffoldKey,
    required this.ttsStatus,
    required this.ttsBookId,
    required this.isTtsActiveForBook,
    required this.ttsController,
    required this.autoReadState,
    required this.autoReadController,
    required this.onExitReader,
    required this.onStartOrResumeTts,
    required this.onStartOrStopAutoRead,
  });

  final String bookId;
  final ReaderSessionState state;
  final ReaderSessionController controller;
  final ReaderOverlayActions actions;
  final GlobalKey<ScaffoldState> scaffoldKey;
  final TtsStatus ttsStatus;
  final String? ttsBookId;
  final bool isTtsActiveForBook;
  final TtsController ttsController;
  final AutoReadState autoReadState;
  final AutoReadController autoReadController;
  final VoidCallback onExitReader;
  final Future<void> Function() onStartOrResumeTts;
  final Future<void> Function() onStartOrStopAutoRead;

  @override
  ConsumerState<ReaderOverlayHost> createState() => _ReaderOverlayHostState();
}

class _ReaderOverlayHostState extends ConsumerState<ReaderOverlayHost> {
  final ValueNotifier<double?> _pendingSeekRatio = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _pendingSeekRatio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final activeTheme = state.activeTheme;
    final bgColor = Color(activeTheme.bgColor);
    final fgColor = Color(activeTheme.textColor);
    final colorScheme = Theme.of(context).colorScheme;
    final showTtsBar =
        !state.showOverlay &&
        widget.ttsStatus != TtsStatus.idle &&
        (widget.ttsBookId == null || widget.ttsBookId == widget.bookId);
    final showAutoReadBar =
        !state.showOverlay &&
        widget.autoReadState.isActive &&
        widget.autoReadState.showControls;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (showTtsBar)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Consumer(
              builder: (context, barRef, _) {
                final latestTtsState = barRef.watch(ttsControllerProvider);
                return ReaderTtsBar(
                  state: latestTtsState,
                  readerTheme: activeTheme,
                  onTogglePlayPause: () =>
                      unawaited(widget.ttsController.togglePlayPause()),
                  onPrevSentence: () =>
                      unawaited(widget.ttsController.prevSentence()),
                  onNextSentence: () =>
                      unawaited(widget.ttsController.nextSentence()),
                  onOpenSettings: _openTtsSettings,
                  onStop: () => unawaited(widget.ttsController.stop()),
                  onJumpBack: () => unawaited(
                    widget.ttsController.jumpBackToSpeakingPosition(),
                  ),
                  onToggleCollapse: widget.ttsController.toggleBarCollapsed,
                  onSpeedTap: _openTtsSettings,
                );
              },
            ),
          )
        else if (showAutoReadBar)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ReaderAutoReadBar(
                state: widget.autoReadState,
                backgroundColor: activeTheme.isDark
                    ? Color.alphaBlend(
                        Colors.white.withAlpha(20),
                        bgColor,
                      ).withAlpha(245)
                    : Color.alphaBlend(
                        Colors.black.withAlpha(10),
                        bgColor,
                      ).withAlpha(245),
                textColor: fgColor,
                accentColor: colorScheme.primary,
                borderColor: activeTheme.isDark
                    ? Colors.white.withAlpha(36)
                    : Colors.black.withAlpha(28),
                onTogglePause: widget.autoReadController.togglePause,
                onModeChanged: (mode) =>
                    unawaited(widget.autoReadController.setMode(mode)),
                onScrollSecondsChanged: (sec) =>
                    unawaited(widget.autoReadController.setScrollSeconds(sec)),
                onTurnSecondsChanged: (sec) =>
                    unawaited(widget.autoReadController.setTurnSeconds(sec)),
                onStop: widget.autoReadController.stop,
              ),
            ),
          ),
        if (state.showOverlay) ...[
          _buildTopOverlay(context, state),
          _buildBottomOverlay(context, state),
        ],
      ],
    );
  }

  void _openTtsSettings() {
    unawaited(widget.ttsController.refreshEnginesAndVoices());
    unawaited(ReaderTtsSettingsSheet.show(context));
  }

  Widget _buildTopOverlay(BuildContext context, ReaderSessionState state) {
    final colorScheme = Theme.of(context).colorScheme;
    final controller = widget.controller;
    final actions = widget.actions;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        elevation: 4,
        color: colorScheme.surface.withAlpha(242),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回书架',
                onPressed: widget.onExitReader,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      state.book?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      state.currentChapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              if (ReaderOverlayActions.isOnlineBook(state)) ...[
                IconButton(
                  tooltip: '换源',
                  onPressed: () => unawaited(
                    actions.openChangeSourceSheet(
                      context,
                      ref,
                      state,
                      controller,
                      onBeforeApplyResult: () => _pendingSeekRatio.value = null,
                    ),
                  ),
                  icon: const Icon(Icons.swap_horiz),
                ),
                PopupMenuButton<int>(
                  tooltip: '缓存章节',
                  icon: const Icon(Icons.download_outlined),
                  onSelected: (count) => unawaited(
                    actions.startCacheAhead(context, controller, count),
                  ),
                  itemBuilder: (context) => const <PopupMenuEntry<int>>[
                    PopupMenuItem<int>(
                      value: 50,
                      child: Text('缓存后续 50 章'),
                    ),
                    PopupMenuItem<int>(
                      value: 100,
                      child: Text('缓存后续 100 章'),
                    ),
                  ],
                ),
              ],
              IconButton(
                tooltip: '书内搜索 (Ctrl+F)',
                onPressed: state.book == null
                    ? null
                    : () => unawaited(
                        actions.openSearchSheet(context, controller),
                      ),
                icon: const Icon(Icons.search),
              ),
              IconButton(
                tooltip: '书签',
                onPressed: () =>
                    actions.openBookmarksSheet(context, controller),
                icon: const Icon(Icons.bookmark_border),
              ),
              IconButton(
                tooltip: state.isImmersive ? '退出全屏 (F11)' : '全屏沉浸 (F11)',
                onPressed: controller.toggleImmersive,
                icon: Icon(
                  state.isImmersive
                      ? Icons.fullscreen_exit
                      : Icons.fullscreen,
                ),
              ),
              IconButton(
                tooltip: '老板键隐藏 (Ctrl+H)',
                onPressed: controller.triggerBossKeyHide,
                icon: const Icon(Icons.visibility_off_outlined),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomOverlay(BuildContext context, ReaderSessionState state) {
    final colorScheme = Theme.of(context).colorScheme;
    final controller = widget.controller;
    final actions = widget.actions;
    final overallProgress = state.overallProgressPercent;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.canUndoJump)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: FilledButton.tonalIcon(
                onPressed: controller.undoLastJump,
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('撤回跳转'),
              ),
            ),
          Material(
            elevation: 6,
            color: colorScheme.surface.withAlpha(245),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      TextButton(
                        onPressed: state.currentChapterIndex > 0
                            ? () => controller.jumpToChapter(
                                state.currentChapterIndex - 1,
                              )
                            : null,
                        child: const Text('上一章'),
                      ),
                      Expanded(
                        child: ValueListenableBuilder<double?>(
                          valueListenable: _pendingSeekRatio,
                          builder: (context, pendingRatio, _) {
                            final sliderValue =
                                (pendingRatio ?? overallProgress).clamp(
                                  0.0,
                                  1.0,
                                );
                            return Slider(
                              value: sliderValue,
                              onChanged: (value) {
                                _pendingSeekRatio.value = value;
                              },
                              onChangeEnd: (value) {
                                _pendingSeekRatio.value = null;
                                unawaited(
                                  controller.jumpToProgressRatio(value),
                                );
                              },
                            );
                          },
                        ),
                      ),
                      TextButton(
                        onPressed:
                            state.currentChapterIndex + 1 <
                                state.chapters.length
                            ? () => controller.jumpToChapter(
                                state.currentChapterIndex + 1,
                              )
                            : null,
                        child: const Text('下一章'),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _OverlayActionButton(
                          icon: Icons.format_list_bulleted,
                          label: '目录',
                          onTap: () => actions.openTocDrawer(
                            controller,
                            widget.scaffoldKey,
                          ),
                        ),
                      ),
                      Expanded(
                        child: _OverlayActionButton(
                          icon: state.activeTheme.isDark
                              ? Icons.light_mode_outlined
                              : Icons.dark_mode_outlined,
                          label: state.activeTheme.isDark ? '日间' : '夜间',
                          onTap: controller.toggleDayNightTheme,
                        ),
                      ),
                      Expanded(
                        child: _OverlayActionButton(
                          icon: widget.isTtsActiveForBook
                              ? Icons.headphones
                              : Icons.headphones_outlined,
                          label: '听书',
                          isSelected: widget.isTtsActiveForBook,
                          onTap: () => unawaited(widget.onStartOrResumeTts()),
                        ),
                      ),
                      Expanded(
                        child: _OverlayActionButton(
                          icon: widget.autoReadState.isActive
                              ? Icons.auto_stories
                              : Icons.auto_stories_outlined,
                          label: '自动',
                          isSelected: widget.autoReadState.isActive,
                          onTap: () => unawaited(widget.onStartOrStopAutoRead()),
                        ),
                      ),
                      Expanded(
                        child: _OverlayActionButton(
                          icon: Icons.bookmark_add_outlined,
                          label: '书签',
                          onTap: () =>
                              actions.openBookmarksSheet(context, controller),
                        ),
                      ),
                      Expanded(
                        child: _OverlayActionButton(
                          icon: Icons.tune,
                          label: '设置',
                          onTap: () =>
                              actions.openSettingsSheet(context, controller),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverlayActionButton extends StatelessWidget {
  const _OverlayActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isSelected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final activeColor = isSelected
        ? Theme.of(context).colorScheme.primary
        : null;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: activeColor),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: activeColor,
                fontWeight: isSelected ? FontWeight.w600 : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
