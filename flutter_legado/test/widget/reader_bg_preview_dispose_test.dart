// [背景图片 | 2026-12-28] 章边界预载页与背景图释放回归测试 — 全栈工程师
//
// 复现/防回归：相邻章预载页（chapterNextPage/chapterPrevPage）把构建时的
// ui.Image 固化在 backgroundImageSpec 中。换图/清图时 ReaderBackgroundImageScope
// 会释放旧图；若预载页仍持有旧图，章边界翻页/快照抓取会绘制已释放图片
// （调试断言 / 正式版显示错乱）。
//
// 修复：ReaderPageView 在 build 期比较作用域当前图与预载页所用图（对象
// 同一性），不同即作废预载页并重新预载。本用例覆盖：
// 1. 带背景图打开阅读页并等相邻章预载完成 → 更换背景图 → 预载页作废
//    重建为新图、旧图已释放 → 翻到章边界无异常且页背景为新图；
// 2. 清除背景图 → 预载页不再持有已释放旧图 → 章边界翻页无异常、背景
//    回落纯色（无背景绘制 spec）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/screens/reader_screen.dart';
import 'package:flutter_legado/src/services/reader_background_image_store.dart';
import 'package:flutter_legado/src/widgets/reader/reader_background_image.dart';
import 'package:flutter_legado/src/widgets/reader/reader_text_content.dart';
import 'package:flutter_legado/src/widgets/reader/turn/reader_turn_view.dart';

import '../mocks/mocks.dart';

const _book = Book(
  bookUrl: 'https://book.com/bg-preview',
  name: '背景预览书',
  author: '作者P',
  origin: 'https://source-p.com',
  originName: '源P',
);

const _chapters = <BookChapter>[
  BookChapter(
    url: 'https://book.com/bg-preview/c1',
    title: '第一章',
    index: 0,
  ),
  BookChapter(
    url: 'https://book.com/bg-preview/c2',
    title: '第二章',
    index: 1,
  ),
];

/// 短正文：每章恰好一页，便于翻到章边界
const _shortContent = '这是用于章边界测试的短正文。';

/// 第一张背景图：1x1 透明 PNG（真实可解码）
final List<int> _pngBytes1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 第二张背景图（与第一张内容不同）
final List<int> _pngBytes2 = img.encodePng(
  img.Image(width: 2, height: 2)..setPixelRgba(0, 0, 255, 0, 0, 255),
);

class _PreviewApi extends MockRustApi {
  /// 章节列表（默认 2 章；用例可替换为 3 章场景）
  List<BookChapter> chapters = _chapters;

  /// 章节正文覆盖（null = 全部返回 [_shortContent]）
  String Function(int chapterIndex)? contentOverride;

  /// getChapterContentFull 每章调用次数（验证预载方向）
  final Map<int, int> calls = <int, int>{};

  @override
  Future<List<BookChapter>> getChapters(String bookUrl) async => chapters;

  @override
  Future<String> getChapterContentFull(
    String bookUrl,
    int chapterIndex,
  ) async {
    calls[chapterIndex] = (calls[chapterIndex] ?? 0) + 1;
    final override = contentOverride;
    return override == null ? _shortContent : override(chapterIndex);
  }

  @override
  Future<String> getChapterContent(String bookUrl, int chapterIndex) async =>
      '';
}

_PreviewApi _stubApi() {
  final api = _PreviewApi();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(registerFallbacks);

  late Directory temp;
  late Future<Directory> Function() originalSupportDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'enableReadRecord': false,
    });
    temp = await Directory.systemTemp.createTemp('legado_bg_preview_');
    originalSupportDir = ReaderBackgroundImageStore.supportDir;
    ReaderBackgroundImageStore.supportDir = () async => temp;
    ReaderBackgroundImageStore.warmWith(temp);
    ReaderBackgroundImageScope.debugDecodeAttempts = 0;
  });

  tearDown(() async {
    ReaderBackgroundImageStore.supportDir = originalSupportDir;
    ReaderBackgroundImageStore.resetWarmCache();
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  Future<String> storeImage(
    WidgetTester tester,
    List<int> bytes,
    String name,
  ) async {
    final id = await tester.runAsync(
      () => ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(bytes),
        originalName: name,
      ),
    );
    return id!;
  }

  /// 交替放行真实事件循环与帧：驱动真实文件 IO / 引擎解码 / 异步预载，
  /// 直到 [cond] 成立（有界轮询防死等）
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() cond, {
    int rounds = 200,
  }) async {
    for (var i = 0; i < rounds; i++) {
      if (cond()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
  }

  Future<ProviderContainer> pumpReader(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final api = _stubApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: ReaderScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container.read(readerNotifierProvider.notifier).openBook(_book);
    await tester.pumpAndSettle();
    return container;
  }

  ReaderTurnView turnView(WidgetTester tester) =>
      tester.widget<ReaderTurnView>(find.byType(ReaderTurnView));

  /// 当前作用域解码得到的背景图（类型化；null = 无图/解码中）
  ui.Image? bgIdentity(WidgetTester tester) =>
      turnView(tester).backgroundImageIdentity as ui.Image?;

  /// 预载页的章边界 widget（单页模式下即 ReaderTypographicPage）
  ReaderTypographicPage? nextPreview(WidgetTester tester) {
    final page = turnView(tester).chapterNextPage;
    return page is ReaderTypographicPage ? page : null;
  }

  ReaderTypographicPage? prevPreview(WidgetTester tester) {
    final page = turnView(tester).chapterPrevPage;
    return page is ReaderTypographicPage ? page : null;
  }

  Future<void> turnToNextChapter(WidgetTester tester) async {
    final size = tester.getSize(find.byType(ReaderScreen));
    final origin = tester.getTopLeft(find.byType(ReaderScreen));
    await tester.tapAt(origin + Offset(size.width * 0.85, size.height * 0.5));
    await tester.pumpAndSettle();
  }

  /// 已挂载页面的背景 spec 中不得出现已释放图片（旧图）
  void expectNoDisposedImagePainted(WidgetTester tester, ui.Image oldImage) {
    final pages = tester.widgetList<ReaderTypographicPage>(
      find.byType(ReaderTypographicPage),
    );
    for (final page in pages) {
      final spec = page.backgroundImageSpec;
      if (spec != null) {
        expect(
          identical(spec.image, oldImage),
          isFalse,
          reason: '页面仍持有已释放的旧背景图',
        );
      }
    }
  }

  testWidgets('更换背景图后：相邻章预载页作废重建、旧图已释放、章边界翻页无异常且背景为新图',
      (tester) async {
    final container = await pumpReader(tester);
    // 1. 应用第一张背景图，等待作用域解码 + 相邻章预载完成
    final firstId = await storeImage(tester, _pngBytes1, 'first.png');
    await container.read(readerNotifierProvider.notifier).applyThemeBackground(
      ReaderThemeStyle(bgImage: firstId, bgType: 2),
    );
    await pumpUntil(tester, () => bgIdentity(tester) != null);
    final oldImage = bgIdentity(tester)!;
    expect(oldImage.debugDisposed, isFalse);

    await pumpUntil(
      tester,
      () => nextPreview(tester)?.backgroundImageSpec?.image != null &&
          identical(nextPreview(tester)!.backgroundImageSpec!.image, oldImage),
    );
    final previewBefore = nextPreview(tester);
    expect(
      previewBefore,
      isNotNull,
      reason: '相邻章预载页应已按旧背景图构建',
    );
    expect(tester.takeException(), isNull);

    // 2. 更换为第二张背景图：作用域释放旧图，预载页应随之作废并重建
    final secondId = await storeImage(tester, _pngBytes2, 'second.png');
    await container.read(readerNotifierProvider.notifier).applyThemeBackground(
      ReaderThemeStyle(bgImage: secondId, bgType: 2),
    );
    await pumpUntil(tester, () {
      final identity = bgIdentity(tester);
      return identity != null && !identical(identity, oldImage);
    });
    final newImage = bgIdentity(tester)!;
    expect(newImage.debugDisposed, isFalse);
    expect(
      oldImage.debugDisposed,
      isTrue,
      reason: '换图后旧图应已释放（post-frame dispose）',
    );

    // 预载页不得继续持有旧图：要么已清空重载中，要么重建后引用新图
    await pumpUntil(
      tester,
      () =>
          nextPreview(tester) == null ||
          identical(nextPreview(tester)!.backgroundImageSpec?.image, newImage),
    );
    expect(tester.takeException(), isNull);

    // 等待预载页按新图重建完成
    await pumpUntil(
      tester,
      () =>
          nextPreview(tester) != null &&
          identical(nextPreview(tester)!.backgroundImageSpec?.image, newImage),
    );
    expect(
      identical(nextPreview(tester)!.backgroundImageSpec!.image, newImage),
      isTrue,
      reason: '预载页重建后应使用新背景图',
    );
    expectNoDisposedImagePainted(tester, oldImage);

    // 3. 翻到章边界：触达章节切换（使用预载页承接），全程无异常
    await turnToNextChapter(tester);
    expect(
      container.read(readerNotifierProvider).currentChapterIndex,
      1,
      reason: '章边界翻页应进入下一章',
    );
    expect(tester.takeException(), isNull, reason: '章边界翻页不得绘制已释放旧图');
    expectNoDisposedImagePainted(tester, oldImage);
    // 新章页面的背景 draw spec 使用新图
    final specs = tester
        .widgetList<ReaderTypographicPage>(find.byType(ReaderTypographicPage))
        .map((p) => p.backgroundImageSpec)
        .whereType<ReaderBackgroundImageSpec>()
        .toList();
    expect(specs, isNotEmpty, reason: '当前页应带背景图绘制 spec');
    expect(specs.every((s) => identical(s.image, newImage)), isTrue);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('清除背景图后：预载页不再持有已释放旧图、章边界翻页无异常、背景回纯色',
      (tester) async {
    final container = await pumpReader(tester);
    final imageId = await storeImage(tester, _pngBytes1, 'bg.png');
    await container.read(readerNotifierProvider.notifier).applyThemeBackground(
      ReaderThemeStyle(bgImage: imageId, bgType: 2),
    );
    await pumpUntil(tester, () => bgIdentity(tester) != null);
    final oldImage = bgIdentity(tester)!;
    await pumpUntil(
      tester,
      () => nextPreview(tester)?.backgroundImageSpec?.image != null &&
          identical(nextPreview(tester)!.backgroundImageSpec!.image, oldImage),
    );
    expect(nextPreview(tester), isNotNull);
    expect(tester.takeException(), isNull);

    // 清除背景图（回纯色模式：bgType=0、标识空）
    await container.read(readerNotifierProvider.notifier).applyThemeBackground(
      const ReaderThemeStyle(backgroundColor: 0xFFEEEEEE),
    );
    await pumpUntil(tester, () => bgIdentity(tester) == null);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(oldImage.debugDisposed, isTrue, reason: '清除后旧图应已释放');

    // 预载页不得继续持有旧图：已清空或重建为无背景 spec
    final preview = nextPreview(tester);
    expect(
      preview?.backgroundImageSpec,
      isNull,
      reason: '清除后预载页不应再持有已释放的旧背景图',
    );
    expect(tester.takeException(), isNull);
    expectNoDisposedImagePainted(tester, oldImage);

    // 翻到章边界：无异常，背景回纯色（无背景 spec）
    await turnToNextChapter(tester);
    expect(container.read(readerNotifierProvider).currentChapterIndex, 1);
    expect(tester.takeException(), isNull);
    final specs = tester
        .widgetList<ReaderTypographicPage>(find.byType(ReaderTypographicPage))
        .map((p) => p.backgroundImageSpec)
        .whereType<ReaderBackgroundImageSpec>()
        .toList();
    expect(specs, isEmpty, reason: '清除背景图后页面不应再有背景图绘制 spec');
  });

  testWidgets('背景图变化只重载原有预载方向：不凭空补载另一方向', (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    const chapters3 = <BookChapter>[
      BookChapter(url: 'https://book.com/bg-preview/c1', title: '第一章', index: 0),
      BookChapter(url: 'https://book.com/bg-preview/c2', title: '第二章', index: 1),
      BookChapter(url: 'https://book.com/bg-preview/c3', title: '第三章', index: 2),
    ];
    final api = _stubApi()..chapters = chapters3;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: ReaderScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderScreen)),
    );
    await container.read(readerNotifierProvider.notifier).openBook(_book);
    await tester.pumpAndSettle();

    // 打开第二章（索引 1），且此后第一章正文返回空 → 上一章预载不生成预览
    api.contentOverride = (i) => i == 0 ? '' : _shortContent;
    await container.read(readerNotifierProvider.notifier).goToChapter(1);
    await tester.pumpAndSettle();
    await pumpUntil(tester, () => nextPreview(tester) != null);
    expect(
      nextPreview(tester),
      isNotNull,
      reason: '下一章（索引 2）预载页应已构建',
    );
    expect(
      prevPreview(tester),
      isNull,
      reason: '上一章（索引 0）正文为空 → 无上一章预载页',
    );
    final prevCallsBefore = api.calls[0] ?? 0;
    final nextCallsBefore = api.calls[2] ?? 0;

    // 应用背景图（首次）：只重载原本已有预载的下一章方向
    final imageId = await storeImage(tester, _pngBytes1, 'bg.png');
    await container.read(readerNotifierProvider.notifier).applyThemeBackground(
      ReaderThemeStyle(bgImage: imageId, bgType: 2),
    );
    await pumpUntil(tester, () => bgIdentity(tester) != null);
    final image = bgIdentity(tester)!;
    await pumpUntil(tester, () {
      final p = nextPreview(tester);
      return p != null && identical(p.backgroundImageSpec?.image, image);
    });
    expect(
      identical(nextPreview(tester)!.backgroundImageSpec!.image, image),
      isTrue,
      reason: '原有下一章预载页按新图重建',
    );
    expect(
      api.calls[2] ?? 0,
      greaterThan(nextCallsBefore),
      reason: '原有下一章预载方向重新加载',
    );
    expect(
      api.calls[0] ?? 0,
      prevCallsBefore,
      reason: '原本没有上一章预载：背景图变化后不得凭空补载该方向',
    );
    expect(prevPreview(tester), isNull);
    expect(tester.takeException(), isNull);
  });
}
