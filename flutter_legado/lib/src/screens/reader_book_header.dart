import 'package:flutter/material.dart';

import '../models/models.dart';
import '../widgets/book_cover.dart';

/// 阅读页目录底部弹层头部（对齐参考版 `ReaderBookHeader`）
///
/// 布局：封面（40dp 宽）+ 书名（点按进完整书籍信息）+ 当前章标题 +
/// 右下「当前/总数」徽标（`$current / $total`，total<=0 显示 `--`）+
/// 来源名（originName 有值才显示，本步只展示、不弹菜单、不可点）。
class ReaderBookHeader extends StatelessWidget {
  final Book book;

  /// 点击书名回调（弹层壳负责先关弹层再打开完整书籍信息）。
  final VoidCallback? onOpenBookInfo;

  const ReaderBookHeader({
    super.key,
    required this.book,
    this.onOpenBookInfo,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // 参考版 ReaderBookHeader：current = (durChapterIndex + 1).coerceAtLeast(0)
    final current = book.durChapterIndex < 0 ? 0 : book.durChapterIndex + 1;
    final total = book.totalChapterNum > 0 ? book.totalChapterNum : 0;
    final coverUrl = book.customCoverUrl ?? book.coverUrl;
    final sourceName = book.originName.trim();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        BookCover(
          coverUrl: coverUrl,
          width: 40,
          height: 56,
          borderRadius: 4,
          sourceOrigin: book.origin,
          bookName: book.name,
          bookAuthor: book.author,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: onOpenBookInfo,
                child: Text(
                  book.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      book.durChapterTitle ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      total > 0 ? '$current / $total' : '--',
                      style: textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
              // 来源名：originName 有值才显示；本步只展示、不可点。
              if (sourceName.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    sourceName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
