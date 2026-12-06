import '../../../../domain/domain.dart';
import '../legado_rule_evaluator.dart';
import '../legado_source.dart';
import 'legado_provider_context.dart';

typedef ExtractedBookInfoFields = ({
  String title,
  String author,
  String? kind,
  String lastChapter,
  String intro,
  String? coverUrl,
  String rawTocUrl,
  String infoInput,
});

/// Shared book-list item extraction and `ruleBookInfo` field parsing used by
/// search, explore, redirect-to-detail fallback, and `getBookDetail`.
abstract final class LegadoBookListParser {
  static Future<List<BookSearchItem>> extractBookListItems(
    LegadoProviderContext ctx, {
    required List<String> blocks,
    required bool reversed,
    required LegadoBookListRules rules,
    required String baseUrl,
    required LegadoEvalSession session,
    String? keyword,
    int page = 1,
    CancellationToken? cancelToken,
  }) async {
    final orderedBlocks = reversed
        ? blocks.reversed.toList(growable: false)
        : blocks;

    final items = <BookSearchItem>[];
    for (final block in orderedBlocks) {
      cancelToken?.throwIfCancelled();

      Future<String> evalField(String rule) {
        if (rule.trim().isEmpty) return Future<String>.value('');
        return ctx.evaluator.evaluateString(
          block,
          rule,
          baseUrl: baseUrl,
          keyword: keyword,
          page: page,
          session: session,
          cancelToken: cancelToken,
        );
      }

      final title = await evalField(rules.name);
      final rawBookUrl = rules.bookUrl.trim().isEmpty
          ? baseUrl
          : await evalField(rules.bookUrl);
      if (title.isEmpty || rawBookUrl.isEmpty) {
        continue;
      }

      final author = await evalField(rules.author);
      final rawCover = await evalField(rules.coverUrl);
      final coverUrl = rules.coverUrl.trim().isEmpty
          ? null
          : LegadoProviderContext.resolveOptional(rawCover, baseUrl);
      final intro = await evalField(rules.intro);
      final lastChapter = await evalField(rules.lastChapter);
      final rawKind = await evalField(rules.kind);
      final kind = rules.kind.trim().isEmpty
          ? null
          : LegadoProviderContext.nullableTrimmed(rawKind);

      items.add(
        BookSearchItem(
          sourceId: ctx.providerId,
          providerType: ctx.type,
          bookUrl: LegadoRuleEvaluator.resolveUrlSpec(rawBookUrl, baseUrl),
          title: title,
          author: author,
          coverUrl: coverUrl,
          intro: intro,
          latestChapterTitle: lastChapter,
          kind: kind,
        ),
      );
    }
    return items;
  }

  static Future<ExtractedBookInfoFields> evaluateBookInfoFields(
    LegadoProviderContext ctx, {
    required String rawBody,
    required String finalUrl,
    required LegadoBookInfoRule infoRule,
    required LegadoEvalSession session,
    required bool trimTitleAndAuthor,
    required bool trimTocUrl,
    CancellationToken? cancelToken,
  }) async {
    var infoInput = rawBody;
    if (infoRule.init.trim().isNotEmpty) {
      final initVal = await ctx.evaluator.evaluateInitRule(
        infoInput,
        infoRule.init,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (initVal.isNotEmpty) {
        infoInput = initVal;
      }
    }

    var title = infoRule.name.trim().isEmpty
        ? (trimTitleAndAuthor ? session.bookName.trim() : session.bookName)
        : await ctx.evaluator.evaluateString(
            infoInput,
            infoRule.name,
            baseUrl: finalUrl,
            session: session,
            cancelToken: cancelToken,
          );
    if (trimTitleAndAuthor) title = title.trim();
    if (title.isEmpty && infoRule.name.trim().isEmpty && trimTitleAndAuthor) {
      title = session.bookName.trim();
    }
    if (title.isNotEmpty) {
      session.bookName = title;
    }

    var author = '';
    if (infoRule.author.trim().isNotEmpty) {
      author = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.author,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (trimTitleAndAuthor) author = author.trim();
      final fallbackAuthor = trimTitleAndAuthor
          ? session.bookAuthor.trim()
          : session.bookAuthor;
      if (author.isEmpty && fallbackAuthor.isNotEmpty) {
        author = fallbackAuthor;
      }
    } else {
      author = trimTitleAndAuthor
          ? session.bookAuthor.trim()
          : session.bookAuthor;
    }
    session.bookAuthor = author;

    String? kind;
    if (infoRule.kind.trim().isNotEmpty) {
      final rawKind = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.kind,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      kind =
          LegadoProviderContext.nullableTrimmed(rawKind) ??
          LegadoProviderContext.nullableTrimmed(session.bookKind);
    } else {
      kind = LegadoProviderContext.nullableTrimmed(session.bookKind);
    }
    session.bookKind = kind ?? '';

    var lastChapter = '';
    if (infoRule.lastChapter.trim().isNotEmpty) {
      lastChapter = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.lastChapter,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (lastChapter.isEmpty && session.bookLastChapterName.isNotEmpty) {
        lastChapter = session.bookLastChapterName;
      }
    } else {
      lastChapter = session.bookLastChapterName;
    }
    session.bookLastChapterName = lastChapter;

    var intro = '';
    if (infoRule.intro.trim().isNotEmpty) {
      final rawIntro = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.intro,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      intro = LegadoProviderContext.postProcessHtmlIfNeeded(
        rawIntro,
        infoRule.intro,
      );
      if (intro.isEmpty && session.bookIntro.isNotEmpty) {
        intro = session.bookIntro;
      }
    } else {
      intro = session.bookIntro;
    }
    session.bookIntro = intro;

    String? coverUrl;
    if (infoRule.coverUrl.trim().isNotEmpty) {
      final rawCover = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.coverUrl,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      coverUrl = LegadoProviderContext.resolveOptional(
        rawCover.trim().isNotEmpty ? rawCover : session.bookCoverUrl,
        finalUrl,
      );
    } else {
      coverUrl = LegadoProviderContext.resolveOptional(
        session.bookCoverUrl,
        finalUrl,
      );
    }
    session.bookCoverUrl = coverUrl ?? '';

    var rawTocUrl = '';
    if (infoRule.tocUrl.trim().isNotEmpty) {
      rawTocUrl = await ctx.evaluator.evaluateString(
        infoInput,
        infoRule.tocUrl,
        baseUrl: finalUrl,
        session: session,
        cancelToken: cancelToken,
      );
      if (trimTocUrl) rawTocUrl = rawTocUrl.trim();
      final fallbackToc = trimTocUrl ? session.tocUrl.trim() : session.tocUrl;
      if (rawTocUrl.isEmpty && fallbackToc.isNotEmpty) {
        rawTocUrl = fallbackToc;
      }
    } else {
      rawTocUrl = trimTocUrl ? session.tocUrl.trim() : session.tocUrl;
    }

    return (
      title: title,
      author: author,
      kind: kind,
      lastChapter: lastChapter,
      intro: intro,
      coverUrl: coverUrl,
      rawTocUrl: rawTocUrl,
      infoInput: infoInput,
    );
  }

  static Future<BookSearchItem?> tryExtractRedirectDetailSearchItem(
    LegadoProviderContext ctx, {
    required HttpFetchResult resp,
    required String keyword,
    required bool redirected,
    required LegadoEvalSession session,
    CancellationToken? cancelToken,
  }) async {
    final infoRule = ctx.source.ruleBookInfo;
    if (infoRule.webView) return null;
    if (infoRule.name.trim().isEmpty && infoRule.init.trim().isEmpty) {
      return null;
    }

    try {
      session.bookUrl = resp.finalUrl;
      final fields = await evaluateBookInfoFields(
        ctx,
        rawBody: resp.body,
        finalUrl: resp.finalUrl,
        infoRule: infoRule,
        session: session,
        trimTitleAndAuthor: true,
        trimTocUrl: true,
        cancelToken: cancelToken,
      );
      if (fields.title.isEmpty) return null;

      final matchedCondition =
          redirected ||
          (keyword.trim().isNotEmpty &&
              fields.title.contains(keyword.trim())) ||
          fields.rawTocUrl.isNotEmpty ||
          fields.author.isNotEmpty;
      if (!matchedCondition) return null;

      session.tocUrl = fields.rawTocUrl.isEmpty
          ? resp.finalUrl
          : LegadoRuleEvaluator.resolveUrlSpec(fields.rawTocUrl, resp.finalUrl);

      return BookSearchItem(
        sourceId: ctx.providerId,
        providerType: ctx.type,
        bookUrl: resp.finalUrl,
        title: fields.title,
        author: fields.author,
        coverUrl: fields.coverUrl,
        intro: fields.intro,
        latestChapterTitle: fields.lastChapter,
        kind: fields.kind,
      );
    } on JsExecutionFailure {
      return null;
    }
  }
}
