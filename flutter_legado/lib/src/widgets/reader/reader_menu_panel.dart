import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_strings.dart';
import '../../models/models.dart';
import '../../providers/providers.dart'
    show bookApiProvider, replaceEnableDefaultProvider;
import '../../providers/reader/reader_menu_style_notifier.dart';
import '../../providers/reader/reader_notifier.dart';
import '../../providers/reader/reader_top_bar_actions_notifier.dart';
import '../../providers/theme/theme_notifier.dart';
import '../../providers/ui_settings/ui_settings_notifier.dart';
import '../../routes.dart';
import '../../screens/reader_config_panel.dart' show readerAdvConfigProvider;
import '../../screens/source_edit_screen.dart';
import '../../services/system_brightness.dart';
import '../../utils/source_login_entry.dart';
import '../../utils/txt_toc_rule.dart' show isLocalTxtBook;
import 'change_chapter_source_sheet.dart';
import 'change_source_flow.dart';
import 'effective_replaces_sheet.dart';
import 'reader_charset_dialog.dart';
import 'reader_download_dialog.dart';
import 'reader_action_helpers.dart';
import 'reader_menu_slider.dart';
import 'reader_menu_style.dart';
import 'reader_toc_rule_dialog.dart';
import 'reader_top_bar_actions.dart';
import 'text_processing_sheet.dart';
import '../../utils/error_message.dart';

/// [UI_SYNC_REFACTOR S2-1] 阅读菜单单块底部面板（对齐参考 ReadBookMenuBar）
///
/// 结构：屏幕顶栏（返回/标题模式或胶囊/换源/刷新正文/下载/更多溢出 +
/// 章节信息块）→ 底部 Surface（进度滑条行 + 可配置五键图标网格）。
/// [批3a] 菜单配色/底栏布局/顶栏标题模式由 ReaderMenuStyle 驱动。
/// [PARITY A5] 键集收敛对齐参考版默认键集：动作行 = 全文搜索/自动翻页/
/// 目录/朗读/设置（参考 ReadButtonConfigDelegate.kt:197-203
/// DEFAULT_ENABLED_BUTTON_IDS = search/auto_page/catalog/read_aloud/setting，
/// 显示顺序 ReadBookContract.kt:404+ ReadBookButtonIds；批3a 起按
/// 每行图标数/行数溢出分页；无字号/亮度键（参考 showBrightnessView 默认
/// "0" 亮度隐藏，字号/亮度保留在读内入口 ReaderSettingsSheet /
/// ReaderConfigPanel）。
/// 常挂载+双向动画（visible 驱动）。
class ReaderMenuPanel extends ConsumerStatefulWidget {
  final bool visible;
  final VoidCallback onBack;
  final VoidCallback onAddBookmark;
  final VoidCallback onOpenCatalog;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenAdvancedConfig;
  final VoidCallback onOpenContentSearch;
  final VoidCallback onReadAloud;
  final VoidCallback onToggleAutoPage;
  final VoidCallback onOpenReplaceRules;

  /// 自动翻页进行中（阅读页运行时状态，由 ReaderScreen 传入，不持久化）
  final bool autoPageActive;

  /// 是否显示菜单内「自动翻页速度」页（受控，由 ReaderScreen 维护）
  final bool autoReadPageOpen;

  /// 自动翻页速度（秒，1~120，键 autoReadSpeed）
  final int autoPageSpeedSeconds;

  /// 调整自动翻页速度（已限制在 1~120）
  final ValueChanged<int>? onAutoPageSpeedChanged;

  /// 速度滑条松手（可落盘保存）
  final ValueChanged<int>? onAutoPageSpeedChangeEnd;

  /// 从「自动翻页速度」页返回主菜单
  final VoidCallback? onBackFromAutoReadPage;

  /// 停止自动翻页（速度页「停止」按钮）
  final VoidCallback? onStopAutoPage;

  /// 打开翻页动画设置（速度页「设置」按钮）
  final VoidCallback? onOpenPageAnimSettings;

  /// 亮度条模式三档（'0'=不显示 / '1'=横条 / '2'=竖条，对齐参考版
  /// PreferKey.readBrightnessMode；[批1b-1] 取代旧布尔 showBrightnessView）
  final String brightnessMode;

  /// 竖条位置（'0'=左侧 / '1'=右侧，对齐参考版
  /// PreferKey.readBrightnessControlPosition，仅模式='2' 生效）
  final String brightnessVwPos;
  final String progressBehavior;
  final ValueChanged<int>? onSeekPage;

  /// 进度滑条显示样式 '0' 常驻 / '1' 不显示（参考 readSliderMode，默认 '0'）
  final String readSliderMode;

  /// 父级是否已处理底部系统 inset（`paddingDisplayCutouts` 外层 Padding）
  ///
  /// [批3a P1-1] 为 true 时浮动外边距不再叠加 `MediaQuery.padding.bottom`，
  /// 非浮动面板也不在内部 SafeArea 计底部，避免导航栏/手势条双计。
  final bool parentHandlesBottomInset;

  /// 旧「工具栏跟随页面」布尔参数（兼容既有调用方）
  ///
  /// [批3a] 配色已由 `readBarStyle`（0 系统 / 1 跟随阅读背景 / 2 自定义）
  /// 统一承载；本参数保留签名兼容，但不再参与渲染。旧持久化键
  /// `readBarStyleFollowPage` 仅在 `readBarStyle` 缺失时迁移。
  final bool styleFollowPage;

  /// [批4d] 进度条拖动振动注入点（测试可替换为计数器）
  @visibleForTesting
  static void Function() onSeekHaptic = HapticFeedback.selectionClick;

  const ReaderMenuPanel({
    super.key,
    required this.visible,
    required this.onBack,
    required this.onAddBookmark,
    required this.onOpenCatalog,
    required this.onOpenSettings,
    required this.onOpenAdvancedConfig,
    required this.onOpenContentSearch,
    required this.onReadAloud,
    required this.onToggleAutoPage,
    required this.onOpenReplaceRules,
    this.autoPageActive = false,
    this.autoReadPageOpen = false,
    this.autoPageSpeedSeconds = 10,
    this.onAutoPageSpeedChanged,
    this.onAutoPageSpeedChangeEnd,
    this.onBackFromAutoReadPage,
    this.onStopAutoPage,
    this.onOpenPageAnimSettings,
    this.brightnessMode = '0',
    this.brightnessVwPos = '1',
    this.progressBehavior = 'page',
    this.onSeekPage,
    this.readSliderMode = '0',
    this.parentHandlesBottomInset = false,
    this.styleFollowPage = false,
  });

  @override
  ConsumerState<ReaderMenuPanel> createState() => _ReaderMenuPanelState();
}

class _ReaderMenuPanelState extends ConsumerState<ReaderMenuPanel>
    with SingleTickerProviderStateMixin {
  /// [批4d] 进度条振动按整数档去重：拖动跨页/跨章才短振一次
  int? _lastSeekHapticValue;

  /// 进度滑条拖动态（仅驱动顶栏/底栏背景透明度，内容不变淡）
  ///
  /// 对齐参考版 ReadBookMenuBar：拖动时背景表面 alpha 降到不超过 30%，
  /// 图标与文字保持原样；独立 ValueNotifier 避免拖动每帧重建整块面板。
  final ValueNotifier<bool> _progressDragging = ValueNotifier<bool>(false);

  /// 拖动时背景表面透明度（参考 resolveReadMenuSurfaceAlpha）
  double _surfaceAlphaPercent(ReaderMenuStyle style, bool dragging) {
    final configured = style.blurAlpha;
    return (dragging ? configured.clamp(0, 30) : configured) / 100.0;
  }

  void _maybeSliderHaptic({double? value, bool force = false}) {
    final cfg = ref.read(readerAdvConfigProvider);
    if (!(cfg?.sliderVibrator ?? false)) return;
    if (value != null) {
      final rounded = value.round();
      if (!force && rounded == _lastSeekHapticValue) return;
      _lastSeekHapticValue = rounded;
    }
    ReaderMenuPanel.onSeekHaptic();
  }

  // 进出场：进 220（fadeIn180 内含）/ 出 180（对齐参考 0.88 缩放族）
  late final AnimationController _menuController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 180),
    value: widget.visible ? 1 : 0,
  );

  @override
  void didUpdateWidget(covariant ReaderMenuPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      widget.visible ? _menuController.forward() : _menuController.reverse();
      // 菜单由显示变为隐藏：复位拖动状态（菜单重新打开时不应残留变淡效果）
      if (oldWidget.visible && !widget.visible) {
        _progressDragging.value = false;
      }
    }
  }

  @override
  void dispose() {
    _progressDragging.dispose();
    _menuController.dispose();
    super.dispose();
  }

  /// [批31] 切换「目录显示反转」并持久化到 `Book.readConfig.reverseTocDisplay`
  ///
  /// 对齐原版 `TocViewModel.reverseToc`：仅改展示序（数据/章节索引不变），
  /// 目录页读取同一 Book 对象即按「先数据反转、再显示反转」组合渲染。
  ///
  /// [批32] 改走单键写 `updateReadConfigField`：`updateBook` 是整书快照写，
  /// Dart `ReadConfig` 未建模的键（`useGlobalAudioSkip`/`tocExpanded`/
  /// `manualReplaceRuleIds` 等）会在往返中被清空；单键写只合并该键。
  Future<void> _toggleReverseTocDisplay(Book book) async {
    final cfg = book.readConfig ?? const ReadConfig();
    final next = !cfg.reverseTocDisplay;
    try {
      await ref
          .read(bookApiProvider)
          .updateReadConfigField(
            book.bookUrl,
            'reverseTocDisplay',
            jsonEncode(next),
          );
      if (!mounted) return;
      final updated = book.copyWith(
        readConfig: cfg.copyWith(reverseTocDisplay: next),
      );
      ref.read(readerNotifierProvider.notifier).updateCurrentBook(updated);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(
        SnackBar(
          content: Text(AppStrings.settingsSaveFailedWith(errorMessage(e))),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(readerNotifierProvider);
    final notifier = ref.read(readerNotifierProvider.notifier);
    final book = state.currentBook;
    final chapter =
        (state.chapters.isNotEmpty &&
            state.currentChapterIndex < state.chapters.length)
        ? state.chapters[state.currentChapterIndex]
        : null;
    final cs = Theme.of(context).colorScheme;
    // [批3a] 菜单配色由 readBarStyle 统一定源：
    // 0 系统 / 1 跟随阅读背景 / 2 自定义（种子或自定义主题色）。
    // 旧参数 widget.styleFollowPage 保留兼容，但 readBarStyle 优先。
    final menuStyle = ref.watch(readerMenuStyleProvider);
    final menuColors = resolveReaderMenuColors(
      style: menuStyle,
      isDark: Theme.of(context).brightness == Brightness.dark,
      scheme: cs,
      pageBackgroundColor: state.backgroundColor,
      pageTextColor: state.textColor,
      // [批3a P2-3] paletteStyle='' 时跟随应用主题调色板
      appPaletteStyle: uiSettingsListenable.value.themeStyle,
    );
    final autoPageActive = widget.autoPageActive;
    // [批3b] 菜单模糊只由 readMenu*BlurMode 控制（移除全局 enableBlur 硬编码）；
    // 顶栏模糊时 Material 透明，由 _wrapMenuSurface 的 BackdropFilter 承载。
    final topBarBlurMode = _effectiveBlurMode(menuStyle, isTopBar: true);
    final radius = menuStyle.bottomCornerRadius.toDouble();
    // 底部面板形态由 readMenuFloatingBottomBar 统一控制：默认浮动卡片
    // （16dp 边距 + 四角圆角，对齐参考版 3.26.34）；关闭浮动时为全宽贴底
    // （仅上圆角）。速度页沿用同一规则。
    final panelRadius = menuStyle.floatingBottomBar
        ? BorderRadius.circular(radius)
        : BorderRadius.vertical(top: Radius.circular(radius));
    // [批3b P2-5] 淡入淡出只作用于内容；模糊/边框层在 FadeTransition 外
    final fade = CurvedAnimation(
      parent: _menuController,
      curve: const Interval(0, 0.82, curve: Curves.easeOut),
    );
    // [批3b P2-3] None 档无模糊但仍按 blurAlpha 半透明。
    // [DEF-545-03] 拖动进度条时顶栏背景不参与变淡（只有底部面板变淡），
    // 故此处恒按非拖动透明度计算。
    final topBarColor = topBarBlurMode == ReaderMenuBlurMode.none
        ? menuColors.background.withValues(
            alpha: _surfaceAlphaPercent(menuStyle, false),
          )
        : Colors.transparent;

    return Positioned.fill(
      child: AnimatedBuilder(
        animation: _menuController,
        builder: (context, child) {
          final v = _menuController.value;
          if (v == 0) return const SizedBox.shrink();
          return IgnorePointer(ignoring: !widget.visible, child: child!);
        },
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // [批3a] 顶栏风格/标题模式/胶囊/合并按钮由菜单配置驱动。
                //
                // [DEF-545-03] 拖动进度条时只有底部面板背景变淡（参考版
                // 3.26.34 行为）：顶栏背景保持常驻不透明度，故顶栏不再监听
                // _progressDragging（也避免拖动每帧重建顶栏）— full-stack-engineer
                _buildTopBar(
                  context,
                  menuStyle,
                  menuColors,
                  book,
                  chapter,
                  topBarColor,
                  fade,
                ),
                // 底部面板贴底，但高度不超过顶栏剩余空间：横屏/空间不足时
                // 面板内部可滚动，避免渲染溢出（参考版 heightIn(max) 思路）。
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return Align(
                        alignment: Alignment.bottomCenter,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight,
                          ),
                          child: SingleChildScrollView(
                            key: const ValueKey('reader-menu-bottom-scroll'),
                            physics: const ClampingScrollPhysics(),
                            child: ValueListenableBuilder<bool>(
                              valueListenable: _progressDragging,
                              builder: (context, dragging, _) {
                                return _buildBottomPanel(
                                  context,
                                  style: menuStyle,
                                  colors: menuColors,
                                  panelRadius: panelRadius,
                                  notifier: notifier,
                                  state: state,
                                  autoPageActive: autoPageActive,
                                  fade: fade,
                                  dragging: dragging,
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            // [批1b-1] 亮度竖条（模式='2'）：贴左/右缘居中（对齐参考版
            // ReadBookMenuBar.kt:189-274 CenterStart/CenterEnd + 圆角 40
            // 胶囊形态）；与底部面板/顶部栏不重叠，滑动手势区域独立，
            // 不遮挡翻页点击区（菜单展开时翻页手势本已停用）— 全栈工程师
            if (widget.brightnessMode == '2' && !widget.autoReadPageOpen)
              // [批3a P2-11] 竖条前景与胶囊底色 cs.surface 同源
              _buildVerticalBrightnessBar(
                context,
                Theme.of(context).colorScheme.onSurfaceVariant,
                menuColors.accent,
              ),
          ],
        ),
      ),
    );
  }

  /// [批3b] 有效模糊模式：非浮动底栏不支持 LiquidGlass，回落 Haze
  int _effectiveBlurMode(ReaderMenuStyle style, {required bool isTopBar}) {
    final mode = isTopBar ? style.topBarBlurMode : style.bottomBarBlurMode;
    if (!isTopBar &&
        !style.floatingBottomBar &&
        mode == ReaderMenuBlurMode.liquidGlass) {
      return ReaderMenuBlurMode.haze;
    }
    return mode;
  }

  /// [批3b] 边框色：日夜自定义优先，0 回落 outlineVariant
  Color _menuBorderColor(BuildContext context, ReaderMenuStyle style) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final argb = isDark ? style.borderColorNight : style.borderColor;
    return argb != 0
        ? Color(normalizeReaderMenuColor(argb))
        : Theme.of(context).colorScheme.outlineVariant;
  }

  /// [批3b] 模糊/高光/边框外壳
  ///
  /// - Haze：BackdropFilter(sigma=readMenuBlurRadius) + 背景 alpha/100，
  ///   可选 blurColor tint（0=跟随菜单背景）；
  /// - Progressive：Haze 上叠线性渐变（顶栏上实下透、底栏下实上透，近似）；
  /// - LiquidGlass：Haze + 1dp 白色高光描边 + 顶部白色 10% 镜面渐变；
  /// - 边框：底栏整框、顶栏仅下边线（胶囊开启时参考版不画）。
  Widget _wrapMenuSurface(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool isTopBar,
    required BorderRadius borderRadius,
    required Animation<double> fade,
    required bool dragging,
    required Widget child,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mode = _effectiveBlurMode(style, isTopBar: isTopBar);
    final haze = mode != ReaderMenuBlurMode.none;
    final glass = mode == ReaderMenuBlurMode.liquidGlass;
    final blurStyle = isTopBar
        ? style.topBarBlurStyle
        : style.bottomBarBlurStyle;
    final progressive = haze && blurStyle == ReaderMenuBlurStyle.progressive;

    // [批3b P2-4] None 档不应用 tint；Haze/LiquidGlass 才使用 blurColor。
    final tintArgb = isDark ? style.blurColorNight : style.blurColor;
    final tint = tintArgb != 0
        ? Color(normalizeReaderMenuColor(tintArgb))
        : null;
    final baseColor = tint ?? colors.background;
    final alpha = _surfaceAlphaPercent(style, dragging);
    final surfaceColor = baseColor.withValues(alpha: alpha);
    final scope = isTopBar ? 'topbar' : 'bottom';

    // 模糊/高光层在内容之下；边框层必须在内容之后（最上层），
    // 否则会被不透明 Material 子层盖住。
    final effectLayers = <Widget>[];
    final borderLayers = <Widget>[];

    if (haze) {
      // [批3b P2-4] Progressive 不再「均匀 tint + 渐变叠加」，直接让
      // BackdropFilter 的子层绘制渐变：实边 alpha=设置值、透边 alpha=0。
      final Widget backdropChild = progressive
          ? DecoratedBox(
              key: ValueKey('reader-$scope-blur-progressive'),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: isTopBar
                      ? Alignment.topCenter
                      : Alignment.bottomCenter,
                  end: isTopBar ? Alignment.bottomCenter : Alignment.topCenter,
                  colors: [surfaceColor, surfaceColor.withValues(alpha: 0)],
                ),
              ),
            )
          : ColoredBox(
              key: ValueKey('reader-$scope-blur-tint'),
              color: surfaceColor,
            );
      effectLayers.add(
        Positioned.fill(
          child: BackdropFilter(
            key: ValueKey('reader-$scope-blur-backdrop'),
            filter: ImageFilter.blur(
              sigmaX: style.blurRadius.toDouble(),
              sigmaY: style.blurRadius.toDouble(),
            ),
            child: backdropChild,
          ),
        ),
      );
    }
    if (glass) {
      effectLayers.add(
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              key: ValueKey('reader-$scope-liquid-glass'),
              decoration: BoxDecoration(
                borderRadius: borderRadius,
                border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.10),
                    Colors.white.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    // 边框：底栏整框；顶栏仅下边线（参考 ReadBookMenuBarTitle 胶囊时跳过）
    if (style.borderWidth > 0 && !(isTopBar && style.titleCapsule)) {
      final borderColor = _menuBorderColor(context, style);
      if (isTopBar) {
        borderLayers.add(
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: style.borderWidth.toDouble(),
            child: ColoredBox(
              key: const ValueKey('reader-topbar-border'),
              color: borderColor,
            ),
          ),
        );
      } else {
        borderLayers.add(
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('reader-bottom-border'),
                decoration: BoxDecoration(
                  borderRadius: borderRadius,
                  border: Border.all(
                    color: borderColor,
                    width: style.borderWidth.toDouble(),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    // [批3b P2-5] 仅内容层做 FadeTransition；模糊层/边框层不受整体
    // OpacityLayer 影响，打开时模糊立即可见、内容淡入。
    return ClipRRect(
      borderRadius: borderRadius,
      child: Stack(
        children: [
          ...effectLayers,
          FadeTransition(
            key: ValueKey('reader-$scope-content-fade'),
            opacity: fade,
            child: child,
          ),
          ...borderLayers,
        ],
      ),
    );
  }

  /// 底部面板外壳：默认浮动卡片（16dp 边距、四角圆角，参考版 3.26.34）；
  /// readMenuFloatingBottomBar 关闭时为全宽贴底（仅上圆角）。
  Widget _buildBottomPanel(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required BorderRadius panelRadius,
    required ReaderNotifier notifier,
    required ReaderState state,
    required bool autoPageActive,
    required Animation<double> fade,
    required bool dragging,
  }) {
    final blurMode = _effectiveBlurMode(style, isTopBar: false);
    // [批3b P2-3] None 档仍按 blurAlpha 半透明（无 BackdropFilter）；
    // 拖动进度条时背景表面 alpha 同样降到不超过 30%（参考版）。
    final barColor = blurMode == ReaderMenuBlurMode.none
        ? colors.background.withValues(
            alpha: _surfaceAlphaPercent(style, dragging),
          )
        : Colors.transparent;
    Widget surface = _panelSurface(
      context,
      style: style,
      colors: colors,
      barColor: barColor,
      panelRadius: panelRadius,
      notifier: notifier,
      state: state,
      autoPageActive: autoPageActive,
    );
    surface = _wrapMenuSurface(
      context,
      style: style,
      colors: colors,
      isTopBar: false,
      borderRadius: panelRadius,
      fade: fade,
      dragging: dragging,
      child: surface,
    );
    if (style.floatingBottomBar) {
      // [批3a P1-1] 浮动形态：外边距 16 + 系统导航栏/手势条高度；
      // 面板内部 SafeArea(bottom:false)，避免同一 padding.bottom 双计。
      final bottomInset = widget.parentHandlesBottomInset
          ? 0.0
          : MediaQuery.paddingOf(context).bottom;
      surface = Padding(
        key: const ValueKey('reader-bottom-panel-floating'),
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottomInset),
        child: surface,
      );
    }
    // 参考版浮动图标行位置 2/3（左下/右下）：位于底部面板上方；
    // 自动翻页速度页打开时不显示该行（对齐参考版 ReadBookMenuRoutePage）。
    if (style.showTitleBarIcons &&
        !widget.autoReadPageOpen &&
        style.titleBarIconPosition >= 2) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildFloatingIconRow(
            context,
            style: style,
            colors: colors,
            autoPageActive: autoPageActive,
            alignEnd: style.titleBarIconPosition == 3,
          ),
          surface,
        ],
      );
    }
    return surface;
  }

  Widget _panelSurface(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required Color barColor,
    required BorderRadius panelRadius,
    required ReaderNotifier notifier,
    required ReaderState state,
    required bool autoPageActive,
  }) {
    return Material(
      key: const ValueKey('reader-bottom-panel-surface'),
      color: barColor,
      borderRadius: panelRadius,
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        // 贴底全宽形态面板延伸到屏幕底部，内部 SafeArea 避让导航栏；
        // 浮动形态底部留白已由外层 Padding 计入；父级已处理时不再重复。
        bottom: !style.floatingBottomBar && !widget.parentHandlesBottomInset,
        child: IconTheme(
          data: IconThemeData(color: colors.text),
          child: widget.autoReadPageOpen
              ? _buildAutoReadPage(context, colors)
              : Builder(
                  builder: (context) {
                    // 默认仅图标形态对齐参考版 3.26.34：面板 padding
                    // top8/bottom12，进度行与按钮行间距 8，按钮行 48dp
                    // 点击盒（y564~612）；带文字的非默认形态保留原间距。
                    final compactBar = !style.showIconText;
                    return Padding(
                      // 参考版 MenuBottomBar：Column padding(top=8dp,
                      // bottom=12dp/16dp+导航栏)；速度页仍按
                      // ReadBookMenuRoutePage。
                      padding: EdgeInsets.only(
                        top: 8,
                        bottom: compactBar ? 12 : 16,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.brightnessMode == '1') ...[
                            _buildHorizontalBrightnessRow(colors),
                            const SizedBox(height: 4),
                          ],
                          // readSliderMode='1' 时整行隐藏（含上一章/下一章
                          // 按钮，对齐参考版 AnimatedVisibility 包裹整行）
                          if (widget.readSliderMode != '1')
                            _buildProgressRow(context, notifier, state, colors),
                          SizedBox(height: compactBar ? 8 : 12),
                          _buildActionRow(
                            context,
                            style: style,
                            colors: colors,
                            autoPageActive: autoPageActive,
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }

  /// 菜单内「自动翻页速度」页（对齐参考版 ReadBookMenuBar.kt:883-905 的
  /// ReadBookMenuRoutePage(AutoRead) + AutoReadSheet.kt AutoReadContent）
  ///
  /// 布局（360dp 宽参考，页位于浮动底部面板内，非浮动时全宽贴底）：
  /// - 页顶 8dp（48dp 触控返回按钮比 32dp 视觉按钮上下各外扩 8dp）；
  /// - 标题行：返回触控容器 x=8..56，标题 x=60 起，尾部留 48dp；
  /// - 内容左右 16dp：居中秒数 → 8dp → 速度卡片（全宽 328dp）→ 12dp →
  ///   目录 / 停止 / 设置（48dp 触控、24dp 图标、labelSmall）；
  /// - 页底 16dp；高度上限 0.64 窗高，超出可滚动。
  Widget _buildAutoReadPage(
    BuildContext context,
    ResolvedReaderMenuColors colors,
  ) {
    final ts = Theme.of(context).textTheme;
    final speed = widget.autoPageSpeedSeconds.clamp(1, 120).toInt();

    Widget actionButton({
      required String id,
      required IconData icon,
      required String label,
      required VoidCallback onTap,
    }) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 参考版 ActionButton：FilledTonalIconButton（视觉 40dp、触控 48dp）
          // + labelSmall（无额外间距）；图标 24dp
          IconButton.filledTonal(
            key: ValueKey('reader-auto-read-$id'),
            icon: Icon(icon, size: 24),
            tooltip: label,
            onPressed: onTap,
          ),
          Text(label, style: ts.labelSmall?.copyWith(color: colors.text)),
        ],
      );
    }

    // 返回按钮：参考版 SmallTonalButton 视觉 32dp 圆（surfaceContainerLow
    // 底、18dp 图标），触控/语义容器 48dp；位于标题行左侧 x=8..56。
    final backButton = Tooltip(
      message: AppStrings.back,
      child: Semantics(
        container: true,
        button: true,
        label: AppStrings.back,
        child: SizedBox(
          key: const ValueKey('reader-auto-read-back'),
          width: 48,
          height: 48,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => widget.onBackFromAutoReadPage?.call(),
              child: Center(
                child: Container(
                  key: const ValueKey('reader-auto-read-back-visual'),
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.container,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Symbols.arrow_back_rounded,
                    size: 18,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 最大高度对齐参考版 ReadBookMenuBar.kt:388-391（AutoRead 路由 0.64 倍
    // 窗高）；内容超出最大高度时在页内滚动，避免横屏/大字体时溢出
    final maxHeight = MediaQuery.sizeOf(context).height * 0.64;
    return ConstrainedBox(
      key: const ValueKey('reader-auto-read-page'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        key: const ValueKey('reader-auto-read-scroll'),
        child: Padding(
          // 页 top 8 + 48 触控标题行 = 视觉 16dp 上边距 + 32dp 按钮 +
          // 16dp 标题行下边距（与参考 ReadBookMenuRoutePage 等效）
          padding: const EdgeInsets.only(top: 8, bottom: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 8, right: 16),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    children: [
                      backButton,
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          AppStrings.autoPageSpeed,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ts.titleMedium?.copyWith(color: colors.text),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          AppStrings.autoPageSpeed,
                          style: ts.titleSmall?.copyWith(color: colors.text),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${speed}s',
                          style: ts.bodyLarge?.copyWith(color: colors.text),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _AutoReadSpeedCard(
                      colors: colors,
                      speedSeconds: speed,
                      onSpeedChanged: widget.onAutoPageSpeedChanged,
                      onSpeedChangeEnd: widget.onAutoPageSpeedChangeEnd,
                    ),
                    // 卡片自带底部 4dp 内边距，合计与下一行间距 12dp（参考版）
                    const SizedBox(height: 8),
                    // 参考版 3.26.34：三个按钮中心 x=96/180/264（间距 84），
                    // 面板内左右各 40dp 后 spaceBetween 得到相同中心。
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 40),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                        actionButton(
                          id: 'catalog',
                          // 参考版 ic_toc 为 Material Symbols
                          // format_list_bulleted outlined 形状（圆点列表）
                          icon: Symbols.format_list_bulleted,
                          label: AppStrings.catalog,
                          onTap: () {
                            ref
                                .read(readerNotifierProvider.notifier)
                                .hideControls();
                            widget.onOpenCatalog();
                          },
                        ),
                        actionButton(
                          id: 'stop',
                          // 参考版 ic_auto_page_stop 路径与 Material Symbols
                          // logout outlined 一致（左半页框 + 向右箭头）
                          icon: Symbols.logout,
                          label: AppStrings.stop,
                          onTap: () {
                            widget.onStopAutoPage?.call();
                            ref
                                .read(readerNotifierProvider.notifier)
                                .hideControls();
                          },
                        ),
                        actionButton(
                          id: 'settings',
                          // 参考版 ic_settings 为 Material Symbols settings
                          // outlined
                          icon: Symbols.settings,
                          label: AppStrings.settings,
                          onTap: () {
                            ref
                                .read(readerNotifierProvider.notifier)
                                .hideControls();
                            widget.onOpenPageAnimSettings?.call();
                          },
                        ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ===== [批1b-1 审查回修 P1-1] 亮度横条行（模式='1'） =====

  /// 亮度横条行：自动亮度钮 + 亮度滑条（对齐参考版 BrightnessBar
  /// 横排形态；亮度值与竖条同源 SystemBrightness 服务）。
  Widget _buildHorizontalBrightnessRow(ResolvedReaderMenuColors colors) {
    return _HorizontalBrightnessRow(colors: colors);
  }

  // [P2-9 | 2026-09-24] 换源流程（Fix B）：await 导航 → 路由以新 bookUrl
  // pop（发生了切换）时重载书/目录/强制刷新正文（见
  // ReaderNotifier.reloadAfterSourceChange）；用户取消（pop null）
  // 不做任何事（不重载、不提示）。
  // [SB-HUNT | 2026-09-25] 统一至 runChangeSourceFlow（与顶栏换源入口
  // 共用）：notifier 级共享重入锁（在途第二触发静默忽略）+ 必收清理
  // （clearSnackBars，离场/异常也不留残留）+ 结果去重（成功反馈只保留
  // 换源页「已切换到」，阅读器侧只弹失败条）。原 [P2-9 fix/fix2] 的
  // 无类型 pushNamed 与 10min 进行中条语义见 change_source_flow.dart。
  Future<void> _changeSourceFlow(BuildContext context, Book book) =>
      runChangeSourceFlow(ref, context, book);

  // [P2-9 | 2026-09-24] 刷新正文流程（Fix A）：强制联网抓取（绕过缓存，
  // 见 ReaderNotifier.refreshChapterContent）→ 显式成功反馈 / 失败反馈
  // 含原因（失败保留旧正文，不清空）。
  Future<void> _refreshContentFlow(BuildContext context) async {
    // [P2-9 fix2 | 2026-09-24] 与 _changeSourceFlow 同一慢路径竞态：强制
    // 抓取 > 4s（SnackBar 默认自动消失时长）时，旧写法 controller.close()
    // 踩 scaffold.dart:341 `_snackBars.first == controller` 断言 / 空队
    // 列 StateError，结果条永不出现。修法：进行中条显式 10min duration +
    // 结果就绪收起（[SB-HUNT | 2026-09-25] 改 clearSnackBars 必收，见下）
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(readerNotifierProvider.notifier);
    // [C5-hunt | 2026-09-24] 重入守卫：已有刷新在途时进行中 SnackBar 已
    // 在展示，静默返回（避免 N 次点击堆叠 N 个 SnackBar / N 次强制抓取，
    // 与换源流程 _applying 防重入同形态；notifier 侧 _refreshing 兜底）
    if (notifier.isRefreshing) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(AppStrings.refreshingContent),
        duration: const Duration(minutes: 10),
      ),
    );
    final err = await notifier.refreshChapterContent();
    // [SB-HUNT | 2026-09-25] 必收清理（与换源流程统一）：先 clearSnackBars
    // （root 队列、空队列安全、不踩 scaffold.dart:341 断言）——抓取期间
    // 用户离场（context 已卸载）也不留进行中条；结果条仅在仍在阅读场展示
    messenger.clearSnackBars();
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          err == null
              ? AppStrings.contentRefreshed
              : AppStrings.refreshContentFailed(errorMessage(err)),
        ),
      ),
    );
  }

  // ── 顶栏动作池（批37）──────────────────────────────────────────

  /// 「更多」菜单里动作项的值前缀（`action:<id>`），与既有固定项区分
  static const String _moreActionValuePrefix = 'action:';

  /// 「更多」菜单里已有同义入口的动作 id（目录/界面设置/添加书签/替换规则
  /// + 底部常驻动作行的全文搜索/自动翻页/朗读）
  ///
  /// 兜底列表跳过这些项，避免同一菜单出现两个同义入口；这些动作本身
  /// 已在固定位置（「更多」菜单项或底部五键行动作行），不会丢失。
  static const Set<String> _moreMenuOwnActionIds = {
    'catalog',
    'setting',
    'addBookmark',
    'replace',
    // [批37b P2-1] 底部动作行常驻的三项：顶栏未显示时不再在「更多」重复
    'search',
    'auto_page',
    'read_aloud',
  };

  /// 本地书判定（批37b P2-3）
  ///
  /// origin 为空视为本地（存量/未落库书没有书源可换源/刷新），其余复用
  /// 类型感知的 [BookType.isLocalBook]（对齐参考版 `Book.isLocal`）——
  /// 仅看 origin 会漏掉 type 位标记的本地书。
  static bool _isLocalBook(Book book) =>
      book.origin.trim().isEmpty || BookType.isLocalBook(book);

  /// 本地 TXT 判定（[批43b P3-4] 统一走 `utils/txt_toc_rule.dart::isLocalTxtBook`）
  ///
  /// 与 Rust `is_local_txt_book`（本地存储 + `bookUrl` 扩展名 `.txt/.text`）
  /// 同构；此前本处只认 `originName.endsWith('.txt')`，会漏 `.text` 且与
  /// Rust 准入不一致（UI 可见但设置失败）。
  static bool _isLocalTxtBook(Book book) => isLocalTxtBook(book);

  /// 顶栏动作按钮（40dp 紧凑热区，支持长按二级动作）
  ///
  /// 参考版 TopBarActionButton 用 combinedClickable 同时支持点击/长按。
  /// IconButton 自带 tooltip 在移动端默认「长按显示」，会与二级菜单抢手势，
  /// 故改用外层手动触发 Tooltip（find.byTooltip/无障碍语义仍可用），长按
  /// 交给 GestureDetector。
  ///
  /// [批3a] 图标容器三态由 `titleBarIconStyle` 独立控制（0 透明 / 1 圆底 /
  /// 2 描边）；合并模式下按钮不再各自包容器，由外层胶囊统一承载。
  Widget _buildTopBarActionButton(
    BuildContext context, {
    required Book? book,
    required ReaderTopBarActionDef def,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool merged,
  }) {
    final onLongPress = def.longPress == null
        ? null
        : () => _performTopBarLongPress(context, book, def.longPress!);
    if (merged) {
      return Tooltip(
        message: def.label,
        triggerMode: TooltipTriggerMode.manual,
        child: GestureDetector(
          key: ValueKey('reader-topbar-action-${def.id}'),
          onLongPress: onLongPress,
          child: _topBarIconSurface(
            context,
            icon: def.icon,
            label: def.label,
            style: style,
            colors: colors,
            merged: true,
            onTap: () => unawaited(_performTopBarAction(context, book, def.id)),
          ),
        ),
      );
    }
    return Tooltip(
      message: def.label,
      triggerMode: TooltipTriggerMode.manual,
      child: _TopBarHitFrame(
        hitKey: ValueKey('reader-topbar-action-${def.id}'),
        label: def.label,
        onTap: () => unawaited(_performTopBarAction(context, book, def.id)),
        onLongPress: onLongPress,
        visual: _topBarVisualCircle(
          icon: def.icon,
          label: def.label,
          style: style,
          colors: colors,
          merged: false,
        ),
      ),
    );
  }

  /// [批3a] 顶栏图标按钮表面（40dp 圆形热区，图标 20dp）
  ///
  /// [merged] 为 true 时由外层合并胶囊提供底色/描边，本按钮只画图标；
  /// 独立按钮按 `titleBarIconStyle` 画三态容器。非选中图标用
  /// onSurfaceVariant（参考 `ReadMenuGlassButtonSurface`）。
  Widget _topBarIconSurface(
    BuildContext context, {
    required IconData icon,
    required String label,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool merged,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: _topBarVisualCircle(
          icon: icon,
          label: label,
          style: style,
          colors: colors,
          merged: merged,
        ),
      ),
    );
  }

  /// 顶栏图标按钮的 40dp 视觉圆（不含点击层；点击层见 [_TopBarHitFrame]）
  Widget _topBarVisualCircle({
    required IconData icon,
    required String label,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool merged,
  }) {
    // 顶栏动作当前无选中态（无调用方传 selected）；合并态仅染图标。
    final tint = colors.onSurfaceVariant;
    Color? containerColor;
    Border? border;
    if (merged) {
      containerColor = null;
    } else {
      switch (style.titleIconStyle) {
        case ReaderMenuIconStyle.tonal:
          containerColor = colors.container;
        case ReaderMenuIconStyle.outlined:
          containerColor = Colors.transparent;
          border = Border.all(
            color: colors.onSurfaceVariant.withValues(alpha: 0.45),
          );
        default:
          containerColor = Colors.transparent;
      }
    }
    if (!merged && style.topBarLiquidGlassButtons) {
      containerColor = colors.container.withValues(alpha: 0.55);
      border = Border.all(color: Colors.white.withValues(alpha: 0.18));
    }
    return Container(
      key: ValueKey('reader-topbar-icon-surface-$label'),
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: containerColor,
        border: border,
      ),
      child: Icon(icon, size: 20, color: tint),
    );
  }

  /// 执行一个顶栏动作（顶栏按钮与「更多」兜底项共用同一实现）
  Future<void> _performTopBarAction(
    BuildContext context,
    Book? book,
    String id,
  ) async {
    final notifier = ref.read(readerNotifierProvider.notifier);
    switch (id) {
      case 'download':
        // 对齐原版 menu_download → 离线缓存范围对话框（默认起始 = 当前章）
        showReaderOfflineCacheDialog(context, ref);
      case 'refresh':
        await _refreshContentFlow(context);
      case 'change_source':
        if (book != null) await _changeSourceFlow(context, book);
      case 'toc_rule':
        // 批43：对齐原版 menu_toc_regex → TxtTocRuleDialog：选择规则弹层，
        // 选中后单列写 books.tocUrl + 清本地章节缓存 + 重载目录/正文；
        // 「管理规则」入口在弹层内（不再直接跳规则库管理页）。
        if (book != null) {
          await showReaderTocRuleDialog(
            context,
            ref,
            book: book,
            onApplied: (updated) => notifier.reloadAfterTocRuleChange(updated),
          );
        }
      case 'charset':
        showReaderCharsetDialog(context, ref);
      case 'catalog':
        widget.onOpenCatalog();
      case 'search':
        widget.onOpenContentSearch();
      case 'auto_page':
        widget.onToggleAutoPage();
      case 'read_aloud':
        widget.onReadAloud();
      case 'setting':
        widget.onOpenSettings();
      case 'addBookmark':
        widget.onAddBookmark();
      case 'replace':
        widget.onOpenReplaceRules();
      case 'theme':
        // 对齐原版 fabNightTheme：显式写日/夜，外层书架同步联动
        await ref
            .read(themeNotifierProvider.notifier)
            .toggleDayNight(
              isNight: Theme.of(context).brightness == Brightness.dark,
            );
      case 'prev_chapter':
        await notifier.prevChapter();
        notifier.hideControls();
      case 'next_chapter':
        await notifier.nextChapter();
        notifier.hideControls();
    }
  }

  /// 执行长按二级动作
  void _performTopBarLongPress(
    BuildContext context,
    Book? book,
    ReaderTopBarLongPress longPress,
  ) {
    switch (longPress) {
      case ReaderTopBarLongPress.changeSource:
        if (book != null) _showChangeSourceLongPress(context, book);
      case ReaderTopBarLongPress.cacheManage:
        // 长按缓存 = 进入缓存管理页（短按仍是离线缓存范围对话框）
        Navigator.pushNamed(context, AppRoutes.offlineCache);
    }
  }

  /// 换源长按菜单（对齐参考版 ChangeSourceMenuItems：换书源 / 单章换源）
  void _showChangeSourceLongPress(BuildContext context, Book book) {
    final state = ref.read(readerNotifierProvider);
    final chapter = state.currentChapter;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Symbols.article_rounded),
              title: Text(AppStrings.singleChapterChangeSource),
              subtitle: Text(
                chapter?.title.isNotEmpty == true
                    ? chapter!.title
                    : AppStrings.replaceCurrentChapterOnly,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.pop(sheetCtx);
                showChangeChapterSourceSheet(
                  context,
                  bookUrl: book.bookUrl,
                  bookName: book.name,
                  author: book.author,
                  chapterIndex: state.currentChapterIndex,
                  chapterTitle: chapter?.title ?? '',
                );
              },
            ),
            ListTile(
              leading: const Icon(Symbols.swap_horiz_rounded),
              title: Text(AppStrings.changeBookSource),
              subtitle: Text(AppStrings.changeBookSourceDesc),
              onTap: () {
                Navigator.pop(sheetCtx);
                unawaited(_changeSourceFlow(context, book));
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── 分区 1：屏幕顶部工具栏（[批3a] 标题模式/胶囊/合并按钮）──
  //
  // 参考版 `ReadBookMenuBarTitle.kt`：
  // - titleBarMode '0' 书名在顶栏行内 / '1' 书名另起一行 / '2' 仅显示标题 /
  //   '3' 不显示标题与章节；
  // - 标题胶囊（readMenuTopBarTitleCapsule）显示书名 + 章名，点击进书籍详情；
  // - 合并按钮（readMenuTopBarMergeButtons）把右侧动作塞进一个 20 圆角胶囊；
  // - 图标容器三态由 titleBarIconStyle 独立控制（0 透明 / 1 圆底 / 2 描边）。
  Widget _buildTopBar(
    BuildContext context,
    ReaderMenuStyle style,
    ResolvedReaderMenuColors colors,
    Book? book,
    BookChapter? chapter,
    Color barColor,
    Animation<double> fade,
  ) {
    final sourceName = book?.originName ?? '';
    // [批1a] showReadTitleAddition：关闭后章节/书源信息块整体不渲染
    final showTitleAddition = ref.watch(
      readerAdvConfigProvider.select((v) => v?.showReadTitleAddition ?? true),
    );
    // [P2-9 / 批37b] 在线书判定（origin 为空与类型位本地书均按本地处理）
    final isOnline = book != null && !_isLocalBook(book);
    // [批37] 顶栏动作可配置：顺序/开关来自用户配置，按书型过滤，
    // 最多 6 个（含末尾固定的「更多」）。
    final actionConfig = ref.watch(readerTopBarActionsProvider);
    final traits = ReaderBookTraits(
      isLocal: book != null && !isOnline,
      isLocalTxt: book != null && _isLocalTxtBook(book),
    );
    final configuredActions = book == null
        ? <ReaderTopBarActionDef>[readerTopBarActionById[kReaderMoreActionsId]!]
        : buildReaderTopBarActions(actionConfig, traits: traits);
    // [批3b] 紧凑顶栏只保留「更多」；其余动作在「更多」菜单兜底可达，
    // 避免 320dp 下标题被 5/6 个动作压到 0（参考 titleBarCompact）。
    final topBarActions = style.titleBarCompact && book != null
        ? <ReaderTopBarActionDef>[readerTopBarActionById[kReaderMoreActionsId]!]
        : configuredActions;
    final visibleActionIds = {for (final def in topBarActions) def.id};
    // 「更多」菜单兜底：被移出顶栏的动作仍从这里可达。
    final hiddenActions = book == null
        ? const <ReaderTopBarActionDef>[]
        : hiddenReaderTopBarActions(
            actionConfig,
            traits: traits,
            visibleIds: visibleActionIds,
            excludeIds: _moreMenuOwnActionIds,
          );

    final mode = style.titleBarMode;
    final showCapsule =
        style.titleCapsule &&
        book != null &&
        mode != ReaderMenuTitleBarMode.hidden;
    // 参考版：mode 0=在应用栏显示书名，mode 1=书名另起一行，mode 2=仅显示
    // 标题（书名在行内、不显示章节行），mode 3=不显示。
    final showBookInRow =
        !showCapsule &&
        book != null &&
        (mode == ReaderMenuTitleBarMode.inTopBar || mode == '2');
    final showBookOwnLine =
        !showCapsule && book != null && mode == ReaderMenuTitleBarMode.ownLine;
    final showChapterRow =
        !showCapsule &&
        showTitleAddition &&
        (mode == ReaderMenuTitleBarMode.inTopBar ||
            mode == ReaderMenuTitleBarMode.ownLine) &&
        (chapter != null || (isOnline && sourceName.isNotEmpty));

    final actionNaturalWidth = style.mergeButtons
        ? topBarActions.length * 40.0
        : (topBarActions.isEmpty
              ? 0.0
              : 46.0 * (topBarActions.length - 1) + 48.0);

    Widget buildActions() {
      if (style.mergeButtons) {
        return _buildMergedTopBarActions(
          context,
          style: style,
          colors: colors,
          book: book,
          topBarActions: topBarActions,
          hiddenActions: hiddenActions,
        );
      }
      return SizedBox(
        width: actionNaturalWidth,
        height: 48,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < topBarActions.length; i++)
              Positioned(
                left: i * 46.0,
                top: 0,
                // [DEF-545-02] 中段动作按钮点击盒宽 46dp（与 46dp 步距相切
                // → 相邻节点框互不重叠，坐标与参考版 3.26.34 的
                // (162,24)-(208,64)/(208,24)-(254,64)/(254,24)-(300,64)
                // 逐像素一致）；末位「更多操作」仍为 48dp（300,24)-(348,64)。
                // 高统一 40dp（y24~64），视觉圆 40dp 位置不变。
                width: topBarActions[i].id == kReaderMoreActionsId ? 48 : 46,
                height: 40,
                child: topBarActions[i].id == kReaderMoreActionsId
                    ? Align(
                        alignment: Alignment.topLeft,
                        child: _buildMoreMenuButton(
                          context,
                          book: book,
                          hiddenActions: hiddenActions,
                          style: style,
                          colors: colors,
                          merged: false,
                        ),
                      )
                    : _buildTopBarActionButton(
                        context,
                        book: book,
                        def: topBarActions[i],
                        style: style,
                        colors: colors,
                        merged: false,
                      ),
              ),
          ],
        ),
      );
    }

    // 顶栏标题行：按钮点击盒 48×40，y 24~64（相对 SafeArea 内 top0~40），
    // 视觉圆形 40dp 在点击盒内下移 4dp（中心保持 y≈48dp，与参考版截图一致）。
    final titleRow = Padding(
      key: const ValueKey('reader-topbar-title-row'),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
            // [批3a P2-6] 动作区优先占位：自然宽度超出时整体
            // scaleDown，保证 320dp + 6 动作全部可见可点。
            final maxActions = (constraints.maxWidth - 48.0 - 16.0)
                .clamp(0.0, constraints.maxWidth)
                .toDouble();
            final actionWidth = actionNaturalWidth
                .clamp(0.0, maxActions)
                .toDouble();
            // [DEF-545-02] 点击框高 40dp（y24~64），本行行高仍由动作区
            // （48dp）撑开，故用等高容器贴顶对齐：返回按钮点击框保持
            // 48×40 且 y24~64，不被行内居中下移 4dp。
            // 等高容器必须放在 Tooltip 之外：Tooltip 自身带语义节点，
            // 若把它套在 48dp 容器里，无障碍节点框又会被撑成 48dp 高。
            final back = SizedBox(
              height: 48,
              child: Align(
                alignment: Alignment.topLeft,
                child: Tooltip(
                  message: AppStrings.back,
                  child: _TopBarHitFrame(
                    hitKey: const ValueKey('reader-topbar-back-hit'),
                    label: AppStrings.back,
                    onTap: widget.onBack,
                    visual: _topBarVisualCircle(
                      icon: Symbols.arrow_back,
                      label: AppStrings.back,
                      style: style,
                      colors: colors,
                      merged: false,
                    ),
                  ),
                ),
              ),
            );
            return Row(
              children: [
                back,
                if (showCapsule)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: _buildTitleCapsule(
                        context,
                        style: style,
                        colors: colors,
                        book: book,
                        chapter: chapter,
                      ),
                    ),
                  )
                else if (showBookInRow)
                  Expanded(
                    child: _buildBookNameInRow(
                      context,
                      book: book,
                      colors: colors,
                    ),
                  )
                else
                  const Spacer(),
                const SizedBox(width: 16),
                SizedBox(
                  width: actionWidth,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: buildActions(),
                  ),
                ),
              ],
            );
        },
      ),
    );
    // 参考版 3.26.34：书名行/章节标题与来源行点击盒高度均为 48dp。
    // 视觉行高保持原样（书名 32dp / 章节 24dp），在 Stack 中叠放并把各自
    // 点击盒垂直外扩到 48dp（中心与视觉行一致），面板高度不变。
    final contentHeight =
        48.0 +
        (showBookOwnLine ? 32.0 : 0.0) +
        (showChapterRow ? 24.0 : 0.0) +
        4.0;
    final chapterVisualTop = 48.0 + (showBookOwnLine ? 32.0 : 0.0);
    // 章节行 48dp 点击盒中心与 24dp 视觉行中心对齐：top = 视觉中心 - 24
    final chapterHitTop = chapterVisualTop + 12.0 - 24.0;
    // 点击层最大下沿（相对 SafeArea 内）：章节行可点到 y140（多出背景 8dp）
    var hitContentHeight = contentHeight;
    if (showBookOwnLine && 40.0 + 48.0 > hitContentHeight) {
      hitContentHeight = 40.0 + 48.0;
    }
    if (showChapterRow && chapterHitTop + 48.0 > hitContentHeight) {
      hitContentHeight = chapterHitTop + 48.0;
    }
    final topInset = MediaQuery.paddingOf(context).top;
    // 顶栏背景（视觉高度不变，仅到 contentHeight+状态栏）：独立于点击层，
    // 点击层放在其外层 Stack，章节行 y132~140 不会被背景 ClipRRect 裁掉。
    final topBarBackground = Material(
      key: const ValueKey('reader-topbar-surface'),
      color: barColor,
      child: SafeArea(
        bottom: false,
        child: SizedBox(height: contentHeight, width: double.infinity),
      ),
    );
    final titleSurface = _wrapMenuSurface(
      context,
      style: style,
      colors: colors,
      isTopBar: true,
      borderRadius: BorderRadius.zero,
      fade: fade,
      // [DEF-545-03] 顶栏背景不随进度条拖动变淡（只有底部面板变淡）
      dragging: false,
      child: topBarBackground,
    );
    final topBarContent = FadeTransition(
      opacity: fade,
      // 点击内容层外包一层透明 Material：书名行/胶囊等 InkWell 的水波纹
      // 需要就近的 Material 承载。背景 Material（reader-topbar-surface）
      // 与点击层是 Stack 的兄弟节点，InkWell 只能找到更外层的 Scaffold
      // Material，水波纹会被顶栏背景整个盖住（看不见）。
      child: Material(
        key: const ValueKey('reader-topbar-content-material'),
        type: MaterialType.transparency,
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: hitContentHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // titleBarMode '1'：书名另起一行（胶囊开启时隐藏）
                if (showBookOwnLine)
                  Positioned(
                    top: 40,
                    left: 0,
                    right: 0,
                    height: 48,
                    child: _buildBookNameOwnLine(
                      context,
                      book: book,
                      colors: colors,
                    ),
                  ),
                // 书名行与章节行在 y92~112 重叠（参考版同结构）：章节行在
                // Stack 中后于书名行绘制（更具体），重叠区域由章节行响应。
                if (showChapterRow)
                  Positioned(
                    top: chapterHitTop,
                    left: 0,
                    right: 0,
                    height: 48,
                    child: _buildChapterInfoRow(
                      context,
                      book: book,
                      chapter: chapter,
                      isOnline: isOnline,
                      sourceName: sourceName,
                      colors: colors,
                    ),
                  ),
                // 标题行/顶栏按钮最后绘制（最上层命中）；点击范围统一
                // y24~64，不再覆盖下方书名行的 y64~68。
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: titleRow,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final topBarStack = SizedBox(
      height: topInset + hitContentHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(top: 0, left: 0, right: 0, child: titleSurface),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topInset + hitContentHeight,
            child: topBarContent,
          ),
        ],
      ),
    );
    // 点击层比背景多出的高度：后续内容（浮动图标行）回退相同距离，
    // 保持视觉位置仍紧贴背景底边（132dp）。
    final extraHitHeight = hitContentHeight - contentHeight;
    // 参考版 FloatingIconRow：位置 0/1 位于顶栏标题区下方（左上/右上）；
    // 自动翻页速度页打开时不显示该行。
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        topBarStack,
        if (style.showTitleBarIcons &&
            !widget.autoReadPageOpen &&
            style.titleBarIconPosition <= 1)
          Transform.translate(
            offset: Offset(0, -extraHitHeight),
            child: _buildFloatingIconRow(
              context,
              style: style,
              colors: colors,
              autoPageActive: widget.autoPageActive,
              alignEnd: style.titleBarIconPosition == 1,
            ),
          ),
      ],
    );
  }

  /// 书名行内形态（titleBarMode 0/2）：书名在返回按钮右侧，点击进书籍详情
  Widget _buildBookNameInRow(
    BuildContext context, {
    required Book book,
    required ResolvedReaderMenuColors colors,
  }) {
    return InkWell(
      key: const ValueKey('reader-topbar-book-name'),
      onTap: () => _openBookInfo(context, book),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
        child: Text(
          book.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(color: colors.text),
        ),
      ),
    );
  }

  /// 书名独立行形态（titleBarMode 1，默认）：整行可点击进书籍详情
  ///
  /// 点击盒高度 48dp（参考版 3.26.34 书名行最小触控高度），文字垂直居中，
  /// 视觉中心与原先 32dp 行保持一致。
  Widget _buildBookNameOwnLine(
    BuildContext context, {
    required Book book,
    required ResolvedReaderMenuColors colors,
  }) {
    return InkWell(
      key: const ValueKey('reader-topbar-book-name-own-line'),
      onTap: () => _openBookInfo(context, book),
      child: SizedBox(
        width: double.infinity,
        height: 48,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              book.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: colors.text),
            ),
          ),
        ),
      ),
    );
  }

  /// 浮动图标行（参考版 FloatingIconRow）：48dp 点击盒 + 40dp 圆形底，
  /// 图标 20dp；选中态 secondaryContainer 底 + 1.5dp secondary 描边 +
  /// primary 图标。
  Widget _buildFloatingIconRow(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool autoPageActive,
    required bool alignEnd,
  }) {
    final actions = _buildMenuActions(context, colors, autoPageActive);
    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Row(
          key: const ValueKey('reader-floating-icon-row'),
          mainAxisAlignment: alignEnd
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: [
            for (final action in actions)
              _buildFloatingIconButton(context, action: action, colors: colors),
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingIconButton(
    BuildContext context, {
    required _ReaderMenuAction action,
    required ResolvedReaderMenuColors colors,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final active = action.active;
    return Semantics(
      container: true,
      button: true,
      selected: active,
      label: action.label,
      child: InkWell(
        key: ValueKey('reader-floating-action-${action.label}'),
        onTap: action.onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Container(
              key: ValueKey('reader-floating-action-surface-${action.label}'),
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active ? scheme.secondaryContainer : colors.container,
                border: active
                    ? Border.all(color: scheme.secondary, width: 1.5)
                    : null,
              ),
              child: Icon(
                action.icon,
                size: 20,
                color: active ? colors.accent : colors.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 主菜单五键动作定义（参考版底栏与浮动图标行默认共用同一组按钮 id；
  /// 参考版配置上二者分属 bottomBarButtons / titleBarButtons 两份列表，
  /// 我方暂无按钮配置页，两处共用默认五键）。
  List<_ReaderMenuAction> _buildMenuActions(
    BuildContext context,
    ResolvedReaderMenuColors colors,
    bool autoPageActive,
  ) {
    return [
      _ReaderMenuAction(
        icon: Symbols.search,
        label: AppStrings.searchContent,
        onTap: widget.onOpenContentSearch,
      ),
      _ReaderMenuAction(
        // 参考版自动翻页按钮图标固定 play_arrow，选中态只改底色/描边/颜色
        icon: Symbols.play_arrow,
        label: AppStrings.autoPageTurn,
        onTap: widget.onToggleAutoPage,
        active: autoPageActive,
      ),
      _ReaderMenuAction(
        icon: Symbols.format_list_bulleted,
        label: AppStrings.catalog,
        onTap: widget.onOpenCatalog,
      ),
      _ReaderMenuAction(
        icon: Symbols.record_voice_over,
        label: AppStrings.readAloud,
        onTap: widget.onReadAloud,
      ),
      _ReaderMenuAction(
        icon: Symbols.settings,
        label: AppStrings.settings,
        onTap: widget.onOpenSettings,
      ),
    ];
  }

  /// 打开当前章节链接（参考版 OpenChapterUrl：按 readUrlInBrowser 偏好
  /// 选择内置浏览器或系统浏览器）
  Future<void> _openChapterUrl(
    BuildContext context,
    BookChapter chapter,
  ) async {
    final url = chapter.url.trim();
    if (url.isEmpty) return;
    var useBrowser = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      useBrowser = prefs.getBool('readUrlInBrowser') ?? false;
    } catch (_) {
      // 偏好读取失败按内置浏览器处理
    }
    if (!context.mounted) return;
    if (useBrowser) {
      final uri = Uri.tryParse(url);
      final ok =
          uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted) {
        _showSnack(context, AppStrings.cannotOpenLink(url));
      }
      return;
    }
    if (!context.mounted) return;
    await Navigator.pushNamed(
      context,
      AppRoutes.browser,
      arguments: <String, String>{
        'url': url,
        'title': chapter.title.isNotEmpty
            ? chapter.title
            : AppStrings.chapterLink,
      },
    );
  }

  /// 长按章节标题切换「用浏览器打开章节链接」偏好（参考版
  /// ToggleReadUrlInBrowser）
  Future<void> _toggleReadUrlInBrowser(BuildContext context) async {
    var next = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = prefs.getBool('readUrlInBrowser') ?? false;
      next = !current;
      await prefs.setBool('readUrlInBrowser', next);
    } catch (_) {
      // 持久化失败仍按切换后的提示反馈
    }
    if (!context.mounted) return;
    _showSnack(
      context,
      next ? AppStrings.openByBrowser : AppStrings.openByWebview,
    );
  }

  /// 书源操作菜单（参考版点击来源名称：登录/章节购买/编辑书源/禁用书源）
  Future<void> _showSourceMenu(BuildContext context, Book book) async {
    final api = ref.read(bookApiProvider);
    final sourceUrl = book.origin;
    BookSource? source;
    try {
      final sources = await api.getBookSources();
      for (final s in sources) {
        if (s.bookSourceUrl == sourceUrl) {
          source = s;
          break;
        }
      }
    } catch (_) {
      // 书源列表不可用时降级：登录项隐藏，其余入口保留
    }
    if (!context.mounted) return;
    final loginUrl = source?.loginUrl ?? '';
    final hasLogin =
        source != null &&
        (loginUrl.trim().isNotEmpty || _hasLoginForm(source.loginUi));
    final chapter = ref.read(readerNotifierProvider).currentChapter;
    final canPay =
        hasLogin && (chapter?.isVip ?? false) && !(chapter?.isPay ?? false);
    final sourceName = (source?.bookSourceName ?? book.originName).trim();
    final screenWidth = MediaQuery.of(context).size.width;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(screenWidth - 200, 96, 8, 0),
      items: [
        if (hasLogin)
          PopupMenuItem(value: 'login', child: Text(AppStrings.loginSource)),
        if (canPay)
          PopupMenuItem(
            value: 'chapterPay',
            child: Text(AppStrings.chapterPurchase),
          ),
        PopupMenuItem(value: 'editSource', child: Text(AppStrings.editSource)),
        PopupMenuItem(
          value: 'disableSource',
          child: Text(AppStrings.disableSource),
        ),
      ],
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case 'login':
        final loginSource = source;
        if (loginSource != null) {
          await showSourceLogin(context, ref, loginSource);
        }
      case 'chapterPay':
        await _chapterPay(context, book);
      case 'editSource':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => SourceEditScreen(sourceUrl: sourceUrl),
          ),
        );
      case 'disableSource':
        try {
          await api.disableBookSource(sourceUrl);
          if (context.mounted) {
            _showSnack(context, AppStrings.sourceDisabled(sourceName));
          }
        } catch (e) {
          if (context.mounted) {
            _showSnack(
              context,
              AppStrings.disableSourceFailed(errorMessage(e)),
            );
          }
        }
    }
  }

  Future<void> _chapterPay(BuildContext context, Book book) async {
    final api = ref.read(bookApiProvider);
    final chapterIndex = ref.read(readerNotifierProvider).currentChapterIndex;
    _showSnack(context, AppStrings.chapterPurchaseInProgress);
    try {
      final result = await api.chapterPayAction(
        bookUrl: book.bookUrl,
        chapterIndex: chapterIndex,
      );
      if (!context.mounted) return;
      switch (result.kind) {
        case 'url':
          await Navigator.of(context).pushNamed(
            AppRoutes.browser,
            arguments: <String, String>{
              'url': result.value,
              'title': AppStrings.chapterPurchase,
            },
          );
        case 'success':
          try {
            await ref
                .read(readerNotifierProvider.notifier)
                .reloadChapterContent();
          } catch (e) {
            debugPrint('购买成功后重载章节失败: $e');
          }
          if (context.mounted) _showSnack(context, AppStrings.purchaseSuccess);
        default:
          _showSnack(context, AppStrings.noPurchaseNeeded);
      }
    } catch (e) {
      if (context.mounted) {
        _showSnack(context, AppStrings.chapterPurchaseFailed(errorMessage(e)));
      }
    }
  }

  static bool _hasLoginForm(String? loginUi) {
    final form = (loginUi ?? '').trim();
    if (form.isEmpty) return false;
    return form.replaceAll(RegExp(r'\s+'), '') != '[]';
  }

  void _showSnack(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// 书名/胶囊点击进入书籍详情（沿用现有 BookInfo 路由参数约定：Book）
  void _openBookInfo(BuildContext context, Book book) {
    Navigator.pushNamed(context, AppRoutes.bookInfo, arguments: book);
  }

  /// 顶栏标题胶囊：书名 labelMedium + 章名 labelSmall@0.7（圆角 50/高 40）
  Widget _buildTitleCapsule(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required Book book,
    BookChapter? chapter,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final chapterTitle = chapter?.title ?? '';
    return InkWell(
      key: const ValueKey('reader-topbar-title-capsule'),
      onTap: () => _openBookInfo(context, book),
      borderRadius: BorderRadius.circular(50),
      child: Container(
        // [批3a P2-10] 胶囊随字体缩放增高（两行文本仍各 maxLines 1）
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(50),
          color: style.titleIconStyle == ReaderMenuIconStyle.tonal
              ? colors.container
              : Colors.transparent,
          border: style.titleIconStyle == ReaderMenuIconStyle.outlined
              ? Border.all(
                  color: colors.onSurfaceVariant.withValues(alpha: 0.45),
                )
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              book.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelMedium?.copyWith(
                color: colors.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (chapterTitle.isNotEmpty)
              Text(
                chapterTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.labelSmall?.copyWith(
                  color: colors.text.withValues(alpha: 0.7),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 章节信息行（参考版「章名 + 书源」行）：章节标题 labelSmallEmphasized
  /// 单行省略；在线书章节标题可点开链接、长按切换浏览器偏好；右侧书源名
  /// 点击弹源操作菜单。本地书无点击行为。
  Widget _buildChapterInfoRow(
    BuildContext context, {
    required Book? book,
    required BookChapter? chapter,
    required bool isOnline,
    required String sourceName,
    required ResolvedReaderMenuColors colors,
  }) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
      fontWeight: FontWeight.w500,
      color: colors.text,
    );
    final titleText = Text(
      chapter?.title ?? '',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    final chapterWidget = isOnline && chapter != null && chapter.url.isNotEmpty
        ? GestureDetector(
            key: const ValueKey('reader-topbar-chapter-title'),
            behavior: HitTestBehavior.opaque,
            onTap: () => unawaited(_openChapterUrl(context, chapter)),
            onLongPress: () => unawaited(_toggleReadUrlInBrowser(context)),
            child: SizedBox(
              width: double.infinity,
              height: 48,
              child: Align(
                alignment: Alignment.centerLeft,
                child: titleText,
              ),
            ),
          )
        : titleText;
    return SizedBox(
      key: const ValueKey('reader-topbar-chapter-row'),
      height: 48,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(child: chapterWidget),
            if (isOnline && sourceName.isNotEmpty && book != null) ...[
              const SizedBox(width: 8),
              GestureDetector(
                key: const ValueKey('reader-topbar-source-name'),
                behavior: HitTestBehavior.opaque,
                onTap: () => unawaited(_showSourceMenu(context, book)),
                child: SizedBox(
                  height: 48,
                  child: Align(
                    alignment: Alignment.center,
                    widthFactor: 1,
                    child: Text(
                      sourceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 合并态顶栏动作：单个 20 圆角胶囊容器，按钮间无 6dp 间距
  Widget _buildMergedTopBarActions(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required Book? book,
    required List<ReaderTopBarActionDef> topBarActions,
    required List<ReaderTopBarActionDef> hiddenActions,
  }) {
    return Container(
      key: const ValueKey('reader-topbar-merged-actions'),
      height: 40,
      decoration: BoxDecoration(
        // [批3a P2-5] 仅 tonal 档使用容器底色，其余透明；
        // [批3b] 液态玻璃按钮开启时改用半透明容器 + 白色高光描边
        color: style.topBarLiquidGlassButtons
            ? colors.container.withValues(alpha: 0.55)
            : style.titleIconStyle == ReaderMenuIconStyle.tonal
            ? colors.container
            : Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        border: style.topBarLiquidGlassButtons
            ? Border.all(color: Colors.white.withValues(alpha: 0.18))
            : style.titleIconStyle == ReaderMenuIconStyle.outlined
            ? Border.all(color: colors.onSurfaceVariant.withValues(alpha: 0.45))
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final def in topBarActions)
            if (def.id == kReaderMoreActionsId)
              _buildMoreMenuButton(
                context,
                book: book,
                hiddenActions: hiddenActions,
                style: style,
                colors: colors,
                merged: true,
              )
            else
              _buildTopBarActionButton(
                context,
                book: book,
                def: def,
                style: style,
                colors: colors,
                merged: true,
              ),
        ],
      ),
    );
  }

  /// 「更多」溢出按钮（独立 40dp 圆形或合并胶囊内的纯图标）
  Widget _buildMoreMenuButton(
    BuildContext context, {
    required Book? book,
    required List<ReaderTopBarActionDef> hiddenActions,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool merged,
  }) {
    // 本方法在 build 期间调用，watch 合法；菜单 itemBuilder 是延迟回调，
    // 故在进入 PopupMenuButton 前取定勾选态。
    final globalReplaceDefault =
        ref.watch(replaceEnableDefaultProvider).value ?? true;
    final replaceEnabled = effectiveReplaceRuleEnabled(
      book,
      globalReplaceDefault,
    );
    final reSegmentEnabled = book?.readConfig?.reSegment ?? false;
    return PopupMenuButton<String>(
      key: const ValueKey('reader-topbar-more-actions'),
      tooltip: AppStrings.moreOptions,
      position: PopupMenuPosition.under,
      padding: EdgeInsets.zero,
      onSelected: (value) {
        if (value.startsWith(_moreActionValuePrefix)) {
          unawaited(
            _performTopBarAction(
              context,
              book,
              value.substring(_moreActionValuePrefix.length),
            ),
          );
          return;
        }
        switch (value) {
          case 'addBookmark':
            widget.onAddBookmark();
          case 'highlightRule':
            Navigator.pushNamed(context, AppRoutes.highlightRules);
          case 'enableReplace':
            // [批7a P1-B] 书级替换开关：helper 已含生效值取反 + 配置写回 +
            // 正文重载；PopupMenu 已在 onSelected 前关闭，ref/context 仍有效。
            unawaited(toggleReaderReplaceRule(context, ref));
          case 'reSegment':
            // 重新分段开关：updateReaderBookConfig 落库后重载当前章正文
            if (book != null) {
              final next = !(book.readConfig?.reSegment ?? false);
              unawaited(
                updateReaderBookConfig(
                  context,
                  ref,
                  (c) => c.copyWith(reSegment: next),
                ),
              );
            }
          case 'manageReplace':
            widget.onOpenReplaceRules();
          case 'textProcessing':
            unawaited(TextProcessingSheet.show(context, ref));
          case 'effectiveReplaces':
            unawaited(EffectiveReplacesSheet.show(context, ref));
          case 'settings':
            widget.onOpenSettings();
          case 'toc':
            widget.onOpenCatalog();
          case 'reverseTocDisplay':
            // [批31] 目录显示反转（对齐原版 ReadConfig.reverseTocDisplay）：
            // 仅展示层反序，数据顺序/章节身份不变，无需重载正文
            if (book != null) {
              unawaited(_toggleReverseTocDisplay(book));
            }
        }
      },
      child: merged
          ? _topBarIconVisual(
              icon: Symbols.more_vert,
              label: AppStrings.moreOptions,
              style: style,
              colors: colors,
              merged: true,
            )
          : SizedBox(
              // 点击范围统一 48×40（y24~64，与其它顶栏按钮一致）；视觉圆
              // 40dp 在盒内下移 4dp 绘制，探出的下沿 4dp 由 Stack 溢出绘制，
              // 但不再属于命中区（那 4dp 归下方书名行）
              width: 48,
              height: 40,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 4,
                    top: 4,
                    width: 40,
                    height: 40,
                    child: _topBarVisualCircle(
                      icon: Symbols.more_vert,
                      label: AppStrings.moreOptions,
                      style: style,
                      colors: colors,
                      merged: false,
                    ),
                  ),
                ],
              ),
            ),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'addBookmark',
          child: Text(AppStrings.addBookmark),
        ),
        PopupMenuItem(
          value: 'highlightRule',
          child: Text(AppStrings.highlightRulesMenu),
        ),
        CheckedPopupMenuItem(
          value: 'enableReplace',
          checked: replaceEnabled,
          child: Text(AppStrings.useReplaceRules),
        ),
        CheckedPopupMenuItem(
          value: 'reSegment',
          checked: reSegmentEnabled,
          child: Text(AppStrings.reSegment),
        ),
        PopupMenuItem(
          value: 'manageReplace',
          child: Text(AppStrings.manageReplaceRules),
        ),
        PopupMenuItem(
          value: 'textProcessing',
          child: Text(AppStrings.textProcessing),
        ),
        PopupMenuItem(
          value: 'effectiveReplaces',
          child: Text(AppStrings.effectiveReplaceRules),
        ),
        PopupMenuItem(value: 'toc', child: Text(AppStrings.viewCatalog)),
        CheckedPopupMenuItem(
          value: 'reverseTocDisplay',
          checked: book?.readConfig?.reverseTocDisplay ?? false,
          child: Text(AppStrings.reverseTocDisplay),
        ),
        PopupMenuItem(
          value: 'settings',
          child: Text(AppStrings.interfaceSettings),
        ),
        // [批37] 顶栏未显示的动作兜底（换源/刷新/缓存/编码等）
        if (hiddenActions.isNotEmpty) ...[
          const PopupMenuDivider(),
          for (final def in hiddenActions)
            PopupMenuItem(
              value: '$_moreActionValuePrefix${def.id}',
              child: Text(def.label),
            ),
        ],
      ],
    );
  }

  /// 顶栏按钮的纯视觉（不含点击层）：供 PopupMenuButton / 普通按钮复用
  Widget _topBarIconVisual({
    required IconData icon,
    required String label,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool merged,
  }) {
    Color? containerColor;
    Border? border;
    if (!merged) {
      switch (style.titleIconStyle) {
        case ReaderMenuIconStyle.tonal:
          containerColor = colors.container;
        case ReaderMenuIconStyle.outlined:
          containerColor = Colors.transparent;
          border = Border.all(
            color: colors.onSurfaceVariant.withValues(alpha: 0.45),
          );
        default:
          containerColor = Colors.transparent;
      }
    }
    if (!merged && style.topBarLiquidGlassButtons) {
      containerColor = colors.container.withValues(alpha: 0.55);
      border = Border.all(color: Colors.white.withValues(alpha: 0.18));
    }
    return Semantics(
      button: true,
      label: label,
      child: Container(
        key: ValueKey('reader-topbar-icon-surface-$label'),
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: containerColor,
          border: border,
        ),
        child: Icon(icon, size: 20, color: colors.onSurfaceVariant),
      ),
    );
  }

  // ── 分区：五键图标网格（参考 ReadBookMenuBarBottom.kt:200-290）──
  //
  // 键集为参考默认五键：全文搜索/自动翻页/目录/朗读/设置（参考
  // DEFAULT_ENABLED_BUTTON_IDS）。布局：每行 itemsPerRow（2..8）、共
  // rowCount（1..2）行、溢出用 PageView；行距 12dp、每行 SpaceBetween、
  // 48dp 点击盒内 40dp 圆形按钮、图标 20dp；showIconText 时图标下 2dp
  // + labelSmall（maxLines 1）。
  Widget _buildActionRow(
    BuildContext context, {
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
    required bool autoPageActive,
  }) {
    final items = _buildMenuActions(context, colors, autoPageActive);
    final pageSize = style.pageSize;
    final pageCount = (items.length + pageSize - 1) ~/ pageSize;
    // [批3a P1-3] 图标文字高度按系统字体缩放伸展，避免大字体纵向溢出
    final itemHeight = style.showIconText
        ? 42.0 + MediaQuery.textScalerOf(context).scale(16)
        : 48.0;
    final gridHeight =
        style.rowCount * itemHeight + (style.rowCount - 1) * 12.0;

    Widget pageBuilder(int page) {
      final pageItems = items.skip(page * pageSize).take(pageSize).toList();
      final rows = <Widget>[];
      for (
        var start = 0;
        start < pageItems.length;
        start += style.itemsPerRow
      ) {
        final rowItems = pageItems
            .skip(start)
            .take(style.itemsPerRow)
            .toList(growable: false);
        if (rows.isNotEmpty) rows.add(const SizedBox(height: 12));
        rows.add(
          _buildBottomActionRow(
            context,
            rowItems: rowItems,
            itemHeight: itemHeight,
            style: style,
            colors: colors,
          ),
        );
      }
      return Column(mainAxisSize: MainAxisSize.min, children: rows);
    }

    return Padding(
      key: const ValueKey('reader-bottom-action-row'),
      // 参考版底栏 Column 水平 16dp + 按钮 40dp；此处用 12dp + 48dp
      // 点击盒，视觉圆位置一致（x16..56/88..128/...）且命中区 48dp。
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: gridHeight,
        child: pageCount > 1
            ? _BottomActionPager(pageCount: pageCount, pageBuilder: pageBuilder)
            : pageBuilder(0),
      ),
    );
  }

  /// 单行图标：常规宽度按 SpaceBetween 铺满；窄屏 + 每行 8 个时整体
  /// 等比缩放兜底，避免 RenderFlex 横向溢出。
  Widget _buildBottomActionRow(
    BuildContext context, {
    required List<_ReaderMenuAction> rowItems,
    required double itemHeight,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
  }) {
    final children = [
      for (final item in rowItems)
        _buildBottomActionItem(
          context,
          action: item,
          style: style,
          colors: colors,
        ),
    ];
    return SizedBox(
      height: itemHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final naturalWidth = rowItems.length * 48.0;
          if (naturalWidth <= constraints.maxWidth) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: children,
            );
          }
          return Align(
            alignment: Alignment.center,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: naturalWidth,
                height: itemHeight,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: children,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 底栏单个图标按钮（48dp 点击盒 + 40dp 圆形表面 + 图标 20dp，
  /// 选中态 secondaryContainer 底 + 1.5dp secondary 描边 + primary 图标）
  Widget _buildBottomActionItem(
    BuildContext context, {
    required _ReaderMenuAction action,
    required ReaderMenuStyle style,
    required ResolvedReaderMenuColors colors,
  }) {
    final scheme = Theme.of(context).colorScheme;
    Color? containerColor;
    Border? border;
    if (action.active) {
      containerColor = scheme.secondaryContainer;
      border = Border.all(color: scheme.secondary, width: 1.5);
    } else if (style.bottomBarLiquidGlassButtons) {
      // [批3b] 液态玻璃按钮近似：半透明容器 + 1dp 白色高光描边
      containerColor = colors.container.withValues(alpha: 0.55);
      border = Border.all(color: Colors.white.withValues(alpha: 0.18));
    } else {
      switch (style.iconStyle) {
        case ReaderMenuIconStyle.tonal:
          containerColor = colors.container;
        case ReaderMenuIconStyle.outlined:
          containerColor = Colors.transparent;
          border = Border.all(
            color: colors.onSurfaceVariant.withValues(alpha: 0.45),
          );
        default:
          containerColor = Colors.transparent;
      }
    }
    final tint = action.active ? colors.accent : colors.onSurfaceVariant;
    // 与 _buildActionRow 的 itemHeight 同一度量：文字行高 = 16 * textScale。
    final labelHeight = MediaQuery.textScalerOf(context).scale(16);
    return Tooltip(
      key: ValueKey('reader-menu-action-${action.label}'),
      message: action.label,
      child: Semantics(
        button: true,
        container: true,
        label: action.label,
        selected: action.active,
        child: InkWell(
          onTap: action.onTap,
          borderRadius: BorderRadius.circular(24),
          child: SizedBox(
            width: 48,
            child: style.showIconText
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        key: ValueKey(
                          'reader-menu-action-surface-${action.label}',
                        ),
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: containerColor,
                          border: border,
                        ),
                        child: Icon(action.icon, size: 20, color: tint),
                      ),
                      const SizedBox(height: 2),
                      // [批3a P2-4] 文字不锁 40dp 定宽：OverflowBox 居中自然
                      // 绘制，避免「全文搜索」等标签被 ellipsis 截断
                      SizedBox(
                        height: labelHeight,
                        child: OverflowBox(
                          alignment: Alignment.topCenter,
                          minWidth: 0,
                          maxWidth: double.infinity,
                          minHeight: labelHeight,
                          maxHeight: labelHeight,
                          child: Text(
                            action.label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            textAlign: TextAlign.center,
                            style: Theme.of(
                              context,
                            ).textTheme.labelSmall?.copyWith(color: colors.text),
                          ),
                        ),
                      ),
                    ],
                  )
                // 仅图标形态：48×48 点击盒内居中 40dp 视觉圆
                : SizedBox(
                    height: 48,
                    child: Center(
                      child: Container(
                        key: ValueKey(
                          'reader-menu-action-surface-${action.label}',
                        ),
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: containerColor,
                          border: border,
                        ),
                        child: Icon(action.icon, size: 20, color: tint),
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  // ── 分区：进度滑条行（page=调章内页 / chapter=调章节）──
  //
  // 参考版 ReadBookMenuBarBottom.kt:155-207：
  // 上一章按钮 + 进度滑条 + 下一章按钮，行内 padding(vertical4/horizontal12)；
  // 页模式拖动实时跳页，章节模式拖动只预览、松手才跳章；拖动期间通过
  // _progressDragging 降低顶栏/底栏背景表面不透明度（图标/文字不变淡），
  // 拖动状态保存在本行 State；无「位置/百分比」文字行。
  Widget _buildProgressRow(
    BuildContext context,
    ReaderNotifier notifier,
    ReaderState state,
    ResolvedReaderMenuColors colors,
  ) {
    return _ReaderMenuProgressRow(
      colors: colors,
      progressBehavior: widget.progressBehavior,
      onSeekPage: widget.onSeekPage,
      notifier: notifier,
      state: state,
      visible: widget.visible,
      dragging: _progressDragging,
      onHaptic: _maybeSliderHaptic,
    );
  }

  // ===== [批1b-1] 亮度竖条（模式='2'，贴左/右缘） =====

  /// 亮度竖条：圆角 40 胶囊（对齐参考版 RoundedCornerShape(40.dp)）+
  /// 竖向亮度滑条 + 自动亮度切换钮；贴 [widget.brightnessVwPos] 指定侧
  /// 屏幕边缘垂直居中（左右 8dp 边距，对齐参考版 padding start/end 8dp）。
  ///
  /// 亮度值与底栏横条同源（SystemBrightness 系统亮度服务），旋转 -90°
  /// 承载竖向滑动（RotatedBox 不参与父级水平手势竞争，仅胶囊自身区域
  /// 接收拖动，不影响正文翻页手势——菜单展开时正文点击/滑动本已由
  /// 面板层截停）。
  Widget _buildVerticalBrightnessBar(
    BuildContext context,
    Color? foreground,
    Color accent,
  ) {
    final cs = Theme.of(context).colorScheme;
    final isLeft = widget.brightnessVwPos == '0';
    return Positioned(
      top: 0,
      bottom: 0,
      left: isLeft ? 8 : null,
      right: isLeft ? null : 8,
      child: Center(
        child: _VerticalBrightnessBar(
          foreground: foreground,
          fallbackColor: cs.surface,
          accentColor: accent,
        ),
      ),
    );
  }
}

/// 顶栏按钮点击框：点击区 48×40（y24~64），视觉圆 40×40 下移 4dp 绘制。
///
/// 参考版顶栏按钮点击区统一为 y24~64（高 40dp），图标视觉中心 y≈48dp；
/// 视觉圆下沿虽然探到 y68，但点击范围不再额外补 y64~68 的命中条——该 4dp
/// 属于下方书名行（y64~112），点它应按书名行处理，避免两行抢同一段点击。
///
/// [DEF-545-02] 外层容器尺寸即无障碍/点击节点框尺寸：此前外层留了一个
/// 48×48 的 SizedBox，节点框因此被撑成 48×48（y24~72），与要求及参考版
/// 的 48×40（y24~64）不符。现在外层容器高恒为 40dp（与「更多操作」按钮
/// 同构），视觉圆探出的 4dp 由 Stack 溢出绘制、不参与命中与节点框。
class _TopBarHitFrame extends StatelessWidget {
  final Key? hitKey;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget visual;

  const _TopBarHitFrame({
    this.hitKey,
    required this.label,
    required this.onTap,
    this.onLongPress,
    required this.visual,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      // 宽 48dp（独立按钮）；中段动作由外层 Positioned 以 46dp 紧约束收窄
      width: 48,
      height: 40,
      child: Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          key: hitKey,
          behavior: HitTestBehavior.opaque,
          onLongPress: onLongPress,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onTap,
              customBorder: const StadiumBorder(),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 40dp 视觉圆：点击框内左/上各 4dp（中心 y≈48dp，与参考版
                  // 一致）；下沿探出点击框 4dp，由 Stack 溢出绘制
                  Positioned(
                    left: 4,
                    top: 4,
                    width: 40,
                    height: 40,
                    child: visual,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 进度滑条行（上一章按钮 + 进度滑条 + 下一章按钮）
///
/// 拖动状态只保存在本组件 State 内（并用 [dragging] 通知父级调整背景
/// 表面透明度），拖动时只重建本行，避免整个菜单面板每帧重建。
/// 页模式拖动实时跳页；章节模式拖动只预览、松手才跳章，且滑条保持目标
/// 位置直到当前章节切换完成（对齐参考版 ReadBookMenuBarBottom）。
class _ReaderMenuProgressRow extends StatefulWidget {
  final ResolvedReaderMenuColors colors;
  final String progressBehavior;
  final ValueChanged<int>? onSeekPage;
  final ReaderNotifier notifier;
  final ReaderState state;
  final bool visible;
  final ValueNotifier<bool> dragging;
  final void Function({double? value, bool force}) onHaptic;

  const _ReaderMenuProgressRow({
    required this.colors,
    required this.progressBehavior,
    required this.onSeekPage,
    required this.notifier,
    required this.state,
    required this.visible,
    required this.dragging,
    required this.onHaptic,
  });

  @override
  State<_ReaderMenuProgressRow> createState() => _ReaderMenuProgressRowState();
}

class _ReaderMenuProgressRowState extends State<_ReaderMenuProgressRow> {
  bool _dragging = false;

  /// 本次手势是否已由 onChangeStart 开启：拖动被结束（菜单隐藏 / 显示模式
  /// 切换）后置 false，用于忽略同一手势后续派发的 onChanged
  bool _gestureActive = false;

  /// 拖动中的本地滑条值（章节模式下拖动不立即跳章，仅本地预览）
  double? _dragValue;

  /// 页模式拖动预览目标页（避免同一整数页重复触发 goToPage）
  int? _previewIndex;

  /// 松手后的目标位置：保持滑条显示在目标处，直到阅读状态追上目标
  int? _pendingTarget;

  /// [_pendingTarget] 是页码（true）还是章节序号（false）
  bool _pendingTargetIsPage = false;

  /// 松手瞬间的当前位置（页码或章节序号）：用于区分「状态追上目标」与
  /// 「当前已切到目标以外的地方（记住的目标失效）」
  int? _pendingBaseline;

  /// 上一次构建时的显示模式（按页 / 按章）：用于检测拖动过程中的模式变化
  bool? _lastPageMode;

  bool _pageModeFor(ReaderState state) =>
      widget.progressBehavior == 'page' &&
      widget.onSeekPage != null &&
      widget.notifier.paginator.pageCountForChapter(state.currentChapterIndex) >
          1;

  /// 清除已失效/已追上的临时目标
  ///
  /// - 模式切换（按章 ↔ 按页）时目标语义不同，直接清除；
  /// - 当前页码/章节追上目标后清除；
  /// - 当前已离开松手时的位置且不是目标（用户自己翻了页/切了章）时
  ///   记住的目标同样失效，清除后回到真实位置，滑条不滞留在旧目标上。
  void _syncPending(bool pageMode, ReaderState state) {
    if (_pendingTarget == null) return;
    if (_pendingTargetIsPage != pageMode) {
      _pendingTarget = null;
      _pendingTargetIsPage = false;
      _pendingBaseline = null;
      return;
    }
    final current = pageMode
        ? state.currentChapterPos
        : state.currentChapterIndex;
    final baseline = _pendingBaseline;
    if (current == _pendingTarget ||
        (baseline != null && current != baseline)) {
      _pendingTarget = null;
      _pendingTargetIsPage = false;
      _pendingBaseline = null;
    }
  }

  /// 复位拖动状态（菜单由显示变为隐藏 / 手势取消时调用）
  void _resetDrag() {
    _dragging = false;
    _gestureActive = false;
    _dragValue = null;
    _previewIndex = null;
    _pendingTarget = null;
    _pendingTargetIsPage = false;
    _pendingBaseline = null;
    if (widget.dragging.value) widget.dragging.value = false;
  }

  /// 结束本次拖动但不提交跳转（拖动过程中显示模式切换时调用）
  ///
  /// 拖动目标的语义已随模式变化（页码 ↔ 章节序号），继续同一手势会把旧
  /// 语义的数值当新语义提交，故就地结束；本方法在构建阶段被调用，不能
  /// 直接通知祖先重建，背景变淡的复位延到帧后。
  void _endDragOnModeChange() {
    _dragging = false;
    _gestureActive = false;
    _dragValue = null;
    _previewIndex = null;
    _pendingTarget = null;
    _pendingTargetIsPage = false;
    _pendingBaseline = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.dragging.value) widget.dragging.value = false;
    });
  }

  @override
  void didUpdateWidget(covariant _ReaderMenuProgressRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible && !widget.visible) {
      _resetDrag();
    }
    final pageMode = _pageModeFor(widget.state);
    // 拖动过程中显示模式变化（按页 ↔ 按章，含页数加载完成导致的模式回退）：
    // 结束本次拖动，不提交跳转
    if (_dragging && _lastPageMode != null && _lastPageMode != pageMode) {
      _endDragOnModeChange();
    }
    if (_pendingTarget != null) {
      _syncPending(pageMode, widget.state);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final pageMode = _pageModeFor(state);
    _lastPageMode = pageMode;
    final chapterPageCount = widget.notifier.paginator.pageCountForChapter(
      state.currentChapterIndex,
    );
    final seekMax = pageMode
        ? (chapterPageCount - 1).clamp(0, 1 << 30)
        : (state.chapters.length - 1).clamp(0, 1 << 30);
    final seekProgress = pageMode
        ? (chapterPageCount > 0
              ? state.currentChapterPos.clamp(0, seekMax)
              : 0)
        : state.currentChapterIndex.clamp(0, seekMax);
    // 状态已追上松手目标或模式切换：清除临时保持值
    _syncPending(pageMode, state);
    final sliderMax = seekMax > 0 ? seekMax.toDouble() : 1.0;
    final double value;
    if (_dragging || _dragValue != null) {
      value = _dragValue ?? seekProgress.toDouble();
    } else if (_pendingTarget != null) {
      value = _pendingTarget!.toDouble();
    } else {
      value = seekProgress.toDouble();
    }
    final clampedValue = value.clamp(0.0, sliderMax).toDouble();
    final currentForText = clampedValue.round().clamp(0, seekMax);
    final semanticValue = pageMode
        ? AppStrings.progressA11yPage(currentForText + 1, seekMax + 1)
        : AppStrings.progressA11yChapter(currentForText + 1, seekMax + 1);
    final enabled = seekMax > 0;

    void handleStart(double v) {
      if (!widget.visible) return;
      setState(() {
        _dragging = true;
        _gestureActive = true;
        _dragValue = v;
        _previewIndex = seekProgress;
        _pendingTarget = null;
        _pendingTargetIsPage = false;
        _pendingBaseline = null;
      });
      widget.dragging.value = true;
      widget.onHaptic(value: v, force: true);
    }

    void handleChanged(double v) {
      // 本次手势已被结束（菜单隐藏 / 显示模式切换）时忽略后续变化回调
      if (!widget.visible || !_gestureActive) return;
      final clamped = v.clamp(0.0, sliderMax).toDouble();
      setState(() {
        _dragging = true;
        _dragValue = clamped;
      });
      widget.onHaptic(value: clamped);
      if (pageMode) {
        final target = clamped.round().clamp(0, seekMax);
        if (target != _previewIndex) {
          _previewIndex = target;
          widget.onSeekPage!(target);
        }
      }
    }

    void handleEnd(double v) {
      // 菜单已隐藏、手势已被结束或拖动状态已被复位：不提交，避免隐藏后
      // 仍跳章，或把已失效的拖动语义提交出去
      if (!_dragging || !widget.visible || !_gestureActive) {
        _gestureActive = false;
        if (widget.dragging.value) widget.dragging.value = false;
        return;
      }
      final target = v.round().clamp(0, seekMax);
      final baseline = pageMode
          ? state.currentChapterPos
          : state.currentChapterIndex;
      // 章节模式在当前章节松手：不重新加载本章、不回到章首，只清理临时状态
      if (!pageMode && target == state.currentChapterIndex) {
        setState(() {
          _dragging = false;
          _gestureActive = false;
          _dragValue = null;
          _previewIndex = null;
          _pendingTarget = null;
          _pendingTargetIsPage = false;
          _pendingBaseline = null;
        });
        widget.dragging.value = false;
        return;
      }
      setState(() {
        _dragging = false;
        _gestureActive = false;
        _dragValue = null;
        _previewIndex = null;
        // 保持滑条停在目标位置，等当前章节/页追上后再清除（参考版行为）；
        // 同时记录目标类型与松手时的位置：模式切换、追上目标、或当前
        // 位置被换成目标以外的页码/章节时，_syncPending 会清除它。
        _pendingTarget = target;
        _pendingTargetIsPage = pageMode;
        _pendingBaseline = baseline;
      });
      widget.dragging.value = false;
      if (pageMode) {
        widget.onSeekPage!(target);
      } else {
        // 参考版 SeekToChapter 不关闭菜单；goToChapter 传 hideControls=false
        unawaited(widget.notifier.goToChapter(target, hideControls: false));
      }
    }

    void handleCancel() {
      setState(_resetDrag);
    }

    final prevButton = _MenuIconButton(
      key: const ValueKey('reader-progress-prev-chapter'),
      icon: Symbols.arrow_back,
      label: AppStrings.previousChapter,
      colors: widget.colors,
      // 菜单按钮对齐参考版 moveToPrevChapter(toLast=false)：跳到上一章开头
      onTap: () => unawaited(widget.notifier.prevChapter(toLast: false)),
    );
    final nextButton = _MenuIconButton(
      key: const ValueKey('reader-progress-next-chapter'),
      icon: Symbols.arrow_forward,
      label: AppStrings.nextChapter,
      colors: widget.colors,
      onTap: () => unawaited(widget.notifier.nextChapter()),
    );

    final sliderColors = _menuSliderColors(widget.colors);
    return Padding(
      key: const ValueKey('reader-progress-row'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          prevButton,
          const SizedBox(width: 12),
          Expanded(
            child: ReaderMenuSlider(
              key: const ValueKey('reader-progress-slider'),
              value: clampedValue,
              min: 0,
              max: sliderMax,
              divisions: seekMax > 0 ? seekMax : null,
              enabled: enabled,
              semanticLabel: AppStrings.readProgressLabel,
              semanticValue: semanticValue,
              trackInset: 12,
              activeTrackColor: sliderColors.activeTrack,
              inactiveTrackColor: sliderColors.inactiveTrack,
              activeTickColor: sliderColors.activeTick,
              inactiveTickColor: sliderColors.inactiveTick,
              thumbColor: sliderColors.thumb,
              onChangeStart: handleStart,
              onChanged: handleChanged,
              onChangeEnd: handleEnd,
              onChangeCancel: handleCancel,
            ),
          ),
          const SizedBox(width: 12),
          nextButton,
        ],
      ),
    );
  }
}

/// 阅读菜单内滑条的菜单配色映射（跟随菜单强调色，对齐改动前 SliderTheme：
/// 滑块=accent、已选轨道=accent@25%、未选轨道=accent@12%、
/// 激活刻度透明、未激活刻度=accent@35%）。
({
  Color activeTrack,
  Color inactiveTrack,
  Color activeTick,
  Color inactiveTick,
  Color thumb,
})
_menuSliderColors(ResolvedReaderMenuColors colors) {
  return (
    activeTrack: colors.accent.withValues(alpha: 0.25),
    inactiveTrack: colors.accent.withValues(alpha: 0.12),
    activeTick: Colors.transparent,
    inactiveTick: colors.accent.withValues(alpha: 0.35),
    thumb: colors.accent,
  );
}

/// 数值框底色：参考版 TextCard 用 surfaceContainerHigh，卡片用
/// surfaceContainerLow（比卡片高一级）。
///
/// 统一取「卡片色叠加 5% onSurface」：深色主题下比卡片略亮、浅色主题下
/// 比卡片略暗，形成参考版「高一级」的相邻表面层级；不直接取主题 sCH，
/// 避免我方部分调色板（如 def 深色 sCH #595959）与卡片 #1d2024 跳档过亮。
/// def 深色下结果约 #272a2e，贴近参考 #272a2f。
Color _resolveAutoReadValueBoxColor(ResolvedReaderMenuColors colors) {
  return Color.alphaBlend(
    colors.onSurface.withValues(alpha: 0.05),
    colors.container,
  );
}

/// 自动翻页速度卡片（对齐参考版 TinySettingItems.kt 的
/// TinySliderSettingItem + TinySettingItem + ValueStepper）
///
/// 默认折叠：左侧标题「自动翻页速度」+ 描述当前秒数，右侧 ValueStepper
/// （减小 / 数值 / 增大）；整卡可点击（步进按钮除外）展开/收起卡片内
/// 共用滑条 ReaderMenuSlider（1~120，119 刻度）。每次进入速度页重建组件，
/// 默认折叠（参考版不保存展开状态）。
class _AutoReadSpeedCard extends StatefulWidget {
  final ResolvedReaderMenuColors colors;
  final int speedSeconds;
  final ValueChanged<int>? onSpeedChanged;
  final ValueChanged<int>? onSpeedChangeEnd;

  const _AutoReadSpeedCard({
    required this.colors,
    required this.speedSeconds,
    this.onSpeedChanged,
    this.onSpeedChangeEnd,
  });

  @override
  State<_AutoReadSpeedCard> createState() => _AutoReadSpeedCardState();
}

class _AutoReadSpeedCardState extends State<_AutoReadSpeedCard> {
  bool _expanded = false;

  void _toggleExpanded() {
    setState(() => _expanded = !_expanded);
  }

  void _step(int delta) {
    final speed = widget.speedSeconds.clamp(1, 120).toInt();
    final next = (speed + delta).clamp(1, 120).toInt();
    if (next == speed) return;
    widget.onSpeedChanged?.call(next);
    // 步进按钮没有「松手」步骤：与滑块松手等价，立即落盘保存
    widget.onSpeedChangeEnd?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final ts = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final colors = widget.colors;
    final speed = widget.speedSeconds.clamp(1, 120).toInt();
    final outline = cs.outlineVariant;
    final valueBoxColor = _resolveAutoReadValueBoxColor(colors);

    return Padding(
      // TinySettingItem.modifier.padding(bottom = 4.dp)
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        key: const ValueKey('reader-auto-read-card'),
        // 参考版 NormalCard containerColor = colorScheme.surfaceContainerLow；
        // 我方 ResolvedReaderMenuColors.container 即 surfaceContainerLow 语义
        color: colors.container,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('reader-auto-read-card-tap'),
          borderRadius: BorderRadius.circular(12),
          onTap: _toggleExpanded,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        key: const ValueKey('reader-auto-read-card-title'),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              AppStrings.autoPageSpeed,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ts.titleSmall?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: colors.onSurface,
                              ),
                            ),
                            Text(
                              '${speed}s',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ts.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      // 视觉右侧留白 12dp（按钮视觉圆 32 + 触控盒 48 向右
                      // 多出 8dp，故 Row 右内边距取 4dp）
                      padding: const EdgeInsets.only(right: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // 参考版步进三件套：48dp 触控盒、32dp 视觉圆、
                          // 间距 6dp；布局宽 48 后整体右对齐，通过 +4/+2
                          // 位移还原参考版视觉/触控坐标（见对照表）。
                          Transform.translate(
                            offset: const Offset(4, 0),
                            child: _StepperButton(
                              key: const ValueKey('reader-auto-read-decrease'),
                              icon: Symbols.remove,
                              label: AppStrings.autoPageSpeedDecrease,
                              onTap: () => _step(-1),
                              foreground: colors.onSurfaceVariant,
                              outline: outline,
                            ),
                          ),
                          Transform.translate(
                            offset: const Offset(2, 0),
                            child: Container(
                              key: const ValueKey('reader-auto-read-value'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: valueBoxColor,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '$speed',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ts.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                          ),
                          _StepperButton(
                            key: const ValueKey('reader-auto-read-increase'),
                            icon: Symbols.add,
                            label: AppStrings.autoPageSpeedIncrease,
                            onTap: () => _step(1),
                            foreground: colors.onSurfaceVariant,
                            outline: outline,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // 参考版 TinySettingItem 的 AnimatedVisibility(expanded)：
              // 展开内容 padding start/end/bottom 12dp（此处用 AnimatedSize 近似）。
              // 滑条语义节点对齐参考版 324dp 宽（paint 轨道视觉保持 300dp）：
              // 外层左右 2dp + 组件 trackInset=12dp（10dp 语义触摸扩展 + 2dp
              // Material 轨道内缩）。
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                alignment: Alignment.topCenter,
                child: _expanded
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(2, 0, 2, 12),
                        child: Builder(
                          builder: (context) {
                            final sliderColors = _menuSliderColors(colors);
                            return ReaderMenuSlider(
                              key: const ValueKey('reader-auto-read-slider'),
                              value: speed.toDouble(),
                              min: 1,
                              max: 120,
                              divisions: 119,
                              semanticLabel: AppStrings.autoPageSpeed,
                              semanticValue: '${speed}s',
                              trackInset: 12,
                              activeTrackColor: sliderColors.activeTrack,
                              inactiveTrackColor: sliderColors.inactiveTrack,
                              activeTickColor: sliderColors.activeTick,
                              inactiveTickColor: sliderColors.inactiveTick,
                              thumbColor: sliderColors.thumb,
                              onChanged: (v) {
                                final next = v.round().clamp(1, 120).toInt();
                                if (next == speed) return;
                                widget.onSpeedChanged?.call(next);
                              },
                              onChangeEnd: (v) {
                                final next = v.round().clamp(1, 120).toInt();
                                widget.onSpeedChangeEnd?.call(next);
                              },
                            );
                          },
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 步进按钮（对齐参考版 ValueStepper 内的 SmallOutlinedButton：32dp 视觉圆、
/// 1dp outlineVariant 描边、18dp 图标；触控/语义容器 48dp；按钮始终可点击，
/// 边界由 [_AutoReadSpeedCardState._step] 夹取处理）
class _StepperButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color foreground;
  final Color outline;

  const _StepperButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.foreground,
    required this.outline,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Semantics(
        container: true,
        button: true,
        label: label,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Center(
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: outline),
                  ),
                  child: Icon(icon, size: 18, color: foreground),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [批1b-1 审查回修 P1-1] 亮度横条行内容（模式='1'，StatefulWidget 独立
/// 承载亮度异步加载与拖动值，避免污染面板整体 rebuild）
///
/// 布局对齐参考版 BrightnessBar(horizontal)：行 padding(horizontal12,
/// vertical4)；自动亮度按钮 48dp 点击盒（40dp 圆形表面）；滑条区域 216dp
/// （视觉轨道 192dp 居中）；尾部 48dp 占位与进度行对齐。
class _HorizontalBrightnessRow extends StatefulWidget {
  final ResolvedReaderMenuColors colors;

  const _HorizontalBrightnessRow({required this.colors});

  @override
  State<_HorizontalBrightnessRow> createState() =>
      _HorizontalBrightnessRowState();
}

class _HorizontalBrightnessRowState extends State<_HorizontalBrightnessRow> {
  bool _supported = false;
  bool _auto = false;
  double _value = 0.5;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final supported = await SystemBrightness.isSupported();
      if (!supported) return;
      final auto = await SystemBrightness.isAutoBrightness();
      final value = await SystemBrightness.getBrightness();
      if (!mounted) return;
      setState(() {
        _supported = true;
        _auto = auto;
        _value = value;
      });
    } catch (e) {
      debugPrint('亮度通道不可用，隐藏亮度行: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return const SizedBox.shrink();
    final sliderValue = (_value.clamp(0.0, 1.0) * 100).toDouble();
    return Padding(
      key: const ValueKey('reader-brightness-row'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          _MenuIconButton(
            key: const ValueKey('reader-brightness-auto-button'),
            icon: _auto
                ? Icons.brightness_auto
                : Icons.brightness_auto_outlined,
            // 无障碍描述反映实际状态：开启=跟随系统，关闭=自动亮度已关闭
            label: _auto
                ? AppStrings.barFollowSystem
                : AppStrings.autoBrightnessOff,
            tooltip: _auto
                ? AppStrings.disableAutoBrightness
                : AppStrings.autoBrightness,
            selected: _auto,
            colors: widget.colors,
            // [批1b-1 审查回修 P2-5] 双向切换：开启后可关闭（对齐参考版
            // onToggleAuto = ToggleBrightnessAuto(!brightnessAuto)）
            onTap: () async {
              await SystemBrightness.setAutoBrightness(!_auto);
              await _load();
            },
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Builder(
              builder: (context) {
                final sliderColors = _menuSliderColors(widget.colors);
                return ReaderMenuSlider(
                  key: const ValueKey('reader-brightness-slider'),
                  value: sliderValue,
                  min: 0,
                  max: 100,
                  enabled: !_auto,
                  semanticLabel: AppStrings.brightnessLabel,
                  semanticValue: '${sliderValue.round()}%',
                  trackInset: 12,
                  activeTrackColor: sliderColors.activeTrack,
                  inactiveTrackColor: sliderColors.inactiveTrack,
                  activeTickColor: sliderColors.activeTick,
                  inactiveTickColor: sliderColors.inactiveTick,
                  thumbColor: sliderColors.thumb,
                  onChanged: _auto
                      ? null
                      : (v) {
                          final next = (v / 100)
                              .clamp(0.0, 1.0)
                              .toDouble();
                          setState(() => _value = next);
                          unawaited(SystemBrightness.setBrightness(next));
                        },
                );
              },
            ),
          ),
          const SizedBox(width: 12),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}

/// 菜单圆形图标按钮（参考 ReadMenuGlassIconButton）：48dp 点击盒内
/// 40dp 圆形表面 + 20dp 图标；选中态 secondaryContainer 底 + 1.5dp
/// secondary 描边 + primary 图标，普通态透明底 + onSurfaceVariant 图标。
class _MenuIconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? tooltip;
  final bool selected;
  final ResolvedReaderMenuColors colors;
  final VoidCallback? onTap;

  const _MenuIconButton({
    super.key,
    required this.icon,
    required this.label,
    this.tooltip,
    this.selected = false,
    required this.colors,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected
                    ? scheme.secondaryContainer
                    : Colors.transparent,
                border: selected
                    ? Border.all(color: scheme.secondary, width: 1.5)
                    : null,
              ),
              child: Icon(
                icon,
                size: 20,
                color: selected ? colors.accent : colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
    final message = tooltip;
    if (message == null) return content;
    return Tooltip(message: message, child: content);
  }
}

/// [批1b-1] 亮度竖条内容（ StatefulWidget 独立承载亮度异步加载与拖动值，
/// 避免污染面板整体 rebuild）
class _VerticalBrightnessBar extends StatefulWidget {
  final Color? foreground;
  final Color fallbackColor;
  final Color accentColor;

  const _VerticalBrightnessBar({
    required this.foreground,
    required this.fallbackColor,
    required this.accentColor,
  });

  @override
  State<_VerticalBrightnessBar> createState() => _VerticalBrightnessBarState();
}

class _VerticalBrightnessBarState extends State<_VerticalBrightnessBar> {
  bool _supported = false;
  bool _auto = false;
  double _value = 0.5;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final supported = await SystemBrightness.isSupported();
      if (!supported) return;
      final auto = await SystemBrightness.isAutoBrightness();
      final value = await SystemBrightness.getBrightness();
      if (!mounted) return;
      setState(() {
        _supported = true;
        _auto = auto;
        _value = value;
      });
    } catch (e) {
      debugPrint('亮度通道不可用，隐藏亮度竖条: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return const SizedBox.shrink();
    final fg =
        widget.foreground ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Material(
      color: widget.fallbackColor.withValues(alpha: 0.9),
      borderRadius: BorderRadius.circular(40),
      child: InkWell(
        borderRadius: BorderRadius.circular(40),
        onTap: () {}, // 胶囊自身消费点击，避免透传翻页手势
        child: Padding(
          // 竖条内边距：贴合参考版 BrightnessBar 纵向形态（上下留滑动余量）
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message: _auto
                    ? AppStrings.disableAutoBrightness
                    : AppStrings.autoBrightness,
                child: Semantics(
                  container: true,
                  button: true,
                  selected: _auto,
                  // 无障碍描述反映实际状态：开启=跟随系统，关闭=自动亮度已关闭
                  label: _auto
                      ? AppStrings.barFollowSystem
                      : AppStrings.autoBrightnessOff,
                  child: ExcludeSemantics(
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        _auto
                            ? Icons.brightness_auto
                            : Icons.brightness_auto_outlined,
                        color: fg,
                      ),
                      // [批1b-1 审查回修 P2-5] 双向切换：开启后可关闭（对齐参考版
                      // onToggleAuto = ToggleBrightnessAuto(!brightnessAuto)）
                      onPressed: () async {
                        await SystemBrightness.setAutoBrightness(!_auto);
                        await _load();
                      },
                    ),
                  ),
                ),
              ),
              // 旋转 90° 承载竖向滑条（底部=暗、顶部=亮，拖动方向自下而上）
              RotatedBox(
                quarterTurns: -1,
                child: SizedBox(
                  width: 180,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      thumbColor: widget.accentColor,
                      activeTrackColor: widget.accentColor.withValues(
                        alpha: 0.25,
                      ),
                      inactiveTrackColor: widget.accentColor.withValues(
                        alpha: 0.12,
                      ),
                      disabledActiveTrackColor: widget.accentColor.withValues(
                        alpha: 0.15,
                      ),
                      disabledInactiveTrackColor: widget.accentColor.withValues(
                        alpha: 0.08,
                      ),
                      overlayShape: SliderComponentShape.noOverlay,
                    ),
                    child: Slider(
                      value: _value.clamp(0.0, 1.0),
                      onChanged: _auto
                          ? null
                          : (v) {
                              setState(() => _value = v);
                              unawaited(SystemBrightness.setBrightness(v));
                            },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [批3a] 底栏五键动作定义
class _ReaderMenuAction {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  const _ReaderMenuAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });
}

/// [批3a] 底栏溢出分页：页数变化时把当前页收敛到有效范围
class _BottomActionPager extends StatefulWidget {
  final int pageCount;
  final Widget Function(int page) pageBuilder;

  const _BottomActionPager({
    required this.pageCount,
    required this.pageBuilder,
  });

  @override
  State<_BottomActionPager> createState() => _BottomActionPagerState();
}

class _BottomActionPagerState extends State<_BottomActionPager> {
  final PageController _controller = PageController();

  @override
  void didUpdateWidget(covariant _BottomActionPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageCount == widget.pageCount) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      final current = _controller.page?.round() ?? 0;
      final target = current.clamp(0, widget.pageCount - 1);
      if (current != target) _controller.jumpToPage(target);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageView.builder(
      controller: _controller,
      itemCount: widget.pageCount,
      itemBuilder: (context, page) => widget.pageBuilder(page),
    );
  }
}
