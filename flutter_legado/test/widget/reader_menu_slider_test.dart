// 阅读菜单共用滑条 ReaderMenuSlider 测试
//
// 覆盖：
// 1. 点击/拖动改变值触发 onChanged；拖动松手触发一次 onChangeEnd；
// 2. 离散 divisions 绘制刻度（N 个 divisions → N+1 个刻度），连续值不绘制；
// 3. 语义节点覆盖整个轨道区域（宽 = 组件宽，高 44dp），slider 标记 +
//    label/value 与参考版 AppSlider 读法一致；
// 4. 禁用态（enabled=false 或 onChanged=null）不响应交互；
// 5. 按压态滑块宽度由 4dp 变 2dp（观察 painter interacting）；
// 6. 取色：不可用态一律走禁用分支，传入的菜单配色不生效；
// 7. 多指操作：发起拖动的手指先抬起不结束拖动，最后一根手指离开才提交；
//    交互中出现指针取消时按取消结束；非拖动状态忽略数值变化。
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/widgets/reader/reader_menu_slider.dart';

const int _activeTrackArgb = 0xFF0000FF;
const int _inactiveTrackArgb = 0xFF00AA00;
const int _activeTickArgb = 0xFFFF0000;
const int _inactiveTickArgb = 0xFFFF00FF;
const int _thumbArgb = 0xFF000000;

class _RecordingCanvas implements ui.Canvas {
  final List<({Offset center, double radius, int color})> circles = [];
  final List<({RRect rrect, int color})> rrects = [];

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    // Paint.color 经引擎浮点转换后与 Color 常量逐位比较可能不相等，
    // 统一按 ARGB 整数比较。
    circles.add((center: c, radius: radius, color: paint.color.toARGB32()));
  }

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add((rrect: rrect, color: paint.color.toARGB32()));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

ReaderMenuSliderPainter _painter({
  required double value,
  int? divisions,
  double min = 0,
  double max = 100,
}) {
  return ReaderMenuSliderPainter(
    value: value,
    min: min,
    max: max,
    divisions: divisions,
    enabled: true,
    interacting: false,
    trackInset: 2,
    activeTrackColor: const Color(_activeTrackArgb),
    inactiveTrackColor: const Color(_inactiveTrackArgb),
    activeTickColor: const Color(_activeTickArgb),
    inactiveTickColor: const Color(_inactiveTickArgb),
    thumbColor: const Color(_thumbArgb),
  );
}

class _SliderHarness extends StatefulWidget {
  final double initialValue;
  final double min;
  final double max;
  final int? divisions;
  final bool enabled;
  final bool passNullCallback;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final VoidCallback? onChangeCancel;

  const _SliderHarness({
    this.initialValue = 50,
    this.min = 0,
    this.max = 100,
    this.divisions,
    this.enabled = true,
    this.passNullCallback = false,
    this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.onChangeCancel,
  });

  @override
  State<_SliderHarness> createState() => _SliderHarnessState();
}

class _SliderHarnessState extends State<_SliderHarness> {
  late double _value = widget.initialValue;

  @override
  void didUpdateWidget(covariant _SliderHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue) {
      _value = widget.initialValue;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SizedBox(
          width: 300,
          child: ReaderMenuSlider(
            key: const ValueKey('test-slider'),
            value: _value,
            min: widget.min,
            max: widget.max,
            divisions: widget.divisions,
            enabled: widget.enabled,
            semanticLabel: '测试滑条',
            semanticValue: '${_value.round()}',
            onChanged: widget.passNullCallback
                ? null
                : (v) {
                    setState(() => _value = v);
                    widget.onChanged?.call(v);
                  },
            onChangeStart: widget.onChangeStart,
            onChangeEnd: widget.onChangeEnd,
            onChangeCancel: widget.onChangeCancel,
          ),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('点击与拖动改变值并触发回调；拖动松手触发一次 onChangeEnd', (tester) async {
    final changes = <double>[];
    final ends = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          initialValue: 50,
          onChanged: changes.add,
          onChangeEnd: ends.add,
        ),
      ),
    );
    await tester.pump();
    final sliderFinder = find.byKey(const ValueKey('test-slider'));
    final rect = tester.getRect(sliderFinder);
    expect(rect.width, 300);
    expect(rect.height, 48);

    // 点击轨道右端 → 值变为最大附近
    await tester.tapAt(rect.centerRight - const Offset(2, 0));
    await tester.pump();
    expect(changes, isNotEmpty);
    expect(changes.last, closeTo(100, 1.0));
    expect(ends, hasLength(1));
    expect(ends.last, changes.last);

    // 拖动：过程中持续回调、松手只触发一次 onChangeEnd
    changes.clear();
    ends.clear();
    await tester.drag(sliderFinder, const Offset(-120, 0));
    await tester.pump();
    expect(changes, isNotEmpty, reason: '拖动过程中应持续触发 onChanged');
    expect(changes.every((v) => v >= 0 && v <= 100), isTrue);
    expect(changes.last, lessThan(100));
    expect(ends, hasLength(1), reason: '松手触发一次 onChangeEnd');
    expect(ends.last, changes.last);
  });

  testWidgets('离散 divisions 绘制 N+1 个刻度；连续值无刻度', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: _SliderHarness(initialValue: 50, divisions: 4)),
    );
    await tester.pump();
    final discretePaint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const ValueKey('test-slider')),
        matching: find.byKey(const ValueKey('reader-menu-slider-paint')),
      ),
    );
    final discretePainter = discretePaint.painter as ReaderMenuSliderPainter;
    expect(discretePainter.isDiscrete, isTrue);
    expect(discretePainter.tickFractions, [0.0, 0.25, 0.5, 0.75, 1.0]);

    await tester.pumpWidget(
      const MaterialApp(home: _SliderHarness(initialValue: 50)),
    );
    await tester.pump();
    final continuousPaint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const ValueKey('test-slider')),
        matching: find.byKey(const ValueKey('reader-menu-slider-paint')),
      ),
    );
    final continuousPainter =
        continuousPaint.painter as ReaderMenuSliderPainter;
    expect(continuousPainter.isDiscrete, isFalse);
    expect(continuousPainter.tickFractions, isEmpty);
  });

  testWidgets('语义节点覆盖整个轨道（宽 300 × 高 44），label/value 与状态正确', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(
        home: _SliderHarness(
          initialValue: 25,
          min: 1,
          max: 120,
          divisions: 119,
        ),
      ),
    );
    await tester.pump();

    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('测试滑条')));
    final rect = node.rect;
    expect(rect.width, 300, reason: '语义节点覆盖整个轨道宽度');
    expect(rect.height, 44, reason: '参考版语义高度 44dp');
    final data = node.getSemanticsData();
    expect(data.flagsCollection.isSlider, isTrue);
    expect(data.label, contains('测试滑条'));
    expect(data.value, '25');
    semantics.dispose();
  });

  testWidgets('禁用态：enabled=false 或 onChanged=null 均不响应交互', (tester) async {
    final changes = <double>[];
    final ends = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          enabled: false,
          onChanged: changes.add,
          onChangeEnd: ends.add,
        ),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));
    await tester.tapAt(rect.centerRight - const Offset(2, 0));
    await tester.drag(
      find.byKey(const ValueKey('test-slider')),
      const Offset(-80, 0),
    );
    await tester.pump();
    expect(changes, isEmpty);
    expect(ends, isEmpty);

    await tester.pumpWidget(
      const MaterialApp(
        home: _SliderHarness(initialValue: 50, passNullCallback: true),
      ),
    );
    await tester.pump();
    await tester.drag(
      find.byKey(const ValueKey('test-slider')),
      const Offset(80, 0),
    );
    await tester.pump();
    final slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('test-slider')),
    );
    expect(slider.onChanged, isNull);
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const ValueKey('test-slider')),
        matching: find.byKey(const ValueKey('reader-menu-slider-paint')),
      ),
    );
    expect((paint.painter as ReaderMenuSliderPainter).enabled, isFalse);
  });

  testWidgets('按压/拖动时滑块视觉宽度变为 2dp', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: _SliderHarness(initialValue: 50)),
    );
    await tester.pump();
    ReaderMenuSliderPainter painter() {
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byKey(const ValueKey('test-slider')),
          matching: find.byKey(const ValueKey('reader-menu-slider-paint')),
        ),
      );
      return paint.painter as ReaderMenuSliderPainter;
    }

    expect(painter().interacting, isFalse);
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));
    final gesture = await tester.startGesture(rect.center);
    await tester.pump();
    expect(painter().interacting, isTrue, reason: '指针按下进入按压态');
    await gesture.up();
    await tester.pump();
    expect(painter().interacting, isFalse, reason: '松手恢复非按压态');
  });

  testWidgets('点击当前值不改变数值时不触发 onChanged/onChangeEnd', (tester) async {
    final changes = <double>[];
    final ends = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          initialValue: 1,
          min: 1,
          max: 120,
          divisions: 119,
          onChanged: changes.add,
          onChangeEnd: ends.add,
        ),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));
    // 点击最左端：离散值仍为 1（与当前值相同）
    await tester.tapAt(rect.centerLeft + const Offset(2, 0));
    await tester.pump();
    expect(changes, isEmpty);
    expect(ends, isEmpty, reason: '数值未变化不应触发松手保存');
  });

  testWidgets('绘制：第 0 个刻度按普通刻度着色，右端圆点随未选轨道存在绘制', (tester) async {
    // divisions=4，轨道宽 300（left=2，刻度范围 8..292）：value=50 时
    // 激活轨道 0..142，未激活轨道 158..300。
    final canvas = _RecordingCanvas();
    _painter(value: 50, divisions: 4).paint(canvas, const Size(304, 44));

    Offset? circleAt(double x) {
      for (final c in canvas.circles) {
        if ((c.center.dx - x).abs() < 0.01) return c.center;
      }
      return null;
    }

    int? circleColorAt(double x) {
      for (final c in canvas.circles) {
        if ((c.center.dx - x).abs() < 0.01) return c.color;
      }
      return null;
    }

    // 第 0 个刻度 x=2+8=10：位于已选轨道上，取 activeTickColor
    expect(circleAt(10), isNotNull, reason: '第 0 个刻度应正常绘制');
    expect(
      circleColorAt(10),
      _activeTickArgb,
      reason: '第 0 个刻度应取 activeTickColor（secondaryContainer）',
    );
    expect(circleColorAt(10), isNot(_activeTrackArgb));
    // 中间刻度 x=2+79=81 已选轨道；x=2+150=152 落在滑块间隙跳过；
    // x=2+221=223 未选轨道取 inactiveTickColor
    expect(circleColorAt(81), _activeTickArgb);
    expect(circleAt(152), isNull, reason: '滑块间隙内的刻度跳过');
    expect(circleColorAt(223), _inactiveTickArgb);
    // 右端圆点 x=2+292=294：存在未选轨道时绘制，取已选轨道色
    expect(circleAt(294), isNotNull);
    expect(circleColorAt(294), _activeTrackArgb);
    // 轨道段：存在激活轨道与未激活轨道
    expect(canvas.rrects.any((r) => r.color == _activeTrackArgb), isTrue);
    expect(canvas.rrects.any((r) => r.color == _inactiveTrackArgb), isTrue);

    // 最大值时无未激活轨道：右端圆点不绘制
    final maxCanvas = _RecordingCanvas();
    _painter(value: 100, divisions: 4).paint(maxCanvas, const Size(304, 44));
    expect(
      maxCanvas.circles.any((c) => (c.center.dx - 294).abs() < 0.01),
      isFalse,
      reason: '未选轨道不存在时不绘制右端圆点',
    );
    expect(maxCanvas.rrects.any((r) => r.color == _inactiveTrackArgb), isFalse);
  });

  testWidgets('绘制：接近最大值时未选轨道与右端圆点仍保留（不多减间隙）', (tester) async {
    // 速度滑条同款参数：min=1 max=120 divisions=119，轨道宽 300。
    // value=116：sliderValueEnd≈282.45 < 300-8-8=284 → 仍有未选轨道与右端圆点
    final nearMaxCanvas = _RecordingCanvas();
    _painter(
      value: 116,
      min: 1,
      max: 120,
      divisions: 119,
    ).paint(nearMaxCanvas, const Size(304, 44));
    expect(
      nearMaxCanvas.rrects.any((r) => r.color == _inactiveTrackArgb),
      isTrue,
      reason: '116s 仍存在未激活轨道段',
    );
    final rightDot = nearMaxCanvas.circles.where(
      (c) => (c.center.dx - 294).abs() < 0.01,
    );
    expect(rightDot, hasLength(1), reason: '116s 仍绘制右端圆点');
    expect(rightDot.single.color, _activeTrackArgb);

    // value=117：sliderValueEnd≈284.84 ≥ 284 → 未选轨道不存在，右端圆点隐藏
    final beyondCanvas = _RecordingCanvas();
    _painter(
      value: 117,
      min: 1,
      max: 120,
      divisions: 119,
    ).paint(beyondCanvas, const Size(304, 44));
    expect(
      beyondCanvas.rrects.any((r) => r.color == _inactiveTrackArgb),
      isFalse,
    );
    expect(
      beyondCanvas.circles.any((c) => (c.center.dx - 294).abs() < 0.01),
      isFalse,
    );
  });

  testWidgets('绘制：数值较小时左端刻度按普通刻度显示（非替换圆点）', (tester) async {
    // value=5（min=1 max=120 divisions=119）：sliderValueEnd≈17.55，
    // 左端刻度 x=10 不在滑块间隙内，应绘制为 activeTickColor
    final canvas = _RecordingCanvas();
    _painter(
      value: 5,
      min: 1,
      max: 120,
      divisions: 119,
    ).paint(canvas, const Size(304, 44));
    final leftTick = canvas.circles.where(
      (c) => (c.center.dx - 10).abs() < 0.01,
    );
    expect(leftTick, hasLength(1), reason: '数值较小时左端刻度仍显示');
    expect(leftTick.single.color, _activeTickArgb);
  });

  testWidgets('绘制：连续值无刻度，但存在未选轨道时绘制右端圆点', (tester) async {
    final midCanvas = _RecordingCanvas();
    _painter(value: 50).paint(midCanvas, const Size(304, 44));
    expect(midCanvas.circles, hasLength(1), reason: '连续值仅绘制右端圆点');
    expect(midCanvas.circles.single.center.dx, closeTo(294, 0.01));
    expect(midCanvas.circles.single.color, _activeTrackArgb);

    final maxCanvas = _RecordingCanvas();
    _painter(value: 100).paint(maxCanvas, const Size(304, 44));
    expect(maxCanvas.circles, isEmpty, reason: '连续值最大值时无未选轨道，不绘制右端圆点');
  });

  testWidgets('颜色：已选轨道/滑块用主题 primary，未选轨道用 secondaryContainer', (
    tester,
  ) async {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: ReaderMenuSlider(
                value: 40,
                min: 0,
                max: 100,
                semanticLabel: '进度',
                onChanged: (_) {},
                onChangeEnd: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.byKey(const ValueKey('reader-menu-slider-paint')),
    );
    final painter = paint.painter! as ReaderMenuSliderPainter;
    expect(painter.enabled, isTrue);
    expect(painter.activeTrackColor, scheme.primary);
    expect(painter.thumbColor, scheme.primary);
    expect(painter.inactiveTrackColor, scheme.secondaryContainer);
  });

  testWidgets('未传 onChangeCancel：指针取消后仍按拖动结束提交最后值（保持旧行为）', (
    tester,
  ) async {
    final ends = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: _SliderHarness(
                initialValue: 50,
                onChanged: (_) {},
                onChangeEnd: ends.add,
              ),
            ),
          ),
        ),
      ),
    );
    final rect = tester.getRect(
      find.byKey(const ValueKey('test-slider')),
    );
    final gesture = await tester.startGesture(rect.center);
    await tester.pump();
    await gesture.moveTo(Offset(rect.center.dx + 60, rect.center.dy));
    await tester.pump();
    expect(ends, isEmpty);
    await gesture.cancel();
    await tester.pump();
    expect(
      ends,
      hasLength(1),
      reason: '未提供 onChangeCancel 时指针取消等同于拖动结束',
    );
  });

  test('取色：enabled=false 一律走禁用分支，传入的菜单配色不生效', () {
    const provided = Color(0xFF00AA00);
    const enabledColor = Color(0xFF111111);
    const disabledColor = Color(0x61FFFFFF);

    // 不可用 + 传入菜单配色：禁用分支不被绕过（自动亮度开启的亮度条 /
    // 单章书籍的进度条不能画成可操作的样子）
    expect(
      resolveReaderMenuSliderColor(
        enabled: false,
        provided: provided,
        enabledColor: enabledColor,
        disabledColor: disabledColor,
      ),
      disabledColor,
    );
    // 不可用 + 未传配色
    expect(
      resolveReaderMenuSliderColor(
        enabled: false,
        provided: null,
        enabledColor: enabledColor,
        disabledColor: disabledColor,
      ),
      disabledColor,
    );
    // 可用 + 传入菜单配色
    expect(
      resolveReaderMenuSliderColor(
        enabled: true,
        provided: provided,
        enabledColor: enabledColor,
        disabledColor: disabledColor,
      ),
      provided,
    );
    // 可用 + 未传配色 → 主题色
    expect(
      resolveReaderMenuSliderColor(
        enabled: true,
        provided: null,
        enabledColor: enabledColor,
        disabledColor: disabledColor,
      ),
      enabledColor,
    );
  });

  testWidgets('禁用态的滑条传入菜单配色：绘制仍取禁用色（非强调色）', (tester) async {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4));
    const accent = Color(0xFF00AA00);
    Future<ReaderMenuSliderPainter> pump({required bool enabled}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: ReaderMenuSlider(
                  value: 40,
                  min: 0,
                  max: 100,
                  enabled: enabled,
                  semanticLabel: '进度',
                  activeTrackColor: accent.withValues(alpha: 0.25),
                  inactiveTrackColor: accent.withValues(alpha: 0.12),
                  activeTickColor: Colors.transparent,
                  inactiveTickColor: accent.withValues(alpha: 0.35),
                  thumbColor: accent,
                  onChanged: enabled ? (_) {} : null,
                ),
              ),
            ),
          ),
        ),
      );
      final paint = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('reader-menu-slider-paint')),
      );
      return paint.painter! as ReaderMenuSliderPainter;
    }

    final enabledPainter = await pump(enabled: true);
    expect(enabledPainter.enabled, isTrue);
    expect(enabledPainter.thumbColor, accent);
    expect(
      enabledPainter.activeTrackColor,
      accent.withValues(alpha: 0.25),
      reason: '可用态使用菜单配色',
    );

    final disabledPainter = await pump(enabled: false);
    expect(disabledPainter.enabled, isFalse);
    expect(
      disabledPainter.thumbColor,
      Color.alphaBlend(scheme.onSurface.withValues(alpha: 0.38), scheme.surface),
      reason: '不可用态滑块取禁用色，而不是菜单强调色',
    );
    expect(
      disabledPainter.activeTrackColor,
      scheme.onSurface.withValues(alpha: 0.38),
      reason: '不可用态已选轨道取禁用色',
    );
    expect(
      disabledPainter.inactiveTrackColor,
      scheme.onSurface.withValues(alpha: 0.12),
      reason: '不可用态未选轨道取禁用色',
    );
    expect(
      disabledPainter.inactiveTickColor,
      scheme.onSurface.withValues(alpha: 0.38),
    );
  });

  testWidgets('多指：发起拖动的手指先抬起，另一根仍按着不结束拖动，最后一根抬起才提交', (
    tester,
  ) async {
    final changes = <double>[];
    final ends = <double>[];
    final starts = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          initialValue: 50,
          onChanged: changes.add,
          onChangeStart: starts.add,
          onChangeEnd: ends.add,
        ),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));

    // 第一根手指发起拖动
    final first = await tester.startGesture(
      Offset(rect.left + 40, rect.center.dy),
    );
    await tester.pump();
    await first.moveTo(Offset(rect.left + 120, rect.center.dy));
    await tester.pump();
    expect(changes, isNotEmpty);
    expect(ends, isEmpty);
    expect(starts, hasLength(1), reason: '拖动只开始一次');

    // 第二根手指按下（未移动，不改变数值）
    final second = await tester.startGesture(
      Offset(rect.left + 200, rect.center.dy),
    );
    await tester.pump();

    // 发起拖动的手指先抬起：另一根还按着，本次拖动不结束
    await first.up();
    await tester.pump();
    expect(
      ends,
      isEmpty,
      reason: '发起拖动的手指抬起时仍有手指按着，不得提交/结束拖动',
    );

    // 最后一根手指抬起：恰好提交一次
    await second.up();
    await tester.pump();
    expect(ends, hasLength(1), reason: '所有手指离开后才结束拖动并提交一次');
    expect(ends.single, changes.last);
    expect(
      starts,
      hasLength(1),
      reason: '另一根手指接续拖动不重复触发 onChangeStart',
    );
  });

  testWidgets('多指：本次交互中出现指针取消，最后一根手指抬起按取消结束（不提交）', (
    tester,
  ) async {
    final changes = <double>[];
    final ends = <double>[];
    var cancels = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          initialValue: 50,
          onChanged: changes.add,
          onChangeEnd: ends.add,
          onChangeCancel: () => cancels++,
        ),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));

    final first = await tester.startGesture(
      Offset(rect.left + 40, rect.center.dy),
    );
    await tester.pump();
    await first.moveTo(Offset(rect.left + 120, rect.center.dy));
    await tester.pump();
    final second = await tester.startGesture(
      Offset(rect.left + 200, rect.center.dy),
    );
    await tester.pump();

    // 第一根手指被系统取消，第二根仍按着：本次交互已有取消
    await first.cancel();
    await tester.pump();
    expect(cancels, 0, reason: '还有手指按着时不提前结束');

    await second.up();
    await tester.pump();
    expect(ends, isEmpty, reason: '已被取消的交互不得提交数值');
    expect(cancels, 1, reason: '最后一根手指离开时按取消结束');
  });

  testWidgets('拖动已取消后再移动同一手势：不产生新的数值变化与提交', (tester) async {
    final changes = <double>[];
    final ends = <double>[];
    var cancels = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: _SliderHarness(
          initialValue: 50,
          onChanged: changes.add,
          onChangeEnd: ends.add,
          onChangeCancel: () => cancels++,
        ),
      ),
    );
    await tester.pump();
    final rect = tester.getRect(find.byKey(const ValueKey('test-slider')));
    final gesture = await tester.startGesture(
      Offset(rect.left + 40, rect.center.dy),
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + 120, rect.center.dy));
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    expect(cancels, 1);
    final changesAfterCancel = changes.length;

    // 手势结束后的移动（悬停）不应再改变数值
    await gesture.moveTo(Offset(rect.left + 240, rect.center.dy));
    await tester.pump();
    expect(changes.length, changesAfterCancel, reason: '非拖动状态忽略数值变化');
    expect(ends, isEmpty);
  });
}
