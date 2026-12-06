import 'js_rewriter_models.dart';

/// Scans built-in async host calls (`java.ajax`, `Jsoup.connect`, `Thread.sleep`)
/// and general call sites for transitive `async`/`await` propagation.
abstract final class JsAsyncCallScanner {
  static Set<String> collectJsoupConnVars(List<JsTok> tokens, String src) {
    final vars = <String>{};
    for (var i = 0; i + 4 < tokens.length; i++) {
      if (tokens[i].kind == JsTokKind.ident &&
          tokens[i + 1].kind == JsTokKind.assign &&
          tokens[i].lexeme.isNotEmpty) {
        final rhsIdx = i + 2;
        if (JsTokenHelpers.matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
              'Jsoup',
              'connect',
            ]) ||
            JsTokenHelpers.matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
              'org',
              'jsoup',
              'Jsoup',
              'connect',
            ]) ||
            JsTokenHelpers.matchesQualifiedPrefix(tokens, rhsIdx, const <String>[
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

  static List<JsBuiltinAsyncCall> findBuiltinAsyncCalls(
    List<JsTok> tokens,
    String src,
    Set<String> jsoupConnVars,
  ) {
    final out = <JsBuiltinAsyncCall>[];
    for (var i = 0; i < tokens.length; i++) {
      if (i + 3 < tokens.length &&
          tokens[i].kind == JsTokKind.ident &&
          tokens[i].lexeme == 'java' &&
          tokens[i + 1].kind == JsTokKind.dot &&
          tokens[i + 2].kind == JsTokKind.ident &&
          tokens[i + 3].kind == JsTokKind.lParen) {
        final method = tokens[i + 2].lexeme;
        final closeParen = JsTokenHelpers.findMatchingTok(
          tokens,
          i + 3,
          JsTokKind.lParen,
          JsTokKind.rParen,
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
            if (JsTokenHelpers.hasTopLevelCommaBetween(
              tokens,
              i + 3,
              closeParen,
            )) {
              mappedMethod = '__asyncHttpGet';
            }
        }
        if (mappedMethod != null) {
          out.add(
            JsBuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[closeParen].end,
              calleeStart: tokens[i + 2].start,
              calleeEnd: tokens[i + 2].end,
              replacementCallee: mappedMethod,
              alreadyAwaited: JsTokenHelpers.isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      int? sleepMethodTokIdx;
      if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
        'Packages',
        'java',
        'lang',
        'Thread',
        'sleep',
      ])) {
        sleepMethodTokIdx = i + 8;
      } else if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
        'java',
        'lang',
        'Thread',
        'sleep',
      ])) {
        sleepMethodTokIdx = i + 6;
      } else if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
            'Thread',
            'sleep',
          ]) &&
          (i == 0 || tokens[i - 1].kind != JsTokKind.dot)) {
        sleepMethodTokIdx = i + 2;
      }
      if (sleepMethodTokIdx != null &&
          sleepMethodTokIdx + 1 < tokens.length &&
          tokens[sleepMethodTokIdx + 1].kind == JsTokKind.lParen) {
        final closeParen = JsTokenHelpers.findMatchingTok(
          tokens,
          sleepMethodTokIdx + 1,
          JsTokKind.lParen,
          JsTokKind.rParen,
        );
        if (closeParen != -1) {
          out.add(
            JsBuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[closeParen].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: JsTokenHelpers.isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      int? connectParenTokIdx;
      if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
        'Packages',
        'org',
        'jsoup',
        'Jsoup',
        'connect',
      ])) {
        connectParenTokIdx = i + 9;
      } else if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
        'org',
        'jsoup',
        'Jsoup',
        'connect',
      ])) {
        connectParenTokIdx = i + 7;
      } else if (JsTokenHelpers.matchesQualifiedPrefix(tokens, i, const <String>[
            'Jsoup',
            'connect',
          ]) &&
          (i == 0 || tokens[i - 1].kind != JsTokKind.dot)) {
        connectParenTokIdx = i + 3;
      }
      if (connectParenTokIdx != null &&
          connectParenTokIdx < tokens.length &&
          tokens[connectParenTokIdx].kind == JsTokKind.lParen) {
        final terminal = _walkJsoupConnectTerminal(tokens, connectParenTokIdx);
        if (terminal != null) {
          out.add(
            JsBuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[terminal.closeParenTokIdx].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: JsTokenHelpers.isPrecededByAwait(tokens, i),
            ),
          );
          continue;
        }
      }

      if (i + 1 < tokens.length &&
          tokens[i].kind == JsTokKind.ident &&
          jsoupConnVars.contains(tokens[i].lexeme) &&
          (i == 0 || tokens[i - 1].kind != JsTokKind.dot) &&
          tokens[i + 1].kind == JsTokKind.dot) {
        final terminal = _walkJsoupMethodChainTerminal(tokens, i + 1);
        if (terminal != null) {
          out.add(
            JsBuiltinAsyncCall(
              start: tokens[i].start,
              end: tokens[terminal.closeParenTokIdx].end,
              calleeStart: 0,
              calleeEnd: 0,
              replacementCallee: '',
              alreadyAwaited: JsTokenHelpers.isPrecededByAwait(tokens, i),
            ),
          );
        }
      }
    }
    return out;
  }

  static ({int methodTokIdx, int closeParenTokIdx})? _walkJsoupConnectTerminal(
    List<JsTok> tokens,
    int connectOpenParenIdx,
  ) {
    final closeParen = JsTokenHelpers.findMatchingTok(
      tokens,
      connectOpenParenIdx,
      JsTokKind.lParen,
      JsTokKind.rParen,
    );
    if (closeParen == -1) return null;
    return _walkJsoupMethodChainTerminal(tokens, closeParen + 1);
  }

  static ({int methodTokIdx, int closeParenTokIdx})?
  _walkJsoupMethodChainTerminal(List<JsTok> tokens, int startCursor) {
    var cursor = startCursor;
    while (cursor + 2 < tokens.length &&
        tokens[cursor].kind == JsTokKind.dot &&
        tokens[cursor + 1].kind == JsTokKind.ident &&
        tokens[cursor + 2].kind == JsTokKind.lParen) {
      final methodTokIdx = cursor + 1;
      final methodName = tokens[methodTokIdx].lexeme;
      final methodClose = JsTokenHelpers.findMatchingTok(
        tokens,
        cursor + 2,
        JsTokKind.lParen,
        JsTokKind.rParen,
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

  static List<JsSimpleCallSite> collectSimpleCallSites(
    List<JsTok> tokens,
    String src,
  ) {
    final calls = <JsSimpleCallSite>[];
    for (var i = 0; i + 1 < tokens.length; i++) {
      final tok = tokens[i];
      if (tok.kind == JsTokKind.ident &&
          tokens[i + 1].kind == JsTokKind.lParen &&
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
        final closeParen = JsTokenHelpers.findMatchingTok(
          tokens,
          i + 1,
          JsTokKind.lParen,
          JsTokKind.rParen,
        );
        if (closeParen == -1) continue;
        final isMemberCall = i > 0 && tokens[i - 1].kind == JsTokKind.dot;
        final isDeclHeader =
            !isMemberCall &&
            ((i > 0 &&
                    tokens[i - 1].kind == JsTokKind.ident &&
                    tokens[i - 1].lexeme == 'function') ||
                (closeParen + 1 < tokens.length &&
                    tokens[closeParen + 1].kind == JsTokKind.lBrace));
        var startTokIdx = i;
        String? receiverName;
        if (isMemberCall) {
          startTokIdx = _findMemberChainStartTokIdx(tokens, i - 1);
          final recvTok = tokens[i - 2];
          if (recvTok.kind == JsTokKind.ident) {
            receiverName = recvTok.lexeme;
          }
        }
        calls.add(
          JsSimpleCallSite(
            name: tok.lexeme,
            isMemberCall: isMemberCall,
            receiverName: receiverName,
            start: tokens[startTokIdx].start,
            end: tokens[closeParen].end,
            alreadyAwaited: JsTokenHelpers.isPrecededByAwait(tokens, startTokIdx),
            isDeclHeader: isDeclHeader,
          ),
        );
      }
    }
    return calls;
  }

  static int _findMemberChainStartTokIdx(List<JsTok> tokens, int dotIdx) {
    var k = dotIdx - 1;
    while (k >= 0) {
      final t = tokens[k];
      if (t.kind == JsTokKind.rParen) {
        final match = JsTokenHelpers.findMatchingTokBackward(
          tokens,
          k,
          JsTokKind.lParen,
          JsTokKind.rParen,
        );
        if (match <= 0) return match == -1 ? dotIdx + 1 : 0;
        k = match - 1;
        continue;
      }
      if (t.kind == JsTokKind.rBracket) {
        final match = JsTokenHelpers.findMatchingTokBackward(
          tokens,
          k,
          JsTokKind.lBracket,
          JsTokKind.rBracket,
        );
        if (match <= 0) return match == -1 ? dotIdx + 1 : 0;
        k = match - 1;
        continue;
      }
      if (t.kind == JsTokKind.ident) {
        if (k > 0 && tokens[k - 1].kind == JsTokKind.dot) {
          k -= 2;
          continue;
        }
        return k;
      }
      break;
    }
    return k + 1;
  }
}
