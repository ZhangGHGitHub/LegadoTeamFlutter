// 书籍详情页标签高亮渲染 widget 测试（批3，契约 §2.57；审核 P0-2 整改）
//
// 对标参考版 BookInfoScreen「HighlightTagRow」接入：
// - 求值输入 = `_buildKindLabels(book)`（kind 逗号切分；在线书不含文件大小）
// - 有高亮时：高亮行渲染分组（title + labels ' · ' 连接；title null 不渲染
//   标题行），chips 行只渲染 regular 标签
// - 优雅降级：求值失败/返回非法 → chip 行照旧渲染全部 kind 标签
// - 无标签书不触发求值（对齐参考版 any{} 语义）
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/providers/bookshelf/bookshelf_notifier.dart';
import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/book_info_screen.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;

  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
  });

  Widget wrap(Widget child) => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: child),
      );

  Future<void> loadGroups(List<BookGroup> groups) async {
    when(() => mockApi.getBooks()).thenAnswer((_) async => const []);
    when(() => mockApi.getBookGroups()).thenAnswer((_) async => groups);
    await container.read(bookshelfNotifierProvider.notifier).refresh();
  }

  void stubBook(Book book) {
    when(() => mockApi.getBook(any())).thenAnswer((_) async => book);
    when(() => mockApi.getChapters(any()))
        .thenAnswer((_) async => const <BookChapter>[]);
    when(() => mockApi.getBookSources()).thenAnswer((_) async => const []);
    when(() => mockApi.sourceCallBackBtn(
          event: any(named: 'event'),
          bookUrl: any(named: 'bookUrl'),
          result: any(named: 'result'),
          bookType: any(named: 'bookType'),
        )).thenAnswer((_) async => {
          'invoked': false,
          'jsTrue': false,
          'actions': <dynamic>[],
        });
  }

  void stubEvaluate(String raw) {
    when(() => mockApi.highlightTagRuleEvaluate(
          tagsJson: any(named: 'tagsJson'),
        )).thenAnswer((_) async => raw);
  }

  Future<void> pumpInfo(WidgetTester tester, Book book) async {
    await tester.binding.setSurfaceSize(const Size(400, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(wrap(BookInfoScreen(book: book)));
    await tester.pumpAndSettle();
  }

  testWidgets('求值输入为 kind 标签；高亮行渲染、chips 行只留 regular',
      (tester) async {
    final book = Book(
      bookUrl: 'https://src.com/book/hl',
      name: '高亮书',
      author: '作者',
      kind: '科幻,玄幻',
    );
    stubBook(book);
    stubEvaluate(
      jsonEncode({
        'highlighted': [
          {'title': '题材', 'labels': ['科幻']},
        ],
        'regular': ['玄幻'],
      }),
    );
    await loadGroups(const []);
    await pumpInfo(tester, book);

    // 求值入参 = kind 标签（在线书不含文件大小）
    final captured = verify(
      () => mockApi.highlightTagRuleEvaluate(
        tagsJson: captureAny(named: 'tagsJson'),
      ),
    ).captured.single as String;
    expect(jsonDecode(captured), ['科幻', '玄幻']);

    // 高亮行：分组标题 + 命中标签
    expect(find.text('题材'), findsOneWidget);
    expect(find.text('科幻'), findsOneWidget, reason: '仅高亮行渲染');
    // chips 行：只剩 regular
    expect(find.text('玄幻'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多组渲染：labels 连接、title null 组无标题行、chips 行为空',
      (tester) async {
    final book = Book(
      bookUrl: 'https://src.com/book/hl2',
      name: '多组书',
      kind: '科幻,玄幻,武侠',
    );
    stubBook(book);
    stubEvaluate(
      jsonEncode({
        'highlighted': [
          {'title': 'A组', 'labels': ['科幻', '玄幻']},
          {'title': null, 'labels': ['武侠']},
        ],
        'regular': <String>[],
      }),
    );
    await loadGroups(const []);
    await pumpInfo(tester, book);

    expect(find.text('A组'), findsOneWidget);
    expect(find.text('科幻 · 玄幻'), findsOneWidget);
    expect(find.text('武侠'), findsOneWidget, reason: 'title null 组只渲染标签');
    expect(tester.takeException(), isNull);
  });

  testWidgets('优雅降级：返回非法 JSON → chips 行照旧渲染全部标签',
      (tester) async {
    final book = Book(
      bookUrl: 'https://src.com/book/hl3',
      name: '降级书',
      kind: '科幻,玄幻',
    );
    stubBook(book);
    stubEvaluate('not json');
    await loadGroups(const []);
    await pumpInfo(tester, book);

    // 无高亮行；kind 标签全部回到 chips 行
    expect(find.text('科幻'), findsOneWidget);
    expect(find.text('玄幻'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无标签书不触发求值', (tester) async {
    final book = Book(
      bookUrl: 'https://src.com/book/hl4',
      name: '无标签书',
      author: '作者',
    );
    stubBook(book);
    stubEvaluate('[]');
    await loadGroups(const []);
    await pumpInfo(tester, book);

    // labels 为空不应调用求值（对齐参考版 any{} 语义）
    verifyNever(
      () => mockApi.highlightTagRuleEvaluate(
        tagsJson: any(named: 'tagsJson'),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}