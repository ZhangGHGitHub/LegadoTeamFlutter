import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/providers.dart';
import '../../utils/error_message.dart';
import 'group_edit_dialog.dart';

/// [书架多选对齐参考版 | 2026-12-27 第二步] 分组选择面板
/// （对齐参考版 `ui/book/info/BookInfoSheets.kt` GroupSelectSheet，109 行起）：
/// - 模态底部面板，标题 `group_select`「分组选择」；
/// - 头部右侧「新建分组」（`group_add`，Icons.Add）与「确认」（`confirm`，
///   Icons.Check）两个动作；
/// - 每行 = 勾选框（位掩码多选：勾选 = 并入该组 bit，取消 = 移出）+
///   分组名 + 行内「编辑」（Icons.Edit）按钮；**整行可点按切换勾选**，
///   编辑钮单独响应（对齐参考版 SelectionItemCard 整卡可点）；
/// - 确认返回选中分组的位掩码（调用方直接写入书籍 group，替换语义，
///   对齐参考版 replaceGroup）。
///
/// 「新建分组」与行内「编辑」打开与分组管理页**同一个**完整分组编辑
/// 界面（[showGroupEditDialog]：名称 + 封面 URL + 设为私密分组），
/// 不再另写精简版（收尾要求，2026-12-27）。
///
/// 与参考版的残余差异（登记于交付说明）：参考版 GroupEditSheet 还含
/// 排序字段与「删除分组」；我方编辑界面（分组管理页同款）不含这两项，
/// 删除分组仍在分组管理页操作（deleteBookGroup 接口已存在，但按任务
/// 要求未在本面板新增入口）。
///
/// 使用方式（书架多选「移入分组」）：
/// ```dart
/// final mask = await showGroupSelectSheet(context, ref);
/// if (mask != null) await notifier.moveSelectedToGroup(mask);
/// ```
/// 书架管理页「移动到分组」同样可改用本面板接入（见交付说明）。
Future<int?> showGroupSelectSheet(BuildContext context, WidgetRef ref) async {
  List<BookGroup> groups;
  try {
    groups = await ref.read(bookApiProvider).getBookGroups();
  } catch (e) {
    if (context.mounted) _sheetSnack(context, AppStrings.loadGroupsFailed(errorMessage(e)));
    return null;
  }
  if (!context.mounted) return null;
  // 对齐参考版调用点：allGroups.filter { it.groupId > 0 }（合成组/未分组不入列）
  final visible = groups.where((g) => g.groupId > 0).toList()
    ..sort((a, b) => a.order.compareTo(b.order));
  // [审查修复 2026-12-27] 无可用分组时面板**照常打开**（对齐参考版）：
  // 列表区域显示简短空状态提示，「新建分组」按钮保留，用户可直接在
  // 面板里创建第一个分组（原实现只弹「暂无可用分组」提示不打开面板）。
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) =>
        _GroupSelectSheetView(ref: ref, initialGroups: visible),
  );
}

void _sheetSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class _GroupSelectSheetView extends StatefulWidget {
  const _GroupSelectSheetView({
    required this.ref,
    required this.initialGroups,
  });

  final WidgetRef ref;
  final List<BookGroup> initialGroups;

  @override
  State<_GroupSelectSheetView> createState() => _GroupSelectSheetViewState();
}

class _GroupSelectSheetViewState extends State<_GroupSelectSheetView> {
  late List<BookGroup> _groups = widget.initialGroups;

  /// 已选分组位掩码（对齐参考版 selectedGroupId：多组按位叠加）
  int _selectedMask = 0;

  bool _isSelected(BookGroup group) => (_selectedMask & group.groupId) != 0;

  void _toggle(BookGroup group) {
    setState(() {
      _selectedMask = _isSelected(group)
          ? _selectedMask & ~group.groupId
          : _selectedMask | group.groupId;
    });
  }

  /// 新建分组：打开与分组管理页同一个完整编辑界面（收尾要求 2026-12-27），
  /// 保存成功后重拉分组列表（编辑界面内部已刷新书架/隐私派生数据）
  Future<void> _addGroup() async {
    final saved = await showGroupEditDialog(
      context: context,
      ref: widget.ref,
      group: null,
      existingGroups: _groups,
    );
    if (saved) await _reload();
  }

  /// 行内编辑：同一编辑界面（传入既有分组），保存成功后重拉列表
  Future<void> _editGroup(BookGroup group) async {
    final saved = await showGroupEditDialog(
      context: context,
      ref: widget.ref,
      group: group,
      existingGroups: _groups,
    );
    if (saved) await _reload();
  }

  /// 重拉分组列表（保持 `groupId > 0` 过滤 + order 排序口径）
  Future<void> _reload() async {
    try {
      final groups = await widget.ref.read(bookApiProvider).getBookGroups();
      if (!mounted) return;
      setState(() {
        _groups = groups.where((g) => g.groupId > 0).toList()
          ..sort((a, b) => a.order.compareTo(b.order));
      });
    } catch (e) {
      if (!mounted) return;
      _sheetSnack(context, AppStrings.loadGroupsFailed(errorMessage(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    AppStrings.groupSelection,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  key: const ValueKey('group-select-add'),
                  icon: const Icon(Icons.add),
                  tooltip: AppStrings.newGroup,
                  onPressed: _addGroup,
                ),
                IconButton(
                  key: const ValueKey('group-select-confirm'),
                  icon: const Icon(Icons.check),
                  tooltip: AppStrings.confirmLabel,
                  onPressed: () => Navigator.pop(context, _selectedMask),
                ),
              ],
            ),
            if (_groups.isEmpty)
              // 空状态（审查修复 2026-12-27）：列表区域简短提示；头部
              // 「新建分组」按钮保留可用，用户可直接创建第一个分组
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    AppStrings.noGroups,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              )
            else
              ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _groups.length,
                itemBuilder: (context, index) {
                  final group = _groups[index];
                  final selected = _isSelected(group);
                  // 行级 ValueKey：测试/自动化按 groupId 定位行内控件
                  return Container(
                    key: ValueKey('group-select-row-${group.groupId}'),
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    // 对齐参考版 SelectionItemCard：**整行**可点按切换勾选
                    // （收尾要求 2026-12-27）；行内编辑钮自带手势，点按
                    // 时优先于本 InkWell（子级手势赢），单独响应编辑。
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _toggle(group),
                      child: Row(
                        children: [
                          Checkbox(
                            key: ValueKey('group-select-check-${group.groupId}'),
                            value: selected,
                            onChanged: (_) => _toggle(group),
                          ),
                          Expanded(
                            child: Text(
                              group.groupName.isEmpty
                                  ? AppStrings.unnamedGroup
                                  : group.groupName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.edit),
                            tooltip: AppStrings.edit,
                            onPressed: () => _editGroup(group),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}