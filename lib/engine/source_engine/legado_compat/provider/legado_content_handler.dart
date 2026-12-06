import '../../../../domain/domain.dart';
import '../../../../shared/network/url_utils.dart';
import '../legado_rule_evaluator.dart';
import 'legado_provider_context.dart';

/// Handles Legado multi-page `getChapterContent`, `nextContentUrl`, and
/// `replaceRegex` / HTML paragraph post-processing.
abstract final class LegadoContentHandler {
  static Future<({ChapterContent content, SourceDebugTrace trace})>
  getChapterContent(
    LegadoProviderContext ctx,
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    final source = ctx.source;
    ctx.ensureSupported(
      stepWebView: source.ruleContent.webView,
      stepName: 'ruleContent',
    );

    final rawChapterUrl = chapter.url;
    if (rawChapterUrl == null || rawChapterUrl.trim().isEmpty) {
      throw SourceParseFailure(
        message: 'ChapterMeta.url is empty for ${chapter.title}',
        sourceId: ctx.providerId,
        step: 'content',
      );
    }
    ctx.evaluator.guardUnsupportedRules(<String?>[
      rawChapterUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleContent.content,
      source.ruleContent.title,
      source.ruleContent.nextContentUrl,
      source.ruleContent.replaceRegex,
    ]);

    final urlKey = LegadoProviderContext.canonicalUrlKey(rawChapterUrl);
    final seededChapterVars =
        ctx.chapterVarsByIndex[chapter.chapterIndex] ??
        ctx.chapterVarsByUrl[urlKey];
    final session = ctx.createSession(
      chapterTitle: chapter.title,
      chapterUrl: rawChapterUrl,
      chapterIndex: chapter.chapterIndex,
      chapterVars: seededChapterVars != null
          ? Map<String, String>.from(seededChapterVars)
          : <String, String>{},
      ruleUrl: rawChapterUrl,
    );
    try {
      final baseHeaders = await ctx.evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        session: session,
        cancelToken: cancelToken,
      );

      final visitedUrls = <String>{};
      final pageTexts = <String>[];
      final pendingQueue = <String>[rawChapterUrl];
      var pageCount = 0;
      var firstStatus = 200;
      var firstFinalUrl = rawChapterUrl;
      var detectedCharset = 'utf-8';
      var resolvedChapterTitle = chapter.title;

      final contentRule = source.ruleContent.content;
      final contentTitleRule = source.ruleContent.title.trim();
      final contentStartsWithJs = LegadoProviderContext.startsWithJsRule(
        contentRule,
      );

      while (pendingQueue.isNotEmpty && pageCount < ctx.maxContentPages) {
        cancelToken?.throwIfCancelled();
        final currentSpec = pendingQueue.removeAt(0);
        final isBareJsChapterId =
            contentStartsWithJs &&
            LegadoProviderContext.isBareNonHttpIdentifier(currentSpec);

        final String pageInput;
        final String evalBaseUrl;
        if (isBareJsChapterId) {
          final bareId = currentSpec.trim();
          if (!visitedUrls.add(bareId)) continue;
          pageCount++;
          if (pageCount == 1) {
            firstStatus = 200;
            firstFinalUrl = bareId;
            detectedCharset = 'direct-js';
          }
          pageInput = bareId;
          evalBaseUrl = source.effectiveBaseUrl;
        } else {
          final req = await ctx.evaluator.parseUrlSpecAsync(
            currentSpec,
            baseUrl: source.effectiveBaseUrl,
            defaultHeaders: baseHeaders,
            defaultCharset: source.charset,
            session: session,
            cancelToken: cancelToken,
          );
          ctx.ensureSupported(stepWebView: req.webView, stepName: 'chapterUrl');

          final key = LegadoProviderContext.canonicalUrlKey(req.url);
          if (visitedUrls.contains(key)) continue;
          visitedUrls.add(key);
          pageCount++;

          final resp = await ctx.performRequest(req, cancelToken: cancelToken);
          session.ruleUrl = resp.finalUrl;

          if (pageCount == 1) {
            firstStatus = resp.statusCode;
            firstFinalUrl = resp.finalUrl;
            detectedCharset = resp.detectedCharset;
            visitedUrls.add(
              LegadoProviderContext.canonicalUrlKey(resp.finalUrl),
            );
          }
          pageInput = resp.body;
          evalBaseUrl = resp.finalUrl;
        }

        if (pageCount == 1 && contentTitleRule.isNotEmpty) {
          final extractedTitle = (await ctx.evaluator.evaluateString(
            pageInput,
            contentTitleRule,
            baseUrl: evalBaseUrl,
            session: session,
            cancelToken: cancelToken,
          )).trim();
          if (extractedTitle.isNotEmpty) {
            resolvedChapterTitle = extractedTitle;
            session.chapterTitle = extractedTitle;
          }
        }

        final pageText = await ctx.evaluator.evaluateString(
          pageInput,
          contentRule,
          baseUrl: evalBaseUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (pageText.trim().isNotEmpty) {
          pageTexts.add(pageText.trim());
        }

        final nextContentRule = source.ruleContent.nextContentUrl.trim();
        if (nextContentRule.isNotEmpty) {
          final nextRawUrls = await ctx.evaluator.evaluateList(
            pageInput,
            nextContentRule,
            baseUrl: evalBaseUrl,
            session: session,
            cancelToken: cancelToken,
          );
          for (final rawNext in nextRawUrls) {
            final trimmedNext = rawNext.trim();
            if (trimmedNext.isEmpty) continue;
            final resolvedNext =
                contentStartsWithJs &&
                    LegadoProviderContext.isBareNonHttpIdentifier(trimmedNext)
                ? trimmedNext
                : LegadoRuleEvaluator.resolveUrlSpec(trimmedNext, evalBaseUrl);
            final nextKey = LegadoProviderContext.canonicalUrlKey(resolvedNext);
            if (!visitedUrls.contains(nextKey) &&
                !pendingQueue.any(
                  (u) => LegadoProviderContext.canonicalUrlKey(u) == nextKey,
                )) {
              pendingQueue.add(resolvedNext);
            }
          }
        }
      }

      var text = pageTexts.join('\n');

      final replaceRegexRaw = source.ruleContent.replaceRegex.trim();
      if (session.useReplaceRule &&
          replaceRegexRaw.isNotEmpty &&
          text.isNotEmpty) {
        final lowerReplace = replaceRegexRaw.toLowerCase();
        final isJsReplace =
            lowerReplace.startsWith('@js:') || lowerReplace.startsWith('<js>');
        final spec = (replaceRegexRaw.startsWith('##') || isJsReplace)
            ? replaceRegexRaw
            : '##$replaceRegexRaw';
        final replaceBaseUrl = tryNormalizeHttpUri(firstFinalUrl) != null
            ? firstFinalUrl
            : source.effectiveBaseUrl;
        text = await ctx.evaluator.evaluateString(
          text,
          spec,
          baseUrl: replaceBaseUrl,
          session: session,
          cancelToken: cancelToken,
        );
      }

      text = LegadoProviderContext.postProcessHtmlIfNeeded(text, contentRule);

      if (text.trim().isEmpty) {
        throw SourceParseFailure(
          message: 'Legado ruleContent.content extracted empty text',
          sourceId: ctx.providerId,
          step: 'content',
          rule: source.ruleContent.content,
        );
      }

      sw.stop();
      return (
        content: ChapterContent(
          chapterIndex: chapter.chapterIndex,
          title: resolvedChapterTitle,
          rawText: text,
          sourceUrl: firstFinalUrl,
          fetchedAt: DateTime.now().toUtc(),
        ),
        trace: SourceDebugTrace(
          step: 'content',
          elapsedMs: sw.elapsedMilliseconds,
          httpStatus: firstStatus,
          requestUrl: firstFinalUrl,
          matchedPreview:
              '(${pageCount}p, $detectedCharset) ${text.length > 50 ? "${text.substring(0, 50)}..." : text}',
          logs: List<String>.unmodifiable(session.logs),
        ),
      );
    } finally {
      if (session.chapterVars.isNotEmpty) {
        final saved = Map<String, String>.from(session.chapterVars);
        ctx.chapterVarsByIndex[chapter.chapterIndex] = saved;
        ctx.chapterVarsByUrl[urlKey] = saved;
      }
      ctx.syncSession(session);
    }
  }
}
