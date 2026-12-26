# 第二梯队调研：恢复 zip 备份时跳过的 5 个设置文件（G-12 / SUG-12）

- 调研日期：2026-12-27 ｜ 编写：调研子代理（只读调研，未修改任何源码）
- 三个代码根（下文相对路径均相对于对应根）：
  - **我方**：`D:\OH-WorkSpace\LegadoTeam\legado`（Rust 在 `rust/`，界面在 `flutter_legado/lib/`，文档在 `docs/`）
  - **原版**（语义基准）：`D:\OH-WorkSpace\LegadoTeam\legado-upstream`（下称 upstream，Kotlin 路径前缀 `app/src/main/java/io/legado/app/` 简写为 `…/`）
  - **参考版**（用户可见行为基准，HapeLee legado-with-MD3）：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（下称 ref，同前缀简写）
- 调研方式：只读阅读三仓源码与 docs/ 文档；未运行构建/测试命令。文中「已确认」均附 file:line；推断与未核实项单独标注。

---

## 一、结论摘要

1. **审核出处已定位**：2026-12-26 审核报告的缺口编号 **G-12**（P2），总报告 `docs/AUDIT_20261226_SUMMARY.md:62`（P2-7 行），分报告 `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:191`（详述）、`:251`（缺口表）、`:292`（静默面登记 S-10）、`:434-437`（建议 SUG-12）。5 个文件为 **`readConfig.json`、`shareReadConfig.json`、`themeConfig.json`、`config.xml`、`videoConfig.xml`**。计划文档 `docs/REFACTORING_NEXT_BATCHES_20261226.md:247` 把「zip 备份恢复不再跳过 5 个设置文件」列为第二梯队最先做。
2. **我方现状（已确认）**：Rust 侧 `rust/legado-ffi/src/api/backup_api.rs:1741-1747` 的 `ZIP_UNMAPPED_FILES` 常量列出这 5 个文件；zip 恢复入口 `restore_from_zip`（`:2660-2687`）在 `:2667` 调用 `report_unmapped_zip_entries`（`:3210-3226`），对每个命中文件**只记一条 `log::warn!` 后跳过**，不落任何存储。代码注释登记的原因是「我方没有等价的阅读主题配置面」（`:114-116`），且 `config.xml` 内 `webDavPassword` 虽同密钥加密但「本实现跳过整个偏好快照」（`:112`）。**用户界面完全无感知**：恢复结果结构 `RestoreStats`（`:815-825`）没有 warnings/设置类字段，Dart 侧 `RestoreSummary` 只建模 `skippedServerConfigs`，zip 恢复成功时 UI 提示「恢复成功」。
3. **JSON 备份（非 zip）时这 5 个文件不会恢复，因为它们根本不存在于我方 JSON 格式中**：我方 `BackupData`（v7，`backup_api.rs:291-490`）没有任何设置段；我方设置走 Dart 注入的 `appPrefs` 段（SharedPreferences 快照），且**仅对非 zip 容器**在恢复前回填（`flutter_legado/lib/src/services/webdav_restore_service.dart:398-403` 的 `if (!isZip)`）。因此：恢复我方 JSON 备份→我方自己的设置经 `appPrefs` 往返（受恢复忽略与设备级排除键过滤）；恢复原版/参考版 zip→5 个文件被 Rust 跳过、Dart 又不做偏好回填→**对方 App 的阅读/主题/视频设置与 WebDAV 密码偏好全部丢失，且 UI 仍报「恢复成功」**。
4. **原版与参考版都完整恢复这些设置**，但做法不同（详见第六节差异表）：原版按「文件级拷贝 + 各自 init」恢复 readConfig/shareReadConfig/themeConfig，config.xml/videoConfig.xml 按 SharedPreferences 快照逐键回写；参考版同样文件级恢复，但 config.xml 是自己手工拼的 XML（DataStore 设置面），恢复时经 `normalizeConfigMap` 纯函数规整后批量写入。**参考版没有 videoConfig.xml**（参考版无视频播放设置面，全仓 grep `VIDEO_PREF_NAME`/`VideoPlay` 零命中）。
5. **实施方案需要用户裁决**（审核 SUG-12 原文明确「建议用户裁决『映射』还是『显式提示不支持』」，`AUDIT_20261226_RUST_CORE_COVERAGE.md:437`）。本报告给出三条路线对比与推荐：推荐「**Dart 侧分阶段映射 + 恢复结果可读提示**」（路线 A1，见第七节），并列出 4 个裁决点、契约改动位置与测试清单。
6. **主要风险**：`config.xml` 含原机 WebDAV 账号/密码（AES 加密）与大量设备级键，直接全量回写会覆盖本机不该被覆盖的内容（WebDAV 同步配置、应用锁、设备名、备份路径等）；`readConfig.json` 原版 Config 约百字段而我方阅读主题模型仅 16 字段，映射必有损；原版背景图路径在 zip 内无对应文件，只能丢弃。必须采用**白名单映射 + 设备级键排除**，不能照搬原版「全量快照回写」。

---

## 二、审核报告出处（任务 1）

| 出处 | 内容 |
|---|---|
| `docs/AUDIT_20261226_SUMMARY.md:62` | P2-7 行：「…zip 恢复跳过 5 个设置文件…」，指向线2 §P2 |
| `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:52` | 域7（备份恢复/Web 服务）表格行，列 G-12 |
| `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:191` | **G-12 详述**：5 个文件名 + 代码位置 `backup_api.rs:114-116,1738-1746` + 「只记 warn」+ 影响（不还原阅读/主题设置与 `webDavPassword` 偏好；我方自有 JSON 格式亦未定义设置段，文档登记「无等价工作面」） |
| `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:251` | P2 缺口表 G-12 行（含 `ZIP_ENCRYPTED_FILES:1735`、`webDavPassword` 在 config.xml 的说明） |
| `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:292` | 静默面登记 S-10：「`ZIP_UNMAPPED_FILES` 5 设置文件只 warn｜跳过不落库｜明确登记（G-12）；不静默（warn 日志）」 |
| `docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:434-437` | **SUG-12 建议**（方向/原因/契约裁决，详见第七节引用） |
| `docs/REFACTORING_NEXT_BATCHES_20261226.md:247` | 第二梯队：「zip 备份恢复不再跳过 5 个设置文件（**建议在第二梯队中最先做**，它会让恢复备份后的设置丢失）」 |

**5 个文件清单**（`backup_api.rs:1741-1747` 与审核报告一致）：

1. `readConfig.json` —— 原版阅读界面配置（`ReadBookConfig.configList`，多份命名阅读样式）
2. `shareReadConfig.json` —— 原版分享布局用的共享阅读配置（`ReadBookConfig.shareConfig`）
3. `themeConfig.json` —— 原版 App 主题配置（`ThemeConfig.configList`，自定义主题列表）
4. `config.xml` —— 原版 SharedPreferences 全量快照（含 `webDavPassword`，用备份密码 AES 加密）
5. `videoConfig.xml` —— 原版视频播放设置快照（`video_config` 偏好文件）

注：`coverRule.json` 曾同列「未映射」，批43 已移入数据映射（`backup_api.rs:1739-1740` 注释、`docs/API_CONTRACT.md:31` 变更日志），现不在跳过名单内。

---

## 三、我方现状（任务 2）

### 3.1 Rust 侧：zip 备份与恢复实现、跳过逻辑与原因

文件：`rust/legado-ffi/src/api/backup_api.rs`（约 11720 行，审核报告 `:52` 行登记）

- **恢复入口**：`backup_restore(path)`（`:1388`）/ `backup_restore_with_password(path, password)`（`:1414`）。按文件魔数分流：`PK\x03\x04`/`PK\x05\x06` 走 zip 分支 `restore_from_zip`（`:2660`），其余走单文件 JSON。
- **zip 数据白名单**：`ZIP_DATA_FILES: [&str; 24]`（`:1699`）——只映射业务数据文件（bookshelf/bookSource/…/coverRule.json 等）。
- **加密前置校验候选**：`ZIP_ENCRYPTED_FILES: [&str; 3] = ["servers.json", "cookies.json", "runtimeSourceCache.json"]`（`:1735`）。**`config.xml` 不在其中**——即便要恢复其中的 `webDavPassword`，现有探测/密码框流程不会因它触发（见第八节风险 3）。
- **跳过名单**：`ZIP_UNMAPPED_FILES: [&str; 5]`（`:1741-1747`）= 上述 5 个文件。
- **跳过行为**：`restore_from_zip` 在 `:2667` 调 `report_unmapped_zip_entries(&archive)`（返回值仅供测试断言）；该函数（`:3210-3226`）对包内每个命中文件执行 `log::warn!("备份包含 {name}，当前版本无对应配置面（已跳过）")`，**不写任何存储、不进恢复统计**。`backup_data_from_zip`（`:3232` 起）只读 `ZIP_DATA_FILES` 命中内容，5 个设置文件的内容从不被解析。
- **登记的原因**（模块注释）：
  - `:114-116`「未映射项（本批登记，不静默）：`readConfig.json` / `shareReadConfig.json` / `themeConfig.json` / `config.xml` / `videoConfig.xml` 只记 warn 日志后跳过——**我方没有等价的阅读主题配置面**」；
  - `:112`「`config.xml` 内的 `webDavPassword` 同密钥加密（**本实现跳过整个偏好快照**，见下）」；
  - `:134-137` P2-10 登记「部分恢复对用户不可见：条目级跳过只写日志，FFI `RestoreStats` 无 warnings 字段。后续立项在统计结构增加 `warnings`（需同步 FFI 契约）」。
- **恢复统计**：`RestoreStats`（`:815-825`）仅 7 个字段：`books/bookmarks/replaceRules/bookSources/rssSources/readRecords/skippedServerConfigs`。无设置类跳过计数。
- **既有测试佐证跳过是「有意登记」**：上游 zip 恢复回归用例在包内放了 `("readConfig.json", b"[]")`、`("themeConfig.json", b"[]")`、`("config.xml", b"<map />")`，注释「配置快照存在但跳过（登记），验证不中断恢复」（`:7644-7646` 附近）。

### 3.2 Flutter 侧：备份与恢复页面、恢复链

- **入口**：设置主页「备份恢复」→ `AppRoutes.webdavSettings`（`flutter_legado/lib/src/screens/settings_home_screen.dart:96-101`）。
- **恢复选项界面**：恢复行点按弹四项 Sheet——本地恢复/网络恢复/本地最新/远端最新（`flutter_legado/lib/src/screens/webdav_settings_screen.dart:653-677`；Sheet 定义 `flutter_legado/lib/src/widgets/backup_restore_option_sheet.dart:106-141`）。长按恢复行直接走本地文件选择器。
- **本地恢复链**：`_doRestoreFromLocal`（`webdav_settings_screen.dart:679-703`）——文件选择器放开 `['json','zip']`；`:688-690` 注释「原版 zip 内的偏好快照 config.xml 与媒体目录不恢复（见 webdav 恢复登记项）」（**注：媒体目录自批41 起已恢复，此注释半过时**，见 `backup_api.rs:1749-1757` 与 `docs/API_CONTRACT.md:963`）。`_restoreLocalBackup`（`:705-790`）：魔数判定容器 → zip 时若用户配置了恢复忽略项则提示「zip 备份暂不支持忽略项过滤（将按备份内容恢复）」（`:716-724`，文案 `flutter_legado/lib/src/l10n/app_strings.dart:1326`）→ 覆盖确认 → `backupInspect` 探测密码 → 需要时弹密码框（`:1828` 起 `_BackupPasswordDialog`）→ `_performLocalRestore`。
- **恢复服务**：`flutter_legado/lib/src/services/webdav_restore_service.dart:363-437` `restoreBackupFile`：
  - `:376-378` zip 容器 → `accountSource = WebDavBackupAccountSource.none`（不做账号回读）；
  - `:390-393` 「本地书籍」预过滤仅非 zip；
  - `:398-403` **`if (!isZip)` 才调 `RestoreIgnorePrefs.applyAppPrefsFromBackupFile`** —— zip 容器不做任何偏好回填（注释：「zip 容器**不做** JSON 偏好/账号回读」，`:352-354`）；
  - `:404` `summary = await _api.restore(pathToRestore, password: password)` → Rust。
- **结果提示**：`_showRestoreOutcome`（`webdav_settings_screen.dart:1198-1206`）——`skippedServerConfigs > 0` 时提示「部分配置未恢复」，否则提示「恢复成功」（`app_strings.dart:378`、`:1333`）。**5 个设置文件被跳过一事 UI 完全不可见**（只有 Rust 日志 warn）。
- **数据层/桥接**：`flutter_legado/lib/src/services/rust_api_reader_data.part.dart:579-594`（`backup`，**当前创建侧不传密码**，`flutter_legado/lib/src/services/local_backup_service.dart:140` 调 `api.backup(dirPath)`）、`:607-620`（`restore`）、`:627-636`（`backupInspect`）；FFI 桥 `flutter_legado/lib/src/bridge/ffi/ffi.dart:2344-2346`（`backupCreate`）、`:2361-2365`（`backupRestore`）、`:2371-2372`（`backupInspect`）。
- **备份侧 appPrefs 注入**（我方 JSON 备份的设置往返面）：`local_backup_service.dart:142-145` 备份成功后调 `RestoreIgnorePrefs.injectAppPrefsIntoBackupFile`；实现见 `flutter_legado/lib/src/services/restore_ignore_prefs.dart:14`（`kBackupAppPrefsKey = 'appPrefs'`）、`:577-590`（注入，按 backupIgnore 过滤）、`:595-632`（恢复应用，按 restoreIgnore 过滤）。
- **设备级排除键**：`restore_ignore_prefs.dart:24-75` `alwaysIgnoreKeys`（`webServiceWakeLock`、`defaultBookTreeUri`、`bitmapCacheSize`、`coverDefaultAlbumId(Dark)`、`backupPath`、`app_backup_path`、`webDavDeviceName`、`jsSourceApiToken`、`launcherIcon`、`readAloudWakeLock`、`audioPlayWakeLock`、`localPassword`、`sync_webdav_password`、`restoreIgnore`、`backupIgnore`、`lastBackup`、`lastSeenRemoteBackupMtime`、`lastCheckUpdate`、`appFontPath`、`privateEnabled`）——**这是我方已有的「设备级/秘密键不得随备份往返」清单，config.xml 映射必须复用同一口径**。

### 3.3 恢复 JSON 备份（非 zip）时这 5 个文件是否会恢复

**不会，也无需**——这 5 个文件是原版/参考版 zip 格式特有的产物，我方 JSON 备份格式（`BackupData` v7，`backup_api.rs:291-490`）**从不写出这 5 个文件，也没有任何设置段**（审核 G-12 亦登记「我方自有 JSON 格式亦未定义设置段」，`AUDIT_20261226_RUST_CORE_COVERAGE.md:191`）。我方设置的往返靠 `appPrefs` 段（Dart 注入的 SharedPreferences 快照）：恢复我方 JSON 备份时 `applyAppPrefsFromBackupFile` 会回填（`webdav_restore_service.dart:398-403`），受恢复忽略 8 项（`flutter_legado/lib/src/services/settings_service.dart:1132-1142`：readConfig/themeMode/themeConfig/coverConfig/bookshelfLayout/showRss/threadCount/localBook）与 `alwaysIgnoreKeys` 过滤。即：**JSON→JSON 我方设置可迁移；原版/参考版 zip→我方时设置全丢**（这就是 G-12 的用户影响）。

### 3.4 我方设置存储面（zip 设置映射的目标面，均已确认）

| 原版文件内容 | 我方对应面 | 出处 |
|---|---|---|
| readConfig.json（阅读样式列表） | 阅读主题库 `reader_theme_list`/`reader_theme_current_id`/`themeGridColumns`/`reader_builtin_theme_overrides`（prefs）+ 散点阅读 prefs（`reader_font_size` 等 30+ 键）+ 部分 Rust caches `config:` 键（如 `config:maxLengthWithNoToc`，prefs 镜像 + Rust 真源双写） | `flutter_legado/lib/src/services/reader_theme_service.dart:28-45`；`flutter_legado/lib/src/services/settings_service.dart:12-13`；`flutter_legado/lib/src/screens/read_config_screen.dart:356-371` |
| shareReadConfig.json（分享布局配置） | 仅 `shareLayout` 一个 prefs 键（部分对应） | `flutter_legado/lib/src/services/restore_ignore_prefs.dart:112`（readPrefKeys 含 `shareLayout`） |
| themeConfig.json（App 主题列表） | `themeConfigList` prefs 键；条目字段 `name/isNight/paletteId/primary/accent/background/bottomBackground/primaryText/secondaryText/colors(12 槽)/bgImage/bgImageNight` | `flutter_legado/lib/src/screens/theme_config_screen.dart:1798`、`:2302-2329` |
| config.xml（prefs 全量快照） | SharedPreferences（相当多键名与原版逐字对齐，批1a/批3a 等注释可证）+ WebDAV 同步服务器在 **servers 表 id=-1 行**（批18a 迁移；旧 `sync_webdav_*` prefs 仅一次性迁移来源）+ Rust caches `config:` 键 | `flutter_legado/lib/src/services/webdav_server_service.dart:80-127`；`flutter_legado/lib/src/services/settings_service.dart:556-571` |
| videoConfig.xml（视频播放设置） | `videoPlay.autoPlay/startFull/longPressSpeed/fullBottomProgressBar/defaultFloatWindow` 5 个 prefs 键（语义与原版一一对应） | `flutter_legado/lib/src/widgets/video_settings_dialog.dart:9-14` |

另：Dart 已有 `archive: ^4.0.9` 依赖（`flutter_legado/pubspec.yaml:40`），但 lib/ 内目前无使用先例（grep `package:archive` 零命中）——若走 Dart 侧解 zip 路线属新用法。

---

## 四、原版（legado-upstream）的做法（任务 3a）

### 4.1 备份侧：`…/help/storage/Backup.kt`

- `selectedBackupFileNames`（`:51` 起）：`settingContentKey`（"backupSettings"，`BackupConfig.kt:36`）开启时，把 5 个文件全部加入 zip（`:86-96`：`ReadBookConfig.configFileName`、`shareConfigFileName`、`ThemeConfig.configFileName`、`config.xml`、`videoConfig.xml`）。
- 快照采集：`readConfigSnapshot = ReadBookConfig.configList.map { it.copy() }`、`shareReadConfigSnapshot = ReadBookConfig.shareConfig.copy()`（`:249-250`）；背景图路径按 bgType==2 收集进 `bg/` 媒体目录（`:251-259`）。
- 写出：`readConfig.json`/`shareReadConfig.json`/`themeConfig.json` 均 GSON 明文（`:329-341`）。
- `config.xml`（`:354-381`）：`writePreferenceSnapshot(appCtx, backupPath, "config")` —— **defaultSharedPreferences 全量快照**，逐键经 `BackupConfig.keyIsNotIgnore(key)` 过滤（`:363-366`），另排除局域网传输键 `lanTransferIgnoredPrefKeys`（`:99-105`）；**`webDavPassword` 用备份密码 AES 加密后写入**（`:361-368`，`BackupAES(password)`，`BackupAES.kt:6-8`：密钥 = MD5(password) 前 16 ASCII 字符）。快照 XML 机制见 `…/help/storage/PreferenceSnapshot.kt:9-52`（借 Android SharedPreferences XML 落盘/读回）。
- `videoConfig.xml`（`:383-397`）：`VIDEO_PREF_NAME`（"video_config"，`…/model/VideoPlay.kt:62`）偏好文件全量快照，**无忽略过滤**。
- 封面字体 `coverFont.ttf` 同属设置组（`:400-409`）。

### 4.2 恢复侧：`…/help/storage/Restore.kt`

- 备份密码：`val password = LocalConfig.password`（`:226`；存于 "local" 偏好文件，`…/help/config/LocalConfig.kt:22-28`，由设置页「本地密码」项输入，`…/ui/config/BackupConfigFragment.kt:275`、`:324-328`）。
- 快照读回：`restoredPreferences = readPreferenceSnapshot(appCtx, path, "config")`、`restoredVideoPreferences = readPreferenceSnapshot(appCtx, path, "videoConfig")`（`:229-230`）。
- **themeConfig.json**（`:426-434`）：存在即删本机 `ThemeConfig.configFilePath` → 拷贝备份文件 → `ThemeConfig.upConfig()`。**无 ignoreThemeConfig 门控**（忽略开关只作用于 prefs 键过滤）。
- **coverRule.json**（`:435-442`）：存在即 `BookCover.saveCoverRule(json)`（我方批43 已对齐映射，不在本任务范围）。
- **readConfig.json / shareReadConfig.json**（`:443-462`）：`!BackupConfig.ignoreReadConfig` 门控；各自「删本机文件 → 拷贝 → `ReadBookConfig.initConfigs()` / `initShareConfig(normalizeUnderline = false)`」。shareConfig 特意延后归一化下划线，避免旧机选中样式覆盖所有样式的下划线设置（`:456-459` 注释）。
- **config.xml**（`:469-582`）：逐键回写 defaultSharedPreferences，`keyIsNotIgnore` 过滤（`:473-475`）；特例：`readRecordSort` clamp 0..2、`readRecordCover(Dark)` 路径 remap、`coverFont` 从 zip 内 `coverFont.ttf` 安装字体、**`webDavPassword` AES 解密（解密失败且本机密码为空时写入原文，`:499-509`）**、`showBookshelfReadProgress→bookshelfReadProgressMode` 旧键归一（`:528-542`）、一批缺键默认值补写（`autoBackup=true` 等，`:563-580`）。
- **videoConfig.xml**（`:583-602`）：逐键回写 `VIDEO_PREF_NAME` 偏好，**无过滤、全键写入**。
- 收尾（`:601-613`）：把 `comicStyleSelect/readStyleSelect/shareLayout/hideStatusBar/hideNavigationBar/autoReadSpeed` 重读进 `ReadBookConfig`；`!ignoreReadConfig` 时 `normalizeUnderlineConfigAfterRestore()`。

### 4.3 恢复时用户可选项（原版 UI）

`…/ui/config/BackupConfigFragment.kt`：

- 恢复入口（`:597-607`）：WebDAV 恢复出错 → 弹对话框提示「将从本地备份恢复」。
- `showRestoreDialog`（`:624-646`）：从 WebDAV 远端文件列表选择要恢复的备份。
- `restoreFromLocal`（`:664-666`）：系统文件选择器选本地备份。
- **恢复忽略项**（`:500-513` `backupIgnore()`）：多选对话框，键为 `BackupConfig.ignoreKeys`（`BackupConfig.kt:76-88`，10 项：readConfig/themeMode/themeConfig/coverConfig/bookshelfLayout/showRss/threadCount/localBook/cookie/runtimeSourceCache）——**用户可勾选「恢复时不覆盖本机哪些设置」**。
- 备份内容开关（`:515-527` `backupContent()`）：`contentKeys`（`:45` 起）含 settingContentKey——用户可勾选备份是否包含设置类文件。
- 备份密码（`:275`、`:324-328`）：设置页「本地密码」项弹输入框，写 `LocalConfig.password`；恢复时静默使用（**不在恢复时向用户要密码**）。
- 自动忽略键（设备级，不经用户）：`ignorePrefKeys`（`BackupConfig.kt:104-118`：defaultCover(Dark)/backupPath/defaultBookTreeUri/webDavDeviceName/webDavBookAutoRestore/jsSourceApiToken/launcherIcon/bitmapCacheSize/三个 WakeLock）。

---

## 五、参考版（legado-with-MD3）的做法（任务 3b）

### 5.1 备份侧：`…/help/storage/Backup.kt`

- `backupFileNames`（`:67` 起，`:80-99`）：固定包含 `readConfig.json`、`shareReadConfig.json`、`themeConfig.json`（`ThemeConfigStore`）、`coverRule.json`（`BookCover`）、`config.xml`。**没有 videoConfig.xml**——参考版无视频播放设置面（全仓 grep `VIDEO_PREF_NAME`/`VideoPlay`/`videoPlay` 零命中，已确认）。
- readConfig/shareReadConfig 导出（`:231-239`）：`!BackupConfig.backupIgnoreReadConfig` 门控；`ReadStyleGateway.exportConfigsJson()/exportShareConfigJson()`（`…/data/repository/ReadBookStyleConfigRepository.kt:305-307`，GSON Config 快照，格式与原版同源）。
- themeConfig.json 导出（`:241-247`）：`!backupIgnoreThemeConfig` 门控。
- config.xml（`:258-306`）：**手工拼 XML**（非 SharedPreferences 机制）——源是 `AppConfigStore.preferences`（DataStore 设置面，`:258-259`）；先做旧键迁移补写（`saveTabPosition→bookshelfSelectedGroupId` `:261-264`、`showBrightnessView→readBrightnessMode` `:266-270`、`brightnessVwPos→readBrightnessControlPosition` `:272-276`）；逐键 `keyIsNotIgnore(key, true)` + `alwaysIgnoredPreferenceKeys` 过滤（`:288-291`）；**`webDavPassword` AES 加密**（`:291-293`）。
- `alwaysIgnoredPreferenceKeys`（`…/help/storage/BackupConfig.kt:11-32`）：defaultCover(Dark)/backupPath/defaultBookTreeUri/webDavDeviceName/launcherIcon/bitmapCacheSize/三个 WakeLock + **`LocalPreferencesKeys.PASSWORD`（备份密码自身）**/MIGRATED_TO_SETTINGS + **私密内容派生凭据**（PRIVATE_PASSWORD_SALT/VERIFIER/BIOMETRIC_ENABLED/ENVELOPE/IV，注释明言「换了设备 Keystore 密钥并不通用，导出只会得到假状态」）。

### 5.2 恢复侧：`…/help/storage/Restore.kt`

- 密码：`val aes = BackupAES()`（`:129`；`BackupAES.kt:6-9` 取 `LocalConfig.password ?: ""`——参考版把备份密码与「应用访问密码」合一，onboarding 设置，`…/feature/onboarding/OnboardingViewModel.kt:87`；**恢复时不向用户要密码**）。
- **themeConfig.json**（`:327-336`）：`!BackupConfig.ignoreThemeConfig` 门控（**与原版不同：有门控**）→ `FileUtils.copyFileAtomic` → `ThemeConfigStore.upConfig()`。
- **coverRule.json**（`:337-344`）：`it.exists() && !ignoreCoverConfig` → `BookCover.saveCoverRule(json)`。
- **readConfig.json / shareReadConfig.json**（`:345-375`）：`!ignoreReadConfig` 门控 → 两文件各自 `copyFileAtomic` → **两文件都落地后整体重读**：`ReadStyleGateway.refresh()`（重建 Compose state）+ `ReadConfigUpdateBus.post(UpdateBackground/UpdateStyle/ReloadContent/RebuildWholeBookPageIndex)`（阅读器开着时渲染层快照与已排版内容跟着刷新、整本重建分页索引；`:361-374` 注释解释分开重读会让 shareConfig 兜底取到旧列表）。
- **config.xml**（`:377-388`）：`readXmlToMap`（XmlPullParser 手工解析，`:535-563`）→ `applyConfigMap`（`:521-534`）→ `normalizeConfigMap`（`…/help/storage/RestoreConfigNormalizer.kt:12-56`，纯函数）：`keyIsNotIgnore` 过滤；**`webDavPassword` AES 解密，解密失败时「本地无密码则保留原文，否则丢弃」**（`:23-28`）；Double→Float；旧亮度键补写 → `AppConfigStore.putAll(finalMap)` + `SettingsWriter.awaitPendingWrites()`（单次原子落盘，恢复完成提示前持久化）。
- **无 videoConfig.xml 处理**（与备份侧对应）。

### 5.3 恢复时用户可选项（参考版 UI）

- `…/ui/config/backupConfig/BackupRestoreOptionSheets.kt:48-69` `RestoreOptionSheet`：**两项**——「从本地恢复」/「从网络恢复」（比原版少「本地最新/远端最新」快捷；我方为四项，`backup_restore_option_sheet.dart:106-141`）。
- `…/ui/config/backupConfig/BackupConfigContract.kt:33-34`：`RestoreFiles`（远端备份文件列表 Sheet）、`IgnoreRestoreItems`（恢复忽略项 Sheet）；`:45-46`：`ConfirmLocalRestoreFallback`（网络恢复失败 → 询问改本地恢复）、`Loading` 对话框。
- `…/ui/config/backupConfig/BackupConfigViewModel.kt:295-350`：`requestLocalRestore`→文件选择器；`restoreNetwork`→远端列表；成功 toast「恢复成功」（`:355-357`），失败 toast（`:360-366`）。
- 恢复忽略项配置独立持久化（`BackupConfig.kt:34-58`：`restoreIgnore.json`/`backupIgnore.json`/`dbIgnore.json` 三个文件）；忽略键分支 `keyIsNotIgnore(key, isBackup)`（`:413-437`，备份/恢复两套开关独立）。
- **恢复过程不弹任何「设置是否迁移」选择**；密码不在恢复界面出现。

---

## 六、差异逐条列出（任务 4）

### 6.1 按文件对比（恢复 zip 时）

| 文件 | 原版 upstream | 参考版 legado-with-MD3 | 我方现状 |
|---|---|---|---|
| readConfig.json | ignoreReadConfig 门控；文件级「删本机→拷贝→initConfigs」（Restore.kt:443-452） | ignoreReadConfig 门控；文件级拷贝 + gateway refresh + 配置总线通知阅读器重排（Restore.kt:345-360） | **跳过**（warn，backup_api.rs:3219-3221）；我方无文件级等价面（阅读设置散在 prefs + Rust config: 键 + 主题库） |
| shareReadConfig.json | 同上，`initShareConfig(normalizeUnderline=false)` 延后归一（Restore.kt:454-461） | 同上，与 readConfig 一起落地后整体重读（Restore.kt:353-374 注释） | **跳过**；我方仅 `shareLayout` 一个 prefs 键部分对应 |
| themeConfig.json | **无门控**，存在即文件级恢复 + upConfig（Restore.kt:426-434） | **ignoreThemeConfig 门控**，copyFileAtomic + upConfig（Restore.kt:327-336） | **跳过**；我方对应面是 `themeConfigList` prefs（字段名不同：`name/isNight/primary/…` vs 原版 `themeName/isNightTheme/primaryColor/…`） |
| config.xml | prefs 全量快照逐键回写 defaultSharedPreferences；keyIsNotIgnore 过滤；webDavPassword 解密失败且本机空→写原文（Restore.kt:469-582） | 手工 XML → normalizeConfigMap → AppConfigStore.putAll；webDavPassword 解密失败且本机无密码→保留原文（Restore.kt:377-388、RestoreConfigNormalizer.kt:23-28） | **整份快照跳过**（backup_api.rs:112 注释「本实现跳过整个偏好快照」）；webDavPassword 不迁移（audit :251 确认） |
| videoConfig.xml | video_config prefs 快照逐键回写，**无过滤**（Restore.kt:583-602） | **不存在此文件**（参考版无视频设置面） | **跳过**；我方对应面 `videoPlay.*` 5 键语义一一对应 |

### 6.2 全局差异

1. **设置恢复的门控**：原版/参考版都用「恢复忽略项」开关（readConfig/themeConfig/coverConfig 等）门控设置迁移；我方 zip 恢复**明确不支持忽略项过滤**并提示用户（webdav_settings_screen.dart:716-724，app_strings.dart:1326）——若实现设置映射，需裁决是否接入忽略门控（否则与现有提示矛盾）。
2. **备份密码交互**：原版在设置页预设备份密码（BackupConfigFragment.kt:324-328）、参考版在 onboarding 设置（OnboardingViewModel.kt:87），两者恢复时都**静默使用**；我方在恢复时按探测结果**弹框现输**（批17b，webdav_settings_screen.dart:1828 起），且探测候选只含 3 个加密数据文件（backup_api.rs:1735），**config.xml 不在其中**。
3. **用户可见结果**：原版/参考版恢复设置后 toast「恢复成功」且设置确实迁移；我方 zip 恢复设置静默丢失、UI 仍报「恢复成功」（仅 Rust 日志 warn）——这是 G-12 的核心体验落差（audit :436）。
4. **恢复选项界面**：原版＝WebDAV 文件列表对话框 + 本地文件选择器 + 恢复忽略多选；参考版＝本地/网络两项 Sheet + 忽略项 Sheet + 失败回退确认；我方＝四项 Sheet（本地/网络/本地最新/远端最新）+ 忽略项对话框 + 密码框。三者入口形态不同，但**都没有「是否迁移设置」的逐项选择**。
5. **config.xml 载体**：原版借 Android SharedPreferences XML 机制（PreferenceSnapshot.kt）；参考版自己拼/解析 XML（DataStore 源）。两者键集合都来自各自 prefs 面；我方 prefs 键名与原版**部分逐字对齐**（批1a/批3a 等注释），但存在同名不同义/旧键新键并存（如亮度键迁移，参考版 Backup.kt:266-276 有专门迁移逻辑）。
6. **videoConfig.xml 只有原版有**：恢复参考版 zip 时该文件恒缺失，映射实现必须容忍；恢复原版 zip 时才有。
7. **主题/阅读配置的文件级 vs 键级**：原版/参考版把 readConfig/themeConfig 当**不透明文件**整体拷贝（同构 App 之间迁移）；我方是 Flutter 异构实现（字段集、存储面都不同），**无法文件级照搬**，只能字段映射或放弃——这是「映射」路线工作量大头。

---

## 七、实施方案（任务 5）

### 7.0 前置：审核报告已明示需要用户裁决

SUG-12 原文（`docs/AUDIT_20261226_RUST_CORE_COVERAGE.md:434-437`）：

- 方向：「评估把 `readConfig.json`/`shareReadConfig.json`/`themeConfig.json`/`videoConfig.xml` 映射到 Flutter 的 prefs 键（Dart 侧消费）或 Rust `caches` 表 `config:` 键（需与 Flutter 设置存储对齐）；`config.xml` 的 `webDavPassword` 可解密并写回 WebDAV 服务器配置（如与现有 `servers[].config` 密码字段对齐）。若确认 Flutter/Rust 无等价配置面，则保留现状并在 `docs/API_CONTRACT.md` §2.11 明确『zip 恢复不迁移设置』并**在恢复结果里给出可读提示**（当前仅日志 warn，用户不知道设置没恢复）。」
- 契约/裁决：「若只补 UI 提示/恢复报告字段，需契约 §2.11 的 `RestoreStats`/返回 JSON 扩字段（契约先行）；若要映射设置，需 Flutter 轨与 Rust 轨契约对齐（跨轨）。**建议用户裁决『映射』还是『显式提示不支持』。**」

**裁决点汇总**（实施前需用户拍板）：

| # | 裁决点 | 选项 |
|---|---|---|
| Q1 | 总路线 | A：映射设置（分阶段）；B：仅显式提示「zip 恢复不迁移设置」；A+B（推荐：映射能做到的 + 对做不到的给提示） |
| Q2 | 实现位置 | A1：Dart 侧解 zip + 写 prefs（推荐）；A2：Rust 侧解析 + 新 FFI 通道传 Dart |
| Q3 | 恢复忽略项门控是否接入 zip 设置迁移 | 接入（与原版/参考版一致，但需改现有「zip 不支持忽略过滤」提示）；不接入（维持现状提示） |
| Q4 | config.xml 的 WebDAV 账号/密码映射到 servers id=-1 的覆盖策略 | 本机已配置则不覆盖并提示（推荐）；无条件覆盖（对齐原版 prefs 即权威语义）；完全跳过密码只映射非敏感键 |

### 7.1 路线对比

- **路线 A1（Dart 侧主实现，推荐）**：新增 Dart 服务，在 zip 恢复链里用 `archive` 包（pubspec.yaml:40 已有依赖）只读解出 5 个文件 → 字段映射 → 写 SharedPreferences / servers 表；Rust 侧不改数据流。先例：`appPrefs` 注入/回填本来就是纯 Dart 行为（restore_ignore_prefs.dart:577-632，契约 :914 也登记为「无新 FFI 签名」的 Dart 侧扩展）。优点：设置面全在 Dart（prefs/servers 表），零跨语言数据传输，契约改动最小；缺点：Dart 与 Rust 各有一套 zip 解析（5 个文件均为小文本，风险低；Dart 解析失败只提示不阻断恢复即可）。
- **路线 A2（Rust 侧解析）**：Rust 复用既有 zip 解析/限额/路径安全，把 5 个文件内容经**新 FFI 方法或 RestoreStats 扩字段**传给 Dart，由 Dart 写 prefs。缺点：契约改动大（方法计数或返回结构变化，跨轨对齐）；优点：解析安全口径单一。
- **路线 B（仅提示）**：不做映射，只把「跳过了哪些设置文件」变成用户可见（RestoreStats 加字段或 Dart 自查 zip）。工作量最小，但不满足计划文档「恢复备份后设置不丢失」的目标（REFACTORING_NEXT_BATCHES_20261226.md:247），只消除「静默」这一半问题。

### 7.2 要改的文件与函数、改动要点（按推荐路线 A1 + 分阶段映射）

**阶段 0（低风险先行）：videoConfig.xml → `videoPlay.*` 5 键**

- 新增 `flutter_legado/lib/src/services/zip_settings_migration.dart`（拟名）：
  - `extractZipSettings(String zipPath)`：用 `archive` 包只读解出 5 个目标条目（容忍缺失/损坏，单文件失败不影响其余）；
  - `migrateVideoConfig(...)`：原版键 `autoPlay/startFull/defaultFloatWindow/longPressSpeed/fullBottomProgressBar`（VideoPlay.kt:62-84）→ 我方键 `videoPlay.autoPlay/startFull/longPressSpeed/fullBottomProgressBar/defaultFloatWindow`（video_settings_dialog.dart:9-14）；类型校验（bool/int），缺失键不写（保留本机默认）。
- 接线点：`flutter_legado/lib/src/services/webdav_restore_service.dart` `restoreBackupFile` 的 `isZip` 分支（:398 附近），在 `_api.restore` **之前**执行（与 JSON 容器「先偏好后数据」顺序一致，:398-404）；密码经现有 `password` 参数透传（webdav_restore_service.dart:404 已有）。

**阶段 1：themeConfig.json → `themeConfigList`**

- 同文件新增 `migrateThemeConfig(...)`：原版条目 `{themeName,isNightTheme,primaryColor,accentColor,backgroundColor,bottomBackground,transparentNavBar,backgroundImgPath,backgroundImgBlur}`（ThemeConfig.kt:50 起 data class Config）→ 我方条目 `{name,isNight,primary,accent,bottomBackground,primaryText,secondaryText,colors,bgImage,bgImageNight}`（theme_config_screen.dart:2302-2329）。要点：颜色 `#RRGGBB`/`#AARRGGBB` 字符串 → int（我方主题色为 int 色值，转换需处理 alpha）；**`backgroundImgPath` 是原机绝对路径且 zip 内无该文件（zip 媒体只有 covers/bg/readRecordCovers，backup_api.rs:1749-1757）→ 背景图丢弃、置空串**；`primaryText/secondaryText/colors` 原版无对应 → 不写或按主色推导（裁决细节，建议不写）。追加而非清空本机列表（原版是删旧换新，我方主题列表还承载导入/导出与 12 色槽，建议合并去重按 name）。

**阶段 2：config.xml 白名单映射**

- 新增 `migrateConfigXml(...)`：解析 Android prefs XML（`<boolean/int/long/float/string>` 节点，参考版 readXmlToMap 的解析逻辑可借鉴，Restore.kt:535-563）。**白名单**只映射明确对齐且非设备级/非敏感的键（候选：readStyleSelect/comicStyleSelect/shareLayout/hideStatusBar/hideNavigationBar/autoReadSpeed 等我方 readPrefKeys 已对齐键，restore_ignore_prefs.dart:110 起）；**排除**复用 `RestoreIgnorePrefs.alwaysIgnoreKeys` 口径（restore_ignore_prefs.dart:24-75）并追加原版特有设备键（webDavDeviceName/jsSourceApiToken/launcherIcon/backupPath/defaultBookTreeUri/bitmapCacheSize/三 WakeLock——原版 ignorePrefKeys，BackupConfig.kt:104-118，与我方清单高度重合）。
- `webDavPassword`/`web_dav_url`/`web_dav_account`/`webDavDir`（原版 PreferKey.kt:104-107）→ 我方 servers 表 id=-1 行（webdav_server_service.dart:80-127 `loadSyncServer/saveSyncServer`）：按裁决点 Q4 的覆盖策略执行；密码解密用现有 `BackupCipher` 同口径算法（MD5 前 16 字符 AES-128-ECB，backup_api.rs:104-107 注释），**Dart 侧需自带同一实现或经 FFI 解密**（Rust 已有 `BackupCipher`，Dart 无——若不想在 Dart 重复实现密码学，可只经 FFI 复用：见 7.3 接口变化）。解密失败回退对齐原版（Restore.kt:499-509：失败且本机无密码→保留原文）或参考版（RestoreConfigNormalizer.kt:23-28：失败且本机无密码→保留原文，否则丢弃）——**两版语义一致**，可直接采用。

**阶段 3（工作量大头，可延后）：readConfig.json / shareReadConfig.json → 阅读主题库**

- 新增 `migrateReadConfig(...)`：原版 `ReadBookConfig.Config`（约百字段，ReadBookConfig.kt:907 起）→ 我方 `ReaderTheme`/`ReaderThemeStyle`（16 字段，reader_theme.dart:335 起、style :469 起）。仅映射可无损转换的核心字段（候选：name→主题名、textSize→fontSize、textColor/textAccentColor/bgStr→背景/文字色、textFont/titleFont→fontFamily/titleFont、letterSpacing→letterSpacing、paragraphSpacing→paragraphSpacing）；**转换公式逐项在实现期核实**（如原版 lineSpacingExtra Int 与我方 lineHeight 倍数的换算——未确认）；原版 bgType=2 背景图路径悬空→丢弃（我方阅读页无背景图能力，reader_theme.dart:14-17 已登记）；无对应字段（TTS 语音、翻页动画细节、下划线、EInk 等）→ 不映射并计入提示。写入 `reader_theme_list`（reader_theme_service.dart:28）+ 不动 `reader_theme_current_id`（避免抢占本机当前主题——裁决细节）。
- shareReadConfig.json：仅 `shareLayout` 键可对应（restore_ignore_prefs.dart:112），其余原版分享配置字段我方无面 → 跳过并提示。

**并行（与阶段无关，建议随阶段 0 一起落地）：用户可见提示**

- 恢复结果提示：迁移服务返回「已迁移/已跳过/无对应面」清单；`webdav_settings_screen.dart:1198-1206` `_showRestoreOutcome` 扩展为同时展示设置迁移摘要（现有 `restorePartialSkippedServerConfigs` 文案模式可复用，app_strings.dart:1333）；新增 l10n 文案（app_strings.dart）。
- 若 Q3 裁决接入忽略门控：设置迁移前读 `getRestoreIgnoreConfig()`（settings_service.dart:1155），readConfig/themeConfig/coverConfig 勾选项对应文件跳过；并修订 `webdavZipBypassUnsupported` 提示文案（app_strings.dart:1326）与 webdav_settings_screen.dart:716-724 逻辑。

**Rust 侧（最小改动）**

- `backup_api.rs:114-121` 模块注释与 `:1737-1740` 文档注释更新：说明设置类文件改由 Dart 侧迁移（若最终裁决为映射）；`ZIP_UNMAPPED_FILES`（:1741-1747）**保留**（Rust 仍不落库，warn 日志仍有价值）或改名以反映新分工。
- 若裁决需要 Rust 报告「包内存在哪些设置文件」给 Dart（避免 Dart 重复解 zip）：`RestoreStats`（:815-825）加法式扩字段（如 `skippedSettingsFiles: string[]`）——此时**必须契约先行**（见 7.3）。

### 7.3 Dart 与 Rust 接口变化 / `docs/API_CONTRACT.md` 需要改哪里

- **路线 A1 且提示由 Dart 自查 zip 产生**：**零 FFI 签名变化**（先例：appPrefs 注入，契约 :914「无新 FFI 签名」）。契约改动仅为**行为语义补记**：
  - `docs/API_CONTRACT.md:915`（§2.11 `restore` 行）：补记「zip 容器恢复时 Flutter 侧新增设置迁移步骤（5 文件→prefs/servers 表映射），语义对齐原版 Restore.kt/参考版；Rust 仍不落库」；
  - `docs/API_CONTRACT.md:961`（批9 补记「未恢复项（登记…）」段）：把 5 个设置文件从「无等价面（warn 跳过）」更新为新口径（映射范围 + 残余提示），并注明 coverRule.json 已由批43 移出；
  - `docs/API_CONTRACT.md:951`（批17c P2-3 补记「仍存差异：原版 `config.xml` 的 `webDavPassword` 本实现跳过整份偏好快照」）：按新裁决更新；
  - 文档头部变更日志表（:13-31 区域）加一行（契约先行惯例）。
- **若 RestoreStats 扩字段**（Rust 报告设置文件清单/迁移计数）：
  - `docs/API_CONTRACT.md:915` `restore` 行返回说明 + `:912-917` 方法表；§2.11 标题「4 个方法」不变（无新方法），但附录方法计数/§1.7 表如有引用需同步（惯例见 :25-31 变更日志写法）；
  - Rust：`backup_api.rs:815-825` `RestoreStats` 加 `#[serde(default)]` 字段 + `restore_from_zip`（:2660-2687）收集 + `restore_backup_data` 透传；FFI 桥重生成（`flutter_legado/lib/src/bridge/frb_generated.dart`）；Dart 模型 `flutter_legado/lib/src/models/restore_summary.dart` 扩字段（现仅建模 skippedServerConfigs，:17-27）。
- **若走 A2（Rust 解析传 Dart）**：新增 FFI 方法（如 `backupExtractSettings(path) → JSON`），§2.11 方法计数 4→5，契约、附录计数、frb 桥全动——**改动面最大，不推荐**。
- **密码学复用问题**（A1 下唯一可能的 Rust 接触点）：webDavPassword 解密算法（MD5 前 16 字符 AES-128-ECB/PKCS5 + Base64，backup_api.rs:104-107、契约 :941）目前只有 Rust `BackupCipher` 实现；Dart 侧要么重复实现（点语向：`flutter_legado` 是否已有 crypto 依赖——未确认，pubspec 需查），要么加一个最小 FFI「解密字符串」方法（契约变化）。**建议实现期先查 pubspec 再定**；也可先跳过 webDavPassword 映射（阶段 2 只做非敏感键），把密码映射留到第二批。

### 7.4 恢复时是否需要让用户做选择、界面是否需要变化

- 原版/参考版在恢复时**都没有**「是否迁移设置」的逐项选择（只有事前的忽略项开关，第四节 4.3/第五节 5.3）→ 我方也**不需要新增选择界面**即可对齐。
- 需要的界面变化（最小集）：
  1. 恢复结果提示扩展：`_showRestoreOutcome`（webdav_settings_screen.dart:1198-1206）增加设置迁移摘要（迁移了哪些类/哪些文件无对应面被跳过），文案新增（app_strings.dart）；
  2. 若 Q3=接入忽略门控：修订 zip 忽略 bypass 提示（webdav_settings_screen.dart:716-724、app_strings.dart:1326）；
  3. 若 Q4=「本机已配置 WebDAV 则不覆盖」：迁移时若发生跳过，并入上述提示。
- 无需新增页面/对话框（密码框沿用现有批17b 流程；注意现有探测候选不含 config.xml，若 webDavPassword 映射上线且原主设过密码，理论上会出现「探测不弹框→解密失败→按回退策略处理」的路径，见第八节风险 3）。

### 7.5 需要的测试用例

**Rust（若动 backup_api.rs）**

1. 既有上游 zip 恢复回归（backup_api.rs:7644-7646 已含 3 个设置文件空条目）扩展断言：5 文件存在时恢复仍成功、`RestoreStats` 形状不变（或新字段默认值正确）。
2. `RestoreStats` 新字段序列化/反序列化测试（仿 :4818、:4897 现有 stats_json 断言模式）。
3. `ZIP_ENCRYPTED_FILES` 前置校验不受设置迁移影响（servers/cookies/runtime 密文校验回归）。

**Dart 单元（新迁移服务）**

4. videoConfig 映射：5 键全量/缺失键/类型错误/文件缺失；映射后 `videoPlay.*` 值正确。
5. themeConfig 映射：原版条目→我方条目字段转换（颜色格式、isNightTheme→isNight）；backgroundImgPath 丢弃；本机既有列表合并策略（按 name 去重/追加）。
6. config.xml 映射：白名单键写入；**设备级/敏感键不写入**（jsSourceApiToken/webDavDeviceName/launcherIcon/backupPath/sync 相关逐一断言）；XML 畸形/空文件容错；未知键忽略。
7. webDavPassword：解密成功→servers id=-1 写入；解密失败+本机有密码→不覆盖；本机无密码→回退策略（按裁决）；无密码参数→跳过。
8. readConfig/shareReadConfig 映射（阶段 3）：字段转换正确性、有损字段清单、损坏 JSON 容错。
9. 恢复忽略门控（若 Q3=接入）：readConfig/themeConfig/coverConfig 勾选时对应文件不迁移。
10. 提示收集：无对应面文件计数/清单正确；全部缺失时不提示。

**Dart 集成/widget**

11. zip 恢复全链（archive 包造假 zip）：设置写入 + 结果提示展示；JSON 备份恢复回归不受影响（appPrefs 路径不变，restore_ignore_prefs 既有测试全绿）。
12. 互斥与失败语义：设置迁移失败不阻断数据恢复（对齐「媒体失败不回滚 DB」口径，backup_api.rs:2653-2658 注释）；迁移抛错被捕获只提示。

---

## 八、风险与不确定点（任务 6）

### 8.1 覆盖设备绑定/账号信息的风险（重点）

1. **WebDAV 账号/密码**：原版 config.xml 携带 `web_dav_url/web_dav_account/web_dav_password`（密码 AES 加密，Backup.kt:361-368；原版默认 WebDAV 就是 prefs 权威，AppWebDav.kt:64-80 直接读 prefs）。我方默认 WebDAV 是 **servers 表 id=-1 行**（webdav_server_service.dart:80-127）。若把备份值无条件写入，会**覆盖本机已配置的 WebDAV 同步账号**——跨设备迁移场景这是期望行为，但同机误恢复场景是数据破坏。原版语义是「prefs 即权威」，我方批17d P3-5 已确立「偏好密码为空时保留 DB 现有密码」的先例（webdav_server_service.dart:176-186 注释）。**建议 Q4 采用「本机已配置则不覆盖并提示」**，需用户确认。
2. **设备级键污染**：config.xml 是原机 prefs 全量快照，含大量与我方设备绑定或语义不同的键。原版靠 `ignorePrefKeys`（BackupConfig.kt:104-118）、参考版靠 `alwaysIgnoredPreferenceKeys`（BackupConfig.kt:11-32，连备份密码自身与 Keystore 派生凭据都排除）过滤；我方已有对应 `alwaysIgnoreKeys`（restore_ignore_prefs.dart:24-75）。**必须白名单映射 + 复用排除清单**，否则 launcherIcon/backupPath/app_backup_path/lastBackup/lastSeenRemoteBackupMtime/webDavDeviceName/jsSourceApiToken 等会改写本机状态（我方 JSON 备份路径对此已有成熟口径，可直接对齐）。
3. **应用锁/私密内容**：我方 `privateEnabled` 在排除清单（restore_ignore_prefs.dart:70-75，注释：旧备份不得在目标设备凭空开启应用锁）；原版 zip 内无我方私密凭据面（`config:private_password_*` 在 Rust caches，不存在于原版 zip）——无泄露面，但映射时不得因「原版有 themeMode 类键」而误触我方 private 键。
4. **`localPassword` 语义差异**：我方 `localPassword` 是 Web 服务鉴权密码（pref_keys.dart:625-626），与原版 `LocalConfig.password`（备份加密密码，LocalConfig.kt:22-28）**不是一回事**；原版 config.xml 快照不含我方该键（键名不同），但实现时若做「全量 prefs 对拷」会张冠李戴——白名单路线天然规避。

### 8.2 映射正确性风险

5. **readConfig.json 信息有损**：原版 Config 约百字段（ReadBookConfig.kt:907 起，含 EInk/下划线/TTS/翻页动画等）vs 我方 ReaderTheme 16 字段（reader_theme.dart:469 起）+ 散点 prefs。逐字段换算公式（如 lineSpacingExtra→lineHeight）**未核实**，实现期必须逐字段对照，否则静默错值比跳过更糟。我方阅读页无背景图能力（reader_theme.dart:14-17 登记），原版 bgType=2 背景图只能丢弃。
6. **themeConfig 背景图悬空**：原版 `backgroundImgPath` 指向原机文件，zip 媒体目录只含 covers/bg/readRecordCovers（backup_api.rs:1749-1757），主题背景图不在其中→只能丢弃（保留色槽）。
7. **同名不同义键**：我方与原版键名部分逐字对齐（批1a/批3a），但存在旧键/新键并存与迁移逻辑（亮度键：参考版 Backup.kt:266-276 专门做 legacy 迁移补写；我方 readBrightnessMode/readBrightnessVwPos 见 restore_ignore_prefs.dart:186-193）——config.xml 映射需带值域校验，不能盲写。
8. **三源文件集不同**：原版 zip 5 个文件、参考版 zip 4 个（无 videoConfig.xml，已确认）、我方 JSON 0 个。映射实现按「文件存在才处理」，提示口径按实际缺失集合生成。

### 8.3 密码与流程风险

9. **config.xml 不在加密探测候选**：`ZIP_ENCRYPTED_FILES` 只有 3 个数据文件（backup_api.rs:1735）。分析：原版 `servers.json` 恒写出且恒经 AES（Backup.kt:311-319，空密码用固定密钥 `d41d8cd98f00b204`）——原主**设过密码**时 servers.json 用真密码加密、空密码解不开→`backupInspect` 会判 `passwordRequired=true` 弹密码框（契约 :916 判定细则），用户输入的密码即可解 webDavPassword；原主**没设密码**时 config.xml 内密码用固定密钥加密，空密码可解。**边缘情形**（原主设了密码但 servers.json 恰好为空数组/加密失败回退明文）下探测可能不弹框→webDavPassword 解密失败→按回退策略处理（原版/参考版语义一致：失败且本机无密码才保留原文）。此边缘为推断，实现期需构造用例验证。
10. **Dart 侧重复解 zip**（A1 路线）：与 Rust 的解析/限额是两套实现；5 文件均为小文本，建议 Dart 侧只取这 5 个条目、设小限额、解析失败仅提示不阻断（对齐 Rust「坏 JSON 条目 warn 跳过」口径，契约 :961）。

### 8.4 未确认清单（实现期需核实）

- 原版 `ReadBookConfig.Config` 完整字段清单与我方字段的逐项映射表（本报告只读了部分字段，ReadBookConfig.kt:907-947+）。
- `lineSpacingExtra`（Int）→ 我方 `lineHeight`（倍数 double）的换算公式。
- `flutter_legado/pubspec.yaml` 是否已有可用 crypto 依赖（决定 webDavPassword 解密在 Dart 重复实现还是走最小 FFI）——本次未查证 pubspec 全文。
- 原版 config.xml 中 `webDavBookAutoUpload/webDavBookAutoRestore`（PreferKey.kt:216-218）等键在我方是否有等价键。
- 参考版是否在任何角落（非 Kotlin 主源集）保留视频设置面——基于全仓 grep 零命中推断「无」，未逐模块穷尽。
- 我方 `reader_theme_list` 与原版 configList 的「当前选中样式」语义对应（原版 readStyleSelect 是 prefs int 索引，我方是 currentId 字符串）——映射时「恢复后是否切换当前主题」需裁决。
- 工作区现状：`git status` 显示存在他人未提交改动（app_strings.dart 等多个 M 文件），本调研未触碰任何源码；实施前需注意分支清洁。

---

## 九、参考文件清单（本报告引用的全部出处）

我方（`D:\OH-WorkSpace\LegadoTeam\legado`）：
- `rust/legado-ffi/src/api/backup_api.rs`（:104-121、:134-137、:291-490、:815-825、:1388、:1414、:1699、:1735、:1741-1747、:2660-2687、:3210-3226、:3232、:7644-7646）
- `flutter_legado/lib/src/services/webdav_restore_service.dart`（:352-354、:363-437）
- `flutter_legado/lib/src/services/restore_ignore_prefs.dart`（:14、:24-75、:110-121、:186-193、:577-632）
- `flutter_legado/lib/src/services/local_backup_service.dart`（:140-145）
- `flutter_legado/lib/src/services/settings_service.dart`（:12-13、:556-571、:1132-1142、:1155-1175）
- `flutter_legado/lib/src/services/webdav_server_service.dart`（:80-127、:176-186）
- `flutter_legado/lib/src/services/reader_theme_service.dart`（:1-45）
- `flutter_legado/lib/src/services/rust_api_reader_data.part.dart`（:579-636）
- `flutter_legado/lib/src/screens/webdav_settings_screen.dart`（:653-677、:679-703、:705-790、:1198-1206、:1828 起）
- `flutter_legado/lib/src/screens/settings_home_screen.dart`（:96-101）
- `flutter_legado/lib/src/screens/theme_config_screen.dart`（:1798、:2302-2329）
- `flutter_legado/lib/src/widgets/video_settings_dialog.dart`（:9-14、:37-53）
- `flutter_legado/lib/src/widgets/backup_restore_option_sheet.dart`（:106-141）
- `flutter_legado/lib/src/models/restore_summary.dart`（全文）
- `flutter_legado/lib/src/models/reader_theme.dart`（:1-30、:335 起、:469 起）
- `flutter_legado/lib/src/l10n/app_strings.dart`（:378、:1326、:1333）
- `flutter_legado/lib/src/bridge/ffi/ffi.dart`（:2344-2372）
- `flutter_legado/pubspec.yaml`（:40）
- `docs/AUDIT_20261226_SUMMARY.md`（:62）、`docs/AUDIT_20261226_RUST_CORE_COVERAGE.md`（:52、:191、:251、:292、:434-437）、`docs/REFACTORING_NEXT_BATCHES_20261226.md`（:247）、`docs/API_CONTRACT.md`（:13-31、:910-963）

原版（`D:\OH-WorkSpace\LegadoTeam\legado-upstream`，`…/` = `app/src/main/java/io/legado/app/`）：
- `…/help/storage/Backup.kt`（:51、:86-96、:99-105、:249-259、:311-319、:329-341、:354-381、:383-397、:400-409）
- `…/help/storage/Restore.kt`（:226、:229-230、:426-434、:435-442、:443-462、:469-582、:499-509、:583-602、:601-613）
- `…/help/storage/BackupConfig.kt`（:36、:45、:76-88、:104-118、:120-157、:180-192）
- `…/help/storage/PreferenceSnapshot.kt`（:9-52）
- `…/help/storage/BackupAES.kt`（:6-8）
- `…/help/config/LocalConfig.kt`（:22-28）、`…/help/config/ReadBookConfig.kt`（:145-149、:907 起）、`…/help/config/ThemeConfig.kt`（:50-53）
- `…/help/AppWebDav.kt`（:64-80）、`…/constant/PreferKey.kt`（:104-107、:215-218）、`…/model/VideoPlay.kt`（:62-84）
- `…/ui/config/BackupConfigFragment.kt`（:275、:324-328、:500-527、:597-666）

参考版（`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`，`…/` 同前缀）：
- `…/help/storage/Backup.kt`（:67、:80-99、:231-247、:258-306、:291-293）
- `…/help/storage/Restore.kt`（:129、:327-344、:345-375、:377-388、:521-534、:535-563）
- `…/help/storage/RestoreConfigNormalizer.kt`（:12-56）
- `…/help/storage/BackupConfig.kt`（:11-32、:34-58、:413-437）
- `…/help/storage/BackupAES.kt`（:6-9）、`…/help/config/LocalConfig.kt`（:20-45）
- `…/data/repository/ReadBookStyleConfigRepository.kt`（:305-307）
- `…/ui/config/backupConfig/BackupRestoreOptionSheets.kt`（:48-69）、`…/ui/config/backupConfig/BackupConfigContract.kt`（:33-34、:45-46）、`…/ui/config/backupConfig/BackupConfigViewModel.kt`（:295-366）、`…/ui/config/backupConfig/BackupConfigScreen.kt`（:333）
- `…/feature/onboarding/OnboardingViewModel.kt`（:87）

---

编写：调研子代理 ｜ 2026-12-27
