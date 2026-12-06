import '../../../../domain/domain.dart';
import '../legado_rule_evaluator.dart';
import 'legado_provider_context.dart';

/// Handles Legado multi-page `getToc` evaluation, volume filtering, `formatJs`,
/// TOC reversal, and per-chapter variable indexing.
abstract final class LegadoTocHandler {
  static Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    LegadoProviderContext ctx,
    String tocUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    final source = ctx.source;
    ctx.ensureSupported(
      stepWebView: source.ruleToc.webView,
      stepName: 'ruleToc',
    );
    ctx.evaluator.guardUnsupportedRules(<String?>[
      tocUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleToc.chapterList,
      source.ruleToc.chapterName,
      source.ruleToc.chapterUrl,
      source.ruleToc.nextTocUrl,
      source.ruleToc.preUpdateJs,
      source.ruleToc.isVolume,
      source.ruleToc.formatJs,
    ]);

    ctx.chapterVarsByUrl.clear();
    ctx.chapterVarsByIndex.clear();
    final session = ctx.createSession(tocUrl: tocUrl, ruleUrl: tocUrl);
    try {
      final baseHeaders = await ctx.evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        session: session,
        cancelToken: cancelToken,
      );

      final visitedUrls = <String>{};
      final chapters = <ChapterMeta>[];
      final chapterVarsList = <Map<String, String>>[];
      final now = DateTime.now().toUtc();
      var pageCount = 0;
      var firstStatus = 200;
      var firstFinalUrl = tocUrl;
      var detectedCharset = 'utf-8';
      var reverseAll = false;

      final pendingQueue = <String>[tocUrl];

      while (pendingQueue.isNotEmpty && pageCount < ctx.maxTocPages) {
        cancelToken?.throwIfCancelled();
        final currentSpec = pendingQueue.removeAt(0);
        final req = await ctx.evaluator.parseUrlSpecAsync(
          currentSpec,
          baseUrl: source.effectiveBaseUrl,
          defaultHeaders: baseHeaders,
          defaultCharset: source.charset,
          session: session,
          cancelToken: cancelToken,
        );
        ctx.ensureSupported(stepWebView: req.webView, stepName: 'tocUrl');

        final canonicalKey = LegadoProviderContext.canonicalUrlKey(req.url);
        if (visitedUrls.contains(canonicalKey)) {
          continue;
        }
        visitedUrls.add(canonicalKey);
        pageCount++;

        final resp = await ctx.performRequest(req, cancelToken: cancelToken);
        session.ruleUrl = resp.finalUrl;
        if (pageCount == 1) {
          firstStatus = resp.statusCode;
          firstFinalUrl = resp.finalUrl;
          detectedCharset = resp.detectedCharset;
          visitedUrls.add(LegadoProviderContext.canonicalUrlKey(resp.finalUrl));
        }

        final preUpdateRaw = source.ruleToc.preUpdateJs.trim();
        if (preUpdateRaw.isNotEmpty) {
          final preUpdateRule =
              preUpdateRaw.contains('<js>') ||
                  preUpdateRaw.toLowerCase().startsWith('@js:')
              ? preUpdateRaw
              : '@js:$preUpdateRaw';
          await ctx.evaluator.evaluateString(
            resp.body,
            preUpdateRule,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
        }

        final blocksRes = await ctx.evaluator.evaluateListBlocks(
          resp.body,
          source.ruleToc.chapterList,
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (blocksRes.reversed) {
          reverseAll = true;
        }
        if (pageCount == 1 && blocksRes.items.isEmpty) {
          throw SourceParseFailure(
            message:
                'Legado ruleToc.chapterList matched 0 elements (${source.ruleToc.chapterList})',
            sourceId: ctx.providerId,
            step: 'toc',
            rule: source.ruleToc.chapterList,
          );
        }

        final isVolumeRule = source.ruleToc.isVolume.trim();
        final formatJsRaw = source.ruleToc.formatJs.trim();
        for (final block in blocksRes.items) {
          cancelToken?.throwIfCancelled();
          session.chapterVars.clear();
          session.chapterTitle = '';
          session.chapterUrl = '';
          session.chapterIndex = chapters.length;

          if (isVolumeRule.isNotEmpty) {
            final volVal = (await ctx.evaluator.evaluateString(
              block,
              isVolumeRule,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            )).trim().toLowerCase();
            if (volVal.isNotEmpty &&
                volVal != 'false' &&
                volVal != '0' &&
                volVal != 'null' &&
                volVal != 'undefined') {
              continue;
            }
          }

          var title = await ctx.evaluator.evaluateString(
            block,
            source.ruleToc.chapterName,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
          if (title.isEmpty) continue;

          if (formatJsRaw.isNotEmpty) {
            session.chapterTitle = title;
            final formatRule =
                formatJsRaw.contains('<js>') ||
                    formatJsRaw.toLowerCase().startsWith('@js:')
                ? formatJsRaw
                : '@js:$formatJsRaw';
            final formatted = (await ctx.evaluator.evaluateString(
              title,
              formatRule,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            )).trim();
            if (formatted.isNotEmpty) {
              title = formatted;
            }
          }
          session.chapterTitle = title;

          final rawUrl = source.ruleToc.chapterUrl.trim().isEmpty
              ? ''
              : await ctx.evaluator.evaluateString(
                  block,
                  source.ruleToc.chapterUrl,
                  baseUrl: resp.finalUrl,
                  session: session,
                  cancelToken: cancelToken,
                );
          final resolvedUrl = rawUrl.isEmpty
              ? resp.finalUrl
              : (LegadoProviderContext.isBareNonHttpIdentifier(rawUrl) &&
                        LegadoProviderContext.startsWithJsRule(
                          source.ruleContent.content,
                        ))
                    ? rawUrl.trim()
                    : LegadoRuleEvaluator.resolveUrlSpec(rawUrl, resp.finalUrl);
          chapters.add(
            ChapterMeta(
              bookId: firstFinalUrl,
              chapterIndex: chapters.length,
              title: title,
              url: resolvedUrl,
              updatedAt: now,
            ),
          );
          chapterVarsList.add(Map<String, String>.from(session.chapterVars));
        }
        session.chapterVars.clear();

        final nextTocRule = source.ruleToc.nextTocUrl.trim();
        if (nextTocRule.isNotEmpty) {
          final nextRawUrls = await ctx.evaluator.evaluateList(
            resp.body,
            nextTocRule,
            baseUrl: resp.finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
          for (final rawNext in nextRawUrls) {
            final trimmedNext = rawNext.trim();
            if (trimmedNext.isEmpty) continue;
            final resolvedNext = LegadoRuleEvaluator.resolveUrlSpec(
              trimmedNext,
              resp.finalUrl,
            );
            final key = LegadoProviderContext.canonicalUrlKey(resolvedNext);
            if (!visitedUrls.contains(key) &&
                !pendingQueue.any(
                  (u) => LegadoProviderContext.canonicalUrlKey(u) == key,
                )) {
              pendingQueue.add(resolvedNext);
            }
          }
        }
      }

      final shouldReverse = reverseAll || session.reverseToc;
      final finalChapters = shouldReverse
          ? LegadoProviderContext.reindexChapters(
              chapters.reversed.toList(growable: false),
            )
          : chapters;
      final orderedVars = shouldReverse
          ? chapterVarsList.reversed.toList(growable: false)
          : chapterVarsList;
      for (var i = 0; i < finalChapters.length; i++) {
        final v = orderedVars[i];
        if (v.isNotEmpty) {
          ctx.chapterVarsByIndex[i] = v;
          final u = finalChapters[i].url;
          if (u != null && u.isNotEmpty) {
            ctx.chapterVarsByUrl[LegadoProviderContext.canonicalUrlKey(u)] = v;
          }
        }
      }
      session.totalChapterNum = finalChapters.length;

      sw.stop();
      return (
        chapters: finalChapters,
        trace: SourceDebugTrace(
          step: 'toc',
          elapsedMs: sw.elapsedMilliseconds,
          httpStatus: firstStatus,
          requestUrl: firstFinalUrl,
          matchedPreview: finalChapters.isEmpty
              ? '0 chapters'
              : '${finalChapters.length} chapters across $pageCount page(s) (charset=$detectedCharset)',
          logs: List<String>.unmodifiable(session.logs),
        ),
      );
    } finally {
      ctx.syncSession(session);
    }
  }
}
