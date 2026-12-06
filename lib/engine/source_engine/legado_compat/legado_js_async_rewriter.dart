import 'js_rewriter/js_async_call_scanner.dart';
import 'js_rewriter/js_decl_scanner.dart';
import 'js_rewriter/js_rewriter_models.dart';
import 'js_rewriter/js_statement_rewriter.dart';
import 'js_rewriter/js_tokenizer.dart';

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

  static const Set<String> _ambiguousBuiltinMethods = <String>{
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

  static ({String jsLib, String body, bool isAsync}) rewrite({
    required String body,
    String? jsLib,
  }) {
    final trimmedLib = jsLib?.trim() ?? '';
    final libPrefix = trimmedLib.isEmpty ? '' : '$trimmedLib\n';
    final combined = '$libPrefix$body';
    final libOffset = libPrefix.length;

    final tokens = JsTokenizer.tokenize(combined);
    if (tokens.isEmpty) {
      return (jsLib: trimmedLib, body: body, isAsync: false);
    }

    final decls = JsDeclScanner.collectFunctionDecls(tokens, combined);
    final asyncStandaloneFnNames = <String>{};
    final asyncMethodDecls = <JsFnDecl>[];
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
      if (JsDeclScanner.findIifeCallSpan(tokens, d) != null) {
        asyncDeclIds.add(d.id);
      }
    }

    final jsoupConnVars = JsAsyncCallScanner.collectJsoupConnVars(
      tokens,
      combined,
    );
    final directBuiltinEdits = JsAsyncCallScanner.findBuiltinAsyncCalls(
      tokens,
      combined,
      jsoupConnVars,
    );

    var bodyHasAsync = false;
    void markDeclAsync(JsFnDecl owner) {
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
      final owner = JsDeclScanner.findInnermostDecl(decls, edit.start);
      if (owner != null) {
        markDeclAsync(owner);
        if (edit.start >= libOffset && owner.id == -1) {
          bodyHasAsync = true;
        }
      } else if (edit.start >= libOffset) {
        bodyHasAsync = true;
      }
    }

    final allCallSites = JsAsyncCallScanner.collectSimpleCallSites(
      tokens,
      combined,
    );
    final iifeSites =
        <({int declId, int start, int end, bool alreadyAwaited})>[];
    for (final d in decls) {
      final span = JsDeclScanner.findIifeCallSpan(tokens, d);
      if (span != null) {
        iifeSites.add((
          declId: d.id,
          start: tokens[span.startTokIdx].start,
          end: tokens[span.endTokIdx].end,
          alreadyAwaited: JsTokenHelpers.isPrecededByAwait(
            tokens,
            span.startTokIdx,
          ),
        ));
      }
    }

    bool matchesAsyncCall(JsSimpleCallSite call) {
      if (!call.isMemberCall) {
        return asyncStandaloneFnNames.contains(call.name);
      }
      if (!asyncMethodNames.contains(call.name)) return false;
      if (!_ambiguousBuiltinMethods.contains(call.name)) {
        return true;
      }
      if (call.receiverName == null) return false;
      for (final d in asyncMethodDecls) {
        if (d.name == call.name &&
            (d.receiverName == call.receiverName ||
                call.receiverName == 'this')) {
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
        final owner = JsDeclScanner.findInnermostDecl(decls, call.start);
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
        final owner = JsDeclScanner.findInnermostDecl(decls, iife.start);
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

    if (!bodyHasAsync) {
      for (final call in allCallSites) {
        if (call.start >= libOffset &&
            !call.isDeclHeader &&
            matchesAsyncCall(call) &&
            JsDeclScanner.findInnermostDecl(decls, call.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }
    if (!bodyHasAsync) {
      for (final iife in iifeSites) {
        if (iife.start >= libOffset &&
            asyncDeclIds.contains(iife.declId) &&
            JsDeclScanner.findInnermostDecl(decls, iife.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }
    if (!bodyHasAsync) {
      for (final tok in tokens) {
        if (tok.start >= libOffset &&
            tok.kind == JsTokKind.ident &&
            tok.lexeme == 'await' &&
            JsDeclScanner.findInnermostDecl(decls, tok.start) == null) {
          bodyHasAsync = true;
          break;
        }
      }
    }

    if (asyncDeclIds.isEmpty && !bodyHasAsync) {
      return (jsLib: trimmedLib, body: body, isAsync: false);
    }

    final edits = <JsTextEdit>[];
    for (final d in decls) {
      if (asyncDeclIds.contains(d.id) &&
          !d.alreadyAsync &&
          d.asyncInsertPos != null) {
        edits.add(JsTextEdit(d.asyncInsertPos!, d.asyncInsertPos!, 'async '));
      }
    }
    for (final b in directBuiltinEdits) {
      if (b.alreadyAwaited) {
        if (b.calleeEnd > b.calleeStart) {
          edits.add(JsTextEdit(b.calleeStart, b.calleeEnd, b.replacementCallee));
        }
      } else {
        edits.add(JsTextEdit(b.start, b.start, '(await '));
        if (b.calleeEnd > b.calleeStart) {
          edits.add(JsTextEdit(b.calleeStart, b.calleeEnd, b.replacementCallee));
        }
        edits.add(JsTextEdit(b.end, b.end, ')'));
      }
    }
    for (final call in allCallSites) {
      if (call.alreadyAwaited || call.isDeclHeader || !matchesAsyncCall(call)) {
        continue;
      }
      edits.add(JsTextEdit(call.start, call.start, '(await '));
      edits.add(JsTextEdit(call.end, call.end, ')'));
    }
    for (final iife in iifeSites) {
      if (iife.alreadyAwaited || !asyncDeclIds.contains(iife.declId)) {
        continue;
      }
      edits.add(JsTextEdit(iife.start, iife.start, '(await '));
      edits.add(JsTextEdit(iife.end, iife.end, ')'));
    }

    final libEdits = <JsTextEdit>[];
    final bodyEdits = <JsTextEdit>[];
    for (final e in edits) {
      if (e.start < libOffset) {
        libEdits.add(e);
      } else {
        bodyEdits.add(
          JsTextEdit(e.start - libOffset, e.end - libOffset, e.text),
        );
      }
    }

    final rewrittenLib = trimmedLib.isEmpty
        ? ''
        : JsTokenHelpers.applyTextEdits(libPrefix, libEdits).trimRight();
    final rewrittenBody = JsTokenHelpers.applyTextEdits(body, bodyEdits);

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
  static String injectTrailingReturn(String code) =>
      JsStatementRewriter.injectTrailingReturn(code);
}
