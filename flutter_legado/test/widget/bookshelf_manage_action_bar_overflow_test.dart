// 书架管理页底部操作条溢出回归护栏（20261227；[审查建议 2] 扩至大字体档）
//
// 现象：debug 实机日志反复出现「A RenderFlex overflowed by 27 pixels on
// the right」（docs/DEVICE_ACCEPTANCE_20261227_2.0.529.md §七-1）。
// 定位（docs/RESEARCH_GROUP_SHEET_AND_OVERFLOW_20261227.md §7）：管理页
// 进入勾选状态后底部操作条 Row（bookshelf_manage_screen.dart
// _buildActionBar）= Checkbox 48 + 「已选 N 本」≈51 + 4×TextButton
// minimumSize 64 = 256，总宽 ≈355 > 可用 328（逻辑宽 360 − 水平
// padding 16×2），溢出 ≈27px 与日志数字精确吻合。既有护栏
// （screens_overflow_regress_test）pump 管理页时无勾选、操作条不渲染
// （selectedCount > 0 才构建），恰好漏检。
//
// 本用例：1080×1920@3.0（逻辑宽 360dp）画布下进入管理页并勾选一本书
// （触发操作条首绘），分别在默认字体、系统字体放大 1.3 倍、2.0 倍下
// 断言无界面溢出异常。
// - 修复前（按钮 minimumSize 64×40 + 文本不弹性）：默认字体档失败
//   （RenderFlex 溢出在测试 debug 环境抛 FlutterError → takeException
//   非 null；测试字体 Ahem 字形更宽，溢出量与实机不同但同样 > 0）；
// - 第一版修复（按钮压缩 48×40 + 计数文本 Flexible）只保证默认字体档；
//   系统字体调大后按钮文字变宽、按钮不可收缩，仍可能溢出（审查建议 2）；
// - 现修复分两档：缩放 < 1.3 用固定布局（Expanded 计数 + 压缩按钮，
//   非弹性子项总宽 ≤ ≈257 < 328）；缩放 ≥ 1.3 用横向滚动（文字完整
//   可读），三档均不溢出。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';

import '../mocks/privacy_mock_book_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 场景：360dp 画布 + 系统字体缩放 [textScale]，进入管理页勾选一本书
  /// （触发操作条首绘），断言操作条已渲染且无溢出异常。
  Future<void> runScenario(WidgetTester tester, double textScale) async {
    // 360dp 画布（与 screens_overflow_regress_test 的 pumpScreen 同口径）
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({
      'bookshelfLayoutPortrait': 0,
      'bookshelf_layout_landscape': 0,
    });
    final api = PrivacyMockBookApi(
      books: const [Book(bookUrl: 'b1', name: '书一')],
    );
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: BookshelfManageScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    // 勾选一本：selectedCount > 0 才渲染底部操作条
    // （bookshelf_manage_screen.dart bottomBar 条件）→ 溢出行若存在
    // 在此首绘暴露。此时行内复选框是唯一 Checkbox。
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(
      find.text('已选 1 本'),
      findsOneWidget,
      reason: '操作条应已渲染（${textScale}x 字体）',
    );

    // 分档护栏：缩放 ≥ 1.3 走横向滚动档（key 存在），否则固定布局档。
    // 同时钉住 _buildActionBar 内 textScaler.scale(12)/12 的分档判定。
    final scrollBranch = find.byKey(const ValueKey('manage-action-bar-scroll'));
    if (textScale >= 1.3) {
      expect(
        scrollBranch,
        findsOneWidget,
        reason: '${textScale}x 字体应走横向滚动档',
      );
    } else {
      expect(scrollBranch, findsNothing, reason: '默认字体应为固定布局档');
    }

    // 修复前：RenderFlex 溢出抛 FlutterError → takeException() 非 null，
    // 测试失败；修复后：无异常。
    expect(
      tester.takeException(),
      isNull,
      reason: '底部操作条 360dp 溢出（${textScale}x 字体）',
    );
  }

  testWidgets('BookshelfManageScreen 选中态 360dp 无 RenderFlex 溢出（默认字体）',
      (tester) async {
    await runScenario(tester, 1.0);
  });

  testWidgets('BookshelfManageScreen 选中态 360dp 字体 1.3 倍无溢出（大字体横向滚动档）',
      (tester) async {
    await runScenario(tester, 1.3);
  });

  testWidgets('BookshelfManageScreen 选中态 360dp 字体 2.0 倍无溢出（大字体横向滚动档）',
      (tester) async {
    await runScenario(tester, 2.0);
  });
}