import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';
import 'package:flutter_legado/src/services/mock_book_api.dart';

/// 选择模式（批量）书卡列表渲染回归测试
///
/// 背景：台账 1-5 P0「选择模式书卡列表不渲染」。此前整屏空白已修，但选择
/// 模式下书架列表/网格分支仍未完整呈现书卡（封面+书名+作者）+ 勾选态。
/// 本测试 pump 真实 [BookshelfScreen]（注入 MockBookApi，消费合成脱敏
/// 样例资产 assets/mock_data/bookshelf_sample.json 的 10 本书），
/// 复现并锁定「进入选择模式后书卡行仍渲染 + 点按切换勾选 + 胶囊数字变化」。
///
/// [测试隔离] 仅保留列表视图用例：网格视图用例已拆至独立文件
/// bookshelf_grid_mode_test.dart——MockBookApi 经 rootBundle 惰性加载
/// 样例资产，fake-async 域中资产加载仅在该进程内首个用例可靠完成，
/// 同文件第二用例会停留在 isLoading 骨架分支且无界 pumpAndSettle
/// 永不收敛（骨架 shimmer 为持续 repeat 动画）。
void main() {
  /// pump 真实书架页并返回其 ProviderScope 的容器（Riverpod 2.x 用
  /// ProviderScope.containerOf 取回，避免已移除的 `container:` 参数）。
  Future<ProviderContainer> pumpShelf(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(MockBookApi())],
        child: MaterialApp(home: BookshelfScreen()),
      ),
    );
    final context = tester.element(find.byType(BookshelfScreen));
    return ProviderScope.containerOf(context);
  }

  testWidgets('选择模式下书卡列表完整渲染且可勾选', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = await pumpShelf(tester);
    addTearDown(container.dispose);
    // Notifier build() 里 _loadSettings/_loadBooks/_loadGroups 走微任务 + 异步，
    // 连续 pump 让状态落定（isLoading=false、books 就绪）。
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // 正常模式：书名在列表行可见
    expect(find.text('示例书籍 01'), findsOneWidget,
        reason: '正常模式书卡行应渲染书名');

    // 进入选择模式
    container.read(bookshelfNotifierProvider.notifier).toggleBatchMode();
    await tester.pumpAndSettle();

    // [P0 根因] 选择模式下书卡列表仍必须完整渲染（书名出现于书卡行，
    // 而非仅「最近阅读」行）——这是此前被拒修复的缺陷点。
    expect(
      find.text('示例书籍 01'),
      findsOneWidget,
      reason: '选择模式下书卡行必须渲染书名（P0 缺陷点）',
    );

    // [书架多选对齐参考版 2026-12-27] 编辑态顶栏动作集（参考版
    // BookshelfScreen.kt 610-681：全选/反选/下载/移入分组/删除选中 +
    // 左侧导航位「取消选择」退出钮）；私密钮仅已设密码时显示。
    expect(find.byIcon(Icons.select_all), findsOneWidget, reason: '全选');
    expect(find.byIcon(Icons.refresh), findsOneWidget, reason: '反选');
    expect(find.byIcon(Icons.download), findsOneWidget, reason: '下载');
    expect(find.byIcon(Icons.bookmarks), findsOneWidget, reason: '移入分组');
    expect(find.byIcon(Icons.delete), findsOneWidget, reason: '删除选中');
    // 退出钮=顶栏左侧导航位（参考版 navigationIcon：Clear + 取消选择）
    expect(find.byTooltip('取消选择'), findsOneWidget);
    // 摘要卡关闭钮（参考版 BookshelfEditStickySummary：close「关闭」）
    expect(find.byTooltip('关闭'), findsOneWidget);

    // 摘要卡：未勾选时「已选0本 · 共10本」（参考版 bookshelf_selected_count
    // + bookshelf_total_count 口径）
    expect(find.text('已选0本 · 共10本'), findsOneWidget, reason: '初始未选');

    // 点按书卡 → 勾选态切换，计数 0 → 1
    await tester.tap(find.text('示例书籍 01'));
    await tester.pumpAndSettle();
    expect(find.text('已选1本 · 共10本'), findsOneWidget,
        reason: '点按后摘要计数应变为 1');

    // 再点一次 → 取消勾选，计数回到 0
    await tester.tap(find.text('示例书籍 01'));
    await tester.pumpAndSettle();
    expect(find.text('已选0本 · 共10本'), findsOneWidget,
        reason: '再点按后计数应回到 0');
  });
}
