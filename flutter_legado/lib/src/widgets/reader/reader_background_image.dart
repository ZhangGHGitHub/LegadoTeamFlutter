// [背景图片/背景透明度 | 2026-12-27] 阅读页背景图片绘制层 — 全栈工程师
//
// 语义基准（参考版 legado-with-MD3 + 上游原版）：
// - 参考版 `ReaderCanvasSurface.drawPageBackgroundImage`：背景图按整页
//   bounds 拉伸（BoxFit.fill 等价），透明度 `bgAlpha/100` 只作用于图片
//   层（纯色底不受影响，与上游 `PageView.kt` upBg LayerDrawable 顶层
//   alpha 语义一致）。
// - 参考版背景由画布自己负责：滚动模式是画布内的固定层，分页模式是
//   每页自绘的不透明底色与背景图（翻页快照必须不透明，否则覆盖/滑动
//   动画会透出下层文字）。
//
// 我方结构（对应上述两形态）：
// - [ReaderBackgroundImageScope]：整页面包裹层，按「屏幕逻辑尺寸 ×
//   dpr」目标尺寸解码（非原图尺寸，控内存），路径变化/尺寸变化时后台
//   重解码（代数守卫防竞态；旧帧延后到 post-frame 释放，避免绘制中
//   释放）。解码完成前保持旧图/纯色，无白屏闪烁（色先图后）。
// - [ReaderBackgroundFixedLayer]：固定层（body Stack 最底），承载滚动
//   模式、加载/错误/空内容态与状态栏条带的背景图。
// - [ReaderBackgroundImagePainter] + [ReaderBackgroundImageSpec]：分页
//   模式逐页绘制（每页自绘保证快照不透明）；双页排版时整幅跨两页拉伸
//   （右半页 dx=-自身宽），clipRect 到自身 bounds 防止越界绘制。
import 'dart:async';
import 'dart:io' show File;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../services/reader_background_image_store.dart';

/// 背景图绘制参数（不可变；== 供 [CustomPainter.shouldRepaint] 判重）
@immutable
class ReaderBackgroundImageSpec {
  const ReaderBackgroundImageSpec({
    required this.image,
    this.alphaPercent = 100,
    this.topInset = 0.0,
    this.spreadSide = 0,
  });

  /// 已解码的屏幕尺寸目标图（由 [ReaderBackgroundImageScope] 提供）
  final ui.Image image;

  /// 图片层透明度（0–100；只作用于图片，纯色底不受影响）
  final int alphaPercent;

  /// 页面上方需要向上延伸的状态栏条带高度（与固定层全幅拉伸对齐，
  /// 见 `readerContentStatusBarInset`）
  final double topInset;

  /// 双页排版方位：0=单页，-1=左半页，+1=右半页（右半页图片源矩形
  /// 向左偏移自身宽，实现整幅跨页拉伸）
  final int spreadSide;

  @override
  bool operator ==(Object other) =>
      other is ReaderBackgroundImageSpec &&
      identical(other.image, image) &&
      other.alphaPercent == alphaPercent &&
      other.topInset == topInset &&
      other.spreadSide == spreadSide;

  @override
  int get hashCode => Object.hash(image, alphaPercent, topInset, spreadSide);
}

/// 背景图作用域：按 [path] 解码背景图并向下游提供 `ui.Image`。
///
/// - 解码目标 = 屏幕逻辑尺寸 × dpr（单边封顶 4096），非原图尺寸；
/// - [path] 变化：立即清空旧图（纯色先行，无白屏），后台解码新图；
/// - 屏幕尺寸变化：保留旧图（拉伸续用），后台按新目标重解码后替换；
/// - 解码失败/文件缺失/文件超上限：保持纯色（调用侧已按「无图」回落）；
/// - 健壮性：读文件前先按大小上限拦截（与保存上限一致，防主题指向超大
///   本地文件）；codec 用 try/finally 保证释放；失败条件（路径 + 目标
///   尺寸）被记住，未变化时不在依赖变化后反复读盘/解码；同一条件并发
///   触发只启动一次解码。
class ReaderBackgroundImageScope extends StatefulWidget {
  const ReaderBackgroundImageScope({
    required this.path,
    required this.child,
    super.key,
  });

  /// 背景图路径（[ReaderBackgroundImageStore.resolveSync] 解析结果；
  /// 空串 = 无图）
  final String path;
  final Widget child;

  /// [测试缝隙] 解码尝试次数（每次实际开始读盘/解码 +1；仅调试模式
  /// （断言开启）下计数，正式运行不执行；用于验证失败记忆与并发去重）
  @visibleForTesting
  static int debugDecodeAttempts = 0;

  @override
  State<ReaderBackgroundImageScope> createState() =>
      _ReaderBackgroundImageScopeState();
}

class _ReaderBackgroundImageScopeState
    extends State<ReaderBackgroundImageScope> {
  /// 单边解码像素上限（控内存：4096×4096×4B ≈ 64MB 极端上界，
  /// 典型手机 1200×2700 ≈ 13MB）
  static const int _maxDecodeSide = 4096;

  ui.Image? _image;
  String _decodedPath = '';
  Size? _decodedFor;

  /// 最近一次已尝试解码的（路径, 目标尺寸）：成功或失败都记录，条件未变
  /// 时不再重复尝试（文件缺失/损坏失败后不在每次依赖变化时反复读盘）
  String _attemptPath = '';
  Size? _attemptTarget;

  /// 在途解码的（路径, 目标尺寸）：同条件不重复并发启动
  String _decodingPath = '';
  Size? _decodingTarget;

  /// 解码代数：路径切换/销毁时递增，在途解码结果代数不匹配即丢弃
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDecode();
  }

  @override
  void didUpdateWidget(covariant ReaderBackgroundImageScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      // 路径切换：旧图立即失效（本 build 起下游按纯色渲染），后台解码新图
      _generation++;
      _replaceImage(null, decodedPath: '');
      _decodedFor = null;
    }
    _syncDecode();
  }

  /// 按当前 path/屏幕尺寸决定是否需要（重）解码并启动。
  ///
  /// 同步部分只改字段不 setState：本方法在 build 链路（didChange-
  /// Dependencies/didUpdateWidget）内被调用，字段变化经本次 build 的
  /// [ReaderBackgroundScopeData] 自然下发；异步解码完成后才 setState。
  void _syncDecode() {
    final path = widget.path.trim();
    if (path.isEmpty) {
      _attemptPath = '';
      _attemptTarget = null;
      // 在途解码作废（结果返回时代数不匹配即丢弃，防清图后旧结果回写）
      if (_decodingPath.isNotEmpty || _decodingTarget != null) {
        _generation++;
        _decodingPath = '';
        _decodingTarget = null;
      }
      if (_image != null) {
        _generation++;
        _replaceImage(null, decodedPath: '');
      }
      _decodedFor = null;
      return;
    }
    final mq = MediaQuery.maybeOf(context);
    if (mq == null) return;
    final target = _decodeTarget(mq);
    // 同图同目标已成功：不重复解码（切章/翻页/透明度拖动零成本）
    if (_image != null && _decodedPath == path && _decodedFor == target) {
      return;
    }
    // 同条件已尝试过（失败也记住）：不在依赖变化后反复重试
    if (_attemptPath == path && _attemptTarget == target) return;
    // 同条件解码在途：不重复并发启动
    if (_decodingPath == path && _decodingTarget == target) return;
    unawaited(_decode(path, target));
  }

  Size _decodeTarget(MediaQueryData mq) {
    final dpr = mq.devicePixelRatio;
    var w = mq.size.width * dpr;
    var h = mq.size.height * dpr;
    final longest = w > h ? w : h;
    if (longest > _maxDecodeSide) {
      final scale = _maxDecodeSide / longest;
      w *= scale;
      h *= scale;
    }
    return Size(w.ceilToDouble(), h.ceilToDouble());
  }

  Future<void> _decode(String path, Size target) async {
    assert(() {
      // 测试统计仅调试模式（断言开启）执行；正式运行零开销
      ReaderBackgroundImageScope.debugDecodeAttempts++;
      return true;
    }());
    _attemptPath = path;
    _attemptTarget = target;
    _decodingPath = path;
    _decodingTarget = target;
    final generation = ++_generation;
    ui.Image? decoded;
    try {
      final file = File(path);
      if (await file.exists()) {
        // 解码前大小预检：超过保存上限（32MB）按无图处理，不读入内存
        final length = await file.length();
        if (length > 0 && length <= ReaderBackgroundImageStore.maxBytes) {
          final bytes = await file.readAsBytes();
          ui.Codec? codec;
          try {
            codec = await ui.instantiateImageCodec(
              bytes,
              targetWidth: target.width.toInt(),
              targetHeight: target.height.toInt(),
            );
            final frame = await codec.getNextFrame();
            decoded = frame.image;
          } finally {
            codec?.dispose();
          }
        }
      }
    } catch (_) {
      decoded = null; // 解码失败/文件不可用：保持纯色（调用侧已回落）
    } finally {
      if (_decodingPath == path && _decodingTarget == target) {
        _decodingPath = '';
        _decodingTarget = null;
      }
    }
    if (!mounted || generation != _generation) {
      decoded?.dispose();
      return;
    }
    setState(() {
      _replaceImage(decoded, decodedPath: path);
      _decodedFor = target;
    });
  }

  /// 替换当前图；旧图延后到 post-frame 释放（paintImage 要求绘制完成
  /// 后才可 dispose，本帧绘制可能仍引用旧图）
  void _replaceImage(ui.Image? next, {required String decodedPath}) {
    final old = _image;
    _image = next;
    _decodedPath = decodedPath;
    if (old != null && !identical(old, next)) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        old.dispose();
      }, debugLabel: 'ReaderBackgroundImageScope.disposeOldImage');
    }
  }

  @override
  void dispose() {
    _generation++;
    final image = _image;
    _image = null;
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ReaderBackgroundScopeData(image: _image, child: widget.child);
  }
}

/// 作用域下发数据：下游（固定层/分页视图）经 [ReaderBackgroundScopeData
/// .maybeOf] 在自身 build 内注册依赖，图变化时同帧重建。
@immutable
class ReaderBackgroundScopeData extends InheritedWidget {
  const ReaderBackgroundScopeData({
    required this.image,
    required super.child,
    super.key,
  });

  /// 已解码背景图（null = 无图/解码中/解码失败 → 纯色）
  final ui.Image? image;

  /// 当前作用域的背景图（无作用域/无图返回 null；build 内调用注册依赖）
  static ui.Image? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ReaderBackgroundScopeData>()
      ?.image;

  @override
  bool updateShouldNotify(covariant ReaderBackgroundScopeData oldWidget) =>
      !identical(oldWidget.image, image);
}

/// 固定背景图层（body Stack 最底、文字之下）：承载滚动模式、加载/错误/
/// 空内容态与状态栏条带的背景图；分页模式下被每页自绘图覆盖（仍为条带
/// 与瞬态兜底）。
class ReaderBackgroundFixedLayer extends StatelessWidget {
  const ReaderBackgroundFixedLayer({required this.alphaPercent, super.key});

  /// 图片层透明度（0–100）
  final int alphaPercent;

  @override
  Widget build(BuildContext context) {
    final image = ReaderBackgroundScopeData.maybeOf(context);
    if (image == null) return const SizedBox.shrink();
    return CustomPaint(
      painter: ReaderBackgroundImagePainter(
        ReaderBackgroundImageSpec(image: image, alphaPercent: alphaPercent),
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// 背景图绘制器：整幅拉伸（[BoxFit.fill] 语义）+ 透明度只作用于图片层。
///
/// - 单页/固定层：目标矩形 = 自身 bounds（可向上延伸
///   [ReaderBackgroundImageSpec.topInset] 的状态栏条带）；
/// - 双页：目标矩形宽 = 2×自身宽；右半页（spreadSide>0）向左偏移自身
///   宽，两页各画全幅的一半，拼合为整幅拉伸；
/// - clipRect 到自身 bounds：越界部分（右半页向左延伸）不绘出，防止
///   覆盖到相邻页文字区域。
class ReaderBackgroundImagePainter extends CustomPainter {
  const ReaderBackgroundImagePainter(this.spec);

  final ReaderBackgroundImageSpec spec;

  @override
  void paint(Canvas canvas, Size size) {
    final image = spec.image;
    final alpha = spec.alphaPercent.clamp(0, 100) / 100.0;
    if (alpha <= 0) return;
    final totalWidth = spec.spreadSide != 0 ? size.width * 2 : size.width;
    final dx = spec.spreadSide > 0 ? -size.width : 0.0;
    final rect = Rect.fromLTRB(
      dx,
      -spec.topInset,
      dx + totalWidth,
      size.height + spec.topInset,
    );
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height));
    paintImage(
      canvas: canvas,
      rect: rect,
      image: image,
      fit: BoxFit.fill,
      opacity: alpha,
      filterQuality: FilterQuality.low,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ReaderBackgroundImagePainter oldDelegate) =>
      oldDelegate.spec != spec;
}