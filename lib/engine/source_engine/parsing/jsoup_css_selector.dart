import 'dart:collection';

import 'package:html/dom.dart' as dom;

/// Pure-Dart Jsoup-compatible CSS and extended selector engine operating on
/// `package:html` DOM trees.
///
/// Supports standard CSS selectors (tags, `#id`, `.class`, `[attr...]`,
/// `[attr~=regex]`, combinators `' '`, `>`, `+`, `~`, selector groups `,`) as
/// well as Jsoup/jQuery extensions (`:contains`, `:containsOwn`, `:matches`,
/// `:matchesOwn`, `:not`, `:has` including `:has(> ...)`, `:eq`, `:gt`, `:lt`,
/// `:first`, `:last`, `:even`, `:odd`, `:nth-child`, `:nth-last-child`,
/// `:nth-of-type`, `:nth-last-of-type`, `:first-of-type`, `:last-of-type`,
/// `:only-of-type`, `:first-child`, `:last-child`, `:only-child`, `:empty`,
/// `:root`). Never throws on malformed selectors.
class JsoupCssSelector {
  const JsoupCssSelector._();

  static const Set<String> blockTags = <String>{
    'address',
    'article',
    'aside',
    'blockquote',
    'br',
    'dd',
    'div',
    'dl',
    'dt',
    'fieldset',
    'figcaption',
    'figure',
    'footer',
    'form',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'hr',
    'li',
    'main',
    'nav',
    'noscript',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'tbody',
    'td',
    'tfoot',
    'th',
    'thead',
    'tr',
    'ul',
  };

  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');
  static const int maxCachedSelectorGroups = 256;
  static const int maxCachedSelectorPatterns = 256;

  static final _BoundedSelectorLruCache<String, List<List<_SelectorStep>>?>
  _selectorGroupCache =
      _BoundedSelectorLruCache<String, List<List<_SelectorStep>>?>(
        maxCachedSelectorGroups,
      );

  static final _BoundedSelectorLruCache<String, RegExp?> _compiledRegexCache =
      _BoundedSelectorLruCache<String, RegExp?>(maxCachedSelectorPatterns);

  /// Current number of selector strings held in the parsed-selector LRU cache.
  static int get cachedSelectorGroupCount => _selectorGroupCache.length;

  /// Current number of regex patterns held in the selector regex LRU cache.
  static int get cachedSelectorPatternCount => _compiledRegexCache.length;

  /// Clears internal selector/regex LRU caches (intended for tests/memory trim).
  static void clearCaches() {
    _selectorGroupCache.clear();
    _compiledRegexCache.clear();
  }

  /// Exposes the cached immutable selector AST as an opaque nested list for tests.
  static List<List<Object>>? debugCachedSelectorGroupForTesting(
    String rawSelector,
  ) => _parseSelectorGroup(rawSelector);

  /// Evaluates [rawSelector] starting at [root].
  ///
  /// When [includeRoot] is `true` (default, matching Jsoup's `Element.select` /
  /// `Elements.select`), [root] itself is considered as a candidate for initial
  /// non-combinator steps (e.g. `:not(.vip)` on an element). When `false`
  /// (matching standard DOM `querySelectorAll`), only descendants of [root] are
  /// searched unless an explicit combinator (`>`, `+`, `~`) is supplied.
  static List<dom.Element> select(
    dom.Node root,
    String rawSelector, {
    bool includeRoot = true,
  }) => selectFromRoots(
    <dom.Node>[root],
    rawSelector,
    includeRoot: includeRoot,
  );

  /// Evaluates [rawSelector] across multiple [roots], preserving traversal order
  /// and deduplicating matched elements.
  static List<dom.Element> selectFromRoots(
    List<dom.Node> roots,
    String rawSelector, {
    bool includeRoot = true,
  }) {
    final trimmed = rawSelector.trim();
    if (trimmed.isEmpty || roots.isEmpty) return const <dom.Element>[];

    final group = _parseSelectorGroup(trimmed);
    if (group == null || group.isEmpty) return const <dom.Element>[];

    if (group.length == 1) {
      return _evaluateChainFromRoots(
        roots,
        group.first,
        includeRoot: includeRoot,
      );
    }

    final seen = Set<dom.Element>.identity();
    final combined = <dom.Element>[];
    for (final chain in group) {
      for (final el in _evaluateChainFromRoots(
        roots,
        chain,
        includeRoot: includeRoot,
      )) {
        if (seen.add(el)) {
          combined.add(el);
        }
      }
    }
    return combined;
  }

  /// Walks element nodes starting at [root]. Includes [root] itself when
  /// [includeRoot] is `true` and [root] is a `dom.Element`.
  static Iterable<dom.Element> walkElements(
    dom.Node root, {
    bool includeRoot = true,
  }) sync* {
    if (includeRoot && root is dom.Element) {
      yield root;
    }
    for (final child in root.nodes) {
      if (child is dom.Element) {
        yield* walkElements(child, includeRoot: true);
      }
    }
  }

  /// Walks strict element descendants of [root] (never including [root]).
  static Iterable<dom.Element> walkDescendants(dom.Node root) sync* {
    for (final child in root.nodes) {
      if (child is dom.Element) {
        yield child;
        yield* walkDescendants(child);
      }
    }
  }

  static bool hasCssClass(dom.Element el, String className) {
    final raw = el.className;
    if (raw.isEmpty) return false;
    for (final token in raw.split(_whitespaceSplitRegex)) {
      if (token == className) return true;
    }
    return false;
  }

  static String? findAttributeValue(dom.Element el, String key) {
    final direct = el.attributes[key];
    if (direct != null) return direct;
    final lower = key.toLowerCase();
    final lowerDirect = el.attributes[lower];
    if (lowerDirect != null) return lowerDirect;
    for (final entry in el.attributes.entries) {
      if (entry.key.toString().toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }

  static String extractNormalizedText(dom.Node root) {
    final collector = _NormalizedTextCollector();
    collector.visitNode(root);
    return collector.finish();
  }

  static String extractOwnText(dom.Node root) {
    final collector = _NormalizedTextCollector();
    for (final child in root.nodes) {
      if (child is dom.Text) {
        collector.appendText(child.data);
      } else if (child is dom.Element && child.localName == 'br') {
        collector.ensureSpace();
      }
    }
    return collector.finish();
  }

  static List<dom.Element> _evaluateChainFromRoots(
    List<dom.Node> roots,
    List<_SelectorStep> chain, {
    bool includeRoot = true,
  }) {
    if (chain.isEmpty) return const <dom.Element>[];

    var current = <dom.Element>[];
    for (var stepIdx = 0; stepIdx < chain.length; stepIdx++) {
      final step = chain[stepIdx];
      final candidates = <dom.Element>[];
      final seen = Set<dom.Element>.identity();

      if (stepIdx == 0) {
        for (final root in roots) {
          for (final candidate in _expandInitialStep(
            root,
            step.combinator,
            includeRoot: includeRoot,
          )) {
            if (seen.add(candidate) &&
                _matchesCompound(candidate, step.compound)) {
              candidates.add(candidate);
            }
          }
        }
      } else {
        for (final prev in current) {
          for (final candidate in _expandCombinator(prev, step.combinator)) {
            if (seen.add(candidate) &&
                _matchesCompound(candidate, step.compound)) {
              candidates.add(candidate);
            }
          }
        }
      }

      current = _applyPositionals(candidates, step.compound.positionals);
      if (current.isEmpty) return const <dom.Element>[];
    }

    return current;
  }

  static Iterable<dom.Element> _expandInitialStep(
    dom.Node root,
    String combinator, {
    required bool includeRoot,
  }) {
    switch (combinator) {
      case '>':
        return root.children;
      case '+':
        if (root is dom.Element) {
          final sib = root.nextElementSibling;
          return sib == null ? const <dom.Element>[] : <dom.Element>[sib];
        }
        return const <dom.Element>[];
      case '~':
        if (root is dom.Element) {
          return _followingElementSiblings(root);
        }
        return const <dom.Element>[];
      default:
        return walkElements(root, includeRoot: includeRoot);
    }
  }

  static Iterable<dom.Element> _expandCombinator(
    dom.Element el,
    String combinator,
  ) {
    switch (combinator) {
      case '>':
        return el.children;
      case '+':
        final sib = el.nextElementSibling;
        return sib == null ? const <dom.Element>[] : <dom.Element>[sib];
      case '~':
        return _followingElementSiblings(el);
      case ' ':
      default:
        return walkDescendants(el);
    }
  }

  static Iterable<dom.Element> _followingElementSiblings(dom.Element el) sync* {
    var cursor = el.nextElementSibling;
    while (cursor != null) {
      yield cursor;
      cursor = cursor.nextElementSibling;
    }
  }

  static List<dom.Element> _applyPositionals(
    List<dom.Element> items,
    List<_PositionalFilter> positionals,
  ) {
    if (positionals.isEmpty || items.isEmpty) return items;
    var current = items;
    for (final filter in positionals) {
      if (current.isEmpty) return const <dom.Element>[];
      switch (filter.kind) {
        case _PositionalKind.eq:
          final raw = filter.index!;
          final idx = raw < 0 ? current.length + raw : raw;
          current = (idx >= 0 && idx < current.length)
              ? <dom.Element>[current[idx]]
              : const <dom.Element>[];
        case _PositionalKind.gt:
          final start = filter.index! + 1;
          current = start <= 0
              ? current
              : (start < current.length
                    ? current.sublist(start)
                    : const <dom.Element>[]);
        case _PositionalKind.lt:
          final end = filter.index!;
          current = end <= 0
              ? const <dom.Element>[]
              : (end >= current.length ? current : current.sublist(0, end));
        case _PositionalKind.first:
          current = <dom.Element>[current.first];
        case _PositionalKind.last:
          current = <dom.Element>[current.last];
        case _PositionalKind.even:
          current = <dom.Element>[
            for (var i = 0; i < current.length; i += 2) current[i],
          ];
        case _PositionalKind.odd:
          current = <dom.Element>[
            for (var i = 1; i < current.length; i += 2) current[i],
          ];
      }
    }
    return current;
  }

  static bool _matchesCompound(dom.Element el, _CompoundSelector compound) {
    final tag = compound.tagName;
    if (tag != null && tag != '*' && el.localName != tag) {
      return false;
    }
    for (final id in compound.ids) {
      if (el.id != id) return false;
    }
    for (final cls in compound.classes) {
      if (!hasCssClass(el, cls)) return false;
    }
    for (final attr in compound.attrs) {
      if (!_matchesAttr(el, attr)) return false;
    }
    for (final pseudo in compound.pseudos) {
      if (!pseudo.matches(el)) return false;
    }
    return true;
  }

  static bool _matchesChainRightToLeft(
    dom.Element el,
    List<_SelectorStep> chain,
    int stepIndex,
  ) {
    final step = chain[stepIndex];
    if (!_matchesCompound(el, step.compound)) return false;
    if (stepIndex == 0) {
      return step.combinator.isEmpty;
    }

    switch (step.combinator) {
      case '>':
        final p = el.parent;
        return p != null && _matchesChainRightToLeft(p, chain, stepIndex - 1);
      case '+':
        final prev = el.previousElementSibling;
        return prev != null &&
            _matchesChainRightToLeft(prev, chain, stepIndex - 1);
      case '~':
        var prev = el.previousElementSibling;
        while (prev != null) {
          if (_matchesChainRightToLeft(prev, chain, stepIndex - 1)) return true;
          prev = prev.previousElementSibling;
        }
        return false;
      case ' ':
      default:
        var anc = el.parent;
        while (anc != null) {
          if (_matchesChainRightToLeft(anc, chain, stepIndex - 1)) return true;
          anc = anc.parent;
        }
        return false;
    }
  }

  static bool _matchesGroupAtElement(
    dom.Element el,
    List<List<_SelectorStep>> group,
  ) {
    for (final chain in group) {
      if (chain.isNotEmpty &&
          _matchesChainRightToLeft(el, chain, chain.length - 1)) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesAttr(dom.Element el, _AttrFilter filter) {
    final actual = findAttributeValue(el, filter.name);
    if (actual == null) return false;
    if (filter.op.isEmpty) return true;

    if (filter.op == '~=') {
      final regex = filter.regex;
      return regex != null && regex.hasMatch(actual);
    }

    final a = filter.caseInsensitive ? actual.toLowerCase() : actual;
    final v = filter.caseInsensitive ? filter.value.toLowerCase() : filter.value;

    switch (filter.op) {
      case '=':
        return a == v;
      case '!=':
        return a != v;
      case '^=':
        return v.isNotEmpty && a.startsWith(v);
      case r'$=':
        return v.isNotEmpty && a.endsWith(v);
      case '*=':
        return v.isNotEmpty && a.contains(v);
      case '|=':
        return a == v || a.startsWith('$v-');
      default:
        return false;
    }
  }

  static List<List<_SelectorStep>>? _parseSelectorGroup(String input) {
    final normalized = input.trim();
    if (normalized.isEmpty) return null;
    return _selectorGroupCache.getOrPut(normalized, () {
      final branches = _splitTopLevelComma(normalized);
      if (branches.isEmpty) return null;
      final group = <List<_SelectorStep>>[];
      for (final branch in branches) {
        final chain = _parseChain(branch);
        if (chain == null || chain.isEmpty) return null;
        group.add(chain);
      }
      return List<List<_SelectorStep>>.unmodifiable(group);
    });
  }

  static List<String> _splitTopLevelComma(String input) {
    final parts = <String>[];
    var inSingle = false;
    var inDouble = false;
    var bracketDepth = 0;
    var parenDepth = 0;
    var start = 0;

    for (var i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      if (code == 0x5C) {
        i++;
        continue;
      }
      if (code == 0x27 && !inDouble && parenDepth == 0) {
        inSingle = !inSingle;
      } else if (code == 0x22 && !inSingle && parenDepth == 0) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (code == 0x5B) {
          bracketDepth++;
        } else if (code == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (code == 0x28) {
          parenDepth++;
        } else if (code == 0x29 && parenDepth > 0) {
          parenDepth--;
        } else if (code == 0x2C && bracketDepth == 0 && parenDepth == 0) {
          final seg = input.substring(start, i).trim();
          if (seg.isEmpty) return const <String>[];
          parts.add(seg);
          start = i + 1;
        }
      }
    }
    final tail = input.substring(start).trim();
    if (tail.isEmpty) return const <String>[];
    parts.add(tail);
    return parts;
  }

  static List<_SelectorStep>? _parseChain(String input) {
    final parser = _SelectorParser(input);
    return parser.parseChain();
  }
}

class _NormalizedTextCollector {
  final StringBuffer _sb = StringBuffer();
  bool _lastWasWhite = true;

  void ensureSpace() {
    if (_sb.isNotEmpty && !_lastWasWhite) {
      _sb.write(' ');
      _lastWasWhite = true;
    }
  }

  void appendText(String raw) {
    for (var i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      if (_isHtmlWhitespace(code)) {
        if (!_lastWasWhite) {
          _sb.write(' ');
          _lastWasWhite = true;
        }
      } else {
        _sb.writeCharCode(code);
        _lastWasWhite = false;
      }
    }
  }

  void visitNode(dom.Node node) {
    if (node is dom.Text) {
      appendText(node.data);
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName;
      if (tag == 'script' || tag == 'style') return;
      final isBlock = tag != null && JsoupCssSelector.blockTags.contains(tag);
      if (isBlock) ensureSpace();
      for (final child in node.nodes) {
        visitNode(child);
      }
      if (isBlock) ensureSpace();
      return;
    }
    if (node is dom.Document || node is dom.DocumentFragment) {
      for (final child in node.nodes) {
        visitNode(child);
      }
    }
  }

  String finish() => _sb.toString().trimRight();

  static bool _isHtmlWhitespace(int code) =>
      code == 0x20 ||
      code == 0x09 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0x0C;
}

class _SelectorParser {
  final String input;
  int pos = 0;

  _SelectorParser(this.input);

  List<_SelectorStep>? parseChain() {
    final steps = <_SelectorStep>[];
    _skipWhitespace();

    while (pos < input.length) {
      var combinator = '';
      if (steps.isEmpty) {
        if (_isCombinatorChar(input.codeUnitAt(pos))) {
          combinator = input[pos++];
          _skipWhitespace();
        }
      } else {
        final hadWs = _skipWhitespace();
        if (pos >= input.length) break;
        if (_isCombinatorChar(input.codeUnitAt(pos))) {
          combinator = input[pos++];
          _skipWhitespace();
        } else if (hadWs) {
          combinator = ' ';
        } else {
          return null;
        }
      }

      if (pos >= input.length) return null;
      final compound = _parseCompound();
      if (compound == null) return null;
      steps.add(_SelectorStep(combinator, compound));
    }

    return List<_SelectorStep>.unmodifiable(steps);
  }

  _CompoundSelector? _parseCompound() {
    String? tagName;
    final ids = <String>[];
    final classes = <String>[];
    final attrs = <_AttrFilter>[];
    final pseudos = <_PseudoFilter>[];
    final positionals = <_PositionalFilter>[];
    var matchedAnyToken = false;

    while (pos < input.length) {
      final code = input.codeUnitAt(pos);
      if (_isWhitespace(code) || _isCombinatorChar(code)) {
        break;
      }

      if (code == 0x23) {
        // '#'
        pos++;
        final id = _readIdentifier();
        if (id.isEmpty) return null;
        ids.add(id);
        matchedAnyToken = true;
      } else if (code == 0x2E) {
        // '.'
        pos++;
        final cls = _readIdentifier();
        if (cls.isEmpty) return null;
        classes.add(cls);
        matchedAnyToken = true;
      } else if (code == 0x5B) {
        // '['
        final attr = _parseAttribute();
        if (attr == null) return null;
        attrs.add(attr);
        matchedAnyToken = true;
      } else if (code == 0x3A) {
        // ':'
        pos++;
        if (pos < input.length && input.codeUnitAt(pos) == 0x3A) {
          // Pseudo-element like `::before` cannot match DOM elements.
          pos++;
          _readIdentifier();
          if (pos < input.length && input.codeUnitAt(pos) == 0x28) {
            if (_readParenContent() == null) return null;
          }
          pseudos.add(_PseudoFilter.neverMatch);
          matchedAnyToken = true;
          continue;
        }
        final name = _readIdentifier().toLowerCase();
        if (name.isEmpty) return null;
        String? arg;
        if (pos < input.length && input.codeUnitAt(pos) == 0x28) {
          arg = _readParenContent(
            trackAllQuotes:
                name == 'not' ||
                name == 'has' ||
                name == 'is' ||
                name == 'where',
          );
          if (arg == null) return null;
        }
        _registerPseudo(name, arg, pseudos, positionals);
        matchedAnyToken = true;
      } else if (!matchedAnyToken && code == 0x2A) {
        // '*'
        pos++;
        tagName = '*';
        matchedAnyToken = true;
      } else if (!matchedAnyToken && _isIdentStart(code)) {
        final tag = _readTagName().toLowerCase();
        if (tag.isEmpty) return null;
        tagName = tag;
        matchedAnyToken = true;
      } else {
        return null;
      }
    }

    if (!matchedAnyToken) return null;
    return _CompoundSelector(
      tagName: tagName,
      ids: ids.isEmpty ? const <String>[] : List<String>.unmodifiable(ids),
      classes: classes.isEmpty
          ? const <String>[]
          : List<String>.unmodifiable(classes),
      attrs: attrs.isEmpty
          ? const <_AttrFilter>[]
          : List<_AttrFilter>.unmodifiable(attrs),
      pseudos: pseudos.isEmpty
          ? const <_PseudoFilter>[]
          : List<_PseudoFilter>.unmodifiable(pseudos),
      positionals: positionals.isEmpty
          ? const <_PositionalFilter>[]
          : List<_PositionalFilter>.unmodifiable(positionals),
    );
  }

  _AttrFilter? _parseAttribute() {
    pos++; // consume '['
    var bracketDepth = 1;
    var inSingle = false;
    var inDouble = false;
    final start = pos;

    while (pos < input.length && bracketDepth > 0) {
      final code = input.codeUnitAt(pos);
      if (code == 0x5C && pos + 1 < input.length) {
        pos += 2;
        continue;
      }
      if (code == 0x27 && !inDouble) {
        inSingle = !inSingle;
      } else if (code == 0x22 && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (code == 0x5B) {
          bracketDepth++;
        } else if (code == 0x5D) {
          bracketDepth--;
          if (bracketDepth == 0) {
            final inside = input.substring(start, pos).trim();
            pos++; // consume ']'
            return _buildAttrFilter(inside);
          }
        }
      }
      pos++;
    }
    return null;
  }

  static _AttrFilter? _buildAttrFilter(String inside) {
    if (inside.isEmpty) return null;
    final opMatch = _attrOpRegex.firstMatch(inside);
    if (opMatch == null) {
      if (!_isValidAttrName(inside)) return null;
      return _AttrFilter(name: inside.toLowerCase(), op: '', value: '');
    }

    final name = inside.substring(0, opMatch.start).trim().toLowerCase();
    if (!_isValidAttrName(name)) return null;
    final op = opMatch.group(0)!;
    var rawVal = inside.substring(opMatch.end).trim();

    var caseInsensitive = false;
    if (op != '~=' && rawVal.length >= 2) {
      final ciMatch = _attrCaseFlagRegex.firstMatch(rawVal);
      if (ciMatch != null) {
        rawVal = ciMatch.group(1)!;
        caseInsensitive = ciMatch.group(2)!.toLowerCase() == 'i';
      }
    }

    final value = _stripOuterQuotes(rawVal);
    final compiledRegex = op == '~=' ? _tryCompileRegex(value) : null;

    return _AttrFilter(
      name: name,
      op: op,
      value: value,
      caseInsensitive: caseInsensitive,
      regex: compiledRegex,
    );
  }

  String? _readParenContent({bool trackAllQuotes = false}) {
    pos++; // consume '('
    final start = pos;
    var depth = 1;
    var bracketDepth = 0;
    var inSingle = false;
    var inDouble = false;

    // Check if the argument itself is wrapped in quotes (e.g. :contains("a)b")).
    var firstNonWs = pos;
    while (firstNonWs < input.length &&
        _isWhitespace(input.codeUnitAt(firstNonWs))) {
      firstNonWs++;
    }
    final allowTopQuotes = firstNonWs < input.length &&
        (input.codeUnitAt(firstNonWs) == 0x22 ||
            input.codeUnitAt(firstNonWs) == 0x27);

    while (pos < input.length && depth > 0) {
      final code = input.codeUnitAt(pos);
      if (code == 0x5C && pos + 1 < input.length) {
        pos += 2;
        continue;
      }
      if (trackAllQuotes || allowTopQuotes || bracketDepth > 0) {
        if (code == 0x27 && !inDouble) {
          inSingle = !inSingle;
          pos++;
          continue;
        }
        if (code == 0x22 && !inSingle) {
          inDouble = !inDouble;
          pos++;
          continue;
        }
      }
      if (!inSingle && !inDouble) {
        if (code == 0x5B) {
          bracketDepth++;
        } else if (code == 0x5D && bracketDepth > 0) {
          bracketDepth--;
        } else if (bracketDepth == 0 && code == 0x28) {
          depth++;
        } else if (bracketDepth == 0 && code == 0x29) {
          depth--;
          if (depth == 0) {
            final content = input.substring(start, pos);
            pos++; // consume ')'
            return content;
          }
        }
      }
      pos++;
    }
    return null;
  }

  static void _registerPseudo(
    String name,
    String? rawArg,
    List<_PseudoFilter> pseudos,
    List<_PositionalFilter> positionals,
  ) {
    switch (name) {
      case 'contains':
        final needle = _stripOuterQuotes((rawArg ?? '').trim()).toLowerCase();
        pseudos.add(
          _PseudoFilter(
            (el) => JsoupCssSelector.extractNormalizedText(
              el,
            ).toLowerCase().contains(needle),
          ),
        );
      case 'containsown':
        final needle = _stripOuterQuotes((rawArg ?? '').trim()).toLowerCase();
        pseudos.add(
          _PseudoFilter(
            (el) => JsoupCssSelector.extractOwnText(
              el,
            ).toLowerCase().contains(needle),
          ),
        );
      case 'matches':
        final re = _tryCompileRegex(_stripOuterQuotes((rawArg ?? '').trim()));
        pseudos.add(
          re == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter(
                  (el) =>
                      re.hasMatch(JsoupCssSelector.extractNormalizedText(el)),
                ),
        );
      case 'matchesown':
        final re = _tryCompileRegex(_stripOuterQuotes((rawArg ?? '').trim()));
        pseudos.add(
          re == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter(
                  (el) => re.hasMatch(JsoupCssSelector.extractOwnText(el)),
                ),
        );
      case 'not':
        final group = JsoupCssSelector._parseSelectorGroup(
          (rawArg ?? '').trim(),
        );
        pseudos.add(
          group == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter(
                  (el) =>
                      !JsoupCssSelector._matchesGroupAtElement(el, group),
                ),
        );
      case 'has':
        final group = JsoupCssSelector._parseSelectorGroup(
          (rawArg ?? '').trim(),
        );
        if (group == null) {
          pseudos.add(_PseudoFilter.neverMatch);
        } else {
          pseudos.add(
            _PseudoFilter((el) {
              for (final chain in group) {
                if (JsoupCssSelector._evaluateChainFromRoots(
                  <dom.Node>[el],
                  chain,
                  includeRoot: false,
                ).isNotEmpty) {
                  return true;
                }
              }
              return false;
            }),
          );
        }
      case 'eq':
        final idx = int.tryParse((rawArg ?? '').trim());
        if (idx == null) {
          pseudos.add(_PseudoFilter.neverMatch);
        } else {
          positionals.add(_PositionalFilter(_PositionalKind.eq, idx));
        }
      case 'gt':
        final idx = int.tryParse((rawArg ?? '').trim());
        if (idx == null) {
          pseudos.add(_PseudoFilter.neverMatch);
        } else {
          positionals.add(_PositionalFilter(_PositionalKind.gt, idx));
        }
      case 'lt':
        final idx = int.tryParse((rawArg ?? '').trim());
        if (idx == null) {
          pseudos.add(_PseudoFilter.neverMatch);
        } else {
          positionals.add(_PositionalFilter(_PositionalKind.lt, idx));
        }
      case 'first':
        positionals.add(const _PositionalFilter(_PositionalKind.first));
      case 'last':
        positionals.add(const _PositionalFilter(_PositionalKind.last));
      case 'even':
        positionals.add(const _PositionalFilter(_PositionalKind.even));
      case 'odd':
        positionals.add(const _PositionalFilter(_PositionalKind.odd));
      case 'first-child':
        pseudos.add(_PseudoFilter((el) => el.previousElementSibling == null));
      case 'last-child':
        pseudos.add(_PseudoFilter((el) => el.nextElementSibling == null));
      case 'only-child':
        pseudos.add(
          _PseudoFilter(
            (el) =>
                el.previousElementSibling == null &&
                el.nextElementSibling == null,
          ),
        );
      case 'first-of-type':
        pseudos.add(_PseudoFilter((el) => _typeIndex(el) == 1));
      case 'last-of-type':
        pseudos.add(
          _PseudoFilter((el) => _typeIndex(el) == _typeCount(el)),
        );
      case 'only-of-type':
        pseudos.add(_PseudoFilter((el) => _typeCount(el) == 1));
      case 'empty':
        pseudos.add(
          _PseudoFilter(
            (el) => !el.nodes.any(
              (n) =>
                  n is dom.Element ||
                  (n is dom.Text && n.data.isNotEmpty),
            ),
          ),
        );
      case 'root':
        pseudos.add(
          _PseudoFilter(
            (el) => el.localName == 'html' && el.parentNode is dom.Document,
          ),
        );
      case 'nth-child':
        final nth = _NthSpec.tryParse(rawArg ?? '');
        pseudos.add(
          nth == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter((el) => nth.matches(_siblingIndex(el))),
        );
      case 'nth-last-child':
        final nth = _NthSpec.tryParse(rawArg ?? '');
        pseudos.add(
          nth == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter((el) => nth.matches(_reverseSiblingIndex(el))),
        );
      case 'nth-of-type':
        final nth = _NthSpec.tryParse(rawArg ?? '');
        pseudos.add(
          nth == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter((el) => nth.matches(_typeIndex(el))),
        );
      case 'nth-last-of-type':
        final nth = _NthSpec.tryParse(rawArg ?? '');
        pseudos.add(
          nth == null
              ? _PseudoFilter.neverMatch
              : _PseudoFilter((el) => nth.matches(_reverseTypeIndex(el))),
        );
      default:
        pseudos.add(_PseudoFilter.neverMatch);
    }
  }

  static int _siblingIndex(dom.Element el) {
    var count = 1;
    var cursor = el.previousElementSibling;
    while (cursor != null) {
      count++;
      cursor = cursor.previousElementSibling;
    }
    return count;
  }

  static int _reverseSiblingIndex(dom.Element el) {
    var count = 1;
    var cursor = el.nextElementSibling;
    while (cursor != null) {
      count++;
      cursor = cursor.nextElementSibling;
    }
    return count;
  }

  static int _typeIndex(dom.Element el) {
    final tag = el.localName;
    var count = 1;
    var cursor = el.previousElementSibling;
    while (cursor != null) {
      if (cursor.localName == tag) count++;
      cursor = cursor.previousElementSibling;
    }
    return count;
  }

  static int _reverseTypeIndex(dom.Element el) {
    final tag = el.localName;
    var count = 1;
    var cursor = el.nextElementSibling;
    while (cursor != null) {
      if (cursor.localName == tag) count++;
      cursor = cursor.nextElementSibling;
    }
    return count;
  }

  static int _typeCount(dom.Element el) {
    final p = el.parentNode;
    if (p == null) return 1;
    final tag = el.localName;
    var count = 0;
    for (final sibling in p.children) {
      if (sibling.localName == tag) count++;
    }
    return count == 0 ? 1 : count;
  }

  static RegExp? _tryCompileRegex(String pattern) {
    if (pattern.isEmpty) return null;
    return JsoupCssSelector._compiledRegexCache.getOrPut(pattern, () {
      try {
        return RegExp(pattern);
      } on FormatException {
        return null;
      }
    });
  }

  bool _skipWhitespace() {
    var skipped = false;
    while (pos < input.length && _isWhitespace(input.codeUnitAt(pos))) {
      pos++;
      skipped = true;
    }
    return skipped;
  }

  String _readIdentifier() {
    final sb = StringBuffer();
    while (pos < input.length) {
      final code = input.codeUnitAt(pos);
      if (code == 0x5C && pos + 1 < input.length) {
        pos++;
        sb.writeCharCode(input.codeUnitAt(pos++));
        continue;
      }
      if (_isWhitespace(code) ||
          _isCombinatorChar(code) ||
          code == 0x23 ||
          code == 0x2E ||
          code == 0x5B ||
          code == 0x3A ||
          code == 0x28 ||
          code == 0x29 ||
          code == 0x2C) {
        break;
      }
      sb.writeCharCode(code);
      pos++;
    }
    return sb.toString();
  }

  String _readTagName() {
    final start = pos;
    while (pos < input.length) {
      final code = input.codeUnitAt(pos);
      if (_isIdentChar(code) || code == 0x7C) {
        pos++;
      } else {
        break;
      }
    }
    return input.substring(start, pos);
  }

  static bool _isWhitespace(int code) =>
      code == 0x20 ||
      code == 0x09 ||
      code == 0x0A ||
      code == 0x0D ||
      code == 0x0C;

  static bool _isCombinatorChar(int code) =>
      code == 0x3E || // '>'
      code == 0x2B || // '+'
      code == 0x7E; // '~'

  static bool _isIdentStart(int code) =>
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x41 && code <= 0x5A) ||
      code == 0x5F ||
      code == 0x2D ||
      code >= 0x80;

  static bool _isIdentChar(int code) =>
      _isIdentStart(code) || (code >= 0x30 && code <= 0x39);

  static bool _isValidAttrName(String name) =>
      _validAttrNameRegex.hasMatch(name);

  static final RegExp _validAttrNameRegex = RegExp(
    r'^[a-zA-Z_:][a-zA-Z0-9_.:-]*$',
  );
  static final RegExp _attrCaseFlagRegex = RegExp(
    r'''^(['"].*['"])\s+([iIsS])$''',
    dotAll: true,
  );
  static final RegExp _attrOpRegex = RegExp(r'(?:!=|\^=|\$=|\*=|~=|\|=|=)');

  static String _stripOuterQuotes(String raw) {
    if (raw.length >= 2) {
      final first = raw[0];
      final last = raw[raw.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        return raw.substring(1, raw.length - 1);
      }
    }
    return raw;
  }
}

class _SelectorStep {
  final String combinator;
  final _CompoundSelector compound;

  const _SelectorStep(this.combinator, this.compound);
}

class _CompoundSelector {
  final String? tagName;
  final List<String> ids;
  final List<String> classes;
  final List<_AttrFilter> attrs;
  final List<_PseudoFilter> pseudos;
  final List<_PositionalFilter> positionals;

  const _CompoundSelector({
    required this.tagName,
    required this.ids,
    required this.classes,
    required this.attrs,
    required this.pseudos,
    required this.positionals,
  });
}

class _AttrFilter {
  final String name;
  final String op;
  final String value;
  final bool caseInsensitive;
  final RegExp? regex;

  const _AttrFilter({
    required this.name,
    required this.op,
    required this.value,
    this.caseInsensitive = false,
    this.regex,
  });
}

class _PseudoFilter {
  static final _PseudoFilter neverMatch = _PseudoFilter((_) => false);

  final bool Function(dom.Element el) matches;

  const _PseudoFilter(this.matches);
}

enum _PositionalKind { eq, gt, lt, first, last, even, odd }

class _PositionalFilter {
  final _PositionalKind kind;
  final int? index;

  const _PositionalFilter(this.kind, [this.index]);
}

class _NthSpec {
  final int a;
  final int b;

  const _NthSpec(this.a, this.b);

  bool matches(int index1Based) {
    if (index1Based < 1) return false;
    if (a == 0) return index1Based == b;
    final diff = index1Based - b;
    if (diff % a != 0) return false;
    return diff ~/ a >= 0;
  }

  static final RegExp _nthPatternRegex = RegExp(r'^([+-]?\d*)n([+-]\d+)?$');

  static _NthSpec? tryParse(String raw) {
    final normalized = raw
        .replaceAll(JsoupCssSelector._whitespaceSplitRegex, '')
        .toLowerCase();
    if (normalized.isEmpty) return null;
    if (normalized == 'odd') return const _NthSpec(2, 1);
    if (normalized == 'even') return const _NthSpec(2, 0);

    final simple = int.tryParse(normalized);
    if (simple != null) return _NthSpec(0, simple);

    final match = _nthPatternRegex.firstMatch(normalized);
    if (match == null) return null;
    final aStr = match.group(1)!;
    final bStr = match.group(2);
    final int a;
    if (aStr.isEmpty || aStr == '+') {
      a = 1;
    } else if (aStr == '-') {
      a = -1;
    } else {
      final parsed = int.tryParse(aStr);
      if (parsed == null) return null;
      a = parsed;
    }
    final b = bStr == null ? 0 : int.tryParse(bStr);
    if (b == null) return null;
    return _NthSpec(a, b);
  }
}

class _BoundedSelectorLruCache<K extends Object, V> {
  final int capacity;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  _BoundedSelectorLruCache(this.capacity) : assert(capacity > 0);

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
