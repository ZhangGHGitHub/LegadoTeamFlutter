// [背景图片 | 2026-12-28] 背景图绘制层（ReaderBackgroundImageScope /
// ReaderBackgroundImagePainter / ReaderTypographicPage 组合）测试 — 全栈工程师
//
// 覆盖：
// 1. 解码尺寸 = 屏幕逻辑尺寸 × dpr（非原图尺寸）；同路径同目标不重复解码
//    （父级反复重建 / 无关依赖变化零解码，无泄漏）；
// 2. 路径变化：新图解码替换、旧图 post-frame 释放；组件卸载释放当前图；
// 3. 失败记忆：文件缺失/解码失败后条件（路径 + 目标尺寸）不变不再重试；
//    条件变化或换路径后重试；同一条件并发触发只启动一次解码；
// 4. 读文件前大小预检：超保存上限（32MB）按无图处理（不解码）；
// 5. 绘制层：背景图只绘制在文字下方（文字像素覆盖在图上）、透明度只作用于
//    图片层（叠在纯色底上、页面整体不透明）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:flutter_legado/src/services/reader_background_image_store.dart';
import 'package:flutter_legado/src/widgets/paragraph_layout_engine.dart';
import 'package:flutter_legado/src/widgets/reader/reader_background_image.dart';
import 'package:flutter_legado/src/widgets/reader/reader_text_content.dart';

/// 1x1 透明 PNG（真实可解码）
final List<int> _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 生成指定尺寸的纯色 PNG 字节
List<int> _solidPng(int width, int height, int r, int g, int b, [int a = 255]) {
  final image = img.Image(width: width, height: height)
    ..clear(img.ColorRgba8(r, g, b, a));
  return img.encodePng(image);
}

/// 构造一页可渲染的分页结果（单段一行）
PageInfo _samplePageInfo() {
  const line = LineInfo(
    words: <String>['背景图片绘制层测试正文示例'],
    width: 160,
    height: 24,
    startIndex: 0,
    endIndex: 12,
  );
  const paragraph = ParagraphInfo(
    lines: <LineInfo>[line],
    totalHeight: 24,
    startIndex: 0,
    endIndex: 12,
  );
  return const PageInfo(paragraphs: <ParagraphInfo>[paragraph], totalHeight: 24);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('legado_bg_widget_');
    ReaderBackgroundImageScope.debugDecodeAttempts = 0;
  });

  tearDown(() async {
    ReaderBackgroundImageScope.debugDecodeAttempts = 0;
    if (await temp.exists()) {
      // Image.file / 引擎解码可能短暂占用句柄：真实延时重试删除
      for (var attempt = 0; attempt < 20; attempt++) {
        try {
          temp.deleteSync(recursive: true);
          break;
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }
  });

  /// 同步写文件（FakeAsync 区内真实异步 IO 不会完成，测试准备用同步写）
  String writePng(String name, List<int> bytes) {
    final file = File('${temp.path}${Platform.pathSeparator}$name')
      ..writeAsBytesSync(bytes, flush: true);
    return file.path;
  }

  /// 交替放行真实事件循环与帧，直到 [cond] 成立（有界轮询）
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() cond, {
    int rounds = 150,
  }) async {
    for (var i = 0; i < rounds; i++) {
      if (cond()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  /// 渲染 BackgroundImageScope 并捕获当前下发给下游的图
  Future<void> pumpScope(
    WidgetTester tester, {
    required String path,
    required void Function(ui.Image?) onImage,
    double topPadding = 0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(150, 200),
            devicePixelRatio: 1.0,
            padding: EdgeInsets.only(top: topPadding),
          ),
          child: ReaderBackgroundImageScope(
            path: path,
            child: Builder(
              builder: (context) {
                onImage(ReaderBackgroundScopeData.maybeOf(context));
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
  }

  group('[背景图片] ReaderBackgroundImageScope 解码与资源管理', () {
    testWidgets('按目标尺寸解码（非原图尺寸）；重复重建/无关依赖变化不重复解码', (tester) async {
      tester.view.physicalSize = const Size(150, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // 原图 300×600（远大于目标 150×200）
      final path = writePng('big.png', _solidPng(300, 600, 255, 0, 0));
      ui.Image? captured;

      await pumpScope(tester, path: path, onImage: (image) => captured = image);
      await pumpUntil(tester, () => captured != null);
      final decoded = captured!;
      expect(
        decoded.width,
        150,
        reason: '按目标宽度解码（不是原图 300）',
      );
      expect(
        decoded.height,
        200,
        reason: '按目标高度解码（不是原图 600）',
      );
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      expect(decoded.debugDisposed, isFalse);

      // 父级反复重建（同路径同目标）：不重复解码、图对象不变
      for (var i = 0; i < 4; i++) {
        await pumpScope(tester, path: path, onImage: (image) => captured = image);
        await tester.pump();
      }
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      expect(identical(captured, decoded), isTrue);
      expect(decoded.debugDisposed, isFalse);

      // 无关依赖变化（同尺寸同 dpr，仅 padding 变化）：仍不重复解码
      await pumpScope(
        tester,
        path: path,
        onImage: (image) => captured = image,
        topPadding: 12,
      );
      await tester.pump();
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      expect(identical(captured, decoded), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('路径变化：新图替换旧图，旧图 post-frame 释放；卸载释放当前图', (tester) async {
      tester.view.physicalSize = const Size(150, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final firstPath = writePng('a.png', _solidPng(40, 40, 255, 0, 0));
      final secondPath = writePng('b.png', _solidPng(60, 60, 0, 0, 255));
      ui.Image? captured;

      await pumpScope(
        tester,
        path: firstPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(tester, () => captured != null);
      final first = captured!;
      expect(first.debugDisposed, isFalse);

      await pumpScope(
        tester,
        path: secondPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(
        tester,
        () => captured != null && !identical(captured, first),
      );
      final second = captured!;
      expect(second.debugDisposed, isFalse);
      await tester.pump(); // 帧末释放旧图
      expect(
        first.debugDisposed,
        isTrue,
        reason: '换图后旧图应在 post-frame 释放（不泄漏）',
      );
      expect(second.debugDisposed, isFalse);
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 2);

      // 组件卸载：当前图释放
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(
        second.debugDisposed,
        isTrue,
        reason: '组件卸载应释放当前背景图',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('失败记忆：文件缺失后同条件不再重试；换路径后重试；同条件并发只解码一次',
        (tester) async {
      tester.view.physicalSize = const Size(150, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final missingPath = '${temp.path}${Platform.pathSeparator}missing.png';
      ui.Image? captured;

      // 1) 文件缺失：尝试一次，失败后保持纯色
      await pumpScope(
        tester,
        path: missingPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(tester, () => false, rounds: 12);
      expect(captured, isNull);
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);

      // 2) 条件不变（同路径同目标）即使文件出现 + 依赖变化也不重试
      File(missingPath).writeAsBytesSync(_pngBytes, flush: true);
      await pumpScope(
        tester,
        path: missingPath,
        onImage: (image) => captured = image,
        topPadding: 8,
      );
      await pumpUntil(tester, () => false, rounds: 12);
      expect(captured, isNull, reason: '同条件失败已记忆，不重复尝试');
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);

      // 3) 换到有效路径：正常解码
      final validPath = writePng('ok.png', _solidPng(20, 20, 0, 255, 0));
      await pumpScope(
        tester,
        path: validPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(tester, () => captured != null);
      expect(captured!.debugDisposed, isFalse);
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 2);

      // 4) 换回原缺失路径（此时文件已存在）：重试成功
      await pumpScope(
        tester,
        path: missingPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(
        tester,
        () => captured != null && captured!.width == 150,
      );
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('同一条件并发触发只启动一次解码', (tester) async {
      tester.view.physicalSize = const Size(150, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final path = writePng('c.png', _solidPng(30, 30, 10, 20, 30));
      ui.Image? captured;

      await pumpScope(tester, path: path, onImage: (image) => captured = image);
      // 首帧解码尚在途（未放行真实事件循环）：再次触发依赖变化
      await pumpScope(
        tester,
        path: path,
        onImage: (image) => captured = image,
        topPadding: 4,
      );
      await pumpScope(
        tester,
        path: path,
        onImage: (image) => captured = image,
        topPadding: 9,
      );
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      await pumpUntil(tester, () => captured != null);
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('读文件前大小预检：超过保存上限的文件按无图处理（不解码）',
        (tester) async {
      tester.view.physicalSize = const Size(150, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // 用随机访问写入构造「长度 = 上限 + 1」的大文件（不实际分配 32MB 内存）
      final bigPath = '${temp.path}${Platform.pathSeparator}huge.png';
      final raf = File(bigPath).openSync(mode: FileMode.write);
      raf.setPositionSync(ReaderBackgroundImageStore.maxBytes);
      raf.writeByteSync(1);
      raf.closeSync();
      expect(
        File(bigPath).lengthSync(),
        ReaderBackgroundImageStore.maxBytes + 1,
      );

      ui.Image? captured;
      await pumpScope(
        tester,
        path: bigPath,
        onImage: (image) => captured = image,
      );
      await pumpUntil(tester, () => false, rounds: 15);
      expect(captured, isNull, reason: '超上限文件按无图处理（不解码）');
      expect(ReaderBackgroundImageScope.debugDecodeAttempts, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('[背景图片] 绘制层（背景在文字下 / 透明度只作用于图片）', () {
    Future<ui.Image> decodePng(WidgetTester tester, List<int> bytes) async {
      final codec = await tester.runAsync(
        () => ui.instantiateImageCodec(
          Uint8List.fromList(bytes),
          targetWidth: 8,
          targetHeight: 8,
        ),
      );
      final frame = await tester.runAsync(() => codec!.getNextFrame());
      codec!.dispose();
      return frame!.image;
    }

    Future<void> pumpPage(
      WidgetTester tester,
      GlobalKey boundaryKey, {
      required ui.Image image,
      required int alphaPercent,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: RepaintBoundary(
              key: boundaryKey,
              child: SizedBox(
                width: 200,
                height: 300,
                child: ReaderTypographicPage(
                  pageInfo: _samplePageInfo(),
                  pageIndex: 0,
                  totalPages: 1,
                  chapterTitle: null,
                  fontSize: 16,
                  lineHeight: 1.5,
                  paragraphSpacing: 8,
                  backgroundColor: const Color(0xFFFFFFFF),
                  textColor: const Color(0xFF000000),
                  backgroundImageSpec: ReaderBackgroundImageSpec(
                    image: image,
                    alphaPercent: alphaPercent,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<Uint8List> captureRgba(
      WidgetTester tester,
      GlobalKey boundaryKey,
    ) async {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await tester.runAsync(() => boundary.toImage());
      final data = await tester.runAsync(
        () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      return data!.buffer.asUint8List();
    }

    List<int> pixelAt(Uint8List rgba, int width, int x, int y) {
      final offset = (y * width + x) * 4;
      return <int>[
        rgba[offset],
        rgba[offset + 1],
        rgba[offset + 2],
        rgba[offset + 3],
      ];
    }

    testWidgets('背景图只绘制在文字下方：文字像素盖在图片之上', (tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final boundaryKey = GlobalKey();
      final redImage = await decodePng(
        tester,
        _solidPng(8, 8, 255, 0, 0),
      );
      addTearDown(redImage.dispose);

      await pumpPage(
        tester,
        boundaryKey,
        image: redImage,
        alphaPercent: 100,
      );
      final rgba = await captureRgba(tester, boundaryKey);
      const width = 200;
      const height = 300;
      expect(rgba.length, width * height * 4);

      var red = 0;
      var dark = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final p = pixelAt(rgba, width, x, y);
          if (p[0] > 200 && p[1] < 60 && p[2] < 60) red++;
          if (p[0] < 60 && p[1] < 60 && p[2] < 60) dark++;
        }
      }
      expect(red, greaterThan(1000), reason: '背景图应铺满页面（可见）');
      expect(
        dark,
        greaterThan(10),
        reason: '文字应绘制在背景图之上（若图盖住文字则无深色文字像素）',
      );
      // 空白处（左上角）为纯红、完全不透明
      expect(pixelAt(rgba, width, 2, 2), <int>[255, 0, 0, 255]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('透明度只作用于图片层：半透明图叠在纯色底上，页面整体不透明、文字不受影响',
        (tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final boundaryKey = GlobalKey();
      final redImage = await decodePng(
        tester,
        _solidPng(8, 8, 255, 0, 0),
      );
      addTearDown(redImage.dispose);

      await pumpPage(
        tester,
        boundaryKey,
        image: redImage,
        alphaPercent: 50,
      );
      final rgba = await captureRgba(tester, boundaryKey);
      const width = 200;
      const height = 300;

      // 空白处 = 50% 红图 叠 白色纯色底 → (255, ~128, ~128)，且整页仍不透明
      final bg = pixelAt(rgba, width, 2, 2);
      expect(bg[0], inInclusiveRange(240, 255));
      expect(bg[1], inInclusiveRange(110, 145));
      expect(bg[2], inInclusiveRange(110, 145));
      expect(
        bg[3],
        255,
        reason: '透明度只作用于图片层：纯色底与页面整体保持不透明',
      );

      // 文字仍为实色（不随图片透明度变淡）
      var dark = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final p = pixelAt(rgba, width, x, y);
          if (p[0] < 40 && p[1] < 40 && p[2] < 40 && p[3] == 255) dark++;
        }
      }
      expect(dark, greaterThan(10), reason: '文字不受图片透明度影响，保持实色');
      expect(tester.takeException(), isNull);
    });

    testWidgets('ReaderBackgroundImagePainter：透明度 0 不绘制（整页仅纯色底）',
        (tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final boundaryKey = GlobalKey();
      final redImage = await decodePng(tester, _solidPng(8, 8, 255, 0, 0));
      addTearDown(redImage.dispose);

      await pumpPage(tester, boundaryKey, image: redImage, alphaPercent: 0);
      final rgba = await captureRgba(tester, boundaryKey);
      // 空白处仍是白色纯色底（不绘制图片）
      expect(pixelAt(rgba, 200, 2, 2), <int>[255, 255, 255, 255]);
      var red = 0;
      for (var i = 0; i + 3 < rgba.length; i += 4) {
        if (rgba[i] > 200 && rgba[i + 1] < 60 && rgba[i + 2] < 60) red++;
      }
      expect(red, 0, reason: '透明度 0 时图片层不绘制');
      expect(tester.takeException(), isNull);
    });
  });
}
