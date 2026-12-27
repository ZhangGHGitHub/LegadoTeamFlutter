// [2.0.528 验收 8.3 复现 | 20261227] 书架管理页必须显示刚导入的本地书
//
// 背景（docs/DEVICE_ACCEPTANCE_20261227_2.0.528.md §8.3）：通过「用阅读
// 打开」导入一本本地 txt 书后，书架「全部」分组与选择模式均正常显示该
// 书，但打开「书架管理」页后列表里没有这本书。
//
// 本测试钉住设备链路：书架页（BookshelfNotifier）经 DeepLink 导入回调
// `importLocalBook` 把新书写入数据库并加入内存态 → 进入书架管理页
// （BookshelfManageNotifier.load 重新从 BookApi.getBooks 拉取）→ 管理页
// 列表必须同时显示原有书籍与刚导入的本地书。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('「用阅读打开」导入的本地书在书架管理页可见', (tester) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    // 模拟 Rust 数据库：getBooks 返回库内全部书籍（可变副本）
    final db = <Book>[
      const Book(
        bookUrl: 'http://127.0.0.1:18931/book/1.html',
        name: '书一',
        author: '作者甲',
        origin: 'http://127.0.0.1:18931',
        bookType: BookType.text,
      ),
    ];
    // 「用阅读打开」导入的本地 txt 书（对齐设备验收 F2 数据形态：
    // origin=loc_book、type=0x1000 本地位、bookUrl=导入副本绝对路径）
    const localBook = Book(
      bookUrl:
          '/data/user/0/io.legado.flutter_legado/files/external_import/QA-F2-Test.txt',
      name: 'QA-F2-Test',
      origin: 'loc_book',
      originName: 'QA-F2-Test.txt',
      bookType: BookType.local,
    );
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.importLocalBook(any())).thenAnswer((invocation) async {
      // 对齐 Rust `import_local_book`：先落库，再返回书籍实体
      db.add(localBook);
      return localBook;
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

    // DeepLink「用阅读打开」链路（app.dart 注入的导入回调）：
    // bookshelfNotifierProvider.notifier.importLocalBook(path)
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
      listen: false,
    );
    await container
        .read(bookshelfNotifierProvider.notifier)
        .importLocalBook('/sdcard/Download/QA-F2-Test.txt');
    await tester.pumpAndSettle();

    // 基线行为（验收报告）：书架「全部」分组显示该书
    expect(
      find.descendant(
        of: find.byType(BookshelfScreen),
        matching: find.text('QA-F2-Test'),
      ),
      findsOneWidget,
      reason: '书架「全部」分组应显示刚导入的本地书',
    );

    // 进入书架管理页：同一本书必须出现在管理列表里
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('书一'),
      ),
      findsOneWidget,
      reason: '管理页应显示原有书籍',
    );
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('QA-F2-Test'),
      ),
      findsOneWidget,
      reason: '书架管理页必须显示刚导入的本地书（修复前：列表缺失该书）',
    );
  });

  testWidgets('重开书架管理页（先打开过、导入后再进入）仍显示新导入本地书',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    final db = <Book>[
      const Book(
        bookUrl: 'http://127.0.0.1:18931/book/1.html',
        name: '书一',
        author: '作者甲',
        origin: 'http://127.0.0.1:18931',
        bookType: BookType.text,
      ),
    ];
    const localBook = Book(
      bookUrl:
          '/data/user/0/io.legado.flutter_legado/files/external_import/QA-F2-Test.txt',
      name: 'QA-F2-Test',
      origin: 'loc_book',
      originName: 'QA-F2-Test.txt',
      bookType: BookType.local,
    );
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.importLocalBook(any())).thenAnswer((invocation) async {
      db.add(localBook);
      return localBook;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            AppRoutes.bookshelfManage: (_) => const BookshelfManageScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 第一次进入管理页（此时尚未导入本地书）：只有书一
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('书一'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('QA-F2-Test'),
      ),
      findsNothing,
    );
    // 返回书架
    Navigator.of(tester.element(find.byType(BookshelfManageScreen))).pop();
    await tester.pumpAndSettle();

    // 「用阅读打开」导入本地书
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
      listen: false,
    );
    await container
        .read(bookshelfNotifierProvider.notifier)
        .importLocalBook('/sdcard/Download/QA-F2-Test.txt');
    await tester.pumpAndSettle();

    // 再次进入管理页：必须显示新导入的本地书（修复前：沿用陈旧副本缺失该书）
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('书一'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('QA-F2-Test'),
      ),
      findsOneWidget,
      reason: '重开管理页必须重新拉取数据源，显示新导入的本地书',
    );
  });

  testWidgets('管理页停留在导航栈期间书架导入新书，管理页应同步显示',
      (tester) async {
    // 验收 2.0.528 §8.3 的真实复现路径：「用阅读打开」经 DeepLink 导入时，
    // 书架通知器把新书写入内存态并跳转详情页；若此刻书架管理页已在导航栈
    // 中（未被销毁重建），管理页不会感知书架侧数据变化 → 返回管理页仍显示
    // 陈旧副本、缺失刚导入的本地书。本用例钉住：书架书籍列表变化后，管理
    // 页必须重新拉取数据源。
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = MockRustApi();
    final db = <Book>[
      const Book(
        bookUrl: 'http://127.0.0.1:18931/book/1.html',
        name: '书一',
        author: '作者甲',
        origin: 'http://127.0.0.1:18931',
        bookType: BookType.text,
      ),
    ];
    const localBook = Book(
      bookUrl:
          '/data/user/0/io.legado.flutter_legado/files/external_import/QA-F2-Test.txt',
      name: 'QA-F2-Test',
      origin: 'loc_book',
      originName: 'QA-F2-Test.txt',
      bookType: BookType.local,
    );
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.importLocalBook(any())).thenAnswer((invocation) async {
      db.add(localBook);
      return localBook;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: const BookshelfScreen(),
          routes: {
            AppRoutes.bookshelfManage: (_) => const BookshelfManageScreen(),
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 先取容器引用（此时书架页为顶层路由，未被不透明路由覆盖）
    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
      listen: false,
    );

    // 进入书架管理页并停留（不返回）：此时列表只有书一
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('书一'),
      ),
      findsOneWidget,
    );

    // 「用阅读打开」导入链路（app.dart 注入的导入回调）在管理页停留期间发生
    await container
        .read(bookshelfNotifierProvider.notifier)
        .importLocalBook('/sdcard/Download/QA-F2-Test.txt');
    await tester.pumpAndSettle();

    // 管理页必须感知书架侧变化并显示新导入的本地书
    // （修复前：管理页停留在陈旧副本，列表缺失该书）
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('书一'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(BookshelfManageScreen),
        matching: find.text('QA-F2-Test'),
      ),
      findsOneWidget,
      reason: '书架导入新书后，停留在栈中的管理页必须同步显示该书',
    );
  });
}