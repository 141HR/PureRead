/// Token kinds emitted by [JsTokenizer].
enum JsTokKind {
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

/// Lexical token with character offsets and leading-newline ASI flag.
class JsTok {
  final JsTokKind kind;
  final int start;
  final int end;
  final String lexeme;
  final bool lineBreakBefore;

  const JsTok({
    required this.kind,
    required this.start,
    required this.end,
    required this.lexeme,
    required this.lineBreakBefore,
  });

  bool get canEndStatement => switch (kind) {
    JsTokKind.ident => !const <String>{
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
    JsTokKind.number ||
    JsTokKind.string ||
    JsTokKind.template ||
    JsTokKind.regex ||
    JsTokKind.rParen ||
    JsTokKind.rBracket ||
    JsTokKind.rBrace ||
    JsTokKind.update => true,
    _ => false,
  };
}

/// Function, arrow, or object/class method declaration span.
class JsFnDecl {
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

  const JsFnDecl({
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

/// Direct asynchronous host bridge call site (`java.ajax`, `Jsoup.connect`,
/// `Thread.sleep`, etc.).
class JsBuiltinAsyncCall {
  final int start;
  final int end;
  final int calleeStart;
  final int calleeEnd;
  final String replacementCallee;
  final bool alreadyAwaited;

  const JsBuiltinAsyncCall({
    required this.start,
    required this.end,
    required this.calleeStart,
    required this.calleeEnd,
    required this.replacementCallee,
    required this.alreadyAwaited,
  });
}

/// Call expression site used for transitive `async` / `await` propagation.
class JsSimpleCallSite {
  final String name;
  final bool isMemberCall;
  final String? receiverName;
  final int start;
  final int end;
  final bool alreadyAwaited;
  final bool isDeclHeader;

  const JsSimpleCallSite({
    required this.name,
    this.isMemberCall = false,
    this.receiverName,
    required this.start,
    required this.end,
    required this.alreadyAwaited,
    required this.isDeclHeader,
  });
}

/// Source range replacement edit applied in reverse offset order.
class JsTextEdit {
  final int start;
  final int end;
  final String text;

  const JsTextEdit(this.start, this.end, this.text);
}

/// Shared token-stream matching and reverse-offset edit application helpers.
abstract final class JsTokenHelpers {
  static bool matchesQualifiedPrefix(
    List<JsTok> tokens,
    int startIdx,
    List<String> segments,
  ) {
    final needed = segments.length * 2 - 1;
    if (startIdx + needed > tokens.length) return false;
    for (var s = 0; s < segments.length; s++) {
      final t = tokens[startIdx + s * 2];
      if (t.kind != JsTokKind.ident || t.lexeme != segments[s]) return false;
      if (s + 1 < segments.length &&
          tokens[startIdx + s * 2 + 1].kind != JsTokKind.dot) {
        return false;
      }
    }
    return true;
  }

  static bool isPrecededByAwait(List<JsTok> tokens, int idx) {
    return idx > 0 &&
        tokens[idx - 1].kind == JsTokKind.ident &&
        tokens[idx - 1].lexeme == 'await';
  }

  static bool hasTopLevelCommaBetween(
    List<JsTok> tokens,
    int openParenIdx,
    int closeParenIdx,
  ) {
    var depth = 0;
    for (var i = openParenIdx + 1; i < closeParenIdx; i++) {
      switch (tokens[i].kind) {
        case JsTokKind.lParen:
        case JsTokKind.lBracket:
        case JsTokKind.lBrace:
          depth++;
        case JsTokKind.rParen:
        case JsTokKind.rBracket:
        case JsTokKind.rBrace:
          if (depth > 0) depth--;
        case JsTokKind.comma:
          if (depth == 0) return true;
        default:
          break;
      }
    }
    return false;
  }

  static int findMatchingTok(
    List<JsTok> tokens,
    int openIdx,
    JsTokKind openKind,
    JsTokKind closeKind,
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

  static int findMatchingTokBackward(
    List<JsTok> tokens,
    int closeIdx,
    JsTokKind openKind,
    JsTokKind closeKind,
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

  static String applyTextEdits(String source, List<JsTextEdit> edits) {
    if (edits.isEmpty) return source;
    final sorted = List<JsTextEdit>.of(edits)
      ..sort((a, b) {
        final cmp = b.start.compareTo(a.start);
        if (cmp != 0) return cmp;
        return b.end.compareTo(a.end);
      });

    var out = source;
    for (final e in sorted) {
      out = out.replaceRange(e.start, e.end, e.text);
    }
    return out;
  }
}
