// 自动任务「任务类型 → Rust TaskAction」协议组包
//
// [fix R52] 背景：Dart 侧任务类型沿用 camelCase（`refreshToc` / `updateSources`
// / `backup` / `cacheChapters`，见 `auto_task_state.dart` 与任务编辑对话框），
// 而 Rust `legado_core::auto_task::TaskAction` 的 serde 外部标签是 PascalCase
// （`RefreshToc` / `CacheChapters` / `UpdateSources` / `Backup` / `Notify(..)` /
// `Custom(..)`）。直接把 camelCase 当 action 传给 FFI 会得到
// `Parser error: unknown variant 'refreshToc', expected 'RefreshToc'…`，
// 导致**所有内置任务必失败**（实机取证见 R52）。
//
// 修复口径为**零契约变更的 Dart 侧映射**：Rust 侧枚举与 FFI 签名保持不动，
// 由本文件集中产出 Rust 可解析的 `TaskProtocol` JSON，供「立即运行」
// （`auto_task_notifier.dart`）、「定时调度」（`auto_task_scheduler.dart`）与
// 「任务调试」（`auto_task_debug_dialog.dart`）三处共用，避免再次分叉。
//
// Rust 侧可解析的形态（serde 默认外部标签）：
// - 单元变体：`{"action":"RefreshToc","params":{"bookUrl":"..."}}`
// - 带参变体：`{"action":{"Custom":"<js>"},"params":{}}`
//   （`Notify(String)` 同为 `{"action":{"Notify":"<文本>"}}`）
//
// 兜底语义（R52 明确「报错 vs 默认」）：无法识别为内置类型、也没有可执行
// 自定义脚本时**不伪造默认动作**，返回 [AutoTaskProtocolResult.unsupported]
// 由调用方给出可见提示——Rust `TaskAction` 没有 `Noop` 变体，历史代码里的
// `'noop'` 本身就是第二个必然解析失败的分支。
library;

import 'dart:convert';

/// Dart 内置任务类型（camelCase）→ Rust `TaskAction` 的 serde 标签（PascalCase）
///
/// key 统一小写便于大小写不敏感查表；value 必须与 Rust 枚举变体名逐字一致。
const Map<String, String> _builtinActionNames = {
  'refreshtoc': 'RefreshToc',
  'cachechapters': 'CacheChapters',
  'updatesources': 'UpdateSources',
  'backup': 'Backup',
};

/// 调用形态脚本：`refreshToc({"bookUrl":"..."})`
final RegExp _callScriptPattern = RegExp(
  r'^([A-Za-z_$][A-Za-z0-9_$]*)\s*\(\s*(\{[\s\S]*\})\s*\)$',
);

final RegExp _blankPattern = RegExp(r'\s+');

/// 返回 Rust `TaskAction` 的 serde 标签名；非内置类型返回 null。
///
/// 入参大小写不敏感：Dart 存量值 `refreshToc` 与已落库的 Rust 值
/// `RefreshToc` 映射到同一标签，避免历史数据二次迁移。
String? taskActionName(String taskType) =>
    _builtinActionNames[taskType.trim().toLowerCase()];

/// 协议组包结果
///
/// 用结果对象而非抛异常：调度器只需跳过并记日志，Notifier 需要把原因写进
/// 任务运行结果，异常会让「可预期的不支持类型」混进真实故障堆栈。
class AutoTaskProtocolResult {
  /// 组包成功：[protocolJson] 为 Rust `TaskProtocol` JSON
  const AutoTaskProtocolResult.success(String this.protocolJson)
      : unsupportedType = null;

  /// 无法组包：[unsupportedType] 为脚本/任务类型里识别出的类型标记
  /// （空串表示任务类型与脚本都为空）
  const AutoTaskProtocolResult.unsupported(String this.unsupportedType)
      : protocolJson = null;

  /// Rust `TaskProtocol` JSON；失败时为 null
  final String? protocolJson;

  /// 不支持的类型标记；成功时为 null
  final String? unsupportedType;

  /// 是否组包成功
  bool get isSuccess => protocolJson != null;
}

/// 由任务类型与脚本组包 Rust `TaskProtocol` JSON
///
/// 解析优先级：
/// 1. 脚本本身已是完整协议（含 `action` 键）→ 原样透传；
/// 2. 脚本内声明了内置动作（`({...})` 包裹 / 裸 JSON / `type({...})` 调用形态）
///    → 按脚本动作组包（书籍更新任务走这条：`comment` 为空，动作在 script 里）；
/// 3. 任务类型字段（`comment` / `taskType`）是内置类型 → 按类型组包；
/// 4. 脚本是非空自定义 JS → `{"action":{"Custom":"<js>"}}`；
/// 5. 其余（空类型无脚本、`noop()` 占位脚本）→ 不支持。
///
/// [taskType] 兼容 `comment`（DB 服务端字段）与 `taskType`（Dart 模型字段）。
/// [script] 为任务脚本原始值（可为空）。
AutoTaskProtocolResult buildAutoTaskProtocol({
  required String taskType,
  String? script,
}) {
  final normalized = normalizeAutoTaskScript(script ?? '');

  // 1) 已是完整协议（历史调试路径存过协议 JSON，保持兼容）
  if (_looksLikeProtocol(normalized)) {
    return AutoTaskProtocolResult.success(normalized);
  }

  // 2)/3) 识别内置动作：脚本内动作优先（它才是可执行载荷）
  final action = _parseActionObject(normalized);
  final scriptType = _stringValue(action?['type']);
  final actionName =
      taskActionName(scriptType ?? '') ?? taskActionName(taskType);
  if (actionName != null) {
    return AutoTaskProtocolResult.success(
      jsonEncode({
        'action': actionName,
        'params': _paramsFor(actionName, action),
      }),
    );
  }

  // 脚本声明了动作类型但不是内置类型（如原版协议里的 notify）：明确报不支持，
  // 不再退回当 JS 求值（对 JSON 文本求值只会得到难懂的语法/引用错误）。
  if (scriptType != null) {
    return AutoTaskProtocolResult.unsupported(scriptType);
  }

  // 4) 自定义 JS（去掉 @js:/<js> 包装后的正文即执行载荷）
  if (normalized.isNotEmpty && !_isNoOpScript(normalized)) {
    return AutoTaskProtocolResult.success(
      jsonEncode({
        'action': {'Custom': normalized},
        'params': <String, String>{},
      }),
    );
  }

  // 5) 兜底：不伪造默认动作
  return AutoTaskProtocolResult.unsupported(taskType.trim());
}

/// 规范化脚本：去掉 `@js:` 前缀与 `<js></js>` 包裹
///
/// 与 Rust `legado_core::auto_task::normalize_script` 同语义（本函数不调 FFI，
/// 保证组包可在纯 Dart 层单测）。
String normalizeAutoTaskScript(String script) {
  final trimmed = script.trim();
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('@js:')) {
    return trimmed.substring(4).trim();
  }
  if (lower.startsWith('<js>') && lower.endsWith('</js>') && trimmed.length >= 9) {
    return trimmed.substring(4, trimmed.length - 5).trim();
  }
  return trimmed;
}

/// 按动作类型提取 Rust 执行器使用的参数（只取执行器实际读取的键）
Map<String, String> _paramsFor(
  String actionName,
  Map<String, dynamic>? action,
) {
  if (action == null) return <String, String>{};
  final params = <String, String>{};
  switch (actionName) {
    case 'RefreshToc' || 'CacheChapters':
      _putNonEmpty(params, 'bookUrl', action['bookUrl'] ?? action['book_url']);
    case 'UpdateSources':
      _putNonEmpty(
        params,
        'sourceUrl',
        action['sourceUrl'] ?? action['source_url'],
      );
    case 'Backup':
      _putNonEmpty(params, 'path', action['path']);
  }
  return params;
}

void _putNonEmpty(Map<String, String> params, String key, Object? value) {
  if (value == null) return;
  final text = value.toString().trim();
  if (text.isNotEmpty) params[key] = text;
}

/// 解析脚本中的动作对象（原版 `AutoTaskProtocol` 形态）
///
/// 兼容三种书写方式，仅当最终对象带字符串 `type` 时返回：
/// 1. `({...})`：`build_book_update_task` 生成的包裹形态
/// 2. `{...}`：裸 JSON
/// 3. `refreshToc({...})`：类型名 + 参数对象的调用形态（类型取自函数名）
Map<String, dynamic>? _parseActionObject(String script) {
  if (script.isEmpty) return null;

  final direct = _withType(_decodeObject(script));
  if (direct != null) return direct;

  if (script.length >= 2 && script.startsWith('(') && script.endsWith(')')) {
    final wrapped =
        _withType(_decodeObject(script.substring(1, script.length - 1).trim()));
    if (wrapped != null) return wrapped;
  }

  final match = _callScriptPattern.firstMatch(script);
  if (match != null) {
    final inner = _decodeObject(match.group(2)!);
    if (inner != null) {
      return <String, dynamic>{
        ...inner,
        if (_stringValue(inner['type']) == null) 'type': match.group(1),
      };
    }
  }
  return null;
}

/// 仅接受「带非空字符串 `type`」的对象，避免把普通 JS 对象误判为动作
Map<String, dynamic>? _withType(Map<String, dynamic>? map) {
  if (map == null) return null;
  return _stringValue(map['type']) == null ? null : map;
}

/// 解析 JSON 对象文本；非 `{...}` 或非法 JSON 返回 null
Map<String, dynamic>? _decodeObject(String text) {
  if (!text.startsWith('{') || !text.endsWith('}')) return null;
  try {
    final decoded = jsonDecode(text);
    return decoded is Map ? decoded.cast<String, dynamic>() : null;
  } on FormatException {
    return null;
  }
}

/// 脚本是否已是完整 `TaskProtocol`（含字符串或对象形态的 `action`）
bool _looksLikeProtocol(String script) {
  final map = _decodeObject(script);
  if (map == null) return false;
  final action = map['action'];
  if (action is Map) return action.isNotEmpty;
  return _stringValue(action) != null;
}

String? _stringValue(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

/// `noop()` / `noop` 是历史空任务的占位脚本（Rust 无 `Noop` 变体），
/// 视为「无执行载荷」而不是自定义 JS。
bool _isNoOpScript(String script) {
  final compact = script.replaceAll(_blankPattern, '');
  return compact == 'noop()' || compact == 'noop';
}
