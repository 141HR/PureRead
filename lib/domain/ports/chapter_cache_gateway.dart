/// Gateway abstracting raw online chapter cache storage on disk
/// (`cache/chapters/{bookId}/{chapterIndex}.txt`).
abstract interface class ChapterCacheGateway {
  String buildCacheKey(String bookId, int chapterIndex);

  Future<String?> readChapterText(String bookId, int chapterIndex);

  Future<String> writeChapterText(
    String bookId,
    int chapterIndex,
    String rawText,
  );

  Future<void> deleteBookCache(String bookId);

  Future<int> getTotalCacheBytes();

  Future<void> clearAllCache();
}
