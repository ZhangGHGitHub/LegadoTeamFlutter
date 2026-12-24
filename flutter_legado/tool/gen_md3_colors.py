# -*- coding: utf-8 -*-
"""md3_colors.dart 生成器（Batch 0 / P1-5 可复现数据源）

从参考仓库 HapeLee/legado-with-MD3 的 res/values/colors.xml 与
values-night/colors.xml 解析 12 套主题 × 47 个 M3 tonal role（亮/暗配对），
再附加我方默认套 def，生成 flutter_legado/lib/src/theme/md3_colors.dart。

用途：
  1. 数据来源与版本追溯（生成头注释固化 commit sha）；
  2. 参考仓库更新后可重新生成并经 md3_palette_test.dart 校验。

用法（需先取得参考仓库 colors.xml / colors_night.xml，UI_MD3_PLAN.md 第五节）：
  python tool/gen_md3_colors.py <colors.xml> <colors_night.xml>

注意：本脚本读取参考仓库原始资源，生成物已固化进版本库；
     `.tmp_net/` 研究产物清理后仍可按此脚本说明重新取数再生成。
     修改本文件请改走生成器，并同步更新 test/unit/md3_palette_test.dart 锚点。
"""
import re
import sys

# 亮/暗合并后输出顺序（与 Material 3 规范 role 集一致，47 个）
ROLE_ORDER = [
    'primary', 'onPrimary', 'primaryContainer', 'onPrimaryContainer',
    'secondary', 'onSecondary', 'secondaryContainer', 'onSecondaryContainer',
    'tertiary', 'onTertiary', 'tertiaryContainer', 'onTertiaryContainer',
    'error', 'onError', 'errorContainer', 'onErrorContainer',
    'background', 'onBackground',
    'surface', 'onSurface', 'surfaceVariant', 'onSurfaceVariant',
    'outline', 'outlineVariant', 'scrim',
    'inverseSurface', 'inverseOnSurface', 'inversePrimary',
    'primaryFixed', 'onPrimaryFixed', 'primaryFixedDim', 'onPrimaryFixedVariant',
    'secondaryFixed', 'onSecondaryFixed', 'secondaryFixedDim', 'onSecondaryFixedVariant',
    'tertiaryFixed', 'onTertiaryFixed', 'tertiaryFixedDim', 'onTertiaryFixedVariant',
    'surfaceDim', 'surfaceBright',
    'surfaceContainerLowest', 'surfaceContainerLow',
    'surfaceContainer', 'surfaceContainerHigh', 'surfaceContainerHighest',
]

# 调色板定义清单（id, 中文显示名, label 行尾注释）；按源文件定义顺序输出，
# 展示顺序另见 ALL_ORDER。
PALETTES = [
    ('wh', '黑白', ' // [队列⑦a A2] 对齐参考 zh 名（values-zh-rCN/arrays.xml:160-175，3 WH）'),
    ('gr', '草野', ' // [队列⑦a A2] 对齐参考 zh 名（1 GR）'),
    ('lemon', '柠檬', ''),
    ('koharu', '春', ' // [队列⑦a A2] 对齐参考 zh 名（8 Koharu）'),
    ('yuuka', '千禧年', ' // [队列⑦a A2] 对齐参考 zh 名（9 Yuuka）'),
    ('phoebe', '隐海修会', ' // [队列⑦a A2] 对齐参考 zh 名（10 Phoebe）'),
    ('sora', '晴空', ' // [队列⑦a A2] 对齐参考 zh 名（5 Sora）'),
    ('august', '八月', ''),
    ('carlotta', '新浪潮', ' // [队列⑦a A2] 对齐参考 zh 名（7 Carlotta）'),
    ('mujika', '乐队', ' // [队列⑦a A2] 对齐参考 zh 名（11 Mujika）'),
    ('elink', '电子书', ' // [队列⑦a A2] 对齐参考 zh 名（4 Elink）'),
    ('transparent', '透明', ''),
]

# 主题选择器展示顺序（参考 14 模式相对位置 + def 收尾）
ALL_ORDER = [
    'gr', 'lemon', 'wh', 'elink', 'sora', 'august',
    'carlotta', 'koharu', 'yuuka', 'phoebe', 'mujika', 'transparent',
    'def',
]

# 我方默认套 def：kazusa 默认调色板源码色值 + D9 暗色底色对齐
# （R55 ③ 起 label 对齐参考版 3.26.19 第 12 项「自定义」）
DEF_BLOCK = """  // [阶段D 2.0.270] 默认调色板「自定义」：对齐 kazusa「默认」调色板源码色值
  // （APK defaultData/themeConfig.json 原文，零采样）：
  //   亮色：primary #795548 / accent #E53935 / background #F5F5F5 /
  //         bottomBackground #EEEEEE
  //   暗色（kazusa「黑白」套）：primary #303030 / accent #E0E0E0 /
  //         background #424242 / bottomBackground #424242
  // 锚点映射（MD3 语义）：accent → secondary 槽（本库自定义主题链
  // accent→secondary/surfaceTint，legacy colorAccent 同槽）；
  // background → surface；bottomBackground → surfaceContainer（app_theme
  // tabBarBg 槽）；tertiary 取 primary 同族暖金棕（无参考槽位，推导值）。
  // 暗色「黑白」accent #E0E0E0 明度≈surface 同调（黑白套本无对比强调色），
  // 暗色 secondary 按 M3 tonal 语义取 primary 同族 #D9CFCE 保持整套协调。
  // [D9 2026-09-23] 暗色背景底色对齐参考版（裁决「按参考版取值」）：
  // 参考默认「动态取色」深色为 Material You 壁纸取色运行时值
  // （ThemeEngine.kt:88-90 → resolveDynamicColorScheme:103-111 →
  // dynamicDarkColorScheme，非源码常量），像素依据 RECAPTURE_20260921 §1：
  //   页面背景 (540,450) rgb(16,20,24) = #101418 → surface/background/
  //   surfaceDim（surfaceDim==surface 遵参考引擎暗色约定，
  //   GRColorScheme.kt:77-79,101）；
  //   分段控件未选中 (278,618,1742) rgb(29,32,36) = #1D2024 → sCL
  //   （槽位经 RECAPTURE §2/§3 确认为 surfaceContainerLow）。
  // 无参考采样值者保持原值不推外（sC/sCH/sCHH/surfaceBright/sCLowest，
  // 登记后续跟进）；kazusa 黑白套 #424242 暗底锚点自此被 D9 取代。
  static const def = Md3Palette(
    id: 'def',
    label: '自定义',
    seed: 0xFF795548,
    light: Md3Roles(
      primary: 0xFF795548,
      onPrimary: 0xFFFFFFFF,
      primaryContainer: 0xFFFADAD3,
      onPrimaryContainer: 0xFF4A1E15,
      secondary: 0xFFE53935,
      onSecondary: 0xFFFFFFFF,
      secondaryContainer: 0xFFFFDAD6,
      onSecondaryContainer: 0xFF410002,
      tertiary: 0xFF7A5A28,
      onTertiary: 0xFFFFFFFF,
      tertiaryContainer: 0xFFFFE0B8,
      onTertiaryContainer: 0xFF583D11,
      error: 0xFFBA1A1A,
      onError: 0xFFFFFFFF,
      errorContainer: 0xFFFFDAD6,
      onErrorContainer: 0xFF93000A,
      background: 0xFFF5F5F5,
      onBackground: 0xFF1D1D1D,
      surface: 0xFFF5F5F5,
      onSurface: 0xFF1D1D1D,
      surfaceVariant: 0xFFEAD7D2,
      onSurfaceVariant: 0xFF53433E,
      outline: 0xFF87736D,
      outlineVariant: 0xFFD8C4BE,
      scrim: 0xFF000000,
      inverseSurface: 0xFF333131,
      inverseOnSurface: 0xFFF6F1F0,
      inversePrimary: 0xFFFFB4A8,
      primaryFixed: 0xFFFADAD3,
      onPrimaryFixed: 0xFF37130A,
      primaryFixedDim: 0xFFFFB4A8,
      onPrimaryFixedVariant: 0xFF7A1F13,
      secondaryFixed: 0xFFFFDAD6,
      onSecondaryFixed: 0xFF410002,
      secondaryFixedDim: 0xFFFFB4AB,
      onSecondaryFixedVariant: 0xFF7F0003,
      tertiaryFixed: 0xFFFFE0B8,
      onTertiaryFixed: 0xFF372700,
      tertiaryFixedDim: 0xFFF0C98D,
      onTertiaryFixedVariant: 0xFF684613,
      surfaceDim: 0xFFE6D5D0,
      surfaceBright: 0xFFF5F5F5,
      surfaceContainerLowest: 0xFFFFFFFF,
      surfaceContainerLow: 0xFFF0F0F0,
      surfaceContainer: 0xFFEEEEEE,
      surfaceContainerHigh: 0xFFE8E8E8,
      surfaceContainerHighest: 0xFFE2E2E2,
    ),
    dark: Md3Roles(
      primary: 0xFFD9CFCE,
      onPrimary: 0xFF47312C,
      primaryContainer: 0xFF5F443E,
      onPrimaryContainer: 0xFFFADAD3,
      secondary: 0xFFE2C7C4,
      onSecondary: 0xFF562018,
      secondaryContainer: 0xFF803A32,
      onSecondaryContainer: 0xFFFFDAD6,
      tertiary: 0xFFEFBC8D,
      onTertiary: 0xFF482D00,
      tertiaryContainer: 0xFF684613,
      onTertiaryContainer: 0xFFFFE0B8,
      error: 0xFFFFB4AB,
      onError: 0xFF690005,
      errorContainer: 0xFF93000A,
      onErrorContainer: 0xFFFFDAD6,
      background: 0xFF101418, // D9：参考版动态取色深色底（见上方 D9 注释块）
      onBackground: 0xFFEDE6E4,
      surface: 0xFF101418, // D9：页面背景底色
      onSurface: 0xFFEDE6E4,
      surfaceVariant: 0xFF53433E,
      onSurfaceVariant: 0xFFD8C4BE,
      outline: 0xFFA08C87,
      outlineVariant: 0xFF53433E,
      scrim: 0xFF000000,
      inverseSurface: 0xFFEDE6E4,
      inverseOnSurface: 0xFF333131,
      inversePrimary: 0xFF795548,
      primaryFixed: 0xFFFADAD3,
      onPrimaryFixed: 0xFF37130A,
      primaryFixedDim: 0xFFFFB4A8,
      onPrimaryFixedVariant: 0xFF7A1F13,
      secondaryFixed: 0xFFFFDAD6,
      onSecondaryFixed: 0xFF410002,
      secondaryFixedDim: 0xFFFFB4AB,
      onSecondaryFixedVariant: 0xFF7F0003,
      tertiaryFixed: 0xFFFFE0B8,
      onTertiaryFixed: 0xFF372700,
      tertiaryFixedDim: 0xFFF0C98D,
      onTertiaryFixedVariant: 0xFF684613,
      surfaceDim: 0xFF101418, // D9：遵参考引擎暗色约定 surfaceDim==surface
      surfaceBright: 0xFF6A6A6A,
      surfaceContainerLowest: 0xFF343434,
      surfaceContainerLow: 0xFF1D2024, // D9：参考版分段未选中底（sCL 槽）
      surfaceContainer: 0xFF4E4E4E,
      surfaceContainerHigh: 0xFF595959,
      surfaceContainerHighest: 0xFF646464,
    ),
  );
"""

SOURCE_COMMIT = '6dc297221a22e532354810fb2804592dd08e5a9d'


def parse_colors(path):
    text = open(path, encoding='utf-8').read()
    return {
        m.group(1): m.group(2)
        for m in re.finditer(r'<color name="([^"]+)">(#[0-9A-Fa-f]+)</color>', text)
    }


def to_argb(hexs):
    h = hexs.lstrip('#')
    if len(h) == 6:
        h = 'FF' + h
    return '0x' + h.upper()


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(1)
    light = parse_colors(sys.argv[1])
    night = parse_colors(sys.argv[2])

    lines = []
    w = lines.append
    w('// 由 tool/gen_md3_colors.py 从参考仓库资源生成（Batch 0 / P1-5）')
    w('// 来源：HapeLee/legado-with-MD3@%s' % SOURCE_COMMIT)
    w('//       app/src/main/res/values/colors.xml + values-night/colors.xml')
    w('// 每套 47 个 M3 tonal role（亮/暗配对），role 值逐字拷贝自参考仓库（非重推导）；')
    w('// transparent 主题缺 surfaceContainerLow，按其 surface（全透明）回补。')
    w('// 修改本文件请改走生成器，并同步更新 test/unit/md3_palette_test.dart 锚点。')
    w('')
    w("import 'package:flutter/material.dart';")
    w('')
    w('/// 一套调色板单个亮度下的 47 个 M3 tonal role（ARGB int）')
    w('class Md3Roles {')
    for role in ROLE_ORDER:
        w('  final int %s;' % role)
    w('')
    w('  const Md3Roles({')
    for role in ROLE_ORDER:
        w('    required this.%s,' % role)
    w('  });')
    w('}')
    w('')
    w('/// 一套内置 MD3 调色板：亮/暗 tonal 配对 + 来源锚点')
    w('class Md3Palette {')
    w('  /// 调色板标识（SharedPreferences paletteId 存储值）')
    w('  final String id;')
    w('')
    w('  /// 中文显示名（主题选择器用）')
    w('  final String label;')
    w('')
    w('  /// seed 锚点：参考仓库该主题亮色 colorPrimary（用于溯源，非重推导种子）')
    w('  final int seed;')
    w('')
    w('  final Md3Roles light;')
    w('  final Md3Roles dark;')
    w('')
    w('  const Md3Palette({')
    w('    required this.id,')
    w('    required this.label,')
    w('    required this.seed,')
    w('    required this.light,')
    w('    required this.dark,')
    w('  });')
    w('}')
    w('')
    w('/// 13 套内置 MD3 调色板（阶段D 2.0.270 起默认 def「自定义」，对齐 kazusa')
    w('/// 「默认」调色板源码色值；原 12 套含 WH 黑白保留可切换）')
    w('abstract final class Md3Palettes {')
    for pid, label, comment in PALETTES:
        pre = pid + '_theme_'
        seed = to_argb(light[pre + 'primary'])
        w('  static const %s = Md3Palette(' % pid)
        w("    id: '%s'," % pid)
        w("    label: '%s',%s" % (label, comment))
        w('    seed: %s,' % seed)
        for mode, src in (('light', light), ('dark', night)):
            w('    %s: Md3Roles(' % mode)
            for role in ROLE_ORDER:
                key = pre + role
                if key in src:
                    value = to_argb(src[key])
                elif pid == 'transparent' and role == 'surfaceContainerLow':
                    value = to_argb(src[pre + 'surface'])
                    w('      // transparent 原资源缺此项，按 surface 回补')
                else:
                    raise SystemExit('缺失 role: %s' % key)
                w('      %s: %s,' % (role, value))
            w('    ),')
        w('  );')
        w('')
    lines.extend(DEF_BLOCK.rstrip('\n').split('\n'))
    w('')
    w('  /// 默认调色板（阶段D 2.0.270 起为「自定义」def；原 WH 黑白保留可切换）')
    w("  static const String defaultId = 'def';")
    w('')
    w('  /// 全部内置调色板（顺序即主题选择器展示顺序；def 为第 13 套收尾）')
    w('  ///')
    w('  /// [队列⑦a A2] 按参考 14 模式（ThemeResolver.kt "0"-"13"）的相对顺序插入')
    w('  /// 我方 13 套：gr(1)、lemon(2)、wh(3)、elink(4)、sora(5)、august(6)、')
    w('  /// carlotta(7)、koharu(8)、yuuka(9)、phoebe(10)、mujika(11)、')
    w('  /// transparent(13)；参考 0「动态取色」与 12「自定义」为功能项（非调色板），')
    w('  /// [R55 ④] 动态取色已在外观页预设行首位接通；def 为我方默认套，')
    w('  /// 参考 12 位「自定义」命名对齐后置于末尾（参考 0 位是取色功能，不占用）。')
    w('  static const List<Md3Palette> all = [')
    for pid in ALL_ORDER:
        w('    %s,' % pid)
    w('  ];')
    w('')
    w('  /// 按 id 取调色板；未知 id 回退默认 def（回滚路径，UI_MD3_PLAN.md 第九节）')
    w('  static Md3Palette byId(String id) =>')
    w("      all.firstWhere((p) => p.id == id, orElse: () => def);")
    w('}')
    w('')
    w('/// ColorScheme 构建：跳过 background/onBackground/surfaceVariant 三个')
    w('/// 已废弃参数（数据保留在 [Md3Roles] 供校验，scheme 由 surface 系派生）。')
    w('ColorScheme md3LightScheme(Md3Palette p) => ColorScheme(')
    w('  brightness: Brightness.light,')
    _emit_scheme(lines, 'p.light.')
    w(');')
    w('')
    w('/// 暗色 ColorScheme（着色暗面，非纯黑；UI_MD3_PLAN.md 第三节）')
    w('ColorScheme md3DarkScheme(Md3Palette p) => ColorScheme(')
    w('  brightness: Brightness.dark,')
    _emit_scheme(lines, 'p.dark.')
    w(');')

    out = '\n'.join(lines) + '\n'
    target = 'lib/src/theme/md3_colors.dart'
    with open(target, 'w', encoding='utf-8', newline='\n') as f:
        f.write(out)
    print('生成完成:', target, '(%d 行)' % (out.count('\n') + 1))


def _emit_scheme(lines, prefix):
    w = lines.append
    # XML role 名 → ColorScheme 参数名（inverseOnSurface → onInverseSurface）
    param_names = {'inverseOnSurface': 'onInverseSurface'}
    scheme_roles = [r for r in ROLE_ORDER
                    if r not in ('background', 'onBackground', 'surfaceVariant')]
    for role in scheme_roles:
        param = param_names.get(role, role)
        w('  %s: Color(%s%s),' % (param, prefix, role))


if __name__ == '__main__':
    main()
