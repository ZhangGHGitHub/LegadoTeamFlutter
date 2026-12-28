import '../models/models.dart';

/// Rust `readRecordUpsert` 因书级开关跳过写入时的返回哨兵（批35b P3-1）
///
/// readTime 为累计毫秒数，正常值恒 `>= 0`；Rust 侧以 `-1` 表示「本次未写入」
/// （`read_record_api::READ_RECORD_SKIPPED`），Dart 据此让
/// [BookApi.putReadRecord] 返回 `false`。
const int readRecordSkippedSentinel = -1;

/// 阅读器预下载批量正文获取结果（契约 §2.9 `preDownloadContentBatch`，
/// 对齐原版 `ReadBook.preDownloadBatch`）
///
/// - `supported=false`：书源不支持批量（或书籍/书源缺失）——调用方回退
///   单章路径（行为与接入批量前一致）；
/// - `done`：无需进一步处理的章（批量已保存 / 卷章 / 缓存已有 / 不在 DB）；
/// - `missing`：需单章回退的章（可批量但脚本未保存，含批量执行失败/
///   panic、批内不足 2 章）；
/// - `cancelled=true`：任务被取消/被同书新触发取代——调用方丢弃整个结果。
///
/// record 类型的命名别名（Dart typedef）：签名较长，别名保持方法声明
/// 单行可读（契约测试解析器按单行识别方法声明）。
typedef PreDownloadBatchOutcome = ({
  bool supported,
  List<int> done,
  List<int> missing,
  bool cancelled,
});

/// 批量删除结果（批35b P3-5）
///
/// UI 用 [deleted]（实际删除数）展示成功提示，而非选中数：[missing] 为
/// 请求删除时已不在书架的数量（并发删除/重复请求），不虚增「已删除」。
class DeleteBooksResult {
  const DeleteBooksResult({
    required this.deleted,
    required this.missing,
    this.warnings = const [],
  });

  /// 实际删除的书籍记录数（删除前在库中存在）
  final int deleted;

  /// 请求删除但库中已不存在的数量
  final int missing;

  /// 源文件删除失败提示（中文逐条；全部成功为空）
  final List<String> warnings;

  /// 本次请求的总条数
  int get requested => deleted + missing;
}

/// 书籍 API 抽象接口
///
/// 定义所有数据层公开方法签名，供 UI 层依赖。
/// 实现类：
/// - [RustApi]：真实 FFI 实现（需要 Rust DLL）
/// - MockBookApi：纯 Dart Mock 实现（无 DLL 可跑，UI 轨开发用）
abstract class BookApi {
  // ========== 初始化/版本 ==========

  /// 初始化运行时和数据库连接
  Future<void> initialize();

  /// 获取引擎版本号
  Future<String> getVersion();

  // ========== 书架操作 ==========

  /// 获取书架上所有书籍
  Future<List<Book>> getBooks();

  /// 添加书籍到书架
  Future<Book> addBook(Book book);

  /// 更新书籍信息
  Future<void> updateBook(Book book);

  /// 单键更新 `Book.readConfig` 中的指定键（契约 §2.2，批32）
  ///
  /// `valueJson` 是**值本身**的 JSON 编码串（如 `'true'`、`'"text"'`、
  /// `'3.5'`、`'{"a":1}'`），Rust 侧在 DB 中只合并该键：
  /// - 不重写整书快照，Dart `ReadConfig` 未建模的键（`useGlobalAudioSkip`、
  ///   `tocExpanded`、`manualReplaceRuleIds` 等）与其他键原样保留；
  /// - `readConfig` 为空/非法时新建对象再写入；
  /// - `key` 为空白、`valueJson` 非法、书籍不存在均抛错（不静默成功）。
  Future<void> updateReadConfigField(
    String bookUrl,
    String key,
    String valueJson,
  );

  /// 注入「用阅读打开」导入副本目录（契约 §2.2 `setImportCopyDir`，步骤 5 第二轮 C）
  ///
  /// [dir] 为应用支持目录（Dart `getApplicationSupportDirectory()` == 原生
  /// filesDir）下 `external_import` 子目录——Android 侧
  /// `MainActivity.handleCopyContentUri` 处理 VIEW intent 时的导入副本落盘
  /// 位置。注入后该目录计入 `deleteBooks` `deleteOriginal=true` 源文件删除
  /// 的可信根集合（其余校验不变）；未注入时无回落默认值，行为与历史一致。
  /// 启动流程由 `RustApi.initialize` 经 `path_provider` 注入（对齐
  /// `_initImageCacheDir` 先例），UI 一般无需直接调用。
  Future<void> setImportCopyDir(String dir);

  /// 从书架删除书籍
  Future<void> deleteBook(String bookUrl);

  /// 批量从书架删除书籍，可选同时删除本地/WebDAV 原文件（批35）
  ///
  /// 对齐参考版 `DeleteBooksUseCase.execute(bookUrls, deleteOriginal)`：
  /// 逐本删除书籍记录（章节级联清理）；[deleteOriginal] 为 true 时仅对
  /// 本地/WebDAV 书删除 `bookUrl` 指向的磁盘文件。文件删除失败**不阻断**
  /// 记录删除，以中文提示逐条返回。
  ///
  /// [批35b P3-5] 返回 [DeleteBooksResult]：Rust 在删除前查库，给出实际
  /// 删除数 [DeleteBooksResult.deleted] 与已不存在数
  /// [DeleteBooksResult.missing]，UI 不再用选中数冒充成功数。
  Future<DeleteBooksResult> deleteBooks(
    List<String> bookUrls, {
    bool deleteOriginal = false,
  });

  /// 书籍级阅读记录开关（批35，单列 UPDATE，返回更新后的整书）
  ///
  /// 对齐参考版 `BookInfoViewModel.toggleReadRecordDisabled`：只改
  /// `books.disableReadRecord`，不整书回写（避免陈旧快照覆盖进度）；
  /// 书籍不存在抛错（不静默成功）。
  Future<Book> setReadRecordDisabled(String bookUrl, bool disabled);

  /// 设置本地书编码（批37b P1-1，单列写，返回更新后的整书）
  ///
  /// 对齐参考版 `ReadBook.setCharset`：只写 `books.charset`，不整书回写
  /// （避免陈旧快照清空 `readConfig` 未建模键/覆盖进度）；本地 TXT 同时
  /// 清空章节表，下一次 `getChapters` 按新编码重解析目录。编码名经 Rust
  /// `encoding_rs` 校验/归一化，不支持的编码抛错（UI 不得提示成功）。
  Future<Book> setBookCharset(String bookUrl, String charset);

  /// 设置本地 TXT 目录规则（批43，单列写，返回更新后的整书）
  ///
  /// 对齐参考版 `MenuTocRegex` / 原版 `TocActivity.onTocRegexDialogResult`：
  /// 选中规则后只写 `books.tocUrl`（原版格式 `rule + spaceChars +
  /// replacement`），Rust 侧同事务清空 `chapters` 表该书行并重置目录派生
  /// 字段，下一次 [getChapters] 按新规则重解析目录。
  ///
  /// [ruleJson] 为 `TxtTocRule` JSON（`{"rule":"...","replacement":"..."}`）
  /// 或直接的正则串；`null`/空白表示恢复默认规则。正则经 Rust 侧试编译，
  /// 非法/超长/嵌套过深抛错（UI 不得提示成功）；非本地 TXT 抛错。
  Future<Book> setBookTocRule(String bookUrl, String? ruleJson);

  /// 按 bookUrl 获取书籍详情
  Future<Book?> getBook(String bookUrl);

  /// 置顶书籍
  Future<void> topBook(String bookUrl);

  /// 取消置顶
  Future<void> unTopBook(String bookUrl);

  /// 设置书籍分组
  Future<void> setBookGroup(String bookUrl, int groupId);

  /// 批量导入书籍，返回成功导入的数量
  Future<int> importBooks(String jsonArray);

  /// 批量持久化书架拖拽排序
  Future<void> reorderBooks(List<Map<String, dynamic>> orders);

  // ========== 书源操作 ==========

  /// 获取所有书源
  Future<List<BookSource>> getBookSources();

  /// 获取所有启用的书源
  Future<List<BookSource>> getEnabledBookSources();

  /// 添加书源
  Future<BookSource> addBookSource(BookSource source);

  /// 更新书源
  Future<void> updateBookSource(BookSource source);

  /// 设置书源自定义变量（契约 §2.3 setSourceVariable，台账 §5.11-3，Task #63 冻结 / #64-65 实现）
  ///
  /// 对齐原版 `source.setVariable`：单列 UPDATE 语义仅更新 `variable` 单列，
  /// 规避 updateBookSource 全行更新风险；[variable] 为空串表示清除。
  /// 错误码：书源不存在 → Internal；写入失败 → Db。
  Future<void> setSourceVariable(String sourceUrl, String variable);

  /// 清除指定 URL 所属二级域名的 Cookie（契约 §2.3 clearCookie，2026-08-12 P1-2）
  ///
  /// 对齐原版 `CookieStore.removeCookie` / 编辑页 `menu_clear_cookie`。
  Future<void> clearCookie(String url);

  /// 判断文本是否形似 cURL 命令（契约 §2.3 looksLikeCurl，2026-08-12 P1-14）
  Future<bool> looksLikeCurl(String text);

  /// cURL → AnalyzeUrl 模板（契约 §2.3 curlToAnalyzeUrl，2026-08-12 P1-14）
  Future<String> curlToAnalyzeUrl(String text);

  /// AnalyzeUrl → cURL（契约 §2.3 analyzeUrlToCurl，2026-08-12 P1-14）
  Future<String> analyzeUrlToCurl(String text);

  /// 删除书源
  Future<void> deleteBookSource(String sourceUrl);

  /// 启用书源
  Future<void> enableBookSource(String sourceUrl);

  /// 禁用书源
  Future<void> disableBookSource(String sourceUrl);

  /// 批量导入书源，返回成功导入的数量
  Future<int> importBookSources(String jsonArray);

  /// 导出所有书源为 JSON 数组
  Future<String> exportBookSources();

  /// 书源排序
  Future<void> sortBookSources(int sortKey, bool ascending);

  /// 提取 JS 单文件书源配置（返回 BookSource JSON，需 QuickJS 构建）
  Future<String> extractJsSource(String content);

  /// JS 书源语法检查（返回含 valid/message/line 的 JSON）
  Future<String> checkJsSourceSyntax(String content);

  /// 写回 JS 书源顶层配置的 lastUpdateTime（返回替换后脚本文本，无匹配时空串）
  Future<String> stampJsSourceLastUpdateTime(String content, int stamp);

  // ========== 书源校验（Task #87） ==========

  /// 校验单个书源（搜索→详情→目录→正文 + 发现链；批44 起走完整规则链）
  ///
  /// [sourceJson] — BookSource JSON（字段名对齐 Android 原版 camelCase）
  /// [configJson] — 可选校验配置 JSON：`keyword` / `step_timeout_ms` /
  /// `check_search` / `check_toc` / `check_content` / `detect_captcha` /
  /// `detect_redirect`，全部可选，缺省用默认配置。
  ///
  /// 返回 CheckResult Map，字段：`source_url` / `search_ok` / `toc_ok` /
  /// `content_ok` / `search_error` / `toc_error` / `content_error` /
  /// `total_time_ms` / `captcha`（detected/captcha_type/matched_keyword）/
  /// `redirect`（redirected/original_url/final_url/is_login_redirect）/
  /// `invalid_groups`（失效分组名数组：`校验超时` / `js失效` / `域名失效` /
  /// `搜索失效` / `发现失效` / `${bookType}正文失效` / `${bookType}目录失效` /
  /// `网站失效` 等；缺键按空数组处理）。
  Future<Map<String, dynamic>> checkSource(
    String sourceJson, {
    String? configJson,
  });

  /// 批量校验书源（串行逐个回推进度，对齐 Kotlin CheckSourceService）
  ///
  /// [sourceUrls] — 待校验书源 URL 列表；空列表校验全部书源。
  /// [configJson] — 可选校验配置 JSON，同 [checkSource]。
  ///
  /// 每完成一个书源推送一条进度 Map，字段：`index`（从 0 开始）/
  /// `total` / `is_last` / `source_name` / `result`（CheckResult，
  /// 字段同 [checkSource]）。流在所有书源完成或取消后自然结束。
  Stream<Map<String, dynamic>> checkSourcesStream(
    List<String> sourceUrls, {
    String? configJson,
  });

  /// 取消正在进行的批量书源校验
  Future<void> cancelCheckSources();

  // ========== 书源登录 V2 动态状态协议（上游 #402/#488） — QoderCN ==========

  /// 判定书源登录 UI 是否为 V2 动态状态协议
  ///
  /// [sourceJson] — BookSource JSON。
  Future<bool> isLoginUiV2(String sourceJson);

  /// 执行 loginUi v2 脚本，返回动态 UI 描述 JSON（`{"rows":[...]}`）
  ///
  /// [stateJson] — 当前状态 JSON（首次渲染传 `"{}"`）。
  Future<String> loginUiV2(String sourceJson, String stateJson);

  /// 执行登录 V2 action 命令
  ///
  /// [userInputJson] — `{"action":"...","stateJson":"...","formJson":{...}}`；
  /// 返回命令 JSON：`state`(对象→更新状态重渲染) / `error`(对象→键值错误) /
  /// `login`(对象→登录成功) / `close`(布尔→关闭)。
  Future<String> loginActionV2(String sourceJson, String userInputJson);

  /// 保存书源登录用户信息（对齐原版 `BaseSource.putLoginInfo` → `userInfo_<key>`；
  /// V2 login 命令自动落库 + 手动登录共用）
  ///
  /// [sourceUrl] — 书源 URL；[infoJson] — 用户信息 JSON（原样存储）。
  /// 加法式新增（2026-08-14 发现页修复 R1）。
  Future<void> putLoginInfo(String sourceUrl, String infoJson);

  /// 保存书源登录头（对齐原版 `BaseSource.putLoginHeader` → `loginHeader_<key>`，
  /// 请求路径自动合并）
  ///
  /// [sourceUrl] — 书源 URL；[headerJson] — header map JSON（如 `{"Cookie":"..."}`）。
  /// 加法式新增（2026-08-14 发现页修复 R1）。
  Future<void> putLoginHeader(String sourceUrl, String headerJson);

  /// 读取书源登录用户信息（无则空串）
  ///
  /// 加法式新增（2026-08-14 发现页修复 R1）。
  Future<String> getLoginInfo(String sourceUrl);

  /// 读取书源登录头（无则空串）
  ///
  /// 加法式新增（2026-08-14 发现页修复 R1）。
  Future<String> getLoginHeader(String sourceUrl);

  // ========== 验证码交互通道（Task #90） ==========

  /// 订阅验证码请求事件流（长期存活，对齐 Kotlin SourceVerificationHelp）
  ///
  /// 书源 JS 经 `getVerificationCode` 钩子挂起等待时，每个请求推送
  /// 一条事件 Map，字段：`key`（resultKey）/ `source_url` / `source_name` /
  /// `image_url` / `title` / `use_browser`（桌面端恒 false，浏览器模式
  /// 已降级）/ `created_at_ms`。订阅时先回放当前进行中的请求。
  /// UI 拿到事件后弹验证码对话框；用户输入经 [submitVerificationResult]
  /// 回传；关闭对话框调 [cancelVerificationRequest]。
  Stream<Map<String, dynamic>> verificationRequestStream();

  /// 提交验证码结果，唤醒 JS 等待方（对齐 Kotlin `setResult`）
  ///
  /// [key] — 请求事件中的 resultKey；[code] — 用户输入的验证码。
  /// 返回是否命中进行中的请求。
  Future<bool> submitVerificationResult(String key, String code);

  /// 取消验证码请求（对齐 Kotlin `checkResult`：UI 关闭对话框未提交）
  ///
  /// 以空结果唤醒等待方（等待侧报「验证结果为空」，对齐 Kotlin 语义）。
  Future<bool> cancelVerificationRequest(String key);

  /// BackstageWebView DOM 执行请求事件流（SOURCE_DIFF P1）
  ///
  /// 字段：`key` / `action` / `html` / `url` / `js` / `source_regex` /
  /// `override_url_regex` / `cache_first` / `delay_time` / `is_rule` /
  /// `result` / `source_key` / `cookie` / `created_at_ms`。订阅后 Rust
  /// 侧 `@webjs`/正文 webJs/`java.webView*` 可走真实 DOM。
  /// `source_key` / `cookie` 为项 B 加法式字段（缺省空串），旧端
  /// 忽略未知字段不破坏反序列化。
  Stream<Map<String, dynamic>> webviewRequestStream();

  /// 提交 WebView 执行结果，唤醒 Rust 等待方
  Future<bool> submitWebviewResult(String key, String result);

  /// 提交 WebView 执行结果 + 域 cookie 回流（项 B/B1，加法式条目）
  ///
  /// [cookiesJson] — JSON 对象：域键或 http(s) URL → `k1=v1; k2=v2`
  /// cookie 串（空串 / `{}` 表示无回流，语义同 [submitWebviewResult]）。
  /// Rust 侧按 ETLD+1 归一域键后 merged upsert 落库并同步 JS 桥
  /// 共享客户端内存 CookieStore，最后唤醒等待方（先持久化后唤醒）。
  /// 旧 [submitWebviewResult] 冻结不动（旧端不做 cookie 回流）。
  Future<bool> submitWebviewResultWithCookies(
    String key,
    String result,
    String cookiesJson,
  );

  /// 取消 WebView 请求（空结果唤醒）
  Future<bool> cancelWebviewRequest(String key);

  // ========== 搜索操作 ==========

  /// 搜索书籍
  Future<List<SearchResult>> searchBooks(
    String keyword, {
    List<String>? sourceUrls,
  });

  /// 精确搜索（对齐原版 `WebBook.preciseSearchAwait` / 契约 §2.4）
  ///
  /// 启用源中搜书名，返回首个 name+author 完全匹配；未命中抛错。
  Future<SearchBook> preciseSearch(
    String name,
    String author, {
    List<String>? sourceUrls,
  });

  /// 多源并行搜索
  Future<List<Map<String, dynamic>>> searchMulti(
    String query, {
    List<String>? sourceUrls,
  });

  /// 多源渐进式（流式）搜索
  ///
  /// 与 [searchMulti]（一次性返回全部）不同：每完成一个书源即推送一个批次，
  /// UI 侧可逐源渲染，无需等待最慢书源。流在所有书源完成后自然结束。
  ///
  /// [page] — 页码（批次B G-B-01）：同关键词翻页递增、新关键词重置为 1；
  /// 默认 1（一次性搜索场景）。
  ///
  /// 每个元素为一个书源批次 Map，字段：
  /// `source_index` / `source_url` / `source_name` / `books`(List) /
  /// `error`(String?) / `finished_count` / `total_count` / `is_last` /
  /// `has_more`(bool) — 累积值：任一已推送批次非空即 true（G-B-02，
  /// 对齐原版 SearchModel hasMore OR 语义），驱动 UI 底部自动加载。
  Stream<Map<String, dynamic>> searchMultiStream(
    String query, {
    List<String>? sourceUrls,
    int page = 1,
  });

  /// 取消搜索
  Future<void> cancelSearch();

  /// 暂停正在进行的流式搜索（软挂起，批次B G-B-04）
  ///
  /// 仅拦截尚未派发的书源；已派发任务继续完成。状态/进度保留，
  /// 可经 [resumeSearch] 恢复。对齐原版 workingState 门控语义。
  Future<void> pauseSearch();

  /// 恢复已暂停的流式搜索（批次B G-B-04）
  Future<void> resumeSearch();

  /// 搜索可替换的书源
  ///
  /// [sourceUrls] 可选：仅搜指定书源；null/空=搜全部启用源
  /// （留项#12，Task #131，加法式新增，契约见 API_CONTRACT.md §2.4）
  Future<List<Map<String, dynamic>>> searchSource(
    String bookName,
    String author, {
    List<String>? sourceUrls,
    bool loadInfo = false,
    bool loadToc = false,
    bool loadWordCount = false,
    bool forceRefresh = false,
  });

  /// 换源搜索流式版（T6 / 契约 §2.4 `searchSourceStream`）
  ///
  /// 每完成一个书源推送一批次 Map，字段：`source_index` / `source_url` /
  /// `source_name` / `error`(String?) / `finished_count` / `total_count` /
  /// `is_last` / `matches`（当前已过滤评分候选全量快照）。
  /// DB 复用推单批即结束；enrich 开启时末批为增强后重排快照。
  Stream<Map<String, dynamic>> searchSourceStream(
    String bookName,
    String author, {
    List<String>? sourceUrls,
    bool loadInfo = false,
    bool loadToc = false,
    bool loadWordCount = false,
    bool forceRefresh = false,
  });

  /// 搜索书籍封面候选列表
  ///
  /// 按书名搜索网络封面候选（API_CONTRACT.md §3 需求 3，用于 `change_cover_screen`）。
  /// 每个元素字段：`url`（封面地址，必需）/ `width`（像素，未知填 0）/ `height`（像素，未知填 0）。
  /// 无候选时返回空列表（非异常）。
  Future<List<Map<String, dynamic>>> searchCover(String bookName);

  /// 切换书源
  Future<String> switchSource(
    String bookUrl,
    String newSourceUrl,
    String newBookUrl,
  );

  /// 切换书源（预拉缓存版，2026-09-24 加法式；对齐上游「换源感知等待」方案）
  ///
  /// 搜索期已按开关预拉候选详情/目录（有界并发 + 单候选 60s 超时 + 单失败
  /// 隔离）：命中预拉缓存 → 缓存详情+目录直接用（**零网络**，选中即落地）；
  /// 未命中 → 现场抓取（执行链与 [switchSource] 一致，且可在提交前经
  /// [cancelSwitchSourceApply] 取消——DB 零变更）。
  /// 返回更新后的书籍 JSON（与 [switchSource] 相同）。
  Future<String> switchSourcePrefetch(
    String bookUrl,
    String newSourceUrl,
    String newBookUrl,
  );

  /// 取消进行中的「换源（预拉缓存版）」应用（对齐上游 `cancelChangeSource`）
  ///
  /// apply 代数 +1 并 bump 目录刷新代数：未提交的 apply 在提交前比对代数
  /// 即中止（DB 零变更），在途目录分页链在下一页边界中止。
  Future<void> cancelSwitchSourceApply();

  /// 更新换源列表项用户评分（-1/0/1，对标原版 SourceConfig 书维度评分）
  Future<void> updateSearchBookScore(String bookUrl, int score);

  /// 删除换源列表项（按 bookUrl，对标换源页长按「删除」）
  Future<void> deleteSearchBook(String bookUrl);

  // ========== RSS 源操作 ==========

  /// 获取所有 RSS 源
  Future<List<RssSource>> getRssSources();

  /// 添加 RSS 源
  Future<RssSource> addRssSource(RssSource source);

  /// 更新 RSS 源
  Future<void> updateRssSource(RssSource source);

  /// 删除 RSS 源
  Future<void> deleteRssSource(String sourceUrl);

  /// 启用 RSS 源
  Future<void> enableRssSource(String sourceUrl);

  /// 禁用 RSS 源
  Future<void> disableRssSource(String sourceUrl);

  /// 设置 RSS 源启用状态（按 sourceUrl 更新 rssSources.enabled，返回是否实际命中行）
  ///
  /// 源不存在返回 false（不抛错，对齐原版 RssSourceDao.enable 的 Room UPDATE
  /// 静默语义）；只更新 rssSources 表，不触碰书源表（契约 §2.5）。
  Future<bool> rssSourceSetEnabled(String sourceUrl, bool enabled);

  /// 导入 RSS 源
  Future<int> importRssSources(String jsonArray);

  /// 导出 RSS 源
  Future<String> exportRssSources();

  /// 获取 RSS 文章列表（保留兼容；内部等价
  /// `rssRefreshArticles(sourceUrl, "", sourceUrl, null)`，契约 §2.5）
  Future<List<RssFeedArticle>> getRssArticles(String sourceUrl);

  /// 清空指定 RSS 源本地文章缓存（对齐 clearArticles）
  Future<void> rssClearArticles(String sourceUrl);

  /// 解析 RSS 源分类列表，返回 JSON 数组 `[{"name","url"}]`
  ///
  /// 对齐原版 `RssSource.sortUrls()`：`&&`/换行分段、`name::url`、
  /// `@js:`/`<js>` 求值 + 按源缓存；失败/无配置回退
  /// `[{"name":"","url":sourceUrl}]`（契约 §2.5，批15b）。
  ///
  /// [sortUrl] 非空时按覆盖值解析（批15f，对齐 `RssSortActivity.kt:356-366`）：
  /// JSON `{name:url}` 保持书写顺序展开，非 JSON 单条 `("", 值)`。
  Future<String> rssSortUrls(String sourceUrl, {String? sortUrl});

  /// 只读查询本地缓存的 RSS 文章（JSON 数组，按 order 降序）
  ///
  /// 零网络，对齐原版 `RssArticleDao.flowByOriginSort(origin, sortName)`
  /// 的首屏本地缓存语义（契约 §2.5，批15f）。
  Future<String> rssListCachedArticles(String sourceUrl, {String? sortName});

  /// 清除 RSS 源分类脚本求值缓存（对齐 `RssSource.removeSortCache()`）
  Future<void> rssClearSortCache(String sourceUrl);

  /// 刷新 RSS 列表，返回 JSON `{articles,nextUrl,hasMore}`
  ///
  /// 对齐 `RssArticlesViewModel.loadArticles`：`order` 自当前毫秒递减
  /// REPLACE 写库，`ruleNextPage` 非空时 `clearOld`（契约 §2.5，批15b）。
  Future<String> rssRefreshArticles(
    String sourceUrl,
    String sortName,
    String sortUrl, {
    String? key,
  });

  /// 加载 RSS 下一页，返回 JSON `{articles,nextUrl,hasMore}`
  ///
  /// 对齐 `RssArticlesViewModel.loadMore`：本页首条与末条均已在库即判到底，
  /// 否则 `INSERT OR IGNORE` 追加（契约 §2.5，批15b）。
  Future<String> rssLoadMoreArticles(
    String sourceUrl,
    String sortName,
    String nextUrl,
    int page, {
    String? key,
  });

  /// 拉取 RSS 文章正文（契约 §2.5 `rssFetchContent`，批15c）
  ///
  /// 对齐 `ReadRssViewModel.loadContent` + `Rss.getContentAwait`：按源
  /// `ruleContent` 抓取 [link]，`nextContentUrl` 多页拼接（单链顺序 / 多链
  /// 保序并发），成功后 Rust 侧写回 `rssArticles.description` 与
  /// `rssStars.description`。返回正文 HTML/文本；源规则为空或正文为空返回
  /// 空串；首屏/任一后续页失败抛异常。
  ///
  /// [sort] 用于 `(origin, link, sort)` 主键定位写回行并取文章 `type`，
  /// 缺省按 link 取首行（对齐原版 `getByLink`）。
  Future<String> rssFetchContent(String sourceUrl, String link, {String? sort});

  /// RSS 阅读 WebView `preloadJs` 宿主桥单入口 RPC（契约 §2.5，批21a）
  ///
  /// [method] 取契约白名单（`run` / `ajaxAwait` / `connectAwait` / `getAwait` /
  /// `headAwait` / `postAwait` / `webViewAwait` / `webViewGetSourceAwait` /
  /// `decryptStrAwait` / `encryptBase64Await` / `encryptHexAwait` /
  /// `createSignHexAwait` / `readTxtFileAwait` / `importScriptAwait` /
  /// `getStringAwait`）与内部方法 `__prepare` / `__cookieSet` / `__store`；
  /// [argsJson] 为**位置参数 JSON 数组**；返回信封
  /// `{"ok":bool,"value":…,"error":…,"actions":[…]?}`。
  ///
  /// Dart 侧 WebView 通道/握手/同步面摊平/动作转发属批21b，本方法仅透传
  /// Rust 宿主调用。
  Future<String> rssWebViewHostCall(
    String sourceUrl,
    String method,
    String argsJson,
  );

  // ========== RSS 已读记录 ==========

  /// 标记 RSS 文章为已读
  ///
  /// 批20（契约 §2.35）：可选写入 `type`（0 网页 / 1 图片 / 2 视频）、
  /// `sort` 分类、`image` 封面、`pubDate` 发布时间、`durPos` 阅读进度；
  /// 缺省 `type=0`、其余为空，旧调用行为不变。
  Future<void> rssMarkRead(
    String origin,
    String title, {
    String? link,
    int type = 0,
    String? sort,
    String? image,
    String? pubDate,
    int? durPos,
  });

  /// 判断 RSS 文章是否已读（按 link）
  Future<bool> rssIsRead(String link);

  /// 判断 RSS 文章是否已读（按 origin + title）
  Future<bool> rssIsReadByTitle(String origin, String title);

  /// 清空 RSS 已读记录
  ///
  /// [origin] 非空时只清空该 RSS 源的记录（对齐原版 `ReadRecordDialog` 的
  /// `RssReadRecordDao.deleteAllRecord(origin)`）；空/`null` 清空全部
  /// （旧调用不传参数行为不变）。
  Future<void> rssClearReadRecords({String? origin});

  /// 获取 RSS 已读记录总数
  Future<int> rssReadRecordCount();

  /// 获取 RSS 已读记录列表（按 readTime 降序）
  Future<List<Map<String, dynamic>>> rssListReadRecords([int? limit]);

  /// 按 RSS 源 origin 获取已读记录（对齐原版 getRecordsByOrigin）
  Future<List<Map<String, dynamic>>> rssListReadRecordsByOrigin(
    String origin, [
    int? limit,
  ]);

  // ========== 本地书籍操作 ==========

  /// 导入本地书籍
  Future<Book> importLocalBook(String filePath);

  /// 扫描本地书籍
  Future<List<Map<String, dynamic>>> scanLocalBooks(String dirPath);

  /// 检测书籍文件格式
  Future<String> detectFormat(String filePath);

  /// 解析书籍元数据
  Future<String> parseMetadata(String filePath);

  // ========== 本地 TXT 全文搜索（Task #98 缺口#4，加法式新增） ==========

  /// 搜索本地 TXT 文件内容（纯文本模式，章节感知）
  ///
  /// 对齐 Android 原版搜索页内“搜本地书正文”场景。
  /// 返回搜索结果列表，每项字段（snake_case）：
  /// `chapter_index`（章节序号）/ `chapter_title`（章节标题）/
  /// `char_offset`（匹配在章节内的字符偏移）/ `matched_text`（匹配文本）/
  /// `context`（上下文摘要）/ `context_match_start` / `context_match_end`
  /// （匹配在上下文中的起止位置）。
  Future<List<Map<String, dynamic>>> txtSearch(
    String path,
    String query, {
    bool caseSensitive = false,
    int maxResults = 500,
  });

  /// 使用正则表达式搜索本地 TXT 文件内容
  ///
  /// 返回格式同 [txtSearch]。
  Future<List<Map<String, dynamic>>> txtSearchRegex(
    String path,
    String pattern, {
    bool caseSensitive = false,
    int maxResults = 500,
  });

  /// 在本地 TXT 文件指定章节内搜索
  ///
  /// [chapterIndex] 为章节序号（从 0 开始）。返回格式同 [txtSearch]。
  Future<List<Map<String, dynamic>>> txtSearchInChapter(
    String path,
    String query,
    int chapterIndex, {
    bool caseSensitive = false,
    int maxResults = 50,
  });

  /// 统计本地 TXT 文件内关键词匹配总数（不返回完整结果，供 UI 显示计数）
  Future<int> txtSearchCount(
    String path,
    String query, {
    bool caseSensitive = false,
  });

  // ========== 书签操作 ==========

  /// 获取某本书的所有书签
  Future<List<Bookmark>> getBookmarks(String bookName);

  /// 按书名+作者获取某本书的所有书签（契约 §2.7 getBookmarksByBook，
  /// 台账 §5.14-2，Task #65）
  ///
  /// 对齐原版 `bookmarkDao.getByBook(name, author)`，规避同名书混入；
  /// [getBookmarks]（仅按书名）接口保留兼容。
  Future<List<Bookmark>> getBookmarksByBook(String bookName, String bookAuthor);

  /// 获取所有书签
  Future<List<Bookmark>> getAllBookmarks();

  /// 添加书签
  Future<Bookmark> addBookmark(Bookmark bookmark);

  /// 更新书签
  Future<void> updateBookmark(Bookmark bookmark);

  /// 删除书签
  Future<void> deleteBookmark(int id);

  /// 搜索书签
  Future<List<Bookmark>> searchBookmarks(String keyword);

  // ========== 替换规则操作 ==========

  /// 获取所有替换规则
  Future<List<ReplaceRule>> getReplaceRules();

  /// 获取启用的替换规则
  Future<List<ReplaceRule>> getEnabledReplaceRules();

  /// 添加替换规则
  Future<ReplaceRule> addReplaceRule(ReplaceRule rule);

  /// 更新替换规则
  Future<void> updateReplaceRule(ReplaceRule rule);

  /// 删除替换规则
  Future<void> deleteReplaceRule(int id);

  /// 启用/禁用替换规则
  Future<void> setReplaceRuleEnabled(int id, bool enabled);

  /// 书源导入时应用「书源作用域」替换规则（契约 §2.8 `applyReplaceRulesToSource`）
  ///
  /// [书源作用域 | 2026-09-13] 对整源 [sourceJson] 应用
  /// `isEnabled && scopeSource && pattern 非空` 且 scope/excludeScope
  /// 按 [sourceName]/[sourceUrl]（忽略大小写）匹配的规则；
  /// 未命中返回原文；任何规则级/DB 错误均原样返回输入 JSON（不上抛），
  /// 保证导入流程不中断。
  Future<String> applyReplaceRulesToSource(
    String sourceJson,
    String sourceName,
    String sourceUrl,
  );

  /// 按给定 ID 顺序全量重编号替换规则的 `sortOrder`（契约 §2.8 `reorderReplaceRules`）
  ///
  /// [批12 | 2026-11-10] [ids] 必须是当前规则列表的**全量** id 顺序
  /// （拖拽 / 置顶 / 置底后的完整列表）。Rust 侧单事务重编号
  /// `sortOrder = 0..n-1` 并返回重排条数；重复 / 缺失 / 未知 id 一律
  /// 参数错误且零写入（筛选态子集不得提交，避免打乱隐藏规则）；
  /// 空列表返回 0。
  Future<int> reorderReplaceRules(List<int> ids);

  /// 替换规则编辑器预览：对单条规则在示例文本上执行真实替换管线（契约 §2.8 `previewReplaceRule`）
  ///
  /// [替换规则预览 | 2026-09-13] [ruleJson] 为单条 [ReplaceRule] 模型 JSON
  /// （camelCase 字段，即 `ReplaceRule.toJson()` 产物）；在 [sampleContent]
  /// 上执行真实替换管线（正则 / 字面量 / `@js:` QuickJS 执行 + 逐规则超时）。
  /// 成功=返回替换后文本；规则级错误（非法正则 / `@js:` JS 异常 / 执行超时）
  /// =返回 `⚠️ ` 前缀错误文本（可直接展示于预览区，不上抛）；
  /// 非法输入（JSON 解析失败）MAY Err。
  Future<String> previewReplaceRule(String ruleJson, String sampleContent);

  // ========== 阅读器操作 ==========

  /// 获取书籍的章节列表
  Future<List<BookChapter>> getChapters(String bookUrl);

  /// 获取章节列表 + 本次解析是否应用了显式 TXT 目录规则（批43b P2-1）
  ///
  /// Rust `ChapterListResponse.used_custom_rule` 透出：本地 TXT 重新解析时，
  /// false 表示「未配置规则」或「规则不可用/未命中，已回退内置默认」——
  /// UI 用后者提示「规则未命中，已回退默认规则」，不再一律提示「已应用」。
  /// 目录缓存命中（未重新解析）、在线书与其它本地格式恒为 false。
  Future<ChapterListMeta> getChaptersWithMeta(String bookUrl);

  /// 获取章节正文内容
  Future<String> getChapterContent(String bookUrl, int chapterIndex);

  /// 获取章节正文内容（不应用替换规则，用于内容搜索）
  ///
  /// 与 Android 书内搜索默认行为（replaceEnabled=false）对齐。
  Future<String> getChapterContentRaw(String bookUrl, int chapterIndex);

  /// 一次调用获取章节正文（合并 getChapterContent + fetchChapterContent）
  ///
  /// 本地书籍直接解析返回；在线书籍自动从网络抓取并返回净化后的正文。
  /// 始终返回纯正文字符串，不返回 JSON 元数据。
  Future<String> getChapterContentFull(String bookUrl, int chapterIndex);

  /// 阅读器预下载批量正文获取（契约 §2.9，对齐原版 `ReadBook.preDownloadBatch`）
  ///
  /// [chapterIndexes] 为 Dart 侧会话级门控（去重/在途/失败 ≥3 门）后的候选
  /// 章索引。书源不支持批量（或书籍/书源缺失）→ `supported=false`（调用方
  /// 回退单章路径，行为与接入批量前一致）；支持 → 卷章/缓存已有/不在 DB 的
  /// 章入 `done`（无需进一步处理），其余章按书源 `maxBatchSize` 分批抓取并
  /// 直写章节缓存，脚本未保存章（含批量执行失败/panic、批内不足 2 章）入
  /// `missing`（调用方单章泵逐章回退）。同书新调用先取消旧任务（对齐原版
  /// `preDownloadTask?.cancel()`）；取消后终态 `cancelled=true`，调用方应
  /// 丢弃整个结果。
  Future<PreDownloadBatchOutcome> preDownloadContentBatch({
    required String bookUrl,
    required List<int> chapterIndexes,
  });

  /// 取消指定书籍的阅读器预下载批量任务（换书/退出阅读器调用；对齐原版
  /// `ReadBook.cancelPreDownloadTask()`）。返回是否存在在途任务。
  Future<bool> cancelPreDownloadContentBatch(String bookUrl);

  /// 从网络获取章节正文
  Future<String> fetchChapterContent(
    String bookUrl,
    String chapterUrl,
    String sourceUrl,
  );

  /// 写入/覆盖单章缓存正文（契约 §2.43.1，saveChapterContent FFI）
  ///
  /// 对标原版 BookHelp.saveText 写回链路（编辑内容/反转内容持久化）；
  /// [title] 为空串时由实现侧从 DB 章节表回填。返回是否写入成功。
  Future<bool> saveChapterContent({
    required String bookUrl,
    required int chapterIndex,
    required String title,
    required String content,
  });

  /// 更新阅读进度
  Future<void> updateReadingProgress({
    required String bookUrl,
    required int chapterIndex,
    required int chapterPos,
  });

  /// 从网络刷新书籍目录
  Future<List<BookChapter>> refreshToc(String bookUrl, String sourceUrl);

  /// 设置阅读器繁简转换类型并持久化
  ///
  /// 语义对齐 Android `AppConfig.chineseConverterType`：
  /// 0=不转换 / 1=繁转简（t2s） / 2=简转繁（s2t）；非法取值归一为 0。
  Future<void> setChineseConvertType(int type);

  /// 获取当前繁简转换类型（0=不转换 / 1=繁转简 / 2=简转繁）
  Future<int> getChineseConvertType();

  /// 章级「删除重复标题」开关（契约 §2.9.10，Task #50 加法式新增）
  ///
  /// 对齐原版 [BookHelp.setRemoveSameTitle] 章级 opt-out 语义：
  /// [enable]=true 恢复全局默认（去除重复标题）；false 该章保留原始标题。
  /// 状态由实现侧持久化（重启后保持）。错误码：书籍不存在 → Internal；
  /// 章节不存在 → Db。切换后正文读取按章应用该开关。
  Future<void> toggleSameTitleRemoved(
    String bookUrl,
    int chapterIndex,
    bool enable,
  );

  /// 权威查询章级「删除重复标题」开关（caches KV，对齐原版 opt-out 态）
  ///
  /// true=去除重复标题（全局默认）；false=该章 opt-out。
  Future<bool> getSameTitleRemoved(String bookUrl, int chapterIndex);

  /// 试算正文开头是否含可移除的重复标题（对齐原版空提示）
  Future<bool> canRemoveSameTitle(String chapterTitle, String rawContent);

  // ========== 配置操作 ==========

  /// 获取配置值
  Future<String?> getConfig(String key);

  /// 设置配置值
  Future<void> setConfig(String key, String value);

  /// 删除配置
  Future<void> deleteConfig(String key);

  /// 获取所有配置
  Future<Map<String, String>> getAllConfigs();

  /// 设置 HTTP 请求日志采集开关（契约 §2.10，2026-10-26 批11 加法式）
  ///
  /// 对齐原版 `HttpLogController.setRecording`：Rust 侧持久化 caches
  /// `config:recordHttpLog` 并立即切换 `legado-net` 统一请求出口的采集开关；
  /// 返回生效值。落库失败抛错且运行期状态不变。App 侧请求与 Web 端
  /// `/getHttpLogs` 共享同一进程级日志 ring（对齐原版共享 `HttpLogStore`）。
  Future<bool> setHttpLogRecording(bool enabled);

  // ========== 词典操作 ==========

  /// 词典查询（本地内置词典）
  ///
  /// 按单词查询释义（API_CONTRACT.md §3 需求 4，用于 `dict_screen`）。
  /// 返回字段：`word`（归一化单词）/ `phonetic`（音标，可空）/ `definitions`（释义列表）。
  /// 未收录词返回空 `definitions`（非异常）；查询异常抛出经 bridge 映射为 [BridgeError]。
  Future<Map<String, dynamic>> dictLookup(String word);

  // ========== 字典规则操作（dict_rule FFI，契约 §2.45） ==========

  /// 列出全部字典规则（契约 §2.45，`ORDER BY sortNumber, id`）
  ///
  /// 空表先注入原版默认 5 源（海词中文/海词英文/有道/哔哩/百度汉语）。
  /// 返回每行 `{id, name, urlRule, showRule, enabled, sortNumber}`。
  Future<List<Map<String, dynamic>>> dictRuleList();

  /// 新增字典规则（enabled=1, sortNumber=0），返回新 ID；name 重复抛错
  Future<int> dictRuleAdd({
    required String name,
    required String urlRule,
    required String showRule,
  });

  /// 按 id 更新字典规则（name/urlRule/showRule），返回是否实际更新
  Future<bool> dictRuleUpdate({
    required int id,
    required String name,
    required String urlRule,
    required String showRule,
  });

  /// 按 id 删除字典规则，返回是否实际删除
  Future<bool> dictRuleDelete(int id);

  /// 按 id 启用/禁用字典规则，返回是否实际更新
  Future<bool> dictRuleSetEnabled({required int id, required bool enabled});

  /// 按给定 ID 顺序重编号 sortNumber（0..n，对标原版 upSortNumber），返回重排条数
  ///
  /// [idsJson] 为 JSON 数组（如 `[3,1,2]`），表示拖拽后的完整有序 ID 列表。
  Future<int> dictRuleReorder(String idsJson);

  /// 导入字典规则（GSON 数组/单对象，REPLACE by name），返回导入条数
  ///
  /// [kind] = `text`：[jsonOrUrl] 为 JSON 文本（数组或单对象）；
  /// [kind] = `url`：[jsonOrUrl] 为 URL，先经既有抓取链路取 body 再解析。
  Future<int> dictRuleImport({required String jsonOrUrl, required String kind});

  // ========== TXT 目录规则操作（B8，规则库唯一存储 txtTocRules 表）==========

  /// 列出全部 TXT 目录规则（`ORDER BY serialNumber`）
  ///
  /// 每行 `{id, name, rule, replacement, serialNumber, enable, example}`。
  Future<List<Map<String, dynamic>>> txtTocRuleList();

  /// 新增 TXT 目录规则，返回新行 id；[serialNumber] < 0 = 追加到末尾
  Future<int> txtTocRuleAdd({
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  });

  /// 更新 TXT 目录规则（全可变列），返回是否实际更新
  Future<bool> txtTocRuleUpdate({
    required int id,
    required String name,
    required String rule,
    required String replacement,
    required bool enable,
    String? example,
    required int serialNumber,
  });

  /// 删除 TXT 目录规则（按 id），返回是否实际删除
  Future<bool> txtTocRuleDelete(int id);

  /// 设置 TXT 目录规则启用/禁用（按 id），返回是否实际更新
  Future<bool> txtTocRuleSetEnabled({required int id, required bool enabled});

  /// 按给定 ID 顺序重编号 serialNumber（0..n），返回重排条数
  Future<int> txtTocRuleReorder(String idsJson);

  /// 导入 TXT 目录规则（GSON 数组/单对象，REPLACE by name），返回导入条数
  Future<int> txtTocRuleImport({
    required String jsonOrUrl,
    required String kind,
  });

  /// 导入原版默认 TXT 目录规则（删除 id<0 的默认行后重灌），返回导入条数
  Future<int> txtTocRuleImportDefault();

  // ========== 备份操作 ==========

  /// 备份数据
  ///
  /// [password]（契约 §2.11 批44）：非空时 Rust 对 `servers[].config` 与
  /// `directLinkUploadRule` 做**字段级** AES-128-ECB 加密（值带 `ENC:` 前缀）
  /// 并写 `encryption:"aes-ecb-md5"`；`null`/空串 = 明文备份（与 v7 一致）。
  /// 真实实现从 `PrefKeys.localPassword` 取值（该键不进 `appPrefs`，
  /// 不会二次外泄）。
  Future<String> backup(String dirPath, {String? password});

  /// 恢复数据
  ///
  /// [password] 同时用于两类备份（契约 §2.11 批17a/批44）：
  /// - 原版多文件 zip 备份：解密 `servers.json`/`cookies.json`/
  ///   `runtimeSourceCache.json`；
  /// - 我方单文件 JSON 备份：解密带 `ENC:` 前缀的 `servers[].config` 与
  ///   `directLinkUploadRule`（无前缀的旧备份不受影响）。
  ///
  /// `null`/空串等价空密码/未提供。
  ///
  /// 返回 [RestoreSummary]（P1-5）：其中 `skippedServerConfigs` 为「因未提供
  /// 密码/密码错误而未解密、已**保留本机既有值**的服务器配置条数」。调用方
  /// 据此把提示从「恢复成功」改为「部分配置未恢复」——否则用户会以为配置
  /// 已随备份恢复（实际是本机旧值），或以为凭据被清空。
  Future<RestoreSummary> restore(String backupPath, {String? password});

  /// 探测备份是否需要密码（契约 §2.11 批17a，只读）
  ///
  /// 返回强类型 [BackupInspectInfo]；JSON 解析在数据层完成，UI 不解析。
  Future<BackupInspectInfo> backupInspect(String backupPath);

  /// 列出目录下备份文件（JSON 数组，F3-20）
  Future<List<String>> backupList(String dir);

  /// 导入旧版（阅读 2.x）备份目录
  ///
  /// 对齐 [API_CONTRACT] §2.11 `importOldData` / 原版 `ImportOldData.importUri`。
  /// 返回统计 JSON：`{books, bookSources, replaceRules, messages}`。
  Future<String> importOldData(String dirPath);

  // ========== 阅读记录 ==========

  /// 获取所有阅读记录
  Future<List<ReadRecord>> getReadRecords();

  /// 更新阅读记录
  ///
  /// [bookUrl] 非空时写前检查该书 `disableReadRecord`：为 true 则整次跳过
  /// （不写 readRecord/readRecordDaily）；为空保持旧行为。
  /// 阅读器写路径应传 `book.bookUrl`（批35，见 API_CONTRACT §2.12）。
  ///
  /// 返回是否真正写入（批35b P3-1）：`false` 表示 Rust 因书级开关跳过，
  /// 调用方应把本轮已累加的时长从会话基数回滚（否则关闭期间的时长会在
  /// 同会话重开后补记）。
  Future<bool> putReadRecord(ReadRecord record, {String? bookUrl});

  /// 删除阅读记录
  Future<void> deleteReadRecord(String bookName);

  /// 清空阅读记录
  Future<void> clearReadRecords();

  /// 按年查询每日阅读时长列表（热力图"每日时长"模式数据源）
  ///
  /// 对齐 API_CONTRACT `readRecordDailyList`；返回 `[{date, seconds}]`（按日期升序）。
  Future<List<Map<String, dynamic>>> readRecordDailyList(int year);

  /// 提交一次阅读会话（T2 项 4，契约 §2.12）
  ///
  /// 事务写入 `readRecordSession` / `readRecordDetail`（只写这两张新表；
  /// `readRecord` 总时长与 `readRecordDaily` 仍由 [putReadRecord] 维护）：
  /// 书级 `disableReadRecord` 跳过、书名/作者归一化、同会话幂等去重、
  /// 跨零点按本地日期拆分明细、每段会话单独保存（不在写入时合并相邻会话）。
  /// [bookName]/[bookAuthor] 为书名/作者；[bookUrl] 为书籍地址（副本归属，
  /// 可为空串）；[startTime]/[endTime] 为会话起止毫秒时间戳；[words] 为本次
  /// 会话累计的章节真实字数。返回是否实际写入（`false` 表示跳过/重复/非法）。
  Future<bool> readRecordCommitSession(
    String bookName,
    String bookAuthor,
    String bookUrl,
    int startTime,
    int endTime,
    int words,
  );

  // ========== RSS 收藏操作 ==========

  /// 获取所有 RSS 收藏
  Future<List<RssStar>> getRssStars();

  /// 添加 RSS 收藏
  Future<RssStar> addRssStar(RssStar star);

  /// 删除 RSS 收藏
  Future<void> deleteRssStar(String link);

  /// 判断是否已收藏
  Future<bool> isStarred(String link);

  // ========== 书籍分组 ==========

  /// 获取所有书籍分组
  Future<List<BookGroup>> getBookGroups();

  /// 添加书籍分组
  Future<BookGroup> addBookGroup(BookGroup group);

  /// 更新书籍分组
  Future<void> updateBookGroup(BookGroup group);

  /// 删除书籍分组
  Future<void> deleteBookGroup(int groupId);

  /// 设置分组显示状态（FFI bookGroupSetShow，F3-20）
  Future<bool> bookGroupSetShow(int groupId, bool show);

  // ========== 隐私与私密标记（privacy FFI，契约 §2.53） ==========

  /// 是否已设置隐私密码（salt 与 verifier 均存在）
  Future<bool> privacyHasPassword();

  /// 设置/修改隐私密码
  ///
  /// 已有凭据时 [oldPassword] 必须匹配（null/错误返回 false 且不落库）；
  /// 新密码 trim 后须为 1..128 字符。成功返回 true。
  Future<bool> privacySetPassword(String password, {String? oldPassword});

  /// 校验隐私密码（无凭据/空密码 false；常量时间比较）
  Future<bool> privacyVerifyPassword(String password);

  /// 清除隐私密码（删除 salt/verifier 两键；不存在为 no-op）
  Future<void> privacyClearPassword();

  /// 批量设置书籍私密标记，返回实际更新行数（空列表 0）
  Future<int> setBooksPrivate(List<String> bookUrls, bool isPrivate);

  /// 全部私密书籍 URL（按 bookUrl 升序）
  Future<List<String>> getPrivateBookUrls();

  /// 设置分组私密标记，返回是否命中行
  Future<bool> setBookGroupPrivate(int groupId, bool isPrivate);

  /// 全部私密分组 ID（升序）
  Future<List<int>> getPrivateGroupIds();

  // ========== 生物识别快捷解锁（契约 §2.53，批9d） ==========

  /// 生物识别快捷解锁状态（裸 JSON）
  ///
  /// `{"configured": bool, "envelope": String?, "iv": String?}`；
  /// 不返回令牌摘要或令牌本身。`configured` 为三键齐备且摘要可解码为
  /// 32 字节。
  Future<String> privacyBiometricStateGet();

  /// 写入生物识别凭据（必须已有隐私密码）
  ///
  /// Base64 解码后：token 恰 32B、iv 恰 12B、envelope 1..4096B；否则
  /// 返回 false 且不落库。三键单事务覆盖。
  Future<bool> privacyBiometricSet(String token, String envelope, String iv);

  /// 校验生物识别令牌（摘要常量时间比较；无摘要/非法令牌 false）
  ///
  /// 通过只代表生物凭据有效，授权范围由 `PrivacyNotifier` 按
  /// `unlockScope` 决定。
  Future<bool> privacyBiometricVerify(String token);

  /// 清除生物识别凭据（删除摘要/信封/IV 三键；不存在为 no-op）
  Future<void> privacyBiometricClear();

  // ========== 搜索历史 ==========

  /// 获取搜索历史
  Future<List<SearchKeyword>> getSearchHistory({int limit = 50});

  /// 按前缀搜索历史关键词（用于搜索联想）
  Future<List<String>> searchHistoryByPrefix(String prefix, {int limit = 20});

  /// 添加搜索关键词
  Future<void> addSearchKeyword(String keyword, String bookName);

  /// 删除搜索关键词
  Future<void> deleteSearchKeyword(String keyword);

  /// 清空搜索历史
  Future<void> clearSearchHistory();

  /// 清理过期搜索结果（批9b-1，契约 §2.15）
  ///
  /// 删除 `searchBooks` 表中 `time < beforeTimestampMs` 的行，返回删除行数；
  /// 严格小于边界（`time == beforeTimestampMs` 保留）。启动接线：
  /// `autoClearExpired` 开关（默认 true）开启时以 `now - 1 天` 调用
  /// （对齐原版 `App.onCreate` → `SearchBookDao.clearExpired`）。
  Future<int> clearExpiredSearchBooks(int beforeTimestampMs);

  // ========== 缓存管理 ==========

  /// 获取缓存大小
  Future<int> getCacheSize();

  /// 清除全部缓存
  Future<void> clearCache();

  /// 清除指定书籍章节缓存，返回删除行数
  Future<int> clearBookCache(String bookUrl);

  /// 清除指定书籍**单章**的章节缓存，返回删除行数
  ///
  /// 对齐上游原版 `BookHelp.delContent` 章级语义（STAGE3-C2B，契约 §2.16）：
  /// 仅删该章缓存行（bookUrl + chapterIndex 定位），**不触碰**
  /// `sameTitleRemoved` 等章级开关键，不触发整书清理；
  /// 行不存在为 no-op 成功（返回 0）；空 bookUrl 返回参数错误。
  Future<int> clearChapterCache(String bookUrl, int chapterIndex);

  /// 获取缓存书籍数量
  Future<int> getCacheBookCount();

  /// 获取缓存章节数量
  Future<int> getCacheChapterCount();

  /// 清除指定时间之前的缓存
  Future<void> clearCacheBefore(int beforeTimestampMs);

  /// 执行 SQLite VACUUM 压缩数据库，返回释放的字节数（契约 §2.16.6，
  /// Task #50 加法式新增）
  ///
  /// VACUUM 失败（数据库锁/文件损坏）或数据库未初始化时降级返回 0，
  /// 不抛异常阻断业务。
  Future<int> shrinkDatabase();

  /// 获取章节缓存正文（未缓存返回空串，供缓存导出拼装 TXT）
  Future<String> getCachedChapter(String bookUrl, int chapterIndex);

  /// 列出某本书已缓存章节的 chapter_url 集合（目录页云图标缓存态）
  /// [UI-fix v2.0.6 | 2026-08-08] Task #22 — Qoder
  Future<List<String>> listCachedChapterUrls(String bookUrl);

  /// 列出某本书已缓存章节的 (chapter_url, wordCount) 映射（目录页实时字数刷新）
  /// [P2-28c | 2026-09-28] 加法式新增（契约 §2.43.6 cacheListCachedChapters）：
  /// 返回 url → wordCount（wordCount 取 Rust `chapters` 表当前值，空值不收录），
  /// 供目录页 1s 轮询一次调用同时翻转 ⬇ 图标与刷新字数胶囊（同帧）。
  Future<Map<String, String>> listCachedChapters(String bookUrl);

  // ========== 批量缓存下载（对齐原版 CacheActivity，契约 §2.43.3） ==========

  /// 启动批量缓存下载任务（真实抓取并写入 cached_chapters；
  /// start/end 为 0-based 章节索引含端点），返回 taskId
  /// [UI-fix v2.0.16 | 2026-08-10] 此前 UI 仅走 downloadAddTask（只登记
  /// 内存任务不执行下载，cached_chapters 永不写入→目录页图标不更新）— Reasonix
  Future<int> cacheDownloadStart(
    String bookUrl,
    int startChapter,
    int endChapter,
  );

  /// 查询批量下载任务进度（返回任务 JSON：taskId/status/total/completed/failed）
  Future<String> cacheDownloadProgress(int taskId);

  /// 取消批量下载任务（未知任务返回 false）
  Future<bool> cacheDownloadCancel(int taskId);

  /// 列出全部批量下载任务（JSON 数组）
  Future<String> cacheDownloadList();

  /// 查询某本书当前在途下载章节 index 集合（目录页 DOWNLOADING 态动画）
  /// [P2-29 | 2026-09-29] 加法式新增（契约 §2.43.7 cacheDownloadRunningChapters）：
  /// 只读（纯任务表读 + 落库恢复回读，零写入），返回该书批量下载
  /// （§2.43.3）当前正在抓取的章节 index（0-based 升序；无活跃任务为空集合），
  /// 供目录页 1s 轮询（P2-28b/c）驱动下载中行 16px 加载指示动画。
  Future<List<int>> listDownloadingChapters(String bookUrl);

  /// 查询某本书批量下载**已失败**章节 index 集合（目录页 ERROR 态红色重试图标）
  /// [P2-29c 后续 | 2026-10-05] 加法式新增（契约 §2.43.8
  /// cacheDownloadFailedChapters）：只读（纯任务表读 + `ensure_restored`
  /// 落库恢复回读，零写入），返回该书批量下载（§2.43.3）已失败章节 index
  /// （0-based 升序；无失败为空集合）；失败记录随任务终态保留（供展示与
  /// 重试），任务重新取到该章开始下载时清除（对齐参考版
  /// CacheDownloadStateStore.markFailed/markSuccess 语义）。供目录页 1s 轮询
  /// （P2-28b/c）驱动 ERROR 态红色重试图标（点击单章重下）。
  Future<List<int>> listFailedChapters(String bookUrl);

  // ========== 图片磁盘缓存（对齐原版 BookHelp.saveImage/getImage，契约 §2.46） ==========

  /// 将图片字节落盘缓存（对齐原版 `BookHelp.writeImage`，契约 §2.46）
  ///
  /// [bookUrl] 书 URL（缓存目录按书隔离）；[url] 图片 URL（文件名 =
  /// MD5(url) 中段 16 字符 + 后缀，对齐原版 `MD5Utils.md5Encode16`）；
  /// [bytes] 图片原始字节。成功返回 `true`；写盘失败/输入非法返回
  /// `false`（静默降级，**不抛异常**——缓存失败不影响在线加载）。
  /// [P4-2a | 2026-09-29] 加法式新增（契约 §2.46 image_cache FFI）。
  Future<bool> saveImageCache({
    required String bookUrl,
    required String url,
    required List<int> bytes,
  });

  /// 读取图片磁盘缓存（对齐原版 `BookHelp.getImage`/`isImageExist` 本地优先
  /// 语义，契约 §2.46）
  ///
  /// 命中返回图片字节；未命中或读失败返回 `null`（调用方降级走网络加载，
  /// 对齐原版 `MangaVH.mangaImagePath` L31-34 本地优先语义）。
  /// [P4-2a | 2026-09-29] 加法式新增（契约 §2.46 image_cache FFI）。
  Future<List<int>?> getImageCache(String bookUrl, String url);

  /// 删除本书不在「已读保留窗口」内的图片缓存（对齐原版
  /// `BookHelp.clearComicCache`，契约 §2.46）
  ///
  /// 窗口 = `[durIndex - retain, durIndex + preDownload]`（`preDownload`
  /// 为向后保留章节数，与正文预下载偏好同源）；窗口内章节正文来自
  /// `cached_chapters`，逐章解析 `<img src>` 并绝对化后按
  /// `md5_16(url).suffix` 保留。`retain<=0` 直接返回 0（不清理）。
  /// **安全性**：窗口内任一章节缺缓存正文/正文空白、非图片书、或保留集合
  /// 为空时整次跳过返回 0（避免误删未缓存章节图片）；DB/IO 失败降级 0，
  /// 不抛异常。返回实际删除文件数。
  /// [批9b-3 | 2026-11-03] 加法式新增（契约 §2.46 image_cache FFI）。
  Future<int> retainComicImages({
    required String bookUrl,
    required int durIndex,
    required int retain,
    required int preDownload,
  });

  // ========== 音频章节文件缓存（对齐原版 AudioCacheManager，契约 §2.47） ==========

  /// 查询某章音频是否已缓存（只读、幂等，契约 §2.47 `audioCacheQuery`）
  ///
  /// 键规则严格对齐原版 `AudioCacheKey.from`：
  /// `md5Encode16(chapterUrl.ifBlank { chapterTitle })`（MD5 小写 hex 中段
  /// 16 字符、UTF-8、不 trim、大小写敏感；不含 bookUrl）。命中 = 键匹配
  /// **且** `.complete` 标记存在 **且** 音频文件 size > 0。
  /// 目录不存在/无权限/解析异常一律返回 `false`（失败降级，**不抛异常**
  /// ——缓存是加速器不是数据源）。[chapterIndex] 不参与键计算（对齐原版），
  /// 仅为与清理面保持同形签名。
  /// [B1 | 2026-10-04] 加法式新增（契约 §2.47 audio_cache FFI）。
  Future<bool> audioCacheQuery({
    required String bookUrl,
    required int chapterIndex,
    required String chapterUrl,
    required String chapterTitle,
  });

  /// 列出该书已缓存音频章节的下标数组（只读、幂等，契约 §2.47 `audioCacheList`）
  ///
  /// 扫描 `{缓存根}/book_{md5_16(bookUrl)}` 内五段式文件名，仅收录通过
  /// `.complete` + size>0 校验的条目，章节下标去重升序；无缓存/失败返回空数组。
  /// [B1 | 2026-10-04] 加法式新增（契约 §2.47 audio_cache FFI）。
  Future<List<int>> audioCacheList({required String bookUrl});

  /// 清理某章音频缓存（幂等，契约 §2.47 `audioCacheClearChapter`）
  ///
  /// 只删该章键下的音频文件与 `.complete` 标记，不触碰同目录其他章节；
  /// 返回实际删除的文件数（含标记）；不存在/已删返回 `0`，不抛异常。
  /// [B1 | 2026-10-04] 加法式新增（契约 §2.47 audio_cache FFI）。
  Future<int> audioCacheClearChapter({
    required String bookUrl,
    required int chapterIndex,
    required String chapterUrl,
    required String chapterTitle,
  });

  /// 清理该书全部音频缓存（幂等，契约 §2.47 `audioCacheClearBook`）
  ///
  /// 删除书级目录内全部文件（含标记）并尝试移除目录，返回实际删除的文件数；
  /// 不存在返回 `0`，不跨书、不抛异常。
  /// [B1 | 2026-10-04] 加法式新增（契约 §2.47 audio_cache FFI）。
  Future<int> audioCacheClearBook({required String bookUrl});

  /// 取某章已缓存音频文件的本地绝对路径（只读、幂等，契约 §2.47 `audioCacheGetFile`）
  ///
  /// **播放链读取面**（对齐原版 `AudioPlay.kt:388-423` 播放第一步
  /// `AudioCacheManager.getCachedAudio`）：命中即完全跳网络、直接播本地文件。
  /// 命中判定与 [audioCacheQuery] 完全同源（`key16` 匹配 + `.complete` 存在 +
  /// size>0，同名多条取 `lastModified` 最新），键所需的章节 URL/标题由 Rust
  /// 自 DB 载入章节后计算（Dart 侧无需传 `chapterUrl`）。
  ///
  /// 未命中 / 书或章不在 DB / 目录不可读一律返回 `null`（**不抛异常**，
  /// 调用方回落在线取流）。**只读**：不写缓存（写入仍唯一发生于
  /// [audioCacheDownload]）。
  /// [P0 | 2026-11-18] 加法式新增（契约 §2.47 播放链读取面）。
  Future<String?> audioCacheGetFile({
    required String bookUrl,
    required int chapterIndex,
  });

  // ========== 音频章节预下载写入面（对齐原版 AudioCacheService + AudioCacheManager，契约 §2.48） ==========

  /// 单章音频预下载安装（幂等，契约 §2.48 `audioCacheDownload`）
  ///
  /// Rust 全权执行下载安装（对齐 `AudioCacheManager.cacheChapter:132-199`）：
  /// 已提交缓存（key16 + `.complete` + size>0）直接返回 `already_cached` 不重下；
  /// 否则以 [playUrl] 经 AnalyzeUrl + 书源 headers/cookie/重试/限流语义**流式**
  /// 下载（字节零穿越 FFI），安装为五段式文件名 + `.complete` 标记。
  /// [chapterUrl]/[chapterTitle] 参与缓存键计算（同 [audioCacheQuery]）。
  /// 返回 JSON：`{"status":"installed"|"already_cached","path":…,"sizeBytes":N,
  /// "extension":…}`。**失败上抛异常不降级**（写入是显式用户动作，错误须驱动
  /// 调用方循环 failCount——有意区别于 §2.47 只读面的降级风格）。
  /// [B2 | 2026-10-03] 加法式新增（契约 §2.48 audio_cache 写入面）。
  Future<String> audioCacheDownload({
    required String bookUrl,
    required int chapterIndex,
    required String chapterUrl,
    required String chapterTitle,
    required String playUrl,
  });

  /// 取消在途音频预下载（契约 §2.48 `audioCacheCancel`）
  ///
  /// 进程级取消代数 +1：在途下载在流式块边界中止并删除部分文件（对齐原版
  /// 服务 stop 语义单槽化）。返回 `true` = 置位时快照到在途下载（尽力提示，
  /// 不作同步保证）；`false` = 当前无在途。调用方循环侧取消 = 调用本方法 +
  /// 停止发起后续章节调用。
  /// [B2 | 2026-10-03] 加法式新增（契约 §2.48 audio_cache 写入面）。
  Future<bool> audioCacheCancel();

  // ========== 相关书（契约 §2.55，R42 阶段 1） ==========

  /// 取书籍详情页「相关书」模块（只读、幂等）
  ///
  /// 数据源为书源规则 `ruleBookInfo.relatedBooks`（JSON 数组 `{key,title,url}`），
  /// Rust 侧逐个调既有 explore 取书并过滤当前书。返回 JSON 字符串
  /// `{"modules":[{key,title,url,resolvedUrl,books[]}]}`；**无规则配置 /
  /// 全部模块失败 / 过滤后全空 → `{"modules":[]}`（不抛错）**，UI 按空数据隐藏。
  Future<String> getRelatedBooks({required String bookUrl});

  // ========== 角色卡（契约 §2.56，R42 阶段 2A） ==========

  /// 取某本书的角色卡列表（只读、幂等）
  ///
  /// 返回**裸 JSON 数组**（非包装对象），按 `updatedAt DESC`、排除 `status=3`
  /// （DELETED）。`limit` 默认 50，`<=0` 取默认、`>500` 截断到 500。
  /// 数据源为本地表（用户手动录入），书源规则不参与。
  Future<String> getBookCharacters({required String bookUrl, int limit = 50});

  /// 保存角色卡（新建或更新），返回落库后的完整 JSON
  ///
  /// **`id` 为空时按 `(bookUrl, name)` 精确查重，命中则复用其 id 并更新该行**
  /// （参考版手动路径不查重，会因 `UNIQUE` + `INSERT OR REPLACE` 静默删旧行，
  /// 致关系/事件/配音绑定全部指向失效 id）。有 id 但改名撞他人 → Err。
  /// 查重不过滤 `status`（DELETED 行仍占唯一键）。
  Future<String> saveBookCharacter({required String profileJson});

  /// 删除角色卡（**硬删**，非软删），返回是否命中
  Future<bool> deleteBookCharacter({
    required String bookUrl,
    required String characterId,
  });

  // ========== 章节购买 ==========

  /// 执行章节购买动作（契约 §2.43.2，对照 Kotlin ReadBookActivity.payAction）
  ///
  /// 返回结果元组：kind='url'（购买页地址，UI 打开内置浏览器）/
  /// 'success'（购买成功，Rust 侧已清当前章正文缓存）/'none'（无需或不支持）；
  /// value 为 JS 返回原文。本地书由 Rust 侧短路 kind=none。
  Future<({String kind, String value})> chapterPayAction({
    required String bookUrl,
    required int chapterIndex,
  });

  /// 书源 callBackBtn（P2-2，对齐 SourceCallBack + 中途 UI 队列）
  ///
  /// 返回 map：`invoked` / `jsTrue` / `raw` / `actions`。
  /// UI 应先 `PlatformBridgeService.dispatchActions(actions)`，
  /// 若 `!invoked || !jsTrue` 再执行 noCall 默认行为。
  Future<Map<String, dynamic>> sourceCallBackBtn({
    required String event,
    required String bookUrl,
    int? chapterIndex,
    String? result,
    int bookType = 0,
  });

  // ========== WebBook 操作 ==========

  /// 搜索书籍（书源规则驱动）
  Future<String> webbookSearch(String sourceJson, String query, int page);

  /// 获取书籍详情
  Future<String> webbookInfo(String sourceJson, String bookUrl);

  /// 获取章节列表
  ///
  /// [tocUrl] / [bookName] 可选：发现/搜索已带入时传给 Rust，跳过重复拉详情页。
  Future<String> webbookChapters(
    String sourceJson,
    String bookUrl, {
    String tocUrl = '',
    String bookName = '',
  });

  /// 获取章节正文
  Future<String> webbookContent(String sourceJson, String chapterJson);

  /// 判断 URL 是否命中书源 `bookUrlPattern` 正则（契约 §2.17，C7）
  ///
  /// 语义唯一真源在 Rust `legado_fetcher::web_book::matches_book_url_pattern`
  /// （锚定 `^(?:pattern)$` 全匹配，对齐 Kotlin `baseUrl.matches(regex)`）。
  /// Dart 侧**不再自行编译 RegExp**：Dart `RegExp` 与 Rust `regex` 在
  /// lookaround / `\p{...}` / 命名组等语法上不等价，自行实现会与 Rust
  /// 判定分叉（Rust 命中、Dart 抛错被吞 → 落不到书源）。
  ///
  /// 非法 / 超长 / 嵌套过深的 pattern 返回 `false`（Rust 侧静默降级）。
  /// [pattern] 为空时返回 `false`（未配置 pattern 不参与详情直连判定）。
  Future<bool> matchesBookUrlPattern(String pattern, String url);

  /// 流式书源调试（对齐 Kotlin Debug.Callback.printLog）
  ///
  /// 每条 Map：`state`（int）/ `msg`（String）。
  /// `state=-1` 失败、`1000` 完成。
  Stream<Map<String, dynamic>> debugBookSourceStream(
    String sourceUrl,
    String key,
  );

  /// 取消正在进行的书源调试
  Future<void> cancelDebugBookSource();

  // ========== 发现页操作 ==========

  /// 解析 exploreUrl 为分类列表
  ///
  /// [sourceJson] — `@js:` / `<js>` exploreUrl 必填书源 JSON
  Future<List<ExploreCategory>> exploreParseUrl(
    String exploreUrl, {
    String sourceJson = '',
  });

  /// 抓取发现分类的书籍列表
  Future<List<SearchBook>> exploreFetchBooks(
    String sourceJson,
    String url,
    int page,
  );

  /// 写入发现 infoMap（toggle/select 控件，对标 Android InfoMap）
  Future<void> exploreInfoMapPut(String sourceUrl, String key, String value);

  /// 初始化发现 infoMap 默认值（键不存在时写入）
  Future<void> exploreInfoMapEnsureDefault(
    String sourceUrl,
    String key,
    String defaultValue,
  );

  /// 读取发现 infoMap 快照（JSON 对象；UI 回显 toggle/select/text 已存值，
  /// 对齐原版 InfoMap 持久化语义）。加法式新增（2026-08-14 发现页修复 B①）。
  Future<String> exploreInfoMapSnapshot(String sourceUrl);

  /// 执行发现页控件 action JS（对标 Android evalButtonClick）
  ///
  /// 返回 map：`raw` / `actions` / `refreshExplore`。
  Future<Map<String, dynamic>> exploreEvalAction({
    required String sourceJson,
    required String actionJs,
  });

  /// 执行发现页 viewName 动态标题 JS（对标 Android evalUiJs）
  Future<String> exploreEvalUiJs({
    required String sourceJson,
    required String jsStr,
  });

  // ========== 规则解析 ==========

  /// 使用规则解析内容
  Future<String> parseRule(String content, String rule, String ruleType);

  // ========== 网络操作 ==========

  /// HTTP GET 请求
  Future<String> httpGet(String url);

  /// HTTP POST 请求
  Future<String> httpPost(String url, String body);

  /// HTTP GET 二进制响应（F3-14）
  ///
  /// 返回 JSON `{"status": int, "bodyBase64": string, "url": string}`。
  /// [headersJson] 为空时不附加请求头；否则为 JSON 对象字符串。
  Future<String> httpGetBytes(String url, {String headersJson = ''});

  /// 图片下载 + imageDecode 解码（返回 JSON：{ base64, len }）
  ///
  /// 对齐原版 ImageUtils.decodeImageStream：漫画/图片站图片 bytes 经书源
  /// imageDecode JS（配合 jsLib）解密后才可显示；无 imageDecode 规则时
  /// 返回原始图片 base64。[sourceJson] 为书源 JSON（单对象）。
  Future<String> fetchImageWithDecode(String url, String sourceJson);

  /// 读取本地 cbz 漫画单页图片字节（返回 JSON：{ base64, len }）
  ///
  /// [cbz 批 D | 2026-10-03] 与 Rust FFI `cbz_read_page` 对齐：本地 `.cbz`
  /// 书（bookType=LOCAL|image=0x1040）章节正文为 `cbz://<条目名>` 行列表，
  /// 漫画阅读器逐行调用本方法取图后渲染。
  ///
  /// - [path] — 本地书 bookUrl（绝对路径，或相对可迁移标识）
  /// - [entry] — ZIP 条目名（兼容带/不带 `cbz://` 前缀）
  Future<String> cbzReadPage({required String path, required String entry});

  // ========== JS 引擎 ==========

  /// 执行 JS 脚本
  Future<String> evalJs(String script);

  /// 获取 JS 引擎版本
  Future<String> getJsEngineVersion();

  /// 执行正文图片上的书源 `click`/`js` 动作（契约 §2.21，批20-A）
  ///
  /// 对齐参考版 `ReadBookController.kt:677-695`：Rust 侧按 [bookUrl] 查书籍行
  /// 与书源，注入 `source`/`book`/`chapter`/`result`/`baseUrl`/`java` 后执行
  /// [action]。成功返回动作结果字符串；动作抛错/超时/非法返回空串（Rust 侧
  /// 记 debug 日志，不上抛）；无 quickjs 构建抛错。
  ///
  /// - [chapterIndex] — 章节序号（`-1` 表示无章节上下文）
  /// - [imgSrc] — 图片地址（绑定 `result`，目录部分绑定 `baseUrl`）
  Future<String> evalImageAction(
    String bookUrl,
    int chapterIndex,
    String action,
    String imgSrc,
  );

  // ========== 服务器管理 ==========

  /// 启动服务器
  Future<void> startServer({int port = 1122});

  /// 停止服务器
  Future<void> stopServer();

  /// 获取服务器状态
  Future<String> getServerStatus();

  /// 设置服务器端口
  Future<void> setServerPort(int port);

  /// 设置自定义 hosts 映射（契约 §2.20.3，Task #74 加法式新增）
  ///
  /// [hostsJson] 为 JSON 对象 `域名 → 单 IP 字符串或 IP 数组`（对齐原版
  /// `AppConfig.hostMap`）；空串/空对象 = 清除映射恢复系统 DNS。
  /// 应用后网络层 DNS 即时生效，Rust 侧持久化到 `config:customHosts`
  ///（回读经既有 [getConfig]）。非法 JSON/非对象 → Internal 错误。
  Future<void> setCustomHosts(String hostsJson);

  /// 设置独立 MCP 服务端口（契约 §2.22.5，Task #74 加法式新增）
  ///
  /// port>0：启动/重启独立 MCP 服务（合法区间 1024..65530，越界或占用
  /// 报 Internal）；port≤0：停止独立服务。Rust 侧持久化到 `config:mcpPort`
  ///（回读经既有 [getConfig]）。
  Future<void> setMcpPort(int port);

  /// 按书名执行启用封面规则搜封面（契约 §2.4.8，Task #74 加法式新增）
  ///
  /// 返回候选封面 URL 列表（Rust 裸 JSON Array 解析，§1.4 铁律）；
  /// 无启用规则或全部失败返回空列表（非异常）。
  Future<List<String>> searchCoverRules(String name);

  /// 读取封面规则配置（契约 §2.4 F4，对齐 BookCover.getCoverRule）
  ///
  /// 返回 `{enable, searchUrl, coverRule}`；表空时回退默认规则。
  Future<Map<String, dynamic>> getCoverRule();

  /// 保存封面规则（契约 §2.4 F4，对齐 BookCover.saveCoverRule）
  Future<bool> saveCoverRule(Map<String, dynamic> rule);

  /// 删除封面规则配置（契约 §2.4 F4，对齐 BookCover.delCoverRule）
  Future<bool> deleteCoverRule();

  // ========== 书籍格式解析 ==========

  /// 解析 TXT 文件
  Future<List<BookChapter>> parseTxt(String filePath);

  /// 解析 EPUB 文件
  Future<List<BookChapter>> parseEpub(String filePath);

  /// 导出书籍（将章节内容写入文件）
  Future<String> exportBook(String bookUrl, String format, String outDir);

  /// 记录阅读时长（经 readRecordUpsert，对齐原版 ReadRecord）
  ///
  /// [批35b P3-6 契约登记] 本方法**不传 bookUrl**，因此书级开关
  /// `disableReadRecord` 对它不生效（Rust 侧仅在 `bookUrl` 非空时查询）。
  /// 当前无生产调用方（仅契约保留的历史统计入口）；需要书级门控的写路径
  /// 必须走 [putReadRecord] 并传 `bookUrl`。见 API_CONTRACT §2.12 注⑤。
  Future<void> recordReadingTime(String bookName, int seconds);

  // ========== HTTP TTS ==========

  /// 获取所有 HTTP TTS 配置
  Future<List<HttpTts>> getHttpTts();

  /// 获取所有 HTTP TTS 配置（别名）
  Future<List<HttpTts>> getHttpTtsList();

  /// 添加 HTTP TTS 配置
  Future<HttpTts> addHttpTts(HttpTts tts);

  /// 更新 HTTP TTS 配置
  Future<void> updateHttpTts(HttpTts tts);

  /// 删除 HTTP TTS 配置
  Future<void> deleteHttpTts(int id);

  /// 导入 HTTP TTS 配置
  Future<int> importHttpTts(String json);

  /// 导出 HTTP TTS 配置
  Future<String> exportHttpTts();

  /// 设置 HTTP TTS 源启用/禁用（F3-20）
  Future<bool> httpTtsSetEnabled(int id, bool enabled);

  // ========== 音频播放 ==========

  /// TTS 朗读：真实合成并返回本地缓存音频路径（audioPath）
  ///
  /// 返回 Rust 侧合成产物绝对路径（MD5 缓存命中直接复用），调用方
  /// （AudioNotifier）据此做本地文件播放；降级探活路径（合成管线异常
  /// 但引擎可达）无本地落盘产物，返回 null，由调用方按估算时长降级。
  Future<String?> audioSpeak({
    required String text,
    required String engineUrl,
    double speed = 1.0,
    double pitch = 1.0,
    double volume = 1.0,
    String? voiceName,
  });

  /// TTS 真实合成（返回 audioPath/fromCache/contentType，F3-20）
  Future<Map<String, dynamic>> ttsSpeak({
    required String text,
    required String engineUrl,
    double speed = 1.0,
  });

  /// 设置 TTS 音频缓存目录（F3-20）
  Future<bool> ttsSetCacheDir(String path);

  /// 获取章节媒体信息
  ///
  /// 音频书取址（对齐 `AudioPlay` → `WebBook.getContent`）。
  /// 返回 Map 含 `mediaUrl`（可播地址）/ `url` / `isVolume` / `fromCache` 等，见契约 §2.26。
  Future<Map<String, dynamic>> getAudioChapterMedia(
    String bookUrl,
    int chapterIndex,
  );

  /// 获取音频播放进度
  Future<Map<String, dynamic>?> getAudioProgress(
    String bookUrl,
    int chapterIndex,
  );

  /// 保存音频播放进度
  Future<void> saveAudioProgress(
    String bookUrl,
    int chapterIndex,
    int positionMs,
  );

  // ========== 视频弹幕 ==========

  /// 查询某章弹幕数据（契约 §2.49，V-B1 视频弹幕数据链）
  ///
  /// 只读、幂等：读章节 variable 列 `danmaku` 键（对齐原版
  /// `BookChapter.putDanmaku`）；`<10000` 字符直返原文（B 站 XML 或
  /// 内联文本），`≥10000` 字符走大数据文件读回（`RuleBigDataHelp` 同构）。
  /// 无记录 / 书或章不在 DB / 读失败 → `null`（降级不抛——弹幕是增强层
  /// 不是数据源）。写入侧在 Rust 抓取链内部完成（媒体分支副内容捕获），
  /// 不经本接口。
  Future<String?> getVideoDanmaku({
    required String bookUrl,
    required int chapterIndex,
  });

  /// 解析 B 站弹幕 XML 为结构化弹幕项（契约 §2.50，V-B2 视频弹幕解析）
  ///
  /// 纯函数（Rust 侧 `parse_video_danmaku`）：`<d p="时间秒,类型,字号,颜色,...">`
  /// → [VideoDanmakuItem] 列表（按 timeMs 升序）；类型 2/3/8 静默丢弃对齐原版；
  /// type7 保留 JSON 属性原文（V-B2 不渲染，登记边界）；解析失败/非 XML/空
  /// → `null`（对齐原版 SAX 失败→null 静默无弹幕）。Dart 侧仅 JSON 解码。
  Future<List<VideoDanmakuItem>?> parseVideoDanmaku({required String raw});

  // ========== WebDAV 云同步 ==========

  /// WebDAV 列出远程目录
  Future<String> webdavListDir(String configJson, String path);

  /// WebDAV 上传文件
  Future<void> webdavUpload(String configJson, String path, String data);

  /// WebDAV 从本地文件路径读取并上传（契约 §2.28.6，Task #50 加法式新增）
  ///
  /// 大文件场景（如本地书籍上传至远程 books 目录），区别于
  /// [webdavUpload] 的 String data 直传。
  /// 错误码：文件不存在/读取失败 → Io；上传失败 → Net；配置解析失败 → Internal。
  Future<void> webdavUploadFile(
    String configJson,
    String path,
    String localFilePath,
  );

  /// WebDAV 下载文件（仅 UTF-8 文本；二进制请用 [webdavDownloadFile]）
  Future<String> webdavDownload(String configJson, String path);

  /// WebDAV 下载二进制到本地文件（契约 §2.28，2026-08-12 P1-5）
  ///
  /// 对齐远程书库导入；镜像 [webdavUploadFile]。
  /// 错误码：写盘失败 → Io；下载失败 → Net；配置解析失败 → Internal。
  Future<void> webdavDownloadFile(
    String configJson,
    String path,
    String localFilePath,
  );

  /// WebDAV 删除远程文件
  Future<void> webdavDelete(String configJson, String path);

  /// 清理 WebDAV 历史备份（契约 §2.28，批40）
  ///
  /// 对齐原版 `AppWebDav.pruneOldBackups`：只处理严格命名的
  /// `backup_yyyyMMdd_HHmmss[_SSS].json`（大小写敏感；批40b 收紧），
  /// `keepCount = 0` 不清理；先排除 [currentFileName]，再按文件名降序
  /// 保留 `keepCount - 1` 份历史备份；删除键取 PROPFIND href。
  /// 返回 `{"deleted":[..],"failed":[{"name":..,"error":..}]}` JSON；
  /// 单文件删除失败只记入 `failed`，不使整次调用失败。
  Future<String> webdavPruneBackups(
    String configJson,
    String currentFileName,
    int keepCount,
  );

  /// WebDAV 全量同步
  Future<String> webdavFullSync(
    String configJson,
    String localBooks,
    String localSources,
  );

  /// 列出 servers 表全部服务器（契约 §2.28，批8 用户裁决②）
  ///
  /// 返回**裸 JSON 数组**（元素为原版 `Server` 实体：`id`/`name`/`type`/
  /// `config`/`sortNumber`），按 `sortNumber` 升序。对齐原版 `ServerDao.all`。
  Future<String> webdavServersList();

  /// 保存服务器配置（全字段 upsert，契约 §2.28，批8）
  ///
  /// [serverJson] 为 `Server` JSON，返回实际落库 id：id 为 0 时由 Rust
  /// 按当前毫秒分配；负数 id 原样保留（`-1` = 默认 WebDAV 同步账号）。
  Future<int> webdavServerSave(String serverJson);

  /// 删除服务器配置（契约 §2.28，批8）
  ///
  /// 返回是否命中行；目标不存在返回 `false`（不抛错）。
  Future<bool> webdavServerDelete(int id);

  // ========== 下载管理器 ==========

  /// 添加下载任务
  Future<String> downloadAddTask({
    required String bookUrl,
    required String chapterUrl,
    required String chapterTitle,
    required int chapterIndex,
    int priority = 0,
  });

  /// 获取下载统计信息
  Future<String> downloadGetStats();

  /// 获取指定书籍的下载任务
  Future<String> downloadListByBook(String bookUrl);

  /// 暂停所有下载
  Future<void> downloadPauseAll();

  /// 恢复所有下载
  Future<void> downloadResumeAll();

  /// 移除下载任务
  Future<void> downloadRemoveTask(String taskId);

  /// 更新下载进度
  Future<void> downloadUpdateProgress(String taskId, double progress);

  // ========== 段评（书源 ruleReview，对齐原版）==========

  /// 段评摘要（P2-9，对标 loadReviewSummary + parseSummary）
  ///
  /// 返回 JSON `{"counts":{"1":5},"keys":{"1":"paraData"}}`。
  /// 规则缺失/未启用返回空 maps（非异常）。
  Future<String> reviewGetSummary(String sourceJson, String requestJson);

  /// 段评详情分页（P2-9，对标 ReviewDetailDialog + parseDetailPage）
  ///
  /// 返回 JSON `{"items":[...],"nextPageUrl":String?,"hasReplyUrl":bool}`。
  Future<String> reviewGetDetail(
    String sourceJson,
    String requestJson,
    int page,
  );

  /// 按需加载段评回复（上游 #519）
  ///
  /// 返回 JSON 对象字符串 `{"items": [回复列表], "nextPageUrl": String?}`；
  /// 回复条目字段：id/avatar/name/badges/content/imageUrl/audioUrl/time。
  ///
  /// # 参数
  /// - `sourceJson`: BookSource JSON（含 ruleReview）
  /// - `requestJson`: 请求上下文 JSON，支持
  ///   reviewId/paraIndex/paraData/chapterUrl/replyUrl 字段
  /// - `page`: 回复页码（从 1 开始）
  Future<String> reviewGetReplies(
    String sourceJson,
    String requestJson,
    int page,
  );

  // ========== 书籍导出 ==========

  /// 导出书籍（返回 ExportResult JSON）
  Future<Map<String, dynamic>> bookExport({
    required String bookUrl,
    required String format,
    required bool includeToc,
  });

  /// 带选项导出（对齐 ExportBookService / API_CONTRACT §2.43.4）
  ///
  /// [optionsJson] 示例：`{"encoding":"GBK","startChapter":0,"endChapter":9,"fileNameTemplate":"{name} 作者：{author}"}`
  Future<Map<String, dynamic>> bookExportWithOptions({
    required String bookUrl,
    required String format,
    required bool includeToc,
    String optionsJson = '',
  });

  /// 获取导出预览信息
  Future<Map<String, dynamic>> bookExportInfo({
    required String bookUrl,
    required String format,
  });

  /// 直链上传并返回下载直链 URL（契约 §2.51 `directLinkUpload`，批16a）
  ///
  /// 规则 JSON 为 4 字段（参考版口径，camelCase，兼容 snake_case）：
  /// `uploadUrl` / `downloadUrlRule` / `summary` / `compress`。
  /// [content] 与 [filePath] **二选一**（文本内容 / 本地文件路径，单文件上限
  /// 100 MiB）。上传语义（逗号选项 / `fileRequest` 文件部件 / 内存 zip 压缩 /
  /// 下载规则 `@js:` 级联）全部在 Rust 侧执行；失败上抛异常不降级。
  /// 消费方：16b 直链规则配置 Sheet、16c 通用导出目标 Sheet。
  Future<String> directLinkUpload({
    required String ruleJson,
    required String fileName,
    required String contentType,
    String? content,
    String? filePath,
  });

  // ========== 自动任务（auto_task FFI） ==========

  /// 构建书籍更新定时任务
  Future<Map<String, dynamic>> autoTaskBuildBookUpdateTask({
    required String bookUrl,
    required String bookName,
    required String bookAuthor,
    required String name,
  });

  /// 批量更新 cron 表达式
  Future<List<Map<String, dynamic>>> autoTaskUpdateCronBatch({
    required String rulesJson,
    required String idsJson,
    required String cron,
  });

  /// 准备导入任务
  Future<List<Map<String, dynamic>>> autoTaskPrepareImported({
    required String localTasksJson,
    required String importedJson,
  });

  /// 执行任务协议
  Future<Map<String, dynamic>> autoTaskExecute({required String protocolJson});

  /// 带任务 ID 执行任务协议
  Future<Map<String, dynamic>> autoTaskExecuteWithId({
    required String protocolJson,
    required String taskId,
  });

  /// 规范化脚本
  Future<String> autoTaskNormalizeScript({required String script});

  /// 判断书籍是否允许刷新目录
  Future<bool> autoTaskCanRefreshBookToc({
    required bool canUpdate,
    required bool respectCanUpdate,
  });

  /// 查找书籍更新任务
  Future<Map<String, dynamic>?> autoTaskFindBookUpdateTask({
    required String tasksJson,
    required String bookUrl,
    required String bookName,
    required String bookAuthor,
  });

  /// 解析 cron 表达式计算下次执行时间
  Future<int> autoTaskNextDueAt({required String cron, required int fromMs});

  // ========== 自动任务数据库 CRUD ==========

  /// 列出所有自动任务规则（按 customOrder 排序）
  Future<List<Map<String, dynamic>>> autoTaskListRules();

  /// 创建自动任务规则（返回任务 ID）
  Future<String> autoTaskCreateRule({required String ruleJson});

  /// 更新自动任务规则
  Future<void> autoTaskUpdateRule({required String ruleJson});

  /// 删除自动任务规则
  Future<void> autoTaskDeleteRule({required String id});

  /// 根据 ID 查询自动任务规则
  Future<Map<String, dynamic>?> autoTaskFindRuleById({required String id});

  // ========== 音频播放模式（audio FFI） ==========

  /// 将播放模式写入 readConfig JSON
  Future<String> audioWithPlayMode({String? readConfig, required int playMode});

  /// 解析听书书籍
  Future<Map<String, dynamic>?> audioResolvePlayBook({
    String? requestedBookUrl,
    String? cachedBookJson,
  });

  // ========== 压缩包导入 ==========

  /// 导入 ZIP 压缩包中的书籍文件
  Future<Map<String, dynamic>> archiveImportZip({
    required String zipPath,
    required String outputDir,
  });

  /// 导入 RAR 压缩包中的书籍文件
  Future<Map<String, dynamic>> archiveImportRar({
    required String rarPath,
    required String outputDir,
    String? password,
  });

  /// 列出 ZIP 压缩包中的书籍文件名
  Future<List<String>> archiveListZipFiles({required String zipPath});

  /// 列出 RAR 压缩包中的书籍文件名
  Future<List<String>> archiveListRarFiles({
    required String rarPath,
    String? password,
  });

  /// 导入 7z 压缩包中的书籍文件（§2.34 批24）
  ///
  /// 解压后仅取书籍后缀到 [outputDir]；不支持加密/分卷 7z。
  Future<Map<String, dynamic>> archiveImport7z({
    required String sevenZipPath,
    required String outputDir,
  });

  /// 列出 7z 压缩包中的书籍文件名（不解压）
  Future<List<String>> archiveList7zFiles({required String sevenZipPath});

  /// 检测 TXT 文件编码
  Future<Map<String, dynamic>> archiveDetectEncoding({
    required String filePath,
  });

  /// 转换 TXT 文件编码
  Future<Map<String, dynamic>> archiveConvertEncoding({
    required String filePath,
    required String fromEncoding,
    required String toEncoding,
  });

  /// 判断文件是否为压缩包格式
  Future<bool> archiveIsArchive({required String filePath});

  // ========== 正文高亮（highlight FFI） ==========

  /// 新增/更新高亮记录（BookHighlight JSON，time=0 时自动分配），返回 time
  Future<int> highlightAdd({required String highlightJson});

  /// 按主键 time 删除高亮记录，返回是否实际删除
  Future<bool> highlightDelete({required int time});

  /// 按书籍删除全部高亮记录，返回删除数量
  Future<int> highlightDeleteByBook({required String bookUrl});

  /// 按书籍获取高亮列表（BookHighlight 数组 JSON）
  Future<String> highlightListByBook({required String bookUrl});

  /// 按书籍 + 章节索引获取高亮列表（BookHighlight 数组 JSON）
  Future<String> highlightListByChapter({
    required String bookUrl,
    required int chapterIndex,
  });

  /// 全局关键词搜索高亮（BookHighlight 数组 JSON）
  Future<String> highlightSearch({required String keyword});

  /// 获取所有高亮记录（BookHighlight 数组 JSON）
  Future<String> highlightListAll();

  /// 获取所有高亮规则（HighlightRule 数组 JSON，按 sortOrder 升序）
  Future<String> highlightRuleList();

  /// 保存高亮规则（HighlightRule JSON，id=0 时自增新增），返回规则 ID
  Future<int> highlightRuleSave({required String ruleJson});

  /// 按 ID 删除高亮规则，返回是否实际删除
  Future<bool> highlightRuleDelete({required int id});

  /// 按书籍查找启用的高亮规则（HighlightRule 数组 JSON）
  Future<String> highlightRuleFindEnabled({
    required String bookName,
    required String origin,
  });

  /// 按启用高亮规则匹配文本（HighlightRuleMatch 数组 JSON，批34）
  ///
  /// `text` 为待匹配正文；`bookName`/`origin` 用于规则 scope 过滤；
  /// `applyToTitle=false` 取 `applyToBody` 规则、`true` 取 `applyToTitle` 规则；
  /// `maxMatches=null` 用默认上限（10000），`<=0` 返回空数组。
  Future<String> highlightRuleMatch({
    required String text,
    String bookName = '',
    String origin = '',
    bool applyToTitle = false,
    int? maxMatches,
  });

  // ========== 书签标记（book_marking FFI，契约 §2.52，批7b-1） ==========

  /// 按书名+作者取全部章节/全部源的标记（chapterIndex 升序、createdAt 升序）
  ///
  /// 跨源关联键为 `bookName`+`bookAuthor`——换源后标记仍可见可管理。
  Future<List<BookMarking>> getBookMarkingsByBook(
    String bookName,
    String bookAuthor,
  );

  /// 按源地址取标记；[chapterIndex] 非 null 时同时返回该章 `chapterIndex IS NULL`
  /// 的全局标记（对齐参考版 `getForChapterSync`），null 取该书全部章节
  Future<List<BookMarking>> getBookMarkingsForChapter(
    String bookUrl,
    int? chapterIndex,
  );

  /// 保存书签标记，返回落库后的完整对象
  ///
  /// `id` 为空串由 Rust 生成 UUID v4；`createdAt<=0` 补当前毫秒；
  /// `updatedAt` 恒写当前毫秒；`anchorJson` 必填（空 → BridgeError）。
  Future<BookMarking> saveBookMarking(BookMarking marking);

  /// 按主键删除标记（不存在为 no-op）
  Future<void> deleteBookMarking(String id);

  /// 更新启用状态与 updatedAt（不存在为 no-op）
  Future<void> setBookMarkingEnabled(String id, bool enabled);

  // ========== 应用日志（appLog FFI） ==========
  // [审计修复 §1.2] 补齐契约 §2.38 已交付但接口缺失的 appLog* 五方法 — QoderCN

  /// 推送一条应用日志（对齐 Android AppLog.put；空消息由 Rust 侧短路忽略）
  ///
  /// [level] 取值：`message` / `crash` / `http`（对齐契约 §2.38）。
  Future<void> appLogPush({required String level, required String message});

  /// 获取指定级别的日志列表（JSON 数组，最新在前）
  ///
  /// 每项字段：`timestamp`（毫秒）/ `level` / `message`。
  Future<String> appLogList({required String level});

  /// 清空指定级别的日志
  Future<void> appLogClear({required String level});

  /// 清空全部级别日志（对齐 #543 AppLog.clear + HttpLogStore.clear）
  Future<void> appLogClearAll();

  /// 导出全部日志为格式化文本（时间升序，64_000 字符截断，对齐 #543）
  Future<String> appLogExport();

  // ========== 规则订阅（rule_sub FFI，Task #89） ==========

  /// 获取规则订阅列表（按 customOrder 排序，对齐 Kotlin RuleSubDao.all）
  ///
  /// 每项字段：`id` / `name` / `url` / `type`（0 书源 / 1 订阅源 / 2 替换规则）/
  /// `customOrder` / `autoUpdate` / `update`（最后更新时间戳）/
  /// `updateInterval`（小时）/ `silentUpdate` / `js`? / `showRule`? / `sourceUrl`?。
  Future<List<Map<String, dynamic>>> ruleSubList();

  /// 新增/更新规则订阅（RuleSub JSON；id>0 且存在则更新，否则新增）
  Future<bool> ruleSubSave({required String subJson});

  /// 删除规则订阅，返回是否实际删除
  Future<bool> ruleSubDelete({required int id});

  /// 切换规则订阅启用状态，返回记录是否存在
  Future<bool> ruleSubSetEnabled({required int id, required bool enabled});

  /// 拖拽排序：按新顺序 ID 列表重写 customOrder（0 起）
  Future<bool> ruleSubUpdateOrder({required List<int> ids});

  /// 检查更新（返回检查结果 Map：
  /// `id` / `url` / `name` / `dueForUpdate` / `hasUpdate` / `remoteVersion` / `error`）
  Future<Map<String, dynamic>> ruleSubCheckUpdate({required int id});

  /// 应用更新（返回应用结果 Map：
  /// `id` / `url` / `success` / `itemsAdded` / `itemsUpdated` /
  /// `itemsRemoved` / `totalItems` / `error`）
  Future<Map<String, dynamic>> ruleSubApplyUpdate({required int id});

  // ========== 高亮标签规则（highlightTagRule FFI，契约 §2.57，批3） ==========
  // 参考版 HighlightTagRule：书籍详情页标签按正则分组高亮（审核 P0-2 整改）

  /// 取全部高亮标签规则（按 `order` 升序、同值按 `id`）
  ///
  /// HighlightTagRule 数组 JSON，元素键 `{id, title, pattern, enabled, order}`
  /// （`enabled` 为布尔）。
  Future<String> highlightTagRuleList();

  /// 保存高亮标签规则并返回 id
  ///
  /// `ruleJson` 为单对象 JSON；`id=0` 自增插入，`id>0` 按主键 upsert
  /// （对齐 [highlightRuleSave] 的 INSERT OR REPLACE 惯例）。
  /// JSON 非法/缺字段返回错误。
  Future<int> highlightTagRuleSave({required String ruleJson});

  /// 按 id 删除高亮标签规则，返回是否实际删除了行
  Future<bool> highlightTagRuleDelete({required int id});

  /// 详情页标签高亮求值
  ///
  /// `tagsJson` 为字符串数组 JSON（如 `["科幻","校园"]`）；仅启用规则参与，
  /// 按 `(order, id)` 升序，每个标签取第一条命中规则归组（首命中即 break），
  /// 未命中标签入 `regular`；正则非法的规则静默跳过。
  /// 返回 `{"highlighted":[{"title":String|null,"labels":[String]}],"regular":[String]}`。
  Future<String> highlightTagRuleEvaluate({required String tagsJson});

  // ========== 标签分组规则（tagGroupRule FFI，契约 §2.58，批3） ==========
  // 参考版 TagGroupRule：标签正则命中 → 自动加组（审核 P0-2 整改）

  /// 取全部标签分组规则（按 `order` 升序、同值按 `id`）
  ///
  /// TagGroupRule 数组 JSON，元素键 `{id, pattern, groupName, order}`。
  Future<String> tagGroupRuleList();

  /// 保存标签分组规则并返回 id（`id=0` 自增插入，`id>0` 按主键 upsert）
  ///
  /// **不立即触发归组**（按需调用 [tagGroupRuleSync] / [tagGroupRuleApplyToBook]）。
  Future<int> tagGroupRuleSave({required String ruleJson});

  /// 按 id 删除标签分组规则，返回是否实际删除了行
  ///
  /// **不级联删除已建组与书籍组归属**（对齐参考版）。
  Future<bool> tagGroupRuleDelete({required int id});

  /// 全量同步：对书架全部书籍应用规则（按需建组 + OR 掩码 + 回写变化书籍，
  /// 单事务），返回组掩码发生变化的书籍数
  ///
  /// 归组语义：`finalGroup = book.group | newGroupMask`——只加组、
  /// 不摘手动分组（对齐参考版 `applyTagGroupRules`）。
  Future<int> tagGroupRuleSync();

  /// 单书归组（参考版 `applyTagGroupRulesForBook` 轻量版），
  /// 返回该书组掩码是否变化；书不存在返回 `false`
  Future<bool> tagGroupRuleApplyToBook({required String bookUrl});
}
