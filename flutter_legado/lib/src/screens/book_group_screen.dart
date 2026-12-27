import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/legado_app_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../l10n/app_strings.dart';
import '../models/models.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/privacy/privacy_content_notifier.dart';
import '../providers/privacy/privacy_notifier.dart';
import '../providers/providers.dart';
import '../widgets/book_cover.dart';
import '../widgets/bookshelf/group_edit_dialog.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/loading_indicator.dart';
import '../utils/error_message.dart';
import 'tag_group_rules_sheet.dart';

/// 分组排序方式
enum _GroupSort { order, name, bookCount }

/// 书籍分组管理页面
///
/// 支持分组的增删改、排序、封面设置、显示/隐藏，以及将书籍分配到分组。
class BookGroupScreen extends ConsumerStatefulWidget {
  const BookGroupScreen({super.key});

  @override
  ConsumerState<BookGroupScreen> createState() => _BookGroupScreenState();
}

class _BookGroupScreenState extends ConsumerState<BookGroupScreen> {
  List<BookGroup> _groups = [];
  bool _loading = true;
  String? _error;
  _GroupSort _sort = _GroupSort.order;

  @override
  void initState() {
    super.initState();
    _loadGroups();
  }

  Future<void> _loadGroups() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ref.read(bookApiProvider);
      final groups = await api.getBookGroups();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorMessage(e);
        _loading = false;
      });
    }
  }

  /// 打开标签分组规则管理 sheet（批3，契约 §2.58；审核 P0-2 整改）
  ///
  /// 关闭后重新加载分组：「应用归组」/保存规则/删除规则均可能按规则
  /// groupName 自动建新组（契约 §2.58：Rust 在同一事务内已对书架全部
  /// 书籍应用规则，可能新建分组、改变书籍组位），书架刷新已在 sheet 内
  /// 各成功分支处理，这里只补分组列表。
  Future<void> _openTagGroupRules() async {
    await showTagGroupRulesSheet(context);
    if (!mounted) return;
    await _loadGroups();
  }

  /// 某分组内的书籍数量（2^n 位掩码 / 旧时间戳 exact 混合语义）
  ///
  /// [智能伴生分组 D3 | 2026-12-27] 伴生分组（-20..-24）不走 books.group，
  /// 计数改按阅读进度成员判定（与书架页签 `booksInGroup` 同口径：
  /// companionGroupMatches + 剔除私密分组书），否则恒显 0 本误导用户。
  int _bookCountOf(int groupId) {
    final state = ref.read(bookshelfNotifierProvider);
    if (isCompanionGroupId(groupId)) {
      return state.books
          .where(
            (b) =>
                companionGroupMatches(b, groupId) &&
                !state.isBookInPrivateGroup(b),
          )
          .length;
    }
    return state.books
        .where((b) => bookBelongsToCustomGroup(b, groupId))
        .length;
  }

  List<BookGroup> get _sortedGroups {
    final list = [..._groups];
    switch (_sort) {
      case _GroupSort.order:
        list.sort((a, b) => a.order.compareTo(b.order));
      case _GroupSort.name:
        list.sort((a, b) => a.groupName.compareTo(b.groupName));
      case _GroupSort.bookCount:
        list.sort(
          (a, b) => _bookCountOf(b.groupId).compareTo(_bookCountOf(a.groupId)),
        );
    }
    return list;
  }

  // ===== 增删改 =====

  /// [书架多选对齐参考版收尾 2026-12-27] 对话框与落库逻辑已迁出为共享
  /// 部件 `widgets/bookshelf/group_edit_dialog.dart` 的 `showGroupEditDialog`
  /// （书架多选分组选择面板复用同一编辑界面）；本页只保留「保存成功后
  /// 重拉分组列表」的页面内收尾，其余行为（含错误提示样式）不变。
  Future<void> _showEditDialog({BookGroup? group}) async {
    final saved = await showGroupEditDialog(
      context: context,
      ref: ref,
      group: group,
      existingGroups: _groups,
    );
    if (saved && mounted) await _loadGroups();
  }

  Future<void> _deleteGroup(BookGroup group) async {
    final confirmed = await showConfirmDialog(
      context,
      title: AppStrings.deleteGroup,
      content: group.isPrivate
          ? AppStrings.groupConfirmDeletePrivate(group.groupName)
          : AppStrings.groupConfirmDelete(group.groupName),
      confirmText: AppStrings.delete,
      isDestructive: true,
    );
    if (!confirmed) return;
    if (!mounted) return;
    try {
      final api = ref.read(bookApiProvider);
      await api.deleteBookGroup(group.groupId);
      await _loadGroups();
      // [审查 P2-2] Rust 删除分组会同步清 books.group 位；刷新书架通知器，
      // 让书架列表/分组计数立即反映（不回退到已删除组）。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      _showError(AppStrings.deleteFailed(errorMessage(e)));
    }
  }

  Future<void> _toggleShow(BookGroup group) async {
    try {
      final api = ref.read(bookApiProvider);
      // [2.0.521 实机验收 3.6 修复] 显示状态必须走专用 bookGroupSetShow
      // 单列写：updateBookGroup 的桥接参数只有 id/groupName/cover/order，
      // show 字段传不过去（Rust update_book_group 也只覆盖这三项），旧写法
      // 点击后数据库 show 列永远不变，开关表现为完全失效。
      // hit=false 表示分组行已不存在（他处删除），不报错，重载反映真实状态
      await api.bookGroupSetShow(group.groupId, !group.show);
      await _loadGroups();
      // [分组标签修复 | 20261227] 书架顶部分组标签按 show 过滤（验收
      // 522 报告五 / 521 报告 3.6 观察）：显示状态变更后同步刷新书架
      // 通知器（对齐 _deleteGroup/_showEditDialog 的既有做法），否则
      // 书架页标签要重进页面才更新。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      _showError(AppStrings.groupUpdateFailed(errorMessage(e)));
    }
  }

  /// 拖拽排序后持久化 order
  Future<void> _persistOrder(List<BookGroup> reordered) async {
    setState(() => _groups = reordered);
    final api = ref.read(bookApiProvider);
    try {
      for (var i = 0; i < reordered.length; i++) {
        final g = reordered[i];
        if (g.order != i) {
          final updated = g.copyWith(order: i);
          reordered[i] = updated;
          await api.updateBookGroup(updated);
        }
      }
      setState(() => _groups = [...reordered]);
      // [分组标签修复 | 20261227] 书架顶部分组标签按分组 order 排序：
      // 拖拽重排持久化后同步刷新书架通知器（对齐 _toggleShow/_deleteGroup
      // 的既有做法），否则书架页标签顺序要重进页面才更新。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      _showError(AppStrings.groupReorderFailed(errorMessage(e)));
      await _loadGroups();
      // [同步修复 | 20261227] 中途失败时可能已有部分分组写入了新顺序：
      // 同样同步刷新书架侧，避免书架标签顺序停留在部分成功的旧状态。
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    }
  }

  void _showError(String msg) {
    if (!mounted) return;
    // [LAYOUT_PLAN P3] 状态色走 tonal
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: TextStyle(color: cs.onErrorContainer)),
        backgroundColor: cs.errorContainer,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // [GLOBALCOMP B4] 页壳统一：AppScaffold（行为等价直通 Scaffold）
    return AppScaffold(
      topBar: LegadoAppBar(
        title: Text(AppStrings.groupManageTitle),
        actions: [
          // [批3 | 审核 P0-2] 标签分组规则入口（契约 §2.58）：对齐参考版
          // GroupManageSheet「+」菜单的标签规则项 + SyncGroups intent。
          IconButton(
            key: const ValueKey('group-tag-rules-entry'),
            icon: const Icon(Symbols.rule_rounded),
            tooltip: AppStrings.tagGroupRulesEntry,
            onPressed: _openTagGroupRules,
          ),
          PopupMenuButton<_GroupSort>(
            tooltip: AppStrings.sortMethod,
            icon: const Icon(Symbols.sort_rounded),
            onSelected: (s) => setState(() => _sort = s),
            itemBuilder: (_) => [
              _sortItem(_GroupSort.order, AppStrings.groupSortByOrder),
              _sortItem(_GroupSort.name, AppStrings.sortByName),
              _sortItem(_GroupSort.bookCount, AppStrings.groupSortByBookCount),
            ],
          ),
          // [2.0.529 验收七-2 修复 | 20261227]「新建分组」自右下角 FAB 移入
          // 顶栏（最右 = 右上角）：原 FAB 悬浮在底部导航「我的」tab 的同名
          // 屏幕区域上（清理阶段实测点「我的」坐标实际打开了新建分组对话
          // 框，易误触）。参考版分组管理为 AppModalBottomSheet 面板、添加
          // 动作在面板头部 endAction（GroupManageSheet.kt:128/147-156，
          // MediumTonalButton + Icons.Default.Add），本仓库为整页路由、
          // 无法小范围改面板形态，故按参考版「添加动作在头部」语义做最小
          // 对齐：动作上移顶栏，底部不再有任何悬浮按钮遮挡导航区域。
          // tooltip 保留 AppStrings.newGroup（既有测试按 tooltip 定位）。
          IconButton(
            key: const ValueKey('group-add-entry'),
            icon: const Icon(Symbols.add_rounded),
            tooltip: AppStrings.newGroup,
            onPressed: () => _showEditDialog(),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  PopupMenuItem<_GroupSort> _sortItem(_GroupSort value, String label) {
    return PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(
            _sort == value
                ? Symbols.radio_button_checked_rounded
                : Symbols.radio_button_unchecked_rounded,
            size: 20,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return LoadingIndicator(message: AppStrings.groupLoading);
    if (_error != null) {
      return EmptyState(
        icon: Symbols.error_rounded,
        title: AppStrings.error,
        subtitle: _error,
        action: FilledButton(
          onPressed: _loadGroups,
          child: Text(AppStrings.retry),
        ),
      );
    }
    if (_groups.isEmpty) {
      return EmptyState(
        icon: Symbols.folder_special_rounded,
        title: AppStrings.groupEmpty,
        subtitle: AppStrings.groupEmptyHint,
      );
    }

    final groups = _sortedGroups;
    // 手动排序模式下支持拖拽
    if (_sort == _GroupSort.order) {
      return ReorderableListView.builder(
        // [LAYOUT_PLAN P3] 页面水平边距16dp
        // [2.0.529 验收七-2 修复 | 20261227] 原 88 底边距是为右下角 FAB 留白；
        // FAB 已移除（入口移至顶栏），回落为常规 24。
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: groups.length,
        onReorderItem: (oldIndex, newIndex) {
          final list = [...groups];
          final item = list.removeAt(oldIndex);
          list.insert(newIndex, item);
          _persistOrder(list);
        },
        itemBuilder: (context, index) =>
            _buildGroupTile(groups[index], draggable: true),
      );
    }
    return ListView.builder(
      // [LAYOUT_PLAN P3] 页面水平边距16dp
      // [2.0.529 验收七-2 修复 | 20261227] 同上，FAB 留白回落为常规 24。
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      itemCount: groups.length,
      itemBuilder: (context, index) =>
          _buildGroupTile(groups[index], draggable: false),
    );
  }

  Widget _buildGroupTile(BookGroup group, {required bool draggable}) {
    final count = _bookCountOf(group.groupId);
    // [智能伴生分组 D3 | 2026-12-27] 伴生/系统组（groupId <= 0，当前库中
    // 负数编号行即五个伴生分组）：
    // - 禁「删除」：对齐参考版 GroupManageSheet.kt:131-146（删除按钮仅
    //   groupId > 0 显示）；
    // - 禁「分配书籍」：成员按阅读进度判定、不走 books.group，分配是
    //   无意义操作（参考版管理页本就没有分配动作）；
    // - 点按卡片改为「编辑」（改名）：对齐参考版卡片点击 = 编辑语义
    //   （GroupManageSheet onClickEdit）；
    // - 改名/显隐开关/拖拽排序照常可用（update_book_group /
    //   bookGroupSetShow 对负数 id 同样生效）。
    // 禁「设为私密」由 group_edit_dialog.dart 的 canSetPrivate（groupId > 0）
    // 承担，对齐参考版 GroupEditSheet.kt:119。
    final protectedGroup = group.groupId <= 0;
    final privacy = ref.watch(privacyNotifierProvider);
    // 与书架 locked 同口径：仅“已启用 + 有密码 + 开启进入分组验证”时隐藏
    final hideCount =
        group.isPrivate &&
        privacy.hasPassword &&
        privacy.isGroupContentLocked(group.groupId, isPrivate: true);
    final cs = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // [LAYOUT_PLAN P3] 分组卡圆角16dp + 组内行 vertical12/horizontal8 + 字级走 M3 Type Scale
    return Card(
      key: ValueKey(group.groupId),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        leading: draggable
            ? ReorderableDragStartListener(
                index: _sortedGroups.indexOf(group),
                child: BookCover(
                  coverUrl: group.cover,
                  bookName: group.groupName,
                  width: 40,
                  height: 54,
                  borderRadius: 4,
                  // [LAYOUT_PLAN P4] 补 heroTag（分组以 groupId 唯一，避免列表重复 tag）
                  heroTag: 'book-cover:group:${group.groupId}',
                ),
              )
            : BookCover(
                coverUrl: group.cover,
                bookName: group.groupName,
                width: 40,
                height: 54,
                borderRadius: 4,
                // [LAYOUT_PLAN P4] 补 heroTag（分组以 groupId 唯一，避免列表重复 tag）
                heroTag: 'book-cover:group:${group.groupId}',
              ),
        title: Text(
          group.groupName,
          // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
          style: textTheme.titleSmall?.copyWith(
            color: group.show ? null : cs.onSurfaceVariant,
          ),
        ),
        subtitle: Text(
          // [批9c 回修 P2-2] 私密组锁定口径下不展示书籍数（规模也是信息）
          hideCount ? '—' : AppStrings.groupBookCount(count),
          style: textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 显示/隐藏开关
            Tooltip(
              message: group.show
                  ? AppStrings.groupShowOnShelf
                  : AppStrings.groupHideOnShelf,
              child: Switch(
                value: group.show,
                onChanged: (_) => _toggleShow(group),
              ),
            ),
            PopupMenuButton<String>(
              onSelected: (action) => _handleAction(action, group),
              itemBuilder: (_) => [
                // [智能伴生分组 D3] 伴生/系统组隐藏「分配书籍」「删除」
                if (!protectedGroup)
                  PopupMenuItem(
                    value: 'assign',
                    child: Text(AppStrings.assignBooks),
                  ),
                PopupMenuItem(value: 'edit', child: Text(AppStrings.edit)),
                if (!protectedGroup)
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      AppStrings.delete,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        // [智能伴生分组 D3] 伴生/系统组点按 = 编辑（改名）；普通组保持
        // 原有「分配书籍」点按语义
        onTap: () =>
            protectedGroup ? _showEditDialog(group: group) : _assignBooks(group),
      ),
    );
  }

  void _handleAction(String action, BookGroup group) {
    // [伴生分组审查修正 | 20261227] 伴生/系统组（groupId <= 0）不执行
    // 「分配书籍」「删除」：菜单已对其隐藏这两项，处理函数内再挡一道
    // （防御纵深——伴生组成员按阅读进度判定、不走 books.group，分配是
    // 无意义操作；删除对齐参考版 GroupManageSheet.kt:131-146 禁删语义）
    final protectedGroup = group.groupId <= 0;
    switch (action) {
      case 'assign':
        if (protectedGroup) return;
        _assignBooks(group);
      case 'edit':
        _showEditDialog(group: group);
      case 'delete':
        if (protectedGroup) return;
        _deleteGroup(group);
    }
  }

  /// 将书籍分配到分组（多选）
  Future<void> _assignBooks(BookGroup group) async {
    // 先等策略/标记就绪，否则首次读取会拿到 enabled=false 的默认态而漏脱敏
    await ref.read(privacyNotifierProvider.notifier).ensureLoaded();
    await ref.read(privacyContentProvider.notifier).ensureLoaded();
    if (!mounted) return;
    // [批9c 回修 P2-2] 分配列表剔除私密且未获准的书：书名/作者与勾选态
    // 都可能是身份/归属信息；已隐藏的书籍保持原分组不变。
    final privacy = ref.read(privacyNotifierProvider);
    final privacyContent = ref.read(privacyContentProvider);
    final allBooks = ref.read(bookshelfNotifierProvider).books;
    if (allBooks.isEmpty) {
      _showError(AppStrings.bookshelfEmptyNoBooks);
      return;
    }
    final books = allBooks
        .where((b) => !privacyContent.isBookLocked(b, privacy))
        .toList();
    final hiddenCount = allBooks.length - books.length;
    final selected = <String>{
      for (final b in books)
        if (bookBelongsToCustomGroup(b, group.groupId)) b.bookUrl,
    };

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(AppStrings.groupAssignTitle(group.groupName)),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hiddenCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      AppStrings.groupAssignHiddenHint(hiddenCount),
                      key: const ValueKey('group-assign-hidden-hint'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: books.length,
                    itemBuilder: (_, i) {
                      final book = books[i];
                      final checked = selected.contains(book.bookUrl);
                      return CheckboxListTile(
                        dense: true,
                        value: checked,
                        title: Text(
                          book.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          book.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onChanged: (on) {
                          setDialogState(() {
                            if (on == true) {
                              selected.add(book.bookUrl);
                            } else {
                              selected.remove(book.bookUrl);
                            }
                          });
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(AppStrings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(AppStrings.save),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    final api = ref.read(bookApiProvider);
    try {
      for (final book in books) {
        final shouldIn = selected.contains(book.bookUrl);
        final isIn = bookBelongsToCustomGroup(book, group.groupId);
        if (shouldIn && !isIn) {
          await api.setBookGroup(
            book.bookUrl,
            nextGroupMaskOnAssign(book, group.groupId),
          );
        } else if (!shouldIn && isIn) {
          await api.setBookGroup(
            book.bookUrl,
            nextGroupMaskOnRemove(book, group.groupId),
          );
        }
      }
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.groupAssignUpdated(group.groupName))),
        );
      }
    } catch (e) {
      _showError(AppStrings.groupAssignFailed(errorMessage(e)));
    }
  }
}
