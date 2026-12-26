# 2.0.526+527 设备验证报告 —— 书源脚本 RAR 接口改用纯 Rust 库 `rars`（`f1e3c318d6`）基本回归

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.526**（versionCode **527**），**debug 变体**
- 被测提交：仓库最新 `213040aa3a`（= 版本递增 `213040aa3a` + 改动主体 `f1e3c318d6`「refactor(rust): 脚本引擎的 RAR 处理改用纯 Rust 库 rars」）
- 改动依据：`CHANGELOG.md` 2.0.526 一节 + `f1e3c318d6` 提交说明与 diff 实读——改动**仅涉及 `rust/legado-js/`**（脚本引擎 host_api：`archive_utils.rs` 主体 + `quickjs_impl.rs` 绑定 4 行）与测试夹具，**`rust/legado-book/`（RAR 书籍导入路径）未被触碰**；书源脚本 JS 接口名不变：`unrarFile(rarPath, outputPath?)`、`getRarStringContent(url, entry, charsetName?)`、`getRarByteArrayContent(url, entry)`；能力面扩大（RAR4 STORE/压缩/固实、RAR5 压缩/固实可读），安全限制与出错返回内容不变
- 证据目录：`docs/evidence/batch_2.0.526_acceptance/`
- 状态：**终稿**（全部项完成，清理复核通过）

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust `.so` 已预建不重编），确认设备版本 2.0.526/527 |
| 二 | 测试网站启动（端口 18931，adb reverse）+ 仅导入「基本UTF8」「WebView脚本页」两个书源 |
| A | RAR 书籍导入回归（导入路径代码未被本次改动触碰，确认未受影响）：仓库样本 `rar4_store.rar`（2.0.521 已验过）与 `rar5_compressed.rar`（带压缩 RAR5，本次新验）推送设备 → 「用阅读打开」（VIEW Intent）→ 压缩包导入对话框 → 导入 → 打开阅读 |
| B | 「WebView脚本页」书源搜索 `QA`：预期搜到两本书（2.0.524 修复项无回归） |
| C | 「基本UTF8」书源完整流程：搜索 → 详情 → 目录 → 正文，中文无乱码 |
| D | 书源脚本压缩包接口（本次改动主体）：测试书源中有调用规则则执行一次确认结果；没有则记未验证并说明原因（任务口径：不为此另构书源） |
| 清理 | 删除导入书源与验证中加的书籍；移除端口转发；关闭测试网站确认端口释放；删除推送到设备的测试文件。**不清除应用数据、不卸载应用** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

---

## 一、构建与安装 —— **PASS**

### 1.1 构建（debug 变体，含 `f1e3c318d6`；Rust 不重编）

- 顺序按防内存协议：实例先关（`MuMuManager.exe info -v 1` 实测 `is_process_started=true` → `control -v 1 shutdown` errcode 0 → 轮询 1 次至 `is_process_started=false`）→ `CARGO_BUILD_JOBS=4` 前台单条 `flutter build apk --debug`（flutter_legado/ 内，超时上限 600s）→ GradleDaemon 清理 → 再启动模拟器。构建期间未做其他事情。
- 构建窗口 **05:35:21 → 05:35:52**（宿主机钟），Gradle `assembleDebug` **27.3s**，`BUILD_EXIT=0`，**一次成功无超时重跑**。
- **Rust 未重编**：构建日志 cargo/rustc 匹配 **0** 次（grep 实测；任务说明 `.so` 已按当前源码预建，与日志一致）。
- 产物 `flutter_legado/build/app/outputs/flutter-apk/app-debug.apk`：**335,595,068 字节**，mtime 2026-12-27 05:35。
- aapt badging（build-tools/36.1.0）：**`versionCode='527' versionName='2.0.526'`**，minSdk 24 / targetSdk 36 / compileSdk 36。
- GradleDaemon 清理：检出命令行含 `GradleDaemon` 的 java 进程 1 个（PID 117288）→ `taskkill /F` → 复检计数 **0** → `control -v 1 launch`（errcode 0）→ 轮询至 `is_android_started=true`、`player_state=start_finished`。
- 连接：`MuMuManager sh -v 1 -c "ip addr show"` → guest wlan0 = **192.168.100.62**（与前批次相同）；`adb connect 192.168.100.62:5555` → already connected；`sys.boot_completed=1`；`id` → uid=2000(shell) 非 root。
- 证据：`01_flutter_build.log`、`02_build_apk_facts.txt`。

### 1.2 安装与冒烟（版本确认）

- `scripts/emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`：**7/7 PASS，退出码 0**（在线 / 复用 APK / 安装成功 / 已装版本与 pubspec 一致 2.0.526 / 进程存活 / 无崩溃日志 / 无历史崩溃弹窗 / UI 主界面正常——书架/发现/订阅/我的）。证据 `00_smoke_build_install.log`。
- 版本与安装时间双重确认：安装前 `versionCode=526 / 2.0.525、lastUpdateTime=05:06:35`（上批次遗留）→ 安装后 **`versionCode=527 / 2.0.526`、`lastUpdateTime=2026-12-27 05:37:30`**（已更新）；`firstInstallTime=2026-11-19 08:20:16` 未变（覆盖安装、数据保留、未卸载）。
- 注：设备钟与宿主机钟偏差约 +15s（设备 05:37:30 时宿主机 05:37:15），本报告时间线各按来源标注。
- 安装后未再运行任何构建命令。证据：`03_installed_version.txt`。

## 二、测试网站与书源导入（仅「基本UTF8」「WebView脚本页」两个） —— **PASS**

### 2.1 连接方式（与既往相同：adb reverse 端口转发）

- 测试网站（宿主机后台任务）：`python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931`，日志 `C:\Users\admin\AppData\Local\Temp\qa_helper\site_526.log`；宿主机自测 `curl http://127.0.0.1:18931/` → **200**。
- `adb -s 192.168.100.62:5555 reverse tcp:18931 tcp:18931` → 注册成功（`reverse --list` → `host-12 tcp:18931 tcp:18931`）。
- guest 隧道核验：guest 侧 `toybox nc 127.0.0.1 18931` 探测 → 站点日志 `[05:37:27] GET / HTTP/1.1 200`（隧道连通确证）。
- 导入前 DB 基线只读核验：book_sources=0、books=0、book_groups=0、chapters=0、readRecord=0、search_keywords=0——与上批次（2.0.525）清理终态一致，干净起点。

### 2.2 书源导入（确认页取消勾选，仅保留两个目标源）

- 路径：书架（空态「书架还空着」，与上批次清理终态一致）→ 我的 (972,1800) → 书源管理 (540,1026)（导入前确认「暂无书源」「全选（0/0）」）→ 右上角「更多选项」(1014,156) → **网络导入** (720,714) → 「从 URL 导入书源」对话框点输入框 (540,957) 输入 `http://127.0.0.1:18931/sources.json` → 「导入」(773,1173)。
- 确认页「导入书源」默认 **全选（11/11）**（证据 `04_import_confirm_page.png`；站点日志 `[QA-SITE 05:37:57] SERVE /sources.json sources=11` + `GET /sources.json 200`——应用经隧道实际拉取）。
- **仅保留两个目标源**：点「取消全选（11/11）」(317,1824) → 「全选（0/11）」、确认按钮变灰（clickable=false 实证）→ 点「QA网络-基本UTF8」行左侧 (300,372)（避开右侧「打开」按钮）→ 列表下滑一屏 → 点「QA网络-WebView脚本页」行左侧 (300,1595)（dump 定位行 bounds [48,1487][1032,1703]）→ 「**全选（2/11）**」（证据 `04b_confirm_two_selected.png`）→ 「确认」(917,1824)。
- 导入后：书源列表**仅 2 个**——「QA网络-基本UTF8|(QA网络测试)|开启」「QA网络-WebView脚本页|(QA网络测试)|开启」，底栏「全选（0/2）」（证据 `05_sources_list_after_import.png`）。
- DB 只读核验：`book_sources=2`，两行 URL 分别为 `http://127.0.0.1:18931/qa/basic-utf8`、`http://127.0.0.1:18931/qa/webview`。

## 三、A 项：RAR 书籍导入回归（导入路径未被本次改动触碰，确认未受影响） —— **PASS**

### 3.0 样本内容预查（任务要求「先查看样本里面是什么内容，再决定怎样判断结果」）

两个样本均取自仓库 `rust/legado-book/tests/fixtures/`，内容经**只读核查**仓库测试断言（`archive.rs` 单测 `test_rar4_store_and_compressed_import` / `test_rar5_compressed_and_solid_import`）与夹具 README（`rust/legado-js/tests/fixtures/README.md`）确认：

| 样本 | 大小 / sha256（宿主机=设备=README 三方一致） | 内容（测试断言口径） |
|---|---|---|
| `rar4_store.rar` | 104B / `86300203…26fd63` | 仅 1 个书籍文件 `rar_normal.txt` = 「RAR 回归中文正文 rar regression\n」（38B）；2.0.521 已验过 |
| `rar5_compressed.rar` | 281B / `ffd7fd5f…89d0d46` | 书籍文件过滤输出 `["第一章.txt", "第二部.epub"]`（另有非书籍条目 `notes.md` 应被过滤不列出/不解压）；`第一章.txt` = 「第一章 开始\n」×120（2040B）；`第二部.epub` = 「compressed epub payload 」×30（720B，**纯文本、非合法 EPUB 容器**——该夹具为 RAR 解压载荷测试而构造） |

判定口径据此确定：导入对话框应只列书籍文件（notes.md 不出现）；解压产物大小/内容应与上表逐字节一致；「第一章」应可入库阅读。`第二部.epub` 条目因内容非法（纯文本冒充 .epub）若导入失败属夹具特性，与 RAR 读取路径无关——不据此判 FAIL，如实登记。

### 3.1 样本 1：rar4_store.rar（2.0.521 同路径复验） —— PASS

- 推送 `/sdcard/Download/qa_rar4_store_526.rar`（设备侧 sha256 与宿主机/README 一致，104B）。
- 「用阅读打开」：`am start -a android.intent.action.VIEW -d file:///sdcard/Download/qa_rar4_store_526.rar -t application/octet-stream io.legado.flutter_legado` → 「压缩包导入」对话框正确列出 **rar_normal.txt**（默认勾选）+ TXT 编码 UTF-8 + 检测编码 + 「导入 (1)」（证据 `06_a_rar4_import_dialog.png`）。**无「不支持」提示**（与 2.0.521 一致）。
- 导入 → DB `books` += `rar_normal`（author 空、origin=loc_book、bookUrl=`…/app_flutter/archive_import/rar_normal.txt`）→ 书架显示「rar_normal」（证据 `07`）→ 点按封面进阅读器：正文「　　RAR 回归中文正文 rar regression」、第1章(1) 1/1 100.0%（证据 `08_a_rar4_reader.png`）；详情页 38 B / 来源 rar_normal.txt / 已在书架（dump 存档）。
- 与 2.0.521 验收结果逐项一致——**未被本次改动影响的导入路径（legado-book/`rars`）无回归**。

### 3.2 样本 2：rar5_compressed.rar（带压缩 RAR5，本次新验） —— PASS（附两项夹具特性观察）

- 推送 `/sdcard/Download/qa_rar5_compressed_526.rar`（281B，sha256 三方一致）→ 同法 VIEW Intent → 对话框列出 **第一章.txt 与 第二部.epub 两个书籍文件**（`notes.md` 未列出——书籍文件过滤生效），「导入 (2)」（证据 `09_a_rar5_import_dialog.png`）→ 导入。
- **解压产物逐字节核验**（`run-as` 实读 `app_flutter/archive_import/`）：`第一章.txt` **2040B**（=17B×120，与测试断言「第一章 开始\n」×120 一致，内容实读为正确中文）；`第二部.epub` **720B**（=24B×30，实读为纯文本「compressed epub payload …」，非 ZIP 容器）——**RAR5 压缩条目解码正确**。
- 「第一章」入库：DB `books` += 第一章（bookUrl=archive_import/第一章.txt）；书架与 rar_normal 并列显示（证据 `11_a_shelf_two_books.png`）；点按进阅读器正常打开无崩溃（证据 `12`）；详情页：来源 第一章.txt / 在读 · 第一章 开始 / 最新 · 第一章 开始 / **共 120 章**（证据 `14_a_ch1_detail.png`）；目录面板列出章节清单（证据 `13_a_ch1_toc.png`）。
- **观察①（非缺陷）**：阅读器正文显示「本章无正文」。原因：样本正文全部 120 行都是「第一章 开始」——每行都命中 TXT 目录规则的章节标题模式，标题之间没有正文，故被切分为 **120 章、每章正文为空**（DB chapters=120 实证，章名全部「第一章 开始」；目录面板可见连片同名章）。「本章无正文」是对空正文章节的正确渲染；该夹具本为 Rust 解压测试构造（非阅读排版用途），正是任务要求先查内容再定判定的原因。**导入与打开阅读链路本身全部正常。**
- **观察②（非缺陷，夹具特性）**：`第二部.epub` 条目未入库（DB 无此书）。原因：其内容为纯文本、非合法 EPUB，epub 导入解析拒绝——与 RAR 读取路径无关（同一压缩包内的 txt 已证明解压逐字节正确）。对话框机制经只读代码核查（`archive_import_dialog.dart`：解压后对选中文件逐个导入、失败计数并保留解压文件于 archive_import 供重试）与实测一致（DB 无此书 + 第二部.epub 留存 archive_import）。结果提示条未能截屏（dump 时对话框已关闭/SnackBar 已消失），如实登记；不影响判定。
- 残留登记（清理阶段处理）：archive_import/ 内 第一/二部解压产物与 rar_normal.txt（后者为在架书 rar_normal 的书籍文件本体，删书时按「删除源文件」处理）。

### 3.3 判定

- **A：PASS**——两个样本均经「用阅读打开」成功导入并打开阅读；未改动的导入路径在 2.0.526 上无回归；带压缩 RAR5 样本（此前只验过不带压缩样本）全链路正常。两项观察均为夹具内容特性，非应用缺陷。

## 四、B 项：「WebView脚本页」书源搜索 QA —— **PASS**（2.0.524 修复项无回归）

- 预期依据（只读核查测试网站与书源规则）：`/webjs/search` 页的书籍列表由页面脚本 **400ms 延时写入**（直接 HTTP 请求只能看到空的 `#qa-results` 容器）；书源 `searchUrl` 带高级选项 `{"webView":true,"webJs":"document.documentElement.outerHTML","webViewDelayTime":1500}`；脚本渲染的两本书为「WebView渲染书一·QA / QA作者甲」（bookUrl `/book/1.html`）与「WebView渲染书二·QA / QA作者乙」（bookUrl `/webjs/book1,…`）。
- 操作：书架 → 搜索 (900,168) → 「搜索范围」(882,156) → 「书源」页签 (778,994) → 点「QA网络-WebView脚本页」行 → dump `checked="true"` 实证勾选生效（基本UTF8 保持 `checked=false`）→ 「确定」(924,1812) → 搜索框输入 `QA` → 提交 → 等待 8s（覆盖 webViewDelayTime 1500ms + 页面脚本 400ms 延时）。
- 结果（证据 `15_b_webview_search_results.png` + dump `dump_526_30_b_results`）：**「结果 2 · 进度 1/1」**，搜索页范围芯片「**1 书源**」；两本书为「**WebView渲染书一·QA|1|QA作者甲**」「**WebView渲染书二·QA|1|QA作者乙**」——与页面脚本设计逐字一致。
- 隧道/渲染确证：站点日志 `[05:41:29] GET /webjs/search?q=QA 200`（直接请求该页 HTML 中无书籍列表元素，应用仍解析出两本 → **WebView 渲染 + webJs 取 DOM 路径生效**，即 2.0.524 修复的搜索路径无回归）。附带：站点日志同秒一条 `GET /favicon.ico 404`——WebView 内核对页面的常规附带请求，无害，如实登记。
- **判定：PASS**——预期「能搜索到两本书」达成。

## 五、C 项：「基本UTF8」书源完整流程（搜索 → 详情 → 目录 → 正文） —— **PASS**

### 5.1 搜索（范围切回基本UTF8）

- 搜索范围选择器 →「书源」页签 → 点「QA网络-基本UTF8」行 → dump `checked="true"` 实证（WebView脚本页行 `checked=false`）→「确定」。
- 确定后搜索页**自动重搜**（站点日志 `[05:42:01] GET /search/utf8?q=QA 200`——范围确为基本UTF8）：「**结果 2 · 进度 1/1**」+ 范围芯片「**1 书源**」+「**QA测试书一|QA作者甲**」「**QA测试书二|QA作者乙**」（证据 `16_c_basic_utf8_search_results.png`）。中文书名/作者无乱码。

### 5.2 详情

- 点 QA测试书一结果行 → 详情页完整渲染：书名 **QA测试书一** / 作者 **QA作者甲** / 来源：**QA网络-基本UTF8** / 换源 / 加书架（未在架语义正确）/ 查看目录 / 书源 / 阅读记录 / 共 2 章 | 未读 / 简介「**这是一本用于网络功能验收的 UTF-8 测试书。**」/ 阅读 FAB（证据 `17_c_detail_book1.png` + dump）。全部中文字段正确无乱码。
- 附带观察（非缺陷，既往一致）：从未读过的书详情显示「在读 · 第1章 QA正文标记一」内存态行（D-10 一致）。

### 5.3 目录

- 「查看目录」→ 目录页（标题 QA测试书一，目录/书签/标注三 Tab）：**第1章 QA正文标记一**、**第2章 QA正文标记二**（证据 `18_c_toc_book1.png`；站点日志 `/toc/1.html 200`）。章节名中文正确。

### 5.4 正文

- 点第1章 → 阅读器：标题栏「第1章 QA正文标记一|QA测试书一|1/1 50.0%」；正文「**　　QA正文标记-章节1-段落1。这是用于验收的测试正文，内容可控**…」（段落 1/2 两段均在屏）——与站点生成模板 `chapter_page_html`（「QA正文标记-章节{n}-段落{i}。这是用于验收的测试正文，内容可控、可判定。」）**逐字一致**（证据 `19_c_body_ch1.png`；站点日志 `/chapter/1.html 200`）。
- 返回 → 重进目录 → 点第2章：正文「QA正文标记-章节2-段落1/段落2…」同样逐字一致，进度 100.0%（证据 `20_c_body_ch2.png`；站点日志 `/chapter/2.html 200`）。
- 全程所有 dump 文本无任何乱码字符（无 U+FFCD/U+FFFD、无 mojibake 形态）。

### 5.5 交互与操作登记（均无数据副作用）

- 未在架书（QA测试书一）从阅读器返回时弹「**放入书架 / 是否将《QA测试书一》放入书架？**」对话框 → 点「取消」，书未入架（书架终态仍仅 第一章 + rar_normal，DB 佐证见清理节）——既有交互语义，登记为观察项。
- 范围选择器「确定」后一次点按 (540,1248) 落在自动重搜后的结果行上，误入 QA测试书二详情页（站点日志 `05:42:04 /book/2.html + /toc/2.html 200`）——无副作用，Back 返回结果页后按系统流程继续（书二详情顺带核验：QA作者乙/来源基本UTF8/共 1 章，正常）。

### 5.6 判定

- **C：PASS**——搜索、详情、目录、正文四环节全部正常，中文无乱码，正文与测试网站模板逐字一致。

## 六、D 项：书源脚本中的压缩包接口（本次改动主体） —— **未验证**（测试书源无调用规则，任务口径不另构书源）

- 本次改动的 JS 接口（只读核查 `rust/legado-js/src/host_api/quickjs_impl.rs` 绑定名）：**`unrarFile`**（:5491）、**`getRarStringContent`**（:5529）、**`getRarByteArrayContent`**（:5584）——书源规则/脚本中调用才会在设备上执行。
- 排查（grep 实证，存档 `21_d_archive_api_survey.txt`）：`scripts/booksource_test_site/sources/` 全部 **11 个**测试书源文件中 `unrar|getRar|get7z|getZip|getEpub` 匹配 **0 处**——没有任何测试书源规则调用压缩包相关接口。
- 唯一含 JS 的测试书源「QA网络-脚本请求一致性」（qa_js_api.json）：jsLib 仅定义 `qaAjax`/`qaEchoHeader`（`java.ajax` 网络请求辅助），与压缩包接口无关；该书源本次也未导入。
- 本次导入的两个书源均不涉及：「基本UTF8」为纯规则（无 JS）；「WebView脚本页」的 `webJs` 是 `document.documentElement.outerHTML` DOM 取文本脚本（B 项已验），非压缩包接口。
- **判定：未验证**。原因：测试书源中没有调用这些接口的规则，按任务口径「不需要为此另外构造书源」，故设备侧无执行路径可走。补充说明（非本轮验证结论）：接口行为在仓库内有 Rust 单元测试覆盖（`f1e3c318d6` 提交说明：新增 `test_unrar_file_rar4_support`、`test_unrar_file_rar5_store_compressed_solid`、`test_rar_entry_bytes_rar4_cjk_and_compressed` 等，夹具 11 个与 `legado-book` 副本字节一致）；且本次 A 项已实证**导入路径**使用的同一 `rars` 库在 RAR4/RAR5 压缩档案上工作正常——但脚本接口本身未经设备执行，不据此声称通过。

## 七、清理 —— **完成，复核通过**

完整记录见证据 `25_cleanup_verification_record.txt`（§1-§9 逐操作核验汇总），日志存档 `24_site_log_full.txt`（站点 24 行正文终态、18 条 200、锚点齐全）。

- **删书（UI，2 本）**：书架管理逐本确认删除《rar_normal》《第一章》→ 管理页空态 → 书架空态「书架还空着…」；DB `books=0`、`chapters=0`（「第一章」的 120 章随 UI 删书联动清理）。QA测试书一/二 全程未入架（放入书架对话框已取消），无涉删。证据 `22`。
- **删源（UI，2 个）**：书源管理「全选（2/2）」→「确定要删除选中的 2 个书源吗？」→「暂无书源」+ SnackBar「已删除所选书源」+「全选（0/0）」；DB `book_sources=0`、`book_groups=0`。证据 `23`。
- **残留表精确 DELETE（run-as sqlite3，只删本次自产数据）**：readRecord 2→0、readRecordDaily 1→0、cached_chapters 2→0（/book/1.html 第1/2章）、search_keywords 1→0（QA，usage=2）、caches 3→1（删 searchScope/searchGroup，**保留 threadCount**）；changes() 2/1/2/1/2 与普查逐一对账一致。`highlight_tag_rules` 既有行保留；`sqlite_sequence` 为 SQLite 内部自增计数元数据（非业务数据，登记说明）。应用全程未停止（pid 2307）。
- **查询输出乱码甄别（非缺陷）**：readRecord/cached_chapters 中文内容在宿主机终端呈 GBK 误读形态，经 **hex 甄别 DB 存储字节为正确 UTF-8**（「第一章」=E7ACACE4B880E7ABA0 与参照逐字节一致）——乱码为宿主机显示链路伪影，UI dump 全程正确中文，不登记缺陷。
- **应用私有目录与设备文件**：archive_import/ 内本次 3 个解压产物（rar_normal.txt 38B / 第一章.txt 2040B / 第二部.epub 720B）删除、目录保留为空；/sdcard/Download 两个 RAR 样本副本删除；/sdcard/ui.xml 终复核后再删、复核不存在；旧批次遗留未触碰。
- **服务与端口**：测试网站后台任务 TaskStop（status killed）；`reverse --remove tcp:18931` 退出码 0、list 空；netstat 无 :18931 条目（本批连 TIME_WAIT 瞬态都未出现）；curl → 000（退出码 7 连接拒绝）→ **端口释放确证**。
- **误建检查**：应用 HOME 无 stray legado.db；app_flutter/ 完好（legado.db 409,600B + shm + wal=0，mtime 设备钟 05:45 = 终复核重启 threadCount 写入）。
- **终复核重启冒烟**：force-stop → monkey → 新 pid **4421** → 书架空态、QA 残留节点全 0（QA测试书/验收/rar_normal/第一章/书籍不存在）→ `crash_log.txt` 不存在 → **重启后 DB 全表普查（36 对象）非零仅 highlight_tag_rules=1（既有）+ caches=1（threadCount）+ sqlite_sequence=4（内部元数据），其余 33 个业务表全 0——与导入前干净基线（§2.1）一致**。
- 全程约束遵守：未清除应用数据、未卸载应用、未修改应用源码与测试网站既有文件；本批无仓库外自建文件（D 项未构书源）。

## 八、结论汇总

| 项 | 内容 | 结论 |
|---|---|---|
| 一 | 构建与安装（debug 含 `f1e3c318d6`，Rust `.so` 预建不重编，27.3s 一次成功；冒烟 7/7；版本 527/2.0.526 + 安装时间双重确认） | **PASS** |
| 二 | 测试网站（18931 + adb reverse）+ 确认页取消勾选仅导入「基本UTF8」「WebView脚本页」2 源 | **PASS** |
| A | RAR 导入回归：rar4_store（2.0.521 同路径复验）与 rar5_compressed（带压缩，本次新验）均「用阅读打开」导入成功并打开阅读；未改动的导入路径无回归；解压产物与测试断言逐字节一致 | **PASS**（附两项夹具特性观察，非缺陷） |
| B | 「WebView脚本页」搜索 QA → 结果 2（WebView渲染书一·QA/QA作者甲、WebView渲染书二·QA/QA作者乙），WebView 渲染 + webJs 路径生效（2.0.524 修复无回归） | **PASS** |
| C | 「基本UTF8」搜索 → 详情 → 目录 → 正文（第1/2章）全流程正常，正文与站点模板逐字一致，中文无乱码 | **PASS** |
| D | 书源脚本压缩包接口（`unrarFile`/`getRarStringContent`/`getRarByteArrayContent`，本次改动主体） | **未验证**（见下） |
| 清理 | 删书/删源/残留精确删除/私有目录与设备文件/端口释放/终复核重启冒烟 + DB 普查回到干净基线 | **完成，复核通过** |

- **FAIL 项：无。**
- **未验证项：1 项——D（书源脚本压缩包接口）**。原因：11 个测试书源文件中对 `unrar|getRar|get7z|getZip|getEpub` 的 grep 匹配为 **0**（证据 `21_d_archive_api_survey.txt`），没有任何测试书源规则调用这些接口；按任务口径「不需要为此另外构造书源」，设备侧无执行路径。补充（非验证结论）：接口行为有仓库内 Rust 单元测试覆盖；A 项已实证导入路径所用同一 `rars` 库工作正常。
- 本次改动（`f1e3c318d6`，仅 `rust/legado-js/` 脚本引擎）的回归面核查结论：改动未波及 RAR 书籍导入路径（A 项实证无回归）、常规书源搜索/WebView 搜索/阅读链路（B、C 项实证正常）；armv7 32 位包未启用脚本引擎（CHANGELOG 明示，不在本轮 debug x86_64 验证范围）。
- 观察项/事故登记汇总（均无数据副作用、均非缺陷判定项）：① rar5 样本正文全部为章标题行 → TXT 规则切分 120 章空正文，「本章无正文」为正确渲染（夹具特性，任务已提示先查内容再定判定）；② 第二部.epub 条目为纯文本冒充 .epub → 导入不入库（夹具特性；RAR 解压本身经字节级核验正确）；③ 导入结果提示条未能截屏（dump 晚于其消失，机制经只读代码核查 + DB/目录状态佐证）；④ 未在架书阅读器返回弹「放入书架」对话框（取消，未入架）；⑤ 范围「确定」后自动重搜致一次误触进入书二详情（无副作用，Back 继续）；⑥ D-10 一致的「在读 · 第X章」内存态显示行；⑦ B 项 WebView 附带 /favicon.ico 404（无害）；⑧ 宿主机终端查询输出乱码经 hex 甄别为显示链路伪影（DB 字节正确）；⑨ 设备钟漂移 +15s（时间线各按来源标注）；⑩ 删书行移位本批先 dump 后点，未发生误点。
- 证据目录：`docs/evidence/batch_2.0.526_acceptance/`（00-25 号，含 21 D 项排查、24 日志存档、25 清理记录）。