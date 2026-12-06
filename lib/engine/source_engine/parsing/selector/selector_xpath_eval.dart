import 'package:html/dom.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../jsoup_css_selector.dart';
import 'selector_cache_pool.dart';
import 'selector_expression_lexer.dart';
import 'selector_html_utils.dart';
import 'selector_step_filter.dart';
import 'selector_xpath_predicate_parser.dart';

/// XPath selector evaluation including `position()` / `last()` predicate support.
abstract final class SelectorXPathEval {
  static final RegExp _xpathPositionalFuncRegex = RegExp(
    r'\b(?:position|last)\s*\(',
    caseSensitive: false,
  );
  static final RegExp _trailingXPathExtractorRegex = RegExp(
    r'^(.*?)(?:/)?@(html|text|owntext|textnodes|all|innerhtml|outerhtml)\s*$',
    caseSensitive: false,
    dotAll: true,
  );

  static List<String> selectXPath(
    String htmlText,
    String expr, {
    bool preserveRawHtml = false,
  }) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final parsed = SelectorCachePool.parseHtmlWithContext(htmlText);
      final rootNode = createXPathRootNode(parsed);
      if (rootNode == null) return const <String>[];
      final branches = SelectorExpressionLexer.splitTopLevelPipe(cleanExpr);
      final out = <String>[];
      for (final branch in branches) {
        out.addAll(
          _evaluateXPathValueBranch(
            rootNode,
            branch,
            preserveRawHtml: preserveRawHtml,
          ),
        );
      }
      return out;
    } catch (_) {
      return const <String>[];
    }
  }

  static List<String> selectXPathElements(String htmlText, String expr) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final parsed = SelectorCachePool.parseHtmlWithContext(htmlText);
      final rootNode = createXPathRootNode(parsed);
      if (rootNode == null) return const <String>[];
      final branches = SelectorExpressionLexer.splitTopLevelPipe(cleanExpr);
      final out = <String>[];
      for (final branch in branches) {
        for (final el in _evaluateXPathElementBranch(rootNode, branch)) {
          out.add(el.outerHtml);
        }
      }
      return out;
    } catch (_) {
      return const <String>[];
    }
  }

  static Element? createXPathRootNode(
    ({Document doc, bool hasHtmlTag, Element? fragmentRoot}) parsed,
  ) {
    if (parsed.hasHtmlTag) return parsed.doc.documentElement;
    return parsed.fragmentRoot ?? parsed.doc.documentElement;
  }

  static ({String path, String extractor}) _splitTrailingXPathExtractor(
    String branch,
  ) {
    final trimmed = branch.trim();
    final match = _trailingXPathExtractorRegex.firstMatch(trimmed);
    if (match == null) return (path: trimmed, extractor: '');
    final prefix = match.group(1)!.trim();
    var bracketDepth = 0;
    var inSingle = false;
    var inDouble = false;
    for (var i = 0; i < prefix.length; i++) {
      final ch = prefix.codeUnitAt(i);
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == 0x5B) {
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        }
      }
    }
    if (bracketDepth != 0) return (path: trimmed, extractor: '');
    if (prefix.endsWith('/')) {
      return (
        path: prefix.substring(0, prefix.length - 1).trim(),
        extractor: match.group(2)!,
      );
    }
    if (prefix == '.' || prefix == './') {
      return (path: '', extractor: match.group(2)!);
    }
    return (path: prefix, extractor: match.group(2)!);
  }

  static String _normalizeXPathPath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty || trimmed == '.') return '';
    if (trimmed.startsWith('.//')) return '//${trimmed.substring(3)}';
    if (trimmed.startsWith('./')) return '/${trimmed.substring(2)}';
    if (trimmed.startsWith('/')) return trimmed;
    return '/$trimmed';
  }

  static bool _containsXPathPositionalFunc(String path) =>
      _xpathPositionalFuncRegex.hasMatch(path);

  static List<String> _evaluateXPathValueBranch(
    Element rootNode,
    String rawBranch, {
    required bool preserveRawHtml,
  }) {
    final (:path, :extractor) = _splitTrailingXPathExtractor(rawBranch);
    final normalizedPath = _normalizeXPathPath(path);

    if (extractor.isNotEmpty) {
      final elements = normalizedPath.isEmpty
          ? <Element>[rootNode]
          : _evaluateNormalizedXPathElements(rootNode, normalizedPath);
      return elements
          .map(
            (el) => SelectorHtmlUtils.extractValue(
              el,
              extractor,
              preserveRawHtml: preserveRawHtml,
            ),
          )
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }

    if (normalizedPath.isEmpty) return const <String>[];
    if (_containsXPathPositionalFunc(normalizedPath)) {
      return _evaluateXPathValuesWithPositional(rootNode, normalizedPath);
    }

    final result = HtmlXPath.node(rootNode).query(normalizedPath);
    final attrs = result.attrs
        .whereType<String>()
        .map(SelectorHtmlUtils.cleanText)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (attrs.isNotEmpty) return attrs;
    return result.nodes
        .map((n) => SelectorHtmlUtils.cleanText(n.text ?? ''))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  static List<Element> _evaluateXPathElementBranch(
    Element rootNode,
    String rawBranch,
  ) {
    final normalized = _normalizeXPathPath(rawBranch);
    if (normalized.isEmpty) return <Element>[rootNode];
    return _evaluateNormalizedXPathElements(rootNode, normalized);
  }

  static List<Element> _evaluateNormalizedXPathElements(
    Element rootNode,
    String normalizedPath,
  ) {
    if (_containsXPathPositionalFunc(normalizedPath)) {
      return _queryXPathElementsWithPositional(rootNode, normalizedPath);
    }
    final result = HtmlXPath.node(rootNode).query(normalizedPath);
    final out = <Element>[];
    for (final xNode in result.nodes) {
      final domNode = xNode.node;
      if (domNode is Element) {
        out.add(domNode);
      }
    }
    return out;
  }

  static List<({bool descendant, String step})> _splitXPathSteps(String path) {
    final steps = <({bool descendant, String step})>[];
    var i = 0;
    while (i < path.length) {
      var descendant = false;
      if (path.startsWith('//', i)) {
        descendant = true;
        i += 2;
      } else if (path[i] == '/') {
        i++;
      }
      if (i >= path.length) break;

      final start = i;
      var bracketDepth = 0;
      var inSingle = false;
      var inDouble = false;
      while (i < path.length) {
        final ch = path.codeUnitAt(i);
        if (ch == 0x27 && !inDouble) {
          inSingle = !inSingle;
        } else if (ch == 0x22 && !inSingle) {
          inDouble = !inDouble;
        } else if (!inSingle && !inDouble) {
          if (ch == 0x5B) {
            bracketDepth++;
          } else if (ch == 0x5D && bracketDepth > 0) {
            bracketDepth--;
          } else if (ch == 0x2F && bracketDepth == 0) {
            break;
          }
        }
        i++;
      }
      final seg = path.substring(start, i).trim();
      if (seg.isNotEmpty) {
        steps.add((descendant: descendant, step: seg));
      }
    }
    return steps;
  }

  static ({String baseStep, List<String> posPredicates})
  _extractXPathPosPredicates(String rawStep) {
    final baseBuf = StringBuffer();
    final posPredicates = <String>[];
    var i = 0;
    var inSingle = false;
    var inDouble = false;
    while (i < rawStep.length) {
      final ch = rawStep.codeUnitAt(i);
      if (ch == 0x27 && !inDouble) {
        inSingle = !inSingle;
        baseBuf.writeCharCode(ch);
        i++;
      } else if (ch == 0x22 && !inSingle) {
        inDouble = !inDouble;
        baseBuf.writeCharCode(ch);
        i++;
      } else if (!inSingle && !inDouble && ch == 0x5B) {
        final close = SelectorStepFilterParser.findCloseBracket(rawStep, i);
        if (close == -1) {
          baseBuf.write(rawStep.substring(i));
          break;
        }
        final predContent = rawStep.substring(i + 1, close).trim();
        if (_containsXPathPositionalFunc(predContent)) {
          posPredicates.add(predContent);
        } else {
          baseBuf.write(rawStep.substring(i, close + 1));
        }
        i = close + 1;
      } else {
        baseBuf.writeCharCode(ch);
        i++;
      }
    }
    return (baseStep: baseBuf.toString().trim(), posPredicates: posPredicates);
  }

  static List<Element> _queryXPathElementsWithPositional(
    Element rootNode,
    String normalizedPath,
  ) {
    final steps = _splitXPathSteps(normalizedPath);
    if (steps.isEmpty) return const <Element>[];
    var current = <Element>[rootNode];

    for (final s in steps) {
      final (:baseStep, :posPredicates) = _extractXPathPosPredicates(s.step);
      if (baseStep.isEmpty) return const <Element>[];
      final prefix = s.descendant ? '//' : '/';
      final next = <Element>[];
      final seen = Set<Element>.identity();

      for (final parentEl in current) {
        final result = HtmlXPath.node(parentEl).query('$prefix$baseStep');
        var candidates = <Element>[];
        for (final xNode in result.nodes) {
          final domNode = xNode.node;
          if (domNode is Element) candidates.add(domNode);
        }
        for (final pred in posPredicates) {
          if (candidates.isEmpty) break;
          final total = candidates.length;
          final filtered = <Element>[];
          for (var idx = 0; idx < total; idx++) {
            if (XPathPosPredParser.evalPositionalPredicate(
              pred,
              idx + 1,
              total,
            )) {
              filtered.add(candidates[idx]);
            }
          }
          candidates = filtered;
        }
        for (final el in candidates) {
          if (seen.add(el)) next.add(el);
        }
      }
      current = next;
      if (current.isEmpty) return const <Element>[];
    }
    return current;
  }

  static List<String> _evaluateXPathValuesWithPositional(
    Element rootNode,
    String normalizedPath,
  ) {
    final steps = _splitXPathSteps(normalizedPath);
    if (steps.isEmpty) return const <String>[];
    final last = steps.last;
    if (last.step.startsWith('@') ||
        last.step == 'text()' ||
        last.step == 'string()') {
      final parentSteps = steps.sublist(0, steps.length - 1);
      final els = parentSteps.isEmpty
          ? <Element>[rootNode]
          : _queryXPathElementsWithPositional(
              rootNode,
              parentSteps
                  .map((s) => '${s.descendant ? '//' : '/'}${s.step}')
                  .join(),
            );
      if (last.step.startsWith('@')) {
        final attrName = last.step.substring(1).trim();
        return els
            .map(
              (el) => SelectorHtmlUtils.cleanText(
                JsoupCssSelector.findAttributeValue(el, attrName) ?? '',
              ),
            )
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      if (last.descendant) {
        return els
            .expand((el) => HtmlXPath.node(el).query('//text()').nodes)
            .map((n) => SelectorHtmlUtils.cleanText(n.text ?? ''))
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      return els
          .map((el) => SelectorHtmlUtils.cleanText(el.text))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }

    return _queryXPathElementsWithPositional(rootNode, normalizedPath)
        .map((el) => SelectorHtmlUtils.cleanText(el.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }
}
