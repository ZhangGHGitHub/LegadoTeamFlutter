import 'package:flutter/material.dart';

import 'app_progress_indicator.dart';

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
/// 对话框延迟创建），对话框 State 在 dispose 中随子树卸载统一释放——那时
/// 退场动画已结束，不存在访问已释放对象的路径。约定：notifier 只由本对话框
/// 负责释放，调用方不得重复 dispose（避免二次释放）；页面已退出导致路由被
/// 移除时，对话框同样随卸载释放（极端情形：路由在对话框首帧构建前即被移除，
/// notifier 不致释放——一次性泄漏、无崩溃风险，页面已退出影响可忽略）。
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