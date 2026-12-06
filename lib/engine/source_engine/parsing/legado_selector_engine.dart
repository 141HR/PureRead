import 'selector/selector_cache_pool.dart';
import 'selector/selector_css_xpath_eval.dart';
import 'selector/selector_expression_lexer.dart';
import 'selector/selector_html_utils.dart';
import 'selector/selector_json_eval.dart';
import 'selector/selector_regex_template_eval.dart';
import 'selector/selector_rule_dispatch.dart';

/// Selector and rule extraction engine for JS plugins and Legado book sources.
///
/// Supports:
/// - Standard CSS selectors and `@css:` explicit CSS mode
/// - Legado default chained rules (`class.X.N@tag.Y@text`, `id.X`, `tag.X.N`,
///   `text.X`, `children`, `!index` / `!a:b`, `@text`, `@textNodes`, `@ownText`,
///   `@html`, `@all`, `@outerHtml`, `@innerHtml`, `@href`, `@src`, `@attr`)
/// - XPath (`@XPath:` / `//` / `./`)
/// - JSONPath (`$.` / `$[` / `@Json:`)
/// - All-in-one regex list rules (`:pattern` / `@regex:pattern`) with inline
///   flag translation (`(?s)`, `(?i)`, `(?m)`, `(?is)`, `(?ms)`) and `$0`..`$N`
///   capture propagation
/// - Combinators (`||`, `&&`, `%%`)
/// - Regex replacements (`##pattern##replacement` and `###` first-only)
/// - `{{...}}`, `{$. ...}`, and `<a,b>` page conditional interpolation
class LegadoSelectorEngine {
  const LegadoSelectorEngine._();

  static const int maxCachedCompiledRegexes =
      SelectorCachePool.maxCachedCompiledRegexes;
  static const int maxCachedJsonPaths = SelectorCachePool.maxCachedJsonPaths;
  static const int maxCachedDocuments = SelectorCachePool.maxCachedDocuments;

  /// Current number of cached compiled Legado regular expressions.
  static int get cachedRegexCount => SelectorCachePool.cachedRegexCount;

  /// Current number of cached parsed [JsonPath] expressions.
  static int get cachedJsonPathCount => SelectorCachePool.cachedJsonPathCount;

  /// Current number of cached parsed HTML DOM documents.
  static int get cachedHtmlDomCount => SelectorCachePool.cachedHtmlDomCount;

  /// Current number of cached decoded JSON payloads.
  static int get cachedJsonDecodeCount =>
      SelectorCachePool.cachedJsonDecodeCount;

  /// Clears selector-engine caches (intended for tests and memory trim).
  static void clearCaches() => SelectorCachePool.clearCaches();

  /// Returns `true` when [input] trims to a valid JSON object/array container.
  static bool isJsonContainer(String input) =>
      SelectorJsonEval.isJsonContainer(input);

  /// Returns `true` when [input] carries an encoded all-in-one regex match
  /// item produced by [selectElements].
  static bool isRegexMatchEnvelope(String input) =>
      SelectorRegexTemplateEval.isRegexMatchEnvelope(input);

  /// Encodes a regex match's capture groups (`$0`, `$1`, ...) into an opaque
  /// item block string for downstream field evaluation.
  static String encodeRegexMatch(List<String> groups) =>
      SelectorRegexTemplateEval.encodeRegexMatch(groups);

  /// Decodes an item block produced by an all-in-one `:regex` / `@regex:` list
  /// rule into its capture groups (`$0`, `$1`, ...), or `null` for normal HTML/JSON.
  static List<String>? decodeRegexMatch(String input) =>
      SelectorRegexTemplateEval.decodeRegexMatch(input);

  /// Returns `true` when [rule] uses all-in-one `:regex` (excluding `::`) or
  /// `@regex:` syntax.
  static bool isRegexListRule(String rule) =>
      SelectorExpressionLexer.isRegexListRule(rule);

  /// Returns `true` when [template] references capture group placeholders such
  /// as `$0`, `$1`, `$2`, or `${1}`.
  static bool containsCaptureGroupRef(String template) =>
      SelectorRegexTemplateEval.containsCaptureGroupRef(template);

  /// Expands `$0`, `$1`, ..., `${N}` capture placeholders in [template] from
  /// [groups].
  static String expandCaptureGroups(String template, List<String> groups) =>
      SelectorRegexTemplateEval.expandCaptureGroups(template, groups);

  /// Compiles a Java/PCRE-flavored Legado regex pattern into a Dart [RegExp],
  /// translating inline flag directives (`(?s)`, `(?i)`, `(?m)`, `(?is)`,
  /// `(?ms)`, etc.) into `dotAll`, `caseSensitive`, and `multiLine`.
  ///
  /// Returns `null` when [rawPattern] is empty or syntactically invalid.
  static RegExp? compileLegadoRegex(
    String rawPattern, {
    bool defaultDotAll = false,
    bool defaultMultiLine = false,
    bool defaultCaseSensitive = true,
  }) => SelectorRegexTemplateEval.compileLegadoRegex(
    rawPattern,
    defaultDotAll: defaultDotAll,
    defaultMultiLine: defaultMultiLine,
    defaultCaseSensitive: defaultCaseSensitive,
  );

  /// Evaluates [rule] against HTML or JSON [input], returning all extracted
  /// non-empty strings.
  ///
  /// When [preserveRawHtml] is `true`, `@html` / `@all` extractors preserve
  /// `<script>`/`<style>`/`<!--...-->`-stripped `innerHtml` rather than
  /// collapsing tags via [htmlToParagraphs].
  static List<String> selectValues(
    String input,
    String rule, {
    bool preserveRawHtml = false,
  }) => SelectorRuleDispatch.selectValues(
    input,
    rule,
    preserveRawHtml: preserveRawHtml,
  );

  /// Evaluates [rule] and returns a single string.
  ///
  /// When the top-level rule uses `&&`, results from all branches are joined by
  /// [joinSeparator]. Otherwise returns the first matched value (or `''`).
  static String selectOne(
    String input,
    String rule, {
    String joinSeparator = '\n',
    bool preserveRawHtml = false,
  }) => SelectorRuleDispatch.selectOne(
    input,
    rule,
    joinSeparator: joinSeparator,
    preserveRawHtml: preserveRawHtml,
  );

  /// Evaluates a list selector rule (e.g. `bookList` or `chapterList`) and
  /// returns HTML `outerHtml` snippets, JSON-encoded element strings, or
  /// capture-group envelopes for `:regex` / `@regex:` rules.
  static List<String> selectElements(String input, String listRule) =>
      SelectorRuleDispatch.selectElements(input, listRule);

  /// Convenience CSS-only helper equivalent to `selectValues`.
  static List<String> selectCss(String htmlText, String rule) =>
      selectValues(htmlText, rule);

  /// Convenience CSS-only helper returning first match or `''`.
  static String selectCssOne(String htmlText, String rule) =>
      selectOne(htmlText, rule);

  /// Selects elements matching standard [cssSelector] and returns `outerHtml`.
  static List<String> selectElementsHtml(String htmlText, String cssSelector) =>
      SelectorCssXPathEval.selectElementsHtml(htmlText, cssSelector);

  /// Evaluates an XPath expression against HTML [htmlText].
  static List<String> selectXPath(
    String htmlText,
    String expr, {
    bool preserveRawHtml = false,
  }) => SelectorCssXPathEval.selectXPath(
    htmlText,
    expr,
    preserveRawHtml: preserveRawHtml,
  );

  /// Evaluates an XPath expression returning matched element HTML strings.
  static List<String> selectXPathElements(String htmlText, String expr) =>
      SelectorCssXPathEval.selectXPathElements(htmlText, expr);

  /// Evaluates a JSONPath expression against JSON [jsonText].
  static List<String> selectJsonPath(String jsonText, String expr) =>
      SelectorJsonEval.selectJsonPath(jsonText, expr);

  /// Evaluates a JSONPath expression for list iteration, unpacking an array
  /// match so both `$.items[*]` and `$.items` yield individual JSON item
  /// strings.
  static List<String> selectJsonElements(String jsonText, String expr) =>
      SelectorJsonEval.selectJsonElements(jsonText, expr);

  /// Applies Legado `##pattern##replacement` (and trailing `###` extraction)
  /// to [text]. Supports `$0`..`$9` and `${n}` capture group substitutions.
  ///
  /// When [regexSpec] ends with `###`, authentic Legado semantics are used:
  /// only the first regex match is extracted and expanded with `replacement`
  /// (returning `''` if the pattern does not match).
  static String applyRegexSpec(String text, String regexSpec) =>
      SelectorRegexTemplateEval.applyRegexSpec(text, regexSpec);

  /// Resolves Legado `<firstPage,nextPages>` page conditionals.
  static String resolvePageConditionals(String rawTemplate, int page) =>
      SelectorRegexTemplateEval.resolvePageConditionals(rawTemplate, page);

  /// Resolves Legado `<firstPage,nextPages>` conditionals, `{{...}}` mustache
  /// expressions, and `{$.jsonPath}` inline templates.
  static String interpolateTemplate(
    String rawTemplate, {
    String? key,
    int? page,
    String? baseUrl,
    String? result,
    Map<String, String> variables = const <String, String>{},
    String? contextInput,
    String Function(String jsExpression)? jsEvaluator,
  }) => SelectorRegexTemplateEval.interpolateTemplate(
    rawTemplate,
    selectOne: selectOne,
    key: key,
    page: page,
    baseUrl: baseUrl,
    result: result,
    variables: variables,
    contextInput: contextInput,
    jsEvaluator: jsEvaluator,
  );

  /// Resolves single-brace JSONPath/selector tokens such as `/i/{$.NovelID}/`
  /// or `{@@.id@text}` without altering `{{...}}` mustache blocks.
  static String resolveSingleBraceTemplates(
    String rawTemplate, {
    required String contextInput,
  }) => SelectorRegexTemplateEval.resolveSingleBraceTemplates(
    rawTemplate,
    contextInput: contextInput,
    selectOne: selectOne,
  );

  /// Splits trailing `##pattern##replacement` out of [rule] outside quotes and
  /// brackets.
  static ({String selectorPart, String regexSpec}) splitTrailingRegex(
    String rule,
  ) => SelectorExpressionLexer.splitTrailingRegex(rule);

  /// Splits [rule] on top-level combinator [operator] (`||`, `&&`, `%%`)
  /// outside quotes and brackets.
  static List<String> splitTopLevel(String rule, String operator) =>
      SelectorExpressionLexer.splitTopLevel(rule, operator);

  /// Converts an HTML fragment into clean newline-separated paragraphs while
  /// stripping `<script>`, `<style>`, and HTML comments.
  static String htmlToParagraphs(String htmlSnippet) =>
      SelectorHtmlUtils.htmlToParagraphs(htmlSnippet);
}
