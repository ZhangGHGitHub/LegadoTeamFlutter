// [背景图片/背景透明度 | 2026-12-27] 阅读背景图片/透明度通道与孤儿清理
// 钩子单测 — 全栈工程师
//
// 行为契约（参考版 ReadStyleResolver.currentBackground/backgroundPath +
// ReadBookStyleConfigRepository.setCurrentBackgroundImageForMode +
// ReadStyleRepository 图片落盘/回收语义）：
// 1. 日/夜各自独立解析图片与类型：`bgType`/`bgTypeNight` != 0 且标识
//    非空才触发图片；实体缺失/不可用回落纯色（颜色仍正确）；
// 2. 透明度 `bgAlpha` 恒 0–100（越界样式常量收敛），随主题携带、只作用
//    于图片层；默认 100；模式切换只更新背景、无中间态（不闪烁）；
// 3. 旧格式主题（无新字段）迁移：图片 ''、透明度 100、颜色显示不变
//    （夜继承日）；
// 4. 选色即回颜色模式：手动改色（预设/自定义）清空已解析图片并清除
//    主题通道，模式切换不回图；
// 5. 纯黑模式（themeAmoled）为应用级 UI 设置，阅读页不消费 → 图片照常
//    显示（与参考版一致）；
// 6. ReaderThemeNotifier 主题库变更后回收孤儿图片：日/夜图片引用变化/
//    删除/导入触发清理；仅透明度/颜色变化不触发目录扫描（滑条逐 tick
//    调用 updateThemeStyle 不扫盘）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/providers/reader/reader_theme_notifier.dart';
import 'package:flutter_legado/src/providers/theme/theme_notifier.dart';
import 'package:flutter_legado/src/services/reader_background_image_store.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';

import '../mocks/mocks.dart';

/// 1x1 透明 PNG（真实可解码）
final List<int> _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
  '/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

/// 内容不同的第二张 PNG（红点，用于区分日/夜实体）
final List<int> _pngBytes2 = img.encodePng(
  img.Image(width: 1, height: 1)..setPixelRgba(0, 0, 255, 0, 0, 255),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockRustApi mockApi;
  late ProviderContainer container;
  late Directory temp;
  late Future<Directory> Function() originalSupportDir;
  late Duration originalRecentProtection;

  setUpAll(registerFallbacks);

  setUp(() async {
    mockApi = MockRustApi();
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
    temp = await Directory.systemTemp.createTemp('legado_reader_bg_chan_');
    originalSupportDir = ReaderBackgroundImageStore.supportDir;
    originalRecentProtection = ReaderBackgroundImageStore.recentWriteProtection;
    ReaderBackgroundImageStore.supportDir = () async => temp;
    ReaderBackgroundImageStore.warmWith(temp);
    // 本文件用例验证「主题库变更后孤儿回收」：关闭最近写入保护（该保护
    // 语义由 reader_background_image_store_test 单独覆盖），使刚存入的
    // 图片在引用移除后即可被回收
    ReaderBackgroundImageStore.recentWriteProtection = Duration.zero;
  });

  tearDown(() async {
    ReaderBackgroundImageStore.supportDir = originalSupportDir;
    ReaderBackgroundImageStore.recentWriteProtection = originalRecentProtection;
    ReaderBackgroundImageStore.resetWarmCache();
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  /// 等待异步初始化/落盘完成（微任务链在首个 timer 前耗尽，双重保险）
  Future<void> pumpInit() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  /// 等待 unawaited 的孤儿清理完成（ensureWarm 已缓存 → 同步扫描）
  Future<void> pumpCleanup() async {
    for (var i = 0; i < 3; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  ReaderState readState() => container.read(readerNotifierProvider);
  ReaderNotifier readNotifier() =>
      container.read(readerNotifierProvider.notifier);

  Future<String> store(List<int> bytes, {String name = 'a.png'}) =>
      ReaderBackgroundImageStore.storeBytes(
        Uint8List.fromList(bytes),
        originalName: name,
      );

  /// 在自有目录直接写一个「自有命名」的孤儿文件（未经主题引用）
  File writeOwnedFile(String ch) {
    final dir = Directory(
      '${temp.path}${Platform.pathSeparator}${ReaderBackgroundImageStore.subDir}',
    )..createSync(recursive: true);
    return File(
      '${dir.path}${Platform.pathSeparator}'
      '${List<String>.filled(32, ch).join()}.png',
    )..writeAsBytesSync(const <int>[1, 2, 3]);
  }

  String pathOf(String id) => ReaderBackgroundImageStore.resolveSync(id);

  // ===== 测试数据 =====

  const dayColor = 0xFFEEEEEE;
  const nightColor = 0xFF123456;

  /// 日夜双图主题样式（type 均可独立配置）
  ReaderThemeStyle imgStyle({
    required String dayId,
    required String nightId,
    int alpha = 100,
    int bgType = 2,
    int bgTypeNight = 2,
  }) => ReaderThemeStyle(
    backgroundColor: dayColor,
    nightBackgroundColor: nightColor,
    bgImage: dayId,
    bgType: bgType,
    nightBgImage: nightId,
    bgTypeNight: bgTypeNight,
    bgAlpha: alpha,
  );

  void seedPrefs({
    String themeMode = 'light',
    String currentId = '',
    List<ReaderTheme> themes = const <ReaderTheme>[],
    bool followTheme = false,
    Map<String, Object> extra = const <String, Object>{},
  }) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': themeMode,
      if (themes.isNotEmpty)
        ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(themes),
      ReaderThemeService.currentIdKey: currentId,
      if (followTheme) ReaderNotifier.followThemeBgKey: true,
      ...extra,
    });
  }

  group('[背景图片] 日/夜独立解析', () {
    test('日间应用主题：日图实体 + 日色 + 透明度随主题', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(currentId: 'theme-img', themes: <ReaderTheme>[]);
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId, alpha: 40),
      );

      expect(readState().backgroundColor, equals(const Color(dayColor)));
      expect(
        readState().backgroundImage,
        pathOf(dayId),
        reason: '日间模式取 bgImage（非 nightBgImage）',
      );
      expect(File(readState().backgroundImage).existsSync(), isTrue);
      expect(readState().backgroundAlpha, 40);
    });

    test('夜间应用主题：夜图实体 + 夜色', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(themeMode: 'dark', currentId: 'theme-img');
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId),
      );

      expect(readState().backgroundColor, equals(const Color(nightColor)));
      expect(readState().backgroundImage, pathOf(nightId));
    });

    test('模式切换：日↔夜图片各只产生一次更新（无中间态）', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(currentId: 'theme-img', themes: <ReaderTheme>[
        ReaderTheme(
          id: 'theme-img',
          name: '图片主题',
          style: imgStyle(dayId: dayId, nightId: nightId),
        ),
      ]);
      container.read(readerNotifierProvider);
      await pumpInit();
      final style = imgStyle(dayId: dayId, nightId: nightId);
      await readNotifier().applyThemeBackground(style);
      expect(readState().backgroundImage, pathOf(dayId));

      final changes = <String>[];
      container.listen<String>(
        readerNotifierProvider.select((s) => s.backgroundImage),
        (_, next) => changes.add(next),
      );

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(
        changes,
        equals(<String>[pathOf(nightId)]),
        reason: '日→夜只允许一次图片更新（无闪烁中间态）',
      );

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.light);
      await pumpInit();
      expect(changes, equals(<String>[pathOf(nightId), pathOf(dayId)]));
    });

    test('bgType=0（颜色模式）：标识残留不触发图片（日夜皆纯色）', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs();
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId, bgType: 0, bgTypeNight: 0),
      );
      expect(readState().backgroundImage, isEmpty);

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId, bgType: 0, bgTypeNight: 0),
        themeMode: ThemeMode.dark,
      );
      expect(readState().backgroundImage, isEmpty);
      expect(readState().backgroundColor, equals(const Color(nightColor)));
    });

    test('仅夜间配置图片：日无图、夜有图（type 独立）', () async {
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs();
      container.read(readerNotifierProvider);
      await pumpInit();

      final style = ReaderThemeStyle(
        backgroundColor: dayColor,
        nightBackgroundColor: nightColor,
        nightBgImage: nightId,
        bgTypeNight: 2,
      );
      await readNotifier().applyThemeBackground(style);
      expect(readState().backgroundImage, isEmpty);

      await readNotifier().applyThemeBackground(style, themeMode: ThemeMode.dark);
      expect(readState().backgroundImage, pathOf(nightId));
    });
  });

  group('[背景透明度] 范围与默认', () {
    test('默认透明度 100；无通道启动时图片空', () async {
      seedPrefs();
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundImage, isEmpty);
      expect(readState().backgroundAlpha, 100);

      // 样式未带 bgAlpha → 默认 100
      await readNotifier().applyThemeBackground(
        const ReaderThemeStyle(backgroundColor: dayColor),
      );
      expect(readState().backgroundAlpha, 100);
    });

    test('越界样式常量收敛 0–100（状态不变量）', () async {
      seedPrefs();
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        const ReaderThemeStyle(backgroundColor: dayColor, bgAlpha: 150),
      );
      expect(readState().backgroundAlpha, 100);

      await readNotifier().applyThemeBackground(
        const ReaderThemeStyle(backgroundColor: dayColor, bgAlpha: -5),
      );
      expect(readState().backgroundAlpha, 0);
    });

    test('透明度随主题携带：模式切换保持不变', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      final style = imgStyle(dayId: dayId, nightId: nightId, alpha: 30);
      seedPrefs(currentId: 'theme-img', themes: <ReaderTheme>[
        ReaderTheme(id: 'theme-img', name: '图片主题', style: style),
      ]);
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(style);
      expect(readState().backgroundAlpha, 30);

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundAlpha, 30);
      expect(readState().backgroundImage, pathOf(nightId));
    });
  });

  group('[背景图片] 回落与迁移', () {
    test('图片实体缺失：回落纯色（颜色仍正确）', () async {
      const missingId =
          'reader_backgrounds/ffffffffffffffffffffffffffffffff.png';
      seedPrefs();
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: missingId, nightId: missingId),
      );
      expect(readState().backgroundImage, isEmpty);
      expect(readState().backgroundColor, equals(const Color(dayColor)));
    });

    test('旧格式主题迁移：无新字段 → 图片空/透明度 100/颜色不变', () async {
      // v2 及更早形态：bgImage 透传占位 + 无 type/night 字段
      const legacyStyle = ReaderThemeStyle(
        backgroundColor: 0xFFDDC090,
        bgImage: 'bg/old.png',
      );
      seedPrefs(currentId: 'theme-legacy');
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(legacyStyle);
      expect(readState().backgroundColor, equals(const Color(0xFFDDC090)));
      expect(
        readState().backgroundImage,
        isEmpty,
        reason: 'bgType 默认 0 → 颜色模式，旧占位标识不渲染',
      );
      expect(readState().backgroundAlpha, 100);

      // 切到夜间：旧主题单色语义 → 背景不变、仍无图
      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFFDDC090)));
      expect(readState().backgroundImage, isEmpty);
    });

    test('启动加载（通道置位）：日间启动解析日图', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      final theme = ReaderTheme(
        id: 'theme-img',
        name: '图片主题',
        style: imgStyle(dayId: dayId, nightId: nightId, alpha: 55),
      );
      seedPrefs(
        currentId: 'theme-img',
        themes: <ReaderTheme>[theme],
        followTheme: true,
      );
      container.read(readerNotifierProvider);
      await pumpInit();

      expect(readState().backgroundColor, equals(const Color(dayColor)));
      expect(readState().backgroundImage, pathOf(dayId));
      expect(readState().backgroundAlpha, 55);
      expect(readNotifier().isFollowingThemeBackground, isTrue);
    });

    test('启动加载（通道置位）：夜间启动解析夜图', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      final theme = ReaderTheme(
        id: 'theme-img',
        name: '图片主题',
        style: imgStyle(dayId: dayId, nightId: nightId),
      );
      seedPrefs(
        themeMode: 'dark',
        currentId: 'theme-img',
        themes: <ReaderTheme>[theme],
        followTheme: true,
      );
      container.read(readerNotifierProvider);
      await pumpInit();

      expect(readState().backgroundColor, equals(const Color(nightColor)));
      expect(readState().backgroundImage, pathOf(nightId));
    });

    test('应用级纯黑模式（themeAmoled）不影响阅读背景图片解析', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(
        currentId: 'theme-img',
        extra: <String, Object>{'themeAmoled': true},
      );
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId),
      );
      // themeAmoled 只作用于应用级 Material 主题（app.dart amoledDark），
      // 阅读页不消费 → 主题图片照常显示（与参考版一致）
      expect(readState().backgroundImage, pathOf(dayId));
      expect(readState().backgroundColor, equals(const Color(dayColor)));
    });
  });

  group('[背景图片] 选色即回颜色模式', () {
    test('updateBackgroundColor：清空图片并清除主题通道；切模式不回图',
        () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(currentId: 'theme-img');
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId),
      );
      expect(readState().backgroundImage, isNotEmpty);
      expect(readNotifier().isFollowingThemeBackground, isTrue);

      readNotifier().updateBackgroundColor(ReaderBackground.green);
      expect(readState().backgroundImage, isEmpty);
      expect(readNotifier().isFollowingThemeBackground, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(ReaderNotifier.followThemeBgKey), isFalse);

      // 通道已清：模式切换走「显式选择保留」路径，图片保持空
      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(ReaderBackground.green));
      expect(readState().backgroundImage, isEmpty);
    });

    test('updateCustomBackgroundColor：清空图片；切模式保留手动色且无图',
        () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      seedPrefs(currentId: 'theme-img');
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(
        imgStyle(dayId: dayId, nightId: nightId),
      );

      const custom = Color(0xFF232323);
      await readNotifier().updateCustomBackgroundColor(custom);
      expect(readState().backgroundImage, isEmpty);
      expect(readState().backgroundColor, equals(custom));
      expect(readNotifier().isFollowingThemeBackground, isFalse);

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(custom));
      expect(readState().backgroundImage, isEmpty);
    });
  });

  group('[背景图片] 主题库孤儿清理钩子', () {
    test('updateThemeStyle 图片引用变化：旧图回收、新图保留、孤儿清理',
        () async {
      final oldId = await store(_pngBytes, name: 'old.png');
      final newId = await store(_pngBytes2, name: 'new.png');
      final orphan = writeOwnedFile('c');
      seedPrefs(themes: <ReaderTheme>[
        ReaderTheme(
          id: 't1',
          name: 'T1',
          style: ReaderThemeStyle(bgImage: oldId, bgType: 2),
        ),
      ]);
      container.read(readerThemeProvider);
      await pumpInit();
      final notifier = container.read(readerThemeProvider.notifier);

      expect(
        await notifier.updateThemeStyle(
          't1',
          ReaderThemeStyle(bgImage: newId, bgType: 2),
        ),
        isTrue,
      );
      await pumpCleanup();
      expect(
        File(pathOf(oldId)).existsSync(),
        isFalse,
        reason: '旧图不再被引用 → 回收',
      );
      expect(File(pathOf(newId)).existsSync(), isTrue, reason: '新引用保留');
      expect(orphan.existsSync(), isFalse, reason: '未引用自有文件一并回收');
    });

    test('updateThemeStyle 仅透明度变化：不触发清理（孤儿与在用图都保留）',
        () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final orphan = writeOwnedFile('c');
      final style = ReaderThemeStyle(bgImage: dayId, bgType: 2, bgAlpha: 40);
      seedPrefs(themes: <ReaderTheme>[
        ReaderTheme(id: 't1', name: 'T1', style: style),
      ]);
      container.read(readerThemeProvider);
      await pumpInit();
      final notifier = container.read(readerThemeProvider.notifier);

      // 引用未变（仅 bgAlpha）→ 跳过目录扫描（滑条逐 tick 不扫盘）
      expect(
        await notifier.updateThemeStyle('t1', style.copyWith(bgAlpha: 55)),
        isTrue,
      );
      await pumpCleanup();
      expect(File(pathOf(dayId)).existsSync(), isTrue);
      expect(
        orphan.existsSync(),
        isTrue,
        reason: '引用未变 → 不触发清理，孤儿留待引用变化时回收',
      );
    });

    test('deleteThemes：被删主题独占图片回收，其余主题引用保留', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      final orphan = writeOwnedFile('c');
      seedPrefs(themes: <ReaderTheme>[
        ReaderTheme(
          id: 't1',
          name: 'T1',
          style: ReaderThemeStyle(bgImage: dayId, bgType: 2),
        ),
        ReaderTheme(
          id: 't2',
          name: 'T2',
          style: ReaderThemeStyle(bgImage: nightId, bgType: 2),
        ),
      ]);
      container.read(readerThemeProvider);
      await pumpInit();
      final notifier = container.read(readerThemeProvider.notifier);

      expect(await notifier.deleteThemes(<String>{'t1'}), 1);
      await pumpCleanup();
      expect(File(pathOf(dayId)).existsSync(), isFalse);
      expect(File(pathOf(nightId)).existsSync(), isTrue);
      expect(orphan.existsSync(), isFalse);
    });

    test('importThemes：导入主题引用的图片保留，孤儿回收', () async {
      final dayId = await store(_pngBytes, name: 'day.png');
      final nightId = await store(_pngBytes2, name: 'night.png');
      final orphan = writeOwnedFile('c');
      seedPrefs(themes: <ReaderTheme>[
        ReaderTheme(
          id: 't1',
          name: 'T1',
          style: ReaderThemeStyle(bgImage: dayId, bgType: 2),
        ),
      ]);
      container.read(readerThemeProvider);
      await pumpInit();
      final notifier = container.read(readerThemeProvider.notifier);

      final imported = ReaderTheme(
        id: 'imp-1',
        name: '导入主题',
        style: ReaderThemeStyle(bgImage: nightId, bgType: 2),
      );
      final result = await notifier.importThemes(
        ReaderThemeCodec.encode(imported),
      );
      expect(result.length, 1);
      await pumpCleanup();
      expect(
        File(pathOf(nightId)).existsSync(),
        isTrue,
        reason: '导入主题引用 → 保留',
      );
      expect(File(pathOf(dayId)).existsSync(), isTrue, reason: '既有主题引用 → 保留');
      expect(orphan.existsSync(), isFalse);
    });
  });
}