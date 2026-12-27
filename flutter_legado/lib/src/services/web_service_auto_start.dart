import 'package:flutter/foundation.dart';

import '../constants/pref_keys.dart';
import 'book_api.dart';
import 'crash_log_service.dart';
import 'settings_service.dart';
import 'web_keep_alive_service.dart';
import 'web_service_foreground_service.dart';
import 'web_service_wake_lock_service.dart';

// [D5 Web 服务自启 | 2026-12-27] Web 服务「无头启动序列」与冷启动自启接线
//
// ## 背景（对齐参考版「智能自启」）
// 参考版 `legado-with-MD3`：「其他设置」页开关 `webServiceAutoStart`（默认关，
// `PreferKey.kt:91` / `OtherSettings.kt:6`）；冷启动 `MainActivity.onCreate`
// （`MainActivity.kt:391-397`）按该标志自动启动 Web 服务，暖启动（onResume）
// 与开机广播均不自启；开关切换只写设置不即时启停
// （`OtherConfigViewModel.kt:89-90`）。
//
// 本文件把「我的」页手动开启 Web 服务的启动序列抽取为
// `startWebServiceHeadless`（无 UI：不含 SnackBar/开关状态落定，失败形态以
// `WebServiceStartOutcome` 返回、由调用方决定提示方式），供两条路径复用：
// - 「我的」页手动开关（`settings_screen.dart` `_toggleWebService(true)`）；
// - 冷启动自启（`autoStartWebServiceOnStartup`，main.dart 启动步骤 5g）。
// 两条路径走**完全相同**的序列：端口读取（越界回落）→ 通知权限（先权限后
// 启动）→ `startServer`（Rust 侧含源写路由令牌保护）→ Android 前台服务 →
// 唤醒锁（按 `webServiceWakeLock` 偏好）→ 状态校验（失败回滚）→ iOS 保活 →
// `webService` 镜像写入。
//
// ## 停止语义差异（如实登记）
// 参考版仅「通知栏取消」停止会清除自启标志（`WebService.kt:123-127`），
// 磁贴停止与「我的」页开关停止不清（`WebTileService.kt:58-59` /
// `MyViewModel.kt` ToggleWebService → `WebService.stop`）。我方前台通知
// **无停止按钮**（见 `WebServiceForegroundService` 文档），也没有快捷磁贴，
// 唯一手动停止入口是「我的」页开关——与参考版「我的」页开关同语义：
// **不清除**自启标志。故本文件不做任何标志清除，两个开关相互独立。
//
// ## 失败语义
// 自启路径（`autoStartWebServiceOnStartup`）任何失败静默：仅记日志
// （debugPrint / AppLog 内存），不弹提示、不写 crash_log、不阻断启动——
// 与 main.dart 启动步骤 5c/5d/5e 的附带维护口径一致。

/// Web 服务无头启动序列的结果（sealed：调用方 switch 穷举）
sealed class WebServiceStartOutcome {
  const WebServiceStartOutcome();
}

/// 启动成功：服务运行中、镜像已写
class WebServiceStartSuccess extends WebServiceStartOutcome {
  const WebServiceStartSuccess({
    required this.status,
    required this.notificationGranted,
    required this.keepAliveUnavailable,
  });

  /// Rust 服务状态串（`running on port X`）
  final String status;

  /// 通知权限是否已授予（false 时手动路径提示「前台通知不可见」）
  final bool notificationGranted;

  /// iOS 后台保活是否启动失败（false=可用/不适用；手动路径据此提示降级）
  final bool keepAliveUnavailable;
}

/// 启动后状态查询失败（服务状态未知）：已回滚（停前台服务/释放唤醒锁/
/// best-effort 停 server），调用方提示「无法确认服务状态」
class WebServiceStartStatusUnknown extends WebServiceStartOutcome {
  const WebServiceStartStatusUnknown({required this.error});

  final Object error;
}

/// 启动「假成功」（状态查询成功但非 running）：已回滚，未写镜像，
/// 调用方提示「服务状态异常」
class WebServiceStartBadStatus extends WebServiceStartOutcome {
  const WebServiceStartBadStatus({required this.status});

  final String status;
}

/// 服务状态串是否为「运行中」（与 settings_screen `_isServerRunning` 同口径）
bool _isServerRunning(String status) =>
    status.trim().toLowerCase().startsWith('running');

/// 读取 Web 服务启动端口（`PrefKeys.webPort`，默认 1122，越界回落）
///
/// 与 settings_screen `_readWebPort` 同语义：设置页已校验 1024~60000，
/// 此处仅防手改 prefs 绕过校验导致启动失败。
Future<int> _readWebPort(SettingsService settings) async {
  const defaultPort = 1122;
  final port = await settings.getIntPref(
    PrefKeys.webPort,
    defaultValue: defaultPort,
  );
  if (port < 1024 || port > 60000) {
    debugPrint('Web 服务端口配置越界（$port），回落默认 $defaultPort');
    return defaultPort;
  }
  return port;
}

/// 启动失败回滚（best-effort，逐项容错；与 settings_screen `_rollbackWebStart`
/// 同序）：撤前台服务 → 释放唤醒锁 → 停 Rust server。停 server 失败只记
/// 日志——回滚本身已在错误路径，不能让二次失败覆盖调用方的原始提示。
Future<void> _rollbackWebStart(BookApi api) async {
  await WebServiceForegroundService.instance.stop();
  await WebServiceWakeLockService.instance.onServiceStopped();
  try {
    await api.stopServer();
  } catch (e) {
    debugPrint('Web 服务启动回滚停服失败（忽略）：$e');
  }
}

/// Web 服务无头启动序列（手动开关与冷启动自启共用的唯一启动实现）
///
/// 序列与「我的」页手动开启完全一致（见类文档）。本函数**不做任何 UI**：
/// - 状态校验失败不抛异常，返回 [WebServiceStartStatusUnknown] /
///   [WebServiceStartBadStatus]（回滚已在内部完成）；
/// - 其余异常（端口/权限读取、`startServer`、镜像写入等）原样上抛，由调用方
///   决定处理（手动路径 → SnackBar「切换失败」；自启路径 → 静默记日志）。
Future<WebServiceStartOutcome> startWebServiceHeadless({
  required BookApi api,
  required SettingsService settings,
}) async {
  // 启动端口取用户配置（PrefKeys.webPort），越界按 1122 兜底
  final port = await _readWebPort(settings);
  // 启动前读唤醒锁偏好（与前台服务解耦：FGS 恒随服务启停）
  final keepAwake = await settings.getBoolPref(
    PrefKeys.webServiceWakeLock,
    defaultValue: false,
  );
  // 先取通知权限（可能弹框）再启动 server/FGS：若放在 startServer 之后，
  // 权限框 pending 期间 server 已运行却没有 FGS/唤醒锁，锁屏后 LAN 会短暂
  // 不可达；先拿结果再启动，拒绝也继续（仅通知不可见）。
  final notificationGranted = await WebServiceForegroundService.instance
      .ensureNotificationPermission();
  await api.startServer(port: port);
  // 服务启动成功即起前台服务（非 Android no-op；失败仅静默记日志，
  // 由原生按「仅前台可用」降级，不阻断启动）。
  await WebServiceForegroundService.instance.start();
  // Android 按偏好持唤醒锁（非 Android 内部不触平台通道）
  await WebServiceWakeLockService.instance.onServiceStarted(
    keepAwake: keepAwake,
  );
  final String status;
  try {
    status = await api.getServerStatus();
  } catch (e) {
    // 启动后状态查询失败 → 回滚，不留在「已 acquire 但状态未知」孤儿态
    await _rollbackWebStart(api);
    return WebServiceStartStatusUnknown(error: e);
  }
  if (!_isServerRunning(status)) {
    // 启动「假成功」（状态仍 stopped）：回滚，不写镜像
    await _rollbackWebStart(api);
    return WebServiceStartBadStatus(status: status);
  }
  // 服务成功即接保活（iOS 专用；其它平台 no-op）
  final keepAlive = await WebKeepAliveService.instance.start();
  // 写运行镜像（「我的」页开关态对账依据）
  await api.setConfig('webService', 'true');
  return WebServiceStartSuccess(
    status: status,
    notificationGranted: notificationGranted,
    keepAliveUnavailable: keepAlive == WebKeepAliveStatus.failed,
  );
}

/// [D5] 冷启动 Web 服务自启（main.dart 启动步骤 5g 调用）
///
/// 对齐参考版 `MainActivity.onCreate` 「智能自启」（`MainActivity.kt:391-397`）：
/// 偏好 [PrefKeys.webServiceAutoStart]（默认 false）开启时，冷启动自动执行
/// [startWebServiceHeadless]——与「我的」页手动开启完全相同的序列（含通知
/// 权限、前台服务、唤醒锁、iOS 保活与 `webService` 镜像写入）。仅冷启动
/// 触发；后台恢复（onResume 对账）不自启。
///
/// fire-and-forget 口径（对齐启动步骤 5c）：不 await、不延迟首帧；任何失败
/// （偏好读取/启动序列/回滚）静默——只记日志（debugPrint + AppLog 内存，
/// 刻意不用 logError，避免把自启失败误报为「上次运行崩溃」），绝不影响
/// 应用正常启动。[useMock] 为 true（USE_MOCK 模拟实现模式）时直接跳过。
Future<void> autoStartWebServiceOnStartup(
  BookApi api, {
  required bool useMock,
}) async {
  try {
    if (useMock) {
      return;
    }
    final settings = SettingsService();
    final enabled = await settings.getBoolPref(
      PrefKeys.webServiceAutoStart,
      defaultValue: false,
    );
    if (!enabled) {
      return;
    }
    final outcome = await startWebServiceHeadless(api: api, settings: settings);
    switch (outcome) {
      case WebServiceStartSuccess(:final status):
        debugPrint('[启动] Web 服务自启成功：$status');
      case WebServiceStartStatusUnknown(:final error):
        debugPrint(
          '[启动] Web 服务自启失败（无法确认服务状态，已回滚，不影响启动）：$error',
        );
      case WebServiceStartBadStatus(:final status):
        debugPrint(
          '[启动] Web 服务自启失败（服务状态异常，已回滚，不影响启动）：$status',
        );
    }
  } catch (e) {
    // 静默失败：自启属启动附带流程，失败不得影响应用正常启动；
    // 与 clearExpiredSearchBooksOnStartup 同口径，仅记 AppLog 内存。
    debugPrint('[启动] Web 服务自启异常（不阻断启动）：$e');
    CrashLogService.instance.put(
      '[启动] Web 服务自启异常（不阻断启动）：$e',
      error: e,
    );
  }
}