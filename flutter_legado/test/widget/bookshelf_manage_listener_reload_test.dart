// [审查修复 | 20261227] 管理页书架监听（验收 2.0.528 §8.3）的重读行为
//
// 监听背景：管理页与书架页各持一份书籍数据副本，管理页停留在导航栈期间
// 书架侧数据变化（导入新书/删除书/改名等）后，管理页必须重读保持同步。
// 监听初版无条件重读，两轮审查指出问题，本文件钉住修复后的行为：
// 1. 书架真实变化（导入新书）→ 管理页重读，仍在书架上的书保留勾选，
//    新书出现在列表；
// 2. 已勾选的书在书架侧被删除 → 管理页重读后该书移出列表、不再勾选；
// 3. 管理页自身操作（单本删除等）先重拉自己的列表再同步刷新书架侧，
//    书架重拉产生的新 List 也会触发监听，但逐行显示内容键（书名/作者/
//    封面/来源名/分组等）已一致时必须跳过，不得引起多余读取（以
//    getBooks 调用计数钉住）；
// 4. 书架侧只改元数据不改地址（改名）→ 比较键覆盖显示字段，管理页必须
//    重读并显示新书名；
// 5. 书架侧变化管理页不显示的内容（最近阅读时间）→ 不触发管理页重读。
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
import 'package:flutter_legado/src/providers/bookshelf_manage/bookshelf_manage_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/book_api.dart'
    show DeleteBooksResult;

import '../mocks/mocks.dart';

/// 管理页列表行内的书名字文本（scope 到管理页，避免命中下层的书架页）
Finder rowText(String name) => find.descendant(
      of: find.byType(BookshelfManageScreen),
      matching: find.text(name),
    );

void main() {
  setUpAll(registerFallbacks);

  const bookA = Book(
    bookUrl: 'http://127.0.0.1:18931/book/a.html',
    name: '测试书 A',
    author: '作者甲',
    origin: 'http://127.0.0.1:18931',
    bookType: BookType.text,
  );
  const bookB = Book(
    bookUrl: 'http://127.0.0.1:18931/book/b.html',
    name: '测试书 B',
    author: '作者乙',
    origin: 'http://127.0.0.1:18931',
    bookType: BookType.text,
  );
  // 「用阅读打开」导入的本地 txt 书（对齐设备验收 F2 数据形态）
  const localBookC = Book(
    bookUrl:
        '/data/user/0/io.legado.flutter_legado/files/external_import/QA-Listener-C.txt',
    name: 'QA-Listener-C',
    origin: 'loc_book',
    originName: 'QA-Listener-C.txt',
    bookType: BookType.local,
  );

  /// 搭建书架页（home）并返回容器引用；管理页路由稍后由调用方 push。
  /// getBooks 的 stub 由调用方自行决定（用例 3 用计数子类覆写）。
  Future<ProviderContainer> pumpBookshelf(
    WidgetTester tester,
    MockRustApi api,
  ) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    // 删除/刷新链路会经 PrivacyContent 读私密标记；空标记 + 无改名别名时
    // PrivacyContentService.load 提前返回。
    when(() => api.getPrivateBookUrls()).thenAnswer((_) async => <String>[]);
    when(() => api.getPrivateGroupIds()).thenAnswer((_) async => <int>[]);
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
    // 容器引用须在管理页路由覆盖书架页之前获取（offstage 路由的 finder
    // 会被跳过）
    return ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
      listen: false,
    );
  }

  Future<void> enterManage(WidgetTester tester) async {
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
  }

  testWidgets('书架导入新书：管理页重读后原勾选保留、新书出现在列表',
      (tester) async {
    final api = MockRustApi();
    final db = <Book>[bookA, bookB];
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    // 「用阅读打开」导入链路：先落库再返回书籍实体（对齐 Rust import_local_book）
    when(() => api.importLocalBook(any())).thenAnswer((_) async {
      db.add(localBookC);
      return localBookC;
    });
    final container = await pumpBookshelf(tester, api);
    await enterManage(tester);

    // 勾选两本书：点行内书名文本（未勾选「点击书名打开书籍信息」时，
    // 点行正文与点行 Checkbox 同走 toggleSelect）
    await tester.tap(rowText('测试书 A'));
    await tester.pumpAndSettle();
    await tester.tap(rowText('测试书 B'));
    await tester.pumpAndSettle();
    final before =
        container.read(bookshelfManageNotifierProvider).selectedUrls;
    expect(before.length, 2, reason: '前置条件：已勾选两本书');
    expect(before, containsAll([bookA.bookUrl, bookB.bookUrl]));

    // 管理页停留期间，书架侧「用阅读打开」导入新书
    await container
        .read(bookshelfNotifierProvider.notifier)
        .importLocalBook('/sdcard/Download/QA-Listener-C.txt');
    await tester.pumpAndSettle();

    // 新书出现在管理列表
    expect(rowText('QA-Listener-C'), findsOneWidget,
        reason: '书架导入新书后，管理页重读必须显示该书');
    // 原勾选保留：仍在书架上的书的勾选不被 load() 清空
    final after =
        container.read(bookshelfManageNotifierProvider).selectedUrls;
    expect(after.length, 2, reason: '重读后原勾选的两本书仍保持勾选');
    expect(after, containsAll([bookA.bookUrl, bookB.bookUrl]));
    expect(find.text(AppStrings.selectedCountManage(2)), findsOneWidget,
        reason: '底部操作条应显示已选 2 本');
  });

  testWidgets('书架删除已勾选的书：管理页重读后该书移出列表且不再勾选',
      (tester) async {
    final api = MockRustApi();
    final db = <Book>[bookA, bookB];
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    final container = await pumpBookshelf(tester, api);
    await enterManage(tester);

    await tester.tap(rowText('测试书 B'));
    await tester.pumpAndSettle();
    expect(
      container.read(bookshelfManageNotifierProvider).selectedUrls,
      contains(bookB.bookUrl),
      reason: '前置条件：测试书 B 已勾选',
    );

    // 书架侧删除「测试书 B」：数据库移除后书架通知器重拉（模拟书架页删除）
    db.removeWhere((b) => b.bookUrl == bookB.bookUrl);
    await container.read(bookshelfNotifierProvider.notifier).refresh();
    await tester.pumpAndSettle();

    // 管理页重读：该书不再显示、也不再处于勾选状态
    expect(rowText('测试书 B'), findsNothing,
        reason: '书架侧已删除的书不应再出现在管理列表');
    expect(rowText('测试书 A'), findsOneWidget);
    expect(
      container.read(bookshelfManageNotifierProvider).selectedUrls,
      isEmpty,
      reason: '已不在书架上的书必须移出勾选集合',
    );
    expect(find.text(AppStrings.selectedCountManage(1)), findsNothing,
        reason: '勾选清空后底部操作条应隐藏');
  });

  testWidgets('管理页自身单本删除不引起监听的多余读取', (tester) async {
    final api = _CountingMockRustApi(<Book>[bookA, bookB]);
    await pumpBookshelf(tester, api);
    await enterManage(tester);
    final baseline = api.getBooksCalls;

    // 单本删除「测试书 B」：行内删除按钮（第 2 行）→ 对话框确认
    await tester.tap(find.byTooltip(AppStrings.delete).at(1));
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

    expect(rowText('测试书 B'), findsNothing);
    expect(find.text(AppStrings.deletedBooks(1)), findsOneWidget);
    // 关键断言：管理页自身操作后 getBooks 只新增 2 次调用——管理页自己的
    // load + 书架同步刷新的 _loadBooks；书架重拉产生的新 List 也会触发
    // 监听，但逐行显示内容键已一致，必须跳过（修复前：监听再触发第 3 次
    // 读取）
    expect(
      api.getBooksCalls - baseline,
      2,
      reason: '管理页自身操作不应引起监听的多余读取',
    );

    // 删除成功提示的自动消失计时器需排空，避免测试结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('书架侧给书改名：管理页重读后显示新书名', (tester) async {
    final api = MockRustApi();
    final db = <Book>[bookA, bookB];
    when(() => api.getBooks()).thenAnswer((_) async => List.of(db));
    final container = await pumpBookshelf(tester, api);
    await enterManage(tester);
    expect(rowText('测试书 A'), findsOneWidget);

    // 书架侧（如详情页修改书籍信息）给「测试书 A」改名：bookUrl 不变，
    // 仅元数据变化——只比较地址集合的初版会漏掉这种变化
    db[0] = Book(
      bookUrl: bookA.bookUrl,
      name: '测试书 A（改名）',
      author: bookA.author,
      origin: bookA.origin,
      bookType: bookA.bookType,
    );
    await container.read(bookshelfNotifierProvider.notifier).refresh();
    await tester.pumpAndSettle();

    expect(rowText('测试书 A（改名）'), findsOneWidget,
        reason: '地址集合未变但书名已变：管理页必须重读并显示新书名');
    expect(rowText('测试书 A'), findsNothing, reason: '旧书名不应再显示');
  });

  testWidgets('书架侧变化管理页不显示的内容（最近阅读时间）不触发重读',
      (tester) async {
    final api = _CountingMockRustApi(<Book>[bookA, bookB]);
    final container = await pumpBookshelf(tester, api);
    await enterManage(tester);
    final baseline = api.getBooksCalls;

    // 书架侧更新 latestChapterTime（最近阅读时间）：管理页行（_buildItem）
    // 只显示书名/作者/来源/分组，不显示该字段 → 比较键不变，监听应跳过
    api.db[0] = Book(
      bookUrl: bookA.bookUrl,
      name: bookA.name,
      author: bookA.author,
      origin: bookA.origin,
      bookType: bookA.bookType,
      latestChapterTime: 1893456789000,
    );
    await container.read(bookshelfNotifierProvider.notifier).refresh();
    await tester.pumpAndSettle();

    expect(rowText('测试书 A'), findsOneWidget);
    expect(
      api.getBooksCalls - baseline,
      1,
      reason: '仅书架同步刷新自身的 _loadBooks 读取一次；'
          '管理页监听因显示内容键未变应跳过',
    );
  });
}

/// 计数型 MockRustApi 子类：getBooks 记录调用次数、deleteBooks 直接操作
/// 模拟数据库（其余方法沿用 mocktail stub）。
class _CountingMockRustApi extends MockRustApi {
  _CountingMockRustApi(this.db);

  final List<Book> db;
  int getBooksCalls = 0;

  @override
  Future<List<Book>> getBooks() async {
    getBooksCalls++;
    return List.of(db);
  }

  @override
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  }) async {
    for (final url in bookUrls) {
      db.removeWhere((b) => b.bookUrl == url);
    }
    return const DeleteBooksResult(deleted: 1, missing: 0);
  }
}