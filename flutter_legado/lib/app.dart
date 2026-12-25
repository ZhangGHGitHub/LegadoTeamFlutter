import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import 'src/models/models.dart';
import 'src/providers/auto_task/auto_task_notifier.dart';
import 'src/providers/backup_restore_refresh.dart';
import 'src/providers/bookshelf/bookshelf_notifier.dart';
import 'src/providers/privacy/privacy_notifier.dart';
import 'src/providers/privacy/privacy_content_notifier.dart';
import 'src/providers/providers.dart';
import 'src/providers/ui_settings/ui_settings_notifier.dart';
import 'src/providers/theme/app_font_notifier.dart';
import 'src/providers/theme/theme_colors_notifier.dart';
import 'src/providers/theme/theme_notifier.dart';
import 'src/routes.dart';
import 'src/screens/video_screen.dart';
import 'src/services/auto_task_scheduler.dart';
import 'src/services/auto_backup_scheduler.dart';
import 'src/services/auto_check_new_backup_scheduler.dart';
import 'src/services/auto_refresh_book_scheduler.dart';
import 'src/services/app_update_service.dart';
import 'src/services/deep_link_service.dart';
import 'src/services/headset_media_button_service.dart';
import 'src/services/platform_bridge_service.dart';
import 'src/services/process_text_service.dart';
import 'src/services/settings_service.dart';
import 'src/services/temp_dir_cleaner.dart';
import 'src/services/video_float_window.dart';
import 'src/constants/pref_keys.dart';
import 'src/l10n/app_strings.dart';
import 'src/theme/app_theme.dart';
import 'src/theme/theme_engine_parameterized.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'src/theme/md3_colors.dart';
import 'src/utils/app_route_observer.dart';
import 'src/utils/app_scroll_behavior.dart';
import 'src/utils/private_book_access.dart';
import 'src/widgets/system_bar_binder.dart';
import 'src/widgets/cover_settings_bootstrap.dart';
import 'src/widgets/eye_protection_layer.dart';
import 'src/widgets/privacy/privacy_app_start_gate.dart';
import 'src/widgets/theme_background_layer.dart';
import 'src/widgets/crash_log_dialog.dart';
import 'src/widgets/update_dialog.dart';
import 'src/widgets/verification_code_listener.dart';
import 'src/widgets/webview_bridge_listener.dart';

/// Legado App 入口 Widget
class LegadoApp extends ConsumerStatefulWidget {
  /// 初始路由（冷启动为闪屏 /welcome，对齐 WelcomeActivity）
  final String initialRoute;

  /// 上次崩溃日志内容（null 表示无崩溃记录）
  final String? lastCrashLog;

  const LegadoApp({
    super.key,
    this.initialRoute = AppRoutes.home,
    this.lastCrashLog,
  });

  /// 弹出「上次运行发生崩溃」提示弹窗（[P2-13 2026-09-18]）。
  ///
  /// 弹窗必须挂在 [MaterialApp.navigatorKey]（即
  /// [PlatformBridgeService.navigatorKey]，见 [build]）的 **Navigator 自身
  /// context** 上，而不是构建 [MaterialApp] 的 State 的 context：
  /// 后者是 Navigator 的祖先，`showDialog` → `Navigator.of(context)` 只能
  /// **向上** 查找，其上方没有 Navigator（Navigator 是它的后代）→
  /// `Null check operator used on a null value`。该异常被 main.dart 注册的
  /// `FlutterError.onError` 捕获后 `CrashLogService.logError` 重写
  /// `crash_log.txt` 并重新置崩溃标记 → 下次启动再次弹窗再次抛异常，
  /// 形成启动崩溃循环（crash_log.txt 每次启动都被刷新）。
  ///
  /// 首帧渲染完成时 [MaterialApp] 已构建、Navigator 已挂载，
  /// `navigatorKey.currentContext` 非空，`showDialog` 自该 context 向上
  /// 即可命中本 Navigator（与 [PlatformBridgeService] L661、
  /// [DeepLinkService] attach 模式同源）。
  ///
  /// 返回是否已调度弹窗；Navigator 尚未装配（如宿主未挂
  /// [PlatformBridgeService.navigatorKey]）时静默跳过本轮——崩溃日志
  /// 仍留在磁盘文件中，下次启动继续提示，不丢数据、不抛异常。
  static bool showCrashLogDialog(String crashLog) {
    final navContext = PlatformBridgeService.navigatorKey.currentContext;
    if (navContext == null) return false;
    CrashLogDialog.show(navContext, crashLog);
    return true;
  }

  /// 调度「上次崩溃」弹窗：等冷启动闪屏退出后再弹出（P2-13b）。
  ///
  /// 冷启动固定经闪屏路由（main.dart `initialRoute = AppRoutes.welcome`），
  /// [WelcomeScreen] 延时后经 `pushReplacementNamed(home)` 退出闪屏——
  /// pushReplacement 替换的是**当时栈顶路由**：若弹窗已在首帧 postFrame
  /// 弹出（栈顶），闪屏退出时弹窗路由会被一并替换掉，用户看不到提示
  /// （且「确定」不会被点按，crash_log 永不清除，每次启动重复提示）。
  ///
  /// 因此经 [TopRouteWatcher]（须已注册进
  /// `MaterialApp(navigatorObservers:)`，见 [_LegadoAppState.build]）监听
  /// 栈顶路由变化：确认栈顶不再是 [AppRoutes.welcome] 即弹窗。
  /// 当前 SDK 的 `NavigatorState` 不再公开 `routes` 列表，
  /// `NavigatorObserver.didChangeTop` 是受支持的栈顶路由观察 API。
  /// 若 [maxFrames] 帧内未观察到「已非闪屏」（60Hz 下 90 帧≈1.5s，
  /// 覆盖闪屏最大 800ms 延时 + 设置读取耗时；或 watcher 未注册）则
  /// 兜底弹出——崩溃日志仍在磁盘文件中，下次启动继续提示，
  /// 不丢数据、不抛异常。
  ///
  /// [isAlive] 供宿主 State 传入 `() => mounted`：State 已卸载即停止
  /// 重试，避免对已销毁界面弹窗。
  static void scheduleCrashLogDialog(
    String crashLog,
    bool Function() isAlive, {
    TopRouteWatcher? watcher,
    int maxFrames = 90,
  }) {
    final probe = watcher ?? TopRouteWatcher();
    var shown = false;

    void attempt(int frame) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!isAlive() || shown) return;
        if (probe.didObserveTopChange &&
            probe.topRouteName != AppRoutes.welcome) {
          // 栈顶已确认非闪屏（含无名字路由）→ 弹出
          shown = true;
          showCrashLogDialog(crashLog);
          return;
        }
        if (frame < maxFrames) {
          attempt(frame + 1);
        } else {
          // 超时兜底：事件未观察到（如 watcher 未注册）或闪屏未退出
          shown = true;
          showCrashLogDialog(crashLog);
        }
      });
    }

    attempt(0);
  }

  /// [V-B3-ROUTE 2026-10-05] 悬浮窗回全屏导航调度：等闪屏 /welcome 退出
  /// 栈顶后再压栈。
  ///
  /// 缺陷（round2 真机 2/2 复现，`.tmp/video_qa/round2/c2_*.png`）：冷启动
  /// 经 [AppRoutes.welcome] 闪屏；MainActivity.onCreate 把悬浮窗播放状态经
  /// Intent 交给 Dart（[VideoFloatWindowBridge.attach] →
  /// `_consumeInitialReturn`），回全屏导航在首帧附近触发。此时直接
  /// `pushNamed(video)` 会把 /video 压在 /welcome 之上，而 [WelcomeScreen]
  /// 延后执行的 `pushReplacementNamed(home)` 替换的是**当时栈顶**——刚压入
  /// 的 /video 被一并替换：可见播放页闪现后被书架顶掉、播放中断。
  ///
  /// 门控条件取「路由栈顶已非 /welcome」（[TopRouteWatcher] 的
  /// `didChangeTop` 由框架在路由栈变化时同步更新，天然无竞态）：
  /// - 热路径（App 已存活，onNewIntent 回全屏）：栈顶非 welcome →
  ///   [push] 同步执行，零额外延迟；
  /// - 冷启动（Navigator 未就绪或闪屏未退出）：按 [interval] 轮询，
  ///   至多 [maxAttempts] 次（默认 50ms × 60 = 3s）后放弃并回调
  ///   [onTimeout]——宁可不导航（停留当前页），也不重演「压栈后被欢迎页
  ///   替换」的错误导航。
  ///
  /// 不用「[WelcomeScreen] `_goNext` 的 `await pushReplacementNamed` 之后
  /// 置标志」：`Navigator.pushReplacement` 返回的是**新路由的 popped
  /// future**（Flutter 3.44 `navigator.dart` `return newRoute.popped;`），
  /// home 不弹栈该 await 永不完成，手写标志将永不置位（本批探针测试已实证）。
  /// 路由栈本身才是权威信号，故经 [TopRouteWatcher] 观察。
  static void scheduleFloatReturnNavigation({
    required TopRouteWatcher watcher,
    required NavigatorState? Function() navigator,
    required void Function(NavigatorState navigator) push,
    int maxAttempts = 60,
    Duration interval = const Duration(milliseconds: 50),
    VoidCallback? onTimeout,
  }) {
    void attempt(int attemptNo) {
      final nav = navigator();
      final welcomeGone =
          watcher.didObserveTopChange &&
          watcher.topRouteName != AppRoutes.welcome;
      if (nav != null && welcomeGone) {
        push(nav);
        return;
      }
      if (attemptNo >= maxAttempts) {
        onTimeout?.call();
        return;
      }
      Timer(interval, () => attempt(attemptNo + 1));
    }

    attempt(0);
  }

  @override
  ConsumerState<LegadoApp> createState() => _LegadoAppState();
}

/// 栈顶路由观察器（P2-13b 崩溃弹窗调度的一次性事件源）
///
/// 经 `MaterialApp(navigatorObservers:)` 注册；栈顶路由变化时
/// [didChangeTop]（当前 SDK 的 `NavigatorObserver` 受支持 API——
/// `NavigatorState` 不再公开 `routes` 列表）更新 [topRouteName]。
/// [didObserveTopChange] 用于区分「已观察到栈顶（无名路由为 null）」
/// 与「尚未观察到任何栈顶变化事件」。
class TopRouteWatcher extends NavigatorObserver {
  /// 自注册以来是否已观察到栈顶路由变化事件
  bool didObserveTopChange = false;

  /// 最近观察到的栈顶路由名（路由无名时为 `null`）
  String? topRouteName;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    didObserveTopChange = true;
    topRouteName = topRoute.settings.name;
  }
}

class _LegadoAppState extends ConsumerState<LegadoApp> {
  /// 栈顶路由观察器（注册进 `MaterialApp(navigatorObservers:)`，见
  /// [build]），两个只读消费者：
  /// - [P2-13b] 崩溃弹窗调度（[scheduleCrashLogDialog]）；
  /// - [V-B3-ROUTE] 悬浮窗回全屏门控（[scheduleFloatReturnNavigation]）——
  ///   确认闪屏 /welcome 已被替换出栈顶后才压入 /video。
  final TopRouteWatcher _topRouteWatcher = TopRouteWatcher();

  /// 根级隐私返回键守卫（P2-1 审查回修）
  ///
  /// 必须在 MaterialApp/WidgetsApp 之前注册，才能先于其
  /// `didPopRoute → navigator.maybePop()` 消费返回键；注册顺序在
  /// [initState]（本 State 先于 build 出的 WidgetsApp 执行）。
  late final PrivacyBackGuard _privacyBackGuard;

  /// [批10] 隐私闸门是否阻止交互（true = 未放行/加载中/读取失败）
  ///
  /// 由 build 中的 `ref.listen(privacyNotifierProvider)` 同步；启动自动检查
  /// 新备份据此在闸门放行后才弹窗，解锁时若已过 5s 延迟会立即补检查。
  final ValueNotifier<bool> _privacyGateBlocked = ValueNotifier<bool>(true);

  @override
  void initState() {
    super.initState();
    _privacyBackGuard = PrivacyBackGuard(
      () => ref.read(privacyNotifierProvider),
    );
    WidgetsBinding.instance.addObserver(_privacyBackGuard);
    // [批10] 隐私闸门状态同步：listenManual 可在 initState 使用，订阅随
    // State 自动释放；fireImmediately 保证首帧（隐私加载可能早于 build
    // 完成）也能拿到真实闸门状态，避免自动检查永久停在「已锁定」。
    ref.listenManual(privacyNotifierProvider, (previous, next) {
      _privacyGateBlocked.value = privacyGateBlocksApp(next);
    }, fireImmediately: true);
    // 系统栏样式由 [SystemBarBinder] 按偏好与主题统一驱动
    // 首帧渲染后检查上次崩溃日志并弹窗提示
    // [P2-13 2026-09-18] 弹窗上下文改用全局 Navigator（见
    // [showCrashLogDialog]）：本 State 自身 context 是 MaterialApp 的
    // **祖先**，showDialog 向上找 Navigator 时其上方并无 Navigator
    // （Navigator 是它的后代）→ 抛异常 → FlutterError.onError 重写
    // crash_log.txt 并置崩溃标记 → 下次启动再弹再抛，形成启动崩溃循环。
    // [P2-13b 2026-09-19] 实机验证发现冷启动闪屏 /welcome 退出时
    // pushReplacementNamed 会连同栈顶的弹窗路由一起替换掉（弹窗一闪
    // 即逝），故经 [scheduleCrashLogDialog] + [TopRouteWatcher]（didChangeTop
    // 事件驱动 + 90 帧超时兜底）确认闪屏退出后再弹；watcher 已在下方
    // MaterialApp.navigatorObservers 注册。
    if (widget.lastCrashLog != null && widget.lastCrashLog!.isNotEmpty) {
      LegadoApp.scheduleCrashLogDialog(
        widget.lastCrashLog!,
        () => mounted,
        watcher: _topRouteWatcher,
      );
    }
    // [UI-fix v2.0.3 | 2026-08-08] 定时任务应用内调度器启动装配
    //（Task #146，对齐原版 App.kt 启动时 AutoTaskScheduler.refresh；
    // 引擎已在 main.dart 先行初始化，此处可直接注入 BookApi） — QoderCN
    // [R51] 调度执行结果写回 DB 后静默刷新 notifier，让列表立即可见
    AutoTaskScheduler.instance.attach(
      ref.read(bookApiProvider),
      onRunStatePersisted: () => ref
          .read(autoTaskNotifierProvider.notifier)
          .loadTasks(silent: true),
    );
    // [批40] 自动备份调度：启动首帧后判定一次，之后回前台（resumed）再判定
    //（对齐原版 MainActivity.onResume → Backup.autoBack）
    AutoBackupScheduler.attach(ref.read(bookApiProvider));
    // 自动刷新书架：冷启动首帧后延迟 2s 判定一次（对齐原版
    // MainActivity.onPostCreate → postDelayed(2000) → upAllBookToc）；
    // `auto_refresh` 关闭时直接跳过，`onlyUpdateRead` 只刷新已读完的书；
    // 进程内只执行一次（不挂 resumed），失败静默、成功轻量 SnackBar 提示。
    AutoRefreshBookScheduler.attach(
      api: ref.read(bookApiProvider),
      settings: ref.read(settingsProvider),
      onBookshelfChanged: () async {
        if (!mounted) return;
        await ref.read(bookshelfNotifierProvider.notifier).refresh();
      },
      onResult: _showAutoRefreshNotice,
    );
    // 「文字操作显示搜索」（process_text）：启动时把偏好应用到 Android
    // PROCESS_TEXT 入口组件（activity-alias），对齐原版设置页以组件状态
    // 回写偏好的双向一致性；非 Android 平台直接跳过。
    unawaited(ProcessTextMenuService.syncFromPref(ref.read(settingsProvider)));
    // [批10] autoCheckNewBackup 启动检查：冷启动、隐私闸门放行后延迟 5s
    // 检查一次 WebDAV 远端是否有比本地新的备份；进程内只查一次，不挂
    // resumed。确认后走共享恢复链并刷新全局 provider（与设置页恢复同一实现）。
    AutoCheckNewBackupScheduler.attach(
      api: ref.read(bookApiProvider),
      privacyLocked: _privacyGateBlocked,
      refreshAfterRestore: () async {
        if (!mounted) return;
        await reloadAppStateAfterBackupRestore(ref);
      },
      // 审查回修 P2：闪屏 /welcome 期间弹窗会被后续 replace 连带丢弃；
      // 等 TopRouteWatcher 确认栈顶已是主路由（书架）后再弹。
      canPresentPrompt: () =>
          _topRouteWatcher.didObserveTopChange &&
          _topRouteWatcher.topRouteName == AppRoutes.home,
    );
    // 启动清扫系统临时目录中残留的 WebDAV 备份/恢复目录（批10/批11 登记）：
    // 首帧后异步执行，不阻塞启动；只清理超过 1 小时未修改的目录，失败仅
    // 记日志（见 [TempDirCleaner]）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(TempDirCleaner().sweep());
    });
    // P1-11：监听系统 legado:// / yuedu:// 深链 → Association；
    // P1-4：注入本地书籍导入器，消费外部书籍文件 VIEW intent（content://）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final deepLink = DeepLinkService.instance;
      deepLink.isSplashVisible = () =>
          !_topRouteWatcher.didObserveTopChange ||
          _topRouteWatcher.topRouteName == AppRoutes.welcome;
      deepLink.attach(
        PlatformBridgeService.navigatorKey,
        importLocalBook: (path) =>
            ref.read(bookshelfNotifierProvider.notifier).importLocalBook(path),
      );
    });
    // [V-B3] 视频悬浮窗：注册原生事件处理与回全屏导航后 attach
    // （attach 会拉取冷启动经 MainActivity Intent 带回的播放状态）
    VideoFloatWindowCoordinator.instance
      ..openFullscreen = _openVideoFromFloatWindow
      ..onNotice = _showFloatWindowNotice
      // [A3] 浮窗入口私密闸门：浮窗不走路由，创建点静默判定（不弹框）
      ..canEnterWindowForBook = _canEnterFloatWindowForBook;
    VideoFloatWindowBridge.instance.attach();
    // [批9a 项5] 自动更新：启动后延迟检查（每日最多一次，语义对齐原版
    // MainActivity.upVersion 的 lastCheckUpdate+24h 门）。偏好关/Mock/DEBUG
    // 构建直接跳过；失败静默不弹任何提示；有更新且未忽略才弹 UpdateDialog。
    // 不实现 updateToVariant 通道（待裁决，见 AppUpdateService.checkDailyOnStartup）。
    unawaited(_maybeAutoCheckUpdate());
    // [批9b-5] 耳机媒体键服务：注册 `legado/headset_media_button` 通道与
    // 生命周期观察者（后台会话释放/前后台判定），阅读器挂载时再 attach
    // 前台处理器。任何失败静默，不阻塞启动。
    unawaited(
      ref
          .read(headsetMediaButtonServiceProvider)
          .start()
          .catchError((Object e) => debugPrint('[耳机按键] 初始化失败（忽略）：$e')),
    );
  }

  /// 启动自动检查更新（批9a 项5）
  ///
  /// 延迟 5s（首帧 + 闪屏退出前不抢占启动 IO）；仅在偏好开启时执行。
  /// 弹窗经全局 Navigator context（与崩溃弹窗同源，见 showCrashLogDialog）。
  Future<void> _maybeAutoCheckUpdate() async {
    try {
      final enabled = await SettingsService().getBoolPref(
        PrefKeys.autoUpdateVariant,
        defaultValue: true,
      );
      if (!enabled) return;
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!mounted) return;
      final info = await AppUpdateService().checkDailyOnStartup();
      if (info == null || !mounted) return;
      final navContext = PlatformBridgeService.navigatorKey.currentContext;
      if (navContext == null || !navContext.mounted) return;
      final service = AppUpdateService();
      await showAppUpdateDialog(navContext, info: info, service: service);
    } catch (_) {
      // 自动检查链路任何异常静默：不阻塞启动、不打扰用户
    }
  }

  /// [V-B3] 悬浮窗「全屏」/通知点击回传：导航到视频页从交回位置续播
  ///
  /// [V-B3-ROUTE] 冷启动时须等闪屏 /welcome 退出栈顶后再压栈，否则会与
  /// `pushReplacementNamed(home)` 竞争、刚压入的 /video 被整体替换
  /// （round2 真机 2/2；详见 [scheduleFloatReturnNavigation]）。
  void _openVideoFromFloatWindow(VideoFloatWindowState state, Book? book) {
    final args = VideoScreenArgs(
      videoUrl: state.directUrl ?? book?.bookUrl ?? '',
      title: state.chapterTitle?.isNotEmpty == true
          ? state.chapterTitle!
          : (state.title.isNotEmpty ? state.title : AppStrings.videoPlayTitle),
      book: book,
      presetUrl: state.url,
      presetHeaders: state.headers,
      presetMpdPath: state.mpdTempPath,
      initialResumeMs: state.positionMs,
      initialChapterIndex: state.chapterIndex >= 0 ? state.chapterIndex : null,
      initialSpeed: state.speed,
      initialPlaying: state.playing,
    );
    // 统一就绪循环覆盖两段等待：冷启动首帧前 Navigator 未装配（原
    // addPostFrameCallback 推迟逻辑）+ 闪屏 /welcome 未退出栈顶（本批修复）。
    LegadoApp.scheduleFloatReturnNavigation(
      watcher: _topRouteWatcher,
      navigator: () => PlatformBridgeService.navigatorKey.currentState,
      push: (navigator) =>
          navigator.pushNamed(AppRoutes.video, arguments: args),
      onTimeout: () => debugPrint('[VideoFloat] 闪屏未在等待窗口内退出，放弃本次回全屏导航（停留当前页）'),
    );
  }

  /// [A3] 浮窗入口私密判定（无 BuildContext，故只做静默判定不弹框）
  ///
  /// 悬浮窗可能在原生事件回调里创建，无法承载验证对话框；未授权即拒绝
  /// 创建，并提示用户回应用内验证（与 `PrivateBookGate` 同一判定链）。
  /// 判定链任何异常按 fail-open 放行，绝不因一次 IO 失败锁死播放。
  Future<bool> _canEnterFloatWindowForBook(Book book) async {
    try {
      await ref.read(privacyNotifierProvider.notifier).ensureLoaded();
      final content = await ref
          .read(privacyContentProvider.notifier)
          .ensureLoaded();
      final privacy = ref.read(privacyNotifierProvider);
      return isBookAllowedWithoutPrompt(book, privacy, content);
    } catch (e) {
      debugPrint('[VideoFloat] 私密闸门判定失败（放行）：$e');
      return true;
    }
  }

  /// [V-B3] 悬浮窗用户可见提示（经全局 Navigator context）
  void _showFloatWindowNotice(String message) {
    final context = PlatformBridgeService.navigatorKey.currentContext;
    if (context == null) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 自动刷新书架完成提示（轻量 SnackBar）
  ///
  /// 仅在书架主路由可见且隐私闸门放行时提示：避免冷启动自动刷新结束时
  /// 用户已在阅读页/隐私锁屏，SnackBar 弹在无关界面（阅读页遮挡正文）。
  /// 其余情形静默丢弃——刷新结果仍可通过书架章节数变化观察。
  void _showAutoRefreshNotice(AutoRefreshBookResult result) {
    final message = result.notice;
    if (message == null || !mounted) return;
    if (_privacyGateBlocked.value) {
      debugPrint('[AutoRefreshBook] 隐私闸门未放行，跳过完成提示');
      return;
    }
    if (!_topRouteWatcher.didObserveTopChange ||
        _topRouteWatcher.topRouteName != AppRoutes.home) {
      debugPrint('[AutoRefreshBook] 当前不在书架主路由，跳过完成提示');
      return;
    }
    final context = PlatformBridgeService.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_privacyBackGuard);
    // [批10] 先解除调度器对隐私 notifier 的监听，再释放 notifier
    AutoCheckNewBackupScheduler.instance?.dispose();
    // 自动刷新调度器持有启动 Timer 与捕获 ref 的闭包：随根 State 释放，
    // 避免测试/热重启后残留定时器与单例引用
    AutoRefreshBookScheduler.instance?.dispose();
    _privacyGateBlocked.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeState = ref.watch(themeNotifierProvider);
    // [UI-FIX v2.0.5 | 2026-08-08] 自定义主题颜色接入 MaterialApp（对齐原版
    // ThemeConfigFragment 日间/夜间颜色配置，设置页修改后全局即时生效） — Qoder
    final themeColors = ref.watch(themeColorsProvider);
    // [应用字体入口 2026-11-11] 应用界面字体：成功后 family 非空，ThemeData
    // 换字体族 → MaterialApp 立即重建生效；加载失败/超时 family 为 null，
    // 界面继续用默认字体（阅读正文不受影响）。
    final appFont = ref.watch(appFontProvider);
    ref.listen<AppFontState>(appFontProvider, (previous, next) {
      // 只提示启动加载失败；外观页导入失败由该页 toast 负责，避免同一条
      // 消息全局 SnackBar + 页面 toast 重复弹出
      if (next.errorOrigin != AppFontErrorOrigin.startup) return;
      final message = next.errorMessage;
      if (message == null || message == previous?.errorMessage) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final navContext = PlatformBridgeService.navigatorKey.currentContext;
        if (navContext == null || !navContext.mounted) return;
        ScaffoldMessenger.of(navContext)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      });
    });
    // [审查 P2-1] 0 = 未设置（参考版重置/未设置槽写透明 0）：兜底不生成
    // Color(0x00000000)，否则 AppBar/Scaffold 会变透明、前景按暗色取白。
    Color? c(int? argb) => argb != null && argb != 0 ? Color(argb) : null;

    // [MD3 Batch 0 | 2026-08-28] 按 paletteId 装配内置 MD3 调色板
    //（阶段D 2.0.270 起默认 def「默认」；自定义 themeConfigList 4 色仍可叠加，
    // 自定义已应用色优先于内置 palette role——UI_MD3_PLAN.md 第九节并存模型）
    final palette = Md3Palettes.byId(themeState.paletteId);
    // [UI_SYNC_REFACTOR S4] 主题引擎参数化：themeStyle 非 none 时按
    // paletteStyle/contrastLevel 从调色板锚点 seed 生成明暗两套角色
    //（material_color_utilities Scheme* 类，对齐参考 ThemeEngine）；
    // AMOLED 仅暗色纯黑。并存模型保持：动态壁纸 > 自定义四色 > 参数化
    // seed > 内置色板（自定义四色仍叠加于参数化结果之上）
    final uiTheme = ref.watch(uiSettingsProvider);
    var effectivePalette = palette;
    if (uiTheme.themeStyle != 'none') {
      final seed = c(themeColors.primary) != null
          ? c(themeColors.primary)!.toARGB32()
          : palette.seed;
      final contrast = double.tryParse(uiTheme.themeContrastLevel) ?? 0.0;
      final generated = buildParameterizedRoles(
        style: uiTheme.themeStyle,
        seed: seed,
        contrastLevel: contrast,
        amoledDark: uiTheme.themeAmoled,
      );
      effectivePalette = Md3Palette(
        id: '${palette.id}__param',
        label: palette.label,
        seed: seed,
        light: generated.light,
        dark: generated.dark,
      );
    } else {
      // [R57 方案 A | 2026-12-25] 默认配色风格（themeStyle='none'，内置色板）
      // 下纯黑深色模式不能失效：对齐参考版 ThemeEngine.kt:63-64,132-143
      // 的「配色解析后置覆盖」，与参数化路径共用同一套 AMOLED 覆盖取值。
      // 优先级不变：下方 AppTheme.palette 的显式自定义四色（如
      // themeColors.backgroundNight）仍在 effectivePalette 之后覆盖；
      // wallpaperColorFollow 只覆写 primary/accent，不影响纯黑背景。
      // 亮色角色不受影响（applyAmoledToPalette 只改暗色角色）。
      effectivePalette = applyAmoledToPalette(
        palette,
        amoled: uiTheme.themeAmoled,
      );
    }

    // P1-8：有背景图时 Scaffold 透明，露出全局壁纸层（对齐原版
    // BaseActivity.upBackgroundImage → decorView.background）
    // [UI_SYNC_REFACTOR R1] 跟随壁纸取色（Material You）：开关开启且系统
    // 提供动态色板时，primary/accent 取动态色 role，其余 role 沿用内置
    // palette；关闭或无动态色板时维持原并存模型（自定义四色 > palette）
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final uiSettings = ref.watch(uiSettingsProvider);
        final followWallpaper = uiSettings.wallpaperColorFollow;
        final lightTheme = _withOptionalTransparentScaffold(
          AppTheme.palette(
            brightness: Brightness.light,
            palette: effectivePalette,
            primary: followWallpaper
                ? lightDynamic?.primary
                : c(themeColors.primary),
            accent: followWallpaper
                ? lightDynamic?.tertiary
                : c(themeColors.accent),
            background: followWallpaper ? null : c(themeColors.background),
            bottomBackground: followWallpaper
                ? null
                : c(themeColors.bottomBackground),
            // [批13] 字体色不随壁纸取色关闭：参考版深色个性化槽位独立于
            // 动态取色；未设置（null）时 AppTheme 保留内置 palette role
            primaryTextColor: c(
              themeColors.primaryTextColorFor(Brightness.light),
            ),
            secondaryTextColor: c(
              themeColors.secondaryTextColorFor(Brightness.light),
            ),
            fontFamily: appFont.family,
          ),
          themeColors.bgImage,
        );
        final darkTheme = _withOptionalTransparentScaffold(
          AppTheme.palette(
            brightness: Brightness.dark,
            palette: effectivePalette,
            primary: followWallpaper
                ? darkDynamic?.primary
                : c(themeColors.primaryNight),
            accent: followWallpaper
                ? darkDynamic?.tertiary
                : c(themeColors.accentNight),
            background: followWallpaper ? null : c(themeColors.backgroundNight),
            bottomBackground: followWallpaper
                ? null
                : c(themeColors.bottomBackgroundNight),
            // 夜间为 0 时逐字段继承日间（ThemeColorsState 内解析）
            primaryTextColor: c(
              themeColors.primaryTextColorFor(Brightness.dark),
            ),
            secondaryTextColor: c(
              themeColors.secondaryTextColorFor(Brightness.dark),
            ),
            fontFamily: appFont.family,
          ),
          themeColors.bgImageNight,
        );

        return CoverSettingsBootstrap(
          child: MaterialApp(
            title: 'Legado',
            // [UI-FIX v2.0.2 | 2026-08-06] 平台桥接服务经此 Key 分发页面跳转 / SnackBar
            //（Task #114，服务层无 BuildContext） — QoderCN
            navigatorKey: PlatformBridgeService.navigatorKey,
            // [UI-FIX v2.0.7 | 2026-08-09] 全局路由观察器（Task #26）：目录页等
            // 「返回重现需刷新」的页面经 RouteAware 订阅，从阅读器返回时
            // 即时刷新缓存云图标/当前章节（对齐原版 SAVE_CONTENT 事件刷新）
            // [P2-13b 2026-09-19] _topRouteWatcher：崩溃弹窗调度器（见
            // [LegadoApp.scheduleCrashLogDialog]）监听 didChangeTop，确认冷启动
            // 闪屏 /welcome 退出（pushReplacementNamed 换栈顶）后才弹窗
            navigatorObservers: [
              appRouteObserver,
              // [批9c 复审 P2] 书架只看不透明页面路由，浮层菜单/弹窗不撤销
              opaquePageRouteObserver,
              _topRouteWatcher,
            ],
            debugShowCheckedModeBanner: false,
            theme: lightTheme,
            darkTheme: darkTheme,
            // 主题模式由 ThemeNotifier 驱动（亮/暗/跟随系统，全局实时切换）
            themeMode: themeState.themeMode,
            // 全局统一滚动物理（BouncingScrollPhysics，对齐安卓原版回弹手感）
            scrollBehavior: AppScrollBehavior(),
            // 全局字体缩放：对齐原版 AppContextWrapper.getFontScale
            // （fontScale 为 null 表示跟随系统，不覆盖平台缩放）
            builder: (context, child) {
              final scale = themeState.fontScale;
              // [设置批9b | 2026-11-09] 隐私启动闸门：最内层直接包住 Navigator
              // child，未解锁/加载中/凭据读取失败时 child 完全不显示，避免任何
              // 路由或弹层绕过应用锁。生命周期（后台宽限失效）由闸门转发给
              // PrivacyNotifier。— 全栈工程师
              Widget wrapped = PrivacyAppStartGate(child: child!);
              // 全局验证码请求监听（对标原版 SourceVerificationHelp 全局监听，
              // 书源 JS 挂起等待验证码时跨页面弹窗）
              wrapped = VerificationCodeListener(child: wrapped);
              // BackstageWebView DOM 通道（@webjs / 正文 webJs / java.webView*）
              wrapped = WebViewBridgeListener(child: wrapped);
              // 沉浸式状态栏 / 导航栏：对齐原版 transparentStatusBar / immNavigationBar
              wrapped = SystemBarBinder(child: wrapped);
              // P1-8：按当前亮度叠全局背景图（分组卡片仍自带不透明底，可读性保留）
              // [设置批2b-1a] 背景图虚化（日/夜半径 0..100，参考版 bgImageBlurring/
              // bgImageNBlurring）：只虚化背景图本身，内容层不受影响；图层恒定
              // 结构（Stack 两槽）已消除「无图→有图」重建应用子树的既有风险 —
              // 全栈工程师
              final backgroundBrightness = Theme.of(context).brightness;
              final backgroundDark = backgroundBrightness == Brightness.dark;
              wrapped = ThemeBackgroundLayer(
                path: themeColors.bgImageFor(backgroundBrightness),
                blurRadius: backgroundDark
                    ? uiTheme.bgImageDarkBlurring
                    : uiTheme.bgImageBlurring,
                child: wrapped,
              );
              // [设置批2a-1 | 2026-11-01] 护眼模式全局叠加（对齐参考版
              // BaseComposeActivity：整个 App 内容统一套暖色颜色矩阵；含全屏
              // 阅读页/漫画页/弹层，纯绘制不拦截手势，系统栏在 Flutter 视图外
              // 不受影响）。挂在背景图层之外，壁纸同样被滤镜统一处理 — 全栈工程师
              wrapped = EyeProtectionLayer(child: wrapped);
              if (scale == null) return wrapped;
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: wrapped,
              );
            },
            initialRoute: widget.initialRoute,
            // [UI-fix v2.0.167] routes map → onGenerateRoute：命名路由统经
            // AppRoutes.generateRoute 构建，Android 上按分档覆盖转场时长
            onGenerateRoute: AppRoutes.generateRoute,
          ),
        );
      },
    );
  }

  /// 本地背景图可用时让 Scaffold 透明，露出下层壁纸
  ThemeData _withOptionalTransparentScaffold(ThemeData base, String path) {
    if (!isThemeBackgroundFileUsable(path)) return base;
    return base.copyWith(scaffoldBackgroundColor: Colors.transparent);
  }
}
