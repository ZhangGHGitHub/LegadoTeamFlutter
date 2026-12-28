import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../theme/md3_colors.dart';

/// 主题模式三选分段控件（跟随系统 / 浅色 / 深色）。
///
/// [队列⑦c A3] 对齐参考 ThemeModeSelector（ThemeConfigScreen.kt:1004-1041，
/// 3 个相连 ToggleButton，material 引擎分支文案 跟随系统/浅色/深色，
/// flow_sys/light_mode/dark_mode）。此前 2026-08-13 裁决"主题模式仅放
/// 「我的」枢纽"，本次 A3 任务指令"IA 对齐参考版"予以覆盖，恢复页内选择器；
/// 复用既有 ThemeState.themeMode 与 ThemeNotifier.setThemeMode（经
/// SettingsService 持久化），非新增功能。
///
/// [R55 ①] 对齐参考版 3.26.19 实机：每段带图标（跟随系统=对比度
/// BrightnessMedium、浅色=太阳 LightMode、深色=月亮 DarkMode），首段
/// 权重 1.2/1/1，相邻段间距缩小、外侧大圆角/内侧小圆角（connected
/// ToggleButton 形态）。
///
/// [首启 4 页引导] 从 theme_config_screen.dart 抽出为公共组件，供首启引导
/// 主题页复用；默认内边距保持外观页原行为，引导页传 `EdgeInsets.zero` 由
/// 页卡统一提供 16dp 内边距（对齐参考版 Onboarding ThemePage）。
class ThemeModeSelector extends StatelessWidget {
  final ThemeMode selected;
  final ValueChanged<ThemeMode> onChanged;
  final EdgeInsetsGeometry padding;

  const ThemeModeSelector({
    super.key,
    required this.selected,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const modes = ThemeMode.values;
    return Padding(
      padding: padding,
      child: Row(
        children: [
          for (var i = 0; i < modes.length; i++)
            Expanded(
              // 参考版权重 1.2f / 1f / 1f（ThemeConfigScreen.kt:1019）
              flex: i == 0 ? 6 : 5,
              child: _ModeSegment(
                label: switch (modes[i]) {
                  ThemeMode.system => AppStrings.themeSystem,
                  ThemeMode.light => AppStrings.themeLight,
                  ThemeMode.dark => AppStrings.themeDark,
                },
                icon: switch (modes[i]) {
                  ThemeMode.system => Icons.brightness_medium,
                  ThemeMode.light => Icons.light_mode,
                  ThemeMode.dark => Icons.dark_mode,
                },
                borderRadius: switch (i) {
                  0 => const BorderRadius.horizontal(
                    left: Radius.circular(18),
                    right: Radius.circular(10),
                  ),
                  _ when i == modes.length - 1 =>
                    const BorderRadius.horizontal(
                      left: Radius.circular(10),
                      right: Radius.circular(18),
                    ),
                  _ => BorderRadius.circular(10),
                },
                selected: modes[i] == selected,
                onTap: () => onChanged(modes[i]),
                selectedBg: scheme.primary,
                selectedFg: scheme.onPrimary,
                normalBg: scheme.surfaceContainerHighest,
                normalFg: scheme.onSurface,
              ),
            ),
        ],
      ),
    );
  }
}

/// 主题模式选择器单段（相连三段，圆角矩形 + 选中主色底，对齐参考 3 相连
/// ToggleButton 形态；[R55 ①] 补图标）
class _ModeSegment extends StatelessWidget {
  final String label;
  final IconData icon;
  final BorderRadius borderRadius;
  final bool selected;
  final VoidCallback onTap;
  final Color selectedBg;
  final Color selectedFg;
  final Color normalBg;
  final Color normalFg;

  const _ModeSegment({
    required this.label,
    required this.icon,
    required this.borderRadius,
    required this.selected,
    required this.onTap,
    required this.selectedBg,
    required this.selectedFg,
    required this.normalBg,
    required this.normalFg,
  });

  @override
  Widget build(BuildContext context) {
    final fg = selected ? selectedFg : normalFg;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Material(
        color: selected ? selectedBg : normalBg,
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 18, color: fg),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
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

/// 内置 MD3 调色板横滑选择行（UI_MD3_PLAN.md Batch 1「内置 13 主题」区，
/// 阶段D 2.0.270 起 13 套：def「自定义」为默认选中，wh 黑白等 12 套保留）
///
/// [队列⑦a A2] 形态对齐参考 ThemeColorSelector（ThemeConfigScreen.kt:1020，
/// LazyRow 横滑一行 + Arrangement.spacedBy(16.dp) :1031-1032）。
/// [R55 ②] 卡内双色圆形色板（64dp 方卡 + 48dp 双半圆 + 24dp primary 圆心）。
/// [R55 ④] 行首补「动态取色」卡（参考版预设行第 0 项，接通既有
/// dynamic_color + wallpaperColorFollow）。
///
/// [首启 4 页引导] 从 theme_config_screen.dart 抽出为公共组件，供首启引导
/// 主题页复用我方现有主题库（Md3Palettes）。
class BuiltinPaletteGrid extends StatelessWidget {
  final String selectedId;
  final bool dynamicSelected;
  final VoidCallback onDynamicSelected;
  final ValueChanged<String> onSelected;

  const BuiltinPaletteGrid({
    super.key,
    required this.selectedId,
    required this.dynamicSelected,
    required this.onDynamicSelected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    // 横滑一行（参考 LazyRow；卡间距 16 对齐 spacedBy(16.dp)）
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          _DynamicPaletteCard(
            selected: dynamicSelected,
            onSelected: onDynamicSelected,
          ),
          for (var i = 0; i < Md3Palettes.all.length; i += 1) ...[
            const SizedBox(width: 16),
            _PaletteCard(
              palette: Md3Palettes.all[i],
              selected:
                  !dynamicSelected && Md3Palettes.all[i].id == selectedId,
              onSelected: () => onSelected(Md3Palettes.all[i].id),
            ),
          ],
        ],
      ),
    );
  }
}

/// 单张调色板预览卡片（64x64 方卡，形态对齐参考 ThemeColorButton
/// ThemeConfigScreen.kt:1054：size(64.dp) + RoundedCornerShape(16.dp)
/// :1089-1096；选中 2dp 主色描边 :1092-1095；选中 40dp/12dp 圆角主色底
/// 24dp 对勾 :1134-1148；12dp 下距 :1152；labelSmall 标签
/// :1154-1158）
///
/// [R55 ②] 卡内改为参考版的双色圆形色板（ThemeConfigScreen.kt:1096-1132）：
/// 64dp 方卡底色取该套调色板当前亮暗的 surfaceContainer；中央 48dp 圆左半
/// tertiaryContainer / 右半 secondaryContainer（参考 getThemeColorPalette
/// :1321-1326 将 secondary/tertiary 映射为 *Container）；圆内 24dp primary
/// 圆心；选中时覆盖 40dp 圆角 12 的 primary 底 + 24dp onPrimary 对勾。
class _PaletteCard extends StatelessWidget {
  final Md3Palette palette;
  final bool selected;
  final VoidCallback onSelected;

  const _PaletteCard({
    required this.palette,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final roles = brightness == Brightness.dark ? palette.dark : palette.light;
    return _PaletteSwatchCard(
      label: AppStrings.md3PaletteName(palette.id),
      primary: Color(roles.primary),
      secondary: Color(roles.secondaryContainer),
      tertiary: Color(roles.tertiaryContainer),
      cardBg: Color(roles.surfaceContainer),
      selected: selected,
      onSelected: onSelected,
    );
  }
}

/// [R55 ④] 动态取色卡（参考版预设行第 0 项）：直接用系统 Material You 色板
/// 渲染双色圆（无壁纸色板时回退当前主题色）。
class _DynamicPaletteCard extends StatelessWidget {
  final bool selected;
  final VoidCallback onSelected;

  const _DynamicPaletteCard({
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final dynamicScheme = isDark ? darkDynamic : lightDynamic;
        return _PaletteSwatchCard(
          label: AppStrings.dynamicColor,
          primary: dynamicScheme?.primary ?? scheme.primary,
          secondary: dynamicScheme?.secondaryContainer ?? scheme.secondaryContainer,
          tertiary: dynamicScheme?.tertiaryContainer ?? scheme.tertiaryContainer,
          cardBg: dynamicScheme?.surfaceContainer ?? scheme.surfaceContainer,
          selected: selected,
          onSelected: onSelected,
        );
      },
    );
  }
}

/// 调色板色板卡通用外观（[R55 ②] 对齐参考 ThemeColorButton）。
class _PaletteSwatchCard extends StatelessWidget {
  final String label;
  final Color primary;
  final Color secondary;
  final Color tertiary;
  final Color cardBg;
  final bool selected;
  final VoidCallback onSelected;

  const _PaletteSwatchCard({
    required this.label,
    required this.primary,
    required this.secondary,
    required this.tertiary,
    required this.cardBg,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 64,
      child: InkWell(
        onTap: onSelected,
        borderRadius: BorderRadius.circular(16),
        child: Column(
          children: [
            SizedBox(
              height: 64,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(16),
                      // 参考：选中 2dp 主色描边，未选中无描边（:1092-1095 else null）
                      border: selected
                          ? Border.all(color: primary, width: 2)
                          : null,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Center(
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            // 左半 tertiaryContainer / 右半 secondaryContainer
                            // 显式 48×48 + stretch：Stack 传下的是宽松约束，
                            // 无子 ColoredBox 在宽松高度下会塌缩为 0（验收 B2）
                            ClipOval(
                              child: SizedBox(
                                width: 48,
                                height: 48,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: ColoredBox(color: tertiary),
                                    ),
                                    Expanded(
                                      child: ColoredBox(color: secondary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // 中央 24dp primary 圆心
                            SizedBox(
                              width: 24,
                              height: 24,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: primary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (selected)
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.check,
                        size: 24,
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: selected
                    ? primary
                    : Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
