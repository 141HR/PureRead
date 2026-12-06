import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/explore/explore_controller.dart';
import '../../domain/domain.dart';
import '../navigation/app_routes.dart';
import '../search/online_book_detail_pane.dart';

part 'widgets/explore_cards.dart';
part 'widgets/explore_source_sidebar.dart';
part 'widgets/explore_workspace.dart';

/// Adaptive online source discovery and rankings workspace (发现与排行榜).
///
/// Selects between a 3-pane desktop layout (`maxWidth >= 1000`), a 2-pane
/// medium layout (`600 <= maxWidth < 1000`) with modal detail preview, and a
/// mobile drill-down layout (`maxWidth < 600`).
class ExplorePage extends ConsumerStatefulWidget {
  /// Optional callback invoked instead of `GoRouter.go(AppRoutes.sources)` when
  /// navigating to the source workbench in standalone widget tests.
  final VoidCallback? onNavigateToSources;

  const ExplorePage({super.key, this.onNavigateToSources});

  @override
  ConsumerState<ExplorePage> createState() => _ExplorePageState();
}

class _ExplorePageState extends ConsumerState<ExplorePage> {
  static const String _emptyDetailPlaceholder = '选择排行榜中的书籍查看详情与目录预览';
  static const double _desktopThreePaneBreakpoint = 1000.0;
  static const double _mediumTwoPaneBreakpoint = 600.0;
  static const double _scrollLoadMoreThreshold = 160.0;

  final TextEditingController _sourceFilterController = TextEditingController();
  final ScrollController _booksScrollController = ScrollController();

  bool _mobileShowDetail = false;
  bool _showMobileSourceFilter = false;
  bool _categoriesExpanded = true;

  @override
  void initState() {
    super.initState();
    _booksScrollController.addListener(_onBooksScroll);
    Future.microtask(() {
      if (!mounted) return;
      unawaited(
        ref.read(exploreControllerProvider.notifier).loadExploreSources(),
      );
    });
  }

  @override
  void dispose() {
    _booksScrollController.removeListener(_onBooksScroll);
    _booksScrollController.dispose();
    _sourceFilterController.dispose();
    super.dispose();
  }

  void _onBooksScroll() {
    if (!_booksScrollController.hasClients) return;
    final position = _booksScrollController.position;
    if (position.maxScrollExtent <= 0) return;
    if (position.pixels >= position.maxScrollExtent - _scrollLoadMoreThreshold) {
      unawaited(ref.read(exploreControllerProvider.notifier).loadNextPage());
    }
  }

  void _closeMobileDetail() {
    if (!_mobileShowDetail) return;
    setState(() {
      _mobileShowDetail = false;
    });
  }

  void _goToSources() {
    final override = widget.onNavigateToSources;
    if (override != null) {
      override();
      return;
    }
    GoRouter.maybeOf(context)?.go(AppRoutes.sources);
  }

  void _selectSource(String sourceId) {
    if (_mobileShowDetail) {
      setState(() {
        _mobileShowDetail = false;
      });
    }
    unawaited(
      ref.read(exploreControllerProvider.notifier).selectSource(sourceId),
    );
  }

  void _selectCategory(ExploreCategory category) {
    if (category.isGroupHeader) return;
    if (_mobileShowDetail) {
      setState(() {
        _mobileShowDetail = false;
      });
    }
    unawaited(
      ref.read(exploreControllerProvider.notifier).selectCategory(category),
    );
  }

  void _onBookTap(
    BookSearchItem item, {
    required bool isMobile,
    required bool opensSheetOnTap,
  }) {
    unawaited(
      ref.read(exploreControllerProvider.notifier).selectBookForDetail(item),
    );
    if (isMobile) {
      setState(() {
        _mobileShowDetail = true;
      });
      return;
    }
    if (opensSheetOnTap) {
      unawaited(_showMediumDetailSheet());
    }
  }

  Future<void> _showMediumDetailSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final sheetHeight = MediaQuery.sizeOf(sheetContext).height * 0.84;
        return SizedBox(
          height: sheetHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '书籍详情与目录预览',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭详情',
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: OnlineBookDetailPane(
                  detailProvider: exploreBookDetailControllerProvider,
                  emptyPlaceholderText: _emptyDetailPlaceholder,
                  onOpenReader: ({int? initialChapterIndex}) async {
                    final detailController = ref.read(
                      exploreBookDetailControllerProvider.notifier,
                    );
                    final bookId = await detailController.prepareForReader(
                      initialChapterIndex: initialChapterIndex,
                    );
                    if (bookId == null) return;
                    if (sheetContext.mounted) {
                      Navigator.of(sheetContext).pop();
                    }
                    if (mounted) {
                      await _pushReader(bookId);
                    }
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openReader({int? initialChapterIndex}) async {
    final detailController = ref.read(
      exploreBookDetailControllerProvider.notifier,
    );
    final bookId = await detailController.prepareForReader(
      initialChapterIndex: initialChapterIndex,
    );
    if (bookId != null && mounted) {
      await _pushReader(bookId);
    }
  }

  Future<void> _pushReader(String bookId) async {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      await router.push(AppRoutes.readerForBook(bookId));
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final isMobile = maxWidth < _mediumTwoPaneBreakpoint;
        final isDesktopThreePane = maxWidth >= _desktopThreePaneBreakpoint;

        if (!isMobile) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('发现与排行榜'),
              actions: const [_ExploreRefreshSourcesAction()],
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _ExploreTopProgressBar(),
                const _ExploreErrorBannerSection(),
                Expanded(
                  child: _ExploreContentGate(
                    onGoToSources: _goToSources,
                    child: _buildMultiPaneBody(
                      isDesktopThreePane: isDesktopThreePane,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return _MobileExploreScaffold(
          mobileShowDetail: _mobileShowDetail,
          onCloseMobileDetail: _closeMobileDetail,
          onGoToSources: _goToSources,
          onOpenReader: _openReader,
          mobileContent: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ExploreMobileSourceStrip(
                filterController: _sourceFilterController,
                showFilter: _showMobileSourceFilter,
                onToggleFilter: () {
                  setState(() {
                    _showMobileSourceFilter = !_showMobileSourceFilter;
                  });
                },
                onSelectSource: _selectSource,
              ),
              const Divider(height: 1),
              Expanded(
                child: _ExploreRankingWorkspace(
                  categoriesExpanded: _categoriesExpanded,
                  onToggleCategoriesExpanded: () {
                    setState(() {
                      _categoriesExpanded = !_categoriesExpanded;
                    });
                  },
                  onSelectCategory: _selectCategory,
                  booksScrollController: _booksScrollController,
                  isMobile: true,
                  onBookTap: (item) => _onBookTap(
                    item,
                    isMobile: true,
                    opensSheetOnTap: false,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMultiPaneBody({required bool isDesktopThreePane}) {
    if (isDesktopThreePane) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 220,
            child: _ExploreSourceSidebar(
              filterController: _sourceFilterController,
              onSelectSource: _selectSource,
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: _ExploreRankingWorkspace(
              categoriesExpanded: _categoriesExpanded,
              onToggleCategoriesExpanded: () {
                setState(() {
                  _categoriesExpanded = !_categoriesExpanded;
                });
              },
              onSelectCategory: _selectCategory,
              booksScrollController: _booksScrollController,
              isMobile: false,
              onBookTap: (item) => _onBookTap(
                item,
                isMobile: false,
                opensSheetOnTap: false,
              ),
            ),
          ),
          const VerticalDivider(width: 1),
          SizedBox(
            width: 360,
            child: OnlineBookDetailPane(
              detailProvider: exploreBookDetailControllerProvider,
              onOpenReader: _openReader,
              emptyPlaceholderText: _emptyDetailPlaceholder,
            ),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 200,
          child: _ExploreSourceSidebar(
            filterController: _sourceFilterController,
            onSelectSource: _selectSource,
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: _ExploreRankingWorkspace(
            categoriesExpanded: _categoriesExpanded,
            onToggleCategoriesExpanded: () {
              setState(() {
                _categoriesExpanded = !_categoriesExpanded;
              });
            },
            onSelectCategory: _selectCategory,
            booksScrollController: _booksScrollController,
            isMobile: false,
            onBookTap: (item) => _onBookTap(
              item,
              isMobile: false,
              opensSheetOnTap: true,
            ),
          ),
        ),
      ],
    );
  }
}
