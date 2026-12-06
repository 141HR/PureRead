import 'package:flutter/material.dart';

import '../../../application/reader/reader_session_state.dart';

/// Top reading header showing book and current chapter title.
class ReaderStatusHeader extends StatelessWidget {
  const ReaderStatusHeader({
    super.key,
    required this.state,
    required this.secondaryColor,
  });

  final ReaderSessionState state;
  final Color secondaryColor;

  @override
  Widget build(BuildContext context) {
    final horizontalPad = state.activeTheme.marginHorizontal.clamp(12.0, 48.0);
    final bookTitle = state.book?.title ?? '';
    final chapterTitle = state.currentChapterTitle;

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPad, 8, horizontalPad, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              bookTitle.isNotEmpty && chapterTitle != bookTitle
                  ? '$bookTitle · $chapterTitle'
                  : chapterTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: secondaryColor, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom reading footer showing page counter(s), overall percent, and clock.
class ReaderStatusFooter extends StatelessWidget {
  const ReaderStatusFooter({
    super.key,
    required this.state,
    required this.secondaryColor,
  });

  final ReaderSessionState state;
  final Color secondaryColor;

  @override
  Widget build(BuildContext context) {
    final horizontalPad = state.activeTheme.marginHorizontal.clamp(12.0, 48.0);
    final totalPages = state.currentPages.length;
    final leftIdx = state.leftPage != null ? state.leftPage!.pageIndex + 1 : 0;
    final rightIdx = state.rightPage != null
        ? state.rightPage!.pageIndex + 1
        : null;
    final percentText =
        '${(state.overallProgressPercent * 100).toStringAsFixed(1)}%';
    final dt = DateTime.now();
    final timeText =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    final style = TextStyle(color: secondaryColor, fontSize: 11);

    Widget lineText(String text, {TextAlign? align}) => Flexible(
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        style: style,
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPad, 2, horizontalPad, 8),
      child: state.columnCount == 2
          ? Row(
              children: [
                Expanded(
                  child: Text(
                    totalPages > 0 ? '第 $leftIdx / $totalPages 页' : '0/0',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: rightIdx != null
                            ? Text(
                                '第 $rightIdx 页',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: style,
                              )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 8),
                      lineText('$percentText  $timeText', align: TextAlign.end),
                    ],
                  ),
                ),
              ],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                lineText(totalPages > 0 ? '$leftIdx / $totalPages' : '0 / 0'),
                const SizedBox(width: 8),
                lineText('$percentText  $timeText'),
              ],
            ),
    );
  }
}
