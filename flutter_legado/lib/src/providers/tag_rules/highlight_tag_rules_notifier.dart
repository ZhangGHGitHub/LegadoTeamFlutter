import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../bridge/ffi.dart';
import '../providers.dart';
import 'tag_rules_state.dart';

export 'tag_rules_state.dart' show HighlightTagRule;

/// 高亮标签规则列表 Riverpod Notifier（批3，契约 §2.57）
///
/// 职责严格限定（对齐 highlight_rules_notifier.dart 既定模式）：
/// - 调用 BookApi.highlightTagRule* → 接收纯数据 → 更新 immutable State
/// - JSON 解析在本层完成（UI 层仅消费类型化的 [HighlightTagRule]）
/// - 对标参考版 HighlightTagRuleScreen 的加载/开关/删除/保存行为
class HighlightTagRulesNotifier extends Notifier<HighlightTagRulesState> {
  @override
  HighlightTagRulesState build() => const HighlightTagRulesState();

  /// 加载规则列表（Rust 侧按 `(order, id)` 升序返回）
  Future<void> load() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final raw = await ref.read(bookApiProvider).highlightTagRuleList();
      state = state.copyWith(rules: _decode(raw), isLoading: false);
    } catch (e) {
      state = state.copyWith(
        rules: const [],
        isLoading: false,
        error: _mapError(e),
      );
    }
  }

  /// 切换规则启用状态（保存后刷新列表）
  Future<void> toggleEnabled(HighlightTagRule rule, bool enabled) async {
    await _save(rule.copyWith(enabled: enabled));
  }

  /// 删除规则（成功后刷新列表）
  Future<void> deleteRule(HighlightTagRule rule) async {
    try {
      await ref.read(bookApiProvider).highlightTagRuleDelete(id: rule.id);
      await load();
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// 保存规则（新增或编辑，成功后刷新列表）
  Future<void> saveRule(HighlightTagRule rule) async {
    await _save(rule);
  }

  /// 详情页标签高亮求值（契约 §2.57）
  ///
  /// **优雅降级**：FFI 异常/返回结构非法按「无高亮」处理返回 null，
  /// 调用方（书籍详情页）chip 行照旧渲染全部标签，不阻断页面。
  Future<TagHighlightEvaluation?> evaluate(List<String> tags) async {
    try {
      final raw = await ref
          .read(bookApiProvider)
          .highlightTagRuleEvaluate(tagsJson: jsonEncode(tags));
      return TagHighlightEvaluation.tryDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _save(HighlightTagRule rule) async {
    try {
      await ref
          .read(bookApiProvider)
          .highlightTagRuleSave(ruleJson: jsonEncode(rule.toJson()));
      await load();
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// 解析规则 JSON 数组（容错：非法条目跳过，对齐 HighlightRulesNotifier._decode）
  List<HighlightTagRule> _decode(String raw) {
    if (raw.isEmpty || raw == 'null') return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(HighlightTagRule.fromJson)
        .toList();
  }

  /// 统一错误映射
  String _mapError(Object e) {
    if (e is BridgeError) return e.message;
    return e.toString();
  }
}

/// 高亮标签规则 Notifier 全局 Provider
///
/// 使用方式：
/// ```dart
/// final state = ref.watch(highlightTagRulesNotifierProvider);
/// ref.read(highlightTagRulesNotifierProvider.notifier).load();
/// ```
final highlightTagRulesNotifierProvider =
    NotifierProvider<HighlightTagRulesNotifier, HighlightTagRulesState>(
      HighlightTagRulesNotifier.new,
    );