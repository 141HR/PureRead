import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FontWeight;

import '../../shared/reader/platform_font_catalog.dart';

export '../../shared/reader/platform_font_catalog.dart';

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
  final platform = targetPlatform ?? defaultTargetPlatform;
  return resolveFontFamilyForPlatform(
    requestedFontFamily,
    isWindows: platform == TargetPlatform.windows,
  );
}

/// Resolves the platform-specific `fontFamilyFallback` list for [targetPlatform]
/// (defaulting to [defaultTargetPlatform]).
List<String>? resolvePlatformFontFamilyFallback({
  TargetPlatform? targetPlatform,
}) {
  final platform = targetPlatform ?? defaultTargetPlatform;
  return resolveFontFamilyFallbackForPlatform(
    isWindows: platform == TargetPlatform.windows,
  );
}

/// Maps a numeric CSS/theme font weight value (`100`..`900`) to the nearest
/// Flutter [FontWeight] constant.
FontWeight resolveFontWeight(int fontWeightValue) =>
    FontWeight.values[resolveFontWeightIndex(fontWeightValue)];
