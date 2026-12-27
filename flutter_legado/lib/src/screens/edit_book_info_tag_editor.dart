// 书籍信息编辑页：自定义标签编辑器
//
// 对齐参考版 `BookInfoEditScreen.kt` 的 KindEditor（L410-549）与
// `BookInfoEditViewModel.kt`（kindList 初始值 L68-77 / 保存 L146）：
// - 数据源只有书籍的 customTag（参考版把 kind 作为只读「源分类」单独展示，
//   不进入本编辑器，本编辑器也不改 kind）；
// - 横向 chip 列表：点按 chip → 「编辑标签」对话框（确定 = 改名，
//   「删除」= 移除该标签）；
// - 「+」按钮 → 「添加标签」对话框：trim 后非空且不在列表中才追加
//   （参考版 L523-535：空串直接丢弃，重复静默忽略）；
// - 「重置」按钮 → 恢复进入页面时的初始 customTag（参考版 resetKinds）；
// - 长按拖动排序（参考版 longPressDraggableHandle；Flutter 用
//   ReorderableDelayedDragStartListener，轻点仍触发编辑）；
// - 任何变更后去重（对齐 ViewModel.onKindListChange 的 distinct，
//   `BookInfoEditViewModel.kt:111-113`）。
//
// 数量与长度：参考版无上限；单个标签 trim 后非空即可，无长度限制。
// 分隔符：解析按「,」与「\n」，保存以「,」join（由编辑页 _save 完成）。
import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';

/// 自定义标签编辑器（受控展示 + 回调通知）
///
/// [initialTags] 为进入页面时从 `Book.customTag` 解析出的初始标签；
/// 任何增删改/重置/排序通过 [onTagsChanged] 回传已去重的新列表。
class BookTagEditor extends StatefulWidget {
  /// 初始标签（已解析、已去重）
  final List<String> initialTags;

  /// 标签列表变更回调（参数已去重）
  final ValueChanged<List<String>> onTagsChanged;

  const BookTagEditor({
    super.key,
    required this.initialTags,
    required this.onTagsChanged,
  });

  @override
  State<BookTagEditor> createState() => _BookTagEditorState();
}

class _BookTagEditorState extends State<BookTagEditor> {
  late List<String> _tags;

  /// 进入页面时的初始标签快照（「重置」目标）。必须在 initState 固化：
  /// 父级会把最新标签列表继续作为 initialTags 传下来，延迟取值会拿到
  /// 已被污染的值。
  late final List<String> _originalTags;
  final TextEditingController _dialogCtrl = TextEditingController();

  /// 当前对话框目标：-1 = 添加，>=0 = 编辑该下标；null = 无对话框
  int? _dialogIndex;

  @override
  void initState() {
    super.initState();
    _tags = List.of(widget.initialTags);
    _originalTags = List.of(widget.initialTags);
  }

  @override
  void dispose() {
    _dialogCtrl.dispose();
    super.dispose();
  }

  /// 去重后落状态并回传（对齐参考版 `onKindListChange` 的 distinct）
  void _emit(List<String> next) {
    final distinct = <String>[];
    for (final tag in next) {
      if (!distinct.contains(tag)) distinct.add(tag);
    }
    setState(() => _tags = distinct);
    widget.onTagsChanged(distinct);
  }

  void _reset() => _emit(List.of(_originalTags));

  void _removeAt(int index) {
    final next = List.of(_tags)..removeAt(index);
    _emit(next);
  }

  /// 打开添加/编辑对话框（index < 0 表示添加，对齐参考版 editingIndex == -1）
  Future<void> _openTagDialog({int index = -1}) async {
    _dialogIndex = index;
    _dialogCtrl.text = index >= 0 ? _tags[index] : '';
    final isAdding = index < 0;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          isAdding
              ? AppStrings.bookInfoAddTagTitle
              : AppStrings.bookInfoEditTagTitle,
        ),
        content: TextField(
          controller: _dialogCtrl,
          decoration: InputDecoration(
            labelText: AppStrings.bookInfoTagLabel,
          ),
          autofocus: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _confirm(dialogContext, isAdding),
        ),
        actions: [
          // 参考版：编辑态的 dismiss 按钮是「删除」（L536-546），
          // 添加态是「取消」（仅关闭，不落改动）
          if (!isAdding)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _removeAt(index);
              },
              child: Text(AppStrings.delete),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(AppStrings.cancel),
          ),
          TextButton(
            onPressed: () => _confirm(dialogContext, isAdding),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
    _dialogIndex = null;
  }

  /// 对话框「确定」：trim 后非空才生效；添加时重复静默忽略（对齐参考版 L523-535）
  void _confirm(BuildContext dialogContext, bool isAdding) {
    final trimmed = _dialogCtrl.text.trim();
    if (trimmed.isNotEmpty) {
      final next = List.of(_tags);
      if (isAdding) {
        if (!next.contains(trimmed)) next.add(trimmed);
      } else if (_dialogIndex != null && _dialogIndex! < next.length) {
        next[_dialogIndex!] = trimmed;
      }
      _emit(next);
    }
    Navigator.pop(dialogContext);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                AppStrings.bookInfoMyTags,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: AppStrings.resetLabel,
              visualDensity: VisualDensity.compact,
              onPressed: _reset,
              icon: const Icon(Icons.restart_alt, size: 20),
            ),
            IconButton(
              tooltip: AppStrings.addAction,
              visualDensity: VisualDensity.compact,
              onPressed: () => _openTagDialog(),
              icon: const Icon(Icons.add, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 4),
        // 横向 chip 行（固定高度嵌在纵向 ListView 内；空列表时留白，
        // 与参考版空 LazyRow 行为一致——不显示额外提示文案）
        SizedBox(
          height: 40,
          child: _tags.isEmpty
              ? null
              : ReorderableListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.zero,
                  itemCount: _tags.length,
                  onReorderItem: (oldIndex, newIndex) {
                    final next = List.of(_tags);
                    final item = next.removeAt(oldIndex);
                    next.insert(newIndex, item);
                    _emit(next);
                  },
                  itemBuilder: (context, index) {
                    final tag = _tags[index];
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey(tag),
                      index: index,
                      child: _buildChip(context, tag, index),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// 单个标签 chip（对齐参考版 KindChip：surfaceContainer 底、8dp 圆角、
  /// labelLarge 文字、单行省略，`BookInfoEditScreen.kt:553-578`）
  Widget _buildChip(BuildContext context, String tag, int index) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _openTagDialog(index: index),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              tag,
              style: textTheme.labelLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
        ),
      ),
    );
  }
}