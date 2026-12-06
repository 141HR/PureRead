part of 'legado_rule_evaluator.dart';

final RegExp _cryptoJsWordRegex = RegExp(r'\bCryptoJS\b');

class _LegadoJsEvalContext {
  final LegadoEvalSession session;
  final Map<String, HostSyncCallback> jsoupHandlers;
  final String rawSourceKey;
  final CancellationToken? cancelToken;
  String activeBaseUrl;
  String currentContent;

  _LegadoJsEvalContext({
    required this.session,
    required this.jsoupHandlers,
    required this.rawSourceKey,
    required this.activeBaseUrl,
    required this.currentContent,
    required this.cancelToken,
  });
}

class _AsyncRewriteLruCache {
  final int capacity;
  final LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>
  _map =
      LinkedHashMap<(String, String), ({String jsLib, String body, bool isAsync})>();

  _AsyncRewriteLruCache(this.capacity);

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

class _ScopedJsRuntimeState {
  final LegadoRuleEvaluator evaluator;
  final String _deviceId;
  final ({String sanitizedJsLib, bool requestsCryptoJs}) _parsedJsLib;

  QjsSandboxRuntime? runtime;
  Future<void>? _evalLock;
  _LegadoJsEvalContext? _activeCtx;
  int _activeCalls = 0;
  bool _disposed = false;
  Completer<void>? _disposeCompleter;

  int _staticInstalledGen = -1;
  int _rhinoInstalledGen = -1;
  int _cryptoJsInstalledGen = -1;
  String? _loadedJsLib;
  int _loadedJsLibGen = -1;

  _ScopedJsRuntimeState({required this.evaluator})
    : _deviceId = JsCryptoHelpers.digestHex(
        'PureRead:${evaluator.sourceId}',
        'SHA-256',
      ).substring(0, 16),
      _parsedJsLib = LegadoCryptoJsShim.parseJsLib(evaluator.source?.jsLib);

  static final List<String> _jsoupHostFunctionNames = () {
    final probe = LegadoJsoupBridge();
    final names = probe.buildSyncHostFunctions().keys.toList(growable: false);
    probe.dispose();
    return names;
  }();

  QjsSandboxRuntime _obtainRuntime() {
    final existing = runtime;
    if (existing != null) return existing;

    final syncHost = <String, HostSyncCallback>{};
    for (final name in _jsoupHostFunctionNames) {
      syncHost[name] = (args) {
        final handler = _activeCtx?.jsoupHandlers[name];
        if (handler == null) {
          throw StateError('No active JSoup bridge for $name');
        }
        return handler(args);
      };
    }

    syncHost.addAll(<String, HostSyncCallback>{
      'javaPut': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.javaVars[k] = v;
        return v;
      },
      'javaGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return ctx.session.getVarWithFallback(k);
      },
      'chapterPutVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.chapterVars[k] = v;
        return v;
      },
      'chapterGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return ctx.session.chapterVars[k] ?? '';
      },
      'javaDeviceId': (_) => _deviceId,
      'javaInitUrl': (args) {
        final ctx = _activeCtx!;
        if (args.isNotEmpty && args[0] != null) {
          final nextUrl = args[0].toString().trim();
          if (nextUrl.isNotEmpty) {
            final resolved = SourceHttpClient.resolveUrl(
              nextUrl,
              ctx.activeBaseUrl,
            );
            ctx.activeBaseUrl =
                SourceHttpClient.tryNormalizeHttpUri(resolved)?.toString() ??
                resolved;
          }
        }
        return ctx.activeBaseUrl;
      },
      'javaReGetBook': (_) {
        _activeCtx!.session.logs.add('[compat] java.reGetBook()');
        return null;
      },
      'javaRefreshBookUrl': (_) {
        _activeCtx!.session.logs.add('[compat] java.refreshBookUrl()');
        return null;
      },
      'javaStartBrowser': (args) {
        final u = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final t = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        _activeCtx!.session.logs.add('[browser] ${t.isEmpty ? u : "$t: $u"}');
        return null;
      },
      'javaToast': (args) {
        final msg = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.logs.add('[toast] $msg');
        return null;
      },
      'javaSetContent': (args) {
        final ctx = _activeCtx!;
        ctx.currentContent = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        if (args.length > 1 && args[1] != null) {
          final nextBase = args[1].toString().trim();
          if (nextBase.isNotEmpty) {
            ctx.activeBaseUrl =
                SourceHttpClient.tryNormalizeHttpUri(nextBase)?.toString() ??
                nextBase;
          }
        }
        return null;
      },
      'javaGetString': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          for (final item in targetArg) {
            final itemStr = _coerceJsTargetToString(item);
            final val = LegadoSelectorEngine.selectOne(
              itemStr,
              _normalizeRuleForInput(itemStr, rule),
              preserveRawHtml: true,
            );
            if (val.isNotEmpty) return val;
          }
          return '';
        }
        final target = targetArg != null
            ? _coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectOne(
          target,
          _normalizeRuleForInput(target, rule),
          preserveRawHtml: true,
        );
      },
      'javaGetStringList': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          final out = <String>[];
          for (final item in targetArg) {
            final itemStr = _coerceJsTargetToString(item);
            out.addAll(
              LegadoSelectorEngine.selectValues(
                itemStr,
                _normalizeRuleForInput(itemStr, rule),
                preserveRawHtml: true,
              ),
            );
          }
          return out;
        }
        final target = targetArg != null
            ? _coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectValues(
          target,
          _normalizeRuleForInput(target, rule),
          preserveRawHtml: true,
        );
      },
      'javaGetElements': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        if (targetArg is List) {
          final out = <String>[];
          for (final item in targetArg) {
            final itemStr = _coerceJsTargetToString(item);
            out.addAll(
              LegadoSelectorEngine.selectElements(
                itemStr,
                _normalizeRuleForInput(itemStr, rule),
              ),
            );
          }
          return out;
        }
        final target = targetArg != null
            ? _coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        return LegadoSelectorEngine.selectElements(
          target,
          _normalizeRuleForInput(target, rule),
        );
      },
      'javaGetElement': (args) {
        final ctx = _activeCtx!;
        final rule = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final targetArg = args.length > 1 ? args[1] : null;
        final target = targetArg != null
            ? _coerceJsTargetToString(targetArg)
            : ctx.currentContent;
        final list = LegadoSelectorEngine.selectElements(
          target,
          _normalizeRuleForInput(target, rule),
        );
        return list.isEmpty ? const <String>[] : <String>[list.first];
      },
      'javaDigestBytes': (args) {
        final dataArg = args.isNotEmpty ? args[0] : null;
        final alg = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        return JsCryptoHelpers.digestBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          alg,
        );
      },
      'javaHmacBytes': (args) {
        final dataArg = args.isNotEmpty ? args[0] : null;
        final keyArg = args.length > 1 ? args[1] : null;
        final alg = args.length > 2 ? (args[2]?.toString() ?? '') : '';
        return JsCryptoHelpers.hmacBytes(
          JsCryptoHelpers.coerceBytes(dataArg, name: 'data'),
          JsCryptoHelpers.coerceBytes(keyArg, name: 'key'),
          alg,
        );
      },
      'javaRandomUUID': (_) => _generateUuidV4(),
      'javaToURL': (args) {
        final ctx = _activeCtx!;
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawBase = args.length > 1 ? args[1]?.toString() : null;
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          (rawBase != null && rawBase.trim().isNotEmpty)
              ? rawBase
              : ctx.activeBaseUrl,
        );
        final uri = Uri.tryParse(resolved);
        if (uri == null) {
          return <String, Object?>{
            'host': '',
            'protocol': '',
            'path': '',
            'file': '',
            'query': '',
            'port': -1,
            'authority': '',
            'href': resolved,
          };
        }
        return <String, Object?>{
          'host': uri.host,
          'protocol': uri.scheme,
          'path': uri.path,
          'file': uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path,
          'query': uri.query,
          'port': uri.hasPort ? uri.port : -1,
          'authority': uri.authority,
          'href': uri.toString(),
        };
      },
      'javaHtmlFormat': (args) {
        final rawHtml = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return LegadoRuleEvaluator.formatHtmlText(rawHtml);
      },
      'javaHexDecodeToString': (args) {
        final hex = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return _hexDecodeToUtf8(hex);
      },
      'javaEncodeURI': (args) {
        final str = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final enc = args.length > 1 ? args[1]?.toString() : null;
        return SourceHttpClient.encodeQueryComponentForCharset(
          str,
          charset: enc,
        );
      },
      'javaDecodeURI': (args) {
        final str = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        try {
          return Uri.decodeComponent(str);
        } catch (_) {
          return str;
        }
      },
      'javaTimeFormat': (args) {
        final ms = _coerceTimestampMs(args.isNotEmpty ? args[0] : null);
        return _formatTimestamp(ms, utc: false);
      },
      'javaTimeFormatUTC': _formatTimeUTCFromArgs,
      'javaToNumChapter': (args) {
        final s = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        return LegadoRuleEvaluator.toNumChapter(s);
      },
      'cookieGetCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        return ctx.session.getCookieSync(u);
      },
      'cookieGetKey': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        final k = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        return ctx.session.getCookieKeySync(u, k);
      },
      'cookieSetCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.setCookieSync(u, v);
        return null;
      },
      'cookieRemoveCookie': (args) {
        final ctx = _activeCtx!;
        final u = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : ctx.rawSourceKey;
        ctx.session.removeCookieSync(u);
        return null;
      },
      'sourceGetVariable': (_) => _activeCtx!.session.sourceVariable,
      'sourceSetVariable': (args) {
        _activeCtx!.session.sourceVariable = args.isNotEmpty
            ? (args[0]?.toString() ?? '')
            : '';
        return null;
      },
      'sourceGetLoginHeader': (_) => _activeCtx!.session.loginHeader,
      'sourcePutLoginHeader': (args) {
        final val = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.loginHeader = val;
        return val;
      },
      'bookGetName': (_) => _activeCtx!.session.bookName,
      'bookSetName': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookName = v;
        return v;
      },
      'bookGetBookUrl': (_) => _activeCtx!.session.bookUrl,
      'bookSetBookUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookUrl = v;
        return v;
      },
      'bookGetTocUrl': (_) => _activeCtx!.session.tocUrl,
      'bookSetTocUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.tocUrl = v;
        return v;
      },
      'bookGetAuthor': (_) => _activeCtx!.session.bookAuthor,
      'bookSetAuthor': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookAuthor = v;
        return v;
      },
      'bookGetKind': (_) => _activeCtx!.session.bookKind,
      'bookSetKind': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookKind = v;
        return v;
      },
      'bookGetIntro': (_) => _activeCtx!.session.bookIntro,
      'bookSetIntro': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookIntro = v;
        return v;
      },
      'bookGetCoverUrl': (_) => _activeCtx!.session.bookCoverUrl,
      'bookSetCoverUrl': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCoverUrl = v;
        return v;
      },
      'bookGetCustomIntro': (_) => _activeCtx!.session.bookCustomIntro,
      'bookSetCustomIntro': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCustomIntro = v;
        return v;
      },
      'bookGetLastChapterName': (_) => _activeCtx!.session.bookLastChapterName,
      'bookSetLastChapterName': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookLastChapterName = v;
        return v;
      },
      'bookGetCanUpdate': (_) => _activeCtx!.session.bookCanUpdate,
      'bookSetCanUpdate': (args) {
        final ctx = _activeCtx!;
        ctx.session.bookCanUpdate = args.isNotEmpty && args[0] == true;
        return ctx.session.bookCanUpdate;
      },
      'bookSetReverseToc': (args) {
        _activeCtx!.session.reverseToc = args.isNotEmpty && args[0] == true;
        return null;
      },
      'bookSetUseReplaceRule': (args) {
        _activeCtx!.session.useReplaceRule = args.isEmpty || args[0] != false;
        return null;
      },
      'bookGetVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        ctx.session.syncBookVarsFromVariable();
        return ctx.session.bookVars[k] ?? '';
      },
      'bookPutVar': (args) {
        final ctx = _activeCtx!;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        ctx.session.syncBookVarsFromVariable();
        ctx.session.bookVars[k] = v;
        if (ctx.session.bookVariable.isEmpty ||
            ctx.session.bookVariable.trimLeft().startsWith('{')) {
          ctx.session.bookVariable = jsonEncode(ctx.session.bookVars);
        }
        return v;
      },
      'bookGetVariableStr': (_) {
        final session = _activeCtx!.session;
        if (session.bookVariable.isNotEmpty) return session.bookVariable;
        if (session.bookVars.isNotEmpty) return jsonEncode(session.bookVars);
        return '';
      },
      'bookSetVariableStr': (args) {
        final session = _activeCtx!.session;
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        session.bookVariable = v;
        if (v.trim().isEmpty) {
          session.bookVars.clear();
        } else if (v.trimLeft().startsWith('{')) {
          try {
            final decoded = jsonDecode(v);
            if (decoded is Map) {
              session.bookVars.clear();
              for (final e in decoded.entries) {
                session.bookVars[e.key.toString()] =
                    e.value?.toString() ?? '';
              }
            }
          } catch (_) {}
        }
        return null;
      },
      'bookGetCustomVariable': (_) {
        final session = _activeCtx!.session;
        if (session.bookCustomVariable.isNotEmpty) {
          return session.bookCustomVariable;
        }
        return session.bookVars['custom'] ?? '';
      },
      'bookPutCustomVariable': (args) {
        final v = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.bookCustomVariable = v;
        return v;
      },
      'cacheGet': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final entry = session.cacheEntries[k];
        if (entry == null) return null;
        if (entry.isExpired(DateTime.now().millisecondsSinceEpoch)) {
          session.cacheEntries.remove(k);
          return null;
        }
        return entry.value;
      },
      'cachePut': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        final saveSeconds = args.length > 2
            ? _tryParseInt(args[2])
            : null;
        final expiresAtMs = (saveSeconds != null && saveSeconds > 0)
            ? DateTime.now().millisecondsSinceEpoch + saveSeconds * 1000
            : null;
        session.cacheEntries[k] = LegadoCacheEntry(v, expiresAtMs);
        return null;
      },
      'cacheDelete': (args) {
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        _activeCtx!.session.cacheEntries.remove(k);
        return null;
      },
      'cacheGetFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final expEntry = session.cacheEntries['__file__:$k'];
        if (expEntry != null &&
            expEntry.isExpired(DateTime.now().millisecondsSinceEpoch)) {
          session.cacheEntries.remove('__file__:$k');
          session.cachedFiles.remove(k);
          return null;
        }
        return session.cachedFiles[k];
      },
      'cachePutFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final v = args.length > 1 ? (args[1]?.toString() ?? '') : '';
        final saveSeconds = args.length > 2
            ? _tryParseInt(args[2])
            : null;
        session.cachedFiles[k] = v;
        if (saveSeconds != null && saveSeconds > 0) {
          session.cacheEntries['__file__:$k'] = LegadoCacheEntry(
            v,
            DateTime.now().millisecondsSinceEpoch + saveSeconds * 1000,
          );
        } else {
          session.cacheEntries.remove('__file__:$k');
        }
        return null;
      },
      'cacheDeleteFile': (args) {
        final session = _activeCtx!.session;
        final k = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        session.cachedFiles.remove(k);
        session.cacheEntries.remove('__file__:$k');
        return null;
      },
    });

    final bookSource = evaluator.source;
    final asyncHost = <String, HostAsyncCallback>{
      '__safeSleep': (args) async {
        final ctx = _activeCtx!;
        final rawMs = _tryParseInt(args.isNotEmpty ? args[0] : 0) ?? 0;
        final clampedMs = rawMs.clamp(0, 2000);
        if (clampedMs > 0) {
          await _cancellableSleep(
            Duration(milliseconds: clampedMs),
            cancelToken: ctx.cancelToken,
          );
        } else {
          ctx.cancelToken?.throwIfCancelled();
        }
        return null;
      },
      '__legadoHttpRequest': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': const <String, String>{},
            'cookies': const <String, String>{},
          };
        }
        final spec = args.isNotEmpty && args[0] is Map
            ? args[0] as Map
            : const <Object?, Object?>{};
        final rawUrl = spec['url']?.toString() ?? '';
        final method = (spec['method']?.toString() ?? 'GET').toUpperCase();
        final body = spec['body']?.toString();
        final timeoutMs = _tryParseInt(spec['timeoutMs']);
        final ignoreHttpErrors = spec['ignoreHttpErrors'] == true;
        final followRedirects = spec['followRedirects'] != false;
        final rawHeaders = spec['headers'];
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: method,
          data: body,
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          timeout: timeoutMs != null && timeoutMs > 0
              ? Duration(milliseconds: timeoutMs.clamp(1000, 15000))
              : null,
          followRedirects: followRedirects,
          ignoreHttpErrors: ignoreHttpErrors,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return _buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpHead': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': <String, String>{},
            'cookies': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'HEAD',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          ignoreHttpErrors: true,
          cancelToken: ctx.cancelToken,
        );
        return _buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpGetStrResponse': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'bodyBytes': const <int>[],
            'status': 0,
            'statusCode': 0,
            'url': '',
            'headers': <String, String>{},
            'cookies': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = rawUrl.trim().isEmpty
            ? ctx.activeBaseUrl
            : SourceHttpClient.resolveUrl(rawUrl, ctx.activeBaseUrl);
        final resp = await client.request(
          resolved,
          method: 'GET',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return _buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoAjax': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) return '';
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final req = LegadoRuleEvaluator.parseUrlSpec(
          rawUrl,
          baseUrl: ctx.activeBaseUrl,
          defaultHeaders: bookSource?.headers ?? const <String, String>{},
          defaultCharset: bookSource?.charset,
        );
        if (req.webView) {
          throw UnsupportedLegadoRuleFailure(
            message: 'Legado java.ajax target requires webView: true',
            feature: 'webView',
            sourceId: evaluator.sourceId,
          );
        }
        final resp = await client.request(
          req.url,
          method: req.method,
          data: req.body,
          headers: req.headers,
          charsetOverride: req.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return resp.body;
      },
      'legadoAjaxAll': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        final rawList = args.isNotEmpty && args[0] is List
            ? args[0] as List
            : const <Object?>[];
        if (rawList.isEmpty) return const <Map<String, Object?>>[];
        if (rawList.length > LegadoRuleEvaluator.maxAjaxAllBatchSize) {
          throw UnsupportedLegadoRuleFailure(
            message:
                'Legado java.ajaxAll batch size ${rawList.length} exceeds the '
                'limit of ${LegadoRuleEvaluator.maxAjaxAllBatchSize}',
            feature: 'ajaxAll',
            sourceId: evaluator.sourceId,
          );
        }
        if (client == null) {
          return List<Map<String, Object?>>.generate(
            rawList.length,
            (_) => <String, Object?>{
              'body': '',
              'status': 0,
              'url': '',
              'headers': <String, String>{},
            },
          );
        }
        final results = List<Map<String, Object?>?>.filled(
          rawList.length,
          null,
        );
        var nextIdx = 0;
        const maxConcurrency = 4;
        final workerCount = rawList.length < maxConcurrency
            ? rawList.length
            : maxConcurrency;

        Future<void> runWorker() async {
          while (true) {
            ctx.cancelToken?.throwIfCancelled();
            final idx = nextIdx++;
            if (idx >= rawList.length) return;
            final rawUrl = rawList[idx]?.toString() ?? '';
            final req = LegadoRuleEvaluator.parseUrlSpec(
              rawUrl,
              baseUrl: ctx.activeBaseUrl,
              defaultHeaders: bookSource?.headers ?? const <String, String>{},
              defaultCharset: bookSource?.charset,
            );
            if (req.webView) {
              throw UnsupportedLegadoRuleFailure(
                message: 'Legado java.ajaxAll target requires webView: true',
                feature: 'webView',
                sourceId: evaluator.sourceId,
              );
            }
            final resp = await client.request(
              req.url,
              method: req.method,
              data: req.body,
              headers: req.headers,
              charsetOverride: req.charset,
              rateLimitMs: bookSource?.rateLimitMs ?? 0,
              useCookieJar: bookSource?.enabledCookieJar ?? true,
              cancelToken: ctx.cancelToken,
            );
            results[idx] = _buildJsHttpResponseMap(
              resp,
              requestedUrl: req.url,
            );
          }
        }

        await Future.wait(
          List<Future<void>>.generate(workerCount, (_) => runWorker()),
        );
        return results
            .whereType<Map<String, Object?>>()
            .toList(growable: false);
      },
      'legadoHttpGet': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'status': 0,
            'url': '',
            'headers': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final rawHeaders = args.length > 1 ? args[1] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'GET',
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return _buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
      'legadoHttpPost': (args) async {
        final ctx = _activeCtx!;
        final client = evaluator.httpClient;
        if (client == null) {
          return <String, Object?>{
            'body': '',
            'status': 0,
            'url': '',
            'headers': <String, String>{},
          };
        }
        final rawUrl = args.isNotEmpty ? (args[0]?.toString() ?? '') : '';
        final body = args.length > 1 ? args[1]?.toString() : null;
        final rawHeaders = args.length > 2 ? args[2] : null;
        final hdrs = <String, String>{...?bookSource?.headers};
        if (rawHeaders is Map) {
          for (final e in rawHeaders.entries) {
            hdrs[e.key.toString()] = e.value.toString();
          }
        }
        final resolved = SourceHttpClient.resolveUrl(
          rawUrl,
          ctx.activeBaseUrl,
        );
        final resp = await client.request(
          resolved,
          method: 'POST',
          data: body,
          headers: hdrs,
          charsetOverride: bookSource?.charset,
          rateLimitMs: bookSource?.rateLimitMs ?? 0,
          useCookieJar: bookSource?.enabledCookieJar ?? true,
          cancelToken: ctx.cancelToken,
        );
        return _buildJsHttpResponseMap(resp, requestedUrl: resolved);
      },
    };

    final created = QjsSandboxRuntime(
      sourceId: evaluator.sourceId,
      memoryLimitBytes: evaluator.memoryLimitBytes,
      syncHostFunctions: syncHost,
      asyncHostFunctions: asyncHost,
    );
    runtime = created;
    return created;
  }

  void _resetPreludeTracking() {
    _staticInstalledGen = -1;
    _rhinoInstalledGen = -1;
    _cryptoJsInstalledGen = -1;
    _loadedJsLib = null;
    _loadedJsLibGen = -1;
  }

  Future<String> runSnippet(
    String jsCode, {
    required String result,
    String? src,
    List<String>? elementBlocks,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) async {
    _activeCalls++;
    while (_evalLock != null) {
      await _evalLock;
    }
    final lockCompleter = Completer<void>();
    _evalLock = lockCompleter.future;

    final jsoupBridge = LegadoJsoupBridge();
    final bookSource = evaluator.source;
    final rawSourceKey = bookSource?.bookSourceUrl ?? baseUrl;
    final activeBaseUrl =
        SourceHttpClient.tryNormalizeHttpUri(baseUrl)?.toString() ?? baseUrl;
    final resolvedGroups =
        regexGroups ?? LegadoSelectorEngine.decodeRegexMatch(result);
    final effectiveResult = (resolvedGroups != null && resolvedGroups.isNotEmpty)
        ? resolvedGroups[0]
        : result;
    final effectiveSrc = src ?? effectiveResult;

    final ctx = _LegadoJsEvalContext(
      session: session,
      jsoupHandlers: jsoupBridge.buildSyncHostFunctions(),
      rawSourceKey: rawSourceKey,
      activeBaseUrl: activeBaseUrl,
      currentContent: effectiveResult,
      cancelToken: cancelToken,
    );
    _activeCtx = ctx;

    try {
      cancelToken?.throwIfCancelled();

      final asyncRewrite = LegadoRuleEvaluator._asyncRewriteCache.getOrPut(
        (jsCode, _parsedJsLib.sanitizedJsLib),
        () => LegadoJsAsyncRewriter.rewrite(
          body: jsCode,
          jsLib: _parsedJsLib.sanitizedJsLib,
        ),
      );
      final prepared = asyncRewrite.body;
      final jsLibSource = asyncRewrite.jsLib;
      final hasInlineCryptoJs =
          LegadoCryptoJsShim.definesInlineCryptoJs(jsCode) ||
          LegadoCryptoJsShim.definesInlineCryptoJs(jsLibSource);
      final needsCryptoJs =
          !hasInlineCryptoJs &&
          (_parsedJsLib.requestsCryptoJs ||
              _cryptoJsWordRegex.hasMatch(jsCode) ||
              _cryptoJsWordRegex.hasMatch(jsLibSource));
      final needsRhino =
          LegadoRhinoCompatPrelude.needsPrelude(jsCode) ||
          LegadoRhinoCompatPrelude.needsPrelude(jsLibSource);

      final rt = _obtainRuntime();
      if (_loadedJsLibGen == rt.runtimeGeneration &&
          _loadedJsLib != null &&
          _loadedJsLib != jsLibSource) {
        rt.resetRuntime();
        _resetPreludeTracking();
      }
      if (!rt.isRuntimeActive || _staticInstalledGen != rt.runtimeGeneration) {
        _resetPreludeTracking();
      }

      final cfg = <String, Object?>{
        'ruleUrl': session.ruleUrl.isNotEmpty
            ? session.ruleUrl
            : ctx.activeBaseUrl,
        'key': keyword ?? session.searchKeyword,
        'webViewUA': SourceHttpClient.defaultUserAgent,
        'rawSourceKey': rawSourceKey,
        'bookSourceName': bookSource?.bookSourceName ?? '',
        'bookSourceType': bookSource?.bookSourceType ?? 0,
        'bookSourceComment': bookSource?.bookSourceComment ?? '',
        'variableComment': bookSource?.variableComment ?? '',
        'rawHeader': bookSource?.rawHeader ?? '',
        'loginUrl': bookSource?.loginUrl ?? '',
        'headers': bookSource?.headers ?? const <String, String>{},
        'chapterTitle': session.chapterTitle,
        'chapterIndex': session.chapterIndex,
        'chapterUrl': session.chapterUrl,
        'totalChapterNum': session.totalChapterNum,
        'clearCryptoJs': false,
      };

      final baseBindings = <String, Object?>{
        'result': effectiveResult,
        'src': effectiveSrc,
        'baseUrl': ctx.activeBaseUrl,
        'key': keyword ?? session.searchKeyword,
        'page': page ?? 1,
        'title': session.chapterTitle,
        'chapter': <String, Object?>{
          'title': session.chapterTitle,
          'url': session.chapterUrl,
          'index': session.chapterIndex,
        },
        '__legadoResultBlocks': ?elementBlocks,
        if (resolvedGroups != null)
          for (var idx = 0; idx < resolvedGroups.length; idx++)
            '\$$idx': resolvedGroups[idx],
      };
      final transientKeys = <String>[
        ...baseBindings.keys,
        '__pureReadCfg',
        '__pureReadTransientKeys',
      ];
      cfg['keepKeys'] = transientKeys;

      final gen = rt.runtimeGeneration;
      final needStatic = _staticInstalledGen != gen;
      final needRhino = needsRhino && _rhinoInstalledGen != gen;
      final needCrypto =
          needsCryptoJs && !hasInlineCryptoJs && _cryptoJsInstalledGen != gen;
      final needJsLib =
          jsLibSource.isNotEmpty &&
          (_loadedJsLibGen != gen || _loadedJsLib != jsLibSource);

      if (needStatic || needRhino || needCrypto || needJsLib) {
        final bootBuf = StringBuffer();
        if (needStatic) {
          bootBuf.writeln(_legadoStaticPreludeScript);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needRhino || needCrypto || needJsLib) {
          bootBuf.writeln('__pureReadPrepareEval(__pureReadCfg);');
        }
        if (needRhino) {
          bootBuf.writeln(LegadoRhinoCompatPrelude.jsPrelude);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needCrypto) {
          bootBuf.writeln(LegadoCryptoJsShim.jsPrelude);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        if (needJsLib) {
          bootBuf.writeln(jsLibSource);
          bootBuf.writeln('__pureReadCaptureBaseline(__pureReadTransientKeys);');
        }
        final bootCfg = Map<String, Object?>.of(cfg)
          ..['clearCryptoJs'] = needCrypto;
        final bootBindings = <String, Object?>{
          ...baseBindings,
          '__pureReadTransientKeys': transientKeys,
          '__pureReadCfg': bootCfg,
        };
        try {
          final bootRes = await rt.evaluate(
            bootBuf.toString(),
            bindings: bootBindings,
            timeout: evaluator.jsTimeout,
            cancelToken: cancelToken,
          );
          session.logs.addAll(bootRes.logs);
          final activeGen = rt.runtimeGeneration;
          if (needStatic) _staticInstalledGen = activeGen;
          if (needRhino) _rhinoInstalledGen = activeGen;
          if (needCrypto) _cryptoJsInstalledGen = activeGen;
          if (needJsLib) {
            _loadedJsLib = jsLibSource;
            _loadedJsLibGen = activeGen;
          } else if (jsLibSource.isEmpty && _loadedJsLibGen != activeGen) {
            _loadedJsLib = '';
            _loadedJsLibGen = activeGen;
          }
        } catch (_) {
          rt.resetRuntime();
          _resetPreludeTracking();
          rethrow;
        }
      }

      final clearCryptoJs =
          hasInlineCryptoJs && _cryptoJsInstalledGen == rt.runtimeGeneration;
      cfg['clearCryptoJs'] = clearCryptoJs;
      if (clearCryptoJs) {
        _cryptoJsInstalledGen = -1;
      }

      final evalBindings = <String, Object?>{
        ...baseBindings,
        '__pureReadCfg': cfg,
      };
      final driver = asyncRewrite.isAsync
          ? '__pureReadPrepareEval(__pureReadCfg);\n$prepared'
          : '__pureReadPrepareEval(__pureReadCfg);\n{\n$prepared\n}';

      final res = await rt.evaluate(
        driver,
        bindings: evalBindings,
        timeout: evaluator.jsTimeout,
        cancelToken: cancelToken,
      );
      if (!rt.isRuntimeActive || _staticInstalledGen != rt.runtimeGeneration) {
        _resetPreludeTracking();
      }
      session.logs.addAll(res.logs);
      final rawOut = res.value.trim();
      if (rawOut.startsWith('{"__pureReadOuterHtml":')) {
        try {
          final decoded = jsonDecode(rawOut);
          if (decoded is Map && decoded.containsKey('__pureReadOuterHtml')) {
            return (decoded['__pureReadOuterHtml']?.toString() ?? '').trim();
          }
        } catch (_) {}
      }
      return rawOut;
    } finally {
      _activeCtx = null;
      jsoupBridge.dispose();
      if (identical(_evalLock, lockCompleter.future)) {
        _evalLock = null;
      }
      lockCompleter.complete();
      _activeCalls--;
      if (_activeCalls == 0 && _disposed) {
        await _disposeRuntimeNow();
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    if (_activeCalls > 0) {
      final completer = _disposeCompleter ??= Completer<void>();
      await completer.future;
      return;
    }
    await _disposeRuntimeNow();
  }

  Future<void> _disposeRuntimeNow() async {
    final rt = runtime;
    runtime = null;
    _resetPreludeTracking();
    if (rt != null) {
      await rt.dispose();
    }
    final completer = _disposeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _disposeCompleter = null;
  }
}
