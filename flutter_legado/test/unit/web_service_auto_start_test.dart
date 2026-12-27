// [D5 Web 服务自启 | 2026-12-27] 单元测试：冷启动自启接线 + 无头启动序列
//
// 覆盖口径（任务要求）：
// 1. 开关默认关闭（偏好未设置 → getBoolPref 回落 false；自启不触发）；
// 2. 设置随备份导出/恢复（collectForBackup 包含 webServiceAutoStart，且
//    不在任何忽略清单；applyFromBackup 可恢复）——对齐参考版 BackupConfig
//    （自启开关随 config.xml 导出恢复，同组仅 webServiceWakeLock 被排除）；
// 3. 开关开启时冷启动调用启动流程（startServer + 前台服务 + webService 镜像，
//    与「我的」页手动开启同一序列）；关闭时零调用；
// 4. USE_MOCK（模拟实现模式）跳过自启；
// 5. 自动启动失败不影响启动（startServer/状态查询抛异常 → Future 正常完成、
//    静默；状态异常路径已回滚停服）；
// 6. 端口读取：用户配置端口透传、越界回落 1122（与手动路径同语义）。
//
// 语义基准：参考版 `MainActivity.kt:391-397`（冷启动按 webServiceAutoStart
// 自启）、`OtherSettings.kt:6`（默认 false）、`BackupConfig.kt:12-32`（随备份）。
//
// 平台缝隙：WebServiceForegroundService/WakeLockService/KeepAliveService 的
// platformIsAndroid/platformIsIOS 与 debugReset（Windows 测试环境默认非
// Android/iOS，FGS/唤醒锁/保活均 no-op；需要断言 FGS 序列时注入 true 并
// mock 通道）。启动确认延时置零避免挂起计时器。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/services/book_api.dart';
import 'package:flutter_legado/src/services/restore_ignore_prefs.dart';
import 'package:flutter_legado/src/services/settings_service.dart';
import 'package:flutter_legado/src/services/web_keep_alive_service.dart';
import 'package:flutter_legado/src/services/web_service_auto_start.dart';
import 'package:flutter_legado/src/services/web_service_foreground_service.dart';
import 'package:flutter_legado/src/services/web_service_wake_lock_service.dart';

/// 模拟原生前台服务（含通知权限），记录方法调用顺序
/// （与 settings_web_foreground_service_test 的 _ForegroundMock 同构）
class _ForegroundMock {
  bool running = false;
  bool notificationGranted = true;
  final List<String> calls = <String>[];

  void install(TestDefaultBinaryMessenger messenger) {
    messenger.setMockMethodCallHandler(WebServiceForegroundService.channel, (
      call,
    ) async {
      calls.add(call.method);
      switch (call.method) {
        case 'start':
          running = true;
          return true;
        case 'stop':
          running = false;
          return true;
        case 'isRunning':
          return running;
        case 'hasNotificationPermission':
          return notificationGranted;
        case 'requestNotificationPermission':
          return notificationGranted;
        default:
          return null;
      }
    });
  }
}

/// 记录 BookApi 服务器管理调用的桩（仅实现被测面，其余方法不可达）
class _RecordingApi implements BookApi {
  _RecordingApi({this.statuses, this.startThrows = false, this.statusThrows = false});

  /// 依序返回的状态串；耗尽后重复最后一个（null = 恒 'stopped'）
  List<String>? statuses;
  final bool startThrows;
  final bool statusThrows;

  final List<int> startServerPorts = <int>[];
  int stopServerCalls = 0;
  final List<MapEntry<String, String>> setConfigCalls =
      <MapEntry<String, String>>[];
  int statusCalls = 0;

  @override
  Future<void> startServer({int port = 1122}) async {
    if (startThrows) {
      throw StateError('端口绑定失败（注入）');
    }
    startServerPorts.add(port);
  }

  @override
  Future<void> stopServer() async {
    stopServerCalls++;
  }

  @override
  Future<String> getServerStatus() async {
    statusCalls++;
    if (statusThrows) {
      throw StateError('状态查询失败（注入）');
    }
    final list = statuses ?? const ['stopped'];
    final i = statusCalls <= list.length ? statusCalls - 1 : list.length - 1;
    return list[i];
  }

  @override
  Future<void> setConfig(String key, String value) async {
    setConfigCalls.add(MapEntry(key, value));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('本桩未实现：${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestDefaultBinaryMessenger messenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    WebServiceForegroundService.instance.debugReset();
    WebServiceForegroundService.platformIsAndroid = () => Platform.isAndroid;
    WebServiceForegroundService.startConfirmDelay = Duration.zero;
    WebServiceWakeLockService.instance.debugReset();
    WebServiceWakeLockService.platformIsAndroid = () => Platform.isAndroid;
    WebKeepAliveService.instance.debugReset();
    WebKeepAliveService.platformIsIOS = () => Platform.isIOS;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(
      WebServiceForegroundService.channel,
      null,
    );
    WebServiceForegroundService.platformIsAndroid = () => Platform.isAndroid;
    WebServiceForegroundService.startConfirmDelay = const Duration(
      milliseconds: 200,
    );
    WebServiceForegroundService.instance.debugReset();
    WebServiceWakeLockService.platformIsAndroid = () => Platform.isAndroid;
    WebServiceWakeLockService.instance.debugReset();
    WebKeepAliveService.platformIsIOS = () => Platform.isIOS;
    WebKeepAliveService.instance.debugReset();
  });

  group('D5 开关默认值与键名', () {
    test('偏好未设置 → 默认关闭（对齐参考版 OtherSettings.kt:6）', () async {
      final enabled = await SettingsService().getBoolPref(
        PrefKeys.webServiceAutoStart,
        defaultValue: false,
      );
      expect(enabled, isFalse, reason: '自启开关默认必须关闭');
    });

    test('键名逐字对齐参考版 PreferKey.webServiceAutoStart', () {
      expect(PrefKeys.webServiceAutoStart, 'webServiceAutoStart');
    });

    test('写入后读回一致', () async {
      await SettingsService().setBoolPref(PrefKeys.webServiceAutoStart, true);
      final enabled = await SettingsService().getBoolPref(
        PrefKeys.webServiceAutoStart,
        defaultValue: false,
      );
      expect(enabled, isTrue);
    });
  });

  group('D5 冷启动自启接线（autoStartWebServiceOnStartup）', () {
    test('开关关闭 → 零调用（不启动 Web 服务）', () async {
      final api = _RecordingApi(statuses: ['running on port 1122']);

      await autoStartWebServiceOnStartup(api, useMock: false);

      expect(api.startServerPorts, isEmpty);
      expect(api.stopServerCalls, 0);
      expect(api.setConfigCalls, isEmpty);
    });

    test('开关开启 → 调用启动流程：startServer（默认端口）+ 镜像写入', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });
      final api = _RecordingApi(statuses: ['running on port 1122']);

      await autoStartWebServiceOnStartup(api, useMock: false);

      expect(api.startServerPorts, [1122], reason: '未配置端口时用默认 1122');
      expect(
        api.setConfigCalls.where(
          (e) => e.key == 'webService' && e.value == 'true',
        ),
        hasLength(1),
        reason: '成功后必须写运行镜像（「我的」页开关态对账依据）',
      );
      expect(api.stopServerCalls, 0, reason: '成功路径不得回滚');
    });

    test('开关开启 + 用户配置端口 → 透传给 startServer', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
        PrefKeys.webPort: 8080,
      });
      final api = _RecordingApi(statuses: ['running on port 8080']);

      await autoStartWebServiceOnStartup(api, useMock: false);

      expect(api.startServerPorts, [8080]);
    });

    test('端口越界 → 回落 1122（与手动路径同兜底语义）', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
        PrefKeys.webPort: 100,
      });
      final api = _RecordingApi(statuses: ['running on port 1122']);

      await autoStartWebServiceOnStartup(api, useMock: false);

      expect(api.startServerPorts, [1122]);
    });

    test('USE_MOCK（模拟实现模式）→ 开关开启也跳过', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });
      final api = _RecordingApi(statuses: ['running on port 1122']);

      await autoStartWebServiceOnStartup(api, useMock: true);

      expect(api.startServerPorts, isEmpty);
      expect(api.setConfigCalls, isEmpty);
    });

    test('startServer 抛异常 → 静默完成，不影响启动', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });
      final api = _RecordingApi(startThrows: true);

      await expectLater(
        autoStartWebServiceOnStartup(api, useMock: false),
        completes,
        reason: '自启失败不得阻断应用启动',
      );
      expect(api.stopServerCalls, 0, reason: 'startServer 失败无需回滚');
    });

    test('状态查询失败 → 静默完成 + 回滚停服', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });
      final api = _RecordingApi(statusThrows: true);

      await expectLater(
        autoStartWebServiceOnStartup(api, useMock: false),
        completes,
      );
      expect(api.stopServerCalls, 1, reason: '状态未知必须回滚停服，不留孤儿');
      expect(api.setConfigCalls, isEmpty, reason: '未确认成功不得写镜像');
    });

    test('启动序列与手动开启一致：FGS 通道序列相同（Android 注入）', () async {
      // 注入 Android 平台标志 + mock 通道，断言自启走与「我的」页手动
      // 开启完全相同的平台序列（先通知权限，再 FGS start + 确认）。
      WebServiceForegroundService.platformIsAndroid = () => true;
      final foreground = _ForegroundMock();
      foreground.install(messenger);
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });
      final api = _RecordingApi(statuses: ['running on port 1122']);

      await autoStartWebServiceOnStartup(api, useMock: false);

      expect(foreground.calls, [
        'hasNotificationPermission',
        'start',
        'isRunning',
      ]);
      expect(api.startServerPorts, [1122]);
    });
  });

  group('D5 无头启动序列结果形态（startWebServiceHeadless）', () {
    test('假成功（状态 stopped）→ BadStatus + 回滚 + 不写镜像', () async {
      final api = _RecordingApi(statuses: ['stopped']);

      final outcome = await startWebServiceHeadless(
        api: api,
        settings: SettingsService(),
      );

      expect(outcome, isA<WebServiceStartBadStatus>());
      expect(api.stopServerCalls, 1);
      expect(api.setConfigCalls, isEmpty);
    });

    test('状态查询失败 → StatusUnknown + 回滚', () async {
      final api = _RecordingApi(statusThrows: true);

      final outcome = await startWebServiceHeadless(
        api: api,
        settings: SettingsService(),
      );

      expect(outcome, isA<WebServiceStartStatusUnknown>());
      expect(api.stopServerCalls, 1);
    });

    test('成功 → Success（状态串 + 通知权限 + 保活降级标志）+ 镜像', () async {
      final api = _RecordingApi(statuses: ['running on port 1122']);

      final outcome = await startWebServiceHeadless(
        api: api,
        settings: SettingsService(),
      );

      expect(outcome, isA<WebServiceStartSuccess>());
      final success = outcome as WebServiceStartSuccess;
      expect(success.status, 'running on port 1122');
      // 非 Android（Windows 测试环境）：通知权限恒视为已授予
      expect(success.notificationGranted, isTrue);
      // 非 iOS：保活不适用（非 failed）
      expect(success.keepAliveUnavailable, isFalse);
      expect(
        api.setConfigCalls.where(
          (e) => e.key == 'webService' && e.value == 'true',
        ),
        hasLength(1),
      );
    });
  });

  group('D5 备份往返（对齐参考版：自启开关随备份导出恢复）', () {
    test('collectForBackup 包含 webServiceAutoStart', () async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.webServiceAutoStart: true,
      });

      final collected = await RestoreIgnorePrefs.collectForBackup(
        const <String, bool>{},
      );

      expect(
        collected,
        containsPair(PrefKeys.webServiceAutoStart, true),
        reason: '参考版 BackupConfig.alwaysIgnoredPreferenceKeys 未收录该键，'
            '自启开关随 config.xml 导出',
      );
    });

    test('键不在任何忽略清单（任何忽略组合下都随备份往返）', () {
      expect(RestoreIgnorePrefs.alwaysIgnoreKeys, isNot(contains(PrefKeys.webServiceAutoStart)));
      expect(RestoreIgnorePrefs.backupExcludedKeys, isNot(contains(PrefKeys.webServiceAutoStart)));
      expect(RestoreIgnorePrefs.readPrefKeys, isNot(contains(PrefKeys.webServiceAutoStart)));
      expect(RestoreIgnorePrefs.themePrefKeys, isNot(contains(PrefKeys.webServiceAutoStart)));
      expect(RestoreIgnorePrefs.coverPrefKeys, isNot(contains(PrefKeys.webServiceAutoStart)));
      // 全忽略组合下仍导出（不属于任何忽略组）
      expect(
        RestoreIgnorePrefs.keyIsNotIgnore(PrefKeys.webServiceAutoStart, const {
          'readConfig': true,
          'themeConfig': true,
          'coverConfig': true,
          'themeMode': true,
          'bookshelfLayout': true,
          'showRss': true,
          'threadCount': true,
        }),
        isTrue,
      );
    });

    test('applyFromBackup 恢复开关值（true/false 均可）', () async {
      SharedPreferences.setMockInitialValues({});

      await RestoreIgnorePrefs.applyFromBackup(const {
        PrefKeys.webServiceAutoStart: true,
      }, const <String, bool>{});
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PrefKeys.webServiceAutoStart), isTrue);

      await RestoreIgnorePrefs.applyFromBackup(const {
        PrefKeys.webServiceAutoStart: false,
      }, const <String, bool>{});
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PrefKeys.webServiceAutoStart), isFalse);
    });

    test('恢复不含该键的旧备份 → 不误写（键保持缺省）', () async {
      SharedPreferences.setMockInitialValues({});

      await RestoreIgnorePrefs.applyFromBackup(const {
        'someOtherPref': 'x',
      }, const <String, bool>{});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PrefKeys.webServiceAutoStart), isNull);
    });
  });
}