import '../../../domain/entities/chapter.dart';
import 'epub_models.dart';
import 'epub_path_utils.dart';

/// Package-internal cached TOC/OPF index record held by [LocalEpubProvider].
class CachedEpubIndex {
  const CachedEpubIndex({
    required this.fileSize,
    required this.modifiedMs,
    required this.opfPath,
    required this.chapters,
    required this.knownArchivePaths,
  });

  final int fileSize;
  final int modifiedMs;
  final String opfPath;
  final List<EpubChapterEntry> chapters;
  final Set<String> knownArchivePaths;
}

/// Package-internal multi-anchor `#fragment` stop-marker resolution helpers.
abstract final class EpubFragmentResolver {
  static List<String> resolveStopFragmentsFromChapters({
    required List<ChapterMeta> chapters,
    required ChapterMeta chapter,
    required String epubHref,
  }) {
    final split = EpubPathUtils.splitHref(epubHref);
    final currentPath = EpubPathUtils.normalizeArchivePath(
      EpubPathUtils.safeUrlDecode(split.path),
    );
    return collectSubsequentFragmentsFromMeta(
      chapters: chapters,
      chapter: chapter,
      currentHref: epubHref,
      currentPath: currentPath,
      currentFrag: split.fragment,
    );
  }

  static List<String>? resolveDirectStopFragments({
    required String epubHref,
    required ChapterMeta? nextChapter,
    required List<ChapterMeta>? chapters,
    required ChapterMeta chapter,
    required String? explicitStopFragment,
  }) {
    if (explicitStopFragment != null &&
        explicitStopFragment.trim().isNotEmpty) {
      return <String>[explicitStopFragment.trim()];
    }

    final currentSplit = EpubPathUtils.splitHref(epubHref);
    final currentPath = EpubPathUtils.normalizeArchivePath(
      EpubPathUtils.safeUrlDecode(currentSplit.path),
    );
    final currentFrag = currentSplit.fragment;

    if (nextChapter != null) {
      final nextHref = nextChapter.epubHref?.trim();
      if (nextHref != null && nextHref.isNotEmpty) {
        final nextSplit = EpubPathUtils.splitHref(nextHref);
        final nextPath = EpubPathUtils.normalizeArchivePath(
          EpubPathUtils.safeUrlDecode(nextSplit.path),
        );
        if (nextPath.toLowerCase() == currentPath.toLowerCase() &&
            nextSplit.fragment != null &&
            nextSplit.fragment!.isNotEmpty &&
            nextSplit.fragment != currentFrag) {
          return <String>[nextSplit.fragment!];
        }
      }
      return const <String>[];
    }

    if (chapters != null && chapters.isNotEmpty) {
      return collectSubsequentFragmentsFromMeta(
        chapters: chapters,
        chapter: chapter,
        currentHref: epubHref,
        currentPath: currentPath,
        currentFrag: currentFrag,
      );
    }

    return null;
  }

  static List<String> resolveStopFragmentsFromCache({
    required CachedEpubIndex? cached,
    required ChapterMeta chapter,
    required String epubHref,
  }) {
    if (cached == null || cached.chapters.isEmpty) {
      return const <String>[];
    }

    final currentSplit = EpubPathUtils.splitHref(epubHref);
    final currentPath = EpubPathUtils.normalizeArchivePath(
      EpubPathUtils.safeUrlDecode(currentSplit.path),
    );
    final currentFrag = currentSplit.fragment;

    final resolvedCurrentPath = resolvePathAgainstOpf(
      currentPath,
      cached.opfPath,
      cached.knownArchivePaths,
    );
    final resolvedCurrentHref = (currentFrag != null && currentFrag.isNotEmpty)
        ? '$resolvedCurrentPath#$currentFrag'
        : resolvedCurrentPath;

    var idx = -1;
    if (chapter.chapterIndex >= 0 &&
        chapter.chapterIndex < cached.chapters.length) {
      final candidate = cached.chapters[chapter.chapterIndex];
      if (candidate.epubHref.toLowerCase() ==
          resolvedCurrentHref.toLowerCase()) {
        idx = chapter.chapterIndex;
      }
    }
    if (idx < 0) {
      for (var i = 0; i < cached.chapters.length; i++) {
        if (cached.chapters[i].epubHref.toLowerCase() ==
            resolvedCurrentHref.toLowerCase()) {
          idx = i;
          break;
        }
      }
    }
    if (idx < 0) {
      return const <String>[];
    }

    final stops = <String>[];
    for (var i = idx + 1; i < cached.chapters.length; i++) {
      final entry = cached.chapters[i];
      if (entry.archivePath.toLowerCase() !=
          resolvedCurrentPath.toLowerCase()) {
        continue;
      }
      final frag = entry.fragment;
      if (frag != null &&
          frag.isNotEmpty &&
          frag != currentFrag &&
          !stops.contains(frag)) {
        stops.add(frag);
      }
    }
    return stops;
  }

  static List<String> collectSubsequentFragmentsFromMeta({
    required List<ChapterMeta> chapters,
    required ChapterMeta chapter,
    required String currentHref,
    required String currentPath,
    required String? currentFrag,
  }) {
    var idx = -1;
    if (chapter.chapterIndex >= 0 && chapter.chapterIndex < chapters.length) {
      final candidate = chapters[chapter.chapterIndex];
      if (candidate.epubHref?.trim().toLowerCase() ==
          currentHref.toLowerCase()) {
        idx = chapter.chapterIndex;
      }
    }
    if (idx < 0) {
      for (var i = 0; i < chapters.length; i++) {
        if (chapters[i].epubHref?.trim().toLowerCase() ==
            currentHref.toLowerCase()) {
          idx = i;
          break;
        }
      }
    }
    if (idx < 0) return const <String>[];

    final stops = <String>[];
    for (var i = idx + 1; i < chapters.length; i++) {
      final nextHref = chapters[i].epubHref?.trim();
      if (nextHref == null || nextHref.isEmpty) continue;
      final split = EpubPathUtils.splitHref(nextHref);
      final nextPath = EpubPathUtils.normalizeArchivePath(
        EpubPathUtils.safeUrlDecode(split.path),
      );
      if (nextPath.toLowerCase() != currentPath.toLowerCase()) continue;
      final frag = split.fragment;
      if (frag != null &&
          frag.isNotEmpty &&
          frag != currentFrag &&
          !stops.contains(frag)) {
        stops.add(frag);
      }
    }
    return stops;
  }

  static String resolvePathAgainstOpf(
    String path,
    String opfPath,
    Set<String> knownArchivePaths,
  ) {
    final lower = path.toLowerCase();
    for (final known in knownArchivePaths) {
      if (known.toLowerCase() == lower) {
        return known;
      }
    }
    if (opfPath.isNotEmpty) {
      final candidate = EpubPathUtils.resolveHref(opfPath, path).archivePath;
      final candLower = candidate.toLowerCase();
      for (final known in knownArchivePaths) {
        if (known.toLowerCase() == candLower) {
          return known;
        }
      }
    }
    return path;
  }
}
