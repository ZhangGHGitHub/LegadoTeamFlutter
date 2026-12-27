// 搜索结果 Hero 标签冲突回归测试（2.0.529 实机验收七-1，崩溃 10:56:28）
//
// 根因：搜索结果项封面 heroTag 只用 bookUrl（`book-cover:<bookUrl>`，
// search_screen_builders.part.dart `_buildResultItem`），而搜索为多源聚合、
// 去重键 =「书名|作者|书源」三段（search_notifier.dart `_seenKeys`），不含
// bookUrl——不同书源可返回 bookUrl 相同的多条结果（实机场景：测试站多个
// QA 书源的搜索页都返回 href=/book/1.html，Rust resolve_url 将根相对路径
// 解析为同一绝对 URL）。结果列表同时构建 ≥2 条同 bookUrl 项时，搜索路由
// 子树内即存在多个同 tag Hero；任何涉及搜索页的路由过渡（点结果进详情、
// 详情页返回搜索页、搜索页返回书架）都会触发 HeroController._allHeroesFor
// 的同 tag 断言（heroes.dart:289「multiple heroes that share the same tag
// within a subtree」）。实机 10:56:28 崩溃即此链路（crash_log 覆盖写仅留
// 最近一次，同型断言多次互相覆盖）。
//
// 修复语义：结果列表内重复 bookUrl 仅首条封面携带 Hero tag（参与过渡），
// 后续重复项封面不带 Hero（条目渲染/点击行为不变）。本测试构造「书名不同
// 但 bookUrl 相同」的两条结果复现该场景，断言：
// 1. 树内同 tag Hero 仅一个（首条参与过渡）；
// 2. 涉及搜索页的路由过渡不抛 Hero 断言异常。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    hide Provider, ChangeNotifierProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_legado/src/providers/providers.dart';
import 'package:flutter_legado/src/screens/search_screen.dart';

import '../mocks/mocks.dart';

void main() {
  late MockRustApi mockApi;
  late ProviderContainer container;

  // 实机崩溃同型数据：两条结果书名/作者/书源不同（去重键不同、都入结果），
  // 但 bookUrl 相同（测试站多书源搜索页都指向 /book/1.html）。
  const duplicateBookUrl = 'http://127.0.0.1:18931/book/1.html';
  const duplicateTag = 'book-cover:$duplicateBookUrl';

  setUpAll(registerFallbacks);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockApi = MockRustApi();
    when(() => mockApi.getSearchHistory(limit: any(named: 'limit')))
        .thenAnswer((_) async => []);
    when(() => mockApi.addSearchKeyword(any(), any()))
        .thenAnswer((_) async {});
    when(() => mockApi.clearSearchHistory()).thenAnswer((_) async {});
    when(() => mockApi.cancelSearch()).thenAnswer((_) async {});
    when(() => mockApi.getConfig(any())).thenAnswer((_) async => null);
    when(() => mockApi.setConfig(any(), any())).thenAnswer((_) async {});
    when(() => mockApi.getEnabledBookSources())
        .thenAnswer((_) async => []);
    container = ProviderContainer(
      overrides: [bookApiProvider.overrideWithValue(mockApi)],
    );
    addTearDown(container.dispose);
  });

  Widget wrap(Widget child) {
    return UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: child),
    );
  }

  /// 构造流式搜索批次（字段契约同 BookApi.searchMultiStream，
  /// 与 search_screen_scroll_test.dart 既有夹具一致）
  Map<String, dynamic> makeBatch(
    List<Map<String, dynamic>> books, {
    required String sourceUrl,
    required String sourceName,
    bool isLast = true,
  }) =>
      {
        'source_index': 0,
        'source_url': sourceUrl,
        'source_name': sourceName,
        'books': books,
        'error': null,
        'finished_count': 1,
        'total_count': 1,
        'is_last': isLast,
      };

  /// 打开搜索页并灌入「同 bookUrl 不同名」的两条结果，等待物化渲染。
  Future<void> pumpSearchWithDuplicateResults(WidgetTester tester) async {
    final events = StreamController<Map<String, dynamic>>();
    when(() => mockApi.searchMultiStream(
            any(),
            sourceUrls: any(named: 'sourceUrls'),
            page: any(named: 'page')))
        .thenAnswer((_) => events.stream);

    await tester.pumpWidget(wrap(SearchScreen(initialQuery: 'QA')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 批次1：QA网络-基本UTF8 源的「QA测试书一」
    events.add(makeBatch(
      [
        {
          'origin': 'http://127.0.0.1:18931/qa/basic-utf8',
          'originName': 'QA网络-基本UTF8',
          'name': 'QA测试书一',
          'author': 'QA作者甲',
          'bookUrl': duplicateBookUrl,
        },
      ],
      sourceUrl: 'http://127.0.0.1:18931/qa/basic-utf8',
      sourceName: 'QA网络-基本UTF8',
      isLast: false,
    ));
    // 批次2：另一书源（bodyJs 加工后名字不同）——bookUrl 仍是 /book/1.html
    events.add(makeBatch(
      [
        {
          'origin': 'http://127.0.0.1:18931/qa/bodyjs',
          'originName': 'QA网络-bodyJs加工',
          'name': 'QA-BODYJS-OK测试书一',
          'author': 'QA作者甲',
          'bookUrl': duplicateBookUrl,
        },
      ],
      sourceUrl: 'http://127.0.0.1:18931/qa/bodyjs',
      sourceName: 'QA网络-bodyJs加工',
    ));
    await tester.pump(const Duration(milliseconds: 400));

    // 两条结果都应在树中（去重键含书源/书名，互不归并）
    expect(find.text('QA测试书一'), findsOneWidget);
    expect(find.text('QA-BODYJS-OK测试书一'), findsOneWidget);
    addTearDown(events.close);
  }

  Finder heroesWithTag(Object tag) =>
      find.byWidgetPredicate((w) => w is Hero && w.tag == tag);

  testWidgets('重复 bookUrl 结果仅首条封面携带 Hero（同 tag 树内唯一）',
      (tester) async {
    await pumpSearchWithDuplicateResults(tester);

    // 修复前：两条结果各带一个同 tag Hero → findsOneWidget 失败（复现）；
    // 修复后：仅首条参与过渡 → 恰好一个。
    expect(heroesWithTag(duplicateTag), findsOneWidget);
  });

  testWidgets('重复 bookUrl 结果页路由过渡不抛 Hero 断言', (tester) async {
    await pumpSearchWithDuplicateResults(tester);

    // 复现实机崩溃机制：任何涉及搜索页的路由过渡都会让
    // HeroController._allHeroesFor 扫描搜索路由子树（heroes.dart:1016）。
    // 这里压入一个无 Hero 的空路由模拟「点结果进详情/返回」的过渡方向。
    final navContext = tester.element(find.byType(SearchScreen));
    Navigator.of(navContext).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();

    // 修复前：takeException() 返回「There are multiple heroes that share
    // the same tag within a subtree... book-cover:http://127.0.0.1:18931/
    // book/1.html」断言（与实机 crash_log 同错误）；修复后：无异常。
    expect(tester.takeException(), isNull);
  });
}