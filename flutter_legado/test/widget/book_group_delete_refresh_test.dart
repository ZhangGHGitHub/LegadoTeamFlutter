// 删除分组后刷新书架（审查 P2-2）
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

  testWidgets('删除分组后刷新书架通知器（getBooks 重新调用）', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    final groups = <BookGroup>[
      const BookGroup(groupId: 1, groupName: '旧组A', order: 0),
    ];
    when(() => api.getBooks()).thenAnswer(
      (_) async => const [
        Book(bookUrl: 'b1', name: '组内书', group: 1),
      ],
    );
    when(() => api.getBookGroups()).thenAnswer((_) async => List.of(groups));
    when(() => api.deleteBookGroup(any())).thenAnswer((invocation) async {
      final id = invocation.positionalArguments.first as int;
      groups.removeWhere((g) => g.groupId == id);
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
    expect(find.text('旧组A'), findsOneWidget);

    // 打开分组卡片的行菜单 → 删除 → 确认
    // （[分组管理面板化] 头部「+」也是 PopupMenuButton<String>，
    // 行菜单必须在卡片范围内定位）
    final card = find.ancestor(
      of: find.text('旧组A'),
      matching: find.byType(Card),
    );
    await tester.tap(
      find.descendant(
        of: card,
        matching: find.byType(PopupMenuButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    verify(() => api.deleteBookGroup(1)).called(1);
    // 首次构建 1 次 + 删除后 refresh 1 次
    verify(() => api.getBooks()).called(2);
  });
}
