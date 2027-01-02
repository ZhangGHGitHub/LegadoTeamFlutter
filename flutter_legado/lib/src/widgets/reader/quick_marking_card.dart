// 正文长按「笔记」的快捷标记卡片（对齐参考版 `MarkingSelectionMenu` 内联形态）
//
// 参考版 `MarkingSelectionMenu.kt`（3.26.34）：
// - 卡片跟随选区（与文本菜单同一套落位口径），宽 = 窗口宽 − 32dp；
// - 预设色行：预设色圆点（点按选中、长按以该色为起点微调）+ 取色器按钮；
// - 标记效果行：SOLID/BG/TEXT/WAVE/DASHED/STRIKE/HIGHLIGHT（对应我方
//   `MarkingEffect` 全 7 项）；
// - 备注输入框（占位 `bookmark_mark_note_hint`）；
// - 编辑既有标记时出现删除按钮；
// - 任意变化即刻落库（快捷标记语义），关闭卡片即收起选区。
//
// 本文件只负责卡片**内容**与落库；落位/约束由 `ReaderSelectionToolbar` 的
// 浮层代理给出（与文本菜单同一入口）。
//
// 编写：全栈工程师（批②-3 正文长按菜单）｜ 2027-01-02
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/book_marking/book_marking_notifier.dart';
import '../container_color_dialog.dart';

/// 正文选区快捷标记卡片
///
/// 卡片自带「读取既有标记 → 实时落库 → 删除」全部逻辑，调用方只需给出
/// 选区锚点与书籍/章节上下文，并在关闭时清选区（[onDismiss]）。
class ReaderQuickMarkingCard extends ConsumerStatefulWidget {
  const ReaderQuickMarkingCard({
    super.key,
    required this.bookName,
    required this.bookAuthor,
    required this.bookUrl,
    required this.chapterIndex,
    required this.chapterName,
    required this.chapterPosition,
    required this.selectedText,
    this.contextBefore = '',
    this.contextAfter = '',
    required this.onDismiss,
  });

  /// 书籍信息（跨源关联键 + 创建源指纹）
  final String bookName;
  final String bookAuthor;
  final String bookUrl;

  /// 章节信息
  final int chapterIndex;
  final String chapterName;

  /// 选区在章节正文中的起始偏移
  final int chapterPosition;

  /// 选中文本（未归一化）
  final String selectedText;

  /// 选区前后文（锚点消歧）
  final String contextBefore;
  final String contextAfter;

  /// 关闭卡片（清选区由调用方在 `onDismiss` 里一并处理）
  final VoidCallback onDismiss;

  @override
  ConsumerState<ReaderQuickMarkingCard> createState() =>
      _ReaderQuickMarkingCardState();
}

class _ReaderQuickMarkingCardState
    extends ConsumerState<ReaderQuickMarkingCard> {
  final TextEditingController _noteCtrl = TextEditingController();

  /// 当前效果（默认背景色，对齐参考版 `MarkingEffect.BG.toStyle(DEFAULT_COLOR)`）
  MarkingEffect _effect = MarkingEffect.bg;

  /// 当前颜色（ARGB）
  int _color = MarkingEffect.defaultColor;

  /// 编辑模式下的既有标记（null = 新建）
  BookMarking? _existing;

  /// 是否仍在读既有标记（期间忽略点按，避免用默认样式覆盖旧值）
  bool _loading = true;

  /// 备注输入防抖（参考版 450ms）
  Timer? _noteDebounce;

  /// 落库串行标记（避免并发写同一行）
  bool _applying = false;

  /// 落库进行中又有新变更：串行结束后补跑一次，避免静默丢更新
  bool _applyPending = false;

  /// 备注还有未落库的输入
  bool _noteDirty = false;

  /// 读取次数令牌：换选区重读时丢弃更早那次的返回结果
  int _loadToken = 0;

  bool get _editing => _existing != null;

  @override
  void initState() {
    super.initState();
    unawaited(_loadExisting());
  }

  @override
  void didUpdateWidget(covariant ReaderQuickMarkingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 选区/锚点变化时卡片语义已变：取消未落库的备注防抖，按新锚点重读
    // 既有标记（避免拿旧锚点的样式/备注写新选区）。
    if (oldWidget.chapterIndex != widget.chapterIndex ||
        oldWidget.chapterPosition != widget.chapterPosition ||
        oldWidget.selectedText != widget.selectedText ||
        oldWidget.bookUrl != widget.bookUrl) {
      _noteDebounce?.cancel();
      _noteDirty = false;
      // 旧锚点待补跑的落库一并作废，避免把旧样式的状态写到新选区
      _applyPending = false;
      _loading = true;
      _existing = null;
      _effect = MarkingEffect.bg;
      _color = MarkingEffect.defaultColor;
      unawaited(_loadExisting());
    }
  }

  @override
  void dispose() {
    _noteDebounce?.cancel();
    _noteCtrl.dispose();
    super.dispose();
  }

  /// 读取同锚点既有标记：有则按旧样式/备注预填，无则按默认样式落库
  Future<void> _loadExisting() async {
    final token = ++_loadToken;
    final anchor = (
      bookName: widget.bookName,
      bookAuthor: widget.bookAuthor,
      chapterIndex: widget.chapterIndex,
      chapterPosition: widget.chapterPosition,
      selectedText: widget.selectedText,
    );
    BookMarking? existing;
    try {
      existing = await ref
          .read(bookMarkingNotifierProvider.notifier)
          .findExisting(
            bookName: anchor.bookName,
            bookAuthor: anchor.bookAuthor,
            chapterIndex: anchor.chapterIndex,
            chapterPosition: anchor.chapterPosition,
            selectedText: anchor.selectedText,
          );
    } catch (_) {
      // 查找失败按新建处理（保存仍可正常落库）
      existing = null;
    }
    // 换选区后更早那次的读取结果已过期，直接丢弃（否则会用旧锚点状态覆盖）
    if (!mounted || token != _loadToken) return;
    final style = BookMarkingStyle.tryParse(existing?.styleJson);
    setState(() {
      _loading = false;
      _existing = existing;
      _effect = existing == null
          ? MarkingEffect.bg
          : MarkingEffect.fromStyle(style);
      _color = existing == null
          ? MarkingEffect.defaultColor
          : MarkingEffect.colorOf(style);
      _noteCtrl.text = existing?.note ?? '';
    });
    // 参考版 `LaunchedEffect`：新建时打开卡片即按默认样式落库（快捷标记）
    if (existing == null) unawaited(_apply());
  }

  /// 把当前样式/备注写库（同锚点原地更新）
  ///
  /// 并发口径：同一时刻只允许一次写库；写入期间的新变更置 [_applyPending]，
  /// 串行结束后补跑一次，避免 `if (_applying) return;` 静默丢掉后到的样式/
  /// 备注（会表现为「点了没生效」或备注永不落库）。
  Future<void> _apply() async {
    if (widget.bookName.isEmpty || widget.bookUrl.isEmpty) return;
    // 仍在按锚点读既有标记：此时样式还是默认值，写库会覆盖既有标记
    if (_loading) return;
    if (_applying) {
      _applyPending = true;
      return;
    }
    _applying = true;
    try {
      do {
        _applyPending = false;
        // 补跑期间备注若已被用户改动，先清脏标记再由本轮写入带上最新文本
        if (_noteDirty) _noteDirty = false;
        await ref
            .read(bookMarkingNotifierProvider.notifier)
            .save(
              bookName: widget.bookName,
              bookAuthor: widget.bookAuthor,
              bookUrl: widget.bookUrl,
              chapterIndex: widget.chapterIndex,
              chapterName: widget.chapterName,
              chapterPosition: widget.chapterPosition,
              selectedText: widget.selectedText,
              style: _effect.toStyle(_color),
              note: _noteCtrl.text.trim(),
              contextBefore: widget.contextBefore,
              contextAfter: widget.contextAfter,
            );
      } while (_applyPending && mounted && !_loading);
    } catch (_) {
      // 快捷标记为即时预览，落库失败保留界面状态，不打断选区操作
    } finally {
      _applying = false;
      _applyPending = false;
    }
  }

  void _selectColor(int color) {
    if (_loading) return;
    setState(() => _color = color);
    unawaited(_apply());
  }

  void _selectEffect(MarkingEffect effect) {
    if (_loading) return;
    setState(() => _effect = effect);
    unawaited(_apply());
  }

  void _onNoteChanged(String _) {
    _noteDirty = true;
    _noteDebounce?.cancel();
    _noteDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || !_noteDirty) return;
      // 脏标记交给 `_apply` 在真正写入的那一轮清（有写库在途时它只是排队，
      // 提前清会让这条备注从此不再落库）
      unawaited(_apply());
    });
  }

  /// 打开取色器（我方用通用取色对话框：预设色板 + HEX 输入）
  Future<void> _openColorPicker(int seed) async {
    if (_loading) return;
    final picked = await showDialog<int>(
      context: context,
      builder: (_) => ContainerColorDialog(
        title: AppStrings.customColor,
        initialColor: seed,
        defaultHint: AppStrings.restoreDefault,
      ),
    );
    if (picked == null || !mounted) return;
    // 0 = 对话框的「恢复默认」：标记色回到 `MarkingEffect.defaultColor`
    _selectColor(picked == 0 ? MarkingEffect.defaultColor : picked);
  }

  Future<void> _delete() async {
    final existing = _existing;
    if (existing == null) return;
    try {
      await ref.read(bookMarkingNotifierProvider.notifier).delete(existing.id);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    widget.onDismiss();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      key: const ValueKey('quick-marking-card'),
      elevation: 10,
      color: theme.colorScheme.surfaceBright,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildColorRow(),
              const SizedBox(height: 8),
              _buildEffectRow(),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('quick-marking-note'),
                controller: _noteCtrl,
                enabled: !_loading,
                minLines: 1,
                maxLines: 3,
                onChanged: _onNoteChanged,
                style: theme.textTheme.bodyMedium,
                decoration: InputDecoration(
                  hintText: AppStrings.noteHint,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
              if (_editing) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    key: const ValueKey('quick-marking-delete'),
                    onPressed: _delete,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: Text(AppStrings.deleteNote),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 预设色行：预设色圆点 + 尾部取色器按钮
  Widget _buildColorRow() {
    return SingleChildScrollView(
      key: const ValueKey('quick-marking-colors'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final color in kMarkingPresetColors)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _ColorDot(
                key: ValueKey('quick-marking-color-${color.toRadixString(16)}'),
                color: color,
                selected: color == _color && !_loading,
                onTap: () => _selectColor(color),
                onLongPress: () => unawaited(_openColorPicker(color)),
              ),
            ),
          _RoundIconButton(
            key: const ValueKey('quick-marking-picker'),
            icon: Icons.colorize_outlined,
            tooltip: AppStrings.customColor,
            onTap: () => unawaited(_openColorPicker(_color)),
          ),
        ],
      ),
    );
  }

  /// 标记效果行（我方 MarkingEffect 全 7 项）
  Widget _buildEffectRow() {
    return SingleChildScrollView(
      key: const ValueKey('quick-marking-effects'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final effect in MarkingEffect.values)
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: _EffectTile(
                key: ValueKey('quick-marking-effect-${effect.name}'),
                effect: effect,
                selected: effect == _effect && !_loading,
                onTap: () => _selectEffect(effect),
              ),
            ),
        ],
      ),
    );
  }
}

/// 预设色圆点（26dp 圆形，选中显示对勾）
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    super.key,
    required this.color,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final fill = Color(color);
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      customBorder: const CircleBorder(),
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
        alignment: Alignment.center,
        child: selected
            ? Icon(
                Icons.check,
                size: 16,
                color: fill.computeLuminance() > 0.5
                    ? Colors.black
                    : Colors.white,
              )
            : null,
      ),
    );
  }
}

/// 圆形图标按钮（取色器入口）
class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 15, color: theme.colorScheme.onSurface),
        ),
      ),
    );
  }
}

/// 标记效果格（图标 23dp + 文案）
class _EffectTile extends StatelessWidget {
  const _EffectTile({
    super.key,
    required this.effect,
    required this.selected,
    required this.onTap,
  });

  final MarkingEffect effect;
  final bool selected;
  final VoidCallback onTap;

  IconData get _icon => switch (effect) {
    MarkingEffect.solid => Icons.format_underline,
    MarkingEffect.wave => Icons.waves,
    MarkingEffect.dashed => Icons.more_horiz,
    MarkingEffect.strike => Icons.format_strikethrough,
    MarkingEffect.highlight => Icons.highlight_outlined,
    MarkingEffect.bg => Icons.format_color_fill,
    MarkingEffect.text => Icons.format_color_text,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = selected
        ? theme.colorScheme.onSecondaryContainer
        : theme.colorScheme.onSurface;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.secondaryContainer
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_icon, size: 23, color: foreground),
            const SizedBox(height: 2),
            Text(
              effect.label,
              maxLines: 1,
              style: theme.textTheme.labelSmall?.copyWith(color: foreground),
            ),
          ],
        ),
      ),
    );
  }
}
