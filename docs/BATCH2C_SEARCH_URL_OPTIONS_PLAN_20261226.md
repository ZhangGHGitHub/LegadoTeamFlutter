# 批2C 方案：搜索路径接通书源 URL 高级请求设置（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy）

> 日期：2026-12-26 ｜ 性质：只读调研 + 实施方案（未改任何源码）
> 范围：`rust/legado-ffi/src/api/search.rs` 的 `search_single_source` 及其全部搜索入口；复用 `rust/legado-fetcher/src/web_book.rs` 批2a 已落地的选项消费组件。
> 证据口径：所有结论均实际打开源码核对，附 `文件:行号`；标注「未确认」处为本次未实测/未深查的推断。
> 背景文档：`docs/WEBVIEW_CHANNEL_CHECK_20261226.md`（批2a 核查）、`docs/API_CONTRACT.md` §2.3 注（:633 proxy 登记）。

---

## 结论摘要

1. **现状**：所有搜索模式（单源/多源/批量流式/精确/换源）共用 `search_single_source`（`rust/legado-ffi/src/api/search.rs:1180`），它在合并请求头后**直接调 `analyze_request::send_raw` 发请求**（`search.rs:1314`），六选项全部未消费；唯一已接线的是 `strip_proxy_header` 伪头剔除（`search.rs:1297`，批2a P1-1a）。单源预算 30s（`search.rs:132`）、跨源并发缺省 16/上限 32（`search.rs:113-129`）、会话级取消 + abort（`search.rs:769-914`）。
2. **原版语义**：上游搜索与详情/目录/正文走**同一个** `AnalyzeUrl.getStrResponseAwait()`（`legado-upstream app/src/main/java/io/legado/app/model/webBook/WebBook.kt:68-79`），六选项对搜索天然生效；搜索外层 `withTimeout(30000)`（`SearchModel.kt:108-113`）会先于 BackstageWebView 的 60s 等待（`BackstageWebView.kt:74`）取消协程——**搜索场景 WebView 的有效等待预算是 30s 预算的剩余部分**。
3. **推荐方案（路线1）**：把批2a 在 `web_book.rs` 的四个组件函数提为 `pub`（`take_proxy_option` / `webview_fetch` / `send_http_raw_with_client` / `apply_body_js_option`），给 `webview_fetch` 增加等待超时参数与「取消守卫」（Drop guard），在 `serialize_webview_headers` 补一行内部标记头剔除；`search_single_source` 按 `fetch_page` 的分支次序接线（data URI → webView → 普通 HTTP + bodyJs），WebView 等待用新常量 `SEARCH_WEBVIEW_WAIT_TIMEOUT = 25s`。**零 FFI 签名变更、零 Dart/Android 改动、零数据结构变更**；契约只改 §2.3 注记与方法数不变。
4. **主要风险**：桌面无 WebView 平台上带 `webView=true` 的搜索源将从「静默普通 HTTP」变为「逐源明确报错」（符合 2026-12-26 用户裁决，属用户可见变化，须入 CHANGELOG）；Dart 侧 WebView 并发池 5（`webview_bridge_listener.dart:43`）与 25s 预算的匹配度需实机验证；取消搜索时须靠 Drop 守卫立即释放通道内请求与阻塞线程（方案已含）。
5. **工作量**：约 **2.5~3 人日**（大头在测试夹具与实机对拍；接线代码因复用而很小）。
6. **方案文档路径**：本文档即交付物；未提交 git、未运行构建/测试（只读约束）。

---

## 一、现状：`search_single_source` 完整调用链（问题 1）

### 1.1 入口与驱动结构（已确认）

所有搜索模式最终汇入同一个单源执行器：

| 入口 | 位置 | 驱动方式 |
|---|---|---|
| `search_books`（一次性） | `search.rs:245-317` | `drive_source_batches`（:274-296） |
| `multi_source_search`（多源 JSON） | `search.rs:390-470` | `drive_source_batches`（:421-443） |
| `run_multi_stream`（批量流式，UI 主路径） | `search.rs:615-729` | `drive_source_batches`（:660-726） |
| `precise_search`（精确搜索） | `search.rs:333-382` | **串行 for 循环直调**（:350-351），无外层超时 |
| `WebSourceSearcher::search`（trait 实现） | `search.rs:204-237` | 直调（:214）；仅测试构造（`search.rs:4121`） |
| 换源 `search_for_switch` | `source_switch.rs:1373-1380` | 直调（:1380），外层 `SWITCH_SOURCE_TIMEOUT=60s`（`search.rs:1165`；施加于 `source_switch.rs:324-325, 540, 1528`） |

`drive_source_batches`（`search.rs:769-914`）的并发/超时/取消语义：

- **并发**：待派发队列 + `FuturesUnordered`，在飞任务 ≤ `concurrency`（`search.rs:792-860`）；并发值 = `search_concurrency()`（`search.rs:127-129`，读 `config:threadCount`，缺省 16、夹逼 1..=32）。
- **单源超时**：每任务 `tokio::time::timeout(per_source_timeout, …)`（`search.rs:838-842`），搜索入口传 `SEARCH_SOURCE_TIMEOUT = 30s`（`search.rs:132`、:277/:424/:663）。
- **取消**：`cancel_search()` 置会话 `AtomicBool`（`search.rs:473-477`）；收集循环 `select!` 50ms 轮询取消（`search.rs:760-767, 868-874`），取消后 `break` 并 **abort 全部在飞任务 + drain**（`search.rs:907-913`）；在飞结果不再交付 `on_source`（:876-878）。
- **暂停**：派发前门控（`search.rs:808-819`），已派发任务继续完成。
- **错误分类**：批次组装单点 `classify_source_outcome`（`search.rs:679, 1824-1856`）：`Timeout → timeout`、`JsEngine → js_error`、`Internal/Parser/… → parser_error`、`Network` 按文案细分（超时/取消/崩溃/http_error）。

### 1.2 `search_single_source` 逐步链路（`search.rs:1180-1401`，已确认）

1. **限流**：`source_rate_limit::acquire_source_rate_limit(source)`（`search.rs:1188`，书源 `concurrentRate` 固定窗口节流）。
2. **JS 书源分派**：`source.is_js_source()` → `search_js_source`（`search.rs:1194-1209, 2260`），随后 precision 三字段过滤。**JS 源不经本方案的 HTTP 接线，天然不受影响。**
3. **取 searchUrl 模板**：空则 `Parser` 错误（`search.rs:1220-1227`）。
4. **构建 AnalyzeUrl**：`spawn_blocking` 内 `crate::js_executor::build_search_url_with_setup(template, key, page, book_source_url, js_lib, setup)`（`search.rs:1243-1255`；实现 `legado-fetcher/src/js_adapter.rs:184-247`，经 `legado-ffi/src/js_executor.rs:27-30` re-export）。模板含 `{{}}`/`<js>`/`@js:` 走 JS 求值（失败且为 `@js`/`<js>` 主模板 → `legado-js-error://` 占位 URL，js_adapter.rs:206-231），否则字面替换 + `AnalyzeUrl::new`。**`AnalyzeUrl::new`/`parse_with_js` 都会解析 URL 尾部 `,{json}` 选项**（`legado-parser/src/analyze_url.rs:700` `extract_config`、:1127-1162 `apply_option` 写入 `use_web_view/web_js/web_view_delay_time/body_js/dns_ip/proxy` 字段，:1195-1209 应用覆盖语义）——即六选项**已经存在于** `analyze_url` 对象里，只是搜索路径不消费。
5. **JS 错误 URL 检查**：`rule_url()` 前缀判定 + 解码还原（`search.rs:1268-1278`）。
6. **合并请求头**：`parse_header_option(source.header)`（书源全局头，`search.rs:2233`）+ `analyze_url.headers()`（`search.rs:1281-1282`）。
7. **UA 兜底**：`ensure_default_user_agent`（`search.rs:1286, 2247`；对齐 `BaseSource.kt` + 默认 Chrome UA）。
8. **CookieJar 标记头**：`legado_fetcher::web_book::apply_cookie_jar_marker`（`search.rs:1290`；`web_book.rs:888-890`，`enabledCookieJar==Some(true)` 才补 `CookieJar: 1`，只补不覆盖；发送侧由 legado-net 剥离，`legado-net/src/client.rs:74, 1798`）。
9. **proxy 伪头剔除**：`legado_fetcher::web_book::strip_proxy_header`（`search.rs:1297`；`web_book.rs:924-926`）。**注释明言六选项消费接线未实现、待后续批**（`search.rs:1295-1296`；契约登记 `docs/API_CONTRACT.md:633`；影响面校正见 `docs/WEBVIEW_CHANNEL_CHECK_20261226.md` §六.2 :233）。
10. **发送请求**：`legado_fetcher::analyze_request::send_raw(client, &analyze_url, headers_opt)`（`search.rs:1314`；`analyze_request.rs:173-209`）：
    - data: URI 本地解码短路（`analyze_request.rs:179-186`；`type` 非空时 hex 编码 :123-127）；
    - method 按 `analyze_url.method()` 派发 POST/GET（:187-190，非 POST 一律按 GET 发）；
    - `$timeout` → 派生总超时 `max(60s, 2×timeout)`（:191，`derived_request_timeout` :151-153）；
    - `followRedirects=false` → `no_redirect_variant()` 第二客户端池；`retry>0` → 非 2xx/3xx 即时重发（`send_with_options` :258-282；回归测试 `search.rs:2382-2455`）。
    - **Cookie**：读侧 DB cookie 注入由 legado-net 无条件完成（`search.rs:1288-1289` 注释）；**不合并 JS cookie store**（对比 `fetch_page` 的 `merge_js_cookies`，`web_book.rs:1379`——既有差异，见风险 R9）。
    - **不消费** proxy（不派生代理客户端）、dnsIp、webView、bodyJs、webJs、webViewDelayTime。
11. **状态码留痕**：不校验 HTTP 状态码（S0-E 语义，非 2xx 响应体仍进解析，`search.rs:1310-1311`）；4xx/5xx 与未跟随 3xx 分别 eprintln（`search.rs:1322-1335`）。
12. **解码**：`web_book::decode_web_response(&raw.body, &raw.headers, analyze_url.charset())` 四级解码（`search.rs:1336-1340`；`web_book.rs:45-60`）。
13. **final_url / resp_code**：`(raw.url, raw.status)`（`search.rs:1341`）。
14. **loginCheckJs**：`RealBookSourceFetcher::execute_login_check(source, &body, &final_url, resp_code, login_setup)`（`search.rs:1356-1362`；`web_book.rs:1737-1800+`，StrResponse 语义：可修改响应；失败走 code 500 二次 eval）。
15. **解析**：`spawn_blocking` 内 `parse_search_response_ex(&body, &final_url, source, precision, key)`（`search.rs:1382-1392, 1430+`）：bookUrlPattern 详情页直连（:1439-1474）→ bookList 规则提取（:1496-1524，`book_list_elements_or_default`）→ 空列表详情回退（:1526+）→ precision 过滤。

**对照（已确认）**：服务端/旧链搜索 `webbook_search`（`web_book.rs:5121-5150`）→ `RealBookSourceFetcher::search`（`web_book.rs:2095+`）→ `fetch_page`（:2147-2150），**批2a 已消费六选项**；FFI 搜索路径是唯一缺口。

---

## 二、可复用组件盘点与 webView 在搜索场景的行为（问题 2）

### 2.1 批2a 组件函数（均在 `rust/legado-fetcher/src/web_book.rs`，当前均为私有）

| 函数 | 位置/签名 | 依赖与前置条件 | 搜索路径可复用性 |
|---|---|---|---|
| `take_proxy_option` | :937-956，`fn(&AnalyzeUrl, &mut HashMap<String,String>) -> Option<String>` | 须在「书源头 + urlOption 头」合并后调用；URL 选项 `proxy` 优先、书源 header `proxy` 键次之；返回值已 trim、空串视为未配置；调用后仍须 `strip_proxy_header` 兜底 | **直接可用**；提 `pub` 即可 |
| `strip_proxy_header` | :924-926，`pub fn(&mut HashMap)` | 无 | 已在搜索使用（`search.rs:1297`） |
| `serialize_webview_headers` | :965-971，`fn(&HashMap) -> String` | 入参应为「已剔除 proxy、未并入 JS cookie」的头快照；缺 UA 补进程默认 UA | 私有、经 `webview_fetch` 间接使用；**需补一行剔除 `CookieJar` 标记头**（见 R10） |
| `webview_fetch` | :995-1084，`async fn(&AnalyzeUrl, &HashMap webview_headers, Option<HashMap> request_headers, &LegadoClient, Option<&str> proxy) -> LegadoResult<WebViewFetchResult>` | 前置：头已合并且伪头已剔除；`webview_headers` 快照不含 JS cookie（cookie 走 `WebViewRequest.cookie` 预填，:1046）。行为：无订阅者 → `Internal` 明确错误（:1003-1007）；POST 先经 `send_http_raw_with_client` 预检并校验 `is_success`（:1009-1018）；`WebViewRequest` 字段 action=webView、js=`web_js()` 或 ""、delay_time=`web_view_delay_time()`、is_rule=false、source_key 留空、cookie=`cookies_for_url(url)`（:1031-1048）；`spawn_blocking` + `request_and_wait_with_meta`，**超时硬编码 `DEFAULT_WEBVIEW_TIMEOUT=60s`**（:1049-1057；`webview_channel.rs:26`）；`[ERROR]`/空结果 → `Internal`（:1064-1073）；`final_url` 空则回退请求 URL（:1074-1078）。返回 `WebViewFetchResult{body, final_url, is_redirect}`（:974-978） | **直接可用但需三处调整**：① 提 `pub`（含 `WebViewFetchResult` 及字段）；② 等待超时参数化（搜索预算 30s < 60s，见 §2.2）；③ 加取消守卫（见 §2.2）。**结果已是解码后 Unicode，调用方不得再 `decode_web_response`**（:992-994 注释；批2a 核查文档 §3.2 注意点 1） |
| `send_http_raw_with_client` | :1094-1121，`async fn(&LegadoClient, &AnalyzeUrl, Option<HashMap>, Option<&str> proxy) -> LegadoResult<LegadoRawResponse>` | dnsIp 合法（`parse_dns_ips` 非空，`request_options.rs:43-47`）→ `request_options::send_raw_with_dns_ip`（:81-194：一次性 reqwest 客户端 + `DnsIpResolver` + 代理可叠加 + retry/followRedirects/$timeout/共享 cookie 罐/HTTP 日志，:105-193）；否则 `with_proxy` 派生（`legado-net/src/client.rs:1190-1200`，共享 cookie 罐）→ `analyze_request::send_raw`。**注意：`send_raw_with_dns_ip` 无 data URI 短路**（data URI + 合法 dnsIp 会把 `data:` 喂给 reqwest）——fetch 路径靠 `fetch_page` 先行 data URI 分支规避（`web_book.rs:1391-1404`），搜索复用须补守卫（见方案 §3.2） | **直接可用**；提 `pub` + 顶部补 data URI 守卫 |
| `apply_body_js_option` | :1127-1145，`fn(String, &AnalyzeUrl) -> LegadoResult<String>` | 仅非 webView 分支、响应解码后调用（上游 `AnalyzeUrl.kt:548-551`：webView=true 或 type 非空时不执行）；quickjs 档经 `analyze_url.eval_body_js`（`analyze_url.rs:1876`），非 quickjs 档原样返回 | **直接可用**；提 `pub` |
| `fetch_page`（整体） | :1350-1496 | 绑定 `RealBookSourceFetcher`（deps.client、登录头门控头来源）；含 `is_success` 校验（:1478-1483，搜索 S0-E 语义**不校验**）、`merge_js_cookies`（:1379）、`check_redirect_log`、hex 分支；返回 `FetchedPage{body, final_url}`（:3783-3786）**不含状态码** | **不整体复用**（语义/上下文不匹配），只复用其组件函数 |

`webview_fetch` 现有 4 个调用点（超时参数化须同步）：`web_book.rs:1447`（fetch_page）、:1561（fetch_simple_cached）、:1645（fetch_toc_page_optional）、:3585（正文分页 webJs 钩子路径）——均传 `DEFAULT_WEBVIEW_TIMEOUT` 语义不变。

### 2.2 webView 在搜索场景的三个关键问题（已确认 + 方案判断）

**（a）超时预算。** 搜索单源预算 30s（`search.rs:132`）由 `drive_source_batches` 在外层 `tokio::time::timeout` 施加（`search.rs:838-842`）；而 `webview_fetch` 现硬编码 60s（`web_book.rs:1053`）。若搜索直接用 60s：外层 30s 必先触发 → 任务 future 被 drop，但 `spawn_blocking` 任务**不可取消**（tokio 语义：阻塞任务跑完为止），阻塞线程将占满至 60s，且通道内请求要等 `wait_result` 超时才自我取消（`webview_channel.rs:331-337`）——并发 32 源时最多 32 个 such 等待，叠加 URL 构建/解析各 1 个 `spawn_blocking`（`runtime.rs:34` `max_blocking_threads=64`），可能挤占阻塞池。上游对照：搜索外层 `withTimeout(30000)`（`SearchModel.kt:108-113`）取消协程时，BackstageWebView 的 60s 等待（`BackstageWebView.kt:74`）随之中断——**有效预算 = 30s 减去已耗时**。结论：搜索路径的 WebView 等待必须**显式小于单源预算**。推荐新常量 `SEARCH_WEBVIEW_WAIT_TIMEOUT = 25s`（留 ~5s 给 login check/解析/落库），作为参数传入 `webview_fetch`；fetch 路径继续 60s。不做「精确剩余预算」：外层超时在 drive 层包裹，`search_single_source` 不知道预算值，且 `precise_search`/`WebSourceSearcher` 本无外层超时——固定值逼近上游语义，边界登记入契约（限流等待很久时可能 25s+前耗 > 30s，由外层 timeout 兜底，error_class 同为 `timeout`，与上游同构）。

**（b）取消处理。** `cancel_search` → 会话标志 → drive `break` + abort 在飞任务（`search.rs:873-878, 907-913`）。abort 后 `webview_fetch` 的 future 被 drop，但如上所述阻塞线程与通道内请求（`WebViewManager.attempts` 表项 + 旁路 headers 表项，`webview_channel.rs:103-121, 190-198`）不会立即释放。**解法（纳入方案）**：利用通道已有的拆分 API——`request_with_headers`（`webview_channel.rs:169-175`，非阻塞：入表 + 广播）与 `handle.wait_result(timeout)`（:316-345，消费 handle）——在 `webview_fetch` 内先取 handle/key，再 `spawn_blocking(wait_result)`，同时持有一个 Drop 守卫（私有小结构，存 key 克隆），守卫 drop 时调 `cancel_webview_request(&key)`（`webview_channel.rs:391-393` → `finish` :242-263 移除表项 + 旁路 headers + `notify_all`）→ 阻塞线程立即唤醒返回。正常完成/超时路径上守卫的 cancel 是 no-op（key 已出表，`finish` 返回 false）。守卫收益覆盖全部 4 个既有调用点（详情/目录/正文路径同样受益）。Dart 侧已排队/在跑的 WebView 任务仍会执行完（浪费有界），迟到 submit 为 no-op——登记为已知行为。

**（c）无界面订阅者时的报错。** `webview_fetch` 已按 2026-12-26 用户裁决实现：`!has_subscribers()`（`webview_channel.rs:354-356`）→ `LegadoError::Internal("URL 选项 webView=true 需要 WebView 能力，但当前无 WebView 通道订阅者（桌面/服务端/无头环境不可用；请求 {url}）")`（`web_book.rs:1003-1007`），**不静默回退普通 HTTP**；桌面平台虽有订阅者，Dart 侧直接回 `[ERROR] WebView 能力在当前平台不可用（仅 Android/iOS/macOS）`（`platform_bridge_service.dart:312-319`，转引自核查文档 §1.1）→ 同样 `Internal` 明确错误（`web_book.rs:1064-1073`）。搜索上下文无需新机制：该错误经 `classify_source_outcome` 落 `parser_error`（`search.rs:1849-1856`，Internal 映射），批次 JSON 的 `error` 文案携带完整原因。八类 error_class 是冻结契约（`search.rs:592-600` 注释），**不新增类别**；契约注记说明「WebView 不可用归 parser_error、以文案为准」。运行中的 App 恒有订阅者（`flutter_legado/lib/app.dart:652` 无条件挂载 Listener，核查文档 §1.1 补充），故该报错主要出现在 server/测试/CLI 与桌面。

---

## 三、推荐方案（问题 3）

### 3.1 路线对比

| 路线 | 做法 | 优 | 劣 | 结论 |
|---|---|---|---|---|
| **1（推荐）** | 组件函数提 `pub` + 超时参数化 + 取消守卫；`search_single_source` 内按 `fetch_page` 次序接线 | 单一实现零复制；契约面最小（零签名/零 Dart/零 Android）；五入口 + 换源统一受益；改动可 review | search.rs 需处理分支次序细节 | **采纳** |
| 2 | 抽「统一 fetch」供 fetch_page 与搜索共用（含 status 返回） | 收口最彻底 | is_success/cookie 合并/日志/状态码差异需 flag 参数化，回归面大，超出本批 | 否（留后续收敛项） |
| 3 | 搜索改走 `RealBookSourceFetcher::search`（`web_book.rs:2095`，已消费六选项） | 零新接线 | 响应语义不同（fetch_page 校验 is_success vs 搜索 S0-E 不校验）；S0-E 空列表回退、precision 过滤、变量级联、落库、限流注册表等搜索特有逻辑需搬迁，实为迁移重构 | 否 |

### 3.2 文件改动清单

**① `rust/legado-fetcher/src/web_book.rs`（主改动，约 60~80 行）**

1. 可见性：`take_proxy_option`（:937）、`webview_fetch`（:995）、`send_http_raw_with_client`（:1094）、`apply_body_js_option`（:1127）→ `pub`；`WebViewFetchResult`（:974）→ `pub` 且三字段 `pub`。
2. `webview_fetch` 增参 `wait_timeout: Duration`；既有 4 个调用点（:1447/:1561/:1645/:3585）传 `legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT`（行为不变）。
3. `webview_fetch` 内部：`request_and_wait_with_meta`（:1049-1057）拆为 `webview_manager().request_with_headers(req, headers_json)` 取 handle/key + `spawn_blocking(move || handle.wait_result(wait_timeout))`；新增私有 `struct WebViewCancelGuard(String)`，`Drop` 调 `cancel_webview_request`（正常/超时路径 no-op）。
4. `serialize_webview_headers`（:965-971）补一行：`map.retain(|k, _| !k.eq_ignore_ascii_case(legado_net::COOKIE_JAR_HEADER))`——修复 fetch 路径既有的标记头潜在外泄（R10），搜索路径同时免疫。
5. `send_http_raw_with_client`（:1094）顶部补 data URI 守卫：`analyze_url.is_data_uri()` → 直接走 `analyze_request::send_raw`（保留 hex/type 语义），避免 dnsIp 分支把 `data:` 喂给 reqwest（fetch 路径已有先行分支，此守卫为搜索复用兜底）。

**② `rust/legado-ffi/src/api/search.rs`（接线，约 50~70 行）**

1. 新常量（:132 旁）：`pub(crate) const SEARCH_WEBVIEW_WAIT_TIMEOUT: Duration = Duration::from_secs(25);`（注释说明：单源 30s 预算 − ~5s 解析/登录余量；上游有效预算为 30s 剩余，固定值逼近）。
2. `search_single_source` 改造（现 :1280-1341 段）：
   - 现 :1297 单行 `strip_proxy_header` 替换为：
     ```rust
     let proxy = legado_fetcher::web_book::take_proxy_option(&analyze_url, &mut headers);
     legado_fetcher::web_book::strip_proxy_header(&mut headers);
     let webview_headers = headers.clone(); // 快照：不含后续 JS cookie 合并（搜索本就不合并）
     ```
     （`apply_cookie_jar_marker` 保持在 :1290 原位；标记头不进 WebView headers 由 ①-4 保证。）
   - 发送段改为三分支（次序对齐 `fetch_page` :1391-1494 与上游 `AnalyzeUrl.kt:461-463`（type 优先）/`:482-517`（webView 分支））：
     - **webView 分支**：`analyze_url.use_web_view() && analyze_url.response_type().is_none() && !analyze_url.is_data_uri()` → `webview_fetch(&analyze_url, &webview_headers, headers_opt.clone(), client, proxy.as_deref(), SEARCH_WEBVIEW_WAIT_TIMEOUT)`；`body = fetched.body`（**跳过 `decode_web_response`**）、`final_url = fetched.final_url`、`resp_code = 200`（先例：`RealBookSourceFetcher::search` 对 login check 传 200，`web_book.rs:2155-2161`；上游 BackstageWebView 构造 200 响应）；可选 eprintln 重定向留痕（`is_redirect || final_url != url`）。
     - **普通分支**（含 data URI / type / 无选项）：`send_http_raw_with_client(client, &analyze_url, headers_opt, proxy.as_deref())` 替换现 `send_raw`（:1314）——保留现有 3xx/4xx 留痕（:1322-1335）、`decode_web_response`（:1336-1340）、**新增 `apply_body_js_option(body, &analyze_url)?`**（仅此处执行，webView 分支不执行）、`(final_url, resp_code) = (raw.url, raw.status)`。
   - 后续 login check（:1356）与解析（:1382）沿用新 `(body, final_url, resp_code)`；解析 base_url 即 final_url（webView 分支为 WebView 回传最终 URL，对齐上游 `baseUrl = res.url`，`WebBook.kt:107`）。
   - 更新 :1295-1296 注释（proxy 已消费）与函数 doc 注释。
3. **不改** `search_single_source` 签名（`webview_wait` 用常量而非参数，避免 6 处生产调用点 + 约 11 处测试调用点的机械改动；换源沿用 25s，保守但可接受，登记）。

**③ `docs/API_CONTRACT.md`（注记，零方法/计数变化）**

- 改写 :633 proxy 注的「搜索路径登记」段：搜索路径已消费 proxy（take_proxy_option → with_proxy/一次性 dnsIp 客户端），批2a 的「待后续批」表述作废。
- 新增批2C 注记（§2.3 注记区）：搜索路径六选项消费语义；搜索 WebView 等待预算 25s 常量与理由；WebView 不可用/`[ERROR]`/空结果/超时 → 明确错误、error_class 落 `parser_error`/`timeout` 以文案为准；取消/超时经 Drop 守卫立即释放通道请求；**登记偏差**：搜索 POST+webView 预检非 2xx 报错（沿用 `web_book.rs:1013-1018`，与搜索普通分支「非 2xx 仍解析」及上游 `newCallStrResponse` 不校验状态码存在差异，`OkHttpUtils.kt:53-59`，留后续批统一）。
- 顶部 changelog 表增一行（方法数 34/355/353 全部不变；BookApi 不变）。
- `CHANGELOG.md` / `flutter_legado/assets/updateLog.md`：登记用户可见变化（桌面无 WebView 平台上 webView 搜索源报错行为，见 R1）。

**④ 不涉及**：Dart/Android/Kotlin 零改动（批2a 的 headers 透传、`webview_submit_result_with_meta` 信封已就绪）；FFI 方法签名零变化；`SearchSourceBatch`/`SearchResult` 等数据结构零变化；`legado-core`/`legado-net`/`legado-parser` 零改动。

### 3.3 改后 `search_single_source` 请求段示意

```
限流 → JS 源分派 → 构建 AnalyzeUrl（六选项已在对象内）
→ 合并头（书源头 ⊕ urlOption 头）→ UA 兜底 → CookieJar 标记头
→ take_proxy_option + strip_proxy_header → webview_headers 快照
→ 分支：
   ├─ use_web_view && type==null && 非 data URI → webview_fetch(…, 25s)
   │     body=WebView 结果（不解码）、final_url=回传最终 URL、resp_code=200
   └─ 其余 → send_http_raw_with_client（dnsIp 自定义解析 / proxy 派生客户端；
              data URI 守卫短路）→ 3xx/4xx 留痕 → decode_web_response
              → apply_body_js_option
→ loginCheckJs(body, final_url, resp_code) → parse_search_response_ex(base=final_url)
```

---

## 四、风险与应对（问题 4）

| # | 风险 | 依据 | 应对 |
|---|---|---|---|
| R1 | **用户可见行为变化（桌面）**：带 `webView=true` 的搜索源在 Windows 桌面从「静默普通 HTTP（常能出结果）」变为「逐源明确报错」 | 裁决「不静默回退」（`web_book.rs:989-991` 注释、契约 :634 注）；桌面回 `[ERROR]`（`platform_bridge_service.dart:312-319`） | 符合既定裁决，保持一致；CHANGELOG/updateLog/契约三处登记；错误文案自带原因与请求 URL |
| R2 | **并发争抢**：Dart 侧 WebView 并发池 5 + FIFO（`webview_bridge_listener.dart:43`），>5 个源同时要求 WebView 时排队吃掉 25s 预算 → timeout | 上游同构：WebViewPool 容量 `max(threadCount/10, 5)`（`WebViewPool.kt:35`），排队同样计入 30s 预算 | 预算常量可调；实机对拍验证多源并发场景；必要时后续批调池容量（Dart 侧，另批） |
| R3 | **阻塞池占用**：`max_blocking_threads=64`（`runtime.rs:34`）；32 并发 WebView 等待 + 每源 URL 构建/解析各 1 个 spawn_blocking，极端可超池 | 批2a 核查文档 §3.2 注意点 2 | 预算 25s < 外层 30s（等待必然先于外层结束）；Drop 守卫使取消立即释放；最坏情况登记 |
| R4 | **取消资源释放**：abort 后 spawn_blocking 不可取消，通道请求滞留至 wait_timeout | tokio spawn_blocking 语义；`webview_channel.rs:331-337` 仅超时自取消 | 方案内置 Drop 守卫（§3.2 ①-3）：drop 即 `cancel_webview_request`，阻塞线程即时唤醒；Dart 已排队任务执行完属有界浪费，登记 |
| R5 | **预算与限流叠加**：`concurrentRate` 等待发生在 WebView 分支之前，25s + 前耗可能超 30s → 外层 timeout | `search.rs:1188` 在函数入口；上游同构（30s 包裹含 rate limiter，`AnalyzeUrl.kt:464-469` + `SearchModel.kt:108`） | 外层 timeout 兜底，error_class 同为 `timeout`；登记 |
| R6 | **precise_search 串行无外层超时**：N 个 webView 源 × 最高 25s | `search.rs:348-371` 直调无 timeout 包裹 | 25s 封顶使单源有界；命中即停（shouldBreak 语义）；登记 |
| R7 | **POST+webView+非 2xx**：预检 `is_success` 校验报错，与搜索普通分支「非 2xx 仍进解析」（`search.rs:1310-1311`）及上游不校验状态码（`OkHttpUtils.kt:53-59`）不一致 | `web_book.rs:1013-1018`（批2a 已上线的 fetch 路径同款） | 本批沿用既有行为（不改 fetch 路径语义），契约登记偏差；是否统一去校验留主代理裁决/后续批 |
| R8 | **与「全模式共用一条路径」结构冲突** | 无——改动在 `search_single_source` 内部，五入口 + 换源 + 测试用 `WebSourceSearcher` 统一继承；JS 源分支不受影响 | 无需应对；测试 T9 验证流式双源场景 |
| R9 | **既有差异不在本批修**：① 搜索 http+`type` 不 hex 编码（上游 hex，`AnalyzeUrl.kt:461-463`）；② 搜索不合并 JS cookie（fetch 路径有，`web_book.rs:1379`） | 源码核对（§1.2 步骤 10/12） | 本批仅保持「type != null 不走 WebView」次序；两项差异单独登记，避免范围蔓延 |
| R10 | **CookieJar 标记头经 WebView 外泄（fetch 路径既有潜在问题）**：`parse_source_header_set` 补标记（`web_book.rs:1275`）→ `fetch_page` 快照含标记（:1371）→ `serialize_webview_headers` 不剔除（:965-971）→ `loadUrl` 带 `CookieJar: 1` 出网；Dart/Android 侧无剔除逻辑（grep 无命中） | 代码路径推演（已确认各环节；实机未测，标注「潜在」） | 方案内置一行修复（§3.2 ①-4）+ 回归测试 T10；搜索路径因快照次序与修复双重免疫 |

---

## 五、测试设计（问题 5）

**夹具基础（复用现有模式）**：

- 回环 HTTP 服务器：`search.rs` 测试区既有 TcpListener 模式（`search.rs:2382-2423` retry 例、:2464-2499 头记录例、`search_loopback` :2815-2872）；`web_book.rs` 的 `spawn_loopback_server`（:10647）可参照。
- 书源夹具：`make_source_with_rules`（`search.rs:2352-2379`）+ `search_url = Some(format!("http://127.0.0.1:{port}/s,{json选项}"))`。
- 客户端：`LegadoClient::new(LegadoClientConfig { no_proxy: true, .. })`（`search.rs:2437-2441`）；**注意** `config.proxy` 优先于 `no_proxy`（`legado-net/src/client.rs:361-367`），代理用例经 `with_proxy` 派生仍生效。
- WebView 通道：全局单例 + 测试并行 → 须互斥锁与订阅者清理，复用 `web_book.rs` 测试区模式（`WEBVIEW_TEST_LOCK` + `drain_webview_subscribers`，:10700-10723）；search.rs 测试区需建同款 static 锁。回传用 `submit_webview_result_with_meta`（`webview_api.rs:181+`）。

**用例清单（每选项至少一条；「为什么能验证到位」附后）**：

| # | 用例 | 验证行为 | 夹具 | 充分性理由 |
|---|---|---|---|---|
| T1 | proxy 消费（URL 选项） | 请求经回环「代理服务器」发出；请求行为绝对 URL；`proxy:` 伪头与凭据不出网；普通头透传；结果正常解析 | 回环代理端口 + `searchUrl=…,{"proxy":"http://127.0.0.1:{port}"}` + 目标主机 `proxy-target.invalid`；记录请求头 | `.invalid` 域名直连必失败 → 成功即证明走了代理；头记录同时验证消费与防泄漏（对照 `web_book.rs:10728-10755`） |
| T2 | proxy 优先级 | URL 选项 proxy 与书源头 `proxy` 键并存时，仅选项代理被命中 | 两个回环端口各起一个代理/记录服务器 | 直接锁定 `take_proxy_option` 优先级语义（`web_book.rs:930-933`） |
| T3 | dnsIp 消费 | 不可解析主机名经自定义 DNS 直连 127.0.0.1 成功，Host 头保持原域名 | `searchUrl=http://dnsip-probe.invalid:{port}/s,{"dnsIp":"127.0.0.1"}`（对照 `web_book.rs:10795-10816`） | 直连成功证明 resolver 生效；Host 断言证明未破坏虚拟主机语义 |
| T4 | bodyJs 消费（quickjs 档） | 响应解码后、规则解析前正文被 JS 替换 | 回环返回 `old-name` HTML + `{"bodyJs":"result.replace('old-name','new-name')"}` + bookList 规则 | 解析出的 `book_name` 为新值即证明 bodyJs 在解析前生效（对照 `web_book.rs:10821-10832`） |
| T5 | webView GET 全链 | ① 回环服务器零请求（不静默回退）；② 通道事件字段正确（url/js=webJs/delay_time=webViewDelayTime/is_rule=false/source_key 空/headers 含 X-Custom+UA、无 proxy、无 CookieJar）；③ 结果跳过二次解码；④ 相对 bookUrl 以回传 final_url 为基准绝对化 | `WEBVIEW_TEST_LOCK` + subscribe + receiver 线程 `submit_webview_result_with_meta(key, "<html>…/b/1…</html>", "http://127.0.0.1:{port}/redirected/page", true)`（对照 `web_book.rs:10837-10910`） | 零请求断言覆盖裁决语义；final_url 基准断言覆盖上游 `baseUrl=res.url`（`WebBook.kt:107`）——这是搜索 webView 区别于普通路径的关键点 |
| T6 | webView POST 预检 | 先 POST 回环（html=POST 响应体、url=预检最终 URL），再走通道 | `{"webView":true,"method":"POST","body":"a=1"}`（对照 `web_book.rs:10914-10960`） | 验证搜索复用后 POST 语义与 fetch 路径一致 |
| T7 | 无订阅者报错 | `search_single_source` 返回含「无 WebView 通道订阅者」的明确错误；回环零请求；`classify_source_outcome(Err)` == `parser_error` | `drain_webview_subscribers` 后直调 | 锁定裁决行为 + error_class 映射登记（契约注记的回归锚点） |
| T8 | 超时预算与取消释放 | a) 常量断言 `SEARCH_WEBVIEW_WAIT_TIMEOUT ≤ SEARCH_SOURCE_TIMEOUT`；b) `webview_fetch`（pub 后直调）传 1s 超时、订阅者不 submit → `Timeout` 错误在 ~1s 内返回；c) 构造 `webview_fetch` future 后**不 await 完成即 drop** → `webview_manager().pending()` 短时间内为空 | b/c 用 1s 级短超时；c 用 `tokio::task::spawn` + `abort()` 模拟搜索取消 | a 防预算倒挂；b 验证超时参数化生效；c 直接验证 Drop 守卫的「取消即释放」（R4 的回归锚点） |
| T9 | 全模式共用冒烟 | `run_multi_stream` 两源（一 webView 源 + 一普通源）：两批次均到达、`error_class` 各自正确、流不中断 | drive 级集成测试（无需 DB：`persist_search_books` 未初始化即跳过，`search.rs:955-958`） | 验证与「所有搜索模式共用一条路径」结构无冲突（R8） |
| T10 | 标记头不进 WebView headers | `enabledCookieJar=true` + `webView=true` 源 → 事件 headers JSON 不含 `CookieJar` 键 | `web_book.rs` 级（fetch_page）+ search 级各一条 | 锁定 R10 修复（fetch 路径同受益） |

**实机对拍（CI 之外）**：MuMu「Test测试」实例上取 2~3 个真实带 `webView` 选项书源（仓库内无现成夹具，核查文档 §四.4 已注明需从参考版 DB 检索），对照参考版搜索结果与错误行为；桌面（Windows）构建验证 R1 的报错文案。

**门禁**：按项目惯例 `cargo test`（quickjs 档注意 AGENTS.md 已知坑：先 `cargo build -p legado-ffi --features quickjs` 恢复 DLL 档）+ clippy/fmt 与 CI 同款全库检查。

---

## 六、工作量估计（问题 6）

| 项 | 估计（人日） | 说明 |
|---|---|---|
| 契约注记 + changelog/updateLog | 0.25 | §2.3 注改写 + 批2C 注记 + 偏差登记 |
| `web_book.rs` 组件改造（可见性/超时参数/守卫/标记头修复/data URI 守卫） | 0.5 | 代码量小，但守卫拆分须 careful 处理 handle 消费语义 |
| `search.rs` 接线（分支次序/常量/注释） | 0.5 | 复用组件后接线本身很小；次序细节是 review 重点 |
| 测试 T1~T10 | 1.0 | **主要耗时之一**：WebView 通道测试互斥锁、回环代理夹具、drop/abort 时序断言 |
| 实机对拍（MuMu + 桌面） | 0.5 | **主要耗时之二**：真实书源检索与双版对照 |
| 审查与修复缓冲 | 0.25~0.5 | 跨模块（fetcher+ffi）+ 契约变更，按路由表须独立审查 |
| **合计** | **约 3（2.5~3.5）** | 接线代码因复用而小；成本集中在测试夹具与实机验证 |

---

## 七、未确认事项（不猜测，如实登记）

1. **25s 预算的实际充分性**：Dart 队列（池 5）+ 限流等待 + 真实页面加载耗时叠加下是否够用——需实机多源并发实测（T8 只验证机制，不验证数值）。
2. **Android `loadUrl(url, additionalHttpHeaders)` 对 Referer/Cookie 等头的实际限制**：业界已知 Cookie 头会被忽略（本方案 cookie 走 `WebViewRequest.cookie` 预填，不依赖该头），其余头行为需实机确认（核查文档 §四.5 同判）。
3. **R7（POST+webView+非 2xx）的真实影响面**：该组合罕见，未检索真实书源案例；偏差处置留裁决。
4. **R10 的实机表现**：标记头外泄为代码路径推演（各环节已确认、Dart/Android 侧 grep 无剔除逻辑），未实机抓包证实。
5. **`legado-server` 是否存在本方案未覆盖的其他搜索入口**：已确认主链为 `webbook_search → RealBookSourceFetcher::search`（批2a 已接线）；legacy WS 路径未逐一排查。
6. **换源沿用 25s（而非其 60s 预算）的实际影响**：换源场景 webView 书源出现频率未统计。

## 八、文档与源码不一致点（以源码为准）

1. `docs/WEBVIEW_CHANNEL_CHECK_20261226.md` §3.2「建议接线点」写 `search.rs:1307`——现源码发送调用点已位移至 `search.rs:1314`（行号漂移，语义一致）。
2. 同文档 §一.5 建议「无订阅者 → 记台账 + 回退普通 HTTP」——其后用户裁决（2026-12-26）改为「明确报错、不静默回退」，源码（`web_book.rs:989-991, 1003-1007`）与契约（:634 注）均已按裁决落地；本方案沿用裁决口径。
3. 同文档 §1.2 称 `WebViewRequest`「没有 headers」——批2a 起 headers 经旁路表 + `serialize_event` 合并进事件 JSON（`webview_channel.rs:113-121`、`webview_api.rs:19-33`），结构体字段仍无（有意为之，防外部结构体字面量破坏），引用时注意口径。

---

只读调研子代理 ｜ 2026-12-26
