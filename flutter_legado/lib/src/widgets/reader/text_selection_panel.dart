// [UI-fix v2.0.1 | 2026-08-06] 阅读器正文长按选择 + 9 项操作菜单（P0-1 审计修复） — Qoder
//
// 对齐 Android 原版 ReadBookActivity + TextActionMenu（content_select_action.xml）：
// 长按正文 → 选中文本 → 弹出操作菜单（替换/复制/书签/高亮/朗读/词典/搜正文/浏览器/分享）。
//
// 选区方案（最小侵入）：
// Flutter 侧正文为排版引擎分页后的逐行 Text 渲染（非 SelectableText，且处于
// PageView / 滚动容器中），原地实现拖拽手柄跨行选区代价过大。故采用任务建议的
// 段落选区面板：长按段落 → 底部面板展示整段 SelectableText（原生长按取词 /
// 拖拽手柄精细调整选区）+ 操作菜单。默认操作文本为整段，选区变化后以选区为准。
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/book_marking/book_marking_notifier.dart';
import '../../providers/providers.dart';
import '../../providers/reader/reader_notifier.dart';
import '../../screens/reader_config_panel.dart';
import 'marking_sheet.dart';
import 'reader_text_selection.dart' show kReaderSelectionHandleRadius;
import 'selection_menu_actions.dart';
import 'text_select_menu_config_sheet.dart';
import '../../utils/error_message.dart';

/// 高亮配色（对齐原版 HighlightStyle 多色能力，颜色写入 BookHighlight.style JSON）
const List<Color> kHighlightColors = [
  Color(0xFFFFE082), // 琥珀
  Color(0xFFA5D6A7), // 绿
  Color(0xFF90CAF9), // 蓝
  Color(0xFFF48FB1), // 粉
  Color(0xFFFFCC80), // 橙
];

/// 选区起点在章节正文中的 UTF-16 偏移（批34b P3-2；批7b-2b P1-1 修正）
///
/// [paragraphText] 为段落渲染文本（含首行缩进全角空格），[chapterPos] 为
/// 段落正文（trim 后）在章节中的起始偏移。缩进列不在章节正文中，故精细
/// 选区定位后须扣除缩进宽度；未精细选择（整段）时直接取段落起点。
///
/// [selectionStart] 为选区在 [paragraphText] 中的原始起点（相对段落），
/// 优先使用——段落内重复词时 `indexOf` 只能取第一次出现，会错位；
/// 未提供时回退 `indexOf`（兼容旧调用/测试）。
int chapterOffsetOfSelection({
  required String paragraphText,
  required int chapterPos,
  required String selection,
  required bool fineSelection,
  int? selectionStart,
}) {
  final indent = paragraphText.length - paragraphText.trimLeft().length;
  if (!fineSelection || selection.isEmpty) return chapterPos;
  int index;
  if (selectionStart != null) {
    // 选区原文可能含前导空白（会被 _selectedText trim），偏移同步前移
    final leading = selection.length - selection.trimLeft().length;
    index = selectionStart + leading;
  } else {
    index = paragraphText.indexOf(selection);
    if (index < 0) return chapterPos;
  }
  final bodyLength = paragraphText.length - indent;
  final bodyIndex = (index - indent).clamp(0, bodyLength);
  return chapterPos + bodyIndex;
}

/// 构造 highlights 表的 BookHighlight JSON（契约 §2.36 / DB v99）
///
/// [chapterPos] 为选区起点在**章节正文**中的 UTF-16 偏移，调用方须先经
/// [chapterOffsetOfSelection] 扣除首行缩进全角空格；`chapterPosEnd` 默认由
/// 选中文本长度推出，字符级选区（R49）可显式传入精确半开终点，避免跨行/
/// 跨段/含图片占位符时按长度推导出错。样式对齐参考版
/// `{"type":"background","color":"#AARRGGBB"}`，阅读页渲染侧由
/// `parseSavedHighlightStyle` 解析（见 saved_highlight_render.dart）。
Map<String, dynamic> buildBookHighlightJson({
  required Book book,
  required int chapterIndex,
  required String chapterUrl,
  required String chapterName,
  required int chapterPos,
  required String selectedText,
  required Color color,
  String note = '',
  int? chapterPosEnd,
}) {
  return <String, dynamic>{
    'time': 0, // 0 时由 Rust 侧自动分配主键
    'bookUrl': book.bookUrl,
    'chapterUrl': chapterUrl,
    'bookName': book.name,
    'bookAuthor': book.author,
    'chapterIndex': chapterIndex,
    'chapterPos': chapterPos,
    'chapterPosEnd': chapterPosEnd ?? chapterPos + selectedText.length,
    'layoutTitleLength': 0,
    'chapterName': chapterName,
    'bookText': selectedText,
    'style': jsonEncode({
      'type': 'background',
      'color':
          '#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}',
    }),
    'note': note,
  };
}

/// 选区前后文片段（锚点消歧用；各最多 24 个 UTF-16 单元）
///
/// [selectedEnd] 提供时以绝对半开终点为准（R56 P3-9）：跨段/CRLF 选区
/// 提取文本只含 `\n`（1 字符）而章节正文段间是 `\r\n`（2 字符），按文本
/// 长度推算会把 after 片段起点算早。
({String before, String after}) markingContextAround(
  String content,
  int position,
  int selectedLength, {
  int? selectedEnd,
}) {
  if (content.isEmpty) return (before: '', after: '');
  const span = 24;
  final start = position.clamp(0, content.length);
  final end = (selectedEnd ?? (start + selectedLength)).clamp(
    0,
    content.length,
  );
  return (
    before: content.substring((start - span).clamp(0, content.length), start),
    after: content.substring(end, (end + span).clamp(0, content.length)),
  );
}

/// 打开「笔记」Sheet（划词菜单 menu_mark，对齐参考版 MarkingSheet）
///
/// [fineSelection] 为 true 时按选区文本在段落中的位置计算章节偏移；
/// 否则按段落起点。[absoluteChapterPos]（R49 字符级选区）为章节**绝对**
/// UTF-16 起点，提供时直接使用，不再经 [chapterOffsetOfSelection] 换算
/// （字符级偏移本身就是章节绝对偏移，换算会二次扣缩进）。
/// 书籍/章节信息取自当前阅读状态。
Future<void> openMarkingForSelection(
  BuildContext context,
  WidgetRef ref, {
  required String paragraphText,
  required int chapterPos,
  required String selectedText,
  required bool fineSelection,
  int? selectionStart,
  int? absoluteChapterPos,
  int? absoluteChapterEnd,
  int? chapterIndex,
  String? chapterTitle,
  VoidCallback? onBeforeOpen,
}) async {
  final state = ref.read(readerNotifierProvider);
  final book = state.currentBook;
  if (book == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppStrings.noteNoBook),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    return;
  }
  final chapter = state.currentChapter;
  // [P2-2] 加载冻结帧：优先使用调用方传入的分页快照，避免慢源切章时
  // 屏幕仍是旧章而 state 已是新章（章号/标题/正文错配）
  final effectiveChapterIndex = chapterIndex ?? state.currentChapterIndex;
  final effectiveChapterTitle = chapterTitle ?? chapter?.title ?? '';
  final position = absoluteChapterPos ??
      chapterOffsetOfSelection(
        paragraphText: paragraphText,
        chapterPos: chapterPos,
        selection: selectedText,
        fineSelection: fineSelection,
        selectionStart: selectionStart,
      );
  final trimmedSelected = selectedText.trim();
  final contextAround = markingContextAround(
    state.chapterContent,
    position,
    trimmedSelected.length,
    // [R56 P3-9] 字符级选区已知绝对半开终点时直接采用，避免 CRLF/跨段
    // 提取文本与章节原文长度不一致导致 after 片段偏 1 个字符。
    selectedEnd: absoluteChapterEnd,
  );
  final navigator = Navigator.of(context, rootNavigator: true);
  final navigatorContext = navigator.context;
  // [P3-4] 先收起面板/浮条，再做可能较慢的锚点查询，避免慢查询期间双开
  onBeforeOpen?.call();
  // [P2-6] 同锚点再次打开：直接进入编辑模式，预填样式/备注，避免空备注覆盖
  BookMarking? existing;
  try {
    existing = await ref
        .read(bookMarkingNotifierProvider.notifier)
        .findExisting(
          bookName: book.name,
          bookAuthor: book.author,
          chapterIndex: effectiveChapterIndex,
          chapterPosition: position,
          selectedText: trimmedSelected,
        );
  } catch (_) {
    // 查找失败按新建处理（保存仍可正常落库）
  }
  if (!navigatorContext.mounted) return;
  await MarkingSheet.show(
    navigatorContext,
    bookName: book.name,
    bookAuthor: book.author,
    bookUrl: book.bookUrl,
    chapterIndex: effectiveChapterIndex,
    chapterName: effectiveChapterTitle,
    chapterPosition: position,
    selectedText: trimmedSelected,
    contextBefore: contextAround.before,
    contextAfter: contextAround.after,
    existing: existing,
  );
}

/// 正文长按选择操作面板
///
/// 对标原版 TextActionMenu 的菜单项清单（顺序对齐 content_select_action.xml）。
// [UI-fix v2.0.1 | 2026-08-06] 新建长按操作面板 — Qoder
class TextSelectionPanel extends ConsumerStatefulWidget {
  /// 长按命中的段落全文（默认操作文本）
  final String text;

  /// 段落在章节正文中的起始字符偏移（ParagraphInfo.startIndex；
  /// 批34 起为章节全局偏移，不再是恒 0）
  final int chapterPos;

  /// [P2-2] 分页快照章节索引（加载冻结帧时 state 可能已是新章）
  final int? chapterIndex;

  /// [P2-2] 分页快照章节标题
  final String? chapterTitle;

  /// [R49] 字符级选区文本（面板打开即作为默认操作对象）
  final String? initialSelectedText;

  /// [R49] 上述选区在 [text]（段落渲染文本）中的起始下标
  final int? initialSelectionStart;

  /// [R49] 上述选区的章节绝对起点（笔记/高亮直接用，不再扣缩进）
  final int? initialSelectionChapterPos;

  /// [R49] 上述选区的章节绝对终点（半开，高亮 chapterPosEnd 用）
  final int? initialSelectionChapterEnd;

  const TextSelectionPanel({
    super.key,
    required this.text,
    this.chapterPos = 0,
    this.chapterIndex,
    this.chapterTitle,
    this.initialSelectedText,
    this.initialSelectionStart,
    this.initialSelectionChapterPos,
    this.initialSelectionChapterEnd,
  });

  /// 弹出面板
  static Future<void> show(
    BuildContext context, {
    required String text,
    int chapterPos = 0,
    int? chapterIndex,
    String? chapterTitle,
    String? initialSelectedText,
    int? initialSelectionStart,
    int? initialSelectionChapterPos,
    int? initialSelectionChapterEnd,
  }) {
    if (text.trim().isEmpty) return Future.value();
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TextSelectionPanel(
        text: text,
        chapterPos: chapterPos,
        chapterIndex: chapterIndex,
        chapterTitle: chapterTitle,
        initialSelectedText: initialSelectedText,
        initialSelectionStart: initialSelectionStart,
        initialSelectionChapterPos: initialSelectionChapterPos,
        initialSelectionChapterEnd: initialSelectionChapterEnd,
      ),
    );
  }

  @override
  ConsumerState<TextSelectionPanel> createState() => _TextSelectionPanelState();
}

class _TextSelectionPanelState extends ConsumerState<TextSelectionPanel> {
  /// 用户通过原生选区手柄选中的文本（空表示未精细选择，回退整段）
  String _userSelected = '';

  /// 选区在段落文本中的原始起点（相对段落；P1-1 修复重复词错位）
  int? _userSelectionStart;

  /// 是否展开高亮配色行（手工高亮二级入口，保留既有能力）
  bool _showHighlightColors = false;

  /// 上次使用的高亮颜色（会话内记忆，对齐原版 highlightLastStyle 的简化版）
  static Color _lastHighlightColor = kHighlightColors.first;

  /// [批4d] 拖选振动节流（避免每个字符都触发马达）
  DateTime _lastSelectHapticAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// [R49] 当前操作文本是否仍是正文选区的初始选区
  ///
  /// 为 true 时笔记/高亮直接用章节绝对偏移；用户在面板内重新划选后置
  /// false，回落到「段落相对 + 扣缩进」的既有换算。
  bool _useInitialSelection = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialSelectedText;
    if (initial == null || initial.trim().isEmpty) return;
    _userSelected = initial;
    _userSelectionStart = widget.initialSelectionStart;
    _useInitialSelection = widget.initialSelectionChapterPos != null;
  }

  /// 起选/拖选手柄触发 selectVibrator；参考 LongPress/TextHandleMove
  void _maybeSelectHaptic(SelectionChangedCause? cause) {
    if (cause != SelectionChangedCause.drag &&
        cause != SelectionChangedCause.longPress) {
      return;
    }
    final cfg = ref.read(readerAdvConfigProvider);
    if (!(cfg?.selectVibrator ?? false)) return;
    final now = DateTime.now();
    if (now.difference(_lastSelectHapticAt).inMilliseconds < 60) return;
    _lastSelectHapticAt = now;
    HapticFeedback.selectionClick();
  }

  /// 当前操作文本：优先取用户选区，未选择时为整段
  String get _selectedText {
    final selected = _userSelected.trim();
    return selected.isEmpty ? widget.text.trim() : selected;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cfg = ref.watch(readerAdvConfigProvider) ?? ReaderAdvancedConfig();
    final menuView = SelectionMenuConfig.decode(cfg.textSelectMenuConfig).view;
    // [设备验收缺陷 | 2026-11-13] 面板内容在小屏/大字号下（文本块最高
    // 0.3 屏 + 操作行 + 展开的配色行 + Sheet 自带走纸）会超过底部 Sheet
    // 可用高度。原实现 Column 不可滚动，超屏部分被挤出 RenderFlex 的
    // layout 尺寸之外——虽然仍被绘制（可见），但 RenderFlex 只在自身
    // size 内命中测试，导致最底部「高亮颜色」行看得见却点不到，手工
    // 高亮入口在真机上完全不可用。改为外层单一纵向滚动容器承载整列：
    //   · 内层文本块保留自身 SingleChildScrollView 与 0.3 屏高度上限，
    //     两轴/内外滚动互不抢占（内层有界，外层仅在内容超屏时滚动）；
    //   · 底部留出安全区 + 8dp，保证最后一个可交互元素下方的点击余量；
    //   · 键盘唤起时以 viewInsets 抬升，避免操作区被遮挡 — 全栈工程师
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          key: const ValueKey('selection-panel-scroll'),
          padding: EdgeInsets.fromLTRB(
            16,
            12,
            16,
            8 + MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.dividerColor.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    AppStrings.selectedText,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // [设备验收缺陷 | 2026-11-13] 字数文本改为弹性收缩：320dp /
                  // 大字号下「已选文本 + 字数 + 高亮/关闭」整行曾横向溢出
                  // 59px，行尾「关闭」被推出 Row 尺寸而无法命中（同属
                  // 「可见不可点」），高亮/关闭必须始终可达。
                  Expanded(
                    child: Text(
                      AppStrings.charCount('${_selectedText.length}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
                  // [批7b-2a] menu_mark 改为「笔记」后，手工高亮保留为面板内
                  // 二级入口（参考版无独立高亮项；既有 highlightAdd 能力不删）
                  TextButton(
                    key: const ValueKey('selection-panel-highlight'),
                    onPressed: () => setState(
                      () => _showHighlightColors = !_showHighlightColors,
                    ),
                    child: Text(AppStrings.highlightLabel),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(AppStrings.closeLabel),
                  ),
                ],
              ),
              // 段落选区：原生 SelectableText（长按取词 + 拖拽手柄精细调整）
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.5,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.3,
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      widget.text,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                      onSelectionChanged: (selection, cause) {
                        _maybeSelectHaptic(cause);
                        final text = widget.text;
                        // [R56 P2-5] 折叠点击（点一下文本块）不是新的字符
                        // 选区：不得据此关闭初始选区（旧实现先置
                        // `_useInitialSelection=false` 并清空 `_userSelected`，
                        // 一次误触就让操作对象静默退回整段）。
                        if (!selection.isValid || selection.isCollapsed) {
                          return;
                        }
                        // 用户在面板内重新划选：不再使用正文选区的绝对偏移
                        _useInitialSelection = false;
                        final start = selection.start.clamp(0, text.length);
                        final end = selection.end.clamp(0, text.length);
                        setState(() {
                          _userSelected = text.substring(start, end);
                          _userSelectionStart = start;
                        });
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                AppStrings.selectionPanelHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
              const SizedBox(height: 8),
              // 操作菜单（批4c：按选择菜单配置排序/分区）
              // [审查 P2-1] 动作可横向滚动，管理按钮固定在滚动区外，
              // 避免 360dp 下被挤出屏幕后折叠组不可达。
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      key: const ValueKey('selection-panel-actions-scroll'),
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final def in menuView.active)
                            _actionItem(
                              def,
                              showIcon: cfg.showSelectMenuIcon,
                              onTap: _panelAction(def.id),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 24,
                    child: VerticalDivider(
                      width: 1,
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('selection-panel-manage'),
                    tooltip: AppStrings.manageSelectionMenu,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.settings_outlined, size: 20),
                    onPressed: () => unawaited(
                      TextSelectMenuConfigSheet.showForReader(
                        context,
                        ProviderScope.containerOf(context, listen: false),
                      ),
                    ),
                  ),
                ],
              ),
              // 高亮配色行（多色高亮，对齐原版 HighlightStyle）
              // [设备验收缺陷 | 2026-11-13] 窄屏/大字号下 5 色 + 标签可能
              // 横向溢出 Row 尺寸（同样会「可见不可点」），故配色行横向可滚。
              AnimatedSize(
                duration: const Duration(milliseconds: 150),
                child: _showHighlightColors
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SingleChildScrollView(
                          key: const ValueKey('selection-panel-colors-scroll'),
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              Text(
                                AppStrings.highlightColor,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.outline,
                                ),
                              ),
                              const SizedBox(width: 12),
                              for (var i = 0; i < kHighlightColors.length; i++)
                                Padding(
                                  padding: const EdgeInsets.only(right: 12),
                                  child: InkWell(
                                    key: ValueKey('highlight-color-$i'),
                                    onTap: () => _openHighlightDialog(
                                      kHighlightColors[i],
                                    ),
                                    customBorder: const CircleBorder(),
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: kHighlightColors[i],
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color:
                                              kHighlightColors[i] ==
                                                  _lastHighlightColor
                                              ? theme.colorScheme.primary
                                              : theme.dividerColor,
                                          width:
                                              kHighlightColors[i] ==
                                                  _lastHighlightColor
                                              ? 2.5
                                              : 1,
                                        ),
                                      ),
                                      child:
                                          kHighlightColors[i] ==
                                              _lastHighlightColor
                                          ? Icon(
                                              Icons.check,
                                              size: 18,
                                              color:
                                                  theme.colorScheme.onSurface,
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionItem(
    SelectionMenuItemDef def, {
    required bool showIcon,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return InkWell(
      key: ValueKey('selection-panel-action-${def.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIcon) ...[
              Icon(def.icon, size: 22, color: theme.colorScheme.primary),
              const SizedBox(height: 4),
            ],
            Text(def.label, style: theme.textTheme.labelSmall),
          ],
        ),
      ),
    );
  }

  VoidCallback _panelAction(String id) {
    // [审查 P3] 面板动作统一走 selection_menu_actions，避免与浮条
    // 各维护一份实现（书签也在此统一为先收起面板再落库）。
    switch (id) {
      case SelectionMenuIds.copy:
        return () => unawaited(selectionCopy(context, _selectedText, _close));
      case SelectionMenuIds.share:
        return () => unawaited(selectionShare(context, _selectedText, _close));
      case SelectionMenuIds.browser:
        return () =>
            unawaited(selectionOpenBrowser(context, _selectedText, _close));
      case SelectionMenuIds.aloud:
        return () => unawaited(
          selectionReadAloud(
            ref,
            context,
            selectedText: _selectedText,
            paragraphText: widget.text,
            chapterPos: widget.chapterPos,
            chapterIndex: widget.chapterIndex,
            onDone: _close,
          ),
        );
      case SelectionMenuIds.bookmark:
        return () => unawaited(
          selectionAddBookmark(
            ref,
            context,
            selectedText: _selectedText,
            chapterPos: widget.chapterPos,
            chapterIndex: widget.chapterIndex,
            chapterTitle: widget.chapterTitle,
            onDone: _close,
          ),
        );
      case SelectionMenuIds.mark:
        return () => unawaited(
          openMarkingForSelection(
            context,
            ref,
            paragraphText: widget.text,
            chapterPos: widget.chapterPos,
            // 精细选区传原文（保留前导空白）；空白-only 回退整段 trim 文本
            selectedText: _userSelected.trim().isNotEmpty
                ? _userSelected
                : _selectedText,
            fineSelection: _userSelected.trim().isNotEmpty,
            selectionStart: _userSelectionStart,
            // [R49] 正文字符级选区：章节绝对偏移直接进笔记锚点
            absoluteChapterPos: _useInitialSelection
                ? widget.initialSelectionChapterPos
                : null,
            // [R56 P3-9] 绝对半开终点（跨段/CRLF 前后文片段对齐）
            absoluteChapterEnd: _useInitialSelection
                ? widget.initialSelectionChapterEnd
                : null,
            chapterIndex: widget.chapterIndex,
            chapterTitle: widget.chapterTitle,
            onBeforeOpen: _close,
          ),
        );
      case SelectionMenuIds.dict:
        return () => selectionLookupDict(context, _selectedText, _close);
      case SelectionMenuIds.replace:
        return () => selectionReplace(context, _selectedText, _close);
      case SelectionMenuIds.edit:
        return () => selectionEdit(ref, context, _close);
      case SelectionMenuIds.search:
        return () =>
            selectionSearchContent(ref, context, _selectedText, _close);
      default:
        return () {};
    }
  }

  void _close() {
    if (mounted) Navigator.of(context).pop();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  // ===== 菜单动作（顺序对齐原版 TextSelectMenuItem） =====

  /// 高亮样式/笔记 Dialog（对齐 HighlightStyleDialog 配色 + HighlightNoteDialog 笔记）
  ///
  /// [2.0.521 实机验收附带修复 | 全库扫描补充] 面板提取为自持 StatefulWidget
  /// （[_HighlightStyleSheet]，照 bookshelf_screen `_AddByUrlDialog` 模式）：
  /// 备注输入控制器与颜色选择 ValueNotifier 均在 State 内创建、dispose 中随
  /// 子树卸载统一释放。旧写法在 showModalBottomSheet 返回后立即 dispose
  /// selectedColor，且 noteCtrl 从未释放——底部面板退场动画期间子树仍挂载，
  /// 键盘收展（viewInsets 变化驱动 Padding 重建）等会访问已释放对象
  /// （框架断言）或造成控制器泄漏。外观、提示文字与确认/取消结果不变：
  /// 确认回传所选颜色 + 备注原文（trim 仍在本方法），取消回传 null。
  Future<void> _openHighlightDialog(Color color) async {
    final result = await showModalBottomSheet<_HighlightSheetResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _HighlightStyleSheet(initialColor: color),
    );
    if (result == null || !mounted) return;
    await _saveHighlight(result.color, note: result.note.trim());
  }

  /// 高亮：对齐原版 menu_highlight → createHighlight + ReadBook.addHighlight
  ///
  /// BookHighlight JSON 字段对齐 API_CONTRACT.md §2.36（DB v99 highlights 表）。
  Future<void> _saveHighlight(Color color, {String note = ''}) async {
    final state = ref.read(readerNotifierProvider);
    final book = state.currentBook;
    if (book == null) {
      _toast(AppStrings.highlightNoBook);
      return;
    }
    final chapter = state.currentChapter;
    // [P2-2] 分页快照章号/标题优先；chapterUrl 从目录按快照章号取
    final effectiveChapterIndex =
        widget.chapterIndex ?? state.currentChapterIndex;
    var chapterUrl = chapter?.url ?? '';
    var chapterName = chapter?.title ?? '';
    if (effectiveChapterIndex >= 0 &&
        effectiveChapterIndex < state.chapters.length) {
      final snapshotChapter = state.chapters[effectiveChapterIndex];
      chapterUrl = snapshotChapter.url;
      chapterName = snapshotChapter.title;
    }
    chapterName = widget.chapterTitle ?? chapterName;
    final selected = _selectedText;
    // [批34b P3-2] 段落渲染文本含首行缩进全角空格（不在章节正文中），
    // 章节偏移须扣除缩进列，否则高亮区间整体右移 — full-stack-engineer
    // [R49] 正文字符级选区：章节绝对偏移直接用，终点取显式半开值
    final absoluteStart = _useInitialSelection
        ? widget.initialSelectionChapterPos
        : null;
    final chapterPos =
        absoluteStart ??
        chapterOffsetOfSelection(
          paragraphText: widget.text,
          chapterPos: widget.chapterPos,
          selection: _userSelected,
          fineSelection: _userSelected.trim().isNotEmpty,
          selectionStart: _userSelectionStart,
        );
    final highlight = buildBookHighlightJson(
      book: book,
      chapterIndex: effectiveChapterIndex,
      chapterUrl: chapterUrl,
      chapterName: chapterName,
      chapterPos: chapterPos,
      chapterPosEnd: absoluteStart == null
          ? null
          : widget.initialSelectionChapterEnd,
      selectedText: selected,
      color: color,
      note: note,
    );
    try {
      await ref
          .read(bookApiProvider)
          .highlightAdd(highlightJson: jsonEncode(highlight));
      _lastHighlightColor = color;
      // 缺陷修复：正文渲染须按章消费 highlights 表。自增修订号让阅读页
      // 立即重拉当前章并内联渲染（此前保存成功但正文无任何变化）。
      ref.read(bookHighlightsRevisionProvider.notifier).state++;
      _toast(
        note.isEmpty
            ? AppStrings.highlightAdded
            : AppStrings.highlightAndNoteAdded,
      );
      _close();
    } catch (e) {
      _toast(AppStrings.addHighlightFailed(errorMessage(e)));
    }
  }
}

/// 正文长按浮出工具条（对齐参考版浮窗形态）
///
/// [UI_SYNC_REFACTOR S6 | 2026-09-08] 用户裁决 A（对齐参考版浮窗）：
/// 长按段落于按压点浮出工具条（复制/分享/浏览器/朗读/书签/更多）。
/// 「更多」打开保留的段落面板（替换/高亮/词典/搜正文/精细选区等增强
/// 动作不丢失）。注：SelectionArea 在阅读器 PageView 手势栈下长按
/// 不触发（探针实证），故用长按点 Overlay 浮条，行为确定 — Qoder
///
/// [R49 阶段B] 字符级选区路径：
/// - 浮条**非模态**（`TapRegion` 外部点击收起，不再插全屏不透明屏障），
///   页面手柄可在浮条存在时拖动；
/// - 动作作用于**选区文本**（[selectedText]）与选区起点（
///   [selectionStartChapterPos]），不再是整段；
/// - 锚点优先用选区矩形（[selectionBounds]），贴选区下方展开、放不下上翻。
class ReaderSelectionToolbar extends ConsumerWidget {
  /// 按压点全局坐标（工具条锚点）
  final Offset anchor;

  /// 段落全文（[selectedText] 缺失时的动作回退文本）
  final String text;

  /// 选区起始段内位置（书签/朗读定位用，与段落面板同语义）
  final int chapterPos;

  /// [P2-2] 分页快照章节索引/标题（加载冻结帧时优先于阅读状态）
  final int? chapterIndex;
  final String? chapterTitle;

  /// [R49] 精确选区文本（null/空白 = 旧路径，动作作用于整段 [text]）
  final String? selectedText;

  /// [R49] 选区起点（章节绝对 UTF-16 偏移，含）
  final int? selectionStartChapterPos;

  /// [R49] 选区终点（章节绝对 UTF-16 偏移，不含）
  final int? selectionEndChapterPos;

  /// [R49] 选区所在段落渲染文本（朗读回退定位）
  final String? paragraphText;

  /// [R49] 选区所在段落的章节起点
  final int? paragraphChapterPos;

  /// [R49] 选区起点在段落渲染文本中的下标（「更多」面板初值）
  final int? selectionStartInParagraph;

  /// [R49] 选区矩形（全局坐标，浮条锚定）
  final Rect? selectionBounds;

  final VoidCallback onDismiss;

  /// [R49 回修 P1-1] 动作已执行 / 已进入面板：与 [onDismiss] 分离
  ///
  /// [onDismiss] 只收起 Overlay（外部点击、抓手柄等路径复用，选区清理由
  /// 各自逻辑负责）；[onExecuted] 额外通知正文清选区（设计 §5.5
  /// 「进面板/执行动作：清」），避免灰块与手柄驻留、吞掉下一次点击。
  final VoidCallback? onExecuted;

  const ReaderSelectionToolbar({
    super.key,
    required this.anchor,
    required this.text,
    required this.chapterPos,
    this.chapterIndex,
    this.chapterTitle,
    this.selectedText,
    this.selectionStartChapterPos,
    this.selectionEndChapterPos,
    this.paragraphText,
    this.paragraphChapterPos,
    this.selectionStartInParagraph,
    this.selectionBounds,
    required this.onDismiss,
    this.onExecuted,
  });

  /// 动作收尾：收起浮条 + 通知正文清选区
  VoidCallback get _executed => () {
    onDismiss();
    onExecuted?.call();
  };

  /// 动作实际作用文本：字符级选区优先，缺省回退整段
  String get _actionText {
    final selected = selectedText;
    if (selected != null && selected.trim().isNotEmpty) return selected;
    return text;
  }

  /// 动作定位起点：字符级选区起点（章节绝对）优先
  int get _actionChapterPos => selectionStartChapterPos ?? chapterPos;

  String get _actionParagraphText => paragraphText ?? text;

  int get _actionParagraphChapterPos => paragraphChapterPos ?? chapterPos;

  /// 浮出：非模态工具条（字符级选区）/ 点击屏障工具条（旧路径）
  ///
  /// 返回控制器（`dismiss()` / `update()`）；旧调用可忽略返回值。
  static ReaderSelectionToolbarHandle show(
    BuildContext context, {
    required Offset anchor,
    required String text,
    required int chapterPos,
    int? chapterIndex,
    String? chapterTitle,
    String? selectedText,
    int? selectionStartChapterPos,
    int? selectionEndChapterPos,
    String? paragraphText,
    int? paragraphChapterPos,
    int? selectionStartInParagraph,
    Rect? selectionBounds,
    bool? modalBarrier,
    bool selectionHaptic = true,
    VoidCallback? onExecuted,
  }) {
    // [批1a | 2026-10-31] selectVibrator 接线（对标参考版
    // ReadBookRouteScreen selectionHapticsEnabled → ReaderCanvasSurface
    // 选词起选时 HapticFeedback）：选词振动开关开启时长按起选即触发 —
    // 全栈工程师
    // [R49 阶段B] 仍保持「每次起选恰好 1 次」：手柄拖动另有节流振动，
    // 但不再叠加第二次起选振动（reader_wiring_1a_test 断言）。
    // [R56 P3-3] 手柄拖拽松手重弹浮条不算起选（selectionHaptic=false），
    // 不再多打一次振动。
    final container = ProviderScope.containerOf(context);
    if (selectionHaptic &&
        (container.read(readerAdvConfigProvider)?.selectVibrator ?? false)) {
      HapticFeedback.selectionClick();
    }
    final overlay = Overlay.of(context, rootOverlay: true);
    final params = ValueNotifier<_ReaderToolbarParams>(
      _ReaderToolbarParams(
        anchor: anchor,
        text: text,
        chapterPos: chapterPos,
        chapterIndex: chapterIndex,
        chapterTitle: chapterTitle,
        selectedText: selectedText,
        selectionStartChapterPos: selectionStartChapterPos,
        selectionEndChapterPos: selectionEndChapterPos,
        paragraphText: paragraphText,
        paragraphChapterPos: paragraphChapterPos,
        selectionStartInParagraph: selectionStartInParagraph,
        selectionBounds: selectionBounds,
        // 字符级选区块（有精确选区文本）默认非模态，手柄才能继续拖动
        modalBarrier:
            modalBarrier ?? (selectedText == null || selectedText.isEmpty),
      ),
    );
    final handle = ReaderSelectionToolbarHandle._(params);
    final entry = OverlayEntry(
      builder: (overlayContext) {
        final expanded =
            container.read(readerAdvConfigProvider)?.expandTextMenu ?? false;
        final screen = MediaQuery.sizeOf(overlayContext);
        return ValueListenableBuilder<_ReaderToolbarParams>(
          valueListenable: params,
          builder: (context, current, _) {
            // [审查 P2-2/P2-3] 统一由布局代理双向 clamp：窄屏下
            // `width-342` 可能小于 12，底部锚点也可能让菜单越界。
            final toolbar = CustomSingleChildLayout(
              delegate: _ReaderToolbarLayoutDelegate(
                anchor: current.anchor,
                expanded: expanded,
                screenSize: screen,
                selectionBounds: current.selectionBounds,
              ),
              child: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(12),
                color: Theme.of(
                  overlayContext,
                ).colorScheme.surfaceContainerHighest,
                child: ReaderSelectionToolbar(
                  anchor: current.anchor,
                  text: current.text,
                  chapterPos: current.chapterPos,
                  chapterIndex: current.chapterIndex,
                  chapterTitle: current.chapterTitle,
                  selectedText: current.selectedText,
                  selectionStartChapterPos: current.selectionStartChapterPos,
                  selectionEndChapterPos: current.selectionEndChapterPos,
                  paragraphText: current.paragraphText,
                  paragraphChapterPos: current.paragraphChapterPos,
                  selectionStartInParagraph: current.selectionStartInParagraph,
                  selectionBounds: current.selectionBounds,
                  onDismiss: handle.dismiss,
                  onExecuted: onExecuted,
                ),
              ),
            );
            if (current.modalBarrier) {
              return Stack(
                children: [
                  // 旧路径：点击屏障（任意点按收起浮条）
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: handle.dismiss,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  toolbar,
                ],
              );
            }
            // [R49] 非模态：手柄拖拽不被浮条拦截；外部点击仍收起
            return TapRegion(
              groupId: params,
              onTapOutside: (_) => handle.dismiss(),
              child: toolbar,
            );
          },
        );
      },
    );
    handle.attach(entry);
    overlay.insert(entry);
    return handle;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cfg = ref.watch(readerAdvConfigProvider) ?? ReaderAdvancedConfig();
    final view = SelectionMenuConfig.decode(cfg.textSelectMenuConfig).view;
    final items = cfg.expandTextMenu ? view.active : view.primary;
    final buttons = [
      for (final def in items)
        _buildActionButton(
          context,
          def,
          showIcon: cfg.showSelectMenuIcon,
          onTap: _actionFor(context, ref, def.id),
        ),
    ];
    final manage = IconButton(
      key: const ValueKey('selection-menu-manage'),
      tooltip: AppStrings.manageSelectionMenu,
      visualDensity: VisualDensity.compact,
      icon: const Icon(Icons.settings_outlined, size: 20),
      onPressed: () {
        // [设备验收 P2] 不能在 onDismiss 后继续使用浮条的 WidgetRef；
        // 先取稳定 Navigator 与 ProviderContainer，再关闭浮条并打开 Sheet。
        final navigator = Navigator.of(context, rootNavigator: true);
        final container = ProviderScope.containerOf(context, listen: false);
        _executed();
        unawaited(
          TextSelectMenuConfigSheet.showForReader(navigator.context, container),
        );
      },
    );
    final screen = MediaQuery.sizeOf(context);
    final divider = SizedBox(
      height: 24,
      child: VerticalDivider(
        width: 1,
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
    );
    if (cfg.expandTextMenu) {
      // [审查 P2-2] 参考 MultiLineMenuView 的 heightIn(max=300) +
      // verticalScroll；这里按窗口高度封顶并允许纵向滚动，屏底锚点
      // 由布局代理上移，首行与管理按钮仍可达。
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.max(0, screen.width - 24),
          maxHeight: math.max(0, screen.height - 24),
        ),
        child: SingleChildScrollView(
          key: const ValueKey('selection-expanded-scroll'),
          padding: const EdgeInsets.all(4),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [...buttons, manage],
          ),
        ),
      );
    }
    // [审查 P2-1] 一级动作可横向滚动；分隔线、更多、管理固定在
    // 滚动区外，360dp 默认 10 项时仍可点击并进入折叠组。
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: math.max(0, screen.width - 24)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SingleChildScrollView(
              key: const ValueKey('selection-actions-scroll'),
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < buttons.length; i++) ...[
                    if (i > 0) divider,
                    buttons[i],
                  ],
                ],
              ),
            ),
          ),
          divider,
          _buildActionButton(
            context,
            SelectionMenuItemDef(
              id: 'menu_more',
              label: AppStrings.moreActions,
              icon: Icons.more_horiz,
              implemented: true,
            ),
            showIcon: cfg.showSelectMenuIcon,
            onTap: () {
              onDismiss();
              TextSelectionPanel.show(
                context,
                text: text,
                chapterPos: chapterPos,
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                // [R49] 面板打开即按字符级选区执行动作
                initialSelectedText: selectedText,
                initialSelectionStart: selectionStartInParagraph,
                initialSelectionChapterPos: selectionStartChapterPos,
                initialSelectionChapterEnd: selectionEndChapterPos,
              );
              // [R49 回修 P1-1] 进面板即清页面选区（设计 §5.5）：面板首屏
              // 已持有 initialSelectedText，不依赖页面选区；否则灰块/手柄
              // 驻留会吞掉下一次点击。
              onExecuted?.call();
            },
          ),
          manage,
        ],
      ),
    );
  }

  VoidCallback _actionFor(BuildContext context, WidgetRef ref, String id) {
    // [R49] 字符级选区：动作一律作用于选区文本/选区起点；
    // 旧路径（selectedText 为空）行为完全不变。
    // [R49 回修 P1-1] 所有动作统一走 `_executed`：收起浮条 + 清页面选区
    // （设计 §5.5「执行动作：清」；旧行为只收浮条，灰块与手柄驻留）。
    final actionText = _actionText;
    final executed = _executed;
    switch (id) {
      case SelectionMenuIds.copy:
        return () => unawaited(selectionCopy(context, actionText, executed));
      case SelectionMenuIds.share:
        return () => unawaited(selectionShare(context, actionText, executed));
      case SelectionMenuIds.browser:
        return () =>
            unawaited(selectionOpenBrowser(context, actionText, executed));
      case SelectionMenuIds.aloud:
        return () => unawaited(
          selectionReadAloud(
            ref,
            context,
            selectedText: actionText,
            paragraphText: _actionParagraphText,
            chapterPos: _actionChapterPos,
            chapterIndex: chapterIndex,
            onDone: executed,
          ),
        );
      case SelectionMenuIds.bookmark:
        return () => unawaited(
          selectionAddBookmark(
            ref,
            context,
            selectedText: actionText,
            chapterPos: _actionChapterPos,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            onDone: executed,
          ),
        );
      case SelectionMenuIds.mark:
        return () => unawaited(
          openMarkingForSelection(
            context,
            ref,
            paragraphText: _actionParagraphText,
            chapterPos: _actionParagraphChapterPos,
            selectedText: actionText.trim(),
            fineSelection: selectionStartChapterPos != null,
            // [R49] 笔记锚点直接用章节绝对起点，不再按段落文本反查
            absoluteChapterPos: selectionStartChapterPos,
            // [R56 P3-9] 绝对半开终点（跨段/CRLF 前后文片段对齐）
            absoluteChapterEnd: selectionEndChapterPos,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            onBeforeOpen: executed,
          ),
        );
      case SelectionMenuIds.dict:
        return () => selectionLookupDict(context, actionText, executed);
      case SelectionMenuIds.replace:
        return () => selectionReplace(context, actionText, executed);
      case SelectionMenuIds.edit:
        return () => selectionEdit(ref, context, executed);
      case SelectionMenuIds.search:
        return () => selectionSearchContent(ref, context, actionText, executed);
      default:
        return () {};
    }
  }

  Widget _buildActionButton(
    BuildContext context,
    SelectionMenuItemDef def, {
    required bool showIcon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: ValueKey('selection-action-${def.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIcon) ...[
              Icon(
                def.icon,
                size: 22,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 4),
            ],
            Text(def.label, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}

/// [R49] 非模态浮条的可更新参数快照
@immutable
class _ReaderToolbarParams {
  const _ReaderToolbarParams({
    required this.anchor,
    required this.text,
    required this.chapterPos,
    required this.modalBarrier,
    this.chapterIndex,
    this.chapterTitle,
    this.selectedText,
    this.selectionStartChapterPos,
    this.selectionEndChapterPos,
    this.paragraphText,
    this.paragraphChapterPos,
    this.selectionStartInParagraph,
    this.selectionBounds,
  });

  final Offset anchor;
  final String text;
  final int chapterPos;
  final int? chapterIndex;
  final String? chapterTitle;
  final String? selectedText;
  final int? selectionStartChapterPos;
  final int? selectionEndChapterPos;
  final String? paragraphText;
  final int? paragraphChapterPos;
  final int? selectionStartInParagraph;
  final Rect? selectionBounds;

  /// 旧路径为 true（全屏点击屏障）；字符级选区路径为 false（TapRegion）
  final bool modalBarrier;
}

/// [R49] 浮条控制器：收起（选区拖动后重弹走 dismiss + show）
///
/// [R56 P3-1] 移除了无调用方的 `update()`：原 `_ReaderToolbarParams.copyWith`
/// 全字段 `??`，无法把可空字段改回 null，保留会误导后续「就地更新」调用方。
class ReaderSelectionToolbarHandle {
  ReaderSelectionToolbarHandle._(this._params);

  final ValueNotifier<_ReaderToolbarParams> _params;
  OverlayEntry? _entry;
  bool _dismissed = false;

  /// 浮条是否仍显示
  bool get isVisible => !_dismissed && _entry?.mounted == true;

  void attach(OverlayEntry entry) {
    _entry = entry;
  }

  /// 收起浮条（幂等；build 阶段延后一帧执行，避免 OverlayEntry.remove 断言）
  void dismiss() {
    if (_dismissed) return;
    _dismissed = true;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _teardown());
    } else {
      _teardown();
    }
  }

  void _teardown() {
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      // 注意：不能用 `entry.mounted` 判断是否已插入——浮条可能在首次
      // build 前就被收起（mounted=false 但 _overlay 仍指向 Overlay），
      // 此时跳过 remove 会让 dispose 断言失败。
      entry
        ..remove()
        ..dispose();
    }
    _params.dispose();
  }
}

/// 浮条定位：水平方向贴近锚点并限制在 12dp 安全边距内，
/// 垂直方向在屏底时整体上移，避免多行菜单或大字号越界。
class _ReaderToolbarLayoutDelegate extends SingleChildLayoutDelegate {
  final Offset anchor;
  final bool expanded;
  final Size screenSize;

  /// [R49] 选区矩形（全局坐标）：有值时按参考版规则贴选区落位
  final Rect? selectionBounds;

  const _ReaderToolbarLayoutDelegate({
    required this.anchor,
    required this.expanded,
    required this.screenSize,
    this.selectionBounds,
  });

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final width = math.min(screenSize.width, constraints.maxWidth);
    return BoxConstraints(
      maxWidth: math.max(0, width - 24),
      maxHeight: math.max(0, screenSize.height - 24),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxLeft = math.max(12.0, size.width - childSize.width - 12);
    final maxTop = math.max(12.0, size.height - childSize.height - 12);
    final bounds = selectionBounds;
    if (bounds != null) {
      // 参考版 TextMenuPositionProvider：默认贴选区下沿展开，并让整个
      // 选区与末端手柄留在浮层外（行底圆直径 14dp + 4dp 间距）；下方
      // 放不下则上翻到选区上沿。
      const handleClearance =
          kReaderSelectionHandleRadius * 2 + 4; // 14 + 4
      final below = bounds.bottom + handleClearance;
      final above = bounds.top - childSize.height - 4;
      final top = (size.height - below >= childSize.height
              ? below
              : (above >= 12 ? above : below))
          .clamp(12.0, maxTop)
          .toDouble();
      final left = (bounds.center.dx - childSize.width / 2)
          .clamp(12.0, maxLeft)
          .toDouble();
      return Offset(left, top);
    }
    final left = expanded
        ? 12.0
        // [审查 P2-3] 320dp 下 width-342 小于下界，先保证上界不小于 12。
        : (anchor.dx - 150).clamp(12.0, maxLeft).toDouble();
    final top = (anchor.dy - 64).clamp(12.0, maxTop).toDouble();
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(covariant _ReaderToolbarLayoutDelegate oldDelegate) =>
      anchor != oldDelegate.anchor ||
      expanded != oldDelegate.expanded ||
      screenSize != oldDelegate.screenSize ||
      selectionBounds != oldDelegate.selectionBounds;
}

/// 高亮样式/笔记面板确认结果（[_HighlightStyleSheet] 回传值；取消回传 null）
class _HighlightSheetResult {
  const _HighlightSheetResult({required this.color, required this.note});

  /// 所选高亮颜色
  final Color color;

  /// 备注原文（trim 由调用方 [_TextSelectionPanelState._openHighlightDialog] 处理）
  final String note;
}

/// 高亮样式/笔记底部面板（自持生命周期）。
///
/// [2.0.521 实机验收附带修复 | 全库扫描补充] 备注控制器与颜色选择
/// ValueNotifier 在 State 内创建、dispose 中随子树卸载统一释放（退场动画
/// 结束后才释放，动画窗口内不存在已释放对象的访问路径）。UI 结构与旧内联
/// builder 完全一致（配色行/备注输入/取消/保存高亮），仅对象生命周期归属变化。
class _HighlightStyleSheet extends StatefulWidget {
  const _HighlightStyleSheet({required this.initialColor});

  /// 打开面板时的初始高亮颜色
  final Color initialColor;

  @override
  State<_HighlightStyleSheet> createState() => _HighlightStyleSheetState();
}

class _HighlightStyleSheetState extends State<_HighlightStyleSheet> {
  late final TextEditingController _noteCtrl;
  late final ValueNotifier<Color> _selectedColor;

  @override
  void initState() {
    super.initState();
    _noteCtrl = TextEditingController();
    _selectedColor = ValueNotifier<Color>(widget.initialColor);
  }

  @override
  void dispose() {
    // 随面板子树卸载统一释放（含退场动画窗口之后），杜绝泄漏与
    // 「used after being disposed」断言
    _noteCtrl.dispose();
    _selectedColor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(AppStrings.highlightLabel,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Text(AppStrings.styleColor,
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          ValueListenableBuilder<Color>(
            valueListenable: _selectedColor,
            builder: (_, current, _) => Row(
              children: [
                for (final c in kHighlightColors)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: InkWell(
                      onTap: () => _selectedColor.value = c,
                      customBorder: const CircleBorder(),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: c == current
                                ? Theme.of(context).colorScheme.primary
                                : Theme.of(context).dividerColor,
                            width: c == current ? 2.5 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _noteCtrl,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: AppStrings.noteOptional,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(AppStrings.cancel),
              ),
              const Spacer(),
              FilledButton(
                onPressed: () => Navigator.pop(
                  context,
                  _HighlightSheetResult(
                    color: _selectedColor.value,
                    note: _noteCtrl.text,
                  ),
                ),
                child: Text(AppStrings.saveHighlight),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
