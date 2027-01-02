// 目录底部弹层（ReaderBookSheet）回归测试
//
// 对齐参考版 legado-with-MD3 ReaderBookSheet.kt：
// - 弹层形态：showModalBottomSheet 非全屏、最大高 0.72×窗口高、底部滑入；
// - 头部 ReaderBookHeader：封面/书名/当前章 + 当前/总数徽标/来源名；
// - 4 Tab（信息/目录/书签/笔记），可点击切换，Tab 长按（除笔记）关弹层；
// - 目录页常驻搜索框即时过滤；
// - 信息 Tab 四行卡片（作者/来源/备注/简介；备注先占位 `--`）；
// - 章节点击关闭弹层并返回章节 index（阅读页 goToChapter 消费该返回值）。
import 'package:flutter/material.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/reader_book_header.dart';
import 'package:flutter_legado/src/screens/reader_book_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mocks.dart';

/// 宿主页：按钮打开目录底部弹层，并透出返回章节 index。
class _SheetHost extends StatefulWidget {
  const _SheetHost({
    required this.book,
    this.onOpenFullScreen,
    this.onResult,
  });

  final Book book;
  final ValueChanged<ReaderBookSheetTab>? onOpenFullScreen;
  final ValueChanged<int?>? onResult;

  @override
  State<_SheetHost> createState() => _SheetHostState();
}

class _SheetHostState extends State<_SheetHost> {
  Future<void> _open() async {
    final result = await ReaderBookSheet.show(
      context,
      book: widget.book,
      onOpenFullScreen: widget.onOpenFullScreen,
    );
    widget.onResult?.call(result);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          key: const ValueKey('open-book-sheet'),
          onPressed: _open,
          child: const Text('打开目录'),
        ),
      ),
    );
  }
}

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

  const String bookUrl = 'https://src.com/book/sheet';

  Book makeBook({int total = 5, int dur = 1, String intro = ''}) => Book(
    bookUrl: bookUrl,
    name: '测试书',
    author: '作者甲',
    origin: 'https://src.com',
    originName: '来源乙',
    totalChapterNum: total,
    durChapterIndex: dur,
    durChapterTitle: '第二章',
    intro: intro,
  );

  List<BookChapter> makeChapters() => const [
    BookChapter(url: 'u0', title: '第一章', index: 0, bookUrl: bookUrl),
    BookChapter(url: 'u1', title: '第二章', index: 1, bookUrl: bookUrl),
    BookChapter(url: 'u2', title: '第三章', index: 2, bookUrl: bookUrl),
  ];

  void stubCommon(Book book) {
    when(() => mockApi.getBook(any())).thenAnswer((_) async => book);
    when(() => mockApi.getChapters(bookUrl)).thenAnswer(
      (_) async => makeChapters(),
    );
    when(() => mockApi.listCachedChapterUrls(bookUrl)).thenAnswer(
      (_) async => const <String>[],
    );
    when(() => mockApi.listDownloadingChapters(bookUrl)).thenAnswer(
      (_) async => const <int>[],
    );
    when(() => mockApi.listFailedChapters(bookUrl)).thenAnswer(
      (_) async => const <int>[],
    );
    when(() => mockApi.highlightListByBook(bookUrl: bookUrl)).thenAnswer(
      (_) async => '[]',
    );
    when(() => mockApi.getBookmarksByBook('测试书', '作者甲')).thenAnswer(
      (_) async => const <Bookmark>[],
    );
  }

  Widget wrap(Widget child) => UncontrolledProviderScope(
    container: container,
    child: MaterialApp(home: child),
  );

  Future<void> openSheet(
    WidgetTester tester, {
    Book? book,
    ValueChanged<ReaderBookSheetTab>? onOpenFullScreen,
    ValueChanged<int?>? onResult,
  }) async {
    final b = book ?? makeBook();
    stubCommon(b);
    await tester.pumpWidget(
      wrap(
        _SheetHost(
          book: b,
          onOpenFullScreen: onOpenFullScreen,
          onResult: onResult,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-book-sheet')));
    await tester.pump();
    // 底部弹层滑入动画约 250ms。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  /// 章节行（ListTile）查找器，排除头部当前章同名 Text。
  Finder chapterRow(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(ListTile));

  testWidgets('底部弹层形态：高度不超过 0.72×窗口高、4 Tab 与头部信息齐全', (
    tester,
  ) async {
    await openSheet(tester);

    final sheetRect = tester.getRect(find.byType(ReaderBookSheet));
    final windowHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(sheetRect.height, lessThanOrEqualTo(windowHeight * 0.72 + 0.1));

    // 头部：书名、当前章标题、来源名、当前/总数徽标。
    expect(find.text('测试书'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ReaderBookHeader),
        matching: find.text('第二章'),
      ),
      findsOneWidget,
    );
    expect(find.text('来源乙'), findsOneWidget);
    expect(find.text('2 / 5'), findsOneWidget);

    // 4 个 Tab：信息/目录/书签/笔记。
    expect(find.text(AppStrings.infoTab), findsOneWidget);
    expect(find.text(AppStrings.catalog), findsOneWidget);
    expect(find.text(AppStrings.bookmarksLabel), findsOneWidget);
    expect(find.text(AppStrings.note), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('头部当前/总数：total<=0 显示 `--`', (tester) async {
    await openSheet(tester, book: makeBook(total: 0));

    expect(find.text('--'), findsOneWidget);
    expect(find.text('2 / 5'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('4 Tab 可切换：信息页四行卡片且简介清洗去前缀与 onclick', (
    tester,
  ) async {
    await openSheet(
      tester,
      book: makeBook(
        intro:
            '<usehtml><p>你好&amp;世界</p><button>💬 讨论@onclick:js()</button></usehtml>',
      ),
    );

    // 初始在目录 Tab；切到信息 Tab（tap 后先 pump 启动 Tab 切换动画）。
    await tester.tap(find.text(AppStrings.infoTab));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    // 四行卡片：作者/来源/备注/简介。备注我方 Book 尚无 remark 字段 → `--`。
    expect(find.text(AppStrings.author), findsOneWidget);
    expect(find.text('作者甲'), findsOneWidget);
    expect(find.text(AppStrings.source), findsOneWidget);
    // 来源值在头部（只展示）与信息卡片各出现一次；这里限定信息卡片。
    expect(
      find.descendant(of: find.byType(Card), matching: find.text('来源乙')),
      findsOneWidget,
    );
    expect(find.text(AppStrings.bookRemarkLabel), findsOneWidget);
    expect(find.text('--'), findsOneWidget);
    expect(find.text(AppStrings.bookIntroLabel), findsOneWidget);
    // 简介：去 <usehtml> 前缀、去 @onclick:JS 片段（保留按钮文字）。
    expect(find.textContaining('你好&世界'), findsOneWidget);
    expect(find.textContaining('💬 讨论'), findsOneWidget);
    expect(find.textContaining('onclick'), findsNothing);

    // 切到书签 Tab（复用 TocScreen 书签空态）。
    await tester.tap(find.text(AppStrings.bookmarksLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('(╮_╰)'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('章节点击关闭弹层并返回章节 index', (tester) async {
    int? result;
    var gotResult = false;
    await openSheet(
      tester,
      onResult: (value) {
        result = value;
        gotResult = true;
      },
    );

    expect(find.byType(ReaderBookSheet), findsOneWidget);
    await tester.tap(chapterRow('第一章'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(gotResult, isTrue, reason: 'show() 的 Future 应已携章节 index 完成');
    expect(result, 0, reason: '点击第一章应返回真实章节 index 0');
    expect(find.byType(ReaderBookSheet), findsNothing, reason: '点章后弹层应关闭');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('目录页搜索框即时过滤章节', (tester) async {
    await openSheet(tester);

    // 常驻搜索框占位为「搜索章节…」。
    expect(find.text(AppStrings.searchChapters), findsOneWidget);
    expect(chapterRow('第一章'), findsOneWidget);
    expect(chapterRow('第二章'), findsOneWidget);
    expect(chapterRow('第三章'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '第三');
    await tester.pump(const Duration(milliseconds: 350)); // 300ms 防抖
    await tester.pump();

    expect(chapterRow('第三章'), findsOneWidget);
    expect(chapterRow('第一章'), findsNothing);
    expect(chapterRow('第二章'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('目录 Tab 长按关闭弹层并触发全屏目录导航回调', (tester) async {
    ReaderBookSheetTab? openedTab;
    await openSheet(
      tester,
      onOpenFullScreen: (tab) => openedTab = tab,
    );

    await tester.longPress(find.text(AppStrings.catalog));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(openedTab, ReaderBookSheetTab.catalog);
    expect(find.byType(ReaderBookSheet), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  // ===== 审查 P2-1：下载选中章节结果提示语义 =====

  testWidgets('多选下载：部分失败提示成功与失败数量（不再显示裸失败计数）',
      (tester) async {
    when(() => mockApi.cacheDownloadStart(bookUrl, 0, 0))
        .thenAnswer((_) async => 7);
    when(() => mockApi.cacheDownloadStart(bookUrl, 1, 1))
        .thenThrow(Exception('boom'));

    await openSheet(tester);

    // 长按两章进入多选态。
    await tester.longPress(chapterRow('第一章'));
    await tester.pump();
    await tester.longPress(chapterRow('第二章'));
    await tester.pump();

    final downloadButton = find.text(AppStrings.downloadSelectedCount(2));
    expect(downloadButton, findsOneWidget);

    await tester.tap(downloadButton);
    await tester.pump();
    await tester.pump();

    verify(() => mockApi.cacheDownloadStart(bookUrl, 0, 0)).called(1);
    verify(() => mockApi.cacheDownloadStart(bookUrl, 1, 1)).called(1);
    expect(
      find.text(AppStrings.tocQueuedSelectedPartial(1, 1)),
      findsOneWidget,
    );
    expect(find.textContaining('缓存启动失败：2'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('多选下载：全部失败提示下载选中章节失败', (tester) async {
    when(() => mockApi.cacheDownloadStart(bookUrl, 0, 0))
        .thenThrow(Exception('boom'));
    when(() => mockApi.cacheDownloadStart(bookUrl, 1, 1))
        .thenThrow(Exception('boom'));

    await openSheet(tester);

    await tester.longPress(chapterRow('第一章'));
    await tester.pump();
    await tester.longPress(chapterRow('第二章'));
    await tester.pump();

    await tester.tap(find.text(AppStrings.downloadSelectedCount(2)));
    await tester.pump();
    await tester.pump();

    verify(() => mockApi.cacheDownloadStart(bookUrl, 0, 0)).called(1);
    verify(() => mockApi.cacheDownloadStart(bookUrl, 1, 1)).called(1);
    expect(find.text(AppStrings.tocSelectedDownloadFailed), findsOneWidget);
    expect(find.textContaining('缓存启动失败'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  // ===== 审查 P2-2：信息页简介空白实体归一化 =====

  testWidgets('信息页简介空白实体归一化：nbsp/ensp/emsp→空格，thinsp/zwnj/zwj→移除',
      (tester) async {
    await openSheet(
      tester,
      book: makeBook(
        intro: '<p>甲&nbsp;&nbsp;乙&ensp;丙&emsp;丁&thinsp;戊&zwnj;己&zwj;庚</p>',
      ),
    );

    // 切到信息 Tab。
    await tester.tap(find.text(AppStrings.infoTab));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    // &nbsp; 连续两个合并为一个空格；&ensp;/&emsp; 各归一为空格；
    // &thinsp;/&zwnj;/&zwj; 移除 → 甲 乙 丙 丁戊己庚。
    expect(find.text('甲 乙 丙 丁戊己庚'), findsOneWidget);
    expect(find.textContaining('&nbsp;'), findsNothing);
    expect(find.textContaining('&ensp;'), findsNothing);
    expect(find.textContaining('&emsp;'), findsNothing);
    expect(find.textContaining('&thinsp;'), findsNothing);
    expect(find.textContaining('&zwnj;'), findsNothing);
    expect(find.textContaining('&zwj;'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });
}
