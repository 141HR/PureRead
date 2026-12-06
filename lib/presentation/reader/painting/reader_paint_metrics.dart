import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, listEquals;
import 'package:flutter/rendering.dart';

import '../../../domain/domain.dart';
import '../../../shared/reader/inline_image_marker.dart';
import '../../../shared/reader/platform_font_catalog.dart';

/// Hit-test payload returned by `ReaderPagePainter.hitTestImage` when a
/// pointer tap intersects an inline EPUB illustration.
typedef InlineImageHit = ({InlineImageRef ref, Rect rect});

/// Resolved platform typography and base text style for a single paint pass.
typedef ResolvedReaderTypography = ({
  String? fontFamily,
  List<String>? fontFamilyFallback,
  FontWeight regularWeight,
  TextStyle baseStyle,
});

/// Shared layout geometry, platform font resolution, inline-image hit-testing,
/// and CJK/surrogate text helpers for reader painter layers.
abstract final class ReaderPaintMetrics {
  /// Resolves platform font family, fallback chain, weight, and base style.
  static ResolvedReaderTypography resolveTypography(
    PaginationConfig config,
    Color textColor,
  ) {
    final isWin = defaultTargetPlatform == TargetPlatform.windows;
    final fontFamily = resolveFontFamilyForPlatform(
      config.fontFamily,
      isWindows: isWin,
    );
    final fontFamilyFallback = resolveFontFamilyFallbackForPlatform(
      isWindows: isWin,
    );
    final regularWeight =
        FontWeight.values[resolveFontWeightIndex(config.fontWeightValue)];
    final baseStyle = TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      fontSize: config.fontSize,
      fontWeight: regularWeight,
      height: config.lineHeightMultiplier,
      letterSpacing: config.letterSpacing,
      color: textColor,
    );
    return (
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      regularWeight: regularWeight,
      baseStyle: baseStyle,
    );
  }

  /// Left origin X for a single-column page inside a canvas of [size].
  static double singleColumnOriginX(Size size, PaginationConfig config) =>
      math.max(0.0, (size.width - config.columnWidth) / 2);

  /// Left, right, and divider X coordinates for a two-column spread.
  static ({double leftOriginX, double rightOriginX, double dividerX})
  spreadOrigins(Size size, PaginationConfig config) {
    final spreadWidth = config.columnWidth * 2 + config.columnGap;
    final leftOriginX = math.max(0.0, (size.width - spreadWidth) / 2);
    final rightOriginX = leftOriginX + config.columnWidth + config.columnGap;
    final dividerX = leftOriginX + config.columnWidth + config.columnGap / 2;
    return (
      leftOriginX: leftOriginX,
      rightOriginX: rightOriginX,
      dividerX: dividerX,
    );
  }

  /// Computes the painted image bounds for an inline image [LayoutLine].
  static Rect computeImageRect({
    required Offset sliceOrigin,
    required LayoutLine line,
  }) {
    final vPad = line.height > 14.0 ? 6.0 : 0.0;
    final drawH = math.max(1.0, line.height - vPad * 2);
    return Rect.fromLTWH(
      sliceOrigin.dx + line.x,
      sliceOrigin.dy + line.y + vPad,
      math.max(1.0, line.width),
      drawH,
    );
  }

  /// Pure geometric hit-test locating an inline EPUB image under [localPosition].
  static InlineImageHit? hitTestImage({
    required Offset localPosition,
    required Size size,
    required PaginationConfig config,
    required PageSlice? leftPage,
    required PageSlice? rightPage,
    double contentTopOffset = 0.0,
  }) {
    final topY = contentTopOffset;
    if (config.columnCount == 2) {
      final origins = spreadOrigins(size, config);
      if (leftPage != null) {
        final hit = _hitTestSlice(
          localPosition,
          leftPage,
          Offset(origins.leftOriginX, topY),
        );
        if (hit != null) return hit;
      }
      if (rightPage != null) {
        return _hitTestSlice(
          localPosition,
          rightPage,
          Offset(origins.rightOriginX, topY),
        );
      }
      return null;
    }

    if (leftPage == null) return null;
    return _hitTestSlice(
      localPosition,
      leftPage,
      Offset(singleColumnOriginX(size, config), topY),
    );
  }

  static InlineImageHit? _hitTestSlice(
    Offset localPosition,
    PageSlice slice,
    Offset origin,
  ) {
    for (final line in slice.lines) {
      final imageRef = InlineImageMarker.tryParseLine(line.text);
      if (imageRef == null) continue;
      final rect = computeImageRect(sliceOrigin: origin, line: line);
      if (rect.contains(localPosition)) {
        return (ref: imageRef, rect: rect);
      }
    }
    return null;
  }

  /// Trims trailing `\r` and `\n` characters preserved for offset conservation.
  static String trimTrailingLineBreaks(String text) {
    var end = text.length;
    while (end > 0) {
      final cu = text.codeUnitAt(end - 1);
      if (cu == 0x0A || cu == 0x0D) {
        end--;
      } else {
        break;
      }
    }
    return end == text.length ? text : text.substring(0, end);
  }

  static bool isHighSurrogate(int cu) => cu >= 0xD800 && cu <= 0xDBFF;

  static bool isLowSurrogate(int cu) => cu >= 0xDC00 && cu <= 0xDFFF;

  static bool isCjkIdeograph(int cp) {
    return (cp >= 0x4E00 && cp <= 0x9FFF) ||
        (cp >= 0x3400 && cp <= 0x4DBF) ||
        (cp >= 0xF900 && cp <= 0xFAFF) ||
        (cp >= 0x20000 && cp <= 0x2FA1F);
  }

  static bool isAsciiAlphaNum(int cp) {
    return (cp >= 0x30 && cp <= 0x39) ||
        (cp >= 0x41 && cp <= 0x5A) ||
        (cp >= 0x61 && cp <= 0x7A);
  }

  static bool needsCjkAsciiGap(int leftCp, int rightCp) {
    return (isCjkIdeograph(leftCp) && isAsciiAlphaNum(rightCp)) ||
        (isAsciiAlphaNum(leftCp) && isCjkIdeograph(rightCp));
  }
}

/// Per-paint resolver caching regular and chapter-title glyph style buckets.
class GlyphBucketResolver {
  GlyphBucketResolver({
    required this.cache,
    required this._typography,
    required this._textColor,
    required this._config,
  });

  final GlyphPainterCache cache;
  final ResolvedReaderTypography _typography;
  final Color _textColor;
  final PaginationConfig _config;
  GlyphStyleBucket? _regularBucket;
  GlyphStyleBucket? _titleBucket;

  GlyphStyleBucket resolve(bool isChapterTitle, TextStyle style) {
    if (isChapterTitle) {
      return _titleBucket ??= cache.bucketFor(
        fontFamily: _typography.fontFamily,
        fontFamilyFallback: _typography.fontFamilyFallback,
        fontSize: style.fontSize ?? _config.fontSize,
        fontWeight: style.fontWeight ?? FontWeight.w700,
        height: style.height ?? _config.lineHeightMultiplier,
        color: style.color ?? _textColor,
      );
    }
    return _regularBucket ??= cache.bucketFor(
      fontFamily: _typography.fontFamily,
      fontFamilyFallback: _typography.fontFamilyFallback,
      fontSize: style.fontSize ?? _config.fontSize,
      fontWeight: style.fontWeight ?? _typography.regularWeight,
      height: style.height ?? _config.lineHeightMultiplier,
      color: style.color ?? _textColor,
    );
  }
}

class _GlyphStyleKey {
  const _GlyphStyleKey({
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.fontSize,
    required this.fontWeightValue,
    required this.height,
    required this.colorArgb,
  });

  final String? fontFamily;
  final List<String>? fontFamilyFallback;
  final double fontSize;
  final int fontWeightValue;
  final double height;
  final int colorArgb;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _GlyphStyleKey &&
          fontFamily == other.fontFamily &&
          listEquals(fontFamilyFallback, other.fontFamilyFallback) &&
          fontSize == other.fontSize &&
          fontWeightValue == other.fontWeightValue &&
          height == other.height &&
          colorArgb == other.colorArgb;

  @override
  int get hashCode => Object.hash(
    fontFamily,
    Object.hashAll(fontFamilyFallback ?? const <String>[]),
    fontSize,
    fontWeightValue,
    height,
    colorArgb,
  );
}

/// Cached text style bucket referenced by [GlyphPainterCache].
class GlyphStyleBucket {
  const GlyphStyleBucket({required this.id, required this.style});
  final int id;
  final TextStyle style;
}

class _BucketedGlyphKey {
  const _BucketedGlyphKey(this.bucketId, this.glyph);
  final int bucketId;
  final String glyph;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BucketedGlyphKey &&
          bucketId == other.bucketId &&
          glyph == other.glyph;

  @override
  int get hashCode => Object.hash(bucketId, glyph);
}

/// Bounded 4096-entry LRU glyph `TextPainter` cache grouped by style bucket.
class GlyphPainterCache {
  static const int maxEntries = 4096;
  static const int _maxBuckets = 32;

  int _nextBucketId = 1;
  final LinkedHashMap<_GlyphStyleKey, GlyphStyleBucket> _buckets =
      LinkedHashMap<_GlyphStyleKey, GlyphStyleBucket>();
  final LinkedHashMap<_BucketedGlyphKey, TextPainter> _entries =
      LinkedHashMap<_BucketedGlyphKey, TextPainter>();

  int get length => _entries.length;
  int get bucketCount => _buckets.length;

  GlyphStyleBucket bucketFor({
    required String? fontFamily,
    required List<String>? fontFamilyFallback,
    required double fontSize,
    required FontWeight fontWeight,
    required double height,
    required Color color,
  }) {
    final styleKey = _GlyphStyleKey(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      fontSize: fontSize,
      fontWeightValue: fontWeight.value,
      height: height,
      colorArgb: color.toARGB32(),
    );
    final existing = _buckets.remove(styleKey);
    if (existing != null) {
      _buckets[styleKey] = existing;
      return existing;
    }

    while (_buckets.length >= _maxBuckets && _buckets.isNotEmpty) {
      final evictedBucket = _buckets.remove(_buckets.keys.first);
      if (evictedBucket != null) {
        _evictBucketEntries(evictedBucket.id);
      }
    }

    final bucket = GlyphStyleBucket(
      id: _nextBucketId++,
      style: TextStyle(
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
        fontSize: fontSize,
        fontWeight: fontWeight,
        height: height,
        color: color,
      ),
    );
    _buckets[styleKey] = bucket;
    return bucket;
  }

  TextPainter obtainFromBucket(GlyphStyleBucket bucket, String glyph) {
    final key = _BucketedGlyphKey(bucket.id, glyph);
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return existing;
    }

    final painter = TextPainter(
      text: TextSpan(text: glyph, style: bucket.style),
      textDirection: TextDirection.ltr,
    )..layout();

    while (_entries.length >= maxEntries && _entries.isNotEmpty) {
      _entries.remove(_entries.keys.first)?.dispose();
    }
    _entries[key] = painter;
    return painter;
  }

  void _evictBucketEntries(int bucketId) {
    final keysToRemove = _entries.keys
        .where((k) => k.bucketId == bucketId)
        .toList(growable: false);
    for (final k in keysToRemove) {
      _entries.remove(k)?.dispose();
    }
  }

  void clear() {
    for (final entry in _entries.values) {
      entry.dispose();
    }
    _entries.clear();
    _buckets.clear();
  }
}
