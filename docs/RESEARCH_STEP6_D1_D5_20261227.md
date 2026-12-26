# 执行顺序步骤 6 调研报告：D1「首启 4 页引导」与 D5「Web 服务自启」

- 任务出处：`D:\OH-WorkSpace\LegadoTeam\legado\docs\REFACTORING_NEXT_BATCHES_20261226.md`（:153-163 批 8 裁决项、:217 执行顺序步骤 6 已授权清单）。D1/D5 属用户已授权的「参考版对齐」项，不触碰 AGENTS.md「禁止新增 Android 原版不存在的功能」红线（该红线针对未授权新增；本次两项均已获授权，且 D5 在参考版中存在、D1 为参考版功能 + 原版隐私对话框语义的融合决策，见下文决策点）。
- 三个代码库（下文用简称 + 相对路径 + 行号引用）：
  - 【参考版】`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（HapeLee/legado-with-MD3，Kotlin + Compose，行为基准）
  - 【原版】`D:\OH-WorkSpace\LegadoTeam\legado-upstream`（gedoor/legado，Kotlin，语义基准）
  - 【我方】`D:\OH-WorkSpace\LegadoTeam\legado`（Rust `rust/` + Flutter `flutter_legado/`，文档 `docs/`）
- 调研方式：全程只读（grep / 读源码 / 读文档），未运行任何构建、测试或 git 写操作。
- 参考版与原版做法不一致处，本报告分别写明，实施方案中列为「决策点」，不替用户选择。

---

## 0. 结论摘要

**D5「Web 服务自启」**
1. 参考版：「其他设置」页有开关「启动应用时打开Web服务」（默认关，`PreferKey.kt:91`、`OtherSettings.kt:6`、`pref_config_other.xml:27-31`）；仅冷启动 `MainActivity.onCreate` 时自启（:391-397），暖启动/开机广播均不自启；开关切换只写设置不即时启停（`OtherConfigViewModel.kt:89-90`）；通知栏「取消」停止会清自启标志（`WebService.kt:123-127`），磁贴停止不清（`WebTileService.kt:58-59`）；随 config.xml 备份导出并恢复（`Backup.kt:258-306` + `Restore.kt:521-533`）。
2. 原版：无自启开关（全库 grep `webServiceAutoStart` 零命中）；「我的」页开关是即时手动启停镜像（`MyFragment.kt:114,219-224`）。
3. 我方：手动开关在「我的」页且启动链明确注释「不自动 startServer」（`settings_screen.dart:122-125`）；无任何自启开关。实施方案为纯 Dart 改动（新 pref 键 + 其他设置页开关行 + main.dart 步骤 5f 后接线 + 从 `_toggleWebService` 抽取无头启动序列），零 FFI 契约变更。
4. 主要风险：我方 Manifest 未声明 `ACCESS_LOCAL_NETWORK`（参考版 `AndroidManifest.xml:10` 有声明），且 `targetSdk = flutter.targetSdkVersion`（`build.gradle.kts:39`）随 Flutter SDK 浮动——Android 16+ 局域网权限策略变化可能影响自启可达性（详见 2.8）。

**D1「首启 4 页引导」**
1. 参考版：`feature/onboarding` 四件套（Contract/ViewModel/Screen/RouteScreen），4 页 = 隐私（Markdown 双资产）→ WebDAV（保存/测试/恢复 + 本地密码）→ 书库文件夹（SAF 树）→ 主题（3 模式 + 14 主题）；首页按返回键 = 退出引导不进主界面（`OnboardingContract.kt:56-57`）；「已显示」标志 `firstOpen` 存 SP "local" 文件、读后即清（`LocalConfig.kt:116-123`），不进备份、无重显入口、升级后不再显示。
2. 原版：无 4 页引导（`WelcomeActivity` 纯闪屏）；但有首启隐私对话框（`MainActivity.kt:285-301`，拒绝 → `finish()` 退出应用）与本地密码对话框（:354-375）；`privacyPolicyOk` 同样存 SP "local"（`LocalConfig.kt:38-42`），且不随备份导出（`Backup.kt:350-380` 只导出默认 SP 全键 + `readRecordSort`）。
3. 我方：无首启标志、无隐私确认（grep 零命中）；闪屏 `welcome_screen.dart` 已有（对齐原版）；`disclaimer.md` 资产已有而 `privacyPolicy.md` 缺失；`flutter_markdown` 依赖与渲染用法已有现成先例；WebDAV/书库/主题复用组件齐备。实施方案为纯 Dart 改动（onboarding 路由 + 4 页界面 + WelcomeScreen 门控 + `backupExcludedKeys` 新增首启标志），零 FFI 契约变更。
4. 主要决策点：隐私页资产来源（参考版本地 md vs 我方「关于」页现有外链 `about_screen.dart:35-36`）；「同意隐私」是否具有阻塞语义（原版拒绝即退出 vs 参考版写而不读）；主题页对齐程度；WebDAV 页恢复链是否简化。

**接口契约**：D5、D1 均为零新增 FFI 方法、零签名变化（复用 `server_start`/`server_stop`/`server_status`/`get_config`/`set_config` 与纯 Dart 存储）。`docs/API_CONTRACT.md` 无需行为性修改；可选按批 9b-4 先例（`API_CONTRACT.md:56`）做纯文档登记。

---

## 1. 调研范围与方法

1. 从 `docs/REFACTORING_NEXT_BATCHES_20261226.md:153-163,217` 确认 D1/D5 定义与授权状态；确认 `docs/D2_D3_RESEARCH_20261226.md` 不含这两项细节（该文档只覆盖 D2 书籍备注 / D3 智能伴生分组）。
2. 参考版：沿「设置项 → 领域模型 → 仓储 → UI → 启动时机 → 服务实现 → 备份联动」链路逐文件核对（Kotlin + Compose + DataStore）。
3. 原版：grep 全库确认无对应功能后，定位语义最接近的实现（隐私对话框、手动 Web 服务开关、WelcomeActivity）作为行为基准对照。
4. 我方：定位 Web 服务全链路（Dart 设置页 → BookApi → FRB → Rust server_api → legado-server）、启动流程（main.dart）、设置存储两层（Dart SharedPreferences / Rust caches）、备份偏好过滤机制、可复用组件与测试先例。
5. 所有行号以调研当日工作区文件为准；无法确认项在 2.8 / 3.8 集中标注原因。

---

## 2. D5「Web 服务自启」

### 2.1 参考版行为（可照着实现的细则）

#### 2.1.1 开关位置、文案、默认值

- 偏好键：`app/src/main/java/io/legado/app/constant/PreferKey.kt:91` — `const val webServiceAutoStart = "webServiceAutoStart"`（同文件 :83 `webPort`、:86 `webService`、:177 `webServiceWakeLock`）。
- 领域模型默认值：`domain/model/settings/OtherSettings.kt:6` — `val webServiceAutoStart: Boolean = false`（默认关）。
- 存储与兼容读取：`data/repository/FeatureSettingsRepositories.kt:517` — `compatDsBoolean(PreferKey.webServiceAutoStart) ?: false`（DataStore "settings" 读，兼容旧 SP 键）；:547 `toPrefMap` 写入。
- XML 偏好定义：`app/src/main/res/xml/pref_config_other.xml:27-31` — `SwitchPreference`，`defaultValue="false"`，`key=webServiceAutoStart`。
- UI 行：`ui/config/otherConfig/OtherConfigScreen.kt:78-82` — `SwitchSettingItem`，标题引用 `web_service_auto_start`，无副题说明。
- 文案：`res/values-zh-rCN/strings.xml:2029` —「启动应用时打开Web服务」；`res/values/strings.xml:2086` — "Start Web Service When App Opens"。

#### 2.1.2 开关切换的即时行为：只写设置，不启停服务

- `ui/config/otherConfig/OtherConfigViewModel.kt:89-90` — `WebServiceAutoStartChanged -> updateOtherSetting { it.copy(webServiceAutoStart = intent.value) }`：仅更新领域设置并落盘，不调用 `WebService.start/stop`。:348 `toUiState` 把设置映射回 UI 开关态。
- 即：开着 App 时切换该开关，正在运行的 Web 服务不受影响；下次冷启动才按新值自启。

#### 2.1.3 启动时机（冷启动 / 后台恢复 / 开机广播）

- 冷启动自启：`ui/main/MainActivity.kt:391-397` — 注释「智能自启：如果上次是手动开启状态…则自启」+ `requestWebService = webServiceAutoStart || EXTRA_WEB_SERVICE_LOCAL_NETWORK`，为 true 时调 `startWebServiceWithLocalNetworkPermission()`。
  - 前置让位：:386 `if (checkStartupRoute()) return`（:1041-1050 实现）——首启（`LocalConfig.isFirstOpenApp`）时转引导页，**不自启**，引导结束进主页后由后续启动逻辑接管。
  - 授权分派：:436-444 已授予本地网络权限 → `WebService.startForeground(this)`；未授予 → :462-464 发起权限申请，回调里再启动。
  - 拒绝权限：:362-368 toast `local_network_permission_required`（`res/values-zh-rCN/strings.xml:2457`「无法访问局域网地址，请在系统设置中授予「附近的设备」权限」），不启动。
- 进程重建（Activity  recreated / onNewIntent）：:473-475 `onNewIntent` 把 extra 转发重走 onCreate 路径；只要走 `onCreate` 就会按标志自启（「智能自启」语义覆盖进程死亡重建）。
- 后台恢复（onResume）：:446-456 onResume 只做前台服务对账，**不启动 Web 服务**。
- 开机广播：**无**。`app/src/main/java/io/legado/app/receiver/` 目录仅 MediaButtonReceiver、NetworkChangedListener、SharedReceiverActivity、TimeBatteryReceiver，无 BOOT_COMPLETED receiver（我方文档 `docs/WEB_SERVICE_KEEPALIVE_SURVEY_20261007.md:12,50` 亦记载「原版没有开机自启、没有应用启动自拉起」「声明了 RECEIVE_BOOT_COMPLETED 但未找到 BOOT_COMPLETED receiver」，参考版同此）。
- 快捷磁贴：`service/WebTileService.kt:62-84` — API≥34 透明 Dialog + `startForeground`，否则普通 `start`；:86-99 无本地网络权限时转 Activity 申请。磁贴是独立的手动入口，不读自启标志。

#### 2.1.4 失败表现

- `service/WebService.kt:156-190` `upWebServer()`：
  - :181 启动异常 → toast `localizedMessage` + `stopSelf()`（服务自停，不留孤儿）。
  - :186 无可用 IP → toast "web service cant start, no ip address" + `stopSelf()`。
- 端口：:191-199 `getPort()` 默认 1122；`webPort` 偏好 >65530 或 <1024 时回落默认。
- 前台通知：:202-221 通知含「取消」停止按钮（Action）。

#### 2.1.5 自启与手动启动是否一致（令牌 / 安全提示 / 前台服务 / 保活）

- 服务代码路径完全一致：无论自启（MainActivity）还是磁贴（WebTileService），最终都进 `WebService.serve()`（:61-67）→ 同一 `upWebServer()`、同一端口逻辑、同一通知（:202-221）、同一唤醒锁开关（:68 `useWakeLock`，偏好 `webServiceWakeLock` 默认 false）。
- 差异仅在「启动方式」：自启走 `startForeground`（:52-56）；磁贴在 API<34 走普通 `start`（:48-51）。
- 令牌/安全提示：**Web 服务本身无任何 token/密码鉴权**——`web/KtorServer.kt:41-152` 路由无鉴权中间件；`help/storage/BackupAES.kt:9` 的 `LocalConfig.password` 仅用于备份 AES 加密（MD5 派生密钥），与 Web 服务无关。原版同样无 Web 服务鉴权。
- 停止语义差异（重要）：
  - 通知「取消」按钮停止：`WebService.kt:123-127` IntentAction.stop → **先写 `webServiceAutoStart = false` 再 stopSelf**（注释「通知栏点击停止时，也记录关闭状态」）——即手动停止会清除自启标志，下次冷启动不再自启（「智能自启」闭环）。
  - 磁贴停止：`WebTileService.kt:58-59` **不清**自启标志——磁贴停止后下次冷启动仍会自启。

#### 2.1.6 是否随备份导出/恢复；关闭开关是否停止运行中服务

- 随备份：`help/storage/Backup.kt:64-98`（:98 `backupFileNames` 含 "config.xml"）、:258-306 导出 `AppConfigStore.preferences` 全键 − `keyIsNotIgnore` 过滤；`help/storage/BackupConfig.kt:12-32` `alwaysIgnoredPreferenceKeys` 含 `webServiceWakeLock`:19、`defaultBookTreeUri`:16、PASSWORD 等，**不含 `webServiceAutoStart`**；:413-427 `keyIsNotIgnore`。恢复：`help/storage/Restore.kt:377-387` 读 config.xml、:521-533 `applyConfigMap` → `AppConfigStore.putAll`。结论：**自启开关随备份导出并恢复**（唤醒锁开关不随）。
- 关闭开关不停止运行中服务：见 2.1.2，切换只写设置。运行中的服务只能经通知「取消」、磁贴或 `WebService.stop()`（:57-60）停止。

### 2.2 原版对照（语义基准）

- **无自启功能**：全库 grep `webServiceAutoStart` 零命中。`PreferKey.kt:100` 只有 `webService`、:219 `webServiceWakeLock`。
- 「我的」页开关是**即时手动启停**：`ui/main/my/MyFragment.kt:114` 进页面 `putPrefBoolean(PreferKey.webService, WebService.isRun)` 写镜像；:150-160 `observeEventSticky(WEB_SERVICE)` 更新开关/副题；:219-224 `onSharedPreferenceChanged` → true 则 `WebService.start`、false 则 `stop`。偏好只是 UI 镜像运行状态（我方文档 `docs/WEB_SERVICE_KEEPALIVE_SURVEY_20261007.md:12` 同结论）。
- 端口/令牌变更重启：`ui/config/OtherConfigFragment.kt:233-239`（webPort 变更 → 运行中则 stop+start）、:247-253（jsSourceApiTokenRequired 变更同样重启）。
- 即：原版语义 = 「无自启；开关即手动启停」。参考版的 `webServiceAutoStart` 是参考版新增功能，原版无对应物。

### 2.3 我方现状

#### 2.3.1 Web 服务启动入口（现有手动链路）

- 设置页开关：`flutter_legado/lib/src/screens/settings_screen.dart`（「我的」页 :29,56）——`_buildWebServiceBlock` :609-681（IosGroup + `SettingSwitchRow` :658-678）；`_toggleWebService` :355-470：
  - 开：:362 `_readWebPort`（:178-191，默认 1122、越界回落）→ :370-371 `ensureNotificationPermission`（先权限后启动）→ :372 `api.startServer(port: port)` → :375 FGS start → :377-379 唤醒锁 → :380-398 状态查询失败 → `_rollbackWebStart`（:316-324）+ SnackBar `webServiceStartUnknown` → :399-411 假成功（状态非 running）→ 回滚 + SnackBar `webServiceStartBadStatus` → :413 iOS `WebKeepAliveService.start` → :414 `api.setConfig('webService','true')` 写镜像。
  - 关：:434 `stopServer`（报错先查状态 :436-446）→ :448-453 释放锁/停 FGS/停保活/`setConfig('webService','false')`。
- Dart → FFI：`flutter_legado/lib/src/services/book_api.dart:1557,1560` — `startServer({int port = 1122})` / `stopServer()`；`rust_api_media_format.part.dart:83-91` → FRB。
- Rust FFI：`rust/legado-ffi/src/ffi.rs:2984-2992` — `server_start` / `server_stop` 导出。
- Rust 实现：`rust/legado-ffi/src/api/server_api.rs:217-280` `server_start`（:226-230 DB 守卫、:242-244 spawn 前同步 bind 0.0.0.0、:75-102 独立 runtime、:260-274 句柄槽）；:288-307 `server_stop`（abort+等待）；:312-321 `server_status`。
- 平台保活三件套：Android FGS `flutter_legado/lib/src/services/web_service_foreground_service.dart:54-247`（MethodChannel 'legado/web_service_foreground'，:45-47 失败一律静默，:28-29 注释「通知点击只打开 App（不提供原版复制地址/停止按钮）」——**我方通知无停止按钮**，与参考版差异点）；Android 唤醒锁（`webServiceWakeLock` 偏好，`pref_keys.dart:632`）；iOS 静音音轨 `WebKeepAliveService`。
- 启动链现状（无自启）：`settings_screen.dart:120-165` `_initServiceStates` — :122-125 注释明确「webService=true 只是 UI 镜像态（对齐原版：原版无开机/启动自拉起）…此处也不自动 startServer」；:129 `getConfig('webService')` 只读镜像。`_reconcileWebForegroundOnResume` :292-310 回前台只对账 FGS 不启服务。

#### 2.3.2 令牌保护实现位置（自启后暴露面评估）

- `rust/legado-server/src/server.rs:124-126` 挂 `source_write_token_guard`；:184-197 共 33 条源写路由受保护 + attach 说明；:204-238 MCP `X-Legado-Token` 中间件；:264-271 `matches_js_source_api_token`（字节级相等）。
- `rust/legado-ffi/src/legacy/source_write_api.rs:416-431` — `jsSourceApiTokenRequired=false` 显式关闭 → 一次性告警放行。
- `server_api.rs:369-437` `mcp_start_internal`（:389-403 jsSourceApiToken 非空守卫）；:345-358 `set_mcp_port`；:486-511 `restore_mcp_port`。
- 对照：参考版/原版 Web 服务（书源浏览等只读路由）均无鉴权；我方受保护的是「源写操作 + MCP」，与参考版安全模型不同层。**自启不改变暴露面**（手动开启同样暴露），但应在风险节说明。

#### 2.3.3 启动流程可接线处

- `flutter_legado/lib/main.dart`：:23 `main()`；:49-67 SharedPreferences + `RustApi.initialize` 并行（`rust_api.dart:59-67` → bridge.dbOpen）；:113 步骤 5d UserAgent 同步、:121 5e 线程数、:128 5f 替换净化——**现有模式：pref → Rust 单向同步，值相同不写、USE_MOCK 跳过、失败静默**；:136-137 步骤 6 `const initialRoute = AppRoutes.welcome`；:146-150 `runApp(LegadoApp)`。
- Rust 侧「启动自恢复」先例：`rust/legado-ffi/src/ffi.rs:182` `db_open` 内 :216-224 restore 块（`restore_custom_hosts`、:220 `restore_mcp_port`、`restore_user_agent`、`restore_http_log_recording`）——若选 Rust 驱动方案可仿此，但 Dart 驱动更贴合现有 5d/5e/5f 模式（见 2.5 方案对比）。
- 设置存储两层：Dart `SharedPreferences`（`settings_service.dart:11` 封装；`pref_keys.dart` 键表）随备份 `appPrefs` 往返；Rust caches `config:` 为运行期镜像**不进备份**（`rust/legado-ffi/src/api/backup_api.rs:546-556` 备份为白名单 `BackupData` 逐字段收集机制）。
- 备份偏好过滤：`flutter_legado/lib/src/services/restore_ignore_prefs.dart` — :14 `kBackupAppPrefsKey='appPrefs'`；:24-72 `alwaysIgnoreKeys`（设备级不备份不恢复：:25 webServiceWakeLock、:38 jsSourceApiToken、:44 localPassword、:47 webDavPasswordKey 等）；:93-105 `backupExcludedKeys`（仅备份侧排除、恢复旧备份时仍会读取的设备级一次性状态先例：brightness_mode_migrated_v1b1、clickActionMigratedV2、remote_servers_migrated）；:353-385 `keyIsNotIgnore`；:387-408 `collectForBackup` 全键收集。
- 其他设置页现成行先例：`flutter_legado/lib/src/screens/other_settings_screen.dart:346-366` 唤醒锁 `SettingSwitchRow`（非 Android 置灰先例）、:521-525 Web 端口行、:533-539 Web 书源访问令牌行、:773-794 `_showWebPortDialog`（setServerPort 同步 Rust）。

### 2.4 差异清单（我方 vs 参考版 / 原版）

| # | 维度 | 参考版 | 原版 | 我方现状 | 差异/待办 |
|---|------|--------|------|----------|-----------|
| 1 | 自启开关 | 有，其他设置页，默认关（OtherSettings.kt:6） | 无 | 无 | 需新增（已授权） |
| 2 | 自启时机 | 仅冷启动 onCreate；首启让位引导（MainActivity.kt:386,391-397） | 无 | 无（settings_screen.dart:122-125 明确不自动启） | 需新增接线点 |
| 3 | 开机自启 | 无 receiver | 无 | 无 | 三库一致，不做 |
| 4 | 开关即时效果 | 只写设置不启停（OtherConfigViewModel.kt:89-90） | 即时启停（MyFragment.kt:219-224） | 「我的」页开关即时启停（_toggleWebService） | 我方两页语义将不同：新开关=自启意向（不即时启停），旧开关=手动启停，与参考版一致 |
| 5 | 手动停止是否清标志 | 通知「取消」清（WebService.kt:123-127）；磁贴不清（WebTileService.kt:58-59） | 不适用 | 通知无停止按钮（web_service_foreground_service.dart:28-29）；「我的」页关开关即停止 | 决策点 D5-a：我方无通知停止按钮，「手动停止清标志」只能映射到「我的」页关开关。若映射，则关开关=清自启标志；若不映射，则两开关完全独立 |
| 6 | 失败表现 | toast + stopSelf（WebService.kt:181,186） | — | 手动路径有 SnackBar + 回滚（settings_screen.dart:380-411）；启动链 5d/5e/5f 失败静默 | 自启路径建议静默（对齐 main.dart 现有模式 + FGS 失败静默先例 :45-47），不弹 SnackBar（启动早期无上下文） |
| 7 | 随备份 | 自启开关随 config.xml 导出恢复；唤醒锁不随（BackupConfig.kt:12-32） | 不适用 | appPrefs 全键收集（restore_ignore_prefs.dart:387-408），新键默认随备份 | 新键**不加入**任何忽略清单即自动对齐参考版 |
| 8 | 本地网络权限 | Manifest 声明 ACCESS_LOCAL_NETWORK（AndroidManifest.xml:10）+ 启动前申请（MainActivity.kt:436-464） | 无此概念 | Manifest 未声明（grep 无 ACCESS_LOCAL_NETWORK/NEARBY）；targetSdk 随 Flutter（build.gradle.kts:39） | 风险：Android 16+ 若 targetSdk 跟进，局域网可达性需权限（见 2.8） |
| 9 | 令牌鉴权 | Web 服务无鉴权（KtorServer.kt:41-152） | 无 | 源写 33 路由 + MCP 有 token（server.rs:184-238） | 我方更安全；自启不改变暴露面 |
| 10 | 前台服务 | startForeground（WebService.kt:52-56） | start/startForeground | FGS 独立于服务启停、失败静默（web_service_foreground_service.dart） | 自启路径复用现有 FGS/唤醒锁/保活三件套即可 |

### 2.5 实施方案（D5）

**方案选择**：推荐 Dart 驱动（方案 A），不推荐 Rust 驱动（方案 B）。
- 方案 A（推荐）：main.dart 步骤 5f 之后读 pref、调现有 `BookApi.startServer`。理由：(1) 与 5d/5e/5f「pref→运行期单向同步、失败静默」模式一致；(2) 启动序列（FGS/唤醒锁/iOS 保活/镜像 setConfig）全在 Dart 侧，Rust 无法单独完成；(3) 零 FFI 变更。
- 方案 B（备选，不推荐）：仿 `ffi.rs:216-224` restore 块在 `db_open` 内自恢复。缺点：FGS/保活在 Dart 侧，Rust 自启后仍需 Dart 补三件套，链路割裂；且 db_open 早于 SharedPreferences 就绪（main.dart:49-67 并行初始化），读不到 pref。

**改动文件与函数**：

1. `flutter_legado/lib/src/services/pref_keys.dart` — 新增常量 `webServiceAutoStart = 'webServiceAutoStart'`（放在 :784 `webPort` 邻近的 Web 服务区）。
2. `flutter_legado/lib/src/services/settings_service.dart` — 新增 `getWebServiceAutoStart()`（默认 false）/ `setWebServiceAutoStart(bool)`，仿现有 getter/setter 风格（参照 :300-334 主题模式读写）。
3. `flutter_legado/lib/src/services/restore_ignore_prefs.dart` — **不改**（新键不入 alwaysIgnoreKeys/backupExcludedKeys → 自动随 appPrefs 备份导出恢复，对齐参考版 BackupConfig.kt:12-32 语义）。需在代码注释中登记该决策。
4. `flutter_legado/lib/src/screens/settings_screen.dart` — 从 `_toggleWebService`（:355-470）抽取**无头启动序列**为独立方法（如 `Future<bool> startWebServerHeadless()`）：读端口（复用 :178-191 `_readWebPort` 逻辑）→ `api.startServer` → FGS start → 唤醒锁（按 `webServiceWakeLock` 偏好）→ iOS 保活 → `setConfig('webService','true')` 镜像；不含 UI（SnackBar/回滚提示由调用方决定）。`_toggleWebService` 改为调用该序列 + 保留其 UI 反馈（回滚 :316-324、SnackBar :380-411）。自启路径调用同一序列但失败静默。
5. `flutter_legado/lib/src/screens/other_settings_screen.dart` — 在 Web 端口行（:521-525）附近新增 `SettingSwitchRow`「启动应用时打开Web服务」（文案对齐参考版 strings.xml:2029；无副题，对齐 OtherConfigScreen.kt:78-82）；切换回调只写 pref，**不调用启停**（对齐 OtherConfigViewModel.kt:89-90）。是否仿 :346-366 唤醒锁行做非 Android 置灰：Web 服务本身多平台可用（iOS 有保活），建议不置灰（决策点 D5-b，倾向不置灰）。
6. `flutter_legado/lib/main.dart` — 步骤 5f（:128）之后新增步骤（如 5g「Web 服务自启」）：`if (!kUseMock && await settings.getWebServiceAutoStart()) { 调用无头启动序列 }`，try/catch 全静默（对齐 5d/5e/5f 失败静默模式与 web_service_foreground_service.dart:45-47）。注意：必须在 `RustApi.initialize`/dbOpen 完成之后（:49-67 已满足），且在 runApp 之前或之后均可——建议在 runApp 前 await（与 5d/5e/5f 同序），失败不阻断启动。
7. `settings_screen.dart:_initServiceStates`（:120-165）— 不改（镜像态对账逻辑保留；自启由 main.dart 负责，避免双路径竞态）。注释 :122-125 需更新：补充「自启已由 main.dart 步骤 5g 接线，此处仍不自动 startServer」以免误导。

**决策点（需用户/父代理裁决，本报告不代选）**：
- D5-a 手动停止是否清自启标志：参考版语义是「通知取消清、磁贴不清」。我方通知无停止按钮（web_service_foreground_service.dart:28-29）。选项 1：「我的」页关开关时同时清 `webServiceAutoStart`（最贴近参考版「手动停止=记录关闭状态」意图，WebService.kt:123-127）；选项 2：两开关完全独立（关手动开关不影响自启意向）。倾向选项 1（语义更贴近参考版），但需用户确认。
- D5-b 其他设置页新开关是否对非 Android 平台置灰：倾向不置灰（Web 服务多平台可用）。
- D5-c 自启是否受「我的」页镜像 `webService` 影响：参考版自启只看 `webServiceAutoStart`，与镜像无关（MainActivity.kt:391-397）。建议一致：自启只看新开关。

**Dart-Rust 接口变化**：无。全部复用现有 FFI：`server_start`/`server_stop`/`server_status`（ffi.rs:2984-2992）、`get_config`/`set_config`（API_CONTRACT.md:355-357）。

**docs/API_CONTRACT.md 影响**：无行为性修改。可选：按批 9b-4「零新增 FFI 方法/签名变化」登记先例（API_CONTRACT.md:56）在相应节追加一句登记（说明自启接线复用 server_start，无契约变化）。建议做（保持契约文档与实现同步的惯例），非必须。

**测试用例**（先例：`test/widget/settings_web_foreground_service_test.dart` 8 场景——启动成功链/回滚/幂等/失败不阻断/解耦/停服容错/权限拒绝/回前台对账；`test/unit/web_service_foreground_service_test.dart`、`web_service_wake_lock_service_test.dart`、mock `test/mocks/fake_web_service_address_resolver.dart`）：
1. 单元：`getWebServiceAutoStart` 默认 false；set 后读回一致。
2. 单元（备份）：`collectForBackup` 收集结果**包含** `webServiceAutoStart`（断言不在忽略清单）；恢复旧备份（无该键）时不误写。
3. Widget：其他设置页新开关行渲染、文案正确；切换只写 pref、**不**调用 startServer/stopServer（mock BookApi 验证零调用）。
4. 启动接线（main 流程级或抽取后的可测函数）：自启 true → startServer 调用一次 + FGS start + 镜像 setConfig('webService','true')；自启 false → 零调用；USE_MOCK → 零调用；startServer 抛异常 → 静默不阻断（runApp 正常）。
5. 回归：现有 `settings_web_foreground_service_test.dart` 8 场景全过（`_toggleWebService` 抽取重构后行为不变）。
6. （若选 D5-a 选项 1）「我的」页关开关 → `webServiceAutoStart` 被清为 false。

### 2.6 风险与不确定点（D5）

1. **Android 16+ 本地网络权限（已确认事实 + 推测）**：参考版 Manifest 声明 `ACCESS_LOCAL_NETWORK`（legado-with-MD3/app/src/main/AndroidManifest.xml:10）并在启动前检查/申请（MainActivity.kt:436-464，拒绝 toast :362-368）。我方 Manifest 未声明该权限（grep `flutter_legado/android/app/src/main/AndroidManifest.xml` 零命中），且 `targetSdk = flutter.targetSdkVersion`（build.gradle.kts:39）随 Flutter SDK 浮动。**推测**：当 Flutter SDK 把 targetSdk 抬到 36+ 且设备为 Android 16+ 时，未授权本地网络权限可能导致自启后局域网不可达。实施时建议：核查当期 Flutter 默认 targetSdk；若已 ≥36，需评估补声明权限 + 申请流程（这会是 Manifest 改动，超出「零契约变更」范围，需单独授权）。当前低 targetSdk 下自启功能本身不受阻。
2. **启动时序竞态（推测）**：main.dart 自启序列与 `_initServiceStates`（settings_screen.dart:120-165）都会碰 FGS/镜像。自启在 runApp 前完成后，设置页 `_initServiceStates` 读到镜像 true 只做对账不重复 start（:122-125 注释语义），理论无竞态；但 FGS `start()` 有 200ms 确认延时（web_service_foreground_service.dart:76,103-105），自启路径 await 该延时会拖慢冷启动。**建议**：自启路径不 await FGS 确认（fire-and-forget + debugPrint），或接受 ≤200ms 延迟。实施时验证冷启动耗时。
3. **备份恢复语义（已确认事实）**：自启开关随 appPrefs 恢复（2.1.6）。恢复他人备份会覆盖本机自启设置——与参考版 config.xml 行为一致，可接受；无需处理。
4. **未确认项**：无重大未确认项。`webServiceAutoStart` 在参考版 DataStore 的 compat 键兼容细节（FeatureSettingsRepositories.kt:517 `compatDsBoolean`）只影响参考版自身迁移，对我方 Dart SharedPreferences 方案无影响。

---

## 3. D1「首启 4 页引导」

### 3.1 参考版行为（可照着实现的细则）

#### 3.1.1 宿主与入口

- 宿主 Activity：`app/src/main/java/io/legado/app/ui/welcome/WelcomeActivity.kt:12-24` — 引导容器：`onFinish` 效果 → `finish()`；`onNavigateHome` → `startActivity(MainActivity.createHomeIntent(this))` + `finish()`。`AndroidManifest.xml:225-230` 声明（exported=false）。
- 进入条件：`MainActivity.kt:386` `if (checkStartupRoute()) return`（:1041-1050）——首启时主页让位引导。
- 首启判定：`help/config/LocalConfig.kt:116-123` `isFirstOpenApp` — 读 SP "local" 文件的 `"firstOpen"` 键（默认 true），**读到即写 false（读后即清）**。SP 文件：:19-20 `object LocalConfig : SharedPreferences by appCtx.getSharedPreferences("local", MODE_PRIVATE)`。

#### 3.1.2 四页内容与顺序

页序与结构：`feature/onboarding/OnboardingContract.kt:12-27` `OnboardingUiState`（page、pageCount=4）；`OnboardingScreen.kt:102-123` Crossfade 分页（0=PrivacyPage、1=WebDavPage、2=BookFolderPage、else=ThemePage，GlassCard 容器）。**顺序：隐私 → WebDAV → 书库文件夹 → 主题**。

公共骨架（OnboardingScreen.kt）：
- :56-58 `BackHandler` → Prev 意图（系统返回键 = 上一页）。
- :71-79 logo（ic_launcher_foreground，96×128dp）。
- :80-95 标题 + 摘要（pageTitle :361-369 / pageSummary :371-379 按页映射）。
- :96-99 线性进度条（page/pageCount）。
- :125-136 右下 `MediumTonalButton` + ArrowForward 图标；按钮文案 :381-388 `nextButtonText`：page0=「阅读并同意」（onboarding_next_agree）、中间页=「下一步」、末页=「完成」。
- :144-161 BusyDialog（可取消，CancelBusy）。
- 标题/摘要文案：`res/values-zh-rCN/strings.xml:1816-1819`（欢迎/备份与恢复/书籍文件夹/主题样式）、:1820-1823（摘要）。

**第 1 页 隐私**（OnboardingScreen.kt:204-234 PrivacyPage）：
- 内容 = 「用户隐私与协议」标题（strings:1481）+ `MarkdownBlock(privacyPolicy)` + 「免责声明」标题（strings:184）+ `MarkdownBlock(disclaimer)`，可滚动。
- 资产：`assets/privacyPolicy.md`、`assets/disclaimer.md` 存在；读取在 `OnboardingViewModel.kt:57-74` init（失败回落空串）。
- 按钮 =「阅读并同意」。点按 → `OnboardingViewModel.kt:135-145` nextPage：**page0 时先写 `LocalConfig.privacyPolicyOk = true`** 再进下一页。
- `privacyPolicyOk` 写入点之外**全库无消费者**（grep 验证）——即参考版中它只是记录，无阻塞/门控效果。

**第 2 页 WebDAV（备份与恢复）**（OnboardingScreen.kt:236-289 WebDavPage）：
- 三个输入框 :244-261（web_dav_url / web_dav_account / web_dav_password，strings 键同名）；初始值从各 Gateway 读现有配置（OnboardingViewModel.kt:39-49）。
- 两按钮 :262-276：「恢复」（restore，strings:160）+「保存」（action_save，strings:253）。
- 本地密码区 :277-287：`set_local_password_summary` 说明（strings:1545-1546「本地密码用来对备份的敏感信息加密和解密…」）+ 输入框；`OnboardingViewModel.kt:86-89` UpdateAppAccessPassword **即时写 `LocalConfig.password`**（无保存按钮门槛）。
- 「保存」= `OnboardingViewModel.kt:90-102` SaveAndTestWebDav：saveWebDavConfig（:156-165）+ `test()`（`webdav/WebDavBackupUseCase.kt:17`），失败 toast `onboarding_webdav_test_error`（strings:1830-1832 族）。
- 「恢复」= :167-202 fetchBackups：先保存配置 → refreshConfig → getBackupNames；坚果云且备份 >700 条 → toast `onboarding_jianguoyun_limit`（:177-179，strings:1828）；空列表 → throw（:180-182）；出错 → `restoreErrorMessage` 弹对话框（:189-200，文案 strings:1829「WebDavError…将从本地备份恢复」）。对话框（OnboardingScreen.kt:163-188 BackupSelectorDialog，标题 select_restore_file）选名 → :204-229 restoreWebDav（busy「恢复中…」strings:1827，失败 toast）；错误对话框 OK（OnboardingScreen.kt:190-202）→ StartLocalRestore → :231-253 restoreLocal（`Restore.restore`，失败 toast）；本地文件选择经 `OnboardingRouteScreen.kt:34-40` OpenDocument(application/zip)。

**第 3 页 书库文件夹**（OnboardingScreen.kt:291-323 BookFolderPage）：
- 提示文案 `welcome_book_folder_tip`（strings:1814「设置本地书籍保存目录，后续也可在设置中修改。」）+「选择保存书籍的文件夹」标题（strings:1285）+ 当前 URI 或「未选择文件夹」（strings:1815）+「选择文件夹」按钮（strings:712）。
- 选择 → `OnboardingRouteScreen.kt:26-33` OpenDocumentTree picker + `takePersistablePermissionSafely(FLAG_GRANT_READ)` → SelectBookFolder 写 `defaultBookTreeUri`。

**第 4 页 主题**（OnboardingScreen.kt:325-359 ThemePage）：
- `ThemeModeSelector`（`ui/config/theme/ThemeConfigScreen.kt:1004-1012`，"0"/"1"/"2" = 跟随系统/日间/夜间，`res/values/arrays.xml:65-70`）+ `ThemeColorSelector`（14 主题，arrays.xml:71-87 themes_item，Dynamic Color…Transparent）。
- `OnboardingViewModel.kt:255-271` selectTheme：value=="13"（透明主题）且无背景图 → toast `transparent_theme_alarm`（strings:1890「透明主题请于设置背景图片后设置」）并 return；否则写 appTheme，13 时 containerOpacity=0。themeMode 默认 "0"（Contract :23）。
- 主题应用效果：`OnboardingRouteScreen.kt:42-54` effects → `ThemeConfigStore.applyDayNightLive()`。

#### 3.1.3 顺序/跳过/返回/完成语义

- 能否跳过：无独立「跳过」按钮；每页「下一步/阅读并同意/完成」即推进。末页「完成」→ :135-145 `NavigateHome` 效果。
- 能否返回：:56-58 BackHandler → Prev；:147-154 previousPage——page>0 回上页；**page0 按返回 = `Finish` 效果**（Contract :56-57 注释「首页按返回键：直接结束引导（不进入主界面），保持旧行为」→ WelcomeActivity `finish()` 退出应用）。
- 每页操作与「跳过」的结果：隐私页不点「阅读并同意」无法进下一页（无其他路径）；WebDAV 页可不填直接下一步（配置留空，不阻塞）；书库页可不选文件夹（显示「未选择文件夹」）；主题页不动即默认。即：除第 1 页必须点按钮外，后 3 页均可「跳过」（直接下一步）。
- 拒绝隐私的表现：参考版**没有「拒绝」按钮**——只有「阅读并同意」单向前进 + 返回键。page0 返回 = 退出应用（不进主界面）。`privacyPolicyOk=true` 仅在点「阅读并同意」时写入（ViewModel:135-145），写而不读（无消费者）。

#### 3.1.4 「已显示」记录：位置/备份/重显/再显时机

- 位置：SP "local" 文件 `"firstOpen"` 键（LocalConfig.kt:19-20,116-123），读后即清 → 只首启显示一次。
- 随备份：**不随**。`privacyPolicyOk` 在 LocalConfig（SP "local"），参考版 config.xml 导出的是 `AppConfigStore.preferences`（DataStore "settings"）——两者不同存储（BackupConfig.kt:12-32 的忽略清单也只管 settings 域）。`firstOpen` 更不在导出范围。
- 重显入口：**无**（全库无「重新显示引导」入口；grep 验证）。
- 升级后再显：否（读后即清，版本升级不重置；LocalConfig.kt:116-123 无版本判断）。

### 3.2 原版对照（语义基准）

- **无 4 页引导**：`ui/welcome/WelcomeActivity.kt` 是纯闪屏（`welcomeShowTime` 默认 500ms，0 则立即进主页；Launcher1-6 子类别名 :141-147）。
- 但有**首启隐私对话框**：`ui/main/MainActivity.kt:154` `onPostCreate` 首行 `if (!privacyPolicy()) return@launch`；:285-301 `privacyPolicy()` — `privacyPolicyOk` 已 true 直接过；否则 alert(privacy_policy 标题, privacyPolicy.md 资产内容)——**agree → `privacyPolicyOk=true` 继续启动；refuse → `finish()` 退出应用**并中断全部启动链（onPostCreate 后续逻辑不执行）。
- **本地密码对话框**：:354-375 `setLocalPassword()` — `password==null` 时弹对话框+输入框；OK 写入；Cancel 写空串（标记已设置）；dismiss 不写（下次启动再问）。
- 标志存储：`help/config/LocalConfig.kt:14-15`（SP "local" 文件）、:38-42 `privacyPolicyOk`（键 "privacyPolicyOk"）。
- 备份联动：`help/storage/Backup.kt:92` config.xml；**:350-380 导出范围 = `appCtx.defaultSharedPreferences.all` 全键 − `keyIsNotIgnore` + 仅从 LocalConfig 取 `readRecordSort`**（:355）；`PreferenceSnapshot.kt:9-33` 实现。**privacyPolicyOk 在 "local" SP 文件，不在导出范围 → 原版隐私确认不随备份**（本次新核实，此前为未确认项）。恢复侧 `Restore.kt:229-230,470-485` 同构（default SP 写回 + readRecordSort 特判）。
- 资产：`assets/privacyPolicy.md`、`assets/disclaimer.md` 存在。
- 即：原版语义 = 「首启隐私对话框（拒绝即退出）+ 本地密码对话框；无多页引导」。

### 3.3 我方现状

- 闪屏：`flutter_legado/lib/src/screens/welcome_screen.dart` — :17-22 注释「启动闪屏（对齐原版 WelcomeActivity）…非三页功能介绍轮播（审计 D2 / P2-11）」；:54-100 `_bootstrap`（welcomeShowTime 默认 500）；:106-148 `_goNext`（:143 `pushReplacementNamed(AppRoutes.home)`）。路由：`flutter_legado/lib/src/routes.dart:173-174,470-471`（welcome/welcomeConfig）。
- 首启标志：**无**。全库 grep `firstOpen`/`privacyPolicyOk` 仅命中种子导入注释，无任何首启/隐私确认标志与逻辑。
- 隐私资产：`flutter_legado/assets/disclaimer.md` **存在**（内容为「阅读」免责声明；pubspec.yaml:100 已声明）；`privacyPolicy.md` **不存在**。「关于」页隐私入口是外链：`flutter_legado/lib/src/screens/about_screen.dart:35-36` `_privacyUrl = 'https://gedoor.github.io/legado/#/md/privacyPolicy'`；:155-162 `_showDisclaimer`（rootBundle 读 assets/disclaimer.md，失败回落 disclaimerPlaceholder）；:290-293/:303-307 入口。
- Markdown 渲染：`pubspec.yaml:42-43` `flutter_markdown ^0.7.7+1` / `markdown ^7.3.0` 依赖已在；现成用法 `flutter_legado/lib/src/widgets/help/help_screen.dart:179` `Markdown(...)`，样式/构建器可复用：`help_markdown_styles.dart`、`help_markdown_builders.dart`。
- 存「是否已显示」标志的现成做法：SharedPreferences（settings_service.dart / PrefKeys）+ `restore_ignore_prefs.dart:93-105` `backupExcludedKeys` 先例（设备级一次性状态：brightness_mode_migrated_v1b1、clickActionMigratedV2、remote_servers_migrated——「仅备份侧排除；恢复旧备份时仍会读取」语义正适合 firstOpen 类标志）。本地密码键已有：`pref_keys.dart:626` `localPassword`（且在 alwaysIgnoreKeys :44 不进 appPrefs）。
- WebDAV 复用组件：`flutter_legado/lib/src/screens/webdav_settings_screen.dart:39-42`（_WebDavTestStatus）、:96-127（备份与恢复页结构注释）、:1478-1486 `_testWebDavConnection`；`flutter_legado/lib/src/services/webdav_backup_candidates.dart:17-29`（RemoteBackupCandidate）、:31+ `parseRemoteBackupCandidates`；`flutter_legado/lib/src/services/webdav_restore_service.dart:133`（class）、:270 `restorePreparedBackup`、:316 `restoreRemoteBackupExclusive`、:365 `restoreBackupFile`。
- 书库目录选择先例：`other_settings_screen.dart:734-769` `_showBookTreeUriDialog`（FilePicker.platform.getDirectoryPath + 清除选项）。
- 主题库：`flutter_legado/lib/src/screens/theme_config_screen.dart:1796-1798` `themeConfigList`。
- 启动接线处：main.dart 步骤 6 `initialRoute = AppRoutes.welcome`（:136-137）——门控可放在 welcome_screen `_bootstrap`/`_goNext`（闪屏结束去 home 处改判）或 routes 层。
- 是否需新增对外接口：**不需要**。全部能力（prefs 读写、Markdown、FilePicker、WebDAV 测试/恢复、主题）已有 Dart 侧实现或组件；无 FFI 新增。

### 3.4 差异清单（我方 vs 参考版 / 原版）

| # | 维度 | 参考版 | 原版 | 我方现状 | 差异/待办 |
|---|------|--------|------|----------|-----------|
| 1 | 4 页引导 | 有（onboarding 四件套） | 无（纯闪屏） | 无（闪屏对齐原版） | 需新增（已授权，对齐参考版） |
| 2 | 隐私确认 | 引导第 1 页，写 privacyPolicyOk 不读 | 独立对话框，拒绝→finish 退出应用 | 无；「关于」页外链隐私政策 | 决策点 D1-a：是否引入原版「拒绝即退出」语义 |
| 3 | 隐私资产 | assets/privacyPolicy.md + disclaimer.md | 同参考版 | disclaimer.md 已有；privacyPolicy.md 缺失；隐私政策是外链 | 决策点 D1-b：新增本地 privacyPolicy.md 资产（需确定文本来源）vs 页内嵌外链提示 |
| 4 | 首启标志 | SP "local" firstOpen 读后即清 | privacyPolicyOk 存 SP "local"；不随备份（Backup.kt:350-380 已核实） | 无任何标志 | 新增 pref 键 + 读后即清 + 入 backupExcludedKeys（不进备份，两版一致） |
| 5 | 本地密码 | 引导第 2 页输入框即时写 | 独立对话框（OK 写/Cancel 写空串/dismiss 再问） | localPassword 键已有（pref_keys.dart:626），设置页有入口 | 决策点 D1-c：引导页是否含本地密码输入（参考版有、原版是独立弹窗） |
| 6 | WebDAV 页 | 保存+测试+恢复全链（含坚果云>700 提示、错误转本地恢复） | 无 | 组件齐备（webdav_settings_screen/webdav_backup_candidates/webdav_restore_service） | 决策点 D1-d：恢复链完整搬 vs 简化为「保存+测试」 |
| 7 | 书库页 | SAF 树选择写 defaultBookTreeUri | 无 | FilePicker getDirectoryPath 先例已有 | 直接复用先例 |
| 8 | 主题页 | 3 模式 + 14 主题（含透明主题背景图校验） | 无 | themeConfigList 已有 | 决策点 D1-e：对齐程度（完整搬 14 主题 vs 复用我方主题库子集） |
| 9 | 返回语义 | page0 返回=退出引导不进主界面（Contract :56-57） | 无（对话框 refuse=finish） | 闪屏无返回处理 | 决策点 D1-f：是否保留「首页返回退出」语义 |
| 10 | 重显入口 | 无 | 无 | — | 一致，不做 |

### 3.5 实施方案（D1）

**总体**：纯 Dart 改动，零 FFI 变更。新增 `onboarding` 路由 + 4 页界面；`welcome_screen.dart` 门控分流；首启标志入 `backupExcludedKeys`。

**改动文件与函数**：

1. **新文件** `flutter_legado/lib/src/screens/onboarding_screen.dart` — 4 页引导界面（PageView + 进度条 + 底部按钮，结构对齐参考版 OnboardingScreen.kt 骨架 :56-136）：
   - 页 1 隐私：标题「用户隐私与协议」+ Markdown 渲染（复用 `help_markdown_styles.dart`/`help_markdown_builders.dart`，参照 help_screen.dart:179 用法）+「免责声明」+ disclaimer.md 渲染；按钮「阅读并同意」。资产读取失败回落空串（对齐 OnboardingViewModel.kt:57-74）。
   - 页 2 备份与恢复：WebDAV 三输入框 + 「保存」（测试连接，复用 webdav_settings_screen.dart:1478-1486 `_testWebDavConnection` 逻辑或抽公共函数）+「恢复」（复用 webdav_backup_candidates.dart / webdav_restore_service.dart:270,316,365；按决策点 D1-d 决定完整度）+ 本地密码输入（按决策点 D1-c；写 pref_keys.dart:626 localPassword）。
   - 页 3 书籍文件夹：提示文案 + FilePicker.platform.getDirectoryPath（复用 other_settings_screen.dart:734-769 先例）写 defaultBookTreeUri。
   - 页 4 主题：模式选择 + 主题选择（复用 theme_config_screen.dart:1796-1798 themeConfigList；按决策点 D1-e 决定对齐程度）。
   - 导航状态：本地 StatefulWidget 持有 page index（参考版用 ViewModel，我方规模下 StatefulWidget + 少量服务调用即可；不必引入状态管理库）。
   - 返回处理：`PopScope` 拦截系统返回——page>0 回上页；page0 按决策点 D1-f（退出应用 `SystemNavigator.pop()` vs 放行进入主界面）。
   - 完成：末页「完成」→ 写首启标志清除（见 2）→ `pushReplacementNamed(AppRoutes.home)`。
2. `flutter_legado/lib/src/routes.dart` — 新增 `onboarding` 路由（:173-174 welcome 路由邻近；:470-471 路由表邻近）。
3. `flutter_legado/lib/src/screens/welcome_screen.dart` — `_goNext`（:106-148）改造：闪屏结束后先查首启标志（`firstOpen`，读后即清），true → `pushReplacementNamed(AppRoutes.onboarding)`，false → 现有 `pushReplacementNamed(AppRoutes.home)`（:143）。「读后即清」语义对齐参考版 LocalConfig.kt:116-123。
4. `flutter_legado/lib/src/services/pref_keys.dart` — 新增 `firstOpen = 'firstOpen'`（或 `onboardingShown`，命名待定）。
5. `flutter_legado/lib/src/services/settings_service.dart` — 新增 `getFirstOpen()`（默认 true）/ `clearFirstOpen()`（写 false）。
6. `flutter_legado/lib/src/services/restore_ignore_prefs.dart` — `backupExcludedKeys`（:93-105）新增首启键：设备级一次性状态，仅备份侧排除（不进备份），对齐两版语义（参考版 firstOpen 不在导出范围；原版 privacyPolicyOk 不随备份，Backup.kt:350-380 已核实）。**注意**：选 backupExcludedKeys 而非 alwaysIgnoreKeys，保留「恢复旧备份时仍会读取」语义（:93-105 先例注释），避免恢复流程误触。
7. `flutter_legado/assets/` + `pubspec.yaml` — 按决策点 D1-b：若新增 privacyPolicy.md 资产，放入 assets/ 并在 pubspec.yaml:88-100 assets 段声明（参照 :100 disclaimer.md 行）。文本来源需用户/父代理指定（参考版资产文本 vs 我方外链政策文本的本地化版本）。
8. l10n：中文文案为主（AGENTS.md 规范），新增字符串参照参考版 strings.xml:1814-1832 族（欢迎/备份与恢复/书籍文件夹/主题样式标题、摘要、按钮「阅读并同意/下一步/完成」「恢复」「保存」「选择文件夹」「未选择文件夹」等）。

**决策点（需用户/父代理裁决）**：
- D1-a 隐私语义融合：参考版 = 引导页单向前进（无拒绝按钮，page0 返回退出应用）；原版 = 对话框 agree/refuse（refuse → finish 退出应用）。两者殊途同归的共性是「不同意隐私则不进入主界面」。选项 1：纯参考版语义（无拒绝按钮，返回键退出）；选项 2：参考版页面上加「拒绝」按钮，点击 = 原版语义退出应用。倾向选项 1（改动最小、参考版为准），但需用户确认是否要显式拒绝出口。
- D1-b privacyPolicy.md 资产来源：新增本地资产（文本从参考版 `legado-with-MD3/app/src/main/assets/privacyPolicy.md` 取用或自拟）vs 页内只显示外链提示（偏离参考版）。倾向新增本地资产（对齐参考版渲染体验，flutter_markdown 已就绪）。
- D1-c 本地密码输入是否进引导页：参考版有（OnboardingScreen.kt:277-287 即时写）；原版是独立对话框（MainActivity.kt:354-375）。倾向对齐参考版放入第 2 页。
- D1-d WebDAV 恢复链完整度：完整搬（保存+测试+列备份+恢复+错误转本地，参考版 :167-253 全链）vs 简化（仅保存+测试，恢复留给设置页）。倾向简化（引导页恢复链依赖较多 UI 状态；且我方设置页已有完整备份恢复功能），但需用户确认。
- D1-e 主题页对齐程度：完整搬参考版 3 模式 + 14 主题（含透明主题校验）vs 复用我方 themeConfigList 现有主题集合。倾向复用我方主题库（避免引入参考版专属主题资源），需用户确认。
- D1-f page0 返回语义：退出应用（参考版 Contract :56-57「保持旧行为」）vs 放行进主界面。倾向退出应用（对齐参考版）。

**Dart-Rust 接口变化**：无。全部为 Dart 侧（SharedPreferences、rootBundle、flutter_markdown、file_picker、现有 WebDAV/主题服务）。

**docs/API_CONTRACT.md 影响**：无行为性修改；同 D5 可选纯文档登记。

**测试用例**：
1. 单元：首启标志读后即清（首次 getFirstOpen=true 且写 false；二次 =false）；`collectForBackup` 不含首启键（backupExcludedKeys 生效）；恢复旧备份（无该键）不误改。
2. 路由/门控：首启 welcome → onboarding → 完成 → home；非首启 welcome → home（mock 标志）。
3. Widget 四页：页序与进度条（4 页）；页 1 Markdown 渲染（资产加载失败回落空串不崩溃）；「阅读并同意」→ 页 2；「下一步」逐页推进；末页「完成」→ home 且标志已清。
4. 返回行为：page0 返回（按 D1-f 决策断言退出或放行）；page>0 返回回上页。
5. 页 2：保存+测试失败 toast（mock WebDAV 失败）；（若 D1-d 完整）恢复链 busy/错误对话框。
6. 页 3：选择文件夹写 defaultBookTreeUri（mock FilePicker）。
7. 页 4：选主题写 pref（mock/直接 pref 断言）；（若 D1-e 含透明主题）无背景图 toast。
8. 回归：现有闪屏测试（welcome_screen 相关，若有）与 settings 页备份测试不受影响。

### 3.6 风险与不确定点（D1）

1. **privacyPolicy.md 文本来源（未确认）**：我方仓库无该资产；参考版有（`legado-with-MD3/app/src/main/assets/privacyPolicy.md`）。版权/合规上能否直接取用参考版资产、或需自拟文本，超出代码调研范围，**未确认**——需用户/父代理指定来源（决策点 D1-b）。
2. **闪屏与引导时序（推测）**：welcome_screen `_bootstrap` 有 welcomeShowTime 延时（:54-100）。引导门控放在闪屏结束后（`_goNext`）体验最顺；若放路由层则可能与闪屏动画叠加。实施时验证。
3. **Android 预测性返回手势（推测）**：参考版用 BackHandler（OnboardingScreen.kt:56-58）；我方需 `PopScope`（Flutter 3.12+ 预测性返回兼容）。具体 Flutter 版本行为未在本仓库验证，实施时以 `PopScope` 标准用法为准。
4. **WebDAV 恢复链复杂度（已确认事实）**：完整恢复链涉及 webdav_restore_service.dart:270,316,365 多个入口与 busy/错误 UI 状态（参考版 OnboardingViewModel.kt:167-253 + Screen :144-202 三个对话框）。若 D1-d 选完整搬，引导页状态机复杂度显著上升——这是简化建议的主要依据。
5. **主题资源差异（已确认事实）**：参考版 14 主题含 Dynamic Color/透明等（arrays.xml:71-87）与我方 themeConfigList 集合不同构；完整对齐需引入参考版主题定义，工作量与资源依赖上升（决策点 D1-e）。

---

## 4. 接口契约影响汇总

| 项 | 新增 FFI 方法 | FFI 签名变化 | API_CONTRACT.md 需改处 |
|----|---------------|--------------|------------------------|
| D5 | 无 | 无 | 无行为性修改；可选按 :56 批 9b-4 先例登记「自启接线复用 server_start/stop/status、get_config/set_config，零契约变化」 |
| D1 | 无 | 无 | 同上（可选登记） |

复用的现有契约：`server_start`/`server_stop`/`server_status`（`docs/API_CONTRACT.md:423-425` BookApi↔FFI 映射、§2.22 服务器组、:1203-1205 方法表）；`get_config`/`set_config`（:355-357）。D5 无头启动序列全部走这些既有接口。

## 5. 遗留未确认项汇总

1. 我方 Flutter SDK 当期 `flutter.targetSdkVersion` 具体值（build.gradle.kts:39 委托给 Flutter）及 Android 16+ `ACCESS_LOCAL_NETWORK` 实际强制时间线——影响 D5 风险 1 的紧迫度；本次未运行 flutter 命令（只读约束），未确认。
2. privacyPolicy.md 资产文本来源（参考版资产可否直接取用）——需用户决策，非代码问题。
3. D1 各决策点（D1-a~f）与 D5 决策点（D5-a~c）——按任务要求分别写明两版做法，未代选。

---

编写者：调研子代理
日期：2026-12-27
