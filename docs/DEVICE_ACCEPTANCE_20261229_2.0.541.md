# 2.0.541 设备验证报告 —— 回到前台时阅读总时长不再包含后台停留时间（复验）

- 验证日期：2026-12-29（UTC+8）
- 验证角色：实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.541**（versionCode **542**），**debug 变体**
- 被测提交：仓库 HEAD `9eefdb94a4`（版本递增）；本批修复提交 `53aaf4f7a3`（回到前台时阅读总时长不再包含后台停留时间）
- 本批修复内容：① 只在应用真正进入后台（paused/detached，及进入后台或桌面端最小化的 hidden）时保存进度并暂停会话，inactive 不处理，回到前台的 hidden 过渡态不处理；② 回到前台只有此前确实暂停过才重新开始计时并开启新段；③ 只拉通知栏再收起时连续计时；④ 已暂停后再次保存进度不把后台时间计入总时长；⑤ 恢复会话因「不记录阅读时间」提前返回时清除已暂停标记
- Rust .so：按任务书不重新编译；三 ABI `.meta` 的 `rustFingerprint` 一致 `021ddfb9599b6bdb7fe87407117bc33d00a91cfe7e68306313cb030cc63d5683`（前缀 `021ddfb9599b6bdb` 与任务书一致），`builtAt` 2026-12-29T03:57:41；`liblegado_ffi.so` mtime 2026-12-29 03:55~03:57；构建日志 `grep -cE "cargo|rustc"` = 0
- 设备：MuMu「Test测试」实例（index 1）：SM-G9900 / Android 15 / 1080x1920 / density 480 / adb shell uid=2000（非 root）
- 端点：现场探测——`MuMuManager.exe info -v all` 确认实例 1 在线（is_android_started=true、player_state=start_finished）；`MuMuManager.exe sh -v 1 -c "ip addr show"` 读得 wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555` 成功；`adb shell id` = uid=2000(shell)。未使用 info 报出的 adb_port（16416）；同机另一设备 192.168.100.63:5555（Test2）本批未使用
- 证据目录：`docs/evidence/batch_2.0.541_acceptance/`
- 状态：完成；**本次复验清单全部 PASS，未发现新缺陷**（DEF-540-01 已修复）

---

## 〇、验证清单与结果表

| 项 | 内容 | 结论 |
|---|---|---|
| 环境 | 构建 / 安装 / 版本确认（2.0.541、versionCode 542；.so 指纹 `021ddfb9599b6bdb…` 未重编 Rust） | **PASS** |
| A1 | 阅读 ~24s → 后台 ~72s → 前台 ~33s → 退出：readRecord.readTime 增加 57423ms（57.4s ≈ 60s，容差内），不含后台 72.3s | **PASS** |
| A2 | 后台暂停时 readTime=24223ms；回前台后未操作查询仍为 24223ms（未增加） | **PASS** |
| A3 | 会话表 2 条独立记录（24138ms/304 字、33544ms/0 字），段间隔 72262ms 不含后台，字数合计 304 不重复 | **PASS** |
| A4 | readRecordDetail 当天 readTime=57682ms（57.7s）、readWords=304，不含后台；readRecordDaily 2026-12-29=57 | **PASS** |
| A5 | 阅读记录页：qa_book_541 57 秒、按天今天 2026-12-29 57 秒、热力图正常，与 readRecord/readRecordDaily 一致且不含后台（截图） | **PASS** |
| B1 | 只拉通知栏再收起（10.3s）：readTime +51550ms（51.55s，与开始到退出连续计时一致）；单条连续会话 51870ms/304 字 | **PASS** |
| B2 | 熄屏 60.35s 再点亮：readTime +41256ms（41.3s ≈ 40s，不含熄屏）；会话 20325ms/304 字、21188ms/0 字两段分别保存，段间隔 60198ms | **PASS** |
| B3 | 「独立关闭阅读记录」书 A 阅读+后台+返回无任何记录；随后书 B 阅读 ~20s 退出，会话表新增书 B 会话 20543ms/304 字 | **PASS** |
| C1 | 阅读、翻页（1/3→3/3）、目录切第5章（第5章 1/3 25.0%）正常；退出重开位置保持第5章 1/3 25.0% | **PASS** |
| C2 | 连续进出阅读页 5 次：进程存活（pid 11234），logcat Flutter 异常/断言 0 条，crash buffer 0 条 | **PASS** |
| C3 | 无「上次运行发生崩溃」提示；crash_last_crash=false；crash buffer 无 io.legado 记录 | **PASS** |
| C4 | 阅读记录页面书籍列表显示正常（4 本，2 本测试书数值与 DB 一致） | **PASS** |
| 清理 | 删除两本测试书、恢复「独立关闭阅读记录」设置、清理测试阅读记录，DB 恢复基线；prefs 仅自动 lastBackup 时间戳差异 | **完成** |

---

## 一、环境与版本

| 项 | 内容 |
|---|---|
| 仓库状态 | HEAD `9eefdb94a4`（`chore: 版本递增 2.0.541+542 并同步双日志与计划文档`）；修复提交 `53aaf4f7a3`；开始验证时 `git status --porcelain` 为空（工作区干净），仅本批新增未跟踪的 `docs/evidence/batch_2.0.541_acceptance/` 与报告 |
| 构建前进程 | 无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行（`tasklist` → NO_MATCH） |
| .so 指纹 | 三 ABI（arm64-v8a / armeabi-v7a / x86_64）`rustFingerprint` = `021ddfb9599b6bdb7fe87407117bc33d00a91cfe7e68306313cb030cc63d5683`，`builtAt` 2026-12-29T03:57:41；未重新编译 Rust（`00_build_log.txt` 中 `grep -cE "cargo\|rustc"` = 0） |
| 构建 | `cd flutter_legado && flutter build apk --debug` EXIT=0（Gradle 16.8s；APK `build/app/outputs/flutter-apk/app-debug.apk` 336,103,003 字节）日志 `00_build_log.txt` |
| 安装 | `adb -s 192.168.100.62:5555 install -r app-debug.apk` → `Success: streamed 336103003 bytes`（保留原应用数据，未卸载/未清数据）日志 `00_install_log.txt` |
| 版本确认 | `dumpsys package io.legado.flutter_legado` → **versionName=2.0.541 / versionCode=542 / DEBUGGABLE**；lastUpdateTime=2026-12-29 05:47:51 |
| 设备 | MuMu「Test测试」实例（index 1）；SM-G9900，Android 15，1080x1920，density 480；adb shell uid=2000（非 root，私有目录用 `run-as`）；应用运行在逻辑显示 0（`mTopFocusedDisplayId=0`） |
| 截屏/输入说明 | 本机 `screencap -d 0` 报 Status -2；改用 SurfaceFlinger 显示 id `4619827820427265280`（`dumpsys SurfaceFlinger --display-id`，HWC display 0）截屏；输入用 `input -d 0 tap/swipe/keyevent` |
| 基线（安装后、导入测试书前） | DB：`PRAGMA user_version=123`；books=0、book_sources=0、servers=0、chapters=8、cached_chapters=0；readRecord=2（`\|QA测试书一\|\|1472658\|1798372034922\|\|-1\|0`、`\|QA预加载书一\|\|155726\|1798371935834\|\|-1\|0`）；readRecordSession=0、readRecordDetail=0；readRecordDaily 2 行（2026-12-27\|2087、2026-12-28\|4049）。prefs：`00_baseline_prefs.xml`（`app_theme_mode=dark`、`firstOpen=false`、`crash_last_crash=false`） |
| 测试素材 | `qa_book_541.txt`、`qa_book_b_541.txt`（与 2.0.540 相同内容：20 章 × 6 段 × 49 字，UTF-8 CRLF，17778 字节；每章正文净化后 304 字）；经 `adb push` 到 `/sdcard/Download/`，`am start -a android.intent.action.VIEW -c android.intent.category.DEFAULT -t text/plain -d file:///sdcard/Download/…` → 系统选择器「仅此一次」→ 应用内「导入本地书籍」确认框「导入」（`02_import_dialog.png`、`03_book_a_detail.png`、`26_B3_import_b_dialog.png`、`27_B3_book_b_detail.png`） |

## 二、A 组 · 切到后台再回来（本次复验重点）

操作：在书 A（qa_book_541）详情页点「阅读」打开阅读页 → 阅读约 24 秒 → HOME（`input -d 0 keyevent 3`）→ 后台等待约 72 秒 → `am start` 回前台 → 继续阅读约 33 秒 → 返回退出。
实测（主机时间戳 ms）：tap_reader=1798494698925、home=1798494722993（24.07s）、resume=1798494795281（后台 72.29s）、exit_back=1798494828585（回前台 33.30s）、after_exit=1798494830686。前台合计约 57.4s。设备时钟比主机快约 37.1s（session 时间戳可换算对齐）。
截图：`08_A_resumed_reader.png`（回前台后阅读页）、`09_A_after_exit_detail.png`（退出后详情页）。

- **A1 readRecord.readTime 增加约 60s、不含后台 72s —— PASS**
  - 操作前 `readRecord` 无 qa_book_541 行（0）。退出后：`qa_book_541 | readTime=57423 | lastRead=1798494865594`。
  - **增加 57423ms（57.4s）≈ 60s**（差 2.6s，10 秒容差内），远小于「前台 57.4s + 后台 72.3s = 129.7s」；**后台 72.3s 未被计入**。上一版 DEF-540-01（131.8s）已修复。
- **A2 回前台未操作时 readRecord 不增加 —— PASS**
  - HOME 后 2 秒查询（`after_home`，主机 1798494725143）：`readTime=24223ms`、`lastRead=1798494760154`（≈24.2s 前台，暂停结算正确）。
  - `am start` 回前台后约 1.1 秒、未做任何操作查询（1798494796394）：`readTime=24223ms`、`lastRead=1798494760154`，**完全未增加**（后台 72.3s 未被结算进 readRecord）。
- **A3 会话表两段分别保存、跨度不含后台、字数不重复 —— PASS**
  - `readRecordSession` 新增 2 条：
    - `id=13 | qa_book_541 | start=1798494735992 | end=1798494760130 | 时长=24138ms | words=304`
    - `id=14 | qa_book_541 | start=1798494832392 | end=1798494865936 | 时长=33544ms | words=0`
  - 两段独立保存（未合并）；段间隔 = 1798494832392 − 1798494760130 = **72262ms**（后台停留未计入任何一段）；时长之和 24138+33544 = **57682ms（57.7s）≈ 60s**（容差内）；字数之和 = 304 + 0 = **304**，等于第 1 章正文净化后字数（未重复计 608）。
- **A4 readRecordDetail 当天时长不含后台 —— PASS**
  - `readRecordDetail`：`qa_book_541 | date=2026-12-29 | readTime=57682 | readWords=304 | firstReadTime=1798494735992 | lastReadTime=1798494865936`（57.7s ≈ 60s，不含后台 72.3s）。
  - `readRecordDaily`：`2026-12-27|2087`、`2026-12-28|4049`、**`2026-12-29|57`**。
- **A5 阅读记录页面数值与 DB 一致且不含后台 —— PASS**
  - 截图：`10_A5_read_record_page.png`（已读 3 本 / 累计 28分钟5秒；`qa_book_541` 阅读时长 **57秒**，最后阅读 2026-12-29）、`11_A5_heatmap_expanded.png`（热力图展开：按年格阵、按时长/按本数、少→多图例，近期末端格为浅色）、`12_A5_by_day.png`（按天：今天 2026-12-29 **57秒**）。
  - 与 DB 对照：`readRecord(qa_book_541).readTime=57423ms`（57秒）、`readRecordDaily 2026-12-29=57`、`readRecordDetail.readTime=57682ms`（57秒）三者一致；不含后台 72.3s。

## 三、B 组 · 其他前后台切换方式

- **B1 只拉下通知栏再收起（应用未进入后台） —— PASS**
  - 操作：阅读 20.0s → `cmd statusbar expand-notifications`（截图 `20_B1_statusbar_expanded.png`，焦点变为 NotificationShade）→ 停留约 10.3s → `cmd statusbar collapse`（焦点回到应用）→ 继续阅读约 19s → 返回退出。主机：tap=1798494905897、expand=1798494926036、collapse=1798494936348、exit_back=1798494957455（**开始到退出共 51.56s**）。
  - `readRecord`：57423 → 108973（**+51550ms = 51.55s**），与开始到退出总时长一致；通知栏期间 10.3s 也被连续计入（符合「连续计算；通知栏期间不计入也可接受」口径），前后两段均未丢失。
  - `readRecordSession` 新增 `id=15 | 1798494942873 | 1798494994743 | 51870ms | words=304`（单条连续会话，未分段；任务书允许一段或两段）；`readRecordDetail` 109552/608；`daily` 108。焦点前后均为 `io.legado.flutter_legado/io.legado.flutter.MainActivity`，应用未进入后台。
- **B2 熄屏再点亮 —— PASS**
  - 说明：本机 MuMu Test 实例上 `input keyevent 26`（POWER）**未能熄灭屏幕**（连发多次 `mWakefulness` 仍为 `Awake`，焦点仍为应用；见 `55_evidence.txt` 尝试 1 记录）；改用系统睡眠键 `input keyevent 223`（KEYCODE_SLEEP）熄屏，实测 `mWakefulness=Asleep`，再用 `input keyevent 26` 点亮（`Awake`）。睡眠态与熄屏一致。
  - 操作：阅读 20.1s（tap=1798495128875）→ 223 熄屏（1798495149010，`Asleep`，焦点 null）→ 熄灭 **60.35s** → 26 点亮（1798495209363 → `Awake`，焦点回到应用；无锁屏，后续 swipe 被阅读页当作翻页 1/3→2/3，截图 `22_B2_after_wakeup.png`、`23_B2_after_unlock.png`）→ 继续阅读约 21s → 退出（exit_back=1798495230393）。
  - 熄屏暂停查询：`readRecord=129374`（较操作前 108973 **+20401ms ≈ 20.4s**，正确）；`session id=17 | 1798495165986 | 1798495186311 | 20325ms | words=304`；`detail=129877/912`；`daily=129`。
  - 点亮后未操作查询：`readRecord` 仍为 129374（未增加，熄屏 60s 未计入）。
  - 退出后：`readRecord=150229`（较操作前 **+41256ms = 41.3s ≈ 40s**，10 秒容差内；不含熄屏 60.35s）；`session id=18 | 1798495246509 | 1798495267697 | 21188ms | words=0`；两条会话间隔 = 1798495246509 − 1798495186311 = **60198ms**（熄屏停留不计入任何一段）；`detail=151065/912`（字数未重复）；`daily=150`。**熄屏前后两段分别保存**（17、18）。
- **B3 「独立关闭阅读记录」设置 —— PASS**
  - 设置入口：书 A 详情页右上角菜单 →「独立关闭阅读记录」（截图 `24_B3_book_a_menu.png`、`25_B3_book_a_disabled.png`，提示「已关闭本书阅读记录」；DB `books(qa_book_541).disableReadRecord=1`）。
  - 与设置同书的操作：打开书 A 阅读约 8s → HOME 后台约 6s → `am start` 回前台 → 继续约 5s → 退出。查询：`readRecord`、`readRecordSession`（仍 5 条）、`readRecordDetail`、`readRecordDaily` 均**完全无变化**（150229 / 151065 / 150），符合「不记录阅读时间」。
  - 随后导入书 B（qa_book_b_541，`disableReadRecord=0`，`27_B3_book_b_detail.png`）→ 打开阅读约 20s（截图 `28_B3_book_b_reader.png`）→ 退出。查询：**书 B 会话 `id=19 | qa_book_b_541 | 1798495359200 | 1798495379743 | 20543ms | words=304`**；`readRecord(qa_book_b_541)=20221ms`，`readRecordDetail(qa_book_b_541)=20543/304`；书 A 会话数仍 5、readRecord 未变。说明书 A 关闭记录 + 前后台切换后，再打开其他书阅读会话可正常开始并写入。
  - 恢复设置：书 A 详情菜单再次点击「独立关闭阅读记录」（截图 `29_B3_book_a_restored.png`，提示「已恢复本书阅读记录」），DB 两本书 `disableReadRecord=0`。

## 四、C 组 · 回归

- **C1 阅读、翻页、切换章节正常；退出重开后位置保持 —— PASS**
  - 书 B 阅读页：`第1章 第1章标题 1/3 5.0%`（`30_C1_open_book_b.png`）→ 点右侧翻页 ×2 → `3/3 5.0%`（`31_C1_flip_1.png`、`32_C1_flip_2.png`）→ 点中心菜单（`33_C1_reader_menu.png`）→ 目录（`34_C1_toc.png`，第1章 1/20 当前高亮）→ 点「第5章 第5章标题」→ `第5章 第5章标题 1/3 25.0%`（`35_C1_chapter5.png`）→ 返回退出（`36_C1_after_exit.png` 详情页显示「在读 · 第5章 第5章标题」）。
  - DB：`books(qa_book_b_541) durChapterIndex=4, durChapterPos=0, durChapterTitle=第5章 第5章标题`；再次点「阅读」打开 → `第5章 第5章标题 1/3 25.0%`（`37_C1_reopen_ch5.png`），位置保持。
- **C2 连续进出阅读页 5 次无崩溃、logcat 无 Flutter 断言 —— PASS**
  - `logcat -c` 后 5 轮「点书卡进入阅读页 → 2s → 返回退出 → 1s」：5 轮时间戳 1798495451937~1798495467783（每轮约 3.1s），每轮焦点均为应用；`38_C2_after_5_cycles.png` 书架正常。
  - 结束后 `pidof io.legado.flutter_legado` = 11234（存活）；`logcat -d | grep -cE "E/flutter|FATAL EXCEPTION|Assertion|deactivated|Unhandled|Looking up a deactivated"` = **0**；`logcat -b crash | grep -c io.legado.flutter_legado` = **0**；prefs `flutter.crash_last_crash=false`。
- **C3 无「上次运行发生崩溃」提示 —— PASS**
  - 安装后首启（`01_launch_after_install.png`）、多次重启（`04_shelf_a.png`、`43_cleanup_final_main.png`）均直接进入书架，无崩溃弹窗；prefs `flutter.crash_last_crash=false`；crash buffer 无 io.legado 记录。
- **C4 阅读记录页面书籍列表显示正常 —— PASS**
  - 截图 `39_C4_read_record_page.png`：已读 4 本 / 累计 31分钟6秒；列表：QA测试书一 24分32秒（2026-12-27）、QA预加载书一 2分35秒（2026-12-27）、qa_book_541 2分30秒（2026-12-29）、qa_book_b_541 1分28秒（2026-12-29）。
  - 与 DB 对照：`readRecord(qa_book_541).readTime=150229ms`（2分30秒）、`readRecord(qa_book_b_541).readTime=88210ms`（1分28秒），一致；列表与热力图区域渲染正常。

## 五、缺陷与观察项

- **缺陷：无**。上一版缺陷 DEF-540-01（回到前台时 `readRecord.readTime` 计入后台时间）已在本版修复并通过 A1/A2/A4/A5 复验。
- **观察项（非本批缺陷）**：
  - OBS-541-01（环境）：MuMu「Test测试」实例上 `input keyevent 26`（POWER）无法熄灭屏幕（`mWakefulness` 保持 `Awake`，多次重试与不带 `-d` 均如此）；B2 改用 `input keyevent 223`（KEYCODE_SLEEP）进入真实的熄屏/睡眠状态（`mWakefulness=Asleep`），再用 26 点亮。属模拟器按键行为，非应用问题；证据见 `55_evidence.txt` B2 节。
  - OBS-541-02（口径）：B1 通知栏展开 10.3s 被连续计入阅读时长（`readTime` 增加 51.55s 与开始到退出 51.56s 一致，单条连续会话）。任务书允许「通知栏期间 10 秒不计入也可以接受」，连续计入且前后两段无丢失，判 PASS。
  - OBS-541-03（prefs）：与基线逐条对比，prefs 仅 `flutter.lastBackup` 由 `1798407129375` 变为 `1798494478112`（安装后首次启动触发按日自动备份时间戳，发生在测试操作前，非用户设置改动）；其余所有项（含 `app_theme_mode=dark`、`firstOpen=false`、`crash_last_crash=false`）与基线一致。
  - 说明：A 组脚本中「继续阅读约 36 秒」实际执行约 33.3s、前台合计 57.4s（均落在 10 秒容差内）；`B1` 单会话未分段属任务书允许范围。

## 六、清理记录

设备：MuMu「Test测试」实例（192.168.100.62:5555），未清除应用数据、未卸载应用。
- UI 删除两本测试书：书架 → 更多 → 书架管理 → 逐本点删除 → 确认框「删除源文件」已勾选 → 删除（`40_cleanup_manage.png`、`41_cleanup_after_delete.png`）。删除后：`books=0`、`chapters=8`（基线值）、`cached_chapters=0`、`book_sources=0`、`servers=0`、`book_marks=0`、`highlights=0`。
- 恢复设置：书 A「独立关闭阅读记录」已通过菜单恢复（`29_B3_book_a_restored.png`，DB `disableReadRecord=0`；书 B 本就为 0）。
- DB 清理测试行（force-stop 后 sqlite3）：删除 `readRecord`、`readRecordSession`、`readRecordDetail` 中 `qa_book_541` / `qa_book_b_541` 的行；删除 `readRecordDaily` 的 `2026-12-29` 行。
- 终态与基线一致：`PRAGMA user_version=123`；`PRAGMA integrity_check=ok`；`books=0`、`chapters=8`、`cached_chapters=0`、`book_sources=0`、`servers=0`；`readRecord=2`（`|QA测试书一||1472658|1798372034922||-1|0`、`|QA预加载书一||155726|1798371935834||-1|0`，逐字段同基线）；`readRecordSession=0`、`readRecordDetail=0`；`readRecordDaily` 2 行（`2026-12-27|2087`、`2026-12-28|4049`）。
- 外部文件：`files/external_import/` 仅剩历史 `qa_volume_book.txt`；`/sdcard/Download/qa_book_541.txt`、`/sdcard/Download/qa_book_b_541.txt` 已删除（Download 无 qa_book 残留）。
- prefs：`42_cleanup_final_prefs.xml` 与 `00_baseline_prefs.xml` 逐条对比仅 `flutter.lastBackup` 一处自动时间戳差异（见 OBS-541-03），其余一致。
- 重启应用确认：`43_cleanup_final_main.png` 书架空态、深色主题、无崩溃提示；重启后 DB/prefs 仍为终态。
- 未改动同机 `io.legato.kazusa`（3.26.19）与 `com.legado.app.release`（3.26082823）的数据。

## 七、证据索引

| 证据 | 内容 |
|---|---|
| `00_build_log.txt` | `flutter build apk --debug` 日志（EXIT=0，Gradle 16.8s，grep cargo\|rustc = 0） |
| `00_install_log.txt` | `adb install -r` 输出（Success: streamed 336103003 bytes） |
| `00_baseline_prefs.xml` | 安装后、测试前基线 prefs |
| `01_launch_after_install.png` | 升级安装后首启直接进入书架（空态、深色） |
| `02_import_dialog.png` | 书 A 导入确认框（qa_book_541.txt） |
| `03_book_a_detail.png` | 书 A 导入后详情页 |
| `04_shelf_a.png` | 清理前重启后书架（书 A） |
| `08_A_resumed_reader.png` | A 组回到前台后的阅读页 |
| `09_A_after_exit_detail.png` | A 组退出后详情页 |
| `10_A5_read_record_page.png`、`11_A5_heatmap_expanded.png`、`12_A5_by_day.png` | A5 阅读记录页 / 热力图展开 / 按天视图（qa_book_541 57 秒） |
| `20_B1_statusbar_expanded.png` | B1 通知栏展开截图 |
| `22_B2_after_wakeup.png`、`23_B2_after_unlock.png` | B2 点亮后阅读页（1/3）、滑动后翻页（2/3，无锁屏） |
| `24_B3_book_a_menu.png`、`25_B3_book_a_disabled.png` | B3 书 A 菜单与「独立关闭阅读记录」开启（提示「已关闭本书阅读记录」） |
| `26_B3_import_b_dialog.png`、`27_B3_book_b_detail.png` | B3 书 B 导入确认框与详情页 |
| `28_B3_book_b_reader.png` | B3 书 B 阅读页 |
| `29_B3_book_a_restored.png` | B3 书 A 设置恢复（提示「已恢复本书阅读记录」） |
| `30_C1_open_book_b.png`~`37_C1_reopen_ch5.png` | C1 打开、翻页 1/2、菜单、目录、第5章、退出后详情、重开第5章 |
| `38_C2_after_5_cycles.png` | C2 5 轮进出后书架 |
| `39_C4_read_record_page.png` | C4 阅读记录页面书籍列表（4 本，数值与 DB 一致） |
| `40_cleanup_manage.png`、`41_cleanup_after_delete.png` | 清理：书架管理页、删书后空态 |
| `42_cleanup_final_prefs.xml`、`43_cleanup_final_main.png` | 清理后 prefs、重启后终态书架 |
| `55_evidence.txt` | 全程 DB 查询原始值与结果汇总（A1-A5、B1-B3、C1-C4、清理） |
| `qa_book_541.txt`、`qa_book_b_541.txt` | 测试书籍素材（宿主侧留档） |

## 八、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 环境 | 构建/安装/版本（2.0.541、versionCode 542；.so 指纹 `021ddfb9599b6bdb…` 未重编 Rust） | **PASS** |
| A | A1 readRecord.readTime 增加 57423ms（57.4s≈60s），不含后台 72.3s | **PASS** |
| A | A2 后台暂停 24223ms、回前台未操作仍 24223ms（未增加） | **PASS** |
| A | A3 会话 2 条独立（24138ms/304、33544ms/0），间隔 72262ms，字数 304 不重复 | **PASS** |
| A | A4 readRecordDetail 57682ms/304（57.7s），daily 57，不含后台 | **PASS** |
| A | A5 阅读记录页 57 秒、按天今天 57 秒、热力图正常，与 DB 一致 | **PASS** |
| B | B1 通知栏：readTime +51550ms（连续 51.55s），单条会话 51870ms/304 | **PASS** |
| B | B2 熄屏 60.35s：readTime +41256ms（41.3s≈40s），会话 17/18 两段分别保存，间隔 60198ms | **PASS** |
| B | B3 关闭记录的书 A 无记录；书 B 会话 20543ms/304 正常开启；设置已恢复 | **PASS** |
| C | C1 阅读/翻页/切章正常；退出重开位置保持第5章 1/3 25.0% | **PASS** |
| C | C2 连续进出 5 次无崩溃、logcat 0 条 Flutter 异常/断言 | **PASS** |
| C | C3 无「上次运行发生崩溃」提示（crash_last_crash=false，crash buffer 0） | **PASS** |
| C | C4 阅读记录页书籍列表正常（4 本，2 本测试书数值与 DB 一致） | **PASS** |
| 清理 | 删测试书/设置恢复/测试记录清理，DB 恢复基线；prefs 仅自动 lastBackup 差异 | **完成** |

**总体**：本批修复项全部通过实机复验。A 组（切后台再回前台）`readRecord.readTime` 增加 57.4s（≈60s），后台 72.3s 未被计入、回前台未操作时未增加，会话/明细/阅读记录页数值与不含后台口径一致（DEF-540-01 已修复）；B 组通知栏连续计时、熄屏 60s 不计入且会话分段、关闭记录书籍不影响他书会话；C 组回归与清理均完成。未发现新缺陷；仅记录 MuMu 实例 POWER 键不能熄屏的环境差异及 prefs 自动 lastBackup 时间戳变化两项观察项。
