import 'dart:collection';
import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'jsoup_css_selector.dart';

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

  static const int maxCachedCompiledRegexes = 256;
  static const int maxCachedJsonPaths = 256;
  static const int maxCachedDocuments = 32;
  static const int _maxSingleCachedDocumentChars = 1024 * 1024;
  static const int _maxTotalCachedDocumentChars = 4 * 1024 * 1024;

  static final _BoundedEngineLruCache<(String, bool, bool, bool), RegExp?>
  _compiledRegexCache =
      _BoundedEngineLruCache<(String, bool, bool, bool), RegExp?>(
        maxCachedCompiledRegexes,
      );

  static final _BoundedEngineLruCache<String, JsonPath?> _jsonPathCache =
      _BoundedEngineLruCache<String, JsonPath?>(maxCachedJsonPaths);

  static final _ByteBoundedEngineLruCache<String, _CachedHtmlContext>
  _htmlDomCache = _ByteBoundedEngineLruCache<String, _CachedHtmlContext>(
    maxEntries: maxCachedDocuments,
    maxTotalChars: _maxTotalCachedDocumentChars,
    sizeOf: (_CachedHtmlContext entry) => entry.charLength,
  );

  static final _ByteBoundedEngineLruCache<String, _CachedJsonValue>
  _jsonDecodeCache = _ByteBoundedEngineLruCache<String, _CachedJsonValue>(
    maxEntries: maxCachedDocuments,
    maxTotalChars: _maxTotalCachedDocumentChars,
    sizeOf: (_CachedJsonValue entry) => entry.charLength,
  );

  /// Current number of cached compiled Legado regular expressions.
  static int get cachedRegexCount => _compiledRegexCache.length;

  /// Current number of cached parsed [JsonPath] expressions.
  static int get cachedJsonPathCount => _jsonPathCache.length;

  /// Current number of cached parsed HTML DOM documents.
  static int get cachedHtmlDomCount => _htmlDomCache.length;

  /// Current number of cached decoded JSON payloads.
  static int get cachedJsonDecodeCount => _jsonDecodeCache.length;

  /// Clears selector-engine caches (intended for tests and memory trim).
  static void clearCaches() {
    _compiledRegexCache.clear();
    _jsonPathCache.clear();
    _htmlDomCache.clear();
    _jsonDecodeCache.clear();
  }

  /// Returns `true` when [input] trims to a valid JSON object/array container.
  static bool isJsonContainer(String input) {
    final trimmed = input.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return false;
    final entry = _decodeJsonCached(trimmed);
    return entry.valid && (entry.value is Map || entry.value is List);
  }

  static const String _regexMatchEnvelopePrefix = '\u0000__LEGADO_REGEX_MATCH__:';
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
  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');
  static final RegExp _trailingDotColonIndexRegex = RegExp(
    r'^(.*)\.(-?\d+(?::-?\d+)+)$',
  );
  static final RegExp _trailingDotIndexRegex = RegExp(r'^(.*)\.(-?\d+)$');
  static final RegExp _discreteIndexSplitRegex = RegExp(r'[:,\s]+');
  static final RegExp _plainIdentifierRegex = RegExp(
    r'^[a-zA-Z_][a-zA-Z0-9_-]*$',
  );
  static final RegExp _htmlCommentRegex = RegExp(
    r'<!--[\s\S]*?-->',
    caseSensitive: false,
  );
  static final RegExp _scriptTagRegex = RegExp(
    r'<script[\s\S]*?</script>',
    caseSensitive: false,
  );
  static final RegExp _styleTagRegex = RegExp(
    r'<style[\s\S]*?</style>',
    caseSensitive: false,
  );
  static final RegExp _brTagRegex = RegExp(
    r'<br\s*/?>',
    caseSensitive: false,
  );
  static final RegExp _blockCloseTagRegex = RegExp(
    r'</(p|div|li|h[1-6]|tr)\s*>',
    caseSensitive: false,
  );
  static final RegExp _pDivOpenTagRegex = RegExp(
    r'<(p|div)[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _anyHtmlTagRegex = RegExp(r'<[^>]+>');
  static final RegExp _numericHtmlEntityRegex = RegExp(
    r'&#(x?[0-9a-fA-F]+);',
  );
  static final RegExp _inlineSpaceCollapseRegex = RegExp(r'[ \t\r\f]+');
  static final RegExp _excessBlankLinesRegex = RegExp(r'\n{3,}');
  static final RegExp _xpathPositionalFuncRegex = RegExp(
    r'\b(?:position|last)\s*\(',
    caseSensitive: false,
  );
  static final RegExp _bareRelativeXPathRegex = RegExp(
    r'^(?:[a-zA-Z_*][\w-]*(?:\[[^\]]*\])?)(?:/(?:[a-zA-Z_*][\w-]*(?:\[[^\]]*\])?|@[a-zA-Z_-]+|text\(\)|string\(\)))+$',
  );
  static final RegExp _cssIdentRegex = RegExp(r'^[a-zA-Z_-][a-zA-Z0-9_-]*$');

  /// Returns `true` when [input] carries an encoded all-in-one regex match
  /// item produced by [selectElements].
  static bool isRegexMatchEnvelope(String input) =>
      input.startsWith(_regexMatchEnvelopePrefix);

  /// Encodes a regex match's capture groups (`$0`, `$1`, ...) into an opaque
  /// item block string for downstream field evaluation.
  static String encodeRegexMatch(List<String> groups) =>
      '$_regexMatchEnvelopePrefix${jsonEncode(groups)}';

  /// Decodes an item block produced by an all-in-one `:regex` / `@regex:` list
  /// rule into its capture groups (`$0`, `$1`, ...), or `null` for normal HTML/JSON.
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

  /// Returns `true` when [rule] uses all-in-one `:regex` (excluding `::`) or
  /// `@regex:` syntax.
  static bool isRegexListRule(String rule) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.toLowerCase().startsWith('@regex:')) return true;
    return trimmed.startsWith(':') && !trimmed.startsWith('::');
  }

  /// Returns `true` when [template] references capture group placeholders such
  /// as `$0`, `$1`, `$2`, or `${1}`.
  static bool containsCaptureGroupRef(String template) =>
      _captureGroupRefRegex.hasMatch(template);

  /// Expands `$0`, `$1`, ..., `${N}` capture placeholders in [template] from
  /// [groups].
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
  }) {
    if (rawPattern.isEmpty) return null;
    final key = (
      rawPattern,
      defaultDotAll,
      defaultMultiLine,
      defaultCaseSensitive,
    );
    return _compiledRegexCache.getOrPut(key, () {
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

  static const Set<String> _knownExtractors = <String>{
    'text',
    'textnodes',
    'owntext',
    'html',
    'all',
    'outerhtml',
    'innerhtml',
    'href',
    'src',
  };

  static const Set<String> _commonAttributes = <String>{
    'href',
    'src',
    'data-src',
    'data-original',
    'data-url',
    'content',
    'value',
    'alt',
    'action',
    'onclick',
    'placeholder',
    'url',
    'target',
    'rel',
    'type',
  };

  static const Set<String> _htmlTagNames = <String>{
    'a',
    'p',
    'div',
    'span',
    'li',
    'ul',
    'ol',
    'dl',
    'dt',
    'dd',
    'tr',
    'td',
    'th',
    'tbody',
    'thead',
    'tfoot',
    'table',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'em',
    'strong',
    'i',
    'b',
    'u',
    's',
    'small',
    'big',
    'img',
    'br',
    'hr',
    'body',
    'head',
    'section',
    'article',
    'header',
    'footer',
    'nav',
    'main',
    'aside',
    'pre',
    'code',
    'blockquote',
    'form',
    'label',
    'input',
    'select',
    'option',
    'button',
    'font',
    'center',
    'cite',
  };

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
  }) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];
    return _evalCombinators<String>(
      trimmed,
      leafEval: (branch) => _evaluateSingleValueRule(
        input,
        branch,
        preserveRawHtml: preserveRawHtml,
      ),
    );
  }

  /// Evaluates [rule] and returns a single string.
  ///
  /// When the top-level rule uses `&&`, results from all branches are joined by
  /// [joinSeparator]. Otherwise returns the first matched value (or `''`).
  static String selectOne(
    String input,
    String rule, {
    String joinSeparator = '\n',
    bool preserveRawHtml = false,
  }) {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';
    final orParts = splitTopLevel(trimmed, '||');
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

    final andParts = splitTopLevel(trimmed, '&&');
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

  /// Evaluates a list selector rule (e.g. `bookList` or `chapterList`) and
  /// returns HTML `outerHtml` snippets, JSON-encoded element strings, or
  /// capture-group envelopes for `:regex` / `@regex:` rules.
  static List<String> selectElements(String input, String listRule) {
    final trimmed = _stripLeadingDefaultPrefix(listRule.trim());
    if (trimmed.isEmpty) return const <String>[];
    final regexGroups = decodeRegexMatch(input);
    final effectiveInput = regexGroups == null
        ? input
        : (regexGroups.isEmpty ? '' : regexGroups[0]);

    if (isRegexListRule(trimmed)) {
      return _selectRegexElements(effectiveInput, trimmed);
    }

    return _evalCombinators<String>(
      trimmed,
      leafEval: (branch) => _evaluateSingleElementRule(effectiveInput, branch),
    );
  }

  /// Convenience CSS-only helper equivalent to `selectValues`.
  static List<String> selectCss(String htmlText, String rule) =>
      selectValues(htmlText, rule);

  /// Convenience CSS-only helper returning first match or `''`.
  static String selectCssOne(String htmlText, String rule) =>
      selectOne(htmlText, rule);

  /// Selects elements matching standard [cssSelector] and returns `outerHtml`.
  static List<String> selectElementsHtml(String htmlText, String cssSelector) {
    final parsed = _parseHtmlWithContext(htmlText);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];
    final queryRoot = (!parsed.hasHtmlTag && _startsWithCombinator(cssSelector))
        ? (parsed.fragmentRoot ?? root)
        : root;
    return _querySelectorSafe(queryRoot, cssSelector)
        .map((e) => e.outerHtml)
        .toList(growable: false);
  }

  /// Evaluates an XPath expression against HTML [htmlText].
  static List<String> selectXPath(
    String htmlText,
    String expr, {
    bool preserveRawHtml = false,
  }) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final parsed = _parseHtmlWithContext(htmlText);
      final rootNode = _createXPathRootNode(parsed);
      if (rootNode == null) return const <String>[];
      final branches = _splitTopLevelPipe(cleanExpr);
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

  /// Evaluates an XPath expression returning matched element HTML strings.
  static List<String> selectXPathElements(String htmlText, String expr) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final parsed = _parseHtmlWithContext(htmlText);
      final rootNode = _createXPathRootNode(parsed);
      if (rootNode == null) return const <String>[];
      final branches = _splitTopLevelPipe(cleanExpr);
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

  static _CachedJsonValue _decodeJsonCached(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      return const _CachedJsonValue(valid: false, value: null, charLength: 0);
    }
    if (trimmed.length > _maxSingleCachedDocumentChars) {
      try {
        return _CachedJsonValue(
          valid: true,
          value: jsonDecode(trimmed),
          charLength: trimmed.length,
        );
      } catch (_) {
        return const _CachedJsonValue(
          valid: false,
          value: null,
          charLength: 0,
        );
      }
    }
    return _jsonDecodeCache.getOrPut(trimmed, () {
      try {
        return _CachedJsonValue(
          valid: true,
          value: jsonDecode(trimmed),
          charLength: trimmed.length,
        );
      } catch (_) {
        return _CachedJsonValue(
          valid: false,
          value: null,
          charLength: trimmed.length,
        );
      }
    });
  }

  static JsonPath? _compileJsonPathCached(String cleanExpr) {
    return _jsonPathCache.getOrPut(cleanExpr, () {
      try {
        return JsonPath(cleanExpr);
      } catch (_) {
        return null;
      }
    });
  }

  /// Evaluates a JSONPath expression against JSON [jsonText].
  static List<String> selectJsonPath(String jsonText, String expr) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final jsonEntry = _decodeJsonCached(jsonText);
      if (!jsonEntry.valid) return const <String>[];
      final path = _compileJsonPathCached(cleanExpr);
      if (path == null) return const <String>[];
      final out = <String>[];
      for (final value in path.readValues(jsonEntry.value)) {
        if (value == null) continue;
        if (value is String) {
          if (value.isNotEmpty) out.add(value);
        } else if (value is num || value is bool) {
          out.add(value.toString());
        } else {
          out.add(jsonEncode(value));
        }
      }
      return out;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Evaluates a JSONPath expression for list iteration, unpacking an array
  /// match so both `$.items[*]` and `$.items` yield individual JSON item
  /// strings.
  static List<String> selectJsonElements(String jsonText, String expr) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final jsonEntry = _decodeJsonCached(jsonText);
      if (!jsonEntry.valid) return const <String>[];
      final path = _compileJsonPathCached(cleanExpr);
      if (path == null) return const <String>[];
      final rawMatches = path
          .readValues(jsonEntry.value)
          .toList(growable: false);
      final out = <String>[];
      if (rawMatches.length == 1 && rawMatches.first is List<Object?>) {
        final list = rawMatches.first as List<Object?>;
        for (final item in list) {
          if (item != null) {
            out.add(item is String ? item : jsonEncode(item));
          }
        }
        return out;
      }
      for (final item in rawMatches) {
        if (item != null) {
          out.add(item is String ? item : jsonEncode(item));
        }
      }
      return out;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Applies Legado `##pattern##replacement` (and trailing `###` extraction)
  /// to [text]. Supports `$0`..`$9` and `${n}` capture group substitutions.
  ///
  /// When [regexSpec] ends with `###`, authentic Legado semantics are used:
  /// only the first regex match is extracted and expanded with `replacement`
  /// (returning `''` if the pattern does not match).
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

  /// Resolves Legado `<firstPage,nextPages>` page conditionals.
  static String resolvePageConditionals(String rawTemplate, int page) {
    if (!rawTemplate.contains('<') || !rawTemplate.contains(',')) {
      return rawTemplate;
    }
    if (rawTemplate.trimLeft().toLowerCase().startsWith('data:')) {
      return rawTemplate;
    }
    return rawTemplate.replaceAllMapped(_pageConditionalRegex, (m) {
      final first = m.group(1) ?? '';
      // Avoid rewriting HTML open tags like `<a href="data:...,...">`.
      if (_htmlOpenTagWithAttrRegex.hasMatch(first.trimLeft())) {
        return m.group(0)!;
      }
      final rest = m.group(2) ?? '';
      return page <= 1 ? first : rest;
    });
  }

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
  }) {
    var out = rawTemplate;

    if (page != null) {
      out = resolvePageConditionals(out, page);
    }

    // Resolve `{{...}}` mustache templates.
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
          final k = _stripQuotes(trimmed.substring(9, trimmed.length - 1));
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

    // Resolve single-brace JSONPath/selector tokens such as `/i/{$.NovelID}/`.
    if (contextInput != null) {
      out = resolveSingleBraceTemplates(out, contextInput: contextInput);
    }

    return out;
  }

  /// Resolves single-brace JSONPath/selector tokens such as `/i/{$.NovelID}/`
  /// or `{@@.id@text}` without altering `{{...}}` mustache blocks.
  static String resolveSingleBraceTemplates(
    String rawTemplate, {
    required String contextInput,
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

  static List<T> _evalCombinators<T>(
    String rule, {
    required List<T> Function(String branch) leafEval,
  }) {
    final orParts = splitTopLevel(rule, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = _evalCombinators<T>(part, leafEval: leafEval);
        if (res.isNotEmpty) return res;
      }
      return <T>[];
    }

    final andParts = splitTopLevel(rule, '&&');
    if (andParts.length > 1) {
      final combined = <T>[];
      for (final part in andParts) {
        combined.addAll(_evalCombinators<T>(part, leafEval: leafEval));
      }
      return combined;
    }

    final zipParts = splitTopLevel(rule, '%%');
    if (zipParts.length > 1) {
      final lists = zipParts
          .map((part) => _evalCombinators<T>(part, leafEval: leafEval))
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
          if (i < list.length) {
            zipped.add(list[i]);
          }
        }
      }
      return zipped;
    }

    return leafEval(rule.trim());
  }

  static List<String> _evaluateSingleValueRule(
    String input,
    String rule, {
    bool preserveRawHtml = false,
  }) {
    final regexGroups = decodeRegexMatch(input);
    final effectiveInput = regexGroups == null
        ? input
        : (regexGroups.isEmpty ? '' : regexGroups[0]);
    final cleanRule = _stripLeadingDefaultPrefix(rule);
    final (:selectorPart, :regexSpec) = splitTrailingRegex(cleanRule);

    List<String> extracted;
    if (selectorPart.isEmpty) {
      extracted = <String>[effectiveInput];
    } else if (regexGroups != null && containsCaptureGroupRef(selectorPart)) {
      extracted = <String>[expandCaptureGroups(selectorPart, regexGroups)];
    } else if (_isXPathRule(selectorPart)) {
      final expr = _stripPrefixCaseInsensitive(selectorPart, '@xpath:');
      extracted = selectXPath(
        effectiveInput,
        expr,
        preserveRawHtml: preserveRawHtml,
      );
    } else if (_isJsonPathRule(selectorPart)) {
      final expr = _stripPrefixCaseInsensitive(selectorPart, '@json:');
      extracted = selectJsonPath(effectiveInput, expr);
    } else if (selectorPart.toLowerCase().startsWith('@css:')) {
      final cssRule = selectorPart.substring(5).trim();
      extracted = _evaluateCssChain(
        effectiveInput,
        cssRule,
        forceStandardCss: true,
        preserveRawHtml: preserveRawHtml,
      );
    } else {
      extracted = _evaluateCssChain(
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
        .map((item) => applyRegexSpec(item, regexSpec))
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static List<String> _selectRegexElements(String input, String rule) {
    final orParts = _splitRegexCombinator(rule, '||');
    if (orParts.length > 1) {
      for (var i = 0; i < orParts.length; i++) {
        final branch = orParts[i].trim();
        final effectiveBranch = (i > 0 && !_hasExplicitModePrefix(branch))
            ? '@regex:$branch'
            : branch;
        final res = selectElements(input, effectiveBranch);
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final zipParts = _splitRegexCombinator(rule, '%%');
    if (zipParts.length > 1) {
      return _evalCombinators<String>(
        rule,
        leafEval: (branch) => _evaluateSingleElementRule(input, branch),
      );
    }

    final rawBody = _stripRegexListPrefix(rule);
    final andParts = _splitRegexCombinator(rawBody, '&&');
    if (andParts.length > 1) {
      final hasExplicitSubMode = andParts
          .skip(1)
          .any((p) => _hasExplicitModePrefix(p.trim()));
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

  static String _stripRegexListPrefix(String rule) {
    final trimmed = rule.trim();
    if (trimmed.toLowerCase().startsWith('@regex:')) {
      return trimmed.substring(7).trim();
    }
    if (trimmed.startsWith(':') && !trimmed.startsWith('::')) {
      return trimmed.substring(1);
    }
    return trimmed;
  }

  static bool _hasExplicitModePrefix(String branch) {
    final lower = branch.toLowerCase();
    return isRegexListRule(branch) ||
        lower.startsWith('@css:') ||
        _isXPathRule(branch) ||
        _isJsonPathRule(branch);
  }

  static List<String> _evaluateSingleElementRule(
    String input,
    String listRule,
  ) {
    final cleanRule = _stripLeadingDefaultPrefix(listRule);
    if (isRegexListRule(cleanRule)) {
      return _selectRegexElements(input, cleanRule);
    }

    final (:selectorPart, :regexSpec) = splitTrailingRegex(cleanRule);
    final targetRule = selectorPart.isEmpty ? cleanRule : selectorPart;

    if (_isXPathRule(targetRule)) {
      final expr = _stripPrefixCaseInsensitive(targetRule, '@xpath:');
      return selectXPathElements(input, expr);
    }
    if (_isJsonPathRule(targetRule)) {
      final expr = _stripPrefixCaseInsensitive(targetRule, '@json:');
      return selectJsonElements(input, expr);
    }

    final forceStdCss = targetRule.toLowerCase().startsWith('@css:');
    final effective = forceStdCss ? targetRule.substring(5).trim() : targetRule;

    final parsed = _parseHtmlWithContext(input);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];

    final parts = _splitAtSteps(effective);
    if (parts.isEmpty) return const <String>[];

    var currentNodes = <Element>[
      if (!parsed.hasHtmlTag && _startsWithCombinator(parts.first))
        parsed.fragmentRoot ?? root
      else
        root,
    ];
    for (final step in parts) {
      currentNodes = _applyElementStep(
        currentNodes,
        step,
        forceStandardCss: forceStdCss,
      );
      if (currentNodes.isEmpty) return const <String>[];
    }

    final htmlList = currentNodes
        .map((e) => e.outerHtml)
        .toList(growable: false);
    if (regexSpec.isEmpty) return htmlList;
    return htmlList
        .map((item) => applyRegexSpec(item, regexSpec))
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static List<String> _evaluateCssChain(
    String htmlText,
    String rule, {
    bool forceStandardCss = false,
    bool preserveRawHtml = false,
  }) {
    final parsed = _parseHtmlWithContext(htmlText);
    final root = parsed.doc.documentElement;
    if (root == null) return const <String>[];

    final parts = _splitAtSteps(rule);
    if (parts.isEmpty) return const <String>[];

    var extractor = 'text';
    var selectorParts = parts;

    if (parts.length == 1) {
      if (_knownExtractors.contains(parts.first.toLowerCase())) {
        extractor = parts.first;
        selectorParts = const <String>[];
      }
    } else {
      final last = parts.last;
      if (_isLikelyExtractorToken(last)) {
        extractor = last;
        selectorParts = parts.sublist(0, parts.length - 1);
      }
    }

    var currentNodes = <Element>[
      if (selectorParts.isNotEmpty &&
          !parsed.hasHtmlTag &&
          _startsWithCombinator(selectorParts.first))
        parsed.fragmentRoot ?? root
      else
        root,
    ];
    for (var i = 0; i < selectorParts.length; i++) {
      final step = selectorParts[i];
      final nextNodes = _applyElementStep(
        currentNodes,
        step,
        forceStandardCss: forceStandardCss,
      );

      // Disambiguate ambiguous final token (e.g. `title` or `name`) when
      // selecting child elements returns empty and the token could be an attr.
      if (nextNodes.isEmpty &&
          i == selectorParts.length - 1 &&
          extractor == 'text' &&
          _isPlainIdentifier(step) &&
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
      // Unwrap synthetic <html><body> wrapper for HTML snippet inputs when
      // evaluating bare `@text` / `@html` / `@href` / `@ownText`.
      final fragRoot = parsed.fragmentRoot;
      final body = parsed.doc.body;
      final extLower = extractor.toLowerCase();
      if (!parsed.hasHtmlTag && body != null) {
        if (fragRoot != null &&
            fragRoot != body &&
            (_commonAttributes.contains(extLower) ||
                extLower == 'owntext' ||
                extLower == 'textnodes')) {
          currentNodes = <Element>[fragRoot];
        } else {
          currentNodes = <Element>[fragRoot ?? body];
          if (currentNodes.first != body &&
              body.children.length == 1 &&
              extLower == 'html') {
            // Keep parent container `body` when single child element had its
            // own outer tag intended inside `@html`, unless `preserveRawHtml`
            // on a wrapper fragment.
            currentNodes = <Element>[body];
          }
        }
      }
    }

    return currentNodes
        .map(
          (el) => _extractValue(
            el,
            extractor,
            preserveRawHtml: preserveRawHtml,
          ),
        )
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  static List<Element> _applyElementStep(
    List<Element> currentNodes,
    String rawStep, {
    required bool forceStandardCss,
  }) {
    final nextNodes = <Element>[];
    if (forceStandardCss) {
      for (final node in currentNodes) {
        nextNodes.addAll(_querySelectorSafe(node, rawStep));
      }
      return nextNodes;
    }

    final stepSpec = _parseLegadoStep(rawStep);
    for (final node in currentNodes) {
      var matched = _querySingleLegadoSelector(node, stepSpec.selector);
      for (final filter in stepSpec.filters) {
        if (matched.isEmpty) break;
        matched = filter.apply(matched);
      }
      nextNodes.addAll(matched);
    }
    return nextNodes;
  }

  static List<Element> _querySingleLegadoSelector(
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
        if (_directText(el).contains(needle)) {
          ownMatches.add(el);
        }
      }
      if (ownMatches.isNotEmpty) return ownMatches;
      if (node.localName != 'html' && _directText(node).contains(needle)) {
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
      final css = classes.map((c) => '.${_escapeCssIdentIfNeeded(c)}').join();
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
    final segments = _splitEmbeddedLegadoCombinators(selector);
    if (segments == null) {
      return _querySelectorSafe(node, selector);
    }
    var current = <Element>[node];
    for (final seg in segments) {
      final stepSpec = _parseLegadoStep(seg.part);
      final query = seg.combinator.isEmpty
          ? stepSpec.selector
          : '${seg.combinator}${stepSpec.selector}';
      final next = <Element>[];
      for (final root in current) {
        var matched = _querySelectorSafe(root, query);
        for (final filter in stepSpec.filters) {
          if (matched.isEmpty) break;
          matched = filter.apply(matched);
        }
        next.addAll(matched);
      }
      current = next;
      if (current.isEmpty) return const <Element>[];
    }
    return current;
  }

  static List<Element> _querySelectorSafe(Element node, String selector) {
    final trimmed = selector.trim();
    if (trimmed.isEmpty) return <Element>[node];
    return JsoupCssSelector.select(
      node,
      trimmed,
      includeRoot: node.localName == 'html',
    );
  }

  static ({
    String selector,
    List<_LegadoStepFilter> filters,
  }) _parseLegadoStep(String raw) {
    var working = raw.trim();
    final trailingFiltersReversed = <_LegadoStepFilter>[];

    // Iteratively pop trailing filters from right to left (`[...]`, `!idx`, `.idx`)
    // so compound forms like `li[1]!0` or `li.1!0` strip in strict precedence.
    var popped = true;
    while (popped) {
      popped = false;

      // 1. Pop trailing Legado bracket index/slice/exclude filters `[...]`
      //    distinct from CSS attribute selectors (`[class=foo]`).
      if (working.endsWith(']')) {
        final openIdx = _findMatchingOpenBracket(working, working.length - 1);
        if (openIdx != -1) {
          final inside = working.substring(openIdx + 1, working.length - 1).trim();
          final filter = _tryParseLegadoBracketFilter(inside);
          if (filter != null) {
            trailingFiltersReversed.add(filter);
            working = working.substring(0, openIdx).trimRight();
            popped = true;
            continue;
          }
        }
      }

      // 2. Pop trailing unbracketed bang exclusions `!0`, `!-1`, `!0:-1`, `!0,1`.
      final bangIdx = _lastIndexOutsideBrackets(working, '!');
      if (bangIdx != -1) {
        final spec = working.substring(bangIdx + 1).trim();
        if (_discreteIndexListRegex.hasMatch(spec)) {
          final indices = _parseDiscreteIndexList(spec);
          if (indices.isNotEmpty) {
            trailingFiltersReversed.add(
              _LegadoStepFilter.excludeIndices(indices),
            );
            working = working.substring(0, bangIdx).trim();
            popped = true;
            continue;
          }
        }
      }

      // 3. Pop trailing dot index `.0` / `.-1` or dot-colon index list `.1:2:4`.
      final dotColonMatch = _trailingDotColonIndexRegex.firstMatch(working);
      if (dotColonMatch != null) {
        final prefix = dotColonMatch.group(1)!.trim();
        final spec = dotColonMatch.group(2)!;
        if (prefix.isNotEmpty) {
          final indices = _parseDiscreteIndexList(spec);
          if (indices.isNotEmpty) {
            working = prefix;
            trailingFiltersReversed.add(
              _LegadoStepFilter.selectIndices(indices),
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
              _LegadoStepFilter.selectIndices(<int>[parsedIdx]),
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

  static final RegExp _discreteIndexListRegex = RegExp(
    r'^-?\d+(?:[:,\s]+-?\d+)*$',
  );

  static List<int> _parseDiscreteIndexList(String spec) {
    final out = <int>[];
    for (final token in spec.split(_discreteIndexSplitRegex)) {
      if (token.isEmpty) continue;
      final parsed = int.tryParse(token);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  static int _findMatchingOpenBracket(String input, int closeIdx) {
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

  static _LegadoStepFilter? _tryParseLegadoBracketFilter(String inside) {
    if (inside.isEmpty) return null;
    var s = inside.trim();
    var isExclude = false;
    if (s.startsWith('!')) {
      isExclude = true;
      s = s.substring(1).trim();
      if (s.isEmpty) return null;
    }

    // Reject CSS attribute filters immediately if letters, '=', or quotes appear.
    for (var i = 0; i < s.length; i++) {
      final ch = s.codeUnitAt(i);
      final allowed =
          (ch >= 0x30 && ch <= 0x39) || // 0-9
          ch == 0x2D || // '-'
          ch == 0x3A || // ':'
          ch == 0x2C || // ','
          ch == 0x20 || // ' '
          ch == 0x09; // '\t'
      if (!allowed) return null;
    }

    if (s.contains(',')) {
      final segments = <_BracketIndexTerm>[];
      for (final rawSeg in s.split(',')) {
        final seg = _parseBracketSingleTerm(rawSeg.trim());
        if (seg == null) return null;
        segments.add(seg);
      }
      if (segments.isEmpty) return null;
      return _LegadoStepFilter(isExclude: isExclude, terms: segments);
    }

    final single = _parseBracketSingleTerm(s);
    if (single == null) return null;
    return _LegadoStepFilter(
      isExclude: isExclude,
      terms: <_BracketIndexTerm>[single],
    );
  }

  static _BracketIndexTerm? _parseBracketSingleTerm(String s) {
    if (s.isEmpty) return null;
    final clean = s.replaceAll(_whitespaceSplitRegex, '');
    if (!clean.contains(':')) {
      final idx = int.tryParse(clean);
      if (idx == null) return null;
      return _BracketIndexTerm.single(idx);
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
    return _BracketIndexTerm.slice(start: start, end: end, step: step);
  }

  static List<({String combinator, String part})>?
  _splitEmbeddedLegadoCombinators(String selector) {
    // Only split if there is a non-trailing `[...]` matching Legado index syntax
    // outside quotes/parens.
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
            final close = _findCloseBracket(selector, i);
            if (close != -1 && close < selector.length - 1) {
              final inside = selector.substring(i + 1, close).trim();
              if (_tryParseLegadoBracketFilter(inside) != null) {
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

  static int _findCloseBracket(String input, int openIdx) {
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

  static bool _isLikelyExtractorToken(String token) {
    final lower = token.toLowerCase();
    if (_knownExtractors.contains(lower)) return true;
    if (_commonAttributes.contains(lower)) return true;
    if (lower.startsWith('data-')) return true;
    if (_htmlTagNames.contains(lower)) return false;
    return _isPlainIdentifier(token);
  }

  static bool _isPlainIdentifier(String token) =>
      _plainIdentifierRegex.hasMatch(token);

  static String _extractValue(
    Element el,
    String extractor, {
    bool preserveRawHtml = false,
  }) {
    switch (extractor.toLowerCase()) {
      case 'text':
        return _cleanText(el.text);
      case 'textnodes':
      case 'owntext':
        return _cleanText(_directText(el));
      case 'html':
      case 'all':
        return preserveRawHtml
            ? _stripScriptAndStyle(el.innerHtml).trim()
            : htmlToParagraphs(el.innerHtml);
      case 'innerhtml':
        return el.innerHtml.trim();
      case 'outerhtml':
        return el.outerHtml.trim();
      default:
        return (JsoupCssSelector.findAttributeValue(el, extractor) ?? '').trim();
    }
  }

  static String _stripScriptAndStyle(String htmlSnippet) {
    return htmlSnippet
        .replaceAll(_htmlCommentRegex, '')
        .replaceAll(_scriptTagRegex, '')
        .replaceAll(_styleTagRegex, '');
  }

  static String _directText(Element el) {
    return el.nodes
        .where((n) => n.nodeType == Node.TEXT_NODE)
        .map((n) => n.text ?? '')
        .join('\n');
  }

  /// Converts an HTML fragment into clean newline-separated paragraphs while
  /// stripping `<script>`, `<style>`, and HTML comments.
  static String htmlToParagraphs(String htmlSnippet) {
    var text = _stripScriptAndStyle(htmlSnippet)
        .replaceAll(_brTagRegex, '\n')
        .replaceAll(_blockCloseTagRegex, '\n')
        .replaceAll(_pDivOpenTagRegex, '')
        .replaceAll(_anyHtmlTagRegex, '');

    text = _decodeHtmlEntities(text);

    final lines = text
        .split('\n')
        .map((line) => line.replaceAll('\u00A0', ' ').trim())
        .where((line) => line.isNotEmpty);
    return lines.join('\n');
  }

  static String _decodeHtmlEntities(String input) {
    var out = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&ensp;', ' ')
        .replaceAll('&emsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'");
    if (out.contains('&#')) {
      out = out.replaceAllMapped(_numericHtmlEntityRegex, (m) {
        final raw = m.group(1)!;
        final code = raw.startsWith('x') || raw.startsWith('X')
            ? int.tryParse(raw.substring(1), radix: 16)
            : int.tryParse(raw);
        if (code != null && code > 0 && code <= 0x10FFFF) {
          return String.fromCharCode(code);
        }
        return m.group(0)!;
      });
    }
    return out;
  }

  static String _cleanText(String raw) {
    return raw
        .replaceAll('\u00A0', ' ')
        .replaceAll(_inlineSpaceCollapseRegex, ' ')
        .replaceAll(_excessBlankLinesRegex, '\n\n')
        .trim();
  }

  static final RegExp _leadingTableTagRegex = RegExp(
    r'^<(tr|td|th|tbody|thead|tfoot)(?:[\s>/]|$)',
    caseSensitive: false,
  );

  static ({
    Document doc,
    bool hasHtmlTag,
    Element? fragmentRoot,
  }) _parseHtmlWithContext(String rawHtml) {
    if (rawHtml.length > _maxSingleCachedDocumentChars) {
      final uncached = _parseHtmlUncached(rawHtml);
      return (
        doc: uncached.doc,
        hasHtmlTag: uncached.hasHtmlTag,
        fragmentRoot: uncached.fragmentRoot,
      );
    }
    final cached = _htmlDomCache.getOrPut(
      rawHtml,
      () => _parseHtmlUncached(rawHtml),
    );
    return (
      doc: cached.doc,
      hasHtmlTag: cached.hasHtmlTag,
      fragmentRoot: cached.fragmentRoot,
    );
  }

  static _CachedHtmlContext _parseHtmlUncached(String rawHtml) {
    final trimmed = rawHtml.trim();
    final lower = trimmed.toLowerCase();
    final hasHtmlTag = lower.contains('<html');
    if (hasHtmlTag) {
      final doc = html_parser.parse(rawHtml);
      return _CachedHtmlContext(
        doc: doc,
        hasHtmlTag: true,
        fragmentRoot: doc.documentElement,
        charLength: rawHtml.length,
      );
    }

    final tableMatch = _leadingTableTagRegex.firstMatch(trimmed);
    if (tableMatch != null) {
      final tag = tableMatch.group(1)!.toLowerCase();
      final wrapped = switch (tag) {
        'td' || 'th' => '<table><tbody><tr>$rawHtml</tr></tbody></table>',
        'tr' => '<table><tbody>$rawHtml</tbody></table>',
        _ => '<table>$rawHtml</table>',
      };
      final doc = html_parser.parse(wrapped);
      Element? fragRoot;
      if (tag == 'td' || tag == 'th') {
        final tr = doc.querySelector('tr');
        if (tr != null) {
          fragRoot = tr.children.length == 1 ? tr.children.first : tr;
        }
      } else if (tag == 'tr') {
        final tbody = doc.querySelector('tbody');
        if (tbody != null) {
          fragRoot = tbody.children.length == 1 ? tbody.children.first : tbody;
        }
      } else {
        final table = doc.querySelector('table');
        if (table != null) {
          fragRoot = table.children.length == 1 ? table.children.first : table;
        }
      }
      return _CachedHtmlContext(
        doc: doc,
        hasHtmlTag: false,
        fragmentRoot: fragRoot ?? doc.body,
        charLength: rawHtml.length,
      );
    }

    final doc = html_parser.parse(rawHtml);
    final body = doc.body;
    final fragRoot = body != null && body.children.length == 1
        ? body.children.first
        : body;
    return _CachedHtmlContext(
      doc: doc,
      hasHtmlTag: false,
      fragmentRoot: fragRoot,
      charLength: rawHtml.length,
    );
  }

  static bool _startsWithCombinator(String selector) {
    final trimmed = selector.trimLeft();
    if (trimmed.isEmpty) return false;
    final ch = trimmed[0];
    return ch == '>' || ch == '+' || ch == '~';
  }

  static String _stripLeadingDefaultPrefix(String rule) =>
      rule.startsWith('@@') ? rule.substring(2).trim() : rule;

  static Element? _createXPathRootNode(
    ({Document doc, bool hasHtmlTag, Element? fragmentRoot}) parsed,
  ) {
    if (parsed.hasHtmlTag) return parsed.doc.documentElement;
    return parsed.fragmentRoot ?? parsed.doc.documentElement;
  }

  static List<String> _splitTopLevelPipe(String expr) {
    final out = <String>[];
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var start = 0;
    for (var i = 0; i < expr.length; i++) {
      final ch = expr.codeUnitAt(i);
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
        } else if (ch == 0x7C && bracketDepth == 0 && parenDepth == 0) {
          final seg = expr.substring(start, i).trim();
          if (seg.isNotEmpty) out.add(seg);
          start = i + 1;
        }
      }
    }
    final tail = expr.substring(start).trim();
    if (tail.isNotEmpty) out.add(tail);
    return out;
  }

  static final RegExp _trailingXPathExtractorRegex = RegExp(
    r'^(.*?)(?:/)?@(html|text|owntext|textnodes|all|innerhtml|outerhtml)\s*$',
    caseSensitive: false,
    dotAll: true,
  );

  static ({String path, String extractor}) _splitTrailingXPathExtractor(
    String branch,
  ) {
    final trimmed = branch.trim();
    final match = _trailingXPathExtractorRegex.firstMatch(trimmed);
    if (match == null) return (path: trimmed, extractor: '');
    final prefix = match.group(1)!.trim();
    // Ensure the `@` wasn't inside an unclosed `[` predicate.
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
            (el) => _extractValue(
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
        .map(_cleanText)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (attrs.isNotEmpty) return attrs;
    return result.nodes
        .map((n) => _cleanText(n.text ?? ''))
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
        final close = _findCloseBracket(rawStep, i);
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
            if (_evalXPathPositionalPredicate(pred, idx + 1, total)) {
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
              (el) => _cleanText(
                JsoupCssSelector.findAttributeValue(el, attrName) ?? '',
              ),
            )
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      if (last.descendant) {
        return els
            .expand((el) => HtmlXPath.node(el).query('//text()').nodes)
            .map((n) => _cleanText(n.text ?? ''))
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
      }
      return els
          .map((el) => _cleanText(el.text))
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }

    return _queryXPathElementsWithPositional(rootNode, normalizedPath)
        .map((el) => _cleanText(el.text))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  static bool _evalXPathPositionalPredicate(String pred, int pos, int last) {
    try {
      final parser = _XPathPosPredParser(pred, pos, last);
      final value = parser.parsePredicate();
      if (value is bool) return value;
      if (value is int) return pos == value;
      return false;
    } catch (_) {
      return false;
    }
  }

  static bool _isXPathRule(String rule) {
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

  static bool _isJsonPathRule(String rule) {
    final lower = rule.toLowerCase();
    return lower.startsWith('@json:') ||
        rule.startsWith(r'$.') ||
        rule.startsWith(r'$[') ||
        rule == r'$';
  }

  static String _stripPrefixCaseInsensitive(String input, String prefix) {
    if (input.toLowerCase().startsWith(prefix.toLowerCase())) {
      return input.substring(prefix.length).trim();
    }
    return input;
  }

  /// Splits trailing `##pattern##replacement` out of [rule] outside quotes and
  /// brackets.
  static ({String selectorPart, String regexSpec}) splitTrailingRegex(
    String rule,
  ) {
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var braceDepth = 0;

    for (var i = 0; i < rule.length - 1; i++) {
      final ch = rule.codeUnitAt(i);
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
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (bracketDepth == 0 && ch == 0x28) {
          parenDepth++;
        } else if (bracketDepth == 0 && ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x7B) {
          braceDepth++;
        } else if (ch == 0x7D && braceDepth > 0) {
          braceDepth--;
        } else if (ch == 0x23 &&
            rule.codeUnitAt(i + 1) == 0x23 &&
            bracketDepth == 0 &&
            parenDepth == 0 &&
            braceDepth == 0) {
          return (
            selectorPart: rule.substring(0, i).trim(),
            regexSpec: rule.substring(i + 2),
          );
        }
      }
    }
    return (selectorPart: rule.trim(), regexSpec: '');
  }

  /// Splits [rule] on top-level combinator [operator] (`||`, `&&`, `%%`)
  /// outside quotes and brackets.
  static List<String> splitTopLevel(String rule, String operator) {
    final parts = <String>[];
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var braceDepth = 0;
    var start = 0;

    for (var i = 0; i < rule.length; i++) {
      final ch = rule.codeUnitAt(i);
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
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (bracketDepth == 0 && ch == 0x28) {
          parenDepth++;
        } else if (bracketDepth == 0 && ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x7B) {
          braceDepth++;
        } else if (ch == 0x7D && braceDepth > 0) {
          braceDepth--;
        } else if (bracketDepth == 0 &&
            parenDepth == 0 &&
            braceDepth == 0 &&
            rule.startsWith(operator, i)) {
          parts.add(rule.substring(start, i).trim());
          start = i + operator.length;
          i += operator.length - 1;
        }
      }
    }
    parts.add(rule.substring(start).trim());
    return parts.where((p) => p.isNotEmpty).toList(growable: false);
  }

  static List<String> _splitAtSteps(String rule) {
    final parts = <String>[];
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var start = 0;

    for (var i = 0; i < rule.length; i++) {
      final ch = rule.codeUnitAt(i);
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
          bracketDepth++;
        } else if (ch == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (bracketDepth == 0 && ch == 0x28) {
          parenDepth++;
        } else if (bracketDepth == 0 && ch == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (ch == 0x40 && bracketDepth == 0 && parenDepth == 0) {
          final seg = rule.substring(start, i).trim();
          if (seg.isNotEmpty) parts.add(seg);
          start = i + 1;
        }
      }
    }
    final tail = rule.substring(start).trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts;
  }

  static int _lastIndexOutsideBrackets(String input, String char) {
    final targetCode = char.codeUnitAt(0);
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var last = -1;

    for (var i = 0; i < input.length; i++) {
      final ch = input.codeUnitAt(i);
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
        } else if (ch == targetCode && bracketDepth == 0 && parenDepth == 0) {
          last = i;
        }
      }
    }
    return last;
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

  static String _stripQuotes(String raw) {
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

  static String _escapeCssIdentIfNeeded(String className) {
    if (_cssIdentRegex.hasMatch(className)) {
      return className;
    }
    return '[class~="${className.replaceAll('"', r'\"')}"]';
  }
}

class _BracketIndexTerm {
  final bool isSlice;
  final int? start;
  final int? end;
  final int? step;

  const _BracketIndexTerm.single(int index)
    : isSlice = false,
      start = index,
      end = null,
      step = null;

  const _BracketIndexTerm.slice({this.start, this.end, this.step})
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

    return <int>[for (var i = s; i >= e; i--) if (i >= 0 && i < len) i];
  }
}

class _LegadoStepFilter {
  final bool isExclude;
  final List<_BracketIndexTerm> terms;

  const _LegadoStepFilter({required this.isExclude, required this.terms});

  factory _LegadoStepFilter.selectIndices(List<int> indices) =>
      _LegadoStepFilter(
        isExclude: false,
        terms: indices
            .map(_BracketIndexTerm.single)
            .toList(growable: false),
      );

  factory _LegadoStepFilter.excludeIndices(List<int> indices) =>
      _LegadoStepFilter(
        isExclude: true,
        terms: indices
            .map(_BracketIndexTerm.single)
            .toList(growable: false),
      );

  List<Element> apply(List<Element> items) {
    if (items.isEmpty || terms.isEmpty) return items;
    final selectedIndices = <int>[];
    for (final term in terms) {
      selectedIndices.addAll(term.resolveIndices(items.length));
    }
    if (isExclude) {
      final excluded = selectedIndices.toSet();
      if (excluded.isEmpty) return items;
      return <Element>[
        for (var i = 0; i < items.length; i++)
          if (!excluded.contains(i)) items[i],
      ];
    }
    return <Element>[for (final idx in selectedIndices) items[idx]];
  }
}

class _XPathPosPredParser {
  final String input;
  final int positionValue;
  final int lastValue;
  int _pos = 0;

  _XPathPosPredParser(this.input, this.positionValue, this.lastValue);

  Object parsePredicate() {
    final val = _parseOr();
    _skipWs();
    if (_pos != input.length) {
      throw const FormatException('Trailing tokens in XPath predicate');
    }
    return val;
  }

  Object _parseOr() {
    var left = _parseAnd();
    while (true) {
      _skipWs();
      if (_matchKeyword('or')) {
        final right = _parseAnd();
        left = _toBool(left) || _toBool(right);
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseAnd() {
    var left = _parseCompare();
    while (true) {
      _skipWs();
      if (_matchKeyword('and')) {
        final right = _parseCompare();
        left = _toBool(left) && _toBool(right);
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseCompare() {
    final left = _parseAdd();
    _skipWs();
    String? op;
    for (final candidate in const <String>['<=', '>=', '!=', '==', '=', '<', '>']) {
      if (input.startsWith(candidate, _pos)) {
        op = candidate;
        _pos += candidate.length;
        break;
      }
    }
    if (op == null) return left;
    final right = _parseAdd();
    final lInt = _toInt(left);
    final rInt = _toInt(right);
    return switch (op) {
      '=' || '==' => lInt == rInt,
      '!=' => lInt != rInt,
      '<' => lInt < rInt,
      '<=' => lInt <= rInt,
      '>' => lInt > rInt,
      '>=' => lInt >= rInt,
      _ => false,
    };
  }

  Object _parseAdd() {
    var left = _parseMul();
    while (true) {
      _skipWs();
      if (_pos < input.length &&
          (input[_pos] == '+' || input[_pos] == '-')) {
        final op = input[_pos++];
        final right = _parseMul();
        final lInt = _toInt(left);
        final rInt = _toInt(right);
        left = op == '+' ? lInt + rInt : lInt - rInt;
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseMul() {
    var left = _parseUnary();
    while (true) {
      _skipWs();
      if (_pos < input.length && input[_pos] == '*') {
        _pos++;
        left = _toInt(left) * _toInt(_parseUnary());
      } else if (_matchKeyword('div')) {
        final r = _toInt(_parseUnary());
        left = r == 0 ? 0 : _toInt(left) ~/ r;
      } else if (_matchKeyword('mod')) {
        final r = _toInt(_parseUnary());
        left = r == 0 ? 0 : _toInt(left) % r;
      } else {
        break;
      }
    }
    return left;
  }

  Object _parseUnary() {
    _skipWs();
    if (_pos < input.length && input[_pos] == '-') {
      _pos++;
      return -_toInt(_parseUnary());
    }
    if (_pos < input.length && input[_pos] == '+') {
      _pos++;
      return _toInt(_parseUnary());
    }
    return _parsePrimary();
  }

  Object _parsePrimary() {
    _skipWs();
    if (_pos >= input.length) {
      throw const FormatException('Unexpected end of XPath predicate');
    }
    if (input[_pos] == '(') {
      _pos++;
      final inner = _parseOr();
      _skipWs();
      if (_pos >= input.length || input[_pos] != ')') {
        throw const FormatException('Unclosed paren in XPath predicate');
      }
      _pos++;
      return inner;
    }

    final ident = _readIdent();
    if (ident.isNotEmpty) {
      _skipWs();
      if (_pos < input.length && input[_pos] == '(') {
        _pos++;
        _skipWs();
        final lower = ident.toLowerCase();
        if (lower == 'not') {
          final inner = _parseOr();
          _skipWs();
          if (_pos >= input.length || input[_pos] != ')') {
            throw const FormatException('Unclosed not() in XPath predicate');
          }
          _pos++;
          return !_toBool(inner);
        }
        if (_pos >= input.length || input[_pos] != ')') {
          throw const FormatException('Expected () for zero-arg XPath func');
        }
        _pos++;
        return switch (lower) {
          'position' => positionValue,
          'last' => lastValue,
          'true' => true,
          'false' => false,
          _ => throw FormatException('Unsupported XPath func $ident'),
        };
      }
      final lower = ident.toLowerCase();
      if (lower == 'true') return true;
      if (lower == 'false') return false;
      throw FormatException('Unknown identifier $ident in XPath predicate');
    }

    final start = _pos;
    while (_pos < input.length &&
        input.codeUnitAt(_pos) >= 0x30 &&
        input.codeUnitAt(_pos) <= 0x39) {
      _pos++;
    }
    if (_pos == start) {
      throw FormatException('Unexpected char in XPath predicate at $_pos');
    }
    return int.parse(input.substring(start, _pos));
  }

  bool _matchKeyword(String kw) {
    if (_pos + kw.length > input.length) return false;
    final sub = input.substring(_pos, _pos + kw.length).toLowerCase();
    if (sub != kw) return false;
    if (_pos + kw.length < input.length) {
      final next = input.codeUnitAt(_pos + kw.length);
      if (_isIdentChar(next)) return false;
    }
    _pos += kw.length;
    return true;
  }

  String _readIdent() {
    if (_pos >= input.length || !_isIdentStart(input.codeUnitAt(_pos))) {
      return '';
    }
    final start = _pos;
    _pos++;
    while (_pos < input.length && _isIdentChar(input.codeUnitAt(_pos))) {
      _pos++;
    }
    return input.substring(start, _pos);
  }

  void _skipWs() {
    while (_pos < input.length) {
      final c = input.codeUnitAt(_pos);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
        _pos++;
      } else {
        break;
      }
    }
  }

  bool _toBool(Object v) {
    if (v is bool) return v;
    if (v is int) return positionValue == v;
    return false;
  }

  int _toInt(Object v) {
    if (v is int) return v;
    if (v is bool) return v ? 1 : 0;
    return 0;
  }

  static bool _isIdentStart(int code) =>
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x41 && code <= 0x5A) ||
      code == 0x5F;

  static bool _isIdentChar(int code) =>
      _isIdentStart(code) || (code >= 0x30 && code <= 0x39);
}

class _CachedHtmlContext {
  final Document doc;
  final bool hasHtmlTag;
  final Element? fragmentRoot;
  final int charLength;

  const _CachedHtmlContext({
    required this.doc,
    required this.hasHtmlTag,
    required this.fragmentRoot,
    required this.charLength,
  });
}

class _CachedJsonValue {
  final bool valid;
  final Object? value;
  final int charLength;

  const _CachedJsonValue({
    required this.valid,
    required this.value,
    required this.charLength,
  });
}

class _BoundedEngineLruCache<K extends Object, V> {
  final int capacity;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  _BoundedEngineLruCache(this.capacity) : assert(capacity > 0);

  int get length => _map.length;

  void clear() => _map.clear();

  V getOrPut(K key, V Function() compute) {
    if (_map.containsKey(key)) {
      final existing = _map.remove(key) as V;
      _map[key] = existing;
      return existing;
    }
    final computed = compute();
    if (_map.containsKey(key)) {
      _map.remove(key);
    } else if (_map.length >= capacity && _map.isNotEmpty) {
      _map.remove(_map.keys.first);
    }
    _map[key] = computed;
    return computed;
  }
}

class _ByteBoundedEngineLruCache<K extends Object, V> {
  final int maxEntries;
  final int maxTotalChars;
  final int Function(V value) sizeOf;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();
  int _totalChars = 0;

  _ByteBoundedEngineLruCache({
    required this.maxEntries,
    required this.maxTotalChars,
    required this.sizeOf,
  }) : assert(maxEntries > 0),
       assert(maxTotalChars > 0);

  int get length => _map.length;

  void clear() {
    _map.clear();
    _totalChars = 0;
  }

  V getOrPut(K key, V Function() compute) {
    if (_map.containsKey(key)) {
      final existing = _map.remove(key) as V;
      _map[key] = existing;
      return existing;
    }
    final computed = compute();
    final computedChars = sizeOf(computed);
    if (_map.containsKey(key)) {
      final prev = _map.remove(key) as V;
      _totalChars -= sizeOf(prev);
    }
    while (_map.isNotEmpty &&
        (_map.length >= maxEntries ||
            _totalChars + computedChars > maxTotalChars)) {
      final oldestKey = _map.keys.first;
      final oldestVal = _map.remove(oldestKey) as V;
      _totalChars -= sizeOf(oldestVal);
    }
    _map[key] = computed;
    _totalChars += computedChars;
    return computed;
  }
}
