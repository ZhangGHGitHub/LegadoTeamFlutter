// 阅读菜单内「自动翻页速度」页（对齐参考版 AutoReadContent）widget 测试
//
// 覆盖：标题 + 秒数、滑条范围 1~120 步进 1、目录/停止/设置三按钮回调、
// 返回主菜单回调。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_panel.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;

  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    stubEmptyWebdavServers(mockApi);
  });

  Future<void> pumpAutoReadPage(
    WidgetTester tester, {
    int speed = 25,
    ValueChanged<int>? onSpeedChanged,
    ValueChanged<int>? onSpeedChangeEnd,
    VoidCallback? onBack,
    VoidCallback? onStop,
    VoidCallback? onOpenCatalog,
    VoidCallback? onOpenPageAnimSettings,
    Size? surfaceSize,
    double textScale = 1.0,
  }) async {
    if (surfaceSize != null) {
      tester.view.physicalSize = surfaceSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: Scaffold(
                body: Stack(
                  children: [
                    ReaderMenuPanel(
                      visible: true,
                      onBack: () {},
                      onAddBookmark: () {},
                      onOpenCatalog: onOpenCatalog ?? () {},
                      onOpenSettings: () {},
                      onOpenAdvancedConfig: () {},
                      onOpenContentSearch: () {},
                      onReadAloud: () {},
                      onToggleAutoPage: () {},
                      onOpenReplaceRules: () {},
                      autoPageActive: true,
                      autoReadPageOpen: true,
                      autoPageSpeedSeconds: speed,
                      onAutoPageSpeedChanged: onSpeedChanged,
                      onAutoPageSpeedChangeEnd: onSpeedChangeEnd,
                      onBackFromAutoReadPage: onBack,
                      onStopAutoPage: onStop,
                      onOpenPageAnimSettings: onOpenPageAnimSettings,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('展示标题、当前秒数与 1~120 步进 1 滑条', (tester) async {
    await pumpAutoReadPage(tester, speed: 25);

    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    expect(find.text('自动翻页速度'), findsWidgets);
    expect(find.text('25s'), findsNWidgets(2));

    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(slider.min, 1);
    expect(slider.max, 120);
    expect(slider.divisions, 119);
    expect(slider.value, 25);
  });

  testWidgets('拖动滑条回调 1~120 范围内的整数秒，松手回调保存', (tester) async {
    final changes = <int>[];
    final ends = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 25,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );

    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    slider.onChanged!(120);
    slider.onChanged!(1);
    slider.onChanged!(25); // 与当前值相同：不重复回调
    expect(changes, [120, 1]);

    // 越界输入按 1~120 夹取
    slider.onChanged!(300);
    slider.onChanged!(0);
    expect(changes, [120, 1, 120, 1]);

    slider.onChangeEnd!(60);
    slider.onChangeEnd!(300);
    expect(ends, [60, 120]);
  });

  testWidgets('横屏小高度 640×360 + 文字缩放 1.5：速度页不溢出且可滚动', (tester) async {
    await pumpAutoReadPage(
      tester,
      surfaceSize: const Size(640, 360),
      textScale: 1.5,
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('reader-auto-read-scroll')),
      findsOneWidget,
    );
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('reader-auto-read-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      scrollable.position.maxScrollExtent,
      greaterThan(0),
      reason: '内容超过 0.64 窗高上限时应可滚动',
    );
  });

  testWidgets('目录 / 停止 / 设置 / 返回回调触发', (tester) async {
    var back = false;
    var stop = false;
    var catalog = false;
    var settings = false;
    await pumpAutoReadPage(
      tester,
      onBack: () => back = true,
      onStop: () => stop = true,
      onOpenCatalog: () => catalog = true,
      onOpenPageAnimSettings: () => settings = true,
    );

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-back')));
    await tester.pump();
    expect(back, isTrue);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-catalog')));
    await tester.pump();
    expect(catalog, isTrue);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-stop')));
    await tester.pump();
    expect(stop, isTrue);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-settings')));
    await tester.pump();
    expect(settings, isTrue);
  });
}
