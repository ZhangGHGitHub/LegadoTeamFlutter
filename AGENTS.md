# AGENTS.md — Legado 项目 Agent 工作入口

本文件为编码 agent 提供进入 Legado 代码库的统一入口：模块地图、验证命令与规范路由。
项目概览详见 [README.md](README.md)。

## 项目概览

Legado：Rust + Flutter 跨平台阅读器，与 Android 原版（gedoor/legado）保持双轨对齐的阅读应用。

## 模块地图

| 路径 | 内容 |
|---|---|
| `app/` | Kotlin Android 主模块（约 1000 个 .kt 源文件），含 `app/src/main/java/io/legado/app/` |
| `modules/book/`、`modules/rhino/`、`modules/web/` | Android 子模块（书源、Rhino JS 引擎、Web 辅助） |
| `flutter_legado/` | Flutter UI（Windows 构建主模块），`lib/` 为 Dart 源码 |
| `rust/` | Rust 工作区（legado-book / legado-core / legado-db / legado-fetcher / legado-ffi / legado-js / legado-net / legado-parser / legado-server，共 9 个 crate；以 `rust/Cargo.toml` 的 `members` 为准） |
| `docs/` | 项目文档（计划、报告、规范、API 契约） |

## 验证命令

- **Android 单元测试**：`./gradlew :app:testAppReleaseUnitTest`（仓库内无 Android 独立 CI，Android 侧以本地/设备执行结果为证据）
- **Flutter**：在 `flutter_legado/` 下 `flutter analyze && flutter test`（CI：`.github/workflows/flutter-ci.yml`）
- **Rust**：在 `rust/` 下 `cargo test`（CI：`.github/workflows/rust-ci.yml`）
- **CI 总览**：`.github/workflows/` 现有 8 个 workflow：`rust-ci.yml`、`flutter-ci.yml`、`flutter-release.yml`、`integration-smoke.yml`、`ios-build.yml`、`pr-review.yml`、`stale.yml`、`triage-labels.yml`（以目录实际文件为准，增删须同步本行）

## 规范与文档路由（改动前必读）

1. [docs/DEVELOPMENT_CONVENTIONS.md](docs/DEVELOPMENT_CONVENTIONS.md) — 项目开发规范：优先级分类（P0/P1/P2）、验证优先工作流、基准口径、Git 安全实践、Windows 编码处理、文档存放规范（自 `.qoder/rules/legado-dev-conventions.md` 迁移，2026-09-27）
2. [docs/REFACTORING_WORKFLOW.md](docs/REFACTORING_WORKFLOW.md) — 重构任务统一实施、Agent 派发、验证、证据与关闭流程
3. [docs/REFACTORING_ACTIVE_PLAN.md](docs/REFACTORING_ACTIVE_PLAN.md) — 当前唯一开放任务与进度状态入口
4. [docs/API_CONTRACT.md](docs/API_CONTRACT.md) — FFI API 契约（跨轨变更必须先更新并冻结契约）
5. [docs/TWO_TRACK_DEV_SPEC.md](docs/TWO_TRACK_DEV_SPEC.md) — Rust/Flutter 双轨边界、Mock 与 FRB/native 构建专项说明
6. [docs/SCREEN_1TO1_PARITY_SPEC_20260914.md](docs/SCREEN_1TO1_PARITY_SPEC_20260914.md) — 参考版视觉比对规范；状态回写 Active 计划
7. [docs/READING_FLOW_DEFECT_HUNT_PLAN_20260924.md](docs/READING_FLOW_DEFECT_HUNT_PLAN_20260924.md) — 阅读主流程缺陷发现/取证专项流程
8. [docs/design_system.md](docs/design_system.md) — 设计系统
9. [docs/SCREEN_1TO1_PARITY_LEDGER_20260914.md](docs/SCREEN_1TO1_PARITY_LEDGER_20260914.md) — 一比一视觉比对台账（完成状态回写 Active 计划）

> 历史计划与已结束批次材料（含 UI_FIX_PLAN.md 等 UI 批次材料）一律在 `docs/过期文档/`，仅作追溯，不作为当前需求或验收标准。

## 关键约束

- **原版/参考版对齐**：参考版是当前用户可见行为和视觉目标；按参考版核对布局、交互、结果、配色、字体和明暗主题。Android 原版用于语义交叉核对。若参考版与 Android 原版或用户已确认规则出现实质用户可见差异，暂停该项并向用户提供证据和选项，未经裁决不得自行选择。Rust + Flutter 内部架构保持现状，除非用户另行批准架构调整。详细流程见 `docs/REFACTORING_WORKFLOW.md`，逐屏方法见 `docs/SCREEN_1TO1_PARITY_SPEC_20260914.md`。
- **双轨并存**：旧 Android 代码暂不删除，保持双轨并存；Rust 核心逻辑 + Flutter UI 为新架构
- **FFI 变更**：修改 Rust/Dart FFI 边界前，先更新 `docs/API_CONTRACT.md` 契约，再实施代码；跨轨阻塞项须 Rust 轨先行交付契约；契约修改需相关轨道负责人确认；Mock 数据使用从原 Android 应用抓取的真实 JSON
- **重构红线**：本项目为重构项目，**未经允许禁止新增 Android 原版不存在的功能**（用户明确授权的除外，如 LargeTitle 大标题、颜文字空态彩蛋、阅读热力图、AI 摘要改写/角色卡 Characters/相关书 RelatedBooks（2026-09-05 授权，记录正本见 `docs/过期文档/UI_ONE_TO_ONE_CLONE_PLAN_20260905.md` §〇）等，授权记录见提交与文档）；发现未授权的偏离项（如推荐算法等）必须清理，一切以不偏离重构核心为目标（2026-08-29 用户修订授权口径）
- **执行边界**：不得超范围删除或修改文件，删除/修改代码前必须先确认范围无误
- **计划驱动**：所有阶段按 `docs/REFACTORING_WORKFLOW.md` 实施；唯一开放项、任务状态及进度只维护于 `docs/REFACTORING_ACTIVE_PLAN.md`。专题文档只保存方法和证据，不另设状态源；历史计划不得重新作为当前任务来源。
- **UI 层职责边界**：UI 层只做界面渲染、交互与状态管理，不含业务逻辑；数据经 Rust Bridge 获取；遵循 UI 层与底层分离原则
- **文档存放**：新建计划/报告/交接类 `.md` 必须放 `docs/`；根目录仅保留 README.md、CHANGELOG.md、LICENSE、AGENTS.md 等约定文件
- **全中文规范**：汇报、代码注释全部使用中文；commit 描述/正文使用中文（类型/作用域按约定式提交用英文小写）
- **l10n 范围（D5=B，F4-7）**：维持中文主语言；UI 文案以 `AppStrings`/硬编码中文为主，不推进全面国际化；新增页面沿用中文，英文仅保留系统 locale 切换入口（其他设置页语言项）

## Git 纪律与版本控制

- 每次改动验证通过后立即 commit 到本地；阶段性成果须 commit 并 push
- **提交信息必须遵循约定式提交（Conventional Commits）**：`<类型>[作用域]: <中文描述>`，类型用 `fix`/`feat`/`docs`/`refactor`/`test`/`chore` 等英文小写，作用域用 `ui`/`rust`/`tool`（替代旧式 `[UI]`/`[Rust]`/`[Tool]` 前缀，如 `fix(ui): ...`、`fix(rust): ...`）；`fix` 必须在正文说明根因、脚注关联 `Fixes #编号`；描述 ≤72 字符、正文行 ≤100 字符、不得混用类型、不得用模糊描述；详细规则见项目开发规范文件「Git 提交规范」章节
- 分支策略：`feature/rust-*` 与 `feature/ui-*` 独立开发，集成使用 `integration/*` 分支；仅从当前 HEAD 创建规范分支，不得改动已提交历史
- 署名规范：UI 层代码署名「— 子代理名称 + UI」，Bridge 层代码署名「— 子代理名称 + Bridge」，文档末尾附编写者署名与日期
- 批次修复按 pubspec 版本 patch 递增（如 2.0.0+2 → 2.0.1+3），每批同步更新 CHANGELOG 与应用内更新日志 `flutter_legado/assets/updateLog.md`（关于页展示，仅记录用户可见变化，按日期条目格式），记录版本号与贡献者；版本号记录于 CHANGELOG 与提交正文，commit subject 不带版本号
- 进度文档（docs/ 下）须与 git 提交记录保持同步，任务编号不得重叠

## 验证与交付流程

- 每轮修复后的两级验证：子代理先在**测试档模拟器**测试，测试通过后再安装到**用户验收档**通知用户实测验收
- **模拟器验证档（2026-09-20 用户指令：改用 MuMu，弃用雷电）**：
  > **当前状态（2026-11-15 起）**：设备档**已恢复可用**，历史故障已排除。但**端点会随宿主网段漂移**（NAT 子网变化 / 实例重启 / 端口重分配），因此本节所有 IP:端口 只作**历史记录**，**一律不得直接照抄**。派设备任务前必须先实测两项：
  > ① `"D:\Program Files\MuMuPlayer\nx_main\MuMuManager.exe" info -v all` —— 判定实例是否在线、当前 adb 端口；
  > ② `adb shell id` —— 确认 uid 与是否 root（决定是否需要 `run-as`）。
  > 以**当次实测结果**为唯一依据。
  - **测试档 = MuMu 模拟器的「Test测试」实例**（Android 15；该实例装有我方 `io.legado.flutter_legado`、原版 `com.legado.app.release`、**参考版 `io.legato.kazusa`** 三包，可做双/三包拓扑与参考采集）。启动：`"D:\Program Files\MuMuPlayer\nx_main\MuMuManager.exe" control -v 1 launch`（实例 index 1；`info -v all` 可查状态，`is_android_started` 为真后再 adb 连接）。**端点以 `info -v all` 实测为准**（历史上曾用 guest 直连 `192.168.1.19:5555`；`127.0.0.1:16384/16416` 宿主转发端点亦曾出现，均不保证长期有效）。
  - **雷电模拟器彻底弃用（用户指令 2026-09-20）**：不修复 5556（LDPlayer 实例 1 环境故障）、不再使用 5554 临时档。**测试与用户实测验收统一使用上述 MuMu「Test测试」实例**（同一台机做自测与验收，三包同机便于拓扑对比）。
  - **冒烟脚本**（构建+安装+启动+崩溃检查）：`.\scripts\emulator_smoke_test.ps1 -Device <实测端点>`（可加 `-CheckUI` 做书架主界面元素检查；复用 APK 加 `-SkipBuild`）；退出码 0=通过 1=失败。
  - **第二车道 = MuMu 实例 index 0「test2」（2026-09-20 用户开通并改名，用于并行设备任务）** → 端点 **`127.0.0.1:16384`**（宿主转发；与 Test 的 guest 直连端点不同）。已由主代理配置为**与 Test 同规格**：`wm size 1080x1920`、`wm density 480`（物理 720x1280，**override 不持久**，实例重启后需重跑这两条），并已装齐三包（我方 / 原版 3.26082823 / 参考版 kazusa 3.26.15）。**用途**：与 Test 并行跑设备任务（参考采集、双/三包对比、独立验证），避免单机串行；**Test 仍是主验证档**（自测与用户验收语义不变）。
  - **MuMu ROM 限制与绕行（2026-09-20 实测 + 用户侧复核，派任务前必读）**：设备伪装三星 SM-G9900/Android 15，模拟器特征 prop 全空。**中文输入三条绕行路径（不要再撞 IME）**：① 批量书源验证走 FFI/example——`cargo run --release --example scan_search_sources -- <db> @关键词文件(UTF-8 无 BOM) <报告.json>`（全程不碰模拟器）；② 走 UI 时把中文注入 `search_keywords`（**root/调试性以当次 `adb shell id` 实测为准**；历史实测该机 `adb shell` 为非 root（uid=2000，无 su），此时 `/data/data/<pkg>/` 私有目录读写须 `run-as`（仅 debug 包可调试）；自带 sqlite3 3.44.3，经 `run-as` 直写 `/data/data/<pkg>/app_flutter/legado.db`；写完退出搜索页再进即刷新，不必 force-stop；WAL 下勿高频外部连接）；③ Flutter 测试内 `tester.enterText()` 直进引擎、绕过系统 IME。其余限制：IME enable/set 被安全策略 patch（但 **2026-09-21 实测 `input text` 可注入中文**，早前"仅 ASCII"的记录作废）；`cmd clipboard` 有命令但空实现（`service call clipboard` 可通但构造 ClipData 过繁、不值得走）；`screencap` 不能写 `/sdcard`（用 `exec-out screencap -p`）；`uiautomator` 写转储后自杀（噪声）；`content` 与 toybox `grep` 段错误（改本地解析）；`settings put secure` 静默回滚（用 `global`）；logcat 被 `E MESA: Failed to find VkFence` 刷屏。
  - **【历史故障记录·已恢复】2026-09-24 设备档不可用（保留作排障参考）**：当时 MuMu 实例（index 0「Test2」）**guest 内只有 `lo`、没有任何网络接口** → 现象三连：① **guest 无外网**（`ping` 报 `Network is unreachable`，真实书源/本地 mock 全不可达）；② **adb 报 `offline`**（16384/5555 端口在监听、TCP 可连，但 adbd 握手不完成；`adb kill-server`/换 MuMu 自带 adb/重启实例均**无效**）；③ **guest 直连端点 `192.168.1.19:5555` 不可达**。**宿主侧证据**：`Get-NetAdapter -IncludeHidden` 里**没有 MuMu/Hyper-V 虚拟交换机**（只有 WLAN/以太网/Radmin VPN/WAN Miniport），服务里只有 `HvHost`+`MuMuRemoteService`、**没有 `vmms`**（而 MuMu 报 `hyperv_enabled=true`）→ 判定为**宿主虚拟网络组件丢失**，需用户侧修复（MuMu 设置内的网络/修复、重装 MuMu 驱动组件，或启用 Hyper-V 平台并重建 vSwitch——均需管理员/可能需重启）。**诊断配方（不经 adb）**：`MuMuManager.exe sh --vmindex 0 --cmd "getprop init.svc.adbd; ip addr show; ping -c 2 -W 2 223.5.5.5"`（adbd 显示 running 但只有 `lo` 即命中本故障）。**当前状态：2026-11-15 起设备已恢复可用**，本段仅作同类故障的排障参考；若再次出现同样三连，按上述配方复诊。
  - **MuMu 实操补充（2026-09-23 实测，设备任务派单前必读）**：① **实例↔端点映射会漂**——当日实例 index 0「Test2」的 adb 端口为 **16384**（同 guest adbd 另有 `127.0.0.1:5555` 暴露为 `emulator-5554`，两者是**同一台 guest 的两条路径**，可用「设备侧写标记 → 从另一端点读回」验证）；index 1「Test测试」当时**未运行**（16416 连接拒绝），故设备任务须**先用 `MuMuManager.exe info -v all` 判定在线实例**，不要假设 5555/16384 恒可用。② **多屏/逻辑 display**：应用窗口挂在独立逻辑 display 上，其 id 每次 `force-stop` 后**会变**——输入须 `input -d <logicalId> tap/…`，截图须 `exec-out screencap -p -d <SF displayId>`（直接 `screencap` 会把设备端 warning 文本混入 stdout 损坏 PNG）。③ **`run-as sqlite3` 直写 DB 要求包可调试**：release 变体报 `package not debuggable`，种子/注入类验证须装 **debug 变体**（同 Dart 代码、同版本号），并在证据里注明变体与是否发生 Rust 重建（`.so` mtime）。④ 我方应用语义文本在 **`content-desc`**（Flutter 语义树），不在 `text` 属性——dump 核实须读 content-desc。
  - **端点时效性（2026-09-27 补充）**：本节及历史文档所载端点/IP/端口（含 `192.168.1.19:5555`、`192.168.100.63:5555`、`127.0.0.1:16384/16416` 等）均为**记录时点的历史事实**，会随宿主网段（NAT 子网漂移）与实例运行状态变化；每次设备任务前必须以 `MuMuManager.exe info -v all` 与 adb 实测探测为准，**不得把固定端点或旧设备可用记录当作当前可用保证**。
  - **`adb_port` 不可信（2026-11-19 批 2 实测，派设备任务前必读）**：`MuMuManager.exe info` 报出的 `adb_port` **可能从未监听**——当次 index 1 报 `16416`，`netstat` 无该端口、`adb connect` 恒 `10061 拒绝`，`MuMuManager adb -v 1 -c connect` 持续 `errcode -202 vm not ready`；实际监听的是 `MuMuNxDevice.exe` 的 23588/24608，两者 `adb devices` 均为 `offline`。**唯一可靠路径**：`MuMuManager.exe sh -v 1 -c "ip addr show"` 读 guest 的 `wlan0` 地址（当次 `192.168.100.62/24`），guest 内 adbd 监听 `[::]:5555` → `adb connect <guestIP>:5555` 成功。**不要把 `info` 的 `adb_port` 直接拿去连**。
  - **`flutter test integration_test/...` 会卸载应用并清私有数据（2026-11-19 批 2 实测）**：测试结束时被测应用被卸载、`/data/data/<pkg>` 清空，因此**外部预置的 DB 夹具在第二次运行前必然消失**。真机 integration_test 需要 DB 数据时，须在 `setUpAll` 内用设备自带 `/system/bin/sqlite3` 经 `run-as` 自建夹具（当次已按此修好，前一轮全失败即此因）。
  - **`build-apk.ps1` 仅能在 pwsh 7 运行（2026-11-19 实测）**：Windows PowerShell 5.1 解析该脚本第 109 行报 `UnexpectedToken`（脚本无 UTF-8 BOM），易误判为构建失败；统一 `pwsh -File ...` 调用。
- **完成定义（DoD，2026-09-17 新增）**：判定「完成」的依据是**证据**，不是执行步骤：
  1. 代码改动须附「多代理协作规则」路由表中对应的证据，并在提交正文写明来源（CI 运行链接 / QA 报告路径 / 审查结论 / 截图路径）；
  2. **CI 能覆盖的验证不重复派角色**（`flutter analyze && flutter test`、`cargo test`、`./gradlew :app:testAppReleaseUnitTest` 一律以 CI 结果为准），角色只用于 CI 覆盖不到的场景（实机冒烟、UI 交互、跨模块手动复现）；
  3. **高风险改动**（跨模块 / FFI 契约 / 公共 API / 大范围重构）必须在提交前取得 `code-reviewer` 结论；一般小修不强制派审查；
  4. 子代理自述（无独立证据）不构成验收依据。
- 汇报纪律：确认问题彻底解决后才能汇报完成，如实汇报，不得夸大进度或完成度
- 反复出现的问题必须深挖根因、永久解决，禁止临时修补；发现的重大技术风险须正式写入重构计划文档并说明原因
- 当前开发环境为 Windows，无 make 命令：给用户的命令必须是可直接执行的 CMD 或 PowerShell 命令行，不要给 Makefile 目标

## 多代理协作规则

- 主 Agent 职责：① 拆解并分发任务至子代理；② 推进任务，子代理卡住时主动跟进协助解困；③ 验收任务
- **（2026-09-11 用户明确）子代理执行原则**：
  - **主代理只做任务分解与审核**（拆解、派发、读 diff 复核、验收判定、文档与提交），**具体执行操作全部交给子代理**（编码、取证、构建、实机验证等），主代理不自行兜底实现
  - **禁止主代理兜底子代理**：子代理失败/超时/卡住时，须先向用户说明情况并**申请同意**后方可改由主代理接手；未获同意不得自行兜底
  - **子代理并行上限 = 4**：任意时刻最多四个子代理并行（2026-11-15 由 2 上调为 6；**2026-12-26 用户指令下调为 4**）。并行派发仍须满足「文件不重叠、工作量平均、技能匹配」三项原则；同一文件/模块同一时刻只允许一个子代理改动。
  - **并行派发操作细则（2026-11-21 排查后固化，主代理必须遵守）**：用户多次反馈「并行只有两三个 agent」，排查确认**非系统限制**（配置无该项、上限已为 6），而是派发习惯与工程约束所致。三条硬要求：①**按槽位填满而非按功能成组**——派发前先列出「当前所有可做的独立项」全表，用满 4 槽，不要「一件事拆成 3 条线就收工」；②**优先派零共享文件项**——能完全不碰 `app_strings.dart`/`cache_store.rs`/`pubspec.yaml`/`ffi.rs` 等热点文件的项优先填槽；③**构建争抢规避**——同时跑 `cargo test --workspace` 的线不超过 2 条（其余只写代码不跑全量），或统一加 `--test-threads=4`；`flutter test` 并发会抢 `GeneratedPluginRegistrant.java`，遇占用等 30-60 秒重试。**已知环境坑**：跑过无 quickjs feature 的 `cargo build` 会把本地 debug DLL 覆盖成非 quickjs 档，致 `direct_link_upload_runtime_test.dart` 的 `@js:` 用例失败（非回归，`cargo build -p legado-ffi --features quickjs` 即恢复；CI 恒用 quickjs 不受影响）。
- **Agent 路由表**（按任务能力选择执行者；名称是项目职责标签，不绑定特定 Agent 产品的配置名）：

  | 触发条件 | 执行职责 | 执行侧 | 证据形态 |
  |---|---|---|---|
  | 代码实现/修改 | 编码 Agent | 按项目授权环境 | 提交 + 自测输出 |
  | `flutter_legado/**`、`rust/**` 的常规验证 | 不额外派发；以 CI 为准 | CI | CI 运行结果 |
  | 需实机验证 | QA Agent | 经实时探测可用的测试设备 | 脚本退出码 + 日志/截图 |
  | UI 布局/交互改动 | UI 验收 Agent | 经实时探测可用的设备 | 同条件截图与差异记录 |
  | 跨模块 / FFI 契约 / 公共 API 变更，或大范围重构 | 独立审查 Agent | 仅提供最小必要上下文 | 提交前审查结论 |
  | 有 bug 且 CI/本地复现不出根因 | 调试 Agent | 仅提供最小复现和错误信息 | 根因结论 + 最小复现 |
  | 引入新依赖 / 技术选型 / 大范围调研与依赖梳理 | 研究 Agent | 按任务需要选择 | 调研结论 + 出处 |

  - Agent 名称、产品类型和可用工具以当前执行环境为准；本表仅定义职责和证据，不维护特定产品内置角色清单。
  - 需要云端/外部审查时只发送最小 diff 或最小复现与错误栈，不发送无关源码。
  - 常规任务先判断能否派发（可自包含、上下文隔离有价值、可并行），能派则派
- 冲突避让：多个子代理同时改代码时必须避让同一文件/模块；任务分配须满足文件不重叠、工作量平均、技能匹配三项原则
- 文档维护：每阶段结束须及时检查并更新所有相关文档（重构计划、进度、README 等），保证后续开发者可顺利接手
- 口头约定正式化：主动提示用户是否需要将对话中达成的口头约定整理成清单写入规则文件

编写者：Qoder ｜ 2026-08-10
修订：Reasonix ｜ 2026-08-10（更新上游版本基准 3.26081008、计划文档引用、app 文件数；精简技能同步说明）
修订：Qoder UI ｜ 2026-09-03（更新日志义务补全：应用内 assets/updateLog.md 纳入每批同步范围，杜绝仅更 CHANGELOG 的遗漏）
修订：ZCode（本机 27B 通道）｜ 2026-09-17（子代理路由表角色名与 ZCode 类型名对齐、新增执行侧与触发条件；新增完成定义 DoD）
修订：ZCode（本机 27B 通道）｜ 2026-09-20（**模拟器验证档改用 MuMu「Test测试」实例并用其统一承担自测与用户验收**：guest 直连 `192.168.1.19:5555`、MuMuManager 启动方式与端点失效说明、ROM 限制清单入档；雷电 5556 不再修复、5554 与 5558 档位一并废弃）
修订：ZCode ｜ 2026-09-24（**设备档停用告警入档**：MuMu guest 仅 `lo`、宿主缺虚拟交换机与 `vmms` → 无外网 + adb 恒 offline，附不经 adb 的诊断配方；恢复前不派设备任务）
修订：ZCode ｜ 2026-09-23（**MuMu 实操补充入档**：实例↔端点映射会漂（须先 `MuMuManager info -v all` 判定在线实例；index 0 的 adb 端口 16384 与 `emulator-5554` 是同一 guest 的两条路径）、多屏逻辑 display id 会变（输入 `input -d`、截图 `exec-out screencap -d`）、`run-as sqlite3` 种子须装 debug 变体、语义文本在 `content-desc`）
修订：Codex ｜ 2026-09-27（移除已停用 Agent 工具的配置说明，将 Agent 路由改为按职责描述）
修订：Legado 项目维护组 ｜ 2026-09-27（**文档与重构流程统一**：通用开发规范入口迁移至 `docs/DEVELOPMENT_CONVENTIONS.md`（原 `.qoder/rules/legado-dev-conventions.md`）；移除 UI_FIX_PLAN.md 当前入口，视觉入口指向 `docs/SCREEN_1TO1_PARITY_SPEC_20260914.md` 并补台账路由；新增设备端点时效性与实时探测要求）
修订：ZCode ｜ 2026-10-26（按 2026-10-03 实测修正 adbd root 表述：非 root（uid=2000、无 su），私有目录读写需 `run-as`，仅 debug 包可调试；证据见 `docs/REFACTORING_ACTIVE_PLAN.md` §一 MuMu 环境事实修正）
修订：ZCode ｜ 2026-11-17（**文档卫生修复（D1-D7）**：模块图补 `legado-fetcher`（9 crate）、CI 列表改为实际 8 个 workflow（移除不存在的 test/release/BetaRelease/web）、设备段改为「以当次 `adb shell id` 与 `MuMuManager info -v all` 实测为准」并补「2026-11-15 起设备已恢复可用」，历史故障记录保留作排障参考）
