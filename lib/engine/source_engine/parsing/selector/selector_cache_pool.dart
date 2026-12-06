import 'dart:collection';
import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:json_path/json_path.dart';

/// Cached parsed HTML document plus synthetic fragment root metadata.
class CachedHtmlContext {
  final Document doc;
  final bool hasHtmlTag;
  final Element? fragmentRoot;
  final int charLength;

  const CachedHtmlContext({
    required this.doc,
    required this.hasHtmlTag,
    required this.fragmentRoot,
    required this.charLength,
  });
}

/// Cached decoded JSON parse result alongside its raw character size.
class CachedJsonValue {
  final bool valid;
  final Object? value;
  final int charLength;

  const CachedJsonValue({
    required this.valid,
    required this.value,
    required this.charLength,
  });
}

/// Entry-count bounded LRU cache backed by [LinkedHashMap].
class BoundedEngineLruCache<K extends Object, V> {
  final int capacity;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  BoundedEngineLruCache(this.capacity) : assert(capacity > 0);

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

/// Entry-count and total character-size bounded LRU cache.
class ByteBoundedEngineLruCache<K extends Object, V> {
  final int maxEntries;
  final int maxTotalChars;
  final int Function(V value) sizeOf;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();
  int _totalChars = 0;

  ByteBoundedEngineLruCache({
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

/// Shared bounded LRU cache pool for regexes, JSONPath, HTML DOMs, and JSON.
abstract final class SelectorCachePool {
  static const int maxCachedCompiledRegexes = 256;
  static const int maxCachedJsonPaths = 256;
  static const int maxCachedDocuments = 32;
  static const int maxSingleCachedDocumentChars = 1024 * 1024;
  static const int maxTotalCachedDocumentChars = 4 * 1024 * 1024;

  static final BoundedEngineLruCache<(String, bool, bool, bool), RegExp?>
  compiledRegexCache =
      BoundedEngineLruCache<(String, bool, bool, bool), RegExp?>(
        maxCachedCompiledRegexes,
      );

  static final BoundedEngineLruCache<String, JsonPath?> jsonPathCache =
      BoundedEngineLruCache<String, JsonPath?>(maxCachedJsonPaths);

  static final ByteBoundedEngineLruCache<String, CachedHtmlContext>
  htmlDomCache = ByteBoundedEngineLruCache<String, CachedHtmlContext>(
    maxEntries: maxCachedDocuments,
    maxTotalChars: maxTotalCachedDocumentChars,
    sizeOf: (CachedHtmlContext entry) => entry.charLength,
  );

  static final ByteBoundedEngineLruCache<String, CachedJsonValue>
  jsonDecodeCache = ByteBoundedEngineLruCache<String, CachedJsonValue>(
    maxEntries: maxCachedDocuments,
    maxTotalChars: maxTotalCachedDocumentChars,
    sizeOf: (CachedJsonValue entry) => entry.charLength,
  );

  static final RegExp _leadingTableTagRegex = RegExp(
    r'^<(tr|td|th|tbody|thead|tfoot)(?:[\s>/]|$)',
    caseSensitive: false,
  );

  static int get cachedRegexCount => compiledRegexCache.length;

  static int get cachedJsonPathCount => jsonPathCache.length;

  static int get cachedHtmlDomCount => htmlDomCache.length;

  static int get cachedJsonDecodeCount => jsonDecodeCache.length;

  static void clearCaches() {
    compiledRegexCache.clear();
    jsonPathCache.clear();
    htmlDomCache.clear();
    jsonDecodeCache.clear();
  }

  static CachedJsonValue decodeJsonCached(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      return const CachedJsonValue(valid: false, value: null, charLength: 0);
    }
    if (trimmed.length > maxSingleCachedDocumentChars) {
      try {
        return CachedJsonValue(
          valid: true,
          value: jsonDecode(trimmed),
          charLength: trimmed.length,
        );
      } catch (_) {
        return const CachedJsonValue(valid: false, value: null, charLength: 0);
      }
    }
    return jsonDecodeCache.getOrPut(trimmed, () {
      try {
        return CachedJsonValue(
          valid: true,
          value: jsonDecode(trimmed),
          charLength: trimmed.length,
        );
      } catch (_) {
        return CachedJsonValue(
          valid: false,
          value: null,
          charLength: trimmed.length,
        );
      }
    });
  }

  static JsonPath? compileJsonPathCached(String cleanExpr) {
    return jsonPathCache.getOrPut(cleanExpr, () {
      try {
        return JsonPath(cleanExpr);
      } catch (_) {
        return null;
      }
    });
  }

  static ({Document doc, bool hasHtmlTag, Element? fragmentRoot})
  parseHtmlWithContext(String rawHtml) {
    if (rawHtml.length > maxSingleCachedDocumentChars) {
      final uncached = _parseHtmlUncached(rawHtml);
      return (
        doc: uncached.doc,
        hasHtmlTag: uncached.hasHtmlTag,
        fragmentRoot: uncached.fragmentRoot,
      );
    }
    final cached = htmlDomCache.getOrPut(
      rawHtml,
      () => _parseHtmlUncached(rawHtml),
    );
    return (
      doc: cached.doc,
      hasHtmlTag: cached.hasHtmlTag,
      fragmentRoot: cached.fragmentRoot,
    );
  }

  static CachedHtmlContext _parseHtmlUncached(String rawHtml) {
    final trimmed = rawHtml.trim();
    final lower = trimmed.toLowerCase();
    final hasHtmlTag = lower.contains('<html');
    if (hasHtmlTag) {
      final doc = html_parser.parse(rawHtml);
      return CachedHtmlContext(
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
      return CachedHtmlContext(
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
    return CachedHtmlContext(
      doc: doc,
      hasHtmlTag: false,
      fragmentRoot: fragRoot,
      charLength: rawHtml.length,
    );
  }
}
