import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../providers/theme/system_bar_notifier.dart';
import '../providers/theme/theme_colors_notifier.dart';
import '../providers/theme/theme_notifier.dart';
import '../services/system_bar_service.dart';

/// 监听主题与系统栏偏好，全局同步 SystemChrome / Android Window
class SystemBarBinder extends ConsumerStatefulWidget {
  final Widget child;

  const SystemBarBinder({super.key, required this.child});

  @override
  ConsumerState<SystemBarBinder> createState() => _SystemBarBinderState();
}

class _SystemBarBinderState extends ConsumerState<SystemBarBinder>
    with WidgetsBindingObserver {
  /// 帧末重应用是否已排队（合并同一帧内的多次通知）
  bool _applyScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // [深色状态栏图标] 阅读页临时覆盖（主题 darkStatusIcon*）变化时
    // 重应用全局样式；阅读页退出置回 null 即恢复全局推算值
    SystemBarService.readerStatusBarIconDark.addListener(_onOverrideChanged);
    // [DEF-537-01] 阅读页系统栏显示模式接管状态变化（开始/结束/暂停/
    // 恢复）时重应用：接管中只同步样式，非接管时按应用设置恢复显示模式
    SystemBarService.readerSystemUiModeTakeover.addListener(
      _onTakeoverChanged,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _apply());
  }

  @override
  void dispose() {
    SystemBarService.readerStatusBarIconDark.removeListener(_onOverrideChanged);
    SystemBarService.readerSystemUiModeTakeover.removeListener(
      _onTakeoverChanged,
    );
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    _requestApply();
  }

  /// 阅读页状态栏图标覆盖值变化入口
  ///
  /// 覆盖值可能在阅读页 dispose（组件树移除阶段）里被置回 null：此时本
  /// Element 已 deactivate（尚未 unmount，mounted 仍为 true），任何
  /// ref/context 的祖先查找（ref.read / Theme.of）都会触发框架断言
  /// `Looking up a deactivated widget's ancestor is unsafe`。
  /// 只要调度器不在空闲阶段（帧处理中：transientCallbacks /
  /// midFrameMicrotasks / persistentCallbacks / postFrameCallbacks）就
  /// 推迟到本帧末、组件树稳定后再重应用；若本组件已随旧树卸载，帧末
  /// 回调里 mounted=false 直接跳过。
  void _onOverrideChanged() {
    _requestApply();
  }

  /// [DEF-537-01] 阅读页系统栏显示模式接管状态变化入口
  void _onTakeoverChanged() {
    _requestApply();
  }

  /// 重应用系统栏样式（非空闲阶段自动推迟到帧末，避免 deactivated 查找）
  void _requestApply() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      _scheduleApply();
      return;
    }
    _apply();
  }

  void _scheduleApply() {
    if (_applyScheduled) return;
    _applyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _applyScheduled = false;
      _apply();
    });
  }

  void _apply() {
    if (!mounted) return;
    final systemBar = ref.read(systemBarProvider);
    if (!systemBar.loaded) return;

    SystemBarService.applyForTheme(
      Theme.of(context),
      transparentStatusBar: systemBar.transparentStatusBar,
      immNavigationBar: systemBar.immNavigationBar,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<SystemBarState>(systemBarProvider, (_, _) => _requestApply());
    ref.listen(themeColorsProvider, (_, _) => _requestApply());
    ref.listen(themeNotifierProvider, (_, _) => _requestApply());
    return widget.child;
  }
}
