// 阅读主题「背景样式配置」面板（UI 四项对齐｜第一项）
//
// 对标参考版 BgTextConfigSheet / ThemeListContent 长按语义：
// - 长按主题 = 选中（应用主题）并弹出面板（标题=样式名，操作行
//   编辑/删除/恢复/导入/导出/分享——分享为我方既有入口按用户要求保留，
//   设置区=背景色）；
// - 面板改背景色：自建主题样式落盘（既有 SharedPreferences 链路），
//   且当前主题即时应用到阅读页背景（预设色走索引链路、其余走自定义
//   链路——与 _applyTheme 落点一致）；
// - 内置主题钉死：编辑/删除禁用、背景色不可改（分享内置/自建均可用）；
// - 「恢复」= 弹内置预设选择列表，选定后把预设内容（名称+全部样式字段）
//   整份应用到该主题（参考版 showPresetDialog + ApplyPresetTheme 语义，
//   不删除任何主题；内置主题同样可应用——内容级覆盖单独持久化）；
// - 动作卡接线：编辑（重命名对话框）/删除（二次确认）/导入（file_picker）/
//   导出（系统另存通道）/分享 各自完成应做之事；非当前主题改背景色
//   不影响阅读页背景；
// - 360dp 面板不溢出；操作行六卡定宽横滑，窄屏滚动可达「分享」
//   （平台桩 + runAsync 断言单份分享入参与临时文件清理）；
// - 审查轮三第一项：应用预设后面板各项操作（改背景色/导出/分享/编辑名称）
//   始终使用主题最新内容——面板按 id 从主题库重读，不留过期快照
//   （以「微信读书」预设做判别：其字号/文字色/行距与默认值显著不同，
//   旧快照会把预设设置覆盖回去）。
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart'
    show bookApiProvider;
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart'
    show ReaderBackground, readerNotifierProvider;
import 'package:flutter_legado/src/providers/reader/reader_theme_notifier.dart';
import 'package:flutter_legado/src/screens/reader_theme_screen.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';

// path_provider / share_plus 平台接口为传递依赖，测试直引以覆写 instance
// 保持 hermetic，不改 pubspec（同 export_entries_sheet_test /
// rss_source_export_sheet_test 的桩模式）
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import '../mocks/mocks.dart';

/// path_provider 平台桩：临时目录指向测试临时目录
class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.tempPath);

  final String tempPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;
}

/// share_plus 平台桩：记录 shareXFiles 入参
///
/// `contents` 在调用时刻同步读取文件内容——真实链路在分享返回后立即清理
/// 临时文件（_shareThemes 的 finally 分支），事后再读必落空，只能在桩内
/// 抓住这一窗口（审查轮三「分享用最新内容」用例据此断言 JSON 内容）。
class _FakeSharePlatform extends SharePlatform {
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  @override
  Future<ShareResult> shareXFiles(
    List<XFile> files, {
    String? subject,
    String? text,
    Rect? sharePositionOrigin,
    List<String>? fileNameOverrides,
  }) async {
    calls.add(<String, Object?>{
      'paths': files.map((f) => f.path).toList(),
      'subject': subject,
      'text': text,
      'contents': <String?>[
        for (final f in files)
          File(f.path).existsSync() ? File(f.path).readAsStringSync() : null,
      ],
    });
    return const ShareResult('ok', ShareResultStatus.success);
  }
}

/// file_picker 桩：记录 pickFiles 实参并返回预置字节（同
/// bookshelf_add_local_cbz_test 桩模式；withData 链路，无真实磁盘读取）
class _ImportFilePicker extends FilePicker {
  int pickCalls = 0;
  List<String>? capturedAllowedExtensions;
  Uint8List? resultBytes;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    pickCalls++;
    capturedAllowedExtensions = allowedExtensions;
    final bytes = resultBytes;
    if (bytes == null) return null; // null = 用户取消
    return FilePickerResult(<PlatformFile>[
      PlatformFile(name: 'theme.json', size: bytes.length, bytes: bytes),
    ]);
  }
}

/// 注入 FilePicker 平台桩并登记恢复（同 bookshelf_add_local_cbz_test）
void _useFakeFilePicker(FilePicker fake) {
  FilePicker? original;
  var initialized = false;
  try {
    original = FilePicker.platform;
    initialized = true;
  } catch (_) {
    // late 未初始化（测试宿主 registrant 无本平台分支）
  }
  FilePicker.platform = fake;
  addTearDown(
    () => FilePicker.platform = initialized ? original! : FilePickerIO(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const customBg = 0xFFEEEEEE;
  final customThemes = <ReaderTheme>[
    const ReaderTheme(
      id: 'custom-alpha',
      name: 'Alpha',
      style: ReaderThemeStyle(backgroundColor: customBg),
    ),
    const ReaderTheme(
      id: 'custom-beta',
      name: 'Beta',
      style: ReaderThemeStyle(backgroundColor: customBg),
    ),
  ];

  late ProviderContainer container;
  late Directory tempDir;
  late _FakeSharePlatform share;
  late _FakePathProvider fakePathProvider;
  late PathProviderPlatform originalPathProvider;
  late SharePlatform originalShare;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        customThemes,
      ),
      ReaderThemeService.currentIdKey: '',
    });
    // 分享链路平台桩（仅窄屏「分享」用例消费，其余用例不受影响）
    tempDir = await Directory.systemTemp.createTemp(
      'reader_theme_bg_config_',
    );
    share = _FakeSharePlatform();
    fakePathProvider = _FakePathProvider(tempDir.path);
    originalPathProvider = PathProviderPlatform.instance;
    originalShare = SharePlatform.instance;
    PathProviderPlatform.instance = fakePathProvider;
    SharePlatform.instance = share;
  });

  tearDown(() {
    PathProviderPlatform.instance = originalPathProvider;
    SharePlatform.instance = originalShare;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  /// 渲染主题页并返回容器（加高视口保证第 6/7 张卡可命中）
  Future<ProviderContainer> pumpThemeScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          bookApiProvider.overrideWithValue(MockRustApi()),
        ],
        child: const MaterialApp(home: ReaderThemeScreen()),
      ),
    );
    final c = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    // 预热阅读器设置加载，避免首载结果覆盖随后应用的主题字段
    // （与 reader_theme_test「应用主题」组的 warmReader 同理由）
    c.read(readerNotifierProvider);
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> longPressTheme(WidgetTester tester, String name) async {
    await tester.longPress(find.text(name));
    await tester.pumpAndSettle();
  }

  Finder panelTitle() => find.byKey(const ValueKey('bg-config-title'));

  Finder swatch() => find.byKey(const ValueKey('bg-config-swatch'));

  /// 弹层内的指定色色块（按装饰色定位，避免依赖私有构件）
  Finder dialogColorBlock(Color color) => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.decoration is BoxDecoration &&
          (widget.decoration! as BoxDecoration).color == color,
    ),
  );

  /// 面板「恢复 → 应用微信读书预设」
  ///
  /// 选微信读书做判别预设：字号 24/行距 1.42/文字色 0xFF0B0B0B/边距 5/4/
  /// 22/22 与默认值（20.0/1.7/0/24…）显著不同，「以最新内容为准」与
  /// 「以打开面板时的旧快照为准」结果可区分（审查轮三第一项）。
  Future<void> applyWechatPreset(WidgetTester tester) async {
    await tester.tap(find.text(AppStrings.restore));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('preset-restore-row-builtin-wechat-read')),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('长按自建主题：应用主题并弹出背景样式配置面板', (tester) async {
    container = await pumpThemeScreen(tester);

    await longPressTheme(tester, 'Alpha');

    // 面板：标题=样式名 + 内置/自建标注 + 操作行六卡（含我方保留的分享）
    // + 背景色行
    expect(panelTitle(), findsOneWidget);
    expect(tester.widget<Text>(panelTitle()).data, 'Alpha');
    expect(find.text('自建主题'), findsWidgets);
    for (final label in <String>[
      '编辑',
      '删除',
      '恢复',
      '导入',
      '导出',
      '分享',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '操作行缺 $label');
    }
    expect(swatch(), findsOneWidget);

    // 长按语义 = 选中：当前主题 id 已记录并落盘
    expect(container.read(readerThemeProvider).currentId, 'custom-alpha');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ReaderThemeService.currentIdKey), 'custom-alpha');
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板改背景色：非预设色落盘并即时应用到阅读页', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 打开色板并选非预设色（浅蓝）→ 走「自定义背景」链路
    const picked = Color(0xFFB3E5FC);
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    expect(find.text('背景颜色'), findsOneWidget);
    await tester.tap(dialogColorBlock(picked));
    await tester.pumpAndSettle();

    // 主题样式更新 + 落盘（既有主题库 SharedPreferences 链路）
    final theme = container.read(readerThemeProvider).currentTheme;
    expect(theme, isNotNull);
    expect(theme!.style.backgroundColor, picked.toARGB32());
    final persisted = await ReaderThemeService().loadCustomThemes();
    final alpha = persisted.firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.style.backgroundColor, picked.toARGB32());

    // 当前主题即时应用：阅读页背景跟随（自定义链路标志置位）
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      picked,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('reader_bg_use_custom'), true);
    expect(prefs.getInt('reader_custom_bg_color'), picked.toARGB32());

    // 面板色块即时刷新
    final containerWidget = tester.widget<Container>(
      find.descendant(of: swatch(), matching: find.byType(Container)).first,
    );
    expect(
      (containerWidget.decoration! as BoxDecoration).color,
      picked,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板改背景色：命中预设色走索引链路（不算自定义）', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 先选一个非预设色置位自定义标志……
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    await tester.tap(dialogColorBlock(const Color(0xFFB3E5FC)));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('reader_bg_use_custom'), true);

    // ……再改回预设绿：应清除自定义标志、背景按预设索引恢复
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    await tester.tap(dialogColorBlock(ReaderBackground.green));
    await tester.pumpAndSettle();

    expect(
      container.read(readerNotifierProvider).backgroundColor,
      ReaderBackground.green,
    );
    expect(prefs.getBool('reader_bg_use_custom'), false);
    final theme = container.read(readerThemeProvider).currentTheme;
    expect(theme!.style.backgroundColor, ReaderBackground.green.toARGB32());
    expect(tester.takeException(), isNull);
  });

  testWidgets('内置主题面板：编辑/删除禁用、背景色不可改', (tester) async {
    container = await pumpThemeScreen(tester);
    final builtIn = kBuiltInReaderThemes.firstWhere(
      (t) => t.name == '预设1',
    );

    await longPressTheme(tester, '预设1');
    expect(panelTitle(), findsOneWidget);
    expect(container.read(readerThemeProvider).currentId, builtIn.id);

    // 编辑：点击不弹重命名对话框（禁用态）
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('重命名主题'), findsNothing);

    // 背景色色块：点击不弹色板（禁用态），样式保持不变
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    expect(find.text('背景颜色'), findsNothing);
    final theme = container.read(readerThemeProvider).currentTheme;
    expect(theme!.style.backgroundColor, builtIn.style.backgroundColor);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp 面板展开不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          bookApiProvider.overrideWithValue(MockRustApi()),
        ],
        child: const MaterialApp(home: ReaderThemeScreen()),
      ),
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    container.read(readerNotifierProvider);
    await tester.pumpAndSettle();

    await longPressTheme(tester, 'Alpha');
    expect(panelTitle(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp 操作行六卡横滑：不溢出且滚动后「分享」可点', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          bookApiProvider.overrideWithValue(MockRustApi()),
        ],
        child: const MaterialApp(home: ReaderThemeScreen()),
      ),
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    container.read(readerNotifierProvider);
    await tester.pumpAndSettle();

    await longPressTheme(tester, 'Alpha');

    // 六卡定宽总宽超出 360dp 视口：横滑容器承载，布局无溢出
    final actions = find.byKey(const ValueKey('bg-config-actions'));
    expect(actions, findsOneWidget);
    expect(tester.takeException(), isNull);

    // 横滑到尾部后「分享」卡进入视口
    await tester.drag(actions, const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 点击「分享」→ 走既有单份分享链路（临时文件 + 系统分享，与改造前
    // 「分享 JSON」同一 _shareThemes([theme]) 入口）。链路含真实异步 I/O
    // （写临时文件 → 分享 → 清理），FakeAsync 区内不会完成，故用 runAsync
    // 驱动至真实完成；平台桩记录分享入参。
    String? sharedPath;
    await tester.runAsync(() async {
      await tester.tap(find.text('分享'));
      for (var i = 0; i < 200; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (share.calls.isEmpty) continue;
        final String path =
            (share.calls.single['paths']! as List<String>).single;
        sharedPath = path;
        if (!File(path).existsSync()) break;
      }
    });
    await tester.pumpAndSettle();

    expect(
      share.calls,
      hasLength(1),
      reason: '「分享」卡未走系统分享链路',
    );
    expect(share.calls.single['subject'], 'Alpha');
    expect(sharedPath, isNotNull);
    expect(sharedPath, endsWith('Alpha.json'));
    // 分享结束后临时文件即清理（_shareThemes 的 finally 分支）
    expect(
      File(sharedPath!).existsSync(),
      isFalse,
      reason: '分享后临时文件未清理',
    );
    expect(tester.takeException(), isNull);
  });

  // ===== 审查轮二补充：非当前主题改色 / 动作卡接线 =====

  testWidgets('非当前主题改背景色：主题照常落盘，阅读页背景不变', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 面板流程中长按 = 选中，被操作主题恒为当前主题；_applyThemeBackgroundIfCurrent
    // 的当前判定属防御分支——经 notifier 直接切换当前 id 构造「改的不是
    // 当前主题」的状态（面板保持打开）
    await container
        .read(readerThemeProvider.notifier)
        .markCurrent('custom-beta');
    await container
        .read(readerNotifierProvider.notifier)
        .updateCustomBackgroundColor(const Color(0xFF123456));
    await tester.pumpAndSettle();
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      const Color(0xFF123456),
    );

    // 面板中给 Alpha（非当前主题）改背景色
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    await tester.tap(dialogColorBlock(const Color(0xFFB3E5FC)));
    await tester.pumpAndSettle();

    // Alpha 样式照常更新并落盘（既有主题库链路）
    final persisted = await ReaderThemeService().loadCustomThemes();
    final alpha = persisted.firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.style.backgroundColor, const Color(0xFFB3E5FC).toARGB32());
    // 当前主题是 Beta：阅读页背景不变、当前 id 不变
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      const Color(0xFF123456),
    );
    expect(container.read(readerThemeProvider).currentId, 'custom-beta');
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「编辑」：弹重命名对话框，确认后重命名生效并落盘', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    await tester.tap(find.text(AppStrings.edit));
    await tester.pumpAndSettle();
    // 编辑先关面板再弹对话框（面板既有对话框流程模式）
    expect(panelTitle(), findsNothing);
    expect(find.text(AppStrings.renameTheme), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '新名字',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.confirm));
    await tester.pumpAndSettle();

    final alpha = container
        .read(readerThemeProvider)
        .themes
        .firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.name, '新名字');
    final persisted = await ReaderThemeService().loadCustomThemes();
    expect(
      persisted.firstWhere((t) => t.id == 'custom-alpha').name,
      '新名字',
    );
    expect(find.text(AppStrings.themeRenamed('新名字')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「删除」：二次确认后主题被删除，内置主题不受影响', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    await tester.tap(find.text(AppStrings.delete));
    await tester.pumpAndSettle();
    // 删除先关面板再弹二次确认
    expect(panelTitle(), findsNothing);
    expect(find.text(AppStrings.deleteTheme), findsOneWidget);
    expect(find.text(AppStrings.deleteThemesConfirm(1)), findsOneWidget);

    // 面板已关，画面上「删除」只剩确认按钮
    await tester.tap(find.text(AppStrings.delete));
    await tester.pumpAndSettle();

    final themeState = container.read(readerThemeProvider);
    expect(themeState.themes.any((t) => t.id == 'custom-alpha'), isFalse);
    // 5 内置 + Beta
    expect(themeState.themes.length, 6);
    expect(themeState.themes.where((t) => t.builtIn).length, 5);
    // Alpha 曾是当前主题：删除后当前 id 清空
    expect(themeState.currentId, '');
    final persisted = await ReaderThemeService().loadCustomThemes();
    expect(persisted.length, 1);
    expect(persisted.single.id, 'custom-beta');
    expect(find.text(AppStrings.themesDeleted(1)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「恢复」：弹预设列表，选定后预设内容整份应用（不删主题）', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    await tester.tap(find.text(AppStrings.restore));
    await tester.pumpAndSettle();
    final dialog = find.byKey(const ValueKey('preset-restore-dialog'));
    expect(dialog, findsOneWidget);
    // 列表 = 各内置预设（行 key = 预设 id）
    for (final preset in kBuiltInReaderThemes) {
      expect(
        find.byKey(ValueKey('preset-restore-row-${preset.id}')),
        findsOneWidget,
        reason: '预设列表缺 ${preset.name}',
      );
    }
    // 面板保持打开（参考版行为：对话框叠于面板之上）
    expect(panelTitle(), findsOneWidget);

    // 选定「预设2」
    await tester.tap(
      find.byKey(const ValueKey('preset-restore-row-builtin-preset-2')),
    );
    await tester.pumpAndSettle();

    // 对话框关闭、面板仍在；标题刷新为预设名（参考版 replaceConfigAt：
    // 名称随预设整份替换）
    expect(dialog, findsNothing);
    expect(panelTitle(), findsOneWidget);
    expect(
      tester.widget<Text>(panelTitle()).data,
      AppStrings.readerThemeBuiltinPreset2,
    );

    // 未删除任何主题：id 不变、总数不变（5 内置 + 2 自建）
    final themeState = container.read(readerThemeProvider);
    expect(themeState.themes.length, 7);
    final alpha = themeState.themes.firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.builtIn, isFalse);
    expect(alpha.name, AppStrings.readerThemeBuiltinPreset2);
    expect(alpha.style.backgroundColor, 0xFFDDC090);
    expect(alpha.style.textColor, 0xFF3E3422);

    // 落盘（自建主题链路）
    final persisted = await ReaderThemeService().loadCustomThemes();
    final persistedAlpha = persisted.firstWhere((t) => t.id == 'custom-alpha');
    expect(persistedAlpha.name, AppStrings.readerThemeBuiltinPreset2);
    expect(persistedAlpha.style.backgroundColor, 0xFFDDC090);

    // 该主题正是当前使用（长按 = 选中）→ 阅读页背景立即更新
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      const Color(0xFFDDC090),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「恢复」（内置主题）：内容覆盖生效并持久化，钉死属性不变', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, '预设1');

    await tester.tap(find.text(AppStrings.restore));
    await tester.pumpAndSettle();
    // 内置主题同样允许应用预设（参考版 applyPreset 无内置门槛）
    await tester.tap(
      find.byKey(const ValueKey('preset-restore-row-builtin-preset-3')),
    );
    await tester.pumpAndSettle();

    final themeState = container.read(readerThemeProvider);
    final preset1 = themeState.themes.firstWhere(
      (t) => t.id == 'builtin-preset-1',
    );
    // 内容整份随预设3（名称 + 样式），钉死属性与列表位置不变
    expect(preset1.builtIn, isTrue);
    expect(preset1.name, AppStrings.readerThemeBuiltinPreset3);
    expect(preset1.style.backgroundColor, 0xFFC2D8AA);
    expect(preset1.style.textColor, 0xFF596C44);
    expect(themeState.themes[1].id, 'builtin-preset-1');
    // 自建主题库不受影响
    expect(themeState.customThemes.length, 2);
    expect(themeState.themes.length, 7);

    // 覆盖单独持久化（内置常量本身不落盘；自建列表不含内置条目）
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(ReaderThemeService.builtinOverridesKey);
    expect(raw, isNotNull);
    final decoded = jsonDecode(raw!) as Map<String, dynamic>;
    expect(decoded.containsKey('builtin-preset-1'), isTrue);
    final persisted = await ReaderThemeService().loadCustomThemes();
    expect(persisted.length, 2);
    expect(persisted.every((t) => !t.builtIn), isTrue);

    // 该主题正是当前使用（长按 = 选中）→ 阅读页背景立即更新
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      const Color(0xFFC2D8AA),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「导入」：打开文件选择器，选定后主题 JSON 导入成功', (tester) async {
    final fake = _ImportFilePicker()
      ..resultBytes = utf8.encode(
        '{"type":"legado.readerTheme","name":"导入的主题","style":{}}',
      );
    _useFakeFilePicker(fake);
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    await tester.tap(find.text(AppStrings.importLabel));
    await tester.pumpAndSettle();

    // 文件选择器被调用一次（json/zip 白名单：主题包 zip 同样可导入）
    expect(fake.pickCalls, 1);
    expect(fake.capturedAllowedExtensions, <String>['json', 'zip']);
    // 导入成功：新主题入库 + 提示；面板保持打开（导入不关面板）
    final themeState = container.read(readerThemeProvider);
    expect(themeState.themes.length, 8);
    expect(themeState.themes.any((t) => t.name == '导入的主题'), isTrue);
    expect(panelTitle(), findsOneWidget);
    expect(find.text(AppStrings.themesImported(1)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「导出」：走系统另存通道，成功后提示且内容为单份主题 JSON', (tester) async {
    const saveChannel = MethodChannel('legado/file_save');
    final messenger = TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger;
    MethodCall? received;
    messenger.setMockMethodCallHandler(saveChannel, (call) async {
      received = call;
      return <String, Object?>{
        'uri': 'content://test.provider/documents/document/alpha',
        'name': 'Alpha.json',
        'fallback': 'none',
        'relativeDir': null,
        'viaTree': true,
        'displayPath': '下载',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(saveChannel, null));

    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    await tester.tap(find.text(AppStrings.exportAction));
    await tester.pumpAndSettle();

    // 系统另存通道被调用一次，内容 = Alpha 单份主题 JSON
    expect(received, isNotNull);
    expect(received!.method, 'saveFile');
    final args = received!.arguments as Map<Object?, Object?>;
    expect(args['fileName'], 'Alpha.json');
    final content = utf8.decode(args['bytes']! as Uint8List);
    final decoded = jsonDecode(content) as Map<String, dynamic>;
    expect(decoded['name'], 'Alpha');
    expect(
      (decoded['style'] as Map<String, dynamic>)['backgroundColor'],
      '#FFEEEEEE',
    );
    // 成功提示；面板保持打开（导出不关面板）
    expect(find.text(AppStrings.themeExported('Alpha')), findsOneWidget);
    expect(panelTitle(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ===== 审查轮三第一项：应用预设后面板操作始终用最新主题内容 =====

  testWidgets('应用预设后同面板改背景色：只改背景色，预设设置完整保留',
      (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');
    await applyWechatPreset(tester);

    // 标题刷新为预设名（旧快照会仍显示 'Alpha'）
    expect(
      tester.widget<Text>(panelTitle()).data,
      AppStrings.readerThemeBuiltinWechat,
    );

    // 同一面板内改背景色为非预设色（浅蓝）
    const picked = Color(0xFFB3E5FC);
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    await tester.tap(dialogColorBlock(picked));
    await tester.pumpAndSettle();

    // 背景色 = 新值；字号/文字色/行距/字距/边距 = 预设值。面板若仍按
    // 打开时的旧快照操作，copyWith 会以 Alpha 原样式（全默认值）为底，
    // 预设设置被覆盖丢失（fontSize 退回 20.0、textColor 退回 0、
    // lineHeight 退回 1.7 等）
    final persisted = await ReaderThemeService().loadCustomThemes();
    final alpha = persisted.firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.style.backgroundColor, picked.toARGB32());
    expect(alpha.style.fontSize, 24.0);
    expect(alpha.style.textColor, 0xFF0B0B0B);
    expect(alpha.style.lineHeight, 1.42);
    expect(alpha.style.letterSpacing, 0.0);
    expect(alpha.style.marginTop, 5.0);
    expect(alpha.style.marginBottom, 4.0);
    // 容器状态与落盘一致（同一事实源）
    final inState = container
        .read(readerThemeProvider)
        .themes
        .firstWhere((t) => t.id == 'custom-alpha');
    expect(inState.name, AppStrings.readerThemeBuiltinWechat);
    expect(inState.style.backgroundColor, picked.toARGB32());
    expect(inState.style.fontSize, 24.0);
    // 面板色块刷新为新背景色
    final swatchWidget = tester.widget<Container>(
      find.descendant(of: swatch(), matching: find.byType(Container)).first,
    );
    expect(
      (swatchWidget.decoration! as BoxDecoration).color,
      picked,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「导出」（应用预设后）：导出内容 = 最新主题 JSON',
      (tester) async {
    const saveChannel = MethodChannel('legado/file_save');
    final messenger = TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger;
    MethodCall? received;
    messenger.setMockMethodCallHandler(saveChannel, (call) async {
      received = call;
      return <String, Object?>{
        'uri': 'content://test.provider/documents/document/alpha',
        'name': 'theme.json',
        'fallback': 'none',
        'relativeDir': null,
        'viaTree': true,
        'displayPath': '下载',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(saveChannel, null));

    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');
    await applyWechatPreset(tester);

    await tester.tap(find.text(AppStrings.exportAction));
    await tester.pumpAndSettle();

    // 文件名与内容均为面板内刚应用的预设（旧快照会导出 'Alpha.json' +
    // Alpha 原默认样式）
    expect(received, isNotNull);
    expect(received!.method, 'saveFile');
    final args = received!.arguments as Map<Object?, Object?>;
    expect(
      args['fileName'],
      '${AppStrings.readerThemeBuiltinWechat}.json',
    );
    final decoded =
        jsonDecode(utf8.decode(args['bytes']! as Uint8List))
            as Map<String, dynamic>;
    expect(decoded['name'], AppStrings.readerThemeBuiltinWechat);
    final style = decoded['style'] as Map<String, dynamic>;
    expect(style['backgroundColor'], '#FFC0EDC6');
    expect(style['fontSize'], 24.0);
    expect(style['textColor'], '#FF0B0B0B');
    expect(
      find.text(AppStrings.themeExported(AppStrings.readerThemeBuiltinWechat)),
      findsOneWidget,
    );
    // 面板保持打开（导出不关面板）
    expect(panelTitle(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「分享」（应用预设后）：分享内容 = 最新主题 JSON',
      (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');
    await applyWechatPreset(tester);

    // 分享链路含真实异步 I/O（写临时文件 → 分享 → 清理），FakeAsync 区
    // 内不会完成，用 runAsync 驱动；桩在分享调用时刻同步捕获文件内容
    // （临时文件返回后即被清理，事后读取必落空）
    await tester.runAsync(() async {
      await tester.tap(find.text(AppStrings.shareAction));
      for (var i = 0; i < 200 && share.calls.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();

    expect(
      share.calls,
      hasLength(1),
      reason: '「分享」卡未走系统分享链路',
    );
    // subject/文件名 = 预设名（旧快照会是 'Alpha'）
    expect(share.calls.single['subject'], AppStrings.readerThemeBuiltinWechat);
    final paths = share.calls.single['paths']! as List<String>;
    expect(
      paths.single,
      endsWith('${AppStrings.readerThemeBuiltinWechat}.json'),
    );
    // 分享内容 = 最新主题 JSON（名称 + 预设样式字段）
    final content = (share.calls.single['contents']! as List<String?>).single;
    expect(content, isNotNull);
    final decoded = jsonDecode(content!) as Map<String, dynamic>;
    expect(decoded['name'], AppStrings.readerThemeBuiltinWechat);
    final style = decoded['style'] as Map<String, dynamic>;
    expect(style['backgroundColor'], '#FFC0EDC6');
    expect(style['fontSize'], 24.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板「编辑」（应用预设后）：对话框初始值 = 预设名，改名生效且预设设置保留',
      (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');
    await applyWechatPreset(tester);

    await tester.tap(find.text(AppStrings.edit));
    await tester.pumpAndSettle();
    // 编辑先关面板再弹对话框（面板既有对话框流程模式）
    expect(panelTitle(), findsNothing);
    expect(find.text(AppStrings.renameTheme), findsOneWidget);
    // 初始值 = 应用预设后的最新名称（旧快照会显示 'Alpha'）
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(
      tester.widget<TextField>(field).controller!.text,
      AppStrings.readerThemeBuiltinWechat,
    );

    await tester.enterText(field, '预设后改名');
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.confirm));
    await tester.pumpAndSettle();

    // 改名按 id 生效：名称更新，预设样式经 copyWith(name:) 原样保留
    final alpha = container
        .read(readerThemeProvider)
        .themes
        .firstWhere((t) => t.id == 'custom-alpha');
    expect(alpha.name, '预设后改名');
    expect(alpha.style.fontSize, 24.0);
    expect(alpha.style.textColor, 0xFF0B0B0B);
    final persisted = await ReaderThemeService().loadCustomThemes();
    expect(
      persisted.firstWhere((t) => t.id == 'custom-alpha').name,
      '预设后改名',
    );
    expect(find.text(AppStrings.themeRenamed('预设后改名')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}