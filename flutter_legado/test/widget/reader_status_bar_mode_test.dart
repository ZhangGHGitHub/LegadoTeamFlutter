// [DEF-537-01 | 2026-12-28] 阅读页隐藏状态栏/导航栏与全局系统栏样式同步冲突
//
// 设备缺陷：阅读页开启「隐藏状态栏」后，SystemBarService.apply 在
// platformIsAndroid 且 transparentStatusBar=true 时会调用
// SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)，把阅读页
// 通过 _applySystemChrome 设置的 SystemUiMode.manual + overlays 覆盖掉，
// 导致状态栏重新显示（导航栏同链路）。本文件覆盖：
// 1. 隐藏状态栏后修改覆盖值（触发 SystemBarBinder 重应用）不再修改显示
//    模式，同时样式同步（overlayStyle / 原生通道）仍然进行；
// 2. 隐藏导航栏后修改覆盖值同样不再修改显示模式；
// 3. 阅读页被带标题栏的整页覆盖：恢复应用设置的显示模式，覆盖期间菜单
//    显隐不再隐藏系统栏；返回阅读页后再次隐藏；
// 4. 阅读页之上再打开阅读页：上层退出后下层仍接管并恢复隐藏设置；
// 5. 退出阅读页后显示模式与应用设置（透明状态栏开/关）一致；
// 6. 释放接管（正常退出 / 组件树整体移除）的兜底用例；
// 7. 开关浮层路由（对话框）不重新应用隐藏设置（不下发屏幕方向），
//    从带标题栏整页返回阅读页时隐藏设置重新应用。
//
// 注：原有的 4 个用例中，「退出阅读页后释放模式接管：全局 apply 恢复按
// 偏好设置显示模式」与「组件树整体移除（异常路径）同样释放模式接管」在
// DEF-537-01 修复前也会通过（修复前不拦截模式覆盖，不存在忘记释放的
// 接管标记），其作用是防止以后忘记释放接管；前两个隐藏状态栏/隐藏导航栏
// 用例才是修复前的回归判别。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/providers/reader/reader_theme_notifier.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';
import 'package:flutter_legado/src/services/system_bar_service.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
import 'package:flutter_legado/src/utils/app_route_observer.dart';
import 'package:flutter_legado/src/widgets/system_bar_binder.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  /// 阅读器最小 mock 链（对齐 reader_status_bar_region_test）
  void stubReader(MockRustApi mockApi) {
    const chapters = [BookChapter(title: '第一章')];
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(
      () => mockApi.getChapterContent(any(), any()),
    ).thenAnswer((_) async => '正文内容');
    when(() => mockApi.getBookSources()).thenAnswer((_) async => const []);
    when(() => mockApi.getConfig(any())).thenAnswer((_) async => '');
  }

  const customTheme = ReaderTheme(
    id: 'custom-mode-switch',
    name: '显示模式切换',
    style: ReaderThemeStyle(
      backgroundColor: 0xFFEEEEEE,
      nightBackgroundColor: 0xFF123456,
      darkStatusIcon: false,
      darkStatusIconNight: true,
    ),
  );

  void seedPrefs({
    bool hideStatusBar = false,
    bool hideNavigationBar = false,
    bool transparentStatusBar = true,
  }) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      // 显式写入应用系统栏偏好，不依赖默认值
      PrefKeys.transparentStatusBar: transparentStatusBar,
      PrefKeys.immNavigationBar: true,
      'hideStatusBar': hideStatusBar,
      'hideNavigationBar': hideNavigationBar,
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        <ReaderTheme>[customTheme],
      ),
      ReaderThemeService.currentIdKey: customTheme.id,
    });
  }

  /// 平台通道记录：系统栏显示模式相关调用
  late List<MethodCall> modeCalls;

  /// 平台通道记录：SystemChrome.setSystemUIOverlayStyle 调用
  late List<MethodCall> overlayStyleCalls;

  /// 平台通道记录：SystemChrome.setPreferredOrientations 调用
  late List<MethodCall> orientationCalls;

  /// 原生通道记录：legado/system_bar apply 参数
  late List<Map<Object?, Object?>> nativeArgs;

  setUp(() {
    seedPrefs();
    modeCalls = <MethodCall>[];
    overlayStyleCalls = <MethodCall>[];
    orientationCalls = <MethodCall>[];
    nativeArgs = <Map<Object?, Object?>>[];
    SystemBarService.readerStatusBarIconDark.value = null;
    SystemBarService.platformIsAndroid = () => true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIMode' ||
          call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
        modeCalls.add(call);
      } else if (call.method == 'SystemChrome.setSystemUIOverlayStyle') {
        overlayStyleCalls.add(call);
      } else if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientationCalls.add(call);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('legado/system_bar'),
      (call) async {
        if (call.method == 'apply') {
          nativeArgs.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      },
    );
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('legado/system_bar'),
      null,
    );
    SystemBarService.readerStatusBarIconDark.value = null;
    SystemBarService.platformIsAndroid = () => Platform.isAndroid;
  });

  Future<GlobalKey<NavigatorState>> pumpHostAndReader(
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2260);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
        child: MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[
            appRouteObserver,
            opaquePageRouteObserver,
          ],
          theme: AppTheme.palette(
            brightness: Brightness.light,
            palette: Md3Palettes.wh,
          ),
          darkTheme: AppTheme.palette(
            brightness: Brightness.dark,
            palette: Md3Palettes.wh,
          ),
          themeMode: ThemeMode.light,
          builder: (context, child) =>
              SystemBarBinder(child: child ?? const SizedBox.shrink()),
          home: const Scaffold(body: Center(child: Text('home-page'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    navKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const ReaderScreen()),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container
        .read(readerNotifierProvider.notifier)
        .openBook(const Book(bookUrl: 'u1', name: '系统栏模式书'));
    await tester.pumpAndSettle();
    await tester.pump();
    return navKey;
  }

  /// 触发阅读页覆盖值变化 → SystemBarBinder 重应用全局样式
  Future<void> toggleReaderIconDark(WidgetTester tester) async {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    final liveTheme = container.read(readerThemeProvider).currentTheme!;
    await container
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(
          liveTheme.id,
          liveTheme.style.copyWith(
            darkStatusIcon: !(liveTheme.style.darkStatusIcon),
          ),
        );
    await tester.pumpAndSettle();
    await tester.pump();
  }

  List<MethodCall> overlayModeCalls() => modeCalls
      .where((call) => call.method == 'SystemChrome.setEnabledSystemUIOverlays')
      .toList();

  bool isEdgeToEdgeCall(MethodCall call) =>
      call.method == 'SystemChrome.setEnabledSystemUIMode' &&
      call.arguments == 'SystemUiMode.edgeToEdge';

  testWidgets('隐藏状态栏后修改深色状态栏图标覆盖值：SystemBarBinder 不把显示模式改回 edgeToEdge', (
    tester,
  ) async {
    seedPrefs(hideStatusBar: true);
    await pumpHostAndReader(tester);

    // 阅读页已通过 manual + overlays 隐藏状态栏（overlays 不含 top）
    expect(overlayModeCalls(), isNotEmpty);
    final hideOverlays = overlayModeCalls().last.arguments as List<Object?>;
    expect(
      hideOverlays.toString(),
      isNot(contains('SystemUiOverlay.top')),
      reason: '阅读页进入后应以 manual overlays 隐藏状态栏',
    );

    modeCalls.clear();
    overlayStyleCalls.clear();
    nativeArgs.clear();
    await toggleReaderIconDark(tester);

    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '覆盖值已切换，触发 SystemBarBinder 重应用',
    );
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);
    expect(
      modeCalls,
      isEmpty,
      reason: '接管期间不得有任何 setEnabledSystemUIMode / overlays 显示模式调用',
    );
    // 样式同步未被短路：SystemChrome overlayStyle 与原生通道仍收到覆盖值
    expect(
      overlayStyleCalls,
      isNotEmpty,
      reason: '接管期间样式同步仍须下发 SystemChrome overlayStyle',
    );
    expect(
      (overlayStyleCalls.last.arguments
          as Map<Object?, Object?>)['statusBarIconBrightness'],
      'Brightness.dark',
      reason: '覆盖值切换为 true（深色图标）后 overlayStyle 同步更新',
    );
    expect(nativeArgs, isNotEmpty, reason: '接管期间原生通道仍须同步');
    expect(
      nativeArgs.last['lightStatusBarIcons'],
      isTrue,
      reason: '原生通道收到的 lightStatusBarIcons 应为覆盖值 true',
    );
  });

  testWidgets('隐藏导航栏后修改覆盖值：SystemBarBinder 不把显示模式改回 edgeToEdge', (
    tester,
  ) async {
    seedPrefs(hideNavigationBar: true);
    await pumpHostAndReader(tester);

    expect(overlayModeCalls(), isNotEmpty);
    final hideOverlays = overlayModeCalls().last.arguments as List<Object?>;
    expect(
      hideOverlays.toString(),
      isNot(contains('SystemUiOverlay.bottom')),
      reason: '阅读页进入后应以 manual overlays 隐藏导航栏',
    );

    modeCalls.clear();
    overlayStyleCalls.clear();
    nativeArgs.clear();
    await toggleReaderIconDark(tester);

    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '覆盖值已切换，触发 SystemBarBinder 重应用',
    );
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);
    expect(
      modeCalls,
      isEmpty,
      reason: '接管期间不得有任何 setEnabledSystemUIMode / overlays 显示模式调用',
    );
    expect(
      overlayStyleCalls,
      isNotEmpty,
      reason: '接管期间样式同步仍须下发 SystemChrome overlayStyle',
    );
    expect(
      (overlayStyleCalls.last.arguments
          as Map<Object?, Object?>)['statusBarIconBrightness'],
      'Brightness.dark',
    );
    expect(nativeArgs, isNotEmpty);
    expect(nativeArgs.last['lightStatusBarIcons'], isTrue);
  });

  testWidgets('阅读页被带标题栏整页覆盖：恢复应用显示模式，返回阅读页后再次隐藏', (tester) async {
    seedPrefs(hideStatusBar: true);
    final navKey = await pumpHostAndReader(tester);

    modeCalls.clear();
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          appBar: _PageAppBar(),
          body: Center(child: Text('目录页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('目录页'), findsOneWidget);
    expect(
      SystemBarService.readerManagesSystemUiMode,
      isFalse,
      reason: '被整页覆盖期间暂停阅读页的模式接管',
    );
    expect(
      modeCalls.where(isEdgeToEdgeCall),
      isNotEmpty,
      reason: '透明状态栏开启时覆盖期间按应用设置恢复 setEnabledSystemUIMode(edgeToEdge)',
    );
    expect(
      isEdgeToEdgeCall(modeCalls.last),
      isTrue,
      reason: '覆盖期间最后一次显示模式设置为应用设置的 edgeToEdge',
    );

    // 覆盖期间菜单显隐触发的 _applySystemChrome 不得再隐藏系统栏
    modeCalls.clear();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen, skipOffstage: false)),
    );
    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pumpAndSettle();
    await tester.pump();
    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(
      modeCalls,
      isEmpty,
      reason: '被整页覆盖期间 _applySystemChrome 不得修改系统栏显示模式',
    );

    // 返回阅读页：再次接管并重新隐藏状态栏（重新应用完整隐藏设置）
    modeCalls.clear();
    orientationCalls.clear();
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);
    expect(overlayModeCalls(), isNotEmpty);
    expect(
      overlayModeCalls().last.arguments.toString(),
      isNot(contains('SystemUiOverlay.top')),
      reason: '返回阅读页后重新应用隐藏状态栏设置',
    );
    expect(orientationCalls, isNotEmpty, reason: '从未被覆盖状态恢复时重新应用完整隐藏设置（含屏幕方向）');
    expect(
      modeCalls.where(isEdgeToEdgeCall),
      isEmpty,
      reason: '返回阅读页后不应再按应用设置恢复 edgeToEdge',
    );
  });

  testWidgets('开关浮层路由（对话框）不重新应用隐藏设置：不下发屏幕方向', (tester) async {
    seedPrefs(hideStatusBar: true);
    await pumpHostAndReader(tester);
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);

    modeCalls.clear();
    orientationCalls.clear();
    // 打开浮层对话框（非不透明页面级路由）：不释放接管
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(ReaderScreen)),
        builder: (_) => const AlertDialog(content: Text('浮层对话框')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('浮层对话框'), findsOneWidget);
    expect(
      SystemBarService.readerManagesSystemUiMode,
      isTrue,
      reason: '浮层不释放阅读页的系统栏显示模式接管',
    );
    expect(orientationCalls, isEmpty, reason: '打开浮层不应重新应用隐藏设置（不得重新下发屏幕方向）');
    expect(modeCalls, isEmpty, reason: '打开浮层不应修改系统栏显示模式');

    // 关闭浮层对话框
    Navigator.of(tester.element(find.text('浮层对话框'))).pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('浮层对话框'), findsNothing);
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);
    expect(orientationCalls, isEmpty, reason: '关闭浮层不应重新应用隐藏设置（不得重新下发屏幕方向）');
    expect(modeCalls, isEmpty, reason: '关闭浮层不应修改系统栏显示模式');
  });

  testWidgets('阅读页之上再开阅读页：上层退出后下层仍接管并恢复其隐藏设置', (tester) async {
    seedPrefs(hideStatusBar: true);
    final navKey = await pumpHostAndReader(tester);

    navKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const ReaderScreen()),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);

    modeCalls.clear();
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerManagesSystemUiMode,
      isTrue,
      reason: '上层阅读页退出后下层阅读页仍保持系统栏显示模式接管',
    );
    expect(overlayModeCalls(), isNotEmpty, reason: '下层阅读页重新显示应重新应用隐藏设置');
    expect(
      overlayModeCalls().last.arguments.toString(),
      isNot(contains('SystemUiOverlay.top')),
      reason: '下层阅读页重新显示后再次隐藏状态栏',
    );
    expect(
      overlayModeCalls().last.arguments.toString(),
      contains('SystemUiOverlay.bottom'),
      reason: '默认不隐藏导航栏（overlays 保留 bottom）',
    );
    expect(
      isEdgeToEdgeCall(modeCalls.last),
      isFalse,
      reason: '上层阅读页退出后不得把下层阅读页的隐藏模式改回 edgeToEdge',
    );
  });

  testWidgets('退出阅读页后系统栏显示模式与应用设置一致：透明状态栏开启', (tester) async {
    seedPrefs(hideStatusBar: true, transparentStatusBar: true);
    final navKey = await pumpHostAndReader(tester);
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);

    modeCalls.clear();
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsNothing);
    expect(SystemBarService.readerManagesSystemUiMode, isFalse);
    expect(
      modeCalls.where(isEdgeToEdgeCall),
      isNotEmpty,
      reason: '透明状态栏开启：退出阅读页后按应用设置恢复 edgeToEdge',
    );
  });

  testWidgets('退出阅读页后系统栏显示模式与应用设置一致：透明状态栏关闭', (tester) async {
    seedPrefs(hideStatusBar: true, transparentStatusBar: false);
    final navKey = await pumpHostAndReader(tester);
    expect(SystemBarService.readerManagesSystemUiMode, isTrue);

    modeCalls.clear();
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsNothing);
    expect(SystemBarService.readerManagesSystemUiMode, isFalse);
    expect(
      modeCalls.where(isEdgeToEdgeCall),
      isEmpty,
      reason: '透明状态栏关闭：不得写死恢复 edgeToEdge，应使用手动全部显示 overlays',
    );
    expect(overlayModeCalls(), isNotEmpty);
    final overlays = overlayModeCalls().last.arguments.toString();
    expect(overlays, contains('SystemUiOverlay.top'));
    expect(overlays, contains('SystemUiOverlay.bottom'));
  });

  // 以下两个释放类用例在修复前也会通过，作用是防止以后忘记释放接管标记。
  testWidgets('退出阅读页后释放模式接管：全局 apply 恢复按偏好设置显示模式', (tester) async {
    seedPrefs(hideStatusBar: true);
    final navKey = await pumpHostAndReader(tester);

    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsNothing);

    modeCalls.clear();
    await SystemBarService.apply(
      transparentStatusBar: false,
      immNavigationBar: true,
      appBarColor: const Color(0xFFFFFFFF),
      navigationBarColor: const Color(0xFFFFFFFF),
    );
    expect(
      overlayModeCalls(),
      isNotEmpty,
      reason: '标记清除后全局 apply 应重新设置系统栏显示模式',
    );
    expect(
      overlayModeCalls().last.arguments.toString(),
      contains('SystemUiOverlay.top'),
    );
  });

  testWidgets('组件树整体移除（异常路径）同样释放模式接管', (tester) async {
    seedPrefs(hideStatusBar: true);
    await pumpHostAndReader(tester);

    // 模拟异常路径：整棵组件树被替换，阅读页随之 dispose
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsNothing);

    modeCalls.clear();
    await SystemBarService.apply(
      transparentStatusBar: true,
      immNavigationBar: true,
      appBarColor: const Color(0xFFFFFFFF),
      navigationBarColor: const Color(0xFFFFFFFF),
    );
    expect(
      modeCalls.where(isEdgeToEdgeCall),
      isNotEmpty,
      reason: '标记清除后全局 apply 应重新按 transparentStatusBar 设置 edgeToEdge',
    );
  });
}

/// 整页覆盖路由的 AppBar（带标题栏页面）
class _PageAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _PageAppBar();

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(title: const Text('目录'));
  }
}
