// rust_api.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// 本文件承载 RustApiReaderData mixin：书签 / 替换规则 / 阅读器 / 配置 / 词典 / 日志 / 备份 / 阅读记录。
// RustApi 经 with 组合各 mixin（成员合集实现 BookApi）；
// 解码辅助来自 RustApiDecode（on 约束），同一 library 内私有成员可直接访问。
part of 'rust_api.dart';

mixin RustApiReaderData on RustApiDecode implements BookApi {
  // ========== 书签操作 ==========

  /// 获取某本书的所有书签
  @override
  Future<List<Bookmark>> getBookmarks(String bookName) async {
    final json = await bridge.bookmarkGetAll(bookName: bookName);
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 按书名+作者获取某本书的所有书签（契约 §2.7，台账 §5.14-2，Task #65）
  ///
  /// get_bookmarks_by_book FFI 返回裸 JSON Array，解析方式同
  /// [getBookmarks]（bookmark_get_all）— Qoder
  @override
  Future<List<Bookmark>> getBookmarksByBook(
    String bookName,
    String bookAuthor,
  ) async {
    final json = await bridge.getBookmarksByBook(
      bookName: bookName,
      bookAuthor: bookAuthor,
    );
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 获取所有书签
  @override
  Future<List<Bookmark>> getAllBookmarks() async {
    final json = await bridge.bookmarkList();
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 添加书签
  @override
  Future<Bookmark> addBookmark(Bookmark bookmark) async {
    final id = await bridge.bookmarkAdd(
      bookName: bookmark.bookName,
      bookAuthor: bookmark.bookAuthor,
      chapterIndex: bookmark.chapterIndex,
      chapterPos: bookmark.chapterPos,
      chapterName: bookmark.chapterName,
      bookText: bookmark.bookText,
      content: bookmark.content,
    );
    return bookmark.copyWith(id: id);
  }

  /// 更新书签（删除后重新添加）
  @override
  Future<void> updateBookmark(Bookmark bookmark) async {
    await bridge.bookmarkDelete(bookmarkId: bookmark.id);
    await bridge.bookmarkAdd(
      bookName: bookmark.bookName,
      bookAuthor: bookmark.bookAuthor,
      chapterIndex: bookmark.chapterIndex,
      chapterPos: bookmark.chapterPos,
      chapterName: bookmark.chapterName,
      bookText: bookmark.bookText,
      content: bookmark.content,
    );
  }

  /// 删除书签
  @override
  Future<void> deleteBookmark(int id) => bridge.bookmarkDelete(bookmarkId: id);

  /// 搜索书签
  @override
  Future<List<Bookmark>> searchBookmarks(String keyword) async {
    final json = await bridge.bookmarkSearch(keyword: keyword);
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => Bookmark.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ========== 替换规则操作 ==========

  /// 获取所有替换规则
  @override
  Future<List<ReplaceRule>> getReplaceRules() async {
    final json = await bridge.replaceRuleList();
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => ReplaceRule.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 获取启用的替换规则
  @override
  Future<List<ReplaceRule>> getEnabledReplaceRules() async {
    final json = await bridge.replaceRuleEnabled();
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => ReplaceRule.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 添加替换规则
  ///
  /// [A3 写链路补齐 | 2026-09-11] FFI 加法式扩参后，分组/作用范围
  /// （标题·正文·书源作用域）/排除范围/超时随对象全字段落库
  /// （缺省语义由 Rust 侧兜底：group=null、scopeTitle=false、
  /// scopeContent=true、scopeSource=false、excludeScope=null、
  /// timeoutMillisecond=3000）。
  @override
  Future<ReplaceRule> addReplaceRule(ReplaceRule rule) async {
    final id = await bridge.replaceRuleAdd(
      name: rule.name,
      pattern: rule.pattern,
      replacement: rule.replacement,
      isRegex: rule.isRegex,
      scope: rule.scope ?? '',
      group: rule.group,
      scopeTitle: rule.scopeTitle,
      scopeContent: rule.scopeContent,
      excludeScope: rule.excludeScope,
      timeoutMillisecond: rule.timeoutMillisecond,
      // [书源作用域 | 2026-09-13] 全字段透传；Rust 侧 None→false（对齐原版默认 0）
      scopeSource: rule.scopeSource,
    );
    return rule.copyWith(id: id);
  }

  /// 更新替换规则
  ///
  /// [A3 写链路补齐 | 2026-09-11] 与 add 相同的全字段透传。
  /// 调用方约定传「完整对象」（读自 API 后 copyWith），故 group/
  /// excludeScope 为 null 即表示「该规则无此字段」，统一以空串透传
  /// → Rust 侧按「清除该字段」处理（与 MockBookApi 整对象替换语义一致；
  /// Rust 侧 None=保留既有值 仅服务 C-ABI 等旧调用方）。
  ///
  /// [书源作用域 | 2026-09-13] 新增 scopeSource 全字段透传；
  /// Rust 侧 None=保留既有值，Some(b)=覆盖。
  ///
  /// [批12 | 2026-11-10] 新增 scope 全字段透传（原 FFI 无 scope 参数，
  /// Rust 强制沿用 `existing.scope` → 编辑特定范围不落库）；与 group/
  /// excludeScope 同语义：null 以空串透传 = 清除该字段。
  @override
  Future<void> updateReplaceRule(ReplaceRule rule) => bridge.replaceRuleUpdate(
    ruleId: rule.id,
    name: rule.name,
    pattern: rule.pattern,
    replacement: rule.replacement,
    isRegex: rule.isRegex,
    isEnabled: rule.isEnabled,
    group: rule.group ?? '',
    scopeTitle: rule.scopeTitle,
    scopeContent: rule.scopeContent,
    excludeScope: rule.excludeScope ?? '',
    timeoutMillisecond: rule.timeoutMillisecond,
    // [书源作用域 | 2026-09-13] 全字段透传；Rust 侧 None=保留既有值
    scopeSource: rule.scopeSource,
    // [批12] 特定范围全字段透传；空串=清除
    scope: rule.scope ?? '',
  );

  /// 删除替换规则
  @override
  Future<void> deleteReplaceRule(int id) =>
      bridge.replaceRuleDelete(ruleId: id);

  /// 启用/禁用替换规则
  @override
  Future<void> setReplaceRuleEnabled(int id, bool enabled) =>
      bridge.replaceRuleSetEnabled(ruleId: id, enabled: enabled);

  /// 书源导入时应用「书源作用域」替换规则（契约 §2.8 `applyReplaceRulesToSource`）
  ///
  /// [书源作用域 | 2026-09-13] 透传 FFI：对整源 JSON 应用
  /// `isEnabled && scopeSource && pattern 非空` 且 scope/excludeScope
  /// 按源名称/源 URL（忽略大小写）匹配的规则；未命中返回原文；
  /// 任何规则级/DB 错误均原样返回输入 JSON（不上抛 FFI），保证导入不中断。
  @override
  Future<String> applyReplaceRulesToSource(
    String sourceJson,
    String sourceName,
    String sourceUrl,
  ) => bridge.applyReplaceRulesToSource(
    sourceJson: sourceJson,
    sourceName: sourceName,
    sourceUrl: sourceUrl,
  );

  /// 按给定 ID 顺序全量重编号替换规则 sortOrder（契约 §2.8 `reorderReplaceRules`）
  ///
  /// [批12 | 2026-11-10] [ids] 为全量规则 id 顺序，序列化为 JSON 数组后透传
  /// FFI（Rust 单事务重编号 0..n-1；非法集零写入）。
  @override
  Future<int> reorderReplaceRules(List<int> ids) =>
      bridge.replaceRuleReorder(idsJson: jsonEncode(ids));

  /// 替换规则编辑器预览：对单条规则在示例文本上执行真实替换管线（契约 §2.8 `previewReplaceRule`）
  ///
  /// [替换规则预览 | 2026-09-13] 透传 FFI：成功=返回替换后文本；
  /// 规则级错误（非法正则 / `@js:` JS 异常 / 执行超时）=返回 `⚠️ ` 前缀
  /// 错误文本（不上抛 FFI）；非法输入（JSON 解析失败）MAY Err。
  @override
  Future<String> previewReplaceRule(String ruleJson, String sampleContent) =>
      bridge.replaceRulePreview(ruleJson: ruleJson, sample: sampleContent);

  // ========== 阅读器操作 ==========

  /// 获取书籍的章节列表
  @override
  Future<List<BookChapter>> getChapters(String bookUrl) async =>
      (await getChaptersWithMeta(bookUrl)).chapters;

  /// 获取章节列表 + 解析元信息（批43b P2-1）
  ///
  /// Rust 侧返回 `ChapterListResponse { total, chapters, used_custom_rule }`，
  /// 兼容 Map 和 List 两种格式；缺字段（旧 DLL/旧路径）按 false 处理。
  @override
  Future<ChapterListMeta> getChaptersWithMeta(String bookUrl) async {
    final json = await bridge.readerGetChapters(bookUrl: bookUrl);
    final decoded = jsonDecode(json);
    final List<dynamic> list;
    var usedCustomRule = false;
    if (decoded is Map<String, dynamic>) {
      list = (decoded['chapters'] as List<dynamic>?) ?? [];
      usedCustomRule = decoded['used_custom_rule'] == true;
    } else if (decoded is List<dynamic>) {
      list = decoded;
    } else {
      list = [];
    }
    final chapters = list
        .map((e) => BookChapter.fromJson(e as Map<String, dynamic>))
        .toList();
    return (chapters: chapters, usedCustomRule: usedCustomRule);
  }

  /// 获取章节正文内容（本地书籍直接返回正文）
  @override
  Future<String> getChapterContent(String bookUrl, int chapterIndex) =>
      bridge.readerGetContent(bookUrl: bookUrl, chapterIndex: chapterIndex);

  /// 获取章节正文内容（不应用替换规则，用于内容搜索）
  ///
  /// 取正文流程与 [getChapterContent] 相同，但净化时关闭替换规则，
  /// 与 Android 书内搜索默认行为（replaceEnabled=false）对齐。
  @override
  Future<String> getChapterContentRaw(String bookUrl, int chapterIndex) =>
      bridge.readerGetContentRaw(bookUrl: bookUrl, chapterIndex: chapterIndex);

  /// 一次调用获取章节正文（合并 getChapterContent + fetchChapterContent）
  ///
  /// 本地书籍直接解析返回；在线书籍自动从网络抓取并返回净化后的正文。
  /// 始终返回纯正文字符串，不返回 JSON 元数据。
  @override
  Future<String> getChapterContentFull(
    String bookUrl,
    int chapterIndex,
  ) async =>
      // 平台桥接拦截：正文规则可能以 webView 类桥接载荷作为整体返回（Task #114）— QoderCN
      PlatformBridgeService.instance.interceptResult(
        await bridge.readerGetContentFull(
          bookUrl: bookUrl,
          chapterIndex: chapterIndex,
        ),
      );

  /// 阅读器预下载批量正文获取（契约 §2.9，对齐原版 ReadBook.preDownloadBatch）
  @override
  Future<PreDownloadBatchOutcome> preDownloadContentBatch({
    required String bookUrl,
    required List<int> chapterIndexes,
  }) async {
    final json = await bridge.readerPreDownloadContentBatch(
      bookUrl: bookUrl,
      chapterIndexes: chapterIndexes,
    );
    return _parsePreDownloadBatchOutcome(json);
  }

  /// 解析 `preDownloadContentBatch` FFI 结果 JSON（camelCase：
  /// supported/done/missing/cancelled；缺字段按 supported=false / 空列表 /
  /// cancelled=false 兜底——对齐 chapterPayAction 缺字段兜底口径）
  PreDownloadBatchOutcome _parsePreDownloadBatchOutcome(String json) {
    final map = _decodeMap(json, 'preDownloadContentBatch');
    List<int> intsOf(Object? value) {
      if (value is! List) return const <int>[];
      // 循环变量不叫 e：'$e' 形态会被 user_visible_error_interpolation_guard
      // 守卫测试误判为异常对象插值
      // 无法解析的元素直接丢弃（Rust 侧返回的始终是整数，此处仅防御——
      // 丢弃优于误当第 0 章重复抓取）
      return value
          .map((item) => item is int ? item : int.tryParse('$item'))
          .whereType<int>()
          .toList();
    }

    return (
      supported: map['supported'] == true,
      done: intsOf(map['done']),
      missing: intsOf(map['missing']),
      cancelled: map['cancelled'] == true,
    );
  }

  /// 取消指定书籍的阅读器预下载批量任务（换书/退出阅读器调用）
  @override
  Future<bool> cancelPreDownloadContentBatch(String bookUrl) =>
      bridge.readerPreDownloadContentBatchCancel(bookUrl: bookUrl);

  /// 从网络获取章节正文（带 DB 缓存）
  @override
  Future<String> fetchChapterContent(
    String bookUrl,
    String chapterUrl,
    String sourceUrl,
  ) async =>
      // 平台桥接拦截（Task #114）— QoderCN
      PlatformBridgeService.instance.interceptResult(
        await bridge.readerFetchContent(
          bookUrl: bookUrl,
          chapterUrl: chapterUrl,
          sourceUrl: sourceUrl,
        ),
      );

  // [Service-fix v2.0.3 | 2026-08-08] 写入/覆盖单章缓存正文
  // （契约 §2.43.1，对标原版 BookHelp.saveText 写回链路） — QoderCN
  @override
  Future<bool> saveChapterContent({
    required String bookUrl,
    required int chapterIndex,
    required String title,
    required String content,
  }) async => bridge.saveChapterContent(
    bookUrl: bookUrl,
    chapterIndex: chapterIndex,
    title: title,
    content: content,
    // 空串由 Rust 侧从 DB 章节表回填 chapter_url
    chapterUrl: '',
  );

  /// 更新阅读进度
  @override
  Future<void> updateReadingProgress({
    required String bookUrl,
    required int chapterIndex,
    required int chapterPos,
  }) => bridge.readerUpdateProgress(
    bookUrl: bookUrl,
    chapterIndex: chapterIndex,
    chapterPos: chapterPos,
  );

  /// 从网络刷新书籍目录
  ///
  /// Rust 侧返回 ChapterListResponse { total, chapters }，
  /// 兼容 Map（提取 chapters 字段）和 List（直接使用）两种格式。
  @override
  Future<List<BookChapter>> refreshToc(String bookUrl, String sourceUrl) async {
    // 平台桥接拦截：目录规则可能以桥接载荷作为整体返回（Task #114）— QoderCN
    final json = await PlatformBridgeService.instance.interceptResult(
      await bridge.readerRefreshToc(bookUrl: bookUrl, sourceUrl: sourceUrl),
    );
    final decoded = jsonDecode(json);
    // Rust 侧返回 ChapterListResponse { total, chapters }，兼容 Map 和 List 两种格式
    final List<dynamic> list;
    if (decoded is Map<String, dynamic>) {
      list = (decoded['chapters'] as List<dynamic>?) ?? [];
    } else if (decoded is List<dynamic>) {
      list = decoded;
    } else {
      list = [];
    }
    return list
        .map((e) => BookChapter.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 设置阅读器繁简转换类型并持久化（0=不转换 / 1=繁转简 / 2=简转繁）
  ///
  /// 语义对齐 Android `AppConfig.chineseConverterType`；非法取值归一为 0。
  @override
  Future<void> setChineseConvertType(int type) =>
      bridge.readerSetChineseConvert(convertType: type);

  /// 获取当前繁简转换类型（0=不转换 / 1=繁转简 / 2=简转繁）
  @override
  Future<int> getChineseConvertType() => bridge.readerGetChineseConvert();

  /// 章级「删除重复标题」开关（契约 §2.9.10，Task #50 加法式新增）
  ///
  /// enable=true 恢复全局默认（去除重复标题）；false 该章保留原始标题。
  /// 状态持久化于 Rust 侧 DB，重启后保持。
  @override
  Future<void> toggleSameTitleRemoved(
    String bookUrl,
    int chapterIndex,
    bool enable,
  ) => bridge.readerToggleSameTitleRemoved(
    bookUrl: bookUrl,
    chapterIndex: chapterIndex,
    enable: enable,
  );

  @override
  Future<bool> getSameTitleRemoved(String bookUrl, int chapterIndex) => bridge
      .readerGetSameTitleRemoved(bookUrl: bookUrl, chapterIndex: chapterIndex);

  @override
  Future<bool> canRemoveSameTitle(String chapterTitle, String rawContent) =>
      bridge.readerCanRemoveSameTitle(
        chapterTitle: chapterTitle,
        rawContent: rawContent,
      );

  // ========== 配置操作 ==========

  /// 获取配置值
  @override
  Future<String?> getConfig(String key) async {
    final v = await bridge.configGet(key: key);
    return v.isEmpty ? null : v;
  }

  /// 设置配置值
  @override
  Future<void> setConfig(String key, String value) async {
    await bridge.configSet(key: key, value: value);
  }

  /// 删除配置（设置为空字符串）
  @override
  Future<void> deleteConfig(String key) async {
    await bridge.configSet(key: key, value: '');
  }

  /// 获取所有配置
  @override
  Future<Map<String, String>> getAllConfigs() async {
    final json = await bridge.configGetAll();
    final m = _decodeMap(json, 'bookApi');
    return m.map((k, v) => MapEntry(k, v.toString()));
  }

  /// 设置 HTTP 请求日志采集开关（契约 §2.10，批11）
  ///
  /// Rust `set_http_log_recording`：落库 `config:recordHttpLog` + 切换运行期
  /// 采集开关（失败抛 BridgeError，运行期状态不变）。
  @override
  Future<bool> setHttpLogRecording(bool enabled) async {
    return bridge.setHttpLogRecording(enabled: enabled);
  }

  // ========== 词典操作 ==========

  /// 词典查询（本地内置词典）
  ///
  /// Rust 侧返回结构化释义 JSON 对象，字段：`word` / `phonetic` / `definitions`。
  /// 未收录词返回空 `definitions`（非异常）。
  @override
  Future<Map<String, dynamic>> dictLookup(String word) async {
    final json = await bridge.dictLookup(word: word);
    return _decodeMap(json, 'dictLookup');
  }

  // ========== 字典规则操作（dict_rule FFI，契约 §2.45） ==========

  @override
  Future<List<Map<String, dynamic>>> dictRuleList() async {
    final json = await bridge.dictRuleList();
    return _decodeList(json, 'dictRuleList').cast<Map<String, dynamic>>();
  }

  @override
  Future<int> dictRuleAdd({
    required String name,
    required String urlRule,
    required String showRule,
  }) => bridge.dictRuleAdd(name: name, urlRule: urlRule, showRule: showRule);

  @override
  Future<bool> dictRuleUpdate({
    required int id,
    required String name,
    required String urlRule,
    required String showRule,
  }) => bridge.dictRuleUpdate(
    id: id,
    name: name,
    urlRule: urlRule,
    showRule: showRule,
  );

  @override
  Future<bool> dictRuleDelete(int id) => bridge.dictRuleDelete(id: id);

  @override
  Future<bool> dictRuleSetEnabled({required int id, required bool enabled}) =>
      bridge.dictRuleSetEnabled(id: id, enabled: enabled);

  @override
  Future<int> dictRuleReorder(String idsJson) =>
      bridge.dictRuleReorder(idsJson: idsJson);

  @override
  Future<int> dictRuleImport({
    required String jsonOrUrl,
    required String kind,
  }) => bridge.dictRuleImport(jsonOrUrl: jsonOrUrl, kind: kind);

  // ========== TXT 目录规则操作（B8，规则库唯一存储 txtTocRules 表）==========

  @override
  Future<List<Map<String, dynamic>>> txtTocRuleList() async {
    final json = await bridge.txtTocRuleList();
    return _decodeList(json, 'txtTocRuleList').cast<Map<String, dynamic>>();
  }

  @override
  Future<int> txtTocRuleAdd({
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  }) => bridge.txtTocRuleAdd(
    name: name,
    rule: rule,
    replacement: replacement,
    enable: enable,
    example: example,
    serialNumber: serialNumber,
  );

  @override
  Future<bool> txtTocRuleUpdate({
    required int id,
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  }) => bridge.txtTocRuleUpdate(
    id: id,
    name: name,
    rule: rule,
    replacement: replacement,
    enable: enable,
    example: example,
    serialNumber: serialNumber,
  );

  @override
  Future<bool> txtTocRuleDelete(int id) => bridge.txtTocRuleDelete(id: id);

  @override
  Future<bool> txtTocRuleSetEnabled({required int id, required bool enabled}) =>
      bridge.txtTocRuleSetEnabled(id: id, enabled: enabled);

  @override
  Future<int> txtTocRuleReorder(String idsJson) =>
      bridge.txtTocRuleReorder(idsJson: idsJson);

  @override
  Future<int> txtTocRuleImport({
    required String jsonOrUrl,
    required String kind,
  }) => bridge.txtTocRuleImport(jsonOrUrl: jsonOrUrl, kind: kind);

  @override
  Future<int> txtTocRuleImportDefault() => bridge.txtTocRuleImportDefault();

  // ========== 应用日志（appLog FFI） ==========
  // [审计修复 §1.2] 接通契约 §2.38 appLog* 五方法（frb 绑定已生成） — QoderCN

  @override
  Future<void> appLogPush({required String level, required String message}) =>
      bridge.appLogPush(level: level, message: message);

  @override
  Future<String> appLogList({required String level}) =>
      bridge.appLogList(level: level);

  @override
  Future<void> appLogClear({required String level}) =>
      bridge.appLogClear(level: level);

  @override
  Future<void> appLogClearAll() => bridge.appLogClearAll();

  @override
  Future<String> appLogExport() => bridge.appLogExport();

  // ========== 备份操作 ==========

  /// 备份数据（委托 Rust backup_create：收集全量数据写入 JSON 文件）
  ///
  /// 在 [dirPath] 下生成时间戳命名的备份文件，返回实际备份文件路径。
  ///
  /// [password]（契约 §2.11 批44）：非空时 Rust 对 `servers[].config` 与
  /// `directLinkUploadRule` 做**字段级**加密。默认取 `PrefKeys.localPassword`
  /// （Web 服务鉴权密码，已排除在 `appPrefs` 备份之外，不会二次外泄）；
  /// 用户未设置该密码时按明文备份（与 v7 一致，不强制设密）。
  @override
  Future<String> backup(String dirPath, {String? password}) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final fileName =
        'legado_backup_${DateTime.now().millisecondsSinceEpoch}.json';
    final filePath = '$dirPath${Platform.pathSeparator}$fileName';
    // 未显式传入时回落到本机密码；空串视同未设置（Rust 侧也会判空）
    final effectivePassword =
        password ??
        await SettingsService().getStringPref(PrefKeys.localPassword);
    return bridge.backupCreate(
      path: filePath,
      password: effectivePassword.isEmpty ? null : effectivePassword,
    );
  }

  /// 恢复数据（委托 Rust backup_restore：从备份文件导入）
  ///
  /// [password] 同时用于两类备份（契约 §2.11 批17a/批44）：原版 zip 的
  /// `servers.json`/`cookies.json`/`runtimeSourceCache.json`，以及我方 JSON
  /// 备份中带 `ENC:` 前缀的 `servers[].config` / `directLinkUploadRule`。
  /// `null`/空串 = 未提供（JSON 备份中的加密字段按条目跳过，**保留本机值**）。
  ///
  /// 返回 [RestoreSummary]（P1-5）：`skippedServerConfigs` 由 Rust
  /// `RestoreStats` 带出，供 UI 提示「部分配置未恢复」。解析失败不影响
  /// 恢复结果（纯提示信息）。
  @override
  Future<RestoreSummary> restore(String backupPath, {String? password}) async {
    final file = File(backupPath);
    if (!await file.exists()) {
      throw RustApiException(
        'Backup file not found: $backupPath',
        operation: 'restore',
      );
    }
    final raw = await bridge.backupRestore(
      path: backupPath,
      password: password,
    );
    return RestoreSummary.decode(raw);
  }

  /// 探测备份是否需要密码（委托 Rust backup_inspect，只读）
  ///
  /// 契约 §2.11 批17a：返回 JSON 由 [BackupInspectInfo] 解析为强类型，
  /// 坏 JSON / 字段形态不符抛 `FormatException`（带原因）。
  @override
  Future<BackupInspectInfo> backupInspect(String backupPath) async {
    final file = File(backupPath);
    if (!await file.exists()) {
      throw RustApiException(
        'Backup file not found: $backupPath',
        operation: 'backupInspect',
      );
    }
    final raw = await bridge.backupInspect(path: backupPath);
    return BackupInspectInfo.decode(raw);
  }

  /// 导入旧版数据（委托 Rust import_old_data）
  @override
  Future<String> importOldData(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      throw RustApiException(
        AppStrings.importOldDataDirNotFound(dirPath),
        operation: 'importOldData',
      );
    }
    return bridge.importOldData(dir: dirPath);
  }

  @override
  Future<List<String>> backupList(String dir) async {
    final json = await bridge.backupList(dir: dir);
    final list = jsonDecode(json) as List<dynamic>;
    return list.map((e) => e.toString()).toList();
  }

  // ========== 阅读记录 ==========

  /// 获取所有阅读记录
  @override
  Future<List<ReadRecord>> getReadRecords() async {
    final json = await bridge.readRecordList();
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => ReadRecord.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 更新阅读记录
  ///
  /// [bookUrl] 非空时 Rust 写前查 `books.disableReadRecord`，为真整次跳过
  /// （批35；阅读器写路径必须传，覆盖「详情页切换后阅读器仍持旧副本」窗口）。
  ///
  /// 返回是否真正写入（批35b P3-1）：Rust 跳过时返回哨兵 -1，此处折算为
  /// `false`，调用方回滚本轮会话基数（详见 `reader_notifier._upReadTime`）。
  @override
  Future<bool> putReadRecord(ReadRecord record, {String? bookUrl}) async {
    final readTime = await bridge.readRecordUpsert(
      bookName: record.bookName,
      readTime: record.readTime,
      bookUrl: bookUrl,
    );
    return readTime != readRecordSkippedSentinel;
  }

  /// 删除阅读记录
  @override
  Future<void> deleteReadRecord(String bookName) async {
    await bridge.readRecordDelete(bookName: bookName);
  }

  /// 清空阅读记录
  @override
  Future<void> clearReadRecords() async {
    await bridge.readRecordClear();
  }

  /// 按年查询每日阅读时长列表（热力图"每日时长"模式数据源）
  @override
  Future<List<Map<String, dynamic>>> readRecordDailyList(int year) async {
    final json = await bridge.readRecordDailyList(year: year);
    return _decodeList(json, 'bookApi').cast<Map<String, dynamic>>();
  }

  /// 提交一次阅读会话（T2 项 4，契约 §2.12）
  @override
  Future<bool> readRecordCommitSession(
    String bookName,
    String bookAuthor,
    String bookUrl,
    int startTime,
    int endTime,
    int words,
  ) async {
    return bridge.readRecordCommitSession(
      bookName: bookName,
      bookAuthor: bookAuthor,
      bookUrl: bookUrl,
      startTime: startTime,
      endTime: endTime,
      words: words,
    );
  }
}
