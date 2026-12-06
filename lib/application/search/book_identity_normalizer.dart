/// Normalizes book titles and authors into canonical comparison keys for
/// search aggregation and source switching.
abstract final class BookIdentityNormalizer {
  static final RegExp _whitespaceRe = RegExp(r'\s+');
  static final RegExp _authorPrefixRe = RegExp(r'^作者[:：]');
  static final RegExp _authorSuffixRe = RegExp(r'著$');

  /// Normalizes a book title (or search keyword) by stripping whitespace and
  /// Chinese guillemets (`《》`) and lowercasing.
  static String normalizeTitle(String raw) {
    return raw
        .trim()
        .replaceAll('《', '')
        .replaceAll('》', '')
        .replaceAll(_whitespaceRe, '')
        .toLowerCase();
  }

  /// Normalizes an author name by stripping whitespace, common `作者:`/`著`
  /// affixes, and lowercasing.
  static String normalizeAuthor(String raw) {
    var cleaned = raw.trim().replaceAll(_whitespaceRe, '');
    cleaned = cleaned.replaceFirst(_authorPrefixRe, '');
    cleaned = cleaned.replaceFirst(_authorSuffixRe, '');
    return cleaned.toLowerCase();
  }

  /// Builds a stable `title||author` aggregation key from [title] and
  /// [author].
  static String buildAggregationKey(String title, String author) {
    return '${normalizeTitle(title)}||${normalizeAuthor(author)}';
  }
}
