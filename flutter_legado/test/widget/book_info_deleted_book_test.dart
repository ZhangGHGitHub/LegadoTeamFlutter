// [幽灵书修复 | 20261227 验收 523 报告九-1 回归] 详情页的书已被删除时，
// 不得渲染删除前的旧数据
//
// 背景：详情页 `api.getBook` 返回 null 时回退路由带入的旧 Book 对象
// （book_info_screen_load.part.dart）→ 管理页删除书后点按书架残留入口，
// 详情页按删除前旧数据完整渲染、按钮为「加书架」（点按会把已删书重新
// 插回）。修复：DB 已无记录而书架内存态仍列着这本书 → 判定为已删除，
// 提示「书籍不存在」并返回上一页。搜索/发现入口的从未在架书不在书架
// 列表，不命中该分支（保持既有兜底渲染，见其余详情页用例）。
//
// 本用例钉住：书已不存在（getBook 返回 null）且书架仍列着它时，详情页
// 不渲染旧数据、给出提示并返回上一页。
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

/// 桩页：详情页的上一页（「已返回上一页」断言对象）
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

  testWidgets('书已删除：详情页不显示旧数据，提示并返回上一页', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);

    // 路由带入的旧 Book 对象（书架残留入口点按时传入的陈旧数据）
    const stale = Book(
      bookUrl: 'book://ghost',
      name: '幽灵书',
      author: '作者甲',
      totalChapterNum: 100,
    );
    // 预载书架内存态：书架仍列着这本书（残留入口现场）
    when(() => api.getBooks()).thenAnswer((_) async => const [stale]);
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    await container.read(bookshelfNotifierProvider.notifier).refresh();
    // 数据库已无该书记录（管理页已删除）
    when(() => api.getBook(any())).thenAnswer((_) async => null);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: const _StubPage(label: 'SHELF_PREV'),
          routes: {
            AppRoutes.bookInfo: (_) => const BookInfoScreen(book: stale),
          },
        ),
      ),
    );
    Navigator.of(tester.element(find.byType(_StubPage)))
        .pushNamed(AppRoutes.bookInfo);
    await tester.pumpAndSettle();

    // 已返回上一页，且屏幕上任何位置都不再渲染旧书数据
    expect(
      find.text('SHELF_PREV'),
      findsOneWidget,
      reason: '判定书籍已删除后详情页应返回上一页',
    );
    expect(
      find.text('幽灵书'),
      findsNothing,
      reason: '已删除的书不得渲染删除前旧数据（修复前：回退路由旧对象完整渲染）',
    );
    // 「书籍不存在」提示已展示
    expect(find.text(AppStrings.bookNotExist), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}