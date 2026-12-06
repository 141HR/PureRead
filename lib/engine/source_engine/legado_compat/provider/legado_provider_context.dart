import 'dart:convert';
import 'dart:typed_data';

import '../../../../domain/domain.dart';
import '../../../../shared/network/url_utils.dart';
import '../../parsing/parsing.dart';
import '../legado_rule_evaluator.dart';
import '../legado_source.dart';

typedef LegadoBookListRules = ({
  String bookList,
  String name,
  String author,
  String bookUrl,
  String coverUrl,
  String intro,
  String lastChapter,
  String kind,
});

/// Mutable session/book/chapter state plus shared HTTP, `data:` URL decoding,
/// validation, and text post-processing helpers for [LegadoCompatProvider].
class LegadoProviderContext {
  final String providerId;
  final ProviderType type;
  final LegadoBookSource source;
  final SourceHttpGateway httpClient;
  final LegadoRuleEvaluator evaluator;
  final int? rateLimitMsOverride;
  final int maxTocPages;
  final int maxContentPages;

  final Map<String, LegadoCacheEntry> cacheEntries =
      <String, LegadoCacheEntry>{};
  final Map<String, String> cachedFiles = <String, String>{};
  final Map<String, String> javaVars = <String, String>{};
  final Map<String, String> bookVars = <String, String>{};
  final Map<String, Map<String, String>> chapterVarsByUrl =
      <String, Map<String, String>>{};
  final Map<int, Map<String, String>> chapterVarsByIndex =
      <int, Map<String, String>>{};

  String sourceVariable = '';
  String loginHeader = '';
  String bookVariable = '';
  String bookCustomVariable = '';
  String bookName = '';
  String bookUrl = '';
  String tocUrl = '';
  String bookAuthor = '';
  String bookKind = '';
  String bookIntro = '';
  String bookCoverUrl = '';
  String bookCustomIntro = '';
  String bookLastChapterName = '';
  bool bookCanUpdate = true;
  int totalChapterNum = 0;
  bool reverseToc = false;
  bool useReplaceRule = true;
  List<ExploreCategory>? cachedExploreCategories;

  static final RegExp _nonDigitRegex = RegExp(r'[^0-9]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _urlOptionsSuffixPattern = RegExp(r',\s*\{[\s\S]*\}$');
  static final RegExp _relativeWebFileExtPattern = RegExp(
    r'\.(?:s?html?|xhtml|php\d*|aspx?|jsp|jspx|do|action|json|xml|txt|cgi|py|rb|pl|cfm)$',
    caseSensitive: false,
  );
  static final RegExp _htmlTagOrEntityPattern = RegExp(
    r'<(?:/?[a-zA-Z][a-zA-Z0-9]*\b[^>]*>|br\s*/?>)|&(?:#\d+|#x[0-9a-fA-F]+|nbsp|amp|lt|gt|quot|apos|ldquo|rdquo|mdash|hellip);',
  );

  LegadoProviderContext({
    required this.providerId,
    required this.type,
    required this.source,
    required this.httpClient,
    required this.evaluator,
    required this.rateLimitMsOverride,
    required this.maxTocPages,
    required this.maxContentPages,
  });

  int get effectiveRateLimitMs => rateLimitMsOverride ?? source.rateLimitMs;

  void resetBookState() {
    bookVars.clear();
    chapterVarsByUrl.clear();
    chapterVarsByIndex.clear();
    bookVariable = '';
    bookCustomVariable = '';
    bookName = '';
    bookUrl = '';
    tocUrl = '';
    bookAuthor = '';
    bookKind = '';
    bookIntro = '';
    bookCoverUrl = '';
    bookCustomIntro = '';
    bookLastChapterName = '';
    bookCanUpdate = true;
    totalChapterNum = 0;
    reverseToc = false;
    useReplaceRule = true;
  }

  LegadoEvalSession createSession({
    String? bookUrl,
    String? tocUrl,
    String chapterTitle = '',
    String chapterUrl = '',
    int chapterIndex = 0,
    Map<String, String>? chapterVars,
    String ruleUrl = '',
    String searchKeyword = '',
  }) {
    return LegadoEvalSession(
      sourceVariable: sourceVariable,
      loginHeader: loginHeader,
      bookName: bookName,
      bookUrl: bookUrl ?? this.bookUrl,
      tocUrl: tocUrl ?? this.tocUrl,
      bookAuthor: bookAuthor,
      bookKind: bookKind,
      bookIntro: bookIntro,
      bookCoverUrl: bookCoverUrl,
      bookCustomIntro: bookCustomIntro,
      bookLastChapterName: bookLastChapterName,
      bookCanUpdate: bookCanUpdate,
      bookVariable: bookVariable,
      bookCustomVariable: bookCustomVariable,
      chapterTitle: chapterTitle,
      chapterUrl: chapterUrl,
      chapterIndex: chapterIndex,
      totalChapterNum: totalChapterNum,
      reverseToc: reverseToc,
      useReplaceRule: useReplaceRule,
      ruleUrl: ruleUrl,
      searchKeyword: searchKeyword,
      javaVars: javaVars,
      bookVars: bookVars,
      chapterVars: chapterVars,
      cacheEntries: cacheEntries,
      cachedFiles: cachedFiles,
    );
  }

  void syncSession(LegadoEvalSession session) {
    sourceVariable = session.sourceVariable;
    loginHeader = session.loginHeader;
    bookVariable = session.bookVariable;
    bookCustomVariable = session.bookCustomVariable;
    totalChapterNum = session.totalChapterNum;
    reverseToc = session.reverseToc;
    useReplaceRule = session.useReplaceRule;
    bookName = session.bookName;
    bookUrl = session.bookUrl;
    tocUrl = session.tocUrl;
    bookAuthor = session.bookAuthor;
    bookKind = session.bookKind;
    bookIntro = session.bookIntro;
    bookCoverUrl = session.bookCoverUrl;
    bookCustomIntro = session.bookCustomIntro;
    bookLastChapterName = session.bookLastChapterName;
    bookCanUpdate = session.bookCanUpdate;
  }

  void syncOnFailure(LegadoEvalSession session) {
    sourceVariable = session.sourceVariable;
    loginHeader = session.loginHeader;
    resetBookState();
  }

  void ensureSupported({bool stepWebView = false, String? stepName}) {
    if (source.bookSourceType != 0) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source "${source.bookSourceName}" has bookSourceType=${source.bookSourceType}; only text sources (0) are supported.',
        feature: 'bookSourceType_${source.bookSourceType}',
        sourceId: providerId,
      );
    }
    if (source.webView || stepWebView) {
      throw UnsupportedLegadoRuleFailure(
        message:
            'Legado source "${source.bookSourceName}" requires webView: true${stepName != null ? " ($stepName)" : ""}, which is unsupported in pure headless mode.',
        feature: 'webView',
        sourceId: providerId,
      );
    }
  }

  Future<HttpFetchResult> performRequest(
    LegadoRequestSpec req, {
    CancellationToken? cancelToken,
  }) async {
    final trimmedUrl = req.url.trim();
    if (trimmedUrl.length >= 5 &&
        trimmedUrl.substring(0, 5).toLowerCase() == 'data:') {
      return decodeDataUrl(trimmedUrl, explicitCharset: req.charset);
    }
    return httpClient.request(
      req.url,
      method: req.method,
      data: req.body,
      headers: req.headers,
      charsetOverride: req.charset,
      rateLimitMs: effectiveRateLimitMs,
      useCookieJar: source.enabledCookieJar,
      cancelToken: cancelToken,
    );
  }

  HttpFetchResult decodeDataUrl(String dataUrl, {String? explicitCharset}) {
    final rest = dataUrl.substring(5);
    final commaIdx = rest.indexOf(',');
    if (commaIdx == -1) {
      throw SourceParseFailure(
        message: 'Malformed data: URL missing comma separator',
        sourceId: providerId,
        step: 'request',
      );
    }

    final metaRaw = rest.substring(0, commaIdx);
    final payload = rest.substring(commaIdx + 1);
    final metaParts = metaRaw.split(';');
    var isBase64 = false;
    String? urlCharset;
    final mediaParts = <String>[];
    for (var i = 0; i < metaParts.length; i++) {
      final part = metaParts[i].trim();
      if (part.isEmpty) continue;
      final lower = part.toLowerCase();
      if (i == metaParts.length - 1 && lower == 'base64') {
        isBase64 = true;
        continue;
      }
      if (lower.startsWith('charset=')) {
        urlCharset = part.substring('charset='.length).trim();
      }
      mediaParts.add(part);
    }
    final mediaType = mediaParts.join(';');

    final Uint8List rawBytes;
    if (isBase64) {
      var b64 = payload.replaceAll(_whitespaceRegex, '');
      if (b64.contains('%')) {
        try {
          b64 = Uri.decodeComponent(b64).replaceAll(_whitespaceRegex, '');
        } catch (_) {}
      }
      final rem = b64.length % 4;
      if (rem != 0) {
        b64 = b64 + ('=' * (4 - rem));
      }
      rawBytes = Uint8List.fromList(base64.decode(b64));
    } else {
      final effectiveCharset = (explicitCharset ?? urlCharset ?? '').trim();
      final builder = BytesBuilder(copy: false);
      var i = 0;
      while (i < payload.length) {
        final cu = payload.codeUnitAt(i);
        if (cu == 0x25 && i + 2 < payload.length) {
          final hi = _hexNibble(payload.codeUnitAt(i + 1));
          final lo = _hexNibble(payload.codeUnitAt(i + 2));
          if (hi >= 0 && lo >= 0) {
            builder.addByte((hi << 4) | lo);
            i += 3;
            continue;
          }
        }
        if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < payload.length) {
          final low = payload.codeUnitAt(i + 1);
          if (low >= 0xDC00 && low <= 0xDFFF) {
            builder.add(
              httpClient.encodeText(
                payload.substring(i, i + 2),
                charset: effectiveCharset,
              ),
            );
            i += 2;
            continue;
          }
        }
        if (cu < 0x80) {
          builder.addByte(cu);
        } else {
          builder.add(
            httpClient.encodeText(
              payload.substring(i, i + 1),
              charset: effectiveCharset,
            ),
          );
        }
        i++;
      }
      rawBytes = builder.toBytes();
    }

    final decoded = httpClient.decodeBytes(
      rawBytes,
      explicitCharset: explicitCharset ?? urlCharset,
      contentTypeHeader: mediaType,
    );
    return HttpFetchResult(
      statusCode: 200,
      finalUrl: dataUrl,
      body: decoded.text,
      rawBytes: rawBytes,
      detectedCharset: decoded.charsetName,
      headers: const <String, String>{},
    );
  }

  static List<ChapterMeta> reindexChapters(List<ChapterMeta> chapters) {
    return List<ChapterMeta>.generate(
      chapters.length,
      (i) => chapters[i].copyWith(chapterIndex: i),
      growable: false,
    );
  }

  static String canonicalUrlKey(String url) {
    final normalized = tryNormalizeHttpUri(url);
    if (normalized == null) return url.trim();
    return normalized.toString();
  }

  static String? resolveOptional(String rawUrl, String baseUrl) {
    if (rawUrl.trim().isEmpty) return null;
    return resolveHttpUrl(rawUrl, baseUrl);
  }

  static String? nullableTrimmed(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool startsWithJsRule(String rule) {
    final lower = rule.trimLeft().toLowerCase();
    return lower.startsWith('@js:') || lower.startsWith('<js>');
  }

  static bool isBareNonHttpIdentifier(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        trimmed.contains('://') ||
        trimmed.startsWith('//')) {
      return false;
    }
    if (trimmed.contains('/') || trimmed.contains(r'\')) return false;
    if (trimmed.contains('?') || trimmed.contains('#')) return false;
    if (lower.startsWith('@js:') ||
        lower.contains('<js>') ||
        (trimmed.contains('{{') && trimmed.contains('}}'))) {
      return false;
    }
    if (_urlOptionsSuffixPattern.hasMatch(trimmed)) return false;
    if (_relativeWebFileExtPattern.hasMatch(trimmed)) return false;
    if (tryNormalizeHttpUri(trimmed) != null) return false;
    return true;
  }

  static int? parseWordCount(String raw) {
    final cleaned = raw.replaceAll(_nonDigitRegex, '');
    if (cleaned.isEmpty) return null;
    return int.tryParse(cleaned);
  }

  static String postProcessHtmlIfNeeded(String text, String rule) {
    if (text.isEmpty || rule.trim().isEmpty) return text;
    final lower = rule.toLowerCase();
    final hasRawHtml = lower.contains('@html') || lower.contains('@all');
    if (!hasRawHtml) return text;
    final hasPostProc =
        rule.contains('##') || lower.contains('<js>') || lower.contains('@js:');
    if (!hasPostProc) return text;
    if (!_htmlTagOrEntityPattern.hasMatch(text)) return text;
    return LegadoSelectorEngine.htmlToParagraphs(text);
  }

  static int _hexNibble(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    return -1;
  }
}
