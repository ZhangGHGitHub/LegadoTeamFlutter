// [2.0.521 实机验收 3.7 回归] 书架「更多 → 添加网址」失败提示
//（同名同作者冲突 + 失败明细上限「等 N 本」）
//
// 背景：添加与书架既有书同名同作者、地址不同的书时，Rust add_book 修复后
// 返回明确错误（不再经 INSERT OR REPLACE 静默替换旧书并级联删除其章节）。
// 界面侧 _addBooksByUrl 此前只 debugPrint 失败原因、SnackBar 仅报失败数，
// 用户无从知道发生了什么。修复后失败原因必须透传到 SnackBar。
//
// [独立审查意见 1] 桩必须按真实运行时文本形式抛错：Rust `LegadoError::
// Internal` 经 thiserror Display 自带英文前缀「Internal error: 」，
// BridgeError.message 收到的就是带前缀的整串；不带前缀的「干净」桩拦不住
// 前缀透传问题。用例同时钉住该前缀不得出现在用户可见文本中（由
// friendlyErrorMessage 的包装前缀剥离负责，见 error_message_test）。
//
// 本用例钉住：
// 1. addBook 以对话框输入的地址/书名被调用（无书源时裸 WebBook 兜底）；
// 2. addBook 抛错（带前缀的真实文案）后，SnackBar 同时展示完成计数与
//    失败原因，且不含「Internal error」技术前缀，不得静默失败；
// 3. [独立审查意见 3] 失败超过明细上限（3 条）时截断为前 3 条并补
//    「等 N 本」说明（与同文件本地导入同做法），第 4 条原因不得出现。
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

const _conflictMessage =
    '书架上已存在同名同作者的书《qa_dup_book_a》（作者：（无作者）），'
    '本次添加未生效，原有书籍及其章节未受影响。';

/// 真实运行时形态：LegadoError::Internal 的 Display 前缀会随 FFI 信封
/// 原样进入 BridgeError.message（[独立审查意见 1]）
const _runtimeConflictMessage = 'Internal error: $_conflictMessage';

void main() {
  setUpAll(registerFallbacks);

  /// 泵入空书架并落定初始加载（同 cbz 白名单用例）
  Future<void> pumpShelf(WidgetTester tester, MockRustApi api) async {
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
  }

  /// 打开「更多 → 添加网址」对话框并返回两个输入框 finder
  Future<List<Finder>> openAddUrlDialog(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppStrings.addUrl));
    await tester.pumpAndSettle();
    return [
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          )
          .at(0),
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          )
          .at(1),
    ];
  }

  testWidgets('添加同名同作者网址失败时 SnackBar 展示冲突原因（真实前缀文本）', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    // 无书源：_matchSource 返回 null，走裸 WebBook 兜底分支
    when(() => api.getEnabledBookSources())
        .thenAnswer((_) async => <BookSource>[]);
    // 模拟修复后的 Rust 冲突拒绝：按真实运行时文本（带 thiserror 前缀）抛错
    when(() => api.addBook(any()))
        .thenThrow(BridgeError(message: _runtimeConflictMessage));

    await pumpShelf(tester, api);
    final fields = await openAddUrlDialog(tester);

    // 对话框：输入地址与书名（对齐验收场景：与既有书同名、作者留空）
    await tester.enterText(fields[0], 'http://qa-dup-test.invalid/dup-book');
    await tester.enterText(fields[1], 'qa_dup_book_a');
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(AppStrings.confirm),
      ),
    );
    await tester.pumpAndSettle();

    // addBook 以对话框输入构造的裸 WebBook 被调用
    final captured =
        verify(() => api.addBook(captureAny())).captured.single as Book;
    expect(captured.bookUrl, 'http://qa-dup-test.invalid/dup-book');
    expect(captured.name, 'qa_dup_book_a');

    // 失败原因必须展示给用户：完成计数 + 冲突文案同屏，不得静默
    expect(
        find.textContaining('添加网址完成：成功 0，跳过 0，失败 1'),
        findsOneWidget);
    expect(find.textContaining('书架上已存在同名同作者的书'), findsOneWidget);
    expect(find.textContaining('失败原因'), findsOneWidget);
    // [独立审查意见 1] 技术前缀不得透传给普通用户
    expect(find.textContaining('Internal error'), findsNothing,
        reason: 'Internal error: 前缀必须被 friendlyErrorMessage 剥离');

    // 排空 SnackBar 展示定时器，避免用例结束残留 pending timer
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('批量添加失败超过 3 条时明细截断并补「等 N 本」说明', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = MockRustApi();
    when(() => api.getBooks()).thenAnswer((_) async => <Book>[]);
    when(() => api.getBookGroups()).thenAnswer((_) async => <BookGroup>[]);
    when(() => api.getEnabledBookSources())
        .thenAnswer((_) async => <BookSource>[]);
    // 4 条地址全部失败（真实前缀形态，顺带复核剥离逻辑）
    when(() => api.addBook(any()))
        .thenThrow(BridgeError(message: 'Internal error: 书源请求失败'));

    await pumpShelf(tester, api);
    final fields = await openAddUrlDialog(tester);

    // 地址输入框按 [\n,;] 拆分为 4 条
    await tester.enterText(
      fields[0],
      'http://qa-multi.invalid/1\n'
      'http://qa-multi.invalid/2\n'
      'http://qa-multi.invalid/3\n'
      'http://qa-multi.invalid/4',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(AppStrings.confirm),
      ),
    );
    await tester.pumpAndSettle();

    verify(() => api.addBook(any())).called(4);
    // [独立审查意见 3] 计数 + 前 3 条明细 + 「等 4 本」后缀（与本地导入同做法）
    expect(
        find.textContaining('添加网址完成：成功 0，跳过 0，失败 4'),
        findsOneWidget);
    expect(find.textContaining('等 4 本'), findsOneWidget);
    expect(
        find.textContaining('http://qa-multi.invalid/3：书源请求失败'),
        findsOneWidget,
        reason: '明细应展示前 3 条');
    expect(find.textContaining('http://qa-multi.invalid/4'), findsNothing,
        reason: '第 4 条明细超出上限，不得展示（数量已由「等 4 本」说明）');
    expect(find.textContaining('Internal error'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}