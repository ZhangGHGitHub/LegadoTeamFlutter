// 阅读菜单共用滑条（对齐参考版 AppSlider 默认 Material 引擎样式的
// androidx.compose.material3.Slider 1.5 Expressive 外观）
//
// 参考依据（legado-with-MD3）：
// - ui/widget/components/AppSlider.kt：默认 composeEngine=material 时使用
//   Material3 Slider；semantics 追加 contentDescription / stateDescription；
// - androidx.compose.material3 Slider.kt / SliderTokens.kt（1.5.0-beta01）：
//   轨道高 16dp、滑块高 44dp/宽 4dp（按压或拖动时宽 2dp）、离散刻度 4dp 圆点、
//   滑块与轨道间 6dp 间隙（endGap = thumbWidth/2 + 6dp）、激活/未激活轨道
//   端点圆角 8dp / 靠近滑块侧圆角 2dp；
// - 颜色：activeTrack/thumb/未激活刻度 = primary；inactiveTrack/激活刻度 =
//   secondaryContainer；禁用态按 OnSurface 0.38 / 0.12 透明度。
//
// 本组件可作为阅读菜单内的滑条复用（自动翻页速度；后续进度条等），
// 参数与 Flutter Slider 接近：value / min / max / divisions / onChanged /
// onChangeEnd。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 解析滑条某一部位的颜色
///
/// [enabled] 为 false 时**一律**取禁用分支（Material3 禁用态：onSurface
/// 0.38 / 0.12 系），不使用调用方传入的可用色——菜单配色只为可用态服务，
/// 若在不可用态继续用强调色（「自动亮度开启」的亮度条、「单章书籍」的进度
/// 滑条），滑条看起来仍可操作，与语义 enabled=false 相矛盾。
Color resolveReaderMenuSliderColor({
  required bool enabled,
  required Color? provided,
  required Color enabledColor,
  required Color disabledColor,
}) {
  if (!enabled) return disabledColor;
  return provided ?? enabledColor;
}

/// 阅读菜单共用滑条
///
/// 视觉：Material3 1.5 Expressive 样式（点状刻度轨道 + 竖向窄滑块）；
/// 语义：整个轨道区域为单个 slider 语义节点（默认宽 = 组件宽、高 44dp）；
/// 交互：点击/拖动改变值，拖动结束（或点击松手）触发 [onChangeEnd]。
class ReaderMenuSlider extends StatefulWidget {
  /// 当前值（会被夹在 [min]..[max]）
  final double value;

  /// 最小值
  final double min;

  /// 最大值
  final double max;

  /// 离散刻度数（null 或 <=0 表示连续值）；N 个 divisions 表示
  /// N+1 个刻度（与 Flutter Slider / 参考版 steps=N-1 一致）
  final int? divisions;

  /// 值变化回调；为 null 时视为禁用
  final ValueChanged<double>? onChanged;

  /// 交互开始回调（拖动开始 / 点击松手前）；可空
  final ValueChanged<double>? onChangeStart;

  /// 交互结束回调（拖动松手 / 点击松手 / 语义增减）
  final ValueChanged<double>? onChangeEnd;

  /// 拖动被取消回调（手势被系统/父级打断）；不传则沿用 onChangeEnd 行为
  final VoidCallback? onChangeCancel;

  /// 是否启用（[onChanged] 为 null 时同样禁用）
  final bool enabled;

  /// 无障碍标签（contentDescription）
  final String? semanticLabel;

  /// 无障碍 stateDescription（如「10s」）；为空时使用数值文本
  final String? semanticValue;

  /// 轨道视觉区相对组件左右边缘的内缩
  ///
  /// 默认 2dp 对齐 Material3（组件总宽 = 轨道宽 + 4dp 滑块核心宽）；
  /// 速度页为了让语义节点覆盖参考版 324dp 宽度（视觉轨道仍为 300dp），
  /// 传 12dp = 2dp Material 轨道内缩 + 10dp 语义触摸扩展。
  final double trackInset;

  /// 可选颜色覆盖：不传时使用应用主题色（见 [build]）。
  /// 阅读菜单内的滑条传入菜单配色（强调色）以跟随菜单主题。
  final Color? activeTrackColor;
  final Color? inactiveTrackColor;
  final Color? activeTickColor;
  final Color? inactiveTickColor;
  final Color? thumbColor;

  const ReaderMenuSlider({
    super.key,
    required this.value,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.onChangeCancel,
    this.enabled = true,
    this.semanticLabel,
    this.semanticValue,
    this.trackInset = 2.0,
    this.activeTrackColor,
    this.inactiveTrackColor,
    this.activeTickColor,
    this.inactiveTickColor,
    this.thumbColor,
  });

  @override
  State<ReaderMenuSlider> createState() => _ReaderMenuSliderState();
}

class _ReaderMenuSliderState extends State<ReaderMenuSlider> {
  bool _pressed = false;
  bool _dragging = false;
  double? _activeValue;

  /// 当前按下的所有指针：多指操作时全部记录，只有全部离开才退出按压态
  /// 并结束本次拖动
  final Set<int> _activePointers = <int>{};

  /// 本次交互期间是否有手指被系统取消（PointerCancel）：只要有取消，
  /// 最后一根手指离开时按「取消」结束，不提交数值
  bool _interactionCancelled = false;

  bool get _interacting => _pressed || _dragging;

  bool get _enabled => widget.enabled && widget.onChanged != null;

  double get _clampedValue => _clamp(widget.value);

  double _clamp(double value) {
    final lo = math.min(widget.min, widget.max);
    final hi = math.max(widget.min, widget.max);
    return value.clamp(lo, hi).toDouble();
  }

  double _snap(double value) {
    final clamped = _clamp(value);
    final divisions = widget.divisions;
    if (divisions == null || divisions <= 0) return clamped;
    final span = widget.max - widget.min;
    if (span == 0) return clamped;
    final step = span / divisions;
    final index = ((clamped - widget.min) / step).round().clamp(0, divisions);
    return _clamp(widget.min + index * step);
  }

  /// 根据指针横坐标（相对 44dp 高轨道区域）计算目标值
  double _valueAt(double dx, double width) {
    final trackInset = widget.trackInset;
    final trackWidth = width - trackInset * 2;
    if (trackWidth <= 0) return _clampedValue;
    final local = (dx - trackInset).clamp(0.0, trackWidth).toDouble();
    final divisions = widget.divisions;
    final span = widget.max - widget.min;
    if (divisions != null && divisions > 0 && span != 0) {
      // 离散：刻度位于轨道两端各内缩 8dp 的区间内（见 painter）
      const corner = 8.0;
      final inner = trackWidth - corner * 2;
      final fraction = inner <= 0
          ? 0.0
          : ((local - corner) / inner).clamp(0.0, 1.0).toDouble();
      final index = (fraction * divisions).round().clamp(0, divisions);
      return _clamp(widget.min + span * index / divisions);
    }
    final fraction = (local / trackWidth).clamp(0.0, 1.0).toDouble();
    return _clamp(widget.min + span * fraction);
  }

  void _emitChanged(double next) {
    if (!_enabled) return;
    if (next == _activeValue) return;
    if (_activeValue == null && next == _clampedValue) return;
    _activeValue = next;
    widget.onChanged?.call(next);
  }

  void _emitEnd() {
    if (!_enabled) return;
    final value = _activeValue ?? _clampedValue;
    _activeValue = null;
    widget.onChangeEnd?.call(value);
  }

  void _handleTapUp(double dx, double width) {
    if (!_enabled) return;
    final next = _snap(_valueAt(dx, width));
    // 点击未改变数值：不触发回调（避免速度页做一次无意义的完整保存）
    if (next == _clampedValue) return;
    widget.onChangeStart?.call(_clampedValue);
    _activeValue = _clampedValue;
    _emitChanged(next);
    _emitEnd();
  }

  void _handleDragStart(Offset localPosition, double width) {
    if (!_enabled) return;
    // 已在拖动中（识别器从抬起的手指转到另一根手指）不重复开始
    if (_dragging) return;
    widget.onChangeStart?.call(_clampedValue);
    setState(() => _dragging = true);
    _activeValue = _clampedValue;
    _emitChanged(_snap(_valueAt(localPosition.dx, width)));
  }

  void _handleDragUpdate(Offset localPosition, double width) {
    if (!_enabled) return;
    // 未处于拖动状态（已结束或被复位）时忽略变化回调：多指切换后识别器
    // 仍会为另一根手指派发更新，不能把已结束的拖动重新写回数值
    if (!_dragging) return;
    _emitChanged(_snap(_valueAt(localPosition.dx, width)));
  }

  void _handleDragEnd() {
    if (!_enabled) return;
    // 未真正开始拖动（手势竞技场输给 tap 时也会回调 cancel）不触发结束保存
    if (!_dragging) return;
    setState(() => _dragging = false);
    _emitEnd();
  }

  void _handleDragCancel() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    if (widget.onChangeCancel != null) {
      _activeValue = null;
      widget.onChangeCancel!();
    } else {
      // 未提供 onChangeCancel 时沿用改动前行为：按拖动结束提交最后值
      _emitEnd();
    }
  }

  void _handleSemanticAdjust(int direction) {
    if (!_enabled) return;
    final current = _clampedValue;
    final divisions = widget.divisions;
    final span = widget.max - widget.min;
    final step = divisions != null && divisions > 0
        ? span / divisions
        : span / 20;
    final next = _snap(_clamp(current + direction * step));
    if (next != current) {
      widget.onChanged?.call(next);
      widget.onChangeEnd?.call(next);
    }
  }

  void _setPressed(bool value) {
    if (!_enabled || _pressed == value) return;
    setState(() => _pressed = value);
  }

  /// 所有按下的手指都已离开：结束本次交互（提交或取消）
  ///
  /// 交互结束只由原始指针事件驱动（GestureDetector 的 onHorizontalDragEnd
  /// 在 PointerCancel 时也会触发，无法区分），因此只在最后一根手指离开时
  /// 走一次结束逻辑：
  /// - 拖动过程中发起拖动的手指先抬起、另一根手指仍按着时不结束（拖动
  ///   识别器会把跟踪对象转给剩余手指），避免拖动状态与数值半途敲定；
  /// - 本次交互中出现过 PointerCancel 时按取消结束，不提交数值。
  void _finishInteraction() {
    _setPressed(false);
    final cancelled = _interactionCancelled;
    _interactionCancelled = false;
    if (cancelled) {
      _handleDragCancel();
      return;
    }
    _handleDragEnd();
  }

  String get _valueText {
    final explicit = widget.semanticValue;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final value = _clampedValue;
    final rounded = value.roundToDouble();
    return (value - rounded).abs() < 1e-6
        ? rounded.toInt().toString()
        : value.toStringAsFixed(1);
  }

  String _stepValueText(int direction) {
    final divisions = widget.divisions;
    final span = widget.max - widget.min;
    final step = divisions != null && divisions > 0
        ? span / divisions
        : span / 20;
    final next = _snap(_clamp(_clampedValue + direction * step));
    final rounded = next.roundToDouble();
    final text = (next - rounded).abs() < 1e-6
        ? rounded.toInt().toString()
        : next.toStringAsFixed(1);
    // 速度页 semanticValue 带单位（如 10s）时保持同样单位后缀
    final explicit = widget.semanticValue;
    if (explicit != null) {
      final match = RegExp(r'([^\d.-]*)$').firstMatch(explicit);
      final suffix = match?.group(1) ?? '';
      if (suffix.isNotEmpty) return '$text$suffix';
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = _enabled;
    // 配色解析统一带 enabled：不可用态一律走禁用分支（见
    // [resolveReaderMenuSliderColor]），传入的菜单配色只在可用态生效。
    final activeTrackColor = resolveReaderMenuSliderColor(
      enabled: enabled,
      provided: widget.activeTrackColor,
      enabledColor: scheme.primary,
      disabledColor: scheme.onSurface.withValues(alpha: 0.38),
    );
    final inactiveTrackColor = resolveReaderMenuSliderColor(
      enabled: enabled,
      provided: widget.inactiveTrackColor,
      enabledColor: scheme.secondaryContainer,
      disabledColor: scheme.onSurface.withValues(alpha: 0.12),
    );
    final activeTickColor = resolveReaderMenuSliderColor(
      enabled: enabled,
      provided: widget.activeTickColor,
      enabledColor: scheme.secondaryContainer,
      disabledColor: scheme.onSurface.withValues(alpha: 0.12),
    );
    final inactiveTickColor = resolveReaderMenuSliderColor(
      enabled: enabled,
      provided: widget.inactiveTickColor,
      enabledColor: scheme.primary,
      disabledColor: scheme.onSurface.withValues(alpha: 0.38),
    );
    final thumbColor = resolveReaderMenuSliderColor(
      enabled: enabled,
      provided: widget.thumbColor,
      enabledColor: scheme.primary,
      disabledColor: Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.38),
        scheme.surface,
      ),
    );

    return SizedBox(
      height: 48,
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return Semantics(
              container: true,
              slider: true,
              enabled: enabled,
              label: widget.semanticLabel,
              value: _valueText,
              increasedValue: enabled ? _stepValueText(1) : null,
              decreasedValue: enabled ? _stepValueText(-1) : null,
              onIncrease: enabled ? () => _handleSemanticAdjust(1) : null,
              onDecrease: enabled ? () => _handleSemanticAdjust(-1) : null,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  // 记录所有按下的手指：拖动识别器会在主手指抬起后转跟踪
                  // 另一根手指，必须等它们全部离开才结束本次交互
                  if (_activePointers.isEmpty) {
                    // 新的交互开始，清掉上一次残留的取消标记
                    _interactionCancelled = false;
                  }
                  _activePointers.add(event.pointer);
                  _setPressed(true);
                },
                onPointerUp: (event) {
                  if (!_activePointers.remove(event.pointer)) return;
                  if (_activePointers.isEmpty) {
                    _finishInteraction();
                  }
                },
                onPointerCancel: (event) {
                  if (!_activePointers.remove(event.pointer)) return;
                  // 本次交互已被系统取消：即便还有手指按着，最后一根离开
                  // 时也按取消结束，不提交数值
                  _interactionCancelled = true;
                  if (_activePointers.isEmpty) {
                    _finishInteraction();
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapUp: (details) =>
                      _handleTapUp(details.localPosition.dx, width),
                  onHorizontalDragStart: (details) =>
                      _handleDragStart(details.localPosition, width),
                  onHorizontalDragUpdate: (details) =>
                      _handleDragUpdate(details.localPosition, width),
                  child: CustomPaint(
                    key: const ValueKey('reader-menu-slider-paint'),
                    size: Size(width, 44),
                    painter: ReaderMenuSliderPainter(
                      value: _clampedValue,
                      min: widget.min,
                      max: widget.max,
                      divisions: widget.divisions,
                      enabled: enabled,
                      interacting: _interacting,
                      trackInset: widget.trackInset,
                      activeTrackColor: activeTrackColor,
                      inactiveTrackColor: inactiveTrackColor,
                      activeTickColor: activeTickColor,
                      inactiveTickColor: inactiveTickColor,
                      thumbColor: thumbColor,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 滑条绘制器（公开以便测试检查刻度绘制）
class ReaderMenuSliderPainter extends CustomPainter {
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final bool enabled;
  final bool interacting;
  final double trackInset;
  final Color activeTrackColor;
  final Color inactiveTrackColor;
  final Color activeTickColor;
  final Color inactiveTickColor;
  final Color thumbColor;

  const ReaderMenuSliderPainter({
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.enabled,
    required this.interacting,
    required this.trackInset,
    required this.activeTrackColor,
    required this.inactiveTrackColor,
    required this.activeTickColor,
    required this.inactiveTickColor,
    required this.thumbColor,
  });

  bool get isDiscrete => divisions != null && divisions! > 0;

  /// 刻度比例序列（离散时 N+1 个；连续为空）
  List<double> get tickFractions => isDiscrete
      ? List<double>.generate(divisions! + 1, (i) => i / divisions!)
      : const <double>[];

  double get _fraction {
    final span = max - min;
    if (span == 0) return 0;
    return ((value - min) / span).clamp(0.0, 1.0).toDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final trackWidth = math.max(0.0, size.width - trackInset * 2);
    if (trackWidth <= 0) return;
    final left = trackInset;
    final centerY = size.height / 2;
    const corner = 8.0;
    const insideCorner = 2.0;
    const endGap = 8.0; // thumbWidth/2 + 6dp（Material3 ThumbTrackGapSize）
    const trackHeight = 16.0;
    const thumbHeight = 44.0;

    final fraction = _fraction;
    final isFirstOrLast =
        !isDiscrete || fraction <= 1e-9 || fraction >= 1 - 1e-9;
    // 轨道绘制用未取整的滑块位置（对齐 Material3 drawTrack）；
    // 滑块布局位置按 Material3 layout 取整。
    final sliderValueEnd = isDiscrete && !isFirstOrLast
        ? corner + (trackWidth - corner * 2) * fraction
        : trackWidth * fraction;
    final thumbOffset = isDiscrete && !isFirstOrLast
        ? ((trackWidth - corner * 2) * fraction).roundToDouble() + corner
        : (trackWidth * fraction).roundToDouble();
    final trackTop = centerY - trackHeight / 2;

    // 未激活轨道（右段，左端 2dp 圆角、右端 8dp 圆角）。
    // 存在条件对齐 Material3：sliderValueEnd < 轨道宽 - 间隙 - 圆角
    // （用滑块位置判断，而不是再加一次间隙）。
    final inactiveStart = sliderValueEnd + endGap;
    final hasInactiveTrack = sliderValueEnd < trackWidth - endGap - corner;
    if (hasInactiveTrack) {
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTWH(
          left + inactiveStart,
          trackTop,
          trackWidth - inactiveStart,
          trackHeight,
        ),
        topLeft: const Radius.circular(insideCorner),
        bottomLeft: const Radius.circular(insideCorner),
        topRight: const Radius.circular(corner),
        bottomRight: const Radius.circular(corner),
      );
      canvas.drawRRect(rect, Paint()..color = inactiveTrackColor);
    }

    // 激活轨道（左段，左端 8dp 圆角、右端 2dp 圆角）
    final activeEnd = sliderValueEnd - endGap;
    final hasActiveTrack = activeEnd > corner;
    if (hasActiveTrack) {
      final rect = RRect.fromRectAndCorners(
        Rect.fromLTWH(left, trackTop, activeEnd, trackHeight),
        topLeft: const Radius.circular(corner),
        bottomLeft: const Radius.circular(corner),
        topRight: const Radius.circular(insideCorner),
        bottomRight: const Radius.circular(insideCorner),
      );
      canvas.drawRRect(rect, Paint()..color = activeTrackColor);
    }

    // 离散刻度：4dp 圆点；从第 0 个刻度开始，仅跳过最后一个刻度
    // （最后一个刻度由未激活轨道右端的 stop indicator 表示）。
    if (isDiscrete) {
      final paint = Paint();
      final count = divisions!;
      final tickStart = corner;
      final tickEnd = trackWidth - corner;
      for (var i = 0; i < count; i++) {
        final centerTick = tickStart + (tickEnd - tickStart) * (i / count);
        if (centerTick >= sliderValueEnd - endGap &&
            centerTick <= sliderValueEnd + endGap) {
          continue;
        }
        final isActive = centerTick >= 0 && centerTick <= activeEnd;
        paint.color = isActive ? activeTickColor : inactiveTickColor;
        canvas.drawCircle(Offset(left + centerTick, centerY), 2.0, paint);
      }
    }

    // 右端圆点：仅未激活轨道段存在时绘制，取已选轨道色（primary）；
    // 连续值（无 divisions）同样适用。
    if (hasInactiveTrack) {
      canvas.drawCircle(
        Offset(left + trackWidth - corner, centerY),
        2.0,
        Paint()..color = activeTrackColor,
      );
    }

    // 滑块：高 44dp 的竖向圆角条，静态宽 4dp，按压/拖动时宽 2dp
    final thumbWidth = interacting ? 2.0 : 4.0;
    final thumbRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(left + thumbOffset, centerY),
        width: thumbWidth,
        height: thumbHeight,
      ),
      Radius.circular(thumbWidth / 2),
    );
    canvas.drawRRect(thumbRRect, Paint()..color = thumbColor);
  }

  @override
  bool shouldRepaint(covariant ReaderMenuSliderPainter oldDelegate) {
    return oldDelegate.value != value ||
        oldDelegate.min != min ||
        oldDelegate.max != max ||
        oldDelegate.divisions != divisions ||
        oldDelegate.enabled != enabled ||
        oldDelegate.interacting != interacting ||
        oldDelegate.trackInset != trackInset ||
        oldDelegate.activeTrackColor != activeTrackColor ||
        oldDelegate.inactiveTrackColor != inactiveTrackColor ||
        oldDelegate.activeTickColor != activeTickColor ||
        oldDelegate.inactiveTickColor != inactiveTickColor ||
        oldDelegate.thumbColor != thumbColor;
  }
}
