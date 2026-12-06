part of 'legado_rule_evaluator.dart';

final RegExp _exactGetRegex = RegExp(
  r'^@get\s*:\s*\{([^}]+)\}(?:##([\s\S]*))?$',
  caseSensitive: false,
);
final RegExp _putBlockStartRegex = RegExp(
  r'@put\s*:\s*\{',
  caseSensitive: false,
);
final RegExp _getBlockStartRegex = RegExp(
  r'@get\s*:\s*\{',
  caseSensitive: false,
);
final RegExp _mustacheGetVarRegex = RegExp(
  r'^@get\s*:\s*\{([^}]+)\}$',
  caseSensitive: false,
);
final RegExp _mustacheJavaGetRegex = RegExp(
  r'^java\.get\(\s*([\s\S]+?)\s*\)$',
);
final RegExp _mustacheCaptureRegex = RegExp(r'^\$\{?(\d+)\}?$');
final RegExp _signedIntRegex = RegExp(r'^[+-]?\d+$');
final RegExp _whitespaceRegex = RegExp(r'\s+');
final RegExp _chineseChapterNumRegex = RegExp(
  r'第([零一二两三四五六七八九十百千万〇]+)(章|节|回|卷|话|部)',
);
final RegExp _inlineSingleBracePlaceholderRegex = RegExp(
  r'\{(?:\$\.[^}]+|@@[^}]+)\}',
);
final RegExp _cssAttrPlaceholderStartRegex = RegExp(
  r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*\[[^\]]*\]|\[[a-zA-Z_-][a-zA-Z0-9_-]*(?:[~|^$*]?=[^\]]*)?\])',
);
final RegExp _cssClassIdPseudoPlaceholderRegex = RegExp(
  r'^(?:[a-zA-Z*][a-zA-Z0-9_-]*(?:\.[a-zA-Z_-]|#[a-zA-Z_-]|:(?!//)[a-zA-Z-])|(?:[a-zA-Z*#.\[][^\s]*\s*>\s*[a-zA-Z*#.\[:]))',
);
final RegExp _brTagRegex = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _blockTagBreakRegex = RegExp(
  r'</?(?:p|div|li|tr|h[1-6]|blockquote)\b[^>]*>',
  caseSensitive: false,
);
final RegExp _horizontalSpaceRegex = RegExp(r'[ \t]+');
final RegExp _bareJsonPathPattern = RegExp(
  r'^[a-zA-Z_][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
);
final RegExp _rootJsonBracketPattern = RegExp(
  r'^(?:\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])+(?:\.[a-zA-Z0-9_*]+|\[\*\]|\[-?\d*(?::-?\d*(?::-?\d*)?)?\])*$',
);
final Random _secureRandom = Random.secure();

extension _LegadoRulePipelineX on LegadoRuleEvaluator {
  Future<String> _evaluateInitRuleImpl(
    String input,
    String initRule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var working = initRule.trim();
    if (working.isEmpty) return input;

    _guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    working = await _processPutAndGet(
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );
    if (working.isEmpty) {
      if (httpClient != null) {
        await activeSession.flushCookies(httpClient!);
      }
      return input;
    }

    final stages = _parseStages(working);
    var current = input;

    for (final stage in stages) {
      cancelToken?.throwIfCancelled();
      switch (stage) {
        case _SelectorStage(:final rule):
          final resolved = await _resolveMustacheInRule(
            rule,
            input: current,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
          final normalized = _normalizeRuleForInput(current, resolved);
          if (LegadoSelectorEngine.isRegexListRule(normalized)) {
            final items = LegadoSelectorEngine.selectElements(
              current,
              normalized,
            );
            current = items.isEmpty ? '' : items.first;
          } else {
            final elements = LegadoSelectorEngine.selectElements(
              current,
              normalized,
            );
            if (elements.isNotEmpty) {
              current = elements.first;
            } else {
              current = LegadoSelectorEngine.selectOne(current, normalized);
            }
          }
        case _JsStage(:final code):
          final resolvedCode =
              (code.contains('{{') && code.contains('}}'))
                  ? await _resolveMustacheExpressionsOnly(
                      code,
                      input: current,
                      baseUrl: baseUrl,
                      keyword: keyword,
                      page: page,
                      session: activeSession,
                      isJsCode: true,
                      cancelToken: cancelToken,
                    )
                  : code;
          current = await _runJsSnippet(
            resolvedCode,
            result: current,
            src: input,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
      }
      if (current.isEmpty) break;
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }
    return current;
  }

  Future<List<String>> _evaluateListImpl(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var workingRule = rule.trim();
    if (workingRule.isEmpty) return const <String>[];

    _guardUnsupportedFeatures(workingRule);

    final activeSession = session ?? LegadoEvalSession();
    if (httpClient != null) {
      await activeSession.preloadCookies(httpClient!, <String>[
        baseUrl,
        source?.bookSourceUrl ?? '',
        source?.normalizedBaseUrl ?? '',
      ]);
    }

    workingRule = await _processPutAndGet(
      workingRule,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = _parseStages(workingRule);
    var values = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];
      final isLastStage = i == stages.length - 1;
      final nextStageIsJs = i + 1 < stages.length && stages[i + 1] is _JsStage;

      switch (stage) {
        case _SelectorStage(:final rule):
          final nextValues = <String>[];
          for (final currentInput in values) {
            nextValues.addAll(
              await _evaluateSelectorStageList(
                currentInput,
                rule,
                baseUrl: baseUrl,
                keyword: keyword,
                page: page,
                session: activeSession,
                preserveRawHtmlForNextJs: nextStageIsJs,
                cancelToken: cancelToken,
              ),
            );
          }
          values = nextValues;

        case _JsStage(:final code):
          final nextValues = <String>[];
          final inputs = values.isEmpty ? const <String>[''] : values;
          for (final currentInput in inputs) {
            final resolvedCode =
                (code.contains('{{') && code.contains('}}'))
                    ? await _resolveMustacheExpressionsOnly(
                        code,
                        input: currentInput,
                        baseUrl: baseUrl,
                        keyword: keyword,
                        page: page,
                        session: activeSession,
                        isJsCode: true,
                        cancelToken: cancelToken,
                      )
                    : code;
            final jsOut = await _runJsSnippet(
              resolvedCode,
              result: currentInput,
              src: input,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              cancelToken: cancelToken,
            );
            if (jsOut.isEmpty) continue;
            final trimmedOut = jsOut.trim();
            if (isLastStage &&
                trimmedOut.startsWith('[') &&
                trimmedOut.endsWith(']')) {
              final unpacked = _tryDecodeJsonStringList(trimmedOut);
              if (unpacked != null) {
                nextValues.addAll(unpacked);
                continue;
              }
            }
            nextValues.add(jsOut);
          }
          values = nextValues;
      }
      if (values.isEmpty && stage is _SelectorStage) {
        break;
      }
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return values;
  }

  Future<String> _evaluateStringImpl(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    String joinSeparator = '\n',
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final stages = _parseStages(trimmed);
    if (stages.length == 1 && stages.first is _SelectorStage) {
      _guardUnsupportedFeatures(trimmed);
      final activeSession = session ?? LegadoEvalSession();
      final cleaned = await _processPutAndGet(
        trimmed,
        input: input,
        baseUrl: baseUrl,
        session: activeSession,
        cancelToken: cancelToken,
      );
      final resultStr = await _evaluateSingleStageString(
        input,
        cleaned,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: activeSession,
        joinSeparator: joinSeparator,
        cancelToken: cancelToken,
      );
      if (httpClient != null) {
        await activeSession.flushCookies(httpClient!);
      }
      return resultStr;
    }

    final list = await evaluateList(
      input,
      rule,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    return list.isEmpty ? '' : list.first;
  }

  Future<String> _evaluateSingleStageString(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required String joinSeparator,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = await _evaluateSingleStageString(
          input,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          joinSeparator: joinSeparator,
          cancelToken: cancelToken,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = await _evaluateSelectorStageList(
          input,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    final bareGet = _tryResolveBareGetRule(trimmed, session);
    if (bareGet != null) {
      return bareGet;
    }

    final regexGroups = LegadoSelectorEngine.decodeRegexMatch(input);
    if (regexGroups != null) {
      return _evaluateRegexMatchedOne(
        regexGroups,
        input,
        trimmed,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        joinSeparator: joinSeparator,
        cancelToken: cancelToken,
      );
    }

    final isTemplate = _isMustacheTemplateRule(trimmed);
    if (isTemplate) {
      final (:selectorPart, :regexSpec) =
          LegadoSelectorEngine.splitTrailingRegex(trimmed);
      final resolvedSelector = await _resolveMustacheInRule(
        selectorPart,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      if (regexSpec.isEmpty) return resolvedSelector;
      final resolvedRegexSpec = await _resolveMustacheInRule(
        regexSpec,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      return LegadoSelectorEngine.applyRegexSpec(
        resolvedSelector,
        resolvedRegexSpec,
      );
    }

    final resolved = await _resolveMustacheInRule(
      trimmed,
      input: input,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    final normalized = _normalizeRuleForInput(input, resolved);
    return LegadoSelectorEngine.selectOne(
      input,
      normalized,
      joinSeparator: joinSeparator,
      preserveRawHtml: _ruleHasTagRegexForHtml(normalized),
    );
  }

  Future<({List<String> items, bool reversed})> _evaluateListBlocksImpl(
    String input,
    String rawListRule, {
    required String baseUrl,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var working = rawListRule.trim();
    if (working.isEmpty) {
      return (items: const <String>[], reversed: false);
    }

    var reversed = false;
    if (working.startsWith('-')) {
      reversed = true;
      working = working.substring(1).trim();
    } else if (working.startsWith('+')) {
      working = working.substring(1).trim();
    }

    _guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    working = await _processPutAndGet(
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = _parseStages(working);
    var blocks = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];

      switch (stage) {
        case _SelectorStage(:final rule):
          final next = <String>[];
          for (final current in blocks) {
            final resolved = await _resolveMustacheInRule(
              rule,
              input: current,
              baseUrl: baseUrl,
              session: activeSession,
              cancelToken: cancelToken,
            );
            final normalized = _normalizeRuleForInput(current, resolved);
            next.addAll(
              LegadoSelectorEngine.selectElements(current, normalized),
            );
          }
          blocks = next;

        case _JsStage(:final code):
          final next = <String>[];
          if (i > 0 &&
              blocks.isNotEmpty &&
              !LegadoSelectorEngine.isRegexMatchEnvelope(blocks.first) &&
              !_isJsonInput(blocks.first)) {
            final resolvedCode =
                (code.contains('{{') && code.contains('}}'))
                    ? await _resolveMustacheExpressionsOnly(
                        code,
                        input: input,
                        baseUrl: baseUrl,
                        session: activeSession,
                        isJsCode: true,
                        cancelToken: cancelToken,
                      )
                    : code;
            final jsOut = await _runJsSnippet(
              resolvedCode,
              result: input,
              src: input,
              elementBlocks: blocks,
              baseUrl: baseUrl,
              session: activeSession,
              cancelToken: cancelToken,
            );
            if (jsOut.isNotEmpty) {
              final trimmedOut = jsOut.trim();
              final hasFollowingJsonSelector = i + 1 < stages.length &&
                  stages[i + 1] is _SelectorStage &&
                  (_looksLikeJsonRule((stages[i + 1] as _SelectorStage).rule));
              if (!hasFollowingJsonSelector &&
                  trimmedOut.startsWith('[') &&
                  trimmedOut.endsWith(']')) {
                final unpacked = _tryDecodeJsonRawItems(trimmedOut);
                if (unpacked != null) {
                  next.addAll(unpacked);
                } else {
                  next.add(jsOut);
                }
              } else {
                next.add(jsOut);
              }
            }
          } else {
            final inputs = blocks.isEmpty ? const <String>[''] : blocks;
            for (final current in inputs) {
              final resolvedCode =
                  (code.contains('{{') && code.contains('}}'))
                      ? await _resolveMustacheExpressionsOnly(
                          code,
                          input: current,
                          baseUrl: baseUrl,
                          session: activeSession,
                          isJsCode: true,
                          cancelToken: cancelToken,
                        )
                      : code;
              final jsOut = await _runJsSnippet(
                resolvedCode,
                result: current,
                src: input,
                baseUrl: baseUrl,
                session: activeSession,
                cancelToken: cancelToken,
              );
              if (jsOut.isEmpty) continue;
              final trimmedOut = jsOut.trim();
              final hasFollowingJsonSelector = i + 1 < stages.length &&
                  stages[i + 1] is _SelectorStage &&
                  (_looksLikeJsonRule((stages[i + 1] as _SelectorStage).rule));
              if (!hasFollowingJsonSelector &&
                  trimmedOut.startsWith('[') &&
                  trimmedOut.endsWith(']')) {
                final unpacked = _tryDecodeJsonRawItems(trimmedOut);
                if (unpacked != null) {
                  next.addAll(unpacked);
                  continue;
                }
              }
              next.add(jsOut);
            }
          }
          blocks = next;
      }

      if (blocks.isEmpty && stage is _SelectorStage) {
        break;
      }
    }

    if (httpClient != null) {
      await activeSession.flushCookies(httpClient!);
    }

    return (items: blocks, reversed: reversed);
  }

  Future<String> _processPutAndGet(
    String rule, {
    required String input,
    required String baseUrl,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    var out = rule;

    if (out.toLowerCase().contains('@put:')) {
      final jsRanges = _findJsBlockedRanges(out);
      final putPattern = _putBlockStartRegex;
      final removeSpans = <({int start, int end})>[];
      var cursor = 0;

      while (cursor < out.length) {
        final match = putPattern.firstMatch(out.substring(cursor));
        if (match == null) break;
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (_isInsideRanges(absStart, jsRanges)) {
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = _findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          cursor = openBrace + 1;
          continue;
        }
        final body = out.substring(openBrace + 1, closeBrace);
        final pairs = _parsePutPairs(body);
        for (final entry in pairs.entries) {
          final val = await evaluateString(
            input,
            entry.value,
            baseUrl: baseUrl,
            session: session,
            cancelToken: cancelToken,
          );
          session.javaVars[entry.key] = val;
        }
        removeSpans.add((start: absStart, end: closeBrace + 1));
        cursor = closeBrace + 1;
      }

      if (removeSpans.isNotEmpty) {
        final buf = StringBuffer();
        var prev = 0;
        for (final span in removeSpans) {
          buf.write(out.substring(prev, span.start));
          prev = span.end;
        }
        buf.write(out.substring(prev));
        out = buf.toString();
      }
    }

    if (out.toLowerCase().contains('@get:')) {
      final jsRanges = _findJsBlockedRanges(out);
      final mustacheRanges = _findMustacheExpressions(out)
          .map((m) => (m.start, m.end))
          .toList(growable: false);
      final getPattern = _getBlockStartRegex;
      final buf = StringBuffer();
      var cursor = 0;

      bool isStandaloneGetBranch(int startIdx, int endIdx) {
        final before = out.substring(0, startIdx).trimRight();
        final validBefore =
            before.isEmpty ||
            before.endsWith('||') ||
            before.endsWith('&&') ||
            before.endsWith('%%');
        if (!validBefore) return false;
        final after = out.substring(endIdx).trimLeft();
        return after.isEmpty ||
            after.startsWith('##') ||
            after.startsWith('||') ||
            after.startsWith('&&') ||
            after.startsWith('%%');
      }

      final branchRanges = _splitTopLevelBranchRanges(out, jsRanges);
      bool isTemplateGetBranch(int startIdx, int endIdx) {
        var branchStart = 0;
        var branchEnd = out.length;
        for (final r in branchRanges) {
          if (startIdx >= r.$1 && endIdx <= r.$2) {
            branchStart = r.$1;
            branchEnd = r.$2;
            break;
          }
        }
        final branchSlice = out.substring(branchStart, branchEnd);
        final candidateBuf = StringBuffer();
        var bCursor = 0;
        while (bCursor < branchSlice.length) {
          final m = getPattern.firstMatch(branchSlice.substring(bCursor));
          if (m == null) {
            candidateBuf.write(branchSlice.substring(bCursor));
            break;
          }
          final relStart = bCursor + m.start;
          final absPos = branchStart + relStart;
          final relOpen = bCursor + m.end - 1;
          if (_isInsideRanges(absPos, jsRanges) ||
              _isInsideRanges(absPos, mustacheRanges)) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          final absClose = _findMatchingSingleBraceClose(out, branchStart + relOpen);
          if (absClose == -1 || absClose >= branchEnd) {
            candidateBuf.write(branchSlice.substring(bCursor, relOpen + 1));
            bCursor = relOpen + 1;
            continue;
          }
          candidateBuf.write(branchSlice.substring(bCursor, relStart));
          candidateBuf.write('{{@get:{_}}}');
          bCursor = (absClose - branchStart) + 1;
        }
        return _isMustacheTemplateRule(candidateBuf.toString());
      }

      while (cursor < out.length) {
        final match = getPattern.firstMatch(out.substring(cursor));
        if (match == null) {
          buf.write(out.substring(cursor));
          break;
        }
        final absStart = cursor + match.start;
        final openBrace = cursor + match.end - 1;
        if (_isInsideRanges(absStart, jsRanges) ||
            _isInsideRanges(absStart, mustacheRanges)) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        final closeBrace = _findMatchingSingleBraceClose(out, openBrace);
        if (closeBrace == -1) {
          buf.write(out.substring(cursor, openBrace + 1));
          cursor = openBrace + 1;
          continue;
        }
        if (isStandaloneGetBranch(absStart, closeBrace + 1)) {
          buf.write(out.substring(cursor, closeBrace + 1));
          cursor = closeBrace + 1;
          continue;
        }
        buf.write(out.substring(cursor, absStart));
        if (isTemplateGetBranch(absStart, closeBrace + 1)) {
          buf.write('{{');
          buf.write(out.substring(absStart, closeBrace + 1));
          buf.write('}}');
        } else {
          final key = _stripQuotes(out.substring(openBrace + 1, closeBrace));
          buf.write(session.getVarWithFallback(key));
        }
        cursor = closeBrace + 1;
      }
      out = buf.toString();
    }

    return out.trim();
  }

  Future<List<String>> _evaluateSelectorStageList(
    String currentInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    bool preserveRawHtmlForNextJs = false,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = await _evaluateSelectorStageList(
          currentInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final part in andParts) {
        combined.addAll(
          await _evaluateSelectorStageList(
            currentInput,
            part,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
            cancelToken: cancelToken,
          ),
        );
      }
      return combined;
    }

    final zipParts = LegadoSelectorEngine.splitTopLevel(trimmed, '%%');
    if (zipParts.length > 1) {
      final lists = <List<String>>[];
      var maxLen = 0;
      for (final part in zipParts) {
        final res = await _evaluateSelectorStageList(
          currentInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          preserveRawHtmlForNextJs: preserveRawHtmlForNextJs,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) {
          lists.add(res);
          if (res.length > maxLen) maxLen = res.length;
        }
      }
      if (lists.isEmpty) return const <String>[];
      final zipped = <String>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    final bareGet = _tryResolveBareGetRule(trimmed, session);
    if (bareGet != null) {
      return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
    }
    final regexGroups = LegadoSelectorEngine.decodeRegexMatch(currentInput);
    if (regexGroups != null) {
      return _evaluateRegexMatchedList(
        regexGroups,
        currentInput,
        trimmed,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
    }
    final isTemplate = _isMustacheTemplateRule(trimmed);
    if (isTemplate) {
      final (:selectorPart, :regexSpec) =
          LegadoSelectorEngine.splitTrailingRegex(trimmed);
      var value = await _resolveMustacheInRule(
        selectorPart,
        input: currentInput,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      );
      if (regexSpec.isNotEmpty) {
        final resolvedRegexSpec = await _resolveMustacheInRule(
          regexSpec,
          input: currentInput,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        value = LegadoSelectorEngine.applyRegexSpec(value, resolvedRegexSpec);
      }
      return value.isEmpty ? const <String>[] : <String>[value];
    }
    final resolvedRule = await _resolveMustacheInRule(
      trimmed,
      input: currentInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    final normalized = _normalizeRuleForInput(currentInput, resolvedRule);
    return LegadoSelectorEngine.selectValues(
      currentInput,
      normalized,
      preserveRawHtml:
          preserveRawHtmlForNextJs || _ruleHasTagRegexForHtml(normalized),
    );
  }

  Future<String> _evaluateRegexMatchedOne(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required String joinSeparator,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = await _evaluateRegexMatchedOne(
          regexGroups,
          envelopeInput,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          joinSeparator: joinSeparator,
          cancelToken: cancelToken,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          branch,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    final vals = await _evaluateRegexMatchedList(
      regexGroups,
      envelopeInput,
      trimmed,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    return vals.isEmpty ? '' : vals.first;
  }

  Future<List<String>> _evaluateRegexMatchedList(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final part in andParts) {
        combined.addAll(
          await _evaluateRegexMatchedList(
            regexGroups,
            envelopeInput,
            part,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            cancelToken: cancelToken,
          ),
        );
      }
      return combined;
    }

    final zipParts = LegadoSelectorEngine.splitTopLevel(trimmed, '%%');
    if (zipParts.length > 1) {
      final lists = <List<String>>[];
      var maxLen = 0;
      for (final part in zipParts) {
        final res = await _evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          part,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        if (res.isNotEmpty) {
          lists.add(res);
          if (res.length > maxLen) maxLen = res.length;
        }
      }
      if (lists.isEmpty) return const <String>[];
      final zipped = <String>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    return _evaluateRegexMatchedLeaf(
      regexGroups,
      envelopeInput,
      trimmed,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
  }

  Future<List<String>> _evaluateRegexMatchedLeaf(
    List<String> regexGroups,
    String envelopeInput,
    String branch, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final bareGet = _tryResolveBareGetRule(branch, session);
    if (bareGet != null) {
      return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
    }

    final (:selectorPart, :regexSpec) =
        LegadoSelectorEngine.splitTrailingRegex(branch);
    final hasCaptureRef =
        LegadoSelectorEngine.containsCaptureGroupRef(selectorPart);

    if (hasCaptureRef || _isPureSingleMustache(selectorPart)) {
      var value = await _resolveMustacheInRule(
        selectorPart,
        input: envelopeInput,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        regexGroups: regexGroups,
        expandCaptures: true,
        cancelToken: cancelToken,
      );
      if (regexSpec.isNotEmpty) {
        final resolvedRegexSpec = await _resolveMustacheInRule(
          regexSpec,
          input: envelopeInput,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          regexGroups: regexGroups,
          cancelToken: cancelToken,
        );
        value = LegadoSelectorEngine.applyRegexSpec(value, resolvedRegexSpec);
      }
      return value.isEmpty ? const <String>[] : <String>[value];
    }

    final resolvedBranch = await _resolveMustacheInRule(
      branch,
      input: envelopeInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    );
    return LegadoSelectorEngine.selectValues(envelopeInput, resolvedBranch);
  }

  Future<String> _resolveMustacheInRule(
    String rule, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    bool expandCaptures = false,
    CancellationToken? cancelToken,
  }) async {
    String expandLiteral(String text) => expandCaptures && regexGroups != null
        ? LegadoSelectorEngine.expandCaptureGroups(text, regexGroups)
        : text;

    var out = rule;
    if (!expandCaptures &&
        page != null &&
        out.contains('<') &&
        out.contains(',')) {
      out = LegadoSelectorEngine.resolvePageConditionals(out, page);
    }
    if (out.contains('{{') && out.contains('}}')) {
      out = await _resolveMustacheExpressionsOnly(
        out,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        regexGroups: regexGroups,
        expandCaptures: expandCaptures,
        cancelToken: cancelToken,
      );
    } else {
      out = expandLiteral(out);
    }
    if (!expandCaptures && (out.contains(r'{$.') || out.contains('{@@'))) {
      final rawContext = (regexGroups != null && regexGroups.isNotEmpty)
          ? regexGroups[0]
          : input;
      out = LegadoSelectorEngine.resolveSingleBraceTemplates(
        out,
        contextInput: rawContext,
      );
    }
    return out;
  }

  Future<String> _resolveMustacheExpressionsOnly(
    String out, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    bool expandCaptures = false,
    bool preserveKeyPage = false,
    bool isJsCode = false,
    CancellationToken? cancelToken,
  }) async {
    String expandLiteral(String text) => expandCaptures && regexGroups != null
        ? LegadoSelectorEngine.expandCaptureGroups(text, regexGroups)
        : text;

    final matches = _findMustacheExpressions(out, isJsCode: isJsCode);
    if (matches.isEmpty) {
      return expandLiteral(out);
    }
    final buf = StringBuffer();
    var cursor = 0;
    for (final m in matches) {
      buf.write(expandLiteral(out.substring(cursor, m.start)));
      final expr = m.expr.trim();
      if (preserveKeyPage && (expr == 'key' || expr == 'page')) {
        buf.write(out.substring(m.start, m.end));
      } else {
        final replacement = await _evaluateMustacheExpression(
          expr,
          input: input,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          regexGroups: regexGroups,
          cancelToken: cancelToken,
        );
        buf.write(replacement);
      }
      cursor = m.end;
    }
    buf.write(expandLiteral(out.substring(cursor)));
    return buf.toString();
  }

  Future<String> _evaluateMustacheExpression(
    String expr, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) async {
    final effectiveInput = (regexGroups != null && regexGroups.isNotEmpty)
        ? regexGroups[0]
        : (LegadoSelectorEngine.decodeRegexMatch(input)?[0] ?? input);
    final groups = regexGroups ?? LegadoSelectorEngine.decodeRegexMatch(input);

    if (expr == 'key') return keyword ?? '';
    if (expr == 'page') return (page ?? 1).toString();
    if (expr == 'baseUrl') return baseUrl;
    if (expr == 'result') return effectiveInput;
    if (expr == 'title' ||
        expr == 'chapter.title' ||
        expr == 'book.durChapterTitle') {
      return session.chapterTitle;
    }
    if (expr == 'chapter.index' || expr == 'book.durChapterIndex') {
      return session.chapterIndex.toString();
    }
    if (expr == 'chapter.url' || expr == 'book.durChapterUrl') {
      return session.chapterUrl;
    }
    if (expr == 'book.name') return session.bookName;
    if (expr == 'book.bookUrl') return session.bookUrl;
    if (expr == 'book.tocUrl') return session.tocUrl;
    if (expr == 'book.author') return session.bookAuthor;
    if (expr == 'book.kind') return session.bookKind;
    if (expr == 'book.intro') return session.bookIntro;
    if (expr == 'book.coverUrl') return session.bookCoverUrl;
    if (expr == 'book.customIntro') return session.bookCustomIntro;
    if (expr == 'book.lastChapterName') return session.bookLastChapterName;
    if (expr == 'book.canUpdate') return session.bookCanUpdate.toString();
    if (expr == 'book.totalChapterNum') {
      return session.totalChapterNum.toString();
    }
    if (expr == 'book.origin') {
      return source?.bookSourceUrl ?? baseUrl;
    }
    if (expr == 'book.type') {
      return (source?.bookSourceType ?? 0).toString();
    }
    if (expr == 'book.variable') {
      if (session.bookVariable.isNotEmpty) return session.bookVariable;
      if (session.bookVars.isNotEmpty) return jsonEncode(session.bookVars);
      return '';
    }
    if (expr == 'source.key' || expr == 'source.bookSourceUrl') {
      return source?.bookSourceUrl ?? baseUrl;
    }

    final getVarMatch = _mustacheGetVarRegex.firstMatch(expr);
    if (getVarMatch != null) {
      return session.getVarWithFallback(_stripQuotes(getVarMatch.group(1)!));
    }
    final javaGetMatch = _mustacheJavaGetRegex.firstMatch(expr);
    if (javaGetMatch != null) {
      return session.getVarWithFallback(_stripQuotes(javaGetMatch.group(1)!));
    }

    if (groups != null) {
      final captureMatch = _mustacheCaptureRegex.firstMatch(expr);
      if (captureMatch != null) {
        final idx = int.tryParse(captureMatch.group(1)!);
        if (idx != null && idx >= 0 && idx < groups.length) {
          return groups[idx];
        }
        return '';
      }
    }

    final lowerExpr = expr.toLowerCase();
    if (expr.startsWith(r'$.') ||
        expr.startsWith(r'$[') ||
        lowerExpr.startsWith('@json:')) {
      final clean = lowerExpr.startsWith('@json:')
          ? expr.substring(6).trim()
          : expr;
      return LegadoSelectorEngine.selectOne(effectiveInput, clean);
    }
    if (lowerExpr.startsWith('@css:') ||
        lowerExpr.startsWith('@xpath:') ||
        expr.startsWith('//') ||
        expr.startsWith('./') ||
        expr.startsWith('.//')) {
      return LegadoSelectorEngine.selectOne(effectiveInput, expr);
    }
    if (expr.startsWith('@@')) {
      final subRule = expr.substring(2).trim();
      return LegadoSelectorEngine.selectOne(
        effectiveInput,
        _normalizeRuleForInput(effectiveInput, subRule),
      );
    }
    if (expr.startsWith('@') && !lowerExpr.startsWith('@js:')) {
      final subRule = expr.substring(1).trim();
      return LegadoSelectorEngine.selectOne(
        effectiveInput,
        _normalizeRuleForInput(effectiveInput, subRule),
      );
    }

    final jsExpr = lowerExpr.startsWith('@js:')
        ? expr.substring(4).trim()
        : expr;
    return _runJsSnippet(
      jsExpr,
      result: input,
      src: effectiveInput,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: groups,
      cancelToken: cancelToken,
    );
  }

  Future<String> _runJsSnippet(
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
    cancelToken?.throwIfCancelled();
    _guardUnsupportedFeatures(jsCode);
    final scope = _obtainRuntimeScope();
    return scope.runSnippet(
      jsCode,
      result: result,
      src: src,
      elementBlocks: elementBlocks,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    );
  }
}

String? _tryResolveBareGetRule(String rule, LegadoEvalSession session) {
  final trimmed = rule.trim();
  final match = _exactGetRegex.firstMatch(trimmed);
  if (match == null) return null;
  final key = _stripQuotes(match.group(1) ?? '');
  final value = session.getVarWithFallback(key);
  final regexSpec = match.group(2);
  if (regexSpec != null && regexSpec.isNotEmpty) {
    return LegadoSelectorEngine.applyRegexSpec(value, regexSpec);
  }
  return value;
}

List<(int, int)> _splitTopLevelBranchRanges(
  String input,
  List<(int, int)> jsRanges,
) {
  final ranges = <(int, int)>[];
  var start = 0;
  var braceDepth = 0;
  var bracketDepth = 0;
  var inSingle = false;
  var inDouble = false;

  for (var i = 0; i < input.length; i++) {
    if (_isInsideRanges(i, jsRanges)) continue;
    final ch = input.codeUnitAt(i);
    if (inSingle) {
      if (ch == 0x5C) {
        i++;
      } else if (ch == 0x27) {
        inSingle = false;
      }
      continue;
    }
    if (inDouble) {
      if (ch == 0x5C) {
        i++;
      } else if (ch == 0x22) {
        inDouble = false;
      }
      continue;
    }
    if (ch == 0x27) {
      inSingle = true;
    } else if (ch == 0x22) {
      inDouble = true;
    } else if (ch == 0x7B) {
      braceDepth++;
    } else if (ch == 0x7D) {
      if (braceDepth > 0) braceDepth--;
    } else if (ch == 0x5B) {
      bracketDepth++;
    } else if (ch == 0x5D) {
      if (bracketDepth > 0) bracketDepth--;
    } else if (braceDepth == 0 &&
        bracketDepth == 0 &&
        i + 1 < input.length &&
        ((ch == 0x7C && input.codeUnitAt(i + 1) == 0x7C) ||
            (ch == 0x26 && input.codeUnitAt(i + 1) == 0x26) ||
            (ch == 0x25 && input.codeUnitAt(i + 1) == 0x25))) {
      ranges.add((start, i));
      i++;
      start = i + 1;
    }
  }
  ranges.add((start, input.length));
  return ranges;
}

List<(int, int)> _findJsBlockedRanges(String rule) {
  final ranges = <(int, int)>[];
  for (final m in _jsTagBlockRegex.allMatches(rule)) {
    ranges.add((m.start, m.end));
  }
  final atJsIdx = _findAtJsIndexOutsideTags(rule);
  if (atJsIdx != -1) {
    ranges.add((atJsIdx, rule.length));
  }
  return ranges;
}

bool _isInsideRanges(int pos, List<(int, int)> ranges) {
  for (final r in ranges) {
    if (pos >= r.$1 && pos < r.$2) return true;
  }
  return false;
}

int _findMatchingSingleBraceClose(String input, int openIdx) {
  var depth = 0;
  var inSingle = false;
  var inDouble = false;
  for (var i = openIdx; i < input.length; i++) {
    final ch = input.codeUnitAt(i);
    if (ch == 0x5C /* \ */) {
      i++;
      continue;
    }
    if (ch == 0x27 && !inDouble) {
      inSingle = !inSingle;
    } else if (ch == 0x22 && !inSingle) {
      inDouble = !inDouble;
    } else if (!inSingle && !inDouble) {
      if (ch == 0x7B) {
        depth++;
      } else if (ch == 0x7D) {
        depth--;
        if (depth == 0) return i;
      }
    }
  }
  return -1;
}

bool _ruleHasTagRegexForHtml(String rule) {
  final lower = rule.toLowerCase();
  if (!lower.contains('@html') && !lower.contains('@all')) return false;
  final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
    rule,
  );
  if (regexSpec.isEmpty) return false;
  final spec = regexSpec.endsWith('###')
      ? regexSpec.substring(0, regexSpec.length - 3)
      : regexSpec;
  final sepIdx = spec.indexOf('##');
  final pat = sepIdx == -1 ? spec : spec.substring(0, sepIdx);
  return pat.contains('<') || pat.contains('>');
}

bool _isPureSingleMustache(String selectorPart) {
  final trimmed = selectorPart.trim();
  if (!trimmed.startsWith('{{') || !trimmed.endsWith('}}')) return false;
  final matches = _findMustacheExpressions(trimmed);
  return matches.length == 1 &&
      matches.first.start == 0 &&
      matches.first.end == trimmed.length;
}

Map<String, String> _parsePutPairs(String body) {
  final map = <String, String>{};
  final decoded = LegadoBookSource.tryParseLenientJsonMap('{$body}');
  if (decoded != null) {
    for (final e in decoded.entries) {
      map[e.key] = e.value?.toString() ?? '';
    }
    return map;
  }
  for (final pair in _splitTopLevelPutEntries(body)) {
    final idx = pair.indexOf(':');
    if (idx <= 0) continue;
    final k = _stripQuotes(pair.substring(0, idx));
    final v = _stripQuotes(pair.substring(idx + 1));
    if (k.isNotEmpty) map[k] = v;
  }
  return map;
}

List<String> _splitTopLevelPutEntries(String body) {
  final entries = <String>[];
  var inSingle = false;
  var inDouble = false;
  var braceDepth = 0;
  var bracketDepth = 0;
  var parenDepth = 0;
  var start = 0;
  for (var i = 0; i < body.length; i++) {
    final ch = body.codeUnitAt(i);
    if (ch == 0x5C /* \ */) {
      i++;
      continue;
    }
    if (ch == 0x27 && !inDouble) {
      inSingle = !inSingle;
    } else if (ch == 0x22 && !inSingle) {
      inDouble = !inDouble;
    } else if (!inSingle && !inDouble) {
      if (ch == 0x7B) {
        braceDepth++;
      } else if (ch == 0x7D && braceDepth > 0) {
        braceDepth--;
      } else if (ch == 0x5B) {
        bracketDepth++;
      } else if (ch == 0x5D && bracketDepth > 0) {
        bracketDepth--;
      } else if (ch == 0x28) {
        parenDepth++;
      } else if (ch == 0x29 && parenDepth > 0) {
        parenDepth--;
      } else if (ch == 0x2C &&
          braceDepth == 0 &&
          bracketDepth == 0 &&
          parenDepth == 0) {
        final seg = body.substring(start, i).trim();
        if (seg.isNotEmpty) entries.add(seg);
        start = i + 1;
      }
    }
  }
  final tail = body.substring(start).trim();
  if (tail.isNotEmpty) entries.add(tail);
  return entries;
}

List<String>? _tryDecodeJsonStringList(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded
          .map((e) => e?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
    }
  } catch (_) {}
  return null;
}

List<String>? _tryDecodeJsonRawItems(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded
          .where((e) => e != null)
          .map((e) => e is String ? e : jsonEncode(e))
          .toList(growable: false);
    }
  } catch (_) {}
  return null;
}

bool _looksLikeJsonRule(String rule) {
  final trimmed = rule.trim();
  return trimmed.startsWith(r'$.') ||
      trimmed.startsWith(r'$[') ||
      trimmed.toLowerCase().startsWith('@json:');
}

String _stripQuotes(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length >= 2) {
    final first = trimmed[0];
    final last = trimmed[trimmed.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      return trimmed.substring(1, trimmed.length - 1);
    }
  }
  return trimmed;
}

String _hexDecodeToUtf8(String hex) {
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

String _formatTimestamp(int ms, {required bool utc}) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: utc);
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  final ss = dt.second.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm:$ss';
}

String _formatTimeUTCFromArgs(List<Object?> args) {
  final ms = _coerceTimestampMs(args.isNotEmpty ? args[0] : null);
  var pattern = 'yyyy-MM-dd HH:mm:ss';
  var offsetRaw = 0;
  if (args.length == 2) {
    final second = args[1];
    final parsedNum = _tryParseInt(second);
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
    offsetRaw = _tryParseInt(args[2]) ?? 0;
  }
  final offsetMs = offsetRaw.abs() <= 24
      ? offsetRaw * 3600 * 1000
      : offsetRaw;
  return _formatTimestampWithPattern(
    ms + offsetMs,
    pattern: pattern,
    utc: true,
  );
}

String _toNumChapterImpl(String input) {
  return input.replaceAllMapped(_chineseChapterNumRegex, (m) {
    final numVal = _chineseToInt(m.group(1)!);
    if (numVal == null) return m.group(0)!;
    return '第$numVal${m.group(2)!}';
  });
}

int? _chineseToInt(String cn) {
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

bool _isMustacheTemplateRule(String rule) {
  final trimmed = rule.trim();
  if (!trimmed.contains('{{') &&
      !trimmed.contains(r'{$.') &&
      !trimmed.contains('{@@')) {
    return false;
  }
  final (:selectorPart, :regexSpec) =
      LegadoSelectorEngine.splitTrailingRegex(trimmed);
  if (selectorPart.trim().isEmpty && regexSpec.isNotEmpty) {
    return false;
  }
  final matches = _findMustacheExpressions(selectorPart);
  final buf = StringBuffer();
  var cursor = 0;
  for (final m in matches) {
    buf.write(selectorPart.substring(cursor, m.start));
    cursor = m.end;
  }
  buf.write(selectorPart.substring(cursor));
  final stripped = buf
      .toString()
      .replaceAll(_inlineSingleBracePlaceholderRegex, '')
      .trim();
  if (stripped.isEmpty) return true;
  if (stripped.contains('@') ||
      stripped.startsWith('//') ||
      stripped.startsWith('./') ||
      stripped.startsWith(r'$.') ||
      stripped.startsWith(r'$[') ||
      stripped.startsWith('class.') ||
      stripped.startsWith('id.') ||
      stripped.startsWith('tag.') ||
      stripped.startsWith('text.') ||
      stripped.startsWith('children') ||
      stripped.startsWith('#') ||
      stripped.startsWith('.') ||
      _looksLikeCssSelectorWithPlaceholders(stripped)) {
    return false;
  }
  return true;
}

bool _looksLikeCssSelectorWithPlaceholders(String stripped) {
  // Handles selectors like `a[href*="{{$.id}}"]`, `[data-id="{{$.id}}"]`,
  // `div.item-{{$.id}}`, `div#ch-{{$.id}}`, `div:eq({{page}})`, `ul > li[data]`.
  if (_cssAttrPlaceholderStartRegex.hasMatch(stripped)) {
    return true;
  }
  if (_cssClassIdPseudoPlaceholderRegex.hasMatch(stripped)) {
    return true;
  }
  return false;
}

bool _isJsonInput(String input) => LegadoSelectorEngine.isJsonContainer(input);

String _normalizeRuleForInput(String input, String rule) {
  final trimmed = rule.trim();
  if (trimmed.isEmpty || !_isJsonInput(input)) return rule;
  return _normalizeJsonCombinatorRule(trimmed);
}

String _normalizeJsonCombinatorRule(String rule) {
  final orParts = LegadoSelectorEngine.splitTopLevel(rule, '||');
  if (orParts.length > 1) {
    return orParts.map(_normalizeJsonCombinatorRule).join('||');
  }
  final andParts = LegadoSelectorEngine.splitTopLevel(rule, '&&');
  if (andParts.length > 1) {
    return andParts.map(_normalizeJsonCombinatorRule).join('&&');
  }
  final zipParts = LegadoSelectorEngine.splitTopLevel(rule, '%%');
  if (zipParts.length > 1) {
    return zipParts.map(_normalizeJsonCombinatorRule).join('%%');
  }

  final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
    rule,
  );
  final sel = selectorPart.trim();
  if (sel.isEmpty ||
      sel.startsWith('class.') ||
      sel.startsWith('id.') ||
      sel.startsWith('tag.') ||
      sel.startsWith('text.') ||
      sel == 'children') {
    return rule;
  }
  if (_rootJsonBracketPattern.hasMatch(sel)) {
    final normalizedSel = '\$$sel';
    return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
  }
  if (!_bareJsonPathPattern.hasMatch(sel)) {
    return rule;
  }
  final normalizedSel = '\$.$sel';
  return regexSpec.isEmpty ? normalizedSel : '$normalizedSel##$regexSpec';
}

String _coerceJsTargetToString(Object? target) {
  if (target == null) return '';
  if (target is String) return target;
  if (target is List) {
    return target.map(_coerceJsTargetToString).join('\n');
  }
  if (target is Map) return jsonEncode(target);
  return target.toString();
}

Map<String, Object?> _buildJsHttpResponseMap(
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

Future<void> _cancellableSleep(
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

int _coerceTimestampMs(Object? raw) {
  if (raw == null) return 0;
  if (raw is int) return raw;
  if (raw is num) return raw.isFinite ? raw.toInt() : 0;
  final text = raw.toString().trim();
  if (text.isEmpty) return 0;
  final asNum = num.tryParse(text);
  if (asNum != null && asNum.isFinite) return asNum.toInt();
  return DateTime.tryParse(text)?.millisecondsSinceEpoch ?? 0;
}

int? _tryParseInt(Object? raw) {
  if (raw == null) return null;
  if (raw is int) return raw;
  if (raw is num) return raw.isFinite ? raw.toInt() : null;
  return num.tryParse(raw.toString().trim())?.toInt();
}

String _formatTimestampWithPattern(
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

String _generateUuidV4() {
  final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  final hex = JsCryptoHelpers.hexEncode(bytes);
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20, 32)}';
}

String _formatHtmlTextImpl(String rawHtml) {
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
