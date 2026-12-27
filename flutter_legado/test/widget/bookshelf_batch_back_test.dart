import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// [书架多选对齐参考版 | 2026-12-27 第二步] 编辑态返回键语义回归测试
/// （对齐参考版 BookshelfScreen.kt 502-507 BackHandler(enabled=isEditMode)：
/// 有选中 → 先清选中并消费；无选中 → 退出编辑态并消费；非编辑态 →
/// 不消费交给宿主）：
/// - 宿主经 [BookshelfFolderBackController.handleBack] 分发（主页模式），
///   第一次返回：有 2 本选中 → 清选中、保持编辑态（true）；
/// - 第二次返回：无选中 → 退出编辑态（true，摘要卡与顶栏退出钮消失）；
/// - 第三次返回：非编辑态且默认分组样式 → false（不消费，交宿主）。
///
/// [测试隔离] 与其他书架 widget 用例同因（MockBookApi 经 rootBundle 惰性
/// 加载样例资产，fake-async 域内仅首个用例可靠完成），本文件只保留一个
/// 用例。
void main() {
  testWidgets('返回键：有选中先清选中，无选中才退出编辑态', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final controller = BookshelfFolderBackController();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(MockBookApi())],
        child: MaterialApp(
          home: BookshelfScreen(folderBackController: controller),
        ),
      ),
    );
    final context = tester.element(find.byType(BookshelfScreen));
    final container = ProviderScope.containerOf(context);
    addTearDown(container.dispose);
    await tester.pump();
    await tester.pump();
    await tester.pump();

    final notifier = container.read(bookshelfNotifierProvider.notifier);
    final state = container.read(bookshelfNotifierProvider);
    final url01 = state.books.firstWhere((b) => b.name == '示例书籍 01').bookUrl;
    final url02 = state.books.firstWhere((b) => b.name == '示例书籍 02').bookUrl;

    notifier.toggleBatchMode();
    await tester.pumpAndSettle();
    notifier.toggleSelect(url01);
    notifier.toggleSelect(url02);
    await tester.pumpAndSettle();
    expect(find.text('已选2本 · 共10本'), findsOneWidget);

    // 第一次返回：有选中 → 清选中、保持编辑态（消费）
    expect(controller.handleBack(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('已选0本 · 共10本'), findsOneWidget,
        reason: '清选中但摘要卡仍在（编辑态保持）');
    expect(find.byTooltip('取消选择'), findsOneWidget,
        reason: '顶栏退出钮仍在（未退出编辑态）');

    // 第二次返回：无选中 → 退出编辑态（消费）
    expect(controller.handleBack(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('已选0本 · 共10本'), findsNothing,
        reason: '退出编辑态后摘要卡消失');
    expect(find.byTooltip('取消选择'), findsNothing,
        reason: '退出编辑态后顶栏退出钮消失');
    expect(
      container.read(bookshelfNotifierProvider).isBatchMode,
      isFalse,
    );

    // 第三次返回：非编辑态（默认分组样式）→ 不消费，交宿主处理
    expect(controller.handleBack(), isFalse);
  });
}