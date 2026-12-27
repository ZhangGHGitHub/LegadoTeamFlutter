// [背景图片 | 2026-12-28 复审] PageSnapshotCache 刷新排队单测 — 全栈工程师
//
// 缺陷：背景图片连续变化两次时（如 旧图 → 无图 → 新图），第二次的
// `_scheduleWarmSnapshots` 调用 `PageSnapshotCache.refresh` 时上一次刷新仍在
// 途（`_refreshing` 为真）→ 直接返回 false 被丢弃，翻页动画使用的背景
// 短暂停留在旧图上。
// 修复：在途刷新期间收到的新刷新请求记录为「待重跑」（合并保留最新参数），
// 当前刷新结束后自动再刷新一次；排队调用方的 Future 以重跑结果完成。
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show GlobalKey;
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/widgets/reader/turn/page_snapshot_cache.dart';

Future<ui.Image> _solidImage(int argb) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 1, 1),
    ui.Paint()..color = ui.Color(argb),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(1, 1);
  picture.dispose();
  return image;
}

/// 可控抓取器：每次调用登记一个 pending Completer，由测试决定完成时机
class _ControlledCapturer {
  final List<GlobalKey> keys = <GlobalKey>[];
  final List<Completer<ui.Image?>> pending = <Completer<ui.Image?>>[];

  Future<ui.Image?> call(GlobalKey key, {double? pixelRatio}) {
    keys.add(key);
    final completer = Completer<ui.Image?>();
    pending.add(completer);
    return completer.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('刷新在途时收到新请求：当前刷新结束后自动再刷新一次（不丢弃，最新参数生效）',
      () async {
    final capturer = _ControlledCapturer();
    final cache = PageSnapshotCache(capturer: capturer.call);
    final curKey = GlobalKey();
    final nextKey = GlobalKey();
    final nextKey2 = GlobalKey();

    // 第一次刷新：hasNext=false，只抓 cur（旧背景状态）
    final first = cache.refresh(
      prevKey: GlobalKey(),
      curKey: curKey,
      nextKey: nextKey,
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(capturer.pending, hasLength(1));

    // 在途期间连续两次新请求（第一次变化：无图）、第二次变化：新图
    final second = cache.refresh(
      prevKey: GlobalKey(),
      curKey: curKey,
      nextKey: nextKey2,
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    final third = cache.refresh(
      prevKey: GlobalKey(),
      curKey: curKey,
      nextKey: nextKey2,
      pixelRatio: 1,
      hasPrev: false,
      hasNext: true,
    );

    // 完成第一次刷新（旧背景图）
    final oldCur = await _solidImage(0xFFFF0000);
    capturer.pending[0].complete(oldCur);
    expect(await first, isTrue);
    expect(cache.display, isNotNull);
    final firstDisplay = cache.display!;

    // 当前刷新结束后自动重跑（合并为一次，采用最新请求参数）
    await Future<void>.delayed(Duration.zero);
    expect(capturer.pending, hasLength(2), reason: '结束后自动再刷新一次');
    final newCur = await _solidImage(0xFF00FF00);
    capturer.pending[1].complete(newCur);
    await Future<void>.delayed(Duration.zero);
    // 最新请求 hasNext=true → 继续抓 nextKey2（而非旧的 nextKey）
    expect(capturer.pending, hasLength(3));
    expect(capturer.keys.last, same(nextKey2), reason: '重跑使用最新请求参数');
    final newNext = await _solidImage(0xFF0000FF);
    capturer.pending[2].complete(newNext);

    // 排队调用方都拿到重跑结果（成功），且显示已替换为新快照
    expect(await second, isTrue);
    expect(await third, isTrue);
    expect(cache.display, isNotNull);
    expect(cache.display, isNot(same(firstDisplay)));
    expect(cache.display!.cur, same(newCur));
    expect(cache.display!.next, same(newNext));
    // 旧显示集已释放
    expect(oldCur.debugDisposed, isTrue, reason: '旧快照在替换后释放');

    cache.invalidate();
    expect(newCur.debugDisposed, isTrue);
    expect(newNext.debugDisposed, isTrue);
  });

  test('无排队请求时：刷新完成后可直接再次刷新（基线行为不变）', () async {
    final capturer = _ControlledCapturer();
    final cache = PageSnapshotCache(capturer: capturer.call);

    final first = cache.refresh(
      prevKey: GlobalKey(),
      curKey: GlobalKey(),
      nextKey: GlobalKey(),
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    await Future<void>.delayed(Duration.zero);
    final img1 = await _solidImage(0xFFFF0000);
    capturer.pending[0].complete(img1);
    expect(await first, isTrue);
    expect(capturer.pending, hasLength(1), reason: '无排队请求不额外刷新');

    // 完成后再次刷新：正常执行
    final second = cache.refresh(
      prevKey: GlobalKey(),
      curKey: GlobalKey(),
      nextKey: GlobalKey(),
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(capturer.pending, hasLength(2));
    final img2 = await _solidImage(0xFF00FF00);
    capturer.pending[1].complete(img2);
    expect(await second, isTrue);
    expect(cache.display!.cur, same(img2));
    expect(img1.debugDisposed, isTrue);
    cache.invalidate();
  });

  test('invalidate：清空显示并为排队中的刷新返回 false（不悬挂）', () async {
    final capturer = _ControlledCapturer();
    final cache = PageSnapshotCache(capturer: capturer.call);

    final first = cache.refresh(
      prevKey: GlobalKey(),
      curKey: GlobalKey(),
      nextKey: GlobalKey(),
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    await Future<void>.delayed(Duration.zero);
    final queued = cache.refresh(
      prevKey: GlobalKey(),
      curKey: GlobalKey(),
      nextKey: GlobalKey(),
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );

    cache.invalidate();
    expect(await queued, isFalse, reason: 'invalidate 后排队调用方不悬挂');

    // 在途抓取随后完成：跨越 invalidate 的结果被丢弃、不写回显示集、图片释放
    final late = await _solidImage(0xFFFF0000);
    capturer.pending[0].complete(late);
    expect(await first, isFalse, reason: '跨越 invalidate 的在途结果被丢弃');
    expect(cache.display, isNull);
    expect(late.debugDisposed, isTrue, reason: '被丢弃的在途图片应释放');
    expect(capturer.pending, hasLength(1), reason: 'invalidate 后不再自动重跑');
  });

  test('排队重跑已开始执行时 invalidate：排队方立即结束（不等抓取返回）', () async {
    final capturer = _ControlledCapturer();
    final cache = PageSnapshotCache(capturer: capturer.call);

    // 第一次刷新在途
    final first = cache.refresh(
      prevKey: GlobalKey(),
      curKey: GlobalKey(),
      nextKey: GlobalKey(),
      pixelRatio: 1,
      hasPrev: false,
      hasNext: false,
    );
    await Future<void>.delayed(Duration.zero);
    expect(capturer.pending, hasLength(1));

    // 在途期间排队第二次刷新
    var queuedDone = false;
    bool? queuedResult;
    final queued = cache
        .refresh(
          prevKey: GlobalKey(),
          curKey: GlobalKey(),
          nextKey: GlobalKey(),
          pixelRatio: 1,
          hasPrev: false,
          hasNext: false,
        )
        .then((value) {
          queuedDone = true;
          queuedResult = value;
          return value;
        });

    // 完成第一次刷新 → 自动开始排队重跑（重跑抓取在途、尚未返回）
    final firstImg = await _solidImage(0xFFFF0000);
    capturer.pending[0].complete(firstImg);
    expect(await first, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(capturer.pending, hasLength(2), reason: '排队重跑已开始并等待抓取返回');
    expect(queuedDone, isFalse);

    // 此时作废：排队方必须立即以 false 结束，不依赖在途抓取返回
    cache.invalidate();
    await Future<void>.delayed(Duration.zero);
    expect(queuedDone, isTrue, reason: 'invalidate 后排队方立即结束（不等抓取返回）');
    expect(queuedResult, isFalse);

    // 随后重跑抓取才返回：结果被丢弃并释放，不写回显示集
    final late = await _solidImage(0xFF00FF00);
    capturer.pending[1].complete(late);
    await Future<void>.delayed(Duration.zero);
    expect(cache.display, isNull);
    expect(late.debugDisposed, isTrue, reason: '作废后迟到的重跑抓取结果应释放');
    expect(await queued, isFalse);
  });
}
