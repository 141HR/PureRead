import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Cross-language contract guard ensuring PureRead's 5 MethodChannel /
/// EventChannel names, invoked method names, and streamed event types stay
/// synchronized across Dart, Windows Win32 C++, and Android Kotlin.
void main() {
  late Directory repoRoot;

  const expectedChannels = <String>{
    'com.pureread.app/platform',
    'com.pureread.app/platform/volume_keys',
    'com.pureread.app/tts',
    'com.pureread.app/tts/events',
    'com.pureread.app/update',
  };

  // Volume-key paging hardware EventChannel is intentionally Android-only;
  // Windows registers only the MethodChannel (`setVolumeKeyPaging` is a no-op).
  const androidOnlyChannels = <String>{
    'com.pureread.app/platform/volume_keys',
  };

  // Platform-specific methods documented explicitly so adding a new cross-host
  // method without implementing both native hosts fails immediately.
  const androidOnlyMethods = <String, Set<String>>{
    'com.pureread.app/update': <String>{
      'installAndroidApk',
      'openUnknownSourcesSettings',
    },
  };

  const windowsOnlyMethods = <String, Set<String>>{
    'com.pureread.app/update': <String>{
      'launchWindowsUpdater',
      'revealFileInExplorer',
    },
  };

  final contracts = <_ChannelBridgeSpec>[
    const _ChannelBridgeSpec(
      channelName: 'com.pureread.app/platform',
      dartAdapterPath:
          'lib/infrastructure/platform/method_channel_platform_bridge.dart',
      windowsCppPath: 'windows/runner/flutter_window.cpp',
      androidKotlinPath:
          'android/app/src/main/kotlin/com/pureread/pureread/MainActivity.kt',
      extraChannelNames: <String>{
        'com.pureread.app/platform/volume_keys',
      },
    ),
    const _ChannelBridgeSpec(
      channelName: 'com.pureread.app/tts',
      dartAdapterPath:
          'lib/infrastructure/tts/method_channel_tts_engine.dart',
      windowsCppPath: 'windows/runner/tts_channel_handler.cpp',
      androidKotlinPath:
          'android/app/src/main/kotlin/com/pureread/pureread/TtsChannelHandler.kt',
      extraChannelNames: <String>{'com.pureread.app/tts/events'},
    ),
    const _ChannelBridgeSpec(
      channelName: 'com.pureread.app/update',
      dartAdapterPath:
          'lib/infrastructure/update/method_channel_app_update_bridge.dart',
      windowsCppPath: 'windows/runner/app_update_channel_handler.cpp',
      androidKotlinPath:
          'android/app/src/main/kotlin/com/pureread/pureread/AppUpdateChannelHandler.kt',
    ),
  ];

  group('Native channel contract consistency', () {
    setUpAll(() {
      repoRoot = _locateRepoRoot();
    });

    test('All 5 channel names match identically across Dart, C++, and Kotlin', () {
      final dartChannels = <String>{};
      final cppChannels = <String>{};
      final kotlinChannels = <String>{};

      for (final spec in contracts) {
        final dartSource = _readRepoText(repoRoot, spec.dartAdapterPath);
        final cppSource = _readRepoText(repoRoot, spec.windowsCppPath);
        final kotlinSource = _readRepoText(repoRoot, spec.androidKotlinPath);

        final expectedForSpec = <String>{
          spec.channelName,
          ...spec.extraChannelNames,
        };

        final foundDart = _extractChannelLiterals(dartSource);
        final foundCpp = _extractChannelLiterals(cppSource);
        final foundKotlin = _extractChannelLiterals(kotlinSource);

        expect(
          foundDart,
          equals(expectedForSpec),
          reason: 'Channel mismatch in ${spec.dartAdapterPath}',
        );
        expect(
          foundKotlin,
          equals(expectedForSpec),
          reason: 'Channel mismatch in ${spec.androidKotlinPath}',
        );
        expect(
          foundCpp,
          equals(expectedForSpec.difference(androidOnlyChannels)),
          reason: 'Channel mismatch in ${spec.windowsCppPath}',
        );

        dartChannels.addAll(foundDart);
        cppChannels.addAll(foundCpp);
        kotlinChannels.addAll(foundKotlin);
      }

      expect(dartChannels, equals(expectedChannels));
      expect(kotlinChannels, equals(expectedChannels));
      expect(
        cppChannels,
        equals(expectedChannels.difference(androidOnlyChannels)),
      );

      // Guard against unregistered or rogue channel names anywhere else in
      // lib/, windows/runner/, or android/.../kotlin/.
      final allDiscovered = <String>{
        ..._scanDirectoryChannelLiterals(repoRoot, 'lib', const <String>{'.dart'}),
        ..._scanDirectoryChannelLiterals(
          repoRoot,
          'windows/runner',
          const <String>{'.h', '.cpp'},
        ),
        ..._scanDirectoryChannelLiterals(
          repoRoot,
          'android/app/src/main/kotlin',
          const <String>{'.kt'},
        ),
      };
      expect(
        allDiscovered,
        equals(expectedChannels),
        reason: 'Unexpected or missing com.pureread.app/* channel literal',
      );
    });

    test(
      'All MethodChannel methods in Dart adapters match C++ and Kotlin handlers',
      () {
        for (final spec in contracts) {
          final dartSource = _stripComments(
            _readRepoText(repoRoot, spec.dartAdapterPath),
          );
          final cppSource = _stripComments(
            _readRepoText(repoRoot, spec.windowsCppPath),
          );
          final kotlinSource = _stripComments(
            _readRepoText(repoRoot, spec.androidKotlinPath),
          );

          final dartMethods = _extractDartInvokedMethods(dartSource);
          final cppMethods = _extractCppHandledMethods(cppSource);
          final kotlinMethods = _extractKotlinHandledMethods(kotlinSource);

          expect(
            dartMethods,
            isNotEmpty,
            reason: 'No invoke*Method calls found in ${spec.dartAdapterPath}',
          );

          final channelAndroidOnly =
              androidOnlyMethods[spec.channelName] ?? const <String>{};
          final channelWindowsOnly =
              windowsOnlyMethods[spec.channelName] ?? const <String>{};

          for (final method in dartMethods) {
            final handledByCpp = cppMethods.contains(method);
            final handledByKotlin = kotlinMethods.contains(method);

            expect(
              handledByCpp || handledByKotlin,
              isTrue,
              reason:
                  '[${spec.channelName}] Dart method "$method" is unhandled '
                  'in both Windows C++ and Android Kotlin.',
            );

            if (!channelAndroidOnly.contains(method)) {
              expect(
                handledByCpp,
                isTrue,
                reason:
                    '[${spec.channelName}] Dart method "$method" is missing in '
                    '${spec.windowsCppPath} (and not in _androidOnlyMethods).',
              );
            }

            if (!channelWindowsOnly.contains(method)) {
              expect(
                handledByKotlin,
                isTrue,
                reason:
                    '[${spec.channelName}] Dart method "$method" is missing in '
                    '${spec.androidKotlinPath} (and not in _windowsOnlyMethods).',
              );
            }
          }

          // Reverse check: native method branches must correspond to real Dart calls.
          final orphanedCpp = cppMethods.difference(dartMethods);
          final orphanedKotlin = kotlinMethods.difference(dartMethods);
          expect(
            orphanedCpp,
            isEmpty,
            reason:
                '[${spec.channelName}] Orphaned method handler(s) in '
                '${spec.windowsCppPath}: $orphanedCpp',
          );
          expect(
            orphanedKotlin,
            isEmpty,
            reason:
                '[${spec.channelName}] Orphaned method handler(s) in '
                '${spec.androidKotlinPath}: $orphanedKotlin',
          );
        }
      },
    );

    test('EventChannel event contracts match across Dart, C++, and Kotlin', () {
      final ttsDart = _stripComments(
        _readRepoText(
          repoRoot,
          'lib/infrastructure/tts/method_channel_tts_engine.dart',
        ),
      );
      final ttsCpp = _stripComments(
        _readRepoText(repoRoot, 'windows/runner/tts_channel_handler.cpp'),
      );
      final ttsKotlin = _stripComments(
        _readRepoText(
          repoRoot,
          'android/app/src/main/kotlin/com/pureread/pureread/TtsChannelHandler.kt',
        ),
      );

      final dartTtsEventTypes = RegExp(r"case\s+'([^']+)'\s*:")
          .allMatches(ttsDart)
          .map((m) => m.group(1)!)
          .toSet();
      expect(
        dartTtsEventTypes,
        equals(const <String>{
          'start',
          'complete',
          'error',
          'progress',
          'mediaAction',
        }),
      );

      final cppEmittedTypes = RegExp(r'EmitSpeechEvent\(\s*"([^"]+)"')
          .allMatches(ttsCpp)
          .map((m) => m.group(1)!)
          .toSet();
      expect(cppEmittedTypes, isNotEmpty);
      expect(
        dartTtsEventTypes.containsAll(cppEmittedTypes),
        isTrue,
        reason: 'Windows C++ emits unknown TTS event types: $cppEmittedTypes',
      );

      for (final expectedEvent in dartTtsEventTypes) {
        expect(
          ttsKotlin.contains('"$expectedEvent"'),
          isTrue,
          reason:
              'TtsChannelHandler.kt missing expected TTS event type '
              '"$expectedEvent"',
        );
      }

      // Volume key EventChannel contract (`up` / `down`)
      final platformDart = _stripComments(
        _readRepoText(
          repoRoot,
          'lib/infrastructure/platform/method_channel_platform_bridge.dart',
        ),
      );
      final mainActivityKt = _stripComments(
        _readRepoText(
          repoRoot,
          'android/app/src/main/kotlin/com/pureread/pureread/MainActivity.kt',
        ),
      );
      for (final dir in const <String>['up', 'down']) {
        expect(platformDart.contains("'$dir'"), isTrue);
        expect(mainActivityKt.contains('"$dir"'), isTrue);
      }
    });
  });
}

class _ChannelBridgeSpec {
  const _ChannelBridgeSpec({
    required this.channelName,
    required this.dartAdapterPath,
    required this.windowsCppPath,
    required this.androidKotlinPath,
    this.extraChannelNames = const <String>{},
  });

  final String channelName;
  final String dartAdapterPath;
  final String windowsCppPath;
  final String androidKotlinPath;
  final Set<String> extraChannelNames;
}

Directory _locateRepoRoot() {
  var dir = Directory.current.absolute;
  while (true) {
    final pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    if (pubspec.existsSync()) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      fail('Unable to locate pubspec.yaml from ${Directory.current.path}');
    }
    dir = parent;
  }
}

String _readRepoText(Directory repoRoot, String relativePosixPath) {
  final file = File(p.joinAll(<String>[repoRoot.path, ...relativePosixPath.split('/')]));
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Missing expected file $relativePosixPath',
  );
  return file.readAsStringSync();
}

Set<String> _extractChannelLiterals(String source) {
  final cleaned = _stripComments(source);
  final pattern = RegExp(r'''(['"])(com\.pureread\.app/[A-Za-z0-9_/]+)\1''');
  return pattern.allMatches(cleaned).map((m) => m.group(2)!).toSet();
}

Set<String> _scanDirectoryChannelLiterals(
  Directory repoRoot,
  String relativeDir,
  Set<String> extensions,
) {
  final dir = Directory(p.joinAll(<String>[repoRoot.path, ...relativeDir.split('/')]));
  if (!dir.existsSync()) {
    return const <String>{};
  }
  final channels = <String>{};
  for (final entity in dir.listSync(recursive: true).whereType<File>()) {
    final lower = entity.path.toLowerCase();
    if (lower.endsWith('.g.dart') || lower.endsWith('.freezed.dart')) {
      continue;
    }
    if (!extensions.any(lower.endsWith)) {
      continue;
    }
    channels.addAll(_extractChannelLiterals(entity.readAsStringSync()));
  }
  return channels;
}

Set<String> _extractDartInvokedMethods(String commentFreeDart) {
  final pattern = RegExp(
    r'''\b(?:invokeMethod|invokeListMethod|invokeMapMethod)(?:<(?:[^<>]|<[^<>]*>)*>)?\s*\(\s*(['"])([^'"]+)\1''',
  );
  return pattern.allMatches(commentFreeDart).map((m) => m.group(2)!).toSet();
}

Set<String> _extractCppHandledMethods(String commentFreeCpp) {
  final pattern = RegExp(r'\bmethod\s*==\s*"([^"]+)"');
  return pattern.allMatches(commentFreeCpp).map((m) => m.group(1)!).toSet();
}

Set<String> _extractKotlinHandledMethods(String commentFreeKotlin) {
  final whenHeader = RegExp(r'\bwhen\s*\(\s*call\.method\s*\)\s*\{');
  final match = whenHeader.firstMatch(commentFreeKotlin);
  if (match == null) {
    return const <String>{};
  }

  final blockStart = match.end;
  var depth = 1;
  var i = blockStart;
  while (i < commentFreeKotlin.length && depth > 0) {
    final code = commentFreeKotlin.codeUnitAt(i);
    if (code == 0x22) {
      i = _skipDoubleQuotedString(commentFreeKotlin, i);
      continue;
    }
    if (code == 0x7B) {
      depth++;
    } else if (code == 0x7D) {
      depth--;
    }
    i++;
  }

  final whenBody = commentFreeKotlin.substring(blockStart, i - 1);
  final methods = <String>{};

  // Parse branch labels (`localDepth == 0` and before `->`) inside `when (call.method) { ... }`.
  var localDepth = 0;
  var seenArrow = false;
  var j = 0;
  while (j < whenBody.length) {
    final code = whenBody.codeUnitAt(j);
    if (code == 0x22) {
      final next = _skipDoubleQuotedString(whenBody, j);
      if (localDepth == 0 && !seenArrow) {
        final raw = whenBody.substring(j + 1, next - 1);
        if (raw.isNotEmpty) {
          methods.add(raw);
        }
      }
      j = next;
      continue;
    }
    if (localDepth == 0 &&
        code == 0x2D &&
        j + 1 < whenBody.length &&
        whenBody.codeUnitAt(j + 1) == 0x3E) {
      seenArrow = true;
      j += 2;
      continue;
    }
    if (localDepth == 0 && (code == 0x0A || code == 0x3B)) {
      seenArrow = false;
    }
    if (code == 0x7B || code == 0x28) {
      localDepth++;
    } else if (code == 0x7D || code == 0x29) {
      if (localDepth > 0) {
        localDepth--;
      }
    }
    j++;
  }

  return methods;
}

int _skipDoubleQuotedString(String source, int start) {
  var i = start + 1;
  while (i < source.length) {
    final code = source.codeUnitAt(i);
    if (code == 0x5C) {
      i += 2;
      continue;
    }
    if (code == 0x22) {
      return i + 1;
    }
    i++;
  }
  return i;
}

/// Strips `// ...` and `/* ... */` comments while preserving string literals.
String _stripComments(String source) {
  final out = StringBuffer();
  var i = 0;
  final length = source.length;

  while (i < length) {
    final c = source.codeUnitAt(i);

    if (c == 0x22 || c == 0x27) {
      final quote = c;
      out.writeCharCode(c);
      i++;
      while (i < length) {
        final cur = source.codeUnitAt(i);
        out.writeCharCode(cur);
        if (cur == 0x5C && i + 1 < length) {
          out.writeCharCode(source.codeUnitAt(i + 1));
          i += 2;
          continue;
        }
        i++;
        if (cur == quote) {
          break;
        }
      }
      continue;
    }

    if (c == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < length && source.codeUnitAt(i) != 0x0A) {
        i++;
      }
      continue;
    }

    if (c == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2A) {
      i += 2;
      while (i < length) {
        final cur = source.codeUnitAt(i);
        if (cur == 0x2A &&
            i + 1 < length &&
            source.codeUnitAt(i + 1) == 0x2F) {
          i += 2;
          break;
        }
        if (cur == 0x0A) {
          out.writeCharCode(cur);
        }
        i++;
      }
      continue;
    }

    out.writeCharCode(c);
    i++;
  }

  return out.toString();
}
