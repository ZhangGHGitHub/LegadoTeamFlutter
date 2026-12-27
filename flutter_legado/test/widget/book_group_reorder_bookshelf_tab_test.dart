// [分组标签修复 | 20261227 回归] 分组拖拽重排后，书架页顶部分组标签
// 顺序必须随之更新
//
// 背景：书架顶部分组标签由 BookshelfNotifier._loadGroups 按分组 order
// 升序生成（「全部」合成组 order=-10 恒置顶）；分组管理页 _persistOrder
// 拖拽重排后只更新自己的列表、不刷新书架通知器 → 书架页标签顺序要
// 重新进入书架页才更新。修复对齐同页 _toggleShow/_deleteGroup 的既有
// 做法：持久化新顺序后调用 bookshelfNotifierProvider.notifier.refresh()。
//
// 本用例钉住：分组管理页把「甲组」拖到「乙组」之后并返回书架，书架
// 顶部分组标签顺序变为 全部 → 乙组 → 甲组（新 order 已持久化）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/widgets/bookshelf/group_manage_sheet.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('分组拖拽重排后，书架分组标签顺序随之更新', (tester) async {
    // [设置批6a-1] 默认「隐藏空分组」开启会隐藏无书分组；本用例验证标签
    // 顺序，显式关闭该开关保持全部分组可见。列表布局渲染书名字文本。
    SharedPreferences.setMockInitialValues({
      'hideEmptyGroups': false,
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    // 模拟数据库：分组 order 可变
    final groups = <BookGroup>[
      const BookGroup(groupId: 1, groupName: '甲组', order: 0, show: true),
      const BookGroup(groupId: 2, groupName: '乙组', order: 1, show: true),
    ];
    when(() => api.getBooks()).thenAnswer(
      (_) async => const [
        Book(bookUrl: 'b1', name: '书一', group: 1),
        Book(bookUrl: 'b2', name: '书二', group: 2),
      ],
    );
    when(() => api.getBookGroups()).thenAnswer((_) async => List.of(groups));
    when(() => api.updateBookGroup(any())).thenAnswer((inv) async {
      final updated = inv.positionalArguments[0] as BookGroup;
      final idx = groups.indexWhere((g) => g.groupId == updated.groupId);
      if (idx >= 0) groups[idx] = updated;
    });

    // 书架顶部标签为横向 TabBar：顺序以水平位置（dx）断言
    double tabX(String name) => tester.getTopLeft(find.text(name)).dx;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 书架顶部标签顺序（order 升序）：全部 → 甲组 → 乙组
    expect(
      tabX('甲组'),
      lessThan(tabX('乙组')),
      reason: '初始顺序：甲组(order=0) 排在 乙组(order=1) 之前',
    );

    // [分组管理面板化 | 20261227] 打开分组管理底部面板（默认「按排序」
    // 模式，支持拖拽）：把甲组拖到乙组之下
    showGroupManageSheet(tester.element(find.byType(BookshelfScreen)));
    await tester.pumpAndSettle();
    // 长按起手拖拽（参考版 longPressDraggableHandle 语义，
    // GroupManageSheet.kt:321-328）：先按住等待长按认可，再移动
    final handles = find.byType(LongPressDraggable<BookGroup>);
    expect(handles, findsNWidgets(2));
    final delta =
        tester.getCenter(handles.last) - tester.getCenter(handles.first);
    final gesture = await tester.startGesture(tester.getCenter(handles.first));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(delta);
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    // 新顺序已持久化：甲组 order=1、乙组 order=0
    expect(
      groups.firstWhere((g) => g.groupId == 1).order,
      1,
      reason: '拖拽后甲组 order 应写为 1',
    );
    expect(
      groups.firstWhere((g) => g.groupId == 2).order,
      0,
      reason: '拖拽后乙组 order 应写为 0',
    );

    // 关闭面板（点遮罩）：标签顺序随新 order 更新（修复前：仍旧序，需重进页面）
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(
      tabX('乙组'),
      lessThan(tabX('甲组')),
      reason: '重排后书架顶部分组标签顺序应为 全部 → 乙组 → 甲组',
    );
    // 分组归属未变：书籍仍可见
    expect(find.text('书一'), findsOneWidget);
    expect(find.text('书二'), findsOneWidget);
  });
}