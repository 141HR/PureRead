/// Named application route paths.
abstract final class AppRoutes {
  static const bookshelf = '/bookshelf';
  static const explore = '/explore';
  static const search = '/search';
  static const sources = '/sources';
  static const settings = '/settings';
  static const reader = '/reader/:bookId';

  static String readerForBook(String bookId) =>
      '/reader/${Uri.encodeComponent(bookId)}';
}
