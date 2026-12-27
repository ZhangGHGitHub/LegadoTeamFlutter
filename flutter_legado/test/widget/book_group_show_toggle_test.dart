// [2.0.521 实机验收 3.6 回归] 分组「在书架显示」开关
//
// 背景：旧实现 _toggleShow 走 updateBookGroup(group.copyWith(show: ...))，
// 但桥接参数只有 id/groupName/cover/order，show 字段传不到 Rust
// （update_book_group 也只覆盖 name/cover/order），数据库 show 列永远不变，
// 实机表现为开关点击完全失效。修复后必须走专用 bookGroupSetShow 单列写。
//
// 本用例钉住：
// 1. 点击开关后以「分组 id + 目标 show 状态」调用 bookGroupSetShow；
// 2. 不再经 updateBookGroup（其桥接面丢 show 字段）；
// 3. 分组列表随之刷新，开关反映数据库新状态。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/widgets/bookshelf/group_manage_sheet.dart';

import '../mocks/mocks.dart';

/// 宿主页面：按钮打开分组管理面板（[分组管理面板化 | 20261227]）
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
  setUpAll(registerFallbacks);

  testWidgets('点击「在书架显示」开关调用 bookGroupSetShow 并刷新列表', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    // 模拟数据库：分组状态可变，bookGroupSetShow 单列更新 show
    final groups = <BookGroup>[
      const BookGroup(groupId: 1, groupName: '验收组', order: 0, show: true),
    ];
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(() => api.getBookGroups()).thenAnswer((_) async => List.of(groups));
    when(() => api.bookGroupSetShow(any(), any())).thenAnswer((inv) async {
      final id = inv.positionalArguments[0] as int;
      final show = inv.positionalArguments[1] as bool;
      final idx = groups.indexWhere((g) => g.groupId == id);
      if (idx < 0) return false;
      groups[idx] = groups[idx].copyWith(show: show);
      return true;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: _SheetHost()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-group-sheet')));
    await tester.pumpAndSettle();

    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue,
        reason: '初始状态 show=true');

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    // 以正确参数调用专用接口：分组 1、目标状态 false
    verify(() => api.bookGroupSetShow(1, false)).called(1);
    // 修复前的路径（show 被桥接丢弃）不得再走
    verifyNever(() => api.updateBookGroup(any()));
    // 列表刷新：开关反映数据库新状态
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse,
        reason: '重载后开关应显示数据库中的新 show 状态');
  });
}