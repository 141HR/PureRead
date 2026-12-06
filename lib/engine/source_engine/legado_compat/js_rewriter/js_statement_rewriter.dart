import 'js_rewriter_models.dart';
import 'js_tokenizer.dart';

/// ASI-aware top-level statement segmentation and trailing `return (...)`
/// injection for async-wrapped QuickJS scripts.
abstract final class JsStatementRewriter {
  static String injectTrailingReturn(String code) {
    final trimmed = code.trimRight();
    if (trimmed.isEmpty) return trimmed;

    final tokens = JsTokenizer.tokenize(trimmed);
    if (tokens.isEmpty) return trimmed;

    final statements = segmentTopLevelStatements(tokens, trimmed);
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

  static bool _trimTrailingSemicolon(JsTok lastTok, List<JsTok> stmt) {
    return stmt.length >= 2 && lastTok.kind == JsTokKind.semi;
  }

  static bool _isReturnableStatement(List<JsTok> stmt, String src) {
    final first = stmt.first;
    final last = stmt.last;
    final effectiveLast = stmt.length >= 2 && last.kind == JsTokKind.semi
        ? stmt[stmt.length - 2]
        : last;
    if (stmt.length == 1 && first.kind == JsTokKind.semi) return false;

    if (first.kind == JsTokKind.ident) {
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
          stmt[1].kind == JsTokKind.ident &&
          stmt[1].lexeme == 'function') {
        return false;
      }
    }

    if (first.kind == JsTokKind.lBrace &&
        effectiveLast.kind == JsTokKind.rBrace) {
      return false;
    }

    return src.substring(first.start, effectiveLast.end).trim().isNotEmpty;
  }

  static List<List<JsTok>> segmentTopLevelStatements(
    List<JsTok> tokens,
    String src,
  ) {
    final statements = <List<JsTok>>[];
    var current = <JsTok>[];
    var parenDepth = 0;
    var bracketDepth = 0;
    var braceDepth = 0;

    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];

      if (current.isNotEmpty &&
          parenDepth == 0 &&
          bracketDepth == 0 &&
          braceDepth == 0 &&
          tok.lineBreakBefore &&
          tok.kind != JsTokKind.semi &&
          shouldInsertAsiBetween(current, tok)) {
        statements.add(current);
        current = <JsTok>[];
      }

      current.add(tok);

      switch (tok.kind) {
        case JsTokKind.lParen:
          parenDepth++;
        case JsTokKind.rParen:
          if (parenDepth > 0) parenDepth--;
        case JsTokKind.lBracket:
          bracketDepth++;
        case JsTokKind.rBracket:
          if (bracketDepth > 0) bracketDepth--;
        case JsTokKind.lBrace:
          braceDepth++;
        case JsTokKind.rBrace:
          if (braceDepth > 0) braceDepth--;
          if (parenDepth == 0 &&
              bracketDepth == 0 &&
              braceDepth == 0 &&
              _isBlockStatementStart(current, i, tokens)) {
            statements.add(current);
            current = <JsTok>[];
          }
        case JsTokKind.semi:
          if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
            statements.add(current);
            current = <JsTok>[];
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

  static bool shouldInsertAsiBetween(List<JsTok> current, JsTok nextTok) {
    final prev = current.last;
    if (!prev.canEndStatement) return false;

    if (prev.kind == JsTokKind.ident &&
        const <String>{
          'return',
          'throw',
          'break',
          'continue',
        }.contains(prev.lexeme)) {
      return true;
    }

    switch (nextTok.kind) {
      case JsTokKind.dot:
      case JsTokKind.comma:
      case JsTokKind.colon:
      case JsTokKind.question:
      case JsTokKind.assign:
      case JsTokKind.arrow:
      case JsTokKind.rParen:
      case JsTokKind.rBracket:
      case JsTokKind.rBrace:
      case JsTokKind.lParen:
      case JsTokKind.lBracket:
      case JsTokKind.op:
        return false;
      case JsTokKind.ident:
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
    List<JsTok> stmt,
    int tokIdx,
    List<JsTok> allTokens,
  ) {
    if (stmt.isEmpty) return false;
    final first = stmt.first;
    final nextLexeme =
        (tokIdx + 1 < allTokens.length &&
            allTokens[tokIdx + 1].kind == JsTokKind.ident)
        ? allTokens[tokIdx + 1].lexeme
        : null;

    if (first.kind == JsTokKind.lBrace) return true;
    if (first.kind != JsTokKind.ident) return false;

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
            stmt[1].kind == JsTokKind.ident &&
            stmt[1].lexeme == 'function';
      default:
        return false;
    }
  }
}
