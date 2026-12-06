part of '../bookshelf_page.dart';

class _BookGridCard extends StatelessWidget {
  final Book book;
  final ReadingProgress? progress;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onOpen;
  final VoidCallback onLongPress;
  final VoidCallback onTogglePin;
  final VoidCallback onMoveToGroup;
  final VoidCallback onDelete;

  const _BookGridCard({
    super.key,
    required this.book,
    required this.progress,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onOpen,
    required this.onLongPress,
    required this.onTogglePin,
    required this.onMoveToGroup,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = (progress?.progressPercent ?? 0.0).clamp(0.0, 1.0);
    final chapterLabel = _chapterSubtitle(book, progress);

    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: isSelected
            ? BorderSide(color: theme.colorScheme.primary, width: 2)
            : BorderSide.none,
      ),
      child: InkWell(
        onTap: onOpen,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _BookCoverArt(book: book),
                  if (book.isPinned)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.push_pin,
                              size: 12,
                              color: theme.colorScheme.onPrimary,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              '置顶',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onPrimary,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (book.unreadCount > 0 && !isSelectionMode)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Badge(label: Text('${book.unreadCount}')),
                    ),
                  if (isSelectionMode)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: CircleAvatar(
                        radius: 12,
                        backgroundColor: isSelected
                            ? theme.colorScheme.primary
                            : Colors.black54,
                        child: Icon(
                          isSelected ? Icons.check : Icons.circle_outlined,
                          size: 15,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!isSelectionMode)
                        _BookActionMenu(
                          isPinned: book.isPinned,
                          onTogglePin: onTogglePin,
                          onMoveToGroup: onMoveToGroup,
                          onDelete: onDelete,
                        ),
                    ],
                  ),
                  Text(
                    chapterLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            value: percent,
                            minHeight: 3,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        progress == null
                            ? '未读'
                            : '${(percent * 100).toStringAsFixed(0)}%',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BookListTile extends StatelessWidget {
  final Book book;
  final ReadingProgress? progress;
  final bool isSelectionMode;
  final bool isSelected;
  final VoidCallback onOpen;
  final VoidCallback onLongPress;
  final VoidCallback onTogglePin;
  final VoidCallback onMoveToGroup;
  final VoidCallback onDelete;

  const _BookListTile({
    super.key,
    required this.book,
    required this.progress,
    required this.isSelectionMode,
    required this.isSelected,
    required this.onOpen,
    required this.onLongPress,
    required this.onTogglePin,
    required this.onMoveToGroup,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = (progress?.progressPercent ?? 0.0).clamp(0.0, 1.0);
    final subtitleText = _chapterSubtitle(book, progress);

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      selected: isSelected,
      onTap: onOpen,
      onLongPress: onLongPress,
      leading: SizedBox(
        width: 48,
        height: 68,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: _BookCoverArt(book: book, compact: true),
        ),
      ),
      title: Row(
        children: [
          if (book.isPinned) ...[
            Icon(Icons.push_pin, size: 15, color: theme.colorScheme.primary),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              book.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (book.unreadCount > 0 && !isSelectionMode) ...[
            const SizedBox(width: 8),
            Badge(label: Text('${book.unreadCount}')),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(
            book.author.isEmpty ? subtitleText : '${book.author} · $subtitleText',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            progress == null
                ? '尚未开始阅读 · 共 ${book.totalChapters} 章'
                : '已读 ${(percent * 100).toStringAsFixed(1)}% · 共 ${book.totalChapters} 章',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      trailing: isSelectionMode
          ? Checkbox(
              value: isSelected,
              onChanged: (_) => onOpen(),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: book.isPinned ? '取消置顶' : '置顶',
                  onPressed: onTogglePin,
                  icon: Icon(
                    book.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                    size: 20,
                  ),
                ),
                IconButton(
                  tooltip: '移动到分组',
                  onPressed: onMoveToGroup,
                  icon: const Icon(Icons.drive_file_move_outlined, size: 20),
                ),
                IconButton(
                  tooltip: '删除书籍',
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline, size: 20),
                ),
              ],
            ),
    );
  }
}

class _BookActionMenu extends StatelessWidget {
  final bool isPinned;
  final VoidCallback onTogglePin;
  final VoidCallback onMoveToGroup;
  final VoidCallback onDelete;

  const _BookActionMenu({
    required this.isPinned,
    required this.onTogglePin,
    required this.onMoveToGroup,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      padding: EdgeInsets.zero,
      iconSize: 18,
      onSelected: (value) {
        if (value == 'pin') {
          onTogglePin();
        } else if (value == 'move_group') {
          onMoveToGroup();
        } else if (value == 'delete') {
          onDelete();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem<String>(
          value: 'pin',
          child: Text(isPinned ? '取消置顶' : '置顶书籍'),
        ),
        const PopupMenuItem<String>(
          value: 'move_group',
          child: Text('移动到分组'),
        ),
        const PopupMenuItem<String>(value: 'delete', child: Text('删除书籍')),
      ],
    );
  }
}

String _chapterSubtitle(Book book, ReadingProgress? progress) {
  if (progress != null && progress.chapterTitleSnapshot.isNotEmpty) {
    return progress.chapterTitleSnapshot;
  }
  if (book.lastChapterTitle.isNotEmpty) {
    return book.lastChapterTitle;
  }
  if (book.totalChapters > 0) {
    return '共 ${book.totalChapters} 章';
  }
  if (book.author.isNotEmpty) {
    return book.author;
  }
  return book.providerType == ProviderType.localEpub ? '本地 EPUB' : '本地文本';
}
