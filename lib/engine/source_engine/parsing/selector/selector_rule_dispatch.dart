import 'selector_css_xpath_eval.dart';
import 'selector_expression_lexer.dart';
import 'selector_json_eval.dart';
import 'selector_regex_template_eval.dart';

/// Dispatches single/list value and element rules across CSS, XPath, JSONPath,
/// regex lists, and combinators.
abstract final class SelectorRuleDispatch {
  static List<String> selectValues(
    String input,
    String rule, {
    bool preserveRawHtml = false,
  }) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];
    return SelectorExpressionLexer.evalCombinators<String>(
      trimmed,
      leafEval: (branch) => evaluateSingleValueRule(
        input,
        branch,
        preserveRawHtml: preserveRawHtml,
      ),
    );
  }

  static String selectOne(
    String input,
    String rule, {
    String joinSeparator = '\n',
    bool preserveRawHtml = false,
  }) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';
    final orParts = SelectorExpressionLexer.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = selectOne(
          input,
          branch,
          joinSeparator: joinSeparator,
          preserveRawHtml: preserveRawHtml,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = SelectorExpressionLexer.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = selectValues(
          input,
          branch,
          preserveRawHtml: preserveRawHtml,
        );
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    final values = selectValues(
      input,
      trimmed,
      preserveRawHtml: preserveRawHtml,
    );
    return values.isEmpty ? '' : values.first;
  }

  static List<String> selectElements(String input, String listRule) {
    final trimmed = SelectorExpressionLexer.stripLeadingDefaultPrefix(
      listRule.trim(),
    );
    if (trimmed.isEmpty) return const <String>[];
    final regexGroups = SelectorRegexTemplateEval.decodeRegexMatch(input);
    final effectiveInput = regexGroups == null
        ? input
        : (regexGroups.isEmpty ? '' : regexGroups[0]);

    if (SelectorExpressionLexer.isRegexListRule(trimmed)) {
      return selectRegexElements(effectiveInput, trimmed);
    }

    return SelectorExpressionLexer.evalCombinators<String>(
      trimmed,
      leafEval: (branch) => evaluateSingleElementRule(effectiveInput, branch),
    );
  }

  static List<String> evaluateSingleValueRule(
    String input,
    String rule, {
    bool preserveRawHtml = false,
  }) {
    final regexGroups = SelectorRegexTemplateEval.decodeRegexMatch(input);
    final effectiveInput = regexGroups == null
        ? input
        : (regexGroups.isEmpty ? '' : regexGroups[0]);
    final cleanRule = SelectorExpressionLexer.stripLeadingDefaultPrefix(rule);
    final (:selectorPart, :regexSpec) =
        SelectorExpressionLexer.splitTrailingRegex(cleanRule);

    List<String> extracted;
    if (selectorPart.isEmpty) {
      extracted = <String>[effectiveInput];
    } else if (regexGroups != null &&
        SelectorRegexTemplateEval.containsCaptureGroupRef(selectorPart)) {
      extracted = <String>[
        SelectorRegexTemplateEval.expandCaptureGroups(
          selectorPart,
          regexGroups,
        ),
      ];
    } else if (SelectorExpressionLexer.isXPathRule(selectorPart)) {
      final expr = SelectorExpressionLexer.stripPrefixCaseInsensitive(
        selectorPart,
        '@xpath:',
      );
      extracted = SelectorCssXPathEval.selectXPath(
        effectiveInput,
        expr,
        preserveRawHtml: preserveRawHtml,
      );
    } else if (SelectorExpressionLexer.isJsonPathRule(selectorPart)) {
      final expr = SelectorExpressionLexer.stripPrefixCaseInsensitive(
        selectorPart,
        '@json:',
      );
      extracted = SelectorJsonEval.selectJsonPath(effectiveInput, expr);
    } else if (selectorPart.toLowerCase().startsWith('@css:')) {
      final cssRule = selectorPart.substring(5).trim();
      extracted = SelectorCssXPathEval.evaluateCssChain(
        effectiveInput,
        cssRule,
        forceStandardCss: true,
        preserveRawHtml: preserveRawHtml,
      );
    } else {
      extracted = SelectorCssXPathEval.evaluateCssChain(
        effectiveInput,
        selectorPart,
        preserveRawHtml: preserveRawHtml,
      );
    }

    if (regexSpec.isEmpty) {
      return extracted
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
    return extracted
        .map((item) => SelectorRegexTemplateEval.applyRegexSpec(item, regexSpec))
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static List<String> selectRegexElements(String input, String rule) =>
      SelectorRegexTemplateEval.selectRegexElements(
        input,
        rule,
        selectElements: selectElements,
        evaluateSingleElementRule: evaluateSingleElementRule,
      );

  static List<String> evaluateSingleElementRule(
    String input,
    String listRule,
  ) {
    final cleanRule = SelectorExpressionLexer.stripLeadingDefaultPrefix(
      listRule,
    );
    if (SelectorExpressionLexer.isRegexListRule(cleanRule)) {
      return selectRegexElements(input, cleanRule);
    }

    final (:selectorPart, :regexSpec) =
        SelectorExpressionLexer.splitTrailingRegex(cleanRule);
    final targetRule = selectorPart.isEmpty ? cleanRule : selectorPart;

    if (SelectorExpressionLexer.isXPathRule(targetRule)) {
      final expr = SelectorExpressionLexer.stripPrefixCaseInsensitive(
        targetRule,
        '@xpath:',
      );
      return SelectorCssXPathEval.selectXPathElements(input, expr);
    }
    if (SelectorExpressionLexer.isJsonPathRule(targetRule)) {
      final expr = SelectorExpressionLexer.stripPrefixCaseInsensitive(
        targetRule,
        '@json:',
      );
      return SelectorJsonEval.selectJsonElements(input, expr);
    }

    final forceStdCss = targetRule.toLowerCase().startsWith('@css:');
    final htmlList = SelectorCssXPathEval.selectCssElements(
      input,
      targetRule,
      forceStandardCss: forceStdCss,
    );
    if (regexSpec.isEmpty) return htmlList;
    return htmlList
        .map((item) => SelectorRegexTemplateEval.applyRegexSpec(item, regexSpec))
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }
}
