// [R55 ⑤] 自定义主题子页：从外观页主列表抽出的「自定义主题 · 白天 / 夜间」
// 两区（原 9 分区中的 7/8 区）。参考版 3.26.19 外观页只有 6 个分区，自定义
// 主题色由「自定义」入口进入独立页；本页保留原有全部能力（6+6 颜色行、
// 日/夜背景图、透明导航栏、保存白天/夜间主题），不丢功能。
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;

import '../constants/pref_keys.dart';
import '../l10n/app_strings.dart';
import '../providers/providers.dart';
import '../providers/theme/theme_colors_notifier.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/container_color_dialog.dart';
import '../widgets/ios_widgets.dart';
import '../widgets/legado_app_bar.dart';
import '../services/settings_service.dart';

class CustomThemeScreen extends ConsumerStatefulWidget {
  const CustomThemeScreen({super.key});

  @override
  ConsumerState<CustomThemeScreen> createState() => _CustomThemeScreenState();
}

class _CustomThemeScreenState extends ConsumerState<CustomThemeScreen> {
  SettingsService get _settings => ref.read(settingsProvider);

  static const _themeListKey = 'themeConfigList';

  bool _loading = true;
  String _bgImage = '';
  String _bgImageNight = '';
  bool _transparentNavBar = false;
  bool _transparentNavBarNight = false;

  static String get _androidOnly => AppStrings.androidOnlyLabel;

  static String get _fontColorHint => AppStrings.fontColorDynamicHint;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final bgImage = await _settings.getStringPref(PrefKeys.bgImage);
    final bgImageNight = await _settings.getStringPref(PrefKeys.bgImageN);
    final transparentNavBar = await _settings.getBoolPref(
      PrefKeys.transparentNavBar,
      defaultValue: false,
    );
    final transparentNavBarNight = await _settings.getBoolPref(
      PrefKeys.transparentNavBarNight,
      defaultValue: false,
    );
    if (!mounted) return;
    setState(() {
      _bgImage = bgImage;
      _bgImageNight = bgImageNight;
      _transparentNavBar = transparentNavBar;
      _transparentNavBarNight = transparentNavBarNight;
      _loading = false;
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final colors = ref.watch(themeColorsProvider);
    return AppScaffold(
      topBar: LegadoAppBar(title: Text(AppStrings.customThemeTitle)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : IosGroupedBody(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  // === 自定义主题·白天（对齐原版 day category，themeConfigList
                  // 功能完整保留——UI_MD3_PLAN.md 第九节） ===
                  IosSectionHeader(AppStrings.customThemeDay),
                  IosGroup(
                    children: [
                      _colorTile(PrefKeys.cPrimary, AppStrings.primaryColor, colors),
                      _colorTile(PrefKeys.cAccent, AppStrings.accentColor, colors),
                      _colorTile(
                        PrefKeys.cPrimaryText,
                        AppStrings.primaryTextColor,
                        colors,
                        subtitle: _fontColorHint,
                      ),
                      _colorTile(
                        PrefKeys.cSecondaryText,
                        AppStrings.secondaryTextColor,
                        colors,
                        subtitle: _fontColorHint,
                      ),
                      _colorTile(
                        PrefKeys.cBackground,
                        AppStrings.bgColor,
                        colors,
                        isBackground: true,
                      ),
                      _colorTile(PrefKeys.cBBackground, AppStrings.navBarColor, colors),
                      IosListTile(
                        icon: Symbols.wallpaper_rounded,
                        title: AppStrings.backgroundImages,
                        subtitle: _bgImage.isEmpty
                            ? AppStrings.notSetLabel
                            : _bgImage,
                        onTap: () => _showBgImageDialog(PrefKeys.bgImage),
                      ),
                      SettingSwitchRow(
                        title: AppStrings.transparentNavBar,
                        subtitle: _androidOnly,
                        value: _transparentNavBar,
                        onChanged: (v) {
                          setState(() => _transparentNavBar = v);
                          _settings.setBoolPref(PrefKeys.transparentNavBar, v);
                        },
                      ),
                      IosListTile(
                        icon: Symbols.save_rounded,
                        title: AppStrings.saveDayTheme,
                        subtitle: AppStrings.saveDayThemeDesc,
                        onTap: () => _saveTheme(isNight: false),
                      ),
                    ],
                  ),

                  // === 自定义主题·夜间（对齐原版 night category）===
                  IosSectionHeader(AppStrings.customThemeNight),
                  IosGroup(
                    children: [
                      _colorTile(
                        PrefKeys.cNPrimary,
                        AppStrings.primaryColor,
                        colors,
                        isNight: true,
                      ),
                      _colorTile(
                        PrefKeys.cNAccent,
                        AppStrings.accentColor,
                        colors,
                        isNight: true,
                      ),
                      _colorTile(
                        PrefKeys.cNPrimaryText,
                        AppStrings.primaryTextColor,
                        colors,
                        isNight: true,
                        subtitle: _fontColorHint,
                      ),
                      _colorTile(
                        PrefKeys.cNSecondaryText,
                        AppStrings.secondaryTextColor,
                        colors,
                        isNight: true,
                        subtitle: _fontColorHint,
                      ),
                      _colorTile(
                        PrefKeys.cNBackground,
                        AppStrings.bgColor,
                        colors,
                        isNight: true,
                        isBackground: true,
                      ),
                      _colorTile(
                        PrefKeys.cNBBackground,
                        AppStrings.navBarColor,
                        colors,
                        isNight: true,
                      ),
                      IosListTile(
                        icon: Symbols.wallpaper_rounded,
                        title: AppStrings.backgroundImages,
                        subtitle: _bgImageNight.isEmpty
                            ? AppStrings.notSetLabel
                            : _bgImageNight,
                        onTap: () => _showBgImageDialog(PrefKeys.bgImageN),
                      ),
                      SettingSwitchRow(
                        title: AppStrings.transparentNavBar,
                        subtitle: _androidOnly,
                        value: _transparentNavBarNight,
                        onChanged: (v) {
                          setState(() => _transparentNavBarNight = v);
                          _settings.setBoolPref(
                            PrefKeys.transparentNavBarNight,
                            v,
                          );
                        },
                      ),
                      IosListTile(
                        icon: Symbols.save_rounded,
                        title: AppStrings.saveNightTheme,
                        subtitle: AppStrings.saveNightThemeDesc,
                        onTap: () => _saveTheme(isNight: true),
                      ),
                    ],
                  ),
                  IosSectionFooter(AppStrings.bgImageWallpaperFooter),
                ],
              ),
            ),
    );
  }

  /// 颜色配置行（值为空时显示"默认"，否则显示色块）
  Widget _colorTile(
    String key,
    String title,
    ThemeColorsState colors, {
    bool isNight = false,
    bool isBackground = false,
    String? subtitle,
  }) {
    final value = colors.valueOf(key);
    final isUnset = value == null || value == 0;
    return IosListTile(
      key: ValueKey('theme-color-$key'),
      icon: Symbols.palette_rounded,
      title: title,
      subtitle: subtitle,
      value: isUnset ? AppStrings.defaultLabel : null,
      trailing: isUnset
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Color(value),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
              ],
            ),
      onTap: () => _showColorPicker(
        key,
        title,
        isNight: isNight,
        isBackground: isBackground,
      ),
    );
  }

  /// 预设色板选择器（对齐原版 ColorPreference preset 对话框 + 背景明暗校验）
  Future<void> _showColorPicker(
    String key,
    String title, {
    required bool isNight,
    required bool isBackground,
  }) async {
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 300,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in kContainerColorPresets)
                InkWell(
                  key: ValueKey('theme-color-preset-$c'),
                  onTap: () => Navigator.pop(ctx, c),
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Theme.of(ctx).colorScheme.outlineVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              ref.read(themeColorsProvider.notifier).setColor(key, null);
              Navigator.pop(ctx);
            },
            child: Text(AppStrings.restoreDefault),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppStrings.cancel),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    if (isBackground) {
      final isLight =
          ThemeData.estimateBrightnessForColor(Color(selected)) ==
          Brightness.light;
      if (!isNight && !isLight) {
        _toast(AppStrings.dayBgTooDark);
        return;
      }
      if (isNight && isLight) {
        _toast(AppStrings.nightBgTooBright);
        return;
      }
    }
    await ref.read(themeColorsProvider.notifier).setColor(key, selected);
  }

  Future<List<Map<String, dynamic>>> _loadThemeList() async {
    final raw = await _settings.getStringPref(_themeListKey);
    if (raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [for (final item in decoded) item as Map<String, dynamic>];
    } catch (e) {
      debugPrint('CustomThemeScreen._loadThemeList 解析异常: $e');
      return [];
    }
  }

  Future<void> _saveTheme({required bool isNight}) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isNight ? AppStrings.saveNightTheme : AppStrings.saveDayTheme),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(hintText: AppStrings.themeName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(AppStrings.confirm),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final colors = ref.read(themeColorsProvider);
    final list = await _loadThemeList();
    list.add({
      'name': name,
      'isNight': isNight,
      'primary': isNight ? colors.primaryNight : colors.primary,
      'accent': isNight ? colors.accentNight : colors.accent,
      'background': isNight ? colors.backgroundNight : colors.background,
      'bottomBackground': isNight
          ? colors.bottomBackgroundNight
          : colors.bottomBackground,
      'primaryText': isNight
          ? colors.primaryTextColorNight
          : colors.primaryTextColor,
      'secondaryText': isNight
          ? colors.secondaryTextColorNight
          : colors.secondaryTextColor,
    });
    await _settings.setStringPref(_themeListKey, jsonEncode(list));
    _toast(AppStrings.themeSavedNamed(name));
  }

  /// 背景图片选择/删除（对齐原版 backgroundImage；经 ThemeColorsNotifier
  /// 驱动 MaterialApp 全局壁纸即时生效）
  Future<void> _showBgImageDialog(String key) async {
    final isNight = key == PrefKeys.bgImageN;
    final current = isNight ? _bgImageNight : _bgImage;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(AppStrings.backgroundImages),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'select'),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(AppStrings.pickImage),
            ),
          ),
          if (current.isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(AppStrings.delete),
              ),
            ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'select') {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        dialogTitle: AppStrings.pickBackgroundImage,
      );
      final path = result?.files.single.path;
      if (path == null || !mounted) return;
      setState(() {
        if (isNight) {
          _bgImageNight = path;
        } else {
          _bgImage = path;
        }
      });
      final notifier = ref.read(themeColorsProvider.notifier);
      if (isNight) {
        await notifier.setBgImage(night: path);
      } else {
        await notifier.setBgImage(day: path);
      }
    } else if (action == 'delete') {
      setState(() {
        if (isNight) {
          _bgImageNight = '';
        } else {
          _bgImage = '';
        }
      });
      final notifier = ref.read(themeColorsProvider.notifier);
      if (isNight) {
        await notifier.setBgImage(night: '');
      } else {
        await notifier.setBgImage(day: '');
      }
    }
  }
}
