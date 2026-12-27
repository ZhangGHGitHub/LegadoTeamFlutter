// [阅读主题四项设置 | 2026-12-27] 第一项「日夜双色背景」：ReaderNotifier
// 主题背景通道单元测试
//
// 行为契约（对齐参考版 ReadStyleResolver.currentBackground /
// ReadBookController 生效路径，优先级见 reader_notifier.dart
// followThemeBgKey 文档注释）：
// 1. 应用命名主题 → 置位主题通道，背景恒按当前日夜模式取主题
//    nightBackgroundColor（未设置继承 backgroundColor）/backgroundColor；
// 2. 模式切换（setThemeMode 同路 toggleDayNight）→ 通道置位时重新解析
//    日/夜色，且只产生一次背景状态更新（无中间态 → 阅读页不闪烁）；
// 3. 用户手动改色（updateBackgroundColor/updateCustomBackgroundColor）
//    → 清除通道，显式选择一律保留（模式切换不变，[M1] 既有规则）；
// 4. 通道未置位 → 既有解析链路不变：深色 + 从未设置 = 纯黑
//    （纯黑模式不受本次改造影响）；
// 5. 旧主题（无夜间色）迁移语义：夜继承日，显示不变；
// 6. 通道解析结果同步既有 chip 链路（命中预设写索引/否则写自定义），
//    背景 chip 选中态与实际背景一致；
// 7. 启动加载：通道置位时等主题库就绪再解析（避免首帧回落默认色闪烁）。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart';
import 'package:flutter_legado/src/providers/theme/theme_notifier.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;

  setUpAll(registerFallbacks);

  setUp(() {
    mockApi = MockRustApi();
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
  });

  /// 等待异步初始化/落盘完成（微任务链在首个 timer 前耗尽，双重保险）
  Future<void> pumpInit() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  ReaderState readState() => container.read(readerNotifierProvider);
  ReaderNotifier readNotifier() =>
      container.read(readerNotifierProvider.notifier);

  // ===== 测试数据 =====

  /// 日夜双色主题（参考版 bgStr/bgStrNight 成套形态）
  const dualStyle = ReaderThemeStyle(
    backgroundColor: 0xFFEEEEEE,
    nightBackgroundColor: 0xFF123456,
    textColor: 0xFF3E3D3B,
    nightTextColor: 0xFFADADAD,
  );
  const dualTheme = ReaderTheme(id: 'theme-dual', name: '双色', style: dualStyle);

  /// 旧格式主题（单背景色，无夜间字段）
  const legacyTheme = ReaderTheme(
    id: 'theme-legacy',
    name: '旧主题',
    style: ReaderThemeStyle(backgroundColor: 0xFFDDC090),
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

  group('[日夜双色] 应用主题解析日/夜背景色（第一项）', () {
    test('日间模式：解析日间色并置位主题通道', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readNotifier().isFollowingThemeBackground, isFalse);

      await readNotifier().applyThemeBackground(dualStyle);

      expect(readState().backgroundColor, equals(const Color(0xFFEEEEEE)));
      expect(readNotifier().isFollowingThemeBackground, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(ReaderNotifier.followThemeBgKey), isTrue);
    });

    test('夜间模式：解析夜间色', () async {
      seedPrefs(
        themeMode: 'dark',
        currentId: 'theme-dual',
        themes: <ReaderTheme>[dualTheme],
      );
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(dualStyle);

      expect(readState().backgroundColor, equals(const Color(0xFF123456)));
    });

    test('显式传入 themeMode 覆盖持久化模式（面板/主题页切换时刻）', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(
        dualStyle,
        themeMode: ThemeMode.dark,
      );

      expect(readState().backgroundColor, equals(const Color(0xFF123456)));
    });

    test('旧主题迁移：夜间色未设置 → 夜继承日（显示不变）', () async {
      seedPrefs(currentId: 'theme-legacy', themes: <ReaderTheme>[legacyTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(legacyTheme.style);
      expect(readState().backgroundColor, equals(const Color(0xFFDDC090)));

      // 切到夜间：旧主题单色语义 → 背景不变
      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFFDDC090)));
    });
  });

  group('[日夜双色] 模式切换重解析（第一项，无闪烁路径）', () {
    test('通道置位：日→夜→日 各只产生一次背景更新且取值正确', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(dualStyle);
      expect(readState().backgroundColor, equals(const Color(0xFFEEEEEE)));

      // 计数背景色变化：每次切换只允许一个中间态（无闪烁 = 无多余更新）
      final changes = <Color>[];
      container.listen<Color>(
        readerNotifierProvider.select((s) => s.backgroundColor),
        (_, next) => changes.add(next),
      );

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFF123456)));
      expect(changes, equals(<Color>[const Color(0xFF123456)]));

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.light);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFFEEEEEE)));
      expect(
        changes,
        equals(<Color>[const Color(0xFF123456), const Color(0xFFEEEEEE)]),
      );
    });

    test('通道置位 + 应用时写入的 chip 链路值不冻结重解析', () async {
      // 应用白色主题（命中预设 → chip 链路写了索引 0）后切模式：
      // 索引值是「上次解析结果」而非用户手动选择，通道置位时仍须按
      // 主题日/夜色重解析（手动入口会清除通道，见下一组）
      final whiteStyle = dualStyle.copyWith(
        backgroundColor: ReaderBackground.white.toARGB32(),
      );
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(whiteStyle);
      expect(readState().backgroundColor, equals(ReaderBackground.white));

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      // 夜间应取主题夜色 0xFF123456，而非停留在白色索引
      expect(readState().backgroundColor, equals(const Color(0xFF123456)));
    });
  });

  group('[日夜双色] 手动改色清除通道（[M1] 显式选择优先规则不变）', () {
    test('updateCustomBackgroundColor：清通道，模式切换保留手动色', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(dualStyle);
      expect(readNotifier().isFollowingThemeBackground, isTrue);

      const custom = Color(0xFF232323);
      await readNotifier().updateCustomBackgroundColor(custom);

      expect(readNotifier().isFollowingThemeBackground, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(ReaderNotifier.followThemeBgKey), isFalse);
      expect(readState().backgroundColor, equals(custom));

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(custom));
    });

    test('updateBackgroundColor（预设色）：清通道，模式切换保留预设', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();
      await readNotifier().applyThemeBackground(dualStyle);

      readNotifier().updateBackgroundColor(ReaderBackground.green);
      expect(readNotifier().isFollowingThemeBackground, isFalse);
      expect(readState().backgroundColor, equals(ReaderBackground.green));

      await container
          .read(themeNotifierProvider.notifier)
          .setThemeMode(ThemeMode.dark);
      await pumpInit();
      expect(readState().backgroundColor, equals(ReaderBackground.green));
    });
  });

  group('[日夜双色] 纯黑模式与回落（第一项，既有行为不受影响）', () {
    test('通道未置位：深色 + 从未设置 → 纯黑 0xFF000000', () async {
      seedPrefs(themeMode: 'dark');
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFF000000)));
      expect(readNotifier().isFollowingThemeBackground, isFalse);
    });

    test('通道置位但无当前主题 → 回落既有解析（深色纯黑）', () async {
      seedPrefs(themeMode: 'dark', followTheme: true, currentId: '');
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFF000000)));
    });

    test('通道置位 + 显式自定义背景残留 → 主题通道优先（手动入口才让位）', () async {
      seedPrefs(
        themeMode: 'light',
        currentId: 'theme-dual',
        themes: <ReaderTheme>[dualTheme],
        followTheme: true,
        extra: <String, Object>{
          'reader_bg_use_custom': true,
          'reader_custom_bg_color': 0xFF232323,
        },
      );
      container.read(readerNotifierProvider);
      await pumpInit();
      // 加载路径：通道置位 → 主题色优先（主题通道 > 显式冻结，见
      // followThemeBgKey 优先级文档：应用主题即取得背景所有权，
      // 手动改色入口才会让位）
      expect(readState().backgroundColor, equals(const Color(0xFFEEEEEE)));
    });
  });

  group('[日夜双色] 启动加载解析（第一项）', () {
    test('通道置位：日间启动 → 解析主题日间色', () async {
      seedPrefs(
        currentId: 'theme-dual',
        themes: <ReaderTheme>[dualTheme],
        followTheme: true,
      );
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFFEEEEEE)));
      expect(readNotifier().isFollowingThemeBackground, isTrue);
    });

    test('通道置位：夜间启动 → 解析主题夜间色', () async {
      seedPrefs(
        themeMode: 'dark',
        currentId: 'theme-dual',
        themes: <ReaderTheme>[dualTheme],
        followTheme: true,
      );
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFF123456)));
    });

    test('通道置位 + 旧主题：夜间启动继承日间色（迁移）', () async {
      seedPrefs(
        themeMode: 'dark',
        currentId: 'theme-legacy',
        themes: <ReaderTheme>[legacyTheme],
        followTheme: true,
      );
      container.read(readerNotifierProvider);
      await pumpInit();
      expect(readState().backgroundColor, equals(const Color(0xFFDDC090)));
    });
  });

  group('[日夜双色] chip 链路同步（第一项）', () {
    test('非预设色 → 自定义链路（use_custom + reader_custom_bg_color）', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();

      await readNotifier().applyThemeBackground(dualStyle);
      await pumpInit();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('reader_bg_use_custom'), isTrue);
      expect(prefs.getInt('reader_custom_bg_color'), 0xFFEEEEEE);
      expect(readNotifier().useCustomBackground, isTrue);
    });

    test('命中预设色 → 索引链路（清 use_custom，写 reader_bg_color_index）', () async {
      seedPrefs(currentId: 'theme-dual', themes: <ReaderTheme>[dualTheme]);
      container.read(readerNotifierProvider);
      await pumpInit();

      final whiteStyle = dualStyle.copyWith(
        backgroundColor: ReaderBackground.white.toARGB32(),
      );
      await readNotifier().applyThemeBackground(whiteStyle);
      await pumpInit();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('reader_bg_color_index'), 0);
      expect(prefs.getBool('reader_bg_use_custom'), isFalse);
      expect(readState().backgroundColor, equals(ReaderBackground.white));
      expect(readNotifier().useCustomBackground, isFalse);
    });
  });
}
