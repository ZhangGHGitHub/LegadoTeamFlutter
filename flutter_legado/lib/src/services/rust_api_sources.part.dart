// rust_api.dart 的分域 part 文件（体检 §三.16 超长文件拆分，方法原样搬移）。
// 本文件承载 RustApiSources mixin：书架 / 书源 / 校验 / 登录 / 验证码 / WebView 通道。
// RustApi 经 with 组合各 mixin（成员合集实现 BookApi）；
// 解码辅助来自 RustApiDecode（on 约束），同一 library 内私有成员可直接访问。
part of 'rust_api.dart';

mixin RustApiSources on RustApiDecode implements BookApi {
  // ========== 书架操作 ==========

  /// 获取书架上所有书籍
  @override
  Future<List<Book>> getBooks() async {
    final json = await bridge.bookshelfList();
    final list = _decodeList(json, 'bookApi');
    return list.map((e) => Book.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// 添加书籍到书架
  @override
  Future<Book> addBook(Book book) async {
    final json = await bridge.bookshelfAdd(bookJson: jsonEncode(book.toJson()));
    return Book.fromJson(_decodeMap(json, 'bookApi'));
  }

  /// 更新书籍信息
  @override
  Future<void> updateBook(Book book) =>
      bridge.bookshelfUpdate(bookJson: jsonEncode(book.toJson()));

  /// 单键更新 `Book.readConfig` 指定键（契约 §2.2，批32）
  ///
  /// `valueJson` 为值本身的 JSON 编码串，Rust 侧只合并该键，未建模键保留。
  @override
  Future<void> updateReadConfigField(
    String bookUrl,
    String key,
    String valueJson,
  ) => bridge.bookUpdateReadConfigField(
    bookUrl: bookUrl,
    key: key,
    valueJson: valueJson,
  );

  /// 注入「用阅读打开」导入副本目录（契约 §2.2 `setImportCopyDir`，
  /// 步骤 5 第二轮 C；void 进程注入，启动流程经 [RustApi.initialize] 调用）
  @override
  Future<void> setImportCopyDir(String dir) =>
      bridge.setImportCopyDir(dir: dir);

  /// 从书架删除书籍
  @override
  Future<void> deleteBook(String bookUrl) =>
      bridge.bookshelfDelete(bookUrl: bookUrl);

  /// 批量删除书籍（可选同时删除本地/WebDAV 原文件，批35）
  ///
  /// [批35b P3-5] Rust 删除前查库，返回实际删除数与已不存在数：
  /// 文件删除失败不阻断书籍记录删除（Rust 侧保证），提示随结果返回。
  @override
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  }) async {
    final outcome = await bridge.bookshelfDeleteBooks(
      bookUrls: bookUrls,
      deleteOriginal: deleteOriginal,
    );
    return DeleteBooksResult(
      deleted: outcome.deleted,
      missing: outcome.missing,
      warnings: outcome.warnings,
    );
  }

  /// 书籍级阅读记录开关（批35，单列写，返回更新后的整书）
  @override
  Future<Book> setReadRecordDisabled(String bookUrl, bool disabled) async {
    final json = await bridge.bookSetReadRecordDisabled(
      bookUrl: bookUrl,
      disabled: disabled,
    );
    return Book.fromJson(_decodeMap(json, 'bookApi'));
  }

  /// 设置本地书编码（批37b P1-1，单列写，返回更新后的整书）
  @override
  Future<Book> setBookCharset(String bookUrl, String charset) async {
    final json = await bridge.bookSetCharset(
      bookUrl: bookUrl,
      charset: charset,
    );
    return Book.fromJson(_decodeMap(json, 'bookApi'));
  }

  /// 设置本地 TXT 目录规则（批43，单列写，返回更新后的整书）
  ///
  /// [ruleJson] 为空（null/空白）表示恢复默认规则；Rust 侧写
  /// `books.tocUrl` 并清空该书章节表，下一次 `getChapters` 按新规则重解析。
  @override
  Future<Book> setBookTocRule(String bookUrl, String? ruleJson) async {
    final json = await bridge.bookSetTocRule(
      bookUrl: bookUrl,
      ruleJson: ruleJson,
    );
    return Book.fromJson(_decodeMap(json, 'bookApi'));
  }

  /// 按 bookUrl 获取书籍详情
  @override
  Future<Book?> getBook(String bookUrl) async {
    final json = await bridge.bookshelfGet(bookUrl: bookUrl);
    if (json.isEmpty || json == 'null') return null;
    return Book.fromJson(_decodeMap(json, 'bookApi'));
  }

  /// 置顶书籍（通过设置 order 为负值实现）
  @override
  Future<void> topBook(String bookUrl) async {
    final book = await getBook(bookUrl);
    if (book == null) return;
    await bridge.bookshelfUpdate(
      bookJson: jsonEncode(book.copyWith(order: -1).toJson()),
    );
  }

  /// 取消置顶（恢复 order 为 0）
  @override
  Future<void> unTopBook(String bookUrl) async {
    final book = await getBook(bookUrl);
    if (book == null) return;
    await bridge.bookshelfUpdate(
      bookJson: jsonEncode(book.copyWith(order: 0).toJson()),
    );
  }

  /// 设置书籍分组（契约 §2.2 `setBookGroup` 的专用写入口）
  ///
  /// [2026-12-27 分组受保护列收敛] 改走专用单列 FFI `bookshelfSetGroup`
  /// （Rust `bookshelf::set_book_group` 仅 `UPDATE books SET "group" = ?`，
  /// 不整书回写）：`bookshelfUpdate` 整书回写已不再写 `group` 列，手动
  /// 分组不得被陈旧快照回退。书籍不存在时 Rust 报错（fail-closed），
  /// 此前「书不在库则静默返回」的行为取消。替换语义不变（直接写入传入
  /// 掩码，不并规则位——规则位由下一次保存/目录刷新补回）。
  @override
  Future<void> setBookGroup(String bookUrl, int groupId) =>
      bridge.bookshelfSetGroup(bookUrl: bookUrl, group: groupId);

  /// 批量导入书籍，返回成功导入的数量
  @override
  Future<int> importBooks(String jsonArray) =>
      bridge.bookshelfImport(jsonArray: jsonArray);

  /// 批量持久化书架拖拽排序
  @override
  Future<void> reorderBooks(List<Map<String, dynamic>> orders) =>
      bridge.bookshelfReorderOrders(ordersJson: jsonEncode(orders));

  // ========== 书源操作 ==========

  /// 获取所有书源
  @override
  Future<List<BookSource>> getBookSources() async {
    final json = await bridge.sourceList();
    // 批28：缓存原始 JSON 供保存时做「原 JSON 补丁」（保留未建模/未编辑字段）
    BookSourceRawCache.rememberAllJson(json);
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => BookSource.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 获取所有启用的书源
  @override
  Future<List<BookSource>> getEnabledBookSources() async {
    final json = await bridge.sourceListEnabled();
    BookSourceRawCache.rememberAllJson(json);
    final list = _decodeList(json, 'bookApi');
    return list
        .map((e) => BookSource.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// 添加书源
  @override
  Future<BookSource> addBookSource(BookSource source) async {
    final json = await bridge.sourceAdd(
      sourceJson: jsonEncode(source.toJson()),
    );
    CoverDecodeLoader.invalidateSourceRegistry();
    final saved = _decodeMap(json, 'bookApi');
    // 批28：新增后缓存服务端返回的原文，后续编辑保存可原样补丁
    BookSourceRawCache.remember(saved);
    return BookSource.fromJson(saved);
  }

  /// 更新书源
  ///
  /// 批28：保存载荷改为「原 JSON 补丁」——以读取时的原始 JSON 为底，把编辑后的
  /// 模型 JSON 深合上去，表单未编辑/ Dart 模型未建模的规则字段
  /// （如 `ruleContent.contentBatch` / `maxBatchSize`）原样保留，避免编辑保存
  /// 一次即静默丢字段。缓存未命中时拉取一次 `sourceList` 兜底。
  ///
  /// 批28b（P2-2③）：载荷构造抽到 `buildPatchedSourcePayload`，测试可注入
  /// 原始 JSON 直接断言最终 FFI 载荷。
  ///
  /// 已知限制（P3-1，本批登记）：编辑页修改 `bookSourceUrl` 时，
  /// `SourceNotifier.saveSource` 按新 URL 找不到既有源、走 `addBookSource`
  /// 路径，本补丁不会参与（且旧行保留）；URL 改名属主键变更语义，需
  /// notifier/仓储配套改造，留待后续批次。
  @override
  Future<void> updateBookSource(BookSource source) async {
    final payload = await _patchedSourcePayload(source);
    await bridge.sourceUpdate(sourceJson: jsonEncode(payload));
    // 保存成功后回写缓存：连续多次保存以本次补丁结果为底，不退化
    BookSourceRawCache.remember(payload);
    CoverDecodeLoader.invalidateSourceRegistry();
  }

  /// 构造保存载荷：原始 JSON（缓存，未命中则现拉）深合编辑值
  Future<Map<String, dynamic>> _patchedSourcePayload(BookSource source) =>
      buildPatchedSourcePayload(
        source.toJson(),
        resolveOriginal: _resolveOriginalSourceJson,
      );

  /// 按 URL 读取原始 JSON：先查缓存，未命中回拉一次 `sourceList` 后重查
  Future<Map<String, dynamic>?> _resolveOriginalSourceJson(String url) async {
    var original = BookSourceRawCache.lookup(url);
    if (original != null) return original;
    try {
      BookSourceRawCache.rememberAllJson(await bridge.sourceList());
      original = BookSourceRawCache.lookup(url);
    } catch (e) {
      // 拉取失败不阻断保存：退化为纯模型 JSON（旧行为）
      debugPrint('书源原始 JSON 拉取失败（按编辑值保存）: $e');
    }
    return original;
  }

  /// 设置书源自定义变量（契约 §2.3，台账 §5.11-3，Task #65）
  ///
  /// 直通 set_source_variable FFI（单列 UPDATE，空串=清除）；
  /// 书源不存在/写入失败由 Rust 侧抛 BridgeError — Qoder
  @override
  Future<void> setSourceVariable(String sourceUrl, String variable) async {
    await bridge.setSourceVariable(sourceUrl: sourceUrl, variable: variable);
    CoverDecodeLoader.invalidateSourceRegistry();
  }

  /// 清除 Cookie（契约 §2.3 clearCookie，对齐原版 CookieStore.removeCookie）
  @override
  Future<void> clearCookie(String url) => bridge.clearCookie(url: url);

  @override
  Future<bool> looksLikeCurl(String text) => bridge.looksLikeCurl(text: text);

  @override
  Future<String> curlToAnalyzeUrl(String text) =>
      bridge.curlToAnalyzeUrl(text: text);

  @override
  Future<String> analyzeUrlToCurl(String text) =>
      bridge.analyzeUrlToCurl(text: text);

  /// 删除书源
  @override
  Future<void> deleteBookSource(String sourceUrl) async {
    await bridge.sourceDelete(sourceUrl: sourceUrl);
    // 批28b（P3-7）：删除成功后清理原始 JSON 缓存，避免同 URL 重新导入时
    // 用旧原文做补丁底稿
    BookSourceRawCache.forget(sourceUrl);
    CoverDecodeLoader.invalidateSourceRegistry();
  }

  /// 启用书源
  @override
  Future<void> enableBookSource(String sourceUrl) async {
    await bridge.sourceEnable(sourceUrl: sourceUrl);
    CoverDecodeLoader.invalidateSourceRegistry();
  }

  /// 禁用书源
  @override
  Future<void> disableBookSource(String sourceUrl) async {
    await bridge.sourceDisable(sourceUrl: sourceUrl);
    CoverDecodeLoader.invalidateSourceRegistry();
  }

  /// 批量导入书源，返回成功导入的数量
  @override
  Future<int> importBookSources(String jsonArray) async {
    final count = await bridge.sourceImport(jsonArray: jsonArray);
    // 批28b（P3-7）：导入可替换既有行，原始 JSON 缓存整体失效；
    // 下次保存缓存未命中会回拉 sourceList（正确性优先于一次额外拉取）
    BookSourceRawCache.clear();
    CoverDecodeLoader.invalidateSourceRegistry();
    return count;
  }

  /// 导出所有书源为 JSON 数组
  @override
  Future<String> exportBookSources() => bridge.sourceExport();

  /// 书源排序（将排序偏好存入配置）
  @override
  Future<void> sortBookSources(int sortKey, bool ascending) async {
    await bridge.configSet(key: 'source_sort_key', value: sortKey.toString());
    await bridge.configSet(
      key: 'source_sort_ascending',
      value: ascending.toString(),
    );
  }

  /// 提取 JS 单文件书源配置（返回 BookSource JSON，需 QuickJS 构建）
  @override
  Future<String> extractJsSource(String content) =>
      bridge.jsSourceExtract(content: content);

  /// JS 书源语法检查（返回含 valid/message/line 的 JSON）
  @override
  Future<String> checkJsSourceSyntax(String content) =>
      bridge.jsSourceSyntaxCheck(content: content);

  /// 写回 JS 书源顶层配置的 lastUpdateTime（返回替换后脚本文本，无匹配时空串）
  @override
  Future<String> stampJsSourceLastUpdateTime(String content, int stamp) =>
      bridge.jsSourceStampLastUpdateTime(content: content, stamp: stamp);

  // ========== 书源校验（Task #87） ==========

  /// 校验单个书源（搜索→详情→目录→正文四步 + 验证码/重定向检测）
  ///
  /// Rust 侧返回 CheckResult JSON，字段见 [BookApi.checkSource]。
  @override
  Future<Map<String, dynamic>> checkSource(
    String sourceJson, {
    String? configJson,
  }) async {
    final json = await bridge.sourceCheck(
      sourceJson: sourceJson,
      configJson: configJson ?? '',
    );
    return _decodeMap(json, 'checkSource');
  }

  /// 批量校验书源（串行逐个回推进度）
  ///
  /// 每完成一个书源推送一条进度 Map，字段见 [BookApi.checkSourcesStream]。
  @override
  Stream<Map<String, dynamic>> checkSourcesStream(
    List<String> sourceUrls, {
    String? configJson,
  }) {
    final urlsJson = jsonEncode(sourceUrls);
    return bridge
        .sourceCheckStream(
          sourceUrlsJson: urlsJson,
          configJson: configJson ?? '',
        )
        .map((item) => _decodeMap(item, 'checkSourcesStream'));
  }

  /// 取消正在进行的批量书源校验
  @override
  Future<void> cancelCheckSources() => bridge.sourceCheckCancel();

  // ========== 书源登录 V2 动态状态协议（上游 #402/#488） — QoderCN ==========

  /// 判定书源登录 UI 是否为 V2 动态状态协议
  @override
  Future<bool> isLoginUiV2(String sourceJson) =>
      bridge.sourceIsLoginUiV2(sourceJson: sourceJson);

  /// 执行 loginUi v2 脚本，返回动态 UI 描述 JSON（`{"rows":[...]}`）
  @override
  Future<String> loginUiV2(String sourceJson, String stateJson) async =>
      // 平台桥接拦截：脚本可能以 webView 类桥接载荷作为整体返回（Task #114）— QoderCN
      PlatformBridgeService.instance.interceptResult(
        await bridge.sourceLoginUiV2(
          sourceJson: sourceJson,
          stateJson: stateJson,
        ),
      );

  /// 执行登录 V2 action 命令（返回命令 JSON：state/error/login/close）
  @override
  Future<String> loginActionV2(String sourceJson, String userInputJson) async =>
      // 平台桥接拦截（Task #114）— QoderCN
      PlatformBridgeService.instance.interceptResult(
        await bridge.sourceLoginActionV2(
          sourceJson: sourceJson,
          userInputJson: userInputJson,
        ),
      );

  /// 保存书源登录用户信息（对齐原版 BaseSource.putLoginInfo → `userInfo_<key>`）
  @override
  Future<void> putLoginInfo(String sourceUrl, String infoJson) =>
      bridge.sourcePutLoginInfo(sourceUrl: sourceUrl, infoJson: infoJson);

  /// 保存书源登录头（对齐原版 BaseSource.putLoginHeader → `loginHeader_<key>`）
  @override
  Future<void> putLoginHeader(String sourceUrl, String headerJson) =>
      bridge.sourcePutLoginHeader(sourceUrl: sourceUrl, headerJson: headerJson);

  /// 读取书源登录用户信息（无则空串）
  @override
  Future<String> getLoginInfo(String sourceUrl) =>
      bridge.sourceGetLoginInfo(sourceUrl: sourceUrl);

  /// 读取书源登录头（无则空串）
  @override
  Future<String> getLoginHeader(String sourceUrl) =>
      bridge.sourceGetLoginHeader(sourceUrl: sourceUrl);

  // ========== 验证码交互通道（Task #90） ==========

  /// 订阅验证码请求事件流（长期存活）
  ///
  /// 事件 Map 字段见 [BookApi.verificationRequestStream]。
  /// 订阅时 Rust 侧先回放当前进行中的请求。
  @override
  Stream<Map<String, dynamic>> verificationRequestStream() {
    return bridge.verificationRequestStream().map(
      (item) => _decodeMap(item, 'verificationRequestStream'),
    );
  }

  /// 提交验证码结果，唤醒 JS 等待方（对齐 Kotlin `setResult`）
  @override
  Future<bool> submitVerificationResult(String key, String code) =>
      bridge.verificationSubmit(key: key, code: code);

  /// 取消验证码请求（对齐 Kotlin `checkResult`：以空结果唤醒等待方）
  @override
  Future<bool> cancelVerificationRequest(String key) =>
      bridge.verificationCancel(key: key);

  // ========== BackstageWebView DOM 通道（SOURCE_DIFF P1） ==========

  @override
  Stream<Map<String, dynamic>> webviewRequestStream() {
    return bridge.webviewRequestStream().map(
      (item) => _decodeMap(item, 'webviewRequestStream'),
    );
  }

  @override
  Future<bool> submitWebviewResult(String key, String result) =>
      bridge.webviewSubmit(key: key, result: result);

  @override
  Future<bool> submitWebviewResultWithCookies(
    String key,
    String result,
    String cookiesJson,
  ) => bridge.webviewSubmitResultWithCookies(
    key: key,
    result: result,
    cookiesJson: cookiesJson,
  );

  @override
  Future<bool> cancelWebviewRequest(String key) =>
      bridge.webviewCancel(key: key);
}
