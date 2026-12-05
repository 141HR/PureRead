import 'dart:math' as math;

/// Reasons a user-supplied regex is considered unsafe to evaluate on the UI
/// isolate without a timeout guard.
enum RegexRiskReason {
  /// Pattern exceeds the inline length budget.
  tooLong,

  /// Backreferences (`\1`, `\k<name>`) defeat engine optimizations.
  backreference,

  /// Lookaround assertions can hide arbitrarily expensive sub-expressions.
  lookaround,

  /// A quantified group that itself contains a quantifier or an alternation
  /// (e.g. `(a+)+`, `(\w+\s*)+`, `(a|ab)*`): the classic catastrophic
  /// backtracking shape.
  nestedQuantifier,

  /// Two directly adjacent variable-length quantifiers (e.g. `.*\s*`,
  /// `\w+\d*`) multiply their backtracking search space.
  adjacentQuantifiers,

  /// Too many variable-length quantifiers in one pattern.
  quantifierDensity,
}

/// Outcome of [RegexRiskScreener.screen].
class RegexRiskReport {
  const RegexRiskReport._(this.reasons);

  /// A pattern that is structurally incapable of exponential backtracking and
  /// may run inline without a timeout.
  static const RegexRiskReport safe = RegexRiskReport._(
    <RegexRiskReason>[],
  );

  const RegexRiskReport.risky(this.reasons);

  final List<RegexRiskReason> reasons;

  bool get isRisky => reasons.isNotEmpty;

  @override
  String toString() =>
      isRisky ? 'risky(${reasons.join(', ')})' : 'safe';
}

class _GroupFrame {
  bool hasQuantifier = false;
  bool hasAlternation = false;
}

enum _AtomKind { none, single, group }

class _BraceQuantifier {
  const _BraceQuantifier(this.end, this.variable);

  /// Index just past the closing `}`.
  final int end;

  /// Whether the repetition count can vary (`{n,}`, `{n,m}` with `m != n`).
  final bool variable;
}

/// Static, conservative screener for catastrophic-backtracking shapes in
/// user-supplied replacement rules.
///
/// It is deliberately pessimistic: a pattern flagged as risky is not
/// necessarily slow, but every pattern it passes as safe has no quantified
/// group nesting and no adjacent variable quantifiers, so it may run on the
/// UI isolate. Risky patterns are executed in a killable sandbox isolate.
class RegexRiskScreener {
  const RegexRiskScreener._();

  /// Patterns longer than this never run inline regardless of structure.
  static const int maxInlinePatternLength = 1024;

  /// More variable-length quantifiers than this in one pattern force the
  /// sandbox path.
  static const int maxInlineVariableQuantifiers = 3;

  /// Screens [pattern] and reports every risk reason that applies.
  static RegexRiskReport screen(String pattern) {
    if (pattern.length > maxInlinePatternLength) {
      return const RegexRiskReport.risky(<RegexRiskReason>[
        RegexRiskReason.tooLong,
      ]);
    }

    final reasons = <RegexRiskReason>{};
    final groups = <_GroupFrame>[];
    var lastClosedGroup = _GroupFrame();
    var variableQuantifiers = 0;
    var atom = _AtomKind.none;
    // Index where the current atom starts, and where the last variable-length
    // quantifier ended; equal values mean the quantifiers are adjacent.
    var atomStart = -1;
    var prevVariableEnd = -1;

    var i = 0;
    while (i < pattern.length) {
      final cu = pattern.codeUnitAt(i);
      if (cu == 0x5C) {
        // '\' escape: the escaped character is a single atom.
        final start = i;
        if (i + 1 < pattern.length) {
          final next = pattern.codeUnitAt(i + 1);
          final isDigitBackreference = next >= 0x31 && next <= 0x39;
          final isNamedBackreference =
              next == 0x6B &&
                  i + 2 < pattern.length &&
                  pattern.codeUnitAt(i + 2) == 0x3C;
          if (isDigitBackreference || isNamedBackreference) {
            reasons.add(RegexRiskReason.backreference);
          }
          i += 2;
        } else {
          i += 1;
        }
        atomStart = start;
        atom = _AtomKind.single;
        continue;
      }

      if (cu == 0x5B) {
        final start = i;
        i = _skipCharacterClass(pattern, i);
        atomStart = start;
        atom = _AtomKind.single;
        continue;
      }

      if (cu == 0x28) {
        if (i + 1 < pattern.length && pattern.codeUnitAt(i + 1) == 0x3F) {
          final kind = i + 2 < pattern.length ? pattern.codeUnitAt(i + 2) : 0;
          if (kind == 0x23) {
            // '(?#' comment group: skip to its closing parenthesis.
            final close = pattern.indexOf(')', i + 3);
            i = close < 0 ? pattern.length : close + 1;
            atom = _AtomKind.none;
            prevVariableEnd = -1;
            continue;
          }
          if (kind == 0x3D || kind == 0x21) {
            reasons.add(RegexRiskReason.lookaround);
          } else if (kind == 0x3C) {
            final after =
                i + 3 < pattern.length ? pattern.codeUnitAt(i + 3) : 0;
            if (after == 0x3D || after == 0x21) {
              reasons.add(RegexRiskReason.lookaround);
            }
          }
        }
        groups.add(_GroupFrame());
        i += 1;
        atom = _AtomKind.none;
        prevVariableEnd = -1;
        continue;
      }

      if (cu == 0x29) {
        final frame = groups.isNotEmpty ? groups.removeLast() : null;
        if (frame == null) {
          // Unbalanced ')': treated as a literal by the regex engine.
          atomStart = i;
          atom = _AtomKind.single;
          i += 1;
          continue;
        }
        lastClosedGroup = frame;
        if (groups.isNotEmpty) {
          if (frame.hasQuantifier) groups.last.hasQuantifier = true;
          if (frame.hasAlternation) groups.last.hasAlternation = true;
        }
        i += 1;
        atom = _AtomKind.group;
        prevVariableEnd = -1;
        continue;
      }

      if (cu == 0x7C || cu == 0x5E || cu == 0x24) {
        // Alternation and the '^' / '$' assertions break adjacency.
        if (cu == 0x7C && groups.isNotEmpty) {
          groups.last.hasAlternation = true;
        }
        i += 1;
        atom = _AtomKind.none;
        prevVariableEnd = -1;
        continue;
      }

      final isStarPlusQuestion =
          cu == 0x2A || cu == 0x2B || cu == 0x3F;
      if (isStarPlusQuestion || cu == 0x7B) {
        var end = i + 1;
        var variable = cu != 0x3F;
        if (cu == 0x7B) {
          final brace = _parseBraceQuantifier(pattern, i);
          if (brace == null) {
            // Literal '{' that does not form a quantifier.
            atomStart = i;
            atom = _AtomKind.single;
            i += 1;
            continue;
          }
          end = brace.end;
          variable = brace.variable;
        }
        i = end;
        if (atom == _AtomKind.none) {
          // Quantifier without an atom: malformed pattern, rejected later.
          continue;
        }
        if (groups.isNotEmpty) {
          groups.last.hasQuantifier = true;
        }
        if (atom == _AtomKind.group) {
          if (lastClosedGroup.hasQuantifier ||
              lastClosedGroup.hasAlternation) {
            reasons.add(RegexRiskReason.nestedQuantifier);
          }
          prevVariableEnd = -1;
          continue;
        }
        if (variable) {
          variableQuantifiers++;
          if (atomStart == prevVariableEnd) {
            reasons.add(RegexRiskReason.adjacentQuantifiers);
          }
          prevVariableEnd = i;
        } else {
          prevVariableEnd = -1;
        }
        continue;
      }

      atomStart = i;
      i += 1;
      atom = _AtomKind.single;
    }

    if (variableQuantifiers > maxInlineVariableQuantifiers) {
      reasons.add(RegexRiskReason.quantifierDensity);
    }

    if (reasons.isEmpty) return RegexRiskReport.safe;
    return RegexRiskReport.risky(List<RegexRiskReason>.unmodifiable(reasons));
  }

  /// Returns the index just past a character class starting at [start].
  static int _skipCharacterClass(String pattern, int start) {
    final length = pattern.length;
    var j = start + 1;
    if (j < length && pattern.codeUnitAt(j) == 0x5E) {
      j++; // '^'
    }
    if (j < length && pattern.codeUnitAt(j) == 0x5D) {
      j++; // literal ']' as the first class member
    }
    while (j < length && pattern.codeUnitAt(j) != 0x5D) {
      if (pattern.codeUnitAt(j) == 0x5C) {
        j++;
      }
      j++;
    }
    return math.min(j + 1, length);
  }

  /// Parses a `{n}` / `{n,}` / `{n,m}` quantifier at [start], or `null` when
  /// the brace does not form a quantifier.
  static _BraceQuantifier? _parseBraceQuantifier(String pattern, int start) {
    final close = pattern.indexOf('}', start);
    if (close < 0) return null;
    final body = pattern.substring(start + 1, close);
    if (body.isEmpty) return null;
    final comma = body.indexOf(',');
    if (comma < 0) {
      return _isDigits(body) ? _BraceQuantifier(close + 1, false) : null;
    }
    final min = body.substring(0, comma);
    final max = body.substring(comma + 1);
    if (!_isDigits(min)) return null;
    if (max.isNotEmpty && !_isDigits(max)) return null;
    return _BraceQuantifier(close + 1, max.isEmpty || max != min);
  }

  static bool _isDigits(String value) {
    if (value.isEmpty) return false;
    for (var i = 0; i < value.length; i++) {
      final cu = value.codeUnitAt(i);
      if (cu < 0x30 || cu > 0x39) return false;
    }
    return true;
  }
}
