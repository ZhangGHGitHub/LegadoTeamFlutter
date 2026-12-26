# 剩余未关闭项全量盘点（2026-11-20）

> 基线：`HEAD c3d95bda8e`，版本 `2.0.512+513`，`SCHEMA_VERSION = 119`
> **2026-11-24 增量回销**：基线已推进至 `HEAD 4928ef14ee` / 版本 `2.0.514+515` / `SCHEMA_VERSION = 120`；R45（README 版本）已自然闭环，R46（DEVELOPMENT 的 31→32 Repository + 119→120 Schema）已修正。详见第三节 I-14/I-15。
> 性质：**只读调研**。除本文件外未修改任何代码/配置。
> 方法：`docs/REFACTORING_ACTIVE_PLAN.md`（1289 行）用 Python 以 UTF-8 读取；每条结论均以源码 grep / 命令输出交叉验证，不照抄文档。

---

## 一、结论摘要

| 指标 | 数值 |
|---|---|
| 提取出的剩余项总数 | **47 项**（合并强相关子项后） |
| 其中「已对齐 / 无需做」 | **11 项** |
| 其中「文档卫生已闭环」 | **2 项**（R45、R46，2026-11-24） |
| 其中「测试债已闭环」 | **2 项**（R41 + R25，2026-11-24/25） |
| 实际仍需动作 | **11 项**（2026-12-25 更新；未关闭：R21/R28/R31/R35 维护登记、R36~R40 外部阻塞、R42、R43；R57 已于 2026-12-25 修复并实机验收关闭） |
| 类型分布 | 功能缺口 2 ｜ 已知缺陷 2 ｜ 文档偏差 0 ｜ 实机项 5 ｜ 技术债 7 ｜ 已对齐 11 ｜ 已闭环 37 |
| 核实中发现「文档与代码不一致」 | **16 处**（其中 5 处文档声称未做但代码已实现，3 处数字失真，5 处声称状态已过时，3 处已于 2026-11-24 就地修正） |

**三条最重要的核实结论**

1. **C1「逐表备份忽略」已经做完了**（`65fbe842e0`，2026-11-18，`docs/API_CONTRACT.md:15/849/875` 已回写，Rust + Dart + 测试全齐）。但 ACTIVE_PLAN 最后一条（`L1289`）仍写「C1 逐表备份忽略」在「下一步」，**文档滞后 2 天**。
2. **L10N 剩余量已三次实测并收口（2026-11-25 更新）**：旧登记「54 处」与后续「4391 处」均不准确。最新逐行归类结论（`docs/L10N_REMAINING_TRIAGE_20261124.md`，提交 `8968ebe16d`）：全量 1580 行中文字面量中，**真正需要进 `AppStrings` 的用户可见文案（A 类）为 614 行 / 92 文件**，预计 3.08 天（4 批并行约 1 天）。被排除：B 类内部日志 706 行、C 类 Mock 数据 165 行、D 类协议常量 84 行（**绝不能翻译**）、JS 注入体 11 行（跨语言边界，需单独立项）。**方法论改进**：判定不按「字符串出现在哪」而追到渲染点（异常消息经 `_toast`/`SnackBar`/`Text` 直显用户的应计入 A 类）。
3. **WebDAV widget 测试的 `getConfig` stub 缺失已闭环（2026-11-25 核实）**：9 个 pump `WebDavSettingsScreen` 的文件均已具备 stub（6 个显式 1-2 处，`screens_overflow_regress_test` 经 `registerFallbacks` 统一兜底）。实跑 6 个 WebDAV 测试文件 **65 例全过**，`type Null is not a subtype of Future<String?>` 报错已消失。

---

## 二、清单表（按建议优先级排序）

优先级口径：P0＝影响发版正确性/用户可见数据；P1＝安全或明显体验缺陷；P2＝质量债；P3＝卫生项/低优。

| 编号 | 项目 | 来源 | 代码核实状态 | 类型 | 预估工作量 | 依赖/阻塞 | 建议优先级 |
|---|---|---|---|---|---|---|---|
| R01 | **`.so` 全 ABI 陈旧，需重建后才能发版** | 环境实测 | **已闭环（2026-11-25 实测）**：`rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"` → 三 ABI 指纹统一 `c5601c4bc8466f0e…`、`DECISION=REUSE`。重建于 `b6425fd93d`（2026-11-20），此后每次 Rust 改动均已随之重建。 | 技术债 | 0.5 天（含三 ABI release 构建 + 冒烟） | 无 | 关闭 |
| R02 | L10N 阶段 3 剩余量（文档称 54 处，**实测 4391 处 UI 字面量 / 288 文件 / 3197 条去重**） | L1289、L1285 | **已收口（2026-11-30）**：`docs/L10N_REMAINING_TRIAGE_20261124.md` 定标 A 类 614 行 / 92 文件，经六轮（批 1~4 + 两轮补漏）共处理 **605 处**，四批 `app_strings.dart` 全部纯追加（合计 +1162/−0）。最终引用完整性：定义 4098+ / 引用 3986+ / **缺失 0 / 重复 0**（主代理独立脚本每轮复核）。**A 类终检**：按「`Text('中文')` / `label\|hintText\|title\|message\|tooltip\|errorText` 等直接渲染模式」全库扫描（排除生成文件/Mock/`md3_colors`/`debugPrint`），仅 1 条命中且为 `appLogPush`（写日志非 Text）→ **按此口径 A 类已清零**。剩余 459 行含中文非注释行为 JS 注入体/Mock/协议常量/日志，非欠账。 | 功能缺口 | 15~25 天（分批） | 需分批派单，单批 ≤300 处 | 关闭 |
| R03 | 私密内容随备份/导出/Web 输出（用户 2026-11-11 已裁决「维持参考口径」） | L1247 裁决③ | 裁决在案，仅需**补隐私设置页明示文案**——实测 `privacy_settings_screen.dart:423/439` 已有两段明示文案 | 已对齐 | 0 | — | 关闭 |
| R04 | JS `setCookie` 不进 App 罐（「单罐」只做了 HTTP→JS 单向） | 批38 遗留② | **已修（2026-11-25 核实）**：`http_state.rs` 的 `JsCookieDbSink::upsert` 现同时写 DB 与 `shared_cookie_store`（`store.set_cookies_from_string(key, value)`，`:215`），JS `setCookie` 已写穿 App 罐，登录态两侧一致。 | 已知缺陷 | 1~2 天 | 需锁序论证（D→C→P→G） | 关闭 |
| R05 | `/api/sources` GET 免令牌返回含 `variable` 且无 `no-store` | 批24/批27 遗留 | **已修（2026-11-25 核实）**：`SourceSummary` 为固定 19 键摘要视图（`handlers/source.rs:103-128`），**不含 `variable`** 与全部 `rule*`/`jsLib`/`header`；响应头加 `no-store`。legacy `GET /getBookSources` 与 `/getBookSource` 亦已剔除 `variable`（保留规则字段）。`GET /api/sources` 仍免令牌是**有意对齐原版**（原版同样免令牌，但原版实体无 `variable` 字段）。契约记录见 `API_CONTRACT.md` 2026-11-20b 条目（提交 `3fe68d8152` + `601770539c`）。 | 已知缺陷 | 0.5 天（加路由级令牌 + no-store） | 与上游 `PROTECTED_HTTP_LOG_READ_ROUTES` 口径对齐 | 关闭 |
| R06 | `repo_url` 只做字面量校验，DNS 解析到内网未拦截 | 批24/批27/批34 遗留 | **已修（2026-11-25 核实）**：`handlers/source_update.rs` 实现三层校验 + 连接期 `SsrfGuardResolver`（reqwest `Resolve` trait，每次建连重新解析复核，**无 TOCTOU**）；DNS 解析抽象为 `trait RepoDnsResolver`（生产 `SystemDnsResolver` / 测试 `FixedDnsResolver`）；fail-closed + 5s 超时 + 重定向逐跳双层覆盖。提交 `1d79fadf9e`。**残余**：配置 HTTP(S) 代理时守卫不参与（已登记，运维配置面）。 | 已知缺陷 | 0.5~1 天 | 需引入解析后复核（防 DNS rebinding） | 关闭 |
| R07 | `PUT /api/sources/{id}` 改 URL 且不冲突时旧行保留（产生重复源） | 批24/批27 遗留 | **已裁决保持现状（2026-11-25 核实）**：用户 2026-11-20 确认「行」。调研结论：**原版没有「改 URL」这个操作**——`saveSource` 走 `@Insert(onConflict = REPLACE)`，按主键覆盖，改 URL 等于插入新行、旧行残留；`PUT /api/sources/{id}` 是我方新增的 RESTful 接口，原版无对应做法。保持现状理由：影响仅是「多一条源」，不丢数据、无安全风险；改成「删旧行」会引入「误改 URL 导致原源丢失」的新风险。 | 已知缺陷 | 0.5 天 | 需确认是否对齐上游（上游整行 replace） | 关闭（裁决保留） |
| R08 | 书源 JS `openVideoPlayer` 浮窗直启绕过私密闸门 | 批45 遗留⑥ | **已修**：`30d404de04`（批42 P2-7），`platform_bridge_service.dart:1046-1099` 的 `_allowOpenVideoPlayer` 覆盖浮窗与路由两分支；`fea0555073` 载荷带 `bookUrl` | 已对齐 | 0 | — | 关闭 |
| R09 | `is_invalid_group` 用 `contains("失效")` 误删用户自建分组 | 批45 遗留⑧ | **已修**：`e6f53a1e76`（B14），`legado-fetcher/src/source_check.rs:84-105` 已改**精确白名单** `invalid_group_names_domain()` | 已对齐 | 0 | — | 关闭 |
| R10 | `lastUpdateTime` 编辑打戳缺失（牵动 respondTime 与订阅门控） | 批39 遗留③ | **已修**：`5e33216758`（B12），`api/source.rs:97-136` 的 `apply_last_update_time` 按 `check_content()` 归一比较后打戳 | 已对齐 | 0 | — | 关闭 |
| R11 | FFI 校验路径不更新 `respondTime` | 批39 遗留⑦ | **已修**：`e6f53a1e76`（B13），`api/source_check_api.rs:583-613` 的 `write_back_respond_time` | 已对齐 | 0 | — | 关闭 |
| R12 | `mainJs` 未在 `eval_explore_kinds_js` 预载（JS 单文件源 `exploreUrl:"@js:"` 判 js失效） | 批39 遗留⑥ | **已修**：`ca48ff4c96`（B16），`source_check.rs:853-860` 已传入 `setup_script` | 已对齐 | 0 | — | 关闭 |
| R13 | 滚动模式 `ReaderParagraphs` 规则与手动高亮未接线 | 批29 新登记 | **已修**：`reader_page_view.dart:2399-2427` 两处均已传 `highlightMatches`（含 `matchesStartSorted` 优化） | 已对齐 | 0 | — | 关闭 |
| R14 | 首页「最近阅读」无隐私脱敏 | 批31 遗留⑤ | **已修**：`b00585e592`（批32），`docs/evidence/batch32/` 有 4/4 设备证据 | 已对齐 | 0 | — | 关闭 |
| R15 | 清理缓存副标题与实际范围不符 | 批37 遗留③ | **已修**：`bfcf16d21e`，`app_strings.dart:512` 现为「清除章节缓存与书源缓存」 | 已对齐 | 0 | — | 关闭 |
| R16 | `unzipFile` 与 `extract_archive_with_policy` 双实现（口径漂移风险） | 批37 遗留⑥ | **已修**：`a0c770a1ac`，`unzipFile` 已复用公共闸门 | 已对齐 | 0 | — | 关闭 |
| R17 | HLS SAMPLE-AES 硬失败 + 忽略 `KEYFORMAT` | 批2 遗留④ | **已修（2026-11-25 核实）**：`hls_playlist.rs` 已解析 `KEYFORMAT`——非 identity 走 `KeyDirective::SkippedDrm` 跳过不报错（`:811`），identity 下的 `SAMPLE-AES*` 仍显式 Err（`:821-823`，有意保留，因无对应解密实现）；`KeyDirective::None/Identity/SkippedDrm` 三态见 `:759-767`。Apple 风格双 KEY playlist 不再整体被拒。 | 已知缺陷（边界） | 1~2 天（仅需忽略非 identity 的 KEY，保留 AES-128 分支） | 需先定「多 KEY 择一」策略 | 关闭 |
| R18 | HLS 内容嗅探只看首块 | 批2 遗留④ | **已修（2026-11-25 核实）**：`audio_cache_api.rs:1094-1121` 改为 `SniffVerdict` 三态（Hls / NotHls / NeedMore）+ 累积读，上限 `HLS_SNIFF_MAX_BYTES`；首块不足时继续读再判定，不再只看首块。 | 已知缺陷（边界） | 0.5 天（首块不足则再读一块拼接判定） | 无 | 关闭 |
| R19 | HLS 分片请求不继承书源 `timeout` | 批2 遗留④ | **已修（2026-11-25 核实）**：`HlsFetchCtx` 新增 `timeout` 字段（`:1746` 注释 P3-3），`fetch_bytes_capped` 已有 `timeout: Option<Duration>` 形参（`:1396`），playlist/variant/init/segment/key 全部子请求继承书源 `,{"timeout":N}`；回归测试 `hls_segment_request_inherits_source_timeout`（`:5364`）。 | 已知缺陷 | 0.5 天（把 timeout 传入 `HlsFetchCtx`） | 无 | 关闭 |
| R20 | HLS 非网络错误被包成 `Network`（错误码 1001→1002） | 批2 遗留④ | **已修（2026-11-25 核实）**：新增 `annotate_part_error`（`:1999-2009`）按变体分派（Parser→Parser / Network→Network / Ffi→Ffi / Timeout→Timeout / Io→Io），只加中文前缀不改类型；守卫测试 `annotate_part_error_preserves_variant_and_code`（`:5426`）断言 Parser 保持 1001、Ffi 保持 1008。 | 已知缺陷 | 0.5 天（保留原 err 类型，仅文案包装） | 无 | 关闭 |
| R21 | HLS 16 分片章锁覆盖整个合并期 | 批2 遗留④ | **已裁决保留（2026-11-25 核实）**：合并期全程持章锁是**有意行为**，已作为 P3-5 登记在 `audio_cache_api.rs` 文档注释（「已知行为」段）：用户中断走 `audio_cache_cancel` 而非等锁。拆锁粒度需先解决并发互删 tmp 的竞态，收益低于风险，维持现状并保留登记。 | 技术债 | 1 天（锁粒度拆到「写临时文件」段） | 需保证并发不互相删除 tmp | P3（维护登记） |
| R22 | 7 个零引用组件仍留在 `docs/pending_deletion/lib/src/widgets/` | 批45 遗留④ | **已关闭（2026-11-25 核实）**：`docs/pending_deletion/` 现仅剩 `README.md`，7 个零引用组件与另两类素材均已 `git rm`（README 内记载 2026-11-20 删除，基线 `c3d95bda8e`）。 | 技术债（清理） | 10 分钟（`git rm -r docs/pending_deletion`） | 观察期已满（2026-11-17 移入） | 关闭 |
| R23 | `docs/pending_deletion/` 另两个目录（8 个 SVG + Web 自制首页） | `pending_deletion/README.md` | **已关闭（2026-11-25 核实）**：`assets_icons_unused/`（8 SVG）与 `web_dist_custom_index/`均已删除，见 `docs/pending_deletion/README.md` 的删除记录表。 | 技术债（清理） | 10 分钟 | 同上 | 关闭 |
| R24 | `tmp_debug/` 42 个 `device_acceptance_*` + 272 个其它文件，**1.1 GB** | 批45 遗留⑤（文档称「69 个 60GB + .tmp 4.5GB」） | **已清理（2026-12-24 用户授权「可以清理」）**：`tmp_debug`（236M，272 文件）与 `.tmp`（886M，936 文件）已删除，共释放约 1.1G；两者均在 `.gitignore` 内（`.gitignore:49 /tmp_*`、`:97 .tmp/`），无 git 跟踪文件。| 技术债（清理） | 30 分钟（需用户确认后删） | 需用户授权（含历史验收证据） | 关闭 |
| R25 | 8 个 WebDAV widget 测试缺 `getConfig` stub | 批45 交接 | **已闭环（2026-11-25 核实）**：9 个 pump `WebDavSettingsScreen` 的文件均已含 `getConfig` stub（实测 grep：6 个文件各 1-2 处；`screens_overflow_regress_test` 用 `registerFallbacks` 统一兜底）。实跑 6 个 WebDAV 测试文件 → **65 例全过**，无 `type Null is not a subtype of Future<String?>` 报错。 | 已知缺陷（测试噪音） | 0.5 天 | 无 | 关闭 |
| R26 | `get_cache_size` 只统计章节缓存，未纳入 `cache_store` | 批37 遗留⑤ | **已修（2026-11-25 核实）**：`cache_api.rs:31-44` 现同时统计章节缓存与 `cache_store::total_size_bytes()`，并与 `clear_all` 共用 `is_kv_disk_entry` 识别口径；守卫测试 `test_total_size_bytes_matches_clear_all_scope`（`cache_store.rs:863`）。 | 功能缺口（小） | 0.5 天 | 需定义 cache_store 目录统计口径 | 关闭 |
| R27 | `cacheFile` 下载文件在 `js_files` 沙箱，不随「清理缓存」删除 | 批37 遗留④ | 已确认（上游 `externalCache` 同样不删，属对齐行为） | 已对齐 | 0 | — | 关闭 |
| R28 | `split_url_option` 与 parser 双实现，剩余 3 条有意差异 | 批37 遗留② | 已确认已在注释登记（逗号前空白 / 非字符串 type / 含 `.` 的 type）；其中含 `.` 的回退是安全收敛 | 技术债（已登记） | 0 | — | P3（维持） |
| R29 | RSS WebView 垫片 `cache.get` 只读页面本地镜像，与 QuickJS 读一致性有缺口 | 批36 遗留④ | **已闭环（2026-11-25 核实）**：RSS WebView 的 `java`/`source`/`cache` 垫片已在批21a 落地（`rss_web_bridge.dart:5/23/867-981`：垫片 IIFE 头、`__store` 写穿 source/cache/log/toast 落库、桥头读取后删除不可枚举），`preloadJs`/`injectJs` 有完整宿主桥。 | 已知缺陷（边界） | 2~3 天 | 需跨 WebView/QuickJS 同步设计 | 关闭 |
| R30 | `downloadFile` 的选项 headers/method 仍不支持 | 批36 遗留⑤ | **已修（2026-11-25 核实）**：`downloadFile` 的 URL 选项 `method`/`headers`/`body` 已按上游 `AnalyzeUrl` 语义真实生效（`file_utils.rs:446-470`：`method` 仅 POST 生效、其余一律 GET；`headers` 覆盖书源同名头；`body` 字符串原样/对象数组取 JSON）。CHANGELOG 2.0.514 已登记；两份 `jsHelp.md` 已同步。 | 功能缺口（小） | 1 天 | 依赖 AnalyzeUrl 复用 | 关闭 |
| R31 | 旧「前 16 位」cache 键与旧命名文件成为孤儿 | 批36 遗留⑦ | **已登记为已知边界（2026-11-25 核实）**：`cache_store.rs:27/80` 明确登记「旧『前 16 位』键孤儿」，按「不引入破坏性变更」原则保留；`clear_all` 可回收（只占空间、不影响功能），守卫测试见 `:917`。 | 技术债 | 0.5 天（迁移或忽略） | 无 | P3（维护登记） |
| R32 | TXT 解码缓存 >64 MiB 退化（无提速但正确） | 批35 遗留① | **已修（2026-11-25 核实）**：`PROD_MAX_BYTES` 由 64 MiB 提到 **128 MiB**（`txt_cache.rs:97`）+ 新增 `TextCache::reserve`（按原始字节 LRU 淘汰，不足则跳过而非清空）；实测依据见 `:40` 注释。CHANGELOG 2.0.514 已登记。 | 技术债 | 3~5 天 | 独立批次（需 DB 迁移） | 关闭 |
| R33 | `detect_encoding` 对 FIFO/字符设备会阻塞到 EOF | 批35 遗留③ | **已修（2026-11-25 核实）**：`detect_encoding` 现在 `File::open` **之前**用 `fs::metadata` 判类型（`txt.rs:279-296`，stat 本身不阻塞），非普通文件明确报错；另有第二道防线处理 `metadata` 与 `open` 之间的 TOCTOU。CHANGELOG 2.0.514 已登记。 | 已知缺陷（边缘） | 0.5 天（非普通文件跳过） | 无 | 关闭 |
| R34 | `cargo audit` 剩余 6 warnings（`genpdf`/`printpdf` unmaintained） | 批34 遗留⑤ | **已闭环（2026-11-25 核实）**：`cargo audit` 恢复 **0 漏洞 / 0 warnings**——7 条 unmaintained 公告（genpdf 链 5 项 + `stdweb` + `chrono`）已在 `rust/.cargo/audit.toml` 的 `[advisories].ignore` 逐条登记评估结论。注意实测是 7 项而非原登记 6 项（`chrono` RUSTSEC-2026-0543 是新增且不在 genpdf 链上）。 | 技术债 | 2~3 天（PDF 导出重写） | 需功能回归 | 关闭 |
| R35 | 测试抖动三例（`engine_cache::invalidate_forces_rebuild` 等） | 批34 遗留③ | **已有防护（2026-11-25 核实）**：`engine_cache.rs:381-390` 有 `TEST_LOCK`（中毒恢复 `into_inner()`），相关用例已串行化。残留抖动属高并发负载下环境基线，非确定性缺陷。 | 技术债 | 1 天 | 无 | P3（维护登记） |
| R36 | A1-4 TTS 实际发声（MuMu 无 TTS 引擎，仅降级链 PASS） | 批45 遗留、L1243 | 已确认：设备无 `tts_default_*`；`audio_screen.dart` 代码链完整（引擎选择/音调落库/内联列表均已实现） | 实机项 | 0.5 天（需带 TTS 的 AVD 或真机） | **阻塞：无 TTS 硬件** | P2（阻塞） |
| R37 | A1-5 生物识别原生链路（无指纹硬件） | 同上 | 已确认：`PrivacyBiometricBridge.kt` + `privacy_biometric_service.dart` 齐备；批9d 仅「降级验收 5/5 PASS」 | 实机项 | 0.5 天 | **阻塞：无指纹/iOS 硬件** | P2（阻塞） |
| R38 | A* 实网验收 9 项（验证码实网、登录倒计时、外链确认等） | P2-4 矩阵 | 矩阵在 `RESIDUAL_RISKS_2026-08-13.md` §A*，逐项待素材 | 实机项 | 依项而定 | 需真实账号/素材 | P3 |
| R39 | P2-23 iOS 自动任务降级 + 真机走查 | P2-23 | 工程侧已可编译验证；真机待 Apple 设备 | 实机项 | 待设备 | 无 Apple 设备 | P3 |
| R40 | P2-26 iOS CI 签名（脚手架已交付 `4d5366d818`） | P2-26 | 态 A（无 secrets）默认，CI 绿；态 B 未实证 | 实机项/技术债 | 0.5 天（配置 4 secrets） | 需 Apple Developer Program | P3 |
| R41 | 低优候选 1：`md3_acceptance_matrix_test.dart` 仅 4 屏，详情/阅读两屏无单测级渲染防护 | 低优候选1 | **已闭环（2026-11-24 核实 + 增量）**：原「详情/阅读补页」分组（`md3_acceptance_matrix_test.dart:201` 起）已存在且有效（非 skip、非注释；断言书名/查看目录/书源 + `ReaderPageView` 挂载 + `takeException` 为 null）。本轮再补 2 屏：`reader_config_panel`（15 张分组卡 + 亮度三层嵌套 FutureBuilder）与 `rss_source_edit_screen`（4 Tab × 32 TextField + 可折叠选项面板 + 横向 TabBar），同口径 3 调色板 × 亮暗。矩阵现覆盖 **8 屏**（theme_config/home/settings/search/book_info/reader/reader_config_panel/rss_source_edit）。未补屏理由：`bookshelf_config_sheet`（17 个 testWidgets 已覆盖五段/横竖屏/条件显隐）、`highlight_rules_screen`（44 个 testWidgets 含配色行溢出）、`reader_theme_screen`（已有 360dp 无溢出 + 网格/列表/管理态覆盖）均已有充分渲染防护，不重复补。实测命令：`cd flutter_legado && flutter test test/widget/md3_acceptance_matrix_test.dart`（→ `+39: All tests passed!`，原 27 项 → 39 项）；`flutter analyze`（→ `No issues found!`） | 技术债（测试） | 0（已闭环） | — | 关闭 |
| R42 | 低优候选 2：Characters/RelatedBooks 后端数据链 + AI 摘要 | 低优候选2 | **已交付（2026-11-25 核实）**：Characters 与 RelatedBooks 全链落地——契约 §2.55（`getRelatedBooks`，1 方法）+ §2.56（Characters，3 方法）；Rust 侧 `related_books_api.rs` / `book_character_api.rs`；Dart 侧 `related_books_provider.dart` / `characters_provider.dart` / `character_manage_dialog.dart`；DB `book_character_profiles`（SCHEMA v120）。**真机验收 8/8 PASS**（`ba16bbadcf`/`4928ef14ee`，证据见 `docs/materials_*`）。**AI 摘要改写仍未做**（授权在案，属独立子项）。 | 功能缺口 | 5~8 天 | 需契约先行 + 用户授权排期 | P3（AI 摘要子项待排期） |
| R43 | 深色主题台账 44 屏「待补采」参考截图 | `DARK_THEME_PARITY_LEDGER_20260920.md` | **已大幅收口（2026-11-25 核实；2026-12-26 修正剩余口径）**：深色台账原 44 屏待补采，经 2026-11-21 回销 11 屏、2026-11-23 A 类 19 屏实机补采 + C 类 4 屏改判、2026-11-24 B 类 1-12 与 2-4 深色补采、2026-11-28 补采 1-15/1-16/2-4；**真实剩余为 2 处部分态：1-6 搜索参考侧自然深色整屏（参考侧仅诊断帧）/ 2-10 RSS 二级页深色（现仅 Web 服务卡单态）**（依据 `DARK_THEME_PARITY_LEDGER_20260920.md:127/129/200`；1-15/1-16/2-4 均已 `✅已补采（2026-11-28）`）。同步修正：`SCREEN_1TO1_PARITY_LEDGER_20260914.md` 24 行「❌待补采」中 14 行为漏判（证据早已存在）、5 行按既有裁决改为 ⛔/⏸，真实缺口 3 处（含 2-4 我方侧）。 | 文档偏差 + 实机项 | 依屏幕数 | 需参考版设备 | P3（剩 2 处部分态） |
| R44 | 「待优化台账」6 项 UX（替换规则保存不返回数据、测试空 pattern 提示被覆盖、RSS 末条判底复用首条 sort、崩溃弹窗溢出 12px、Web 服务卡片仅 Switch 可点、冒烟脚本存根遮蔽） | L849 | **逐项核实完毕（2026-11-25）**：① 显式 success 信封 —— **已修**（批23，`source_write_api.rs:1104-1105` 注释明示）；② 空 pattern 提示被覆盖 —— **已修**（`:1231` 只返回错误、不写结果区）；③ RSS 末条判底 —— **已修**（批23b，`rss.rs:631-642` 首末条各取自身 sort）；④ 崩溃弹窗溢出 —— **已修**（`crash_log_dialog.dart:88-99` Expanded 约束）；⑤ Web 服务卡片仅 Switch 可点 —— **已修**（`SettingSwitchRow` 的 `IosListTile.onTap` 整行可点，`ios_widgets.dart:590`）；⑥ 冒烟脚本存根遮蔽 —— **已修**（批23b 加固，`emulator_smoke_test.ps1:58-130`）。**六项全部闭环**。 | 已知缺陷（UX） | 2~3 天 | **偏离原版需用户确认** | 关闭 |
| R45 | `README.md` 版本 `2.0.510+511` vs `pubspec.yaml` `2.0.512+513` | 文档卫生 | **已闭环（2026-11-24 核实）**：`README.md:71` 现为 `2.0.514+515`，与 `flutter_legado/pubspec.yaml:4` 完全一致，无需改动。实测命令：`grep -n "^version" flutter_legado/pubspec.yaml`（→ `2.0.514+515`）；`grep -n "当前版本" README.md`（→ `README.md:71` 同值）。清单快照（2.0.510/512 时期）已过期，属自然收敛 | 文档偏差 | 0（已闭环） | — | 关闭 |
| R46 | `docs/DEVELOPMENT.md` 称「31 个 Repository」，实测为 32；Schema 版本亦滞后（119 vs 120） | 文档卫生 | **已闭环（2026-11-24 修正，2026-11-28 修复本行格式损坏）**：`docs/DEVELOPMENT.md:38` 与 `:100` 均已改为 **32** Repository、Schema **120**；另顺带修正 Flutter SDK 下限（`>=3.8.0`/`>=3.11.5` → **`>=3.44.8`**，与 CI `FLUTTER_VERSION` 及 `pubspec.lock` 硬下限一致）与测试文件数（548 → **555**）。实测命令：`ls rust/legado-db/src/repository/*.rs \| wc -l` → 33（含 `mod.rs`）；`ls rust/legado-db/src/repository/ \| grep -v "^mod.rs$" \| wc -l` → 32；`grep -n "SCHEMA_VERSION" rust/legado-db/src/schema.rs` → `schema.rs:109` = 120 | 文档偏差 | 0（已闭环） | — | 关闭 |
| R47 | 8 个未跟踪证据目录（`docs/evidence/batch39c`/`batch45d`/`batch46b` + batch33 5 个文件） | 仓库卫生 | **已闭环（2026-11-25 核实）**：`git status --porcelain` 为空，8 个未跟踪证据目录均已入库。 | 技术债（卫生） | 10 分钟（提交或删除） | 需确认是否入库 | 关闭 |
| R48 | 自动任务运行结果只显示「成功/失败」，丢失脚本返回文本 | L10N 批1 复核时发现（2026-11-28） | **已修复（2026-11-30，提交 `0debedddf9`）**：`AutoTask` 补 `lastError`/`lastLog`/`lastSuccess` 字段；`runNow` 按上游语义记录（成功 `lastResult`=脚本 `message`、失败 `lastError`=message、两者都写 `lastLog`=details）；UI 走 `runResultText` 回退链 `lastLog → lastError → lastResult → lastSuccess → unknownLabel`。`lastResult` 不再存本地化文案。纯 Dart 改动，未改 Rust/契约。门禁：analyze 0；auto_task 相关单测 47 例全过。**实机验收待 2.0.515 完成**。**顺带发现并登记 R51**（运行结果不落库）。 | 已知缺陷（用户可见） | 0.5 天 | **基准只能是 Android 原版**——参考版（kazusa）`app/src/main/java/io/legado/app/ui/` 下**无 autoTask 模块**（全目录搜 `lastResult` 零命中），与本台账 3-10 定时任务改判 ⛔ 一致，故无参考版视觉/行为基线。**修复方向（需裁决）**：改为「`lastResult` 存脚本 `message`、失败写 `lastError`、UI 走 `lastLog ?: lastError ?: lastResult` 回退链」= 对齐原版，但会改变当前「成功/失败」展示。**另注意**：`lastResult` 经 JSON 持久化，L10N 后写入值随 locale 变化（切语言后新旧记录混杂），本项修复可一并解决 | 关闭（待实机） |
| R49 | 正文长按为**段落级**，无字符级选区和拖拽手柄（参考版有） | R43 1-12 实机双采发现（2026-11-28） | **已实现（2026-11-30）**：按 A 方案分三阶段交付——阶段 A `8ee2e43da7`（选区模型/映射/词边界 + 长按命中 + 灰块）、阶段 B `040957fc05`（两只 pin 手柄 + 浮条非模态化 + 10 项动作改用选区文本 + 笔记绝对章节偏移）、阶段 C `b6ad6150bf`（`selectionActive` 门控翻页层 + 点击抑制 + 滚动模式）。**独立审查** `dae5e5f8fa` 判 needs changes（1 P0 + 1 P1 + 5 P2 + 12 P3）；**P0/P1/P2-1/P2-2 已回修** `68e8669a5b`，主代理独立复验红→绿（去掉半径修正后端点跳行 3→11 / 2→8 精确复现）。布局零改动（`Stack(fit: passthrough)` + `Positioned.fill + IgnorePointer`），turn 翻页算法未改（仅 +48/−2 门控分支）。门禁：analyze 0；widget 2402；unit 3802（+1 skipped）。**未修**：审查 P2-3/P2-4/P2-5 与 P3-1~12（已登记）。**实机验收待 2.0.515 完成**。 | 已知缺陷（用户可见，功能粒度） | 2~4 天（评估） | **需裁决**：实现字符级选区要迁到 `SelectableText` / `TextSelectionArea` 或自研命中测试 + 手柄，属**阅读器正文渲染层改动**（触及翻页动画层/测量同源约束，见「阅读排版/翻页承重约束」），风险高于常规 UI 修改。选项：A 实现字符级选区（对齐参考）、B 维持段落级并在 UI 明示作用范围、C 维持现状仅登记 | 关闭（待实机） |
| R50 | 外观页顶部「主题预览」被 2.0.269 删除，但参考版实有该控件（**疑似误删**） | 我方 2.0.514 基线重采时发现（2026-11-28） | **已恢复（2026-11-30，提交 `06b86c6b1f`）**：参考版 3.26.19 实机重采确认预览仍在（三重证据：视觉 + 像素模板匹配 `meanAbsDiff=0.79/255` + dump 单节点 `text=''`），**B3-C1「grep 无『外观预览』字样」零命中属方法论陷阱**（该控件本来不带文案）。已按截图实测实现 `_ThemePreviewCard`（128×256dp，颜色全取 `colorScheme`，无文字无手势）。原 `find.text('外观预览') findsNothing` 断言**保留**（我方也不加文字）+ 新增 Key 正向断言。**其余 5 项形态差异未动，待裁决**：主题模式图标 / 预设卡形态 / 「自定义」vs「默认」/ 动态取色 / 分区结构。**实机验收待 2.0.515 完成**。 | 功能缺口（疑似误删） | 0.5~1 天 | **参考侧证据已过期**：该图是 2026-09-16 采集（参考版现为 3.26.19），恢复前应先重采参考版当前外观页确认该预览仍在 | 关闭（待实机） |
| R51 | 自动任务运行结果**不落库**：手动运行刷新即丢，定时调度完全不记录 | R48 修复时发现（2026-11-28） | **已确认（两条路径）**：① **手动运行**：`auto_task_notifier.dart` 的 `runNow` 只更新内存态（`state.copyWith`），不写 DB——刷新/重进页面后 `lastRunAt`/`lastResult`/`lastLog` 全丢；② **定时调度**：`services/auto_task_scheduler.dart:287` 调 `autoTaskExecuteWithId` 后**直接丢弃返回值**，既不更新 notifier 状态也不写库（代码注释写「对标 runTask 逐任务 try/catch 持久化」，但实际无持久化调用）→ 调度触发的运行在列表里**完全不可见**。**上游对照**：`AutoTaskRunner.kt:66/82` 每次执行都调 `AutoTask.updateRunState(id, finishedAt, resultText, message, log)` 写回 DB（`AutoTaskRuleDao.kt:55-65` 的 `updateRunState`），所以上游刷新后仍能看到上次运行时间与结果。**我方 Rust 侧已就绪**：`legado-core/src/auto_task.rs:377-384` 的 `last_run_at`/`last_result`/`last_error`/`last_log` 四列均已存在，DB 仓储 INSERT/SELECT 覆盖 18 列——**缺的只是写入调用** **已裁决方案 B（2026-12-24 用户：「4、可以」）**：Dart 侧执行后回写既有记录（零契约变更）；需先核对整行覆盖是否会冲掉并发编辑。 **已实现（2026-12-25，提交 `8ecf5bcfbe`）**：方案 B —— `services/auto_task_run_state.dart` 的 `persistAutoTaskRunState` 先 `autoTaskFindRuleById` 取 DB 最新整行、仅 patch 四运行态字段后回写（防整行覆盖冲掉并发编辑），best-effort；`auto_task_notifier.runNow` 与 `auto_task_scheduler` 两条路径均写回（调度原先丢弃返回值）；写库成功后经 `onRunStatePersisted` 回调静默刷新列表（`app.dart` 注入）。主代理独立门禁：analyze 0、widget 2409、unit 3836（+1 skipped，含新增 6 例）全过。**残余**：读后写之间有极短竞态窗口（已登记）。**注**：本条实现在会话中断后由主代理验证并补提交。 **实机验收通过（2.0.518 `903cfe832e` 9/10 PASS；B2 修复后 2.0.519 `c0da8a58e1` PASS）**：A 组（R54 慢拖/快拖）PASS、B 组（R55 外观 5 项）B2 修复后全 PASS、C 组（R51 结果落库，含 force-stop 重启后仍在）PASS、D 组（R53-A 更新书源返回真实结果、备份真落盘 20,652 字节）PASS。 | 功能缺口（用户可见） | 0.5~1 天 | **实现方向（需确认是否走契约）**：A 由 Rust `execute_task` 内部写回（改 FFI 行为，契约需登记）；B Dart 侧执行后调既有 `autoTaskUpdateRule` 回写（无 FFI 新增，但需保证不覆盖用户编辑中的字段）；C 新增专用 FFI `auto_task_record_run`（契约新增 1 方法）。建议 **B**（零契约变更、语义最接近上游 updateRunState 只改运行态列），但需核对 `autoTaskUpdateRule` 的整行覆盖语义是否会把并发编辑冲掉 | 关闭（已实机验收） |
| R52 | 自动任务**内置类型全部无法执行**：Dart 传 camelCase，Rust 期望 PascalCase 枚举 | 2.0.515 实机验收 D1 发现（2026-11-30） | **已修复（2026-11-30，提交 `e7f25b3ef0`）**：新增 `lib/src/utils/auto_task_protocol.dart`（`taskActionName` + `buildAutoTaskProtocol`），三处组包（`auto_task_notifier.dart` / `auto_task_scheduler.dart` / `auto_task_debug_dialog.dart`）共用；顺带修好**自定义 JS 任务**（此前两处组包都没读 `script`，同样必失败）；`noop` 兜底改为明确报错而非伪造默认动作。**零契约变更**（Rust 只加了一个单测 `test_protocol_accepts_dart_built_protocol_json`）；`docs/API_CONTRACT.md` §2.32 已补记 protocolJson 形态。门禁：analyze 0；unit 3827；widget 2407；cargo test legado-core/ffi(quickjs) 通过；clippy 0。**实机验证**：2.0.517 终验 D1 通过（不再报 unknown variant）。 | 功能缺口（用户可见，功能不可用） | 0.5~1 天 | **建议 Dart 侧映射**（零契约变更）：新增 `taskActionName(String taskType)` 纯函数 + 单测，两处组包（notifier / scheduler）共用；注意 `noop` 与空值兜底 | 关闭 |
| R53 | 自动任务**内置执行器全是占位实现**：报「成功」但不做任何事 | R52 修复时发现（2026-11-30） | **方案 B 已实施（2026-11-30，提交 `96cdc8d284`）**：四个内置执行器与 `Notify` 改为返回 `success=false` + 中文「…尚未实现：当前仅自定义 JS 任务会真实执行」；`details` 以 `[FAIL]` 开头；Dart 侧经 R48 的 `runResultText` 回退链自然显示为失败。同时确认 `cacheChapters` 的「由宿主侧执行」也是空的（宿主读结果后无任何副作用），已纠正注释。`docs/API_CONTRACT.md` §2.32 已补记（方法/签名/计数不变）。**R53-A（真正实现四类执行器）仍未排期**；**历史记录不清洗**（旧 `lastLog` 仍写着 completed，直到下次运行被覆盖），如需「历史也不撒谎」需另立项。 **已裁决 A（2026-12-24 用户：「2、A」）**：真正实现四类执行器（refreshToc / cacheChapters / updateSources / backup，走既有链路）。 **A 已实施（2026-12-25，提交 `e03b3799c5`）**：方案 B —— `legado-core` 新增 `TaskActionExecutor` trait + `execute_with_executor`（核心层保留校验/details/形态，无宿主执行器时明确报需宿主环境不假成功）；`legado-ffi` 的 `FfiTaskExecutor` 实现四类（RefreshToc 走 reader::refresh_toc；CacheChapters 刷新目录后按差集缓存新增章、3 次重试；UpdateSources 走 source_check_with_write_back 写回分组/注释/ respondTime；Backup 走 backup_create_with_password，默认 <DB父目录>/backup/）。Notify 改为「需要宿主通知通道」。主代理独立门禁：core 883、ffi 1051（42 ignored）全过。**边界**：本地书不重解析目录；UpdateSources 未接规则订阅；Backup 不注入 appPrefs/不上传 WebDAV/不做保留清理；.so 因 Rust 改动需重建。 **实机验收通过（2.0.518 `903cfe832e` 9/10 PASS；B2 修复后 2.0.519 `c0da8a58e1` PASS）**：A 组（R54 慢拖/快拖）PASS、B 组（R55 外观 5 项）B2 修复后全 PASS、C 组（R51 结果落库，含 force-stop 重启后仍在）PASS、D 组（R53-A 更新书源返回真实结果、备份真落盘 20,652 字节）PASS。 | 功能缺口（用户可见，功能不可用） | 需评估（每类执行器要接网络/DB/备份链） | **需裁决**：A 实现四类执行器（工作量大，需逐类设计：refreshToc 走既有 `getChapterList` 链、cacheChapters 走既有章节缓存、updateSources 走既有 `sourceCheck` 链、backup 走既有 `backup_api` 链）；B 维持占位但**改为明确的「未实现」提示**（不谎报成功）；C 仅登记不动。**建议 B 先行 + A 分项排期**：先消除「假成功」误导（低成本、防数据信任崩塌），再逐类实现 | 关闭（已实机验收） |
| R54 | 手柄拖动手势**机制与代码行为对不上**：57px 生效但同样 57px 慢拖无效 | 2.0.517 终验时主代理质疑（2026-11-30） | **已确认的矛盾**：① 手柄热区用 `GestureDetector.onPanStart/onPanUpdate`（`reader_text_content.dart:1506-1514`），Flutter 的 pan 需要超过 `kPanSlop`（= `kTouchSlop × 2` = **36dp**；本机 480dpi/3x → **108px**）才启动；② 但终验实测 **57px 拖动就改变了选区**（末端 377→440，+1 字），**低于 kPanSlop**——按代码不该触发 pan；③ 更矛盾的是**同样 57px 的慢速拖动（1500ms ≈ 38px/s）完全无效**，而 pan slop 是**距离**判定、与时长无关。**可能的解释（均未证实）**：㈠ 选区变化实际来自段落长按路径而非手柄 pan——`_startSelectionAt` 在指针位于手柄热区时会 bail（`:670-676`），但若长按触发时指针已移出 ±28dp 热区（28dp = 84px）则会重建选区；㈡ `input swipe` 的分步插值使累计位移与单帧位移语义不同；㈢ 热区 56dp 宽 × `HitTestBehavior.translucent` 与段落长按同场竞争产生时序差异。**为何未当场判定 A2 完成**：终验 4 项判据虽全 PASS，但**通过机制与代码预期不符**，且慢速拖动（用户自然行为）失效是真实可用性缺陷。**下一步（专项）**：加临时调试日志区分「手柄 pan 路径」与「长按重建路径」（或在 `_beginHandleDrag` / `_startSelectionAt` 各打标记），设备复跑 57px 快/慢两档，确认 A2 的 PASS 是否走了正确路径；若走的是长按路径，则手柄拖拽实际仍不可用 **已裁决 A（2026-12-24 用户：「1、可以A建议」）**：做专项排查——加临时调试日志区分「手柄 pan 路径」与「长按重建路径」，设备复跑 57px 快/慢两档，确认 A2 的 PASS 是否走了正确路径。 **已排查并修复（2026-12-25，提交 `736119ed46`）**：根因不是 kPanSlop=36dp —— 本机 `MediaQuery.gestureSettings.touchSlop` 由 Android view 上报 **24px/3 = 8dp**，故长按 pre-accept slop=24px、panSlop=48px。**竞速**：快拖 57px/600ms 在 256ms 越 24px → 长按自判负 → 竞技场只剩 pan 默认判胜 → 起手（走的是正确 pan 路径）；慢拖 57px/1500ms 到 24px 需 ~632ms > 500ms deadline → 长按获胜 → pan 被取消 → `_startSelectionAt` 在热区内 bail（origin 置 null）→ 后续 move 全部早退 → 选区不变。**修复**：长按在手柄热区胜出时改为反查侧别并 `_beginHandleDrag`，拖拽中优先 `_updateHandleDrag`，收尾走 `_cancelLongPress`/`onLongPressEnd`；新增 `_handleSideAt`。实机复验：慢拖「天」→「天黄」生效（修复前不变），快拖照常。门禁：analyze 0、widget 2417、unit 3836（+1 skipped）。**残留**：慢拖前 500ms 仍无反馈（彻底零延迟需绕开竞技场，影响面大未做）。 | 已知缺陷（可用性，机制待查） | 需专项排查（0.5~1 天） | **需裁决**：A 专项排查后再决定 R49 是否真正完成；B 接受当前行为（快拖可用、慢拖不可用）并登记为已知限制。**建议 A**——慢速拖动是自然操作，不查清就宣布完成风险太高 | 关闭 |
| R55 | 外观页其余 5 项形态差异对齐参考版 | R50 重采发现（2026-11-28）；2026-12-24 用户裁决「按参考版界面 UI」 | **已裁决对齐参考版（2026-12-24 用户：「3、重构的UI主要参考，参考版界面UI」）**。五项：① 主题模式三段带图标；② 主题预设卡形态；③ 命名「自定义」vs「默认」；④ 动态取色（Material You）；⑤ 分区结构 + 页尾「恢复默认主题配置」。参考证据：`parity_shots/ref_2.0.514_round2_20261128/ref_3.26.19_appearance_{top\|mid\|bottom}.png`。 **5 项已全部完成（2026-12-25）**：① `b1ad3c000d`；② `2d489616a2`；③ 改 `tool/gen_md3_colors.py` 后重跑生成 `1b0c3d9242`；④ 复用既有 `dynamic_color` + `wallpaperColorFollow` 链路 `a9c3897c36`；⑤ 分区对齐 + 页尾恢复默认 `9d6015fc25`（自定义主题抽至 `CustomThemeScreen`，配色风格/对比度移入无标题通用组，顶栏/底栏收进对话框，背景图片跳转卡）。原有功能全部保留。**B2 修复 `2b4946e35e`**（ClipOval 内 SizedBox(48,48) + Row stretch；此前半圆高度塌缩为 0）。**实机验收通过（2.0.518 `903cfe832e` 9/10 PASS；B2 修复后 2.0.519 `c0da8a58e1` PASS）**：B 组 5 项全 PASS（三段图标、双色半圆像素各 5954px、自定义命名、动态取色、分区与恢复默认）。主代理独立门禁：analyze 0、widget 2429、unit 3838。**未对齐**：参考独有的「预见性返回手势/阅读界面共享元素动画/显示状态栏/启用滑动时动画/启用渐变模糊/主题风格」我方原本没有，本轮不新增（未授权）；预设行顺序与参考略有差异；动态取色仅 primary/accent 覆盖；恢复默认不删磁盘图片文件。 | 功能缺口（UI 对齐） | 2~4 天（已完成） | 需先出对齐清单逐项确认改动面 | 关闭（已实机验收） |
| R56 | R49 审查剩余 P2/P3（P2-3/P2-4/P2-5 + P3-1~12） | 代码审查 `dae5e5f8fa`（2026-11-28）；2026-12-24 用户裁决「5、现在处理」 | **已裁决现在处理（2026-12-24 用户：「5、现在处理」）**。P2-3 滚动模式跨 chunk 按下/滚动不清选区；P2-4 `_handleGeometry` 晚一帧导致误判 onHandle；P2-5「更多」面板一次折叠点击静默退回整段；P3-1~12（含中文无词典分词、无选区放大镜、跨页/跨章拖选不支持、手柄无淡入淡出动画等，逐条见审查报告）。逐条见 `docs/R49_CODE_REVIEW_20261128.md` **已处理（2026-12-25，提交 `549ef4ac1d`）**：P2 三条全修 —— P2-3 滚动模式跨 chunk 按下/ScrollStart 清选区（`reader_page_view.dart` 新增 `_handleSelectionOutsidePointerDown` + `NotificationListener<ScrollStartNotification>`）；P2-4 `_setSelection(null)` 同步清几何 + `_syncHandleGeometryNow()` 立即生效；P2-5 「更多」面板只在**有效非折叠**新选区时才关闭初始选区。P3 修 9 条（P3-1 删死代码 `update()`/`copyWith`、P3-3 松手不再多振动、P3-4 长按空白吸附邻近文本、P3-5 拖出页面上下边界保持端点不变、P3-6 切片段重选基线用切片首末行、P3-7 `_disposed` 守卫、P3-8 chunk 加 `ObjectKey(pageInfo)`、P3-9 跨段/CRLF 笔记上下文支持绝对终点、P3-12 `isCollapsed` 注释）；**P3 登记 3 条**：P3-2 手柄淡出/白色 shadow（纯视觉，待实机观感批次）、P3-10 选区态按下中止 settle（可达性极低，不动 turn 状态机）、P3-11 测试 finder 脆（测试仍绿）。主代理独立门禁：analyze 0、widget 2428（+11）、unit 3838（+2，+1 skipped）。| 技术债（审查登记） | 1~2 天 | 与 R54 共用 `reader_text_content.dart` → 必须串行，不可并行改 | 关闭 |
| R57 | 「纯黑深色模式」开关在默认配色风格下无效（勾选但不生效） | 2.0.519 台账重采时发现（2026-12-25） | **已确认（实机 + 代码）**：默认「配色风格=关闭（内置色板）」时，外观页「纯黑深色模式」开关 a11y `checked=true` 但**画面像素零变化**；`flutter_legado/lib/app.dart:517-530` 里 `amoledDark: uiTheme.themeAmoled` 只在 `uiTheme.themeStyle != 'none'`（参数化引擎）分支里传；默认 `themeStyle=none` 走 `Md3Palettes.byId` 内置色板路径，**该开关完全不参与**。用户可见后果：打开开关没有任何效果（且开关状态持久化，看起来已生效）。参考版是否有对应行为需核实（参考版可能只在参数化引擎下提供该开关） | 已知缺陷（用户可见，开关假生效） | 0.5 天 | **需裁决**：A 让 AMOLED 在 `themeStyle=none` 也生效（内置色板暗色背景改纯黑）；B 仅在参数化引擎下显示该开关（对齐参考版可能的形态）；C 仅登记。**建议 A 或 B 之前先核实参考版**——若参考版也在参数化下才给该开关，选 B 更贴近。 **参考版行为已核实（2026-12-25，报告 `docs/R57_REFERENCE_BEHAVIOR_20261225.md`，证据 `docs/parity_shots/r57_ref_20261225/`）**：参考版「主题风格」是 `compose_engine`，仅 Material Design/Miuix 两项，无「关闭」；「纯黑深色模式」是配色方案解析后的后置覆盖（`ThemeEngine.kt:63-64,132-143`），不依赖调色板样式——实机深色下内置预设（草野）关 `#12140E`→开 `#000000`（93.4% 像素变化）、动态取色与参数化自定义 TonalSpot 同样生效；仅 Miuix 引擎下隐藏该开关（我方无 Miuix，无需此逻辑）。**建议 A**（让 AMOLED 在 `themeStyle=none` 也生效，落地时统一覆盖角色：参考版 surface/background `#000`、surfaceContainerLow `#0A0A0A`、surfaceContainer `#121212`）。**待用户裁决**。**已实施（2.0.520，提交 `46ca449e95`）**：方案 A —— 主题公共层抽出 `amoledDarkRoles`/`applyAmoledToPalette`，内置色板路径（`themeStyle=none`）与参数化路径共用同一套 AMOLED 覆盖（background/surface/surfaceContainerLowest `#000000`、surfaceContainerLow `#0A0A0A`、surfaceContainer/surfaceContainerHigh `#121212`）；新增 `flutter_legado/test/unit/theme_amoled_test.dart`。**实机验收通过（2.0.520+521，`docs/DEVICE_ACCEPTANCE_20261225_2.0.520.md`，7/7 PASS）**：深色+配色风格=关闭（def）关 `#101418`→开 `#000000`（卡片 `#1D2024`→`#0A0A0A`，差异 85.16%）；内置预设草野 `#12140E`→`#000000`（与参考版实测一致）；浅色不受影响；参数化 Tonal Spot 无回归；恢复初始逐像素 0 差异。 | P2（已关闭） |

---

## 三、文档与代码不一致项（16 处，逐条给证据）

| # | 文档表述 | 实际状态 | 证据 |
|---|---|---|---|
| **I-01** | `L1289`（最后一条，2026-11-20）「下一步：L10N 阶段 3（剩约 54 处）、**C1 逐表备份忽略**」 | **C1 已完成**（2026-11-18 `65fbe842e0`） | `rust/legado-ffi/src/api/backup_api.rs:529-700`（`BACKUP_IGNORE_IDENTIFIERS` 28 别名 → 16 段）、`:832-839`、`:1160-1164`；Dart `backup_content_service.dart` + `backup_content_dialog.dart` + `webdav_settings_screen.dart:148-213`；`API_CONTRACT.md:15/849/875`；`CHANGELOG.md:25`；测试 `backup_content_service_test.dart` 11 例 + `webdav_settings_test.dart` 2 例全过（`docs/evidence/batch47b/spot2b_backup_content_service.log`） |
| **I-02** | 「L10N 剩约 54 处」（`L1285`/`L1287`/`L1289` 三处） | 实测 **4391 处** UI 中文字面量 / **288 文件** / **3197 条去重** | Python 扫描 `flutter_legado/lib`（排除 `app_strings.dart` 与 `debugPrint`/`assert`）：`occurrences 4587`、`distinct 3197`；仅排除日志后 4391。Top 文件 `reader_config_panel_builders.part.dart` 141 处（如 `'翻页模式'`、`'自动翻页'`、`'点击区域设置'`） |
| **I-03** | 「tmp_* 69 个 60GB + .tmp/ 4.5GB」（`L1285` 批45 遗留⑤） | 实测 `tmp_debug` **1.1 GB / 42 个 acceptance 目录**、`tmp_*` 合计 **1.2 GB / 16 项**、`.tmp` **645 MB** | `du -sh tmp_debug` = 1.1G；`ls -d tmp_debug/device_acceptance_*` = 42；`du -ch tmp_*` = 1.2G；`du -sh .tmp` = 645M。真实大头是 `rust/target` 329G（构建产物，已 gitignore） |
| **I-04** | 「7 个零引用组件…待移动」（`L1285` 批45 遗留④） | **已移动完成**，仅剩 `git rm` | `git ls-files docs/pending_deletion` 列出 7 个 `.dart`；全 `lib/` 逐类名 grep 7/7 命中 0；`test/` 零引用 |
| **I-05** | 「书源 JS `openVideoPlayer` 浮窗直启仍绕过闸门（P2）」（`L1285` 批45 遗留⑥） | **已修** | `30d404de04`（批42 P2-7）；`platform_bridge_service.dart:1046-1099` 两分支均过 `_allowOpenVideoPlayer`；`fea0555073` 载荷带 `bookUrl`；`85d1f8b3ec` 补 e2e 用例 |
| **I-06** | 「`is_invalid_group` 的 `contains("失效")` … 会误删用户自建分组」（`L1285` 批45 遗留⑧） | **已改为精确白名单** | `e6f53a1e76`（B14）；`legado-fetcher/src/source_check.rs:84-105` 的 `invalid_group_names_domain()` 为 10 项精确匹配，注释明示「与上游 `"失效" in it` 是有意偏离」 |
| **I-07** | 「L10N 阶段 2/3 待续——全 `lib/` UI 层仍剩约 **6137 处**（Top：`theme_config_screen` 263、`read_aloud_settings_screen` 189、`reader_config_panel_builders.part` 139）」（批39 遗留①） | **Top 两个文件已清零**（阶段 2 `589b353053`） | 实测 `theme_config_screen.dart` ui_cjk=**0**（12 处均为 `debugPrint`）、`read_aloud_settings_screen.dart` ui_cjk=**0**（2 处 debugPrint/assert）、`webdav_settings_screen.dart` ui_cjk=**0**、`rss_source_manage_screen.dart` 0、`source_edit_screen*.dart` 全部 0 |
| **I-08** | 批39 遗留③「`lastUpdateTime` 编辑打戳缺失」 | **已修** | `5e33216758`（B12）；`api/source.rs:82-136` 注释与 `apply_last_update_time` 实现齐备 |
| **I-09** | 批39 遗留⑦「FFI 路径不更新 `respondTime`」 | **已修** | `e6f53a1e76`（B13）；`api/source_check_api.rs:471-473/583-613` |
| **I-10** | 批29「滚动模式规则与手动高亮均未接线」（`reader_page_view.dart:1285` 注释自述） | **已接线** | `reader_page_view.dart:2399-2404`（分页路径）与 `:2424-2426`（滚动回退路径）均传 `highlightMatches` |
| **I-11** | 批37 遗留③「设置页清理缓存副标题与实际范围不符（P3）」 | **已修** | `bfcf16d21e`；`app_strings.dart:512` = 「清除章节缓存与书源缓存 / Clear chapter and source caches」 |
| **I-12** | 批38 遗留⑥「本地跑 `flutter test` 前须先 `cargo build -p legado-ffi --features quickjs`」+ 「CI Flutter 3.50.0、本地 3.44.8」 | 现状：本地 **3.44.8**（实测 `flutter --version`），CI 未在本轮核实；`flutter analyze` 实测 **0 issue**（`No issues found!`） | `flutter --version` → 3.44.8；`flutter analyze --no-fatal-infos` → `No issues found! (ran in 34.3s)` |
| **I-13** | `README.md:71`「当前版本：**2.0.510+511**」 | 实际 `pubspec.yaml:4` = **2.0.512+513**；`updateLog.md` 已到 2.0.512 | `grep "^version" flutter_legado/pubspec.yaml`；`CHANGELOG.md:5 ## [2.0.512]` |
| **I-14** | `README.md:71`「当前版本：**2.0.510+511**」（对应 R45，2026-11-24 复核） | **已自然闭环**：`README.md:71` = **2.0.514+515**，与 `pubspec.yaml:4` = **2.0.514+515** 完全一致，无需改动 | `grep -n "^version" flutter_legado/pubspec.yaml` → `4:version: 2.0.514+515`；`README.md:71` 同值（Python `-X utf8` 读取核实） |
| **I-15** | `docs/DEVELOPMENT.md:38`「31 个 Repository」+「当前 119」；`:100`「31 Repository」（对应 R46，2026-11-24 修正） | **已修正**：两处 `31` → **32**（`repository/*.rs` 排除 `mod.rs` = 32）；同段落 Schema 版本 `119` → **120** | `ls rust/legado-db/src/repository/*.rs \| wc -l` → **33**（含 `mod.rs`）；`ls rust/legado-db/src/repository/ \| grep -v "^mod.rs$" \| wc -l` → **32**；`grep -n "SCHEMA_VERSION" rust/legado-db/src/schema.rs` → `109:pub const SCHEMA_VERSION: u32 = 120;` |
| **I-16** | `docs/DEVELOPMENT.md:63`「要求 Flutter SDK >= 3.11.5」；`README.md:36`「Flutter SDK >= 3.8.0」；`docs/DEVELOPMENT.md:109`「test/ 548 个 .dart 文件」（2026-11-24 顺带排查发现） | **已修正**：两处 SDK 下限改为 **>= 3.44.8**（CI `FLUTTER_VERSION` 固定值，`pubspec.lock` 硬下限 `flutter: ">=3.44.0"`）；测试文件数 `548` → **555** | `grep -rn "FLUTTER_VERSION" .github/workflows/*.yml` → `flutter-release.yml:15` / `ios-build.yml:20` = `3.44.8`；`python -c "...pubspec.lock..."` → `flutter: ">=3.44.0"`；`find flutter_legado/test -name "*.dart" \| wc -l` → **555** |

> 说明：`I-01`~`I-11` 属「文档滞后于代码」（代码已修/已做，文档未回销）；`I-12`/`I-13` 属「入口文档与实际环境/版本不一致」；`I-14`~`I-16` 为 2026-11-24 文档维护批次新增（I-14/I-15 对应 R45/R46 回销，I-16 为同批顺带排查发现的过期 SDK 下限与测试文件数）。本仓历史上多次出现「正文滞后」先例（`L1255` 审查批E 已登记过同类义务）。

---

## 四、建议优先处理的 5 项

### 1️⃣ R01 — 重建三 ABI `.so`（发版阻断）
**理由**：`rust-fingerprint.ps1 -Check` 实测 `DECISION=REBUILD`，arm64 与 x86_64 的 `.so` 指纹均为 `0288169cb3f2a677…`，当前源码指纹 `b1c0003bb55e7f8d…`。差异来自 `c3d95bda8e` 对 `audio_cache_api.rs` 的改动。若此时打 release 包，**HLS 缓存相关的任何修复都不会进包**——这类「`.so` 陈旧导致假通过」在本仓有过先例（`L234` 记录）。工作量仅 0.5 天，风险最低、收益最直接。

### 2️⃣ R02 — L10N 阶段 3 重新排期（数字需先纠正）
**理由**：文档说 54 处，实际 4391 处（80 倍差）。这不是「收尾」而是「还有大半个阶段」。必须先让用户知道真实体量，再决定：分批（每批 ≤300 处，约 15 批）／缩小范围（仅保留高频路径）／或明确「英文为部分覆盖」并在 UI 明示。**不纠正数字就派单，会立刻造成第二批「发现还剩 4000 处」的返工**。

### 3️⃣ R04 — JS `setCookie` → App 罐单向补齐
**理由**：批38 已把三罐收敛为「HTTP→JS 单向」，「JS→HTTP」仍是断点。后果是**登录态两侧可能不一致**：书源脚本用 `java.setCookie` 写入的会话，主链路 HTTP 请求（详情/目录/正文）看不到，表现为「脚本登录成功但下一次请求 401」。属安全/可用性交叉面，且有明确实现路径（`JsCookieDbSink::upsert` 内补一次 `shared_cookie_store` 写穿，锁序 D→C→P→G 已在批38 论证）。

### 4️⃣ R05 + R06 + R07 — Web 写面三个已知缺陷打包
**理由**：三项同在 `legado-server` 源管理面，可一次派单、一次验收：
- `GET /api/sources` 免令牌返回含 `variable`（登录态）且无 `no-store` —— 同网段任意设备可读取全部书源凭据；
- `repo_url` 无 DNS 解析后校验 —— SSRF 面（字面量已拦，解析后未拦）；
- `PUT` 改 URL 留旧行 —— 数据面产生重复源。

前两项是批23/24 建立令牌体系后的**同类遗漏**（当时只覆盖写方法与 webbook 四端点），属体系一致性缺口；第三项是数据正确性。

### 5️⃣ R22 + R24 + R47 — 仓库卫生一次清账
**理由**：三项都是「已判定、零风险、只差执行」的清理：7 个零引用组件（观察期已满、grep 已复核 0）、`tmp_debug` 1.1 GB + `tmp_*` 1.2 GB（已被 gitignore，纯磁盘占用）、8 个未跟踪证据目录。合计 30~40 分钟。放在这里而不是更低优先级，是因为**它们持续干扰后续盘点**（本轮盘点就被「69 个 60GB」的错误数字误导了一次）。

---

## 五、核实方法与可复现命令

```bash
# 1. 计划文档读取（Git Bash 的 grep 对中文不可靠，必须 Python + UTF-8）
python -c "import io; print(len(io.open('docs/REFACTORING_ACTIVE_PLAN.md',encoding='utf-8').read().splitlines()))"
# → 1289

# 2. C1 逐表备份忽略
grep -rn "BACKUP_IGNORE_IDENTIFIERS\|load_ignored_backup_sections" rust/legado-ffi/src/api/backup_api.rs
git merge-base --is-ancestor 65fbe842e0 HEAD && echo YES   # → YES
git show --stat 65fbe842e0 | head -12                      # 8 文件 +1264/-130

# 3. L10N 实测（排除字符串表与日志）
#    Python 脚本：遍历 flutter_legado/lib/**/*.dart，跳过 src/l10n/app_strings.dart，
#    跳过含 debugPrint/assert(/log( 的行与 // 注释行，正则匹配含 CJK 的字符串字面量
#    → occurrences 4587 / distinct 3197 / 288 文件

# 4. HLS 四条边界
grep -n "SAMPLE-AES" rust/legado-ffi/src/api/hls_playlist.rs           # :740-745 硬 Err
grep -n "KEYFORMAT" rust/legado-ffi/src/api/hls_playlist.rs            # 0 命中（未解析）
grep -n "looks_like_m3u8\|first_chunk" rust/legado-ffi/src/api/audio_cache_api.rs  # :1065-1066
grep -n "timeout: None" rust/legado-ffi/src/api/audio_cache_api.rs     # :1294
grep -n "return Err(LegadoError::Network" rust/legado-ffi/src/api/audio_cache_api.rs  # :1703/:1756

# 5. 7 个零引用组件
git ls-files docs/pending_deletion
for c in SearchBarWidget SwipeAction SourceCard TagChip BadgeWidget ChapterTile CustomProgress; do
  echo "$c -> $(grep -rn "\b$c\b" flutter_legado/lib --include=*.dart | wc -l)"; done   # 全 0

# 6. 磁盘占用
du -sh tmp_debug .tmp; du -ch tmp_* | tail -1; du -sh rust/target

# 7. WebDAV getConfig stub 缺失
for f in $(grep -rln "WebDavSettingsScreen" flutter_legado/test/); do
  grep -q "getConfig" "$f" || echo "NO_STUB: $f"; done
# → 8 个文件 NO_STUB（仅 settings_test.dart 有）

# 8. 门禁现状（本轮实测）
cd flutter_legado && flutter analyze --no-fatal-infos     # → No issues found!
cd rust && CARGO_HTTP_PROXY="" cargo fmt --all -- --check  # → exit 0
pwsh rust/scripts/rust-fingerprint.ps1 -Check             # → DECISION=REBUILD
```

---

## 六、按类型的完整分布

| 类型 | 编号 | 数量 |
|---|---|---|
| **功能缺口** | R02、R26、R30、R42 | 4 |
| **已知缺陷** | R04、R05、R06、R07、R17、R18、R19、R20、R25、R29、R33、R44 | 12 |
| **文档偏差** | R43 | 1（R45、R46 已于 2026-11-24 闭环，移出） |
| **实机项** | R36、R37、R38、R39、R40 | 5 |
| **技术债** | R01、R21、R22、R23、R24、R28、R31、R32、R34、R35、R47 | 11（R41 已于 2026-11-24 闭环，移出） |
| **已对齐（无需做）** | R03、R08、R09、R10、R11、R12、R13、R14、R15、R16、R27 | 11 |

> 合计 4+12+1+5+12+11 = **45**（原始 47 项，R45、R46 已于 2026-11-24 闭环后移出「文档偏差」类）。其中「已对齐 11 项」为**本轮核实后确认无需动作**（代码已实现，文档未回销），建议在 ACTIVE_PLAN 一次性回销，避免下轮盘点再次误入清单。
> 第三节另列 **16 处文档与代码不一致**（I-01~I-16），其中 11 处即上述「已对齐」项的成因，5 处（I-12 环境口径、I-13/I-14 README 版本、I-15 DEVELOPMENT 结构数字、I-16 SDK 下限与测试文件数）独立于 R 编号。

---

## 七、给下一批派单的直接建议

| 批次 | 内容 | 文件面（互不重叠） | 可否并行 |
|---|---|---|---|
| **批 A** | R01 `.so` 三 ABI 重建 + 冒烟 | 仅构建产物 | 独占（构建期不能跑 flutter test） |
| **批 B** | R05+R06+R07 Web 写面三缺陷 | `rust/legado-server/src/{routes.rs,handlers/source.rs,handlers/source_update.rs,web_assets.rs}` | 可与批 C 并行 |
| **批 C** | R22+R23+R47 仓库卫生清账 | `docs/pending_deletion/**`、`docs/evidence/**` | 可与批 B 并行 |
| **批 D** | R04 JS→App 罐单向补齐 | `rust/legado-ffi/src/http_state.rs` + `rust/legado-js/src/host_api/cookie_store.rs` | 需独立（锁序敏感） |
| **批 E** | R25 8 个测试 stub（R45/R46 已于 2026-11-24 由文档维护批次闭环） | `flutter_legado/test/widget/webdav_*.dart` | 可与批 B/C 并行 |
| **批 F** | R17~R21 HLS 五条边界 | `rust/legado-ffi/src/api/{hls_playlist.rs,audio_cache_api.rs}` | 需独立（同文件） |
| **批 G** | R02 L10N 分批（每批 ≤300 处，先按目录切） | 按目录分批 | 每批内可拆两子代理 |

**建议先做的三件事（零代码）**：
1. 把 I-01~I-16 的 16 处不一致回销进 ACTIVE_PLAN（尤其「C1 已完成」与「L10N 真实量」；I-14/I-15/I-16 已于 2026-11-24 在 `README.md` / `docs/DEVELOPMENT.md` 就地修正）；
2. 修正 `L1285`/`L1287`/`L1289` 三处「54 处」为实测口径（并注明统计方法，便于下轮复核）；
3. 修正 `L1285` 的「69 个 60GB + 4.5GB」为实测「`tmp_debug` 1.1G / `tmp_*` 1.2G / `.tmp` 645M / `rust/target` 329G」。

---

*报告生成：2026-11-20 ｜ 基线 `c3d95bda8e` / 2.0.512+513 ｜ 只读调研，未改任何代码*

---

## 附录 A：`tmp_debug/device_acceptance_*` 42 个目录处置盘点（2026-11-20）

> 只读盘点，**未删除任何文件**。处置需用户裁决。

### A.1 统计口径

- 清点对象：`tmp_debug/` 下 42 个 `device_acceptance_*` 目录（全部被 `.gitignore:44-45` 忽略，`git ls-files tmp_debug` = 0）
- 实测总量：`tmp_debug` 合计 **1.02 GB / 8,657 文件**，其中 acceptance 42 目录 **0.80 GB / 7,068 文件**，其余 272 项 **0.23 GB**（最大为 `e2e_5558` 162.8 MB / 1,164 文件）
- 归档比对方法：对每个文件算 SHA-256，与 `docs/evidence/**`（2,453 文件 / 1,689 唯一哈希）+ `docs/materials_*`（73 个目录 / 6,250 文件 / 5,477 唯一哈希）合并索引比对；>16 MB 文件跳过哈希、只按文件名核对
- 「已归档」列以**截图**为口径（截图是验收结论的承重证据；`.log`/`.txt`/`.xml` 属原始过程日志，可由文档结论覆盖）
- 「唯一副本」= 该目录内**未被任一归档目录覆盖的非日志文件**数（含 `.db`/`.json`/`.sql`/`.sh`/`.py`/`.cbz`/`.png` 等）

### A.2 分类表

> **处置状态（2026-11-23）**：下表 42 个目录已全部处置完毕（40 个由本次归档后删除，2 个由并行提交 `205214c19b` 处置）。逐目录归档位置、png/xml 数量与丢弃量见 **A.8**。

| # | 目录名 | 大小 | 文件数 | mtime 范围 | 主要类型 | 截图归档情况 | 唯一非日志副本 | 建议 |
|---|---|---|---|---|---|---|---|---|
| 1 | `device_acceptance_20261026` | 3.3 MB | 51 | 2026-10-26~2026-10-26 | .xml×21、.txt×14、.png×13、.log×2 | 0/13 | 14 | **需先归档** |
| 2 | `device_acceptance_20261027` | 32.6 MB | 407 | 2026-10-27~2026-10-27 | .xml×186、.png×129、.txt×59、.json×19 | 0/129 | 146 | **需先归档** |
| 3 | `device_acceptance_20261027_7z` | 21.4 MB | 228 | 2026-10-27~2026-10-28 | .txt×50、.png×37、.xml×36、(noext)×20 | 0/37 | 72 | **需先归档** |
| 4 | `device_acceptance_20261027_backup_pwd` | 15.4 MB | 176 | 2026-10-27~2026-10-27 | .xml×90、.png×36、.txt×24、.b64×6 | 0/36 | 58 | **需先归档** |
| 5 | `device_acceptance_20261027_export_tree` | 8.6 MB | 122 | 2026-10-28~2026-10-28 | .png×42、.xml×41、.txt×30、.json×6 | 0/42 | 49 | **需先归档** |
| 6 | `device_acceptance_20261027_remote_book` | 10.8 MB | 113 | 2026-10-27~2026-10-27 | .png×73、.txt×18、.log×9、.xml×6 | 0/73 | 80 | **需先归档** |
| 7 | `device_acceptance_20261027_rss_bridge` | 8.9 MB | 106 | 2026-10-27~2026-10-27 | .png×51、.txt×17、.xml×14、.sql×8 | 0/51 | 71 | **需先归档** |
| 8 | `device_acceptance_20261028_batch2729` | 14.0 MB | 108 | 2026-10-28~2026-10-28 | .png×70、.txt×16、.db×6、.log×6 | 0/70 | 82 | **需先归档** |
| 9 | `device_acceptance_20261028_batch31` | 13.7 MB | 85 | 2026-10-29~2026-10-29 | .png×52、.txt×19、.log×5、.json×4 | 0/52 | 60 | **需先归档** |
| 10 | `device_acceptance_20261028_batch34` | 14.0 MB | 125 | 2026-10-29~2026-10-29 | .png×54、.xml×46、.txt×17、.log×5 | 0/54 | 57 | **需先归档** |
| 11 | `device_acceptance_20261029_batch35` | 9.1 MB | 60 | 2026-10-29~2026-10-29 | .png×35、.txt×11、.log×6、.xml×3 | 0/35 | 40 | **需先归档** |
| 12 | `device_acceptance_20261029_batch36` | 12.6 MB | 120 | 2026-10-29~2026-10-29 | .png×81、.log×11、.xml×11、.txt×9 | 0/81 | 88 | **需先归档** |
| 13 | `device_acceptance_20261029_batch37` | 17.1 MB | 181 | 2026-10-29~2026-10-29 | .xml×79、.png×73、.txt×14、.log×3 | 0/73 | 85 | **需先归档** |
| 14 | `device_acceptance_20261029_batch38` | 19.6 MB | 277 | 2026-10-30~2026-10-30 | .xml×147、.png×108、.json×6、.txt×6 | 0/108 | 121 | **需先归档** |
| 15 | `device_acceptance_20261029_batch40` | 23.3 MB | 147 | 2026-10-30~2026-11-17 | .png×111、.txt×12、.log×8、.xml×6 | 0/111 | 121 | **需先归档** |
| 16 | `device_acceptance_20261030_batch39_43` | 38.5 MB | 908 | 2026-10-30~2026-10-30 | .xml×773、.png×49、.sh×38、.log×26 | 49/49 | 50 | **需先归档** |
| 17 | `device_acceptance_20261031_batch1a` | 10.6 MB | 163 | 2026-10-31~2026-10-31 | .xml×91、.png×55、.sh×10、.txt×5 | 55/55 | 10 | **需先归档** |
| 18 | `device_acceptance_20261031_batch1b1` | 5.0 MB | 57 | 2026-10-31~2026-10-31 | .png×23、.xml×14、.sh×12、.txt×6 | 23/23 | 12 | **需先归档** |
| 19 | `device_acceptance_20261031_batch1b3` | 5.9 MB | 119 | 2026-10-31~2026-10-31 | .xml×85、.png×24、.sh×3、.txt×3 | 24/24 | 5 | **可删** |
| 20 | `device_acceptance_20261031_batch9a` | 15.6 MB | 226 | 2026-10-31~2026-10-31 | .xml×115、.png×97、.sh×8、.log×3 | 97/97 | 11 | **需先归档** |
| 21 | `device_acceptance_20261031_batch9b1` | 9.9 MB | 68 | 2026-10-31~2026-10-31 | .xml×24、.png×18、.log×11、.sql×8 | 18/18 | 9 | **需先归档** |
| 22 | `device_acceptance_20261031_batch9b2` | 16.2 MB | 113 | 2026-10-31~2026-11-01 | .png×55、.xml×34、.log×11、.txt×6 | 45/55 | 17 | **需先归档** |
| 23 | `device_acceptance_20261031_batch9b4` | 4.2 MB | 128 | 2026-10-31~2026-10-31 | .xml×92、.png×16、.log×11、.json×4 | 15/16 | 7 | **需先归档** |
| 24 | `device_acceptance_20261101_batch1b2a` | 21.4 MB | 202 | 2026-11-01~2026-11-01 | .png×116、.xml×81、.txt×2、.log×2 | 55/116 | 62 | **需先归档** |
| 25 | `device_acceptance_20261101_batch1b2a_reverify` | 19.4 MB | 132 | 2026-11-01~2026-11-01 | .png×83、.xml×44、.txt×2、.log×2 | 35/83 | 49 | **需先归档** |
| 26 | `device_acceptance_20261101_batch2a1` | 111.9 MB | 98 | 2026-11-01~2026-11-01 | .png×82、.txt×6、.log×5、.json×2 | 78/82 | 8 | **需先归档** |
| 27 | `device_acceptance_20261101_batch2b1a` | 30.5 MB | 97 | 2026-11-01~2026-11-01 | .png×78、.txt×7、.log×5、.jpg×2 | 76/80 | 7 | **需先归档** |
| 28 | `device_acceptance_20261101_batch2b1b1` | 1.0 MB | 23 | 2026-11-01~2026-11-01 | .xml×6、.log×6、.py×6、.sh×2 | 0/1 | 10 | **需先归档** |
| 29 | `device_acceptance_20261101_batch9b6` | 29.5 MB | 83 | 2026-11-01~2026-11-01 | .txt×59、.png×16、.log×3、.py×2 | 16/16 | 3 | **可删** |
| 30 | `device_acceptance_20261101_batch9b6c` | 21.1 MB | 104 | 2026-11-01~2026-11-01 | .xml×53、.png×32、.txt×11、.log×6 | 32/32 | 2 | **可删** |
| 31 | `device_acceptance_20261101_reverify` | 14.5 MB | 61 | 2026-11-01~2026-11-01 | .png×50、.log×5、.json×3、.py×2 | 34/50 | 21 | **需先归档** |
| 32 | `device_acceptance_20261102_batch2b1b2a` | 5.1 MB | 21 | 2026-11-02~2026-11-02 | .png×5、.txt×5、.log×5、.xml×3 | 0/5 | 8 | **需先归档** |
| 33 | `device_acceptance_20261102_reverify_saf` | 83.1 MB | 94 | 2026-11-02~2026-11-02 | .xml×67、.txt×15、.png×5、.log×5 | 0/6 | 7 | **需先归档** |
| 34 | `device_acceptance_20261103_batch2b1b2b` | 58.2 MB | 379 | 2026-11-03~2026-11-03 | .png×194、.xml×154、.txt×16、.log×5 | 59/196 | 145 | **需先归档** |
| 35 | `device_acceptance_20261103_batch2b2a` | 5.7 MB | 220 | 2026-11-02~2026-11-03 | .xml×197、.txt×6、.log×6、.py×5 | 0/3 | 11 | **需先归档** |
| 36 | `device_acceptance_20261103_batch2b2b` | 20.7 MB | 294 | 2026-11-03~2026-11-03 | .xml×178、.png×104、.txt×6、.log×5 | 104/104 | 1 | **可删** |
| 37 | `device_acceptance_20261103_batch2b2c` | 4.1 MB | 86 | 2026-11-03~2026-11-03 | .xml×33、.png×26、.html×17、.txt×4 | 0/26 | 45 | **需先归档** |
| 38 | `device_acceptance_20261103_m1` | 10.7 MB | 194 | 2026-11-03~2026-11-03 | .xml×110、.png×62、.txt×12、.log×8 | 34/62 | 30 | **需先归档** |
| 39 | `device_acceptance_20261103_m2` | 10.5 MB | 153 | 2026-11-03~2026-11-03 | .xml×88、.png×47、.log×10、.txt×7 | 47/47 | 1 | **可删** |
| 40 | `device_acceptance_20261103_m3` | 12.9 MB | 239 | 2026-11-03~2026-11-03 | .xml×160、.png×63、.log×8、.txt×7 | 62/63 | 2 | **需先归档** |
| 41 | `device_acceptance_20261103_reverify` | 9.6 MB | 158 | 2026-11-03~2026-11-03 | .xml×147、.log×6、.txt×3、.py×2 | 无截图 | 2 | **可删** |
| 42 | `device_acceptance_20261104` | 16.9 MB | 342 | 2026-11-03~2026-11-03 | .png×147、.xml×127、.html×26、.txt×21 | 102/149 | 86 | **需先归档** |

**合计**：42 目录 / 0.80 GB。其中「可删」6 个（97.2 MB），「需先归档」36 个（719.8 MB）。

### A.3 「可删」清单（截图已 100% 命中归档，剩余唯一副本 ≤5 个脚本文件）

| 目录 | 大小 | 截图命中 | 唯一非日志副本（文件名） |
|---|---|---|---|
| `device_acceptance_20261031_batch1b3` | 5.9 MB | 24/24 | `data/build-android-bom.ps1`、`data/setcfg.sh`、`data/reparse_via_settings.sh`、`data/qa1b3_expect.json`、`data/dbq3.sh` |
| `device_acceptance_20261101_batch9b6` | 29.5 MB | 16/16 | `data/uia.py`、`data/locks.py`、`data/s5_probe.sh` |
| `device_acceptance_20261101_batch9b6c` | 21.1 MB | 32/32 | `data/s2_lockscreen.sh`、`data/probe.sh` |
| `device_acceptance_20261103_batch2b2b` | 20.7 MB | 104/104 | `scripts/dev.py` |
| `device_acceptance_20261103_m2` | 10.5 MB | 47/47 | `scripts/ui.py` |
| `device_acceptance_20261103_reverify` | 9.6 MB | 0/0 | `scripts/ui.py`、`scripts/open_nav_sheet.py` |

### A.4 「需先归档」中的重点（唯一副本 ≥40 个非日志文件）

| 目录 | 大小 | 唯一非日志副本 | 说明 |
|---|---|---|---|
| `device_acceptance_20261027` | 32.6 MB | 146 | 截图仅 0/129 命中，UI 树与截图未入库 |
| `device_acceptance_20261027_7z` | 21.4 MB | 72 | 截图仅 0/37 命中，UI 树与截图未入库 |
| `device_acceptance_20261027_backup_pwd` | 15.4 MB | 58 | 截图仅 0/36 命中，UI 树与截图未入库 |
| `device_acceptance_20261027_export_tree` | 8.6 MB | 49 | 截图仅 0/42 命中，UI 树与截图未入库 |
| `device_acceptance_20261027_remote_book` | 10.8 MB | 80 | 截图仅 0/73 命中，UI 树与截图未入库 |
| `device_acceptance_20261027_rss_bridge` | 8.9 MB | 71 | 截图仅 0/51 命中，UI 树与截图未入库 |
| `device_acceptance_20261028_batch2729` | 14.0 MB | 82 | 截图仅 0/70 命中，UI 树与截图未入库 |
| `device_acceptance_20261028_batch31` | 13.7 MB | 60 | 截图仅 0/52 命中，UI 树与截图未入库 |
| `device_acceptance_20261028_batch34` | 14.0 MB | 57 | 截图仅 0/54 命中，UI 树与截图未入库 |
| `device_acceptance_20261029_batch35` | 9.1 MB | 40 | 截图仅 0/35 命中，UI 树与截图未入库 |
| `device_acceptance_20261029_batch36` | 12.6 MB | 88 | 截图仅 0/81 命中，UI 树与截图未入库 |
| `device_acceptance_20261029_batch37` | 17.1 MB | 85 | 截图仅 0/73 命中，UI 树与截图未入库 |
| `device_acceptance_20261029_batch38` | 19.6 MB | 121 | 截图仅 0/108 命中，UI 树与截图未入库 |
| `device_acceptance_20261029_batch40` | 23.3 MB | 121 | 截图仅 0/111 命中，UI 树与截图未入库 |
| `device_acceptance_20261030_batch39_43` | 38.5 MB | 50 | 截图仅 49/49 命中，UI 树与截图未入库 |
| `device_acceptance_20261101_batch1b2a` | 21.4 MB | 62 | 截图仅 55/116 命中，UI 树与截图未入库 |
| `device_acceptance_20261101_batch1b2a_reverify` | 19.4 MB | 49 | 截图仅 35/83 命中，UI 树与截图未入库 |
| `device_acceptance_20261103_batch2b1b2b` | 58.2 MB | 145 | 截图仅 59/196 命中，UI 树与截图未入库 |
| `device_acceptance_20261103_batch2b2c` | 4.1 MB | 45 | 截图仅 0/26 命中，UI 树与截图未入库 |
| `device_acceptance_20261104` | 16.9 MB | 86 | 截图仅 102/149 命中，UI 树与截图未入库 |

### A.5 两个「无对应验收文档」的目录

| 目录 | 大小 | 唯一非日志副本 | 风险 |
|---|---|---|---|
| `device_acceptance_20261026` | 3.3 MB | 14 | 全仓 `docs/*.md` 无任何引用，来源与结论不可追溯，**删除前必须先补文档或整目录归档** |
| `device_acceptance_20261103_batch2b2c` | 4.1 MB | 45 | 全仓 `docs/*.md` 无任何引用，来源与结论不可追溯，**删除前必须先补文档或整目录归档** |

### A.6 体积大头（删除收益集中处）

| 文件 | 大小 | 目录 |
|---|---|---|
| `logcat/final_session_2a1.log` | 99.4 MB | `device_acceptance_20261101_batch2a1` |
| `fixtures/saf_huge_48mb.png` | 45.8 MB | `device_acceptance_20261102_reverify_saf` |
| `fixtures/saf_33mb_padded.png` | 33.0 MB | `device_acceptance_20261102_reverify_saf` |
| `logcat/full_session_9b2.log` | 7.2 MB | `device_acceptance_20261031_batch9b2` |
| `logcat/session_2b1a.log` | 5.7 MB | `device_acceptance_20261101_batch2b1a` |
| `logcat/full_session_9b1*.sql`（`data/qa9b1_bulk20k.sql`） | 5.3 MB | `device_acceptance_20261031_batch9b1` |

> 单这两张 `saf_*` 大图 + 一个 99 MB logcat 即占 178 MB（占总量的 22%），且均为可再生成的压测夹具/原始日志。

### A.7 A.5 两个「无文档来源」目录处置结果（2026-11-23）

> 已整目录归档并补说明，原 `tmp_debug/` 目录删除。归档前后文件数与内容逐字节一致（`diff -r` 校验通过）。

| 原目录 | 归档位置 | 文件数 | 体积 | 推断用途与依据 |
|---|---|---|---|---|
| `device_acceptance_20261026` | `docs/evidence/acceptance_20261026/`（含 `README.md`） | 51 → 51 | 3.3 MB | **审查批 1~7 合并实机验收**（版本 **2.0.374+375**）。依据：`REFACTORING_ACTIVE_PLAN.md:831` 逐字点名该证据目录，且描述「冒烟 PASS + 6/6 针对性回归 PASS（阅读器/关于页堆转储/Web 服务+`/api/health` 200/RSS 管理页/恢复确认框）」；目录内 `package_info.txt`（2.0.374）、`pre/post_build_state.txt`（.so 重编指纹）、`smoke_skipbuild.log`（7/7 PASS）、`web_health.txt`（200 OK）、`ui_08_about.xml`（创建堆转储）、`ui_13_restore_confirm.xml`（确认恢复吗）逐项对应。`01_launch_shelf.png` 的历史崩溃 modal 解释了首轮 `smoke_build.log` 的 UI 检测失败（计划已登记的遗留 ②③） |
| `device_acceptance_20261103_batch2b2c` | `docs/evidence/acceptance_20261103_batch2b2c/`（含 `README.md`） | 86 → 86 | 4.1 MB | **设置批 2b-2c（书架/发现/RSS list-detail 双栏）设备验收首轮**（版本推断 **2.0.443+444**，时间链：收尾提交 `b77a77dfd0` 20:30:08 → 本目录 mtime 20:32~20:41 → 下一版本收尾 21:05）。直接自证：`scripts/dev.py` docstring「QA 2b-2c 设备交互辅助脚本…扩展自 2b-2b dev.py」；`data/` 语义树逐步对应 2b-2c 场景（未读单击/长按/已读直读/发现分类书单/RSS 三级下钻），`server/` 为 mock 站（`explore.html`/`book1~3`/`feed.xml`），`logcat/http_server.log` 证明夹具链路 200。**关键价值**：`shots/24_explore_bookinfo_right.png`、`shots/27_explore_back_after_replace.png` 直接留存 P1 缺陷（宽屏发现双栏点书 → 左侧发现页整块灰色 `ErrorWidget`），与 `DEVICE_ACCEPTANCE_20261104_BATCH2B2C.md` P1-O1 同构。注：同批次 22:30 正式轮与 23:42 回修复验轮的证据目录（`device_acceptance_20261104/`、`reverify_a2/`）不在本次范围 |

> 处置口径：两目录均**整目录归档、不筛选**（日志/脚本/语义树/截图/mock server 全留），保留原始 mtime；`docs/evidence/**` 已入库（`git ls-files docs/evidence` 非空），原 `tmp_debug/` 路径由 `.gitignore:49` 忽略。归档后两目录可视为「已归档」，不再计入本附录 A.2「需先归档」口径。


### A.8 附录 A.2 42 个目录处置结果（2026-11-23）

> 执行：ZCode 全栈工程师子代理 ｜ 起点 `84a062ca50`；执行期间并行代理提交 `205214c19b`（处置 #1、#37）与 `0837afef4f`，均未回退。
> 归档口径：**只归档承重证据** —— `.png` 截图与 `.xml` uiautomator dump **全量复制、不做内容去重**，保证归档目录内数量与源目录逐一相等（阶段 2 硬校验）。
> 丢弃口径：`.log` 与日志型 `.txt`（logcat/构建/测试过程输出）不入库，验收结论已由 `docs/DEVICE_ACCEPTANCE_*.md` 固化；逐文件清单留在各目录 `MANIFEST.txt`。
> 随同归档：`.db`（DB 升级前后快照）/`.json`/`.sql`/`.sh`/`.py`/`.cbz`/`.7z`/`.html` 等唯一副本。
> `fixtures/` 下的 `.txt`（小说正文、GBK 样本、种子文本）是测试载荷而非日志，已保留。

| # | 原目录 | 归档位置 | png | xml | 文件数 | 体积 | 丢弃 log/txt | 判定 |
|---|---|---|---|---|---|---|---|---|
| 1 | `device_acceptance_20261026` | `docs/evidence/acceptance_20261026/` | 13 | 21 | 51 | 3.3 MB | — | 需先归档 |
| 2 | `device_acceptance_20261027` | `docs/evidence/batch16_acceptance_20261027/` | 129 | 186 | 361 | 30.5 MB | 6 / 25 | 需先归档 |
| 3 | `device_acceptance_20261027_7z` | `docs/evidence/batch24_acceptance_20261027_7z/` | 37 | 36 | 108 | 5.8 MB | 7 / 38 | 需先归档 |
| 4 | `device_acceptance_20261027_backup_pwd` | `docs/evidence/batch17_acceptance_20261027_backup_pwd/` | 36 | 90 | 158 | 12.8 MB | 4 / 10 | 需先归档 |
| 5 | `device_acceptance_20261027_export_tree` | `docs/evidence/batch26_acceptance_20261027_export_tree/` | 42 | 41 | 94 | 4.7 MB | 2 / 22 | 需先归档 |
| 6 | `device_acceptance_20261027_remote_book` | `docs/evidence/batch18_acceptance_20261027_remote_book/` | 73 | 6 | 97 | 10.2 MB | 9 / 7 | 需先归档 |
| 7 | `device_acceptance_20261027_rss_bridge` | `docs/evidence/batch21_acceptance_20261027_rss_bridge/` | 51 | 14 | 85 | 6.5 MB | 4 / 15 | 需先归档 |
| 8 | `device_acceptance_20261028_batch2729` | `docs/evidence/batch27_29_acceptance_20261028/` | 70 | 3 | 94 | 10.7 MB | 6 / 6 | 需先归档 |
| 9 | `device_acceptance_20261028_batch31` | `docs/evidence/batch31_acceptance_20261028/` | 52 | 1 | 70 | 10.4 MB | 5 / 6 | 需先归档 |
| 10 | `device_acceptance_20261028_batch34` | `docs/evidence/batch34_acceptance_20261028/` | 54 | 46 | 113 | 11.6 MB | 5 / 7 | 需先归档 |
| 11 | `device_acceptance_20261029_batch35` | `docs/evidence/batch35_acceptance_20261029/` | 35 | 3 | 50 | 8.5 MB | 6 / 4 | 需先归档 |
| 12 | `device_acceptance_20261029_batch36` | `docs/evidence/batch36_acceptance_20261029/` | 81 | 11 | 98 | 11.6 MB | 11 / 9 | 需先归档 |
| 13 | `device_acceptance_20261029_batch37` | `docs/evidence/batch37_acceptance_20261029/` | 73 | 79 | 170 | 13.3 MB | 3 / 8 | 需先归档 |
| 14 | `device_acceptance_20261029_batch38` | `docs/evidence/batch38_acceptance_20261029/` | 108 | 147 | 267 | 15.9 MB | 3 / 5 | 需先归档 |
| 15 | `device_acceptance_20261029_batch40` | `docs/evidence/batch40_acceptance_20261029/` | 111 | 6 | 135 | 18.5 MB | 8 / 2 | 需先归档 |
| 16 | `device_acceptance_20261030_batch39_43` | `docs/evidence/batch39_43_acceptance_20261030/` | 49 | 773 | 874 | 18.8 MB | 26 / 7 | 需先归档 |
| 17 | `device_acceptance_20261031_batch1a` | `docs/evidence/batch1a_acceptance_20261031/` | 55 | 91 | 156 | 9.8 MB | 2 / 5 | 需先归档 |
| 18 | `device_acceptance_20261031_batch1b1` | `docs/evidence/batch1b1_acceptance_20261031/` | 23 | 14 | 49 | 4.1 MB | 2 / 6 | 需先归档 |
| 19 | `device_acceptance_20261031_batch1b3` | `docs/evidence/batch1b3_acceptance_20261031/` | 24 | 85 | 117 | 3.7 MB | 2 / 0 | 可删 |
| 20 | `device_acceptance_20261031_batch9a` | `docs/evidence/batch9a_acceptance_20261031/` | 97 | 115 | 223 | 15.5 MB | 3 / 0 | 需先归档 |
| 21 | `device_acceptance_20261031_batch9b1` | `docs/evidence/batch9b1_acceptance_20261031/` | 18 | 24 | 52 | 9.6 MB | 11 / 5 | 需先归档 |
| 22 | `device_acceptance_20261031_batch9b2` | `docs/evidence/batch9b2_acceptance_20261031/` | 55 | 34 | 99 | 8.7 MB | 11 / 3 | 需先归档 |
| 23 | `device_acceptance_20261031_batch9b4` | `docs/evidence/batch9b4_acceptance_20261031/` | 16 | 92 | 116 | 3.4 MB | 11 / 1 | 需先归档 |
| 24 | `device_acceptance_20261101_batch1b2a` | `docs/evidence/batch1b2a_acceptance_20261101/` | 116 | 81 | 200 | 21.3 MB | 2 / 0 | 需先归档 |
| 25 | `device_acceptance_20261101_batch1b2a_reverify` | `docs/evidence/batch1b2a_reverify_acceptance_20261101/` | 83 | 44 | 130 | 18.5 MB | 2 / 0 | 需先归档 |
| 26 | `device_acceptance_20261101_batch2a1` | `docs/evidence/batch2a1_acceptance_20261101/` | 82 | 2 | 88 | 11.6 MB | 5 / 5 | 需先归档 |
| 27 | `device_acceptance_20261101_batch2b1a` | `docs/evidence/batch2b1a_acceptance_20261101/` | 78 | 2 | 87 | 23.6 MB | 5 / 5 | 需先归档 |
| 28 | `device_acceptance_20261101_batch2b1b1` | `docs/evidence/batch2b1b1_acceptance_20261101/` | 1 | 6 | 17 | 0.0 MB | 6 / 0 | 需先归档 |
| 29 | `device_acceptance_20261101_batch9b6` | `docs/evidence/batch9b6_acceptance_20261101/` | 16 | 2 | 22 | 1.5 MB | 3 / 58 | 可删 |
| 30 | `device_acceptance_20261101_batch9b6c` | `docs/evidence/batch9b6c_acceptance_20261101/` | 32 | 53 | 88 | 6.7 MB | 6 / 10 | 可删 |
| 31 | `device_acceptance_20261101_reverify` | `docs/evidence/batch2b1a_reverify_acceptance_20261101/` | 50 | 1 | 56 | 11.8 MB | 5 / 0 | 需先归档 |
| 32 | `device_acceptance_20261102_batch2b1b2a` | `docs/evidence/batch2b1b2a_acceptance_20261102/` | 5 | 3 | 14 | 0.3 MB | 5 / 1 | 需先归档 |
| 33 | `device_acceptance_20261102_reverify_saf` | `docs/evidence/batch2b1b2a_saf_acceptance_20261102/` | 5 | 67 | 82 | 80.1 MB | 5 / 5 | 需先归档 |
| 34 | `device_acceptance_20261103_batch2b1b2b` | `docs/evidence/batch2b1b2b_acceptance_20261103/` | 194 | 154 | 371 | 57.4 MB | 5 / 2 | 需先归档 |
| 35 | `device_acceptance_20261103_batch2b2a` | `docs/evidence/batch2b2a_acceptance_20261103/` | 3 | 197 | 211 | 2.6 MB | 6 / 3 | 需先归档 |
| 36 | `device_acceptance_20261103_batch2b2b` | `docs/evidence/batch2b2b_acceptance_20261103/` | 104 | 178 | 288 | 14.3 MB | 5 / 0 | 可删 |
| 37 | `device_acceptance_20261103_batch2b2c` | `docs/evidence/acceptance_20261103_batch2b2c/` | 26 | 33 | 86 | 4.1 MB | — | 需先归档 |
| 38 | `device_acceptance_20261103_m1` | `docs/evidence/m1_acceptance_20261103/` | 62 | 110 | 181 | 9.0 MB | 8 / 3 | 需先归档 |
| 39 | `device_acceptance_20261103_m2` | `docs/evidence/m2_acceptance_20261103/` | 47 | 88 | 141 | 7.7 MB | 10 / 1 | 可删 |
| 40 | `device_acceptance_20261103_m3` | `docs/evidence/m3_acceptance_20261103/` | 63 | 160 | 230 | 8.6 MB | 8 / 1 | 需先归档 |
| 41 | `device_acceptance_20261103_reverify` | `docs/evidence/batch2b2a_reverify_acceptance_20261103/` | 0 | 147 | 150 | 2.8 MB | 6 / 2 | 可删 |
| 42 | `device_acceptance_20261104` | `docs/evidence/acceptance_20261104/` | 147 | 127 | 331 | 15.1 MB | 6 / 1 | 需先归档 |
| — | **合计 42** | 42 个新目录 | **2416** | **3373** | **6410** | **545.0 MB** | **245 / 288** | — |

**丢弃量（40 个本次处理目录，取自各 `MANIFEST.txt`）**：`.log` 245 个 / 206.4 MB；日志型 `.txt` 288 个 / 52.0 MB；构建产物 `*/target/*` 61 个 / 13.3 MB（`cargo build` 可重建）。

### A.8.1 关键结论与遗留

1. **承重证据 100% 入库**：42 个目录的 2,416 张 `.png` 与 3,373 个 `.xml` 全部落在 `docs/evidence/` 对应目录，逐目录数量与名称/大小与源目录严格一致（独立脚本复核，非归档脚本自报）。
2. **6 个「可删」目录（A.3）实际需要归档**：分类表以「截图是否已归档」为口径判「可删」，但它们的 `.xml` 语义树从未入库 —— `batch1b3` 85 个、`batch9b6c` 53 个、`batch2b2b` 178 个、`m2` 88 个、`reverify` 147 个（`batch9b6` 仅 2 个）。本次把这 553 个语义树一并归档后才删除原目录，避免了不可逆的证据丢失。
3. **`.gitignore` 新增例外**：`.gitignore` 的 `*.db` 规则会挡住 19 个 DB 升级快照（6.33 MB，唯一副本），已追加 `!docs/evidence/**/*.db` 等三条白名单，否则这些文件留在磁盘但不入库，删除 `tmp_debug` 后即彻底丢失。
4. **体积说明**：`docs/evidence/` 由 286 MB 增至 846 MB（+560 MB，含 42 个目录的 README/MANIFEST 0.81 MB）。其中两处显著占用：
   - `batch2b1b2a_saf_acceptance_20261102/` 81 MB —— 主要是 `fixtures/saf_huge_48mb.png`（45.8 MB）与 `fixtures/saf_33mb_padded.png`（33.0 MB）。按附录 A.6 判定为可再生成的压测夹具，但**为满足阶段 2「png 数量与源目录一致」的硬校验而随同归档**；若后续确认可再生成，可单独移出（不影响其它证据完整性）。
   - `batch2b1b2b_acceptance_20261103/` 59 MB —— 194 张水波纹逐帧截图 + 12MP 大图夹具。
   - 其余 40 个目录均 ≤ 32 MB。
5. **`tmp_debug` 体积**：1,058 MB → 236 MB，释放 **822 MB**（42 个 acceptance 目录全部删除；剩余为其它 `tmp_*` 调试物，不在本次范围）。
6. **无目录因校验不符而保留**：40 个本次处理目录全部通过阶段 2 校验并删除；另 2 个（`20261026`、`20261103_batch2b2c`）由并行提交 `205214c19b` 整目录归档后删除。

---

## 附录 B：WebDAV `getConfig` stub 缺失精确清单（任务 4，只列不修）

### B.1 噪声来源确认

`flutter_legado/lib/src/screens/webdav_settings_screen.dart:207-213` 的 `_loadAll()`：

```dart
try {
  backupContentIgnored = await BackupContentService(
    api: ref.read(bookApiProvider),
  ).load();   // → _api.getConfig('backupIgnoreTables')
} catch (e) {
  debugPrint('[WebDavSettings] 读取备份内容忽略配置失败：$e');
}
```

`BackupContentService.load()`（`lib/src/services/backup_content_service.dart:72-75`）第一句即 `await _api.getConfig(configKey)`。

当 `bookApiProvider` 被覆写为 **`FakeServersRustApi`（`extends MockRustApi extends Mock implements RustApi`）** 且未 stub `getConfig` 时，mocktail 的 `noSuchMethod` 返回 `null`，在 `Future<String?>` 返回位触发：

```
type 'Null' is not a subtype of type 'Future<String?>'
```

该异常被上面的 `catch` 吞掉并 `debugPrint` → 测试输出噪声，但**不导致用例失败**。

### B.2 9 个 pump `WebDavSettingsScreen` 的文件逐个判定

| # | 文件 | pump 位置 | API 类型 | 现有 stub | 是否产噪 | 需补行号 |
|---|---|---|---|---|---|---|
| 1 | `test/widget/webdav_restore_confirm_test.dart` | `:142` | `FakeServersRustApi` | 无 | **是** | 在 `:88` 之后 |
| 2 | `test/widget/webdav_local_restore_seen_test.dart` | `:112` | `FakeServersRustApi` | 无 | **是** | 在 `:71` 之后 |
| 3 | `test/widget/webdav_settings_screen_test.dart` | `:56` | `FakeServersRustApi` | 无 | **是** | 在 `:47` 之后 |
| 4 | `test/widget/webdav_backup_family_settings_test.dart` | `:42`、`:151` | `FakeServersRustApi` | 无 | **是** | 在 `:38` 之后（覆盖 `pumpScreen`）+ `:144` 之后（第 2 个内联 pump） |
| 5 | `test/widget/webdav_restore_password_test.dart` | `:136` | `FakeServersRustApi` | 无 | **是** | 在 `:95` 之后 |
| 6 | `test/widget/webdav_backup_restore_actions_test.dart` | `:185` | `FakeServersRustApi` | 无 | **是** | 在 `:120` 之后（变量名为 `api`，非 `mockApi`） |
| 7 | `test/widget/settings_test.dart` | `:1017`（路由表） | `FakeServersRustApi` | `setUp` 无全局 stub；该用例体内也无 | **是** | 用例体内 `:1013` 之前，或 `setUp` `:48` 之后加全局 stub |
| 8 | `test/widget/screens_overflow_regress_test.dart` | `:192`（屏清单） | **`MockBookApi`（真实实现）** | 不需要 | **否** | — |
| 9 | `test/widget/webdav_settings_test.dart` | `:45`、`:255` | `FakeServersRustApi` | `setUp:34` 已有 `when(() => mockApi.getConfig(any()))` | 否 | —（已合规，可作模板） |

### B.3 与调研报告的差异（需回销）

调研报告称「9 个 pump 中 8 个缺 stub」，实测为 **7 个**：

- 报告把 `screens_overflow_regress_test.dart` 计入了缺 stub 名单，但该文件用的是 **`MockBookApi`**（`lib/src/services/mock_book_api.dart`，非 mocktail Mock），其 `getConfig` 由 `mock_book_api_reader_data.part.dart:316` 真实实现 `Future<String?> getConfig(String key) async => _configs[key]`，**不会抛类型错误**，无需补 stub。
- 9 个文件中真正合规的只有 `webdav_settings_test.dart`（`setUp:34` 已有 stub）。

### B.4 建议补法（下批次执行，本批不改）

在每处 `mockApi = FakeServersRustApi();` 之后追加一行：

```dart
// C1：页面加载会读 caches `config:backupIgnoreTables`；未 stub 时 mocktail
// 返回 null 会在 `Future<String?>` 返回位抛类型错误，触发
// 「读取备份内容忽略配置失败」debugPrint 噪声（被兜底捕获，不影响断言）。
when(() => mockApi.getConfig(any())).thenAnswer((_) async => null);
```

注意：`webdav_backup_restore_actions_test.dart` 的变量名是 **`api`**，需写成 `when(() => api.getConfig(any()))`。

`settings_test.dart` 建议加在 `setUp`（`:48` 之后）而非单用例：mocktail 以「最后注册的匹配 stub」为准，各用例中更具体的 `when(() => mockApi.getConfig('backupIgnoreTables'))` 仍会覆盖它，不会破坏既有断言。

