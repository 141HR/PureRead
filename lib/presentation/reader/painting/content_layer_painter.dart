import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import '../../../application/reader/epub_image_cache.dart';
import '../../../domain/domain.dart';
import '../../../shared/reader/inline_image_marker.dart';
import 'reader_paint_metrics.dart';

/// Paints paginated page slices including TTS sentence highlights, inline EPUB
/// illustrations, glyph-cached `charXOffsets` runs, and CJK-spaced spans.
abstract final class ContentLayerPainter {
  static final GlyphPainterCache _glyphCache = GlyphPainterCache();

  static int get debugGlyphCacheLength => _glyphCache.length;
  static int get debugGlyphCacheMaxEntries => GlyphPainterCache.maxEntries;
  static int get debugGlyphStyleBucketCount => _glyphCache.bucketCount;

  static void resetCaches() => _glyphCache.clear();

  /// Creates a per-paint bucket resolver backed by the shared glyph cache.
  static GlyphBucketResolver createBucketResolver({
    required ResolvedReaderTypography typography,
    required Color textColor,
    required PaginationConfig config,
  }) => GlyphBucketResolver(
    cache: _glyphCache,
    typography: typography,
    textColor: textColor,
    config: config,
  );

  /// Paints a single [PageSlice] at [origin].
  static void paintSlice(
    Canvas canvas,
    PageSlice slice,
    Offset origin, {
    required PaginationConfig config,
    required ResolvedReaderTypography typography,
    required GlyphBucketResolver bucketResolver,
    required Color? backgroundColor,
    required Color secondaryTextColor,
    required Color? dividerColor,
    required EpubImageCache? epubImageCache,
    required Book? book,
    required int? ttsHighlightChapterIndex,
    required int? ttsHighlightStartOffset,
    required int? ttsHighlightEndOffset,
    required Color? ttsHighlightColor,
  }) {
    final hlStart = ttsHighlightStartOffset;
    final hlEnd = ttsHighlightEndOffset;
    if (ttsHighlightChapterIndex == slice.chapterIndex &&
        hlStart != null &&
        hlEnd != null &&
        hlStart < hlEnd) {
      _paintTtsHighlights(
        canvas,
        slice,
        origin,
        highlightStart: hlStart,
        highlightEnd: hlEnd,
        backgroundColor: backgroundColor,
        ttsHighlightColor: ttsHighlightColor,
      );
    }

    for (final line in slice.lines) {
      final imageRef = InlineImageMarker.tryParseLine(line.text);
      if (imageRef != null) {
        _paintInlineImage(
          canvas,
          origin,
          line,
          imageRef,
          typography: typography,
          backgroundColor: backgroundColor,
          secondaryTextColor: secondaryTextColor,
          dividerColor: dividerColor,
          epubImageCache: epubImageCache,
          book: book,
        );
        continue;
      }

      final visibleText = ReaderPaintMetrics.trimTrailingLineBreaks(line.text);
      if (visibleText.isEmpty) continue;

      final lineStyle = line.isChapterTitle
          ? typography.baseStyle.copyWith(fontWeight: FontWeight.w700)
          : typography.baseStyle;

      final xOffsets = line.charXOffsets;
      if (xOffsets != null && xOffsets.isNotEmpty) {
        _paintWithCharOffsets(
          canvas,
          visibleText: visibleText,
          xOffsets: xOffsets,
          origin: Offset(origin.dx + line.x, origin.dy + line.y),
          style: lineStyle,
          bucket: bucketResolver.resolve(line.isChapterTitle, lineStyle),
        );
        continue;
      }

      final span = _buildCjkSpacedSpan(
        visibleText: visibleText,
        style: lineStyle,
        config: config,
      );
      final painter = TextPainter(text: span, textDirection: TextDirection.ltr)
        ..layout();
      try {
        painter.paint(canvas, Offset(origin.dx + line.x, origin.dy + line.y));
      } finally {
        painter.dispose();
      }
    }
  }

  static void _paintTtsHighlights(
    Canvas canvas,
    PageSlice slice,
    Offset origin, {
    required int highlightStart,
    required int highlightEnd,
    required Color? backgroundColor,
    required Color? ttsHighlightColor,
  }) {
    final isDark = (backgroundColor?.computeLuminance() ?? 1.0) < 0.3;
    final color =
        ttsHighlightColor ??
        (isDark ? const Color(0x4882B1FF) : const Color(0x384A6B53));
    final highlightPaint = Paint()..color = color;

    for (final line in slice.lines) {
      if (InlineImageMarker.tryParseLine(line.text) != null) continue;
      final visibleText = ReaderPaintMetrics.trimTrailingLineBreaks(line.text);
      if (visibleText.isEmpty) continue;

      final visStart = line.startCharOffset;
      final visEnd = visStart + visibleText.length;
      final overlapStart = math.max(visStart, highlightStart);
      final overlapEnd = math.min(visEnd, highlightEnd);
      if (overlapStart >= overlapEnd) continue;

      final double leftX;
      final double rightX;
      final xOffsets = line.charXOffsets;
      if (xOffsets != null && xOffsets.isNotEmpty) {
        final localStart = overlapStart - visStart;
        final localEnd = overlapEnd - visStart;
        final startDx =
            localStart < xOffsets.length ? xOffsets[localStart] : line.width;
        final double endDx;
        if (localEnd >= visibleText.length) {
          endDx = math.max(startDx, line.width);
        } else if (localEnd < xOffsets.length) {
          var idx = localEnd;
          while (idx < xOffsets.length && xOffsets[idx] <= startDx) {
            idx++;
          }
          endDx = idx < xOffsets.length
              ? xOffsets[idx]
              : math.max(startDx, line.width);
        } else {
          endDx = math.max(startDx, line.width);
        }
        leftX = origin.dx + line.x + startDx;
        rightX = origin.dx + line.x + endDx;
      } else {
        if (line.width <= 0.0) continue;
        leftX = origin.dx + line.x;
        rightX = origin.dx + line.x + line.width;
      }

      if (rightX <= leftX) continue;
      final rect = Rect.fromLTRB(
        leftX - 2.0,
        origin.dy + line.y + 1.0,
        rightX + 2.0,
        origin.dy + line.y + math.max(2.0, line.height - 1.0),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(4.0)),
        highlightPaint,
      );
    }
  }

  static void _paintInlineImage(
    Canvas canvas,
    Offset origin,
    LayoutLine line,
    InlineImageRef imageRef, {
    required ResolvedReaderTypography typography,
    required Color? backgroundColor,
    required Color secondaryTextColor,
    required Color? dividerColor,
    required EpubImageCache? epubImageCache,
    required Book? book,
  }) {
    final imageRect = ReaderPaintMetrics.computeImageRect(
      sliceOrigin: origin,
      line: line,
    );
    final rrect = RRect.fromRectAndRadius(
      imageRect,
      const Radius.circular(4.0),
    );
    final borderColor = (dividerColor ?? secondaryTextColor).withAlpha(56);
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = borderColor;

    ui.Image? decoded;
    var failed = false;
    if (epubImageCache != null && book != null) {
      decoded = epubImageCache.getCached(book.id, imageRef.archivePath);
      if (decoded == null) {
        failed = epubImageCache.isFailed(book.id, imageRef.archivePath);
        if (!failed && !epubImageCache.isLoading(book.id, imageRef.archivePath)) {
          unawaited(epubImageCache.loadImage(book, imageRef.archivePath));
        }
      }
    }

    if (decoded != null) {
      canvas.save();
      canvas.clipRRect(rrect);
      paintImage(
        canvas: canvas,
        rect: imageRect,
        image: decoded,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
      );
      canvas.restore();
      canvas.drawRRect(rrect, borderPaint);
      return;
    }

    final isDark = (backgroundColor?.computeLuminance() ?? 1.0) < 0.3;
    final fillColor = backgroundColor != null
        ? Color.lerp(
            backgroundColor,
            isDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000),
            isDark ? 0.07 : 0.04,
          )!
        : const Color(0x14808080);
    canvas.drawRRect(rrect, Paint()..color = fillColor);
    canvas.drawRRect(rrect, borderPaint);

    if (imageRect.width >= 40.0 && imageRect.height >= 26.0) {
      final label = failed
          ? '图片加载失败'
          : (imageRef.alt.isNotEmpty ? imageRef.alt : '图片加载中…');
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontFamily: typography.fontFamily,
            fontFamilyFallback: typography.fontFamilyFallback,
            fontSize: 12,
            color: secondaryTextColor.withAlpha(failed ? 200 : 165),
          ),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: math.max(16.0, imageRect.width - 16.0));
      try {
        canvas.save();
        canvas.clipRRect(rrect);
        tp.paint(
          canvas,
          Offset(
            imageRect.left + (imageRect.width - tp.width) * 0.5,
            imageRect.top + (imageRect.height - tp.height) * 0.5,
          ),
        );
        canvas.restore();
      } finally {
        tp.dispose();
      }
    }
  }

  static void _paintWithCharOffsets(
    Canvas canvas, {
    required String visibleText,
    required List<double> xOffsets,
    required Offset origin,
    required TextStyle style,
    required GlyphStyleBucket bucket,
  }) {
    var i = 0;
    final len = visibleText.length;
    while (i < len) {
      if (i >= xOffsets.length) {
        final tp = TextPainter(
          text: TextSpan(text: visibleText.substring(i), style: style),
          textDirection: TextDirection.ltr,
        )..layout();
        try {
          final lastX = xOffsets.isNotEmpty ? xOffsets.last : 0.0;
          tp.paint(canvas, Offset(origin.dx + lastX, origin.dy));
        } finally {
          tp.dispose();
        }
        break;
      }

      final cu = visibleText.codeUnitAt(i);
      final step =
          (ReaderPaintMetrics.isHighSurrogate(cu) &&
              i + 1 < len &&
              ReaderPaintMetrics.isLowSurrogate(visibleText.codeUnitAt(i + 1)))
          ? 2
          : 1;
      final glyph = visibleText.substring(i, i + step);
      _glyphCache
          .obtainFromBucket(bucket, glyph)
          .paint(canvas, Offset(origin.dx + xOffsets[i], origin.dy));
      i += step;
    }
  }

  static InlineSpan _buildCjkSpacedSpan({
    required String visibleText,
    required TextStyle style,
    required PaginationConfig config,
  }) {
    if (!config.enableCjkSpacing || visibleText.length <= 1) {
      return TextSpan(text: visibleText, style: style);
    }

    final cjkGap = config.fontSize * 0.2;
    final spans = <InlineSpan>[];
    var runStart = 0;
    var pos = 0;
    var prevCp = -1;
    var prevPos = -1;
    var prevStep = 1;

    while (pos < visibleText.length) {
      final cu = visibleText.codeUnitAt(pos);
      var cp = cu;
      var step = 1;
      if (ReaderPaintMetrics.isHighSurrogate(cu) &&
          pos + 1 < visibleText.length) {
        final low = visibleText.codeUnitAt(pos + 1);
        if (ReaderPaintMetrics.isLowSurrogate(low)) {
          cp = 0x10000 + (((cu - 0xD800) << 10) | (low - 0xDC00));
          step = 2;
        }
      }

      if (prevCp != -1 && ReaderPaintMetrics.needsCjkAsciiGap(prevCp, cp)) {
        if (prevPos > runStart) {
          spans.add(
            TextSpan(
              text: visibleText.substring(runStart, prevPos),
              style: style,
            ),
          );
        }
        spans.add(
          TextSpan(
            text: visibleText.substring(prevPos, prevPos + prevStep),
            style: style.copyWith(
              letterSpacing: (style.letterSpacing ?? 0.0) + cjkGap,
            ),
          ),
        );
        runStart = pos;
      }

      prevCp = cp;
      prevPos = pos;
      prevStep = step;
      pos += step;
    }

    if (spans.isEmpty) return TextSpan(text: visibleText, style: style);
    if (runStart < visibleText.length) {
      spans.add(TextSpan(text: visibleText.substring(runStart), style: style));
    }
    return TextSpan(children: spans);
  }
}
