# 第二梯队批次 1 调研：数据字段、界面、接口与服务端（9 项）

> 日期：2026-12-27 ｜ 性质：只读调研，未修改任何源码
> 范围：`REFACTORING_NEXT_BATCHES_20261226.md`「第二梯队」一节（第 246-253 行）中指定的 9 项，逐项对照 2026-12-26 审核报告原始描述、当前代码、原版基准（`legado-upstream`）与参考版基准（`legado-with-MD3`，HapeLee MD3 重构版）。
> 重要更正（影响多项归属判断）：**任务描述中称 `speed`/`synthesisThreadCount`/`redirectPolicy`/`listIntro`/`readRecordDetail`/`readRecordSession` 为「原版」字段，经逐文件核实，这六个字段/表全部是参考版独有，原版（upstream）代码中不存在**（核实证据见各项）。审核报告本身的归属是正确的（均标注「参考版」）。反向地，**`contentBatch`/`maxBatchSize` 批量正文是原版独有能力，参考版没有**（参考版全仓 grep `contentBatch|maxBatchSize` 零命中）。

---

## 结论总表

| # | 项 | 结论 | 需要用户决定 | 大致工作量 |
|---|---|---|---|---|
| 1 | HttpTTS 语速与合成线程数 | 需要实现（字段透传部分可直接做；**合成消费语义两基准不同，需裁决**） | 是（消费语义） | 字段透传 0.5~1 天；消费另计 |
| 2 | RSS 源重定向策略 | 需要实现（**参考版独有，按红线默认不新增，需裁决**） | 是 | 1.5~3 天 |
| 3 | 书籍 listIntro 字段 | 需要实现（**参考版独有，需裁决**；与 D2 备注裁决相邻） | 是 | 0.5~1 天 |
| 4 | 阅读记录明细与会话 | 需要实现（**参考版独有重构，范围需裁决**；数据层可独立于界面先行） | 是（范围） | 仅数据层 2~4 天；含 UI 更大 |
| 5 | 缓存管理排序 | 需要实现（**两基准做法不同且用户可感知，需裁决**） | 是 | 0.5~1.5 天（裁决后） |
| 6 | 目录分卷折叠 | 卷折叠**可直接实现**（两基准都有，纯 Dart）；多层级 tocLevel 折叠为参考版独有，需裁决 | 部分（仅多层级部分） | 卷折叠 0.5~1 天；多层级另计 1~2 天 |
| 7 | 服务端书源校验统一 | 需要实现（审核建议明确，零契约变更） | 否 | 1~2 天 |
| 8 | WebSocket 搜索接口挂载 | 需要实现（两基准都有原版协议） | 否 | 0.5~1.5 天 |
| 9 | 批量获取正文接口 | 需要实现（原版对齐项，参考版无此字段不构成冲突） | 否（体量建议单独排期） | 3~5 天 |

9 项均**未完成**，全部需要实现；其中 1/2/3/4/5 项含需要用户裁决的语义分叉，6 项的卷折叠部分、7/8/9 项不需要裁决即可开工。

---

## 项 1：朗读源的语速与合成线程数（HttpTTS.speed / synthesisThreadCount）

### 1.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:60`（P2-5）：「字段未建模：`HttpTTS.speed/synthesisThreadCount`、`RssSource.redirectPolicy`、`Book.listIntro`……」
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:139`（G-08）：「`HttpTts` 缺 `speed`、`synthesisThreadCount`（参考 `HttpTTS.kt:35-46`；我方 `misc.rs:352-379`、`schema.rs:776-792`）；影响：参考版 `httpTTS.json` 导入丢两字段、逐源语速与合并发上限不生效。」同文件 `:247`（缺口表）、`:414-417`（SUG-08 建议）。

### 1.2 我方现状（已重新核实，未实现）

- Rust 模型 `rust/legado-core/src/models/misc.rs:352-379`：`HttpTts` 共 13 个字段（id/name/url/contentType/pauseDuration/concurrentRate/loginUrl/loginUi/header/jsLib/enabledCookieJar/loginCheckJs/lastUpdateTime），**无 `speed`、无 `synthesisThreadCount`**。
- DB DDL `rust/legado-db/src/schema.rs:794-812`（`CREATE_HTTP_TTS`）：无对应两列。
- Dart 模型 `flutter_legado/lib/src/models/misc.dart:167-187`（`HttpTts`）：同样无两字段。
- 合成路径：`rust/legado-core/src/tts_speak.rs:47-55`（`build_speak_url`）的 `{{speakSpeed}}` 取值由调用方传入；Dart 侧 `flutter_legado/lib/src/providers/audio/audio_notifier.dart:1117,1306,1628` 统一传 `state.config.speed`（**全局朗读设置**，无按引擎源级语速）。
- 全仓 grep `synthesisThreadCount|synthesis_thread_count` 在 Rust/Dart 零命中；无「按源合成并发配额」机制（我方合成为逐段同步 FFI `tts_speak`，`rust/legado-ffi/src/api/tts_speak_api.rs:57`）。

### 1.3 基准语义

**原版（upstream）：HttpTTS 实体没有这两个字段。** `legado-upstream/app/src/main/java/io/legado/app/data/entities/HttpTTS.kt` 全文核实无 `speed`/`synthesisThreadCount`；全仓 grep `synthesisThreadCount` 零命中。原版合成语速取**全局设置**：`HttpReadAloudService.kt:180`（`speechRate = AppConfig.speechRatePlay + 5`）、`:499`（`AnalyzeUrl(httpTts.url, speakText = speakText, speakSpeed = speechRate, ...)`）、`:730`。即：原版语义 = 所有引擎共用全局语速进合成 URL，无源级语速、无源级并发。

**参考版（legado-with-MD3）：两字段均为参考版新增。**
- 实体 `app/src/main/java/io/legado/app/data/entities/HttpTTS.kt:35-46`：`speed: Int? = null`（注释：源级语速 0..80，实际倍速 `(speed+5)/10`，null 用默认值 5 即 1 倍速）；`synthesisThreadCount: Int = 1`（注释：源自己声明的合成并发上限 1..8；`MAX_SYNTHESIS_THREAD_COUNT = 8` 见 `:56`）。JSON 导入 `:79-81`：`speed = doc.readInt("$.speed")`、`synthesisThreadCount` 越界收敛到 1..8、缺省 1。
- 语速消费：`app/src/main/java/io/legado/app/help/readaloud/playback/HttpTtsAudioSynthesizer.kt:86`——合成请求 `speakSpeed = (source.speed ?: 5) + 5`（**整数**，源级；全局语速不参与合成）。`HttpReadAloudService.kt:148-152`——播放端变速倍率 `synthesisSpeed = ((httpTts?.speed ?: DEFAULT_TTS_SPEED=5) + 5) / 10f` 再乘全局倍率 `globalPlaybackSpeed`（`:145-146`，全局语速只在播放端变速，`:2111` `DEFAULT_TTS_SPEED = 5`）。
- 并发消费：`HttpTtsAudioSynthesizer.kt:63`——`HttpTtsSynthesisLimiter.shared.acquire(source.id.toString(), source.synthesisThreadCount)`，实时/试听/预合成/流式读取共用该源配额（`HttpTTS.kt:41-44` 注释），预合成另受全局上限（`HttpReadAloudService.kt:158-159` `synthesisConcurrency()`）。

### 1.4 与基准的差异（逐条）

1. 我方 `HttpTts` 模型/DB 列/Dart 模型均缺两字段 → 导入参考版导出的 `httpTTS.json` 会丢这两字段（serde 缺键默认，不报错但丢失）。
2. 我方合成语速只用全局值——与**原版**语义一致，与**参考版**（源级语速进合成、全局语速只进播放端变速）不同。
3. 我方完全没有「按源合成并发配额」概念——两基准中只有参考版有；原版无对应物。
4. 我方无参考版的 `HttpTtsSynthesisLimiter` 等价物，`synthesisThreadCount` 即使建模也无现成消费点。

### 1.5 实施方案

分两半：

**A. 字段透传（两基准无冲突，可先做，不需要裁决）**
- `rust/legado-core/src/models/misc.rs::HttpTts`：增 `speed: Option<i32>`（serde `rename="speed"`，缺键 None）与 `synthesis_thread_count: i32`（serde `rename="synthesisThreadCount"`，缺键默认 1）。
- `rust/legado-db/src/schema.rs::CREATE_HTTP_TTS`：增两列；`SCHEMA_VERSION`（当前 122，见 `rust/legado-db/src/migration/` 目录最新 `companion_groups_v122.rs`）122→123，新增迁移模块（仿 `migration/read_record_v113.rs` 的幂等 ALTER TABLE 写法）。
- `rust/legado-db` httpTts 仓储的读写映射补两列（`rust/legado-ffi/src/api/http_tts_api.rs` 的 DTO/序列化经 serde 自动透传，无需新增 FFI 方法）。
- Dart `flutter_legado/lib/src/models/misc.dart::HttpTts` 增两字段（freezed，注意 `json_serializable` 重新生成）；朗读引擎编辑界面（`flutter_legado/lib/src/screens/read_aloud_settings_screen.dart`）是否暴露编辑控件待定（见风险）。
- **接口契约**：`docs/API_CONTRACT.md` §2.25「HTTP TTS（7 个方法）」（第 1243 行起）——`httpTtsAdd/httpTtsUpdate` 等 JSON 透传语义不变、方法数不变，但需在 §2.25 或模型说明区补登 `HttpTts` JSON 新增两可选键（缺键默认语义：`speed`→null、`synthesisThreadCount`→1）。属加法式字段变更，不破坏现有调用方。
- 测试：Rust 单测（JSON 往返、缺键默认、越界收敛 1..8 若在后端做）；Dart 单测（模型解析）；备份恢复回归（`httpTTS.json` 导入导出带两字段）。

**B. 合成消费（需要裁决，见 1.6）**
- 若裁决「源级语速进合成」（参考版语义）：Dart `audio_notifier.dart` 调 `ttsSpeak` 处（`:1117,1306,1628`）改为 `speed = engine.speed != null ? (engine.speed! + 5) : 全局值`——**注意两基准的全局/源级分工不同**，需要用户确认组合方式；`tts_speak` FFI 签名 `(text, engine_url, speed)` 不变，无契约签名变更。
- 若裁决「实现源级并发配额」：我方无共享合成器，需要在 Dart 音频层或 Rust 侧新建按源配额门（工作量大，且与现有逐段同步 FFI 架构冲突），**不建议第一批做**，建议只登记。

### 1.6 风险与不确定点 / 是否需要用户决定

- **需要用户决定**：① 合成语速语义——原版（全局语速进合成 URL）与参考版（源级语速进合成、全局语速只影响播放变速）不同，且用户设置全局语速后两者合成结果可感知地不同（例如全局 1.5 倍速时原版合成 URL 带 speakSpeed=15，参考版带 10）；② `synthesisThreadCount` 是否只透传不消费（我方无对应机制，消费需新建配额体系）。审核 SUG-08（`AUDIT_20261226_RUST_CORE_COVERAGE.md:417`）本身也注明「可能需要用户确认默认值」。
- 不确定点：我方朗读引擎编辑 UI 是否有位置放源级语速控件（未逐行核对 `read_aloud_settings_screen.dart` 的引擎编辑表单）。

---

## 项 2：RSS 源的重定向策略（RssSource.redirectPolicy）

### 2.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:60-61`（P2-5/P2-6）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:140`（G-15）：「`RssSource` 缺 `redirectPolicy`（参考 `RssSource.kt:117`；`redirect_policy` 在 Rust 全仓零命中）；影响：RSS 阅读器跨源重定向策略设置丢失/不生效（参考独有较新功能）。」同文件 `:209`、`:259`、`:456-458`（SUG-15，明确「需用户裁决（参考版独有，按红线默认不新增）」）。
- `docs/AUDIT_20261226_UI_COVERAGE.md:77`（#58）、`:131`、`:258-261`（P2-5，UI 侧建议）。

### 2.2 我方现状（已重新核实，未实现）

- `rust/legado-core/src/models/rss_source.rs`：`RssSource`（第 7 行起）字段核实**无 `redirect_policy`**；全仓 grep `redirect_policy|redirectPolicy` 在 Rust 零命中（与审核一致）。
- `rust/legado-db/src/schema.rs` rssSources DDL 无对应列。
- Dart 侧 `flutter_legado/lib/src/models/` 的 RssSource 模型无该字段；RSS 阅读界面（`flutter_legado/lib/src/screens/rss_screen.dart`、`browser_screen.dart`）无重定向策略设置。我方 RSS 站内阅读经 `rust/legado-ffi/src/api/rss_web_bridge.rs`（2082 行）WebView 桥，未见导航拦截策略接口（未确认桥是否支持拦截——见风险）。

### 2.3 基准语义

**原版：无此功能。** `legado-upstream/app/src/main/java/io/legado/app/data/entities/RssSource.kt` 核实无 `redirectPolicy`；全仓 grep 零命中。原版 RSS 阅读 WebView 不做重定向策略控制。

**参考版：完整功能，参考版独有。**
- 实体 `legado-with-MD3/app/src/main/java/io/legado/app/data/entities/RssSource.kt:116-117`：`@ColumnInfo(defaultValue = "ASK_CROSS_ORIGIN") var redirectPolicy: String = "ASK_CROSS_ORIGIN"`（用户控制的重定向，按源持久化）。
- 枚举 `app/src/main/java/io/legado/app/ui/rss/read/RedirectPolicy.kt`：6 个值——`ALLOW_ALL`（允许所有跳转）/`ASK_ALWAYS`（总是询问）/`ASK_CROSS_ORIGIN`（跨域询问）/`ASK_SAME_DOMAIN_BLOCK_CROSS`（同域询问，跨域拦截）/`BLOCK_CROSS_ORIGIN`（拦截跨域）/`BLOCK_ALL`（拦截所有）；`fromString` 未识别值回退 `ALLOW_ALL`（注意：与实体默认 `ASK_CROSS_ORIGIN` 不同，回退口径偏宽松）。
- 执行点 `app/src/main/java/io/legado/app/ui/rss/read/RssReadWebController.kt:87`（`redirectPolicyProvider`）、`:132-146`（`shouldOverrideUrlLoading` 两 overload）、`:283-320`（按 6 值分支：ALLOW_ALL 放行、BLOCK_ALL 拦截、ASK_* 弹询问、BLOCK_CROSS_ORIGIN 跨域拦截；`:326` 还与源脚本 `shouldOverrideUrlLoading` 联动）。
- 持久化 `app/src/main/java/io/legado/app/data/dao/RssSourceDao.kt:131-132`（`UPDATE rssSources SET redirectPolicy=...`）、`data/repository/RssRepository.kt:47-49`、`ui/rss/read/ReadRssViewModel.kt:379-382`。
- UI 入口 `app/src/main/java/io/legado/app/ui/rss/article/RssSortScreen.kt:227-249`：源主菜单下拉「重定向策略」，逐项选择即写库并更新内存。

### 2.4 与基准的差异（逐条）

1. 我方模型/DB/JSON 均无该字段 → 导入含 `redirectPolicy` 的 RSS 源 JSON 会丢字段。
2. 我方 RSS 阅读无重定向策略能力（原版也没有，故对原版对齐无缺口；只对参考版对齐有缺口）。
3. 参考版 UI 是 6 选（审核 P2-5 建议里写「三选（全部允许/仅本站/全部拒绝）」，与参考版实际 6 值不符——以参考版代码为准）。

### 2.5 实施方案（若裁决做）

- Rust：`models/rss_source.rs` 增 `redirect_policy: String`（serde `rename="redirectPolicy"`，缺键默认 `"ASK_CROSS_ORIGIN"`，对齐实体默认值）；`schema.rs` rssSources 增列 + 迁移（幂等 ALTER TABLE，默认值 `'ASK_CROSS_ORIGIN'`）；rss 仓储读写映射补列（`rust/legado-ffi/src/api/rss.rs` 的源 CRUD JSON 透传，无需新增 FFI 方法，或按需增 `setRssRedirectPolicy(sourceUrl, policy)` 单键写——若增方法则契约先行）。
- 契约：`docs/API_CONTRACT.md` §2.5「RSS 源操作」（第 729 行起）补登 RssSource JSON 新键与默认值；若增单键写方法则补方法行与计数。
- Dart：RssSource 模型增字段；RSS 源菜单加策略选择 UI；**关键缺口**：策略要作用于 RSS 阅读 WebView 的导航拦截——我方 Flutter WebView 经平台桥（`flutter_legado/lib/src/services/platform_bridge_service.dart` 链路），需先确认桥是否支持 `shouldOverrideUrlLoading` 等价的导航回调与「询问/拦截」动作；若不支持需平台通道扩展（Android/iOS 两端），这是本项工作量的主要不确定源。
- 测试：Rust 单测（字段往返、缺键默认）；Dart widget 测试（菜单选择、持久化调用）；集成测试需真机/模拟器 WebView 验证拦截行为。

### 2.6 风险与不确定点 / 是否需要用户决定

- **需要用户决定**：参考版独有功能（审核 SUG-15 明确「按红线默认不新增，需用户裁决」）；原版无此能力，不存在「对齐原版」的必要性，做与不做都是产品选择。
- 不确定点：我方平台 WebView 桥的导航拦截能力未确认（决定 UI 之外还要不要动平台层）；参考版 `fromString` 回退 ALLOW_ALL 与实体默认 ASK_CROSS_ORIGIN 的口径不一致，实现时需选定一种（建议跟实体默认）。

---

## 项 3：书籍的 listIntro 字段

### 3.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:60`（P2-5）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:34`、`:138`（G-07）：「`Book` 缺 `remark`、`listIntro`（对照参考版 `Book.kt:73,138`；`BookDao.kt` 用于简介兜底 `ifnull(customIntro, ifnull(listIntro, intro))`）；`books` 表 DDL（`schema.rs:198-242`）无对应列；影响：参考版书架字段/简介兜底不可复用，三方备份恢复丢字段。」同文件 `:246`（缺口表）、`:409-412`（SUG-07）。

### 3.2 我方现状（已重新核实，未实现）

- Rust `rust/legado-core/src/models/book.rs:213-216`：只有 `intro`、`customIntro`，无 `listIntro`（也无 `remark`——remark 属 D2 待裁决，不在本项）。
- DB `rust/legado-db/src/schema.rs` books 表 DDL（约 230-231 行）：只有 `intro TEXT`、`customIntro TEXT`，无 `listIntro` 列。
- Dart `flutter_legado/lib/src/models/book.dart:293`：有 `customIntro`，无 `listIntro`。
- 展示兜底：我方是两级 `customIntro ?? intro`——`flutter_legado/lib/src/screens/bookshelf_screen.dart:3225-3227`、`book_info_screen_builders.part.dart:2263`、`edit_book_info_screen.dart:62`。无 listIntro 层。

### 3.3 基准语义

**原版：无此字段。** `legado-upstream/app/src/main/java/io/legado/app/data/entities/Book.kt` 核实只有 `intro`（:68）、`customIntro`（:70）；全仓 grep `listIntro` 零命中。原版展示兜底 `getDisplayIntro() = customIntro 空则 intro`（Book.kt:185）——与我方现状一致。

**参考版：字段 + 三级兜底 + 搜索页简介落库。**
- 实体 `legado-with-MD3/app/src/main/java/io/legado/app/data/entities/Book.kt:138`：`var listIntro: String? = null`，注释（:135-137）说明语义：「简介内容(书源列表/发现规则获取), 与详情规则拿到的 intro 是书源作者写的两条规则, 聚合类书源常把服务状态排版进详情简介, 书架等列表场景优先用这一份」；init 截断 5000 字（:144）。
- 写入点 `app/src/main/java/io/legado/app/data/entities/SearchBook.kt:138`：搜索结果转书籍时 `listIntro = intro`（即搜索页拿到的简介存为 listIntro）。
- 查询兜底 `app/src/main/java/io/legado/app/data/dao/BookDao.kt:119`（及 :161,197,233,274,316,353,391,428,465 共 10 处书架相关查询）：`ifnull(customIntro, ifnull(listIntro, intro)) as intro`。
- 迁移回填 `app/src/main/java/io/legado/app/data/DatabaseMigrations.kt:550-560`：已在书架的书没有 listIntro 时，从 searchBooks 缓存（只保留一天）回填，补不到的回落 intro。
- 其他消费 `data/repository/BookshelfAutoGroupRepository.kt:163`：`(customIntro ?: intro ?: listIntro)`（注意此处分级顺序与 BookDao 不同，是参考版内部又一处不一致，照抄时需分别对齐）。

### 3.4 与基准的差异（逐条）

1. 我方无字段、无列 → 参考版备份/`bookshelf.json` 恢复时 listIntro 丢失。
2. 我方简介兜底只有两级（customIntro→intro），参考版三级（customIntro→listIntro→intro）→ 搜索页有简介但详情规则简介为空的书，我方书架/详情显示空，参考版显示搜索页简介。
3. 我方搜索→书架路径不保存搜索页简介（未确认我方 Rust 搜索落库是否有 SearchBook 等价表携带 intro——我方有 searchBooks 相关表与否未核，实施前需查）。

### 3.5 实施方案

- Rust：`models/book.rs` Book 增 `list_intro: Option<String>`（serde `rename="listIntro"`，缺键 None，截断语义如参考版 5000 可在写入处做）；`schema.rs` books 表增列 + 迁移 123（与项 1 共用一个版本号时注意迁移模块划分）；书架/列表查询映射补兜底链（在 `rust/legado-db/src/repository/book_repository.rs` 的查询 SQL 或映射层实现 `custom_intro → list_intro → intro`，具体落点实施时定）。
- 搜索→书架写入：在书籍入库路径（搜索加书架/批量导入）把搜索结果的 intro 同时写 `listIntro`（需先定位我方 Rust 侧 toBook 等价函数，实施时查 `legado-fetcher`/`legado-ffi` 搜索落库代码）。
- 契约：`docs/API_CONTRACT.md` Book JSON 模型说明区补登新键（加法式，无方法数变化）；若书架查询响应结构变化需注明。
- Dart：`models/book.dart` 增字段；三处展示兜底（bookshelf_screen.dart:3225-3227、book_info_screen_builders.part.dart:2263）按需插入 listIntro 层（edit_book_info_screen.dart:62 是编辑器默认值，是否用 listIntro 待产品确认，建议保持 customIntro??intro）。
- 测试：Rust 单测（JSON 往返、兜底 SQL 三分支）；Dart widget 测试（书架卡片简介显示）；备份恢复回归（含 listIntro 的 bookshelf.json）。

### 3.6 风险与不确定点 / 是否需要用户决定

- **需要用户决定**：参考版独有字段（SUG-07 注明「确认 Flutter 侧是否展示 remark/listIntro（若不展示，至少在 DB/JSON 层透传）」）；与 D2（`Book.remark` vs `book_memos`，`REFACTORING_NEXT_BATCHES_20261226.md:262` 待裁决）同属书籍字段扩展，建议合并裁决以免两次迁移。
- 不确定点：我方搜索落库是否已有携带 intro 的搜索结果表（决定写入点改造范围）；参考版两处兜底顺序不一致（BookDao vs BookshelfAutoGroupRepository）需选定。

---

## 项 4：阅读记录的明细与会话（readRecordDetail / readRecordSession）

### 4.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:60`（P2-5）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:141`（G-29，最完整描述）：「参考版把阅读统计拆成 `readRecord`（复合主键）+ `readRecordDetail`（按日）+ `readRecordSession`（按会话/副本计时）；我方仅有 `readRecord`（13 字段，`read_record_repository.rs:27-99`）+ `readRecordDaily`（全库按日秒数）……无逐书逐日明细/会话时间线/重复会话修复/别名合并。影响：参考版阅读记录页的『字数统计/会话时间线/按书副本计时/重复记录修复』等能力不可用。」同文件 `:54`（域末）、`:272`（缺口表）、`:449-453`（SUG-21，明确「范围需裁决」）。
- 关联登记：`docs/REFACTORING_NEXT_BATCHES_20261226.md:297`——「原版在删除书籍前会把书的章节标题等信息写入阅读记录，我方没有这一步（并入第二梯队的阅读记录一项）」。

### 4.2 我方现状（已重新核实）

**已有：**
- `readRecord` 表 13 字段：`rust/legado-core/src/models/misc.rs:864-891`（deviceId/bookName/author/readTime/lastRead/lastChapterTitle/lastChapterIndex/lastChapterPos/coverUrl/resolvedAuthor/displayBookName/displayAuthor/metadataEditedAt）——与**原版** `ReadRecord.kt`（`legado-upstream/.../data/entities/ReadRecord.kt:22-46`，13 字段含快照/显示名扩展）口径一致。
- `readRecordDaily` 自有表（全库按日秒数，原版与参考版都无同名表）：`rust/legado-db/src/repository/read_record_repository.rs:546-608`（add_daily_seconds/list_daily_year/list_all_daily/restore_daily_seconds）；迁移 `rust/legado-db/src/migration/daily_seconds_v107.rs`、`read_record_v113.rs`。
- FFI：`rust/legado-ffi/src/api/read_record_api.rs`（get_read_records:36 / get_read_time:62 / upsert_read_record:90 / delete:130 / clear:138；另有 daily 查询）。
- Dart 写路径：阅读器 `flutter_legado/lib/src/providers/reader/reader_notifier.dart:980-1001`（`_upReadTime`）→ `rust_api_reader_data.part.dart:676-686`（`putReadRecord` → `readRecordUpsert(bookName, readTime, bookUrl)`）。
- Dart 读路径：`flutter_legado/lib/src/screens/read_record_screen.dart:50-58`（`readRecordDailyList(year)` 热力图）+ `getReadRecords()` 列表。

**没有：**
- 无 `readRecordDetail`、`readRecordSession` 表（全仓 grep 零命中）；无逐书逐日明细；无会话计时；无「字数」概念（grep `readWords|wordCount` 在阅读记录链路零命中；`wordCount` 只存在于章节缓存字段 `book_api.dart:1177-1179`）。
- 无删书前快照写入（原版 `Book.saveReadRecordSnapshot()`，`legado-upstream/.../data/entities/ReadRecord.kt:105-118`，删书调用点 `Book.kt:485`、`BookshelfManageViewModel.kt:14`、`BookSourceChange.kt:10`、`AudioPlayViewModel.kt:192`）——我方删除书籍时阅读记录保留旧值但不补快照（与计划文档 :297 登记一致）。

### 4.3 基准语义

**原版：没有 detail/session 两张表**（全仓 grep `readRecordDetail|readRecordSession` 零命中）。原版只有 `readRecord` 13 字段 + 辅助类型（`ReadRecordBook.kt`/`ReadRecordMerge.kt`/`ReadRecordShow.kt`/`ReadRecordIndex.kt`，用于显示合并与历史页）。原版语义即我方现状的基准：总时长 + 最后阅读 + 章节快照。

**参考版：阅读统计子系统重构（参考版独有）。**
- 表 1 `app/src/main/java/io/legado/app/data/entities/readRecord/ReadRecordDetail.kt:7-30`：表名 `readRecordDetail`，复合主键 `deviceId/bookName/bookAuthor/date`；列 `readTime`（当天总时长）/`readWords`（当天总字数）/`firstReadTime`/`lastReadTime`。
- 表 2 `readRecord/ReadRecordSession.kt:9-47`：自增 id；`deviceId/bookName/bookAuthor/bookUrl`（副本归属，空串=历史未归属）；`startTime/endTime/words`。**注意语义陷阱**：`words` 字段实际存的是 `durChapterIndex`（本次阅读所在章节序号，注释明言「不是字数」，`ReadBook.kt:904-911,938-941,1013-1018` 均传 `durChapterIndex.toLong()`）；`detail.readWords` 只在会话开始日期累加该值（`ReadRecordRepository.kt:405-412`）。即参考版的「字数统计」实际是章节序号口径的近似，不是真实字数——照抄前需向用户说明或改用真实字数（我方章节有 `wordCount`，`book_api.dart:1177`）。
- 会话辅助实体：`readRecord/ReadRecordIdentity.kt`、`ReadRecordAliasDecision.kt`、`ReadRecordRepairReport.kt`、`ReadRecordTimelineDay.kt`、`ReadRecordTimeTotals.kt`、`HomeRecentBookRow.kt`。
- 会话产生（阅读器埋点）`app/src/main/java/io/legado/app/model/ReadBook.kt`：`initReadTime`（:890-914，切书时提交旧会话）、`upReadTime`（:916-944，每次进度更新延长 endTime）、`startAutoSaveSession`（:946-958，`AUTO_SAVE_INTERVAL = 120s` 定时提交，:223）、`commitReadSession`（:963-971）、最短会话门槛 `MIN_READ_DURATION = 10s`（:225,983,1010）。漫画阅读器与听书也写会话（`data/repository/manga/MangaReaderDataRepository.kt:200-201`、`service/readaloud/ReadAloudBookSession.kt:241-255`）。
- 落库事务 `app/src/main/java/io/legado/app/data/repository/ReadRecordRepository.kt:359-417`（`saveReadSession`）：书级 `disableReadRecord` 跳过（:363-368）；书名/作者归一化（:369-372）；未知作者记录自动并入（尊重用户「保留独立记录」决定，:374-391）；幂等去重（:392-403）；跨日拆分 `durationByDate`（:45-63）逐日写 detail（:405-412）；汇总 `updateReadRecord`（:431-452）。
- 合并/修复：连续会话 20 分钟内合并（`ReadRecordSession.kt:9` `CONTINUOUS_READ_SESSION_GAP_MILLIS`）；`mergeIndependentReadRecordsInto`（:703）、`repairDuplicateSessions`（:792）、`repairReadRecordIdentities`（:869）、副本重归属 `reassignBookReadSessions`（:264）。
- UI 消费：`ui/book/readRecord/ReadRecordOverviewViewModel.kt:55`、`ReadRecordViewModel.kt:101-103`（明细+会话时间线）。

### 4.4 与基准的差异（逐条）

1. 缺两张表及全部聚合/合并/修复逻辑（对原版无差异——原版也没有；对参考版全缺）。
2. 我方阅读器无会话计时埋点：只有累计 readTime 落库（`reader_notifier._upReadTime`），无 startTime/endTime/副本维度。
3. 无「字数」统计（两基准中只有参考版有，且其口径是章节序号近似）。
4. 删书前不写章节标题快照（原版有 `saveReadRecordSnapshot`，我方缺——计划文档 :297 已登记并入本项）。
5. 我方 `readRecordDaily`（全库按日秒数）是自有表，参考版明细是**逐书逐日**，两者不可互相替代；热力图数据源需保留。

### 4.5 是否依赖尚未实现的界面（重点回答）

**是，用户可见价值依赖两个尚未实现的界面，但数据层可独立先行：**
- 参考版消费方是「阅读记录概览图表」（`ReadRecordOverviewScreen`，对应我方第二梯队 UI 项「阅读记录图表」= 审核 P2-4，`AUDIT_20261226_UI_COVERAGE.md:253-256`，我方未实现）与「会话时间线」（`ReadRecordViewModel` 消费 `getAllSessions`，我方连页面入口都没有）。
- 我方现有 `read_record_screen.dart` 只用 `getReadRecords` + `readRecordDailyList`，**不消费**明细/会话数据。
- 因此建议拆两步：第一步只做 Rust 数据层（建表、迁移、阅读器埋点写会话/明细、删书快照），零 UI、零 FFI 签名变更（或仅内部），先把数据攒起来；第二步等「阅读记录图表」UI 项排期时再加查询 FFI + 契约 + 界面。若跳过第一步直接等 UI，则历史数据无法回填（参考版迁移也是靠回填，`DatabaseMigrations.kt` 有类似先例）。

### 4.6 实施方案（建议范围，待裁决确认）

- 数据层（第一步）：
  - `rust/legado-db/src/schema.rs` + 新迁移模块（123 或顺延）：`readRecordDetail`（PK deviceId/bookName/bookAuthor/date；readTime/readWords/firstReadTime/lastReadTime）、`readRecordSession`（自增 id + 归属列 + start/end/words）。
  - `rust/legado-db/src/repository/read_record_repository.rs`：会话写入事务（对齐参考版 :359-417 的跳过/归一/去重/跨日拆分/汇总顺序）；20 分钟连续合并；（可选第二批）修复与别名决策。
  - FFI：`read_record_api.rs` 的 `upsert_read_record` 扩展为同时接收会话信息（**签名变更需契约先行**，`docs/API_CONTRACT.md` §2.12「阅读记录（6 个方法）」第 1087 行起；或新增 `readRecordCommitSession(...)` 方法——新增方法同样要补计数）。
  - Dart 阅读器埋点：`reader_notifier.dart` 增加会话开始/延长/提交（对齐 ReadBook 的 10s 门槛、120s 自动提交、切书提交、退出提交）；漫画/听书路径如要对齐需另查我方对应 notifier（未确认，实施时查）。
  - 删书快照（原版对齐部分，不需要裁决）：删书路径前补写章节标题快照到 readRecord（对齐原版 `ReadRecord.kt:105-118`）。
- 查询层（第二步，随图表 UI）：`readRecordDetailList`/`readRecordSessionList` FFI + 契约 + Dart。
- 测试：Rust 单测（跨日拆分、20 分钟合并、幂等去重、书级开关跳过、未知作者并入）；迁移测试（旧库升级回填）；Dart widget 测试（会话埋点触发时机，若可行用 fake clock）。

### 4.7 风险与不确定点 / 是否需要用户决定

- **需要用户决定（范围）**：SUG-21（`AUDIT_20261226_RUST_CORE_COVERAGE.md:449-453`）明确「范围需裁决」——选项：(a) 只落 DB 采集与会话兼容（零 UI 契约变更）；(b) 完整对齐含修复/别名/时间线 UI。建议 (a) 先行。
- 需要说明的语义问题：参考版 `readWords` 实为章节序号近似（4.3 表 2），若用户期望真实字数统计，应改用我方章节 `wordCount`——这是与参考版行为的可感知差异，建议裁决时一并确认。
- 工作量偏大（两表 + 事务逻辑 + 阅读器埋点 + 迁移回填），且触碰阅读器主链路（`reader_notifier`），回归风险中等；建议单独成批，不与字段类小项混排。

---

## 项 5：缓存管理的排序

### 5.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:61`（P2-6「缓存管理排序」）。
- `docs/AUDIT_20261226_UI_COVERAGE.md:26`（#7）：「缺缓存列表排序（`BookCacheListSort`）、下载中/等待/失败分组统计头与『未在书架组』未见」；`:128`；`:243-246`（P2-2）：建议「`offline_cache_screen.dart` 增加排序下拉（默认/书名/进度/更新时间）、下载中/等待/暂停/失败统计头、未在书架组……不触及 FFI」。

### 5.2 我方现状（已重新核实，未实现）

- `flutter_legado/lib/src/screens/offline_cache_screen.dart:109-152`（`_refresh`）：列表 = `api.getBooks()`（书架顺序）过滤音频书后逐本拼缓存数与任务快照，**无排序 UI、无排序逻辑、无统计头**；全文件 grep `sort|排序` 零命中。
- `flutter_legado/lib/src/screens/cache_download_screen.dart`（228 行）：任务列表带状态标签（`:55-63` statusLabel），**无分组统计头**。
- Rust 侧无「显式下载 FIFO 顺序」概念：grep `fifo|explicit_download|download_order` 在 `rust/legado-ffi/src/api/cache_download_api.rs`、`rust/legado-core/src/download_manager.rs` 零命中。

### 5.3 基准语义（**两基准做法不同**）

**原版：缓存管理页复用书架分组排序设置，无独立排序菜单。** `legado-upstream/app/src/main/java/io/legado/app/ui/book/cache/CacheActivity.kt:247-267`（`initBookData`）：按 `AppConfig.getBookSortByGroupId(groupId)`（`help/config/AppConfig.kt:913`）分 5 种——1=最后章节时间降序、2=书名中文比较、3=手动 order、4=max(最后章节时间, 当前章时间) 降序、默认=当前章时间降序。菜单（`res/menu/book_cache.xml`）只有下载/分组/导出等项，**没有排序选项**——排序跟随书架设置。

**参考版：固定确定性排序 + 统计头，无用户可选排序。**
- `legado-with-MD3/app/src/main/java/io/legado/app/ui/book/cache/manage/BookCacheListSort.kt:7-20`（`sortBookCacheItems`）：排序键依次为「显式下载 FIFO 顺序（`CacheBook.explicitDownloadOrder()`，`model/CacheBook.kt:801-803`，底层 `model/cache/ExplicitCacheBookFifo.kt` 的 ArrayDeque 快照）→ 是否正在下载降序 → 已缓存章数降序 → 书名」；文件头注释说明动机：避免按「是否正在下载」排序在 FAB 全局启停时因分批状态刷新导致列表跳动。
- 消费点 `ui/book/cache/manage/BookCacheManageViewModel.kt:859-861`（`sortItems`）。
- 统计头 `BookCacheManageViewModel.kt:864-872`（`buildDownloadSummary`）：「下载中:N | 等待:N | 暂停:N | 失败:N | 已缓存:N」单行摘要。
- 「未在书架组」：参考版缓存 UI 目录 grep「未在书架/notOnShelf/offShelf」零命中——**审核描述中的「未在书架组」在参考版代码中未找到对应物，标记未确认**（可能指书架分组筛选入口，实施前需与参考版实际界面对照）。

### 5.4 与基准的差异（逐条）

1. 我方排序 = 书架列表原序（getBooks），既不是原版的「书架分组排序设置 5 模式」，也不是参考版的「FIFO + 状态」固定序。
2. 我方无下载状态统计头（两基准中参考版有）。
3. 我方无显式下载 FIFO 记录（参考版有专属数据结构）。
4. 审核 P2-2 建议的「排序下拉（默认/书名/进度/更新时间）」与两基准都不完全一致（原版无下拉、参考版无下拉），属审核自创方案，实施前应以基准裁决为准。

### 5.5 实施方案（裁决后）

- 若对齐**原版**：`offline_cache_screen.dart` 读取书架分组排序设置（我方 Dart 侧书架排序设置的存储位置实施时查，应在 bookshelf provider/prefs），按同语义 5 模式排序。纯 Dart，无 FFI。
- 若对齐**参考版**：需要「显式下载 FIFO」——最简做法在 Dart 侧维护（下载入口记录 bookUrl 顺序，内存/持久化均可）；若要求跨进程保序则需 Rust 任务表加序列号列（契约/DB 变更，工作量上升）。再加统计头（数据源：我方 `cacheDownloadList()` 任务快照已有状态字段，`offline_cache_screen.dart:120-131` 已在读，聚合即可）。
- 测试：Dart widget 测试（排序稳定性：下载状态刷新不引起列表跳动——参考版测试 `BookCacheListSortTest.kt:16-44` 可作用例蓝本）；统计头计数测试。

### 5.6 风险与不确定点 / 是否需要用户决定

- **需要用户决定**：两基准做法不同且用户可感知（列表顺序直接可见）。原版=跟随书架排序设置；参考版=固定 FIFO+状态序。审核建议的「排序下拉」两边都不是。建议向用户呈现三种选项。
- 不确定点：「未在书架组」未确认（5.3）；我方书架排序设置的 Dart 存储位置未核。

---

## 项 6：目录的分卷折叠

### 6.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:61`（P2-6「目录卷折叠」）。
- `docs/AUDIT_20261226_UI_COVERAGE.md:46`（#27）：「缺多层级目录与卷折叠（`TocHierarchy`）」（我方 `toc_screen.dart` 卷行 1373-1382、HEAD 无 `tocLevel`/折叠实现）；`:129`；`:248-251`（P2-3）：建议对齐 `TocHierarchy.kt` 的 `filterCollapsedToc`，「需确认 Rust 章节模型是否已返回 `tocLevel`」。

### 6.2 我方现状（已重新核实，部分具备）

- 卷行已有：`flutter_legado/lib/src/screens/toc_screen.dart:1373-1394`——按 `chapter.isVolume` 渲染 `_buildVolumeRow`（不可点、加粗、背景区分），**无点击折叠**。
- 数据：Dart `BookChapter`（`flutter_legado/lib/src/models/book_chapter.dart:12`）有 `isVolume`，**无 `tocLevel`**（全 lib grep `tocLevel` 零命中）；Rust `rust/legado-core/src/models/book_chapter.rs:13-14` 有 `is_volume`，**无 `toc_level`**（全仓 grep `toc_level` 零命中）。
- `readConfig.tocExpanded` 键在我方仅作为「必须保留的键」被注释提及（`toc_screen.dart:825,840,1037`），无消费逻辑。

### 6.3 基准语义

**原版：有卷折叠（两级：卷+章），无 tocLevel。**
- `legado-upstream/app/src/main/java/io/legado/app/ui/book/toc/TocListState.kt`：`collapsedVolumeIndexes`（:19，**内存态**，不跨会话持久）；`toggleVolume`（:127-130）；折叠时隐藏该卷全部子孙（`showNormal` :88-100 的 hidden 集合）；**当前阅读章所在卷强制展开**（`currentPath` :74-83,134）；目录刷新时保留已有折叠状态、清理失效卷 index（:75-84）。
- 默认展开状态来自书籍设置：`ChapterListFragment.kt:196,301,320` 传 `defaultExpanded = book.getTocExpanded()`；`data/entities/Book.kt:221-225,503`——`ReadConfig.tocExpanded: Boolean = true`（每本书持久化，BookDao.kt:446 单键写）。
- 点击卷行切换折叠：`ChapterListFragment.kt:425-431`。
- 原版 BookChapter 无 `tocLevel`（`entities/BookChapter.kt` 只有 `isVolume`:45）。

**参考版：卷折叠 + 多层级折叠（tocLevel），参考版扩展。**
- `legado-with-MD3/app/src/main/java/io/legado/app/ui/book/toc/TocHierarchy.kt:14-50`（`filterCollapsedToc`）：两种场景——①扁平 TXT 分卷（所有 tocLevel=0）仅靠 `isVolume` 界定卷边界；②多层级目录（存在 tocLevel>0）用栈记录被折叠祖先层级，隐藏其后代。同文件 `:54-90`（`reverseTocHierarchy` 按 tocLevel 重建树做层级反转）。
- 折叠状态 `ui/book/toc/TocViewModel.kt:272-273`（`_collapsedVolumes` 内存 Set，不持久化）、`:587-594`（搜索时不折叠、全量显示）。
- `tocLevel` 数据源（参考版写入点）：EPUB `model/localBook/EpubFile.kt:422`（toc 层级）；TXT `model/localBook/TextFile.kt:109-113`（卷=0、卷内章=1 递推）。实体 `entities/BookChapter.kt:45,47`（isVolume + tocLevel）。
- UI：`TocScreen.kt:211,277-282,585,771`（卷行可点折叠、当前卷定位取 `tocLevel` 更浅的候选卷等）。

### 6.4 与基准的差异（逐条）

1. 我方卷行不可折叠（两基准都可折叠）——**对原版、参考版都缺**。
2. 我方无每本书 `tocExpanded` 默认展开设置（原版有，键在我方 readConfig 中已存在但未消费——基础设施已在）。
3. 我方无 `tocLevel`（数据模型 Rust/Dart 双侧都没有）→ 多层级折叠不可行；卷折叠（isVolume 口径）可行。
4. 折叠状态持久性：原版内存态 + 每书默认展开设置；参考版内存态。我方实现时任选其一都与两基准兼容（建议跟原版：内存 Set + tocExpanded 默认值）。

### 6.5 实施方案

**A. 卷折叠（两基准都有，不需要裁决，可先做）——纯 Dart：**
- `flutter_legado/lib/src/screens/toc_screen.dart`：增加 `Set<int> _collapsedVolumes` 状态；`_buildVolumeRow`（:1381-1394）改为可点击（展开/折叠图标 + toggle）；列表构建处过滤被折叠卷的子孙章节（对齐原版 `TocListState.showNormal` 的 hidden 逻辑或参考版 `filterCollapsedToc` 场景①）；当前章所在卷强制展开（原版 `currentPath` 语义）；目录刷新/排序反转（我方已有 `reverseToc`，`toc_screen.dart:836-849`）后清理失效折叠。
- 默认展开：消费 `readConfig.tocExpanded`（原版语义，键已存在；单键写通道已有，`toc_screen.dart:853-860` `_updateReadConfigField`）。
- 测试：widget 测试（点卷行折叠/展开、当前卷不折叠、反转目录后状态清理、搜索时不折叠——搜索时不折叠是参考版行为 :590-592，原版搜索逻辑未核，建议照参考版）。

**B. 多层级 tocLevel 折叠（参考版独有，需裁决）：**
- Rust `BookChapter` 增 `toc_level`（serde camelCase）+ `chapters` 表列 + 迁移；本地书解析写入层级（EPUB 目录层级、TXT 分卷递推——我方对应解析在 `rust/legado-book/src/epub/`、`txt/`，改造点实施时定位）；FFI JSON 自动透传；Dart 模型增字段；`filterCollapsedToc` 栈式算法移植。
- 契约：`docs/API_CONTRACT.md` BookChapter JSON 模型说明补登新键（加法式）。
- 在线书目录一般无层级（tocLevel 全 0），收益主要在 EPUB/分卷 TXT——裁决时可据此取舍。

### 6.6 风险与不确定点 / 是否需要用户决定

- 卷折叠部分**不需要用户决定**（两基准一致能力，我方缺失）。
- 多层级部分**需要用户决定**（参考版独有；涉及 Rust 模型/DB/本地书解析改造，工作量 1~2 天起）。
- 不确定点：我方目录页搜索是否已有（影响「搜索时不折叠」规则落点）；`reverseTocDisplay` 与折叠的交互细节未逐行核对。

---

## 项 7：服务端的书源校验与主流程统一

### 7.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:62`（P2-7「server 自研校验仍用简化 `source_checker`（与 legacy 完整链分叉）」）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:190`（G-13 详述）：自研 REST `POST /api/sources/check`、`/check-batch` 用 `legado_net::source_checker::SourceChecker`（`handlers/source_check.rs:31,81`；`handlers/mcp.rs:1229-1285`），与 legacy 端点/FFI 所用完整四步链（`legado_fetcher::source_check`）**两条实现并存** → 同一书源两种结果、误判二维码风险。同文件 `:52`（域 7）、`:439-444`（SUG-13）、`:483`（清理建议）。

### 7.2 我方现状（已重新核实，未统一）

- 简化链仍在：`rust/legado-server/src/handlers/source_check.rs:31`（`use legado_net::source_checker::{CheckResult, CheckerConfig, SourceChecker}`）、`:81-87`（`create_checker`）；`rust/legado-server/src/handlers/mcp.rs:1229-1285`（批量触发同样 `SourceChecker::with_config`，:1280-1285）。
- 完整链：`rust/legado-fetcher/src/source_check.rs:361`（`run_source_check`）；legacy 端点 `rust/legado-server/src/legacy/source_check_api.rs:117-118`（use）、`:1044`（调用）；FFI `rust/legado-ffi/src/api/source_check_api.rs`（审核记 :204 单源 / :383 流式）。
- 简化链本体：`rust/legado-net/src/source_checker.rs`（`CheckResult`:67、`CancelToken`:238、`CheckerConfig`:269、`SourceChecker`:308；文件头注释自述「参考 Kotlin CheckSource.kt 与 SourceVerificationHelp.kt……增强功能：验证码识别、重定向详情检测」）。

### 7.3 基准语义

- 原版书源校验走完整链（搜索→详情→目录→正文，`SourceVerificationHelp`/`CheckSource`，审核 RUST_CORE_COVERAGE.md:52、:204 已核）。`/api/sources/check` 是我方自研 REST 端点（原版/参考版无此端点），其**语义基准即原版完整链**——SUG-13（:439-444）要求切换。
- 参考版无独立对照（自研面为我方特有），无需分列。

### 7.4 与基准的差异（逐条）

1. 同一书源经 Web 自研 REST 校验与经 App 内（legacy/FFI）校验走两套实现，结果可能不同（简化链假阳/假阴，审核 :441-443）。
2. 简化链未接入完整链的规则级失效分组写回（`legado-fetcher/src/source_check.rs:84-105` 白名单，审核 :52 提及 R09 已修）。
3. MCP 批量校验（`handlers/mcp.rs:1229-1285`）同样用简化链，自动化脚本得到的结论与 App 内不一致。

### 7.5 实施方案

- `rust/legado-server/src/handlers/source_check.rs`：`create_checker` 路径切换到 `legado_fetcher::source_check::run_source_check`（补 server 侧依赖：DB 写回闭包、取消令牌、进度回调——参照 `legacy/source_check_api.rs:1011-1044` 的 deps 组装）；`CheckResult` 响应 schema 做字段映射保持兼容（`/api/sources/check`、`/check-batch` 响应结构不变或注明破坏性变更）。
- `rust/legado-server/src/handlers/mcp.rs:1229-1285`：同切换。
- `rust/legado-net/src/source_checker.rs`：切换后按审核 :483 建议清理——若 `CheckResult`/`CancelToken` 类型仍被 server 引用则保留类型、删除校验逻辑，或整体迁移类型定义；全仓 grep 确认无其他消费方后删。
- 契约：零 FFI 变更；`docs/API_CONTRACT.md` §4「服务端 HTTP 端点」（第 2207 行起）对 `/api/sources/check`、`/check-batch` 补记「校验实现已统一到完整规则链，行为以 App 内校验为准」（若响应字段有变需注明）。
- 测试：Rust 集成测试——同一组书源（正常/失效/二维码/需登录）分别经自研 REST 与 legacy 端点校验，断言结论一致；MCP 批量路径同测；`cargo test` 相关域全绿。

### 7.6 风险与不确定点 / 是否需要用户决定

- **不需要用户决定**（审核 SUG-13 方向明确、零契约变更）。
- 风险：响应 schema 兼容（外部脚本可能依赖现有简化链字段语义）；切换后校验耗时/请求量上升（完整链四步 vs 简化链），批量场景需评估超时与并发；`source_checker.rs` 删除面需全仓确认。

---

## 项 8：WebSocket 搜索接口挂载（原版 `/searchBook`）

### 8.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:62`（P2-7「原版 WS `/searchBook` 未挂载」）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:37`、`:190`（G-11）：「原版 WebSocket `/searchBook`（独立端口 `port+1`）未挂载（`ws/original.rs:137` 明文登记；仅挂 `/bookSourceDebug:357`、`/rssSourceDebug:361`；参考 `KtorServer.kt:164`、原版 `WebSocketServer.kt:33-55`）→ 原版/参考版 Web 图书搜索页调用我方 Web 服务时 404」。同文件 `:250`（缺口表）、`:429-431`（SUG-11）。

### 8.2 我方现状（已重新核实，未挂载）

- `rust/legado-server/src/ws/original.rs:137`：注释明文「`/searchBook` 原版路径本批未挂载（我方 `/ws/search` 保留）」。
- 路由注册 `original.rs:354-361`（`legacy_ws_routes`）：仅 `/bookSourceDebug`（:357）、`/rssSourceDebug`（:361）；未知路径 404「WebSocket route not found」（:353,380）。
- 我方自研搜索 WS 已存在：`rust/legado-server/src/ws/search_ws.rs:79-85`（路径 `/api/ws/search`，自有进度消息协议 `SearchProgress`:22-72）。

### 8.3 基准语义

**原版：**`legado-upstream/app/src/main/java/io/legado/app/web/WebSocketServer.kt:33-55`——独立端口（port+1）上 `openWebSocket` 按 URI 路由三条：`/bookSourceDebug`、`/rssSourceDebug`、`/searchBook`（→ `BookSearchWebSocket`）。
**协议**（`web/socket/BookSearchWebSocket.kt`）：
- 连接后 10 秒内必须收到首包，否则以 PolicyViolation 关闭、原因「认证超时」（:36-47，`AUTH_TIMEOUT_MILLIS = 10_000L` :139）。**注意：首包不是令牌，而是搜索请求本身**——`onMessage`（:69-105）解析 JSON `{"key": "<搜索词>"}`，key 为空则发「不能为空」文案后正常关闭（:82-86）；非 JSON 以 PolicyViolation 关闭（:73-78）。
- 收到 key 后启动 30 秒心跳 ping（:49-59,88-90），执行 `SearchModel.search(...)`（:92-95），搜索范围 `AppConfig.searchScope`（:113）。
- 每源成功即 `send(GSON.toJson(searchBooks))`（:124-126，SearchBook 列表 JSON）；结束正常关闭、原因「Search finish」（:128）；取消关闭原因=异常信息或 Search finish（:130-133）；单连接单搜索（`requestReceived` 后忽略后续消息 :71）。
- **无 `Sec-WebSocket-Protocol: legado.token.*` 子协议鉴权**（与 `/bookSourceDebug` 不同）。

**参考版：**`legado-with-MD3/app/src/main/java/io/legado/app/web/KtorServer.kt:164-165`——`webSocket("/searchBook") { BookSearchWebSocket(this).handle() }`，协议同原版（同名类 `web/socket/BookSearchWebSocket.kt`）。两基准一致，无分叉。

### 8.4 与基准的差异（逐条）

1. 我方原版兼容端口（port+1）上 `/searchBook` 路径 404 → 原版/参考版配套的 Web 图书搜索页无法使用我方 Web 服务（审核 :250）。
2. 我方自研 `/api/ws/search` 协议与原版协议不同（进度消息结构 vs 原版「每源一批 SearchBook JSON + Search finish 关闭」），不能互相替代。

### 8.5 实施方案

- `rust/legado-server/src/ws/original.rs`：`legacy_ws_routes`（:354-361）增挂 `/searchBook`；新建处理模块（或并入 `search_ws.rs` 复用其搜索执行能力——审核 SUG-11 :430 建议「复用现有搜索流能力……按原版协议返回」）：
  - 首包 10 秒超时关闭（原因「认证超时」，PolicyViolation）；首包 JSON `{key}` 解析、空 key/非 JSON 的关闭语义照原版；
  - 搜索执行走 `legado-fetcher` 搜索链（与 legacy 搜索同源），搜索范围对齐 `AppConfig.searchScope` 等价物（我方设置键实施时查）；
  - 每源结果按 SearchBook JSON 键集输出（键名以原版 `SearchBook` 实体为准）；结束关闭原因「Search finish」；30 秒心跳；单连接单搜索。
- 鉴权口径：原版 `/searchBook` **无 token 子协议校验**（8.3）；审核 SUG-11（:430-431）建议「鉴权/协议对齐 `rs/original.rs:9-25` 表（`Sec-WebSocket-Protocol: legado, legado.token.<b64>`；10s 首包；单槽限制）」——**与原版实际代码不一致**（原版该路径不查 token）。建议按原版代码实现（不查 token、只 10s 首包超时），并在实现说明中登记此裁决点；若我方 Web 安全基线要求 token，则需用户确认偏离原版。
- 契约：零 FFI 变更；`docs/API_CONTRACT.md` §4（服务端，:2207 起）WS 部分补登 `/searchBook` 已挂载及协议摘要。
- 测试：Rust 集成测试（tokio/tungstenite 客户端）——10s 无首包关闭、非 JSON 关闭、空 key 关闭、正常搜索流式输出与「Search finish」关闭、心跳；对照原版 Web 页面（若有）手工验证。

### 8.6 风险与不确定点 / 是否需要用户决定

- 基本**不需要用户决定**（两基准协议一致）；唯一悬决点是「是否加 token 校验」（审核建议与原版代码冲突，建议照原版代码，实现时登记）。
- 风险：搜索执行接线的取消/超时语义（原版单槽单搜索）；SearchBook JSON 键集需逐键对照原版实体（实施时以 `legado-upstream/.../entities/SearchBook.kt` 为准）。

---

## 项 9：批量获取正文的接口（contentBatch）

### 9.1 审核报告原始描述

- `docs/AUDIT_20261226_SUMMARY.md:62`（P2-7「`contentBatch` 未实现」）。
- `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:79`（G-10）：「`contentBatch`/`maxBatchSize` 只有模型与入库往返（`legado-core/src/models/rule/content_rule.rs:37-55`；`legado-db/src/repository/book_source_repository.rs:555-581` 测试），执行层无任何 `getContentBatch`/批量正文实现（全仓 grep 零命中；upstream `BookSource.kt:244-258`、`ContentRule.kt:25-26` 有，参考版无此字段）；upstream JS 源校验要求 `maxBatchSize` 与 `getContentBatch` 配对（`JsSourceConfig.kt:182-208`），我方 `legado-js/src/js_source/js_source_config.rs:28-30,230-265` 未校验。」同文件 `:46`（域 1）、`:249`（缺口表）、`:424-427`（SUG-10）。

### 9.2 我方现状（已重新核实，仅模型透传）

- 模型：`rust/legado-core/src/models/rule/content_rule.rs:37-55`——`content_batch: Option<String>`（注释明言「批28：……本批只做字段往返保真（导入/导出/备份/编辑保存不丢），下载功能不实现」）、`max_batch_size: Option<i32>`（「批28b：兼容显式 null、JSON 数字与数字字符串……本批仅保真存储、不做行为」）。
- 执行层：全仓 grep `getContentBatch|content_batch`（除模型/仓储往返外）零命中；`java.cacheContent` 宿主 API 在 Rust 全仓零命中（原版有，`legado-upstream/.../help/JsExtensions.kt:149-152`）。
- JS 源校验：`rust/legado-js/src/js_source/js_source_config.rs` grep `maxBatchSize|max_batch|getContentBatch` 零命中——无配对校验（与审核一致）。
- 消费点：我方批量下载（缓存下载队列）与阅读器逐章抓取路径均无批量分支。

### 9.3 基准语义

**原版（upstream）：完整能力，参考版无。**（参考版全仓 grep `contentBatch|maxBatchSize` 在实体层零命中——参考版不带此字段，导入原版书源 JSON 时该键被忽略。）
- 判定 `data/entities/BookSource.kt:244-258`：`supportContentBatch()`——常规源需 `ruleContent.maxBatchSize > 1` 且 `contentBatch` 非空；JS 源只看 `maxBatchSize`（批量规则是 `getContentBatch` 函数）。`contentBatchSize()`——收敛到 1..`MAX_CONTENT_BATCH_SIZE`（=50，我方模型注释已登记该值），不支持批量时返回 1。
- 入口 `model/webBook/WebBook.kt:512-530`（`getContentBatchAwait`）：JS 源 → `JsSourceBook.getContentBatchAwait`（`model/jsSource/JsSourceBook.kt:150`）；常规源 → `BookContent.analyzeContentBatch`（`model/webBook/BookContent.kt:283-323`）。
- 常规源批量规则语义（`BookContent.kt:288-323`）：规则**只能是 JavaScript**（`<js>`/`@js:` 包裹逐段 eval，或裸 JS 整段 eval；含非 JS 段报「批量正文规则只能包含 JavaScript」:314）；以章节列表为上下文 eval（`analyzeRule.evalJS(rule.rule, chapters)` :316,320）；脚本内对每章调用 `java.cacheContent(chapter, content)` 主动回存（`help/JsExtensions.kt:149-152`——不在批量上下文调用则报错；`model/BatchContentContext.kt:23,42,126` 管理已回存集合、URL 重复时要求传章节对象）；**未回存的章节由调用方按普通单章流程兜底**（`WebBook.kt:516-517` 注释）。每批算一次并发限流（`BookContent.kt:306-307`）。
- JS 源校验 `model/jsSource/JsSourceConfig.kt:182-189`：`config.maxBatchSize` 声明了但脚本缺 `getContentBatch` 函数 → 报错；反之缺 `maxBatchSize` → 报错（必须配对）；`:198-206`：`maxBatchSize` 必须是整数。
- 消费点：批量下载 `model/CacheBook.kt:303-309`（按 `contentBatchSize()` 切批）、`:400`（`WebBook.getContentBatchAwait`）；阅读器 `model/ReadBook.kt:1880-1911`（`supportContentBatch()` 时按 batchSize 分批抓正文）。

**参考版：无此字段、无此能力**（导入带 `contentBatch` 的书源 JSON 时静默忽略该键）。

### 9.4 与基准的差异（逐条）

1. 我方声明了 `contentBatch`/`maxBatchSize` 的书源不会走批量路径：逐章请求（功能仍可用但慢/易触发反爬），或按原版语义本应批量却退化为单章。
2. JS 源缺配对校验：原版会在校验书源时报错（maxBatchSize 与 getContentBatch 必须配对），我方静默接受。
3. 缺 `java.cacheContent` 宿主 API：即使写了批量规则也无回存通道。
4. 批量下载与阅读器两条消费路径均无批量分支。

### 9.5 实施方案

- Rust 执行层（核心，工作量所在）：
  - `rust/legado-fetcher/src/web_book.rs`：正文抓取路径增批量入口——`ruleContent.content_batch` 非空或 JS 源声明 `maxBatchSize`+`getContentBatch` 时，按批切章节、构建批量上下文、eval JS（注入章节列表）、收集 `cacheContent` 回存结果、未回存章节回落单章流程（对齐 `BookContent.kt:283-323` + `WebBook.kt:516-517` 兜底）。
  - `rust/legado-js/`：新增批量上下文（已回存章节集合、URL 重复检测）与 `java.cacheContent` 宿主 API（对齐 `JsExtensions.kt:149-152`、`BatchContentContext.kt`）。
  - `rust/legado-core/src/models/book_source.rs`：增 `support_content_batch()`/`content_batch_size()` 辅助（对齐 `BookSource.kt:244-258`，上限 50）。
  - `rust/legado-js/src/js_source/js_source_config.rs`：增配对校验与整数校验（对齐 `JsSourceConfig.kt:182-208`）。
  - 消费点接线：我方缓存批量下载路径（`rust/legado-ffi/src/api/cache_download_api.rs` 队列切批处，实施时定位）与阅读器正文路径（`legado-fetcher` get_content 链）按 `supportContentBatch()` 分支。
- 接口契约：批量正文属内部行为，`tts`/正文相关 FFI 签名预计不变；**若**批量下载需要新 FFI 参数或阅读器需要新通道，则契约先行（`docs/API_CONTRACT.md` §2.43 缓存/批量下载组、正文组）。实施前需先核对现有批量下载 FFI 是否已能表达「按批」语义。
- 测试：Rust 单测——常规源 contentBatch 规则（纯 JS/`<js>` 包裹/含非 JS 报错）、`java.cacheContent` 回存与兜底、URL 重复报错、JS 源 getContentBatch 路径、配对校验四分支（缺函数/缺 maxBatchSize/非整数/正常）、batchSize 收敛 1..50；集成测试用本地回环书源（仿现有 `legado-ffi/tests/` 模式）。

### 9.6 风险与不确定点 / 是否需要用户决定

- **不需要用户决定**（原版对齐项；参考版无此字段不构成基准冲突——做了只增不减，参考版导入我方书源时该键本就会被忽略）。但**体量 3~5 天、触碰 JS 引擎宿主与正文主链**，建议单独成批排期，不与小项混排。
- 风险：JS 批量上下文的错误处理与超时预算（批量脚本长时间运行的取消语义）；`java.cacheContent` 需要访问章节仓储（写回路径与现有单章保存的事务边界）；消费点接线涉及下载队列并发模型，回归面大。
- 不确定点：我方阅读器/下载器当前逐章路径的具体切分位置（实施时定位 `cache_download_api.rs` 与 `web_book.rs` 的正文入口）；原版 `MAX_CONTENT_BATCH_SIZE` 常量值以原版代码为准（我方模型注释写 50，实施时复核 `BookSource.kt`）。

---

## 附：跨项公共事项

1. **DB 迁移版本号**：项 1（httpTTS 两列）、项 2（rssSources 一列）、项 3（books 一列）、项 4（两表）、项 6B（chapters 一列）都涉及 `SCHEMA_VERSION`（当前 122）递增；若同批实施应合并迁移模块规划，避免版本号竞争。
2. **契约文档**：`docs/API_CONTRACT.md` 需动的位置——§2.5（RSS，:729）、§2.12（阅读记录，:1087）、§2.25（HTTP TTS，:1243）、§4（服务端，:2207）；Book/BookChapter/RssSource/HttpTts JSON 模型说明区（加法式键）。所有契约变更须先改文档再动代码（执行约束第 3 条，`REFACTORING_NEXT_BATCHES_20261226.md:171`）。
3. **不需要用户决定、可直接开工的项**：6A（卷折叠）、7（服务端校验统一）、8（WS /searchBook）、9（contentBatch）。其余 5 项（1 的消费语义、2、3、4 的范围、5）各有一个明确的裁决点，建议一次性提交用户裁决后再排期。

---

编写者：调研子代理 ｜ 2026-12-27