# 书源网络功能验收测试工具包（booksource_test_site）

> 用途：为 Legado 重构项目在模拟器/设备上验证以下功能提供**完全可控**的测试网站与配套测试书源，
> 不使用任何来源不明的书源：
>
> 1. 书源 URL 高级请求设置：`webView`、`webJs`、`webViewDelayTime`、`bodyJs`、`dnsIp`、`proxy`；
> 2. 书源脚本内直接发起的网络请求（`java.ajax`）：网页编码识别、失败重试、请求头行为是否与主流程一致；
> 3. 搜索的实际效果，包括搜索路径对上述高级请求设置的支持。
>
> 背景：2.0.521/2.0.522 实机验收时设备上没有书源，上述项目无法在设备上验证
> （见 `docs/DEVICE_ACCEPTANCE_20261226_2.0.521.md` §3.3、`docs/DEVICE_ACCEPTANCE_20261227_2.0.522.md`）。
> 本工具包沿用仓库既有做法（`scripts/s0_fixture_server.py`、历史批次 `docs/evidence/*/mock_server.py`
> 的本地 mock 源站 + 占位 IP 书源），改为可复用的独立目录。

## 目录结构

```
scripts/booksource_test_site/
├── test_site_server.py     测试网站（仅 Python 标准库，--port 指定端口）
├── gen_book_sources.py     书源生成脚本（占位符 → 本机局域网地址）
├── sources/                书源模板（占位符 __HOST__ / __PORT__，共 11 个）
├── out/                    生成脚本的输出目录（运行后产生，可反复重生成）
└── README.md               本说明
```

## 一、启动测试网站

在运行网站的那台电脑上（与模拟器同机或同一局域网）：

```bash
python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931
```

- 默认绑定 `0.0.0.0`，启动后会打印本机局域网地址；建议把控制台输出重定向到日志文件留证
  （重试/代理/慢响应事件都会打在日志里，是判定的重要依据）：
  Git Bash 下可用 `python -X utf8 ... --port 18931 > site.log 2>&1`（另开窗口观察用 `tail -f`）。
- 端口自选，避开常见端口即可；**书源里的端口必须与网站端口一致**（生成脚本 `--port` 参数）。
- Windows 防火墙可能拦截入站连接：首次启动若模拟器访问不通，请在防火墙弹窗中允许 Python
  在专用网络通行，或临时关闭防火墙验证。
- Ctrl+C 退出；务必在验证结束后关闭，避免占用内存/端口。

## 二、模拟器如何访问电脑上的测试网站

两种途径，任选其一（历史批次验收均用过局域网地址途径，如 `192.168.100.52:8931`）：

1. **局域网地址（推荐）**：MuMu 模拟器 guest 与宿主机在同一网段时，guest 可直接访问宿主机局域网
   IP。网站启动时打印的「本机局域网地址」即所用地址。生成书源时让 `gen_book_sources.py`
   自动探测即可（缺省行为）。
2. **adb reverse 回环**：`adb reverse tcp:18931 tcp:18931` 后，guest 内 `127.0.0.1:18931`
   即宿主机网站。此时生成书源用 `--host 127.0.0.1`。
   注意：MuMu 的 adb 端点会漂移，先按 `AGENTS.md` 设备档要求实测
   （`MuMuManager.exe info -v all` + `adb devices`），不要照抄历史端点。

验证连通性（在电脑浏览器或模拟器内浏览器打开）：`http://<地址>:<端口>/` 应显示端点索引页。

## 三、把测试书源导入应用

应用入口：**我的 → 书源管理 → 右上角菜单 → 导入**（支持「导入网址 / 本地文件 / 扫码」，
JSON 数组与单对象均可；`bookSourceUrl`、`bookSourceName` 为必填校验字段，模板已满足）。

- **方式 A（最简单，无需生成脚本）**：测试网站内置 `/sources.json`，会按请求 Host
  动态替换占位符。在应用「导入网址」填：`http://<网站地址>:<端口>/sources.json`，
  确认页勾选全部 11 个「QA网络-*」书源导入。
- **方式 B（生成脚本 + 本地文件）**：
  ```bash
  python -X utf8 scripts/booksource_test_site/gen_book_sources.py --port 18931
  ```
  输出在 `scripts/booksource_test_site/out/`（11 个单书源 + `all_sources.json` 合并数组）。
  把 `all_sources.json`（或想导入的单个文件）传到设备（如 `adb push out/all_sources.json
  /sdcard/Download/`），在应用「导入 → 本地文件」选择该文件。
  局域网地址变化后重跑脚本重新生成即可。

导入后建议在书源管理里确认 11 个书源都在「QA网络测试」分组下且已启用。

## 四、测试网站端点清单

| 端点 | 行为 |
|---|---|
| `/` | 端点索引页 |
| `/search/utf8?q=` | UTF-8 搜索页，响应头声明 `charset=utf-8`；2 本书（QA测试书一/二） |
| `/search/gbk?q=` | GBK 字节搜索页；**响应头不声明编码**，页内 `<meta charset="gbk">` 声明 |
| `/search/gbk-bare?q=` | GBK 字节搜索页；**响应头与页内均无声明**，附长中文填充文本（统计探测） |
| `/search/bodyjs?q=` | 搜索页，说明段与两本书书名中共 **3 处** `QA-BODY-MARK` 标记（说明段排在书名之前；供 bodyJs 全局替换验证） |
| `/book/1.html`、`/book/2.html` | 书籍详情页（UTF-8）：class.name/author/intro + class.toc 链接 |
| `/toc/1.html`、`/toc/2.html` | 目录页（UTF-8）：`ul#list > li > a` |
| `/chapter/1..3.html` | 正文页（UTF-8）：`div#content`，段落含「QA正文标记-章节N-段落M」 |
| `/webjs/search?q=` | 搜索页：书籍列表由页内脚本**延时 400ms** 写入 `#qa-results`；直接请求只能拿到空容器。书二 href 内嵌 WebView 选项（单引号属性包裹 JSON） |
| `/webjs/book1` | 详情页：书名/作者/简介由脚本延时 400ms 写入；直接请求拿不到内容 |
| `/flaky/<search\|book>/<n>` | 该路径**前 n 次请求返回 503**（体 `QA-FLAKY-FAIL`），之后返回正常页面（search=搜索页、book=书籍详情页）。计数器按路径累计 |
| `/flaky/reset` | 重置全部失败计数器（重测重试用） |
| `/echo/headers?q=` | 把服务器收到的**每个请求头**渲染成一条 `class.book` 搜索结果（名称为 `头名: 值`） |
| `/echo/json` | 收到的全部请求头（JSON） |
| `/jsapi/gbk-text` | GBK 字节纯文本，无任何编码声明（脚本编码识别验证） |
| `/jsapi/big5-text` | Big5 字节纯文本（繁体中文），无任何编码声明（脚本第四级探测验证，步骤 5 第二轮新增） |
| `/jsapi/sjis-text` | Shift_JIS 字节纯文本（日文），无任何编码声明（同上） |
| `/jsapi/flaky-text` | 第 1 次请求 503，之后 200（体 `QA-FLAKY-OK-重试成功`）（脚本重试验证） |
| `/jsapi/echo` | 收到的全部请求头 JSON（脚本自定义头验证） |
| `/slow/<秒>` | 等待 0..30 秒（越界夹取）后返回 UTF-8 搜索页 |
| `/qa/<任意>` | 书源 `bookSourceUrl` 占位页（恒 200，书源校验/唯一键用） |
| `/sources.json` | 按请求 Host 动态替换占位符后的全部书源 JSON 数组 |

**代理模式（不占额外端口）**：请求行为绝对形式 URI（`GET http://host/path HTTP/1.1`）时按正向
HTTP 代理处理。目标主机以 `.invalid` 结尾（QA 专用不可解析测试域）→ 回环到本站处理并注入
请求头 `X-QA-Via-Proxy: 1` 作为「经过代理」标记；其它主机 → 尽力转发（仅 http）。
可用 curl 直接模拟：`curl -x http://127.0.0.1:18931 "http://qa-proxy-target.invalid:18931/echo/headers"`。

## 五、测试书源与验证点对照

搜索关键词统一建议用 `QA`（ASCII，避免 URL 中文编码干扰；关键词不要包含逗号）。

| 书源 | 验证功能 | 操作 | 预期结果（判定标准） |
|---|---|---|---|
| QA网络-基本UTF8 | 基本规则全链路 + UTF-8 | 搜索 QA | 2 本书；书一详情/目录(2章)/正文正常，正文含 QA正文标记 |
| QA网络-GBK-meta声明 | 编码识别第 3 级（meta） | 搜索 QA | 书名/作者为正确中文（乱码=失败）；后续页面正常 |
| QA网络-GBK无声明 | 编码识别第 4 级（统计探测） | 搜索 QA | 书名/作者为正确中文。若 meta 源正常而本源乱码 → 探测级问题 |
| QA网络-WebView脚本页 | `webView`/`webJs`/`webViewDelayTime`（搜索级 + 详情级） | 搜索 QA；打开书二 | 搜索返回「WebView渲染书一/二·QA」两本（脚本渲染内容经 WebView+webJs 取得）；书二详情显示脚本渲染的书名/作者/简介，目录可进。普通 HTTP 直接请求这些页面拿不到内容，故结果出现即证明 WebView 路径生效 |
| QA网络-失败重试 | `retry`（搜索级 + 详情级） | 先访问 `/flaky/reset`，再搜索 QA；打开书二 | 网站日志出现 FLAKY 503×2 后 200；搜索最终返回 2 本；书二详情正常打开。若不消费 retry：搜索无结果（503 体进解析得空列表）而非报错 |
| QA网络-请求头回显 | 自定义请求头 + 代理伪头/CookieJar 标记头不出网 | 搜索 QA | 结果列出服务器收到的全部请求头：应有 `X-QA-Custom: qa-header-ok`、`User-Agent: QA-Legado-Test/1.0`；**不应有** proxy、CookieJar 条目；Accept/Keep-Alive 等默认头属正常 |
| QA网络-bodyJs加工 | `bodyJs` 响应体加工（正则 `/g` 全局替换） | 搜索 QA | 书名为「QA-BODYJS-OK测试书一/二」（页面 3 处标记全部被替换）。若书名仍为 QA-BODY-MARK=bodyJs 未执行或只换了首处（`String.replace` 不带 `/g` 仅替换第一处，而说明段恰在书名之前，会被先换掉造成误判）；无结果/报错=执行异常 |
| QA网络-dnsIp自定义解析 | `dnsIp` 自定义域名解析 | 搜索 QA | 正常返回 2 本（`.invalid` 域名经 dnsIp 直达）。报 DNS/解析错误=未消费。**已知边界**：书详情链接未带 dnsIp，打开详情会失败——预期行为，本源只验搜索路径 |
| QA网络-代理请求 | `proxy` 被消费 + 代理配置不作为请求头外发 | 搜索 QA | 结果含 `X-QA-Via-Proxy: 1`（经代理模式到达）且日志有 PROXY-MODE 行；结果中**不应有** proxy 条目。若报 DNS 解析错误=proxy 未被消费（.invalid 域名直连必失败） |
| QA网络-慢响应 | 慢响应等待 | 搜索 QA，计时 | 约 6 秒后返回 2 本（单源 30s 预算内）；日志有 SLOW 行。延伸：改 `/slow/35` 可观察超时行为 |
| QA网络-脚本请求一致性 | 脚本内 `java.ajax`：编码识别/重试/请求头与主流程一致 | 搜索 QA → 打开书一详情 | 书名=「JS编码检测[正确中文]」；作者=「JS重试检测[QA-FLAKY-OK-重试成功]」（重测前先 `/flaky/reset`；显示 QA-FLAKY-FAIL 或 [ERROR] = 脚本路径未消费 retry）；简介=「JS请求头检测 X-QA-Js-Header=js-ok / UA=...」。注：书名/作者为 `<js>` 拼接规则，若字段为空且网站日志无对应请求，多为规则 JS 语法错误被应用静默吞掉（并非请求未发出） |
| QA网络-脚本WebView与dnsIp | 脚本内 `java.ajax` 的 URL 选项 `webView`/`webJs`/`webViewDelayTime` 与 `dnsIp`（步骤 5 第二轮新增） | 搜索 QA → 打开书一详情 | 书名=「JS-WebView检测[含 QA测试书二 …]」（脚本渲染内容经 WebView+webJs 取得；提示「无 WebView 通道订阅者」= 无 WebView 能力环境，明确报错不静默回退属预期）；作者=「JS-dnsIp检测[OK]」（`.invalid` 域名经 dnsIp 直达；FAIL 且含 resolve/DNS 字样 = 脚本路径 dnsIp 未消费） |
| QA网络-ajaxTestAll批量检测 | 脚本内 `java.ajaxTestAll(urls, timeout)` 批量检测（步骤 5 第二轮新增：统一请求路径/并发 4/保序/失败不中断/错误码近似） | 搜索 QA → 打开书一详情 | 书名形如「ajaxTestAll[状态/耗时=200@正数 200@正数 200@正数 0@-3 Big5解码=OK SJIS解码=OK DNS项=-3]」（Big5/SJIS 两项同时验证脚本路径第四级探测与统一路径贯通；DNS 项 callTime=-3 为错误码近似映射） |

建议验证顺序：基本UTF8 → GBK 两源 → 请求头回显 → bodyJs → 重试 → 慢响应 → WebView → dnsIp → 代理 → 脚本请求一致性 → 脚本WebView与dnsIp → ajaxTestAll批量检测。

## 六、已知边界与不确定的写法（如实登记）

1. **搜索路径高级选项的版本依赖**：搜索路径消费六选项（webView/webJs/webViewDelayTime/bodyJs/
   dnsIp/proxy）对应「批2C」接线（`rust/legado-ffi/src/api/search.rs` 注释「批2C：接通书源 URL
   高级请求设置」，2026-12-27 时点存在于工作区、尚未提交）。**若被测构建早于该接线**，
   searchUrl 带选项的书源（WebView/重试/bodyJs/dnsIp/代理）会表现为「选项被忽略」；
   此时详情级变体仍可验证主流程：WebView 源的书二（href 内嵌选项）、重试源的书二
   （href 内嵌选项）走的是详情抓取路径（批2a 已提交，2.0.521 验收过）。
   `retry` 在搜索路径早已消费（P2-19 批3），不受此影响。
2. **href 内嵌 URL 选项 JSON**（重试书二、WebView 书二）：用单引号 HTML 属性包裹含双引号的
   JSON，依赖规则解析器（scraper/html5ever）对属性值的常规解析 + `AnalyzeUrl.split_url_option`
   对首个 `,{...}` 的分离（已核对 `rust/legado-parser/src/analyze_url.rs` 实现，逻辑上成立），
   但**未在设备上实测过这种写法**；若这两个变体异常而 searchUrl 级选项正常，优先怀疑此处。
3. **WebView 源 webJs 返回值**：`document.documentElement.outerHTML` 返回整页 HTML（含
   `<script>` 源码文本），规则按 CSS 选择器取元素不受脚本文本影响；但**未实测**应用 WebView
   通道对含脚本页面的回传形态。若详情解析异常，可把 webJs 改为
   `document.getElementById('qa-book-detail').outerHTML` 缩小返回面再试。
4. **脚本路径第四级解码与主流程实现已统一**（步骤 5 第二轮，2026-12-27）：两条路径现均用
   chardetng 统计探测（此前 `java.ajax` 路径为 encoding_rs「严格 UTF-8 → GB18030 无损试解码」
   近似）。GBK/Big5/Shift_JIS 文本两者均应正确还原；解码入口同批对齐了前导 UTF-8 BOM 剥离
   （上游 `Utf8BomUtils.removeUTF8BOM` 语义）。若仍出现两路径结果不一致请如实记录。
5. **`/flaky` 计数器持续累计**：一次搜索消耗失败额度后，重复搜索直接命中 200。每轮重测前
   访问 `/flaky/reset`（或重启网站）。`/jsapi/flaky-text` 同理（第 1 次请求后复位）。
6. **代理模式仅支持 http 明文**：不模拟 CONNECT/https 代理；`.invalid` 测试域的「代理解析」
   是回环模拟（注入 X-QA-Via-Proxy 标记），不是真实 DNS 行为。
7. **dnsIp 源只验搜索**：搜索结果中的相对链接仍解析到 `.invalid` 域名且不带 dnsIp，
   打开详情会失败——这是设计内行为，不是缺陷。
8. **URL 选项与关键词的逗号冲突**：`split_url_option` 按**首个**逗号分离选项，搜索关键词含
   逗号会破坏分离；本工具包约定关键词只用 `QA` 等不含逗号的 ASCII 串。
9. **`respondTime`/`weight` 等排序字段未设置**：沿用应用默认值；书源校验（若有入口）会请求
   `bookSourceUrl`（`/qa/<名>` 占位页恒 200），校验通过不代表规则正确，规则以本表人工判定为准。
10. **GBK 无声明页的探测命中率**：chardetng/近似探测对短文本可能误判，`/search/gbk-bare`
    已附约 300 字中文填充；仍乱码时先确认 meta 源正常，再考虑文本量因素。

—— 测试准备子代理 + 工具｜2026-12-27