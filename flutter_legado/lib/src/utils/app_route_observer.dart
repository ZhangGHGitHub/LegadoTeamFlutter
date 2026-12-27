import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';

/// 全局路由观察器：为「返回重现时需刷新」的页面提供路由回调。
///
/// 对齐原版 ChapterListFragment 经 EventBus.SAVE_CONTENT 增量刷新目录
/// 云图标的语义：从阅读器返回目录页（同一页面实例重现）时，阅读过程
/// 中写入的缓存章节应立即体现为实心云图标、当前章节信息同步更新。
final RouteObserver<ModalRoute<void>> appRouteObserver =
    RouteObserver<ModalRoute<void>>();

/// 只观察「不透明页面级路由」的路由观察器（批9c 复审 P2）
///
/// 书架用它判定「是否真正离开书架去看了另一个页面」。DialogRoute /
/// ModalBottomSheetRoute / PopupMenuRoute / `_CardMenuRoute`（opaque=false）
/// 都是浮层，不能触发分组私密授权撤销（否则打开菜单就重新上锁）。
/// [PageRoute.opaque] 为 false 的卡片菜单同样被排除。
///
/// [routeStack]：同时维护当前 Navigator 的完整路由栈（含浮层路由），供
/// 需要判断「某页之上是否存在不透明页面级路由」的场景使用（如阅读页
/// 状态栏图标覆盖：阅读页浮层中再打开的整页也能被感知）。
class OpaquePageRouteObserver extends RouteObserver<ModalRoute<void>> {
  final List<Route<dynamic>> _routeStack = <Route<dynamic>>[];
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  /// 当前路由栈快照（底 → 顶，含浮层路由）
  List<Route<dynamic>> get routeStack =>
      List<Route<dynamic>>.unmodifiable(_routeStack);

  /// 路由栈变化通知（每次变化递增）
  ValueListenable<int> get revision => _revision;

  void _bump() => _revision.value++;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!_routeStack.contains(route)) _routeStack.add(route);
    _bump();
    if (route is PageRoute<dynamic> && route.opaque) {
      super.didPush(route, previousRoute);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routeStack.remove(route);
    _bump();
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routeStack.remove(route);
    _bump();
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({
    Route<dynamic>? newRoute,
    Route<dynamic>? oldRoute,
  }) {
    final index = oldRoute == null ? -1 : _routeStack.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute != null) {
        _routeStack[index] = newRoute;
      } else {
        _routeStack.removeAt(index);
      }
    } else if (newRoute != null && !_routeStack.contains(newRoute)) {
      _routeStack.add(newRoute);
    }
    _bump();
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }

  @override
  void didChangeTop(
    Route<dynamic> topRoute,
    Route<dynamic>? previousTopRoute,
  ) {
    // 以真实栈顶校正（防 LIFO 通知顺序等造成的栈列表偏差）
    final index = _routeStack.indexOf(topRoute);
    if (index >= 0) {
      if (index != _routeStack.length - 1) {
        _routeStack.removeRange(index + 1, _routeStack.length);
      }
    } else {
      _routeStack.add(topRoute);
    }
    _bump();
    super.didChangeTop(topRoute, previousTopRoute);
  }
}

/// 全局不透明页面路由观察器（需注册进 MaterialApp.navigatorObservers）
final OpaquePageRouteObserver opaquePageRouteObserver =
    OpaquePageRouteObserver();
