part of 'legado_rule_evaluator.dart';

extension _LegadoRulePipelineX on LegadoRuleEvaluator {
  LegadoPipelineHost _buildPipelineHost() => LegadoPipelineHost(
    source: source,
    httpClient: httpClient,
    guardUnsupportedFeatures: _guardUnsupportedFeatures,
    parseStages: (rule) => _parseStages(rule)
        .map(
          (stage) => switch (stage) {
            _SelectorStage(:final rule) => (isJs: false, value: rule),
            _JsStage(:final code) => (isJs: true, value: code),
          },
        )
        .toList(growable: false),
    findJsBlockedRanges: (text) {
      final ranges = <(int, int)>[];
      for (final m in _jsTagBlockRegex.allMatches(text)) {
        ranges.add((m.start, m.end));
      }
      final atJsIdx = _findAtJsIndexOutsideTags(text);
      if (atJsIdx != -1) {
        ranges.add((atJsIdx, text.length));
      }
      return ranges;
    },
    findMustacheExpressions: _findMustacheExpressions,
    runJsSnippet: _runJsSnippet,
  );

  Future<String> _evaluateInitRuleImpl(
    String input,
    String initRule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => LegadoPipelineExecutor.evaluateInitRule(
    _buildPipelineHost(),
    input,
    initRule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  Future<List<String>> _evaluateListImpl(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => LegadoPipelineExecutor.evaluateList(
    _buildPipelineHost(),
    input,
    rule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    cancelToken: cancelToken,
  );

  Future<String> _evaluateStringImpl(
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    String joinSeparator = '\n',
    CancellationToken? cancelToken,
  }) => LegadoPipelineExecutor.evaluateString(
    _buildPipelineHost(),
    input,
    rule,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    joinSeparator: joinSeparator,
    cancelToken: cancelToken,
  );

  Future<({List<String> items, bool reversed})> _evaluateListBlocksImpl(
    String input,
    String rawListRule, {
    required String baseUrl,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) => LegadoPipelineExecutor.evaluateListBlocks(
    _buildPipelineHost(),
    input,
    rawListRule,
    baseUrl: baseUrl,
    session: session,
    cancelToken: cancelToken,
  );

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
  }) => LegadoStageEvaluator.resolveMustacheInRule(
    _buildPipelineHost(),
    rule,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    regexGroups: regexGroups,
    expandCaptures: expandCaptures,
    cancelToken: cancelToken,
  );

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
  }) => LegadoStageEvaluator.resolveMustacheExpressionsOnly(
    _buildPipelineHost(),
    out,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    regexGroups: regexGroups,
    expandCaptures: expandCaptures,
    preserveKeyPage: preserveKeyPage,
    isJsCode: isJsCode,
    cancelToken: cancelToken,
  );

  Future<String> _evaluateMustacheExpression(
    String expr, {
    required String input,
    required String baseUrl,
    String? keyword,
    int? page,
    required LegadoEvalSession session,
    List<String>? regexGroups,
    CancellationToken? cancelToken,
  }) => LegadoStageEvaluator.evaluateMustacheExpression(
    _buildPipelineHost(),
    expr,
    input: input,
    baseUrl: baseUrl,
    keyword: keyword,
    page: page,
    session: session,
    regexGroups: regexGroups,
    cancelToken: cancelToken,
  );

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
