import 'selector_expression_lexer.dart';

/// Index or Python-style slice term inside a Legado `[...]` step filter.
class BracketIndexTerm {
  final bool isSlice;
  final int? start;
  final int? end;
  final int? step;

  const BracketIndexTerm.single(int index)
    : isSlice = false,
      start = index,
      end = null,
      step = null;

  const BracketIndexTerm.slice({this.start, this.end, this.step})
    : isSlice = true;

  List<int> resolveIndices(int len) {
    if (len <= 0) return const <int>[];
    if (!isSlice) {
      final raw = start!;
      final idx = raw < 0 ? len + raw : raw;
      return (idx >= 0 && idx < len) ? <int>[idx] : const <int>[];
    }

    if (step != null) {
      final effectiveStep = step == 0 ? 1 : step!;
      var s = start == null
          ? (effectiveStep > 0 ? 0 : len - 1)
          : (start! < 0 ? len + start! : start!);
      var e = end == null
          ? (effectiveStep > 0 ? len - 1 : 0)
          : (end! < 0 ? len + end! : end!);
      if (effectiveStep > 0) {
        if (s < 0) s = 0;
        if (e >= len) e = len - 1;
        if (s > e) return const <int>[];
        return <int>[for (var i = s; i <= e; i += effectiveStep) i];
      } else {
        if (s >= len) s = len - 1;
        if (e < 0) e = 0;
        if (s < e) return const <int>[];
        return <int>[for (var i = s; i >= e; i += effectiveStep) i];
      }
    }

    if (start == null && end == null) {
      return <int>[for (var i = 0; i < len; i++) i];
    }

    var s = start == null ? 0 : (start! < 0 ? len + start! : start!);
    var e = end == null ? len - 1 : (end! < 0 ? len + end! : end!);
    final isForwardEndFromTail =
        start != null && end != null && start! >= 0 && end! < 0;
    final hasOmittedBound = start == null || end == null;

    if (isForwardEndFromTail || hasOmittedBound || s <= e) {
      if (s < 0) s = 0;
      if (e >= len) e = len - 1;
      if (s > e) return const <int>[];
      return <int>[for (var i = s; i <= e; i++) i];
    }

    return <int>[
      for (var i = s; i >= e; i--)
        if (i >= 0 && i < len) i,
    ];
  }
}

/// Include/exclude index filter parsed from Legado `[...]`, `!idx`, or `.idx`.
class LegadoStepFilter {
  final bool isExclude;
  final List<BracketIndexTerm> terms;

  const LegadoStepFilter({required this.isExclude, required this.terms});

  factory LegadoStepFilter.selectIndices(List<int> indices) => LegadoStepFilter(
    isExclude: false,
    terms: indices.map(BracketIndexTerm.single).toList(growable: false),
  );

  factory LegadoStepFilter.excludeIndices(List<int> indices) => LegadoStepFilter(
    isExclude: true,
    terms: indices.map(BracketIndexTerm.single).toList(growable: false),
  );

  List<T> apply<T>(List<T> items) {
    if (items.isEmpty || terms.isEmpty) return items;
    final selectedIndices = <int>[];
    for (final term in terms) {
      selectedIndices.addAll(term.resolveIndices(items.length));
    }
    if (isExclude) {
      final excluded = selectedIndices.toSet();
      if (excluded.isEmpty) return items;
      return <T>[
        for (var i = 0; i < items.length; i++)
          if (!excluded.contains(i)) items[i],
      ];
    }
    return <T>[for (final idx in selectedIndices) items[idx]];
  }
}

/// Parses trailing `[0:5]`, `[!0]`, `!idx`, and `.idx` step filters plus
/// embedded non-trailing Legado bracket combinators.
abstract final class SelectorStepFilterParser {
  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');
  static final RegExp _trailingDotColonIndexRegex = RegExp(
    r'^(.*)\.(-?\d+(?::-?\d+)+)$',
  );
  static final RegExp _trailingDotIndexRegex = RegExp(r'^(.*)\.(-?\d+)$');
  static final RegExp _discreteIndexSplitRegex = RegExp(r'[:,\s]+');
  static final RegExp _discreteIndexListRegex = RegExp(
    r'^-?\d+(?:[:,\s]+-?\d+)*$',
  );

  static ({String selector, List<LegadoStepFilter> filters}) parseLegadoStep(
    String raw,
  ) {
    var working = raw.trim();
    final trailingFiltersReversed = <LegadoStepFilter>[];

    var popped = true;
    while (popped) {
      popped = false;

      if (working.endsWith(']')) {
        final openIdx = findMatchingOpenBracket(working, working.length - 1);
        if (openIdx != -1) {
          final inside = working
              .substring(openIdx + 1, working.length - 1)
              .trim();
          final filter = tryParseLegadoBracketFilter(inside);
          if (filter != null) {
            trailingFiltersReversed.add(filter);
            working = working.substring(0, openIdx).trimRight();
            popped = true;
            continue;
          }
        }
      }

      final bangIdx = SelectorExpressionLexer.lastIndexOutsideBrackets(
        working,
        '!',
      );
      if (bangIdx != -1) {
        final spec = working.substring(bangIdx + 1).trim();
        if (_discreteIndexListRegex.hasMatch(spec)) {
          final indices = _parseDiscreteIndexList(spec);
          if (indices.isNotEmpty) {
            trailingFiltersReversed.add(
              LegadoStepFilter.excludeIndices(indices),
            );
            working = working.substring(0, bangIdx).trim();
            popped = true;
            continue;
          }
        }
      }

      final dotColonMatch = _trailingDotColonIndexRegex.firstMatch(working);
      if (dotColonMatch != null) {
        final prefix = dotColonMatch.group(1)!.trim();
        final spec = dotColonMatch.group(2)!;
        if (prefix.isNotEmpty) {
          final indices = _parseDiscreteIndexList(spec);
          if (indices.isNotEmpty) {
            working = prefix;
            trailingFiltersReversed.add(
              LegadoStepFilter.selectIndices(indices),
            );
            popped = true;
            continue;
          }
        }
      } else {
        final idxMatch = _trailingDotIndexRegex.firstMatch(working);
        if (idxMatch != null) {
          final prefix = idxMatch.group(1)!.trim();
          final parsedIdx = int.tryParse(idxMatch.group(2)!);
          if (prefix.isNotEmpty && parsedIdx != null) {
            working = prefix;
            trailingFiltersReversed.add(
              LegadoStepFilter.selectIndices(<int>[parsedIdx]),
            );
            popped = true;
            continue;
          }
        }
      }
    }

    return (
      selector: working,
      filters: trailingFiltersReversed.reversed.toList(growable: false),
    );
  }

  static List<int> _parseDiscreteIndexList(String spec) {
    final out = <int>[];
    for (final token in spec.split(_discreteIndexSplitRegex)) {
      if (token.isEmpty) continue;
      final parsed = int.tryParse(token);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  static int findMatchingOpenBracket(String input, int closeIdx) {
    var depth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = closeIdx; i >= 0; i--) {
      final ch = input.codeUnitAt(i);
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x5D) {
          depth++;
        } else if (ch == 0x5B) {
          depth--;
          if (depth == 0) return i;
        }
      }
    }
    return -1;
  }

  static int findCloseBracket(String input, int openIdx) {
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
        if (ch == 0x5B) {
          depth++;
        } else if (ch == 0x5D) {
          depth--;
          if (depth == 0) return i;
        }
      }
    }
    return -1;
  }

  static LegadoStepFilter? tryParseLegadoBracketFilter(String inside) {
    if (inside.isEmpty) return null;
    var s = inside.trim();
    var isExclude = false;
    if (s.startsWith('!')) {
      isExclude = true;
      s = s.substring(1).trim();
      if (s.isEmpty) return null;
    }

    for (var i = 0; i < s.length; i++) {
      final ch = s.codeUnitAt(i);
      final allowed =
          (ch >= 0x30 && ch <= 0x39) ||
          ch == 0x2D ||
          ch == 0x3A ||
          ch == 0x2C ||
          ch == 0x20 ||
          ch == 0x09;
      if (!allowed) return null;
    }

    if (s.contains(',')) {
      final segments = <BracketIndexTerm>[];
      for (final rawSeg in s.split(',')) {
        final seg = _parseBracketSingleTerm(rawSeg.trim());
        if (seg == null) return null;
        segments.add(seg);
      }
      if (segments.isEmpty) return null;
      return LegadoStepFilter(isExclude: isExclude, terms: segments);
    }

    final single = _parseBracketSingleTerm(s);
    if (single == null) return null;
    return LegadoStepFilter(
      isExclude: isExclude,
      terms: <BracketIndexTerm>[single],
    );
  }

  static BracketIndexTerm? _parseBracketSingleTerm(String s) {
    if (s.isEmpty) return null;
    final clean = s.replaceAll(_whitespaceSplitRegex, '');
    if (!clean.contains(':')) {
      final idx = int.tryParse(clean);
      if (idx == null) return null;
      return BracketIndexTerm.single(idx);
    }
    final parts = clean.split(':');
    if (parts.length > 3) return null;
    final start = parts[0].isEmpty ? null : int.tryParse(parts[0]);
    if (parts[0].isNotEmpty && start == null) return null;
    final end = parts[1].isEmpty ? null : int.tryParse(parts[1]);
    if (parts[1].isNotEmpty && end == null) return null;
    int? step;
    if (parts.length == 3) {
      step = parts[2].isEmpty ? null : int.tryParse(parts[2]);
      if (parts[2].isNotEmpty && step == null) return null;
    }
    return BracketIndexTerm.slice(start: start, end: end, step: step);
  }

  static List<({String combinator, String part})>?
  splitEmbeddedLegadoCombinators(String selector) {
    var hasNonTrailingLegadoBracket = false;
    final segments = <({String combinator, String part})>[];
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var currentCombinator = '';
    var start = 0;

    for (var i = 0; i < selector.length; i++) {
      final ch = selector.codeUnitAt(i);
      if (ch == 0x5C) {
        i++;
        continue;
      }
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (bracketDepth == 0 && ch == 0x28) {
          parenDepth++;
        } else if (bracketDepth == 0 && ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x5B) {
          if (parenDepth == 0 && bracketDepth == 0) {
            final close = findCloseBracket(selector, i);
            if (close != -1 && close < selector.length - 1) {
              final inside = selector.substring(i + 1, close).trim();
              if (tryParseLegadoBracketFilter(inside) != null) {
                hasNonTrailingLegadoBracket = true;
              }
            }
          }
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (parenDepth == 0 && bracketDepth == 0) {
          final isCombChar = ch == 0x3E || ch == 0x2B || ch == 0x7E;
          final isWs = ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D;
          if (isCombChar || isWs) {
            final seg = selector.substring(start, i).trim();
            if (seg.isNotEmpty) {
              segments.add((combinator: currentCombinator, part: seg));
              currentCombinator = isCombChar ? String.fromCharCode(ch) : '';
              var j = i + 1;
              while (j < selector.length) {
                final nextCh = selector.codeUnitAt(j);
                if (nextCh == 0x20 ||
                    nextCh == 0x09 ||
                    nextCh == 0x0A ||
                    nextCh == 0x0D) {
                  j++;
                } else if (currentCombinator.isEmpty &&
                    (nextCh == 0x3E || nextCh == 0x2B || nextCh == 0x7E)) {
                  currentCombinator = String.fromCharCode(nextCh);
                  j++;
                } else {
                  break;
                }
              }
              start = j;
              i = j - 1;
            }
          }
        }
      }
    }

    if (!hasNonTrailingLegadoBracket) return null;
    final tail = selector.substring(start).trim();
    if (tail.isNotEmpty) {
      segments.add((combinator: currentCombinator, part: tail));
    }
    return segments.length > 1 ? segments : null;
  }
}
