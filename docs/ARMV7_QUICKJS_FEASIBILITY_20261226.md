# ARMv7（32 位 Android）安装包带上 JS 引擎可行性调研报告

- 调研日期：2026-12-26
- 调研性质：只读调研（未修改任何仓库文件、未提交、未运行任何构建；所有"试编命令"仅为方案描述）
- 仓库根：`D:\OH-WorkSpace\LegadoTeam\legado`（下文相对路径均以此为根；registry 第三方源码路径另行注明）
- 任务授权依据：`docs/REFACTORING_NEXT_BATCHES_20261226.md:193` 步骤 4「armv7 JS 引擎验证（先把 JS 侧 RAR 读取从 rar 0.4 换成 rars 再试编）……验证若编不过则维持降级并报告」——已授权。

---

## 0. 结论摘要（TL;DR）

1. **唯一的、有完整记录的历史硬阻碍是 `rar` 0.4.0 crate 在 32 位 armv7 上编译失败**（`u64: ToUsize` 未实现，E0277，3 处），根因机制已逐行核实到 registry 源码；`rar` 上游已死（crates.io 无 0.4.0 之后版本），**升级修复不可行，替换为纯 Rust 的 `rars` 0.13 是唯一现实路径**。
2. **`rars` 0.13.6 在本工作区已被实证可在 armv7-linux-androideabi 编译并通过链接**：批 6a（提交 3738c5442f，2026-12-26）已将 legado-book 的 RAR 读取换为 rars，其提交信息记录三 Android 目标 cargo check 通过；且今日（2026-12-26 22:31-22:32）重建的 armeabi-v7a `liblegado_ffi.so`（38,101,144 B，quickjs=false）依赖树中已包含 rars（legado-book 为非可选依赖），构建成功、指纹与当前源码一致。
3. **JS 侧 rar 0.4 的使用面很窄**：仅 1 个 API（`rar::Archive::extract_all`）、2 个直接调用点（`archive_utils.rs:817`、`:950`），支撑 4 个 JS 方法（unrarFile / unArchiveFile 的 Rar 分派 / getRarStringContent / getRarByteArrayContent）。替换有成熟参照实现（`rust/legado-book/src/archive.rs`，批 6a 的 800 行改动）与现成夹具。核心工作量：Cargo.toml 两行 + archive_utils.rs RAR 段重写（可删约 250 行自研 RAR5 头部预扫描），估算 0.5-1.5 天（含宿主测试与门禁）。
4. **除 rar 外，历史上没有关于 armv7+quickjs 的其他已确认编译失败记录**；2026 年 8-9 月有三处文档提过「rquickjs-sys 0.9 无 armv7 绑定 / bindgen 32 位不兼容」的旧说法，与 rar 归因存在混叠嫌疑，且 rquickjs 已升级至 0.15，10 月后所有失败记录只提 rar。**armv7 特有的内存问题：未找到记录**。
5. **剩余未验证风险（需实际编译确认，按风险排序）**：① rquickjs-sys 0.15 在 armv7-linux-androideabi 上无预生成绑定（已确认缺失），须走 bindgen 运行时生成 + quickjs-ng C 代码交叉编译——机制在本机对 64 位 Android 目标已实证可用（今日构建成功），32 位未验证；② quickjs.c 的 `_Atomic uint64_t` 操作在 armv7 链接期可能产生 `__atomic_*_8` 对 libatomic 的依赖（本次调研新发现的推测性风险，上游 build.rs 仅对 linux 目标加 `-latomic`，NDK 自带 `libatomic.a` 可作缓解）；③ 运行时行为（32 位地址空间、内存限额、引擎稳定性）零实证，本地无 armv7 运行环境。
6. **把握程度判断**：「rar→rars 替换后 armv7+quickjs **编译**通过」——中等偏高（约 70-80%）；「编译通过后 32 位 JS 书源**运行时**完全可用」——当前中低，须阶段 D 真机/模拟器验证后才可下结论。
7. **构建与发布同步修改点**（仅当试编通过后）：`rust/scripts/build-android.ps1:19-26`（去掉 armv7 `quickjs=$false`）、`.github/workflows/flutter-release.yml:67-74`（armv7 步骤加 `--features quickjs`、改注释，并评估补 BINDGEN_EXTRA_CLANG_ARGS）、`.github/workflows/flutter-ci.yml:80-85`（注释口径）；verify-ffi-android / rust-fingerprint / gradle 层无 quickjs 特殊逻辑，无需改。

---

## 1. 问题一：`rar` 0.4 在 JS 相关代码中的使用范围

### 1.1 声明与 feature 门控

- 依赖声明：`rust/legado-js/Cargo.toml:60-61` —— `rar = { version = "0.4", optional = true }`。
  - 注意该行注释「纯 Rust RAR4/RAR5 解压（含加密档案），无 C 依赖」**与 rar 0.4 实际能力不符**（实际仅 RAR5、仅 STORE，见 1.5），疑为后来 legado-book 引入 rars 时的描述被误移用，替换时应一并修正。
- feature 组合：`rust/legado-js/Cargo.toml:82-108` 的 `quickjs` feature 在 `:102` 含 `"dep:rar"`。即 **rar 不是 JS 引擎本体的依赖，而是 quickjs feature 组合里档案解压族的一员**——这正是 `docs/REFACTORING_ACTIVE_PLAN.md:499` 的技术事实认定。
- 透传链：`rust/legado-ffi/Cargo.toml:74-83` `quickjs = ["legado-js/quickjs", "legado-fetcher/quickjs", "legado-server/quickjs"]`。
- Cargo.lock：`rar 0.4.0`（依赖 nom 7.1.3）与 `rars 0.13.6` 并存；nom 7.1.3 的另一个使用者是 bindgen→cexpr，**移除 rar 后 nom 7 不会从依赖树消失**，但触发 E0277 的 rar 编译单元消失。

### 1.2 全部调用点与 JS 表面

`rar` crate 在 JS 相关代码中**只有 1 个 API 被使用**：`rar::Archive::extract_all(path, out_dir, password)`，共 2 个直接调用点：

| 调用点 | 所在函数 | 说明 |
|---|---|---|
| `rust/legado-js/src/host_api/archive_utils.rs:817` | `unrar_file`（:789-833） | 文件路径入参直接解压；`:816` 注释「rar crate 仅支持文件路径入参；空密码表示无加密」；`:827` 解压后 `verify_extracted_tree_contained` 复核 |
| `rust/legado-js/src/host_api/archive_utils.rs:950` | `rar_entry_bytes`（:921-959） | 内存字节流→写临时 .rar 文件→`extract_all` 解压到临时目录→`read_rar_entry_inside`（:544-567）按名读取→清理临时目录（**临时文件中转是被 rar 0.4 无内存 API 所迫**，`:916-917` 注释有记） |

这两个内部函数向上支撑 4 个 JS 方法（注册层在 `rust/legado-js/src/host_api/quickjs_impl.rs` 的 `register_archive_apis` :5404+）：

1. **`unrarFile(rarPath, outputPath?)`**：`quickjs_impl.rs:5486-5505` 注册 → `extract_archive_with_policy`（:5608-5635，FsPolicy 读写门控，默认输出目录 :5637-5648）→ `archive_utils::unrar_file`。返回输出目录路径字符串，失败返回 `[ERROR] ...` 前缀串。
2. **`unArchiveFile` / `unzipFile` 的 Rar 分派**：`archive_utils::un_archive_file`（:967-980）按文件头 magic 分派，`"Rar"` → `unrar_file`（:975）。JS 注册在 `quickjs_impl.rs:5410-5447`。
3. **`getRarStringContent(url, path, charsetName?)`**：`quickjs_impl.rs:5523-5537` 注册 → `get_rar_string_content_js`（:5719-5752）→ `resolve_archive_bytes`（:5839-5873：http(s) URL 经 legado-net 下载 / 本地路径经 policy 读 / 否则按 hex 解码）→ `rar_entry_bytes`（:5740）→ `decode_bytes_with_charset`（:5875-5893）。返回 String；安全/策略错误返回 `[ERROR]`（:5742-5746，`is_rar_security_error` 判定），其他失败返回空串（对齐 Kotlin 原版语义）。
4. **`getRarByteArrayContent(url, path)`**（批 6b/G-05 新增，提交 d343e930fb；Kotlin 原版参考 `app/src/main/java/io/legado/app/help/JsExtensions.kt:1006-1022`）：`quickjs_impl.rs:5580-5594` 注册 → `get_rar_byte_array_content_js`（:5802-5825）→ 同一条 `rar_entry_bytes` 链（:5818）。返回 Uint8Array，失败返回 JS null。

即：**替换 rar 引擎会同时覆盖上述全部 4 个 JS 方法，无需触碰 quickjs_impl.rs 的注册层与错误语义**（只要 archive_utils 的内部契约保持）。

### 1.3 输入输出形态小结

- `unrarFile`：入参本地路径（须在 policy 允许根内）+ 可选输出目录；出参目录路径字符串或 `[ERROR]` 串。
- `getRarStringContent` / `getRarByteArrayContent`：入参为 URL / 本地路径 / hex 串 + 条目名 +（String 版）可选字符集；出参字符串（失败空串）/ Uint8Array（失败 null）；来源解析统一走 `resolve_archive_bytes`。
- `rar_entry_bytes` 内部：内存字节 → 临时文件 → 全量解压到临时目录 → 磁盘按名读取单条目（含 32MB 条目限额与 canonicalize containment 复核）→ 清理。**全量解压**是 rar 0.4 无「列举/单条目读取」API 所迫的低效形态。

### 1.4 因 rar 0.4 能力缺失而自研的配套基建（替换后可大幅删除）

因 rar 0.4 无条目列表 API 且 `extract_all` 用未净化原始条目名落盘（`archive_utils.rs:481-491` 注释引 rar 上游 `file_writer.rs`），仓内自研了：

- **自研 RAR5 头部流式预扫描**：`scan_rar5_entry_names_reader`（:651-771）——逐块解析 RAR5 档案头，提前校验全部条目名（拒绝绝对路径/`..` 穿越/非 UTF-8 名 :748）与声明解压大小（单条目 32MB / 总量 512MB，:37-43）；`:667-668` 对 RAR4 签名 fail-closed：「RAR 预扫描失败：仅支持 RAR5 归档（RAR4 解压未实现）」。配套原语：`read_rar5_vint`（:572-599）、`advance_rar_offset`（:601-608）、`read_rar5_vint_stream`（:610-628）、`check_rar5_unpacked_size`（:630-649）。
- **条目名安全闸门**：`RAR_ENTRY_NAME_ERROR_PREFIX = "RAR 条目名非法"`（:497）、`is_rar_security_error`（:500-505，识别「RAR 条目名非法/RAR 条目读取被拒绝/RAR 解压被拒绝」三前缀）、`normalized_rar_entry_name`（:507-513，`\`→`/` 归一化、仅允许 `Component::Normal`）。
- **解压后 containment 复核**：`verify_extracted_tree_contained`（:835-873，拒符号链接与越界产物）。

### 1.5 rar 0.4 已知能力限制（三方证据：crate README + 源码 + 仓内注释）

- **仅支持 RAR5**；RAR4 完全未实现（rar-0.4.0/README.md 功能清单 RAR4 全部未勾选；仓内 fail-closed 文案见 1.4）。
- **RAR5 仅支持 STORE（无压缩）方法**；FASTEST/FAST/NORMAL/GOOD/BEST 全部未实现（README 清单未勾选）。
- 加密 RAR5：README 声称 0.4.0 修复了 CBC 解密支持，但 JS 侧所有调用恒传空密码（`:816`、`:950`），**加密档案实际必然失败**（与原版 Kotlin 行为一致：`getRarByteArrayContent` 本就无密码参数）。
- **仅文件路径入参，无内存读取 API**（README + `:816`/`:916` 注释）→ `rar_entry_bytes` 被迫临时文件中转。
- **无解压前列举条目 API** → 被迫自研 RAR5 头部预扫描（1.4）。
- `extract_all` 用未净化原始条目名落盘 → 必须预扫描兜底（`:481-491`）。
- **上游已停止维护**：crates.io 仅 0.2.0（2018）与 0.4.0 两个版本，无更新版本（本次调研经 crates.io API 实测确认；`docs/SCREEN_1TO1_PARITY_LEDGER_20260914.md:441` 亦记载「crates.io 核实 rar 无 0.4.0 之后版本，无法通过升级修复」）→ **不存在「升级 rar 修 32 位编译」的选项**。
- 许可证 MIT（无传染性顾虑）；纯 Rust 无 C 依赖。

### 1.6 相关测试与夹具（替换后需保持/迁移）

- `archive_utils.rs` 测试段 :1250-1429：无 quickjs feature 回退桩断言（:1250-1264）、夹具 `RAR5_HELLO`（:1266-1275，STORE 单文件 "Hello RAR World!"）与 `RAR5_TRAVERSAL`（:1280-1288，`..\..\evil.txt` 穿越条目）、basic/unrar_file 成功用例（:1290-1330）、containment/符号链接（:1332-1371，unix-only）、绝对路径与父穿越条目拒绝（:1373-1403，断言「条目名非法」前缀）、`unrar_file` 预扫描拒绝时不建输出目录（:1405-1415）、`rar_entry_bytes` 对穿越归档 is_err（:1420-1429）。
- 夹具生成器：`rust/scripts/gen_rar5_fixture.py`（构造最小 RAR5 STORE 归档、输出 Rust 字节字面量）。
- `quickjs_impl.rs` 测试：:7076-7090（unrarFile typeof 与缺文件报错）、:7304-7323（hex 来源 RAR5 往返 + 缺失条目空串）、:7335-7383（穿越条目→「条目名非法」）、:9599-9619（getRarByteArrayContent 无效来源→null + 三方法注册齐全）。
- 可复用的 RAR4/RAR5 全套夹具已在 `rust/legado-book/tests/fixtures/`（批 6a 提交 3738c5442f 引入，含 rar4_store/rar4_compressed/rar4_solid/rar5_compressed/rar5_encrypted 等 11 个）。

---

## 2. 问题二：替换为 `rars` 的工作量与行为差异

### 2.1 rars 现状与 armv7 实证（已确认事实）

- 引入情况：`rust/legado-book/Cargo.toml:41-50`（批 6a，提交 3738c5442f，2026-12-26 14:13 +0800）：
  `rars = { version = "0.13", default-features = false, features = ["encryption", "cjk-names"] }`；选型注释明确「rars Apache-2.0，RAR 1.3-7 读/解压，含固实/加密/多卷头解析与显式输出/字典限额；替代桌面专用 unrar（unrar_sys 的 C++ 绑定无法交叉编译 Android/iOS）」。
- crate 能力（rars-0.13.6 README/源码核实，registry 路径 `C:\Users\admin\.cargo\registry\src\index.crates.io-1949cf8c6b5b557f\rars-0.13.6\`）：
  - 支持 RAR 1.3–7（RAR4 + RAR5、固实、加密 AES、全部压缩方法）；Apache-2.0。
  - **内存读取 API**：`ArchiveReader::read` / `read_with_options(&[u8])` / `read_path_with_options`（lib.rs:2141-2263）——可直接消灭临时文件中转。
  - 条目列举与单条目读取：`members()`（lib.rs:1290）、`open_member` / `read_member`（lib.rs:1621-1713）、`decoded_name`（传统编码文件名解码）；`extract_to` / `extract_to_with_options`（lib.rs:1347/1356）。
  - 显式限额：`ArchiveReadOptions`（with_max_member_output_bytes / with_max_total_output_bytes / with_max_rar50_dictionary_bytes / with_max_header_count / with_max_header_bytes / with_max_reader_workspace_bytes 等）。
  - 32 位兼容设计：`src/atomic64.rs` 对无 64 位原子目标回退 Mutex 实现。
- **armv7 编译+链接通过的直接实证**：
  1. 提交 3738c5442f 信息记录：`cargo check -p legado-book --target aarch64-linux-android / armv7-linux-androideabi / x86_64-linux-android` 全部通过（本机 NDK 28.2），cargo test 271 passed；提交信息本身记载「rar 0.4 仅支持 RAR5 且仅 STORE」的能力评估。
  2. 今日 22:31-22:32 三 ABI `.so` 重建成功：`flutter_legado/android/app/src/main/jniLibs/armeabi-v7a/liblegado_ffi.so` 38,101,144 B、`.meta` `quickjs=false`、rustFingerprint `f67cef85…`；legado-book 是 legado-ffi 的非可选依赖（`rust/legado-ffi/Cargo.toml:16`），**rars 已实际参与 armv7 目标的编译与链接**。`rust/scripts/rust-fingerprint.ps1 -Check` 实测三 ABI 全部 REUSE（指纹与当前源码树一致）。
  3. 对照：批 6a 之前 armv7 `.so` 为 36,424,136 B（`docs/AUDIT_20261226_FFI_CONTRACT.md:166-168`，12-25 时点）→ 今日含 rars 后 38,101,144 B，**rars 对 armv7 产物体积增量约 +1.7 MB**。

### 2.2 需要的改动清单（只描述，本次未修改）

1. **`rust/legado-js/Cargo.toml`**（2 处）：
   - `:60-61` 把 `rar = { version = "0.4", optional = true }` 换成 `rars = { version = "0.13", optional = true, default-features = false, features = ["encryption", "cjk-names"] }`（建议与 legado-book 配置一致；JS API 无密码参数，`encryption` feature 理论上可省，但保留可与 book 侧统一、且为未来密码需求留口）；同时修正误导注释。
   - `:102` `"dep:rar"` → `"dep:rars"`。Cargo.lock 随之更新（rars 已在 lock 中，无新增第三方树）。
2. **`rust/legado-js/src/host_api/archive_utils.rs`**（核心，RAR 段重写）：
   - `unrar_file`（:789-833）：预扫描 + `extract_all` + 复核 → `ArchiveReader::read_path_with_options`（限额选项参照 `legado-book/src/archive.rs:601-625` 的 `rar_read_options`）+ `members()` 遍历：名称经 `normalized_rar_entry_name` 校验、`is_volume` 拒绝分卷、跳过 `is_directory` / `is_redirection`、逐成员流式写入安全输出路径——直接参照 `legado-book/src/archive.rs:399-514`（`import_rar_file_with_limits` 的 `.part` 落位模式）。建议保留 `verify_extracted_tree_contained`（:835-873）作纵深防御。
   - `rar_entry_bytes`（:921-959）：**去掉临时文件中转** → `ArchiveReader::read_with_options(rar_bytes, options)`（纯内存）+ 成员名匹配（`decoded_name` + `\`→`/` 归一化）+ `open_member`/`read_member` 单条目读取（保持 32MB 限额语义）→ 直接返回字节，不落盘。
   - **删除/替代自研 RAR5 头部预扫描**（:569-776，约 250 行）：rars `members()` 直接给条目列表与声明大小，限额检查移入 `ArchiveReadOptions` + 遍历期计数（参照 legado-book archive.rs:438-439 的「声明大小与实际读取双重计数」注释模式）。
   - **保持错误契约**：`RAR_ENTRY_NAME_ERROR_PREFIX` / `is_rar_security_error` 的前缀串（:493-505）被 `quickjs_impl.rs:5742-5746` 与测试断言依赖，rars 错误→中文映射须继续产出这些前缀（映射函数可参照 `legado-book/src/archive.rs:627-652` 的 `format_rar_error`/`format_rar_io_error`：ErrorKind→PasswordRequired/BadPassword/UnsupportedFormat/UnsupportedFeature/ResourceLimit/ChecksumMismatch 中文口径）。
   - 回退桩文案（:875-879、:961-965）中「(rar crate)」→「(rars)」（测试只断言含 "quickjs"/"not found" 关键词，:1250-1258，不破坏）。
   - 注意：legado-js **不依赖** legado-book（`rust/legado-js/Cargo.toml` 依赖仅 legado-core/legado-parser + 可选 legado-net），不能 import legado-book 的私有 helper，应在 archive_utils.rs 内镜像实现同样模式（架构上也不应新增 JS→book 依赖）。
3. **测试**：现有 RAR5_HELLO（STORE RAR5）/RAR5_TRAVERSAL 夹具对 rars 同样有效（legado-book 已有 rar5_store 通过用例）；保持回归锁（「条目名非法」前缀、预扫描拒绝不建输出目录、空串/null 语义）则断言基本不动；建议新增 RAR4/压缩/固实/加密用例——可从 `rust/legado-book/tests/fixtures/` 复制 11 个现成夹具。
4. **文档**：`docs/API_CONTRACT.md` 新增一条行为变化记录（方法名/签名零变化，但 RAR4/压缩 RAR 从「必失败」变「可读」、部分错误文案变化；:31 与 :36 的历史条目中「RAR5 预扫描改流式」表述变为历史）；CHANGELOG 与 `flutter_legado/assets/updateLog.md`（对 32 位设备用户是可见变化）；修正 legado-js/Cargo.toml:60 误导注释。
5. **构建脚本**：仅在阶段 C 试编通过后才改，见第 4 节。

### 2.3 行为差异对照表

| 维度 | rar 0.4 现状 | rars 0.13 替换后 |
|---|---|---|
| RAR4 档案 | fail-closed 拒绝（archive_utils.rs:667-668「仅支持 RAR5 归档」） | 支持读取/解压（RAR 1.3-7 全版本） |
| RAR5 压缩方法 | 仅 STORE，压缩档必失败 | 全部压缩方法支持 |
| 固实档案 | 未实现（README 无 solid 能力） | 支持 |
| 加密档案 | README 称 0.4.0 修了 CBC，但 JS 侧恒传空密码→必失败 | 支持 AES；JS API 仍无密码参数→加密档仍失败（与现状、与原版 Kotlin 行为一致） |
| 传统文件名编码 | 预扫描要求条目名 UTF-8，否则拒绝（:748） | `cjk-names` feature + `decoded_name` 可解码 GBK/传统编码（与原版 libarchive 更贴近） |
| 分卷档案 | 未处理 | `is_volume` 可显式拒绝（参照 legado-book archive.rs:655-672） |
| 内存读取 | 无 API，被迫临时文件中转（rar_entry_bytes） | `read_with_options(&[u8])` 纯内存，去临时文件 |
| 条目列举 | 无 API，被迫自研 RAR5 头预扫描（~250 行） | `members()` 原生提供 |
| 落盘条目名 | extract_all 原始名落盘，靠预扫描兜底 | 自行控制写出路径，可控性更强 |
| 体积代价 | — | armv7 产物 +约 1.7 MB（今日实测推断，见 2.1） |

### 2.4 脚本结果是否会变化

- **对现在能成功的输入（RAR5 + STORE + UTF-8 条目名 + 无加密）**：结果字节一致（同一份解压数据、同一字符集解码链），脚本结果不变。
- **对现在必失败的输入（RAR4 / RAR5 压缩 / 固实 / 非常规编码名）**：从「空串 / null / `[ERROR]`」变为「成功返回内容」——**这是脚本可见的行为变化（正向）**。若个别书源规则依赖「RAR4 返回空串」做了规避逻辑，理论上会感知到差异；原版 Kotlin（libarchive，JsExtensions.kt:947-1022）本就支持这些格式，替换后反而**更贴近原版语义**。
- **错误文案变化**：「RAR 预扫描失败：仅支持 RAR5 归档（RAR4 解压未实现）」等预扫描系文案消失，被 rars 错误映射替代。只要保持 `is_rar_security_error` 三前缀契约（「RAR 条目名非法」等），JS 层 `[ERROR]` vs 空串 vs null 的区分语义不变。
- **整包拒绝语义**：现状是任一条目名非法则整包预扫描拒绝（`rar_entry_bytes` 有测试断言 :1420-1429）；替换后建议保持「遍历期全量名称校验」以最小化测试改动。内存读取路径本不落盘，风险天然更低，但为契约稳定建议维持同口径。
- **性能**：`rar_entry_bytes` 从「写临时文件 + 全量解压 + 磁盘读回」变为纯内存单条目读取（IO/磁盘写大幅下降，大档案收益明显）；`unrar_file` 全量解压语义不变，但经 rars 流式解压、限额在解码期即拦截。

### 2.5 工作量估算

核心改动集中于 1 个文件（archive_utils.rs：删约 250-300 行自研预扫描/临时中转 + 新增约 200 行 rars 实现，legado-book 批 6a 有完整参照模式）+ Cargo.toml 2 行 + 测试增强 + 文档；估算 **0.5-1.5 天**（含宿主 cargo test、clippy/fmt 门禁）。armv7 试编本身是单条 cargo 命令，每轮迭代分钟级。

---

## 3. 问题三：历史上 armv7+quickjs 编译失败的完整原因

### 3.1 主根因（已确认，多源一致 + 本次 registry 源码逐行核实）

**`rar` 0.4.0 在 32 位 armv7 目标编译失败**：

- 机制（本次调研核实 registry 源码 `C:\Users\admin\.cargo\registry\src\index.crates.io-1949cf8c6b5b557f\`）：
  - `rar-0.4.0/src/extra_block.rs:30-32`：`let (i, size) = vint::vint(inp)?;`（size 为 u64）→ `let (i, data) = take(size - 1)(i)?;`。
  - `nom-7.1.3/src/traits.rs:1268-1274`：`impl ToUsize for u64` 带 `#[cfg(target_pointer_width = "64")]` 门控——32 位目标上该 impl 不存在，而 u32 的 impl 带 `#[cfg(any(target_pointer_width = "32", target_pointer_width = "64"))]`；`nom::take` 约束 `C: ToUsize` 不满足 → **E0277，3 处**（extra_block.rs 及同文件关联调用）。
- 错误原文摘录（仓内文档，最接近原始日志的记录；原始构建日志文件未入库）：
  - `docs/DEVICE_ACCEPTANCE_20261027_16X.md:258`：「error: could not compile 'rar' (lib) due to 3 previous errors（E0277，nom ToUsize）」。
  - `docs/DEVICE_ACCEPTANCE_20261029_BATCH37.md:240-246`（§5.4）：「rar 0.4.0 依赖的 nom 7.1，而 nom 7.1.3 未对 u64 实现 ToUsize → error[E0277] … extra_block.rs:32」。
  - `docs/DEVICE_ACCEPTANCE_20261031_BATCH9B1.md:245-249`（§6.2）：「rar 0.4.0 的 extra_block.rs 以 u64 调用 nom::take，32 位目标 u64: ToUsize 未实现（E0277，3 处）」。
  - 首证（2026-08-29 重建时确认）：`docs/过期文档/SEARCH_PARITY_REMEDIATION_PLAN_20260828.md:202`（§7.2）：「`--features quickjs` 构建在 rar crate（v0.4.0）编译阶段失败——32 位 armv7 上 u64: ToUsize 未实现（nom::take::<u64> 要求 size 类型可转 usize）」；:204 根因总结；:206 佐证（当时 Android 侧 RAR 本就桩化）；:207 给出两个决策方向（①拆 feature ②接受无 JS ABI）。
  - `docs/SCREEN_1TO1_PARITY_LEDGER_20260914.md:441`：精确定位（nom traits.rs cfg 门控 + extra_block.rs:32 + crates.io 核实 rar 无 0.4.0 之后版本、无法升级修复）。
- 同口径记录遍布各批次设备验收：BATCH38:43-47、BATCH39_43:250-254、BATCH9B4:242-246、BATCH9B3:127（9B3-O3）、BATCH2B2C:157（P2-O1）——均为「既有依赖冲突，非本批回归」。
- **裁决现状**：P2-24 于 2026-09-27 关闭（用户裁决维持 armv7 无 JS 降级，`docs/REFACTORING_ACTIVE_PLAN.md:497-498`）；2026-11-11 用户裁决重建 armv7 `.so` 且「沿用 P2-24 armv7 不带 quickjs 的 JS 降级」（ACTIVE_PLAN:1247）；P2-25（flutter-release.yml armv7 直传 quickjs 的矛盾）已于同日修正（提交 b991c9d53b，ACTIVE_PLAN:502）。`docs/REMAINING_WORK_INVENTORY_20261120.md:36`（R01）与 `docs/AUDIT_20261226_FFI_CONTRACT.md:178`、`:276` 均维持「已登记裁决，非异常」口径。

### 3.2 次要记录（2026 年 8-9 月，指向 JS 引擎本体，现状存疑）

三处旧文档记载：「实际构建确认 rquickjs-sys 0.9.0 无 armv7 绑定，且 bindgen 回退产物在 32 位不兼容（E0277 u64:ToUsize）」：

- `docs/过期文档/REFACTOR_DEFECT_AUDIT_20260828.md:225`（并记载当时决策：v7a JS 从发布矩阵显式排除，rquickjs 升级/绑定补齐另立上游议题追踪）。
- `docs/REFACTOR_CONSOLIDATED_AUDIT_20260903.md:38`、`docs/REFACTOR_DEFECT_AUDIT_V2_20260902.md:33` 同口径。

**存疑分析（推测，标注为待验证）**：

1. E0277 `u64:ToUsize` 签名恰是 rar+nom 的错误特征，而 §7.2 详细重建记录明确把失败点定位在 rar crate 编译阶段——审计文档可能把同一错误误归因给了 rquickjs-sys。
2. rquickjs 此后已升级 0.9 → 0.12.2（P2-16，2026-09-20，提交 b662d71741 + 36bc435921，quickjs-ng 0.15.1 含 OOM UAF 修复）→ 现 0.15（`rust/legado-js/Cargo.toml:17`）；**2026 年 10 月下旬起的所有 armv7 失败记录只提 rar，无一提及 rquickjs-sys/bindgen 失败**。
3. 但「rquickjs-sys 在 armv7 的编译与运行未验证」作为流程警示仍有效且被明确写入计划：`docs/REFACTORING_ACTIVE_PLAN.md:501`：「**注意：不得从『拆分 feature』直接推断 v7a JS 可用**——rquickjs-sys（C 交叉编译 + 32 位 bindgen）与其余 quickjs 组合成员在 armv7 的编译与运行均未验证，须先以 v7a 工具链试编实证」。

**本次调研对 rquickjs-sys 0.15.0 的 registry 实证（补充新事实）**：

- 预生成绑定目录 `rquickjs-sys-0.15.0/src/bindings/` 有 `armv7-unknown-linux-gnueabi.rs` / `gnueabihf.rs` / `aarch64-linux-android.rs` / `x86_64-linux-android.rs`，**没有 `armv7-linux-androideabi.rs`**（0.12.2 同样缺）→ `rust/scripts/build-android.ps1:61-92` 的 `Repair-RquickjsAndroidBindings` 为 armv7 找的 donor 文件当前任何版本都不提供，**该修复函数对 armv7 实际是 no-op**。
- Android 目标经 `[target.'cfg(not(target_os = "windows"))'.dependencies.rquickjs]`（legado-js/Cargo.toml:125-128）启用 `bindgen` feature；rquickjs-sys-0.15.0/build.rs 中 target ≠ host 时（:350-380，bundled 捷径仅 target==host 走）**运行时执行 bindgen**（:396-423，未调用 `.target()`，按 host 解析头文件）；无 bindgen 时找预生成绑定否则仅警告（:311-348）。
- 本机具备 bindgen 前置条件：libclang 存在（`C:\Program Files\LLVM\bin\libclang.dll`）；且**今日 64 位 Android 目标（aarch64/x86_64）quickjs `.so` 在本机构建成功**——该机制对 64 位目标可用。**armv7-linux-androideabi 的 bindgen + quickjs-ng C 交叉编译是否同样可用：未验证**（这正是 ACTIVE_PLAN:501 要求试编实证的部分）。

### 3.3 armv7 特有的内存问题：未找到记录

- 检索 docs/ 全部 markdown（含 P2-24 相关段落上下文），**未发现任何「armv7/32 位特有内存问题导致 quickjs 构建或运行失败」的记录**。
- 相关但非排他的记录：P2-16 的 quickjs-ng OOM 重入 UAF 是通用引擎缺陷（与位宽无关，已随 0.12.2/0.15.1 升级修复，ACTIVE_PLAN:249）；JS 沙箱内存限额（`JS_SetMemoryLimit`，生产 64MB 口径）是平台无关设计。
- 结论：**「除 rar 外无其他已记录的 armv7 编译阻碍」；内存问题无记录**。未验证风险见 3.2 与第 6 节。

### 3.4 时间线小结

| 时间 | 事件 | 依据 |
|---|---|---|
| 2026-08-06 | quickjs 纯 Rust 依赖引入（含 rar 0.4） | SCREEN_1TO1_PARITY_LEDGER:441（引提交 7740ab0997） |
| 2026-08-28/29 | 首次确认 armv7+quickjs 构建在 rar crate 失败（u64:ToUsize）；同期审计文档另有 rquickjs-sys 0.9 归因说法 | 过期文档 SEARCH_PARITY:202-207；REFACTOR_DEFECT_AUDIT:225 |
| 2026-09-20 | P2-16：rquickjs 0.9→0.12.2（quickjs-ng 0.15.1） | ACTIVE_PLAN:249 |
| 2026-09-27 | P2-24 关闭（维持降级裁决）；P2-25 修正 release 工作流矛盾（b991c9d53b） | ACTIVE_PLAN:497-502 |
| 2026-10~11 | 各批次设备验收反复确认同一失败签名（仅提 rar） | 3.1 所列各验收文档 |
| 2026-11-11 | 用户裁决重建 armv7 `.so`，沿用无 quickjs 降级 | ACTIVE_PLAN:1247 |
| 2026-12-26 | 批 6a：legado-book 换 rars（armv7 编译通过实证）；批 6b：JS 宿主 RAR ByteArray API 补齐；当日授权步骤 4「JS 侧 rar→rars 后 armv7 试编」 | 提交 3738c5442f / d343e930fb；NEXT_BATCHES:193 |

---

## 4. 问题四：构建与发布环节现状（armv7 不带 JS 引擎的写法）与未来同步修改点

### 4.1 各环节现状（file:line）

- **`rust/scripts/build-android.ps1`**（三 ABI 交叉编译主脚本）：
  - `:19-26` ABI 信息表：armv7 条目 `quickjs = $false`，注释「[P2-24/P2-25] 32 位 armv7 的 quickjs feature 组合含 rar，rar 在此目标无法编译（u64: ToUsize）；按裁决显式不带 quickjs，避免每轮先失败一次」。
  - `:61-92` `Repair-RquickjsAndroidBindings`：从 registry 其他 rquickjs-sys 版本目录补拷缺失绑定文件，needed 清单含 `armv7-linux-androideabi.rs`——但 0.12.2/0.15.0 均无此文件，donor 不存在，**对 armv7 为 no-op**（见 3.2）。
  - `:218-220` 预跳过逻辑：`$UseQuickJs = $info.quickjs -ne $false`。
  - `:224-236` 构建命令分支：带/不带 `--features quickjs`。
  - `:239` `$QuickJsUsed[$key] = $UseQuickJs -and ($buildExit -eq 0)`。
  - `:254-265` 失败自动回退：quickjs 构建失败时打印提示并以无 quickjs 重试。
  - `:296-311` 写 `.so.meta`（contentHash / mode / **quickjs** / builtAt / rustFingerprint；复用时记 reusedFrom 不重写指纹）。
- **`.github/workflows/flutter-release.yml`**：`:63-65` aarch64 带 quickjs；`:67-74` armv7 显式无 quickjs（步骤名「Build Rust FFI (armv7, no quickjs — P2-24 v7a 降级口径)」+ 4 行裁决注释，P2-25 修正产物 b991c9d53b）；`:77-87` 拷贝 jniLibs。**该工作流未设置 BINDGEN_EXTRA_CLANG_ARGS**（对照 flutter-ci.yml 有设）。
- **`.github/workflows/flutter-ci.yml`**：`:48-65` debug 仅构建 aarch64+x86_64（带 quickjs；设 `BINDGEN_EXTRA_CLANG_ARGS` 指向 NDK sysroot + 三元组 include 目录——arm64 的 bindgen 头文件方案可参照）；`:80-85` release 校验三 ABI 但失败仅 `::warning::`，注释「v7a 已裁决(P2-24 关闭, 2026-09-27):维持无 JS 降级(rar 无法 32 位编译),quickjs:false 为既定目标态」。
- **`.github/workflows/rust-ci.yml` / `integration-smoke.yml`**：quickjs 的 clippy/test 全部在宿主（Windows/Linux x86_64）执行，无 Android 交叉目标 → **不涉及**（与 P2-25 核实结论同口径，ACTIVE_PLAN:502）。
- **`rust/scripts/rust-fingerprint.ps1`**：对整个 rust/ 树（含所有 Cargo.toml/Cargo.lock/脚本，排除 target/）计算指纹，**无 armv7/quickjs 特殊逻辑**；`-Check` 模式逐 ABI 比对 `.meta` 的 rustFingerprint 输出 DECISION=REUSE/REBUILD；默认 Targets 为 "aarch64,x86_64"（`:32`），调用方显式传 armv7（NEXT_BATCHES:23 每批固定义务）。**任何依赖变更（含 rar→rars）会自动使三 ABI 指纹全部失效 → 触发重建**，无需手工干预。
- **`rust/scripts/verify-ffi-android.ps1` / `.sh`**：仅校验 FRB contentHash + rustFingerprint（ps1 `:158-201`；sh 版 ABI 映射表 `:37`），**不读取 quickjs 字段** → armv7 带 quickjs 后无需修改。
- **Gradle（`flutter_legado/android/app/build.gradle.kts`）**：`:43` abiFilters 已含 armeabi-v7a；`:82` requiredAbis=arm64+x86_64（debug 最低集）；`:140-155` 仅对上述两 ABI 校验 `.so.meta` hash。**无 quickjs 逻辑，无需修改**。
- **当前产物实测（本次调研）**：jniLibs 三 ABI `.so` 均为今日 22:31-22:32 构建——arm64-v8a 58,215,416 B（quickjs=true）、armeabi-v7a 38,101,144 B（quickjs=false）、x86_64 58,846,104 B（quickjs=true）；armv7 `.meta` 记录 builtAt=2026-12-26T22:32:39、rustFingerprint=f67cef85…，与当前源码树指纹一致（REUSE）。64 位 quickjs 增量约 +20 MB（跨 ABI 粗略对照），32 位引擎应更小，具体以试编实测为准。jniLibs `.so` 被 gitignore（本地/CI 产物），与 CI 对未提交产物仅告警的口径吻合。

### 4.2 未来同步修改点清单（仅当阶段 C 试编通过后执行）

1. `rust/scripts/build-android.ps1:19-26`：去掉 armv7 `quickjs = $false` 并改写注释（裁决依据更新为「rar→rars 已替换 + armv7 试编通过」，附新证据文档路径）；`:254-265` 回退逻辑建议保留作保险。
2. `.github/workflows/flutter-release.yml:67-74`：armv7 步骤加 `--features quickjs`，改步骤名与注释；**同步评估补 BINDGEN_EXTRA_CLANG_ARGS**（arm sysroot：`--sysroot=$NDK/sysroot -I$NDK/sysroot/usr/include/arm-linux-androideabi`，参照 flutter-ci.yml:59-65 的 arm64 方案）——若阶段 C 发现 bindgen 头文件问题，此项从「评估」升级为「必须」。
3. `.github/workflows/flutter-ci.yml:80-85`：注释口径更新（v7a 不再是「无 JS 降级」）；校验逻辑本身不动。
4. `.meta` 的 quickjs 字段将自动变 true（build-android.ps1:239/:300 既有逻辑），无需改代码。
5. `Repair-RquickjsAndroidBindings`（:61-92）：armv7 绑定既然只能运行时生成，可考虑在验证通过后将生成的 `armv7-linux-androideabi.rs` 纳入某种固化手段（可选，非必需）。
6. 文档同步：REFACTORING_ACTIVE_PLAN P2-24 条目（**重开需用户裁决**，流程见 :497-498）、API_CONTRACT.md 行为变化记录、CHANGELOG、flutter_legado/assets/updateLog.md；AUDIT_20261226_FFI_CONTRACT.md:178/:276 是时点快照不必改写，新批次登记时引用即可。

---

## 5. 问题五：完整验证步骤（方案描述，本次未执行任何构建/修改）

### 阶段 A —— 代码修改（清单见 2.2；本调研只读，未动）

改动文件：`rust/legado-js/Cargo.toml`（2 处）、`rust/legado-js/src/host_api/archive_utils.rs`（RAR 段重写）、测试（archive_utils.rs / quickjs_impl.rs）、文档（API_CONTRACT / CHANGELOG / updateLog）。构建脚本改动放阶段 C 之后。

### 阶段 B —— 宿主侧门禁（Windows x86_64，`rust/` 目录）

```
cargo test -p legado-js --features quickjs        # 现有 RAR 用例全绿
cargo test --workspace                            # 默认 profile
cargo test -p legado-ffi --features quickjs       # 与 rust-ci 同口径
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo clippy --workspace --all-targets --features quickjs -- -D warnings
```

（后三条即 `docs/REFACTORING_NEXT_BATCHES_20261226.md:174` 的提交前全库门禁。）

### 阶段 C —— armv7 试编（核心判定）

环境前置（本机已确认）：NDK `D:\Android\ndk\28.2.13676358`；rustup target armv7-linux-androideabi 已安装（`docs/evidence/batch28/rust_build.log:11`「up to date」）；libclang `C:\Program Files\LLVM\bin\libclang.dll` 存在。

不改脚本，先手工单发命令（环境变量仿 build-android.ps1:204-213 的写法，pwsh）：

```powershell
$ndk = "D:\Android\ndk\28.2.13676358\toolchains\llvm\prebuilt\windows-x86_64\bin"
$env:CC_armv7_linux_androideabi  = "$ndk\armv7a-linux-androideabi21-clang.cmd"
$env:AR_armv7_linux_androideabi  = "$ndk\llvm-ar.exe"
$env:CARGO_TARGET_ARMV7_LINUX_ANDROIDABI_LINKER = "$ndk\armv7a-linux-androideabi21-clang.cmd"
$env:CARGO_TARGET_ARMV7_LINUX_ANDROIDABI_AR     = "$ndk\llvm-ar.exe"
Remove-Item Env:\CC, Env:\AR -ErrorAction SilentlyContinue   # 防 host 工具串扰（仿 ps1 口径）
cd D:\OH-WorkSpace\LegadoTeam\legado\rust
cargo check  --target armv7-linux-androideabi -p legado-ffi --features quickjs   # ① 编译+bindgen（不链接）
cargo build  --target armv7-linux-androideabi -p legado-ffi --features quickjs   # ② 先 debug 验证链接
cargo build --release --target armv7-linux-androideabi -p legado-ffi --features quickjs  # ③ 通过后再 release
```

说明：`cargo check` 也会编译并运行 build script（rquickjs-sys 的 bindgen 与 cc 编译 C 源在此阶段即暴露），但不做最终链接；②③ 验证链接期。

**成功判据**：命令 exit 0；`rust/target/armv7-linux-androideabi/{debug,release}/liblegado_ffi.so` 产出；体积显著大于当前 38,101,144 B（64 位参考 quickjs 增量约 +20 MB，32 位预计 +10~16 MB，以实测为准）；可选抽查 `.so` 内含 quickjs 符号/版本串（对照 SEARCH_PARITY §7.2 当年「无 rquickjs/js_execute 符号」的反向判据）。

**已知风险与预案**（若失败，按真实原因记录）：

- **bindgen 头文件解析失败**（32 位 armv7 bindgen 未验证，见 3.2）→ 加 `BINDGEN_EXTRA_CLANG_ARGS="--sysroot=<NDK>/sysroot -I<NDK>/sysroot/usr/include/arm-linux-androideabi"` 重试（flutter-ci.yml:59-65 的 arm64 方案）；记录头文件错误原文。
- **链接期 `__atomic_fetch_add_8` / `__atomic_load_8` / `__atomic_store_8` / `__atomic_compare_exchange_8` 等未定义**（本次调研新发现的推测性风险：quickjs-ng `quickjs.c:76-78` 的 `CONFIG_ATOMICS` 在 NDK clang 下启用，`:63086-63230` 有 `_Atomic uint64_t` 操作；32 位 ARM 上 clang 通常发 `__atomic_*_8` libatomic 调用；rquickjs-sys-0.15.0/build.rs:293-299 仅对 `target_os = "linux"` 加 `-latomic`，android 不加；NDK 自带 `clang/19/lib/linux/arm/libatomic.a`）→ 用 `RUSTFLAGS="-C link-arg=-latomic"` 重试；仍失败则考虑 patch rquickjs-sys 构建脚本或 vendoring，记录原始链接错误。
- **quickjs-ng C 代码编译失败** → 记录完整 clang 报错；此类失败历史上无记录，若发生即为新事实，按实登记。

**失败处置（按已授权口径，NEXT_BATCHES:193）**：不强推；维持 armv7 `quickjs=false` 降级；把真实原因（失败阶段 ①/②/③、crate、错误原文、缓解尝试结果、证据日志路径）写入 REFACTORING_ACTIVE_PLAN 与本报告附录，重开 P2-24 提交用户裁决。

**证据留存**：命令完整输出保存到 `docs/evidence/<批次>/`（仿 batch28 惯例）；记录前后 `.meta` / 指纹 / 体积对照。

### 阶段 D —— 成功后的回归验证

1. 去掉 build-android.ps1 的 armv7 `quickjs=$false` → 三 ABI 重建 → armv7 `.meta` quickjs=true；`rust/scripts/rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"` 全 REUSE。
2. 宿主全量测试（同阶段 B）+ `flutter_legado/` 下 `flutter analyze && flutter test`（AGENTS.md 验证命令）。
3. APK：`flutter build apk`（release）→ MuMu（x86_64）安装验证 quickjs 路径无回归；`scripts/emulator_smoke_test.ps1` 冒烟（构建 debug APK→安装→存活/崩溃/UI 检查）。
4. **armv7 运行时验证缺口（重要）**：本地无 32 位 ARM 设备/模拟器（MuMu 为 x86_64）——需 32 位真机或 armv7 系统镜像模拟器补验：安装含 quickjs 的 armv7 APK、跑 @js 书源规则、getRarStringContent/getRarByteArrayContent（RAR4/RAR5 夹具）、unrarFile、loginCheckJs、大 jsLib 场景（32 位地址空间 + 沙箱 64MB 内存限额）。**运行时验证完成前，对外只能声明「编译通过/已带包」，不能声明「32 位 JS 书源全面恢复」**。
5. 体积对照：记录 armv7 `.so` 替换前后（基线 38,101,144 B）与 APK 体积变化；CHANGELOG/updateLog 向用户说明 32 位安装包增大（预计压缩后数 MB 量级，以实测为准）。
6. CI：推送后观察 rust-ci（宿主 quickjs profile）、flutter-ci（android-ffi-sync）；触发 flutter-release 时验证新 armv7 quickjs 步骤。

### 阶段 E —— 收口登记

REFACTORING_ACTIVE_PLAN 登记（P2-24 重开/关闭按 :497-498 流程，需用户裁决）；版本 patch 递增 + CHANGELOG + assets/updateLog.md 双同步（NEXT_BATCHES:23 每批固定义务）。

---

## 6. 问题六：可行性结论与把握程度

### 6.1 已确认事实（源码/文档/实测支撑）

1. 唯一有记录的硬阻碍是 rar 0.4.0 的 32 位编译失败（u64:ToUsize，E0277×3），机制核实到 registry 行级（rar-0.4.0/src/extra_block.rs:30-32 + nom-7.1.3/src/traits.rs:1268-1274 cfg 门控），6+ 处文档印证；rar 上游无更新版本（crates.io 实测 + SCREEN 台账 :441）→ 替换是唯一现实路径。
2. rars 0.13.6 已实证可在 armv7-linux-androideabi 编译并链接（批 6a 提交记录的三目标 cargo check + 今日 armv7 `.so` 依赖树含 rars 构建成功、指纹 REUSE）。
3. JS 侧 rar 使用面窄（1 个 API、2 个调用点、4 个 JS 方法），替换有成熟参照（legado-book/src/archive.rs）与 11 个现成夹具；rars 的内存读取 API 可顺带消灭临时文件中转与 ~250 行自研预扫描。
4. 构建/发布各环节「armv7 无 JS」的写法集中于 build-android.ps1:19-26/218-220、flutter-release.yml:67-74、flutter-ci.yml:80-85 注释与 `.meta` 记录；verify/fingerprint/gradle 层无 quickjs 特殊逻辑。
5. 除 rar 外无其他已记录的 armv7 编译阻碍；armv7 特有内存问题未找到记录。
6. rquickjs-sys 0.15.0 无 armv7-linux-androideabi 预生成绑定，Android 目标走 bindgen 运行时生成；本机 libclang 齐备且该机制对 64 位 Android 目标今日构建成功。

### 6.2 推测/需实际编译确认（按风险排序）

1. **rquickjs-sys 0.15 在 armv7-linux-androideabi 的 bindgen + quickjs-ng C 交叉编译**：未验证（ACTIVE_PLAN:501 明确要求试编实证）；缓解：BINDGEN_EXTRA_CLANG_ARGS 指向 NDK arm sysroot。
2. **链接期 `__atomic_*_8` / libatomic 依赖**：本次调研新发现的推测性风险（无历史记录）；缓解：`RUSTFLAGS="-C link-arg=-latomic"`（NDK 自带 libatomic.a）。
3. **运行时行为**（32 位地址空间、内存限额、引擎稳定性、真机 JS 书源表现）：零实证，本地无 armv7 运行环境；编译通过 ≠ 运行可用。
4. 历史「rquickjs-sys 0.9 无 armv7 绑定/32 位 bindgen 不兼容」旧说法与 rar 归因的混叠关系：推断为误归因（E0277 签名属 rar+nom），但 0.9 时代的原始日志未入库，**无法完全排除**——好在 rquickjs 已两度升级，该说法对应的版本早已不在依赖树中。

### 6.3 判断与把握程度

- **「rar→rars 替换后，armv7+quickjs 编译通过」：中等偏高把握（约 70-80%）**。依据：① 已知唯一硬阻碍确定可除（rar 无修复版本，rars 替代路径已被 armv7 实证）；② 剩余两个编译期风险（bindgen、libatomic）都有明确且成本低的第一缓解手段；③ 同机制在 64 位 Android 目标上今日刚实证可用。不确定性主要在 bindgen 32 位路径这一未验证环节。
- **「编译通过后 32 位 JS 书源运行时完全可用」：当前中低把握**，须阶段 D 的真机/模拟器运行时验证后才可下结论。
- 体积影响：armv7 `.so` 预计从 38.1 MB 增至约 48-54 MB（64 位增量约 +20 MB 按 32 位折半粗估，仅方向性），APK 与用户下载体积相应增大，需在 CHANGELOG 说明。

### 6.4 若试编失败的回退

严格按 `docs/REFACTORING_NEXT_BATCHES_20261226.md:193` 已授权口径执行：**维持 armv7 无 quickjs 降级，报告真实原因**——记录失败阶段、crate、错误原文、已尝试的缓解及结果、证据日志路径，写入 REFACTORING_ACTIVE_PLAN（重开 P2-24）并提交用户重新裁决；不做强推或绕过硬改。

---

## 附录 A：证据速查（关键 file:line）

| 主题 | 位置 |
|---|---|
| rar 依赖声明/误导注释 | rust/legado-js/Cargo.toml:60-61 |
| quickjs feature 含 dep:rar | rust/legado-js/Cargo.toml:102 |
| Android 目标 bindgen 启用 | rust/legado-js/Cargo.toml:125-128 |
| rar 调用点 1（unrar_file） | rust/legado-js/src/host_api/archive_utils.rs:817 |
| rar 调用点 2（rar_entry_bytes 临时中转） | rust/legado-js/src/host_api/archive_utils.rs:950 |
| RAR5 预扫描/RAR4 fail-closed | rust/legado-js/src/host_api/archive_utils.rs:651-771（:667-668 文案） |
| 条目名安全闸门/前缀契约 | rust/legado-js/src/host_api/archive_utils.rs:493-537 |
| 解压限额 32MB/512MB | rust/legado-js/src/host_api/archive_utils.rs:37-43 |
| containment 复核 | rust/legado-js/src/host_api/archive_utils.rs:835-873 |
| 4 个 JS 方法注册 | rust/legado-js/src/host_api/quickjs_impl.rs:5486-5505 / 5523-5537 / 5580-5594 / 5410-5447 |
| getRarStringContent 实现 | rust/legado-js/src/host_api/quickjs_impl.rs:5719-5752 |
| getRarByteArrayContent 实现（批 6b/G-05） | rust/legado-js/src/host_api/quickjs_impl.rs:5802-5825 |
| 来源解析（URL/路径/hex） | rust/legado-js/src/host_api/quickjs_impl.rs:5839-5873 |
| rars 选型与配置 | rust/legado-book/Cargo.toml:41-50 |
| rars 参照实现（限额/错误映射/分卷/规划） | rust/legado-book/src/archive.rs:601-625 / 627-652 / 655-672 / 695-763 / 399-514 |
| Kotlin 原版 RAR API | app/src/main/java/io/legado/app/help/JsExtensions.kt:947-1022 |
| build-android armv7 预跳过 | rust/scripts/build-android.ps1:19-26（回退 :254-265，.meta :296-311） |
| release 工作流 armv7 无 quickjs | .github/workflows/flutter-release.yml:67-74 |
| CI release 校验仅告警 | .github/workflows/flutter-ci.yml:80-85 |
| P2-24/P2-25 裁决记录 | docs/REFACTORING_ACTIVE_PLAN.md:497-502（:501 警告）、:1247 |
| 根因正本（§7.2） | docs/过期文档/SEARCH_PARITY_REMEDIATION_PLAN_20260828.md:202-209 |
| 错误原文摘录（多批次） | docs/DEVICE_ACCEPTANCE_20261027_16X.md:258；BATCH37:240-246；BATCH9B1:245-249 等 |
| 精确机制+无新版核实 | docs/SCREEN_1TO1_PARITY_LEDGER_20260914.md:441 |
| rquickjs-sys 0.9 旧说法（存疑） | docs/过期文档/REFACTOR_DEFECT_AUDIT_20260828.md:225；REFACTOR_CONSOLIDATED_AUDIT_20260903.md:38；REFACTOR_DEFECT_AUDIT_V2_20260902.md:33 |
| 步骤 4 授权 | docs/REFACTORING_NEXT_BATCHES_20261226.md:193（门禁 :174，每批义务 :23） |
| rar/nom 机制（registry 实测） | rar-0.4.0/src/extra_block.rs:30-32；nom-7.1.3/src/traits.rs:1268-1274 |
| rquickjs-sys 绑定缺失/构建逻辑（registry 实测） | rquickjs-sys-0.15.0/src/bindings/（无 armv7-linux-androideabi.rs）；build.rs:293-299 / 311-348 / 350-423 |
| quickjs-ng 原子操作（registry 实测） | rquickjs-sys-0.15.0/quickjs/quickjs.c:76-78、:63086-63230 |
| rars API/32 位回退（registry 实测） | rars-0.13.6/src/lib.rs:1290 / 1347-1356 / 1621-1713 / 2141-2263；src/atomic64.rs |
| 当前三 ABI 产物实测 | flutter_legado/android/app/src/main/jniLibs/*\/liblegado_ffi.so(.meta)（2026-12-26 22:31-22:32） |

registry 完整路径前缀：`C:\Users\admin\.cargo\registry\src\index.crates.io-1949cf8c6b5b557f\`。

## 附录 B：调研方法与限制声明

- 本次调研为只读：未修改仓库任何文件、未 git commit、未运行任何构建/测试命令；所有命令均为方案描述。
- 中文文档检索采用 Python 脚本（`C:\Users\admin\AppData\Local\Temp\legado_armv7_survey\scan_docs.py`，临时目录，非仓库文件）以 `python -X utf8` 运行，规避 Git Bash 中文乱码。
- 第三方 crate 结论均以本机 cargo registry 已下载源码为准（rar 0.4.0 / rars 0.13.6 / nom 7.1.3 / rquickjs-sys 0.15.0）；crates.io 版本历史经 API 核实。
- 「已确认事实」与「推测/待验证」在各节内明确标注；历史原始构建日志文件未入库，错误原文以仓内验收文档摘录为最接近记录。

只读调研子代理 ｜ 2026-12-26