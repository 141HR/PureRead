import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/core_providers.dart';
import '../../application/reader/auto_read_controller.dart';
import '../../application/reader/auto_read_state.dart';
import '../../application/reader/epub_image_cache.dart';
import '../../application/reader/reader_search_controller.dart';
import '../../application/reader/reader_search_state.dart';
import '../../application/reader/reader_session_controller.dart';
import '../../application/reader/reader_session_state.dart';
import '../../application/reader/tts_controller.dart';
import '../../application/reader/tts_state.dart';
import '../../domain/domain.dart';
import 'epub_image_viewer_dialog.dart';
import 'reader_page_turn_view.dart';
import 'reader_toc_drawer.dart';
import 'widgets/reader_input_dispatcher.dart';
import 'widgets/reader_overlay_actions.dart';
import 'widgets/reader_overlay_host.dart';
import 'widgets/reader_status_chrome.dart';

/// Adaptive single/dual-column reader screen supporting `charOffset` stable
/// repagination, 4 page-turn modes, keyboard/mouse/volume interactions, TOC,
/// jump-undo, bookmarks, and live typography/theme customization.
class ReaderPage extends ConsumerStatefulWidget {
  final String bookId;

  const ReaderPage({super.key, required this.bookId});

  @override
  ConsumerState<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends ConsumerState<ReaderPage>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final FocusNode _focusNode = FocusNode(debugLabel: 'ReaderCanvasFocus');
  late final ReaderOverlayActions _overlayActions;

  Size? _lastReportedCanvasSize;
  AutoReadController? _autoReadController;
  TtsController? _ttsController;
  PlatformBridge? _platformBridge;
  ReaderSessionController? _sessionController;
  bool _lastSessionKeepScreenOn = false;
  bool _autoReadKeepScreenOnApplied = false;
  bool _isDisposed = false;
  bool _isExiting = false;
  ({int chapterIndex, int start, int end})? _lastViewportLocation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _overlayActions = ReaderOverlayActions(bookId: widget.bookId);
    _platformBridge = ref.read(platformBridgeProvider);
    _autoReadController = ref.read(autoReadControllerProvider.notifier);
    _ttsController = ref.read(ttsControllerProvider.notifier);
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    final autoRead = _autoReadController;
    if (autoRead != null) {
      // Defer provider state mutation until after widget unmount completes.
      unawaited(Future<void>.microtask(autoRead.stop));
    }
    if (_autoReadKeepScreenOnApplied) {
      _autoReadKeepScreenOnApplied = false;
      unawaited(_platformBridge?.setKeepScreenOn(false));
    }
    _ttsController?.detachHost(_overlayActions.currentTtsHost);
    _overlayActions.clearTtsHost();
    _autoReadController = null;
    _ttsController = null;
    _platformBridge = null;
    _sessionController = null;
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(
        ref
            .read(readerSessionControllerProvider(widget.bookId).notifier)
            .flushProgress(),
      );
    }
  }

  void _scheduleViewportSync(Size size) {
    if (_lastReportedCanvasSize != null &&
        (_lastReportedCanvasSize!.width - size.width).abs() < 0.5 &&
        (_lastReportedCanvasSize!.height - size.height).abs() < 0.5) {
      return;
    }
    _lastReportedCanvasSize = size;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(readerSessionControllerProvider(widget.bookId).notifier)
          .updateViewportSize(size);
    });
  }

  @override
  Widget build(BuildContext context) {
    _registerSessionListeners();

    final state = ref.watch(readerSessionControllerProvider(widget.bookId));
    final controller = ref.read(
      readerSessionControllerProvider(widget.bookId).notifier,
    );
    final ttsView = ref.watch(
      ttsControllerProvider.select(
        (s) => (
          status: s.status,
          bookId: s.bookId,
          isActive: s.isActive,
          speakingChapterIndex: s.speakingChapterIndex,
          activeHighlightRange: s.activeHighlightRange,
        ),
      ),
    );
    final ttsController = ref.read(ttsControllerProvider.notifier);
    final autoReadState = ref.watch(autoReadControllerProvider);
    final autoReadController = ref.read(autoReadControllerProvider.notifier);
    final imageCache = ref.watch(epubImageCacheProvider);

    _autoReadController = autoReadController;
    _ttsController = ttsController;
    _platformBridge = ref.read(platformBridgeProvider);
    _sessionController = controller;
    _lastSessionKeepScreenOn = state.keepScreenOn;

    final activeTheme = state.activeTheme;
    final bgColor = Color(activeTheme.bgColor);
    final fgColor = Color(activeTheme.textColor);
    final secondaryColor = Color(activeTheme.secondaryTextColor);
    final ttsHighlightRange = ttsView.bookId == widget.bookId
        ? ttsView.activeHighlightRange
        : null;
    final isTtsActiveForBook =
        ttsView.isActive && ttsView.bookId == widget.bookId;

    final Widget canvasShell = ReaderInputDispatcher(
      focusNode: _focusNode,
      isLoading: state.isLoading,
      hasBook: state.book != null,
      showOverlay: state.showOverlay,
      isImmersive: state.isImmersive,
      isTtsActiveForBook: isTtsActiveForBook,
      isAutoReadActive: autoReadState.isActive,
      onBossKeyHide: controller.triggerBossKeyHide,
      onOpenSearch: () => _overlayActions.openSearchSheet(context, controller),
      onToggleImmersive: controller.toggleImmersive,
      onExitImmersive: () => controller.setImmersive(false),
      onHideOverlay: () => controller.setOverlayVisible(false),
      onOpenToc: () => _overlayActions.openTocDrawer(controller, _scaffoldKey),
      onOpenSettings: () =>
          _overlayActions.openSettingsSheet(context, controller),
      onToggleTtsPlayPause: ttsController.togglePlayPause,
      onToggleAutoReadPause: autoReadController.togglePause,
      onNextPage: controller.nextPage,
      onPrevPage: controller.prevPage,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildReadingFrame(
            context,
            state: state,
            controller: controller,
            ttsSpeakingChapterIndex: ttsView.speakingChapterIndex,
            ttsHighlightRange: ttsHighlightRange,
            autoReadState: autoReadState,
            autoReadController: autoReadController,
            imageCache: imageCache,
            bgColor: bgColor,
            fgColor: fgColor,
            secondaryColor: secondaryColor,
          ),
          ReaderOverlayHost(
            bookId: widget.bookId,
            state: state,
            controller: controller,
            actions: _overlayActions,
            scaffoldKey: _scaffoldKey,
            ttsStatus: ttsView.status,
            ttsBookId: ttsView.bookId,
            isTtsActiveForBook: isTtsActiveForBook,
            ttsController: ttsController,
            autoReadState: autoReadState,
            autoReadController: autoReadController,
            onExitReader: () => unawaited(_exitReader(context, controller)),
            onStartOrResumeTts: () => _overlayActions.startOrResumeTts(
              ref: ref,
              isMounted: () => mounted,
              sessionState: state,
              sessionController: controller,
              onViewportSynced: (ch, start, end) =>
                  _lastViewportLocation = (chapterIndex: ch, start: start, end: end),
            ),
            onStartOrStopAutoRead: () => _overlayActions.startOrStopAutoRead(
              ref: ref,
              isMounted: () => mounted,
              sessionController: controller,
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: bgColor,
      drawer: ReaderTocDrawer(
        bookTitle: state.book?.title ?? '目录',
        chapters: state.chapters,
        currentChapterIndex: state.currentChapterIndex,
        isReversed: state.isTocReversed,
        onToggleReverse: controller.toggleTocReversed,
        onSelectChapter: (chapterIdx) async {
          Navigator.of(context).pop();
          await controller.jumpToChapter(chapterIdx);
        },
      ),
      body: state.safeAreaEnabled ? SafeArea(child: canvasShell) : canvasShell,
    );
  }

  void _registerSessionListeners() {
    ref.listen<ReaderSearchState>(
      readerSearchControllerProvider(widget.bookId),
      (_, _) {},
    );
    ref.listen<ReaderSessionState>(
      readerSessionControllerProvider(widget.bookId),
      (prev, next) {
        _lastSessionKeepScreenOn = next.keepScreenOn;
        _syncAutoReadKeepScreenOn(
          autoReadRunning: ref.read(autoReadControllerProvider).isRunning,
          sessionKeepScreenOn: next.keepScreenOn,
        );
        _notifyTtsViewportIfSettled(next);
      },
    );
    ref.listen<AutoReadState>(autoReadControllerProvider, (prev, next) {
      if (!(prev?.isActive ?? false) && next.isActive) {
        final ttsState = ref.read(ttsControllerProvider);
        if (ttsState.status != TtsStatus.idle) {
          unawaited(ref.read(ttsControllerProvider.notifier).stop());
        }
      }
      _syncAutoReadKeepScreenOn(
        autoReadRunning: next.isRunning,
        sessionKeepScreenOn: _lastSessionKeepScreenOn,
      );
    });
    ref.listen<TtsState>(ttsControllerProvider, (prev, next) {
      if (!(prev?.isActive ?? false) && next.isActive) {
        if (ref.read(autoReadControllerProvider).isActive) {
          ref.read(autoReadControllerProvider.notifier).stop();
        }
      }
    });
  }

  Widget _buildReadingFrame(
    BuildContext context, {
    required ReaderSessionState state,
    required ReaderSessionController controller,
    required int ttsSpeakingChapterIndex,
    required (int start, int end)? ttsHighlightRange,
    required AutoReadState autoReadState,
    required AutoReadController autoReadController,
    required EpubImageCache imageCache,
    required Color bgColor,
    required Color fgColor,
    required Color secondaryColor,
  }) {
    if (state.isLoading) {
      return Center(child: CircularProgressIndicator(color: fgColor));
    }

    if (state.errorMessage != null && state.currentPages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 42, color: secondaryColor),
              const SizedBox(height: 12),
              Text(
                state.errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(color: fgColor, fontSize: 16),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => _exitReader(context, controller),
                child: const Text('返回书架'),
              ),
            ],
          ),
        ),
      );
    }

    final colorScheme = Theme.of(context).colorScheme;
    final ttsHighlightColor = colorScheme.primary.withAlpha(
      state.activeTheme.isDark ? 72 : 44,
    );
    final nextChapterTitle =
        (state.currentChapterIndex + 1 < state.chapters.length)
        ? state.chapters[state.currentChapterIndex + 1].title
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReaderStatusHeader(state: state, secondaryColor: secondaryColor),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final canvasSize = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              _scheduleViewportSync(canvasSize);
              final config =
                  state.paginationConfig ??
                  ReaderSessionController.resolveLayoutConfig(
                    canvasSize,
                    state.activeTheme,
                  ).config;

              return ReaderPageTurnView(
                mode: state.activeTheme.pageTurnMode,
                columnCount: state.columnCount,
                config: config,
                pages: state.currentPages,
                currentPageIndex: state.currentPageIndex,
                currentChapterIndex: state.currentChapterIndex,
                canGoPrev: state.canGoPrev,
                canGoNext: state.canGoNext,
                backgroundColor: bgColor,
                textColor: fgColor,
                secondaryTextColor: secondaryColor,
                dividerColor: secondaryColor.withAlpha(46),
                showOverlay: state.showOverlay,
                onNextPage: controller.nextPage,
                onPrevPage: controller.prevPage,
                onToggleOverlay: controller.toggleOverlay,
                onScrollOffsetChanged: controller.updateScrollAnchor,
                epubImageCache: imageCache,
                book: state.book,
                ttsHighlightChapterIndex: ttsHighlightRange != null
                    ? ttsSpeakingChapterIndex
                    : null,
                ttsHighlightStartOffset: ttsHighlightRange?.$1,
                ttsHighlightEndOffset: ttsHighlightRange?.$2,
                ttsHighlightColor: ttsHighlightColor,
                onTapImage: state.book == null
                    ? null
                    : (imageRef) => unawaited(
                        EpubImageViewerDialog.show(
                          context,
                          imageRef: imageRef,
                          imageCache: imageCache,
                          book: state.book!,
                        ),
                      ),
                autoReadState: autoReadState,
                onAutoReadAdvance: () async {
                  if (!mounted) return;
                  final latest = ref.read(
                    readerSessionControllerProvider(widget.bookId),
                  );
                  if (latest.canGoNext) {
                    await controller.nextPage();
                  }
                },
                onAutoReadToggleControls: autoReadController.toggleControls,
                onAutoReadReachedEnd: () {
                  autoReadController.stop();
                  if (mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      const SnackBar(content: Text('已自动阅读至全书末尾')),
                    );
                  }
                },
                nextChapterTitle: nextChapterTitle,
                autoReadAccentColor: colorScheme.primary,
              );
            },
          ),
        ),
        ReaderStatusFooter(state: state, secondaryColor: secondaryColor),
      ],
    );
  }

  Future<void> _exitReader(
    BuildContext context,
    ReaderSessionController controller,
  ) async {
    _isExiting = true;
    ref.read(autoReadControllerProvider.notifier).stop();
    await ref.read(ttsControllerProvider.notifier).stop();
    if (!mounted || _isDisposed) return;
    _syncAutoReadKeepScreenOn(
      autoReadRunning: false,
      sessionKeepScreenOn: false,
    );
    await controller.flushProgress();
    if (context.mounted) {
      Navigator.of(context).pop();
    }
  }

  void _notifyTtsViewportIfSettled(ReaderSessionState sessionState) {
    if (sessionState.isLoading ||
        sessionState.isPaginating ||
        sessionState.currentPages.isEmpty) {
      return;
    }
    final visibleStart =
        sessionState.leftPage?.startCharOffset ?? sessionState.anchorOffset;
    final visibleEnd =
        (sessionState.rightPage ?? sessionState.leftPage)?.endCharOffset ??
        sessionState.anchorOffset;
    final loc = (
      chapterIndex: sessionState.currentChapterIndex,
      start: visibleStart,
      end: visibleEnd,
    );
    if (_lastViewportLocation == loc) return;
    _lastViewportLocation = loc;
    ref
        .read(ttsControllerProvider.notifier)
        .onViewportLocationChanged(loc.chapterIndex, loc.start, loc.end);
  }

  void _syncAutoReadKeepScreenOn({
    required bool autoReadRunning,
    required bool sessionKeepScreenOn,
  }) {
    if (_isDisposed || !mounted) return;
    final sessionDisposed = _sessionController?.isDisposed ?? false;
    final platform = _platformBridge;
    if (platform == null) return;
    if (autoReadRunning) {
      if (_isExiting || sessionDisposed) return;
      if (!_autoReadKeepScreenOnApplied) {
        _autoReadKeepScreenOnApplied = true;
        unawaited(platform.setKeepScreenOn(true));
      }
    } else if (_autoReadKeepScreenOnApplied) {
      _autoReadKeepScreenOnApplied = false;
      final shouldKeepOn =
          !_isExiting && !sessionDisposed && sessionKeepScreenOn;
      unawaited(platform.setKeepScreenOn(shouldKeepOn));
    }
  }
}
