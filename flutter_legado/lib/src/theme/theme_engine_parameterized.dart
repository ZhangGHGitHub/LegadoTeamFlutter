library;

import 'package:flutter/material.dart' show Color;
import 'package:material_color_utilities/material_color_utilities.dart';

import 'md3_colors.dart';

/// [UI_SYNC_REFACTOR S4] 主题引擎参数化（对齐参考仓 ThemeEngine：
/// paletteStyle 9 档 + contrastLevel + isAmoled）
///
/// 参考链路：Custom 模式 customSeedColor → materialkolor 按 PaletteStyle
/// 生成全 scheme（Spec2021/2025）。Dart material_color_utilities 0.13
/// 提供 9 个 Scheme* 类（sourceColorHct/isDark/contrastLevel）——
/// **2025 spec 为 Kotlin materialkolor 独有，Dart 无对应实现**（登记差异，
/// materialVersion 设置暂映射 2021 spec）。

/// paletteStyle 档位（对齐参考 ThemeResolver.resolvePaletteStyle）
const List<String> kPaletteStyles = [
  'tonalSpot',
  'neutral',
  'vibrant',
  'expressive',
  'fidelity',
  'content',
  'rainbow',
  'fruitSalad',
  'monochrome',
];

/// 按参数生成明暗两套角色（seed=调色板锚点或自定义主色）
/// [contrastLevel] 0.0(Default)/0.5(Medium)/1.0(High)
({Md3Roles light, Md3Roles dark}) buildParameterizedRoles({
  required String style,
  required int seed,
  required double contrastLevel,
  bool amoledDark = false,
}) {
  final hct = Hct.fromInt(seed);
  DynamicScheme schemeFor(bool isDark) {
    switch (style) {
      case 'neutral':
        return SchemeNeutral(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'vibrant':
        return SchemeVibrant(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'expressive':
        return SchemeExpressive(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'fidelity':
        return SchemeFidelity(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'content':
        return SchemeContent(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'rainbow':
        return SchemeRainbow(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'fruitSalad':
        return SchemeFruitSalad(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'monochrome':
        return SchemeMonochrome(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
      case 'tonalSpot':
      default:
        return SchemeTonalSpot(
            sourceColorHct: hct, isDark: isDark, contrastLevel: contrastLevel);
    }
  }

  final light = _rolesFrom(schemeFor(false), false, amoledDark);
  final dark = _rolesFrom(schemeFor(true), true, amoledDark);
  return (light: light, dark: dark);
}

/// DynamicScheme → Md3Roles（ARGB int 映射；AMOLED 暗色纯黑覆写）
Md3Roles _rolesFrom(DynamicScheme scheme, bool isDark, bool amoledDark) {
  int argb(Color c) => c.toARGB32();
  final roles = Md3Roles(
    primary: argb(Color(scheme.primary)),
    onPrimary: argb(Color(scheme.onPrimary)),
    primaryContainer: argb(Color(scheme.primaryContainer)),
    onPrimaryContainer: argb(Color(scheme.onPrimaryContainer)),
    secondary: argb(Color(scheme.secondary)),
    onSecondary: argb(Color(scheme.onSecondary)),
    secondaryContainer: argb(Color(scheme.secondaryContainer)),
    onSecondaryContainer: argb(Color(scheme.onSecondaryContainer)),
    tertiary: argb(Color(scheme.tertiary)),
    onTertiary: argb(Color(scheme.onTertiary)),
    tertiaryContainer: argb(Color(scheme.tertiaryContainer)),
    onTertiaryContainer: argb(Color(scheme.onTertiaryContainer)),
    error: argb(Color(scheme.error)),
    onError: argb(Color(scheme.onError)),
    errorContainer: argb(Color(scheme.errorContainer)),
    onErrorContainer: argb(Color(scheme.onErrorContainer)),
    background: argb(Color(scheme.background)),
    onBackground: argb(Color(scheme.onBackground)),
    surface: argb(Color(scheme.surface)),
    onSurface: argb(Color(scheme.onSurface)),
    surfaceVariant: argb(Color(scheme.surfaceVariant)),
    onSurfaceVariant: argb(Color(scheme.onSurfaceVariant)),
    outline: argb(Color(scheme.outline)),
    outlineVariant: argb(Color(scheme.outlineVariant)),
    scrim: argb(Color(scheme.scrim)),
    inverseSurface: argb(Color(scheme.inverseSurface)),
    inverseOnSurface: argb(Color(scheme.inverseOnSurface)),
    inversePrimary: argb(Color(scheme.inversePrimary)),
    primaryFixed: argb(Color(scheme.primaryFixed)),
    onPrimaryFixed: argb(Color(scheme.onPrimaryFixed)),
    primaryFixedDim: argb(Color(scheme.primaryFixedDim)),
    onPrimaryFixedVariant: argb(Color(scheme.onPrimaryFixedVariant)),
    secondaryFixed: argb(Color(scheme.secondaryFixed)),
    onSecondaryFixed: argb(Color(scheme.onSecondaryFixed)),
    secondaryFixedDim: argb(Color(scheme.secondaryFixedDim)),
    onSecondaryFixedVariant: argb(Color(scheme.onSecondaryFixedVariant)),
    tertiaryFixed: argb(Color(scheme.tertiaryFixed)),
    onTertiaryFixed: argb(Color(scheme.onTertiaryFixed)),
    tertiaryFixedDim: argb(Color(scheme.tertiaryFixedDim)),
    onTertiaryFixedVariant: argb(Color(scheme.onTertiaryFixedVariant)),
    surfaceDim: argb(Color(scheme.surfaceDim)),
    surfaceBright: argb(Color(scheme.surfaceBright)),
    surfaceContainerLowest: argb(Color(scheme.surfaceContainerLowest)),
    surfaceContainerLow: argb(Color(scheme.surfaceContainerLow)),
    surfaceContainer: argb(Color(scheme.surfaceContainer)),
    surfaceContainerHigh: argb(Color(scheme.surfaceContainerHigh)),
    surfaceContainerHighest: argb(Color(scheme.surfaceContainerHighest)),
  );
  return applyAmoledOverride(roles, amoled: amoledDark && isDark);
}

/// AMOLED 暗色纯黑覆盖取值（参数化路径与内置色板路径共用，对齐参考版
/// ThemeEngine.kt:132-143：surface/background 纯黑、容器分层深灰）。
/// background / surface / surfaceContainerLowest 共用纯黑
const int kAmoledBackground = 0xFF000000;
const int kAmoledSurfaceContainerLow = 0xFF0A0A0A;
const int kAmoledSurfaceContainer = 0xFF121212;
const int kAmoledSurfaceContainerHigh = 0xFF121212;

/// 暗色角色 AMOLED 覆盖：仅替换背景/表面/卡片容器 6 个 role，其余原样保留。
///
/// 参数化角色与内置色板角色共用本函数，保证两条路径取值一致。
Md3Roles amoledDarkRoles(Md3Roles roles) => Md3Roles(
  primary: roles.primary,
  onPrimary: roles.onPrimary,
  primaryContainer: roles.primaryContainer,
  onPrimaryContainer: roles.onPrimaryContainer,
  secondary: roles.secondary,
  onSecondary: roles.onSecondary,
  secondaryContainer: roles.secondaryContainer,
  onSecondaryContainer: roles.onSecondaryContainer,
  tertiary: roles.tertiary,
  onTertiary: roles.onTertiary,
  tertiaryContainer: roles.tertiaryContainer,
  onTertiaryContainer: roles.onTertiaryContainer,
  error: roles.error,
  onError: roles.onError,
  errorContainer: roles.errorContainer,
  onErrorContainer: roles.onErrorContainer,
  background: kAmoledBackground,
  onBackground: roles.onBackground,
  surface: kAmoledBackground,
  onSurface: roles.onSurface,
  surfaceVariant: roles.surfaceVariant,
  onSurfaceVariant: roles.onSurfaceVariant,
  outline: roles.outline,
  outlineVariant: roles.outlineVariant,
  scrim: roles.scrim,
  inverseSurface: roles.inverseSurface,
  inverseOnSurface: roles.inverseOnSurface,
  inversePrimary: roles.inversePrimary,
  primaryFixed: roles.primaryFixed,
  onPrimaryFixed: roles.onPrimaryFixed,
  primaryFixedDim: roles.primaryFixedDim,
  onPrimaryFixedVariant: roles.onPrimaryFixedVariant,
  secondaryFixed: roles.secondaryFixed,
  onSecondaryFixed: roles.onSecondaryFixed,
  secondaryFixedDim: roles.secondaryFixedDim,
  onSecondaryFixedVariant: roles.onSecondaryFixedVariant,
  tertiaryFixed: roles.tertiaryFixed,
  onTertiaryFixed: roles.onTertiaryFixed,
  tertiaryFixedDim: roles.tertiaryFixedDim,
  onTertiaryFixedVariant: roles.onTertiaryFixedVariant,
  surfaceDim: roles.surfaceDim,
  surfaceBright: roles.surfaceBright,
  surfaceContainerLowest: kAmoledBackground,
  surfaceContainerLow: kAmoledSurfaceContainerLow,
  surfaceContainer: kAmoledSurfaceContainer,
  surfaceContainerHigh: kAmoledSurfaceContainerHigh,
  surfaceContainerHighest: roles.surfaceContainerHighest,
);

/// 按开关决定是否应用暗色 AMOLED 覆盖（仅暗色角色调用）。
Md3Roles applyAmoledOverride(Md3Roles roles, {required bool amoled}) =>
    amoled ? amoledDarkRoles(roles) : roles;

/// 给内置调色板套用纯黑深色覆盖（R57 方案 A）：亮色角色原样保留，仅暗色
/// 角色走 [amoledDarkRoles]。id 追加 `__amoled` 后缀便于区分/诊断。
///
/// 优先级说明：本函数只是配色解析后的后置覆盖（对齐参考版 ThemeEngine），
/// 调用方随后仍按既有规则让显式自定义四色（themeColors.backgroundNight 等）
/// 覆盖 palette，优先级不变。
Md3Palette applyAmoledToPalette(Md3Palette palette, {required bool amoled}) {
  if (!amoled) return palette;
  return Md3Palette(
    id: '${palette.id}__amoled',
    label: palette.label,
    seed: palette.seed,
    light: palette.light,
    dark: amoledDarkRoles(palette.dark),
  );
}
