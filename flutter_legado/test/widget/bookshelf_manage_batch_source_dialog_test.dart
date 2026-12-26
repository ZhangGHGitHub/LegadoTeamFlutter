// [2.0.521 实机验收附带修复] 书架管理「批量换源」进度对话框生命周期行为保障
//
// 背景：_switchSelectedSource 旧写法在 Navigator.pop 关闭进度对话框后立即
// dispose 进度 ValueNotifier——退场动画（~150ms）期间 ValueListenableBuilder
// 仍挂载，窗口内子树重建即访问已释放 notifier（框架断言，全库扫描补充发现，
// 与添加网址等对话框崩溃同源）。修复：进度对话框提取为自持释放时机的
// BatchProgressDialog（notifier 仍由调用方创建——首笔进度写入可能早于对话
// 框首帧构建；释放改由对话框 State 随子树卸载统一执行）。
//
// 用例定位（如实说明）：本用例按真实操作过程逐步推进界面（勾选 → 换源 →
// 选目标源 → 确认 → 进度 → 完成提示），按实机时间线逐帧推进退场动画，
// 验证修复后行为正确：换源结果、完成提示不变、时间线内不出现框架断言。
// 不声称本用例在修复前会失败（失效窗口是否被推进节奏踩中取决于重建时机）；
// 价值在于防止日后回归。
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
import 'package:flutter_legado/src/screens/bookshelf_manage_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('批量换源：进度对话框退场时间线无框架断言，完成提示正确', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    stubEmptyWebdavServers(api);
    when(() => api.getBooks()).thenAnswer(
      (_) async => const [
        Book(
          bookUrl: 'u1',
          name: '书一',
          author: '作者',
          origin: 'https://old.example',
        ),
      ],
    );
    when(() => api.getEnabledBookSources()).thenAnswer(
      (_) async => const [
        BookSource(
          bookSourceUrl: 'https://new.example',
          bookSourceName: '新源',
        ),
      ],
    );
    when(() => api.preciseSearch(
          any(),
          any(),
          sourceUrls: any(named: 'sourceUrls'),
        ))
        .thenAnswer(
          (_) async => const SearchBook(
            bookUrl: 'https://new.example/b1',
            name: '书一',
            author: '作者',
            origin: 'https://new.example',
          ),
        );
    when(() => api.switchSource(any(), any(), any()))
        .thenAnswer((_) async => '{}');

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
    await tester.pumpAndSettle();

    // 勾选书籍 → 底部操作栏 → 点「换源」
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.changeSource));
    await tester.pumpAndSettle();

    // 目标源选择对话框 → 点「新源」
    await tester.tap(find.text('新源'));
    await tester.pumpAndSettle();

    // 确认对话框 → 点「换源」（限定 AlertDialog 内，底栏有同名按钮）
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.changeSource),
          )
          .hitTestable(),
    );

    // 进度对话框随确认出现、换源工作经桩即刻完成；实机时间线逐帧推进：
    // 完成后 Navigator.pop 关闭进度对话框，退场动画窗口全覆盖
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();

    verify(
      () => api.switchSource('u1', 'https://new.example', 'https://new.example/b1'),
    ).called(1);
    // 完成提示与修复前一致；进度对话框（准备中/进度文本）已随退场移除
    expect(find.text('批量换源完成：成功 1/1 本'), findsOneWidget);
    expect(find.text(AppStrings.preparing), findsNothing);

    // 排空 SnackBar 展示定时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}