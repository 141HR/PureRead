import 'dart:convert';

/// Derives a deterministic, URL-safe identifier prefixed with [prefix] from
/// [raw] using a dual 31-bit FNV-style mixing hash.
String derivePrefixedStableId(String prefix, String raw) {
  var hash1 = 0x811c9dc5;
  var hash2 = 0x9e3779b9;
  for (final unit in utf8.encode(raw)) {
    hash1 ^= unit;
    hash1 = (hash1 * 0x01000193) & 0x7fffffff;
    hash2 ^= unit;
    hash2 = (hash2 * 0x85ebca6b) & 0x7fffffff;
  }
  return '${prefix}_${hash1.toRadixString(16)}_${hash2.toRadixString(16)}';
}

/// Derives a URL-safe deterministic ID for an online book from its
/// [sourceId] and [originBookUrl].
String deriveOnlineBookId(String sourceId, String originBookUrl) {
  return derivePrefixedStableId('online', '$sourceId::$originBookUrl');
}
