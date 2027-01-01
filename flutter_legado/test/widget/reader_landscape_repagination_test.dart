// 横屏（横竖屏切换）阅读页分页重排测试 —— DEF-545-01 回归
//
// 设备验收 2.0.545 在横屏阅读菜单截图上出现的
// `BOTTOM OVERFLOWED BY 261 PIXELS` 并非底部面板溢出（面板在 640×360 下
// 完整显示、无需滚动），而是**分页结果未随窗口尺寸重排**：分页缓存键不含
// 窗口尺寸，竖屏/旋转过渡时排出的页仍按旧高度绘制，正文 Column 在新视口里
// 溢出。本文件从 ReaderScreen 级别覆盖：
// 1. 横屏 640×360 直接打开阅读页 + 呼出菜单：无任何布局溢出；
// 2. 竖屏打开后旋转到横屏 640×360：触发重新分页、无溢出、菜单仍可弹出；
// 3. 旋转后相邻章预载页按新尺寸重建（旧尺寸预载页会溢出）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/routes.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/widgets/reader/reader_page_view.dart';
import 'package:flutter_legado/src/widgets/reader/reader_text_content.dart';

import '../mocks/mocks.dart';

const _book = Book(
  bookUrl: 'https://book.com/landscape',
  name: '横屏分页书',
  author: '作者L',
  origin: 'https://source-l.com',
  originName: '源L',
);

const _chapters = [
  BookChapter(
    url: 'https://book.com/landscape/c1',
    title: '第11章 章节标题',
    index: 0,
  ),
  BookChapter(
    url: 'https://book.com/landscape/c2',
    title: '第十二章 下一章',
    index: 1,
  ),
];

/// 足够长、在竖屏与横屏都会分成多页的正文
final _longContent = List.filled(
  40,
  '这是用于横屏分页回归测试的正文段落，包含足够多的文字以便在竖屏与横屏下都产生多页。',
).join('\n');

Future<ProviderContainer> _pumpReader(
  WidgetTester tester, {
  required Size initial,
}) async {
  SharedPreferences.setMockInitialValues({
    'enableReadRecord': false,
    PrefKeys.clickActionMiddleCenter: 0,
  });
  tester.view.physicalSize = initial;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final api = MockRustApi();
  stubEmptyWebdavServers(api);
  when(() => api.getChapters(any())).thenAnswer((_) async => _chapters);
  when(
    () => api.getChapterContentFull(any(), any()),
  ).thenAnswer((_) async => _longContent);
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

  await tester.pumpWidget(
    ProviderScope(
      overrides: [bookApiProvider.overrideWithValue(api)],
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
  addTearDown(container.dispose);
  await container.read(readerNotifierProvider.notifier).openBook(_book);
  await tester.pumpAndSettle();
  return container;
}

/// 当前可见正文（live 页）的行底不得超过视口高度（即正文未被裁/未溢出）
void _expectContentFits(WidgetTester tester, {required double height}) {
  expect(find.byType(ReaderTextContent), findsWidgets);
  for (final element in find.byType(ReaderTextContent).evaluate()) {
    final rect = tester.getRect(find.byWidget(element.widget));
    expect(
      rect.bottom,
      lessThanOrEqualTo(height + 0.01),
      reason: '正文块不得超出视口（否则即 RenderFlex 纵向溢出）',
    );
  }
}

void main() {
  setUpAll(registerFallbacks);

  testWidgets('横屏 640×360 直接打开阅读页并呼出菜单：无布局溢出，面板完整显示', (tester) async {
    final container = await _pumpReader(tester, initial: const Size(640, 360));

    await tester.tapAt(const Offset(320, 180));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      tester.takeException(),
      isNull,
      reason: '横屏打开阅读菜单不得有 RenderFlex 溢出（DEF-545-01）',
    );
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    _expectContentFits(tester, height: 360);
    final panel = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panel.top, greaterThanOrEqualTo(0));
    expect(panel.bottom, lessThanOrEqualTo(360), reason: '底部面板完整落在屏内');
  });

  testWidgets('竖屏打开后旋转到横屏 640×360：触发重新分页且无溢出', (tester) async {
    final container = await _pumpReader(tester, initial: const Size(360, 640));
    final baseCount = ReaderPageViewState.debugRepaginationCount;

    // 旋转到横屏
    tester.view.physicalSize = const Size(640, 360);
    await tester.pumpAndSettle();

    expect(
      ReaderPageViewState.debugRepaginationCount,
      greaterThan(baseCount),
      reason: '窗口尺寸变化必须触发重新分页（否则沿用竖屏分页在高矮视口溢出）',
    );
    expect(
      tester.takeException(),
      isNull,
      reason: '旋转后不得有 RenderFlex 溢出（含相邻章预载页）',
    );
    _expectContentFits(tester, height: 360);

    // 旋转后仍可正常呼出菜单，面板完整显示
    await tester.tapAt(const Offset(320, 180));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(container.read(readerNotifierProvider).showControls, isTrue);
    final panel = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-panel-surface')),
    );
    expect(panel.bottom, lessThanOrEqualTo(360));
  });

  testWidgets('旋转回竖屏：重新分页、无溢出、菜单可用', (tester) async {
    await _pumpReader(tester, initial: const Size(640, 360));

    tester.view.physicalSize = const Size(360, 640);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: '转回竖屏同样不得溢出');
    _expectContentFits(tester, height: 640);
  });
}
