// [DEF-535-02] 「更多」全高弹层滚动到底：最后一项完整位于屏幕范围内
//
// 设备验证（docs/DEVICE_ACCEPTANCE_20261227_2.0.535.md）现象：弹层打开后
// 滚到底，最后一项「共用布局」仅露出卡片顶部，可滚动范围差约一个卡片高度。
//
// 根因：弹层内容里的系统亮度信息（ReaderConfigPanel._buildBrightnessControl
// 的三连 FutureBuilder）首帧先显示加载占位，异步完成后展开为完整控件，
// 内容高度增加约一个卡片；Flutter 在内容变高（maxScrollExtent 增大）时
// 不调整当前 pixels——若此前已滚到底，新增的底部高度落在可视区外。
// 修正：_MoreSheetScrollView 监听 ScrollMetricsNotification，处于底部时
// 内容变高即跳到新的 maxScrollExtent（底部锚定）；并显式关闭主题统一把手
// （showDragHandle: false），避免弹层高度被额外 48dp 占位吞掉。
//
// 用例：
// 1. 正常加载完成后手势上滑到底 → 最后一项完整位于滚动视口与屏幕内；
// 2. 加载中滚到底、亮度信息随后异步展开（复现用例，修正前失败）→ 最后
//    一项仍完整位于滚动视口与屏幕内（竖屏 / 小屏 / 横屏均覆盖）。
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

  /// mock 系统亮度通道（模拟 Android 返回：支持、非自动、亮度 50%）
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

  /// 打开 阅读设置弹层 → 点「更多」打开全高弹层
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

  Finder lastItemCard() => find.ancestor(
    of: find.text('共用布局'),
    matching: find.byType(Card),
  );

  /// 最后一项卡片完整位于滚动视口与屏幕范围内
  void expectLastItemFullyVisible(WidgetTester tester, Size logicalSize) {
    final scrollRect = tester.getRect(moreScrollView());
    final card = lastItemCard();
    expect(card, findsOneWidget, reason: '最后一项「共用布局」卡片应存在');
    final cardRect = tester.getRect(card);
    expect(
      cardRect.top,
      greaterThanOrEqualTo(scrollRect.top - 0.01),
      reason: '最后一项顶部应位于滚动视口内（card=$cardRect scroll=$scrollRect）',
    );
    expect(
      cardRect.bottom,
      lessThanOrEqualTo(scrollRect.bottom + 0.01),
      reason: '最后一项底部应完整位于滚动视口内（card=$cardRect scroll=$scrollRect）',
    );
    expect(
      cardRect.top,
      greaterThanOrEqualTo(-0.01),
      reason: '最后一项顶部应位于屏幕内（card=$cardRect）',
    );
    expect(
      cardRect.bottom,
      lessThanOrEqualTo(logicalSize.height + 0.01),
      reason: '最后一项底部应位于屏幕范围内（card=$cardRect screen=$logicalSize）',
    );
  }

  testWidgets('正常加载完成后手势上滑到底：最后一项完整位于屏幕范围内', (tester) async {
    mockBrightness();
    await openMoreSheet(tester, const Size(360, 640));
    // 等待亮度信息加载完成（内容高度稳定）
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('自动亮度'), findsOneWidget, reason: '亮度控件应已加载完成');

    // 用户手势上滑到底（多次 fling + 回弹稳定）
    for (var i = 0; i < 6; i++) {
      await tester.fling(moreScrollView(), const Offset(0, -400), 3000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final position = morePosition(tester);
    expect(
      position.pixels,
      closeTo(position.maxScrollExtent, 0.5),
      reason: '上滑到底后应处于 maxScrollExtent',
    );
    expectLastItemFullyVisible(tester, const Size(360, 640));
  });

  group('加载中滚到底后亮度信息异步展开（复现 DEF-535-02）', () {
    const sizes = <String, Size>{
      '竖屏 360x640': Size(360, 640),
      '小屏 360x480': Size(360, 480),
      '横屏 640x360': Size(640, 360),
    };
    sizes.forEach((label, size) {
      testWidgets('$label：内容变高后最后一项仍完整位于屏幕范围内', (tester) async {
        // 亮度通道延迟返回，制造「弹层首帧内容较矮，稍后变高」的时序
        mockBrightness(delay: const Duration(milliseconds: 200));
        await openMoreSheet(tester, size);

        // 此时亮度 FutureBuilder 仍处于加载占位（内容较矮），用户立即滚到底
        final position = morePosition(tester);
        final maxBeforeExpand = position.maxScrollExtent;
        position.jumpTo(maxBeforeExpand);
        await tester.pump();

        // 等待亮度三连 Future 依次完成（面板重建重启 Future 链时需多泵几轮）
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.text('自动亮度'), findsOneWidget, reason: '亮度控件应已异步展开');
        expect(
          position.maxScrollExtent,
          greaterThan(maxBeforeExpand),
          reason: '亮度控件展开后滚动内容应变高',
        );
        expect(
          position.pixels,
          closeTo(position.maxScrollExtent, 0.5),
          reason: '内容变高时应保持底部锚定，不能停留在旧 maxScrollExtent',
        );
        expectLastItemFullyVisible(tester, size);
      });
    });
  });
}
