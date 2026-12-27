// 阅读主题模型（批38｜参考版阅读主题列表管理）
//
// 参考依据：
// - `legado-with-MD3/.../help/config/ReadBookConfig.kt` 的 `Config`（一份样式
//   快照：字号/行距/边距/背景/文字色/字重/斜体等）；
// - `.../assets/defaultData/readConfig.json` 的内置预设（微信读书 + 预设1..4
//   为参考版钉死的 5 份预设，预设5 是参考版可变的自建位，本批不内置）；
// - `.../ui/book/read/sheet/ThemeListContent.kt` 的列表/网格、多选、列数、
//   定位当前、回顶/回底交互。
//
// 本模型只描述**主题快照**（不可变值对象），不持有任何 Flutter Widget /
// SharedPreferences 状态；持久化见 `services/reader_theme_service.dart`。
//
// 日夜双色（对齐参考版 ReadBookConfig 的 bgStr/bgStrNight +
// textColor/textColorNight 成套字段）：[backgroundColor]/[textColor] 为
// 日间取值，[nightBackgroundColor]/[nightTextColor] 为夜间取值；夜间字段
// 为 null = 未设置，生效值继承日间（旧主题迁移语义：显示效果与单色时代
// 完全一致，见 `ReaderThemeStyleApply.effectiveNightBackgroundColor`）。
//
// 背景图说明（[背景图片/背景透明度 | 2026-12-27] 已实现）：参考版 Config
// 的 `bgType`（0:颜色, 1:assets图片, 2其它图片）+ `bgStr`/`bgStrNight`
// （颜色串或图片路径按 bgType 解释）+ `bgAlpha`（0–100）语义。我方把
// 「颜色」与「图片」拆成独立字段：颜色仍走 [backgroundColor]/
// [nightBackgroundColor]；图片走 [bgImage]（日，沿用既有 JSON 键，兼容
// v2 透传占位文件）/ [nightBgImage]（夜）+ [bgType]/[bgTypeNight]
// （0=颜色，2=文件图片；1=assets 为参考版语义保留，我方无 assets 图，
// 解析不到文件时按纯色回落）。图片标识存**相对应用 Support 目录的可迁移
// 标识**（`reader_backgrounds/<md5>.<ext>`，见
// `services/reader_background_image_store.dart`），不存绝对路径。
// [bgAlpha] 由预留转为启用（0–100，默认 100，只作用于图片层——参考版/
// 上游 alpha 语义一致：纯色背景不受透明度影响）。旧格式文件缺新字段时
// 按默认值回落（bgType=0 颜色模式），显示效果与迁移前完全一致。
//
// 编写：全栈工程师（批38） ｜ 2026-10-29
// 背景图片/背景透明度扩展：全栈工程师 ｜ 2026-12-27
import 'dart:convert';
import 'dart:ui' show Brightness, Color;

import 'package:flutter/foundation.dart' show immutable;

import '../l10n/app_strings.dart';

/// 阅读主题 JSON 结构版本（导入时只做提示，不强制拒绝高版本）
///
/// v2：新增夜间背景色/夜间文字色/深色状态栏图标（日夜成对）与背景透明度
/// 预留字段；旧版本文件缺这些字段时按默认值回落（夜间色继承日间色）。
/// v3：背景图片落地——新增 `bgType`/`bgTypeNight`（0=颜色, 2=文件图片）
/// 与 `nightBgImage`（夜图片标识），`bgAlpha` 由预留转为启用；`bgImage`
/// 键沿用（日图片标识）。旧版本文件缺这些字段时按默认值回落（颜色模式、
/// 透明度 100），显示效果不变。
const int kReaderThemeSchemaVersion = 3;

/// 颜色编码为 `#AARRGGBB`（对齐参考版 Config 的 `#ffc0edc6` 形态）
///
/// [argb] 先掩码到 32 位再转 hex：Dart int 是 64 位有符号数，负 int（如
/// `-16711680`，即 0xFF010000）直接 `toRadixString(16)` 会得到 `-FF0100`，
/// 拼上 `#` 与零填充后变成 `#0-FF0100`，重启/再次导入时无法解析 → 主题
/// 丢失。掩码后任何 int 都稳定编码为 8 位大写 hex，与解码形成闭环。
String encodeReaderThemeColor(int argb) =>
    '#${(argb & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0').toUpperCase()}';

/// 解析颜色：接受 `#AARRGGBB` / `#RRGGBB` / ARGB int
///
/// - 6 位 hex 视为不透明（补 `FF` 前缀）
/// - int 形式收敛到 32 位（兼容负 int、带高 32 位脏数据的备份；与
///   [encodeReaderThemeColor] 的掩码互逆，保证编解码闭环）
/// - 非法输入抛 [FormatException]（导入侧据此拒绝整份主题）
int decodeReaderThemeColor(Object? raw) {
  switch (raw) {
    case final int value:
      return value & 0xFFFFFFFF;
    case final String text:
      final hex = text.trim().replaceFirst('#', '');
      if (hex.length == 6) {
        final rgb = int.tryParse(hex, radix: 16);
        if (rgb != null) return 0xFF000000 | rgb;
      } else if (hex.length == 8) {
        final argb = int.tryParse(hex, radix: 16);
        if (argb != null) return argb;
      }
      throw FormatException(AppStrings.readerThemeColorUnparsable(text));
    default:
      throw FormatException(
        AppStrings.readerThemeColorTypeInvalid('${raw.runtimeType}'),
      );
  }
}

/// 阅读样式快照（一份主题）
///
/// 字段与阅读页实际生效的配置一一对应：
/// - [fontSize]/[lineHeight] → `ReaderState`
/// - [backgroundColor] → `ReaderState.backgroundColor`（应用时按是否命中
///   预设色选择「预设索引」或「自定义背景」两条既有持久化链路）
/// - [textColor] → `ReaderAdvancedConfig.customTextColor`（0=跟随背景自动）
/// - [fontFamily] → prefs `reader_font_family`；[titleFont] → `titleFont`
/// - 其余排版字段 → `ReaderAdvancedConfig`（边距/字距/缩进/段距/字重/斜体）
@immutable
class ReaderThemeStyle {
  const ReaderThemeStyle({
    this.fontSize = 20.0,
    this.lineHeight = 1.7,
    this.backgroundColor = 0xFFFFFFFF,
    this.nightBackgroundColor,
    this.textColor = 0,
    this.nightTextColor,
    this.fontFamily = '',
    this.titleFont = '',
    this.letterSpacing = 0.1,
    this.paragraphIndent = 2,
    this.paragraphSpacing = 2.0,
    this.marginTop = 24.0,
    this.marginBottom = 24.0,
    this.marginLeft = 20.0,
    this.marginRight = 20.0,
    this.textBold = 0,
    this.italic = false,
    this.bgImage = '',
    this.bgType = 0,
    this.nightBgImage = '',
    this.bgTypeNight = 0,
    this.bgAlpha = 100,
    this.darkStatusIcon = true,
    this.darkStatusIconNight = false,
  });

  /// 正文字号（对齐阅读页范围 5..50，默认 20）
  final double fontSize;

  /// 行高倍数（1.0..3.0，默认 1.7）
  final double lineHeight;

  /// 背景色 ARGB（0xAARRGGBB，日间；参考版 `bgStr`）
  final int backgroundColor;

  /// 夜间背景色 ARGB；null = 未设置（生效值继承日间色，参考版 `bgStrNight`）
  ///
  /// 旧主题（单背景色时代）迁移语义：未设置即日夜同色，显示效果不变。
  final int? nightBackgroundColor;

  /// 文字色 ARGB；0 = 跟随背景自动（`customTextColor` 语义，参考版
  /// `textColor`）
  final int textColor;

  /// 夜间文字色 ARGB；null = 未设置（生效值继承日间文字色语义，参考版
  /// `textColorNight`）
  final int? nightTextColor;

  /// 正文字体 family（prefs `reader_font_family`，空=系统默认）
  final String fontFamily;

  /// 标题字体（prefs `titleFont`，空=跟随正文）
  final String titleFont;

  /// 字距（em，-0.5..1.0）
  final double letterSpacing;

  /// 首行缩进（字符数 0..3）
  final int paragraphIndent;

  /// 段落间距（pt，0..48）
  final double paragraphSpacing;

  final double marginTop;
  final double marginBottom;
  final double marginLeft;
  final double marginRight;

  /// 字重（0 中 / 1 粗 / 2 细）
  final int textBold;

  /// 正文斜体（参考版行内字体面板开关）
  final bool italic;

  /// 日间背景图标识（参考版 `bgStr` 的图片形态语义；我方颜色与图片分
  /// 字段存储——本字段只承载图片）。
  ///
  /// 取值为相对应用 Support 目录的可迁移标识
  /// （`reader_backgrounds/<md5>.<ext>`，见
  /// `services/reader_background_image_store.dart`）；空串 = 未设置。
  /// 绝对路径原样透传兼容（参考版设备路径/旧备份），文件缺失时按
  /// 「无图」回落纯色。
  final String bgImage;

  /// 日间背景类型（参考版 `ReadBookConfig.bgType` 同取值域：
  /// 0=颜色，1=assets 图片（参考版语义保留；我方无 assets 背景图，
  /// 解析不到文件时按纯色回落），2=文件图片）；默认 0
  final int bgType;

  /// 夜间背景图标识（[bgImage] 的夜间对应，参考版 `bgStrNight` 图片
  /// 形态语义；空串 = 未设置）
  final String nightBgImage;

  /// 夜间背景类型（参考版 `bgTypeNight` 同取值域；默认 0）
  final int bgTypeNight;

  /// 背景透明度（0–100，默认 100；参考版 `bgAlpha` 同语义同取值域）。
  ///
  /// 只作用于背景图**图片层**（参考版 `readerBackgroundAlpha` / 上游
  /// `upBgAlpha` 同语义：alpha 施加在图片层上，纯色背景不受影响）。
  final int bgAlpha;

  /// 日间状态栏图标是否深色（true = 深色图标配浅色背景；参考版
  /// `darkStatusIcon`，默认 true）
  final bool darkStatusIcon;

  /// 夜间状态栏图标是否深色（参考版 `darkStatusIconNight`，默认 false）
  final bool darkStatusIconNight;

  /// 归一化到阅读页可接受的取值区间（导入/历史脏数据统一收敛）
  ReaderThemeStyle normalized() {
    return ReaderThemeStyle(
      fontSize: fontSize.clamp(5.0, 50.0),
      lineHeight: lineHeight.clamp(1.0, 3.0),
      backgroundColor: backgroundColor,
      nightBackgroundColor: nightBackgroundColor,
      textColor: textColor,
      nightTextColor: nightTextColor,
      fontFamily: fontFamily.trim(),
      titleFont: titleFont.trim(),
      letterSpacing: letterSpacing.clamp(-0.5, 1.0),
      paragraphIndent: paragraphIndent.clamp(0, 3),
      paragraphSpacing: paragraphSpacing.clamp(0.0, 48.0),
      marginTop: marginTop.clamp(0.0, 400.0),
      marginBottom: marginBottom.clamp(0.0, 400.0),
      marginLeft: marginLeft.clamp(0.0, 100.0),
      marginRight: marginRight.clamp(0.0, 100.0),
      textBold: textBold.clamp(0, 2),
      italic: italic,
      bgImage: bgImage.trim(),
      bgType: bgType,
      nightBgImage: nightBgImage.trim(),
      bgTypeNight: bgTypeNight,
      bgAlpha: bgAlpha.clamp(0, 100),
      darkStatusIcon: darkStatusIcon,
      darkStatusIconNight: darkStatusIconNight,
    );
  }

  ReaderThemeStyle copyWith({
    double? fontSize,
    double? lineHeight,
    int? backgroundColor,
    int? nightBackgroundColor,
    int? textColor,
    int? nightTextColor,
    String? fontFamily,
    String? titleFont,
    double? letterSpacing,
    int? paragraphIndent,
    double? paragraphSpacing,
    double? marginTop,
    double? marginBottom,
    double? marginLeft,
    double? marginRight,
    int? textBold,
    bool? italic,
    String? bgImage,
    int? bgType,
    String? nightBgImage,
    int? bgTypeNight,
    int? bgAlpha,
    bool? darkStatusIcon,
    bool? darkStatusIconNight,
  }) {
    return ReaderThemeStyle(
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      nightBackgroundColor: nightBackgroundColor ?? this.nightBackgroundColor,
      textColor: textColor ?? this.textColor,
      nightTextColor: nightTextColor ?? this.nightTextColor,
      fontFamily: fontFamily ?? this.fontFamily,
      titleFont: titleFont ?? this.titleFont,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      paragraphIndent: paragraphIndent ?? this.paragraphIndent,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      marginTop: marginTop ?? this.marginTop,
      marginBottom: marginBottom ?? this.marginBottom,
      marginLeft: marginLeft ?? this.marginLeft,
      marginRight: marginRight ?? this.marginRight,
      textBold: textBold ?? this.textBold,
      italic: italic ?? this.italic,
      bgImage: bgImage ?? this.bgImage,
      bgType: bgType ?? this.bgType,
      nightBgImage: nightBgImage ?? this.nightBgImage,
      bgTypeNight: bgTypeNight ?? this.bgTypeNight,
      bgAlpha: bgAlpha ?? this.bgAlpha,
      darkStatusIcon: darkStatusIcon ?? this.darkStatusIcon,
      darkStatusIconNight: darkStatusIconNight ?? this.darkStatusIconNight,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'backgroundColor': encodeReaderThemeColor(backgroundColor),
    // null = 未设置（生效值继承日间色），导出为 null 与 textColor 同形态
    'nightBackgroundColor': nightBackgroundColor == null
        ? null
        : encodeReaderThemeColor(nightBackgroundColor!),
    // 0 = 自动，导出为 null（比 "0" 更不易被误读成黑色）
    'textColor': textColor == 0 ? null : encodeReaderThemeColor(textColor),
    'nightTextColor': nightTextColor == null
        ? null
        : encodeReaderThemeColor(nightTextColor!),
    'fontFamily': fontFamily,
    'titleFont': titleFont,
    'letterSpacing': letterSpacing,
    'paragraphIndent': paragraphIndent,
    'paragraphSpacing': paragraphSpacing,
    'marginTop': marginTop,
    'marginBottom': marginBottom,
    'marginLeft': marginLeft,
    'marginRight': marginRight,
    'textBold': textBold,
    'italic': italic,
    'bgImage': bgImage,
    'bgType': bgType,
    'nightBgImage': nightBgImage,
    'bgTypeNight': bgTypeNight,
    'bgAlpha': bgAlpha,
    'darkStatusIcon': darkStatusIcon,
    'darkStatusIconNight': darkStatusIconNight,
  };

  /// 解析样式；缺省字段取默认值，类型非法抛 [FormatException]
  factory ReaderThemeStyle.fromJson(Map<String, dynamic> json) {
    double readDouble(String key, double fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is num) return value.toDouble();
      throw FormatException(AppStrings.readerThemeFieldShouldBeNumber(key));
    }

    int readInt(String key, int fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is int) return value;
      if (value is num) return value.round();
      throw FormatException(AppStrings.readerThemeFieldShouldBeInt(key));
    }

    bool readBool(String key, bool fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is bool) return value;
      throw FormatException(AppStrings.readerThemeFieldShouldBeBool(key));
    }

    String readString(String key, String fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is String) return value;
      throw FormatException(AppStrings.readerThemeFieldShouldBeString(key));
    }

    final rawTextColor = json['textColor'];
    final rawNightBg = json['nightBackgroundColor'];
    final rawNightText = json['nightTextColor'];
    return ReaderThemeStyle(
      fontSize: readDouble('fontSize', 20.0),
      lineHeight: readDouble('lineHeight', 1.7),
      backgroundColor: decodeReaderThemeColor(
        json['backgroundColor'] ?? '#FFFFFFFF',
      ),
      // 旧格式（v1，无夜间字段）：null = 未设置 → 生效值继承日间色
      nightBackgroundColor: rawNightBg == null
          ? null
          : decodeReaderThemeColor(rawNightBg),
      textColor: rawTextColor == null
          ? 0
          : decodeReaderThemeColor(rawTextColor),
      nightTextColor: rawNightText == null
          ? null
          : decodeReaderThemeColor(rawNightText),
      fontFamily: readString('fontFamily', ''),
      titleFont: readString('titleFont', ''),
      letterSpacing: readDouble('letterSpacing', 0.1),
      paragraphIndent: readInt('paragraphIndent', 2),
      paragraphSpacing: readDouble('paragraphSpacing', 2.0),
      marginTop: readDouble('marginTop', 24.0),
      marginBottom: readDouble('marginBottom', 24.0),
      marginLeft: readDouble('marginLeft', 20.0),
      marginRight: readDouble('marginRight', 20.0),
      textBold: readInt('textBold', 0),
      italic: readBool('italic', false),
      // 旧格式（v2 及更早）：bgType/nightBgImage 缺失 → 0/''（颜色模式，
      // 显示效果与迁移前一致）
      bgImage: readString('bgImage', ''),
      bgType: readInt('bgType', 0),
      nightBgImage: readString('nightBgImage', ''),
      bgTypeNight: readInt('bgTypeNight', 0),
      bgAlpha: readInt('bgAlpha', 100),
      darkStatusIcon: readBool('darkStatusIcon', true),
      darkStatusIconNight: readBool('darkStatusIconNight', false),
    ).normalized();
  }

  @override
  bool operator ==(Object other) {
    return other is ReaderThemeStyle &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.backgroundColor == backgroundColor &&
        other.nightBackgroundColor == nightBackgroundColor &&
        other.textColor == textColor &&
        other.nightTextColor == nightTextColor &&
        other.fontFamily == fontFamily &&
        other.titleFont == titleFont &&
        other.letterSpacing == letterSpacing &&
        other.paragraphIndent == paragraphIndent &&
        other.paragraphSpacing == paragraphSpacing &&
        other.marginTop == marginTop &&
        other.marginBottom == marginBottom &&
        other.marginLeft == marginLeft &&
        other.marginRight == marginRight &&
        other.textBold == textBold &&
        other.italic == italic &&
        other.bgImage == bgImage &&
        other.bgType == bgType &&
        other.nightBgImage == nightBgImage &&
        other.bgTypeNight == bgTypeNight &&
        other.bgAlpha == bgAlpha &&
        other.darkStatusIcon == darkStatusIcon &&
        other.darkStatusIconNight == darkStatusIconNight;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    fontSize,
    lineHeight,
    backgroundColor,
    nightBackgroundColor,
    textColor,
    nightTextColor,
    fontFamily,
    titleFont,
    letterSpacing,
    paragraphIndent,
    paragraphSpacing,
    marginTop,
    marginBottom,
    marginLeft,
    marginRight,
    textBold,
    italic,
    bgImage,
    bgType,
    nightBgImage,
    bgTypeNight,
    bgAlpha,
    darkStatusIcon,
    darkStatusIconNight,
  ]);
}

/// 主题样式应用辅助
extension ReaderThemeStyleApply on ReaderThemeStyle {
  /// 夜间背景色生效值：未设置（null）继承日间色（旧主题迁移语义，
  /// 对齐参考版 `ReadStyleResolver.currentBackground` 按模式取
  /// bgStr/bgStrNight——我方旧主题单色时代显示效果保持不变）
  int get effectiveNightBackgroundColor =>
      nightBackgroundColor ?? backgroundColor;

  /// 夜间文字色生效值：未设置（null）继承日间文字色语义（含 0=自动）
  int get effectiveNightTextColor => nightTextColor ?? textColor;

  /// 当前日夜模式下生效的背景色（参考版 `currentBackground` 语义：
  /// 日间取 [backgroundColor]、夜间取 [effectiveNightBackgroundColor]）
  Color backgroundColorFor(Brightness brightness) => Color(
    brightness == Brightness.dark
        ? effectiveNightBackgroundColor
        : backgroundColor,
  );

  /// 当前日夜模式下的背景类型（参考版 `bgType`/`bgTypeNight` 语义：
  /// 0=颜色，1=assets 图片，2=文件图片）
  int bgTypeFor(Brightness brightness) =>
      brightness == Brightness.dark ? bgTypeNight : bgType;

  /// 当前日夜模式下的背景图标识（空串 = 未设置）
  String bgImageFor(Brightness brightness) =>
      brightness == Brightness.dark ? nightBgImage : bgImage;

  /// 当前日夜模式下是否使用图片背景（参考版 `usesImageBackground =
  /// backgroundType != 0`；我方额外要求图片标识非空——标识为空按纯色
  /// 回落，不绘制空图片层）
  bool usesImageBackgroundFor(Brightness brightness) =>
      brightness == Brightness.dark
      ? (bgTypeNight != 0 && nightBgImage.trim().isNotEmpty)
      : (bgType != 0 && bgImage.trim().isNotEmpty);

  /// 日或夜任一模式引用了背景图（导出/分享是否需要打包图片的判定）
  bool get usesAnyBackgroundImage =>
      (bgType != 0 && bgImage.trim().isNotEmpty) ||
      (bgTypeNight != 0 && nightBgImage.trim().isNotEmpty);

  /// 当前日夜模式下状态栏图标是否深色（参考版 `curStatusIconDark` 语义：
  /// 日间 [darkStatusIcon] / 夜间 [darkStatusIconNight]）
  bool statusIconDarkFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkStatusIconNight : darkStatusIcon;

  /// 背景色在给定预设色表中的下标（-1 = 不在预设内，按自定义背景处理）
  ///
  /// 应用主题时据此选择既有持久化链路：命中预设走 `reader_bg_color_index`，
  /// 未命中走 `reader_custom_bg_color` + `reader_bg_use_custom`。这样背景
  /// chip 的选中态（预设色或自定义）与主题实际背景始终一致。
  int presetBackgroundIndex(Iterable<int> presetArgb) {
    var index = 0;
    for (final color in presetArgb) {
      if (color == backgroundColor) return index;
      index++;
    }
    return -1;
  }
}

/// 命名阅读主题
///
/// [builtIn] 的内置主题恒排在最前、不可重命名/删除/排序（对齐参考版
/// `READ_STYLE_PRESET_COUNT` 的前 5 份钉死语义）。
@immutable
class ReaderTheme {
  const ReaderTheme({
    required this.id,
    required this.name,
    required this.style,
    this.builtIn = false,
  });

  /// 主题身份（内置为稳定 id；自建/导入为运行时生成 id）
  ///
  /// 名称允许重复，身份一律按 id 判定（对齐参考版 `buildThemeKeys` 的
  /// `theme:<id>` key 空间）。
  final String id;
  final String name;
  final ReaderThemeStyle style;
  final bool builtIn;

  ReaderTheme copyWith({String? name, ReaderThemeStyle? style}) {
    return ReaderTheme(
      id: id,
      name: name ?? this.name,
      style: style ?? this.style,
      builtIn: builtIn,
    );
  }

  /// 单份导出 JSON（含名称/样式/背景；`type` 仅作识别提示，导入不强制）
  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': 'legado.readerTheme',
    'schema': kReaderThemeSchemaVersion,
    'id': id,
    'name': name,
    'style': style.toJson(),
  };

  /// 解析单份主题；`id` 仅作参考，导入侧一律重新分配
  factory ReaderTheme.fromJson(Map<String, dynamic> json) {
    final rawName = json['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      throw FormatException(AppStrings.readerThemeNameMissing);
    }
    final rawStyle = json['style'];
    if (rawStyle is! Map) {
      throw FormatException(AppStrings.readerThemeStyleMissing);
    }
    return ReaderTheme(
      id: json['id'] is String ? json['id'] as String : '',
      name: rawName.trim(),
      style: ReaderThemeStyle.fromJson(Map<String, dynamic>.from(rawStyle)),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ReaderTheme &&
        other.id == id &&
        other.name == name &&
        other.builtIn == builtIn &&
        other.style == style;
  }

  @override
  int get hashCode => Object.hash(id, name, builtIn, style);
}

/// 主题 JSON 编解码（导入/导出/持久化共用）
class ReaderThemeCodec {
  ReaderThemeCodec._();

  /// 编码单份主题（缩进 2 便于用户手工编辑/分享阅读）
  static String encode(ReaderTheme theme) =>
      const JsonEncoder.withIndent('  ').convert(theme.toJson());

  /// 解码单份或数组形态的导入内容
  ///
  /// 支持：
  /// - 单对象 `{ "name": ..., "style": {...} }`
  /// - 数组 `[ {...}, {...} ]`（批量导入，逐份校验）
  ///
  /// 导入入口统一去掉 UTF-8 BOM（`\uFEFF`，Windows 记事本/部分导出工具会
  /// 在文件头写入）：`jsonDecode` 遇到首字符是 BOM 会直接抛
  /// [FormatException]，用户会看到「不是有效的 JSON」却看不出文件有问题。
  ///
  /// 任一形态非法即抛 [FormatException]（调用方提示导入失败原因）。
  static List<ReaderTheme> decodeAll(String raw) {
    var text = raw.trim();
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1).trimLeft();
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException(AppStrings.readerThemeInvalidJson(e.message));
    }
    switch (decoded) {
      case final List<dynamic> list:
        if (list.isEmpty) {
          throw FormatException(AppStrings.readerThemeListEmpty);
        }
        return <ReaderTheme>[
          for (final item in list)
            if (item is Map)
              ReaderTheme.fromJson(Map<String, dynamic>.from(item))
            else
              throw FormatException(AppStrings.readerThemeListNonObjectEntry),
        ];
      case final Map<String, dynamic> map:
        return <ReaderTheme>[ReaderTheme.fromJson(map)];
      default:
        throw FormatException(AppStrings.readerThemeJsonTopLevelInvalid);
    }
  }

  /// 解码本地持久化的自建主题列表（宽松：坏条目跳过，不阻断启动）
  static List<ReaderTheme> decodeStoredList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <ReaderTheme>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <ReaderTheme>[];
      final result = <ReaderTheme>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final theme = ReaderTheme.fromJson(Map<String, dynamic>.from(item));
          // 持久化列表只允许自建主题（内置由代码提供，写进来也不采信）；
          // 缺 id（手工编辑/旧格式）时补一个，避免整条被丢弃
          final id = theme.id.isEmpty
              ? 'theme-restored-${DateTime.now().microsecondsSinceEpoch}-'
                    '${result.length}'
              : theme.id;
          result.add(
            ReaderTheme(
              id: id,
              name: theme.name,
              style: theme.style,
              builtIn: false,
            ),
          );
        } on FormatException {
          continue;
        }
      }
      return result;
    } on FormatException {
      return const <ReaderTheme>[];
    }
  }

  /// 编码自建主题列表（持久化用）
  static String encodeStoredList(List<ReaderTheme> themes) =>
      jsonEncode(<Map<String, dynamic>>[
        for (final theme in themes)
          if (!theme.builtIn) theme.toJson(),
      ]);
}

/// 名称冲突自动加后缀：`名字` → `名字 (2)` → `名字 (3)`…
///
/// 参考版导入走「同名替换」，本批按手头任务口径改为「导入为新主题」，
/// 因此必须避免重名（名称是用户唯一可辨识的标识）。
String uniqueReaderThemeName(String base, Iterable<String> existingNames) {
  final trimmed = base.trim();
  final normalized = trimmed.isEmpty
      ? AppStrings.readerThemeDefaultName
      : trimmed;
  final names = existingNames.toSet();
  if (!names.contains(normalized)) return normalized;
  var index = 2;
  while (names.contains('$normalized ($index)')) {
    index++;
  }
  return '$normalized ($index)';
}

/// 内置主题（对齐参考版 `readConfig.json` 的 5 份预设色）
///
/// 取值说明（日/夜取值逐份对照参考版 `assets/defaultData/readConfig.json`，
/// 含 `bgStrNight/textColorNight/darkStatusIcon/darkStatusIconNight`）：
/// - 微信读书：背景 `#ffc0edc6`、文字 `#ff0b0b0b`、字号 24、
///   参考版 `lineSpacingExtra=10`（≈1.42 倍行距）、边距 5/4/22/22；
///   夜间背景 `#000000`、夜间文字 `#ADADAD`
/// - 预设1..4：背景 `#FFFFFF / #DDC090 / #C2D8AA / #DBB8E2`，
///   文字 `#000000 / #3E3422 / #596C44 / #68516C`；
///   夜间背景 `#000000 / #3C3F43 / #3C3F43 / #3C3F43`，
///   夜间文字 `#FFFFFF / #DCDFE1 / #88C16F / #F6AEAE`；
///   深色状态栏图标 日/夜：预设1/2 `true/false`、预设3/4 `false/false`
///   （微信读书取默认 `true/false`，与参考版 JSON 一致）
/// - 未内置参考版第 6 份「预设5（#ABCEE0）」：参考版仅前 5 份钉死，
///   预设5 属可变的自建位，本批按「自建主题可删」语义留给用户导入/新建
const List<ReaderTheme> kBuiltInReaderThemes = <ReaderTheme>[
  ReaderTheme(
    id: 'builtin-wechat-read',
    name: AppStrings.readerThemeBuiltinWechat,
    builtIn: true,
    style: ReaderThemeStyle(
      fontSize: 24.0,
      lineHeight: 1.42,
      backgroundColor: 0xFFC0EDC6,
      nightBackgroundColor: 0xFF000000,
      textColor: 0xFF0B0B0B,
      nightTextColor: 0xFFADADAD,
      letterSpacing: 0.0,
      paragraphIndent: 2,
      marginTop: 5.0,
      marginBottom: 4.0,
      marginLeft: 22.0,
      marginRight: 22.0,
    ),
  ),
  ReaderTheme(
    id: 'builtin-preset-1',
    name: AppStrings.readerThemeBuiltinPreset1,
    builtIn: true,
    style: ReaderThemeStyle(
      backgroundColor: 0xFFFFFFFF,
      nightBackgroundColor: 0xFF000000,
      textColor: 0xFF000000,
      nightTextColor: 0xFFFFFFFF,
    ),
  ),
  ReaderTheme(
    id: 'builtin-preset-2',
    name: AppStrings.readerThemeBuiltinPreset2,
    builtIn: true,
    style: ReaderThemeStyle(
      backgroundColor: 0xFFDDC090,
      nightBackgroundColor: 0xFF3C3F43,
      textColor: 0xFF3E3422,
      nightTextColor: 0xFFDCDFE1,
    ),
  ),
  ReaderTheme(
    id: 'builtin-preset-3',
    name: AppStrings.readerThemeBuiltinPreset3,
    builtIn: true,
    style: ReaderThemeStyle(
      backgroundColor: 0xFFC2D8AA,
      nightBackgroundColor: 0xFF3C3F43,
      textColor: 0xFF596C44,
      nightTextColor: 0xFF88C16F,
      darkStatusIcon: false,
    ),
  ),
  ReaderTheme(
    id: 'builtin-preset-4',
    name: AppStrings.readerThemeBuiltinPreset4,
    builtIn: true,
    style: ReaderThemeStyle(
      backgroundColor: 0xFFDBB8E2,
      nightBackgroundColor: 0xFF3C3F43,
      textColor: 0xFF68516C,
      nightTextColor: 0xFFF6AEAE,
      darkStatusIcon: false,
    ),
  ),
];

/// 内置主题 id 集合（不可删/不可排序判定）
final Set<String> kBuiltInReaderThemeIds = <String>{
  for (final theme in kBuiltInReaderThemes) theme.id,
};
