# Rust 核心轨功能/语义覆盖度审计（线2）

> 审计日期：2026-12-26 ｜ 审计角色：线2（Rust 核心轨功能/语义覆盖度，只读审查）
> 本仓基线：`D:\OH-WorkSpace\LegadoTeam\legado` HEAD `bb5713dc34`（版本 2.0.520+521）
> 参考版（行为基线）：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（本地已同步 main@`bba5c64`）
> Android 原版（语义交叉核对）：`D:\OH-WorkSpace\LegadoTeam\legado-upstream` main@`531f9fbf07`
> FFI 契约：`docs/API_CONTRACT.md`（2283 行；结论均以源码复核，不照抄文档）

**方法与边界**

- 只读源码核对：未运行 `cargo build/test`、`flutter test`、任何设备命令；未修改除本报告以外的任何文件。
- 逐域核对方式：参考版关键类/入口 → 我方 Rust 对应 crate/文件/行号 → 覆盖判定 → 证据（含既有测试文件行号）。
- 判定图例：✅ 语义覆盖（有源码 + 测试证据）/ 🟡 部分覆盖（核心路径可用、存在明确语义缺口）/ ❌ 未覆盖 / ⛔ 有意偏离或参考版独有（未授权/另行排期）
- 严重度口径：P0＝阻断主流程/数据损坏/安全；P1＝核心语义缺陷或平台功能不可用（用户可感知）；P2＝次级语义缺口/兼容面缺口；P3＝卫生项/已登记差异。
- 说明：参考版除「原版 + 授权功能」外还带有一批**参考版独有扩展**（AI 对话、BGM 语音、首页模块、大纲/人物关系、云 TTS/声音角色等，加上参考版重构的阅读记录明细/会话两表共 41 张表；见 §2 域末）。按 `AGENTS.md` 重构红线，这些默认不在当前授权范围，本报告在总表末行单列，不混入核心完成度。

---

## 0. 结论摘要

### 0.1 总体完成度估计

| 口径 | 估计 | 说明 |
|---|---:|---|
| **重构授权范围的主线核心逻辑**（书源规则/JS/网络/书籍/搜索/媒体/备份/Web/净化规则） | **≈ 90%**（加权 91%） | 8 个域中 2 域 ✅、6 域 🟡；无 ❌ 域（授权范围内）；无 P0 缺口；P1 缺口 4 组 |
| **参考版全部非 UI 核心**（含参考版独有扩展：AI/BGM/语音角色/首页模块/知识大纲/阅读记录明细会话等 41 张表） | **≈ 65–70%** | 参考版独有扩展基本未落地（多按红线不新增）；授权在案的 AI 摘要链仍未排期 |
| **防假成功/假实现** | 高 | 全 `legado-*/src` 仅 1 处 TODO（`frb_generated.rs:12907`，生成代码）；未发现生产路径「返回成功不做实事」；发现的占位集中在测试用 Noop / 无 quickjs 编译档 / 平台条件桩（详见 §4） |

### 0.2 关键发现（Top 8）

1. **书源请求链的 URL 选项落地不全**（P1）：`AnalyzeUrl` 能解析 `webView` / `webJs` / `webViewDelayTime` / `bodyJs` / `dnsIp` / `proxy`（`legado-parser/src/analyze_url.rs:227-252`、`1063-1172`），但 `legado-fetcher/src/web_book.rs` 的 `fetch_page`（`:1131-1246`）**完全不消费**这些字段；书源源的 `proxy` 头被剔除后仅在 RSS 列表路径生效（`web_book.rs:1144-1149` 注释自述「书源链路 per-request 代理接线不在本批范围」；唯一消费点 `legado-fetcher/src/rss/request.rs:252-258`）。参考版在 `AnalyzeUrl.kt:466-490`（webView/webJs/delayTime）、`:523-524`（bodyJs）、`:623-655`（dnsIp + getClient）、`:710`（getProxyClient）全部生效。
2. **JS 宿主 `java.ajax`/`connect`/`httpGet` 族绕过 `AnalyzeUrl`**（P1）：`legado-js/src/host_api/network.rs:594-690` 直接解析简化 `HttpOptions`（`:39-55` 仅 url/method/headers/body/timeout_ms），**无** `charset` / `type:"hex"` / `retry` / `followRedirects` / `proxy` / 模板 `{{}}`/`@js:` 求值 / `data:` URI；响应体走 `LegadoClient::get` → `collect_response` 的 `response.text()`（`legado-net/src/client.rs:1300-1325`，仅荣 Content-Type 头 charset/UTF-8，**无 HTML meta charset 探测/chardet**），与参考版 `OkHttpUtils.kt:97`（`EncodingDetect.getHtmlEncode`）+ `AnalyzeUrl` 解码链存在语义差。
3. **Android/iOS 平台 RAR 书籍导入为明条件桩**（P1）：`legado-book/src/archive.rs:571-582`、`:707-716` 在 `target_os = android/ios` 时 `import_rar_file` / `list_rar_book_files` 恒返回「当前平台暂不支持 RAR 解压」；参考版 Android 经 `LibArchiveUtils.kt`（libarchive）支持 RAR/7z/ZIP。桌面端与 JS 宿主（`legado-js/src/host_api/archive_utils.rs`，仅 RAR5）实现不同口径。
4. **参考版/原版数据模型有少量字段未建模**（P2）：`Book` 缺 `remark`、`listIntro`（参考版 `Book.kt:73,138`；`BookDao` 用 `ifnull(customIntro, ifnull(listIntro, intro))` 作简介兜底）→ 备份/恢复不保真且简介兜底语义缺失（`legado-core/src/models/book.rs:170-303`、`legado-db/src/schema.rs:198-242`）；`HttpTts` 缺 `speed`、`synthesisThreadCount`（参考版 `HttpTTS.kt:35-46`；`legado-core/src/models/misc.rs:352-379`、`schema.rs:776-792`）；`RssSource` 缺 `redirectPolicy`（参考版 `RssSource.kt:117`）。
5. **JS 宿主 API 有 19 个参考名未注册**（P2）：15 个已弃用 AES/DES/TripleDES 别称（`aesDecodeToByteArray`/`aesEncodeToBase64String`/`desDecodeToString`/`tripleDESDecodeStr` 等，参考 `JsEncodeUtils.kt:108-437`）+ `HMacHex` + 3 个字节读取 `getZipByteArrayContent`/`getRarByteArrayContent`/`get7zByteArrayContent`（参考 `JsExtensions.kt:909/937/955`）；`cache` 对象缺 `get(key, onlyDisk)`/`getInt`/`getLong`/`getDouble`/`getFloat`/`getByteArray`（参考 `CacheManager.kt:58-149`）；`cookie` 全局缺 `clear()`。对照参考 `JsExtensions`+`JsEncodeUtils` 共 93 个方法名，我方 `quickjs_impl.rs` 注册名 177 个（含 Rhino 模拟层）；按去重方法名集合差集实算缺 19 个。
6. **自动任务协议与 Android 原版不一致**（P3）：原版 `AutoTaskProtocol.kt:30-56,94-105` 为「JS 脚本返回 actions JSON，`type:"refreshtoc"/"notify"`（小写）」，且 `notify` 走安卓通知；我方 `TaskAction` 为 PascalCase 枚举（`legado-core/src/auto_task.rs:17-30`），`Notify` 固定失败（`:179-181`），`Backup` 只写 JSON 备份（不上 WebDAV/不注入 prefs/不做保留清理）。另注：参考版 3.26.x **无自动任务整个功能**（find 零命中）——此差异主要对 Android 原版，非当前行为基线。
7. **原版 Web 兼容面差一条 WS 路径**（P2）：`legado-server/src/ws/original.rs:137` 登记 `/searchBook` 未挂载（原版 `WebSocketServer.kt`、参考版 `KtorServer.kt:164` 均有）；其余 40 条 HTTP legacy 路径（`legado-server/src/legacy/mod.rs` 静态扫描 = 40 路径，对应原版 `HttpServer.kt` 路由表全覆盖）已对齐。
8. **测试面健康**：Rust 工作区 9 crate、源码 33 万行；静态计数 `#[test]` 4625 + `#[tokio::test]` 551 = **5176 个测试函数**；`.github/workflows/rust-ci.yml` 跑 `cargo fmt`/`check`/`clippy (默认+quickjs)`/`test --workspace`/quickjs 四包（js/fetcher/ffi/server）/`cargo audit`。`legado-ffi/tests/` 有 24 个集成测试文件（含 `capability_sweep.rs` 916 源静态能力对账、`rss_*_loopback.rs` 回环、`backup_restore_runtime_vars.rs` 等）。

---

## 1. 功能域覆盖度总表

| # | 功能域 | 判定 | 参考版关键类/入口 | 我方 Rust 对应位置 | 测试/证据 | 主要缺口 |
|---|---|---|---|---|---|---|
| 1 | 书源规则引擎（搜索/发现/详情/目录/正文：CSS/XPath/JsonPath/Regex/JS/WebJs、分页、预处理） | ✅（含 P1–P2 缺口） | `model/analyzeRule/AnalyzeRule.kt`(982)、`AnalyzeByJSoup.kt`(524)、`AnalyzeByXPath.kt`(155)、`AnalyzeByJSonPath.kt`(172)、`AnalyzeByRegex.kt`(57)、`RuleAnalyzer.kt`(377)；`model/webBook/BookList.kt`、`BookInfo.kt`、`BookChapterList.kt`、`BookContent.kt`、`WebBook.kt`、`RelatedBooks.kt` | `legado-parser/src/analyze_rule.rs`(5012：`AnalyzeRule:255`，`get_strings:552`、`get_string:1117`、`get_elements:1161`、`@@:2009`；`replaceFirst:2613-2691`)；`analyze_url.rs`(3723)；`html.rs`(2128)、`xpath.rs`(650)、`jsonpath.rs`(340)、`regex_engine.rs`(254)、`rule_analyzer.rs`(771)；`legado-fetcher/src/web_book.rs`(10309：`search:1796`、`get_book_info:2011`、`get_chapters:2110`、`get_content_with_meta:2173`、分页:3979、副内容:4192)；`explore.rs:130`；`legado-js/src/js_source/*`（upstream JS 源） | `analyze_rule.rs` 单测 335 个（parser crate 合计）；`legado-ffi/src/api/search.rs` 单测（多书源/取消/落库）；`legado-ffi/tests/capability_sweep.rs`；`legado-fetcher/src/web_book.rs` 自测 | G-01 URL 选项 5 字段未消费；G-02 代理仅 RSS；G-10 `contentBatch` 未实现(upstream)；G-14 JS bindings 缺 `fromBookInfo`/`infoMap`；G-18/G-19 两处已登记差异 |
| 2 | JS 引擎面（QuickJS 宿主 API 对照 Rhino 暴露面） | 🟡 | `help/JsExtensions.kt`(1220，93 方法名)、`help/JsEncodeUtils.kt`(528)、`model/SharedJsScope.kt`(105)、`help/rhino/NativeBaseSource.kt`、`model/analyzeRule/AnalyzeRule.kt:832-860`(evalJS bindings)、`help/CacheManager.kt`、`help/http/CookieStore.kt` | `legado-js/src/host_api/quickjs_impl.rs`(8391：`register_all_apis:169`，177 个注册名，含 Packages/Jsoup/Response/MessageDigest 等 Rhino 模拟层)、`host_api/{network,cookie_store,cache_store,variable_store,crypto_api,symmetric_crypto,asymmetric_crypto,archive_utils,file_utils,font_api,encoding,html_parse,...}.rs`；`legado-js/src/{engine,engine_cache,sandbox,scope,login_check}.rs`；`legado-fetcher/src/source_setup.rs:78,432`（cookie/cache/source 绑定） | `legado-js` 单测 874（quickjs 档）；CI 跑 `-p legado-js --features quickjs`；`legado-ffi/tests/cookie_http_js_writeback.rs`、`login_check_context.rs` | G-03 JS HTTP 绕过 AnalyzeUrl/缺 meta 解码；G-05 19 个 API 缺名；G-06 cache/cookie 辅助方法缺；G-08 源级 TTS 模板变量未注入 JS（部分）；G-14 evalJS bindings 缺 2 项；G-26 遗留项 |
| 3 | 网络层（AnalyzeUrl / concurrentRate / retry / callTimeout / 重定向 / 代理 / Cookie 罐） | 🟡 | `model/analyzeRule/AnalyzeUrl.kt`(1073)、`help/ConcurrentRateLimiter.kt`(140)、`help/http/{OkHttpUtils,DecompressInterceptor,SSLHelper,CookieStore,CookieManager,StrResponse,BackstageWebView}.kt` | `legado-parser/src/analyze_url.rs`(3723)；`legado-net/src/{client(3500),rate_limit(570),retry(312),proxy(693),cookie_jar(571),cookie_store(1024),custom_hosts(365),ssl_config(181),middleware(258),user_agent(393),timing(268),webdav(1540),rule_update_client(632),...}.rs`；`legado-fetcher/src/analyze_request.rs`(933：`retry/followRedirects/timeout` 汇聚点)、`rate_limit.rs`(570) | `legado-net` 单测 309；`legado-fetcher/src/analyze_request.rs` 回环单测（retry/followRedirects/timeout）；`legado-parser` analyze_url 335 单测 | G-01/G-02 代理/webView/bodyJs/dnsIp 未在书源链消费；G-03 JS HTTP 无 charset 选项/meta 解码；G-20 Cookie `Max-Age=0` 未实现；G-26 `serverID` 无 Rust 消费（Dart 处理） |
| 4 | 书籍/书架/章节/缓存数据链（DB 仓储、章节缓存、预下载、离导出/TXT 解码） | 🟡 | `data/AppDatabase.kt`(482)、`data/dao/*`、`data/entities/Book.kt`(515)/`BookChapter.kt`/`BookGroup.kt`/`BookSource.kt`、`help/book/{ContentProcessor,ContentHelp,BookHelp,BookExtensions}.kt`、`model/localBook/*`（Epub/Txt/Mobi/Pdf/Umd/LocalBook）、`service/{CacheBookService,ExportBookService,DownloadService}.kt`、`model/cache/{CacheDownloadQueue,CacheDownloadStateStore,ExplicitCacheBookFifo}.kt`、`data/repository/Cache...`、`data/repository/ReadRecordRepository.kt`(990)/`data/entities/readRecord/*` | `legado-db/src/{schema.rs:194-910,repository/（33 个仓储）,connection.rs,migration/}`；`legado-book/src/{epub,txt,mobi,pdf,umd,cbz,archive,encoding,export,txt_cache,txt_search}.rs`；`legado-core/src/{cache_book,download_manager,book_help,content_processor,chinese_convert,html_formatter,layout}.rs`；`legado-ffi/src/api/{bookshelf,reader,cache_api,cache_download_api,book_import,archive_import_api,book_export,read_record_api}.rs` | `legado-db` 539 单测 + `tests/integration_test.rs`；`legado-book` 265；`legado-ffi/src/api/cache_download_api.rs` 回环+断点重试测试（`:1033-1900+`）；`legado-ffi/tests/refresh_chapter_cache_semantics.rs`、`local_book_lazy_toc_fields.rs` | G-04 Android/iOS RAR 桩；G-07 `Book.remark/listIntro` 缺；G-08 `HttpTTS.speed/synthesisThreadCount` 缺；G-15 `RssSource.redirectPolicy` 缺；G-15b 编码检测非 ICU4J（登记偏差）；**G-29 阅读记录明细/会话表（`readRecordDetail`/`readRecordSession`）未建模**；G-21/G-22 局部 |
| 5 | 搜索生命周期（搜索键、取消、结果落库、书架过滤） | ✅ | `ui/book/search/*`、`data/repository/SearchRepository.kt`、`data/dao/{SearchBookDao,SearchKeywordDao,SearchContentHistoryDao}.kt`、`domain/usecase/{SearchBooksUseCase,SaveSearchBooksUseCase,ChangeSourceSearchUseCase}.kt`、`model/Search Book`（参考版无 SearchModel 类，`BookSearchScope.kt`） | `legado-ffi/src/api/search.rs`(6051：`WebSourceSearcher:193`、`search_books:245`、`precise_search:333`、`multi_source_search:390`、`cancel/pause/resume:473-500`、`clear_expired_search_books:503`、`run_multi_stream:615`、`load_search_sources:1137`、`persist_search_books:955`、`ReadRecordIndex/annotate_results:974-1070`)；`legado-core/src/{search_engine,search_aggregate,shelf_search}.rs`；`legado-db/src/repository/{search_book_repository,search_keyword_repository}.rs` | `legado-ffi/src/api/search.rs` 内嵌大量单测（精确搜索/落库/取消/标注/过期清理）；`legado-ffi/tests/search_aggregate_fixture.rs`；`legado-core/search_engine.rs` 单测 | 无实质缺口（搜索作用域/分组过滤由 Dart 传 `source_urls_json`；跨源去重/排序按契约放 Dart，`search_aggregate.rs` 单一真源）；G-24 遗留 Noop 框架（非生产） |
| 6 | 朗读 TTS 数据链、媒体（音频缓存/HLS/视频） | 🟡 | `service/{HttpReadAloudService(2149),TTSReadAloudService(803),AudioPlayService(755),BaseReadAloudService(2149)}.kt`、`model/{ReadAloud(440),AudioPlay(481),CacheBook(833)}.kt`、`help/TTS.kt`、`help/readaloud/**`（cast/effect/playback/segment/speech/resolve，参考版扩展）、`data/entities/{HttpTTS,ReadAloudAudioDownload,CloudTtsEngineEntity,BookVoice...}.kt` | `legado-core/src/{tts_speak(532),read_aloud(740),audio(529),audio_preload,audio_skip_policy}.rs`；`legado-ffi/src/api/{audio_cache_api(6063),hls_playlist(2638),tts_speak_api(143),audio_api(877),video_api(1177),http_tts_api}.rs`；`legado-core/src/{video_state(774),manga_state(905)}.rs` | `legado-ffi/src/api/audio_cache_api.rs` 自测（HLS/断点/取消/锁，~5000 行测试）；`hls_playlist.rs` 解折/选档测试；`legado-core/audio_skip_policy` 单测 | G-08 `HttpTTS.speed/synthesisThreadCount`；G-09 TTS URL 仅 4 占位符、无 AnalyzeUrl/JS/headers；G-21 HLS 两标签未实现；G-28 参考版扩展（多角色/云 TTS/音效/BGM）未实施（⛔） |
| 7 | 备份恢复（逐表忽略/WebDAV）与 Web 服务（HTTP API 面） | 🟡 | `help/storage/{Backup,Restore,BackupConfig,BackupAES,RestoreConfigNormalizer,BookRestorePlanner}.kt`、`help/{AppWebDav,WebDavManager}.kt`、`data/repository/{BackupRestoreRepository,WebDavBackupRepository}.kt`、`lib/webdav/WebDav.kt`、`web/KtorServer.kt`、`web/socket/{BookSearchWebSocket,BookSourceDebugWebSocket,RssSourceDebugWebSocket}.kt`（+ 原版 `HttpServer.kt` / `WebSocketServer.kt`） | `legado-ffi/src/api/{backup_api(11720),webdav_api(980)}.rs`；`legado-net/src/{webdav(1540),remote_book(534),rule_update_client(632)}.rs`；`legado-server/src/{routes.rs,legacy/（40 路径）,handlers/（22 文件）,ws/（original.rs 等）,web_assets.rs}` | `legado-ffi/src/api/backup_api.rs` 自测（逐表忽略 C1 `:653-740,6238-6570`；zip/加密/媒体；排除表守卫 `:11615-11710`）；`legado-ffi/tests/backup_restore_runtime_vars.rs`、`server_*.rs`；`legado-server` 508 单测 | G-11 `/searchBook` WS 未挂载；G-12 zip 恢复跳过 5 个设置文件；G-13 `/api/sources/check` 简化校验链；G-28 参考版独有表不入备份（⛔） |
| 8 | 替换净化 / 字典 / 高亮规则 / RSS / 登录（loginCheckJs）/ 自动任务 | 🟡 | `help/book/ContentProcessor.kt`、`help/ReplaceAnalyzer.kt`、`data/entities/{ReplaceRule,DictRule,HighlightRule}.kt`、`ui/dict/*`、`model/rss/Rss.kt`、`help/source/{RssParserDefault,RssParserByRule,*Login*,SourceVerificationHelp}.kt`、`help/rhino/NativeBaseSource.kt`、原版 `model/AutoTask*.kt`（参考版无自动任务） | `legado-core/src/{content_processor(2514),regex_safe(666),source_login,login_ui_v2(721),verification_channel,auto_task(2427),cron}.rs`；`legado-js/src/{replace_rule_js(1147),login_check(521)}.rs`；`legado-ffi/src/api/{replace_rule_api(1282),dict_api(995),highlight_api(1029),rss(1177),rss_web_bridge(2082),source_login_v1_api,source_login_v2_api,source_callback_api,source_check_api(1859),auto_task_api(1253)}.rs`；`legado-fetcher/src/{rss/*（4118）,source_check(1593)}.rs` | `legado-ffi/src/api/replace_rule_api.rs` 单测（`preview_replace_rule:256`、`apply_replace_rules_to_source:209`）；`highlight_api.rs` 规则匹配测试；`legado-fetcher/src/rss/*` 218 单测；`legado-ffi/tests/{replace_rule_js_web_parity,rss_*_loopback}.rs`；`auto_task` 单测 `:1539-1620` | G-15 `redirectPolicy`；G-16 字典扁平化/phonetic 空（登记）；G-17 自动任务协议/Notify/Backup 局限；G-23 RelatedBooks 变量缺口；G-25 回调注册表未接线；G-28 高亮标签规则等参考独有未实现 |
| 附 | **参考版独有扩展**（AI 对话/摘要、BGM、声音角色/云 TTS/音效、首页模块、知识/大纲/人物关系、章节语音、精确页数、高亮标签规则、标签组规则、正则角色、全文搜索历史等，以及参考版阅读记录明细/会话表，共 41 张表及对应仓储/用例） | ⛔ / 待排期 | `data/entities/{Ai*,Bgm*,Voice*,Homepage*,BookKnowledge,BookOutlineNode,BookCastMemory,ChapterSpeech*,ExactChapterPageCountEntity,HighlightTagRule,TagGroupRule,RegexCast*,TranslationCache}.kt`、`data/entities/readRecord/{ReadRecordDetail,ReadRecordSession}.kt` 等；`data/repository/ReadRecordRepository.kt`；`domain/usecase/TranslateChapterUseCase.kt` 等 | 未建模（`legado-db/src/schema.rs` 与参考版表集差集 41 张，见 §2 末）；其中授权在案并已落地的：`book_character_profiles`（`legado-db`、`legado-ffi/src/api/book_character_api.rs`、契约 §2.56）与 RelatedBooks（`related_books_api.rs`，契约 §2.55）；AI 摘要在案未排期 | 参考版独有/重构表 41 张不在 Rust（含 G-29 阅读记录明细/会话）；`Book.kt` 参考独有字段 `homepageModules`（`BookSource`）、`folderName`（`Book`）未建模 | 按红线不新增（未授权项）；授权在案的 AI 摘要链未排期（Active 计划低优候选 2）；阅读记录明细/会话需按参考版行为裁决（G-29） |

**判定统计**：8 个授权域中 **✅ 2 个**（规则引擎、搜索生命周期；其中规则引擎带 P1/P2 缺口仍给 ✅ 级覆盖）、**🟡 6 个**（JS/网络/书籍数据链/媒体/备份 Web/规则组）、**❌ 0 个**；参考版独有扩展另计 ⛔。

**加权完成度计算**：域1 20%×95 + 域2 15%×92 + 域3 15%×88 + 域4 15%×92 + 域5 10%×95 + 域6 10%×85 + 域7 8%×90 + 域8 7%×88 = **≈ 91%（取整 90%）**。

---

## 2. 分域核对明细

### 域1：书源规则引擎 ✅

**覆盖证据**

- RuleType 覆盖 Css/Xpath/Json/Regex/Js/WebJs/Auto：`legado-parser/src/analyze_rule.rs:235-253`；`@@` 原样返回：`:2009,2448`；`##pattern##replacement###`（含 replaceFirst）：`:2613-2691` 与单测 `:4151-4490`；`@put/{key}` / `@get:{key}`：`:278-289,573`；`{{…}}` 模板与 `@js:`/`<js>` 链：`:579-945`；`@css:/@xpath:@json:/@regex:` 前缀：`:542-551` 注释与实现；JS 绑定注入 `result/src/baseUrl` 等：`:267-275`。
- HTML（Jsoup 模拟）：`legado-parser/src/html.rs:532-1164`（伪类 `:contains/:has/:eq/:matches`、bracket 索引、属性/文本/html 提取、链式、table 片段）；单测 100+（`:1341-2000+`）。
- XPath：`legado-parser/src/xpath.rs`（sxd-xpath + 节点序列化/属性/文本）；JsonPath：`jsonpath.rs:48-200`（负索引/过滤/递归/切片/并集）；Regex：`regex_engine.rs` + `legado-core/src/regex_safe.rs:1-666`（Java 方言适配 + 超时）。
- 业务链：搜索/发现/详情/目录/正文均真实现（`legado-fetcher/src/web_book.rs` 10.3k 行）：搜索 `:1796`；详情（`bookInfoRule` init/name/author/kind/wordCount/lastChapter/intro/coverUrl/tocUrl/canReName/downloadUrls）：`:1556-1770`；目录（`tocRule` chapterList/name/url/isVolume/isVip/isPay/updateTime/nextTocUrl/formatJs/preUpdateJs/分页/并发）：`:2110-3000`；正文（content/nextContentUrl 分页/并发、subContent、title 链、replaceRegex、webJs/sourceRegex）：`:2173-2430`、`fetch_paginated_content:3979`、`fetch_sub_content:4192`；`content_batch` 仅模型（见 G-10）。
- 参考版专属/新版规则功能：`relatedBooks` 已实现（`legado-ffi/src/api/related_books_api.rs:100`）；`imageDecode`（`legado-ffi/src/api/image_api.rs:62`）；`payAction`（`pay_action_api.rs:39`）；`callBackJs`（`source_callback_api.rs:84-105`）；`preUpdateJs`（`pre_update.rs:14`）；`webJs`/`sourceRegex`（`web_book.rs:3480-3580`）；发现页 `type/select/action/chars/style` 解析（`legado-core/src/explore.rs:96-200`）；JS 单文件源（`legado-js/src/js_source/*`，upstream 功能）。
- 规则引擎不存在「占位解析」：`rules` 单测覆盖 replaceFirst 无匹配空串、跨度感知 `##`、`@get` 展开、模板回填等（`analyze_rule.rs:4151-4500`）。

**缺口**

- G-01（P1）：URL 选项 `webView`/`webJs`/`webViewDelayTime`/`bodyJs`/`dnsIp` 未在请求层消费（见 §3）。
- G-02（P1）：书源链 `proxy` 未消费（同 §3）。
- G-10（P2）：`contentBatch`/`maxBatchSize` 只有模型与入库往返（`legado-core/src/models/rule/content_rule.rs:37-55`；`legado-db/src/repository/book_source_repository.rs:555-581` 测试），执行层无任何 `getContentBatch`/批量正文实现（全仓 grep 零命中；upstream `BookSource.kt:244-258`、`ContentRule.kt:25-26` 有，参考版无此字段）；upstream JS 源校验要求 `maxBatchSize` 与 `getContentBatch` 配对（`legado-upstream/.../JsSourceConfig.kt:182-208`），我方 `legado-js/src/js_source/js_source_config.rs:28-30,230-265` 未校验。
- G-14（P2）：`AnalyzeRule` 的 JS bindings 缺 `fromBookInfo`、`infoMap`（参考 `AnalyzeRule.kt:845-846`）；我方 `analyze_rule.rs:267-275` 仅注入 `result/src/baseUrl` 等，调用方补充 `chapter/title/source/book`（`web_book.rs` 若干），`fromBookInfo`/`infoMap` 全仓零注入（grep 0）。影响：依赖 `fromBookInfo`/`infoMap` 的规则（离发现→详情判定/发现 infoMap 变量）取值 undefined。
- 已登记小差异：去重标题第二分支未实现（`legado-core/src/content_processor.rs:13`）；在线 TXT replaceRegex 后全角缩进未实现（`legado-fetcher/src/web_book.rs:4255`）。

### 域2：JS 引擎面 🟡

**覆盖证据**

- QuickJS 真实引擎 + 沙箱（内存上限/超时/中断）：`legado-js/src/engine.rs`（`StubJsEngine:169` 仅无 quickjs 编译档）；`sandbox.rs`；`engine_cache.rs`（LRU/按源 tag）；`js_source/*`；`login_check.rs:129`；`replace_rule_js.rs`。
- 宿主 API：`quickjs_impl.rs:169-256` 注册 25 组 API；静态提取注册名 **177 个**（含 `ajax/ajaxAll/ajaxTestAll/connect/connectNR/webView*/startBrowser*/getVerificationCode/importScript/cacheFile/getCookie/setCookie/replaceCookie/removeCookie/clearCookies/downloadFile/get/post/head/strToBytes/bytesToStr/base64*/hex*/timeFormat*/encodeURI/htmlFormat/t2s/s2t/getFile/readFile/readTxtFile/deleteFile/unzipFile/un7zFile/unrarFile/unArchiveFile/getTxtInFolder/getZip|Rar|7zStringContent/queryTTF/queryBase64TTF/replaceFont/toNumChapter/toURL/toast/longToast/log/logType/randomUUID/androidId/openUrl/getReadBookConfig*/getTheme*/md5Encode*/createSymmetricCrypto/createAsymmetricCrypto/createSign/aes*/des*/tripleDES*/digest*/hmac*/HMacBase64/rc4*` 等）。
- Rhino 兼容模拟层（QuickJS 无 JVM）：`Packages.java.lang.String/java.util.*/javax.crypto.Cipher/android.util.Base64/cn.hutool...`（`quickjs_impl.rs:330-1300+` 的 `inject_packages_shim`）、`org.jsoup.Jsoup` 桥（`inject_jsoup_shim`）、`java.get/post/head → Response` 桥（`inject_response_bridge`）、`java.security.MessageDigest`（纯 Rust md5/sha1/sha2，`register_message_digest_apis:3412`）、`java.util.zip.Inflater`（`inflateRawBytes`）——注释明确逐条对齐语料（七猫/小小阅读等）。
- 全局对象/作用域：`legado-fetcher/src/source_setup.rs:70-124,404,432-560`（`source/sourceApi/cookie/cache/java/baseUrl/sourceUrl/loginUrl/infoMap`；cookie 含 `getCookie/getKey/setCookie/clearCookies/removeCookie/replaceCookie/cookieToMap/mapToCookie`）；`globalThis.cache` 由 `register_cache_apis:3827` 提供磁盘+内存+putFile/getFile/delete；`CacheManager` 参考方法基本对齐（缺 G-06 项）。
- 变量存储：`host_api/variable_store.rs`（source/book/chapter 变量与 `@put/@get` 互通，注释 `analyze_rule.rs:22-25`）；`book_source` 五族变量隔离（`source_login_cache.rs`、`http_state.rs`、契约 2026-11-17 条）。
- JS 源（upstream 功能）：`legado-js/src/js_source/{js_source_config,js_source_book,js_source_marshaller,js_source_review,js_source_upsert,js_source_debug_formatter}.rs`（3436 行）；FFI `js_source_config_api.rs`/`js_source_debug_formatter.rs` 接线。
- 登录 UI v2：`legado-core/src/login_ui_v2.rs:1-721`（MARKER/rows/loginAction 四命令）；FFI `source_login_v2_api.rs:21-88`。

**缺口**

- G-05（P2）：参考版 93 个宿主方法名中有 **19 个未注册**：`HMacHex`、`aesBase64DecodeToByteArray`、`aesDecodeArgsBase64Str`、`aesDecodeToByteArray`、`aesEncodeArgsBase64Str`、`aesEncodeToBase64ByteArray`、`aesEncodeToBase64String`、`aesEncodeToByteArray`、`aesEncodeToString`、`desBase64DecodeToString`、`desDecodeToString`、`desEncodeToBase64String`、`desEncodeToString`、`get7zByteArrayContent`、`getRarByteArrayContent`、`getZipByteArrayContent`、`tripleDESDecodeArgsBase64Str`、`tripleDESDecodeStr`、`tripleDESEncodeArgsBase64Str`（脚本对比见 §6；参考 `JsExtensions.kt:589-975`、`JsEncodeUtils.kt:108-437`，多数标注 `@Deprecated` 但仍在 Rhino 暴露面；我方 `quickjs_impl.rs` 注册表与 `mount_dual`/`java.set` 扫描均零命中，且无 JS polyfill 别名：`host_api/archive_utils.rs:303-915` 有底层字节函数但未挂名）。
- G-06（P3）：`cache` 对象缺 `get(key, onlyDisk)`、`getInt/getLong/getDouble/getFloat/getByteArray`（参考 `CacheManager.kt:58-149`；我方 `quickjs_impl.rs:3827-4100` 仅 `put/putMemory/getFromMemory/deleteMemory/get/putFile/getFile/delete/remove`）；`globalThis.cookie` 缺 `clear()`（参考 `CookieStore.kt:119`；我方 `source_setup.rs:78-115`）。
- G-03（P1）：`java.ajax`/`connect`/`connectNR`/`httpGet`/`httpPost`/`httpHead`/`get`/`post`/`head` 均不走 `AnalyzeUrl`（`network.rs:472-960` 直接用 `HttpOptions` + `LegadoClient`）；影响：`charset`、`type:"hex"`、`retry`、`followRedirects`、`proxy`、URL 模板/`@js:`、`data:` URI 均不生效，且响应体无 meta/chardet 解码（`network.rs:650-676` → `client.rs:1300-1325` `response.text()`）。
- G-14（P2）：`AnalyzeRule` JS bindings 缺 `fromBookInfo`/`infoMap`（见域1）。
- G-26（P3）：`integrate` 细节——`legado-js/src/host_api/source_callback.rs:1-150` 的 `SourceCallbackRegistry`/`on_bookshelf_refresh_start|end` 全仓无引用（dead module；参考 `model/SourceCallBack.kt` 是 `callBackBtn/callBackBook/callBackSource` 回调，我方 `source_callback_api.rs` 已覆盖 `callBackJs`，但此事件注册表未接线）。
- 注：非 quickjs 编译档的 `StubJsEngine`/`stub_html_format`/空 setup 脚本（`legado-js/src/engine.rs:166-210`、`html_format.rs:172-186`、`legado-ffi/src/api/source_js_bindings.rs:186-190`）为明确编译特性降级，CI 以 `--features quickjs` 覆盖，不属生产桩。

### 域3：网络层 🟡

**覆盖证据**

- `AnalyzeUrl`：URL 拆选项（`analyze_url.rs:1063-1172` lenient JSON 回退）、`UrlOption` 14 字段（`:227-252`）、`apply_option:1176-1215`、`parse_with_js:1468-1545`（`@js:`/`<js>`、`{{}}`、`js` 选项后置求值、`UrlWindowGuard` RAII 请求头窗口）、`data:` URI（`:1657-1720`）、绝对化/书源 `#tag` 规范化（`:1219-1318`）、表单/query 编码（含 GBK）：`:800-960`、`webJs` 选项解析（`:1135`）、`type:hex` 响应编码（`web_book.rs:1184-1205`）。
- 请求层：`legado-net/src/client.rs`（reqwest + rustls；超时/重试/重定向 20 跳/UA 轮换/自定义 hosts/代理池/SSL/单 Cookie 罐/HTTP 采集）；`rate_limit.rs:168-281`（`a/b` interval limiter 解析 + 并发域限流）；`retry.rs:15-100`；`proxy.rs:71-460`；`cookie_jar.rs:153-370`（多跳 Set-Cookie 写回、全量与去重）；`cookie_store.rs:1-1024`（ETLD+1 域键、跨源隔离、JS/HTTP 互写）；`custom_hosts.rs:1-365`（reqwest Resolve 实时映射）；`ssl_config.rs`（默认校验，显式 unsafe_ssl 才跳过）；`analyze_request.rs:11-275`（`followRedirects`/`retry`/`timeout` 汇聚点，`retry>0` 非 2xx/3xx 重发，单测 `:515-660`）。
- `concurrentRate`：书源链 `legado-fetcher/src/rate_limit.rs:1-570` + 调用点（`web_book.rs` 各入口 `self.deps.rate_limiter.acquire(source)`；缓存下载/搜索并发见 `cache_download_api.rs:547`、`search.rs` `search_concurrency`）；RSS 限流 `rss/request.rs:71-107`。
- Cookie 语义：`enabledCookieJar` 标记头门控（`client.rs:79,470-480`；`web_book.rs:888-940`）、跨源 `Set-Cookie` 收集（`client.rs:1346-1378`）、JS 写 Cookie 同步 DB+内存（契约 2026-11-21 R04）。
- 验证通道去重：`legado-net/src/verification.rs`（航班去重）；`legado-core/src/verification_channel.rs`。

**缺口**

- G-01（P1）：`webView`/`webJs`/`webViewDelayTime`/`bodyJs`/`dnsIp` 未消费（详见 §3、§0 关键发现 1）。
- G-02（P1）：`proxy` 仅 RSS 列表请求接线（`rss/request.rs:252-258`）；书源 search/info/toc/content/fetch_simple/pagination/audio 下载均不消费；`proxy` 头被剥离防泄漏（`web_book.rs:1144-1149` 自述）。
- G-03（P1）：JS HTTP 解码/选项缺口（见域2）。
- G-20（P3）：`cookie_jar.rs:264` 注释「`Max-Age=0` 删除语义未实现」。
- G-26（P3）：`dnsIp`/`serverID` 仅解析存储（`analyze_url.rs:1160-1168,1862-1868`）；`serverID` 在参考版用于远程书 URL 属性（参考 `WebDav.kt:50`、`RemoteBookRepository.kt:29`），我方该职责已由 Dart 侧处理（`flutter_legado/lib/src/models/book.dart:45,130-138`，`rust/legado-ffi/src/api/bookshelf.rs:781` 测试），非功能缺口，只登记 `dnsIp` 为真缺口。

### 域4：书籍/书架/章节/缓存数据链 🟡

**覆盖证据**

- Schema：`legado-db/src/schema.rs` 建表 32 张；对比 upstream 26 张**全含**（差集为空），另加 `book_character_profiles`/`book_marks`/`cached_chapters`/`chapter_reviews`/`coverRules`/`download_tasks`；对比参考版 65 张缺 41 张（39 张参考版独有扩展 + 参考版阅读记录 2 表 `readRecordDetail`/`readRecordSession`，见域末/G-29）。迁移框架 `legado-db/src/migration.rs` + `migrations.rs`(1650)+`schema_align_v104.rs`(1085)+`read_record_v113.rs`(655)；默认数据 `default_data.rs`(681)。
- 仓储 33 个（`legado-db/src/repository/`）：book/book_chapter/book_source/book_group/bookmark/book_marking/cache_book/cache/cookie/replace_rule/dict_rule/highlight/highlight_rule/read_record/rss_*/rule_sub/search_*/auto_task/download_task/http_tts/servers/txt_toc_rule/keyboard_assist/cover_rule/review/book_character/book_memo 等；单测 539 + 集成测试。
- 全文与解码：`legado-book`（EPUB 688/MOBI 2611/PDF 409/UMD 296/CBZ 447/TXT 2193/encoding 458/export 1806/txt_cache 843/txt_search 517/archive 3369）；TXT 显式编码（`set_book_charset` 单列写 + 清目录，契约 §2.2 批37b）；TXT 目录规则（正则 + `tocUrl` 兼容格式，批43）；`content_processor.rs` 管线（去重标题/段落/简繁/替换/缩进，2514 行 + 单测）。
- 缓存/预下载：`cached_chapters` 表 + `cache_book_repository.rs`(615)；`cache_api.rs`（get/save/clear/shrink/stats）；`cache_download_api.rs:455-950` 真实并发下载（8 上限、断点续传快照、失败章持久化与重试、取消、准入 1 本、`download_one:766` 走 `get_chapter_content_full`）；`legado-core/src/download_manager.rs`(880)（通用下载任务/断点）；`audio_cache_api.rs` 单独成域。
- 导出：`ExportFormat::{Txt,Epub,Html,Pdf}`（`legado-book/src/export.rs:25-66`）；`book_export.rs`（FFI）经 `legado-ffi`；参考支持 TXT/EPUB（`ExportBookService.kt:238+`），我方另含 HTML/PDF（超出）。
- 本地书导入：`book_import.rs:36-61`、`local_book` 检测；归档导入 zip/7z 全平台、RAR 桌面（G-04）。
- 编码检测：自研 BOM + 字节统计/encoding_rs（`legado-book/src/encoding.rs:1-20` 明示 F3-9 偏差，未引入 chardetng/ICU4J；参考 `EncodingDetect.kt` 用内嵌 ICU4J）。web 响应解码另用 `chardetng`（`web_book.rs:45-110`）。
- 阅读记录链：`legado-db/src/repository/read_record_repository.rs`（`ReadRecord:27`、`upsert_full:286`、`add_daily_seconds:546`、`list_daily_year:561`、`restore_daily_seconds:608`）+ `read_record_api.rs:81-99`（写 `readRecord` 与 `readRecordDaily` 秒级累加）+ `schema.rs` `readRecord`（deviceId/bookName/author 复合主键 + 元数据，`schema.rs:531-547`）；Dart 侧 `read_record_screen.dart:50-58`/`read_record_daily_view.dart` 读 `readRecordDailyList` 做每日时长/热力图。

**缺口**

- G-04（P1）：Android/iOS RAR 导入/列表平台桩（`archive.rs:571-582,707-716`）。
- G-07（P2）：`Book` 缺 `remark`、`listIntro`（对照参考版 `Book.kt:73,138`；`BookDao.kt` 用于简介兜底 `ifnull(customIntro, ifnull(listIntro, intro))`）；`books` 表 DDL（`schema.rs:198-242`）无对应列；影响：参考版书架字段/简介兜底不可复用，三方备份恢复丢字段。
- G-08（P2）：`HttpTts` 缺 `speed`、`synthesisThreadCount`（参考 `HttpTTS.kt:35-46`；我方 `misc.rs:352-379`、`schema.rs:776-792`）；影响：参考版 `httpTTS.json` 导入丢两字段、逐源语速与合并发上限不生效。
- G-15（P3）：`RssSource` 缺 `redirectPolicy`（参考 `RssSource.kt:117`；`redirect_policy` 在 Rust 全仓零命中）；影响：RSS 阅读器跨源重定向策略设置丢失/不生效（参考独有较新功能）。
- G-29（P2，参考版重构的阅读记录子系统）：参考版把阅读统计拆成 `readRecord`（deviceId/bookName/bookAuthor 复合主键 + readTime/lastRead，`readRecord/ReadRecord.kt:9-18`）+ `readRecordDetail`（按日 `readTime/readWords/firstReadTime/lastReadTime`，`ReadRecordDetail.kt:7-30`）+ `readRecordSession`（按会话/副本计时，`ReadRecordSession.kt:9-47`；`ReadRecordRepository.kt:990` 含 `getAllRecordDetails:127`、`getBookSessions:161`、`saveReadSession:359`、`mergeIndependentReadRecordsInto:703`、`repairDuplicateSessions:792`、`repairReadRecordIdentities:869`、时间线/字数/多端合并/别名决策）；我方仅有 `readRecord`（13 字段，`read_record_repository.rs:27-99`）+ `readRecordDaily`（全库按日秒数，`read_record_repository.rs:546-608`、`read_record_api.rs:81-99`），**无** `readRecordDetail`/`readRecordSession` 表、无 `readWords`/首末阅读时刻/逐书逐日明细/会话时间线/重复会话修复/别名合并。影响：参考版阅读记录页的「字数统计/会话时间线/按书副本计时/重复记录修复」等能力不可用；仅每日总时长（热力图）与总阅读时长近似对齐（`read_record_api.rs` 字段含 `lastChapter*` 等扩展，更接近 upstream 13 字段口径）。
- 已登记差异：编码检测非 ICU4J（见上）；`content_processor.rs:13` 去重标题第二分支；`web_book.rs:4255` 在线 TXT 缩进。
- 参考版独有扩展（⛔，详见 §2 末行）：`Book.folderName`、`homepageModules` 等字段及 41 张表（含 G-29 两表）。

### 域5：搜索生命周期 ✅

**覆盖证据**

- 搜索引擎：`legado-ffi/src/api/search.rs:245`（同步聚合）/`:390`（多源）/`:615`（流式 `run_multi_stream`）/`:333`（精确搜索，书名精确 + 作者可选）；`WebSourceSearcher:193` 实现 `legado-core::SourceSearcher`（`:199-243`）；单源执行 `search_single_source` 经 `AnalyzeUrl::parse_with_js` 构建（`js_executor.rs:161`、`search.rs:1398` 模板 `{key}/searchKey/searchKey` 处理）、规则解析、`checkKeyWord`（`source_check.rs:1018` 引用，搜索规则侧见 `search.rs`）、`bookUrlPattern` 匹配（`matches_book_url_pattern` 下沉 Rust，契约 2026-11-17 C7）。
- 并发/生命周期：`SearchSession`（cancel/paused/current session 身份复检）`:473-500,615-700`；取消后**不落库**（`:295-302`，防旧结果污染）；暂停/恢复只拦未派发源（注释 :483-500）；有界并发 `search_concurrency()`（config threadCount，上限 32）+ 单源 30s 超时（`SEARCH_SOURCE_TIMEOUT`）。
- 落库/标注：`persist_search_books:955`（一次性入口 search_books/multi_source_search 均落库，对齐原版两次入口均落 `searchBooks`）；`ReadRecordIndex/annotate_results:974-1070`（按作者+书名匹配，空作者通配）；过期清理 `clear_expired_search_books:503`（严格 `<` 语义，单测 `:5976-6040`）；换源搜索 `source_switch.rs`（`SWITCH_SOURCE_TIMEOUT=60s`、`precise`/流式）。
- 关键词历史：`legado-db/src/repository/search_keyword_repository.rs` + `search_history_api.rs`（FFI 增删查）；`clear_expired_search_books` 之外无过期策略（参考版同类）。
- 「书架过滤」：参考版 `SearchRepository.bookshelfKeys:52` / `flowBookShelfSearch:63` 供搜索页标注已在架；我方 Rust 层只提供阅读记录标注（`ReadRecordIndex`），书架归属由 Dart 侧维护（`book_info_screen_load.part.dart:108` 已对齐 `inBookshelf` 判定；搜索页范围选择由 Dart 传 `source_urls_json` 给 `load_search_sources:1137`）。属架构分层口径（非 Rust 缺失）。

**缺口**

- 无 P1/P2。G-24（P3）：`legado-core/src/search_engine.rs` 的 `MultiSourceSearcher`/`NoopSourceSearcher`（`:96-250`）仅被自身单测使用，生产走 `legado-ffi` 自研 `drive_source_batches`；属遗留框架（`NoopSourceSearcher` 注释自述「用于占位和测试」）。

### 域6：朗读 TTS 数据链、媒体 🟡

**覆盖证据**

- HTTP TTS：`legado-core/src/tts_speak.rs:22-260`（`build_speak_url:47` 替换 `{{speakText}}/{{text}}/{{speakSpeed}}/{{speed}}`；`speak_cache_key:75` MD5 三段；`is_error_content_type:118`；`speak_text:222` 注入 HTTP 拉取闭包）；FFI `tts_speak_api.rs:57`（真实 `tts_speak` + 全局缓存目录）；`http_tts_api.rs` CRUD + `legado-db/repository/http_tts_repository.rs`。
- 朗读状态机/策略：`legado-core/src/read_aloud.rs`（停顿上限、队列容量、状态枚举、配置：`:23-110+`）；`audio_skip_policy.rs`（片头片尾跳过策略/全局 vs 书级/seek：`:27-170`）；`audio_preload.rs`（预载 store/磁盘缓存/playlist）；`audio.rs`（playMode 4 态/播放列表：`:47-230`）。
- 音频缓存（核心）：`legado-ffi/src/api/audio_cache_api.rs`（6063 行）：`cache_key16:205`（对齐 Kotlin MD5 前 16）、`audio_cache_query:332`、`get_file:358`、`list:377`、`clear_*:415/434`、`cancel:877`、`download:905`；HLS：`hls_playlist.rs:261`（parse master/media、`select_variant/select_audio_rendition/select_playlist_uri:303-340`、AES-128 段解密、合并单文件路径，契约 2026-11-19 批2）；文件命名/commit/清理（`is_committed:295`、`cleanup_uncommitted_files:729`）；并发锁（`:860`）；测试 ~5 千行（HLS/取消/锁/断点/真实回环）。
- 视频/漫画：`video_state.rs`(774)、`video_api.rs`(1177：`get_video_danmaku:114`、`parse_video_danmaku:303`，对应原版/参考 `subContent`→弹幕，Active 2026-10-05 V-B1)；`manga_state.rs`(905)、`image_cache_api.rs:530`（漫画图片保留）。
- 播放模式/书级配置：`audio_api.rs:58-230`（进度、`with_audio_play_mode:87`、`resolve_audio_play_book:92`、`get_audio_chapter_media:218`）。

**缺口**

- G-08（P2）：`HttpTts` 缺 `speed`/`synthesisThreadCount` 字段与 DB 列（同域4）。
- G-09（P2）：TTS 合成 URL 仅做 4 个字面占位符替换（`tts_speak.rs:47-58`），**不**走 `AnalyzeUrl`（无 `<js>`/`@js:`/`{{JS 表达式}}`、无 URL 请求选项/自定义 headers/超时/字符集、无 `data:`）；参考 `HttpReadAloudService.kt:892-980,1462+` 通过 `AnalyzeUrl(url, speakText, speakSpeed)` 走完整模板与请求选项，并配置 `HttpTTS.header`/`jsLib`/`loginCheckJs`。我方上述字段在 `HttpTts` 模型中存在（`misc.rs:359-376`）但合成管线未消费。
- G-21（P3）：HLS 两标签明确未实现：`EXT-X-I-FRAMES-ONLY`（`hls_playlist.rs:623`）、`SAMPLE-AES`（`:823`）；另有 `audio_cache_api.rs:555`「暂不支持缓存多段音频」（对齐原版抛错语义，非缺口）。
- G-28（⛔）：参考版独有媒体/朗读扩展均未实现：多角色朗读（`ReadAloud.kt:106-140` 多音色路由）、云 TTS（`CloudTtsEngineEntity`）、声音池/音效预设（`VoicePoolEntities`/`VoiceEffectPreset`）、BGM（`BgmPoolEntities`/`BgmSceneMark`）、章节语音分析/角色分配（`chapter_speech_analysis`/`chapter_speech_segments`/`chapter_role_assignments`/`RegexCast*`）、`read_aloud_audio_downloads` 等。其中“cast 投屏”已在 Active 计划 2026-11-11 用户裁决不做。

### 域7：备份恢复与 Web 服务 🟡

**覆盖证据**

- 备份自有格式：`BACKUP_VERSION` 7（`backup_api.rs:1-130` 模块注释逐版本列字段）；`backup_create:831`、`backup_create_with_password:860`（字段级 AES-128-ECB 加密 `servers[].config` + `directLinkUploadRule`，`ENC:` 前缀，契约 2026-11-17）；`backup_restore:1388`/`with_password:1414`（单事务 `restore_backup_in_tx`，单实现）；`backup_inspect:1498`（密码探测/格式判定）；`backup_list:4353`；`import_old_data:4394`。
- 逐表忽略（C1）：`BACKUP_IGNORE_TABLES_CONFIG_KEY:580`（`config:backupIgnoreTables`，json 字符串数组，fail-open）；`BackupSection` 16 段（`:630-650`）；`BACKUP_IGNORE_IDENTIFIERS:653-689`（参考键名+别名映射，`bookmark` 双段）；测试 `:6238-6570`。
- 永不备份表登记：`BACKUP_EXCLUDED_TABLES:558`（`book_character_profiles`，用户裁决 D5=A）；守卫测试 `:11615-11710`。
- zip 兼容恢复：`ZIP_ENCRYPTED_FILES`/`ZIP_UNMAPPED_FILES:1735-1746`；媒体恢复 covers/bg/readRecordCovers/coverFont（批41）；`readRecordDaily`/`coverRules`/`chapterReviews`/`autoTasks` v7 补齐；保主键 REPLACE；缺键合并不回滚（模块注释 + 测试）。
- WebDAV：`legado-net/src/webdav.rs`(1540)（PROPFIND/MKCOL/PUT/GET/DELETE/大文件/同步）；`webdav_api.rs:56-320`（list/upload/upload_file/download/download_file/delete/prune:188/mkdir/full_sync:222/incremental_sync:252/servers_list/save/delete）；服务器表 `servers`（schema v112）；`legado-net/rule_update_client.rs`(632) 规则订阅更新（含 SSRF DNS 复核 R06）。
- Web 服务：`legado-server/src/routes.rs`（三层：`/api/*` 自研 REST + `/mcp/*` + `legacy::legacy_routes()` + 静态兜底 + OPTIONS 兜底）；`legacy/mod.rs` 40 条原版路径（静态扫描 `/getBookshelf /getChapterList /refreshToc /getBookContent /saveBookProgress /getReadConfig /saveReadConfig /cover /image /saveBook /deleteBook /getBookSource /getBookSources /getRssSource /getRssSources /getReplaceRules /getHttpLogs /getHttpLog /getReviewSummary /getReviewDetail /getReviewReplies /legacyReviewPage /openLegacyReview /runLegacyReview /saveBookSource /saveJsSource /saveRssSource /saveRssSources /addLocalBook /deleteBookSources /deleteReplaceRule /deleteRssSources /getBookSourceCheckStates /getBookSourcesForManagement /getJsSourceApiTokenRequired /saveBookSources /saveReplaceRule /startBookSourceCheck /stopBookSourceCheck /testReplaceRule`），逐条对齐原版 `HttpServer.kt` 路由表；写面令牌门 `source_write_api.rs` + `server.rs` 前置守卫；`handlers/` 22 文件（mcp 2311、source_update 2026、web_book 1698、toc_update 840、rule_update 797、auto_task_handler 529、debug 508、tts 329、audio 667、read_aloud_handler 460…）。
- WS：`legado-server/src/ws/original.rs` 原版独立端口 `port+1` 的 `/bookSourceDebug`、`/rssSourceDebug`（子协议 `legado.token.*`、1008 认证超时、单槽、调试日志分层），自研 `/ws/search`、`/ws/debug/*` 保留。

**缺口**

- G-11（P2）：原版 `/searchBook` WS 路径未挂载（`ws/original.rs:137` 明文登记；参考 `KtorServer.kt:164`、原版 `WebSocketServer.kt` 均有）。
- G-12（P2）：zip 备份恢复跳过 5 个设置文件 `readConfig.json`/`shareReadConfig.json`/`themeConfig.json`/`config.xml`/`videoConfig.xml`（`backup_api.rs:114-116,1738-1746`，只记 warn）→ 从原版/参考版 zip 恢复不还原阅读/主题设置与 `webDavPassword` 偏好；我方自有 JSON 格式亦未定义设置段（文档登记「无等价工作面」）。
- G-13（P2）：自研 REST `POST /api/sources/check`、`/check-batch` 仍用简化校验器 `legado_net::source_checker::SourceChecker`（`legado-server/src/handlers/source_check.rs:31,81`；`handlers/mcp.rs:1229-1285` 同），与 legacy 原版端点 `/startBookSourceCheck`+FFI `checkSource/checkSourcesStream` 所用的完整四步链（`legado_fetcher::source_check`，`legacy/source_check_api.rs:117,1011`、`legado-ffi/src/api/source_check_api.rs:39,204`）**两条实现并存**（契约 2026-11-16 条已把 FFI 侧切换为完整链，但 server 自研 REST 未切）→ 同一书源两种结果/误判二维码风险。
- G-28（⛔）：参考版 `Backup.kt`/`Restore.kt` 本身也不含 5 张角色/知识表（R42 裁决 D5=A 照抄）；我方额外缺参考版独有 39 表（本来也未入选备份）。

### 域8：替换净化 / 字典 / 高亮 / RSS / 登录 / 自动任务 🟡

**覆盖证据**

- 替换净化：`legado-core/src/content_processor.rs`（2514 行）：`apply_replace_rules:440`、`apply_title_replace_rules:451`、scope 过滤 `filter_*:464-505`、`book_scope_matches:570`（书名精确匹配，与 server 共用）、`preview_single_rule:719`、Java 正则方言适配 `adapt_java_regex:964`（lookbehind/`\1`/`\R`/`\uXXXX` 等，regex→fancy-regex 回退）、JS 执行器 `ReplaceJsExecutor`（`<js>`/`@js:` 替换与剩余预算）、超时线程、`rule_needs_js_execution:1138`；FFI `replace_rule_api.rs`（CRUD/排序/预览 `:256`/书源作用域 `:209`/`preview_replace_rule`）；JS 侧 `legado-js/src/replace_rule_js.rs`(1147)。`replace_rule_js_web_parity.rs` 集成测试（Rust 与 Web 共用单实现）。
- 字典：`legado-ffi/src/api/dict_api.rs:89`（`dict_lookup`：启用规则按 sortNumber 排序 → AnalyzeUrl + AnalyzeRule + QuickJS；表空时注入原版默认 5 规则 `seed_default_rules`）；对比参考 `DictRule.kt` / `ui/dict/*`（逐规则页签，WebView 渲染 HTML）。**已登记偏差**：`phonetic` 恒空（`:33,123`），`definitions` 以 `【规则名】` 扁平拼接（非每规则页签，`:54-60` 注释），轻量去 HTML。
- 高亮：`highlight_api.rs`（记录 CRUD + 规则 CRUD + `highlight_rule_find_enabled:143` + `highlight_rule_match:211`）：字面量非重叠 + 正则（`compile_regex_safe`）、`sortOrder` 覆盖优先级、`max_matches` 上限 10000、单规则 5s/整体 5s 截止并中止余下规则、UTF-16 半开区间、`styleJson` 透传；`legado-db/repository/highlight*_repository.rs`。
- RSS：`legado-fetcher/src/rss/`（`fetch_articles:mod.rs:117`、默认解析 `default_parser.rs`+`legado-net/src/rss.rs:52,447`、规则解析 `parser_rule.rs:46`、sort URL JS 与缓存 `sort_urls.rs:75-285`、登录 `login.rs:30-240`、列表请求与限流 `request.rs:244`、正文+分页 `content.rs:141`、`RssSource` 字段、规则列表分页/搜索）；FFI `rss.rs`（源 CRUD/文章缓存/刷新/更多/正文/排序/清空）；`rss_web_bridge.rs`(2082) WebView 预加载 JS 宿主桥（`__lgCall`/`__lgSyncUnsupported` 等）。
- 登录：`legado-js/src/login_check.rs:1-170`（`execute_login_check_response`：注入 `result` 方法绑定 body/url/code，响应修改语义，`CastFailed` vs `JsFailed` vs `JsLibUnavailable` 区分）；`legado-core/src/source_login.rs`；FFI `source_login_v1_api.rs:41` + `source_login_v2_api.rs:21-88`；`login_ui_v2.rs`；登录缓存五族（`source_login_cache.rs`）。
- 书源校验：`legado-fetcher/src/source_check.rs`(1593)（搜索→详情→目录→正文 + 发现链 + 域名探测/关键词/失效分组写入）；`legado-ffi/src/api/source_check_api.rs:204`（单源）/`:383`（流式串行，独立 token/取消/写回）；失效分组精确白名单（R09 已修 `source_check.rs:84-105`）。
- 自动任务：`legado-core/src/auto_task.rs`(2427)（Cron 调度/快照/重复计数/过期清理/任务生成器/导入导出/`TaskActionExecutor` trait）；`auto_task_api.rs:84` `execute_task`：Custom 走 QuickJS，四类内置动作经 `FfiTaskExecutor`（`refresh_toc` 真实刷新目录、`cache_chapters` 刷新后增量缓存最多 3 次重试、`update_sources` 走完整校验写回、`backup` 写 JSON 备份）；核心侧无宿主执行器时返回失败（防假成功，单测 `auto_task.rs:1539-1620`）。

**缺口**

- G-15（P3）：`RssSource.redirectPolicy` 未建模（同域4）。
- G-16（P3）：字典 `phonetic` 恒空 + `definitions` 扁平化（契约已登记，但参考版 UI 每规则页签/HTML 呈现无法还原；见 `dict_api.rs:33-60`）。
- G-17（P3）：自动任务与 upstream 协议不一致：
  - 原版 `AutoTaskProtocol.kt:30-56,94-105` 为「任务脚本 evalJS 返回 actions JSON（`[{type:"refreshtoc",...},{type:"notify",...}]`）由宿主处理」，支持 `notify` 通知（标题/内容/优先级/去重）与 `refreshtoc` 的新章缓存与通知门限；我方 `legado-core/src/auto_task.rs:17-30` 是 PascalCase `TaskAction::{RefreshToc,CacheChapters,UpdateSources,Backup,Notify,Custom}`（契约 §2.32 已冻结）；`Notify` 固定失败（`auto_task.rs:179-181`「核心层未发送通知」，无宿主通知通道）；`Backup` 只写 JSON（不上 WebDAV、不更新 `lastBackup`/prefs、不做保留数清理，`auto_task_api.rs` 文档 + 契约 §2.32 R53-A）。
  - 参考版 3.26.x 无自动任务功能（`find -iname "*AutoTask*"` 参考仓零命中）→ 相对当前行为基线不构成缺口，仅与 Android 原版语义分叉；按项目红线为「原版已有能力保留」，登记。
- G-23（P3）：`RelatedBooks` 不注入书籍变量（`related_books_api.rs:26-31` 自述：`{{bookName}}` 求值为空；参考版把 `book` 传入 `AnalyzeUrl`）。
- G-25（P3）：`legado-js/src/host_api/source_callback.rs` 事件注册表无引用（dead module，同域2）。
- G-28（⛔）：参考版独有 `highlight_tag_rules`/`tag_group_rules`/`regex_cast_*`/`search_content_history`（全库正文搜索历史与全库搜索）等未实现；注意我方有本地 TXT 搜索 `legado-book/src/txt_search.rs`（仅本地 TXT）与参考版 `SearchContentRepository`（任意书已缓存正文 + 历史表）不等价。

### 域末：参考版独有扩展（表差集）

以参考版 entity `@Entity(tableName)` 扫描（65 张）与我方 `schema.rs` 建表（32 张）差集：缺 **41 张**：
`ai_artifacts, ai_chat_conversations, ai_chat_messages, ai_memory, ai_model_profiles, ai_prompt_presets, ai_provider_profiles, ai_task_presets, bgm_pool_groups, bgm_pool_members, bgm_pools, bgm_scene_marks, bgm_tracks, book_cast_memory, book_character_events, book_character_relations, book_content_processes, book_knowledge_entries, book_outline_nodes, book_voice_bindings, cast_characters, chapter_role_assignments, chapter_speech_analysis, chapter_speech_segments, cloud_tts_engines, exact_chapter_page_counts, highlight_tag_rules, homepage_custom_sets, homepage_modules, readRecordDetail, readRecordSession, read_aloud_audio_downloads, read_aloud_voices, regex_cast_groups, regex_cast_rules, search_content_history, tag_group_rules, voice_effect_presets, voice_pool_groups, voice_pool_members, voice_pools`
（构成：**39 张参考版独有扩展** + **2 张参考版重构的阅读记录表** `readRecordDetail`/`readRecordSession`（见 G-29，不属「扩展功能」，是参考版对阅读统计的语义重构）；其中参考版独有但**已授权且已做**的 `book_character_profiles` 已在我方 32 张内；RelatedBooks 为规则驱动无表，已实现；授权在案未做：AI 摘要链。）
对照 upstream（26 张）我方全含；我方另有 6 张自增（`book_character_profiles/book_marks/cached_chapters/chapter_reviews/coverRules/download_tasks`）；我方 `readRecordDaily` 为上游没有、参考版亦无同名表的自有表（日级秒数，服务热力图）。参考版 `BookSource.homepageModules`、`Book.folderName` 等字段亦未建模。

---

## 3. 缺口明细（按影响排序）

> 无 P0 级缺口。以下按 P1→P2→P3 排列；G 编号用于 §7 建议索引。

### P1

| ID | 域 | 缺口 | 证据（文件:行） | 用户可见后果 |
|---|---|---|---|---|
| **G-01** | 规则/网络 | AnalyzeUrl 选项 `webView`、`webJs`、`webViewDelayTime`、`bodyJs`、`dnsIp` 被解析后**无任何消费点** | 解析：`legado-parser/src/analyze_url.rs:239-251,1126-1170,1195-1215`；访问器无调用：`analyze_url.rs:1837-1869` 外部 0 命中；请求链无分支：`legado-fetcher/src/web_book.rs:1131-1246`；参考消费：`AnalyzeUrl.kt:466-490,523-524,623-655,965-1050` | 依赖 WebView 渲染/WebView 内 JS/`bodyJs` 后处理/`dnsIp` 直连的书源：搜索/详情/目录/正文请求直接失败、空结果或返回未二次处理的原始 body；`dnsIp` 源在 DNS 被污染环境完全不可用 |
| **G-02** | 网络 | 书源请求链（搜索/详情/目录/正文/分页/音频）不消费 `proxy`（bookSource.header 的 `proxy` 键或 URL 选项 `{"proxy":...}` 均剔除不生效）；仅 RSS 列表请求经 `AnalyzeUrl::proxy` 派生代理客户端 | 剔除：`legado-fetcher/src/web_book.rs:924,1144-1149`（注释自述「per-request 代理接线不在本批范围」）；唯一消费：`legado-fetcher/src/rss/request.rs:252-258`；参考：`AnalyzeUrl.kt:152-154,623,710` | 配了代理的书源（多为海外/反封 IP 源）在阅读全链失效（请求直连，失败或超时）；RSS 与书源行为不一致 |
| **G-03** | 网络/JS | JS 宿主 HTTP（`java.ajax/ajaxAll/connect/connectNR/httpGet/httpPost/httpHead/get/post/head`）不走 `AnalyzeUrl`：`charset`/`type:"hex"`/`retry`/`followRedirects`/`proxy`/模板 `{{}}`/`@js:`/`data:` 均不生效；响应解码仅 `reqwest::Response::text()`（Content-Type 头 charset/UTF-8），无 HTML meta charset 嗅探/chardet | `legado-js/src/host_api/network.rs:39-55,594-700,472-500`；`legado-net/src/client.rs:1300-1325`；参考：`JsExtensions.kt:107-218` → `AnalyzeUrl.kt:433-555`；解码：`OkHttpUtils.kt:97` + `EncodingDetect.kt:18-44` | 通过 `java.ajax(...)` 取 GBK 且无 header charset 的页面时中文乱码（GB2312/GBK 站点常见）；`java.ajax("url,{\"charset\":\"gbk\"}")`、`{"type":"hex"}`、`{"retry":..}`、`{"webView":true}` 等写法被忽略；`@js:` 内嵌 URL 模板/`data:` 失效 |
| **G-04** | 书籍数据链 | Android/iOS 平台 RAR 导入与列表为条件编译桩，恒失败；桌面端用 `unrar`、JS 宿主用纯 Rust RAR5（口径三套） | `legado-book/src/archive.rs:571-582,707-716`（`#[cfg(any(android, ios))]` 返回「当前平台暂不支持 RAR 解压」）；桌面实现 `:386-567`；JS `archive_utils.rs:6-8,569`（仅 RAR5）；参考 Android `ArchiveUtils.kt`+`LibArchiveUtils.kt`（libarchive，支持 rar/7z/zip） | 手机端（主平台）用户导入 RAR 电子书/漫画包稳定失败；与参考版行为不一致 |

### P2

| ID | 域 | 缺口 | 证据（文件:行） | 用户可见后果 |
|---|---|---|---|---|
| **G-05** | JS | 参考版 19 个宿主 API 名未注册（15 个 deprecated 对称加密别称 + `HMacHex` + 3 个字节内容读取） | 缺名清单见 §2 域2；参考 `JsEncodeUtils.kt:108-437`、`JsExtensions.kt:589-975`；我方扫描零命中（`quickjs_impl.rs` 注册 `mount_dual`/`java.set` 177 名；`archive_utils.rs:303,883,915` 有字节函数未挂名） | 使用旧加密别称（如 `java.aesEncodeToBase64String`/`desDecodeToString`/`tripleDESDecodeStr`）或 `java.HMacHex`、压缩字节读取（`getZipByteArrayContent` 等）的书源 JS 规则抛 `is not a function`，搜索/正文/图片解密失败 |
| **G-06** | JS | `cache` 对象缺 `get(key, onlyDisk)`/`getInt`/`getLong`/`getDouble`/`getFloat`/`getByteArray`；`globalThis.cookie` 缺 `clear()` | `quickjs_impl.rs:3827-4100`（注册项：put/putMemory/getFromMemory/deleteMemory/get/putFile/getFile/delete/remove）；`source_setup.rs:78-115`；参考 `CacheManager.kt:58-149`、`CookieStore.kt:119` | 书源 JS 调 `cache.getInt(...)`/`cache.get(key,true)`/`cookie.clear()` 报 `is not a function`（少量源） |
| **G-07** | 数据链 | `Book` 模型与 `books` 表缺参考版 `remark`、`listIntro`；书架简介兜底 `ifnull(customIntro, ifnull(listIntro, intro))` 无等价实现 | `legado-core/src/models/book.rs:170-303`（无 remark/listIntro）；`legado-db/src/schema.rs:198-242`；参考 `Book.kt:73,138`、`BookDao.kt:119`（`ifnull(...listIntro...)`） | 参考版备份/导入书架备注与列表简介丢失；搜索→详情简介字段链少一层（参考版用 `listIntro` 存搜索页简介） |
| **G-08** | 媒体/数据链 | `HttpTts` 缺参考版 `speed`（源级语速 0..80 → (speed+5)/10）与 `synthesisThreadCount`（源级合成并发 1..8）字段与表列 | `legado-core/src/models/misc.rs:352-379`（无）；`legado-db/src/schema.rs:776-792`（无两列）；参考 `HttpTTS.kt:35-46`、`HttpReadAloudService.kt:127,148` | 导入参考版 `httpTTS.json` 丢字段；引擎源级语速/并发不生效（全部用全局语速/默认并发） |
| **G-09** | 媒体 | HTTP TTS 合成 URL 仅 4 个字面占位符替换，不走 AnalyzeUrl：无 `{{JS}}`/`@js:`/`<js>`、无 URL 选项（method/headers/body/timeout/charset）、不消费 `HttpTTS.header/jsLib/loginCheckJs/enabledCookieJar` | `legado-core/src/tts_speak.rs:47-58`；`legado-ffi/src/api/tts_speak_api.rs:57`；参考 `HttpReadAloudService.kt:892-980,1462+`（`AnalyzeUrl(url, speakText = ..., speakSpeed = ...)` + `httpTTS.header`/jsLib）；`HttpTts` 字段在 `misc.rs:359-376` 有但未消费 | 需要自定义 header/鉴权/JS 构造 URL 的在线 TTS 引擎无法发声或返回错误音频（`text/*`/`application/json` 被判定失败） |
| **G-10** | 规则（upstream） | `contentBatch`/`maxBatchSize` 仅模型与 DB 往返，无批量正文执行；JS 源未校验 `getContentBatch`/`maxBatchSize` 配对 | `legado-core/src/models/rule/content_rule.rs:37-55`（仅模型）；全仓 grep `getContentBatch` 零命中；`legado-js/src/js_source/js_source_config.rs:28-30,230-265`；upstream `BookSource.kt:244-258`、`JsSourceConfig.kt:182-208` | 声明批量正文规则/`config.maxBatchSize` 的书源（upstream 能力）不会走批量路径：逐章请求或 getContentBatch 缺失误报；属 upstream 对齐缺口（参考版 3.26 无此字段） |
| **G-11** | Web 兼容 | 原版 WebSocket `/searchBook`（独立端口 `port+1`）未挂载 | `legado-server/src/ws/original.rs:137`（明文登记「未挂载」）；仅挂 `/bookSourceDebug:357`、`/rssSourceDebug:361`；参考 `KtorServer.kt:164`、原版 `WebSocketServer.kt:33-55` | 原版/参考版 Web 图书搜索页（经 `/searchBook` WS）调用我方 Web 服务时 404，在线搜书 Web 端不可用 |
| **G-12** | 备份 | zip 恢复跳过 5 个设置文件（`readConfig.json`/`shareReadConfig.json`/`themeConfig.json`/`config.xml`/`videoConfig.xml`），只记 warn；自有 JSON 格式无设置段 | `legado-ffi/src/api/backup_api.rs:114-116,1738-1746`；`ZIP_ENCRYPTED_FILES:1735`（`webDavPassword` 在 config.xml） | 从原版/参考版 zip 恢复后，阅读设置/主题设置不迁移（当前 Flutter 设置用 prefs，非 DB 同构）；已登记但为兼容面缺口 |
| **G-13** | 服务端 | 自研 REST `/api/sources/check`、`/check-batch` 与 MCP 校验仍用简化 `legado_net::source_checker`（搜索 URL 正则+首 href），legacy 原版端点/FFI 用完整四步链 `legado_fetcher::source_check` —— 两套校验并存 | `legado-server/src/handlers/source_check.rs:31,81`；`handlers/mcp.rs:1229-1285`；`legacy/source_check_api.rs:117,1011`；`legado-ffi/src/api/source_check_api.rs:39,204` | 同一书源经 `/api/sources/check` 与 App 内「校验书源」结果不一致（前者假阳/假阴：规则全错仍可能 PASS）；持有令牌的 Web 客户端判源失准 |
| **G-14** | 规则 | AnalyzeRule 的 JS bindings 缺 `fromBookInfo`、`infoMap` | `legado-parser/src/analyze_rule.rs:267-275`（仅 result/src/baseUrl 等）；全仓 grep `fromBookInfo`/`infoMap` 作为 JS 绑定 0 命中；参考 `AnalyzeRule.kt:845-846` | 依赖 `fromBookInfo`（区分详情/其它来源）或 `infoMap`（发现信息）的 JS 规则取到 undefined，分支/变量失效 |

### P3

| ID | 域 | 缺口 | 证据（文件:行） |
|---|---|---|---|
| G-15 | 规则/数据链（参考独有较新） | `RssSource.redirectPolicy` 未建模；`Book.folderName`、`BookSource.homepageModules` 未建模 | 参考 `RssSource.kt:117`；`Book.kt:176`(folderName)、`BookSource.kt`(homepageModules)；我方 `models/book_source.rs:35-160`、`models/rss_source.rs:1-260`、`models/book.rs:170-303` |
| G-16 | 字典 | `phonetic` 恒空；`definitions` 以 `【规则名】` 扁平拼接（参考每规则页签 + HTML 渲染） | `legado-ffi/src/api/dict_api.rs:33-60,123`（契约已登记） |
| G-17 | 自动任务 | 协议与 upstream 不一致；`Notify` 固定失败（无宿主通知通道）；`Backup` 仅写 JSON（不注入 prefs/不上 WebDAV/不清理保留数）；参考版无自动任务 | `legado-core/src/auto_task.rs:17-30,179-181`；`legado-ffi/src/api/auto_task_api.rs:1-300`；upstream `AutoTaskProtocol.kt:30-56,94-105,242+`；契约 §2.32 R53-A |
| G-18 | 替换净化 | 去重标题第二分支（标题替换规则后的 displayTitle 再匹配）未实现 | `legado-core/src/content_processor.rs:13`（自述）；参考 `ContentProcessor.kt:132-145` |
| G-19 | 规则/正文 | 在线 TXT 经 replaceRegex 后每行 `　　` 缩进未实现 | `legado-fetcher/src/web_book.rs:4255`（自述）；参考 `BookContent.kt:190-195` |
| G-20 | 网络 | Cookie `Max-Age=0` 删除语义未实现 | `legado-net/src/cookie_jar.rs:264` |
| G-21 | 媒体 | HLS `EXT-X-I-FRAMES-ONLY`、`SAMPLE-AES` 未实现（报可读不支持错误） | `legado-ffi/src/api/hls_playlist.rs:623,823` |
| G-22 | 书籍数据链 | JS `java.unrarFile` 仅 RAR5，RAR4 不支持（桌面导入端另有 unrar 支持 RAR4） | `legado-js/src/host_api/archive_utils.rs:6-8,668` |
| G-23 | 规则/RelatedBooks | RelatedBooks 模块 URL 不注入书籍变量（`{{bookName}}` 为空） | `legado-ffi/src/api/related_books_api.rs:26-31`（自述）；参考 `RelatedBooks.kt`（传 book 给 AnalyzeUrl） |
| G-24 | 搜索 | `search_engine.rs` 的 `MultiSourceSearcher`/`NoopSourceSearcher` 仅测试用，生产未接 | `legado-core/src/search_engine.rs:96-250`；`legado-core/src/lib.rs:79-81` 再导出 |
| G-25 | JS | `source_callback.rs` 事件注册表未被任何 crate 引用（dead module） | `legado-js/src/host_api/source_callback.rs:1-150`；全仓 grep 无外部引用 |
| G-26 | 网络 | `serverID` URL 选项 Rust 侧仅解析无消费（参考版用于远程书 URL 属性；我方 Dart 已处理）——仅登记 | `analyze_url.rs:251,1168,1867`；`flutter_legado/lib/src/models/book.dart:45,130-138` |
| G-27 | JS 源 | `maxBatchSize` 校验缺失（同 G-10 根因） | 同 G-10 |
| G-29 | 数据链/阅读记录 | 参考版 `readRecordDetail`（逐书逐日 readTime/readWords/首末时刻）与 `readRecordSession`（会话/副本计时/时间线/多端合并/重复会话修复/别名决策）未建模；我方仅 `readRecord`（13 字段）+ `readRecordDaily`（全库按日秒数） | 参考 `data/entities/readRecord/ReadRecordDetail.kt:7-30`、`ReadRecordSession.kt:9-47`、`ReadRecordRepository.kt:127,161,359,703,792,869`；我方 `legado-db/src/schema.rs:531-547`、`legado-db/src/repository/read_record_repository.rs:27-99,546-608`、`legado-ffi/src/api/read_record_api.rs:81-99`、`flutter_legado/lib/src/screens/read_record_screen.dart:50-58` | 参考版阅读记录页的字数统计/会话时间线/按书副本计时/重复与别名修复不可用；仅每日总时长与总时长近似对齐 |
| G-28 | 参考版扩展 | 39 张参考版独有扩展表及其功能族未实现（与 G-29 的 2 张阅读记录表共同构成差集 41 张）；AI 摘要链（授权在案）未排期 | 表差集见 §2 域末；`docs/REFACTORING_ACTIVE_PLAN.md:633`；`docs/REMAINING_WORK_INVENTORY_20261120.md` R42「AI 摘要改写仍未做」 |

---

## 4. 疑似桩/假实现清单

> 结论：**未发现生产路径「返回成功但不做实事」**；全仓 `TODO/FIXME/unimplemented!/todo!` 仅 1 处且为 FRB 生成代码（`rust/legado-ffi/src/frb_generated.rs:12907: unimplemented!("")`）。下列为**明确登记/条件编译/测试用**占位，逐一举证，供复核：

| # | 位置 | 形态 | 是否生产路径 | 判定/说明 |
|---|---|---|---|---|
| S-01 | `legado-core/src/search_engine.rs:96-105` `NoopSourceSearcher`（注释「空实现：直接返回空列表（用于占位和测试）」） | 返回空 Vec 的 `SourceSearcher` | 否（仅单测 `:337-409`；`lib.rs:79` 再导出，生产 grep 无引用） | 测试用占位 + 遗留框架（G-24）。建议 `#[cfg(test)]` 或删除 `MultiSourceSearcher` 框架，避免误接 |
| S-02 | `legado-js/src/host_api/source_callback.rs:140-146` `on_bookshelf_refresh_start/end` 返回空串 | 返回空字符串 | 否（全仓无引用，dead module，G-25） | 未接线模块；非生产桩 |
| S-03 | `legado-core/src/auto_task.rs:179-181` `TaskAction::Notify` | 明确返回失败（`success=false`+「核心层未发送通知」） | 是（`autoTaskExecute` 路径） | **防假成功设计**（此前假成功已改失败）；属功能未实现（无宿主通知通道），不是假实现 |
| S-04 | `legado-core/src/auto_task.rs:155-200` + `auto_task_api.rs`：core 无执行器时四类内置动作失败；FFI `FfiTaskExecutor` 真接 | 失败文案 / 真实执行 | 是 | 正确：core 拒绝、FFI 真执行（R53-A）；`Backup` 仅 JSON 为范围局限（G-17） |
| S-05 | `legado-book/src/archive.rs:571-582,707-716` RAR Android/iOS 桩 | 恒 `Err("当前平台暂不支持 RAR 解压")` | 是（移动端） | 平台条件桩，功能不可用（G-04，P1） |
| S-06 | `legado-net/src/source_checker.rs`（1833 行）简化校验被 server 自研 REST/MCP 使用 | 简化实现（正则 searchUrl + 首 href），非完整规则链 | 是（server `/api/sources/check`） | 旧简化实现保留给 Web；与 FFI 完整链分叉（G-13，P2）；有假阳风险但非「返回成功不做事」 |
| S-07 | `legado-js/src/engine.rs:166-210` `StubJsEngine`；`host_api/html_format.rs:172-186` `stub_html_format`；`legado-ffi/src/api/source_js_bindings.rs:186-190` 空 setup | 无 quickjs feature 编译档降级 | 否（CI 全部以 `--features quickjs` 跑 js/fetcher/ffi/server） | 编译特性桩；`README.md` 已声明默认档无法执行 JS 规则 |
| S-08 | `legado-ffi/src/api/audio_cache_api.rs:546-555` 多段音频缓存直接报错；`hls_playlist.rs:623,823` 两个 HLS 标签直接报错 | 显式 Err | 是 | 对齐参考/原版抛错语义（非静默假成功）；HLS 两标签为登记限制（G-21） |
| S-09 | `legado-ffi/src/api/dict_api.rs:123` `phonetic: String::new()` | 恒空字段 | 是 | 契约登记差异（G-16）；非核心假实现但字段值无意义 |
| S-10 | `legado-ffi/src/api/backup_api.rs:1738-1746` `ZIP_UNMAPPED_FILES` 5 设置文件只 warn | 跳过不落库 | 是 | 明确登记（G-12）；不静默（warn 日志） |
| S-11 | `legado-ffi/src/api/webview_api.rs` 无 Flutter 订阅者时 `has_subscribers()` 返回假 → `web_book.rs:3506` / `analyze_rule.rs:2035` 降级无头 QuickJS/忽略 | 条件降级 | 是（宿主未订阅时） | 设计如此（有订阅才走 WebView DOM 嗅探），非桩；需注意无订阅环境 webJs 语义退化 |
| S-12 | `legado-server/src/legacy/mod.rs` `GET /getJsSourceApiTokenRequired` 等 | 恒放行/布尔 | 是 | 对齐原版语义，非桩 |
| S-13 | `legado-server/src/ws/original.rs:137` `/searchBook` 未挂载 | 未实现（404） | 是 | 未实现非假成功，G-11 |

---

## 5. 与 docs/API_CONTRACT.md 不一致处

> 本轮不跑 Dart 契约自动化测试（`flutter test test/unit/api_contract_test.dart`，含 7 项交叉校验，CI 跑），只做静态抽检：抽查 15 个近期新增方法（`get_related_books/get_book_characters/matches_book_url_pattern/eval_image_action/retain_comic_images/txt_toc_rule_import_default/highlight_rule_match/backup_inspect/rss_web_view_host_call/set_http_log_recording/webdav_prune_backups/search_books_clear_expired/archive_import_7z/replace_rule_reorder` 等）**均能在 `legado-ffi/src/ffi.rs` 找到导出（含改名映射）**；未发现契约行无对应 FFI 的断链。发现文档自述层面的 3 处不一致：

1. **BookApi 方法计数叙述自相矛盾**（`docs/API_CONTRACT.md:467` 与 `:468`、附录 `:2258-2261`）：第 467 行首句写「BookApi 接口当前共 **353** 个方法」，同段落 2026-11-17 勘误又写「终值 **348**」，第 468 行写「附录 §2.x 行合计 **354**」；而其后的 2026-11-18/21/23 条目仍在追加方法。文档以 Dart 测试程序化计数为准（口径正确），但正文首句的 353 与历史勘误 348 并存、无「已过期」标注，易被当作现况照抄（本项目有「文档滞后」复发史）。建议：正文首句改为「当前计数以 `test/unit/api_contract_test.dart` 断言为准（§2/附录机器校验）」，或每次增行同步更新。
2. **§2.32 自动任务补记新旧状态矛盾**（`:1280-1298`）：`R53` 补记标题仍写「内置动作当前均为「未实现」失败」且正文 `:1284-1290` 逐条列「尚未实现」文案；其后 `R53-A`（2026-12-25，`:1298-1318`）才说明四类动作已接入真实执行链。仅 `:1282` 用一个二级引用块标「历史记录…取代」，标题与新读者首读内容仍具误导性。建议：把 R53 标题改为「【已过期】R53-B 阶段口径（已被 R53-A 取代）」或移入文末历史区。
3. **契约 §2.11 备份「未映射项」与 §4 Web 端点描述仍需读者交叉参阅历史条目**：模块注释 `rust/legado-ffi/src/api/backup_api.rs:114-116` 仍写「我方没有等价的阅读主题配置面…跳过」；契约 2026-11-17 之后的新增条目（如批43/批41）在文首长链已登记，但正文 §2.11 主体若未同步，会出现「按 §2.11 读以为 zip 媒体/设置已全恢复」的偏差；本轮只确认 `ZIP_UNMAPPED_FILES`（`:1738`）5 项仍存在，故该项是真实代码行为，契约与代码一致但读者需注意 §2.11 边界描述可能滞后于讨论串。

另：`rust/PROGRESS.md` 与 `rust/coverage_report_rust.md` 冻结于 2026-08-07/07-30（顶部已有失效横幅，不构成不一致，仅提示勿引用其「168/168、2283 测试」数字）。

---

## 6. 测试覆盖与 CI 证据

### 6.1 静态测试计数（`#[test]` / `#[tokio::test]` 行数）

| Crate | 同步 `#[test]` | 异步 `#[tokio::test]` | 合计 |
|---|---:|---:|---:|
| legado-book | 265 | 0 | 265 |
| legado-core | 857 | 26 | 883 |
| legado-db | 539 | 0 | 539 |
| legado-fetcher | 218 | 40 | 258 |
| legado-ffi | 1150 | 55 | 1205 |
| legado-js | 874 | 0 | 874 |
| legado-net | 234 | 75 | 309 |
| legado-parser | 335 | 0 | 335 |
| legado-server | 153 | 355 | 508 |
| **合计** | **4625** | **551** | **5176** |

集成测试：`legado-ffi/tests/` 24 个文件（`capability_sweep.rs` 静态能力对账 + `#[ignore]` 离线干跑 916 源、`rss_*_loopback.rs` 5 个回环、`backup_restore_runtime_vars.rs`、`cookie_http_js_writeback.rs`、`replace_rule_js_web_parity.rs`、`three_entry_parity.rs`、`server_*.rs` 6 个）；`legado-fetcher/tests/` 4 个；`legado-db/tests/integration_test.rs`。

### 6.2 CI 门禁（`.github/workflows/rust-ci.yml`）

- `cargo fmt --all -- --check` → `cargo check --workspace` → `cargo clippy --workspace --all-targets -- -D warnings` → `cargo clippy -p legado-js -p legado-fetcher -p legado-ffi -p legado-server --features quickjs --all-targets -- -D warnings`
- `cargo test --workspace`（默认档）
- `cargo test -p legado-js --features quickjs`
- `cargo test -p legado-fetcher --features quickjs`
- `cargo test -p legado-ffi --features quickjs`
- `cargo test -p legado-server --features quickjs`
- `cargo audit`（RustSec）
- 只有 `rust/**` 变更触发（文档变更不触发；本轮审计未改代码）。

### 6.3 覆盖强弱（按域）

- 强：parser（335）、js（874）、db（539）、net（309）、ffi（1205）、server（508）针对具体语义的测试密度高（例如 `backup_api.rs` 单文件 ~11k 行中含大量负例/边界测试；`audio_cache_api.rs` ~5k 行测试）。
- 中：`legado-fetcher`（258，含 web_book.rs 内嵌大量 `#[tokio::test]` 回环夹具 + `tests/` 4 文件）；`legado-book`（265，格式解析多为单测，真实文件样本有限）。
- 弱/盲区：`legado-core` 抽象层部分（但被上层测试间接覆盖）；与真实设备/真实书源行为相关项（`capability_sweep.rs` 离线干跑为 `#[ignore]`，未在 CI 跑）；`legado-server` 的 `POST /api/sources/check` 简化链与 legacy 完整链的一致性无跨实现对拍测试（G-13 无测试守卫）；参考版独有功能无测试（未实现）。

### 6.4 复核参考命令（只读，供主代理复跑）

- `rust/` 下：`cargo test -p legado-parser` / `cargo test -p legado-net` / `cargo test -p legado-ffi --features quickjs`（CI 同口径）
- `flutter_legado/` 下：`flutter test test/unit/api_contract_test.dart`（契约交叉校验）
- 缺口复核 grep（工作目录 `rust/`）：
  - `grep -rn "body_js\|use_web_view\|\.dns_ip\|web_view_delay_time" --include="*.rs" legado-*/src`
  - `grep -rn "with_proxy\|\.proxy()" --include="*.rs" legado-ffi/src legado-fetcher/src`
  - `grep -rn "getContentBatch\|content_batch" --include="*.rs" legado-*/src`
  - `grep -rn "#\[cfg(any(target_os = \"android\", target_os = \"ios\"))\]" legado-book/src/archive.rs`
  - `grep -rn "todo!\|unimplemented!\|TODO\|FIXME" --include="*.rs" legado-*/src`

---

## 7. 后续重构修改建议与原因

> 覆盖 §3 全部 P1/P2/P3 缺口与 §4 疑似桩项（按优先级排序；每项给出：建议修改方向（crate/模块、对齐参考类的类/行）、原因（语义影响、用户可见后果）、FFI 契约/裁决需求）。
> 贯穿原则：**Rust 轨优先把语义收口到单一实现（legado-parser/legado-core/legado-fetcher），FFI 只做薄包装**；凡触及新增/变更 FFI 方法或返回结构，先改 `docs/API_CONTRACT.md` 再实施（AGENTS.md 红线）。

### P1（建议优先排期）

#### SUG-01（对应 G-01）书源请求链消费 URL 选项 `webView`/`webJs`/`webViewDelayTime`/`bodyJs`/`dnsIp`
- **方向**：在 `legado-fetcher/src/web_book.rs::fetch_page`（及 `analyze_request::send_raw`）补齐 `AnalyzeUrl` 选项分支，逐条对齐参考版 `AnalyzeUrl.kt`：
  - `use_web_view`：对齐 `AnalyzeUrl.kt:466-490` → 经既有 `legado_core::webview_channel::request_and_wait`（已有 Flutter 订阅通道，参照 `web_book.rs:3506-3572` 的 `webViewGetSource`/`webView` 请求形态）发起请求；无订阅时降级并记日志（与参考版 BackstageWebView 不可用时的降级语义对齐，需在契约/注释登记）。
  - `web_js`/`web_view_delay_time`：作为 WebView 请求参数（`legado_core::webview_channel::WebViewRequest` 已含参数字段，检查 `webview_channel.rs:286-350` 模板）。
  - `body_js`：对齐 `AnalyzeUrl.kt:523-524`，在非 WebView 分支拿到 body 后以 `execute_js_with_result(body_js, result=body)` 并替换响应体（`legado-parser` 的 `JsExecutor` 已在 fetcher 注入）。
  - `dns_ip`：对齐 `AnalyzeUrl.kt:623-655`，在 `LegadoClient` 构造 per-request 客户端时覆盖 DNS（可复用 `custom_hosts.rs` 的 `Resolve` 实现，按 URL host 临时映射 → 仅本请求生效；注意与全局 hosts 优先级及并发隔离）。
- **原因**：当前这 5 个字段「解析了但永远丢弃」，是典型「看起来支持、实际静默不生效」的语义缺口；依赖 WebView 渲染的网站（JS 动态页/反爬）、依赖 `bodyJs` 二次处理、以及 `dnsIp` 直连 CDN IP 的书源会整条链路失败或返回原始未处理内容，影响搜索/目录/正文的用户可见结果。
- **契约/裁决**：`dnsIp`/`bodyJs` 为解析层内实现，无 FFI 签名变更；`webView` 依赖 Flutter 已订阅的 `webviewRequestStream` 通道（既有 FFI 方法，无需新增），但需在 `API_CONTRACT.md` §2 补记 URL 选项 `webView/webJs/webViewDelayTime` 的消费语义与「无订阅者降级」行为（文档先行）。

#### SUG-02（对应 G-02）书源 fetch 链消费 `proxy`（URL 选项与书源 `header` 的 `proxy` 键）
- **方向**：在 `legado-fetcher/src/analyze_request.rs` 的 `send_raw` 汇聚点统一接线 `analyze_url.proxy()`：为有代理的请求派生 `LegadoClient::with_proxy`（参考 `AnalyzeUrl.kt:623,710` `getProxyClient(proxy)`），或改为请求级代理选择器；同步处理 `web_book.rs` 所有直接 `fetch_simple`/分页/副内容/图片/音频路径；把 `rss/request.rs:252-258` 收敛到同一 `send_raw` 实现，删除重复分支。
- **原因**：书源 `header` 中 `proxy` 是书源作者常用的「指定出口」手段；目前只在 RSS 列表生效、书源全链被剥离后直连，导致此类书源在受限网络下全部失败（与 RSS 行为不一致），且阅读/缓存/换源路径同样受影响。
- **契约/裁决**：零 FFI 变更；`legado-net` 内部 API 可能需新增 `LegadoClient::with_request_proxy`（内部方法），不改对外契约。若涉及「代理客户端每次新建导致连接池开销」需性能裁决（可缓存 per-proxy client 以小 LRU，类似于 `no_redirect_variant` 的并发首次构建模式 `client.rs:1148-1185`）。

#### SUG-03（对应 G-03）JS 宿主 HTTP 统一走 `AnalyzeUrl` 语义 + 响应解码补 meta/chardet
- **方向**：在 `legado-js/src/host_api/network.rs`：
  - 将 `ajax_with_timeout`/`connect*`/`http_get/post/head` 的入参处理改为 `legado_parser::AnalyzeUrl`（注入当前书源/JS 执行上下文；`AnalyzeUrl::parse_with_js` 已存在，可复用 `legado-fetcher/src/js_adapter.rs:384` 的适配模式），对齐参考版 `JsExtensions.kt:107-218,504-585` → `AnalyzeUrl.getStrResponseAwait`；保留现有 `HttpOptions` 兼容作为回退仅当解析失败时（如带 `,{...}` JSON 选项与 `@js:`/`{{}}` 模板的完整解析）。
  - 响应解码：对 text 响应复用 `legado-fetcher::web_book::decode_web_response`（chardetng + header + meta，`web_book.rs:45-110`），或将该函数下沉 `legado-net`/`legado-core` 供两侧共用（避免 ffi/fetcher/js 三处各写）。
  - 至少补 `charset`（显式）、`type:"hex"`、`retry`、`followRedirects` 四项（`UrlOption` 已解析，接上即可），`proxy` 跟随 SUG-02。
- **原因**：JS 书源广泛用 `java.ajax` 取页面/接口；当前 GBK 站点无 header charset 时中文乱码（用户看到缺字/乱码正文或正则匹配全失败），`charset`/`type`/`retry` 等选项被静默忽略。统一走 `AnalyzeUrl` 还能消除 `analyze_request`/`network.rs` 两套请求实现漂移（同 G-01/02 的根因）。
- **契约/裁决**：零 FFI 签名变更；但 `legado-js` 现不依赖 `legado-parser`（设计为 host_api 内自处理），需评估依赖方向（`legado-js` 已通过 `legado-parser`? 当前 `legado-js/src/host_api/quickjs_impl.rs` 未见 `legado_parser` 引用——可把 `AnalyzeUrl` 解析后的最小请求模型注入，或允许 `legado-js → legado-parser` 单向依赖，需架构裁决）。若无依赖调整，先在 `legado-js` 内调用 `legado_core` 可共享的 URL 解析/解码接口（建议把 `decode_web_response` 与 URL option 解析下沉 `legado-core`，由 `legado-parser` 与 `legado-js` 共用，避免重复）。

#### SUG-04（对应 G-04）移动端 RAR 导入/列表解除桩
- **方向**：评估在 `legado-book/src/archive.rs` 对所有平台启用纯 Rust 解压（已有 JS 侧 `legado-js/src/host_api/archive_utils.rs` 的 RAR5 实现与安全预扫描，可提取到 `legado-book` 或共用 crate；参考版 Android 用 libarchive 支持 RAR4/5）。若 RAR4 纯 Rust 实现成本高，可先提供 RAR5 + 明确文案（现状是全部 RAR 都拒），并把 JS 侧 RAR5 能力与导入侧统一；或引入轻量 FFI 绑定 libarchive（同参考 `LibArchiveUtils.kt:9-11`）做平台实现。
- **原因**：手机端是主平台；参考版/原版均可导入 RAR（`ArchiveUtils.kt:21-103`），我方在 Android/iOS 直接失败是用户可见功能缺失（导入书籍/漫画包）。
- **契约/裁决**：FFI 签名不变（`archiveImportRar/archiveListRarFiles` 已有）；若引入新依赖（libarchive 绑定/纯 Rust RAR 库）需按「引入新依赖」路由做技术选型（研究 Agent/用户裁决），并补相应限额/路径安全测试（对齐现有 `ArchiveLimits`）。

### P2（按批排期）

#### SUG-05（对应 G-05）补齐 19 个 JS 宿主 API 名（首选 JS polyfill）
- **方向**：在 `legado-fetcher/src/source_setup.rs`（书源 setup 脚本）或 `quickjs_impl.rs` 的顶层 JS 注入中加别名映射/薄包装：
  - 对称加密旧名：`aesDecodeToByteArray`→`java.aesDecryptBytes`（需 base64 解码包装）、`aesBase64DecodeToByteArray`、`aesEncodeToBase64String`/`aesEncodeToString`/`aesEncodeToByteArray`/`aesEncodeToBase64ByteArray`/`aesEncodeArgsBase64Str`/`aesDecodeArgsBase64Str` → 对 `crypto_api`/`symmetric_crypto.rs` 现有 `aesEncrypt/aesDecrypt/aesDecryptBytes/aesBase64DecodeToString` 补齐精准语义（对齐 `JsEncodeUtils.kt:108-437` 的参数顺序与默认 AES/ECB/PKCS5Padding、`Base64` 编解码）；`desDecodeToString`/`desEncodeToString`/`desBase64DecodeToString`/`desEncodeToBase64String` 同法；`tripleDESDecodeStr`/`tripleDESEncodeArgsBase64Str`/`tripleDESDecodeArgsBase64Str`；
  - `HMacHex` → `hmacHex` 别名（`quickjs_impl.rs:1707-1725` 已有 `hmacHex`）；
  - `getZipByteArrayContent`/`getRarByteArrayContent`/`get7zByteArrayContent` → 复用 `archive_utils.rs` 已有 `resolve_archive_bytes`（`:303,883,915`）并注册到 `java`（返回 Uint8Array/JSON 字节数组按 Rhino 语义）。
- **原因**：旧书源仍使用这些 @Deprecated 别称（例如部分源用 `java.aesEncodeToBase64String`/`java.desDecodeToString` 做接口签名/正文解密）；缺失时 JS 抛 `is not a function`，整源失效。
- **契约/裁决**：零 FFI 变更（全在 JS 宿主面）；建议加 capability 门禁用例（`legado-ffi/tests/capability_batch*.rs` 已有先例）。

#### SUG-06（对应 G-06）`cache`/`cookie` 辅助方法补齐
- **方向**：`quickjs_impl.rs::register_cache_apis` 增 `get(key, onlyDisk)`（调用 `cache_store` 现有磁盘/内存分层 API）、`getInt/getLong/getDouble/getFloat/getByteArray`（参考 `CacheManager.kt:109-140` 的数值/字节解析语义）；`source_setup.rs` 的 `globalThis.cookie` 增 `clear()`（清空全部域 cookie，需新增宿主桥或复用 `clearCookies("")` 语义——需核对参考 `CookieStore.clear()`：清空所有 → 建议在 `cookie_store` 加 `clear_all()` 并注册 `java.clearCookies` 无参/空串分支，避免误删）。
- **原因**：少量书源用 `cache.getInt`/`get(key,true)`/`cookie.clear()`；缺失时 JS 抛错。补齐成本低。
- **契约/裁决**：零 FFI 变更；`clear` 语义需对照参考 `CookieStore.kt:119` 与上游 `CookieManager` 清理范围（需注意跨源共享单罐下 `cookie.clear()` 会清全部域名，与参考版「单罐」语义一致，但与当前 P2-19 跨源隔离口径有张力——建议先只加 `clear()` 并文档登记「清全罐」，由主代理/用户确认）。

#### SUG-07（对应 G-07）补齐 `Book.remark`/`listIntro`
- **方向**：`legado-core/src/models/book.rs` 增 `remark`/`list_intro`（serde camelCase）并同步 `legado-db/src/schema.rs` `books` 表两列 + 迁移（对齐 v104/最新 schema 迁移框架 `legado-db/src/migration/`）；`BookDao` 的 `ifnull(customIntro, ifnull(listIntro, intro))` 等价逻辑在 `legado-db/repository/book_repository.rs` 查书架/搜索落库映射中补齐（搜索→书架时 `listIntro` 保存搜索简介，参考 `Book.kt:138-148`）；备份 `bookshelf.json` 自动随 serde 透传（自有备份已有），供参考版 zip `bookshelf.json` 恢复。
- **原因**：参考版书架列表/详情简介优先 `customIntro → listIntro → intro`，备注 `remark` 为用户可编辑字段；我方缺列会导致参考版备份恢复丢字段、详情简介退化为空（搜索页有简介但书架详情无）。
- **契约/裁决**：模型/DB 列增量，若 FFI 返回 `Book` 结构经 JSON 无需新增方法（保持向后兼容，缺键默认 None）；属「跨轨数据模型变更」，需先更新 `docs/API_CONTRACT.md` 的 Book JSON 说明（或模型变更记录），并确认 Flutter 侧是否展示 `remark/listIntro`（若不展示，至少在 DB/JSON 层透传，由 UI 决定）。

#### SUG-08（对应 G-08）`HttpTts` 补 `speed`/`synthesisThreadCount`
- **方向**：`legado-core/src/models/misc.rs::HttpTts` 增字段（camelCase `speed`/`synthesisThreadCount`），`schema.rs` `httpTTS` 列（参考 `HttpTTS.kt:35-46` 默认 `synthesisThreadCount=1`、`speed=None`），迁移脚本 + `default_data.rs` 种子；在 `tts_speak.rs`/`audio_cache_api` 合成路径消费：`speed` 换算为 `(speed+5)/10` 乘到请求语速（参考 `HttpReadAloudService.kt:148`），`synthesisThreadCount` 约束该源并发（`audio_cache_api.rs` 并发准入/`AudioPreload`）。
- **原因**：参考版 `httpTTS.json` 导出带两字段；用户对单个朗读引擎的语速/并发设置失效；导入覆盖/再现时字段丢失。
- **契约/裁决**：模型/DB 增量（非新增 FFI 方法；`httpTtsAdd/Update` JSON 透传）；需先更新契约中 `HttpTTS` 字段说明，并确认 `AudioCache` 并发策略改动对现有 `MAX_DOWNLOAD_CONCURRENCY`/用户设置的影响（可能需要用户确认默认值）。

#### SUG-09（对应 G-09）TTS URL 合成改走 `AnalyzeUrl` 模板与请求选项
- **方向**：`legado-core/src/tts_speak.rs::build_speak_url`/`speak_text` 与 `legado-ffi/src/api/tts_speak_api.rs`：将 `engine_url` 解析交给 `legado_parser::AnalyzeUrl::parse_with_js`（注入 `speakText`/`speakSpeed`/`code` 等变量，对齐 `AnalyzeUrl.kt:385-392`；支持 URL 选项 headers/method/body/charset/timeout/retry），合成请求统一经 `legado-net`/`analyze_request` 发送；`HttpTts.header/jsLib/loginCheckJs/enabledCookieJar` 在生成请求时按书源语义处理（复用 `source_setup`/`login_check`）；`tts_speak_api` 签名保持 `(text, engine_url, speed)` 或增可选 header/json（若增参需契约先行）。
- **原因**：当前仅 4 个字面占位符替换，TTS 引擎 URL 常见写法（`{{speakSpeed}}` 外再嵌 JS 计算、自定义 header 鉴权、POST body、代理）都会失败；用户听书「在线朗读」不可用。
- **契约/裁决**：若不改 FFI 签名（只改 `engine_url` 解析语义，内部支持附加 `header` 的来源），无需契约变更；若为透传 `HttpTts` 完整字段需要扩参（如 `ttsSpeak` 增 `optionsJson`），须先更新 `API_CONTRACT.md` §2.42/§2.47 并获 UI 轨确认。

#### SUG-10（对应 G-10/G-27）`contentBatch` 扫描/批量正文执行（upstream 对齐）
- **方向**：在 `legado-fetcher/src/web_book.rs` 的正文抓取路径增加批量入口（对齐 upstream `BookContent.kt`/`BookSource.contentBatchSize()`）：当 `ruleContent.contentBatch` 非空或 JS 源声明 `maxBatchSize`+`getContentBatch` 时，批量抓取并调用 JS（注入 `result` 为章节列表）；`legado-js/src/js_source/js_source_config.rs` 增加 `maxBatchSize` 整数≥2 校验与 `getContentBatch` 配对校验（对齐 `JsSourceConfig.kt:182-208`）；`BookSource` 增辅助判定（`is_batch_content()`）。
- **原因**：upstream 完整实现；若后续同步上游书源/JS 源，批量正文声明会被静默忽略（每次逐章抓取，与源作者预期不符）；`maxBatchSize` 字段现已入库却不生效属"死字段"。
- **契约/裁决**：内部实现 + 模型字段已有（`content_rule.rs`）；若需 FFI 暴露批量 API（如 `getContentBatch` 走 `get_chapter_content` 时自动路由，无需新方法），优先放在 `getChapterContent` 内自动识别；新增能力/校验错误文案若返回给 UI，需在契约 §2.16/§2.2 补记；upstream-only 能力是否纳入当前范围可交主代理/用户确认（参考版无该字段）。

#### SUG-11（对应 G-11）挂载原版 `/searchBook` WebSocket
- **方向**：在 `legado-server/src/ws/original.rs` 补 `/searchBook` 路由（复用现有 `BookSearchWebSocket` 语义：参考 `KtorServer.kt:164` 与 `web/socket/BookSearchWebSocket.kt`，以及 `ws/search_ws.rs` 的现有搜索流能力，按原版协议返回 `{type:"searchBook", ...}` 流式结果）；鉴权/协议对齐 `rs/original.rs:9-25` 表（`Sec-WebSocket-Protocol: legado, legado.token.<b64>`；10s 首包；单槽限制）。同步补文档/测试。
- **原因**：原版/参考版 Web 管理端的「在线搜索」页依赖该 WS；当前调用我方 Web 服务该路径 404，Web 端搜索不可用（Web 阅读/书源管理其余面可用）。
- **契约/裁决**：服务端 WS（非 FFI，不计入 §2 方法数，但 `API_CONTRACT.md` §4 应登记原版 WS 端点面更新）。无跨轨 FFI 变更。

#### SUG-12（对应 G-12）zip 恢复的设置类文件迁移（或明确裁决放弃）
- **方向**：评估把 `readConfig.json`/`shareReadConfig.json`/`themeConfig.json`/`videoConfig.xml` 映射到 Flutter 的 prefs 键（Dart 侧消费）或 Rust `caches` 表 `config:` 键（需与 Flutter 设置存储对齐）；`config.xml` 的 `webDavPassword` 可解密并写回 WebDAV 服务器配置（如与现有 `servers[].config` 密码字段对齐）。若确认 Flutter/Rust 无等价配置面，则保留现状并在 `docs/API_CONTRACT.md` §2.11 明确「zip 恢复不迁移设置」并**在恢复结果里给出可读提示**（当前仅日志 warn，用户不知道设置没恢复）。
- **原因**：用户从原版/参考版 App 迁移到本 App 时，阅读排版/主题设置期望随备份迁移；静默跳过造成「恢复成功但设置全回默认」的体验落差（且当前只在 Rust 日志 warn，UI 无感知）。
- **契约/裁决**：若只补 UI 提示/恢复报告字段，需契约 §2.11 的 `RestoreStats`/返回 JSON 扩字段（契约先行）；若要映射设置，需 Flutter 轨与 Rust 轨契约对齐（跨轨）。建议用户裁决「映射」还是「显式提示不支持」。

#### SUG-13（对应 G-13）统一 server 校验到完整规则链
- **方向**：把 `legado-server/src/handlers/source_check.rs` 与 `handlers/mcp.rs` 的校验调用切到 `legado_fetcher::source_check::run_source_check`（与 `legacy/source_check_api.rs:943`/`legado-ffi/src/api/source_check_api.rs` 同一实现，补充 server 所需的 DB 写回闭包与取消令牌）；删除/降级 `legado-net/src/source_checker.rs` 为仅保留其 `CancelToken`/状态类型（或全量废弃）。
- **原因**：现有两条校验链语义不同（简化链会假阳/假阴），同一书源通过 Web 资源管理器校验和在 App 内校验得到不同结果，误导用户与自动化（MCP/批量脚本）；且简化链未接入规则级失效分组写回。
- **契约/裁决**：零 FFI 变更（server 内部实现）；需保持 `/api/sources/check` 的响应 schema 兼容（`CheckResult` 结构字段需映射），若有行为变化在 `API_CONTRACT.md` §4 补记（不新增端点）。

#### SUG-14（对应 G-14）`AnalyzeRule` JS bindings 补齐 `fromBookInfo`/`infoMap`
- **方向**：`legado-parser/src/analyze_rule.rs::execute_js_rule` 的 bindings 注入点增 `fromBookInfo`（bool 字符串化/JS boolean 注入，需按 QuickJS 值类型注入而非字符串 "false" 为真值——注意 `coerce` 层）与 `infoMap`（JSON 对象）；调用方 `legado-fetcher/src/web_book.rs`（详情解析路径置 `from_book_info=true`，发现路径传 `explore_info_map` 快照，需查 `explore_info_map.rs` 已存在）补传上下文。
- **原因**：参考版规则可用 `fromBookInfo` 判断当前是否详情解析、用 `infoMap` 取发现页参数；缺失时相关 JS 规则走错分支（例如详情规则被误判为发现、或发现变量取不到）——这类规则在真实书源中存在（否则参考不会提供）。
- **契约/裁决**：零 FFI 变更（内部绑定）；需补 `analyze_rule.rs` 单测与至少 1 条带 `fromBookInfo` 的 fixture。

#### SUG-21（对应 G-29，P2）阅读记录子系统补参考版 `readRecordDetail`/`readRecordSession` 模型与聚合
- **方向**：`legado-db`：`schema.rs`/迁移新增 `readRecordDetail`（PK `deviceId/bookName/bookAuthor/date`，列 `readTime/readWords/firstReadTime/lastReadTime`）与 `readRecordSession`（自增 id、deviceId/bookName/bookAuthor/bookUrl 归属、startTime/endTime/readWords 等，对齐 `ReadRecordSession.kt:9-47`）；`read_record_repository.rs` 实现逐日聚合/会话写入与「连续会话 20 分钟内合并」等（对齐 `ReadRecordRepository.kt:45-84,359-490,792-930`）；`legado-ffi/src/api/read_record_api.rs` 在 `upsert`/`update_last_read` 时同步写 `readRecordDetail`（时长+字数）与 `readRecordSession`，并补 `readRecordDetailList(bookUrl?)/readRecordSessionList(...)` 等查询（若 UI 消费需契约先行）；保留现有 `readRecord`（13 字段）与 `readRecordDaily` 作为兼容/热力图数据源，迁移期可回填。
- **原因**：参考版阅读记录页（`ui/book/readRecord/ReadRecordScreen.kt`、`BookInfoReadRecordSheet.kt:118`）展示字数、会话时间线、按书副本分别计时、多设备合并与重复修复；我方仅有每日总秒数 → 用户从参考版迁入后历史和字数/时间线缺失，统计能力明显弱于参考版（阅读统计是参考版用户可见主页面之一）。
- **契约/裁决**：DB 新增表/列属跨轨数据模型变更，查询若要给 Flutter 使用需先更新 `docs/API_CONTRACT.md`（§2.12 阅读记录组新增/扩字段，并同步 Dart `BookApi`）；建议先作为独立子项调研「字数统计/时间线是否在当前 UI 范围」由主代理/用户确认（参考版独有重构，不等于原版 26 表能力），或只落 DB 采集与会话兼容（零 UI 契约变更）后续再接 UI。

### P3（卫生/低优/登记项，可随手或按批处理）

#### SUG-15（对应 G-15 / 参考独有）`RssSource.redirectPolicy` 与 `Book.folderName`/`BookSource.homepageModules`
- **方向**：若值域模型要与参考版对齐，`RssSource` 增 `redirectPolicy`（默认 `ASK_CROSS_ORIGIN`）并接入 RSS 阅读 WebView 的重定向策略逻辑（参考 `ui/rss/...` 为参考版独有 UI 行为）；`folderName`/`homepageModules` 属参考版独有书架文件夹/首页模块（与我方 Flutter 现有文件夹分组/首页实现不同源），如用户裁决不做则保持不建模并在字段兼容文档登记。
- **原因**：参考版较新功能，非原版/授权范围；不补则仅影响参考版特有配置项导入保真。
- **契约/裁决**：需用户裁决（参考版独有，按红线默认不新增）。

#### SUG-16（对应 G-16）字典结果结构化（`phonetic`/逐规则页签）
- **方向**：若 UI 需要还原参考版体验：`DictEntry` 增可选 `sections:[{ruleName, htmlOrText, phonetic?}]`（FFI DTO 变更 → 契约先行）；或维持扁平契约，仅在 Dart 侧按 `【规则名】` 前缀拆分显示（无需 Rust 改动）；`phonetic` 可在解析规则结果时用正则提取音标（参考版 Dictionary 也主要是 HTML 文本，无结构化音标，故非必要）。
- **原因**：当前扁平文本在 UI 上无法呈现参考版「每字典一页签 + WebView HTML」形态；用户看词典弹窗体验下降（功能仍可用，属展示层差异）。
- **契约/裁决**：若改 DTO 需先更新 `API_CONTRACT.md` §3 需求 4 / §2.x 字典节并同步 UI 轨；若接受扁平化则仅需文档确认（现状已登记）。

#### SUG-17（对应 G-17）自动任务：补 Notify 宿主通道与对齐 upstream 协议（或明确以我方可控协议为准）
- **方向**：短期：`Notify` 由宿主（Flutter）经平台通知通道实现——在 FFI 返回「需宿主通知」事件或新增可选 `notification` 回调（`AutoTask` 执行在 FFI 的 `FfiTaskExecutor` 已可拿到协议，可加日志/事件流；Flutter 已监听任务结果，可在结果里识别 `Notify` 并弹系统通知，无需新 FFI 方法）。中期：评估是否兼容 upstream `AutoTaskProtocol` 的 `refreshtoc`/`notify` JSON actions（新增解析分支，保留现有 `TaskProtocol` 兼容）；`Backup` 任务可在 `FfiTaskExecutor::backup` 后调用 WebDAV 上传/保留清理逻辑（复用 `backup_api`/`webdav_api` 单实现）。
- **原因**：自动任务的「通知」当前固定失败，用户配置的通知型任务永远失败；`Backup` 不遵循 WebDAV 自动备份设置会让「定时备份」只落本地；协议与原版分叉会让「从原版导出自动任务」不兼容（但参考版无该功能，优先级低）。
- **契约/裁决**：Notify 若要走 FFI 事件需契约先行（新增事件/返回字段）；WebDAV 自动备份属行为补全，不改签名；upstream 协议兼容属范围决策（需用户确认，因参考版无此功能）。

#### SUG-18（对应 G-18/G-19/G-20/G-21/G-22/G-23/G-26）登记差异的收尾建议
- **G-18 去重标题第二分支**：在 `legado-core/src/content_processor.rs` 增加 `display_title` 入参/上下文（调用方 `reader.rs` 传替换规则后的标题），按 `ContentProcessor.kt:132-145` 二次匹配；风险低，可作为语义补齐。
- **G-19 在线 TXT 缩进**：`web_book.rs::apply_content_replace_regex` 已有 `source` 上下文（`base_url/source_url`），可判断书源类型（`source.book_source_type == text` 时对在线 TXT 做 `\n　　` 缩进）；若 FFI 签名不足可改由调用方（`reader.rs`/`get_content_with_meta`）传入 `is_online_txt`；低风险。
- **G-20 `Max-Age=0`**：`legado-net/src/cookie_jar.rs` 补 `Max-Age=0`/`Expires` 过期删除语义（对齐 RFC 6265 与参考 OkHttp CookieJar），影响个别登录态清除；
- **G-21 HLS**：在 `hls_playlist.rs` 注释/文档保留不支持项；若后续有需求再接 `SAMPLE-AES` 解密（需用户裁决，参考版/原版也未必支持）；`EXT-X-I-FRAMES-ONLY` 无实际音频多数可忽略。
- **G-22 RAR4**：随 SUG-04 一并解决（统一解压层）；
- **G-23 RelatedBooks 变量**：`related_books_api.rs` 调用发现链前注入 `Book` 变量（给 `AnalyzeUrl::parse_with_js` 传 `TemplateContext`/变量 map，参考 `RelatedBooks.kt`），有契约 §2.55 无签名变化，需补测试；
- **G-26 serverID**：保持现状（Dart 处理），在契约/注释注明 `serverID` 由 Dart 侧解析远程书 URL，Rust 不消费，避免误判。

#### SUG-19（对应 G-24/G-25/S-01/S-02 等疑似桩/死代码卫生）
- `legado-core/src/search_engine.rs`：将 `NoopSourceSearcher`/`MultiSourceSearcher` 标 `#[cfg(test)]`（或迁移至 `#[cfg(test)] mod tests`），`lib.rs` 不再对外导出，避免后续误接造成「搜索结果恒空」的假实现风险；`search_engine.rs` 若确认无新用途可整体删除（`search.rs` 已有生产实现）；
- `legado-js/src/host_api/source_callback.rs`：若 `SourceCallbackRegistry` 无计划接线，删除或标 `#[allow(dead_code)]` 并在模块文档注明「未接线（参考版 SourceCallBack 的 UI 回调由 `source_callback_api::callBackJs` 覆盖）」；
- `legado-net/src/source_checker.rs`：随 SUG-13 收敛后清理；
- `legado-ffi/src/api/source_js_bindings.rs`/`engine.rs` 的非 quickjs 桩：保持（CI 已有 quickjs 档），但在 `README.md`/契约明确「默认特性构建不可执行 JS 书源」的出厂约束（已有部分说明，建议补齐到 FFI 构建文档）。

#### SUG-20（对应 G-28 参考版独有扩展 + 授权在案 AI 摘要）
- **方向**：不在本轮自行实施。建议主代理按 `docs/REFACTORING_ACTIVE_PLAN.md:633` 与 `docs/REMAINING_WORK_INVENTORY_20261120.md` R42 的既有口径，把「AI 摘要改写」作为已获授权的独立子项单独排期（契约先行：`getAiSummary` 等），其余 39 张参考版独有扩展表（AI 对话/BGM/声音池/云 TTS/首页模块/知识大纲/人物关系/搜索内容历史等）逐项列「是否授权」清单交用户裁决（阅读记录 2 表另见 SUG-21，不在此授权清单内）；未获授权前维持 ⛔ 不新增（符合 AGENTS.md 重构红线）。
- **原因**：这些是参考版 fork 扩展，非 Android 原版功能，按红线默认禁止新增；但其中 AI 摘要/角色卡/相关书 2026-09-05 已授权（角色卡手动闭环、相关书已落地，AI 摘要未排期），若不显式收口会出现「授权在案却长期无进度」的悬空项。
- **契约/裁决**：任何一项立项均需用户裁决 + `API_CONTRACT.md` 契约先行；本轮只登记，不建议直接排期。

### 建议排期总览

| 优先级 | 建议项 | 涉及 crate | 契约/裁决 |
|---|---|---|---|
| P1 | SUG-01 URL 选项消费、SUG-02 书源代理、SUG-03 JS HTTP 统一/解码、SUG-04 移动 RAR | parser/fetcher/net/js/book | 契约 §2 行为补记（无新增方法）；SUG-04 新依赖需选型裁决 |
| P2 | SUG-05 JS API 名、SUG-06 cache/cookie 辅助、SUG-07 Book 字段、SUG-08 HttpTTS 字段、SUG-09 TTS AnalyzeUrl、SUG-10 contentBatch、SUG-11 /searchBook WS、SUG-12 zip 设置恢复、SUG-13 server 校验统一、SUG-14 JS bindings、SUG-21 阅读记录明细/会话 | js/book/db/core/fetcher/server | SUG-07/08/09/12/14/21 涉及契约/模型说明，先改 `API_CONTRACT.md`；SUG-06 `cookie.clear()` 语义、SUG-12 恢复策略、SUG-21 范围需裁决 |
| P3 | SUG-15 参考版字段、SUG-16 字典结构化、SUG-17 自动任务、SUG-18 登记差异收尾、SUG-19 死代码卫生、SUG-20 参考版扩展/授权项 | 全程 | 参考版独有项需用户裁决 |

---

## 8. 署名

> 线2 Rust 核心覆盖审查子代理 ｜ 2026-12-26
