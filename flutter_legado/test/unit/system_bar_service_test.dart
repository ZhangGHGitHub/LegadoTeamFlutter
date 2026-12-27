// [深色状态栏图标] SystemBarService.apply 覆盖值透传测试
//
// 缺陷背景（DEF-535-01）：阅读页设置 SystemBarService.readerStatusBarIconDark
// 后，Dart 侧 SystemChrome overlayStyle 已用覆盖值，但同一次 apply 发往
// Android 原生通道 `legado/system_bar` 的 `lightStatusBarIcons` 仍是按
// appBar 亮度推算的全局值。MainActivity 会按该值设置 window insets
// appearance（APPEARANCE_LIGHT_STATUS_BARS），覆盖 SystemChrome 的图标
// 样式，导致阅读页「深色状态栏图标」开关在设备上不生效。
//
// 本测试 mock 原生通道与 SystemChannels.platform，断言：
// - 覆盖值传给原生的 lightStatusBarIcons 与 SystemChrome overlayStyle
//   均使用阅读页覆盖值（两向）；
// - 无覆盖时回落全局 appBar 亮度推算值；
// - 覆盖值切换后重新 apply，原生参数随覆盖值变化（面板开关即时生效路径）。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/services/system_bar_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const systemBarChannel = MethodChannel('legado/system_bar');
  final nativeApplyCalls = <Map<Object?, Object?>>[];
  final overlayCalls = <Map<Object?, Object?>>[];

  setUp(() async {
    nativeApplyCalls.clear();
    overlayCalls.clear();
    // Windows 测试宿主 Platform.isAndroid=false：经测试缝隙走 Android 分支
    SystemBarService.platformIsAndroid = () => true;
    SystemBarService.readerStatusBarIconDark.value = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(systemBarChannel, (call) async {
      if (call.method == 'apply') {
        nativeApplyCalls.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setSystemUIOverlayStyle') {
        overlayCalls.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    // 清空 SystemChrome 内部 overlayStyle 去重缓存，保证每个用例都能观测到
    // 「SystemChrome.setSystemUIOverlayStyle」下发
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle());
    await Future<void>.microtask(() {});
    nativeApplyCalls.clear();
    overlayCalls.clear();
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(systemBarChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    SystemBarService.platformIsAndroid = () => Platform.isAndroid;
    SystemBarService.readerStatusBarIconDark.value = null;
  });

  Future<void> applyWith({
    required bool appBarIsLight,
  }) async {
    await SystemBarService.apply(
      transparentStatusBar: true,
      immNavigationBar: true,
      appBarColor: appBarIsLight
          ? const Color(0xFFFFFFFF)
          : const Color(0xFF121212),
      navigationBarColor: const Color(0xFF121212),
    );
    // SystemChrome overlayStyle 经 microtask 下发
    await Future<void>.microtask(() {});
  }

  group('SystemBarService.apply 阅读页状态栏图标覆盖值', () {
    test('覆盖值 false（浅色图标）+ appBar 浅色：原生参数用覆盖值 false', () async {
      // 全局推算 appBar 浅色 → lightStatusBarIcons=true（深色图标）；
      // 覆盖值 false 必须优先
      SystemBarService.readerStatusBarIconDark.value = false;
      await applyWith(appBarIsLight: true);

      expect(nativeApplyCalls, hasLength(1));
      expect(
        nativeApplyCalls.single['lightStatusBarIcons'],
        isFalse,
        reason: '发往 legado/system_bar 的 lightStatusBarIcons 必须使用覆盖值',
      );
      expect(overlayCalls, isNotEmpty);
      expect(
        overlayCalls.last['statusBarIconBrightness'],
        'Brightness.light',
        reason: '覆盖值 false = 浅色图标',
      );
    });

    test('覆盖值 true（深色图标）+ appBar 深色：原生参数用覆盖值 true', () async {
      // 全局推算 appBar 深色 → lightStatusBarIcons=false（浅色图标）；
      // 覆盖值 true 必须优先
      SystemBarService.readerStatusBarIconDark.value = true;
      await applyWith(appBarIsLight: false);

      expect(nativeApplyCalls, hasLength(1));
      expect(
        nativeApplyCalls.single['lightStatusBarIcons'],
        isTrue,
        reason: '发往 legado/system_bar 的 lightStatusBarIcons 必须使用覆盖值',
      );
      expect(overlayCalls, isNotEmpty);
      expect(
        overlayCalls.last['statusBarIconBrightness'],
        'Brightness.dark',
        reason: '覆盖值 true = 深色图标',
      );
    });

    test('无覆盖（null）：回落全局 appBar 亮度推算值', () async {
      await applyWith(appBarIsLight: true);
      expect(
        nativeApplyCalls.single['lightStatusBarIcons'],
        isTrue,
        reason: 'appBar 浅色 → 深色图标（lightStatusBarIcons=true）',
      );
      await applyWith(appBarIsLight: false);
      expect(
        nativeApplyCalls.last['lightStatusBarIcons'],
        isFalse,
        reason: 'appBar 深色 → 浅色图标（lightStatusBarIcons=false）',
      );
    });

    test('覆盖值切换后重新 apply：原生参数随覆盖值双向变化', () async {
      SystemBarService.readerStatusBarIconDark.value = true;
      await applyWith(appBarIsLight: true);
      SystemBarService.readerStatusBarIconDark.value = false;
      await applyWith(appBarIsLight: true);

      expect(
        nativeApplyCalls.map((c) => c['lightStatusBarIcons']).toList(),
        <bool>[true, false],
        reason: '同一 appBar 亮度下切换覆盖值，原生参数应随之变化',
      );
    });
  });

  group('阅读页系统栏显示模式接管（DEF-537-01）', () {
    test('两个持有者先后接管：释放一个仍接管，释放另一个后结束', () {
      final ownerA = Object();
      final ownerB = Object();
      addTearDown(() {
        SystemBarService.releaseReaderSystemUiMode(ownerA);
        SystemBarService.releaseReaderSystemUiMode(ownerB);
      });

      expect(
        SystemBarService.acquireReaderSystemUiMode(ownerA),
        isTrue,
        reason: '首次接管加入集合返回 true',
      );
      expect(SystemBarService.readerManagesSystemUiMode, isTrue);
      expect(
        SystemBarService.acquireReaderSystemUiMode(ownerA),
        isFalse,
        reason: '同一持有者重复接管不新加入集合返回 false',
      );
      expect(
        SystemBarService.acquireReaderSystemUiMode(ownerB),
        isTrue,
        reason: '第二个持有者接管新加入集合返回 true',
      );
      expect(SystemBarService.readerManagesSystemUiMode, isTrue);

      SystemBarService.releaseReaderSystemUiMode(ownerA);
      expect(
        SystemBarService.readerManagesSystemUiMode,
        isTrue,
        reason: '仍有一个持有者接管时保持接管状态',
      );
      SystemBarService.releaseReaderSystemUiMode(ownerB);
      expect(
        SystemBarService.readerManagesSystemUiMode,
        isFalse,
        reason: '全部持有者释放后结束接管',
      );
    });
  });
}
