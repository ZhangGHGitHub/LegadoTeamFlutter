import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../l10n/app_strings.dart';
import '../providers/tag_rules/highlight_tag_rules_notifier.dart';
import '../utils/error_message.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/empty_state.dart';
import '../widgets/legado_app_bar.dart';
import '../widgets/loading_indicator.dart';

/// 高亮标签规则管理页面（批3，契约 §2.57；审核 P0-2 整改）
///
/// 对标参考版 `ui/highlightTagRule/HighlightTagRuleScreen.kt`（标签规则）：
/// - 规则列表（按 `(order, id)` 升序，项内显示标题/正则 + 启用开关）
/// - 顶栏「+」新增规则；项内编辑（底部 sheet）/ 删除（确认对话框）
/// - 数据经 BookApi highlightTagRule* 系列接口（Rust 侧 tag_rule_api）
///
/// 与文本高亮规则屏（[HighlightRulesScreen]）的差异（契约 §2.57 已登记）：
/// 无批量选择/分组筛选/导入导出/拖拽排序（无对应 FFI，`order` 字段 JSON 保真）。
/// JSON 解析已下沉至 [HighlightTagRulesNotifier]，本层仅消费类型化模型。
class HighlightTagRulesScreen extends ConsumerStatefulWidget {
  const HighlightTagRulesScreen({super.key});

  @override
  ConsumerState<HighlightTagRulesScreen> createState() =>
      _HighlightTagRulesScreenState();
}

class _HighlightTagRulesScreenState
    extends ConsumerState<HighlightTagRulesScreen> {
  @override
  void initState() {
    super.initState();
    // 首帧后加载，避免在 build 期间触发 notifier 状态写入
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(highlightTagRulesNotifierProvider.notifier).load();
    });
  }

  Future<void> _edit(HighlightTagRule? rule) async {
    final saved = await showModalBottomSheet<HighlightTagRule>(
      context: context,
      isScrollControlled: true,
      builder: (_) => Padding(
        // 键盘弹起时 sheet 随动
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom,
        ),
        child: _HighlightTagRuleEditSheet(rule: rule),
      ),
    );
    if (saved == null) return;
    await ref.read(highlightTagRulesNotifierProvider.notifier).saveRule(saved);
    if (!mounted) return;
    _showErrorIfAny();
  }

  Future<void> _confirmDelete(HighlightTagRule rule) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.highlightTagRulesTitle),
        content: Text(AppStrings.highlightTagDeleteConfirm(rule.displayName)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(highlightTagRulesNotifierProvider.notifier).deleteRule(rule);
    if (!mounted) return;
    _showErrorIfAny();
  }

  /// notifier 状态中的错误提示到 UI（避免静默吞噬）
  void _showErrorIfAny() {
    final error = ref.read(highlightTagRulesNotifierProvider).error;
    if (error == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppStrings.highlightOpFailed(errorMessage(error))),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(highlightTagRulesNotifierProvider);
    return AppScaffold(
      topBar: LegadoAppBar(
        title: Text(AppStrings.highlightTagRulesTitle),
        actions: [
          IconButton(
            key: const ValueKey('highlight-tag-rule-add'),
            icon: const Icon(Symbols.add_rounded),
            tooltip: AppStrings.newRuleAction,
            onPressed: () => _edit(null),
          ),
        ],
      ),
      body: Builder(
        builder: (context) {
          if (state.isLoading) {
            return LoadingIndicator(message: AppStrings.loadingHighlightTagRules);
          }
          if (state.error != null) {
            return Center(
              child: Text(AppStrings.loadFailedColon('${state.error}')),
            );
          }
          if (state.rules.isEmpty) {
            return EmptyState(
              icon: Symbols.sell_rounded,
              title: AppStrings.noHighlightTagRules,
              subtitle: AppStrings.noHighlightTagRulesDesc,
            );
          }
          final rules = state.rules;
          return Card(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              children: [
                for (var i = 0; i < rules.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16),
                  _buildRuleTile(context, rules[i]),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildRuleTile(BuildContext context, HighlightTagRule rule) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      key: ValueKey('highlight-tag-rule-tile-${rule.id}'),
      onTap: () => _edit(rule),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rule.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: rule.enabled
                          ? cs.onSurface
                          : cs.onSurfaceVariant,
                    ),
                  ),
                  if (rule.pattern.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        rule.pattern,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Switch(
              key: ValueKey('highlight-tag-rule-switch-${rule.id}'),
              value: rule.enabled,
              onChanged: (v) async {
                await ref
                    .read(highlightTagRulesNotifierProvider.notifier)
                    .toggleEnabled(rule, v);
                if (!mounted) return;
                _showErrorIfAny();
              },
            ),
            IconButton(
              key: ValueKey('highlight-tag-rule-delete-${rule.id}'),
              icon: Icon(
                Symbols.delete_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
              tooltip: AppStrings.delete,
              visualDensity: VisualDensity.compact,
              onPressed: () => _confirmDelete(rule),
            ),
          ],
        ),
      ),
    );
  }
}

/// 高亮标签规则编辑底部 sheet（标题 / 正则 / 启用 / 排序）
///
/// 字段名与 Rust HighlightTagRule serde 契约一致；保存经
/// [HighlightTagRulesNotifier.saveRule] 落库。
class _HighlightTagRuleEditSheet extends StatefulWidget {
  final HighlightTagRule? rule;

  const _HighlightTagRuleEditSheet({this.rule});

  @override
  State<_HighlightTagRuleEditSheet> createState() =>
      _HighlightTagRuleEditSheetState();
}

class _HighlightTagRuleEditSheetState extends State<_HighlightTagRuleEditSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _patternCtrl;
  late bool _enabled;

  @override
  void initState() {
    super.initState();
    final rule = widget.rule;
    _titleCtrl = TextEditingController(text: rule?.title ?? '');
    _patternCtrl = TextEditingController(text: rule?.pattern ?? '');
    _enabled = rule?.enabled ?? true;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _patternCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final pattern = _patternCtrl.text.trim();
    if (pattern.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.highlightEmptyPattern)),
      );
      return;
    }
    // [UI 四项对齐｜第三项｜批3 审查 F5] 正则校验放宽为「提示不阻断」：
    // 执行引擎是 Rust 双引擎（adapt_java_regex 后先 regex crate、失败回退
    // fancy-regex，支持 Dart RegExp 拒绝的后顾/反引用/原子组等语法；两者
    // 皆败才 warn 跳过该条规则，契约 §2.57 求值语义），参考版 UI 同样不
    // 校验正则（Regex() 构造异常在求值时静默跳过）。我方无与执行引擎同款
    // 的纯校验 FFI，不能拿 Dart 语法当保存门禁：本地校验不通过只弹非阻断
    // 提示（规则可能执行时被跳过），照常保存。
    try {
      RegExp(pattern);
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppStrings.highlightInvalidRegex)),
      );
    }
    final base = widget.rule;
    // order 不在编辑表单暴露（无拖拽排序 FFI，契约 §2.57 差异登记②）：
    // 编辑保留原值，新增用默认 0（与文本高亮规则屏 sortOrder 处理一致）。
    final rule = HighlightTagRule(
      id: base?.id ?? 0,
      title: _titleCtrl.text,
      pattern: pattern,
      enabled: _enabled,
      order: base?.order ?? 0,
    );
    Navigator.pop(context, rule);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              widget.rule == null
                  ? AppStrings.highlightTagNewTitle
                  : AppStrings.highlightTagEditTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _titleCtrl,
              decoration: InputDecoration(
                labelText: AppStrings.highlightTagTitleOptional,
                filled: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _patternCtrl,
              decoration: InputDecoration(
                labelText: AppStrings.highlightTagPatternRequired,
                hintText: AppStrings.highlightTagPatternHint,
                filled: true,
              ),
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(AppStrings.highlightTagEnabledLabel),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton.tonal(
                      onPressed: () => Navigator.pop(context),
                      child: Text(AppStrings.cancel),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton(
                      onPressed: _save,
                      child: Text(AppStrings.save),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}