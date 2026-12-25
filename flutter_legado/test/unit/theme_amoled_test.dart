// [R57 方案 A | 2026-12-25] 纯黑深色模式在内置色板路径下的覆盖单测
//
// 背景：默认配色风格（themeStyle='none'）走内置色板路径，此前
// themeAmoled 只传给参数化引擎，导致开关假生效。现两条路径共用
// AMOLED 暗色覆盖（对齐参考版 ThemeEngine.kt:63-64,132-143 后置覆盖），
// 本文件固化覆盖取值、不回归与优先级。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/providers/ui_settings/ui_settings_notifier.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
import 'package:flutter_legado/src/theme/theme_engine_parameterized.dart';

/// 导出全部 47 个 role 值（Md3Roles 未实现 ==，用于逐字段比对）
List<int> _roleValues(Md3Roles r) => [
  r.primary,
  r.onPrimary,
  r.primaryContainer,
  r.onPrimaryContainer,
  r.secondary,
  r.onSecondary,
  r.secondaryContainer,
  r.onSecondaryContainer,
  r.tertiary,
  r.onTertiary,
  r.tertiaryContainer,
  r.onTertiaryContainer,
  r.error,
  r.onError,
  r.errorContainer,
  r.onErrorContainer,
  r.background,
  r.onBackground,
  r.surface,
  r.onSurface,
  r.surfaceVariant,
  r.onSurfaceVariant,
  r.outline,
  r.outlineVariant,
  r.scrim,
  r.inverseSurface,
  r.inverseOnSurface,
  r.inversePrimary,
  r.primaryFixed,
  r.onPrimaryFixed,
  r.primaryFixedDim,
  r.onPrimaryFixedVariant,
  r.secondaryFixed,
  r.onSecondaryFixed,
  r.secondaryFixedDim,
  r.onSecondaryFixedVariant,
  r.tertiaryFixed,
  r.onTertiaryFixed,
  r.tertiaryFixedDim,
  r.onTertiaryFixedVariant,
  r.surfaceDim,
  r.surfaceBright,
  r.surfaceContainerLowest,
  r.surfaceContainerLow,
  r.surfaceContainer,
  r.surfaceContainerHigh,
  r.surfaceContainerHighest,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    uiSettingsListenable.value = const UiSettingsState();
  });

  tearDown(() {
    uiSettingsListenable.value = const UiSettingsState();
  });

  group('内置色板 + 纯黑深色模式（R57 方案 A）', () {
    test('内置色板暗色角色应用 AMOLED 覆盖后背景/表面为纯黑、容器分层深灰', () {
      final amoled = applyAmoledToPalette(Md3Palettes.def, amoled: true);
      expect(amoled.id, 'def__amoled');
      expect(amoled.label, Md3Palettes.def.label);
      expect(amoled.seed, Md3Palettes.def.seed);

      final dark = amoled.dark;
      expect(dark.background, 0xFF000000);
      expect(dark.surface, 0xFF000000);
      expect(dark.surfaceContainerLowest, 0xFF000000);
      expect(dark.surfaceContainerLow, 0xFF0A0A0A);
      expect(dark.surfaceContainer, 0xFF121212);
      expect(dark.surfaceContainerHigh, 0xFF121212);
      // 非覆盖 role 保持内置色板原值
      expect(dark.primary, Md3Palettes.def.dark.primary);
      expect(dark.onSurface, Md3Palettes.def.dark.onSurface);
      expect(
        dark.surfaceContainerHighest,
        Md3Palettes.def.dark.surfaceContainerHighest,
      );
    });

    test('全部 13 套内置色板在 AMOLED 下使用同一套覆盖取值', () {
      for (final p in Md3Palettes.all) {
        final amoled = applyAmoledToPalette(p, amoled: true);
        expect(
          amoled.dark.background,
          0xFF000000,
          reason: '${p.id} background',
        );
        expect(amoled.dark.surface, 0xFF000000, reason: '${p.id} surface');
        expect(
          amoled.dark.surfaceContainerLowest,
          0xFF000000,
          reason: '${p.id} surfaceContainerLowest',
        );
        expect(
          amoled.dark.surfaceContainerLow,
          0xFF0A0A0A,
          reason: '${p.id} surfaceContainerLow',
        );
        expect(
          amoled.dark.surfaceContainer,
          0xFF121212,
          reason: '${p.id} surfaceContainer',
        );
        expect(
          amoled.dark.surfaceContainerHigh,
          0xFF121212,
          reason: '${p.id} surfaceContainerHigh',
        );
      }
    });

    test('关闭纯黑时不改变内置色板深色（不回归）', () {
      for (final p in Md3Palettes.all) {
        final same = applyAmoledToPalette(p, amoled: false);
        expect(identical(same, p), isTrue, reason: '${p.id} 应原样返回');
        expect(same.dark.surface, p.dark.surface);
        expect(same.dark.background, p.dark.background);
        expect(same.dark.surfaceContainerLow, p.dark.surfaceContainerLow);
        expect(
          md3DarkScheme(same),
          equals(md3DarkScheme(p)),
          reason: '${p.id} 暗色 ColorScheme 不回归',
        );
      }
      // 默认 def 深色底仍为 D9 锚点 #101418（非纯黑）
      expect(Md3Palettes.def.dark.surface, 0xFF101418);
    });

    test('亮色角色不受纯黑深色模式影响', () {
      for (final p in Md3Palettes.all) {
        final amoled = applyAmoledToPalette(p, amoled: true);
        expect(
          identical(amoled.light, p.light),
          isTrue,
          reason: '${p.id} light',
        );
        expect(
          md3LightScheme(amoled),
          equals(md3LightScheme(p)),
          reason: '${p.id} 亮色 ColorScheme 不变',
        );
      }
    });

    test('接入 AppTheme：深色页面/卡片/弹窗容器为纯黑与深灰', () {
      final amoled = applyAmoledToPalette(Md3Palettes.def, amoled: true);
      final theme = AppTheme.palette(
        brightness: Brightness.dark,
        palette: amoled,
      );
      expect(theme.colorScheme.surface, const Color(0xFF000000));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(theme.appBarTheme.backgroundColor, const Color(0xFF000000));
      expect(theme.cardTheme.color, const Color(0xFF0A0A0A));
      expect(theme.dialogTheme.backgroundColor, const Color(0xFF121212));
      expect(theme.navigationBarTheme.backgroundColor, const Color(0xFF121212));
    });

    test('优先级不变：显式自定义夜间背景色仍覆盖纯黑背景', () {
      final amoled = applyAmoledToPalette(Md3Palettes.def, amoled: true);
      final theme = AppTheme.palette(
        brightness: Brightness.dark,
        palette: amoled,
        background: const Color(0xFF223344),
      );
      expect(theme.scaffoldBackgroundColor, const Color(0xFF223344));
      expect(theme.colorScheme.surface, const Color(0xFF223344));
      // 未被自定义四色覆写的容器仍走 AMOLED 覆盖
      expect(theme.cardTheme.color, const Color(0xFF0A0A0A));
    });
  });

  group('参数化路径行为不变（复用同一覆盖）', () {
    const seed = 0xFF6750A4;

    test('amoledDark=true 暗色覆盖取值与旧实现一致', () {
      final roles = buildParameterizedRoles(
        style: 'tonalSpot',
        seed: seed,
        contrastLevel: 0,
        amoledDark: true,
      );
      expect(roles.dark.background, 0xFF000000);
      expect(roles.dark.surface, 0xFF000000);
      expect(roles.dark.surfaceContainerLowest, 0xFF000000);
      expect(roles.dark.surfaceContainerLow, 0xFF0A0A0A);
      expect(roles.dark.surfaceContainer, 0xFF121212);
      expect(roles.dark.surfaceContainerHigh, 0xFF121212);
    });

    test('amoledDark=false 与 true 仅覆盖 6 个 role，其余一致；亮色恒不一致', () {
      final off = buildParameterizedRoles(
        style: 'tonalSpot',
        seed: seed,
        contrastLevel: 0,
        amoledDark: false,
      );
      final on = buildParameterizedRoles(
        style: 'tonalSpot',
        seed: seed,
        contrastLevel: 0,
        amoledDark: true,
      );
      expect(identical(on.light, off.light), isFalse);
      // 亮色取值完全一致
      expect(on.light.background, off.light.background);
      expect(on.light.surface, off.light.surface);
      expect(on.light.surfaceContainerLow, off.light.surfaceContainerLow);
      expect(on.light.surfaceContainerHigh, off.light.surfaceContainerHigh);
      // 暗色仅覆盖 6 个 role，其余保留原值
      expect(on.dark.primary, off.dark.primary);
      expect(on.dark.onSurface, off.dark.onSurface);
      expect(on.dark.surfaceDim, off.dark.surfaceDim);
      expect(on.dark.surfaceContainerHighest, off.dark.surfaceContainerHighest);
      // 参数化路径与内置色板路径共用同一覆盖函数（逐 role 全量比对）
      expect(
        _roleValues(applyAmoledOverride(off.dark, amoled: true)),
        equals(_roleValues(on.dark)),
      );
      expect(
        identical(applyAmoledOverride(off.dark, amoled: false), off.dark),
        isTrue,
      );
    });
  });
}
