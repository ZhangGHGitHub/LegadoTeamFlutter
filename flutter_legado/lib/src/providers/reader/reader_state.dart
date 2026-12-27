import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../l10n/app_strings.dart';
import '../../models/models.dart';

part 'reader_state.freezed.dart';

/// 翻页模式
///
/// 对齐安卓原版 5 种翻页动画：覆盖/滑动/仿真/滚动/无动画
/// 注意：cover 追加在末尾（index=4），避免破坏已有持久化索引映射
enum PageTurnMode {
  scroll, // 上下滚动
  slide, // 左右滑动
  simulate, // 仿真翻页
  none, // 无动画（直接切换）
  cover; // 覆盖（新页从右向左覆盖旧页，旧页不动）

  /// 获取显示名称
  String get displayName {
    switch (this) {
      case PageTurnMode.scroll:
        return AppStrings.flipScroll;
      case PageTurnMode.slide:
        return AppStrings.flipSlide;
      case PageTurnMode.simulate:
        return AppStrings.flipSimulate;
      case PageTurnMode.none:
        return AppStrings.flipNone;
      case PageTurnMode.cover:
        return AppStrings.flipCover;
    }
  }

  /// 获取图标
  String get icon {
    switch (this) {
      case PageTurnMode.scroll:
        return '📜';
      case PageTurnMode.slide:
        return '👈';
      case PageTurnMode.simulate:
        return '📖';
      case PageTurnMode.none:
        return '⚡';
      case PageTurnMode.cover:
        return '📄';
    }
  }

  /// 从持久化名称恢复枚举值（兼容旧版 int 索引存储）
  static PageTurnMode fromStorage(String? name, int? legacyIndex) {
    // 优先使用 name 存储（新版）
    if (name != null && name.isNotEmpty) {
      for (final mode in PageTurnMode.values) {
        if (mode.name == name) return mode;
      }
    }
    // 回退：旧版 int 索引映射（0=scroll,1=slide,2=simulate,3=none）
    if (legacyIndex != null &&
        legacyIndex >= 0 &&
        legacyIndex < PageTurnMode.values.length) {
      return PageTurnMode.values[legacyIndex];
    }
    // 默认覆盖模式（对齐安卓原版）
    return PageTurnMode.cover;
  }
}

/// 阅读背景预设
class ReaderBackground {
  static const white = Color(0xFFFFFFFF);
  static const green = Color(0xFFCCEBCC);
  static const brown = Color(0xFFD4A574);
  static const dark = Color(0xFF1A1A1A);
  static const eyeProtect = Color(0xFFE8E0C8);

  static const List<Color> presets = [white, green, brown, eyeProtect, dark];
  static List<String> get labels => [
        AppStrings.whiteColor,
        AppStrings.readerBgGreen,
        AppStrings.readerBgBrown,
        AppStrings.readerBgEyeProtect,
        AppStrings.nightMode,
      ];
}

/// [M1 深色态默认修复] 阅读背景默认解析（纯函数，可单测）
///
/// 优先级：
/// 1. [customBgColor]（用户显式自定义背景，`reader_bg_use_custom` 置位）
/// 2. [storedBgIndex]（用户显式选择的预设索引，越界视为未设置；
///    含夜间预设 [ReaderBackground.dark] 0xFF1A1A1A——保留不变，显式选项）
/// 3. 主题默认：深色 → 纯黑 0xFF000000（对齐参考版实测深色阅读背景，
///    docs/parity_shots/ref_dark_20260920/10_reader.png）；
///    亮色 → [ReaderBackground.white]（原默认，行为不变）
///
/// 设计要点：「从未显式设置」时默认随主题解析；用户显式选择过的背景
/// （自定义或预设索引，含夜间预设）一律保留，不随主题切换变化。
/// 主题默认深色对齐参考纯黑；夜间预设（0xFF1A1A1A）保留为显式选项。
Color resolveReaderBackground({
  required Brightness themeBrightness,
  int? storedBgIndex,
  Color? customBgColor,
}) {
  if (customBgColor != null) return customBgColor;
  if (storedBgIndex != null &&
      storedBgIndex >= 0 &&
      storedBgIndex < ReaderBackground.presets.length) {
    return ReaderBackground.presets[storedBgIndex];
  }
  // 主题默认深色：对齐参考纯黑（非夜间预设 0xFF1A1A1A；
  // 夜间预设保留为用户显式选择的取值，索引 4 仍解析为 0xFF1A1A1A）
  return themeBrightness == Brightness.dark
      ? const Color(0xFF000000)
      : ReaderBackground.white;
}

/// [M1 深色态默认修复] 主题模式 → 有效亮度（system 取平台亮度）
Brightness themeBrightnessFor(ThemeMode mode, Brightness platformBrightness) {
  switch (mode) {
    case ThemeMode.light:
      return Brightness.light;
    case ThemeMode.dark:
      return Brightness.dark;
    case ThemeMode.system:
      return platformBrightness;
  }
}

/// 阅读器 UI 状态（immutable）
///
/// 职责边界说明（对齐 UI_RESTRUCTURE_PLAN.md §3.2 铁律）：
/// - [currentBook] / [chapters] / [chapterContent]：Rust API 返回的纯数据
/// - [isLoading] / [error]：API 调用状态
/// - [showControls]：工具栏显隐（UI 交互状态）
/// - [fontSize] / [lineHeight] / [backgroundColor] / [pageTurnMode]：阅读设置
///
/// 文本解析/净化/替换全部由 Rust 在 getChapterContent 内部完成，
/// UI 侧拿到的 [chapterContent] 已是最终渲染文本。
@freezed
class ReaderState with _$ReaderState {
  const factory ReaderState({
    /// 当前阅读的书籍
    Book? currentBook,

    /// 章节目录列表（Rust 返回，已排序）
    @Default([]) List<BookChapter> chapters,

    /// 当前章节索引
    @Default(0) int currentChapterIndex,

    /// 当前章节内阅读位置
    @Default(0) int currentChapterPos,

    /// 当前章节正文（Rust 已完成净化/替换的最终文本）
    @Default('') String chapterContent,

    /// 是否正在加载
    @Default(false) bool isLoading,

    /// 错误信息（null 表示无错误）
    String? error,

    /// 工具栏是否显示
    @Default(false) bool showControls,

    // ===== 阅读设置 =====

    /// 字体大小
    /// [C2 R1] 默认字号对齐参考（参考 ~20-22sp/行 ~14 字；原版 ReadBookConfig
    /// textSize=20sp）：18.0 → 20.0
    @Default(20.0) double fontSize,

    /// 行高倍数
    /// [C2 R2] 默认行距对齐参考（参考 ~1.7，原版 lineSpacingExtra=12）：1.6 → 1.7
    @Default(1.7) double lineHeight,

    /// 背景色
    @Default(ReaderBackground.white) Color backgroundColor,

    /// 背景图片绝对路径（[背景图片/背景透明度] 当前日夜模式解析结果；
    /// 空串 = 无图。命名主题背景通道置位且当前模式引用图片时由
    /// ReaderNotifier 解析 `ReaderBackgroundImageStore` 标识填入；
    /// 手动改色入口清空。渲染侧：固定层 + 分页模式逐页绘制，均位于
    /// 文字层之下）
    @Default('') String backgroundImage,

    /// 背景图片透明度（0–100，默认 100；主题 `bgAlpha` 同语义——只作用
    /// 于图片层，纯色背景不受影响）
    @Default(100) int backgroundAlpha,

    /// 翻页模式
    @Default(PageTurnMode.cover) PageTurnMode pageTurnMode,

    // ===== 跨章节连续分页 =====

    /// 全局页索引（跨章节连续编号，从 0 开始）
    @Default(0) int globalPageIndex,

    /// 全局总页数（所有章节页数之和）
    @Default(0) int totalPages,
  }) = _ReaderState;
}

/// 阅读器状态派生属性扩展
extension ReaderStateDerived on ReaderState {
  /// 是否存在上一章
  bool get hasPreviousChapter => currentChapterIndex > 0;

  /// 是否存在下一章
  bool get hasNextChapter => currentChapterIndex < chapters.length - 1;

  /// 当前章节对象
  BookChapter? get currentChapter {
    if (chapters.isEmpty) return null;
    if (currentChapterIndex >= chapters.length) return null;
    return chapters[currentChapterIndex];
  }

  /// 阅读进度（0.0 ~ 1.0）
  double get readingProgress {
    if (chapters.isEmpty) return 0;
    return (currentChapterIndex + 1) / chapters.length;
  }

  /// 是否为夜间（深色）背景
  ///
  /// [M1 收尾微调] 同时识别主题默认纯黑（0xFF000000，对齐参考）与
  /// 夜间预设 [ReaderBackground.dark]（0xFF1A1A1A，显式选项）；
  /// 否则纯黑默认下派生文字色会误落深灰（0xFF333333），底栏/顶栏
  /// 跟随页色时对比度不足。
  bool get isDarkBackground =>
      backgroundColor == ReaderBackground.dark ||
      backgroundColor == const Color(0xFF000000);

  /// 正文文字颜色（根据背景自动适配）
  Color get textColor =>
      isDarkBackground ? const Color(0xFFCCCCCC) : const Color(0xFF333333);
}
