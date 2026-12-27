import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../l10n/app_strings.dart';
import '../providers/bookshelf/bookshelf_notifier.dart';
import '../providers/tag_rules/tag_group_rules_notifier.dart';
import '../providers/tag_rules/tag_rules_state.dart';
import '../utils/error_message.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/loading_indicator.dart';

/// 打开「标签分组规则」管理底部 sheet（批3，契约 §2.58；审核 P0-2 整改）
///
/// 对标参考版 `ui/main/bookshelf/GroupManageSheet.kt` 内嵌的标签分组规则
/// 入口（「+」菜单 → TagGroupRuleEditSheet / SyncGroups intent）。由分组
/// 管理页 AppBar 动作调用；sheet 关闭后调用方应重新加载分组（应用归组/
/// 保存规则均可能自动建组）。
Future<void> showTagGroupRulesSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => const _TagGroupRulesSheet(),
  );
}

/// 标签分组规则管理 sheet 主体
///
/// 职责：规则列表（按 `(order, id)` 升序）+ 增删改 + 「应用归组」全量同步。
/// JSON 解析下沉至 [TagGroupRulesNotifier]，本层仅消费类型化 [TagGroupRule]。
///
/// 归组语义（Rust 侧）：`finalGroup = book.group | newGroupMask`——只加组、
/// 不摘手动分组。
/// [步骤 5 第二轮 | 契约 §2.58] 保存/删除规则之后 Rust 已在同一事务内自动
/// 对书架全部书籍应用规则（可能新建分组、改变书籍组位），本 sheet 在成功
/// 后刷新书架通知器；「应用归组」按钮保留为手动入口（手动摘组后恢复、
/// 全量核对）。
class _TagGroupRulesSheet extends ConsumerStatefulWidget {
  const _TagGroupRulesSheet();

  @override
  ConsumerState<_TagGroupRulesSheet> createState() => _TagGroupRulesSheetState();
}

class _TagGroupRulesSheetState extends ConsumerState<_TagGroupRulesSheet> {
  /// 面板内提示条内容（null = 不显示）。
  /// [审查意见 1 | 20261227] 「应用归组」结果与规则保存/删除错误原走
  /// SnackBar，但本面板为底部弹出、SnackBar 被面板挡住用户看不到 →
  /// 统一改为列表上方、面板内部可见的提示条（[_buildBanner]）。
  String? _bannerText;
  bool _bannerIsError = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(tagGroupRulesNotifierProvider.notifier).load();
    });
  }

  /// 设置/清除面板内提示条（[审查意见 1 | 20261227]）
  void _setBanner(String? text, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _bannerText = text;
      _bannerIsError = isError;
    });
  }

  /// 应用归组：全量同步 → 刷新书架通知器 → 面板内提示条提示变化书籍数
  ///
  /// [审查意见 1 | 20261227] 成功/失败提示原走 SnackBar（被底部面板遮挡）
  /// → 改为列表上方提示条。
  Future<void> _sync() async {
    final changed = await ref
        .read(tagGroupRulesNotifierProvider.notifier)
        .syncAll();
    if (!mounted) return;
    final error = ref.read(tagGroupRulesNotifierProvider).error;
    if (changed == null) {
      _setBanner(
        AppStrings.highlightOpFailed(errorMessage(error ?? '')),
        isError: true,
      );
      return;
    }
    // 归组可能改变书籍分组位 → 刷新书架，让书架/分组计数立即反映
    // [审查意见 5 | 20261227] 补 try/catch，与 _refreshShelfIfNoError 写法
    // 一致：书架刷新失败不阻断归组主流程。
    try {
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      debugPrint('[TagGroupRules] 应用归组后刷新书架失败: $e');
    }
    if (!mounted) return;
    _setBanner(
      changed > 0
          ? AppStrings.tagGroupApplyDone(changed)
          : AppStrings.tagGroupApplyNone,
    );
  }

  Future<void> _edit(TagGroupRule? rule) async {
    final saved = await showDialog<TagGroupRule>(
      context: context,
      builder: (_) => _TagGroupRuleEditDialog(rule: rule),
    );
    if (saved == null) return;
    await ref.read(tagGroupRulesNotifierProvider.notifier).saveRule(saved);
    if (!mounted) return;
    // [步骤 5 第二轮 | 契约 §2.58] 保存时 Rust 已在同一事务内对书架全部
    // 书籍自动应用规则（可能新建分组、改变书籍组位）→ 成功后刷新书架，
    // 分组标签/成员计数立即反映；分组列表由调用方在 sheet 关闭后重载。
    await _refreshShelfIfNoError();
    if (!mounted) return;
    _syncBannerWithError();
  }

  Future<void> _confirmDelete(TagGroupRule rule) async {
    final ok = await showConfirmDialog(
      context,
      title: AppStrings.tagGroupRulesTitle,
      content: AppStrings.tagGroupDeleteConfirm(rule.displayName),
      confirmText: AppStrings.delete,
      isDestructive: true,
    );
    if (!ok) return;
    await ref.read(tagGroupRulesNotifierProvider.notifier).deleteRule(rule);
    if (!mounted) return;
    // [步骤 5 第二轮 | 契约 §2.58] 删除后 Rust 在同一事务内对书架全部书籍
    // 自动应用剩余规则（只加组不摘，已建组与归属保留）→ 同样刷新书架。
    await _refreshShelfIfNoError();
    if (!mounted) return;
    _syncBannerWithError();
  }

  /// 规则保存/删除成功后刷新书架（规则自动归组可能改变书籍组位/新建分组）
  Future<void> _refreshShelfIfNoError() async {
    if (ref.read(tagGroupRulesNotifierProvider).error != null) return;
    try {
      await ref.read(bookshelfNotifierProvider.notifier).refresh();
    } catch (e) {
      // 书架刷新失败不阻断规则管理主流程（下次书架刷新生效）
      debugPrint('[TagGroupRules] 规则保存/删除后刷新书架失败: $e');
    }
  }

  /// 按规则通知器错误状态同步面板内提示条：有错误显示错误，无错误清除
  /// （避免上一次操作的错误残留）。
  /// [审查意见 1 | 20261227] 原走 SnackBar（被底部面板遮挡用户看不到）→
  /// 改为列表上方提示条。
  void _syncBannerWithError() {
    if (!mounted) return;
    final error = ref.read(tagGroupRulesNotifierProvider).error;
    _setBanner(
      error == null ? null : AppStrings.highlightOpFailed(errorMessage(error)),
      isError: error != null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(tagGroupRulesNotifierProvider);
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 抓手
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // 头部：标题 + 应用归组
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      AppStrings.tagGroupRulesTitle,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('tag-group-rule-sync'),
                    icon: const Icon(Symbols.sync_rounded, size: 20),
                    label: Text(AppStrings.tagGroupApply),
                    onPressed: _sync,
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // [审查意见 1 | 20261227] 面板内提示条（列表上方）：「应用归组」
            // 结果与规则保存/删除错误在此显示，不走被面板遮挡的 SnackBar
            if (_bannerText != null) _buildBanner(),
            Expanded(child: _buildBody(state)),
            // 底部：添加规则
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('tag-group-rule-add'),
                  icon: const Icon(Symbols.add_rounded, size: 20),
                  label: Text(AppStrings.tagGroupAddRule),
                  onPressed: () => _edit(null),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(TagGroupRulesState state) {
    if (state.isLoading) {
      return LoadingIndicator(message: AppStrings.loadingTagGroupRules);
    }
    if (state.error != null) {
      return Center(
        child: Text(AppStrings.loadFailedColon('${state.error}')),
      );
    }
    if (state.rules.isEmpty) {
      return EmptyState(
        icon: Symbols.folder_special_rounded,
        title: AppStrings.noTagGroupRules,
        subtitle: AppStrings.noTagGroupRulesDesc,
      );
    }
    final rules = state.rules;
    return ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rules.length,
      itemBuilder: (context, index) {
        final rule = rules[index];
        return _buildRuleTile(context, rule);
      },
    );
  }

  Widget _buildRuleTile(BuildContext context, TagGroupRule rule) {
    final cs = Theme.of(context).colorScheme;
    return ListTile(
      key: ValueKey('tag-group-rule-tile-${rule.id}'),
      leading: const Icon(Symbols.label_rounded, size: 20),
      title: Text(
        rule.groupName.isEmpty ? rule.pattern : rule.groupName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        rule.groupName.isEmpty ? rule.pattern : rule.pattern,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: cs.onSurfaceVariant,
        ),
      ),
      onTap: () => _edit(rule),
      trailing: IconButton(
        key: ValueKey('tag-group-rule-delete-${rule.id}'),
        icon: Icon(
          Symbols.delete_rounded,
          size: 20,
          color: cs.onSurfaceVariant,
        ),
        tooltip: AppStrings.delete,
        onPressed: () => _confirmDelete(rule),
      ),
    );
  }

  /// 面板内提示条（列表上方）：操作结果/错误提示
  ///
  /// [审查意见 1 | 20261227] SnackBar 渲染在 Scaffold 底部、被底部弹出
  /// 面板遮挡（设备验证三次截不到提示）→ 改为面板内部常驻提示条，
  /// 错误用 errorContainer、普通结果用 surfaceContainerHighest 区分。
  Widget _buildBanner() {
    final cs = Theme.of(context).colorScheme;
    final isError = _bannerIsError;
    final background =
        isError ? cs.errorContainer : cs.surfaceContainerHighest;
    final foreground = isError ? cs.onErrorContainer : cs.onSurfaceVariant;
    return Container(
      key: const ValueKey('tag-group-rule-banner'),
      width: double.infinity,
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(
            isError ? Symbols.error_rounded : Symbols.info_rounded,
            size: 18,
            color: foreground,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _bannerText!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}

/// 标签分组规则编辑对话框（分组名称 / 匹配正则）
///
/// 对标参考版 `TagGroupRuleEditSheet`（groupName + pattern 两字段）。
class _TagGroupRuleEditDialog extends StatefulWidget {
  final TagGroupRule? rule;

  const _TagGroupRuleEditDialog({this.rule});

  @override
  State<_TagGroupRuleEditDialog> createState() => _TagGroupRuleEditDialogState();
}

class _TagGroupRuleEditDialogState extends State<_TagGroupRuleEditDialog> {
  late final TextEditingController _groupNameCtrl;
  late final TextEditingController _patternCtrl;

  /// 当前输入的正则是否未通过本地校验（在输入框下方实时提示）。
  /// [审查意见 1 | 20261227] 原「保存时弹 SnackBar」被底部面板遮挡，且
  /// 保存后对话框即关闭、提示无从显示 → 改为随输入实时提示；保存不阻断
  /// （执行引擎 fancy-regex 回退支持更丰富语法，契约 §2.58 归组语义）。
  bool _regexInvalid = false;

  /// 「保存」尝试后是否显示「分组名称不能为空」提示（errorText，输入框下方、
  /// 对话框内部）。[审查意见 1 补充 | 20261227] 原 SnackBar 被底部面板
  /// 遮挡，用户点「保存」后看不到反馈。
  bool _groupNameErrorShown = false;

  /// 「保存」尝试后是否显示「匹配模式不能为空」提示（errorText，理由同上）。
  bool _patternErrorShown = false;

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    _groupNameCtrl = TextEditingController(text: rule?.groupName ?? '');
    _patternCtrl = TextEditingController(text: rule?.pattern ?? '');
    _regexInvalid = !_isPatternValid(_patternCtrl.text);
    _groupNameCtrl.addListener(_onGroupNameChanged);
    _patternCtrl.addListener(_onPatternChanged);
  }

  void _onGroupNameChanged() {
    // 输入非空后实时消除必填提示
    if (_groupNameErrorShown && _groupNameCtrl.text.trim().isNotEmpty) {
      setState(() => _groupNameErrorShown = false);
    }
  }

  void _onPatternChanged() {
    final invalid = !_isPatternValid(_patternCtrl.text);
    if (invalid != _regexInvalid) {
      setState(() => _regexInvalid = invalid);
    }
    // 输入非空后实时消除必填提示
    if (_patternErrorShown && _patternCtrl.text.trim().isNotEmpty) {
      setState(() => _patternErrorShown = false);
    }
  }

  /// 本地正则校验（与原保存时校验同口径：trim 后按 Dart RegExp 编译；
  /// 空串不在此提示——必填校验由「保存」时的空检查处理）
  static bool _isPatternValid(String raw) {
    final pattern = raw.trim();
    if (pattern.isEmpty) return true;
    try {
      RegExp(pattern);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _groupNameCtrl.dispose();
    _patternCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final groupName = _groupNameCtrl.text.trim();
    final pattern = _patternCtrl.text.trim();
    if (groupName.isEmpty || pattern.isEmpty) {
      // [审查意见 1 补充 | 20261227] 原两处「必填」SnackBar 被底部规则面板
      // 遮挡，用户点「保存」后看不到任何反馈 → 改为对话框内对应输入框下方
      // 的 errorText 提示（随输入非空实时消除）；「保存」在这两项为空时
      // 仍然不保存（阻断行为不变）。
      setState(() {
        _groupNameErrorShown = groupName.isEmpty;
        _patternErrorShown = pattern.isEmpty;
      });
      return;
    }
    // [UI 四项对齐｜第三项｜批3 审查 F5] 与标签规则屏同款放宽：标签分组
    // 规则同样由 Rust 双引擎执行（adapt_java_regex + fancy-regex 回退，
    // 编译失败仅 warn 跳过，契约 §2.58 归组语义），本地 Dart 校验不通过
    // 不阻断保存。
    // [审查意见 1 | 20261227] 原 SnackBar 提示被底部面板遮挡、且保存后
    // 对话框即关闭无从显示 → 改为输入框下方随输入实时提示（_regexInvalid，
    // 复用 AppStrings.highlightInvalidRegex），「保存」按钮行为不变：照常保存。
    final base = widget.rule;
    final rule = TagGroupRule(
      id: base?.id ?? 0,
      pattern: pattern,
      groupName: groupName,
      order: base?.order ?? 0,
    );
    Navigator.pop(context, rule);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(
        widget.rule == null
            ? AppStrings.tagGroupAddRule
            : AppStrings.tagGroupEditRule,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _groupNameCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.groupNameLabel,
              // [审查意见 1 补充 | 20261227] 必填提示显示在对话框内
              // （原 SnackBar 被底部面板遮挡）；输入非空后实时消除
              errorText: _groupNameErrorShown
                  ? AppStrings.tagGroupEmptyGroupName
                  : null,
            ),
            autofocus: true,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _patternCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.tagGroupPatternLabel,
              hintText: AppStrings.tagGroupPatternHint,
              // [审查意见 1 补充 | 20261227] 必填提示显示在对话框内
              // （与下方正则实时提示互斥：为空 → errorText，
              // 非空且未通过本地校验 → _regexInvalid 提示）
              errorText: _patternErrorShown
                  ? AppStrings.highlightEmptyPattern
                  : null,
            ),
            maxLines: 3,
            minLines: 1,
          ),
          // [审查意见 1 | 20261227] 正则未通过本地校验时的实时提示
          // （输入框下方；复用 highlightInvalidRegex 文案，非阻断）
          if (_regexInvalid)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                AppStrings.highlightInvalidRegex,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        TextButton(onPressed: _save, child: Text(AppStrings.save)),
      ],
    );
  }
}