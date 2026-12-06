import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/domain.dart';
import '../../shared/reader/platform_font_catalog.dart';

/// Reader chapter pagination port slot.
final readerPaginatorProvider = Provider<ReaderPaginator>(
  (ref) => _FallbackReaderPaginator(),
);

/// Reader chapter text sanitizer port slot.
final contentSanitizerProvider = Provider<ContentSanitizer>(
  (ref) => _DefaultContentSanitizer(),
);

/// Local TXT book importer port slot.
final txtBookImporterProvider = Provider<TxtBookImporter>((ref) {
  return (String filePath, {String? forcedEncoding}) async {
    throw FileAccessFailure(
      message: 'TXT 导入引擎尚未装配，无法导入：$filePath',
      filePath: filePath,
    );
  };
});

/// Local TXT chapter reader port slot.
final localTxtChapterReaderProvider = Provider<LocalTxtChapterReader>((ref) {
  return (Book book, ChapterMeta chapter) async {
    throw FileAccessFailure(
      message: '本地 TXT 读取引擎尚未装配，无法读取《${book.title}》${chapter.title}',
      filePath: book.localFilePath,
    );
  };
});

/// Local EPUB book importer port slot.
final epubBookImporterProvider = Provider<EpubBookImporter>((ref) {
  return (String filePath) async {
    throw FileAccessFailure(
      message: 'EPUB 导入引擎尚未装配，无法导入：$filePath',
      filePath: filePath,
    );
  };
});

/// Local EPUB chapter reader port slot.
final localEpubChapterReaderProvider = Provider<LocalEpubChapterReader>((ref) {
  return (
    Book book,
    ChapterMeta chapter, {
    List<ChapterMeta>? chapters,
  }) async {
    throw FileAccessFailure(
      message: '本地 EPUB 读取引擎尚未装配，无法读取《${book.title}》${chapter.title}',
      filePath: book.localFilePath,
    );
  };
});

/// Local EPUB inline image reader port slot.
final localEpubImageReaderProvider = Provider<LocalEpubImageReader>((ref) {
  return (Book book, String archivePath) async => null;
});

/// Custom font import and registration port slot.
final fontLoaderGatewayProvider = Provider<FontLoaderGateway>(
  (ref) => const _NoopFontLoaderGateway(),
);

/// Platform TTS synthesis engine port slot.
final ttsEngineProvider = Provider<TtsEngine>(
  (ref) => const _NoopTtsEngine(),
);

/// Native OS platform bridge port slot.
final platformBridgeProvider = Provider<PlatformBridge>(
  (ref) => const _NoopPlatformBridge(),
);

class _NoopFontLoaderGateway implements FontLoaderGateway {
  const _NoopFontLoaderGateway();

  @override
  Future<({String fontFamily, String relativeFontPath})> importAndRegisterFont(
    String sourcePath,
  ) async => throw FileAccessFailure(
    message: '字体加载服务尚未装配：$sourcePath',
    filePath: sourcePath,
  );

  @override
  Future<void> ensureFontLoaded(
    String fontFamily,
    String? relativeFontPath,
  ) async {}
}

class _NoopTtsEngine implements TtsEngine {
  const _NoopTtsEngine();

  @override
  Future<TtsInitResult> initialize() async =>
      const TtsInitResult(available: false, error: 'TTS 引擎尚未装配');

  @override
  Future<List<TtsEngineInfo>> getEngines() async => const <TtsEngineInfo>[];

  @override
  Future<bool> setEngine(String engineId) async => false;

  @override
  Future<List<TtsVoiceInfo>> getVoices() async => const <TtsVoiceInfo>[];

  @override
  Future<bool> setVoice(String voiceId) async => false;

  @override
  Future<void> setSpeechRate(double rate) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<bool> speak({
    required String text,
    required String utteranceId,
    String? bookTitle,
    String? chapterTitle,
  }) async => false;

  @override
  Future<void> stop() async {}

  @override
  Future<void> pauseNotification({
    String? bookTitle,
    String? chapterTitle,
  }) async {}

  @override
  Future<void> updateMetadata({
    String? bookTitle,
    String? chapterTitle,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> shutdown() async {}

  @override
  Stream<TtsEvent> get events => const Stream<TtsEvent>.empty();

  @override
  Future<void> dispose() async {}
}

class _NoopPlatformBridge implements PlatformBridge {
  const _NoopPlatformBridge();

  @override
  Future<List<String>> pickFiles({
    required List<String> extensions,
    bool allowMultiple = false,
  }) async => const <String>[];

  @override
  Future<void> setKeepScreenOn(bool enabled) async {}

  @override
  Future<void> setVolumeKeyPaging(bool enabled) async {}

  @override
  Stream<VolumeKeyDirection> get volumeKeyEvents =>
      const Stream<VolumeKeyDirection>.empty();

  @override
  Future<void> setImmersiveMode(bool enabled) async {}

  @override
  Future<void> bossKeyHide() async {}
}

class _DefaultContentSanitizer implements ContentSanitizer {
  @override
  Future<String> sanitize(String rawContent, SanitizeContext context) async {
    final normalized = rawContent
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final buffer = <String>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        if (buffer.isNotEmpty && buffer.last.isNotEmpty) {
          buffer.add('');
        }
      } else {
        buffer.add(trimmed);
      }
    }
    while (buffer.isNotEmpty && buffer.last.isEmpty) {
      buffer.removeLast();
    }
    return buffer.join('\n');
  }
}

class _FallbackReaderPaginator implements ReaderPaginator {
  @override
  Future<List<PageSlice>> paginateChapter({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  }) async {
    if (sanitizedText.isEmpty) {
      return <PageSlice>[
        PageSlice(
          chapterIndex: chapterIndex,
          pageIndex: 0,
          startCharOffset: 0,
          endCharOffset: 0,
          lines: const <LayoutLine>[],
        ),
      ];
    }

    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final fontFamily = resolveFontFamilyForPlatform(
      config.fontFamily,
      isWindows: isWindows,
    );
    final fontFamilyFallback = resolveFontFamilyFallbackForPlatform(
      isWindows: isWindows,
    );
    final fontWeight =
        FontWeight.values[resolveFontWeightIndex(config.fontWeightValue)];
    final baseStyle = TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      fontSize: config.fontSize,
      fontWeight: fontWeight,
      height: config.lineHeightMultiplier,
      letterSpacing: config.letterSpacing,
    );

    final probe = TextPainter(
      text: TextSpan(text: '汉', style: baseStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    final lineHeight = probe.height > 0
        ? probe.height
        : config.fontSize * config.lineHeightMultiplier;
    final approxGlyphW = probe.width > 0 ? probe.width : config.fontSize;

    final pages = <PageSlice>[];
    var currentLines = <LayoutLine>[];
    var currentY = 0.0;
    var pageStart = 0;

    var pos = 0;
    var isFirstParagraph = true;
    while (pos < sanitizedText.length) {
      final pStart = pos;
      while (pos < sanitizedText.length &&
          sanitizedText.codeUnitAt(pos) != 0x0A) {
        pos++;
      }
      var pRenderEnd = pos;
      if (pRenderEnd > pStart &&
          sanitizedText.codeUnitAt(pRenderEnd - 1) == 0x0D) {
        pRenderEnd--;
      }
      if (pos < sanitizedText.length && sanitizedText.codeUnitAt(pos) == 0x0A) {
        pos++;
      }
      final pEnd = pos;
      final isTitle = isFirstParagraph && pRenderEnd > pStart;
      isFirstParagraph = false;

      if (pStart == pRenderEnd) {
        if (currentLines.isNotEmpty &&
            currentY + lineHeight > config.columnHeight + 0.01) {
          pages.add(
            PageSlice(
              chapterIndex: chapterIndex,
              pageIndex: pages.length,
              startCharOffset: pageStart,
              endCharOffset: currentLines.last.endCharOffset,
              lines: currentLines,
            ),
          );
          currentLines = <LayoutLine>[];
          currentY = 0.0;
          pageStart = pStart;
        }
        currentLines.add(
          LayoutLine(
            text: sanitizedText.substring(pStart, pEnd),
            startCharOffset: pStart,
            endCharOffset: pEnd,
            x: 0,
            y: currentY,
            width: 0,
            height: lineHeight,
            isParagraphStart: true,
            isParagraphEnd: true,
            isChapterTitle: false,
          ),
        );
        currentY += lineHeight + config.paragraphSpacing;
        continue;
      }

      final indent = (!isTitle && config.paragraphIndentChars > 0)
          ? config.paragraphIndentChars * config.fontSize
          : 0.0;

      var lineStart = pStart;
      while (lineStart < pRenderEnd) {
        final isParaStart = lineStart == pStart;
        final x = isParaStart ? indent : 0.0;
        final maxLineW = (config.columnWidth - x).clamp(
          config.fontSize,
          config.columnWidth,
        );
        final estimatedChars = (maxLineW / approxGlyphW).floor().clamp(1, 200);
        var lineRenderEnd = (lineStart + estimatedChars).clamp(
          lineStart + 1,
          pRenderEnd,
        );

        // Refine using TextPainter to avoid overflow.
        while (lineRenderEnd > lineStart + 1) {
          probe.text = TextSpan(
            text: sanitizedText.substring(lineStart, lineRenderEnd),
            style: isTitle
                ? baseStyle.copyWith(fontWeight: FontWeight.w700)
                : baseStyle,
          );
          probe.layout();
          if (probe.width <= maxLineW + 0.5) break;
          lineRenderEnd--;
        }
        // Protect surrogate pairs.
        if (lineRenderEnd < pRenderEnd &&
            _isLowSurrogate(sanitizedText.codeUnitAt(lineRenderEnd)) &&
            lineRenderEnd - 1 > lineStart) {
          lineRenderEnd--;
        }

        final isParaEnd = lineRenderEnd >= pRenderEnd;
        final fullLineEnd = isParaEnd ? pEnd : lineRenderEnd;
        probe.text = TextSpan(
          text: sanitizedText.substring(lineStart, lineRenderEnd),
          style: isTitle
              ? baseStyle.copyWith(fontWeight: FontWeight.w700)
              : baseStyle,
        );
        probe.layout();

        if (currentLines.isNotEmpty &&
            currentY + lineHeight > config.columnHeight + 0.01) {
          pages.add(
            PageSlice(
              chapterIndex: chapterIndex,
              pageIndex: pages.length,
              startCharOffset: pageStart,
              endCharOffset: currentLines.last.endCharOffset,
              lines: currentLines,
            ),
          );
          currentLines = <LayoutLine>[];
          currentY = 0.0;
          pageStart = lineStart;
        }

        currentLines.add(
          LayoutLine(
            text: sanitizedText.substring(lineStart, fullLineEnd),
            startCharOffset: lineStart,
            endCharOffset: fullLineEnd,
            x: x,
            y: currentY,
            width: probe.width,
            height: lineHeight,
            isParagraphStart: isParaStart,
            isParagraphEnd: isParaEnd,
            isChapterTitle: isTitle,
          ),
        );
        currentY += lineHeight;
        if (isParaEnd) {
          currentY += config.paragraphSpacing;
        }
        lineStart = lineRenderEnd;
      }
    }

    if (currentLines.isNotEmpty) {
      pages.add(
        PageSlice(
          chapterIndex: chapterIndex,
          pageIndex: pages.length,
          startCharOffset: pageStart,
          endCharOffset: sanitizedText.length,
          lines: currentLines,
        ),
      );
    }

    return pages;
  }

  bool _isLowSurrogate(int codeUnit) =>
      codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;
}
