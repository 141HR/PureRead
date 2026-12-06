import 'dart:convert';

import 'selector_cache_pool.dart';

/// JSON container detection and JSONPath expression evaluation.
abstract final class SelectorJsonEval {
  /// Returns `true` when [input] trims to a valid JSON object/array container.
  static bool isJsonContainer(String input) {
    final trimmed = input.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return false;
    final entry = SelectorCachePool.decodeJsonCached(trimmed);
    return entry.valid && (entry.value is Map || entry.value is List);
  }

  /// Evaluates a JSONPath expression against JSON [jsonText].
  static List<String> selectJsonPath(String jsonText, String expr) {
    final cleanExpr = expr.trim();
    if (cleanExpr.isEmpty) return const <String>[];
    try {
      final jsonEntry = SelectorCachePool.decodeJsonCached(jsonText);
      if (!jsonEntry.valid) return const <String>[];
      final path = SelectorCachePool.compileJsonPathCached(cleanExpr);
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
      final jsonEntry = SelectorCachePool.decodeJsonCached(jsonText);
      if (!jsonEntry.valid) return const <String>[];
      final path = SelectorCachePool.compileJsonPathCached(cleanExpr);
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
}
