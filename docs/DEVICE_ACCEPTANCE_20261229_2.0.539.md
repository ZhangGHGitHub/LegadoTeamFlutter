# 2.0.539 设备验证报告 —— 首次启动引导 / 阅读记录数据 / 备份与恢复内部整理

- 验证日期：2026-12-29（UTC+8）
- 验证角色：实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.539**（versionCode **540**），**debug 变体**
- 被测提交：仓库 HEAD `4a7f50b3b9`（版本递增）；本批功能提交 `6448988313`（首次启动引导）、`9125fb138b`（阅读记录数据）
- 本批改动：① 首次启动 4 页引导（隐私 / 备份与恢复 / 书籍保存文件夹 / 主题）；② 阅读记录会话与逐日明细入库（readRecordSession / readRecordDetail）；③ 删除书籍保留最后阅读进度、章节标题与封面；④ 设置页「备份与恢复」内部整理（行为不变）
- Rust .so：按任务书不重新编译；三 ABI `.meta` 的 `rustFingerprint` 一致 `5981ecc55d22c88067f45823f79c48dc899033fe745b289a8c416c349129dce2`（前缀 `5981ecc55d22c880` 与任务书一致）；构建日志 grep `cargo|rustc` = 0 次命中
- 设备：主验证设备 = MuMu「Test测试」实例（index 1）：SM-G9900 / Android 15 / API 35 / 1080x1920 / density 480 / adb shell uid=2000（非 root）；第二设备 = MuMu test2 实例（index 0）
- 端点：现场探测——`MuMuManager.exe info -v all` 确认实例 1 在线（is_android_started=true）；`MuMuManager.exe sh -v 1 -c "ip addr show"` 读得 wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555` 成功；`adb shell id` = uid=2000(shell)。未使用 info 报出的 adb_port
- 证据目录：`docs/evidence/batch_2.0.539_acceptance/`
- 状态：完成（结论见文末；缺陷 DEF-539-01、未验证项 A9 / D4 / A4 真实 WebDAV 成功路径）

---

## 〇、验证范围

| 组 | 内容 |
|---|---|
| A | 首次启动引导 A1-A9（升级后第一次启动、四页内容、隐私页、WebDAV 失败提示、书籍文件夹、主题、完成与二次启动、返回行为、参考版对照） |
| B | 阅读记录数据 B1-B5（会话入库、字数口径、后台不计时、删书保留进度、不足 10 秒不记录） |
| C | 回归 C1-C5（阅读翻页、统计页、本地备份、连续进出无崩溃、无崩溃提示） |
| D | 第二设备 D1-D4（启动连接、隐私页返回退出、本地备份恢复、隐藏导航栏画面对比） |
| 清理 | 主设备删测试书籍与备份、恢复设置；test2 恢复模拟器设置、视情况卸载应用 |

结论标记：**PASS / FAIL / 未验证**。

---

## 一、环境与版本

| 项 | 内容 |
|---|---|
| 仓库状态 | HEAD `4a7f50b3b9`（`chore: 版本递增 2.0.539+540 并同步双日志与计划文档`）；`git status --porcelain` 空（工作区干净） |
| 构建前进程 | 无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行 |
| .so 指纹 | 三 ABI（arm64-v8a / armeabi-v7a / x86_64）`rustFingerprint` = `5981ecc55d22c88067f45823f79c48dc899033fe745b289a8c416c349129dce2`，`builtAt` 2026-12-29T01:40:50；未重新编译 Rust（构建日志 `grep -cE "cargo|rustc"` = 0） |
| 构建 | `cd flutter_legado && flutter build apk --debug` EXIT=0（Gradle 43.3s；APK `build/app/outputs/flutter-apk/app-debug.apk` 336,049,599 字节）日志 `00_build_log.txt` |
| 安装 | `adb -s 192.168.100.62:5555 install -r app-debug.apk` → `Success: streamed 336049599 bytes`（保留原应用数据，未卸载/未清数据） |
| 版本确认 | `dumpsys package io.legado.flutter_legado` → **versionName=2.0.539 / versionCode=540**（安装前为 2.0.538/539） |
| 设备 | MuMu「Test测试」实例（index 1）；SM-G9900，Android 15（API 35），1080x1920，density 480；`qemu.hw.mainkeys=1`（无屏幕导航栏）；adb shell uid=2000（非 root，需 `run-as` 读私有目录） |
| 端点现场探测 | `MuMuManager.exe info -v all` → 实例 1 is_android_started=true；`MuMuManager.exe sh -v 1 -c "ip addr show"` → wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555` 成功 |
| 升级前基线（安装前快照） | `00_baseline_prefs.xml`（`app_theme_mode=dark`、`reader_theme_current_id=builtin-preset-1`、`reader_theme_list=[]`、`hideStatusBar=false`、`hideNavigationBar=false`、无 `firstOpen` 键、无 `defaultBookTreeUri` 键、`crash_last_crash=false`）；DB：books=0、book_sources=0、readRecord=2（历史遗留 QA 书）、chapters=8、cached_chapters=0、`PRAGMA user_version=122`（尚无 readRecordSession/readRecordDetail 表） |
| 升级后首启 | DB 迁移执行：`PRAGMA user_version=123`；表 `readRecord`/`readRecordDaily`/`readRecordDetail`/`readRecordSession` 均存在；`flutter.firstOpen=false`（闪屏读后即清） |

> 说明：本设备此前（2.0.538 批）验收后清理为书架空态 books=0；「用户数据仍在」的对照基线即上述 DB 计数与完整 prefs XML（`00_baseline_prefs.xml`），首启引导完成后逐项比对无丢失（见 A1）。

## 二、A 组 · 首次启动引导

主题：安装 2.0.539 覆盖 2.0.538（保留数据）后，第一次启动以「升级后首次启动」路径进入引导；基线无 `flutter.firstOpen` 键，`getFirstOpen()` 默认 true 并读后即清。

- **A1 升级后第一次启动进入引导页 —— PASS**
  - 安装后首次 `am start`：`01_after_launch.png` 显示闪屏后进入引导第 1 页（欢迎 / 隐私），未直接进入主界面；`01_A1_ui_dump_page1.xml` 的 content-desc 含「欢迎」「请先阅读应用的服务条款与用户协议。」「用户隐私与协议」「免责声明」「阅读并同意」。
  - 完成引导（点「完成」）后进入书架：`14_A7_home_after_finish.png`（书架空态，与升级前 books=0 基线一致）；prefs 其余键（reader 布局/字号/主题 id 等，原 171 行）均保留，`00_baseline_prefs.xml` 与引导完成后对比仅新增/变更引导相关键（`firstOpen=false`、`defaultBookTreeUri`、`app_theme_mode`/`app_palette_id` 由 A6 主题测试修改——已在清理阶段恢复）。DB 基线 readRecord=2 行仍存在。
- **A2 四页顺序 / 标题 / 说明 / 进度条 —— PASS**
  - 顺序：欢迎 → 备份与恢复 → 书籍文件夹 → 主题样式。
  - 第 1 页：标题「欢迎」，说明「请先阅读应用的服务条款与用户协议。」，进度条 0/4（深色底轨，`01_after_launch.png`）。
  - 第 2 页：标题「备份与恢复」，说明「此处可设置云同步与恢复应用备份。」，进度条 1/4（左侧约 1/4 白条，`02_A2_page2_backup.png`，`02_A2_ui_dump_page2.xml`）。
  - 第 3 页：标题「书籍文件夹」，说明「请选择保存本地书籍的文件夹。」，进度条 2/4（`04_A2_page3_folder.png`）。
  - 第 4 页：标题「主题样式」，说明「在这里设置您喜爱的样式。」，进度条 3/4（`10_A2_page4_theme.png`）。
  - 第 4 页按钮文字「完成」，中间页「下一步」，第 1 页「阅读并同意」，均带向右箭头。
- **A3 隐私页内容与「阅读并同意」 —— PASS**
  - 第 1 页卡片含「用户隐私与协议」小节（5 条：无服务端不收集信息/仅 Firebase 崩溃与性能、webDav 同步备份由用户提供、存储权限用于本地文件与本地备份恢复、其它权限是 Firebase 需要、开源内置 js 引擎责任自负）与「免责声明」小节（`01_A1_ui_dump_page1.xml`，`01_after_launch.png`；隐私政策来自 assets/privacyPolicy.md，免责声明来自 assets/disclaimer.md）。
  - 点击「阅读并同意」（bounds `[593,1728][1032,1872]` 中心 812,1800）→ 进入第 2 页：`02_A2_page2_backup.png` 显示「备份与恢复」。
- **A4 第 2 页（备份与恢复）字段/按钮与失败提示 —— PASS（真实 WebDAV 成功路径未验证）**
  - 页面含 3 个输入框（hint：「WebDav 服务器地址」「WebDav 账号」「WebDav 密码」，`02_A2_ui_dump_page2.xml` EditText bounds）、2 个按钮「恢复」「保存」（bounds `[96,1387][522,1531]` / `[558,1387][984,1531]`）、本地密码说明文字「本地密码用来对备份的敏感信息加密和解密，如需在不同设备之间同步，本地密码需一致。」与本地密码输入框（在卡片下方，需滚动可见）。`02_A2_page2_backup.png`。
  - 在 URL 输入框输入 `http://127.0.0.1:9/` 后点「保存」：底部 SnackBar 显示 `WebDavError` / `连接失败：ClientException with SocketException: Co...`（`03_A4_webdav_save_error.png`）；点击「恢复」按钮存在但真实 WebDAV 无测试素材，记为**未验证**（未点击）。
  - 注：保存时已把该不可达 URL 写入 DB 默认服务器行（`servers`），清理阶段恢复。
- **A5 第 3 页书籍文件夹选择 —— PASS**
  - 点击「选择文件夹」→ 系统 SAF 文件选择器（Pictures 目录，`05_A5_folder_picker.png`）→ 点「使用此文件夹」→ 系统授权弹窗（`06_A5_folder_confirm.png`）→ 点「允许」→ 返回页面显示 `/storage/emulated/0/Pictures`（`07_A5_folder_selected.png`）；prefs `flutter.defaultBookTreeUri=/storage/emulated/0/Pictures`。**清理阶段恢复（删除该键）**。
- **A6 第 4 页主题样式即时生效 —— PASS**
  - 初始深色（`10_A2_page4_theme.png`）→ 点「浅色」立即切为浅色背景/主色（`11_A6_theme_light.png`，prefs `app_theme_mode=light`）→ 点「草野」主题色立即生效（绿色主色、选中打勾，`12_A6_theme_palette.png`，prefs `app_palette_id=gr`）。清理阶段恢复 `app_theme_mode=dark` 并删除 `app_palette_id`。
- **A7 完成进入主界面、二次启动不再显示引导 —— PASS**
  - 第 4 页点「完成」→ 进入书架主界面：`14_A7_home_after_finish.png`（底部 5 tab 导航，书架空态）；`firstOpen` 已为 false（其实在闪屏读时即清）。
  - `am force-stop` 后 `am start` 第二次启动：3 秒后截图 `15_A7_second_launch_home.png` 直接显示书架，未再出现引导页。
- **A8 返回行为（第 2/3/4 页回上一页；第 1 页退出放到第二台设备 D2） —— PASS（前半）**
  - 第 3 页按系统返回 → 第 2 页「备份与恢复」（`08_A8_back_from_page3.png`）。
  - 第 2 页按系统返回 → 第 1 页「欢迎」（`09_A8_back_from_page2.png`）。
  - 第 4 页按系统返回 → 第 3 页「书籍文件夹」（`13_A8_back_from_page4.png`）。
  - 第 1 页按返回退出应用：按任务书不在主验证设备测试，见 D2。
- **A9 参考版引导页对照 —— 未验证**
  - 原因：同机参考版 `io.legato.kazusa`（3.26.15，versionCode 18759）已配置过数据，引导只显示一次且其 `firstOpen` 状态无法在不清理其数据的前提下复位；按任务约束不得改动参考版应用数据，故无法在不清除数据的情况下启动到其引导页，记为未验证。已核对同机三包均存在：我方 `io.legado.flutter_legado`、原版 `com.legado.app.release`、参考版 `io.legato.kazusa`（`cmd package query-activities` 输出）。

## 三、B 组 · 阅读记录数据（主验证设备）

测试素材：`qa_book_539.txt`（20 章 × 6 段，每段 49 字；UTF-8 CRLF，共 17778 字节），经 `adb push /sdcard/Download/qa_book_539.txt` + `am start -a VIEW -t text/plain -n io.legado.flutter_legado/io.legado.flutter.MainActivity -d file:///sdcard/Download/qa_book_539.txt` 导入（`16_B_import_dialog.png`、`17_B_import_dialog2.png`、`18_B_bookshelf_imported.png`）；导入后 DB books 行：`bookUrl=/data/user/0/io.legado.flutter_legado/files/external_import/qa_book_539.txt, name=qa_book_539, totalChapterNum=20`。

- **B1 会话/明细入库与 readRecord 时长 —— PASS**
  - 阅读约 30 秒并翻页（1/3→2/3→3/3）后返回退出：`19_B1_reader_opened.png`、`20_B1_reader_after_flips.png`。
  - `readRecordSession` 新增 1 行：`id=1, bookName=qa_book_539, bookAuthor='', bookUrl=…/qa_book_539.txt, startTime=1798480746503, endTime=1798480805670, 时长=59s, words=304`（阅读时长 59 秒，与在阅读页停留的时间相符；含打开/截图等耗时，＞10 秒阈值）。
  - `readRecordDetail` 新增 1 行：`deviceId='', bookName=qa_book_539, bookAuthor='', date=2026-12-29, readTime=59167 ms, readWords=304, firstReadTime=1798480746503, lastReadTime=1798480805670`。
  - 原有 `readRecord`：验证前该书无记录，本次阅读后 `qa_book_539||58833|1798480805333||-1|0`（readTime=58833 ms 随阅读正常增加，与 session 的 59167ms 同量级；`lastRead` 写入）。
- **B2 字数口径 —— PASS**
  - 核对方法：会话写入的 `words=304` 与「所读章节正文」的长度对照。`chapters` 表第 1 章 `index=0, title="第1章 第1章标题", start=32, end=915`（字节偏移）；取 `qa_book_539.txt` 字节 [32,915) 解码后为 `第1章 第1章标题\r\n` + 6 段正文 + 末尾 `\r\n\r\n`，共 319 个 UTF-16 码元。代码 `reader_notifier.dart` `_touchReadSession` 用 `state.chapterContent.length` 计字；正文经 `get_chapter_content_full` 净化后「去除重复标题（去 9 字标题 + `\r\n` = 11 字符）并修剪末尾空行（`\r\n\r\n` = 4 字符）」，余 **304 个 UTF-16 码元**（6 段 ×49 = 294 + 5 个段间 `\r\n` = 10），与会话/明细 `words=304` **完全一致**。界面未开启章节字数显示，故以「文件源文本按净化规则计算」+ DB `chapters` 的 start/end 偏移对照；同批 Rust 侧口径为 `content.encode_utf16().count()`，也一致。
  - 说明：只读同一章反复翻页不会重复计字（会话内章节集合去重，代码见 `_sessionCountedChapters`）。
- **B3 后台时间不计入 —— FAIL（明细正确；会话表被 20 分钟合并规则拉长跨度，含 60 秒后台）**
  - 操作：进入阅读页阅读约 15 秒（实际 21.8 秒，含工具操作耗时）→ 按 HOME 进后台 60 秒（实际 64.7 秒）→ `am start` 回前台继续约 15 秒（实际 32.6 秒）→ 返回退出。`22_B3_resumed_reader.png`。
  - 后台期间查询（暂停已提交）：`readRecordSession id=2, startTime=1798480996252, endTime=1798481018076, 21s, words=304`。
  - 恢复+退出后查询：`readRecordSession id=2, startTime=1798480996252, endTime=1798481115375, 119s, words=608`。
  - 原因：Dart 侧确实按暂停时刻提交第一段（21.8s），恢复后新开第二段（约 32.6s），两段本身都不含后台；但 Rust `save_read_session` 的「同书同副本最近会话间隔 ≤20 分钟时并入同一会话（endTime 取后者、words 累加）」规则把两段合并到同一行：合并后行跨度=21.8+64.7+32.6≈119s（含 64.7s 后台），且同一章字数被累加两次（608=304×2）。→ 按任务书 B3「查询会话表：后台的 60 秒没有被计入任何一段会话（各段时长之和明显小于 90 秒，约 30 秒左右）」**未满足**（会话表 119s＞90s）。
  - 明细表 `readRecordDetail`：同一日期 readTime=54423 ms（21.8+32.6=54.4s，**不含后台**）、readWords=608、firstReadTime=1798480996252、lastReadTime=1798481115375 —— 逐日时长未计后台。
  - 另：老表 `readRecord.readTime` 由 58833 → 169385（+110.6s），大于实际前台 54.4s，包含后台约 56 秒（既有 `_upReadTime` 走墙钟，批内未改；`didChangeAppLifecycleState` 只在暂停时 saveProgress，恢复后未重置 `_readStartMs`）。
  - 判定：任务书 B3 的会话表口径 **FAIL**；建议主代理按「合并规则 vs 后台不计入」冲突处置。证据：`55_B_evidence.txt`。
- **B4 删除书籍后 readRecord 保留快照 —— PASS**
  - 删除前 `readRecord`：`qa_book_539||175746|1798481288910||-1|0|`（书名/作者/时长/lastRead；当时 lastChapterTitle 空）。
  - UI 删除路径：书架 → 更多 → 书架管理 → 删除图标 → 确认框（「删除源文件」已勾选）→ 删除：`28_B4_bookshelf_manage.png`、`29_B4_delete_confirm.png`。
  - 删除后查询：`books` 中该书 0 行；`readRecord` 行仍在：`qa_book_539||175746|1798481288910|第1章 第1章标题|0|2|`（*lastChapterTitle=第1章 第1章标题、lastChapterIndex=0、lastChapterPos=2*；coverUrl 为空——本地 txt 书无封面 URL，无内容可对比）。`readRecordSession`/`readRecordDetail` 未被删除（各 1 行）。→ 符合 B4「readRecord 记录仍在且记录了最后的章节标题」（快照由 `BookRepository::delete_by_url` 删除前写入，`read_record_repository.rs::save_read_record_snapshot`）。
- **B5 阅读不足 10 秒不记录 —— PASS**
  - 打开阅读页约 3 秒即按返回退出；`readRecordSession` 仍只有 `id=2` 一行（无新增），`readRecordDetail` 仍 1 行；15 秒阈值生效。

## 四、C 组 · 回归（主验证设备）

- **C1 阅读、翻页、切章、退出重开位置保持 —— PASS**
  - 重新导入 `qa_book_539`（B4 删书后为书架空态，C 组需书）→ 阅读页翻页 1/3→2/3（`32_C1_reader_flipped.png`）→ 菜单 → 目录（`34_C1_toc.png`）→ 选第 2 章 → 显示「第2章 第2章标题」1/3 10.0%（`35_C1_chapter2.png`）→ 退出：详情页「在读·第2章 第2章标题」「共 20 章｜已读 2 章」（`36_C1_after_exit_detail.png`），DB `books.durChapterIndex=1, durChapterPos=0, durChapterTitle=第2章 第2章标题` → 重开阅读页仍为第 2 章 1/3 10.0%（`37_C1_reopened_position.png`）。
- **C2 阅读记录页热力图与书籍列表 —— PASS**
  - 详情页「阅读记录」按钮 → 阅读记录页（`39_C2_read_record_page.png`）：已读 3 本 / 累计 31 分钟 20 秒；按书/按天切换；「阅读热力图」展开（`40_C2_heatmap_expanded.png`）显示按年格阵、按时长/按本数切换、少→多色阶图例（近期日期有深色格）；下方书籍列表：QA测试书一、QA预加载书一、qa_book_539。
- **C3 设置页「备份与恢复」本地备份导出 —— PASS**
  - 路径：我的 → 设置 → 备份与恢复（`46_C3_backup_page.png`）→ 滚动到「备份与恢复」组（`49_C3_backup_tiles.png`）→ 点「备份」→ 底部选项「备份至本地/备份至网络/备份至本地与网络」（`50_C3_backup_options.png`）→ 「备份至本地」→ 首次因未设置备份路径弹系统目录选择器（`51_C3_after_local_backup_tap.png`）→ 选 Pictures → 授权弹窗 → 允许（`52_C3_folder_confirm.png`）→ 页面「备份路径=/storage/emulated/0/Pictures」（`53_C3_after_allow.png`）；再次 备份→备份至本地 → 生成备份文件 `/sdcard/Pictures/legado_backup_1798481915532.json`（13459 字节，JSON: version=7、backupTime=1798481915532，含 books/readRecords/...；`54_C3_local_backup_result.png`、`ls` 结果见 55_B_evidence.txt）。备份文件已拉取到 `backup_main_legado_backup_1798481915532.json` 供 D3 使用。主验证设备**未执行恢复**。
  - 注：备份路径（prefs `flutter.app_backup_path=/storage/emulated/0/Pictures`）为本次验证新设，清理阶段恢复（删除该键并删除 Pictures 下的备份文件）。
- **C4 连续进出阅读页 5 次无崩溃、logcat 无 Flutter 断言 —— PASS**
  - logcat -c 后，`for i in 1..5: tap 阅读 → sleep 2 → keyevent 4 → sleep 1`（经 `/d/Android/platform-tools/adb.exe` 完整路径调用）。结束后 `pidof` 3795 存活；详情页「在读·第2章 第2章标题」（`38_C4_after_5_cycles.png`）；`logcat -d | grep -E "E/flutter|FATAL EXCEPTION|Assertion|deactivated|Unhandled|Looking up a deactivated"` **0 条**。
- **C5 没有「上次运行发生崩溃」提示 —— PASS**
  - prefs `flutter.crash_last_crash=false`；`logcat -d -b crash | grep io.legado.flutter_legado` 0 条；多次 `am start` 启动均直接进入界面，无崩溃对话框；崩溃提示逻辑的相关系统属性/文件（`crash_last_crash`）为 false。

## 五、D 组 · 第二设备（MuMu test2 / index 0）

- **D1 启动 test2 并连接 —— PASS**
  - `MuMuManager.exe control -v 0 launch` → `info -v 0` is_android_started=true / start_finished；`MuMuManager.exe sh -v 0 -c "ip addr show"` → wlan0 `192.168.100.63/24`；`adb connect 192.168.100.63:5555` 成功；`adb shell id` uid=2000；SM-G9900 / Android 15 / 1080x1920 / density 480；`qemu.hw.mainkeys=1`（无屏幕导航栏）。
  - 该设备**已安装**我方应用（验证前版本 2.0.520 / versionCode 521，lastUpdateTime 2026-12-25，firstInstallTime 2026-11-15），同机也有 `com.legado.app.release` 与 `io.legato.kazusa`（未动这两个应用）。
  - 按任务要求先不动数据；直接 `adb install -r app-debug.apk` 升级至 **2.0.539 / 540**（保留数据，不卸载）。之后按 D2/D3 授权清除我方应用数据（仅 `io.legado.flutter_legado`）。
  - 逻辑显示：MuMu 应用窗口挂在独立逻辑 display（每次强停后变化）；本次探测：逻辑 display 2/3/4 分别对应 SF uniqueId `local:4619827767814508545` / `local:4619826888814064386` / `local:4619827144452474627`；输入用 `input -d <logical>`，截图用 `exec-out screencap -p -d <SF 数值 id>`。直接用 `screencap -p` 得到 `Failed to take screenshot. Status: -2`/损坏输出。
- **D2 清数据首启进引导 + 第 1 页返回退出、再启动直接进主界面 —— PASS**
  - `pm clear io.legado.flutter_legado` → `am start` → 显示引导第 1 页「欢迎」（`60_D2_first_launch_onboarding.png`）。
  - 第 1 页按系统返回（`input -d 2 keyevent 4`）→ 焦点回到 `com.microsoft.launcher/.Launcher`（桌面），不是应用主界面（`61_D2_after_back_home.png`；`dumpsys window` mFocusedApp=Launcher, mTopFocusedDisplayId=0）。
  - 再次 `am start` → 3 秒后直接显示书架主界面（空架），未再出现引导（`62_D2_second_launch_home.png`）。
- **D3 引导第 2 页经「恢复」从本地备份恢复 —— PASS**
  - `pm clear io.legado.flutter_legado` → `am start` → 引导第 1 页（`63_D3_onboarding_page1.png`）→ 点「阅读并同意」→ 第 2 页（`64_D3_page2_backup.png`）。
  - 点「恢复」→ 弹出对话框「恢复 / WebDavError / Bad state: 请先填写服务器地址 / 将从本地备份恢复。」（`65_D3_restore_error_dialog.png`）→ 点「确定」→ 系统文件选择器打开（初始在 Download/legado，`66_D3_file_picker.png`）→ 导航到 Download（`67_D3_download_picker.png`）→ 滚动找到 `legado_backup_17984819...`（02:18，13.46 kB，`69_D3_picker_scrolled2.png`）→ 选中该备份文件。
  - 恢复流程执行：页面主题立刻变为备份内的浅色 + 草野绿（`70_D3_restore_result.png` / `74_D3_restore_snackbar_try.png`）；随后抓取到 SnackBar 文案「**恢复成功**」（`76_D3_snackbar_6.png`）。
  - 数据核对：test2 DB `books` = 1 行 `qa_book_539`（`durChapterIndex=1, durChapterTitle=第2章 第2章标题`）；`readRecord` = 3 行；prefs `app_theme_mode=light`、`app_palette_id=gr`（与备份一致）；firstOpen 由闪屏读后即清为 false（`restore_ignore_prefs` 不恢复 firstOpen）。
  - 备份未设本地密码，故未出现密码输入步骤（按界面提示直接进入恢复）；备份文件由主设备 C3 导出（`legado_backup_1798481915532.json`），`adb push` 到 test2 `/sdcard/Download/legado_backup_1798481915532.json`。
- **D4 「隐藏导航栏」画面对比 —— 未验证**
  - 现状确认：test2 `getprop qemu.hw.mainkeys` = 1；`dumpsys window windows` 无 NavigationBar 窗口；`dumpsys window displays` 无 navigationBars InsetsSource；桌面截屏（`80_D4_after_restart_home.png`）底部无屏幕导航栏。
  - 为把它临时改为屏幕导航栏，按「可恢复」原则依次尝试了 4 种方法（全部试过且均为可回滚）：
    1. `cmd overlay enable com.android.internal.systemui.navbar.threebutton`（本机已有该 RRO 包）→ overlay 列表变为 `[x]`，但无 NavigationBar 窗口/InsetsSource；`cmd overlay disable` 已回滚。
    2. `MuMuManager sh -v 0 -c "setprop qemu.hw.mainkeys 0"` 后执行框架重启：分别试过 `stop; start` 和 `kill -9 system_server`；两次均出现 `SystemServer: BOOT FAILURE making Window Manager Service ready / android.view.KeyCharacterMap$UnavailableException: Could not load key character map for device -1`（`dumpsys window policy` 显示 `mSystemReady=false`，无 NavigationBar）。该软重启副作用与本机重启动方式有关，随后用 `MuMuManager control -v 0 restart` 完整重启实例恢复。
    3. 改 MuMu 设置 `system_disk_readonly=false`（`MuMuManager setting -v 0 -k system_disk_readonly -val false` + shutdown/launch）使 /system 变为 overlay rw，将 `/system/build.prop`、`/system/etc/mumu-configs/device-prop-configs/{build.config,dev_properties.config}` 及 `/data/system/etc/mumu-configs/device-prop-configs/` 副本中 `qemu.hw.mainkeys=1` 改为 `0`（原文件已备份到 `/data/local/tmp/qa539_d4_backup`）后重启实例 → `getprop qemu.hw.mainkeys` 仍为 1（加 `ro.qa539.testprop=yes` 到 build.prop 同样未出现在 getprop，判断 init 启动早期属性加载未从该 overlay 读取）。
    4. `new.nemuguestprop guestproperty set qemu.hw.mainkeys 0`（guestproperty 值确认 0）后重启 → 重启后该 guestproperty 已被清空（`No value set!`），`getprop` 仍为 1。
  - 结论：无法在本次可用手段中找到能稳定让 test2 显示屏幕导航栏的方法（改 mainkeys 需在属性加载前生效，而本机属性来源不在可写的 overlay 配置中；软重启 system_server 又触发 MuMu 该镜像的 BOOT FAILURE）。无法完成「开启隐藏导航栏→截图确认消失；关闭→截图确认出现」的画面对比，**D4 记为未验证**（不推测结果）。
  - 还原：已将 `/system/build.prop`（md5 `a9948ef10f057436dc9489976433dbd5`）、`/system/etc/mumu-configs/device-prop-configs/build.config`（`99550d8a1478a99ac6c034838948395d`）、`dev_properties.config`（`9658bf19070536b9a78858e614a6768c`）、`arm64.config` 与 `/data/system/etc/mumu-configs/device-prop-configs/` 的 build.config/dev_properties.config 全部用备份覆盖（md5 与原始一致），删除 `/data/local/tmp/qa539_d4_backup`；`cmd overlay disable` 后两个 navbar overlay 均为 `[ ]`；`MuMuManager setting -v 0 -k system_disk_readonly -val true` 恢复；guestproperty 已无值；`MuMuManager control -v 0 restart` 重启后确认 `getprop qemu.hw.mainkeys=1`、两级 navbar overlay `[ ]`、`mSystemReady=true`、应用仍安装（`io.legado.flutter_legado`，验证前已安装故不卸载）。
  - 另注：test2 验证前已安装我方应用 2.0.520（versionCode 521）；按 D1/D2/D3 授权升级为 2.0.539 debug 并多次清数据/恢复备份（仅限我方应用），未动 `com.legado.app.release` 与 `io.legato.kazusa`。

## 六、缺陷与观察项

- **DEF-539-01（中）：B3 后台暂停再恢复后，会话表把两段合并为一条且跨度包含后台时间、字数重复累计。**
  - 复现：阅读页阅读约 22 秒 → HOME 后台 60 秒 → 回前台继续约 33 秒 → 退出；查询 `readRecordSession` 得单行 `startTime=1798480996252, endTime=1798481115375, 跨度 119 秒, words=608`（暂停时该行为 21 秒/304 字；恢复+退出后 `endTime` 被延长、`words` 累加为 2×304）。
  - 影响：按任务书 B3 口径「后台 60 秒没有被计入任何一段会话（各段时长之和明显小于 90 秒，约 30 秒左右）」不满足；后续若用 `readRecordSession` 算阅读时长会把 60 秒后台计入。`readRecordDetail.readTime` 正确（54.4 秒，不含后台）。
  - 原因定位（读码）：Dart 侧 `pauseReadSession` 以暂停时刻提交首段并停止会话，`resumeReadSession` 新开第二段（两段本身都不含后台）；但 Rust `legado-db/src/repository/read_record_repository.rs::save_read_session` 按契约「与同书同副本最近会话间隔 ≤20 分钟时并入同一会话（endTime 取后者、words 累加）」把两段合并，合并后 endTime-startTime 跨过后台间隔，且同一章字数在新会话重新计一次后被累加。与 CHANGELOG「应用在后台停留的时间不计入」在会话表口径上冲突（20 分钟合并规则 vs 后台不计入）。建议：跨暂停的两段不参与连续合并（或合并时保持各段时长之和、去重字数），由主代理裁决。
  - 证据：`55_B_C_evidence.txt`（B3 节）、`22_B3_resumed_reader.png`。
- **OBS-539-01：既有 `readRecord.readTime` 走墙钟，包含后台时间**。B3 期间 `readRecord.readTime` 由 58833 → 169385（+110.6 秒），而实际前台阅读 54.4 秒（`readRecordDetail.readTime`）；多出的约 56 秒接近后台停留时长。该路径为既有 `_upReadTime`（本次批内声明「既有累计阅读时长写入保持不变」），但会影响「后台时间不计入」的整体口径，如实登记。
- **OBS-539-02：B4 封面字段未验证**。删除后 `readRecord.lastChapterTitle=第1章 第1章标题`、`lastChapterIndex=0`、`lastChapterPos=2` 已写入，`coverUrl` 为空——测试书为本地 TXT、无 coverUrl，无法比对封面保留；本地书封面为生成封面（无 URL 字段），故「保留封面」记为未对比。
- **未发现其他缺陷**：A 组引导、B1/B2/B4/B5、C 组回归、D1-D3 全部通过。

## 七、清理记录

主验证设备（192.168.100.62:5555，不清应用数据、不卸载应用）：
- UI 删除测试书籍 `qa_book_539`（书架 → 更多 → 书架管理 → 删除 → 确认，`91_cleanup_bookshelf.png`、`92_cleanup_manage.png`）；`books=0`、`chapters=8`（历史遗留）、`cached_chapters=0`、`files/external_import/` 仅剩历史 `qa_volume_book.txt`。
- DB 清理测试行：`readRecord`、`readRecordSession`、`readRecordDetail` 中 `bookName='qa_book_539'` 的行；`readRecordDaily` 今天（2026-12-29）由测试阅读产生的 252 秒行；`servers` 表 id=-1（A4 保存的 `http://127.0.0.1:9/`）。终态：`books=0, book_sources=0, readRecord=2（历史遗留 QA测试书一/QA预加载书一）, chapters=8, cached_chapters=0, readRecordSession=0, readRecordDetail=0, servers=0`；`readRecordDaily` 恢复为 2026-12-27/12-28 两行（历史遗留）。
- prefs 还原（`93_cleanup_restored_prefs.xml` 与 `00_baseline_prefs.xml` 比对）：`app_theme_mode=dark`、`reader_layout_is_night=true`、`lastBackup=1798407129375` 恢复；删除 `app_palette_id`、`defaultBookTreeUri`、`app_backup_path`、`webdav_servers_migrated`。与基线唯一差异为 `flutter.firstOpen=false`（引导完成后的正常状态，保留以免再次显示引导）。
- 设备存储删除：`/sdcard/Pictures/legado_backup_1798481915532.json`、`/sdcard/Download/qa_book_539.txt`、`/sdcard/qa539_dump.xml`、`/sdcard/qa539_dump2.xml`、`/data/local/tmp/qa539_prefs_restored.xml`；复核无 qa539 残留。
- 拉起应用确认：`94_cleanup_final_main.png` 书架空态、深色主题（与基线一致）、无崩溃提示；`crash_last_crash=false`。应用保持 2.0.539 debug 安装并运行于书架基线。

第二台设备（192.168.100.63:5555 / test2）：
- 系统配置还原：`/system/build.prop`、`/system/etc/mumu-configs/device-prop-configs/{build.config,dev_properties.config,arm64.config}`、`/data/system/etc/mumu-configs/device-prop-configs/{build.config,dev_properties.config}` 全部用备份覆盖，md5 与原始一致；删除 `/data/local/tmp/qa539_d4_backup`。
- 模拟器设置还原：`cmd overlay disable com.android.internal.systemui.navbar.threebutton`（两个 navbar overlay 均 `[ ]`）；`MuMuManager setting -v 0 -k system_disk_readonly -val true`；guestproperty 已无值；`MuMuManager control -v 0 restart` 后确认 `qemu.hw.mainkeys=1`、`mSystemReady=true`、应用仍安装（验证前已安装 2.0.520，按任务不卸载，已升级为 2.0.539 debug）。
- 测试文件删除：`/sdcard/Download/legado_backup_1798481915532.json`。未动 `com.legado.app.release`、`io.legato.kazusa` 数据。

宿主侧：证据与报告写入 `docs/evidence/batch_2.0.539_acceptance/` 与 `docs/DEVICE_ACCEPTANCE_20261229_2.0.539.md`；无源码/测试文件修改；无 git commit/push/reset/checkout。

## 八、证据索引

| 证据 | 内容 |
|---|---|
| `00_build_log.txt` | `flutter build apk --debug` 日志（EXIT=0，grep cargo\|rustc = 0） |
| `00_baseline_prefs.xml` | 主设备升级前 prefs 基线 |
| `01_after_launch.png`、`01_A1_ui_dump_page1.xml` | A1 升级后首启引导页 1（含 content-desc 文本） |
| `02_A2_page2_backup.png`、`02_A2_ui_dump_page2.xml` | A2/A4 第 2 页（字段/按钮 bounds） |
| `03_A4_webdav_save_error.png` | A4 WebDAV 不可达地址「保存」后的连接失败提示 |
| `04_A2_page3_folder.png`、`05_A5_folder_picker.png`、`06_A5_folder_confirm.png`、`07_A5_folder_selected.png` | A2/A5 第 3 页与 SAF 选目录流程 |
| `08_A8_back_from_page3.png`、`09_A8_back_from_page2.png`、`13_A8_back_from_page4.png` | A8 返回上一页 |
| `10_A2_page4_theme.png`、`11_A6_theme_light.png`、`12_A6_theme_palette.png` | A2/A6 第 4 页主题即时切换 |
| `14_A7_home_after_finish.png`、`15_A7_second_launch_home.png` | A7 完成后主界面、二次启动不显示引导 |
| `16_B_import_dialog.png`、`17_B_import_dialog2.png`、`18_B_bookshelf_imported.png`、`19_B1_reader_opened.png`、`20_B1_reader_after_flips.png` | B 测试书导入与 B1 阅读 |
| `22_B3_resumed_reader.png`、`23_B3_after_exit_detail.png` | B3 后台恢复阅读与退出后状态 |
| `24_B4_detail_menu.png`、`25_B4_menu_scrolled.png`、`26_B4_bookshelf.png`、`27_B4_bookshelf_menu.png`、`28_B4_bookshelf_manage.png`、`29_B4_delete_confirm.png` | B4 删书流程 |
| `30_reimport_dialog.png`、`31_reimported_book_info.png` | C 组重新导入测试书 |
| `32_C1_reader_flipped.png`、`33_C1_reader_menu.png`、`34_C1_toc.png`、`35_C1_chapter2.png`、`36_C1_after_exit_detail.png`、`37_C1_reopened_position.png` | C1 翻页/切章/退出/重开位置保持 |
| `38_C4_after_5_cycles.png` | C4 连续 5 次进出阅读页后状态 |
| `39_C2_read_record_page.png`、`40_C2_heatmap_expanded.png` | C2 阅读记录页与热力图 |
| `41_C3_my_page.png` … `54_C3_local_backup_result.png` | C3 设置→备份与恢复→本地备份导出全流程 |
| `backup_main_legado_backup_1798481915532.json` | C3 导出的本地备份（D3 素材） |
| `55_B_C_evidence.txt` | B/C 组 DB 查询与会话/明细/字数的原始数值 |
| `60_D2_first_launch_onboarding.png`、`61_D2_after_back_home.png`、`62_D2_second_launch_home.png` | D2 test2 清理后首启引导、首页返回退出、再启动直接进主界面 |
| `63_D3_onboarding_page1.png` … `76_D3_snackbar_6.png` | D3 test2 引导第 2 页恢复流程（含「恢复成功」SnackBar 抓取） |
| `80_D4_after_restart_home.png` | D4 test2 无导航栏桌面状态（及尝试过程中的重启后状态） |
| `90_cleanup_pre_restore_prefs.xml`、`91_cleanup_bookshelf.png`、`92_cleanup_manage.png`、`93_cleanup_restored_prefs.xml`、`94_cleanup_final_main.png` | 主设备清理与终态 |
| `qa_book_539.txt` | 测试书籍素材（宿主侧留档） |

## 九、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建/安装/版本（2.0.539、versionCode 540；.so 指纹 `5981ecc55d22c880…` 未重编 Rust） | **PASS** |
| A | A1 升级后首次启动进入引导页、数据保留 | **PASS** |
| A | A2 四页顺序/标题/说明/进度条 | **PASS** |
| A | A3 隐私政策与免责声明、点「阅读并同意」进第 2 页 | **PASS** |
| A | A4 第 2 页字段/按钮 + 不可达地址失败提示 | **PASS**（真实 WebDAV 成功路径**未验证**，无素材） |
| A | A5 选择书籍文件夹后显示所选目录 | **PASS** |
| A | A6 第 4 页深浅模式/主题色即时生效 | **PASS** |
| A | A7 完成进主界面；二次启动不再显示引导 | **PASS** |
| A | A8 第 2/3/4 页返回上一页（第 1 页返回退出在 D2 验证） | **PASS** |
| A | A9 参考版引导页对照（不改其数据前提下无法复位其首启状态） | **未验证** |
| B | B1 阅读 >10s 入库会话/明细，readRecord 时长增加 | **PASS** |
| B | B2 会话字数=章节正文字数（304 UTF-16） | **PASS** |
| B | B3 后台 60 秒不计入（会话表口径） | **FAIL（DEF-539-01；明细 readTime 不含后台）** |
| B | B4 删书后 readRecord 保留且记录最后章节标题 | **PASS**（封面字段无 URL 无法对比，OBS-539-02） |
| B | B5 阅读 <10 秒不新增会话 | **PASS** |
| C | C1 阅读/翻页/切章/重开位置保持 | **PASS** |
| C | C2 阅读记录页热力图与书籍列表 | **PASS** |
| C | C3 本地备份导出生成文件 | **PASS** |
| C | C4 连续进出 5 次无崩溃、logcat 无 Flutter 断言 | **PASS** |
| C | C5 无「上次运行发生崩溃」提示 | **PASS** |
| D | D1 test2 启动连接、已装我方应用 2.0.520（升级 2.0.539 保留数据） | **PASS** |
| D | D2 清数据首启进引导；第 1 页返回退出到桌面；再启动直接进主界面 | **PASS** |
| D | D3 引导第 2 页经「恢复」从本地备份恢复成功 | **PASS** |
| D | D4 隐藏导航栏画面对比（test2 无导航栏，4 种办法均未生效，已 全部还原） | **未验证** |
| 清理 | 主设备删测试书/备份/DB 测试行、恢复设置；test2 恢复系统/模拟器设置 | **完成** |

**总体**：A 组首启引导、B1/B2/B4/B5、C 组回归、D1-D3 通过；**B3 会话表口径失败（DEF-539-01，中）**，A9 与 D4 未验证，另有 OBS-539-01/02 登记。本批版本不建议直接判定通过，需对 DEF-539-01 作出裁决。
