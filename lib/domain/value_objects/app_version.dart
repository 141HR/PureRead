/// Fallback application version matching `pubspec.yaml` (`0.7.0+7`) used when
/// running in headless tests or before native package metadata is loaded.
const String kFallbackAppVersion = '0.7.0+7';

/// Immutable Semantic Versioning 2.0.0 representation for PureRead releases.
///
/// Precedence ([compareTo], [isNewerThan]) compares `major`, `minor`, `patch`,
/// and `preRelease` identifiers while ignoring [buildMetadata] so Android
/// split-APK ABI `versionCode` offsets never cause false update prompts.
class AppVersion implements Comparable<AppVersion> {
  final int major;
  final int minor;
  final int patch;
  final List<String> preRelease;
  final String? buildMetadata;

  const AppVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.preRelease = const <String>[],
    this.buildMetadata,
  });

  /// Attempts to parse a version string such as `'v0.7.0'`, `'0.6.0+6'`, or
  /// `'0.7.0-beta.1+12'`, returning `null` if [raw] is malformed.
  static AppVersion? tryParse(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('v') || trimmed.startsWith('V')) {
      trimmed = trimmed.substring(1).trim();
    }
    if (trimmed.isEmpty) return null;

    String versionPart = trimmed;
    String? build;
    final plusIdx = trimmed.indexOf('+');
    if (plusIdx >= 0) {
      versionPart = trimmed.substring(0, plusIdx);
      final rawBuild = trimmed.substring(plusIdx + 1).trim();
      build = rawBuild.isEmpty ? null : rawBuild;
    }

    String corePart = versionPart;
    var preSegments = const <String>[];
    final dashIdx = versionPart.indexOf('-');
    if (dashIdx >= 0) {
      corePart = versionPart.substring(0, dashIdx);
      final rawPre = versionPart.substring(dashIdx + 1);
      if (rawPre.isEmpty) return null;
      final splitPre = rawPre.split('.');
      if (splitPre.any((s) => s.isEmpty)) return null;
      preSegments = List<String>.unmodifiable(splitPre);
    }

    final coreParts = corePart.split('.');
    if (coreParts.length < 2 || coreParts.length > 3) return null;

    final parsedMajor = int.tryParse(coreParts[0]);
    final parsedMinor = int.tryParse(coreParts[1]);
    final parsedPatch = coreParts.length == 3 ? int.tryParse(coreParts[2]) : 0;
    if (parsedMajor == null ||
        parsedMinor == null ||
        parsedPatch == null ||
        parsedMajor < 0 ||
        parsedMinor < 0 ||
        parsedPatch < 0) {
      return null;
    }

    return AppVersion(
      major: parsedMajor,
      minor: parsedMinor,
      patch: parsedPatch,
      preRelease: preSegments,
      buildMetadata: build,
    );
  }

  /// Parses [raw] or throws a [FormatException] when invalid.
  factory AppVersion.parse(String raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Invalid semantic version: "$raw"');
    }
    return parsed;
  }

  bool get isPrerelease => preRelease.isNotEmpty;

  /// Canonical `major.minor.patch[-prerelease]` without leading `v` or build.
  String get canonical => isPrerelease
      ? '$major.$minor.$patch-${preRelease.join('.')}'
      : '$major.$minor.$patch';

  /// Tag form with leading `v` (e.g. `v0.6.0`).
  String get displayTag => 'v$canonical';

  /// Full display string including optional `+buildMetadata` (e.g. `v0.6.0+6`).
  String get fullDisplay => (buildMetadata != null && buildMetadata!.isNotEmpty)
      ? 'v$canonical+$buildMetadata'
      : 'v$canonical';

  bool isNewerThan(AppVersion other) => compareTo(other) > 0;

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    if (isPrerelease != other.isPrerelease) {
      return isPrerelease ? -1 : 1;
    }
    final minLen = preRelease.length < other.preRelease.length
        ? preRelease.length
        : other.preRelease.length;
    for (var i = 0; i < minLen; i++) {
      final a = preRelease[i];
      final b = other.preRelease[i];
      if (a == b) continue;
      final aInt = int.tryParse(a);
      final bInt = int.tryParse(b);
      if (aInt != null && bInt != null) {
        return aInt.compareTo(bInt);
      }
      if (aInt != null) return -1;
      if (bInt != null) return 1;
      return a.compareTo(b);
    }
    return preRelease.length.compareTo(other.preRelease.length);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! AppVersion ||
        major != other.major ||
        minor != other.minor ||
        patch != other.patch ||
        buildMetadata != other.buildMetadata ||
        preRelease.length != other.preRelease.length) {
      return false;
    }
    for (var i = 0; i < preRelease.length; i++) {
      if (preRelease[i] != other.preRelease[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    major,
    minor,
    patch,
    Object.hashAll(preRelease),
    buildMetadata,
  );

  @override
  String toString() => fullDisplay;
}
