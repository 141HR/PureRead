import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pureread/application/reader/reader_theme_x.dart';
import 'package:pureread/domain/domain.dart';
import 'package:pureread/infrastructure/database/default_seeds.dart';

File _locateRepoFile(String relativePath) {
  var dir = Directory.current.absolute;
  while (true) {
    final candidate = File('${dir.path}${Platform.pathSeparator}$relativePath');
    if (candidate.existsSync()) {
      return candidate;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      fail('Unable to locate $relativePath from ${Directory.current.path}');
    }
    dir = parent;
  }
}

void main() {
  group('Wave 5 single-source-of-truth consistency', () {
    test('kFallbackAppVersion matches version in pubspec.yaml', () {
      final pubspecFile = _locateRepoFile('pubspec.yaml');
      final pubspecContent = pubspecFile.readAsStringSync();
      final match = RegExp(
        r'^version:\s*([^\s#]+)',
        multiLine: true,
      ).firstMatch(pubspecContent);

      expect(match, isNotNull);
      final pubspecVersion = match!.group(1)!;
      expect(kFallbackAppVersion, equals(pubspecVersion));
      expect(
        AppVersion.tryParse(kFallbackAppVersion),
        equals(AppVersion.tryParse(pubspecVersion)),
      );
    });

    test(
      'DefaultDatabaseSeeds.builtInThemes and buildDefaultReaderThemes match identically',
      () {
        final timestamp = DateTime.utc(2026, 6, 1, 12, 0);
        final seeded = DefaultDatabaseSeeds.builtInThemes(timestamp);
        final defaults = buildDefaultReaderThemes(timestamp: timestamp);

        expect(seeded, hasLength(4));
        expect(defaults, hasLength(seeded.length));
        expect(
          defaults.map((t) => t.id).toList(),
          equals(<String>[
            DefaultDatabaseSeeds.eyeCareIvoryId,
            DefaultDatabaseSeeds.parchmentWarmId,
            DefaultDatabaseSeeds.slateNightId,
            DefaultDatabaseSeeds.oledPureBlackId,
          ]),
        );

        for (var i = 0; i < seeded.length; i++) {
          expect(defaults[i].id, equals(seeded[i].id));
          expect(defaults[i].name, equals(seeded[i].name));
          expect(defaults[i].isBuiltin, equals(seeded[i].isBuiltin));
          expect(defaults[i].isBuiltin, isTrue);
          expect(defaults[i].isDark, equals(seeded[i].isDark));
          expect(defaults[i].bgColor, equals(seeded[i].bgColor));
          expect(defaults[i].textColor, equals(seeded[i].textColor));
          expect(
            defaults[i].secondaryTextColor,
            equals(seeded[i].secondaryTextColor),
          );
          expect(defaults[i], equals(seeded[i]));
        }

        expect(
          buildDefaultReaderThemes(),
          equals(DefaultDatabaseSeeds.builtInThemes(DateTime.utc(2026, 1, 1))),
        );
      },
    );

    test('windows/runner C++ sources remain pure 7-bit ASCII', () {
      final pubspecDir = _locateRepoFile('pubspec.yaml').parent;
      final runnerDir = Directory(
        '${pubspecDir.path}${Platform.pathSeparator}windows${Platform.pathSeparator}runner',
      );
      expect(runnerDir.existsSync(), isTrue);

      final cppFiles = runnerDir
          .listSync()
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.h') ||
                f.path.endsWith('.cpp') ||
                f.path.endsWith('.cc') ||
                f.path.endsWith('.rc'),
          )
          .toList();
      expect(cppFiles, isNotEmpty);

      for (final file in cppFiles) {
        final bytes = file.readAsBytesSync();
        final nonAsciiOffsets = <int>[];
        for (var i = 0; i < bytes.length; i++) {
          if (bytes[i] >= 0x80) {
            nonAsciiOffsets.add(i);
          }
        }
        expect(
          nonAsciiOffsets,
          isEmpty,
          reason: '${file.path} contains non-ASCII byte(s): $nonAsciiOffsets',
        );
      }
    });
  });
}
