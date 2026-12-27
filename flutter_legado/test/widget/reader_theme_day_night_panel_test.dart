// [阅读主题四项设置 | 2026-12-27] 面板「日/夜双色背景色胶囊」+「深色
// 状态栏图标开关」widget 测试
//
// 对齐参考版 BgTextConfigSheet / TinyColorModeSettingItem(ColorModePill) /
// TinySwitchSettingItem(dark_status_icon) 交互：
// - 胶囊初始模式 = App 当前日夜（参考版 remember(currentDarkMode)）；
//   点按胶囊切换日/夜编辑模式，旋钮显示所选模式的背景色（夜间未设置
//   继承日间，迁移语义）；
// - 旋钮点按弹色板，选定颜色写入对应模式的背景色字段（参考版选色即写
//   BgStr/BgStrNight），另一模式字段不变；当前主题即时应用按 App 当前
//   模式解析（夜间字段改动不影响日间背景）；
// - 深色状态栏图标开关显示/写入均按 App 当前模式（上游原版
//   curStatusIconDark() 语义）；
// - 内置主题钉死：开关与胶囊均禁用（既有规则保留）；
// - 网格样张卡按 isNight 渲染日/夜背景色与文字色。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/reader_theme.dart';
import 'package:flutter_legado/src/providers/providers.dart'
    show bookApiProvider;
import 'package:flutter_legado/src/providers/reader/reader_notifier.dart'
    show readerNotifierProvider;
import 'package:flutter_legado/src/providers/reader/reader_theme_notifier.dart';
import 'package:flutter_legado/src/screens/reader_config_panel.dart';
import 'package:flutter_legado/src/screens/reader_theme_screen.dart';
import 'package:flutter_legado/src/services/reader_theme_service.dart';

import '../mocks/mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 日/夜双色自建主题（文字色显式设置，便于样张卡断言）
  const alphaStyle = ReaderThemeStyle(
    backgroundColor: 0xFFEEEEEE,
    nightBackgroundColor: 0xFF123456,
    textColor: 0xFF3E3D3B,
    nightTextColor: 0xFFADADAD,
  );
  const alpha = ReaderTheme(
    id: 'custom-alpha',
    name: 'Alpha',
    style: alphaStyle,
  );

  late ProviderContainer container;

  void seedPrefs({String appThemeMode = 'light'}) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'app_theme_mode': appThemeMode,
      ReaderThemeService.themesKey: ReaderThemeCodec.encodeStoredList(
        <ReaderTheme>[alpha],
      ),
      ReaderThemeService.currentIdKey: '',
    });
  }

  setUp(seedPrefs);

  /// 渲染主题页并返回容器（[appThemeMode] 同时驱动 MaterialApp 与
  /// 阅读侧持久化模式，保持与真实 App 一致）
  Future<ProviderContainer> pumpThemeScreen(
    WidgetTester tester, {
    String appThemeMode = 'light',
  }) async {
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final isDark = appThemeMode == 'dark';
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[bookApiProvider.overrideWithValue(MockRustApi())],
        child: MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
          home: const ReaderThemeScreen(),
        ),
      ),
    );
    final c = ProviderScope.containerOf(
      tester.element(find.byType(ReaderThemeScreen)),
    );
    // 预热阅读器设置加载（同 reader_theme_bg_config_test 模式）
    c.read(readerNotifierProvider);
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> longPressTheme(WidgetTester tester, String name) async {
    await tester.longPress(find.text(name));
    await tester.pumpAndSettle();
  }

  Finder swatch() => find.byKey(const ValueKey('bg-config-swatch'));
  Finder modePill() => find.byKey(const ValueKey('bg-config-mode-pill'));

  /// 点按胶囊「无旋钮一侧」切换日/夜编辑模式
  ///
  /// 旋钮（含 margin）占胶囊约一半宽度，点按旋钮侧 = 打开色板
  /// （参考版 ColorModePill 双区交互：胶囊切换模式 / 旋钮选色），
  /// 切换点按必须避开旋钮区：旋钮在右点左侧，旋钮在左点右侧。
  Future<void> tapPillToggle(
    WidgetTester tester, {
    required bool knobOnRight,
  }) async {
    final rect = tester.getRect(modePill());
    final x = knobOnRight ? rect.left + 12 : rect.right - 12;
    await tester.tapAt(Offset(x, rect.center.dy));
  }

  Finder statusIconSwitch() =>
      find.byKey(const ValueKey('bg-config-status-icon-switch'));

  /// 旋钮色块当前显示色
  Color knobColor(WidgetTester tester) {
    final containerWidget = tester.widget<Container>(
      find.descendant(of: swatch(), matching: find.byType(Container)).first,
    );
    return (containerWidget.decoration! as BoxDecoration).color!;
  }

  /// 弹层内的指定色色块（同 reader_theme_bg_config_test 定位方式）
  Finder dialogColorBlock(Color color) => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.decoration is BoxDecoration &&
          (widget.decoration! as BoxDecoration).color == color,
    ),
  );

  ReaderTheme currentTheme(WidgetTester tester) =>
      container.read(readerThemeProvider).currentTheme!;

  testWidgets('胶囊初始 = App 日模式显示日色；切夜显示夜色', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 日模式：旋钮 = 日间背景色
    expect(knobColor(tester), equals(const Color(0xFFEEEEEE)));

    // 点按胶囊切到夜间编辑模式（面板内独立，AnimatedAlign 200ms；
    // 旋钮此时在左，点胶囊右侧空位）
    await tapPillToggle(tester, knobOnRight: false);
    await tester.pumpAndSettle();
    expect(knobColor(tester), equals(const Color(0xFF123456)));

    // 切回日间（旋钮此时在右，点胶囊左侧空位）
    await tapPillToggle(tester, knobOnRight: true);
    await tester.pumpAndSettle();
    expect(knobColor(tester), equals(const Color(0xFFEEEEEE)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('夜间胶囊选色：写夜间字段、日字段不变、落盘、日背景不受影响', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 切到夜间编辑模式（旋钮此时在左，点胶囊右侧空位）
    await tapPillToggle(tester, knobOnRight: false);
    await tester.pumpAndSettle();

    const picked = Color(0xFFB3E5FC);
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    expect(find.text('背景颜色'), findsOneWidget);
    await tester.tap(dialogColorBlock(picked));
    await tester.pumpAndSettle();

    // 主题样式：夜间字段 = 新色，日间字段原样
    final theme = currentTheme(tester);
    expect(theme.style.nightBackgroundColor, picked.toARGB32());
    expect(theme.style.backgroundColor, 0xFFEEEEEE);
    // 文字色等其余字段原样（只动背景色）
    expect(theme.style.textColor, 0xFF3E3D3B);
    expect(theme.style.nightTextColor, 0xFFADADAD);

    // 落盘（既有主题库链路）
    final persisted = await ReaderThemeService().loadCustomThemes();
    final alphaSaved = persisted.firstWhere((t) => t.id == 'custom-alpha');
    expect(alphaSaved.style.nightBackgroundColor, picked.toARGB32());
    expect(alphaSaved.style.backgroundColor, 0xFFEEEEEE);

    // 面板旋钮刷新为夜间新色
    expect(knobColor(tester), equals(picked));

    // App 当前为日模式：长按 = 选中应用后阅读页背景仍是日间色
    // （夜间字段改动不影响当前模式背景，参考版 currentBackground 语义）
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      equals(const Color(0xFFEEEEEE)),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('切回日胶囊选色：写日字段、夜字段保留', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 先给夜间选一个色（旋钮在左，点胶囊右侧空位切夜）
    await tapPillToggle(tester, knobOnRight: false);
    await tester.pumpAndSettle();
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    await tester.tap(dialogColorBlock(const Color(0xFFB3E5FC)));
    await tester.pumpAndSettle();

    // 切回日间再选色（旋钮在右，点胶囊左侧空位切日）
    await tapPillToggle(tester, knobOnRight: true);
    await tester.pumpAndSettle();
    expect(knobColor(tester), equals(const Color(0xFFEEEEEE)));
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    const dayPicked = Color(0xFFC8E6C9);
    await tester.tap(dialogColorBlock(dayPicked));
    await tester.pumpAndSettle();

    final theme = currentTheme(tester);
    expect(theme.style.backgroundColor, dayPicked.toARGB32());
    // 夜字段保留上一步设置
    expect(theme.style.nightBackgroundColor, 0xFFB3E5FC);

    // App 日模式：阅读页背景即时更新为新的日间色
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      equals(dayPicked),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色状态栏图标开关：日模式显示/写入日字段', (tester) async {
    container = await pumpThemeScreen(tester);
    await longPressTheme(tester, 'Alpha');

    // 行标签（AppStrings 追加文案）
    expect(find.text('深色状态栏图标'), findsOneWidget);
    // 默认 darkStatusIcon = true（参考版/上游默认）
    final sw = tester.widget<Switch>(statusIconSwitch());
    expect(sw.value, isTrue);
    expect(sw.onChanged, isNotNull);

    await tester.tap(statusIconSwitch());
    await tester.pumpAndSettle();

    // 写日字段，夜字段不变
    final theme = currentTheme(tester);
    expect(theme.style.darkStatusIcon, isFalse);
    expect(theme.style.darkStatusIconNight, isFalse);

    // 开关显示值刷新；落盘
    expect(tester.widget<Switch>(statusIconSwitch()).value, isFalse);
    final persisted = await ReaderThemeService().loadCustomThemes();
    expect(
      persisted.firstWhere((t) => t.id == 'custom-alpha').style.darkStatusIcon,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色状态栏图标开关：夜模式显示/写入夜字段', (tester) async {
    seedPrefs(appThemeMode: 'dark');
    container = await pumpThemeScreen(tester, appThemeMode: 'dark');
    await longPressTheme(tester, 'Alpha');

    // 夜模式显示 darkStatusIconNight（默认 false）
    final sw = tester.widget<Switch>(statusIconSwitch());
    expect(sw.value, isFalse);

    await tester.tap(statusIconSwitch());
    await tester.pumpAndSettle();

    final theme = currentTheme(tester);
    expect(theme.style.darkStatusIconNight, isTrue);
    // 日字段不变
    expect(theme.style.darkStatusIcon, isTrue);

    // 夜模式应用主题：阅读页背景 = 主题夜间色（端到端模式感知）
    expect(
      container.read(readerNotifierProvider).backgroundColor,
      equals(const Color(0xFF123456)),
    );

    // 文字色日夜分桶：夜桶 = 主题夜文字色、日桶 = 主题日文字色
    // （_applyTheme 双桶写入；阅读页切模式经既有分桶重载机制生效）
    final nightAdv = await ReaderAdvancedConfig.load(isNight: true);
    final dayAdv = await ReaderAdvancedConfig.load(isNight: false);
    expect(nightAdv.customTextColor, 0xFFADADAD);
    expect(dayAdv.customTextColor, 0xFF3E3D3B);
    expect(tester.takeException(), isNull);
  });

  testWidgets('内置主题面板：状态栏图标开关与日夜胶囊均禁用', (tester) async {
    container = await pumpThemeScreen(tester);
    final builtIn = kBuiltInReaderThemes.firstWhere((t) => t.name == '预设1');

    await longPressTheme(tester, '预设1');

    // 开关禁用
    expect(tester.widget<Switch>(statusIconSwitch()).onChanged, isNull);
    // 胶囊点按不切换编辑模式（旋钮保持日色：预设1 日 = 白）
    expect(knobColor(tester), equals(const Color(0xFFFFFFFF)));
    await tester.tap(modePill());
    await tester.pumpAndSettle();
    expect(knobColor(tester), equals(const Color(0xFFFFFFFF)));
    // 旋钮点按不弹色板
    await tester.tap(swatch());
    await tester.pumpAndSettle();
    expect(find.text('背景颜色'), findsNothing);

    // 样式不变
    final theme = currentTheme(tester);
    expect(theme.style.backgroundColor, builtIn.style.backgroundColor);
    expect(theme.style.darkStatusIcon, builtIn.style.darkStatusIcon);
    expect(tester.takeException(), isNull);
  });

  testWidgets('网格样张卡：isNight 按主题夜/日取值渲染背景与文字色', (tester) async {
    Future<void> pumpCard(bool isNight) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 220,
                child: ReaderThemeCard(
                  theme: alpha,
                  isCurrent: false,
                  manageMode: false,
                  checked: false,
                  isNight: isNight,
                  onTap: () {},
                  onLongPress: () {},
                ),
              ),
            ),
          ),
        ),
      );
    }

    List<Material> cardMaterials() => tester
        .widgetList<Material>(
          find.descendant(
            of: find.byType(ReaderThemeCard),
            matching: find.byType(Material),
          ),
        )
        .toList();

    // 标题样张文字（AppStrings.appTitle，用主题文字色原值）
    Color titleColor() =>
        tester.widget<Text>(find.text(AppStrings.appTitle)).style!.color!;

    // 日间：背景 = 日色、文字 = 日文字色
    await pumpCard(false);
    var materials = cardMaterials();
    expect(
      materials.any((m) => m.color == const Color(0xFFEEEEEE)),
      isTrue,
      reason: '日模式样张背景应为日间色',
    );
    expect(materials.any((m) => m.color == const Color(0xFF123456)), isFalse);
    expect(titleColor(), equals(const Color(0xFF3E3D3B)));

    // 夜间：背景 = 夜色、文字 = 夜文字色
    await pumpCard(true);
    materials = cardMaterials();
    expect(
      materials.any((m) => m.color == const Color(0xFF123456)),
      isTrue,
      reason: '夜模式样张背景应为夜间色',
    );
    expect(materials.any((m) => m.color == const Color(0xFFEEEEEE)), isFalse);
    expect(titleColor(), equals(const Color(0xFFADADAD)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('网格样张卡：旧主题（无夜间色）夜模式仍显示日间色（迁移）', (tester) async {
    const legacyCard = ReaderTheme(
      id: 'legacy',
      name: '旧主题',
      style: ReaderThemeStyle(backgroundColor: 0xFFDDC090, textColor: 0),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 220,
              child: ReaderThemeCard(
                theme: legacyCard,
                isCurrent: false,
                manageMode: false,
                checked: false,
                isNight: true,
                onTap: () {},
                onLongPress: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final materials = tester
        .widgetList<Material>(
          find.descendant(
            of: find.byType(ReaderThemeCard),
            matching: find.byType(Material),
          ),
        )
        .toList();
    // 夜间未设置 → 继承日间色（显示不变）；文字色 0=自动 → 深背景白字/
    // 浅背景黑字按明暗推算
    expect(materials.any((m) => m.color == const Color(0xFFDDC090)), isTrue);
    final titleStyle = tester.widget<Text>(find.text('Aa')).style;
    expect(titleStyle!.color, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
