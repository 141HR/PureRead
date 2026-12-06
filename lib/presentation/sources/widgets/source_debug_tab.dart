part of '../sources_page.dart';

class _SourceDebugTab extends ConsumerStatefulWidget {
  const _SourceDebugTab();

  @override
  ConsumerState<_SourceDebugTab> createState() => _SourceDebugTabState();
}

class _SourceDebugTabState extends ConsumerState<_SourceDebugTab> {
  final TextEditingController _keywordController = TextEditingController(
    text: '凡人修仙传',
  );

  @override
  void dispose() {
    _keywordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final availableSources = ref.watch(
      sourcesControllerProvider.select((s) => s.sources),
    );
    final debugState = ref.watch(sourceDebugControllerProvider);
    final debugController = ref.read(sourceDebugControllerProvider.notifier);
    final theme = Theme.of(context);

    final hasSelected =
        debugState.selectedSourceId != null &&
        availableSources.any((s) => s.id == debugState.selectedSourceId);
    final effectiveSourceId = hasSelected
        ? debugState.selectedSourceId
        : (availableSources.isNotEmpty ? availableSources.first.id : null);

    return LayoutBuilder(
      builder: (context, constraints) {
        final controlsPanel = _buildControlsAndSteps(
          theme: theme,
          sources: availableSources,
          effectiveSourceId: effectiveSourceId,
          debugState: debugState,
          debugController: debugController,
        );
        final inspectorPanel = _buildOutputInspector(
          theme: theme,
          debugState: debugState,
          debugController: debugController,
        );

        if (constraints.maxWidth >= kDesktopLayoutBreakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 440, child: controlsPanel),
              const VerticalDivider(width: 1),
              Expanded(child: inspectorPanel),
            ],
          );
        }

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _buildControlsHeader(
              theme: theme,
              sources: availableSources,
              effectiveSourceId: effectiveSourceId,
              debugState: debugState,
              debugController: debugController,
            ),
            const SizedBox(height: 12),
            ...DebugStepKind.values.map(
              (kind) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _StepTraceCard(report: debugState.steps[kind]!),
              ),
            ),
            const SizedBox(height: 8),
            _buildInspectorContents(
              theme: theme,
              debugState: debugState,
              debugController: debugController,
            ),
          ],
        );
      },
    );
  }

  Widget _buildControlsAndSteps({
    required ThemeData theme,
    required List<BookSource> sources,
    required String? effectiveSourceId,
    required SourceDebugState debugState,
    required SourceDebugController debugController,
  }) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildControlsHeader(
          theme: theme,
          sources: sources,
          effectiveSourceId: effectiveSourceId,
          debugState: debugState,
          debugController: debugController,
        ),
        const SizedBox(height: 14),
        ...DebugStepKind.values.map(
          (kind) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _StepTraceCard(report: debugState.steps[kind]!),
          ),
        ),
      ],
    );
  }

  Widget _buildControlsHeader({
    required ThemeData theme,
    required List<BookSource> sources,
    required String? effectiveSourceId,
    required SourceDebugState debugState,
    required SourceDebugController debugController,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: ValueKey<String?>('debug_src_$effectiveSourceId'),
          initialValue: effectiveSourceId,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: '选择调试书源',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          items: sources
              .map(
                (s) => DropdownMenuItem<String>(
                  value: s.id,
                  child: Text(s.name, overflow: TextOverflow.ellipsis),
                ),
              )
              .toList(growable: false),
          onChanged: debugController.selectSource,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _keywordController,
                decoration: const InputDecoration(
                  labelText: '测试搜索词',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: debugController.setKeyword,
              ),
            ),
            const SizedBox(width: 8),
            if (debugState.isRunning)
              OutlinedButton.icon(
                onPressed: debugController.cancelDebug,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('取消'),
              )
            else
              FilledButton.icon(
                onPressed: effectiveSourceId == null
                    ? null
                    : () => unawaited(
                        debugController.startDebug(
                          sourceId: effectiveSourceId,
                          keyword: _keywordController.text,
                        ),
                      ),
                icon: const Icon(Icons.play_arrow, size: 18),
                label: const Text('开始调试'),
              ),
          ],
        ),
        if (debugState.errorMessage != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              debugState.errorMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildOutputInspector({
    required ThemeData theme,
    required SourceDebugState debugState,
    required SourceDebugController debugController,
  }) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildInspectorContents(
          theme: theme,
          debugState: debugState,
          debugController: debugController,
        ),
      ],
    );
  }

  Widget _buildInspectorContents({
    required ThemeData theme,
    required SourceDebugState debugState,
    required SourceDebugController debugController,
  }) {
    final selectedChapterIdx = debugState.chapters.isEmpty
        ? 0
        : debugState.selectedChapterIndex.clamp(
            0,
            debugState.chapters.length - 1,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (debugState.chapters.isNotEmpty) ...[
          Row(
            children: [
              Text(
                '章节抽检 (${debugState.chapters.length} 章)',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<int>(
                  key: ValueKey<int>(selectedChapterIdx),
                  initialValue: selectedChapterIdx,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: debugState.chapters
                      .take(50)
                      .map(
                        (ch) => DropdownMenuItem<int>(
                          value: ch.chapterIndex,
                          child: Text(
                            ch.title,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: debugState.isRunning
                      ? null
                      : (idx) {
                          if (idx != null) {
                            unawaited(debugController.debugChapter(idx));
                          }
                        },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Card(
          elevation: 0.5,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '原始正文快照',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  debugState.rawContent?.rawText ?? '运行调试后将在此展示抓取到的原始正文。',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          elevation: 0.5,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '净化后正文预览 (ContentSanitizer)',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  debugState.sanitizedContent ?? '等待正文净化结果...',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _StepTraceCard extends StatelessWidget {
  final DebugStepReport report;

  const _StepTraceCard({required this.report});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = switch (report.step) {
      DebugStepKind.search => '1. 搜索 (search)',
      DebugStepKind.detail => '2. 详情 (detail)',
      DebugStepKind.toc => '3. 目录 (toc)',
      DebugStepKind.content => '4. 正文 (content)',
    };
    final statusLabel = switch (report.status) {
      DebugStepStatus.idle => '待执行',
      DebugStepStatus.running => '执行中',
      DebugStepStatus.success => '成功',
      DebugStepStatus.failed => '失败',
      DebugStepStatus.cancelled => '已取消',
      DebugStepStatus.skipped => '跳过',
    };
    final trace = report.trace;

    return Card(
      elevation: 0.5,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (trace?.httpStatus != null) ...[
                  _TagChip(
                    label: 'HTTP ${trace!.httpStatus}',
                    color: theme.colorScheme.secondaryContainer,
                  ),
                  const SizedBox(width: 6),
                ],
                if (trace != null) ...[
                  Text(
                    '${trace.elapsedMs}ms',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                _TagChip(
                  label: statusLabel,
                  color: switch (report.status) {
                    DebugStepStatus.success =>
                      theme.colorScheme.primaryContainer,
                    DebugStepStatus.failed => theme.colorScheme.errorContainer,
                    _ => theme.colorScheme.surfaceContainerHighest,
                  },
                ),
              ],
            ),
            if (report.summary != null) ...[
              const SizedBox(height: 4),
              Text(report.summary!, style: theme.textTheme.bodySmall),
            ],
            if (trace?.requestUrl != null && trace!.requestUrl!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'URL: ${trace.requestUrl}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (trace?.matchedPreview != null &&
                trace!.matchedPreview!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '命中预览: ${trace.matchedPreview}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (trace != null && trace.logs.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                trace.logs.join(' | '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (report.errorMessage != null) ...[
              const SizedBox(height: 4),
              Text(
                report.errorMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            if (report.stackPreview != null &&
                report.stackPreview!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                report.stackPreview!,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontFamily: 'monospace',
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
