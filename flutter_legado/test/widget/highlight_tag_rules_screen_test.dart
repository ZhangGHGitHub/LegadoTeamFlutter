// 高亮标签规则管理屏 widget 测试（批3，契约 §2.57；审核 P0-2 整改）
//
// 验证对标参考版 HighlightTagRuleScreen 的对等实现：
// - 空状态提示
// - 列表渲染（displayName：title 空白回退 pattern / 正则 / 启用开关）
// - 开关切换经 highlightTagRuleSave 保存翻转后的 enabled（order/title 保真）
// - 新增 sheet 表单校验（pattern 必填；正则本地校验不通过仅提示不阻断，
//   UI 四项对齐第三项：执行引擎 fancy-regex 语法更宽）与保存载荷（id=0 不写键）
// - 编辑 sheet 保留原 id/order/pattern
// - 删除走确认对话框并调用 highlightTagRuleDelete
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/highlight_tag_rules_screen.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;

  const sampleRule = {
    'id': 1,
    'title': '热门题材',
    'pattern': '科幻|玄幻',
    'enabled': true,
    'order': 3,
  };

  setUp(() {
    mockApi = MockRustApi();
    when(() => mockApi.highlightTagRuleList()).thenAnswer((_) async => '[]');
    when(() => mockApi.highlightTagRuleSave(ruleJson: any(named: 'ruleJson')))
        .thenAnswer((_) async => 1);
    when(() => mockApi.highlightTagRuleDelete(id: any(named: 'id')))
        .thenAnswer((_) async => true);
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
        child: const MaterialApp(home: HighlightTagRulesScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpWithRules(WidgetTester tester) async {
    when(() => mockApi.highlightTagRuleList())
        .thenAnswer((_) async => jsonEncode([sampleRule]));
    await pumpScreen(tester);
  }

  testWidgets('空列表显示空状态', (tester) async {
    await pumpScreen(tester);
    expect(find.text('暂无标签规则'), findsOneWidget);
  });

  testWidgets('列表渲染 displayName/正则/开关', (tester) async {
    await pumpWithRules(tester);
    expect(find.text('热门题材'), findsOneWidget);
    expect(find.text('科幻|玄幻'), findsOneWidget);
    expect(find.byKey(const ValueKey('highlight-tag-rule-switch-1')),
        findsOneWidget);
  });

  testWidgets('title 空白时 displayName 回退 pattern', (tester) async {
    when(() => mockApi.highlightTagRuleList()).thenAnswer(
      (_) async => jsonEncode([
        {'id': 2, 'title': '   ', 'pattern': '周更', 'enabled': false, 'order': 0},
      ]),
    );
    await pumpScreen(tester);
    // title 回退 pattern：tile 标题与正则副标题均显示「周更」
    expect(find.text('周更'), findsWidgets);
    expect(
      find.byKey(const ValueKey('highlight-tag-rule-switch-2')),
      findsOneWidget,
    );
  });

  testWidgets('切换启用开关保存翻转后的 enabled 且 order/title 保真',
      (tester) async {
    await pumpWithRules(tester);

    await tester.tap(
      find.byKey(const ValueKey('highlight-tag-rule-switch-1')),
    );
    await tester.pumpAndSettle();

    final captured = verify(
      () => mockApi.highlightTagRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['enabled'], false);
    expect(saved['id'], 1);
    expect(saved['order'], 3, reason: '切换开关不得丢 order');
    expect(saved['title'], '热门题材');
  });

  testWidgets('新增 sheet 校验并保存（id=0 不写键）', (tester) async {
    await pumpScreen(tester);

    await tester.tap(find.byKey(const ValueKey('highlight-tag-rule-add')));
    await tester.pumpAndSettle();
    expect(find.text('新增标签规则'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), '测试题材');
    await tester.enterText(find.byType(TextField).at(1), '科幻');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final captured = verify(
      () => mockApi.highlightTagRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['title'], '测试题材');
    expect(saved['pattern'], '科幻');
    expect(saved['enabled'], true);
    expect(saved['order'], 0);
    expect(saved.containsKey('id'), isFalse, reason: '新增不写 id 键（Rust 自增）');
  });

  testWidgets('pattern 为空拒绝保存', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey('highlight-tag-rule-add')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), '只有标题');
    await tester.tap(find.text('保存'));
    await tester.pump();

    expect(find.text('匹配模式不能为空'), findsOneWidget);
    verifyNever(
      () => mockApi.highlightTagRuleSave(ruleJson: any(named: 'ruleJson')),
    );
  });

  testWidgets('本地校验不通过的正则：非阻断提示并照常保存', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey('highlight-tag-rule-add')));
    await tester.pumpAndSettle();

    // 原子组：Dart RegExp 拒绝（FormatException），但执行引擎 fancy-regex
    // 回退支持（regex_safe.rs compile_fancy_regex_safe：lookbehind/
    // backreference/原子组）——UI 四项对齐第三项：不再以 Dart 语法当门禁
    await tester.enterText(find.byType(TextField).at(1), '(?>科幻)');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        '正则未通过本地校验，已按原样保存；执行引擎支持更丰富语法，若规则未生效请检查写法',
      ),
      findsOneWidget,
    );
    final captured = verify(
      () => mockApi.highlightTagRuleSave(
        ruleJson: captureAny(named: 'ruleJson'),
      ),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['pattern'], '(?>科幻)', reason: '按原样保存');
  });

  testWidgets('编辑 sheet 保留原 id/order/pattern', (tester) async {
    await pumpWithRules(tester);

    await tester.tap(find.byKey(const ValueKey('highlight-tag-rule-tile-1')));
    await tester.pumpAndSettle();
    expect(find.text('编辑标签规则'), findsOneWidget);

    // 只改标题；pattern 预填原值
    await tester.enterText(find.byType(TextField).at(0), '新标题');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final captured = verify(
      () => mockApi.highlightTagRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['id'], 1);
    expect(saved['title'], '新标题');
    expect(saved['pattern'], '科幻|玄幻', reason: '编辑不得丢 pattern');
    expect(saved['order'], 3, reason: '编辑不得丢 order');
    expect(saved['enabled'], true);
  });

  testWidgets('删除走确认对话框并调用 highlightTagRuleDelete', (tester) async {
    await pumpWithRules(tester);

    await tester.tap(
      find.byKey(const ValueKey('highlight-tag-rule-delete-1')),
    );
    await tester.pumpAndSettle();

    expect(find.text('确定删除标签规则「热门题材」吗？'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    verify(() => mockApi.highlightTagRuleDelete(id: 1)).called(1);
  });

  testWidgets('删除对话框取消不调用 delete', (tester) async {
    await pumpWithRules(tester);
    await tester.tap(
      find.byKey(const ValueKey('highlight-tag-rule-delete-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    verifyNever(
      () => mockApi.highlightTagRuleDelete(id: any(named: 'id')),
    );
  });
}