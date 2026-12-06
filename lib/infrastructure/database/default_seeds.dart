import '../../domain/defaults/builtin_defaults.dart';
import '../../domain/entities/book_group.dart';
import '../../domain/entities/reader_theme.dart';

/// Default seed records populated when initializing a fresh database.
///
/// Delegates to [DefaultBuiltinDefaults] in the pure-Dart domain layer so
/// database initialization and application theme fallbacks share one source of
/// truth without crossing layer boundaries.
abstract final class DefaultDatabaseSeeds {
  static const String defaultGroupId = DefaultBuiltinDefaults.defaultGroupId;
  static const String defaultGroupName =
      DefaultBuiltinDefaults.defaultGroupName;

  static const String eyeCareIvoryId = DefaultBuiltinDefaults.eyeCareIvoryId;
  static const String parchmentWarmId = DefaultBuiltinDefaults.parchmentWarmId;
  static const String slateNightId = DefaultBuiltinDefaults.slateNightId;
  static const String oledPureBlackId = DefaultBuiltinDefaults.oledPureBlackId;

  /// Creates the default bookshelf group.
  static BookGroup defaultGroup(DateTime timestamp) =>
      DefaultBuiltinDefaults.defaultGroup(timestamp);

  /// Creates the 4 built-in reader themes.
  static List<ReaderTheme> builtInThemes(DateTime timestamp) =>
      DefaultBuiltinDefaults.builtInThemes(timestamp);
}
