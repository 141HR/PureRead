import '../entities/book.dart';

/// Gateway removing app-managed local book files (`imports/`) and cover
/// images (`covers/`) that are no longer referenced after book deletion.
abstract interface class BookFileStorageGateway {
  Future<void> cleanupDeletedBookFiles({
    required List<Book> deletedBooks,
    required Set<String> referencedPaths,
  });
}
