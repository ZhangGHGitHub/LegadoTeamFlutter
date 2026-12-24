/// AutoTaskScheduler 运行结果落库测试（R51 方案 B）
///
/// 验证调度触发的执行结果：
/// - 经 `autoTaskFindRuleById` 取最新行 + `autoTaskUpdateRule` 写回 DB
/// - 保留非运行态字段（name/cron/script/customOrder）
/// - 写库成功后调用 `onRunStatePersisted` 回调让列表可见
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:flutter_legado/src/services/auto_task_scheduler.dart';

import '../mocks/mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbacks();
  });

  setUp(() {
    AutoTaskScheduler.instance.debugReset();
  });

  tearDown(() {
    AutoTaskScheduler.instance.debugReset();
  });

  testWidgets('调度执行后写回 DB 并触发列表刷新回调', (tester) async {
    final mockApi = MockRustApi();
    final now = DateTime.now().millisecondsSinceEpoch;
    final stored = <String, dynamic>{
      'id': 't1',
      'name': '定时自定义任务',
      'enable': true,
      'cron': '0 * * * *',
      'comment': 'refreshToc',
      'script': '1 + 1',
      'customOrder': 3,
      'lastRunAt': now - 2 * 3600 * 1000,
    };
    var updateCount = 0;
    var refreshCalls = 0;

    when(() => mockApi.getConfig('autoTaskService'))
        .thenAnswer((_) async => 'true');
    when(() => mockApi.autoTaskListRules())
        .thenAnswer((_) async => [Map<String, dynamic>.from(stored)]);
    when(() => mockApi.autoTaskFindRuleById(id: 't1'))
        .thenAnswer((_) async => Map<String, dynamic>.from(stored));
    when(() => mockApi.autoTaskExecuteWithId(
          protocolJson: any(named: 'protocolJson'),
          taskId: 't1',
        )).thenAnswer((_) async => {
          'task_id': 't1',
          'success': false,
          'message': '刷新目录尚未实现',
          'duration_ms': 0,
          'details': '[FAIL] Elapsed: 0ms\n- 刷新目录尚未实现',
        });
    when(() => mockApi.autoTaskUpdateRule(
          ruleJson: any(named: 'ruleJson'),
        )).thenAnswer((inv) async {
      updateCount++;
      final json =
          jsonDecode(inv.namedArguments[#ruleJson] as String)
              as Map<String, dynamic>;
      stored
        ..clear()
        ..addAll(json);
    });
    when(() => mockApi.autoTaskNextDueAt(
          cron: any(named: 'cron'),
          fromMs: any(named: 'fromMs'),
        )).thenAnswer((inv) async {
      final from = inv.namedArguments[#fromMs] as int;
      return from + 3600000;
    });

    AutoTaskScheduler.instance.attach(
      mockApi,
      onRunStatePersisted: () async {
        refreshCalls++;
      },
    );

    // attach 内部 refresh 为异步链：首次 lastRunAt 已过期 → 立即到期 Timer(0)
    // → _onTimer 执行批次 → 写库 → 回调 → refresh(afterBatch:true) 挂 1h Timer
    for (var i = 0; i < 30 && refreshCalls == 0; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    AutoTaskScheduler.instance.debugReset();

    expect(updateCount, equals(1));
    expect(refreshCalls, equals(1));
    // 运行态四列
    expect(stored['lastRunAt'], isA<int>());
    expect(stored['lastRunAt'], greaterThan(now - 1000));
    expect(stored['lastError'], equals('刷新目录尚未实现'));
    expect(
      stored['lastLog'],
      equals('[FAIL] Elapsed: 0ms\n- 刷新目录尚未实现'),
    );
    expect(stored.containsKey('lastResult'), isFalse);
    // 非运行态字段保留
    expect(stored['name'], equals('定时自定义任务'));
    expect(stored['cron'], equals('0 * * * *'));
    expect(stored['script'], equals('1 + 1'));
    expect(stored['customOrder'], equals(3));
  });

  testWidgets('写库失败时回调不触发、调度不崩', (tester) async {
    final mockApi = MockRustApi();
    final now = DateTime.now().millisecondsSinceEpoch;
    final stored = <String, dynamic>{
      'id': 't1',
      'name': '定时任务',
      'enable': true,
      'cron': '0 * * * *',
      'comment': 'backup',
      'script': 'backup()',
      'lastRunAt': now - 2 * 3600 * 1000,
    };
    var refreshCalls = 0;

    when(() => mockApi.getConfig('autoTaskService'))
        .thenAnswer((_) async => 'true');
    when(() => mockApi.autoTaskListRules())
        .thenAnswer((_) async => [Map<String, dynamic>.from(stored)]);
    when(() => mockApi.autoTaskFindRuleById(id: 't1'))
        .thenThrow(Exception('FFI find failed'));
    when(() => mockApi.autoTaskExecuteWithId(
          protocolJson: any(named: 'protocolJson'),
          taskId: 't1',
        )).thenAnswer((_) async => {
          'success': true,
          'message': 'ok',
          'details': '',
        });
    when(() => mockApi.autoTaskNextDueAt(
          cron: any(named: 'cron'),
          fromMs: any(named: 'fromMs'),
        )).thenAnswer((inv) async {
      final from = inv.namedArguments[#fromMs] as int;
      return from + 3600000;
    });

    AutoTaskScheduler.instance.attach(
      mockApi,
      onRunStatePersisted: () async {
        refreshCalls++;
      },
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    AutoTaskScheduler.instance.debugReset();

    expect(refreshCalls, equals(0));
    verify(() => mockApi.autoTaskExecuteWithId(
          protocolJson: any(named: 'protocolJson'),
          taskId: 't1',
        )).called(1);
  });
}
