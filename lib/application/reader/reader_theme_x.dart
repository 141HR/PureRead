import '../../domain/domain.dart';
import '../../infrastructure/database/default_seeds.dart';

/// Convenience `copyWith` extension on [ReaderTheme] without altering the
/// frozen pure-Dart `lib/domain/` entity.
extension ReaderThemeCopyX on ReaderTheme {
  ReaderTheme copyWith({
    String? id,
    String? name,
    bool? isBuiltin,
    bool? isDark,
    int? bgColor,
    int? textColor,
    int? secondaryTextColor,
    String? bgTexturePath,
    bool clearBgTexturePath = false,
    String? fontFamily,
    String? fontPath,
    bool clearFontPath = false,
    double? fontSize,
    int? fontWeight,
    double? lineHeight,
    double? paragraphSpacing,
    double? letterSpacing,
    int? paragraphIndentChars,
    double? marginHorizontal,
    double? marginVertical,
    ColumnMode? columnMode,
    double? maxContentWidth,
    PageTurnMode? pageTurnMode,
    bool? enablePunctuationHanging,
    bool? enableCjkSpacing,
    DateTime? updatedAt,
  }) {
    return ReaderTheme(
      id: id ?? this.id,
      name: name ?? this.name,
      isBuiltin: isBuiltin ?? this.isBuiltin,
      isDark: isDark ?? this.isDark,
      bgColor: bgColor ?? this.bgColor,
      textColor: textColor ?? this.textColor,
      secondaryTextColor: secondaryTextColor ?? this.secondaryTextColor,
      bgTexturePath:
          clearBgTexturePath ? null : (bgTexturePath ?? this.bgTexturePath),
      fontFamily: fontFamily ?? this.fontFamily,
      fontPath: clearFontPath ? null : (fontPath ?? this.fontPath),
      fontSize: fontSize ?? this.fontSize,
      fontWeight: fontWeight ?? this.fontWeight,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      paragraphIndentChars: paragraphIndentChars ?? this.paragraphIndentChars,
      marginHorizontal: marginHorizontal ?? this.marginHorizontal,
      marginVertical: marginVertical ?? this.marginVertical,
      columnMode: columnMode ?? this.columnMode,
      maxContentWidth: maxContentWidth ?? this.maxContentWidth,
      pageTurnMode: pageTurnMode ?? this.pageTurnMode,
      enablePunctuationHanging:
          enablePunctuationHanging ?? this.enablePunctuationHanging,
      enableCjkSpacing: enableCjkSpacing ?? this.enableCjkSpacing,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// Default built-in reader themes used as initial/fallback presets when no
/// persistent database themes are seeded yet.
///
/// Delegates to [DefaultDatabaseSeeds.builtInThemes] so built-in theme IDs,
/// names, dark flags, and color palettes stay synchronized with database seeds.
List<ReaderTheme> buildDefaultReaderThemes({DateTime? timestamp}) {
  final now = (timestamp ?? DateTime.utc(2026, 1, 1)).toUtc();
  return DefaultDatabaseSeeds.builtInThemes(now);
}
