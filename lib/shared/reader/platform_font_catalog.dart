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

/// Resolves the effective `fontFamily` for text rendering when [isWindows]
/// indicates a Windows target platform.
///
/// Explicit non-system font names in [requestedFontFamily] are preserved as-is;
/// `'system'`, empty, or `null` requests resolve to
/// [kWindowsPrimaryCjkFontFamily] on Windows and `null` on other platforms.
String? resolveFontFamilyForPlatform(
  String? requestedFontFamily, {
  required bool isWindows,
}) {
  if (requestedFontFamily != null &&
      requestedFontFamily.isNotEmpty &&
      requestedFontFamily != 'system') {
    return requestedFontFamily;
  }
  return isWindows ? kWindowsPrimaryCjkFontFamily : null;
}

/// Resolves the platform-specific `fontFamilyFallback` list for Windows vs
/// non-Windows platforms.
List<String>? resolveFontFamilyFallbackForPlatform({required bool isWindows}) {
  return isWindows ? kWindowsCjkFontFamilyFallback : null;
}

/// Maps a numeric CSS/theme font weight value (`100`..`900`) to the 0-based
/// weight bucket index (`0` = w100 .. `8` = w900) matching `FontWeight.values`.
int resolveFontWeightIndex(int fontWeightValue) {
  return switch (fontWeightValue) {
    <= 150 => 0,
    <= 250 => 1,
    <= 350 => 2,
    <= 450 => 3,
    <= 550 => 4,
    <= 650 => 5,
    <= 750 => 6,
    <= 850 => 7,
    _ => 8,
  };
}
