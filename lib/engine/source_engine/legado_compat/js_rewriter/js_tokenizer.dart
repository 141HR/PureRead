import 'js_rewriter_models.dart';

/// Tokenizes JavaScript while tracking strings, template literal `${...}`
/// nesting, regex literals, comments, and newline boundaries for ASI.
abstract final class JsTokenizer {
  static List<JsTok> tokenize(String src) {
    final tokens = <JsTok>[];
    var i = 0;
    var sawNewline = false;

    void emit(JsTokKind kind, int start, int end) {
      tokens.add(
        JsTok(
          kind: kind,
          start: start,
          end: end,
          lexeme: src.substring(start, end),
          lineBreakBefore: sawNewline,
        ),
      );
      sawNewline = false;
    }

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
          emit(JsTokKind.regex, i, regexEnd);
          i = regexEnd;
          continue;
        }
      }

      if (ch == 0x27 || ch == 0x22) {
        final end = _scanQuotedStringEnd(src, i, ch);
        emit(JsTokKind.string, i, end);
        i = end;
        continue;
      }

      if (ch == 0x60) {
        final seg = _scanTemplateChunk(src, i, isHead: true);
        emit(JsTokKind.template, i, seg.end);
        i = seg.end;
        if (seg.enteredExpr) {
          templateBraceDepthStack.add(braceDepth);
          braceDepth++;
          emit(JsTokKind.lBrace, i - 1, i);
        }
        continue;
      }

      if (ch == 0x7D) {
        braceDepth = braceDepth > 0 ? braceDepth - 1 : 0;
        if (templateBraceDepthStack.isNotEmpty &&
            templateBraceDepthStack.last == braceDepth) {
          templateBraceDepthStack.removeLast();
          emit(JsTokKind.rBrace, i, i + 1);
          final seg = _scanTemplateChunk(src, i + 1, isHead: false);
          emit(JsTokKind.template, i + 1, seg.end);
          i = seg.end;
          if (seg.enteredExpr) {
            templateBraceDepthStack.add(braceDepth);
            braceDepth++;
            emit(JsTokKind.lBrace, i - 1, i);
          }
          continue;
        }
        emit(JsTokKind.rBrace, i, i + 1);
        i++;
        continue;
      }

      if (ch == 0x7B) {
        braceDepth++;
        emit(JsTokKind.lBrace, i, i + 1);
        i++;
        continue;
      }

      if (_isIdentStart(ch)) {
        final start = i++;
        while (i < src.length && _isIdentPart(src.codeUnitAt(i))) {
          i++;
        }
        emit(JsTokKind.ident, start, i);
        continue;
      }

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
        emit(JsTokKind.number, start, i);
        continue;
      }

      switch (ch) {
        case 0x28:
          emit(JsTokKind.lParen, i, i + 1);
          i++;
        case 0x29:
          emit(JsTokKind.rParen, i, i + 1);
          i++;
        case 0x5B:
          emit(JsTokKind.lBracket, i, i + 1);
          i++;
        case 0x5D:
          emit(JsTokKind.rBracket, i, i + 1);
          i++;
        case 0x3B:
          emit(JsTokKind.semi, i, i + 1);
          i++;
        case 0x2C:
          emit(JsTokKind.comma, i, i + 1);
          i++;
        case 0x2E:
          if (i + 2 < src.length &&
              src.codeUnitAt(i + 1) == 0x2E &&
              src.codeUnitAt(i + 2) == 0x2E) {
            emit(JsTokKind.op, i, i + 3);
            i += 3;
          } else {
            emit(JsTokKind.dot, i, i + 1);
            i++;
          }
        case 0x3D:
          if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3E) {
            emit(JsTokKind.arrow, i, i + 2);
            i += 2;
          } else if (i + 2 < src.length &&
              src.codeUnitAt(i + 1) == 0x3D &&
              src.codeUnitAt(i + 2) == 0x3D) {
            emit(JsTokKind.op, i, i + 3);
            i += 3;
          } else if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3D) {
            emit(JsTokKind.op, i, i + 2);
            i += 2;
          } else {
            emit(JsTokKind.assign, i, i + 1);
            i++;
          }
        case 0x3A:
          emit(JsTokKind.colon, i, i + 1);
          i++;
        case 0x3F:
          if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x2E) {
            emit(JsTokKind.dot, i, i + 2);
            i += 2;
          } else if (i + 1 < src.length && src.codeUnitAt(i + 1) == 0x3F) {
            emit(JsTokKind.op, i, i + 2);
            i += 2;
          } else {
            emit(JsTokKind.question, i, i + 1);
            i++;
          }
        default:
          final start = i++;
          if (ch == 0x2B || ch == 0x2D) {
            if (i < src.length && src.codeUnitAt(i) == ch) {
              emit(JsTokKind.update, start, i + 1);
              i++;
              continue;
            }
            if (i < src.length && src.codeUnitAt(i) == 0x3D) {
              i++;
              emit(JsTokKind.assign, start, i);
              continue;
            }
            emit(JsTokKind.op, start, i);
            continue;
          }
          if ((ch == 0x26 && i < src.length && src.codeUnitAt(i) == 0x26) ||
              (ch == 0x7C && i < src.length && src.codeUnitAt(i) == 0x7C)) {
            i++;
            if (i < src.length && src.codeUnitAt(i) == 0x3D) {
              i++;
              emit(JsTokKind.assign, start, i);
            } else {
              emit(JsTokKind.op, start, i);
            }
            continue;
          }
          if (ch == 0x21 && i < src.length && src.codeUnitAt(i) == 0x3D) {
            i++;
            if (i < src.length && src.codeUnitAt(i) == 0x3D) i++;
            emit(JsTokKind.op, start, i);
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
              emit(JsTokKind.assign, start, i);
            } else {
              emit(JsTokKind.op, start, i);
            }
            continue;
          }
          emit(ch == 0x21 || ch == 0x7E ? JsTokKind.unary : JsTokKind.op, start, i);
      }
    }
    return tokens;
  }

  static bool _canPrecedeRegex(List<JsTok> tokens) {
    if (tokens.isEmpty) return true;
    final prev = tokens.last;
    switch (prev.kind) {
      case JsTokKind.lParen:
      case JsTokKind.lBracket:
      case JsTokKind.lBrace:
      case JsTokKind.comma:
      case JsTokKind.semi:
      case JsTokKind.colon:
      case JsTokKind.question:
      case JsTokKind.assign:
      case JsTokKind.arrow:
      case JsTokKind.op:
      case JsTokKind.unary:
        return true;
      case JsTokKind.ident:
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
      case JsTokKind.rParen:
        var depth = 0;
        for (var j = tokens.length - 1; j >= 0; j--) {
          if (tokens[j].kind == JsTokKind.rParen) {
            depth++;
          } else if (tokens[j].kind == JsTokKind.lParen) {
            depth--;
            if (depth == 0) {
              if (j > 0 && tokens[j - 1].kind == JsTokKind.ident) {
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
