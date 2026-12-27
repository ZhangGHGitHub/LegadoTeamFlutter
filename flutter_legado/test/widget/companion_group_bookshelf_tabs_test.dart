// [智能伴生分组 D3 | 2026-12-27] 书架页签：伴生分组显示端到端回归
//
// 参考版依据（legado-with-MD3）：
// - `AppDatabase.kt` onOpen 种子：五行 show=0（默认隐藏）；用户在分组管理页
//   打开显示后出现在书架页签；
// - `BookshelfViewModel.groupsFlow = flowShow() ORDER BY "order" ASC`：
//   伴生组（order -30..-26）排在「全部」（order -10）之前；
// - `BookshelfScreen.kt:828` 页签标题 = `group.groupName`（无后缀逻辑）；
// - 组内书籍 = `BookDao.kt` 进度 SQL（经 `booksInGroup` 伴生分支）。
//
// 本文件钉住：
// 1. show=true 的伴生分组以页签出现，且按 order 排在「全部」之前；
// 2. 默认选中第一个页签（在读），页签内书籍按阅读进度过滤；
// 3. 切换到「未读」页签后书籍列表随之切换。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/privacy_mock_book_api.dart';

void main() {
  testWidgets('书架页：伴生分组页签按 order 排在「全部」前，页签内按进度过滤', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = PrivacyMockBookApi(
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
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    // Notifier build() 的微任务 + 异步加载：连续 pump 落定（对齐
    // bookshelf_move_group_test.dart 的既有做法）
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();

    // 页签顺序：在读(-30) < 未读(-29) < 全部(-10)（对齐参考版
    // flowShow ORDER BY "order" ASC：伴生组早于「全部」）
    final tabBar = find.byType(TabBar);
    final readingX = tester.getTopLeft(
      find.descendant(of: tabBar, matching: find.text('在读')),
    ).dx;
    final unreadX = tester.getTopLeft(
      find.descendant(of: tabBar, matching: find.text('未读')),
    ).dx;
    final allX = tester.getTopLeft(
      find.descendant(of: tabBar, matching: find.text('全部')),
    ).dx;
    expect(readingX, lessThan(unreadX), reason: '伴生组按 order 排序');
    expect(unreadX, lessThan(allX), reason: '伴生组(-29)排在「全部」(-10)之前');

    // 默认选中第一个页签（在读）：页签内书籍 = 进度匹配书
    expect(find.text('读到一半的书'), findsOneWidget);
    expect(find.text('进度为零的书'), findsNothing);

    // 切到「未读」页签：书籍列表随之切换
    await tester.tap(
      find.descendant(of: tabBar, matching: find.text('未读')),
    );
    await tester.pumpAndSettle();
    expect(find.text('进度为零的书'), findsOneWidget);
    expect(find.text('读到一半的书'), findsNothing);
  });

  testWidgets('书架页：伴生分组默认隐藏（种子 show=false）时不出现页签', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = PrivacyMockBookApi(
      books: [
        const Book(bookUrl: 'u-unread', name: '进度为零的书'),
      ],
      groups: [
        // Rust 种子默认 show=false（R5：默认隐藏）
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
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();

    // 仅合成「全部」一组 → 无多组页签（hasGroupTabs=false），书籍照常展示
    expect(find.text('在读'), findsNothing);
    expect(find.text('未读'), findsNothing);
    expect(find.text('进度为零的书'), findsOneWidget);
  });
}