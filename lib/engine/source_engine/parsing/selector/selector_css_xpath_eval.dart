import 'package:html/dom.dart';

import '../jsoup_css_selector.dart';
import 'selector_cache_pool.dart';
import 'selector_expression_lexer.dart';
import 'selector_html_utils.dart';
import 'selector_step_filter.dart';
import 'selector_xpath_eval.dart';

/// CSS, Legado chained `@` selector, Jsoup bridge, and XPath evaluation.
abstract final class SelectorCssXPathEval {
  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');

  static List<String> selectElementsHtml(String htmlText, String cssSelector) {
    final parsed = SelectorCachePool.parseHtmlWithContext(htmlText);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];
    final queryRoot =
        (!parsed.hasHtmlTag &&
            SelectorExpressionLexer.startsWithCombinator(cssSelector))
        ? (parsed.fragmentRoot ?? root)
        : root;
    return querySelectorSafe(
      queryRoot,
      cssSelector,
    ).map((e) => e.outerHtml).toList(growable: false);
  }

  static List<String> selectXPath(
    String htmlText,
    String expr, {
    bool preserveRawHtml = false,
  }) => SelectorXPathEval.selectXPath(
    htmlText,
    expr,
    preserveRawHtml: preserveRawHtml,
  );

  static List<String> selectXPathElements(String htmlText, String expr) =>
      SelectorXPathEval.selectXPathElements(htmlText, expr);

  static List<String> selectCssElements(
    String htmlText,
    String targetRule, {
    required bool forceStandardCss,
  }) {
    final effective = forceStandardCss
        ? targetRule.substring(5).trim()
        : targetRule;

    final parsed = SelectorCachePool.parseHtmlWithContext(htmlText);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];

    final parts = SelectorExpressionLexer.splitAtSteps(effective);
    if (parts.isEmpty) return const <String>[];

    var currentNodes = <Element>[
      if (!parsed.hasHtmlTag &&
          SelectorExpressionLexer.startsWithCombinator(parts.first))
        parsed.fragmentRoot ?? root
      else
        root,
    ];
    for (final step in parts) {
      currentNodes = applyElementStep(
        currentNodes,
        step,
        forceStandardCss: forceStandardCss,
      );
      if (currentNodes.isEmpty) return const <String>[];
    }

    return currentNodes.map((e) => e.outerHtml).toList(growable: false);
  }

  static List<String> evaluateCssChain(
    String htmlText,
    String rule, {
    bool forceStandardCss = false,
    bool preserveRawHtml = false,
  }) {
    final parsed = SelectorCachePool.parseHtmlWithContext(htmlText);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];

    final parts = SelectorExpressionLexer.splitAtSteps(rule);
    if (parts.isEmpty) return const <String>[];

    var extractor = 'text';
    var selectorParts = parts;

    if (parts.length == 1) {
      if (SelectorHtmlUtils.knownExtractors.contains(
        parts.first.toLowerCase(),
      )) {
        extractor = parts.first;
        selectorParts = const <String>[];
      }
    } else {
      final last = parts.last;
      if (SelectorHtmlUtils.isLikelyExtractorToken(last)) {
        extractor = last;
        selectorParts = parts.sublist(0, parts.length - 1);
      }
    }

    var currentNodes = <Element>[
      if (selectorParts.isNotEmpty &&
          !parsed.hasHtmlTag &&
          SelectorExpressionLexer.startsWithCombinator(selectorParts.first))
        parsed.fragmentRoot ?? root
      else
        root,
    ];
    for (var i = 0; i < selectorParts.length; i++) {
      final step = selectorParts[i];
      final nextNodes = applyElementStep(
        currentNodes,
        step,
        forceStandardCss: forceStandardCss,
      );

      if (nextNodes.isEmpty &&
          i == selectorParts.length - 1 &&
          extractor == 'text' &&
          SelectorHtmlUtils.isPlainIdentifier(step) &&
          currentNodes.any(
            (el) => JsoupCssSelector.findAttributeValue(el, step) != null,
          )) {
        extractor = step;
        break;
      }

      currentNodes = nextNodes;
      if (currentNodes.isEmpty) return const <String>[];
    }

    if (selectorParts.isEmpty &&
        currentNodes.length == 1 &&
        identical(currentNodes.first, root)) {
      final fragRoot = parsed.fragmentRoot;
      final body = parsed.doc.body;
      final extLower = extractor.toLowerCase();
      if (!parsed.hasHtmlTag && body != null) {
        if (fragRoot != null &&
            fragRoot != body &&
            (SelectorHtmlUtils.commonAttributes.contains(extLower) ||
                extLower == 'owntext' ||
                extLower == 'textnodes')) {
          currentNodes = <Element>[fragRoot];
        } else {
          currentNodes = <Element>[fragRoot ?? body];
          if (currentNodes.first != body &&
              body.children.length == 1 &&
              extLower == 'html') {
            currentNodes = <Element>[body];
          }
        }
      }
    }

    return currentNodes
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

  static List<Element> applyElementStep(
    List<Element> currentNodes,
    String rawStep, {
    required bool forceStandardCss,
  }) {
    final nextNodes = <Element>[];
    if (forceStandardCss) {
      for (final node in currentNodes) {
        nextNodes.addAll(querySelectorSafe(node, rawStep));
      }
      return nextNodes;
    }

    final stepSpec = SelectorStepFilterParser.parseLegadoStep(rawStep);
    for (final node in currentNodes) {
      var matched = querySingleLegadoSelector(node, stepSpec.selector);
      for (final filter in stepSpec.filters) {
        if (matched.isEmpty) break;
        matched = filter.apply<Element>(matched);
      }
      nextNodes.addAll(matched);
    }
    return nextNodes;
  }

  static List<Element> querySingleLegadoSelector(
    Element node,
    String selector,
  ) {
    final trimmed = selector.trim();
    if (trimmed.isEmpty) return <Element>[node];

    if (trimmed == 'children') {
      return List<Element>.of(node.children);
    }

    if (trimmed.startsWith('text.')) {
      final needle = trimmed.substring(5);
      if (needle.isEmpty) return const <Element>[];
      final allDescendants = node.querySelectorAll('*');
      final ownMatches = <Element>[];
      for (final el in allDescendants) {
        if (SelectorHtmlUtils.directText(el).contains(needle)) {
          ownMatches.add(el);
        }
      }
      if (ownMatches.isNotEmpty) return ownMatches;
      if (node.localName != 'html' &&
          SelectorHtmlUtils.directText(node).contains(needle)) {
        return <Element>[node];
      }
      final fullMatches = allDescendants
          .where((el) => el.text.contains(needle))
          .toList(growable: false);
      if (fullMatches.isNotEmpty) return fullMatches;
      if (node.localName != 'html' && node.text.contains(needle)) {
        return <Element>[node];
      }
      return const <Element>[];
    }

    if (trimmed.startsWith('class.')) {
      final classes = trimmed
          .substring(6)
          .trim()
          .split(_whitespaceSplitRegex)
          .where((c) => c.isNotEmpty)
          .toList(growable: false);
      if (classes.isEmpty) return const <Element>[];
      final css = classes
          .map((c) => '.${SelectorHtmlUtils.escapeCssIdentIfNeeded(c)}')
          .join();
      return _querySelectorWithEmbeddedBrackets(node, css);
    }

    if (trimmed.startsWith('id.')) {
      final idValue = trimmed.substring(3).trim();
      if (idValue.isEmpty) return const <Element>[];
      final escaped = idValue.replaceAll('"', r'\"');
      return _querySelectorWithEmbeddedBrackets(node, '[id="$escaped"]');
    }

    if (trimmed.startsWith('tag.')) {
      final tagSelector = trimmed.substring(4).trim();
      if (tagSelector.isEmpty) return const <Element>[];
      return _querySelectorWithEmbeddedBrackets(node, tagSelector);
    }

    return _querySelectorWithEmbeddedBrackets(node, trimmed);
  }

  static List<Element> _querySelectorWithEmbeddedBrackets(
    Element node,
    String selector,
  ) {
    final segments = SelectorStepFilterParser.splitEmbeddedLegadoCombinators(
      selector,
    );
    if (segments == null) {
      return querySelectorSafe(node, selector);
    }
    var current = <Element>[node];
    for (final seg in segments) {
      final stepSpec = SelectorStepFilterParser.parseLegadoStep(seg.part);
      final query = seg.combinator.isEmpty
          ? stepSpec.selector
          : '${seg.combinator}${stepSpec.selector}';
      final next = <Element>[];
      for (final root in current) {
        var matched = querySelectorSafe(root, query);
        for (final filter in stepSpec.filters) {
          if (matched.isEmpty) break;
          matched = filter.apply<Element>(matched);
        }
        next.addAll(matched);
      }
      current = next;
      if (current.isEmpty) return const <Element>[];
    }
    return current;
  }

  static List<Element> querySelectorSafe(Element node, String selector) {
    final trimmed = selector.trim();
    if (trimmed.isEmpty) return <Element>[node];
    return JsoupCssSelector.select(
      node,
      trimmed,
      includeRoot: node.localName == 'html',
    );
  }
}
