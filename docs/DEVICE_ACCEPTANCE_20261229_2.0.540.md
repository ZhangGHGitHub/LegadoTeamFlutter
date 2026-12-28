# 2.0.540 设备验证报告 —— 阅读会话逐段保存 / 阅读总时长不计后台

- 验证日期：2026-12-29（UTC+8）
- 验证角色：实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.540**（versionCode **541**），**debug 变体**
- 被测提交：仓库 HEAD `658b5945c3`（版本递增）；本批修复提交 `6e6dc84934`（阅读会话逐段保存，阅读总时长不再包含后台时间）
- 本批改动：① 每一段阅读会话单独保存（不再在写入时合并相邻会话）；② 同一次阅读中同一章的字数只计一次；③ 阅读总时长 `readRecord.readTime` 回到前台重新计时、后台时间不计入；④ 保护措施：累计时长基数读取完成后才写入、连续保存进度不重复计时
- Rust .so：按任务书不重新编译；三 ABI `.meta` 的 `rustFingerprint` 一致 `021ddfb9599b6bdb7fe87407117bc33d00a91cfe7e68306313cb030cc63d5683`（前缀 `021ddfb9599b6bdb` 与任务书一致），`builtAt` 2026-12-29T03:57:41；`liblegado_ffi.so` mtime 2026-12-29 03:55
- 设备：MuMu「Test测试」实例（index 1）：SM-G9900 / Android 15 / API 35 / 1080x1920 / density 480 / adb shell uid=2000（非 root）
- 端点：现场探测——`MuMuManager.exe info -v all` 确认实例 1 在线（is_android_started=true、start_finished）；`MuMuManager.exe sh -v 1 -c "ip addr show"` 读得 wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555` 成功；`adb shell id` = uid=2000(shell)。未使用 info 报出的 adb_port
- 证据目录：`docs/evidence/batch_2.0.540_acceptance/`
- 状态：完成；**发现缺陷 DEF-540-01（高）：`readRecord.readTime` 在回到前台时仍把后台停留时间计入**；A4、A5 未通过，其余项通过

---

## 〇、验证清单与结果表

| 项 | 内容 | 结论 |
|---|---|---|
| 环境 | 构建 / 安装 / 版本确认（2.0.540、versionCode 541；.so 指纹 `021ddfb9599b6bdb…` 未重编 Rust） | **PASS** |
| A1 | 阅读 ~24s → 后台 ~72s → 前台 ~36s → 退出：会话表 2 条独立记录，各条不含后台，时长之和 60.1s（≈54s，容差内） | **PASS** |
| A2 | 两条会话字数之和=304（第1章正文字数，不是 608 双倍）；多章节不重复计字在 B1 验证 | **PASS** |
| A3 | readRecordDetail 当天阅读时长=60077ms（≈60s≈54s，不含后台 72s） | **PASS** |
| A4 | readRecord.readTime 增加 131804ms（131.8s，含后台 ~72s），远超约 54s | **FAIL（DEF-540-01）** |
| A5 | 阅读记录页当天阅读时长/热力图：按天显示 3 分 17 秒（197s，来自 readRecord/readRecordDaily），与 A3 明细（约 60s）不一致 | **FAIL（同 DEF-540-01）** |
| B1 | 连续阅读 160s：2 条会话（120s 自动提交）；时长和 160.36s≈实际 160.08s；字数和 912=第1/2/3章各 304 一次 | **PASS** |
| C1 | 打开后 <5 秒退出 ×3：readRecord.readTime 357649→363811（+6.2s），未被改成小值；会话/明细无新增 | **PASS** |
| C2 | 书 A 读 ~12s 后切书 B 读 ~12s：A +14315ms、B 14053ms，各自只含自身时长，无串值 | **PASS** |
| D1 | 阅读、翻页（3/3→2/3）、切章（目录→第5章 1/3 25.0%）正常；退出重开仍为第5章 1/3 25.0% | **PASS** |
| D2 | 阅读记录页面书籍列表（4 本）与热力图显示正常，数值与 DB 一致 | **PASS** |
| D3 | 连续进出阅读页 5 次：进程存活，logcat 0 条 Flutter 异常/断言 | **PASS** |
| D4 | 无「上次运行发生崩溃」提示；crash_last_crash=false；crash buffer 无记录 | **PASS** |
| D5 | 首次启动引导不再显示（覆盖安装后首启直接进书架） | **PASS** |
| 清理 | 删除两本测试书；清理测试阅读记录/会话/明细/每日数据；prefs 与基线完全一致 | **完成** |

---

## 一、环境与版本

| 项 | 内容 |
|---|---|
| 仓库状态 | HEAD `658b5945c3`（`chore: 版本递增 2.0.540+541 并同步双日志与计划文档`）；修复提交 `6e6dc84934`；`git status --porcelain` 空（工作区干净） |
| 构建前进程 | 无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行（多次检查均为 NO_MATCH） |
| .so 指纹 | 三 ABI（arm64-v8a / armeabi-v7a / x86_64）`rustFingerprint` = `021ddfb9599b6bdb7fe87407117bc33d00a91cfe7e68306313cb030cc63d5683`，`builtAt` 2026-12-29T03:57:41；未重新编译 Rust（构建日志 `grep -cE "cargo|rustc"` = 0） |
| 构建 | `cd flutter_legado && flutter build apk --debug` EXIT=0（Gradle 19.9s；APK `build/app/outputs/flutter-apk/app-debug.apk` 336,103,411 字节）日志 `00_build_log.txt` |
| 安装 | `adb -s 192.168.100.62:5555 install -r app-debug.apk` → `Success: streamed 336103411 bytes`（保留原应用数据，未卸载/未清数据） |
| 版本确认 | `dumpsys package io.legado.flutter_legado` → **versionName=2.0.540 / versionCode=541 / DEBUGGABLE**（安装前为 2.0.539/540）；lastUpdateTime=2026-12-29 04:13:04 |
| 设备 | MuMu「Test测试」实例（index 1）；SM-G9900，Android 15（API 35），1080x1920，density 480；`qemu.hw.mainkeys=1`；adb shell uid=2000（非 root，需 `run-as` 读私有目录）；本次应用运行在 display 0（`dumpsys window` mTopFocusedDisplayId=0，直接 `screencap -p` 可取全屏） |
| 升级前基线（安装后首启前快照） | `00_baseline_prefs.xml`（`app_theme_mode=dark`、`firstOpen=false`、`crash_last_crash=false`、`reader_theme_list=[]` 等）；`00_baseline_prefs.xml` 与终结 prefs 逐字节一致；DB：`PRAGMA user_version=123`、books=0、book_sources=0、readRecord=2（历史遗留 QA测试书一 1472658 / QA预加载书一 155726）、chapters=8、cached_chapters=0、readRecordSession=0、readRecordDetail=0、readRecordDaily 2 行（2026-12-27\|2087、2026-12-28\|4049）、servers=0 |
| 测试素材 | `qa_book_540.txt`、`qa_book_b_540.txt`（内容同 2.0.539 的 qa_book_539.txt：20 章 × 6 段 × 49 字，UTF-8 CRLF，17778 字节；每章区间 319 UTF-16 码元，净化后 304 字）；经 `adb push` + `am start -a android.intent.action.VIEW -c android.intent.category.DEFAULT -t text/plain -d file:///sdcard/Download/…` → 系统选择器选「仅此一次」→ 应用内「导入本地书籍」确认框 → 导入（`05_import_dialog.png`、`06_bookshelf_imported.png`、`15_import_b_dialog.png`、`16_book_b_detail.png`） |

## 二、A 组 · 切到后台再回来（复验重点）

操作：打开 qa_book_540 阅读页（第1章 第1章标题 1/3 5.0%）→ 阅读约 21 秒 → HOME（keyevent 3）→ 后台等待约 65 秒 → `am start` 回前台 → 继续阅读约 33 秒 → 返回退出。
实测（主机时间戳 ms）：tap=1798489148868、home=1798489172697、resume=1798489244680、exit=1798489280888；设备时钟约快 36957ms，换算后打开→HOME=23.8s、后台停留=72.0s、回前台→退出=36.2s（含截图/工具开销）。
截图：`07_A1_reader_opened.png`（打开）、`08_A1_resumed_reader.png`（回前台后）、`09_A1_after_exit_detail.png`（退出后）。

- **A1 会话逐段保存、各段不含后台、时长之和≈54s —— PASS**
  - `readRecordSession`（A 后）：
    - `id=3 | qa_book_540 | startTime=1798489185914 | endTime=1798489209672 | 时长=23758ms | words=304`
    - `id=4 | qa_book_540 | startTime=1798489281894 | endTime=1798489318213 | 时长=36319ms | words=0`
  - 两条独立会话（未合并）；两段间隔 1798489281894-1798489209672=**72222ms**（后台 65~72 秒未计入任何一段）；每段时长 23.8s / 36.3s 均远小于“后台 72s + 前台”；两段时长之和 = **60077ms（60.1s）≈54s**（差值 6.1s，10 秒容差内，为操作/截图开销）。
  - 对比上一版（DEF-539-01：单行 119s/608字）已修复。
- **A2 字数口径 —— PASS**
  - 两条会话字数之和 = 304 + 0 = **304**，等于第 1 章正文净化后字数（319 UTF-16 码元 − 重复标题 11 − 末尾空行 4 = **304**），**不是 608（两倍）**；证明回到前台后同一章不重复计字。
  - 回到前台后未切新章（A 场景保持第 1 章）；「新章节字数计入、同章跨段不重复」由 B1（连续阅读跨第 1/2/3 章，字数 304×3=912）验证。
- **A3 readRecordDetail 当天阅读时长≈54s —— PASS**
  - `readRecordDetail`：`qa_book_540 | date=2026-12-29 | readTime=60077 | readWords=304 | firstReadTime=1798489185914 | lastReadTime=1798489318213`
  - readTime=60.1s（≈54s，含 6s 操作开销），**不含后台 72s**。
- **A4 readRecord.readTime 增加≈54s —— FAIL（DEF-540-01）**
  - 操作前 `readRecord` 中无 qa_book_540 行（readTime=0）；操作后 `qa_book_540 | readTime=131804 | lastRead=1798489317864`。
  - 增加 **131804ms（131.8s）**，远大于前台 60.1s：多出约 71.8s ≈ 后台停留 72.2s。**阅读总时长仍包含后台时间**。
  - 诊断复现（见 `55_evidence.txt`）：进入阅读页 ~12s → HOME → 后台 ~15s：暂停后查 `readRecord.readTime=143957`（+12.1s，正确），回到前台约 3s 后未做任何操作即变为 `159255`（**+15.3s，等于后台间隔**），退出后 `197621`（+38.4s 前台，正确）。说明回到前台瞬间有一轮计时结算把后台间隔写入 readRecord。
  - 原因定位（读码）：`lib/src/screens/reader_screen.dart` 的 `didChangeAppLifecycleState` 把 `inactive`/`hidden`/`detached` 与 `paused` 同样处理为 `saveProgress() + pauseReadSession()`；Flutter 从后台返回前台时先派发 `hidden`→`inactive` 再派发 `resumed`，于是回前台时先执行 `saveProgress()` → `_upReadTime` 以「暂停时推进的计时标记」为起点、当前时刻为终点结算，把后台间隔计入 `readRecord.readTime`；随后 `resumed` 才重置 `_readStartMs` 并开启新会话（会话/明细不受影响，故 A1/A3 正确）。
- **A5 阅读记录页面当天阅读时长/热力图与数据一致 —— FAIL（同 DEF-540-01）**
  - 截图：`10_A5_read_record_page.png`（已读 3 本 / 累计 30分26秒；qa_book_540 阅读时长 **3分17秒**，最后阅读 2026-12-29）、`11_A5_heatmap_expanded.png`（热力图展开：按年格阵、按时长/按本数、少→多图例，近期末端有浅色格）、`12_A5_by_day.png`（按天：今天 2026-12-29 **3分钟17秒**）。
  - 与 DB 对照：截图时 `readRecord(qa_book_540).readTime=197621`（3分17秒）、`readRecordDaily 2026-12-29=197`、`readRecordDetail.readTime=110853`（1分50秒）。页面数字与 `readRecord`/`readRecordDaily` **一致**，但该值因 DEF-540-01 包含了后台时间（A 为主 + 诊断段），与 A3 明细口径（不含后台）不一致，页面当天时长明显偏大 → 按「与上述（不含后台）数据一致」口径判 **FAIL**。
  - 注：截图在 A 诊断之后采集，readRecord/readRecordDaily 含 A 段 + 诊断段累计；不影响结论。

## 三、B 组 · 较长时间的阅读

- **B1 连续阅读 2 分 40 秒（不切后台、期间翻页 6 次） —— PASS**
  - 调度（主机相对 T0 ms）：20.1s/40.3s/60.1s/80.1s/100.1s/125.1s 各点按阅读页右侧（900,960=下一页），160.1s 时返回退出（`b_schedule_times.txt`）。
  - 截图：`13_B1_after_3_flips.png`、`14_B1_after_6_flips.png`（翻页后页面内容变化）；结束进度 `books(qa_book_540) durChapterIndex=2（第3章 第3章标题）durChapterPos=0`（6 次翻页到第 3 章第 1 页）。
  - `readRecordSession`（B 新增）：
    - `id=7 | startTime=1798489566921 | endTime=1798489667273 | 时长=100352ms | words=608`
    - `id=8 | startTime=1798489667273 | endTime=1798489727278 | 时长=60005ms | words=304`
  - 结论：**2 条会话**（120 秒自动提交：第一次提交 100.4s，第二段续到退出 60.0s）；两条时长之和 = **160357ms ≈ 实际 160.1s**（误差 0.3s）；字数之和 = **912 = 第1章 304 + 第2章 304 + 第3章 304**（各章一次，跨自动提交分段不重复计字）。
  - 同段 `readRecord.readTime`：197621 → 357649（**+160028ms = 160.0s**，无后台场景下正确）；`readRecordDetail`：110853/608 → 271210/1520（+160357ms/+912 字）；`readRecordDaily 2026-12-29`：197 → 357。

## 四、C 组 · 保护措施

- **C1 打开后 <5 秒退出 ×3 —— PASS**
  - 操作前：`readRecord(qa_book_540).readTime=357649`，max(session id)=8，detail=271210/1520，daily=357。
  - 3 轮：点开书（进入阅读页）→ sleep 2 → 返回退出 → sleep 2。
  - 操作后：`readRecord.readTime=363811`（**+6162ms**，约每轮 2s 前台；未被改写成 0/极小值），lastRead=1798489766161；`readRecordSession` 仍 8 行（<10s 不提交，无新增）；`readRecordDetail` 仍 271210/1520；daily=363。
- **C2 先读 A 再直接切到 B 阅读后退 —— PASS**
  - 操作前：`readRecord(qa_book_540)=363811`；`qa_book_b_540` 无记录。先导入书 B（`qa_book_b_540`，20 章）。
  - 操作：书架→书 A 阅读约 12s→返回→书架→书 B 阅读约 12s→返回。
  - 操作后 `readRecord`：`qa_book_540=378126`（**+14315ms**）、`qa_book_b_540=14053`（**+14053ms**）。
  - 会话新增：`id=9 | qa_book_540 | 14650ms | 304 字`、`id=10 | qa_book_b_540 | 14386ms | 304 字`；明细：qa_book_540 285860/1824、qa_book_b_540 14386/304。
  - 结论：两书各自只增加各自的阅读时长，一本书的记录中没有另一本书的数值。

## 五、D 组 · 回归

- **D1 阅读、翻页、切换章节正常；退出重开后阅读位置保持 —— PASS**
  - 重新打开书 A：阅读页显示「第3章 3/3 15.0%」（`18_D1_reopen_ch3.png`）→ 点左侧区域上一页 →「2/3 15.0%」（`19_D1_prev_page.png`）→ 点中心打开菜单（`20_D1_reader_menu.png`）→ 目录页（`21_D1_toc.png`，当前第3章高亮、3/20）→ 点「第5章 第5章标题」→「第5章 第5章标题 1/3 25.0%」（`22_D1_chapter5.png`）→ 返回退出（回到书架，`23_D1_after_exit_detail.png`）。
  - DB：`books(qa_book_540) durChapterIndex=4, durChapterPos=0, durChapterTitle=第5章 第5章标题`；再次从书架打开 →「第5章 第5章标题 1/3 25.0%」（`24_D1_detail_ch5.png`）→ 位置保持。
- **D2 阅读记录页面书籍列表和热力图显示正常 —— PASS**
  - 我的 → 阅读记录（`26_D2_read_record_page.png`）：已读 4 本 / 累计 35分钟6秒；列表：QA测试书一 24分32秒（2026-12-27）、QA预加载书一 2分35秒（2026-12-27）、qa_book_540 7分44秒（2026-12-29）、qa_book_b_540 14秒（2026-12-29）。
  - 热力图展开（`27_D2_heatmap_expanded.png`）：按年格阵、按时长/按本数切换、少→多色阶图例，近期末端有浅色格。
  - 与 DB 对照：`readRecord` qa_book_540=464116ms（7分44秒）、qa_book_b_540=14053ms（14秒），一致。
- **D3 连续进出阅读页 5 次无崩溃、logcat 无 Flutter 断言 —— PASS**
  - `logcat -c` 后 5 轮「点书卡（书架直接进入阅读页）→ sleep 2 → 返回退出 → sleep 1」。
  - 结束后 `pidof io.legado.flutter_legado` = 7273（存活）；`logcat -d | grep -cE "E/flutter|FATAL EXCEPTION|Assertion|deactivated|Unhandled|Looking up a deactivated"` = **0**；`logcat -b crash` 无 io.legado 记录；`flutter.crash_last_crash=false`；`25_D3_after_5_cycles.png` 书架正常。
- **D4 无「上次运行发生崩溃」提示 —— PASS**
  - 安装后首启、D3 结束后、清理后重启均直接进入界面无弹窗；prefs `flutter.crash_last_crash=false`；`logcat -b crash` 无 io.legado 记录（`01_launch_check_0.png`、`31_cleanup_final_main.png`）。
- **D5 首次启动引导不再显示 —— PASS**
  - 覆盖安装后首次 `am start` 直接进入书架（空态、深色，`01_launch_check_0.png`），无引导页；基线 `flutter.firstOpen=false` 保留。

## 六、缺陷与观察项

- **DEF-540-01（高）：回到前台时 `readRecord.readTime` 仍把后台停留时间计入（A4/A5 失败）。**
  - 复现：阅读页阅读约 24 秒 → HOME 后台约 72 秒 → `am start` 回前台（约 3 秒内即可观察）→ 继续阅读约 36 秒 → 返回退出。查询 `readRecord(qa_book_540).readTime`：操作前无记录，退出后 `131804ms`（≈ 前台 60.1s + 后台 72.2s），不是约 54~60s。
  - 最小诊断：阅读 12s → HOME → 后台 15s；暂停时 `readRecord.readTime=143957`（+12.1s，正确）；回前台 3 秒内未操作即变为 `159255`（**+15.3s = 后台间隔**）；退出后 `197621`（+38.4s 前台，正确）。说明后台时间是在「回到前台」瞬间被结算进 readRecord，而不是从退出时的结算进入。
  - 影响：`readRecord.readTime`（A4）偏大；`readRecordDaily`（由 `upsert_read_record` 按 readRecord 差值累加）随之偏大；阅读记录页的按天「今天阅读时长」、热力图（A5）与「累计阅读时长」显示偏大；与 `readRecordDetail`（A3 正确）口径不一致。会话表（A1）与字数（A2）正确。
  - 原因定位（读码）：`lib/src/screens/reader_screen.dart` `didChangeAppLifecycleState` 将 `inactive`、`hidden`、`detached`、`paused` 一并处理为 `saveProgress() + pauseReadSession()`。Flutter 从后台恢复前台时会依次派发 `hidden` → `inactive` → `resumed`（与进入后台时同样经过 inactive/hidden），因此在 `resumed` 之前先触发了一次 `saveProgress()`；此时 `_readStartMs` 仍是暂停时推进的标记，`_upReadTime` 以当前时刻（≈回前台时刻）减去暂停标记作为 delta 写入 `readRecord.readTime`，把后台间隔算成了阅读时长；紧接着 `resumed` 的 `resumeReadSession()` 才重置 `_readStartMs` 并开启新会话（所以会话与明细不受影响）。
  - 建议：生命周期处理只对真正的后台状态（如 `paused`，必要时 `detached`）执行暂停/保存，不把 `inactive`/`hidden` 当作进入后台（或记录上一次状态、只在从 `resumed` 向 `hidden`/`paused` 迁移时暂停）；另可在 `saveProgress` 结算时对 `_readTimeAccountedUntilMs` 与暂停时刻做保护，若距暂停已跨越 `hidden→resumed` 场景不计后台间隔。需补一条设备/组件级用例覆盖「resume 时先派发 hidden/inactive」。
  - 证据：`55_evidence.txt`（A 组与 A4 诊断节）、`07`/`08`/`09`、`10`/`11`/`12` 截图、`b_schedule_times.txt`。
- **观察项（非本批缺陷）**：
  - 通过 `am start -a VIEW -t text/plain -n io.legado.flutter_legado/io.legado.flutter.MainActivity -d file:///…`（显式组件）在应用进程中投递时，应用内导入对话框未弹出（`app_links` 收到 intent，未见应用 own channel 处理）；改为 2.0.539 同路径的隐式 intent（加 `-c android.intent.category.DEFAULT`）经系统选择器「仅此一次」后正常弹出「导入本地书籍」确认框并导入成功。属导入入口行为差异，非本次验证清单范围，仅作记录；不推测原因。
  - A 组的「回到前台后阅读新章节字数计入」未在 A 场景单独做（A 保持同一章），由 B1 跨 3 章验证每章只计一次（912=304×3）覆盖。

## 七、清理记录

主验证设备（192.168.100.62:5555，未清应用数据、未卸载应用）：
- UI 删除两本测试书：书架 → 更多 → 书架管理 → 删除 → 确认框（「删除源文件」已勾选）→ 删除（`28_cleanup_manage.png`、`29_cleanup_after_delete.png`，提示「已删除 1 本书籍」/「已删除 1 本书籍」，最终书架为空）。
- 删除后核对：`books=0`、`chapters=8`（历史遗留）、`cached_chapters=0`、`files/external_import/` 仅剩历史 `qa_volume_book.txt`。
- DB 清理测试行（force-stop 后 sqlite3）：`readRecord`、`readRecordSession`、`readRecordDetail` 中 `qa_book_540` / `qa_book_b_540` 的行全部删除；`readRecordDaily` 删除本次产生的 `2026-12-29` 行。
- 终态与基线逐项一致：`PRAGMA user_version=123`；`books=0`、`book_sources=0`、`servers=0`、`chapters=8`、`cached_chapters=0`、`readRecord=2`（QA测试书一 1472658 / QA预加载书一 155726，lastRead/字段同基线）、`readRecordSession=0`、`readRecordDetail=0`、`readRecordDaily` 2 行（`2026-12-27|2087`、`2026-12-28|4049`）；`PRAGMA integrity_check=ok`。
- prefs：`32_cleanup_final_prefs.xml` 与 `00_baseline_prefs.xml` diff 为空（完全一致，含 `flutter.firstOpen=false`、`crash_last_crash=false`、`app_theme_mode=dark` 等）。
- 设备存储删除：`/sdcard/Download/qa_book_540.txt`、`/sdcard/Download/qa_book_b_540.txt`、`/sdcard/qa540_dump.xml`（复核 Download 无 qa_book 残留）。
- 重启应用确认：`31_cleanup_final_main.png` 书架空态、深色主题、无崩溃提示；重启后 DB/prefs 仍为基线值。未动 `com.legado.app.release` 与 `io.legato.kazusa` 的数据。

## 八、证据索引

| 证据 | 内容 |
|---|---|
| `00_build_log.txt` | `flutter build apk --debug` 日志（EXIT=0，grep cargo\|rustc = 0） |
| `00_baseline_prefs.xml` | 主设备安装后基线 prefs（与终结 prefs 一致） |
| `01_launch_check_0.png` | 安装后首启直接进入书架（D5） |
| `02_import_dialog.png`、`02_import_dialog2.png`、`03_import_dialog.png` | 显式 intent 投递未弹导入框的记录 |
| `04_import_chooser.png` | 隐式 VIEW intent 的系统「使用阅读打开」选择器 |
| `05_import_dialog.png`、`06_bookshelf_imported.png` | 应用内「导入本地书籍」确认框、导入后的详情页 |
| `07_A1_reader_opened.png`、`08_A1_resumed_reader.png`、`09_A1_after_exit_detail.png` | A 组打开阅读页、回前台、退出后详情页 |
| `10_A5_read_record_page.png`、`11_A5_heatmap_expanded.png`、`12_A5_by_day.png` | A5 阅读记录页 / 热力图展开 / 按天视图 |
| `13_B1_after_3_flips.png`、`14_B1_after_6_flips.png` | B1 翻页后的阅读页 |
| `b_schedule_times.txt` | B1 160s 调度时间戳（tap/exit） |
| `15_import_b_dialog.png`、`16_book_b_detail.png` | 书 B 导入确认框与导入后详情 |
| `17_C2_after_switch.png`、`18_D1_reopen_ch3.png`、`19_D1_prev_page.png`、`20_D1_reader_menu.png`、`21_D1_toc.png`、`22_D1_chapter5.png`、`23_D1_after_exit_detail.png`、`24_D1_detail_ch5.png` | C2 切换后书架 / D1 位置保持、翻页、菜单、目录、切章、重开 |
| `25_D3_after_5_cycles.png` | D3 5 轮进出后状态 |
| `26_D2_read_record_page.png`、`27_D2_heatmap_expanded.png` | D2 阅读记录页与热力图 |
| `28_cleanup_manage.png`、`29_cleanup_after_delete.png`、`30_cleanup_prefs_before.xml`、`31_cleanup_final_main.png`、`32_cleanup_final_prefs.xml` | 清理管理页、删书后、清理前/后 prefs、终态书架 |
| `55_evidence.txt` | 全程 DB 查询原始值与结果汇总（A1-A5、诊断、B1、C1、C2、D1-D5、清理） |
| `qa540_dump.xml` | 系统选择器 UI 转储（定位「仅此一次」bounds） |
| `qa_book_540.txt`、`qa_book_b_540.txt` | 测试书籍素材（宿主侧留档） |

## 九、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 环境 | 构建/安装/版本（2.0.540、versionCode 541；.so 指纹 `021ddfb9599b6bdb…` 未重编 Rust） | **PASS** |
| A | A1 会话逐段保存（2 条独立、各段不含后台、和 60.1s≈54s） | **PASS** |
| A | A2 会话字数之和=304=第1章正文字数（非两倍） | **PASS** |
| A | A3 readRecordDetail 当天 60077ms（≈54s，不含后台） | **PASS** |
| A | A4 readRecord.readTime 增加 131804ms（含后台 72s，应约 54s） | **FAIL（DEF-540-01，高）** |
| A | A5 阅读记录页当天时长/热力图与「不含后台」数据一致 | **FAIL（同 DEF-540-01）** |
| B | B1 连续 160s：2 条会话（120s 自动提交）、时长和 160.4s、字数 912=3 章各 304 | **PASS** |
| C | C1 打开后 <5s 退出 ×3：readTime +6.2s，未被改小，会话/明细无新增 | **PASS** |
| C | C2 书 A→书 B 切换：各自只增加自身时长（A +14.3s、B +14.1s） | **PASS** |
| D | D1 阅读/翻页/切章正常；退出重开位置保持（第5章 1/3 25.0%） | **PASS** |
| D | D2 阅读记录页书籍列表与热力图显示正常（4 本，数值与 DB 一致） | **PASS** |
| D | D3 连续进出 5 次无崩溃、logcat 0 条 Flutter 异常 | **PASS** |
| D | D4 无「上次运行发生崩溃」提示 | **PASS** |
| D | D5 首次启动引导不再显示 | **PASS** |
| 清理 | 删测试书/测试记录、恢复 prefs 与 DB 基线、删除设备测试文件 | **完成** |

**总体**：阅读会话逐段保存与字数去重（A1/A2）、逐日明细（A3）、长时间阅读（B1）、保护措施（C1/C2）及回归（D1-D5）均通过；但本次复验的核心修复项之一「阅读总时长不再包含后台时间」在实机上未生效——回到前台时 `hidden`/`inactive` 生命周期事件触发提前结算，`readRecord.readTime` 仍包含后台停留时间，并连带影响 `readRecordDaily` 与阅读记录页当天时长/热力图（A4/A5 FAIL，DEF-540-01，高）。建议修复后再复验。
