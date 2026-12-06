import 'dart:math' as math;

import 'package:flutter/rendering.dart';

/// Paints optional canvas header and left/right footer HUD lines.
abstract final class StatusHudPainter {
  /// Paints the optional top chrome header line.
  static void paintHeader(
    Canvas canvas,
    Size size, {
    required String? headerText,
    required String? fontFamily,
    required List<String>? fontFamilyFallback,
    required Color secondaryTextColor,
  }) {
    if (headerText == null || headerText.isEmpty) return;
    _paintLine(
      canvas,
      text: headerText,
      offset: const Offset(16, 8),
      maxWidth: math.max(40.0, size.width - 32),
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      secondaryTextColor: secondaryTextColor,
      ellipsis: '...',
    );
  }

  /// Paints optional bottom-left and bottom-right footer HUD lines.
  static void paintFooter(
    Canvas canvas,
    Size size, {
    required String? footerLeftText,
    required String? footerRightText,
    required String? fontFamily,
    required List<String>? fontFamilyFallback,
    required Color secondaryTextColor,
  }) {
    final footerY = math.max(0.0, size.height - 24);
    final halfWidth = math.max(40.0, size.width * 0.5 - 24);

    if (footerLeftText != null && footerLeftText.isNotEmpty) {
      _paintLine(
        canvas,
        text: footerLeftText,
        offset: Offset(16, footerY),
        maxWidth: halfWidth,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
        secondaryTextColor: secondaryTextColor,
        ellipsis: '...',
      );
    }

    if (footerRightText != null && footerRightText.isNotEmpty) {
      _paintLine(
        canvas,
        text: footerRightText,
        offset: Offset(16, footerY),
        maxWidth: halfWidth,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
        secondaryTextColor: secondaryTextColor,
        alignRightToCanvasWidth: size.width,
      );
    }
  }

  static void _paintLine(
    Canvas canvas, {
    required String text,
    required Offset offset,
    required double maxWidth,
    required String? fontFamily,
    required List<String>? fontFamilyFallback,
    required Color secondaryTextColor,
    String? ellipsis,
    double? alignRightToCanvasWidth,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
          fontSize: 12,
          color: secondaryTextColor,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: ellipsis,
    )..layout(maxWidth: maxWidth);
    try {
      final paintOffset = alignRightToCanvasWidth == null
          ? offset
          : Offset(
              math.max(16.0, alignRightToCanvasWidth - 16 - tp.width),
              offset.dy,
            );
      tp.paint(canvas, paintOffset);
    } finally {
      tp.dispose();
    }
  }
}
