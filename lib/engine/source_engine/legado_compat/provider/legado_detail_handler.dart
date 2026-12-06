import '../../../../domain/domain.dart';
import '../legado_rule_evaluator.dart';
import 'legado_book_list_parser.dart';
import 'legado_provider_context.dart';

/// Handles Legado `getBookDetail` evaluation and session hydration.
abstract final class LegadoDetailHandler {
  static Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    LegadoProviderContext ctx,
    String bookUrl, {
    CancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final sw = Stopwatch()..start();
    final source = ctx.source;
    ctx.ensureSupported(
      stepWebView: source.ruleBookInfo.webView,
      stepName: 'ruleBookInfo',
    );
    ctx.evaluator.guardUnsupportedRules(<String?>[
      bookUrl,
      source.rawHeader,
      source.jsLib,
      source.ruleBookInfo.init,
      source.ruleBookInfo.name,
      source.ruleBookInfo.author,
      source.ruleBookInfo.intro,
      source.ruleBookInfo.coverUrl,
      source.ruleBookInfo.tocUrl,
      source.ruleBookInfo.lastChapter,
      source.ruleBookInfo.kind,
      source.ruleBookInfo.wordCount,
    ]);

    if (ctx.bookUrl.isEmpty ||
        LegadoProviderContext.canonicalUrlKey(ctx.bookUrl) !=
            LegadoProviderContext.canonicalUrlKey(bookUrl)) {
      ctx.resetBookState();
    } else {
      ctx.chapterVarsByUrl.clear();
      ctx.chapterVarsByIndex.clear();
    }

    final session = ctx.createSession(bookUrl: bookUrl, ruleUrl: bookUrl);
    var succeeded = false;
    try {
      final baseHeaders = await ctx.evaluator.evaluateHeaders(
        baseUrl: source.effectiveBaseUrl,
        session: session,
        cancelToken: cancelToken,
      );

      final req = await ctx.evaluator.parseUrlSpecAsync(
        bookUrl,
        baseUrl: source.effectiveBaseUrl,
        defaultHeaders: baseHeaders,
        defaultCharset: source.charset,
        session: session,
        cancelToken: cancelToken,
      );
      ctx.ensureSupported(stepWebView: req.webView, stepName: 'bookUrl');

      final resp = await ctx.performRequest(req, cancelToken: cancelToken);
      session.ruleUrl = resp.finalUrl;
      session.bookUrl = resp.finalUrl;
      session.bookName = '';
      session.bookAuthor = '';
      session.bookKind = '';
      session.bookIntro = '';
      session.bookCoverUrl = '';
      session.bookCustomIntro = '';
      session.bookLastChapterName = '';
      session.bookCanUpdate = true;
      session.tocUrl = '';
      session.totalChapterNum = 0;
      session.reverseToc = false;
      session.useReplaceRule = true;

      final fields = await LegadoBookListParser.evaluateBookInfoFields(
        ctx,
        rawBody: resp.body,
        finalUrl: resp.finalUrl,
        infoRule: source.ruleBookInfo,
        session: session,
        trimTitleAndAuthor: false,
        trimTocUrl: false,
        cancelToken: cancelToken,
      );

      var title = fields.title;
      if (title.isEmpty && source.ruleBookInfo.name.trim().isNotEmpty) {
        throw SourceParseFailure(
          message: 'Legado ruleBookInfo.name returned empty string',
          sourceId: ctx.providerId,
          step: 'detail',
          rule: source.ruleBookInfo.name,
        );
      }
      if (title.isEmpty) {
        title = await ctx.evaluator.evaluateString(
          resp.body,
          'title@text',
          baseUrl: resp.finalUrl,
          session: session,
          cancelToken: cancelToken,
        );
        if (title.isEmpty) title = '未命名书籍';
        session.bookName = title;
      }

      final wordCountStr = source.ruleBookInfo.wordCount.trim().isEmpty
          ? ''
          : await ctx.evaluator.evaluateString(
              fields.infoInput,
              source.ruleBookInfo.wordCount,
              baseUrl: resp.finalUrl,
              session: session,
              cancelToken: cancelToken,
            );
      final tocUrl = fields.rawTocUrl.isEmpty
          ? resp.finalUrl
          : LegadoRuleEvaluator.resolveUrlSpec(fields.rawTocUrl, resp.finalUrl);
      session.bookUrl = resp.finalUrl;
      session.tocUrl = tocUrl;

      succeeded = true;
      sw.stop();
      return (
        detail: BookDetail(
          sourceId: ctx.providerId,
          providerType: ctx.type,
          bookUrl: resp.finalUrl,
          tocUrl: tocUrl,
          title: title,
          author: fields.author,
          coverUrl: fields.coverUrl,
          intro: fields.intro,
          latestChapterTitle: fields.lastChapter,
          kind: fields.kind,
          wordCount: LegadoProviderContext.parseWordCount(wordCountStr),
        ),
        trace: SourceDebugTrace(
          step: 'detail',
          elapsedMs: sw.elapsedMilliseconds,
          httpStatus: resp.statusCode,
          requestUrl: resp.finalUrl,
          matchedPreview:
              '$title / ${fields.author} (charset=${resp.detectedCharset})',
          logs: List<String>.unmodifiable(session.logs),
        ),
      );
    } finally {
      if (succeeded) {
        ctx.syncSession(session);
      } else {
        ctx.syncOnFailure(session);
      }
    }
  }
}
