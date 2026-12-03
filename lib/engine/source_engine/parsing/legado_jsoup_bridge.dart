import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'jsoup_css_selector.dart';

/// Pure-Dart `org.jsoup.Jsoup` DOM bridge for QuickJS execution sessions.
///
/// Parses HTML documents via `package:html`, assigns per-session integer node
/// handles (`int` IDs) for documents, elements, and text nodes, evaluates CSS +
/// common Jsoup extended selectors via [JsoupCssSelector] without throwing, and
/// exposes `HostSyncCallback`-compatible `__jsoup*` host functions alongside
/// [jsPrelude] for `org.jsoup.Jsoup`, `Packages.org.jsoup.Jsoup`, `Jsoup`,
/// `Connection`, `importClass`, `Element`, `TextNode`, and array-backed
/// `Elements`.
class LegadoJsoupBridge {
  final Map<int, _JsoupNodeEntry> _nodes = <int, _JsoupNodeEntry>{};
  final Map<dom.Node, int> _nodeToId = Map<dom.Node, int>.identity();
  int _nextId = 1;
  bool _disposed = false;

  /// Number of live DOM node handles tracked in this session.
  int get handleCount => _nodes.length;

  /// Whether [dispose] has been called on this bridge.
  bool get isDisposed => _disposed;

  /// Parses [html] (optionally anchored at [baseUri]) and returns the root
  /// document handle ID.
  int parse(String html, [String? baseUri]) {
    if (_disposed) {
      throw StateError('LegadoJsoupBridge has already been disposed.');
    }
    final doc = html_parser.parse(html);
    var resolvedBase = baseUri?.trim() ?? '';
    if (resolvedBase.isEmpty) {
      final baseEl = doc.head?.querySelector('base[href]');
      final baseHref = baseEl?.attributes['href']?.trim() ?? '';
      if (baseHref.isNotEmpty) {
        resolvedBase = baseHref;
      }
    }
    return _registerNode(doc, resolvedBase);
  }

  /// Evaluates a CSS or Jsoup extended [selector] rooted at [nodeId].
  ///
  /// Returns matching element handle IDs in document order, or an empty list
  /// if [nodeId] is invalid or [selector] is malformed/unsupported.
  List<int> select(int nodeId, String selector) {
    final entry = _lookup(nodeId);
    if (entry == null) return const <int>[];
    final matches = JsoupCssSelector.select(entry.node, selector);
    return _registerElements(matches, entry.baseUri);
  }

  /// Evaluates [selector] across multiple root [nodeIds], deduplicating matches
  /// in traversal order.
  List<int> selectMany(List<int> nodeIds, String selector) {
    if (_disposed || nodeIds.isEmpty) return const <int>[];
    final roots = <dom.Node>[];
    var fallbackBaseUri = '';
    final idBaseMap = Map<dom.Element, String>.identity();

    for (final id in nodeIds) {
      final entry = _lookup(id);
      if (entry == null) continue;
      if (fallbackBaseUri.isEmpty && entry.baseUri.isNotEmpty) {
        fallbackBaseUri = entry.baseUri;
      }
      roots.add(entry.node);
      if (entry.node is dom.Element) {
        idBaseMap[entry.node as dom.Element] = entry.baseUri;
      }
    }
    if (roots.isEmpty) return const <int>[];

    final matches = JsoupCssSelector.selectFromRoots(roots, selector);
    final seen = Set<dom.Element>.identity();
    final out = <int>[];
    for (final el in matches) {
      if (seen.add(el)) {
        out.add(_registerNode(el, idBaseMap[el] ?? fallbackBaseUri));
      }
    }
    return out;
  }

  /// Returns the first element matching [selector] rooted at [nodeId], or `null`.
  int? selectFirst(int nodeId, String selector) {
    final ids = select(nodeId, selector);
    return ids.isEmpty ? null : ids.first;
  }

  /// Finds the first element with `id == id` in the subtree rooted at [nodeId].
  int? getElementById(int nodeId, String id) {
    final entry = _lookup(nodeId);
    if (entry == null || id.isEmpty) return null;
    for (final el in JsoupCssSelector.walkElements(entry.node)) {
      if (el.id == id) {
        return _registerNode(el, entry.baseUri);
      }
    }
    return null;
  }

  /// Finds all elements matching [tagName] (case-insensitive, or `*`) in the
  /// subtree rooted at [nodeId].
  List<int> getElementsByTag(int nodeId, String tagName) {
    final entry = _lookup(nodeId);
    final needle = tagName.trim().toLowerCase();
    if (entry == null || needle.isEmpty) return const <int>[];
    final out = <int>[];
    for (final el in JsoupCssSelector.walkElements(entry.node)) {
      if (needle == '*' || el.localName == needle) {
        out.add(_registerNode(el, entry.baseUri));
      }
    }
    return out;
  }

  /// Finds all elements having CSS class [className] in the subtree rooted at
  /// [nodeId].
  List<int> getElementsByClass(int nodeId, String className) {
    final entry = _lookup(nodeId);
    final needle = className.trim();
    if (entry == null || needle.isEmpty) return const <int>[];
    final out = <int>[];
    for (final el in JsoupCssSelector.walkElements(entry.node)) {
      if (JsoupCssSelector.hasCssClass(el, needle)) {
        out.add(_registerNode(el, entry.baseUri));
      }
    }
    return out;
  }

  /// Finds all elements possessing attribute [key] in the subtree rooted at
  /// [nodeId].
  List<int> getElementsByAttribute(int nodeId, String key) {
    final entry = _lookup(nodeId);
    final needle = key.trim();
    if (entry == null || needle.isEmpty) return const <int>[];
    final out = <int>[];
    for (final el in JsoupCssSelector.walkElements(entry.node)) {
      if (JsoupCssSelector.findAttributeValue(el, needle) != null) {
        out.add(_registerNode(el, entry.baseUri));
      }
    }
    return out;
  }

  /// Finds all elements possessing attribute [key] equal to [value] in the
  /// subtree rooted at [nodeId].
  List<int> getElementsByAttributeValue(
    int nodeId,
    String key,
    String value,
  ) {
    final entry = _lookup(nodeId);
    final needle = key.trim();
    if (entry == null || needle.isEmpty) return const <int>[];
    final out = <int>[];
    for (final el in JsoupCssSelector.walkElements(entry.node)) {
      if (JsoupCssSelector.findAttributeValue(el, needle) == value) {
        out.add(_registerNode(el, entry.baseUri));
      }
    }
    return out;
  }

  /// Returns normalized combined text of [nodeId] and its descendants (Jsoup
  /// `Element.text()` / `TextNode.text()` semantics).
  String text(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    return JsoupCssSelector.extractNormalizedText(entry.node);
  }

  /// Replaces the text content of [nodeId].
  void setText(int nodeId, String value) {
    final entry = _lookup(nodeId);
    if (entry == null) return;
    final node = entry.node;
    if (node is dom.Text) {
      node.data = value;
      return;
    }
    if (node is dom.Element) {
      for (final child in node.nodes.toList(growable: false)) {
        child.remove();
      }
      if (value.isNotEmpty) {
        node.append(dom.Text(value));
      }
    }
  }

  /// Returns the unnormalized text data for a text node, or normalized text
  /// for elements.
  String wholeText(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    if (node is dom.Text) return node.data;
    return JsoupCssSelector.extractNormalizedText(node);
  }

  /// Returns normalized text owned directly by [nodeId] (Jsoup
  /// `Element.ownText()` semantics).
  String ownText(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    return JsoupCssSelector.extractOwnText(entry.node);
  }

  /// Returns the inner HTML of [nodeId] (Jsoup `Element.html()` semantics).
  String html(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    if (node is dom.Element) return node.innerHtml;
    if (node is dom.Document) return node.outerHtml;
    return '';
  }

  /// Returns the outer HTML of [nodeId].
  String outerHtml(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    if (node is dom.Element) return node.outerHtml;
    if (node is dom.Document) return node.outerHtml;
    if (node is dom.Text) return node.data;
    return '';
  }

  /// Returns the value of [attributeKey] on [nodeId], or `''` if absent.
  ///
  /// Supports Jsoup's `abs:<attr>` prefix (e.g. `abs:href`, `abs:src`) by
  /// resolving against the document's `baseUri`.
  String attr(int nodeId, String attributeKey) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final key = attributeKey.trim();
    if (key.isEmpty) return '';
    if (_hasAbsPrefix(key)) {
      return absUrl(nodeId, key.substring(4));
    }
    final node = entry.node;
    if (node is! dom.Element) return '';
    return JsoupCssSelector.findAttributeValue(node, key) ?? '';
  }

  /// Sets attribute [attributeKey] to [value] on [nodeId].
  void setAttr(int nodeId, String attributeKey, String value) {
    final entry = _lookup(nodeId);
    if (entry == null) return;
    final key = attributeKey.trim();
    final node = entry.node;
    if (node is! dom.Element || key.isEmpty) return;
    final lower = key.toLowerCase();
    final existingKeys = node.attributes.keys
        .where((k) => k != key && k.toString().toLowerCase() == lower)
        .toList(growable: false);
    for (final k in existingKeys) {
      node.attributes.remove(k);
    }
    node.attributes[key] = value;
  }

  /// Removes attribute [attributeKey] from [nodeId].
  void removeAttr(int nodeId, String attributeKey) {
    final entry = _lookup(nodeId);
    if (entry == null) return;
    final key = attributeKey.trim();
    final node = entry.node;
    if (node is! dom.Element || key.isEmpty) return;
    final lower = key.toLowerCase();
    final keysToRemove = node.attributes.keys
        .where((k) => k == key || k.toString().toLowerCase() == lower)
        .toList(growable: false);
    for (final k in keysToRemove) {
      node.attributes.remove(k);
    }
  }

  /// Resolves attribute [attributeKey] (e.g. `href`, `src`) against the
  /// session's `baseUri`. Returns `''` if the attribute is missing or cannot be
  /// resolved to an absolute URL.
  String absUrl(int nodeId, String attributeKey) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    if (node is! dom.Element) return '';
    final key = attributeKey.trim();
    if (key.isEmpty) return '';
    final raw = (JsoupCssSelector.findAttributeValue(node, key) ?? '').trim();
    if (raw.isEmpty) return '';
    return _resolveAbsoluteUrl(raw, entry.baseUri);
  }

  /// Returns the tag name of [nodeId] (`'#root'` for parsed documents).
  String tagName(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    if (node is dom.Document) return '#root';
    if (node is dom.Element) return node.localName ?? '';
    if (node is dom.Text) return '#text';
    return '';
  }

  /// Returns the `id` attribute of [nodeId], or `''`.
  String id(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    return node is dom.Element ? node.id : '';
  }

  /// Returns the `class` attribute of [nodeId], or `''`.
  String className(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return '';
    final node = entry.node;
    return node is dom.Element ? node.className : '';
  }

  /// Returns `true` if [nodeId] has [attributeKey] (including non-empty
  /// `abs:<attr>` resolution).
  bool hasAttr(int nodeId, String attributeKey) {
    final entry = _lookup(nodeId);
    if (entry == null) return false;
    final key = attributeKey.trim();
    if (key.isEmpty) return false;
    if (_hasAbsPrefix(key)) {
      return absUrl(nodeId, key.substring(4)).isNotEmpty;
    }
    final node = entry.node;
    return node is dom.Element &&
        JsoupCssSelector.findAttributeValue(node, key) != null;
  }

  /// Returns `true` if [nodeId] has CSS class [className].
  bool hasClass(int nodeId, String className) {
    final entry = _lookup(nodeId);
    if (entry == null) return false;
    final needle = className.trim();
    if (needle.isEmpty) return false;
    final node = entry.node;
    return node is dom.Element && JsoupCssSelector.hasCssClass(node, needle);
  }

  /// Detaches [nodeId] cleanly from its parent in the DOM tree.
  void remove(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return;
    if (entry.node is dom.Document) return;
    entry.node.remove();
  }

  /// Removes all child nodes from [nodeId].
  void empty(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return;
    final node = entry.node;
    if (node is dom.Element || node is dom.Document) {
      for (final child in node.nodes.toList(growable: false)) {
        child.remove();
      }
    }
  }

  /// Returns child element handle IDs of [nodeId].
  List<int> children(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return const <int>[];
    return _registerElements(entry.node.children, entry.baseUri);
  }

  /// Returns direct `dom.Text` child handle IDs of [nodeId].
  List<int> textNodes(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return const <int>[];
    final out = <int>[];
    for (final child in entry.node.nodes) {
      if (child is dom.Text && child.data.isNotEmpty) {
        out.add(_registerNode(child, entry.baseUri));
      }
    }
    return out;
  }

  /// Returns the `<body>` element handle ID for a document or element tree.
  int? body(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return null;
    final node = entry.node;
    if (node is dom.Document) {
      final b = node.body;
      return b == null ? null : _registerNode(b, entry.baseUri);
    }
    if (node is dom.Element) {
      if (node.localName == 'body') return nodeId;
      for (final el in JsoupCssSelector.walkElements(node)) {
        if (el.localName == 'body') {
          return _registerNode(el, entry.baseUri);
        }
      }
      var cursor = node.parentNode;
      while (cursor != null) {
        if (cursor is dom.Document) {
          final b = cursor.body;
          return b == null ? null : _registerNode(b, entry.baseUri);
        }
        cursor = cursor.parentNode;
      }
    }
    return null;
  }

  /// Returns the parent node handle ID of [nodeId], or `null` if detached/root.
  int? parent(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return null;
    final p = entry.node.parentNode;
    if (p is dom.Element || p is dom.Document) {
      return _registerNode(p!, entry.baseUri);
    }
    return null;
  }

  /// Returns ancestor element handle IDs of [nodeId] from nearest parent to root
  /// element (excluding `Document`).
  List<int> parents(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return const <int>[];
    final out = <int>[];
    var cursor = entry.node.parentNode;
    while (cursor is dom.Element) {
      out.add(_registerNode(cursor, entry.baseUri));
      cursor = cursor.parentNode;
    }
    return out;
  }

  /// Returns sibling element handle IDs of [nodeId] excluding [nodeId] itself.
  List<int> siblingElements(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return const <int>[];
    final node = entry.node;
    if (node is! dom.Element) return const <int>[];
    final p = node.parentNode;
    if (p == null) return const <int>[];
    return _registerElements(
      p.children.where((c) => !identical(c, node)),
      entry.baseUri,
    );
  }

  /// Returns the next sibling element handle ID of [nodeId], or `null`.
  int? nextElementSibling(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return null;
    final node = entry.node;
    if (node is! dom.Element) return null;
    final sib = node.nextElementSibling;
    return sib == null ? null : _registerNode(sib, entry.baseUri);
  }

  /// Returns the previous sibling element handle ID of [nodeId], or `null`.
  int? previousElementSibling(int nodeId) {
    final entry = _lookup(nodeId);
    if (entry == null) return null;
    final node = entry.node;
    if (node is! dom.Element) return null;
    final sib = node.previousElementSibling;
    return sib == null ? null : _registerNode(sib, entry.baseUri);
  }

  /// Releases all tracked DOM node handles for this session.
  void dispose() {
    _disposed = true;
    _nodes.clear();
    _nodeToId.clear();
  }

  /// Builds synchronous host callbacks (`__jsoup*`) compatible with
  /// `QjsSandboxRuntime(syncHostFunctions: ...)`.
  Map<String, Object? Function(List<Object?>)> buildSyncHostFunctions() {
    return <String, Object? Function(List<Object?>)>{
      '__jsoupParse': (args) =>
          parse(_argString(args, 0), _argOptionalString(args, 1)),
      '__jsoupSelect': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return const <int>[];
        return select(nodeId, _argString(args, 1));
      },
      '__jsoupSelectMany': (args) =>
          selectMany(_argIntList(args, 0), _argString(args, 1)),
      '__jsoupSelectFirst': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return null;
        return selectFirst(nodeId, _argString(args, 1));
      },
      '__jsoupGetElementById': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return null;
        return getElementById(nodeId, _argString(args, 1));
      },
      '__jsoupGetElementsByTag': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return const <int>[];
        return getElementsByTag(nodeId, _argString(args, 1));
      },
      '__jsoupGetElementsByClass': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return const <int>[];
        return getElementsByClass(nodeId, _argString(args, 1));
      },
      '__jsoupGetElementsByAttribute': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return const <int>[];
        return getElementsByAttribute(nodeId, _argString(args, 1));
      },
      '__jsoupGetElementsByAttributeValue': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId == null) return const <int>[];
        return getElementsByAttributeValue(
          nodeId,
          _argString(args, 1),
          _argString(args, 2),
        );
      },
      '__jsoupText': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : text(nodeId);
      },
      '__jsoupSetText': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId != null) setText(nodeId, _argString(args, 1));
        return null;
      },
      '__jsoupWholeText': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : wholeText(nodeId);
      },
      '__jsoupOwnText': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : ownText(nodeId);
      },
      '__jsoupHtml': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : html(nodeId);
      },
      '__jsoupOuterHtml': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : outerHtml(nodeId);
      },
      '__jsoupAttr': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : attr(nodeId, _argString(args, 1));
      },
      '__jsoupSetAttr': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId != null) {
          setAttr(nodeId, _argString(args, 1), _argString(args, 2));
        }
        return null;
      },
      '__jsoupRemoveAttr': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId != null) removeAttr(nodeId, _argString(args, 1));
        return null;
      },
      '__jsoupAbsUrl': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : absUrl(nodeId, _argString(args, 1));
      },
      '__jsoupTagName': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : tagName(nodeId);
      },
      '__jsoupId': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : id(nodeId);
      },
      '__jsoupClassName': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? '' : className(nodeId);
      },
      '__jsoupHasAttr': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId != null && hasAttr(nodeId, _argString(args, 1));
      },
      '__jsoupHasClass': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId != null && hasClass(nodeId, _argString(args, 1));
      },
      '__jsoupRemove': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId != null) remove(nodeId);
        return null;
      },
      '__jsoupEmpty': (args) {
        final nodeId = _argInt(args, 0);
        if (nodeId != null) empty(nodeId);
        return null;
      },
      '__jsoupChildren': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? const <int>[] : children(nodeId);
      },
      '__jsoupTextNodes': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? const <int>[] : textNodes(nodeId);
      },
      '__jsoupBody': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? null : body(nodeId);
      },
      '__jsoupParent': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? null : parent(nodeId);
      },
      '__jsoupParents': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? const <int>[] : parents(nodeId);
      },
      '__jsoupSiblingElements': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? const <int>[] : siblingElements(nodeId);
      },
      '__jsoupNextElementSibling': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? null : nextElementSibling(nodeId);
      },
      '__jsoupPreviousElementSibling': (args) {
        final nodeId = _argInt(args, 0);
        return nodeId == null ? null : previousElementSibling(nodeId);
      },
    };
  }

  /// Idempotent ES2020/QuickJS prelude defining `org.jsoup.Jsoup`,
  /// `org.jsoup.Connection`, `Packages.org.jsoup.*`, global `Jsoup`, safe
  /// `importClass`, `Element`, `TextNode`, and array-backed `Elements`.
  ///
  /// Uses non-enumerable ES6 class methods (and no `Proxy`) so `for (i in els)`,
  /// `for (el of els)`, `els[i]`, `els.length`, `.map`, `.forEach`, and
  /// `.flatMap` all work cleanly inside hardened QuickJS.
  static const String jsPrelude = r'''
(function(g) {
  if (g.__legadoJsoupInstalled) return;
  g.__legadoJsoupInstalled = true;

  function __attachJavaListMethods(arr) {
    if (!Array.isArray(arr)) return arr;
    Object.defineProperties(arr, {
      size: {
        value: function() { return this.length; },
        enumerable: false,
        configurable: true
      },
      isEmpty: {
        value: function() { return this.length === 0; },
        enumerable: false,
        configurable: true
      },
      get: {
        value: function(index) {
          const i = Number(index);
          return Number.isInteger(i) && i >= 0 && i < this.length ? this[i] : null;
        },
        enumerable: false,
        configurable: true
      },
      contains: {
        value: function(val) {
          if (val && typeof val === 'object' && val.__id != null) {
            for (let i = 0; i < this.length; i++) {
              if (this[i] && this[i].__id === val.__id) return true;
            }
            return false;
          }
          return this.indexOf(val) >= 0;
        },
        enumerable: false,
        configurable: true
      },
      add: {
        value: function(item) {
          this.push(item);
          return true;
        },
        enumerable: false,
        configurable: true
      },
      clear: {
        value: function() {
          this.length = 0;
        },
        enumerable: false,
        configurable: true
      },
      remove: {
        value: function(arg) {
          if (typeof arg === 'number' && Number.isInteger(arg)) {
            if (arg < 0 || arg >= this.length) {
              throw new RangeError('IndexOutOfBoundsException: ' + arg);
            }
            return this.splice(arg, 1)[0];
          }
          const idx = (arg && typeof arg === 'object' && arg.__id != null)
            ? this.findIndex(function(x) { return x && x.__id === arg.__id; })
            : this.indexOf(arg);
          if (idx >= 0) {
            this.splice(idx, 1);
            return true;
          }
          return false;
        },
        enumerable: false,
        configurable: true
      },
      subList: {
        value: function(fromIndex, toIndex) {
          const parent = this;
          const start = Math.max(0, Math.min(parent.length, Number(fromIndex) || 0));
          const end = Math.max(start, Math.min(parent.length, Number(toIndex) || 0));
          const sub = __attachJavaListMethods(parent.slice(start, end));
          let cleared = false;
          Object.defineProperty(sub, 'clear', {
            value: function() {
              if (!cleared) {
                cleared = true;
                parent.splice(start, end - start);
              }
              sub.length = 0;
            },
            enumerable: false,
            configurable: true
          });
          return sub;
        },
        enumerable: false,
        configurable: true
      },
      toArray: {
        value: function() { return Array.from(this); },
        enumerable: false,
        configurable: true
      },
      iterator: {
        value: function() {
          const items = this;
          let idx = 0;
          return {
            hasNext: function() { return idx < items.length; },
            next: function() {
              if (idx >= items.length) {
                throw new RangeError('NoSuchElementException');
              }
              return items[idx++];
            }
          };
        },
        enumerable: false,
        configurable: true
      }
    });
    return arr;
  }
  g.__attachJavaListMethods = __attachJavaListMethods;

  function makeElements(ids) {
    const arr = new Elements();
    if (Array.isArray(ids)) {
      for (let i = 0; i < ids.length; i++) {
        arr.push(new Element(ids[i]));
      }
    }
    return arr;
  }

  class TextNode {
    constructor(id) {
      Object.defineProperty(this, '__id', {
        value: id,
        writable: false,
        enumerable: false,
        configurable: false
      });
    }
    text(value) {
      if (arguments.length >= 1) {
        host.__jsoupSetText(this.__id, value == null ? '' : String(value));
        return this;
      }
      return host.__jsoupText(this.__id);
    }
    getWholeText() {
      return host.__jsoupWholeText(this.__id);
    }
    isBlank() {
      return this.text().length === 0;
    }
    remove() {
      host.__jsoupRemove(this.__id);
      return this;
    }
    toString() {
      return this.getWholeText();
    }
  }

  class Element {
    constructor(id) {
      Object.defineProperty(this, '__id', {
        value: id,
        writable: false,
        enumerable: false,
        configurable: false
      });
    }
    select(selector) {
      return makeElements(host.__jsoupSelect(this.__id, selector == null ? '' : String(selector)));
    }
    selectFirst(selector) {
      const id = host.__jsoupSelectFirst(this.__id, selector == null ? '' : String(selector));
      return id == null ? null : new Element(id);
    }
    getElementById(id) {
      const found = host.__jsoupGetElementById(this.__id, id == null ? '' : String(id));
      return found == null ? null : new Element(found);
    }
    getElementsByTag(tagName) {
      return makeElements(host.__jsoupGetElementsByTag(this.__id, tagName == null ? '' : String(tagName)));
    }
    getElementsByClass(className) {
      return makeElements(host.__jsoupGetElementsByClass(this.__id, className == null ? '' : String(className)));
    }
    getElementsByAttribute(key) {
      return makeElements(host.__jsoupGetElementsByAttribute(this.__id, key == null ? '' : String(key)));
    }
    getElementsByAttributeValue(key, value) {
      return makeElements(host.__jsoupGetElementsByAttributeValue(
        this.__id,
        key == null ? '' : String(key),
        value == null ? '' : String(value)
      ));
    }
    text(value) {
      if (arguments.length >= 1) {
        host.__jsoupSetText(this.__id, value == null ? '' : String(value));
        return this;
      }
      return host.__jsoupText(this.__id);
    }
    ownText() {
      return host.__jsoupOwnText(this.__id);
    }
    html() {
      return host.__jsoupHtml(this.__id);
    }
    outerHtml() {
      return host.__jsoupOuterHtml(this.__id);
    }
    attr(key, value) {
      const k = key == null ? '' : String(key);
      if (arguments.length >= 2) {
        host.__jsoupSetAttr(this.__id, k, value == null ? '' : String(value));
        return this;
      }
      return host.__jsoupAttr(this.__id, k);
    }
    removeAttr(key) {
      host.__jsoupRemoveAttr(this.__id, key == null ? '' : String(key));
      return this;
    }
    absUrl(key) {
      return host.__jsoupAbsUrl(this.__id, key == null ? '' : String(key));
    }
    tagName() {
      return host.__jsoupTagName(this.__id);
    }
    nodeName() {
      return host.__jsoupTagName(this.__id);
    }
    id() {
      return host.__jsoupId(this.__id);
    }
    className() {
      return host.__jsoupClassName(this.__id);
    }
    hasAttr(key) {
      return Boolean(host.__jsoupHasAttr(this.__id, key == null ? '' : String(key)));
    }
    hasClass(className) {
      return Boolean(host.__jsoupHasClass(this.__id, className == null ? '' : String(className)));
    }
    remove() {
      host.__jsoupRemove(this.__id);
      return this;
    }
    empty() {
      host.__jsoupEmpty(this.__id);
      return this;
    }
    children() {
      return makeElements(host.__jsoupChildren(this.__id));
    }
    child(index) {
      const ch = this.children();
      return ch.get(index);
    }
    textNodes() {
      const ids = host.__jsoupTextNodes(this.__id);
      const out = [];
      if (Array.isArray(ids)) {
        for (let i = 0; i < ids.length; i++) {
          out.push(new TextNode(ids[i]));
        }
      }
      Object.defineProperties(out, {
        size: { value: function() { return this.length; }, enumerable: false },
        isEmpty: { value: function() { return this.length === 0; }, enumerable: false },
        get: {
          value: function(index) {
            const i = Number(index);
            return Number.isInteger(i) && i >= 0 && i < this.length ? this[i] : null;
          },
          enumerable: false
        }
      });
      return out;
    }
    body() {
      const bid = host.__jsoupBody(this.__id);
      return bid == null ? null : new Element(bid);
    }
    parent() {
      const pid = host.__jsoupParent(this.__id);
      return pid == null ? null : new Element(pid);
    }
    parents() {
      return makeElements(host.__jsoupParents(this.__id));
    }
    siblingElements() {
      return makeElements(host.__jsoupSiblingElements(this.__id));
    }
    nextElementSibling() {
      const nid = host.__jsoupNextElementSibling(this.__id);
      return nid == null ? null : new Element(nid);
    }
    previousElementSibling() {
      const pid = host.__jsoupPreviousElementSibling(this.__id);
      return pid == null ? null : new Element(pid);
    }
    toString() {
      return this.outerHtml();
    }
  }

  class Elements extends Array {
    static get [Symbol.species]() {
      return Array;
    }
    select(selector) {
      const ids = [];
      for (let i = 0; i < this.length; i++) {
        ids.push(this[i].__id);
      }
      return makeElements(host.__jsoupSelectMany(ids, selector == null ? '' : String(selector)));
    }
    selectFirst(selector) {
      const matched = this.select(selector);
      return matched.first();
    }
    text() {
      const parts = [];
      for (let i = 0; i < this.length; i++) {
        const t = this[i].text();
        if (t.length > 0) parts.push(t);
      }
      return parts.join(' ');
    }
    ownText() {
      const parts = [];
      for (let i = 0; i < this.length; i++) {
        const t = this[i].ownText();
        if (t.length > 0) parts.push(t);
      }
      return parts.join(' ');
    }
    html() {
      const parts = [];
      for (let i = 0; i < this.length; i++) {
        parts.push(this[i].html());
      }
      return parts.join('\n');
    }
    outerHtml() {
      const parts = [];
      for (let i = 0; i < this.length; i++) {
        parts.push(this[i].outerHtml());
      }
      return parts.join('\n');
    }
    attr(key, value) {
      const k = key == null ? '' : String(key);
      if (arguments.length >= 2) {
        const v = value == null ? '' : String(value);
        for (let i = 0; i < this.length; i++) {
          this[i].attr(k, v);
        }
        return this;
      }
      for (let i = 0; i < this.length; i++) {
        if (this[i].hasAttr(k)) {
          return this[i].attr(k);
        }
      }
      return '';
    }
    removeAttr(key) {
      const k = key == null ? '' : String(key);
      for (let i = 0; i < this.length; i++) {
        this[i].removeAttr(k);
      }
      return this;
    }
    absUrl(key) {
      const k = key == null ? '' : String(key);
      for (let i = 0; i < this.length; i++) {
        const v = this[i].absUrl(k);
        if (v.length > 0) return v;
      }
      return '';
    }
    hasAttr(key) {
      const k = key == null ? '' : String(key);
      for (let i = 0; i < this.length; i++) {
        if (this[i].hasAttr(k)) return true;
      }
      return false;
    }
    hasClass(className) {
      const c = className == null ? '' : String(className);
      for (let i = 0; i < this.length; i++) {
        if (this[i].hasClass(c)) return true;
      }
      return false;
    }
    first() {
      return this.length > 0 ? this[0] : null;
    }
    last() {
      return this.length > 0 ? this[this.length - 1] : null;
    }
    get(index) {
      const i = Number(index);
      if (!Number.isInteger(i) || i < 0 || i >= this.length) return null;
      return this[i];
    }
    size() {
      return this.length;
    }
    eq(index) {
      const out = new Elements();
      const i = Number(index);
      if (Number.isInteger(i)) {
        const resolved = i < 0 ? this.length + i : i;
        if (resolved >= 0 && resolved < this.length) {
          out.push(this[resolved]);
        }
      }
      return out;
    }
    isEmpty() {
      return this.length === 0;
    }
    remove(arg) {
      if (arguments.length === 0) {
        for (let i = 0; i < this.length; i++) {
          this[i].remove();
        }
        return this;
      }
      if (typeof arg === 'number' && Number.isInteger(arg)) {
        if (arg < 0 || arg >= this.length) {
          throw new RangeError('IndexOutOfBoundsException: ' + arg);
        }
        return this.splice(arg, 1)[0];
      }
      const idx = (arg && typeof arg === 'object' && arg.__id != null)
        ? this.findIndex(function(x) { return x && x.__id === arg.__id; })
        : this.indexOf(arg);
      if (idx >= 0) {
        this.splice(idx, 1);
        return true;
      }
      return false;
    }
    contains(val) {
      if (val && typeof val === 'object' && val.__id != null) {
        for (let i = 0; i < this.length; i++) {
          if (this[i] && this[i].__id === val.__id) return true;
        }
        return false;
      }
      return this.indexOf(val) >= 0;
    }
    add(el) {
      if (el == null) return false;
      this.push(el);
      return true;
    }
    clear() {
      this.length = 0;
    }
    subList(fromIndex, toIndex) {
      const parent = this;
      const start = Math.max(0, Math.min(parent.length, Number(fromIndex) || 0));
      const end = Math.max(start, Math.min(parent.length, Number(toIndex) || 0));
      const sub = new Elements();
      for (let i = start; i < end; i++) {
        sub.push(parent[i]);
      }
      let cleared = false;
      sub.clear = function() {
        if (!cleared) {
          cleared = true;
          parent.splice(start, end - start);
        }
        sub.length = 0;
      };
      return sub;
    }
    empty() {
      for (let i = 0; i < this.length; i++) {
        this[i].empty();
      }
      return this;
    }
    parents() {
      const seen = new Set();
      const out = new Elements();
      for (let i = 0; i < this.length; i++) {
        const ps = this[i].parents();
        for (let j = 0; j < ps.length; j++) {
          const id = ps[j].__id;
          if (!seen.has(id)) {
            seen.add(id);
            out.push(ps[j]);
          }
        }
      }
      return out;
    }
    iterator() {
      const items = this;
      let idx = 0;
      return {
        hasNext: function() { return idx < items.length; },
        next: function() {
          if (idx >= items.length) {
            throw new RangeError('NoSuchElementException');
          }
          return items[idx++];
        }
      };
    }
    eachText() {
      const out = [];
      for (let i = 0; i < this.length; i++) {
        const t = this[i].text();
        if (t.length > 0) out.push(t);
      }
      return __attachJavaListMethods(out);
    }
    eachAttr(key) {
      const k = key == null ? '' : String(key);
      const out = [];
      for (let i = 0; i < this.length; i++) {
        if (this[i].hasAttr(k)) {
          out.push(this[i].attr(k));
        }
      }
      return __attachJavaListMethods(out);
    }
    toArray() {
      return Array.from(this);
    }
    toString() {
      return this.outerHtml();
    }
  }

  function buildCookieMapObject(rawCookies) {
    const out = {};
    if (rawCookies && typeof rawCookies === 'object') {
      const ks = Object.keys(rawCookies);
      for (let i = 0; i < ks.length; i++) {
        const k = ks[i];
        out[k] = rawCookies[k] == null ? '' : String(rawCookies[k]);
      }
    }
    Object.defineProperty(out, 'get', {
      value: function(name) {
        const key = name == null ? '' : String(name);
        return Object.prototype.hasOwnProperty.call(out, key) ? out[key] : null;
      },
      enumerable: false,
      configurable: true
    });
    Object.defineProperty(out, 'toString', {
      value: function() {
        const entries = Object.keys(out).map(function(k) { return k + '=' + out[k]; });
        return '{' + entries.join(', ') + '}';
      },
      enumerable: false,
      configurable: true
    });
    return out;
  }

  function makeConnectionResponse(res) {
    const raw = (res && typeof res === 'object') ? res : {};
    const hdrs = (raw.headers && typeof raw.headers === 'object') ? raw.headers : {};
    const cks = buildCookieMapObject(raw.cookies);
    const bodyText = raw.body == null ? '' : String(raw.body);
    const rawUrl = raw.url == null ? '' : String(raw.url);
    const status = typeof raw.statusCode === 'number' ? raw.statusCode : 0;
    const rawBytes = Array.isArray(raw.bodyBytes) ? raw.bodyBytes : [];
    return {
      body: function() { return bodyText; },
      bodyAsBytes: function() { return rawBytes.slice(); },
      parse: function() { return Jsoup.parse(bodyText, rawUrl); },
      statusCode: function() { return status; },
      code: function() { return status; },
      statusMessage: function() { return ''; },
      url: function() { return rawUrl; },
      charset: function() { return raw.charset == null ? '' : String(raw.charset); },
      contentType: function() {
        const keys = Object.keys(hdrs);
        for (let i = 0; i < keys.length; i++) {
          if (keys[i].toLowerCase() === 'content-type') return String(hdrs[keys[i]]);
        }
        return '';
      },
      headers: function(name) {
        if (arguments.length > 0 && name != null) {
          const target = String(name).toLowerCase();
          const matched = [];
          const keys = Object.keys(hdrs);
          for (let i = 0; i < keys.length; i++) {
            if (keys[i].toLowerCase() === target) {
              matched.push(String(hdrs[keys[i]]));
            }
          }
          return __attachJavaListMethods(matched);
        }
        return Object.assign({}, hdrs);
      },
      header: function(name) {
        const target = name == null ? '' : String(name).toLowerCase();
        const keys = Object.keys(hdrs);
        for (let i = 0; i < keys.length; i++) {
          if (keys[i].toLowerCase() === target) return String(hdrs[keys[i]]);
        }
        return null;
      },
      cookies: function() { return cks; },
      cookie: function(name) { return cks.get(name); }
    };
  }

  function createConnection(url) {
    const req = {
      url: url == null ? '' : String(url),
      method: 'GET',
      headers: {},
      cookies: {},
      dataEntries: [],
      requestBody: null,
      timeoutMs: null,
      ignoreHttpErrors: false,
      followRedirects: true
    };
    const conn = {
      method: function(m) {
        if (m != null) req.method = String(m).toUpperCase();
        return conn;
      },
      header: function(k, v) {
        if (k != null) req.headers[String(k)] = v == null ? '' : String(v);
        return conn;
      },
      headers: function(map) {
        if (map && typeof map === 'object') {
          const ks = Object.keys(map);
          for (let i = 0; i < ks.length; i++) {
            req.headers[ks[i]] = map[ks[i]] == null ? '' : String(map[ks[i]]);
          }
        }
        return conn;
      },
      cookie: function(k, v) {
        if (k != null) req.cookies[String(k)] = v == null ? '' : String(v);
        return conn;
      },
      cookies: function(map) {
        if (map && typeof map === 'object') {
          const ks = Object.keys(map);
          for (let i = 0; i < ks.length; i++) {
            req.cookies[ks[i]] = map[ks[i]] == null ? '' : String(map[ks[i]]);
          }
        }
        return conn;
      },
      userAgent: function(ua) {
        if (ua != null) req.headers['User-Agent'] = String(ua);
        return conn;
      },
      referrer: function(ref) {
        if (ref != null) req.headers['Referer'] = String(ref);
        return conn;
      },
      data: function(kOrMap, v) {
        if (kOrMap && typeof kOrMap === 'object' && arguments.length === 1) {
          const ks = Object.keys(kOrMap);
          for (let i = 0; i < ks.length; i++) {
            req.dataEntries.push([ks[i], kOrMap[ks[i]] == null ? '' : String(kOrMap[ks[i]])]);
          }
        } else if (kOrMap != null) {
          req.dataEntries.push([String(kOrMap), v == null ? '' : String(v)]);
        }
        return conn;
      },
      requestBody: function(body) {
        req.requestBody = body == null ? '' : String(body);
        return conn;
      },
      timeout: function(ms) {
        const n = Number(ms);
        if (Number.isFinite(n) && n > 0) req.timeoutMs = n;
        return conn;
      },
      ignoreContentType: function() { return conn; },
      ignoreHttpErrors: function(flag) {
        req.ignoreHttpErrors = Boolean(flag);
        return conn;
      },
      followRedirects: function(flag) {
        req.followRedirects = Boolean(flag);
        return conn;
      },
      validateTLSCertificates: function() { return conn; },
      execute: function() {
        if (typeof host.__legadoHttpRequest !== 'function') {
          return Promise.reject(new Error('Jsoup.connect requires HTTP host support'));
        }
        const mergedHeaders = Object.assign({}, req.headers);
        const cookieKeys = Object.keys(req.cookies);
        if (cookieKeys.length > 0) {
          const cookieStr = cookieKeys.map(function(k) { return k + '=' + req.cookies[k]; }).join('; ');
          if (mergedHeaders.Cookie || mergedHeaders.cookie) {
            const existingKey = mergedHeaders.Cookie ? 'Cookie' : 'cookie';
            mergedHeaders[existingKey] = mergedHeaders[existingKey] + '; ' + cookieStr;
          } else {
            mergedHeaders.Cookie = cookieStr;
          }
        }
        let targetUrl = req.url;
        let body = req.requestBody;
        if (req.dataEntries.length > 0) {
          const encoded = req.dataEntries.map(function(pair) {
            return encodeURIComponent(pair[0]) + '=' + encodeURIComponent(pair[1]);
          }).join('&');
          if (req.method === 'GET' || req.method === 'HEAD') {
            targetUrl += (targetUrl.indexOf('?') >= 0 ? '&' : '?') + encoded;
          } else if (body == null) {
            body = encoded;
          }
        }
        return Promise.resolve(host.__legadoHttpRequest({
          url: targetUrl,
          method: req.method,
          headers: mergedHeaders,
          body: body,
          timeoutMs: req.timeoutMs,
          followRedirects: req.followRedirects,
          ignoreHttpErrors: req.ignoreHttpErrors
        })).then(makeConnectionResponse);
      },
      get: function() {
        req.method = 'GET';
        return conn.execute().then(function(r) { return r.parse(); });
      },
      post: function() {
        req.method = 'POST';
        return conn.execute().then(function(r) { return r.parse(); });
      }
    };
    return conn;
  }

  const Connection = {
    Method: {
      GET: 'GET',
      POST: 'POST',
      PUT: 'PUT',
      DELETE: 'DELETE',
      PATCH: 'PATCH',
      HEAD: 'HEAD',
      OPTIONS: 'OPTIONS'
    }
  };

  const Jsoup = {
    parse: function(html, baseUri) {
      const id = host.__jsoupParse(
        html == null ? '' : String(html),
        baseUri == null ? '' : String(baseUri)
      );
      return new Element(id);
    },
    parseBodyFragment: function(html, baseUri) {
      return Jsoup.parse(html, baseUri);
    },
    connect: function(url) {
      return createConnection(url);
    }
  };

  g.Jsoup = Jsoup;
  g.org = (g.org && typeof g.org === 'object') ? g.org : {};
  g.org.jsoup = (g.org.jsoup && typeof g.org.jsoup === 'object') ? g.org.jsoup : {};
  g.org.jsoup.Jsoup = Jsoup;
  g.org.jsoup.Connection = Connection;
  g.org.jsoup.nodes = g.org.jsoup.nodes || {
    Document: Element,
    Element: Element,
    TextNode: TextNode
  };
  g.org.jsoup.nodes.TextNode = TextNode;
  g.org.jsoup.select = g.org.jsoup.select || { Elements: Elements };

  g.Packages = (g.Packages && typeof g.Packages === 'object') ? g.Packages : {};
  g.Packages.org = (g.Packages.org && typeof g.Packages.org === 'object') ? g.Packages.org : {};
  g.Packages.org.jsoup = g.org.jsoup;

  if (typeof g.importClass !== 'function') {
    g.importClass = function() {};
  }
})(globalThis);
''';

  _JsoupNodeEntry? _lookup(int nodeId) {
    if (_disposed) return null;
    return _nodes[nodeId];
  }

  int _registerNode(dom.Node node, String baseUri) {
    final existing = _nodeToId[node];
    if (existing != null) {
      return existing;
    }
    final id = _nextId++;
    _nodes[id] = _JsoupNodeEntry(node, baseUri);
    _nodeToId[node] = id;
    return id;
  }

  List<int> _registerElements(Iterable<dom.Element> elements, String baseUri) {
    final out = <int>[];
    for (final el in elements) {
      out.add(_registerNode(el, baseUri));
    }
    return out;
  }

  static int? _argInt(List<Object?> args, int index) {
    if (index >= args.length) return null;
    final val = args[index];
    if (val is int) return val;
    if (val is num) return val.toInt();
    if (val is String) return int.tryParse(val.trim());
    return null;
  }

  static List<int> _argIntList(List<Object?> args, int index) {
    if (index >= args.length) return const <int>[];
    final val = args[index];
    if (val is! List) return const <int>[];
    final out = <int>[];
    for (final item in val) {
      if (item is int) {
        out.add(item);
      } else if (item is num) {
        out.add(item.toInt());
      } else if (item is String) {
        final parsed = int.tryParse(item.trim());
        if (parsed != null) out.add(parsed);
      }
    }
    return out;
  }

  static String _argString(List<Object?> args, int index) {
    if (index >= args.length) return '';
    return args[index]?.toString() ?? '';
  }

  static String? _argOptionalString(List<Object?> args, int index) {
    if (index >= args.length) return null;
    final val = args[index];
    return val?.toString();
  }

  static bool _hasAbsPrefix(String key) =>
      key.length > 4 && key.substring(0, 4).toLowerCase() == 'abs:';
}

class _JsoupNodeEntry {
  final dom.Node node;
  final String baseUri;

  const _JsoupNodeEntry(this.node, this.baseUri);
}

String _resolveAbsoluteUrl(String rawUrl, String baseUri) {
  if (rawUrl.isEmpty) return '';
  final lower = rawUrl.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('mailto:')) {
    return '';
  }

  final parsedRaw = _tryParseUri(rawUrl);
  if (baseUri.isEmpty) {
    if (parsedRaw != null &&
        parsedRaw.hasScheme &&
        parsedRaw.host.isNotEmpty) {
      return parsedRaw.toString();
    }
    return '';
  }

  final parsedBase = _tryParseUri(baseUri);
  if (parsedBase == null) return '';

  if (parsedRaw != null) {
    try {
      final resolved = parsedBase.resolveUri(parsedRaw);
      return resolved.hasScheme ? resolved.toString() : '';
    } catch (_) {
      return '';
    }
  }

  try {
    return parsedBase.resolve(rawUrl).toString();
  } catch (_) {
    return '';
  }
}

Uri? _tryParseUri(String raw) {
  final direct = Uri.tryParse(raw);
  if (direct != null) return direct;
  return Uri.tryParse(Uri.encodeFull(raw));
}
