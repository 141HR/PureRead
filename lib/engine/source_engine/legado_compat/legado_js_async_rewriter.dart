/// Token-aware JavaScript async rewriter for Legado `jsLib` + script bodies.
///
/// Responsibilities:
/// 1. Scans `jsLib` and the rule script while skipping string literals,
///    template literal static segments (while still scanning inside `${...}`),
///    regex literals, and `//` / `/* ... */` comments.
/// 2. Detects direct async calls (`java.ajax`, `java.ajaxAll`, `java.connect`,
///    `java.post`, `java.head`, `java.getStrResponse`, 2+ arg `java.get`,
///    `Jsoup.connect(...).get()/post()/execute()`, `Thread.sleep`),
///    transitively marks calling functions (`function foo`, `var f = ...`) as
///    `async`, and rewrites calls into `(await ...)` expressions.
/// 3. Wraps scripts that require `await` in an async IIFE with ASI-newline and
///    block-aware trailing `return` injection (`}\nresult`,
///    `java.log(...)\nresponse`), leaving pure-sync scripts unwrapped so QuickJS
///    returns the native completion value.
class LegadoJsAsyncRewriter {
  const LegadoJsAsyncRewriter._();

  static ({String jsLib, String body, bool isAsync}) rewrite({
    required String body,
    String? jsLib,
  }) {
    final trimmedLib = jsLib?.trim() ?? '';
    final libPrefix = trimmedLib.isEmpty ? '' : '$trimmedLib\n';
    final combined = '$libPrefix$body';
    final libOffset = libPrefix.length;

    final tokens = _tokenize(combined);
    if (tokens.isEmpty) {
      return (jsLib: trimmedLib, body: body, isAsync: false);
    }

    final decls = _collectFunctionDecls(tokens, combined);
    final fnByName = <String, List<_FnDecl>>{};
    for (final d in decls) {
      if (d.name != null) {
        (fnByName[d.name!] ??= <_FnDecl>[]).add(d);
      }
    }

    // Track pre-existing `async function foo` / `async method` / `async () =>`.
    final asyncStandaloneFnNames = <String>{};
    final asyncMethodDecls = <_FnDecl>[];
    final asyncMethodNames = <String>{};
    final asyncDeclIds = <int>{};
    for (final d in decls) {
      if (!d.alreadyAsync) continue;
      if (d.name != null) {
        if (d.isMethod) {
          asyncMethodNames.add(d.name!);
          asyncMethodDecls.add(d);
        } else {
          asyncStandaloneFnNames.add(d.name!);
        }
      }
      if (_findIifeCallSpan(tokens, d) != null) {
        asyncDeclIds.add(d.id);
      }
    }

    // Track variables initialized from `Jsoup.connect(...)` for `.execute()`.
    final jsoupConnVars = _collectJsoupConnVars(tokens, combined);

    // Find all built-in async calls + function calls inside each scope.
    final directBuiltinEdits = _findBuiltinAsyncCalls(
      tokens,
      combined,
      jsoupConnVars,
    );

    // Map each builtin async call to its innermost enclosing named decl (or
    // top-level body if in [libOffset..combined.length]).
    var bodyHasAsync = false;
    void markDeclAsync(_FnDecl owner) {
      asyncDeclIds.add(owner.id);
      if (owner.name != null) {
        if (owner.isMethod) {
          if (asyncMethodNames.add(owner.name!)) {
            asyncMethodDecls.add(owner);
          } else if (!asyncMethodDecls.any((d) => d.id == owner.id)) {
            asyncMethodDecls.add(owner);
          }
        } else {
          asyncStandaloneFnNames.add(owner.name!);
        }
      }
    }

    for (final edit in directBuiltinEdits) {
      final owner = _findInnermostDecl(decls, edit.start);
      if (owner != null) {
        markDeclAsync(owner);
        if (edit.start >= libOffset && owner.id == -1) {
          bodyHasAsync = true;
        }
      } else if (edit.start >= libOffset) {
        bodyHasAsync = true;
      }
    }

    // Detect calls & IIFEs to propagate transitive async.
    final allCallSites = _collectSimpleCallSites(tokens, combined);
    final iifeSites = <({int declId, int start, int end, bool alreadyAwaited})>[];
    for (final d in decls) {
      final span = _findIifeCallSpan(tokens, d);
      if (span != null) {
        iifeSites.add((
          declId: d.id,
          start: tokens[span.startTokIdx].start,
          end: tokens[span.endTokIdx].end,
          alreadyAwaited: _isPrecededByAwait(tokens, span.startTokIdx),
        ));
      }
    }

    bool matchesAsyncCall(_SimpleCallSite call) {
      if (!call.isMemberCall) {
        return asyncStandaloneFnNames.contains(call.name);
      }
      if (!asyncMethodNames.contains(call.name)) return false;
      const ambiguousBuiltinMethods = <String>{
        'toString',
        'valueOf',
        'get',
        'post',
        'execute',
        'text',
        'html',
        'outerHtml',
        'attr',
        'select',
        'selectFirst',
        'split',
        'slice',
        'join',
        'trim',
        'replace',
        'match',
        'map',
        'filter',
        'forEach',
        'push',
        'pop',
        'size',
        'isEmpty',
        'contains',
        'toArray',
      };
      if (!ambiguousBuiltinMethods.contains(call.name)) {
        return true;
      }
      if (call.receiverName == null) return false;
      for (final d in asyncMethodDecls) {
        if (d.name == call.name &&
            (d.receiverName == call.receiverName || call.receiverName == 'this')) {
          return true;
        }
      }
      return false;
    }

    var changed = true;
    while (changed) {
      changed = false;
      for (final call in allCallSites) {
        if (call.isDeclHeader || !matchesAsyncCall(call)) continue;
        final owner = _findInnermostDecl(decls, call.start);
        if (owner != null) {
          if (asyncDeclIds.add(owner.id)) {
            changed = true;
          }
          final prevMethodCount = asyncMethodDecls.length;
          final prevFnCount = asyncStandaloneFnNames.length;
          markDeclAsync(owner);
          if (asyncMethodDecls.length != prevMethodCount ||
              asyncStandaloneFnNames.length != prevFnCount) {
            changed = true;
          }
        } else if (call.start >= libOffset) {
          bodyHasAsync = true;
        }
      }
      for (final iife in iifeSites) {
        if (!asyncDeclIds.contains(iife.declId)) continue;
        final owner = _findInnermostDecl(decls, iife.start);
        if (owner != null) {
          if (asyncDeclIds.add(owner.id)) {
            changed = true;
          }
          markDeclAsync(owner);
        } else if (iife.start >= libOffset) {
          bodyHasAsync = true;
        }
      }
    }

    // Check if top-level statements inside `body` contain any user async calls
    // or top-level `await`.
    if (!bodyHasAsync) {
      for (final call in allCallSites) {
        if (call.start >= libOffset &&
            !call.isDeclHeader &&
            matchesAsyncCall(call) &&
            _findInnermostDecl(decls, call.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }
    if (!bodyHasAsync) {
      for (final iife in iifeSites) {
        if (iife.start >= libOffset &&
            asyncDeclIds.contains(iife.declId) &&
            _findInnermostDecl(decls, iife.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }
    if (!bodyHasAsync) {
      for (final tok in tokens) {
        if (tok.start >= libOffset &&
            tok.kind == _TokKind.ident &&
            tok.lexeme == 'await' &&
            _findInnermostDecl(decls, tok.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }

    if (asyncDeclIds.isEmpty && !bodyHasAsync) {
      return (jsLib: trimmedLib, body: body, isAsync: false);
    }

    // Collect edits across `combined`.
    final edits = <_TextEdit>[];

    // 1. Add `async ` to synchronous function declarations that need it.
    for (final d in decls) {
      if (asyncDeclIds.contains(d.id) &&
          !d.alreadyAsync &&
          d.asyncInsertPos != null) {
        edits.add(_TextEdit(d.asyncInsertPos!, d.asyncInsertPos!, 'async '));
      }
    }

    // 2. Wrap builtin async calls with `(await ...)` and internal method remap.
    for (final b in directBuiltinEdits) {
      if (b.alreadyAwaited) {
        if (b.calleeEnd > b.calleeStart) {
          edits.add(_TextEdit(b.calleeStart, b.calleeEnd, b.replacementCallee));
        }
      } else {
        edits.add(_TextEdit(b.start, b.start, '(await '));
        if (b.calleeEnd > b.calleeStart) {
          edits.add(_TextEdit(b.calleeStart, b.calleeEnd, b.replacementCallee));
        }
        edits.add(_TextEdit(b.end, b.end, ')'));
      }
    }

    // 3. Wrap calls to transitive async functions/methods and IIFEs with `(await ...)`.
    for (final call in allCallSites) {
      if (call.alreadyAwaited || call.isDeclHeader || !matchesAsyncCall(call)) {
        continue;
      }
      edits.add(_TextEdit(call.start, call.start, '(await '));
      edits.add(_TextEdit(call.end, call.end, ')'));
    }
    for (final iife in iifeSites) {
      if (iife.alreadyAwaited || !asyncDeclIds.contains(iife.declId)) {
        continue;
      }
      edits.add(_TextEdit(iife.start, iife.start, '(await '));
      edits.add(_TextEdit(iife.end, iife.end, ')'));
    }

    // Partition and apply edits separately to libPrefix vs body so
    // injectTrailingReturn only runs on `body`.
    final libEdits = <_TextEdit>[];
    final bodyEdits = <_TextEdit>[];
    for (final e in edits) {
      if (e.start < libOffset) {
        libEdits.add(e);
      } else {
        bodyEdits.add(
          _TextEdit(e.start - libOffset, e.end - libOffset, e.text),
        );
      }
    }

    final rewrittenLib = trimmedLib.isEmpty
        ? ''
        : _applyEdits(libPrefix, libEdits).trimRight();
    final rewrittenBody = _applyEdits(body, bodyEdits);

    if (!bodyHasAsync) {
      return (jsLib: rewrittenLib, body: rewrittenBody, isAsync: false);
    }

    final withReturn = injectTrailingReturn(rewrittenBody);
    return (
      jsLib: rewrittenLib,
      body: '(async () => {\n$withReturn\n})()',
      isAsync: true,
    );
  }

  /// Injects `return (...);` onto the final top-level expression statement in
  /// [code], honoring JS ASI across newlines and statements following `}`.
  static String injectTrailingReturn(String code) {
    final trimmed = code.trimRight();
    if (trimmed.isEmpty) return trimmed;

    final tokens = _tokenize(trimmed);
    if (tokens.isEmpty) return trimmed;

    final statements = _segmentTopLevelStatements(tokens, trimmed);
    if (statements.isEmpty) return trimmed;

    final lastStmt = statements.last;
    if (lastStmt.isEmpty) return trimmed;

    final firstTok = lastStmt.first;
    final lastTok = lastStmt.last;
    if (!_isReturnableStatement(lastStmt, trimmed)) {
      return trimmed;
    }

    final startIdx = firstTok.start;
    final endIdx = _trimTrailingSemicolon(lastTok, lastStmt)
        ? lastStmt[lastStmt.length - 2].end
        : lastTok.end;
    if (endIdx <= startIdx) return trimmed;

    final exprSlice = trimmed.substring(startIdx, endIdx).trim();
    if (exprSlice.isEmpty) return trimmed;

    final suffix = trimmed.substring(endIdx);
    final cleanSuffix = suffix.trimLeft().startsWith(';')
        ? suffix.trimLeft().substring(1)
        : suffix;
    final prefix = trimmed.substring(0, startIdx);
    return '${prefix}return ($exprSlice);$cleanSuffix';
  }

  static bool _trimTrailingSemicolon(_Tok lastTok, List<_Tok> stmt) {
    return stmt.length >= 2 && lastTok.kind == _TokKind.semi;
  }

  static bool _isReturnableStatement(List<_Tok> stmt, String src) {
    final first = stmt.first;
    final last = stmt.last;
    final effectiveLast =
        stmt.length >= 2 && last.kind == _TokKind.semi
            ? stmt[stmt.length - 2]
            : last;
    if (stmt.length == 1 && first.kind == _TokKind.semi) return false;

    if (first.kind == _TokKind.ident) {
      final kw = first.lexeme;
      if (const <String>{
        'return',
        'throw',
        'var',
        'let',
        'const',
        'if',
        'for',
        'while',
        'do',
        'switch',
        'try',
        'catch',
        'finally',
        'else',
        'with',
        'function',
        'class',
        'break',
        'continue',
        'debugger',
      }.contains(kw)) {
        return false;
      }
      if (kw == 'async' &&
          stmt.length > 1 &&
          stmt[1].kind == _TokKind.ident &&
          stmt[1].lexeme == 'function') {
        return false;
      }
    }

    // Bare block `{ ... }` (not an object literal assigned/parenthesized).
    if (first.kind == _TokKind.lBrace && effectiveLast.kind == _TokKind.rBrace) {
      return false;
    }

    return src.substring(first.start, effectiveLast.end).trim().isNotEmpty;
  }

  static String _applyEdits(String source, List<_TextEdit> edits) {
    if (edits.isEmpty) return source;
    final sorted = List<_TextEdit>.of(edits)
      ..sort((a, b) {
        final cmp = b.start.compareTo(a.start);
        if (cmp != 0) return cmp;
        final endCmp = b.end.compareTo(a.end);
        if (endCmp != 0) return endCmp;
        // Apply insertions before wrappers at identical start in deterministic order:
        // Wait: at same start, `(await ` wraps outward, callee edit happens inside.
        return 0;
      });

    // Apply in reverse offset order; carefully merge edits with same start.
    // Specifically if one edit is replacement `[s, e)` and another is insert `(s, s, '(await ')`,
    // the replacement comes from `s` with `e > s`, so sorting `b.start` then `b.end` puts
    // replacement `[s, e)` BEFORE insert `(s, s)`. That way replacement modifies `s..e`,
    // and THEN `(await ` inserts before it!
    // What if insert `(e, e, ')')` vs insert `(e, e, '(await ')` for nested calls:
    // If callA starts at 10, ends at 30, and arg callB starts at 16, ends at 29: offsets differ!
    // What if `(fn(g()))`? Same end? Wait `g()` ends at 29, `fn(...)` ends at 30!
    // Still, sort: higher start first; for equal start, higher end first.
    var out = source;
    for (final e in sorted) {
      out = out.replaceRange(e.start, e.end, e.text);
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // JS Tokenizer (comments, strings, template literals w/ ${...}, regexes)
  // ---------------------------------------------------------------------------

  static List<_Tok> _tokenize(String src) {
    final tokens = <_Tok>[];
    var i = 0;
    var sawNewline = false;

    void emit(_TokKind kind, int start, int end) {
      tokens.add(
        _Tok(
          kind: kind,
          start: start,
          end: end,
          lexeme: src.substring(start, end),
          lineBreakBefore: sawNewline,
        ),
      );
      sawNewline = false;
    }

    // Track template `${...}` brace depths on a stack so closing `}` resumes
    // template scanning.
    final templateBraceDepthStack = <int>[];
    var braceDepth = 0;

    while (i < src.length) {
      final ch = src.codeUnitAt(i);

      if (ch == 0x0A || ch == 0x0D) {
        sawNewline = true;
        i++;
        continue;
      }
      if (ch == 0x20 || ch == 0x09 || ch == 0x0C || ch == 0x0B) {
        i++;
        continue;
      }

      // Comments or regex / division
      if (ch == 0x2F && i + 1 < src.length) {
        final next = src.codeUnitAt(i + 1);
        if (next == 0x2F) {
          final nl = src.indexOf('\n', i + 2);
          if (nl == -1) break;
          sawNewline = true;
          i = nl + 1;
          continue;
        }
        if (next == 0x2A) {
          final end = src.indexOf('*/', i + 2);
          if (end == -1) break;
          if (src.substring(i + 2, end).contains('\n')) {
            sawNewline = true;
          }
          i = end + 2;
          continue;
        }
      }

      if (ch == 0x2F && _canPrecedeRegex(tokens)) {
        final regexEnd = _findRegexLiteralEnd(src, i);
        if (regexEnd != -1) {
          emit(_TokKind.regex, i, regexEnd);
          i = regexEnd;
          continue;
        }
      }

      // Single/double string literals
      if (ch == 0x27 || ch == 0x22) {
        final end = _scanQuotedStringEnd(src, i, ch);
        emit(_TokKind.string, i, end);
        i = end;
        continue;
      }

      // Template literal start (`...`)
      if (ch == 0x60) {
        final seg = _scanTemplateChunk(src, i, isHead: true);
        emit(_TokKind.template, i, seg.end);
        i = seg.end;
        if (seg.enteredExpr) {
          templateBraceDepthStack.add(braceDepth);
          braceDepth++;
          emit(_TokKind.lBrace, i - 1, i);
        }
        continue;
      }

      // Closing `}`: check if resuming an outer template literal!
      if (ch == 0x7D) {
        braceDepth = braceDepth > 0 ? braceDepth - 1 : 0;
        if (templateBraceDepthStack.isNotEmpty &&
            templateBraceDepthStack.last == braceDepth) {
          templateBraceDepthStack.removeLast();
          emit(_TokKind.rBrace, i, i + 1);
          final seg = _scanTemplateChunk(src, i + 1, isHead: false);
          emit(_TokKind.template, i + 1, seg.end);
          i = seg.end;
          if (seg.enteredExpr) {
            templateBraceDepthStack.add(braceDepth);
            braceDepth++;
            emit(_TokKind.lBrace, i - 1, i);
          }
          continue;
        }
        emit(_TokKind.rBrace, i, i + 1);
        i++;
        continue;
      }

      if (ch == 0x7B) {
        braceDepth++;
        emit(_TokKind.lBrace, i, i + 1);
        i++;
        continue;
      }

      // Identifiers / keywords
      if (_isIdentStart(ch)) {
        final start = i++;
        while (i < src.length && _isIdentPart(src.codeUnitAt(i))) {
          i++;
        }
        emit(_TokKind.ident, start, i);
        continue;
      }

      // Numbers
      if ((ch >= 0x30 && ch <= 0x39) ||
          (ch == 0x2E &&
              i + 1 < src.length &&
              src.codeUnitAt(i + 1) >= 0x30 &&
              src.codeUnitAt(i + 1) <= 0x39)) {
        final start = i++;
        while (i < src.length && _isNumberPart(src.codeUnitAt(i))) {
          if ((src.codeUnitAt(i) == 0x65 || src.codeUnitAt(i) == 0x45) &&
              i + 1 < src.length &&
              (src.codeUnitAt(i + 1) == 0x2B || src.codeUnitAt(i + 1) == 0x2D)) {
            i += 2;
            continue;
          }
          i++;
        }
        emit(_TokKind.number, start, i);
        continue;
      }

      // Punctuators
      switch (ch) {
        case 0x28:
          emit(_TokKind.lParen, i, i + 1);
          i++;
        case 0x29:
          emit(_TokKind.rParen, i, i + 1);
          i++;
        case 0x5B:
          emit(_TokKind.lBracket, i, i + 1);
          i++;
        case 0x5D:
          emit(_TokKind.rBracket, i, i + 1);
          i++;
        case 0x3B:
          emit(_TokKind.semi, i, i + 1);
          i++;
        case 0x2C:
          emit(_TokKind.comma, i, i + 1);
          i++;
        case 0x2E:
          if (i + 2 < src.length &&
              src.codeUnitAt(i + 1) == 0x2E &&
              src.codeUnitAt(i + 2) == 0x2E) {
            emit(_TokKind.op, i, i + 3);
            i += 3;
          } else {
            emit(_TokKind.dot, i, i + 1);
            i++;
          }
        case 0x3D:
          if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3E) {
            emit(_TokKind.arrow, i, i + 2);
            i += 2;
          } else if (i + 2 < src.length &&
              src.codeUnitAt(i + 1) == 0x3D &&
              src.codeUnitAt(i + 2) == 0x3D) {
            emit(_TokKind.op, i, i + 3);
            i += 3;
          } else if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3D) {
            emit(_TokKind.op, i, i + 2);
            i += 2;
          } else {
            emit(_TokKind.assign, i, i + 1);
            i++;
          }
        case 0x3A:
          emit(_TokKind.colon, i, i + 1);
          i++;
        case 0x3F:
          if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x2E) {
            emit(_TokKind.dot, i, i + 2);
            i += 2;
          } else if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3F) {
            emit(_TokKind.op, i, i + 2);
            i += 2;
          } else {
            emit(_TokKind.question, i, i + 1);
            i++;
          }
        default:
          // Multi-char operators (`++`, `--`, `&&`, `||`, `!=`, `<=`, etc.)
          final start = i++;
          if (ch == 0x2B || ch == 0x2D) {
            if (i < src.length && src.codeUnitAt(i) == ch) {
              emit(_TokKind.update, start, i + 1);
              i++;
              continue;
            }
            if (i < src.length && src.codeUnitAt(i) == 0x3D) {
              i++;
              emit(_TokKind.assign, start, i);
              continue;
            }
            emit(_TokKind.op, start, i);
            continue;
          }
          if ((ch == 0x26 && i < src.length && src.codeUnitAt(i) == 0x26) ||
              (ch == 0x7C && i < src.length && src.codeUnitAt(i) == 0x7C)) {
            i++;
            if (i < src.length && src.codeUnitAt(i) == 0x3D) {
              i++;
              emit(_TokKind.assign, start, i);
            } else {
              emit(_TokKind.op, start, i);
            }
            continue;
          }
          if (ch == 0x21 && i < src.length && src.codeUnitAt(i) == 0x3D) {
            i++;
            if (i < src.length && src.codeUnitAt(i) == 0x3D) i++;
            emit(_TokKind.op, start, i);
            continue;
          }
          if ((ch == 0x3C || ch == 0x3E) &&
              i < src.length &&
              (src.codeUnitAt(i) == 0x3D || src.codeUnitAt(i) == ch)) {
            if (src.codeUnitAt(i) == ch) {
              i++;
              if (ch == 0x3E && i < src.length && src.codeUnitAt(i) == 0x3E) {
                i++;
              }
            }
            if (i < src.length && src.codeUnitAt(i) == 0x3D) {
              i++;
              emit(_TokKind.assign, start, i);
            } else {
              emit(_TokKind.op, start, i);
            }
            continue;
          }
          emit(ch == 0x21 || ch == 0x7E ? _TokKind.unary : _TokKind.op, start, i);
      }
    }
    return tokens;
  }

  static bool _canPrecedeRegex(List<_Tok> tokens) {
    if (tokens.isEmpty) return true;
    final prev = tokens.last;
    switch (prev.kind) {
      case _TokKind.lParen:
      case _TokKind.lBracket:
      case _TokKind.lBrace:
      case _TokKind.comma:
      case _TokKind.semi:
      case _TokKind.colon:
      case _TokKind.question:
      case _TokKind.assign:
      case _TokKind.arrow:
      case _TokKind.op:
      case _TokKind.unary:
        return true;
      case _TokKind.ident:
        return const <String>{
          'return',
          'throw',
          'case',
          'delete',
          'void',
          'typeof',
          'instanceof',
          'in',
          'of',
          'new',
          'else',
          'do',
          'await',
          'yield',
        }.contains(prev.lexeme);
      case _TokKind.rParen:
        // `if (cond) /re/.test(...)`
        var depth = 0;
        for (var j = tokens.length - 1; j >= 0; j--) {
          if (tokens[j].kind == _TokKind.rParen) {
            depth++;
          } else if (tokens[j].kind == _TokKind.lParen) {
            depth--;
            if (depth == 0) {
              if (j > 0 && tokens[j - 1].kind == _TokKind.ident) {
                return const <String>{
                  'if',
                  'for',
                  'while',
                  'with',
                }.contains(tokens[j - 1].lexeme);
              }
              return false;
            }
          }
        }
        return false;
      default:
        return false;
    }
  }

  static int _findRegexLiteralEnd(String src, int slashIdx) {
    var inClass = false;
    var i = slashIdx + 1;
    while (i < src.length) {
      final ch = src.codeUnitAt(i);
      if (ch == 0x0A || ch == 0x0D) return -1;
      if (ch == 0x5C) {
        if (i + 1 >= src.length) return -1;
        i += 2;
        continue;
      }
      if (ch == 0x5B) {
        inClass = true;
      } else if (ch == 0x5D && inClass) {
        inClass = false;
      } else if (ch == 0x2F && !inClass) {
        i++;
        while (i < src.length && _isRegexFlag(src.codeUnitAt(i))) {
          i++;
        }
        return i;
      }
      i++;
    }
    return -1;
  }

  static int _scanQuotedStringEnd(String src, int start, int quote) {
    var i = start + 1;
    while (i < src.length) {
      final ch = src.codeUnitAt(i);
      if (ch == 0x5C) {
        i += (i + 1 < src.length) ? 2 : 1;
        continue;
      }
      if (ch == quote) {
        return i + 1;
      }
      i++;
    }
    return src.length;
  }

  static ({int end, bool enteredExpr}) _scanTemplateChunk(
    String src,
    int start, {
    required bool isHead,
  }) {
    var i = isHead ? start + 1 : start;
    while (i < src.length) {
      final ch = src.codeUnitAt(i);
      if (ch == 0x5C) {
        i += (i + 1 < src.length) ? 2 : 1;
        continue;
      }
      if (ch == 0x24 && i + 1 < src.length && src.codeUnitAt(i + 1) == 0x7B) {
        return (end: i + 2, enteredExpr: true);
      }
      if (ch == 0x60) {
        return (end: i + 1, enteredExpr: false);
      }
      i++;
    }
    return (end: src.length, enteredExpr: false);
  }

  // ---------------------------------------------------------------------------
  // Function declaration discovery & call rewriting
  // ---------------------------------------------------------------------------

  static List<_FnDecl> _collectFunctionDecls(List<_Tok> tokens, String src) {
    final decls = <_FnDecl>[];
    var nextId = 1;

    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];

      // 1. `async? function name?(...) { ... }`
      if (tok.kind == _TokKind.ident && tok.lexeme == 'function') {
        final isAlreadyAsync =
            i > 0 &&
            tokens[i - 1].kind == _TokKind.ident &&
            tokens[i - 1].lexeme == 'async' &&
            !tokens[i].lineBreakBefore;
        final declStartTokIdx = isAlreadyAsync ? i - 1 : i;
        // Look back for `const|let|var name = function`, `obj.name = function`,
        // or `{ name: function }`.
        String? fnName;
        var isMethod = false;
        String? receiverName;
        final insertPos = tok.start;
        var parenIdx = i + 1;
        if (i + 1 < tokens.length && tokens[i + 1].kind == _TokKind.ident) {
          fnName = tokens[i + 1].lexeme;
          parenIdx = i + 2;
        } else {
          final assignOrColonIdx = isAlreadyAsync ? i - 2 : i - 1;
          if (assignOrColonIdx >= 1 &&
              tokens[assignOrColonIdx].kind == _TokKind.assign) {
            final assigned = _findAssignedFuncTarget(tokens, assignOrColonIdx);
            fnName = assigned.name;
            isMethod = assigned.isMethod;
            receiverName = assigned.receiverName;
          } else if (assignOrColonIdx >= 1 &&
              tokens[assignOrColonIdx].kind == _TokKind.colon) {
            final prop = _findPropertyFuncTarget(tokens, assignOrColonIdx);
            fnName = prop.name;
            isMethod = prop.isMethod;
            receiverName = prop.receiverName;
          }
        }

        if (parenIdx < tokens.length && tokens[parenIdx].kind == _TokKind.lParen) {
          final closeParen = _findMatchingTok(tokens, parenIdx, _TokKind.lParen, _TokKind.rParen);
          if (closeParen != -1 &&
              closeParen + 1 < tokens.length &&
              tokens[closeParen + 1].kind == _TokKind.lBrace) {
            final openBrace = closeParen + 1;
            final closeBrace = _findMatchingTok(
              tokens,
              openBrace,
              _TokKind.lBrace,
              _TokKind.rBrace,
            );
            if (closeBrace != -1) {
              decls.add(
                _FnDecl(
                  id: nextId++,
                  name: fnName,
                  isMethod: isMethod,
                  receiverName: receiverName,
                  bodyStart: tokens[openBrace].start,
                  bodyEnd: tokens[closeBrace].end,
                  asyncInsertPos: isAlreadyAsync ? null : insertPos,
                  alreadyAsync: isAlreadyAsync,
                  headerTokIdx: i,
                  declStartTokIdx: declStartTokIdx,
                  declEndTokIdx: closeBrace,
                ),
              );
            }
          }
        }
        continue;
      }

      // 2. Arrow functions: `(...) => { ... }` or `ident => ...`
      if (tok.kind == _TokKind.arrow && i > 0 && i + 1 < tokens.length) {
        var paramStartIdx = i - 1;
        if (tokens[i - 1].kind == _TokKind.rParen) {
          paramStartIdx = _findMatchingTokBackward(
            tokens,
            i - 1,
            _TokKind.lParen,
            _TokKind.rParen,
          );
          if (paramStartIdx == -1) continue;
        } else if (tokens[i - 1].kind != _TokKind.ident) {
          continue;
        }

        final isAlreadyAsync =
            paramStartIdx > 0 &&
            tokens[paramStartIdx - 1].kind == _TokKind.ident &&
            tokens[paramStartIdx - 1].lexeme == 'async' &&
            !tokens[paramStartIdx].lineBreakBefore;
        final declStartTokIdx = isAlreadyAsync ? paramStartIdx - 1 : paramStartIdx;
        final insertPos = tokens[paramStartIdx].start;

        String? fnName;
        var isMethod = false;
        String? receiverName;
        final checkAssignIdx =
            isAlreadyAsync ? paramStartIdx - 2 : paramStartIdx - 1;
        if (checkAssignIdx >= 1 &&
            tokens[checkAssignIdx].kind == _TokKind.assign) {
          final assigned = _findAssignedFuncTarget(tokens, checkAssignIdx);
          fnName = assigned.name;
          isMethod = assigned.isMethod;
          receiverName = assigned.receiverName;
        } else if (checkAssignIdx >= 1 &&
            tokens[checkAssignIdx].kind == _TokKind.colon) {
          final prop = _findPropertyFuncTarget(tokens, checkAssignIdx);
          fnName = prop.name;
          isMethod = prop.isMethod;
          receiverName = prop.receiverName;
        }

        final bodyTok = tokens[i + 1];
        if (bodyTok.kind == _TokKind.lBrace) {
          final closeBrace = _findMatchingTok(
            tokens,
            i + 1,
            _TokKind.lBrace,
            _TokKind.rBrace,
          );
          if (closeBrace != -1) {
            decls.add(
              _FnDecl(
                id: nextId++,
                name: fnName,
                isMethod: isMethod,
                receiverName: receiverName,
                bodyStart: bodyTok.start,
                bodyEnd: tokens[closeBrace].end,
                asyncInsertPos: isAlreadyAsync ? null : insertPos,
                alreadyAsync: isAlreadyAsync,
                headerTokIdx: paramStartIdx,
                declStartTokIdx: declStartTokIdx,
                declEndTokIdx: closeBrace,
              ),
            );
          }
        } else {
          // Expression-body arrow `x => java.ajax(x)`
          final exprEnd = _findArrowExprEnd(tokens, i + 1);
          if (exprEnd >= i + 1) {
            decls.add(
              _FnDecl(
                id: nextId++,
                name: fnName,
                isMethod: isMethod,
                receiverName: receiverName,
                bodyStart: tok.end,
                bodyEnd: tokens[exprEnd].end + 1,
                asyncInsertPos: isAlreadyAsync ? null : insertPos,
                alreadyAsync: isAlreadyAsync,
                headerTokIdx: paramStartIdx,
                declStartTokIdx: declStartTokIdx,
                declEndTokIdx: exprEnd,
              ),
            );
          }
        }
        continue;
      }

      // 3. ES6 object/class method shorthand: `{ async? foo(...) { ... } }`
      if (tok.kind == _TokKind.ident &&
          i + 2 < tokens.length &&
          tokens[i + 1].kind == _TokKind.lParen &&
          (i == 0 || tokens[i - 1].kind != _TokKind.dot) &&
          !const <String>{
            'if',
            'for',
            'while',
            'switch',
            'catch',
            'with',
            'function',
            'constructor',
            'async',
          }.contains(tok.lexeme)) {
        final prevIsGetterSetter =
            i > 0 &&
            tokens[i - 1].kind == _TokKind.ident &&
            (tokens[i - 1].lexeme == 'get' || tokens[i - 1].lexeme == 'set');
        final prevIsAfterFunction =
            i > 0 &&
            tokens[i - 1].kind == _TokKind.ident &&
            tokens[i - 1].lexeme == 'function';
        if (!prevIsGetterSetter && !prevIsAfterFunction) {
          final isAlreadyAsync =
              i > 0 &&
              tokens[i - 1].kind == _TokKind.ident &&
              tokens[i - 1].lexeme == 'async' &&
              !tok.lineBreakBefore;
          final prefixTokIdx = isAlreadyAsync ? i - 1 : i;
          final validPrefix =
              prefixTokIdx == 0 ||
              const <_TokKind>{
                _TokKind.lBrace,
                _TokKind.comma,
                _TokKind.semi,
                _TokKind.rBrace,
              }.contains(tokens[prefixTokIdx - 1].kind) ||
              (tokens[prefixTokIdx - 1].kind == _TokKind.ident &&
                  tokens[prefixTokIdx - 1].lexeme == 'static');
          if (validPrefix) {
            final closeParen = _findMatchingTok(
              tokens,
              i + 1,
              _TokKind.lParen,
              _TokKind.rParen,
            );
            if (closeParen != -1 &&
                closeParen + 1 < tokens.length &&
                tokens[closeParen + 1].kind == _TokKind.lBrace) {
              final openBrace = closeParen + 1;
              final closeBrace = _findMatchingTok(
                tokens,
                openBrace,
                _TokKind.lBrace,
                _TokKind.rBrace,
              );
              if (closeBrace != -1) {
                decls.add(
                  _FnDecl(
                    id: nextId++,
                    name: tok.lexeme,
                    isMethod: true,
                    receiverName: _findEnclosingObjectName(tokens, prefixTokIdx),
                    bodyStart: tokens[openBrace].start,
                    bodyEnd: tokens[closeBrace].end,
                    asyncInsertPos: isAlreadyAsync ? null : tok.start,
                    alreadyAsync: isAlreadyAsync,
                    headerTokIdx: i,
                    declStartTokIdx: prefixTokIdx,
                    declEndTokIdx: closeBrace,
                  ),
                );
              }
            }
          }
        }
      }
    }

    return decls;
  }

  static ({String? name, bool isMethod, String? receiverName})
      _findAssignedFuncTarget(List<_Tok> tokens, int assignIdx) {
    if (assignIdx <= 0) {
      return (name: null, isMethod: false, receiverName: null);
    }
    final lhs = tokens[assignIdx - 1];
    if (lhs.kind != _TokKind.ident) {
      return (name: null, isMethod: false, receiverName: null);
    }
    if (assignIdx >= 3 && tokens[assignIdx - 2].kind == _TokKind.dot) {
      final recvTok = tokens[assignIdx - 3];
      final recv = recvTok.kind == _TokKind.ident ? recvTok.lexeme : null;
      return (name: lhs.lexeme, isMethod: true, receiverName: recv);
    }
    return (name: lhs.lexeme, isMethod: false, receiverName: null);
  }

  static ({String? name, bool isMethod, String? receiverName})
      _findPropertyFuncTarget(List<_Tok> tokens, int colonIdx) {
    if (colonIdx <= 0) {
      return (name: null, isMethod: true, receiverName: null);
    }
    final keyTok = tokens[colonIdx - 1];
    if (keyTok.kind != _TokKind.ident) {
      return (name: null, isMethod: true, receiverName: null);
    }
    final recv = _findEnclosingObjectName(tokens, colonIdx - 1);
    return (name: keyTok.lexeme, isMethod: true, receiverName: recv);
  }

  static String? _findEnclosingObjectName(List<_Tok> tokens, int insideIdx) {
    var braceDepth = 0;
    for (var k = insideIdx - 1; k >= 0; k--) {
      final t = tokens[k];
      if (t.kind == _TokKind.rBrace) {
        braceDepth++;
      } else if (t.kind == _TokKind.lBrace) {
        if (braceDepth == 0) {
          if (k >= 2 &&
              tokens[k - 1].kind == _TokKind.assign &&
              tokens[k - 2].kind == _TokKind.ident) {
            return tokens[k - 2].lexeme;
          }
          return null;
        }
        braceDepth--;
      }
    }
    return null;
  }

  static ({int startTokIdx, int endTokIdx})? _findIifeCallSpan(
    List<_Tok> tokens,
    _FnDecl d,
  ) {
    if (d.isMethod) return null;
    final startIdx = d.declStartTokIdx;
    final endIdx = d.declEndTokIdx;
    if (startIdx <= 0 || tokens[startIdx - 1].kind != _TokKind.lParen) {
      return null;
    }
    // Pattern 1: `(function() { ... })(args)` or `((x) => expr)(args)`
    if (endIdx + 2 < tokens.length &&
        tokens[endIdx + 1].kind == _TokKind.rParen &&
        tokens[endIdx + 2].kind == _TokKind.lParen) {
      final callClose = _findMatchingTok(
        tokens,
        endIdx + 2,
        _TokKind.lParen,
        _TokKind.rParen,
      );
      if (callClose != -1) {
        return (startTokIdx: startIdx - 1, endTokIdx: callClose);
      }
    }
    // Pattern 2: `(function() { ... }(args))`
    if (endIdx + 2 < tokens.length &&
        tokens[endIdx + 1].kind == _TokKind.lParen) {
      final callClose = _findMatchingTok(
        tokens,
        endIdx + 1,
        _TokKind.lParen,
        _TokKind.rParen,
      );
      if (callClose != -1 &&
          callClose + 1 < tokens.length &&
          tokens[callClose + 1].kind == _TokKind.rParen) {
        return (startTokIdx: startIdx - 1, endTokIdx: callClose + 1);
      }
    }
    return null;
  }

  static _FnDecl? _findInnermostDecl(List<_FnDecl> decls, int offset) {
    _FnDecl? best;
    for (final d in decls) {
      if (offset > d.bodyStart && offset < d.bodyEnd) {
        if (best == null ||
            (d.bodyEnd - d.bodyStart) < (best.bodyEnd - best.bodyStart)) {
          best = d;
        }
      }
    }
    return best;
  }

  static Set<String> _collectJsoupConnVars(List<_Tok> tokens, String src) {
    final vars = <String>{};
    for (var i = 0; i + 4 < tokens.length; i++) {
      if (tokens[i].kind == _TokKind.ident &&
          tokens[i + 1].kind == _TokKind.assign &&
          tokens[i].lexeme.isNotEmpty) {
        final rhsIdx = i + 2;
        if (_matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
              'Jsoup',
              'connect',
            ]) ||
            _matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
              'org',
              'jsoup',
              'Jsoup',
              'connect',
            ]) ||
            _matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
              'Packages',
              'org',
              'jsoup',
              'Jsoup',
              'connect',
            ])) {
          vars.add(tokens[i].lexeme);
        }
      }
    }
    return vars;
  }

  static List<_BuiltinAsyncCall> _findBuiltinAsyncCalls(
    List<_Tok> tokens,
    String src,
    Set<String> jsoupConnVars,
  ) {
    final out = <_BuiltinAsyncCall>[];
    for (var i = 0; i < tokens.length; i++) {
      // 1. java.<asyncMethod>(...)
      if (i + 3 < tokens.length &&
          tokens[i].kind == _TokKind.ident &&
          tokens[i].lexeme == 'java' &&
          tokens[i + 1].kind == _TokKind.dot &&
          tokens[i + 2].kind == _TokKind.ident &&
          tokens[i + 3].kind == _TokKind.lParen) {
        final method = tokens[i + 2].lexeme;
        final closeParen = _findMatchingTok(
          tokens,
          i + 3,
          _TokKind.lParen,
          _TokKind.rParen,
        );
        if (closeParen == -1) continue;

        String? mappedMethod;
        switch (method) {
          case 'ajax':
            mappedMethod = '__asyncAjax';
          case 'ajaxAll':
            mappedMethod = '__asyncAjaxAll';
          case 'connect':
            mappedMethod = '__asyncConnect';
          case 'post':
            mappedMethod = '__asyncHttpPost';
          case 'head':
            mappedMethod = '__asyncHttpHead';
          case 'getStrResponse':
            mappedMethod = '__asyncHttpGetStrResponse';
          case 'get':
            if (_hasTopLevelCommaBetween(tokens, i + 3, closeParen)) {
              mappedMethod = '__asyncHttpGet';
            }
        }
        if (mappedMethod != null) {
          out.add(
            _BuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[closeParen].end,
              calleeStart: tokens[i + 2].start,
              calleeEnd: tokens[i + 2].end,
              replacementCallee: mappedMethod,
              alreadyAwaited: _isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      // 2. Thread.sleep / java.lang.Thread.sleep / Packages.java.lang.Thread.sleep
      int? sleepMethodTokIdx;
      if (_matchesQualifiedPrefix(tokens, i, const <String>[
        'Packages',
        'java',
        'lang',
        'Thread',
        'sleep',
      ])) {
        sleepMethodTokIdx = i + 8;
      } else if (_matchesQualifiedPrefix(tokens, i, const <String>[
        'java',
        'lang',
        'Thread',
        'sleep',
      ])) {
        sleepMethodTokIdx = i + 6;
      } else if (_matchesQualifiedPrefix(tokens, i, const <String>[
        'Thread',
        'sleep',
      ]) && (i == 0 || tokens[i - 1].kind != _TokKind.dot)) {
        sleepMethodTokIdx = i + 2;
      }
      if (sleepMethodTokIdx != null &&
          sleepMethodTokIdx + 1 < tokens.length &&
          tokens[sleepMethodTokIdx + 1].kind == _TokKind.lParen) {
        final closeParen = _findMatchingTok(
          tokens,
          sleepMethodTokIdx + 1,
          _TokKind.lParen,
          _TokKind.rParen,
        );
        if (closeParen != -1) {
          out.add(
            _BuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[closeParen].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: _isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      // 3. Jsoup.connect(...). ... .(get|post|execute)()
      int? connectParenTokIdx;
      if (_matchesQualifiedPrefix(tokens, i, const <String>[
        'Packages',
        'org',
        'jsoup',
        'Jsoup',
        'connect',
      ])) {
        connectParenTokIdx = i + 9;
      } else if (_matchesQualifiedPrefix(tokens, i, const <String>[
        'org',
        'jsoup',
        'Jsoup',
        'connect',
      ])) {
        connectParenTokIdx = i + 7;
      } else if (_matchesQualifiedPrefix(tokens, i, const <String>[
            'Jsoup',
            'connect',
          ]) &&
          (i == 0 || tokens[i - 1].kind != _TokKind.dot)) {
        connectParenTokIdx = i + 3;
      }
      if (connectParenTokIdx != null &&
          connectParenTokIdx < tokens.length &&
          tokens[connectParenTokIdx].kind == _TokKind.lParen) {
        final terminal = _walkJsoupConnectTerminal(tokens, connectParenTokIdx);
        if (terminal != null) {
          out.add(
            _BuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[terminal.closeParenTokIdx].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: _isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      // 4. `connVar.header(...).get()` / `connVar.execute()` / `connVar.get()` / `connVar.post()`
      if (i + 1 < tokens.length &&
          tokens[i].kind == _TokKind.ident &&
          jsoupConnVars.contains(tokens[i].lexeme) &&
          (i == 0 || tokens[i - 1].kind != _TokKind.dot) &&
          tokens[i + 1].kind == _TokKind.dot) {
        final terminal = _walkJsoupMethodChainTerminal(tokens, i + 1);
        if (terminal != null) {
          out.add(
            _BuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[terminal.closeParenTokIdx].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: _isPrecededByAwait(tokens, i),
            ),
          );
        }
      }
    }
    return out;
  }

  static ({int methodTokIdx, int closeParenTokIdx})? _walkJsoupConnectTerminal(
    List<_Tok> tokens,
    int connectOpenParenIdx,
  ) {
    final closeParen = _findMatchingTok(
      tokens,
      connectOpenParenIdx,
      _TokKind.lParen,
      _TokKind.rParen,
    );
    if (closeParen == -1) return null;
    return _walkJsoupMethodChainTerminal(tokens, closeParen + 1);
  }

  static ({int methodTokIdx, int closeParenTokIdx})?
      _walkJsoupMethodChainTerminal(
    List<_Tok> tokens,
    int startCursor,
  ) {
    var cursor = startCursor;
    while (cursor + 2 < tokens.length &&
        tokens[cursor].kind == _TokKind.dot &&
        tokens[cursor + 1].kind == _TokKind.ident &&
        tokens[cursor + 2].kind == _TokKind.lParen) {
      final methodTokIdx = cursor + 1;
      final methodName = tokens[methodTokIdx].lexeme;
      final methodClose = _findMatchingTok(
        tokens,
        cursor + 2,
        _TokKind.lParen,
        _TokKind.rParen,
      );
      if (methodClose == -1) return null;
      if ((methodName == 'get' ||
              methodName == 'post' ||
              methodName == 'execute') &&
          methodClose == cursor + 3) {
        return (methodTokIdx: methodTokIdx, closeParenTokIdx: methodClose);
      }
      cursor = methodClose + 1;
    }
    return null;
  }

  static List<_SimpleCallSite> _collectSimpleCallSites(
    List<_Tok> tokens,
    String src,
  ) {
    final calls = <_SimpleCallSite>[];
    for (var i = 0; i + 1 < tokens.length; i++) {
      final tok = tokens[i];
      if (tok.kind == _TokKind.ident &&
          tokens[i + 1].kind == _TokKind.lParen &&
          !const <String>{
            'if',
            'for',
            'while',
            'switch',
            'catch',
            'function',
            'with',
            'return',
            'throw',
            'constructor',
          }.contains(tok.lexeme)) {
        final closeParen = _findMatchingTok(
          tokens,
          i + 1,
          _TokKind.lParen,
          _TokKind.rParen,
        );
        if (closeParen == -1) continue;
        final isMemberCall = i > 0 && tokens[i - 1].kind == _TokKind.dot;
        final isDeclHeader = !isMemberCall &&
            ((i > 0 &&
                    tokens[i - 1].kind == _TokKind.ident &&
                    tokens[i - 1].lexeme == 'function') ||
                (closeParen + 1 < tokens.length &&
                    tokens[closeParen + 1].kind == _TokKind.lBrace));
        var startTokIdx = i;
        String? receiverName;
        if (isMemberCall) {
          startTokIdx = _findMemberChainStartTokIdx(tokens, i - 1);
          final recvTok = tokens[i - 2];
          if (recvTok.kind == _TokKind.ident) {
            receiverName = recvTok.lexeme;
          }
        }
        calls.add(
          _SimpleCallSite(
            name: tok.lexeme,
            isMemberCall: isMemberCall,
            receiverName: receiverName,
            start: tokens[startTokIdx].start,
            end: tokens[closeParen].end,
            alreadyAwaited: _isPrecededByAwait(tokens, startTokIdx),
            isDeclHeader: isDeclHeader,
          ),
        );
      }
    }
    return calls;
  }

  static int _findMemberChainStartTokIdx(List<_Tok> tokens, int dotIdx) {
    var k = dotIdx - 1;
    while (k >= 0) {
      final t = tokens[k];
      if (t.kind == _TokKind.rParen) {
        final match = _findMatchingTokBackward(
          tokens,
          k,
          _TokKind.lParen,
          _TokKind.rParen,
        );
        if (match <= 0) return match == -1 ? dotIdx + 1 : 0;
        k = match - 1;
        continue;
      }
      if (t.kind == _TokKind.rBracket) {
        final match = _findMatchingTokBackward(
          tokens,
          k,
          _TokKind.lBracket,
          _TokKind.rBracket,
        );
        if (match <= 0) return match == -1 ? dotIdx + 1 : 0;
        k = match - 1;
        continue;
      }
      if (t.kind == _TokKind.ident) {
        if (k > 0 && tokens[k - 1].kind == _TokKind.dot) {
          k -= 2;
          continue;
        }
        return k;
      }
      break;
    }
    return k + 1;
  }

  // ---------------------------------------------------------------------------
  // Top-level statement segmentation with ASI
  // ---------------------------------------------------------------------------

  static List<List<_Tok>> _segmentTopLevelStatements(
    List<_Tok> tokens,
    String src,
  ) {
    final statements = <List<_Tok>>[];
    var current = <_Tok>[];
    var parenDepth = 0;
    var bracketDepth = 0;
    var braceDepth = 0;

    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];

      // Check ASI before `tok` if at depth 0 and `current` already has tokens.
      if (current.isNotEmpty &&
          parenDepth == 0 &&
          bracketDepth == 0 &&
          braceDepth == 0 &&
          tok.lineBreakBefore &&
          tok.kind != _TokKind.semi &&
          _shouldInsertAsiBetween(current, tok)) {
        statements.add(current);
        current = <_Tok>[];
      }

      current.add(tok);

      switch (tok.kind) {
        case _TokKind.lParen:
          parenDepth++;
        case _TokKind.rParen:
          if (parenDepth > 0) parenDepth--;
        case _TokKind.lBracket:
          bracketDepth++;
        case _TokKind.rBracket:
          if (bracketDepth > 0) bracketDepth--;
        case _TokKind.lBrace:
          braceDepth++;
        case _TokKind.rBrace:
          if (braceDepth > 0) braceDepth--;
          if (parenDepth == 0 &&
              bracketDepth == 0 &&
              braceDepth == 0 &&
              _isBlockStatementStart(current, i, tokens)) {
            statements.add(current);
            current = <_Tok>[];
          }
        case _TokKind.semi:
          if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
            statements.add(current);
            current = <_Tok>[];
          }
        default:
          break;
      }
    }

    if (current.isNotEmpty) {
      statements.add(current);
    }
    return statements;
  }

  static bool _shouldInsertAsiBetween(List<_Tok> current, _Tok nextTok) {
    final prev = current.last;
    if (!prev.canEndStatement) return false;

    // `return \n expr`, `throw \n expr`, `break \n ...`, `continue \n ...`
    // always terminate on newline per ES spec restricted productions.
    if (prev.kind == _TokKind.ident &&
        const <String>{
          'return',
          'throw',
          'break',
          'continue',
        }.contains(prev.lexeme)) {
      return true;
    }

    // Continuation tokens on the new line prevent ASI.
    switch (nextTok.kind) {
      case _TokKind.dot:
      case _TokKind.comma:
      case _TokKind.colon:
      case _TokKind.question:
      case _TokKind.assign:
      case _TokKind.arrow:
      case _TokKind.rParen:
      case _TokKind.rBracket:
      case _TokKind.rBrace:
      case _TokKind.lParen:
      case _TokKind.lBracket:
        return false;
      case _TokKind.op:
        // Unary `+`/`-` can start a new statement? Careful: usually binary ops continue!
        return false;
      case _TokKind.ident:
        if (const <String>{
          'else',
          'catch',
          'finally',
          'in',
          'instanceof',
        }.contains(nextTok.lexeme)) {
          return false;
        }
        return true;
      default:
        return true;
    }
  }

  static bool _isBlockStatementStart(
    List<_Tok> stmt,
    int tokIdx,
    List<_Tok> allTokens,
  ) {
    if (stmt.isEmpty) return false;
    final first = stmt.first;
    final nextLexeme = (tokIdx + 1 < allTokens.length &&
            allTokens[tokIdx + 1].kind == _TokKind.ident)
        ? allTokens[tokIdx + 1].lexeme
        : null;

    if (first.kind == _TokKind.lBrace) return true;
    if (first.kind != _TokKind.ident) return false;

    switch (first.lexeme) {
      case 'if':
        return nextLexeme != 'else';
      case 'else':
        return true;
      case 'try':
        return nextLexeme != 'catch' && nextLexeme != 'finally';
      case 'catch':
        return nextLexeme != 'finally';
      case 'finally':
      case 'for':
      case 'while':
      case 'with':
      case 'switch':
      case 'function':
      case 'class':
        return true;
      case 'async':
        return stmt.length > 1 &&
            stmt[1].kind == _TokKind.ident &&
            stmt[1].lexeme == 'function';
      default:
        return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Low-level helpers
  // ---------------------------------------------------------------------------

  static bool _matchesQualifiedPrefix(
    List<_Tok> tokens,
    int startIdx,
    List<String> segments,
  ) {
    final needed = segments.length * 2 - 1;
    if (startIdx + needed > tokens.length) return false;
    for (var s = 0; s < segments.length; s++) {
      final t = tokens[startIdx + s * 2];
      if (t.kind != _TokKind.ident || t.lexeme != segments[s]) return false;
      if (s + 1 < segments.length &&
          tokens[startIdx + s * 2 + 1].kind != _TokKind.dot) {
        return false;
      }
    }
    return true;
  }

  static bool _isPrecededByAwait(List<_Tok> tokens, int idx) {
    if (idx > 0 &&
        tokens[idx - 1].kind == _TokKind.ident &&
        tokens[idx - 1].lexeme == 'await') {
      return true;
    }
    return false;
  }

  static bool _hasTopLevelCommaBetween(
    List<_Tok> tokens,
    int openParenIdx,
    int closeParenIdx,
  ) {
    var depth = 0;
    for (var i = openParenIdx + 1; i < closeParenIdx; i++) {
      switch (tokens[i].kind) {
        case _TokKind.lParen:
        case _TokKind.lBracket:
        case _TokKind.lBrace:
          depth++;
        case _TokKind.rParen:
        case _TokKind.rBracket:
        case _TokKind.rBrace:
          if (depth > 0) depth--;
        case _TokKind.comma:
          if (depth == 0) return true;
        default:
          break;
      }
    }
    return false;
  }

  static int _findMatchingTok(
    List<_Tok> tokens,
    int openIdx,
    _TokKind openKind,
    _TokKind closeKind,
  ) {
    var depth = 0;
    for (var i = openIdx; i < tokens.length; i++) {
      if (tokens[i].kind == openKind) {
        depth++;
      } else if (tokens[i].kind == closeKind) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static int _findMatchingTokBackward(
    List<_Tok> tokens,
    int closeIdx,
    _TokKind openKind,
    _TokKind closeKind,
  ) {
    var depth = 0;
    for (var i = closeIdx; i >= 0; i--) {
      if (tokens[i].kind == closeKind) {
        depth++;
      } else if (tokens[i].kind == openKind) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static int _findArrowExprEnd(List<_Tok> tokens, int exprStartIdx) {
    var p = 0;
    var b = 0;
    var c = 0;
    for (var i = exprStartIdx; i < tokens.length; i++) {
      final t = tokens[i];
      if (p == 0 && b == 0 && c == 0) {
        if (t.kind == _TokKind.semi ||
            t.kind == _TokKind.comma ||
            t.kind == _TokKind.rParen ||
            t.kind == _TokKind.rBracket ||
            t.kind == _TokKind.rBrace) {
          return i - 1;
        }
        if (i > exprStartIdx &&
            t.lineBreakBefore &&
            _shouldInsertAsiBetween(tokens.sublist(exprStartIdx, i), t)) {
          return i - 1;
        }
      }
      switch (t.kind) {
        case _TokKind.lParen:
          p++;
        case _TokKind.rParen:
          if (p > 0) p--;
        case _TokKind.lBracket:
          b++;
        case _TokKind.rBracket:
          if (b > 0) b--;
        case _TokKind.lBrace:
          c++;
        case _TokKind.rBrace:
          if (c > 0) c--;
        default:
          break;
      }
    }
    return tokens.length - 1;
  }

  static bool _isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x24;

  static bool _isIdentPart(int c) =>
      _isIdentStart(c) || (c >= 0x30 && c <= 0x39);

  static bool _isNumberPart(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66) ||
      c == 0x2E ||
      c == 0x78 ||
      c == 0x58 ||
      c == 0x5F;

  static bool _isRegexFlag(int c) => c >= 0x61 && c <= 0x7A;
}

enum _TokKind {
  ident,
  number,
  string,
  template,
  regex,
  lParen,
  rParen,
  lBracket,
  rBracket,
  lBrace,
  rBrace,
  semi,
  comma,
  dot,
  colon,
  question,
  assign,
  arrow,
  update,
  unary,
  op,
}

class _Tok {
  final _TokKind kind;
  final int start;
  final int end;
  final String lexeme;
  final bool lineBreakBefore;

  const _Tok({
    required this.kind,
    required this.start,
    required this.end,
    required this.lexeme,
    required this.lineBreakBefore,
  });

  bool get canEndStatement => switch (kind) {
    _TokKind.ident => !const <String>{
      'var',
      'let',
      'const',
      'new',
      'typeof',
      'void',
      'delete',
      'in',
      'of',
      'instanceof',
      'else',
      'do',
      'case',
      'await',
    }.contains(lexeme),
    _TokKind.number ||
    _TokKind.string ||
    _TokKind.template ||
    _TokKind.regex ||
    _TokKind.rParen ||
    _TokKind.rBracket ||
    _TokKind.rBrace ||
    _TokKind.update => true,
    _ => false,
  };
}

class _FnDecl {
  final int id;
  final String? name;
  final bool isMethod;
  final String? receiverName;
  final int bodyStart;
  final int bodyEnd;
  final int? asyncInsertPos;
  final bool alreadyAsync;
  final int headerTokIdx;
  final int declStartTokIdx;
  final int declEndTokIdx;

  const _FnDecl({
    required this.id,
    required this.name,
    this.isMethod = false,
    this.receiverName,
    required this.bodyStart,
    required this.bodyEnd,
    required this.asyncInsertPos,
    required this.alreadyAsync,
    required this.headerTokIdx,
    required this.declStartTokIdx,
    required this.declEndTokIdx,
  });
}

class _BuiltinAsyncCall {
  final int start;
  final int end;
  final int calleeStart;
  final int calleeEnd;
  final String replacementCallee;
  final bool alreadyAwaited;

  const _BuiltinAsyncCall({
    required this.start,
    required this.end,
    required this.calleeStart,
    required this.calleeEnd,
    required this.replacementCallee,
    required this.alreadyAwaited,
  });
}

class _SimpleCallSite {
  final String name;
  final bool isMemberCall;
  final String? receiverName;
  final int start;
  final int end;
  final bool alreadyAwaited;
  final bool isDeclHeader;

  const _SimpleCallSite({
    required this.name,
    this.isMemberCall = false,
    this.receiverName,
    required this.start,
    required this.end,
    required this.alreadyAwaited,
    required this.isDeclHeader,
  });
}

class _TextEdit {
  final int start;
  final int end;
  final String text;

  const _TextEdit(this.start, this.end, this.text);
}
