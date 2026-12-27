// [幽灵书修复 | 20261227 验收 523 报告九-1 回归] 书架管理页删除书籍后，
// 书架页必须显示最新内容
//
// 背景：书架页（BookshelfNotifier）与管理页（BookshelfManageNotifier）各持
// 一份独立数据；管理页删除后只重拉自己的列表，书架侧不知情 → 返回书架页
// 仍渲染已删除的书（「幽灵书籍」），切标签页不自愈，点击还能打开详情页按
// 删除前旧数据渲染；仅重启应用后恢复。修复：管理页做改变书架内容的操作
// （删除/移动分组/置顶/批量换源/单本删除）后调用
// bookshelfNotifierProvider.notifier.refresh()（沿用分组管理页的既有做法）。
//
// 本文件钉住两条删除路径：① 底栏批量勾选删除；② 行内单本删除。管理页
// 删除并返回书架后，该书不再显示在书架上，其余书籍不受影响。
//
// [验收 2.0.528 | 20261227] 单本删除契约更新：行内单本删除改走批量 API
// BookApi.deleteBooks（透传「删除源文件」设置，行为钉住见
// bookshelf_manage_delete_original_test.dart），用例②相应改为记录型
// deleteBooks stub；「删除后书架刷新」的幽灵书断言保持不变。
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
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/book_api.dart'
    show DeleteBooksResult;

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('管理页删除书籍后，书架页不再显示该书', (tester) async {
    // [设置批6a-1] 列表布局：书籍行渲染书名字文本（断言对象）
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    // 模拟数据库：书籍可变，deleteBook 移除记录（getBooks 返回副本）
    final db = <Book>[
      const Book(bookUrl: 'book://ghost', name: '幽灵书', author: '作者甲'),
      const Book(bookUrl: 'book://keep', name: '留下的书', author: '作者乙'),
    ];
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.deleteBook(any())).thenAnswer((inv) async {
      final url = inv.positionalArguments[0] as String;
      db.removeWhere((b) => b.bookUrl == url);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            // 与书架「更多 → 书架管理」菜单同一路由入口
            AppRoutes.bookshelfManage: (_) => const BookshelfManageScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('幽灵书'), findsOneWidget);
    expect(find.text('留下的书'), findsOneWidget);

    // 进入书架管理页
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();

    // 勾选「幽灵书」（首行）→ 底栏「删除」→ 对话框确认
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, AppStrings.delete));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.delete),
          )
          .hitTestable(),
    );
    await tester.pumpAndSettle();

    expect(
      db.map((b) => b.bookUrl),
      ['book://keep'],
      reason: '删除应已持久化到数据库侧',
    );

    // 返回书架页：已删的书不再显示，其余书不受影响
    Navigator.of(tester.element(find.byType(BookshelfManageScreen))).pop();
    await tester.pumpAndSettle();
    expect(
      find.text('幽灵书'),
      findsNothing,
      reason: '管理页删除后书架页不得再渲染幽灵书籍（修复前：仍显示）',
    );
    expect(find.text('留下的书'), findsOneWidget);
    verify(() => api.deleteBook('book://ghost')).called(1);
  });

  testWidgets('管理页单本删除书籍后，书架页不再显示该书', (tester) async {
    // [设置批6a-1] 列表布局：书籍行渲染书名字文本（断言对象）
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    // 模拟数据库：书籍可变（getBooks 返回副本）
    final db = <Book>[
      const Book(bookUrl: 'book://ghost', name: '幽灵书', author: '作者甲'),
      const Book(bookUrl: 'book://keep', name: '留下的书', author: '作者乙'),
    ];
    // [验收 2.0.528 | 20261227] 单本删除改走批量 API deleteBooks：用记录型
    // 子类直接操作模拟数据库并捕获入参（mocktail 对被子类覆写的方法不走
    // noSuchMethod、无法 verify，故以记录字段断言调用契约）
    final api = _GhostDbMockRustApi(db);
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            // 与书架「更多 → 书架管理」菜单同一路由入口
            AppRoutes.bookshelfManage: (_) => const BookshelfManageScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('幽灵书'), findsOneWidget);

    // 进入书架管理页：点「幽灵书」行的行内删除按钮（对标原版 item 内
    // tv_delete）→ 对话框确认
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(AppStrings.delete).first);
    await tester.pumpAndSettle();
    // 对话框应点名待删的书（确认删的是「幽灵书」）
    expect(
      find.text(AppStrings.confirmDeleteBookNamed('幽灵书')),
      findsOneWidget,
    );
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.delete),
          )
          .hitTestable(),
    );
    await tester.pumpAndSettle();

    expect(
      db.map((b) => b.bookUrl),
      ['book://keep'],
      reason: '单本删除应已持久化到数据库侧',
    );

    // 返回书架页：已删的书不再显示，其余书不受影响
    Navigator.of(tester.element(find.byType(BookshelfManageScreen))).pop();
    await tester.pumpAndSettle();
    expect(
      find.text('幽灵书'),
      findsNothing,
      reason: '单本删除后书架页不得再渲染该书（修复前：仍显示）',
    );
    expect(find.text('留下的书'), findsOneWidget);
    expect(
      api.recordedDeleteBatches,
      [
        ['book://ghost'],
      ],
      reason: '单本删除应复用批量 API deleteBooks 且只传该书 bookUrl',
    );
    expect(
      api.lastDeleteOriginal,
      isFalse,
      reason: '幽灵书未勾选「删除源文件」，应透传 deleteOriginal=false',
    );

    // 删除成功提示（已删除 1 本书籍）的自动消失计时器需排空，
    // 避免测试结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}

/// 单本删除记录型 MockRustApi 子类：deleteBooks 直接操作模拟数据库并记录
/// 入参（其余方法沿用 mocktail stub）。
class _GhostDbMockRustApi extends MockRustApi {
  _GhostDbMockRustApi(this.db);

  final List<Book> db;
  final recordedDeleteBatches = <List<String>>[];
  bool? lastDeleteOriginal;

  @override
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  }) async {
    recordedDeleteBatches.add(List<String>.of(bookUrls));
    lastDeleteOriginal = deleteOriginal;
    var deleted = 0;
    for (final url in bookUrls) {
      final existed = db.any((b) => b.bookUrl == url);
      db.removeWhere((b) => b.bookUrl == url);
      if (existed) deleted++;
    }
    return DeleteBooksResult(
      deleted: deleted,
      missing: bookUrls.length - deleted,
    );
  }
}
