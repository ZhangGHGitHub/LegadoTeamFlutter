# 2.0.524+525 设备验证补验报告 —— 详情页已删除判定两段式（`adbfd0532c`）/ 发现页批量加书架（上次 D-5 未验证项）

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.524**（versionCode **525**），**debug 变体**
- 被测提交：仓库最新 `72d38c32f2`（含主体验收提交 `8846156ea9` + 详情页判定修改 `adbfd0532c` + 主体验收报告提交；Rust 无改动）
- 补验依据：主体验收报告 `docs/DEVICE_ACCEPTANCE_20261227_2.0.524.md` 之 D-5 未验证项与 D-4/修复⑤未直接触发说明；`adbfd0532c` 提交说明（两段式判定：getBook 空 + 书架仍列着 → 先 `bookshelfNotifier.refresh()` 复核 → 已无此书才判「书籍不存在」提示并返回，仍列着则兜底渲染）
- 证据目录：`docs/evidence/batch_2.0.524_acceptance_supplement/`
- 状态：**终稿**（全部项完成，清理复核通过）

---

## 〇、补验范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust 不重编；版本号未变，以安装时间确认新包） |
| 二 | 测试网站启动（端口 18931，adb reverse）+ 11 个测试书源导入 |
| A | 正常打开详情页不受影响：A1 书架点击在架书详情正常；A2 搜索结果打开未在架书详情正常 |
| B | 已删除的书提示「书籍不存在」：应用运行中经 run-as sqlite3 删除自己加入的测试书记录构造幽灵态 → 点击 → 提示 + 返回 + 书架消失 + 无崩溃（前后各计书数） |
| C | 发现页批量加书架（上次 D-5 未验证项）：仓库外新建带发现功能的临时书源 → 发现页书籍列表 → 加书架 → 书架立即显示 |
| 清理 | 删除全部书源（含临时源）与书籍；移除端口转发；关闭测试网站并确认端口释放 |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

---

## 一、构建与安装 —— **PASS**

### 1.1 构建（debug 变体，含 `adbfd0532c`）

- 顺序按防内存协议：实例先关（构建前 `MuMuManager.exe info -v 1` 实测 `is_process_started=true` → `control -v 1 shutdown` errcode 0 → 轮询至 `is_process_started=False`）→ `CARGO_BUILD_JOBS=4` 前台单条 `flutter build apk --debug`（flutter_legado/ 内，超时上限 600s）→ 结束后清理 GradleDaemon → 再启动模拟器。构建期间未做其他事情。
- 构建窗口 **04:40:57 → 04:41:25**（宿主机钟），Gradle `assembleDebug` **23.6s**，`BUILD_EXIT=0`，**一次成功无超时重跑**。
- **Rust 未重编**：构建日志 cargo/rustc 匹配 **0** 次（grep 实测；任务说明 Rust 无改动，与日志一致）。
- 产物 `flutter_legado/build/app/outputs/flutter-apk/app-debug.apk`：335,705,444 字节，mtime 2026-12-27 04:41。
- aapt badging（build-tools/36.1.0）：`versionCode='525' versionName='2.0.524'`，minSdk 24 / targetSdk 36 / compileSdk 36。
- GradleDaemon 清理：检出命令行含 `GradleDaemon` 的 java 进程 1 个（PID 78956）→ taskkill /F → java 进程计数 **0** → 随后 `control -v 1 launch`（04:41:35，errcode 0），轮询 2 次至 `is_android_started=True`、`player_state=start_finished`。
- 连接：`sh -v 1 -c "ip addr show"` → wlan0 = **192.168.100.62/24**（与上次相同）；`adb connect` → device；`sys.boot_completed=1`；`id` → uid=2000(shell) 非 root。
- 证据：`01_flutter_build.log`、`02_build_apk_facts.txt`。

### 1.2 安装与冒烟（新包确认）

- `scripts/emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`：**7/7 PASS，退出码 0**（证据 `00_smoke_build_install.log`）：在线 / 复用 APK / 安装成功 / 已装版本与 pubspec 一致（2.0.524）/ 进程存活 / 无崩溃日志 / 无历史崩溃弹窗 / UI 主界面正常（书架/发现/订阅/我的）。
- **新包确认（版本号未变，以安装时间为准）**：`dumpsys package` → `lastUpdateTime=2026-12-27 04:42:27`（设备钟；上次安装为 04:07:56 → **时间已更新，确认装上了含 `adbfd0532c` 的新包**）；`firstInstallTime=2026-11-19 08:20:16` 未变（覆盖安装、数据保留、未卸载）。
- 注：设备钟与宿主机钟存在约 16s 偏差（宿主机 04:42:11 时设备已报 04:42:27），本报告时间线各按来源标注。
- 安装后未再运行任何构建命令。证据：`03_installed_version.txt`。

## 二、测试网站与书源导入 —— **PASS**

### 2.1 连接方式（与上次相同：adb reverse 端口转发）

- 测试网站（宿主机后台任务）：`python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931`，日志 `C:\Users\admin\AppData\Local\Temp\qa_helper\site_supp.log` 留证；启动输出正常；宿主机自测 `curl http://127.0.0.1:18931/` → **200**。
- `adb -s 192.168.100.62:5555 reverse tcp:18931 tcp:18931` → 注册成功（`reverse --list` → `host-16 tcp:18931 tcp:18931`）。
- guest 隧道核验（以站点日志为权威证据）：guest 侧 `toybox nc` 探测命令 stdout 因缓冲未回显（工具怪癖，如实登记），但站点日志记录到 guest 经隧道发出的请求：`[04:42:29] GET / HTTP/1.0 200`（guest printf 探测）与应用导入实际拉取 `[QA-SITE 04:43:00] SERVE /sources.json sources=11` + `GET /sources.json 200` → **隧道连通确证**。
- 证据：`06_connection_method.txt`。

### 2.2 书源导入与启用确认

- 路径：我的 → 书源管理（导入前确认「暂无书源」0/0，干净起点）→ 右上角「更多选项」(1014,156) → **网络导入** (720,714) → 「从 URL 导入书源」对话框输入 `http://127.0.0.1:18931/sources.json` → 导入 → 确认页 **11/11 默认全选**（证据 `04_import_confirm_page.png`）→ 确认 → SnackBar「导入完成」。
- 导入后列表 dump + 滚动遍历核对：**11 个书源全部存在、全部「开启」、分组均为（QA网络测试）**（证据 `05`/`05b`）：基本UTF8 / GBK-meta声明 / GBK无声明 / WebView脚本页 / 失败重试 / 请求头回显 / bodyJs加工 / dnsIp自定义解析 / 代理请求 / 慢响应 / 脚本请求一致性。
- DB 只读核验：`SELECT COUNT(*) FROM book_sources` → **11**；底栏「全选（0/11）」总数一致。

## 三、A 项：正常打开详情页不受影响 —— **A1 PASS / A2 PASS**

对应 `adbfd0532c` 改动语义：getBook 有记录 → 正常显示；书架本就没列此书（搜索入口）→ 保持兜底渲染，不提示、不返回。

### 3.1 A1 书架点击在架书 → 详情页正常 —— **PASS**

- 基本UTF8 源搜索 QA：「结果 2 · 进度 1/1」（QA测试书一/QA作者甲、QA测试书二/QA作者乙；站点日志 `GET /search/utf8?q=QA 200`）。证据 `07`。
- 书一详情「加书架」(153,1135) → 按钮变「**已在书架**」+ SnackBar「《QA测试书一》已加入书架」；书二同法加架。回书架（未重启）：**两本立即显示**（全部 Tab 1 of 1）。证据 `08`。DB `books=2`（bookUrl 分别为 /book/1.html、/book/2.html）。
- **交互语义（如实记录，非缺陷）**：书架**普通点按封面直接进入阅读器**（证据 `08b` dump：章节/正文/进度节点）；进入**详情页**需**长按**（800ms 合成，与主体验收 D-8 相同语义）。
- 长按书一 → 详情页（等待 3s+ dump 耗时，未自动返回）：书名/作者/来源/换源/**已在书架**/查看目录/书源/阅读记录/「在读 · 第1章」「最新 · 第2章」/「共 2 章 | 未读」/简介/阅读 FAB **完整渲染**；全 dump「**书籍不存在**」出现次数 **0**。证据 `09`。
- 附带 DB 副作用登记：readRecord 1 行（点按封面进阅读器产生，清理阶段处理）。

### 3.2 A2 搜索结果打开未在架书 → 详情页正常 —— **PASS**

- 失败重试源行菜单（菜单头核验「QA网络-失败重试」）→ 搜索 QA：站点日志 `FLAKY /flaky/search/2 第1/2次 503 → 200（失败次数已用尽）`（retry:2 消费正确）→「结果 2」QA重试书一/QA重试书二。证据 `10`。
- 点 **QA重试书二**（bookUrl `/flaky/book/2,{"retry":2}` 唯一，**未在架且 DB 无记录**）→ 详情页（等待 6s+，含详情路径 503→200 重试与 /toc/2.html 200，站点日志可证）：书名 QA重试书二 / 作者 QA作者乙 / 来源：QA网络-失败重试 / 按钮「**加书架**」（未在架语义正确，未点按）/ 查看目录 / 书源 / 阅读记录 / 「共 1 章 | 未读」/ 简介「重试验证用书籍详情（/flaky/book 成功后返回）。」/ 阅读 FAB——**完整兜底渲染，无「书籍不存在」提示（0 次），未自动返回**。证据 `11`。
- DB 复核：`books` 仍 **2**（兜底渲染不写新行，QA重试书二未入库）。
- 附带观察（与 D-10/主体验收一致，非本修复项症状）：从未读过的书详情显示「在读 · 第1章 QA正文标记三」行（内存态显示）。
- 操作事故登记（无副作用）：书源列表曾滚动导致首次点错行菜单（打开「失败重试」菜单），Back 关闭后回顶部重新定位「基本UTF8」行，未执行任何菜单操作项。

## 四、B 项：已删除的书提示「书籍不存在」 —— **PASS**

完整记录见证据 `14b_b_ghost_book_record.txt`（含 SQL、前后计数、时间线）。

- **幽灵态构造（按任务方法）**：书架停留页上 UI 2 本 / DB books=2（术前各计一次）→ 应用运行中 `run-as sqlite3` 执行 `DELETE FROM books WHERE bookUrl='http://127.0.0.1:18931/book/2.html'`（**只删自己加入的测试书二**，changes()=1，DB books=1）→ 1s 内书架 UI **仍显示 2 本**（应用 unaware，证据 `13`）。
- **点击该书（长按进详情页判定路径）**：出现 SnackBar「**书籍不存在**」（文案与 `AppStrings.bookNotExist` 中文一致）→ **自动返回书架页面** → 书架上该书**消失**（仅剩书一，`refresh()` 复核已把数据源重载进书架通知器，UI 与 DB 一致）→ 无崩溃（pid 2294 全程未变、`crash_log.txt` 不存在）。证据 `14` + dump1（+1.5s，SnackBar 在屏）/dump2（+4s，稳定态）。
- **术后计数**：书架 UI 1 本 / DB books=1（一致）。
- 与 `adbfd0532c` 语义对应：本项走通「getBook 空 + 书架仍列着 → refresh() 复核 → 已无此书 → 判已删除（置错误态 + 提示 + 返回）」分支；「刷新后仍列着 → 兜底渲染不提示不返回」分支由 A 项路径覆盖（A1 getBook 有记录、A2 书架未列此书，均正常渲染）。
- 附带登记：首次 DELETE 尝试因 shell 引号嵌套失败（`unrecognized token: ':'`），纠正引号方案后成功，失败尝试无任何数据副作用。

## 五、C 项：发现页批量加书架（上次 D-5 未验证项） —— **PASS**

完整记录见证据 `20_c_explore_record.txt`。

- **临时书源构造（仓库之外）**：`C:\Users\admin\AppData\Local\Temp\qa_helper\qa_explore_serve\qa_explore_tmp.json`（JSON 数组 1 源），经宿主机临时静态服务（`python -m http.server 18932` + adb reverse tcp:18932）由应用「网络导入」URL 导入；**未修改 `scripts/booksource_test_site/` 任何文件**。要点：`enabledExplore=true`、`ruleExplore` 参照基本UTF8 源 ruleSearch。
- **发现页地址适配（如实说明）**：任务建议的 `/qa/search` 经只读核查为测试网站书源**占位页**（`test_site_server.py` 对 `/qa/*` 恒返回纯文本「书源占位页面」，无书籍列表元素，规则无法解析出书籍）→ 改用测试网站**真实搜索页** `http://127.0.0.1:18931/search/utf8?q=QA`（固定关键词）作发现页地址，符合任务「测试网站没有单独提供发现页」的意图。
- **格式修正（QA 侧构造问题，非应用缺陷）**：首版 exploreUrl 为裸 URL，经 Rust `parse_explore_url`（`rust/legado-core/src/explore.rs:130` 纯文本分支）解析为「仅标题、url=None」→ 芯片 `hasUrl=false` 不可点击（实测点按无导航）。修正为 Legado 标准「**标题::URL**」格式（`QA搜索::http://…`），删除旧临时源重新导入 + 重启应用清分类缓存后，芯片「QA搜索」可点击（dump clickable=true 实证）。
- **验证链路（全部实测）**：发现页显示「QA网络-临时发现源」（**不再「当前没有发现源！」**，证据 `16`；书源管理行徽标「标志:发现已启用」）→ 展开行点芯片「QA搜索」（证据 `16c`）→ **发现书籍列表页**「QA搜索 - QA网络-临时发现源」2 本（QA测试书一/二，证据 `17`；站点日志 `04:49:25 GET /search/utf8?q=QA 200`）→ 顶栏「加入书架」(750,156) → SnackBar「**已加入书架 2 本**」（证据 `18`）→ **返回书架（未手动刷新、未重启）立即显示 2 本**（证据 `19` + dump；DB books=2）。
- 即 D-5 修复路径（`explore_show_screen.dart` importBooks 后 `bookshelfNotifier.refresh()`，537919af37①）**实机验证通过**。
- 交互事故登记（无数据副作用，详见证据 `20` §四）：① 首次加架点击坐标误用命中「切换为紧凑」（按 dump 实际 bounds 纠正后成功，误拍图存 `17b`）；② 重拍证据时一次导航链路断裂（搜索栏展开态误点），逐步核验后重做完整链路，核心判定在断裂前一轮已达成，重做轮为幂等重复加架；③ 应用重启一次（清分类缓存，非崩溃）。
- 计数说明：书一原已在架，importBooks（Rust RoomImporter 判重）计数仍报「2 本」，如实登记；书二为 B 项删除后重新插入。

## 六、清理 —— **完成，复核通过**

完整记录见证据 `21_cleanup_verification_record.txt`（§1-§9 逐操作核验汇总），日志存档 `21b_site_log_full.txt`（站点 33 行终态）/ `21c_tmpserve_log.txt`（临时服务 5 行终态）。

- **删书（UI）**：书架管理逐本确认删除《QA测试书一》《QA测试书二》→ 管理页空态 → 书架空态「(๑•́ ₃ •̀๑)/书架还空着…」，无任何 QA 残留节点；DB `books=0`、`chapters=0`（UI 删书章节联动清理）。附带登记：管理页两书来源均显示「QA网络-临时发现源」（C 项幂等重复加架覆盖来源字段，自然结果，非缺陷）。
- **删源（UI）**：书源管理「全选（12/12）」→「确定要删除选中的 12 个书源吗？」→ 确认 →「暂无书源」+ SnackBar「已删除所选书源」+「全选（0/0）」；含临时发现源。DB `book_sources=0`、`book_groups=0`（分组标签随源删除消失，与 523 观察一致）。
- **残留表精确 DELETE（run-as sqlite3，只删本次补验自产数据）**：readRecord 1→0（QA测试书一阅读记录，UI 删书不清理阅读记录，既往一致模式）、readRecordDaily 1→0（2026-12-27 当日 8 秒）、cached_chapters 2→0（/book/1.html 第1/2章阅读器缓存）、search_keywords 1→0（QA，usage=2）、caches 3→1（删 config:searchScope/config:searchGroup，**保留 config:threadCount** 应用自管配置）；各 changes() 与普查值逐一对账一致。`highlight_tag_rules` 既有行「验收高亮组」保留未触碰（非本次产生，先例一致）。
- **服务与端口**：测试网站（18931）与临时静态服务（18932）后台任务 TaskStop ×2（killed）；`adb reverse --remove tcp:18931`/`tcp:18932` 退出码 0，`reverse --list` 空（终复核再验仍空）；netstat 无 LISTENING 条目、curl 两端口均连接拒绝（000）→ **端口释放确证**（仅余 1 条本机探测 TIME_WAIT 瞬态，非服务占用，自动消失）。
- **设备文件**：/sdcard/ui.xml（本会话 dump 产物）rm 后终复核重启再生成、再 rm，复核不存在；/sdcard 今日日期 PNG 扫描为零（截图均 exec-out 直存宿主机）；旧批次遗留文件未触碰（先例口径：只清本会话产物）。
- **误建检查**：应用 HOME 无 stray legado.db；app_flutter/ 完好（legado.db 360,448B + shm + wal=0 checkpoint 正常）。
- **终复核重启冒烟**：force-stop → monkey → 新 pid 5496 → 8s 后书架空态 dump（「书架还空着」+ 底部导航完整 + QA 残留节点 0，设备侧 grep 与宿主机解析双重复核）→ `crash_log.txt` 不存在 → **重启后 DB 全表普查（35 表）非零仅 caches=1（threadCount）与 highlight_tag_rules=1（既有行），其余 33 表全 0**。
- 全程约束遵守：未清除应用数据、未卸载应用、未修改应用源码与测试网站既有文件；临时书源 JSON 在仓库之外（宿主机临时目录，不入 git）。

## 七、结论汇总

| 项 | 内容 | 结论 |
|---|---|---|
| 一 | 构建与安装（debug 含 `adbfd0532c`，Rust 不重编，安装时间确认新包） | **PASS** |
| 二 | 测试网站 + 11 书源导入启用 | **PASS** |
| A1 | 书架长按在架书 → 详情页正常（无「书籍不存在」、不自动返回） | **PASS** |
| A2 | 搜索结果打开未在架书 → 详情页兜底渲染正常 | **PASS** |
| B | 幽灵态（DB 已删而书架仍列着）点击 → 「书籍不存在」提示 + 自动返回 + 书架消失 + 无崩溃 | **PASS** |
| C | 发现页批量加书架 → 返回书架立即显示（上次 D-5 未验证项） | **PASS** |
| 清理 | 删书/删源/残留精确删除/端口释放/终复核重启冒烟 + DB 普查 | **完成，复核通过** |

- **FAIL 项：无。未验证项：无**——上次主体验收的 D-5（发现页批量加架后书架刷新，537919af37①）与 D-4/修复⑤未直接触发说明，本次均实机验证通过。
- `adbfd0532c` 三段语义覆盖：getBook 有记录正常渲染（A1）；书架未列此书保持兜底渲染不提示不返回（A2）；getBook 空 + 书架仍列着 → refresh() 复核 → 已无此书才判「书籍不存在」提示返回、书架同步消失（B 实证）。「刷新后仍列着 → 兜底渲染」分支未单独构造（需书架内存态与 DB 竞态恰好在 refresh 后仍列着，实机不可稳定构造），由代码只读核查确认该分支逻辑存在（§四），如实说明。
- 观察项/事故登记汇总（均无数据副作用、均非缺陷判定项）：① 书架普通点按进阅读器、长按进详情页（交互语义，D-8 一致）；② 首次 DELETE 引号嵌套失败纠正后成功（零副作用）；③ 书源列表滚动致一次行菜单误点（Back 关闭，零副作用）；④ C 项 exploreUrl 首版裸 URL 不可点击（QA 侧构造格式问题，改「标题::URL」标准格式后通过）；⑤ C 项两次坐标误用（切换为紧凑/展开搜索，按 dump bounds 纠正）与一次导航链路断裂重做（核心判定断裂前已达成）；⑥ 应用重启 2 次均为 QA 主动操作（清分类缓存、终复核），非崩溃；⑦ 从未读书详情「在读 · 第1章」内存态显示（D-10 一致）；⑧ importBooks 判重计数含已在架书仍报 2 本（登记）。
- 证据目录：`docs/evidence/batch_2.0.524_acceptance_supplement/`（00-21 号，含 21b/21c 日志存档）。