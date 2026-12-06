import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../../domain/failures/app_failure.dart';
import '../../reader_engine/inline_image_marker.dart';
import 'epub_image_probe.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';
import 'epub_xhtml_extractor.dart';

/// Hard limits guarding against decompression bombs and pathological archives.
const int _kMaxArchiveEntries = 20000;
const int _kMaxEntryBytes = 128 * 1024 * 1024;
const int _kMaxTotalArchiveBytes = 1024 * 1024 * 1024;
const int _kMaxCachedInlineImageBytesTotal = 8 * 1024 * 1024;
const int _kMaxCachedSingleInlineImageBytes = 2 * 1024 * 1024;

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
      index._view,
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
    if (bytes.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB byte buffer is empty',
        step: 'detail',
      );
    }
    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
      final index = _MemoryArchiveIndex.fromArchive(archive);
      return _parseArchive(
        index,
        filePath: filePath,
        fileSizeBytes: bytes.length,
        fileHash: EpubPathUtils.computeFastBytesHash(bytes),
        extractCover: extractCover,
      );
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed or non-EPUB ZIP bytes: ${e.message}',
        step: 'detail',
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on XmlException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed XML in EPUB package: ${e.message}',
        step: 'detail',
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed EPUB byte payload: ${e.message}',
        step: 'detail',
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on RangeError catch (e, st) {
      throw SourceParseFailure(
        message: 'Truncated or corrupted EPUB ZIP bytes: $e',
        step: 'detail',
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      archive?.clearSync();
    }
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
      index._view,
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
    if (epubBytes.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB byte buffer is empty',
        step: 'content',
      );
    }
    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(epubBytes, verify: true);
      final index = _MemoryArchiveIndex.fromArchive(archive);
      return _readChapterFromArchive(
        index,
        epubHref: epubHref,
        stopFragment: stopFragment,
        stopFragments: stopFragments,
        extractImages: extractImages,
      );
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB ZIP bytes while reading chapter: ${e.message}',
        step: 'content',
        rule: epubHref,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      archive?.clearSync();
    }
  }

  /// Synchronous isolate-safe reader for a single archive entry [archivePath]
  /// inside an EPUB file at [filePath].
  static Uint8List? readEntryBytesFromFileSync({
    required String filePath,
    required String archivePath,
  }) {
    _ensureReadableFileSync(filePath);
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
    final entry = _findEntryByArchivePath(index._view, archivePath);
    if (entry == null) return null;
    final bytes = entry.readBytesSafe();
    if (bytes != null && _isRasterImagePath(entry.normalizedPath)) {
      index._view.cacheInlineImageBytes(entry.normalizedPath, bytes);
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
    if (epubBytes.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB byte buffer is empty',
        step: 'content',
      );
    }
    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(epubBytes, verify: true);
      final index = _MemoryArchiveIndex.fromArchive(archive);
      final entry = _findEntryByArchivePath(index, archivePath);
      if (entry == null) return null;
      return entry.readBytesSafe();
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB ZIP bytes while reading asset: ${e.message}',
        step: 'content',
        rule: archivePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      archive?.clearSync();
    }
  }

  static T _runZipFileSync<T>(
    String filePath, {
    required String step,
    String? rule,
    required T Function(EpubZipArchiveIndex index) action,
  }) {
    _ensureReadableFileSync(filePath);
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
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed or corrupted EPUB ZIP archive: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on XmlException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed XML in EPUB package: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Malformed EPUB archive payload: ${e.message}',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on RangeError catch (e, st) {
      throw SourceParseFailure(
        message: 'Truncated or corrupted EPUB ZIP structure: $e',
        step: step,
        rule: rule,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      input?.closeSync();
    }
  }

  static _EpubArchiveEntry? _findEntryByArchivePath(
    _EpubArchiveIndex index,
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

  static void _ensureReadableFileSync(String filePath) {
    try {
      final type = FileSystemEntity.typeSync(filePath);
      if (type == FileSystemEntityType.notFound) {
        throw FileAccessFailure(
          message: 'EPUB file does not exist: $filePath',
          filePath: filePath,
        );
      }
      if (type == FileSystemEntityType.directory) {
        throw FileAccessFailure(
          message: 'Expected an EPUB file but found a directory: $filePath',
          filePath: filePath,
        );
      }
    } on FileSystemException catch (e, st) {
      throw FileAccessFailure(
        message: 'Cannot access EPUB file: ${e.message}',
        filePath: filePath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    }
  }

  static String _readChapterFromArchive(
    _EpubArchiveIndex index, {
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
          _locateOpf(index, throwIfMissing: false)?.path;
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
          : (rawSrc, alt) {
              final trimmedSrc = rawSrc.trim();
              if (trimmedSrc.isEmpty ||
                  trimmedSrc.startsWith('#') ||
                  _isExternalImageUri(trimmedSrc)) {
                return null;
              }
              final resolved =
                  EpubPathUtils.resolveHref(chapterPath, trimmedSrc);
              final imgEntry = index.findAny(<String>[
                resolved.archivePath,
                resolved.rawArchivePath,
              ]);
              if (imgEntry == null) {
                return null;
              }
              final imgPath = imgEntry.normalizedPath;
              if (imgPath.toLowerCase().endsWith('.svg')) {
                return null;
              }
              final cachedProbe = index.getCachedImageProbe(imgPath);
              if (cachedProbe != null) {
                if (!cachedProbe.valid) return null;
                return InlineImageMarker.encode(
                  archivePath: imgPath,
                  width: cachedProbe.width,
                  height: cachedProbe.height,
                  alt: alt,
                );
              }
              final imgBytes = imgEntry.readBytesSafe();
              if (imgBytes == null || imgBytes.isEmpty) {
                index.cacheImageProbe(imgPath, valid: false);
                return null;
              }
              final dims = EpubImageProbe.probeDimensions(imgBytes);
              final width = dims?.width ?? 0;
              final height = dims?.height ?? 0;
              index.cacheImageProbe(
                imgPath,
                valid: true,
                width: width,
                height: height,
              );
              index.cacheInlineImageBytes(imgPath, imgBytes);
              return InlineImageMarker.encode(
                archivePath: imgPath,
                width: width,
                height: height,
                alt: alt,
              );
            },
    );
  }

  static EpubParsedBook _parseArchive(
    _EpubArchiveIndex index, {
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

    final opfResolved = _locateOpf(index, throwIfMissing: true)!;
    final opfPath = opfResolved.path;
    final opfDoc = opfResolved.document;
    final packageEl = opfDoc.rootElement;

    final metadataEl = _findFirstElement(packageEl, 'metadata');
    final metaParse = _parseMetadata(metadataEl);

    final manifestEl = _findFirstElement(packageEl, 'manifest');
    final manifestParse = _parseManifest(
      manifestEl,
      opfPath: opfPath,
      index: index,
    );

    final spineEl = _findFirstElement(packageEl, 'spine');
    if (spineEl == null) {
      throw const SourceParseFailure(
        message: 'EPUB OPF package is missing <spine>',
        step: 'toc',
      );
    }
    final spineTocId = spineEl.getAttribute('toc')?.trim();
    final spine = _parseSpine(spineEl, manifestParse.byId);
    if (spine.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB <spine> has no valid chapter references',
        step: 'toc',
      );
    }

    EpubCoverData? cover;
    if (extractCover) {
      final guideEl = _findFirstElement(packageEl, 'guide');
      cover = _extractCover(
        index: index,
        opfPath: opfPath,
        manifest: manifestParse.items,
        byId: manifestParse.byId,
        metaCoverId: metaParse.coverId,
        guideEl: guideEl,
      );
    }

    final chapters = _buildChapters(
      index: index,
      opfPath: opfPath,
      bookTitle: metaParse.metadata.title,
      manifest: manifestParse.items,
      byId: manifestParse.byId,
      spineTocId: spineTocId,
      spine: spine,
    );

    return EpubParsedBook(
      filePath: filePath,
      fileSizeBytes: fileSizeBytes,
      fileHash: fileHash,
      opfPath: opfPath,
      metadata: metaParse.metadata,
      manifest: List<EpubManifestItem>.unmodifiable(manifestParse.items),
      spine: List<EpubSpineItem>.unmodifiable(spine),
      chapters: List<EpubChapterEntry>.unmodifiable(chapters),
      cover: cover,
    );
  }

  static ({String path, XmlDocument document})? _locateOpf(
    _EpubArchiveIndex index, {
    required bool throwIfMissing,
  }) {
    final cachedPath = index.cachedOpfPath;
    if (cachedPath != null) {
      final cachedEntry = index.find(cachedPath);
      if (cachedEntry != null) {
        final parsed = _tryParseOpfEntry(cachedEntry);
        if (parsed != null) {
          return (path: cachedEntry.normalizedPath, document: parsed);
        }
      }
    }

    final containerEntry = index.find('META-INF/container.xml');
    if (containerEntry != null) {
      try {
        final containerXml = EpubXhtmlExtractor.decodeBytesToString(
          containerEntry.readBytes(),
        );
        final doc = XmlDocument.parse(containerXml);
        final rootfiles = doc
            .findAllElements('rootfile', namespaceUri: '*')
            .toList(growable: false);

        final orderedCandidates = <String>[];
        for (final rf in rootfiles) {
          final fullPath = rf.getAttribute('full-path')?.trim() ?? '';
          if (fullPath.isEmpty) continue;
          final mediaType =
              rf.getAttribute('media-type')?.trim().toLowerCase() ?? '';
          if (mediaType == 'application/oebps-package+xml' ||
              fullPath.toLowerCase().endsWith('.opf')) {
            orderedCandidates.insert(0, fullPath);
          } else {
            orderedCandidates.add(fullPath);
          }
        }

        for (final rawPath in orderedCandidates) {
          final decoded = EpubPathUtils.normalizeArchivePath(
            EpubPathUtils.safeUrlDecode(rawPath),
          );
          final rawNorm = EpubPathUtils.normalizeArchivePath(rawPath);
          final entry = index.findAny(<String>[decoded, rawNorm]);
          if (entry != null) {
            final parsedOpf = _tryParseOpfEntry(entry);
            if (parsedOpf != null) {
              index.cachedOpfPath = entry.normalizedPath;
              return (path: entry.normalizedPath, document: parsedOpf);
            }
          }
        }
      } on XmlException {
        // Fall back to scanning the ZIP for .opf files.
      } on SourceParseFailure {
        // Fall back to scanning the ZIP for .opf files.
      }
    }

    // Fallback scan for *.opf when container.xml is absent or malformed.
    final opfEntries = index.entries
        .where((e) => e.normalizedPath.toLowerCase().endsWith('.opf'))
        .toList(growable: false)
      ..sort((a, b) {
        final depthA = '/'.allMatches(a.normalizedPath).length;
        final depthB = '/'.allMatches(b.normalizedPath).length;
        if (depthA != depthB) return depthA.compareTo(depthB);
        if (a.normalizedPath.length != b.normalizedPath.length) {
          return a.normalizedPath.length.compareTo(b.normalizedPath.length);
        }
        return a.normalizedPath.compareTo(b.normalizedPath);
      });

    for (final entry in opfEntries) {
      final doc = _tryParseOpfEntry(entry);
      if (doc != null) {
        index.cachedOpfPath = entry.normalizedPath;
        return (path: entry.normalizedPath, document: doc);
      }
    }

    if (throwIfMissing) {
      throw const SourceParseFailure(
        message: 'No valid OPF package found in EPUB archive',
        step: 'detail',
      );
    }
    return null;
  }

  static XmlDocument? _tryParseOpfEntry(_EpubArchiveEntry entry) {
    try {
      final xmlText = EpubXhtmlExtractor.decodeBytesToString(
        entry.readBytes(),
      );
      if (xmlText.trim().isEmpty) return null;
      final doc = XmlDocument.parse(xmlText);
      final rootName = doc.rootElement.localName.toLowerCase();
      if (rootName == 'package' ||
          _findFirstElement(doc.rootElement, 'manifest') != null ||
          _findFirstElement(doc.rootElement, 'spine') != null) {
        return doc;
      }
      return null;
    } on XmlException {
      return null;
    } on SourceParseFailure {
      return null;
    }
  }

  static ({EpubMetadata metadata, String? coverId}) _parseMetadata(
    XmlElement? metadataEl,
  ) {
    if (metadataEl == null) {
      return (metadata: const EpubMetadata(), coverId: null);
    }

    var title = '';
    for (final el in metadataEl.findAllElements('title', namespaceUri: '*')) {
      final candidate = EpubXhtmlExtractor.normalizeInlineText(el.innerText);
      if (candidate.isNotEmpty) {
        title = candidate;
        break;
      }
    }

    final authors = <String>[];
    for (final el in metadataEl.findAllElements('creator', namespaceUri: '*')) {
      final candidate = EpubXhtmlExtractor.normalizeInlineText(el.innerText);
      if (candidate.isNotEmpty && !authors.contains(candidate)) {
        authors.add(candidate);
      }
    }

    var description = '';
    for (final el in metadataEl.findAllElements(
      'description',
      namespaceUri: '*',
    )) {
      final rawDesc = el.innerText.trim();
      if (rawDesc.isEmpty) continue;
      if (RegExp(r'<[a-zA-Z/][^>]*>').hasMatch(rawDesc)) {
        description = EpubXhtmlExtractor.extractTextFromHtml(rawDesc);
      } else {
        description = rawDesc;
      }
      if (description.isNotEmpty) break;
    }

    var language = '';
    for (final el in metadataEl.findAllElements('language', namespaceUri: '*')) {
      final candidate = EpubXhtmlExtractor.normalizeInlineText(el.innerText);
      if (candidate.isNotEmpty) {
        language = candidate;
        break;
      }
    }

    var identifier = '';
    for (final el in metadataEl.findAllElements(
      'identifier',
      namespaceUri: '*',
    )) {
      final candidate = EpubXhtmlExtractor.normalizeInlineText(el.innerText);
      if (candidate.isNotEmpty) {
        identifier = candidate;
        break;
      }
    }

    String? coverId;
    for (final meta in metadataEl.findAllElements('meta', namespaceUri: '*')) {
      final name = meta.getAttribute('name')?.trim().toLowerCase();
      if (name == 'cover') {
        final content = meta.getAttribute('content')?.trim();
        if (content != null && content.isNotEmpty) {
          coverId = content;
          break;
        }
      }
    }

    return (
      metadata: EpubMetadata(
        title: title,
        author: authors.join(', '),
        description: description,
        language: language,
        identifier: identifier,
      ),
      coverId: coverId,
    );
  }

  static ({
    List<EpubManifestItem> items,
    Map<String, EpubManifestItem> byId,
    Map<String, EpubManifestItem> byArchivePath,
  }) _parseManifest(
    XmlElement? manifestEl, {
    required String opfPath,
    required _EpubArchiveIndex index,
  }) {
    final items = <EpubManifestItem>[];
    final byId = <String, EpubManifestItem>{};
    final byArchivePath = <String, EpubManifestItem>{};

    if (manifestEl == null) {
      return (items: items, byId: byId, byArchivePath: byArchivePath);
    }

    for (final el in manifestEl.findElements('item', namespaceUri: '*')) {
      final id = el.getAttribute('id')?.trim() ?? '';
      final rawHref = el.getAttribute('href')?.trim() ?? '';
      final mediaType = el.getAttribute('media-type')?.trim() ?? '';
      if (id.isEmpty || rawHref.isEmpty) continue;

      final propsRaw = el.getAttribute('properties')?.trim() ?? '';
      final properties = propsRaw.isEmpty
          ? const <String>[]
          : propsRaw
                .split(RegExp(r'\s+'))
                .where((s) => s.isNotEmpty)
                .toList(growable: false);

      final resolved = EpubPathUtils.resolveHref(opfPath, rawHref);
      final matchedEntry = index.findAny(<String>[
        resolved.archivePath,
        resolved.rawArchivePath,
      ]);
      final canonicalPath = matchedEntry?.normalizedPath ?? resolved.archivePath;

      final item = EpubManifestItem(
        id: id,
        archivePath: canonicalPath,
        rawHref: rawHref,
        mediaType: mediaType,
        properties: properties,
      );
      items.add(item);
      byId[id] = item;
      byArchivePath[canonicalPath] = item;
    }

    return (items: items, byId: byId, byArchivePath: byArchivePath);
  }

  static List<EpubSpineItem> _parseSpine(
    XmlElement spineEl,
    Map<String, EpubManifestItem> byId,
  ) {
    final spine = <EpubSpineItem>[];
    for (final itemref in spineEl.findElements('itemref', namespaceUri: '*')) {
      final idref = itemref.getAttribute('idref')?.trim() ?? '';
      if (idref.isEmpty) continue;
      final item = byId[idref];
      if (item == null) continue;
      final linearAttr =
          itemref.getAttribute('linear')?.trim().toLowerCase() ?? 'yes';
      spine.add(
        EpubSpineItem(
          idref: idref,
          manifestItem: item,
          linear: linearAttr != 'no',
        ),
      );
    }
    return spine;
  }

  static EpubCoverData? _extractCover({
    required _EpubArchiveIndex index,
    required String opfPath,
    required List<EpubManifestItem> manifest,
    required Map<String, EpubManifestItem> byId,
    required String? metaCoverId,
    required XmlElement? guideEl,
  }) {
    EpubManifestItem? candidateItem;

    // 1. EPUB 3 manifest item with properties="cover-image".
    for (final item in manifest) {
      if (item.hasProperty('cover-image')) {
        candidateItem = item;
        break;
      }
    }

    // 2. EPUB 2 <meta name="cover" content="id"/>.
    if (candidateItem == null && metaCoverId != null) {
      final byMetaId = byId[metaCoverId];
      if (byMetaId != null) {
        if (byMetaId.isImageLike) {
          candidateItem = byMetaId;
        } else if (byMetaId.isHtmlLike) {
          final htmlCover = _extractCoverFromHtmlEntry(
            index: index,
            htmlPath: byMetaId.archivePath,
          );
          if (htmlCover != null) return htmlCover;
        }
      }
      if (candidateItem == null && byMetaId == null) {
        final resolved = EpubPathUtils.resolveHref(opfPath, metaCoverId);
        for (final item in manifest) {
          if (item.isImageLike &&
              (item.rawHref == metaCoverId ||
                  item.archivePath == resolved.archivePath)) {
            candidateItem = item;
            break;
          }
        }
        if (candidateItem == null) {
          final directEntry = index.findAny(<String>[
            resolved.archivePath,
            resolved.rawArchivePath,
          ]);
          if (directEntry != null) {
            final ext = p.posix.extension(directEntry.normalizedPath).toLowerCase();
            if (_isDirectImageExtension(ext)) {
              return _coverFromEntry(directEntry, mediaType: null);
            }
          }
        }
      }
    }

    // 3. Fallback: manifest cover item id or href heuristics.
    if (candidateItem == null) {
      for (final item in manifest) {
        if (!item.isImageLike) continue;
        final idLower = item.id.toLowerCase();
        final baseLower = p.posix
            .basenameWithoutExtension(item.archivePath)
            .toLowerCase();
        if (idLower == 'cover' ||
            idLower == 'cover-image' ||
            baseLower == 'cover') {
          candidateItem = item;
          break;
        }
      }
    }

    if (candidateItem == null) {
      for (final item in manifest) {
        if (!item.isImageLike) continue;
        final idLower = item.id.toLowerCase();
        final pathLower = item.archivePath.toLowerCase();
        if (idLower.contains('cover') || pathLower.contains('cover')) {
          candidateItem = item;
          break;
        }
      }
    }

    // 4. Fallback: OPF <guide><reference type="cover" href="..."/>.
    if (candidateItem == null && guideEl != null) {
      for (final ref in guideEl.findElements('reference', namespaceUri: '*')) {
        final type = ref.getAttribute('type')?.trim().toLowerCase() ?? '';
        final href = ref.getAttribute('href')?.trim() ?? '';
        if (type == 'cover' && href.isNotEmpty) {
          final resolved = EpubPathUtils.resolveHref(opfPath, href);
          final entry = index.findAny(<String>[
            resolved.archivePath,
            resolved.rawArchivePath,
          ]);
          if (entry != null) {
            final ext = p.posix.extension(entry.normalizedPath).toLowerCase();
            if (_isDirectImageExtension(ext)) {
              return _coverFromEntry(entry, mediaType: null);
            }
            final htmlCover = _extractCoverFromHtmlEntry(
              index: index,
              htmlPath: entry.normalizedPath,
            );
            if (htmlCover != null) return htmlCover;
          }
        }
      }
    }

    if (candidateItem == null) return null;

    final coverEntry = index.find(candidateItem.archivePath);
    if (coverEntry != null) {
      return _coverFromEntry(coverEntry, mediaType: candidateItem.mediaType);
    }
    return null;
  }

  static EpubCoverData? _extractCoverFromHtmlEntry({
    required _EpubArchiveIndex index,
    required String htmlPath,
  }) {
    final entry = index.find(htmlPath);
    if (entry == null) return null;
    final bytes = entry.readBytesSafe();
    if (bytes == null || bytes.isEmpty) return null;
    final htmlText = EpubXhtmlExtractor.decodeBytesToString(bytes);
    final imgSrc = _extractFirstImageSrc(htmlText);
    if (imgSrc == null) return null;
    final imgResolved = EpubPathUtils.resolveHref(entry.normalizedPath, imgSrc);
    final imgEntry = index.findAny(<String>[
      imgResolved.archivePath,
      imgResolved.rawArchivePath,
    ]);
    if (imgEntry == null) return null;
    return _coverFromEntry(imgEntry, mediaType: null);
  }

  static EpubCoverData? _coverFromEntry(
    _EpubArchiveEntry entry, {
    required String? mediaType,
  }) {
    final bytes = entry.readBytesSafe();
    if (bytes == null || bytes.isEmpty) return null;
    final ext = EpubPathUtils.inferImageExtension(
      archivePath: entry.normalizedPath,
      mediaType: mediaType,
      bytes: bytes,
    );
    return EpubCoverData(
      bytes: bytes,
      extension: ext,
      archivePath: entry.normalizedPath,
      mediaType: mediaType,
    );
  }

  static String? _extractFirstImageSrc(String htmlText) {
    if (htmlText.trim().isEmpty) return null;
    final doc = html_parser.parse(htmlText);
    final img = doc.querySelector('img');
    final src = img?.attributes['src']?.trim();
    if (src != null && src.isNotEmpty) return src;
    final svgImg = doc.querySelector('image');
    if (svgImg != null) {
      for (final entry in svgImg.attributes.entries) {
        final key = entry.key.toString().toLowerCase();
        if (key == 'href' || key == 'xlink:href') {
          final val = entry.value.trim();
          if (val.isNotEmpty) return val;
        }
      }
    }
    return null;
  }

  static bool _isDirectImageExtension(String ext) {
    return ext == '.jpg' ||
        ext == '.jpeg' ||
        ext == '.png' ||
        ext == '.webp' ||
        ext == '.gif' ||
        ext == '.bmp';
  }

  static List<EpubChapterEntry> _buildChapters({
    required _EpubArchiveIndex index,
    required String opfPath,
    required String bookTitle,
    required List<EpubManifestItem> manifest,
    required Map<String, EpubManifestItem> byId,
    required String? spineTocId,
    required List<EpubSpineItem> spine,
  }) {
    // 1. Prefer EPUB 3 NAV (manifest item with properties="nav").
    for (final item in manifest) {
      if (!item.hasProperty('nav')) continue;
      final navEntry = index.find(item.archivePath);
      if (navEntry == null) continue;
      final navChapters = _parseNavChapters(
        navEntry: navEntry,
        opfPath: opfPath,
        index: index,
      );
      if (navChapters.isNotEmpty) {
        return navChapters;
      }
    }

    // 2. Fall back to EPUB 2 NCX (<spine toc="id"> or application/x-dtbncx+xml).
    EpubManifestItem? ncxItem;
    if (spineTocId != null && spineTocId.isNotEmpty) {
      ncxItem = byId[spineTocId];
    }
    if (ncxItem == null) {
      for (final item in manifest) {
        if (item.mediaType.toLowerCase() == 'application/x-dtbncx+xml' ||
            item.archivePath.toLowerCase().endsWith('.ncx')) {
          ncxItem = item;
          break;
        }
      }
    }
    if (ncxItem != null) {
      final ncxEntry = index.find(ncxItem.archivePath);
      if (ncxEntry != null) {
        final ncxChapters = _parseNcxChapters(
          ncxEntry: ncxEntry,
          opfPath: opfPath,
          index: index,
        );
        if (ncxChapters.isNotEmpty) {
          return ncxChapters;
        }
      }
    }

    // 3. Fall back to OPF <spine> <itemref> order.
    final linearItems = spine
        .where((item) => item.linear)
        .toList(growable: false);
    final selectedSpine = linearItems.isNotEmpty ? linearItems : spine;

    final chapters = <EpubChapterEntry>[];
    for (var i = 0; i < selectedSpine.length; i++) {
      final item = selectedSpine[i].manifestItem;
      final chapterTitle = _inferSpineChapterTitle(
        index: index,
        item: item,
        bookTitle: bookTitle,
        fallbackIndex: i,
      );
      chapters.add(
        EpubChapterEntry(
          chapterIndex: i,
          title: chapterTitle,
          epubHref: item.archivePath,
          archivePath: item.archivePath,
        ),
      );
    }
    return chapters;
  }

  static List<EpubChapterEntry> _parseNavChapters({
    required _EpubArchiveEntry navEntry,
    required String opfPath,
    required _EpubArchiveIndex index,
  }) {
    final bytes = navEntry.readBytesSafe();
    if (bytes == null || bytes.isEmpty) return const <EpubChapterEntry>[];

    final htmlText = EpubXhtmlExtractor.decodeBytesToString(bytes);
    final doc = html_parser.parse(htmlText);
    final tocNav = _findTocNavElement(doc);
    if (tocNav == null) return const <EpubChapterEntry>[];

    final chapters = <EpubChapterEntry>[];

    void walkListContainer(dom.Element container) {
      for (final child in container.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'li') {
          final anchor = _findDirectListItemAnchor(child);
          if (anchor != null) {
            final rawHref = anchor.attributes['href']?.trim() ?? '';
            if (rawHref.isNotEmpty && !_isExternalUri(rawHref)) {
              final resolved = _resolveTocHref(
                index: index,
                tocFilePath: navEntry.normalizedPath,
                opfPath: opfPath,
                rawHref: rawHref,
              );
              var title = EpubXhtmlExtractor.normalizeInlineText(anchor.text);
              if (title.isEmpty) {
                title =
                    anchor.attributes['title']?.trim() ??
                    anchor.querySelector('img')?.attributes['alt']?.trim() ??
                    '';
              }
              if (title.isEmpty) {
                title = 'Chapter ${chapters.length + 1}';
              }
              chapters.add(
                EpubChapterEntry(
                  chapterIndex: chapters.length,
                  title: title,
                  epubHref: resolved.epubHref,
                  archivePath: resolved.archivePath,
                  fragment: resolved.fragment,
                ),
              );
            }
          }
          for (final liChild in child.children) {
            final liChildTag = (liChild.localName ?? '').toLowerCase();
            if (liChildTag == 'ol' || liChildTag == 'ul') {
              walkListContainer(liChild);
            }
          }
        } else if (tag == 'ol' || tag == 'ul') {
          walkListContainer(child);
        }
      }
    }

    for (final child in tocNav.children) {
      final tag = (child.localName ?? '').toLowerCase();
      if (tag == 'ol' || tag == 'ul') {
        walkListContainer(child);
      }
    }
    if (chapters.isEmpty) {
      final fallbackList = tocNav.querySelector('ol, ul');
      if (fallbackList != null) {
        walkListContainer(fallbackList);
      }
    }
    return chapters;
  }

  static dom.Element? _findTocNavElement(dom.Document doc) {
    final navs = doc.querySelectorAll('nav');
    if (navs.isEmpty) return null;

    for (final nav in navs) {
      if (_navHasTypeToken(nav, 'toc') || _navHasRoleToken(nav, 'doc-toc')) {
        return nav;
      }
    }
    for (final nav in navs) {
      if (_navHasTypeToken(nav, 'landmarks') ||
          _navHasTypeToken(nav, 'page-list')) {
        continue;
      }
      final idOrClass =
          '${nav.id} ${nav.attributes['class'] ?? ''}'.toLowerCase();
      if (idOrClass.contains('toc')) {
        return nav;
      }
    }
    for (final nav in navs) {
      if (_navHasTypeToken(nav, 'landmarks') ||
          _navHasTypeToken(nav, 'page-list')) {
        continue;
      }
      if (nav.querySelector('a[href]') != null) {
        return nav;
      }
    }
    return null;
  }

  static bool _navHasTypeToken(dom.Element nav, String token) {
    for (final entry in nav.attributes.entries) {
      final key = entry.key.toString().toLowerCase();
      if (key == 'epub:type' || key.endsWith(':type') || key == 'type') {
        final tokens = entry.value
            .toLowerCase()
            .split(RegExp(r'\s+'))
            .where((s) => s.isNotEmpty);
        if (tokens.contains(token)) return true;
      }
    }
    return false;
  }

  static bool _navHasRoleToken(dom.Element nav, String token) {
    final role = nav.attributes['role']?.toLowerCase() ?? '';
    if (role.isEmpty) return false;
    return role.split(RegExp(r'\s+')).contains(token);
  }

  static dom.Element? _findDirectListItemAnchor(dom.Element li) {
    for (final child in li.children) {
      final tag = (child.localName ?? '').toLowerCase();
      if (tag == 'ol' || tag == 'ul') continue;
      if (tag == 'a') return child;
      final nested = child.querySelector('a');
      if (nested != null) return nested;
    }
    return null;
  }

  static List<EpubChapterEntry> _parseNcxChapters({
    required _EpubArchiveEntry ncxEntry,
    required String opfPath,
    required _EpubArchiveIndex index,
  }) {
    final bytes = ncxEntry.readBytesSafe();
    if (bytes == null || bytes.isEmpty) return const <EpubChapterEntry>[];

    final ncxText = EpubXhtmlExtractor.decodeBytesToString(bytes);
    try {
      final doc = XmlDocument.parse(ncxText);
      final navMap = doc
          .findAllElements('navMap', namespaceUri: '*')
          .firstOrNull;
      if (navMap == null) return const <EpubChapterEntry>[];

      final chapters = <EpubChapterEntry>[];

      void visitNavPoint(XmlElement navPoint) {
        var title = '';
        final navLabel = _findFirstElement(navPoint, 'navLabel');
        if (navLabel != null) {
          final textEl = _findFirstElement(navLabel, 'text');
          if (textEl != null) {
            title = EpubXhtmlExtractor.normalizeInlineText(textEl.innerText);
          }
        }

        final contentEl = _findFirstElement(navPoint, 'content');
        final rawSrc = contentEl?.getAttribute('src')?.trim() ?? '';
        if (rawSrc.isNotEmpty && !_isExternalUri(rawSrc)) {
          final resolved = _resolveTocHref(
            index: index,
            tocFilePath: ncxEntry.normalizedPath,
            opfPath: opfPath,
            rawHref: rawSrc,
          );
          chapters.add(
            EpubChapterEntry(
              chapterIndex: chapters.length,
              title: title.isNotEmpty ? title : 'Chapter ${chapters.length + 1}',
              epubHref: resolved.epubHref,
              archivePath: resolved.archivePath,
              fragment: resolved.fragment,
            ),
          );
        }

        for (final childPoint in navPoint.findElements(
          'navPoint',
          namespaceUri: '*',
        )) {
          visitNavPoint(childPoint);
        }
      }

      for (final point in navMap.findElements('navPoint', namespaceUri: '*')) {
        visitNavPoint(point);
      }
      return chapters;
    } on XmlException {
      return _parseLooseNcxHtmlFallback(
        ncxText: ncxText,
        ncxPath: ncxEntry.normalizedPath,
        opfPath: opfPath,
        index: index,
      );
    }
  }

  static List<EpubChapterEntry> _parseLooseNcxHtmlFallback({
    required String ncxText,
    required String ncxPath,
    required String opfPath,
    required _EpubArchiveIndex index,
  }) {
    final doc = html_parser.parse(ncxText);
    final navMap = doc.querySelector('navmap');
    if (navMap == null) return const <EpubChapterEntry>[];

    final chapters = <EpubChapterEntry>[];

    void visitNavPoint(dom.Element navPoint) {
      String title = '';
      String rawSrc = '';
      for (final child in navPoint.children) {
        final tag = (child.localName ?? '').toLowerCase();
        if (tag == 'navlabel') {
          final textEl = child.querySelector('text');
          title = EpubXhtmlExtractor.normalizeInlineText(
            textEl?.text ?? child.text,
          );
        } else if (tag == 'content') {
          rawSrc = child.attributes['src']?.trim() ?? '';
        }
      }

      if (rawSrc.isNotEmpty && !_isExternalUri(rawSrc)) {
        final resolved = _resolveTocHref(
          index: index,
          tocFilePath: ncxPath,
          opfPath: opfPath,
          rawHref: rawSrc,
        );
        chapters.add(
          EpubChapterEntry(
            chapterIndex: chapters.length,
            title: title.isNotEmpty ? title : 'Chapter ${chapters.length + 1}',
            epubHref: resolved.epubHref,
            archivePath: resolved.archivePath,
            fragment: resolved.fragment,
          ),
        );
      }

      for (final child in navPoint.children) {
        if ((child.localName ?? '').toLowerCase() == 'navpoint') {
          visitNavPoint(child);
        }
      }
    }

    for (final child in navMap.children) {
      if ((child.localName ?? '').toLowerCase() == 'navpoint') {
        visitNavPoint(child);
      }
    }
    return chapters;
  }

  static ({String archivePath, String? fragment, String epubHref})
  _resolveTocHref({
    required _EpubArchiveIndex index,
    required String tocFilePath,
    required String opfPath,
    required String rawHref,
  }) {
    final primary = EpubPathUtils.resolveHref(tocFilePath, rawHref);
    final primaryMatch = index.findAny(<String>[
      primary.archivePath,
      primary.rawArchivePath,
    ]);
    if (primaryMatch != null) {
      final path = primaryMatch.normalizedPath;
      final frag = primary.fragment;
      return (
        archivePath: path,
        fragment: frag,
        epubHref: (frag != null && frag.isNotEmpty) ? '$path#$frag' : path,
      );
    }

    if (opfPath.isNotEmpty) {
      final fallback = EpubPathUtils.resolveHref(opfPath, rawHref);
      final fallbackMatch = index.findAny(<String>[
        fallback.archivePath,
        fallback.rawArchivePath,
      ]);
      if (fallbackMatch != null) {
        final path = fallbackMatch.normalizedPath;
        final frag = fallback.fragment;
        return (
          archivePath: path,
          fragment: frag,
          epubHref: (frag != null && frag.isNotEmpty) ? '$path#$frag' : path,
        );
      }
    }

    return (
      archivePath: primary.archivePath,
      fragment: primary.fragment,
      epubHref: primary.epubHref,
    );
  }

  static String _inferSpineChapterTitle({
    required _EpubArchiveIndex index,
    required EpubManifestItem item,
    required String bookTitle,
    required int fallbackIndex,
  }) {
    final entry = index.find(item.archivePath);
    if (entry != null && item.isHtmlLike) {
      final bytes = entry.readBytesSafe();
      if (bytes != null && bytes.isNotEmpty) {
        final htmlText = EpubXhtmlExtractor.decodeBytesToString(bytes);
        final titles = EpubXhtmlExtractor.extractDocumentTitles(htmlText);
        final heading = titles.heading;
        if (heading != null && heading.isNotEmpty && heading.length <= 120) {
          return heading;
        }
        final docTitle = titles.title;
        if (docTitle != null &&
            docTitle.isNotEmpty &&
            docTitle.length <= 120 &&
            docTitle != bookTitle) {
          return docTitle;
        }
      }
    }

    final stem = p.posix.basenameWithoutExtension(item.archivePath).trim();
    if (stem.isNotEmpty) return stem;
    return 'Chapter ${fallbackIndex + 1}';
  }

  static bool _isExternalUri(String rawHref) {
    final lower = rawHref.trim().toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('data:');
  }

  static bool _isExternalImageUri(String rawSrc) {
    final lower = rawSrc.trim().toLowerCase();
    return lower.startsWith('http:') ||
        lower.startsWith('https:') ||
        lower.startsWith('data:') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('blob:') ||
        lower.startsWith('about:');
  }

  static XmlElement? _findFirstElement(XmlElement parent, String localName) {
    for (final child in parent.findElements(localName, namespaceUri: '*')) {
      return child;
    }
    return null;
  }

  static bool _isRasterImagePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp');
  }
}

abstract interface class _EpubArchiveEntry {
  String get normalizedPath;
  Uint8List readBytes();
  Uint8List? readBytesSafe();
}

abstract class _EpubArchiveIndex {
  String? cachedOpfPath;
  final Map<String, ({bool valid, int width, int height})> _probedImages =
      <String, ({bool valid, int width, int height})>{};

  bool get isEmpty;
  Iterable<_EpubArchiveEntry> get entries;

  _EpubArchiveEntry? find(String path);
  _EpubArchiveEntry? findAny(Iterable<String> paths);

  ({bool valid, int width, int height})? getCachedImageProbe(
    String normalizedPath,
  ) => _probedImages[normalizedPath];

  void cacheImageProbe(
    String normalizedPath, {
    required bool valid,
    int width = 0,
    int height = 0,
  }) {
    _probedImages[normalizedPath] = (
      valid: valid,
      width: width,
      height: height,
    );
  }

  void cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {}
}

/// Security-validated central-directory index for an EPUB ZIP file on disk.
///
/// Built once via `ZipDirectory().headers(..., files: false)` without
/// constructing `Archive` / `ArchiveFile` wrappers or decompressing entries
/// upfront. Reused inside [EpubIsolateWorker] alongside pooled file access and
/// bounded inline-image dimension/byte caches.
class EpubZipArchiveIndex {
  EpubZipArchiveIndex._(
    this._exact,
    this._lower, {
    required this.filePath,
    required this.fileSize,
    required this.modifiedMs,
    required this.centralDirectoryOffset,
    this.maxCachedImageBytes = _kMaxCachedInlineImageBytesTotal,
  }) {
    _view = _ZipArchiveView(this);
  }

  factory EpubZipArchiveIndex.fromStream(
    InputFileStream input, {
    required String filePath,
    required int fileSize,
    required int modifiedMs,
    int maxCachedImageBytes = _kMaxCachedInlineImageBytesTotal,
  }) {
    final heldOrder = input.byteOrder;
    input.byteOrder = ByteOrder.littleEndian;
    try {
      final dir = ZipDirectory();
      final exact = <String, _ZipHeaderArchiveEntry>{};
      final lower = <String, _ZipHeaderArchiveEntry>{};

      var totalHeaders = 0;
      var totalDeclaredBytes = 0;

      for (final header in dir.headers(input, verify: true, files: false)) {
        totalHeaders++;
        if (totalHeaders > _kMaxArchiveEntries) {
          throw const SourceParseFailure(
            message:
                'EPUB archive exceeds the $_kMaxArchiveEntries entry limit',
            step: 'detail',
          );
        }

        if (_isForbiddenZipHeader(header)) {
          throw SourceParseFailure(
            message:
                'EPUB archive contains forbidden link or special entry: ${header.filename}',
            step: 'detail',
            rule: header.filename,
          );
        }

        _validateZipEntryName(header.filename);

        final mode = header.externalFileAttributes;
        final entryMode = mode >> 16;
        final isDirectory = header.filename.endsWith('/') ||
            header.filename.endsWith('\\') ||
            (header.versionMadeBy >> 8 == 0 && (mode & 0x10) != 0) ||
            (header.versionMadeBy >> 8 == 3 && (entryMode & 0xf000) == 0x4000);
        if (isDirectory) continue;

        if (header.uncompressedSize < 0 ||
            header.uncompressedSize > _kMaxEntryBytes) {
          throw SourceParseFailure(
            message:
                'EPUB entry exceeds the $_kMaxEntryBytes byte decompression limit: ${header.filename}',
            step: 'detail',
            rule: header.filename,
          );
        }
        if (header.uncompressedSize >
            _kMaxTotalArchiveBytes - totalDeclaredBytes) {
          throw const SourceParseFailure(
            message:
                'EPUB archive exceeds the $_kMaxTotalArchiveBytes cumulative byte limit',
            step: 'detail',
          );
        }
        totalDeclaredBytes += header.uncompressedSize;

        final normalized = EpubPathUtils.normalizeArchivePath(header.filename);
        if (normalized.isEmpty) continue;
        if (normalized.startsWith('__MACOSX/') || normalized == '__MACOSX') {
          continue;
        }

        final entry = _ZipHeaderArchiveEntry._(
          normalizedPath: normalized,
          header: header,
        );
        exact.remove(normalized);
        exact[normalized] = entry;
        lower[normalized.toLowerCase()] = entry;
      }

      if (dir.filePosition < 0) {
        throw ArchiveException('zip: end of central directory not found');
      }

      final index = EpubZipArchiveIndex._(
        exact,
        lower,
        filePath: filePath,
        fileSize: fileSize,
        modifiedMs: modifiedMs,
        centralDirectoryOffset: dir.centralDirectoryOffset,
        maxCachedImageBytes: maxCachedImageBytes,
      );
      for (final entry in exact.values) {
        entry._index = index;
      }
      return index;
    } finally {
      input.byteOrder = heldOrder;
    }
  }

  final String filePath;
  final int fileSize;
  final int modifiedMs;
  final int centralDirectoryOffset;
  final int maxCachedImageBytes;
  final Map<String, _ZipHeaderArchiveEntry> _exact;
  final Map<String, _ZipHeaderArchiveEntry> _lower;
  late final _ZipArchiveView _view;

  /// Optional cached fast file hash for repeated `parseFile` calls.
  String? cachedFileHash;

  /// Number of ZIP entry decompressions performed through this index.
  int entryDecompressionCount = 0;

  final Map<String, Uint8List> _inlineImageBytes = <String, Uint8List>{};
  int _cachedImageBytesTotal = 0;
  InputFileStream? _currentStream;

  /// Binds [input] for synchronous single-entry decompression inside [body].
  T runWithStream<T>(InputFileStream input, T Function() body) {
    final prev = _currentStream;
    _currentStream = input;
    try {
      return body();
    } finally {
      _currentStream = prev;
    }
  }

  void _cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {
    if (maxCachedImageBytes <= 0 ||
        bytes.isEmpty ||
        bytes.length > _kMaxCachedSingleInlineImageBytes ||
        bytes.length > maxCachedImageBytes) {
      return;
    }
    final existing = _inlineImageBytes.remove(normalizedPath);
    if (existing != null) {
      _cachedImageBytesTotal -= existing.length;
    }
    while (_cachedImageBytesTotal + bytes.length > maxCachedImageBytes &&
        _inlineImageBytes.isNotEmpty) {
      final oldestKey = _inlineImageBytes.keys.first;
      final evicted = _inlineImageBytes.remove(oldestKey);
      if (evicted != null) {
        _cachedImageBytesTotal -= evicted.length;
      }
    }
    _inlineImageBytes[normalizedPath] = bytes;
    _cachedImageBytesTotal += bytes.length;
  }

  Uint8List? _getCachedInlineImageBytes(String normalizedPath) {
    final hit = _inlineImageBytes.remove(normalizedPath);
    if (hit != null) {
      _inlineImageBytes[normalizedPath] = hit;
    }
    return hit;
  }

  Uint8List _readHeaderEntryBytes(_ZipHeaderArchiveEntry entry) {
    final cached = _getCachedInlineImageBytes(entry.normalizedPath);
    if (cached != null) {
      return cached;
    }
    final input = _currentStream;
    if (input == null) {
      throw StateError(
        'No active InputFileStream attached to EpubZipArchiveIndex',
      );
    }
    final header = entry.header;
    if (header.uncompressedSize < 0 ||
        header.uncompressedSize > _kMaxEntryBytes) {
      throw SourceParseFailure(
        message:
            'EPUB entry exceeds the decompression limit: ${entry.normalizedPath}',
        step: 'content',
        rule: entry.normalizedPath,
      );
    }
    if (header.localHeaderOffset < 0 ||
        header.localHeaderOffset >= centralDirectoryOffset) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": local header offset out of bounds',
        step: 'content',
        rule: entry.normalizedPath,
      );
    }

    final heldOrder = input.byteOrder;
    input.byteOrder = ByteOrder.littleEndian;
    try {
      final entryStream = input.subset(
        position: header.localHeaderOffset,
        length: centralDirectoryOffset - header.localHeaderOffset,
      );
      final zf = ZipFile(header)
        ..verify = true
        ..throwOnError = true;
      zf.read(entryStream, verify: true);

      if (zf.uncompressedSize < 0 || zf.uncompressedSize > _kMaxEntryBytes) {
        throw SourceParseFailure(
          message:
              'EPUB entry exceeds the decompression limit: ${entry.normalizedPath}',
          step: 'content',
          rule: entry.normalizedPath,
        );
      }

      final initialSize =
          (zf.uncompressedSize > 0 && zf.uncompressedSize <= 4 * 1024 * 1024)
              ? zf.uncompressedSize
              : null;
      final output = _BoundedMemoryOutputStream(
        maxBytes: _kMaxEntryBytes,
        entryPath: entry.normalizedPath,
        initialSize: initialSize,
      );
      entryDecompressionCount++;
      zf.decompress(output);
      return output.takeExactBytes();
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": ${e.message}',
        step: 'content',
        rule: entry.normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message:
            'Corrupted EPUB entry "${entry.normalizedPath}": ${e.message}',
        step: 'content',
        rule: entry.normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } finally {
      input.byteOrder = heldOrder;
    }
  }
}

class _ZipArchiveView extends _EpubArchiveIndex {
  _ZipArchiveView(this._owner);

  final EpubZipArchiveIndex _owner;

  @override
  bool get isEmpty => _owner._exact.isEmpty;

  @override
  Iterable<_EpubArchiveEntry> get entries => _owner._exact.values;

  @override
  _EpubArchiveEntry? find(String path) {
    final norm = EpubPathUtils.normalizeArchivePath(path);
    if (norm.isEmpty) return null;
    return _owner._exact[norm] ?? _owner._lower[norm.toLowerCase()];
  }

  @override
  _EpubArchiveEntry? findAny(Iterable<String> paths) {
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final exactHit = _owner._exact[norm];
      if (exactHit != null) return exactHit;
    }
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final lowerHit = _owner._lower[norm.toLowerCase()];
      if (lowerHit != null) return lowerHit;
    }
    return null;
  }

  @override
  void cacheInlineImageBytes(String normalizedPath, Uint8List bytes) {
    _owner._cacheInlineImageBytes(normalizedPath, bytes);
  }
}

class _ZipHeaderArchiveEntry implements _EpubArchiveEntry {
  _ZipHeaderArchiveEntry._({
    required this.normalizedPath,
    required this.header,
  });

  @override
  final String normalizedPath;
  final ZipFileHeader header;
  late EpubZipArchiveIndex _index;

  @override
  Uint8List readBytes() => _index._readHeaderEntryBytes(this);

  @override
  Uint8List? readBytesSafe() {
    if (header.uncompressedSize < 0 ||
        header.uncompressedSize > _kMaxEntryBytes) {
      return null;
    }
    try {
      return _index._readHeaderEntryBytes(this);
    } catch (_) {
      return null;
    }
  }
}

class _MemoryArchiveEntry implements _EpubArchiveEntry {
  const _MemoryArchiveEntry({
    required this.normalizedPath,
    required this.file,
  });

  @override
  final String normalizedPath;
  final ArchiveFile file;

  @override
  Uint8List readBytes() {
    if (file.size < 0 || file.size > _kMaxEntryBytes) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $normalizedPath',
        step: 'content',
        rule: normalizedPath,
      );
    }
    try {
      final initialSize =
          (file.size > 0 && file.size <= 4 * 1024 * 1024) ? file.size : null;
      final output = _BoundedMemoryOutputStream(
        maxBytes: _kMaxEntryBytes,
        entryPath: normalizedPath,
        initialSize: initialSize,
      );
      file.writeContent(output, freeMemory: false);
      return output.takeExactBytes();
    } on AppFailure {
      rethrow;
    } on ArchiveException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB entry "$normalizedPath": ${e.message}',
        step: 'content',
        rule: normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    } on FormatException catch (e, st) {
      throw SourceParseFailure(
        message: 'Corrupted EPUB entry "$normalizedPath": ${e.message}',
        step: 'content',
        rule: normalizedPath,
        cause: e.toString(),
        stackTrace: StackTrace.fromString(st.toString()),
      );
    }
  }

  @override
  Uint8List? readBytesSafe() {
    if (file.size < 0 || file.size > _kMaxEntryBytes) {
      return null;
    }
    try {
      return readBytes();
    } catch (_) {
      return null;
    }
  }
}

class _MemoryArchiveIndex extends _EpubArchiveIndex {
  _MemoryArchiveIndex._(this._exact, this._lower);

  factory _MemoryArchiveIndex.fromArchive(Archive archive) {
    final exact = <String, _MemoryArchiveEntry>{};
    final lower = <String, _MemoryArchiveEntry>{};
    var totalHeaders = 0;
    var totalDeclaredBytes = 0;

    for (final file in archive.files) {
      totalHeaders++;
      if (totalHeaders > _kMaxArchiveEntries) {
        throw const SourceParseFailure(
          message: 'EPUB archive exceeds the $_kMaxArchiveEntries entry limit',
          step: 'detail',
        );
      }
      if (file.isSymbolicLink ||
          file.isHardLink ||
          _isForbiddenArchiveMode(file.mode)) {
        throw SourceParseFailure(
          message:
              'EPUB archive contains forbidden link or special entry: ${file.name}',
          step: 'detail',
          rule: file.name,
        );
      }
      _validateZipEntryName(file.name);
      if (!file.isFile) continue;

      if (file.size < 0 || file.size > _kMaxEntryBytes) {
        throw SourceParseFailure(
          message:
              'EPUB entry exceeds the $_kMaxEntryBytes byte decompression limit: ${file.name}',
          step: 'detail',
          rule: file.name,
        );
      }
      if (file.size > _kMaxTotalArchiveBytes - totalDeclaredBytes) {
        throw const SourceParseFailure(
          message:
              'EPUB archive exceeds the $_kMaxTotalArchiveBytes cumulative byte limit',
          step: 'detail',
        );
      }
      totalDeclaredBytes += file.size;

      final normalized = EpubPathUtils.normalizeArchivePath(file.name);
      if (normalized.isEmpty) continue;
      if (normalized.startsWith('__MACOSX/') || normalized == '__MACOSX') {
        continue;
      }
      final entry = _MemoryArchiveEntry(
        normalizedPath: normalized,
        file: file,
      );
      exact.remove(normalized);
      exact[normalized] = entry;
      lower[normalized.toLowerCase()] = entry;
    }

    return _MemoryArchiveIndex._(exact, lower);
  }

  final Map<String, _MemoryArchiveEntry> _exact;
  final Map<String, _MemoryArchiveEntry> _lower;

  @override
  bool get isEmpty => _exact.isEmpty;

  @override
  Iterable<_EpubArchiveEntry> get entries => _exact.values;

  @override
  _EpubArchiveEntry? find(String path) {
    final norm = EpubPathUtils.normalizeArchivePath(path);
    if (norm.isEmpty) return null;
    return _exact[norm] ?? _lower[norm.toLowerCase()];
  }

  @override
  _EpubArchiveEntry? findAny(Iterable<String> paths) {
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final exactHit = _exact[norm];
      if (exactHit != null) return exactHit;
    }
    for (final path in paths) {
      final norm = EpubPathUtils.normalizeArchivePath(path);
      if (norm.isEmpty) continue;
      final lowerHit = _lower[norm.toLowerCase()];
      if (lowerHit != null) return lowerHit;
    }
    return null;
  }
}

bool _isForbiddenZipHeader(ZipFileHeader header) {
  final hostOs = header.versionMadeBy >> 8;
  final entryMode = header.externalFileAttributes >> 16;
  if (_isForbiddenArchiveMode(entryMode)) {
    return true;
  }
  // Reject DOS/Windows reparse points (junctions / symlinks).
  if ((hostOs == 0 || hostOs == 10 || hostOs == 14) &&
      (header.externalFileAttributes & 0x0400) != 0) {
    return true;
  }
  return false;
}

bool _isForbiddenArchiveMode(int mode) {
  final fileType = mode & 0xf000;
  return fileType != 0 && fileType != 0x8000 && fileType != 0x4000;
}

void _validateZipEntryName(String rawName) {
  if (rawName.contains('\u0000')) {
    throw SourceParseFailure(
      message: 'EPUB archive entry contains NUL byte: $rawName',
      step: 'detail',
      rule: rawName,
    );
  }
  var trimmed = rawName.replaceAll('\\', '/').trim();
  if (trimmed.isEmpty) return;
  if (trimmed.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(trimmed)) {
    throw SourceParseFailure(
      message: 'EPUB archive entry uses forbidden absolute path: $rawName',
      step: 'detail',
      rule: rawName,
    );
  }
  while (trimmed.startsWith('./')) {
    trimmed = trimmed.substring(2);
  }
  if (trimmed.endsWith('/')) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  if (trimmed.isEmpty) return;
  for (final segment in trimmed.split('/')) {
    if (segment == '..') {
      throw SourceParseFailure(
        message: 'EPUB archive entry contains path traversal: $rawName',
        step: 'detail',
        rule: rawName,
      );
    }
  }
}

class _BoundedMemoryOutputStream extends OutputStream {
  _BoundedMemoryOutputStream({
    required this.maxBytes,
    required this.entryPath,
    int? initialSize,
  })  : _delegate = OutputMemoryStream(size: initialSize),
        super(byteOrder: ByteOrder.littleEndian);

  final int maxBytes;
  final String entryPath;
  final OutputMemoryStream _delegate;

  @override
  ByteOrder get byteOrder => _delegate.byteOrder;

  @override
  set byteOrder(ByteOrder value) => _delegate.byteOrder = value;

  @override
  int get length => _delegate.length;

  @override
  void clear() => _delegate.clear();

  @override
  void flush() => _delegate.flush();

  @override
  void reserve(int total) {
    if (total > maxBytes) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $entryPath',
        step: 'content',
        rule: entryPath,
      );
    }
    _delegate.reserve(total);
  }

  @override
  void writeByte(int value) {
    _ensureCanWrite(1);
    _delegate.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _ensureCanWrite(count);
    _delegate.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    _ensureCanWrite(end - start);
    _delegate.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    if (stream is InputDecodeStream) {
      final held = stream.position;
      final chunk = Uint8List(16 * 1024);
      try {
        while (!stream.isEOS) {
          final got = stream.readInto(chunk, 0, chunk.length);
          if (got <= 0) return;
          _ensureCanWrite(got);
          _delegate.writeBytes(chunk, length: got);
        }
      } finally {
        stream.setPosition(held);
      }
      return;
    }
    _ensureCanWrite(stream.length);
    _delegate.writeStream(stream);
  }

  @override
  void writeUint16(int value) {
    _ensureCanWrite(2);
    _delegate.writeUint16(value);
  }

  @override
  void writeUint32(int value) {
    _ensureCanWrite(4);
    _delegate.writeUint32(value);
  }

  @override
  void writeUint64(int value) {
    _ensureCanWrite(8);
    _delegate.writeUint64(value);
  }

  @override
  void writeBackReference(int distance, int count) {
    _ensureCanWrite(count);
    _delegate.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => _delegate.subset(start, end);

  Uint8List takeExactBytes() {
    final view = _delegate.getBytes();
    if (view.isEmpty) return Uint8List(0);
    if (view.buffer.lengthInBytes > view.length * 2 &&
        view.buffer.lengthInBytes > 4096) {
      return Uint8List.fromList(view);
    }
    return view;
  }

  void _ensureCanWrite(int count) {
    if (count <= 0) return;
    if (count > maxBytes - _delegate.length) {
      throw SourceParseFailure(
        message: 'EPUB entry exceeds the decompression limit: $entryPath',
        step: 'content',
        rule: entryPath,
      );
    }
  }
}
