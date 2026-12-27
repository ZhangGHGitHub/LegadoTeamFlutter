// [智能伴生分组 D3 | 2026-12-27] 分组管理页 + 书架管理页伴生分组回归
//
// 参考版依据（legado-with-MD3）：
// - `ui/main/bookshelf/GroupManageSheet.kt:131-146`：删除按钮仅
//   `groupId > 0`（或 Long.MIN_VALUE）显示 → 伴生分组（-20..-24）禁删除；
// - `ui/book/group/GroupEditSheet.kt:119`：`canSetPrivate = group == null
//   || group.groupId > 0` → 伴生分组禁设私密（我方由
//   `group_edit_dialog.dart` 同款 canSetPrivate 承担）；
// - 伴生分组成员按阅读进度判定、不走 books.group →「分配书籍」无意义
//   （参考版管理页本就没有分配动作），卡片点按 = 编辑（改名）；
// - `ui/book/manage/BookshelfManageScreen.kt:216/974-993`：批量管理
//   「移动到分组」用 `groupList.filter { groupId > 0 }` 的 GroupSelectSheet，
//   确认 → MoveBooksToGroup + clearSelection → 伴生分组不入列、负数编号
//   永不写入 books.group。
//
// 本文件钉住：
// 1. 分组管理页：伴生组卡片菜单只有「编辑」（无「分配书籍」「删除」），
//    普通组菜单三项齐全；点按伴生组卡片 = 编辑对话框且无私密开关；
//    改名（updateBookGroup 负数 id）与显隐开关（bookGroupSetShow 负数 id）
//    照常生效；计数按阅读进度成员判定（非恒 0）。
// 2. 书架管理页「移动到分组」：改用分组选择面板（group_select_sheet），
//    不列出伴生分组；确认逐本 setBookGroup(掩码) 且清空选中。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';
import 'package:flutter_legado/src/widgets/bookshelf/group_manage_sheet.dart';

import '../mocks/privacy_mock_book_api.dart';

/// 宿主页面：按钮打开分组管理面板（[分组管理面板化 | 20261227]）
class _SheetHost extends StatelessWidget {
  const _SheetHost();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const ValueKey('open-group-sheet'),
          onPressed: () => showGroupManageSheet(context),
          child: const Text('打开分组管理'),
        ),
      ),
    );
  }
}

/// 伴生分组测试替身：在 PrivacyMockBookApi（内存 books/groups 驱动）之上
/// 补齐分组写面（显隐/删除/移入分组），并记录调用入参。
class _CompanionTestApi extends PrivacyMockBookApi {
  _CompanionTestApi({super.books, super.groups});

  /// bookGroupSetShow 调用记录（groupId, show）
  final List<(int, bool)> setShowCalls = [];

  /// deleteBookGroup 调用记录（groupId）
  final List<int> deleteCalls = [];

  /// setBookGroup 调用记录（bookUrl, groupId）
  final List<(String, int)> setGroupCalls = [];

  @override
  Future<bool> bookGroupSetShow(int groupId, bool show) async {
    setShowCalls.add((groupId, show));
    final idx = groups.indexWhere((g) => g.groupId == groupId);
    if (idx < 0) return false;
    groups[idx] = groups[idx].copyWith(show: show);
    return true;
  }

  @override
  Future<void> deleteBookGroup(int groupId) async {
    deleteCalls.add(groupId);
    groups.removeWhere((g) => g.groupId == groupId);
  }

  @override
  Future<void> setBookGroup(String bookUrl, int groupId) async {
    setGroupCalls.add((bookUrl, groupId));
  }
}

/// 分组卡片定位（Card 键为 ValueKey(groupId)，此处按卡片内文本定位）
Finder _tileCard(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(Card));

Finder _tileMenuButton(String name) => find.descendant(
  of: _tileCard(name),
  // find.byType 按精确运行时类型匹配：必须写 PopupMenuButton<String>
  // （同 book_group_privacy_test.dart:62 的既有做法）
  matching: find.byType(PopupMenuButton<String>),
);

Finder _tileSwitch(String name) =>
    find.descendant(of: _tileCard(name), matching: find.byType(Switch));

/// 关闭弹出的菜单/面板（点屏幕角落 + 落定）
Future<void> _dismissOverlay(WidgetTester tester) async {
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
  });

  testWidgets('分组管理页：伴生组禁删除/禁分配、点按=编辑（无私密开关）、显隐与计数正常', (
    tester,
  ) async {
    final api = _CompanionTestApi(
      books: [
        // u-unread：进度 0/0 → 未读；u-reading：10 章读第 5 章 → 在读
        const Book(bookUrl: 'u-unread', name: '进度为零的书'),
        const Book(
          bookUrl: 'u-reading',
          name: '读到一半的书',
          totalChapterNum: 10,
          durChapterIndex: 5,
        ),
      ],
      groups: [
        const BookGroup(groupId: 1, groupName: '科幻', order: 0, show: true),
        // 伴生分组：Rust 种子默认 show=false（管理页无论显隐都列出）
        const BookGroup(
          groupId: -20,
          groupName: '在读',
          order: -30,
          show: false,
        ),
        const BookGroup(
          groupId: -21,
          groupName: '未读',
          order: -29,
          show: false,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: _SheetHost()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-group-sheet')));
    await tester.pumpAndSettle();

    // 三个分组卡片都渲染（伴生组不因 show=false 隐藏——管理面板列出全部组）
    expect(find.text('在读'), findsOneWidget);
    expect(find.text('未读'), findsOneWidget);
    expect(find.text('科幻'), findsOneWidget);

    // ── 伴生组菜单：只有「编辑」 ──
    await tester.tap(_tileMenuButton('在读'));
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    expect(
      find.text('分配书籍'),
      findsNothing,
      reason: '伴生组成员按进度判定，不提供分配（参考版管理页无分配动作）',
    );
    expect(
      find.text('删除'),
      findsNothing,
      reason: '伴生组禁删除（对齐参考版 GroupManageSheet.kt:131-146）',
    );
    await _dismissOverlay(tester);

    // ── 普通组菜单：分配/编辑/删除齐全 ──
    await tester.tap(_tileMenuButton('科幻'));
    await tester.pumpAndSettle();
    expect(find.text('分配书籍'), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await _dismissOverlay(tester);

    // ── 点按伴生组卡片 = 编辑对话框，且无「设为私密分组」开关 ──
    await tester.tap(find.text('在读'));
    await tester.pumpAndSettle();
    expect(find.text('编辑分组'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('group-private-switch')),
      findsNothing,
      reason: '伴生组禁设私密（对齐参考版 GroupEditSheet.kt:119）',
    );
    // 改名照常可用：输入新名保存 → updateBookGroup（负数 id）落库 → 列表刷新
    await tester.enterText(find.byType(TextField).first, '在追');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('在追'), findsOneWidget, reason: '伴生组改名生效');
    expect(find.text('在读'), findsNothing);
    // 取消路径不报错：私密位未被写入 true
    expect(
      api.setBookGroupPrivateCalls.where((c) => c.groupId == -20 && c.isPrivate),
      isEmpty,
      reason: '伴生组不得被设为私密',
    );

    // ── 显隐开关：伴生组走 bookGroupSetShow（负数 id 同样生效）──
    await tester.tap(_tileSwitch('未读'));
    await tester.pumpAndSettle();
    expect(api.setShowCalls, [(-21, true)]);
    expect(
      tester.widget<Switch>(_tileSwitch('未读')).value,
      isTrue,
      reason: '重载后开关反映数据库新状态',
    );

    // ── 计数按阅读进度成员判定（非恒 0）──
    // 在读=1 本（u-reading）、未读=1 本（u-unread）、科幻=0 本
    expect(find.text('1 本书'), findsNWidgets(2));
    expect(find.text('0 本书'), findsOneWidget);

    // 全程未触发删除
    expect(api.deleteCalls, isEmpty);
  });

  testWidgets('书架管理页「移动到分组」：分组选择面板不列出伴生分组，确认逐本写掩码', (
    tester,
  ) async {
    final api = _CompanionTestApi(
      books: [
        const Book(bookUrl: 'u1', name: '书一'),
        const Book(bookUrl: 'u2', name: '书二'),
      ],
      groups: [
        const BookGroup(groupId: 1, groupName: '科幻', order: 0, show: true),
        const BookGroup(
          groupId: -20,
          groupName: '在读',
          order: -30,
          show: true,
        ),
        const BookGroup(
          groupId: -21,
          groupName: '未读',
          order: -29,
          show: true,
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: BookshelfManageScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // 勾选「书一」（行首复选框；底栏未出现前唯一的 Checkbox）
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 本'), findsOneWidget);

    // 底栏「分组」→ 与书架多选同一个分组选择面板
    await tester.tap(find.widgetWithText(TextButton, '分组'));
    await tester.pumpAndSettle();
    expect(find.text('分组选择'), findsOneWidget);
    expect(find.byKey(const ValueKey('group-select-row-1')), findsOneWidget);
    // 伴生分组不入列（面板过滤 groupId > 0，负数编号永不写入 books.group）
    expect(find.byKey(const ValueKey('group-select-row--20')), findsNothing);
    expect(find.byKey(const ValueKey('group-select-row--21')), findsNothing);
    expect(find.text('在读'), findsNothing);
    expect(find.text('未读'), findsNothing);

    // 勾选「科幻」→ 确认 → 逐本 setBookGroup(url, 掩码)
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('group-select-row-1')),
        matching: find.byType(Checkbox),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('group-select-confirm')));
    await tester.pumpAndSettle();

    expect(api.setGroupCalls, [
      ('u1', 1),
    ], reason: '仅勾选的「书一」被移动，目标=科幻(1)');
    // 成功后清空选中（对齐参考版 onConfirm → clearSelection）：底栏计数消失
    expect(find.text('已选 1 本'), findsNothing);
  });
}