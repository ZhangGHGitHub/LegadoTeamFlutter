// [DEF-535-02 回归 | 2026-12-28] 「更多」弹层高屏（初始内容不超过一屏）：
// 亮度控件异步展开后仍停留在顶部（不错误吸底）— 全栈工程师
//
// 缺陷：内容原本不超过一屏时 maxScrollExtent 恒为 0，「是否在底部」判断
// 恒真；之后内容变高超过一屏（亮度控件加载完成）会被错误滚到底部，
// 而用户并未滚动过。
// 修复：仅当原本可滚动（上一布局 maxScrollExtent > 0）且处于底部时才
// 底部锚定。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';
import 'package:flutter_legado/src/utils/app_scroll_behavior.dart';
import 'package:flutter_legado/src/widgets/reader/reader_settings_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const brightnessChannel = MethodChannel('io.legado.app/brightness');

  /// mock 系统亮度通道（延迟返回模拟异步加载）
  void mockBrightness({Duration delay = Duration.zero}) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(brightnessChannel, (call) async {
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
      switch (call.method) {
        case 'isBrightnessSupported':
          return true;
        case 'isAutoBrightness':
          return false;
        case 'getSystemBrightness':
          return 128;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(brightnessChannel, null),
    );
  }

  Future<void> openMoreSheet(WidgetTester tester, Size logicalSize) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = logicalSize * 3.0;
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(MockBookApi())],
        child: MaterialApp(
          theme: AppTheme.palette(
            brightness: Brightness.light,
            palette: Md3Palettes.wh,
          ),
          scrollBehavior: AppScrollBehavior(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ReaderSettingsSheet.show(context),
                child: const Text('open-settings'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Finder moreScrollView() => find.ancestor(
    of: find.text('共用布局'),
    matching: find.byType(SingleChildScrollView),
  );

  ScrollPosition morePosition(WidgetTester tester) {
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: moreScrollView(), matching: find.byType(Scrollable)),
    );
    return scrollable.position;
  }

  testWidgets('高屏：初始内容不超过一屏，亮度控件加载完成后弹层仍停留在顶部',
      (tester) async {
    mockBrightness(delay: const Duration(milliseconds: 200));
    // 高屏（逻辑 360×4500，超过加载占位内容总高）：加载占位内容不超过一屏（
    // maxScrollExtent=0），亮度控件展开后内容超过一屏。
    // 自动翻页分组移除后内容变矮，原 4680 调整为 4500；该值为维持前提的
    // 经验值（实测 4300 时初始占位已可滚动 maxScrollExtent=134，4500 时
    // 初始不可滚动且展开后可滚动），余量有限，若弹层内容高度再变化需复核
    await openMoreSheet(tester, const Size(360, 4500));

    final position = morePosition(tester);
    expect(
      position.maxScrollExtent,
      0,
      reason: '前置条件：初始占位内容不超过一屏（不可滚动）',
    );
    expect(position.pixels, 0);

    // 等待亮度控件异步展开（内容高度增长到超过一屏）
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('自动亮度'), findsOneWidget, reason: '亮度控件应已异步展开');
    expect(
      position.maxScrollExtent,
      greaterThan(0),
      reason: '亮度控件展开后内容应超过一屏（变为可滚动）',
    );
    expect(
      position.pixels,
      0,
      reason: '初始不可滚动且用户未滚动过：内容变高后仍应停留在顶部，不得自动吸底',
    );
    expect(tester.takeException(), isNull);
  });
}
