import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// [书架多选对齐参考版 | 2026-12-27 审查修复] 无可用分组时分组选择面板
/// 行为回归测试（对齐参考版 GroupSelectSheet：面板照常打开，用户可直接
/// 在面板里新建第一个分组）：
/// - 没有任何分组（getBookGroups 返回空）时点击顶栏「移入分组」，面板
///   **照常打开**（不再只弹「暂无可用分组」提示）；
/// - 列表区域显示简短空状态「暂无分组」，头部「新建分组」按钮保留可用；
/// - 面板内新建分组成功后新行入列，勾选 + 确认 → 逐本 setBookGroup(掩码)，
///   成功静默、清空选中但保持编辑态。
///
/// [测试隔离] 与其他书架 widget 用例同因（MockBookApi 经 rootBundle 惰性
/// 加载样例资产，fake-async 域内仅首个用例可靠完成），本文件只保留一个
/// 用例。
void main() {
  testWidgets('无分组时面板照常打开：空状态 + 面板内新建第一个分组',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _EmptyGroupMockBookApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(home: BookshelfScreen()),
      ),
    );
    final context = tester.element(find.byType(BookshelfScreen));
    final container = ProviderScope.containerOf(context);
    addTearDown(container.dispose);
    await tester.pump();
    await tester.pump();
    await tester.pump();

    final notifier = container.read(bookshelfNotifierProvider.notifier);
    final state = container.read(bookshelfNotifierProvider);
    final url01 = state.books.firstWhere((b) => b.name == '示例书籍 01').bookUrl;

    notifier.toggleBatchMode();
    await tester.pumpAndSettle();
    notifier.toggleSelect(url01);
    await tester.pumpAndSettle();

    // 无任何分组：面板照常打开（审查修复前只弹提示不打开）
    await tester.tap(find.byIcon(Icons.bookmarks));
    await tester.pumpAndSettle();
    expect(find.text('分组选择'), findsOneWidget, reason: '面板标题');
    expect(find.text('暂无分组'), findsOneWidget, reason: '列表区域空状态提示');
    expect(
      find.byKey(const ValueKey('group-select-add')),
      findsOneWidget,
      reason: '「新建分组」按钮保留可用',
    );

    // 面板内新建第一个分组（复用分组管理页完整编辑界面）
    await tester.tap(find.byKey(const ValueKey('group-select-add')));
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsOneWidget, reason: '新建对话框标题');
    await tester.enterText(find.byType(TextField).first, '第一个组');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    // 新建分组行入列（按行级 ValueKey 限定：保存后书架通知器刷新，
    // 分组 Tab 栏也会新增同名「第一个组」标签，不能按全局文本找）
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('group-select-row-1')),
        matching: find.text('第一个组'),
      ),
      findsOneWidget,
      reason: '新建分组行入列',
    );
    expect(api.addedGroupNames, ['第一个组']);

    // 整行点按勾选 → 确认返回掩码 1 → 逐本 setBookGroup
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('group-select-row-1')),
        matching: find.text('第一个组'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-select-confirm')));
    await tester.pumpAndSettle();

    expect(api.groupCalls, [(url01, 1)]);
    // 成功静默、清空选中但保持编辑态（与有分组路径同语义）
    expect(find.textContaining('已移动'), findsNothing);
    expect(find.text('已选0本 · 共10本'), findsOneWidget);
    expect(find.byTooltip('取消选择'), findsOneWidget);
  });
}

/// 分组存储为空的 Mock 子类（其余书籍行为沿用 MockBookApi 样例数据）：
/// getBookGroups 初始返回空列表；addBookGroup 落进本存储并返回（groupId=1）
class _EmptyGroupMockBookApi extends MockBookApi {
  final List<BookGroup> _groups = [];
  final List<String> addedGroupNames = [];
  final List<(String, int)> groupCalls = [];

  @override
  Future<List<BookGroup>> getBookGroups() async => List.from(_groups);

  @override
  Future<BookGroup> addBookGroup(BookGroup group) async {
    addedGroupNames.add(group.groupName);
    final created = BookGroup(
      groupId: 1,
      groupName: group.groupName,
      cover: group.cover,
      order: group.order,
    );
    _groups.add(created);
    return created;
  }

  @override
  Future<void> setBookGroup(String bookUrl, int groupId) async {
    groupCalls.add((bookUrl, groupId));
    await super.setBookGroup(bookUrl, groupId);
  }
}