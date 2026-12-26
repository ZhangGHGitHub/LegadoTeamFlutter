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
}