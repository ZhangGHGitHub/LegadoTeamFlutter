import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 系统栏（状态栏 / 导航栏）样式服务
///
/// 对齐 Android 原版 [BaseActivity.setupSystemBar] +
/// [AppConfig.isTransparentStatusBar] / [AppConfig.immNavigationBar]：
/// - 沉浸式状态栏开启：edge-to-edge + 透明状态栏，AppBar 背景延伸至状态栏区域
/// - 沉浸式状态栏关闭：使用原版 status_bar_bag（#19000000）实色状态栏
/// - 沉浸式导航栏开启：导航栏底色与底部 TabBar 一致
/// - 沉浸式导航栏关闭：导航栏底色加深（对标 ColorUtils.darkenColor）
///
/// Android 侧经 [MethodChannel] 同步 Window 属性，避免 MainActivity
/// onPostResume 覆盖 Dart 侧 SystemChrome 设置。
///
/// — Composer + UI ｜ 2026-08-14
class SystemBarService {
  SystemBarService._();

  static const MethodChannel _channel = MethodChannel('legado/system_bar');

  /// [测试缝隙] 平台标志提供器（生产取 `Platform.isAndroid`；单元测试可
  /// 覆写以模拟 Android 分支，测试后恢复）。
  @visibleForTesting
  static bool Function() platformIsAndroid = () => Platform.isAndroid;

  /// 原版 status_bar_bag（非沉浸式 + fullScreen 时的状态栏底色）
  static const Color statusBarBag = Color(0x19000000);

  /// [日夜双色背景/深色状态栏图标] 阅读页状态栏图标深浅临时覆盖：
  /// true = 深色图标（配浅色背景）、false = 浅色图标、null = 无覆盖
  /// （按全局 appBar 亮度推算）。
  ///
  /// 阅读页按当前命名主题的 `darkStatusIcon`/`darkStatusIconNight`
  /// （对齐参考版 `ReadBookController` 生效路径 `curStatusIconDark()`）
  /// 置位；[SystemBarBinder] 监听本通知器重应用全局样式，阅读页退出时
  /// 置回 null 即恢复全局推算值。
  static final ValueNotifier<bool?> readerStatusBarIconDark =
      ValueNotifier<bool?>(null);

  /// [DEF-537-01] 正在接管系统栏显示模式的阅读页集合。
  ///
  /// 阅读页通过 `SystemUiMode.manual` + `overlays` 隐藏状态栏/导航栏；
  /// 接管期间 [apply] 只同步样式（图标深浅/颜色/原生通道），不调用
  /// `setEnabledSystemUIMode`，避免 edgeToEdge / 全 overlays 把阅读页的
  /// 隐藏状态覆盖掉。使用持有者集合而非单个布尔值：支持阅读页之上再打开
  /// 阅读页/替换阅读页，每个阅读页 State 在 initState 接管、dispose 释放
  /// 自身，全部退出后才恢复由全局 apply 管理系统栏显示模式；阅读页被
  /// 不透明整页覆盖时暂停接管，返回阅读页时恢复接管。
  static final Set<Object> _readerSystemUiModeOwners = <Object>{};

  /// [DEF-537-01] 阅读页系统栏显示模式接管状态变化通知（true=接管中）。
  ///
  /// 接管开始/结束（含阅读页被整页覆盖暂停接管、返回阅读页恢复接管）
  /// 时通知 [SystemBarBinder] 重新运行全局同步：接管中全局 apply 只更新
  /// 样式，接管结束后由 apply 按应用设置（透明状态栏等）恢复显示模式。
  static final ValueNotifier<bool> readerSystemUiModeTakeover =
      ValueNotifier<bool>(false);

  /// [DEF-537-01] 当前是否有阅读页正在管理系统栏显示模式
  static bool get readerManagesSystemUiMode =>
      _readerSystemUiModeOwners.isNotEmpty;

  static void _syncReaderSystemUiModeTakeover() {
    final managed = _readerSystemUiModeOwners.isNotEmpty;
    if (readerSystemUiModeTakeover.value != managed) {
      readerSystemUiModeTakeover.value = managed;
    }
  }

  /// [DEF-537-01] 阅读页进入/重新显示：接管系统栏显示模式。
  ///
  /// 返回本次是否新加入了持有者集合：`true` = 本页此前未接管（首次进入
  /// 或从被不透明整页覆盖的暂停接管恢复）；`false` = 本页已在接管中
  /// （例如浮层路由开关触发的路由栈变化）。
  static bool acquireReaderSystemUiMode(Object owner) {
    final added = _readerSystemUiModeOwners.add(owner);
    if (added) {
      _syncReaderSystemUiModeTakeover();
    }
    return added;
  }

  /// [DEF-537-01] 阅读页退出：按 owner 释放系统栏显示模式接管（dispose
  /// 顶部调用，确保组件树移除等异常路径也可靠清除）
  static void releaseReaderSystemUiMode(Object owner) {
    if (_readerSystemUiModeOwners.remove(owner)) {
      _syncReaderSystemUiModeTakeover();
    }
  }

  /// [DEF-536-01] 计算系统栏样式（[apply] 下发与阅读页 `AnnotatedRegion`
  /// 声明共用同一份逻辑）。
  ///
  /// [iconDarkOverride]：`true` = 深色图标、`false` = 浅色图标、`null` =
  /// 按 [appBarColor] 亮度推算（阅读页覆盖值见 [readerStatusBarIconDark]）。
  static SystemUiOverlayStyle resolveOverlayStyle({
    required bool transparentStatusBar,
    required bool immNavigationBar,
    required Color appBarColor,
    required Color navigationBarColor,
    bool? iconDarkOverride,
  }) {
    // 变量名沿用历史语义：appBar 为浅色 → 图标用深色
    final lightStatusBarIcons =
        ThemeData.estimateBrightnessForColor(appBarColor) == Brightness.light;

    // 阅读页覆盖优先（深色状态栏图标设置）
    final iconDark = iconDarkOverride ?? lightStatusBarIcons;

    final statusBarColor = transparentStatusBar
        ? Colors.transparent
        : statusBarBag;

    final navBarColor = immNavigationBar
        ? navigationBarColor
        : Color.alphaBlend(Colors.black26, navigationBarColor);

    final lightNavIcons =
        ThemeData.estimateBrightnessForColor(navBarColor) == Brightness.light;

    return SystemUiOverlayStyle(
      statusBarColor: statusBarColor,
      statusBarIconBrightness: iconDark ? Brightness.dark : Brightness.light,
      statusBarBrightness: iconDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: navBarColor,
      systemNavigationBarIconBrightness: lightNavIcons
          ? Brightness.dark
          : Brightness.light,
      systemNavigationBarContrastEnforced: false,
    );
  }

  /// 应用主题的 AppBar 底色（[SystemBarBinder] 与阅读页声明共用）
  static Color appBarColorOf(ThemeData theme) =>
      theme.appBarTheme.backgroundColor ?? theme.colorScheme.surface;

  /// 应用主题的导航栏底色（[SystemBarBinder] 与阅读页声明共用）
  static Color navigationBarColorOf(ThemeData theme) =>
      theme.navigationBarTheme.backgroundColor ?? theme.colorScheme.surface;

  /// [DEF-536-01] 按应用主题的 appBar / navigationBar 底色计算系统栏样式，
  /// 与 [apply] 使用同一份计算逻辑（供页面级 `AnnotatedRegion` 声明）。
  static SystemUiOverlayStyle resolveOverlayStyleForTheme(
    ThemeData theme, {
    required bool transparentStatusBar,
    required bool immNavigationBar,
    bool? iconDarkOverride,
  }) {
    return resolveOverlayStyle(
      transparentStatusBar: transparentStatusBar,
      immNavigationBar: immNavigationBar,
      appBarColor: appBarColorOf(theme),
      navigationBarColor: navigationBarColorOf(theme),
      iconDarkOverride: iconDarkOverride,
    );
  }

  /// 按应用主题与系统栏偏好应用系统栏样式（[SystemBarBinder] 共用入口，
  /// 取色逻辑与阅读页声明保持一致）
  static Future<void> applyForTheme(
    ThemeData theme, {
    required bool transparentStatusBar,
    required bool immNavigationBar,
  }) {
    return apply(
      transparentStatusBar: transparentStatusBar,
      immNavigationBar: immNavigationBar,
      appBarColor: appBarColorOf(theme),
      navigationBarColor: navigationBarColorOf(theme),
    );
  }

  /// 按当前主题与偏好应用系统栏样式
  static Future<void> apply({
    required bool transparentStatusBar,
    required bool immNavigationBar,
    required Color appBarColor,
    required Color navigationBarColor,
  }) async {
    final overlayStyle = resolveOverlayStyle(
      transparentStatusBar: transparentStatusBar,
      immNavigationBar: immNavigationBar,
      appBarColor: appBarColor,
      navigationBarColor: navigationBarColor,
      iconDarkOverride: readerStatusBarIconDark.value,
    );
    // 覆盖后的图标深浅（语义：true = 浅色状态栏 / 深色图标）
    final iconDark = overlayStyle.statusBarIconBrightness == Brightness.dark;
    final statusBarColor = overlayStyle.statusBarColor!;
    final navBarColor = overlayStyle.systemNavigationBarColor!;

    // [DEF-537-01] 阅读页活动期间由阅读页自己管理系统栏显示模式
    // （_applySystemChrome 用 manual + overlays 隐藏状态栏/导航栏），
    // 全局同步只更新样式，不得调用 setEnabledSystemUIMode 改回
    // edgeToEdge / 全 overlays，否则会把阅读页的隐藏设置冲掉。
    if (platformIsAndroid() && !readerManagesSystemUiMode) {
      if (transparentStatusBar) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      } else {
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
      }
    }

    SystemChrome.setSystemUIOverlayStyle(overlayStyle);

    if (platformIsAndroid()) {
      try {
        await _channel.invokeMethod<void>('apply', {
          'transparentStatusBar': transparentStatusBar,
          'immNavigationBar': immNavigationBar,
          'statusBarColor': statusBarColor.toARGB32(),
          'navigationBarColor': navBarColor.toARGB32(),
          // [深色状态栏图标] 必须传覆盖后的 iconDark（语义：true = 浅色
          // 状态栏 / 深色图标）：MainActivity 会按该值设置 window insets
          // appearance（APPEARANCE_LIGHT_STATUS_BARS），覆盖 SystemChrome
          // 的图标样式；传全局推算值会让阅读页覆盖值在 Android 上失效。
          'lightStatusBarIcons': iconDark,
        });
      } catch (e) {
        debugPrint('SystemBarService.apply 原生通道异常: $e');
      }
    }
  }
}
