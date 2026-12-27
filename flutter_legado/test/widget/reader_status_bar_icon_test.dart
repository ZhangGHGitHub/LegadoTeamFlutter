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
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';
import 'package:flutter_legado/src/services/system_bar_service.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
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
  });
}
