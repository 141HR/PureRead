import 'dart:convert';

import '../../../../domain/domain.dart';
import '../../../../shared/network/url_utils.dart';

/// Parsed HTTP request specification derived from a Legado URL expression.
class LegadoRequestSpec {
  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;
  final bool webView;

  const LegadoRequestSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const <String, String>{},
    this.charset,
    this.webView = false,
  });
}

/// Cached entry stored by Legado `cache.put(key, value, saveSeconds?)`.
class LegadoCacheEntry {
  final String value;
  final int? expiresAtMs;

  const LegadoCacheEntry(this.value, this.expiresAtMs);

  bool isExpired(int nowMs) {
    final exp = expiresAtMs;
    return exp != null && nowMs > exp;
  }
}

/// Mutable per-operation / per-provider state shared across Legado rule and JS
/// evaluations (`java.put`/`java.get`, `book.putVariable`/`book.getVariable`,
/// `cache.get`/`cache.put`, `source.getVariable`/`setVariable`, cookie
/// mutations, and debug logs).
class LegadoEvalSession {
  final Map<String, String> javaVars;
  final Map<String, String> bookVars;
  final Map<String, String> chapterVars;
  final Map<String, LegadoCacheEntry> cacheEntries;
  final Map<String, String> cachedFiles;
  final Map<String, String> cookieSnapshotByHost = <String, String>{};
  final List<({String type, String url, String value})> _pendingCookieOps =
      <({String type, String url, String value})>[];
  final List<String> logs = <String>[];

  String sourceVariable;
  String loginHeader;
  String bookName;
  String bookUrl;
  String tocUrl;
  String bookAuthor;
  String bookKind;
  String bookIntro;
  String bookCoverUrl;
  String bookCustomIntro;
  String bookLastChapterName;
  bool bookCanUpdate;
  String bookVariable;
  String bookCustomVariable;
  String chapterTitle;
  String chapterUrl;
  int chapterIndex;
  int totalChapterNum;
  bool reverseToc;
  bool useReplaceRule;
  String ruleUrl;
  String searchKeyword;

  LegadoEvalSession({
    this.sourceVariable = '',
    this.loginHeader = '',
    this.bookName = '',
    this.bookUrl = '',
    this.tocUrl = '',
    this.bookAuthor = '',
    this.bookKind = '',
    this.bookIntro = '',
    this.bookCoverUrl = '',
    this.bookCustomIntro = '',
    this.bookLastChapterName = '',
    this.bookCanUpdate = true,
    this.bookVariable = '',
    this.bookCustomVariable = '',
    this.chapterTitle = '',
    this.chapterUrl = '',
    this.chapterIndex = 0,
    this.totalChapterNum = 0,
    this.reverseToc = false,
    this.useReplaceRule = true,
    this.ruleUrl = '',
    this.searchKeyword = '',
    Map<String, String>? javaVars,
    Map<String, String>? bookVars,
    Map<String, String>? chapterVars,
    Map<String, LegadoCacheEntry>? cacheEntries,
    Map<String, String>? cachedFiles,
  }) : javaVars = javaVars ?? <String, String>{},
       bookVars = bookVars ?? <String, String>{},
       chapterVars = chapterVars ?? <String, String>{},
       cacheEntries = cacheEntries ?? <String, LegadoCacheEntry>{},
       cachedFiles = cachedFiles ?? <String, String>{};

  /// Looks up a variable across `javaVars -> chapterVars -> bookVars`.
  String getVarWithFallback(String key) {
    if (javaVars.containsKey(key)) return javaVars[key] ?? '';
    if (chapterVars.containsKey(key)) return chapterVars[key] ?? '';
    syncBookVarsFromVariable();
    if (bookVars.containsKey(key)) return bookVars[key] ?? '';
    return '';
  }

  /// Lazily seeds [bookVars] from a JSON-object [bookVariable] string when
  /// [bookVars] has not yet been populated.
  void syncBookVarsFromVariable() {
    if (bookVars.isNotEmpty) return;
    final trimmed = bookVariable.trimLeft();
    if (!trimmed.startsWith('{')) return;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        for (final e in decoded.entries) {
          bookVars[e.key.toString()] = e.value?.toString() ?? '';
        }
      }
    } catch (_) {}
  }

  Future<void> preloadCookies(
    SourceHttpGateway httpClient,
    List<String> urls,
  ) async {
    for (final raw in urls) {
      final uri = tryNormalizeHttpUri(raw);
      if (uri == null) continue;
      final hostKey = hostKeyForUri(uri);
      if (cookieSnapshotByHost.containsKey(hostKey)) continue;
      cookieSnapshotByHost[hostKey] = await httpClient.getCookie(uri.toString());
    }
  }

  String getCookieSync(String urlOrDomain) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return '';
    return cookieSnapshotByHost[hostKeyForUri(uri)] ?? '';
  }

  String getCookieKeySync(String urlOrDomain, String key) {
    final raw = getCookieSync(urlOrDomain);
    if (raw.isEmpty || key.isEmpty) return '';
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      if (k == key) {
        return part.substring(idx + 1).trim();
      }
    }
    return '';
  }

  void setCookieSync(String urlOrDomain, String cookieValue) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = hostKeyForUri(uri);
    final existing = cookieSnapshotByHost[hostKey] ?? '';
    cookieSnapshotByHost[hostKey] = existing.isEmpty
        ? cookieValue
        : '$existing; $cookieValue';
    _pendingCookieOps.add((
      type: 'set',
      url: uri.toString(),
      value: cookieValue,
    ));
  }

  void removeCookieSync(String urlOrDomain) {
    final uri = tryNormalizeHttpUri(urlOrDomain);
    if (uri == null) return;
    final hostKey = hostKeyForUri(uri);
    cookieSnapshotByHost[hostKey] = '';
    _pendingCookieOps.add((type: 'remove', url: uri.toString(), value: ''));
  }

  Future<void> flushCookies(SourceHttpGateway httpClient) async {
    if (_pendingCookieOps.isEmpty) return;
    final ops = List.of(_pendingCookieOps);
    _pendingCookieOps.clear();
    for (final op in ops) {
      if (op.type == 'remove') {
        await httpClient.removeCookie(op.url);
      } else if (op.type == 'set') {
        await httpClient.setCookie(op.url, op.value);
      }
    }
  }
}
