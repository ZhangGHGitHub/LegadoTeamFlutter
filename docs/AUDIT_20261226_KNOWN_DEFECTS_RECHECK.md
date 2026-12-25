# 已知缺陷台账当前 HEAD 复核（2026-12-26）

> 复核对象：`docs/REMAINING_WORK_INVENTORY_20261120.md`（R01~R57）声称未关闭的 11 项 + 已关闭项抽查 + 两份计划/台账口径一致性。
> 基线：`HEAD bb5713dc34d420723b71f325a2f16a4c2407b036`、版本 `2.0.520+521`、`SCHEMA_VERSION = 120`。
> 性质：**只读审查**。未修改任何代码/配置，未提交/推送，未运行构建与测试。
> 方法：Python `-X utf8` 读取中文文档；源码逐项 grep/sed 交叉验证；`git cat-file` 校验提交散列存在性；不照抄台账自述。

---

## 一、结论摘要

| 指标 | 数值 |
|---|---|
| 台账声称未关闭项复核 | 11 项：**仍成立 9 项**、**描述失真/已进一步闭环待回销 1 项（R43）**、**描述基本成立但需补充口径 1 项（R42）** |
| 已关闭项抽查 | **11 项全部通过**（R04/R05/R06/R17/R26/R30/R32/R44/R51/R52/R53，另附 R57 复核 1 项） |
| ACTIVE_PLAN 正文 vs 尾部口径冲突 | **9 处**（明确硬冲突 7 处 + 疑似/轻微 2 处） |
| UI 全屏差异清单 §十「未做」表 | 10 行**全部需要回销或改判**（9 行已闭环/已实现，1 行改判 ⛔） |
| 当前真实未关闭项（去重后） | P0 **0**、P1 **0**、P2 **2**（R36/R37 硬件阻塞）、P3 **13**（含维护登记/外部阻塞/待裁决/文档卫生） |

**最关键发现**

1. **R43 描述已失真**：台账仍写「真实剩余仅 1-15 章节跳转 / 1-16 自动翻页 两屏参考深色」，但 `DARK_THEME_PARITY_LEDGER_20260920.md:127,129` 已记两屏 `✅已补采（2026-11-28）`；台账 B-1 行（`:200`）现况为「**0 屏 ❌** + 2 屏仍部分（1-6 参考侧仅诊断帧 / 2-10 仅 Web 服务单态）」。真实剩余是 **2 处部分态**，不是 1-15/1-16。
2. **ACTIVE_PLAN 正文滞后复发**：正文中部仍有多处「进行中 / 待办 / 未排期」表述与尾部修订日志的关闭记录冲突，共量化 **9 处**（见第三节）。
3. **已关闭项修复代码全部仍在**，未被后续改动破坏；台账中引用的关键提交散列（12 个抽检 + R42/R57 相关）在当前 HEAD 历史中全部存在。
4. **`UI_SCREEN_DIFF_INVENTORY_20260907.md` 并无「未关闭 12 项」字样**：「未关闭项 12→11」实际出现在 `REFACTORING_ACTIVE_PLAN.md:1328`（R 清单口径，R57 关闭后由 12 降为 11）。该文件的 §十「未做（登记在案，含原因）」表（`:134-147`）有 10 行，已逐行做代码级核实（见第四节）。

---

## 二、11 项「未关闭项」逐项复核表

| 编号 | 台账描述（摘要） | HEAD 复核结论 | 证据（文件:行号 / 提交） | 处置建议 |
|---|---|---|---|---|
| **R21** | HLS 16 分片章锁覆盖整个合并期，P3 登记 | **仍成立**（有意行为，已登记） | `rust/legado-ffi/src/api/audio_cache_api.rs:47-48`（模块文档「已知行为（P3-5）」）、`:842-856`（`audio_cache_cancel` 说明）、`:1719-1720`（函数级注释） | 保持 P3 维护登记，无需动作 |
| **R28** | `split_url_option` 与 parser 双实现，剩余 3 条有意差异 | **仍成立**（已注释登记） | `rust/legado-js/src/host_api/file_utils.rs:566-598`「与上游的有意差异清单」：1 逗号前空白、3 非字符串 `type`、4 含 `.` 的 `type`（第 2 条注明「不构成差异」）；另一实现 `rust/legado-parser/src/analyze_url.rs:977` | 保持 P3，无需动作 |
| **R31** | 旧「前 16 位」cache 键与旧命名文件成为孤儿 | **仍成立**（已登记为已知边界） | `rust/legado-js/src/host_api/cache_store.rs:27-43`「已知边界：旧『前 16 位』键孤儿（R31）」；`:80` 引用 R31 同类处置；守卫测试 `:917-923` | 保持 P3 维护登记；台账 `:27/80` 的 `:80` 位于 R29 段内（属交叉引用），核心登记在 `:27-43`，行号可微调 |
| **R35** | 测试抖动三例（`engine_cache::invalidate_forces_rebuild` 等） | **仍成立**（已有防护，P3 维护登记） | `rust/legado-js/src/engine_cache.rs:381-393`：`TEST_LOCK` + `lock_test()` 中毒恢复；注释明示高负载假红背景（`:458`、`:651`） | 保持 P3；本线未跑测试，无法复验残余抖动频率 |
| **R36** | A1-4 TTS 实际发声（MuMu 无 TTS 引擎） | **仍成立**（外部硬件阻塞） | `flutter_legado/lib/src/screens/audio_screen.dart:66-98`：系统 TTS 引擎选择/加载/无引擎提示（`:87-89`「设备未安装引擎时如实提示」）代码链完整；设备侧无 TTS 引擎属外部事实，本只读线不重测 | 保持 P2（阻塞），待带 TTS 设备 |
| **R37** | A1-5 生物识别原生链路（无指纹硬件） | **仍成立**（外部硬件阻塞） | `flutter_legado/android/app/src/main/kotlin/io/legado/flutter/PrivacyBiometricBridge.kt` 与 `flutter_legado/lib/src/services/privacy_biometric_service.dart` 均存在 | 保持 P2（阻塞），待指纹/iOS 设备 |
| **R38** | A* 实网验收 9 项 | **仍成立**（外部素材阻塞） | `docs/RESIDUAL_RISKS_2026-08-13.md:73-99` §A* 矩阵：A1/A2/A3/A4/A5/A10/V1/V2/V3 共 **9 项 ⛔待验收**（A9 已验证 2026-08-22） | 保持 P3 外部阻塞 |
| **R39** | P2-23 iOS 自动任务降级 + 真机走查 | **仍成立**（待 iOS 设备走查） | `docs/REFACTORING_ACTIVE_PLAN.md:496`（P2-23 条目仍为「待 Apple 设备或外部测试者」）；`:26` 备注 2026-10-06 起用户已开始 iOS 实机测试、`:791` 有启动记录，但无 P2-23 走查关闭记录 | 保持 P3；建议回销 `:496` 的「待 Apple 设备」口径（见第三节第 8 项） |
| **R40** | P2-26 iOS CI 签名（脚手架 `4d5366d818`） | **仍成立**（态 A 默认、态 B 未实证） | `.github/workflows/ios-build.yml:16-20`：4 secrets 映射与条件签名脚手架在位；`docs/IOS_CI_SIGNING_SETUP.md` 存在；提交 `4d5366d818` 存在（chore(tool): iOS CI 签名脚手架） | 保持 P3（需 Apple Developer Program） |
| **R42** | 低优候选 2：Characters/RelatedBooks + AI 摘要 | **描述基本成立，需补口径**：Characters/RelatedBooks 已交付核实；**AI 摘要改写全仓无实现**（`rs`/`dart`/`kt` 搜 `ai_summary`/`AiSummary`/`aiSummary`/`AI 摘要` 等 0 命中，仅无关的 `summarize` 文本） | 文件在位：`rust/legado-ffi/src/api/related_books_api.rs`、`rust/legado-ffi/src/api/book_character_api.rs`、`flutter_legado/lib/src/providers/book_info/{related_books_provider.dart,characters_provider.dart}`、`flutter_legado/lib/src/widgets/character_manage_dialog.dart`；`rust/legado-db/src/schema.rs:109` `SCHEMA_VERSION = 120`；证据目录 `docs/evidence/batch_characters_2a/`；提交 `5da02d3a21`、`edc224aa5f`、`ba16bbadcf`、`4928ef14ee` 均存在；台账所称「真机验收 8/8」在 ACTIVE_PLAN `:1315` 有记录（查无独立 `DEVICE_ACCEPTANCE_*CHARACTER*` 文档，证据以 `docs/evidence/batch_characters_2a/` 为准） | 保持 P3（AI 摘要待排期）；建议把台账 R42 的「已交付」限定为「Characters/RelatedBooks 已交付」 |
| **R43** | 深色主题台账 44 屏待补采；台账称剩余 1-15 / 1-16 两屏 | **描述失真（已进一步闭环待回销）**：1-15、1-16、2-4 均已 `✅已补采（2026-11-28）`；B-1 现况「**0 屏 ❌** + 2 屏部分 + 4 屏 ⛔」 | `docs/DARK_THEME_PARITY_LEDGER_20260920.md:127`（1-15 已补采，证据 `parity_shots/r43_b_class_20261124/1-15_chapter_jump_dark.png` 存在）、`:129`（1-16 已补采，文件存在）、`:139`（2-4 已补采，文件存在）、`:200`（B-1 现况与剩余待做）；真实剩余为 ① 1-6 搜索参考侧自然深色整屏（我方已有 `ours_2.0.519/06_search_dark.png`，参考侧仅诊断帧）② 2-10 RSS 二级页深色（现仅 Web 服务卡关闭态） | **更新台账 R43 描述**：剩余 2 屏 → 剩余 2 处部分态（1-6 参考侧 / 2-10 RSS 二级页）；级别仍 P3 |

---

## 三、已关闭项抽查结果（11 项 + R57 附查）

| 编号 | 台账关闭声明 | HEAD 代码/证据复核 | 结论 |
|---|---|---|---|
| **R04** | JS `setCookie` 写穿 App 罐；`JsCookieDbSink::upsert` 同步 `shared_cookie_store` | `rust/legado-ffi/src/http_state.rs:292-321`：`upsert` 先 `persist_cookie_row_merged`，再取 `client.cookie_store().write()` 调 `set_cookies_from_string`；`:209-215` 同口径；文件头注释 `:57` 明示「双向对称（R04）」 | **仍成立**，修复代码在 |
| **R05** | `SourceSummary` 固定字段不含 `variable`；加 `no-store` | `rust/legado-server/src/handlers/source.rs:103-128`：`SourceSummary` 字段固定，无 `variable`/`rule*`/`jsLib`；`:228` 说明 `Cache-Control: no-store`；守卫测试 `:1547-1583` 断言 `no-store`；提交 `3fe68d8152`、`601770539c` 存在 | **仍成立** |
| **R06** | `repo_url` 三层校验 + 连接期 `SsrfGuardResolver` | `rust/legado-server/src/handlers/source_update.rs:168-221`（校验+连接期复核）、`:247-263`（`RepoDnsResolver`/`SystemDnsResolver`）、`:356-366`（`SsrfGuardResolver` 实现 `Resolve`）、`:518` 重定向逐跳；提交 `1d79fadf9e` 存在 | **仍成立**（台账「HTTP(S) 代理时守卫不参与」残余登记仍在注释中） |
| **R17** | HLS 解析 `KEYFORMAT`，非 identity 走 `SkippedDrm`，identity 下 `SAMPLE-AES*` 仍显式 Err | `rust/legado-ffi/src/api/hls_playlist.rs:759-780`（`KeyDirective::SkippedDrm`/`DEFAULT_KEYFORMAT` 文档）、`:794-811`（解析 `KEYFORMAT`，非 identity `return Ok(SkippedDrm)`）、`:821-824`（`SAMPLE-AES` 系 `Err`）；Apple 风格双 KEY 不再整体被拒 | **仍成立**（行号较台账 `:811/:821-823` 有 ±1 漂移，语义一致） |
| **R26** | `get_cache_size` 纳入 `cache_store`，与 `clear_all` 同口径 | `rust/legado-ffi/src/api/cache_api.rs:16-37`：`total_size_bytes` 同时统计章节缓存 + `legado_js::host_api::cache_store::total_size_bytes()`；`rust/legado-js/src/host_api/cache_store.rs:589`、`:863` 守卫测试 `test_total_size_bytes_matches_clear_all_scope`；提交 `5b2884d377` 存在 | **仍成立** |
| **R30** | `downloadFile` 选项 `method`/`headers`/`body` 真实生效 | `rust/legado-js/src/host_api/file_utils.rs:446-470`：选项结构注释与解析（`method` 仅 POST、`headers` 覆盖同名头、`body` 字符串/JSON）；模块头 `:17-18` 标注 R30 | **仍成立** |
| **R32** | TXT 解码缓存上限 64→128 MiB，新增 `reserve` | `rust/legado-book/src/txt_cache.rs:97` `PROD_MAX_BYTES = 128 * 1024 * 1024`；`:40`、`:78-96` 实测依据注释；`:209` `fn reserve`；提交 `db4853e2fc` 存在 | **仍成立** |
| **R44** | 六项 UX 子项全闭环 | ① `rust/legado-server/src/legacy/source_write_api.rs:1095-1106` 显式成功信封注释；② `:1225-1240` 空 pattern 只返回错误；③ `rust/legado-ffi/src/api/rss.rs:625-650` 首末条各取自身 `sort` + 批23b 说明；④ `flutter_legado/lib/src/widgets/crash_log_dialog.dart:88-99` `Expanded` 约束；⑤ `flutter_legado/lib/src/widgets/ios_widgets.dart:590` `IosListTile.onTap` 整行可点；⑥ `scripts/emulator_smoke_test.ps1:61-64` + `:267` 崩溃存根弹窗自动关闭 | **仍成立**（6/6 子项在） |
| **R51** | 自动任务运行结果落库（方案 B） | `flutter_legado/lib/src/services/auto_task_run_state.dart:27` `persistAutoTaskRunState`；`flutter_legado/lib/src/providers/auto_task/auto_task_notifier.dart:220,255,287`（runNow 双路径回写）；`flutter_legado/lib/src/services/auto_task_scheduler.dart:314,336`（调度写回 + `onRunStatePersisted` 回调）；提交 `8ecf5bcfbe` 存在 | **仍成立** |
| **R52** | 自动任务协议 camelCase→PascalCase 映射 | `flutter_legado/lib/src/utils/auto_task_protocol.dart:50` `taskActionName`、`:89` `buildAutoTaskProtocol`、`:104`；调用点 `auto_task_scheduler.dart:297`；提交 `e7f25b3ef0` 存在 | **仍成立** |
| **R53** | 四类内置执行器真实执行（R53-A） | `rust/legado-core/src/auto_task.rs:114` `TaskActionExecutor` trait、`:150/158` `execute_with_executor`/`execute_with_id_and_executor`；`rust/legado-ffi/src/api/auto_task_api.rs:119,135,137` `FfiTaskExecutor`；提交 `e03b3799c5` 存在 | **仍成立** |
| **R57**（附查） | 纯黑深色模式在默认配色下生效（方案 A） | 提交 `46ca449e95` 存在；当前 HEAD 即 R57 回验收尾提交 `bb5713dc34`；`docs/DEVICE_ACCEPTANCE_20261225_2.0.520.md` 与 `flutter_legado/test/unit/theme_amoled_test.dart` 在库（台账自述 7/7 PASS） | **仍成立**（关闭证据链完整） |

> 注：本线按纪律**未跑 `flutter analyze`/`flutter test`/`cargo test`**，上表为源码级与提交级复核；行为回归以 CI 为本项目约定口径。

---

## 四、ACTIVE_PLAN 正文 vs 尾部口径冲突清单（量化：9 处）

> 判定口径：正文中部（`:1-660`）仍声称「进行中 / 待办 / 未排期 / 在案待裁决」，但尾部修订日志（`:664-1328`）已记录关闭或已交付，且正文未就地回销。
> 排除项：`:1-70` 明确标注日期的历史进度段（如 `:46` 2026-08-19 的「P0-1 尚未关闭」，:`74` 已于 2026-08-20 关闭）属历史记录，不计；`:160` P2-3 待用户素材、`:188` P2-9 ⑥~⑬、`:325` ③ emoji、`:631` P3-8 无尾部关闭记录，均标「仍开放」属实，不计。

| # | 正文位置与口径 | 尾部/实际状态 | 冲突性质 |
|---|---|---|---|
| 1 | `:579`「追加批 GLOBALCOMP 组件级统一（**进行中**，2026-09-30）」 | `:721`/`:723`/`:725`/`:727` 记录 B3/B4/B5 全关闭、`:727`「**GLOBALCOMP 无开放项**」 | **硬冲突** |
| 2 | `:587`「**B4/B5 待办**：B4 AppScaffold…；B5 设置行族…」 | `:583` 已回销「B2~B5 已全部关闭 2026-10-01~10-02」；`:721`/`:723` 记录 B4 全量关闭 | **硬冲突** |
| 3 | `:423`「第二批『引擎兼容与小工具批』（2026-09-25 开工，**进行中**——暂停后恢复）」 | `:427`「第二批完成（2026-09-26…）」、`:428` 门禁 2765 passed/0；`:426` 的「欠账与恢复点」已由 `:427-433` 承接 | **硬冲突** |
| 4 | `:561`「**待办**：2.0.325 装机冒烟 + V3 设备点验」 | `:555`「P4-3 第三批…**已收口**…版本收尾至 2.0.328+329」；`:566` 2.0.326 装机冒烟 7/7 PASS；`:568` 2.0.327 复验全达成 | **硬冲突** |
| 5 | `:632`「低优候选 1：渲染矩阵补页…仍仅 4 屏…**随下一轮 UI 测试批顺带**」 | `:1307`（2026-11-21）「R34/**R41** 收口」；`REMAINING_WORK_INVENTORY` R41 行（`:76`）记录已补至 8 屏、39 项全过（2026-11-24） | **硬冲突** |
| 6 | `:633`「低优候选 2：Characters/RelatedBooks 后端数据链 + AI 摘要链…**契约未冻结…Rust 轨未排期；排期待用户指示**」 | `:1307` RelatedBooks 全链接通；`:1311` Characters 2A 六笔提交 + `:1315` 真机 8/8 PASS；`:1328` 仍保留「R42 AI 摘要改写待排期」 | **硬冲突（部分）**：Characters/RelatedBooks 未回销，AI 摘要仍开放 |
| 7 | `:640`「在案待裁决…**Material You 动态取色默认槽位**（见 D9 段登记）」 | `:1326` R55④：`a9c3897c36` 动态取色卡（Material You，接通既有 `dynamic_color`+`wallpaperColorFollow`），并已实机验收 | **疑似（需主代理确认口径范围）** |
| 8 | `:496` P2-23「**待 Apple 设备或外部测试者**」、`:627` P2-26「**暂缓／待测试能力**」 | `:26` 自注「2026-10-06 起用户本人已开始 iOS 实机测试，本段口径已被 2026-10-06/07 修订记录覆盖」；`:791` 记录 iOS 实机测试启动 | **硬冲突（口径滞后，正文未回销）**；注：P2-23 走查/P2-26 态 B 仍实际未完成 |
| 9 | `:414`「书源引擎能力对账 + 离线干跑清扫（2026-09-25 清扫完成，**修复待排期**）」 | `:418`/`:422` 第一批已落地；`:427-433` 第二批完成（门禁/干跑 `ok=862`） | **轻微滞后**（标题口径未随子项更新） |

**汇总**：明确硬冲突 **7 处**（#1~#6、#8），疑似/轻微 **2 处**（#7、#9），合计 **9 处**。

**另发现的文档口径问题（非正文-尾部冲突，但需更新）**

- `REMAINING_WORK_INVENTORY_20261120.md:78`（R43 行）与 `DARK_THEME_PARITY_LEDGER_20260920.md:127/129/200` 不一致（见第二节 R43）。
- `UI_SCREEN_DIFF_INVENTORY_20260907.md` 无「未关闭 12 项」字样；`ACTIVE_PLAN:1328` 的「未关闭项 12→11」是 R 清单口径。
- `REMAINING_WORK_INVENTORY` R42 行称「真机验收 8/8 PASS…证据见 `docs/materials_*`」，HEAD 检索到的是 `docs/evidence/batch_characters_2a/`，未找到同名 `DEVICE_ACCEPTANCE_*CHARACTER*` 报告。

---

## 五、`UI_SCREEN_DIFF_INVENTORY_20260907.md` 复核

> 先纠正任务输入：该文件共 192 行，**没有**「未关闭 12 项」清单，也没有 R57（R57 属 R 台账，不在该文件）。最接近的是 §十「未做（登记在案，含原因）」表（`:134-147`，10 行）。以下逐行做代码级核实（未实机验证）。

| # | §十「未做」行（行号） | HEAD 代码级核实 | 状态是否需更新 |
|---|---|---|---|
| 1 | 搜索顶栏筛选/定位/设置三钮（`:138`） | 同文件 `:19` 已记「0911 已闭环（2.0.240）」；`flutter_legado/lib/src/screens/search_screen.dart` 含 `filter`/`定位` 相关实现 | **需更新**：已闭环（旧表行未回销） |
| 2 | 书籍详情（封面左置/宫格构成/强调排版）（`:139`） | `flutter_legado/lib/src/screens/book_info_screen*.dart` 在位，含 `书源`/`分组`/`移出书架`；`SCREEN_1TO1_PARITY_LEDGER` 详情页精修批（2.0.276）已有记录 | **需更新**：已随详情页批处理（以台账为准） |
| 3 | 换源弹层形态（`:140`） | 同文件 `:28` 已记「0911 已闭环（2.0.239）」，`change_source_screen.dart` 在位 | **需更新**：已闭环 |
| 4 | 书源管理（复选框批量/状态点/类型注记）（`:141`） | `flutter_legado/lib/src/screens/source_screen*.dart` 含 `Checkbox`/`批量`/`全选`/`反选`/`状态`/`类型` 实现 | **需更新**：已实现 |
| 5 | 替换编辑器整页化（`:142`） | 同文件 `:45` 已记「0911 已按双基准落地整页编辑器，2.0.237」 | **需更新**：已闭环 |
| 6 | 字典规则管理列表（`:143`） | `flutter_legado/lib/src/screens/dict_rule_screen.dart` 含 `add`/`delete`/`edit`/`switch` 能力 | **需更新**：已实现 |
| 7 | 发现页行卡片底/顶栏 ⋮；发现源二级页 3 列 chips（`:144`） | 同文件 `:11`（2.0.238 卡片底+⋮）、`:35`（2.0.238/2.0.244 3 列 chips）已记闭环 | **需更新**：已闭环 |
| 8 | 设置·外观预览模型；备份「测试配置」行；字体 Tt 行内面板；全文搜索「仅本书」开关；阅读记录按天/成就卡（`:145`） | 外观预览：`theme_config_screen.dart` 含 `_ThemePreviewCard`（R50 恢复，提交 `06b86c6b1f`）；备份测试：`webdav_settings_screen.dart` 含「测试」；全文搜索范围：`search_content_screen.dart` 含「仅本书」/`scope` 三档；阅读记录：`read_record_screen.dart` 含「成就」；字体 Tt：`SCREEN_1TO1_PARITY_LEDGER:131` 已记 3-7 参考版无独立字体页，我方独立页为授权偏离 | **需更新**：多数已闭环/已改判，不再列为「未做」 |
| 9 | 书源编辑器帮助体系（`:146`） | `flutter_legado/lib/src/screens/source_edit_screen.dart` 含 `帮助`/`help`/`Help` | **需更新**：已具备帮助入口（建议以参考版形态另行核对） |
| 10 | 高亮标注列表页取证（bug 已修）（`:147`） | 同文件 `:93` 记「随重复入口修复批已取证」；`SCREEN_1TO1_PARITY_LEDGER:135` 已记 3-11「参考版无此入口（⛔ 不适用）」 | **需更新**：改判 ⛔，非补采欠账 |

**结论**：§十 表 10 行全部落后（9 行已闭环/已实现、1 行已改判 ⛔），需要一次性回销；同文件 `:90-99` 的剩余项与 `SCREEN_1TO1_PARITY_LEDGER_20260914.md` 的 🛠待裁决项（`1-12` 正文长按菜单、`1-15` 章节跳转、`1-16` 自动翻页形态差异待裁决）及 `3-8` 我方朗读设置页截图待归档，仍属未关闭口径，应并入总表（见第六节）。

---

## 六、当前 HEAD 真实未关闭项总表（去重、重新分级）

> 去重说明：R21/R28/R31/R35/R36~R40/R42 来自 R 台账复核；R43 已按深色台账实际状态改写；新增项来自 ACTIVE_PLAN 正文开放项与 UI 视觉台账。无 P0/P1。

### P0（0 项）

无。

### P1（0 项）

无。

### P2（2 项）

| 项 | 现状 | 阻塞/归属 | 证据 |
|---|---|---|---|
| R36 A1-4 TTS 实际发声 | 代码链完整，无设备 TTS 引擎 | 无 TTS 硬件（外部） | `audio_screen.dart:66-98`；`REMAINING_WORK_INVENTORY:71` |
| R37 A1-5 生物识别原生链路 | Kotlin/Dart 桥齐备，仅降级验收 | 无指纹/iOS 硬件（外部） | `PrivacyBiometricBridge.kt` + `privacy_biometric_service.dart`；台账 `:72` |

### P3（13 项）

| # | 项 | 类型 | 状态/证据 |
|---|---|---|---|
| 1 | R21 HLS 合并期章锁 | 维护登记（有意行为） | `audio_cache_api.rs:47-48,842-856,1719-1720` |
| 2 | R28 `split_url_option` 3 条有意差异 | 维护登记 | `file_utils.rs:566-598`；`analyze_url.rs:977` |
| 3 | R31 旧「前 16 位」cache 键孤儿 | 维护登记 | `cache_store.rs:27-43,917` |
| 4 | R35 测试抖动三例 | 维护登记（防护在位） | `engine_cache.rs:381-393` |
| 5 | R38 A* 实网验收 9 项 | 外部素材阻塞 | `RESIDUAL_RISKS_2026-08-13.md:73-99` |
| 6 | R39 P2-23 iOS 自动任务降级 + 真机走查 | 外部设备阻塞 | `ACTIVE_PLAN:496`（`待 Apple 设备` 口径需回销） |
| 7 | R40 P2-26 iOS CI 签名 | 外部账号阻塞 | `ios-build.yml:16-20`；`IOS_CI_SIGNING_SETUP.md` |
| 8 | R42 AI 摘要改写（Characters/RelatedBooks 已交付） | 待排期（授权在案） | 全仓无 AI 摘要实现；`ACTIVE_PLAN:1328` 下一步 |
| 9 | R43 深色台账剩余 2 处部分态：1-6 参考侧自然深色整屏 / 2-10 RSS 二级页深色 | 外部设备（参考版） | `DARK_THEME_PARITY_LEDGER:127,129,139,200` |
| 10 | 1-12 正文长按菜单 / 1-15 章节跳转 / 1-16 自动翻页：形态差异**待裁决** | 待用户裁决 | `SCREEN_1TO1_PARITY_LEDGER_20260914.md:100,103,104` |
| 11 | 1-12 我方 2.0.520 基线重采（R49 字符级选区后旧 2.0.514 段级截图作废） | 取证/文档 | `ACTIVE_PLAN:1328` 末行「下一步」 |
| 12 | UI 视觉台账尾部取证：3-8 我方朗读设置页截图待单独归档；`SCREEN_1TO1_PARITY_LEDGER` 中 3-8 行标注「需补」 | 取证尾巴 | `SCREEN_1TO1_PARITY_LEDGER_20260914.md:132` |
| 13 | P3-8 iOS 三端收敛（Windows 基线 + macos/linux FFI 冒烟 + CI 三产物矩阵） | 低优待核验 | `ACTIVE_PLAN:631` |

**P3 附列（搁置/在案待裁决与文档卫生，建议单列不计入功能待办）**

- 引擎兼容 Top-10 剩余项：UI 桥 `java.open`/`java.openWeb`/`java.showPhoto`「确认暂缓」、`cookie.setWebCookie`（已定非缺口）；`ACTIVE_PLAN:433`、`:437`。
- 在案不新增动作：Material You 动态取色默认槽位（已被 R55④ 覆盖，待主代理确认是否回销，见第四节 #7）；首页模块管理解禁（用户暂不实施）；animateItem 三件套（留档不催办）；`ACTIVE_PLAN:640`。
- P2-3 Mock 书架真实样本待用户素材：`ACTIVE_PLAN:160`；`RESIDUAL_RISKS_2026-08-13.md`「其他待素材项」。
- 文档卫生：ACTIVE_PLAN 正文 vs 尾部 **9 处口径冲突**（第四节）；`UI_SCREEN_DIFF_INVENTORY_20260907.md` §十 10 行回销（第五节）；`REMAINING_WORK_INVENTORY` R43/R42 描述更新；`SCREEN_1TO1_PARITY_LEDGER` 若干「证据已齐（待比对）」行。

---

## 七、复核命令与可追溯性

```bash
# 基线
git log -1 --format="%H %s"            # bb5713dc34d420723b71f325a2f16a4c2407b036
grep -n "^version" flutter_legado/pubspec.yaml   # 2.0.520+521

# 中文文档必须 Python + UTF-8（Git Bash grep 对中文不可靠）
python -X utf8 -c "import io; print(len(io.open('docs/REFACTORING_ACTIVE_PLAN.md',encoding='utf-8').read().splitlines()))"

# 提交散列存在性（全部为 commit）
for c in 3fe68d8152 601770539c 1d79fadf9e 8ecf5bcfbe e7f25b3ef0 e03b3799c5 \
         46ca449e95 bb5713dc34 736119ed46 549ef4ac1d db4853e2fc 5b2884d377 \
         5da02d3a21 edc224aa5f ba16bbadcf 4928ef14ee; do git cat-file -t $c; done
```

**复核限制（如实声明）**

- 只读审查：未改代码、未提交、未跑构建/测试/设备验证；设备依赖项（R36/R37、R38 素材、R39/R40 iOS）只核对工程侧与文档状态，未验证外部环境是否变化。
- 全屏差异清单只做代码级核对，未逐屏截图比对；§十 表中「已实现/已存在」不等于视觉 1:1 已验收。
- R35 抖动为测试运行时现象，本轮未复跑，仅确认防护代码在位。

---

## 八、后续重构修改建议与原因

> 说明：按优先级（P2 → P3 外部阻塞 → P3 维护登记 → P3 待裁决/取证 → 文档口径冲突）排序；每项给「① 建议处置、② 原因、③ 是否需用户裁决或外部素材」。

### A. P2 阻塞项

| 项 | ① 建议处置 | ② 原因（用户可见影响 / 工程风险） | ③ 需用户裁决或外部素材 |
|---|---|---|---|
| R36 A1-4 TTS 实际发声 | 维持登记，不派工程批；待具备系统 TTS 引擎的设备（真机或带 TTS 的 AVD）后按原验收清单补一次实机走查并回销 | 代码链完整（引擎选择/音调落库/内联列表），但「实际发声」是用户最终可感知能力；MuMu 无 TTS 引擎导致验收仅覆盖降级链，若真实设备有差异（引擎选择失败、音色不生效）当前无法发现 | **需外部素材**（带 TTS 的设备），无需用户裁决 |
| R37 A1-5 生物识别原生链路 | 维持登记；待有指纹/iOS 硬件的设备后补一次真实成功/失败/取消三路径验收并回销 | 现有仅「无硬件降级 5/5 PASS」，真实指纹弹窗与令牌信封解包链路未走过；属安全相关入口，若真机桥接异常会影响私密分组解锁 | **需外部素材**（指纹/iOS 设备），无需用户裁决 |

### B. P3 外部阻塞与待排期项

| 项 | ① 建议处置 | ② 原因 | ③ 需用户裁决或外部素材 |
|---|---|---|---|
| R38 A* 实网验收 9 项 | 维持登记；按 `RESIDUAL_RISKS_2026-08-13.md:73-99` 逐项准备素材（WebDAV 账号/音频源/真机/漫画视频样例/ruleReview 源/皮肤 zip/含验证码与 loginUi 倒计时与外链书源），素材到位后按项验收回销 | 均为「工程已实现、未经真实环境端到端」的用户可见能力；未验收项可能藏着真实源才触发的兼容缺陷（例如登录倒计时源、验证码流程） | **需外部素材**（真实账号/书源/设备），无需用户裁决 |
| R39 P2-23 iOS 自动任务降级 + 真机走查 | 维持待外部设备；同时把 `ACTIVE_PLAN:496` 的「待 Apple 设备或外部测试者」口径改为与 `:26`/`:791` 一致的「用户已于 2026-10-06 开始 iOS 实机测试，走查待执行」 | 口径冲突会让后续派单误判 iOS 完全不可测；workmanager 降级在 iOS 的行为（前台定时执行）未经真机走查，属定时任务在 iOS 的用户可见缺口 | **需外部条件**（iOS 真机走查），无需用户裁决；文档口径属可立即回销项 |
| R40 P2-26 iOS CI 签名 | 维持暂缓（态 A 默认 CI 绿）；待用户申请 Apple Developer Program 后配置 4 Secrets 做态 B 首跑实证并回销 | 态 B 未实证意味着 iOS 签名分发链路未经真实验证；但当前不阻塞 Android 主流程与开发验证，风险可控 | **需用户决策/外部素材**（是否申请 Apple Developer Program，$99/年 + 证书 + 描述文件 + 4 Secrets） |
| R42 AI 摘要改写 | 维持 P3 待排期；建议先由用户确认是否排入下一开发批次（授权在案，但需求优先级未定）；排期时须契约先行（AI 摘要数据链接口未冻结） | 属已授权的功能缺口（菜单已有「AI 改写占位」按钮），用户可见能力缺失；未实现前相关菜单项为占位态。Characters/RelatedBooks 已交付无需再动 | **需用户裁决**（是否本期排期、优先级）；无需外部素材 |
| R43 深色台账剩余 2 处部分态（1-6 参考侧自然深色整屏、2-10 RSS 二级页深色） | 先更新 `REMAINING_WORK_INVENTORY:78` 描述（删掉已补采的 1-15/1-16，改记 1-6/2-10 两处部分态）；采到参考版深色整屏后回销 | 1-6 现仅我方有自然深色整屏、参考侧仅「透明主题+灰背景」诊断帧，无法作整屏基线；2-10 RSS 二级页深色在参考侧仍不可达（无源）。属视觉比对取证缺口，非功能缺陷 | **需外部素材**（参考版设备补采），无需用户裁决 |

### C. P3 维护登记项（建议维持登记，不安排修复）

| 项 | ① 建议处置 | ② 原因 | ③ 需用户裁决或外部素材 |
|---|---|---|---|
| R21 HLS 合并期章锁 | 维持 P3 登记与现状（不拆锁粒度） | 拆锁需先解决并发互删 tmp 的竞态，收益低于风险；用户中断已由 `audio_cache_cancel` 兜底，不造成用户可感知卡死 | 无需（如未来重开需裁决并设计锁粒度） |
| R28 `split_url_option` 3 条有意差异 | 维持 P3 登记，注释已在位 | 3 条差异（逗号前空白/非字符串 type/含 `.` 的 type）中，「含 `.` 回退」是安全收敛，放行会引入 `..` 与多级落盘路径风险；行为差异仅影响极端书源命名 | 无需 |
| R31 旧「前 16 位」cache 键孤儿 | 维持 P3 登记，不做破坏性迁移 | 孤儿只占一次性磁盘空间、不影响正确性（永不命中≠读错值）；启动扫描删「非当前格式键」可能误删用户自定义合法键；`clear_all` 可回收 KV 层 | 无需 |
| R35 测试抖动三例 | 维持 P3 登记，保留 `TEST_LOCK`/`lock_test()` 防护；新增涉及进程级缓存测试须持锁 | 属高并发负载下的环境基线波动，已有串行锁与中毒恢复；不修复会造成偶发假红，修复已完成防护 | 无需 |
| P3-8 iOS 三端收敛 | 维持低优待核验登记，不排期 | 属三端工程收尾（macOS/Linux FFI 冒烟与 CI 三产物），当前用户验收平台为 Android MuMu，收益低 | 无需；如排期需明确三端支撑范围（用户裁决） |

### D. P3 待用户裁决 / 取证尾巴项

| 项 | ① 建议处置 | ② 原因 | ③ 需用户裁决或外部素材 |
|---|---|---|---|
| 1-12 正文长按菜单、1-15 章节跳转、1-16 自动翻页：形态差异 | 由用户看截图/实机裁决是否对齐；裁决前保持现状、不派码 | `SCREEN_1TO1_PARITY_LEDGER:100/103/104` 记「形态不同（待裁决）」；1-12 涉及阅读器正文渲染层（R49 字符级选区已交付，形态对比仍待确认），1-15/1-16 属交互形态差异，未经裁决不得擅自改 UI | **需用户裁决**（是否按参考版形态改造）；无需外部素材 |
| 1-12 我方 2.0.520 基线重采 | 建议排入下一轮视觉取证批：重采 1-12 我方 2.0.520 基线替代作废的 2.0.514 段级截图，并回销 `ACTIVE_PLAN:1328` 末行「下一步」 | R49 字符级选区上线后旧截图已不代表当前 UI，若继续用于比对会产生假差异 | **需外部素材/设备**（我方设备重采），无需用户裁决 |
| 3-8 朗读我方设置页截图待归档 | 建议在下一次取证批顺带归档 `read_aloud_settings_screen` 截图并回销台账 3-8 行 | 台账 3-8 行注明我方朗读设置页截图未单独归档；属取证尾巴，不影响功能 | 无需用户裁决/外部素材（需设备重采） |
| 在案待裁决：首页模块管理解禁 / animateItem 三件套 | 维持「在案不新增动作」；如用户提出需求再按契约先行立项 | 首页模块管理为 2026-09-11 用户「暂不实施」裁决；animateItem 为留档不催办。擅自实施会触碰重构红线 | **需用户裁决**（是否解禁/催办） |
| 引擎兼容 Top-10 剩余（UI 桥 `java.open`/`openWeb`/`showPhoto` 等） | 维持「确认暂缓」登记；等用户指示再排期 | 剩余项命中极低（各 1~3 源）；`cookie.setWebCookie` 已证实为注释行假阳性；`java.open` 等需新 UI 桥面 | **需用户裁决**（是否排期）；无需外部素材 |
| P2-3 Mock 书架真实样本 | 维持待用户素材登记；素材到位后替换 `mock_book_api.dart` 占位书架 | 书架占位数据影响开发/演示真实度，不影响生产路径；书源/RSS/TTS 已用真实默认资产 | **需外部素材**（脱敏 Android 书架导出 JSON） |

### E. 文档口径冲突与卫生项（建议本轮统一回销，零风险）

| 项 | ① 建议处置 | ② 原因 | ③ 需用户裁决或外部素材 |
|---|---|---|---|
| ACTIVE_PLAN 正文 9 处口径冲突（第四节 #1~#9） | 逐处就地标注「已关闭（附尾部修订行/提交号）」或在原文保留历史并加「回销」提示，格式沿用 `:583`「原『待办』（已全部关闭…原文保留作历史）」样式 | 复发问题：正文滞后导致后续派单误判「还在做」而重复投入；本轮已量化 9 处（7 硬冲突 + 2 疑似/轻微），其中 R41 与 Characters/RelatedBooks 是近年新增的未回销项 | 无需用户裁决（`#7` 动态取色口径建议先与主代理确认事项范围后回销） |
| `REMAINING_WORK_INVENTORY` R43 行描述（`:78`） | 改为「剩余 2 处部分态：1-6 参考侧自然深色整屏 / 2-10 RSS 二级页深色；1-15/1-16/2-4 已于 2026-11-28 补采」 | 现描述称剩余 1-15/1-16，但两屏已补采，会误导下一轮补采派单 | 无需 |
| `REMAINING_WORK_INVENTORY` R42 行证据指向 | 把「证据见 `docs/materials_*`」更正为 `docs/evidence/batch_characters_2a/`（并同步 `ACTIVE_PLAN:1315` 的验收记录引用） | 证据路径不可直接定位；审计发现按名称检索不到对应 `DEVICE_ACCEPTANCE_*CHARACTER*` 报告 | 无需 |
| `UI_SCREEN_DIFF_INVENTORY_20260907.md` §十「未做」表 10 行 | 逐行回销为「已闭环（附版本/提交）」或「已改判 ⛔」；或加一段总注「§十 为 2026-09-08 历史快照，当前状态见 SCREEN_1TO1_PARITY_LEDGER_20260914.md」 | 表内 10 行在 HEAD 已全部闭环/已实现/已改判（第五节），继续作为「未做」清单会误导任务来源；该文件已挂接 `:191` 指针但 §十 未同步 | 无需 |
| `SCREEN_1TO1_PARITY_LEDGER_20260914.md`「证据已齐（待比对）」行与 3-8 行 | 统一整理为「待比对/待补采」两项小清单并指定归属（视觉比对批次/取证批），不与功能缺陷混列 | 避免「证据齐但未比对」被误当未关闭功能项；3-8 行已明注我方截图待补 | 无需 |
| `ACTIVE_PLAN:26` 与 `:496`/`:627` 的 iOS 口径 | `:496`/`:627` 补注「2026-10-06 起用户已开始 iOS 实机测试；本项走查/签名实证仍待执行」 | 正文口径互相矛盾（`:26` 自注已被覆盖，`:496`/`:627` 未同步），已计入第四节 #8 | 无需 |
| `ACTIVE_PLAN:1328` 末行「下一步」中 1-12 重采 | 保留并作为 P3 取证待办跟踪；完成后在尾部日志追加回销 | 属真实待办，当前写法（下一步）与实际状态一致，但不应长期停留而丢失 | 无需 |

### F. 给主代理的优先执行建议（3 条）

1. **先做零风险文档回销**：ACTIVE_PLAN 9 处冲突（8 处可直接就地回销）+ `REMAINING_WORK_INVENTORY` R43/R42 描述 + `UI_SCREEN_DIFF_INVENTORY` §十 10 行（两条文档卫生批，无需设备，可立即派）。
2. **把「待用户裁决」清单收拢问一次**：1-12/1-15/1-16 形态是否对齐参考版；R42 AI 摘要是否排期；引擎 Top-10 剩余/首页模块管理/animateItem 是否解禁——避免长期挂在正文中与「待办」混淆。
3. **外部素材类项按素材收敛**：R36/R37 等真机、R38 实网素材、R43 参考版补采、1-12 我方 2.0.520 重采——素材到位即验收回销，不占工程排期。

---

线4 缺陷台账复核子代理 ｜ 2026-12-26
