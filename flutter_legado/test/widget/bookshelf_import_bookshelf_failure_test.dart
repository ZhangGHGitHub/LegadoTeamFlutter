// [2.0.521 独立审查意见 5] 书架「更多 → 导入书单」逐条失败原因透传
//
// 背景：_importBookshelf 此前逐条添加失败只统计数量（fail++）+ debugPrint，
// SnackBar 仅报「失败 N」，Rust 侧同名同作者冲突等明确文案用户不可见。
// 现与「添加网址」做法一致：失败原因明细最多 3 条（《书名》：原因），超过
// 上限补「等 N 本」说明（AppStrings.failureCountSuffix，与本地导入同口径）。
//
// [独立审查意见 1] 桩按真实运行时文本形式抛错：LegadoError::Internal 经
// thiserror Display 自带「Internal error: 」前缀随 FFI 信封进入
// BridgeError.message；用例同时钉住该前缀不得出现在用户可见文本中
// （friendlyErrorMessage 负责剥离，见 error_message_test）。
//
// 用例定位：验证修复后行为正确——完成计数、前 3 条失败原因、「等 4 本」
// 说明同屏，第 4 条原因不展示。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/bridge/ffi.dart';
import 'package:flutter_legado/src/l10n/app_strings.dart';
import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/bookshelf_screen.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  testWidgets('书单导入：逐条失败原因明细 + 「等 N 本」说明', (tester) async {
    SharedPreferences.setMockInitialValues({});
    // 竖屏手机视口（同 bookshelf_import_bookshelf_dialog_test）：溢出菜单是
    // 限高可滚动浮卡，「导入书单」为第 10 项，默认视口下可能不在首屏构建范围
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.getEnabledBookSources())
        .thenAnswer((_) async => <BookSource>[]);
    when(() => api.preciseSearch(
          any(),
          any(),
          sourceUrls: any(named: 'sourceUrls'),
        ))
        .thenAnswer(
          (_) async => const SearchBook(
            bookUrl: 'http://found.example/book',
            name: '命中书',
            author: '作者',
          ),
        );
    // 4 条全部冲突失败：真实运行时形态（带 thiserror 前缀）
    when(() => api.addBook(any())).thenThrow(
      const BridgeError(
        message:
            'Internal error: 书架上已存在同名同作者的书，本次添加未生效，原有书籍及其章节未受影响。',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: const MaterialApp(home: BookshelfScreen()),
      ),
    );
    // _loadSettings/_loadBooks/_loadGroups 微任务落定
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // 打开「更多 → 导入书单」（菜单限高滚动，必要时先滚动到可见）
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    if (find.text(AppStrings.importBookList).evaluate().isEmpty) {
      final menuStack = find
          .ancestor(
            of: find.byKey(const ValueKey<String>('bookshelf_menu_scrim')),
            matching: find.byType(Stack),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text(AppStrings.importBookList),
        120,
        scrollable: find
            .descendant(of: menuStack, matching: find.byType(Scrollable))
            .first,
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(AppStrings.importBookList));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
      reason: '导入书单对话框应已打开',
    );

    // 输入 4 条书单（JSON 数组直接解析，不走 httpGet）
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '[{"name":"书一","author":"作者"},{"name":"书二","author":"作者"},'
      '{"name":"书三","author":"作者"},{"name":"书四","author":"作者"}]',
    );
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.text(AppStrings.importLabel),
          )
          .hitTestable(),
    );
    // 实机时间线推进（同 bookshelf_add_url_repro_test 口径）：对话框退场
    // 动画 + 逐条导入流程叠加，逐帧（16ms）推进再落定
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();

    verify(() => api.preciseSearch(any(), any(),
            sourceUrls: any(named: 'sourceUrls')))
        .called(4);
    // 完成计数 + 前 3 条失败原因 + 「等 4 本」说明（与本地导入同口径）
    expect(
        find.textContaining('书单导入完成：成功 0，跳过 0，失败 4'),
        findsOneWidget);
    expect(find.textContaining('失败原因'), findsOneWidget);
    expect(find.textContaining('《书一》'), findsOneWidget);
    expect(find.textContaining('《书三》'), findsOneWidget);
    expect(find.textContaining('等 4 本'), findsOneWidget);
    expect(find.textContaining('《书四》'), findsNothing,
        reason: '第 4 条明细超出上限，不得展示（数量已由「等 4 本」说明）');
    // 技术前缀不得透传给普通用户
    expect(find.textContaining('Internal error'), findsNothing);

    // 排空 SnackBar 展示定时器，避免用例结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}