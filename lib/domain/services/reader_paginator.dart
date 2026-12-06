import '../value_objects/cancellation_token.dart';
import '../value_objects/page_slice.dart';
import '../value_objects/pagination_config.dart';

/// Immediate first-screen payload emitted around `priorityCharOffset` before
/// full-chapter incremental pagination completes.
class FirstScreenResult {
  const FirstScreenResult({
    required this.anchorPageIndex,
    required this.pages,
    required this.elapsedMicros,
    required this.isApproximateWindow,
  });

  final int anchorPageIndex;
  final List<PageSlice> pages;
  final int elapsedMicros;

  /// True when [pages] came from a local anchored slice (deep offset > 1,200)
  /// whose `pageIndex` values are relative to that local window rather than the
  /// chapter start.
  final bool isApproximateWindow;
}

/// Complete telemetry and slices returned by
/// [IncrementalReaderPaginator.paginateChapterIncremental].
class IncrementalPaginationResult {
  const IncrementalPaginationResult({
    required this.firstScreen,
    required this.allPages,
    required this.firstScreenMicros,
    required this.totalComputeMicros,
    required this.maxSliceMicros,
    required this.timeSliceCount,
  });

  final FirstScreenResult firstScreen;
  final List<PageSlice> allPages;
  final int firstScreenMicros;
  final int totalComputeMicros;
  final int maxSliceMicros;
  final int timeSliceCount;
}

/// Chapter pagination contract.
///
/// Implementations prioritize pages around [priorityCharOffset] for fast
/// initial rendering and incrementally complete remaining slices for the
/// chapter while preserving exact character conservation across slices.
abstract interface class ReaderPaginator {
  Future<List<PageSlice>> paginateChapter({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  });
}

/// Optional incremental/cached pagination capability for [ReaderPaginator]
/// implementations supporting priority first-screen callbacks and cooperative
/// [CancellationToken] cancellation.
abstract interface class IncrementalReaderPaginator implements ReaderPaginator {
  Future<IncrementalPaginationResult> paginateChapterIncremental({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
    bool? treatFirstLineAsTitle,
    void Function(FirstScreenResult firstScreen)? onFirstScreen,
    bool yieldBetweenSlices = true,
    CancellationToken? cancelToken,
    Future<void> Function()? yieldFrame,
  });
}

/// Compatibility alias for incremental/cached paginator consumers.
typedef CachedReaderPaginator = IncrementalReaderPaginator;
