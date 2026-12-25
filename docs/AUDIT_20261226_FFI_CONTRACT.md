# FFI 契约与双端绑定健康度审查报告（2026-12-26）

- 审查对象：仓库 `D:\OH-WorkSpace\LegadoTeam\legado`，HEAD `bb5713dc34d420723b71f325a2f16a4c2407b036`（2026-12-25 18:04:30 +0800，工作树无未提交源码改动）
- 审查方式：只读静态审查 + 只读执行 `rust/scripts/rust-fingerprint.ps1 -Check`；未修改任何代码、未 commit、未 push、未运行 `cargo build/test` 与 `flutter test`（遵守只读纪律）
- 分析工具：Python 3.11（`python -X utf8`）独立复刻 `flutter_legado/test/unit/api_contract_test.dart` 的解析逻辑并做双向对照（临时脚本已清理；结论均附文件:行号或命令输出）
- 说明：任务书所述 `rust/legado-ffi/src/api/*.rs` 为内部业务模块，真正的 FRB 导出面位于 `rust/legado-ffi/src/ffi.rs` 的 `pub mod ffi`（`ffi.rs:3`「所有 `pub fn` 会被 frb codegen 自动生成为 Dart bindings」；`api/mod.rs:1-3`「各子模块实现具体的业务操作，由 bridge.rs 的 FFI 函数调用」）。本报告以 `ffi.rs` 的导出面为契约对照基准，同时附 `api/*.rs` 扫描统计。

---

## 0. 结论摘要

| 维度 | 结论 |
|---|---|
| 契约计数自洽 | §2.x 实际 354 行、53 个方法章节（+ §2.44 备注节 = 54 模块），章节标题声明数逐节一致；附录合计 354 = 附录各行之和；BookApi 实际 353 = 文档声明 353；§1.7 表 A 16 对 + 表 B 174 对 = 190 对，与导语/表题一致 |
| 契约 ↔ Rust FFI 方法面 | 342 个唯一 FFI 导出全部有归属（契约映射/豁免/注入/预留/正文），**0 个孤儿导出**；§2.x 中 **0 个** FFI 映射缺失（8 个无直接 FFI 别名中 7 个为纯 Dart 组合实现、1 个 `getCachedChapter` 经 §2.41 别名映射到 `cache_get_chapter`） |
| 契约签名一致性 | **发现 20 处 §2.x 签名列与 BookApi 实际声明不一致**（多因契约签名沿 FFI 位置参数/裸 JSON 口径书写，而 BookApi 为命名参数/反序列化类型），CI 契约测试仅冻结 §2.52/§2.53 签名，无法拦住；另 §2.41 5 行只有名称无签名 |
| 非 Result 导出登记 | §1.6/§1.6.1 登记表不完整：20 个非 `Result` 导出中仅 15 个入表，**漏 5 个**：`set_cache_dir`、`search_cancel`、`search_pause`、`search_resume`、`apply_replace_rules_to_source`（其中 §1.6.1 声称「以下 6 个」注入实际有 7 个） |
| Dart 三端一致性 | `BookApi(353) ⊆ RustApi(372)` 且 `⊆ MockBookApi(371)`，缺失 0；RustApi 相对 BookApi 的公共额外方法恰为 `{refreshReadBookConfig, toString}`、Mock 公共额外方法为空；RustApi/MockBookApi 与 BookApi 的参数结构/返回类型**语义差异 0** |
| 契约测试有效性 | `flutter_legado/test/unit/api_contract_test.dart` 仍存在，7 组断言按静态复演**全部应通过**，计数基线与当前文档一致（353/354/16/174/190）；但签名覆盖仅 §2.52/§2.53，且不校验 Mock 语义行为 |
| 生成物/.so 同步 | FRB content hash 双端一致：`192145144`；`ffi/ffi.dart` 342 个生成 wrapper ↔ `ffi.rs` 342 唯一导出双向闭合；三 ABI `.so` 的 `.so.meta` `contentHash=192145144`、`rustFingerprint=2c28da5e…994`，`rust-fingerprint.ps1 -Check` 输出 `DECISION=REUSE`，未陈旧 |
| Mock 语义分叉 | 抽查 12 个高频方法，**高风险分叉 6 类**（`importBooks` 不入库、`backup/restore/backupInspect` 假成功、`getChapterContent*` 占位正文且不抛错、`getChapters` 不懒解析、`updateBook` 无保护列合并、`searchBooks` 忽略 `sourceUrls` 且无错误路径；`searchMultiStream` `has_more` 恒 true） |

---

## 1. 契约一致性

### 1.1 文档结构与计数（实测）

`docs/API_CONTRACT.md` 第 466-468 行声明：

- 共 54 个方法模块（§2.1–§2.56，编号跳过 2.24/2.27）+ §2.44 备注节；
- BookApi 接口当前共 **353** 个方法；
- 附录 §2.x 行合计 **354**。

程序化提取（逐行扫描 §2.x 表格首列 `` | `方法(...)` | ``）：

- §2.x 数据行合计 **354**；有「N 个方法」标题的章节 **53** 个 + `### 2.44 数据层实现备注（不涉契约签名）` = **54** 个模块；
- 各章节标题声明数 vs 实际行数：**0 处不一致**（如 §2.2=15、§2.3=33、§2.4=19、§2.5=19、§2.43=11、§2.53=12、§2.56=3 等均吻合）；
- 附录合计行 `statedTotal=354`，附录各行计数之和 `sum=354`，且附录标题集合与 §2.x 方法章节标题集合双射一致；
- `book_api.dart` 双解析器计数：结构扫描 = 353，正则扫描 = 353，二者方法名集合完全相同，均等于文档声明 353；
- §1.7 表 A 实际 16 行（导语「以下 16 对」、测试冻结值 16 均一致）；表 B 实际 174 行（表题链式终值 174、导语「另有 174 对」一致）；16+174=190 与导语「两类合计 190 对」一致；
- §1.7 表 A/表 B 的 BookApi 列全部存在于 `book_api.dart`；§2.x 行名除 `rssUpdateSource`（文档 §2 第 468 行已明示为尚未封装进 BookApi 的纯 FFI）外全部对应 BookApi 方法或 §1.7 别名。

### 1.2 契约 → Rust FFI 映射闭合

提取口径：`rust/legado-ffi/src/ffi.rs` 的 `pub mod ffi`（起始 `ffi.rs:83`）内 `pub fn` / `pub async fn`：

- 共 **343 条声明 / 342 个唯一名**（`js_eval` 在 `ffi.rs:1886` 与 `ffi.rs:1899` 有 `#[cfg(feature = "quickjs")]` / `#[cfg(not(feature = "quickjs"))]` 双实现，按名去重）；
- 逐项映射规则：§1.7 表 B 显式映射 → §1.7 表 A 改名对按归一化名匹配 → BookApi 归一化名直接匹配；再并入 §1.6 豁免表（9）、§1.6.1 注入表（6）、§1.6.1 附加预留登记（3：`source_login_v1` / `verification_pending` / `webview_pending`，登记行 `docs/API_CONTRACT.md:250-254`）及正文提及的 `set_cache_dir`（`docs/API_CONTRACT.md:237`）；
- 结果：**342/342 全部被引用，孤儿导出 = 0**；
- 反方向：§2.x 354 行中 346 行可解析到 FFI 导出；剩余 8 行为：
  - 7 个纯 Dart 组合实现（不直接对应单个 FFI，均经其它 FFI 组合或文件 IO 完成）：`importRssSources`（§2.5，line 676）、`exportRssSources`（§2.5，line 677）、`scanLocalBooks`（§2.6，line 773）、`parseTxt`（§2.23，line 1174）、`exportBook`（§2.23，line 1176）、`getHttpTtsList`（§2.25，line 1183）、`exportHttpTts`（§2.25，line 1188）；实现在 `rust_api_media_format.part.dart:162/235/296/336`、`rust_api_search_rss.part.dart:292/309/500`；
  - 1 个 `getCachedChapter`（§2.16 line 1100）：经 §1.7 表 A（line 272）映射到 §2.41 的 `cacheGetChapter` 行，后者对应 FFI `cache_get_chapter`（`ffi.rs:2426`）。

**「契约声明但 Rust 不存在」**：FFI 层面 0 项；§1.7 表 A/B 引用的 FFI 名在 `ffi.rs` 中全部存在；`rssUpdateSource` 对应 `rss_update_source` 已存在（表 B 由 `updateRssSource` 映射）。

**「Rust 存在但契约未登记」**：FFI 方法层面 0 项；补充发现 **非 Result 豁免登记表不完整**：

- `ffi.rs` 中实际不返回 `Result<_, BridgeError>` 的导出共 **20 个**：
  - 10 个返回 `()`：`set_device_id`(104)、`set_theme_config`(113)、`set_theme_mode`(122)、`set_read_book_config`(131)、`set_cache_dir`(148)、`set_image_cache_dir`(161)、`set_audio_cache_dir`(172)、`search_cancel`(781)、`search_pause`(822)、`search_resume`(827)；
  - 10 个返回值非 Result：`version`(177)、`apply_replace_rules_to_source`(2179)、`backup_list`(2945)、`server_stop`(2964)、`server_status`(2969)、`archive_is_archive`(3365)、`auto_task_normalize_script`(3436)、`auto_task_can_refresh_toc`(3441)、`auto_task_next_due_at`(3462)、`audio_with_play_mode`(3601)。
- §1.6 表登记 9 个返回值豁免（`docs/API_CONTRACT.md:213-223`）；§1.6.1 表登记 6 个进程注入（`:231-238`，标题明写「以下 6 个」）；合计登记 15 个。
- **未入表 5 个**：`set_cache_dir`（仅正文提及，line 237 / 1728；实际由 `rust_api.dart:270` `bridge.setCacheDir` 调用，是第 7 个 void 进程注入，§1.6.1「6 个」口径少 1）；`search_cancel` / `search_pause` / `search_resume`（void，映射 §2.4 `cancelSearch`/`pauseSearch`/`resumeSearch`，`rust_api_search_rss.part.dart:83/87/91`，但未在 §1.6/§1.6.1 登记非 Result）；`apply_replace_rules_to_source`（返回裸 `String` 但无 Result，contract §2.8 line 801 说明「不上抛 FFI」，未进 §1.6 表）。
- 影响：§1.6 「其余新增 FFI 仍遵循 Result<_, BridgeError> 铁律」的表述与实际 5 个例外不符，属登记漂移（见 §5 建议 P1-1）。

### 1.3 签名不一致清单（契约 §2.x vs BookApi 实际声明）

方法：解析 `book_api.dart` 每个方法声明的参数结构（位置必选/位置可选/命名参数及其 `required`/默认值）与返回类型，对 §2.x 签名列（已剔除「（…说明…）」「——」等注释尾巴）做语义比对；`RustApi`/`MockBookApi` 与 `BookApi` 的比对结果均为 0 差异（见 §2.1）。共 **20 处不一致**，全部为「契约签名列写法与 BookApi 实际声明不一致」，其中 1 处涉及 BookApi 能力缺口（`saveChapterContent` 的 `chapterUrl`）：

| # | 节/行 | 契约 §2.x 签名（原文） | BookApi 实际声明 | 性质与判定 |
|---|---|---|---|---|
| 1 | §2.4 L633 | `saveCoverRule(String ruleJson)` | `saveCoverRule(Map<String, dynamic> rule)`（`book_api.dart:1595`） | 类型/参数名不一致：契约写 FFI/Rust 入参 JSON 串，BookApi 为 Map；Rust FFI `save_cover_rule(rule_json: String)`（`ffi.rs:3012`），RustApi `jsonEncode` 包装属预期。属**文档签名口径漂移** |
| 2 | §2.17 L1108 | `webbookChapters(String sourceJson, String bookUrl)` | `webbookChapters(String sourceJson, String bookUrl, {String tocUrl = '', String bookName = ''})`（`book_api.dart:1415`） | 契约**漏记 2 个可选命名参数**；Rust FFI `webbook_chapters(source_json, book_url, toc_url, book_name)`（`ffi.rs:1702`）与 BookApi/RustApi 均已有该两参 |
| 3 | §2.18 L1126 | `exploreParseUrl(String exploreUrl, {String sourceJson})` | `exploreParseUrl(String exploreUrl, {String sourceJson = ''})`（`book_api.dart` 对应声明） | 契约漏默认值 `= ''`；Rust FFI `explore_parse_url(explore_url, source_json)`（`ffi.rs:1762`）实际两参均必传 |
| 4 | §2.35 L1426 | `rssListReadRecords({int? limit})` | `rssListReadRecords([int? limit])`（`book_api.dart:600`） | 命名可选 vs 位置可选（调用约定差异）；FFI `rss_list_read_records(limit: Option<i32>)`（`ffi.rs:1311`） |
| 5 | §2.35 L1427 | `rssListReadRecordsByOrigin(String origin, {int? limit})` | `rssListReadRecordsByOrigin(String origin, [int? limit])`（`book_api.dart:603`） | 同上；FFI `ffi.rs:1317` |
| 6 | §2.37 L1474 | `jsSourceExtract({required String content})` | `extractJsSource(String content)`（`book_api.dart:191`） | 命名必选 vs 位置必选；另 §1.7 表 A 已将 BookApi 名 `extractJsSource` 对到契约名 `jsSourceExtract`（L262） |
| 7 | §2.37 L1475 | `jsSourceSyntaxCheck({required String content})` | `checkJsSourceSyntax(String content)`（`book_api.dart:194`） | 同上（§1.7 表 A L263） |
| 8 | §2.37 L1476 | `jsSourceStampLastUpdateTime({required String content, required int stamp})` | `stampJsSourceLastUpdateTime(String content, int stamp)`（`book_api.dart:197`） | 同上（§1.7 表 A L264） |
| 9 | §2.39 L1509 | `ruleSubUpdateOrder({required String idsJson})` | `ruleSubUpdateOrder({required List<int> ids})`（`book_api.dart:2146`） | 类型不一致：契约写 FFI JSON 串，BookApi 为 `List<int>`；FFI `rule_sub_update_order(ids_json: String)`（`ffi.rs:3729`），RustApi 在 `rust_api_content_ext.part.dart:292-293` `jsonEncode(ids)` |
| 10 | §2.43 L1570 | `saveChapterContent({... required String content, String chapterUrl = ''})` | `saveChapterContent({required String bookUrl, int chapterIndex, String title, String content})`（`book_api.dart:784`） | **契约多出可选参 `chapterUrl = ''`，BookApi 无此参数**；Rust FFI `save_chapter_content(book_url, chapter_index, title, content, chapter_url)`（`ffi.rs:2709`）第 5 参必传，`rust_api_reader_data.part.dart:298-309` 恒传 `''`（注释「空串由 Rust 侧从 DB 章节表回填」）。属**能力未透出到 BookApi**（文档超前于 BookApi） |
| 11 | §2.43 L1613 | `cacheDownloadStart({required String bookUrl, required int startChapter, required int endChapter})` | `cacheDownloadStart(String bookUrl, int startChapter, int endChapter)`（`book_api.dart:1178`） | 命名必选 vs 位置必选；FFI `cache_download_start(book_url, start_chapter, end_chapter)` 位置参数 |
| 12 | §2.43 L1614 | `cacheDownloadProgress(String taskId)` | `cacheDownloadProgress(int taskId)`（`book_api.dart:1185`） | **类型不一致**：契约写 `String`，BookApi 为 `int`；Rust FFI `cache_download_progress(task_id: i64)`（`ffi.rs:2748`）为整数，故**契约文档落后/错误**（实现侧 BookApi 与 FFI 一致为 int） |
| 13 | §2.43 L1615 | `cacheDownloadCancel(String taskId)` | `cacheDownloadCancel(int taskId)`（`book_api.dart:1188`） | 同上；FFI `cache_download_cancel(task_id: i64)`（`ffi.rs:2754`） |
| 14 | §2.43 L1648 | `cacheListCachedChapterUrls({required String bookUrl})` → `Future<String>` | `listCachedChapterUrls(String bookUrl)` → `Future<List<String>>`（`book_api.dart:1164`） | 参数命名 vs 位置 + 返回类型：契约写 FFI 裸 JSON 串，BookApi 为解析后的 `List<String>`；FFI `ffi.rs:2435` 返回 `Result<String>`，Dart 在 `rust_api_discovery_cache.part.dart:267` 解析。属文档口径漂移（§1.7 表 A L268 亦登记） |
| 15 | §2.43 L1667 | `cacheListCachedChapters({required String bookUrl})` → `Future<String>` | `listCachedChapters(String bookUrl)` → `Future<Map<String, String>>`（`book_api.dart:1170`） | 同上（§1.7 表 A L269） |
| 16 | §2.43 L1688 | `cacheDownloadRunningChapters({required String bookUrl})` → `Future<String>` | `listDownloadingChapters(String bookUrl)` → `Future<List<int>>`（§1.7 表 A L270） | 同上（位置参数 + 返回 `List<int>`） |
| 17 | §2.43 L1703 | `cacheDownloadFailedChapters({required String bookUrl})` → `Future<String>` | `listFailedChapters(String bookUrl)` → `Future<List<int>>`（§1.7 表 A L271） | 同上 |
| 18 | §2.46 L1735 | `getImageCache({required String bookUrl, required String url})` | `getImageCache(String bookUrl, String url)`（`book_api.dart:1231`） | 命名**必选**参数 vs 位置参数；FFI `get_image_cache(book_url, url)`（`ffi.rs:2505`）位置参数 |
| 19 | §2.51 L1859 | `directLinkUpload(String ruleJson, String fileName, String contentType, {String? content, String? filePath})` | `directLinkUpload({required String ruleJson, required String fileName, required String contentType, String? content, String? filePath})`（`book_api.dart:1884-1892`） | 前 3 参契约写位置、BookApi 全命名（5 参均为命名）；FFI 为位置 5 参（`ffi.rs:3762-3768`） |
| 20 | §2.56 L2006 | `getBookCharacters({required String bookUrl, int limit})` | `getBookCharacters({required String bookUrl, int limit = 50})`（`book_api.dart:1360-1363`） | 契约漏默认值 `= 50`（Rust 侧语义 `<=0` 取 50、`>500` 截断，契约说明列已写但签名漏默认） |

补充：

- **§2.41「契约外已实现 FFI 补登记」5 行**（L1537-1541：`backupList`、`cacheGetChapter`、`bookGroupSetShow`、`httpTtsSetEnabled`、`dictLookup`）表格为 3 列「函数/所属模块/说明」，**没有任何入参/返回签名信息**；其中 5 个均已在 BookApi 封装，但契约未给签名，无法自动比对（见 §5 P1-2）。
- 已核对 26 处「映射 FFI 参数个数 ≠ BookApi 参数个数」的情况，均为 JSON 桥接设计性差异（Dart wrapper 解包对象为多基本参、追加 `sink: StreamSink`、可选参数合并 `options_json` 等），抽查未见契约漏参（除 #2 `webbookChapters`、#10 `saveChapterContent` 两处已列）。例如：`addBook`→`bookshelf_add(book_json)`、`searchSource`→`source_switch_search(book_name, author, source_urls_json, options_json)`（契约 §2.4 第 644-648 行有此扩展说明）、`searchMultiStream` 追加 `sink` 等。
- 典型需关注的实现不一致为 #12/#13（契约 `String taskId` vs 实现 `int`）与 #10（契约多出 `chapterUrl` 可选参，BookApi 未透出），其余 17 处属契约签名列的书写口径（位置 vs 命名、FFI 裸 JSON vs Dart 解析类型、默认值缺失）与实现脱节。

### 1.4 `rust/legado-ffi/src/api/*.rs` 扫描结果（内部实现层）

- 扫描 `rust/legado-ffi/src/api/*.rs`（67 个文件含 `pub fn`）：唯一 `pub fn` 名称 **409** 个，其中 `pub async fn` 声明 7 处；数量前列：`download_api.rs` 23、`reader.rs` 18、`rss.rs` 16、`auto_task_api.rs` 13、`bookshelf.rs` 13、`webdav_api.rs` 13、`cache_api.rs` 12、`highlight_api.rs` 12、`privacy_api.rs` 12、`search.rs` 11、`source.rs` 11；
- 其中 150 个名称同时出现在 `ffi.rs`（同名内部函数与 FFI 入口同名不同层）；
- 这些 `pub fn` 为 crate 内业务实现（`api/mod.rs:1-3`），不是 FRB 导出面；契约 §1.7 表 B 的生成口径也是「`ffi.rs` 的 `pub fn` 导出面」（`docs/API_CONTRACT.md:281`）。因此契约方法登记比对以 `ffi.rs` 为准，`api/*.rs` 不构成契约漏登记项。

---

## 2. Dart 三端一致性与契约测试有效性

### 2.1 三端方法面（名称级 + 参数结构级）

| 类 | 文件 | 结构解析方法数 | 说明 |
|---|---|---|---|
| `BookApi`（抽象） | `flutter_legado/lib/src/services/book_api.dart` | **353** | 结构解析 = 正则解析 = 353，集合完全相同；文档声明 353 |
| `RustApi`（真实 FFI） | `rust_api.dart` + 8 个 part | **372** | 含 353 个 BookApi 方法 + 2 个额外公共方法（`refreshReadBookConfig`、`toString`）+ 17 个 `_` 私有辅助；**BookApi - RustApi = 0** |
| `MockBookApi` | `mock_book_api.dart` + 8 个 part | **371** | 含 353 个 BookApi 方法 + 0 个额外公共方法 + 18 个 `_` 私有辅助；**BookApi - MockBookApi = 0** |

- 参数结构 + 返回类型语义比对（位置必选/位置可选/命名参数 `required`/默认值/返回类型）：
  - `RustApi` vs `BookApi`：**0 差异**；
  - `MockBookApi` vs `BookApi`：**0 差异**；
  - 三端方法面完全闭合，`test/unit/api_contract_test.dart:233-274` 的「BookApi ⊆ RustApi 且 ⊆ Mock」、「公共额外方法钉死」两条断言成立。

### 2.2 契约测试当前有效性与基线核对

测试文件：`flutter_legado/test/unit/api_contract_test.dart`（1065 行，未删除/未跳过）。7 组断言经 Python 独立静态复演，全部通过：

| # | 断言（测试行号） | 复演结果 / 基线 |
|---|---|---|
| 1 | 契约结构前置：§1.7 与附录合计行存在（149-152） | 存在（§1.7 L256；附录合计 L2260 附近） |
| 2 | §1.7 自洽：表 A/B 行数 == 导语与表题声明；A+B==合计；表 A 冻结 16（154-231） | 表 A=16、表 B=174、合计 190；表题终值 174；均一致 |
| 3 | BookApi ⊆ RustApi 且 ⊆ MockBookApi（233-249） | 缺失 0 / 0 |
| 4 | 公共额外方法钉死：RustApi={refreshReadBookConfig, toString}，Mock=∅（251-274） | 实测完全一致 |
| 5 | 每个 BookApi 方法在契约登记（§2.x 直接行或 §1.7 等价对）；无幽灵引用（276-292） | 未登记 0；§1.7 引用的不存在契约名 0 |
| 6 | §2.x 每节声明数 == 实际行数；§2.52/§2.53 签名冻结；附录双射与合计；文档 BookApi 总数 == 双解析器计数（294-519） | 53 节全部匹配；§2.52 的 5 组 + §2.53 的 12 组签名/返回常量共 34 项均在文档原文逐字可找到；附录 354=354；docCount 353 == 结构 353 == 正则 353；`_declOpenParen` 修复（708-723）与双解析交叉检查（485-505）仍在 |
| 7 | Rust FFI 导出面 ↔ Dart wrapper 双向闭合（528-599） | `ffi.rs` 342 唯一导出 ↔ `ffi/ffi.dart` 342 个生成 wrapper；双向差集 0；允许名单 `_ffiAllowedRustOnly`/`_ffiAllowedDartOnly` 均为空（606-609）；归一化无碰撞 |

**测试有效性结论**：契约测试**仍存在且断言有效**，计数基线与当前文档/源码一致（353/354/16/174/190），双解析器防复发闸门和第三边（ffi.rs↔ffi.dart）闭合检查都在位。注意本审查未运行 `flutter test`（只读纪律），以上为静态复演结论。

### 2.3 测试覆盖缺口（本轮新发现）

1. **§2.x 签名未被普遍冻结**：测试只为 §2.52（5 方法）与 §2.53（12 方法）硬编码了签名/返回期望（`api_contract_test.dart:306-436`）；其余 §2.x 签名列未与 `book_api.dart`/`rust_api.dart`/`mock_book_api.dart` 做参数结构比对，因此 §1.3 的 20 处签名漂移 CI 全绿也不暴露。
2. **纸面计数不改语义**：测试只校验「方法是否存在/签名冻结（两节）/章节计数」，不校验文档说明列、不校验 Rust FFI 峰值入参/返回语义，也不校验 Mock 行为。
3. **§2.41 5 行无签名**，测试对其只做名称/计数级覆盖。
4. **非 Result 豁免登记表无测试**：§1.6/§1.6.1 与 `ffi.rs` 实际返回类型（是否 `Result`）之间没有断言，导致 5 个漏登记未被发现。

---

## 3. 生成物 / `.so` 同步状态

### 3.1 FRB 生成物 content hash

| 侧 | 文件:行 | 值 |
|---|---|---|
| Rust | `rust/legado-ffi/src/frb_generated.rs:40` | `FLUTTER_RUST_BRIDGE_CODEGEN_CONTENT_HASH: i32 = 192145144` |
| Dart | `flutter_legado/lib/src/bridge/frb_generated.dart:68` | `int get rustContentHash => 192145144;` |

结果：**一致（192145144）**。

补充：`flutter_legado/lib/src/bridge/ffi/ffi.dart` 也是 FRB 自动生成文件（文件头 1-2 行 `@generated by flutter_rust_bridge@ 2.11.1`），顶层 `Future`/`Stream` wrapper 数 = 342；与 `ffi.rs` 342 个唯一导出按归一名一一对应（无 Rust-only / Dart-only、无归一碰撞），与测试第 7 项一致。

### 3.2 `.so` 构建时间 vs Rust 源码时间

Android `jniLibs` 实测（`find flutter_legado/android/app/src/main/jniLibs -type f`）：

| ABI | `.so` mtime | size | `.so.meta` 内容要点 |
|---|---|---|---|
| arm64-v8a | 2026-12-25 02:46 | 55,127,360 | `contentHash=192145144, mode=release, quickjs=true, builtAt=2026-12-25T03:03:51, rustFingerprint=2c28da5e…994` |
| x86_64 | 2026-12-25 02:48 | 55,656,760 | 同上（`quickjs=true`, builtAt 03:03:51） |
| armeabi-v7a | 2026-12-25 03:03 | 36,424,136 | `contentHash=192145144, mode=release, quickjs=false, builtAt=2026-12-25T03:03:51, rustFingerprint=2c28da5e…994` |

Rust 源码最近改动时间（`find rust -name '*.rs' -not -path '*/target/*'` 按 mtime 倒序）：

- 2026-12-25 02:40 `rust/legado-ffi/src/api/auto_task_api.rs`、`rust/legado-core/src/auto_task.rs`
- 2026-12-25 02:36 `rust/legado-ffi/src/api/source_check_api.rs`
- 2026-12-24 20:58 `rust/legado-js/src/host_api/quickjs_impl.rs` 等
- 最新相关提交：`e03b3799c5 2026-12-25 02:47:27 +0800 feat(rust): 实现自动任务四类内置执行器（R53-A）`；HEAD `bb5713dc34 2026-12-25 18:04:30` 仅 docs 提交。
- `find rust -name '*.rs' -newer .../arm64-v8a/liblegado_ffi.so`：**无输出**（没有 Rust 源码晚于 `.so` 构建）；`Cargo.toml`/`Cargo.lock` 最新 2026-12-24 20:58，也早于 `.so`。

说明：`armeabi-v7a` 的 `quickjs=false` 是已登记裁决，不是异常：`rust/scripts/build-android.ps1:23-25` 注释「32 位 armv7 的 quickjs feature 组合含 rar，rar 在此目标无法编译（u64: ToUsize）；按裁决显式不带 quickjs」，且 `build-android.ps1:218-220` 预跳过 armv7 quickjs、与 `flutter-release.yml` 一致。

### 3.3 Rust 源码树指纹（`-Check` 只读实测）

脚本逻辑（`rust/scripts/rust-fingerprint.ps1`）：取 `rust/` 下所有常规文件（排除任意深度 `target/`），计算 `<相对路径>\t<SHA256>` 按整行字节序排序后拼接再 SHA256，输出 64 位小写 hex；`-Check` 逐 ABI 读取 `jniLibs/<abi>/liblegado_ffi.so.meta` 的 `rustFingerprint` 比对——只读，不写盘。本次实际执行命令与输出：

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"
[Fingerprint] arm64-v8a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] armeabi-v7a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] x86_64 一致（指纹 2c28da5e37d27f35…）
DECISION=REUSE fingerprint=2c28da5e37d27f3523217e6f5978b95c424614bf4988e94a4bf6489e57870994
```

**同步状态结论**：FRB content hash 双端一致、Dart wrapper 与 Rust 导出双向闭合、三 ABI `.so` 的 `contentHash` 与 `rustFingerprint` 均与当前 Rust 源码树一致，`DECISION=REUSE`——**当前无陈旧 `.so`，无需重建**。

注意（工具口径）：`rust-fingerprint.ps1` 默认 `-Targets` 为 `"aarch64,x86_64"`（第 32 行），不传 `-Targets` 时默认不校验 `armv7`；`verify-ffi-android.ps1` 默认 `Targets="aarch64,armv7,x86_64"`（第 17 行）会覆盖，但独立手工执行 `-Check` 时易漏 armv7（本次显式传三 ABI 已验证一致）。

---

## 4. Mock 语义分叉风险清单（抽查 12 个高频方法）

抽查方法覆盖搜索/目录/正文/书架/备份/RSS/缓存。对照文件：`flutter_legado/lib/src/services/mock_book_api_*.part.dart` ↔ `flutter_legado/lib/src/services/rust_api_*.part.dart` / `rust/legado-ffi/src/api/*.rs`。

| # | 方法 | Mock 行为（证据） | RustApi/Rust 真实语义（证据） | 分叉类型/风险 | 是否已登记偏差 |
|---|---|---|---|---|---|
| 1 | `importBooks(jsonArray)` | 仅 `jsonDecode` 返回 `list.length`，**不向 `_books` 添加任何书**（`mock_book_api_sources.part.dart:202-205`） | `bridge.bookshelfImport`（`rust_api_sources.part.dart:142-143`）→ `bookshelf::import_books` → `RoomImporter::import_books` 真正入库并返回导入数（`bookshelf.rs:588-593`） | **高**：UI/测试看到「导入 N 本成功」但书架/DB 无变化；通过 Mock 的导入后断言在实机会翻车（或 Mock 侧假通过） | 未登记 |
| 2 | `getBooks()` | 返回内存 `List.from(_books)` 原顺序（`mock_book_api_sources.part.dart:11-15`） | `bridge.bookshelfList`（`rust_api_sources.part.dart:12-18`）→ `bookshelf::list_books` → `repo.find_all_in_shelf()`：DB 过滤 only-in-shelf 并按其排序口径返回（`bookshelf.rs:16-22`） | 中：排序/过滤（notShelf 临时书）语义测试在 Mock 下不成立 | 未登记 |
| 3 | `updateBook(book)` | 按 `bookUrl` 整对象替换，找不到静默 no-op（`mock_book_api_sources.part.dart:24-28`） | `bridge.bookshelfUpdate`（`rust_api_sources.part.dart:27-28`）→ `bookshelf::update_book` 整行写但带 `merge_protected_columns`：origin/originName/originBookUrl、本地 TXT `tocUrl`、目录派生列（totalChapterNum/latestChapterTitle/latestChapterTime）以库内为准，`disableReadRecord` 缺键合并等（`bookshelf.rs:28-110`、`bookshelf.rs` 的 `merge_protected_columns`/`merge_missing_user_switches`） | **高**：陈旧快照回写保护在 Mock 完全缺失；UI 测试若依赖「旧快照不会打回 origin/toc/目录计数」的行为会在实机翻车 | 未登记（仅 `updateReadConfigField` 有登记） |
| 4 | `deleteBooks(bookUrls, {deleteOriginal})` | 仅从 `_books` 移除；不碰磁盘文件；返回 deleted/missing（`mock_book_api_sources.part.dart:87-103`） | `bridge.bookshelfDeleteBooks`（`rust_api_sources.part.dart:54-73`）→ `bookshelf::delete_books` 事务删记录 + 本地/WebDAV 原文件安全校验后删除，失败写入 `warnings`（`bookshelf.rs:367+`） | 中：`deleteOriginal` 文件删除与 warnings 路径 Mock 不可验证（代码注释已说明 Mock 不接触磁盘） | 代码注释登记，非契约登记 |
| 5 | `searchBooks(keyword, {sourceUrls})` | 完全忽略 `sourceUrls`；固定返回 5 条基于 3 个写死源名的假结果；永不抛错（`mock_book_api_search_rss.part.dart:11-36`） | `bridge.searchBooks(keyword, sourceUrlsJson)`（`rust_api_search_rss.part.dart:14-35`）→ Rust 真网络搜索；`sourceUrls` 过滤启用源/指定源；失败/空结果/超时/错误路径真实存在 | **高**：换源/分组/指定源过滤、无源、网络失败等 UI 状态在 Mock 下无法触发；测试「搜索成功」易假通过 | 未登记（搜索结果构造说明仅注释） |
| 6 | `searchMultiStream(query, {sourceUrls, page})` | 固定 3 批，每批 2 条；`has_more` 恒 `true`（`mock_book_api_search_rss.part.dart:68-114`，注释自述「Mock 批次恒有下一页」） | `bridge.searchMultiStream(query, sourceUrlsJson, page)` → `ffi::search_multi_stream(query, source_urls_json, page, sink)`（`ffi.rs`）逐源批次；`has_more` 为累积值：全部批次为空时为 false（契约 §2.4 L654） | 中：触底加载/末批判底逻辑在 Mock 下永不停止或误判，UI 分页测试可能假通过/死循环 | 代码注释登记（「与 Rust has_more 累积值对齐」表述仅对非空批次成立） |
| 7 | `getChapters(bookUrl)` / `getChaptersWithMeta(bookUrl)` | 直接读 `_chaptersCache[bookUrl] ?? []`；`usedCustomRule = chapters 非空 && tocUrl 非空`；未知书返回空列表不报错（`mock_book_api_reader_data.part.dart:173-196`） | `bridge.readerGetChapters` → `reader::get_chapters`（`reader.rs:319+`）：DB 有章节直接返回；本地书 DB 无章节则按 charset/tocUrl 懒解析并入库（含 `BEGIN IMMEDIATE` 并发复查、长度分章、`used_custom_rule` 来自真实解析结果）；解析失败抛错 | **高**：实机本地书目录自动懒解析、规则回退 `used_custom_rule=false`、失败报错路径，Mock 全无；UI 若依赖目录加载状态易误判 | 部分注释登记（`getChaptersWithMeta` 注释说明近似） |
| 8 | `getChapterContent(bookUrl, chapterIndex)` / `getChapterContentRaw` / `getChapterContentFull` | 均读 `_contentCache[bookUrl]?[chapterIndex]`，缺失时返回占位串 `'（暂无内容）'` / `'（Mock 模式：章节内容）'`；raw 与净化返回同一份（`mock_book_api_reader_data.part.dart:198-224`）；不抛错 | `get_chapter_content`/`_raw` → `reader.rs:579-639`：章节不存在返回 `LegadoError`（`reader.rs:603`）；本地书按 charset 解析并做净化（raw 关闭替换规则）；**在线书返回的其实是 `need_fetch:true` 的 JSON 字符串**（`reader.rs:631-637`），需上层 `getChapterContentFull`/fetch 流程再取正文；`getChapterContentFull`（`reader.rs:1329+`）自动抓取/净化并可抛错 | **高**：① 缺失章节的错误语义（Mock 占位串 vs Rust 抛错）；② raw vs 净化差异；③ 在线书返回结构（JSON vs 纯串）——UI 测试用 Mock 占位正文不会暴露真实链路分支 | 仅 raw 注释「Mock 层不区分净化/raw」 |
| 9 | `saveChapterContent({bookUrl, chapterIndex, title, content})` | 写入 `_contentCache`，恒返回 `true`；不校验书/章是否存在、不写缓存表（`mock_book_api_reader_data.part.dart:229-240`） | `bridge.saveChapterContent(..., chapterUrl:'')` → `save_chapter_content` 写 `cached_chapters`（DB 需书/章存在，异常抛错）；`chapter_url` 为空由 Rust 从章节表回填（`rust_api_reader_data.part.dart:298-309`、`ffi.rs:2709`） | 中：失败语义与 `getCachedChapter` 读回链不一致（Mock `getCachedChapter` 恒返回占位串，见 #11），保存后读回验证在 Mock 失效 | 未登记 |
| 10 | `backup(dirPath, {password})` / `restore(backupPath, {password})` / `backupInspect(backupPath)` / `backupList(dir)` | `backup` 不建目录/不写文件，直接返回假路径 `$dirPath/legado_backup_mock.json`；`restore` 不读文件、不校验存在性，直接返回可注入的 `mockRestoreSummary`；`backupInspect` 恒返回 `mockBackupInspect`；`backupList` 恒 `[]`（`mock_book_api_reader_data.part.dart:723-740`） | `backup` 实际建目录、时间戳命名、传 `effectivePassword`（未传取 `localPassword`）调 `backupCreate`（`rust_api_reader_data.part.dart:579-605`）；`restore` 先 `File.exists` 检查否则抛 `RustApiException`，再调 `backupRestore` 解析 `RestoreSummary`（`:607-625`）；`backupInspect` 文件不存在抛错、解析失败抛 `FormatException`（`:627-651`）；`backupList` 调 `backupList` JSON 解析（`:653-657`） | **高**：备份成功/失败、备份文件缺失、加密密码提示（`skippedServerConfigs`）等关键 UI 分支在 Mock 恒「假成功」，测试通过但实机报错/行为不同 | 未登记（仅 mock 字段注释称可注入） |
| 11 | `getCachedChapter(bookUrl, chapterIndex)` | 恒返回 `'（mock 缓存正文：$bookUrl 第 $chapterIndex 章）'`，不区分缓存是否存在（`mock_book_api_discovery_cache.part.dart:328-329`）；`listCachedChapterUrls/listCachedChapters/listDownloadingChapters/listFailedChapters` 恒空（`:333-340`、`:358-365`） | `bridge.cacheGetChapter` → `ffi::cache_get_chapter`（`ffi.rs:2426`）查 `cached_chapters` 表（未命中/出错语义由 Rust 决定）；列表查询读真实缓存/任务表（§2.43.5-8） | 中：离线缓存 UI 五态（已缓存/下载中/失败）在 Mock 恒为初始/占位态；`isCached` 判定测试与 `saveChapterContent` 读回链完全失真 | 代码注释登记（「mock 返回空集…」） |
| 12 | `rssSourceSetEnabled(sourceUrl, enabled)` | 源不存在返回 `false`，存在则改内存 `enabled` 并返回 `true`（`mock_book_api_search_rss.part.dart:335-341`） | `bridge.rssSourceSetEnabled` → `rss_source_set_enabled` → `RssSourceRepository::set_enabled`，单条 UPDATE `rssSources.enabled`，未命中返回 false（`rust_api_search_rss.part.dart:284-285`） | **一致**（低风险）：语义对齐；同组 `getRssArticles` Mock 固定生成 5 篇假文（`:359-373`）而 Rust 走 `rss_fetch_articles` 网络/缓存（`rust_api_search_rss.part.dart:320-327`），属中风险未登记分叉 | 已注释对齐 |

小结（供排期参考）：

- **高风险（Mock 假成功/空实现导致「测试通过、实机翻车」）**：#1 `importBooks`、#3 `updateBook`、#5 `searchBooks`、#7 `getChapters/WithMeta`、#8 `getChapterContent*`、#10 `backup/restore/backupInspect`。
- **中风险**：#2 `getBooks`、#4 `deleteBooks`（文件删除）、#6 `searchMultiStream`、#9 `saveChapterContent`、#11 `getCachedChapter` 及缓存态列表、`getRssArticles`。
- **低/已登记**：#12 `rssSourceSetEnabled`；`setBookCharset`（`mock_book_api_sources.part.dart:117-128`，契约 L531 已登记）、`setBookTocRule`（`:137-161`，契约 L547 已登记）、`updateReadConfigField`（`:32-76`，契约 L1413 已登记）。

---

## 5. 后续重构修改建议与原因（按优先级）

> 说明：以下「契约冻结流程」指 `docs/API_CONTRACT.md` §1.2 的契约修改评审/冻结流程；「用户裁决」指需暂停并向用户提供证据与选项的事项。

### P0-1 对齐 20 处 §2.x 签名漂移，并为全部 §2.x 增加签名门禁

- ① **建议修法**：
  1. 以 `book_api.dart` 实际声明为准，修正 §1.3 表中 20 处签名列（统一写成 BookApi 签名口径：位置/命名、默认值、Dart 解析后返回类型）；对 #12/#13（`cacheDownloadProgress/Cancel`）将契约改为 `int taskId`（与 `ffi.rs:2748/2754` 及 BookApi 一致）；对 #10 `saveChapterContent` 二选一：将契约签名改为 4 参（删 `chapterUrl`）或把可选 `chapterUrl` 透出到 BookApi/RustApi/MockBookApi（属 API 能力加法）。
  2. 在 `api_contract_test.dart` 增设「§2.x 签名列 ↔ `book_api.dart` 声明」的统一参数结构比对（含位置必选/命名/默认值/返回类型），或用现有双解析器机制扩成全量冻结（从文档/代码任一侧漂移即红）。
- ② **原因（不修的后果）**：当前 CI 只冻结 §2.52/§2.53，20 处漂移全绿；调用方若照契约签名（如 `cacheDownloadProgress(String)`、`saveChapterContent(chapterUrl: ...)`）编写代码会编译失败或逻辑不符，且契约作为双轨冻结基线已失真，后续新增方法继续累积漂移。
- ③ **是否需契约冻结流程或用户裁决**：需要**契约评审/冻结流程**（修改被冻结的 §2.x 签名文本）；若选择 #10 的「透出 `chapterUrl` 到 BookApi」方案或更改任何 `BookApi`/FFI 签名，则属**公共 API 变更，需用户裁决**；仅做文档对齐（不改实现）无需用户裁决。

### P0-2 收敛 Mock 高风险分叉（按方法分级修复或显式阻断）

- ① **建议修法**：
  - #1 `importBooks`：Mock 解析 JSON 数组后逐条 `addBook` 入库内存书架（或明确抛 `UnimplementedError`），不要再返回长度却无副作用；
  - #10 `backup/restore/backupInspect/backupList`：Mock 写入内存伪文件表并记录路径，`restore/backupInspect` 对不存在路径抛与 RustApi 一致的异常，`backupList` 返回已登记 Mock 备份；不要恒返回注入摘要否则测试无法区分成功/失败；
  - #8 `getChapterContent*` / #11 `getCachedChapter`：缺失章节/空缓存时与 Rust 同口径抛错或返回空，而不是占位中文串；`getChapterContentRaw` 与 `getChapterContent` 至少在替换规则开关上可区分（可用内存规则占位）；
  - #7 `getChapters`：对本地书/有 `tocUrl` 的书，Mock 没有解析器时对「未命中缓存」返回明确空态并禁止 UI 测试把它当「解析成功」，或内置最小分章逻辑；`getChaptersWithMeta` 不应用「章节非空 && tocUrl 非空」的假推断冒充实测 `used_custom_rule`；
  - #3 `updateBook`：至少模拟 `merge_protected_columns` 的 origin / 本地 TXT `tocUrl` / 目录派生列保护与 `disableReadRecord` 缺键合并；
  - #5 `searchBooks`：至少按 `sourceUrls` 过滤假结果并在空源时返回空/抛错，`searchMultiStream` 避免 `has_more` 恒 true 应提供末批 `false` 夹具。
  - 或在 `MockBookApi` 顶部/测试约定中集中声明「Mock 仅供 UI 渲染，禁止作为 FFI 语义/失败路径断言依据」，并为每个已确认偏差建立登记表 + 对应 Mock 测试标记（`@Tags(['mock-deviation'])`）。
- ② **原因（不修的后果）**：UI 测试在 Mock 下对导入、备份、目录/正文加载、缓存态、错误提示的断言与实机行为不一致，形成「CI/本地绿、实机翻车」的系统性盲区；尤其备份/恢复与导入是用户可见写操作，假成功会掩盖真实缺陷。
- ③ **是否需契约冻结流程或用户裁决**：**不需要契约冻结**（不改 §2.x 方法面/签名）；若 Mock 修复需要新增 `BookApi` 方法或改变 UI 交付语义，则需评审；Mock 改动本身属测试支撑层，可与其他线并行推进。

### P1-1 补齐非 Result 豁免登记表（§1.6/§1.6.1）并修正「6 个」口径

- ① **建议修法**：
  - 在 §1.6 表补登 `apply_replace_rules_to_source`（返回 `String`，理由「书源导入不阻断，内部规则/DB 错误回退原文」）以及 `search_cancel` / `search_pause` / `search_resume`（void；或说明它们按 BookApi §2.4 的 `Future<void>` 映射豁免口径）；在 §1.6.1 表补登 `set_cache_dir`（进程注入，`ffi.rs:148`，`rust_api.dart:270` 调用），并把「以下 6 个」改为「7 个」；
  - 或在 `api_contract_test.dart` 增加断言：`ffi.rs` 中非 `Result<_, BridgeError>` 导出集合 == §1.6 表集合 ∪ §1.6.1 表集合（防止再漏）。
- ② **原因（不修的后果）**：契约总则「其余新增 FFI 仍遵循 Result 铁律」被 5 个未登记例外持续破坏；后续代理按表审查会误认为这些导出不存在或合规，错误处理约定失真。
- ③ **是否需契约冻结流程或用户裁决**：需要**契约文档评审更新**（§1.6 属总则冻结面）；不改实现语义，无需用户裁决。

### P1-2 处理 `saveChapterContent` 的 `chapterUrl` 能力缺口与 §2.41 无签名行

- ① **建议修法**：
  - 与 P0-1 #10 一并裁决：若产品需要调用方传 `chapterUrl`，则在 `BookApi.saveChapterContent`、`RustApi`、`MockBookApi` 增加可选 `chapterUrl = ''` 并透传 FFI（加法式）；若不需要，则收缩契约签名为 4 参并在说明列写明内部恒传空串由 Rust 回填；
  - §2.41 的 5 行（`backupList`/`cacheGetChapter`/`bookGroupSetShow`/`httpTtsSetEnabled`/`dictLookup`）补齐与 §2.x 同构的「方法/入参/返回/说明」签名列，或在表头注明「历史补登记，签名以对应 §2.x/§1.7 行及 BookApi 为准」并加测试锚点。
- ② **原因（不修的后果）**：调用方无法从契约确定这些方法是否可传 `chapterUrl`；§2.41 5 行缺签名违反「签名冻结」目的，签名漂移无法被自动测试发现。
- ③ **是否需契约冻结流程或用户裁决**：补 §2.41 签名属**契约评审**；是否透出 `chapterUrl` 属 API 加法，需**用户裁决**（或选择文档收缩方案则仅评审）。

### P1-3 统一 Mock 偏差登记与防误用机制

- ① **建议修法**：在 `docs/API_CONTRACT.md`（或 Mock 文件头）集中维护「Mock 已知语义偏差表」（方法/偏差/风险/是否允许 UI 测试依赖），要求所有 UI 测试对涉及真实 IO、DB 写、错误路径的断言走 `RustApi` 集成/设备档；Mock 方法注释统一引用该表条目；可对高风险方法在 Mock 中直接 `throw UnsupportedError`（如备份/恢复）而非静默假成功。
- ② **原因（不修的后果）**：当前偏差登记散落在代码注释（契约仅 4 处：L531/L547/L1413 等），新测试作者难以识别哪些 Mock 行为不可信，重复出现「Mock 通过、实机失败」。
- ③ **是否需契约冻结流程或用户裁决**：**不需要**（测试/文档补充，不改公共 API）；若约定禁止某些 Mock 用法影响 UI 轨开发流程，建议在开发规范文档登记。

### P2-1 将 `rust-fingerprint.ps1 -Check` 设为常规门禁并显式覆盖三 ABI

- ① **建议修法**：在 CI/本地验证清单（如 `AGENTS.md` 验证命令或 `verify-ffi-android.ps1` 文档）固化 `pwsh -File rust/scripts/rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"`；可把脚本默认 `-Targets` 从 `"aarch64,x86_64"` 扩为三 ABI（与 `build-android.ps1`/`verify-ffi-android.ps1` 默认一致）。
- ② **原因（不修的后果）**：当前实测 `.so` 同步无问题，但默认参数漏 `armv7`，手工检查容易忽略 32 位 ABI 的陈旧 `.so`；且 FRB content hash 不覆盖 Rust 内部逻辑变更（脚本注释已说明），必须依赖源码指纹门禁防「打包旧 `.so`」。
- ③ **是否需契约冻结流程或用户裁决**：**不需要**（工具/CI 配置；不涉及 API 或参考版行为）。另需继续保留 `armeabi-v7a` 无 quickjs 的已知裁决记录（若未来要求 32 位支持 JS 书源，再单独提用户裁决）。

### P2-2 清理文档细节：签名注解与默认值口径统一

- ① **建议修法**：统一 §2.x 签名列规范（只写 BookApi 签名，说明放入「说明」列；如 `searchCoverRules`/`getCoverRule`/`restore` 等返回列里的中文括注移入说明列）；补齐 `exploreParseUrl` 的 `= ''`、`getBookCharacters` 的 `= 50` 默认值文档；同步 §2.4 中「`getChapters` 返回 Dart 侧提取 chapters」与 §2.43 返回形状说明。
- ② **原因（不修的后果）**：签名列混入自然语言或漏默认值使自动解析/比对困难，继续掩盖 P0-1 类漂移；人工阅读也易误判实际签名。
- ③ **是否需契约冻结流程或用户裁决**：需要**契约评审**（纯文档规范化，不改实现，无需用户裁决）。

---

## 附：本次审查证据索引

- 契约：`docs/API_CONTRACT.md` §1.6 L209-225、§1.6.1 L227-254、§1.7 L256-460、§2 L466-468、§2.41 L1527-1541、签名差异行见 §1.3 表。
- Rust FFI：`rust/legado-ffi/src/ffi.rs:3`、`:83`（`pub mod ffi`）、`:104-177`（初始化/注入）、`:781/822/827`（search_cancel/pause/resume）、`:1886/1899`（js_eval 双 cfg）、`:2179`（apply_replace_rules_to_source）、`:2426/1311/1317/1507/1702/1762/2435/2505/2709/2748/2754/3012/3729/3762`；`rust/legado-ffi/src/api/mod.rs:1-3`；API 实现：`bookshelf.rs:16/28+/88/367/588`、`reader.rs:319/579/588/593/603/631-637/1329`。
- Dart 三端：`flutter_legado/lib/src/services/book_api.dart`（353 方法，如 `:600/:603/:784/:1164/:1170/:1178/:1185/:1189/:1231/:1360/:1415/:1595/:1884`）、`rust_api.dart:59/270` + 8 个 part、`mock_book_api.dart` + 8 个 part（引用行见 §4 表）。
- 契约测试：`flutter_legado/test/unit/api_contract_test.dart:149-599`（7 组断言）、`:606-609`（允许名单空）、`:708-723`（`_declOpenParen` 修复）、`:730-744`（正则计数）、`:903-906`（Rust pub fn 提取）、`:1025-1034`（Dart wrapper 提取）。
- 生成物：`rust/legado-ffi/src/frb_generated.rs:40` 与 `flutter_legado/lib/src/bridge/frb_generated.dart:68`（hash=192145144）；`flutter_legado/lib/src/bridge/ffi/ffi.dart`（342 wrapper，FRB 自动生成头）。
- `.so`/指纹：`flutter_legado/android/app/src/main/jniLibs/{arm64-v8a,armeabi-v7a,x86_64}/liblegado_ffi.so` 与 `.so.meta`；`rust/scripts/rust-fingerprint.ps1:22-58,79-120`；`rust/scripts/build-android.ps1:19-25,218-220`；`rust/scripts/verify-ffi-android.ps1:17`。

---

线3 FFI 契约审查子代理 ｜ 2026-12-26
