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
//   审查轮二第一项）；参考版的深色状态图标/背景图/背景透明度/日夜双色
//   背景我方无对应能力，未实现——bgAlpha 在参考版仅作用于背景图，我方
//   无背景图故不涉及）；日夜切换钮未实现；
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
import '../services/export_file_service.dart';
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

      // 背景：命中既有预设色走「预设索引」链路，否则走「自定义背景」链路，
      // 保证背景 chip 选中态与主题实际背景一致
      final background = Color(style.backgroundColor);
      final presetIndex = style.presetBackgroundIndex(
        ReaderBackground.presets.map((color) => color.toARGB32()),
      );
      if (presetIndex >= 0) {
        readerNotifier.updateBackgroundColor(
          ReaderBackground.presets[presetIndex],
        );
      } else {
        await readerNotifier.updateCustomBackgroundColor(background);
      }

      final base =
          ref.read(readerAdvConfigProvider) ??
          await ReaderAdvancedConfig.load();
      final adv = base.withThemeStyle(style);
      await adv.save(isNight: isNight);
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
    _showSnack(actualName == null
        ? AppStrings.renameFailed
        : AppStrings.themeRenamed(actualName));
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
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
        withData: true,
      );
      if (!mounted) return;
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (!mounted) return;
      if (bytes == null) {
        _showSnack(AppStrings.readFileFailed);
        return;
      }
      await _doImport(utf8.decode(bytes, allowMalformed: true));
    } catch (e) {
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(errorMessage(e)));
      }
    }
  }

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

  Future<void> _doImport(String raw) async {
    try {
      final imported = await ref
          .read(readerThemeProvider.notifier)
          .importThemes(raw);
      if (!mounted) return;
      _showSnack(AppStrings.themesImported(imported.length));
      _scrollToBottomSoon();
    } on FormatException catch (e) {
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(e.message));
      }
    } catch (e) {
      if (mounted) {
        _showSnack(AppStrings.importFailedShortWithReason(errorMessage(e)));
      }
    }
  }

  Future<void> _exportThemes(List<ReaderTheme> themes) async {
    if (themes.isEmpty) return;
    final content = themes.length == 1
        ? ReaderThemeCodec.encode(themes.single)
        : const JsonEncoder.withIndent('  ').convert(<Map<String, dynamic>>[
            for (final theme in themes) theme.toJson(),
          ]);
    final name =
        themes.length == 1 ? themes.single.name : AppStrings.readingTheme;
    try {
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
    final content = themes.length == 1
        ? ReaderThemeCodec.encode(themes.single)
        : const JsonEncoder.withIndent('  ').convert(<Map<String, dynamic>>[
            for (final theme in themes) theme.toJson(),
          ]);
    final name =
        themes.length == 1 ? themes.single.name : AppStrings.readingTheme;
    try {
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
  /// - 设置区 = 背景色（我方主题为单背景色，参考版的日夜双色背景/背景图/
  ///   背景透明度/深色状态图标无对应能力，未实现，见文件头差异说明）。
  ///
  /// 「恢复」对齐参考版：面板保持打开，弹预设选择列表对话框（见
  /// [_showPresetRestore]）；编辑/删除仍先关面板再走既有对话框流程
  /// （编辑后标题不再驻留面板；参考版编辑名称时面板保持打开）。
  ///
  /// 面板内容不快照（审查轮三第一项）：主题库是内容的唯一事实源，面板
  /// 每次构建与每次操作都经 [_liveThemeById] 按 id 重读最新内容，避免
  /// 「应用预设整份替换后，旧快照把预设设置覆盖回去」。
  Future<void> _showBgTextConfig(ReaderTheme theme) async {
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
                            onTap: () =>
                                unawaited(_exportThemes(<ReaderTheme>[latest()])),
                          ),
                          _BgConfigActionCard(
                            icon: Icons.share_outlined,
                            label: AppStrings.shareAction,
                            // 分享 JSON：与旧长按面板行为一致（单份主题走
                            // _shareThemes 系统分享链路）；内置/自建主题均可
                            // 分享；不关闭面板（与导入/导出同排一致）
                            onTap: () =>
                                unawaited(_shareThemes(<ReaderTheme>[latest()])),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // 背景色行（单色；内置主题钉死不可改）
                    _buildBgColorRow(
                      context,
                      live.style,
                      editable: !live.builtIn,
                      onPick: (color) async {
                        // 以最新样式为底只改背景色（应用预设后的字号/文字
                        // 色/行距等设置原样保留），落盘后重建面板刷新色块
                        final next =
                            await _updateThemeBackground(latest(), color);
                        if (sheetContext.mounted) {
                          setSheetState(() {});
                        }
                        return next;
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

  /// 背景色行：标签 + 当前色块（点击弹色板）
  Widget _buildBgColorRow(
    BuildContext context,
    ReaderThemeStyle style, {
    required bool editable,
    required Future<ReaderThemeStyle> Function(Color color) onPick,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final current = Color(style.backgroundColor);
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(AppStrings.bgColor),
        ),
        InkWell(
          key: const ValueKey('bg-config-swatch'),
          onTap: editable
              ? () => unawaited(_showThemeColorPicker(context, current, (color) {
                    unawaited(onPick(color));
                  }))
              : null,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: current,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: colorScheme.outlineVariant),
            ),
          ),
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

  /// 更新主题背景色：落盘（既有主题库链路）+ 当前主题即时应用到阅读页
  ///
  /// 只动背景色，不触字号/行距/排版/字体——正文测量、分页与手势完全不受
  /// 影响；背景在正文层之下按色绘制（既有渲染链路），不参与布局。
  /// [theme] 须为最新内容（面板经 [_liveThemeById] 按 id 重读后传入，
  /// 审查轮三第一项）；返回更新后的样式（内置主题原样返回）。
  Future<ReaderThemeStyle> _updateThemeBackground(
    ReaderTheme theme,
    Color color,
  ) async {
    final style = theme.style.copyWith(backgroundColor: color.toARGB32());
    final updated = await ref
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(theme.id, style);
    if (!updated || !mounted) return theme.style;
    await _applyThemeBackgroundIfCurrent(theme.id, style);
    return style;
  }

  /// 若 [id] 正是当前主题，把新背景即时应用到阅读页
  ///
  /// 落点与 [_applyTheme] 一致：命中既有预设色走「预设索引」链路，否则走
  /// 「自定义背景」链路，保证背景 chip 选中态与实际背景一致。
  Future<void> _applyThemeBackgroundIfCurrent(
    String id,
    ReaderThemeStyle style,
  ) async {
    if (ref.read(readerThemeProvider).currentId != id) return;
    final notifier = ref.read(readerNotifierProvider.notifier);
    final presetIndex = style.presetBackgroundIndex(
      ReaderBackground.presets.map((color) => color.toARGB32()),
    );
    if (presetIndex >= 0) {
      notifier.updateBackgroundColor(ReaderBackground.presets[presetIndex]);
    } else {
      await notifier.updateCustomBackgroundColor(
        Color(style.backgroundColor),
      );
    }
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
            onTap: () => onTap(theme),
            onLongPress: () => onLongPress(theme),
          ),
        );
      },
    );
  }
}

/// 网格主题卡：背景色 + 文字色样张 + 名称
class ReaderThemeCard extends StatelessWidget {
  const ReaderThemeCard({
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

  /// 样张文字色：主题文字色优先，0=自动时按背景明暗取黑/白
  Color get _foreground {
    if (theme.style.textColor != 0) return Color(theme.style.textColor);
    final background = Color(theme.style.backgroundColor);
    return background.computeLuminance() > 0.5
        ? const Color(0xDD000000)
        : const Color(0xCCFFFFFF);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final background = Color(theme.style.backgroundColor);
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
              Text(AppStrings.newTheme,
                  style: Theme.of(context).textTheme.labelLarge),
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
