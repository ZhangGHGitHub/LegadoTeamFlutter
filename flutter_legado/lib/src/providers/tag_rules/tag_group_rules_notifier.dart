import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../../bridge/ffi.dart';
import '../providers.dart';
import 'tag_rules_state.dart';

export 'tag_rules_state.dart' show TagGroupRule;

/// 标签分组规则 Riverpod Notifier（批3，契约 §2.58）
///
/// 职责严格限定（对齐 highlight_rules_notifier.dart 既定模式）：
/// - 调用 BookApi.tagGroupRule* → 接收纯数据 → 更新 immutable State
/// - JSON 解析在本层完成（UI 层仅消费类型化的 [TagGroupRule]）
/// - 对标参考版 GroupManageSheet「+」菜单 → TagGroupRuleEditSheet、
///   SyncGroups intent → 全量同步的行为
///
/// 归组语义（Rust 侧）：`finalGroup = book.group | newGroupMask`——
/// 标签规则只加组、不摘手动分组。
/// [步骤 5 第二轮 | 契约 §2.58] 保存/删除规则之后 Rust 在同一事务内自动
/// 对书架全部书籍应用规则（可能新建分组、改变书籍组位），调用方需刷新
/// 书架；[syncAll] / [applyToBook] 保留为手动入口。
class TagGroupRulesNotifier extends Notifier<TagGroupRulesState> {
  @override
  TagGroupRulesState build() => const TagGroupRulesState();

  /// 加载规则列表（Rust 侧按 `(order, id)` 升序返回）
  Future<void> load() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final raw = await ref.read(bookApiProvider).tagGroupRuleList();
      state = state.copyWith(rules: _decode(raw), isLoading: false);
    } catch (e) {
      state = state.copyWith(
        rules: const [],
        isLoading: false,
        error: _mapError(e),
      );
    }
  }

  /// 删除规则（成功后刷新列表；不级联删组/书籍归属，对齐参考版）。
  /// [步骤 5 第二轮] Rust 在同一事务内对书架全部书籍自动应用剩余规则。
  Future<void> deleteRule(TagGroupRule rule) async {
    try {
      await ref.read(bookApiProvider).tagGroupRuleDelete(id: rule.id);
      await load();
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// 保存规则（新增或编辑，成功后刷新列表）。
  /// [步骤 5 第二轮 | 契约 §2.58] Rust 在同一事务内对书架全部书籍自动应用
  /// 规则（可能新建分组），调用方需刷新书架。
  Future<void> saveRule(TagGroupRule rule) async {
    try {
      await ref
          .read(bookApiProvider)
          .tagGroupRuleSave(ruleJson: jsonEncode(rule.toJson()));
      await load();
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
    }
  }

  /// 全量同步归组：对书架全部书籍应用规则，返回掩码变化书籍数
  ///
  /// 失败时置 [TagGroupRulesState.error] 并返回 null（调用方区分
  /// 「0 本变化」与「失败」）。
  Future<int?> syncAll() async {
    state = state.copyWith(clearError: true);
    try {
      final changed = await ref.read(bookApiProvider).tagGroupRuleSync();
      return changed;
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      return null;
    }
  }

  /// 单书归组（参考版 `applyTagGroupRulesForBook` 轻量版），返回该书
  /// 组掩码是否变化；失败置 error 返回 null；书不存在返回 false。
  Future<bool?> applyToBook(String bookUrl) async {
    state = state.copyWith(clearError: true);
    try {
      return await ref
          .read(bookApiProvider)
          .tagGroupRuleApplyToBook(bookUrl: bookUrl);
    } catch (e) {
      state = state.copyWith(error: _mapError(e));
      return null;
    }
  }

  /// 解析规则 JSON 数组（容错：非法条目跳过，对齐 HighlightRulesNotifier._decode）
  List<TagGroupRule> _decode(String raw) {
    if (raw.isEmpty || raw == 'null') return const [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(TagGroupRule.fromJson)
        .toList();
  }

  /// 统一错误映射
  String _mapError(Object e) {
    if (e is BridgeError) return e.message;
    return e.toString();
  }
}

/// 标签分组规则 Notifier 全局 Provider
final tagGroupRulesNotifierProvider =
    NotifierProvider<TagGroupRulesNotifier, TagGroupRulesState>(
      TagGroupRulesNotifier.new,
    );