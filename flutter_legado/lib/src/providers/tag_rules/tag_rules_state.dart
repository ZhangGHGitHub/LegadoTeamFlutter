/// 标签规则类型化模型与状态（批3，契约 §2.57/§2.58）
///
/// [审核 P0-2 整改] JSON 解析下沉至本层：UI 层不触碰 raw map，仅消费
/// 类型化数据（对齐 highlight_rules_state.dart 的既定模式）。
///
/// 字段名与 Rust serde 契约一致（camelCase）：
/// - [HighlightTagRule]：`id` / `title` / `pattern` / `enabled` / `order`
///   （参考版 `data/entities/HighlightTagRule.kt`）；
/// - [TagGroupRule]：`id` / `pattern` / `groupName` / `order`
///   （参考版 `data/entities/TagGroupRule.kt`，**无 enabled**）；
/// - [TagHighlightEvaluation]：详情页求值结果
///   `{"highlighted":[{"title":String|null,"labels":[String]}],"regular":[...]}`。
library;

import 'dart:convert';

/// 高亮标签规则类型化模型（书籍详情页标签按正则分组高亮）
///
/// 对标参考版 data class HighlightTagRule：id / title / pattern / enabled / order。
class HighlightTagRule {
  const HighlightTagRule({
    this.id = 0,
    this.title = '',
    this.pattern = '',
    this.enabled = true,
    this.order = 0,
  });

  final int id;

  /// 分组标题（可空白；空白时求值输出 title=null，参考版
  /// `takeIf { isNotBlank() }`）
  final String title;

  /// 匹配正则（Java 方言，Rust 侧 adapt_java_regex 适配后安全编译）
  final String pattern;

  /// 是否启用（仅启用规则参与详情页求值，参考版 `getEnabled()`）
  final bool enabled;

  /// 排序值（升序，同值按 id；参考版实体字段 `order`）
  final int order;

  /// 容错解析：字段缺失/类型不符时回退默认值（对齐 HighlightRule.fromJson 风格）
  factory HighlightTagRule.fromJson(Map<String, dynamic> json) {
    return HighlightTagRule(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: (json['title'] as String?) ?? '',
      pattern: (json['pattern'] as String?) ?? '',
      enabled: (json['enabled'] as bool?) ?? true,
      order: (json['order'] as num?)?.toInt() ?? 0,
    );
  }

  /// 序列化为 Rust 侧契约 JSON（保存用；id=0 由 Rust 自增分配）
  Map<String, dynamic> toJson() => {
    if (id > 0) 'id': id,
    'title': title,
    'pattern': pattern,
    'enabled': enabled,
    'order': order,
  };

  /// 规则显示名（title 空白时回退 pattern）
  String get displayName => title.trim().isNotEmpty ? title : pattern;

  HighlightTagRule copyWith({
    int? id,
    String? title,
    String? pattern,
    bool? enabled,
    int? order,
  }) {
    return HighlightTagRule(
      id: id ?? this.id,
      title: title ?? this.title,
      pattern: pattern ?? this.pattern,
      enabled: enabled ?? this.enabled,
      order: order ?? this.order,
    );
  }
}

/// 标签分组规则类型化模型（标签正则命中 → 自动加组）
///
/// 对标参考版 data class TagGroupRule：id / pattern / groupName / order
/// （**无 enabled**——参考版实体即无启用开关）。
class TagGroupRule {
  const TagGroupRule({
    this.id = 0,
    this.pattern = '',
    this.groupName = '',
    this.order = 0,
  });

  final int id;

  /// 匹配正则（对书籍显示标签 customTag+kind 做 containsMatchIn 语义匹配）
  final String pattern;

  /// 目标分组名（归组时按名解析 groupId，未命中自动建组）
  final String groupName;

  /// 排序值（升序，同值按 id）
  final int order;

  /// 容错解析：字段缺失/类型不符时回退默认值
  factory TagGroupRule.fromJson(Map<String, dynamic> json) {
    return TagGroupRule(
      id: (json['id'] as num?)?.toInt() ?? 0,
      pattern: (json['pattern'] as String?) ?? '',
      groupName: (json['groupName'] as String?) ?? '',
      order: (json['order'] as num?)?.toInt() ?? 0,
    );
  }

  /// 序列化为 Rust 侧契约 JSON（保存用；id=0 由 Rust 自增分配）
  Map<String, dynamic> toJson() => {
    if (id > 0) 'id': id,
    'pattern': pattern,
    'groupName': groupName,
    'order': order,
  };

  /// 规则显示名（groupName 空白时回退 pattern）
  String get displayName => groupName.trim().isNotEmpty ? groupName : pattern;

  TagGroupRule copyWith({
    int? id,
    String? pattern,
    String? groupName,
    int? order,
  }) {
    return TagGroupRule(
      id: id ?? this.id,
      pattern: pattern ?? this.pattern,
      groupName: groupName ?? this.groupName,
      order: order ?? this.order,
    );
  }
}

/// 高亮标签分组（一个规则组命中的标签集合）
///
/// [title] 为 null 表示规则标题空白（参考版 `takeIf { isNotBlank() }`）。
class HighlightedTagGroup {
  const HighlightedTagGroup({this.title, this.labels = const []});

  final String? title;

  /// 命中该规则的标签（按输入顺序）
  final List<String> labels;

  factory HighlightedTagGroup.fromJson(Map<String, dynamic> json) {
    final rawLabels = json['labels'];
    return HighlightedTagGroup(
      title: json['title'] as String?,
      labels: rawLabels is List
          ? rawLabels.whereType<String>().toList()
          : const [],
    );
  }
}

/// 书籍详情页标签高亮求值结果（契约 §2.57 `highlightTagRuleEvaluate` 返回）
class TagHighlightEvaluation {
  const TagHighlightEvaluation({
    this.highlighted = const [],
    this.regular = const [],
  });

  /// 高亮分组（按规则 order 顺序；无命中的组不输出）
  final List<HighlightedTagGroup> highlighted;

  /// 未被任何规则命中的普通标签
  final List<String> regular;

  /// 解析 FFI 返回 JSON；结构非法时抛 [FormatError]（调用方降级处理）
  factory TagHighlightEvaluation.fromJson(Map<String, dynamic> json) {
    final rawHighlighted = json['highlighted'];
    final rawRegular = json['regular'];
    return TagHighlightEvaluation(
      highlighted: rawHighlighted is List
          ? rawHighlighted
                .whereType<Map<String, dynamic>>()
                .map(HighlightedTagGroup.fromJson)
                .toList()
          : const [],
      regular: rawRegular is List
          ? rawRegular.whereType<String>().toList()
          : const [],
    );
  }

  /// 解析 FFI JSON 字符串（非法/空返回 null——详情页优雅降级用）
  static TagHighlightEvaluation? tryDecode(String raw) {
    if (raw.isEmpty || raw == 'null') return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return TagHighlightEvaluation.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  bool get isEmpty => highlighted.isEmpty && regular.isEmpty;
}

/// 高亮标签规则列表页状态
class HighlightTagRulesState {
  const HighlightTagRulesState({
    this.rules = const [],
    this.isLoading = true,
    this.error,
  });

  final List<HighlightTagRule> rules;
  final bool isLoading;
  final String? error;

  HighlightTagRulesState copyWith({
    List<HighlightTagRule>? rules,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return HighlightTagRulesState(
      rules: rules ?? this.rules,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// 标签分组规则列表状态
class TagGroupRulesState {
  const TagGroupRulesState({
    this.rules = const [],
    this.isLoading = true,
    this.error,
  });

  final List<TagGroupRule> rules;
  final bool isLoading;
  final String? error;

  TagGroupRulesState copyWith({
    List<TagGroupRule>? rules,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return TagGroupRulesState(
      rules: rules ?? this.rules,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}