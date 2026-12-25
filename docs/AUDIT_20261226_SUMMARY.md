# 全面审核总报告：参考版（legado-with-MD3）基线的 Rust 重构进度与缺陷（2026-12-26）

> 审核基线：我方 HEAD `bb5713dc34`（2.0.520+521，SCHEMA 120）；参考版本地克隆 `main@701943e704`（version 3.26.19 口径）；Android 原版 `legado-upstream` main@`531f9fbf07`（语义交叉核对）。
> 方法：6 路并行只读审查子代理 + 主代理抽核。所有结论要求附「文件:行号 / 提交号 / 命令输出」证据；主代理对两路最严重的发现做了独立复核（均属实，见 §六）。
> 分线报告（同目录，合计 1702 行）：
> 1. [AUDIT_20261226_UI_COVERAGE.md](AUDIT_20261226_UI_COVERAGE.md) — 参考版 UI 覆盖度（线1）
> 2. [AUDIT_20261226_RUST_CORE_COVERAGE.md](AUDIT_20261226_RUST_CORE_COVERAGE.md) — Rust 核心语义覆盖（线2）
> 3. [AUDIT_20261226_FFI_CONTRACT.md](AUDIT_20261226_FFI_CONTRACT.md) — FFI 契约健康度（线3）
> 4. [AUDIT_20261226_KNOWN_DEFECTS_RECHECK.md](AUDIT_20261226_KNOWN_DEFECTS_RECHECK.md) — 已知缺陷台账 HEAD 复核（线4）
> 5. [AUDIT_20261226_REF_NEW_GAPS.md](AUDIT_20261226_REF_NEW_GAPS.md) — 参考版新增差集（线5）
> 6. [AUDIT_20261226_ENG_GATES.md](AUDIT_20261226_ENG_GATES.md) — 工程门禁与发版就绪（线6）

---

## 一、总体进度结论

| 维度 | 结论 | 证据来源 |
|---|---|---|
| 参考版 UI 功能面覆盖 | 69 个功能面：**✅ 47（68%）/ 🟡 13（19%）/ ❌ 3（4%）/ ⛔ 6（有意不做或待裁决）**；✅+🟡 = 87% | 线1 |
| Rust 核心语义覆盖 | 授权主线核心约 **90%**（加权 91%）：8 域中 ✅2（规则引擎、搜索生命周期）/ 🟡6 / ❌0，无 P0 缺口；若含参考版独有扩展（41 张表口径）约 65~70% | 线2 |
| Rust 测试基线 | 5,176 个测试函数（4625 `#[test]` + 551 `#[tokio::test]`）；未发现生产路径假成功 | 线2 |
| FFI 契约与绑定 | 342 个 FFI 导出 **0 孤儿**、Dart 三端（BookApi 353 ⊆ RustApi 372 ⊆ MockBookApi 371）参数/返回语义差异 0；FRB content hash 双端一致（192145144）、三 ABI `.so` 新鲜（REUSE） | 线3 |
| 已知缺陷台账 | 当前 HEAD 真实未关闭：**P0 = 0、P1 = 0**、P2 × 2（均为硬件阻塞：TTS 发声/生物识别）、P3 × 13（维护登记 + 外部素材阻塞 + 待排期） | 线4 |
| 工程门禁 | CI 主链（rust-ci / flutter-ci / integration-smoke）全绿；`cargo audit` 豁免 9 条有效；本地 HEAD 已全部推送 fork | 线6 |
| 未授权偏离 | **未发现**：授权 5 项（LargeTitle/颜文字/热力图/AI 摘要/角色卡·相关书）之外无参考版与原版都不存在的功能 | 线5 |

**一句话结论**：以参考版为基线的重构主体已收口（UI 87% 有实现、Rust 核心 ~90%、缺陷无 P0/P1 在案），剩余缺口集中在：① 书源请求链深层语义（Rust 侧最大缺口群）；② 若干参考版独有能力（多需用户裁决）；③ 契约文档与 Mock 的工程可信度。

---

## 二、缺陷与缺口总表（跨线合并去重，按优先级）

### P0（影响基准可信度 / 用户可见功能缺失）

| # | 项 | 来源 | 现状证据 |
|---|---|---|---|
| P0-1 | **契约文档 20 处签名漂移**：§2.x 签名列与 `book_api.dart` 实际不一致（如 `cacheDownloadProgress`/`Cancel` 契约写 `String taskId`，实现为 `int`/FFI `i64`；`saveChapterContent` 契约多出 BookApi 未透出的可选参；`webbookChapters` 漏 2 个可选参等）；契约测试只冻结 §2.52/§2.53，CI 拦不住其余 | 线3（主代理抽核属实：`API_CONTRACT.md:1614` vs `book_api.dart:1185` vs `ffi.rs:2748`） | 20 处清单见线3 报告 |
| P0-2 | **高亮标签规则（HighlightTagRule）缺失 + 入口语义错位**：「我的→高亮标签规则」实际进入文本高亮规则屏（`highlight_rules_screen.dart`），参考版的标签规则（书籍详情页标签按正则高亮，`BookInfoViewModel.kt:1307`）完全未实现 | 线1 | 参考版 `ui/highlightTagRule/`；我方全库零命中 |

### P1（语义缺口 / 兼容率风险）

| # | 项 | 来源 | 影响 |
|---|---|---|---|
| P1-1 | **AnalyzeUrl 选项族只解析不消费**：`webView`/`webJs`/`webViewDelayTime`/`bodyJs`/`dnsIp`（`legado-parser/src/analyze_url.rs:239-251` 定义解析；全 Rust 工作区零消费点——主代理抽核属实）。注意：批33~38 已交付 Dart 侧 WebView 回流链，需核对该标记是否经其他通道间接消费 | 线2 | 依赖这些选项的书源请求形态行为偏离原版 |
| P1-2 | **书源请求链 `proxy` 不生效**：仅 RSS 列表消费（`rss/request.rs:252-258`），`web_book.rs:1144-1149` 自述未接 | 线2 | 需代理的书源在主链失效 |
| P1-3 | **JS `java.ajax/connect/httpGet` 绕过 AnalyzeUrl**：缺 `charset`/`type:hex`/`retry`/`proxy`/`data:`/模板求值；响应解码无 meta/chardet（`network.rs:594-690` → `client.rs:1300-1325`） | 线2 | 书源脚本内发请求与原版语义分叉 |
| P1-4 | **RAR 导入/列表为条件编译桩**（`legado-book/src/archive.rs:571,711`），参考版 Android 经 libarchive 可用 | 线2 | RAR 书籍导入不可用 |
| P1-5 | **换源迁移选项面板缺失**（双路独立发现）：参考版 `BookshelfConflictController/Sheet` 被搜索/发现/详情/首页/换源 5 处共用，带 7 项迁移选项；我方零命中 | 线1 + 线5(G4) | 换源/加书架冲突时用户数据（进度/分组/备注）无迁移选择 |
| P1-6 | **TagGroupRule 标签分组规则缺失**：参考版分组管理内嵌标签正则自动归组（`GroupManageSheet.kt:261`），我方全库零命中 | 线1 | 自动分组能力缺失 |
| P1-7 | **Mock 6 类高风险分叉**：`importBooks` 不入库只返回长度；`backup/restore/backupInspect` 假成功不校验文件；`getChapterContent*` 占位正文不抛错；`getChapters` 不懒解析；`updateBook` 无保护列合并；`searchBooks` 忽略 `sourceUrls` 且 `searchMultiStream.has_more` 恒 true | 线3 | 测试全绿但实机翻车的温床；widget 测试证据可信度受损 |

### P2（参考版独有/待裁决为主）

| # | 项 | 来源 | 备注 |
|---|---|---|---|
| P2-1 | 首次启动 4 页引导（隐私→WebDAV→书库目录→主题） | 线1 + 线5(G1) | 参考版独有，**需用户裁决** |
| P2-2 | 背景文字样式 BgText 配置 | 线5(G6) | **双基准都有**，我方 `reader_theme_screen.dart:15` 注释自认未实现——属对齐项，无需裁决 |
| P2-3 | 换源冲突共存/迁移、智能伴生分组、`Book.remark`（vs 原版 `book_memos`）、Web 服务随启动自启 | 线5(G2/G3/G7) | 参考版独有或双基准分歧，**均需用户裁决** |
| P2-4 | 19 个 JS 宿主 API 名缺失（15 deprecated 加密 + HMacHex + 3 压缩字节）；`cache`/`cookie` 辅助方法缺 | 线2 | 低频率兼容面 |
| P2-5 | 字段未建模：`HttpTTS.speed/synthesisThreadCount`、`RssSource.redirectPolicy`、`Book.listIntro`；阅读记录 `readRecordDetail`/`readRecordSession` 未建模 | 线2 | DB/契约面 |
| P2-6 | 角色/事件/知识 5 页仅角色卡落地；朗读配音/BGM/音效/云 TTS 体系；缓存管理排序；目录卷折叠；阅读记录图表；RSS RedirectPolicy UI | 线1 | 部分实现项明细见线1 |
| P2-7 | server 自研校验仍用简化 `source_checker`（与 legacy 完整链分叉）；zip 恢复跳过 5 个设置文件；原版 WS `/searchBook` 未挂载；`contentBatch` 未实现 | 线2 | 细节见线2 §P2 |

### P3 / 工程卫生

- 台账维护登记项：R21（HLS 章锁）、R28（split_url_option 有意差异）、R31（旧 cache 键孤儿）、R35（测试抖动防护）——维持登记（线4 复核属实）
- 外部阻塞项：R36/R37（无 TTS/指纹硬件）、R38（实网素材）、R39/R40（Apple 设备/签名）、R42（AI 摘要子项待排期）、R43（深色参考截图剩 2 处部分态）
- **文档口径回销**（线4）：ACTIVE_PLAN 正文 vs 尾部日志 **9 处硬冲突**（GLOBALCOMP、B4/B5、引擎兼容第二批、2.0.325 待办、低优候选 1/2、动态取色、iOS 口径、引擎对账）；`UI_SCREEN_DIFF_INVENTORY` §十「未做」表 10 行中 9 行已闭环、1 行应改判 ⛔
- README.md:71 版本行滞后（2.0.514+515 → 应 2.0.520+521）（线6）
- `.audit_tmp_20261226/` 审查临时目录待清理（线6）

---

## 三、待用户裁决项（汇总）

| # | 裁决点 | 背景 | 建议 |
|---|---|---|---|
| D1 | 首启 4 页引导是否实施 | 参考版独有（782 行），原版无 | 建议实施（新用户首次配置路径是参考版体验的一部分）；如认为超出重构范围可登记不做 |
| D2 | 书籍备注口径：`Book.remark`（参考版，全链展示/编辑/迁移）vs `book_memos`（原版，我方已实现） | 双基准分歧 | 建议维持 book_memos + 在换源迁移面板（若做）中兼容 remark 字段 |
| D3 | 智能伴生分组（在读/未读/已读/连载已读/完本已读，DB 种子 + 查询） | 参考版独有 | 建议实施，P2；书架分组体验直接相关 |
| D4 | 换源迁移选项面板（7 项迁移 + 5 入口共用冲突 Sheet） | 参考版独有，P1-5 同项 | 建议实施——这是 P1 级用户数据保护面 |
| D5 | Web 服务随应用启动自启开关 | 参考版独有（`webServiceAutoStart`） | 建议实施，P3，改动小 |
| D6 | AI 栈子能力细化（供应商/模型预设、提示词、AI 对话推理/分支/工具确认、阅读器 AI 动作、书架 AI 自动分组、翻译） | 已授权 AI 摘要改写，其余子项未逐项授权 | 建议维持暂缓；AI 摘要子项（R42）单独排期 |

---

## 四、后续重构修改建议（跨线合并，含原因）

> 排序原则：先修「基准可信度」（不修则后续所有对齐工作踩在漂移的地基上），再修「书源兼容率」（重构核心目标），再补「用户可见功能」，最后「工程卫生」。

### 批1（建议最先做）：契约文档对齐 + 签名门禁（P0-1）
- **做什么**：按 `book_api.dart` 实际签名回改 `API_CONTRACT.md` 20 处；把契约测试的签名冻结面从 §2.52/§2.53 扩展到全 §2.x（或至少扩展到一个程序化「签名列 vs book_api.dart 解析比对」断言）；补登 §1.6 非 Result 豁免 5 个（`set_cache_dir`/`search_cancel`/`search_pause`/`search_resume`/`apply_replace_rules_to_source`）与 §1.6.1 第 7 个注入。
- **原因**：契约文档是双轨开发唯一冻结基准。当前 20 处漂移意味着任何按契约写代码的跨轨开发会写出类型错误的调用；且漂移方向（文档落后于代码）说明靠人工登记已守不住，必须程序化钉死。
- **契约流程**：文档回改属契约修正，需按契约冻结流程登记；不涉及 FFI 行为变更。
- **工作量**：0.5~1 天。零用户可见风险。

### 批2：书源请求链语义补齐（P1-1/P1-2/P1-3）
- **做什么**：① `use_web_view`/`web_js`/`web_view_delay_time`/`body_js`/`dns_ip` 从「只解析」接到消费链——`use_web_view` 透传到 FFI 返回值或经 Dart 侧既有 WebView 回流链消费（先与批33~38 回流链核对通道）；② 书源主链接 `proxy`；③ `java.ajax` 族复用 `AnalyzeUrl` 构建（或至少对齐 charset/hex/retry/proxy/data:/模板求值六个语义点）+ 响应解码补 meta/chardet 回退。
- **原因**：这是 Rust 侧最大的语义缺口群，直接决定书源兼容率（重构的核心目标）。JS ajax 与主链分叉意味着同一书源「搜索能出书、脚本内请求却变形」，排查极其困难。
- **契约影响**：①可能需要在 FFI 返回结构增加字段（契约新增，先更新 API_CONTRACT.md）；②③为 Rust 内部行为，零契约变更。
- **工作量**：2~4 天，建议拆两个子批（主链选项 / JS ajax 对齐）。

### 批3：高亮标签规则 + 标签分组规则（P0-2/P1-6）
- **做什么**：实现 `HighlightTagRule`（书籍详情标签按正则高亮）数据链与 UI；修正「我的→高亮标签规则」入口语义（或改名避免与文本高亮规则混淆）；实现 `TagGroupRule` 自动归组。
- **原因**：参考版用户可见功能缺失；且当前入口名实不符属误导（用户点「高亮标签规则」看到的却是文本高亮规则）。
- **契约影响**：预计新增 FFI（规则 CRUD），需契约先行。
- **工作量**：2~3 天。

### 批4：换源迁移面板 + 同名冲突处理（P1-5，依赖 D4 裁决）
- **做什么**：实现冲突 Sheet（共存/迁移）与 7 项迁移选项，接入搜索/发现/详情/首页/换源 5 个入口。
- **原因**：用户阅读进度/分组/备注在换源时的保护面；参考版 5 处共用说明是高频路径。
- **工作量**：2~3 天。

### 批5：Mock 高风险分叉收敛（P1-7）
- **做什么**：6 类分叉逐项处理——`importBooks` 真实入内存库；`backup/restore` 至少校验文件存在与格式；`getChapterContent*` 区分 raw/净化并在无数据时按真实语义抛错；`searchBooks` 尊重 `sourceUrls`、`has_more` 按页计算。无法低成本对齐的，在 Mock 文件头集中登记「已知偏差清单」。
- **原因**：当前 widget 测试在 Mock 上全绿，但 Mock 语义与真实 FFI 分叉意味着「测试通过 ≠ 实机正确」；本项目已有多起「模拟器/测试绿、实机红」先例。对齐 Mock 语义比补更多测试用例收益更高。
- **工作量**：1~2 天。零契约变更。

### 批6：RAR 支持与 JS 宿主 API 补齐（P1-4/P2-4）
- **做什么**：Android/iOS 解除 RAR 条件编译桩（评估引入 Rust 侧 unrar 或平台通道）；19 个 JS API 按频率分批补（deprecated 加密族可登记不对齐）。
- **原因**：RAR 是参考版可用的导入格式；JS API 缺失影响个别书源脚本。
- **工作量**：RAR 1~2 天（含实机验证）；JS API 1 天。

### 批7：文档卫生回销（P3）
- **做什么**：ACTIVE_PLAN 9 处正文回销；UI 差异清单 §十 10 行回销；README 版本行同步；删除 `.audit_tmp_20261226/`。
- **原因**：「正文滞后」已三次复发（2026-10-26、2026-11-13、本次），失真台账会持续误导后续盘点（本次线4 就实证了 R43 描述失真）。
- **工作量**：0.5 天，纯文档。

### 批8（待裁决后排期）：D1~D6 参考版独有项
按 §三裁决结果分别立项；BgText（P2-2）无需裁决可直接排入。

---

## 五、发版/交付就绪判断（线6）

- **Android 侧技术门禁已就绪**：CI 三主链绿、`.so` 三 ABI 新鲜（指纹 REUSE）、audit 豁免有效、版本三处一致（pubspec/CHANGELOG/updateLog）。
- **全平台发版暂不满足**：① `ios-build` 最近一次失败为 macOS runner 容量不足（非代码问题），需重跑取绿；② `flutter-release` 尚无 tag 发版运行证据；③ README 版本行待同步。

## 六、主代理抽核记录

| 抽核项 | 结果 |
|---|---|
| 线3「`cacheDownloadProgress` 契约 String vs 实现 int/i64」 | **属实**：`API_CONTRACT.md:1614`（String taskId）vs `book_api.dart:1185`（int）vs `ffi.rs:2748`（i64） |
| 线2「`use_web_view` 只解析不消费」 | **属实**：字段定义于 `legado-parser/src/analyze_url.rs:239`，全 rust/ 工作区消费点零命中（target 除外） |
| 线4「已关闭项 12 个提交散列验证」 | 采信（线4 已逐项 `git cat-file` 验证，结论与近期提交记录一致） |

## 七、分线报告索引与可信度说明

六份分线报告均只读产出、未改代码（`git status` 仅新增报告文件）。线2 声明的总体完成度（~90%）为代码覆盖度判断，**不等于实机行为 parity**；UI 侧的一比一视觉 parity 以 `SCREEN_1TO1_PARITY_LEDGER_20260914.md` 台账为准（本次未重采截图）。本报告所有「待裁决」项在裁决前不构成实施承诺。

---

编写者：主代理（ZCode）汇总，基于线1~线6 只读审查分报告 ｜ 2026-12-26
