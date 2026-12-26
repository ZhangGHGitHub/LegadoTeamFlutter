# 后续重构修改计划（基于 2026-12-26 全面审核）

> 依据：[AUDIT_20261226_SUMMARY.md](AUDIT_20261226_SUMMARY.md) 及六份分线报告（基线 HEAD `bb5713dc34` / 2.0.520+521；审核提交 `c0c7affd4f`）。
> 地位：本文件是批 1~8 的任务书级实施计划；**开放状态与进度只维护于 `REFACTORING_ACTIVE_PLAN.md`**，本文件不另设状态源，批次关闭后在 ACTIVE_PLAN 回写。
> 排序逻辑：**先修基准可信度（批1）→ 再修书源兼容率（批2，重构核心目标）→ 补用户可见功能（批3/4）→ 工程可信度与兼容面（批5/6）→ 文档卫生（批7 穿插）→ 裁决项（批8）**。

---

## 批次总览

| 批次 | 内容 | 对应审核项 | 预估 | 并行度 | 契约变更 | 实机验证 |
|---|---|---|---|---|---|---|
| 批1 | 契约文档对齐 + 全量签名门禁 | P0-1 | 0.5~1 天 | 1 线 | 文档修正（无行为变更） | 不需要 |
| 批2a | AnalyzeUrl 选项族消费链（webView/proxy/bodyJs/dnsIp） | P1-1/P1-2 | 1.5~2.5 天 | 与 2b 并行 | **是**（透传字段，契约先行） | 需要（书源对拍） |
| 批2b | JS `java.ajax` 族对齐 AnalyzeUrl 语义 + 解码回退 | P1-3 | 1~1.5 天 | 与 2a 并行 | 否（内部行为） | 需要（书源对拍） |
| 批3 | 高亮标签规则 + 标签分组规则 + 入口语义修正 | P0-2/P1-6 | 2~3 天 | Rust 线 + UI 线（契约冻结后并行） | **是**（新增 CRUD） | 需要（对拍参考版） |
| 批4 | 换源迁移选项面板 + 同名冲突 Sheet（5 入口） | P1-5 | 2~3 天 | 1~2 线 | 可能（迁移选项落库） | 需要 |
| 批5 | Mock 语义收敛 6 类 + 偏差集中登记 | P1-7 | 1~2 天 | 1 线（震动面大） | 否 | 不需要（全量 flutter test） |
| 批6 | RAR 导入 + JS 宿主 API 补齐（19 个分批） | P1-4/P2-4 | 2~3 天 | 2 线（RAR / JS API 互不重叠） | RAR 可能（FFI 面） | 需要（RAR 实机） |
| 批7 | 文档卫生回销（ACTIVE_PLAN 9 处 + UI 清单 10 行 + README 版本） | P3 | 0.5 天 | 1 线（可与任何批并行，纯文档） | 否 | 不需要 |
| 批8 | 裁决项 D1~D6 + BgText（G6，无需裁决可直接排） | D1~D6/P2-2 | 依项 | 裁决后定 | 依项 | 依项 |

**每批固定义务**：① pubspec patch 递增 + CHANGELOG + `assets/updateLog.md` 双同步；② 凡 Rust 改动必须重建三 ABI `.so` 并跑 `rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"`（防 .so 陈旧假通过）；③ 高风险改动（FFI 契约/公共 API/跨模块）提交前取 code-reviewer 结论；④ 实机验证走 MuMu「Test测试」实例，端点以当次 `MuMuManager.exe info -v all` + adb 实测为准；⑤ CI 已覆盖项（analyze/test/cargo test）不重复派角色，以 CI 结果为准。

---

## 批1：契约文档对齐 + 全量签名门禁（P0-1，最优先）

**目标**：让 `docs/API_CONTRACT.md` 重新成为可信赖的冻结基准，并由测试程序化守住。

**范围**（文件面集中，单线即可）：
- `docs/API_CONTRACT.md`（20 处签名回改 + §1.6/§1.6.1 补登 + §2.41 补签名 + 计数口径统一 353/348/354）
- `flutter_legado/test/unit/api_contract_test.dart`（扩展冻结面）
- 如需解析脚本，落 `flutter_legado/tool/` 或测试内联

**任务分解**：
1. 按线3 报告清单逐处处理 20 处签名漂移。**对齐方向原则：以 `book_api.dart` 实际签名回改文档**（代码已经实机验证）；若个别处代码签名本身不合理（如 `cacheDownloadProgress(int taskId)` 与任务 ID 语义），先登记、不擅自改代码——改签名属契约变更需单独裁决。
2. §1.6 非 Result 豁免补登 5 个（`set_cache_dir`/`search_cancel`/`search_pause`/`search_resume`/`apply_replace_rules_to_source`）；§1.6.1 注入数 6→7（补 `set_cache_dir`）。
3. §2.41 五行补齐签名信息。
4. 契约测试扩展：新增「§2.x 签名列 vs `book_api.dart` 解析比对」程序化断言（全量 53 章节），使任何一处漂移在 `flutter test` 即红。
5. 统一 BookApi 计数口径（文档叙述 353 vs 348 vs 附录 354），以程序化计数为准。

**验证（DoD）**：`flutter test test/unit/api_contract_test.dart` 全绿（含新断言）；`flutter analyze` 0 issues；文档计数经独立脚本复核。

**原因**：契约是双轨开发唯一冻结基准；当前漂移方向（文档落后于代码）证明人工登记守不住，必须程序化钉死，否则批2a/批3 的契约变更会继续叠加在漂移地基上。零用户可见风险，先行无代价。

---

## 批2a：AnalyzeUrl 选项族消费链（P1-1/P1-2）

**目标**：书源 URL 选项 `webView`/`webJs`/`webViewDelayTime`/`bodyJs`/`dnsIp` 与 `proxy` 从「只解析」变为真实生效。

**范围**：`rust/legado-parser/src/analyze_url.rs`（已有字段）、`rust/legado-ffi/src/api/web_book.rs`（请求构建消费）、`rust/legado-net/`（proxy/dns 接入）、`rust/legado-ffi/src/ffi.rs`（如需透传字段）、Dart 侧 WebView 回流链（`platform_bridge_service.dart` 等）。

**任务分解**：
1. **先行核查**（0.5 天，必须先做）：批33~38 已交付 Dart 侧 WebView 回流链（cookie 持久化 + WebView 回流），核对其触发条件与数据通道——确认 `use_web_view` 是否已某通道间接消费，避免重复建设。产出核查结论后再定实现方案。
2. `proxy` 接主链：`web_book.rs:1144-1149` 自述未接处接入 reqwest proxy 构建；参考版语义见 `AnalyzeUrl.kt`。
3. `bodyJs`/`dnsIp` 消费：bodyJs 经 JS 引擎求值后作请求体；dnsIp 接自定义 DNS 解析（可复用 R06 的 `RepoDnsResolver` 抽象思路）。
4. `use_web_view`/`web_js`/`web_view_delay_time` 透传：按核查结论走——FFI 返回结构加标记字段（**契约变更，先更新 API_CONTRACT.md**）由 Dart 侧既有 WebView 链消费。
5. 每项配回归测试（解析→消费断言）。

**验证（DoD）**：`cargo test` 相关域全绿；选 2~3 个使用 proxy/webView 选项的真实书源与参考版实机对拍出书结果；契约变更经 code-reviewer。

**原因**：这批选项是书源作者处理反爬/特殊请求的常规手段，缺失意味着一类书源在我方行为偏离原版且无从排查。proxy 只在 RSS 列表生效是明显的接线遗漏。

## 批2b：JS `java.ajax` 族对齐 AnalyzeUrl 语义（P1-3）

**目标**：书源脚本内发请求的语义与主链一致。

**范围**：`rust/legado-js/src/` 网络宿主（`network.rs:594-690`）、`rust/legado-net/src/client.rs:1300-1325`（响应解码）。**与批2a 文件面不重叠**（2a 动 parser/web_book，2b 动 js/net），可并行；派单时显式写明边界。

**任务分解**：
1. `java.ajax/connect/httpGet/httpPost` 等改经 `AnalyzeUrl` 构建（首选）或逐项对齐 6 个语义点：`charset`/`type:hex`/`retry`/`proxy`/`data:` URL/模板求值。
2. 响应解码补 meta 标签/chardet 回退（对齐原版 `Res.body` 的编码探测）。
3. 回归测试：每个语义点至少一例（含 hex 解码、GBK 页面 meta 探测）。

**验证（DoD）**：cargo test 全绿；已知用 ajax 的书源（台账中有记录）与参考版对拍。

**原因**：JS ajax 与主链分叉意味着「搜索能出书、脚本内请求却变形」，这类问题用户报障后极难定位；统一走 AnalyzeUrl 后语义只维护一份。

---

## 批3：高亮标签规则 + 标签分组规则（P0-2/P1-6）

**目标**：补齐参考版 `HighlightTagRule`（书籍详情标签按正则高亮）与 `TagGroupRule`（标签正则自动归组），修正入口语义错位。

**契约先行**：新增规则 CRUD FFI 方法（更新 `API_CONTRACT.md`，计数与附录同步），冻结后 Rust 线与 UI 线并行。

**任务分解**：
1. Rust 线：规则表与仓储（参考版语义见 `BookInfoViewModel.kt:1307`、`GroupManageSheet.kt:261`、`Book.kt:450`）；求值逻辑（标签正则匹配）。
2. UI 线：书籍详情页标签高亮渲染；规则管理屏（或并入既有规则管理）；「我的→高亮标签规则」入口修正——实现真能力后名实相符；文本高亮规则（HighlightRule）入口保持原名不变。
3. TagGroupRule：分组管理内嵌标签正则自动归组。

**验证（DoD）**：单测 + widget；实机与参考版对拍详情页标签高亮效果（同书同源）；契约测试计数同步。

**原因**：用户可见功能缺失（参考版有）；且当前入口名实不符（点「高亮标签规则」进文本高亮规则）属误导。

## 批4：换源迁移选项面板 + 同名冲突 Sheet（P1-5，**依赖裁决 D4**）

**目标**：对齐参考版 `BookshelfConflictController/Sheet`：加入书架同名冲突时提供「共存/迁移」，迁移覆盖进度/分组/封面/分类/备注/作者/阅读设置 7 项；接入搜索/发现/详情/首页/换源 5 处入口。

**任务分解**：
1. Dart：冲突检测（同书名+作者）+ 迁移选项 Sheet + 5 入口接线（当前换源只有原版式高级开关）。
2. Rust/DB：迁移执行（进度/分组/备注等列的合并写）；若需新 FFI 则契约先行。
3. 与 D2（`Book.remark` vs `book_memos`）联动：迁移面板兼容备注字段口径。

**验证（DoD）**：widget 测试覆盖冲突三分支（无冲突/共存/迁移逐项）；实机对拍参考版换源迁移后数据完整性。

**原因**：换源是阅读器高频操作，迁移缺失意味着用户进度/分组/备注在换源时静默丢失风险；参考版 5 处共用证明其为高频路径。

---

## 批5：Mock 语义收敛（P1-7）

**目标**：消除「测试全绿但实机翻车」的 Mock 分叉。

**范围**：`flutter_legado/lib/src/services/mock_book_api*.dart`（震动面大——555 个测试文件依赖 Mock，**单线执行，不与 UI 功能批并行**）。

**任务分解**（线3 报告 6 类逐项）：
1. `importBooks` 真实入内存库而非只返回长度；
2. `backup/restore/backupInspect` 至少校验文件存在与格式，不再假成功；
3. `getChapterContent*` 区分 raw/净化语义，无数据时按真实语义抛错；
4. `getChapters` 补懒解析行为；
5. `updateBook` 实现保护列合并；
6. `searchBooks` 尊重 `sourceUrls`、`searchMultiStream.has_more` 按页计算。
7. 无法低成本对齐项在 Mock 文件头集中登记「已知偏差清单」。

**验证（DoD）**：`flutter test` **全量**回归（Mock 改动会震动大批 widget 测试，必须全跑，不许只跑相关文件）；analyze 0。

**原因**：Mock 是 555 个测试文件的地基；地基语义与真实 FFI 分叉，则 CI 绿的可信度被稀释——本项目已有多起「测试绿、实机红」先例。

## 批6：RAR 导入 + JS 宿主 API 补齐（P1-4/P2-4）

**两线并行（文件面不重叠）**：
- **6a RAR**：解除 `legado-book/src/archive.rs:571,711` 的 Android/iOS 条件编译桩；评估 Rust unrar crate vs 平台通道（参考版 Android 用 libarchive）；实机验证 RAR 书籍导入/列表。
- **6b JS API**：19 个缺失宿主 API 按书源使用频率分两批补（HMacHex、3 个压缩字节优先；15 个 deprecated 加密族评估后登记「有意不对齐」）；`cache`/`cookie` 辅助方法补齐。

**验证（DoD）**：cargo test；RAR 实机导入验收；JS API 以真实书源脚本验证。

---

## 批7：文档卫生回销（穿插执行，纯文档）

1. ACTIVE_PLAN 9 处正文 vs 尾部口径冲突回销（清单在线4 报告 §三）；
2. `UI_SCREEN_DIFF_INVENTORY_20260907.md` §十「未做」表 10 行回销（9 行闭环、1 行改判 ⛔）；
3. README.md:71 版本行同步（2.0.514+515 → 当前值）——**建议立即顺手执行，不等批次**；
4. R43 描述修正（真实剩余为 1-6/2-10 两处部分态，非 1-15/1-16）。

**原因**：「正文滞后」已三次复发（2026-10-26、2026-11-13、本次），失真台账会持续误导后续盘点。

---

## 批8：裁决项（D1~D6 裁决后插入对应位置）

| 裁决 | 若批准 | 建议插入位置 | 预估 |
|---|---|---|---|
| D1 首启 4 页引导 | 新建 onboarding 流（隐私→WebDAV→书库→主题） | 批4 之后（独立 UI 批） | 2~3 天 |
| D2 书籍备注口径 | 建议维持 `book_memos` + 迁移面板兼容 `remark` | 随批4 联动 | 0（并入批4） |
| D3 智能伴生分组 | DB 种子 + 查询 + 书架分组 UI | 批3 之后（与分组规则同域） | 1~2 天 |
| D4 换源迁移面板 | 即批4 本身 | 批4 | 见批4 |
| D5 Web 服务自启开关 | 设置项 + 启动链接线 | 任何窗口期（改动小） | 0.5 天 |
| D6 AI 栈子能力 | 维持暂缓；AI 摘要（R42 已授权子项）单独排期 | 主线收口后 | 5~8 天 |
| —（无需裁决）BgText 背景文字样式 | 双基准均有的对齐项，直接排 | 批3/4 之间的 UI 窗口 | 0.5~1 天 |

---

## 执行约束（派单红线）

1. **并行上限 6**，但构建争抢控制：同时跑 `cargo test --workspace` 的线 ≤2；`flutter test` 并发抢 `GeneratedPluginRegistrant.java` 时等 30~60 秒重试。
2. **文件避让**：批2a/2b 已按 parser+web_book vs js+net 切分；批3 Rust/UI 线在契约冻结后并行；批5 单线独占 Mock 文件；`app_strings.dart`/`pubspec.yaml` 等热点文件同一时刻只允许一个子代理改动（版本递增统一由该批收尾提交做）。
3. **契约变更三批（2a/3/4）必须先更新 API_CONTRACT.md 并冻结，再实施代码**；批1 完成前不启动任何契约变更批。
4. **实机对拍口径**：凡「对齐参考版」项，验收须同机三包（我方/原版/参考版 kazusa）对拍，端点当次实测。
5. **批次关闭**：验证证据（CI 运行号/实机报告路径/审查结论）写入 ACTIVE_PLAN 尾部日志并回销正文状态（防第四次「正文滞后」）。

---

编写者：主代理（ZCode）｜ 2026-12-26 ｜ 依据六路只读审查分报告与总报告编制
