import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Architecture-as-Code fitness gates enforcing PureRead's 7-layer DAG:
/// `shared` <- `domain` <- {`engine`, `application`, `infrastructure`}
///          <- `presentation` <- `app` (composition root).
void main() {
  late Directory repoRoot;
  late String packageName;
  late List<_DartSourceFile> libFiles;

  group('Architecture fitness gates', () {
    setUpAll(() {
      repoRoot = _locateRepoRoot();
      packageName = _readPackageName(repoRoot);
      libFiles = _collectHandwrittenLibFiles(repoRoot);
    });

    test('1. Strict layer dependency allowlist matrix', () {
      final violations = <String>[];

      for (final file in libFiles) {
        final sourceLayer = _layerOf(file.canonicalPath);
        if (sourceLayer == null) {
          violations.add(
            '[unknown-layer] ${file.canonicalPath}: file must live under '
            'lib/{${_knownLayers.join('|')}} or lib/main.dart',
          );
          continue;
        }

        final allowedLayers = _allowedInternalLayers[sourceLayer]!;
        for (final directive in file.directives) {
          final target = _resolveUri(
            sourceFile: file.canonicalPath,
            rawUri: directive.uri,
            packageName: packageName,
          );

          switch (target.kind) {
            case _UriTargetKind.internalLib:
              final targetPath = target.resolvedPath!;
              final targetLayer = _layerOf(targetPath);
              if (targetLayer == null) {
                violations.add(
                  '[$sourceLayer -> unknown-layer] '
                  '${file.canonicalPath}:${directive.line} -> '
                  '${directive.uri} ($targetPath)',
                );
              } else if (!allowedLayers.contains(targetLayer)) {
                violations.add(
                  '[$sourceLayer -> $targetLayer] '
                  '${file.canonicalPath}:${directive.line} -> '
                  '${directive.uri} ($targetPath)',
                );
              }
            case _UriTargetKind.invalidEscape:
              violations.add(
                '[invalid-relative-import] '
                '${file.canonicalPath}:${directive.line} -> ${directive.uri}',
              );
            case _UriTargetKind.dartSdk:
              final reason = _checkDartSdkRule(
                sourceLayer: sourceLayer,
                sourcePath: file.canonicalPath,
                dartUri: directive.uri,
              );
              if (reason != null) {
                violations.add(
                  '[$reason] ${file.canonicalPath}:${directive.line} -> '
                  '${directive.uri}',
                );
              }
            case _UriTargetKind.externalPackage:
              final reason = _checkExternalPackageRule(
                sourceLayer: sourceLayer,
                sourcePath: file.canonicalPath,
                externalPkg: target.externalPackage!,
                fullUri: directive.uri,
              );
              if (reason != null) {
                violations.add(
                  '[$reason] ${file.canonicalPath}:${directive.line} -> '
                  '${directive.uri}',
                );
              }
          }
        }
      }

      if (violations.isNotEmpty) {
        violations.sort();
        fail(
          'Found ${violations.length} layer dependency violation(s):\n'
          '${violations.map((v) => '  - $v').join('\n')}',
        );
      }
    });

    test('2. Zero cyclic dependencies across lib/ (Tarjan SCC)', () {
      final knownFiles = libFiles.map((f) => f.canonicalPath).toSet();
      final adjacency = <String, List<String>>{};
      final unresolvedEdges = <String>[];
      final selfEdges = <String>[];

      for (final file in libFiles) {
        final targets = <String>{};
        for (final directive in file.directives) {
          final target = _resolveUri(
            sourceFile: file.canonicalPath,
            rawUri: directive.uri,
            packageName: packageName,
          );
          if (target.kind != _UriTargetKind.internalLib) {
            continue;
          }
          final targetPath = target.resolvedPath!;
          if (!knownFiles.contains(targetPath)) {
            unresolvedEdges.add(
              '${file.canonicalPath}:${directive.line} -> '
              '${directive.uri} (resolved: $targetPath)',
            );
            continue;
          }
          if (targetPath == file.canonicalPath) {
            selfEdges.add(
              '${file.canonicalPath}:${directive.line} -> ${directive.uri}',
            );
            continue;
          }
          targets.add(targetPath);
        }
        final sortedTargets = targets.toList()..sort();
        adjacency[file.canonicalPath] = sortedTargets;
      }

      final cyclicSccs = _findCyclicSccs(adjacency);
      if (unresolvedEdges.isNotEmpty ||
          selfEdges.isNotEmpty ||
          cyclicSccs.isNotEmpty) {
        final buffer = StringBuffer();
        if (unresolvedEdges.isNotEmpty) {
          buffer.writeln(
            'Unresolved internal imports (${unresolvedEdges.length}):',
          );
          for (final edge in unresolvedEdges) {
            buffer.writeln('  - $edge');
          }
        }
        if (selfEdges.isNotEmpty) {
          buffer.writeln('Self-imports (${selfEdges.length}):');
          for (final edge in selfEdges) {
            buffer.writeln('  - $edge');
          }
        }
        if (cyclicSccs.isNotEmpty) {
          buffer.writeln(
            'Cyclic strongly connected components (${cyclicSccs.length}):',
          );
          for (var i = 0; i < cyclicSccs.length; i++) {
            final scc = cyclicSccs[i];
            final trace = _extractCycleTrace(scc, adjacency);
            buffer.writeln(
              '  SCC #${i + 1} (${scc.length} files): '
              '${trace.join(' -> ')}',
            );
            buffer.writeln('    Members: ${scc.join(', ')}');
          }
        }
        fail(buffer.toString().trimRight());
      }
    });

    test('3. File-size ratchet (650-line default, shrink-only legacy ceiling)', () {
      final violations = <String>[];

      for (final file in libFiles) {
        final maxAllowed =
            _legacyMaxLines[file.canonicalPath] ?? _defaultMaxLines;
        if (file.lineCount > maxAllowed) {
          final kind = _legacyMaxLines.containsKey(file.canonicalPath)
              ? 'legacy ceiling'
              : 'new-file limit';
          violations.add(
            '${file.canonicalPath}: ${file.lineCount} lines > '
            '$maxAllowed ($kind, +${file.lineCount - maxAllowed})',
          );
        }
      }

      if (violations.isNotEmpty) {
        violations.sort();
        fail(
          'Found ${violations.length} file-size ratchet violation(s):\n'
          '${violations.map((v) => '  - $v').join('\n')}',
        );
      }
    });

    test('4. Windows C++ sources under windows/runner/ are pure 7-bit ASCII', () {
      final runnerDir = Directory(
        p.join(repoRoot.path, 'windows', 'runner'),
      );
      expect(
        runnerDir.existsSync(),
        isTrue,
        reason: 'Expected windows/runner directory at ${runnerDir.path}',
      );

      final cppFiles = runnerDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) {
            final lower = f.path.toLowerCase();
            return lower.endsWith('.h') || lower.endsWith('.cpp');
          })
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      expect(
        cppFiles,
        isNotEmpty,
        reason: 'Expected .h/.cpp files under windows/runner/',
      );

      final failures = <String>[];
      for (final file in cppFiles) {
        final relPath = _toPosixRelative(repoRoot.path, file.path);
        final bytes = file.readAsBytesSync();
        var line = 1;
        var column = 1;
        for (var i = 0; i < bytes.length; i++) {
          final byte = bytes[i];
          if (byte >= 0x80) {
            final hex = byte.toRadixString(16).padLeft(2, '0').toUpperCase();
            failures.add(
              '$relPath:$line:$column non-ASCII byte 0x$hex (offset $i)',
            );
          }
          if (byte == 0x0A) {
            line++;
            column = 1;
          } else {
            column++;
          }
        }
      }

      if (failures.isNotEmpty) {
        const maxDisplay = 30;
        final shown = failures.take(maxDisplay).map((f) => '  - $f').join('\n');
        final extra = failures.length > maxDisplay
            ? '\n  ... and ${failures.length - maxDisplay} more'
            : '';
        fail(
          'Found ${failures.length} non-ASCII byte(s) in windows/runner/:\n'
          '$shown$extra',
        );
      }
    });
  });
}

const int _defaultMaxLines = 650;

/// Shrink-only line-count ceiling for existing legacy files > 650 lines (plus
/// a tight +20 tolerance ONLY on files that Wave 1 composition-root / port
/// extraction may touch before Waves 3-4 decompose them).
const Map<String, int> _legacyMaxLines = <String, int>{
  'lib/engine/source_engine/parsing/legado_selector_engine.dart': 2949,
  'lib/engine/source_engine/local_epub/epub_container_parser.dart': 2263,
  // +20 Wave 1 port-wiring headroom ONLY on legacy files touched by Wave 1
  // port extraction before Waves 3-4 decompose them.
  'lib/application/reader/reader_session_controller.dart': 2019,
  'lib/engine/source_engine/legado_compat/legado_js_async_rewriter.dart': 1980,
  'lib/engine/source_engine/legado_compat/legado_rule_evaluator_pipeline.dart':
      1961,
  'lib/engine/source_engine/legado_compat/legado_compat_provider.dart': 1965,
  'lib/infrastructure/js/js_crypto_helpers.dart': 1730,
  'lib/engine/source_engine/parsing/legado_jsoup_bridge.dart': 1574,
  'lib/presentation/reader/reader_page_painter.dart': 1304,
  'lib/engine/source_engine/parsing/jsoup_css_selector.dart': 1298,
  'lib/presentation/reader/simulation_page_curl.dart': 1273,
  'lib/presentation/reader/reader_page.dart': 1252,
  'lib/infrastructure/network/source_http_client.dart': 1237,
  'lib/infrastructure/js/qjs_sandbox_runtime.dart': 1214,
  'lib/engine/source_engine/legado_compat/legado_rule_evaluator_js_runtime.dart':
      1179,
  'lib/engine/source_engine/legado_compat/legado_source.dart': 1160,
  'lib/engine/reader_engine/paginator_impl.dart': 1163,
  'lib/application/reader/tts_controller.dart': 1132,
  'lib/application/bookshelf/bookshelf_controller.dart': 970,
  'lib/engine/source_engine/local_txt/txt_chapter_scanner.dart': 947,
  'lib/engine/source_engine/legado_compat/legado_rule_evaluator_url.dart': 930,
  'lib/engine/source_engine/local_epub/epub_isolate_worker.dart': 899,
  'lib/infrastructure/database/backup_archive_codec.dart': 885,
  'lib/presentation/reader/reader_page_turn_view.dart': 880,
  'lib/engine/source_engine/js_plugin/js_plugin_provider.dart': 893,
  'lib/application/update/app_update_controller.dart': 879,
  'lib/application/reader/chapter_preload_scheduler.dart': 808,
  'lib/application/source_lab/sources_controller.dart': 780,
  'lib/infrastructure/update/windows_update_installer.dart': 797,
  'lib/application/reader/in_book_search_service.dart': 794,
  'lib/engine/source_engine/local_epub/local_epub_provider.dart': 735,
  'lib/application/explore/explore_controller.dart': 697,
  'lib/application/core_providers.dart': 699,
  'lib/infrastructure/update/multi_source_update_client.dart': 672,
  'lib/engine/source_engine/local_epub/epub_xhtml_extractor.dart': 666,
  'lib/engine/source_engine/source_registry.dart': 665,
  'lib/app/providers.dart': 660,
};

const Set<String> _knownLayers = <String>{
  'shared',
  'domain',
  'engine',
  'application',
  'infrastructure',
  'presentation',
  'app',
};

const Map<String, Set<String>> _allowedInternalLayers = <String, Set<String>>{
  'shared': <String>{'shared'},
  'domain': <String>{'shared', 'domain'},
  'engine': <String>{'shared', 'domain', 'engine'},
  'application': <String>{'shared', 'domain', 'application'},
  'infrastructure': <String>{'shared', 'domain', 'infrastructure'},
  'presentation': <String>{'shared', 'domain', 'application', 'presentation'},
  'app': <String>{
    'shared',
    'domain',
    'engine',
    'application',
    'infrastructure',
    'presentation',
    'app',
  },
};

const Set<String> _readerEngineAllowedFlutterLibraries = <String>{
  'package:flutter/foundation.dart',
  'package:flutter/painting.dart',
};

const Set<String> _applicationForbiddenFlutterLibraries = <String>{
  'package:flutter/material.dart',
  'package:flutter/widgets.dart',
  'package:flutter/cupertino.dart',
  'package:flutter/services.dart',
};

const Set<String> _infrastructureForbiddenFlutterLibraries = <String>{
  'package:flutter/material.dart',
  'package:flutter/widgets.dart',
  'package:flutter/cupertino.dart',
};

const Set<String> _forbiddenInfraAndDiPackages = <String>{
  'drift',
  'dio',
  'dio_cookie_manager',
  'cookie_jar',
  'qjs',
};

const Set<String> _engineForbiddenPackages = <String>{
  'flutter',
  'flutter_riverpod',
  'riverpod',
  'go_router',
  'drift',
  'dio',
  'dio_cookie_manager',
  'cookie_jar',
  'qjs',
};

String? _checkDartSdkRule({
  required String sourceLayer,
  required String sourcePath,
  required String dartUri,
}) {
  if (sourceLayer == 'shared' && dartUri == 'dart:ui') {
    return 'shared -> dart:ui';
  }
  if (sourceLayer == 'domain' &&
      (dartUri == 'dart:io' || dartUri == 'dart:ui')) {
    return 'domain -> $dartUri';
  }
  if (sourceLayer == 'engine' &&
      sourcePath.startsWith('lib/engine/source_engine/') &&
      dartUri == 'dart:ui') {
    return 'engine/source_engine -> dart:ui';
  }
  return null;
}

String? _checkExternalPackageRule({
  required String sourceLayer,
  required String sourcePath,
  required String externalPkg,
  required String fullUri,
}) {
  switch (sourceLayer) {
    case 'shared':
      return 'shared -> package:$externalPkg';
    case 'domain':
      return 'domain -> package:$externalPkg';
    case 'engine':
      if (sourcePath.startsWith('lib/engine/source_engine/')) {
        if (_engineForbiddenPackages.contains(externalPkg)) {
          return 'engine/source_engine -> package:$externalPkg';
        }
      } else if (sourcePath.startsWith('lib/engine/reader_engine/')) {
        if (externalPkg == 'flutter') {
          if (!_readerEngineAllowedFlutterLibraries.contains(fullUri)) {
            return 'engine/reader_engine -> $fullUri';
          }
        } else if (_engineForbiddenPackages.contains(externalPkg)) {
          return 'engine/reader_engine -> package:$externalPkg';
        }
      } else {
        if (externalPkg == 'flutter' &&
            !_readerEngineAllowedFlutterLibraries.contains(fullUri)) {
          return 'engine -> $fullUri';
        }
        if (externalPkg != 'flutter' &&
            _engineForbiddenPackages.contains(externalPkg)) {
          return 'engine -> package:$externalPkg';
        }
      }
      return null;
    case 'application':
      if (_forbiddenInfraAndDiPackages.contains(externalPkg)) {
        return 'application -> package:$externalPkg';
      }
      if (_applicationForbiddenFlutterLibraries.contains(fullUri)) {
        return 'application -> $fullUri';
      }
      return null;
    case 'infrastructure':
      if (_infrastructureForbiddenFlutterLibraries.contains(fullUri)) {
        return 'infrastructure -> $fullUri';
      }
      return null;
    case 'presentation':
      if (_forbiddenInfraAndDiPackages.contains(externalPkg)) {
        return 'presentation -> package:$externalPkg';
      }
      return null;
    case 'app':
      return null;
    default:
      return null;
  }
}

String? _layerOf(String canonicalPath) {
  if (canonicalPath == 'lib/main.dart') {
    return 'app';
  }
  final segments = canonicalPath.split('/');
  if (segments.length < 3 || segments[0] != 'lib') {
    return null;
  }
  final layer = segments[1];
  return _knownLayers.contains(layer) ? layer : null;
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

String _readPackageName(Directory repoRoot) {
  final content = File(p.join(repoRoot.path, 'pubspec.yaml')).readAsStringSync();
  final match = RegExp(
    r'^name:\s*([^\s#]+)',
    multiLine: true,
  ).firstMatch(content);
  if (match == null) {
    fail('Unable to parse package name from pubspec.yaml');
  }
  return match.group(1)!;
}

List<_DartSourceFile> _collectHandwrittenLibFiles(Directory repoRoot) {
  final libDir = Directory(p.join(repoRoot.path, 'lib'));
  expect(libDir.existsSync(), isTrue, reason: 'lib/ directory must exist');

  final files = libDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) {
        final lower = f.path.toLowerCase();
        return lower.endsWith('.dart') &&
            !lower.endsWith('.g.dart') &&
            !lower.endsWith('.freezed.dart');
      })
      .toList();

  final parsed = <_DartSourceFile>[];
  for (final file in files) {
    final canonicalPath = _toPosixRelative(repoRoot.path, file.path);
    final lines = file.readAsLinesSync();
    final content = file.readAsStringSync();
    final directives = _parseDirectives(content);
    parsed.add(
      _DartSourceFile(
        canonicalPath: canonicalPath,
        lineCount: lines.length,
        directives: directives,
      ),
    );
  }

  parsed.sort((a, b) => a.canonicalPath.compareTo(b.canonicalPath));
  return parsed;
}

String _toPosixRelative(String rootPath, String targetPath) {
  return p.relative(targetPath, from: rootPath).replaceAll('\\', '/');
}

enum _UriTargetKind { dartSdk, externalPackage, internalLib, invalidEscape }

class _ResolvedUriTarget {
  const _ResolvedUriTarget({
    required this.kind,
    this.resolvedPath,
    this.externalPackage,
  });

  final _UriTargetKind kind;
  final String? resolvedPath;
  final String? externalPackage;
}

_ResolvedUriTarget _resolveUri({
  required String sourceFile,
  required String rawUri,
  required String packageName,
}) {
  final uri = rawUri.trim();
  if (uri.startsWith('dart:')) {
    return const _ResolvedUriTarget(kind: _UriTargetKind.dartSdk);
  }

  if (uri.startsWith('package:')) {
    final withoutScheme = uri.substring('package:'.length);
    final slashIdx = withoutScheme.indexOf('/');
    final pkg = slashIdx >= 0
        ? withoutScheme.substring(0, slashIdx)
        : withoutScheme;
    if (pkg == packageName && slashIdx >= 0) {
      final subPath = withoutScheme.substring(slashIdx + 1);
      final normalized = _normalizeLibPath('lib/$subPath');
      if (normalized == null) {
        return const _ResolvedUriTarget(kind: _UriTargetKind.invalidEscape);
      }
      return _ResolvedUriTarget(
        kind: _UriTargetKind.internalLib,
        resolvedPath: normalized,
      );
    }
    return _ResolvedUriTarget(
      kind: _UriTargetKind.externalPackage,
      externalPackage: pkg,
    );
  }

  final sourceDir = p.posix.dirname(sourceFile);
  final joined = sourceDir == '.' ? uri : '$sourceDir/$uri';
  final normalized = _normalizeLibPath(joined);
  if (normalized == null) {
    return const _ResolvedUriTarget(kind: _UriTargetKind.invalidEscape);
  }
  return _ResolvedUriTarget(
    kind: _UriTargetKind.internalLib,
    resolvedPath: normalized,
  );
}

String? _normalizeLibPath(String rawPath) {
  final stack = <String>[];
  for (final segment in rawPath.replaceAll('\\', '/').split('/')) {
    if (segment.isEmpty || segment == '.') {
      continue;
    }
    if (segment == '..') {
      if (stack.isEmpty) {
        return null;
      }
      stack.removeLast();
    } else {
      stack.add(segment);
    }
  }
  if (stack.isEmpty || stack.first != 'lib') {
    return null;
  }
  return stack.join('/');
}

class _DartSourceFile {
  const _DartSourceFile({
    required this.canonicalPath,
    required this.lineCount,
    required this.directives,
  });

  final String canonicalPath;
  final int lineCount;
  final List<_DartDirective> directives;
}

class _DartDirective {
  const _DartDirective({required this.uri, required this.line});

  final String uri;
  final int line;
}

enum _TokenKind { identifier, string, symbol }

class _Token {
  const _Token({
    required this.kind,
    required this.lexeme,
    required this.line,
  });

  final _TokenKind kind;
  final String lexeme;
  final int line;
}

/// Scans only the top-of-file Dart directive prologue (`library`, `import`,
/// `export`, `part`, and metadata annotations) while skipping comments and
/// nested block comments so comments/string literals in code cannot trigger
/// false directive matches.
List<_DartDirective> _parseDirectives(String source) {
  final tokens = _tokenizePrologue(source);
  final directives = <_DartDirective>[];
  var index = 0;

  while (index < tokens.length) {
    final token = tokens[index];

    if (token.kind == _TokenKind.symbol && token.lexeme == '@') {
      index = _skipAnnotation(tokens, index);
      continue;
    }

    if (token.kind != _TokenKind.identifier) {
      break;
    }

    if (token.lexeme == 'library' || token.lexeme == 'part') {
      index = _skipUntilSemicolon(tokens, index + 1);
      continue;
    }

    if (token.lexeme == 'import' || token.lexeme == 'export') {
      final directiveLine = token.line;
      index++;
      if (index < tokens.length && tokens[index].kind == _TokenKind.string) {
        directives.add(
          _DartDirective(uri: tokens[index].lexeme, line: directiveLine),
        );
        index++;
      }
      while (index < tokens.length) {
        final cur = tokens[index];
        if (cur.kind == _TokenKind.symbol && cur.lexeme == ';') {
          index++;
          break;
        }
        // Conditional imports/exports: `if (dart.library.io) 'uri.dart'`
        if (cur.kind == _TokenKind.identifier && cur.lexeme == 'if') {
          index++;
          if (index < tokens.length &&
              tokens[index].kind == _TokenKind.symbol &&
              tokens[index].lexeme == '(') {
            index = _skipBalancedParens(tokens, index);
          }
          if (index < tokens.length &&
              tokens[index].kind == _TokenKind.string) {
            directives.add(
              _DartDirective(
                uri: tokens[index].lexeme,
                line: tokens[index].line,
              ),
            );
            index++;
            continue;
          }
        }
        index++;
      }
      continue;
    }

    // Reached the first non-directive declaration token.
    break;
  }

  return directives;
}

int _skipAnnotation(List<_Token> tokens, int start) {
  var i = start + 1;
  if (i < tokens.length && tokens[i].kind == _TokenKind.identifier) {
    i++;
  }
  while (i + 1 < tokens.length &&
      tokens[i].kind == _TokenKind.symbol &&
      tokens[i].lexeme == '.' &&
      tokens[i + 1].kind == _TokenKind.identifier) {
    i += 2;
  }
  if (i < tokens.length &&
      tokens[i].kind == _TokenKind.symbol &&
      tokens[i].lexeme == '(') {
    i = _skipBalancedParens(tokens, i);
  }
  return i;
}

int _skipBalancedParens(List<_Token> tokens, int start) {
  var depth = 0;
  var i = start;
  while (i < tokens.length) {
    final t = tokens[i];
    if (t.kind == _TokenKind.symbol) {
      if (t.lexeme == '(') {
        depth++;
      } else if (t.lexeme == ')') {
        depth--;
        if (depth <= 0) {
          return i + 1;
        }
      }
    }
    i++;
  }
  return i;
}

int _skipUntilSemicolon(List<_Token> tokens, int start) {
  var i = start;
  while (i < tokens.length) {
    if (tokens[i].kind == _TokenKind.symbol && tokens[i].lexeme == ';') {
      return i + 1;
    }
    i++;
  }
  return i;
}

List<_Token> _tokenizePrologue(String source) {
  final tokens = <_Token>[];
  final length = source.length;
  var i = 0;
  var line = 1;

  if (length > 0 && source.codeUnitAt(0) == 0xFEFF) {
    i = 1;
  }

  const prologueKeywords = <String>{
    'library',
    'import',
    'export',
    'part',
    'of',
    'as',
    'show',
    'hide',
    'deferred',
    'if',
  };

  var inStatementBody = false;
  var annotationParenDepth = 0;
  var inAnnotationHeader = false;

  while (i < length) {
    final unit = source.codeUnitAt(i);

    // Whitespace
    if (unit == 0x20 || unit == 0x09 || unit == 0x0D) {
      i++;
      continue;
    }
    if (unit == 0x0A) {
      line++;
      i++;
      continue;
    }

    // Line comment // ...
    if (unit == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < length && source.codeUnitAt(i) != 0x0A) {
        i++;
      }
      continue;
    }

    // Block comment /* ... */ (supports nesting)
    if (unit == 0x2F && i + 1 < length && source.codeUnitAt(i + 1) == 0x2A) {
      i += 2;
      var depth = 1;
      while (i < length && depth > 0) {
        final c = source.codeUnitAt(i);
        if (c == 0x0A) {
          line++;
          i++;
        } else if (c == 0x2F &&
            i + 1 < length &&
            source.codeUnitAt(i + 1) == 0x2A) {
          depth++;
          i += 2;
        } else if (c == 0x2A &&
            i + 1 < length &&
            source.codeUnitAt(i + 1) == 0x2F) {
          depth--;
          i += 2;
        } else {
          i++;
        }
      }
      continue;
    }

    // Raw string literal r'...' / r"..." / r'''...''' / r"""..."""
    if (unit == 0x72 &&
        i + 1 < length &&
        (source.codeUnitAt(i + 1) == 0x27 || source.codeUnitAt(i + 1) == 0x22)) {
      final result = _readStringLiteral(source, i + 1, line, isRaw: true);
      tokens.add(_Token(kind: _TokenKind.string, lexeme: result.value, line: line));
      i = result.nextIndex;
      line = result.nextLine;
      continue;
    }

    // String literal '...' / "..." / '''...''' / """..."""
    if (unit == 0x27 || unit == 0x22) {
      final result = _readStringLiteral(source, i, line, isRaw: false);
      tokens.add(_Token(kind: _TokenKind.string, lexeme: result.value, line: line));
      i = result.nextIndex;
      line = result.nextLine;
      continue;
    }

    // Identifier / keyword
    if (_isIdentifierStart(unit)) {
      final start = i;
      final tokenLine = line;
      i++;
      while (i < length && _isIdentifierPart(source.codeUnitAt(i))) {
        i++;
      }
      final ident = source.substring(start, i);
      tokens.add(_Token(kind: _TokenKind.identifier, lexeme: ident, line: tokenLine));
      if (annotationParenDepth > 0) {
        continue;
      }
      if (inAnnotationHeader) {
        // Stay inside `@prefix.Annotation` chains; only identifiers after
        // `@` or `.` belong to the annotation name.
        final prev = tokens.length >= 2 ? tokens[tokens.length - 2].lexeme : '';
        if (prev == '@' || prev == '.') {
          continue;
        }
        inAnnotationHeader = false;
      }
      if (!inStatementBody && !prologueKeywords.contains(ident)) {
        // Reached first declaration outside directives/annotations; stop early
        // so large source files don't get tokenized past their header.
        break;
      }
      inStatementBody = true;
      continue;
    }

    final sym = String.fromCharCode(unit);
    tokens.add(_Token(kind: _TokenKind.symbol, lexeme: sym, line: line));
    if (annotationParenDepth > 0) {
      if (sym == '(') {
        annotationParenDepth++;
      } else if (sym == ')') {
        annotationParenDepth--;
        if (annotationParenDepth == 0) {
          inAnnotationHeader = false;
          inStatementBody = false;
        }
      }
    } else if (inAnnotationHeader) {
      if (sym == '(') {
        annotationParenDepth = 1;
      } else if (sym != '.') {
        inAnnotationHeader = false;
        inStatementBody = sym != ';';
      }
    } else if (sym == '@') {
      inAnnotationHeader = true;
    } else if (sym == ';') {
      inStatementBody = false;
    } else {
      inStatementBody = true;
    }
    i++;
  }

  return tokens;
}

({String value, int nextIndex, int nextLine}) _readStringLiteral(
  String source,
  int quoteStart,
  int startLine, {
  required bool isRaw,
}) {
  final quoteUnit = source.codeUnitAt(quoteStart);
  final length = source.length;
  final isTriple =
      quoteStart + 2 < length &&
      source.codeUnitAt(quoteStart + 1) == quoteUnit &&
      source.codeUnitAt(quoteStart + 2) == quoteUnit;

  var i = quoteStart + (isTriple ? 3 : 1);
  var line = startLine;
  final buf = StringBuffer();

  while (i < length) {
    final c = source.codeUnitAt(i);
    if (c == 0x0A) {
      line++;
    }
    if (!isRaw && c == 0x5C && i + 1 < length) {
      final next = source.codeUnitAt(i + 1);
      if (next == 0x0A) {
        line++;
      }
      buf.writeCharCode(next);
      i += 2;
      continue;
    }
    if (isTriple) {
      if (c == quoteUnit &&
          i + 2 < length &&
          source.codeUnitAt(i + 1) == quoteUnit &&
          source.codeUnitAt(i + 2) == quoteUnit) {
        return (value: buf.toString(), nextIndex: i + 3, nextLine: line);
      }
    } else if (c == quoteUnit) {
      return (value: buf.toString(), nextIndex: i + 1, nextLine: line);
    }
    buf.writeCharCode(c);
    i++;
  }
  return (value: buf.toString(), nextIndex: i, nextLine: line);
}

bool _isIdentifierStart(int unit) {
  return (unit >= 0x41 && unit <= 0x5A) || // A-Z
      (unit >= 0x61 && unit <= 0x7A) || // a-z
      unit == 0x5F || // _
      unit == 0x24; // $
}

bool _isIdentifierPart(int unit) {
  return _isIdentifierStart(unit) || (unit >= 0x30 && unit <= 0x39);
}

List<List<String>> _findCyclicSccs(Map<String, List<String>> adjacency) {
  var nextIndex = 0;
  final indices = <String, int>{};
  final lowLink = <String, int>{};
  final onStack = <String>{};
  final stack = <String>[];
  final cyclicSccs = <List<String>>[];

  void strongConnect(String v) {
    indices[v] = nextIndex;
    lowLink[v] = nextIndex;
    nextIndex++;
    stack.add(v);
    onStack.add(v);

    final neighbors = adjacency[v] ?? const <String>[];
    for (final w in neighbors) {
      if (!indices.containsKey(w)) {
        strongConnect(w);
        final wLow = lowLink[w]!;
        if (wLow < lowLink[v]!) {
          lowLink[v] = wLow;
        }
      } else if (onStack.contains(w)) {
        final wIndex = indices[w]!;
        if (wIndex < lowLink[v]!) {
          lowLink[v] = wIndex;
        }
      }
    }

    if (lowLink[v] == indices[v]) {
      final component = <String>[];
      while (true) {
        final w = stack.removeLast();
        onStack.remove(w);
        component.add(w);
        if (w == v) {
          break;
        }
      }
      if (component.length > 1) {
        component.sort();
        cyclicSccs.add(component);
      }
    }
  }

  final nodes = adjacency.keys.toList()..sort();
  for (final node in nodes) {
    if (!indices.containsKey(node)) {
      strongConnect(node);
    }
  }

  return cyclicSccs;
}

List<String> _extractCycleTrace(
  List<String> sccMembers,
  Map<String, List<String>> adjacency,
) {
  final memberSet = sccMembers.toSet();
  final start = sccMembers.first;
  final parent = <String, String>{};
  final queue = <String>[];

  for (final next in adjacency[start] ?? const <String>[]) {
    if (!memberSet.contains(next)) continue;
    if (next == start) {
      return <String>[start, start];
    }
    parent[next] = start;
    queue.add(next);
  }

  var cursor = 0;
  while (cursor < queue.length) {
    final current = queue[cursor++];
    for (final next in adjacency[current] ?? const <String>[]) {
      if (!memberSet.contains(next)) continue;
      if (next == start) {
        final path = <String>[start];
        var node = current;
        final reversed = <String>[];
        while (node != start) {
          reversed.add(node);
          node = parent[node]!;
        }
        path.addAll(reversed.reversed);
        path.add(start);
        return path;
      }
      if (!parent.containsKey(next)) {
        parent[next] = current;
        queue.add(next);
      }
    }
  }

  return sccMembers;
}
