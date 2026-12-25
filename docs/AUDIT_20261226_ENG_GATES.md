# 工程门禁与发版就绪核查（线6）

> 核查日期：2026-12-26 ｜ 仓库：`D:\OH-WorkSpace\LegadoTeam\legado` ｜ 分支：`master` ｜ HEAD：`bb5713dc34`（`docs: R57 实机验收 PASS + 清单/台账/ACTIVE_PLAN 回写`）
> 版本基线：`2.0.520+521`（`flutter_legado/pubspec.yaml`）
> CI 实际运行仓库：`ZhangGHGitHub/LegadoTeamFlutter`（`gh` 全部带 `--repo` 查询）
> 纪律说明：本线为只读核查，未修改代码、未提交、未 push；仅落盘本报告文件。未跑 `cargo build/test`、未跑 `flutter test`（按任务约束以 CI 结果为准）。

---

## 一、CI 8 个工作流状态

### 1.1 远端与推送状态

- 远端映射（`git remote -v`）：
  - `fork` → `https://github.com/ZhangGHGitHub/LegadoTeamFlutter.git`（CI 运行仓库）
  - `origin` → `https://github.com/gedoor/legado.git`（Android 原版上游，无 `master` 引用）
  - `upstream` → `https://github.com/LegadoTeam/legado.git`
- 本地 HEAD 已推送：`git log fork/master..HEAD --oneline` 输出为空；`git status -sb` 为 `## master...fork/master`（无 ahead/behind）；`fork/master` 顶端即 `bb5713dc34`。
- 注：任务书示例的 `origin/master..HEAD` 在本仓不适用（`origin` 指上游 gedoor/legado），已按实际 remote 以 `fork/master` 判定。

### 1.2 逐流最近一次运行结论

| 工作流 | 最近一次结论 | 对应提交 / 事件 | 时间（UTC） | 说明 |
|---|---|---|---|---|
| `rust-ci.yml` | **success** | `fc96ef5c74` `docs: 回销 R53（四类执行器已实现 e03b3799c5）与 R51` / push，run `51647523741` | 2026-12-24T18:52:08Z（21m26s） | 覆盖最新 Rust 提交 `e03b3799c5`（`git merge-base --is-ancestor e03b3799c5 fc96ef5c74` 为真；此后 `git log -- rust/` 无新提交）。工作流含 fmt / check / clippy（默认+quickjs）/ test / `cargo audit` 全步骤 |
| `flutter-ci.yml` | **success** | `46ca449e95` `fix(ui): 纯黑深色模式在默认配色风格（内置色板）下生效` / push，run `51766123107` | 2026-12-25T09:52:55Z（19m45s） | 覆盖最新 `flutter_legado/` 变更提交；paths 为 `flutter_legado/**`、`rust/**` |
| `flutter-release.yml` | **无运行记录** | — | — | 触发条件仅 `tags: v*` 与 `workflow_dispatch`；仓库尚无 `v*` tag，故 0 次运行（属预期） |
| `integration-smoke.yml` | **success** | `46ca449e95` / push，run `51766123132` | 2026-12-25T09:52:55Z（8m12s） | Windows 端 FFI 冒烟（真实 Rust DLL） |
| `ios-build.yml` | **failure** | `46ca449e95` / push，run `51766123100` | 2026-12-25T09:52:55Z（15m2s） | 失败注解：`The job was not acquired by Runner of type hosted even after multiple attempts`（macOS hosted runner 容量不足，未获取到机器），**非编译/代码失败**；此前 `51649003304`、`51651830521` 同为该 runner 容量注解，`51656493433`（2.0.519 批次）曾 success |
| `pr-review.yml` | 最近 5 次均 **skipped**（dependabot PR） | PR 事件，最新 run `36551641254` | 2026-09-29T09:49:26Z | 仅 `pull_request` 触发，master push 无运行属正常 |
| `stale.yml` | **success** | schedule `closeStaleIssue`，run `50753214240` | 2026-12-21T07:40:21Z | 定时维护 |
| `triage-labels.yml` | **success** | schedule `Triage labels`，run `50782172819` | 2026-12-21T10:38:23Z | 定时维护 |

补充：HEAD `bb5713dc34` 为纯 docs 提交，不在 `flutter-ci.yml` / `rust-ci.yml` / `integration-smoke.yml` / `ios-build.yml` 的 paths 过滤内，故无新 run 属预期；最新**代码态**的 CI 证据即上表 `46ca449e95`（Flutter 侧）与 `fc96ef5c74`→`e03b3799c5`（Rust 侧）。

结论：**代码类门禁（Rust CI、Flutter CI、Integration Smoke）最新均为 success；iOS Build 最新为 failure，但失败原因已定位为 GitHub macOS hosted runner 容量/获取失败，非代码问题，仍需重跑确认；flutter-release 无运行记录（尚未走 tag 发版流程）。**

---

## 二、版本一致性（四处核对）

| 位置 | 当前值 | 结论 |
|---|---|---|
| `flutter_legado/pubspec.yaml:4` | `version: 2.0.520+521` | 基线 |
| `CHANGELOG.md` 顶部条目 | `## [2.0.520] - 2026-12-25` | 一致 |
| `flutter_legado/assets/updateLog.md` 顶部条目 | `**2026/12/25（2.0.520）**` | 一致 |
| `README.md:71` | `- 当前版本：**2.0.514+515**（以 flutter_legado/pubspec.yaml 的 version 为准）` | **不一致（明显滞后）** |

- 2.0.520 的版本递增与双日志同步已在 `46ca449e95` 同提交完成（`git show --stat`：`pubspec.yaml`、`CHANGELOG.md`、`flutter_legado/assets/updateLog.md` 同提交变更）。
- 结论：**三处义务入口（pubspec / CHANGELOG / updateLog）一致，均为 2.0.520 口径；`README.md` 第 71 行「当前版本」行停留在 `2.0.514+515`，落后 6 个补丁版本，属文档同步遗漏，应在发版/交付前修正。**

---

## 三、三 ABI `.so` 新鲜度

### 3.1 指纹检查（只读）

命令：`pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"`

输出摘要：
```
[Fingerprint] arm64-v8a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] armeabi-v7a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] x86_64 一致（指纹 2c28da5e37d27f35…）
DECISION=REUSE fingerprint=2c28da5e37d27f3523217e6f5978b95c424614bf4988e94a4bf6489e57870994
```

### 3.2 `.so.meta` 元数据

`flutter_legado/android/app/src/main/jniLibs/arm64-v8a/liblegado_ffi.so.meta`：
```json
{"contentHash":192145144,"mode":"release","quickjs":true,"builtAt":"2026-12-25T03:03:51.2602357+08:00","rustFingerprint":"2c28da5e37d27f3523217e6f5978b95c424614bf4988e94a4bf6489e57870994"}
```

### 3.3 mtime 对比

| 对象 | mtime（本地时间） |
|---|---|
| `rust/` 最新源码（`legado-ffi/src/api/auto_task_api.rs`、`legado-core/src/auto_task.rs`） | 2026-12-25 02:40 |
| `arm64-v8a/liblegado_ffi.so` | 2026-12-25 02:46 |
| `x86_64/liblegado_ffi.so` | 2026-12-25 02:48 |
| `armeabi-v7a/liblegado_ffi.so` | 2026-12-25 03:03 |
| 三 ABI `.so.meta` | 2026-12-25 03:03 |

- `.so` 均晚于 `rust/` 最新源码 mtime；`rust/` 自 `e03b3799c5` 后无新提交。
- `.so` 与其 `.meta` 位于 `.gitignore:37` 忽略的 `jniLibs/` 目录（构建产物，不入库），当前本地现物即上表文件。
- 结论：**三 ABI `.so` 与 `rust/` 源码树指纹完全一致，`DECISION=REUSE`，不存在 `.so` 陈旧盲点。**

---

## 四、安全门禁（`rust/.cargo/audit.toml` 豁免核查）

- `rust-ci.yml` 已挂 `cargo audit` 步骤（RustSec advisories 扫描），最新 Rust CI（run `51647523741`）success，即含 audit 通过；`audit.toml` 中 9 条 `[advisories].ignore` 生效。
- 按 Cargo.lock 实际版本逐条核对（未跑全量 `cargo audit`，按任务约束）：

| RUSTSEC ID | 豁免对象与 Cargo.lock 实际版本 | 理由是否仍在理 |
|---|---|---|
| RUSTSEC-2026-0187 | `lopdf 0.26.0`（同时 `lopdf 0.47.0` 在锁，直接依赖已升级到修复版，与注释一致） | 仍在理：大版本锁死在 genpdf 0.2.0/printpdf 0.3.4 链，无新版可升；仅 PDF 导出路径 |
| RUSTSEC-2023-0071 | `rsa 0.9.10`（在锁，官方无修复版） | 仍在理：无可用升级版本，用途为内容加解密而非密钥托管 |
| RUSTSEC-2025-0056 | `adler 1.0.2`（在锁；链上 `miniz_oxide 0.4.4` / `tiff 0.6.1` / `image 0.23.14` / `printpdf 0.3.4` / `genpdf 0.2.0` 均存在） | 仍在理：unmaintained、无 CVE，仅随 printpdf/genpdf 链进入导出写面 |
| RUSTSEC-2021-0153 | `encoding 0.2.33`（在锁） | 仍在理：同链，无 CVE，编码转换实际走 encoding_rs |
| RUSTSEC-2020-0144 | `lzw 0.10.0`（在锁） | 仍在理：同链，无 CVE |
| RUSTSEC-2021-0140 | `rusttype 0.8.3`（在锁） | 仍在理：同链，字体输入为本地白名单字体 |
| RUSTSEC-2020-0020 | `stb_truetype 0.3.1`（在锁） | 仍在理：随 rusttype 链进入，未直接调用 |
| RUSTSEC-2020-0056 | `stdweb 0.4.20`（在锁；`time 0.2.27` 在锁，仅 wasm32 目标） | 仍在理：本仓无 wasm32 目标，不参与编译 |
| RUSTSEC-2026-0543 | `chrono 0.4.45`（在锁，patched=[]） | 仍在理：unmaintained、无 CVE，用法局限于时间戳/日期字符串格式化 |

- 已升级修复项核对（2026-12-24 提交 `0cda01ecb0` `fix(rust): 升级 3 个依赖修复 RUSTSEC 漏洞（cookie/serde_json/rquickjs）`）：`Cargo.lock` 中 `cookie 0.18.3`、`serde_json 1.0.157`、`rquickjs 0.15.0`，无旧版本残留。
- 结论：**9 条豁免与 Cargo.lock 实际版本逐一对应，理由均仍成立（均为无修复版的 unmaintained/无 CVE 或引擎链边界）；Rust CI 的 `cargo audit` 步骤为绿。** 全量 audit 未重跑，如发现新增公告需以 CI 重跑为准。

---

## 五、`docs/REFACTORING_ACTIVE_PLAN.md` 末行「下一步」核查

- 最后一行（第 1328 行，2026-12-25 主代理修订）的「下一步」原文：
  > **下一步**：1-12 我方 2.0.520 基线重采（R49 字符级选区后旧 2.0.514 段级截图作废）；R42 AI 摘要改写待排期。
- 与当前真实状态核对：
  - 2.0.520 基线重采：`docs/parity_shots/` 下已有 `r57_ours_20261225` / `r57_ref_20261225`（仅外观页 R57 证据），**未出现 2.0.520 基线整批重采目录**，该事项确实仍待办，与真实状态一致；
  - R42（AI 摘要改写）在计划内仍为待排期项，与末行口径一致；
  - R57 已在同次修订中关闭（未关闭项 12→11），末行无残留「R57 待办」表述。
- 结论：**最后一行「下一步」与当前状态无明显事实性脱节。** 附注：文档第 3 行「版本：2026-09-27」及第 40~70 行等历史早段记录沿用旧日期与旧口径，文档第 9 行已声明其为历史证据并给出进度校准提示，属文档设计如此，不计为脱节（详细台账复核由另一路负责）。

---

## 六、工作区卫生

- `git status --porcelain` 输出仅一项：
  ```
  ?? .audit_tmp_20261226/
  ```
  - 内容：`contract_methods.json`、`extract_contract.py`、`extract_ffi_rs.py`、`ffi_rs_funcs.json`、`ffi_rs_out.txt`，合计 **204K**，mtime 2026-12-26 01:36（应为并行审计线的临时取证脚本/中间产物）。
  - 非 >50MB 大文件；不得入库，建议清理或在 `.gitignore` 补充忽略（本线只报告，未删除/未改动）。
- 已跟踪文件无改动（`git status --porcelain` 无 `M`/`D` 项），本地 HEAD 与 `fork/master` 同步。
- 大文件/大目录排查：`find . -maxdepth 3 -type d -size +50M`（排除 `.git`）无结果；仓库根 `find . -maxdepth 2 -type f -size +50M` 无结果。大体积目录（如 `rust/target` 等构建产物）均被 `.gitignore` 忽略，不在未跟踪可见清单范围内。
- 结论：**工作区整体干净，唯一未跟踪项为 204K 临时目录 `.audit_tmp_20261226/`（非大文件，属待清理项）。**

---

## 七、总体判断与阻断项

### 总体判断

- **Android 侧工程门禁已就绪**：Rust CI（含 clippy fmt test audit）success、Flutter CI success、Integration Smoke success；三 ABI `.so` 新鲜（`DECISION=REUSE`，指纹一致）；版本三处义务入口一致（`2.0.520+521`）。
- **「完整发版 / 交付验收就绪」当前不完全满足**：存在以下需清扫的事项，其中 iOS Build 最新红为基础设施原因而非代码失败，但会阻碍「CI 全绿」口径；release 流水线尚无运行证据。

### 阻断项 / 待清清单（按优先级）

1. **[发版流水线证据缺失]** `flutter-release.yml` 无任何运行记录（仅 `v*` tag / `workflow_dispatch` 触发）。发版需打 `v*` tag 或手动触发并确认构建产物（阻断「发版可交付」证据链）。
2. **[iOS Build 最新失败（基础设施）]** run `51766123100` 失败原因为 macOS hosted runner 容量未获取（非代码问题）；建议 `workflow_dispatch` 重跑 `ios-build.yml` 取绿，以消除门禁红。
3. **[文档版本行过期]** `README.md:71` 「当前版本」仍为 `2.0.514+515`，与 `2.0.520+521` 不一致，需同步（低风险文档修复）。
4. **[未跟踪临时目录]** `.audit_tmp_20261226/`（204K）应清理或加入忽略，避免误入库。
5. **[验收/台账类遗留，非本线深挖]** ACTIVE_PLAN 所列未关闭 11 项（R21/R28/R31/R35 维护登记 + R36~R40 外部阻塞 + R42/R43）与末行「1-12 我方 2.0.520 基线重采」尚未完成；属交付验收台账范围，详细复核由另一路负责，此处仅登记。

> 发版就绪口径建议：Android 技术门禁 **GO**；完整发版/全平台 CI 全绿 **暂缓（NO-GO）**，待上述 1~4 项清除后即可判定为发版就绪。

---

编写者：线6 工程门禁核查子代理 ｜ 2026-12-26
