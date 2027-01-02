// 阅读页自动翻页行为测试（对齐参考版）
//
// 覆盖：
// 1. 菜单点击自动翻页：开启并关闭菜单；开启时正在朗读先停止朗读；
// 2. 开始朗读时正在自动翻页先停止自动翻页；
// 3. 自动翻页中点击呼出菜单区域 → 打开「自动翻页速度」页（滑条 1~120）；
// 4. 菜单/速度页显示期间暂停计时，关闭后继续；
// 5. 返回键：自动翻页中只停止自动翻页（速度页保持），再返回回主菜单，
//    再返回走原有退出判定；
// 6. 翻页模式到达书末自动停止；滚动模式不自动停止；
// 7. 自动翻页期间长按选字无效，停止后恢复可用；
// 8. 退出阅读页后停止，重新进入不会自动开始（开关不持久化）；
// 9. 顶栏退出按钮直接走退出判定；章节慢加载/图片正文/双页模式/后台/停止按钮等。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/audio/audio_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/reader_book_sheet.dart';
import 'package:flutter_legado/src/screens/reader_config_panel.dart'
    show readerAdvConfigProvider;
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/services/headset_media_button_service.dart';
import 'package:flutter_legado/src/widgets/error_view.dart';
import 'package:flutter_legado/src/widgets/reader/reader_image_dominant_body.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_slider.dart';
import 'package:flutter_legado/src/widgets/reader/reader_page_view.dart';
import 'package:flutter_legado/src/widgets/reader/reader_text_content.dart';

import '../mocks/mocks.dart';

const _book = Book(
  bookUrl: 'https://book.com/auto-page',
  name: '自动翻页书',
  author: '作者A',
  origin: 'https://source-a.com',
  originName: '源A',
);

const _chapters = [
  BookChapter(url: 'https://book.com/auto-page/c1', title: '第一章', index: 0),
  BookChapter(url: 'https://book.com/auto-page/c2', title: '第二章', index: 1),
];

const _threeChapters = [
  ..._chapters,
  BookChapter(url: 'https://book.com/auto-page/c3', title: '第三章', index: 2),
];

final _longContent = List.filled(
  300,
  '这是用于自动翻页测试的正文段落，包含足够多的文字以便分页。',
).join('\n');

/// 记录 stop/startReadAloud 调用的假音频服务
class _FakeAudioNotifier extends AudioNotifier {
  _FakeAudioNotifier({
    String initialBookUrl = '',
    PlayerState initialState = PlayerState.idle,
  }) : _initialBookUrl = initialBookUrl,
       _initialState = initialState;

  final String _initialBookUrl;
  final PlayerState _initialState;
  int stopCalls = 0;
  int startCalls = 0;

  @override
  AudioState build() => AudioState(
    config: TtsConfig(),
    bookUrl: _initialBookUrl,
    state: _initialState,
  );

  @override
  void stop() {
    stopCalls++;
    state = state.copyWith(state: PlayerState.idle);
  }

  @override
  Future<void> startReadAloud({
    required String bookUrl,
    required String bookName,
    int chapterIndex = 0,
    int? startChapterPos,
    String? startParagraphText,
    List<int>? pageStarts,
    bool fromReader = false,
  }) async {
    startCalls++;
  }
}

MockRustApi _stubApi({
  List<BookChapter> chapters = _chapters,
  String content = '',
  Future<String> Function(int chapterIndex)? contentForChapter,
}) {
  final api = MockRustApi();
  when(() => api.getChapters(any())).thenAnswer((_) async => chapters);
  when(() => api.getChapterContentFull(any(), any())).thenAnswer((
    invocation,
  ) async {
    final chapterIndex = invocation.positionalArguments[1] as int;
    if (contentForChapter != null) return contentForChapter(chapterIndex);
    return content;
  });
  when(() => api.getChapterContent(any(), any())).thenAnswer((_) async => '');
  when(() => api.getBookSources()).thenAnswer((_) async => const []);
  when(() => api.getConfig(any())).thenAnswer((_) async => '');
  when(() => api.getBook(any())).thenAnswer((_) async => _book);
  when(
    () => api.getBookmarksByBook(any(), any()),
  ).thenAnswer((_) async => const <Bookmark>[]);
  when(
    () => api.updateReadingProgress(
      bookUrl: any(named: 'bookUrl'),
      chapterIndex: any(named: 'chapterIndex'),
      chapterPos: any(named: 'chapterPos'),
    ),
  ).thenAnswer((_) async {});
  return api;
}

Future<ProviderContainer> _pumpReader(
  WidgetTester tester, {
  List<Override> overrides = const [],
  List<BookChapter> chapters = _chapters,
  String? content,
  Future<String> Function(int chapterIndex)? contentForChapter,
  bool settleAfterOpen = true,
}) async {
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = _stubApi(
    chapters: chapters,
    content: content ?? _longContent,
    contentForChapter: contentForChapter,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [bookApiProvider.overrideWithValue(api), ...overrides],
      child: MaterialApp(
        routes: {AppRoutes.toc: (_) => const Scaffold(body: Text('目录页'))},
        home: const ReaderScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ReaderScreen)),
  );
  await container.read(readerNotifierProvider.notifier).openBook(_book);
  if (settleAfterOpen) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }
  return container;
}

Future<void> _tapCenter(WidgetTester tester) async {
  await tester.tapAt(const Offset(400, 600));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _startAutoPageFromMenu(
  WidgetTester tester,
  ProviderContainer container,
) async {
  expect(container.read(readerNotifierProvider).showControls, isFalse);
  await _tapCenter(tester);
  expect(container.read(readerNotifierProvider).showControls, isTrue);
  await tester.tap(find.byKey(const ValueKey('reader-menu-action-自动翻页')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(container.read(readerNotifierProvider).showControls, isFalse);
}

ReaderPageViewState _pageState(WidgetTester tester) =>
    tester.state<ReaderPageViewState>(find.byType(ReaderPageView));

Finder _liveContentFinder(WidgetTester tester) {
  final index = _pageState(tester).currentPageIndex;
  return find.descendant(
    of: find.byKey(ValueKey('live-$index')),
    matching: find.byType(ReaderTextContent),
  );
}

Offset _pointInFirstLine(WidgetTester tester) {
  final root = _liveContentFinder(tester);
  final finder = find
      .descendant(of: root, matching: find.byType(RichText))
      .first;
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  final local = paragraph.getOffsetForCaret(TextPosition(offset: 3), Rect.zero);
  final next = paragraph.getOffsetForCaret(TextPosition(offset: 4), Rect.zero);
  final point = Offset(
    local.dx + (next.dx - local.dx) * 0.35,
    local.dy + paragraph.size.height / 2,
  );
  return paragraph.localToGlobal(point);
}

void main() {
  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
    });
  });

  testWidgets('菜单点击自动翻页：开启并关闭菜单，按速度翻页且不持久化开关', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.get('reader_adv_auto_page_turn'),
      isNull,
      reason: '自动翻页开关不持久化（不再读写旧键）',
    );

    final beforeIndex = _pageState(tester).currentPageIndex;
    final beforeChapter = container
        .read(readerNotifierProvider)
        .currentChapterIndex;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));
    final afterIndex = _pageState(tester).currentPageIndex;
    final afterChapter = container
        .read(readerNotifierProvider)
        .currentChapterIndex;
    expect(
      afterIndex != beforeIndex || afterChapter != beforeChapter,
      isTrue,
      reason: '到达间隔后应自动翻页',
    );
  });

  testWidgets('开启自动翻页时正在朗读：先停止朗读', (tester) async {
    final audio = _FakeAudioNotifier(
      initialBookUrl: _book.bookUrl,
      initialState: PlayerState.playing,
    );
    final container = await _pumpReader(
      tester,
      overrides: [audioNotifierProvider.overrideWith(() => audio)],
    );
    addTearDown(container.dispose);

    // 朗读条遮挡菜单：先收起朗读面板
    await tester.tap(find.byTooltip(AppStrings.collapseReadAloudPanel));
    await tester.pump();
    await _startAutoPageFromMenu(tester, container);

    expect(audio.stopCalls, 1, reason: '开启自动翻页前停止朗读');
  });

  testWidgets('开始朗读时正在自动翻页：先停止自动翻页', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
      PrefKeys.readAloudByMediaButton: true,
    });
    final audio = _FakeAudioNotifier();
    final container = await _pumpReader(
      tester,
      overrides: [audioNotifierProvider.overrideWith(() => audio)],
    );
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    final originalDebounce = HeadsetMediaButtonService.debounceWindow;
    HeadsetMediaButtonService.debounceWindow = Duration.zero;
    addTearDown(
      () => HeadsetMediaButtonService.debounceWindow = originalDebounce,
    );
    final service = container.read(headsetMediaButtonServiceProvider);
    await service.handleKey(HeadsetMediaKey.toggle);
    await tester.pumpAndSettle();

    expect(audio.startCalls, 1, reason: '耳机键启动朗读链路应被触发');
    // 自动翻页已停止：点击菜单区域展示主菜单（而非「自动翻页速度」页）
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
      reason: '自动翻页已停止，应回到主菜单',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('自动翻页中点击菜单区域 → 速度页；菜单显示期间暂停计时，关闭后继续', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    // 自动翻页中点击呼出菜单的区域 → 打开「自动翻页速度」页
    await _tapCenter(tester);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    expect(find.text('自动翻页速度'), findsWidgets);
    expect(find.text('1s'), findsNWidgets(2));
    // 速度卡片默认折叠：展开后显示 1~120 滑条
    expect(find.byKey(const ValueKey('reader-auto-read-slider')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    final slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(slider.min, 1);
    expect(slider.max, 120);
    expect(slider.divisions, 119);
    expect(slider.value, 1);

    final indexWhileMenu = _pageState(tester).currentPageIndex;
    final chapterWhileMenu = container
        .read(readerNotifierProvider)
        .currentChapterIndex;
    // 速度 1 秒；菜单显示期间暂停计时：2 秒不翻页
    await tester.pump(const Duration(seconds: 2));
    expect(_pageState(tester).currentPageIndex, indexWhileMenu);
    expect(
      container.read(readerNotifierProvider).currentChapterIndex,
      chapterWhileMenu,
    );

    // 返回箭头 → 主菜单（仍暂停）
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-back')));
    await tester.pump();
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(_pageState(tester).currentPageIndex, indexWhileMenu);

    // 关闭菜单后继续计时 → 1 秒后翻页
    container.read(readerNotifierProvider.notifier).hideControls();
    await tester.pump();
    expect(container.read(readerNotifierProvider).showControls, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));
    final afterIndex = _pageState(tester).currentPageIndex;
    final afterChapter = container
        .read(readerNotifierProvider)
        .currentChapterIndex;
    expect(
      afterIndex != indexWhileMenu || afterChapter != chapterWhileMenu,
      isTrue,
      reason: '关闭菜单后继续自动翻页',
    );
  });

  testWidgets('速度页滑条拖动中单键写 autoReadSpeed、松手才完整保存；设置/目录按钮行为', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    // 完整 save() 会写 reader_adv_text_full_justify 等全量键；初始不存在
    expect(
      prefs.get('reader_adv_text_full_justify'),
      isNull,
      reason: '前置条件：尚未执行完整 save()',
    );

    // 速度卡片默认折叠，点击标题区域展开滑条
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-card-title')));
    await tester.pumpAndSettle();
    var slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    slider.onChanged!(120);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(container.read(readerAdvConfigProvider)!.autoReadSpeed, 120);
    expect(find.text('120s'), findsNWidgets(2));
    expect(
      prefs.getInt('autoReadSpeed'),
      120,
      reason: '拖动中即时只写 autoReadSpeed 单键',
    );
    expect(
      prefs.get('reader_adv_text_full_justify'),
      isNull,
      reason: '拖动中未执行完整 save()（否则会写全量配置键）',
    );

    slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    expect(slider.value, 120);
    slider.onChangeEnd!(120);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(prefs.getInt('autoReadSpeed'), 120, reason: '松手后保存');
    expect(
      prefs.getBool('reader_adv_text_full_justify'),
      isTrue,
      reason: '松手后执行完整 save()（全量配置键已写入）',
    );

    slider = tester.widget<ReaderMenuSlider>(
      find.byKey(const ValueKey('reader-auto-read-slider')),
    );
    slider.onChanged!(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(container.read(readerAdvConfigProvider)!.autoReadSpeed, 1);
    expect(find.text('1s'), findsNWidgets(2));
    expect(prefs.getInt('autoReadSpeed'), 1, reason: '拖动中越界值夹取到 1 后即时写单键');
    slider.onChangeEnd!(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(prefs.getInt('autoReadSpeed'), 1);

    // 设置：关闭速度页（隐藏菜单）并打开翻页动画设置
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-settings')));
    await tester.pumpAndSettle();
    expect(container.read(readerNotifierProvider).showControls, isFalse);
    expect(find.text('翻页动画'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    // 目录：关闭速度页（隐藏菜单）并打开目录底部弹层
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-catalog')));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderBookSheet), findsOneWidget);
    expect(container.read(readerNotifierProvider).showControls, isFalse);
    // 关闭弹层（TocScreen 内嵌实例持有 1s 缓存轮询定时器，显式卸载防泄漏）
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('返回键：自动翻页中只停止自动翻页，速度页保持；再返回逐级处理', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    // 1. 自动翻页进行中、速度页打开时按返回键：只停止自动翻页；
    //    阅读页不退出，速度页仍然打开
    navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);

    // 2. 再按一次返回键：速度页返回主菜单
    navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
    );

    // 3. 再按一次返回键：按原有退出判定处理（本用例书在架 → 退出阅读页）
    navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsNothing);
  });

  testWidgets('翻页模式到达书末自动停止', (tester) async {
    final container = await _pumpReader(
      tester,
      chapters: [_chapters.first],
      content: '第一章正文',
    );
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));

    // 自动翻页已停止：点击菜单区域回到主菜单（速度页不再出现）
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
      reason: '翻页模式书末应自动停止',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('滚动模式到达书末不自动停止', (tester) async {
    final container = await _pumpReader(
      tester,
      chapters: [_chapters.first],
      content: '第一章正文',
    );
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    container
        .read(readerNotifierProvider.notifier)
        .updatePageTurnMode(PageTurnMode.scroll);
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 400));

    // 仍处于自动翻页：点击菜单区域打开速度页
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-auto-read-page')),
      findsOneWidget,
      reason: '滚动模式书末不自动停止',
    );
  });

  testWidgets('自动翻页期间长按选字无效（不出现选区/手柄）', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 60,
      PrefKeys.clickActionMiddleCenter: 0,
    });
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    await tester.longPressAt(_pointInFirstLine(tester));
    await tester.pump();

    final state = tester.state<ReaderTextContentState>(
      _liveContentFinder(tester).first,
    );
    expect(state.debugSelectionText, isNull, reason: '自动翻页期间不建立选区');
    expect(
      find.byKey(const ValueKey('reader-selection-handle-end')),
      findsNothing,
    );
    expect(
      container.read(readerNotifierProvider).showControls,
      isFalse,
      reason: '长按不应触发展开菜单',
    );
  });

  testWidgets('退出阅读页停止自动翻页，重新进入不会自动开始', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final api = _stubApi(content: _longContent);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<Route<dynamic>>(
                      builder: (_) => const ReaderScreen(),
                    ),
                  ),
                  child: const Text('进入阅读'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入阅读'));
    await tester.pumpAndSettle();
    var container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container.read(readerNotifierProvider.notifier).openBook(_book);
    await tester.pumpAndSettle();
    await _startAutoPageFromMenu(tester, container);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    // 第一次返回：停止自动翻页，留在阅读页
    navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(container.read(readerNotifierProvider).showControls, isFalse);
    // 第二次返回：退出阅读页
    navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsNothing);

    // 重新进入同一本书：自动翻页不会自动开始
    await tester.tap(find.text('进入阅读'));
    await tester.pumpAndSettle();
    container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container.read(readerNotifierProvider.notifier).openBook(_book);
    await tester.pumpAndSettle();

    final beforeIndex = _pageState(tester).currentPageIndex;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      _pageState(tester).currentPageIndex,
      beforeIndex,
      reason: '重新进入不自动开始翻页',
    );
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
      reason: '重新进入后点击菜单区域展示主菜单（未处于自动翻页）',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('顶栏退出按钮：自动翻页进行中直接走退出判定', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    // 展开主菜单以显示顶栏退出按钮（自动翻页状态仍在）
    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pumpAndSettle();
    expect(find.byTooltip(AppStrings.back), findsOneWidget);

    await tester.tap(find.byTooltip(AppStrings.back));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsNothing);
  });

  testWidgets('顶栏退出按钮：速度页打开时直接走退出判定', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    // 顶栏返回按钮点击层（顶栏点击层与背景层分离后不再挂在背景 Material 下）
    final topBack = find.byKey(const ValueKey('reader-topbar-back-hit'));
    expect(topBack, findsOneWidget);

    await tester.tap(topBack);
    await tester.pumpAndSettle();
    expect(find.byType(ReaderScreen), findsNothing);
  });

  testWidgets('章节慢加载：加载期间不跳章/不误停，完成后继续并在真正书末停止', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
      'reader_flip_mode_name': 'none',
    });
    final completer = Completer<String>();
    final requested = <int>[];
    Future<String> load(int chapterIndex) async {
      requested.add(chapterIndex);
      if (chapterIndex == 0) return _longContent;
      if (chapterIndex == 1) return completer.future;
      return '第三章正文';
    }

    final container = await _pumpReader(
      tester,
      chapters: _threeChapters,
      contentForChapter: load,
    );
    addTearDown(container.dispose);
    expect(
      container.read(readerNotifierProvider).pageTurnMode,
      PageTurnMode.none,
    );

    final pageState = _pageState(tester);
    expect(pageState.pageCount, greaterThan(1));
    pageState.goToPage(pageState.pageCount - 1);
    await tester.pumpAndSettle();

    await _startAutoPageFromMenu(tester, container);
    // 第一个间隔：翻到第 1 章（内容加载挂起）
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(container.read(readerNotifierProvider).isLoading, isTrue);
    final requestsWhileLoading = List<int>.of(requested);

    // 加载耗时超过翻页间隔：不再次触发切章，也不提前停止
    await tester.pump(const Duration(seconds: 2));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      container.read(readerNotifierProvider).currentChapterIndex,
      1,
      reason: '加载期间不得再次调用 nextChapter 跳章',
    );
    expect(container.read(readerNotifierProvider).isLoading, isTrue);
    expect(requested, requestsWhileLoading, reason: '加载期间不得再次请求正文/跳章');

    // 加载完成：从新章（第 1 章）继续翻页
    completer.complete('第二章正文');
    await tester.pumpAndSettle();
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(container.read(readerNotifierProvider).isLoading, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(
      container.read(readerNotifierProvider).currentChapterIndex,
      2,
      reason: '加载完成后自动翻页从新章继续，不跳过第 2 章',
    );

    // 第 3 章是最后一章且仅一页：到达真正的书末后自动停止
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('图片主导正文：点击自动翻页不进入自动翻页，菜单保持原样', (tester) async {
    final container = await _pumpReader(
      tester,
      content: '<img src="https://cdn.example.com/a.jpg">',
      settleAfterOpen: false,
    );
    addTearDown(container.dispose);
    expect(find.byType(ReaderPageView), findsNothing);

    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(readerNotifierProvider).showControls, isTrue);

    final autoAction = find.byKey(const ValueKey('reader-menu-action-自动翻页'));
    expect(autoAction, findsOneWidget);
    await tester.tap(autoAction);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      container.read(readerNotifierProvider).showControls,
      isTrue,
      reason: '无分页视图不开启自动翻页，菜单保持原样',
    );
    expect(
      find.descendant(
        of: autoAction,
        matching: find.byIcon(Symbols.play_arrow),
      ),
      findsOneWidget,
      reason: '仍为未开启态（play 图标）',
    );
  });

  testWidgets('双页模式：奇数页序号 + 奇数总页数时仍可继续翻页', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
      'doubleHorizontalPage': 1,
      'reader_flip_mode_name': 'none',
    });
    // 3 页内容（双页模式总页数为奇数，第 2 页为独立右/左单页）
    final content = List.filled(32, '双页模式测试正文内容，用于生成奇数总页数的章节。').join('\n');
    final container = await _pumpReader(
      tester,
      chapters: [_chapters.first],
      content: content,
    );
    addTearDown(container.dispose);
    final pageState = _pageState(tester);
    expect(pageState.pageCount, 3, reason: '前置条件：生成奇数 3 页');
    pageState.goToPage(1);
    await tester.pumpAndSettle();
    expect(pageState.currentPageIndex, 1);

    await _startAutoPageFromMenu(tester, container);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      pageState.currentPageIndex,
      2,
      reason: '奇数页序号 1 应能翻到下一屏（页 2），不得误判书末停止',
    );
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
  });

  testWidgets('应用切到后台（paused）时自动翻页停止', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    final index = _pageState(tester).currentPageIndex;
    await tester.pump(const Duration(seconds: 2));
    expect(_pageState(tester).currentPageIndex, index);
    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
      reason: '后台回来后自动翻页已停止，点击菜单区域展示主菜单',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('速度页点击停止：自动翻页停止、菜单关闭、之后不再翻页', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-stop')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(readerNotifierProvider).showControls, isFalse);

    final index = _pageState(tester).currentPageIndex;
    final chapter = container.read(readerNotifierProvider).currentChapterIndex;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 400));
    expect(_pageState(tester).currentPageIndex, index);
    expect(container.read(readerNotifierProvider).currentChapterIndex, chapter);

    await _tapCenter(tester);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('关闭速度页淡出期间保持速度页样式，重新打开显示主菜单', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-auto-read-stop')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(container.read(readerNotifierProvider).showControls, isFalse);
    expect(
      find.byKey(const ValueKey('reader-auto-read-page')),
      findsOneWidget,
      reason: '菜单收起淡出期间仍保持速度页内容',
    );
    expect(
      find.byKey(const ValueKey('reader-bottom-panel-floating')),
      findsOneWidget,
      reason: '默认浮动底栏，速度页淡出期间保持同样浮动形态',
    );

    await tester.pump(const Duration(milliseconds: 220));
    expect(
      find.byKey(const ValueKey('reader-auto-read-page')),
      findsNothing,
      reason: '淡出结束后面板卸载',
    );

    // 重新打开菜单：路由已重置为主菜单
    await _tapCenter(tester);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
      reason: '重新打开菜单应显示主菜单',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-bottom-panel-floating')),
      findsOneWidget,
      reason: '主菜单恢复默认浮动底栏样式（参考版 3.26.34）',
    );
  });

  testWidgets('滚动模式短正文：点击正文下方空白可呼出菜单/速度页', (tester) async {
    final container = await _pumpReader(
      tester,
      chapters: [_chapters.first],
      content: '第一章正文',
    );
    addTearDown(container.dispose);
    container
        .read(readerNotifierProvider.notifier)
        .updatePageTurnMode(PageTurnMode.scroll);
    await tester.pumpAndSettle();

    // 未自动翻页：空白区域点击 → 主菜单
    await _tapCenter(tester);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
    );
    container.read(readerNotifierProvider.notifier).hideControls();
    await tester.pump();

    // 自动翻页中：同一空白区域点击 → 速度页
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
  });

  testWidgets('自动翻页停止后长按选字恢复可用', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 60,
      PrefKeys.clickActionMiddleCenter: 0,
    });
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);

    // 停止自动翻页
    tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await tester.pumpAndSettle();
    expect(container.read(readerNotifierProvider).showControls, isFalse);

    await tester.longPressAt(_pointInFirstLine(tester));
    await tester.pumpAndSettle();
    final state = tester.state<ReaderTextContentState>(
      _liveContentFinder(tester).first,
    );
    expect(state.debugSelectionText, isNotNull, reason: '自动翻页停止后长按应恢复选区');
  });

  testWidgets('章节加载失败：自动翻页停止、显示错误状态且不反复重试跳章', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
      'reader_flip_mode_name': 'none',
    });
    final requested = <int>[];
    Future<String> load(int chapterIndex) async {
      requested.add(chapterIndex);
      if (chapterIndex == 0) return _longContent;
      if (chapterIndex == 1) throw StateError('load failed');
      return '第三章正文';
    }

    final container = await _pumpReader(
      tester,
      chapters: _threeChapters,
      contentForChapter: load,
    );
    addTearDown(container.dispose);
    final pageState = _pageState(tester);
    pageState.goToPage(pageState.pageCount - 1);
    await tester.pumpAndSettle();

    await _startAutoPageFromMenu(tester, container);
    // 第一个间隔：翻到第 1 章，正文加载失败
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(container.read(readerNotifierProvider).isLoading, isFalse);
    expect(container.read(readerNotifierProvider).error, isNotNull);
    expect(find.byType(ErrorView), findsOneWidget);
    final requestsAfterFailure = List<int>.of(requested);

    // 下一个间隔：章号不一致 → 停止自动翻页，不重试跳章
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 50));
    expect(requested, requestsAfterFailure, reason: '加载失败后不得反复重试/跳章');
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 50));
    expect(requested, requestsAfterFailure);

    // 自动翻页已停止：展开菜单应有未开启态 play 图标
    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final autoAction = find.byKey(const ValueKey('reader-menu-action-自动翻页'));
    expect(
      find.descendant(
        of: autoAction,
        matching: find.byIcon(Symbols.play_arrow),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('文字书自动翻页进入图片主导章节后停止', (tester) async {
    SharedPreferences.setMockInitialValues({
      'enableReadRecord': false,
      'autoReadSpeed': 1,
      PrefKeys.clickActionMiddleCenter: 0,
      'reader_flip_mode_name': 'none',
    });
    Future<String> load(int chapterIndex) async {
      if (chapterIndex == 0) return _longContent;
      return '<img src="https://cdn.example.com/a.jpg">';
    }

    final container = await _pumpReader(tester, contentForChapter: load);
    addTearDown(container.dispose);
    final pageState = _pageState(tester);
    pageState.goToPage(pageState.pageCount - 1);
    await tester.pumpAndSettle();

    await _startAutoPageFromMenu(tester, container);
    // 第一个间隔：进入第 2 章（图片主导）
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(find.byType(ReaderPageView), findsNothing);
    expect(find.byType(ReaderImageDominantBody), findsOneWidget);

    // 下一个间隔：分页视图为 null → 停止自动翻页
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    container.read(readerNotifierProvider.notifier).toggleControls();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final autoAction = find.byKey(const ValueKey('reader-menu-action-自动翻页'));
    expect(
      find.descendant(
        of: autoAction,
        matching: find.byIcon(Symbols.play_arrow),
      ),
      findsOneWidget,
      reason: '进入图片主导章节后自动翻页应停止（保持未开启 play 图标）',
    );
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
  });

  testWidgets('速度页每次打开默认折叠（不保留上次展开状态）', (tester) async {
    final container = await _pumpReader(tester);
    addTearDown(container.dispose);
    await _startAutoPageFromMenu(tester, container);
    await _tapCenter(tester);
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    // 点击卡片左侧标题可见区域（避开右侧步进按钮）展开
    final cardRect = tester.getRect(
      find.byKey(const ValueKey('reader-auto-read-card')),
    );
    await tester.tapAt(Offset(cardRect.left + 48, cardRect.center.dy));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsOneWidget,
    );

    // 返回主菜单后再次进入速度页：恢复默认折叠
    await tester.tap(find.byKey(const ValueKey('reader-auto-read-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-menu-action-自动翻页')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('reader-menu-action-自动翻页')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('reader-auto-read-page')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-auto-read-slider')),
      findsNothing,
      reason: '重新打开速度页应默认折叠',
    );
  });
}
