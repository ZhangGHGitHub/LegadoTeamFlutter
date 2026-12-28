import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_strings.dart';
import '../../providers/providers.dart';
import '../../providers/reader/reader_notifier.dart';
import '../../providers/reader/reader_theme_notifier.dart';
import '../../routes.dart';
import '../../screens/reader_config_panel.dart';
import '../../screens/reader_menu_system_panel.dart';
import '../../screens/reader_theme_screen.dart';
import 'reader_tip_config_sheet.dart';
import '../../utils/error_message.dart';

part 'reader_settings_sheet_font_panel.part.dart';
// ↑ [C3 形态对齐 | full-stack-engineer + UI] Tt 行内字体面板 part（参照
// reader_config_panel 既有 part 拆法）：与主文件同 library，可共享私有成员。

/// 翻页动画标签（顺序对齐原版 page_anim 数组；阅读界面「翻页动画」行与
/// 自动翻页速度页「设置」弹窗共用）
Map<PageTurnMode, String> readerFlipModeLabels() => {
  PageTurnMode.cover: AppStrings.flipCover,
  PageTurnMode.slide: AppStrings.flipSlide,
  PageTurnMode.simulate: AppStrings.flipSimulate,
  PageTurnMode.scroll: AppStrings.flipScroll,
  PageTurnMode.none: AppStrings.flipNone,
};

/// 翻页动画选择弹窗（对齐参考版 PageAnimConfigSheet / ShowPageAnimConfig）
///
/// 阅读界面「翻页动画」行与自动翻页速度页「设置」按钮共用：列出五种翻页
/// 模式，选中即写回 ReaderNotifier 并关闭。
Future<void> showReaderPageTurnDialog(
  BuildContext context, {
  required ReaderState state,
  required ReaderNotifier notifier,
}) {
  final labels = readerFlipModeLabels();
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: Text(AppStrings.pageTurnAnimation),
      children: [
        for (final mode in PageTurnMode.values)
          ListTile(
            title: Text(labels[mode] ?? mode.name),
            trailing: state.pageTurnMode == mode
                ? Icon(
                    Icons.check,
                    color: Theme.of(dialogContext).colorScheme.primary,
                  )
                : null,
            onTap: () {
              Navigator.pop(dialogContext);
              notifier.updatePageTurnMode(mode);
            },
          ),
      ],
    ),
  );
}

/// 阅读界面设置弹层（「界面」面板）
///
/// [UI_SYNC_REFACTOR S5 修 | 2026-09-06] 一比一对齐参考版「阅读界面」
/// 弹层布局（四页签结构）：
/// - 头部：圆形返回按钮 + 「阅读界面」标题
/// - 底部页签：全局 / 菜单 / 信息 / 更多
/// - 全局页（参考版实证布局）：字号步进器（- 24 +）+ 独立 Tt 字体小卡；
///   背景卡（长按自定义 + 月亮夜间切换 + 自定义/预设 chips）；翻页动画行
///   （当前值 + 独立图标小卡）
/// - 菜单页：菜单系统三子页（全局 / 底栏布局 / 顶栏布局；批3a）
/// - 信息页：阅读提示信息（页眉页脚提示项与标题样式）
/// - 更多页：行距 / 字重 / 字体字距缩进段距 / 更多配置 / 页面边距 / 共用布局
class ReaderSettingsSheet extends ConsumerStatefulWidget {
  const ReaderSettingsSheet({super.key});

  /// 便捷弹出方法
  static void show(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (_, scrollController) => SingleChildScrollView(
          controller: scrollController,
          child: const ReaderSettingsSheet(),
        ),
      ),
    );
  }

  @override
  ConsumerState<ReaderSettingsSheet> createState() =>
      _ReaderSettingsSheetState();
}

class _ReaderSettingsSheetState extends ConsumerState<ReaderSettingsSheet> {
  /// 当前页签（0全局 1菜单 2信息 3更多，对齐参考版页签顺序）
  int _tab = 0;

  /// [C3 形态对齐 | full-stack-engineer + UI] Tt 行内字体面板展开态
  /// （对标参考版「Tt 入口行内展开」形态：不再跳转整页字体管理）
  bool _fontPanelOpen = false;

  /// 字号滑条拖动预览值（null = 未拖动，显示 [ReaderState.fontSize]）
  ///
  /// [批33b | 字号滑块提交时机] 拖动过程只更新本值用于「数字 + 滑条」
  /// 预览，`onChangeEnd` 才调用 [ReaderNotifier.updateFontSize]：原实现
  /// `onChanged` 直连提交，拖过 45 档会逐帧触发整章重排 + 盘写 + FFI
  /// 注入（与边距卡 `_dragValue/_commitValue` 形态对齐）。
  double? _fontSizePreview;

  List<String> get _tabLabels => [
    AppStrings.globalSection,
    AppStrings.menuTab,
    AppStrings.infoTab,
    AppStrings.moreActions,
  ];

  /// 翻页动画标签（顺序对齐原版 page_anim 数组）
  Map<PageTurnMode, String> get _flipLabels => readerFlipModeLabels();

  /// 自定义配色对话框可选色板（自绘色块网格，不引入 pub 依赖）
  static const List<Color> _palette = [
    Color(0xFFFFFFFF),
    Color(0xFFF5F5DC),
    Color(0xFFE8E0C8),
    Color(0xFFCCEBCC),
    Color(0xFFD4A574),
    Color(0xFFC8E6C9),
    Color(0xFFB3E5FC),
    Color(0xFFFFF9C4),
    Color(0xFFFFCCBC),
    Color(0xFFE1BEE7),
    Color(0xFF90A4AE),
    Color(0xFF616161),
    Color(0xFF37474F),
    Color(0xFF263238),
    Color(0xFF1A1A1A),
    Color(0xFF000000),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_ensureConfigLoaded());
  }

  /// 共享配置尚未加载时兜底自加载（Sheet 可能先于面板/阅读页打开）
  Future<void> _ensureConfigLoaded() async {
    if (ref.read(readerAdvConfigProvider) != null) return;
    final cfg = await ReaderAdvancedConfig.load();
    if (!mounted) return;
    ref.read(readerAdvConfigProvider.notifier).apply(cfg);
  }

  /// 持久化并推送共享 Provider（reader_screen 经 watch 实时应用）
  void _commitAdv(ReaderAdvancedConfig cfg) {
    // F6：按当前主题写入日/夜或共用布局桶
    final isNight = Theme.of(context).brightness == Brightness.dark;
    unawaited(cfg.save(isNight: isNight));
    ref.read(readerAdvConfigProvider.notifier).apply(cfg);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(readerNotifierProvider);
    final notifier = ref.read(readerNotifierProvider.notifier);
    final adv = ref.watch(readerAdvConfigProvider) ?? ReaderAdvancedConfig();

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(context),
            const SizedBox(height: 16),
            _buildTabBar(context, state, notifier, adv),
            const SizedBox(height: 16),
            switch (_tab) {
              0 => _buildGlobalTab(state, notifier, adv),
              // [批3a] 「菜单」页改为菜单系统三子页（全局/底栏布局/顶栏布局）；
              // 原自动翻页/点击区域/亮度三卡移入「更多」弹层。
              1 => const ReaderMenuSystemPanel(),
              2 => ReaderTipConfigSheet(
                  config: adv.copy(),
                  onChanged: _commitAdv,
                ),
              // 「更多」页签改为打开全高独立弹层（见 _openMoreSheet），
              // 页签态本身不再内嵌内容
              _ => const SizedBox.shrink(),
            },
          ],
        ),
      ),
    );
  }

  // ===== 头部：圆形返回按钮 + 标题（对齐参考版） =====

  Widget _buildHeader(BuildContext context) {
    return Row(
      children: [
        InkWell(
          onTap: () => Navigator.of(context).pop(),
          customBorder: const CircleBorder(),
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            child: Icon(
              Icons.arrow_back_rounded,
              size: 22,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Text(
          AppStrings.readingInterface,
          style: Theme.of(context)
              .textTheme
              .titleLarge
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  // ===== 底部页签：全局 / 菜单 / 信息 / 更多（更多=打开全高独立弹层） =====

  Widget _buildTabBar(
    BuildContext context,
    ReaderState state,
    ReaderNotifier notifier,
    ReaderAdvancedConfig adv,
  ) {
    Widget tabItem(int i, {VoidCallback? onTap}) {
      final selected = onTap == null && _tab == i;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap ?? () => setState(() => _tab = i),
          child: Container(
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.transparent,
            ),
            child: Text(
              _tabLabels[i],
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: selected
                        ? Theme.of(context).colorScheme.onPrimary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        tabItem(0),
        const SizedBox(width: 8),
        tabItem(1),
        const SizedBox(width: 8),
        tabItem(2),
        const SizedBox(width: 8),
        // [更多全高形态 | Qoder UI] 参考版「更多」页签为全高独立弹层
        //（把手+居中标题、无底部页签栏）：点按以全高弹层覆盖打开
        tabItem(3, onTap: () => _openMoreSheet(state, notifier, adv)),
      ],
    );
  }

  /// [更多全高形态 | Qoder UI] 「更多」全高独立弹层（对齐参考版形态：
  /// 把手 + 居中标题、无底部页签栏；关闭后回到页签弹层）
  ///
  /// [DEF-535-02] `showDragHandle: false` 显式关闭主题统一把手：本弹层自带
  /// 把手，不关闭会被 BottomSheet 再套一层 `kMinInteractiveDimension`(48)
  /// 顶部占位 + 主题把手（双把手），且 0.92×屏高 + 48 在小屏/横屏下超出
  /// 屏幕被压缩，滚动区高度不可控。
  void _openMoreSheet(
    ReaderState state,
    ReaderNotifier notifier,
    ReaderAdvancedConfig adv,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.of(sheetContext).size.height * 0.92,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 32,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurfaceVariant
                      .withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              AppStrings.moreActions,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            Expanded(
              child: _MoreSheetScrollView(
                child: _buildMoreSheetContent(state, notifier, adv),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===== 配置卡片基座（圆角 20，与参考版卡片形态一致） =====

  Widget _panelCard({required Widget child, VoidCallback? onTap}) {
    return Card(
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    );
  }

  // ===== 全局页：字号 / 背景 / 翻页动画 =====

  Widget _buildGlobalTab(
    ReaderState state,
    ReaderNotifier notifier,
    ReaderAdvancedConfig adv,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        IntrinsicHeight(
          child: Row(
            children: [
              Expanded(child: _buildFontSizeCard(state, notifier)),
              const SizedBox(width: 12),
              _buildFontEntryCard(context),
            ],
          ),
        ),
        // [C3 形态对齐 | full-stack-engineer + UI] Tt 展开后行内字体面板
        // （正文选择/字距/缩进/字重/简繁，对齐参考版行内形态）
        if (_fontPanelOpen) ...[
          const SizedBox(height: 12),
          ReaderFontPanel(
            config: adv.copy(),
            onChanged: _commitAdv, // 面板行内修改统一经 _commitAdv 持久化
            onReload: () {
              // [P2-9 | 2026-09-24] 保持缓存优先重载（不接入 Fix A
              // 强制路径）。简繁转换是「配置变更重渲染」而非网络刷新：
              // Rust 侧 cached_chapters 存原始正文，每次读取（含缓存
              // 命中）都会重放净化（替换规则/简繁转换/去重复标题，见
              // fetch_chapter_content_inner 缓存分支 +
              // apply_content_processing_inner 读取
              // current_chinese_convert_direction），缓存路径即可正确
              // 呈现新配置；若改走强制路径会 clearBookCache 清空整书
              // 离线缓存、强制触网，且本地书被
              // refreshChapterContent 守卫拒绝而无法重载——破坏
              // 本地书路径。对标原版 UP_CONFIG[5] → loadContent（缓存
              // 优先重载）语义。
              unawaited(notifier.reloadChapterContent());
            },
          ),
        ],
        const SizedBox(height: 12),
        _buildBackgroundCard(state, notifier, adv),
        const SizedBox(height: 12),
        // [批38 | 阅读主题入口] 命名主题列表（参考版 GlobalThemePage 的
        // 「阅读主题」入口）：列表/网格、列数、多选管理、导入导出分享。
        _buildThemeEntryCard(),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            children: [
              Expanded(
                child: _panelCard(
                  onTap: () => _showFlipPicker(state, notifier),
                  child: Row(
                    children: [
                      Text(AppStrings.pageTurnAnimation,
                          style: Theme.of(context).textTheme.titleMedium),
                      const Spacer(),
                      Text(
                        _flipLabels[state.pageTurnMode] ?? AppStrings.flipCover,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _panelCard(
                onTap: () => _showFlipPicker(state, notifier),
                child: SizedBox(
                  width: 44,
                  child: Icon(
                    Icons.auto_stories_rounded,
                    size: 22,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 字号卡片：标签 + 数值 + 滑块 + 加减（对标参考版页内滑杆形态）
  ///
  /// [批33 | 字号范围裁决] 范围 5–50、步进 1、默认 20（采用参考版口径）；
  /// 由纯步进器改为「滑块 + 数值 + 加减」三件套——滑块负责快速大幅调节，
  /// 加减保留精确 1 步微调。滑块与加减共用 [ReaderNotifier.updateFontSize]
  /// 的同一 clamp，避免 UI 与状态两套范围。
  ///
  /// [批33b | 提交时机] 滑块拖动只写本地预览 `_fontSizePreview`，
  /// `onChangeEnd` 才提交一次；加减按钮仍是即时提交（单次操作）。
  ///
  /// [批33b | 窄屏布局] 加减按钮触控区提到 44dp（原 28dp 圆钮不达触控
  /// 下限），若仍与「字号」标签/数值同行，320dp 宽度下半宽卡内容区仅
  /// ~148dp，必然溢出（32 + 40 + 间距 + 44×2 > 148）。故改为两行：
  /// 上行「字号 + 数值」，下行「- 滑块 +」——320dp 下仍可容纳
  /// 44 + 44 + 滑条（滑条自适应剩余宽度）。
  Widget _buildFontSizeCard(ReaderState state, ReaderNotifier notifier) {
    final size = (_fontSizePreview ?? state.fontSize).clamp(
      ReaderNotifier.minFontSize,
      ReaderNotifier.maxFontSize,
    );
    return _panelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(AppStrings.textSize,
                  style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              Container(
                constraints: const BoxConstraints(minWidth: 40),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
                child: Text(
                  size.round().toString(),
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              _compactStepButton(
                icon: Icons.remove_rounded,
                onTap: () => notifier.updateFontSize(size - 1),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 14),
                    // 45 档若画刻度会过密，参考版滑条形态不带刻度
                    tickMarkShape: SliderTickMarkShape.noTickMark,
                  ),
                  child: Slider(
                    value: size,
                    min: ReaderNotifier.minFontSize,
                    max: ReaderNotifier.maxFontSize,
                    divisions:
                        (ReaderNotifier.maxFontSize -
                                ReaderNotifier.minFontSize)
                            .round(),
                    label: size.round().toString(),
                    // 拖动中仅本地预览（数字/滑条），不提交
                    onChanged: (v) => setState(() => _fontSizePreview = v),
                    // 松手统一提交一次（先提交再清预览，避免闪回旧值）
                    onChangeEnd: (v) {
                      notifier.updateFontSize(v);
                      setState(() => _fontSizePreview = null);
                    },
                  ),
                ),
              ),
              _compactStepButton(
                icon: Icons.add_rounded,
                onTap: () => notifier.updateFontSize(size + 1),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 紧凑步进按钮：视觉圆钮 28dp，触控区 44dp（达到移动端触控下限）
  ///
  /// [批33b | 触控尺寸] 原实现 InkWell 直接包 28×28 圆钮，命中区仅
  /// 28dp（<44dp 下限）；现用 44×44 透明命中区包住 28dp 圆钮，视觉不变、
  /// 触控达标。
  Widget _compactStepButton({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Icon(
              icon,
              size: 16,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  /// Tt 字体入口小卡
  ///
  /// [C3 形态对齐 | full-stack-engineer + UI] 由「跳转整页字体管理」改为
  /// 「行内展开字体面板」（对齐参考版形态：页签内正文字体/字距/标题字体
  /// + 斜体开关/字重/选择字体/简繁转换）。字体选择整页链路不丢失：
  /// 面板内「选择字体」行仍跳转 AppRoutes.fonts（FontScreen）。
  Widget _buildFontEntryCard(BuildContext context) {
    final selected = _fontPanelOpen;
    return _panelCard(
      onTap: () => setState(() => _fontPanelOpen = !selected),
      child: SizedBox(
        width: 56,
        child: Center(
          child: Text(
            'Tt',
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(
                  fontWeight: FontWeight.w700,
                  // 展开态主色高亮（对标参考版行内面板选中态）
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
          ),
        ),
      ),
    );
  }

  /// 阅读主题入口卡（批38）
  ///
  /// 对齐参考版 `GlobalThemePage` 的「阅读主题」入口：展示当前主题名与
  /// 背景色小样，点按打开主题列表页（列表/网格、列数、管理、导入导出）。
  Widget _buildThemeEntryCard() {
    final themeState = ref.watch(readerThemeProvider);
    final current = themeState.currentTheme;
    final colorScheme = Theme.of(context).colorScheme;
    final previewColor =
        current == null ? null : Color(current.style.backgroundColor);
    final subtitle = current?.name ?? AppStrings.customThemeNotApplied;
    return _panelCard(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const ReaderThemeScreen(),
        ),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: previewColor ?? colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
            child: Text(
              AppStrings.themePreviewGlyph,
              style: TextStyle(
                fontSize: 16,
                color: previewColor == null
                    ? colorScheme.onSurfaceVariant
                    : (previewColor.computeLuminance() > 0.5
                        ? Colors.black87
                        : Colors.white70),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(AppStrings.readingTheme,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }

  /// 背景卡片：标题 + 长按自定义提示 + 月亮夜间切换 + 预设 chips
  Widget _buildBackgroundCard(
    ReaderState state,
    ReaderNotifier notifier,
    ReaderAdvancedConfig adv,
  ) {
    return _panelCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(AppStrings.backgroundLabel,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 2),
                  Text(
                    AppStrings.longPressToCustomize,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
              const Spacer(),
              // 月亮按钮：夜间/日间背景一键切换（对齐参考版）
              InkWell(
                onTap: () => notifier.updateBackgroundColor(
                  state.backgroundColor == ReaderBackground.dark
                      ? ReaderBackground.white
                      : ReaderBackground.dark,
                ),
                customBorder: const CircleBorder(),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                  ),
                  child: Icon(
                    Icons.dark_mode_rounded,
                    size: 20,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                // 自定义 chip：网格图标，点按弹自定义配色
                // [批38b | P3-2] 选中态改读显式标志 reader_bg_use_custom：
                // 深色主题默认背景纯黑不在预设色表内，按颜色反推会误亮
                // 自定义 chip（用户从没选过自定义背景）
                GestureDetector(
                  onTap: () =>
                      _showCustomColorDialog(context, adv, notifier, state),
                  child: Container(
                    width: 64,
                    height: 56,
                    margin: const EdgeInsets.only(right: 10),
                    alignment: Alignment.center,
                    decoration: _bgChipDecoration(
                      selected: notifier.useCustomBackground,
                    ),
                    child: Icon(
                      Icons.grid_view_rounded,
                      size: 22,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                for (var i = 0; i < ReaderBackground.presets.length; i++)
                  _bgPresetChip(state, notifier, i),
              ],
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _bgChipDecoration({required bool selected}) {
    return BoxDecoration(
      borderRadius: BorderRadius.circular(14),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      border: Border.all(
        color: selected
            ? Theme.of(context).colorScheme.primary
            : Colors.transparent,
        width: 2,
      ),
    );
  }

  /// 预设背景 chip（颜色预览卡：chip 底色即背景色，对齐参考版；
  /// 选中加主色描边 + 底部对勾）
  Widget _bgPresetChip(ReaderState state, ReaderNotifier notifier, int index) {
    final color = ReaderBackground.presets[index];
    final label = ReaderBackground.labels[index];
    final isSelected = state.backgroundColor == color;
    final onColor =
        color.computeLuminance() > 0.5 ? Colors.black87 : Colors.white70;
    return GestureDetector(
      onLongPress: () =>
          _showCustomColorDialog(context, null, notifier, state),
      onTap: () => notifier.updateBackgroundColor(color),
      child: Container(
        width: 64,
        height: 56,
        margin: const EdgeInsets.only(right: 10),
        padding: const EdgeInsets.symmetric(vertical: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: color,
          border: Border.all(
            color: isSelected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outlineVariant,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: onColor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 14,
              child: isSelected
                  ? Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: Theme.of(context).colorScheme.primary,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  /// 翻页动画五选弹窗（顺序对齐原版 page_anim 数组）
  void _showFlipPicker(ReaderState state, ReaderNotifier notifier) {
    unawaited(
      showReaderPageTurnDialog(context, state: state, notifier: notifier),
    );
  }

  // ===== 更多弹层内容：行距 / 字重 / 排版与更多配置 / 共用布局 =====
  //（原「更多」页签内容整体迁移至全高弹层）

  Widget _buildMoreSheetContent(
    ReaderState state,
    ReaderNotifier notifier,
    ReaderAdvancedConfig adv,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _panelCard(
          child: Row(
            children: [
              Text(AppStrings.lineHeight,
                  style: Theme.of(context).textTheme.titleMedium),
              Expanded(
                child: Slider(
                  value: state.lineHeight.clamp(1.0, 3.0),
                  min: 1.0,
                  max: 3.0,
                  divisions: 40,
                  label: state.lineHeight.toStringAsFixed(2),
                  onChanged: (v) => notifier.updateLineHeight(v),
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  state.lineHeight.toStringAsFixed(2),
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _panelCard(
          child: Row(
            children: [
              Text(AppStrings.fontWeightLabel,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(width: 16),
              Expanded(
                child: SegmentedButton<int>(
                  segments: [
                    ButtonSegment(
                        value: 0, label: Text(AppStrings.fontWeightMedium)),
                    ButtonSegment(
                        value: 1, label: Text(AppStrings.fontWeightBold)),
                    ButtonSegment(
                        value: 2, label: Text(AppStrings.fontWeightLight)),
                  ],
                  selected: {adv.textBold.clamp(0, 2)},
                  onSelectionChanged: (sel) {
                    final cfg = adv.copy()..textBold = sel.first;
                    _commitAdv(cfg);
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ReaderConfigPanel(
          config: adv.copy(),
          onChanged: _commitAdv,
          section: ReaderConfigSection.more,
        ),
        const SizedBox(height: 12),
        // 共用布局（对标原版 ReadBookConfig.shareLayout：
        // 开启后日/夜共用边距/字距/缩进/字重/翻页模式；关闭则分桶）
        _panelCard(
          child: SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(AppStrings.sharedLayout),
            subtitle: Text(
              adv.shareLayout
                  ? AppStrings.sharedLayoutOnDesc
                  : AppStrings.sharedLayoutOffDesc,
            ),
            value: adv.shareLayout,
            onChanged: (v) {
              final cfg = adv.copy()..shareLayout = v;
              _commitAdv(cfg);
            },
          ),
        ),
      ],
    );
  }

  // ===== 自定义配色对话框（长按背景 chip 弹出，自绘色板不引入依赖） =====

  void _showCustomColorDialog(BuildContext context, ReaderAdvancedConfig? adv,
      ReaderNotifier notifier, ReaderState state) {
    final effectiveAdv =
        adv ?? ref.read(readerAdvConfigProvider) ?? ReaderAdvancedConfig();
    // [日夜双色背景 | shareLayout 修正] 共用布局按当前日夜模式显示当前色
    // （夜显示夜槽值，含 0=自动）；非共用时 customTextColor 已是当前桶值
    final dialogIsNight = Theme.of(context).brightness == Brightness.dark;
    var textColorValue = (effectiveAdv.shareLayout && dialogIsNight)
        ? effectiveAdv.nightCustomTextColor
        : effectiveAdv.customTextColor;
    var bgColorValue = state.backgroundColor.toARGB32();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(AppStrings.customColors),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(AppStrings.textColorLabel,
                    style: Theme.of(dialogContext).textTheme.bodyMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    // 「自动」= 跟随背景明暗自适应（customTextColor 置 0）
                    _autoTextChip(dialogContext, textColorValue == 0, () {
                      setDialogState(() => textColorValue = 0);
                      final cfg = effectiveAdv.copy()..customTextColor = 0;
                      // 共用布局：手动选色同时写日/夜两值（共用语义：日夜
                      // 均生效）；非共用持久化走日/夜桶，不动夜值快照
                      if (cfg.shareLayout) cfg.nightCustomTextColor = 0;
                      _commitAdv(cfg);
                    }),
                    for (final c in _palette)
                      _colorBlock(
                        dialogContext,
                        c,
                        textColorValue == c.toARGB32(),
                        () {
                          setDialogState(
                              () => textColorValue = c.toARGB32());
                          final cfg = effectiveAdv.copy()
                            ..customTextColor = c.toARGB32();
                          // 共用布局：手动选色同时写日/夜两值（与「自动」
                          // chip 同款语义）
                          if (cfg.shareLayout) {
                            cfg.nightCustomTextColor = c.toARGB32();
                          }
                          _commitAdv(cfg);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(AppStrings.backgroundColorLabel,
                    style: Theme.of(dialogContext).textTheme.bodyMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in _palette)
                      _colorBlock(
                        dialogContext,
                        c,
                        bgColorValue == c.toARGB32(),
                        () {
                          setDialogState(() => bgColorValue = c.toARGB32());
                          // 自定义背景经 notifier 持久化并即时应用
                          unawaited(notifier.updateCustomBackgroundColor(c));
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(AppStrings.doneLabel),
            ),
          ],
        ),
      ),
    );
  }

  /// 「自动」文字色选项块
  Widget _autoTextChip(
      BuildContext context, bool selected, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 52,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: Text(AppStrings.raLevelAuto,
            style: Theme.of(context).textTheme.labelMedium),
      ),
    );
  }

  /// 色板色块
  Widget _colorBlock(
      BuildContext context, Color color, bool selected, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.outlineVariant,
            width: selected ? 2.5 : 1,
          ),
        ),
        child: selected
            ? Icon(Icons.check,
                size: 16,
                color: color.computeLuminance() > 0.5
                    ? Colors.black54
                    : Colors.white70)
            : null,
      ),
    );
  }
}

/// 「更多」全高弹层滚动区：内容高度异步增长时保持底部锚定
///
/// [DEF-535-02] 弹层内容里的系统亮度信息（ReaderConfigPanel
/// `_buildBrightnessControl` 的 FutureBuilder 链）首帧先显示加载占位，
/// 异步完成后展开为完整控件，内容高度增加约一个卡片；Flutter 在内容变高
/// （maxScrollExtent 增大）时不会调整当前 pixels——若此前已滚到底，新增
/// 的底部高度落在可视区之外，最后一项「共用布局」无法完整滚入屏幕。
/// 监听 [ScrollMetricsNotification]：维度变化前处于底部时跳到新的
/// maxScrollExtent，保证底部最后一项始终完整可见。
class _MoreSheetScrollView extends StatefulWidget {
  final Widget child;

  const _MoreSheetScrollView({required this.child});

  @override
  State<_MoreSheetScrollView> createState() => _MoreSheetScrollViewState();
}

class _MoreSheetScrollViewState extends State<_MoreSheetScrollView> {
  final ScrollController _controller = ScrollController();

  /// 上一次已知的 maxScrollExtent（null = 尚未收到首帧尺寸）
  double? _lastMaxScrollExtent;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (!_controller.hasClients) return false;
        final metrics = notification.metrics;
        // 仅处理本滚动区自身（排除内容中可能出现的嵌套滚动视图）
        final position = _controller.position;
        if (metrics.axis != Axis.vertical ||
            (metrics.maxScrollExtent - position.maxScrollExtent).abs() > 0.5 ||
            (metrics.viewportDimension - position.viewportDimension).abs() >
                0.5) {
          return false;
        }
        final previousMax = _lastMaxScrollExtent;
        _lastMaxScrollExtent = metrics.maxScrollExtent;
        if (previousMax == null) return false;
        // 仅当原本**可以滚动**（上一布局 maxScrollExtent > 0）且处于底部
        // 时才底部锚定：内容原本不超过一屏时 maxScrollExtent 恒为 0，
        // 「是否在底部」判断会恒真——之后内容超过一屏（亮度控件异步展开）
        // 会把弹层错误滚到底部（用户并未滚动过）
        final wasScrollable = previousMax > 0.5;
        final wasAtBottom =
            wasScrollable && metrics.pixels >= previousMax - 0.5;
        if (wasAtBottom &&
            metrics.maxScrollExtent > previousMax + 0.5 &&
            metrics.pixels < metrics.maxScrollExtent) {
          // 通知经 microtask 在帧后派发，可安全调整滚动位置
          _controller.jumpTo(metrics.maxScrollExtent);
        }
        return false;
      },
      child: SingleChildScrollView(
        controller: _controller,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: widget.child,
      ),
    );
  }
}
