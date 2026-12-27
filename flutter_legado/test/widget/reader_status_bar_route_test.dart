// [背景图片/状态栏图标 | 2026-12-28] 阅读页状态栏图标覆盖值的路由切换测试
// — 全栈工程师
//
// 行为契约：
// 1. 阅读页之上打开**不透明页面级路由**（目录/搜索等）：临时清除覆盖值，
//    上层使用应用全局状态栏样式；返回阅读页恢复主题设置；
// 2. 阅读页内打开浮层（阅读设置面板/对话框等非不透明页面级路由）：覆盖值
//    保持不变；
// 3. 阅读页之上再打开一个阅读页 / 用新阅读页替换当前阅读页：每个阅读页
//    只清除自己设置的覆盖值——原阅读页返回后其设置保持不变、被替换后
//    新阅读页的设置正常。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';
import 'package:flutter_legado/src/services/system_bar_service.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
import 'package:flutter_legado/src/utils/app_route_observer.dart';
import 'package:flutter_legado/src/widgets/reader/reader_settings_sheet.dart';
import 'package:flutter_legado/src/widgets/system_bar_binder.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  /// 阅读器最小 mock 链（对齐 reader_status_bar_icon_test 模板）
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
    // 预设3：日间 darkStatusIcon=false（覆盖值为 false，全局推算为 true）
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.currentIdKey: 'builtin-preset-3',
    });
    SystemBarService.readerStatusBarIconDark.value = null;
  });

  tearDown(() {
    SystemBarService.readerStatusBarIconDark.value = null;
    SystemBarService.platformIsAndroid = () => Platform.isAndroid;
  });

  /// 宿主：全局 SystemBarBinder 在位，注册两项路由观察器
  Future<GlobalKey<NavigatorState>> pumpHost(
    WidgetTester tester,
    MockRustApi mockApi, {
    List<Map<Object?, Object?>>? overlayStyles,
  }) async {
    tester.view.physicalSize = const Size(1080, 2260);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setSystemUIOverlayStyle') {
        overlayStyles?.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
    await tester.pump();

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
    return navKey;
  }

  Future<void> pushReader(
    WidgetTester tester,
    GlobalKey<NavigatorState> navKey, {
    Widget? child,
  }) async {
    navKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => child ?? const ReaderScreen()),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openBook(WidgetTester tester) async {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen, skipOffstage: false).first),
    );
    await container
        .read(readerNotifierProvider.notifier)
        .openBook(const Book(bookUrl: 'u1', name: '状态栏图标书'));
    await tester.pumpAndSettle();
  }

  testWidgets('阅读页之上打开不透明页面：临时清除覆盖（用全局样式），返回后恢复主题设置',
      (tester) async {
    // 测试宿主固定走非 Android 分支：SystemChrome 下发可被直接观测
    SystemBarService.platformIsAndroid = () => false;
    final overlayStyles = <Map<Object?, Object?>>[];
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi, overlayStyles: overlayStyles);

    final beforePush = overlayStyles.length;
    await pushReader(tester, navKey);
    await openBook(tester);
    expect(overlayStyles.length, greaterThan(beforePush));
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '阅读页内覆盖值 = 主题 darkStatusIcon(false)',
    );
    expect(overlayStyles.last['statusBarIconBrightness'], 'Brightness.light');

    // 阅读页之上打开普通页面（不透明页面级路由）：清除覆盖，上层用全局样式
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Center(child: Text('普通页面')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('普通页面'), findsOneWidget);
    expect(
      find.byType(ReaderScreen, skipOffstage: false),
      findsOneWidget,
      reason: '阅读页仍在栈中（离屏但保留状态）',
    );
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isNull,
      reason: '上层页面打开期间应清除阅读主题的状态栏图标覆盖',
    );
    expect(
      overlayStyles.last['statusBarIconBrightness'],
      'Brightness.dark',
      reason: '浅色应用主题的全局样式为深色状态栏图标（不再沿用阅读主题浅色图标）',
    );

    // 返回阅读页：按当前主题恢复覆盖值
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '返回阅读页应恢复主题的状态栏图标覆盖',
    );
    expect(overlayStyles.last['statusBarIconBrightness'], 'Brightness.light');
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读页内打开设置面板/对话框：覆盖值保持不变，关闭后仍保持', (tester) async {
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    await openBook(tester);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);

    // 阅读设置面板（底部弹层，非不透明页面级路由）
    final readerContext = tester.element(find.byType(ReaderScreen));
    ReaderSettingsSheet.show(readerContext);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsSheet), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '阅读设置面板打开期间保持阅读主题的状态栏图标覆盖值',
    );
    Navigator.of(
      tester.element(find.byType(ReaderSettingsSheet)),
    ).pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsSheet), findsNothing);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '关闭设置面板后仍保持阅读主题覆盖值',
    );

    // 对话框同样属于浮层：不切换状态栏图标
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(ReaderScreen)),
        builder: (_) => const AlertDialog(content: Text('对话框内容')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('对话框内容'), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '对话框打开期间保持阅读主题覆盖值',
    );
    Navigator.of(tester.element(find.text('对话框内容'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('对话框内容'), findsNothing);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读页之上再打开阅读页再返回：两个阅读页主题值不同，返回恢复原阅读页的值',
      (tester) async {
    // 预设2：日间 darkStatusIcon=true / 夜间 darkStatusIconNight=false
    // → 浅色主题下的阅读页 A 取 true；深色 Theme 包裹的阅读页 B 取 false
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      ReaderThemeService.currentIdKey: 'builtin-preset-2',
    });
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    await openBook(tester);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '原阅读页 A（浅色 Theme）取日间值 true',
    );

    // 第二个阅读页 B 覆盖在 A 之上：深色 Theme → 取夜间值 false（与 A 不同）
    await pushReader(
      tester,
      navKey,
      child: Theme(
        data: ThemeData(brightness: Brightness.dark),
        child: const ReaderScreen(),
      ),
    );
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '新阅读页 B 按自己的主题（深色）设置覆盖值 false',
    );
    // 返回原阅读页 A：新阅读页 B 关闭不得清掉 A 的设置，恢复 A 的值 true
    // （而非 B 的 false）
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isTrue,
      reason: '返回后恢复原阅读页 A 的状态栏图标设置（true），非 B 的 false',
    );
    expect(overlayOrValueStillApplied(tester), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从阅读页浮层中再打开不透明页面：清除覆盖，返回后恢复', (tester) async {
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    await openBook(tester);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);

    // 阅读页内打开设置面板（浮层）
    ReaderSettingsSheet.show(tester.element(find.byType(ReaderScreen)));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsSheet), findsOneWidget);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);

    // 从浮层中再打开一个不透明页面（整页）：阅读页收不到直接 didPushNext，
    // 经完整路由栈感知并清除覆盖
    Navigator.of(tester.element(find.byType(ReaderSettingsSheet))).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(
          body: Center(child: Text('浮层之上的整页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('浮层之上的整页'), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isNull,
      reason: '浮层之上再打开不透明页面：同样应清除阅读主题的状态栏图标覆盖',
    );

    // 返回浮层：栈顶回到浮层（非不透明页面级路由）→ 恢复阅读主题覆盖值
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderSettingsSheet), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '返回浮层后恢复阅读主题的状态栏图标覆盖',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('用新的阅读页替换当前阅读页：新阅读页的状态栏图标设置正常', (tester) async {
    final mockApi = MockRustApi();
    stubReader(mockApi);
    final navKey = await pumpHost(tester, mockApi);
    await pushReader(tester, navKey);
    expect(SystemBarService.readerStatusBarIconDark.value, isFalse);

    // pushReplacement：旧阅读页被新阅读页替换（旧页随后销毁）
    navKey.currentState!.pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const ReaderScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(
      SystemBarService.readerStatusBarIconDark.value,
      isFalse,
      reason: '旧阅读页销毁不得清掉新阅读页设置的覆盖值',
    );

    // 新阅读页退出：覆盖清空，恢复全局推算
    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(SystemBarService.readerStatusBarIconDark.value, isNull);
    expect(tester.takeException(), isNull);
  });
}

/// 辅助：覆盖值在阅读页可见期间确实为阅读主题设置值（非 null）
bool overlayOrValueStillApplied(WidgetTester tester) {
  expect(find.byType(ReaderScreen), findsOneWidget);
  return SystemBarService.readerStatusBarIconDark.value != null;
}
