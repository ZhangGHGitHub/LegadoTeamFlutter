// [阅读主题四项设置 | 2026-12-27] 第一项「日夜双色背景」+ 第四项
// 「深色状态栏图标」：模型层单元测试
//
// 覆盖（对齐 docs/RESEARCH_READER_THEME_SETTINGS_20261227.md 验收口径）：
// - 新字段（nightBackgroundColor/nightTextColor/darkStatusIcon/
//   darkStatusIconNight/bgAlpha 预留）序列化往返保真——保存/备份/导出/
//   分享/导入链路共用同一编解码；
// - 旧格式（v1，单背景色时代）主题导入迁移：夜间字段缺失 → 生效值继承
//   日间（显示效果与单色时代完全一致）；
// - 内置主题夜间颜色逐份对照参考版 `assets/defaultData/readConfig.json`；
// - 按日夜模式解析背景色/状态栏图标（参考版 ReadStyleResolver
//   currentBackground / curStatusIconDark 语义）；
// - bgAlpha 预留字段取值域收敛（0–100，参考版 ReadBookConfig.kt 同语义）；
// - 备份忽略清单登记主题背景通道键（reader_bg_follow_theme）。
import 'package:flutter/material.dart' show Brightness, Color;
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';

void main() {
  group('日夜双色新字段（第一项/第四项）', () {
    test('新字段 JSON 往返保真（保存/导出/导入同一编解码）', () {
      const style = ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        nightBackgroundColor: 0xFF123456,
        textColor: 0xFF3E3D3B,
        nightTextColor: 0xFFADADAD,
        darkStatusIcon: false,
        darkStatusIconNight: true,
        bgAlpha: 80,
      );
      const theme = ReaderTheme(id: 't1', name: '双色', style: style);

      final encoded = ReaderThemeCodec.encode(theme);
      final decoded = ReaderThemeCodec.decodeAll(encoded).single;

      expect(decoded.style, style);
      expect(decoded.style.nightBackgroundColor, 0xFF123456);
      expect(decoded.style.nightTextColor, 0xFFADADAD);
      expect(decoded.style.darkStatusIcon, isFalse);
      expect(decoded.style.darkStatusIconNight, isTrue);
      expect(decoded.style.bgAlpha, 80);
    });

    test('toJson 恒写新字段；夜间未设置导出为 null', () {
      const single = ReaderThemeStyle(
        backgroundColor: 0xFFDDC090,
        textColor: 0xFF3E3422,
      );
      final json = single.toJson();
      expect(json.containsKey('nightBackgroundColor'), isTrue);
      expect(json['nightBackgroundColor'], isNull);
      expect(json.containsKey('nightTextColor'), isTrue);
      expect(json['nightTextColor'], isNull);
      // 参考版/上游默认：日 = 深色图标、夜 = 浅色图标
      expect(json['darkStatusIcon'], isTrue);
      expect(json['darkStatusIconNight'], isFalse);
      // 背景透明度预留字段默认 100（不透明）
      expect(json['bgAlpha'], 100);
    });

    test('旧格式 v1 导入：夜间字段缺失 → 生效值继承日间（迁移，显示不变）', () {
      const v1 =
          '{"type":"legado.readerTheme","schema":1,"name":"旧主题",'
          '"style":{"fontSize":20.0,"backgroundColor":"#FFDDC090",'
          '"textColor":"#FF3E3422"}}';
      final theme = ReaderThemeCodec.decodeAll(v1).single;

      expect(theme.style.nightBackgroundColor, isNull);
      expect(theme.style.nightTextColor, isNull);
      expect(theme.style.effectiveNightBackgroundColor, 0xFFDDC090);
      expect(theme.style.effectiveNightTextColor, 0xFF3E3422);
      // 显示效果不变：日/夜模式解析出同一背景色
      expect(
        theme.style.backgroundColorFor(Brightness.light),
        theme.style.backgroundColorFor(Brightness.dark),
      );
      expect(
        theme.style.backgroundColorFor(Brightness.dark),
        const Color(0xFFDDC090),
      );
      // 状态栏图标按参考版/上游默认回落
      expect(theme.style.darkStatusIcon, isTrue);
      expect(theme.style.darkStatusIconNight, isFalse);
      expect(theme.style.bgAlpha, 100);
    });

    test('backgroundColorFor / statusIconDarkFor 按日夜模式取值', () {
      const style = ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        nightBackgroundColor: 0xFF000000,
        textColor: 0xFF3E3D3B,
        nightTextColor: 0xFFADADAD,
        darkStatusIcon: true,
        darkStatusIconNight: false,
      );
      expect(
        style.backgroundColorFor(Brightness.light),
        const Color(0xFFEEEEEE),
      );
      expect(
        style.backgroundColorFor(Brightness.dark),
        const Color(0xFF000000),
      );
      expect(style.effectiveNightTextColor, 0xFFADADAD);
      // 参考版 curStatusIconDark 语义：日 darkStatusIcon / 夜
      // darkStatusIconNight
      expect(style.statusIconDarkFor(Brightness.light), isTrue);
      expect(style.statusIconDarkFor(Brightness.dark), isFalse);
    });

    test('夜间色未设置时生效文字色继承日间（含 0=自动语义）', () {
      const auto = ReaderThemeStyle(textColor: 0);
      expect(auto.effectiveNightTextColor, 0);
      const explicit = ReaderThemeStyle(textColor: 0xFF3E3D3B);
      expect(explicit.effectiveNightTextColor, 0xFF3E3D3B);
    });

    test('bgAlpha 预留字段越界收敛到 0–100', () {
      expect(const ReaderThemeStyle(bgAlpha: 150).normalized().bgAlpha, 100);
      expect(const ReaderThemeStyle(bgAlpha: -5).normalized().bgAlpha, 0);
      // fromJson 越界同样收敛（normalized 在解析尾部执行）
      final parsed = ReaderThemeStyle.fromJson(<String, dynamic>{
        'bgAlpha': 200,
      });
      expect(parsed.bgAlpha, 100);
      final parsedNeg = ReaderThemeStyle.fromJson(<String, dynamic>{
        'bgAlpha': -1,
      });
      expect(parsedNeg.bgAlpha, 0);
    });

    test('copyWith / == / hashCode 覆盖新字段', () {
      const base = ReaderThemeStyle(backgroundColor: 0xFFEEEEEE);
      expect(
        base.copyWith(nightBackgroundColor: 0xFF000000).nightBackgroundColor,
        0xFF000000,
      );
      expect(
        base.copyWith(nightTextColor: 0xFFADADAD).nightTextColor,
        0xFFADADAD,
      );
      expect(base.copyWith(darkStatusIcon: false).darkStatusIcon, isFalse);
      expect(
        base.copyWith(darkStatusIconNight: true).darkStatusIconNight,
        isTrue,
      );
      expect(base.copyWith(nightBackgroundColor: 0xFF000000) == base, isFalse);
      expect(
        base.copyWith(darkStatusIcon: true) == base,
        isTrue, // 与默认值相同 → 相等
      );
      expect(
        base.hashCode ==
            base.copyWith(nightBackgroundColor: 0xFF000000).hashCode,
        isFalse,
      );
    });
  });

  group('内置主题夜间颜色对齐参考 readConfig.json（第一项）', () {
    ReaderThemeStyle styleOf(String id) =>
        kBuiltInReaderThemes.firstWhere((t) => t.id == id).style;

    test('微信读书：夜背景 #000000、夜文字 #ADADAD', () {
      final s = styleOf('builtin-wechat-read');
      expect(s.nightBackgroundColor, 0xFF000000);
      expect(s.nightTextColor, 0xFFADADAD);
      // 参考 JSON 未显式给出 → 默认 日=true / 夜=false
      expect(s.darkStatusIcon, isTrue);
      expect(s.darkStatusIconNight, isFalse);
    });

    test('预设1：夜背景 #000000、夜文字 #FFFFFF，图标 日true/夜false', () {
      final s = styleOf('builtin-preset-1');
      expect(s.nightBackgroundColor, 0xFF000000);
      expect(s.nightTextColor, 0xFFFFFFFF);
      expect(s.darkStatusIcon, isTrue);
      expect(s.darkStatusIconNight, isFalse);
    });

    test('预设2：夜背景 #3C3F43、夜文字 #DCDFE1，图标 日true/夜false', () {
      final s = styleOf('builtin-preset-2');
      expect(s.nightBackgroundColor, 0xFF3C3F43);
      expect(s.nightTextColor, 0xFFDCDFE1);
      expect(s.darkStatusIcon, isTrue);
      expect(s.darkStatusIconNight, isFalse);
    });

    test('预设3：夜背景 #3C3F43、夜文字 #88C16F，图标 日false/夜false', () {
      final s = styleOf('builtin-preset-3');
      expect(s.nightBackgroundColor, 0xFF3C3F43);
      expect(s.nightTextColor, 0xFF88C16F);
      expect(s.darkStatusIcon, isFalse);
      expect(s.darkStatusIconNight, isFalse);
    });

    test('预设4：夜背景 #3C3F43、夜文字 #F6AEAE，图标 日false/夜false', () {
      final s = styleOf('builtin-preset-4');
      expect(s.nightBackgroundColor, 0xFF3C3F43);
      expect(s.nightTextColor, 0xFFF6AEAE);
      expect(s.darkStatusIcon, isFalse);
      expect(s.darkStatusIconNight, isFalse);
    });

    test('全部内置主题夜间背景色均已设置（与日间不同）', () {
      for (final theme in kBuiltInReaderThemes) {
        expect(
          theme.style.nightBackgroundColor,
          isNotNull,
          reason: '${theme.id} 缺夜间背景色',
        );
        expect(
          theme.style.nightTextColor,
          isNotNull,
          reason: '${theme.id} 缺夜间文字色',
        );
        expect(
          theme.style.nightBackgroundColor,
          isNot(theme.style.backgroundColor),
          reason: '${theme.id} 夜间背景色应与日间不同',
        );
      }
    });
  });

  group('持久化与备份往返（第一项/第四项）', () {
    test('自建主题列表持久化往返：夜间字段与状态栏图标设置保留', () {
      final themes = <ReaderTheme>[
        const ReaderTheme(
          id: 'x',
          name: 'X',
          style: ReaderThemeStyle(
            backgroundColor: 0xFFEEEEEE,
            nightBackgroundColor: 0xFF123456,
            nightTextColor: 0xFFADADAD,
            darkStatusIcon: false,
            darkStatusIconNight: true,
          ),
        ),
      ];
      final raw = ReaderThemeCodec.encodeStoredList(themes);
      final decoded = ReaderThemeCodec.decodeStoredList(raw);
      expect(decoded.single.style, themes.single.style);
    });

    test('导出文件 schema 版本升到 3（背景图片落地）', () {
      const theme = ReaderTheme(
        id: 'x',
        name: 'X',
        style: ReaderThemeStyle(backgroundColor: 0xFFEEEEEE),
      );
      expect(theme.toJson()['schema'], kReaderThemeSchemaVersion);
      // v3：新增 bgType/bgTypeNight/nightBgImage，bgAlpha 由预留转为启用
      // （旧版本文件缺字段按默认值回落，显示不变——见常量文档）
      expect(kReaderThemeSchemaVersion, 3);
    });

    test('备份忽略清单：阅读配置组登记主题背景通道键', () {
      // reader_bg_follow_theme 与 reader_bg_color_index 同属「阅读界面」
      // 键组：勾选「忽略阅读配置」恢复备份时不覆盖本机主题背景通道状态
      expect(
        RestoreIgnorePrefs.readPrefKeys,
        contains('reader_bg_follow_theme'),
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          'reader_bg_follow_theme',
          <String, bool>{'readConfig': true},
        ),
        isFalse,
      );
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(
          'reader_bg_follow_theme',
          <String, bool>{},
        ),
        isTrue,
      );
    });
  });
}
