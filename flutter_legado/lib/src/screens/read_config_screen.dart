// 独立「阅读设置」页（批1a，对齐参考版 ui/config/readConfig 三组结构）
//
// 入口：设置主页「阅读界面」行（reader_screen 内弹层入口保留不动）。
// 数据：与阅读器弹层共用 [ReaderAdvancedConfig] 同一模型同一持久化键，
// 改值即 save() + 推送 readerAdvConfigProvider，返回阅读器即时生效。
// 视觉：按 SETTINGS_GAP_SCOPE §六裁决 6（拼接卡片组、行内滑块/下拉/步进），
// 复用 IosGroup / SettingSwitchRow，新增行内滑块/下拉/步进行组件（本文件内，
// 不动 other_settings_screen）。
//
// 仅收录已有消费方的项（禁新造死开关）：
// - 屏幕：screenOrientation/keepLight（[批1b-1] 通道接通）/hideStatusBar/
//   hideNavigationBar/paddingDisplayCutouts/readBrightnessMode+readBrightnessVwPos
//   （[批1b-1] 取代旧布尔 showBrightnessView，横条/竖条消费接线）/
//   doubleHorizontalPage/progressBarBehavior/readBodyToLh
// - 页面控制：useZhLayout/textFullJustify/hangingPunctuation/pageTouchClick/
//   pageTouchSlop/volumeKeyPage/volumeKeyPageOnPlay/keyPageOnLongPress/
//   mouseWheelPage/noAnimScrollPage/autoChangeSource/selectText/
//   showReadTitleAddition（showReadTitleAddition 本批新接线 reader_menu_panel
//   信息块显隐）
// - 其他：sliderVibrator/selectVibrator（本批新接线振动）、disableReturnKey
//   （本批新接线 PopScope 拦截）
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../l10n/app_strings.dart';
import '../models/eye_protection.dart';
import '../providers/providers.dart' show bookApiProvider;
import '../providers/theme/eye_protection_notifier.dart';
import '../utils/click_img_way.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/eye_protection_config_sheet.dart';
import '../widgets/ios_widgets.dart';
import '../widgets/legado_app_bar.dart';
import '../widgets/setting_cards.dart' show LabelMediumEmphasized;
import '../widgets/setting_slider_row.dart';
import 'click_action_config_sheet.dart';
import 'page_key_config_sheet.dart';
import 'reader_config_panel.dart';

// 既有调用方/测试从本文件导入 SettingSliderRow（批1a 时定义在本文件）；
// 提取到独立文件后 re-export，保持 import 路径稳定。
export '../widgets/setting_slider_row.dart';

part 'read_config_screen_data.part.dart';

/// 独立阅读设置页（三组：屏幕 / 页面控制 / 其他）
class ReadConfigScreen extends ConsumerStatefulWidget {
  const ReadConfigScreen({super.key});

  @override
  ConsumerState<ReadConfigScreen> createState() => _ReadConfigScreenState();
}

class _ReadConfigScreenState extends ConsumerState<ReadConfigScreen> {
  /// 页面本地快照（null = 加载中）；改动即写回该对象并持久化
  ReaderAdvancedConfig? _config;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final cfg = await ReaderAdvancedConfig.load();
    if (!mounted) return;
    setState(() => _config = cfg);
    // 同步共享 provider（阅读器未打开时也保持单源）
    ref.read(readerAdvConfigProvider.notifier).apply(cfg);
  }

  /// 统一改值入口：写回快照 → 持久化 → 推共享 provider（阅读器即时生效）
  void _update(void Function(ReaderAdvancedConfig cfg) mutate) {
    final cfg = _config;
    if (cfg == null) return;
    mutate(cfg);
    setState(() {});
    unawaited(_persist());
  }

  /// save + provider 推送
  Future<void> _persist() async {
    final cfg = _config;
    if (cfg == null) return;
    await cfg.save();
    ref.read(readerAdvConfigProvider.notifier).apply(cfg.copy());
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _config;
    // [设置批2a-1] 护眼模式行：与外观页/全局叠加层共用同一 Notifier
    final eyeProtection = ref.watch(eyeProtectionProvider);
    return AppScaffold(
      topBar: LegadoAppBar(title: Text(AppStrings.readingSettings)),
      body: cfg == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: [
                IosSectionHeader(AppStrings.screenSection),
                IosGroup(children: _screenGroup(cfg, eyeProtection)),
                IosSectionHeader(AppStrings.pageControl),
                IosGroup(children: _pageControlGroup(cfg)),
                IosSectionHeader(AppStrings.otherSection),
                IosGroup(children: _otherGroup(cfg)),
              ],
            ),
    );
  }

  // ── 组1「屏幕」（对齐参考版 ReadConfigScreen 组1，仅放已有消费方） ──

  List<Widget> _screenGroup(
    ReaderAdvancedConfig cfg,
    EyeProtectionSettings eyeProtection,
  ) => [
    SettingDropdownRow<int>(
      title: AppStrings.screenOrientationLabel,
      value: cfg.screenOrientation,
      options: _kScreenOrientationOptions,
      onChanged: (v) => _update((c) => c.screenOrientation = v),
    ),
    // [批1b-1] 保持亮屏（键 keep_light，秒值 0/60/300/600/-1，档位对齐
    // 参考版 screen_time_out arrays；1b-1 平台通道已接通：阅读器进入/
    // 退出/设置变更经 setKeepScreenOn 增删 FLAG_KEEP_SCREEN_ON）
    SettingDropdownRow<int>(
      title: AppStrings.keepScreenAwake,
      value: cfg.keepLight,
      options: _kKeepLightOptions,
      onChanged: (v) => _update((c) => c.keepLight = v),
    ),
    SettingSwitchRow(
      title: AppStrings.hideStatusBarLabel,
      value: cfg.hideStatusBar,
      onChanged: (v) => _update((c) => c.hideStatusBar = v),
    ),
    SettingSwitchRow(
      title: AppStrings.hideNavigationBarLabel,
      value: cfg.hideNavigationBar,
      onChanged: (v) => _update((c) => c.hideNavigationBar = v),
    ),
    SettingSwitchRow(
      title: AppStrings.fillDisplayCutoutLabel,
      value: cfg.paddingDisplayCutouts,
      onChanged: (v) => _update((c) => c.paddingDisplayCutouts = v),
    ),
    SettingSwitchRow(
      title: AppStrings.extendToCutoutLabel,
      value: cfg.readBodyToLh,
      onChanged: (v) => _update((c) => c.readBodyToLh = v),
    ),
    // [设置批2a-1] 护眼模式（参考版 ReadConfigScreen.kt:171-179 第 14 行，
    // 位于亮度条模式之前：行尾显示已启用/未启用，点击打开
    // EyeProtectionConfigSheet；与外观设置页、全局叠加层共用同一
    // Notifier，改值即全局生效）
    IosListTile(
      title: AppStrings.eyeProtection,
      value: eyeProtection.isConfigured
          ? AppStrings.rssEnabled
          : AppStrings.notEnabled,
      onTap: () => showEyeProtectionConfigSheet(context),
    ),
    // [批1b-1] 亮度条模式三档（键 readBrightnessMode，档位对齐参考版
    // brightness_bar_mode arrays：0=不显示/1=横排/2=竖排；取代批1a
    // 的旧布尔开关行 showBrightnessView——旧键迁移后停消费）
    SettingDropdownRow<String>(
      title: AppStrings.brightnessBarMode,
      value: cfg.readBrightnessMode,
      options: _kBrightnessModeOptions,
      onChanged: (v) => _update((c) => c.readBrightnessMode = v),
    ),
    // [批1b-1] 亮度条位置（键 readBrightnessVwPos，0=左/1=右；仅
    // 模式=竖排时显示，对齐参考版 ReadConfigScreen.kt:191 条件渲染）
    if (cfg.readBrightnessMode == '2')
      SettingDropdownRow<String>(
        title: AppStrings.brightnessBarPosition,
        value: cfg.readBrightnessVwPos,
        options: _kBrightnessPosOptions,
        onChanged: (v) => _update((c) => c.readBrightnessVwPos = v),
      ),
    SettingDropdownRow<int>(
      title: AppStrings.dualPageHorizontalLabel,
      value: cfg.doubleHorizontalPage,
      options: _kDoublePageOptions,
      onChanged: (v) => _update((c) => c.doubleHorizontalPage = v),
    ),
    SettingDropdownRow<String>(
      title: AppStrings.progressBarBehaviorLabel,
      value: cfg.progressBarBehavior,
      options: _kProgressBarBehaviorOptions,
      onChanged: (v) => _update((c) => c.progressBarBehavior = v),
    ),
    SettingDropdownRow<String>(
      title: AppStrings.readSliderModeLabel,
      value: cfg.readSliderMode,
      options: _kReadSliderModeOptions,
      onChanged: (v) => _update((c) => c.readSliderMode = v),
    ),
  ];

  // ── 组2「页面控制」 ──

  List<Widget> _pageControlGroup(ReaderAdvancedConfig cfg) => [
    SettingSwitchRow(
      title: AppStrings.useZhLayoutLabel,
      value: cfg.useZhLayout,
      onChanged: (v) => _update((c) => c.useZhLayout = v),
    ),
    SettingSwitchRow(
      title: AppStrings.textFullJustifyLabel,
      value: cfg.textFullJustify,
      onChanged: (v) => _update((c) => c.textFullJustify = v),
    ),
    SettingSwitchRow(
      title: AppStrings.hangingPunctuationLabel,
      subtitle: AppStrings.hangingPunctuationHint,
      value: cfg.hangingPunctuation,
      onChanged: (v) => _update((c) => c.hangingPunctuation = v),
    ),
    SettingStepperRow(
      title: AppStrings.edgeClickThresholdLabel,
      unit: 'px',
      value: cfg.pageTouchClick,
      min: 0,
      max: 399,
      step: 10,
      onChanged: (v) => _update((c) => c.pageTouchClick = v),
    ),
    IosListTile(
      key: const ValueKey('read-config-click-action-entry'),
      title: AppStrings.clickActionSheetTitle,
      subtitle: AppStrings.nineGridZonesHint,
      onTap: () => ClickActionConfigSheet.show(
        context,
        config: cfg.copy(),
        onChanged: (updated) {
          _config = updated.copy();
          setState(() {});
          unawaited(_persist());
        },
      ),
    ),
    IosListTile(
      key: const ValueKey('read-config-page-key-entry'),
      title: AppStrings.customPageKey,
      subtitle: cfg.prevKeyCodes.isEmpty && cfg.nextKeyCodes.isEmpty
          ? AppStrings.pageKeysNotSet
          : AppStrings.pageKeysSummary(cfg.prevKeyCodes, cfg.nextKeyCodes),
      onTap: () => PageKeyConfigSheet.show(
        context,
        config: cfg.copy(),
        onChanged: (updated) {
          _config = updated.copy();
          setState(() {});
          unawaited(_persist());
        },
      ),
    ),
    SettingSliderRow(
      title: AppStrings.pageTouchSlopLabel,
      value: cfg.pageTouchSlop,
      min: 0,
      max: 1000,
      onChanged: (v) => _update((c) => c.pageTouchSlop = v),
    ),
    SettingSwitchRow(
      title: AppStrings.mouseWheelPageLabel,
      value: cfg.mouseWheelPage,
      onChanged: (v) => _update((c) => c.mouseWheelPage = v),
    ),
    SettingSwitchRow(
      title: AppStrings.mangaVolumeKey,
      value: cfg.volumeKeyPage,
      onChanged: (v) => _update((c) => c.volumeKeyPage = v),
    ),
    SettingSwitchRow(
      title: AppStrings.volumeKeyPageOnPlayLabel,
      value: cfg.volumeKeyPageOnPlay,
      onChanged: (v) => _update((c) => c.volumeKeyPageOnPlay = v),
    ),
    // [批1b-2a] 按键长按翻页（键 keyPageOnLongPress，默认 false，对齐
    // 原版 pref_config_read.xml / AppConfig）：开启后长按 repeat 连续
    // 翻页；关闭时长按 repeat 忽略且 600ms 内只翻一页（leading 节流）
    SettingSwitchRow(
      title: AppStrings.keyLongPressPageTurn,
      subtitle: AppStrings.keyLongPressPageTurnHint,
      value: cfg.keyPageOnLongPress,
      onChanged: (v) => _update((c) => c.keyPageOnLongPress = v),
    ),
    SettingSwitchRow(
      title: AppStrings.noAnimScrollClick,
      value: cfg.noAnimScrollPage,
      onChanged: (v) => _update((c) => c.noAnimScrollPage = v),
    ),
    // [批1b-2b] 正文图片点击方式（键 clickImgWay，五档对齐原版
    // pref_config_read.xml click_image_way_value/title 0..4；参考版
    // 默认 "2"=兼容旧版）。档位语义见 utils/click_img_way.dart：
    // 文本阅读器尚无行内图片渲染，当前消费点为 image-dominant 页面。
    SettingDropdownRow<String>(
      title: AppStrings.clickImageActionLabel,
      value: clampClickImgWay(cfg.clickImgWay),
      options: kClickImgWayOptions,
      onChanged: (v) => _update((c) => c.clickImgWay = v),
    ),
    SettingSwitchRow(
      title: AppStrings.autoChangeSourceLabel,
      value: cfg.autoChangeSource,
      onChanged: (v) => _update((c) => c.autoChangeSource = v),
    ),
    SettingSwitchRow(
      title: AppStrings.selectTextLongPressLabel,
      value: cfg.selectText,
      onChanged: (v) => _update((c) => c.selectText = v),
    ),
    SettingSwitchRow(
      title: AppStrings.showTitleAdditionArea,
      value: cfg.showReadTitleAddition,
      onChanged: (v) => _update((c) => c.showReadTitleAddition = v),
    ),
  ];

  // ── 组3「其他」（本批三项新接线） ──

  List<Widget> _otherGroup(ReaderAdvancedConfig cfg) => [
    SettingSwitchRow(
      title: AppStrings.vibrateSlider,
      value: cfg.sliderVibrator,
      onChanged: (v) => _update((c) => c.sliderVibrator = v),
    ),
    SettingSwitchRow(
      title: AppStrings.vibrateSelectText,
      value: cfg.selectVibrator,
      onChanged: (v) => _update((c) => c.selectVibrator = v),
    ),
    SettingSwitchRow(
      title: AppStrings.disableReturnKey,
      value: cfg.disableReturnKey,
      onChanged: (v) => _update((c) => c.disableReturnKey = v),
    ),
    // [批1b-3] 无目录规则时每章字数（键 maxLengthWithNoToc，默认 3000、
    // 范围 3000..100000 对齐参考版 ReadConfigScreen.kt:308-318 滑块与
    // ReadConfigViewModel coerceIn；Rust 经 caches `config:maxLengthWithNoToc`
    // 消费——本地 TXT 无目录规则时按该字数分章。改值后已入库目录不自动
    // 失效，对新导入/重新解析生效（目录页溢出菜单「重新解析目录」可
    // 立即应用，审查回修 P2-3））
    SettingSliderRow(
      title: AppStrings.maxLengthNoToc,
      subtitle: AppStrings.maxLengthNoTocHint,
      value: cfg.maxLengthWithNoToc,
      min: 3000,
      max: 100000,
      onChanged: (v) => _updateMaxLengthWithNoToc(v),
    ),
  ];

  /// [批1b-3] 提交无目录分章字数：模型 + prefs 镜像（统一 _update）+
  /// caches `config:maxLengthWithNoToc` 真源（Rust 解析侧消费）。
  ///
  /// 写 Rust 失败不阻断 UI 保存，但必须 debugPrint 留痕（审查回修 P2-2：
  /// 静默吞错会掩盖「prefs 与 Rust 真源分叉」，排障时无从下手）；
  /// 失败后 prefs 镜像保留本次值，Rust 真源沿用旧值/缺省。
  void _updateMaxLengthWithNoToc(int value) {
    _update((c) => c.maxLengthWithNoToc = value);
    unawaited(
      ref
          .read(bookApiProvider)
          .setConfig('maxLengthWithNoToc', '$value')
          .catchError((Object e) {
            debugPrint(
              'ReadConfigScreen: 写 config:maxLengthWithNoToc 失败（保留 prefs '
              '镜像值，Rust 真源沿用旧值/缺省）: $e',
            );
          }),
    );
  }
}

// ── 行内控件行组件（对齐参考版 SliderSettingItem / DropdownListSettingItem
//    形态：标题 + 行内控件；滑块行已提取到 widgets/setting_slider_row.dart，
//    本文件 re-export 保持既有调用方/测试 import 不变）──

/// 行内下拉行：标题 + 尾部 DropdownButton（参考版 DropdownListSettingItem
/// 形态：行尾展开选择，选中值显示在尾部；整行可点弹同数据选择框兜底）
class SettingDropdownRow<T> extends StatelessWidget {
  final String title;
  final T value;

  /// 选项（值 → 显示文案；展示顺序按 Map 迭代序）
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  const SettingDropdownRow({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return IosListTile(
      title: title,
      showChevron: false,
      trailing: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: options.containsKey(value) ? value : null,
          items: [
            for (final e in options.entries)
              DropdownMenuItem<T>(value: e.key, child: Text(e.value)),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
      onTap: () => unawaited(_showPickerDialog(context)),
    );
  }

  /// 点行弹出选择对话框（键盘/读屏可达性兜底；与尾部下拉同数据）
  Future<void> _showPickerDialog(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: [
          for (final e in options.entries)
            SimpleDialogOption(
              onPressed: () {
                Navigator.pop(ctx);
                onChanged(e.key);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  e.value,
                  style: e.key == value
                      ? TextStyle(
                          fontWeight: FontWeight.w600,
                          color: Theme.of(ctx).colorScheme.primary,
                        )
                      : null,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 行内步进行：标题 + 单位副标题 + 数值 + 减/加按钮
///（参考版数值项行内步进形态）
class SettingStepperRow extends StatelessWidget {
  final String title;
  final String unit;
  final int value;
  final int min;
  final int max;
  final int step;
  final ValueChanged<int> onChanged;

  const SettingStepperRow({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    this.step = 1,
    this.unit = '',
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return IosListTile(
      title: title,
      showChevron: false,
      subtitle: unit.isEmpty ? null : unit,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: AppStrings.decreaseLabel,
            icon: const Icon(Icons.remove_rounded),
            onPressed: value <= min
                ? null
                : () => onChanged((value - step).clamp(min, max)),
          ),
          Text(
            '$value',
            style: Theme.of(
              context,
            ).textTheme.labelMediumEmphasized?.copyWith(color: cs.primary),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: AppStrings.increaseLabel,
            icon: const Icon(Icons.add_rounded),
            onPressed: value >= max
                ? null
                : () => onChanged((value + step).clamp(min, max)),
          ),
        ],
      ),
    );
  }
}
