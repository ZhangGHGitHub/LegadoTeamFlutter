// 阅读菜单主界面布局测试（对照参考版 3.26.34 默认样式 360×640）
//
// 覆盖：默认浮动底部面板（16dp 边距/48dp 点击盒）、顶栏按钮点击区、
// 书名行/章节标题与来源行 48dp 点击范围、亮度行、进度行、浮动图标行位置、
// 非默认全宽贴底/带文字按钮形态、横屏滚动、速度页隐藏图标行；图标行与
// 底栏按钮选中态；章节标题长按/来源菜单交互。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/widgets/reader/reader_menu_panel.dart';

import '../mocks/mocks.dart';

const _onlineBook = Book(
  bookUrl: 'https://book.com/layout-online',
  name: '菜单测试书',
  author: '作者M',
  origin: 'https://source-m.com',
  originName: '测试源',
  durChapterIndex: 0,
);

const _localTxtBook = Book(
  bookUrl: 'file:///books/layout.txt',
  name: '本地TXT书',
  author: '作者L',
  origin: BookType.localTag,
  originName: 'layout.txt',
  durChapterIndex: 0,
);

const _chapters = [
  BookChapter(
    url: 'https://book.com/layout-online/c1',
    title: '第一章 标题',
    index: 0,
  ),
  BookChapter(
    url: 'https://book.com/layout-online/c2',
    title: '第二章 标题',
    index: 1,
  ),
];

/// 顶栏按钮节点框断言（DEF-545-02）
///
/// 设备验收要求：所有顶栏按钮的无障碍/点击节点框高统一 40dp（y24~64），
/// 相邻节点框互不重叠，视觉圆 40dp 的位置/外观不变。中段连续动作按参考版
/// 3.26.34 的 46dp 步距取 46dp 宽（(162,24)-(208,64) 等逐像素一致），
/// 返回与「更多操作」为 48×40。
void _expectTopBarHitNodes(WidgetTester tester) {
  const keys = [
    'reader-topbar-back-hit',
    'reader-topbar-action-download',
    'reader-topbar-action-refresh',
    'reader-topbar-action-change_source',
    'reader-topbar-action-toc_rule',
    'reader-topbar-action-charset',
    'reader-topbar-more-actions',
  ];
  final rects = <String, Rect>{};
  for (final key in keys) {
    final finder = find.byKey(ValueKey(key));
    if (finder.evaluate().isEmpty) continue;
    final rect = tester.getRect(finder);
    rects[key] = rect;
    expect(rect.top, 24, reason: '$key 节点框顶边 y24');
    expect(rect.height, 40, reason: '$key 节点框高 40dp（y24~64）');
    // 无障碍节点框（uiautomator 读到的 bounds）与点击框同高，不再被外层
    // 48×48 容器撑成 y24~72
    expect(
      tester.getSemantics(finder).rect.height,
      40,
      reason: '$key 无障碍节点框高 40dp',
    );
  }
  expect(rects.length, greaterThanOrEqualTo(4), reason: '至少 返回 + 2 动作 + 更多');
  // 任意两个顶栏按钮节点框不得重叠（设置编码右缘 302 与更多操作左缘 300
  // 重叠 2dp 即设备验收报告的问题）
  final entries = rects.entries.toList();
  for (var i = 0; i < entries.length; i++) {
    for (var j = i + 1; j < entries.length; j++) {
      expect(
        entries[i].value.overlaps(entries[j].value),
        isFalse,
        reason: '${entries[i].key} 与 ${entries[j].key} 节点框不得重叠',
      );
    }
  }
  // 视觉圆 40dp 位置/外观不变：返回 x16..56、更多 x304..344，中心 y48
  expect(
    tester.getRect(
      find.byKey(const ValueKey('reader-topbar-icon-surface-返回')),
    ),
    const Rect.fromLTWH(16, 28, 40, 40),
  );
  expect(
    tester.getRect(
      find.byKey(const ValueKey('reader-topbar-icon-surface-更多操作')),
    ),
    const Rect.fromLTWH(304, 28, 40, 40),
  );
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
    when(() => mockApi.getBook(any())).thenAnswer((_) async => _onlineBook);
    when(
      () => mockApi.updateReadingProgress(
        bookUrl: any(named: 'bookUrl'),
        chapterIndex: any(named: 'chapterIndex'),
        chapterPos: any(named: 'chapterPos'),
      ),
    ).thenAnswer((_) async {});
    // 亮度通道 stub（亮度行布局测试需要）
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('io.legado.app/brightness'),
          (call) async {
            switch (call.method) {
              case 'isBrightnessSupported':
                return true;
              case 'isAutoBrightness':
                return false;
              case 'getSystemBrightness':
                return 128;
              default:
                return null;
            }
          },
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('io.legado.app/brightness'),
            null,
          );
    });
  });

  Widget wrapMenu(
    ProviderContainer container, {
    bool autoPageActive = false,
    bool autoReadPageOpen = false,
    String brightnessMode = '0',
    String readSliderMode = '0',
    String progressBehavior = 'page',
    ValueChanged<int>? onSeekPage,
    VoidCallback? onToggleAutoPage,
    double topInset = 24,
  }) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        routes: {
          AppRoutes.bookInfo: (_) => const Scaffold(body: Text('书籍详情页')),
          AppRoutes.browser: (_) => const Scaffold(body: Text('浏览器页')),
        },
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(padding: EdgeInsets.only(top: topInset)),
            child: Scaffold(
              body: Stack(
                children: [
                  ReaderMenuPanel(
                    visible: true,
                    onBack: () {},
                    onAddBookmark: () {},
                    onOpenCatalog: () {},
                    onOpenSettings: () {},
                    onOpenAdvancedConfig: () {},
                    onOpenContentSearch: () {},
                    onReadAloud: () {},
                    onToggleAutoPage: onToggleAutoPage ?? () {},
                    onOpenReplaceRules: () {},
                    autoPageActive: autoPageActive,
                    autoReadPageOpen: autoReadPageOpen,
                    brightnessMode: brightnessMode,
                    readSliderMode: readSliderMode,
                    progressBehavior: progressBehavior,
                    onSeekPage: onSeekPage,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<ProviderContainer> pumpMenu(
    WidgetTester tester, {
    Book? book,
    bool autoPageActive = false,
    bool autoReadPageOpen = false,
    String brightnessMode = '0',
    String readSliderMode = '0',
    String progressBehavior = 'page',
    ValueChanged<int>? onSeekPage,
    VoidCallback? onToggleAutoPage,
    double width = 360,
    double height = 640,
    double topInset = 24,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(readerNotifierProvider.notifier);
    await notifier.openBook(book ?? _onlineBook);
    await tester.pumpWidget(
      wrapMenu(
        container,
        autoPageActive: autoPageActive,
        autoReadPageOpen: autoReadPageOpen,
        brightnessMode: brightnessMode,
        readSliderMode: readSliderMode,
        progressBehavior: progressBehavior,
        onSeekPage: onSeekPage,
        onToggleAutoPage: onToggleAutoPage,
        topInset: topInset,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    return container;
  }

  testWidgets('360×640 默认主菜单（参考版 3.26.34 浮动底栏/仅图标/无图标行）：位置核对', (
    tester,
  ) async {
    await pumpMenu(tester);

    // 顶栏：返回 40dp 视觉按钮在 x16..56，右侧在线书四按钮
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-topbar-icon-surface-返回')),
      ),
      const Rect.fromLTWH(16, 28, 40, 40),
    );
    // 返回按钮节点/点击框 48×40（y24~64）：外层容器即节点框，不再被 48×48
    // 容器撑高 8dp（DEF-545-02）
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-topbar-back-hit'))),
      const Rect.fromLTWH(12, 24, 48, 40),
      reason: '返回按钮节点框 48×40（y24~64）',
    );
    // 顶栏中段动作点击区（DEF-545-02）：高统一 40dp（y24~64），宽与 46dp
    // 步距一致为 46dp —— 与参考版 3.26.34 的 (162,24)-(208,64) /
    // (208,24)-(254,64) / (254,24)-(300,64) 逐像素一致，相邻节点框相切
    // 不重叠；视觉圆仍为 40dp（中心 y48，位置不变）
    for (final entry in const {
      'download': 162.0,
      'refresh': 208.0,
      'change_source': 254.0,
    }.entries) {
      final rect = tester.getRect(
        find.byKey(ValueKey('reader-topbar-action-${entry.key}')),
      );
      expect(rect.left, entry.value);
      expect(rect.top, 24);
      expect(rect.width, 46);
      expect(rect.height, 40);
    }
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-topbar-icon-surface-更多操作')),
      ),
      const Rect.fromLTWH(304, 28, 40, 40),
    );
    // 顶栏中间不再显示书名（书名在独立行），参考版书名行点击盒 48dp
    expect(find.byKey(const ValueKey('reader-topbar-book-name')), findsNothing);
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
      ),
      const Rect.fromLTWH(0, 64, 360, 48),
    );
    final bookText = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
        matching: find.text('菜单测试书'),
      ),
    );
    expect(bookText.left, 16);
    // 章节标题 + 来源行：参考版点击盒 y92..140（48dp 高）
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-topbar-chapter-row'))),
      const Rect.fromLTWH(0, 92, 360, 48),
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey('reader-topbar-chapter-title')))
          .height,
      48,
    );
    expect(find.text('第一章 标题'), findsOneWidget);
    expect(find.text('测试源'), findsOneWidget);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('reader-topbar-source-name')))
          .right,
      344,
    );
    // 默认不显示浮动图标行
    expect(find.byKey(const ValueKey('reader-floating-icon-row')), findsNothing);
    // 浮动底部面板：左右/底部各 16dp 边距（x16..344，y492..624，高 132）
    final panel = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panel, const Rect.fromLTWH(16, 492, 328, 132));
    // 无亮度行
    expect(find.byKey(const ValueKey('reader-brightness-row')), findsNothing);
    // 面板内进度行：上一章 48 + 滑条 184 + 下一章 48，水平 12dp 内边距
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-progress-row'))),
      const Rect.fromLTWH(16, 500, 328, 56),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-prev-chapter')),
      ),
      const Rect.fromLTWH(28, 504, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-progress-slider'))),
      const Rect.fromLTWH(88, 504, 184, 48),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-next-chapter')),
      ),
      const Rect.fromLTWH(284, 504, 48, 48),
    );
    // 底栏 5 个纯图标按钮：视觉圆 40dp，间距 64dp（中心与参考版一致）
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-bottom-action-row'))),
      const Rect.fromLTWH(16, 564, 328, 48),
    );
    const labels = ['全文搜索', '自动翻页', '目录', '朗读', '设置'];
    for (var i = 0; i < labels.length; i++) {
      final surface = tester.getRect(
        find.byKey(ValueKey('reader-menu-action-surface-${labels[i]}')),
      );
      expect(surface.left, 32 + i * 64.0);
      expect(surface.top, 568);
      expect(surface.size, const Size(40, 40));
      // 48×48 点击盒（y564~612）
      final hitBox = tester.getRect(
        find.byKey(ValueKey('reader-menu-action-${labels[i]}')),
      );
      expect(hitBox.left, 28 + i * 64.0);
      expect(hitBox.top, 564);
      expect(hitBox.size, const Size(48, 48));
      expect(find.text(labels[i]), findsNothing, reason: '默认不显示按钮文字');
    }
    // 参考版底部面板无「位置 / 百分比」文字
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('/'), findsNothing);
  });

  testWidgets('顶栏按钮点击区统一为 48×40（y24~64）；书名行/章节行 48dp 可点且章节行覆盖重叠与底部', (
    tester,
  ) async {
    await pumpMenu(tester);

    bool hitsKey(Key key, Offset point) {
      final target = tester.renderObject(find.byKey(key));
      final result = tester.hitTestOnBinding(point);
      return result.path.any((entry) => entry.target == target);
    }

    // 点击框本身 y24~64：底边内侧命中按钮点击层
    for (final entry in const {
      'download': 186.0,
      'refresh': 232.0,
      'change_source': 278.0,
    }.entries) {
      expect(
        hitsKey(
          ValueKey('reader-topbar-action-${entry.key}'),
          Offset(entry.value, 63),
        ),
        isTrue,
        reason: '${entry.key} 点击框底边命中按钮',
      );
      // 不再有 y64~68 的 4dp 命中带：y66 属于下方书名行
      expect(
        hitsKey(
          ValueKey('reader-topbar-action-${entry.key}'),
          Offset(entry.value, 66),
        ),
        isFalse,
        reason: '${entry.key} 视觉圆下沿 y66 不再命中按钮',
      );
    }
    // 全顶栏已去掉 reader-topbar-hit-strip-* 命中条
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith(
              'reader-topbar-hit-strip-',
            ),
      ),
      findsNothing,
      reason: '取消 y64~68 的 4dp 点击带',
    );
    expect(
      hitsKey(const ValueKey('reader-topbar-back-hit'), const Offset(36, 63)),
      isTrue,
      reason: '返回按钮点击区下沿 y63 命中按钮',
    );
    expect(
      hitsKey(const ValueKey('reader-topbar-back-hit'), const Offset(36, 66)),
      isFalse,
      reason: '返回按钮视觉下沿 y66 不再命中按钮',
    );
    // 「更多」按钮点击范围同样统一为 48×40（y24~64）
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-topbar-more-actions'))),
      const Rect.fromLTWH(300, 24, 48, 40),
      reason: '更多按钮点击框 48×40（y24~64）',
    );
    expect(
      hitsKey(
        const ValueKey('reader-topbar-more-actions'),
        const Offset(324, 63),
      ),
      isTrue,
      reason: '更多按钮点击框底边命中',
    );
    expect(
      hitsKey(
        const ValueKey('reader-topbar-more-actions'),
        const Offset(324, 66),
      ),
      isFalse,
      reason: '更多按钮不再覆盖 y64~68',
    );

    // 点击区下沿之后属于书名行（y64~112）：点 y=66 打开书籍详情，不触发按钮
    await tester.tapAt(const Offset(100, 66));
    await tester.pumpAndSettle();
    expect(find.text('书籍详情页'), findsOneWidget, reason: '书名行顶部 y66 可点');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    // 书名行底部（未被章节行重叠的 y=90）可点
    await tester.tapAt(const Offset(100, 90));
    await tester.pumpAndSettle();
    expect(find.text('书籍详情页'), findsOneWidget, reason: '书名行底部 y90 可点');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    // 书名行与章节行重叠区 y92~112：章节行优先响应（打开章节链接）
    await tester.tapAt(const Offset(50, 100));
    await tester.pumpAndSettle();
    expect(find.text('浏览器页'), findsOneWidget, reason: '重叠区由章节行响应');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    // 章节行超出顶栏背景的下沿 y132~140 也可点（点击层不被背景裁剪）
    await tester.tapAt(const Offset(50, 136));
    await tester.pumpAndSettle();
    expect(find.text('浏览器页'), findsOneWidget, reason: 'y132~140 章节行可点');
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
  });

  testWidgets('DEF-545-02 顶栏按钮节点框统一高 40dp（y24~64）且互不重叠（在线书 / 本地 TXT）', (
    tester,
  ) async {
    // 在线书：返回 + 离线缓存 / 刷新章节 / 换源 + 更多操作
    await pumpMenu(tester);
    _expectTopBarHitNodes(tester);

    // 本地 TXT 书（设备验收报告里的用例）：返回 + TXT 目录规则 / 设置编码 /
    // 更多操作 —— 设置编码右缘不再与更多操作左缘重叠 2dp
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpMenu(tester, book: _localTxtBook);
    _expectTopBarHitNodes(tester);
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-topbar-action-toc_rule')),
      ),
      const Rect.fromLTWH(208, 24, 46, 40),
      reason: 'TXT 目录规则节点框 46×40（y24~64）',
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-topbar-action-charset')),
      ),
      const Rect.fromLTWH(254, 24, 46, 40),
      reason: '设置编码节点框 46×40（y24~64），右缘 300 与更多操作相切',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-topbar-more-actions'))),
      const Rect.fromLTWH(300, 24, 48, 40),
      reason: '更多操作节点框 48×40（y24~64）',
    );
  });

  testWidgets('顶栏点击内容层外包透明 Material：书名行水波纹有就近承载', (tester) async {
    await pumpMenu(tester);

    // 就近的 Material 祖先必须是点击内容层的透明 Material：顶栏背景
    // Material（reader-topbar-surface）与点击层是 Stack 兄弟节点，若没有
    // 这层透明 Material，InkWell 会找到更外层的 Scaffold Material，
    // 水波纹被顶栏背景整个盖住（看不见）。
    Material? nearestMaterial;
    tester
        .element(
          find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
        )
        .visitAncestorElements((element) {
          final widget = element.widget;
          if (widget is Material) {
            nearestMaterial = widget;
            return false;
          }
          return true;
        });
    expect(
      nearestMaterial?.key,
      const ValueKey('reader-topbar-content-material'),
      reason: '书名行 InkWell 的就近 Material 是点击内容层的透明 Material',
    );
    expect(nearestMaterial?.type, MaterialType.transparency);
    expect(nearestMaterial?.color, isNull, reason: '透明 Material 不着色');
    // 章节行/顶栏按钮同属该点击内容层
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-topbar-content-material')),
        matching: find.byKey(const ValueKey('reader-topbar-chapter-row')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-topbar-content-material')),
        matching: find.byKey(const ValueKey('reader-topbar-back-hit')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('默认浮动面板 + 亮度横条：面板 y432..624，亮度行与进度行对齐参考版', (
    tester,
  ) async {
    await pumpMenu(tester, brightnessMode: '1');

    expect(
      tester.getRect(find.byKey(const ValueKey('reader-bottom-panel-surface'))),
      const Rect.fromLTWH(16, 432, 328, 192),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-brightness-row'))),
      const Rect.fromLTWH(16, 440, 328, 56),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-brightness-auto-button')),
      ),
      const Rect.fromLTWH(28, 444, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-brightness-slider'))),
      const Rect.fromLTWH(88, 444, 184, 48),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-prev-chapter')),
      ),
      const Rect.fromLTWH(28, 504, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-progress-slider'))),
      const Rect.fromLTWH(88, 504, 184, 48),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-next-chapter')),
      ),
      const Rect.fromLTWH(284, 504, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-bottom-action-row'))),
      const Rect.fromLTWH(16, 564, 328, 48),
    );
    expect(find.byKey(const ValueKey('reader-floating-icon-row')), findsNothing);
  });

  testWidgets('非默认：浮动底栏关闭/显示图标文字/显示浮动图标左上 → 全宽贴底旧布局', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      PrefKeys.readMenuFloatingBottomBar: false,
      PrefKeys.readMenuIconShowText: true,
      PrefKeys.showTitleBarIcons: true,
      PrefKeys.titleBarIconPosition: 0,
    });
    await pumpMenu(tester, brightnessMode: '1');

    // 图标按钮行：左上起 5 个 48dp 点击盒（视觉圆 40dp），y144..192
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-floating-icon-row'))),
      const Rect.fromLTWH(16, 144, 328, 48),
    );
    for (var i = 0; i < 5; i++) {
      const labels = ['全文搜索', '自动翻页', '目录', '朗读', '设置'];
      final item = tester.getRect(
        find.byKey(ValueKey('reader-floating-action-${labels[i]}')),
      );
      expect(item.left, 16 + i * 48.0);
      expect(item.top, 144);
      expect(item.width, 48);
      expect(item.height, 48);
      final visual = tester.getRect(
        find.byKey(ValueKey('reader-floating-action-surface-${labels[i]}')),
      );
      expect(visual.left, 20 + i * 48.0);
      expect(visual.top, 148);
      expect(visual.size, const Size(40, 40));
    }
    // 底部面板：全宽贴底（x0..360，底 640，顶 430）
    final panel = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panel, const Rect.fromLTWH(0, 430, 360, 210));
    // 亮度行：自动按钮 48dp 点击盒、滑条区域 216dp
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-brightness-row'))),
      const Rect.fromLTWH(0, 438, 360, 56),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-brightness-auto-button')),
      ),
      const Rect.fromLTWH(12, 442, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-brightness-slider'))),
      const Rect.fromLTWH(72, 442, 216, 48),
    );
    // 进度行：上一章 48 + 滑条 216 + 下一章 48
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-progress-row'))),
      const Rect.fromLTWH(0, 498, 360, 56),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-prev-chapter')),
      ),
      const Rect.fromLTWH(12, 502, 48, 48),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-progress-slider'))),
      const Rect.fromLTWH(72, 502, 216, 48),
    );
    expect(
      tester.getRect(
        find.byKey(const ValueKey('reader-progress-next-chapter')),
      ),
      const Rect.fromLTWH(300, 502, 48, 48),
    );
    // 带文字五按钮：y566..624，视觉圆 40dp，水平均匀分布
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-bottom-action-row'))),
      const Rect.fromLTWH(0, 566, 360, 58),
    );
    const labels = ['全文搜索', '自动翻页', '目录', '朗读', '设置'];
    for (var i = 0; i < labels.length; i++) {
      final surface = tester.getRect(
        find.byKey(ValueKey('reader-menu-action-surface-${labels[i]}')),
      );
      expect(surface.left, 16 + i * 72.0);
      expect(surface.top, 566);
      expect(surface.size, const Size(40, 40));
      expect(
        tester.getRect(find.text(labels[i])).bottom,
        624,
        reason: '${labels[i]} 标签底 624，底部留白 16dp',
      );
    }
  });

  testWidgets('640×360 横屏 + 图标行 + 亮度横条：面板可滚动，无布局溢出', (tester) async {
    SharedPreferences.setMockInitialValues({
      PrefKeys.showTitleBarIcons: true,
      PrefKeys.titleBarIconPosition: 0,
    });
    await pumpMenu(tester, brightnessMode: '1', width: 640, height: 360);

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('reader-floating-icon-row')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-menu-bottom-scroll')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-progress-slider')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-icon-surface-返回')),
      findsOneWidget,
      reason: '顶栏保持完整显示',
    );
    // 底部面板确实可滚动：向上拖动后原被裁掉的底部内容进入可见区
    final scrollFinder = find.byKey(
      const ValueKey('reader-menu-bottom-scroll'),
    );
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(of: scrollFinder, matching: find.byType(Scrollable))
          .first,
    );
    expect(
      scrollable.position.maxScrollExtent,
      greaterThan(0),
      reason: '存在被裁掉的可滚动内容',
    );
    final surfaceFinder = find.byKey(
      const ValueKey('reader-bottom-panel-surface'),
    );
    final beforeRect = tester.getRect(surfaceFinder);
    expect(
      beforeRect.bottom,
      greaterThan(360),
      reason: '初始面板底部超出屏幕（内容被裁）',
    );
    await tester.drag(scrollFinder, const Offset(0, -160));
    await tester.pumpAndSettle();
    final afterRect = tester.getRect(surfaceFinder);
    expect(afterRect.top, lessThan(beforeRect.top), reason: '滚动后面板上移');
    expect(
      afterRect.bottom,
      lessThanOrEqualTo(360.01),
      reason: '滚动后底部内容进入可见区域',
    );
  });

  testWidgets('DEF-545-01 640×360 横屏默认菜单：无溢出，面板全内容在屏内（无需滚动）', (
    tester,
  ) async {
    // 设备验收 2.0.545 的复现尺寸：默认菜单样式（无亮度行、无浮动图标行）
    await pumpMenu(tester, width: 640, height: 360);

    expect(tester.takeException(), isNull, reason: '横屏打开菜单不得有布局溢出');
    // 顶栏背景（含状态栏 24 + 内容 108/116）仍在屏内
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-topbar-surface'))).top,
      0,
    );
    // 底部面板：高 132dp，底部留 16dp 浮动边距 → y212..344，完整落在 360 内
    final panel = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panel, const Rect.fromLTWH(16, 212, 608, 132));
    expect(panel.bottom, lessThanOrEqualTo(360));
    // 进度行与底栏五键全部可见
    for (final key in const [
      'reader-progress-prev-chapter',
      'reader-progress-slider',
      'reader-progress-next-chapter',
    ]) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(rect.top, greaterThanOrEqualTo(0), reason: '$key 在屏内');
      expect(rect.bottom, lessThanOrEqualTo(360), reason: '$key 在屏内');
    }
    for (final label in const ['全文搜索', '自动翻页', '目录', '朗读', '设置']) {
      final rect = tester.getRect(find.byKey(ValueKey('reader-menu-action-$label')));
      expect(rect.bottom, lessThanOrEqualTo(360), reason: '$label 按钮在屏内');
    }
    // 内容未被裁切 → 滚动区无剩余可滚动距离（面板整体仍在 360 内）
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('reader-menu-bottom-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(
      scrollable.position.maxScrollExtent,
      0.0,
      reason: '132dp 面板 + 16dp 边距在 640×360 无需滚动即可完整显示',
    );
  });

  testWidgets('DEF-545-01 极矮横屏 640×260：面板溢出被滚动兜住，可上下滚到全部内容', (
    tester,
  ) async {
    // 可用高度（260 - 顶栏 140 = 120）小于面板 148dp：必须由滚动区兜住，
    // 既不报 RenderFlex 溢出，也能滚到被裁掉的底部按钮
    await pumpMenu(tester, width: 640, height: 260);

    expect(tester.takeException(), isNull, reason: '空间不足时不得溢出，只能滚动');
    final scrollFinder = find.byKey(
      const ValueKey('reader-menu-bottom-scroll'),
    );
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(of: scrollFinder, matching: find.byType(Scrollable))
          .first,
    );
    expect(
      scrollable.position.maxScrollExtent,
      greaterThan(0),
      reason: '面板高度超出可用空间，存在可滚动距离',
    );
    final surfaceFinder = find.byKey(
      const ValueKey('reader-bottom-panel-surface'),
    );
    final beforeRect = tester.getRect(surfaceFinder);
    expect(
      beforeRect.bottom,
      greaterThan(260),
      reason: '初始状态下底部面板被屏底裁掉',
    );
    await tester.drag(scrollFinder, const Offset(0, -120));
    await tester.pumpAndSettle();
    final afterRect = tester.getRect(surfaceFinder);
    expect(afterRect.top, lessThan(beforeRect.top), reason: '上滑后面板整体上移');
    expect(
      afterRect.bottom,
      lessThanOrEqualTo(260.01),
      reason: '滚动后底部内容进入可见区',
    );
    // 滚动到位后可点到最后一个按钮（设置）
    expect(
      tester.getRect(find.byKey(const ValueKey('reader-menu-action-设置'))).bottom,
      lessThanOrEqualTo(260.01),
    );
  });

  testWidgets('DEF-545-03 拖动进度条：只有底部面板背景变淡，顶栏背景保持不变', (
    tester,
  ) async {
    await pumpMenu(tester);

    Color topBarColor() => tester
        .widget<Material>(find.byKey(const ValueKey('reader-topbar-surface')))
        .color!;
    Color panelColor() => tester
        .widget<Material>(
          find.byKey(const ValueKey('reader-bottom-panel-surface')),
        )
        .color!;

    // 断开：默认 readMenuBlurAlpha=85 → 顶栏与底部面板背景都是 85% 不透明
    final topBarBefore = topBarColor();
    expect(topBarBefore.a, closeTo(0.85, 0.01));
    expect(panelColor().a, closeTo(0.85, 0.01));

    final slider = find.byKey(const ValueKey('reader-progress-slider'));
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();

    // 参考版 3.26.34：拖动时只有底部面板表面降到不超过 30% 不透明
    expect(
      panelColor().a,
      closeTo(0.30, 0.01),
      reason: '拖动时底部面板背景变淡到 ≤30%',
    );
    expect(
      topBarColor(),
      topBarBefore,
      reason: '拖动时顶栏背景保持常驻不透明度（DEF-545-03）',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      panelColor().a,
      closeTo(0.85, 0.01),
      reason: '松手后底部面板背景恢复',
    );
    expect(topBarColor(), topBarBefore, reason: '顶栏背景全程不变');
  });

  for (final entry in const {
    1: ('右上', 104.0),
    2: ('左下', 16.0),
    3: ('右下', 104.0),
  }.entries) {
    testWidgets('浮动图标位置 ${entry.key}（${entry.value.$1}）布局', (tester) async {
      SharedPreferences.setMockInitialValues({
        PrefKeys.showTitleBarIcons: true,
        PrefKeys.titleBarIconPosition: entry.key,
      });
      await pumpMenu(tester);

      final row = tester.getRect(
        find.byKey(const ValueKey('reader-floating-icon-row')),
      );
      expect(row.left, 16);
      expect(row.width, 328);
      expect(row.height, 48);
      final first = tester.getRect(
        find.byKey(const ValueKey('reader-floating-action-全文搜索')),
      );
      expect(first.left, entry.value.$2);
      if (entry.key <= 1) {
        expect(row.top, 144, reason: '位置在上：标题区下方');
      } else {
        expect(row.top, 428, reason: '位置在下：浮动底部面板上方');
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey('reader-bottom-panel-surface')),
              )
              .top,
          492,
          reason: '底部面板位置不变',
        );
      }
    });
  }

  testWidgets('自动翻页速度页打开时不显示浮动图标行（位置上/下均不渲染）', (tester) async {
    for (final position in [0, 3]) {
      SharedPreferences.setMockInitialValues({
        PrefKeys.showTitleBarIcons: true,
        PrefKeys.titleBarIconPosition: position,
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpMenu(tester, autoReadPageOpen: true);
      expect(
        find.byKey(const ValueKey('reader-auto-read-page')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-floating-icon-row')),
        findsNothing,
        reason: '位置 $position 时速度页不显示图标行',
      );
    }
  });

  testWidgets('本地 TXT 顶栏 = TXT 目录规则 / 设置编码 / 更多操作', (tester) async {
    await pumpMenu(tester, book: _localTxtBook);

    expect(
      find.byKey(const ValueKey('reader-topbar-action-download')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-action-refresh')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-action-change_source')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-action-toc_rule')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-topbar-action-charset')),
      findsOneWidget,
    );
    expect(find.byTooltip('TXT 目录规则'), findsOneWidget);
    expect(find.byTooltip('设置编码'), findsOneWidget);
    expect(find.byTooltip('更多操作'), findsOneWidget);
  });

  testWidgets('自动翻页选中态：图标行与底栏均为 play_arrow + secondaryContainer/描边', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({PrefKeys.showTitleBarIcons: true});
    var toggled = 0;
    await pumpMenu(
      tester,
      autoPageActive: true,
      onToggleAutoPage: () => toggled++,
    );
    final scheme = Theme.of(
      tester.element(
        find.byKey(const ValueKey('reader-menu-action-surface-自动翻页')),
      ),
    ).colorScheme;

    for (final key in [
      'reader-floating-action-surface-自动翻页',
      'reader-menu-action-surface-自动翻页',
    ]) {
      final deco =
          tester.widget<Container>(find.byKey(ValueKey(key))).decoration
              as BoxDecoration;
      expect(deco.color, scheme.secondaryContainer, reason: key);
      final border = deco.border! as Border;
      expect(border.top.color, scheme.secondary);
      expect(border.top.width, 1.5);
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-floating-action-自动翻页')),
        matching: find.byIcon(Symbols.play_arrow),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-menu-action-自动翻页')),
        matching: find.byIcon(Symbols.play_arrow),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('reader-floating-action-自动翻页')));
    await tester.pump();
    expect(toggled, 1, reason: '图标行与底栏同名按钮行为一致');
  });

  testWidgets('章节标题长按切换 readUrlInBrowser；来源点击弹源操作菜单', (tester) async {
    await pumpMenu(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('readUrlInBrowser'), isNull);

    await tester.longPress(
      find.byKey(const ValueKey('reader-topbar-chapter-title')),
    );
    await tester.pump();
    expect(prefs.getBool('readUrlInBrowser'), isTrue);
    expect(find.text('已切换为浏览器打开'), findsOneWidget);

    await tester.longPress(
      find.byKey(const ValueKey('reader-topbar-chapter-title')),
    );
    await tester.pump();
    expect(prefs.getBool('readUrlInBrowser'), isFalse);
    expect(find.text('已切换为WebView打开'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-topbar-source-name')));
    await tester.pumpAndSettle();
    expect(find.text('编辑源'), findsOneWidget);
    expect(find.text('禁用源'), findsOneWidget);
  });

  testWidgets('书名行点击进入书籍详情；亮度关闭时浮动面板顶部 492', (tester) async {
    await pumpMenu(tester);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('reader-bottom-panel-surface')))
          .top,
      492,
      reason: '亮度行关闭时浮动面板高度 132dp（16 底部边距）',
    );
    await tester.tap(
      find.byKey(const ValueKey('reader-topbar-book-name-own-line')),
    );
    await tester.pumpAndSettle();
    expect(find.text('书籍详情页'), findsOneWidget);
  });

  testWidgets('readSliderMode=1：进度行（含上一章/下一章）整行隐藏，底部按钮保留', (tester) async {
    await pumpMenu(tester, readSliderMode: '1');

    expect(find.byKey(const ValueKey('reader-progress-row')), findsNothing);
    expect(
      find.byKey(const ValueKey('reader-progress-prev-chapter')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-progress-next-chapter')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('reader-progress-slider')), findsNothing);
    for (final label in ['全文搜索', '自动翻页', '目录', '朗读', '设置']) {
      expect(find.byKey(ValueKey('reader-menu-action-$label')), findsOneWidget);
    }
    expect(
      tester
          .getRect(find.byKey(const ValueKey('reader-bottom-panel-surface')))
          .bottom,
      624,
      reason: '浮动面板底部保留 16dp 边距',
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey('reader-bottom-action-row')))
          .top,
      564,
      reason: '隐藏进度行后底部按钮仍在面板内底部对齐',
    );
  });

  testWidgets('默认不渲染浮动图标行', (tester) async {
    await pumpMenu(tester);
    expect(
      find.byKey(const ValueKey('reader-floating-icon-row')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('reader-menu-action-全文搜索')),
      findsOneWidget,
    );
  });
}
