// [fix 20261227] 刷新书籍信息时书名/作者的 canReName 门控单测
//
// 问题：用户在详情页手动修改书名/作者保存后，详情页后台刷新（U7）会用
// 书源返回的书名/作者无条件覆盖本地值并写回 DB，重启后显示旧书名。
// 修复：BookOpenUtils.mergeWebInfo refresh=true 分支对 name/author 增加
// 与原版 BookInfo.kt L65-79 一致的门控——书源规则 ruleBookInfo.canReName
// 已配置（只查非空白、不求值）才允许覆盖；未配置时本地已有值保留、
// 本地为空才补全。source 为 null（书源未找到）按未配置保守处理。
// 其余字段（封面/简介/字数/最新章/分类/tocUrl）维持「非空即覆盖」。
//
// 覆盖路径说明：打开详情页后台刷新、菜单手动刷新、下拉刷新、桥接刷新
// 均经 _reload() → _loadData() 落入同一 U7 分支（refresh: true + source），
// 故本文件的门控用例对全部刷新途径生效。
//
// 编写：全栈工程师子代理 ｜ 2026-12-27

import 'dart:convert';

import 'package:flutter_legado/src/models/models.dart';
import 'package:flutter_legado/src/utils/book_open_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Book buildBook({
    String bookUrl = 'https://example.com/book/1',
    String name = '用户改的书名',
    String author = '用户改的作者',
    String? coverUrl = 'https://example.com/old-cover.png',
    String? intro = '用户改的简介',
    String? wordCount = '100万字',
    String? latestChapterTitle = '旧最新章节',
    String? kind = '旧分类',
    String tocUrl = 'https://example.com/book/1/toc',
  }) {
    return Book(
      bookUrl: bookUrl,
      name: name,
      author: author,
      tocUrl: tocUrl,
      coverUrl: coverUrl,
      intro: intro,
      wordCount: wordCount,
      latestChapterTitle: latestChapterTitle,
      kind: kind,
    );
  }

  /// WebBookInfo 的 FFI 返回为 snake_case
  String webInfoJson({
    String name = '书源解析的书名',
    String? author = '书源解析的作者',
    String? coverUrl = 'https://example.com/new-cover.png',
    String? intro = '书源解析的简介',
    String? wordCount = '200万字',
    String? lastChapter = '新书源最新章节',
    String? kind = '新书源分类',
    String? tocUrl = 'https://example.com/book/1/new-toc',
  }) {
    return jsonEncode({
      'name': name,
      'author': author,
      'cover_url': coverUrl,
      'intro': intro,
      'word_count': wordCount,
      'last_chapter': lastChapter,
      'toc_url': tocUrl,
      'kind': kind,
    });
  }

  BookSource buildSource({String? canReName}) {
    return BookSource(
      bookSourceUrl: 'https://example.com',
      bookSourceName: '测试书源',
      ruleBookInfo: BookInfoRule(canReName: canReName),
    );
  }

  final sourceNoRule = buildSource(); // 未配置 canReName（默认 null）
  final sourceRuleSet = buildSource(canReName: '@js:规则内容不求值');
  final sourceRuleBlank = buildSource(canReName: '   \t\n'); // 空白 = 未配置

  group('mergeWebInfo refresh=true 书名/作者门控（对齐原版 BookInfo.kt）', () {
    test('书源规则未配置「允许改名」→ 刷新后本地书名和作者保持不变', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceNoRule,
      );
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
    });

    test('书源未找到（source=null）→ 按未配置处理，本地书名和作者保留', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
      );
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
    });

    test('规则配置为纯空白 → 视同未配置（isNullOrBlank 语义），本地值保留', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceRuleBlank,
      );
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
    });

    test('书源规则配置了「允许改名」→ 刷新后使用书源返回的书名和作者', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceRuleSet,
      );
      expect(merged.name, '书源解析的书名');
      expect(merged.author, '书源解析的作者');
    });

    test('本地还没有书名 → 即使未配置规则也使用书源返回的书名', () {
      final book = buildBook(name: '');
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceNoRule,
      );
      expect(merged.name, '书源解析的书名');
      // 作者本地非空且未配置规则 → 保留本地
      expect(merged.author, '用户改的作者');
    });

    test('本地还没有作者 → 即使未配置规则也使用书源返回的作者', () {
      final book = buildBook(author: '');
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceNoRule,
      );
      expect(merged.author, '书源解析的作者');
      // 书名本地非空且未配置规则 → 保留本地
      expect(merged.name, '用户改的书名');
    });

    test('允许改名但书源未返回作者（缺键）→ 保留本地作者', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(author: null),
        refresh: true,
        source: sourceRuleSet,
      );
      expect(merged.name, '书源解析的书名'); // 书名照常覆盖
      expect(merged.author, '用户改的作者'); // 刷新值空 → 不用空覆盖
    });

    test('门控只影响书名/作者：封面/简介/字数/最新章/分类/tocUrl 仍非空即覆盖',
        () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(),
        refresh: true,
        source: sourceNoRule, // 未配置规则
      );
      // U7 既有意图完整保留（陈旧元数据照常刷新）
      expect(merged.coverUrl, 'https://example.com/new-cover.png');
      expect(merged.intro, '书源解析的简介');
      expect(merged.wordCount, '200万字');
      expect(merged.latestChapterTitle, '新书源最新章节');
      expect(merged.kind, '新书源分类');
      expect(merged.tocUrl, 'https://example.com/book/1/new-toc');
      // 书名/作者被门控保护
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
    });

    test('刷新值为空的封面/简介 → 保留本地值（与修改前一致，不用空覆盖）', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(coverUrl: null, intro: null),
        refresh: true,
        source: sourceNoRule,
      );
      expect(merged.coverUrl, 'https://example.com/old-cover.png');
      expect(merged.intro, '用户改的简介');
    });

    test('刷新守卫：刷新结果无书名 → 整次刷新跳过（含门控字段全部保留）', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(
        book,
        webInfoJson(name: ''), // pick('name') 为空 → 整体跳过
        refresh: true,
        source: sourceRuleSet,
      );
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
      expect(merged.coverUrl, 'https://example.com/old-cover.png');
      expect(merged.intro, '用户改的简介');
      expect(merged.tocUrl, 'https://example.com/book/1/toc');
    });
  });

  group('mergeWebInfo refresh=false（首屏补全）不受门控影响', () {
    test('非空本地书名/作者保留，缺失才补全（修改前语义不变）', () {
      final book = buildBook();
      final merged = BookOpenUtils.mergeWebInfo(book, webInfoJson());
      expect(merged.name, '用户改的书名');
      expect(merged.author, '用户改的作者');
    });

    test('本地书名/作者为空 → 补全书源值', () {
      final book = buildBook(name: '', author: '');
      final merged = BookOpenUtils.mergeWebInfo(book, webInfoJson());
      expect(merged.name, '书源解析的书名');
      expect(merged.author, '书源解析的作者');
    });
  });
}