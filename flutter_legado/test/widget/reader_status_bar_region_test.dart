// [深色状态栏图标 | 2026-12-28] DEF-536-01 回归测试：阅读页状态栏样式声明
//
// 设备缺陷：从带 AppBar 的页面进入阅读页后，路由切换动画期间 AppBar 的
// AnnotatedRegion 会按应用统一样式覆盖状态栏图标，动画结束后阅读页没有
// 自己的声明，样式不再恢复；主题面板切换开关同样不生效。
//
// 本文件覆盖：
// 1. 从带 AppBar 的页面进入阅读页（覆盖值 = 阅读主题设置）并返回目录等
//    带 AppBar 的页面后再返回：最终系统收到的样式为阅读主题设置；
// 2. 主题面板切换「深色状态栏图标」开关后，阅读页声明的样式即时更新。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  /// 阅读器最小 mock 链（对齐 reader_status_bar_icon_test）
  void stubReader(MockRustApi mockApi) {
    const chapters = [BookChapter(title: '第一章')];
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(
      () => mockApi.getChapterContent(any(), any()),
    ).thenAnswer((_) async => '正文内容');
    when(() => mockApi.getBookSources()).thenAnswer((_) async => const []);
    when(() => mockApi.getConfig(any())).thenAnswer((_) async => '');
  }

  setUp(() {
    // 预设3：日间 darkStatusIcon=false（覆盖值 false = 浅色图标；
    // 浅色应用主题的全局样式为深色图标 true，二者可区分）
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.currentIdKey: 'builtin-preset-3',
    });
    SystemBarService.readerStatusBarIconDark.value = null;
    SystemBarService.platformIsAndroid = () => false;
    // 清空 SystemChrome 内部去重缓存，保证每例可观测最新样式
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    SystemBarService.readerStatusBarIconDark.value = null;
    SystemBarService.platformIsAndroid = () => Platform.isAndroid;
  });

  /// 宿主：全局 SystemBarBinder 在位，首页为带 AppBar 的页面（应用统一样式）
  Future<GlobalKey<NavigatorState>> pumpHost(
    WidgetTester tester,
    MockRustApi mockApi,
  ) async {
    tester.view.physicalSize = const Size(1080, 2260);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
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
          home: const Scaffold(
            appBar: _HostAppBar(),
            body: Center(child: Text('home-page')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    return navKey;
  }

  Future<void> pushReader(
    WidgetTester tester,
    GlobalKey<NavigatorState> navKey,
  ) async {
    navKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const ReaderScreen()),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container
        .read(readerNotifierProvider.notifier)
        .openBook(const Book(bookUrl: 'u1', name: '状态栏图标书'));
    await tester.pumpAndSettle();
    // 路由切换动画结束再多绘制一帧，确保最终样式已下发给系统
    await tester.pump();
  }

  testWidgets('从带 AppBar 页面进入阅读页、再返回：系统最终样式为阅读主题设置', (tester) async {
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);

    await pushReader(tester, navKey);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '阅读页内覆盖值 = 主题 darkStatusIcon(false)',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '进入阅读页后（下层为带 AppBar 页面）最终样式应为阅读主题的浅色图标',
    );

    // 阅读页之上打开带 AppBar 的页面（目录等）：使用应用统一样式（深色图标）
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          appBar: _HostAppBar(),
          body: Center(child: Text('目录页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('目录页'), findsOneWidget);
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.dark,
      reason: '带 AppBar 的上层页面应使用应用统一状态栏样式',
    );

    // 返回阅读页：恢复阅读主题的状态栏图标设置（浅色图标）
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '返回阅读页恢复阅读主题覆盖值',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '从带 AppBar 页面返回阅读页后样式应恢复为阅读主题设置',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('在主题面板切换「深色状态栏图标」开关：阅读页声明样式即时生效', (tester) async {
    // 自建主题（内置预设不可编辑）：日间 darkStatusIcon=false（浅色图标）
    const customTheme = ReaderTheme(
      id: 'custom-status-icon',
      name: '状态栏图标切换',
      style: ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        nightBackgroundColor: 0xFF123456,
        darkStatusIcon: false,
        darkStatusIconNight: true,
      ),
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        <ReaderTheme>[customTheme],
      ),
      ReaderThemeService.currentIdKey: customTheme.id,
    });
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '初始（darkStatusIcon=false）为浅色图标',
    );

    // 日间 false → true：深色图标
    final liveTheme = container.read(readerThemeProvider).currentTheme!;
    await container
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(
          liveTheme.id,
          liveTheme.style.copyWith(darkStatusIcon: true),
        );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(SystemBarService.readerStatusBarIconDark.value, isTrue);
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.dark,
      reason: '打开开关后最终样式应为深色图标',
    );

    // true → false：浅色图标
    final liveTheme2 = container.read(readerThemeProvider).currentTheme!;
    await container
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(
          liveTheme2.id,
          liveTheme2.style.copyWith(darkStatusIcon: false),
        );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '关闭开关后最终样式应为浅色图标',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖期间修改主题后返回阅读页：SystemChrome 与原生通道均为新设置', (tester) async {
    // 自建主题：日间初始 darkStatusIcon=true（深色图标，与全局一致），
    // 覆盖期间改为 false（浅色图标，与全局深色图标可区分）
    const customTheme = ReaderTheme(
      id: 'custom-covered-edit',
      name: '覆盖期间修改',
      style: ReaderThemeStyle(
        backgroundColor: 0xFFEEEEEE,
        nightBackgroundColor: 0xFF123456,
        darkStatusIcon: true,
        darkStatusIconNight: false,
      ),
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        <ReaderTheme>[customTheme],
      ),
      ReaderThemeService.currentIdKey: customTheme.id,
    });
    SystemBarService.platformIsAndroid = () => true;
    const systemBarChannel = MethodChannel('legado/system_bar');
    final nativeArgs = <Map<Object?, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(systemBarChannel, (call) async {
      if (call.method == 'apply') {
        nativeArgs.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(systemBarChannel, null),
    );

    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    expect(SystemBarService.readerStatusBarIconDark.value, isTrue);

    // 阅读页之上推入带 AppBar 的整页（设备上的主题面板就是整页路由）
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          appBar: _HostAppBar(),
          body: Center(child: Text('主题面板')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('主题面板'), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isNull,
      reason: '阅读页被整页覆盖期间覆盖值暂时清空',
    );

    // 覆盖期间修改阅读主题「深色状态栏图标」：true → false
    final liveTheme = container.read(readerThemeProvider).currentTheme!;
    await container
        .read(readerThemeProvider.notifier)
        .updateThemeStyle(
          liveTheme.id,
          liveTheme.style.copyWith(darkStatusIcon: false),
        );
    await tester.pumpAndSettle();

    // 返回阅读页：pumpAndSettle 后额外 pump 一帧
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '返回阅读页后按修改后的主题恢复覆盖值 false',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '返回阅读页后 SystemChrome 最终样式为阅读主题的浅色图标',
    );
    expect(nativeArgs, isNotEmpty);
    expect(
      nativeArgs.last['lightStatusBarIcons'],
      isFalse,
      reason: '返回阅读页后原生通道最近一次 lightStatusBarIcons 为期望值 false',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出阅读页回到带 AppBar 页面：恢复应用统一样式且覆盖值清空', (tester) async {
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);

    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsNothing);
    expect(SystemBarService.readerStatusBarIconDark.value, isNull);
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.dark,
      reason: '退出阅读页后恢复浅色应用主题的统一状态栏样式（深色图标）',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读页之上再开阅读页再返回：SystemChrome 恢复下层阅读页样式', (tester) async {
    // 预设2：日间 darkStatusIcon=true / 夜间 darkStatusIconNight=false
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.currentIdKey: 'builtin-preset-2',
    });
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '下层阅读页（浅色主题）取日间值 true',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.dark,
      reason: '下层阅读页期望深色图标',
    );

    // 上层阅读页使用深色 Theme → 夜间值 false（与下层 true 不同）
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => Theme(
          data: ThemeData(brightness: Brightness.dark),
          child: const ReaderScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '上层阅读页取夜间值 false',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.light,
      reason: '上层阅读页期望浅色图标',
    );

    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '返回下层阅读页恢复其覆盖值 true',
    );
    expect(
      SystemChrome.latestStyle?.statusBarIconBrightness,
      Brightness.dark,
      reason: '返回下层阅读页后 SystemChrome 恢复下层阅读页的深色图标样式',
    );
    expect(tester.takeException(), isNull);
  });
}

/// 宿主页面 AppBar：使用主题里的应用统一状态栏样式
class _HostAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _HostAppBar();

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(title: const Text('host'));
  }
}
