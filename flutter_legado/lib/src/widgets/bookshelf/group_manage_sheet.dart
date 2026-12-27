import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/bookshelf/bookshelf_notifier.dart';
import '../../providers/privacy/privacy_content_notifier.dart';
import '../../providers/privacy/privacy_notifier.dart';
import '../../providers/providers.dart';
import '../../screens/tag_group_rules_sheet.dart';
import '../../utils/error_message.dart';
import '../book_cover.dart';
import '../confirm_dialog.dart';
import '../empty_state.dart';
import '../loading_indicator.dart';
import 'group_edit_dialog.dart';

/// 分组排序方式
enum _GroupSort { order, name, bookCount }

/// 分组卡片最小宽度（参考版 GroupManageSheet.kt:73-74
/// `GroupCardMinWidth = 160.dp`：常规手机两列，更宽屏幕按可用宽度加列）
const double _kGroupCardMinWidth = 160;

/// 网格卡片固定高度（头部行 + 底部开关/菜单行的版面尺寸）
const double _kGroupCardExtent = 152;

/// 网格横纵间距（参考版 GroupManageSheet.kt:227-228：8.dp）
const double _kGroupGridSpacing = 8;

/// 打开「分组管理」底部面板
///
/// 对齐参考版 `ui/main/bookshelf/GroupManageSheet.kt`：分组管理不再是
/// 整页路由，而是从底部弹出的模态面板（参考版经 AppModalBottomSheet
/// 呈现，BookshelfScreen.kt:1429-1432 同页 overlay）。关闭方式与参考版
/// 一致：点遮罩 / 下拉 / 返回键（showModalBottomSheet 默认 barrier
/// 遮罩变暗 + 可点击 dismiss）。
Future<void> showGroupManageSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    // 面板高度上限 0.8×屏高（参考版 AppModalBottomSheet.kt:134-137），
    // 必须 isScrollControlled 才能让面板超过默认的 9/16 屏高限制。
    isScrollControlled: true,
    // 顶部拖拽小横条（参考版 AppModalBottomSheet.kt:150
    // BottomSheetDefaults.DragHandle）
    showDragHandle: true,
    builder: (_) =>
        const GroupManageSheetView(key: ValueKey('group-manage-sheet')),
  );
}

/// 分组管理底部面板主体（[showGroupManageSheet] 的内容）。
///
/// 结构对齐参考版：
/// - 高度上限 0.8×容器高（AppModalBottomSheet.kt:134-137/165 heightIn）；
/// - 头部三区：左动作 / 居中标题（单行省略）/ 右动作
///   （AppModalBottomSheet.kt:171-221）；
/// - 内容为 160dp 自适应网格卡片（GroupManageSheet.kt:73-74/223-231），
///   长按拖动排序（GroupManageSheet.kt:321-328 longPressDraggableHandle，
///   Flutter 对应 LongPressDraggable + DragTarget）；
/// - 卡片：组名（至多两行）+ 编辑图标 + 副标题（书籍数）+ 显示开关
///   （GroupManageSheet.kt:330-373），另保留我方既有的封面、行菜单
///   （分配书籍/编辑/删除）与伴生组保护。
class GroupManageSheetView extends ConsumerStatefulWidget {
  const GroupManageSheetView({super.key});

  @override
  ConsumerState<GroupManageSheetView> createState() =>
      _GroupManageSheetViewState();
}

class _GroupManageSheetViewState extends ConsumerState<GroupManageSheetView> {
  List<BookGroup> _groups = [];
  bool _loading = true;
  String? _error;
  _GroupSort _sort = _GroupSort.order;

  /// 拖拽期间的工作副本（对齐参考版 `listData` 语义，
  /// GroupManageSheet.kt:105-126）：非 null 仅表示一次拖拽进行中，
  /// 落手（onDragEnd）后清空并持久化新顺序。
  List<BookGroup>? _dragList;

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
        // [审查建议 1 | 20261227] 重载成功后清除拖拽工作副本：对齐参考版
        // LaunchedEffect(groups) 语义（GroupManageSheet.kt:113-117，分组
        // 数据变化且非拖拽中时用 groups 覆盖 listData）。防御一次拖动被
        // 系统取消却未触发结束回调时 _dragList 滞留，导致后续新建/编辑/
        // 显隐重载后面板仍显示旧临时列表。
        _dragList = null;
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
  /// 各成功分支处理，这里只补分组列表。参考版同构：标签规则 sheet 可
  /// 叠层盖在分组管理面板之上（GroupManageSheet.kt:261-286）。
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

  /// 当前展示列表：拖拽中用工作副本，否则用排序结果
  List<BookGroup> get _displayGroups => _dragList ?? _sortedGroups;

  // ===== 增删改 =====

  /// [书架多选对齐参考版收尾 2026-12-27] 对话框与落库逻辑在共享部件
  /// `widgets/bookshelf/group_edit_dialog.dart` 的 `showGroupEditDialog`
  /// （书架多选分组选择面板复用同一编辑界面）；面板只保留「保存成功后
  /// 重拉分组列表」的收尾，其余行为（含错误提示样式）不变。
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

  // ===== 头部「+」下拉菜单（参考版 GroupManageSheet.kt:146-201） =====

  void _handleAddMenu(String value) {
    switch (value) {
      case 'add':
        // 新建分组（参考版 group_add 项 :156-165）
        _showEditDialog();
      case 'tag_rules':
        // 标签分组规则（参考版 tag_group_add_rule 项 :175-183；我方把
        // 规则管理收在同一 sheet 内，含「应用归组」= 参考版
        // tag_group_sync 的 SyncGroups 语义）
        _openTagGroupRules();
    }
  }

  // ===== 网格拖拽排序（长按起手，参考版 longPressDraggableHandle） =====

  /// 拖拽悬停到 [targetIndex] 卡片：把被拖分组移动到该位置（实时重排，
  /// 对齐参考版 onMoveItem 的 listData move 语义 GroupManageSheet.kt:
  /// 107-111/237-243）。返回 false 表示无需移动（同卡/非拖拽中）。
  bool _onGridHover(BookGroup data, int targetIndex) {
    final list = _dragList;
    if (list == null) return false;
    if (targetIndex < 0 || targetIndex >= list.length) return false;
    if (list[targetIndex].groupId == data.groupId) return false;
    final from = list.indexWhere((g) => g.groupId == data.groupId);
    if (from < 0) return false;
    setState(() {
      final item = list.removeAt(from);
      list.insert(targetIndex.clamp(0, list.length), item);
    });
    return true;
  }

  /// 拖拽结束：顺序有变则持久化（参考版 isAnyItemDragging 落下后
  /// `upGroup(*updatedGroups)` GroupManageSheet.kt:119-126）
  Future<void> _finishDrag() async {
    final dragged = _dragList;
    if (!mounted) return;
    setState(() => _dragList = null);
    if (dragged == null) return;
    final original = _sortedGroups;
    final unchanged =
        dragged.length == original.length &&
        List.generate(
          dragged.length,
          (i) => dragged[i].groupId == original[i].groupId,
        ).every((same) => same);
    if (unchanged) return;
    await _persistOrder(dragged);
  }

  @override
  Widget build(BuildContext context) {
    // 高度上限：0.8×容器高（参考版 AppModalBottomSheet.kt:134-137
    // containerHeight * 0.8f + :165 heightIn(max = maxHeight)）。
    // 内容不足时面板随内容收缩（mainAxisSize.min + shrinkWrap 网格），
    // 超出时网格在限高内滚动。
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          // 参考版内容 Column：padding(start=16, end=16, bottom=16)
          // （AppModalBottomSheet.kt:160）；顶部 8 为拖拽横条下的留白
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildHeader(context),
              // 参考版头部 Box 底部 padding 16（AppModalBottomSheet.kt:178）
              const SizedBox(height: 16),
              Flexible(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  /// 头部三区：左动作 / 居中标题 / 右动作
  /// （参考版 AppModalBottomSheet.kt:171-221：startAction 居左、
  /// titleMediumEmphasized 标题居中单行省略（水平 56 避让由 Expanded
  /// 天然达成）、endAction 居右）
  Widget _buildHeader(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        // 左侧：排序方式入口（我方既有功能；参考版 startAction 位置为
        // 编辑态「删除」，我方编辑走独立对话框、删除保留在分组卡片行菜单）
        PopupMenuButton<_GroupSort>(
          key: const ValueKey('group-sort-entry'),
          tooltip: AppStrings.sortMethod,
          icon: const Icon(Symbols.sort_rounded),
          onSelected: (s) => setState(() => _sort = s),
          itemBuilder: (_) => [
            _sortItem(_GroupSort.order, AppStrings.groupSortByOrder),
            _sortItem(_GroupSort.name, AppStrings.sortByName),
            _sortItem(_GroupSort.bookCount, AppStrings.groupSortByBookCount),
          ],
        ),
        // 中间标题（参考版 AppModalBottomSheet.kt:195-205）
        Expanded(
          child: Text(
            AppStrings.groupManageTitle,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        // 右侧「+」下拉菜单（参考版 GroupManageSheet.kt:146-201：
        // MediumTonalButton(Icons.Default.Add) + RoundDropdownMenu。
        // 参考版菜单 4 项中「AI 智能分组」「标签分组同步」在本仓库无对应
        // 实现，不新增（任务约束）；标签同步语义由标签规则 sheet 内
        // 「应用归组」承担）
        PopupMenuButton<String>(
          key: const ValueKey('group-add-entry'),
          tooltip: AppStrings.addAction,
          icon: const Icon(Symbols.add_rounded),
          onSelected: _handleAddMenu,
          itemBuilder: (_) => [
            PopupMenuItem(
              value: 'add',
              child: Row(
                children: [
                  const Icon(Symbols.add_rounded, size: 20),
                  const SizedBox(width: 8),
                  Text(AppStrings.newGroup),
                ],
              ),
            ),
            PopupMenuItem(
              key: const ValueKey('group-tag-rules-entry'),
              value: 'tag_rules',
              child: Row(
                children: [
                  const Icon(Symbols.rule_rounded, size: 20),
                  const SizedBox(width: 8),
                  Text(AppStrings.tagGroupRulesEntry),
                ],
              ),
            ),
          ],
        ),
      ],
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

  Widget _buildBody(BuildContext context) {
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
      // 空态提示为我方对参考版的有意保留差异（参考版网格空态无文案，
      // GroupManageSheet.kt:223-257 无 empty 分支）
      return EmptyState(
        icon: Symbols.folder_special_rounded,
        title: AppStrings.groupEmpty,
        subtitle: AppStrings.groupEmptyHint,
      );
    }
    return _buildGrid(context);
  }

  /// 160dp 自适应网格（参考版 GroupManageSheet.kt:223-231：
  /// LazyVerticalGrid(GridCells.Adaptive(160.dp))，横纵间距 8dp）
  Widget _buildGrid(BuildContext context) {
    final groups = _displayGroups;
    // 手动排序模式下支持拖拽（沿用整页时代语义；参考版恒可拖）
    final canReorder = _sort == _GroupSort.order;
    return LayoutBuilder(
      builder: (context, constraints) {
        // GridCells.Adaptive(min)：列数 = floor(可用宽 / 160)，至少 1
        final columns =
            (constraints.maxWidth / _kGroupCardMinWidth).floor().clamp(1, 6);
        final cellWidth =
            (constraints.maxWidth - _kGroupGridSpacing * (columns - 1)) /
            columns;
        return GridView.builder(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: groups.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: _kGroupGridSpacing,
            crossAxisSpacing: _kGroupGridSpacing,
            mainAxisExtent: _kGroupCardExtent,
          ),
          itemBuilder: (context, index) {
            final group = groups[index];
            final card = _buildCardWidget(context, group);
            if (!canReorder) return card;
            return DragTarget<BookGroup>(
              onWillAcceptWithDetails: (details) =>
                  _onGridHover(details.data, index),
              onMove: (details) => _onGridHover(details.data, index),
              builder: (context, candidates, rejected) =>
                  LongPressDraggable<BookGroup>(
                data: group,
                // 长按起手 + 触感反馈（参考版 longPressDraggableHandle
                // GroupManageSheet.kt:321-328；LongPressDraggable 内建
                // hapticFeedbackOnStart）
                feedback: SizedBox(
                  width: cellWidth,
                  height: _kGroupCardExtent,
                  // 拖拽中 elevation 8（参考版 :306-313 拖拽 elevation
                  // 动画到 8dp）
                  child: _buildCardWidget(context, group, dragging: true),
                ),
                childWhenDragging: Opacity(
                  opacity: 0.2,
                  child: _buildCardWidget(context, group),
                ),
                onDragStarted: () =>
                    setState(() => _dragList = [..._sortedGroups]),
                // [审查建议 1 | 20261227] 拖动被系统取消（无落点、指针被
                // 夺走等）：清除临时列表回落到 _sortedGroups，避免滞留旧
                // 列表。实测框架取消路径也会经 _DragAvatar.finishDrag
                // (canceled) → onDragEnd(wasAccepted=false) → _finishDrag
                // 清除副本，此处为显式双保险（语义直白、不依赖框架内部
                // 行为），与 _loadGroups 成功后的清除共同兜底。
                onDraggableCanceled: (velocity, offset) {
                  if (mounted) setState(() => _dragList = null);
                },
                onDragEnd: (_) => _finishDrag(),
                child: card,
              ),
            );
          },
        );
      },
    );
  }

  /// 分组卡片（参考版 GroupManageGridItem GroupManageSheet.kt:290-377：
  /// 圆角 12 卡片、组名至多两行 + 12dp 编辑图标、副标题、显示开关；
  /// 我方另保留封面、行菜单（分配书籍/编辑/删除）与伴生组保护）
  Widget _buildCardWidget(
    BuildContext context,
    BookGroup group, {
    bool dragging = false,
  }) {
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
    return Card(
      key: ValueKey(group.groupId),
      margin: EdgeInsets.zero,
      elevation: dragging ? 8 : 1,
      // 参考版 GlassCard 圆角 12（GroupManageSheet.kt:310-313）
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(
          children: [
            Expanded(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: BookCover(
                  coverUrl: group.cover,
                  bookName: group.groupName,
                  width: 40,
                  height: 54,
                  borderRadius: 4,
                  // [LAYOUT_PLAN P4] 补 heroTag（分组以 groupId 唯一，避免列表重复 tag）
                  heroTag: 'book-cover:group:${group.groupId}',
                ),
                title: Row(
                  children: [
                    Flexible(
                      child: Text(
                        group.groupName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        // [LAYOUT_PLAN P3] 列表行字级走 M3 Type Scale
                        style: textTheme.titleSmall?.copyWith(
                          color: group.show ? null : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    // 参考版标题行尾 12dp 编辑图标（GroupManageSheet.kt:
                    // 352-357 AppIcon(AppIcons.Edit, 12.dp)）
                    Icon(
                      Symbols.edit_rounded,
                      size: 12,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
                subtitle: Text(
                  // [批9c 回修 P2-2] 私密组锁定口径下不展示书籍数（规模也是信息）
                  hideCount ? '—' : AppStrings.groupBookCount(count),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                // [智能伴生分组 D3] 伴生/系统组点按 = 编辑（改名）；普通组保持
                // 原有「分配书籍」点按语义
                onTap: () => protectedGroup
                    ? _showEditDialog(group: group)
                    : _assignBooks(group),
              ),
            ),
            Row(
              children: [
                const Spacer(),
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
                          style: TextStyle(color: cs.error),
                        ),
                      ),
                  ],
                ),
                // 显示/隐藏开关（参考版 TinySwitch GroupManageSheet.kt:
                // 369-372 → upGroup(copy(show = isChecked))）
                Tooltip(
                  message: group.show
                      ? AppStrings.groupShowOnShelf
                      : AppStrings.groupHideOnShelf,
                  child: Switch(
                    value: group.show,
                    onChanged: (_) => _toggleShow(group),
                  ),
                ),
              ],
            ),
          ],
        ),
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
        // [2.0.533 验收六 修复] 分配/移出书籍后卡片书籍数立即刷新：
        // 计数在 _bookCountOf 里经 ref.read(bookshelfNotifierProvider)
        // 取数，本面板未 watch 该 Provider，通知器 refresh 后不会自动
        // 触发重建——不显式 setState 的话卡片要等面板重开才显示新数量
        // （数据库已正确，仅面板停留旧值）。上方 refresh 完成后
        // state.books 已含新组掩码，此处 setState 即读到新计数；只重建
        // 一次，无多余刷新（分组元数据未变，不必 _loadGroups 重拉）。
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.groupAssignUpdated(group.groupName))),
        );
      }
    } catch (e) {
      _showError(AppStrings.groupAssignFailed(errorMessage(e)));
    }
  }
}