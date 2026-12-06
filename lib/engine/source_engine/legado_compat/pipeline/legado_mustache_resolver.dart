import 'dart:convert';

import '../../parsing/legado_selector_engine.dart';
import '../legado_source.dart';
import 'legado_eval_session.dart';
import 'legado_rule_preprocessing.dart';

typedef MustacheJsRunner =
    Future<String> Function(
      String jsCode, {
      required String result,
      String? src,
      List<String>? regexGroups,
    });

typedef MustacheCodeScanner =
    List<({int start, int end, String expr})> Function(
      String input, {
      bool isJsCode,
    });

/// Resolves `<a,b>` page conditionals, `{{...}}` mustache templates, and
/// `{$.path}` / `{@@...}` single-brace placeholders against [LegadoEvalSession].
abstract final class LegadoMustacheResolver {
  static final RegExp _mustacheGetVarRegex = RegExp(
    r'^@get\s*:\s*\{([^}]+)\}$',
    caseSensitive: false,
  );
  static final RegExp _mustacheJavaGetRegex = RegExp(
    r'^java\.get\(\s*([\s\S]+?)\s*\)$',
  );
  static final RegExp _mustacheCaptureRegex = RegExp(r'^\$\{?(\d+)\}?$');

  static Future<String> resolveMustacheInRule(
    String rule, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required LegadoBookSource? source,
    List<String>? regexGroups,
    bool expandCaptures = false,
    required MustacheCodeScanner findMustacheExpressions,
    required MustacheJsRunner runJsSnippet,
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
      out = await resolveMustacheExpressionsOnly(
        out,
        input: input,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        source: source,
        regexGroups: regexGroups,
        expandCaptures: expandCaptures,
        findMustacheExpressions: findMustacheExpressions,
        runJsSnippet: runJsSnippet,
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

  static Future<String> resolveMustacheExpressionsOnly(
    String out, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required LegadoBookSource? source,
    List<String>? regexGroups,
    bool expandCaptures = false,
    bool preserveKeyPage = false,
    bool isJsCode = false,
    required MustacheCodeScanner findMustacheExpressions,
    required MustacheJsRunner runJsSnippet,
  }) async {
    String expandLiteral(String text) => expandCaptures && regexGroups != null
        ? LegadoSelectorEngine.expandCaptureGroups(text, regexGroups)
        : text;

    final matches = findMustacheExpressions(out, isJsCode: isJsCode);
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
        final replacement = await evaluateMustacheExpression(
          expr,
          input: input,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          source: source,
          regexGroups: regexGroups,
          runJsSnippet: runJsSnippet,
        );
        buf.write(replacement);
      }
      cursor = m.end;
    }
    buf.write(expandLiteral(out.substring(cursor)));
    return buf.toString();
  }

  static Future<String> evaluateMustacheExpression(
    String expr, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required LegadoBookSource? source,
    List<String>? regexGroups,
    required MustacheJsRunner runJsSnippet,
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
      return session.getVarWithFallback(
        LegadoRulePreprocessing.stripQuotes(getVarMatch.group(1)!),
      );
    }
    final javaGetMatch = _mustacheJavaGetRegex.firstMatch(expr);
    if (javaGetMatch != null) {
      return session.getVarWithFallback(
        LegadoRulePreprocessing.stripQuotes(javaGetMatch.group(1)!),
      );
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
        LegadoRulePreprocessing.normalizeRuleForInput(effectiveInput, subRule),
      );
    }
    if (expr.startsWith('@') && !lowerExpr.startsWith('@js:')) {
      final subRule = expr.substring(1).trim();
      return LegadoSelectorEngine.selectOne(
        effectiveInput,
        LegadoRulePreprocessing.normalizeRuleForInput(effectiveInput, subRule),
      );
    }

    final jsExpr = lowerExpr.startsWith('@js:')
        ? expr.substring(4).trim()
        : expr;
    return runJsSnippet(
      jsExpr,
      result: input,
      src: effectiveInput,
      regexGroups: groups,
    );
  }
}
