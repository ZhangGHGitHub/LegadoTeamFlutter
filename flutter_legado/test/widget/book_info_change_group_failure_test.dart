// [审查意见 | 2026-12-27] 书籍详情页「修改分组」（已在书架分支）
// setBookGroup fail-closed 错误处理回归测试
//
// 背景：分组受保护列收敛后，详情页换组改走专门接口 setBookGroup（单列
// 写，契约 §2.2），该接口对不存在的书籍抛错（fail-closed）。若书刚在
// 别处被删除，写库失败——旧实现在此调用点无错误处理：异常静默上抛，
// 用户得不到任何提示，书架刷新与本地重读也被整体跳过。现修复为：失败
// 时弹「更新分组失败：<原因>」提示（复用 AppStrings.moveGroupFailed，
// 与同方法「未在书架」分支的失败提示口径一致），并提前返回——不刷新
// 书架、不触发 _reload；成功路径行为不变。
//
// 用例定位：setBookGroup 抛错 → 失败提示可见（含原因）、setBookGroup
// 确以选中分组调用一次、无重新加载（getBook 不再被调用）、书架 notifier
// 的 refresh 未被触发。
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
import 'package:flutter_legado/src/screens/book_info_screen.dart';

import '../mocks/mocks.dart';

/// 测试书：在线书且未打 notShelf 位 → getBook 返回后
/// `BookOpenUtils.resolveInBookshelf` 判定为已在架（走 setBookGroup 分支）
const _book = Book(
  bookUrl: 'https://src.com/book/1',
  name: '测试书',
  author: '作者A',
  origin: 'https://src.com',
  bookType: BookType.text,
);

/// 记录 refresh 调用的书架 Notifier 假实现（隔离真实书架加载，
/// 同 book_info_shelf_save_abort_test 的 _RecordingReaderNotifier 口径）
class _RecordingBookshelfNotifier extends BookshelfNotifier {
  int refreshCalls = 0;

  @override
  BookshelfState build() => const BookshelfState(
        groups: [BookGroup(groupId: 2, groupName: '科幻')],
      );

  @override
  Future<void> refresh() async {
    refreshCalls++;
  }
}

void main() {
  setUpAll(registerFallbacks);

  late MockRustApi api;
  late ProviderContainer container;
  late _RecordingBookshelfNotifier bookshelf;
  var getBookCalls = 0;

  setUp(() {
    getBookCalls = 0;
    SharedPreferences.setMockInitialValues({});
    api = MockRustApi();
    bookshelf = _RecordingBookshelfNotifier();
    container = ProviderContainer(overrides: [
      bookApiProvider.overrideWithValue(api),
      bookshelfNotifierProvider.overrideWith(() => bookshelf),
    ]);
    addTearDown(container.dispose);

    // 已在架：getBook 返回未打 notShelf 位的书（计数供「不重新加载」断言；
    // mocktail verify 会消费匹配调用，二次 verify 计数不可靠，改用计数器）
    when(() => api.getBook(any())).thenAnswer((_) async {
      getBookCalls++;
      return _book;
    });
    // 章节非空避开「在线书联网补全目录」后台分支（同 abort 测试口径）
    when(() => api.getChapters(any())).thenAnswer(
      (_) async => [
        BookChapter(
          bookUrl: _book.bookUrl,
          url: 'c0',
          title: '第一章',
          index: 0,
        ),
      ],
    );
    when(() => api.getBookSources()).thenAnswer((_) async => const []);
    // 核心场景：书刚在别处被删除 → setBookGroup fail-closed 抛错
    when(() => api.setBookGroup(any(), any()))
        .thenThrow(StateError('书籍不存在: ${_book.bookUrl}'));
  });

  testWidgets('在架换组失败：setBookGroup 抛错 → 提示可见且不重新加载、不刷新书架',
      (tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: BookInfoScreen(book: _book)),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    // 初次加载完成的 getBook 调用数（失败路径不得再触发 _reload → getBook）
    final getBookCallsBefore = getBookCalls;
    expect(getBookCallsBefore, greaterThan(0));

    // 顶栏 ⋮ 菜单 → 「分组」→ _showChangeGroup
    await tester.tap(find.byTooltip(AppStrings.moreActions));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(AppStrings.groupSettings));
    await tester.tap(find.text(AppStrings.groupSettings));
    await tester.pumpAndSettle();

    // 分组选择对话框 → 「科幻」（groupId=2，来自假书架 notifier 状态）
    expect(find.text('科幻'), findsOneWidget);
    await tester.tap(find.text('科幻'));
    await tester.pumpAndSettle();

    // setBookGroup 确以 (bookUrl, 选中分组) 调用一次
    verify(() => api.setBookGroup(_book.bookUrl, 2)).called(1);

    // 失败提示可见：复用 moveGroupFailed 文案并附带原因
    expect(find.textContaining('更新分组失败'), findsOneWidget);
    expect(find.textContaining('书籍不存在'), findsOneWidget);

    // 失败 → 提前返回：不触发重新加载（getBook 调用数不再增长）、
    // 书架 notifier 的 refresh 未被调用
    expect(getBookCalls, getBookCallsBefore);
    expect(bookshelf.refreshCalls, 0);
  });
}