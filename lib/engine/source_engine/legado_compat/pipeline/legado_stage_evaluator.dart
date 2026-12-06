import '../../../../domain/domain.dart';
import '../../parsing/legado_selector_engine.dart';
import '../legado_source.dart';
import 'legado_combinator_eval.dart';
import 'legado_eval_session.dart';
import 'legado_mustache_resolver.dart';
import 'legado_rule_preprocessing.dart';

typedef PipelineStageToken = ({bool isJs, String value});

/// Host callbacks injected from [LegadoRuleEvaluator] into the pipeline
/// collaborators without creating a cyclic import back to the facade.
class LegadoPipelineHost {
  final LegadoBookSource? source;
  final SourceHttpGateway? httpClient;
  final void Function(String rule) guardUnsupportedFeatures;
  final List<PipelineStageToken> Function(String rule) parseStages;
  final List<(int, int)> Function(String text) findJsBlockedRanges;
  final List<({int start, int end, String expr})> Function(
    String input, {
    bool isJsCode,
  })
  findMustacheExpressions;
  final Future<String> Function(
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
  })
  runJsSnippet;

  const LegadoPipelineHost({
    required this.source,
    required this.httpClient,
    required this.guardUnsupportedFeatures,
    required this.parseStages,
    required this.findJsBlockedRanges,
    required this.findMustacheExpressions,
    required this.runJsSnippet,
  });
}

/// Stage-level selector, combinator, `@put:`/`@get:`, and mustache helpers used
/// by [LegadoPipelineExecutor] and URL rule evaluation.
abstract final class LegadoStageEvaluator {
  static Future<String> evaluateSingleStageString(
    LegadoPipelineHost host,
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    required String joinSeparator,
    CancellationToken? cancelToken,
  }) {
    return LegadoCombinatorEval.evalOrAndOne(
      rule,
      joinSeparator: joinSeparator,
      listBranchEval: (branch) => evaluateSelectorStageList(
        host,
        input,
        branch,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: session,
        cancelToken: cancelToken,
      ),
      singleLeafEval: (trimmed) async {
        final bareGet = LegadoRulePreprocessing.tryResolveBareGetRule(
          trimmed,
          session,
        );
        if (bareGet != null) return bareGet;

        final regexGroups = LegadoSelectorEngine.decodeRegexMatch(input);
        if (regexGroups != null) {
          return LegadoCombinatorEval.evaluateRegexMatchedOne(
            regexGroups,
            input,
            trimmed,
            session: session,
            joinSeparator: joinSeparator,
            findMustacheExpressions: host.findMustacheExpressions,
            resolveMustache: (
              r, {
              required input,
              regexGroups,
              expandCaptures = false,
            }) => resolveMustacheInRule(
              host,
              r,
              input: input,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: session,
              regexGroups: regexGroups,
              expandCaptures: expandCaptures,
              cancelToken: cancelToken,
            ),
          );
        }

        if (LegadoRulePreprocessing.isMustacheTemplateRule(
          trimmed,
          findMustacheExpressions: host.findMustacheExpressions,
        )) {
          return _evaluateMustacheTemplateLeaf(
            host,
            trimmed,
            input: input,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            cancelToken: cancelToken,
          );
        }

        final resolved = await resolveMustacheInRule(
          host,
          trimmed,
          input: input,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        final normalized = LegadoRulePreprocessing.normalizeRuleForInput(
          input,
          resolved,
        );
        return LegadoSelectorEngine.selectOne(
          input,
          normalized,
          joinSeparator: joinSeparator,
          preserveRawHtml: LegadoRulePreprocessing.ruleHasTagRegexForHtml(
            normalized,
          ),
        );
      },
    );
  }

  static Future<List<String>> evaluateSelectorStageList(
    LegadoPipelineHost host,
    String currentInput,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    bool preserveRawHtmlForNextJs = false,
    CancellationToken? cancelToken,
  }) {
    return LegadoCombinatorEval.evalOrAndZipList(
      rule,
      leafEval: (trimmed) async {
        final bareGet = LegadoRulePreprocessing.tryResolveBareGetRule(
          trimmed,
          session,
        );
        if (bareGet != null) {
          return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
        }
        final regexGroups = LegadoSelectorEngine.decodeRegexMatch(currentInput);
        if (regexGroups != null) {
          return LegadoCombinatorEval.evaluateRegexMatchedList(
            regexGroups,
            currentInput,
            trimmed,
            session: session,
            findMustacheExpressions: host.findMustacheExpressions,
            resolveMustache: (
              r, {
              required input,
              regexGroups,
              expandCaptures = false,
            }) => resolveMustacheInRule(
              host,
              r,
              input: input,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: session,
              regexGroups: regexGroups,
              expandCaptures: expandCaptures,
              cancelToken: cancelToken,
            ),
          );
        }
        if (LegadoRulePreprocessing.isMustacheTemplateRule(
          trimmed,
          findMustacheExpressions: host.findMustacheExpressions,
        )) {
          final value = await _evaluateMustacheTemplateLeaf(
            host,
            trimmed,
            input: currentInput,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: session,
            cancelToken: cancelToken,
          );
          return value.isEmpty ? const <String>[] : <String>[value];
        }
        final resolvedRule = await resolveMustacheInRule(
          host,
          trimmed,
          input: currentInput,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
        final normalized = LegadoRulePreprocessing.normalizeRuleForInput(
          currentInput,
          resolvedRule,
        );
        return LegadoSelectorEngine.selectValues(
          currentInput,
          normalized,
          preserveRawHtml:
              preserveRawHtmlForNextJs ||
              LegadoRulePreprocessing.ruleHasTagRegexForHtml(normalized),
        );
      },
    );
  }

  static Future<String> processPutAndGet(
    LegadoPipelineHost host,
    String rule, {
    required String input,
    required String baseUrl,
    required LegadoEvalSession session,
    required Future<String> Function(String valueRule) evaluatePutValue,
  }) {
    return LegadoRulePreprocessing.processPutAndGet(
      rule,
      session: session,
      findJsBlockedRanges: host.findJsBlockedRanges,
      findMustacheExpressions: host.findMustacheExpressions,
      evaluatePutValue: evaluatePutValue,
    );
  }

  static Future<String> _evaluateMustacheTemplateLeaf(
    LegadoPipelineHost host,
    String trimmed, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      trimmed,
    );
    final resolvedSelector = await resolveMustacheInRule(
      host,
      selectorPart,
      input: input,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    if (regexSpec.isEmpty) return resolvedSelector;
    final resolvedRegexSpec = await resolveMustacheInRule(
      host,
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

  static Future<String> resolveJsCodeTemplate(
    LegadoPipelineHost host,
    String code, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    if (!code.contains('{{') || !code.contains('}}')) return code;
    return resolveMustacheExpressionsOnly(
      host,
      code,
      input: input,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      isJsCode: true,
      cancelToken: cancelToken,
    );
  }

  static Future<String> resolveMustacheInRule(
    LegadoPipelineHost host,
    String rule, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    bool expandCaptures = false,
    CancellationToken? cancelToken,
  }) => LegadoMustacheResolver.resolveMustacheInRule(
    rule,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    source: host.source,
    regexGroups: regexGroups,
    expandCaptures: expandCaptures,
    findMustacheExpressions: host.findMustacheExpressions,
    runJsSnippet: (
      jsCode, {
      required result,
      src,
      regexGroups,
    }) => host.runJsSnippet(
      jsCode,
      result: result,
      src: src,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    ),
  );

  static Future<String> resolveMustacheExpressionsOnly(
    LegadoPipelineHost host,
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
  }) => LegadoMustacheResolver.resolveMustacheExpressionsOnly(
    out,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    source: host.source,
    regexGroups: regexGroups,
    expandCaptures: expandCaptures,
    preserveKeyPage: preserveKeyPage,
    isJsCode: isJsCode,
    findMustacheExpressions: host.findMustacheExpressions,
    runJsSnippet: (
      jsCode, {
      required result,
      src,
      regexGroups,
    }) => host.runJsSnippet(
      jsCode,
      result: result,
      src: src,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    ),
  );

  static Future<String> evaluateMustacheExpression(
    LegadoPipelineHost host,
    String expr, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) => LegadoMustacheResolver.evaluateMustacheExpression(
    expr,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    source: host.source,
    regexGroups: regexGroups,
    runJsSnippet: (
      jsCode, {
      required result,
      src,
      regexGroups,
    }) => host.runJsSnippet(
      jsCode,
      result: result,
      src: src,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      regexGroups: regexGroups,
      cancelToken: cancelToken,
    ),
  );
}
