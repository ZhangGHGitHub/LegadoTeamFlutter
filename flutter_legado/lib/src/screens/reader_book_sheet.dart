import 'package:flutter/material.dart';

import '../models/models.dart';
import 'reader_book_header.dart';
import 'toc_screen.dart';

/// 底部弹层四个 Tab（对齐参考版 `ReaderBookSheetTab`）。
enum ReaderBookSheetTab { information, catalog, bookmarks, marks }

/// 阅读页目录底部弹层（对齐参考版 `ReaderBookSheet` 弹层壳）
///
/// 形态：`showModalBottomSheet` 非全屏底部弹层，最大高度 = 窗口高 × 0.72；
/// 背景半透明遮罩、从底部滑入。内容层复用 [TocScreen]（embedded 模式），
/// 只把「全屏页外壳」与「弹层外壳」分开，章节列表/书签/标注/搜索/卷管理等
/// 核心逻辑共用同一份实现，避免两份实现漂移。
///
/// 章节点击在 [TocScreen] 内 `Navigator.pop(chapter.index)`，本弹层把结果
/// 透传给调用方（reader_screen 拿到后照旧 `goToChapter`）。
class ReaderBookSheet extends StatelessWidget {
  final Book book;

  /// Tab 长按/书名点击后的全屏页导航（由 reader_screen 用阅读页 context 执行）。
  final ValueChanged<ReaderBookSheetTab>? onOpenFullScreen;

  const ReaderBookSheet({
    super.key,
    required this.book,
    this.onOpenFullScreen,
  });

  /// 弹出目录底部弹层；返回值为选中章节 index（无跳转时为 null）。
  static Future<int?> show(
    BuildContext context, {
    required Book book,
    ValueChanged<ReaderBookSheetTab>? onOpenFullScreen,
  }) {
    return showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ReaderBookSheet(
        book: book,
        onOpenFullScreen: onOpenFullScreen,
      ),
    );
  }

  ReaderBookSheetTab _tabForIndex(int index) => ReaderBookSheetTab.values[index];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 参考版 ReaderBookSheet.kt:244-263：maxHeight = 窗口高 × 0.72。
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              // 拖动把手（样式先例 manga_catalog_sheet.dart）。
              Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: ReaderBookHeader(
                  book: book,
                  onOpenBookInfo: () {
                    Navigator.of(context).pop();
                    onOpenFullScreen?.call(ReaderBookSheetTab.information);
                  },
                ),
              ),
              Flexible(
                child: TocScreen(
                  book: book,
                  embedded: true,
                  showInformationTab: true,
                  initialTabIndex: 1,
                  onTabLongPress: (index) {
                    final tab = _tabForIndex(index);
                    // 笔记 Tab 长按无动作（参考版 ReaderBookSheet.kt:288-294）。
                    if (tab == ReaderBookSheetTab.marks) return;
                    Navigator.of(context).pop();
                    onOpenFullScreen?.call(tab);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
