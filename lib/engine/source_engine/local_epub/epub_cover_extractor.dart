import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../reader_engine/inline_image_marker.dart';
import 'epub_archive_guard.dart';
import 'epub_image_probe.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';
import 'epub_xhtml_extractor.dart';

/// Package-internal EPUB cover image resolver and inline raster probe helper.
abstract final class EpubCoverExtractor {
  static const Set<String> _rasterExtensions = <String>{
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.bmp',
  };

  /// Resolves and extracts the book cover from EPUB 3 `cover-image` manifest
  /// property, EPUB 2 `<meta name="cover">`, manifest id/path heuristics, or
  /// `<guide><reference type="cover">`, including HTML wrapper fallback.
  static EpubCoverData? extractCover({
    required EpubArchiveIndex index,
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
            final ext = p.posix
                .extension(directEntry.normalizedPath)
                .toLowerCase();
            if (isDirectImageExtension(ext)) {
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
            if (isDirectImageExtension(ext)) {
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

  /// Resolves an inline chapter image reference against [index], probes raster
  /// dimensions (caching both probe metadata and bounded bytes), and encodes an
  /// [InlineImageMarker].
  static String? resolveInlineImageMarker({
    required EpubArchiveIndex index,
    required String chapterPath,
    required String rawSrc,
    required String alt,
  }) {
    final trimmedSrc = rawSrc.trim();
    if (trimmedSrc.isEmpty ||
        trimmedSrc.startsWith('#') ||
        isExternalImageUri(trimmedSrc)) {
      return null;
    }
    final resolved = EpubPathUtils.resolveHref(chapterPath, trimmedSrc);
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
  }

  /// Extracts the first `<img>` or `<svg><image>` source from [htmlText].
  static String? extractFirstImageSrc(String htmlText) {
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

  static bool isDirectImageExtension(String ext) =>
      _rasterExtensions.contains(ext.toLowerCase());

  static bool isRasterImagePath(String path) =>
      isDirectImageExtension(p.posix.extension(path));

  static bool isExternalImageUri(String rawSrc) {
    final lower = rawSrc.trim().toLowerCase();
    return lower.startsWith('http:') ||
        lower.startsWith('https:') ||
        lower.startsWith('data:') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('blob:') ||
        lower.startsWith('about:');
  }

  static EpubCoverData? _extractCoverFromHtmlEntry({
    required EpubArchiveIndex index,
    required String htmlPath,
  }) {
    final entry = index.find(htmlPath);
    if (entry == null) return null;
    final bytes = entry.readBytesSafe();
    if (bytes == null || bytes.isEmpty) return null;
    final htmlText = EpubXhtmlExtractor.decodeBytesToString(bytes);
    final imgSrc = extractFirstImageSrc(htmlText);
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
    EpubArchiveEntry entry, {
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
}
