// 阅读菜单内「自动翻页速度」页（对齐参考版 AutoReadContent / TinySliderSettingItem）
// widget 测试
//
// 覆盖：卡片默认折叠布局（标题/当前值/减小/数值/增大）、步进增减与 1/120
// 边界、点击标题展开/收起滑条、展开后拖动滑条（松手保存）、目录/停止/设置
// 回调、横屏小高度大字体不溢出可滚动。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_panel.dart';

import '../mocks/mocks.dart';

/// 速度页宿主：托管当前速度，模拟 ReaderScreen 收到速度变更后回传新值
class _SpeedHarness extends StatefulWidget {
  final int initialSpeed;
  final ValueChanged<int>? onSpeedChanged;
  final ValueChanged<int>? onSpeedChangeEnd;
  final VoidCallback? onBack;
  final VoidCallback? onStop;
  final VoidCallback? onOpenCatalog;
  final VoidCallback? onOpenPageAnimSettings;

  const _SpeedHarness({
    this.initialSpeed = 25,
    this.onSpeedChanged,
    this.onSpeedChangeEnd,
    this.onBack,
    this.onStop,
    this.onOpenCatalog,
    this.onOpenPageAnimSettings,
  });

  @override
  State<_SpeedHarness> createState() => _SpeedHarnessState();
}

class _SpeedHarnessState extends State<_SpeedHarness> {
  late int _speed = widget.initialSpeed.clamp(1, 120).toInt();

  @override
  void didUpdateWidget(covariant _SpeedHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSpeed != widget.initialSpeed) {
      _speed = widget.initialSpeed.clamp(1, 120).toInt();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ReaderMenuPanel(
      visible: true,
      onBack: () {},
      onAddBookmark: () {},
      onOpenCatalog: widget.onOpenCatalog ?? () {},
      onOpenSettings: () {},
      onOpenAdvancedConfig: () {},
      onOpenContentSearch: () {},
      onReadAloud: () {},
      onToggleAutoPage: () {},
      onOpenReplaceRules: () {},
      autoPageActive: true,
      autoReadPageOpen: true,
      autoPageSpeedSeconds: _speed,
      onAutoPageSpeedChanged: (value) {
        setState(() => _speed = value);
        widget.onSpeedChanged?.call(value);
      },
      onAutoPageSpeedChangeEnd: widget.onSpeedChangeEnd,
      onBackFromAutoReadPage: widget.onBack,
      onStopAutoPage: widget.onStop,
      onOpenPageAnimSettings: widget.onOpenPageAnimSettings,
    );
  }
}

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
                    _SpeedHarness(
                      initialSpeed: speed,
                      onSpeedChanged: onSpeedChanged,
                      onSpeedChangeEnd: onSpeedChangeEnd,
                      onBack: onBack,
                      onStop: onStop,
                      onOpenCatalog: onOpenCatalog,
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

  Finder inCard(Finder finder) => find.descendant(
    of: find.byKey(const ValueKey('reader-auto-read-card')),
    matching: finder,
  );

  testWidgets('卡片默认折叠：显示标题/当前值/减小/数值/增大，滑条不可见', (tester) async {
    await pumpAutoReadPage(tester, speed: 10);

    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-auto-read-card')), findsOneWidget);
    expect(inCard(find.text('自动翻页速度')), findsOneWidget);
    expect(inCard(find.text('10s')), findsOneWidget);
    expect(inCard(find.text('10')), findsOneWidget);
    expect(find.byTooltip('减小'), findsOneWidget);
    expect(find.byTooltip('增大'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-auto-read-decrease')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-auto-read-value')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-auto-read-increase')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '默认折叠状态下滑条不可见',
    );
  });

  testWidgets('点击增大/减小各一次：速度增减 1 秒并立即生效并保存', (tester) async {
    final changes = <int>[];
    final ends = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 10,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-increase')));
    await tester.pump();
    expect(changes, [11]);
    expect(ends, [11], reason: '步进按钮点击后立即保存（与松手等价）');
    expect(inCard(find.text('11')), findsOneWidget);
    expect(inCard(find.text('11s')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-decrease')));
    await tester.pump();
    expect(changes, [11, 10]);
    expect(ends, [11, 10]);
    expect(inCard(find.text('10')), findsOneWidget);
    expect(inCard(find.text('10s')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '点击步进按钮不应展开卡片',
    );
  });

  testWidgets('步进到达 1 和 120 边界：按钮仍可点击但数值不变、不触发回调', (tester) async {
    final changes = <int>[];
    final ends = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 1,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-decrease')));
    await tester.pump();
    expect(changes, isEmpty, reason: '1 秒时点击减小数值不变、不回调');
    expect(ends, isEmpty);
    expect(inCard(find.text('1')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-increase')));
    await tester.pump();
    expect(changes, [2]);
    expect(ends, [2]);

    changes.clear();
    ends.clear();
    await pumpAutoReadPage(
      tester,
      speed: 120,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-increase')));
    await tester.pump();
    expect(changes, isEmpty, reason: '120 秒时点击增大数值不变、不回调');
    expect(ends, isEmpty);
    expect(inCard(find.text('120')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-decrease')));
    await tester.pump();
    expect(changes, [119]);
    expect(ends, [119]);
  });

  testWidgets('默认折叠；点击标题区域展开/收起滑条', (tester) async {
    await pumpAutoReadPage(tester, speed: 25);

    expect(find.byKey(const ValueKey('reader-auto-read-slider')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsOneWidget,
    );
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(slider.min, 1);
    expect(slider.max, 120);
    expect(slider.divisions, 119);
    expect(slider.value, 25);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '再次点击标题区域收起滑条',
    );
  });

  testWidgets('展开后拖动滑条：速度改变并在松手后保存', (tester) async {
    final changes = <int>[];
    final ends = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 25,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(changes, isNotEmpty, reason: '拖动过程中应持续回调新值');
    expect(changes.every((v) => v >= 1 && v <= 120), isTrue);
    expect(changes.last, isNot(25));
    expect(ends, hasLength(1), reason: '松手触发一次保存回调');
    expect(ends.last, changes.last);
    expect(inCard(find.text('${ends.last}')), findsOneWidget);
    expect(inCard(find.text('${ends.last}s')), findsOneWidget);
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
    // 展开卡片后内容更高，仍不溢出且可滚动
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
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
