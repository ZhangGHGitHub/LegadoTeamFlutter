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

/// [书架多选对齐参考版 | 2026-12-27 第二步 + 收尾] 顶栏「移入分组」→
/// GroupSelectSheet 面板回归测试（对齐参考版 BookInfoSheets.kt
/// GroupSelectSheet 109 起 + BookshelfScreen.kt 1471-1481 调用点 +
/// BookshelfViewModel.moveBooksToGroup 1050-1057）：
/// - 面板标题「分组选择」（group_select），列出 Mock 种子分组 科幻(1)/收藏(2)；
/// - 面板内「新建分组」（group_add「新建分组」）与行内「编辑」打开与
///   分组管理页**同一个**完整编辑界面（showGroupEditDialog：名称 + 封面
///   URL + 私密开关，收尾要求）；新建走现有 addBookGroup 接口；
/// - **整行可点按切换勾选**（收尾要求，对齐参考版 SelectionItemCard），
///   编辑钮单独响应；
/// - 位掩码多选：同时勾选两组 → 确认返回掩码 1|2=3，逐本
///   setBookGroup(url, 3)（替换语义，对齐参考版 replaceGroup）；
/// - 成功后**无提示**（参考版 moveBooksToGroup 仅 onError 提示
///   「更新分组失败\n…」）、清空选中但保持选择模式（参考版 onConfirm →
///   clearSelection，不退出编辑态）。
///
/// [测试隔离] 与 bookshelf_batch_mode_test.dart 同因（MockBookApi 经
/// rootBundle 惰性加载样例资产，fake-async 域内仅首个用例可靠完成），
/// 本文件只保留一个用例。
void main() {
  testWidgets('移入分组：面板整行勾选 + 复用完整编辑界面新建 → setBookGroup(掩码)',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = _CapturingMockBookApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(home: BookshelfScreen()),
      ),
    );
    final context = tester.element(find.byType(BookshelfScreen));
    final container = ProviderScope.containerOf(context);
    addTearDown(container.dispose);
    // Notifier build() 的微任务 + 异步加载：连续 pump 落定
    await tester.pump();
    await tester.pump();
    await tester.pump();

    final notifier = container.read(bookshelfNotifierProvider.notifier);
    final state = container.read(bookshelfNotifierProvider);
    // 样例数据：01、02 为未分组在线书（group=0）
    final url01 = state.books.firstWhere((b) => b.name == '示例书籍 01').bookUrl;
    final url02 = state.books.firstWhere((b) => b.name == '示例书籍 02').bookUrl;

    notifier.toggleBatchMode();
    await tester.pumpAndSettle();
    notifier.toggleSelect(url01);
    notifier.toggleSelect(url02);
    await tester.pumpAndSettle();
    expect(find.text('已选2本 · 共10本'), findsOneWidget);

    // 顶栏「移入分组」（参考版图标 Bookmarks，tooltip=移入分组）→ 面板
    await tester.tap(find.byIcon(Icons.bookmarks));
    await tester.pumpAndSettle();
    expect(find.text('分组选择'), findsOneWidget, reason: '面板标题=group_select');
    // Mock 种子分组：科幻=1、收藏=2（按行级 ValueKey 定位，避免与
    // 分组 Tab/书卡标签中的同名文本混淆）
    final scifiRow = find.byKey(const ValueKey('group-select-row-1'));
    final favoriteCheck = _rowCheck(2);
    expect(scifiRow, findsOneWidget);
    expect(favoriteCheck, findsOneWidget);

    // 面板内「新建分组」：复用分组管理页同一个完整编辑界面
    // （名称 + 封面 URL + 设为私密开关），保存后新行入列
    await tester.tap(find.byKey(const ValueKey('group-select-add')));
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsOneWidget, reason: '新建对话框标题');
    expect(
      find.byKey(const ValueKey('group-private-switch')),
      findsOneWidget,
      reason: '完整编辑界面 = 分组管理页同款（含私密开关）',
    );
    // 对话框含名称与封面两个输入框（名称在前）
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).first, '测试组');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('测试组'), findsOneWidget, reason: '新建分组行入列');
    expect(api.addedGroupNames, ['测试组']);

    // 行内「编辑」钮：打开同一编辑界面（标题=编辑分组），取消不改动
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('group-select-row-2')),
        matching: find.byIcon(Icons.edit),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑分组'), findsOneWidget, reason: '编辑对话框标题');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('编辑分组'), findsNothing);

    // 整行点按切换勾选（收尾要求）：点「科幻」行主体（非勾选框）→ 选中
    await tester.tap(
      find.descendant(of: scifiRow, matching: find.text('科幻')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<Checkbox>(
        find.descendant(of: scifiRow, matching: find.byType(Checkbox)),
      ).value,
      isTrue,
      reason: '整行点按 = 切换勾选（对齐参考版 SelectionItemCard）',
    );
    // 勾选框照常切换：收藏(2)
    await tester.tap(favoriteCheck);
    await tester.pumpAndSettle();

    // 位掩码多选：科幻(1)+收藏(2) → 确认返回 3
    await tester.tap(find.byKey(const ValueKey('group-select-confirm')));
    await tester.pumpAndSettle();

    // 逐本透传掩码（setBookGroup 替换语义：直接写入 1|2=3）
    expect(api.groupCalls, [(url01, 3), (url02, 3)]);
    // 成功后无提示（参考版 moveBooksToGroup 仅 onError 提示）
    expect(find.textContaining('已移动'), findsNothing);
    // 清空选中但保持选择模式（参考版 onConfirm → clearSelection）
    expect(find.text('已选0本 · 共10本'), findsOneWidget);
    expect(find.byTooltip('取消选择'), findsOneWidget,
        reason: '编辑态仍在（未退出选择模式）');
  });
}

/// 面板行内勾选框定位（行级 ValueKey 为 `group-select-row-<groupId>`）
Finder _rowCheck(int groupId) => find.descendant(
  of: find.byKey(ValueKey('group-select-row-$groupId')),
  matching: find.byType(Checkbox),
);

/// 捕获 setBookGroup / addBookGroup 入参的 Mock 子类（其余行为沿用
/// MockBookApi 样例数据）
class _CapturingMockBookApi extends MockBookApi {
  final List<(String, int)> groupCalls = [];
  final List<String> addedGroupNames = [];

  @override
  Future<void> setBookGroup(String bookUrl, int groupId) async {
    groupCalls.add((bookUrl, groupId));
    await super.setBookGroup(bookUrl, groupId);
  }

  @override
  Future<BookGroup> addBookGroup(BookGroup group) async {
    addedGroupNames.add(group.groupName);
    return super.addBookGroup(group);
  }
}