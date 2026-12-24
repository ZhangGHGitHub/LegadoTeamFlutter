/// AutoTaskNotifier 单元测试
///
/// 覆盖：
/// - AutoTask 模型：fromJson/toJson/copyWith/taskTypeLabel/_defaultScript
/// - AutoTaskNotifier：loadTasks/createTask/toggleTask/deleteTask/runNow（纯 FFI）
/// - FFI 方法：buildBookUpdateTask/updateCronBatch/normalizeScript 等
///
/// [体检 §二.7] REST 降级路径已删除（legado-server 未接线，指向 127.0.0.1:8080
/// 永远失败且错误被吞），Notifier 为纯 FFI + 失败可见；FFI 缺失（rustApi=null）
/// 分支断言错误可见。
library;
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:flutter_legado/src/providers/auto_task/auto_task_notifier.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(() {
    registerFallbacks();
  });

  List<Map<String, dynamic>> makeTaskList({int count = 2, String idStart = '1'}) {
    return List.generate(
      count,
      (i) => {
        'id': '$idStart${i + 1}',
        'name': 'Task${i + 1}',
        'taskType': i == 0 ? 'backup' : 'refreshToc',
        'cron': '0 * * * *',
      },
    );
  }

  /// FFI 缺失分支容器（rustApi 覆盖为 null，对齐生产 FFI 初始化失败场景）
  ProviderContainer nullApiContainer() {
    final c = ProviderContainer(overrides: [
      autoTaskRustApiProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  /// FFI 容器（MockRustApi 打桩）
  ProviderContainer ffiContainer(MockRustApi rustApi) {
    final c = ProviderContainer(overrides: [
      autoTaskRustApiProvider.overrideWithValue(rustApi),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  AutoTaskState readState(ProviderContainer c) =>
      c.read(autoTaskNotifierProvider);
  AutoTaskNotifier readNotifier(ProviderContainer c) =>
      c.read(autoTaskNotifierProvider.notifier);

  // ═══════════════════════════════════════════════════════════
  // AutoTask 模型测试（纯逻辑）
  // ═══════════════════════════════════════════════════════════

  group('AutoTask 模型', () {
    test('fromJson 解析标准 Dart 风格字段', () {
      final json = {
        'id': 't1',
        'name': 'Refresh TOC',
        'taskType': 'refreshToc',
        'cron': '0 0 3 * * *',
        'isEnabled': true,
        'lastRunAt': '2025-01-01 03:00:00',
        'lastResult': 'Success',
      };
      final task = AutoTask.fromJson(json);

      expect(task.id, equals('t1'));
      expect(task.name, equals('Refresh TOC'));
      expect(task.taskType, equals('refreshToc'));
      expect(task.cron, equals('0 0 3 * * *'));
      expect(task.isEnabled, isTrue);
      expect(task.lastRunAt, equals('2025-01-01 03:00:00'));
      expect(task.lastResult, equals('Success'));
    });

    test('fromJson 兼容服务端 enable/comment 字段', () {
      final json = {
        'id': 't2',
        'name': 'Update Sources',
        'comment': 'updateSources',
        'cron': '0 0 4 * * *',
        'enable': false,
      };
      final task = AutoTask.fromJson(json);

      expect(task.id, equals('t2'));
      expect(task.taskType, equals('updateSources'));
      expect(task.isEnabled, isFalse);
    });

    test('fromJson lastRunAt 为毫秒时间戳时格式化', () {
      final millis = DateTime(2025, 1, 15, 8, 30, 0).millisecondsSinceEpoch;
      final json = {
        'id': 't3',
        'name': 'Backup',
        'taskType': 'backup',
        'cron': '0 0 2 * * *',
        'lastRunAt': millis,
      };
      final task = AutoTask.fromJson(json);
      expect(task.lastRunAt, equals('2025-01-15 08:30:00'));
    });

    test('toJson 输出服务端兼容格式', () {
      const task = AutoTask(
        id: 't1', name: 'Refresh', taskType: 'refreshToc',
        cron: '0 0 * * *', isEnabled: true,
      );
      final json = task.toJson();
      expect(json['enable'], isTrue);
      expect(json['comment'], equals('refreshToc'));
      expect(json['script'], equals('refreshToc()'));
    });

    test('toJson 保留已保存 script', () {
      const savedScript = '({"bookUrl":"http://a.com","generatedBy":"bookUpdate"})';
      final task = AutoTask.fromJson({
        'id': 't2',
        'name': 'Book Update',
        'comment': 'refreshToc',
        'cron': '0 */6 * * *',
        'script': savedScript,
      });
      expect(task.toJson()['script'], equals(savedScript));
    });

    test('taskTypeLabel 返回中文标签', () {
      expect(const AutoTask(id: '', name: '', taskType: 'refreshToc', cron: '').taskTypeLabel, equals('刷新目录'));
      expect(const AutoTask(id: '', name: '', taskType: 'updateSources', cron: '').taskTypeLabel, equals('更新书源'));
      expect(const AutoTask(id: '', name: '', taskType: 'backup', cron: '').taskTypeLabel, equals('自动备份'));
    });
  });

  // ═══════════════════════════════════════════════════════════
  // AutoTaskNotifier 测试（纯 FFI + 失败可见）
  // ═══════════════════════════════════════════════════════════

  group('AutoTaskNotifier 初始状态', () {
    test('初始任务列表为空', () {
      final c = ffiContainer(MockRustApi());
      expect(readState(c).tasks, isEmpty);
      expect(readState(c).isLoading, isFalse);
      expect(readState(c).error, isNull);
    });
  });

  group('AutoTaskNotifier loadTasks', () {
    test('FFI 成功加载任务列表', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules())
          .thenAnswer((_) async => makeTaskList(count: 2));
      final c = ffiContainer(mockApi);

      await readNotifier(c).loadTasks();

      expect(readState(c).tasks.length, equals(2));
      expect(readState(c).tasks[0].name, equals('Task1'));
      expect(readState(c).isLoading, isFalse);
      expect(readState(c).error, isNull);
    });

    test('FFI 失败时错误可见', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules())
          .thenThrow(Exception('FFI list failed'));
      final c = ffiContainer(mockApi);

      await readNotifier(c).loadTasks();
      expect(readState(c).tasks, isEmpty);
      expect(readState(c).error, contains('加载任务失败'));
    });

    test('FFI 缺失（rustApi=null）时错误可见', () async {
      final c = nullApiContainer();

      await readNotifier(c).loadTasks();
      expect(readState(c).tasks, isEmpty);
      expect(readState(c).error, contains('FFI 不可用'));
    });

    test('silent 模式不触发 loading 状态', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => []);
      final c = ffiContainer(mockApi);
      var sawLoading = false;
      c.listen(autoTaskNotifierProvider, (prev, next) {
        if (next.isLoading) sawLoading = true;
      });

      await readNotifier(c).loadTasks(silent: true);
      expect(sawLoading, isFalse);
    });
  });

  group('AutoTaskNotifier createTask', () {
    test('创建成功后静默刷新', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskCreateRule(ruleJson: any(named: 'ruleJson')))
          .thenAnswer((_) async => 'ok');
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
            {
              'id': '1',
              'name': 'New Task',
              'comment': 'backup',
              'cron': '',
              'script': 'backup()',
            },
          ]);
      final c = ffiContainer(mockApi);

      const task = AutoTask(id: '1', name: 'New Task', taskType: 'backup', cron: '');
      await readNotifier(c).createTask(task);

      expect(readState(c).error, isNull);
      expect(readState(c).tasks.length, equals(1));
    });

    test('创建失败时设置错误', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskCreateRule(ruleJson: any(named: 'ruleJson')))
          .thenThrow(Exception('FFI create failed'));
      final c = ffiContainer(mockApi);

      const task = AutoTask(id: '1', name: 'Fail', taskType: '', cron: '');
      await readNotifier(c).createTask(task);

      expect(readState(c).error, contains('创建任务失败'));
    });
  });

  group('AutoTaskNotifier toggleTask', () {
    test('乐观更新成功后刷新', () async {
      final mockApi = MockRustApi();
      // idStart='' 使 id 为 '1'/'2'（FFI 路径按 id firstWhere 定位任务）
      when(() => mockApi.autoTaskListRules())
          .thenAnswer((_) async => makeTaskList(idStart: ''));
      when(() => mockApi.autoTaskUpdateRule(ruleJson: any(named: 'ruleJson')))
          .thenAnswer((_) async => {});
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();

      await readNotifier(c).toggleTask('1', false);
      expect(readState(c).error, isNull);
    });

    test('更新失败时回滚', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules())
          .thenAnswer((_) async => makeTaskList(idStart: ''));
      when(() => mockApi.autoTaskUpdateRule(ruleJson: any(named: 'ruleJson')))
          .thenThrow(Exception('FFI update failed'));
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();

      await readNotifier(c).toggleTask('1', false);

      expect(readState(c).tasks[0].isEnabled, isTrue);
      expect(readState(c).error, contains('更新任务失败'));
    });
  });

  group('AutoTaskNotifier deleteTask', () {
    test('删除成功后刷新', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskDeleteRule(id: any(named: 'id')))
          .thenAnswer((_) async => {});
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => []);
      final c = ffiContainer(mockApi);

      await readNotifier(c).deleteTask('1');
      expect(readState(c).error, isNull);
    });

    test('删除失败时设置错误', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskDeleteRule(id: any(named: 'id')))
          .thenThrow(Exception('FFI delete failed'));
      final c = ffiContainer(mockApi);

      await readNotifier(c).deleteTask('1');
      expect(readState(c).error, contains('删除任务失败'));
    });
  });

  group('AutoTaskNotifier runNow', () {
    // [R53] 内置类型均为占位实现（恒 false），真实成功只剩自定义 JS 任务；
    // 本用例用 Custom 脚本验证成功路径的字段映射。
    test('FFI 执行成功：lastResult 存脚本返回文本，lastLog 存 details', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
            {
              'id': 't1',
              'name': 'Task',
              'cron': '',
              'script': '1 + 1',
            },
          ]);
      when(() => mockApi.autoTaskExecuteWithId(
            protocolJson: any(named: 'protocolJson'),
            taskId: any(named: 'taskId'),
          )).thenAnswer((_) async => {
            'task_id': 't1',
            'success': true,
            'message': '2',
            'duration_ms': 12,
            'details': '[OK] Elapsed: 12ms\n- 2',
          });
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();

      await readNotifier(c).runNow('t1');

      final task = readState(c).tasks.first;
      expect(task.lastResult, equals('2'));
      expect(task.lastError, isNull);
      expect(task.lastLog, equals('[OK] Elapsed: 12ms\n- 2'));
      expect(task.lastSuccess, isTrue);
      expect(task.lastRunAt, isNotNull);
    });

    test('FFI 返回失败（success=false）：lastError 存错误文本，lastResult 置空',
        () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
            {'id': 't1', 'name': 'Task', 'taskType': 'refreshToc', 'cron': ''},
          ]);
      when(() => mockApi.autoTaskExecuteWithId(
            protocolJson: any(named: 'protocolJson'),
            taskId: any(named: 'taskId'),
          )).thenAnswer((_) async => {
            'task_id': 't1',
            'success': false,
            'message': '刷新目录缺少 bookUrl 参数',
            'duration_ms': 1,
            'details': '[FAIL] Elapsed: 1ms\n- 刷新目录缺少 bookUrl 参数',
          });
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();

      await readNotifier(c).runNow('t1');

      final task = readState(c).tasks.first;
      expect(task.lastResult, isNull);
      expect(task.lastError, equals('刷新目录缺少 bookUrl 参数'));
      expect(task.lastLog,
          equals('[FAIL] Elapsed: 1ms\n- 刷新目录缺少 bookUrl 参数'));
      expect(task.lastSuccess, isFalse);
      // 失败信息落到任务本体，不写全局 error
      expect(readState(c).error, isNull);
    });

    // [R53] 内置类型（除 Custom 外）当前均为占位实现：Rust 返回
    // success=false + 中文未实现说明。验证 R48 回退链把该说明原样展示为失败，
    // 不再出现「显示成功但实际什么都没做」的假成功。
    test('R53 内置类型占位实现：未实现说明按失败展示且可见', () async {
      const cases = <String, String>{
        'refreshToc':
            '刷新目录尚未实现：当前仅自定义 JS 任务会真实执行（未刷新目录：http://book/1）',
        'cacheChapters':
            '缓存新增章节尚未实现：当前仅自定义 JS 任务会真实执行（未缓存任何章节：http://book/1）',
        'updateSources':
            '更新书源尚未实现：当前仅自定义 JS 任务会真实执行（未更新任何书源）',
        'backup': '备份尚未实现：当前仅自定义 JS 任务会真实执行（未写入任何备份文件）',
      };
      for (final entry in cases.entries) {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {
                'id': 't1',
                'name': 'Task',
                'taskType': entry.key,
                'cron': '',
              },
            ]);
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((_) async => {
              'task_id': 't1',
              'success': false,
              'message': entry.value,
              'duration_ms': 0,
              'details': '[FAIL] Elapsed: 0ms\n- ${entry.value}',
            });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        final task = readState(c).tasks.first;
        expect(task.lastSuccess, isFalse, reason: entry.key);
        expect(task.lastResult, isNull, reason: entry.key);
        expect(task.lastError, equals(entry.value), reason: entry.key);
        expect(task.lastLog, startsWith('[FAIL]'), reason: entry.key);
        // runResultText 优先取 lastLog（`[FAIL] … - 未实现说明`），用户可见
        expect(task.runResultText, contains('尚未实现'), reason: entry.key);
        expect(readState(c).error, isNull, reason: entry.key);
      }
    });

    test('成功后清除上次失败状态；空返回文本回退成功文案', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
            {
              'id': 't1',
              'name': 'Task',
              'taskType': 'backup',
              'cron': '',
              'lastResult': null,
              'lastError': '上次错误',
              'lastLog': '[FAIL] Elapsed: 1ms\n- 上次错误',
            },
          ]);
      when(() => mockApi.autoTaskExecuteWithId(
            protocolJson: any(named: 'protocolJson'),
            taskId: any(named: 'taskId'),
          )).thenAnswer((_) async => {
            'task_id': 't1',
            'success': true,
            'message': '',
            'duration_ms': 2,
            'details': '',
          });
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();
      expect(readState(c).tasks.first.lastError, equals('上次错误'));

      await readNotifier(c).runNow('t1');

      final task = readState(c).tasks.first;
      expect(task.lastResult, isNull);
      expect(task.lastError, isNull);
      expect(task.lastLog, isNull);
      expect(task.lastSuccess, isTrue);
      // 三字段皆空时按 lastSuccess 回退（不把本地化文案存进 lastResult）
      expect(task.runResultText, equals('成功'));
    });

    test('FFI 执行失败时错误可见', () async {
      final mockApi = MockRustApi();
      when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
            {'id': 't1', 'name': 'Task', 'taskType': 'backup', 'cron': ''},
          ]);
      when(() => mockApi.autoTaskExecuteWithId(
            protocolJson: any(named: 'protocolJson'),
            taskId: any(named: 'taskId'),
          )).thenThrow(Exception('FFI execute failed'));
      final c = ffiContainer(mockApi);
      await readNotifier(c).loadTasks();

      await readNotifier(c).runNow('t1');
      expect(readState(c).error, contains('运行任务失败'));
    });

    group('R52 协议组包（camelCase → Rust PascalCase）', () {
      test('内置类型传 PascalCase action，不再把 taskType 当 action', () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {
                'id': 't1',
                'name': 'Task',
                'taskType': 'refreshToc',
                'cron': '',
              },
            ]);
        String? captured;
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((invocation) async {
          captured = invocation.namedArguments[#protocolJson] as String;
          return {'success': true, 'message': 'ok'};
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        expect(
          jsonDecode(captured!),
          equals({'action': 'RefreshToc', 'params': <String, dynamic>{}}),
        );
        expect(readState(c).tasks.first.lastSuccess, isTrue);
      });

      test('书籍更新任务（comment 为空）从 script 取 refreshToc + bookUrl',
          () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {
                'id': 'book_update:abc',
                'name': '更新测试书',
                'cron': '0 */6 * * *',
                'script': '({"type":"refreshToc","bookUrl":"http://book/1"})',
              },
            ]);
        String? captured;
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((invocation) async {
          captured = invocation.namedArguments[#protocolJson] as String;
          return {'success': true, 'message': 'ok'};
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('book_update:abc');

        expect(
          jsonDecode(captured!),
          equals({
            'action': 'RefreshToc',
            'params': {'bookUrl': 'http://book/1'},
          }),
        );
      });

      test('无法组包：不调用 FFI，失败信息落在任务本体且不写全局 error',
          () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {'id': 't1', 'name': 'Task', 'cron': ''},
            ]);
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        verifyNever(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            ));
        final task = readState(c).tasks.first;
        expect(task.lastSuccess, isFalse);
        expect(task.lastError, contains('不支持的任务类型'));
        expect(task.lastLog, startsWith('[FAIL]'));
        expect(readState(c).error, isNull);
      });
    });

    // ═══════════════════════════════════════════════════════════
    // R51：运行结果写回 DB（方案 B，经 autoTaskFindRuleById + autoTaskUpdateRule）
    // ═══════════════════════════════════════════════════════════
    group('R51 运行结果落库', () {
      test('成功：基于 DB 最新行回写四列，保留并发编辑字段', () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {
                'id': 't1',
                'name': '旧名字',
                'enable': true,
                'comment': 'backup',
                'cron': '0 * * * *',
              },
            ]);
        // DB 最新行（运行期间用户已编辑 name/cron/script）
        when(() => mockApi.autoTaskFindRuleById(id: 't1')).thenAnswer(
          (_) async => {
            'id': 't1',
            'name': '并发编辑后的名字',
            'enable': true,
            'cron': '*/5 * * * *',
            'comment': 'backup',
            'script': 'print(2)',
            'header': '{"a":"b"}',
            'customOrder': 7,
            'enabledCookieJar': true,
            'lastRunAt': 1000,
            'lastResult': '旧结果',
            'lastError': '旧错误',
            'lastLog': '旧日志',
          },
        );
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((_) async => {
          'task_id': 't1',
          'success': true,
          'message': '2',
          'duration_ms': 12,
          'details': '[OK] Elapsed: 12ms\n- 2',
        });
        String? written;
        when(() => mockApi.autoTaskUpdateRule(
              ruleJson: any(named: 'ruleJson'),
            )).thenAnswer((inv) async {
          written = inv.namedArguments[#ruleJson] as String;
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        expect(written, isNotNull);
        final json = jsonDecode(written!) as Map<String, dynamic>;
        // 并发编辑字段保留（来自最新 DB 行而非内存旧快照）
        expect(json['name'], equals('并发编辑后的名字'));
        expect(json['cron'], equals('*/5 * * * *'));
        expect(json['script'], equals('print(2)'));
        expect(json['header'], equals('{"a":"b"}'));
        expect(json['customOrder'], equals(7));
        // 运行态四列：成功清 lastError，写 lastResult/lastLog/lastRunAt(ms)
        expect(json['lastRunAt'], isA<int>());
        expect(json['lastRunAt'], greaterThan(1000));
        expect(json['lastResult'], equals('2'));
        expect(json.containsKey('lastError'), isFalse);
        expect(json['lastLog'], equals('[OK] Elapsed: 12ms\n- 2'));
        expect(json.containsKey('lastSuccess'), isFalse);
        // 内存态同步
        final task = readState(c).tasks.first;
        expect(task.lastSuccess, isTrue);
        expect(task.lastResult, equals('2'));
        expect(readState(c).error, isNull);
      });

      test('失败：lastError 写 message，lastResult 清空，lastLog 写 details',
          () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {
                'id': 't1',
                'name': 'Task',
                'taskType': 'refreshToc',
                'cron': '',
              },
            ]);
        when(() => mockApi.autoTaskFindRuleById(id: 't1')).thenAnswer(
          (_) async => {
            'id': 't1',
            'name': 'Task',
            'enable': true,
            'cron': '',
            'comment': 'refreshToc',
            'lastRunAt': 1000,
            'lastResult': '上次成功结果',
          },
        );
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((_) async => {
          'task_id': 't1',
          'success': false,
          'message': '刷新目录缺少 bookUrl 参数',
          'details': '[FAIL] Elapsed: 1ms\n- 刷新目录缺少 bookUrl 参数',
        });
        String? written;
        when(() => mockApi.autoTaskUpdateRule(
              ruleJson: any(named: 'ruleJson'),
            )).thenAnswer((inv) async {
          written = inv.namedArguments[#ruleJson] as String;
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        final json = jsonDecode(written!) as Map<String, dynamic>;
        expect(json['lastError'], equals('刷新目录缺少 bookUrl 参数'));
        expect(json.containsKey('lastResult'), isFalse);
        expect(
          json['lastLog'],
          equals('[FAIL] Elapsed: 1ms\n- 刷新目录缺少 bookUrl 参数'),
        );
        expect(json['lastRunAt'], isA<int>());
        expect(readState(c).error, isNull);
      });

      test('写库失败（best-effort）：不吞执行结果、不写全局 error', () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {'id': 't1', 'name': 'Task', 'taskType': 'backup', 'cron': ''},
            ]);
        when(() => mockApi.autoTaskFindRuleById(id: 't1'))
            .thenThrow(Exception('FFI find failed'));
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((_) async => {
          'task_id': 't1',
          'success': false,
          'message': '未实现',
          'details': '[FAIL] Elapsed: 0ms\n- 未实现',
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        final task = readState(c).tasks.first;
        expect(task.lastSuccess, isFalse);
        expect(task.lastError, equals('未实现'));
        expect(readState(c).error, isNull);
      });

      test('任务运行期间被删除：findRuleById 为 null 时不写库', () async {
        final mockApi = MockRustApi();
        when(() => mockApi.autoTaskListRules()).thenAnswer((_) async => [
              {'id': 't1', 'name': 'Task', 'taskType': 'backup', 'cron': ''},
            ]);
        when(() => mockApi.autoTaskFindRuleById(id: 't1'))
            .thenAnswer((_) async => null);
        when(() => mockApi.autoTaskExecuteWithId(
              protocolJson: any(named: 'protocolJson'),
              taskId: any(named: 'taskId'),
            )).thenAnswer((_) async => {
          'success': true,
          'message': 'ok',
          'details': '',
        });
        final c = ffiContainer(mockApi);
        await readNotifier(c).loadTasks();

        await readNotifier(c).runNow('t1');

        verifyNever(() => mockApi.autoTaskUpdateRule(
              ruleJson: any(named: 'ruleJson'),
            ));
        expect(readState(c).tasks.first.lastSuccess, isTrue);
        expect(readState(c).error, isNull);
      });
    });
  });

  group('AutoTaskNotifier FFI 专属方法', () {
    late MockRustApi mockApi;
    late ProviderContainer container;

    setUp(() {
      mockApi = MockRustApi();
      container = ffiContainer(mockApi);
    });

    test('buildBookUpdateTask 成功', () async {
      final expected = {'id': 'new', 'name': 'Update Task'};
      when(() => mockApi.autoTaskBuildBookUpdateTask(
            bookUrl: any(named: 'bookUrl'),
            bookName: any(named: 'bookName'),
            bookAuthor: any(named: 'bookAuthor'),
            name: any(named: 'name'),
          )).thenAnswer((_) async => expected);

      final result = await readNotifier(container).buildBookUpdateTask(
        bookUrl: 'http://book.com', bookName: 'TestBook',
        bookAuthor: 'Author', name: 'Update',
      );
      expect(result, equals(expected));
    });

    test('buildBookUpdateTask 无 rustApi 返回 null', () async {
      final result = await readNotifier(nullApiContainer()).buildBookUpdateTask(
        bookUrl: '', bookName: '', bookAuthor: '', name: '',
      );
      expect(result, isNull);
    });

    test('normalizeScript 成功', () async {
      when(() => mockApi.autoTaskNormalizeScript(script: any(named: 'script')))
          .thenAnswer((_) async => 'cleaned()');

      final result = await readNotifier(container).normalizeScript('@js:cleaned()');
      expect(result, equals('cleaned()'));
    });

    test('nextDueAt 成功', () async {
      when(() => mockApi.autoTaskNextDueAt(
            cron: any(named: 'cron'),
            fromMs: any(named: 'fromMs'),
          )).thenAnswer((_) async => 1735689600000);

      final result = await readNotifier(container).nextDueAt(cron: '0 0 3 * * *');
      expect(result, equals(1735689600000));
    });

    test('findBookUpdateTask list 失败时 fallback 保留 script', () async {
      const bookScript =
          '({"type":"refreshToc","bookUrl":"http://book/1","bookName":"测试书",'
          '"bookAuthor":"作者A","generatedBy":"bookUpdate"})';
      final expected = {'id': 'book_update:abc', 'name': '更新', 'script': bookScript};

      // list 失败 → 退化为 state.tasks 序列化（fromJson 保留 script）
      when(() => mockApi.autoTaskListRules()).thenThrow(Exception('FFI list failed'));
      final c = ffiContainer(mockApi);
      final seeded = AutoTask.fromJson({
        'id': 'book_update:abc',
        'name': '更新',
        'comment': 'refreshToc',
        'cron': '0 */6 * * *',
        'script': bookScript,
      });
      readNotifier(c).state =
          readNotifier(c).state.copyWith(tasks: [seeded]);

      when(() => mockApi.autoTaskFindBookUpdateTask(
            tasksJson: any(named: 'tasksJson'),
            bookUrl: any(named: 'bookUrl'),
            bookName: any(named: 'bookName'),
            bookAuthor: any(named: 'bookAuthor'),
          )).thenAnswer((invocation) async {
        final tasksJson = invocation.namedArguments[#tasksJson] as String;
        final list = jsonDecode(tasksJson) as List;
        expect(list.length, equals(1));
        expect(list[0]['script'], equals(bookScript));
        return expected;
      });

      final result = await readNotifier(c).findBookUpdateTask(
        bookUrl: 'http://book/1',
        bookName: '测试书',
        bookAuthor: '作者A',
      );
      expect(result, equals(expected));
    });
  });
}
