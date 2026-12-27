// [背景图片/背景透明度 | 2026-12-27] 阅读主题面板「背景图片/背景透明度」
// 与主题包 zip 导出/分享/导入 widget 测试 — 全栈工程师
//
// 对标参考版 BgTextConfigSheet / TinyBgImageModeSettingItem /
// TinySliderSettingItem 与 ReadStyleRepository 导出/分享/导入语义：
// - 面板次序：动作行 → 深色状态栏图标 → 背景色 → 背景图片（日/夜双卡）
//   → 背景透明度滑条；
// - 内置主题钉死：图片卡不可点（不触选图器）、滑条禁拖、无清除钮；
// - 选图：SAF 桩（isAndroid seam）→ 落盘自有目录（md5 标识、type=2）→
//   面板预览 + 清除钮；清除回纯色（type=0、标识空、孤儿文件回收）；
// - 透明度滑条 0–100：落盘 + 数值标注 + 当前主题即时应用阅读页；
// - 选色即回颜色模式：手动选色清空该模式图片引用；
// - 日/夜独立选图互不覆盖；360dp 不溢出；
// - 导出/分享：引用背景图的主题 → zip 主题包（config.json + 图片裸名
//   条目、字段改写），临时文件用后即清；纯 JSON 链路不变（既有文件覆盖）；
// - 导入：json/zip 双白名单；zip 按 PK 魔数识别解包，图片恢复为可迁移
//   标识；损坏 zip 提示失败原因且不入库。
//
// 真实 IO/引擎解码（storeBytes/buildZip/临时文件）在 FakeAsync 区不会
// 完成，沿用本仓既有模式经 runAsync 有界轮询驱动（同
// reader_theme_bg_config_test「分享」用例 / cover_album_manage_screen_test
// settleAsync）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart'
    show bookApiProvider;
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart'
    show readerNotifierProvider;
import 'package:flutter_legado/src/providers/reader/reader_theme_notifier.dart';
import 'package:flutter_legado/src/screens/reader_theme_screen.dart';
import 'package:flutter_legado/src/services/container_image_picker.dart';
import 'package:flutter_legado/src/services/reader_background_image_store.dart';
import 'package:flutter_legado/src/services/reader_theme_package.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';

// path_provider / share_plus 平台接口为传递依赖，测试直引以覆写 instance
// 保持 hermetic，不改 pubspec（同 reader_theme_bg_config_test 桩模式）
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

import '../mocks/mocks.dart';

/// 1x1 透明 PNG（真实可解码）
final List<int> _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 内容不同的第二张 PNG（红点，用于区分日/夜实体）
final List<int> _pngBytes2 = img.encodePng(
  img.Image(width: 1, height: 1)..setPixelRgba(0, 0, 255, 0, 0, 255),
);

/// path_provider 平台桩：临时目录指向测试临时目录
class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.tempPath);

  final String tempPath;

  @override
  Future<String?> getTemporaryPath() async => tempPath;
}

/// share_plus 平台桩：记录 shareXFiles 入参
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
    });
    return const ShareResult('ok', ShareResultStatus.success);
  }
}

/// file_picker 桩：记录 pickFiles 实参并返回预置字节（同
/// reader_theme_bg_config_test 桩模式）
class _ImportFilePicker extends FilePicker {
  int pickCalls = 0;
  List<String>? capturedAllowedExtensions;
  bool? capturedWithData;
  Uint8List? resultBytes;

  /// 平台返回的文件大小（默认 = 字节长度；可覆写模拟超大文件）
  int? resultSize;

  /// 自定义返回的 PlatformFile（模拟网页平台：bytes 为 null、path 为
  /// data: 数据地址；或 bytes 提供 + path 为 blob: 地址）
  PlatformFile Function()? resultFile;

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
    capturedWithData = withData;
    final custom = resultFile;
    if (custom != null) return FilePickerResult(<PlatformFile>[custom()]);
    final bytes = resultBytes;
    if (bytes == null) return null; // null = 用户取消
    return FilePickerResult(<PlatformFile>[
      PlatformFile(
        name: 'theme.bin',
        size: resultSize ?? bytes.length,
        bytes: bytes,
      ),
    ]);
  }
}

/// 导入必失败的主题 Notifier（验证主题包导入失败时回收刚落盘的图片）
class _FailingImportThemesNotifier extends ReaderThemeNotifier {
  @override
  Future<List<ReaderTheme>> importThemes(String raw) async {
    throw const FormatException('导入失败');
  }
}

/// 注入 FilePicker 平台桩并登记恢复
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

SafDocumentFile _doc(String name, List<int> bytes) => SafDocumentFile(
  uri: 'content://test/$name',
  name: name,
  isDir: false,
  length: bytes.length,
  lastModified: 0,
  mimeType: 'image/png',
);

/// SAF 网关桩（同 container_image_picker_test）
class _FakeSafGateway implements ContainerSafGateway {
  Future<SafDocumentFile?> Function()? onPick;
  Future<Uint8List> Function(String uri)? onRead;
  int pickCalls = 0;
  int readCalls = 0;

  @override
  Future<SafDocumentFile?> pickImage({
    List<String> mimeTypes = const <String>['image/*'],
  }) {
    pickCalls++;
    return onPick?.call() ?? Future<SafDocumentFile?>.value();
  }

  @override
  Future<Uint8List> readBytes(String uri) {
    readCalls++;
    return onRead?.call(uri) ?? Future<Uint8List>.value(Uint8List(0));
  }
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
  late Directory supportDir;
  late Future<Directory> Function() originalSupportDir;
  late _FakeSharePlatform share;
  late _FakePathProvider fakePathProvider;
  late PathProviderPlatform originalPathProvider;
  late SharePlatform originalShare;
  late _FakeSafGateway gateway;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        customThemes,
      ),
      ReaderThemeService.currentIdKey: '',
    });
    tempDir = await Directory.systemTemp.createTemp(
      'reader_bg_image_panel_',
    );
    // 背景图自有目录 seam：与导出临时目录分开，互不干扰
    supportDir = Directory('${tempDir.path}${Platform.pathSeparator}support')
      ..createSync(recursive: true);
    originalSupportDir = ReaderBackgroundImageStore.supportDir;
    ReaderBackgroundImageStore.supportDir = () async => supportDir;
    ReaderBackgroundImageStore.warmWith(supportDir);
    share = _FakeSharePlatform();
    fakePathProvider = _FakePathProvider(tempDir.path);
    originalPathProvider = PathProviderPlatform.instance;
    originalShare = SharePlatform.instance;
    PathProviderPlatform.instance = fakePathProvider;
    SharePlatform.instance = share;
    // 选图器 seam：恒走 Android SAF 分支（桩网关，不触碰真实平台）
    gateway = _FakeSafGateway();
    ContainerImagePicker.isAndroid = () => true;
    ContainerImagePicker.safGateway = gateway;
  });

  tearDown(() async {
    PathProviderPlatform.instance = originalPathProvider;
    SharePlatform.instance = originalShare;
    ReaderBackgroundImageStore.supportDir = originalSupportDir;
    ReaderBackgroundImageStore.resetWarmCache();
    ContainerImagePicker.resetForTest();
    // 面板预览图（Image.file）的异步读取可能仍持有文件句柄（Windows
    // 共享冲突）：真实延时放行事件循环让句柄关闭后重试删除
    if (tempDir.existsSync()) {
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          tempDir.deleteSync(recursive: true);
          return;
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }
  });

  /// 渲染主题页并返回容器（默认加高视口；窄屏用例传 360dp）
  Future<ProviderContainer> pumpThemeScreen(
    WidgetTester tester, {
    Size size = const Size(1000, 1200),
    List<Override> extraOverrides = const <Override>[],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          bookApiProvider.overrideWithValue(MockRustApi()),
          ...extraOverrides,
        ],
        child: const MaterialApp(home: ReaderThemeScreen()),
      ),
    );
    final c = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    // 预热阅读器设置加载，避免首载结果覆盖随后应用的主题字段
    c.read(readerNotifierProvider);
    await tester.pumpAndSettle();
    return c;
  }

  /// 背景图自有目录（`support/reader_backgrounds`）
  Directory storeDir() => Directory(
    '${supportDir.path}${Platform.pathSeparator}'
    '${ReaderBackgroundImageStore.subDir}',
  );

  /// 自有目录内的正式文件（不含 tmp）
  List<File> ownedFiles() {
    final dir = storeDir();
    if (!dir.existsSync()) return const <File>[];
    return dir
        .listSync()
        .whereType<File>()
        .where((f) => !f.path.contains('.tmp-'))
        .toList();
  }

  Future<void> longPressTheme(WidgetTester tester, String name) async {
    await tester.longPress(find.text(name));
    await tester.pumpAndSettle();
  }

  Finder panelTitle() => find.byKey(const ValueKey('bg-config-title'));

  Finder card(String mode) => find.byKey(
    ValueKey('bg-config-image-card-$mode'),
  );
  Finder clearButton(String mode) => find.byKey(
    ValueKey('bg-config-image-clear-$mode'),
  );

  ReaderTheme alphaTheme() => container
      .read(readerThemeProvider)
      .themes
      .firstWhere((t) => t.id == 'custom-alpha');

  /// 真实 IO/引擎链路驱动：action 在 runAsync 区触发，有界轮询直到 done
  /// （FakeAsync 区内真实文件 IO/引擎解码不会完成）
  Future<void> driveRealAsync(
    WidgetTester tester,
    Future<void> Function() action,
    bool Function() done,
  ) async {
    await tester.runAsync(() async {
      await action();
      for (var i = 0; i < 300; i++) {
        if (done()) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
  }

  /// 面板预览图（Image.file）真实解码不走 fake-async：runAsync 放行真实
  /// 事件循环让 readAsBytes 完成（关闭文件句柄，避免 Windows 目录删除
  /// 共享冲突），再刷新帧（同 settings_home_item_background_test 模式）
  Future<void> settleImageIo(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pumpAndSettle();
  }

  Future<String> storePng(
    WidgetTester tester,
    List<int> bytes, {
    String name = 'a.png',
  }) async {
    final id = await tester.runAsync(
      () => ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(bytes),
        originalName: name,
      ),
    );
    return id!;
  }

  /// 面板内为指定模式选图（SAF 桩返回 [bytes]），驱动至落盘完成
  Future<void> pickImageInPanel(
    WidgetTester tester, {
    required String mode,
    required List<int> bytes,
    String docName = 'picked.png',
  }) async {
    gateway.onPick = () async => _doc(docName, bytes);
    gateway.onRead = (_) => Future<Uint8List>.value(Uint8List.fromList(bytes));
    final field = mode == 'night' ? 'bgTypeNight' : 'bgType';
    bool picked() {
      final style = alphaTheme().style;
      return field == 'bgType'
          ? style.bgType == 2 && style.bgImage.isNotEmpty
          : style.bgTypeNight == 2 && style.nightBgImage.isNotEmpty;
    }

    await driveRealAsync(
      tester,
      () => tester.tap(card(mode)),
      picked,
    );
  }

  void stubSaveChannel(MethodChannel channel, void Function(MethodCall) onCall) {
    final messenger = TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      onCall(call);
      return <String, Object?>{
        'uri': 'content://test.provider/documents/document/x',
        'name': 'x.zip',
        'fallback': 'none',
        'relativeDir': null,
        'viaTree': true,
        'displayPath': '下载',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  group('[背景图片/背景透明度] 面板设置项', () {
    testWidgets('面板次序：背景色行之后依次为背景图片行、背景透明度行',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      expect(find.byKey(const ValueKey('bg-config-image-row')), findsOneWidget);
      expect(find.byKey(const ValueKey('bg-config-alpha-row')), findsOneWidget);
      expect(find.text(AppStrings.backgroundImages), findsOneWidget);
      expect(find.text(AppStrings.bgAlphaLabel), findsOneWidget);
      expect(find.text(AppStrings.bgImageDayLabel), findsOneWidget);
      expect(find.text(AppStrings.bgImageNightLabel), findsOneWidget);
      // 参考版次序：背景色 → 背景图片 → 背景透明度（纵向位置递增）
      final colorY = tester
          .getTopLeft(find.byKey(const ValueKey('bg-config-mode-pill')))
          .dy;
      final imageY = tester
          .getTopLeft(find.byKey(const ValueKey('bg-config-image-row')))
          .dy;
      final alphaY = tester
          .getTopLeft(find.byKey(const ValueKey('bg-config-alpha-row')))
          .dy;
      expect(colorY < imageY, isTrue);
      expect(imageY < alphaY, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置主题钉死：图片卡不可点、滑条禁拖、无清除钮', (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, '预设1');

      expect(find.byKey(const ValueKey('bg-config-image-row')), findsOneWidget);
      expect(
        tester
            .widget<Slider>(
              find.byKey(const ValueKey('bg-config-alpha-slider')),
            )
            .onChanged,
        isNull,
      );
      // 点击日卡：不触选图器、样式不变
      await tester.tap(card('day'));
      await tester.pumpAndSettle();
      expect(gateway.pickCalls, 0);
      expect(alphaTheme().style.bgType, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('透明度滑条：拖动落盘 + 数值标注 + 当前主题即时应用阅读页',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      // 默认 100
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('bg-config-alpha-value')))
            .data,
        '100',
      );

      // 点滑条中央 → 50
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('bg-config-alpha-slider'))),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('bg-config-alpha-value')))
            .data,
        '50',
      );
      final persisted = await ReaderThemeService().loadCustomThemes();
      final alpha = persisted.firstWhere((t) => t.id == 'custom-alpha');
      expect(alpha.style.bgAlpha, 50);
      // 长按 = 选中：当前主题 → 阅读页背景透明度同步（图片仍为空）
      expect(container.read(readerThemeProvider).currentTheme!.style.bgAlpha, 50);
      expect(container.read(readerNotifierProvider).backgroundAlpha, 50);
      expect(container.read(readerNotifierProvider).backgroundImage, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('选图（日）：落盘 md5 标识 + type=2 + 面板预览/清除钮 + 阅读页应用',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);

      final style = alphaTheme().style;
      expect(style.bgType, 2);
      expect(
        style.bgImage,
        matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
      );
      expect(style.nightBgImage, isEmpty);
      expect(style.bgTypeNight, 0);
      final file = File(ReaderBackgroundImageStore.resolveSync(style.bgImage));
      expect(file.existsSync(), isTrue);
      expect(file.readAsBytesSync(), _pngBytes);

      // 面板：日卡预览图 + 清除钮；夜卡仍为空态（添加图标、无清除钮）
      expect(
        find.descendant(of: card('day'), matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(clearButton('day'), findsOneWidget);
      expect(
        find.descendant(of: card('night'), matching: find.byIcon(Icons.add)),
        findsOneWidget,
      );
      expect(clearButton('night'), findsNothing);

      // 当前主题即时应用：阅读页背景图 = 落盘实体绝对路径
      expect(
        container.read(readerNotifierProvider).backgroundImage,
        ReaderBackgroundImageStore.resolveSync(style.bgImage),
      );
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清除图片：回纯色（type=0、标识空）+ 恢复默认日间背景色 + 空态恢复 + 孤儿文件回收',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);
      final stored = alphaTheme().style.bgImage;
      final file = File(ReaderBackgroundImageStore.resolveSync(stored));
      expect(file.existsSync(), isTrue);
      // 先把日背景色改成非默认值：清图应恢复参考版默认日间色 #EEEEEE
      await container.read(readerThemeProvider.notifier).updateThemeStyle(
        'custom-alpha',
        alphaTheme().style.copyWith(backgroundColor: 0xFFB3E5FC),
      );
      await tester.pumpAndSettle();
      expect(alphaTheme().style.backgroundColor, 0xFFB3E5FC);

      await tester.tap(clearButton('day'));
      await tester.pumpAndSettle();
      await tester.pump(); // 冲刷 unawaited 清理钩子的微任务链

      final style = alphaTheme().style;
      expect(style.bgImage, isEmpty);
      expect(style.bgType, 0);
      expect(
        style.backgroundColor,
        0xFFEEEEEE,
        reason: '清日图恢复默认日间背景色（参考版 BgTextConfigSheet 清图回调）',
      );
      expect(
        find.descendant(of: card('day'), matching: find.byIcon(Icons.add)),
        findsOneWidget,
      );
      expect(clearButton('day'), findsNothing);
      // 引用变化触发孤儿清理：独占图片文件回收
      expect(file.existsSync(), isFalse, reason: '清除后独占图片应被回收');
      // 阅读页回落纯色
      expect(container.read(readerNotifierProvider).backgroundImage, isEmpty);
      expect(
        container.read(readerNotifierProvider).backgroundColor,
        const Color(0xFFEEEEEE),
      );
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清除夜间图片：恢复默认夜间背景色 #000000（不影响日间色）',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      // 夜间背景先设为非默认色 + 选夜间图
      await container.read(readerThemeProvider.notifier).updateThemeStyle(
        'custom-alpha',
        alphaTheme().style.copyWith(nightBackgroundColor: 0xFF123456),
      );
      await tester.pumpAndSettle();
      await pickImageInPanel(
        tester,
        mode: 'night',
        bytes: _pngBytes2,
        docName: 'night.png',
      );
      expect(alphaTheme().style.bgTypeNight, 2);

      await tester.tap(clearButton('night'));
      await tester.pumpAndSettle();

      final style = alphaTheme().style;
      expect(style.nightBgImage, isEmpty);
      expect(style.bgTypeNight, 0);
      expect(
        style.nightBackgroundColor,
        0xFF000000,
        reason: '清夜图恢复默认夜间背景色 #000000',
      );
      expect(style.backgroundColor, customBg, reason: '日间背景色不变');
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('透明度滑条拖动：拖动中只预览阅读页（不落盘），松手后才保存主题',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      final slider = find.byKey(const ValueKey('bg-config-alpha-slider'));
      expect(alphaTheme().style.bgAlpha, 100);

      // 按下并拖动（不松手）：面板数值/阅读页透明度随拖动变化，但主题未写盘
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      final draft = container.read(readerNotifierProvider).backgroundAlpha;
      expect(draft, lessThan(100), reason: '拖动中阅读页应预览草稿透明度');
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('bg-config-alpha-value')))
            .data,
        '$draft',
        reason: '拖动中面板数值标注跟随草稿',
      );
      final duringDrag = await ReaderThemeService().loadCustomThemes();
      expect(
        duringDrag.firstWhere((t) => t.id == 'custom-alpha').style.bgAlpha,
        100,
        reason: '拖动过程中不得逐 tick 写主题',
      );
      expect(alphaTheme().style.bgAlpha, 100);

      // 松手：落盘 + 主题值 = 松手时值
      await gesture.up();
      await tester.pumpAndSettle();
      final afterRelease = await ReaderThemeService().loadCustomThemes();
      expect(
        afterRelease.firstWhere((t) => t.id == 'custom-alpha').style.bgAlpha,
        draft,
        reason: '松手后保存主题透明度',
      );
      expect(alphaTheme().style.bgAlpha, draft);
      expect(container.read(readerNotifierProvider).backgroundAlpha, draft);
      expect(tester.takeException(), isNull);
    });

    testWidgets('图片卡空态标注用主题色（浅色面板可读），有图时白字', (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      final ctx = tester.element(
        find.byKey(const ValueKey('bg-config-image-row')),
      );
      final onSurfaceVariant = Theme.of(ctx).colorScheme.onSurfaceVariant;
      Color? dayLabelColor() => tester
          .widget<Text>(find.text(AppStrings.bgImageDayLabel))
          .style
          ?.color;
      expect(
        dayLabelColor(),
        onSurfaceVariant,
        reason: '空态标注不得用白色（浅色面板上看不清）',
      );
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);
      expect(dayLabelColor(), Colors.white, reason: '有预览图时白字 + 阴影叠图上');
      // 主题列表网格卡：使用背景图的主题卡以该图作背景样张
      final id = alphaTheme().style.bgImage;
      final path = ReaderBackgroundImageStore.resolveSync(id);
      expect(
        find.byKey(ValueKey<String>('theme-card-bg-custom-alpha-$path')),
        findsOneWidget,
        reason: '主题卡片应以背景图作背景样张',
      );
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('选图后保存主题失败（主题已被删除）：回收刚写入的新图片',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      // 面板打开后删除该主题：后续选图落盘成功但 updateThemeStyle 返回 false
      await container
          .read(readerThemeProvider.notifier)
          .deleteThemes(<String>{'custom-alpha'});
      await tester.pumpAndSettle();
      expect(
        container.read(readerThemeProvider).themes.any(
          (t) => t.id == 'custom-alpha',
        ),
        isFalse,
      );

      gateway.onPick = () async => _doc('picked.png', _pngBytes);
      gateway.onRead = (_) =>
          Future<Uint8List>.value(Uint8List.fromList(_pngBytes));
      await tester.runAsync(() async {
        await tester.tap(card('day'));
        for (var i = 0; i < 200; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          if (i >= 10 && gateway.readCalls > 0 && ownedFiles().isEmpty) break;
        }
      });
      await tester.pumpAndSettle();

      expect(gateway.readCalls, 1, reason: '选图器已被调用');
      expect(
        ownedFiles(),
        isEmpty,
        reason: '保存主题失败时应回收本次新建的图片，不留孤儿',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('主题包导入失败（主题入库异常）：回收解包时新落盘的图片',
        (tester) async {
      // 构造有效主题包（config + 一张全新图片），但注入导入必失败的 Notifier
      final freshPng = img.encodePng(
        img.Image(width: 1, height: 1)..setPixelRgba(0, 0, 0, 255, 0, 255),
      );
      final configBytes = utf8.encode(
        ReaderThemeCodec.encode(
          const ReaderTheme(
            id: 'imp-rollback',
            name: '回滚主题',
            style: ReaderThemeStyle(bgImage: 'fresh.png', bgType: 2),
          ),
        ),
      );
      final archive = Archive()
        ..add(
          ArchiveFile(
            ReaderThemePackage.configEntryName,
            configBytes.length,
            configBytes,
          ),
        )
        ..add(ArchiveFile('fresh.png', freshPng.length, freshPng));
      final zipBytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));

      final fake = _ImportFilePicker()..resultBytes = zipBytes;
      _useFakeFilePicker(fake);
      container = await pumpThemeScreen(
        tester,
        extraOverrides: <Override>[
          readerThemeProvider.overrideWith(_FailingImportThemesNotifier.new),
        ],
      );
      await longPressTheme(tester, 'Beta');

      await tester.runAsync(() async {
        await tester.tap(find.text(AppStrings.importLabel));
      });
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find
            .text(AppStrings.importFailedShortWithReason('导入失败'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
      }

      expect(
        find.text(AppStrings.importFailedShortWithReason('导入失败')),
        findsOneWidget,
        reason: '导入失败提示应展示',
      );
      // 主题库未新增（7 = 5 内置 + 2 自建），解包时新落盘的图片已回收
      expect(container.read(readerThemeProvider).themes.length, 7);
      expect(
        ownedFiles(),
        isEmpty,
        reason: '导入失败应删除解包时新写入的图片',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('导入：平台文件大小超主题包上限 → 不读入直接提示主题包无效',
        (tester) async {
      final fake = _ImportFilePicker()
        ..resultBytes = Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04])
        ..resultSize = ReaderThemePackage.maxArchiveBytes + 1;
      _useFakeFilePicker(fake);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();

      expect(fake.pickCalls, 1);
      expect(
        fake.capturedWithData,
        isFalse,
        reason: '不预读整文件字节，先按平台文件大小拦截再自行读入',
      );
      expect(
        find.text(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageInvalid,
          ),
        ),
        findsOneWidget,
      );
      expect(container.read(readerThemeProvider).themes.length, 7);
      expect(panelTitle(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('日/夜独立选图：互不覆盖、各自实体', (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);
      await pickImageInPanel(
        tester,
        mode: 'night',
        bytes: _pngBytes2,
        docName: 'night.png',
      );

      final style = alphaTheme().style;
      expect(style.bgType, 2);
      expect(style.bgTypeNight, 2);
      expect(style.bgImage, isNot(style.nightBgImage));
      final dayFile = File(ReaderBackgroundImageStore.resolveSync(style.bgImage));
      final nightFile = File(
        ReaderBackgroundImageStore.resolveSync(style.nightBgImage),
      );
      expect(dayFile.readAsBytesSync(), _pngBytes);
      expect(nightFile.readAsBytesSync(), _pngBytes2);
      // 两张卡都有预览与清除钮
      expect(
        find.descendant(of: card('night'), matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(clearButton('night'), findsOneWidget);
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('选色即回颜色模式：手动选色清空该模式图片引用', (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);

      // 日胶囊（默认 = App 当前亮色模式）→ 选色板非预设色
      await tester.tap(
        find.byKey(const ValueKey('bg-config-swatch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container &&
                widget.decoration is BoxDecoration &&
                (widget.decoration! as BoxDecoration).color ==
                    const Color(0xFFB3E5FC),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final style = alphaTheme().style;
      expect(style.backgroundColor, const Color(0xFFB3E5FC).toARGB32());
      expect(style.bgImage, isEmpty, reason: '选色即回颜色模式：清空日图片');
      expect(style.bgType, 0);
      // 面板日卡回空态；阅读页回落纯色
      expect(
        find.descendant(of: card('day'), matching: find.byIcon(Icons.add)),
        findsOneWidget,
      );
      expect(container.read(readerNotifierProvider).backgroundImage, isEmpty);
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('360dp 面板：新增两行不溢出', (tester) async {
      container = await pumpThemeScreen(tester, size: const Size(360, 640));
      await longPressTheme(tester, 'Alpha');
      expect(find.byKey(const ValueKey('bg-config-image-row')), findsOneWidget);
      expect(find.byKey(const ValueKey('bg-config-alpha-row')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('[背景图片] 主题包 zip 导出/分享/导入', () {
    testWidgets('导出：引用背景图 → zip 包（config.json + 图片裸名条目）',
        (tester) async {
      const saveChannel = MethodChannel('legado/file_save');
      MethodCall? received;
      stubSaveChannel(saveChannel, (call) => received = call);

      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);
      final stored = alphaTheme().style.bgImage;
      final baseName = stored.split('/').last;
      final exportTempPath =
          '${tempDir.path}${Platform.pathSeparator}Alpha.zip';

      await driveRealAsync(
        tester,
        () => tester.tap(find.text(AppStrings.exportAction)),
        () =>
            received != null && !File(exportTempPath).existsSync(),
      );

      expect(received, isNotNull);
      expect(received!.method, 'saveFile');
      final args = received!.arguments as Map<Object?, Object?>;
      expect(args['fileName'], 'Alpha.zip');
      final archive = ZipDecoder().decodeBytes(args['bytes']! as Uint8List);
      final names = archive.map((e) => e.name).toList();
      expect(names, contains(ReaderThemePackage.configEntryName));
      expect(names, contains(baseName), reason: '图片以包内裸文件名携带');
      final configJson = utf8.decode(
        archive.findFile(ReaderThemePackage.configEntryName)!.readBytes()!,
      );
      final decoded = ReaderThemeCodec.decodeAll(configJson);
      expect(decoded.single.id, 'custom-alpha');
      expect(decoded.single.style.bgImage, baseName, reason: '字段改写为裸名');
      expect(decoded.single.style.bgType, 2);
      // 成功提示 + 面板保持打开 + 临时文件已清理
      expect(find.text(AppStrings.themeExported('Alpha')), findsOneWidget);
      expect(panelTitle(), findsOneWidget);
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('分享：引用背景图 → zip 包入系统分享，临时文件用后即清',
        (tester) async {
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');
      await pickImageInPanel(tester, mode: 'day', bytes: _pngBytes);

      await driveRealAsync(
        tester,
        () => tester.tap(find.text(AppStrings.shareAction)),
        () {
          if (share.calls.isEmpty) return false;
          final path = (share.calls.single['paths']! as List<String>).single;
          return !File(path).existsSync();
        },
      );

      expect(share.calls, hasLength(1));
      expect(share.calls.single['subject'], 'Alpha');
      final sharedPath = (share.calls.single['paths']! as List<String>).single;
      expect(sharedPath, endsWith('Alpha.zip'));
      expect(panelTitle(), findsOneWidget);
      await settleImageIo(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('导入：zip 主题包解包，图片恢复为可迁移标识', (tester) async {
      // 预置：实体图片 + 携带图片引用的主题包
      final stored = await storePng(tester, _pngBytes, name: 'day.png');
      final packageTheme = ReaderTheme(
        id: 'imp-bg',
        name: '导入主题',
        style: ReaderThemeStyle(bgImage: stored, bgType: 2, bgAlpha: 65),
      );
      final Uint8List? zipBytes = await tester.runAsync(
        () => ReaderThemePackage.buildZip(<ReaderTheme>[packageTheme]),
      );
      expect(zipBytes, isNotNull);

      final fake = _ImportFilePicker()..resultBytes = zipBytes;
      _useFakeFilePicker(fake);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Beta');

      // 解包链路含真实 IO（图片实体经 storeBytes 落盘），runAsync 驱动。
      // 注意：importThemes 不采信导入内容里的 id（重新分配），按名称轮询
      await driveRealAsync(
        tester,
        () => tester.tap(find.text(AppStrings.importLabel)),
        () => container
            .read(readerThemeProvider)
            .themes
            .any((t) => t.name == '导入主题'),
      );

      // json/zip 双白名单（PK 魔数识别走 zip 分支，文件名为 .bin 不影响）
      expect(fake.pickCalls, 1);
      expect(fake.capturedAllowedExtensions, <String>['json', 'zip']);

      final themeState = container.read(readerThemeProvider);
      expect(themeState.themes.length, 8);
      final imported = themeState.themes.firstWhere(
        (t) => t.name == '导入主题',
      );
      expect(imported.style.bgType, 2);
      expect(imported.style.bgAlpha, 65);
      // 图片恢复为可迁移标识且实体在盘（字节一致）
      expect(
        imported.style.bgImage,
        matches(RegExp(r'^reader_backgrounds/[0-9a-f]{32}\.png$')),
      );
      final file = File(
        ReaderBackgroundImageStore.resolveSync(imported.style.bgImage),
      );
      expect(file.existsSync(), isTrue);
      expect(file.readAsBytesSync(), _pngBytes);
      expect(find.text(AppStrings.themesImported(1)), findsOneWidget);
      expect(panelTitle(), findsOneWidget, reason: '导入不关面板');
      expect(tester.takeException(), isNull);
    });

    testWidgets('导入：损坏 zip（PK 魔数但内容非法）提示失败且不入库',
        (tester) async {
      final fake = _ImportFilePicker()
        ..resultBytes = Uint8List.fromList(<int>[
          0x50, 0x4B, 0x03, 0x04, // PK\x03\x04 魔数
          0xFF, 0xFE, 0xFD, 0xFC, // 非法 zip 内容
        ]);
      _useFakeFilePicker(fake);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();

      expect(
        find.text(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageInvalid,
          ),
        ),
        findsOneWidget,
      );
      // 主题库不变（7 = 5 内置 + 2 自建）
      expect(container.read(readerThemeProvider).themes.length, 7);
      expect(panelTitle(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页平台：主题包 zip 导入提示不支持（明确原因）', (tester) async {
      final stored = await storePng(tester, _pngBytes, name: 'day.png');
      final packageTheme = ReaderTheme(
        id: 'web-theme',
        name: '网页主题',
        style: ReaderThemeStyle(bgImage: stored, bgType: 2),
      );
      final Uint8List? zipBytes = await tester.runAsync(
        () => ReaderThemePackage.buildZip(<ReaderTheme>[packageTheme]),
      );
      final fake = _ImportFilePicker()..resultBytes = zipBytes;
      _useFakeFilePicker(fake);
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      addTearDown(() => ReaderThemePackage.debugForceWeb = orig);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();

      expect(
        find.text(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageWebUnsupported,
          ),
        ),
        findsOneWidget,
        reason: '网页平台 zip 导入应给出明确的不支持提示',
      );
      expect(container.read(readerThemeProvider).themes.length, 7);
      expect(panelTitle(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页平台：选择器返回数据地址（不返回内容）时，zip 主题包在读取前被拦截',
        (tester) async {
      // 合法主题包编码为 data URL（网页平台未要求返回内容时的真实返回
      // 形态：bytes=null、path=数据地址）；若被读取解码本可正常导入
      final stored = await storePng(tester, _pngBytes, name: 'day.png');
      final packageTheme = ReaderTheme(
        id: 'web-zip',
        name: '网页主题包',
        style: ReaderThemeStyle(bgImage: stored, bgType: 2),
      );
      final Uint8List? zipBytes = await tester.runAsync(
        () => ReaderThemePackage.buildZip(<ReaderTheme>[packageTheme]),
      );
      final dataUrl =
          'data:application/zip;base64,${base64Encode(zipBytes!)}';
      final ownedBefore = ownedFiles().length;
      final fake = _ImportFilePicker()
        ..resultFile = () => PlatformFile(
          name: 'theme.zip',
          size: zipBytes.length,
          bytes: null,
          path: dataUrl,
        );
      _useFakeFilePicker(fake);
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      addTearDown(() => ReaderThemePackage.debugForceWeb = orig);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();

      expect(
        fake.capturedWithData,
        isTrue,
        reason: '网页平台要求选择器直接返回文件内容（JSON 导入需要）',
      );
      expect(
        find.text(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageWebUnsupported,
          ),
        ),
        findsOneWidget,
        reason: 'zip 主题包按文件名在读取文件之前拦截并给出明确提示',
      );
      // 未读入/解码 zip：主题库不变、无新图片落盘
      expect(container.read(readerThemeProvider).themes.length, 7);
      expect(ownedFiles().length, ownedBefore);
      expect(panelTitle(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页平台：选择器返回数据地址时，纯文本主题 JSON 可正常导入',
        (tester) async {
      final json =
          '{"type":"legado.readerTheme","name":"网页JSON主题","style":{}}';
      final bytes = utf8.encode(json);
      final fake = _ImportFilePicker()
        ..resultFile = () => PlatformFile(
          name: 'theme.json',
          size: bytes.length,
          bytes: null,
          path: 'data:application/json;base64,${base64Encode(bytes)}',
        );
      _useFakeFilePicker(fake);
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      addTearDown(() => ReaderThemePackage.debugForceWeb = orig);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();

      expect(fake.capturedWithData, isTrue);
      var themeState = container.read(readerThemeProvider);
      expect(themeState.themes.length, 8);
      expect(
        themeState.themes.any((t) => t.name == '网页JSON主题'),
        isTrue,
        reason: 'base64 data 地址的 JSON 主题可正常导入',
      );
      expect(find.text(AppStrings.themesImported(1)), findsOneWidget);
      expect(panelTitle(), findsOneWidget);

      // 非 base64 的 URL 编码 data URL 同样可导入
      final json2 =
          '{"type":"legado.readerTheme","name":"网页JSON主题2","style":{}}';
      fake.resultFile = () => PlatformFile(
        name: 'theme2.json',
        size: utf8.encode(json2).length,
        bytes: null,
        path: 'data:application/json,${Uri.encodeComponent(json2)}',
      );
      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();
      themeState = container.read(readerThemeProvider);
      expect(themeState.themes.length, 9);
      expect(themeState.themes.any((t) => t.name == '网页JSON主题2'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页平台：选择器返回内容（bytes + blob 地址）时 JSON 可导入，伪装成 .json 的 zip 仍提示不支持',
        (tester) async {
      final bytes = Uint8List.fromList(
        utf8.encode(
          '{"type":"legado.readerTheme","name":"网页bytes主题","style":{}}',
        ),
      );
      final fake = _ImportFilePicker()
        ..resultFile = () => PlatformFile(
          name: 'theme.json',
          size: bytes.length,
          bytes: bytes,
          path: 'blob:https://app.local/web-bytes',
        );
      _useFakeFilePicker(fake);
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      addTearDown(() => ReaderThemePackage.debugForceWeb = orig);
      container = await pumpThemeScreen(tester);
      await longPressTheme(tester, 'Beta');

      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();
      expect(
        container.read(readerThemeProvider).themes.any(
          (t) => t.name == '网页bytes主题',
        ),
        isTrue,
        reason: '网页平台选择器返回内容（bytes）时 JSON 导入正常',
      );

      // 文件名为 .json 但内容是 zip（PK 魔数）→ 仍给出网页平台不支持提示
      final fakeZip = Uint8List.fromList(<int>[
        0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x00, 0x00,
      ]);
      fake.resultFile = () => PlatformFile(
        name: 'disguised.json',
        size: fakeZip.length,
        bytes: fakeZip,
        path: 'blob:https://app.local/disguised',
      );
      await tester.tap(find.text(AppStrings.importLabel));
      await tester.pumpAndSettle();
      expect(
        find.text(
          AppStrings.importFailedShortWithReason(
            AppStrings.readerThemePackageWebUnsupported,
          ),
        ),
        findsOneWidget,
      );
      expect(container.read(readerThemeProvider).themes.length, 8);
      expect(tester.takeException(), isNull);
    });

    testWidgets('网页平台：导出/分享引用背景图的主题 → 提示不支持，不生成主题包',
        (tester) async {
      const saveChannel = MethodChannel('legado/file_save');
      MethodCall? received;
      stubSaveChannel(saveChannel, (call) => received = call);
      container = await pumpThemeScreen(tester);
      // 先在非网页状态下为 Alpha 配上背景图引用
      final id = await storePng(tester, _pngBytes, name: 'day.png');
      await container.read(readerThemeProvider.notifier).updateThemeStyle(
        'custom-alpha',
        alphaTheme().style.copyWith(bgImage: id, bgType: 2),
      );
      await tester.pumpAndSettle();
      final orig = ReaderThemePackage.debugForceWeb;
      ReaderThemePackage.debugForceWeb = true;
      addTearDown(() => ReaderThemePackage.debugForceWeb = orig);
      await longPressTheme(tester, 'Alpha');

      await tester.tap(find.text(AppStrings.exportAction));
      await tester.pumpAndSettle();
      expect(received, isNull, reason: '网页平台不得生成/写出主题包');
      expect(
        find.text(
          AppStrings.exportFailedWithReason(
            AppStrings.readerThemePackageWebUnsupported,
          ),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text(AppStrings.shareAction));
      await tester.pumpAndSettle();
      expect(share.calls, isEmpty, reason: '网页平台不得分享主题包');
      expect(
        find.text(
          AppStrings.shareFailed(AppStrings.readerThemePackageWebUnsupported),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}