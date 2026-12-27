// [阅读主题四项设置 | 2026-12-27] shareLayout 修正：共用布局日/夜文字色
// 分别持久化（夜槽键）单元测试
//
// 背景：共用布局（shareLayout=true）应用命名主题时，旧实现只把当前模式
// 的文字颜色写入共用桶，切到夜间后背景换主题夜色、文字色仍是日色 →
// 深底深字看不清。修正后（对齐参考版 ReadStyleResolver：textColor /
// textColorNight 按模式解析，与布局是否共用无关）：
// - save（shareLayout=true）：日值 → 共用桶 + 旧键双写（既有行为不变），
//   夜值 → 'reader_adv_custom_text_color_night' 夜槽键；
// - load（shareLayout=true）：nightCustomTextColor 读夜槽键，缺失回落
//   当前模式值（兼容修正前的共用布局存量数据）；
// - load（shareLayout=false）：nightCustomTextColor 取夜桶值快照（仅供
//   来回切换 shareLayout 时继承夜色），save 不写夜槽键；
// - withThemeStyle：shareLayout 下同时写入日/夜两值（夜未设置继承日，
//   含 0=自动语义）；非共用不动夜值快照；
// - 可选项核对：手动选色（共用布局日/夜双写）后再次应用主题，主题色
//   完整替换手动色——与非共用布局「主题覆盖两桶」的行为一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/screens/reader_config_panel.dart';

void main() {
  const dayColor = 0xFF111111;
  const nightColor = 0xFF222222;

  group('[shareLayout 修正] 共用布局日/夜文字色分别持久化', () {
    test('save（共用）：日值双写共用桶+旧键，夜值写夜槽键', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shareLayout': true,
      });
      final cfg = ReaderAdvancedConfig(
        shareLayout: true,
        customTextColor: dayColor,
        nightCustomTextColor: nightColor,
      );
      await cfg.save(isNight: true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('reader_layout_share_custom_text_color'), dayColor);
      expect(prefs.getInt('reader_adv_custom_text_color'), dayColor);
      expect(prefs.getInt('reader_adv_custom_text_color_night'), nightColor);
    });

    test('load（共用）：customTextColor 恒为共用桶日值，夜值读夜槽键', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shareLayout': true,
        'reader_layout_share_custom_text_color': dayColor,
        'reader_adv_custom_text_color_night': nightColor,
      });
      final night = await ReaderAdvancedConfig.load(isNight: true);
      expect(night.shareLayout, isTrue);
      expect(night.customTextColor, dayColor);
      expect(night.nightCustomTextColor, nightColor);
      final day = await ReaderAdvancedConfig.load(isNight: false);
      expect(day.customTextColor, dayColor);
      expect(day.nightCustomTextColor, nightColor);
    });

    test('load（共用）：夜槽键缺失回落日值（兼容修正前存量数据）', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'shareLayout': true,
        'reader_layout_share_custom_text_color': dayColor,
      });
      final cfg = await ReaderAdvancedConfig.load(isNight: true);
      expect(cfg.customTextColor, dayColor);
      expect(
        cfg.nightCustomTextColor,
        dayColor,
        reason: '存量共用数据只有单色语义，夜值继承日值',
      );
    });

    test('load/save（非共用）：夜值为夜桶快照，save 不写夜槽键', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reader_layout_day_custom_text_color': dayColor,
        'reader_layout_night_custom_text_color': nightColor,
      });
      final cfg = await ReaderAdvancedConfig.load(isNight: false);
      expect(cfg.shareLayout, isFalse);
      expect(cfg.customTextColor, dayColor);
      expect(
        cfg.nightCustomTextColor,
        nightColor,
        reason: '快照仅供来回切换 shareLayout 时继承夜色',
      );
      await cfg.save(isNight: false);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('reader_layout_day_custom_text_color'), dayColor);
      expect(
        prefs.getInt('reader_adv_custom_text_color_night'),
        isNull,
        reason: '非共用持久化走日/夜桶，不写夜槽键',
      );
      expect(
        prefs.getInt('reader_layout_night_custom_text_color'),
        nightColor,
        reason: '夜桶原值不被日值污染',
      );
    });

    test('withThemeStyle：共用写日/夜两值（夜未设置继承日），非共用不动夜值', () {
      const style = ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        textColor: dayColor,
        nightTextColor: nightColor,
      );
      const inheritStyle = ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        textColor: dayColor,
      );
      final shared = ReaderAdvancedConfig(shareLayout: true);
      final applied = shared.withThemeStyle(style);
      expect(applied.customTextColor, dayColor);
      expect(applied.nightCustomTextColor, nightColor);
      final appliedInherit = shared.withThemeStyle(inheritStyle);
      expect(
        appliedInherit.nightCustomTextColor,
        dayColor,
        reason: '夜未设置继承日（effectiveNightTextColor 语义）',
      );
      final plain = ReaderAdvancedConfig(
        shareLayout: false,
        nightCustomTextColor: nightColor,
      );
      final appliedPlain = plain.withThemeStyle(style);
      expect(appliedPlain.customTextColor, dayColor);
      expect(
        appliedPlain.nightCustomTextColor,
        nightColor,
        reason: '非共用夜桶自有值，夜值快照保持不动',
      );
    });

    test('copy：夜值随复制传递', () {
      final cfg = ReaderAdvancedConfig(
        shareLayout: true,
        customTextColor: dayColor,
        nightCustomTextColor: nightColor,
      );
      final copied = cfg.copy();
      expect(copied.customTextColor, dayColor);
      expect(copied.nightCustomTextColor, nightColor);
    });

    test('[可选项核对] 共用布局：手动选色（日/夜双写）后再应用主题 → 主题色完整替换', () async {
      // 手动选色（对话框共用布局语义：日/夜两值同写）→ 落盘
      var manual = ReaderAdvancedConfig(shareLayout: true).copy()
        ..customTextColor = 0xFFAAAAAA
        ..nightCustomTextColor = 0xFFAAAAAA;
      await manual.save(isNight: true);
      // 再次应用主题（内置「预设1」：日文字黑 / 夜文字白）：
      // _applyTheme 共用分支语义 = base（重读落盘值）+ withThemeStyle
      final base = await ReaderAdvancedConfig.load(isNight: true);
      expect(base.customTextColor, 0xFFAAAAAA);
      expect(base.nightCustomTextColor, 0xFFAAAAAA);
      final preset1 = kBuiltInReaderThemes
          .firstWhere((t) => t.id == 'builtin-preset-1')
          .style;
      final applied = base.withThemeStyle(preset1);
      expect(
        applied.customTextColor,
        0xFF000000,
        reason: '日文字色被主题替换（与非共用日桶覆盖一致）',
      );
      expect(
        applied.nightCustomTextColor,
        0xFFFFFFFF,
        reason: '夜文字色被主题替换（与非共用夜桶覆盖一致）',
      );
    });
  });
}