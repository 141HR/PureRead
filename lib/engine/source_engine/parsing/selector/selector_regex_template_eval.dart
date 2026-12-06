import 'dart:convert';

import 'selector_cache_pool.dart';
import 'selector_expression_lexer.dart';

/// All-in-one `:regex` / `@regex:` list evaluation, `##pattern##replacement`
/// substitution, capture group expansion, and `{{...}}` / `<a,b>` / `{$.path}`
/// template interpolation.
abstract final class SelectorRegexTemplateEval {
  static const String _regexMatchEnvelopePrefix =
      '\u0000__LEGADO_REGEX_MATCH__:';
  static final RegExp _inlineFlagTokenRegex = RegExp(
    r'\(\?((?:[imsuxdIMSUD]+(?:-[imsuxdIMSUD]+)?)|(?:-[imsuxdIMSUD]+))([):])',
  );
  static final RegExp _captureGroupRefRegex = RegExp(r'\$\{(\d+)\}|\$(\d+)');
  static final RegExp _pageConditionalRegex = RegExp(r'<([^<>]*),([^<>]*)>');
  static final RegExp _htmlOpenTagWithAttrRegex = RegExp(
    r'^/?[a-zA-Z][a-zA-Z0-9]*\s+[a-zA-Z_-]+\s*=',
  );
  static final RegExp _singleBraceTemplateRegex = RegExp(
    r'\{(\$\.[^}]+|@@[^}]+)\}',
  );

  static bool isRegexMatchEnvelope(String input) =>
      input.startsWith(_regexMatchEnvelopePrefix);

  static String encodeRegexMatch(List<String> groups) =>
      '$_regexMatchEnvelopePrefix${jsonEncode(groups)}';

  static List<String>? decodeRegexMatch(String input) {
    if (!input.startsWith(_regexMatchEnvelopePrefix)) return null;
    try {
      final decoded = jsonDecode(
        input.substring(_regexMatchEnvelopePrefix.length),
      );
      if (decoded is List) {
        return decoded.map((e) => e?.toString() ?? '').toList(growable: false);
      }
    } catch (_) {}
    return null;
  }

  static bool containsCaptureGroupRef(String template) =>
      _captureGroupRefRegex.hasMatch(template);

  static String expandCaptureGroups(String template, List<String> groups) {
    if (!template.contains(r'$')) return template;
    return template.replaceAllMapped(_captureGroupRefRegex, (m) {
      final idxStr = m.group(1) ?? m.group(2)!;
      final groupIdx = int.tryParse(idxStr);
      if (groupIdx != null && groupIdx >= 0 && groupIdx < groups.length) {
        return groups[groupIdx];
      }
      return m.group(0)!;
    });
  }

  static RegExp? compileLegadoRegex(
    String rawPattern, {
    bool defaultDotAll = false,
    bool defaultMultiLine = false,
    bool defaultCaseSensitive = true,
  }) {
    if (rawPattern.isEmpty) return null;
    final key = (
      rawPattern,
      defaultDotAll,
      defaultMultiLine,
      defaultCaseSensitive,
    );
    return SelectorCachePool.compiledRegexCache.getOrPut(key, () {
      var dotAll = defaultDotAll;
      var multiLine = defaultMultiLine;
      var caseSensitive = defaultCaseSensitive;

      final out = StringBuffer();
      var inCharClass = false;
      var i = 0;

      while (i < rawPattern.length) {
        final ch = rawPattern[i];
        if (ch == r'\' && i + 1 < rawPattern.length) {
          out.write(ch);
          out.write(rawPattern[i + 1]);
          i += 2;
          continue;
        }
        if (ch == '[' && !inCharClass) {
          inCharClass = true;
          out.write(ch);
          i++;
          continue;
        }
        if (ch == ']' && inCharClass) {
          inCharClass = false;
          out.write(ch);
          i++;
          continue;
        }

        if (!inCharClass &&
            ch == '(' &&
            i + 2 < rawPattern.length &&
            rawPattern[i + 1] == '?') {
          final match = _inlineFlagTokenRegex.matchAsPrefix(rawPattern, i);
          if (match != null) {
            final flagSpec = match.group(1)!;
            final terminator = match.group(2)!;
            var neg = false;
            for (var j = 0; j < flagSpec.length; j++) {
              final f = flagSpec[j].toLowerCase();
              if (f == '-') {
                neg = true;
                continue;
              }
              switch (f) {
                case 's':
                  dotAll = !neg;
                case 'm':
                  multiLine = !neg;
                case 'i':
                  caseSensitive = neg;
                default:
                  break;
              }
            }
            if (terminator == ':') {
              out.write('(?:');
            }
            i = match.end;
            continue;
          }
        }

        out.write(ch);
        i++;
      }

      final cleaned = out.toString();
      if (cleaned.isEmpty) return null;
      try {
        return RegExp(
          cleaned,
          dotAll: dotAll,
          multiLine: multiLine,
          caseSensitive: caseSensitive,
        );
      } on FormatException {
        return null;
      }
    });
  }

  static String applyRegexSpec(String text, String regexSpec) {
    if (regexSpec.isEmpty) return text;
    var extractFirstOnly = false;
    var spec = regexSpec;
    if (spec.endsWith('###')) {
      extractFirstOnly = true;
      spec = spec.substring(0, spec.length - 3);
    }
    if (spec.startsWith('##') && !spec.startsWith('###')) {
      spec = spec.substring(2);
    }

    final sepIdx = spec.indexOf('##');
    final String pattern;
    final String replacement;
    if (sepIdx == -1) {
      pattern = spec;
      replacement = '';
    } else {
      pattern = spec.substring(0, sepIdx);
      final rest = spec.substring(sepIdx + 2);
      final secondSep = rest.indexOf('##');
      replacement = secondSep == -1 ? rest : rest.substring(0, secondSep);
    }
    if (pattern.isEmpty) return text;

    final regex = compileLegadoRegex(
      pattern,
      defaultMultiLine: true,
      defaultDotAll: true,
    );
    if (regex == null) return text;
    if (extractFirstOnly) {
      final match = regex.firstMatch(text);
      if (match == null) return '';
      if (sepIdx == -1) return (match.group(0) ?? '').trim();
      return _expandReplacement(replacement, match).trim();
    }
    final updated = text.replaceAllMapped(
      regex,
      (m) => _expandReplacement(replacement, m),
    );
    return updated.trim();
  }

  static String _expandReplacement(String template, Match match) {
    if (!template.contains(r'$')) return template;
    return template.replaceAllMapped(_captureGroupRefRegex, (m) {
      final idxStr = m.group(1) ?? m.group(2)!;
      final groupIdx = int.tryParse(idxStr);
      if (groupIdx != null && groupIdx >= 0 && groupIdx <= match.groupCount) {
        return match.group(groupIdx) ?? '';
      }
      return m.group(0)!;
    });
  }

  static String resolvePageConditionals(String rawTemplate, int page) {
    if (!rawTemplate.contains('<') || !rawTemplate.contains(',')) {
      return rawTemplate;
    }
    if (rawTemplate.trimLeft().toLowerCase().startsWith('data:')) {
      return rawTemplate;
    }
    return rawTemplate.replaceAllMapped(_pageConditionalRegex, (m) {
      final first = m.group(1) ?? '';
      if (_htmlOpenTagWithAttrRegex.hasMatch(first.trimLeft())) {
        return m.group(0)!;
      }
      final rest = m.group(2) ?? '';
      return page <= 1 ? first : rest;
    });
  }

  static String interpolateTemplate(
    String rawTemplate, {
    required String Function(String input, String rule) selectOne,
    String? key,
    int? page,
    String? baseUrl,
    String? result,
    Map<String, String> variables = const <String, String>{},
    String? contextInput,
    String Function(String jsExpression)? jsEvaluator,
  }) {
    var out = rawTemplate;

    if (page != null) {
      out = resolvePageConditionals(out, page);
    }

    if (out.contains('{{') && out.contains('}}')) {
      out = _replaceMustacheBlocks(out, (expr) {
        final trimmed = expr.trim();
        if (trimmed == 'key') return key ?? '{{key}}';
        if (trimmed == 'page') return page?.toString() ?? '{{page}}';
        if (trimmed == 'baseUrl' && baseUrl != null) return baseUrl;
        if (trimmed == 'result' && result != null) return result;
        if (trimmed.startsWith('@get:{') && trimmed.endsWith('}')) {
          final k = trimmed.substring(6, trimmed.length - 1).trim();
          return variables[k] ?? '';
        }
        if (trimmed.startsWith('java.get(') && trimmed.endsWith(')')) {
          final k = SelectorExpressionLexer.stripQuotes(
            trimmed.substring(9, trimmed.length - 1),
          );
          return variables[k] ?? '';
        }
        if (trimmed == 'book.durChapterTitle' &&
            variables.containsKey('book.durChapterTitle')) {
          return variables['book.durChapterTitle'] ?? '';
        }
        if (trimmed == 'chapter.title' &&
            variables.containsKey('chapter.title')) {
          return variables['chapter.title'] ?? '';
        }
        if (trimmed.startsWith(r'$.') ||
            trimmed.startsWith(r'$[') ||
            trimmed.startsWith('@Json:') ||
            trimmed.startsWith('@json:')) {
          if (contextInput != null) {
            final clean = trimmed.startsWith('@')
                ? trimmed.substring(6).trim()
                : trimmed;
            return selectOne(contextInput, clean);
          }
          return '';
        }
        if (trimmed.startsWith('@@')) {
          return contextInput == null
              ? ''
              : selectOne(contextInput, trimmed.substring(2).trim());
        }
        if (trimmed.startsWith('@css:') ||
            trimmed.startsWith('@XPath:') ||
            trimmed.startsWith('@xpath:') ||
            trimmed.startsWith('//') ||
            trimmed.startsWith('./')) {
          return contextInput == null ? '' : selectOne(contextInput, trimmed);
        }
        if (jsEvaluator != null) {
          var jsExpr = trimmed;
          if (jsExpr.startsWith('@js:')) {
            jsExpr = jsExpr.substring(4).trim();
          }
          return jsEvaluator(jsExpr);
        }
        return '';
      });
    }

    if (contextInput != null) {
      out = resolveSingleBraceTemplates(
        out,
        contextInput: contextInput,
        selectOne: selectOne,
      );
    }

    return out;
  }

  static String resolveSingleBraceTemplates(
    String rawTemplate, {
    required String contextInput,
    required String Function(String input, String rule) selectOne,
  }) {
    if (!rawTemplate.contains(r'{$.') && !rawTemplate.contains('{@@')) {
      return rawTemplate;
    }
    return rawTemplate.replaceAllMapped(_singleBraceTemplateRegex, (m) {
      final inner = m.group(1)!.trim();
      final rule = inner.startsWith('@@') ? inner.substring(2) : inner;
      return selectOne(contextInput, rule);
    });
  }

  static List<String> selectRegexElements(
    String input,
    String rule, {
    required List<String> Function(String input, String listRule)
    selectElements,
    required List<String> Function(String input, String branch)
    evaluateSingleElementRule,
  }) {
    final orParts = _splitRegexCombinator(rule, '||');
    if (orParts.length > 1) {
      for (var i = 0; i < orParts.length; i++) {
        final branch = orParts[i].trim();
        final effectiveBranch =
            (i > 0 && !SelectorExpressionLexer.hasExplicitModePrefix(branch))
            ? '@regex:$branch'
            : branch;
        final res = selectElements(input, effectiveBranch);
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final zipParts = _splitRegexCombinator(rule, '%%');
    if (zipParts.length > 1) {
      return SelectorExpressionLexer.evalCombinators<String>(
        rule,
        leafEval: (branch) => evaluateSingleElementRule(input, branch),
      );
    }

    final rawBody = SelectorExpressionLexer.stripRegexListPrefix(rule);
    final andParts = _splitRegexCombinator(rawBody, '&&');
    if (andParts.length > 1) {
      final hasExplicitSubMode = andParts
          .skip(1)
          .any((p) => SelectorExpressionLexer.hasExplicitModePrefix(p.trim()));
      if (hasExplicitSubMode) {
        final combined = <String>[];
        for (var i = 0; i < andParts.length; i++) {
          final part = andParts[i].trim();
          final effective = i == 0 ? '@regex:$part' : part;
          combined.addAll(selectElements(input, effective));
        }
        return combined;
      }
      return _evaluateRegexNarrowChain(input, andParts);
    }

    return _evaluateRegexListMatches(input, rawBody);
  }

  static List<String> _splitRegexCombinator(String rule, String operator) {
    final parts = <String>[];
    var inCharClass = false;
    var parenDepth = 0;
    var start = 0;

    for (var i = 0; i < rule.length; i++) {
      final ch = rule.codeUnitAt(i);
      if (ch == 0x5C) {
        i++;
        continue;
      }
      if (ch == 0x5B && !inCharClass) {
        inCharClass = true;
      } else if (ch == 0x5D && inCharClass) {
        inCharClass = false;
      } else if (!inCharClass) {
        if (ch == 0x28) {
          parenDepth++;
        } else if (ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (parenDepth == 0 && rule.startsWith(operator, i)) {
          parts.add(rule.substring(start, i).trim());
          start = i + operator.length;
          i += operator.length - 1;
        }
      }
    }
    parts.add(rule.substring(start).trim());
    return parts.where((p) => p.isNotEmpty).toList(growable: false);
  }

  static List<String> _evaluateRegexNarrowChain(
    String input,
    List<String> patterns,
  ) {
    var currentText = input;
    var dotAll = false;
    var multiLine = false;
    var caseSensitive = true;
    for (var i = 0; i < patterns.length - 1; i++) {
      final regex = compileLegadoRegex(
        patterns[i].trim(),
        defaultDotAll: dotAll,
        defaultMultiLine: multiLine,
        defaultCaseSensitive: caseSensitive,
      );
      if (regex == null) return const <String>[];
      dotAll = regex.isDotAll;
      multiLine = regex.isMultiLine;
      caseSensitive = regex.isCaseSensitive;
      final matched = regex
          .allMatches(currentText)
          .map((m) => m.group(0) ?? '')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (matched.isEmpty) return const <String>[];
      currentText = matched.join('\n');
    }
    return _evaluateRegexListMatches(
      currentText,
      patterns.last.trim(),
      defaultDotAll: dotAll,
      defaultMultiLine: multiLine,
      defaultCaseSensitive: caseSensitive,
    );
  }

  static List<String> _evaluateRegexListMatches(
    String input,
    String pattern, {
    bool defaultDotAll = false,
    bool defaultMultiLine = false,
    bool defaultCaseSensitive = true,
  }) {
    final regex = compileLegadoRegex(
      pattern,
      defaultDotAll: defaultDotAll,
      defaultMultiLine: defaultMultiLine,
      defaultCaseSensitive: defaultCaseSensitive,
    );
    if (regex == null) return const <String>[];
    final out = <String>[];
    for (final match in regex.allMatches(input)) {
      final full = match.group(0) ?? '';
      if (full.isEmpty) continue;
      final groups = List<String>.generate(
        match.groupCount + 1,
        (idx) => match.group(idx) ?? '',
        growable: false,
      );
      out.add(encodeRegexMatch(groups));
    }
    return out;
  }

  static String _replaceMustacheBlocks(
    String input,
    String Function(String expr) resolver,
  ) {
    final out = StringBuffer();
    var cursor = 0;
    while (cursor < input.length) {
      final open = input.indexOf('{{', cursor);
      if (open == -1) {
        out.write(input.substring(cursor));
        break;
      }
      out.write(input.substring(cursor, open));
      final close = _findMatchingDoubleBraceClose(input, open + 2);
      if (close == -1) {
        out.write(input.substring(open));
        break;
      }
      final expr = input.substring(open + 2, close);
      out.write(resolver(expr));
      cursor = close + 2;
    }
    return out.toString();
  }

  static int _findMatchingDoubleBraceClose(String input, int start) {
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = start; i < input.length - 1; i++) {
      final ch = input.codeUnitAt(i);
      if (ch == 0x5C) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x7B) {
          depth++;
        } else if (ch == 0x7D) {
          if (depth == 0 && input.codeUnitAt(i + 1) == 0x7D) {
            return i;
          }
          if (depth > 0) depth--;
        }
      }
    }
    return -1;
  }
}
