import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_legado/src/services/mock_book_api.dart';
import 'package:flutter_legado/src/models/models.dart';

/// MockBookApi 全方法可调用性验证
///
/// 确保 Mock 实现的所有方法均可正常调用且返回合理数据，
/// 不抛出 UnimplementedError，UI 轨可全界面跑通。
void main() {
  // MockBookApi 书架方法经守卫惰性读取样例资产（rootBundle），需先初始化 binding
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBookApi api;

  setUp(() {
    api = MockBookApi();
  });

  group('初始化/版本', () {
    test('initialize 不抛异常', () async {
      await api.initialize();
    });

    test('getVersion 返回 mock 版本号', () async {
      final v = await api.getVersion();
      expect(v, contains('mock'));
    });
  });

  group('书架操作', () {
    test('getBooks 返回 10 本样例书', () async {
      final books = await api.getBooks();
      expect(books.length, 10);
      expect(books[0].name, '示例书籍 01');
      expect(books[1].name, '示例书籍 02');
      expect(books[2].name, '示例书籍 03');
    });

    test('addBook 添加后可获取', () async {
      final book = Book(bookUrl: 'mock://new', name: '新书', author: '测试');
      await api.addBook(book);
      final books = await api.getBooks();
      expect(books.length, 11);
    });

    test('getBook 按 URL 获取', () async {
      final book = await api.getBook('mock://book/1');
      expect(book, isNotNull);
      expect(book!.name, '示例书籍 01');
    });

    test('getBook 不存在返回 null', () async {
      final book = await api.getBook('mock://nonexist');
      expect(book, isNull);
    });

    test('deleteBook 删除后数量减少', () async {
      await api.deleteBook('mock://book/1');
      final books = await api.getBooks();
      expect(books.length, 9);
    });

    test('topBook/unTopBook 修改 order', () async {
      await api.topBook('mock://book/1');
      var book = await api.getBook('mock://book/1');
      expect(book!.order, -1);

      await api.unTopBook('mock://book/1');
      book = await api.getBook('mock://book/1');
      expect(book!.order, 0);
    });

    test('setBookGroup 修改分组', () async {
      await api.setBookGroup('mock://book/1', 5);
      final book = await api.getBook('mock://book/1');
      expect(book!.group, 5);
    });

    // [批32] readConfig 单键写（契约 §2.2 updateReadConfigField）：
    // 只改目标键、其余已建模键保留；书不存在/键名为空/值 JSON 非法抛错。
    test('updateReadConfigField 只改目标键', () async {
      await api.updateBook(
        (await api.getBook('mock://book/1'))!.copyWith(
          readConfig: const ReadConfig(reverseToc: true, playMode: 2),
        ),
      );
      await api.updateReadConfigField(
        'mock://book/1',
        'reverseTocDisplay',
        'true',
      );
      final cfg = (await api.getBook('mock://book/1'))!.readConfig!;
      expect(cfg.reverseTocDisplay, isTrue);
      expect(cfg.reverseToc, isTrue, reason: '非目标键应保留');
      expect(cfg.playMode, 2, reason: '非目标键应保留');
    });

    test('updateReadConfigField 非法入参抛错', () async {
      expect(
        () =>
            api.updateReadConfigField('mock://nonexist', 'reverseToc', 'true'),
        throwsA(isA<StateError>()),
      );
      expect(
        () => api.updateReadConfigField('mock://book/1', '  ', 'true'),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => api.updateReadConfigField('mock://book/1', 'reverseToc', 'oops'),
        throwsA(isA<FormatException>()),
      );
    });

    // [cbz 批 C | 2026-10-03] mock importLocalBook 与 Rust 行为对齐：
    // .cbz → LOCAL|image(0x1040)；其余本地格式仅 LOCAL 无媒体位。
    test('importLocalBook cbz 返回 LOCAL|image(0x1040)，与 Rust 对齐', () async {
      final book = await api.importLocalBook('/books/本地漫画.cbz');
      expect(book.bookType, 0x1040, reason: 'cbz 应为 LOCAL|image 位域组合');
      expect(book.bookType & BookType.local, BookType.local);
      expect(book.bookType & BookType.image, BookType.image);
      expect(book.origin, BookType.localTag);
      expect(book.name, '本地漫画');
    });

    test('importLocalBook cbz 扩展名大小写不敏感', () async {
      final book = await api.importLocalBook(r'D:\Books\Comic.CBZ');
      expect(book.bookType, BookType.local | BookType.image);
      expect(book.bookType & BookType.image, BookType.image);
    });

    test('importLocalBook 非 cbz（txt/epub）保持 LOCAL 无媒体位', () async {
      final txt = await api.importLocalBook('/books/小说.txt');
      expect(txt.bookType, BookType.local);
      expect(txt.bookType & BookType.image, 0);

      final epub = await api.importLocalBook('/books/小说.epub');
      expect(epub.bookType, BookType.local);
      expect(epub.bookType & BookType.image, 0);
    });

    // [步骤 5 第二轮 C | 2026-12-27] 导入副本目录注入：mock 为 no-op（进程注入
    // 仅对真实 Rust 侧有意义），调用不应抛异常，也不得影响其他书架状态。
    test('setImportCopyDir no-op 不抛异常且无副作用', () async {
      await api.setImportCopyDir('/tmp/external_import');
      final books = await api.getBooks();
      expect(books.length, 10, reason: '注入目录不应改变书架状态');
    });
  });

  group('书源操作', () {
    test('getBookSources 返回 3 个预置书源', () async {
      final sources = await api.getBookSources();
      expect(sources.length, 3);
    });

    test('getEnabledBookSources 只返回启用的', () async {
      final sources = await api.getEnabledBookSources();
      expect(sources.length, 2);
    });

    test('enableBookSource/disableBookSource 切换状态', () async {
      await api.disableBookSource('https://www.kaixin7days.com');
      var enabled = await api.getEnabledBookSources();
      expect(enabled.length, 1);

      await api.enableBookSource('https://www.kaixin7days.com');
      enabled = await api.getEnabledBookSources();
      expect(enabled.length, 2);
    });

    test('importBookSources 返回导入数量', () async {
      final count = await api.importBookSources('[{},{}]');
      expect(count, 2);
    });

    test('exportBookSources 返回 JSON', () async {
      final json = await api.exportBookSources();
      expect(json, contains('笔趣阁'));
    });

    // [Task #63 冻结 / #64-65 实现，#68 评审 S1/C1 语义对齐]
    // 契约 §2.3 setSourceVariable（台账 §5.11-3）
    test('setSourceVariable 写入/清除书源变量', () async {
      await api.setSourceVariable('https://www.kaixin7days.com', 'key=value');
      var sources = await api.getBookSources();
      final src = sources.firstWhere(
        (s) => s.bookSourceUrl == 'https://www.kaixin7days.com',
      );
      expect(src.variable, 'key=value');

      // 空串=清除（对齐 Rust 单列 UPDATE 语义；C1 后 variable 为非空串）
      await api.setSourceVariable('https://www.kaixin7days.com', '');
      sources = await api.getBookSources();
      final cleared = sources.firstWhere(
        (s) => s.bookSourceUrl == 'https://www.kaixin7days.com',
      );
      expect(cleared.variable, '');
    });

    // 评审 S1：书源不存在时抛错，对齐 Rust Internal 语义
    test('setSourceVariable 书源不存在时抛错', () async {
      await expectLater(
        api.setSourceVariable('https://not-exist.example.com', 'x'),
        throwsException,
      );
    });

    // 契约 §2.3 clearCookie（2026-08-12 P1-2）
    test('clearCookie 空 url 抛错，合法 url 成功', () async {
      await expectLater(api.clearCookie('  '), throwsException);
      await api.clearCookie('https://www.example.com/path');
    });
  });

  group('cURL AnalyzeUrl', () {
    test('looksLikeCurl / roundtrip 最简路径', () async {
      expect(await api.looksLikeCurl('curl -L https://example.com'), isTrue);
      expect(await api.looksLikeCurl('https://example.com'), isFalse);
      final a = await api.curlToAnalyzeUrl('curl -L https://example.com/book');
      expect(a, 'https://example.com/book');
      final c = await api.analyzeUrlToCurl(a);
      expect(c, contains('curl'));
      expect(c, contains('https://example.com/book'));
    });
  });

  group('搜索操作', () {
    test('searchBooks 返回 5 条结果', () async {
      final results = await api.searchBooks('斗破');
      expect(results.length, 5);
      expect(results[0].book.name, contains('斗破'));
    });

    test('searchMulti 返回多源结果', () async {
      final results = await api.searchMulti('测试');
      expect(results.length, 3);
    });

    test('cancelSearch 不抛异常', () async {
      await api.cancelSearch();
    });

    test('searchSource 返回换源结果', () async {
      final results = await api.searchSource('斗破苍穹', '天蚕土豆');
      expect(results.length, 3);
    });

    test('switchSource 返回新书 URL', () async {
      final url = await api.switchSource('old', 'source', 'new_url');
      expect(url, 'new_url');
    });

    test('switchSourcePrefetch 直通 switchSource 并计数'
        '（2026-09-24 换源预拉缓存：命中/未命中语义由 Rust 侧承担，'
        'mock 仅记录调用供单测断言 call count）', () async {
      final before = api.prefetchApplyCallCount;
      final url = await api.switchSourcePrefetch('old', 'source', 'new_url');
      expect(url, 'new_url');
      expect(api.prefetchApplyCallCount, before + 1);
    });

    test('cancelSwitchSourceApply 计数且无副作用', () async {
      final before = api.cancelApplyCallCount;
      await api.cancelSwitchSourceApply();
      expect(api.cancelApplyCallCount, before + 1);
    });
  });

  group('RSS 源操作', () {
    test('getRssSources 返回 4 个预置源', () async {
      final sources = await api.getRssSources();
      expect(sources.length, 4);
    });

    test('getRssArticles 每源返回 5 篇文章', () async {
      final articles = await api.getRssArticles('https://www.yuque.com/legado');
      expect(articles.length, 5);
      expect(articles[0].title, isNotEmpty);
    });

    test('rssSortUrls 解析 && / 换行分类并回退空配置', () async {
      const url = 'https://mock.example.com/rss';
      await api.addRssSource(
        const RssSource(
          sourceUrl: url,
          sourceName: '分类源',
          sortUrl:
              '科技::https://mock.example.com/tech\n文学::https://mock.example.com/lit',
        ),
      );
      final parsed = jsonDecode(await api.rssSortUrls(url)) as List<dynamic>;
      expect(parsed.length, 2);
      expect(parsed[0]['name'], '科技');
      expect(parsed[0]['url'], 'https://mock.example.com/tech');
      expect(parsed[1]['name'], '文学');

      // 脚本配置在 Mock 无 JS 引擎 → 回退 [{"name":"","url":sourceUrl}]
      await api.updateRssSource(
        const RssSource(
          sourceUrl: url,
          sourceName: '脚本源',
          sortUrl: '@js:return 1',
        ),
      );
      final fallback = jsonDecode(await api.rssSortUrls(url)) as List<dynamic>;
      expect(fallback, [
        {'name': '', 'url': url},
      ]);
    });

    test('rssRefreshArticles / rssLoadMoreArticles 返回契约结构', () async {
      const url = 'https://mock.example.com/rss2';
      await api.addRssSource(
        const RssSource(sourceUrl: url, sourceName: '分页源'),
      );
      final refreshed =
          jsonDecode(await api.rssRefreshArticles(url, '默认', url)) as Map;
      expect((refreshed['articles'] as List).length, 5);
      // 批15d Mock 对齐：第 1 页给出 nextUrl/hasMore，便于 UI 走通加载更多
      expect(refreshed['nextUrl'], isNotNull);
      expect(refreshed['hasMore'], isTrue);
      expect((refreshed['articles'] as List).first['origin'], url);
      expect((refreshed['articles'] as List).first['sort'], '默认');
      expect((refreshed['articles'] as List).first['title'], contains('默认'));

      final more =
          jsonDecode(
                await api.rssLoadMoreArticles(
                  url,
                  '默认',
                  refreshed['nextUrl'] as String,
                  2,
                ),
              )
              as Map;
      expect((more['articles'] as List).length, 5);
      expect(more['hasMore'], isFalse);
      expect(more['nextUrl'], isNull);

      // 搜索关键词进入 Mock 标题（UI 联调可区分搜索态）
      final searched =
          jsonDecode(await api.rssRefreshArticles(url, '搜索', url, key: '红'))
              as Map;
      expect((searched['articles'] as List).first['title'], contains('搜索：红'));

      // 清缓存为 no-op（Mock 无缓存）
      await api.rssClearSortCache(url);
    });

    test('rssFetchContent 命中假文章返回正文、未命中返回空串', () async {
      const url = 'https://mock.example.com/rss3';
      await api.addRssSource(
        const RssSource(
          sourceUrl: url,
          sourceName: '正文源',
          ruleContent: '.content',
        ),
      );
      final articles = await api.getRssArticles(url);
      final first = articles.first;

      final content = await api.rssFetchContent(url, first.url);
      expect(content, first.content);
      expect(content, isNotEmpty);

      // 非假文章链接（历史记录/外链）→ 空串（Rust 侧同为空正文语义）
      final missing = await api.rssFetchContent(url, 'mock://rss/missing');
      expect(missing, isEmpty);
    });
  });

  group('阅读器操作', () {
    test('getChapters 返回 10 章', () async {
      final chapters = await api.getChapters('mock://book/1');
      expect(chapters.length, 10);
    });

    test('getChapterContent 返回正文', () async {
      final content = await api.getChapterContent('mock://book/1', 0);
      expect(content, contains('示例书籍 01'));
      expect(content.length, greaterThan(100));
    });

    test('updateReadingProgress 更新进度', () async {
      await api.updateReadingProgress(
        bookUrl: 'mock://book/1',
        chapterIndex: 3,
        chapterPos: 100,
      );
      final book = await api.getBook('mock://book/1');
      expect(book!.durChapterIndex, 3);
      expect(book.durChapterPos, 100);
    });

    test('refreshToc 返回章节列表', () async {
      final chapters = await api.refreshToc('mock://book/1', 'mock://source/1');
      expect(chapters.length, 10);
    });
  });

  group('配置操作', () {
    test('setConfig/getConfig 读写一致', () async {
      await api.setConfig('key1', 'value1');
      final v = await api.getConfig('key1');
      expect(v, 'value1');
    });

    test('deleteConfig 删除后返回 null', () async {
      await api.setConfig('key2', 'value2');
      await api.deleteConfig('key2');
      final v = await api.getConfig('key2');
      expect(v, isNull);
    });

    test('getAllConfigs 返回所有配置', () async {
      await api.setConfig('a', '1');
      await api.setConfig('b', '2');
      final all = await api.getAllConfigs();
      expect(all['a'], '1');
      expect(all['b'], '2');
    });

    test('setHttpLogRecording 落 config:recordHttpLog 并回显生效值', () async {
      // 批11 契约 §2.10：开关真源为 caches config:recordHttpLog
      expect(await api.setHttpLogRecording(true), isTrue);
      expect(await api.getConfig('recordHttpLog'), 'true');
      expect(await api.setHttpLogRecording(false), isFalse);
      expect(await api.getConfig('recordHttpLog'), 'false');
    });
  });

  group('书签操作', () {
    test('addBookmark/getBookmarks 读写一致', () async {
      final bm = Bookmark(
        bookName: '斗破苍穹',
        bookAuthor: '天蚕土豆',
        chapterIndex: 1,
        chapterPos: 50,
        chapterName: '第2章',
        bookText: '测试文本',
        content: '测试备注',
      );
      await api.addBookmark(bm);
      final list = await api.getBookmarks('斗破苍穹');
      expect(list.length, 1);
      expect(list[0].content, '测试备注');
    });

    // [Task #65] 契约 §2.7 getBookmarksByBook（台账 §5.14-2）
    test('getBookmarksByBook 按书名+作者双键过滤', () async {
      await api.addBookmark(
        Bookmark(
          bookName: '斗破苍穹',
          bookAuthor: '天蚕土豆',
          chapterIndex: 1,
          chapterPos: 50,
          chapterName: '第2章',
          bookText: '',
          content: '命中',
        ),
      );
      // 同名不同作者不得混入（对齐原版 bookmarkDao.getByBook）
      await api.addBookmark(
        Bookmark(
          bookName: '斗破苍穹',
          bookAuthor: '同名作者',
          chapterIndex: 0,
          chapterPos: 0,
          chapterName: '干扰项',
          bookText: '',
          content: '',
        ),
      );
      final hit = await api.getBookmarksByBook('斗破苍穹', '天蚕土豆');
      expect(hit.length, 1);
      expect(hit[0].content, '命中');
      final miss = await api.getBookmarksByBook('斗破苍穹', '不存在的作者');
      expect(miss, isEmpty);
    });

    test('deleteBookmark 删除后为空', () async {
      final bm = Bookmark(
        bookName: '测试',
        bookAuthor: '',
        chapterIndex: 0,
        chapterPos: 0,
        chapterName: '',
        bookText: '',
        content: '',
      );
      final added = await api.addBookmark(bm);
      await api.deleteBookmark(added.id);
      final list = await api.getAllBookmarks();
      expect(list, isEmpty);
    });
  });

  group('替换规则操作', () {
    test('addReplaceRule/getReplaceRules 读写一致', () async {
      final rule = ReplaceRule(name: '测试规则', pattern: 'a', replacement: 'b');
      await api.addReplaceRule(rule);
      final rules = await api.getReplaceRules();
      expect(rules.length, 1);
      expect(rules[0].name, '测试规则');
    });

    test('addReplaceRule 追加到末尾（order=max+1）', () async {
      final first = await api.addReplaceRule(
        const ReplaceRule(name: '第一条', pattern: 'a'),
      );
      final second = await api.addReplaceRule(
        const ReplaceRule(name: '第二条', pattern: 'b'),
      );
      expect(first.order, 0);
      expect(second.order, 1);
    });
  });

  // ===== [批12 | 2026-11-10] 替换规则排序（契约 §2.8 reorderReplaceRules）=====
  group('替换规则排序（批12）', () {
    Future<List<ReplaceRule>> seedThree() async {
      final a = await api.addReplaceRule(
        const ReplaceRule(name: 'A', pattern: 'a'),
      );
      final b = await api.addReplaceRule(
        const ReplaceRule(name: 'B', pattern: 'b'),
      );
      final c = await api.addReplaceRule(
        const ReplaceRule(name: 'C', pattern: 'c'),
      );
      return [a, b, c];
    }

    test('getReplaceRules 按 order 升序返回（不再按插入序）', () async {
      final seed = await seedThree();
      // 把 C 的 order 改成 0、A 改成 1、B 改成 2
      await api.updateReplaceRule(seed[2].copyWith(order: 0)); // C
      await api.updateReplaceRule(seed[0].copyWith(order: 1)); // A
      await api.updateReplaceRule(seed[1].copyWith(order: 2)); // B

      final rules = await api.getReplaceRules();
      expect(rules.map((r) => r.name).toList(), equals(['C', 'A', 'B']));
      expect(rules.map((r) => r.order).toList(), equals([0, 1, 2]));
    });

    test('updateReplaceRule 记录末次完整对象（scope 可断言）', () async {
      final added = await api.addReplaceRule(
        const ReplaceRule(name: 'scope_rule', pattern: 'a', scope: '旧范围'),
      );
      await api.updateReplaceRule(added.copyWith(scope: '新范围'));

      expect(api.lastUpdatedReplaceRule?.id, added.id);
      expect(api.lastUpdatedReplaceRule?.scope, '新范围');
      final stored = (await api.getReplaceRules()).firstWhere(
        (r) => r.id == added.id,
      );
      expect(stored.scope, '新范围');
    });

    test('reorderReplaceRules 记录 idsJson 与调用次数，并按顺序重编号', () async {
      final seed = await seedThree();
      final ids = seed.map((r) => r.id).toList().reversed.toList();

      final count = await api.reorderReplaceRules(ids);

      expect(count, 3);
      expect(api.reorderReplaceRulesCalls, 1);
      expect(
        api.lastReorderReplaceRulesIdsJson,
        equals(jsonEncode(ids)),
        reason: '应原样记录全量 id 顺序（JSON 数组）',
      );
      final rules = await api.getReplaceRules();
      expect(rules.map((r) => r.id).toList(), equals(ids));
      expect(rules.map((r) => r.order).toList(), equals([0, 1, 2]));
    });

    test('空列表返回 0 且不改动', () async {
      await seedThree();
      final before = await api.getReplaceRules();

      expect(await api.reorderReplaceRules(const []), 0);
      final after = await api.getReplaceRules();
      expect(
        after.map((r) => (r.id, r.order)).toList(),
        equals(before.map((r) => (r.id, r.order)).toList()),
      );
    });

    test('重复/未知/缺失 id 抛错且零写入', () async {
      final seed = await seedThree();
      final ids = seed.map((r) => r.id).toList();
      Future<List<(int, int)>> snapshot() async =>
          (await api.getReplaceRules()).map((r) => (r.id, r.order)).toList();
      final before = await snapshot();

      // 重复
      expect(
        () => api.reorderReplaceRules([ids[0], ids[0], ids[1]]),
        throwsA(isA<Exception>()),
      );
      // 未知
      expect(
        () => api.reorderReplaceRules([...ids, 999999]),
        throwsA(isA<Exception>()),
      );
      // 缺失
      expect(
        () => api.reorderReplaceRules([ids[0], ids[1]]),
        throwsA(isA<Exception>()),
      );
      expect(await snapshot(), equals(before), reason: '非法集必须零写入');
    });
  });

  group('书籍分组', () {
    test('getBookGroups 返回预置分组', () async {
      final groups = await api.getBookGroups();
      expect(groups.length, 2);
      expect(groups[0].groupName, '科幻');
      expect(groups[1].groupName, '收藏');
    });

    test('addBookGroup 添加后可获取', () async {
      await api.addBookGroup(BookGroup(groupName: '玄幻', order: 1));
      final groups = await api.getBookGroups();
      expect(groups.length, 3);
    });

    // [2.0.521 实机验收 3.6 回归] 与 Rust set_book_group_show 同语义：
    // 单列更新 show 并返回是否命中行，未命中不得假成功
    test('bookGroupSetShow 真正更新显示状态，未命中返回 false', () async {
      final groups = await api.getBookGroups();
      final target = groups.first;
      final hit = await api.bookGroupSetShow(target.groupId, !target.show);
      expect(hit, isTrue, reason: '命中既有分组应返回 true');
      final after = await api.getBookGroups();
      final updated =
          after.firstWhere((g) => g.groupId == target.groupId);
      expect(updated.show, !target.show, reason: 'show 状态应真正写入');
      final miss = await api.bookGroupSetShow(1 << 20, false);
      expect(miss, isFalse, reason: '不存在的分组应返回 false');
    });
  });

  group('搜索历史', () {
    test('addSearchKeyword/getSearchHistory 读写一致', () async {
      await api.addSearchKeyword('斗破', '斗破苍穹');
      final history = await api.getSearchHistory();
      expect(history.length, 1);
      expect(history[0].word, '斗破');
    });

    test('clearSearchHistory 清空', () async {
      await api.addSearchKeyword('test', '');
      await api.clearSearchHistory();
      final history = await api.getSearchHistory();
      expect(history, isEmpty);
    });
  });

  group('缓存管理', () {
    test('getCacheSize 返回正数', () async {
      final size = await api.getCacheSize();
      expect(size, greaterThan(0));
    });

    test('clearCache 不抛异常', () async {
      await api.clearCache();
    });
  });

  group('HTTP TTS', () {
    test('addHttpTts/getHttpTts 读写一致', () async {
      await api.addHttpTts(
        HttpTts(name: '测试引擎', url: 'http://tts.example.com'),
      );
      final list = await api.getHttpTts();
      // 预置 2 个真实 TTS 引擎 + 新增 1 个
      expect(list.length, 3);
      expect(list.last.name, '测试引擎');
    });

    test('预置 TTS 引擎来自 Android 真实样本', () async {
      final list = await api.getHttpTts();
      expect(list.length, 2);
      expect(list[0].name, '1.百度');
      expect(list[0].contentType, 'audio/wav');
      expect(list[1].name, '2.阿里云语音');
      expect(list[1].contentType, 'audio/mpeg');
    });
  });

  group('下载管理器', () {
    test('downloadAddTask 返回任务 ID', () async {
      final id = await api.downloadAddTask(
        bookUrl: 'mock://book/1',
        chapterUrl: 'mock://ch/1',
        chapterTitle: '第1章',
        chapterIndex: 0,
      );
      expect(id, isNotEmpty);
    });

    test('downloadGetStats 返回 JSON', () async {
      final stats = await api.downloadGetStats();
      expect(stats, contains('total'));
    });
  });

  group('WebDAV 云同步', () {
    test('webdavListDir 返回 JSON', () async {
      final result = await api.webdavListDir('{}', '/');
      expect(result, isNotEmpty);
    });

    test('webdavFullSync 返回成功', () async {
      final result = await api.webdavFullSync('{}', '/books', '/sources');
      expect(result, contains('synced'));
    });
  });

  group('自动任务', () {
    test('autoTaskBuildBookUpdateTask 返回任务', () async {
      final task = await api.autoTaskBuildBookUpdateTask(
        bookUrl: 'mock://book/1',
        bookName: '斗破苍穹',
        bookAuthor: '天蚕土豆',
        name: '更新任务',
      );
      expect(task['name'], '更新任务');
      expect(task['cron'], isNotEmpty);
    });

    test('autoTaskNormalizeScript 去除前缀', () async {
      final result = await api.autoTaskNormalizeScript(script: '@js:alert(1)');
      expect(result, 'alert(1)');
    });

    test('autoTaskNextDueAt 返回未来时间', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final next = await api.autoTaskNextDueAt(
        cron: '0 0 8 * * *',
        fromMs: now,
      );
      expect(next, greaterThan(now));
    });
  });

  group('压缩包导入', () {
    test('archiveIsArchive 正确判断', () async {
      expect(await api.archiveIsArchive(filePath: 'test.zip'), true);
      expect(await api.archiveIsArchive(filePath: 'test.rar'), true);
      expect(await api.archiveIsArchive(filePath: 'test.txt'), false);
    });

    test('archiveListZipFiles 返回文件列表', () async {
      final files = await api.archiveListZipFiles(zipPath: 'test.zip');
      expect(files, isNotEmpty);
    });

    test('archiveDetectEncoding 返回编码信息', () async {
      final result = await api.archiveDetectEncoding(filePath: 'test.txt');
      expect(result['encoding'], 'UTF-8');
    });
  });

  group('发现页操作', () {
    test('exploreParseUrl 解析分类', () async {
      final categories = await api.exploreParseUrl(
        '玄幻::http://a.com\n都市::http://b.com',
      );
      expect(categories.length, 2);
      expect(categories[0].title, '玄幻');
    });

    test('exploreFetchBooks 返回书籍列表', () async {
      final books = await api.exploreFetchBooks('{}', 'http://a.com', 1);
      expect(books.length, 10);
    });
  });

  group('书籍导出', () {
    test('bookExport 返回成功', () async {
      final result = await api.bookExport(
        bookUrl: 'mock://book/1',
        format: 'txt',
        includeToc: true,
      );
      expect(result['success'], true);
      expect(result['file_name'], contains('示例书籍 01'));
    });

    test('bookExportInfo 返回预览信息', () async {
      final result = await api.bookExportInfo(
        bookUrl: 'mock://book/1',
        format: 'txt',
      );
      expect(result['success'], true);
      expect(result['chapter_count'], '10');
    });
  });

  group('音频播放模式', () {
    test('audioWithPlayMode 写入配置', () async {
      final result = await api.audioWithPlayMode(playMode: 2);
      expect(result, contains('"playMode":2'));
    });

    test('audioResolvePlayBook 解析书籍', () async {
      final result = await api.audioResolvePlayBook(
        requestedBookUrl: 'mock://book/1',
      );
      expect(result, isNotNull);
      expect(result!['name'], '示例书籍 01');
    });
  });

  group('服务器管理', () {
    test('startServer/getServerStatus 状态一致', () async {
      await api.startServer(port: 8080);
      final status = await api.getServerStatus();
      expect(status, contains('running'));
      expect(status, contains('8080'));
    });

    test('stopServer 停止后状态为 stopped', () async {
      await api.startServer();
      await api.stopServer();
      final status = await api.getServerStatus();
      expect(status, 'stopped');
    });
  });

  group('应用日志', () {
    // [审计修复 §1.2] appLog* 五方法可调用性验证 — QoderCN
    test('appLogPush/appLogList 读写一致且最新在前', () async {
      await api.appLogPush(level: 'message', message: '第一条');
      await api.appLogPush(level: 'message', message: '第二条');
      final json = await api.appLogList(level: 'message');
      expect(json, contains('第二条'));
      expect(json.indexOf('第二条'), lessThan(json.indexOf('第一条')));
    });

    test('空消息短路不入列', () async {
      await api.appLogPush(level: 'message', message: '');
      final json = await api.appLogList(level: 'message');
      expect(json, '[]');
    });

    test('appLogClear 只清指定级别', () async {
      await api.appLogPush(level: 'message', message: 'a');
      await api.appLogPush(level: 'http', message: 'b');
      await api.appLogClear(level: 'message');
      expect(await api.appLogList(level: 'message'), '[]');
      expect(await api.appLogList(level: 'http'), contains('b'));
    });

    test('appLogClearAll 清空全部', () async {
      await api.appLogPush(level: 'message', message: 'a');
      await api.appLogPush(level: 'crash', message: 'b');
      await api.appLogClearAll();
      expect(await api.appLogList(level: 'message'), '[]');
      expect(await api.appLogList(level: 'crash'), '[]');
    });

    test('appLogExport 时间升序导出', () async {
      await api.appLogPush(level: 'message', message: '第一条');
      await api.appLogPush(level: 'http', message: '第二条');
      final text = await api.appLogExport();
      expect(text, contains('[message] 第一条'));
      expect(text.indexOf('第一条'), lessThan(text.indexOf('第二条')));
    });
  });

  group('段评（ruleReview）', () {
    test('reviewGetSummary 返回 counts/keys', () async {
      final result = await api.reviewGetSummary('{}', '{}');
      final map = jsonDecode(result) as Map<String, dynamic>;
      expect(map['counts'], isA<Map>());
      expect(map['keys'], isA<Map>());
      expect((map['counts'] as Map)['1'], 3);
    });

    test('reviewGetDetail 返回 items/hasReplyUrl', () async {
      final result = await api.reviewGetDetail('{}', '{}', 1);
      final map = jsonDecode(result) as Map<String, dynamic>;
      expect(map['items'], isA<List>());
      expect(map['hasReplyUrl'], isTrue);
      expect((map['items'] as List).length, greaterThan(0));
    });

    test('reviewGetReplies 返回 items', () async {
      final result = await api.reviewGetReplies('{}', '{}', 1);
      final map = jsonDecode(result) as Map<String, dynamic>;
      expect(map['items'], isA<List>());
    });
  });

  group('字典规则操作（契约 §2.45）', () {
    test('list 空表 seed 原版默认 5 源（sortNumber 升序）', () async {
      final list = await api.dictRuleList();
      expect(list.length, 5);
      expect(list.map((r) => r['name']).toList(), [
        '海词中文',
        '海词英文',
        '有道',
        '哔哩',
        '百度汉语',
      ]);
    });

    test('add → update → setEnabled → reorder → delete 全链路往返', () async {
      // add（enabled=true, sortNumber=0）
      final idA = await api.dictRuleAdd(
        name: '测试源A',
        urlRule: 'http://a.com/{{key}}',
        showRule: 'json.data',
      );
      final idB = await api.dictRuleAdd(
        name: '测试源B',
        urlRule: 'http://b.com/{{key}}',
        showRule: '',
      );
      expect(idA, greaterThan(5));
      expect(idB, idA + 1);

      var list = await api.dictRuleList();
      expect(list.length, 7);

      // name 重复 → 错误（对标原版 name 主键）
      expect(
        () => api.dictRuleAdd(name: '海词中文', urlRule: '', showRule: ''),
        throwsA(isA<Exception>()),
      );

      // update（改 name/urlRule/showRule；不存在返回 false）
      expect(
        await api.dictRuleUpdate(
          id: idA,
          name: '测试源A2',
          urlRule: 'http://a2.com',
          showRule: 'x://y',
        ),
        isTrue,
      );
      expect(
        await api.dictRuleUpdate(
          id: 99999,
          name: 'X',
          urlRule: '',
          showRule: '',
        ),
        isFalse,
      );
      list = await api.dictRuleList();
      final updated = list.firstWhere((r) => r['id'] == idA);
      expect(updated['name'], '测试源A2');
      expect(updated['urlRule'], 'http://a2.com');

      // setEnabled（禁用；不存在返回 false）
      expect(await api.dictRuleSetEnabled(id: idA, enabled: false), isTrue);
      expect(await api.dictRuleSetEnabled(id: 99999, enabled: true), isFalse);
      list = await api.dictRuleList();
      expect(list.firstWhere((r) => r['id'] == idA)['enabled'], isFalse);

      // reorder（全量重编号：[idB, idA, 默认 5 源 id] → 新顺序与 sortNumber 生效）
      final allIds = (await api.dictRuleList())
          .map((r) => r['id'] as int)
          .toList();
      final defaultIds = allIds.where((i) => i <= 5).toList(); // 默认 5 源
      final newOrder = [idB, idA, ...defaultIds];
      expect(await api.dictRuleReorder(jsonEncode(newOrder)), 7);
      list = await api.dictRuleList();
      expect(list.map((r) => r['id']).toList(), newOrder);
      expect(list.first['sortNumber'], 0);
      expect(list.last['sortNumber'], 6);

      // reorder 非法 JSON → 明确错误
      expect(
        () => api.dictRuleReorder('not a json array'),
        throwsA(isA<Exception>()),
      );
      expect(() => api.dictRuleReorder('{"a":1}'), throwsA(isA<Exception>()));

      // delete（不存在返回 false）
      expect(await api.dictRuleDelete(idA), isTrue);
      expect(await api.dictRuleDelete(99999), isFalse);
      list = await api.dictRuleList();
      expect(list.length, 6);
      expect(list.where((r) => r['id'] == idA), isEmpty);
    });

    test('import REPLACE by name：异名插入 / 同名覆盖保留 id / 单对象', () async {
      final json1 =
          '[{"name":"导入A","urlRule":"http://a","showRule":"sa"},'
          '{"name":"导入B","urlRule":"http://b","showRule":"sb"}]';
      expect(await api.dictRuleImport(jsonOrUrl: json1, kind: 'text'), 2);
      final list = await api.dictRuleList();
      final idA = list.firstWhere((r) => r['name'] == '导入A')['id'] as int;

      // 二次导入：A/B 同名覆盖（A 的 urlRule 变化、id 保留），C 新名插入
      final json2 =
          '[{"name":"导入A","urlRule":"http://a2","showRule":"sa2"},'
          '{"name":"导入B","urlRule":"http://b2","showRule":"sb2"},'
          '{"name":"导入C","urlRule":"http://c","showRule":"sc"}]';
      expect(await api.dictRuleImport(jsonOrUrl: json2, kind: 'text'), 3);
      var after = await api.dictRuleList();
      final a = after.firstWhere((r) => r['name'] == '导入A');
      expect(a['id'], idA, reason: 'REPLACE by name 应保留原 id');
      expect(a['urlRule'], 'http://a2');
      expect(after.length, 8); // 默认 5 + A + B + C

      // 单对象导入（GSON 缺省 enabled=true / sortNumber=0）
      expect(
        await api.dictRuleImport(
          jsonOrUrl: '{"name":"导入D","urlRule":"http://d","showRule":"sd"}',
          kind: 'text',
        ),
        1,
      );
      after = await api.dictRuleList();
      final d = after.firstWhere((r) => r['name'] == '导入D');
      expect(d['enabled'], isTrue);
      expect(d['sortNumber'], 0);
      expect(after.length, 9);

      // 非法 JSON / 空内容 / URL 导入 → 明确错误（mock 无网络）
      expect(
        () => api.dictRuleImport(jsonOrUrl: 'not json', kind: 'text'),
        throwsA(isA<Exception>()),
      );
      expect(
        () => api.dictRuleImport(jsonOrUrl: '', kind: 'text'),
        throwsA(isA<Exception>()),
      );
      expect(
        () => api.dictRuleImport(
          jsonOrUrl: 'https://x.com/rules.json',
          kind: 'url',
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('替换规则预览（契约 §2.8 previewReplaceRule，[替换规则预览 | 2026-09-13]）', () {
    test('previewReplaceRule 确定性返回 [mock预览] + 输入并累计调用计数', () async {
      const ruleJson =
          '{"name":"去广告","pattern":"广告","replacement":"【广告】","isRegex":false}';
      final out = await api.previewReplaceRule(ruleJson, 'AAAA广告');
      expect(out, '[mock预览] AAAA广告');
      expect(api.previewReplaceRuleCalls, 1);

      // 空输入同样确定性返回（前缀 + 空串）
      expect(await api.previewReplaceRule(ruleJson, ''), '[mock预览] ');
      expect(api.previewReplaceRuleCalls, 2);
    });
  });

  // ===== [批35] 批量删除 / 书籍级阅读记录开关 =====
  group('批35：批量删除原文件 / 书籍级阅读记录开关', () {
    test('deleteBooks 批量移除书籍记录并返回实际删除/缺失计数', () async {
      final result = await api.deleteBooks([
        'mock://book/1',
        'mock://book/2',
        'mock://missing',
      ], deleteOriginal: true);
      expect(result.deleted, 2, reason: '在架两本计入实际删除数');
      expect(result.missing, 1, reason: '不在架的 URL 计入 missing');
      expect(result.warnings, isEmpty, reason: 'Mock 不接触磁盘，无文件失败提示');
      final books = await api.getBooks();
      expect(books.length, 8);
      expect(books.any((b) => b.bookUrl == 'mock://book/1'), isFalse);
      expect(books.any((b) => b.bookUrl == 'mock://book/2'), isFalse);
    });

    test('setReadRecordDisabled 单书切换；书籍不存在抛错', () async {
      final updated = await api.setReadRecordDisabled('mock://book/1', true);
      expect(updated.disableReadRecord, isTrue);
      expect((await api.getBook('mock://book/1'))!.disableReadRecord, isTrue);

      final restored = await api.setReadRecordDisabled('mock://book/1', false);
      expect(restored.disableReadRecord, isFalse);

      await expectLater(
        api.setReadRecordDisabled('mock://missing', true),
        throwsA(isA<StateError>()),
      );
    });

    test('putReadRecord 关闭记录后跳过写入，重新开启恢复', () async {
      const bookUrl = 'mock://book/3';
      final name = (await api.getBook(bookUrl))!.name;
      await api.setReadRecordDisabled(bookUrl, true);

      final skipped = await api.putReadRecord(
        ReadRecord(bookName: name, readTime: 9000, lastRead: 1),
        bookUrl: bookUrl,
      );
      expect(skipped, isFalse, reason: '书级开关为真时返回 false（未写入）');
      expect(
        (await api.getReadRecords()).any((r) => r.bookName == name),
        isFalse,
        reason: '书级开关为真时不得写入阅读记录',
      );

      await api.setReadRecordDisabled(bookUrl, false);
      final written = await api.putReadRecord(
        ReadRecord(bookName: name, readTime: 9000, lastRead: 1),
        bookUrl: bookUrl,
      );
      expect(written, isTrue, reason: '重新开启后应真正写入');
      expect(
        (await api.getReadRecords()).any((r) => r.bookName == name),
        isTrue,
        reason: '重新开启后恢复写入',
      );

      await api.deleteReadRecord(name);
    });
  });

  // ===== [批5] Mock 语义收敛（6 类高风险分叉对齐） =====
  group('批5：Mock 语义收敛', () {
    test('importBooks 真实写入书架并按 bookUrl upsert（保留进度列）', () async {
      final count = await api.importBooks(
        jsonEncode([
          {
            'bookUrl': 'mock://import/1',
            'name': '导入书1',
            'author': '作者',
            'origin': 'https://www.biquge.com.cn',
            'originName': '笔趣阁',
            'totalChapterNum': 3,
            'durChapterIndex': 2,
            'durChapterPos': 50,
            'readConfig': '{"reverseToc":true}',
          },
          {
            'bookUrl': 'mock://import/2',
            'name': '导入书2',
            'author': '作者2',
          },
        ]),
      );
      expect(count, 2);
      final imported = (await api.getBook('mock://import/1'))!;
      expect(imported.name, '导入书1');
      expect(imported.readConfig?.reverseToc, isTrue, reason: 'readConfig 双形态归一');
      expect((await api.getBooks()).length, 12);

      // 重复导入同 bookUrl：更新字段但保留阅读进度（Rust update 排除进度列）
      final again = await api.importBooks(
        jsonEncode([
          {
            'bookUrl': 'mock://import/1',
            'name': '导入书1-改',
            'author': '作者',
            'durChapterIndex': 0,
            'durChapterPos': 0,
          },
        ]),
      );
      expect(again, 1);
      final updated = (await api.getBook('mock://import/1'))!;
      expect(updated.name, '导入书1-改');
      expect(updated.durChapterIndex, 2);
      expect(updated.durChapterPos, 50);

      // 非法条目（非对象）抛错，对齐 Rust 解析失败
      await expectLater(
        api.importBooks('[1]'),
        throwsA(isA<FormatException>()),
      );
    });

    test('updateBook 保护列合并：陈旧快照不覆盖源/目录/派生/进度', () async {
      const url = 'mock://protected';
      await api.addBook(
        const Book(
          bookUrl: url,
          name: '原书',
          author: '作者',
          origin: 'https://source-a.example',
          originName: '源A',
          originBookUrl: 'https://source-a.example/detail',
          tocUrl: 'https://toc.example/list',
          totalChapterNum: 100,
          latestChapterTitle: '第100章',
          latestChapterTime: 12345,
          durChapterIndex: 5,
          durChapterPos: 88,
          durChapterTitle: '第5章',
          durChapterTime: 999,
          disableReadRecord: true,
        ),
      );
      await api.updateBook(
        const Book(
          bookUrl: url,
          name: '改名后',
          author: '作者',
          origin: 'https://source-b.example',
          originName: '源B',
          originBookUrl: 'https://other.example',
          tocUrl: 'https://new-toc.example',
          totalChapterNum: 0,
          latestChapterTime: 0,
          durChapterIndex: 0,
          durChapterPos: 0,
          durChapterTime: 0,
          disableReadRecord: false,
        ),
      );
      final stored = (await api.getBook(url))!;
      expect(stored.name, '改名后', reason: '非保护列按入参更新');
      expect(stored.origin, 'https://source-a.example');
      expect(stored.originName, '源A');
      expect(stored.originBookUrl, 'https://source-a.example/detail');
      expect(stored.tocUrl, 'https://toc.example/list');
      expect(stored.totalChapterNum, 100);
      expect(stored.latestChapterTitle, '第100章');
      expect(stored.latestChapterTime, 12345);
      expect(stored.durChapterIndex, 5);
      expect(stored.durChapterPos, 88);
      expect(stored.durChapterTitle, '第5章');
      expect(stored.durChapterTime, 999);
      expect(stored.disableReadRecord, isTrue, reason: 'Dart 缺键近似保留库内值');

      // 本地 TXT 的 tocUrl 库内值（含空串）优先，整书更新不写该列
      await api.addBook(
        const Book(
          bookUrl: 'books/protected.txt',
          name: '本地TXT',
          author: '作者',
          origin: BookType.localTag,
          originName: 'protected.txt',
        ),
      );
      await api.updateBook(
        const Book(
          bookUrl: 'books/protected.txt',
          name: '本地TXT',
          author: '作者',
          origin: BookType.localTag,
          originName: 'protected.txt',
          tocUrl: '^第.+章\$',
        ),
      );
      expect((await api.getBook('books/protected.txt'))!.tocUrl, isEmpty);

      // 库中不存在时按 Rust update upsert 语义插入
      await api.updateBook(
        const Book(bookUrl: 'mock://new-update', name: '新书', author: 'a'),
      );
      expect((await api.getBook('mock://new-update'))!.name, '新书');
    });

    test('backup/restore/backupInspect/backupList 校验存在性与基本格式', () async {
      final dir = Directory.systemTemp.createTempSync('legado_mock_backup_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final path = await api.backup(dir.path);
      expect(File(path).existsSync(), isTrue);
      expect(
        path.split(Platform.pathSeparator).last,
        startsWith('legado_backup_'),
      );

      final inspect = await api.backupInspect(path);
      expect(inspect.format, BackupFormat.json);
      expect(inspect.passwordRequired, isFalse);

      final list = await api.backupList(dir.path);
      expect(list, hasLength(1));
      expect(list.single, contains(path));

      // 删除后经 restore 回放 books 段
      await api.deleteBook('mock://book/1');
      final summary = await api.restore(path);
      expect(summary.skippedServerConfigs, 0);
      expect(await api.getBook('mock://book/1'), isNotNull);

      // 缺失文件按 RustApi 同口径抛错
      final missing = '${dir.path}${Platform.pathSeparator}missing.json';
      await expectLater(api.restore(missing), throwsA(isA<Exception>()));
      await expectLater(api.backupInspect(missing), throwsA(isA<Exception>()));

      // 基本格式非法抛 FormatException
      final bad = File('${dir.path}${Platform.pathSeparator}bad.json')
        ..writeAsStringSync('not json');
      await expectLater(api.restore(bad.path), throwsA(isA<FormatException>()));
      await expectLater(
        api.backupInspect(bad.path),
        throwsA(isA<FormatException>()),
      );

      // JSON 顶层 encryption 标记 → passwordRequired + 受保护字段清单
      final encrypted = File('${dir.path}${Platform.pathSeparator}enc.json')
        ..writeAsStringSync(
          jsonEncode({
            'encryption': 'aes-ecb-md5',
            'servers': [
              {'id': 1, 'config': 'ENC:abc'},
            ],
          }),
        );
      final encInfo = await api.backupInspect(encrypted.path);
      expect(encInfo.passwordRequired, isTrue);
      expect(encInfo.encryption, 'aes-ecb-md5');
      expect(encInfo.passwordProtectedFiles, contains('servers.json'));
      final encSummary = await api.restore(encrypted.path);
      expect(encSummary.skippedServerConfigs, 1);

      // zip 容器：探测按格式返回；恢复明确不支持
      final zip = File('${dir.path}${Platform.pathSeparator}a.zip')
        ..writeAsBytesSync([0x50, 0x4B, 0x03, 0x04]);
      final zipInfo = await api.backupInspect(zip.path);
      expect(zipInfo.format, BackupFormat.zip);
      await expectLater(
        api.restore(zip.path),
        throwsA(isA<UnsupportedError>()),
      );

      // 目录不存在 backupList 返回空列表（不抛错）
      expect(
        await api.backupList('${dir.path}${Platform.pathSeparator}none'),
        isEmpty,
      );
    });

    test('getChapterContent* 缺章抛错、raw 与净化按替换规则区分', () async {
      await expectLater(
        api.getChapterContent('mock://book/1', 99),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        api.getChapterContentRaw('mock://book/1', 99),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        api.getChapterContentFull('mock://book/1', 99),
        throwsA(isA<StateError>()),
      );

      final raw = await api.getChapterContentRaw('mock://book/1', 0);
      expect(raw, contains('示例书籍 01'));
      await api.addReplaceRule(
        const ReplaceRule(
          name: '替换书名',
          pattern: '示例书籍',
          replacement: '测试书',
          isRegex: false,
        ),
      );
      final cleaned = await api.getChapterContent('mock://book/1', 0);
      expect(cleaned, contains('测试书'));
      expect(cleaned, isNot(contains('示例书籍')));
      expect(
        await api.getChapterContentRaw('mock://book/1', 0),
        contains('示例书籍'),
        reason: 'raw 不应用替换规则',
      );
      expect(
        await api.getChapterContentFull('mock://book/1', 0),
        contains('测试书'),
      );

      // saveChapterContent：空内容 false、缺章抛错、写入后可读回
      expect(
        await api.saveChapterContent(
          bookUrl: 'mock://book/1',
          chapterIndex: 0,
          title: 'x',
          content: '   ',
        ),
        isFalse,
      );
      await expectLater(
        api.saveChapterContent(
          bookUrl: 'mock://book/1',
          chapterIndex: 99,
          title: 'x',
          content: 'abc',
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        await api.saveChapterContent(
          bookUrl: 'mock://book/1',
          chapterIndex: 0,
          title: '',
          content: '自定义正文',
        ),
        isTrue,
      );
      expect(await api.getChapterContentRaw('mock://book/1', 0), '自定义正文');
    });

    test('getChapters 本地书首次触发懒解析并缓存', () async {
      await api.addBook(
        const Book(
          bookUrl: 'books/lazy.txt',
          name: '懒解析书',
          author: '作者',
          origin: BookType.localTag,
          originName: 'lazy.txt',
          totalChapterNum: 3,
        ),
      );
      final meta = await api.getChaptersWithMeta('books/lazy.txt');
      expect(meta.chapters, hasLength(3));
      expect(meta.usedCustomRule, isFalse);
      expect(await api.getChapters('books/lazy.txt'), hasLength(3));
      expect(
        await api.getChapterContent('books/lazy.txt', 0),
        contains('懒解析书'),
      );

      // 再次读取为缓存命中（usedCustomRule 恒 false）
      final cached = await api.getChaptersWithMeta('books/lazy.txt');
      expect(cached.chapters, hasLength(3));
      expect(cached.usedCustomRule, isFalse);

      // 首次解析命中显式目录规则时 usedCustomRule=true
      await api.addBook(
        const Book(
          bookUrl: 'books/ruled.txt',
          name: '规则书',
          author: '作者',
          origin: BookType.localTag,
          originName: 'ruled.txt',
          tocUrl: r'^第.+章$',
          totalChapterNum: 2,
        ),
      );
      final ruled = await api.getChaptersWithMeta('books/ruled.txt');
      expect(ruled.usedCustomRule, isTrue);
      expect(ruled.chapters, isNotEmpty);
      expect(
        (await api.getChaptersWithMeta('books/ruled.txt')).usedCustomRule,
        isFalse,
        reason: '缓存命中恒 false',
      );

      // 未知在线书无目录缓存返回空（不抛错）
      expect(await api.getChapters('mock://unknown/online'), isEmpty);
    });

    test('getChapters 读取真实 TXT 文件并按显式规则解析目录/正文', () async {
      final dir = Directory.systemTemp.createTempSync('legado_mock_txt_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final file = File('${dir.path}${Platform.pathSeparator}sample.txt');
      file.writeAsStringSync(
        '第一章 开端\n正文甲。\n第二章 发展\n正文乙。\n',
        flush: true,
      );
      await api.addBook(
        Book(
          bookUrl: file.path,
          name: '真实TXT',
          author: '作者',
          origin: BookType.localTag,
          originName: 'sample.txt',
        ),
      );
      final meta = await api.getChaptersWithMeta(file.path);
      expect(meta.chapters, hasLength(2));
      expect(meta.usedCustomRule, isFalse, reason: '未配置显式规则走默认规则');
      expect(meta.chapters[0].title, contains('第一章'));
      expect(await api.getChapterContent(file.path, 0), contains('正文甲'));
    });

    test('searchBooks 尊重启用书源与 sourceUrls 过滤', () async {
      final all = await api.searchBooks('斗破');
      expect(all, hasLength(5));
      expect(
        all.every((r) => r.book.origin != 'https://www.qidian.com'),
        isTrue,
        reason: '禁用书源不参与搜索',
      );

      final onlyBiquge = await api.searchBooks(
        '斗破',
        sourceUrls: ['https://www.biquge.com.cn'],
      );
      expect(onlyBiquge, hasLength(5));
      expect(
        onlyBiquge.every((r) => r.book.origin == 'https://www.biquge.com.cn'),
        isTrue,
      );
      expect(
        await api.searchBooks(
          '斗破',
          sourceUrls: ['https://www.qidian.com'],
        ),
        isEmpty,
        reason: '禁用源被过滤为空',
      );
      expect(
        await api.searchBooks('斗破', sourceUrls: ['https://unknown.example']),
        isEmpty,
      );
    });

    test('searchMultiStream 按页计算 has_more 且尊重 sourceUrls', () async {
      final page1 = await api
          .searchMultiStream(
            '斗破',
            sourceUrls: ['https://www.biquge.com.cn'],
            page: 1,
          )
          .toList();
      expect(page1, hasLength(1));
      expect(page1.single['source_url'], 'https://www.biquge.com.cn');
      expect((page1.single['books'] as List), isNotEmpty);
      expect(page1.single['has_more'], isTrue);

      final page3 = await api
          .searchMultiStream(
            '斗破',
            sourceUrls: ['https://www.biquge.com.cn'],
            page: 3,
          )
          .toList();
      expect(page3, hasLength(1));
      expect((page3.single['books'] as List), isEmpty);
      expect(page3.single['has_more'], isFalse, reason: '末页空结果不再恒 true');

      final filteredOut = await api
          .searchMultiStream(
            '斗破',
            sourceUrls: ['https://www.qidian.com'],
          )
          .toList();
      expect(filteredOut, isEmpty, reason: '禁用源过滤后无批次');
    });
  });
}
