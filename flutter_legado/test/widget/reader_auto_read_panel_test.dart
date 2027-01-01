// 阅读菜单内「自动翻页速度」页（对齐参考版 AutoReadContent / TinySliderSettingItem）
// widget 测试
//
// 覆盖：卡片默认折叠布局（标题/当前值/减小/数值/增大）、步进增减与 1/120
// 边界、整卡点击展开/收起（步进按钮除外）、步进/返回 48dp 触控范围、
// 动作图标 24dp、展开后拖动滑条（松手保存）、参考版位置对照、目录/停止/
// 设置回调、横屏小高度大字体不溢出可滚动。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_panel.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_slider.dart';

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
    ThemeData? theme,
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
          theme: theme,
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
    final slider = tester.widget<ReaderMenuSlider>(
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

  testWidgets('整卡可点击展开/收起：标题外区域与数值框均可，步进按钮不触发折叠', (tester) async {
    await pumpAutoReadPage(tester, speed: 25);
    expect(find.byKey(const ValueKey('reader-auto-read-slider')), findsNothing);

    // 点击标题文字右侧、步进按钮左侧的空白处（真正位于步进按钮方形触控
    // 范围之外）应展开
    final cardRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    final titleTextRect = tester.getRect(inCard(find.text('自动翻页速度')));
    final decreaseRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-decrease')),
    );
    final blankX = (titleTextRect.right + decreaseRect.left) / 2;
    expect(blankX, lessThan(decreaseRect.left));
    await tester.tapAt(Offset(blankX, cardRect.center.dy));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsOneWidget,
      reason: '整卡点击（不含步进按钮）应展开滑条',
    );

    // 点击数值框区域收起（非步进按钮）
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-value')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '整卡点击数值框区域也应切换展开状态',
    );

    // 点击步进按钮不触发卡片折叠/展开
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-increase')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '步进按钮点击不应展开卡片',
    );
    expect(inCard(find.text('26')), findsOneWidget);
  });

  testWidgets('点击滑条本身不会折叠卡片', (tester) async {
    await pumpAutoReadPage(tester, speed: 25);
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsOneWidget,
    );

    final sliderRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    await tester.tapAt(sliderRect.centerRight - const Offset(12, 0));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsOneWidget,
      reason: '滑条交互不应冒泡为整卡点击折叠',
    );
  });

  testWidgets('步进按钮与返回按钮触控范围 48dp，视觉按钮 32dp；图标 24dp', (tester) async {
    var back = 0;
    final changes = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 25,
      onBack: () => back++,
      onSpeedChanged: changes.add,
    );

    final backBox = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-back')),
    );
    expect(backBox.size, const Size(48, 48));
    final backVisual = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-back-visual')),
    );
    expect(backVisual.size, const Size(32, 32));
    // 点击 48dp 容器边缘（视觉圆外）也能返回
    await tester.tapAt(backBox.centerLeft + const Offset(2, 0));
    await tester.pump();
    expect(back, 1, reason: '返回按钮 48dp 触控容器边缘可点击');

    for (final id in ['decrease', 'increase']) {
      final rect = tester.getRect(find.byKey(ValueKey('reader-auto-read-$id')));
      expect(rect.size, const Size(48, 48), reason: '$id 触控范围 48dp');
    }
    final decreaseRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-decrease')),
    );
    // 视觉圆 32dp 居中于 48dp 触控盒中，圆心左右各 8dp 为外扩触控区
    await tester.tapAt(decreaseRect.centerLeft + const Offset(2, 0));
    await tester.pump();
    expect(changes, [24], reason: '步进按钮 48dp 触控容器边缘可点击');

    for (final id in ['catalog', 'stop', 'settings']) {
      final button = find.byKey(ValueKey('reader-auto-read-$id'));
      final icon = tester.widget<Icon>(
        find.descendant(of: button, matching: find.byType(Icon)),
      );
      expect(icon.size, 24, reason: '$id 图标 24dp');
    }
  });

  testWidgets('返回按钮与步进按钮方形触控区的四角仍可点击', (tester) async {
    var back = 0;
    final changes = <int>[];
    final ends = <int>[];
    await pumpAutoReadPage(
      tester,
      speed: 25,
      onBack: () => back++,
      onSpeedChanged: changes.add,
      onSpeedChangeEnd: ends.add,
    );

    List<Offset> corners(Rect rect) => [
      rect.topLeft + const Offset(2, 2),
      rect.topRight + const Offset(-2, 2),
      rect.bottomLeft + const Offset(2, -2),
      rect.bottomRight + const Offset(-2, -2),
    ];

    final backRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-back')),
    );
    for (final point in corners(backRect)) {
      await tester.tapAt(point);
      await tester.pump();
    }
    expect(back, 4, reason: '返回按钮 48dp 方形四角均可点击');

    final decreaseRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-decrease')),
    );
    for (final point in corners(decreaseRect)) {
      await tester.tapAt(point);
      await tester.pump();
    }
    expect(changes, [24, 23, 22, 21], reason: '减小按钮方形四角均可点击');
    expect(ends, [24, 23, 22, 21]);

    changes.clear();
    ends.clear();
    final increaseRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-increase')),
    );
    for (final point in corners(increaseRect)) {
      await tester.tapAt(point);
      await tester.pump();
    }
    expect(changes, [22, 23, 24, 25], reason: '增大按钮方形四角均可点击');
    expect(ends, [22, 23, 24, 25]);
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '步进按钮四角点击不应穿透到卡片展开',
    );
  });

  testWidgets('360×640 速度页位置与参考版一致（返回/标题/居中/卡片/按钮）', (tester) async {
    await pumpAutoReadPage(
      tester,
      speed: 10,
      surfaceSize: const Size(360, 640),
    );
    // 参考版 3.26.34 默认浮动面板：x=16..344，y=380..624（高 244dp）
    final panelRect = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panelRect.left, 16);
    expect(panelRect.right, 344);
    expect(panelRect.top, 380);
    expect(panelRect.bottom, 624);
    // 卡片 x=32..328 y=476..532
    final cardRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    expect(cardRect.left, 32);
    expect(cardRect.right, 328);
    expect(cardRect.top, 476);
    expect(cardRect.bottom, 532);
    // 返回触控容器 x=24..72，标题从 x=76 起
    final backRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-back')),
    );
    expect(backRect.left, 24);
    expect(backRect.right, 72);
    final titleRect = tester.getRect(find.text('自动翻页速度').first);
    expect(titleRect.left, 76);
    // 底部三按钮触控 48dp（y=544..592，图标中心 568 对齐参考版）
    // 水平中心对齐参考版 x=96 / 180 / 264（间距 84）
    for (final entry in const {
      'catalog': 96.0,
      'stop': 180.0,
      'settings': 264.0,
    }.entries) {
      final rect = tester.getRect(
        find.byKey(ValueKey('reader-auto-read-${entry.key}')),
      );
      expect(rect.top, 544, reason: '${entry.key} 顶部 544');
      expect(rect.bottom, 592, reason: '${entry.key} 触控 48dp 到 592');
      expect(rect.width, 48);
      expect(rect.center.dx, closeTo(entry.value, 0.01), reason: '${entry.key} 中心 x');
    }
  });

  testWidgets('360×640 展开后：卡片 416..532、滑条语义 292×44 覆盖整轨道', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAutoReadPage(
      tester,
      speed: 10,
      surfaceSize: const Size(360, 640),
    );
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();

    final cardRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    expect(cardRect.top, 416);
    expect(cardRect.bottom, 532);
    final sliderRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(sliderRect.left, 34);
    expect(sliderRect.right, 326);
    expect(sliderRect.top, 472);
    expect(sliderRect.bottom, 520);

    final slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(slider.min, 1);
    expect(slider.max, 120);
    expect(slider.divisions, 119);
    expect(slider.value, 10);
    expect(slider.semanticLabel, '自动翻页速度');
    expect(slider.semanticValue, '10s');

    final sliderSemantics = tester.getSemantics(
      find.descendant(
        of: find.byKey(const ValueKey('reader-auto-read-slider')),
        matching: find.bySemanticsLabel(RegExp('自动翻页速度')),
      ),
    );
    expect(sliderSemantics.rect.size, const Size(292, 44));
    semantics.dispose();
  });

  testWidgets('数值框底色统一为卡片色叠加 5% onSurface（深色略亮/浅色略暗）', (tester) async {
    SharedPreferences.setMockInitialValues({'readBarStyle': 0});
    Color valueBoxColor() {
      final valueBox = tester.widget<Container>(
        find.byKey(const ValueKey('reader-auto-read-value')),
      );
      return (valueBox.decoration! as BoxDecoration).color!;
    }

    // 深色：def 调色板 sCH #595959 不再参与，结果为略亮的相邻色
    const darkLow = Color(0xFF1D2024);
    const darkOnSurface = Color(0xFFEDE6E4);
    final darkScheme =
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF795548),
          brightness: Brightness.dark,
        ).copyWith(
          surfaceContainerLow: darkLow,
          surfaceContainerHigh: const Color(0xFF595959),
          onSurface: darkOnSurface,
        );
    await pumpAutoReadPage(
      tester,
      speed: 10,
      theme: ThemeData(colorScheme: darkScheme, useMaterial3: true),
    );
    final darkCard = tester.widget<Material>(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    expect(darkCard.color, darkLow);
    final darkExpected = Color.alphaBlend(
      darkOnSurface.withValues(alpha: 0.05),
      darkLow,
    );
    expect(valueBoxColor(), darkExpected);
    expect(valueBoxColor(), isNot(const Color(0xFF595959)));
    expect(
      valueBoxColor().computeLuminance(),
      greaterThan(darkLow.computeLuminance()),
      reason: '深色主题下数值框比卡片略亮',
    );

    // 浅色：同样叠加 5% onSurface，结果比卡片略暗
    const lightLow = Color(0xFFF0F0F0);
    const lightOnSurface = Color(0xFF1D1D1D);
    final lightScheme =
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF795548),
          brightness: Brightness.light,
        ).copyWith(
          surfaceContainerLow: lightLow,
          surfaceContainerHigh: const Color(0xFFE8E8E8),
          onSurface: lightOnSurface,
        );
    await pumpAutoReadPage(
      tester,
      speed: 10,
      theme: ThemeData(colorScheme: lightScheme, useMaterial3: true),
    );
    // 切换 MaterialApp 主题有 200ms 动画，等待完成后再读颜色
    await tester.pumpAndSettle();
    final lightCard = tester.widget<Material>(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    expect(lightCard.color, lightLow);
    final lightExpected = Color.alphaBlend(
      lightOnSurface.withValues(alpha: 0.05),
      lightLow,
    );
    expect(valueBoxColor(), lightExpected);
    expect(
      valueBoxColor().computeLuminance(),
      lessThan(lightLow.computeLuminance()),
      reason: '浅色主题下数值框比卡片略暗',
    );
  });
}
