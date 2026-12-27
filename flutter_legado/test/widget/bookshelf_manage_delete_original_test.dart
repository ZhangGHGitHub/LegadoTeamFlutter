// [验收 2.0.528 | 20261227] 书架管理页单本删除「删除源文件」行为
//
// 背景：管理页单本删除此前只删书记录（BookApi.deleteBook），不处理源文件。
// 对齐原版 BookshelfManageActivity / LocalConfig.deleteBookOriginal：
// - 确认框对本地书显示「删除源文件」勾选框，默认值读 PrefKeys.
//   deleteBookOriginal（默认 false），确认删除时写回、下次打开回显；
// - 复用批量删除 API BookApi.deleteBooks（传单本），透传 deleteOriginal；
// - 结果/警告消息遵循批量删除模式（deletedBooks / partialSourceDeleteFailed）。
//
// 与 bookshelf_delete_original_dialog_test.dart（书架页批量删除勾选框）区分：
// 本文件钉住「书架管理页单本删除」入口。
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

  // 本地书（origin=loc_book + type 带 local 位）：isLocalStorageBook=true
  const localBook = Book(
    bookUrl:
        '/data/user/0/io.legado.flutter_legado/files/external_import/QA-Del-Local.txt',
    name: 'QA-本地书',
    origin: 'loc_book',
    originName: 'QA-Del-Local.txt',
    bookType: BookType.local,
  );
  // 网络书（http origin + type=text 无 local 位）：isLocalStorageBook=false
  const onlineBook = Book(
    bookUrl: 'http://127.0.0.1:18931/book/del.html',
    name: 'QA-网络书',
    author: '作者甲',
    origin: 'http://127.0.0.1:18931',
    bookType: BookType.text,
  );

  /// 搭建到「书架管理页」：书架页为 home，导航进管理页；返回捕获型 api
  Future<_CapturingMockRustApi> pumpManage(
    WidgetTester tester,
    List<Book> books, {
    Map<String, Object> prefs = const {},
  }) async {
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
      ...prefs,
    });
    final api = _CapturingMockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => List.of(books));
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    // 删除后 _refreshBookshelfNotifier → refresh 链路会经 PrivacyContent
    // 读私密标记；空标记 + 无改名别名时 PrivacyContentService.load 提前返回。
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
    Navigator.of(tester.element(find.byType(BookshelfScreen)))
        .pushNamed(AppRoutes.bookshelfManage);
    await tester.pumpAndSettle();
    return api;
  }

  // 对话框内的「删除源文件」勾选框：scope 到 AlertDialog，避免与书籍行
  // 多选 Checkbox（每行常驻）混淆
  final dialogCheckbox = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(Checkbox),
  );

  // 对话框确认删除按钮
  Finder dialogConfirm() => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.text(AppStrings.delete),
  );

  testWidgets('单本删除（本地书）：默认不勾选，勾选后透传 true、提示已删除并写回偏好',
      (tester) async {
    final api = await pumpManage(tester, [localBook]);

    // 打开单本删除确认框（书籍行右侧删除按钮，tooltip=AppStrings.delete）
    await tester.tap(find.byTooltip(AppStrings.delete));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.deleteBooksTitle), findsOneWidget);
    expect(find.text(AppStrings.deleteSourceFile), findsOneWidget,
        reason: '本地书应显示「删除源文件」勾选框');

    // 默认值 false：勾选框不勾选
    expect(tester.widget<Checkbox>(dialogCheckbox).value, isFalse,
        reason: 'PrefKeys.deleteBookOriginal 默认 false');

    // 勾选并确认删除
    await tester.tap(dialogCheckbox);
    await tester.pumpAndSettle();
    await tester.tap(dialogConfirm());
    await tester.pumpAndSettle();

    // 复用批量删除 API 传单本，且透传 deleteOriginal=true
    expect(api.lastDeleteUrls, [localBook.bookUrl]);
    expect(api.lastDeleteOriginal, isTrue,
        reason: '勾选后必须透传 deleteOriginal=true');

    // 删除后提示（遵循批量删除消息模式）
    expect(find.text(AppStrings.deletedBooks(1)), findsOneWidget);

    // 确认删除后写回偏好（对齐原版 LocalConfig.deleteBookOriginal 持久化）
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('deleteBookOriginal'), isTrue);

    // 让 SnackBar 自动消失，避免测试结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('单本删除（本地书）：偏好为 true 时默认勾选，取消勾选后透传 false 并写回',
      (tester) async {
    final api = await pumpManage(
      tester,
      [localBook],
      prefs: {'deleteBookOriginal': true},
    );

    await tester.tap(find.byTooltip(AppStrings.delete));
    await tester.pumpAndSettle();

    // 偏好回显：上次勾选 → 默认勾选
    expect(tester.widget<Checkbox>(dialogCheckbox).value, isTrue,
        reason: '偏好为 true 时勾选框应回显为勾选');

    // 取消勾选并确认
    await tester.tap(dialogCheckbox);
    await tester.pumpAndSettle();
    await tester.tap(dialogConfirm());
    await tester.pumpAndSettle();

    expect(api.lastDeleteOriginal, isFalse,
        reason: '取消勾选后必须透传 deleteOriginal=false');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('deleteBookOriginal'), isFalse,
        reason: '取消勾选后应写回 false');

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('单本删除（网络书）：不显示「删除源文件」勾选框，透传 deleteOriginal=false',
      (tester) async {
    final api = await pumpManage(tester, [onlineBook]);

    await tester.tap(find.byTooltip(AppStrings.delete));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.deleteSourceFile), findsNothing,
        reason: '网络书无源文件可删，不显示勾选框');

    await tester.tap(dialogConfirm());
    await tester.pumpAndSettle();

    expect(api.lastDeleteUrls, [onlineBook.bookUrl]);
    expect(api.lastDeleteOriginal, isFalse,
        reason: '网络书应透传 deleteOriginal=false');

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('单本删除（本地书）：源文件删除失败时按批量模式汇总警告提示',
      (tester) async {
    final api = await pumpManage(tester, [localBook]);
    const warning = '《QA-本地书》原文件不存在或不可访问，已跳过文件删除';
    api.deleteResult = DeleteBooksResult(
      deleted: 1,
      missing: 0,
      warnings: [warning],
    );

    await tester.tap(find.byTooltip(AppStrings.delete));
    await tester.pumpAndSettle();
    await tester.tap(dialogCheckbox);
    await tester.pumpAndSettle();
    await tester.tap(dialogConfirm());
    await tester.pumpAndSettle();

    expect(
      find.text(
        AppStrings.partialSourceDeleteFailed(
          AppStrings.deletedBooks(1),
          warning,
        ),
      ),
      findsOneWidget,
      reason: '源文件删除失败应保留删除数前缀并汇总警告',
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}

/// 捕获 deleteBooks 入参的 MockRustApi 子类（其余行为沿用 mocktail stub）
class _CapturingMockRustApi extends MockRustApi {
  List<String>? lastDeleteUrls;
  bool? lastDeleteOriginal;
  DeleteBooksResult deleteResult = const DeleteBooksResult(
    deleted: 1,
    missing: 0,
  );

  @override
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  }) async {
    lastDeleteUrls = List<String>.of(bookUrls);
    lastDeleteOriginal = deleteOriginal;
    return deleteResult;
  }
}