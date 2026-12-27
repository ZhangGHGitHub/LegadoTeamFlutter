// mock_book_api.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// 本文件承载 MockBookApiSources mixin：书架 / 书源 / 校验 / 登录 / 验证码。
// MockBookApi 经 with 组合各 mixin（成员合集实现 BookApi）；
// 内存存储字段来自 MockBookApiStore（on 约束），同一 library 内私有成员可直接访问。
part of 'mock_book_api.dart';

mixin MockBookApiSources on MockBookApiStore implements BookApi {
  // ========== 书架操作 ==========

  @override
  Future<List<Book>> getBooks() async {
    await _ensureBooksLoaded();
    return List.from(_books);
  }

  @override
  Future<Book> addBook(Book book) async {
    await _ensureBooksLoaded();
    _books.add(book);
    // [步骤 5 第二轮 | 契约 §2.2/§2.58] 按标签分组规则自动归组（Rust 在写入
    // 前计算并并入 group；只加组不摘手动分组、非法规则单条跳过、计算失败
    // 本次添加失败——Mock 归组主体不抛错，见 _mockApplyTagGroupRules）。
    // 返回落库实例（含规则组位），调用方直接消费最新 group。
    await _mockApplyTagGroupRules(book.bookUrl);
    final idx = _books.lastIndexWhere((b) => b.bookUrl == book.bookUrl);
    return idx >= 0 ? _books[idx] : book;
  }

  /// 更新书籍信息（批5 对齐 Rust `bookshelf::update_book`）
  ///
  /// - 库中不存在时按 Rust `BookRepository::update` 的 upsert 语义插入；
  /// - 存在时按 `merge_protected_columns` 保护书源字段 / 本地 TXT `tocUrl` /
  ///   目录派生字段，并按 `BookRepository::update` 的 SQL 列集保留 4 个
  ///   阅读进度列（`durChapterTitle/Index/Pos/Time` 不由整书快照写回）；
  /// - `group` 为受保护列（[2026-12-27 收敛]，对齐 Rust
  ///   `protect_group=true`）：整书更新时以内存书既有分组为准，入参
  ///   `group` 被忽略（规则归组仍由 `_mockApplyTagGroupRules` 并入）；
  ///   `addBook` 不启用该保护（新加入的书分组按传入对象保存）；
  /// - `disableReadRecord` 在 Dart 模型层无法区分「缺键」与显式 `false`：
  ///   入参为 `false` 而库内为 `true` 时按缺键处理保留 `true`（见文件头
  ///   已知偏差清单）。
  ///
  /// [步骤 5 第二轮 | 契约 §2.2/§2.58] 写入后按标签分组规则自动归组（Rust
  /// 在写入前计算并并入 group；只加组不摘手动分组、非法规则单条跳过、计算
  /// 失败本次保存失败——Mock 归组主体不抛错，见 `_mockApplyTagGroupRules`）。
  @override
  Future<void> updateBook(Book book) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == book.bookUrl);
    if (idx < 0) {
      _books.add(book);
    } else {
      _books[idx] = _mergeProtectedBookFields(_books[idx], book);
    }
    await _mockApplyTagGroupRules(book.bookUrl);
  }

  /// 整书快照写的受保护列合并（对齐 Rust `merge_protected_columns`）
  ///
  /// 1. `origin` / `originName` / `originBookUrl`：库内非空值优先（唯一例外：
  ///    入参为 WebDAV origin 且库内为本地/WebDAV 存储时允许覆盖，对齐
  ///    Rust 远程书库导入例外）；
  /// 2. 本地 TXT 的 `tocUrl`：库内值优先（含空串，整书更新不写该列）；
  ///    其它书库内非空优先、空则用入参补齐；
  /// 3. 目录派生字段 `totalChapterNum` / `latestChapterTitle` /
  ///    `latestChapterTime`：一律取库内值；
  /// 4. 阅读进度列 `durChapterTitle` / `durChapterIndex` / `durChapterPos` /
  ///    `durChapterTime`：Rust `BookRepository::update` 结构性排除，保持库内值；
  /// 5. 分组掩码 `group`（[2026-12-27 收敛]，仅 updateBook 路径，对齐 Rust
  ///    `merge_protected_columns` 的 `protect_group=true`）：以内存书既有值
  ///    为准，入参被忽略（用户手动分组不得被陈旧快照回退；规则归组由
  ///    `_mockApplyTagGroupRules` 在写入后并入，只加不摘）。
  Book _mergeProtectedBookFields(Book existing, Book incoming) {
    final existingOrigin = existing.origin.trim();
    final incomingIsWebdav = BookType.isWebDavOrigin(incoming.origin.trim());
    final existingIsStorage =
        existingOrigin == BookType.localTag ||
        BookType.isWebDavOrigin(existingOrigin);
    final allowWebdavRewrite = incomingIsWebdav && existingIsStorage;

    var merged = incoming;
    if (existingOrigin.isNotEmpty && !allowWebdavRewrite) {
      merged = merged.copyWith(origin: existing.origin);
    }
    if (existing.originName.trim().isNotEmpty) {
      merged = merged.copyWith(originName: existing.originName);
    }
    if (isLocalTxtBook(existing)) {
      merged = merged.copyWith(tocUrl: existing.tocUrl);
    } else if (existing.tocUrl.trim().isNotEmpty) {
      merged = merged.copyWith(tocUrl: existing.tocUrl);
    }
    if (existing.originBookUrl.trim().isNotEmpty) {
      merged = merged.copyWith(originBookUrl: existing.originBookUrl);
    }
    merged = merged.copyWith(
      totalChapterNum: existing.totalChapterNum,
      latestChapterTitle: existing.latestChapterTitle,
      latestChapterTime: existing.latestChapterTime,
      // 进度列：Rust update SQL 不 SET 这 4 列，整书快照不得回退进度
      durChapterTitle: existing.durChapterTitle,
      durChapterIndex: existing.durChapterIndex,
      durChapterPos: existing.durChapterPos,
      durChapterTime: existing.durChapterTime,
    );
    // Dart Book 模型无法表达「disableReadRecord 缺键」；入参 false 且库内
    // true 时按缺键合并保留库内值（对齐 merge_missing_user_switches）。
    if (existing.disableReadRecord && !incoming.disableReadRecord) {
      merged = merged.copyWith(disableReadRecord: true);
    }
    // [2026-12-27 分组受保护列收敛] group 以内存书既有值为准（对齐 Rust
    // merge_protected_columns 的 protect_group=true）：入参 group 被忽略，
    // 规则归组由 _mockApplyTagGroupRules 在写入后并入（只加不摘）。
    merged = merged.copyWith(group: existing.group);
    return merged;
  }

  /// 单键更新内存书的 `readConfig`（契约 §2.2，批32）
  ///
  /// 与真实实现的**语义偏差（批32b P3-4 登记，UI 测试不得依赖）**：
  /// 1. Mock 无原始 JSON 层，只能更新 Dart 已建模字段；未建模键
  ///    （`useGlobalAudioSkip`/`tocExpanded`/`manualReplaceRuleIds`）在 Mock
  ///    中不可见，真实实现的「DB 侧合并保留」无法在此复现（UI 测试如需验证
  ///    保留语义，应在测试内自建原始 JSON 替身，见
  ///    `test/widget/toc_persistence_writeback_test.dart`）。
  /// 2. 未知键在 Mock 为 no-op；真实实现会把任意键写入 readConfig（仅对
  ///    已建模键做类型校验）。
  /// 3. 已建模 bool 键收到非 bool 值时 Mock 按 `value == true` 强转；真实实现
  ///    在 DB 侧反序列化校验后**拒绝写入**并报「值类型不符」。
  /// 书籍不存在 / 键名为空白 / `valueJson` 非法与真实实现同口径抛错。
  @override
  Future<void> updateReadConfigField(
    String bookUrl,
    String key,
    String valueJson,
  ) async {
    await _ensureBooksLoaded();
    if (key.trim().isEmpty) {
      throw ArgumentError.value(key, 'key', 'readConfig 键名不能为空');
    }
    final Object? value;
    try {
      value = jsonDecode(valueJson);
    } catch (e) {
      throw FormatException('readConfig 值 JSON 解析失败: $e');
    }
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx < 0) {
      throw StateError('书籍不存在: $bookUrl');
    }
    final cfg = _books[idx].readConfig ?? const ReadConfig();
    final next = switch (key.trim()) {
      'reverseToc' => cfg.copyWith(reverseToc: value == true),
      'reverseTocDisplay' => cfg.copyWith(reverseTocDisplay: value == true),
      'reSegment' => cfg.copyWith(reSegment: value == true),
      'useReplaceRule' => cfg.copyWith(useReplaceRule: value == true),
      'splitLongChapter' => cfg.copyWith(splitLongChapter: value == true),
      'playMode' => cfg.copyWith(
        playMode: value is int ? value : int.tryParse('$value') ?? 0,
      ),
      _ => cfg,
    };
    _books[idx] = _books[idx].copyWith(readConfig: next);
  }

  /// 注入「用阅读打开」导入副本目录（契约 §2.2 `setImportCopyDir`，
  /// 步骤 5 第二轮 C）。Mock 不接触真实磁盘文件与删除源文件流程，
  /// 本方法为 no-op，仅保留契约形态（UI 测试不得依赖其副作用）。
  @override
  Future<void> setImportCopyDir(String dir) async {}

  @override
  Future<void> deleteBook(String bookUrl) async {
    await _ensureBooksLoaded();
    _books.removeWhere((b) => b.bookUrl == bookUrl);
  }

  /// 批量删除（批35）：Mock 不接触真实磁盘文件，`deleteOriginal` 仅保留
  /// 契约形态；[批35b P3-5] 按删除前是否在架返回实际删除数/已不存在数。
  @override
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  }) async {
    await _ensureBooksLoaded();
    final existing = bookUrls
        .where((url) => _books.any((b) => b.bookUrl == url))
        .toList();
    _books.removeWhere((b) => bookUrls.contains(b.bookUrl));
    return DeleteBooksResult(
      deleted: existing.length,
      missing: bookUrls.length - existing.length,
    );
  }

  /// 书籍级阅读记录开关（批35）：单书字段切换，书籍不存在抛错（对齐 Rust）。
  @override
  Future<Book> setReadRecordDisabled(String bookUrl, bool disabled) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx < 0) {
      throw StateError('书籍不存在: $bookUrl');
    }
    final updated = _books[idx].copyWith(disableReadRecord: disabled);
    _books[idx] = updated;
    return updated;
  }

  /// 设置本地书编码（批37b P1-1）：Mock 仅更新内存书籍字段。
  ///
  /// 语义偏差：不做 `encoding_rs` 编码名校验/归一化（Rust 侧负责），
  /// 也不清本地 TXT 目录（Mock 无真实文件解析）。
  @override
  Future<Book> setBookCharset(String bookUrl, String charset) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx < 0) {
      throw StateError('书籍不存在: $bookUrl');
    }
    final trimmed = charset.trim();
    if (trimmed.isEmpty) {
      throw StateError('编码不能为空');
    }
    final updated = _books[idx].copyWith(charset: trimmed);
    _books[idx] = updated;
    return updated;
  }

  /// 设置本地 TXT 目录规则（批43）：Mock 更新内存 `tocUrl` 并清空章节缓存。
  ///
  /// 语义偏差：不做正则试编译（Rust 侧 `fancy-regex` 负责）与非 TXT 拒绝；
  /// 只保留「规则串/replacement 拼成原版 tocUrl + 下次重解析」的形状。
  @override
  Future<Book> setBookTocRule(String bookUrl, String? ruleJson) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx < 0) {
      throw StateError('书籍不存在: $bookUrl');
    }
    final raw = ruleJson?.trim() ?? '';
    String stored;
    if (raw.isEmpty) {
      stored = '';
    } else if (raw.startsWith('{')) {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('目录规则 JSON 非法');
      }
      final rule = (decoded['rule'] as String? ?? '').trim();
      if (rule.isEmpty) {
        throw const FormatException('目录规则不能为空');
      }
      final replacement = decoded['replacement'] as String? ?? '';
      stored = '$rule$kTxtTocRuleSeparator$replacement';
    } else {
      stored = raw;
    }
    final updated = _books[idx].copyWith(tocUrl: stored);
    _books[idx] = updated;
    _chaptersCache.remove(bookUrl);
    return updated;
  }

  @override
  Future<Book?> getBook(String bookUrl) async {
    await _ensureBooksLoaded();
    try {
      return _books.firstWhere((b) => b.bookUrl == bookUrl);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> topBook(String bookUrl) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx >= 0) _books[idx] = _books[idx].copyWith(order: -1);
  }

  @override
  Future<void> unTopBook(String bookUrl) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx >= 0) _books[idx] = _books[idx].copyWith(order: 0);
  }

  /// 设置书籍分组（契约 §2.2 `setBookGroup`，分组变更的唯一写入口）
  ///
  /// [2026-12-27 分组受保护列收敛] 对齐 Rust `bookshelf::set_book_group`：
  /// 替换语义（直接写入传入掩码，不并规则位——规则位由下一次
  /// updateBook/refreshToc 归组补回）；书籍不存在抛错（fail-closed，与
  /// Rust 同口径；此前「书不在库则静默返回」的 Mock 行为取消）。
  @override
  Future<void> setBookGroup(String bookUrl, int groupId) async {
    await _ensureBooksLoaded();
    final idx = _books.indexWhere((b) => b.bookUrl == bookUrl);
    if (idx < 0) {
      throw StateError('书籍不存在: $bookUrl');
    }
    _books[idx] = _books[idx].copyWith(group: groupId);
  }

  /// 批量导入书籍（批5 对齐 Rust `RoomImporter::import_books`）
  ///
  /// 解析 JSON 数组并真实写入内存书架：按 `bookUrl` upsert（已存在则更新
  /// 且保留 4 个阅读进度列，对齐 `BookRepository::insert → update`）；
  /// 非法 JSON / 非数组 / 条目非对象抛错；返回成功导入条数。
  @override
  Future<int> importBooks(String jsonArray) async {
    await _ensureBooksLoaded();
    final decoded = jsonDecode(jsonArray);
    if (decoded is! List) {
      throw const FormatException('书籍导入数据须为 JSON 数组');
    }
    var count = 0;
    for (final item in decoded) {
      if (item is! Map) {
        throw const FormatException('书籍条目不是 JSON 对象');
      }
      final map = Map<String, dynamic>.from(item);
      _normalizeImportedReadConfig(map);
      final book = Book.fromJson(map);
      final idx = _books.indexWhere((b) => b.bookUrl == book.bookUrl);
      if (idx >= 0) {
        final existing = _books[idx];
        _books[idx] = book.copyWith(
          durChapterTitle: existing.durChapterTitle,
          durChapterIndex: existing.durChapterIndex,
          durChapterPos: existing.durChapterPos,
          durChapterTime: existing.durChapterTime,
        );
      } else {
        _books.add(book);
      }
      count++;
    }
    return count;
  }

  /// 导入 JSON 的 `readConfig` 双形态归一（对齐 Rust `normalize_dual_form`）
  ///
  /// 原版/本仓导出既有嵌套对象形态也有旧字符串形态；`Book.fromJson` 只接受
  /// 对象，字符串形态先解码为对象，空串/非法值按缺失处理。
  void _normalizeImportedReadConfig(Map<String, dynamic> map) {
    final raw = map['readConfig'];
    if (raw is! String) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      map.remove('readConfig');
      return;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        map['readConfig'] = Map<String, dynamic>.from(decoded);
      } else {
        map.remove('readConfig');
      }
    } on FormatException {
      map.remove('readConfig');
    }
  }

  @override
  Future<void> reorderBooks(List<Map<String, dynamic>> orders) async {
    await _ensureBooksLoaded();
    for (final item in orders) {
      final url = item['bookUrl'] as String?;
      final order = item['order'] as int?;
      if (url == null || order == null) continue;
      final idx = _books.indexWhere((b) => b.bookUrl == url);
      if (idx >= 0) _books[idx] = _books[idx].copyWith(order: order);
    }
    _books.sort((a, b) => a.order.compareTo(b.order));
  }

  // ========== 书源操作 ==========

  @override
  Future<List<BookSource>> getBookSources() async => List.from(_sources);

  @override
  Future<List<BookSource>> getEnabledBookSources() async =>
      _sources.where((s) => s.enabled).toList();

  @override
  Future<BookSource> addBookSource(BookSource source) async {
    _sources.add(source);
    return source;
  }

  @override
  Future<void> updateBookSource(BookSource source) async {
    final idx = _sources.indexWhere(
      (s) => s.bookSourceUrl == source.bookSourceUrl,
    );
    if (idx >= 0) _sources[idx] = source;
  }

  /// 设置书源自定义变量（契约 §2.3，台账 §5.11-3，Task #63 冻结 / #64-65 实现）
  ///
  /// Mock：短延迟模拟 FFI 往返；命中内存书源时同步回写 variable 字段
  /// （空串=清除，对齐 Rust 单列 UPDATE 语义）；书源不存在时抛错，
  /// 对齐 Rust Internal 语义（评审 S1） — Qoder
  @override
  Future<void> setSourceVariable(String sourceUrl, String variable) async {
    await Future.delayed(const Duration(milliseconds: 50));
    final idx = _sources.indexWhere((s) => s.bookSourceUrl == sourceUrl);
    if (idx < 0) {
      throw Exception('书源不存在: $sourceUrl');
    }
    _sources[idx] = _sources[idx].copyWith(variable: variable);
  }

  /// Mock：短延迟；无真实 Cookie 存储，调用即成功（对齐 void 语义）
  @override
  Future<void> clearCookie(String url) async {
    await Future.delayed(const Duration(milliseconds: 30));
    if (url.trim().isEmpty) {
      throw Exception('url 不能为空');
    }
  }

  @override
  Future<bool> looksLikeCurl(String text) async {
    await Future.delayed(const Duration(milliseconds: 10));
    final t = text.trimLeft().toLowerCase();
    return t == 'curl' ||
        t.startsWith('curl ') ||
        t.startsWith('curl.exe') ||
        t.startsWith('curl\t');
  }

  @override
  Future<String> curlToAnalyzeUrl(String text) async {
    await Future.delayed(const Duration(milliseconds: 10));
    final trimmed = text.trim();
    if (trimmed.isEmpty) throw Exception('[CURL_EMPTY_INPUT]');
    // Mock：仅支持最简 `curl <url>` / `curl -L <url>`
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.isEmpty || !parts.first.toLowerCase().startsWith('curl')) {
      throw Exception('[CURL_INVALID]');
    }
    String? url;
    var follow = false;
    for (final p in parts.skip(1)) {
      if (p == '-L' || p == '--location') {
        follow = true;
        continue;
      }
      if (p.startsWith('-')) continue;
      url = p.replaceAll("'", '').replaceAll('"', '');
      break;
    }
    if (url == null || url.isEmpty) throw Exception('[CURL_MISSING_URL]');
    if (follow) return url;
    return '$url,{"followRedirects":false}';
  }

  @override
  Future<String> analyzeUrlToCurl(String text) async {
    await Future.delayed(const Duration(milliseconds: 10));
    final trimmed = text.trim();
    if (trimmed.isEmpty) throw Exception('[CURL_EMPTY_INPUT]');
    final comma = RegExp(r'\s*,\s*\{').firstMatch(trimmed);
    final url = (comma == null ? trimmed : trimmed.substring(0, comma.start))
        .trim();
    if (url.isEmpty) throw Exception('[CURL_MISSING_URL]');
    var follow = true;
    if (comma != null) {
      final opt = trimmed.substring(comma.start);
      if (opt.contains('"followRedirects":false')) follow = false;
    }
    final quoted = url.contains('?') || url.contains(' ') ? "'$url'" : url;
    return follow ? 'curl -g -L $quoted' : 'curl -g $quoted';
  }

  @override
  Future<void> deleteBookSource(String sourceUrl) async {
    _sources.removeWhere((s) => s.bookSourceUrl == sourceUrl);
  }

  @override
  Future<void> enableBookSource(String sourceUrl) async {
    final idx = _sources.indexWhere((s) => s.bookSourceUrl == sourceUrl);
    if (idx >= 0) _sources[idx] = _sources[idx].copyWith(enabled: true);
  }

  @override
  Future<void> disableBookSource(String sourceUrl) async {
    final idx = _sources.indexWhere((s) => s.bookSourceUrl == sourceUrl);
    if (idx >= 0) _sources[idx] = _sources[idx].copyWith(enabled: false);
  }

  @override
  Future<int> importBookSources(String jsonArray) async {
    final list = jsonDecode(jsonArray) as List<dynamic>;
    return list.length;
  }

  @override
  Future<String> exportBookSources() async =>
      jsonEncode(_sources.map((s) => s.toJson()).toList());

  @override
  Future<void> sortBookSources(int sortKey, bool ascending) async {
    _configs['source_sort_key'] = sortKey.toString();
    _configs['source_sort_ascending'] = ascending.toString();
  }

  @override
  Future<String> extractJsSource(String content) async {
    // Mock 占位：返回基于脚本内容的假书源 JSON
    return jsonEncode({
      'bookSourceUrl': 'mock://js-source',
      'bookSourceName': 'Mock JS 书源',
      'bookSourceType': 0,
      'enabled': true,
      'mainJs': content,
    });
  }

  @override
  Future<String> checkJsSourceSyntax(String content) async {
    // Mock 占位：非空即视为语法合法
    return jsonEncode({
      'valid': content.trim().isNotEmpty,
      'message': content.trim().isNotEmpty ? 'Mock 语法检查通过' : 'JS源内容为空',
      'line': null,
    });
  }

  @override
  Future<String> stampJsSourceLastUpdateTime(String content, int stamp) async {
    // Mock 占位：原样返回（不模拟写回）
    return content;
  }

  // ========== 书源校验（Task #87） ==========

  /// 构造 Mock 的 CheckResult（四步全部通过，无失效分组/验证码/重定向）
  Map<String, dynamic> _mockCheckResult(String sourceUrl) => {
    'source_url': sourceUrl,
    'search_ok': true,
    'toc_ok': true,
    'content_ok': true,
    'search_error': null,
    'toc_error': null,
    'content_error': null,
    'total_time_ms': 321,
    'invalid_groups': const <String>[],
    'captcha': {
      'detected': false,
      'captcha_type': null,
      'matched_keyword': null,
    },
    'redirect': null,
  };

  @override
  Future<Map<String, dynamic>> checkSource(
    String sourceJson, {
    String? configJson,
  }) async {
    // Mock 占位：模拟校验耗时后返回全部通过
    await Future.delayed(const Duration(milliseconds: 300));
    final dynamic decoded = jsonDecode(sourceJson);
    final url = decoded is Map<String, dynamic>
        ? (decoded['bookSourceUrl'] ?? '') as String
        : '';
    return _mockCheckResult(url);
  }

  @override
  Stream<Map<String, dynamic>> checkSourcesStream(
    List<String> sourceUrls, {
    String? configJson,
  }) async* {
    // Mock 占位：逐个推送全部通过的进度（空列表校验全部 mock 书源）
    final urls = sourceUrls.isEmpty
        ? _sources.map((s) => s.bookSourceUrl).toList()
        : sourceUrls;
    final total = urls.length;
    for (var i = 0; i < total; i++) {
      await Future.delayed(const Duration(milliseconds: 200));
      final matches = _sources
          .where((s) => s.bookSourceUrl == urls[i])
          .toList();
      final name = matches.isEmpty ? urls[i] : matches.first.bookSourceName;
      yield {
        'index': i,
        'total': total,
        'is_last': i == total - 1,
        'source_name': name,
        'result': _mockCheckResult(urls[i]),
      };
    }
  }

  @override
  Future<void> cancelCheckSources() async {
    // Mock 占位：无后台任务，无需取消
  }

  // ========== 书源登录 V2 动态状态协议（上游 #402/#488） — QoderCN ==========

  @override
  Future<bool> isLoginUiV2(String sourceJson) async => false;

  @override
  Future<String> loginUiV2(String sourceJson, String stateJson) async =>
      '{"rows":[]}';

  @override
  Future<String> loginActionV2(String sourceJson, String userInputJson) async =>
      '{"close":true}';

  @override
  Future<void> putLoginInfo(String sourceUrl, String infoJson) async {
    // Mock：内存态保存，供 USE_MOCK 开发模式联调
    _mockLoginInfo[sourceUrl] = infoJson;
  }

  @override
  Future<void> putLoginHeader(String sourceUrl, String headerJson) async {
    _mockLoginHeader[sourceUrl] = headerJson;
  }

  @override
  Future<String> getLoginInfo(String sourceUrl) async =>
      _mockLoginInfo[sourceUrl] ?? '';

  @override
  Future<String> getLoginHeader(String sourceUrl) async =>
      _mockLoginHeader[sourceUrl] ?? '';

  // ========== 验证码交互通道（Task #90） ==========

  @override
  Stream<Map<String, dynamic>> verificationRequestStream() async* {
    // Mock 占位：无 JS 引擎，不会产生验证码请求
  }

  @override
  Future<bool> submitVerificationResult(String key, String code) async {
    // Mock 占位：无进行中的请求，返回未命中
    return false;
  }

  @override
  Future<bool> cancelVerificationRequest(String key) async {
    // Mock 占位：无进行中的请求，返回未命中
    return false;
  }

  @override
  Stream<Map<String, dynamic>> webviewRequestStream() async* {
    // Mock 占位：无真实 WebView 通道
  }

  @override
  Future<bool> submitWebviewResult(String key, String result) async => false;

  @override
  Future<bool> submitWebviewResultWithCookies(
    String key,
    String result,
    String cookiesJson,
  ) async => false;

  @override
  Future<bool> cancelWebviewRequest(String key) async => false;
}
