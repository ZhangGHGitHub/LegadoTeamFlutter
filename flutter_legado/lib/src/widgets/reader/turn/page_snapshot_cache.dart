import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'page_snapshot.dart';

/// One set of page bitmaps for horizontal turn painting.
class PageSnapshotTriple {
  PageSnapshotTriple({this.prev, this.cur, this.next});

  ui.Image? prev;
  ui.Image? cur;
  ui.Image? next;

  void dispose() {
    prev?.dispose();
    cur?.dispose();
    next?.dispose();
    prev = null;
    cur = null;
    next = null;
  }
}

typedef SnapshotCapturer =
    Future<ui.Image?> Function(GlobalKey key, {double? pixelRatio});

/// 一次刷新请求的参数（在途刷新期间收到的新请求会排队合并为一次重跑）
class _SnapshotRefreshRequest {
  const _SnapshotRefreshRequest({
    required this.prevKey,
    required this.curKey,
    required this.nextKey,
    required this.pixelRatio,
    required this.hasPrev,
    required this.hasNext,
  });

  final GlobalKey prevKey;
  final GlobalKey curKey;
  final GlobalKey nextKey;
  final double pixelRatio;
  final bool hasPrev;
  final bool hasNext;
}

/// Double-buffered prev/cur/next snapshots (Jingshiro setBitmap timing).
///
/// 刷新在途时再次调用 [refresh]：本次请求不会被丢弃，而是记录为「待重跑」
/// 并在当前刷新结束后自动按最新请求参数再刷新一次；排队调用方返回的
/// Future 在重跑完成后以重跑结果完成（多次排队合并为一次重跑）。
class PageSnapshotCache {
  PageSnapshotCache({SnapshotCapturer? capturer})
    : _capturer = capturer ?? captureBoundary;

  final SnapshotCapturer _capturer;
  PageSnapshotTriple? _display;
  bool _refreshing = false;

  /// 失效代数：invalidate 递增；在途抓取若跨越 invalidate 则丢弃结果
  /// （防销毁后迟到的截图写回显示集/泄漏）
  int _invalidateEpoch = 0;

  /// 在途刷新期间收到的最新刷新请求（合并为一次结束后重跑）
  _SnapshotRefreshRequest? _pending;

  /// 排队等待下一次重跑结果的调用方（多次排队共享同一 Future）
  Completer<bool>? _pendingCompleter;

  /// 已开始执行的排队重跑所对应的 completer（[invalidate] 时立即以
  /// false 结束，不依赖在途抓取返回）
  Completer<bool>? _rerunCompleter;

  PageSnapshotTriple? get display => _display;

  bool get hasCur => _display?.cur != null;

  /// Capture into a pending triple; swap only when required images succeed.
  /// On failure, keeps the previous [display] intact and returns false.
  ///
  /// 若调用时已有刷新在途：记录本次请求（保留最新参数），当前刷新结束后
  /// 自动再刷新一次；返回的 Future 在重跑结束后完成。
  Future<bool> refresh({
    required GlobalKey prevKey,
    required GlobalKey curKey,
    required GlobalKey nextKey,
    required double pixelRatio,
    required bool hasPrev,
    required bool hasNext,
  }) {
    final request = _SnapshotRefreshRequest(
      prevKey: prevKey,
      curKey: curKey,
      nextKey: nextKey,
      pixelRatio: pixelRatio,
      hasPrev: hasPrev,
      hasNext: hasNext,
    );
    if (_refreshing) {
      _pending = request;
      return (_pendingCompleter ??= Completer<bool>()).future;
    }
    return _runRefresh(request);
  }

  Future<bool> _runRefresh(_SnapshotRefreshRequest request) async {
    _refreshing = true;
    try {
      return await _capture(request);
    } finally {
      _refreshing = false;
      _drainPending();
    }
  }

  /// 当前刷新结束：若有排队的刷新请求则自动再刷新一次（用最新参数）
  ///
  /// 排队方 completer 归属本次重跑（`_rerunCompleter`）：[invalidate] 时
  /// 即使重跑已开始执行也能立即以 false 结束排队方，不必等待在途抓取
  /// 返回；重跑期间新到的请求另行排队（新 completer）。
  void _drainPending() {
    final next = _pending;
    if (next == null) return;
    _pending = null;
    final completer = _pendingCompleter;
    _pendingCompleter = null;
    _rerunCompleter = completer;
    _runRefresh(next).then(
      (ok) => _completeRerun(completer, ok),
      onError: (Object _, StackTrace _) => _completeRerun(completer, false),
    );
  }

  void _completeRerun(Completer<bool>? completer, bool value) {
    if (completer == null || completer.isCompleted) return;
    if (identical(_rerunCompleter, completer)) _rerunCompleter = null;
    completer.complete(value);
  }

  Future<bool> _capture(_SnapshotRefreshRequest request) async {
    final epoch = _invalidateEpoch;
    final pixelRatio = request.pixelRatio;
    final cur = await _capturer(request.curKey, pixelRatio: pixelRatio);
    if (cur == null) {
      return false;
    }
    if (epoch != _invalidateEpoch) {
      cur.dispose();
      return false;
    }

    ui.Image? prev;
    if (request.hasPrev) {
      prev = await _capturer(request.prevKey, pixelRatio: pixelRatio);
      if (prev == null) {
        cur.dispose();
        return false;
      }
      if (epoch != _invalidateEpoch) {
        cur.dispose();
        prev.dispose();
        return false;
      }
    }

    ui.Image? next;
    if (request.hasNext) {
      next = await _capturer(request.nextKey, pixelRatio: pixelRatio);
      if (next == null) {
        cur.dispose();
        prev?.dispose();
        return false;
      }
      if (epoch != _invalidateEpoch) {
        cur.dispose();
        prev?.dispose();
        next.dispose();
        return false;
      }
    }

    final pending = PageSnapshotTriple(prev: prev, cur: cur, next: next);
    final old = _display;
    _display = pending;
    old?.dispose();
    return true;
  }

  void invalidate() {
    _invalidateEpoch++;
    _display?.dispose();
    _display = null;
    _pending = null;
    // 立即结束排队方（含「排队重跑已开始执行」的情况），不等在途抓取返回
    final pendingCompleter = _pendingCompleter;
    _pendingCompleter = null;
    if (pendingCompleter != null && !pendingCompleter.isCompleted) {
      pendingCompleter.complete(false);
    }
    final rerunCompleter = _rerunCompleter;
    _rerunCompleter = null;
    if (rerunCompleter != null && !rerunCompleter.isCompleted) {
      rerunCompleter.complete(false);
    }
  }
}
