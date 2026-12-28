// mock_book_api.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// 本文件承载 MockBookApiReaderData mixin：书签 / 替换规则 / 阅读器 / 配置 / 词典 / 备份 / 阅读记录。
// MockBookApi 经 with 组合各 mixin（成员合集实现 BookApi）；
// 内存存储字段来自 MockBookApiStore（on 约束），同一 library 内私有成员可直接访问。
part of 'mock_book_api.dart';

mixin MockBookApiReaderData on MockBookApiStore implements BookApi {
  // ========== 书签操作 ==========

  @override
  Future<List<Bookmark>> getBookmarks(String bookName) async =>
      _bookmarks.where((b) => b.bookName == bookName).toList();

  /// 按书名+作者获取书签（契约 §2.7，台账 §5.14-2，Task #65）
  ///
  /// Mock：短延迟后返回内存书签按 bookName + bookAuthor 双键过滤结果，
  /// 无命中返回空列表（对齐原版 bookmarkDao.getByBook） — Qoder
  @override
  Future<List<Bookmark>> getBookmarksByBook(
    String bookName,
    String bookAuthor,
  ) async {
    await Future.delayed(const Duration(milliseconds: 50));
    return _bookmarks
        .where((b) => b.bookName == bookName && b.bookAuthor == bookAuthor)
        .toList();
  }

  @override
  Future<List<Bookmark>> getAllBookmarks() async => List.from(_bookmarks);

  @override
  Future<Bookmark> addBookmark(Bookmark bookmark) async {
    final bm = bookmark.copyWith(id: _nextId++);
    _bookmarks.add(bm);
    return bm;
  }

  @override
  Future<void> updateBookmark(Bookmark bookmark) async {
    final idx = _bookmarks.indexWhere((b) => b.id == bookmark.id);
    if (idx >= 0) _bookmarks[idx] = bookmark;
  }

  @override
  Future<void> deleteBookmark(int id) async {
    _bookmarks.removeWhere((b) => b.id == id);
  }

  @override
  Future<List<Bookmark>> searchBookmarks(String keyword) async => _bookmarks
      .where((b) => b.content.contains(keyword) || b.bookText.contains(keyword))
      .toList();

  // ========== 替换规则操作 ==========

  /// [批12 | 2026-11-10] 按 `order` 升序返回（同 Rust `find_all` 的
  /// `ORDER BY sortOrder ASC`）。此前按插入序返回，拖拽后重新 `load()`
  /// 会「退回」原顺序，是拖拽假通过的根因之一。
  @override
  Future<List<ReplaceRule>> getReplaceRules() async {
    final rules = List<ReplaceRule>.from(_replaceRules)
      ..sort((a, b) {
        final byOrder = a.order.compareTo(b.order);
        return byOrder != 0 ? byOrder : a.id.compareTo(b.id);
      });
    return rules;
  }

  @override
  Future<List<ReplaceRule>> getEnabledReplaceRules() async =>
      (await getReplaceRules()).where((r) => r.isEnabled).toList();

  /// 新增规则追加到列表末尾（`order = max+1`，对齐批12 Rust 侧语义）
  @override
  Future<ReplaceRule> addReplaceRule(ReplaceRule rule) async {
    final nextOrder = _replaceRules.fold<int>(
      -1,
      (maxOrder, r) => r.order > maxOrder ? r.order : maxOrder,
    );
    final r = rule.copyWith(id: _nextId++, order: nextOrder + 1);
    _replaceRules.add(r);
    return r;
  }

  @override
  Future<void> updateReplaceRule(ReplaceRule rule) async {
    _lastUpdatedReplaceRule = rule;
    final idx = _replaceRules.indexWhere((r) => r.id == rule.id);
    if (idx >= 0) _replaceRules[idx] = rule;
  }

  @override
  Future<void> deleteReplaceRule(int id) async {
    _replaceRules.removeWhere((r) => r.id == id);
  }

  @override
  Future<void> setReplaceRuleEnabled(int id, bool enabled) async {
    final idx = _replaceRules.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      _replaceRules[idx] = _replaceRules[idx].copyWith(isEnabled: enabled);
    }
  }

  /// [批12 | 2026-11-10] 全量重排（Mock 对齐 Rust 契约语义）
  ///
  /// - 重复 / 未知 / 缺失 id 一律抛错且**零写入**；
  /// - 空列表返回 0；
  /// - 合法集按传入顺序重编号 `order = 0..n-1`，返回重排条数。
  /// 同时记录调用计数与末次 idsJson（`reorderReplaceRulesCalls` /
  /// `lastReorderReplaceRulesIdsJson`）供测试断言「一次全量调用」。
  @override
  Future<int> reorderReplaceRules(List<int> ids) async {
    _reorderReplaceRulesCalls++;
    _lastReorderReplaceRulesIdsJson = jsonEncode(ids);
    if (ids.isEmpty) return 0;

    final unique = ids.toSet();
    if (unique.length != ids.length) {
      throw Exception('重排替换规则参数错误: 重复 id');
    }
    final existing = _replaceRules.map((r) => r.id).toSet();
    for (final id in ids) {
      if (!existing.contains(id)) {
        throw Exception('重排替换规则参数错误: 未知 id $id');
      }
    }
    if (existing.length != ids.length) {
      final missing = existing.where((id) => !unique.contains(id)).toList()
        ..sort();
      throw Exception('重排替换规则参数错误: 缺失 id $missing');
    }

    for (var i = 0; i < ids.length; i++) {
      final idx = _replaceRules.indexWhere((r) => r.id == ids[i]);
      _replaceRules[idx] = _replaceRules[idx].copyWith(order: i);
    }
    return ids.length;
  }

  /// [书源作用域 | 2026-09-13] 书源导入时应用「书源作用域」替换规则
  ///
  /// Mock 不实现真实替换引擎，原样返回输入 [sourceJson]
  /// （对齐契约「任何错误均原样返回、不中断导入」的保守语义），
  /// 并累计调用计数（`applyReplaceRulesToSourceCalls`）供测试断言。
  @override
  Future<String> applyReplaceRulesToSource(
    String sourceJson,
    String sourceName,
    String sourceUrl,
  ) async {
    _applyReplaceRulesToSourceCalls++;
    return sourceJson;
  }

  /// [替换规则预览 | 2026-09-13] 替换规则编辑器预览（确定性 Mock，供测试）
  ///
  /// Mock 不实现真实替换引擎：固定返回 `[mock预览] ` + [sampleContent]，
  /// 并累计调用计数（`previewReplaceRuleCalls`）供测试断言。
  @override
  Future<String> previewReplaceRule(
    String ruleJson,
    String sampleContent,
  ) async {
    _previewReplaceRuleCalls++;
    return '[mock预览] $sampleContent';
  }

  // ========== 阅读器操作 ==========

  static const List<String> _localBookExtensions = [
    '.epub',
    '.txt',
    '.text',
    '.mobi',
    '.azw',
    '.azw3',
    '.pdf',
    '.cbz',
  ];

  /// 是否本地书 URL（对齐 Rust `reader::is_local_book` 的后缀白名单）
  bool _isLocalBookUrl(String bookUrl) {
    final lower = bookUrl.toLowerCase();
    return _localBookExtensions.any(lower.endsWith);
  }

  bool _isLocalTxtUrl(String bookUrl) {
    final lower = bookUrl.toLowerCase();
    return lower.endsWith('.txt') || lower.endsWith('.text');
  }

  /// `file://` URL 还原为本地路径（其它形态原样返回）
  String _localPathOf(String bookUrl) {
    if (!bookUrl.startsWith('file://')) return bookUrl;
    try {
      return Uri.parse(bookUrl).toFilePath();
    } catch (_) {
      return bookUrl.substring('file://'.length);
    }
  }

  Book? _findMockBook(String bookUrl) {
    for (final candidate in _books) {
      if (candidate.bookUrl == bookUrl) return candidate;
    }
    return null;
  }

  /// 本地 TXT 目录规则是否「可用」（语法可编译）
  bool _hasValidCustomTocRule(Book book) {
    final rule = txtTocRuleRuleOf(book.tocUrl);
    if (rule == null) return false;
    try {
      RegExp(rule, multiLine: true);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// 按书籍章节数生成懒解析目录（Mock 无真实文件时的确定性兜底）
  List<BookChapter> _generateLazyChapters(Book book) {
    final total = book.totalChapterNum;
    final count = total <= 0 ? 10 : (total > 10 ? 10 : total);
    return List.generate(
      count,
      (i) => BookChapter(
        title: '第${i + 1}章',
        bookUrl: book.bookUrl,
        url: 'mock://chapter/${book.bookUrl}/$i',
        index: i,
        start: i * 2000,
        end: (i + 1) * 2000,
      ),
    );
  }

  /// 为懒解析目录补全 Mock 正文（仅在缺失时生成，不覆盖已保存正文）
  void _fillMockContentForChapters(Book book, List<BookChapter> chapters) {
    final contents = _contentCache.putIfAbsent(
      book.bookUrl,
      () => <int, String>{},
    );
    for (final chapter in chapters) {
      contents.putIfAbsent(
        chapter.index,
        () => _generateMockContent(book, chapter.index),
      );
    }
  }

  /// 解析真实本地 TXT 文件内容为目录（支持显式目录规则 + 内置默认正则 +
  /// 长度分章兜底），返回目录与本次是否命中显式规则
  ({List<BookChapter> chapters, bool usedCustomRule}) _parseLocalTxtFile(
    Book book,
    String content,
  ) {
    final ruleText = txtTocRuleRuleOf(book.tocUrl);
    final matches = <RegExpMatch>[];
    var usedCustomRule = false;
    if (ruleText != null) {
      try {
        final regex = RegExp(ruleText, multiLine: true);
        final found = regex
            .allMatches(content)
            .where((m) => m.start != m.end)
            .toList();
        if (found.isNotEmpty) {
          matches.addAll(found);
          usedCustomRule = true;
        }
      } on FormatException {
        // 非法规则回退内置默认（usedCustomRule=false）
      }
    }
    if (matches.isEmpty) {
      final defaultRegex = RegExp(
        r'^[ \t]*第[0-9零一二三四五六七八九十百千万两]+[章节回卷].*$',
        multiLine: true,
      );
      matches.addAll(
        defaultRegex.allMatches(content).where((m) => m.start != m.end),
      );
    }
    final chapters = <BookChapter>[];
    final contents = <int, String>{};
    if (matches.isNotEmpty) {
      for (var i = 0; i < matches.length; i++) {
        final start = matches[i].start;
        final end = i + 1 < matches.length
            ? matches[i + 1].start
            : content.length;
        final title = matches[i].group(0)?.trim() ?? '';
        chapters.add(
          BookChapter(
            title: title.isEmpty ? '第${i + 1}章' : title,
            bookUrl: book.bookUrl,
            url: 'mock://chapter/${book.bookUrl}/$i',
            index: i,
            start: start,
            end: end,
          ),
        );
        contents[i] = content.substring(start, end);
      }
    } else if (content.trim().isNotEmpty) {
      // 长度分章兜底（默认 3000 字，与 Rust 缺省档位一致）
      const maxLength = 3000;
      var index = 0;
      for (var offset = 0; offset < content.length; offset += maxLength) {
        final end = offset + maxLength < content.length
            ? offset + maxLength
            : content.length;
        chapters.add(
          BookChapter(
            title: '第${index + 1}章',
            bookUrl: book.bookUrl,
            url: 'mock://chapter/${book.bookUrl}/$index',
            index: index,
            start: offset,
            end: end,
          ),
        );
        contents[index] = content.substring(offset, end);
        index++;
      }
    }
    _contentCache
        .putIfAbsent(book.bookUrl, () => <int, String>{})
        .addAll(contents);
    return (chapters: chapters, usedCustomRule: usedCustomRule);
  }

  @override
  Future<List<BookChapter>> getChapters(String bookUrl) async =>
      (await getChaptersWithMeta(bookUrl)).chapters;

  /// 获取章节列表 + 规则使用情况（批5 对齐 Rust `reader::get_chapters`）
  ///
  /// - 缓存命中（`_chaptersCache` 已有目录）直接返回，`usedCustomRule=false`
  ///   （对齐 Rust「目录缓存命中恒 false」）；
  /// - 缓存未命中且为本地书（后缀白名单）：首次触发懒解析并生成/缓存目录；
  ///   TXT 优先读真实文件（支持显式规则 / 默认正则 / 长度分章），无真实文件
  ///   时生成确定性 Mock 目录（见文件头已知偏差清单）；
  /// - 在线书无目录缓存返回空列表、`usedCustomRule=false`（不抛错，对齐 Rust）。
  @override
  Future<ChapterListMeta> getChaptersWithMeta(String bookUrl) async {
    await _ensureBooksLoaded();
    final cached = _chaptersCache[bookUrl];
    if (cached != null) {
      return (chapters: cached, usedCustomRule: false);
    }
    final book = _findMockBook(bookUrl);
    if (book == null || !_isLocalBookUrl(bookUrl)) {
      return (chapters: const <BookChapter>[], usedCustomRule: false);
    }
    List<BookChapter> chapters;
    var usedCustomRule = false;
    if (_isLocalTxtUrl(bookUrl)) {
      final file = File(_localPathOf(bookUrl));
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        final text = utf8.decode(bytes, allowMalformed: true);
        final parsed = _parseLocalTxtFile(book, text);
        chapters = parsed.chapters;
        usedCustomRule = parsed.usedCustomRule;
      } else {
        chapters = _generateLazyChapters(book);
        usedCustomRule = _hasValidCustomTocRule(book);
        _fillMockContentForChapters(book, chapters);
      }
    } else {
      chapters = _generateLazyChapters(book);
      _fillMockContentForChapters(book, chapters);
    }
    _chaptersCache[bookUrl] = chapters;
    return (chapters: chapters, usedCustomRule: usedCustomRule);
  }

  /// 读取章节原始正文；章节不存在按 Rust `get_chapter_content_inner` 抛错
  Future<String> _loadChapterRaw(String bookUrl, int chapterIndex) async {
    await _ensureBooksLoaded();
    final meta = await getChaptersWithMeta(bookUrl);
    final exists = meta.chapters.any((c) => c.index == chapterIndex);
    if (!exists) {
      throw StateError('章节 $chapterIndex 不存在');
    }
    final cached = _contentCache[bookUrl]?[chapterIndex];
    if (cached != null) return cached;
    final book = _findMockBook(bookUrl);
    final raw = book == null ? '' : _generateMockContent(book, chapterIndex);
    _contentCache.putIfAbsent(bookUrl, () => <int, String>{})[chapterIndex] =
        raw;
    return raw;
  }

  /// 对原始正文应用启用中的替换规则（仅 `scopeContent` 规则；非法正则跳过）
  ///
  /// Mock 不执行 `@js:` 脚本替换，仅做字面量 / 正则替换（见文件头已知偏差
  /// 清单）；用于区分 `getChapterContent`（净化）与 `getChapterContentRaw`。
  String _applyMockReplaceRules(String raw) {
    var out = raw;
    final rules = List<ReplaceRule>.from(_replaceRules)
      ..sort((a, b) {
        final byOrder = a.order.compareTo(b.order);
        return byOrder != 0 ? byOrder : a.id.compareTo(b.id);
      });
    for (final rule in rules) {
      if (!rule.isEnabled || !rule.scopeContent) continue;
      final pattern = rule.pattern;
      if (pattern.isEmpty) continue;
      final replacement = rule.replacement;
      if (rule.isRegex) {
        try {
          final regex = RegExp(pattern, multiLine: true);
          out = out.replaceAllMapped(regex, (match) {
            var text = replacement;
            for (var i = 1; i <= match.groupCount; i++) {
              text = text.replaceAll('\$$i', match.group(i) ?? '');
            }
            return text;
          });
        } on FormatException {
          continue;
        }
      } else {
        out = out.replaceAll(pattern, replacement);
      }
    }
    return out;
  }

  @override
  Future<String> getChapterContent(String bookUrl, int chapterIndex) async {
    final raw = await _loadChapterRaw(bookUrl, chapterIndex);
    return _applyMockReplaceRules(raw);
  }

  @override
  Future<String> getChapterContentRaw(String bookUrl, int chapterIndex) async {
    return _loadChapterRaw(bookUrl, chapterIndex);
  }

  @override
  Future<String> getChapterContentFull(String bookUrl, int chapterIndex) async {
    final raw = await _loadChapterRaw(bookUrl, chapterIndex);
    return _applyMockReplaceRules(raw);
  }

  /// 阅读器预下载批量正文获取（契约 §2.9，对齐原版 ReadBook.preDownloadBatch）
  ///
  /// Mock：恒返回 `supported=false`（done/missing 空、cancelled=false）——
  /// Mock 模式的书籍数据无批量规则字段（Dart `ContentRule` 模型不解析
  /// `contentBatch`/`maxBatchSize`，无法判定书源批量支持），与真实实现对
  /// 「不支持批量的书源」的行为一致：调用方（阅读器预取）回退单章路径，
  /// 逐章经 `getChapterContentFull` 落盘。
  @override
  Future<PreDownloadBatchOutcome> preDownloadContentBatch({
    required String bookUrl,
    required List<int> chapterIndexes,
  }) async {
    return (
      supported: false,
      done: const <int>[],
      missing: const <int>[],
      cancelled: false,
    );
  }

  /// 取消指定书籍的阅读器预下载批量任务（Mock：无在途批量任务，恒 false）
  @override
  Future<bool> cancelPreDownloadContentBatch(String bookUrl) async => false;

  @override
  Future<String> fetchChapterContent(
    String bookUrl,
    String chapterUrl,
    String sourceUrl,
  ) async {
    return '（Mock 模式：网络章节内容）\n\n这是从网络获取的章节正文。';
  }

  // [Service-fix v2.0.3 | 2026-08-08] 写入/覆盖单章缓存正文（Mock：
  // 回写 _contentCache，后续 getChapterContent* 读到新内容） — QoderCN
  /// 写入/覆盖单章缓存正文（批5 对齐 Rust `cache_api::save_chapter_content`）
  ///
  /// - 空/纯空白正文返回 `false`（不写入，对齐 Rust B-1）；
  /// - 章节不存在抛错（Rust 章节表查询失败语义）；
  /// - 成功写入 `_contentCache` 返回 `true`。
  @override
  Future<bool> saveChapterContent({
    required String bookUrl,
    required int chapterIndex,
    required String title,
    required String content,
  }) async {
    await _ensureBooksLoaded();
    if (content.trim().isEmpty) return false;
    final meta = await getChaptersWithMeta(bookUrl);
    final exists = meta.chapters.any((c) => c.index == chapterIndex);
    if (!exists) {
      throw StateError('章节 $chapterIndex 不存在: $bookUrl');
    }
    _contentCache.putIfAbsent(bookUrl, () => <int, String>{})[chapterIndex] =
        content;
    return true;
  }

  @override
  Future<void> updateReadingProgress({
    required String bookUrl,
    required int chapterIndex,
    required int chapterPos,
  }) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx >= 0) {
      _books[idx] = _books[idx].copyWith(
        durChapterIndex: chapterIndex,
        durChapterPos: chapterPos,
      );
    }
  }

  @override
  Future<List<BookChapter>> refreshToc(String bookUrl, String sourceUrl) async {
    await _ensureBooksLoaded();
    // [步骤 5 第二轮 | 契约 §2.9/§2.58] Rust 在目录写入数据库的同一事务内
    // 对本书应用标签分组规则（失败则整个事务回滚、本次刷新失败）；Mock 目录
    // 不经数据库事务，等价在「目录就绪」后对本书归组（只加组不摘手动分组、
    // 非法规则单条跳过；书不存在 → no-op）。
    // [审查意见 3 | 20261227] 已知差异（未模拟的分支）：Rust 侧 refresh_toc
    // 有「空结果保护」（Task #21，legado-ffi reader.rs）——取回的目录为空且
    // 库内已有旧目录时，直接沿用旧目录返回，不进入目录写入事务，也就不会
    // 对本书应用标签分组规则；Mock 无网络抓取环节、不存在「取回目录为空」
    // 的场景，故未模拟该分支（此处恒定执行归组并返回内存缓存目录）。
    await _mockApplyTagGroupRules(bookUrl);
    return _chaptersCache[bookUrl] ?? [];
  }

  /// 繁简转换类型 Mock 持久化键（与 Rust 侧配置键同名）
  static const _chineseConvertKey = 'chineseConverterType';

  @override
  Future<void> setChineseConvertType(int type) async {
    // 非法取值归一为 0，与 Rust 侧语义对齐
    final normalized = (type >= 0 && type <= 2) ? type : 0;
    _configs[_chineseConvertKey] = normalized.toString();
  }

  @override
  Future<int> getChineseConvertType() async {
    return int.tryParse(_configs[_chineseConvertKey] ?? '') ?? 0;
  }

  /// 章级「删除重复标题」opt-out 记录（契约 §2.9.10，Task #50）
  ///
  /// Mock 内存态：集合内存放「保留原标题」的 `${bookUrl}#$chapterIndex`。
  final Set<String> _sameTitleOptOut = {};

  @override
  Future<void> toggleSameTitleRemoved(
    String bookUrl,
    int chapterIndex,
    bool enable,
  ) async {
    // Mock：短延迟模拟 FFI 往返；enable=true 恢复全局默认，false 章级 opt-out
    await Future.delayed(const Duration(milliseconds: 50));
    final key = '$bookUrl#$chapterIndex';
    if (enable) {
      _sameTitleOptOut.remove(key);
    } else {
      _sameTitleOptOut.add(key);
    }
  }

  @override
  Future<bool> getSameTitleRemoved(String bookUrl, int chapterIndex) async {
    return !_sameTitleOptOut.contains('$bookUrl#$chapterIndex');
  }

  @override
  Future<bool> canRemoveSameTitle(
    String chapterTitle,
    String rawContent,
  ) async {
    if (chapterTitle.isEmpty || rawContent.isEmpty) return false;
    return rawContent.trimLeft().startsWith(chapterTitle);
  }

  // ========== 配置操作 ==========

  @override
  Future<String?> getConfig(String key) async => _configs[key];

  @override
  Future<void> setConfig(String key, String value) async {
    _configs[key] = value;
  }

  @override
  Future<void> deleteConfig(String key) async {
    _configs.remove(key);
  }

  @override
  Future<Map<String, String>> getAllConfigs() async => Map.from(_configs);

  /// Mock：写入 config:recordHttpLog 并回显生效值（Mock 无真实采集点）
  @override
  Future<bool> setHttpLogRecording(bool enabled) async {
    _configs['recordHttpLog'] = enabled ? 'true' : 'false';
    return enabled;
  }

  // ========== 词典操作 ==========

  /// 内置 Mock 词典（占位数据，字段对齐 Rust `DictEntry`）
  static const _mockDict = <String, Map<String, dynamic>>{
    'chapter': {
      'word': 'chapter',
      'phonetic': '/ˈtʃæptə(r)/',
      'definitions': ['n. 章，章节', 'n. （人生的）一段时期'],
    },
    'novel': {
      'word': 'novel',
      'phonetic': '/ˈnɒvl/',
      'definitions': ['n. 长篇小说', 'adj. 新奇的，异常的'],
    },
    'library': {
      'word': 'library',
      'phonetic': '/ˈlaɪbrəri/',
      'definitions': ['n. 图书馆，藏书室', 'n. 文库，（软件）库'],
    },
  };

  @override
  Future<Map<String, dynamic>> dictLookup(String word) async {
    // 模拟查询延迟
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final key = word.trim().toLowerCase();
    final hit = _mockDict[key];
    if (hit != null) return hit;
    // 未收录词：返回空 definitions（非异常，对齐契约）
    return {'word': key, 'phonetic': '', 'definitions': <String>[]};
  }

  // ========== 字典规则操作（契约 §2.45，mock 内存态） ==========
  //
  // 对齐 Rust dict_rule_* 语义：空表 seed 默认 5 源 / name 唯一 /
  // reorder 重编号 / 导入 REPLACE by name。mock 不执行查询链路
  // （dictLookup 走静态 _mockDict），规则内容仅为内存态。

  /// 列出全部字典规则（表为空时注入原版默认 5 源，ORDER BY sortNumber, id）
  @override
  Future<List<Map<String, dynamic>>> dictRuleList() async {
    if (_dictRules.isEmpty) _seedDefaultDictRules();
    final ordered = List<Map<String, dynamic>>.from(_dictRules)
      ..sort((a, b) {
        final bySort = (a['sortNumber'] as int).compareTo(
          b['sortNumber'] as int,
        );
        if (bySort != 0) return bySort;
        return (a['id'] as int).compareTo(b['id'] as int);
      });
    return ordered.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// 新增字典规则（enabled=true, sortNumber=0；name 重复 → 错误，对标 name 主键）
  @override
  Future<int> dictRuleAdd({
    required String name,
    required String urlRule,
    required String showRule,
  }) async {
    if (_dictRules.any((r) => r['name'] == name)) {
      throw Exception('字典规则已存在: $name');
    }
    final id = _nextDictRuleId++;
    _dictRules.add({
      'id': id,
      'name': name,
      'urlRule': urlRule,
      'showRule': showRule,
      'enabled': true,
      'sortNumber': 0,
    });
    return id;
  }

  /// 更新字典规则（按 id 改 name/urlRule/showRule；不存在返回 false）
  @override
  Future<bool> dictRuleUpdate({
    required int id,
    required String name,
    required String urlRule,
    required String showRule,
  }) async {
    final hits = _dictRules.where((r) => r['id'] == id).toList();
    if (hits.isEmpty) return false;
    final rule = hits.first;
    rule['name'] = name;
    rule['urlRule'] = urlRule;
    rule['showRule'] = showRule;
    return true;
  }

  /// 删除字典规则（按 id；不存在返回 false）
  @override
  Future<bool> dictRuleDelete(int id) async {
    final before = _dictRules.length;
    _dictRules.removeWhere((r) => r['id'] == id);
    return _dictRules.length < before;
  }

  /// 设置字典规则启用/禁用（按 id；不存在返回 false）
  @override
  Future<bool> dictRuleSetEnabled({
    required int id,
    required bool enabled,
  }) async {
    if (!_dictRules.any((r) => r['id'] == id)) return false;
    for (final r in _dictRules) {
      if (r['id'] == id) r['enabled'] = enabled;
    }
    return true;
  }

  /// 按给定 ID 顺序重编号 sortNumber（0..n，对标 upSortNumber；非法 JSON → 错误）
  @override
  Future<int> dictRuleReorder(String idsJson) async {
    final dynamic decoded;
    try {
      decoded = jsonDecode(idsJson);
    } on FormatException {
      throw Exception('解析 reorder IDs JSON 失败: $idsJson');
    }
    if (decoded is! List) {
      throw Exception('reorder IDs 须为 JSON 数组: $idsJson');
    }
    final ids = decoded.map((e) => (e as num).toInt()).toList();
    for (var idx = 0; idx < ids.length; idx++) {
      for (final r in _dictRules) {
        if (r['id'] == ids[idx]) r['sortNumber'] = idx;
      }
    }
    return ids.length;
  }

  /// 导入字典规则（GSON 数组/单对象，REPLACE by name；返回导入条数）
  ///
  /// kind=text：解析 JSON 文本；kind=url：mock 无网络能力，抛明确错误
  /// （Rust 轨走既有抓取链路，mock 不模拟）。
  @override
  Future<int> dictRuleImport({
    required String jsonOrUrl,
    required String kind,
  }) async {
    final rules = _parseImportDictRules(jsonOrUrl, kind);
    for (final rule in rules) {
      _upsertDictRuleByName(rule);
    }
    return rules.length;
  }

  /// 内存态导入解析（数组/单对象；enabled 缺省 true、sortNumber 缺省 0，GSON 语义）
  List<Map<String, dynamic>> _parseImportDictRules(String body, String kind) {
    if (kind == 'url') {
      throw Exception('mock 不支持 URL 导入（无网络能力）: $body');
    }
    final trimmed = body.trim();
    if (trimmed.isEmpty) throw Exception('导入内容为空');
    final dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      throw Exception('解析导入 JSON 失败: $body');
    }
    final List<dynamic> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map) {
      items = [decoded];
    } else {
      throw Exception('解析导入 JSON 失败: 须为对象数组或单对象');
    }
    if (items.any((e) => e is! Map)) {
      throw Exception('解析导入 JSON 失败: 须为对象数组或单对象');
    }
    final rules = <Map<String, dynamic>>[];
    for (final dynamic e in items) {
      final m = e as Map;
      rules.add({
        'name': (m['name'] ?? '').toString().trim(),
        'urlRule': (m['urlRule'] ?? '').toString(),
        'showRule': (m['showRule'] ?? '').toString(),
        'enabled': m['enabled'] is bool ? m['enabled'] : true,
        // JSON decode 的整数可能为 num（double 字面量场景），统一归一为 int
        'sortNumber': m['sortNumber'] is num
            ? (m['sortNumber'] as num).toInt()
            : 0,
      });
    }
    return rules.where((r) => (r['name'] as String).isNotEmpty).toList();
  }

  /// 内存态 REPLACE by name（同名覆盖 urlRule/showRule/enabled/sortNumber 保留 id，
  /// 异名插入）
  void _upsertDictRuleByName(Map<String, dynamic> rule) {
    final name = rule['name'] as String;
    final existing = _dictRules.cast<Map<String, dynamic>>().firstWhere(
      (r) => r['name'] == name,
      orElse: () => const {},
    );
    if (existing.isNotEmpty) {
      existing['urlRule'] = rule['urlRule'];
      existing['showRule'] = rule['showRule'];
      existing['enabled'] = rule['enabled'];
      existing['sortNumber'] = rule['sortNumber'];
      return;
    }
    _dictRules.add({'id': _nextDictRuleId++, ...rule});
  }

  // ========== TXT 目录规则操作（B8，mock 内存态） ==========
  //
  // 对齐 Rust txt_toc_rule_* 语义：ORDER BY serialNumber / REPLACE by name /
  // reorder 重编号 / importDefault 保留 id<0 的默认行语义（mock 用递减负数
  // 表示默认行，保证再次 importDefault 能精确替换）。

  @override
  Future<List<Map<String, dynamic>>> txtTocRuleList() async {
    final ordered = List<Map<String, dynamic>>.from(_txtTocRules)
      ..sort((a, b) {
        final bySerial = (a['serialNumber'] as int).compareTo(
          b['serialNumber'] as int,
        );
        return bySerial != 0
            ? bySerial
            : (a['id'] as int).compareTo(b['id'] as int);
      });
    return ordered.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  @override
  Future<int> txtTocRuleAdd({
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  }) async {
    final order = serialNumber >= 0 ? serialNumber : _txtTocRules.length;
    final id = _nextTxtTocRuleId++;
    _txtTocRules.add({
      'id': id,
      'name': name,
      'rule': rule,
      'replacement': replacement,
      'serialNumber': order,
      'enable': enable,
      'example': example,
    });
    return id;
  }

  @override
  Future<bool> txtTocRuleUpdate({
    required int id,
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  }) async {
    final hits = _txtTocRules.where((r) => r['id'] == id).toList();
    if (hits.isEmpty) return false;
    final row = hits.first;
    row['name'] = name;
    row['rule'] = rule;
    row['replacement'] = replacement;
    row['enable'] = enable;
    row['example'] = example;
    row['serialNumber'] = serialNumber;
    return true;
  }

  @override
  Future<bool> txtTocRuleDelete(int id) async {
    final before = _txtTocRules.length;
    _txtTocRules.removeWhere((r) => r['id'] == id);
    return _txtTocRules.length < before;
  }

  @override
  Future<bool> txtTocRuleSetEnabled({
    required int id,
    required bool enabled,
  }) async {
    if (!_txtTocRules.any((r) => r['id'] == id)) return false;
    for (final r in _txtTocRules) {
      if (r['id'] == id) r['enable'] = enabled;
    }
    return true;
  }

  @override
  Future<int> txtTocRuleReorder(String idsJson) async {
    final dynamic decoded;
    try {
      decoded = jsonDecode(idsJson);
    } on FormatException {
      throw Exception('解析 reorder IDs JSON 失败: $idsJson');
    }
    if (decoded is! List) {
      throw Exception('reorder IDs 须为 JSON 数组: $idsJson');
    }
    final ids = decoded.map((e) => (e as num).toInt()).toList();
    for (var idx = 0; idx < ids.length; idx++) {
      for (final r in _txtTocRules) {
        if (r['id'] == ids[idx]) r['serialNumber'] = idx;
      }
    }
    return ids.length;
  }

  @override
  Future<int> txtTocRuleImport({
    required String jsonOrUrl,
    required String kind,
  }) async {
    if (kind == 'url') {
      throw Exception('mock 不支持 URL 导入（无网络能力）: $jsonOrUrl');
    }
    final trimmed = jsonOrUrl.trim();
    if (trimmed.isEmpty) throw Exception('导入内容为空');
    final dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      throw Exception('解析导入 JSON 失败: $jsonOrUrl');
    }
    final List<dynamic> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map) {
      items = [decoded];
    } else {
      throw Exception('解析导入 JSON 失败: 须为对象数组或单对象');
    }
    var count = 0;
    for (final dynamic e in items) {
      if (e is! Map) continue;
      final name = (e['name'] ?? '').toString().trim();
      final rule = (e['rule'] ?? '').toString();
      if (name.isEmpty || rule.trim().isEmpty) continue;
      final serial = e['serialNumber'] is num
          ? (e['serialNumber'] as num).toInt()
          : 0;
      final enable = e['enable'] is bool ? e['enable'] as bool : true;
      final example = e['example']?.toString();
      final replacement = (e['replacement'] ?? '').toString();
      final existing = _txtTocRules.where((r) => r['name'] == name).toList();
      if (existing.isNotEmpty) {
        final row = existing.first;
        row['rule'] = rule;
        row['replacement'] = replacement;
        row['enable'] = enable;
        row['example'] = example;
      } else {
        _txtTocRules.add({
          'id': _nextTxtTocRuleId++,
          'name': name,
          'rule': rule,
          'replacement': replacement,
          'serialNumber': serial,
          'enable': enable,
          'example': example,
        });
      }
      count++;
    }
    return count;
  }

  @override
  Future<int> txtTocRuleImportDefault() async {
    // 对齐 Rust：删除 id<0 的默认行后重灌；mock 无内置 JSON 资产，
    // 仅模拟「删除默认行」的语义并返回 0（默认规则由 Rust 侧提供）
    _txtTocRules.removeWhere((r) => (r['id'] as int) < 0);
    return 0;
  }

  // ========== 备份操作 ==========

  static const List<int> _zipLocalMagic = [0x50, 0x4B, 0x03, 0x04];
  static const List<int> _zipEmptyMagic = [0x50, 0x4B, 0x05, 0x06];

  bool _isZipBackupBytes(List<int> bytes) {
    if (bytes.length < 4) return false;
    bool match(List<int> magic) =>
        bytes[0] == magic[0] &&
        bytes[1] == magic[1] &&
        bytes[2] == magic[2] &&
        bytes[3] == magic[3];
    return match(_zipLocalMagic) || match(_zipEmptyMagic);
  }

  /// 读取备份文件字节；不存在按 RustApi `restore`/`backupInspect` 同口径抛错
  Future<List<int>> _readBackupBytes(String backupPath) async {
    final file = File(backupPath);
    if (!await file.exists()) {
      throw Exception('Backup file not found: $backupPath');
    }
    return file.readAsBytes();
  }

  /// UTF-8 解码并剥除 BOM（非法 UTF-8 抛 FormatException）
  String _decodeBackupText(List<int> bytes) {
    final text = utf8.decode(bytes);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  /// 解析 JSON 备份对象：非 `{` 开头 / 非法 JSON / 非对象均抛 FormatException
  Map<String, dynamic> _parseJsonBackup(List<int> bytes) {
    final text = _decodeBackupText(bytes);
    final trimmed = text.trimLeft();
    if (!trimmed.startsWith('{')) {
      throw const FormatException('不支持的备份格式：文件既不是原版 zip 备份，也不是本应用的 JSON 备份');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (e) {
      throw FormatException('备份文件解析失败: ${e.message}');
    }
    if (decoded is! Map) {
      throw const FormatException('备份文件解析失败: 顶层须为 JSON 对象');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// 构造 Mock 单文件 JSON 备份内容（字段名对齐 Rust `BackupData`）
  String _buildMockBackupJson() {
    return jsonEncode({
      'version': 1,
      'backupTime': DateTime.now().millisecondsSinceEpoch,
      'books': _books.map((b) => b.toJson()).toList(),
      'bookSources': _sources.map((s) => s.toJson()).toList(),
      'rssSources': _rssSources.map((s) => s.toJson()).toList(),
      'replaceRules': _replaceRules.map((r) => r.toJson()).toList(),
      'bookGroups': _bookGroups.map((g) => g.toJson()).toList(),
      'bookmarks': _bookmarks.map((b) => b.toJson()).toList(),
      'readRecords': _readRecords.map((r) => r.toJson()).toList(),
    });
  }

  /// 将备份 JSON 数据回放进内存态（按主键 upsert，对齐 Rust 恢复写库口径）
  void _applyMockBackupPayload(Map<String, dynamic> map) {
    final books = map['books'];
    if (books is List) {
      for (final item in books) {
        if (item is! Map) continue;
        final book = Book.fromJson(Map<String, dynamic>.from(item));
        final idx = _books.indexWhere((b) => b.bookUrl == book.bookUrl);
        if (idx >= 0) {
          _books[idx] = book;
        } else {
          _books.add(book);
        }
      }
    }
    final sources = map['bookSources'];
    if (sources is List) {
      for (final item in sources) {
        if (item is! Map) continue;
        final source = BookSource.fromJson(Map<String, dynamic>.from(item));
        final idx = _sources.indexWhere(
          (s) => s.bookSourceUrl == source.bookSourceUrl,
        );
        if (idx >= 0) {
          _sources[idx] = source;
        } else {
          _sources.add(source);
        }
      }
    }
    final rssSources = map['rssSources'];
    if (rssSources is List) {
      for (final item in rssSources) {
        if (item is! Map) continue;
        final source = RssSource.fromJson(Map<String, dynamic>.from(item));
        final idx = _rssSources.indexWhere(
          (s) => s.sourceUrl == source.sourceUrl,
        );
        if (idx >= 0) {
          _rssSources[idx] = source;
        } else {
          _rssSources.add(source);
        }
      }
    }
    final replaceRules = map['replaceRules'];
    if (replaceRules is List) {
      for (final item in replaceRules) {
        if (item is! Map) continue;
        final rule = ReplaceRule.fromJson(Map<String, dynamic>.from(item));
        final idx = _replaceRules.indexWhere((r) => r.id == rule.id);
        if (idx >= 0) {
          _replaceRules[idx] = rule;
        } else {
          _replaceRules.add(rule);
        }
      }
    }
    final bookGroups = map['bookGroups'];
    if (bookGroups is List) {
      for (final item in bookGroups) {
        if (item is! Map) continue;
        final group = BookGroup.fromJson(Map<String, dynamic>.from(item));
        final idx = _bookGroups.indexWhere((g) => g.groupId == group.groupId);
        if (idx >= 0) {
          _bookGroups[idx] = group;
        } else {
          _bookGroups.add(group);
        }
      }
    }
    final bookmarks = map['bookmarks'];
    if (bookmarks is List) {
      for (final item in bookmarks) {
        if (item is! Map) continue;
        final bookmark = Bookmark.fromJson(Map<String, dynamic>.from(item));
        final idx = _bookmarks.indexWhere((b) => b.id == bookmark.id);
        if (idx >= 0) {
          _bookmarks[idx] = bookmark;
        } else {
          _bookmarks.add(bookmark);
        }
      }
    }
    final readRecords = map['readRecords'];
    if (readRecords is List) {
      for (final item in readRecords) {
        if (item is! Map) continue;
        final record = ReadRecord.fromJson(Map<String, dynamic>.from(item));
        _readRecords.removeWhere(
          (r) => r.bookName == record.bookName && r.author == record.author,
        );
        _readRecords.add(record);
      }
    }
  }

  /// 无密码时统计因带 `ENC:` 前缀而未解密的 servers 配置条数
  /// （对齐 Rust `skippedServerConfigs` 提示口径；Mock 不做真实解密）
  int _countSkippedServerConfigs(Map<String, dynamic> map, String? password) {
    if (password != null && password.isNotEmpty) return 0;
    final servers = map['servers'];
    if (servers is! List) return 0;
    var skipped = 0;
    for (final item in servers) {
      if (item is! Map) continue;
      final config = item['config'];
      if (config is String && config.startsWith('ENC:')) skipped++;
    }
    return skipped;
  }

  /// 备份数据（批5 对齐 RustApi `backup`）
  ///
  /// 创建目录并写出时间戳命名的单文件 JSON 备份，返回实际文件路径。
  /// Mock 不实现字段级 AES 加密（见文件头已知偏差清单）。
  @override
  Future<String> backup(String dirPath, {String? password}) async {
    await _ensureBooksLoaded();
    if (dirPath.trim().isEmpty) {
      throw ArgumentError.value(dirPath, 'dirPath', '备份目录不能为空');
    }
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final fileName =
        'legado_backup_${DateTime.now().millisecondsSinceEpoch}.json';
    final filePath = '$dirPath${Platform.pathSeparator}$fileName';
    await File(filePath).writeAsString(_buildMockBackupJson(), flush: true);
    return filePath;
  }

  /// 恢复数据（批5 对齐 RustApi `restore`）
  ///
  /// 先校验文件存在性与 JSON 基本格式（缺失抛 `Backup file not found`、
  /// 非 `{` 开头/坏 JSON 抛 `FormatException`），通过后回放数据到内存态；
  /// 返回 `mockRestoreSummary` 显式注入值或按 `ENC:` 配置计算的跳过计数。
  /// Mock 不支持原版 zip 备份恢复（见文件头已知偏差清单）。
  @override
  Future<RestoreSummary> restore(String backupPath, {String? password}) async {
    final bytes = await _readBackupBytes(backupPath);
    if (_isZipBackupBytes(bytes)) {
      throw UnsupportedError('Mock 不支持原版 zip 备份恢复（仅支持本应用单文件 JSON 备份）');
    }
    final map = _parseJsonBackup(bytes);
    await _ensureBooksLoaded();
    _applyMockBackupPayload(map);
    if (_mockRestoreSummaryInjected) return _mockRestoreSummary;
    return RestoreSummary(
      skippedServerConfigs: _countSkippedServerConfigs(map, password),
    );
  }

  /// 探测备份（批5 对齐 RustApi `backupInspect`）
  ///
  /// 先校验文件存在与基本格式：缺失抛 `Backup file not found`；非 zip 且
  /// 非 `{` 开头 / 坏 JSON 抛 `FormatException`。zip 返回无需密码（无法
  /// 解包候选条目，见文件头已知偏差清单）；JSON 顶层 `encryption` 非空时
  /// 返回 `passwordRequired=true` 与固定受保护字段清单。
  @override
  Future<BackupInspectInfo> backupInspect(String backupPath) async {
    final bytes = await _readBackupBytes(backupPath);
    final BackupInspectInfo computed;
    if (_isZipBackupBytes(bytes)) {
      computed = const BackupInspectInfo(
        format: BackupFormat.zip,
        passwordRequired: false,
        passwordProtectedFiles: [],
      );
    } else {
      final map = _parseJsonBackup(bytes);
      final encryption = map['encryption'];
      final hasEncryption =
          encryption is String && encryption.trim().isNotEmpty;
      computed = BackupInspectInfo(
        format: BackupFormat.json,
        passwordRequired: hasEncryption,
        passwordProtectedFiles: hasEncryption
            ? const ['servers.json', 'directLinkUploadRule.json']
            : const [],
        encryption: hasEncryption ? encryption : null,
      );
    }
    return _mockBackupInspectInjected ? _mockBackupInspect : computed;
  }

  /// 列出目录下 `.json` 备份文件（批5 对齐 Rust `backup_list` + RustApi
  /// 包装的字符串化结果形态；目录不存在返回空列表，不抛错）
  @override
  Future<List<String>> backupList(String dir) async {
    final directory = Directory(dir);
    if (!await directory.exists()) return const <String>[];
    final rows = <Map<String, dynamic>>[];
    await for (final entity in directory.list()) {
      if (entity is! File) continue;
      final name = entity.path.split(Platform.pathSeparator).last;
      if (!name.endsWith('.json')) continue;
      try {
        final stat = await entity.stat();
        rows.add({
          'name': name,
          'path': entity.path,
          'size': stat.size,
          'modified': stat.modified.millisecondsSinceEpoch,
        });
      } on FileSystemException {
        continue;
      }
    }
    rows.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    return rows.map((row) => row.toString()).toList();
  }

  @override
  Future<String> importOldData(String dirPath) async {
    return jsonEncode({
      'books': 0,
      'bookSources': 0,
      'replaceRules': 0,
      'messages': <String>['mock: 未找到旧版备份文件'],
    });
  }

  // ========== 阅读记录 ==========

  @override
  Future<List<ReadRecord>> getReadRecords() async => List.from(_readRecords);

  @override
  Future<bool> putReadRecord(ReadRecord record, {String? bookUrl}) async {
    // [批35] 书籍级开关：Mock 内存态同样在写前跳过（对齐 Rust 守卫），
    // 供 UI 测试覆盖「关闭不写/开启恢复」。
    // [批35b P3-1] 跳过时返回 false（对齐 Rust 哨兵 -1 → Dart 折算）。
    if (bookUrl != null && bookUrl.isNotEmpty) {
      final disabled = _books
          .where((b) => b.bookUrl == bookUrl)
          .any((b) => b.disableReadRecord);
      if (disabled) return false;
    }
    // v113 主键 (deviceId, bookName, author)：同名不同作者各自保留
    _readRecords.removeWhere(
      (r) => r.bookName == record.bookName && r.author == record.author,
    );
    _readRecords.add(record);
    return true;
  }

  @override
  Future<void> deleteReadRecord(String bookName) async {
    _readRecords.removeWhere((r) => r.bookName == bookName);
  }

  @override
  Future<void> clearReadRecords() async {
    _readRecords.clear();
  }

  @override
  Future<List<Map<String, dynamic>>> readRecordDailyList(int year) async =>
      const [];

  /// 提交一次阅读会话（T2 项 4，契约 §2.12）
  ///
  /// Mock 仅保留门控语义：非法区间/书级关闭返回 false，其余返回 true
  /// （会话/明细表无 Mock 查询消费方，内部累计仍由 putReadRecord 负责）。
  @override
  Future<bool> readRecordCommitSession(
    String bookName,
    String bookAuthor,
    String bookUrl,
    int startTime,
    int endTime,
    int words,
  ) async {
    if (endTime <= startTime) return false;
    if (bookUrl.isNotEmpty) {
      final disabled = _books
          .where((b) => b.bookUrl == bookUrl)
          .any((b) => b.disableReadRecord);
      if (disabled) return false;
    }
    return true;
  }
}
