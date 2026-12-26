// 标签分组规则管理 sheet widget 测试（批3，契约 §2.58；审核 P0-2 整改）
//
// 验证对标参考版 GroupManageSheet 内嵌 TagGroupRule 入口的对等实现：
// - 空状态提示 / 列表渲染（groupName 空白回退 pattern）
// - 添加/编辑对话框校验（groupName 必填；正则本地校验不通过仅提示不阻断，
//   UI 四项对齐第三项：执行引擎语法更宽）与保存载荷
// - 「应用归组」全量同步：成功计数/无变化/失败 snackbar 三态
// - 删除走确认对话框（明示「已建组与书籍归属保留」）
//
// sync 成功路径会触发 bookshelfNotifier.refresh（真实通知器），
// SharedPreferences 以 mock 初值兜底；getBooks/getBookGroups 未桩的
// MissingStubError 被通知器内部 catch 吸收（不影响本 sheet 断言）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/bridge/ffi.dart' show BridgeError;
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/tag_group_rules_sheet.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;

  const sampleRule = {
    'id': 1,
    'pattern': '科幻|玄幻',
    'groupName': '科幻组',
    'order': 0,
  };

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    when(() => mockApi.tagGroupRuleList()).thenAnswer((_) async => '[]');
    when(() => mockApi.tagGroupRuleSave(ruleJson: any(named: 'ruleJson')))
        .thenAnswer((_) async => 1);
    when(() => mockApi.tagGroupRuleDelete(id: any(named: 'id')))
        .thenAnswer((_) async => true);
    when(() => mockApi.tagGroupRuleSync()).thenAnswer((_) async => 0);
  });

  /// 宿主屏：按钮打开规则 sheet
  Future<void> pumpHost(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(mockApi)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showTagGroupRulesSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> pumpSheetWithRules(WidgetTester tester) async {
    when(() => mockApi.tagGroupRuleList())
        .thenAnswer((_) async => jsonEncode([sampleRule]));
    await pumpHost(tester);
  }

  testWidgets('空列表显示空状态', (tester) async {
    await pumpHost(tester);
    expect(find.text('标签分组规则'), findsOneWidget);
    expect(find.text('暂无分组规则'), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-group-rule-sync')), findsOneWidget);
    expect(find.byKey(const ValueKey('tag-group-rule-add')), findsOneWidget);
  });

  testWidgets('列表渲染 groupName/pattern', (tester) async {
    await pumpSheetWithRules(tester);
    expect(find.text('科幻组'), findsOneWidget);
    expect(find.text('科幻|玄幻'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('tag-group-rule-tile-1')),
      findsOneWidget,
    );
  });

  testWidgets('groupName 空白时回退显示 pattern', (tester) async {
    when(() => mockApi.tagGroupRuleList()).thenAnswer(
      (_) async => jsonEncode([
        {'id': 2, 'pattern': '无组名', 'groupName': '', 'order': 0},
      ]),
    );
    await pumpHost(tester);
    expect(find.text('无组名'), findsWidgets);
  });

  testWidgets('添加对话框保存传递 groupName/pattern（id=0 不写键）',
      (tester) async {
    await pumpHost(tester);

    await tester.tap(find.byKey(const ValueKey('tag-group-rule-add')));
    await tester.pumpAndSettle();
    // sheet 底部按钮与对话框标题同文案，限定到对话框内断言
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('添加分组规则'),
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField).at(0), '测试组');
    await tester.enterText(find.byType(TextField).at(1), '测试标签');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final captured = verify(
      () => mockApi.tagGroupRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['groupName'], '测试组');
    expect(saved['pattern'], '测试标签');
    expect(saved['order'], 0);
    expect(saved.containsKey('id'), isFalse, reason: '新增不写 id 键（Rust 自增）');
  });

  testWidgets('groupName 为空拒绝保存', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.byKey(const ValueKey('tag-group-rule-add')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(1), '有正则');
    await tester.tap(find.text('保存'));
    await tester.pump();

    expect(find.text('分组名称不能为空'), findsOneWidget);
    verifyNever(
      () => mockApi.tagGroupRuleSave(ruleJson: any(named: 'ruleJson')),
    );
  });

  testWidgets('本地校验不通过的正则：非阻断提示并照常保存', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.byKey(const ValueKey('tag-group-rule-add')));
    await tester.pumpAndSettle();

    // 原子组：Dart RegExp 拒绝，但执行引擎 fancy-regex 回退支持
    // （契约 §2.58 归组语义：编译失败仅 warn 跳过）——UI 四项对齐第三项
    await tester.enterText(find.byType(TextField).at(0), '有组名');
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
      () => mockApi.tagGroupRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['pattern'], '(?>科幻)', reason: '按原样保存');
  });

  testWidgets('编辑对话框保留原 id/order', (tester) async {
    await pumpSheetWithRules(tester);

    await tester.tap(find.byKey(const ValueKey('tag-group-rule-tile-1')));
    await tester.pumpAndSettle();
    expect(find.text('编辑分组规则'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), '改名组');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final captured = verify(
      () => mockApi.tagGroupRuleSave(ruleJson: captureAny(named: 'ruleJson')),
    ).captured.single as String;
    final saved = jsonDecode(captured) as Map<String, dynamic>;
    expect(saved['id'], 1);
    expect(saved['groupName'], '改名组');
    expect(saved['pattern'], '科幻|玄幻', reason: '编辑不得丢 pattern');
    expect(saved['order'], 0);
  });

  testWidgets('应用归组：有变化提示计数并调用 sync', (tester) async {
    when(() => mockApi.tagGroupRuleSync()).thenAnswer((_) async => 2);
    await pumpSheetWithRules(tester);

    await tester.tap(find.byKey(const ValueKey('tag-group-rule-sync')));
    await tester.pumpAndSettle();

    verify(() => mockApi.tagGroupRuleSync()).called(1);
    expect(find.text('已为 2 本书归组'), findsOneWidget);
  });

  testWidgets('应用归组：无变化提示', (tester) async {
    // setUp 默认 sync → 0
    await pumpSheetWithRules(tester);
    await tester.tap(find.byKey(const ValueKey('tag-group-rule-sync')));
    await tester.pumpAndSettle();
    expect(find.text('没有需要归组的书籍'), findsOneWidget);
  });

  testWidgets('应用归组：失败提示错误信息', (tester) async {
    when(() => mockApi.tagGroupRuleSync()).thenAnswer(
      (_) async => throw const BridgeError(message: 'FFI 故障'),
    );
    await pumpSheetWithRules(tester);
    await tester.tap(find.byKey(const ValueKey('tag-group-rule-sync')));
    await tester.pumpAndSettle();
    expect(find.text('操作失败: FFI 故障'), findsOneWidget);
  });

  testWidgets('删除走确认对话框并调用 tagGroupRuleDelete', (tester) async {
    await pumpSheetWithRules(tester);

    await tester.tap(
      find.byKey(const ValueKey('tag-group-rule-delete-1')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('确定删除分组规则「科幻组」吗？\n已创建的分组与书籍归属将保留。'),
      findsOneWidget,
    );
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    verify(() => mockApi.tagGroupRuleDelete(id: 1)).called(1);
  });
}