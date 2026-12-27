/// 分组管理面板「新建分组」入口位置回归测试
///
/// 背景（2.0.529 验收七-2）：实机上分组管理整页右下角 FAB 悬浮在底部导航
/// 「我的」tab 的同名屏幕区域上，肌肉记忆点「我的」实际打开了新建分组
/// 对话框；空态文案还引导「点击右下角按钮」。修复后入口移入顶栏。
///
/// [分组管理面板化 | 20261227] 分组管理改为底部面板（对齐参考版
/// GroupManageSheet.kt:128/146-156：添加动作在面板头部 endAction 的
/// 「+」下拉菜单），本测试同步改为面板形态：
/// - 面板及宿主任何角落都不应有 FloatingActionButton；
/// - 「+」入口位于面板头部（面板顶部区域），tooltip/菜单含「新建分组」；
/// - 空态文案指引右上角按钮（面板右上角）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/bookshelf/group_manage_sheet.dart';

import '../mocks/privacy_mock_book_api.dart';

/// 宿主页面：按钮打开分组管理面板（面板必须经 showModalBottomSheet
/// 弹出，测试不再以整页 home 形态装载）
class _SheetHost extends StatelessWidget {
  const _SheetHost();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const ValueKey('open-group-sheet'),
          onPressed: () => showGroupManageSheet(context),
          child: const Text('打开分组管理'),
        ),
      ),
    );
  }
}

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
        child: const MaterialApp(home: _SheetHost()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-group-sheet')));
    await tester.pumpAndSettle();
  }

  testWidgets('空态：无 FAB，文案指引右上角', (tester) async {
    await boot(tester, const []);

    // 页面任何角落都不应有悬浮按钮（原右下 FAB 遮挡底部导航的根因）。
    expect(find.byType(FloatingActionButton), findsNothing);

    // 空态文案与修复后的入口位置一致。
    expect(find.text('点击右上角按钮创建第一个分组'), findsOneWidget);
  });

  testWidgets('新建分组入口在面板头部（顶部区域），经下拉菜单可打开对话框',
      (tester) async {
    await boot(tester, const []);

    final entry = find.byKey(const ValueKey('group-add-entry'));
    expect(entry, findsOneWidget);

    // 几何回归护栏：入口必须位于面板头部区域（面板顶部），
    // 防止回退成悬浮按钮再次遮挡底部导航点击区。
    final entryRect = tester.getRect(entry);
    final sheetRect = tester.getRect(find.byType(GroupManageSheetView));
    expect(
      entryRect.center.dy < sheetRect.top + sheetRect.height * 0.35,
      isTrue,
      reason: '「新建分组」入口应位于面板头部（顶部区域），而不是面板中下部',
    );

    // 参考版「+」为下拉菜单（GroupManageSheet.kt:146-201）：
    // 先弹出菜单，再点「新建分组」项打开编辑对话框。
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsOneWidget);
    await tester.tap(find.text('新建分组'));
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsWidgets);
    expect(find.byType(TextField), findsWidgets);
  });

  testWidgets('非空列表：仍无 FAB，入口照常可用', (tester) async {
    await boot(tester, [const BookGroup(groupId: 1, groupName: '测试组')]);

    expect(find.text('测试组'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);

    await tester.tap(find.byKey(const ValueKey('group-add-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建分组'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsWidgets);
  });
}