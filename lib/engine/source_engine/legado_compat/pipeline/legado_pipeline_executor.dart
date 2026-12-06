import '../../../../domain/domain.dart';
import '../../parsing/legado_selector_engine.dart';
import 'legado_combinator_eval.dart';
import 'legado_eval_session.dart';
import 'legado_rule_preprocessing.dart';
import 'legado_stage_evaluator.dart';

/// Multi-stage Legado rule execution engine (`init`, `list`, `string`,
/// `listBlocks`) coordinating `@put:`/`@get:`, mustache templates, selector
/// combinators, and JS stages.
abstract final class LegadoPipelineExecutor {
  static Future<String> evaluateInitRule(
    LegadoPipelineHost host,
    String input,
    String initRule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var working = initRule.trim();
    if (working.isEmpty) return input;

    host.guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    if (host.httpClient != null) {
      await activeSession.preloadCookies(host.httpClient!, <String>[
        baseUrl,
        host.source?.bookSourceUrl ?? '',
        host.source?.normalizedBaseUrl ?? '',
      ]);
    }

    working = await _processPutAndGet(
      host,
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );
    if (working.isEmpty) {
      if (host.httpClient != null) {
        await activeSession.flushCookies(host.httpClient!);
      }
      return input;
    }

    final stages = host.parseStages(working);
    var current = input;

    for (final stage in stages) {
      cancelToken?.throwIfCancelled();
      if (!stage.isJs) {
        final resolved = await LegadoStageEvaluator.resolveMustacheInRule(
          host,
          stage.value,
          input: current,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: activeSession,
          cancelToken: cancelToken,
        );
        final normalized = LegadoRulePreprocessing.normalizeRuleForInput(
          current,
          resolved,
        );
        final elements = LegadoSelectorEngine.selectElements(
          current,
          normalized,
        );
        if (LegadoSelectorEngine.isRegexListRule(normalized)) {
          current = elements.isEmpty ? '' : elements.first;
        } else if (elements.isNotEmpty) {
          current = elements.first;
        } else {
          current = LegadoSelectorEngine.selectOne(current, normalized);
        }
      } else {
        final resolvedCode = await LegadoStageEvaluator.resolveJsCodeTemplate(
          host,
          stage.value,
          input: current,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: activeSession,
          cancelToken: cancelToken,
        );
        current = await host.runJsSnippet(
          resolvedCode,
          result: current,
          src: input,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: activeSession,
          cancelToken: cancelToken,
        );
      }
      if (current.isEmpty) break;
    }

    if (host.httpClient != null) {
      await activeSession.flushCookies(host.httpClient!);
    }
    return current;
  }

  static Future<List<String>> evaluateList(
    LegadoPipelineHost host,
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var workingRule = rule.trim();
    if (workingRule.isEmpty) return const <String>[];

    host.guardUnsupportedFeatures(workingRule);

    final activeSession = session ?? LegadoEvalSession();
    if (host.httpClient != null) {
      await activeSession.preloadCookies(host.httpClient!, <String>[
        baseUrl,
        host.source?.bookSourceUrl ?? '',
        host.source?.normalizedBaseUrl ?? '',
      ]);
    }

    workingRule = await _processPutAndGet(
      host,
      workingRule,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = host.parseStages(workingRule);
    var values = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];
      final isLastStage = i == stages.length - 1;
      final nextStageIsJs = i + 1 < stages.length && stages[i + 1].isJs;

      if (!stage.isJs) {
        final nextValues = <String>[];
        for (final currentInput in values) {
          nextValues.addAll(
            await LegadoStageEvaluator.evaluateSelectorStageList(
              host,
              currentInput,
              stage.value,
              baseUrl: baseUrl,
              keyword: keyword,
              page: page,
              session: activeSession,
              preserveRawHtmlForNextJs: nextStageIsJs,
              cancelToken: cancelToken,
            ),
          );
        }
        values = nextValues;
        if (values.isEmpty) break;
      } else {
        final nextValues = <String>[];
        final inputs = values.isEmpty ? const <String>[''] : values;
        for (final currentInput in inputs) {
          final resolvedCode = await LegadoStageEvaluator.resolveJsCodeTemplate(
            host,
            stage.value,
            input: currentInput,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
          final jsOut = await host.runJsSnippet(
            resolvedCode,
            result: currentInput,
            src: input,
            baseUrl: baseUrl,
            keyword: keyword,
            page: page,
            session: activeSession,
            cancelToken: cancelToken,
          );
          LegadoCombinatorEval.appendJsOutput(
            jsOut: jsOut,
            allowJsonArrayUnpack: isLastStage,
            unpackStringsOnly: true,
            out: nextValues,
          );
        }
        values = nextValues;
      }
    }

    if (host.httpClient != null) {
      await activeSession.flushCookies(host.httpClient!);
    }

    return values;
  }

  static Future<String> evaluateString(
    LegadoPipelineHost host,
    String input,
    String rule, {
    required String baseUrl,
    String? keyword,
    int? page,
    LegadoEvalSession? session,
    String joinSeparator = '\n',
    CancellationToken? cancelToken,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final stages = host.parseStages(trimmed);
    if (stages.length == 1 && !stages.first.isJs) {
      host.guardUnsupportedFeatures(trimmed);
      final activeSession = session ?? LegadoEvalSession();
      final cleaned = await _processPutAndGet(
        host,
        trimmed,
        input: input,
        baseUrl: baseUrl,
        session: activeSession,
        cancelToken: cancelToken,
      );
      final resultStr = await LegadoStageEvaluator.evaluateSingleStageString(
        host,
        input,
        cleaned,
        baseUrl: baseUrl,
        keyword: keyword,
        page: page,
        session: activeSession,
        joinSeparator: joinSeparator,
        cancelToken: cancelToken,
      );
      if (host.httpClient != null) {
        await activeSession.flushCookies(host.httpClient!);
      }
      return resultStr;
    }

    final list = await evaluateList(
      host,
      input,
      rule,
      baseUrl: baseUrl,
      keyword: keyword,
      page: page,
      session: session,
      cancelToken: cancelToken,
    );
    return list.isEmpty ? '' : list.first;
  }

  static Future<({List<String> items, bool reversed})> evaluateListBlocks(
    LegadoPipelineHost host,
    String input,
    String rawListRule, {
    required String baseUrl,
    LegadoEvalSession? session,
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    var working = rawListRule.trim();
    if (working.isEmpty) {
      return (items: const <String>[], reversed: false);
    }

    var reversed = false;
    if (working.startsWith('-')) {
      reversed = true;
      working = working.substring(1).trim();
    } else if (working.startsWith('+')) {
      working = working.substring(1).trim();
    }

    host.guardUnsupportedFeatures(working);

    final activeSession = session ?? LegadoEvalSession();
    working = await _processPutAndGet(
      host,
      working,
      input: input,
      baseUrl: baseUrl,
      session: activeSession,
      cancelToken: cancelToken,
    );

    final stages = host.parseStages(working);
    var blocks = <String>[input];

    for (var i = 0; i < stages.length; i++) {
      cancelToken?.throwIfCancelled();
      final stage = stages[i];

      if (!stage.isJs) {
        final next = <String>[];
        for (final current in blocks) {
          final resolved = await LegadoStageEvaluator.resolveMustacheInRule(
            host,
            stage.value,
            input: current,
            baseUrl: baseUrl,
            session: activeSession,
            cancelToken: cancelToken,
          );
          final normalized = LegadoRulePreprocessing.normalizeRuleForInput(
            current,
            resolved,
          );
          next.addAll(
            LegadoSelectorEngine.selectElements(current, normalized),
          );
        }
        blocks = next;
        if (blocks.isEmpty) break;
      } else {
        final hasFollowingJsonSelector =
            i + 1 < stages.length &&
            !stages[i + 1].isJs &&
            LegadoRulePreprocessing.looksLikeJsonRule(stages[i + 1].value);
        blocks = await _evaluateListBlocksJsStage(
          host,
          code: stage.value,
          blocks: blocks,
          stageIndex: i,
          originalInput: input,
          baseUrl: baseUrl,
          session: activeSession,
          allowJsonArrayUnpack: !hasFollowingJsonSelector,
          cancelToken: cancelToken,
        );
      }
    }

    if (host.httpClient != null) {
      await activeSession.flushCookies(host.httpClient!);
    }

    return (items: blocks, reversed: reversed);
  }

  static Future<List<String>> _evaluateListBlocksJsStage(
    LegadoPipelineHost host, {
    required String code,
    required List<String> blocks,
    required int stageIndex,
    required String originalInput,
    required String baseUrl,
    required LegadoEvalSession session,
    required bool allowJsonArrayUnpack,
    CancellationToken? cancelToken,
  }) async {
    final next = <String>[];
    if (stageIndex > 0 &&
        blocks.isNotEmpty &&
        !LegadoSelectorEngine.isRegexMatchEnvelope(blocks.first) &&
        !LegadoRulePreprocessing.isJsonInput(blocks.first)) {
      final resolvedCode = await LegadoStageEvaluator.resolveJsCodeTemplate(
        host,
        code,
        input: originalInput,
        baseUrl: baseUrl,
        session: session,
        cancelToken: cancelToken,
      );
      final jsOut = await host.runJsSnippet(
        resolvedCode,
        result: originalInput,
        src: originalInput,
        elementBlocks: blocks,
        baseUrl: baseUrl,
        session: session,
        cancelToken: cancelToken,
      );
      LegadoCombinatorEval.appendJsOutput(
        jsOut: jsOut,
        allowJsonArrayUnpack: allowJsonArrayUnpack,
        unpackStringsOnly: false,
        out: next,
      );
      return next;
    }

    final inputs = blocks.isEmpty ? const <String>[''] : blocks;
    for (final current in inputs) {
      final resolvedCode = await LegadoStageEvaluator.resolveJsCodeTemplate(
        host,
        code,
        input: current,
        baseUrl: baseUrl,
        session: session,
        cancelToken: cancelToken,
      );
      final jsOut = await host.runJsSnippet(
        resolvedCode,
        result: current,
        src: originalInput,
        baseUrl: baseUrl,
        session: session,
        cancelToken: cancelToken,
      );
      LegadoCombinatorEval.appendJsOutput(
        jsOut: jsOut,
        allowJsonArrayUnpack: allowJsonArrayUnpack,
        unpackStringsOnly: false,
        out: next,
      );
    }
    return next;
  }

  static Future<String> _processPutAndGet(
    LegadoPipelineHost host,
    String rule, {
    required String input,
    required String baseUrl,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) => LegadoStageEvaluator.processPutAndGet(
    host,
    rule,
    input: input,
    baseUrl: baseUrl,
    session: session,
    evaluatePutValue: (valueRule) => evaluateString(
      host,
      input,
      valueRule,
      baseUrl: baseUrl,
      session: session,
      cancelToken: cancelToken,
    ),
  );
}
