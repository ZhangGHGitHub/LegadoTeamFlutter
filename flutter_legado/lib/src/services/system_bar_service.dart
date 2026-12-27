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

  /// 按当前主题与偏好应用系统栏样式
  static Future<void> apply({
    required bool transparentStatusBar,
    required bool immNavigationBar,
    required Color appBarColor,
    required Color navigationBarColor,
  }) async {
    // 变量名沿用历史语义：appBar 为浅色 → 图标用深色
    final lightStatusBarIcons =
        ThemeData.estimateBrightnessForColor(appBarColor) == Brightness.light;

    // 阅读页覆盖优先（深色状态栏图标设置）
    final iconDark = readerStatusBarIconDark.value ?? lightStatusBarIcons;

    final statusBarColor = transparentStatusBar
        ? Colors.transparent
        : statusBarBag;

    final navBarColor = immNavigationBar
        ? navigationBarColor
        : Color.alphaBlend(Colors.black26, navigationBarColor);

    final lightNavIcons =
        ThemeData.estimateBrightnessForColor(navBarColor) == Brightness.light;

    if (platformIsAndroid()) {
      if (transparentStatusBar) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      } else {
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
      }
    }

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: statusBarColor,
      statusBarIconBrightness: iconDark ? Brightness.dark : Brightness.light,
      statusBarBrightness: iconDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: navBarColor,
      systemNavigationBarIconBrightness: lightNavIcons
          ? Brightness.dark
          : Brightness.light,
      systemNavigationBarContrastEnforced: false,
    );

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
