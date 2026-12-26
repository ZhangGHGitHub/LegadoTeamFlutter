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
/// 管理页 AppBar 动作调用；sheet 关闭后调用方应重新加载分组（sync 可能
/// 自动建组）。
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
/// 不摘手动分组；保存规则不自动归组，需点「应用归组」显式触发。
class _TagGroupRulesSheet extends ConsumerStatefulWidget {
  const _TagGroupRulesSheet();

  @override
  ConsumerState<_TagGroupRulesSheet> createState() => _TagGroupRulesSheetState();
}

class _TagGroupRulesSheetState extends ConsumerState<_TagGroupRulesSheet> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(tagGroupRulesNotifierProvider.notifier).load();
    });
  }

  /// 应用归组：全量同步 → 刷新书架通知器 → 提示变化书籍数
  Future<void> _sync() async {
    final messenger = ScaffoldMessenger.of(context);
    final changed = await ref
        .read(tagGroupRulesNotifierProvider.notifier)
        .syncAll();
    if (!mounted) return;
    final error = ref.read(tagGroupRulesNotifierProvider).error;
    if (changed == null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.highlightOpFailed(errorMessage(error ?? '')),
          ),
        ),
      );
      return;
    }
    // 归组可能改变书籍分组位 → 刷新书架，让书架/分组计数立即反映
    await ref.read(bookshelfNotifierProvider.notifier).refresh();
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          changed > 0
              ? AppStrings.tagGroupApplyDone(changed)
              : AppStrings.tagGroupApplyNone,
        ),
      ),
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
    _showErrorIfAny();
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
    _showErrorIfAny();
  }

  void _showErrorIfAny() {
    final error = ref.read(tagGroupRulesNotifierProvider).error;
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppStrings.highlightOpFailed(errorMessage(error))),
      ),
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

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    _groupNameCtrl = TextEditingController(text: rule?.groupName ?? '');
    _patternCtrl = TextEditingController(text: rule?.pattern ?? '');
  }

  @override
  void dispose() {
    _groupNameCtrl.dispose();
    _patternCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final groupName = _groupNameCtrl.text.trim();
    if (groupName.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.tagGroupEmptyGroupName)),
      );
      return;
    }
    final pattern = _patternCtrl.text.trim();
    if (pattern.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.highlightEmptyPattern)),
      );
      return;
    }
    // [UI 四项对齐｜第三项｜批3 审查 F5] 与标签规则屏同款放宽：标签分组
    // 规则同样由 Rust 双引擎执行（adapt_java_regex + fancy-regex 回退，
    // 编译失败仅 warn 跳过，契约 §2.58 归组语义），本地 Dart 校验不通过
    // 只弹非阻断提示，照常保存。
    try {
      RegExp(pattern);
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.highlightInvalidRegex)),
      );
    }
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
            ),
            autofocus: true,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _patternCtrl,
            decoration: InputDecoration(
              labelText: AppStrings.tagGroupPatternLabel,
              hintText: AppStrings.tagGroupPatternHint,
            ),
            maxLines: 3,
            minLines: 1,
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