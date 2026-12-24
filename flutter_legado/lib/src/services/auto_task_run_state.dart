import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'book_api.dart';

/// 自动任务运行结果写回 DB（R51 方案 B：Dart 侧回写，零契约变更）
///
/// 对齐上游 `AutoTask.updateRunState(id, finishedAt, resultText, message, log)`：
/// - 成功：`lastResult` = message（非空），`lastError` 清空
/// - 失败：`lastError` = message（非空），`lastResult` 清空
/// - 两者都写 `lastLog` = details（非空）
/// - `lastRunAt` 写 Unix 毫秒（对应 Rust `AutoTaskRule.last_run_at: i64`）
///
/// 字段形态与 `autoTaskListRules` / `autoTaskFindRuleById` 返回的
/// `AutoTaskRule` JSON 一致（camelCase：`lastRunAt`/`lastResult`/`lastError`/
/// `lastLog`）；不写入 `lastSuccess`（仅运行时字段，不持久化）。
///
/// **整行覆盖保护**：`auto_task_update_rule` →
/// `AutoTaskRepository::update` 实为 `INSERT OR REPLACE` 整行覆盖。因此这里
/// 先 `autoTaskFindRuleById` 取 DB **最新**完整行，仅 patch 四个运行态字段
/// 后回写，保留用户并发编辑的 name/cron/script/header/customOrder 等字段。
/// 读与写之间仍有极短竞态窗口（见报告）。
///
/// best-effort：任何查询/写库失败只记日志并返回 `false`，不向调用方抛出，
/// 避免吞掉实际执行结果（内存态仍保留）。
Future<bool> persistAutoTaskRunState({
  required BookApi api,
  required String taskId,
  required int runAtMs,
  required bool success,
  required String message,
  required String details,
}) async {
  if (taskId.isEmpty) return false;
  try {
    final latest = await api.autoTaskFindRuleById(id: taskId);
    if (latest == null) return false;
    final record = Map<String, dynamic>.from(latest)..['lastRunAt'] = runAtMs;
    final trimmedMessage = message.trim();
    if (success) {
      if (trimmedMessage.isEmpty) {
        record.remove('lastResult');
      } else {
        record['lastResult'] = trimmedMessage;
      }
      record.remove('lastError');
    } else {
      record.remove('lastResult');
      if (trimmedMessage.isEmpty) {
        record.remove('lastError');
      } else {
        record['lastError'] = trimmedMessage;
      }
    }
    final trimmedDetails = details.trim();
    if (trimmedDetails.isEmpty) {
      record.remove('lastLog');
    } else {
      record['lastLog'] = trimmedDetails;
    }
    await api.autoTaskUpdateRule(ruleJson: jsonEncode(record));
    return true;
  } catch (e) {
    debugPrint('[AutoTask] 运行结果写回失败（best-effort）: $e');
    return false;
  }
}
