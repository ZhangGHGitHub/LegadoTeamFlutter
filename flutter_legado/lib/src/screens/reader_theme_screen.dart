// 阅读主题列表页（批38｜参考版阅读主题列表管理）
//
// 参考依据（legado-with-MD3）：
// - `ui/book/read/sheet/ThemeListContent.kt`：网格/流式两种布局、网格列数
//   2..6（⋮ 菜单原地翻页选择）、多选管理底栏（全选/反选/删除/导出/分享/
//   置顶置底）、删除二次确认、定位当前/回顶/回底悬浮钮、内置预设钉死
//   （不可删/不可拖/不可勾选）、新建 `+` 卡；
// - `ui/book/read/sheet/GlobalThemePage.kt`：阅读设置内「阅读主题」入口；
// - `ReadStyleDelegate.kt`：单份导出/分享、名称回落「阅读主题」；
// - `PreferKey.themeGridColumns`：列数持久化键。
//
// 与参考版的差异（本批 MVP 范围，见交付说明）：
// - 参考版「列表」是名字 chip 流式布局、网格是背景图预览卡；我方无背景图
//   能力，网格卡改为「背景色 + 文字色样张」，列表保持 chip 形态；
// - 搜索框已实现（批8b）；长按进背景样式配置已实现（对齐参考版
//   BgTextConfigSheet：操作行 编辑/删除/恢复/导入/导出 + 背景色编辑，
//   另保留我方既有的「分享」动作卡——参考版面板无此项；「恢复」= 弹
//   内置预设选择列表、选定后把预设内容整份应用到该主题（对齐参考版
//   showPresetDialog + ApplyPresetTheme，不删除任何主题；「UI 四项对齐」
//   审查轮二第一项）；参考版的日夜双色背景/深色状态栏图标已实现
//   （2026-12-27 批「阅读主题四项设置」第 1/4 项：面板日/夜胶囊色块 +
//   深色状态栏图标开关，交互对齐参考版 TinyColorModeSettingItem/
//   TinySwitchSettingItem）；背景图片/背景透明度已实现（2026-12-27 批
//   「背景图片/背景透明度」：日/夜双卡片选图/清除 + 0..100 透明度滑条，
//   交互对齐参考版 TinyBgImageModeSettingItem/TinySliderSettingItem；
//   引用背景图的主题导出/分享打包为 zip 主题包（config.json + 图片裸
//   文件名），导入按 PK 头识别 zip 解包恢复图片；纯 JSON 旧格式仍可
//   导入）；日夜切换钮未实现；
// - 内置主题不可重命名/删除/排序/改背景色（与参考版预设钉死一致）；
//   例外：「恢复 → 应用预设」按参考版语义可整份替换内置主题内容
//   （内容级覆盖单独持久化，id/列表位置/钉死属性不变）。
//
// 编写：全栈工程师（批38） ｜ 2026-10-29
// 背景样式配置面板（批「UI 四项对齐」第一项）：长按入口 + 背景色编辑
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection, SliverConstraints;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import '../models/reader_theme.dart';
import '../providers/reader/reader_notifier.dart';
import '../providers/reader/reader_theme_notifier.dart';
// [背景图片/背景透明度] 选图/图片落盘/主题包 zip 编解码
import '../services/container_image_picker.dart';
import '../services/export_file_service.dart';
import '../services/reader_background_image_store.dart';
import '../services/reader_theme_package.dart';
import '../services/reader_theme_service.dart';
import 'reader_config_panel.dart';
import '../utils/error_message.dart';

/// 背景样式配置面板可选色板
///
/// 与 `reader_settings_sheet.dart` 的自定义配色色板保持一致（该色板为其
/// State 类私有常量，此处镜像一份，改动时需同步）。
const List<Color> _themeBgPalette = <Color>[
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

/// 清除背景图时恢复的默认背景色（参考版 BgTextConfigSheet onClearImage：
/// 清日图写 `BgStr("#EEEEEE")`、清夜图写 `BgStrNight("#000000")`，与
/// ReadBookConfig 默认值 `bgStr`/`bgStrNight` 一致）
const int _defaultDayBgColor = 0xFFEEEEEE;
const int _defaultNightBgColor = 0xFF000000;

/// 阅读主题列表页
class ReaderThemeScreen extends ConsumerStatefulWidget {
  const ReaderThemeScreen({super.key});

  @override
  ConsumerState<ReaderThemeScreen> createState() => _ReaderThemeScreenState();
}

class _ReaderThemeScreenState extends ConsumerState<ReaderThemeScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  /// 规范化后的搜索词（trim + 小写；空 = 不过滤）
  String _searchQuery = '';

  /// 每个主题一个 GlobalKey，供「定位当前」做 ensureVisible
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  /// 网格/列表布局（对齐参考版：本次打开有效，不持久化）
  bool _gridMode = true;

  /// 管理态（多选）
  bool _manageMode = false;

  /// 管理态勾选的主题 id（只允许自建主题）
  final Set<String> _selectedIds = <String>{};

  /// 应用主题进行中（防连点重复落盘）
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ensureConfigLoaded());
    // [背景图片] 预热图片基目录缓存：面板卡片预览经 resolveSync 同步
    // 解析相对标识（失败静默，预览回落「无图」图标）
    unawaited(ReaderBackgroundImageStore.ensureWarm());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  // ===== 搜索过滤 =====

  /// 主题名不区分大小写匹配；内置与自建主题均参与
  bool _matchesQuery(ReaderTheme theme, String query) =>
      query.isEmpty || theme.name.toLowerCase().contains(query);

  List<ReaderTheme> _filteredThemes(List<ReaderTheme> themes) {
    if (_searchQuery.isEmpty) return themes;
    return <ReaderTheme>[
      for (final theme in themes)
        if (_matchesQuery(theme, _searchQuery)) theme,
    ];
  }

  /// 搜索变化：先算可见自建 id，再裁剪已选（与高亮批量先例一致）
  void _onSearchChanged(String value) {
    final query = value.trim().toLowerCase();
    final visibleCustomIds = <String>{
      for (final theme in ref.read(readerThemeProvider).themes)
        if (!theme.builtIn && _matchesQuery(theme, query)) theme.id,
    };
    setState(() {
      _searchQuery = query;
      _selectedIds.retainAll(visibleCustomIds);
    });
  }

  void _clearSearch() {
    _searchController.clear();
    _onSearchChanged('');
  }

  /// 主题页可能先于阅读页打开：排版配置未加载时兜底自加载
  Future<void> _ensureConfigLoaded() async {
    if (ref.read(readerAdvConfigProvider) != null) return;
    final cfg = await ReaderAdvancedConfig.load();
    if (!mounted) return;
    ref.read(readerAdvConfigProvider.notifier).apply(cfg);
  }

  // ===== 当前样式快照 =====

  /// 由当前阅读页状态构建样式快照（新建主题用；含 prefs 正文字体）
  Future<ReaderThemeStyle> _snapshotCurrentStyle() async {
    final readerState = ref.read(readerNotifierProvider);
    var adv = ref.read(readerAdvConfigProvider);
    adv ??= await ReaderAdvancedConfig.load();
    final prefs = await SharedPreferences.getInstance();
    final fontFamily = prefs.getString('reader_font_family') ?? '';
    return _styleFromCurrent(readerState, adv, fontFamily);
  }

  /// 由阅读页状态 + 排版配置组装主题样式
  ReaderThemeStyle _styleFromCurrent(
    ReaderState readerState,
    ReaderAdvancedConfig adv,
    String fontFamily,
  ) {
    return ReaderThemeStyle(
      fontSize: readerState.fontSize,
      lineHeight: readerState.lineHeight,
      backgroundColor: readerState.backgroundColor.toARGB32(),
      textColor: adv.customTextColor,
      fontFamily: fontFamily,
      titleFont: adv.titleFont,
      letterSpacing: adv.letterSpacing,
      paragraphIndent: adv.paragraphIndent,
      paragraphSpacing: adv.paragraphSpacing,
      marginTop: adv.pageMarginTop,
      marginBottom: adv.pageMarginBottom,
      marginLeft: adv.pageMarginLeft,
      marginRight: adv.pageMarginRight,
      textBold: adv.textBold,
      italic: adv.italic,
    );
  }

  // ===== 应用主题 =====

  /// 应用主题：字号/行距/背景走 ReaderNotifier，排版走 ReaderAdvancedConfig，
  /// 正文字体写 prefs（ReaderPageView 在下一次布局读取并重载自定义字体）
  ///
  /// [showMessage] 为 false 时不弹「已应用」提示（「恢复默认」等复合操作自己
  /// 汇总一条提示，避免连续两条 SnackBar 互相覆盖）。
  Future<void> _applyTheme(ReaderTheme theme, {bool showMessage = true}) async {
    if (_applying) return;
    setState(() => _applying = true);
    try {
      final style = theme.style;
      // 先取主题亮度：后续 await 之后不再跨 async gap 使用 BuildContext
      final isNight = Theme.of(context).brightness == Brightness.dark;
      final readerNotifier = ref.read(readerNotifierProvider.notifier);
      readerNotifier.updateFontSize(style.fontSize);
      readerNotifier.updateLineHeight(style.lineHeight);

      // [日夜双色背景] 背景走命名主题通道：applyThemeBackground 置位通道
      // 标志并按当前日夜模式解析主题日/夜色（对齐参考版
      // ReadStyleResolver.currentBackground 语义），同时同步既有 chip
      // 链路（命中预设走索引、否则走自定义），背景 chip 选中态保持一致
      await readerNotifier.applyThemeBackground(style);

      // [日夜双色背景] 文字色日夜分桶（custom_text_color 已随布局字段
      // 分桶）：主题日文字色写日桶、夜文字色（未设置继承日）写夜桶；
      // 共用布局：日/夜文字色同样分别保存（日值→共用桶、夜值→夜槽键），
      // 阅读页按当前模式取用（对齐参考版 ReadStyleResolver：
      // textColor/textColorNight 按模式解析，与布局是否共用无关）。
      // 当前模式桶最后写（同时复位 reader_layout_is_night 标志）
      final base =
          ref.read(readerAdvConfigProvider) ??
          await ReaderAdvancedConfig.load();
      final ReaderAdvancedConfig adv;
      if (base.shareLayout) {
        // 共用布局：withThemeStyle 在 shareLayout 下同时写入日值
        // （customTextColor）与夜值（nightCustomTextColor），save 将
        // 两值分别持久化到共用桶与夜槽键
        adv = base.withThemeStyle(style);
        await adv.save(isNight: isNight);
      } else {
        final dayCfg = (await ReaderAdvancedConfig.load(
          isNight: false,
        )).withThemeStyle(style);
        await dayCfg.save(isNight: false);
        final nightCfg = (await ReaderAdvancedConfig.load(
          isNight: true,
        )).withThemeStyle(_nightTextTextStyle(style));
        await nightCfg.save(isNight: true);
        adv = isNight ? nightCfg : dayCfg;
        await adv.save(isNight: isNight);
      }
      if (!mounted) return;
      ref.read(readerAdvConfigProvider.notifier).apply(adv);

      final prefs = await SharedPreferences.getInstance();
      if (style.fontFamily.isEmpty) {
        await prefs.remove('reader_font_family');
      } else {
        await prefs.setString('reader_font_family', style.fontFamily);
      }

      await ref.read(readerThemeProvider.notifier).markCurrent(theme.id);
      if (!mounted || !showMessage) return;
      _showSnack(AppStrings.themeAppliedQuote(theme.name));
    } catch (e) {
      if (mounted) _showSnack(AppStrings.applyThemeFailed(errorMessage(e)));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// [日夜双色背景] 夜间文字色取值快照：夜桶用主题夜文字色
  /// （未设置继承日文字色语义，含 0=自动），见
  /// `ReaderThemeStyleApply.effectiveNightTextColor`
  static ReaderThemeStyle _nightTextTextStyle(ReaderThemeStyle style) =>
      style.copyWith(textColor: style.effectiveNightTextColor);

  // ===== 新建 / 重命名 / 删除 / 排序 =====

  Future<void> _createTheme() async {
    final themeName = await _askName(
      title: AppStrings.newTheme,
      initialValue: AppStrings.themeDefaultName(
        ref.read(readerThemeProvider).customThemes.length + 1,
      ),
      hint: AppStrings.themeSaveAsHint,
    );
    if (themeName == null) return;
    final style = await _snapshotCurrentStyle();
    if (!mounted) return;
    final theme = await ref
        .read(readerThemeProvider.notifier)
        .addTheme(name: themeName, style: style);
    if (!mounted) return;
    _showSnack(AppStrings.themeCreated(theme.name));
    _scrollToBottomSoon();
  }

  Future<void> _renameTheme(ReaderTheme theme) async {
    final newName = await _askName(
      title: AppStrings.renameTheme,
      initialValue: theme.name,
      hint: AppStrings.themeName,
    );
    if (newName == null) return;
    final actualName = await ref
        .read(readerThemeProvider.notifier)
        .renameTheme(theme.id, newName);
    if (!mounted) return;
    _showSnack(
      actualName == null
          ? AppStrings.renameFailed
          : AppStrings.themeRenamed(actualName),
    );
  }

  Future<void> _confirmDelete(Set<String> ids) async {
    if (ids.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.deleteTheme),
        content: Text(AppStrings.deleteThemesConfirm(ids.length)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppStrings.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final count = await ref
        .read(readerThemeProvider.notifier)
        .deleteThemes(ids);
    if (!mounted) return;
    setState(() => _selectedIds.removeAll(ids));
    _showSnack(AppStrings.themesDeleted(count));
  }

  Future<void> _moveSelected(int delta) async {
    if (_selectedIds.length != 1) return;
    await ref
        .read(readerThemeProvider.notifier)
        .moveTheme(_selectedIds.single, delta);
  }

  Future<void> _moveSelectedToEdge({required bool toTop}) async {
    if (_selectedIds.isEmpty) return;
    await ref
        .read(readerThemeProvider.notifier)
        .moveThemesToEdge(_selectedIds, toTop: toTop);
  }

  /// 恢复默认主题
  ///
  /// 语义与字面一致（批38b 审查 P2-4）：「恢复默认」= 清空用户自建主题 +
  /// 把当前阅读样式应用为内置默认（预设1），而不是只删数据、阅读样式留在
  /// 用户最后一次的自定义状态。
  ///
  /// 入口（「UI 四项对齐」审查轮二第一项后）：仅应用栏「更多」菜单
  /// 「恢复默认主题」。背景样式配置面板的「恢复」已改为参考版语义的
  /// 「应用内置预设」（见 [_showPresetRestore]），不再调用本方法。
  Future<void> _restoreDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.restoreDefaultTheme),
        content: Text(AppStrings.restoreDefaultThemeConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppStrings.restore),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(readerThemeProvider.notifier).restoreDefaults();
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    // 内置默认 = 预设1（kBuiltInReaderThemes 顺序固定：微信读书、预设1..4）
    final defaultTheme = kBuiltInReaderThemes.firstWhere(
      (theme) => theme.id == 'builtin-preset-1',
      orElse: () => kBuiltInReaderThemes[1],
    );
    await _applyTheme(defaultTheme, showMessage: false);
    if (!mounted) return;
    _showSnack(AppStrings.themeDefaultsRestored(defaultTheme.name));
  }

  // ===== 导入 / 导出 / 分享 =====

  Future<void> _importFromFile() async {
    try {
      // [背景图片 | 复审] 统一网页平台判断（在读取文件之前生效）：
      // - 网页平台不要求选择器返回内容时，返回的「路径」是 data: 数据
      //   地址（非文件路径），按路径读取会失败——故网页平台要求选择器
      //   直接返回文件内容（纯文本主题文件很小，无内存问题）；
      // - 主题包（zip）网页平台不支持：选中 zip 文件时直接给出明确提示，
      //   不读取文件内容。
      final isWeb = ReaderThemePackage.isWebPlatform;
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        // [背景图片] 主题包（zip：config.json + 背景图）与既有纯 JSON
        // 双形态均可选；zip 按 PK 魔数头识别（见 _isZipBytes）
        allowedExtensions: const ['json', 'zip'],
        // 原生平台不预读整文件字节（先按平台文件大小做上限拦截）；
        // 网页平台由选择器直接返回文件内容（withData）
        withData: isWeb,
      );
      if (!mounted) return;
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      // [背景图片] 网页平台：主题包（zip）在读取文件之前拦截（仅按文件
      // 名判断，不读取文件内容），给出与解包入口一致的「不支持」提示
      if (isWeb && ReaderThemePackage.isZipFileName(file.name)) {
        _showSnack(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageWebUnsupported,
          ),
        );
        return;
      }
      // [背景图片] 导入前文件大小上限（主题包 zip ≤ 128MB；超限按主题包
      // 无效提示，不读入内存）
      if (file.size > ReaderThemePackage.maxArchiveBytes) {
        _showSnack(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageInvalid,
          ),
        );
        return;
      }
      final bytes = await _readPickedFileBytes(file);
      if (!mounted) return;
      if (bytes == null) {
        _showSnack(AppStrings.readFileFailed);
        return;
      }
      if (bytes.length > ReaderThemePackage.maxArchiveBytes) {
        _showSnack(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageInvalid,
          ),
        );
        return;
      }
      // [背景图片] zip 主题包：解包（图片经 ReaderBackgroundImageStore
      // 落盘为可迁移标识、缺失实体回落纯色；解压限额见
      // ReaderThemePackage）→ 还原 JSON 走既有导入链路；导入失败时回收
      // 本次新落盘的图片
      if (_isZipBytes(bytes)) {
        final ReaderThemeImportPackage package;
        try {
          package = await ReaderThemePackage.decodeZipToImportJson(bytes);
        } on UnsupportedError catch (e) {
          // 网页平台不支持 zip 主题包（解压限额在网页上无效）：给出明确
          // 原因（JSON 主题导入不受影响）
          if (mounted) {
            _showSnack(
              AppStrings.importFailedShortWithReason(e.message ?? ''),
            );
          }
          return;
        } on FormatException catch (e) {
          if (mounted) {
            _showSnack(AppStrings.importFailedShortWithReason(e.message));
          }
          return;
        } catch (_) {
          if (mounted) {
            _showSnack(
              AppStrings.importFailedShortWithReason(
                AppStrings.readerThemePackageInvalid,
              ),
            );
          }
          return;
        }
        await _doImport(
          package.json,
          rollbackImageIds: package.storedImageIds,
        );
        return;
      }
      await _doImport(utf8.decode(bytes, allowMalformed: true));
    } catch (e) {
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(errorMessage(e)));
      }
    }
  }

  /// 读取已选文件字节（兼容网页平台）：
  ///
  /// - 选择器已返回文件内容（网页平台 `withData: true` / 测试桩）→ 直接使用；
  /// - 网页平台未返回内容时 `path` 是 `data:` 数据地址（不是文件路径）→
  ///   解码 data URL；`blob:` 等地址无法在 Dart 侧读取 → null；
  /// - 原生平台按文件路径读取。
  Future<Uint8List?> _readPickedFileBytes(PlatformFile file) async {
    final bytes = file.bytes;
    if (bytes != null) return bytes;
    final path = file.path;
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('data:')) return _decodeDataUrl(path);
    if (ReaderThemePackage.isWebPlatform) return null;
    return File(path).readAsBytes();
  }

  /// 解码 `data:` URL（网页平台选择器未返回内容时的 path 形态）
  Uint8List? _decodeDataUrl(String url) {
    final comma = url.indexOf(',');
    if (comma < 0) return null;
    final meta = url.substring(5, comma);
    final data = url.substring(comma + 1);
    try {
      if (meta.toLowerCase().contains(';base64')) {
        return base64Decode(data);
      }
      return Uint8List.fromList(utf8.encode(Uri.decodeComponent(data)));
    } catch (_) {
      return null;
    }
  }

  /// zip 魔数头（`PK\x03\x04`）：区分主题包与纯 JSON 文本
  bool _isZipBytes(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04;

  Future<void> _importFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text;
    if (text == null || text.trim().isEmpty) {
      _showSnack(AppStrings.clipboardNoThemeJson);
      return;
    }
    await _doImport(text);
  }

  Future<void> _doImport(
    String raw, {
    List<String> rollbackImageIds = const <String>[],
  }) async {
    try {
      final imported = await ref
          .read(readerThemeProvider.notifier)
          .importThemes(raw);
      if (!mounted) return;
      _showSnack(AppStrings.themesImported(imported.length));
      _scrollToBottomSoon();
    } on FormatException catch (e) {
      await _rollbackStoredImages(rollbackImageIds);
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(e.message));
      }
    } catch (e) {
      await _rollbackStoredImages(rollbackImageIds);
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(errorMessage(e)));
      }
    }
  }

  /// [背景图片] 主题包导入失败：回收本次解包新落盘、未被任何主题引用的
  /// 图片（成功导入的图片已随主题入库，不回收）
  Future<void> _rollbackStoredImages(List<String> ids) async {
    if (ids.isEmpty) return;
    final referenced = <String>{};
    try {
      for (final theme in ref.read(readerThemeProvider).themes) {
        final day = theme.style.bgImage.trim();
        final night = theme.style.nightBgImage.trim();
        if (day.isNotEmpty) referenced.add(day);
        if (night.isNotEmpty) referenced.add(night);
      }
    } catch (_) {
      // 页面已关闭/引用不可读：新写入且尚未入库的图片仍可回收
    }
    for (final id in ids) {
      if (referenced.contains(id)) continue;
      await ReaderBackgroundImageStore.deleteOwned(id);
    }
  }

  Future<void> _exportThemes(List<ReaderTheme> themes) async {
    if (themes.isEmpty) return;
    final name = themes.length == 1
        ? themes.single.name
        : AppStrings.readingTheme;
    try {
      // [背景图片] 引用背景图的主题 → zip 主题包（config.json + 图片裸
      // 文件名，图片字段改写为包内裸名；对齐参考版 ReadStyleRepository
      // .export/addBackgroundFile 语义）；纯主题保持既有 JSON 直存链路
      if (ReaderThemePackage.needsPackage(themes)) {
        // [背景图片 | 复审] 网页平台不支持主题包（导出）：给出与导入一致
        // 的「不支持」提示，不生成不完整的主题包
        if (ReaderThemePackage.isWebPlatform) {
          _showSnack(
            AppStrings.exportFailedWithReason(
              AppStrings.readerThemePackageWebUnsupported,
            ),
          );
          return;
        }
        final zipBytes = await ReaderThemePackage.buildZip(themes);
        final service = const ExportFileService();
        final fileName = '${_safeFileName(name)}.zip';
        final tempPath = await service.writeTempFileBytes(
          fileName: fileName,
          bytes: zipBytes,
        );
        try {
          final saved = await service.saveExistingFile(
            sourcePath: tempPath,
            fileName: fileName,
          );
          if (!mounted) return;
          if (saved == null) return; // 用户取消
          _showSnack(AppStrings.themeExported(name));
        } finally {
          await service.deleteTemporaryFile(tempPath);
        }
        return;
      }
      final content = themes.length == 1
          ? ReaderThemeCodec.encode(themes.single)
          : const JsonEncoder.withIndent('  ').convert(<Map<String, dynamic>>[
              for (final theme in themes) theme.toJson(),
            ]);
      final saved = await const ExportFileService().saveToLocal(
        fileName: '${_safeFileName(name)}.json',
        content: content,
      );
      if (!mounted) return;
      if (saved == null) return; // 用户取消
      _showSnack(AppStrings.themeExported(name));
    } catch (e) {
      if (mounted) {
        _showSnack(AppStrings.exportFailedWithReason(errorMessage(e)));
      }
    }
  }

  Future<void> _shareThemes(List<ReaderTheme> themes) async {
    if (themes.isEmpty) return;
    final name = themes.length == 1
        ? themes.single.name
        : AppStrings.readingTheme;
    try {
      // [背景图片] 引用背景图的主题 → 分享 zip 主题包（与导出同打包：
      // config.json + 图片裸文件名；接收方按导入链路解包恢复图片）
      if (ReaderThemePackage.needsPackage(themes)) {
        // [背景图片 | 复审] 网页平台不支持主题包（分享）：给出与导入一致
        // 的「不支持」提示，不生成不完整的主题包
        if (ReaderThemePackage.isWebPlatform) {
          _showSnack(
            AppStrings.shareFailed(AppStrings.readerThemePackageWebUnsupported),
          );
          return;
        }
        final zipBytes = await ReaderThemePackage.buildZip(themes);
        final service = const ExportFileService();
        final tempPath = await service.writeTempFileBytes(
          fileName: '${_safeFileName(name)}.zip',
          bytes: zipBytes,
        );
        try {
          await Share.shareXFiles(<XFile>[
            XFile(tempPath, mimeType: 'application/zip'),
          ], subject: name);
        } finally {
          // 分享结束即清理临时文件；删除失败不影响分享结果
          await service.deleteTemporaryFile(tempPath);
        }
        return;
      }
      final content = themes.length == 1
          ? ReaderThemeCodec.encode(themes.single)
          : const JsonEncoder.withIndent('  ').convert(<Map<String, dynamic>>[
              for (final theme in themes) theme.toJson(),
            ]);
      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}${Platform.pathSeparator}${_safeFileName(name)}.json',
      );
      try {
        await file.writeAsString(content);
        await Share.shareXFiles(<XFile>[
          XFile(file.path, mimeType: 'application/json'),
        ], subject: name);
      } finally {
        // 分享结束即清理临时文件（系统分享已拿到副本/句柄）；删除失败不影响
        // 分享结果，也不向用户报错
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    } catch (e) {
      if (mounted) _showSnack(AppStrings.shareFailed(errorMessage(e)));
    }
  }

  /// 文件名净化：去掉 Windows/Android 文件系统非法字符
  String _safeFileName(String name) {
    final sanitized = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return sanitized.isEmpty ? AppStrings.readingTheme : sanitized;
  }

  // ===== 定位 / 回顶 / 回底 =====

  Future<void> _locateCurrent() async {
    final themeState = ref.read(readerThemeProvider);
    final id = themeState.currentId;
    if (id.isEmpty) return;
    // 过滤后当前主题不可见：直接不动（不报错），也不按全量下标滚错位置
    final visibleThemes = _filteredThemes(themeState.themes);
    final index = visibleThemes.indexWhere((theme) => theme.id == id);
    if (index < 0) return;
    final itemContext = _itemKeys[id]?.currentContext;
    if (itemContext != null) {
      await Scrollable.ensureVisible(
        itemContext,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: 0.5,
      );
      return;
    }
    // 网格是惰性构建：目标卡未构建时没有 context，先按网格代理自身几何
    // 精确算出目标行偏移滚到附近，等目标卡构建出 context 后再居中
    if (!_gridMode || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = _gridItemCenterOffset(
      index: index,
      columns: themeState.gridColumns,
      position: position,
      crossAxisExtent: _gridViewportWidth(position),
    );
    await _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    // 懒加载可能分帧构建目标卡：逐帧等待 context 出现再精确居中（最多 5 帧，
    // 目标行此时已在可视区内，正常 1~2 帧即命中）
    final builtContext = await _waitForItemContext(id);
    if (builtContext == null || !mounted) return;
    // builtContext 来自 GlobalKey 重新取到的目标卡，不是 State.context；
    // 上面的 mounted 已守住页面销毁，分析器的跨 async gap 提示属误报
    await Scrollable.ensureVisible(
      // ignore: use_build_context_synchronously
      builtContext,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: 0.5,
    );
  }

  /// 网格视口横向宽度（交叉轴）
  ///
  /// [ScrollPosition.viewportDimension] 是主轴（纵向）尺寸，不能当交叉轴用；
  /// 这里取滚动视图实际渲染宽度，网格代理据此算出与真实布局一致的列宽。
  double _gridViewportWidth(ScrollPosition position) {
    final renderObject = position.context.storageContext.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject.size.width;
    }
    return MediaQuery.sizeOf(context).width;
  }

  /// 目标卡中心在滚动轴上的位置（用网格代理几何计算，含行距与名称行）
  ///
  /// 直接请求 [ReaderThemeGrid.delegateFor] 的 `SliverGridLayout`：
  /// 卡片高度由代理按宽高比算出（名称行在卡片内部，不再手工 `/0.62 + 32`
  /// 重复加名称行、也不漏 [ReaderThemeGrid.gridSpacing] 的主轴行距）。
  /// `crossAxisExtent` 取减去网格左右内边距后的内容宽度，与实际
  /// `SliverPadding` 内的网格 sliver 一致。
  double _gridItemCenterOffset({
    required int index,
    required int columns,
    required ScrollPosition position,
    required double crossAxisExtent,
  }) {
    final delegate = ReaderThemeGrid.delegateFor(columns);
    final contentWidth =
        crossAxisExtent - ReaderThemeGrid.gridPadding.horizontal;
    final layout = delegate.getLayout(
      SliverConstraints(
        axisDirection: AxisDirection.down,
        growthDirection: GrowthDirection.forward,
        userScrollDirection: ScrollDirection.idle,
        scrollOffset: position.pixels,
        precedingScrollExtent: 0,
        overlap: 0,
        remainingPaintExtent: position.viewportDimension,
        crossAxisExtent: contentWidth,
        crossAxisDirection: AxisDirection.right,
        viewportMainAxisExtent: position.viewportDimension,
        remainingCacheExtent: position.viewportDimension + 250,
        cacheOrigin: -250,
      ),
    );
    final geometry = layout.getGeometryForChildIndex(index);
    final itemCenter =
        ReaderThemeGrid.gridPadding.top +
        geometry.scrollOffset +
        geometry.mainAxisExtent / 2;
    return (itemCenter - position.viewportDimension / 2).clamp(
      0.0,
      position.maxScrollExtent,
    );
  }

  /// 逐帧等待目标卡的 [GlobalKey] 拿到 context（最多 [attempts] 帧）
  Future<BuildContext?> _waitForItemContext(
    String id, {
    int attempts = 5,
  }) async {
    for (var i = 0; i < attempts; i++) {
      final context = _itemKeys[id]?.currentContext;
      if (context != null) return context;
      if (!mounted) return null;
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
    }
    return _itemKeys[id]?.currentContext;
  }

  Future<void> _scrollToEdge({required bool toBottom}) async {
    if (!_scrollController.hasClients) return;
    final target = toBottom ? _scrollController.position.maxScrollExtent : 0.0;
    await _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _scrollToBottomSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // ===== 交互辅助 =====

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<String?> _askName({
    required String title,
    required String initialValue,
    required String hint,
  }) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => _ThemeNameDialog(
        title: title,
        initialValue: initialValue,
        hint: hint,
      ),
    );
  }

  void _onThemeTap(ReaderTheme theme) {
    if (_manageMode) {
      // 内置主题钉死：管理态不可勾选
      if (theme.builtIn) return;
      setState(() {
        if (!_selectedIds.remove(theme.id)) _selectedIds.add(theme.id);
      });
      return;
    }
    // 应用进行中给出点击反馈，而不是静默吞掉（批38b 审查 P3-5）
    if (_applying) {
      _showSnack(AppStrings.applyingTheme);
      return;
    }
    unawaited(_applyTheme(theme));
  }

  /// 长按 = 选中（应用主题）并进入背景样式配置
  ///
  /// 对齐参考版语义（ThemeListContent「长按 = 选中并进入背景文字配置」→
  /// ReadStyleDelegate.openBgTextConfig：先 setStyleSelect 应用样式，再弹
  /// BgTextConfigSheet）。我方「应用样式」即 [_applyTheme]（静默，不弹
  /// 「已应用」提示，避免与面板操作提示互相覆盖）。
  Future<void> _onThemeLongPress(ReaderTheme theme) async {
    if (_manageMode) return;
    if (_applying) {
      _showSnack(AppStrings.applyingTheme);
      return;
    }
    await _applyTheme(theme, showMessage: false);
    if (!mounted) return;
    await _showBgTextConfig(theme);
  }

  /// 背景样式配置面板（对齐参考版 BgTextConfigSheet 的位置与样式）
  ///
  /// - 标题 = 样式名称（参考版 AppModalBottomSheet title=styleName）；
  /// - 操作行 = 编辑/删除/恢复/导入/导出/分享 六张动作卡（参考版
  ///   ActionCard：图标 + 文字，禁用态降透明度；删除对内置主题禁用，对应
  ///   参考版 `styleSelect >= 5` 的钉死规则；分享为我方既有入口，参考版
  ///   面板无此项，按用户要求保留，置于导出之后——与旧长按面板「导出、
  ///   分享」相邻次序一致）；六卡定宽 + 横向滚动，窄屏不挤压不溢出
  ///   （与参考版/我方管理态底栏处理密集操作条的做法一致）；
  /// - 设置区 = 深色状态栏图标开关 + 背景颜色日/夜胶囊行 + 背景图片日/夜
  ///   双卡片行 + 背景透明度滑条（次序对齐参考版 BgTextConfigSheet：
  ///   TinySwitchSettingItem → TinyColorModeSettingItem →
  ///   TinyBgImageModeSettingItem → TinySliderSettingItem；2026-12-27 批
  ///   「背景图片/背景透明度」实现，见文件头差异说明与行内注释）。
  ///
  /// 「恢复」对齐参考版：面板保持打开，弹预设选择列表对话框（见
  /// [_showPresetRestore]）；编辑/删除仍先关面板再走既有对话框流程
  /// （编辑后标题不再驻留面板；参考版编辑名称时面板保持打开）。
  ///
  /// 面板内容不快照（审查轮三第一项）：主题库是内容的唯一事实源，面板
  /// 每次构建与每次操作都经 [_liveThemeById] 按 id 重读最新内容，避免
  /// 「应用预设整份替换后，旧快照把预设设置覆盖回去」。
  Future<void> _showBgTextConfig(ReaderTheme theme) async {
    // [日夜双色背景] 日/夜胶囊的编辑模式（面板内独立切换，与 App 当前
    // 模式无关；初始值 = App 当前日夜，参考版 ColorModePill
    // remember(currentDarkMode) 语义）。闭包变量跨 StatefulBuilder
    // 重建持续，切日/夜后 setSheetState 重建即按新模式显示色块
    var capsuleIsNight = Theme.of(context).brightness == Brightness.dark;
    // [背景透明度] 滑条拖动草稿值（非 null = 正在拖动：面板显示草稿、阅读页
    // 预览草稿，松手落盘成功后才清回主题样式值）
    int? alphaDraft;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            // 每次构建按 id 重读最新内容：标题/标注/色块/禁用态取自当前
            // 主题库状态；操作后 setSheetState 触发重建即拿到应用预设或
            // 改色之后的新内容（参考版标题=styleName 为反应式状态，替换
            // 后随新内容显示）
            final live = _liveThemeById(theme.id) ?? theme;
            // 操作在「执行时刻」再重读一次（审查轮三第一项）：即使主题
            // 内容刚被「应用预设」/改背景色替换而面板尚未重建，导出/
            // 分享/编辑/改色等操作拿到的仍是主题库最新值，不存在过期
            // 窗口
            ReaderTheme latest() => _liveThemeById(theme.id) ?? live;
            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      live.name,
                      key: const ValueKey('bg-config-title'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      live.builtIn
                          ? AppStrings.builtInTheme
                          : AppStrings.customThemeLabel,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // 操作行（参考版 ActionCard 横排；六卡定宽 + 横向滚动，
                    // 窄屏放不下时滚动查看，见方法 doc）
                    SingleChildScrollView(
                      key: const ValueKey('bg-config-actions'),
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: <Widget>[
                          _BgConfigActionCard(
                            icon: Icons.edit_outlined,
                            label: AppStrings.edit,
                            enabled: !live.builtIn,
                            onTap: () {
                              Navigator.pop(sheetContext);
                              unawaited(_renameTheme(latest()));
                            },
                          ),
                          _BgConfigActionCard(
                            icon: Icons.delete_outline,
                            label: AppStrings.delete,
                            danger: true,
                            enabled: !live.builtIn,
                            onTap: () {
                              Navigator.pop(sheetContext);
                              unawaited(_confirmDelete(<String>{live.id}));
                            },
                          ),
                          _BgConfigActionCard(
                            icon: Icons.refresh_rounded,
                            label: AppStrings.restore,
                            // 恢复 = 弹内置预设选择列表（参考版
                            // showPresetDialog：面板保持打开，对话框叠于
                            // 其上）；选定后把预设内容整份应用到本主题，
                            // 不删除任何主题。旧「删除全部自建并重置」保留
                            // 在应用栏「更多」菜单「恢复默认主题」入口。
                            onTap: () => unawaited(
                              _showPresetRestore(
                                latest(),
                                onApplied: () {
                                  // 预设已整份替换主题内容：重建面板即
                                  // 按 id 重读到最新名称/样式
                                  if (sheetContext.mounted) {
                                    setSheetState(() {});
                                  }
                                },
                              ),
                            ),
                          ),
                          _BgConfigActionCard(
                            icon: Icons.download_outlined,
                            label: AppStrings.importLabel,
                            // 导入不关闭面板（参考版 onImportConfig 不收面板）
                            onTap: () => unawaited(_importFromFile()),
                          ),
                          _BgConfigActionCard(
                            icon: Icons.upload_file_outlined,
                            label: AppStrings.exportAction,
                            onTap: () => unawaited(
                              _exportThemes(<ReaderTheme>[latest()]),
                            ),
                          ),
                          _BgConfigActionCard(
                            icon: Icons.share_outlined,
                            label: AppStrings.shareAction,
                            // 分享 JSON：与旧长按面板行为一致（单份主题走
                            // _shareThemes 系统分享链路）；内置/自建主题均可
                            // 分享；不关闭面板（与导入/导出同排一致）
                            onTap: () => unawaited(
                              _shareThemes(<ReaderTheme>[latest()]),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // [深色状态栏图标] 开关行（面板次序对齐参考版
                    // BgTextConfigSheet：动作行 → 深色状态栏图标 →
                    // 背景颜色）；显示值与写入目标均按 App 当前日夜模式
                    // （上游原版 curStatusIconDark() 语义）；内置主题钉死
                    _buildDarkStatusIconRow(
                      context,
                      live.style,
                      editable: !live.builtIn,
                      onToggle: (dark) async {
                        final isNight =
                            Theme.of(sheetContext).brightness ==
                            Brightness.dark;
                        await _updateThemeStatusIcon(
                          latest(),
                          isNight: isNight,
                          dark: dark,
                        );
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    // [日夜双色背景] 背景颜色行（日/夜胶囊 + 色块；内置
                    // 主题钉死不可改）。面板次序对齐参考版 BgTextConfig-
                    // Sheet：动作行 → 深色状态栏图标 → 背景颜色 → 背景
                    // 图片（TinyBgImageModeSettingItem）→ 背景透明度
                    // （TinySliderSettingItem），见下方两行。
                    _buildBgColorModeRow(
                      context,
                      live.style,
                      capsuleIsNight: capsuleIsNight,
                      editable: !live.builtIn,
                      onToggleMode: () {
                        setSheetState(() {
                          capsuleIsNight = !capsuleIsNight;
                        });
                      },
                      onPickColor: (color) async {
                        // 以最新样式为底只改对应模式的背景色（应用预设后
                        // 的字号/文字色/行距等设置原样保留），落盘后重建
                        // 面板刷新色块。[背景图片] 选色即回颜色模式：
                        // 同时清空该模式图片引用（参考版 onColorSelected）
                        await _updateThemeBackground(
                          latest(),
                          color,
                          isNight: capsuleIsNight,
                        );
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    // [背景图片] 日/夜双卡片行（参考版 TinyBgImageMode-
                    // SettingItem：卡片高 56、预览图 + 日/夜标注 + 清除
                    // 圆钮；空态显示添加图标）。内置主题钉死不可点。
                    _buildBgImageRow(
                      context,
                      live.style,
                      editable: !live.builtIn,
                      onPick: (isNight) async {
                        await _pickBackgroundImage(
                          latest(),
                          isNight: isNight,
                        );
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                      },
                      onClear: (isNight) async {
                        await _clearBackgroundImage(
                          latest(),
                          isNight: isNight,
                        );
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    // [背景透明度] 0..100 滑条（参考版 TinySliderSetting-
                    // Item；默认 100；只作用于图片层，纯色背景不受影响）。
                    // 拖动中只预览（面板数值 + 阅读页显示，不落盘），松手
                    // 才写主题并应用（避免逐 tick 写 SharedPreferences）
                    _buildBgAlphaRow(
                      context,
                      displayAlpha: alphaDraft ?? live.style.bgAlpha,
                      editable: !live.builtIn,
                      onChanged: (alpha) {
                        setSheetState(() {
                          alphaDraft = alpha;
                        });
                        _previewBackgroundAlpha(alpha);
                      },
                      onChangeEnd: (alpha) async {
                        await _updateThemeAlpha(latest(), alpha);
                        if (sheetContext.mounted) {
                          setSheetState(() {
                            alphaDraft = null;
                          });
                        }
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 按 id 重读主题的最新内容（审查轮三第一项：面板不保留内容快照）
  ///
  /// 主题库（readerThemeProvider）是主题内容的唯一事实源：「恢复 → 应用
  /// 预设」整份替换内容、面板改背景色更新样式之后，库内即最新值。面板
  /// 每次构建与每次操作都按 id 重读，不存在「旧快照覆盖新内容」的过期
  /// 问题。主题已不存在时（面板生命周期内不会发生：删除先关面板）返回
  /// null，调用方回落打开面板时传入的快照。
  ReaderTheme? _liveThemeById(String id) {
    for (final theme in ref.read(readerThemeProvider).themes) {
      if (theme.id == id) return theme;
    }
    return null;
  }

  /// 背景样式配置面板「恢复」：弹出内置预设选择列表
  ///
  /// 对齐参考版 `BgTextConfigSheet`：恢复卡恒可点（参考版无内置门槛）→
  /// `AppAlertDialog`（标题=恢复）逐行列出各内置预设（背景色圆点 + 文字色
  /// 圆点 + 名称）→ 选定后 `ApplyPresetTheme`：预设内容（名称 + 全部样式
  /// 字段）整份应用到当前操作的主题，主题 id 与列表位置保留、不删除任何
  /// 主题；面板保持打开（参考版行为），标题/色块随新内容刷新。主题正是
  /// 当前使用者时阅读页立即更新（参考版 `emitConfigUpdate` 全量配置更新，
  /// 我方落点 = [_applyTheme] 全量应用）。
  ///
  /// 内置主题同样允许（参考版 `applyPreset` 无内置门槛，内置槽位可被整份
  /// 替换）：我方内置主题为代码常量，内容级覆盖单独持久化（见
  /// `ReaderThemeNotifier.applyPresetToTheme`），钉死属性不变。
  ///
  /// 旧「删除全部自建主题并重置为预设1」不再位于面板，保留在应用栏
  /// 「更多」菜单「恢复默认主题」入口（[_restoreDefaults]）。
  ///
  /// [onApplied] 在预设内容整份应用完成后回调（无参数——面板重建时会
  /// 按 id 重读最新内容，见 [_liveThemeById]，无需回传应用结果）。
  Future<void> _showPresetRestore(
    ReaderTheme theme, {
    required VoidCallback onApplied,
  }) async {
    final preset = await showDialog<ReaderTheme>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('preset-restore-dialog'),
        title: Text(AppStrings.restore),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final candidate in kBuiltInReaderThemes)
                _buildPresetRestoreRow(dialogContext, candidate, () {
                  Navigator.pop(dialogContext, candidate);
                }),
            ],
          ),
        ),
      ),
    );
    if (preset == null || !mounted) return;
    final applied = await ref
        .read(readerThemeProvider.notifier)
        .applyPresetToTheme(theme.id, preset);
    if (applied == null || !mounted) return;
    onApplied();
    // 当前使用者：阅读页立即更新（对齐参考版应用预设后的全量配置更新）
    if (ref.read(readerThemeProvider).currentId == theme.id) {
      await _applyTheme(applied, showMessage: false);
    }
  }

  /// 预设选择列表行（参考版 NormalCard 行：背景色圆点 + 文字色圆点 + 名称）
  Widget _buildPresetRestoreRow(
    BuildContext context,
    ReaderTheme preset,
    VoidCallback onTap,
  ) {
    // 文字色 0 = 跟随背景自动（无实色可示），回落黑色（参考版
    // curTextColor() 同口径回落 0xFF000000）
    final textColor = preset.style.textColor == 0
        ? const Color(0xFF000000)
        : Color(preset.style.textColor);
    return InkWell(
      key: ValueKey('preset-restore-row-${preset.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: <Widget>[
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: Color(preset.style.backgroundColor),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: textColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                preset.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// [深色状态栏图标] 面板开关行：标签 + 开关
  ///
  /// 显示值与写入目标均按 App 当前日夜模式（上游原版
  /// BgTextConfigDialog `curStatusIconDark()` 语义，规避参考版面板
  /// 「显示日值/写入按当前模式」的不一致 quirk）；内置主题钉死不可改。
  Widget _buildDarkStatusIconRow(
    BuildContext context,
    ReaderThemeStyle style, {
    required bool editable,
    required ValueChanged<bool> onToggle,
  }) {
    final isNight = Theme.of(context).brightness == Brightness.dark;
    final value = isNight ? style.darkStatusIconNight : style.darkStatusIcon;
    return Row(
      children: <Widget>[
        Expanded(child: Text(AppStrings.darkStatusIcon)),
        Switch(
          key: const ValueKey('bg-config-status-icon-switch'),
          value: value,
          onChanged: editable ? onToggle : null,
        ),
      ],
    );
  }

  /// [日夜双色背景] 面板背景色行：标签 + 日/夜胶囊色块
  ///
  /// 对齐参考版 TinyColorModeSettingItem/ColorModePill 交互：胶囊内含
  /// 日/夜两枚图标，点按胶囊切换编辑模式（面板内独立，与 App 当前模式
  /// 无关）；圆形旋钮显示当前所选模式的背景色，点按旋钮弹色板，选定
  /// 颜色写入对应模式的背景色字段（参考版选色即写 BgStr/BgStrNight）。
  /// 内置主题钉死：胶囊与旋钮均不响应。
  Widget _buildBgColorModeRow(
    BuildContext context,
    ReaderThemeStyle style, {
    required bool capsuleIsNight,
    required bool editable,
    required VoidCallback onToggleMode,
    required ValueChanged<Color> onPickColor,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final current = Color(
      capsuleIsNight
          ? style.effectiveNightBackgroundColor
          : style.backgroundColor,
    );
    return Row(
      children: <Widget>[
        Expanded(child: Text(AppStrings.bgColor)),
        GestureDetector(
          key: const ValueKey('bg-config-mode-pill'),
          onTap: editable ? onToggleMode : null,
          child: Container(
            width: 64,
            height: 32,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Stack(
              children: <Widget>[
                // 日/夜图标（不拦截手势：胶囊整体响应模式切换）
                Positioned.fill(
                  child: IgnorePointer(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: <Widget>[
                        Icon(
                          Icons.dark_mode_rounded,
                          size: 16,
                          color: !capsuleIsNight
                              ? colorScheme.onSurface
                              : colorScheme.onSurfaceVariant,
                        ),
                        Icon(
                          Icons.light_mode_rounded,
                          size: 16,
                          color: capsuleIsNight
                              ? colorScheme.onSurface
                              : colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
                // 颜色旋钮（参考版 tween 200ms 滑动）
                AnimatedAlign(
                  alignment: capsuleIsNight
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  child: GestureDetector(
                    key: const ValueKey('bg-config-swatch'),
                    behavior: HitTestBehavior.opaque,
                    onTap: editable
                        ? () => unawaited(
                            _showThemeColorPicker(
                              context,
                              current,
                              (color) => onPickColor(color),
                            ),
                          )
                        : null,
                    child: Container(
                      width: 24,
                      height: 24,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: current,
                        shape: BoxShape.circle,
                        border: Border.all(color: colorScheme.outlineVariant),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// [背景图片] 面板背景图行：标签 + 日/夜双卡片
  ///（参考版 TinyBgImageModeSettingItem：两枚等宽卡片并排，日/夜各一；
  /// 点卡片选图（替换该模式图片）、点清除圆钮回纯色；内置主题钉死）
  Widget _buildBgImageRow(
    BuildContext context,
    ReaderThemeStyle style, {
    required bool editable,
    required ValueChanged<bool> onPick,
    required ValueChanged<bool> onClear,
  }) {
    return Column(
      key: const ValueKey('bg-config-image-row'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(AppStrings.backgroundImages),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: _buildBgImageCard(
                context,
                label: AppStrings.bgImageDayLabel,
                stored: style.bgImage,
                hasImage: style.usesImageBackgroundFor(Brightness.light),
                editable: editable,
                onPick: () => onPick(false),
                onClear: () => onClear(false),
                cardKey: const ValueKey('bg-config-image-card-day'),
                clearKey: const ValueKey('bg-config-image-clear-day'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _buildBgImageCard(
                context,
                label: AppStrings.bgImageNightLabel,
                stored: style.nightBgImage,
                hasImage: style.usesImageBackgroundFor(Brightness.dark),
                editable: editable,
                onPick: () => onPick(true),
                onClear: () => onClear(true),
                cardKey: const ValueKey('bg-config-image-card-night'),
                clearKey: const ValueKey('bg-config-image-clear-night'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// [背景图片] 日/夜单卡（参考版 BgImageCard：高 56、surfaceContainerHigh
  /// 圆角底、预览图（解码宽封顶 240px，控内存）+ 左下白色阴影标注、右上
  /// 24dp 圆形清除钮；空态/文件缺失显示添加图标）
  ///
  /// 预览路径经 [ReaderBackgroundImageStore.isUsableSync] 校验（与保存、
  /// 导入、渲染同一「可用图片路径」口径，缺失/穿越路径不渲染）；空态时
  /// 标注改用主题 onSurfaceVariant 色（原白色标注在浅色面板底上看不清）。
  Widget _buildBgImageCard(
    BuildContext context, {
    required String label,
    required String stored,
    required bool hasImage,
    required bool editable,
    required VoidCallback onPick,
    required VoidCallback onClear,
    required Key cardKey,
    required Key clearKey,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final usable = hasImage && ReaderBackgroundImageStore.isUsableSync(stored);
    // 相对标识 → 绝对路径（[isUsableSync] 已校验存在/非空/无 `..` 穿越）
    final path = usable ? ReaderBackgroundImageStore.resolveSync(stored) : '';
    final labelStyle = usable
        ? const TextStyle(
            fontSize: 11,
            color: Colors.white,
            shadows: <Shadow>[
              Shadow(
                color: Colors.black54,
                blurRadius: 2,
                offset: Offset(0, 1),
              ),
            ],
          )
        : TextStyle(fontSize: 11, color: colorScheme.onSurfaceVariant);
    return GestureDetector(
      key: cardKey,
      behavior: HitTestBehavior.opaque,
      onTap: editable ? onPick : null,
      child: Container(
        height: 56,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (usable && path.isNotEmpty)
              Image.file(
                File(path),
                width: double.infinity,
                height: 56,
                fit: BoxFit.cover,
                cacheWidth: 240,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              )
            else
              Icon(Icons.add, size: 20, color: colorScheme.onSurfaceVariant),
            // 标注（有图：参考版白字 + 阴影叠预览图左下；无图：主题色）
            Positioned(
              left: 6,
              bottom: 4,
              child: Text(label, style: labelStyle),
            ),
            // 清除圆钮（参考版 24dp；仅有图且可编辑时显示）
            if (hasImage && editable)
              Positioned(
                right: 4,
                top: 4,
                child: GestureDetector(
                  key: clearKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: onClear,
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: const BoxDecoration(
                      color: Colors.black38,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// [背景透明度] 面板滑条行（参考版 TinySliderSettingItem：0..100、默认
  /// 100、右侧数值标注；内置主题钉死禁拖）。只影响图片层，纯色背景
  /// 不受影响（上游 upBg 顶层 alpha 同语义）。
  ///
  /// [displayAlpha]：当前显示值（拖动中为草稿值，松手后回落到主题样式
  /// 值）；[onChanged] 拖动过程中触发（只预览不落盘）；[onChangeEnd]
  /// 松手时触发（落盘 + 应用）。
  Widget _buildBgAlphaRow(
    BuildContext context, {
    required int displayAlpha,
    required bool editable,
    required ValueChanged<int> onChanged,
    required ValueChanged<int> onChangeEnd,
  }) {
    final alpha = displayAlpha.clamp(0, 100);
    return Column(
      key: const ValueKey('bg-config-alpha-row'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: Text(AppStrings.bgAlphaLabel)),
            Text(
              '$alpha',
              key: const ValueKey('bg-config-alpha-value'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        Slider(
          key: const ValueKey('bg-config-alpha-slider'),
          value: alpha.toDouble(),
          min: 0,
          max: 100,
          divisions: 100,
          label: '$alpha',
          onChanged: editable ? (v) => onChanged(v.round()) : null,
          onChangeEnd: editable ? (v) => onChangeEnd(v.round()) : null,
        ),
      ],
    );
  }

  /// 主题背景色板对话框（自绘色块，形态与阅读设置「自定义配色」一致）
  Future<void> _showThemeColorPicker(
    BuildContext context,
    Color initial,
    ValueChanged<Color> onPicked,
  ) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AppStrings.backgroundColorLabel),
        content: SingleChildScrollView(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final c in _themeBgPalette)
                _buildThemeColorBlock(
                  dialogContext,
                  c,
                  c.toARGB32() == initial.toARGB32(),
                  () {
                    Navigator.pop(dialogContext);
                    onPicked(c);
                  },
                ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(AppStrings.cancel),
          ),
        ],
      ),
    );
  }

  /// 色板色块（32×32，选中描边 + 对勾，同阅读设置面板形态）
  Widget _buildThemeColorBlock(
    BuildContext context,
    Color color,
    bool selected,
    VoidCallback onTap,
  ) {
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
            ? Icon(
                Icons.check,
                size: 16,
                color: color.computeLuminance() > 0.5
                    ? Colors.black54
                    : Colors.white70,
              )
            : null,
      ),
    );
  }

  /// 更新主题背景色（日/夜分字段）：落盘（既有主题库链路）+ 当前主题
  /// 即时应用到阅读页
  ///
  /// 只动背景色，不触字号/行距/排版/字体——正文测量、分页与手势完全不受
  /// 影响；背景在正文层之下按色绘制（既有渲染链路），不参与布局。
  /// [theme] 须为最新内容（面板经 [_liveThemeById] 按 id 重读后传入，
  /// 审查轮三第一项）；[isNight] 决定写入夜间还是日间背景色字段
  /// （参考版 TinyColorModeSettingItem 胶囊语义：选色即写当前模式字段）。
  /// [背景图片] 选色即回颜色模式（参考版 `onColorSelected`：BgStr=色值 +
  /// BgType(0)）：同时清空对应模式的图片引用与类型。
  /// 返回更新后的样式（内置主题原样返回）。
  Future<ReaderThemeStyle> _updateThemeBackground(
    ReaderTheme theme,
    Color color, {
    required bool isNight,
  }) async {
    final style = isNight
        ? theme.style.copyWith(
            nightBackgroundColor: color.toARGB32(),
            nightBgImage: '',
            bgTypeNight: 0,
          )
        : theme.style.copyWith(
            backgroundColor: color.toARGB32(),
            bgImage: '',
            bgType: 0,
          );
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(theme.id, style);
    if (!updated || !mounted) return theme.style;
    await _applyThemeBackgroundIfCurrent(theme.id, style);
    return style;
  }

  /// [背景图片] 为指定日/夜模式选择并落盘背景图（参考版
  /// `saveBackgroundImage` → `setCurrentBackgroundImageForMode` 语义：
  /// 复制到应用自有目录（内容哈希命名、可迁移），对应模式字段写
  /// type=2（文件图片）+ 标识；孤儿文件由 [ReaderThemeNotifier] 清理
  /// 钩子回收）
  ///
  /// 取消（选择器返回 null）静默；非法内容（空/超限/不可解码）提示
  /// 具体原因并保留旧图；选择器异常提示通用文案。
  /// 保存主题失败或页面已关闭时，回收本次新建（此前不存在）的图片文件，
  /// 不留孤儿；同内容图已存在（非本次新建）时不动它，避免误删引用。
  Future<void> _pickBackgroundImage(
    ReaderTheme theme, {
    required bool isNight,
  }) async {
    ContainerImagePick? pick;
    try {
      pick = await ContainerImagePicker.pick(
        maxBytes: ReaderBackgroundImageStore.maxBytes,
        dialogTitle: AppStrings.backgroundImages,
      );
    } on ContainerImagePickException catch (_) {
      if (mounted) _showSnack(AppStrings.bgImagePickFailed);
      return;
    }
    if (pick == null) return; // 用户取消：静默
    if (!mounted) return;
    final ({String id, bool created}) saved;
    try {
      saved = await ReaderBackgroundImageStore.storeBytesTracked(
        pick.bytes,
        originalName: pick.name,
      );
    } on FormatException catch (e) {
      // 空内容/超限/不可解码：提示具体原因，旧图保留
      if (mounted) _showSnack(e.message);
      return;
    } catch (e) {
      if (mounted) _showSnack(AppStrings.bgImagePickFailed);
      return;
    }
    final id = saved.id;
    if (!mounted) {
      // 落盘期间页面已关闭：主题不会更新，回收本次新建的图片
      if (saved.created) {
        await ReaderBackgroundImageStore.deleteOwned(id);
      }
      return;
    }
    // 选图期间主题库可能被其他入口变更：以最新内容为底写入
    final live = _liveThemeById(theme.id) ?? theme;
    final style = isNight
        ? live.style.copyWith(nightBgImage: id, bgTypeNight: 2)
        : live.style.copyWith(bgImage: id, bgType: 2);
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(live.id, style);
    if (!updated) {
      // 保存主题失败（主题已被删除等）：回收本次新建且未被引用的图片
      if (saved.created) await _discardNewImageIfUnreferenced(id);
      return;
    }
    if (!mounted) return; // 主题已保存（图片已被引用），仅不再回写界面
    await _applyThemeBackgroundIfCurrent(live.id, style);
  }

  /// [背景图片] 回收本次新建的图片（仅当未被任何主题引用；同内容图可能
  /// 已被其它主题引用，不能盲删）
  Future<void> _discardNewImageIfUnreferenced(String id) async {
    try {
      final themes = ref.read(readerThemeProvider).themes;
      final referenced = themes.any(
        (t) => t.style.bgImage.trim() == id || t.style.nightBgImage.trim() == id,
      );
      if (referenced) return;
    } catch (_) {
      // 页面已关闭/引用不可读：新建且未入库的图片直接回收
    }
    await ReaderBackgroundImageStore.deleteOwned(id);
  }

  /// [背景图片] 清除指定模式的背景图：回纯色模式（bgType=0、标识清空；
  /// 参考版 clearBgAndCache 语义——文件回收经主题库变更后的孤儿清理钩子）
  ///
  /// [背景图片] 对齐参考版 BgTextConfigSheet 清图回调（2026-12-28 核实）：
  /// 清日图同时把日间背景色恢复默认 `#EEEEEE`；清夜图把夜间背景色恢复
  /// 默认 `#000000`（参考版两个 ConfigUpdate 同帧生效，我方合并为单次
  /// 样式更新）。
  Future<void> _clearBackgroundImage(
    ReaderTheme theme, {
    required bool isNight,
  }) async {
    final live = _liveThemeById(theme.id) ?? theme;
    final style = isNight
        ? live.style.copyWith(
            nightBgImage: '',
            bgTypeNight: 0,
            nightBackgroundColor: _defaultNightBgColor,
          )
        : live.style.copyWith(
            bgImage: '',
            bgType: 0,
            backgroundColor: _defaultDayBgColor,
          );
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(live.id, style);
    if (!updated || !mounted) return;
    await _applyThemeBackgroundIfCurrent(live.id, style);
  }

  /// [背景透明度] 滑条拖动中的预览：只更新阅读页显示的透明度，不写主题
  /// /不落盘（松手后由 [_updateThemeAlpha] 保存并应用）
  void _previewBackgroundAlpha(int alpha) {
    ref.read(readerNotifierProvider.notifier).previewBackgroundAlpha(alpha);
  }

  /// [背景透明度] 更新主题 bgAlpha（0..100 钳制；参考版 BgAlpha 为日夜
  /// 共享单字段，不随胶囊模式分写）。只影响图片层，纯色背景不受影响
  /// （上游 upBg 顶层 alpha 同语义）。滑条松手（onChangeEnd）时写主题
  /// 并应用到阅读页（拖动过程只预览，避免逐 tick 写 SharedPreferences）。
  Future<void> _updateThemeAlpha(ReaderTheme theme, int alpha) async {
    final live = _liveThemeById(theme.id) ?? theme;
    final style = live.style.copyWith(bgAlpha: alpha.clamp(0, 100));
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(live.id, style);
    if (!updated || !mounted) return;
    await _applyThemeBackgroundIfCurrent(live.id, style);
  }

  /// [深色状态栏图标] 更新主题状态栏图标设置（按胶囊当前模式写字段，
  /// 参考版 withCurStatusIconDark 语义：写当前 App 模式的日/夜字段）
  Future<ReaderThemeStyle> _updateThemeStatusIcon(
    ReaderTheme theme, {
    required bool isNight,
    required bool dark,
  }) async {
    final style = isNight
        ? theme.style.copyWith(darkStatusIconNight: dark)
        : theme.style.copyWith(darkStatusIcon: dark);
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(theme.id, style);
    if (!updated || !mounted) return theme.style;
    // 当前主题：阅读页经 readerThemeProvider 监听重设状态栏图标，
    // 此处只需落盘 + 面板重建刷新开关值
    return style;
  }

  /// 若 [id] 正是当前主题，把新背景即时应用到阅读页
  ///
  /// [日夜双色背景] 落点与 [_applyTheme] 一致：走命名主题通道
  /// （applyThemeBackground 按当前模式解析主题日/夜色并同步 chip 链路）。
  Future<void> _applyThemeBackgroundIfCurrent(
    String id,
    ReaderThemeStyle style,
  ) async {
    if (ref.read(readerThemeProvider).currentId != id) return;
    await ref.read(readerNotifierProvider.notifier).applyThemeBackground(style);
  }

  // ===== 选中集合操作 =====

  List<ReaderTheme> _selectedThemes(ReaderThemeState themeState) =>
      <ReaderTheme>[
        for (final theme in themeState.themes)
          if (_selectedIds.contains(theme.id)) theme,
      ];

  void _selectAll(List<ReaderTheme> visibleThemes) {
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(<String>[
          for (final theme in visibleThemes)
            if (!theme.builtIn) theme.id,
        ]);
    });
  }

  void _invertSelection(List<ReaderTheme> visibleThemes) {
    setState(() {
      final inverted = <String>{
        for (final theme in visibleThemes)
          if (!theme.builtIn && !_selectedIds.contains(theme.id)) theme.id,
      };
      _selectedIds
        ..clear()
        ..addAll(inverted);
    });
  }

  // ===== 构建 =====

  @override
  Widget build(BuildContext context) {
    final themeState = ref.watch(readerThemeProvider);
    // 清理已删除/已替换主题的 GlobalKey，避免 _itemKeys 随增删无限增长
    // （批38b 审查 P3-7）
    final liveIds = <String>{for (final theme in themeState.themes) theme.id};
    _itemKeys.removeWhere((id, _) => !liveIds.contains(id));
    // 首载完成前禁用菜单/列数/管理等入口：此时内存列表还是空的，任何变更
    // 都可能以空列表落盘覆盖磁盘主题库（批38b 审查 P2-1）
    final loaded = themeState.loaded;
    // 当前主题标记按已记录的 id（对齐参考版 styleSelect 语义：手动改样式
    // 不撤销「正在使用」标记，重新应用同一主题即再次对齐）
    final currentId = themeState.currentId;
    final colorScheme = Theme.of(context).colorScheme;
    final visibleThemes = _filteredThemes(themeState.themes);
    final searchEmpty = _searchQuery.isEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(AppStrings.readingTheme),
        actions: <Widget>[
          IconButton(
            tooltip: _gridMode
                ? AppStrings.switchToList
                : AppStrings.switchToGrid,
            icon: Icon(
              _gridMode ? Icons.view_list_rounded : Icons.grid_view_rounded,
            ),
            onPressed: loaded
                ? () => setState(() => _gridMode = !_gridMode)
                : null,
          ),
          if (_gridMode)
            PopupMenuButton<int>(
              tooltip: AppStrings.gridColumnsLabel,
              icon: const Icon(Icons.view_column_rounded),
              enabled: loaded,
              initialValue: themeState.gridColumns,
              onSelected: (columns) {
                unawaited(
                  ref
                      .read(readerThemeProvider.notifier)
                      .setGridColumns(columns),
                );
              },
              itemBuilder: (menuContext) => <PopupMenuEntry<int>>[
                for (
                  var columns = ReaderThemeService.minGridColumns;
                  columns <= ReaderThemeService.maxGridColumns;
                  columns++
                )
                  CheckedPopupMenuItem<int>(
                    value: columns,
                    checked: columns == themeState.gridColumns,
                    child: Text(AppStrings.columnsCount(columns)),
                  ),
              ],
            ),
          if (_manageMode)
            TextButton(
              onPressed: () => setState(() {
                _manageMode = false;
                _selectedIds.clear();
              }),
              child: Text(AppStrings.doneLabel),
            )
          else
            IconButton(
              tooltip: AppStrings.manageThemes,
              icon: const Icon(Icons.checklist_rounded),
              onPressed: loaded
                  ? () => setState(() => _manageMode = true)
                  : null,
            ),
          PopupMenuButton<String>(
            tooltip: AppStrings.moreActions,
            enabled: loaded,
            onSelected: (value) {
              switch (value) {
                case 'create':
                  unawaited(_createTheme());
                case 'import_file':
                  unawaited(_importFromFile());
                case 'import_clipboard':
                  unawaited(_importFromClipboard());
                case 'restore':
                  unawaited(_restoreDefaults());
              }
            },
            itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
              PopupMenuItem<String>(
                value: 'create',
                child: Text(AppStrings.newTheme),
              ),
              PopupMenuItem<String>(
                value: 'import_file',
                child: Text(AppStrings.importFromFile),
              ),
              PopupMenuItem<String>(
                value: 'import_clipboard',
                child: Text(AppStrings.importFromClipboard),
              ),
              const PopupMenuDivider(),
              PopupMenuItem<String>(
                value: 'restore',
                child: Text(AppStrings.restoreDefaultTheme),
              ),
            ],
          ),
        ],
      ),
      body: loaded
          ? Stack(
              children: <Widget>[
                Column(
                  children: <Widget>[
                    _buildSearchField(themeState),
                    if (_manageMode) _buildManageHeader(visibleThemes),
                    Expanded(
                      child: visibleThemes.isEmpty && !searchEmpty
                          ? Center(
                              child: Text(
                                AppStrings.noMatchingTheme,
                                key: const ValueKey(
                                  'reader-theme-search-empty',
                                ),
                              ),
                            )
                          : _gridMode
                          ? ReaderThemeGrid(
                              themes: visibleThemes,
                              columns: themeState.gridColumns,
                              currentId: currentId,
                              manageMode: _manageMode,
                              selectedIds: _selectedIds,
                              controller: _scrollController,
                              itemKeyBuilder: (id) =>
                                  _itemKeys.putIfAbsent(id, GlobalKey.new),
                              onTap: _onThemeTap,
                              onLongPress: _onThemeLongPress,
                              showAddTile: searchEmpty && !_manageMode,
                              onAdd: () => unawaited(_createTheme()),
                            )
                          : _buildList(visibleThemes, currentId, searchEmpty),
                    ),
                  ],
                ),
                _buildFloatingActions(currentId, colorScheme),
                // 应用进行中：顶部细进度条给出反馈（点击已由 _onThemeTap 拦截）
                if (_applying)
                  const Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            )
          : const Center(child: CircularProgressIndicator()),
      bottomNavigationBar: _manageMode ? _buildManageBar(themeState) : null,
    );
  }

  /// 常驻搜索框（AppBar 下方；管理态同样可用，不占底栏）
  Widget _buildSearchField(ReaderThemeState themeState) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: TextField(
        key: const ValueKey('reader-theme-search'),
        controller: _searchController,
        onChanged: _onSearchChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: colorScheme.surfaceContainerLow,
          hintText: AppStrings.searchThemeHint(themeState.themes.length),
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('reader-theme-search-clear'),
                  tooltip: AppStrings.clearSearch,
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: _clearSearch,
                ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(24),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  /// 列表布局：名字 chip（背景色圆点 + 名称），对齐参考版流式形态
  Widget _buildList(
    List<ReaderTheme> visibleThemes,
    String currentId,
    bool showAdd,
  ) {
    return SingleChildScrollView(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          for (final theme in visibleThemes)
            KeyedSubtree(
              key: _itemKeys.putIfAbsent(theme.id, GlobalKey.new),
              child: ReaderThemeChip(
                theme: theme,
                isCurrent: theme.id == currentId,
                manageMode: _manageMode,
                checked: _selectedIds.contains(theme.id),
                onTap: () => _onThemeTap(theme),
                onLongPress: () => _onThemeLongPress(theme),
              ),
            ),
          if (showAdd)
            ReaderThemeAddChip(onTap: () => unawaited(_createTheme())),
        ],
      ),
    );
  }

  Widget _buildManageHeader(List<ReaderTheme> visibleThemes) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: <Widget>[
          Text(
            AppStrings.themesSelected(_selectedIds.length),
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const Spacer(),
          TextButton(
            onPressed: () => _selectAll(visibleThemes),
            child: Text(AppStrings.selectAll),
          ),
          TextButton(
            onPressed: () => _invertSelection(visibleThemes),
            child: Text(AppStrings.invertSelection),
          ),
        ],
      ),
    );
  }

  Widget _buildManageBar(ReaderThemeState themeState) {
    final colorScheme = Theme.of(context).colorScheme;
    final selectedThemes = _selectedThemes(themeState);
    final hasSelection = selectedThemes.isNotEmpty;
    final single = selectedThemes.length == 1;

    Widget action({
      required IconData icon,
      required String label,
      required VoidCallback? onTap,
      bool danger = false,
    }) {
      final enabled = onTap != null;
      final color = danger
          ? colorScheme.error
          : enabled
          ? colorScheme.onSurface
          : colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 64,
          height: 56,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 20, color: color),
              const SizedBox(height: 2),
              Text(
                label,
                style: Theme.of(
                  context,
                ).textTheme.labelSmall?.copyWith(color: color),
              ),
            ],
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          border: Border(top: BorderSide(color: colorScheme.outlineVariant)),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: <Widget>[
              action(
                icon: Icons.arrow_upward_rounded,
                label: AppStrings.moveUp,
                onTap: single ? () => unawaited(_moveSelected(-1)) : null,
              ),
              action(
                icon: Icons.arrow_downward_rounded,
                label: AppStrings.moveDown,
                onTap: single ? () => unawaited(_moveSelected(1)) : null,
              ),
              action(
                icon: Icons.vertical_align_top_rounded,
                label: AppStrings.pinToTop,
                onTap: hasSelection
                    ? () => unawaited(_moveSelectedToEdge(toTop: true))
                    : null,
              ),
              action(
                icon: Icons.vertical_align_bottom_rounded,
                label: AppStrings.rssMoveToBottom,
                onTap: hasSelection
                    ? () => unawaited(_moveSelectedToEdge(toTop: false))
                    : null,
              ),
              action(
                icon: Icons.upload_file_outlined,
                label: AppStrings.exportAction,
                onTap: hasSelection
                    ? () => unawaited(_exportThemes(selectedThemes))
                    : null,
              ),
              action(
                icon: Icons.share_outlined,
                label: AppStrings.shareAction,
                onTap: hasSelection
                    ? () => unawaited(_shareThemes(selectedThemes))
                    : null,
              ),
              action(
                icon: Icons.delete_outline,
                label: AppStrings.delete,
                danger: true,
                onTap: hasSelection
                    ? () => unawaited(
                        _confirmDelete(<String>{
                          for (final theme in selectedThemes) theme.id,
                        }),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 右下角悬浮纽：定位当前 / 回顶 / 回底（对齐参考版 ScrollFabButtons）
  Widget _buildFloatingActions(String currentId, ColorScheme colorScheme) {
    Widget fab({
      required IconData icon,
      required String tooltip,
      required VoidCallback? onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Material(
          color: colorScheme.secondaryContainer,
          shape: const CircleBorder(),
          elevation: 1,
          child: IconButton(
            tooltip: tooltip,
            icon: Icon(
              icon,
              size: 20,
              color: onTap == null
                  ? colorScheme.onSurfaceVariant.withValues(alpha: 0.4)
                  : colorScheme.onSecondaryContainer,
            ),
            onPressed: onTap,
          ),
        ),
      );
    }

    return Positioned(
      right: 12,
      bottom: 12,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          fab(
            icon: Icons.my_location_rounded,
            tooltip: AppStrings.locateCurrent,
            onTap: currentId.isEmpty ? null : () => unawaited(_locateCurrent()),
          ),
          fab(
            icon: Icons.vertical_align_top_rounded,
            tooltip: AppStrings.backToTop,
            onTap: () => unawaited(_scrollToEdge(toBottom: false)),
          ),
          fab(
            icon: Icons.vertical_align_bottom_rounded,
            tooltip: AppStrings.backToBottom,
            onTap: () => unawaited(_scrollToEdge(toBottom: true)),
          ),
        ],
      ),
    );
  }
}

/// 主题命名对话框（自带 controller 生命周期，避免页面侧临时 controller 泄漏）
class _ThemeNameDialog extends StatefulWidget {
  const _ThemeNameDialog({
    required this.title,
    required this.initialValue,
    required this.hint,
  });

  final String title;
  final String initialValue;
  final String hint;

  @override
  State<_ThemeNameDialog> createState() => _ThemeNameDialogState();
}

class _ThemeNameDialogState extends State<_ThemeNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(hintText: widget.hint),
        onSubmitted: (_) => _confirm(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AppStrings.cancel),
        ),
        FilledButton(onPressed: _confirm, child: Text(AppStrings.confirm)),
      ],
    );
  }
}

/// 网格布局：固定列数 2..6，最后追加「新建主题」卡
class ReaderThemeGrid extends StatelessWidget {
  const ReaderThemeGrid({
    super.key,
    required this.themes,
    required this.columns,
    required this.currentId,
    required this.manageMode,
    required this.selectedIds,
    required this.controller,
    required this.itemKeyBuilder,
    required this.onTap,
    required this.onLongPress,
    this.showAddTile = false,
    this.onAdd,
  });

  /// 网格内边距（渲染与「定位当前」的几何计算共用同一来源）
  static const EdgeInsets gridPadding = EdgeInsets.fromLTRB(16, 16, 16, 96);

  /// 卡片横纵间距（渲染与定位共用；主轴行距必须参与偏移计算）
  static const double gridSpacing = 10;

  /// 卡片宽高比（宽:高）
  static const double gridChildAspectRatio = 0.62;

  /// 网格代理（渲染与「定位当前」共用，避免手写偏移与真实布局漂移）
  static SliverGridDelegateWithFixedCrossAxisCount delegateFor(int columns) {
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns.clamp(
        ReaderThemeService.minGridColumns,
        ReaderThemeService.maxGridColumns,
      ),
      crossAxisSpacing: gridSpacing,
      mainAxisSpacing: gridSpacing,
      childAspectRatio: gridChildAspectRatio,
    );
  }

  final List<ReaderTheme> themes;
  final int columns;
  final String currentId;
  final bool manageMode;
  final Set<String> selectedIds;
  final ScrollController controller;
  final GlobalKey Function(String id) itemKeyBuilder;
  final ValueChanged<ReaderTheme> onTap;
  final ValueChanged<ReaderTheme> onLongPress;
  final bool showAddTile;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final itemCount = themes.length + (showAddTile ? 1 : 0);
    // [日夜双色背景] 网格卡预览按当前 App 日夜模式渲染背景/文字色
    // （参考版 ThemeListContent 网格卡按模式渲染）
    final isNight = Theme.of(context).brightness == Brightness.dark;
    return GridView.builder(
      controller: controller,
      padding: gridPadding,
      gridDelegate: delegateFor(columns),
      itemCount: itemCount,
      itemBuilder: (context, index) {
        if (index >= themes.length) {
          return ReaderThemeAddCard(onTap: onAdd);
        }
        final theme = themes[index];
        return KeyedSubtree(
          key: itemKeyBuilder(theme.id),
          child: ReaderThemeCard(
            theme: theme,
            isCurrent: theme.id == currentId,
            manageMode: manageMode,
            checked: selectedIds.contains(theme.id),
            isNight: isNight,
            onTap: () => onTap(theme),
            onLongPress: () => onLongPress(theme),
          ),
        );
      },
    );
  }
}

/// 网格主题卡：背景图/背景色 + 文字色样张 + 名称
///
/// [isNight]（[日夜双色背景]）：true 时样张按主题夜间取值渲染
/// （背景 [ReaderThemeStyle.effectiveNightBackgroundColor]、文字
/// [ReaderThemeStyle.effectiveNightTextColor]），对齐参考版网格卡
/// 按当前模式渲染背景的行为。
/// [背景图片] 主题当前模式使用背景图（bgType != 0 且实体可用）时，卡片
/// 以该图作为背景样张（对齐参考版 `StyleCard`：`AsyncImage` 铺满卡片、
/// 文字叠其上）；解码宽封顶 [_themeCardImageCacheWidth]、经 Flutter
/// 图片缓存（[ImageCache] 按 文件+宽度 键）在列表重建/滚动间复用。
class ReaderThemeCard extends StatelessWidget {
  const ReaderThemeCard({
    super.key,
    required this.theme,
    required this.isCurrent,
    required this.manageMode,
    required this.checked,
    this.isNight = false,
    required this.onTap,
    required this.onLongPress,
  });

  /// 列表卡片背景图解码宽上限（小尺寸解码控内存；同一文件复用缓存）
  static const int themeCardImageCacheWidth = 240;

  final ReaderTheme theme;
  final bool isCurrent;
  final bool manageMode;
  final bool checked;
  final bool isNight;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// 样张背景色：按当前模式取日/夜生效值（夜间未设置继承日间色）
  Color get _background => Color(
    isNight
        ? theme.style.effectiveNightBackgroundColor
        : theme.style.backgroundColor,
  );

  /// 当前模式背景图路径（未启用/标识为空/实体不可用 → 空串，按纯色渲染）
  String get _backgroundImagePath {
    final brightness = isNight ? Brightness.dark : Brightness.light;
    if (!theme.style.usesImageBackgroundFor(brightness)) return '';
    final stored = isNight ? theme.style.nightBgImage : theme.style.bgImage;
    if (!ReaderBackgroundImageStore.isUsableSync(stored)) return '';
    return ReaderBackgroundImageStore.resolveSync(stored);
  }

  /// 样张文字色：主题文字色优先（夜间模式取夜文字色），0=自动时按
  /// 背景明暗取黑/白
  Color get _foreground {
    final textColor = isNight
        ? theme.style.effectiveNightTextColor
        : theme.style.textColor;
    if (textColor != 0) return Color(textColor);
    final background = _background;
    return background.computeLuminance() > 0.5
        ? const Color(0xDD000000)
        : const Color(0xCCFFFFFF);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final background = _background;
    final backgroundImagePath = _backgroundImagePath;
    final borderColor = isCurrent
        ? colorScheme.primary
        : colorScheme.outlineVariant;
    // 整卡（含名称行）一个 InkWell：名称区此前在点击区域外，点名称无反应
    // （批38b 审查 P2-3）
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: borderColor,
                    width: isCurrent ? 2 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  color: background,
                  child: Stack(
                    children: <Widget>[
                      // [背景图片] 参考版 StyleCard：背景图铺满卡片、文字叠其上
                      if (backgroundImagePath.isNotEmpty)
                        Positioned.fill(
                          child: Image.file(
                            File(backgroundImagePath),
                            key: ValueKey<String>(
                              'theme-card-bg-${theme.id}-$backgroundImagePath',
                            ),
                            // 参考版网格卡 StyleCard 用 ContentScale.FillBounds
                            //（整图拉伸铺满，不裁切）
                            fit: BoxFit.fill,
                            cacheWidth: themeCardImageCacheWidth,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          ),
                        ),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          // 6 列窄卡下 22pt 样张会超宽：统一缩放到卡片内
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  AppStrings.appTitle,
                                  style: TextStyle(
                                    color: _foreground,
                                    fontSize: 22,
                                    height: 1.15,
                                    fontWeight: theme.style.textBold == 1
                                        ? FontWeight.w700
                                        : theme.style.textBold == 2
                                        ? FontWeight.w300
                                        : FontWeight.w500,
                                    fontStyle: theme.style.italic
                                        ? FontStyle.italic
                                        : FontStyle.normal,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Aa',
                                  style: TextStyle(
                                    color: _foreground.withValues(alpha: 0.6),
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (isCurrent && !manageMode)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            key: ValueKey<String>('theme-current-${theme.id}'),
                            height: 3,
                            color: colorScheme.primary,
                          ),
                        ),
                      if (manageMode && theme.builtIn)
                        Positioned(
                          right: 4,
                          bottom: 4,
                          child: Icon(
                            Icons.lock_outline_rounded,
                            size: 12,
                            color: _foreground.withValues(alpha: 0.7),
                          ),
                        ),
                      if (manageMode && checked)
                        Positioned(
                          right: 4,
                          top: 4,
                          child: Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.check_rounded,
                              size: 13,
                              color: colorScheme.onPrimary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              theme.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: isCurrent
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
                fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 网格「新建主题」卡
class ReaderThemeAddCard extends StatelessWidget {
  const ReaderThemeAddCard({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 整卡（含「新建主题」名称行）可点，与主题卡一致（批38b 审查 P2-3）
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Material(
                color: colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: colorScheme.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: Center(
                  child: Icon(
                    Icons.add_rounded,
                    size: 24,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              AppStrings.newTheme,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 列表布局 chip：背景色圆点 + 名称（对齐参考版流式布局）
class ReaderThemeChip extends StatelessWidget {
  const ReaderThemeChip({
    super.key,
    required this.theme,
    required this.isCurrent,
    required this.manageMode,
    required this.checked,
    required this.onTap,
    required this.onLongPress,
  });

  final ReaderTheme theme;
  final bool isCurrent;
  final bool manageMode;
  final bool checked;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final highlight = manageMode ? checked : isCurrent;
    return Material(
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(
          color: highlight ? colorScheme.primary : colorScheme.outlineVariant,
          width: highlight ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: Color(theme.style.backgroundColor),
                  shape: BoxShape.circle,
                  border: Border.all(color: colorScheme.outlineVariant),
                ),
              ),
              const SizedBox(width: 8),
              Text(theme.name, style: Theme.of(context).textTheme.labelLarge),
              if (manageMode && theme.builtIn) ...<Widget>[
                const SizedBox(width: 4),
                Icon(
                  Icons.lock_outline_rounded,
                  size: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
              if (manageMode && checked) ...<Widget>[
                const SizedBox(width: 4),
                Icon(
                  Icons.check_circle_rounded,
                  size: 15,
                  color: colorScheme.primary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 列表布局「新建主题」chip
class ReaderThemeAddChip extends StatelessWidget {
  const ReaderThemeAddChip({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.add_rounded,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                AppStrings.newTheme,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 背景样式配置面板动作卡（对齐参考版 BgTextConfigSheet.ActionCard：
/// 图标 + 文字竖排、surfaceContainerLow 底、禁用态整体降透明度；
/// 定宽 64——置于横向滚动操作行内，窄屏不挤压，同管理态底栏动作钮形态）
class _BgConfigActionCard extends StatelessWidget {
  const _BgConfigActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final contentAlpha = enabled ? 1.0 : 0.38;
    final contentColor = danger && enabled
        ? colorScheme.error
        : colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(
        width: 64,
        child: Material(
          color: enabled
              ? colorScheme.surfaceContainerLow
              : colorScheme.surfaceContainerLow.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: 56,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    icon,
                    size: 20,
                    color: contentColor.withValues(alpha: contentAlpha),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: contentColor.withValues(alpha: contentAlpha),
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
