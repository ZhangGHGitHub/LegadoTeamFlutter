// 分组管理底部面板布局与交互测试（[分组管理面板化 | 20261227]）
//
// 参考版依据（legado-with-MD3）：
// - `ui/widget/components/modalBottomSheet/AppModalBottomSheet.kt:134-137`：
//   面板高度上限 = 容器高 × 0.8（:165 heightIn(max)）；
// - `AppModalBottomSheet.kt:171-221`：头部三区（左动作 / 居中标题单行
//   省略 / 右动作）；
// - `ui/main/bookshelf/GroupManageSheet.kt:73-74/223-231`：160dp 自适应
//   网格（常规手机两列），横纵间距 8dp；
// - `GroupManageSheet.kt:146-201`：头部「+」下拉菜单；
// - 关闭方式：点遮罩 / 下拉 / 返回键（showModalBottomSheet 默认）。
//
// 本文件在 360dp 画布（1080×1920@3.0）钉住：高度上限与内容自适应、
// 超高内容可滚动、网格两列、头部菜单项、排序切换交互、遮罩关闭、
// 空态渲染。长按拖拽排序的持久化链路见
// book_group_reorder_bookshelf_tab_test.dart；开关/删除/隐私等交互见
// book_group_* 系列测试。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/bookshelf/group_manage_sheet.dart';

import '../mocks/privacy_mock_book_api.dart';

/// 分配书籍链路测试替身：基类 `MockBookApi.setBookGroup` 只更新其内部
/// 样例库 `_books`，不影响 [PrivacyMockBookApi.getBooks] 返回的内存列表；
/// 这里覆写为同步写回 [PrivacyMockBookApi.books]（对齐 Rust
/// `set_book_group` 的落库语义），书架通知器 refresh 后才能读到新组掩码。
class _AssignMockBookApi extends PrivacyMockBookApi {
  _AssignMockBookApi({super.books, super.groups});

  /// 记录 setBookGroup 调用入参（链路断言）
  final List<({String bookUrl, int group})> setBookGroupCalls = [];

  @override
  Future<void> setBookGroup(String bookUrl, int groupId) async {
    setBookGroupCalls.add((bookUrl: bookUrl, group: groupId));
    final idx = books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx >= 0) books[idx] = books[idx].copyWith(group: groupId);
  }
}

/// 360×640 逻辑画布（1080×1920 @ 3.0）：面板高度上限 = 640×0.8 = 512
const Size _kPhysical = Size(1080, 1920);
const double _kDpr = 3.0;
const double _kMaxSheetHeight = 640 * 0.8;

/// 宿主页面：按钮打开分组管理面板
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

/// 分组卡片（网格项外层 Card）
Finder cardOf(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(Card));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 360dp 画布下装载宿主并打开面板
  Future<void> openSheet(WidgetTester tester, List<BookGroup> groups) async {
    SharedPreferences.setMockInitialValues({});
    final api = PrivacyMockBookApi(groups: groups);
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = _kPhysical;
    tester.view.devicePixelRatio = _kDpr;
    addTearDown(tester.view.reset);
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

  testWidgets('高度上限 0.8×屏高：内容超高时限高且网格可滚动', (tester) async {
    // 8 组 = 4 行网格（360dp 两列）：4×152 + 3×8 = 632 > 可用高度
    final groups = [
      for (var i = 1; i <= 8; i++)
        BookGroup(groupId: i, groupName: '组$i', order: i - 1),
    ];
    await openSheet(tester, groups);

    final sheetRect = tester.getRect(find.byType(GroupManageSheetView));
    expect(
      sheetRect.height,
      lessThanOrEqualTo(_kMaxSheetHeight + 0.1),
      reason: '面板高度不得超过 0.8×屏高（512）',
    );
    expect(sheetRect.height, greaterThan(_kMaxSheetHeight - 1),
        reason: '内容超高时面板应顶到高度上限');

    // 网格可滚动：上滑一行半后，原本在视口外（懒构建未装载）的末卡
    // 「组8」进入视口被构建（面板限高内滚动，非整页）
    expect(find.text('组8'), findsNothing, reason: '初始视口只构建前三行');
    await tester.drag(find.byType(GridView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('组8'), findsOneWidget, reason: '网格应在面板限高内滚动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('内容不足时面板随内容收缩（不强行占满 0.8×屏高）', (tester) async {
    await openSheet(tester, [const BookGroup(groupId: 1, groupName: '单组')]);

    final sheetRect = tester.getRect(find.byType(GroupManageSheetView));
    expect(
      sheetRect.height,
      lessThan(_kMaxSheetHeight),
      reason: '单卡内容应使面板收缩（对齐参考版 animateContentSize 语义）',
    );
    expect(find.text('单组'), findsOneWidget);
  });

  testWidgets('360dp 网格两列：160dp 自适应（参考版 GroupCardMinWidth）', (tester) async {
    await openSheet(tester, const [
      BookGroup(groupId: 1, groupName: '甲组', order: 0),
      BookGroup(groupId: 2, groupName: '乙组', order: 1),
      BookGroup(groupId: 3, groupName: '丙组', order: 2),
    ]);

    final rectA = tester.getRect(cardOf('甲组'));
    final rectB = tester.getRect(cardOf('乙组'));
    final rectC = tester.getRect(cardOf('丙组'));
    // 甲、乙同行（360dp 内容宽 328 → floor(328/160) = 2 列）
    expect(rectA.top, rectB.top, reason: '前两卡应同行');
    expect(rectB.left, greaterThan(rectA.left), reason: '乙组在甲组右侧');
    // 丙组在下一行
    expect(rectC.top, greaterThan(rectA.top), reason: '第三卡应换行');
  });

  testWidgets('头部三区：标题居中 + 「+」下拉菜单（新建分组/标签分组规则）', (tester) async {
    await openSheet(tester, const []);

    // 标题（参考版 AppModalBottomSheet.kt:195-205）
    expect(find.text('分组管理'), findsOneWidget);

    // 「+」下拉菜单（参考版 GroupManageSheet.kt:146-201；本仓库无
    // AI 智能分组/标签分组同步实现，菜单为我方已有两项）
    await tester.tap(find.byKey(const ValueKey('group-add-entry')));
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsOneWidget);
    expect(find.text('标签分组规则'), findsOneWidget);
    // 点别处收起菜单
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text('新建分组'), findsNothing);
    expect(find.byType(GroupManageSheetView), findsOneWidget,
        reason: '收起菜单不得误关面板');
  });

  testWidgets('排序菜单：切换「按名称」后卡片按名称重排', (tester) async {
    // 注意 String.compareTo 按 UTF-16 码元比较：乙(U+4E59) < 甲(U+7532)，
    // 故「按名称」时乙组排在甲组之前（与按排序值时的顺序相反）
    await openSheet(tester, const [
      BookGroup(groupId: 1, groupName: '甲组', order: 0),
      BookGroup(groupId: 2, groupName: '乙组', order: 1),
    ]);

    // 初始按排序值：甲组(order=0) 在左
    expect(
      tester.getRect(cardOf('甲组')).left,
      lessThan(tester.getRect(cardOf('乙组')).left),
    );

    await tester.tap(find.byKey(const ValueKey('group-sort-entry')));
    await tester.pumpAndSettle();
    expect(find.text('按排序值'), findsOneWidget);
    expect(find.text('按名称'), findsOneWidget);
    expect(find.text('按书籍数量'), findsOneWidget);
    await tester.tap(find.text('按名称'));
    await tester.pumpAndSettle();

    // 按名称：乙组（码元更小）排在甲组之前（同行左侧）
    expect(
      tester.getRect(cardOf('乙组')).left,
      lessThan(tester.getRect(cardOf('甲组')).left),
      reason: '切换排序后卡片应重排',
    );
  });

  testWidgets('点遮罩关闭面板（参考版 onDismissRequest 语义）', (tester) async {
    await openSheet(tester, [const BookGroup(groupId: 1, groupName: '甲组')]);
    expect(find.byType(GroupManageSheetView), findsOneWidget);

    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(GroupManageSheetView), findsNothing);
  });

  testWidgets('空态：提示文案 + 无溢出异常', (tester) async {
    await openSheet(tester, const []);

    expect(find.text('还没有分组'), findsOneWidget);
    expect(find.text('点击右上角按钮创建第一个分组'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖动被系统取消：临时列表清除，新建分组正常出现', (tester) async {
    // [审查建议 1 | 20261227] 护栏：拖动被系统取消后新建分组，面板必须
    // 正常显示新组（即拖拽工作副本 _dragList 不得滞留遮挡重载结果）。
    // 实现为双保险：LongPressDraggable onDraggableCanceled 清除 +
    // _loadGroups 成功后清除（对齐参考版 GroupManageSheet.kt:113-117
    // LaunchedEffect(groups) 覆盖语义）。实测框架的取消路径本身也会
    // 经 _DragAvatar.finishDrag(canceled) → onDragEnd → _finishDrag
    // 清除副本，两处新增清除属防御性加固（审查建议）。
    await openSheet(tester, const [
      BookGroup(groupId: 1, groupName: '甲组', order: 0),
      BookGroup(groupId: 2, groupName: '乙组', order: 1),
    ]);

    // 长按起手拖动（生成临时列表），微移使拖拽生效
    final gesture = await tester.startGesture(
      tester.getRect(cardOf('甲组')).center,
    );
    await tester.pump(const Duration(milliseconds: 600)); // 长按阈值
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();

    // 系统取消拖动（指针被夺走/无落点）：onDraggableCanceled 清除临时列表
    await gesture.cancel();
    await tester.pumpAndSettle();

    // 取消后新建分组 → 重载后面板应显示新组。
    // 若临时列表滞留，网格仍按旧两组渲染，找不到「丙组」。
    await tester.tap(find.byKey(const ValueKey('group-add-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建分组'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '丙组');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('丙组'), findsOneWidget, reason: '拖动取消后新建分组应出现');
    expect(find.text('甲组'), findsOneWidget);
    expect(find.text('乙组'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分配书籍保存后：面板不关闭，卡片书籍数立即更新', (tester) async {
    // [2.0.533 验收六 修复护栏] 分配成功后面板已刷新书架通知器
    // （state.books 含新组掩码），但卡片计数来自 _bookCountOf 的
    // ref.read(bookshelfNotifierProvider)——面板未 watch 该 Provider，
    // 通知器状态变化不会自动触发重建，必须由 _assignBooks 显式 setState，
    // 否则要关闭面板重开才显示新数量（设备验收 2.0.533 第六节）。
    final api = _AssignMockBookApi(
      books: const [
        Book(bookUrl: 'u1', name: '书一'),
        Book(bookUrl: 'u2', name: '书二'),
      ],
      groups: const [BookGroup(groupId: 1, groupName: '甲组', order: 0)],
    );
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = _kPhysical;
    tester.view.devicePixelRatio = _kDpr;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: _SheetHost()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-group-sheet')));
    await tester.pumpAndSettle();

    // 初始：甲组未分配任何书籍
    expect(find.text(AppStrings.groupBookCount(0)), findsOneWidget);

    // 点卡片 = 给该组分配书籍
    await tester.tap(find.text('甲组'));
    await tester.pumpAndSettle();
    expect(find.text(AppStrings.groupAssignTitle('甲组')), findsOneWidget);

    // 勾选「书一」并保存
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.save));
    await tester.pumpAndSettle();

    // 面板保持打开（未关闭），写入经 setBookGroup 落库（组 id=1 为 2^n，
    // 书一旧掩码 0 → 0|1=1）
    expect(find.byType(GroupManageSheetView), findsOneWidget);
    expect(api.setBookGroupCalls, [(bookUrl: 'u1', group: 1)]);
    // 关键断言：不关闭面板，卡片书籍数立即变为新数值
    expect(
      find.text(AppStrings.groupBookCount(1)),
      findsOneWidget,
      reason: '分配书籍保存后，面板中分组卡片的书籍数应立即更新',
    );
    expect(find.text(AppStrings.groupBookCount(0)), findsNothing);
    expect(tester.takeException(), isNull);
  });
}