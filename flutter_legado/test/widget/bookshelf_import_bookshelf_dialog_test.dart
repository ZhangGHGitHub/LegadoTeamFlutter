// [2.0.521 实机验收附带修复回归] 书架「更多 → 导入书单」对话框拆除断言
//
// 背景：旧写法在 Navigator.pop 返回后立即 dispose 输入控制器，而对话框
// 退场动画（~150ms）期间 TextField 仍挂载在树上，子树一经重建即触发
// 「TextEditingController was used after being disposed」断言，并进一步
// 引发元素树异常（实机 debug 构建 '_dependents.isEmpty' 崩溃，验收报告
// 3.7 附带发现；与「添加网址」对话框同源，bookshelf_add_url_repro_test
// 已锁定同款断言）。修复：对话框改为自持 StatefulWidget
// （_ImportBookshelfDialog），控制器随对话框子树卸载统一释放。
//
// 本用例按实机时间线逐帧推进（对话框退场动画 + 确认后流程叠加），
// 断言：确认/取消两条路径均不触发框架断言，且导入流程语义不变
// （非 URL 非 JSON 输入 → 「书单格式不对」提示）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  /// pump 真实书架页并等待 Notifier 初始加载落定（同 cbz 白名单用例）
  ///
  /// 视口设为竖屏手机尺寸（同 bookshelf_add_url_repro_test）：溢出菜单是
  /// 限高可滚动浮卡，默认 800x600 测试视口下「导入书单」项不在首屏构建范围。
  Future<void> pumpShelf(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  /// 打开「更多 → 导入书单」对话框
  ///
  /// 溢出菜单是限高（视口 70%）可滚动浮卡，「导入书单」为第 10 项，
  /// 手机视口下可能不在首屏构建范围——先按需滚动到可见再点按。
  Future<void> openImportDialog(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    if (find.text(AppStrings.importBookList).evaluate().isEmpty) {
      final menuStack = find
          .ancestor(
            of: find.byKey(const ValueKey<String>('bookshelf_menu_scrim')),
            matching: find.byType(Stack),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text(AppStrings.importBookList),
        120,
        scrollable: find
            .descendant(of: menuStack, matching: find.byType(Scrollable))
            .first,
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(AppStrings.importBookList));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
      reason: '导入书单对话框应已打开',
    );
  }

  /// 实机时间线推进（同 bookshelf_add_url_repro_test 口径）：点按钮后
  /// 对话框退场动画仍在进行，逐帧（16ms）推进再落定
  Future<void> confirmOnRealDeviceTimeline(WidgetTester tester) async {
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('导入书单：确认走完整流程，退场动画不触发框架断言', (tester) async {
    await pumpShelf(tester);
    await openImportDialog(tester);

    // 输入非 URL、非 JSON 内容：确认后走「书单格式不对」提示分支，
    // 不触达 httpGet/preciseSearch 等外部链路
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'not-a-json',
    );
    await tester.pump();
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.importLabel),
          )
          .hitTestable(),
    );
    await confirmOnRealDeviceTimeline(tester);

    expect(
      find.text(AppStrings.invalidBookListFormat),
      findsOneWidget,
      reason: '非法书单应提示格式错误（语义与修复前一致）',
    );
    // 排空 SnackBar 展示定时器，避免用例结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('导入书单：取消仅拆除对话框，退场动画不触发框架断言', (tester) async {
    await pumpShelf(tester);
    await openImportDialog(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'http://example.com/list.json',
    );
    await tester.pump();
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.cancel),
          )
          .hitTestable(),
    );
    await confirmOnRealDeviceTimeline(tester);

    expect(
      find.byType(TextField),
      findsNothing,
      reason: '对话框应已关闭；修复前此时间线内即触发 dispose 断言',
    );
  });
}