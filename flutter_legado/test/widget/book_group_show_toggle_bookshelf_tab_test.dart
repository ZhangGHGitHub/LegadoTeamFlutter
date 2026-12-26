// [分组标签修复 | 20261227 验收 522 报告五 / 521 报告 3.6 回归] 分组
// 「在书架显示」状态改变后，书架页顶部分组标签必须随之更新
//
// 背景：书架页顶部分组标签来自 BookshelfNotifier._loadGroups（按 show 过滤，
// 「全部」组恒置顶）；分组管理页 _toggleShow 写 bookGroupSetShow 后只刷新
// 自己的列表、不刷新书架通知器 → 开关与数据库状态正确，但书架页标签要
// 重新进入书架页才更新。分组管理页其余变更操作（新建/编辑/删除/分配书籍）
// 均已调用 bookshelf 刷新，本修复使 _toggleShow 对齐同一做法。
//
// 本用例钉住：分组管理页关闭「在书架显示」开关并返回书架后，该分组标签
// 消失（「全部」标签保留、组内书籍仍可见）；重新打开后标签恢复。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/book_group_screen.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('分组「在书架显示」状态改变后，书架分组标签随之更新', (tester) async {
    // [设置批6a-1] 默认「隐藏空分组」开启会隐藏无书分组；本用例验证标签
    // 显隐，显式关闭该开关保持全部分组可见。列表布局渲染书名字文本。
    SharedPreferences.setMockInitialValues({
      'hideEmptyGroups': false,
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    // 模拟数据库：分组 show 状态可变
    final groups = <BookGroup>[
      const BookGroup(groupId: 1, groupName: '验收组', order: 0, show: true),
    ];
    when(() => api.getBooks()).thenAnswer(
      (_) async => const [Book(bookUrl: 'b1', name: '组内书', group: 1)],
    );
    when(() => api.getBookGroups()).thenAnswer((_) async => List.of(groups));
    when(() => api.bookGroupSetShow(any(), any())).thenAnswer((inv) async {
      final id = inv.positionalArguments[0] as int;
      final show = inv.positionalArguments[1] as bool;
      final idx = groups.indexWhere((g) => g.groupId == id);
      if (idx < 0) return false;
      groups[idx] = groups[idx].copyWith(show: show);
      return true;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            // 与书架溢出菜单「分组管理」同一路由入口
            AppRoutes.bookGroups: (_) => const BookGroupScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 书架顶部标签：全部 + 验收组
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('验收组'), findsOneWidget);

    // 进入分组管理页：关闭「在书架显示」开关
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookGroups);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    verify(() => api.bookGroupSetShow(1, false)).called(1);
    expect(groups.single.show, isFalse, reason: '数据库状态应已写入');

    // 返回书架：该分组标签随 show=false 消失（「全部」标签保留）
    Navigator.of(tester.element(find.byType(BookGroupScreen))).pop();
    await tester.pumpAndSettle();
    expect(
      find.text('验收组'),
      findsNothing,
      reason: 'show=false 后书架顶部不应再显示该分组标签（修复前：仍显示，需重进页面）',
    );
    expect(find.text('全部'), findsOneWidget);
    // 分组归属未变：书籍仍在「全部」标签下可见
    expect(find.text('组内书'), findsOneWidget);

    // 重新打开开关：标签恢复
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookGroups);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    verify(() => api.bookGroupSetShow(1, true)).called(1);
    Navigator.of(tester.element(find.byType(BookGroupScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('验收组'), findsOneWidget,
        reason: 'show=true 后书架顶部分组标签应恢复');
  });
}