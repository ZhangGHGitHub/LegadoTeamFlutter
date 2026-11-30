// R49 D1：定时任务列表行必须显示失败原因（不能只剩 `[FAIL] Elapsed: 0ms`）
// — full-stack-engineer
//
// 背景（2.0.516 实机）：Rust `details` = `[FAIL] Elapsed: 0ms\n- 更新书源
// 尚未实现：…`；列表 `maxLines: 2` 下，`上次运行: … · [FAIL] Elapsed: 0ms`
// 已占满两行，硬换行把真正原因推到第 3 行，被省略号截断。
//
// 本用例同时断言：
// 1. 行文本不再保留 `Elapsed: Xms` 头部，原因紧跟 `[FAIL]` 标签；
// 2. 按列表行真实约束宽度排版，失败原因落在前 2 行（maxLines 可见范围）内。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/auto_task_screen.dart';
import 'package:flutter_legado/src/services/book_api.dart';

class _MockApi extends Mock implements BookApi {}

const _failureReason =
    '更新书源尚未实现：当前仅自定义 JS 任务会真实执行（未更新任何书源）';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('列表行显示失败原因（不再只剩 [FAIL] Elapsed: 0ms）', (tester) async {
    final api = _MockApi();
    when(() => api.autoTaskListRules()).thenAnswer(
      (_) async => [
        <String, dynamic>{
          'id': 'd1-row',
          'name': 'QA_R52',
          'comment': 'updateSources',
          'cron': '0 8 * * *',
          'enable': true,
          'lastRunAt': 1790000000000,
          'lastLog': '[FAIL] Elapsed: 0ms\n- $_failureReason',
          'lastError': _failureReason,
        },
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: AutoTaskScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final rowFinder = find.textContaining('上次运行:');
    expect(rowFinder, findsOneWidget, reason: '任务行必须展示上次运行结果');

    final row = tester.widget<Text>(rowFinder);
    expect(row.maxLines, 2, reason: '列表行仍限 2 行，不撑高行高');
    expect(
      row.data,
      isNot(contains('Elapsed')),
      reason: 'details 的 `Elapsed: Xms` 头部必须折叠，原因才能紧跟状态标签',
    );
    expect(
      row.data,
      isNot(contains('\n')),
      reason: 'details 的硬换行必须折叠，否则原因被推到第 3 行（maxLines 之外）',
    );
    expect(
      row.data,
      contains('尚未实现'),
      reason: '行文本必须包含失败原因关键词（不能只剩 [FAIL] Elapsed）',
    );
    // 实机 360dp 宽、bodySmall(12sp) 下每行约 30 字符：前缀（含 `上次运行:`
    // 与时间）已在第 1 行，原因关键词起点 < 60 即落在第 2 行可见范围内。
    expect(
      row.data!.indexOf('尚未实现'),
      lessThan(60),
      reason: '失败原因必须落在列表行前 2 行内，而不是被省略号截断',
    );
  });
}
