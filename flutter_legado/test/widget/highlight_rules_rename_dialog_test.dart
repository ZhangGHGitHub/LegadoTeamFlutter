// [2.0.521 实机验收附带修复] 高亮规则「管理分组 → 重命名」对话框行为保障
//
// 背景：旧写法在对话框返回后「延后一帧」dispose 输入控制器——退场动画
// （~150ms）远不止一帧，动画窗口内输入框一经重建仍会访问已释放控制器，
// 触发「TextEditingController was used after being disposed」断言并进一步
// 引发元素树异常（实机 debug 构建 '_dependents.isEmpty' 崩溃，验收报告
// 3.7 附带发现；与「添加网址」/「导入书单」对话框同源）。修复：对话框
// 改为自持 StatefulWidget（_RenameGroupDialog），控制器随对话框子树卸载
// 统一释放（照 auto_task_screen `_BookUpdateTaskDialog` / bookshelf_screen
// `_AddByUrlDialog` 模式）。
//
// 用例定位（独立审查意见 6，如实说明）：本用例按实机时间线逐帧推进
// （同 bookshelf_add_url_repro_test 口径），验证的是修复后行为的正确性
// ——确认/取消两条路径均不触发框架断言、重命名语义不变。注意：旧写法的
// 「延后一帧 dispose」恰好不会被本用例的推进节奏踩中（在修复前代码上本
// 用例同样通过），因此它不能作为「该缺陷已修复」的证据，价值在于防止
// 日后回归；同源缺陷的复现证据见 bookshelf_add_url_repro_test（添加网址
// 对话框，修复前失败、修复后通过）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/providers/highlight_rules/highlight_rules_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/highlight_rules_screen.dart';

import '../mocks/mocks.dart';

/// 内存高亮规则 API（列表/保存），用于重命名联动测试
class _FakeHighlightRuleApi extends MockRustApi {
  final List<HighlightRule> rules = [];

  @override
  Future<String> highlightRuleList() async =>
      jsonEncode(rules.map((rule) => rule.toJson()).toList());

  @override
  Future<int> highlightRuleSave({required String ruleJson}) async {
    final parsed = HighlightRule.fromJson(
      jsonDecode(ruleJson) as Map<String, dynamic>,
    );
    final index = rules.indexWhere((rule) => rule.id == parsed.id);
    if (index >= 0) {
      rules[index] = parsed;
    } else {
      rules.add(parsed);
    }
    return parsed.id;
  }
}

HighlightRule _rule({required int id, required String name, String? group}) {
  return HighlightRule(
    id: id,
    uuid: 'uuid-$id',
    name: name,
    pattern: 'p$id',
    group: group,
    isEnabled: true,
    sortOrder: id,
  );
}

void main() {
  late _FakeHighlightRuleApi api;

  setUp(() => api = _FakeHighlightRuleApi());

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: HighlightRulesScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 打开「更多操作 → 管理分组 → 重命名 分组A」对话框
  Future<void> openRenameDialog(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.manageGroups));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('highlight-group-rename-分组A')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('highlight-group-rename-field')),
      findsOneWidget,
      reason: '重命名对话框应已打开',
    );
  }

  /// 实机时间线推进（同 bookshelf_add_url_repro_test 口径）
  Future<void> dismissOnRealDeviceTimeline(WidgetTester tester) async {
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('分组重命名：确认走完整流程，退场动画不触发框架断言', (tester) async {
    api.rules.add(_rule(id: 1, name: 'A1', group: '分组A'));
    await pumpScreen(tester);
    await openRenameDialog(tester);

    await tester.enterText(
      find.byKey(const ValueKey('highlight-group-rename-field')),
      '分组B',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('highlight-group-rename-confirm')),
    );
    await dismissOnRealDeviceTimeline(tester);

    expect(
      api.rules.single.group,
      '分组B',
      reason: '重命名应生效（语义与修复前一致）',
    );
    expect(
      find.byKey(const ValueKey('highlight-group-rename-分组A')),
      findsNothing,
      reason: '分组管理列表应反映新分组名',
    );
  });

  testWidgets('分组重命名：取消仅拆除对话框，退场动画不触发框架断言', (tester) async {
    api.rules.add(_rule(id: 1, name: 'A1', group: '分组A'));
    await pumpScreen(tester);
    await openRenameDialog(tester);

    await tester.tap(
      find.widgetWithText(TextButton, AppStrings.cancel).hitTestable(),
    );
    await dismissOnRealDeviceTimeline(tester);

    expect(
      find.byKey(const ValueKey('highlight-group-rename-field')),
      findsNothing,
      reason: '对话框应已关闭（退场动画时间线逐帧推进，全程不得触发框架断言）',
    );
    expect(api.rules.single.group, '分组A', reason: '取消不应改动分组');
  });
}