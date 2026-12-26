// [同步修复 | 20261227 回归] 发现页批量把书加入书架后，书架页必须
// 立即显示这些书
//
// 背景：发现页「批量加书架」（_addLoadedBooksToShelf → importBooks）
// 改变了书架内容，但修复前只提示成功数量、不刷新书架通知器 → 新加的
// 书在书架页面上看不到，直到下次书架刷新。修复：importBooks 成功后调用
// bookshelfNotifierProvider.notifier.refresh()（沿用分组管理/书架管理页
// 的既有做法）。
//
// 本用例钉住：发现页加载两本书并批量加书架、返回书架后，两本书都显示
// 在书架列表中。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/screens/explore_show_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('发现页批量加书架后，书架页显示这些书', (tester) async {
    // [设置批6a-1] 列表布局：书架书籍行渲染书名字文本（断言对象）
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    // 模拟数据库：初始为空书架；importBooks 把发现页的书加入
    final db = <Book>[];
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    const found = [
      SearchBook(
        bookUrl: 'https://src.com/book/a',
        name: '发现书甲',
        author: '作者甲',
        origin: 'https://src.com',
        originName: '测试源',
      ),
      SearchBook(
        bookUrl: 'https://src.com/book/b',
        name: '发现书乙',
        author: '作者乙',
        origin: 'https://src.com',
        originName: '测试源',
      ),
    ];
    when(() => api.exploreFetchBooks(any(), any(), any()))
        .thenAnswer((_) async => found);
    when(() => api.importBooks(any())).thenAnswer((_) async {
      // 对齐 Rust RoomImporter 判重语义：把发现页两本书加入数据库
      db.addAll(
        found.map(
          (b) => Book(
            bookUrl: b.bookUrl,
            name: b.name,
            author: b.author,
            origin: b.origin,
            originName: b.originName,
          ),
        ),
      );
      return found.length;
    });

    final args = ExploreShowArgs(
      source: const BookSource(
        bookSourceUrl: 'https://src.com',
        bookSourceName: '测试源',
      ),
      categoryName: '玄幻',
      categoryUrl: 'https://src.com/explore/xuanhuan',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            // 与发现页分类入口同一路由
            AppRoutes.exploreShow: (_) => ExploreShowScreen(args: args),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 初始书架为空
    expect(find.text('发现书甲'), findsNothing);

    // 进入发现页（自动抓取分类书籍）→ 点顶栏「批量加书架」
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.exploreShow, arguments: args);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(AppStrings.addToBookshelf));
    await tester.pumpAndSettle();

    expect(
      db.map((b) => b.bookUrl),
      containsAll(['https://src.com/book/a', 'https://src.com/book/b']),
      reason: '批量加书架应已持久化到数据库侧',
    );
    verify(() => api.importBooks(any())).called(1);

    // 返回书架页：两本书立即可见（修复前：书架通知器未刷新，看不到）
    Navigator.of(tester.element(find.byType(ExploreShowScreen))).pop();
    await tester.pumpAndSettle();
    expect(
      find.text('发现书甲'),
      findsOneWidget,
      reason: '批量加书架后书架页应立即显示新书（修复前：需下次刷新）',
    );
    expect(find.text('发现书乙'), findsOneWidget);
  });
}