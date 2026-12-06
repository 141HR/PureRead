/// Default desktop browser User-Agent used by online source HTTP requests.
const String kDefaultSourceUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

final RegExp _schemelessHttpHostRegex = RegExp(
  r'^[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}(:\d+)?(/.*)?$',
);

/// Strips `#fragment` tags cleanly and returns a valid HTTP/HTTPS [Uri],
/// or `null` when [raw] is malformed or non-HTTP.
Uri? tryNormalizeHttpUri(String raw) {
  var trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final fragIdx = trimmed.indexOf('#');
  if (fragIdx != -1) {
    trimmed = trimmed.substring(0, fragIdx).trim();
  }
  if (trimmed.isEmpty) return null;

  var parsed = Uri.tryParse(trimmed);
  if (parsed == null || !parsed.hasScheme) {
    if (!trimmed.contains('://') && _schemelessHttpHostRegex.hasMatch(trimmed)) {
      parsed = Uri.tryParse('https://$trimmed');
    }
  }
  if (parsed == null) return null;
  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (parsed.host.trim().isEmpty) return null;
  return parsed.removeFragment();
}

/// Resolves [targetUrl] against [baseUrl], stripping `#fragment` tags on
/// [baseUrl] and gracefully handling malformed URLs without throwing.
String resolveHttpUrl(String targetUrl, String baseUrl) {
  final trimmed = targetUrl.trim();
  if (trimmed.isEmpty) {
    return tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl.trim();
  }
  if (trimmed.length >= 5 &&
      trimmed.substring(0, 5).toLowerCase() == 'data:') {
    return trimmed;
  }

  final parsedTarget = Uri.tryParse(trimmed);
  if (parsedTarget != null && parsedTarget.hasScheme) {
    return trimmed;
  }

  final normalizedBase = tryNormalizeHttpUri(baseUrl);
  if (normalizedBase == null) {
    return trimmed;
  }

  if (trimmed.startsWith('//')) {
    return '${normalizedBase.scheme}:$trimmed';
  }

  try {
    return normalizedBase.resolve(trimmed).toString();
  } on FormatException {
    return trimmed;
  }
}

/// Returns the canonical lowercase host key for per-host cookie isolation
/// and rate limiting, defaulting to `'_default_'` when empty.
String hostKeyForUri(Uri uri) {
  final host = uri.host.trim().toLowerCase();
  return host.isEmpty ? '_default_' : host;
}

/// Normalizes a declared HTTP or XML charset identifier.
String? normalizeCharsetName(String? raw) {
  if (raw == null) return null;
  final trimmed = raw
      .trim()
      .toLowerCase()
      .replaceAll('"', '')
      .replaceAll("'", '');
  if (trimmed.isEmpty) return null;
  if (trimmed == 'utf8') return 'utf-8';
  return trimmed;
}

/// Percent-encodes raw [bytes] using application/x-www-form-urlencoded rules.
String percentEncodeFormBytes(List<int> bytes) {
  final out = StringBuffer();
  for (final byte in bytes) {
    if ((byte >= 0x41 && byte <= 0x5A) ||
        (byte >= 0x61 && byte <= 0x7A) ||
        (byte >= 0x30 && byte <= 0x39) ||
        byte == 0x2D ||
        byte == 0x5F ||
        byte == 0x2E ||
        byte == 0x7E) {
      out.writeCharCode(byte);
    } else if (byte == 0x20) {
      out.write('+');
    } else {
      out.write('%');
      out.write(byte.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return out.toString();
}
