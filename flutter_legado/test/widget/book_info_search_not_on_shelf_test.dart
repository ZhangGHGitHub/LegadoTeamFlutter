// [同步修复 | 20261227 防误伤回归] 从搜索结果进入一本尚未加入书架的
// 在线书详情页时，不得触发「书籍不存在」判定
//
// 背景：详情页新增了两个「书籍不存在」终端分支——① DB 无记录且书架
// 内存态仍列着该书（已删除，book_info_screen_load.part.dart）；② 纯 url
// 深链入口且 DB 无记录（bookUrl String 兼容分支）。搜索/发现入口的书
// 带 Book 对象进入且不在书架列表，两个分支都必须不命中：页面应正常
// 渲染路由带入的书名/作者（既有兜底行为），不提示、不自动返回。
//
// 本用例钉住：预载书架态（不含目标书）+ getBook 返回 null（未落库）时，
// 详情页照常渲染在线书信息，无「书籍不存在」提示，且停留在详情页。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/book_info_screen.dart';

import '../mocks/mocks.dart';

/// 桩页：详情页的上一页（「未返回上一页」断言对象）
class _StubPage extends StatelessWidget {
  final String label;
  const _StubPage({required this.label});

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: Text(label));
  }
}

void main() {
  setUpAll(registerFallbacks);

  testWidgets('搜索进入未在架的书：不提示不存在、不自动返回', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);

    // 搜索结果带入的在线书瘦壳（不在书架：书架列表只有别的书）
    const online = Book(
      bookUrl: 'https://src.com/book/x',
      name: '在线书',
      author: '搜索作者',
      origin: 'https://src.com',
      originName: '测试源',
    );
    // 预载书架内存态：不含目标书 → 「仍列在书架」判定不命中
    when(() => api.getBooks()).thenAnswer(
      (_) async => const [Book(bookUrl: 'book://other', name: '另一本')],
    );
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    await container.read(bookshelfNotifierProvider.notifier).refresh();
    // 该书尚未落库（搜索入口未阅读过）：DB 无记录
    when(() => api.getBook(any())).thenAnswer((_) async => null);
    when(() => api.getChapters(any())).thenAnswer((_) async => []);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: const _StubPage(label: 'SEARCH_PREV'),
          routes: {
            AppRoutes.bookInfo: (_) => const BookInfoScreen(book: online),
          },
        ),
      ),
    );
    Navigator.of(tester.element(find.byType(_StubPage)))
        .pushNamed(AppRoutes.bookInfo);
    await tester.pumpAndSettle();

    // 正常渲染搜索带入的书信息（既有兜底行为，不得被新分支拦截）
    expect(find.text('在线书'), findsWidgets);
    // 不出现「书籍不存在」提示
    expect(
      find.text(AppStrings.bookNotExist),
      findsNothing,
      reason: '未在架的在线书不是已删除的书，不得提示不存在',
    );
    // 停留在详情页，没有自动返回上一页
    expect(
      find.text('SEARCH_PREV'),
      findsNothing,
      reason: '未在架的在线书不应触发自动返回',
    );
    expect(tester.takeException(), isNull);
  });
}