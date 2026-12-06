import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/reader/auto_read_controller.dart';
import '../../../application/reader/reader_search_controller.dart';
import '../../../application/reader/reader_session_controller.dart';
import '../../../application/reader/reader_session_state.dart';
import '../../../application/reader/tts_controller.dart';
import '../../../application/reader/tts_state.dart';
import '../../../domain/domain.dart';
import '../../search/change_source_sheet.dart';
import '../reader_bookmarks_sheet.dart';
import '../reader_search_sheet.dart';
import '../reader_settings_sheet.dart';

/// Orchestrates reader modal sheets, TOC drawer opening, cache-ahead actions,
/// and mutual-exclusion transitions between TTS and Auto-Read playback.
class ReaderOverlayActions {
  ReaderOverlayActions({required this.bookId});

  final String bookId;
  bool _isSearchSheetOpen = false;
  TtsReaderHost? _ttsHost;

  /// Clears any cached [TtsReaderHost] reference when the page disposes.
  TtsReaderHost? get currentTtsHost => _ttsHost;

  void clearTtsHost() {
    _ttsHost = null;
  }

  void openTocDrawer(
    ReaderSessionController controller,
    GlobalKey<ScaffoldState> scaffoldKey,
  ) {
    controller.setOverlayVisible(false);
    scaffoldKey.currentState?.openDrawer();
  }

  void openSettingsSheet(
    BuildContext context,
    ReaderSessionController controller,
  ) {
    controller.setOverlayVisible(false);
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => Consumer(
          builder: (sheetContext, sheetRef, _) {
            final latest = sheetRef.watch(
              readerSessionControllerProvider(bookId),
            );
            return ReaderSettingsSheet(
              state: latest,
              onSelectTheme: controller.selectTheme,
              onUpdateTheme: controller.updateTheme,
              onPreviewTheme: (updated) =>
                  controller.updateTheme(updated, persistTheme: false),
              onImportCustomFont: controller.importCustomFont,
              onToggleKeepScreenOn: controller.toggleKeepScreenOn,
              onToggleVolumeKeyPaging: controller.toggleVolumeKeyPaging,
              onToggleSafeArea: controller.toggleSafeArea,
              onToggleImmersive: controller.toggleImmersive,
            );
          },
        ),
      ),
    );
  }

  Future<void> openSearchSheet(
    BuildContext context,
    ReaderSessionController controller,
  ) async {
    if (_isSearchSheetOpen) return;
    _isSearchSheetOpen = true;
    controller.setOverlayVisible(false);
    try {
      await ReaderSearchSheet.show(
        context,
        bookId: bookId,
        onJumpToMatch: controller.jumpToSearchAnchor,
      );
    } finally {
      _isSearchSheetOpen = false;
    }
  }

  void openBookmarksSheet(
    BuildContext context,
    ReaderSessionController controller,
  ) {
    controller.setOverlayVisible(false);
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => Consumer(
          builder: (sheetContext, sheetRef, _) {
            final latest = sheetRef.watch(
              readerSessionControllerProvider(bookId),
            );
            return ReaderBookmarksSheet(
              bookmarks: latest.bookmarks,
              chapters: latest.chapters,
              onAddBookmark: (note) => controller.addBookmark(note: note),
              onSelectBookmark: controller.jumpToBookmark,
              onDeleteBookmark: controller.deleteBookmark,
            );
          },
        ),
      ),
    );
  }

  Future<void> openChangeSourceSheet(
    BuildContext context,
    WidgetRef ref,
    ReaderSessionState state,
    ReaderSessionController controller, {
    VoidCallback? onBeforeApplyResult,
  }) async {
    final book = state.book;
    if (book == null) return;
    controller.setOverlayVisible(false);
    final result = await ChangeSourceSheet.show(
      context,
      book: book,
      currentChapterIndex: state.currentChapterIndex,
      currentChapterTitle: state.currentChapterTitle,
    );
    if (!context.mounted || result == null) return;
    onBeforeApplyResult?.call();
    ref.read(readerSearchControllerProvider(bookId).notifier).clear();
    await controller.applyChangeSourceResult(result);
  }

  Future<void> startCacheAhead(
    BuildContext context,
    ReaderSessionController controller,
    int count,
  ) async {
    controller.setOverlayVisible(false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await controller.cacheChaptersAhead(count);
    if (!context.mounted || result == null) return;
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          '缓存完成：新增 ${result.cachedCount} 章，已缓存 ${result.skippedCachedCount} 章'
          '${result.failedCount > 0 ? '，失败 ${result.failedCount} 章' : ''}',
        ),
      ),
    );
  }

  /// Starts or resumes TTS playback for the current reading viewport.
  Future<void> startOrResumeTts({
    required WidgetRef ref,
    required bool Function() isMounted,
    required ReaderSessionState sessionState,
    required ReaderSessionController sessionController,
    required void Function(int chapterIndex, int start, int end)
    onViewportSynced,
  }) async {
    sessionController.setOverlayVisible(false);
    ref.read(autoReadControllerProvider.notifier).stop();

    final ttsController = ref.read(ttsControllerProvider.notifier);
    final ttsState = ref.read(ttsControllerProvider);
    final host = _ttsHost ??= _createTtsHost(ref, sessionController);
    ttsController.attachHost(host);

    if (ttsState.isActive && ttsState.bookId == bookId) {
      if (ttsState.isBarCollapsed) {
        ttsController.setBarCollapsed(false);
      }
      if (ttsState.isPaused) {
        await ttsController.resume();
      }
      return;
    }

    final book = sessionState.book;
    if (book == null || sessionState.chapters.isEmpty) return;

    final visibleStart =
        sessionState.leftPage?.startCharOffset ?? sessionState.anchorOffset;
    final visibleEnd =
        (sessionState.rightPage ?? sessionState.leftPage)?.endCharOffset ??
        sessionState.anchorOffset;
    final chapterText = sessionState.currentChapterText.isNotEmpty
        ? sessionState.currentChapterText
        : (await sessionController.readChapterTextForTts(
                sessionState.currentChapterIndex,
              ) ??
              '');
    if (!isMounted()) return;

    await ttsController.start(
      bookId: bookId,
      bookTitle: book.title,
      host: host,
      chapterIndex: sessionState.currentChapterIndex,
      chapterText: chapterText,
      startCharOffset: visibleStart,
      chapterTitle: sessionState.currentChapterTitle,
    );
    if (!isMounted()) return;
    final latestTts = ref.read(ttsControllerProvider);
    if (latestTts.isActive &&
        latestTts.speakingChapterIndex == sessionState.currentChapterIndex) {
      onViewportSynced(
        sessionState.currentChapterIndex,
        visibleStart,
        visibleEnd,
      );
      ttsController.onViewportLocationChanged(
        sessionState.currentChapterIndex,
        visibleStart,
        visibleEnd,
      );
    }
  }

  /// Toggles Auto-Read mode while stopping any active TTS session first.
  Future<void> startOrStopAutoRead({
    required WidgetRef ref,
    required bool Function() isMounted,
    required ReaderSessionController sessionController,
  }) async {
    sessionController.setOverlayVisible(false);
    final ttsState = ref.read(ttsControllerProvider);
    if (ttsState.status != TtsStatus.idle) {
      await ref.read(ttsControllerProvider.notifier).stop();
    }
    if (!isMounted()) return;
    final autoReadController = ref.read(autoReadControllerProvider.notifier);
    if (ref.read(autoReadControllerProvider).isActive) {
      autoReadController.stop();
    } else {
      autoReadController.start();
    }
  }

  TtsReaderHost _createTtsHost(
    WidgetRef ref,
    ReaderSessionController sessionController,
  ) {
    return TtsReaderHost(
      loadChapterText: sessionController.readChapterTextForTts,
      navigateToPosition: sessionController.jumpToTtsAnchor,
      getChapterTitle: (chapterIndex) {
        final latest = ref.read(readerSessionControllerProvider(bookId));
        if (chapterIndex >= 0 && chapterIndex < latest.chapters.length) {
          return latest.chapters[chapterIndex].title;
        }
        return latest.book?.title ?? '';
      },
      getChapterCount: () =>
          ref.read(readerSessionControllerProvider(bookId)).chapters.length,
    );
  }

  static bool isOnlineBook(ReaderSessionState state) {
    final book = state.book;
    if (book == null) return false;
    return book.providerType == ProviderType.jsPlugin ||
        book.providerType == ProviderType.legado;
  }
}
