part of '../bookshelf_page.dart';

Future<void> _confirmDeleteBooksDialog(
  BuildContext context,
  List<Book> books,
  BookshelfController controller,
) async {
  if (books.isEmpty) return;
  var deleteCachedChapters = false;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        final prompt = books.length == 1
            ? '确定从书架移除《${books.single.title}》吗？'
            : '确定从书架移除选中的 ${books.length} 本书籍吗？';
        return AlertDialog(
          title: const Text('移除书籍'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(prompt),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: deleteCachedChapters,
                onChanged: (value) {
                  setDialogState(() {
                    deleteCachedChapters = value ?? false;
                  });
                },
                title: const Text('同时清理已缓存章节'),
                subtitle: const Text('仅清理本地缓存文本，不影响本地原文件'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('移除'),
            ),
          ],
        );
      },
    ),
  );
  if (confirmed == true) {
    await controller.deleteBooks(
      books.map((b) => b.id),
      deleteCachedChapters: deleteCachedChapters,
    );
  }
}

Future<BookGroup?> _showCreateGroupDialog(
  BuildContext context,
  BookshelfController controller,
) async {
  final groupName = await showDialog<String>(
    context: context,
    builder: (_) => const _GroupNameDialog(
      title: '新建分组',
      confirmLabel: '创建',
      hintText: '例如：追更中、完本、EPUB',
    ),
  );
  if (groupName == null || groupName.isEmpty) return null;
  return controller.createGroup(groupName);
}

Future<void> _showRenameGroupDialog(
  BuildContext context,
  BookshelfController controller,
  BookGroup group,
) async {
  final newName = await showDialog<String>(
    context: context,
    builder: (_) => _GroupNameDialog(
      title: '重命名分组',
      confirmLabel: '保存',
      initialName: group.name,
    ),
  );
  if (newName == null || newName.isEmpty) return;
  await controller.renameGroup(group.id, newName);
}

Future<void> _confirmDeleteGroup(
  BuildContext context,
  BookshelfController controller,
  BookGroup group,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('删除分组'),
      content: Text('确定删除分组“${group.name}”吗？该分组下的书籍将保留并转为未分组。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await controller.deleteGroup(group.id);
  }
}

Future<void> _showManageGroupsDialog(
  BuildContext context,
  BookshelfController controller,
) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => Consumer(
      builder: (context, dialogRef, _) {
        final latest = dialogRef.watch(bookshelfControllerProvider);
        return AlertDialog(
          title: const Text('管理分组'),
          content: SizedBox(
            width: 360,
            child: latest.groups.isEmpty
                ? const Text('暂无自定义分组，点击下方按钮新建。')
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final group in latest.groups)
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  group.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                tooltip: '重命名分组',
                                onPressed: () => _showRenameGroupDialog(
                                  context,
                                  controller,
                                  group,
                                ),
                                icon: const Icon(Icons.edit_outlined, size: 20),
                              ),
                              IconButton(
                                tooltip: '删除分组',
                                onPressed: () => _confirmDeleteGroup(
                                  context,
                                  controller,
                                  group,
                                ),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => _showCreateGroupDialog(context, controller),
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('新建分组'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('完成'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> _showMoveBooksToGroupDialog(
  BuildContext context,
  BookshelfController controller,
  List<BookGroup> groups,
  Iterable<String> bookIds, {
  String? currentGroupId,
}) async {
  final ids = bookIds.toList(growable: false);
  if (ids.isEmpty) return;

  final result = await showDialog<_MoveGroupChoice>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('移动到分组'),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: () => Navigator.of(
                  dialogContext,
                ).pop(const _MoveGroupChoice(groupId: null)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        currentGroupId == null
                            ? Icons.check
                            : Icons.folder_off_outlined,
                        size: 18,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(child: Text('未分组')),
                    ],
                  ),
                ),
              ),
              for (final group in groups)
                InkWell(
                  onTap: () => Navigator.of(
                    dialogContext,
                  ).pop(_MoveGroupChoice(groupId: group.id)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          currentGroupId == group.id
                              ? Icons.check
                              : Icons.folder_outlined,
                          size: 18,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            group.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const Divider(height: 16),
              InkWell(
                onTap: () => Navigator.of(
                  dialogContext,
                ).pop(const _MoveGroupChoice(createNew: true)),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                  child: Row(
                    children: [
                      Icon(Icons.create_new_folder_outlined, size: 18),
                      SizedBox(width: 12),
                      Expanded(child: Text('新建分组并移入')),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('取消'),
        ),
      ],
    ),
  );

  if (result == null || !context.mounted) return;
  if (result.createNew) {
    final created = await _showCreateGroupDialog(context, controller);
    if (created != null) {
      await controller.moveBooksToGroup(ids, created.id);
    }
    return;
  }
  await controller.moveBooksToGroup(ids, result.groupId);
}

class _MoveGroupChoice {
  final String? groupId;
  final bool createNew;

  const _MoveGroupChoice({this.groupId, this.createNew = false});
}

class _GroupNameDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String initialName;
  final String? hintText;

  const _GroupNameDialog({
    required this.title,
    required this.confirmLabel,
    this.initialName = '',
    this.hintText,
  });

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: '分组名称',
          hintText: widget.hintText,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
