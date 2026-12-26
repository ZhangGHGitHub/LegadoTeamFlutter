# 步骤 5 第二轮调研报告：脚本请求选项生效（webView/dnsIp）、编码识别补齐、ajaxTestAll 统一请求路径

- 调研日期：2026-12-27（只读调研，未修改任何源码，未运行 cargo build / cargo test / flutter 命令）
- 我方项目：`D:\OH-WorkSpace\LegadoTeam\legado`（Rust 在 `rust/` 下 9 个 crate）
- 语义基准（原版）：`D:\OH-WorkSpace\LegadoTeam\legado-upstream`
- 用户可见行为基准（参考版，HapeLee legado-with-MD3）：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`
- 三项来源：批2b 未对齐项，登记于 `docs/REFACTORING_NEXT_BATCHES_20261226.md:230-232`（步骤 5 表第 7/8/9 项）；方案参考 `docs/BATCH2C_SEARCH_URL_OPTIONS_PLAN_20261226.md`
- 路径约定：下文 `network.rs` 等均指我方 `rust/` 下对应文件；上游文件以 `legado-upstream/app/src/main/java/io/legado/app/` 为根（如 `help/JsExtensions.kt`）；参考版以 `legado-with-MD3/app/src/main/java/io/legado/app/` 为根。

## 0. 结论摘要

1. **项 (7) 脚本请求 webView/dnsIp 不生效的根因已确认**：`rust/legado-js/src/host_api/network.rs:548-562` 的 `PreparedRequest` 结构体没有 `use_web_view/web_js/web_view_delay_time/dns_ip` 字段，`prepare_request`（:610-706）与 `client_for_plan`（:709-730）也不消费它们——`AnalyzeUrl` 已解析全部选项（`rust/legado-parser/src/analyze_url.rs:1157-1198`），但到脚本请求层被静默丢弃。proxy 已经由 e4e5232624 统一路径生效（network.rs:639-655）。webView 通道（`legado-core::webview_channel`）线程无关且脚本线程同步等待已有生产先例（`platform.rs:37-64` java.webView），脚本请求可复用同一通道，但须在 legado-js 内实现分支（不能调 legado-fetcher 的 `webview_fetch`，会成循环依赖）。
2. **项 (8) 编码识别缺口已确认**：JS 路径第四级探测用 encoding_rs 近似（BOM→严格 UTF-8→GB18030→lossy，network.rs:892-906），无 chardetng；主链已用 chardetng（`web_book.rs:80-100`，可测 Big5/Shift_JIS/EUC-JP/EUC-KR/GB18030/UTF-8）。繁体（Big5）、日文（Shift_JIS/EUC-JP）无声明页面在脚本请求路径乱码。chardetng 1.0.0 已在 workspace 锁文件（`rust/Cargo.lock:501-504`），legado-js 加依赖不引入新外部 crate。
3. **项 (9) ajaxTestAll 现状为串行裸 GET**：`misc_api.rs:71-113` 逐条 `client.get(url, None)`，不走 AnalyzeUrl（无 headers/选项/webView/dnsIp/timeout 派生），返回 `{url,statusCode,success}`；注册处（`quickjs_impl.rs:5030-5040`）只有 urls 一个参数。原版（`help/JsExtensions.kt:219-234`）为 `AnalyzeUrl(callTimeout=timeout) + getStrResponseAwait(isTest=true)` + `mapAsync(threadCount)` 并发 + `Array<StrResponse>`（callTime 错误码映射 -1..-7，`AnalyzeUrl.kt:557-577`）。我方自己的 `jsHelp.md:209-210` 文档已承诺原版形态，实现与文档不符。
4. 三项的 Dart↔Rust FFI 接口均无需变化；项 (9) 有 **JS 可见返回形态变化**（属书源脚本兼容性变化，非 FFI 变化），详见第 5 节。

## 1. 背景与文档依据

- `docs/REFACTORING_NEXT_BATCHES_20261226.md`：
  - :230-232 步骤 5 表登记第 7（脚本网络请求 webView/自定义 DNS/代理生效）、8（网页编码识别补齐：繁体、日文等）、9（ajaxTestAll 走统一请求路径）三项，来源均为批2b 未对齐项；
  - :66-79 批2b 章节（范围 `js network.rs` / `net client.rs`，6 个语义点 + 解码回退）；
  - :205 遗留登记：「原版不允许同时设置 dnsIp 和 proxy，我方允许两者同时生效」；
  - 背景提交 e4e5232624 已把 10 个 JS 网络入口统一改为经 `AnalyzeUrl` 地址解析（提交信息自认 webView 与自定义 DNS 仍不生效、JS 路径第四级解码为近似实现）。
- `docs/BATCH2C_SEARCH_URL_OPTIONS_PLAN_20261226.md`（docs/ 下唯一 BATCH2 开头方案文档）：:74-86 组件盘点表（`take_proxy_option`/`webview_fetch`/`send_http_raw_with_client`/`apply_body_js_option`/`serialize_webview_headers` 语义与前置条件）；§2.2 webView 三个关键问题（超时预算/取消处理/无订阅者报错）；§五 测试设计 T1-T10 与夹具模式（`WEBVIEW_TEST_LOCK`、`drain_webview_subscribers`、回环服务器、`search_loopback`）。
- `API_CONTRACT.md:11-12`：步骤5第一轮注记（dnsIp 改主流程客户端派生 `with_dns_resolver`）、批2C 注记（搜索六选项、25s 预算、无订阅者明确报错裁决、resp_code=200、baseUrl=最终 URL）。
- 2026-12-26 用户裁决（经 BATCH2C 文档与 API_CONTRACT.md:12 记录）：webView 选项在无 WebView 能力时**明确报错**、不静默回退普通 HTTP（web_book/搜索路径）；`java.webView` 显式 API 则保留旧载荷回退（`platform.rs:37-64` run_or_payload 无订阅者 → push_payload_json）。

## 2. 项 (7)：书源脚本网络请求中 webView、自定义 DNS（dnsIp）、代理选项生效

### 2.1 现状（我方，已确认）

**入口与统一路径**（e4e5232624 之后）：

- 注册层 `rust/legado-js/src/host_api/quickjs_impl.rs:2792-3084`：httpGet :2798、httpPost :2815、httpHead :2836、ajax :2862-2881、ajaxAll :2959-2973、connect :2981-3008、connectNR :3014-3041、head :3045-3059、post :3063-3081。
- 求值层 `network.rs`：`http_get_eval` :980-996、`http_post_eval` :1006-1025、`http_head_eval` :1033-1043、`ajax_with_timeout_eval` :1092-1137、`ajax_all_eval` :1240-1288、`connect_full_eval` :1309-1345、`connect_no_redirect_eval` :1364-1400、`head_full_eval` :1410-1436、`post_full_eval` :1446-1474。全部经 `parse_analyze_url`（:519-524，`AnalyzeUrl::parse_with_js` + CallbackExecutor）→ `prepare_request`（:610-706）→ `send_plan_async/blocking`（:788-808 等）→ `finalize_response`（:816-835）。

**选项消费情况**：

- `AnalyzeUrl` 解析层已支持全部选项：`rust/legado-parser/src/analyze_url.rs:1157-1173`（webView）、:1177-1178（webViewDelayTime）、:1196-1198（dnsIp，别名 resolveIp :865 附近同文件）、:1212-1245（apply_option 覆盖语义）；访问器 :1873-1899（`use_web_view()/web_js()/web_view_delay_time()/dns_ip()`）。
- `PreparedRequest`（network.rs:548-562）字段仅有：url/method/headers/body/timeout/proxy/retry/follow_redirects/charset/response_type/body_js/data_uri_bytes——**没有 use_web_view、web_js、web_view_delay_time、dns_ip**。
- `prepare_request`（:610-706）只消费：proxy（:639-655，URL 选项优先、headers `proxy` 键次之——**proxy 已生效**）、cookie jar 门控（:673，`apply_source_cookie_jar_gate` :321-332）、timeout 派生（:674-681）、data URI（:683-691）。
- `client_for_plan`（:709-730）只派生 `with_proxy` 与 no_redirect 变体，**无 dnsIp 派生**。
- `send_plan_async`（:788-808）只有 data URI 短路与 retry 循环，**无 webView 分支**。

**结论**：脚本请求（java.ajax/ajaxAll/connect/connectNR/httpGet/httpPost/httpHead/head/post）中，`proxy` 已生效；`webView`、`webJs`、`webViewDelayTime`、`dnsIp` 四个选项被 PreparedRequest 层静默丢弃——不报错、不回退提示，书源完全无感知。主链（搜索/抓取）的同类选项已由批2C/批2a 接线（`web_book.rs:1071-1182` webview_fetch_with_rules、:1195-1229 send_http_raw_with_client 消费 dns_ip），仅脚本路径缺接线。

**dnsIp 主链现状**（可复用的语义参照）：`rust/legado-fetcher/src/request_options.rs:54-58` `parse_dns_ips`（逗号分隔、非法段**静默跳过**）；:62-85 `DnsIpResolver`（**任意主机名**都映射到固定 IP，非目标主机限定）；:96-126 `send_raw_with_dns_ip`（先 proxy 派生再 dns 覆盖，派生次序对齐上游 getClient；空/非法 IP 回落普通 send_raw）。该模块位于 legado-fetcher，legado-js 不能引用（fetcher→js 单向依赖，见 `rust/legado-js/Cargo.toml:82` 与 fetcher 侧对 legado-js 的依赖）。

### 2.2 基准语义：原版（legado-upstream）

**脚本入口走统一路径**：`help/JsExtensions.kt:176-195` ajax 以 `AnalyzeUrl(source = getSource())` 构建后 `getStrResponse()`（内部 runBlocking，`model/analyzeUrl/AnalyzeUrl.kt:580-589`）取 `.body`；失败返回 `stackTraceStr`。因此原版脚本请求的 webView/dnsIp 选项与搜索/抓取路径**天然同一条代码**（`executeStrRequest`）。

**webView 分支**（`AnalyzeUrl.kt` executeStrRequest :472-578，webView 段 :482-517）：

- POST：先 `newCallStrResponse` 发普通 HTTP 预检（:488-497）；`shouldReturnRedirectBeforeWebView(followRedirects, code)` 为真（重定向且配置不跟随等，`AnalyzeUrlNetworkOptions.kt:72-75`）→ 直接返回该 HTTP 响应（:494-496），不进 WebView；否则以 `BackstageWebView(url = res.url, html = res.body, javaScript = webJs ?: jsStr, delayTime = webViewDelayTime).getStrResponse()` 穿透（预检正文以 `loadDataWithBaseURL` 载入，见下）。
- GET/HEAD：直接 `BackstageWebView`（url 载入模式，无预检）。
- `UrlOption.useWebView()`（`AnalyzeUrl.kt:926-931`）：`null/""/false/"false"` → false，**其余一律 true（包括 "0"）**。
- `BackstageWebView.kt`：`getStrResponse` :74-106 —— `withTimeout(60_000)` + `suspendCancellableCoroutine` + `runOnUI` 加载；**`javaScript == null && delayTime == 0` 时 `delayTime = 900L`**（:95-97，无 JS 无延时的默认等待）；`load` :113-147 —— `isRule` 才注入 java/source/cache 接口，html 非空走 `loadDataWithBaseURL`，否则 `loadUrl(+headers)`；`HtmlWebViewClient` :209-331 —— `onPageFinished` → setCookie + `postDelayed(EvalJsRunnable, 100L + delayTime)`（:239）；`getJs()` 缺省 `document.documentElement.outerHTML`（:426）；JS 结果重试阶梯 [200,400,600,800,1000]ms、超过 30 次 → "js执行超时"（:295-298）；`buildStrResponse` isRedirect → 302 + priorResponse（:309-328）。
- 脚本线程同步等待机制：`getStrResponse` 内 `runBlocking`（AnalyzeUrl.kt:580-589）——即原版**就是在脚本（后台）线程上同步阻塞等待 WebView**，与 java.webView 的 runBlocking 同型。
- WebView 池：`view/WebViewPool.kt:35` `CACHED_WEB_VIEW_MAX_NUM = max(threadCount/10, 5)`。

**dnsIp 与 proxy**（`AnalyzeUrl.kt` getClient :638-670 + `AnalyzeUrlNetworkOptions.kt`）：

- `validateDnsIpProxyCompatibility`（:66-70）：**proxy 与 dnsIp 互斥，同时设置抛错**（`require`，IllegalArgumentException）。
- `parseDnsIpAddresses`（:42-48）：逗号分隔，**任一段非法 IP 即抛** `IllegalArgumentException("dnsIp must contain only IPv4 or IPv6 addresses")`；`parseIpLiteral`（:126-146）只接受 IP 字面量、不接受主机名。
- `buildScopedDns`（:50-64）：**仅目标主机**解析到指定 IP，其它主机名仍走系统 DNS。
- 派生次序：`getProxyClient(proxy)` → `newBuilder().dns{...}` → `buildRequestClient`（:86-124）。

**出错表现**：dnsIp 非法/proxy+dnsIp 同设 → 请求直接抛异常（书源脚本收到 stackTraceStr 或调试页红字）；WebView 无能力/超时/JS 超时 → 60s 超时或 "js执行超时" 字符串进入 StrResponse。

### 2.3 基准语义：参考版（legado-with-MD3）不同处

- `help/JsExtensions.kt` ajax 族语义同原版（threadCount 经 cacheGateway 取值），webView/dnsIp 同样经 `AnalyzeUrl.executeStrRequest` 生效。
- executeStrRequest 的 **webView POST 分支没有 `shouldReturnRedirectBeforeWebView` 预检短路**——POST 一律先发 HTTP、随后总走 BackstageWebView 穿透。
- getClient（`AnalyzeUrl.kt:620-645`）：**无 proxy/dnsIp 互斥校验**；另有 cronet customIp 路径；dnsIp 经 `utils/StringExtensions.kt:188-194` `parseIpsFromString`——`InetAddress.getByName` **可解析主机名**、非法段**静默跳过**、全非法 → null；`dns {}` 对**全部主机名**生效（非目标主机限定）。
- `BackstageWebView.kt`：**无 900ms 默认延时**，基础等待 1000ms（:209/:343 `postDelayed(1000 + delayTime)`）；withTimeout 60s 同原版。

### 2.4 与基准差异逐条（我方 vs 原版 / vs MD3）

| # | 差异点 | 我方现状 | 原版 | MD3 |
|---|--------|---------|------|-----|
| 7-1 | 脚本请求 webView 选项 | 静默忽略（network.rs:548-562 无字段） | 生效（AnalyzeUrl.kt:482-517） | 同原版（POST 无预检短路） |
| 7-2 | 脚本请求 webJs/webViewDelayTime | 静默忽略 | 生效（AnalyzeUrl.kt:495 一带） | 生效 |
| 7-3 | 脚本请求 dnsIp | 静默忽略（client_for_plan :709-730 无派生） | 生效（AnalyzeUrl.kt:638-670） | 生效 |
| 7-4 | 脚本请求 proxy | **已生效**（network.rs:639-655） | 生效 | 生效 |
| 7-5 | dnsIp 非法值处理 | 主链静默跳过（request_options.rs:54-58）；脚本路径未接线 | 抛 IllegalArgumentException | 静默跳过（可解析主机名） |
| 7-6 | dnsIp 作用域 | 主链全主机名（DnsIpResolver :62-85） | 仅目标主机（buildScopedDns :50-64） | 全主机名 |
| 7-7 | proxy 与 dnsIp 互斥校验 | 无（REFACTORING :205 已登记遗留） | 有（validateDnsIpProxyCompatibility :66-70） | 无 |
| 7-8 | POST+webView 预检短路 | 主链有预检（web_book.rs:1088-1107，is_success 判定） | shouldReturnRedirectBeforeWebView 短路 :494-496 | 无短路，POST 总走 WebView |
| 7-9 | 无 WebView 订阅者 | 主链明确报错（web_book.rs:1082-1086，2026-12-26 裁决） | 无此概念（App 内总有 UI） | 同原版 |

注：7-5/7-6/7-7 我方主链已选择「静默跳过 + 全主机名 + 不互斥」（近似 MD3、偏离原版），且已在 REFACTORING :205 登记。脚本路径接线时**建议与主链保持一致**（内部一致性），是否补原版的互斥校验/目标主机限定属行为决策，交任务派发方裁决，本报告不代选。

### 2.5 webView 通道可行性专项核实（任务书特别核实点 1）

**已确认可行，证据链**：

1. **通道线程无关**：`rust/legado-core/src/webview_channel.rs:110-297` WebViewManager 为全局单例，std Mutex/Condvar + mpsc 广播（:265-275 subscribe、:293-296 broadcast），不依赖任何线程模型；`WebViewRequest`（:33-69）含 url/html/js/delay_time/action/source_key/cookie 等全部所需字段；`request_with_headers`（:169-175）+ `wait_result(timeout)`（:316-345，Condvar 循环 + deadline，超时自动 cancel）。
2. **脚本线程同步等待的既有生产先例**：`rust/legado-js/src/host_api/platform.rs:37-64` `run_or_payload`——`java.webView` 显式 API 在有订阅者时直接 `webview_channel::request_and_wait(req, DEFAULT_WEBVIEW_TIMEOUT)`（60s，webview_channel.rs:26）**同步阻塞 JS 线程**；无订阅者才回退载荷 JSON。即脚本（JS）线程阻塞等待 WebView 是我方已在生产使用的模式，与原版 runBlocking 同型。
3. **搜索路径怎样等待**（任务书问题）：主链 `web_book.rs:1071-1182` `webview_fetch_with_rules` 用「`request_with_headers` 入表广播取 handle → `WebViewCancelGuard`（:997-1003，Drop 即取消）→ `tokio::task::spawn_blocking(move || handle.wait_result(wait_timeout))`」的异步等待形态（:1150-1155），搜索链预算 25s（BATCH2C 文档 §2.2）；这是 async 上下文专用形态。脚本 host 函数是**同步**调用（rquickjs Function 内），应采用形态 2（直接 request_and_wait/blocking wait），不是形态 3。
4. **脚本请求能否复用同一通道**：能。legado-js 已依赖 legado-core（`rust/legado-js/Cargo.toml:7`），webview_channel 直接可用。**不能**复用 legado-fetcher 的 `webview_fetch`（legado-fetcher 依赖 legado-js，反向引用成环）——需在 network.rs 内按 webview_fetch_with_rules 的模式实现一个脚本版分支（无订阅者报错、headers 序列化剔 CookieJar 标记头、cookie 注入、delay_time、结果校验）。
5. **Dart/原生侧配套已就绪**：`flutter_legado/lib/src/widgets/webview_bridge_listener.dart:43` 并发池 5、:90-139 payload 映射与回传（异常 → `'[ERROR] $e'`）；`flutter_legado/lib/src/services/platform_bridge_service.dart:134` 总预算 60s、:804 `delayMs > 0 ? delayMs : 900`（与原版 900ms 默认一致）、:354-384 Android 原生路径（`flutter_legado/android/app/src/main/kotlin/io/legado/flutter/WebViewBridge.kt:76` BACKSTAGE_TIMEOUT_MS=15s，失败回退 Flutter WebView）；Cookie 回流按域键落库不依赖 source_key（`rust/legado-ffi/src/api/webview_api.rs:97-99` submit_webview_result_with_cookies）。
6. **原版怎样同步等待**（任务书问题）：脚本线程 `runBlocking`（AnalyzeUrl.kt:580-589 / JsExtensions.kt:229 一带）→ `BackstageWebView.getStrResponse` `withTimeout(60s)` + `suspendCancellableCoroutine` + `runOnUI` 加载 → `onPageFinished` 后 `postDelayed(100 + delayTime)` 再 eval JS（无 JS 无 delay 默认 900ms）→ JS 结果重试阶梯收结果（BackstageWebView.kt:74-106/:239/:295-298）。

### 2.6 实施方案（项 7）

改动集中在我方 Rust 两个文件（legado-js 为主，legado-net 可选下沉）：

1. **`rust/legado-js/src/host_api/network.rs`**：
   - `PreparedRequest`（:548-562）增字段：`use_web_view: bool`、`web_js: Option<String>`、`web_view_delay_time: u64`、`dns_ip: Option<String>`；
   - `prepare_request`（:610-706）从 AnalyzeUrl 访问器消费（analyze_url.rs:1873-1899）；`use_web_view` 判定沿用 `AnalyzeUrl::use_web_view()` 的解析语义（保持与主链一致）；
   - 新增脚本版 webView 分支（建议独立函数如 `webview_fetch_for_script`，模式照抄 web_book.rs:1071-1182 但同步形态）：无订阅者 → 明确报错（对齐 2026-12-26 裁决，不回退普通 HTTP）；POST → 先经既有 `send_plan_async` 预检 + 结果校验（是否加「重定向即返回」短路见 2.4 表 7-8，两基准冲突、交裁决；主链现状是 is_success 判定，建议脚本路径与主链一致）；headers 序列化比照 `serialize_webview_headers`（web_book.rs:968-979，剔 CookieJar 标记头 :974、缺 UA 补默认）；`WebViewRequest.source_key` 留空（对齐主链 :1137-1145 注释——防 Android 侧多注入 java/source/cache 接口）；cookie 用 `cookie_store::cookies_for_url`（主链同款）；等待用 `request_and_wait`/blocking `wait_result`（platform.rs:37-64 先例），预算 60s（DEFAULT_WEBVIEW_TIMEOUT）；`[ERROR]`/空结果 → 明确报错；
   - `send_plan_async`（:788-808）或各入口在发送前分派：`use_web_view` → webView 分支，否则现有 HTTP 路径。注意 webView 分支是同步阻塞，与 `send_plan_async` 的 async 形态的衔接方式（在 host 同步入口层分派、还是在 blocking 包装内）实现时定，两种都有先例；
   - `client_for_plan`（:709-730）增 dnsIp 派生：dns_ip 合法非空 → 派生自定义解析客户端。
2. **dnsIp 解析器落点（两案，建议 A）**：
   - 案 A（建议）：把 `parse_dns_ips`/`DnsIpResolver` 从 legado-fetcher 下沉到 **legado-net**（参照 `rust/legado-net/src/custom_hosts.rs:1-60` CustomHostsResolver 的 reqwest Resolve 实现模式；`LegadoClient::with_dns_resolver` 已存在，`rust/legado-net/src/client.rs:1270-1277`），fetcher 与 js 共用一份，消除双实现；
   - 案 B：legado-js 内复刻一份（改动面最小，但产生第三份 DnsIp 语义副本，与「避免双份实现」的既有注释精神相悖，analyze_url.rs:1819-1825）。
   - 语义采用主链现状（静默跳过 + 全主机名，request_options.rs:54-85）；是否改原版语义（抛错 + 目标主机限定 + proxy 互斥）交裁决。
3. **入口覆盖面**：上述接线在 `prepare_request/send_plan` 层完成后，10 个入口（ajax/ajaxAll/connect/connectNR/httpGet/httpPost/httpHead/head/post + connectFull 族）自动生效，无需逐入口改。
4. **Dart↔Rust 接口**：无 FFI 变化（通道、payload、回传接口全部复用现有；详见第 5 节）。

### 2.7 测试计划（项 7）

- **单元测试**（`rust/legado-js/tests/`，模式照 `java_ajax_analyze_url.rs`：`production_engine()` + `current_source::with_current_source_tag` + 本地回环 `std::TcpListener` 服务器）：
  1. `java.ajax("http://x.invalid/page,{\"dnsIp\":\"127.0.0.1\"}")` → 请求落到回环服务器（改前 DNS Err、改后成功）——判别性用例；
  2. dnsIp 非法段（`"bad"`）→ 静默跳过回落系统 DNS（主链语义）；
  3. `java.ajax(..., {"webView":true})` 无订阅者 → 明确报错文案（不回退普通 HTTP 判别：回环服务器不应收到请求）；
  4. webView 有订阅者（WEBVIEW_TEST_LOCK + drain_webview_subscribers + 手动 submit）→ 返回 WebView 结果、headers 不含 CookieJar 标记头、source_key 留空（Android 注入面判别）；
  5. proxy + dnsIp 组合 → 派生次序（先代理后 DNS，P3-8 同款回环判别）；
  6. ajaxAll 批量 + dnsIp 组合保序。
- **测试书源**（`scripts/booksource_test_site/`）：现有 `sources/qa_webview.json`、`qa_dnsip.json` 只测主链（searchUrl 选项）——需**新增脚本路径版**（`java.ajax` 带 `,{json}` webView/dnsIp 选项），或扩展现有书源加脚本段；`test_site_server.py` 可能需新增 dnsIp 判别端点（如 `/dnsip/target`）。夹具模式沿用 BATCH2C §五。
- 回归：`rust/legado-js/tests/host_api_array_arg.rs`、`java_ajax_call_timeout.rs` 等既有套不受影响（PreparedRequest 加字段为加法）。

### 2.8 风险与不确定点（项 7）

1. **两基准冲突未裁决项**：POST+webView 预检短路语义（原版有/MD3 无）、dnsIp 非法值处理（原版抛错/MD3 静默）、proxy 互斥（原版有/MD3 无）——本报告按「与主链一致」给建议，最终行为需任务派发方确认。
2. **同步阻塞占线程**：脚本 webView 分支阻塞 JS 线程最长 60s——java.webView 已是此模式（有先例），但 ajax 族脚本一次调多个 webView URL 时阻塞时间叠加；原版 mapAsync 并发在 MD3/原版语义下 ajaxAll 场景可能多个 WebView 请求并发排队（Dart 侧池 5 + FIFO，webview_bridge_listener.dart:43/:66-88）。**串行阻塞是我方现状形态，可接受但与原版并发度不同**——已登记为差异，非缺陷。
3. **`useWebView` 的 "0"→true 怪语义**：原版 `UrlOption.useWebView()`（:926-931）把 "0" 当 true；我方 `AnalyzeUrl::use_web_view()` 判定是否一致**未确认**（未逐行核对 analyze_url.rs 对应函数——实施时须比对，避免脚本传 `webView:0` 行为分叉）。
4. Android 原生 WebView 15s 超时 + Flutter 回退的总预算 60s 与脚本侧等待预算的叠乘关系（platform_bridge_service.dart:354-365 注释已说明），实测需覆盖慢加载场景。
5. 桌面/服务端（无 WebView 订阅者）书源脚本将开始收到明确报错——这是裁决要求的正确行为，但对存量书源属可见行为变化。

## 3. 项 (8)：网页编码识别补齐（繁体、日文等无声明编码页面）

### 3.1 现状（我方，已确认）

- JS 路径四级解码骨架已对齐：`network.rs:865-883` `decode_web_response`（显式 charset → Content-Type → HTML meta → 统计探测回退），由 `build_pool_client_with`（:373-397）经 legado-net `ResponseDecoder` 钩子（`rust/legado-net/src/client.rs:102-132`、:1430-1434 collect_response）安装在文本收集路径；raw 路径（connect 族）在 `finalize_response`（:816-835）显式调用。
- **第四级实现是缺口**：`network.rs:892-906` `decode_detected_or_lossy` 仅做「BOM → 严格 UTF-8 → GB18030 无损试解码 → lossy UTF-8」，**无 chardetng 统计探测**。繁体 Big5、日文 Shift_JIS/EUC-JP、韩文 EUC-KR 的无声明页面会走 GB18030 误判或 lossy UTF-8 → 乱码。
- 次要差异：未知声明标签处理——`decode_with_label`（:885-889）未知标签 → None → **继续下一级候选**（如 meta 声明未知编码时会再试探测）；主链 `web_book.rs:45-61` 前三级经 `AnalyzeUrl::decode_response_bytes`（analyze_url.rs:1826-1834），未知标签回 **UTF-8 lossy、不回退探测**。两条我方路径自身也不一致。
- e4e5232624 提交信息与测试书源 `scripts/booksource_test_site/sources/qa_js_api.json` 的 bookSourceComment 均已自认此边界（「脚本路径的第四级解码实现与主流程不同（encoding_rs 试解码近似 chardetng 统计探测）……若出现差异请如实记录」）。
- **主链已达标**：`web_book.rs:12`（`use chardetng::{EncodingDetector, Iso2022JpDetection, Utf8Detection}`）、:80-100 `decode_detected_or_lossy`（BOM → `guess(None, Utf8Detection::Allow)`（Iso2022Jp Deny）→ 探测为 UTF_8 则 lossy、否则无损解码、失败回 lossy）；抓取链与搜索链共用（:40-44 注释）。RSS 亦走同一入口（`rust/legado-fetcher/src/rss/request.rs:237/:276` 注释与调用）。

### 3.2 基准语义：原版（legado-upstream）

**解码链**（`utils/OkHttpUtils.kt` ResponseBody.text :80-96）：
1. `Utf8BomUtils.removeUTF8BOM`（`utils/Utf8BomUtils.kt:7-17`：首 3 字节 EF BB BF → 从第 3 字节起解码，**先剥 BOM 再按任何声明编码解码**）；
2. 显式 encode（AnalyzeUrl charset 选项）；
3. Content-Type charset；
4. `EncodingDetect.getHtmlEncode`；
5. `String(bytes, Charset.forName(...))`——**未知 charset 抛异常**；
6. 全部无果 → getEncode 探测。

**探测实现**（`utils/EncodingDetect.kt` + `lib/icu4j/CharsetDetector.java`）：
- `getHtmlEncode`（EncodingDetect.kt:18-53）：`<head>` 内字节搜索/正则回退 → Jsoup 解析 → meta charset 属性 / http-equiv content-type → 无果转 `getEncode`；
- `getEncode`（:55-58）：`CharsetDetector().setText(bytes).detect()?.name ?: "UTF-8"`；
- ICU4J CharsetDetector：`detect` :172-184（单结果）、`detectAll` :200-222（按置信度排序）、缓冲区 `kBufSize = 8000`（:114）；
- **默认可识别编码清单**（`ALL_CS_RECOGNIZERS` :477-517，默认启用）：UTF-8、UTF-16BE/LE、UTF-32BE/LE、Shift_JIS（sjis）、ISO-2022-JP、ISO-2022-CN、ISO-2022-KR、GB18030、EUC-JP、EUC-KR、**Big5**、ISO-8859-1/-2/-5(俄)/-6(阿)/-7(希)/-8(I,he)/-9(土)、windows-1251、windows-1256、KOI8-R；IBM420/424（阿拉伯扩展）默认禁用。

**对照我方 chardetng 1.0.0 的能力**（源码 `~/.cargo/registry/src/.../chardetng-1.0.0/src/lib.rs`，可探测：UTF-8、**Big5**、GB18030(GBK)、**EUC-JP**、**SHIFT_JIS**、**EUC-KR**、windows-1252；ISO-2022-JP 可配置但我方主链 Deny）：

| 编码 | 原版 ICU4J | 我方主链 chardetng | 我方 JS 路径现状 |
|------|-----------|-------------------|-----------------|
| UTF-8 | 可 | 可 | 可（严格 UTF-8） |
| Big5（繁体） | 可 | **可** | **不可（缺口）** |
| GB18030/GBK | 可 | 可 | 可（GB18030 试解码） |
| Shift_JIS / EUC-JP（日文） | 可 | **可** | **不可（缺口）** |
| EUC-KR（韩文） | 可 | 可 | 不可 |
| ISO-2022-JP | 可（默认启用） | 可配置（主链 Deny） | 不可 |
| UTF-16/UTF-32 | 可 | 不可 | 不可 |
| ISO-2022-CN/KR、8859 系、windows-1251/1256、KOI8-R | 可 | 不可 | 不可 |

即：**任务书要求的「繁体、日文」两项，chardetng 均覆盖**；与原版的能力差距在 UTF-16/32、ISO-2022-CN/KR、欧洲语系 8859/CP125x（chardetng 只有 windows-1252）——这些属超出本项范围的次级差距，是否补齐建议另行评估（原版 8859 系列在中文书源场景出现率极低）。

### 3.3 基准语义：参考版（legado-with-MD3）

`EncodingDetect.kt`、`OkHttpUtils.kt` text 链、`StrResponse` 与原版**一致**（已比对）；无独立差异。此项两基准无冲突。

### 3.4 与基准差异逐条（我方 vs 原版/MD3）

| # | 差异点 | 我方 | 原版/MD3 |
|---|--------|------|----------|
| 8-1 | JS 路径第四级探测 | encoding_rs 近似（network.rs:892-906），Big5/日文/韩文不可测 | ICU4J 全清单可测（CharsetDetector.java:477-517） |
| 8-2 | 主链第四级 | chardetng（web_book.rs:80-100）——已达标 | ICU4J（能力面窄于原版，见 3.2 表） |
| 8-3 | 未知声明标签 | JS 路径继续下一级候选（network.rs:885-889）；主链回 UTF-8 lossy（analyze_url.rs:1826-1834）——我方两条路径自身不一致 | 抛异常（OkHttpUtils.kt:80-96 + Charset.forName） |
| 8-4 | BOM 处理时机 | 仅第四级探测回退内处理 BOM（network.rs:892 一带 / web_book.rs:80 一带）；前三级按声明解码不剥 BOM（analyze_url.rs:1826-1834 已核实无 BOM 剥离） | 先剥 BOM 再按任何声明解码（Utf8BomUtils.kt:7-17） |
| 8-5 | 探测缓冲 | chardetng 全量/自适应 | ICU4J kBufSize=8000（CharsetDetector.java:114） |

### 3.5 实施方案（项 8）

1. **核心改动**：`rust/legado-js/Cargo.toml` 增 `chardetng = "1.0"`（1.0.0 已在 `rust/Cargo.lock:501-504`，legado-fetcher/legado-book 已用——不新增外部 crate、无供应链增量）；`network.rs:892-906` `decode_detected_or_lossy` 改为与 `web_book.rs:80-100` 同语义（BOM → `chardetng guess(None, Utf8Detection::Allow)`（Iso2022Jp Deny，与主链一致）→ 探测 UTF_8 → lossy、否则无损解码、失败回 lossy）。
2. **消除双实现的可选重构**（建议但非必须）：把 `web_book.rs:45-100` 的 `decode_web_response`/`decode_detected_or_lossy`/meta 提取族下沉到共享 crate（legado-net 已有 ResponseDecoder 抽象 :102-132，是自然落点；或 legado-core），fetcher 与 js 同源引用——彻底杜绝两个解码面再分叉（qa_js_api.json bookSourceComment 记录的正是这一分叉风险）。改动面涉及 web_book.rs、network.rs、legado-net/legado-core 三处，属结构重构；若求稳可先做第 1 步的 JS 侧对齐（改动最小、当轮见效），重构另批。
3. **8-3/8-4 次级差异**：未知标签处理建议维持我方现状（两条路径都不抛错、lossy 兜底——比原版抛异常对用户更友好），但把「JS 路径继续探测 / 主链 lossy」的不一致收敛为一种（建议都收敛为「未知标签 → 继续第四级探测」或「→ UTF-8 lossy」，与主链裁决记录对齐）；BOM 时机差异（8-4）影响极小（BOM 字符残留），可不在本轮处理，登记即可。**均未确认我方是否有历史裁决记录**——实施前查 docs/ 相关批次文档。
4. **Dart↔Rust 接口**：无。

### 3.6 测试计划（项 8）

- **单元测试**（`rust/legado-js/tests/java_ajax_analyze_url.rs` 回环服务器扩展）：新增无声明编码端点——Big5（`encoding_rs::BIG5.encode`）、Shift_JIS、EUC-JP、EUC-KR 页面（无 meta、无 Content-Type charset），断言 `java.ajax` 解码后中文/日文/韩文文本正确。判别性：改前这些页面走 GB18030 试解码/lossy 出乱码、改后正确。另加「声明未知标签（如 charset=foo）」用例钉死收敛后的行为。
- **测试网站**：`scripts/booksource_test_site/test_site_server.py` 现无 Big5/日文端点（现有编码端点仅 utf8/gbk/gbk-bare，见 `/search/*` 与 `/jsapi/gbk-text`）——新增 `/jsapi/big5-text`、`/jsapi/shiftjis-text`（无声明）；`sources/qa_js_api.json` 或新增 `qa_encoding.json` 书源用 `java.ajax` 拉取并断言解码正确。
- 主链既有 chardetng 测试（web_book 侧）不动；若做 3.5-2 重构，把主链解码测试随共享函数迁移。

### 3.7 风险与不确定点（项 8）

1. chardetng 对短页面/低置信度文本可能误判（如把 Big5 误判为 GB18030 或反之）——主链已承担同样风险且运行良好，JS 路径对齐后风险面等同主链，可接受；测试用真实长文本片段而非短句。
2. 「未知标签」与「BOM」两次级差异的行为选择涉及既有裁决考古，未确认是否有记录（见 3.5-3），实施前须查。
3. 若选 3.5-2 共享下沉重构，legado-net 当前无 encoding_rs/chardetng 依赖（`rust/legado-net/Cargo.toml` 已核实无二者），加依赖属净新增（但均在 workspace lock 内）。

## 4. 项 (9)：书源调试接口 ajaxTestAll 改为走统一请求路径

### 4.1 现状（我方，已确认）

- 注册：`rust/legado-js/src/host_api/quickjs_impl.rs:5030-5040`——`java.ajaxTestAll` 仅一个参数 `urls: LooseStrList`（`quickjs_impl.rs:101-122` 宽松收敛：JS 数组逐项 ToString 转 JSON 数组文本）→ 调 `misc_api::ajax_test_all`。
- 实现：`rust/legado-js/src/host_api/misc_api.rs:71-113`——串行 for 循环；`shared_client_for_url` + `client.get(url, None)` 裸 GET；**不走 AnalyzeUrl**（无 URL 模板求值、无 headers、无 `,{json}` 选项、无 timeout/webView/dnsIp/proxy、无重试、无解码链——`client.get` 返回的即最终文本）；返回 JSON 数组 `{url, statusCode, success:(200..400)}`，失败 statusCode 0。
- 既有测试钉死现状：`rust/legado-js/tests/host_api_array_arg.rs:114-131`（`ajaxTestAll([1,false])` → url "1"/"false"、statusCode 0——注释明言「不发起真实请求」因非法 URL 失败）；能力巡检 `rust/legado-ffi/tests/capability_sweep.rs:70/:377` 仅记录调用、返回 `[]`，不受影响。
- **文档与实现不符**：`rust/assets/web/help/md/jsHelp.md:209-210`（`flutter_legado/assets` 同路径副本一致）写明 `ajaxTestAll(urlList, timeout, skipRateLimit=false): Array<StrResponse>` 与 callTime 错误码语义——我方实现无 timeout 参数、返回形态亦非 StrResponse。

### 4.2 基准语义：原版（legado-upstream）

- 签名（`help/JsExtensions.kt:219-234`，本轮已重读原文确认）：`ajaxTestAll(urlList: Array<String>, timeout: Int): Array<StrResponse>` 与 `ajaxTestAll(urlList, timeout: Int, skipRateLimit: Boolean): Array<StrResponse>` 两个重载（**timeout 为必传位置参数，无默认值**）。
- 实现：`runBlocking(context)` + `urlList.asFlow().mapAsync(AppConfig.threadCount)`——**并发**；每条 `AnalyzeUrl(url, source = getSource(), callTimeout = timeout.toLong())` + `getStrResponseAwait(isTest = true, skipRateLimit)`（AnalyzeUrl.kt:454-470）。
- 即走完整统一路径：URL 模板/选项/webView/dnsIp/proxy/retry/解码四级全部生效（与 ajax 同一条 `executeStrRequest`），仅 `isTest = true` 改变出错表现。
- **isTest 出错表现**（AnalyzeUrl.kt:557-577）：成功时 StrResponse.callTime = 耗时 ms；失败时 callTime 为错误码：SocketTimeoutException → **-2**、UnknownHostException → **-3**、ConnectException → **-4**、SocketException → **-5**、SSLException → **-6**、InterruptedIOException（含 timeout）→ **-1**（非 timeout 情形 -7）、其它 → **-7**。
- `StrResponse`（model/.../StrResponse）：字段 raw/body/errorBody/callTime；`constructor(url, body)` 造 200；`url()` = networkResponse ?: request.url。JS 侧经 LiveConnect 可访问 body/callTime 等。
- 文档基准：jsHelp.md:209-210 与实现一致（我方文档抄自上游）。

### 4.3 基准语义：参考版（legado-with-MD3）

与原版一致：`AnalyzeUrl + getStrResponseAwait(isTest=true)` + 并发（threadCount 经 cacheGateway）+ `Array<StrResponse>` + 同一错误码映射。两基准无冲突。

### 4.4 与基准差异逐条

| # | 差异点 | 我方现状 | 原版/MD3 |
|---|--------|---------|----------|
| 9-1 | 请求路径 | 裸 GET（misc_api.rs:88-101），不经 AnalyzeUrl | 完整 AnalyzeUrl 路径（isTest=true） |
| 9-2 | 参数 | 仅 urls | urlList + timeout（必传）+ skipRateLimit=false |
| 9-3 | 并发 | 串行 for | mapAsync(threadCount) 并发 |
| 9-4 | 返回形态 | `{url, statusCode, success}` | `Array<StrResponse>`（body/callTime/…） |
| 9-5 | 失败语义 | statusCode 0、无错误分类 | callTime 错误码 -1..-7 分类 |
| 9-6 | URL 选项/webView/dnsIp/proxy/headers | 全部不支持 | 全部生效（与 ajax 同路径） |
| 9-7 | timeout 语义 | 无 | callTimeout=timeout 派生请求超时 |

### 4.5 实施方案（项 9）

1. **注册层** `quickjs_impl.rs:5030-5040`：增 `timeout` 参数（建议签名 `ajaxTestAll(urls, timeoutMs)`，缺省值需定——原版无默认、Rhino 靠重载；我方单函数可用 `Option<u64>`，缺省建议对齐 ajax 族的 30s 默认（network.rs:21 DEFAULT_TIMEOUT_MS）或原版调用方常传值，实施时定并写入 jsHelp 更新说明）。`skipRateLimit` 参数我方无限流器，可先不加（登记差异）。
2. **实现层** `misc_api.rs:71-113` 重写：逐条（并发骨架复用 `ajax_all_eval` 的 `futures::stream::iter(...).buffered(AJAX_ALL_CONCURRENCY)` 保序模式，network.rs:1240-1288；并发度维持我方 4——原版 threadCount 语义我方无对应配置，登记差异）：
   - 经 `parse_analyze_url`（network.rs:519-524）解析（含 `,{json}` 选项、模板求值、timeout 派生——`call_timeout_ms` 传注册参数）；
   - 复用 `prepare_request`/`send_plan_blocking`/`finalize_response` 全家（即项 7 接线后 webView/dnsIp 也自动生效——**项 9 依赖项 7 先行或同批**）；
   - 成功：`{url, body, callTime: 耗时ms, statusCode?}`——形态取向见下条；
   - 失败：错误分类映射到 callTime 错误码。我方 `LegadoError` 变体（Timeout/Network/Internal 等，`rust/legado-core`）与 Java 异常类型不一一对应，只能**近似映射**（建议：Timeout→-2、DNS 类→-3、连接拒绝类→-4、TLS 类→-6、其它→-7；-1 中断类视我方是否有取消语义再定）——映射表为近似实现，须在代码注释与 jsHelp 中声明（这是与原版的固有差异，无法完全消除，因为原版依赖 JVM 异常类型）。
3. **返回形态决策点（交任务派发方/用户）**：
   - 案 A（对齐文档与原版）：返回 `Array<StrResponse>` 形态 JS 对象（url/body/callTime，可选 statusCode）——与 jsHelp.md:209-210 承诺一致；
   - 案 B（保持现状形态、仅补能力）：`{url, statusCode, success, callTime?, error?}`——兼容存量书源脚本。
   - 我方 `connect` 族现状返回 snake_case `{status_code, body, headers, url}`（network.rs:61-71 HttpResponse + :1297 注释），与原版 StrResponse 字段命名已有差异先例；若选案 A 建议顺带定 ajaxTestAll 用 camelCase（对齐 jsHelp 文档 promise 的 callTime/StrResponse 命名）。**存量影响**：现有测试 `host_api_array_arg.rs:114-131` 断言 `"url":"1"`/statusCode 0——案 A 下需改断言。
4. **Dart↔Rust 接口**：无 FFI 变化（纯 JS 引擎内改动）；JS 可见返回形态变化按第 3 条决策。

### 4.6 测试计划（项 9）

- **单元测试**（`rust/legado-js/tests/`，回环服务器模式同 java_ajax_analyze_url.rs）：
  1. 混合 URL 列表（正常/超时/非法域名/连接拒绝/404）→ 断言每条 callTime 错误码映射与成功项 callTime>0；
  2. `,{json}` 选项生效（如 `,{\"retry\":1}` / headers）判别走统一路径；
  3. timeout 参数生效（慢服务器 `/slow/2` 端点 + 小 timeout → 错误码）；
  4. 保序：返回数组顺序与入参一致（buffered 模式判别）；
  5. 数组元素宽松收敛（`[1,false]`）行为按新形态更新 `host_api_array_arg.rs:114-131`；
  6. 与项 7 联动：`ajaxTestAll([\"...,{\\\"dnsIp\\\":\\\"127.0.0.1\\\"}\"])` 判别统一路径贯通。
- **测试书源**：新增 `sources/qa_ajaxtestall.json`（脚本调试入口调 `java.ajaxTestAll` 混合列表）；`test_site_server.py` 已有 `/flaky/*`、`/slow/<秒>` 端点可复用，非法域名/连接拒绝用不可解析域与关闭端口构造，无需新端点。

### 4.7 风险与不确定点（项 9）

1. **返回形态变化属用户可见行为变化**（案 A 时）：按 `{url,statusCode,success}` 写的存量书源脚本会破——需用户裁决与公告；案 B 无破环但不对齐文档。
2. 错误码映射是近似（无 JVM 异常类型），同一失败在不同网络环境下可能落入相邻错误码——测试断言应针对映射表而非精确码。
3. timeout 缺省值原版无默认（必传）——我方 JS 单函数需定缺省，行为与原版重载语义不完全等价，登记差异。
4. 依赖项 7 先完成（否则 ajaxTestAll 走统一路径也不含 webView/dnsIp）——两项目建议同批实施、项 7 在前。
5. 并发度 4（我方 AJAX_ALL_CONCURRENCY，network.rs:24）vs 原版 threadCount（默认值未核，AppConfig 配置项）——性能语义差异登记，非缺陷。

## 5. Dart↔Rust 对外接口变化清单（任务书单列项）

- **项 (7)**：无 FFI/通道接口变化。`webview_channel::WebViewRequest` 字段、`submit_webview_result_with_cookies/with_meta`（webview_api.rs:97-99/:181）、Dart 侧 payload 协议全部复用；唯一涉及是 legado-js 内部新增对 `legado_core::webview_channel` 的调用点（platform.rs 已在用，Cargo.toml:7 已依赖）。若 dnsIp resolver 下沉 legado-net（2.6 案 A），属 Rust crate 间内部 API 加法，非 Dart↔Rust。
- **项 (8)**：无。
- **项 (9)**：无 FFI 变化；**JS 可见 API 变化**——`java.ajaxTestAll` 参数（增 timeout）与返回形态（视案 A/B），影响书源脚本与既有测试断言，不影响 Dart/Rust 边界。
- 结论：三项均不需要改 `rust/legado-ffi` 导出面、Dart platform channel 协议或 FFI 绑定生成。

## 6. scripts/booksource_test_site 现状与缺口

- 现状：`test_site_server.py` 提供 `/`、`/sources.json`、`/qa/*`、`/search/utf8|gbk|gbk-bare|bodyjs`、`/book/1.html|/book/2.html`、`/toc/*`、`/webjs/search|book1`、`/flaky/*`、`/echo/json`、`/jsapi/gbk-text`（GBK 无声明）、`/jsapi/flaky-text`、`/jsapi/echo`、`/slow/<秒>`；书源模板 11 个（`gen_book_sources.py` 生成，占位符 `__HOST__/__PORT__`）。
- 缺口（本轮三项对应）：
  1. 无 Big5/日文（Shift_JIS/EUC-JP）无声明编码端点（项 8）——建议新增 `/jsapi/big5-text`、`/jsapi/shiftjis-text`；
  2. `qa_webview.json`/`qa_dnsip.json` 只测主链 searchUrl 选项，无脚本路径（`java.ajax` + `,{json}`）版本（项 7）——建议新增脚本路径书源；
  3. 无 `java.ajaxTestAll` 测试书源（项 9）——建议新增 `qa_ajaxtestall.json`（复用 `/flaky/*`、`/slow/*` 与非法域构造）。

## 7. 未确认清单

1. `AnalyzeUrl::use_web_view()` 对 `"0"` 的判定是否与原版 `UrlOption.useWebView()`（"0"→true）一致——未逐行核对 `rust/legado-parser/src/analyze_url.rs` 对应函数（原因：本轮取证时间盒所限，实施项 7 时须先比对）。
2. 「未知声明标签」「BOM 剥离时机」两个次级差异是否已有历史裁决记录（docs/ 各批次文档未逐一翻检）——原因：文档量大，仅核对了 REFACTORING_NEXT_BATCHES 与 BATCH2C；实施前建议补查。
3. 原版 `AppConfig.threadCount` 默认值——未核对（原因：与本轮三项的行为对齐无直接冲突，仅影响并发度差异登记的精确度）。
4. 原版 `getStrResponseAwait` 的 skipRateLimit 在 isTest=true 下的完整交互（限流器在调试接口是否旁路）——未逐行核对（原因：我方无限流器，仅影响差异登记表述）。

---

（调研子代理）
2026-12-27
