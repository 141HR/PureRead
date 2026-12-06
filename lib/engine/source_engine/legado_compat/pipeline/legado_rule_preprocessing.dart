import 'dart:convert';

import '../../parsing/legado_selector_engine.dart';
import '../legado_source.dart';
import 'legado_eval_session.dart';

typedef MustacheExprFinder =
    List<({int start, int end, String expr})> Function(String input);

/// Rule preprocessing: `@put:` / `@get:` annotation rewriting, JSON rule
/// normalization, mustache template classification, and JSON list decoding.
abstract final class LegadoRulePreprocessing {
  static final RegExp _exactGetRegex = RegExp(
    r'^@get\s*:\s*\{([^}]+)\}(?:##([\s\S]*))?$',
    caseSensitive: false,
  );
  static final RegExp _putBlockStartRegex = RegExp(
    r'@put\s*:\s*\{',
    caseSensitive: false,
  );
  static final RegExp _getBlockStartRegex = RegExp(
    r'@get\s*:\s*\{',
    caseSensitive: false,
  );
  static final RegExp _inlineSingleBracePlaceholderRegex = RegExp(
    r'\{(?:\$\.[^}]+|@@[^}]+)\}',
  );
  static final RegExp _cssAttrPlaceholderStartRegex = RegExp(
    r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*\[[^\]]*\]|\[[a-zA-Z_-][a-zA-Z0-9_-]*(?:[~|^$*]?=[^\]]*)?\])',
  );
  static final RegExp _cssClassIdPseudoPlaceholderRegex = RegExp(
    r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*(?:\.[a-zA-Z_-]|#[a-zA-Z_-]|:(?!//)[a-zA-Z-])|(?:[a-zA-Z*#.\[][^\s]*\s*>\s*[a-zA-Z*#.\[:]))',
  );
  static final RegExp _bareJsonPathPattern = RegExp(
    r'^[a-zA-Z_][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
  );
  static final RegExp _rootJsonBracketPattern = RegExp(
    r'^(?:\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])+(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
  );

  static String? tryResolveBareGetRule(
    String rule,
    LegadoEvalSession session,
  ) {
    final trimmed = rule.trim();
    final match = _exactGetRegex.firstMatch(trimmed);
    if (match == null) return null;
    final key = stripQuotes(match.group(1) ?? '');
    final value = session.getVarWithFallback(key);
    final regexSpec = match.group(2);
    if (regexSpec != null && regexSpec.isNotEmpty) {
      return LegadoSelectorEngine.applyRegexSpec(value, regexSpec);
    }
    return value;
  }

  static Future<String> processPutAndGet(
    String rule, {
    required LegadoEvalSession session,
    required List<(int, int)> Function(String text) findJsBlockedRanges,
    required MustacheExprFinder findMustacheExpressions,
    required Future<String> Function(String valueRule) evaluatePutValue,
  }) async {
    var out = rule;

    if (out.toLowerCase().contains('@put:')) {
      final jsRanges = findJsBlockedRanges(out);
      final removeSpans = <({int start, int end})>[];
      var cursor = 0;

      while (cursor < out.length) {
        final match = _putBlockStartRegex.firstMatch(out.substring(cursor));
        if (match == null) break;
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (isInsideRanges(absStart, jsRanges)) {
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          cursor = openBrace + 1;
          continue;
        }
        final body = out.substring(openBrace + 1, closeBrace);
        final pairs = parsePutPairs(body);
        for (final entry in pairs.entries) {
          final val = await evaluatePutValue(entry.value);
          session.javaVars[entry.key] = val;
        }
        removeSpans.add((start: absStart, end: closeBrace + 1));
        cursor = closeBrace + 1;
      }

      if (removeSpans.isNotEmpty) {
        final buf = StringBuffer();
        var prev = 0;
        for (final span in removeSpans) {
          buf.write(out.substring(prev, span.start));
          prev = span.end;
        }
        buf.write(out.substring(prev));
        out = buf.toString();
      }
    }

    if (out.toLowerCase().contains('@get:')) {
      final jsRanges = findJsBlockedRanges(out);
      final mustacheRanges = findMustacheExpressions(
        out,
      ).map((m) => (m.start, m.end)).toList(growable: false);
      final buf = StringBuffer();
      var cursor = 0;

      bool isStandaloneGetBranch(int startIdx, int endIdx) {
        final before = out.substring(0, startIdx).trimRight();
        final validBefore =
            before.isEmpty ||
            before.endsWith('||') ||
            before.endsWith('&&') ||
            before.endsWith('%%');
        if (!validBefore) return false;
        final after = out.substring(endIdx).trimLeft();
        return after.isEmpty ||
            after.startsWith('##') ||
            after.startsWith('||') ||
            after.startsWith('&&') ||
            after.startsWith('%%');
      }

      final branchRanges = splitTopLevelBranchRanges(out, jsRanges);
      bool isTemplateGetBranch(int startIdx, int endIdx) {
        var branchStart = 0;
        var branchEnd = out.length;
        for (final r in branchRanges) {
          if (startIdx >= r.$1 && endIdx <= r.$2) {
            branchStart = r.$1;
            branchEnd = r.$2;
            break;
          }
        }
        final branchSlice = out.substring(branchStart, branchEnd);
        final candidateBuf = StringBuffer();
        var bCursor = 0;
        while (bCursor < branchSlice.length) {
          final m = _getBlockStartRegex.firstMatch(
            branchSlice.substring(bCursor),
          );
          if (m == null) {
            candidateBuf.write(branchSlice.substring(bCursor));
            break;
          }
          final relStart = bCursor + m.start;
          final absPos = branchStart + relStart;
          final relOpen = bCursor + m.end - 1;
          if (isInsideRanges(absPos, jsRanges) ||
              isInsideRanges(absPos, mustacheRanges)) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          final absClose = findMatchingSingleBraceClose(
            out,
            branchStart + relOpen,
          );
          if (absClose == -1 || absClose >= branchEnd) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          candidateBuf.write(branchSlice.substring(bCursor, relStart));
          candidateBuf.write('{{@get:{_}}}');
          bCursor = (absClose - branchStart) + 1;
        }
        return isMustacheTemplateRule(
          candidateBuf.toString(),
          findMustacheExpressions: findMustacheExpressions,
        );
      }

      while (cursor < out.length) {
        final match = _getBlockStartRegex.firstMatch(out.substring(cursor));
        if (match == null) {
          buf.write(out.substring(cursor));
          break;
        }
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (isInsideRanges(absStart, jsRanges) ||
            isInsideRanges(absStart, mustacheRanges)) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        if (isStandaloneGetBranch(absStart, closeBrace + 1)) {
          buf.write(out.substring(cursor, closeBrace + 1));
          cursor = closeBrace + 1;
          continue;
        }
        buf.write(out.substring(cursor, absStart));
        if (isTemplateGetBranch(absStart, closeBrace + 1)) {
          buf.write('{{');
          buf.write(out.substring(absStart, closeBrace + 1));
          buf.write('}}');
        } else {
          final key = stripQuotes(out.substring(openBrace + 1, closeBrace));
          buf.write(session.getVarWithFallback(key));
        }
        cursor = closeBrace + 1;
      }
      out = buf.toString();
    }

    return out.trim();
  }

  static List<(int, int)> splitTopLevelBranchRanges(
    String input,
    List<(int, int)> jsRanges,
  ) {
    final ranges = <(int, int)>[];
    var start = 0;
    var braceDepth = 0;
    var bracketDepth = 0;
    var inSingle = false;
    var inDouble = false;

    for (var i = 0; i < input.length; i++) {
      if (isInsideRanges(i, jsRanges)) continue;
      final ch = input.codeUnitAt(i);
      if (inSingle) {
        if (ch == 0x5C) {
          i++;
        } else if (ch == 0x27) {
          inSingle = false;
        }
        continue;
      }
      if (inDouble) {
        if (ch == 0x5C) {
          i++;
        } else if (ch == 0x22) {
          inDouble = false;
        }
        continue;
      }
      if (ch == 0x27) {
        inSingle = true;
      } else if (ch == 0x22) {
        inDouble = true;
      } else if (ch == 0x7B) {
        braceDepth++;
      } else if (ch == 0x7D) {
        if (braceDepth > 0) braceDepth--;
      } else if (ch == 0x5B) {
        bracketDepth++;
      } else if (ch == 0x5D) {
        if (bracketDepth > 0) bracketDepth--;
      } else if (braceDepth == 0 &&
          bracketDepth == 0 &&
          i + 1 < input.length &&
          ((ch == 0x7C && input.codeUnitAt(i + 1) == 0x7C) ||
              (ch == 0x26 && input.codeUnitAt(i + 1) == 0x26) ||
              (ch == 0x25 && input.codeUnitAt(i + 1) == 0x25))) {
        ranges.add((start, i));
        i++;
        start = i + 1;
      }
    }
    ranges.add((start, input.length));
    return ranges;
  }

  static bool isInsideRanges(int pos, List<(int, int)> ranges) {
    for (final r in ranges) {
      if (pos >= r.$1 && pos < r.$2) return true;
    }
    return false;
  }

  static int findMatchingSingleBraceClose(String input, int openIdx) {
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = openIdx; i < input.length; i++) {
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
          depth--;
          if (depth == 0) return i;
        }
      }
    }
    return -1;
  }

  static bool ruleHasTagRegexForHtml(String rule) {
    final lower = rule.toLowerCase();
    if (!lower.contains('@html') && !lower.contains('@all')) return false;
    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      rule,
    );
    if (regexSpec.isEmpty) return false;
    final spec = regexSpec.endsWith('###')
        ? regexSpec.substring(0, regexSpec.length - 3)
        : regexSpec;
    final sepIdx = spec.indexOf('##');
    final pat = sepIdx == -1 ? spec : spec.substring(0, sepIdx);
    return pat.contains('<') || pat.contains('>');
  }

  static bool isPureSingleMustache(
    String selectorPart, {
    required MustacheExprFinder findMustacheExpressions,
  }) {
    final trimmed = selectorPart.trim();
    if (!trimmed.startsWith('{{') || !trimmed.endsWith('}}')) return false;
    final matches = findMustacheExpressions(trimmed);
    return matches.length == 1 &&
        matches.first.start == 0 &&
        matches.first.end == trimmed.length;
  }

  static Map<String, String> parsePutPairs(String body) {
    final map = <String, String>{};
    final decoded = LegadoBookSource.tryParseLenientJsonMap('{$body}');
    if (decoded != null) {
      for (final e in decoded.entries) {
        map[e.key] = e.value?.toString() ?? '';
      }
      return map;
    }
    for (final pair in splitTopLevelPutEntries(body)) {
      final idx = pair.indexOf(':');
      if (idx <= 0) continue;
      final k = stripQuotes(pair.substring(0, idx));
      final v = stripQuotes(pair.substring(idx + 1));
      if (k.isNotEmpty) map[k] = v;
    }
    return map;
  }

  static List<String> splitTopLevelPutEntries(String body) {
    final entries = <String>[];
    var inSingle = false;
    var inDouble = false;
    var braceDepth = 0;
    var bracketDepth = 0;
    var parenDepth = 0;
    var start = 0;
    for (var i = 0; i < body.length; i++) {
      final ch = body.codeUnitAt(i);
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
          braceDepth++;
        } else if (ch == 0x7D && braceDepth > 0) {
          braceDepth--;
        } else if (ch == 0x5B) {
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (ch == 0x28) {
          parenDepth++;
        } else if (ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x2C &&
            braceDepth == 0 &&
            bracketDepth == 0 &&
            parenDepth == 0) {
          final seg = body.substring(start, i).trim();
          if (seg.isNotEmpty) entries.add(seg);
          start = i + 1;
        }
      }
    }
    final tail = body.substring(start).trim();
    if (tail.isNotEmpty) entries.add(tail);
    return entries;
  }

  static List<String>? tryDecodeJsonStringList(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e?.toString() ?? '')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
    } catch (_) {}
    return null;
  }

  static List<String>? tryDecodeJsonRawItems(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .where((e) => e != null)
            .map((e) => e is String ? e : jsonEncode(e))
            .toList(growable: false);
      }
    } catch (_) {}
    return null;
  }

  static bool looksLikeJsonRule(String rule) {
    final trimmed = rule.trim();
    return trimmed.startsWith(r'$.') ||
        trimmed.startsWith(r'$[') ||
        trimmed.toLowerCase().startsWith('@json:');
  }

  static String stripQuotes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length >= 2) {
      final first = trimmed[0];
      final last = trimmed[trimmed.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        return trimmed.substring(1, trimmed.length - 1);
      }
    }
    return trimmed;
  }

  static bool isMustacheTemplateRule(
    String rule, {
    required MustacheExprFinder findMustacheExpressions,
  }) {
    final trimmed = rule.trim();
    if (!trimmed.contains('{{') &&
        !trimmed.contains(r'{$.') &&
        !trimmed.contains('{@@')) {
      return false;
    }
    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      trimmed,
    );
    if (selectorPart.trim().isEmpty && regexSpec.isNotEmpty) {
      return false;
    }
    final matches = findMustacheExpressions(selectorPart);
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(selectorPart.substring(cursor, m.start));
      cursor = m.end;
    }
    buf.write(selectorPart.substring(cursor));
    final stripped = buf
        .toString()
        .replaceAll(_inlineSingleBracePlaceholderRegex, '')
        .trim();
    if (stripped.isEmpty) return true;
    if (stripped.contains('@') ||
        stripped.startsWith('//') ||
        stripped.startsWith('./') ||
        stripped.startsWith(r'$.') ||
        stripped.startsWith(r'$[') ||
        stripped.startsWith('class.') ||
        stripped.startsWith('id.') ||
        stripped.startsWith('tag.') ||
        stripped.startsWith('text.') ||
        stripped.startsWith('children') ||
        stripped.startsWith('#') ||
        stripped.startsWith('.') ||
        looksLikeCssSelectorWithPlaceholders(stripped)) {
      return false;
    }
    return true;
  }

  static bool looksLikeCssSelectorWithPlaceholders(String stripped) {
    return _cssAttrPlaceholderStartRegex.hasMatch(stripped) ||
        _cssClassIdPseudoPlaceholderRegex.hasMatch(stripped);
  }

  static bool isJsonInput(String input) =>
      LegadoSelectorEngine.isJsonContainer(input);

  static String normalizeRuleForInput(String input, String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty || !isJsonInput(input)) return rule;
    return normalizeJsonCombinatorRule(trimmed);
  }

  static String normalizeJsonCombinatorRule(String rule) {
    final orParts = LegadoSelectorEngine.splitTopLevel(rule, '||');
    if (orParts.length > 1) {
      return orParts.map(normalizeJsonCombinatorRule).join('||');
    }
    final andParts = LegadoSelectorEngine.splitTopLevel(rule, '&&');
    if (andParts.length > 1) {
      return andParts.map(normalizeJsonCombinatorRule).join('&&');
    }
    final zipParts = LegadoSelectorEngine.splitTopLevel(rule, '%%');
    if (zipParts.length > 1) {
      return zipParts.map(normalizeJsonCombinatorRule).join('%%');
    }

    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      rule,
    );
    final sel = selectorPart.trim();
    if (sel.isEmpty ||
        sel.startsWith('class.') ||
        sel.startsWith('id.') ||
        sel.startsWith('tag.') ||
        sel.startsWith('text.') ||
        sel == 'children') {
      return rule;
    }
    if (_rootJsonBracketPattern.hasMatch(sel)) {
      final normalizedSel = '\$$sel';
      return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
    }
    if (!_bareJsonPathPattern.hasMatch(sel)) {
      return rule;
    }
    final normalizedSel = '\$.$sel';
    return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
  }
}
