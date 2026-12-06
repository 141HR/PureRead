import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import '../../../domain/domain.dart';

/// Paints the reader canvas solid background fill, procedural paper-grain
/// texture tiles, and two-column book-spine shadow/divider.
abstract final class BackgroundLayerPainter {
  static final _PaperGrainBuffers _paperGrain = _PaperGrainBuffers.generate();
  static final _PaperGrainTileCache _paperGrainCache = _PaperGrainTileCache(
    _paperGrain,
  );
  static final _SpineShaderCache _spineShaderCache = _SpineShaderCache();

  static final Paint _bgPaint = Paint();
  static final Paint _grainShaderPaint = Paint();
  static final Paint _warmGrainPaint = Paint()
    ..strokeWidth = 1.0
    ..strokeCap = ui.StrokeCap.round;
  static final Paint _coolGrainPaint = Paint()
    ..strokeWidth = 1.0
    ..strokeCap = ui.StrokeCap.round;
  static final Paint _fiberPaint = Paint()
    ..strokeWidth = 0.65
    ..style = PaintingStyle.stroke;
  static final Paint _spineShadowPaint = Paint();
  static final Paint _dividerPaint = Paint()..strokeWidth = 1.0;

  /// Number of baked paper-grain tile textures currently cached.
  static int get debugPaperGrainTileCount => _paperGrainCache.length;

  /// Clears cached paper-grain GPU textures.
  static void resetCaches() => _paperGrainCache.clear();

  /// Paints background fill and optional paper-grain texture across [size].
  static void paintBackgroundAndGrain(
    Canvas canvas,
    Size size, {
    required Color? backgroundColor,
    required bool enablePaperGrain,
  }) {
    if (backgroundColor != null) {
      _bgPaint.color = backgroundColor;
      canvas.drawRect(Offset.zero & size, _bgPaint);
    }
    _paintPaperGrain(
      canvas,
      size,
      backgroundColor: backgroundColor,
      enablePaperGrain: enablePaperGrain,
    );
  }

  /// Paints the two-column center spine shadow and subtle divider line.
  static void paintSpineShadowAndDivider(
    Canvas canvas,
    Size size, {
    required PaginationConfig config,
    required double dividerX,
    required double topY,
    required Color? backgroundColor,
    required Color secondaryTextColor,
    required Color? dividerColor,
    required bool enableSpineShadow,
  }) {
    if (enableSpineShadow &&
        config.columnCount == 2 &&
        size.width.isFinite &&
        size.height.isFinite &&
        size.width > 0.0 &&
        size.height > 0.0) {
      final halfWidth =
          math.max(18.0, config.columnGap * 0.92).clamp(16.0, 44.0);
      final isDark = (backgroundColor?.computeLuminance() ?? 1.0) < 0.3;
      final leftX = dividerX - halfWidth;
      final rightX = dividerX + halfWidth;

      _spineShadowPaint.shader = _spineShaderCache.obtain(
        leftX: leftX,
        rightX: rightX,
        isDark: isDark,
      );
      canvas.drawRect(
        Rect.fromLTWH(leftX, 0.0, halfWidth * 2.0, size.height),
        _spineShadowPaint,
      );
    }

    _dividerPaint.color = dividerColor ?? secondaryTextColor.withAlpha(46);
    canvas.drawLine(
      Offset(dividerX, topY),
      Offset(dividerX, topY + config.columnHeight),
      _dividerPaint,
    );
  }

  static void _paintPaperGrain(
    Canvas canvas,
    Size size, {
    required Color? backgroundColor,
    required bool enablePaperGrain,
  }) {
    if (!enablePaperGrain ||
        backgroundColor == null ||
        !size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0.0 ||
        size.height <= 0.0) {
      return;
    }

    final luminance = backgroundColor.computeLuminance();
    final _PaperGrainTier tier;
    if (luminance < 0.02) {
      tier = _PaperGrainTier.oled;
    } else if (luminance < 0.3) {
      tier = _PaperGrainTier.dark;
    } else {
      tier = _PaperGrainTier.light;
    }

    final shader = _paperGrainCache.obtain(tier);
    if (shader != null) {
      _grainShaderPaint.shader = shader;
      canvas.drawRect(Offset.zero & size, _grainShaderPaint);
      return;
    }

    // Fallback when synchronous image baking is unavailable or pending.
    final colors = _PaperGrainTileCache.colorsForTier(tier);
    _warmGrainPaint.color = colors.warm;
    _coolGrainPaint.color = colors.cool;
    _fiberPaint.color = colors.fiber;

    const tile = _PaperGrainBuffers.tileSize;
    final cols = (size.width / tile).ceil().clamp(0, 24);
    final rows = (size.height / tile).ceil().clamp(0, 24);
    if (cols == 0 || rows == 0) return;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    var curX = 0.0;
    var curY = 0.0;
    for (var row = 0; row < rows; row++) {
      final ty = row * tile;
      for (var col = 0; col < cols; col++) {
        final tx = col * tile;
        final dx = tx - curX;
        final dy = ty - curY;
        if (dx != 0.0 || dy != 0.0) {
          canvas.translate(dx, dy);
          curX = tx;
          curY = ty;
        }
        canvas.drawRawPoints(
          ui.PointMode.points,
          _paperGrain.warmSpecks,
          _warmGrainPaint,
        );
        canvas.drawRawPoints(
          ui.PointMode.points,
          _paperGrain.coolSpecks,
          _coolGrainPaint,
        );
        canvas.drawRawPoints(
          ui.PointMode.lines,
          _paperGrain.fiberLines,
          _fiberPaint,
        );
      }
    }
    canvas.restore();
  }
}

class _PaperGrainBuffers {
  const _PaperGrainBuffers({
    required this.warmSpecks,
    required this.coolSpecks,
    required this.fiberLines,
  });

  static const double tileSize = 192.0;

  final Float32List warmSpecks;
  final Float32List coolSpecks;
  final Float32List fiberLines;

  static _PaperGrainBuffers generate() {
    var seed = 0x50757265;
    double nextUnit() {
      seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF;
      return seed / 4294967296.0;
    }

    const speckCount = 220;
    final warm = Float32List(speckCount * 2);
    final cool = Float32List(speckCount * 2);
    for (var i = 0; i < speckCount; i++) {
      warm[i * 2] = nextUnit() * tileSize;
      warm[i * 2 + 1] = nextUnit() * tileSize;
      cool[i * 2] = nextUnit() * tileSize;
      cool[i * 2 + 1] = nextUnit() * tileSize;
    }

    const fiberCount = 44;
    final fibers = Float32List(fiberCount * 4);
    for (var i = 0; i < fiberCount; i++) {
      final x = nextUnit() * tileSize;
      final y = nextUnit() * tileSize;
      final angle = (nextUnit() - 0.5) * math.pi;
      final len = 4.0 + nextUnit() * 6.0;
      fibers[i * 4] = x;
      fibers[i * 4 + 1] = y;
      fibers[i * 4 + 2] = x + math.cos(angle) * len;
      fibers[i * 4 + 3] = y + math.sin(angle) * len;
    }

    return _PaperGrainBuffers(
      warmSpecks: warm,
      coolSpecks: cool,
      fiberLines: fibers,
    );
  }
}

class _SpineShaderCache {
  double? _lastLeftX;
  double? _lastRightX;
  bool? _lastIsDark;
  ui.Shader? _lastShader;

  static const List<Color> _lightColors = <Color>[
    Color(0x00000000),
    Color(0x0C241B10),
    Color(0x201E160D),
    Color(0x2A1A120A),
    Color(0x161E160D),
    Color(0x06FFFFFF),
    Color(0x00000000),
  ];

  static const List<Color> _darkColors = <Color>[
    Color(0x00000000),
    Color(0x1A000000),
    Color(0x3A000000),
    Color(0x48000000),
    Color(0x22000000),
    Color(0x0BFFFFFF),
    Color(0x00000000),
  ];

  static const List<double> _stops = <double>[
    0.0,
    0.28,
    0.44,
    0.50,
    0.58,
    0.74,
    1.0,
  ];

  ui.Shader obtain({
    required double leftX,
    required double rightX,
    required bool isDark,
  }) {
    final cached = _lastShader;
    if (cached != null &&
        _lastLeftX == leftX &&
        _lastRightX == rightX &&
        _lastIsDark == isDark) {
      return cached;
    }
    final shader = ui.Gradient.linear(
      Offset(leftX, 0.0),
      Offset(rightX, 0.0),
      isDark ? _darkColors : _lightColors,
      _stops,
    );
    _lastLeftX = leftX;
    _lastRightX = rightX;
    _lastIsDark = isDark;
    _lastShader = shader;
    return shader;
  }
}

enum _PaperGrainTier { oled, dark, light }

class _BakedPaperGrain {
  const _BakedPaperGrain({required this.image, required this.shader});

  final ui.Image image;
  final ui.ImageShader shader;

  void dispose() {
    shader.dispose();
    image.dispose();
  }
}

class _PaperGrainTileCache {
  _PaperGrainTileCache(this._buffers);

  static const int _maxTiles = 3;
  static const int _tilePixels = 192;
  static final Float64List _identityMatrix4 = Float64List.fromList(<double>[
    1.0, 0.0, 0.0, 0.0,
    0.0, 1.0, 0.0, 0.0,
    0.0, 0.0, 1.0, 0.0,
    0.0, 0.0, 0.0, 1.0,
  ]);

  final _PaperGrainBuffers _buffers;
  final LinkedHashMap<_PaperGrainTier, _BakedPaperGrain> _tiles =
      LinkedHashMap<_PaperGrainTier, _BakedPaperGrain>();
  final Set<_PaperGrainTier> _pendingAsync = <_PaperGrainTier>{};

  int get length => _tiles.length;

  static ({Color warm, Color cool, Color fiber}) colorsForTier(
    _PaperGrainTier tier,
  ) {
    return switch (tier) {
      _PaperGrainTier.oled => (
        warm: const Color(0x05FFFFFF),
        cool: const Color(0x03D8D0C0),
        fiber: const Color(0x04FFFFFF),
      ),
      _PaperGrainTier.dark => (
        warm: const Color(0x08FFF6E5),
        cool: const Color(0x0A000000),
        fiber: const Color(0x06FFFFFF),
      ),
      _PaperGrainTier.light => (
        warm: const Color(0x0B8C6D46),
        cool: const Color(0x082A3442),
        fiber: const Color(0x06705C42),
      ),
    };
  }

  ui.ImageShader? obtain(_PaperGrainTier tier) {
    final existing = _tiles.remove(tier);
    if (existing != null) {
      _tiles[tier] = existing;
      return existing.shader;
    }

    final colors = colorsForTier(tier);
    final recorder = ui.PictureRecorder();
    final tileCanvas = Canvas(
      recorder,
      Rect.fromLTWH(0.0, 0.0, _tilePixels.toDouble(), _tilePixels.toDouble()),
    );
    tileCanvas.drawRawPoints(
      ui.PointMode.points,
      _buffers.warmSpecks,
      Paint()
        ..strokeWidth = 1.0
        ..strokeCap = ui.StrokeCap.round
        ..color = colors.warm,
    );
    tileCanvas.drawRawPoints(
      ui.PointMode.points,
      _buffers.coolSpecks,
      Paint()
        ..strokeWidth = 1.0
        ..strokeCap = ui.StrokeCap.round
        ..color = colors.cool,
    );
    tileCanvas.drawRawPoints(
      ui.PointMode.lines,
      _buffers.fiberLines,
      Paint()
        ..strokeWidth = 0.65
        ..style = PaintingStyle.stroke
        ..color = colors.fiber,
    );
    final picture = recorder.endRecording();

    try {
      final image = picture.toImageSync(_tilePixels, _tilePixels);
      picture.dispose();
      final entry = _createBakedTile(image);
      _put(tier, entry);
      return entry.shader;
    } catch (_) {
      if (_pendingAsync.add(tier)) {
        unawaited(
          picture
              .toImage(_tilePixels, _tilePixels)
              .then((image) {
                _pendingAsync.remove(tier);
                picture.dispose();
                _put(tier, _createBakedTile(image));
              })
              .catchError((_) {
                _pendingAsync.remove(tier);
                picture.dispose();
              }),
        );
      } else {
        picture.dispose();
      }
      return null;
    }
  }

  _BakedPaperGrain _createBakedTile(ui.Image image) {
    final shader = ui.ImageShader(
      image,
      ui.TileMode.repeated,
      ui.TileMode.repeated,
      _identityMatrix4,
      filterQuality: ui.FilterQuality.low,
    );
    return _BakedPaperGrain(image: image, shader: shader);
  }

  void _put(_PaperGrainTier tier, _BakedPaperGrain entry) {
    _tiles.remove(tier)?.dispose();
    while (_tiles.length >= _maxTiles && _tiles.isNotEmpty) {
      _tiles.remove(_tiles.keys.first)?.dispose();
    }
    _tiles[tier] = entry;
  }

  void clear() {
    for (final entry in _tiles.values) {
      entry.dispose();
    }
    _tiles.clear();
    _pendingAsync.clear();
  }
}
