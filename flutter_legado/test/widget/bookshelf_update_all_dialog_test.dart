// [2.0.521 实机验收附带修复] 书架「更多 → 更新目录（全部）」进度对话框
// 生命周期行为保障
//
// 背景：_updateAllBooks 旧写法在 Navigator.pop 关闭进度对话框后立即 dispose
// 进度 ValueNotifier——退场动画（~150ms）期间 ValueListenableBuilder 仍挂载，
// 窗口内子树重建即访问已释放 notifier（框架断言，全库扫描补充发现，与添加
// 网址等对话框崩溃同源）。修复：进度对话框提取为自持释放时机的
// BatchProgressDialog（notifier 仍由调用方创建——首笔进度写入早于对话框
// 首帧构建；释放改由对话框 State 随子树卸载统一执行）。
//
// 用例定位（如实说明）：本用例按真实操作过程逐步推进界面（更多菜单 → 更新
// 目录 → 进度 → 完成提示），按实机时间线逐帧推进退场动画，验证修复后行为
// 正确：更新结果、完成提示不变、时间线内不出现框架断言。不声称本用例在
// 修复前会失败（失效窗口是否被推进节奏踩中取决于重建时机）；价值在于防止
// 日后回归。
//
// [2.0.521 增量审查意见 1|2] 第二个用例：任务进行中按返回键关闭进度对话框
// （barrierDismissible:false 只挡遮罩点击，挡不住返回键）——任务继续运行并
// 尝试更新进度（经 BatchProgressDialogController 已关闭即跳过写入，不触碰
// 随对话框退场释放的 notifier），全程不出现框架断言；任务收尾不再 pop
// （对话框已被用户关闭时 pop 会误关当前页面）。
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

  testWidgets('更新全部：进度对话框退场时间线无框架断言，完成提示正确', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final books = [
      Book(
        bookUrl: 'b0',
        name: '书零',
        origin: 'https://example.com',
        totalChapterNum: 1,
        canUpdate: true,
      ),
    ];
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => books);
    when(() => api.getBookGroups()).thenAnswer((_) async => []);
    // refreshToc 让出一帧：进度对话框在换源工作期间真实在屏
    when(() => api.refreshToc(any(), any())).thenAnswer((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 32));
      return [];
    });

    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();

    // 更多菜单 → 更新目录（同 bookshelf_layout_render_test 口径）
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新目录'));
    await tester.pump();

    // 实机时间线逐帧推进：refreshToc 让帧期间进度对话框在屏，完成后
    // Navigator.pop 关闭对话框，退场动画窗口全覆盖再落定
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();

    verify(() => api.refreshToc('b0', 'https://example.com')).called(1);
    // 完成提示与修复前一致；进度对话框文本（准备中）已随退场移除
    expect(find.textContaining('目录更新完成：成功 1/1 本'), findsOneWidget);
    expect(find.text(AppStrings.preparing), findsNothing);

    // 排空 SnackBar 展示定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('更新全部：任务进行中返回键关闭进度对话框——任务跑完、无框架断言、不误关页面',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final books = [
      for (var i = 0; i < 3; i++)
        Book(
          bookUrl: 'b$i',
          name: '书$i',
          origin: 'https://example.com',
          totalChapterNum: 1,
          canUpdate: true,
        ),
    ];
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => books);
    when(() => api.getBookGroups()).thenAnswer((_) async => []);
    // 每本让出 150ms：返回键关闭发生在任务进行中；对话框退场动画（~150ms）
    // 结束即 dispose 释放 notifier，此后每本书的进度写入都落在释放之后
    // （修复前写已释放 notifier 必触发框架断言——审查复现口径）
    when(() => api.refreshToc(any(), any())).thenAnswer((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return [];
    });

    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();

    // 更多菜单 → 更新目录：进度对话框在屏，任务已进入第一本的 refreshToc
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('更新目录'));
    await tester.pump();
    expect(find.byType(AlertDialog), findsOneWidget);

    // 任务进行中按返回键关闭进度对话框（系统返回键口径：binding.handlePopRoute）
    await tester.binding.handlePopRoute();
    await tester.pump();
    // 非空验证：对话框确已随返回键关闭（而非任务收尾代关）——让帧 300ms
    // 期间退场动画结束、notifier 已随 dispose 释放，且任务仍在运行中
    // （3 本 × 150ms），第二、三本的进度写入都落在释放之后
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    // 实机时间线逐帧推进：任务收尾与完成提示落在上述窗口之后
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();

    // 任务未因对话框被关闭而中断：三本书全部刷新完毕
    verify(() => api.refreshToc(any(), any())).called(3);
    // 完成提示照常展示
    expect(find.textContaining('目录更新完成：成功 3/3 本'), findsOneWidget);
    // 收尾没有误关当前页面：书架仍在树上（修复前任务收尾的 pop 会因对话
    // 框已被用户关闭而弹掉 home 路由）
    expect(find.byType(BookshelfScreen), findsOneWidget);
    expect(find.text(AppStrings.preparing), findsNothing);

    // 排空 SnackBar 展示定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}