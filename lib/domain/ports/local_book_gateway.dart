import 'dart:typed_data';

import '../entities/book.dart';
import '../entities/chapter.dart';

/// Gateway signature for importing a local `.txt` file into a [Book] and its
/// indexed [ChapterMeta] list.
typedef TxtBookImporter =
    Future<({Book book, List<ChapterMeta> chapters})> Function(
      String filePath, {
      String? forcedEncoding,
    });

/// Gateway signature for reading a single chapter's raw text from a local TXT
/// file.
typedef LocalTxtChapterReader =
    Future<String> Function(Book book, ChapterMeta chapter);

/// Gateway signature for importing a local `.epub` file into a [Book] and its
/// ordered [ChapterMeta] list (extracting and saving any cover image to disk).
typedef EpubBookImporter =
    Future<({Book book, List<ChapterMeta> chapters})> Function(
      String filePath,
    );

/// Gateway signature for reading a single chapter's plain text from a local
/// `.epub` book, optionally passing sibling [chapters] so `#fragment`
/// multi-anchor slicing stops cleanly before the next chapter anchor.
typedef LocalEpubChapterReader =
    Future<String> Function(
      Book book,
      ChapterMeta chapter, {
      List<ChapterMeta>? chapters,
    });

/// Gateway signature for reading raw bytes of an embedded EPUB resource (such as
/// an inline illustration) identified by its normalized POSIX [archivePath].
typedef LocalEpubImageReader =
    Future<Uint8List?> Function(Book book, String archivePath);
