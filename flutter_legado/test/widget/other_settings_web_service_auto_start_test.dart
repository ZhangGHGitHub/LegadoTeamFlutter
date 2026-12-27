// [D5 Web 服务自启 | 2026-12-27] widget 测试：其他设置页
// 「启动应用时打开Web服务」开关
//
// 覆盖口径（任务要求）：
// 1. 开关行渲染、文案与参考版一致（zh「启动应用时打开Web服务」，
//    参考版 strings.xml web_service_auto_start）；
// 2. 默认关闭（偏好未设置 → Switch off）；已存偏好可回显；
// 3. 切换只保存设置：prefs 写入 webServiceAutoStart，**不**调用
//    startServer/stopServer（对齐参考版 OtherConfigViewModel:89-90
//    WebServiceAutoStartChanged 只落盘、不即时启停），也不写
//    `webService` 运行镜像。
//
// 记录型 MockBookApi 子类覆写 startServer/stopServer 计数（其余 BookApi
// 能力沿用 Mock 内存实现，页面加载链路照常工作）。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/constants/pref_keys.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/other_settings_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';
import 'package:flutter_legado/src/widgets/ios_widgets.dart';

/// 记录 Web 服务启停调用的 MockBookApi（断言「切换不启停服务」）
class _RecordingMockBookApi extends MockBookApi {
  final List<int> startServerPorts = <int>[];
  int stopServerCalls = 0;

  @override
  Future<void> startServer({int port = 1122}) async {
    startServerPorts.add(port);
  }

  @override
  Future<void> stopServer() async {
    stopServerCalls++;
  }
}

void main() {
  late _RecordingMockBookApi api;

  setUp(() {
    // 界面文案断言以中文为基准（与 other_settings_replace_default_test 同口径）
    AppStrings.setLocale('zh');
    SharedPreferences.setMockInitialValues({'app_locale': 'zh'});
    api = _RecordingMockBookApi();
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: OtherSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<Finder> autoStartRow(WidgetTester tester) async {
    final row = find.widgetWithText(
      SettingSwitchRow,
      '启动应用时打开Web服务',
    );
    await tester.scrollUntilVisible(
      row,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    return row;
  }

  Finder switchOf(Finder row) =>
      find.descendant(of: row, matching: find.byType(Switch));

  bool switchValue(WidgetTester tester, Finder row) =>
      tester.widget<Switch>(switchOf(row)).value;

  testWidgets('开关行渲染、文案对齐参考版、默认关闭', (tester) async {
    await pumpScreen(tester);

    final row = await autoStartRow(tester);
    expect(row, findsOneWidget);
    expect(
      switchValue(tester, row),
      isFalse,
      reason: '偏好未设置时默认关闭（对齐参考版 OtherSettings.kt:6）',
    );
    // 前置：无启停调用、无镜像写入
    expect(api.startServerPorts, isEmpty);
    expect(api.stopServerCalls, 0);
    expect(await api.getConfig('webService'), isNull);
  });

  testWidgets('已存偏好 true → 开关回显为开', (tester) async {
    SharedPreferences.setMockInitialValues({
      'app_locale': 'zh',
      PrefKeys.webServiceAutoStart: true,
    });
    api = _RecordingMockBookApi();

    await pumpScreen(tester);

    final row = await autoStartRow(tester);
    expect(switchValue(tester, row), isTrue);
  });

  testWidgets('切换开关只写设置：不启动/停止 Web 服务、不写运行镜像', (tester) async {
    await pumpScreen(tester);

    final row = await autoStartRow(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(PrefKeys.webServiceAutoStart),
      isNull,
      reason: '前置：尚无偏好写入',
    );

    // 开启：prefs=true；不触发 startServer（对齐参考版：只落盘，冷启动才生效）
    await tester.tap(switchOf(row));
    await tester.pumpAndSettle();
    expect(switchValue(tester, row), isTrue);
    expect(prefs.getBool(PrefKeys.webServiceAutoStart), isTrue);
    expect(api.startServerPorts, isEmpty, reason: '切换开关不得启动 Web 服务');
    expect(api.stopServerCalls, 0);
    expect(
      await api.getConfig('webService'),
      isNull,
      reason: '切换开关不得写运行镜像（镜像只随真实启停变化）',
    );

    // 关闭：prefs=false；仍不触发任何启停
    await tester.tap(switchOf(row));
    await tester.pumpAndSettle();
    expect(switchValue(tester, row), isFalse);
    expect(prefs.getBool(PrefKeys.webServiceAutoStart), isFalse);
    expect(api.startServerPorts, isEmpty);
    expect(api.stopServerCalls, 0);
  });
}