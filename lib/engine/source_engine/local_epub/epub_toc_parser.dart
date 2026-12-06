import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'epub_archive_guard.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';
import 'epub_xhtml_extractor.dart';

/// Package-internal EPUB table-of-contents parser supporting EPUB 3 NAV,
/// EPUB 2 NCX (strict XML + loose HTML fallback), and OPF `<spine>` title
/// inference.
abstract final class EpubTocParser {
  /// Builds ordered chapter entries preferring EPUB 3 NAV, then EPUB 2 NCX,
  /// and finally OPF `<spine>` fallback.
  static List<EpubChapterEntry> buildChapters({
    required EpubArchiveIndex index,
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
      final navChapters = parseNavChapters(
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
        final ncxChapters = parseNcxChapters(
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

  /// Parses an EPUB 3 XHTML `<nav epub:type="toc">` document.
  static List<EpubChapterEntry> parseNavChapters({
    required EpubArchiveEntry navEntry,
    required String opfPath,
    required EpubArchiveIndex index,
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
            var title = EpubXhtmlExtractor.normalizeInlineText(anchor.text);
            if (title.isEmpty) {
              title =
                  anchor.attributes['title']?.trim() ??
                  anchor.querySelector('img')?.attributes['alt']?.trim() ??
                  '';
            }
            _appendChapterIfValid(
              chapters: chapters,
              index: index,
              tocFilePath: navEntry.normalizedPath,
              opfPath: opfPath,
              rawHref: rawHref,
              title: title,
            );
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

  /// Parses an EPUB 2 NCX document, falling back to a loose HTML parse if XML
  /// parsing fails.
  static List<EpubChapterEntry> parseNcxChapters({
    required EpubArchiveEntry ncxEntry,
    required String opfPath,
    required EpubArchiveIndex index,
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
        final navLabel = findFirstXmlElement(navPoint, 'navLabel');
        if (navLabel != null) {
          final textEl = findFirstXmlElement(navLabel, 'text');
          if (textEl != null) {
            title = EpubXhtmlExtractor.normalizeInlineText(textEl.innerText);
          }
        }

        final contentEl = findFirstXmlElement(navPoint, 'content');
        final rawSrc = contentEl?.getAttribute('src')?.trim() ?? '';
        _appendChapterIfValid(
          chapters: chapters,
          index: index,
          tocFilePath: ncxEntry.normalizedPath,
          opfPath: opfPath,
          rawHref: rawSrc,
          title: title,
        );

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

  static XmlElement? findFirstXmlElement(
    XmlElement parent,
    String localName,
  ) {
    for (final child in parent.findElements(localName, namespaceUri: '*')) {
      return child;
    }
    return null;
  }

  static void _appendChapterIfValid({
    required List<EpubChapterEntry> chapters,
    required EpubArchiveIndex index,
    required String tocFilePath,
    required String opfPath,
    required String rawHref,
    required String title,
  }) {
    if (rawHref.isEmpty || _isExternalUri(rawHref)) return;
    final resolved = _resolveTocHref(
      index: index,
      tocFilePath: tocFilePath,
      opfPath: opfPath,
      rawHref: rawHref,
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

  static List<EpubChapterEntry> _parseLooseNcxHtmlFallback({
    required String ncxText,
    required String ncxPath,
    required String opfPath,
    required EpubArchiveIndex index,
  }) {
    final doc = html_parser.parse(ncxText);
    final navMap = doc.querySelector('navmap');
    if (navMap == null) return const <EpubChapterEntry>[];

    final chapters = <EpubChapterEntry>[];

    void visitNavPoint(dom.Element navPoint) {
      var title = '';
      var rawSrc = '';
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

      _appendChapterIfValid(
        chapters: chapters,
        index: index,
        tocFilePath: ncxPath,
        opfPath: opfPath,
        rawHref: rawSrc,
        title: title,
      );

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
    required EpubArchiveIndex index,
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
    required EpubArchiveIndex index,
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
}
