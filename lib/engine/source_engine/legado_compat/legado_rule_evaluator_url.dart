part of 'legado_rule_evaluator.dart';

final RegExp _jsTagBlockRegex = RegExp(
  r'<js>[\s\S]*?</js>',
  caseSensitive: false,
);
final RegExp _jsTagCaptureRegex = RegExp(
  r'<js>([\s\S]*?)</js>',
  caseSensitive: false,
);

const Set<String> _regexPrefixKeywords = <String>{
  'return',
  'throw',
  'case',
  'delete',
  'void',
  'typeof',
  'in',
  'instanceof',
  'new',
  'else',
  'do',
  'await',
  'yield',
};

extension _LegadoUrlParsingX on LegadoRuleEvaluator {
  Future<LegadoRequestSpec> _parseUrlSpecAsyncImpl(
    String rawSpec, {
    required String baseUrl,
    Map<String, String> defaultHeaders = const <String, String>{},
    String? defaultCharset,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final trimmed = rawSpec.trim();
    _guardUnsupportedFeatures(trimmed);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    var working = trimmed;
    final stages = _parseStages(working);
    final hasJsStage = stages.any((s) => s is _JsStage);

    if (hasJsStage) {
      var current = '';
      for (final stage in stages) {
        switch (stage) {
          case _SelectorStage(:final rule):
            current = await _resolveMustacheInRule(
              rule,
              input: current,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
          case _JsStage(:final code):
            var jsInput = code;
            if (jsInput.contains('{{') && jsInput.contains('}}')) {
              jsInput = await _resolveMustacheExpressionsOnly(
                jsInput,
                input: current,
                baseUrl: baseUrl,
                keyword: keyword,
                page: page,
                session: activeSession,
                preserveKeyPage: true,
                isJsCode: true,
                cancelToken: cancelToken,
              );
            }
            jsInput = _interpolateKeyPageLiterals(
              jsInput,
              keyword: keyword,
              page: page,
              isJsCode: true,
            );
            current = await _runJsSnippet(
              jsInput,
              result: current,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
        }
      }
      working = current;
    } else if (working.contains('{{') && working.contains('}}')) {
      working = await _resolveMustacheForUrl(
        working,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: activeSession,
        cancelToken: cancelToken,
      );
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return LegadoRuleEvaluator.parseUrlSpec(
      working,
      baseUrl: baseUrl,
      defaultHeaders: defaultHeaders,
      defaultCharset: defaultCharset,
      keyword: keyword,
      page: page,
    );
  }

  Future<Map<String, String>> _evaluateHeadersImpl({
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    final src = source;
    if (src == null) return const <String, String>{};
    final rawHeader = src.rawHeader;
    if (rawHeader == null || rawHeader.trim().isEmpty) {
      return src.headers;
    }
    final lower = rawHeader.toLowerCase();
    final isDynamic =
        lower.contains('<js>') ||
        lower.contains('@js:') ||
        rawHeader.contains('{{') ||
        lower.contains('@get:');
    if (!isDynamic) {
      return src.headers;
    }
    final activeSession = session ?? LegadoEvalSession();
    final evaluated = await evaluateString(
      '',
      rawHeader,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: activeSession,
      cancelToken: cancelToken,
    );
    return LegadoBookSource.parseStaticHeaderField(evaluated);
  }

  Future<String> _resolveMustacheForUrl(
    String urlSpec, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final matches = _findMustacheExpressions(urlSpec);
    if (matches.isEmpty) return urlSpec;
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(urlSpec.substring(cursor, m.start));
      final expr = m.expr.trim();
      if (expr == 'key' || expr == 'page') {
        // Keep `{{key}}` and `{{page}}` intact so `parseUrlSpec` encodes them
        // according to charset and JSON/form context.
        buf.write(urlSpec.substring(m.start, m.end));
      } else {
        final val = await _evaluateMustacheExpression(
          expr,
          input: '',
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        buf.write(val);
      }
      cursor = m.end;
    }
    buf.write(urlSpec.substring(cursor));
    return buf.toString();
  }
}

LegadoRequestSpec _parseUrlSpecImpl(
  String rawSpec, {
  required String baseUrl,
  Map<String, String> defaultHeaders = const <String, String>{},
  String? defaultCharset,
  String? keyword,
  int? page,
}) {
  final normalizedBase =
      SourceHttpClient.tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl;

  var interpolated = rawSpec.trim();
  if (page != null) {
    interpolated = LegadoSelectorEngine.resolvePageConditionals(
      interpolated,
      page,
    );
  }

  var urlPart = interpolated;
  Map<String, dynamic>? optionJson;

  final split = _splitUrlAndOptions(interpolated);
  if (split != null &&
      !(split.urlPart.trimLeft().toLowerCase().startsWith('data:') &&
          !split.urlPart.contains(','))) {
    urlPart = split.urlPart;
    optionJson = LegadoBookSource.tryParseLenientJsonMap(split.optionsPart);
  }

  final mergedHeaders = <String, String>{...defaultHeaders};
  if (optionJson != null && optionJson['headers'] != null) {
    final rawOptHeaders = optionJson['headers'];
    if (rawOptHeaders is Map) {
      for (final entry in rawOptHeaders.entries) {
        final v = _interpolateUrlString(
          entry.value?.toString() ?? '',
          keyword: keyword,
          page: page,
          charset: defaultCharset,
          isJsonContext: true,
        );
        mergedHeaders[entry.key.toString()] = v;
      }
    } else if (rawOptHeaders is String && rawOptHeaders.trim().isNotEmpty) {
      final parsedHdrs = LegadoBookSource.parseStaticHeaderField(
        _interpolateUrlString(
          rawOptHeaders,
          keyword: keyword,
          page: page,
          charset: defaultCharset,
          isJsonContext: true,
        ),
      );
      mergedHeaders.addAll(parsedHdrs);
    }
  }

  final rawMethod =
      optionJson?['method']?.toString().trim().toUpperCase() ?? 'GET';
  final method = rawMethod.isEmpty ? 'GET' : rawMethod;
  final rawCharset = optionJson?['charset']?.toString().trim();
  final charset = (rawCharset != null && rawCharset.isNotEmpty)
      ? rawCharset
      : defaultCharset;
  final webView = optionJson?['webView'] == true;

  urlPart = _interpolateUrlString(
    urlPart,
    keyword: keyword,
    page: page,
    charset: charset,
    isJsonContext: false,
  ).trim();

  final rawBody = optionJson?['body'];
  String? body;
  var structuredJsonBody = false;
  if (rawBody is Map || rawBody is List) {
    body = jsonEncode(rawBody);
    structuredJsonBody = true;
    final hasContentType = mergedHeaders.keys.any(
      (k) => k.toLowerCase() == 'content-type',
    );
    if (!hasContentType) {
      mergedHeaders['Content-Type'] = 'application/json';
    }
  } else if (rawBody != null) {
    body = rawBody.toString();
  }

  if (body != null) {
    final contentType = mergedHeaders.entries
        .where((e) => e.key.toLowerCase() == 'content-type')
        .map((e) => e.value.toLowerCase())
        .firstOrNull;
    final isJsonBody =
        structuredJsonBody ||
        body.trimLeft().startsWith('{') ||
        body.trimLeft().startsWith('[') ||
        (contentType?.contains('json') ?? false);
    body = _interpolateUrlString(
      body,
      keyword: keyword,
      page: page,
      charset: charset,
      isJsonContext: isJsonBody,
    );
  }

  final resolvedUrl = SourceHttpClient.resolveUrl(urlPart, normalizedBase);

  return LegadoRequestSpec(
    url: resolvedUrl,
    method: method,
    body: body,
    headers: mergedHeaders,
    charset: charset,
    webView: webView,
  );
}

String _resolveUrlSpecImpl(String rawSpec, String baseUrl) {
  final trimmed = rawSpec.trim();
  if (trimmed.isEmpty) return '';
  final split = _splitUrlAndOptions(trimmed);
  if (split == null) {
    return SourceHttpClient.resolveUrl(trimmed, baseUrl);
  }
  final resolvedUrl = SourceHttpClient.resolveUrl(split.urlPart, baseUrl);
  return '$resolvedUrl,${split.optionsPart}';
}

({String urlPart, String optionsPart})? _splitUrlAndOptions(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.endsWith('}')) return null;

  var depth = 0;
  var inSingle = false;
  var inDouble = false;
  for (var i = trimmed.length - 1; i >= 0; i--) {
    final ch = trimmed[i];
    final escaped = i > 0 && trimmed[i - 1] == r'\';
    if (!escaped) {
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (!inSingle && !inDouble) {
        if (ch == '}') {
          depth++;
        } else if (ch == '{') {
          depth--;
          if (depth == 0) {
            var before = i - 1;
            while (before >= 0 &&
                (trimmed[before] == ' ' ||
                    trimmed[before] == '\t' ||
                    trimmed[before] == '\n' ||
                    trimmed[before] == '\r')) {
              before--;
            }
            if (before >= 0 && trimmed[before] == ',') {
              return (
                urlPart: trimmed.substring(0, before).trim(),
                optionsPart: trimmed.substring(i).trim(),
              );
            }
            return null;
          }
        }
      }
    }
  }
  return null;
}

String _interpolateUrlString(
  String raw, {
  String? keyword,
  int? page,
  String? charset,
  required bool isJsonContext,
}) {
  var out = raw;
  if (keyword != null) {
    final encodedKey = isJsonContext
        ? keyword
        : SourceHttpClient.encodeQueryComponentForCharset(
            keyword,
            charset: charset,
          );
    out = out.replaceAll('{{key}}', encodedKey);
  }
  if (page != null) {
    out = out.replaceAll('{{page}}', page.toString());
  }
  return out;
}

String _interpolateKeyPageLiterals(
  String code, {
  String? keyword,
  int? page,
  required bool isJsCode,
}) {
  if ((keyword == null && page == null) ||
      !code.contains('{{') ||
      !code.contains('}}')) {
    return code;
  }
  final matches = _findMustacheExpressions(code, isJsCode: isJsCode);
  if (matches.isEmpty) return code;

  final buf = StringBuffer();
  var cursor = 0;
  for (final m in matches) {
    buf.write(code.substring(cursor, m.start));
    final expr = m.expr.trim();
    if (expr == 'key' && keyword != null) {
      buf.write(keyword);
    } else if (expr == 'page' && page != null) {
      buf.write(page.toString());
    } else {
      buf.write(code.substring(m.start, m.end));
    }
    cursor = m.end;
  }
  buf.write(code.substring(cursor));
  return buf.toString();
}

bool _isWhitespaceChar(int code) =>
    code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D;

bool _isJsIdentPart(int code) =>
    (code >= 0x41 && code <= 0x5A) ||
    (code >= 0x61 && code <= 0x7A) ||
    (code >= 0x30 && code <= 0x39) ||
    code == 0x5F ||
    code == 0x24;

bool _isAsciiAlpha(int unit) =>
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

bool _canStartJsRegexLiteral(String code, int slashIdx) {
  var k = slashIdx - 1;
  while (k >= 0 && _isWhitespaceChar(code.codeUnitAt(k))) {
    k--;
  }
  if (k < 0) return true;
  final prev = code.codeUnitAt(k);
  if (prev == 0x29 /* ) */ ||
      prev == 0x5D /* ] */ ||
      prev == 0x27 /* ' */ ||
      prev == 0x22 /* " */ ||
      prev == 0x60 /* ` */) {
    return false;
  }
  if ((prev == 0x2B /* + */ || prev == 0x2D /* - */) &&
      k > 0 &&
      code.codeUnitAt(k - 1) == prev) {
    return false;
  }
  if (_isJsIdentPart(prev)) {
    var start = k;
    while (start > 0 && _isJsIdentPart(code.codeUnitAt(start - 1))) {
      start--;
    }
    final token = code.substring(start, k + 1);
    return _regexPrefixKeywords.contains(token);
  }
  return true;
}

int _findJsRegexLiteralEnd(String code, int slashIdx, int limit) {
  if (slashIdx + 1 >= limit || code[slashIdx] != '/') return -1;
  final next = code[slashIdx + 1];
  if (next == '/' || next == '*') return -1;
  if (!_canStartJsRegexLiteral(code, slashIdx)) return -1;

  var inCharClass = false;
  for (var j = slashIdx + 1; j < limit; j++) {
    final c = code[j];
    if (c == '\n' || c == '\r') return -1;
    if (c == r'\') {
      if (j + 1 >= limit) return -1;
      final escaped = code[j + 1];
      if (escaped == '\n' || escaped == '\r') return -1;
      j++;
      continue;
    }
    if (c == '[' && !inCharClass) {
      inCharClass = true;
    } else if (c == ']' && inCharClass) {
      inCharClass = false;
    } else if (c == '/' && !inCharClass) {
      var end = j + 1;
      while (end < limit && _isAsciiAlpha(code.codeUnitAt(end))) {
        end++;
      }
      return end;
    }
  }
  return -1;
}

List<_RuleStage> _parseStages(String rule) {
  final stages = <_RuleStage>[];
  var working = rule;

  // Extract trailing `@js:...` if not inside `<js>...</js>`.
  String? trailingAtJs;
  final atJsIdx = _findAtJsIndexOutsideTags(working);
  if (atJsIdx != -1) {
    trailingAtJs = working.substring(atJsIdx + 4).trim();
    working = working.substring(0, atJsIdx).trim();
  }

  var cursor = 0;
  for (final m in _jsTagCaptureRegex.allMatches(working)) {
    final before = working.substring(cursor, m.start).trim();
    if (before.isNotEmpty) {
      stages.add(_SelectorStage(before));
    }
    final jsBody = (m.group(1) ?? '').trim();
    if (jsBody.isNotEmpty) {
      stages.add(_JsStage(jsBody));
    }
    cursor = m.end;
  }

  final remaining = working.substring(cursor).trim();
  if (remaining.isNotEmpty) {
    stages.add(_SelectorStage(remaining));
  }

  if (trailingAtJs != null && trailingAtJs.isNotEmpty) {
    final split = _splitTrailingRegexAfterAtJs(trailingAtJs);
    if (split.jsCode.isNotEmpty) {
      stages.add(_JsStage(split.jsCode));
    }
    if (split.trailingRegex.isNotEmpty) {
      stages.add(_SelectorStage(split.trailingRegex));
    }
  }
  return stages;
}

({String jsCode, String trailingRegex}) _splitTrailingRegexAfterAtJs(
  String jsBody,
) {
  var i = 0;
  var inSingle = false;
  var inDouble = false;
  var inLineComment = false;
  var inBlockComment = false;
  var inRegex = false;
  var inRegexClass = false;
  final templateDepths = <int>[];
  var braceDepth = 0;
  var prevSig = '';

  bool canStartRegex(String prev) {
    if (prev.isEmpty) return true;
    return const <String>{
      '(', '[', '{', ',', ';', ':', '=', '!', '?', '&', '|', '^', '~',
      '+', '-', '*', '%', '<', '>', '/', '\n',
    }.contains(prev);
  }

  while (i < jsBody.length) {
    final ch = jsBody.codeUnitAt(i);
    if (inLineComment) {
      if (ch == 0x0A || ch == 0x0D) {
        inLineComment = false;
        prevSig = '\n';
      }
      i++;
      continue;
    }
    if (inBlockComment) {
      if (ch == 0x2A && i + 1 < jsBody.length && jsBody.codeUnitAt(i + 1) == 0x2F) {
        inBlockComment = false;
        i += 2;
        continue;
      }
      i++;
      continue;
    }
    if (inSingle) {
      if (ch == 0x5C) {
        i += 2;
        continue;
      }
      if (ch == 0x27) {
        inSingle = false;
        prevSig = "'";
      }
      i++;
      continue;
    }
    if (inDouble) {
      if (ch == 0x5C) {
        i += 2;
        continue;
      }
      if (ch == 0x22) {
        inDouble = false;
        prevSig = '"';
      }
      i++;
      continue;
    }
    if (inRegex) {
      if (ch == 0x5C) {
        i += 2;
        continue;
      }
      if (ch == 0x5B) {
        inRegexClass = true;
      } else if (ch == 0x5D) {
        inRegexClass = false;
      } else if (!inRegexClass && ch == 0x2F) {
        inRegex = false;
        prevSig = 'r';
      }
      i++;
      continue;
    }
    if (templateDepths.isNotEmpty && templateDepths.last == braceDepth) {
      if (ch == 0x5C) {
        i += 2;
        continue;
      }
      if (ch == 0x60) {
        templateDepths.removeLast();
        prevSig = '`';
        i++;
        continue;
      }
      if (ch == 0x24 && i + 1 < jsBody.length && jsBody.codeUnitAt(i + 1) == 0x7B) {
        braceDepth++;
        prevSig = '{';
        i += 2;
        continue;
      }
      i++;
      continue;
    }

    if (ch == 0x27) {
      inSingle = true;
      i++;
      continue;
    }
    if (ch == 0x22) {
      inDouble = true;
      i++;
      continue;
    }
    if (ch == 0x60) {
      templateDepths.add(braceDepth);
      i++;
      continue;
    }
    if (ch == 0x2F && i + 1 < jsBody.length) {
      final next = jsBody.codeUnitAt(i + 1);
      if (next == 0x2F) {
        inLineComment = true;
        i += 2;
        continue;
      }
      if (next == 0x2A) {
        inBlockComment = true;
        i += 2;
        continue;
      }
      if (canStartRegex(prevSig)) {
        inRegex = true;
        inRegexClass = false;
        i++;
        continue;
      }
    }
    if (ch == 0x7B) {
      braceDepth++;
      prevSig = '{';
      i++;
      continue;
    }
    if (ch == 0x7D) {
      if (braceDepth > 0) braceDepth--;
      if (templateDepths.isNotEmpty && braceDepth == templateDepths.last) {
        // Exited `${...}` back into template string body.
        i++;
        continue;
      }
      prevSig = '}';
      i++;
      continue;
    }
    if (ch == 0x0A || ch == 0x0D) {
      // Check if the next non-horizontal-whitespace chars start with `##`.
      var look = i + 1;
      while (look < jsBody.length &&
          (jsBody.codeUnitAt(look) == 0x20 || jsBody.codeUnitAt(look) == 0x09 ||
           jsBody.codeUnitAt(look) == 0x0A || jsBody.codeUnitAt(look) == 0x0D)) {
        look++;
      }
      if (braceDepth == 0 &&
          templateDepths.isEmpty &&
          look + 1 < jsBody.length &&
          jsBody.codeUnitAt(look) == 0x23 &&
          jsBody.codeUnitAt(look + 1) == 0x23) {
        final before = jsBody.substring(0, i).trim();
        final after = jsBody.substring(look).trim();
        if (before.isNotEmpty && after.startsWith('##')) {
          return (jsCode: before, trailingRegex: after);
        }
      }
      prevSig = '\n';
      i++;
      continue;
    }
    if (ch != 0x20 && ch != 0x09) {
      prevSig = String.fromCharCode(ch);
    }
    i++;
  }
  return (jsCode: jsBody, trailingRegex: '');
}

int _findAtJsIndexOutsideTags(String rule) {
  var cursor = 0;
  final blockedRanges = _jsTagBlockRegex
      .allMatches(rule)
      .map((m) => (m.start, m.end))
      .toList(growable: false);

  while (cursor < rule.length) {
    final idx = rule.indexOf('@js:', cursor);
    if (idx == -1) return -1;
    final insideTag = blockedRanges.any((r) => idx >= r.$1 && idx < r.$2);
    if (!insideTag) return idx;
    cursor = idx + 4;
  }
  return -1;
}

List<({int start, int end, String expr})> _findMustacheExpressions(
  String input, {
  bool isJsCode = false,
}) {
  if (!isJsCode) {
    final results = <({int start, int end, String expr})>[];
    var cursor = 0;
    while (cursor < input.length) {
      final open = input.indexOf('{{', cursor);
      if (open == -1) break;
      final close = _findMustacheClose(input, open + 2);
      if (close == -1) break;
      results.add((
        start: open,
        end: close + 2,
        expr: input.substring(open + 2, close),
      ));
      cursor = close + 2;
    }
    return results;
  }

  final results = <({int start, int end, String expr})>[];
  var inSingle = false;
  var inDouble = false;
  var inTemplate = false;
  final templateBraceStack = <int>[];

  var i = 0;
  while (i < input.length) {
    final ch = input.codeUnitAt(i);

    if (inSingle || inDouble || inTemplate) {
      if (ch == 0x5C /* \ */) {
        i += i + 1 < input.length ? 2 : 1;
        continue;
      }
      if (ch == 0x7B /* { */ &&
          i + 1 < input.length &&
          input.codeUnitAt(i + 1) == 0x7B) {
        final close = _findMustacheClose(input, i + 2);
        if (close != -1) {
          results.add((
            start: i,
            end: close + 2,
            expr: input.substring(i + 2, close),
          ));
          i = close + 2;
          continue;
        }
        i += 2;
        continue;
      }
      if (inTemplate &&
          ch == 0x24 /* $ */ &&
          i + 1 < input.length &&
          input.codeUnitAt(i + 1) == 0x7B /* { */) {
        templateBraceStack.add(1);
        inTemplate = false;
        i += 2;
        continue;
      }
      if (inSingle && ch == 0x27 /* ' */) {
        inSingle = false;
      } else if (inDouble && ch == 0x22 /* " */) {
        inDouble = false;
      } else if (inTemplate && ch == 0x60 /* ` */) {
        inTemplate = false;
      }
      i++;
      continue;
    }

    if (ch == 0x2F /* / */ && i + 1 < input.length) {
      final next = input.codeUnitAt(i + 1);
      if (next == 0x2F /* / */) {
        var end = i + 2;
        while (end < input.length &&
            input.codeUnitAt(end) != 0x0A &&
            input.codeUnitAt(end) != 0x0D) {
          end++;
        }
        i = end;
        continue;
      }
      if (next == 0x2A /* * */) {
        final end = input.indexOf('*/', i + 2);
        if (end == -1) break;
        i = end + 2;
        continue;
      }
      final regexEnd = _findJsRegexLiteralEnd(input, i, input.length);
      if (regexEnd != -1) {
        i = regexEnd;
        continue;
      }
    }

    if (ch == 0x27 /* ' */) {
      inSingle = true;
      i++;
      continue;
    }
    if (ch == 0x22 /* " */) {
      inDouble = true;
      i++;
      continue;
    }
    if (ch == 0x60 /* ` */) {
      inTemplate = true;
      i++;
      continue;
    }

    if (ch == 0x7B /* { */ &&
        i + 1 < input.length &&
        input.codeUnitAt(i + 1) == 0x7B) {
      final close = _findMustacheClose(input, i + 2);
      if (close != -1) {
        results.add((
          start: i,
          end: close + 2,
          expr: input.substring(i + 2, close),
        ));
        i = close + 2;
        continue;
      }
      i += 2;
      continue;
    }

    if (templateBraceStack.isNotEmpty) {
      if (ch == 0x7B /* { */) {
        templateBraceStack[templateBraceStack.length - 1]++;
      } else if (ch == 0x7D /* } */) {
        final remaining = templateBraceStack.last - 1;
        if (remaining == 0) {
          templateBraceStack.removeLast();
          inTemplate = true;
        } else {
          templateBraceStack[templateBraceStack.length - 1] = remaining;
        }
      }
    }

    i++;
  }
  return results;
}

int _findMustacheClose(String input, int contentStart) {
  var depth = 0;
  var inSingle = false;
  var inDouble = false;
  var inTemplate = false;
  for (var i = contentStart; i < input.length - 1; i++) {
    final ch = input.codeUnitAt(i);
    if (ch == 0x5C /* \ */) {
      i++;
      continue;
    }
    if (ch == 0x27 && !inDouble && !inTemplate) {
      inSingle = !inSingle;
    } else if (ch == 0x22 && !inSingle && !inTemplate) {
      inDouble = !inDouble;
    } else if (ch == 0x60 && !inSingle && !inDouble) {
      inTemplate = !inTemplate;
    } else if (!inSingle && !inDouble && !inTemplate) {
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
