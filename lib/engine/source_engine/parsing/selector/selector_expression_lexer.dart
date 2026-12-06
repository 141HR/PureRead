/// Lexing, combinator splitting, and branch mode detection for Legado rules.
abstract final class SelectorExpressionLexer {
  static final RegExp _bareRelativeXPathRegex = RegExp(
    r'^(?:[a-zA-Z_*][\w-]*(?:\[[^\]]*\])?)(?:/(?:[a-zA-Z_*][\w-]*(?:\[[^\]]*\])?|@[a-zA-Z_-]+|text\(\)|string\(\)))+$',
  );

  static List<T> evalCombinators<T>(
    String rule, {
    required List<T> Function(String branch) leafEval,
  }) {
    final orParts = splitTopLevel(rule, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = evalCombinators<T>(part, leafEval: leafEval);
        if (res.isNotEmpty) return res;
      }
      return <T>[];
    }

    final andParts = splitTopLevel(rule, '&&');
    if (andParts.length > 1) {
      final combined = <T>[];
      for (final part in andParts) {
        combined.addAll(evalCombinators<T>(part, leafEval: leafEval));
      }
      return combined;
    }

    final zipParts = splitTopLevel(rule, '%%');
    if (zipParts.length > 1) {
      final lists = zipParts
          .map((part) => evalCombinators<T>(part, leafEval: leafEval))
          .where((l) => l.isNotEmpty)
          .toList(growable: false);
      if (lists.isEmpty) return <T>[];
      var maxLen = 0;
      for (final list in lists) {
        if (list.length > maxLen) maxLen = list.length;
      }
      final zipped = <T>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    return leafEval(rule.trim());
  }

  /// Scans [input] outside quotes, brackets, parens, and optional braces,
  /// invoking [onTopLevel] at each top-level index. Returning a non-negative
  /// skip delta advances the cursor by that delta; returning `-1` stops scanning.
  static void _scanTopLevel(
    String input, {
    required bool trackBraces,
    required bool handleBackslash,
    int limit = -1,
    required int Function(int index) onTopLevel,
  }) {
    final end = limit >= 0 && limit < input.length ? limit : input.length;
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var braceDepth = 0;

    for (var i = 0; i < end; i++) {
      final ch = input.codeUnitAt(i);
      if (handleBackslash && ch == 0x5C) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x5B) {
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (bracketDepth == 0 && ch == 0x28) {
          parenDepth++;
        } else if (bracketDepth == 0 && ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (trackBraces && ch == 0x7B) {
          braceDepth++;
        } else if (trackBraces && ch == 0x7D && braceDepth > 0) {
          braceDepth--;
        } else if (bracketDepth == 0 &&
            parenDepth == 0 &&
            (!trackBraces || braceDepth == 0)) {
          final delta = onTopLevel(i);
          if (delta < 0) return;
          i += delta;
        }
      }
    }
  }

  static ({String selectorPart, String regexSpec}) splitTrailingRegex(
    String rule,
  ) {
    ({String selectorPart, String regexSpec})? found;
    _scanTopLevel(
      rule,
      trackBraces: true,
      handleBackslash: true,
      limit: rule.length - 1,
      onTopLevel: (i) {
        if (rule.codeUnitAt(i) == 0x23 && rule.codeUnitAt(i + 1) == 0x23) {
          found = (
            selectorPart: rule.substring(0, i).trim(),
            regexSpec: rule.substring(i + 2),
          );
          return -1;
        }
        return 0;
      },
    );
    return found ?? (selectorPart: rule.trim(), regexSpec: '');
  }

  static List<String> splitTopLevel(String rule, String operator) {
    final parts = <String>[];
    var start = 0;
    _scanTopLevel(
      rule,
      trackBraces: true,
      handleBackslash: true,
      onTopLevel: (i) {
        if (rule.startsWith(operator, i)) {
          parts.add(rule.substring(start, i).trim());
          start = i + operator.length;
          return operator.length - 1;
        }
        return 0;
      },
    );
    parts.add(rule.substring(start).trim());
    return parts.where((p) => p.isNotEmpty).toList(growable: false);
  }

  static List<String> splitAtSteps(String rule) {
    final parts = <String>[];
    var start = 0;
    _scanTopLevel(
      rule,
      trackBraces: false,
      handleBackslash: true,
      onTopLevel: (i) {
        if (rule.codeUnitAt(i) == 0x40) {
          final seg = rule.substring(start, i).trim();
          if (seg.isNotEmpty) parts.add(seg);
          start = i + 1;
        }
        return 0;
      },
    );
    final tail = rule.substring(start).trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts;
  }

  static List<String> splitTopLevelPipe(String expr) {
    final out = <String>[];
    var start = 0;
    _scanTopLevel(
      expr,
      trackBraces: false,
      handleBackslash: false,
      onTopLevel: (i) {
        if (expr.codeUnitAt(i) == 0x7C) {
          final seg = expr.substring(start, i).trim();
          if (seg.isNotEmpty) out.add(seg);
          start = i + 1;
        }
        return 0;
      },
    );
    final tail = expr.substring(start).trim();
    if (tail.isNotEmpty) out.add(tail);
    return out;
  }

  static int lastIndexOutsideBrackets(String input, String char) {
    final targetCode = char.codeUnitAt(0);
    var last = -1;
    _scanTopLevel(
      input,
      trackBraces: false,
      handleBackslash: false,
      onTopLevel: (i) {
        if (input.codeUnitAt(i) == targetCode) {
          last = i;
        }
        return 0;
      },
    );
    return last;
  }

  static bool isXPathRule(String rule) {
    final trimmed = rule.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('@css:') ||
        lower.startsWith('class.') ||
        lower.startsWith('id.') ||
        lower.startsWith('tag.') ||
        lower.startsWith('text.')) {
      return false;
    }
    if (lower.startsWith('@xpath:') ||
        trimmed.startsWith('//') ||
        trimmed.startsWith('./') ||
        trimmed.startsWith('.//') ||
        lower.startsWith('/html')) {
      return true;
    }
    return _bareRelativeXPathRegex.hasMatch(trimmed);
  }

  static bool isJsonPathRule(String rule) {
    final lower = rule.toLowerCase();
    return lower.startsWith('@json:') ||
        rule.startsWith(r'$.') ||
        rule.startsWith(r'$[') ||
        rule == r'$';
  }

  static bool isRegexListRule(String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.toLowerCase().startsWith('@regex:')) return true;
    return trimmed.startsWith(':') && !trimmed.startsWith('::');
  }

  static String stripRegexListPrefix(String rule) {
    final trimmed = rule.trim();
    if (trimmed.toLowerCase().startsWith('@regex:')) {
      return trimmed.substring(7).trim();
    }
    if (trimmed.startsWith(':') && !trimmed.startsWith('::')) {
      return trimmed.substring(1);
    }
    return trimmed;
  }

  static bool hasExplicitModePrefix(String branch) {
    final lower = branch.toLowerCase();
    return isRegexListRule(branch) ||
        lower.startsWith('@css:') ||
        isXPathRule(branch) ||
        isJsonPathRule(branch);
  }

  static bool startsWithCombinator(String selector) {
    final trimmed = selector.trimLeft();
    if (trimmed.isEmpty) return false;
    final ch = trimmed[0];
    return ch == '>' || ch == '+' || ch == '~';
  }

  static String stripLeadingDefaultPrefix(String rule) =>
      rule.startsWith('@@') ? rule.substring(2).trim() : rule;

  static String stripPrefixCaseInsensitive(String input, String prefix) {
    if (input.toLowerCase().startsWith(prefix.toLowerCase())) {
      return input.substring(prefix.length).trim();
    }
    return input;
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
}
