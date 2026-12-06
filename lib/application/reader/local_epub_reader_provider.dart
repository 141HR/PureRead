import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/domain.dart';

export '../../domain/domain.dart'
    show LocalEpubChapterReader, LocalEpubImageReader;

/// Provides the active [LocalEpubChapterReader] implementation.
///
/// Overridden at app startup by `buildPureReadOverrides` with
/// `LocalEpubProvider.readChapterText`.
final localEpubChapterReaderProvider = Provider<LocalEpubChapterReader>((ref) {
  return (
    Book book,
    ChapterMeta chapter, {
    List<ChapterMeta>? chapters,
  }) async {
    throw FileAccessFailure(
      message: '本地 EPUB 读取引擎尚未装配，无法读取《${book.title}》${chapter.title}',
      filePath: book.localFilePath,
    );
  };
});

/// Provides the active [LocalEpubImageReader] implementation.
///
/// Overridden at app startup by `buildPureReadOverrides` with
/// `LocalEpubProvider.readImageBytes`.
final localEpubImageReaderProvider = Provider<LocalEpubImageReader>((ref) {
  return (Book book, String archivePath) async => null;
});
