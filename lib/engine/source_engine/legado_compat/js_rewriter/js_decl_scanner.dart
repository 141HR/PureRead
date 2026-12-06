import 'js_rewriter_models.dart';
import 'js_statement_rewriter.dart';

/// Discovers function declarations, arrow functions, ES6 methods, and IIFEs.
abstract final class JsDeclScanner {
  static List<JsFnDecl> collectFunctionDecls(List<JsTok> tokens, String src) {
    final decls = <JsFnDecl>[];
    var nextId = 1;

    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];

      if (tok.kind == JsTokKind.ident && tok.lexeme == 'function') {
        final isAlreadyAsync =
            i > 0 &&
            tokens[i - 1].kind == JsTokKind.ident &&
            tokens[i - 1].lexeme == 'async' &&
            !tokens[i].lineBreakBefore;
        final declStartTokIdx = isAlreadyAsync ? i - 1 : i;
        String? fnName;
        var isMethod = false;
        String? receiverName;
        final insertPos = tok.start;
        var parenIdx = i + 1;
        if (i + 1 < tokens.length && tokens[i + 1].kind == JsTokKind.ident) {
          fnName = tokens[i + 1].lexeme;
          parenIdx = i + 2;
        } else {
          final assignOrColonIdx = isAlreadyAsync ? i - 2 : i - 1;
          if (assignOrColonIdx >= 1 &&
              tokens[assignOrColonIdx].kind == JsTokKind.assign) {
            final assigned = _findAssignedFuncTarget(tokens, assignOrColonIdx);
            fnName = assigned.name;
            isMethod = assigned.isMethod;
            receiverName = assigned.receiverName;
          } else if (assignOrColonIdx >= 1 &&
              tokens[assignOrColonIdx].kind == JsTokKind.colon) {
            final prop = _findPropertyFuncTarget(tokens, assignOrColonIdx);
            fnName = prop.name;
            isMethod = prop.isMethod;
            receiverName = prop.receiverName;
          }
        }

        if (parenIdx < tokens.length &&
            tokens[parenIdx].kind == JsTokKind.lParen) {
          final closeParen = JsTokenHelpers.findMatchingTok(
            tokens,
            parenIdx,
            JsTokKind.lParen,
            JsTokKind.rParen,
          );
          if (closeParen != -1 &&
              closeParen + 1 < tokens.length &&
              tokens[closeParen + 1].kind == JsTokKind.lBrace) {
            final openBrace = closeParen + 1;
            final closeBrace = JsTokenHelpers.findMatchingTok(
              tokens,
              openBrace,
              JsTokKind.lBrace,
              JsTokKind.rBrace,
            );
            if (closeBrace != -1) {
              decls.add(
                JsFnDecl(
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

      if (tok.kind == JsTokKind.arrow && i > 0 && i + 1 < tokens.length) {
        var paramStartIdx = i - 1;
        if (tokens[i - 1].kind == JsTokKind.rParen) {
          paramStartIdx = JsTokenHelpers.findMatchingTokBackward(
            tokens,
            i - 1,
            JsTokKind.lParen,
            JsTokKind.rParen,
          );
          if (paramStartIdx == -1) continue;
        } else if (tokens[i - 1].kind != JsTokKind.ident) {
          continue;
        }

        final isAlreadyAsync =
            paramStartIdx > 0 &&
            tokens[paramStartIdx - 1].kind == JsTokKind.ident &&
            tokens[paramStartIdx - 1].lexeme == 'async' &&
            !tokens[paramStartIdx].lineBreakBefore;
        final declStartTokIdx = isAlreadyAsync
            ? paramStartIdx - 1
            : paramStartIdx;
        final insertPos = tokens[paramStartIdx].start;

        String? fnName;
        var isMethod = false;
        String? receiverName;
        final checkAssignIdx = isAlreadyAsync
            ? paramStartIdx - 2
            : paramStartIdx - 1;
        if (checkAssignIdx >= 1 &&
            tokens[checkAssignIdx].kind == JsTokKind.assign) {
          final assigned = _findAssignedFuncTarget(tokens, checkAssignIdx);
          fnName = assigned.name;
          isMethod = assigned.isMethod;
          receiverName = assigned.receiverName;
        } else if (checkAssignIdx >= 1 &&
            tokens[checkAssignIdx].kind == JsTokKind.colon) {
          final prop = _findPropertyFuncTarget(tokens, checkAssignIdx);
          fnName = prop.name;
          isMethod = prop.isMethod;
          receiverName = prop.receiverName;
        }

        final bodyTok = tokens[i + 1];
        if (bodyTok.kind == JsTokKind.lBrace) {
          final closeBrace = JsTokenHelpers.findMatchingTok(
            tokens,
            i + 1,
            JsTokKind.lBrace,
            JsTokKind.rBrace,
          );
          if (closeBrace != -1) {
            decls.add(
              JsFnDecl(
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
          final exprEnd = _findArrowExprEnd(tokens, i + 1);
          if (exprEnd >= i + 1) {
            decls.add(
              JsFnDecl(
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

      if (tok.kind == JsTokKind.ident &&
          i + 2 < tokens.length &&
          tokens[i + 1].kind == JsTokKind.lParen &&
          (i == 0 || tokens[i - 1].kind != JsTokKind.dot) &&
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
            tokens[i - 1].kind == JsTokKind.ident &&
            (tokens[i - 1].lexeme == 'get' || tokens[i - 1].lexeme == 'set');
        final prevIsAfterFunction =
            i > 0 &&
            tokens[i - 1].kind == JsTokKind.ident &&
            tokens[i - 1].lexeme == 'function';
        if (!prevIsGetterSetter && !prevIsAfterFunction) {
          final isAlreadyAsync =
              i > 0 &&
              tokens[i - 1].kind == JsTokKind.ident &&
              tokens[i - 1].lexeme == 'async' &&
              !tok.lineBreakBefore;
          final prefixTokIdx = isAlreadyAsync ? i - 1 : i;
          final validPrefix =
              prefixTokIdx == 0 ||
              const <JsTokKind>{
                JsTokKind.lBrace,
                JsTokKind.comma,
                JsTokKind.semi,
                JsTokKind.rBrace,
              }.contains(tokens[prefixTokIdx - 1].kind) ||
              (tokens[prefixTokIdx - 1].kind == JsTokKind.ident &&
                  tokens[prefixTokIdx - 1].lexeme == 'static');
          if (validPrefix) {
            final closeParen = JsTokenHelpers.findMatchingTok(
              tokens,
              i + 1,
              JsTokKind.lParen,
              JsTokKind.rParen,
            );
            if (closeParen != -1 &&
                closeParen + 1 < tokens.length &&
                tokens[closeParen + 1].kind == JsTokKind.lBrace) {
              final openBrace = closeParen + 1;
              final closeBrace = JsTokenHelpers.findMatchingTok(
                tokens,
                openBrace,
                JsTokKind.lBrace,
                JsTokKind.rBrace,
              );
              if (closeBrace != -1) {
                decls.add(
                  JsFnDecl(
                    id: nextId++,
                    name: tok.lexeme,
                    isMethod: true,
                    receiverName: _findEnclosingObjectName(
                      tokens,
                      prefixTokIdx,
                    ),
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
  _findAssignedFuncTarget(List<JsTok> tokens, int assignIdx) {
    if (assignIdx <= 0) {
      return (name: null, isMethod: false, receiverName: null);
    }
    final lhs = tokens[assignIdx - 1];
    if (lhs.kind != JsTokKind.ident) {
      return (name: null, isMethod: false, receiverName: null);
    }
    if (assignIdx >= 3 && tokens[assignIdx - 2].kind == JsTokKind.dot) {
      final recvTok = tokens[assignIdx - 3];
      final recv = recvTok.kind == JsTokKind.ident ? recvTok.lexeme : null;
      return (name: lhs.lexeme, isMethod: true, receiverName: recv);
    }
    return (name: lhs.lexeme, isMethod: false, receiverName: null);
  }

  static ({String? name, bool isMethod, String? receiverName})
  _findPropertyFuncTarget(List<JsTok> tokens, int colonIdx) {
    if (colonIdx <= 0) {
      return (name: null, isMethod: true, receiverName: null);
    }
    final keyTok = tokens[colonIdx - 1];
    if (keyTok.kind != JsTokKind.ident) {
      return (name: null, isMethod: true, receiverName: null);
    }
    final recv = _findEnclosingObjectName(tokens, colonIdx - 1);
    return (name: keyTok.lexeme, isMethod: true, receiverName: recv);
  }

  static String? _findEnclosingObjectName(List<JsTok> tokens, int insideIdx) {
    var braceDepth = 0;
    for (var k = insideIdx - 1; k >= 0; k--) {
      final t = tokens[k];
      if (t.kind == JsTokKind.rBrace) {
        braceDepth++;
      } else if (t.kind == JsTokKind.lBrace) {
        if (braceDepth == 0) {
          if (k >= 2 &&
              tokens[k - 1].kind == JsTokKind.assign &&
              tokens[k - 2].kind == JsTokKind.ident) {
            return tokens[k - 2].lexeme;
          }
          return null;
        }
        braceDepth--;
      }
    }
    return null;
  }

  static ({int startTokIdx, int endTokIdx})? findIifeCallSpan(
    List<JsTok> tokens,
    JsFnDecl d,
  ) {
    if (d.isMethod) return null;
    final startIdx = d.declStartTokIdx;
    final endIdx = d.declEndTokIdx;
    if (startIdx <= 0 || tokens[startIdx - 1].kind != JsTokKind.lParen) {
      return null;
    }
    if (endIdx + 2 < tokens.length &&
        tokens[endIdx + 1].kind == JsTokKind.rParen &&
        tokens[endIdx + 2].kind == JsTokKind.lParen) {
      final callClose = JsTokenHelpers.findMatchingTok(
        tokens,
        endIdx + 2,
        JsTokKind.lParen,
        JsTokKind.rParen,
      );
      if (callClose != -1) {
        return (startTokIdx: startIdx - 1, endTokIdx: callClose);
      }
    }
    if (endIdx + 2 < tokens.length &&
        tokens[endIdx + 1].kind == JsTokKind.lParen) {
      final callClose = JsTokenHelpers.findMatchingTok(
        tokens,
        endIdx + 1,
        JsTokKind.lParen,
        JsTokKind.rParen,
      );
      if (callClose != -1 &&
          callClose + 1 < tokens.length &&
          tokens[callClose + 1].kind == JsTokKind.rParen) {
        return (startTokIdx: startIdx - 1, endTokIdx: callClose + 1);
      }
    }
    return null;
  }

  static JsFnDecl? findInnermostDecl(List<JsFnDecl> decls, int offset) {
    JsFnDecl? best;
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

  static int _findArrowExprEnd(List<JsTok> tokens, int exprStartIdx) {
    var p = 0;
    var b = 0;
    var c = 0;
    for (var i = exprStartIdx; i < tokens.length; i++) {
      final t = tokens[i];
      if (p == 0 && b == 0 && c == 0) {
        if (t.kind == JsTokKind.semi ||
            t.kind == JsTokKind.comma ||
            t.kind == JsTokKind.rParen ||
            t.kind == JsTokKind.rBracket ||
            t.kind == JsTokKind.rBrace) {
          return i - 1;
        }
        if (i > exprStartIdx &&
            t.lineBreakBefore &&
            JsStatementRewriter.shouldInsertAsiBetween(
              tokens.sublist(exprStartIdx, i),
              t,
            )) {
          return i - 1;
        }
      }
      switch (t.kind) {
        case JsTokKind.lParen:
          p++;
        case JsTokKind.rParen:
          if (p > 0) p--;
        case JsTokKind.lBracket:
          b++;
        case JsTokKind.rBracket:
          if (b > 0) b--;
        case JsTokKind.lBrace:
          c++;
        case JsTokKind.rBrace:
          if (c > 0) c--;
        default:
          break;
      }
    }
    return tokens.length - 1;
  }
}
