// mock_book_api.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// 本文件承载 MockBookApiSearchRss mixin：搜索 / RSS 源 / 本地书籍 / TXT 全文搜索。
// MockBookApi 经 with 组合各 mixin（成员合集实现 BookApi）；
// 内存存储字段来自 MockBookApiStore（on 约束），同一 library 内私有成员可直接访问。
part of 'mock_book_api.dart';

mixin MockBookApiSearchRss on MockBookApiStore implements BookApi {
  // ========== 搜索操作 ==========

  /// 解析本次搜索参与的书源集合（对齐 Rust `load_search_sources`）
  ///
  /// 仅在**已启用**书源中选取：`sourceUrls` 为 null/空 → 全部启用源；
  /// 非空 → 取与列表交集（禁用源 / 不存在源不参与，对齐 Rust 先
  /// `list_enabled_sources` 再过滤的口径）。
  List<BookSource> _selectMockSearchSources(List<String>? sourceUrls) {
    final enabled = _sources.where((s) => s.enabled).toList();
    if (sourceUrls == null || sourceUrls.isEmpty) return enabled;
    final wanted = sourceUrls.toSet();
    return enabled.where((s) => wanted.contains(s.bookSourceUrl)).toList();
  }

  @override
  Future<List<SearchResult>> searchBooks(
    String keyword, {
    List<String>? sourceUrls,
  }) async {
    // 对齐 Rust `search_books`：无可用书源（含 sourceUrls 均无效/被禁用）
    // 返回空列表（不抛错）；结果按选中书源轮转生成 5 条。
    final selected = _selectMockSearchSources(sourceUrls);
    if (selected.isEmpty) return const <SearchResult>[];
    return List.generate(5, (i) {
      final source = selected[i % selected.length];
      final srcName = source.bookSourceName;
      return SearchResult(
        sourceName: srcName,
        book: Book(
          bookUrl: 'mock://search/$keyword/$i',
          name: '$keyword 相关书籍${i + 1}',
          author: '作者${i + 1}',
          coverUrl:
              'https://www.biquge.com.cn/files/article/image/${i + 1}.jpg',
          intro: '这是搜索"$keyword"的第${i + 1}条结果简介。',
          latestChapterTitle: '最新章节',
          origin: source.bookSourceUrl,
          originName: srcName,
        ),
      );
    });
  }

  @override
  Future<SearchBook> preciseSearch(
    String name,
    String author, {
    List<String>? sourceUrls,
  }) async {
    return SearchBook(
      name: name,
      author: author,
      bookUrl: 'mock://precise/$name',
      origin: 'https://www.kaixin7days.com',
      originName: '消消乐听书',
    );
  }

  @override
  Future<List<Map<String, dynamic>>> searchMulti(
    String query, {
    List<String>? sourceUrls,
  }) async {
    const srcNames = ['消消乐听书', '笔趣阁', '起点中文网'];
    return List.generate(
      3,
      (i) => {
        'source': srcNames[i],
        'count': 5,
        'results': <Map<String, dynamic>>[],
      },
    );
  }

  /// Mock 搜索分页夹具：第 1/2 页有结果，第 3 页起为空（用于验证末页
  /// `has_more=false`；Rust 侧 `has_more` 为「本页任一已推送批次非空」的
  /// 累积值，见 `search.rs::run_multi_stream` 与契约 §2.4）。
  static const int _mockSearchMaxPage = 2;

  @override
  Stream<Map<String, dynamic>> searchMultiStream(
    String query, {
    List<String>? sourceUrls,
    int page = 1,
  }) async* {
    // 对齐 Rust `run_multi_stream`：书源加载为空时流直接结束（不推批次）；
    // sourceUrls 仅在启用书源内过滤（load_search_sources 语义）。
    final selected = _selectMockSearchSources(sourceUrls);
    if (selected.isEmpty) return;
    final pageNo = page < 1 ? 1 : page;
    final hasResults = pageNo <= _mockSearchMaxPage;
    final total = selected.length;
    var hasMoreAcc = false;
    for (var i = 0; i < total; i++) {
      // 模拟逐源完成的渐进推送
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final source = selected[i];
      final books = hasResults
          ? List.generate(
              2,
              (j) => {
                'origin': source.bookSourceUrl,
                'originName': source.bookSourceName,
                // 源级 BookType（对齐原版 getBookType：text=8/audio=32）
                'type': source.bookSourceType == 1 ? 32 : 8,
                'name': '$query 相关书籍${i * 2 + j + 1}',
                'author': '作者${i * 2 + j + 1}',
                'bookUrl': 'mock://search/$query/${i}_$j',
                'kind': source.bookSourceType == 1 ? '都市,轻松' : '玄幻,热血',
                'wordCount': '${(i * 2 + j + 1) * 12}万字',
                'latestChapterTitle': '最新章节',
                'intro': '渐进搜索“$query”的结果。',
                'coverUrl': null,
              },
            )
          : const <Map<String, dynamic>>[];
      // has_more 累积语义：任一已推送批次非空即 true（空页/全空批次恒 false）
      if (books.isNotEmpty) hasMoreAcc = true;
      yield {
        'source_index': i,
        'source_url': source.bookSourceUrl,
        'source_name': source.bookSourceName,
        'books': books,
        'error': null,
        'finished_count': i + 1,
        'total_count': total,
        'is_last': i == total - 1,
        'has_more': hasMoreAcc,
      };
    }
  }

  @override
  Future<void> cancelSearch() async {}

  // 批次B G-B-04：Mock 无真实并发调度，暂停/恢复为空操作（保持接口一致性）
  @override
  Future<void> pauseSearch() async {}

  @override
  Future<void> resumeSearch() async {}

  @override
  Future<List<Map<String, dynamic>>> searchSource(
    String bookName,
    String author, {
    List<String>? sourceUrls,
    bool loadInfo = false,
    bool loadToc = false,
    bool loadWordCount = false,
    bool forceRefresh = false,
  }) async {
    // forceRefresh 仅真实后端消费；Mock 忽略
    // ignore: unused_local_variable
    final _ = forceRefresh;
    const srcNames = ['消消乐听书', '笔趣阁', '起点中文网'];
    const srcUrls = [
      'https://www.kaixin7days.com',
      'https://www.biquge.com.cn',
      'https://www.qidian.com',
    ];
    // 对齐 Rust `SourceMatch` 的 snake_case 序列化（按 score 降序，Rust 侧已排序）
    final all = List.generate(
      3,
      (i) => {
        'source_url': srcUrls[i],
        'source_name': srcNames[i],
        'book_url': 'mock://switch/$bookName/$i',
        'book_name': bookName,
        'author': author,
        'latest_chapter': '最新章节${i + 1}',
        'word_count': '${100 + i * 50}万字',
        'score': 90.0 - i * 10,
      },
    );
    // [UI-fix v2.0.3 | 2026-08-06] 留项#12（Task #131）：模拟 sourceUrls 过滤语义，
    // 非空列表时仅返回指定书源的候选 — QoderCN
    if (sourceUrls != null && sourceUrls.isNotEmpty) {
      return all.where((m) => sourceUrls.contains(m['source_url'])).toList();
    }
    return all;
  }

  /// T6 Mock：模拟逐源完成的渐进推送（对齐 Rust `ChangeSourceBatch` 批次字段；
  /// `matches` 为累积候选全量快照——与 [searchSource] 同源数据按到达顺序累积）
  @override
  Stream<Map<String, dynamic>> searchSourceStream(
    String bookName,
    String author, {
    List<String>? sourceUrls,
    bool loadInfo = false,
    bool loadToc = false,
    bool loadWordCount = false,
    bool forceRefresh = false,
  }) async* {
    // forceRefresh 仅真实后端消费；Mock 忽略
    // ignore: unused_local_variable
    final _ = forceRefresh;
    const srcNames = ['消消乐听书', '笔趣阁', '起点中文网'];
    const srcUrls = [
      'https://www.kaixin7days.com',
      'https://www.biquge.com.cn',
      'https://www.qidian.com',
    ];
    // 与 searchSource 同源的候选全集（snake_case，score 降序）
    final all = List.generate(
      3,
      (i) => {
        'source_url': srcUrls[i],
        'source_name': srcNames[i],
        'book_url': 'mock://switch/$bookName/$i',
        'book_name': bookName,
        'author': author,
        'latest_chapter': '最新章节${i + 1}',
        'word_count': '${100 + i * 50}万字',
        'score': 90.0 - i * 10,
      },
    );
    // sourceUrls 过滤语义（与 searchSource 一致）
    final pool = (sourceUrls != null && sourceUrls.isNotEmpty)
        ? all.where((m) => sourceUrls.contains(m['source_url'])).toList()
        : all;
    if (pool.isEmpty) {
      yield {
        'source_index': 0,
        'source_url': '',
        'source_name': '',
        'error': null,
        'finished_count': 0,
        'total_count': 0,
        'is_last': true,
        'matches': <Map<String, dynamic>>[],
      };
      return;
    }
    // 模拟逐源完成：每轮追加一个候选（累积快照），末批 is_last
    var accumulated = <Map<String, dynamic>>[];
    for (var i = 0; i < pool.length; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      accumulated = [...accumulated, pool[i]];
      yield {
        'source_index': i,
        'source_url': pool[i]['source_url'],
        'source_name': pool[i]['source_name'],
        'error': null,
        'finished_count': i + 1,
        'total_count': pool.length,
        'is_last': i == pool.length - 1,
        'matches': accumulated,
      };
    }
  }

  @override
  Future<List<Map<String, dynamic>>> searchCover(String bookName) async {
    // 模拟网络延迟
    await Future<void>.delayed(const Duration(milliseconds: 300));
    // 按书名生成确定性候选封面（占位数据，字段对齐 Rust `CoverCandidate`）
    final base = bookName.hashCode.abs();
    return List.generate(
      5,
      (i) => {
        'url': 'https://picsum.photos/seed/${base + i}/240/320',
        'width': 240,
        'height': 320,
      },
    );
  }

  @override
  Future<String> switchSource(
    String bookUrl,
    String newSourceUrl,
    String newBookUrl,
  ) async {
    return newBookUrl;
  }

  /// 预拉缓存版 mock：命中语义无法在纯 mock 表达，直通 [switchSource]；
  /// 计数供单测断言「选中命中后不再触发第二次抓取」（call count）
  int prefetchApplyCallCount = 0;
  int cancelApplyCallCount = 0;

  @override
  Future<String> switchSourcePrefetch(
    String bookUrl,
    String newSourceUrl,
    String newBookUrl,
  ) async {
    prefetchApplyCallCount++;
    return switchSource(bookUrl, newSourceUrl, newBookUrl);
  }

  @override
  Future<void> cancelSwitchSourceApply() async {
    cancelApplyCallCount++;
  }

  final Map<String, int> _searchBookScores = {};

  @override
  Future<void> updateSearchBookScore(String bookUrl, int score) async {
    _searchBookScores[bookUrl] = score;
  }

  @override
  Future<void> deleteSearchBook(String bookUrl) async {
    _searchBookScores.remove(bookUrl);
  }

  // ========== RSS 源操作 ==========

  @override
  Future<List<RssSource>> getRssSources() async => List.from(_rssSources);

  @override
  Future<RssSource> addRssSource(RssSource source) async {
    _rssSources.add(source);
    return source;
  }

  @override
  Future<void> updateRssSource(RssSource source) async {
    // 对齐 rssUpdateSource FFI 语义：源不存在时报错（不再静默忽略） — QoderCN
    final idx = _rssSources.indexWhere((s) => s.sourceUrl == source.sourceUrl);
    if (idx < 0) {
      throw StateError(
        'updateRssSource: RSS 源不存在（sourceUrl=${source.sourceUrl}）',
      );
    }
    _rssSources[idx] = source;
  }

  @override
  Future<void> deleteRssSource(String sourceUrl) async {
    _rssSources.removeWhere((s) => s.sourceUrl == sourceUrl);
  }

  @override
  Future<void> enableRssSource(String sourceUrl) async {
    await rssSourceSetEnabled(sourceUrl, true);
  }

  @override
  Future<void> disableRssSource(String sourceUrl) async {
    await rssSourceSetEnabled(sourceUrl, false);
  }

  /// 设置 RSS 源启用状态（契约 §2.5）
  ///
  /// 源不存在返回 false（对齐 Rust 侧 `RssSourceRepository::set_enabled`
  /// 未命中行的语义），不抛错。
  @override
  Future<bool> rssSourceSetEnabled(String sourceUrl, bool enabled) async {
    final idx = _rssSources.indexWhere((s) => s.sourceUrl == sourceUrl);
    if (idx < 0) return false;
    _rssSources[idx] = _rssSources[idx].copyWith(enabled: enabled);
    return true;
  }

  @override
  Future<int> importRssSources(String jsonArray) async {
    final list = jsonDecode(jsonArray) as List<dynamic>;
    var count = 0;
    for (final item in list) {
      if (item is! Map) continue;
      await addRssSource(RssSource.fromJson(Map<String, dynamic>.from(item)));
      count++;
    }
    return count;
  }

  @override
  Future<String> exportRssSources() async =>
      jsonEncode(_rssSources.map((s) => s.toJson()).toList());

  @override
  Future<List<RssFeedArticle>> getRssArticles(String sourceUrl) async {
    // 每源 5 篇假文章
    return List.generate(5, (i) {
      return RssFeedArticle(
        title: '文章标题 ${i + 1} - ${sourceUrl.contains('1') ? '科技' : '文学'}',
        url: 'mock://rss/article/$sourceUrl/$i',
        description: '这是第${i + 1}篇文章的摘要描述。',
        pubDate: DateTime.now().subtract(Duration(days: i)).toIso8601String(),
        imageUrl: 'https://via.placeholder.com/300x150?text=Article${i + 1}',
        content: '<p>这是第${i + 1}篇文章的正文内容。</p>' * 5,
      );
    });
  }

  @override
  Future<void> rssClearArticles(String sourceUrl) async {
    // Mock：清空本地缓存（批15f 起有内存缓存，需同步清理）
    _clearMockRssArticles(sourceUrl);
  }

  /// Mock 本地文章缓存（对齐 Rust `rssArticles` 表；批15f 只读查询用）
  ///
  /// 按 origin 保存已刷新/已追加的列表项（同 link 同 sort 覆盖，模拟
  /// `INSERT OR REPLACE`），`rssListCachedArticles` 按 sort 过滤后返回。
  final Map<String, List<Map<String, dynamic>>> _mockRssArticles = {};

  /// 写入 Mock 缓存（同 link + sort 覆盖，模拟 DB 主键）
  void _cacheRssArticles(
    String sourceUrl,
    List<Map<String, dynamic>> articles,
  ) {
    final list = _mockRssArticles.putIfAbsent(sourceUrl, () => []);
    for (final article in articles) {
      final link = article['link'] as String? ?? '';
      final sort = article['sort'] as String? ?? '';
      final idx = list.indexWhere(
        (e) => e['link'] == link && (e['sort'] as String? ?? '') == sort,
      );
      if (idx >= 0) {
        list[idx] = article;
      } else {
        list.add(article);
      }
    }
    // order DESC：Mock 以写入顺序倒序近似（新刷新项在前）
    list.sort((a, b) {
      final aOrder = (a['order'] as num?)?.toInt() ?? 0;
      final bOrder = (b['order'] as num?)?.toInt() ?? 0;
      return bOrder.compareTo(aOrder);
    });
  }

  /// 清空 Mock 缓存（对应 rssClearArticles）
  void _clearMockRssArticles(String sourceUrl) =>
      _mockRssArticles.remove(sourceUrl);

  /// 解析 RSS 源分类列表（契约 §2.5 `rssSortUrls` 的内存实现）
  ///
  /// 仅做与 Rust 侧同口径的静态解析（`&&`/换行分段、`name::url`）；
  /// `@js:` / `<js>` 脚本形态在 Mock 无 JS 引擎，按求值失败回退
  /// `[{"name":"","url":sourceUrl}]`。
  ///
  /// [sortUrl] 非空时按覆盖值解析（批15f）：JSON `{name:url}` 展开
  /// （Dart `jsonDecode` 的 Map 保序）、非 JSON 单条、解析失败单条。
  @override
  Future<String> rssSortUrls(String sourceUrl, {String? sortUrl}) async {
    final override = (sortUrl ?? '').trim();
    if (override.isNotEmpty) {
      if (override.startsWith('{')) {
        try {
          final decoded = jsonDecode(override);
          if (decoded is Map<String, dynamic>) {
            final entries = [
              for (final entry in decoded.entries)
                {'name': entry.key, 'url': '${entry.value}'},
            ];
            if (entries.isNotEmpty) return jsonEncode(entries);
          }
          // 空对象：按 Rust 侧兜底源 URL（已登记差异）
          return jsonEncode([
            {'name': '', 'url': sourceUrl},
          ]);
        } catch (_) {
          // 形态不符 → 单条回退（对齐原版 catch 分支）
          return jsonEncode([
            {'name': '', 'url': override},
          ]);
        }
      }
      return jsonEncode([
        {'name': '', 'url': override},
      ]);
    }
    final idx = _rssSources.indexWhere((s) => s.sourceUrl == sourceUrl);
    final configured = idx < 0 ? null : _rssSources[idx].sortUrl;
    final entries = <Map<String, String>>[];
    if (configured != null &&
        !configured.startsWith('@js:') &&
        !configured.startsWith('<js>')) {
      for (final item in configured.split(RegExp(r'(?:&&|\r?\n)+'))) {
        final sep = item.indexOf('::');
        if (sep < 0) continue;
        final url = item.substring(sep + 2).trim();
        if (url.isEmpty) continue;
        entries.add({'name': item.substring(0, sep).trim(), 'url': url});
      }
    }
    if (entries.isEmpty) {
      entries.add({'name': '', 'url': sourceUrl});
    }
    return jsonEncode(entries);
  }

  /// 只读查询 Mock 缓存（契约 §2.5 `rssListCachedArticles`，批15f）
  ///
  /// [sortName] 的 `null` 与空串语义不同（批15f 审查 P1-2）：`null` 返回
  /// 该源全部分类；**空串是合法分类名（UI 默认分类），按 `sort == ''`
  /// 过滤**，不能当「全部分类」。
  @override
  Future<String> rssListCachedArticles(
    String sourceUrl, {
    String? sortName,
  }) async {
    final all = _mockRssArticles[sourceUrl] ?? const <Map<String, dynamic>>[];
    final rows = sortName == null
        ? all
        : all.where((e) => (e['sort'] as String? ?? '') == sortName).toList();
    return jsonEncode(rows);
  }

  /// 清除 RSS 源分类脚本求值缓存（Mock 无缓存，空实现）
  @override
  Future<void> rssClearSortCache(String sourceUrl) async {}

  /// 刷新 RSS 列表（Mock：按分类/关键词生成 5 篇假文章，恒有下一页）
  ///
  /// **联调注意（批15d 对齐）**：Mock 不执行 `sortUrl` 的 `@js:`/`<js>`
  /// 脚本，也不请求网络与读写分类缓存；但会按 `sortName` / `key` 生成
  /// 可区分的标题与链接，并给出 `nextUrl`/`hasMore=true`，使 UI 的
  /// 「切换分类 / 搜索 / 触底加载更多」链路可在 Mock 模式下走通。
  /// 真实 Rust 侧按 `AnalyzeUrl(sortUrl, page=1, key)` 请求并解析分类列表。
  @override
  Future<String> rssRefreshArticles(
    String sourceUrl,
    String sortName,
    String sortUrl, {
    String? key,
  }) async {
    // sortUrl 仅真实后端消费（Mock 无网络）；保留参数保持接口一致
    // ignore: unused_local_variable
    final _ = sortUrl;
    final keyword = (key ?? '').trim();
    final articles = _mockRssArticleMaps(sourceUrl, sortName, keyword, 1);
    _cacheRssArticles(sourceUrl, articles);
    return jsonEncode({
      'articles': articles,
      'nextUrl': 'mock://rss/$sourceUrl?page=2',
      'hasMore': true,
    });
  }

  /// 加载 RSS 下一页（Mock：第 2 页后判底）
  @override
  Future<String> rssLoadMoreArticles(
    String sourceUrl,
    String sortName,
    String nextUrl,
    int page, {
    String? key,
  }) async {
    final keyword = (key ?? '').trim();
    final pageNo = page < 1 ? 1 : page;
    final hasMore = pageNo < 2;
    final baseNext = nextUrl.trim().isEmpty
        ? 'mock://rss/next'
        : nextUrl.trim();
    final articles = _mockRssArticleMaps(sourceUrl, sortName, keyword, pageNo);
    _cacheRssArticles(sourceUrl, articles);
    return jsonEncode({
      'articles': articles,
      'nextUrl': hasMore ? '$baseNext&next=$pageNo' : null,
      'hasMore': hasMore,
    });
  }

  /// 构造 Mock RSS 列表项（字段对齐 Rust `RssArticleItem` camelCase）
  List<Map<String, dynamic>> _mockRssArticleMaps(
    String sourceUrl,
    String sortName,
    String keyword,
    int page,
  ) {
    final tag = keyword.isNotEmpty
        ? '搜索：$keyword'
        : (sortName.isNotEmpty ? sortName : '默认');
    return List.generate(5, (i) {
      final n = (page - 1) * 5 + i + 1;
      return <String, dynamic>{
        'title': '【$tag】文章标题 $n',
        'link':
            'mock://rss/article/${Uri.encodeComponent(sourceUrl)}/'
            '${Uri.encodeComponent(tag)}/$n',
        'description': '这是「$tag」第 $n 篇文章的摘要描述。',
        'pubDate': DateTime.now().subtract(Duration(days: n)).toIso8601String(),
        'image': 'https://via.placeholder.com/300x150?text=Article$n',
        'content': '<p>这是「$tag」第 $n 篇文章的正文内容。</p>' * 5,
        'origin': sourceUrl,
        'sort': sortName,
        'order': 1000 - n,
        'type': 0,
        'articleType': 0,
        'variable': null,
      };
    });
  }

  /// 拉取 RSS 文章正文（Mock：按 link 取假文章的 content/description）
  ///
  /// Mock 无网络与规则引擎，无法真实抓取正文：命中假文章链接时返回其
  /// `content`（缺失回退 `description`），否则返回空串（与 Rust 侧
  /// 「空正文 → 空串」的返回形态一致；不伪造正文，避免 UI 假数据）。
  @override
  Future<String> rssFetchContent(
    String sourceUrl,
    String link, {
    String? sort,
  }) async {
    final articles = await getRssArticles(sourceUrl);
    for (final article in articles) {
      if (article.url == link) {
        return article.content ?? article.description ?? '';
      }
    }
    return '';
  }

  /// RSS 阅读 WebView 宿主桥（Mock：无 WebView/Rust 引擎，返回未支持信封）
  ///
  /// 不伪造宿主调用结果，保持与 Rust 侧 `ok:false` 信封同形（契约 §2.5，批21a）。
  @override
  Future<String> rssWebViewHostCall(
    String sourceUrl,
    String method,
    String argsJson,
  ) async =>
      '{"ok":false,"value":null,"error":"Mock 不支持 RSS WebView 宿主桥调用"}';

  // ========== RSS 已读记录 ==========

  final Set<String> _rssReadLinks = {};
  final List<Map<String, dynamic>> _rssReadRecords = [];

  @override
  Future<void> rssMarkRead(
    String origin,
    String title, {
    String? link,
    int type = 0,
    String? sort,
    String? image,
    String? pubDate,
    int? durPos,
  }) async {
    if (link != null) _rssReadLinks.add(link);
    _rssReadRecords.insert(0, {
      'origin': origin,
      'title': title,
      'link': link,
      'read_time': DateTime.now().millisecondsSinceEpoch,
      'type': type,
      'sort': sort ?? '',
      'image': image,
      'pubDate': pubDate,
      'durPos': durPos ?? 0,
    });
  }

  @override
  Future<bool> rssIsRead(String link) async => _rssReadLinks.contains(link);

  @override
  Future<bool> rssIsReadByTitle(String origin, String title) async =>
      _rssReadRecords.any((r) => r['origin'] == origin && r['title'] == title);

  @override
  Future<void> rssClearReadRecords({String? origin}) async {
    final key = origin?.trim() ?? '';
    if (key.isEmpty) {
      _rssReadLinks.clear();
      _rssReadRecords.clear();
      return;
    }
    // 按源清空：仅移除该源的记录，link 索引按剩余记录重建
    _rssReadRecords.removeWhere((r) => r['origin'] == key);
    _rssReadLinks
      ..clear()
      ..addAll(
        _rssReadRecords
            .map((r) => r['link'])
            .whereType<String>()
            .where((l) => l.isNotEmpty),
      );
  }

  @override
  Future<int> rssReadRecordCount() async => _rssReadRecords.length;

  @override
  Future<List<Map<String, dynamic>>> rssListReadRecords([int? limit]) async {
    final l = limit ?? 100;
    return _rssReadRecords.take(l).toList();
  }

  @override
  Future<List<Map<String, dynamic>>> rssListReadRecordsByOrigin(
    String origin, [
    int? limit,
  ]) async {
    final l = limit ?? 100;
    return _rssReadRecords.where((r) => r['origin'] == origin).take(l).toList();
  }

  // ========== 本地书籍操作 ==========

  @override
  Future<Book> importLocalBook(String filePath) async {
    await _ensureBooksLoaded();
    // [cbz 批 C | 2026-10-03] 与 Rust `import_local_book` 对齐：`.cbz` 图片
    // 漫画包额外带 image(64) 媒体位（LOCAL|image=0x1040），其余本地格式仅
    // LOCAL；位域语义见 BookType（book.dart），勿用 == 单值比较。
    final isCbz = filePath.toLowerCase().endsWith('.cbz');
    final book = Book(
      bookUrl: 'file://$filePath',
      name: filePath
          .split(RegExp(r'[/\\]'))
          .last
          .replaceAll(RegExp(r'\.\w+$'), ''),
      author: '本地导入',
      bookType: isCbz ? BookType.local | BookType.image : BookType.local,
    );
    _books.add(book);
    return book;
  }

  @override
  Future<List<Map<String, dynamic>>> scanLocalBooks(String dirPath) async {
    return [
      {
        'path': '$dirPath/book1.txt',
        'name': 'book1.txt',
        'size': 102400,
        'lastModified': DateTime.now().toIso8601String(),
      },
      {
        'path': '$dirPath/book2.epub',
        'name': 'book2.epub',
        'size': 2048000,
        'lastModified': DateTime.now().toIso8601String(),
      },
    ];
  }

  @override
  Future<String> detectFormat(String filePath) async {
    if (filePath.endsWith('.epub')) return 'epub';
    if (filePath.endsWith('.pdf')) return 'pdf';
    return 'txt';
  }

  @override
  Future<String> parseMetadata(String filePath) async {
    return jsonEncode({'title': '未知书籍', 'author': '未知作者', 'format': 'txt'});
  }

  // ========== 本地 TXT 全文搜索（Task #98 缺口#4，加法式新增） ==========

  /// 构造 Mock 搜索结果（字段结构对齐 Rust TxtSearchResult）
  List<Map<String, dynamic>> _mockTxtSearchResults(String query) {
    return [
      {
        'chapter_index': 0,
        'chapter_title': '第一章 测试章节',
        'char_offset': 42,
        'matched_text': query,
        'context': '……这是包含 $query 的上下文摘要……',
        'context_match_start': 6,
        'context_match_end': 6 + query.length,
      },
      {
        'chapter_index': 1,
        'chapter_title': '第二章 后续发展',
        'char_offset': 108,
        'matched_text': query,
        'context': '……另一处包含 $query 的正文片段……',
        'context_match_start': 8,
        'context_match_end': 8 + query.length,
      },
    ];
  }

  @override
  Future<List<Map<String, dynamic>>> txtSearch(
    String path,
    String query, {
    bool caseSensitive = false,
    int maxResults = 500,
  }) async {
    if (query.isEmpty) return [];
    return _mockTxtSearchResults(query);
  }

  @override
  Future<List<Map<String, dynamic>>> txtSearchRegex(
    String path,
    String pattern, {
    bool caseSensitive = false,
    int maxResults = 500,
  }) async {
    if (pattern.isEmpty) return [];
    return _mockTxtSearchResults(pattern);
  }

  @override
  Future<List<Map<String, dynamic>>> txtSearchInChapter(
    String path,
    String query,
    int chapterIndex, {
    bool caseSensitive = false,
    int maxResults = 50,
  }) async {
    if (query.isEmpty) return [];
    return _mockTxtSearchResults(
      query,
    ).where((r) => r['chapter_index'] == chapterIndex).toList();
  }

  @override
  Future<int> txtSearchCount(
    String path,
    String query, {
    bool caseSensitive = false,
  }) async {
    if (query.isEmpty) return 0;
    return 2;
  }
}
