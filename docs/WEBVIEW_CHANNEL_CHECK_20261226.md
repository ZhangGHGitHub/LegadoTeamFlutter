# WebView 回流链现状核查与批2a 实现方案（2026-12-26）

> 范围：只读核查。目的：为「批2a：AnalyzeUrl 选项族消费链」的 `webView` / `webJs` / `webViewDelayTime` 子项定实现方案。
> 结论先行，证据附 `文件:行号`；标注「已确认」= 本次实际读到代码/命令输出，标注「推测/待验证」= 未实测。
> 核查对象：我方 `D:\OH-WorkSpace\LegadoTeam\legado`（HEAD `a4942078e1`，工作区另有并行改动）、参考版 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`。

---

## 结论摘要

1. **我方既有 WebView 链存在，但它是「规则 / JS 驱动」的 BackstageWebView 通道，不是「URL 选项驱动」**。Rust 侧 `WebViewRequest`（action=`webView` / `webViewGetSource` / `webViewGetOverrideUrl`）只有三处生产者：`@webjs:` 规则前缀、正文 `ContentRule.webJs/sourceRegex`、JS 宿主 `java.webView*`。`use_web_view` / `web_js` / `web_view_delay_time` 三个 URL 选项**全 Rust 零消费**（本次复核与审核结论一致）。
2. 该链**能承载** URL 选项的渲染与 cookie 回流，但**缺两项关键能力**：
   - **逐请求 headers**：`WebViewRequest` 无 headers 字段，Android 原生 `backstageEval` 用 `wv.loadUrl(url)`（无 header），Dart 回退 `loadRequest(uri)`（无 header）；参考版 `BackstageWebView` 把 `headerMap`（含 UA/Referer/Cookie）传给 `loadUrl(url, headerMap)` 并用其 UA 设 `userAgentString`。
   - **最终 URL（重定向后）**：回传只有「结果串 + cookies」，没有 `final_url`、状态码、响应头；参考版 `StrResponse.url` 与 `priorResponse.isRedirect` 是搜索/目录/详情 `baseUrl` 与 `isRedirect` 判定的输入。
3. **推荐方案 B**：Rust 在请求链遇到 `use_web_view=true` 时，用既有 `legado_core::webview_channel::request_and_wait` 发起 WebView 请求（与正文 webJs / `@webjs` 同一条生产已验证的通道），并做**加法式契约扩展**（`headers` 字段、最终 URL 回传）。**不推荐方案 A**（FFI 返回结构加 `needWebView` 标记）：Dart 拿到标记执行 WebView 后仍需把 HTML 交回 Rust 继续规则解析，要么改 `webbookSearch/info/chapters/content` 的返回结构（现为 `String`，Dart 多处 `jsonDecode`），要么新增二阶段 FFI；现有 `interceptResult` 明确只支持「载荷即整结果」，无法覆盖「HTML 回来还要继续解析」的场景。
4. 工作量（仅 webView 子项）：**约 1.25~1.75 天**（契约 0.25 + Rust 0.5~0.75 + Dart/Android 0.25~0.5 + 实机对拍 0.25），仍落在批2a 总量 1.5~2.5 天内。
5. 需裁决项：无订阅者 / 桌面无 WebView / WebView 返回 `[ERROR]` 时的降级策略（建议「记台账 + 回退普通 HTTP」，对齐现有 `@webjs` 的降级做法）；是否本期引入 `final_url` 回传（建议引入）。

---

## 一、我方既有 WebView 链盘点

### 1.1 什么路径会触发 WebView 打开书源页面

**已确认：无「错误码驱动」触发，也无「源标记驱动（URL 选项）」。全部是规则/脚本驱动 + 手动 UI 驱动。**

| # | 触发点 | 文件:行 | 触发条件 | WebView 动作 | 无订阅者时 |
|---|---|---|---|---|---|
| 1 | `@webjs:` / `@webJs:` 规则前缀 | `rust/legado-parser/src/analyze_rule.rs:808-825`、`:835-837` → `execute_web_js_rule` `:2033-2076` | 规则文本带前缀（搜索/详情/目录/正文/发现的规则解析通用） | `webView`（`is_rule=true`、`cache_first=true`、超时 10s，`webview_channel.rs:29`） | 无头 QuickJS 近似 + 台账登记（`:2084-2086`） |
| 2 | 正文 `ContentRule.webJs` / `sourceRegex` | `rust/legado-fetcher/src/web_book.rs:3484-3580`（调用点 `:2208`） | 正文规则带 `webJs` 或 `sourceRegex` | `webView` / `webViewGetSource`（`is_rule=false`、超时 60s） | 无头 URL 扫描（`sniff_source_regex_url`）或 QuickJS 回退 |
| 3 | JS 宿主 `java.webView*` | `rust/legado-js/src/host_api/platform.rs:37-64`（`run_or_payload`）、`:69-179` | 规则 JS 调 `java.webView/webViewGetSource/webViewGetOverrideUrl` | 有订阅：`request_and_wait`；无订阅：返回桥接载荷 JSON | 载荷 → Dart `interceptResult` |
| 4 | 桥接载荷消费（无订阅兜底） | `flutter_legado/lib/src/services/platform_bridge_service.dart:164-173`（`interceptResult`）、`:142-158`（`parsePayload` 判定） | FFI 结果**整体**恰为载荷（`action` ∈ `supportedActions`） | 真实 WebView 执行后替换结果 | — |
| 5 | 手动：WebView 登录页 | `flutter_legado/lib/src/utils/source_login_entry.dart:66-75`；`flutter_legado/lib/src/screens/webview_login_screen.dart:18-30,180-210` | 书源无 `loginUi` 且需登录，用户点登录 | 内置 WebView 打开 `loginUrl`；cookie 经 `CookieBridge` 回 `loginHeader`（`CookieBridge.kt:21-46`） | — |
| 6 | 手动：应用内浏览器 | `platform_bridge_service.dart:187-192`（`openBrowser`）、`:916+`；`lib/src/screens/browser_screen.dart:20` | `showBrowser` / `openBrowser` 动作 | BrowserScreen（非 Backstage 通道） | — |
| 7 | RSS 阅读 WebView 宿主桥 | `flutter_legado/lib/src/screens/rss_article_detail_screen.dart:723-760`；`lib/src/services/rss_web_bridge.dart:1146+` | RSS 文章正文用 WebView 渲染 + `preloadJs` | `RssWebBridge`（`java/source/cache` 垫片、`__action/__store`） | — |
| 8 | RSS 源编辑 `WEB_VIEW` Tab | `flutter_legado/lib/src/screens/rss_source_edit_screen.dart:823+` | 编辑 RSS 源 WEB_VIEW 配置项（非书源 URL 选项） | — | — |

补充：
- **订阅者来源**：`flutter_legado/lib/app.dart:652` 无条件挂载 `WebViewBridgeListener`，其 `initState` 订阅 `webviewRequestStream`（`flutter_legado/lib/src/widgets/webview_bridge_listener.dart:53-57`）。因此**运行中的 App 恒有订阅者**；`legado-server`、Rust 测试二进制、CLI 无订阅者（`webview_channel.rs:111-121, 258-260`）。
- **桌面（Windows/Linux）**：`isWebViewPlatformSupported` 仅 Android/iOS/macOS（`flutter_legado/lib/src/utils/webview_support.dart:30-34`）；Listener 仍会订阅，Dart 侧直接回 `[ERROR] WebView 能力在当前平台不可用（仅 Android/iOS/macOS）`（`platform_bridge_service.dart:312-319`）。
- **错误码/状态驱动**：全 Rust 无「4xx/挑战页 → 自动拉起 WebView」分支。`legado-net/src/source_checker.rs:895-910,1065-1073` 的 anti-bot 关键词只用于**书源校验报告**，不触发 WebView；验证码通道是独立通道（`verification_channel`，契约 `API_CONTRACT.md` §2.3 注「`use_browser` 恒 false」）。
- **`use_web_view` 零消费复核**：解析 `rust/legado-parser/src/analyze_url.rs:1126-1143`、应用 `:1194-1199`、访问器 `:1837-1848`；全 `rust/` 访问器外部调用 0 命中（唯一命中的 `analyze_url.proxy()` 是 RSS 列表路径 `rust/legado-fetcher/src/rss/request.rs:254`）。`body_js()` / `dns_ip()` / `server_id()` / `web_js()` / `web_view_delay_time()` 同样外部 0 命中。

### 1.2 渲染结果与 cookie 如何回流

**通道结构（已确认）**
- 请求事件 `WebViewRequest`：`rust/legado-core/src/webview_channel.rs:33-69`
  `key / action / html / url / js / source_regex / override_url_regex / cache_first / delay_time / is_rule / result / source_key / cookie / created_at_ms`
  → **没有 `headers`、没有 `timeout`、没有 `final_url`**。
- FFI 方法：`rust/legado-ffi/src/ffi.rs:604-647`（`webview_request_stream` / `webview_submit` / `webview_submit_result_with_cookies` / `webview_cancel` / `webview_pending`）；Dart 封装 `flutter_legado/lib/src/bridge/ffi/ffi.dart:383-412`。
- 等待模型：`request_and_wait`（`webview_channel.rs:263-266`）→ `WebViewHandle::wait` 用 `Condvar` 阻塞（`:220-249`），默认 60s / 规则级 10s。

**执行链（已确认）**
1. `WebViewBridgeListener._onRequest/_handle`（`webview_bridge_listener.dart:66-129`）：并发池 5（`:43`）、FIFO 排队；把事件字段映射为 `PlatformBridgeService` 载荷（含 `sourceKey`、`cookie`）。
2. `PlatformBridgeService.dispatchPayloadWithCookies`（`platform_bridge_service.dart:278-290`）→ `_runWebViewOutcome`（`:308-384`）。
3. Android 走原生 `backstageEval`（`platform_bridge_service.dart:390-415` → `flutter_legado/android/app/src/main/kotlin/io/legado/flutter/WebViewBridge.kt:129-409`）；非 Android 走 `webview_flutter` 回退（`platform_bridge_service.dart:483-566`）。
4. 结果回传：`api.submitWebviewResultWithCookies(key, outcome.result, outcome.cookiesJson)`（`webview_bridge_listener.dart:119-123`）→ Rust `webview_api.rs:80-119`：
   - 解析 `cookies_json`，每个域键 `normalized_cookie_key`（ETLD+1 归一）→ `http_state::persist_cookie_row_merged`（`rust/legado-ffi/src/http_state.rs:94-115`，`cookies` 表 merged upsert，同名键新值胜）；
   - quickjs 档 `reset_shared_client_pools()` 同步 JS 桥共享客户端 CookieStore；
   - 最后 `webview_channel::submit_webview_result` 唤醒等待方（先持久化后唤醒）。

**cookie 回流的两段（已确认）**
- 进：Rust 用 `cookies_for_url(url)`（`rust/legado-js/src/host_api/cookie_store.rs:724`）按请求域预填 `cookie` 字段（`platform.rs:98/139/176`、`web_book.rs:3527/3565`）；Dart 加载前写入 cookie jar（`platform_bridge_service.dart:590-610`、`WebViewBridge.kt:381-387`）。
- 出：Android 原生 `CookieManager.getCookie(finalUrl)` 读回，包成信封 `{"result","cookies"}`（`WebViewBridge.kt:493-503`，无 cookie 时回纯结果串）；Dart `_parseBackstageEnvelope` 解析（`platform_bridge_service.dart:426-442`）；非 Android 回退读 `document.cookie`（`:549-564`，仅非 HttpOnly）。
- **回传里没有最终 URL、没有 HTTP 状态码、没有响应头**（`WebViewBridge.kt:493-503`、`platform_bridge_service.dart:28-41` 的 `WebViewEvalOutcome` 只有 `result` + `cookiesJson`）。

### 1.3 是否被搜索 / 详情 / 目录 / 正文主链消费

| 主链 | 是否消费 WebView 链 | 证据 |
|---|---|---|
| 正文 | **部分消费**：仅 `ContentRule.webJs` / `sourceRegex`（HTTP 抓取**之后**的 DOM 钩子），且要求有订阅者 | `web_book.rs:2205-2214` → `apply_content_web_hooks:3484-3580` |
| 搜索 / 详情 / 目录 | **不消费** URL 选项；只有规则里显式写 `@webjs:` 时经规则引擎消费 | `web_book.rs:1131-1246`（`fetch_page` 无任何 webView 分支）、`analyze_request.rs:173-246`（`send_raw/send_text` 无 webView 分支） |
| 规则解析通用 | `@webjs:` 前缀对所有规则类型生效（搜索/详情/目录/正文/发现） | `analyze_rule.rs:808-825, 835-837, 2033-2076` |
| Dart 结果管线 | `interceptResult` 覆盖 `webbookSearch/info/chapters/content`、`exploreFetchBooks`、`getChapterContentFull`、`fetchChapterContent`、`refreshToc`、`loginUiV2`、`loginActionV2`、媒体格式、调试等，但**只在结果整体恰为载荷时**生效 | `rust_api_discovery_cache.part.dart:702,713,724,736,804`；`rust_api_reader_data.part.dart:272,287,331`；`rust_api_sources.part.dart:370,381`；`rust_api_media_format.part.dart:50`；判定见 `platform_bridge_service.dart:138-158`（注释明示「嵌入在更大结果中的载荷不触发」） |

**结论**：既有链只解决了「规则内 webView 调用」与「正文 webJs/sourceRegex」两类；**书源 URL 选项 `webView` 在搜索/详情/目录/正文任一主链都不生效**（请求阶段根本没有分支）。

---

## 二、参考版语义（legado-with-MD3）

文件：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3\app\src\main\java\io\legado\app\model\analyzeRule\AnalyzeUrl.kt`、`...\help\http\BackstageWebView.kt`、`...\model\webBook\WebBook.kt` 等。

### 2.1 选项解析与开关

- `UrlOption` 字段定义：`AnalyzeUrl.kt:876-922`（`webView` / `webJs` / `bodyJs` / `dnsIp` / `webViewDelayTime`）；`useWebView()` `:964-969`（`null`/`""`/`false`/`"false"` → false，其余 true）。
- 应用到实例：`:270-280`（`useWebView` / `webJs` / `bodyJs` / `dnsIp` / `webViewDelayTime = max(0, …)`）。
- `proxy`：从书源 header 的 `"proxy"` 键提取并移除（`:150-155`），`getClient()` 用 `getProxyClient(proxy)`（`:623`），`upload` 同（`:710`）。
- `dnsIp`：`getClient()` 为本次请求派生客户端设置 `dns { hostname -> inetAddress ?: SYSTEM }`（`:623-655`）；cronet 开启时写 `customIp[urlNoQuery]`（`:627-628`）。
- **与 `type` 的优先级**：`getStrResponseAwait` 先判 `type != null → StrResponse(url, getByteArrayAwait().toHexString())`（`:433-434`），即 `type` 非空时 **不走 WebView**。

### 2.2 `webView=true` 在什么环节、如何转给 WebView

- 所有规则/模型抓取都经 `getStrResponseAwait()`（`:433-447`）→ `executeStrRequest`（`:451-540`）→ `if (this.useWebView && useWebView)`（`:461`）：
  - **POST**：先用 OkHttp 发 POST 得 `res`（`:462-472`），再把 `url=res.url, html=res.body` 交给 `BackstageWebView`（`:473-481`）。
  - **其它方法**：直接 `BackstageWebView(url=url, tag=source?.getKey(), javaScript=webJs ?: jsStr, sourceRegex=sourceRegex, headerMap=headerMap, delayTime=webViewDelayTime)`（`:484-491`）。
  - **非 webView 分支**（`:492-533`）：正常 OkHttp；`bodyJs` 只在此分支执行（`:523-526`）——**`webView=true` 时 `bodyJs` 不执行**。
- 调用方（因此 URL 选项对全部主链生效）：
  - 搜索 `WebBook.kt:71`（`baseUrl = res.url` `:83`、`isRedirect = res.raw.priorResponse?.isRedirect == true` `:86`）
  - 发现 `:124`、详情 `:172`、目录 `:210`、正文分页/并发 `:268` / `:346`
  - 正文 `:428-431`：`jsStr = contentRule.webJs`、`sourceRegex = contentRule.sourceRegex`
  - 其它 `AnalyzeUrl` 调用点：`BookContent.kt:105/132/152`、`BookChapterList.kt:84/113`、`BookCover.kt:263`、`Rss.kt:59/114`、`DictRule.kt:42`、`JsExtensions.kt:147/171`；`WebViewModel.kt:57/110` 显式 `useWebView = false`。
- 规则级 `@webjs` 另走 `AnalyzeRule.getWebJsResult`（`AnalyzeRule.kt:173-188`）：`BackstageWebView(html=content, url=baseUrl, cacheFirst=true, timeout=10000, result=GSON(result), isRule=true, tag=source.key, headerMap=source.headers)`。

### 2.3 `BackstageWebView` 执行细节：结果与 cookie 如何回到数据流

- 入口 `getStrResponse`：`BackstageWebView.kt:66-93`，`withTimeout(timeout ?: 60000L)`。
- 加载 `load()` `:100-133`：
  - html 非空：`isRule` 时注入 `cache` / `source` / `java` 接口（`:108-119`）→ `loadDataWithBaseURL(url, html, …)`（`:121`）；`url` 空且 `!isRule` → `loadData`（`:105-106`）；
  - 无 html：`loadUrl(url)`（无 headerMap，`:124-125`）或 `loadUrl(url, headerMap)`（`:126-128`）。
- `createWebView()` `:136-155`：JS/DOM/禁图；`userAgentString = headerMap[UA] ?: 全局 UA`（`:142`）；`cacheFirst → LOAD_CACHE_ELSE_NETWORK`（`:144-148`）；`sourceRegex` 或 `overrideUrlRegex` 非空 → `SnifferWebClient`，否则 `HtmlWebViewClient`（`:149-153`）。
- **执行时机**：
  - `HtmlWebViewClient.onPageFinished` `:197-210`：`setCookie(url)`（`:198`）→ 有 `result` 写 `window.result`（`:199-204`）→ `postDelayed(EvalJsRunnable, 1000 + delayTime)`（`:209`）。
  - `EvalJsRunnable` `:221-237`：`isRule` 时前置注入串；`evaluateJavascript`；结果空/`null` 时每 1s 重试至多 30 次（`:254-262`）；成功 → `buildStrResponse(content)`（`:265-284`）→ `callback.onResult`。
  - `SnifferWebClient` `:289-366`：`onLoadResource` 命中 `sourceRegex` → `StrResponse(url, resUrl)`（`:325-337`）；`shouldOverrideUrlLoading` 命中 `overrideUrlRegex` → `StrResponse(url, requestUrl)`（`:309-323`）；`onPageFinished` 里 `setCookie` + 若 `javaScript` 非空才 `loadUrl("javascript:…")`，延迟 `1000 + delayTime`（`:339-345`）——**嗅探模式下 `javaScript` 为空则什么都不执行**。
  - 缺省 JS = `document.documentElement.outerHTML`（`:162-169, :369`）。
- **cookie 回流**：`setCookie(url)` `:171-178`：`CookieManager.getInstance().getCookie(url)` → `CookieStore.setCookie(tag, cookie)`（`tag = source?.getKey()`，异步 IO）。
- **最终 URL / 重定向**：`buildStrResponse` `:265-284`：`isRedirect`（`shouldOverrideUrlLoading` 置位 `:185-195`）为真 → `priorResponse(302, originUrl)` + `response(200, finalUrl)`；否则 `200 + url`。调用方据此取 `res.url` 与 `priorResponse.isRedirect`。
- **请求头**：`headerMap`（书源 header + urlOption header + `setCookie()` 合并的 Cookie，`AnalyzeUrl.kt:457, 729-745`）经 `loadUrl(url, headerMap)` 或 html 模式下的 `userAgentString` 生效。

### 2.4 `webJs` / `webViewDelayTime` / `bodyJs` / `dnsIp` / `proxy` 的消费语义

| 选项 | 消费位置 | 语义 |
|---|---|---|
| `webJs` | `AnalyzeUrl.kt:477, 487` → `BackstageWebView.javaScript` | 仅 `webView=true` 分支生效（`webJs ?: jsStr`）；`onPageFinished` 后 `1000 + delayTime` 执行；结果即响应 body。非 webView 分支忽略 `jsStr`。规则里 `@webjs:` 是另一条路（`AnalyzeRule.getWebJsResult`，`isRule=true`） |
| `webViewDelayTime` | `AnalyzeUrl.kt:280` → `BackstageWebView.kt:209, 343` | 在 1000ms 基础上追加；`max(0, …)` 夹取 |
| `bodyJs` | `AnalyzeUrl.kt:523-526` | **仅非 webView 分支**：响应解码后 `evalJS(bodyJs, body)` 替换 body；`webView=true` 时不执行 |
| `dnsIp` | `AnalyzeUrl.kt:623-655` | 派生客户端自定义 DNS（本次请求生效），cronet 时另记 `customIp` |
| `proxy` | `AnalyzeUrl.kt:150-155, 623, 710` | 源 header `proxy` 键提取后 `getProxyClient(proxy)`；不随请求头出网 |

---

## 三、批2a 方案对比与推荐

### 3.1 方案 A：FFI 返回结构加 `needWebView` 等标记，Dart 既有链消费

- **可行性：低；不推荐做主方案。**
- 原因（已确认）：
  1. 现有 Dart 链是「Rust 发起并等待」的反向通道（`webview_channel.rs:263-266` + `webview_bridge_listener.dart:116-123`）。若改由 FFI 返回标记，Dart 执行完 WebView 后必须把 HTML **交回 Rust 继续规则解析**——要么改 `webbookSearch/info/chapters/content` 返回结构（现为 `String`，Dart 侧多处 `jsonDecode`，如 `rust_api_discovery_cache.part.dart:804-820`、`rust_api_reader_data.part.dart:331-345`），要么新增二阶段 FFI（如 `webbookContentWithHtml`）并在 Dart 维护状态机。契约面与 Dart 改动面都大。
  2. 现有 `interceptResult` 是「载荷即整结果」的特例（`platform_bridge_service.dart:138-158` 注释明确「嵌入在更大结果中的载荷不触发」），无法承载「渲染 HTML 后再解析」的语义。
  3. 参考版本身就是在**同一个请求函数内**同步切换到 WebView（`AnalyzeUrl.kt:461-491`），方案 A 等于把这个切换搬到 Dart，偏离「语义收口到 Rust」的项目原则。

### 3.2 方案 B：Rust 遇 `webView` 选项走既有回流通道（推荐）

**可行**：通道已存在且在生产使用（正文 webJs / `@webjs` 已走 `request_and_wait`）；FFI 方法**无需新增**，只需加法式字段扩展。

**契约变更面（须先改 `docs/API_CONTRACT.md` §2.3 再实施）**
1. `WebViewRequest` 加法式字段 `headers: String`（JSON 对象字符串，`serde(default)` 空串）：逐请求请求头（书源 header + `loginHeader` + urlOption header，含 UA/Referer）。消费端：Android `loadUrl(url, headers)` + `settings.userAgentString`；Dart 回退 `loadRequest(uri, headers:)`。
2. **最终 URL 回传**（二选一，推荐 (i)）：
   - (i) 新增加法式 FFI `webviewSubmitResultWithMeta(key, result, cookiesJson, metaJson)`，`metaJson` 含 `final_url`；Android 原生信封加 `final_url` 键（旧 Dart 忽略未知键、旧 Kotlin 缺键按空处理）。
   - (ii) 首期登记偏差：`final_url = 请求 URL`。
   - 需要它的原因：参考版搜索/目录/详情的 `baseUrl = res.url`、`isRedirect = res.raw.priorResponse?.isRedirect`（`WebBook.kt:83,86`）都依赖最终 URL；我方 `web_book.rs:1853` 同样用 `fetched.final_url` 作为搜索 `base_url`。
3. 契约补记：URL 选项 `webView/webJs/webViewDelayTime` 的消费语义 + 无订阅者/桌面降级策略（SUG-01 已提，`AUDIT_20261226_RUST_CORE_COVERAGE.md:374`）。

**语义映射（URL 选项 → `WebViewRequest`）**

| `WebViewRequest` 字段 | 取值（对齐参考版） |
|---|---|
| `action` | 有 `ContentRule.sourceRegex` → `webViewGetSource`；否则 `webView` |
| `url` | `analyze_url.url()` |
| `html` | GET：空；POST：先 `send_raw` 得 `(body, final_url)`，再 `html=body, url=final_url`（对齐 `AnalyzeUrl.kt:462-481`） |
| `js` | `web_js.unwrap_or("")`（缺省由 Dart 取 `document.documentElement.outerHTML`，对齐 `BackstageWebView.getJs`） |
| `delay_time` | `web_view_delay_time` |
| `cache_first` | `false`（参考版 URL 选项路径未传 `cacheFirst`） |
| `is_rule` | `false` |
| `source_key` | **留空**：参考版 `isRule=false` → 不注入 `java/source/cache`；我方 Android 原生以「`isRule` 或 `sourceKey` 非空」判定注入（`WebViewBridge.kt:148`），传非空会多注入 |
| `cookie` | `cookies_for_url(url)`（B4 既有预填） |
| `headers`（新增） | 合并后的请求头（`strip_proxy_header` 后） |
| 超时 | `DEFAULT_WEBVIEW_TIMEOUT` = 60s（对齐 `withTimeout 60000`） |

**建议接线点**（收口到一个 helper，例如 `legado_fetcher::webview_fetch`，返回 `Option<(body, final_url)>`）：
- `rust/legado-fetcher/src/web_book.rs:1131` `fetch_page`（搜索/详情/目录/正文首页；`response_type` 分支保持在前 → 对齐「`type != null` 不走 WebView」`AnalyzeUrl.kt:433-434`）
- `web_book.rs:1268` `fetch_simple_cached`（正文分页 / `subContent`）
- `web_book.rs:1338` `fetch_toc_page_optional`（目录分页）
- `rust/legado-ffi/src/api/search.rs:1307`（单源搜索直发 `send_raw` 的另一条搜索路径）
- 后置可选项：`rust/legado-ffi/src/api/dict_api.rs:407`、`rust/legado-fetcher/src/rss/request.rs:265`（参考版同样经 `AnalyzeUrl`，但批2a 可先不动）

**实现注意点（已确认的坑）**
1. **不要放在 `send_raw`/`send_text` 内部且照旧解码**：调用方拿到响应后会 `decode_web_response(&raw.body, &raw.headers, analyze_url.charset())`（`web_book.rs:1240, 1318, 1375, 3292`、`search.rs:1329`）。WebView 返回的是已解码 Unicode 字符串，再按 meta/GBK 解码会乱码（`decode_web_response:45-61` 会读 `charset_from_html_meta`）。参考版 WebView 路径不做任何解码。建议 helper 直接返回 `String`，调用方跳过 `decode_web_response`。
2. **阻塞等待**：`request_and_wait` 是 `Condvar` 阻塞（`webview_channel.rs:220-249`）。现有正文钩子就在 `async fn` 内直接调用（`web_book.rs:2208`，先例）；新增到搜索路径（并发 32）时建议 `tokio::task::spawn_blocking` 包住等待，避免占用阻塞池（`runtime.rs:34` `max_blocking_threads=64`）。FRB 侧 `webbook_content` 等已由 `run_webbook_blocking` 包在 `spawn_blocking`（`rust/legado-ffi/src/ffi.rs:62-72, 1720-1725`），提交侧 `webview_submit_result_with_cookies` 是 FRB `wrap_normal`（`frb_generated.rs:12027-12060`），不会被阻塞池饿死（已确认生成代码）。
3. **降级策略（需裁决）**：无订阅者（server / 测试 / CLI）→ 记台账 + 回退普通 HTTP；有订阅者但返回 `[ERROR]`（桌面无 WebView）或超时 → 建议同样回退普通 HTTP 并记日志（现有 `@webjs` 即如此：`analyze_rule.rs:2069-2074` 判 `[ERROR]`/空后回退无头）。参考版在 Android 上会抛异常。建议按「回退 + 台账」并写入契约。
4. **headers 与 cookie 不重复**：现 B4 已走 CookieManager 预填；headers 传 `strip_proxy_header` 后的源头即可，避免与 Cookie jar 冲突（`web_book.rs:1149,1298,1358` 既有剔除点）。
5. **POST 分支**：参考版先 OkHttp POST 再把返回 HTML 作为 base 载入 WebView；需保留既有 `retry/followRedirects/timeout`（`analyze_request.rs:258-282`）。

**工作量估计（webView 子项）**

| 项 | 估计 |
|---|---|
| 契约更新（`API_CONTRACT.md` §2.3 + §2.17 注记） | 0.25 天 |
| Rust：helper + 4~5 处接线 + 降级 + 回归测试 | 0.5~0.75 天 |
| Dart/Android：`headers` 透传 + `final_url` 信封 + 单测 | 0.25~0.5 天 |
| 实机对拍（2~3 个 webView 书源，MuMu Test + 参考版） | 0.25 天 |
| **合计** | **1.25~1.75 天** |

### 3.3 方案 C（其它）

- **C1**：只补「规则终端 webView 调用」的载荷拦截（现有 `interceptResult`）——不覆盖 URL 选项，否。
- **C2**：Rust 侧无头渲染/自建 DOM——无法对齐真实 WebView（UA/TLS/WAF），否。
- **C3**：Dart 侧先解析 URL 选项、自行 WebView 取 HTML 再传 Rust——需改全部 Dart 调用点与契约，复杂度等同方案 A，否。

---

## 四、待裁决 / 待验证

1. **降级策略**：WebView 不可用/失败时「回退普通 HTTP + 台账」还是「按参考版报错」——建议前者，需主代理裁决并写进契约。
2. **是否本期引入 `final_url` 回传**：建议引入（搜索 `base_url`、目录/详情 `toc_final_url` 依赖，`web_book.rs:1853, 2645, 2835`）。
3. **`headers` 加法式字段**：建议引入（否则无法对齐参考版 `loadUrl(url, headerMap)` 与 `userAgentString`）。
4. **对拍书源**：仓库内**没有**含 `webView` 选项的真实书源夹具（`grep '"webView"'` 仅命中 `analyze_url.rs` 单测 `:2633,2647,3082` 与 `docs/`、`rust/DEVELOPMENT.md`）；需在 MuMu「Test测试」实例上用参考版 DB 检索（如 `book_sources.searchUrl LIKE '%webView%'`）取 2~3 个真实源做对拍（待验证）。
5. **未验证**：Android `WebView.loadUrl(url, additionalHttpHeaders)` 对 `Cookie` 头的限制（业界已知会被忽略）——本方案 Cookie 走 `CookieManager` 预填（B4 既有），不依赖该头；其余 header（Referer/UA/自定义）行为需实机确认。

---

## 五、证据索引（核心）

- 我方通道：`rust/legado-core/src/webview_channel.rs:26-69, 111-121, 220-266`；`rust/legado-ffi/src/ffi.rs:604-647`；`rust/legado-ffi/src/api/webview_api.rs:80-119`；`rust/legado-ffi/src/http_state.rs:94-115`。
- 我方生产者：`rust/legado-parser/src/analyze_rule.rs:808-837, 2033-2076`；`rust/legado-fetcher/src/web_book.rs:3484-3580`（调用点 `:2208`）；`rust/legado-js/src/host_api/platform.rs:37-179`。
- 我方 Dart：`flutter_legado/lib/src/widgets/webview_bridge_listener.dart:52-129`；`flutter_legado/lib/src/services/platform_bridge_service.dart:28-41, 138-158, 164-173, 278-384, 390-442, 456-470, 483-566, 590-610`；`flutter_legado/android/app/src/main/kotlin/io/legado/flutter/WebViewBridge.kt:129-409, 493-503`；`flutter_legado/lib/src/utils/webview_support.dart:30-34`；`flutter_legado/lib/app.dart:652`。
- 我方未消费：`rust/legado-parser/src/analyze_url.rs:239-251, 1126-1143, 1194-1199, 1837-1848`；`rust/legado-fetcher/src/web_book.rs:1131-1246`；`rust/legado-fetcher/src/analyze_request.rs:173-246`。
- 参考版：`AnalyzeUrl.kt:128-136, 150-155, 270-280, 433-540, 622-655, 729-745, 876-1050`；`BackstageWebView.kt:66-93, 100-155, 162-178, 185-284, 289-366`；`WebBook.kt:71-86, 124, 172, 210, 268, 346, 428-431`；`AnalyzeRule.kt:173-188, 245, 341, 399, 436`。
- 计划/审核依据：`docs/REFACTORING_NEXT_BATCHES_20261226.md:14, 49-63`；`docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:31, 235, 367-374`；`docs/AUDIT_20261226_SUMMARY.md:44`；`docs/API_CONTRACT.md:576, 608`（§2.3 `webviewRequestStream` / `submitWebviewResultWithCookies` 契约）。

---

批2a 先行核查子代理 ｜ 2026-12-26

---

## 六、code-review P2 登记（2026-12-26，批2a 收尾处置）

> 以下两条为 code-review 审查（带条件通过）登记的偏差与影响面校正，非本批实现引入，留待后续批处置。

1. **URL 选项 `webView` 与 `ContentRule.webJs`/`sourceRegex` 的交互偏差**：本批 `webView=true` 接线点在 fetch 层（`web_book.rs` 的 `webview_fetch` helper 及四处调用点），该层**无 ContentRule 上下文**——书源若复合配置「URL 选项 `webView=true` + 正文 `webJs`/`sourceRegex`」，请求链会先经 URL 选项走一次 WebView，随后规则层再经既有 WebView 通道执行 `webJs`/`sourceRegex`，造成**两次 WebView 执行**。上游参考版为单遍语义：`AnalyzeUrl` 处理 URL 选项时把 `jsStr`/`sourceRegex` 穿透进同一次 WebView 执行（`AnalyzeUrl.kt:433-540`）。后续批应穿透 `jsStr`/`sourceRegex` 进 `webview_fetch`，对齐上游单遍语义。
2. **搜索路径影响面校正**：「搜索路径不消费六选项」的影响面需校正——`search_single_source` 是**单源搜索 / 多源并行 / 批量流式 / 精确搜索的共用执行器**（调用点 `search.rs`：`SourceSearcher::search` :214、`search_books` :283、`precise_search` :351、`multi_source_search` :430、`run_multi_stream` :670），六选项（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy）在**搜索全模式均不生效**，并非仅多源。本批已为搜索路径补 `proxy` 伪头剔除（P1-1a，`strip_proxy_header`，防代理凭据外泄，回归测试 `test_search_single_source_strips_proxy_pseudo_header`）；六选项消费接线待后续批（`API_CONTRACT.md` §2.3 proxy 注已同步登记）。
