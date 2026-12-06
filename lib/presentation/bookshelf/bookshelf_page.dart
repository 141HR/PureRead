import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/bookshelf/bookshelf_controller.dart';
import '../../application/bookshelf/bookshelf_state.dart';
import '../../domain/domain.dart';
import '../navigation/app_routes.dart';

part 'widgets/book_cover_art.dart';
part 'widgets/bookshelf_bars.dart';
part 'widgets/bookshelf_book_cards.dart';
part 'widgets/bookshelf_dialogs.dart';

/// Adaptive PureRead bookshelf supporting list/grid toggle, sorting, F1.3
/// custom group filtering & management, pinning, single/batch deletion with
/// optional chapter cache cleanup, cover art rendering, and unified local
/// TXT / EPUB import.
class BookshelfPage extends ConsumerStatefulWidget {
  const BookshelfPage({super.key});

  @override
  ConsumerState<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends ConsumerState<BookshelfPage> {
  bool _showSearch = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(bookshelfControllerProvider);
    final controller = ref.read(bookshelfControllerProvider.notifier);
    final theme = Theme.of(context);
    final books = state.filteredBooks;

    return Scaffold(
      appBar: state.isSelectionMode
          ? _buildSelectionAppBar(context, state, controller)
          : _buildDefaultAppBar(context, state, controller),
      body: Column(
        children: [
          if (state.isCheckingUpdates)
            const LinearProgressIndicator(minHeight: 2),
          if (state.isImporting)
            _ImportProgressBar(
              done: state.importDoneCount,
              total: state.importTotalCount,
            ),
          if (state.errorMessage != null ||
              state.importStatusMessage != null ||
              state.updateStatusMessage != null)
            _StatusBanner(
              errorMessage: state.errorMessage,
              statusMessage:
                  state.updateStatusMessage ?? state.importStatusMessage,
              onDismiss: controller.clearBanner,
            ),
          if (state.books.isNotEmpty || state.groups.isNotEmpty)
            _GroupFilterBar(
              state: state,
              onSelectGroup: controller.selectGroup,
              onCreateGroup: () => _showCreateGroupDialog(context, controller),
              onManageGroups: () =>
                  _showManageGroupsDialog(context, controller),
              onToggleSelectionMode: state.books.isNotEmpty
                  ? controller.toggleSelectionMode
                  : null,
            ),
          Expanded(
            child: _buildBody(context, theme, state, books, controller),
          ),
        ],
      ),
    );
  }

  AppBar _buildDefaultAppBar(
    BuildContext context,
    BookshelfState state,
    BookshelfController controller,
  ) {
    return AppBar(
      title: _showSearch
          ? TextField(
              controller: _searchController,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '搜索书名或作者...',
                border: InputBorder.none,
              ),
              onChanged: controller.setSearchQuery,
            )
          : Text(
              state.books.isEmpty ? '书架' : '书架 (${state.books.length})',
            ),
      actions: [
        if (state.books.isNotEmpty)
          IconButton(
            tooltip: _showSearch ? '关闭搜索' : '筛选书架',
            onPressed: () {
              setState(() {
                _showSearch = !_showSearch;
                if (!_showSearch) {
                  _searchController.clear();
                  controller.setSearchQuery('');
                }
              });
            },
            icon: Icon(_showSearch ? Icons.close : Icons.search),
          ),
        IconButton(
          tooltip: state.viewMode == BookshelfViewMode.grid
              ? '切换列表视图'
              : '切换网格视图',
          onPressed: controller.toggleViewMode,
          icon: Icon(
            state.viewMode == BookshelfViewMode.grid
                ? Icons.view_list_outlined
                : Icons.grid_view_outlined,
          ),
        ),
        PopupMenuButton<BookshelfSortMode>(
          tooltip: '排序方式',
          icon: const Icon(Icons.sort),
          initialValue: state.sortMode,
          onSelected: controller.setSortMode,
          itemBuilder: (context) => [
            _buildSortMenuItem(
              mode: BookshelfSortMode.recentRead,
              label: '最近阅读',
              current: state.sortMode,
            ),
            _buildSortMenuItem(
              mode: BookshelfSortMode.updatedAt,
              label: '更新时间',
              current: state.sortMode,
            ),
            _buildSortMenuItem(
              mode: BookshelfSortMode.title,
              label: '书名',
              current: state.sortMode,
            ),
          ],
        ),
        MediaQuery.sizeOf(context).width >= 600
            ? Tooltip(
                message: '检查更新',
                child: TextButton.icon(
                  onPressed: state.isCheckingUpdates
                      ? null
                      : controller.checkUpdates,
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text('检查更新'),
                ),
              )
            : IconButton(
                tooltip: '检查更新',
                onPressed: state.isCheckingUpdates
                    ? null
                    : controller.checkUpdates,
                icon: const Icon(Icons.sync),
              ),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: MediaQuery.sizeOf(context).width >= 520
              ? FilledButton.tonalIcon(
                  onPressed: state.isImporting
                      ? null
                      : controller.importLocalBookFiles,
                  icon: const Icon(Icons.file_upload_outlined, size: 18),
                  label: const Text('导入 TXT / EPUB'),
                )
              : IconButton(
                  tooltip: '导入 TXT / EPUB',
                  onPressed: state.isImporting
                      ? null
                      : controller.importLocalBookFiles,
                  icon: const Icon(Icons.file_upload_outlined),
                ),
        ),
      ],
    );
  }

  AppBar _buildSelectionAppBar(
    BuildContext context,
    BookshelfState state,
    BookshelfController controller,
  ) {
    final hasSelection = state.selectedBookIds.isNotEmpty;
    return AppBar(
      leading: IconButton(
        tooltip: '退出批量管理',
        onPressed: controller.clearSelection,
        icon: const Icon(Icons.close),
      ),
      title: Text('已选择 ${state.selectedBookIds.length} 本'),
      actions: [
        IconButton(
          tooltip: '全选',
          onPressed: controller.selectAllVisible,
          icon: const Icon(Icons.select_all),
        ),
        IconButton(
          tooltip: '批量移动分组',
          onPressed: !hasSelection
              ? null
              : () => _showMoveBooksToGroupDialog(
                    context,
                    controller,
                    state.groups,
                    state.selectedBookIds,
                  ),
          icon: const Icon(Icons.drive_file_move_outlined),
        ),
        IconButton(
          tooltip: '批量移除书籍',
          onPressed: !hasSelection
              ? null
              : () {
                  final selectedBooks = state.books
                      .where((b) => state.selectedBookIds.contains(b.id))
                      .toList(growable: false);
                  _confirmDeleteBooksDialog(
                    context,
                    selectedBooks,
                    controller,
                  );
                },
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
  }

  PopupMenuItem<BookshelfSortMode> _buildSortMenuItem({
    required BookshelfSortMode mode,
    required String label,
    required BookshelfSortMode current,
  }) {
    final selected = mode == current;
    return PopupMenuItem<BookshelfSortMode>(
      value: mode,
      child: Row(
        children: [
          Icon(
            selected ? Icons.check : Icons.circle_outlined,
            size: 16,
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Colors.transparent,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    BookshelfState state,
    List<Book> books,
    BookshelfController controller,
  ) {
    if (state.isLoading && state.books.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (state.books.isEmpty) {
      return _BookshelfEmptyView(
        onImportBooks:
            state.isImporting ? null : controller.importLocalBookFiles,
      );
    }

    if (books.isEmpty) {
      final hasQuery = state.searchQuery.trim().isNotEmpty;
      return Center(
        child: Text(
          hasQuery ? '未找到匹配“${state.searchQuery}”的书籍' : '该分组暂无书籍',
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    if (state.viewMode == BookshelfViewMode.grid) {
      return GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 190,
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 0.60,
        ),
        itemCount: books.length,
        itemBuilder: (context, index) {
          final book = books[index];
          final progress = state.progressByBookId[book.id];
          final isSelected = state.selectedBookIds.contains(book.id);
          return _BookGridCard(
            key: ValueKey<String>(book.id),
            book: book,
            progress: progress,
            isSelectionMode: state.isSelectionMode,
            isSelected: isSelected,
            onOpen: state.isSelectionMode
                ? () => controller.toggleBookSelection(book.id)
                : () => _openReader(context, book.id),
            onLongPress: () => controller.toggleBookSelection(book.id),
            onTogglePin: () => controller.togglePin(book.id),
            onMoveToGroup: () => _showMoveBooksToGroupDialog(
              context,
              controller,
              state.groups,
              <String>[book.id],
              currentGroupId: book.groupId,
            ),
            onDelete: () =>
                _confirmDeleteBooksDialog(context, <Book>[book], controller),
          );
        },
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      itemCount: books.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final book = books[index];
        final progress = state.progressByBookId[book.id];
        final isSelected = state.selectedBookIds.contains(book.id);
        return _BookListTile(
          key: ValueKey<String>(book.id),
          book: book,
          progress: progress,
          isSelectionMode: state.isSelectionMode,
          isSelected: isSelected,
          onOpen: state.isSelectionMode
              ? () => controller.toggleBookSelection(book.id)
              : () => _openReader(context, book.id),
          onLongPress: () => controller.toggleBookSelection(book.id),
          onTogglePin: () => controller.togglePin(book.id),
          onMoveToGroup: () => _showMoveBooksToGroupDialog(
            context,
            controller,
            state.groups,
            <String>[book.id],
            currentGroupId: book.groupId,
          ),
          onDelete: () =>
              _confirmDeleteBooksDialog(context, <Book>[book], controller),
        );
      },
    );
  }

  Future<void> _openReader(BuildContext context, String bookId) async {
    await context.push(AppRoutes.readerForBook(bookId));
    if (mounted) {
      await ref.read(bookshelfControllerProvider.notifier).refresh();
    }
  }
}
