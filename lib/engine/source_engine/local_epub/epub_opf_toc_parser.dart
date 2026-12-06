import 'package:xml/xml.dart';

import '../../../domain/failures/app_failure.dart';
import 'epub_archive_guard.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';
import 'epub_toc_parser.dart';
import 'epub_xhtml_extractor.dart';

/// Package-internal OPF package & table-of-contents parser.
///
/// Resolves `META-INF/container.xml` (with `.opf` directory scan fallback),
/// extracts `<metadata>`, `<manifest>`, and `<spine>`, and delegates ordered
/// NAV/NCX/spine chapter building to [EpubTocParser].
abstract final class EpubOpfTocParser {
  /// Parses the OPF package document (`<metadata>`, `<manifest>`, `<spine>`,
  /// optional `<guide>`) and resolves ordered TOC chapters.
  static ({
    String opfPath,
    EpubMetadata metadata,
    String? coverId,
    List<EpubManifestItem> manifest,
    Map<String, EpubManifestItem> byId,
    List<EpubSpineItem> spine,
    XmlElement? guideEl,
    List<EpubChapterEntry> chapters,
  }) parsePackage(EpubArchiveIndex index) {
    final opfResolved = locateOpf(index, throwIfMissing: true)!;
    final opfPath = opfResolved.path;
    final packageEl = opfResolved.document.rootElement;

    final metadataEl = findFirstElement(packageEl, 'metadata');
    final metaParse = parseMetadata(metadataEl);

    final manifestEl = findFirstElement(packageEl, 'manifest');
    final manifestParse = parseManifest(
      manifestEl,
      opfPath: opfPath,
      index: index,
    );

    final spineEl = findFirstElement(packageEl, 'spine');
    if (spineEl == null) {
      throw const SourceParseFailure(
        message: 'EPUB OPF package is missing <spine>',
        step: 'toc',
      );
    }
    final spineTocId = spineEl.getAttribute('toc')?.trim();
    final spine = parseSpine(spineEl, manifestParse.byId);
    if (spine.isEmpty) {
      throw const SourceParseFailure(
        message: 'EPUB <spine> has no valid chapter references',
        step: 'toc',
      );
    }

    final guideEl = findFirstElement(packageEl, 'guide');
    final chapters = buildChapters(
      index: index,
      opfPath: opfPath,
      bookTitle: metaParse.metadata.title,
      manifest: manifestParse.items,
      byId: manifestParse.byId,
      spineTocId: spineTocId,
      spine: spine,
    );

    return (
      opfPath: opfPath,
      metadata: metaParse.metadata,
      coverId: metaParse.coverId,
      manifest: manifestParse.items,
      byId: manifestParse.byId,
      spine: spine,
      guideEl: guideEl,
      chapters: chapters,
    );
  }

  /// Locates and parses the OPF package document from [index].
  static ({String path, XmlDocument document})? locateOpf(
    EpubArchiveIndex index, {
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

  /// Parses OPF `<metadata>` fields and optional EPUB 2 `<meta name="cover">`.
  static ({EpubMetadata metadata, String? coverId}) parseMetadata(
    XmlElement? metadataEl,
  ) {
    if (metadataEl == null) {
      return (metadata: const EpubMetadata(), coverId: null);
    }

    final title = _firstNormalizedElementText(metadataEl, 'title');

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

    final language = _firstNormalizedElementText(metadataEl, 'language');
    final identifier = _firstNormalizedElementText(metadataEl, 'identifier');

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

  /// Parses OPF `<manifest>` items resolved relative to [opfPath].
  static ({
    List<EpubManifestItem> items,
    Map<String, EpubManifestItem> byId,
    Map<String, EpubManifestItem> byArchivePath,
  }) parseManifest(
    XmlElement? manifestEl, {
    required String opfPath,
    required EpubArchiveIndex index,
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

  /// Parses OPF `<spine>` `<itemref>` references against [byId].
  static List<EpubSpineItem> parseSpine(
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

  /// Builds ordered TOC chapters (EPUB 3 NAV -> EPUB 2 NCX -> OPF `<spine>`).
  static List<EpubChapterEntry> buildChapters({
    required EpubArchiveIndex index,
    required String opfPath,
    required String bookTitle,
    required List<EpubManifestItem> manifest,
    required Map<String, EpubManifestItem> byId,
    required String? spineTocId,
    required List<EpubSpineItem> spine,
  }) => EpubTocParser.buildChapters(
    index: index,
    opfPath: opfPath,
    bookTitle: bookTitle,
    manifest: manifest,
    byId: byId,
    spineTocId: spineTocId,
    spine: spine,
  );

  static XmlElement? findFirstElement(XmlElement parent, String localName) =>
      EpubTocParser.findFirstXmlElement(parent, localName);

  static XmlDocument? _tryParseOpfEntry(EpubArchiveEntry entry) {
    try {
      final xmlText = EpubXhtmlExtractor.decodeBytesToString(
        entry.readBytes(),
      );
      if (xmlText.trim().isEmpty) return null;
      final doc = XmlDocument.parse(xmlText);
      final rootName = doc.rootElement.localName.toLowerCase();
      if (rootName == 'package' ||
          findFirstElement(doc.rootElement, 'manifest') != null ||
          findFirstElement(doc.rootElement, 'spine') != null) {
        return doc;
      }
      return null;
    } on XmlException {
      return null;
    } on SourceParseFailure {
      return null;
    }
  }

  static String _firstNormalizedElementText(
    XmlElement parent,
    String localName,
  ) {
    for (final el in parent.findAllElements(localName, namespaceUri: '*')) {
      final candidate = EpubXhtmlExtractor.normalizeInlineText(el.innerText);
      if (candidate.isNotEmpty) {
        return candidate;
      }
    }
    return '';
  }
}
