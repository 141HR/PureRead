import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:html/parser.dart' as html_parser;

import '../../../../domain/domain.dart';
import '../../../../shared/crypto/pure_crypto.dart';

/// Bounded LRU cache for JS async rewrite outputs keyed by `(jsCode, jsLib)`.
class AsyncRewriteLruCache {
  final int capacity;
  final LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>
  _map =
      LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>();

  AsyncRewriteLruCache(this.capacity);

  ({String jsLib, String body, bool isAsync}) getOrPut(
    (String, String) key,
    ({String jsLib, String body, bool isAsync}) Function() compute,
  ) {
    if (_map.containsKey(key)) {
      final existing = _map.remove(key)!;
      _map[key] = existing;
      return existing;
    }
    final computed = compute();
    if (_map.length >= capacity && _map.isNotEmpty) {
      _map.remove(_map.keys.first);
    }
    _map[key] = computed;
    return computed;
  }
}

/// Stateless formatting, timestamp, crypto-hex, HTTP response mapping, and
/// cancellable sleep helpers shared by the Legado JS runtime and rule facade.
abstract final class LegadoJsHostHelpers {
  static final RegExp _signedIntRegex = RegExp(r'^[+-]?\d+$');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _chineseChapterNumRegex = RegExp(
    r'第([零一二两三四五六七八九十百千万〇]+)(章|节|回|卷|话|部)',
  );
  static final RegExp _brTagRegex = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final RegExp _blockTagBreakRegex = RegExp(
    r'</?(?:p|div|li|tr|h[1-6]|blockquote)\b[^>]*>',
    caseSensitive: false,
  );
  static final RegExp _horizontalSpaceRegex = RegExp(r'[ \t]+');
  static final Random _secureRandom = Random.secure();

  static String coerceJsTargetToString(Object? target) {
    if (target == null) return '';
    if (target is String) return target;
    if (target is List) {
      return target.map(coerceJsTargetToString).join('\n');
    }
    if (target is Map) return jsonEncode(target);
    return target.toString();
  }

  static Map<String, Object?> buildJsHttpResponseMap(
    HttpFetchResult resp, {
    required String requestedUrl,
  }) {
    var finalUrl = resp.finalUrl;
    final parsedFinal = Uri.tryParse(finalUrl);
    if (parsedFinal != null && parsedFinal.path.isEmpty) {
      finalUrl = parsedFinal.replace(path: '/').toString();
    }
    final hdrs = <String, String>{...resp.headers};
    if (!hdrs.containsKey('location')) {
      if (resp.redirectLocation != null && resp.redirectLocation!.isNotEmpty) {
        hdrs['location'] = resp.redirectLocation!;
      } else if (finalUrl.isNotEmpty &&
          Uri.tryParse(finalUrl) != Uri.tryParse(requestedUrl)) {
        hdrs['location'] = finalUrl;
      }
    }
    return <String, Object?>{
      'body': resp.body,
      'bodyBytes': resp.rawBytes,
      'status': resp.statusCode,
      'statusCode': resp.statusCode,
      'url': finalUrl,
      'charset': resp.detectedCharset,
      'headers': hdrs,
      'cookies': resp.cookies,
    };
  }

  static Future<void> cancellableSleep(
    Duration duration, {
    CancellationToken? cancelToken,
  }) {
    cancelToken?.throwIfCancelled();
    final completer = Completer<void>();
    Timer? timer;
    void onCancel() {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(const CancelledFailure());
      }
    }

    cancelToken?.addListener(onCancel);
    timer = Timer(duration, () {
      cancelToken?.removeListener(onCancel);
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future.whenComplete(() {
      cancelToken?.removeListener(onCancel);
    });
  }

  static String hexDecodeToUtf8(String hex) {
    final cleaned = hex.replaceAll(_whitespaceRegex, '');
    if (cleaned.isEmpty || cleaned.length.isOdd) return '';
    final bytes = <int>[];
    for (var i = 0; i < cleaned.length; i += 2) {
      final byte = int.tryParse(cleaned.substring(i, i + 2), radix: 16);
      if (byte == null) return '';
      bytes.add(byte);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String formatTimestamp(int ms, {required bool utc}) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: utc);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm:$ss';
  }

  static String formatTimeUTCFromArgs(List<Object?> args) {
    final ms = coerceTimestampMs(args.isNotEmpty ? args[0] : null);
    var pattern = 'yyyy-MM-dd HH:mm:ss';
    var offsetRaw = 0;
    if (args.length == 2) {
      final second = args[1];
      final parsedNum = tryParseInt(second);
      if (parsedNum != null &&
          (second is num ||
              _signedIntRegex.hasMatch(second.toString().trim()))) {
        offsetRaw = parsedNum;
      } else if (second != null && second.toString().trim().isNotEmpty) {
        pattern = second.toString();
      }
    } else if (args.length >= 3) {
      final second = args[1];
      if (second != null && second.toString().trim().isNotEmpty) {
        pattern = second.toString();
      }
      offsetRaw = tryParseInt(args[2]) ?? 0;
    }
    final offsetMs = offsetRaw.abs() <= 24
        ? offsetRaw * 3600 * 1000
        : offsetRaw;
    return formatTimestampWithPattern(
      ms + offsetMs,
      pattern: pattern,
      utc: true,
    );
  }

  static int coerceTimestampMs(Object? raw) {
    if (raw == null) return 0;
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.toInt() : 0;
    final text = raw.toString().trim();
    if (text.isEmpty) return 0;
    final asNum = num.tryParse(text);
    if (asNum != null && asNum.isFinite) return asNum.toInt();
    return DateTime.tryParse(text)?.millisecondsSinceEpoch ?? 0;
  }

  static int? tryParseInt(Object? raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.toInt() : null;
    return num.tryParse(raw.toString().trim())?.toInt();
  }

  static String formatTimestampWithPattern(
    int ms, {
    required String pattern,
    required bool utc,
  }) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: utc);
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return pattern
        .replaceAll('yyyy', y)
        .replaceAll('MM', m)
        .replaceAll('dd', d)
        .replaceAll('HH', hh)
        .replaceAll('mm', mm)
        .replaceAll('ss', ss);
  }

  static String generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = PureCrypto.hexEncode(bytes);
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  static String toNumChapter(String input) {
    return input.replaceAllMapped(_chineseChapterNumRegex, (m) {
      final numVal = _chineseToInt(m.group(1)!);
      if (numVal == null) return m.group(0)!;
      return '第$numVal${m.group(2)!}';
    });
  }

  static int? _chineseToInt(String cn) {
    const digits = <String, int>{
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = <String, int>{'十': 10, '百': 100, '千': 1000, '万': 10000};

    var total = 0;
    var section = 0;
    var number = 0;
    for (var i = 0; i < cn.length; i++) {
      final ch = cn[i];
      if (digits.containsKey(ch)) {
        number = digits[ch]!;
      } else if (units.containsKey(ch)) {
        final unit = units[ch]!;
        if (unit == 10000) {
          section = (section + number) * unit;
          total += section;
          section = 0;
          number = 0;
        } else {
          if (number == 0 && unit == 10 && section == 0 && i == 0) {
            number = 1;
          }
          section += number * unit;
          number = 0;
        }
      } else {
        return null;
      }
    }
    return total + section + number;
  }

  static String formatHtmlText(String rawHtml) {
    if (rawHtml.trim().isEmpty) return '';
    final normalized = rawHtml
        .replaceAll(_brTagRegex, '\n')
        .replaceAll(_blockTagBreakRegex, '\n');
    final frag = html_parser.parseFragment(normalized);
    final text = (frag.text ?? '')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final lines = text
        .split('\n')
        .map((l) => l.replaceAll(_horizontalSpaceRegex, ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    return lines.join('\n');
  }
}
