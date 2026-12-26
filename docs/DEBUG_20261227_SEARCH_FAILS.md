# 2.0.523 实机验收三项搜索 FAIL 排查报告

- 日期：2026-12-27
- 仓库：`D:\OH-WorkSpace\LegadoTeam\legado`（master，HEAD `0b1b2b4352`）
- 对象：验收报告 `docs/DEVICE_ACCEPTANCE_20261227_2.0.523.md` §4.5 / §4.8 / §4.11 三项 FAIL
- 方法（第一轮）：本地测试网站（端口 28931）+ 临时诊断复现程序（链接应用真实库函数）逐环节二分；未修改任何应用源码
- 方法（第二轮，2026-12-27，经用户允许操作设备）：MuMu「Test测试」实例实机复现 + 探针服务器（端口 18932）交叉验证——书源调试 4 轮（真实页 1、探针页 3）+ 普通搜索 1 轮，同步采集 logcat、测试站/探针服务器日志、UI 无障碍树快照；应用源码仍零改动、未构建安装包（详见 §4.5–§4.9）
- 结论速览：

| # | 验收项 | 根本原因 | 归属 | 把握 | 电脑复现 |
|---|--------|----------|------|------|----------|
| 1 | §4.5 bodyJs加工 | 测试页标记共 3 处且首处在书名之前；书源 bodyJs 用 `String.replace(字符串,字符串)` 只替换**首处** → 被换掉的是说明段，书名两处原样保留 | **测试书源/测试页问题**（应用执行链路完全正常） | 100%（已确认） | 是（症状逐字节吻合） |
| 2 | §4.11 脚本请求一致性 | 测试书源模板 `ruleBookInfo.name/author` 的 JS 代码末尾**缺一个闭单引号**（笔误，自模板创建提交即存在）→ QuickJS 语法错误 → 错误被规则引擎吞掉 → 规则从未执行、请求从未发出、字段为空且无日志 | **测试书源问题**（应用行为正确；吞错无日志属可发现性改进点） | 100%（已确认） | 是（含设备症状全量复现） |
| 3 | §4.8 WebView脚本页 | **应用代码中的两处错误（修复阶段实测确认，见下方修订说明）**：① `WebViewBridge.kt` 中表示「已销毁」的字段在每次开始加载时被置为 true 且没有重置，「页面加载完成」的处理一开始就检查它并直接返回，后续步骤从未执行；② 该处理代码写在 `WebView().apply {}` 作用域内，对 `handler` 的引用被解析成 `WebView.getHandler()`（不显示在屏幕上的 WebView 返回 null），修掉①之后执行到这里会空指针崩溃。此外原生超时 60 秒长于搜索等待的 25 秒，备用方案来不及接手 | **应用问题**，与设备和环境无关；测试书源不是原因 | 100%（设备实测 + 反编译字节码确认） | 电脑侧是；设备侧是（5 轮复现 + 探针实验；修复后验证通过） |

> **修订说明（修复阶段，2026-12-27）**：第二轮设备排查曾认为「在 MuMu 环境下，`onPageFinished` 回调没有在应用一侧生效」。**这个判断已被修复阶段的实测推翻。** 修复时在回调入口增加日志，发现回调其实正常送达；真正的原因是上面表格第 3 行写明的两处应用代码错误，它们在所有设备上都会出现，并非模拟器特有。本报告 §4.5–§4.9 保留为排查过程的记录，其中关于「回调未递送」「可能为 MuMu 特有」的表述以本修订说明为准。
>
> 修复内容见提交 `f791dc8ffb`：在每次开始加载后重置「已销毁」字段；把 `handler` 的引用明确限定为 `WebViewBridge` 自己的成员；增加定期检查页面是否加载完成的备用判断；把原生超时由 60 秒缩短到 15 秒，让备用方案能在搜索的等待时间内接手；在关键步骤增加日志。
>
> 修复后在设备上验证：用「WebView脚本页」书源搜索，返回 2 本书，全程约 2.1 秒，走的是原生主路径（完成信号由系统回调先到达，备用判断没有被触发）。
>
> 仍需留意的事项：① 备用的「定期检查」分支在模拟器上没有被实际触发过，因为系统回调始终正常送达，它目前只有代码层面的保证；② 书源规则里直接使用网页脚本时，等待上限是 10 秒，比原生的 15 秒超时短，这条路径上一旦原生方式失败，备用方案仍然来不及接手（修复之前同样如此），需要另外调整；③ 处理验证页面的通道里存在同样的 `handler` 引用问题，已另行修正。
>
> 证据与工具的存放位置：排查过程的日志和辅助脚本已归档到 `docs/evidence/debug_20261227_search_fails/`。排查时使用的临时复现程序没有保留在版本库中，它的做法在 §1 中有说明，可以据此重新编写。下文各处提到的 `.debug_20261227/` 目录是排查时的临时位置，对应文件现在都在上述归档目录中。

第 1、2 项**不是应用代码缺陷**（修复动作落在测试书源/测试页侧，两个测试书源已在提交 `fc8d01edc0` 中修正）；第 3 项是**应用代码缺陷**，与设备环境无关，已在提交 `f791dc8ffb` 中修复并在设备上验证通过。第二轮排查对第 3 项原因的判断不够准确，准确的原因见上方的修订说明。

---

## 1. 排查环境与方法

- 测试网站：`scripts/booksource_test_site/test_site_server.py --port 28931 --bind 127.0.0.1`（日志 `.debug_20261227/site.log`）；书源由既有生成脚本产出到 `.debug_20261227/sources_28931/`（仅替换 host/port，规则原文与模板一致）。
- 复现程序：**新增** `rust/legado-ffi/examples/dbg_qa_repro.rs`（cargo example，是唯一能在不改动既有源码的前提下链接应用库函数的方式）。环节：`all` / `a` / `aord` / `afetch` / `b` / `b5` / `b5n` / `c`。
- 运行命令（Git Bash，`rust/` 目录）：
  `CARGO_HTTP_PROXY="" cargo run -p legado-ffi --example dbg_qa_repro --features quickjs -j 4 -- "D:/OH-WorkSpace/LegadoTeam/legado/.debug_20261227/sources_28931" "http://127.0.0.1:28931" <环节>`
- 证据日志：`.debug_20261227/repro_run1.log`（A/B/C 全量）、`repro_b5.log`（规则上下文探针 P1-P10）、`repro_aord.log`（顺序/路径二分 A6-A9）、`repro_afetch.log`（fetch_page 二分 B1-B6）；辅助脚本 `offset_check.py`（字节级规则分析）、`scan_rules.py`（11 模板 JS 闭合性扫描）。

---

## 2. 问题 1：书源「bodyJs加工」搜索级 bodyJs「未生效」（验收 §4.5）

### 2.1 症状

搜索 QA 返回 2 本，书名仍 `QA-BODY-MARK测试书一/二`，预期 `QA-BODYJS-OK测试书一/二`。验收报告推断「选项分离生效但字段未承接」，并援引书源注释「仍显示 QA-BODY-MARK 说明 bodyJs 未执行」。

### 2.2 排查过程（逐环节）

**第一轮（repro_run1.log，环节 a）**——按 search 链路逐环节手工复现：

| 探针 | 内容 | 结果 |
|------|------|------|
| A1 | `build_search_url_with_setup` 直调（生产 JS 路径） | `body_js()=Some("result.replace('QA-BODY-MARK','QA-BODYJS-OK')")`，url/rule_url 正确 |
| A2 | `AnalyzeUrl::new` 字面路径对照 | 同上 Some |
| A3 | 真实 HTTP → `decode_web_response` → `apply_body_js_option` | 正文含标记，apply 后出现 QA-BODYJS-OK（有变化） |
| A4 | `eval_body_js`（假正文，单处标记） | 替换成功 |
| A5 | 完整 `webbook_search`（设备调试同款入口） | **Ok 但书名仍 QA-BODY-MARK**（elements=2） |

**第二轮（repro_aord.log，环节 aord）**——排除顺序/状态/包装层：

- A6 `webbook_search` 进程内**首发**（无任何前置引擎调用）：仍失败 → 排除「引擎缓存污染/调用顺序」。
- A7 `real_fetcher().search()` trait 直调（绕过 FFI 包装层 `begin_book_flow`/orchestrator 检查/JSON 往返）：仍失败 → 问题在 trait search 内部或其构造物。
- A8 手动构造同款 au + `apply_body_js_option` ×3：全部替换成功 → 排除「body_js 引擎复用退化」。
- A9 二跑 `webbook_search`：仍失败 → 确定性，非竞态。

**第三轮（repro_afetch.log，环节 afetch）**——用 `fetch_url`（`rust/legado-fetcher/src/web_book.rs:1398-1404`，`fetch_page` 的 pub 诊断包装）直接观察 fetch_page 全管线：

- B1：setup 两来源（`book_source_js_setup_script` 直调 vs `deps.setup_script_for`）14572 字符**完全相等** → 排除 setup 差异。
- B2：两种 setup 构造的 au `body_js()` 均 Some、rule_url 一致 → 排除构造差异。
- B3：`fetch_url(au)` 输出**同时含 QA-BODYJS-OK 与 QA-BODY-MARK** → 反转性发现：bodyJs 在 search 同款管线里**确实执行了**，但只替换了部分出现处。
- B6 定量（决定性）：
  - 原始页面：`QA-BODY-MARK` ×3、`QA-BODYJS-OK` ×1（说明段自带字面量）；
  - 原书源 bodyJs 替换后：MARK ×2、OK ×2 —— **仅首处被换**；
  - 修复版 `/g` 全局替换后：MARK ×0、OK ×4 —— 三处全换，选项解析管线对正则写法同样正常。

页面结构实测（curl + Python 定位）：第 1 处 MARK @char 119 在说明段 `<p>bodyJs 验证页：书名中的 QA-BODY-MARK 应被…</p>`，第 2/3 处 @220/@335 才是书一/书二的 `class.title` 元素。

### 2.3 根本原因

**测试书源/测试页设计问题，应用行为完全正确。**

1. 应用 search 链路对 bodyJs 的消费全链路正常：`webbook_search`（`rust/legado-ffi/src/api/web_book.rs:129`）→ `rust/legado-fetcher/src/web_book.rs:5182`（JS orchestrator 分派检查，本源不适用）→ `rust/legado-core/src/web_book.rs:569-590`（`WebBookEngine::search` 纯委托）→ trait `search`（`rust/legado-fetcher/src/web_book.rs:2155`，2177 构造 URL、2207 调 `fetch_page`）→ `fetch_page` 1552 行 `apply_body_js_option(body, analyze_url)?`（返回值确实被使用）→ `apply_body_js_option`（1174-1202）→ `eval_body_js`（`rust/legado-parser/src/analyze_url.rs:1876-1891`）。若 eval 失败会上抛 Err，与 A5/A6 的 Ok 矛盾；唯一静默路径是 body_js 为空，而 B1/B2/A1 证明其非空。
2. JS 语义：ECMAScript `String.prototype.replace(searchString, replaceValue)`（字符串首参）**只替换第一个匹配**；全量替换需 `/…/g` 正则。QuickJS 与 Android Rhino（上游 Legado 所用引擎）语义一致——即上游 Legado 对本书源也会得到同样结果，应用对齐无误。
3. 测试页把标记放在书名之前的说明段（首处），书源 bodyJs 换掉说明段后，书名两处（第 2/3 处）原样保留 → 解析出的书名仍是 QA-BODY-MARK → 验收判「未生效」。设备与电脑跑同一 Rust 核心，症状必然一致。
4. 书源注释的判定指引（「若仍显示 QA-BODY-MARK 说明 bodyJs 未执行」）具误导性——显示 MARK 也可能是「执行了但只换了首处」。

### 2.4 修复建议（测试侧；不改应用）

- **推荐**：`scripts/booksource_test_site/sources/qa_bodyjs.json` 的 searchUrl 选项中 bodyJs 改为全局替换：
  `"bodyJs":"result.replace(/QA-BODY-MARK/g,'QA-BODYJS-OK')"`
  （B6.2/B6.3 已实证：选项解析正常、三处全换；等价写法 `result.split('QA-BODY-MARK').join('QA-BODYJS-OK')`。）
- 同步更新该源 bookSourceComment 的判定指引：注明 `String.replace` 首处语义，避免后续验收再误判。
- 不建议改测试页去掉说明段标记（说明段是排障辅助信息；改书源 JS 最小且已验证）。

### 2.5 附带更正

验收报告 §4.5 的只读推断「选项分离生效但字段未承接」**不成立**：字段承接与执行均正常（B3/B6 实证）。「已排除 .so 过旧与 quickjs 未编译」的结论正确。既有测试 `rust/legado-ffi/src/api/search.rs:2918`（T5）同时断言 bodyJs **不**作用于 webView 分支（old-name 保留）——与 `fetch_page` webView 分支提前返回、`apply_body_js_option` 的 type/webView 守卫及上游 `AnalyzeUrl.kt:523-526` 语义一致，属设计行为。

---

## 3. 问题 2：书源「脚本请求一致性」书名/作者的 java.ajax 请求未发出（验收 §4.11）

### 3.1 症状

简介/请求头项 PASS（`/jsapi/echo` 请求发出、自定义头实证）；书名（规则只传网址）与作者（规则传网址+`,{"retry":1}`）两项**网站日志无任何 `/jsapi/gbk-text`、`/jsapi/flaky-text` 请求**，详情字段为空（回退值）。

### 3.2 根本原因

**测试书源笔误，应用行为正确。** `scripts/booksource_test_site/sources/qa_js_api.json` 第 19-20 行 `ruleBookInfo.name` / `ruleBookInfo.author` 的 `<js>` 代码末尾字符串字面量**缺闭单引号**：

- 实际代码以 `'JS编码检测[' + qaAjax('http://…/jsapi/gbk-text') + ']</js>` 结束——`']` 后再无 `'`；
- 字节级证据（`offset_check.py` 直接读生成书源 JSON）：name 代码 72 字节，末字节 `]`(0x5d)，其后无 0x27；末尾 10 字节 hex `20 2b 20 27 5d 3c 2f 6a 73 3e`（`+ ']</js>`，缺 `27`）；author 同型；
- 该笔误自模板创建提交 `c325261cb3`（test(tool): 新增本地书源测试网站与配套的 11 个测试书源）即存在；生成书源仅做 host/port 替换，笔误原样带入；
- `scan_rules.py` 扫描全部 11 个模板：**仅此两条规则**字符串未闭合。

### 3.3 错误如何变成「无请求、无日志、字段空」

1. `<js>` 提取正确：`rust/legado-parser/src/analyze_rule.rs:761`（`rule.find("</js>")` 字节安全切片）。
2. 规则 JS 包裹正确：`analyze_rule.rs:1849-1866`（prologue + `new Function('__legadoCode','return eval(__legadoCode);')({code_json})`）。
3. QuickJS 对未终止字符串报语法错误：vendored `quickjs.c` `js_parse_string` 在 `p >= s->buf_end` 时走 `invalid_char` → `"unexpected end of string"`（约 23145 行）；错误列号 = 起始引号字节偏移 + 1（`js_parse_error` 22866-22885 + `next_token` 23390-23430）。实测 name 代码起始引号 @byte 70 → col **71**；author @84 → col **85**——与 B5 探针 P8/P9 报错 `(at <input>:1:71` / `:1:85`（`repro_b5.log:23,26`）完全吻合，交叉验证了字节分析。
4. 吞错链：executor Err → `execute_js_rule_inner` 包装 `JsEngine("JS 执行失败: …")`（`analyze_rule.rs:1868-1871`）→ `parse_book_info_from_body` 用 `analyzer.get_string(rule).unwrap_or_default()` 吞成空串（`rust/legado-fetcher/src/web_book.rs:1985-1986`；`analyze_rule.rs:1855` 注释自证该模式）→ **无请求、无任何日志、字段为空**——与设备证据（网站日志无请求、详情回退值）逐项吻合。设备证据目录中搜不到该错误文本，正是因为这条链全程静默。
5. **「只传网址没发请求」的真因不是参数形态**：name 规则（纯网址形态）在 JS 解析阶段即抛语法错误，整条规则从未执行，`java.ajax` 根本没被调用；author 规则同型笔误。intro 规则（选项 JSON 形态）语法正确 → 正常执行、请求发出。

### 3.4 参数形态处理验证（任务要求逐项确认）

`java.ajax` 双分支（`rust/legado-js/src/host_api/network.rs:1082-1131`）在 B1a-c / B2a-c / B3a-b 全部验证正常：

| 形态 | 入参示例 | 处理 | 实测 |
|------|----------|------|------|
| 纯网址 | `qaAjax('http://…/jsapi/gbk-text')` | 非 `{` 开头 → `HttpOptions{url, timeout_ms, ..Default}` → prepare_request → send_plan_blocking → 纯文本（与主流程同一解码链） | B1a/B2a/B3a：GBK 无声明文本正确解码返回 |
| 网址+选项 | `qaAjax('http://…flaky-text,{"retry":1}')` | URL 后 `,` 接选项 JSON 合并进 HttpOptions | B1b/B2b/B3b：503→retry→200，`retry` 被消费 |
| 选项 JSON | `qaEchoHeader('X-QA-Js-Header')`（`{"url":…,"headers":{…}}`） | `{` 开头 → HttpOptions JSON 分支 → 返回 HttpResponse JSON envelope（status_code/body/headers） | B1c/B2c：envelope 正确、自定义头透传实证 |

修复验证：P11/P12 对原文程序化补全闭引号后规则 Ok，且**网站日志确认发出** gbk-text、flaky-text(503→200) 请求；P13 原文重跑同错（确定性）；B4 `webbook_info` 全量复现设备症状（name=""/author=""/intro 正常）。

### 3.5 修复建议

- **模板修复**：`qa_js_api.json` 第 19-20 行，在 `]` 与 `</js>` 之间插入一个 ASCII 单引号（U+0027）：hex 由 `…20 2b 20 27 5d 3c…` 变为 `…20 2b 20 27 5d 27 3c…`；重新生成书源后重测（P11/P12 已验证补引号即愈）。
- **可选改进（非缺陷，应用侧）**：规则 JS 求值失败当前完全静默（`unwrap_or_default` 吞错、零日志），设备排障困难。建议在 `parse_book_info_from_body` 吞错处或 `execute_js_rule_inner` Err 路径加一条 warn/debug 日志（含规则名与错误摘要）。此改动影响所有书源的规则求值失败路径，需另行评估，本次未实施。

---

## 4. 问题 3：书源「WebView脚本页」搜索 0 结果（验收 §4.8）

> **第二轮更新（2026-12-27）**：已按用户允许完成设备排查（MuMu「Test测试」实例 + 探针服务器交叉验证，5 轮复现），根因已定位——**应用侧问题**（detached WebView 回调链无兜底 + 回退时序结构性失效），测试书源/测试站不是原因；单源出错的 UI 呈现正常。过程与结论见 §4.5–§4.9。下文 §4.2–§4.4 保留为第一轮（电脑侧）排查记录：其中 §4.3 的 H1 已被设备实证排除、H2 已确认，§4.2(c) 关于 search.rs:251 的推断已被设备观察更正（见 §4.7）。

### 4.1 症状（设备）

两次搜索均 0 结果；网站日志证实请求到达且页面确以 WebView 加载（favicon 404 特征）；书源调试日志停在「开始解析搜索页」35s+。

### 4.2 电脑侧排查（已确认部分）

**(a) webJs 写法与应用处理**：书源 webJs = `document.documentElement.outerHTML` → WebView 内求值返回**整页 HTML 字符串**。设备侧链路静态核查一致：`flutter_legado/android/app/src/main/kotlin/io/legado/flutter/WebViewBridge.kt`（onPageFinished:253 → js 非空时 wait=100+delayTime=1600ms:295-301 → postDelayed → `evalWithRetry`:312-350 → `unescapeJsResult`:315 → envelope 回传:339-347）；Dart 侧 `_normalizeJsResult`（`flutter_legado/lib/src/services/platform_bridge_service.dart:983-998`）对 JSON 转义串正确解码。Rust 侧 `webview_fetch`（`rust/legado-fetcher/src/web_book.rs:1026-1116`）：超时(60s，`webview_channel.rs:26`)、空结果、`[ERROR]` 前缀均上抛 Err；**仅非空回传才 Ok**。

**(b) 仓库模拟测试 vs 真实返回形态**：既有测试 `rust/legado-ffi/src/api/search.rs:2918`（T5）回传的是**简单片段**（`<html><body><div class="book">…` 单本），与真实 WebView 返回（整页 outerHTML，含 `<script>` 文本、`&quot;` 转义的 href 选项 JSON）形态不同。本次 C4 探针用三种形态跑完整 `webbook_search`：

| 探针 | 回传内容形态 | 结果 |
|------|--------------|------|
| C4a | T5 简单片段 | 2 本（与既有测试一致） |
| C4b | **真实形态**：整页 outerHTML 含脚本拆分文本、书二 href 含 `&quot;` 转义选项 JSON | **2 本**，书二 bookUrl 选项 JSON 正确解码 |
| C4c | 未渲染原始页（空 `#qa-results` 容器） | **0 本 = 设备症状精确复现** |

→ 解析层对真实形态完全正常，T5 的简化**没有掩盖解析缺陷**；「0 结果」的根因不在解析环节。C1 亦确认选项解析正确（`use_web_view=true`、`web_js=Some("document.documentElement.outerHTML")`、`delay=1500`）。

**(c) 设备侧时序静态分析（推测层）**：测试页 `setTimeout(…, 400)` 渲染；eval 时机为 onPageFinished + 100 + 1500 = 1600ms，正常时序下余量充足。重试阶梯只对**空结果或挑战签名**（`acw_sc__v2`/`setCookie`/`正在验证`，WebViewBridge.kt:56、529-532）触发；curl 实测页面不含任何签名子串 → 排除签名误报重试。原文此处曾记「关键放大因素：`rust/legado-ffi/src/api/search.rs:251` `Err(_) => Vec::new()`，单源任何 Err（含超时/取消）被静默吞成空结果、UI 无法区分」——**该推断已被第二轮设备观察更正**：该行属 `SourceSearcher` trait 并行框架路径，并非搜索 UI 实际使用的流式路径；UI 实际呈现逐源失败卡片（含超时错误文本与复制按钮），见 §4.7。

### 4.3 根因判定（第一轮推测；最终结论以 §4.6 设备实证为准）

- **已确认**：应用电脑侧链路（选项消费 → 通道请求构造 → 三种内容形态解析）全部正常；解析层不是根因；测试书源写法（webView/webJs/webViewDelayTime 选项形态）正确。
- **推测（设备侧，电脑无法复现——任务禁止操作设备）**：
  - H1：WebView 回传了**未渲染**页面（通道宿主 WebView 处于后台/未 attach 时 Chromium 定时器节流或冻结，400ms 渲染脚本未及执行；eval 时机异常）→ Ok(未渲染 HTML) → 解析 0 本。C4c 精确复现该症状。
  - H2：通道未在期限内回传（onPageFinished/eval 回调断链，或搜索取消守卫触发）→ Err → 被 search.rs:251 吞成空结果。「35s+ 停滞」更贴近 H2（H1 通常快速返回），但 favicon 证明页面已加载、onPageFinished 理应触发，H2 需要回调链断裂或取消才成立。
- 两假设在 UI 上不可区分（均呈「0 结果」），必须设备插桩才能定根因。
- **第二轮设备实证结论**：H1 排除——页面在原生 WebView 中渲染完全正常，且 eval 脚本根本没执行过（§4.5 轮次 3/4 探针）；H2 确认——通道 60s 内从未回传任何内容，唯一出口是超时。具体机制与归属见 §4.6。

### 4.4 设备侧排查建议（第一轮提出；第二轮已全部执行，结果见 §4.5–§4.8）

1. 在 `webview_fetch` 采纳 outcome 处（`rust/legado-fetcher/src/web_book.rs:1096-1115` 附近）或 Dart 桥层加**临时日志**：回传内容长度 + 前 200 字符——一次即可区分 H1（未渲染页 ~1010 字符、`#qa-results` 空）与 H2（超时/取消错误文本）。
2. 书源调试模式复现同时抓 logcat（tag `WebViewBridge`）：核对 onPageFinished / evalWithRetry / 回调时间线，确认 1600ms 等待与 400ms 渲染脚本的先后。
3. 检查通道宿主 WebView 容器的 attach/可见状态（后台节流是 H1 的最可能机制）。
4. 核对 Dart 侧是否存在短于 Rust 60s 的超时/取消路径（解释「35s+ 停滞」与最终呈现）。

### 4.5 设备排查过程（第二轮，2026-12-27，经用户允许操作模拟器）

**环境与方法**：MuMu「Test测试」实例（index 1），Android 15，系统 WebView = Trichrome 110.0.5481.154，应用 2.0.523（DEBUGGABLE）。测试网站（18931）与探针服务器（18932，**新增** `.debug_20261227/probe/probe_server.py`）经 `adb reverse` 转发，应用以 127.0.0.1 访问。经网址导入测试书源后仅保留「WebView脚本页」复现；探针书源 2 个用后即删。证据：`.debug_20261227/device_logcat.log`（全量 logcat）、`site_18931.log`、`probe/probe_18932_run2_v1page.log` / `probe_18932_v2.log` / `probe_18932_v3.log`（探针服务器日志）、`ui_01–ui_55` 无障碍树快照、`dev_01_launch.png`。

**时钟说明**：设备时钟 ≈ 主机时钟 + 34s（由轮次 1 的 logcat WebViewFactory 03:18:28.6 与网站日志页面请求 03:17:55 对齐推得）。下文「网站日志/快照」用主机钟，「logcat」用设备钟。日志中另有个别无探针、无 favicon 的页面请求，为排查期间 curl 验证页面可服务所致（非浏览器客户端），不计入波形分析。

**五轮总表**：

| 轮次 | 场景 | 原生波（Kotlin 无头 WebView） | 回退波（webview_flutter，原生 60s 超时后启动） | 调试页/结果 |
|---|---|---|---|---|
| 1 | 书源调试 · 真实测试页 | 页面+favicon 真实加载（网站日志 03:17:55/56），随后 60s 零回传 | 03:18:55 重载页面（孤儿） | `[01:00.018] Timeout`（ui_22） |
| 2 | 书源调试 · 探针页 v1（Image 打点） | 页面已请求，**零探针命中**——Image 被 `blockNetworkImage=true` 拦截 | 探针全到（parse+17ms … t5000+5.03s） | `[01:00.010] Timeout`（ui_33） |
| 3 | 书源调试 · 探针页 v2（fetch 打点） | **生命周期探针全数准时到达**（详见下） | 同波形（+60.018s 后） | `[01:00.007] Timeout`（ui_36） |
| 4 | 书源调试 · eval 探针书源（webJs 携带打点） | 生命周期探针全到，**`/p-eval-executed` 始终未到** | **`/p-eval-executed` 在 load+1.601s 准时到达** | `[01:00.007] Timeout`（ui_41） |
| 5 | 普通搜索 · 真实书源 | 页面请求（网站日志 03:27:28），Rust 25s 预算报错 | 孤儿重载（03:28:28，Rust 已放弃 35s 后） | 失败卡片可见（ui_50/51），详见 §4.7 |

**logcat 佐证**：5 条 `flutter: [PlatformBridge] 原生 backstageEval 失败，回退 Flutter WebView：PlatformException(TIMEOUT, WebView backstage timed out after 60000ms)`（设备 03:19:29.419 / 03:23:21.178 / 03:24:53.273 / 03:26:39.892 / 03:29:01.844），与五轮原生波起点各相距约 60s——即**每一轮原生波都恰好走满 60s 全局超时**。首次 WebView 创建：03:18:28.635 `WebViewFactory: Loading com.android.webview version 110.0.5481.154`，03:18:29.141 Chromium sandboxed 渲染进程（pid 19165）启动。60s 停滞期间可观测信号为零：网站无新请求、logcat 无应用输出（flutter tag 空）、无 WebViewBridge 日志（全文件仅 3 处 Log，见 §4.9 缺口说明）——验收观察到的「开始解析搜索页后停滞 35s+」即此停滞的中段。

**轮次 3 时序**（原生波，`probe_18932_v2.log`，相对页面请求时刻）：`/p-parse` +20ms、`/p-dcl` +23ms、**`/p-load` +23ms（load 事件触发）**、`/p-render400` +422ms（400ms 渲染脚本已执行）、`/p-t400` +422ms、`/p-t1600` +1.623s、`/p-t5000` +5.023s、`/p-t10000` +10.023s——**定时器精确到 10s，无节流、无冻结**。→ Kotlin 无头 WebView 中渲染端完全健康；H1 设想的「后台节流/冻结致渲染脚本未执行」也被排除。

**轮次 4（决定性实验）**：探针书源 2 的 webJs = `fetch('/p-eval-executed?t='+Date.now());document.documentElement.outerHTML`。推理：若应用调用了 evaluateJavascript，脚本必然在渲染进程执行（渲染进程健康已由生命周期探针证明），探针必然到达——**与 Kotlin 侧回调是否丢失无关**。结果（`probe_18932_v3.log`）：

- 原生波：`/p-parse` +142ms、`/p-dcl` +144ms、`/p-load` +144ms、`/p-render400` +543ms、`/p-t1600` +1.748s、`/p-t10000` +10.149s，全部准时；**`/p-eval-executed` 直到超时从未到达** → evaluateJavascript 从未被调用。
- 回退波（60.000s 后）：`/p-load` +14ms、`/p-render400` +411ms、`/p-t1600` +1.611s、**`/p-eval-executed` +1.615s（= load+1.601s，与 100ms+1500ms 等待精确吻合）**、`/p-t10000` +10.056s → 插件 WebView 的 onPageFinished → wait → eval 全链在同设备同页面工作正常。
- 代码对照：原生波期间主线程 looper 存活（60s 超时 handler 准时触发）；eval 排程点无异常日志（`WebViewBridge.kt:357-373`，异常路径会打 `Log.e("WebViewBridge","webViewEval",…)`）；eval 前唯一静默跳过路径是 line 366 的 `view?.let`（view 为 null）。→ **断点必在 evaluateJavascript 上游：onPageFinished（253-274）未在应用侧生效**——要么未送达，要么送达但 view==null 被静默跳过。两个子变体在应用外部不可区分（区分方法见 §4.9 清单项 1），但同属一类失效：「应用侧加载完成信号丢失 → eval 链从未排程」。

### 4.6 根因结论（设备实证）

**失效链**（file:line 均经本轮核对）：

1. 搜索/调试发起 `webView:true` 书源 → Rust `webview_fetch`（`rust/legado-fetcher/src/web_book.rs:1084-1087`）发起通道请求并 `wait_result`——普通搜索预算 `SEARCH_WEBVIEW_WAIT_TIMEOUT=25s`（`rust/legado-ffi/src/api/search.rs:149` 定义、1362 传入；134-148 注释明确其必须小于单源 30s 预算），调试/详情路径 60s（`web_book.rs:1504-1512` + `rust/legado-core/src/webview_channel.rs:26`）。
2. Dart → Kotlin `backstageEval`（`flutter_legado/android/app/src/main/kotlin/io/legado/flutter/WebViewBridge.kt`）：`WebView(context)` 创建 **detached** WebView（line 195；context 为 MainActivity activity，`MainActivity.kt:96`；全文件无 addView/setContentView，从不 attach 任何窗口），`loadUrl`（446-450）。
3. 渲染端正常完成加载与脚本执行（轮次 3/4 探针实证），但 **onPageFinished（253-274）未在应用侧生效** → 「等 100+1500=1600ms（295-301）→ postDelayed（351-374）→ evalWithRetry（312-350）→ evaluateJavascript」从未排程（轮次 4 实证：eval 脚本从未执行）。
4. 唯一出口 = 60s 全局超时（`TIMEOUT_MS`，393-414）→ `result.error("TIMEOUT")` → Rust 侧等待超时 → `LegadoError::Timeout("URL 选项 webView=true 等待 WebView 超时（…）")`（`web_book.rs:1090-1093`）→ 普通搜索约 25s 报错、调试页 60s 报错。
5. 原生 60s 超时后 Dart 回退 webview_flutter 重载页面（`flutter_legado/lib/src/services/platform_bridge_service.dart:353-358`）——回退全链工作正常，但此时 Rust 早已返回 Err（普通搜索 25s；调试路径 60s 与原生超时同时刻），**回退结果永远无法被利用**（孤儿重载实证：网站日志 03:18:55、03:28:28）。

**归属：应用侧问题（特定环境下的兼容性/健壮性缺陷），不是测试书源/测试站问题。** 依据：同设备、同应用、同页面下回退插件 WebView 全链正常；测试书源选项写法正确（第一轮 §4.2 电脑侧实证）；测试页无 DOM 子资源、无挑战签名。应用侧有两个相互独立的缺陷：

1. **detached WebView 回调链无兜底（主因）**：无头设计与上游 Legado 一致（上游同设计在真机大规模可用，提示本故障可能为 MuMu/特定 WebView 构建特有——真机未验证，标注为推测），但应用没有任何「加载完成信号存活性」兜底（如轮询 progress/url、离屏 attach、超时前置回退），单一环境差异即导致功能全灭，且用户需白等 25–60s。
2. **回退时序结构性失效（次因，与环境无关）**：原生超时（60s）+ 回退全程 > Rust 等待预算（普通搜索 25s / 调试 60s）→ 回退机制对在飞请求恒无效，只是白重载页面、白耗 60s+ 设备资源。

**未证明项（诚实声明）**：① onPageFinished 在 Chromium/系统层面为何未递送（detached 窗口、MuMu 特有行为等）——应用未开 `setWebContentsDebuggingEnabled`，本轮实测 `/proc/net/unix` 无 webview_devtools socket，无法判定，需加日志构建（§4.9 清单）；② 「未送达」与「送达但 view==null」两个子变体的归属——外部同样不可区分；③ 真机 OEM WebView 是否复现——未验证。

### 4.7 单源出错时的 UI 呈现（任务项 3 答案）

**设备实证：用户能看出该书源出错，不是只见「没有结果」。** 普通搜索失败后，搜索结果页同时呈现（`ui_50_search_t20.xml` 主机 03:28:03、提交后约 35s；`ui_51_search_final.xml` 03:28:42 不变）：

- 失败卡片：`书源搜索失败：Timeout: URL 选项 webView=true 等待 WebView 超时（http://127.0.0.1:18931/webjs/search?q=QA）` + `复制全部失败详情` 按钮；
- 进度与空态：`结果 0 · 进度 1/1`、`(｡•́︿•̀｡) 未找到相关书籍`、`换个关键词试试，或检查书源是否启用`。

**代码路径**：搜索 UI 走 `run_multi_stream` 流式路径（`rust/legado-ffi/src/api/search.rs:632`），批次结构含逐源 `error: Option<String>`（597-598）与 `error_class` 八分类（609-617：ok/empty/http_error/timeout/login_required/js_error/parser_error/cancelled，本案为 `timeout`），经单源超时包裹 `drive_source_batches`（855-871，`SEARCH_SOURCE_TIMEOUT=30s`，line 132）上报；书源调试页另显示完整错误文本（轮次 1 第 4 条日志）。

**对第一轮推断的更正**：§4.2(c) 原引 `search.rs:251 Err(_) => Vec::new()`「静默吞掉、UI 无法区分」**对现行 UI 路径不成立**——该行属 `SourceSearcher` trait 并行框架（multi_source_search），非搜索 UI 所用路径；设备实证 UI 有逐源失败卡片。静默吞错行为仅存在于仍走 trait 框架的路径（如有）。

**普通搜索轮时间线**（回应验收「35s+ 停滞」观察，主机钟）：03:27:28 提交（设备 03:28:01.8 logcat `搜索范围: 全部书源（无筛选）`；网站日志同秒页面+favicon 请求）→ T+10s（ui_49）结果区尚空 → T+25s Rust 25s 预算耗尽、逐源报错 → T+35s（ui_50）失败卡片可见 → T+60s 原生超时、回退孤儿重载（网站日志 03:28:28 第二次页面请求；logcat 设备 03:29:01.844 回退 debugPrint）。**普通搜索的报错时点约 25s 而非 60s**，因搜索路径的 WebView 等待预算为 25s。

### 4.8 WebView 加载环境检查（任务项 4 答案）

- **宿主窗口**：搜索期间 `dumpsys window` 仅 MainActivity 等既有窗口，**无新窗口**——backstage WebView 按设计从不 attach（WebViewBridge.kt:195）；回退插件 WebView 同样不创建可见窗口。「不 attach 窗口」正是失效的原生路径与正常的回退路径之间的关键差异（同设备同页面）。
- **脚本许可**：`settings.javaScriptEnabled=true`（WebViewBridge.kt:196）；轮次 3/4 探针实证页面脚本在原生 WebView 内正常执行 → 许可不是问题。
- **延时充分性**：测试页 400ms 渲染 << 1600ms 等待（100+1500，WebViewBridge.kt:295-301）；探针实证 render400 实际到达于 load+411–543ms、t1600 于 +1.610–1.748s、回退波 eval 于 load+1.601s 准时执行 → 延时预算充分，不是因素。
- **排查提示**：`blockNetworkImage=true`（WebViewBridge.kt:198）会拦截 WebView 内网络图片——本案不受影响（测试页无图片），但会拦截 Image() 式探针（轮次 2 假阴性原因；favicon 请求不受该设置影响、仍到达），探针设计应使用 fetch/XHR。

### 4.9 修复建议与加日志清单

**修复建议（根因 → 方案 → 影响范围 → 验证方式）**：

1. **加载完成信号兜底（修主因，推荐）**：为 `backstageEval` 增加不依赖 onPageFinished 的兜底——loadUrl 后以 200–500ms 间隔轮询 `view.progress`/`view.url`/`title`，页面就绪（progress==100 且 url 稳定）即直接进入 wait+eval 阶段；或将 WebView attach 到离屏 1×1 窗口（更接近正常回调路径）。影响范围：所有 WebView 书源链路（搜索/详情/目录/正文）；验证：MuMu 复现 QA 搜索应回传 2 本书，另需真机回归。
2. **回退生效（修次因，可独立实施）**：使「原生超时 + 回退全程 ≤ Rust 等待预算」——如将原生 `TIMEOUT_MS`（WebViewBridge.kt:47）压缩至 ~15–20s 以尽早移交回退，并同步调整 Rust 侧 `SEARCH_WEBVIEW_WAIT_TIMEOUT`（search.rs:149）与单源预算；或 Kotlin 侧检测到链路停滞（loadUrl 已发出但 N 秒无完成信号）即主动回失败，让 Dart 回退提前接管。影响范围：超时常量与搜索时延语义（search.rs 既有预算断言需同步更新）；验证：同场景复现 + 预算关系单测。
3. **可观测性（定位 Chromium 级根因的前提）**：按下方清单加日志，重建复现一次即可判定递送机制与子变体归属。

**加日志清单（按任务约束本轮应用源码零改动；由用户另行安排实施）**：

1. `WebViewBridge.kt:253` onPageFinished 入口：view 的 null 性、finishedUrl、pageFinished/result.isCompleted/destroyed 状态（tag `WebViewBridge`）——区分「未送达」vs「送达但 view==null」（§4.6 未证明项②）。
2. `WebViewBridge.kt:351-368` postDelayed 闭包入口及 evalWithRetry 调用前：距发起时刻的已用时间、脚本长度——确认 wait 排程与执行。
3. `WebViewBridge.kt:313` evaluateJavascript 回调入口：value 长度 + 前 100 字符——区分「回调丢失」vs「回传空内容」（本轮轮次 4 已实证 eval 未被调用，此日志供日后回归定位）。
4. `WebViewBridge.kt:393-414` 60s 超时 handler 内：状态快照（pageFinished？是否尝试过 eval？最后 value？）——超时时直接打印「卡在哪一环」。
5. `rust/legado-fetcher/src/web_book.rs:1084-1115` webview_fetch：通道请求发起（key/url/webJs 长度）与 outcome 采纳（result 长度 + 前 200 字符）、超时/空/`[ERROR]` 分支——当前该链路 log 宏计数为 0（本轮实证 logcat 无任何 Rust webview 日志）。
6. `flutter_legado/lib/src/services/platform_bridge_service.dart:422-457` `_nativeBackstageEval`：invokeMethod 发起与返回/异常摘要（当前仅回退路径一条 debugPrint）。
7. （可选）debug 构建开启 `WebView.setWebContentsDebuggingEnabled(true)`：chrome://inspect 直接观察 detached WebView 渲染进程状态（本轮实测应用未开启、无 devtools socket）。

**现状日志缺口（本轮多项「不可区分」声明的依据）**：WebViewBridge.kt 全文件仅 3 处 Log（371 异常路径、827/837 LegadoWebJs JS 接口），生命周期（创建/loadUrl/onPageFinished/wait 排程/eval 调用/回调/重试/超时/信封）零日志；Rust webview_channel/web_book fetcher 链路 log 宏计数 0；主可观测信号仅 Dart debugPrint（logcat tag `flutter`）+ 调试页 UI 日志 + 网站/探针服务器日志。

---

## 5. 总结论

1. **#1、#2 非应用代码缺陷**（测试书源/测试页问题；#2 兼有「吞错无日志」的可发现性改进空间，非缺陷）。**#3 经第二轮设备排查定位为应用侧问题**：detached backstage WebView 的 onPageFinished→eval 链在 MuMu 环境未生效，搜索以 25–60s 超时失败；应用无存活性兜底、回退时序结构性失效（§4.6）。单源出错的 UI 呈现正常（§4.7），第一轮「UI 无法区分」的推断已更正。真机是否复现、Chromium 级递送机制与「未送达 vs view==null」子变体归属，待加日志构建定位（§4.9）。
2. 应用近期相关改动（书源地址六项高级请求设置接入搜索路径 `7473133dd0`/`240fa22dee`、脚本网络请求统一主流程构建 `e4e5232624`、编码识别改进）经本次逐环节验证**工作正常**：bodyJs/webView/retry/编码识别/三种 java.ajax 参数形态全部按设计消费。
3. 验收报告 §4.5 的推断「字段未承接」应更正为「字段承接且执行正常，替换语义为仅首处」；§4.11 应更正为「规则 JS 语法错误被静默吞掉」而非「纯 URL 路径未发出请求」。

## 6. 文件清单与合规声明

- **新增文件**（`git status` 当前共 4 项未跟踪；未修改任何既有文件）：
  - `rust/legado-ffi/examples/dbg_qa_repro.rs` —— 第一轮诊断复现程序（任务要求「写临时测试程序复现、调用应用处理搜索的函数」的载体）。#1、#2 非应用缺陷，按任务约定不属于「确认应用缺陷后保留的测试文件」，现作为复现证据保留，可随时删除。
  - `.debug_20261227/` —— 排查工作目录。第一轮：`offset_check.py`、`scan_rules.py`、`repro_run1.log`、`repro_b5.log`、`repro_aord.log`、`repro_afetch.log`、`site.log`、`sources_28931/`（11 个生成书源）。**第二轮新增**：`device_logcat.log`（全量 logcat）、`site_18931.log`（测试站日志）、`dev_01_launch.png`、`ui_01–ui_55` 无障碍树快照、`probe/probe_server.py`（探针服务器，新增文件）、`probe/probe_18932_run2_v1page.log` / `probe_18932_v2.log` / `probe_18932_v3.log`（探针日志）、`probe/testpage_webjs_search.html`（curl 抓取的测试页基线）。
  - `docs/DEBUG_20261227_SEARCH_FAILS.md` —— 本报告。
  - `docs/evidence/debug_20261227_search_fails/` —— 第一轮证据存档（README + 复现日志/辅助脚本，建立于第二轮开始之前）。
- `rust/`、`flutter_legado/lib/`、`flutter_legado/android/` 下既有文件**零改动**；`scripts/booksource_test_site/` 既有文件**零改动**（书源调整建议见 §2.4/§3.5，未实施；#3 修复建议见 §4.9，未实施）。
- 第一轮未操作模拟器/设备；第二轮经用户允许操作 MuMu「Test测试」实例。两轮均未构建安装包、未重建 `.so`、未提交、未推送；未清除应用数据、未卸载应用。
- **清理已完成并验证（2026-12-27）**：第二轮排查期间导入/遗留的书源（WebView脚本页 + 2 个探针书源）已全部删除，书源管理显示「暂无书源 0/0」（`ui_54_sources_empty.xml`）；书架未加入任何书籍（`ui_55_bookshelf_final.xml`）；18931/18932 的 `adb reverse` 转发已移除（list 为空）；测试网站（18931）、探针服务器（18932）与 logcat 采集均已停止，netstat 无 18931/18932 条目（端口已释放）。第一轮的 28931 测试网站亦已于当日关闭并验证（curl 连接失败 000、netstat 无 LISTENING，仅残留客户端 TIME_WAIT 自动消退）。

调试子代理 ｜ 2026-12-27