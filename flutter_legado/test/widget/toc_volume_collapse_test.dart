// [P2-6] 目录分卷折叠交互回归（第二梯队第一批 · 项 6「按卷折叠」）
//
// 取证（基准版）：
// - 参考版 `TocViewModel.kt:272-273`：折叠状态 `_collapsedVolumes` 为
//   **内存态** Set（不持久化），切换书籍时清空（:665-668）；
//   `toggleVolume` :763-767 / `expandAllVolumes` :769-771 /
//   `collapseAllVolumes` :773-779（取全量 isVolume 章 index 集合）；
// - 参考版 `TocHierarchy.kt:18-32`（filterCollapsedToc 场景①，扁平分卷）：
//   卷标题行始终可见；被折叠卷之后、下一卷标题行之前的非卷章节隐藏；
// - 参考版 `TocViewModel.kt:586-594`（filterData）：**搜索态不折叠**，
//   仅常态应用 filterCollapsedToc；
// - 参考版 `TocScreen.kt:558-609`：卷管理下拉「展开所有卷/折叠所有卷」
//   （仅目录 Tab 且存在卷时显示）；`TocScreen.kt:771-792` +
//   `CollapsibleHeader.kt:42-49,87-103`：卷行整行可点 + 尾部箭头指示；
// - 参考版对当前阅读章所在卷**无**强制展开保护（原版有，
//   `TocListState.kt:75-85,133-134` currentPath）——本实现按参考版不加
//   保护；「定位至当前阅读」无目标时静默不滚动（参考版 `TocScreen.kt:302-312`
//   indexOfFirst==-1 不滚动）。
//
// 本测试锁定：
// 1. 折叠一卷：该卷章节隐藏、卷标题行保留、其他卷不受影响；再次点击恢复；
// 2. 卷管理菜单「折叠所有卷/展开所有卷」；
// 3. 正在阅读章所在卷可被折叠（参考版语义，无保护），折叠后定位 FAB
//    无目标不崩溃；
// 4. 搜索态不应用折叠过滤（被折叠卷内章节照常显示）；
// 5. 折叠状态纯内存：离开目录页重开恢复默认全展开（应用重启更不保留，
//    与参考版 ViewModel 随 Activity 销毁一致）；
// 6. 倒序显示（reverseTocDisplay）：折叠中间一卷仅隐藏该卷自己的章节、
//    顺序仍为倒序（参考版先反转后过滤，此场景会隐藏另一卷的章节——
//    参考版自身缺陷，我方有意不照搬）。
import 'package:flutter/material.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/toc_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;

  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
  });

  const String bookUrl = 'https://src.com/book/vol-collapse';
  const String bookName = '分卷测试书';
  const String bookAuthor = '作者V';

  /// 两卷扁平目录：第一卷(0)→第一章(1)、第二章(2)；第二卷(3)→第三章(4)、第四章(5)
  List<BookChapter> chapters() => const [
    BookChapter(
      url: 'v0',
      title: '第一卷',
      index: 0,
      bookUrl: bookUrl,
      isVolume: true,
    ),
    BookChapter(url: 'u1', title: '第一章', index: 1, bookUrl: bookUrl),
    BookChapter(url: 'u2', title: '第二章', index: 2, bookUrl: bookUrl),
    BookChapter(
      url: 'v1',
      title: '第二卷',
      index: 3,
      bookUrl: bookUrl,
      isVolume: true,
    ),
    BookChapter(url: 'u3', title: '第三章', index: 4, bookUrl: bookUrl),
    BookChapter(url: 'u4', title: '第四章', index: 5, bookUrl: bookUrl),
  ];

  Book makeBook({int dur = 1, bool reverseTocDisplay = false}) => Book(
    bookUrl: bookUrl,
    name: bookName,
    author: bookAuthor,
    origin: 'https://src.com',
    totalChapterNum: 6,
    durChapterIndex: dur,
    durChapterTitle: chapters()[dur].title,
    readConfig: ReadConfig(reverseTocDisplay: reverseTocDisplay),
  );

  void stubCommon(Book book, {List<BookChapter>? chs}) {
    when(() => mockApi.getBook(any())).thenAnswer((_) async => book);
    when(
      () => mockApi.getChapters(bookUrl),
    ).thenAnswer((_) async => chs ?? chapters());
    when(
      () => mockApi.listCachedChapterUrls(bookUrl),
    ).thenAnswer((_) async => const <String>[]);
    when(
      () => mockApi.listDownloadingChapters(bookUrl),
    ).thenAnswer((_) async => const <int>[]);
    when(
      () => mockApi.listFailedChapters(bookUrl),
    ).thenAnswer((_) async => const <int>[]);
    when(
      () => mockApi.highlightListByBook(bookUrl: bookUrl),
    ).thenAnswer((_) async => '[]');
    when(
      () => mockApi.getBookmarksByBook(bookName, bookAuthor),
    ).thenAnswer((_) async => const <Bookmark>[]);
    when(() => mockApi.updateBook(any())).thenAnswer((_) async {});
  }

  Widget wrap(Widget child) => UncontrolledProviderScope(
    container: container,
    child: MaterialApp(home: child),
  );

  /// 初始渲染：build 帧 + 冲刷三次异步加载（在线书有 1s 轮询定时器，
  /// 不用 pumpAndSettle）
  Future<void> settleInitial(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  /// 目录行标题（限定 ListTile 内，排除 AppBar 当前章标题同名 Text）
  Finder rowTitle(String title) =>
      find.descendant(of: find.byType(ListTile), matching: find.text(title));

  /// 目录行纵向偏移（展示顺序断言用）
  double dy(WidgetTester tester, String title) =>
      tester.getTopLeft(rowTitle(title)).dy;

  Future<void> openToc(WidgetTester tester, Book book) async {
    stubCommon(book);
    await tester.pumpWidget(wrap(TocScreen(book: book)));
    await settleInitial(tester);
  }

  /// 打开卷管理菜单并点击指定项（尾帧推进让菜单收起动画完成，
  /// 避免连续两次调用时第二次点击被未关闭的弹层遮挡）
  Future<void> useVolumeMenu(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('卷管理'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('折叠一卷：该卷章节隐藏、其他卷不受影响；再次点击恢复', (
    tester,
  ) async {
    await openToc(tester, makeBook());

    // 初始：卷行与全部章节可见
    for (final t in [
      '第一卷',
      '第一章',
      '第二章',
      '第二卷',
      '第三章',
      '第四章',
    ]) {
      expect(rowTitle(t), findsOneWidget, reason: '$t 初始应可见');
    }

    // 点击卷行「第一卷」→ 该卷章节隐藏，卷标题行保留，其他卷不受影响
    await tester.tap(rowTitle('第一卷'));
    await tester.pump();

    expect(rowTitle('第一卷'), findsOneWidget, reason: '卷标题行应始终可见');
    expect(rowTitle('第一章'), findsNothing);
    expect(rowTitle('第二章'), findsNothing);
    expect(rowTitle('第二卷'), findsOneWidget);
    expect(rowTitle('第三章'), findsOneWidget);
    expect(rowTitle('第四章'), findsOneWidget);

    // 再次点击 → 恢复展开
    await tester.tap(rowTitle('第一卷'));
    await tester.pump();

    for (final t in ['第一章', '第二章', '第三章', '第四章']) {
      expect(rowTitle(t), findsOneWidget, reason: '$t 应在再次点击后恢复');
    }

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('卷管理菜单：折叠所有卷 / 展开所有卷', (tester) async {
    await openToc(tester, makeBook());

    await useVolumeMenu(tester, '折叠所有卷');

    // 全部章节隐藏，卷标题行保留（对齐参考版 collapseAllVolumes：
    // 折叠集合 = 全量 isVolume 章 index）
    expect(rowTitle('第一卷'), findsOneWidget);
    expect(rowTitle('第二卷'), findsOneWidget);
    for (final t in ['第一章', '第二章', '第三章', '第四章']) {
      expect(rowTitle(t), findsNothing, reason: '$t 应在折叠所有卷后隐藏');
    }

    await useVolumeMenu(tester, '展开所有卷');

    for (final t in ['第一章', '第二章', '第三章', '第四章']) {
      expect(rowTitle(t), findsOneWidget, reason: '$t 应在展开所有卷后恢复');
    }

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('正在阅读章所在卷：可被折叠（参考版无当前章保护），定位无目标不崩溃', (
    tester,
  ) async {
    // dur=4 → 第四章（第二卷内）为当前阅读章
    await openToc(tester, makeBook(dur: 4));

    expect(rowTitle('第四章'), findsOneWidget);

    await tester.tap(rowTitle('第二卷'));
    await tester.pump();

    // 参考版 filterCollapsedToc 无 currentPath 保护：当前章随卷隐藏，
    // 卷标题行保留，其他卷不受影响（原版会强制展开当前章所在卷，
    // TocListState.kt:75-85——本实现按参考版）
    expect(rowTitle('第二卷'), findsOneWidget);
    expect(rowTitle('第三章'), findsNothing);
    expect(rowTitle('第四章'), findsNothing, reason: '参考版不保护当前章所在卷');
    expect(rowTitle('第一章'), findsOneWidget);
    expect(rowTitle('第二章'), findsOneWidget);

    // 「定位至当前阅读」：当前章被折叠隐藏 → 无滚动目标，静默不崩溃
    // （对齐参考版 TocScreen.kt:302-312 indexOfFirst==-1 不滚动）
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.tap(find.text('定位至当前阅读'));
    await tester.pump();

    expect(rowTitle('第四章'), findsNothing, reason: '定位无目标不应改变折叠状态');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('搜索态不应用折叠过滤：被折叠卷内章节照常显示', (tester) async {
    await openToc(tester, makeBook());

    // 先折叠第二卷
    await tester.tap(rowTitle('第二卷'));
    await tester.pump();
    expect(rowTitle('第三章'), findsNothing);

    // 搜索「第三」→ 对齐参考版 filterData :590：搜索态不过滤折叠，
    // 被折叠卷内章节照常显示；不匹配关键词的行仍被过滤
    await tester.tap(find.byTooltip('搜索'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '第三');
    await tester.pump(const Duration(milliseconds: 350)); // 300ms 防抖
    await tester.pump();

    expect(
      rowTitle('第三章'),
      findsOneWidget,
      reason: '搜索态不折叠，被折叠卷内匹配章应显示',
    );
    expect(rowTitle('第二章'), findsNothing, reason: '不匹配行仍按关键词过滤');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('折叠状态纯内存：离开目录页重开恢复默认全展开', (tester) async {
    final book = makeBook();
    stubCommon(book);
    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  await Navigator.of(context).push<int>(
                    MaterialPageRoute(builder: (_) => TocScreen(book: book)),
                  );
                },
                child: const Text('打开目录'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开目录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settleInitial(tester);

    // 折叠第一卷
    await tester.tap(rowTitle('第一卷'));
    await tester.pump();
    expect(rowTitle('第一章'), findsNothing);

    // 离开目录页（不选章直接返回）
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    // 重开目录页 → 新页面实例，折叠状态不保留（参考版 ViewModel 随
    // Activity 销毁、内存态不持久化；应用重启更不保留）
    await tester.tap(find.text('打开目录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settleInitial(tester);

    expect(
      rowTitle('第一章'),
      findsOneWidget,
      reason: '重开目录应恢复默认全展开',
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('倒序显示：折叠中间一卷仅隐藏该卷自己的章节，顺序仍为倒序', (
    tester,
  ) async {
    final book = makeBook(reverseTocDisplay: true);
    // 三卷扁平目录：第一卷(0)→第一章、第二章；第二卷(3)→第三章；
    // 第三卷(5)→第四章（「第二卷」为中间卷）
    stubCommon(
      book,
      chs: const [
        BookChapter(
          url: 'v0',
          title: '第一卷',
          index: 0,
          bookUrl: bookUrl,
          isVolume: true,
        ),
        BookChapter(url: 'u1', title: '第一章', index: 1, bookUrl: bookUrl),
        BookChapter(url: 'u2', title: '第二章', index: 2, bookUrl: bookUrl),
        BookChapter(
          url: 'v1',
          title: '第二卷',
          index: 3,
          bookUrl: bookUrl,
          isVolume: true,
        ),
        BookChapter(
          url: 'u3',
          title: '第三章',
          index: 4,
          bookUrl: bookUrl,
        ),
        BookChapter(
          url: 'v2',
          title: '第三卷',
          index: 5,
          bookUrl: bookUrl,
          isVolume: true,
        ),
        BookChapter(url: 'u4', title: '第四章', index: 6, bookUrl: bookUrl),
      ],
    );
    await tester.pumpWidget(wrap(TocScreen(book: book)));
    await settleInitial(tester);

    // 展示顺序为纯列表反转：第四章→第三卷→第三章→第二卷→第二章→第一章→第一卷
    expect(dy(tester, '第四章'), lessThan(dy(tester, '第三卷')));
    expect(dy(tester, '第三卷'), lessThan(dy(tester, '第三章')));
    expect(dy(tester, '第三章'), lessThan(dy(tester, '第二卷')));
    expect(dy(tester, '第二卷'), lessThan(dy(tester, '第二章')));
    expect(dy(tester, '第二章'), lessThan(dy(tester, '第一章')));
    expect(dy(tester, '第一章'), lessThan(dy(tester, '第一卷')));

    // 折叠中间「第二卷」
    await tester.tap(rowTitle('第二卷'));
    await tester.pump();

    // 隐藏的是被折叠卷**自己的**章节（数据顺序过滤在反转之前，归属正确）；
    // 卷标题行始终可见
    expect(
      rowTitle('第二卷'),
      findsOneWidget,
      reason: '卷标题行应始终可见',
    );
    expect(
      rowTitle('第三章'),
      findsNothing,
      reason: '被折叠卷自己的章节应隐藏',
    );
    // 其他卷及其章节不受影响（第一卷的章节不得被误藏——参考版先反转后
    // 过滤在此场景隐藏的是另一卷的章节，我方有意不照搬）
    for (final t in [
      '第一卷',
      '第一章',
      '第二章',
      '第三卷',
      '第四章',
    ]) {
      expect(rowTitle(t), findsOneWidget, reason: '$t 应仍可见');
    }
    // 顺序仍为倒序：第四章→第三卷→第二卷→第二章→第一章→第一卷
    expect(dy(tester, '第四章'), lessThan(dy(tester, '第三卷')));
    expect(dy(tester, '第三卷'), lessThan(dy(tester, '第二卷')));
    expect(dy(tester, '第二卷'), lessThan(dy(tester, '第二章')));
    expect(dy(tester, '第二章'), lessThan(dy(tester, '第一章')));
    expect(dy(tester, '第一章'), lessThan(dy(tester, '第一卷')));

    await tester.pumpWidget(const SizedBox());
  });
}