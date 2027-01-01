// 阅读菜单进度滑条与章节切换交互测试
//
// 覆盖：
// 1. 页模式拖动：拖动过程连续跳页，松手结束；
// 2. 章节模式拖动：拖动不跳章，松手恰好跳一次，菜单保持显示；
// 3. 章节模式松手后滑条保持目标位置（等当前章节追上再清除临时值）；
// 4. 拖动被取消后拖动状态复位、外观恢复、不跳章；
// 5. 菜单由显示变隐藏时复位拖动状态；
// 6. 页模式但页数不可用时回退按章显示/跳章；
// 7. 拖动时仅底部面板背景不透明度降低（顶栏背景不变），图标/文字不变淡；
// 8. 「上一章」跳到上一章开头（toLast=false），「下一章」跳到下一章开头，
//    菜单保持显示。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_panel.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_slider.dart';

import '../mocks/mocks.dart';

const _book = Book(
  bookUrl: 'https://book.com/progress-interaction',
  name: '交互测试书',
  author: '作者P',
  origin: 'https://source-p.com',
  originName: '测试源',
  durChapterIndex: 0,
);

const _chapters = [
  BookChapter(
    url: 'https://book.com/progress-interaction/c1',
    title: '第一章',
    index: 0,
  ),
  BookChapter(
    url: 'https://book.com/progress-interaction/c2',
    title: '第二章',
    index: 1,
  ),
];

const _threeChapters = [
  ..._chapters,
  BookChapter(
    url: 'https://book.com/progress-interaction/c3',
    title: '第三章',
    index: 2,
  ),
];

class _CountingReaderNotifier extends ReaderNotifier {
  final List<int> goToChapterTargets = [];
  final List<bool> goToChapterHideControls = [];
  final List<bool> prevChapterToLast = [];
  int nextChapterCalls = 0;

  /// 为 true 时 goToChapter 只记录不真正切章：用于构造「松手后当前章节
  /// 停在原处，随后才变成目标以外的章节」的场景
  bool holdGoToChapter = false;

  @override
  Future<void> goToChapter(int index, {bool hideControls = true}) {
    goToChapterTargets.add(index);
    goToChapterHideControls.add(hideControls);
    if (holdGoToChapter) return Future<void>.value();
    return super.goToChapter(index, hideControls: hideControls);
  }

  @override
  Future<void> prevChapter({bool toLast = true}) {
    prevChapterToLast.add(toLast);
    return super.prevChapter(toLast: toLast);
  }

  @override
  Future<void> nextChapter() {
    nextChapterCalls++;
    return super.nextChapter();
  }
}

void main() {
  late MockRustApi mockApi;

  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    stubEmptyWebdavServers(mockApi);
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => _chapters);
    when(
      () => mockApi.getChapterContentFull(any(), any()),
    ).thenAnswer((_) async => '正文内容');
    when(
      () => mockApi.getChapterContent(any(), any()),
    ).thenAnswer((_) async => '');
    when(() => mockApi.getBookSources()).thenAnswer((_) async => const []);
    when(() => mockApi.getConfig(any())).thenAnswer((_) async => '');
    when(() => mockApi.getBook(any())).thenAnswer((_) async => _book);
    when(
      () => mockApi.updateReadingProgress(
        bookUrl: any(named: 'bookUrl'),
        chapterIndex: any(named: 'chapterIndex'),
        chapterPos: any(named: 'chapterPos'),
      ),
    ).thenAnswer((_) async {});
  });

  Future<({ProviderContainer container, _CountingReaderNotifier notifier})>
  pumpMenu(
    WidgetTester tester, {
    String progressBehavior = 'chapter',
    ValueChanged<int>? onSeekPage,
    ValueNotifier<bool>? visibleNotifier,
    List<BookChapter> chapters = _chapters,
  }) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    when(() => mockApi.getChapters(any())).thenAnswer((_) async => chapters);
    final visible = visibleNotifier ?? ValueNotifier<bool>(true);
    if (visibleNotifier == null) {
      addTearDown(visible.dispose);
    }
    final container = ProviderContainer(
      overrides: [
        bookApiProvider.overrideWithValue(mockApi),
        readerNotifierProvider.overrideWith(_CountingReaderNotifier.new),
      ],
    );
    addTearDown(container.dispose);
    final notifier =
        container.read(readerNotifierProvider.notifier)
            as _CountingReaderNotifier;
    await notifier.openBook(_book);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(padding: const EdgeInsets.only(top: 24)),
              child: Scaffold(
                body: Stack(
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: visible,
                      builder: (context, value, _) => ReaderMenuPanel(
                        visible: value,
                        onBack: () {},
                        onAddBookmark: () {},
                        onOpenCatalog: () {},
                        onOpenSettings: () {},
                        onOpenAdvancedConfig: () {},
                        onOpenContentSearch: () {},
                        onReadAloud: () {},
                        onToggleAutoPage: () {},
                        onOpenReplaceRules: () {},
                        progressBehavior: progressBehavior,
                        onSeekPage: onSeekPage,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return (container: container, notifier: notifier);
  }

  Finder sliderFinder() => find.byKey(const ValueKey('reader-progress-slider'));

  double sliderValue(WidgetTester tester) =>
      tester.widget<ReaderMenuSlider>(sliderFinder()).value;

  Future<TestGesture> dragSliderRight(
    WidgetTester tester, {
    bool release = true,
  }) async {
    final rect = tester.getRect(sliderFinder());
    final gesture = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + 96, rect.center.dy));
    await tester.pump();
    await gesture.moveTo(Offset(rect.right - 16, rect.center.dy));
    await tester.pump();
    if (release) {
      await gesture.up();
    }
    return gesture;
  }

  testWidgets('页模式拖动：拖动过程中连续触发跳页，松手后结束', (tester) async {
    final seekCalls = <int>[];
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'page',
      onSeekPage: seekCalls.add,
    );
    ctx.notifier.updateChapterPageCount(0, 5);
    await tester.pump();

    final slider = tester.widget<ReaderMenuSlider>(sliderFinder());
    expect(slider.enabled, isTrue);
    expect(slider.semanticValue, contains('页'));

    final gesture = await dragSliderRight(tester, release: false);
    final duringDrag = List<int>.of(seekCalls);
    expect(
      duringDrag.length,
      greaterThanOrEqualTo(2),
      reason: '拖动过程中连续触发跳页',
    );
    expect(duringDrag.toSet().length, greaterThanOrEqualTo(2));

    await gesture.up();
    await tester.pump();
    expect(seekCalls.last, 4, reason: '松手跳到最终目标页');
    final countAfterUp = seekCalls.length;
    await tester.pump(const Duration(milliseconds: 100));
    expect(seekCalls.length, countAfterUp, reason: '松手后不再继续触发');
  });

  testWidgets('章节模式拖动：不跳章；松手恰好跳一次，菜单保持显示，滑条保持目标', (
    tester,
  ) async {
    final ctx = await pumpMenu(tester, progressBehavior: 'chapter');
    ctx.notifier.toggleControls();
    await tester.pump();
    expect(
      ctx.container.read(readerNotifierProvider).showControls,
      isTrue,
    );

    final gesture = await dragSliderRight(tester, release: false);
    expect(
      ctx.notifier.goToChapterTargets,
      isEmpty,
      reason: '章节模式拖动过程中不触发跳章',
    );
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      0,
    );
    expect(sliderValue(tester), 1.0, reason: '拖动预览到目标章节');

    await gesture.up();
    await tester.pump();
    expect(
      ctx.notifier.goToChapterTargets,
      [1],
      reason: '松手后恰好跳转一次到目标章节',
    );
    expect(ctx.notifier.goToChapterHideControls, [false]);
    // 状态尚未追上目标前滑条保持在目标位置（不回弹到旧章节）
    expect(sliderValue(tester), 1.0, reason: '松手后滑条保持在目标位置');

    await tester.pumpAndSettle();
    expect(ctx.notifier.goToChapterTargets, [1]);
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      1,
    );
    expect(
      ctx.container.read(readerNotifierProvider).showControls,
      isTrue,
      reason: '章节模式松手跳章后菜单仍然显示',
    );
    expect(sliderFinder(), findsOneWidget);
    expect(sliderValue(tester), 1.0, reason: '章节加载完成后滑条仍在目标章节');
  });

  testWidgets('拖动被取消：拖动状态复位，菜单恢复未拖动时的样子，不跳章', (tester) async {
    final ctx = await pumpMenu(tester, progressBehavior: 'chapter');
    final beforeTopColor = tester
        .widget<Material>(find.byKey(const ValueKey('reader-topbar-surface')))
        .color!;
    final beforeSlider = sliderValue(tester);

    final gesture = await dragSliderRight(tester, release: false);
    // [DEF-545-03] 拖动变淡只作用于底部面板背景
    final duringBottomColor = tester
        .widget<Material>(
          find.byKey(const ValueKey('reader-bottom-panel-surface')),
        )
        .color!;
    expect(duringBottomColor.a, closeTo(0.3, 0.01));

    await gesture.cancel();
    await tester.pump();

    expect(ctx.notifier.goToChapterTargets, isEmpty, reason: '取消不跳章');
    expect(sliderValue(tester), beforeSlider, reason: '滑条回到未拖动位置');
    final afterTopColor = tester
        .widget<Material>(find.byKey(const ValueKey('reader-topbar-surface')))
        .color!;
    expect(afterTopColor, beforeTopColor, reason: '外观恢复到未拖动时的样子');
    expect(
      tester
          .widget<Material>(
            find.byKey(const ValueKey('reader-bottom-panel-surface')),
          )
          .color!
          .a,
      closeTo(0.85, 0.01),
      reason: '底栏背景不透明度恢复',
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-drag-dim')),
      findsNothing,
    );
  });

  testWidgets('拖动过程中菜单隐藏后抬起手指：拖动状态复位、不跳章、不残留变淡', (
    tester,
  ) async {
    final visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'chapter',
      visibleNotifier: visible,
    );
    ctx.notifier.updatePosition(3);
    await tester.pump();
    final beforeSlider = sliderValue(tester);

    final gesture = await dragSliderRight(tester, release: false);
    // [DEF-545-03] 拖动变淡只作用于底部面板背景
    expect(
      tester
          .widget<Material>(
            find.byKey(const ValueKey('reader-bottom-panel-surface')),
          )
          .color!
          .a,
      closeTo(0.3, 0.01),
      reason: '拖动中底部面板变淡',
    );

    // 菜单由显示变为隐藏（动画淡出期间仍可检查状态已被复位）
    visible.value = false;
    await tester.pump();
    expect(
      tester
          .widget<Material>(
            find.byKey(const ValueKey('reader-bottom-panel-surface')),
          )
          .color!
          .a,
      closeTo(0.85, 0.01),
      reason: '隐藏时复位拖动标记/变淡效果',
    );
    expect(
      sliderValue(tester),
      beforeSlider,
      reason: '隐藏时复位拖动临时值',
    );
    // 菜单隐藏后才抬起手指：不得提交跳章
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      ctx.notifier.goToChapterTargets,
      isEmpty,
      reason: '菜单已隐藏时抬起手指不触发跳章',
    );
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterPos,
      3,
      reason: '未重新加载本章/回到章首',
    );

    visible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(sliderFinder(), findsOneWidget);
    expect(
      tester
          .widget<Material>(
            find.byKey(const ValueKey('reader-topbar-surface')),
          )
          .color!
          .a,
      closeTo(0.85, 0.01),
      reason: '重新打开菜单不残留变淡效果',
    );
  });

  testWidgets('页模式松手后进入按页章节：章节目标不被误当页码，滑条位置正确', (
    tester,
  ) async {
    final seekCalls = <int>[];
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'page',
      onSeekPage: seekCalls.add,
    );
    // 当前章 1 页（回退按章显示）；目标章 1 已缓存 5 页
    ctx.notifier.updateChapterPageCount(0, 1);
    ctx.notifier.updateChapterPageCount(1, 5);
    await tester.pump();
    expect(tester.widget<ReaderMenuSlider>(sliderFinder()).divisions, 1);
    expect(
      tester.widget<ReaderMenuSlider>(sliderFinder()).semanticValue,
      contains('章'),
    );

    final gesture = await dragSliderRight(tester, release: false);
    await gesture.up();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      1,
    );
    final slider = tester.widget<ReaderMenuSlider>(sliderFinder());
    expect(slider.divisions, 4, reason: '目标章进入按页模式');
    expect(slider.semanticValue, contains('页'));
    expect(
      slider.value,
      0.0,
      reason: '模式切换清除按章目标，停在当前页 0 而非错位到页码 1',
    );
    expect(seekCalls, isEmpty, reason: '按章跳转不走按页回调');
  });

  testWidgets('章节模式在当前章节松手：不重新加载本章、不回到章首', (tester) async {
    final ctx = await pumpMenu(tester, progressBehavior: 'chapter');
    ctx.notifier.updatePosition(3);
    await tester.pump();

    final rect = tester.getRect(sliderFinder());
    final gesture = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + 70, rect.center.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      ctx.notifier.goToChapterTargets,
      isEmpty,
      reason: '目标仍是当前章节，不调用 goToChapter',
    );
    final state = ctx.container.read(readerNotifierProvider);
    expect(state.currentChapterIndex, 0);
    expect(state.currentChapterPos, 3, reason: '不回到章节开头');
  });

  testWidgets('多指拖动：第二根手指抬起不提前结束，主手指抬起才提交', (tester) async {
    final ctx = await pumpMenu(tester, progressBehavior: 'chapter');
    final rect = tester.getRect(sliderFinder());
    final main = await tester.startGesture(
      Offset(rect.left + 24, rect.center.dy),
    );
    await tester.pump();
    await main.moveTo(Offset(rect.left + 100, rect.center.dy));
    await tester.pump();
    final second = await tester.startGesture(
      Offset(rect.right - 24, rect.center.dy),
    );
    await tester.pump();
    await second.up();
    await tester.pump();
    expect(
      ctx.notifier.goToChapterTargets,
      isEmpty,
      reason: '非发起拖动的第二根手指抬起不得结束拖动',
    );
    await main.up();
    await tester.pumpAndSettle();
    expect(
      ctx.notifier.goToChapterTargets,
      [1],
      reason: '主手指抬起才提交一次跳章',
    );
  });

  testWidgets('页模式但页数不可用：进度条退回按章显示与跳章', (tester) async {
    final seekCalls = <int>[];
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'page',
      onSeekPage: seekCalls.add,
    );
    // 未调用 updateChapterPageCount：页数为 0，应回退章节模式
    final slider = tester.widget<ReaderMenuSlider>(sliderFinder());
    expect(slider.enabled, isTrue, reason: '不应整条禁用');
    expect(slider.divisions, 1, reason: '两章 → divisions=1');
    expect(slider.semanticValue, contains('章'));

    final gesture = await dragSliderRight(tester, release: false);
    expect(ctx.notifier.goToChapterTargets, isEmpty);
    await gesture.up();
    await tester.pump();
    expect(seekCalls, isEmpty, reason: '回退后不走按页跳转');
    expect(ctx.notifier.goToChapterTargets, [1]);
    await tester.pumpAndSettle();
  });

  testWidgets('拖动变淡：仅降低底部面板背景不透明度（顶栏不变），图标与文字不变淡', (
    tester,
  ) async {
    await pumpMenu(tester, progressBehavior: 'chapter');
    Color topColor() => tester
        .widget<Material>(find.byKey(const ValueKey('reader-topbar-surface')))
        .color!;
    Color bottomColor() => tester
        .widget<Material>(
          find.byKey(const ValueKey('reader-bottom-panel-surface')),
        )
        .color!;
    final bookTextBefore = tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
            matching: find.text('交互测试书'),
          ),
        )
        .style
        ?.color;

    final gesture = await dragSliderRight(tester, release: false);
    // [DEF-545-03] 参考版 3.26.34：拖动时只有底部面板背景变淡，顶栏背景
    // 保持常驻不透明度
    expect(topColor().a, closeTo(0.85, 0.01), reason: '顶栏背景不变淡（85%）');
    expect(bottomColor().a, closeTo(0.3, 0.01), reason: '底栏背景 alpha ≤ 30%');
    // 内容层没有整体 Opacity/AnimatedOpacity 变淡
    expect(
      find.byKey(const ValueKey('reader-topbar-drag-dim')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-bottom-actions-drag-dim')),
      findsNothing,
    );
    final bookTextDuring = tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
            matching: find.text('交互测试书'),
          ),
        )
        .style
        ?.color;
    expect(bookTextDuring, bookTextBefore, reason: '文字颜色/不透明度不变');
    final prevIconBeforeColors = tester
        .widgetList<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey('reader-progress-prev-chapter')),
            matching: find.byType(Icon),
          ),
        )
        .map((i) => i.color)
        .toList();
    expect(prevIconBeforeColors, isNotEmpty);
    expect(
      tester
          .widgetList<Icon>(
            find.descendant(
              of: find.byKey(const ValueKey('reader-menu-action-设置')),
              matching: find.byType(Icon),
            ),
          )
          .every((icon) => icon.color != null),
      isTrue,
    );

    await gesture.cancel();
    await tester.pump();
    expect(topColor().a, closeTo(0.85, 0.01), reason: '顶栏背景全程不变');
    expect(bottomColor().a, closeTo(0.85, 0.01));
  });

  testWidgets('上一章跳上一章开头、下一章跳下一章开头，菜单保持显示', (tester) async {
    final ctx = await pumpMenu(tester, progressBehavior: 'chapter');
    ctx.notifier.toggleControls();
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey('reader-progress-next-chapter')),
    );
    await tester.pumpAndSettle();
    expect(ctx.notifier.nextChapterCalls, 1);
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      1,
    );
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterPos,
      0,
      reason: '下一章跳到下一章开头',
    );
    expect(find.byKey(const ValueKey('reader-progress-row')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('reader-progress-prev-chapter')),
    );
    await tester.pumpAndSettle();
    expect(
      ctx.notifier.prevChapterToLast,
      [false],
      reason: '菜单「上一章」按钮跳到上一章开头（toLast=false）',
    );
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      0,
    );
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterPos,
      0,
      reason: '上一章停在开头而非 -1 哨兵末页',
    );
    expect(
      ctx.container.read(readerNotifierProvider).showControls,
      isTrue,
      reason: '菜单保持显示',
    );
    expect(find.byKey(const ValueKey('reader-progress-row')), findsOneWidget);
  });

  testWidgets('松手后当前章节变成目标以外的章节：清除记住的目标，滑条回到真实位置', (
    tester,
  ) async {
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'chapter',
      chapters: _threeChapters,
    );
    // 松手后不让跳转立即生效：当前章节停在 0，便于构造「被换成目标以外」
    ctx.notifier.holdGoToChapter = true;

    final gesture = await dragSliderRight(tester, release: false);
    expect(sliderValue(tester), 2.0, reason: '拖动预览到最后一章');
    await gesture.up();
    await tester.pump();
    expect(ctx.notifier.goToChapterTargets, [2]);
    expect(sliderValue(tester), 2.0, reason: '松手后滑条保持在目标章节');

    // 当前章节变成 1（既不是松手时的 0，也不是记住的目标 2）：
    // 记住的目标失效，滑条回到真实位置（章节 1）
    await ctx.notifier.nextChapter();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterIndex,
      1,
    );
    expect(
      sliderValue(tester),
      1.0,
      reason: '目标以外的章节出现后清除记住的目标，滑条跟随真实章节',
    );
  });

  testWidgets('拖动过程中显示模式变化（按章 → 按页）：结束本次拖动且不提交跳转', (tester) async {
    final seekCalls = <int>[];
    final ctx = await pumpMenu(
      tester,
      progressBehavior: 'page',
      onSeekPage: seekCalls.add,
    );
    // 当前章 1 页 → 进度条退回按章显示
    ctx.notifier.updateChapterPageCount(0, 1);
    await tester.pump();
    expect(
      tester.widget<ReaderMenuSlider>(sliderFinder()).semanticValue,
      contains('章'),
    );

    // [DEF-545-03] 拖动变淡只作用于底部面板背景，以它为拖动状态的可观察量
    Color bottomColor() => tester
        .widget<Material>(
          find.byKey(const ValueKey('reader-bottom-panel-surface')),
        )
        .color!;

    final gesture = await dragSliderRight(tester, release: false);
    expect(bottomColor().a, closeTo(0.3, 0.01), reason: '拖动中背景变淡');
    expect(ctx.notifier.goToChapterTargets, isEmpty);

    // 拖动过程中当前章页数就绪：显示模式由按章切到按页
    ctx.notifier.updateChapterPageCount(0, 5);
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<ReaderMenuSlider>(sliderFinder()).semanticValue,
      contains('页'),
    );
    expect(
      bottomColor().a,
      closeTo(0.85, 0.01),
      reason: '模式变化后立即结束拖动，背景恢复',
    );

    // 继续移动并松开手指：本次拖动已结束，不再按新语义提交任何跳转
    final rect = tester.getRect(sliderFinder());
    await gesture.moveTo(Offset(rect.right - 8, rect.center.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(seekCalls, isEmpty, reason: '已结束的拖动不按页提交');
    expect(ctx.notifier.goToChapterTargets, isEmpty, reason: '也不按章提交');
    expect(
      ctx.container.read(readerNotifierProvider).currentChapterPos,
      0,
      reason: '停留在原页',
    );
  });
}
