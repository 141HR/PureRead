import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FontWeight;

/// Primary CJK UI and reading fallback font family on Windows.
const String kWindowsPrimaryCjkFontFamily = 'Microsoft YaHei UI';

/// Ordered Windows CJK font fallback chain preventing mixed-weight fallback to
/// Japanese UI fonts such as Yu Gothic UI.
const List<String> kWindowsCjkFontFamilyFallback = <String>[
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'DengXian',
  'SimHei',
];

/// Resolves the effective `fontFamily` for text rendering on [targetPlatform]
/// (defaulting to [defaultTargetPlatform]).
///
/// Explicit non-system font names in [requestedFontFamily] are preserved as-is;
/// `'system'`, empty, or `null` requests resolve to
/// [kWindowsPrimaryCjkFontFamily] on Windows and `null` on other platforms.
String? resolvePlatformFontFamily(
  String? requestedFontFamily, {
  TargetPlatform? targetPlatform,
}) {
  if (requestedFontFamily != null &&
      requestedFontFamily.isNotEmpty &&
      requestedFontFamily != 'system') {
    return requestedFontFamily;
  }
  final platform = targetPlatform ?? defaultTargetPlatform;
  return platform == TargetPlatform.windows
      ? kWindowsPrimaryCjkFontFamily
      : null;
}

/// Resolves the platform-specific `fontFamilyFallback` list for [targetPlatform]
/// (defaulting to [defaultTargetPlatform]).
List<String>? resolvePlatformFontFamilyFallback({
  TargetPlatform? targetPlatform,
}) {
  final platform = targetPlatform ?? defaultTargetPlatform;
  return platform == TargetPlatform.windows
      ? kWindowsCjkFontFamilyFallback
      : null;
}

/// Maps a numeric CSS/theme font weight value (`100`..`900`) to the nearest
/// Flutter [FontWeight] constant.
FontWeight resolveFontWeight(int fontWeightValue) {
  return switch (fontWeightValue) {
    <= 150 => FontWeight.w100,
    <= 250 => FontWeight.w200,
    <= 350 => FontWeight.w300,
    <= 450 => FontWeight.w400,
    <= 550 => FontWeight.w500,
    <= 650 => FontWeight.w600,
    <= 750 => FontWeight.w700,
    <= 850 => FontWeight.w800,
    _ => FontWeight.w900,
  };
}
