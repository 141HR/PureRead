import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../../domain/failures/app_failure.dart';
import 'epub_archive_guard.dart';
import 'epub_cover_extractor.dart';
import 'epub_models.dart';
import 'epub_opf_toc_parser.dart';
import 'epub_path_utils.dart';
import 'epub_xhtml_extractor.dart';
import 'epub_zip_archive_index.dart';

export 'epub_zip_archive_index.dart' show EpubZipArchiveIndex;

/// Pure-Dart, `Isolate.run`-safe EPUB 2/3 ZIP container & package parser.
///
/// Parses `META-INF/container.xml` with `.opf` scan fallback, OPF `<metadata>`,
/// `<manifest>`, `<spine>`, cover image extraction (`cover-image` /
/// `<meta name="cover">` / fallback), and ordered chapter resolution
/// (EPUB 3 NAV -> EPUB 2 NCX -> OPF `<spine>` fallback).
class EpubContainerParser {
  const EpubContainerParser();

  /// Parses an EPUB file at [filePath] inside a background [Isolate].
  Future<EpubParsedBook> parseFile(
    String filePath, {
    bool extractCover = true,
  }) {
    return Isolate.run(
      () => parseFileSync(filePath, extractCover: extractCover),
    );
  }

  /// Reads and extracts text for a single chapter [epubHref] inside a
  /// background [Isolate].
  Future<String> readChapterTextFromFile({
    required String filePath,
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    return Isolate.run(
      () => readChapterTextFromFileSync(
        filePath: filePath,
        epubHref: epubHref,
        stopFragment: stopFragment,
        stopFragments: stopFragments,
        extractImages: extractImages,
      ),
    );
  }

  /// Reads raw bytes for a single archive entry [archivePath] from the EPUB
  /// file at [filePath] inside a background [Isolate].
  Future<Uint8List?> readEntryBytesFromFile({
    required String filePath,
    required String archivePath,
  }) {
    return Isolate.run(
      () => readEntryBytesFromFileSync(
        filePath: filePath,
        archivePath: archivePath,
      ),
    );
  }

  /// Synchronous isolate-safe EPUB file parser using central-directory header
  /// indexing (`ZipDirectory.headers(..., files: false)`) and direct entry reads.
  static EpubParsedBook parseFileSync(
    String filePath, {
    bool extractCover = true,
  }) {
    return _runZipFileSync(
      filePath,
      step: 'detail',
      action: (index) {
        final fileHash = EpubPathUtils.computeFastFileHashSync(filePath);
        return parseFromZipIndex(
          index,
          fileHash: fileHash,
          fileSizeBytes: index.fileSize,
          extractCover: extractCover,
        );
      },
    );
  }

  /// Parses an EPUB container from a pre-indexed [EpubZipArchiveIndex] with an
  /// active [InputFileStream] bound via [EpubZipArchiveIndex.runWithStream].
  static EpubParsedBook parseFromZipIndex(
    EpubZipArchiveIndex index, {
    required String fileHash,
    int? fileSizeBytes,
    bool extractCover = true,
  }) {
    return _parseArchive(
      zipArchiveViewOf(index),
      filePath: index.filePath,
      fileSizeBytes: fileSizeBytes ?? index.fileSize,
      fileHash: fileHash,
      extractCover: extractCover,
    );
  }

  /// Parses an in-memory EPUB ZIP byte buffer.
  static EpubParsedBook parseBytes(
    Uint8List bytes, {
    String filePath = '',
    bool extractCover = true,
  }) {
    return _runMemoryArchive(
      bytes,
      step: 'detail',
      archiveErrorPrefix: 'Malformed or non-EPUB ZIP bytes',
      catchPackageErrors: true,
      action: (index) => _parseArchive(
        index,
        filePath: filePath,
        fileSizeBytes: bytes.length,
        fileHash: EpubPathUtils.computeFastBytesHash(bytes),
        extractCover: extractCover,
      ),
    );
  }

  /// Synchronous isolate-safe reader for a single chapter [epubHref] inside an
  /// EPUB file at [filePath].
  static String readChapterTextFromFileSync({
    required String filePath,
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    return _runZipFileSync(
      filePath,
      step: 'content',
      rule: epubHref,
      action: (index) => readChapterTextFromZipIndex(
        index,
        epubHref: epubHref,
        stopFragment: stopFragment,
        stopFragments: stopFragments,
        extractImages: extractImages,
      ),
    );
  }

  /// Extracts text for [epubHref] from a pre-indexed [EpubZipArchiveIndex]
  /// with an active stream attached via [EpubZipArchiveIndex.runWithStream].
  static String readChapterTextFromZipIndex(
    EpubZipArchiveIndex index, {
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    return _readChapterFromArchive(
      zipArchiveViewOf(index),
      epubHref: epubHref,
      stopFragment: stopFragment,
      stopFragments: stopFragments,
      extractImages: extractImages,
    );
  }

  /// Reads and extracts a single chapter [epubHref] from in-memory EPUB bytes.
  static String readChapterTextFromBytes(
    Uint8List epubBytes, {
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    return _runMemoryArchive(
      epubBytes,
      step: 'content',
      rule: epubHref,
      archiveErrorPrefix: 'Corrupted EPUB ZIP bytes while reading chapter',
      action: (index) => _readChapterFromArchive(
        index,
        epubHref: epubHref,
        stopFragment: stopFragment,
        stopFragments: stopFragments,
        extractImages: extractImages,
      ),
    );
  }

  /// Synchronous isolate-safe reader for a single archive entry [archivePath]
  /// inside an EPUB file at [filePath].
  static Uint8List? readEntryBytesFromFileSync({
    required String filePath,
    required String archivePath,
  }) {
    EpubArchiveSecurity.ensureReadableFileSync(filePath);
    if (archivePath.trim().isEmpty) return null;

    return _runZipFileSync(
      filePath,
      step: 'content',
      rule: archivePath,
      action: (index) => readEntryBytesFromZipIndex(
        index,
        archivePath: archivePath,
      ),
    );
  }

  /// Reads raw bytes for [archivePath] from a pre-indexed [EpubZipArchiveIndex]
  /// with an active stream attached via [EpubZipArchiveIndex.runWithStream].
  static Uint8List? readEntryBytesFromZipIndex(
    EpubZipArchiveIndex index, {
    required String archivePath,
  }) {
    final view = zipArchiveViewOf(index);
    final entry = _findEntryByArchivePath(view, archivePath);
    if (entry == null) return null;
    final bytes = entry.readBytesSafe();
    if (bytes != null && EpubCoverExtractor.isRasterImagePath(entry.normalizedPath)) {
      view.cacheInlineImageBytes(entry.normalizedPath, bytes);
    }
    return bytes;
  }

  /// Reads raw bytes for a single archive entry [archivePath] from in-memory
  /// EPUB bytes.
  static Uint8List? readEntryBytesFromBytes(
    Uint8List epubBytes, {
    required String archivePath,
  }) {
    if (archivePath.trim().isEmpty) return null;
    return _runMemoryArchive(
      epubBytes,
      step: 'content',
      rule: archivePath,
      archiveErrorPrefix: 'Corrupted EPUB ZIP bytes while reading asset',
      action: (index) {
        final entry = _findEntryByArchivePath(index, archivePath);
        if (entry == null) return null;
        return entry.readBytesSafe();
      },
    );
  }

  static T _runZipFileSync<T>(
    String filePath, {
    required String step,
    String? rule,
    required T Function(EpubZipArchiveIndex index) action,
  }) {
    EpubArchiveSecurity.ensureReadableFileSync(filePath);
    InputFileStream? input;
    try {
      final stat = File(filePath).statSync();
      input = InputFileStream(filePath);
      final index = EpubZipArchiveIndex.fromStream(
        input,
        filePath: filePath,
        fileSize: stat.size,
        modifiedMs: stat.modified.millisecondsSinceEpoch,
      );
      return index.runWithStream(input, () => action(index));
    } on AppFailure {
      rethrow;
    } on FileSystemException catch (e, st) {
      throw FileAccessFailure(
        message: 'Failed to read EPUB file: ${e.message}',
        filePath: filePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } catch (e, st) {
      final mapped = EpubArchiveSecurity.tryMapParseException(
        e,
        st,
        step: step,
        rule: rule,
      );
      if (mapped != null) throw mapped;
      rethrow;
    } finally {
      input?.closeSync();
    }
  }

  static T _runMemoryArchive<T>(
    Uint8List bytes, {
    required String step,
    String? rule,
    required String archiveErrorPrefix,
    bool catchPackageErrors = false,
    required T Function(EpubArchiveIndex index) action,
  }) {
    if (bytes.isEmpty) {
      throw SourceParseFailure(
        message: 'EPUB byte buffer is empty',
        step: step,
      );
    }
    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
      final index = MemoryEpubArchiveIndex.fromArchive(archive);
      return action(index);
    } on AppFailure {
      rethrow;
    } catch (e, st) {
      final mapped = EpubArchiveSecurity.tryMapParseException(
        e,
        st,
        step: step,
        rule: rule,
        archivePrefix: archiveErrorPrefix,
        rangePrefix: 'Truncated or corrupted EPUB ZIP bytes',
        includePackageErrors: catchPackageErrors,
      );
      if (mapped != null) throw mapped;
      rethrow;
    } finally {
      archive?.clearSync();
    }
  }

  static EpubArchiveEntry? _findEntryByArchivePath(
    EpubArchiveIndex index,
    String archivePath,
  ) {
    final trimmed = archivePath.trim();
    if (trimmed.isEmpty) return null;
    final rawNorm = EpubPathUtils.normalizeArchivePath(trimmed);
    final decodedNorm = EpubPathUtils.normalizeArchivePath(
      EpubPathUtils.safeUrlDecode(trimmed),
    );
    return index.findAny(<String>[rawNorm, decodedNorm]);
  }

  static String _readChapterFromArchive(
    EpubArchiveIndex index, {
    required String epubHref,
    String? stopFragment,
    List<String> stopFragments = const <String>[],
    bool extractImages = true,
  }) {
    final trimmedHref = epubHref.trim();
    if (trimmedHref.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB chapter href is empty',
        step: 'content',
      );
    }

    final split = EpubPathUtils.splitHref(trimmedHref);
    final rawPath = split.path;
    final decodedPath = EpubPathUtils.normalizeArchivePath(
      EpubPathUtils.safeUrlDecode(rawPath),
    );
    final rawNormPath = EpubPathUtils.normalizeArchivePath(rawPath);

    var entry = index.findAny(<String>[decodedPath, rawNormPath]);
    if (entry == null) {
      // Fallback: caller may have supplied an OPF-relative href; reuse cached
      // OPF path or locate OPF and resolve relative to its folder.
      final opfPath = index.cachedOpfPath ??
          EpubOpfTocParser.locateOpf(index, throwIfMissing: false)?.path;
      if (opfPath != null) {
        final resolved = EpubPathUtils.resolveHref(opfPath, rawPath);
        entry = index.findAny(<String>[
          resolved.archivePath,
          resolved.rawArchivePath,
        ]);
      }
    }

    if (entry == null) {
      throw SourceParseFailure(
        message: 'EPUB chapter entry not found: $decodedPath',
        step: 'content',
        rule: epubHref,
      );
    }

    final bytes = entry.readBytes();
    final chapterPath = entry.normalizedPath;

    return EpubXhtmlExtractor.extractText(
      bytes,
      fragment: split.fragment,
      stopFragment: stopFragment,
      stopFragments: stopFragments,
      onImage: !extractImages
          ? null
          : (rawSrc, alt) => EpubCoverExtractor.resolveInlineImageMarker(
              index: index,
              chapterPath: chapterPath,
              rawSrc: rawSrc,
              alt: alt,
            ),
    );
  }

  static EpubParsedBook _parseArchive(
    EpubArchiveIndex index, {
    required String filePath,
    required int fileSizeBytes,
    required String fileHash,
    required bool extractCover,
  }) {
    if (index.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB ZIP archive contains no files',
        step: 'detail',
      );
    }

    final pkg = EpubOpfTocParser.parsePackage(index);
    final cover = extractCover
        ? EpubCoverExtractor.extractCover(
            index: index,
            opfPath: pkg.opfPath,
            manifest: pkg.manifest,
            byId: pkg.byId,
            metaCoverId: pkg.coverId,
            guideEl: pkg.guideEl,
          )
        : null;

    return EpubParsedBook(
      filePath: filePath,
      fileSizeBytes: fileSizeBytes,
      fileHash: fileHash,
      opfPath: pkg.opfPath,
      metadata: pkg.metadata,
      manifest: List<EpubManifestItem>.unmodifiable(pkg.manifest),
      spine: List<EpubSpineItem>.unmodifiable(pkg.spine),
      chapters: List<EpubChapterEntry>.unmodifiable(pkg.chapters),
      cover: cover,
    );
  }
}
