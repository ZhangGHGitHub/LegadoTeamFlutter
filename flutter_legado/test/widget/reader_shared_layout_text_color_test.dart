// [阅读主题四项设置 | 2026-12-27] shareLayout 修正：共用布局下阅读页
// 日/夜文字色按模式生效 widget 测试（审查必补场景）
//
// 场景：阅读布局设为日间/夜间共用（shareLayout=true）时应用内置「预设1」
// （日文字黑 0xFF000000 / 夜文字白 0xFFFFFFFF / 夜背景黑）——
// - 日间模式：阅读页文字色 = 主题日文字色；
// - 切换到夜间：阅读页文字色 = 主题夜文字色（修正前：夜间仍显示日间
//   深色文字 → 夜背景纯黑上深字看不清）；
// - 切回日间：恢复主题日文字色。
//
// 模板：主题页阶段对齐 reader_theme_day_night_panel_test（长按卡片 =
// 应用主题 + 弹配置面板），阅读页阶段对齐 reader_status_bar_icon_test
// （真实 ReaderScreen + mock 书籍链，断言 ReaderPageView 收到的
// customTextColor）。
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
import 'package:flutter_legado/src/screens/reader_config_panel.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/screens/reader_theme_screen.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
import 'package:flutter_legado/src/widgets/reader/reader_page_view.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  /// 内置「预设1」（钉死）：日文字黑 / 夜文字白 / 夜背景黑
  final preset1 = kBuiltInReaderThemes.firstWhere(
    (t) => t.id == 'builtin-preset-1',
  );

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

  /// 阅读页分页视图当前收到的文字色
  int pageTextColor(WidgetTester tester) =>
      tester
          .widget<ReaderPageView>(find.byType(ReaderPageView).first)
          .customTextColor;

  testWidgets('共用布局：应用「预设1」→ 夜间用主题夜文字色，切回日恢复', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': 'light',
      'shareLayout': true,
    });
    final mockApi = MockRustApi();
    stubReader(mockApi);

    // ===== 阶段一：主题页长按「预设1」= 应用（静默）+ 弹配置面板 =====
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[bookApiProvider.overrideWithValue(mockApi)],
        child: MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: ThemeMode.light,
          home: const ReaderThemeScreen(),
        ),
      ),
    );
    final themeContainer = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    // 预热阅读器设置加载（同 reader_theme_day_night_panel_test 模式）
    themeContainer.read(readerNotifierProvider);
    await tester.pumpAndSettle();
    await tester.longPress(find.text(preset1.name));
    await tester.pumpAndSettle();

    // 持久化核对：共用桶日值 + 夜槽键夜值（isNight 两态读取一致，
    // 阅读页按模式取值的前提）
    final dayAdv = await ReaderAdvancedConfig.load(isNight: false);
    expect(dayAdv.shareLayout, isTrue);
    expect(dayAdv.customTextColor, 0xFF000000);
    expect(dayAdv.nightCustomTextColor, 0xFFFFFFFF);
    final nightAdv = await ReaderAdvancedConfig.load(isNight: true);
    expect(nightAdv.customTextColor, 0xFF000000);
    expect(nightAdv.nightCustomTextColor, 0xFFFFFFFF);

    // 关闭配置面板（点 barrier），避免切树时残留路由
    await tester.tapAt(const Offset(500, 8));
    await tester.pumpAndSettle();

    // ===== 阶段二：阅读页（日）→ 切夜 → 切回日 =====
    tester.view.physicalSize = const Size(1080, 2260);
    tester.view.devicePixelRatio = 3.0;

    Future<void> pumpReaderTree(Brightness brightness) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[bookApiProvider.overrideWithValue(mockApi)],
          child: themeWrap(const ReaderScreen(), brightness: brightness),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpReaderTree(Brightness.light);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container
        .read(readerNotifierProvider.notifier)
        .openBook(const Book(bookUrl: 'u1', name: '文字色书'));
    await tester.pumpAndSettle();

    // 日间模式：阅读页文字色 = 主题日文字色（黑）
    expect(
      pageTextColor(tester),
      0xFF000000,
      reason: '共用布局日间：主题日文字色生效',
    );

    // 切换到夜间：didChangeDependencies 触发按模式重载 → 夜文字色（白）
    await pumpReaderTree(Brightness.dark);
    expect(
      pageTextColor(tester),
      0xFFFFFFFF,
      reason: '共用布局夜间：主题夜文字色生效（修正前为日间深色 → 深底深字）',
    );

    // 切回日间：恢复主题日文字色
    await pumpReaderTree(Brightness.light);
    expect(
      pageTextColor(tester),
      0xFF000000,
      reason: '共用布局切回日间：日文字色恢复',
    );
    expect(tester.takeException(), isNull);
  });
}