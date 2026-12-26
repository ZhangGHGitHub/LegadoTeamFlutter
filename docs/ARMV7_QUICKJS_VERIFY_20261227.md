# ARMv7（32 位 Android）JS 引擎验证报告 — rar 0.4 → rars 替换 + armv7 quickjs 试编

- 验证日期：2026-12-27
- 仓库根：`D:\OH-WorkSpace\LegadoTeam\legado`（master，验证基线 HEAD=623c17d81d）
- 前置调研：`docs/ARMV7_QUICKJS_FEASIBILITY_20261226.md`（已完整阅读，本报告与其结论衔接；下文「可行性报告」均指该文档）
- 任务性质：去掉 JS 侧脚本引擎对旧 `rar` 0.4 库的依赖（换 `rars` 0.13），随后在电脑端验证宿主门禁与 armv7-linux-androideabi 目标编译；**未构建安装包、未操作模拟器、未提交、未推送**
- 改动范围：仅 `rust/legado-js/` 下源码与夹具 + 本报告；`rust/scripts/build-android.ps1`、`.github/workflows/`、`flutter_legado/android/app/src/main/jniLibs/` 均未改动（任务禁止项）

---

## 0. 结论摘要（TL;DR）

1. **rar 0.4 → rars 0.13 替换已完成**：`legado-js` 对旧 RAR 库的全部使用（2 个调用点、1 个 API）已迁移到纯 Rust `rars` 0.13；安全限制（条目名检查、整包拒绝）与出错语义（`[ERROR]` 前缀 / 空串 / null）保持不变；RAR4/压缩/固实支持属正向能力改善。
2. **宿主侧 5 项门禁全部通过**（exit 0）：fmt --check、clippy workspace、clippy 4 包 quickjs、`cargo test -p legado-js --features quickjs`（819 passed + 2 ignored，0 failed）、`cargo test -p legado-book`（全过）。
3. **armv7 试编通过（核心判定）**：
   - `cargo check -p legado-js --features quickjs --target armv7-linux-androideabi -j 4` → **exit 0**（bindgen v0.72.1 运行时生成绑定 + quickjs-ng C 交叉编译成功，零错误零警告）；
   - `cargo build --release -p legado-ffi --features quickjs --target armv7-linux-androideabi -j 4` → **exit 0**（2m07s，链接成功）。
4. **产物**：`rust/target/armv7-linux-androideabi/release/liblegado_ffi.so` = **43,355,124 B**（ELF32 EM_ARM 共享库；含 JS_Eval 等 quickjs 引擎符号；动态依赖仅 liblog/libdl/libm/libc）。较同位置无 quickjs 构建（38,761,760 B）增量约 **+4.4 MB（+11.9%）**——可行性报告按 64 位折半预估的 +10~16 MB 偏高，实测更小。
5. **两项预案均未触发**：bindgen 无需 `BINDGEN_EXTRA_CLANG_ARGS`；链接期未出现 `__atomic_*_8` 未定义符号，无需 `RUSTFLAGS="-C link-arg=-latomic"`。
6. **可行性报告认定的唯一历史硬阻碍（rar 0.4 的 E0277 u64:ToUsize，32 位 armv7 无法编译）已确认可除**；「编译通过」结论落地。**但编译通过 ≠ 32 位运行时可用**——本地无 armv7 运行环境，真机验证事项见第 6 节；在真机验证完成前，对外只能声明「armv7 已可带 quickjs 编译/打包」。
7. **后续决策项（本任务未动，属主代理/用户裁决）**：`build-android.ps1:19-26` 的 armv7 `quickjs=$false` 与 `.github/workflows/flutter-release.yml:67-74` 的 armv7 无 quickjs 步骤需更新后，32 位安装包才会实际带引擎（清单见可行性报告 §4.2）；rust 源码指纹已变化，下轮 `build-android.ps1` 将自动触发三 ABI 重建。

---

## 1. 背景与根因（引自可行性报告，已核实）

- armv7 安装包长期不带 quickjs 的**唯一有完整记录的历史硬阻碍**：`rar` 0.4.0 依赖 nom 7.1.3，其 `impl ToUsize for u64` 带 `#[cfg(target_pointer_width = "64")]` 门控，32 位目标触发 E0277（3 处，`rar-0.4.0/src/extra_block.rs:30-32`）；rar 上游已停止维护（crates.io 无 0.4.0 之后版本），升级修复不可行。
- P2-24 裁决（2026-09-27）据此维持 armv7 `quickjs=$false` 降级；2026-12-26 批 6a 已将 `legado-book` 的 RAR 读取换为 `rars` 0.13 并实证三 Android 目标编译通过；本任务按 `docs/REFACTORING_NEXT_BATCHES_20261226.md:193` 步骤 4 授权，把同一替换应用到 JS 侧并试编 armv7。

## 2. 修改内容

### 2.1 legado-js 中旧 RAR 库的使用点（替换前）

`rar` crate 在 JS 相关代码中仅 1 个 API（`rar::Archive::extract_all(path, out_dir, password)`）、2 个直接调用点（均为替换前行号）：

| 调用点（原行号） | 所在函数 | 说明 |
|---|---|---|
| `rust/legado-js/src/host_api/archive_utils.rs:817` | `unrar_file` | 文件路径入参直接解压到输出目录 |
| `rust/legado-js/src/host_api/archive_utils.rs:950` | `rar_entry_bytes` | 内存字节流被迫写临时 .rar 文件 → 全量解压到临时目录 → 按名读回 → 清理（临时文件中转是被 rar 0.4 无内存 API 所迫） |

向上支撑 4 个 JS 方法（注册层在 `quickjs_impl.rs`，本次零逻辑改动）：`unrarFile`、`unArchiveFile`/`unzipFile` 的 Rar 分派、`getRarStringContent`（安全错误→`[ERROR]`，其他失败→空串）、`getRarByteArrayContent`（失败→null）。

另有因 rar 0.4 能力缺失而自研的配套基建（本次一并删除，约 250 行）：自研 RAR5 头部流式预扫描（`RAR5_SIGNATURE`/`read_rar5_vint`/`advance_rar_offset`/`read_rar5_vint_stream`/`check_rar5_unpacked_size`/`scan_rar5_entry_names_reader`/`scan_rar5_entry_names`，含 RAR4 签名 fail-closed「仅支持 RAR5 归档」）、`read_rar_entry_inside`（临时目录内按名读取）。

### 2.2 `rust/legado-js/Cargo.toml`（2 处）

- 依赖声明：`rar = { version = "0.4", optional = true }` →
  `rars = { version = "0.13", default-features = false, features = ["encryption", "cjk-names"], optional = true }`（feature 配置与 `legado-book/Cargo.toml` 批 6a 完全一致；同时修正了旧注释「纯 Rust RAR4/RAR5 解压（含加密档案）」与实际能力不符的误导描述，新注释说明替换原因与 feature 取舍）。
- `quickjs` feature 列表：`"dep:rar",` → `"dep:rars",`。
- 未引入任何其他新依赖（`chardetng`/`encoding_rs` 均已在 Cargo.lock，由 legado-book 的 rars 依赖树锁定）。

### 2.3 `rust/legado-js/src/host_api/archive_utils.rs`（核心重写）

模块整体受 `#[cfg(feature = "quickjs")]` 门控（`host_api/mod.rs`），未门控的 rars 辅助代码安全；非 quickjs 回退桩保留（仅文案「(rar crate)」→「(rars)」，测试断言不受影响）。

**保持不变的部分（安全契约）**：
- 条目名安全闸门三前缀：`RAR 条目名非法` / `RAR 条目读取被拒绝` / `RAR 解压被拒绝`（`is_rar_security_error` 判定，JS 层 `[ERROR]` vs 空串 vs null 的区分语义完全不变）；
- `normalized_rar_entry_name`/`normalized_entry_name`（`\`→`/` 归一化、仅允许 `Component::Normal`，拒绝绝对路径与 `..` 穿越）；
- 解压限额口径：单条目 32 MB / 总量 512 MB（`ARCHIVE_MAX_ENTRY_BYTES` 等常量沿用）；
- `ExtractionGuard`（失败不 commit、清理半成品）、`verify_extracted_tree_contained` 解压后复核（纵深防御，保留）；
- **整包拒绝语义**：任一条目名非法 → 整包拒绝、不建输出目录、不写出任何文件（与旧预扫描口径一致）。

**新实现**（参照 `rust/legado-book/src/archive.rs` 批 6a 模式，在本文件内镜像实现，未新增 JS→book 依赖）：
- `rar_read_options()`：`ArchiveReadOptions` 显式限额（header_count=10,000、header_bytes=64 MB、member_output=32 MB、total_output=512 MB、dict=128 MB（`RAR_MAX_DICT_BYTES`）、workspace=512 MB）；
- `format_rar_error`/`format_rar_io_error`：rars `ErrorKind`→中文错误文案映射（镜像 legado-book 口径）；
- `unrar_file`（重写）：`ArchiveReader::read_path_with_options` → `is_volume()` 分卷拒绝（「不支持分卷 RAR（请使用单文件 RAR 后重试）」）→ 枚举 pass 全量名称校验（整包拒绝）+ split 成员拒绝 + 目录条目规划 + 声明解压大小双重限额 → `ExtractionGuard.ensure_dir` → 逐成员 `open_member` fail-fast + 64 KB chunk 流式写盘（实际计数超限额即拒绝）→ containment 复核 → `guard.commit()`；
- `rar_entry_bytes`（重写）：**纯内存** `ArchiveReader::read_with_options`，消灭临时文件中转；请求条目名与成员名均经归一化后按**完整相对路径**匹配（与旧 `read_rar_entry_inside` 的 `out_dir.join(规范化请求名)` + is_file 语义一致；重名取最后有数据者，与旧覆盖落盘语义一致）；`open_member` 单条目读取 + `take(32 MB+1)` 限额；
- 错误语义维持：`unrar_file` 失败返回 `[ERROR] ...` 串；`rar_entry_bytes` 安全错误→`[ERROR]`、其他失败→上层空串/null（由 `quickjs_impl.rs` 既有分支保证，未改）。

**能力变化（正向）**：RAR4（STORE/压缩/固实）、RAR5 压缩方法、固实档案、传统编码（GBK 等）CJK 文件名从「必失败」变为「可读」；加密档案因 JS API 无密码参数仍失败（与旧库恒传空密码及原版 Kotlin 行为一致，`encryption` feature 保留以给出明确错误文案）。

### 2.4 `rust/legado-js/src/host_api/quickjs_impl.rs`（仅注释，零逻辑改动）

2 处注释更新（:5487、:7084 附近）：「rar crate」表述 → 「纯 Rust RAR 解压（rars crate，RAR 1.3–7.5）」。注册层、错误分支、`resolve_archive_bytes` 来源解析均未动。

### 2.5 测试与夹具

- **新增夹具 11 个**：`rust/legado-js/tests/fixtures/rar/`（从 `rust/legado-book/tests/fixtures/` 逐字复制，字节一致，sha256 已登记于 `rust/legado-js/tests/fixtures/README.md` 新增「rar 清单」段）：rar4_store / rar4_compressed（含传统编码中文文件名 `目录\中文书名.txt`）/ rar4_solid / rar5_store / rar5_compressed / rar5_solid / rar5_encrypted / rar5_header_encrypted / rar5_absolute / rar5_traversal / rar5_volume_part1。
- **新增测试 6 个**：`test_unrar_file_rar4_support`（STORE/压缩/固实 + 子目录创建断言）、`test_unrar_file_rar5_store_compressed_solid`、`test_rar_entry_bytes_rar4_cjk_and_compressed`（CJK 传统编码名解码 + basename-only 请求拒绝）、`test_rar_entry_bytes_solid`、`test_unrar_file_encrypted_without_password`（无密码必失败且无半成品）、`test_unrar_file_rejects_unsafe_names_and_volumes`（穿越/绝对路径整包拒绝、分卷两侧拒绝）。
- **调整既有测试**：超限用例改经新路径（`rar_entry_bytes`/`unrar_file`）断言「单条目上限」/「总量上限」文案；测试内 RAR5 夹具构造器 `rar5_block` 改为计算真 CRC32（rars 会校验块头 CRC，旧置 0 写法会被拒）。
- **回归锁保持**：「条目名非法」前缀、预扫描/枚举拒绝不建输出目录、`getRarStringContent` 空串、`getRarByteArrayContent` null 等既有断言全部不动且通过（`quickjs_impl.rs` 既有 RAR 测试零修改）。

### 2.6 `rust/Cargo.lock` 净变化

仅删除 `rar 0.4.0` 与其专属传递依赖 `generic-array 1.4.4`；**零新增包**（`rars 0.13.6`、`chardetng`、`encoding_rs` 原已被 legado-book 锁定；`generic-array 0.14.7` 因他处使用保留；nom 7.1.3 因 bindgen→cexpr 保留，但触发 E0277 的 rar 编译单元已消失）。

## 3. 宿主侧门禁结果（Windows x86_64，`rust/` 目录，均带 `CARGO_HTTP_PROXY=""` 与 `-j 4`）

| # | 命令 | 结果 |
|---|---|---|
| 1 | `cargo fmt --all -- --check` | **EXIT=0** |
| 2 | `cargo clippy --workspace --all-targets -j 4 -- -D warnings` | **EXIT=0** |
| 3 | `cargo clippy -p legado-js -p legado-fetcher -p legado-ffi -p legado-server --features quickjs --all-targets -j 4 -- -D warnings` | **EXIT=0** |
| 4 | `cargo test -p legado-js --features quickjs -j 4` | **EXIT=0**；lib 单测 821 个：**819 passed / 0 failed / 2 ignored**（16.17s，含 `host_api::archive_utils` 44 个）；全部集成测试目标通过 |
| 5 | `cargo test -p legado-book -j 4` | **EXIT=0**；271 + 1 全过（确认 rars 替换未波及 book 侧） |

过程记录：门禁 3 首跑曾报 1 个 `clippy::needless_borrows_for_generic_args`（临时值多余 `&`），已修；门禁 4 首跑 3 个新测试因夹具成员带目录前缀（如 `目录\中文书名.txt`、`sub/book.epub`）断言路径写错而失败，经临时诊断测试 dump 夹具实名后修正为规范化全路径匹配与正确子目录断言（诊断用临时代码已删除，无残留）。

## 4. armv7 目标验证（核心）

### 4.1 环境与命令

- rustup target `armv7-linux-androideabi` 已安装；NDK `D:\Android\ndk\28.2.13676358`；libclang `C:\Program Files\LLVM\bin\libclang.dll` 存在。
- 环境变量完全参照 `rust/scripts/build-android.ps1` 的设置方式（脚本本身未改）：`ToolchainBin=<NDK>\toolchains\llvm\prebuilt\windows-x86_64\bin` 前置 PATH；`ANDROID_NDK_HOME=<NDK>`；`CFLAGS`/`CXXFLAGS` 置空；删除 `CC`/`AR`；`CC_armv7_linux_androideabi` 与 `CARGO_TARGET_ARMV7_LINUX_ANDROIDABI_LINKER` = `<ToolchainBin>\armv7a-linux-androideabi21-clang.cmd`；`AR_armv7_linux_androideabi` 与 `CARGO_TARGET_ARMV7_LINUX_ANDROIDABI_AR` = `<ToolchainBin>\llvm-ar.exe`。以 `pwsh.exe` 设置（CC 为 .cmd wrapper，最忠实）。
- 绑定状况：`rquickjs-sys` 0.15.0（Cargo.lock 版本）与 0.12.2 的 `src/bindings/` 均**无** `armv7-linux-androideabi.rs`（build-android.ps1 的 `Repair-RquickjsAndroidBindings` 对 armv7 无 donor、实际为 no-op）；legado-js 的 `[target.'cfg(not(target_os = "windows"))'.dependencies.rquickjs] features=["bindgen"]` 使 Android 交叉目标走 **bindgen 运行时生成**路径。

### 4.2 `cargo check`（编译+bindgen，不链接）— 通过

```
cargo check -p legado-js --features quickjs --target armv7-linux-androideabi -j 4
→ Finished `dev` profile [unoptimized + debuginfo] target(s) in 40.66s   （EXIT=0）
```

- 日志 304 行，**零 error、零 warning**。
- 关键编译单元在 armv7 全部通过：`rars 0.13.6`、`chardetng 1.0.0`、`bindgen v0.72.1`、`rquickjs-sys v0.15.0`（含运行时生成绑定与 quickjs-ng C 代码交叉编译）、`rquickjs v0.15.0`、`legado-js v0.2.0`。
- **可行性报告风险①（32 位 bindgen 不兼容的旧说法）未复现**；预案 `BINDGEN_EXTRA_CLANG_ARGS="--sysroot=<NDK>/sysroot -I<NDK>/sysroot/usr/include/arm-linux-androideabi"` **未触发**（无需）。

### 4.3 `cargo build --release`（验证链接）— 通过

```
cargo build --release -p legado-ffi --features quickjs --target armv7-linux-androideabi -j 4
→ Finished `release` profile [optimized] target(s) in 2m 07s   （EXIT=0）
```

- 日志 71 行，零 error、零 warning（多数依赖命中 2026-12-27 01:51 无 quickjs 构建的 release 缓存；quickjs 相关单元新编译 + legado-ffi 重链接）。
- **可行性报告风险②（`__atomic_*_8` 对 libatomic 的链接依赖）未发生**：链接一次成功，未出现未定义原子符号；预案 `RUSTFLAGS="-C link-arg=-latomic"` **未触发**（无需）。

### 4.4 产物与抽查

- 路径：`D:\OH-WorkSpace\LegadoTeam\legado\rust\target\armv7-linux-androideabi\release\liblegado_ffi.so`
- 大小：**43,355,124 B**（2026-12-27 05:23）
- ELF 头：`7f 45 4c 46 01`（ELF **32 位**）… `03 00`（ET_DYN 共享库）`28 00`（EM_ARM，机器号 40）✓
- 引擎符号抽查（NDK llvm-nm）：`JS_Eval`（00f8e514）、`JS_EvalFunctionInternal`、`JS_EvalInternal`、`JS_EvalObject`、`JS_EvalThis2` 等 quickjs 引擎符号在库内；动态符号表中 `js_*` 4 个。
- 动态段（llvm-readelf -d）NEEDED 仅：`liblog.so`、`libdl.so`、`libm.so`、`libc.so`——无意外外部库依赖。
- 产物仅存于 `rust/target/`，**未拷贝到 jniLibs**（任务要求）；jniLibs 三 ABI 现状未被本次构建改动（armv7 仍为 01:51 无 quickjs 产物，`.meta` 仍 `quickjs:false`）。

### 4.5 体积对照

| 产物 | 大小 | 说明 |
|---|---|---|
| jniLibs armeabi-v7a（2026-12-26 22:31，无 quickjs） | 38,101,144 B | 可行性报告记录的基线 |
| target/armv7 release（2026-12-27 01:51，无 quickjs，旧源码） | 38,761,760 B | 同位置最近一次无 quickjs 构建 |
| **target/armv7 release（本次，带 quickjs，rars 源码）** | **43,355,124 B** | **quickjs 增量 ≈ +4,593,364 B（+4.4 MB，+11.9%）** |

可行性报告按 64 位增量（约 +20 MB）折半预估 32 位 +10~16 MB，**实测 +4.4 MB，预估偏高**（release 优化与 32 位指针宽度使引擎体积小于粗估）。APK 压缩后增量预计更小，打包时以实测为准。

### 4.6 内存协议执行记录

每次 cargo 命令前查询可用物理内存（`Win32_OperatingSystem.FreePhysicalMemory`），全程实测 5886–7070 MB，均高于 4 GB 阈值，**未触发等待重查，未出现 OOM/页面文件不足**。

## 5. 结论

1. JS 侧对旧 `rar` 0.4 的依赖已完全移除（`rars` 0.13 替换，安全限制与出错语义不变），宿主侧功能与门禁全绿。
2. **armv7-linux-androideabi + quickjs 编译验证通过**：`cargo check`（legado-js）与 `cargo build --release`（legado-ffi）均 exit 0；可行性报告列出的两个剩余编译期风险（32 位 bindgen、libatomic 链接）经实测**均未发生**，且无需启用任何预案。
3. 至此，历史上导致 armv7 不带 JS 引擎的唯一硬阻碍已消除，**32 位 Android 安装包在技术上可以带上 quickjs 脚本引擎**；是否实际启用（改 `build-android.ps1` 与 release 工作流）属主代理/用户决策，见第 7 节。
4. **编译通过 ≠ 运行可用**：32 位运行时行为零实证，须按第 6 节完成真机验证后，对外才可声明「32 位 JS 书源恢复」。

## 6. 需真机确认事项（本地无 armv7 运行环境：MuMu 模拟器为 x86_64）

1. **32 位地址空间与内存**：大 jsLib 场景、引擎内存峰值下 `JS_SetMemoryLimit`（生产 64 MB 口径）的执行路径与 OOM 表现；`rar_entry_bytes` 纯内存读取与 `unrar_file` 512 MB 总量限额在 32 位进程地址空间中的实际余量。
2. **引擎运行时稳定性**：quickjs-ng 在 32 位 ARM 上的原子操作（rquickjs 的 parallel feature 涉及跨线程 GC/原子引用）、长时运行、崩溃率。
3. **JS 书源回归**（真机跑真实书源）：`unrarFile` / `unArchiveFile` Rar 分派 / `getRarStringContent` / `getRarByteArrayContent`（用本报告夹具对应的 RAR4/RAR5 档案）、`loginCheckJs`、`@js` 规则、字体反爬等 quickjs 组合内全部宿主 API。
4. **书源可见行为变化**：RAR4/压缩/固实档案从「必失败（空串/null/`[ERROR]`）」变为「成功返回内容」（正向、更贴近原版 Kotlin libarchive 语义）；个别书源若依赖「RAR4 返回空串」做规避逻辑会感知差异——回归时留意。
5. **性能**：32 位设备解压吞吐与 JS 执行速度（`rar_entry_bytes` 去临时文件中转应有改善，以实测为准）。
6. 验证载体：32 位真机，或 armv7 系统镜像模拟器（当前 MuMu 不具备）。

## 7. 副作用与后续决策项（本任务未动）

1. **`rust/scripts/build-android.ps1:19-26` 未改**（任务禁止修改脚本）：armv7 仍 `quickjs=$false`。要让 32 位安装包实际带引擎，需主代理决策后更新该脚本与 `.github/workflows/flutter-release.yml:67-74`（同步修改点清单见可行性报告 §4.2；其中 BINDGEN_EXTRA_CLANG_ARGS 经本次实测**无需**添加）。
2. **jniLibs 三 ABI `.so` 将陈旧**：本次 rust 源码变更（Cargo.toml/Cargo.lock/archive_utils.rs 等）使 rust 指纹失效，下轮 `build-android.ps1` 运行会自动触发三 ABI 重建（`rust-fingerprint.ps1` 无特殊逻辑，REUSE 判定自动变 REBUILD）；当前 jniLibs 内产物（含 armv7 01:51 无 quickjs 版）均为旧源码指纹，本次任务按禁止项未替换任何 jniLibs 文件。
3. **本次 armv7 验证产物仅在 `rust/target/armv7-linux-androideabi/release/`**，未拷贝、未打包。
4. **文档同步未做**（任务未要求）：`docs/API_CONTRACT.md` 行为变化记录、CHANGELOG、`flutter_legado/assets/updateLog.md`（32 位用户可见变化）建议在启用 quickjs 的批次一并补（可行性报告 §2.2 第 4 条、§4.2 第 6 条）。
5. **P2-24 裁决状态**：本报告构成「rar→rars 替换 + armv7 试编通过」的实证材料；是否重开/推翻 2026-09-27 的降级裁决（流程见 `docs/REFACTORING_ACTIVE_PLAN.md:497-498`）需用户裁决。
6. 工作区中 `docs/DEVICE_ACCEPTANCE_20261227_2.0.525.md` 与 `docs/evidence/batch_2.0.525_acceptance/` 为另一并行子代理的未跟踪文件，本任务未触碰。

---

## 附录：验证命令清单（全部 EXIT=0）

```
# 宿主（rust/ 目录，CARGO_HTTP_PROXY=""）
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -j 4 -- -D warnings
cargo clippy -p legado-js -p legado-fetcher -p legado-ffi -p legado-server --features quickjs --all-targets -j 4 -- -D warnings
cargo test -p legado-js --features quickjs -j 4          # 819 passed / 0 failed / 2 ignored
cargo test -p legado-book -j 4                           # 271 + 1 全过

# armv7（环境变量仿 build-android.ps1，pwsh.exe 设置；NDK 28.2.13676358）
cargo check -p legado-js --features quickjs --target armv7-linux-androideabi -j 4
cargo build --release -p legado-ffi --features quickjs --target armv7-linux-androideabi -j 4
```

日志暂存（机器本地临时文件，非仓库证据）：`/tmp/armv7_check.log`（304 行）、`/tmp/armv7_release.log`（71 行）；关键输出已摘录于上文 §4.2/§4.3。

验证子代理 ｜ 2026-12-27