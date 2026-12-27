// 书籍信息编辑页「我的标签」编辑器（对齐参考版 KindEditor，
// `BookInfoEditScreen.kt:410-549` + `BookInfoEditViewModel.kt:68-77/111-113/146`）。
//
// 覆盖：初始值解析（customTag 按「,」「\n」分隔、trim、去重；kind 不参与）、
// 添加（空/重复忽略）、点按 chip 编辑与「删除」、重置、保存写入 customTag
// （空列表 → null；kind 原样保留）。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/edit_book_info_screen.dart';
import 'package:flutter_legado/src/theme/app_theme.dart';
import 'package:flutter_legado/src/theme/md3_colors.dart';

import '../mocks/mocks.dart';

void main() {
  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// 搭页面并返回捕获 updateBook 入参的回调 holder。
  /// 编辑页 push 在根路由之上（对齐 privacy_read_record_rename_test 的真实
  /// 链路：保存后 Navigator.pop 回根路由）。
  ({Widget wrap, ValueGetter<Book?> captured}) harness(Book book) {
    final api = MockRustApi();
    Book? saved;
    when(() => api.updateBook(any())).thenAnswer((invocation) async {
      saved = invocation.positionalArguments[0] as Book;
    });
    return (
      wrap: ProviderScope(
        overrides: [bookApiProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: AppTheme.palette(
            brightness: Brightness.light,
            palette: Md3Palettes.wh,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => EditBookInfoScreen(book: book),
                    ),
                  ),
                  child: const Text('open-edit'),
                ),
              ),
            ),
          ),
        ),
      ),
      captured: () => saved,
    );
  }

  /// 从根路由进入编辑页（默认 800x600 测试窗口，顶栏 actions 不溢出）
  Future<void> pumpScreen(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(page);
    await tester.pumpAndSettle();
    await tester.tap(find.text('open-edit'));
    await tester.pumpAndSettle();
  }

  /// 默认 800x600 测试窗下编辑区在折叠线外，先 ensureVisible 再操作
  Future<void> tapAdd(WidgetTester tester) async {
    await tester.ensureVisible(find.byTooltip('添加'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加'));
    await tester.pumpAndSettle();
  }

  /// 点按标签 chip（先滚动进视口）
  Future<void> tapTag(WidgetTester tester, String tag) async {
    final finder = find.text(tag);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> tapReset(WidgetTester tester) async {
    await tester.ensureVisible(find.byTooltip('重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重置'));
    await tester.pumpAndSettle();
  }

  Future<void> confirmDialog(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('确定'),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enterTag(WidgetTester tester, String text) async {
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      text,
    );
  }

  const baseBook = Book(
    bookUrl: 'https://src.com/book/tags',
    origin: 'https://src.com',
    originName: '测试书源',
    name: '标签书',
    author: '标签作者',
    tocUrl: 'https://src.com/toc/tags',
  );

  group('初始值', () {
    testWidgets('customTag 按「,」「\n」分隔、trim、去重后显示为 chip；kind 不参与',
        (tester) async {
      final book = baseBook.copyWith(
        kind: '仙侠',
        customTag: ' 玄幻, 武侠\n玄幻,,科幻 ',
      );
      final h = harness(book);
      await pumpScreen(tester, h.wrap);

      expect(find.text('我的标签'), findsOneWidget);
      expect(find.text('玄幻'), findsOneWidget);
      expect(find.text('武侠'), findsOneWidget);
      expect(find.text('科幻'), findsOneWidget);
      // kind（源分类）不进入标签编辑器
      expect(find.text('仙侠'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('customTag 为空：不显示任何 chip，也不显示额外提示文案',
        (tester) async {
      final h = harness(baseBook.copyWith(kind: '仙侠'));
      await pumpScreen(tester, h.wrap);

      expect(find.text('我的标签'), findsOneWidget);
      expect(find.text('仙侠'), findsNothing);
      expect(find.textContaining('暂无'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('添加', () {
    testWidgets('「+」打开「添加标签」对话框，确定后追加 chip', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻'));
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      expect(find.text('添加标签'), findsOneWidget);

      await enterTag(tester, '科幻');
      await confirmDialog(tester);

      expect(find.text('科幻'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('重复标签静默忽略（确定后不新增）', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻'));
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      await enterTag(tester, '玄幻');
      await confirmDialog(tester);

      expect(find.text('玄幻'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('trim 后为空（纯空白）不添加，仅关闭对话框', (tester) async {
      final h = harness(baseBook);
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      await enterTag(tester, '   ');
      await confirmDialog(tester);

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('我的标签'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('取消不追加', (tester) async {
      final h = harness(baseBook);
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      await enterTag(tester, '科幻');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('科幻'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('编辑与删除', () {
    testWidgets('点按 chip 打开「编辑标签」对话框，确定后改名', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻,武侠'));
      await pumpScreen(tester, h.wrap);

      await tapTag(tester, '玄幻');
      expect(find.text('编辑标签'), findsOneWidget);

      await enterTag(tester, '玄幻短篇');
      await confirmDialog(tester);

      expect(find.text('玄幻'), findsNothing);
      expect(find.text('玄幻短篇'), findsOneWidget);
      expect(find.text('武侠'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑成已存在的标签：去重后只剩一个', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻,武侠'));
      await pumpScreen(tester, h.wrap);

      await tapTag(tester, '玄幻');
      await enterTag(tester, '武侠');
      await confirmDialog(tester);

      expect(find.text('武侠'), findsOneWidget);
      expect(find.text('玄幻'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑对话框的「删除」移除该标签', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻,武侠'));
      await pumpScreen(tester, h.wrap);

      await tapTag(tester, '玄幻');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('删除'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('玄幻'), findsNothing);
      expect(find.text('武侠'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('「重置」恢复进入页面时的初始标签', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻'));
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      await enterTag(tester, '科幻');
      await confirmDialog(tester);
      expect(find.text('科幻'), findsOneWidget);

      await tapReset(tester);

      expect(find.text('科幻'), findsNothing);
      expect(find.text('玄幻'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('保存写入 customTag', () {
    testWidgets('未改动标签：保存后 customTag 原样写回，kind 不受影响',
        (tester) async {
      final book = baseBook.copyWith(kind: '仙侠', customTag: '玄幻,武侠');
      final h = harness(book);
      await pumpScreen(tester, h.wrap);

      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();

      final saved = h.captured();
      expect(saved, isNotNull);
      expect(saved!.customTag, '玄幻,武侠');
      expect(saved.kind, '仙侠');
      expect(tester.takeException(), isNull);
    });

    testWidgets('新增标签后保存：customTag 以「,」join', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻'));
      await pumpScreen(tester, h.wrap);

      await tapAdd(tester);
      await enterTag(tester, '科幻');
      await confirmDialog(tester);
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();

      expect(h.captured()?.customTag, '玄幻,科幻');
      expect(tester.takeException(), isNull);
    });

    testWidgets('删光标签后保存：customTag 置 null', (tester) async {
      final h = harness(baseBook.copyWith(customTag: '玄幻'));
      await pumpScreen(tester, h.wrap);

      await tapTag(tester, '玄幻');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('删除'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();

      expect(h.captured()?.customTag, isNull);
      expect(tester.takeException(), isNull);
    });
  });
}