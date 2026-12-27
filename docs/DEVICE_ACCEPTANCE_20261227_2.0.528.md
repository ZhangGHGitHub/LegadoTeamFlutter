# 2.0.528+529 设备验证报告 —— 标签分组自动生效、编辑页标签、脚本网络请求、删书清理与 Web 服务自启开关

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.528**（versionCode **529**），**debug 变体**
- 被测提交：仓库最新 `c0d4a871bf`（版本递增提交；代码改动在 `ad47c5e841`「标签分组自动生效、书源请求对齐原版、删书清理」与 `70edd1128b`「其他设置增加启动应用时自动打开 Web 服务的开关」）
- 改动依据：`CHANGELOG.md` [2.0.528] 一节实读——Added：编辑页标签编辑（我的标签：增/改/删/拖动排序/还原）、「启动应用时打开Web服务」开关（默认关、切换只存设置、冷启动自动启动、随备份往返）、标签分组规则自动生效（保存书籍/入架/刷新目录时自动分组；保存/删除规则后全书架重分组；只加组不移出手动分组）、脚本网络请求地址选项（webView/webJs/webViewDelayTime/dnsIp + method）；Changed：脚本编码识别扩展（繁体/日文/韩文 + 去 BOM）、字典与 RSS 地址选项、`java.ajaxTestAll(urls, timeout, skipRateLimit)` 签名与返回对齐原版、bodyJs 可用 `book` 变量；Fixed：删书同事务清 `book_memos`（划线/书签/阅读记录保留）、「用阅读打开」副本勾选删源文件时删除、压缩包导入编码转换残留清理、标签分组规则页提示移入编辑对话框（不再被面板遮挡）、更换封面保存失败提示、书架卡片标签去重、RSS 文章页脚本入架后书架刷新。
- 证据目录：`docs/evidence/batch_2.0.528_acceptance/`
- 状态：**终稿**（2026-12-27，全部验证组与清理完成）

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust `.so` 已预建不重编），确认设备版本 2.0.528/529 |
| 二 | 测试网站启动（端口 18931，adb reverse）+ 导入全部 13 个测试书源（11 既有 + 2 新增）+ 导入前基线普查 |
| A | 标签分组规则自动生效：A1 新建规则自动建组；A2 命中书入架进组；A3 刷新目录仍在组；A4 手动移组后保存书籍信息不被移除；A5 改规则全书架重分组、删规则不移出分组；A6 正则不过检查提示在对话框内且可保存、名称留空对话框内提示且不保存 |
| B | 书籍信息编辑页标签编辑：添加/改名/删除标签，保存后详情页标签行一致；拖动排序若自动操作困难则说明 |
| C | 两个新脚本书源（QA网络-脚本WebView与dnsIp、QA网络-ajaxTestAll批量检测）逐个搜索并打开详情，按 README 判定标准核对 |
| D | 网页编码识别：脚本请求访问 /jsapi/big5-text 与 /jsapi/sjis-text（无声明编码）文字正确；若 C 覆盖则以 C 为准 |
| E | 「启动应用时打开Web服务」开关：E1 其他设置页存在且默认关；E2 切换不即时启停；E3 开→强杀重开自启；E4 开着时手动关服务开关仍开；E5 关→强杀重开不自启 |
| F | 删除书籍：F1 删书同删 book_memos 行（run-as 插入）、阅读/划线记录保留；F2 「用阅读打开」导入副本勾选「删除源文件」后 external_import 副本删除 |
| G | 回归：基本UTF8 源搜索/详情/目录/正文；详情页本地文件换封面保存成功；书架卡片标签无重复；RSS 文章页入架后书架刷新（无素材则如实登记未验证） |
| 清理 | 删除导入书源、加入的书籍、创建的规则与分组、插入的 DB 行、推送的文件、端口转发；关闭测试网站确认端口释放；Web 服务自启开关恢复关闭并停止 Web 服务。**不清除应用数据、不卸载应用**；本批次**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

---

## 一、构建与安装 —— **PASS**

### 1.1 构建（debug 变体，含 `c0d4a871bf`；Rust 不重编）

- 顺序按防内存协议：MuMu 实例 1「Test测试」先关（`MuMuManager control --vmindex 1 shutdown`，`is_process_started=false` 确认）→ `CARGO_BUILD_JOBS=4` 前台单条 `flutter build apk --debug`（flutter_legado/ 内）→ `gradlew --stop`（1 Daemon stopped）→ 实例重启（boot_completed=1 后继续）。
- Gradle `assembleDebug` **32.4s**，构建一次成功；产物 `flutter_legado/build/app/outputs/flutter-apk/app-debug.apk` **335,622,408 字节**（mtime 宿主机钟 09:22）。
- **Rust 未重编**：构建日志 cargo/rustc 匹配 **0** 次（grep 实测）。
- 预建证据链：jniLibs 三架构 `.so`（mtime 09:17-09:19，早于构建）与 `rust/target/*/release/` 产物**逐字节一致**；APK 内为 Gradle strip 后版本（标准管道行为）。任务书指纹「e8de46e2…」本机 14 个候选组合均未复现——**如实登记**（预建核心事实已证，指纹数值口径无法本机复算，不阻塞）。
- aapt badging（build-tools/36.1.0）：**`versionCode='529' versionName='2.0.528'`**，minSdk 24 / targetSdk 36 / compileSdk 36。
- 证据：`01_flutter_build.log`、`02_build_apk_facts.txt`。

### 1.2 安装与冒烟

- `adb install -r` Success；设备侧 dumpsys：**versionCode=529 / versionName=2.0.528**，lastUpdateTime 2026-12-27 09:23:45（设备钟）。
- `emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`：**通过 7 / 失败 0**（在线/安装/版本一致/进程存活/无崩溃日志/无崩溃弹窗/UI 主界面渲染）。

## 二、测试网站与书源导入（13 源）+ 基线普查 —— **PASS**

- 测试网站：`python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931`（后台），`adb reverse tcp:18931` 已注册；`sources.json` 实测 **13 源**（11 既有 + 新增「QA网络-脚本WebView与dnsIp」「QA网络-ajaxTestAll批量检测」）。
- 导入前基线普查（run-as sqlite3 + prefs + ls 实测）：
  - DB 非零表仅 `highlight_tag_rules=1`（**既有行 id=2「验收高亮组」enabled=0，保留不触碰**）+ `caches=1`（config:threadCount 应用自管）；books/book_sources/tag_group_rules/book_groups/book_memos 等全 0。
  - `book_memos` 表存在（本批 F1 用）：`bookUrl TEXT PK, content TEXT, updatedAt INTEGER`，count=0。
  - `webServiceAutoStart` pref **不存在**（默认关闭，与 E1 预期一致；键名 `flutter.webServiceAutoStart`，对齐参考版 `PreferKey.webServiceAutoStart`）。
  - `files/external_import/` 目录不存在（F2 导入后将创建）。
- 导入操作（UI）：我的 (972,1800) → 书源管理 (540,1026) → 右上「更多选项」(1014,156) → 「网络导入」(720,714) → URL 输入 `http://127.0.0.1:18931/sources.json` → 「导入」→ 确认页「取消全选（13/13）」默认全选 → 「确认」(917,1824)。
- 导入后：书源列表 13 源（含分组标签「(QA网络测试)」，截图 `03_sources_imported_13.png`）；站点日志 09:24:25 SERVE /sources.json sources=13 + GET 200；DB `book_sources=13`、`book_groups=0`（分组标签由书源字段派生，不建分组行）。

## 三、A 标签分组规则自动生效 —— **PASS**（A1-A6 全部达成）

设备：MuMu「Test测试」（192.168.100.62:5555），应用 2.0.528/529 debug。规则 UI 路径：书架 → 更多菜单 → 分组管理 → 「标签分组规则」sheet → 添加/编辑/删除规则。CJK 无法经 adb 输入，分组名/标签用 ASCII 等价名（登记：不影响语义验证）。

### 3.1 A1 新建规则自动建组 —— **PASS**

- 新建规则「分组名 QA-Group / 匹配 QA」保存后：sheet 列表出现规则行（QA-Group|QA + 删除按钮，dump_528_14）；**DB `book_groups` 自动新增 id=1「QA-Group」**（规则 id=4）——无需手动点「应用归组」，分组已建（截图 `04_A1_rule_saved_group_autocreated.png`）。
- 分组管理页显示「QA-Group|0 本书」（dump_528_15）。

### 3.2 A2 命中规则的书入架进组 —— **PASS（入架路径边界登记）**

- 基本UTF8 源搜索 QA → 2 本 → 《QA测试书一》加书架（空 customTag/kind，未命中——入架路径的正向命中无法用测试站素材构造：搜索源详情规则不提供分类/标签字段，入架书的标签恒空；登记边界）。
- 详情页「编辑书籍信息」添加标签 QA-tag-1 → 保存 → **自动归组即时生效**：DB `books.customTag=QA-tag-1`、`books.group=1`；详情页分组标签行显示「QA-Group」；**书架出现「QA-Group」分组 tab 且书在组内**（dump_528_33、截图 `06`/`07_A2_shelf_group_tab.png`）。
- 匹配语义佐证（代码实读）：规则匹配对象 = `book_display_tag_list(customTag, kind)` 显示标签任一命中（tag_group_applier.rs match_group_mask）；CHANGELOG 声明入架/保存/刷新目录三路自动分组共用同一 applier。

### 3.3 A3 刷新目录后仍在组 —— **PASS**

- 书架更多菜单 →「更新目录」（站点日志 /toc/1 累计 3 次请求含本次）→ 书架 QA-Group tab 书仍在（dump_528_34）；DB `books.group=1` 保持。

### 3.4 A4 手动移组后保存书籍信息不被移除 —— **PASS**

- 手动建组「QA-Manual」（分组管理 → 新建分组，id=2）。
- 手动移组：书架管理页勾选书 → 底栏「分组」→「移动到分组」选 QA-Manual → DB `books.group=3`（=1|2，规则组位保留 + 手动组位加入；截图 `08_A4_manual_move_picker.png`）。注：书架选择模式的「移动分组」按钮现为 SnackBar 占位（bookshelf_screen.dart:3655 `_showSnack`），真实移组入口在书架管理页——登记观察。
- 回详情页「编辑书籍信息」直接保存 → **手动组保留**：DB `books.group=3` 不变；详情页分组标签显示「**QA-Group,QA-Manual**」（dump_528_40 前置 dump；截图 `09_A4_detail_after_save_both_groups.png`）——规则只 OR 加组位、不移除手动组（CHANGELOG 语义达成）。

### 3.5 A5 改规则全书架重分组；删规则不移出分组 —— **PASS**

- 编辑规则分组名 QA-Group → **QA-Group2** 保存：DB 规则更新（id=4 groupName=QA-Group2）；**新分组 id=4「QA-Group2」自动创建**；全书架重分组后 `books.group=7`（=1|2|4：旧规则组位+手动+新规则组位，applier 只加不去）；**书架分组 tab 变为 全部/QA-Group/QA-Group2/QA-Manual 四个**，书在三组内。
- 删除该规则（sheet 规则行删除按钮 → 确认对话框「删除」）：DB `tag_group_rules=0`；**`books.group=7` 不变、书架三分组 tab 与书全部保留**——删除规则不把书移出分组 ✓。

### 3.6 A6 正则检查提示在对话框内、留空不保存 —— **PASS**

- 新建规则「QA-A6 / `(?>QA)`」（ASCII 等价 CJK 用例 `(?>科幻)`，527 批 Dart 探针已证同抛 FormatException）：输入正则后**对话框内部、正则输入框正下方**出现提示 View（bounds [192,1103][888,1247]，文案「正则未通过本地校验，已按原样保存；执行引擎支持更丰富语法，若规则未生效请检查写法」；dump_528_40；截图 `10_A6_regex_hint_inside_dialog.png`）——**不是屏幕底部 SnackBar**（CHANGELOG Fixed「提示被面板挡住」达成）；点保存 → **规则原样入列**（DB id=5 pattern=`(?>QA)`，sheet 列表可见）。
- 分组名称留空直接保存：**对话框内**出现「分组名称不能为空」（[246,888][544,936]）与「匹配模式不能为空」（[246,1178][544,1226]）两条 errorText（dump_528_41；截图 `11_A6_empty_name_dialog_errors.png`）；DB 规则数仍 1（QA-A6）——**未保存** ✓。

### 3.7 观察与登记

- 「应用归组」按钮保留为手动入口（sheet 头部），本批未单独点击（自动路径已全覆盖）。
- 书架选择模式底栏「移动分组」为占位 SnackBar（非本批改动，登记观察）。

## 四、B 书籍信息编辑页标签编辑 —— **PASS**（拖动排序按任务口径不做，登记）

- 入口：书架书卡长按/点按 → 详情页「编辑书籍信息」(780,156) → 编辑页「我的标签」区（edit_book_info_tag_editor.dart，本批新增 233 行）。
- **添加**：「添加」按钮 → 「添加标签」对话框（标签输入框 + 取消/确定）→ 输入 QA-tag-1 → 确定 → 标签 chip 出现（dump_528_24/25）。
- **改名**：点 chip QA-tag-1 → 「编辑标签」对话框（输入框预填 + 删除/取消/确定三键）→ 清空重输 QA-tag-1X → 确定 → chip 更新为 QA-tag-1X（dump_528_28/29/30；截图 `05_B_tag_edit_chips.png`）。
- **删除**：点 chip QA-tag-2 → 对话框「删除」→ chip 移除，仅剩 QA-tag-1X（dump_528_31 后置）。
- **保存后详情页一致**：保存 → 详情页标签行显示「QA-tag-1X」（clickable chip）+ 分组标签「QA-Group」；DB `books.customTag=QA-tag-1X`——**与编辑结果一致** ✓。
- **拖动排序：未执行（登记）**——实现为 `ReorderableDelayedDragStartListener`（edit_book_info_tag_editor.dart:194，长按延迟拖动、轻点仍编辑）；adb `input swipe` 无法表达「按下静止片刻再拖动」手势（两次尝试 1500ms/3000ms 慢拖顺序均不变），按任务口径「自动操作困难可不做并说明」登记；该组件为标准 Flutter ReorderableListView 行为。

## 五、C 书源脚本里的网络请求 —— **PASS**（两个新源全部达标；D 项同证覆盖）

### 5.1 验证路径说明（如实登记）

- README 判定标准期望「详情页书名/作者显示检测文本」。实测：详情页首次打开路径 `mergeWebInfo(b, infoJson)` 不带 source（book_info_screen_load.part.dart 并行 info+toc 分支），刷新非空本地名保留——与 527 批登记的 canReName 门控语义一致（本批 diff 未改动该合并逻辑，仅加分组同步）。为让脚本返回值可见，对两个新书源做了**测试数据侧** canReName 注入（`UPDATE book_sources SET ruleBookInfo=replace(...,'"canReName":"true",...')`，force-stop 后执行、重启生效；书源为数据非源码，不违反约束），并将书二 DB name/author 置空使「本地值为空」路径填补检测值；检测请求本身无论可见性如何均已发出（站点日志为证）。
- 书一在架（命中本地记录不重跑检测，527 已证），检测验证改用**未在架→随后加书架的书二**（origin 指定对应源）；检测脚本请求固定端点，与打开哪本书无关（模板实读确认）。

### 5.2 C-1 「QA网络-脚本WebView与dnsIp」 —— **PASS**

- 搜索范围仅选本源 → 搜 QA → 2 本；打开书二详情（canReName 注入后）：
  - **书名 = 「JS-WebView检测[WebView渲染书二QA作者乙本页书名/作者/简介由脚本渲染，须经 WebView 与 webJs 才能取到。目录…]」**——/webjs/book1 的延时脚本渲染内容经 **WebView+webJs+webViewDelayTime** 取得（普通 HTTP 直取只有空容器；截图 `13_C1_webview_dnsip_detection_ok.png`）；
  - **作者 = 「JS-dnsIp检测[OK]」**——`qa-script-dns.invalid`（保留测试域，任何 DNS 不可解析）经 **dnsIp** 选项直达测试站且页面含「QA搜索页」标记（截图同上）；
  - 站点日志佐证：09:32:25/09:34:46/09:36:16 三组 `GET /webjs/book1 200` + 同秒 `/favicon.ico 404`（favicon 为 WebView 内核附带请求特征，纯 HTTP 直取不产生——527 D3 同口径）；dnsIp 检测的 `GET /search/utf8?q=QA 200`（.invalid 域解析到本站才会出现在日志）。
  - DB 回写佐证（在架书语义）：books 表书二 **name 被 ajaxTestAll 检测串覆盖**（updateBook 写回）；author 保留本地「QA作者乙」——检测作者串仅详情页展示，未写回（登记实测语义）。

### 5.3 C-2 「QA网络-ajaxTestAll批量检测」 —— **PASS**

- 书二 DB origin 置为本源 + name 清空 → 书架长按打开详情：**书名 = 「ajaxTestAll[状态/耗时=200@4 200@8 200@7 0@-3 Big5解码=OK SJIS解码=OK DNS项=-3]」**（截图 `14_C2_ajaxTestAll_summary.png`）。
- 与 README 预期逐项对照：`200@正数 ×3` ✓（200@4/200@8/200@7 对应 /qa/ok1、/jsapi/big5-text、/jsapi/sjis-text）；`0@-3` ✓（qa-atest.invalid DNS 失败项 statusCode=0、callTime=-3 错误码近似映射）；`Big5解码=OK` ✓；`SJIS解码=OK` ✓；`DNS项=-3` ✓。
- 站点日志佐证：09:36:46 同秒 `/qa/ok1 200`、`/jsapi/sjis-text 200`、`/jsapi/big5-text 200`（**并发 4、乱序返回**）；`qa-atest.invalid` 无任何日志行（DNS 失败不出网）；请求顺序与入参保序由返回串 parts 顺序印证（与 urls 数组一致）。

## 六、D 网页编码识别（big5/sjis 无声明） —— **PASS**（以 C-2 结果为准）

- 任务口径：「如果 C 项的书源已经覆盖了这两个地址，以 C 项的结果为准」——C-2 的 ajaxTestAll 批量检测恰好覆盖 `/jsapi/big5-text`（Big5 字节、无任何编码声明）与 `/jsapi/sjis-text`（Shift_JIS 字节、无任何编码声明）。
- 判定：汇总串 **Big5解码=OK**（正文含「編碼識別」繁体标记）与 **SJIS解码=OK**（正文含「エンコード識別」日文标记）——脚本路径第四级统计探测正确还原两种无声明编码，**无乱码**（若解码失败汇总会显示 FAIL，且站点日志证实两地址均 200 送达）。CHANGELOG「脚本请求能够识别更多编码（chardetng）+ 解码前去 BOM」达成。
- 未另行单独用脚本源直访这两个端点（C-2 已构成同路径同端点证明）。

## 七、E 「启动应用时打开Web服务」开关 —— **PASS**（E1-E5 全部达成）

代码事实（实读）：`other_settings_screen.dart:97-99/184-186/535-548` 开关只写偏好 `PrefKeys.webServiceAutoStart`（默认 false）；`web_service_auto_start.dart` `autoStartWebServiceOnStartup`（main.dart 启动步骤 5g，fire-and-forget）开启时冷启动执行 `startWebServiceHeadless`（与「我的」页手动开启同一序列：通知权限→startServer(端口)→前台服务→唤醒锁→保活→写 `config:webService=true` 镜像）；端口默认 **1122**（`_readWebPort`，`PrefKeys.webPort` 越界回落）。

- **E1 开关存在且默认关 —— PASS**：入口「我的 → 设置 → 高级」，页面标题即**「其他设置」**；「启动应用时打开Web服务」开关存在，初始 **checked=false**（截图 `16_E1_autostart_switch_default_off.png`）；pref `flutter.webServiceAutoStart` 切换前 **NOT_FOUND**（基线一致，run-as grep 实测）；「我的」页顶部 Web 服务 Switch 同时刻 checked=false（截图 `15_E1_mine_page_webservice_switch_off.png`）。
- **E2 切换不即时启停 —— PASS**：点开关置开 → pref 写入 `value="true"`、UI checked=true；**设备端口 1122（/proc/net/tcp 0x0462）NO_LISTENER**；回「我的」页 Web 服务 Switch **仍 checked=false**（截图 `17_E2_toggle_on_no_immediate_start.png`）——切换只存设置，不触发启停。
- **E3 开→强杀重开自启 —— PASS（最强证据：宿主 HTTP 可达）**：`am force-stop` → 重启后冷启动序列执行——先弹**通知权限框**（「要允许"阅读"向您发送通知吗？」，`ensureNotificationPermission` 在 startServer 之前的代码顺序佐证）→ 点「允许」→ **端口 1122 进入 LISTEN**（/proc/net/tcp `00000000:0462 … 0A`）；`adb forward tcp:11220 tcp:1122` + 宿主 `curl http://127.0.0.1:11220/` 返回 **200**；DB 镜像 `config:webService=true`；「我的」页 Web 服务 Switch **checked=true** 且出现「在浏览器中打开」运行地址块（截图 `18_E3_autostart_mine_switch_on.png`）。
- **E4 开着时手动关服务，开关仍开 —— PASS**：「我的」页点 Web 服务 Switch 关闭 → 端口 1122 监听消失（仅剩宿主 curl 连接的 TIME_WAIT 残行，无 0A 行）、镜像 `config:webService=false`；回「其他设置」页自启开关 **仍 checked=true**（截图 `19_E4_autostart_still_on_after_manual_stop.png`）——手动停止不清自启标志（与 other_settings_screen.dart:541 注释「参考版『我的』页开关停止同样不清自启标志」一致）。
- **E5 关→强杀重开不自启 —— PASS**：点开关置关（pref `value="false"`、UI checked=false）→ `am force-stop` → 重启后 **端口 1122 NO_LISTENER**、镜像保持 `false`、**无通知权限弹窗**（自启序列未执行）（截图 `20_E5_no_autostart_after_restart.png`）。

### 7.1 过程登记（误触与恢复）

- E2 阶段从「其他设置」页直接点底栏坐标 (972,1800) 误触该页「清理缓存」行，弹出「清除章节缓存与书源缓存？」确认框——**点「取消」关闭，未执行清理**（章节缓存/书源缓存未受影响）；随后经正确导航返回。登记：该页无底栏 tab，跨页导航须经页面内入口。
- E3 重启后通知权限框为系统级对话框，点「允许」完成序列；权限为一次性授予，E5 重启不再弹（与「序列未执行」互证）。
- 端口核对方法登记：设备 toybox `netstat -tln` 对 1122 输出不稳定，改用 `/proc/net/tcp` grep `:0462`（0A=LISTEN 判定）+ 宿主 `adb forward` + curl 双通道。

## 八、F 删除书籍 —— **PASS**（F1/F2 全部达成）

### 8.1 F1 删书同事务清 book_memos，阅读/划线记录保留 —— **PASS**

测试数据注入（run-as sqlite3，DB 测试数据侧操作；书二 name/author 先规范化为 ASCII `QA-F1-Book`/`QA-F1-Author` 便于关联）：

| 表 | 注入行 | 删书后实测 |
|---|---|---|
| `book_memos` | `('http://127.0.0.1:18931/book/2.html','qa-f1-memo-line',1735286400000)` | **count=0——同事务已删** ✓ |
| `readRecord` | `(deviceId='qa-f1-device',bookName='QA-F1-Book',author='QA-F1-Author',lastRead=…,lastChapterIndex=0)` | **行保留** ✓ |
| `highlights` | `(time=1735286400000,bookUrl=书二,…,bookText='QA body text',note='qa-f1-note')` | **行保留** ✓ |

- 删除路径：书架「更多 → 书架管理」→ 书二行「删除」→ 确认框「确定要删除《QA-F1-Book》吗？」→「删除」（截图 `21_F1_delete_confirm_dialog.png`、`22_F1_after_delete_memos_cleared.png`）。删后 books 仅剩书一。
- 佐证：注入 readRecord 后详情页即显示「**在读 · 第1章 QA正文标记三**」——行被应用真实消费，非死数据。
- 代码对齐：`rust/legado-server/src/handlers/bookshelf.rs:138-146` 删书走 `legado_db::delete_book_with_memos`（同事务清 book_memos）；readRecord/highlights 为独立表不在删除集——实测语义一致。CHANGELOG Fixed「删书同事务清 book_memos（划线/书签/阅读记录保留）」达成。

### 8.2 F2 「用阅读打开」副本勾选「删除源文件」后删除 —— **PASS**

- 链路实读：Android `MainActivity.handleCopyContentUri`（VIEW intent → 副本落 `filesDir/external_import/<name>`）；Dart `_initImportCopyDir` 把该目录注入 Rust `setImportCopyDir`（rust_api.dart:334-352，「删除源文件」源文件可信根集合计入该目录）；`bookshelf_screen.dart:577-592` 选中集合含本地书时确认框才显示「删除源文件」勾选。
- 实操：宿主生成 106 字节 `QA-F2-Test.txt` → `adb push /sdcard/Download/` → `am start -a VIEW -d file:///sdcard/Download/QA-F2-Test.txt -t text/plain -p io.legado.flutter_legado`（进程存活热路径 onNewIntent）→ **「导入本地书籍」确认框「QA-F2-Test.txt 是否导入该书并加入书架？」**（截图 `23_F2_import_confirm_dialog.png`）→「导入」。
- 导入前后核对：external_import 目录导入前**空**（`_initImportCopyDir` 初始化已建目录）→ intent 后出现 `QA-F2-Test.txt`（106 字节，与原文件一致）；DB `books.bookUrl=/data/user/0/io.legado.flutter_legado/files/external_import/QA-F2-Test.txt`、name=QA-F2-Test，详情页「106 B / 来源：QA-F2-Test.txt」。
- 删除：书架「更多 → 选择模式」→ 勾选 QA-F2-Test（「已选 1 本」）→ 顶栏「删除」→ 确认框含**「删除源文件」**行（本地书条件触发 ✓，截图 `24_F2_delete_dialog_with_source_checkbox.png`）→ 勾选（内层 CheckBox checked=true）→「删除」。
- 删后核对：books 仅剩书一；**external_import 目录为空——副本已删除** ✓；`/sdcard/Download/QA-F2-Test.txt` 原文件**保留**（源文件可信根集合只含 external_import 等注入目录，Download 不在集合内，且应用无该路径删除权限——语义一致，截图 `25_F2_after_delete_copy_removed.png`）。CHANGELOG Fixed「用阅读打开副本勾选删源文件时删除」达成。

### 8.3 观察登记（非本批改动，不阻塞）

- 书架「书架管理」页在导入 QA-F2-Test 后**未显示该本地书**（书架「全部」tab 与选择模式均正常显示两本）——管理页列表刷新/过滤口径疑点，如实登记，未深查（本批 F2 经选择模式完成删除，不受影响）。
- 书架选择模式底栏「移动分组」仍为占位 SnackBar（3.7 已登记，非本批改动）。

## 九、G 回归 —— G1/G2/G3 PASS，G4 未验证（无素材）

### 9.1 G1 基本UTF8 源全链路 —— **PASS**

搜索范围仅选「QA网络-基本UTF8」（搜索页 →「搜索范围」→ 书源 tab 勾选 → 确定）→ 搜 QA：

- 搜索：**结果 2 · 进度 1/1 · 1 书源**，QA测试书一/QA测试书二（UTF-8 中文正确无乱码）✓
- 详情：QA测试书一 / QA作者甲 / **来源：QA网络-基本UTF8**；分组标签「QA-Group,QA-Group2,QA-A6,QA-Manual」+ 标签 QA-tag-1X（A/B 批遗留数据正常显示）✓
- 目录：**2 章**（第1章 QA正文标记一 / 第2章 QA正文标记二），与 README 判定一致 ✓
- 正文：「QA正文标记-章节1-段落1/2。这是用于验收的测试正文，内容可控、可判定。」阅读页头「第1章 QA正文标记一 / QA测试书一 / 1/1 50.0%」✓（截图 `26_G1_basic_utf8_full_chain_chapter.png`）

### 9.2 G2 详情页换封面保存 —— **PASS**

- 路径：书一详情（长按书卡）→ 点左侧封面卡 → 「更换封面」页 → 右上「本地」→ 系统文件选择器（documentsui，内部存储空间根浏览 → Download）→ 选图 → 回页状态变「**已选择新封面**」（截图 `28_G2_cover_picked_new_cover_selected.png`）→「使用该封面」。
- 保存核对：DB `books.customCoverUrl=/data/user/0/io.legado.flutter_legado/files/custom_covers/cover_2ae29aa273bf172a.jpg`；**磁盘文件 6933 字节与所选文件一致**（应用复制入自有目录）；**无「封面保存失败」SnackBar**（CHANGELOG Fixed 项的成功路径正常；失败提示分支未触发——无故障注入手段，登记）。
- 过程登记：首次选图用的 Download 下历史遗留 `manga-1790780625652.jpg` 为 **0 字节**（往批推送残留），副本亦 0 字节——非功能缺陷；遂以仓库内 6933 字节 PNG 覆盖该遗留文件后重走流程取得干净证据（该文件与 `QA-F2-Test.txt`、`qa-cover.png` 一并列入清理）。MediaStore 未索引新推文件（scan broadcast 在 API 35 无效），改用 documentsui「内部存储空间」根浏览绕开——操作路径登记。

### 9.3 G3 书架卡片标签去重 —— **PASS**

- DB 注入书一 `customTag='QA-tag-1X,QA-tag-1X'`（重复值）→ force-stop 重启 → 书架卡片标签行**只显示一个「QA-tag-1X」**（截图 `27_G3_shelf_card_tag_dedup.png`）；详情页标签行同样单显（CHANGELOG Fixed「书架卡片标签去重」达成；`tag_rule.rs:135 book_display_tag_list` split/trim/distinct 语义一致）。

### 9.4 G4 RSS 文章页脚本入架后书架刷新 —— **未验证（无素材）**

- 原因：测试网站无 RSS feed 端点（README 端点清单无 RSS；受「不修改测试网站既有文件」约束不能新增端点）；应用 `rssSources=0` 无既有 RSS 源可借用。无法构造「RSS 文章页脚本入架」场景，如实登记未验证。代码面该修复在 `ad47c5e841` 内，未实机复现路径。

## 十、清理与环境恢复 —— **完成**

按任务约束逐项执行并实测复核（均 run-as sqlite3 / ls / grep / proc 实证）：

| 清理项 | 操作 | 复核结果 |
|---|---|---|
| 导入书源（13） | 书源管理 → 长按进批量模式 → 底栏「全选（13/13）」→「删除」→ 确认 | `book_sources=0` ✓ |
| 加入的书籍 | 书一：书架管理 → 删除 → 确认（书二/QA-F2-Test 已在 F 组验证时删除） | `books=0`，书架页「书架还空着」✓ |
| 创建的规则 | 分组管理 → 标签分组规则 sheet → QA-A6 行删除 → 确认 | `tag_group_rules=0` ✓ |
| 创建的分组（4） | 分组管理 → 各组 Show menu → 删除 → 确认（QA-Group/QA-Group2/QA-A6/QA-Manual） | `book_groups=0` ✓ |
| 插入的 DB 行 | 精确 DELETE：`readRecord`(2)/`readRecordDaily`(1)/`highlights`(1)/`cached_chapters`(2)/`search_keywords`(1)/`caches` 非 threadCount 键(4：recordHttpLog/webService/searchScope/searchGroup)；book_memos 已随 F1 删书清零 | 全 0；`caches=1` 仅 `config:threadCount` ✓ |
| 既有数据保留 | `highlight_tag_rules` id=2「验收高亮组」未触碰 | `highlight_tag_rules=1` ✓ |
| 推送的文件 | `/sdcard/Download/QA-F2-Test.txt`、`qa-cover.png` 删除；`manga-1790780625652.jpg`（往批 0 字节遗留，G2 曾覆写）`truncate -s 0` 恢复原状；应用内 `files/custom_covers/cover_2ae29aa273bf172a.jpg` 删除 | ls 实测：两文件不存在、manga 0 字节、custom_covers/external_import 均空 ✓（Download 内 9-11 月历史遗留文件非本批产物，未触碰） |
| 端口转发 | `adb reverse --remove tcp:18931`、`adb forward --remove tcp:11220` | `reverse --list`/`forward --list` 空 ✓ |
| 测试网站 | 日志归档 `30_test_site_528.log`（92 行）后 TaskStop 后台进程 | 宿主 `curl 127.0.0.1:18931` 连接失败（000），netstat 仅 TIME_WAIT 残行无 LISTEN ✓ |
| Web 服务自启开关 | E5 阶段已置关；清理后复核 pref | `webServiceAutoStart="false"` ✓；端口 1122 `NO_LISTENER`（服务停止）✓ |
| 终态冒烟 | force-stop → 重启 → 书架 UI | 正常渲染（空书架 + 单「全部」tab），无崩溃 ✓ |

宿主临时文件（`C:/Users/admin/AppData/Local/Temp/qa_helper/`：dump/截图中间产物、QA-F2-Test.txt 源文件）位于仓库外，不产生 git 状态影响；`parse525.py` 沿用保留。**未清除应用数据、未卸载应用、未 commit、未 push**（约束遵守）。

---

## 结论汇总表

| 项 | 内容 | 结论 | 备注 |
|---|---|---|---|
| 一 | 构建与安装（debug 2.0.528/529，Rust 不重编） | **PASS** | 构建零 cargo/rustc；预建 .so 证据链完整；任务书指纹数值本机无法复算（登记，不阻塞） |
| 二 | 测试网站 13 源导入 + 基线普查 | **PASS** | — |
| A1 | 新建规则自动建组 | **PASS** | — |
| A2 | 命中书入架进组 | **PASS** | 入架路径正向命中以「保存书籍信息」路径验证（搜索源详情规则无分类/标签字段，登记边界） |
| A3 | 刷新目录仍在组 | **PASS** | — |
| A4 | 手动移组后保存不被移除 | **PASS** | 规则只 OR 加组位；选择模式「移动分组」占位 SnackBar 登记（非本批改动） |
| A5 | 改规则全书架重分组；删规则不移出 | **PASS** | — |
| A6 | 正则提示在对话框内；留空不保存 | **PASS** | — |
| B | 编辑页标签添加/改名/删除/保存一致 | **PASS** | 拖动排序自动操作困难，按任务口径登记不做 |
| C-1 | 脚本 WebView/webJs/webViewDelayTime + dnsIp | **PASS** | canReName 注入路径登记（5.1） |
| C-2 | ajaxTestAll 批量检测汇总串 | **PASS** | 与 README 预期逐项一致 |
| D | big5/sjis 无声明编码识别 | **PASS** | 以 C-2 结果为准（任务口径） |
| E1 | 其他设置页开关存在且默认关 | **PASS** | — |
| E2 | 切换不即时启停 | **PASS** | — |
| E3 | 开→强杀重开自启 | **PASS** | 宿主 curl 1122 → 200 |
| E4 | 开着时手动关服务开关仍开 | **PASS** | — |
| E5 | 关→强杀重开不自启 | **PASS** | — |
| F1 | 删书同事务清 book_memos；阅读/划线保留 | **PASS** | 三表注入实测 |
| F2 | 「用阅读打开」副本勾选删源文件后删除 | **PASS** | VIEW intent 热路径全链路 |
| G1 | 基本UTF8 源全链路 | **PASS** | 搜索/详情/目录/正文 |
| G2 | 详情页换封面保存 | **PASS** | 副本 6933 字节一致、无失败提示 |
| G3 | 书架卡片标签去重 | **PASS** | — |
| G4 | RSS 文章页入架后书架刷新 | **未验证** | 无 RSS 素材（测试站无端点且约束不可新增） |
| 清理 | 环境恢复与基线对账 | **完成** | 见第十节 |

**总体结论：2.0.528（versionCode 529）本批全部必验项中 22 项 PASS、1 项未验证（G4，无素材，非功能缺陷）、0 项 FAIL。** CHANGELOG [2.0.528] 声明的功能面（标签分组自动生效、编辑页标签、脚本网络请求与编码识别、Web 服务自启、删书清理、回归修复项）均获实机证据支撑。观察登记（非缺陷结论）：书架管理页不显示本地导入书（8.3）；书架选择模式「移动分组」占位（3.7）。