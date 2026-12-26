/// 复现测试（调试子代理 | 2026-12-26 验收 3.7 附带发现）
///
/// 实机现象：书架「更多 → 添加网址」→ 填网址/书名 → 点「确定」后 UI 冻结，
/// 随后一帧触发 debug 断言：
///   Failed assertion: line 6268 pos 12: '_dependents.isEmpty': is not true.
///   （InheritedElement.debugDeactivated，framework.dart，147 帧堆栈全为
///   Flutter 框架内部帧，无应用层帧；证据 52_crash_log.txt）
///
/// 实机时间线（验收报告 3.7）：对话框关闭 + bookshelfNotifier.refresh() +
/// SnackBar 之后的下一帧重建时断言。设备无书源 → 走裸 WebBook 兜底入库；
/// 且当时书架有一本同名旧书（Rust insert_replace 静默替换旧行）。
///
/// 本文件按帧推进模拟实机时间线（对话框退场动画进行中，controller 立即
/// dispose、FFI 异步、refresh()/SnackBar 叠加），并做分相二分：
/// A. 完整流程（菜单 → 对话框 → 填写 → 确定）
/// B. 仅打开对话框后取消（只测对话框拆除 + controller dispose）
/// C. 确定但书名为空（urls 为空提前 return：无 refresh/SnackBar）
/// D. 不经对话框，直接 refresh() + showSnackBar（只测书架重建拆除）
///
/// 若某相触发断言，对应用例即在对应 pump 处失败（testWidgets 会把
/// build 阶段异常记为用例失败）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/privacy_mock_book_api.dart';

/// 模拟 Rust `add_book → repo.update → insert_replace` 的 (name, author)
/// 二级唯一索引冲突行为（实机 3.7 实测）：库中已有同名同作者但 bookUrl
/// 不同的书时，INSERT OR REPLACE 删除旧行、插入新行（旧书章节级联删除）。
class _RustReplaceOnConflictApi extends PrivacyMockBookApi {
  _RustReplaceOnConflictApi({super.books});

  @override
  Future<Book> addBook(Book book) async {
    addBookCalls++;
    final conflictIdx = books.indexWhere(
      (b) =>
          b.name == book.name &&
          b.author == book.author &&
          b.bookUrl != book.bookUrl,
    );
    if (conflictIdx >= 0) {
      books[conflictIdx] = book; // 旧行被静默替换（实机行为）
    } else if (!books.any((b) => b.bookUrl == book.bookUrl)) {
      books.add(book);
    }
    return book;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const localBookA = Book(
    bookUrl:
        '/data/user/0/io.legado.flutter_legado/app_flutter/qa_dup_book_a.txt',
    name: 'qa_dup_book_a',
    author: '',
    origin: 'qa_dup_book_a.txt',
    bookType: BookType.text | BookType.local,
  );
  const rarBook = Book(
    bookUrl:
        '/data/user/0/io.legado.flutter_legado/app_flutter/archive_import/'
        'rar_normal.txt',
    name: 'rar_normal',
    author: '',
    origin: 'rar_normal.txt',
    bookType: BookType.text | BookType.local,
  );

  /// pump 书架页（360x640 逻辑视口，对齐实机手机），返回 ProviderScope
  Future<ProviderContainer> pumpShelf(
    WidgetTester tester, {
    required PrivacyMockBookApi api,
  }) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(home: BookshelfScreen()),
      ),
    );
    // Notifier build() 的微任务加载 + 异步落定
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(
      tester.element(find.byType(BookshelfScreen)),
    );
  }

  /// 打开「更多 → 添加网址」对话框
  Future<void> openAddUrlDialog(WidgetTester tester) async {
    await tester.tap(find.byTooltip(AppStrings.moreActions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.addUrl).hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2), reason: '对话框应已打开');
  }

  /// 实机时间线推进：点「确定」后对话框退场动画（~150ms）仍在进行，
  /// controller 立即 dispose、FFI 异步返回、refresh() 状态落定、
  /// SnackBar 入场动画全部叠加在动画窗口内。逐帧（16ms ≈ 60fps）推进。
  Future<void> confirmOnRealDeviceTimeline(WidgetTester tester) async {
    // 第一帧 flush 微任务：showDialog future 完成 → controller dispose →
    // _addBooksByUrl 启动（ScaffoldMessenger.of / read books / FFI 排队）
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
  }

  /// 排空 SnackBar 展示定时器（默认 4s），避免用例结束残留 pending timer
  Future<void> drainSnackBarTimer(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  testWidgets('repro-A 完整流程：菜单→添加网址→填写→确定（实机时间线）', (
    tester,
  ) async {
    final api = PrivacyMockBookApi(books: [localBookA, rarBook]);
    await pumpShelf(tester, api: api);
    expect(find.text('qa_dup_book_a'), findsOneWidget);
    expect(find.text('rar_normal'), findsOneWidget);

    await openAddUrlDialog(tester);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'http://qa-dup-test.invalid/dup-book');
    await tester.enterText(fields.last, 'qa_dup_book_a');
    await tester.pump();

    await tester.tap(find.text(AppStrings.confirm).hitTestable());
    await confirmOnRealDeviceTimeline(tester);

    // 流程完成 sanity：书已入库 + SnackBar 展示。
    // 若 '_dependents.isEmpty' 断言在任一帧触发，用例已在上面失败。
    expect(api.addBookCalls, 1, reason: 'addBook 应被调用一次');
    expect(
      find.text(AppStrings.addUrlDone(1, 0, 0)),
      findsOneWidget,
      reason: 'SnackBar 应展示成功提示',
    );
    await drainSnackBarTimer(tester);
  });

  testWidgets('repro-A2 完整流程：Rust insert_replace 同名冲突替换场景', (
    tester,
  ) async {
    final api = _RustReplaceOnConflictApi(books: [localBookA, rarBook]);
    await pumpShelf(tester, api: api);

    await openAddUrlDialog(tester);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'http://qa-dup-test.invalid/dup-book');
    await tester.enterText(fields.last, 'qa_dup_book_a');
    await tester.pump();

    await tester.tap(find.text(AppStrings.confirm).hitTestable());
    await confirmOnRealDeviceTimeline(tester);

    expect(api.addBookCalls, 1);
    // 实机行为：旧书行被替换，书架仍为 2 本（同名）
    expect(find.text('qa_dup_book_a'), findsOneWidget);
    expect(find.text('rar_normal'), findsOneWidget);
    await drainSnackBarTimer(tester);
  });

  testWidgets('repro-B 二分：仅打开对话框后取消（对话框拆除 + dispose）', (
    tester,
  ) async {
    final api = PrivacyMockBookApi(books: [localBookA, rarBook]);
    await pumpShelf(tester, api: api);

    await openAddUrlDialog(tester);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'http://qa-dup-test.invalid/dup-book');
    await tester.enterText(fields.last, 'qa_dup_book_a');
    await tester.pump();

    // 点「取消」：同样在退场动画中 dispose controller，但无入库/刷新/SnackBar
    await tester.tap(find.text(AppStrings.cancel).hitTestable());
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing, reason: '对话框应已关闭');
    expect(api.addBookCalls, 0);
  });

  testWidgets('repro-C 二分：确定但书名为空（提前 return，无刷新/提示）', (
    tester,
  ) async {
    final api = PrivacyMockBookApi(books: [localBookA, rarBook]);
    await pumpShelf(tester, api: api);

    await openAddUrlDialog(tester);
    // 只填网址不填书名 → name 回落 url；为触发「urls 为空提前 return」
    // 改为两个输入框都留空
    await tester.pump();
    await tester.tap(find.text(AppStrings.confirm).hitTestable());
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(api.addBookCalls, 0, reason: '空网址应提前 return');
  });

  testWidgets('repro-D 二分：不经对话框，直接 refresh() + SnackBar', (
    tester,
  ) async {
    final api = PrivacyMockBookApi(books: [localBookA, rarBook]);
    final container = await pumpShelf(tester, api: api);

    // 直接复刻 _addBooksByUrl 尾段的两个 UI 动作（无对话框参与）
    container.read(bookshelfNotifierProvider.notifier).refresh();
    ScaffoldMessenger.of(tester.element(find.byType(BookshelfScreen)))
        .showSnackBar(
          SnackBar(content: Text(AppStrings.addUrlDone(1, 0, 0))),
        );
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(find.text('rar_normal'), findsOneWidget);
    await drainSnackBarTimer(tester);
  });

  testWidgets('repro-E 语义（无障碍）开启场景（实机验收 dump 语义树）', (
    tester,
  ) async {
    // 注意：SemanticsHandle 必须在测试体内显式 dispose——测试框架的
    // 收尾校验（_verifySemanticsHandlesWereDisposed）先于 addTearDown 执行，
    // 用 addTearDown 释放会误报「A SemanticsHandle was active at the end」。
    final handle = tester.binding.ensureSemantics();
    final api = PrivacyMockBookApi(books: [localBookA, rarBook]);
    await pumpShelf(tester, api: api);

    await openAddUrlDialog(tester);
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'http://qa-dup-test.invalid/dup-book');
    await tester.enterText(fields.last, 'qa_dup_book_a');
    await tester.pump();

    await tester.tap(find.text(AppStrings.confirm).hitTestable());
    await confirmOnRealDeviceTimeline(tester);
    expect(api.addBookCalls, 1);
    await drainSnackBarTimer(tester);
    handle.dispose();
  });
}