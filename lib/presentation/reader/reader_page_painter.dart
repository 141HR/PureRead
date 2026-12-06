import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/rendering.dart';

import '../../application/reader/epub_image_cache.dart';
import '../../domain/domain.dart';
import 'painting/background_layer_painter.dart';
import 'painting/content_layer_painter.dart';
import 'painting/reader_paint_metrics.dart';
import 'painting/status_hud_painter.dart';

export 'painting/reader_paint_metrics.dart' show InlineImageHit;

/// CustomPainter rendering one [PageSlice] (single-column) or a paired spread
/// `(P_{2k}, P_{2k+1})` (two-column), with theme background, subtle procedural
/// paper-grain texture, 2-column book-spine shadow, CJK-ASCII `0.2em`
/// micro-spacing (or exact [LayoutLine.charXOffsets]), and optional canvas
/// header/footer lines.
class ReaderPagePainter extends CustomPainter {
  ReaderPagePainter({
    required this.config,
    required this.leftPage,
    this.rightPage,
    this.backgroundColor,
    required this.textColor,
    required this.secondaryTextColor,
    this.dividerColor,
    this.headerText,
    this.footerLeftText,
    this.footerRightText,
    this.contentTopOffset = 0.0,
    this.enablePaperGrain = true,
    this.enableSpineShadow = true,
    this.epubImageCache,
    this.book,
    this.ttsHighlightChapterIndex,
    this.ttsHighlightStartOffset,
    this.ttsHighlightEndOffset,
    this.ttsHighlightColor,
  }) : super(repaint: epubImageCache);

  final PaginationConfig config;
  final PageSlice? leftPage;
  final PageSlice? rightPage;
  final Color? backgroundColor;
  final Color textColor;
  final Color secondaryTextColor;
  final Color? dividerColor;
  final String? headerText;
  final String? footerLeftText;
  final String? footerRightText;
  final double contentTopOffset;
  final bool enablePaperGrain;
  final bool enableSpineShadow;
  final EpubImageCache? epubImageCache;
  final Book? book;
  final int? ttsHighlightChapterIndex;
  final int? ttsHighlightStartOffset;
  final int? ttsHighlightEndOffset;
  final Color? ttsHighlightColor;

  @visibleForTesting
  static int get debugGlyphCacheLength =>
      ContentLayerPainter.debugGlyphCacheLength;

  @visibleForTesting
  static int get debugGlyphCacheMaxEntries =>
      ContentLayerPainter.debugGlyphCacheMaxEntries;

  @visibleForTesting
  static int get debugGlyphStyleBucketCount =>
      ContentLayerPainter.debugGlyphStyleBucketCount;

  @visibleForTesting
  static int get debugPaperGrainTileCount =>
      BackgroundLayerPainter.debugPaperGrainTileCount;

  @visibleForTesting
  static void debugResetCaches() {
    ContentLayerPainter.resetCaches();
    BackgroundLayerPainter.resetCaches();
  }

  /// Computes the painted image bounds for an inline image [LayoutLine] inside
  /// a slice positioned at [sliceOrigin].
  static Rect computeImageRect({
    required Offset sliceOrigin,
    required LayoutLine line,
  }) => ReaderPaintMetrics.computeImageRect(
    sliceOrigin: sliceOrigin,
    line: line,
  );

  /// Pure geometric hit-test locating an inline EPUB image under
  /// [localPosition] inside a canvas of [size].
  static InlineImageHit? hitTestImage({
    required Offset localPosition,
    required Size size,
    required PaginationConfig config,
    required PageSlice? leftPage,
    required PageSlice? rightPage,
    double contentTopOffset = 0.0,
  }) => ReaderPaintMetrics.hitTestImage(
    localPosition: localPosition,
    size: size,
    config: config,
    leftPage: leftPage,
    rightPage: rightPage,
    contentTopOffset: contentTopOffset,
  );

  /// Trims trailing `\r` and `\n` characters preserved in [LayoutLine.text]
  /// for character-offset conservation.
  static String trimTrailingLineBreaks(String text) =>
      ReaderPaintMetrics.trimTrailingLineBreaks(text);

  @override
  void paint(Canvas canvas, Size size) {
    BackgroundLayerPainter.paintBackgroundAndGrain(
      canvas,
      size,
      backgroundColor: backgroundColor,
      enablePaperGrain: enablePaperGrain,
    );

    final typography = ReaderPaintMetrics.resolveTypography(config, textColor);

    StatusHudPainter.paintHeader(
      canvas,
      size,
      headerText: headerText,
      fontFamily: typography.fontFamily,
      fontFamilyFallback: typography.fontFamilyFallback,
      secondaryTextColor: secondaryTextColor,
    );

    final bucketResolver = ContentLayerPainter.createBucketResolver(
      typography: typography,
      textColor: textColor,
      config: config,
    );
    final topY = contentTopOffset;

    if (config.columnCount == 2) {
      final origins = ReaderPaintMetrics.spreadOrigins(size, config);
      if (leftPage != null) {
        _paintSlice(
          canvas,
          leftPage!,
          Offset(origins.leftOriginX, topY),
          typography,
          bucketResolver,
        );
      }
      BackgroundLayerPainter.paintSpineShadowAndDivider(
        canvas,
        size,
        config: config,
        dividerX: origins.dividerX,
        topY: topY,
        backgroundColor: backgroundColor,
        secondaryTextColor: secondaryTextColor,
        dividerColor: dividerColor,
        enableSpineShadow: enableSpineShadow,
      );
      if (rightPage != null) {
        _paintSlice(
          canvas,
          rightPage!,
          Offset(origins.rightOriginX, topY),
          typography,
          bucketResolver,
        );
      }
    } else if (leftPage != null) {
      final originX = ReaderPaintMetrics.singleColumnOriginX(size, config);
      _paintSlice(
        canvas,
        leftPage!,
        Offset(originX, topY),
        typography,
        bucketResolver,
      );
    }

    StatusHudPainter.paintFooter(
      canvas,
      size,
      footerLeftText: footerLeftText,
      footerRightText: footerRightText,
      fontFamily: typography.fontFamily,
      fontFamilyFallback: typography.fontFamilyFallback,
      secondaryTextColor: secondaryTextColor,
    );
  }

  void _paintSlice(
    Canvas canvas,
    PageSlice slice,
    Offset origin,
    ResolvedReaderTypography typography,
    GlyphBucketResolver bucketResolver,
  ) {
    ContentLayerPainter.paintSlice(
      canvas,
      slice,
      origin,
      config: config,
      typography: typography,
      bucketResolver: bucketResolver,
      backgroundColor: backgroundColor,
      secondaryTextColor: secondaryTextColor,
      dividerColor: dividerColor,
      epubImageCache: epubImageCache,
      book: book,
      ttsHighlightChapterIndex: ttsHighlightChapterIndex,
      ttsHighlightStartOffset: ttsHighlightStartOffset,
      ttsHighlightEndOffset: ttsHighlightEndOffset,
      ttsHighlightColor: ttsHighlightColor,
    );
  }

  @override
  bool shouldRepaint(covariant ReaderPagePainter oldDelegate) {
    return oldDelegate.leftPage != leftPage ||
        oldDelegate.rightPage != rightPage ||
        oldDelegate.config != config ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.textColor != textColor ||
        oldDelegate.secondaryTextColor != secondaryTextColor ||
        oldDelegate.dividerColor != dividerColor ||
        oldDelegate.headerText != headerText ||
        oldDelegate.footerLeftText != footerLeftText ||
        oldDelegate.footerRightText != footerRightText ||
        oldDelegate.contentTopOffset != contentTopOffset ||
        oldDelegate.enablePaperGrain != enablePaperGrain ||
        oldDelegate.enableSpineShadow != enableSpineShadow ||
        oldDelegate.epubImageCache != epubImageCache ||
        oldDelegate.book != book ||
        oldDelegate.ttsHighlightChapterIndex != ttsHighlightChapterIndex ||
        oldDelegate.ttsHighlightStartOffset != ttsHighlightStartOffset ||
        oldDelegate.ttsHighlightEndOffset != ttsHighlightEndOffset ||
        oldDelegate.ttsHighlightColor != ttsHighlightColor;
  }
}
