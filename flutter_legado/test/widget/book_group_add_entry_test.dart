/// 分组管理页「新建分组」入口位置回归测试（2.0.529 验收七-2）
///
/// 背景：实机上分组管理页右下角 FAB 悬浮在底部导航「我的」tab 的同名屏幕
/// 区域上，肌肉记忆点「我的」实际打开了新建分组对话框；空态文案还引导
/// 「点击右下角按钮」。修复后：
/// - 页面不再有任何 FloatingActionButton（底部无悬浮遮挡）；
/// - 「新建分组」入口在顶栏最右（右上角），tooltip 仍为「新建分组」；
/// - 空态文案改为指引右上角。
/// 参考版分组管理为 AppModalBottomSheet 面板、添加动作在面板头部
/// endAction（GroupManageSheet.kt:128/147-156）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/book_group_screen.dart';

import '../mocks/privacy_mock_book_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> boot(WidgetTester tester, List<BookGroup> groups) async {
    SharedPreferences.setMockInitialValues({});
    final api = PrivacyMockBookApi(groups: groups);
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: BookGroupScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('空态：无 FAB，文案指引右上角', (tester) async {
    await boot(tester, const []);

    // 页面任何角落都不应有悬浮按钮（原右下 FAB 遮挡底部导航的根因）。
    expect(find.byType(FloatingActionButton), findsNothing);

    // 空态文案与修复后的入口位置一致。
    expect(find.text('点击右上角按钮创建第一个分组'), findsOneWidget);
  });

  testWidgets('新建分组入口在顶栏（屏幕上半部），点击可打开对话框',
      (tester) async {
    await boot(tester, const []);

    final entry = find.byTooltip('新建分组');
    expect(entry, findsOneWidget);

    // 几何回归护栏：入口中心必须位于屏幕上半部（顶栏），
    // 防止回退成右下角悬浮按钮再次遮挡底部导航点击区。
    final rect = tester.getRect(entry);
    final size = tester.getSize(find.byType(Scaffold).first);
    expect(
      rect.center.dy < size.height / 2,
      isTrue,
      reason: '「新建分组」入口应位于顶栏（右上角），而不是屏幕下半部',
    );

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsWidgets);
    expect(find.byType(TextField), findsWidgets);
  });

  testWidgets('非空列表：仍无 FAB，入口照常可用', (tester) async {
    await boot(tester, [const BookGroup(groupId: 1, groupName: '测试组')]);

    expect(find.text('测试组'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);

    await tester.tap(find.byTooltip('新建分组'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsWidgets);
  });
}