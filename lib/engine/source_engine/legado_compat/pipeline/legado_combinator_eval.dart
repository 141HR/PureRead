import '../../parsing/legado_selector_engine.dart';
import 'legado_eval_session.dart';
import 'legado_rule_preprocessing.dart';

typedef AsyncMustacheResolver =
    Future<String> Function(
      String rule, {
      required String input,
      List<String>? regexGroups,
      bool expandCaptures,
    });

/// Shared async combinator (`||` / `&&` / `%%`) and regex-match envelope
/// evaluation helpers for [LegadoRuleEvaluator].
abstract final class LegadoCombinatorEval {
  static Future<List<String>> evalOrAndZipList(
    String rule, {
    required Future<List<String>> Function(String branch) leafEval,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return const <String>[];

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final part in orParts) {
        final res = await evalOrAndZipList(part, leafEval: leafEval);
        if (res.isNotEmpty) return res;
      }
      return const <String>[];
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final part in andParts) {
        combined.addAll(await evalOrAndZipList(part, leafEval: leafEval));
      }
      return combined;
    }

    final zipParts = LegadoSelectorEngine.splitTopLevel(trimmed, '%%');
    if (zipParts.length > 1) {
      final lists = <List<String>>[];
      var maxLen = 0;
      for (final part in zipParts) {
        final res = await evalOrAndZipList(part, leafEval: leafEval);
        if (res.isNotEmpty) {
          lists.add(res);
          if (res.length > maxLen) maxLen = res.length;
        }
      }
      if (lists.isEmpty) return const <String>[];
      final zipped = <String>[];
      for (var i = 0; i < maxLen; i++) {
        for (final list in lists) {
          if (i < list.length) zipped.add(list[i]);
        }
      }
      return zipped;
    }

    return leafEval(trimmed);
  }

  static Future<String> evalOrAndOne(
    String rule, {
    required String joinSeparator,
    required Future<String> Function(String branch) singleLeafEval,
    required Future<List<String>> Function(String branch) listBranchEval,
  }) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty) return '';

    final orParts = LegadoSelectorEngine.splitTopLevel(trimmed, '||');
    if (orParts.length > 1) {
      for (final branch in orParts) {
        final val = await evalOrAndOne(
          branch,
          joinSeparator: joinSeparator,
          singleLeafEval: singleLeafEval,
          listBranchEval: listBranchEval,
        );
        if (val.isNotEmpty) return val;
      }
      return '';
    }

    final andParts = LegadoSelectorEngine.splitTopLevel(trimmed, '&&');
    if (andParts.length > 1) {
      final combined = <String>[];
      for (final branch in andParts) {
        final vals = await listBranchEval(branch);
        combined.addAll(vals.where((v) => v.isNotEmpty));
      }
      return combined.join(joinSeparator);
    }

    return singleLeafEval(trimmed);
  }

  static Future<String> evaluateRegexMatchedOne(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required LegadoEvalSession session,
    required String joinSeparator,
    required MustacheExprFinder findMustacheExpressions,
    required AsyncMustacheResolver resolveMustache,
  }) {
    return evalOrAndOne(
      rule,
      joinSeparator: joinSeparator,
      listBranchEval: (branch) => evaluateRegexMatchedList(
        regexGroups,
        envelopeInput,
        branch,
        session: session,
        findMustacheExpressions: findMustacheExpressions,
        resolveMustache: resolveMustache,
      ),
      singleLeafEval: (leaf) async {
        final vals = await evaluateRegexMatchedList(
          regexGroups,
          envelopeInput,
          leaf,
          session: session,
          findMustacheExpressions: findMustacheExpressions,
          resolveMustache: resolveMustache,
        );
        return vals.isEmpty ? '' : vals.first;
      },
    );
  }

  static Future<List<String>> evaluateRegexMatchedList(
    List<String> regexGroups,
    String envelopeInput,
    String rule, {
    required LegadoEvalSession session,
    required MustacheExprFinder findMustacheExpressions,
    required AsyncMustacheResolver resolveMustache,
  }) {
    return evalOrAndZipList(
      rule,
      leafEval: (branch) => evaluateRegexMatchedLeaf(
        regexGroups,
        envelopeInput,
        branch,
        session: session,
        findMustacheExpressions: findMustacheExpressions,
        resolveMustache: resolveMustache,
      ),
    );
  }

  static Future<List<String>> evaluateRegexMatchedLeaf(
    List<String> regexGroups,
    String envelopeInput,
    String branch, {
    required LegadoEvalSession session,
    required MustacheExprFinder findMustacheExpressions,
    required AsyncMustacheResolver resolveMustache,
  }) async {
    final bareGet = LegadoRulePreprocessing.tryResolveBareGetRule(
      branch,
      session,
    );
    if (bareGet != null) {
      return bareGet.isEmpty ? const <String>[] : <String>[bareGet];
    }

    final (:selectorPart, :regexSpec) = LegadoSelectorEngine.splitTrailingRegex(
      branch,
    );
    final hasCaptureRef = LegadoSelectorEngine.containsCaptureGroupRef(
      selectorPart,
    );

    if (hasCaptureRef ||
        LegadoRulePreprocessing.isPureSingleMustache(
          selectorPart,
          findMustacheExpressions: findMustacheExpressions,
        )) {
      var value = await resolveMustache(
        selectorPart,
        input: envelopeInput,
        regexGroups: regexGroups,
        expandCaptures: true,
      );
      if (regexSpec.isNotEmpty) {
        final resolvedRegexSpec = await resolveMustache(
          regexSpec,
          input: envelopeInput,
          regexGroups: regexGroups,
          expandCaptures: false,
        );
        value = LegadoSelectorEngine.applyRegexSpec(value, resolvedRegexSpec);
      }
      return value.isEmpty ? const <String>[] : <String>[value];
    }

    final resolvedBranch = await resolveMustache(
      branch,
      input: envelopeInput,
      regexGroups: regexGroups,
      expandCaptures: false,
    );
    return LegadoSelectorEngine.selectValues(envelopeInput, resolvedBranch);
  }

  static void appendJsOutput({
    required String jsOut,
    required bool allowJsonArrayUnpack,
    required bool unpackStringsOnly,
    required List<String> out,
  }) {
    if (jsOut.isEmpty) return;
    final trimmedOut = jsOut.trim();
    if (allowJsonArrayUnpack &&
        trimmedOut.startsWith('[') &&
        trimmedOut.endsWith(']')) {
      final unpacked = unpackStringsOnly
          ? LegadoRulePreprocessing.tryDecodeJsonStringList(trimmedOut)
          : LegadoRulePreprocessing.tryDecodeJsonRawItems(trimmedOut);
      if (unpacked != null) {
        out.addAll(unpacked);
        return;
      }
    }
    out.add(jsOut);
  }
}
