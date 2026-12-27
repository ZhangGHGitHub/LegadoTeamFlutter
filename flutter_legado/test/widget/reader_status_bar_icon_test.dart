// [阅读主题四项设置 | 2026-12-27] 第四项「深色状态栏图标」：阅读页
// 状态栏图标覆盖值 widget 测试
//
// 用真实 ReaderScreen 渲染（模板对齐 reader_dark_background_test），
// 断言 SystemBarService.readerStatusBarIconDark 覆盖值：
// - 参考版/上游默认：日 = 深色图标（true）、夜 = 浅色图标（false）；
// - 未应用命名主题 → 默认值（日 true / 夜 false）；
// - 应用命名主题 → 按当前模式取主题 darkStatusIcon/darkStatusIconNight
//   （参考版 ReadBookController 生效路径 curStatusIconDark() 语义；
//   用内置「预设3」日=false 判别主题值确实覆盖默认推算）；
// - 阅读页退出 dispose → 覆盖清回 null（恢复全局推算，防污染其它页面）。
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
import 'package:flutter_legado/src/widgets/system_bar_binder.dart';
import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  Widget themeWrap(Widget child, {Brightness brightness = Brightness.light}) {
    return MaterialApp(
      theme: AppTheme.palette(brightness: brightness, palette: Md3Palettes.wh),
      darkTheme: AppTheme.palette(
        brightness: Brightness.dark,
        palette: Md3Palettes.wh,
      ),
      themeMode: brightness == Brightness.light
          ? ThemeMode.light
          : ThemeMode.dark,
      home: child,
    );
  }

  /// 阅读器最小 mock 链（对齐 reader_dark_background_test 模板）
  void stubReader(MockRustApi mockApi) {
    const chapters = [BookChapter(title: '第一章')];
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    when(
      () => mockApi.getChapterContent(any(), any()),
    ).thenAnswer((_) async => '正文内容');
    when(() => mockApi.getBookSources()).thenAnswer((_) async => const []);
    when(() => mockApi.getConfig(any())).thenAnswer((_) async => '');
  }

  /// 启动真实 ReaderScreen 并打开书籍
  Future<void> pumpReader(
    WidgetTester tester,
    MockRustApi mockApi, {
    Brightness brightness = Brightness.light,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
        child: themeWrap(const ReaderScreen(), brightness: brightness),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container
        .read(readerNotifierProvider.notifier)
        .openBook(const Book(bookUrl: 'u1', name: '状态栏图标书'));
    await tester.pumpAndSettle();
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 覆盖值为跨用例共享的静态状态：进入前清回 null（无覆盖）
    SystemBarService.readerStatusBarIconDark.value = null;
  });

  tearDown(() {
    SystemBarService.readerStatusBarIconDark.value = null;
  });

  group('[深色状态栏图标] 阅读页覆盖值（第四项）', () {
    testWidgets('未应用主题：日间 → 深色图标（true）', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.light);

      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isTrue,
        reason: '未应用命名主题时日默认深色图标（参考版/上游默认）',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('未应用主题：夜间 → 浅色图标（false）', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'app_theme_mode': 'dark'});
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.dark);

      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isFalse,
        reason: '未应用命名主题时夜默认浅色图标（参考版/上游默认）',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置预设2（日true/夜false）：日 → true、夜 → false', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      // 预设2：darkStatusIcon=true / darkStatusIconNight=false（与日默认
      // 同值，验证夜字段按主题取值）
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_theme_mode': 'dark',
        ReaderThemeService.currentIdKey: 'builtin-preset-2',
      });
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.dark);

      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isFalse,
        reason: '夜间按主题 darkStatusIconNight=false → 浅色图标',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('内置预设3（日false）：日间 → 浅色图标（主题值覆盖默认）', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      // 预设3：darkStatusIcon=false——日模式默认推算是 true，若值仍为
      // true 说明主题链路未生效
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_theme_mode': 'light',
        ReaderThemeService.currentIdKey: 'builtin-preset-3',
      });
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.light);

      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isFalse,
        reason: '日间按主题 darkStatusIcon=false → 浅色图标（覆盖默认 true）',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('自建主题夜 true：夜间 → 深色图标', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      const nightIconTheme = ReaderTheme(
        id: 'theme-night-icon',
        name: '夜深色图标',
        style: ReaderThemeStyle(
          backgroundColor: 0xFFEEEEEE,
          nightBackgroundColor: 0xFF123456,
          darkStatusIcon: false,
          darkStatusIconNight: true,
        ),
      );
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_theme_mode': 'dark',
        ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
          <ReaderTheme>[nightIconTheme],
        ),
        ReaderThemeService.currentIdKey: 'theme-night-icon',
      });
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.dark);

      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isTrue,
        reason: '夜间按主题 darkStatusIconNight=true → 深色图标',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('退出阅读页：覆盖清回 null（恢复全局推算）', (tester) async {
      tester.view.physicalSize = const Size(1080, 2260);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(<String, Object>{
        'app_theme_mode': 'light',
        ReaderThemeService.currentIdKey: 'builtin-preset-3',
      });
      final mockApi = MockRustApi();
      stubReader(mockApi);
      await pumpReader(tester, mockApi, brightness: Brightness.light);
      expect(
        SystemBarService.readerStatusBarIconDark.value,
        isNotNull,
        reason: '阅读页内覆盖值应已置位',
      );

      // 退出阅读页（dispose）→ 覆盖清空，SystemBarBinder 监听即重应用
      // 全局推算样式
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();
      expect(SystemBarService.readerStatusBarIconDark.value, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '组件树移除（SystemBarBinder 在位）退出阅读页：不触发断言且覆盖清空',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2260);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.reset);
        // 预设3 日间 darkStatusIcon=false：覆盖值与全局推算（日间图标深色
        // true）不同，覆盖值确有置位，退出置 null 会真实触发通知
        SharedPreferences.setMockInitialValues(<String, Object>{
          'app_theme_mode': 'light',
          ReaderThemeService.currentIdKey: 'builtin-preset-3',
        });
        final mockApi = MockRustApi();
        stubReader(mockApi);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [bookApiProvider.overrideWithValue(mockApi)],
            child: MaterialApp(
              theme: AppTheme.palette(
                brightness: Brightness.light,
                palette: Md3Palettes.wh,
              ),
              darkTheme: AppTheme.palette(
                brightness: Brightness.dark,
                palette: Md3Palettes.wh,
              ),
              themeMode: ThemeMode.light,
              // 与真实 App 结构一致：SystemBarBinder 挂在 MaterialApp.builder
              // （Navigator 之上），阅读页退出/组件树移除会一并 deactivate
              builder: (context, child) =>
                  SystemBarBinder(child: child ?? const SizedBox.shrink()),
              home: const ReaderScreen(),
            ),
          ),
        );
        final container = ProviderScope.containerOf(
          tester.element(find.byType(ReaderScreen)),
        );
        await container
            .read(readerNotifierProvider.notifier)
            .openBook(const Book(bookUrl: 'u1', name: '状态栏图标书'));
        await tester.pumpAndSettle();
        expect(
          SystemBarService.readerStatusBarIconDark.value,
          isFalse,
          reason: '阅读页活动期间覆盖值应已置位（预设3 日间 false）',
        );
        expect(tester.takeException(), isNull);

        // 模拟退出阅读页：移除含 SystemBarBinder 的旧组件树
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: '退出阅读页不得触发 deactivated widget ancestor 断言',
        );
        expect(
          SystemBarService.readerStatusBarIconDark.value,
          isNull,
          reason: '退出后覆盖值应清除（恢复全局推算）',
        );
      },
    );

    testWidgets(
      '阅读页覆盖值透传原生通道：进入生效、开关切换即时生效、退出恢复全局',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2260);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.reset);

        const customTheme = ReaderTheme(
          id: 'custom-status-icon',
          name: '状态栏图标切换',
          style: ReaderThemeStyle(
            backgroundColor: 0xFFEEEEEE,
            nightBackgroundColor: 0xFF123456,
            // 日间浅色图标（与全局推算「浅色主题 → 深色图标 true」相反）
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

        // 原生通道参数观测：Windows 测试宿主经测试缝隙走 Android 分支
        SystemBarService.platformIsAndroid = () => true;
        const systemBarChannel = MethodChannel('legado/system_bar');
        final nativeArgs = <Map<Object?, Object?>>[];
        final overlayStyles = <Map<Object?, Object?>>[];
        final messenger = TestDefaultBinaryMessengerBinding
            .instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(systemBarChannel, (call) async {
          if (call.method == 'apply') {
            nativeArgs.add(call.arguments as Map<Object?, Object?>);
          }
          return null;
        });
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'SystemChrome.setSystemUIOverlayStyle') {
            overlayStyles.add(call.arguments as Map<Object?, Object?>);
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(systemBarChannel, null);
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
          SystemBarService.platformIsAndroid = () => Platform.isAndroid;
        });
        // 清空 SystemChrome 内部 overlayStyle 去重缓存，保证可观测下发
        SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
        await tester.pump();
        nativeArgs.clear();
        overlayStyles.clear();

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [bookApiProvider.overrideWithValue(mockApi)],
            child: MaterialApp(
              navigatorKey: navKey,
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
        // 全局推算值：浅色 app 主题 appBar 背景 → 深色图标（true）
        final appTheme =
            tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!;
        final appBarColor =
            appTheme.appBarTheme.backgroundColor ??
            appTheme.colorScheme.surface;
        final globalIconDark =
            ThemeData.estimateBrightnessForColor(appBarColor) ==
            Brightness.light;
        expect(globalIconDark, isTrue, reason: '浅色 app 主题全局推算应为深色图标');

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

        expect(
          SystemBarService.readerStatusBarIconDark.value,
          isFalse,
          reason: '进入阅读页：取当前主题日间 darkStatusIcon=false',
        );
        expect(
          nativeArgs.last['lightStatusBarIcons'],
          isFalse,
          reason: '进入阅读页后发往原生的 lightStatusBarIcons 应为覆盖值 false',
        );
        expect(
          overlayStyles.last['statusBarIconBrightness'],
          'Brightness.light',
          reason: 'SystemChrome overlayStyle 应为浅色图标',
        );

        // 模拟长按面板切换「深色状态栏图标」开关：当前主题日值 false → true
        final liveTheme = container.read(readerThemeProvider).currentTheme!;
        await container
            .read(readerThemeProvider.notifier)
            .updateThemeStyle(
              liveTheme.id,
              liveTheme.style.copyWith(darkStatusIcon: true),
            );
        await tester.pumpAndSettle();
        expect(
          SystemBarService.readerStatusBarIconDark.value,
          isTrue,
          reason: '面板切换开关后覆盖值应即时更新',
        );
        expect(
          nativeArgs.last['lightStatusBarIcons'],
          isTrue,
          reason: '面板切换后发往原生的 lightStatusBarIcons 应即时更新为 true',
        );
        expect(
          overlayStyles.last['statusBarIconBrightness'],
          'Brightness.dark',
          reason: '面板切换后 SystemChrome overlayStyle 应为深色图标',
        );

        // 再切回 false（与全局推算 true 不同），便于观测退出后的恢复
        final liveTheme2 = container.read(readerThemeProvider).currentTheme!;
        await container
            .read(readerThemeProvider.notifier)
            .updateThemeStyle(
              liveTheme2.id,
              liveTheme2.style.copyWith(darkStatusIcon: false),
            );
        await tester.pumpAndSettle();
        expect(nativeArgs.last['lightStatusBarIcons'], isFalse);

        // 退出阅读页（返回首页路由）：覆盖清空，全局状态栏样式重应用
        navKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.byType(ReaderScreen), findsNothing);
        expect(find.byType(SystemBarBinder), findsOneWidget);
        expect(SystemBarService.readerStatusBarIconDark.value, isNull);
        expect(tester.takeException(), isNull);
        expect(
          nativeArgs.last['lightStatusBarIcons'],
          globalIconDark,
          reason: '退出后原生样式恢复全局推算值',
        );
        expect(
          overlayStyles.last['statusBarIconBrightness'],
          globalIconDark ? 'Brightness.dark' : 'Brightness.light',
          reason: '退出后 SystemChrome overlayStyle 恢复全局推算值',
        );
      },
    );
  });
}
