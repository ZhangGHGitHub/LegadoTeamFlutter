import 'dart:async';

import 'package:flutter/material.dart';

import 'app_progress_indicator.dart';

/// 批量进度对话框的调用方侧控制柄：封装「进度 notifier + 已关闭标记」契约。
///
/// [2.0.521 增量审查意见 1] 进度对话框可被用户用返回键关闭（调用方的
/// `barrierDismissible: false` 只挡遮罩点击）：关闭即触发对话框 State
/// dispose 释放进度 notifier，而任务可能仍在运行并继续写进度——写已释放
/// 的 notifier 即框架断言（审查已用测试复现崩溃）。因此调用方不得裸持
/// notifier 直接写值，必须经 [show] 取得控制柄并：
/// - 用 [updateProgress] 写进度（已关闭后不再触碰 notifier）；
/// - 任务结束时先查 [dismissed] 再决定是否 `Navigator.pop`——对话框已被
///   用户关闭时再 pop 会误关当前页面（审查意见 2，修改前即存在）。
///
/// 关闭标记的时序保证：[show] 依赖 `showDialog` 返回的 future——
/// `Route.popped` 语义（框架 routes.dart：future 在路由被 pop 的当下、
/// 退场动画开始之前就完成）。返回键经 maybePop→pop 关闭对话框时，
/// `.then` 回调作为微任务必然先于任务后续的任何定时器/IO 续体执行，
/// 故 [dismissed] 一定在任务下一次写进度或收尾判断之前置位。
class BatchProgressDialogController {
  BatchProgressDialogController._(this.progress);

  /// 进度文本 notifier（调用方创建；由对话框 State 随子树卸载释放）
  final ValueNotifier<String> progress;

  bool _dismissed = false;

  /// 对话框是否已被关闭（返回键或任务收尾 pop 都会置位）
  bool get dismissed => _dismissed;

  /// 写进度文本；对话框已关闭时跳过（不触碰将随对话框退场释放的 notifier）
  void updateProgress(String text) {
    if (_dismissed) return;
    progress.value = text;
  }

  /// 展示批量进度对话框并返回调用方侧控制柄。
  ///
  /// [context] 只用于同步的 `showDialog` 调用（`.then` 标记不触碰
  /// context）。`barrierDismissible` 固定 false：任务进行中不得被遮罩
  /// 点击误关；返回键无法也不应拦截（关闭后由 [dismissed] 契约兜底）。
  static BatchProgressDialogController show(
    BuildContext context, {
    required ValueNotifier<String> progress,
  }) {
    final controller = BatchProgressDialogController._(progress);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => BatchProgressDialog(progress: progress),
      ).then((_) => controller._dismissed = true),
    );
    return controller;
  }
}

/// 批量操作进度对话框（自持释放时机版）。
///
/// [2.0.521 实机验收附带修复 | 全库扫描补充] 旧写法（bookshelf_screen
/// `_updateAllBooks`、bookshelf_manage_screen `_switchSelectedSource`）在
/// `Navigator.pop` 关闭对话框后立即 dispose 进度 ValueNotifier——退场动画
/// （~150ms）期间 ValueListenableBuilder 仍挂载，窗口内子树一经重建即访问
/// 已释放 notifier（框架断言，与添加网址/导入书单/高亮重命名对话框崩溃同源）。
///
/// 本组件接管进度 notifier 的释放时机：调用方创建 notifier（异步任务需要
/// 持续写进度值，且首笔进度写入可能早于对话框首帧构建，notifier 不能由
/// 对话框延迟创建），对话框 State 在 dispose 中随子树卸载统一释放。约定：
/// notifier 只由本对话框负责释放，调用方不得重复 dispose（避免二次释放）；
/// 页面已退出导致路由被移除时，对话框同样随卸载释放（极端情形：路由在对
/// 话框首帧构建前即被移除，notifier 不致释放——一次性泄漏、无崩溃风险，
/// 页面已退出影响可忽略）。
///
/// [2.0.521 增量审查意见 1] 注意：对话框可被用户用返回键关闭（遮罩点击
/// 已被 barrierDismissible:false 挡住）——关闭后 dispose 释放 notifier 时
/// 任务可能仍在运行，「dispose 发生在退场动画结束后，故不存在访问已释放
/// 对象的路径」并不成立。调用方必须经 [BatchProgressDialogController.show]
/// 展示并经控制柄写进度/收尾，理由与契约详见该类文档。
///
/// UI 与旧内联 builder 完全一致（裸环 + 进度文本，逐字保留）。
class BatchProgressDialog extends StatefulWidget {
  const BatchProgressDialog({super.key, required this.progress});

  /// 进度文本 notifier（调用方写进度值；本对话框负责释放）
  final ValueNotifier<String> progress;

  @override
  State<BatchProgressDialog> createState() => _BatchProgressDialogState();
}

class _BatchProgressDialogState extends State<BatchProgressDialog> {
  @override
  void dispose() {
    // 进度 notifier 随对话框子树卸载（退场动画结束后）统一释放
    widget.progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: widget.progress,
      builder: (context, text, _) => AlertDialog(
        content: Row(
          children: [
            // [STAGE-UI-P43UNIFY2 B3] 裸环换接统一封装（线宽口径：保留
            // 2dp 实参；参考版主流默认 4dp 由封装默认承载）
            const SizedBox(
              width: 24,
              height: 24,
              child: AppCircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    );
  }
}