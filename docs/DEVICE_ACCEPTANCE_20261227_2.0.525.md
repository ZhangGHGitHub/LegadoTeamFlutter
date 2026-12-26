# 2.0.525+526 设备验证报告 —— 手动修改的书名/作者不再被后台刷新覆盖（`ad9e0ba758`）

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.525**（versionCode **526**），**debug 变体**
- 被测提交：仓库最新 `623c17d81d`（= 修复 `ad9e0ba758`「刷新书籍信息时不再覆盖手动修改的书名和作者」+ 版本递增 `c37a048da8` + 文档更正 `623c17d81d`；Rust 无改动）
- 修复依据：`CHANGELOG.md` 2.0.525 一节；调研文档 `docs/RESEARCH_BOOK_NAME_OVERWRITE_20261227.md`；修复 diff 实读（`BookOpenUtils.mergeWebInfo` refresh=true 分支对 name/author 增加 `ruleBookInfo.canReName` 门控——规则已配置（非空白，不求值）或本地值为空才用书源解析值覆盖，否则保留本地值；`source` 为 null 按未配置保守处理；其余字段维持「非空即覆盖」；详情刷新回写 DB 后新增 `_notifyBookshelfAfterUpdate()` 刷新书架通知器）
- 证据目录：`docs/evidence/batch_2.0.525_acceptance/`
- 状态：**终稿**（全部项完成，清理复核通过）

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust 不重编），确认设备版本 2.0.525/526 |
| 二 | 测试网站启动（端口 18931，adb reverse）+ 仅导入「基本UTF8」一个书源 |
| A | 手动修改的书名和作者能够保留（本次修复主体）：改名保存 → 详情停留 ≥10s → 各处显示修改后内容 → **强制停止重启后仍保留（关键）** |
| B | 书源配置 `canReName` 时刷新用书源内容（反向确认）：仓库外临时书源（复制基本UTF8 + ruleBookInfo.canReName）→ 改名保存 → 停留 ≥10s → 书名被改回书源返回的原名 |
| C | 回归检查：详情页正常无「书籍不存在」；修改简介保存停留 10s 后为修改后内容；封面方便则验 |
| 清理 | 删除书源（含临时源）与书籍；移除端口转发；关闭测试网站并确认端口释放 |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

---

## 一、构建与安装 —— **PASS**

### 1.1 构建（debug 变体，含 `ad9e0ba758`）

- 顺序按防内存协议：实例先关（`MuMuManager.exe info -v 1` 实测 `is_process_started=true` → `control -v 1 shutdown` errcode 0 → 2 次轮询至 `is_process_started=false`）→ `CARGO_BUILD_JOBS=4` 前台单条 `flutter build apk --debug`（flutter_legado/ 内，超时上限 600s）→ GradleDaemon 清理 → 再启动模拟器。构建期间未做其他事情。
- Gradle `assembleDebug` **32.1s**，`BUILD_EXIT=0`，**一次成功无超时重跑**。
- **Rust 未重编**：构建日志 cargo/rustc 匹配 **0** 次（grep 实测；任务说明 Rust 无改动，与日志一致）。
- 产物 `flutter_legado/build/app/outputs/flutter-apk/app-debug.apk`：335,709,700 字节，mtime 2026-12-27 05:05:27（宿主机钟）。
- aapt badging（build-tools/36.1.0）：`versionCode='526' versionName='2.0.525'`，minSdk 24 / targetSdk 36 / compileSdk 36。
- GradleDaemon 清理：检出命令行含 `GradleDaemon` 的 java 进程 1 个（PID 92644）→ 结束 → 计数 **0** → `control -v 1 launch`（errcode 0，4 次轮询至 `is_android_started=true`、`start_finished`）。
- 连接：`ip addr show` → wlan0 = **192.168.100.62/24**；`adb connect` → 已连接；`sys.boot_completed=1`；`id` → uid=2000(shell) 非 root。
- 证据：`01_flutter_build.log`、`02_build_apk_facts.txt`。

### 1.2 安装与冒烟（版本确认）

- `scripts/emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`：**7/7 PASS，退出码 0**（在线 / 复用 APK / 安装成功 / 已装版本与 pubspec 一致 2.0.525 / 进程存活 / 无崩溃日志 / 无历史崩溃弹窗 / UI 主界面正常）。证据 `00_smoke_build_install.log`。
- 版本与安装时间双重确认：安装前 `versionCode=525 / 2.0.524、lastUpdateTime=04:42:27` → 安装后 **`versionCode=526 / 2.0.525`、`lastUpdateTime=2026-12-27 05:06:35`**（已更新）；`firstInstallTime=2026-11-19 08:20:16` 未变（覆盖安装、数据保留、未卸载）。
- 注：设备钟与宿主机钟偏差约 15s（设备 05:06:35 时宿主机 05:06:20），本报告时间线各按来源标注。
- 安装后未再运行任何构建命令。证据：`03_installed_version.txt`。

## 二、测试网站与书源导入（仅「基本UTF8」一个） —— **PASS**

### 2.1 连接方式（与既往相同：adb reverse 端口转发）

- 测试网站（宿主机后台任务）：`python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931`，日志 `C:\Users\admin\AppData\Local\Temp\qa_helper\site_525.log`；启动输出正常；宿主机自测 `curl http://127.0.0.1:18931/` → **200**。
- `adb -s 192.168.100.62:5555 reverse tcp:18931 tcp:18931` → 注册成功（`reverse --list` → `host-12 tcp:18931 tcp:18931`）。
- guest 隧道核验：guest 侧 `toybox nc 127.0.0.1 18931` 发送探测请求 → 站点日志 `[05:06:37] GET / HTTP/1.1 200`（隧道连通确证）。
- 导入前 DB 基线只读核验（与上次补验清理终态一致）：book_sources=0、books=0、book_groups=0、chapters=0、readRecord=0、search_keywords=0、cached_chapters=0、readRecordDaily=0；caches 仅 config:threadCount；highlight_tag_rules=1（既有行）。干净起点。

### 2.2 书源导入（确认页取消勾选，仅保留基本UTF8）

- 路径：书架（空态）→ 我的 (972,1800) → 书源管理 (540,1026)（导入前确认「暂无书源」0/0）→ 右上角「更多选项」(1014,156) → **网络导入** (720,714) → 「从 URL 导入书源」对话框点输入框 (540,957) 输入 `http://127.0.0.1:18931/sources.json` → 「导入」(773,1173)。
- 确认页「导入书源」默认 **全选（11/11）**（证据 `04_import_confirm_page.png`；站点日志 `[QA-SITE 05:07:27] SERVE /sources.json sources=11` + `GET /sources.json 200`——应用经隧道实际拉取）。
- **仅保留基本UTF8**：点「取消全选（11/11）」(317,1824) → 「全选（0/11）」、确认按钮变灰（clickable=false）→ 点「QA网络-基本UTF8|新增」行左侧 (300,370)（避开「打开」按钮）→ 「**全选（1/11）**」→ 「确认」(917,1824)。
- 导入后：SnackBar「**导入完成**」；书源列表**仅 1 个**：「QA网络-基本UTF8|(QA网络测试)|开启」（编辑/更多菜单在列），底栏「全选（0/1）」（证据 `05_sources_list_after_import.png`）。
- DB 只读核验：`SELECT COUNT(*) FROM book_sources` → **1**；行 = `QA网络-基本UTF8 | http://127.0.0.1:18931/qa/basic-utf8`。

## 三、A 项：手动修改的书名和作者能够保留（本次修复主体） —— **PASS**

按任务五步执行，全部实测；关键第 5 步（重启后保留）连同「致障分支真实执行」证据一并达成。

### 3.1 步骤 1-2：搜索加架 → 记录原值 → 编辑改名保存

- 书架搜索 QA（基本UTF8 源）：「结果 2 · 进度 1/1」——QA测试书一/QA作者甲、QA测试书二/QA作者乙（站点日志 `05:08:29 GET /search/utf8?q=QA 200`）。证据 `06_a_search_results.png`（+ dump 存档 `06a`）。
- 打开 QA测试书一详情页：**原名 QA测试书一 / 原作者 QA作者甲**，来源：QA网络-基本UTF8，共 2 章，简介「这是一本用于网络功能验收的 UTF-8 测试书。」（证据 `07` 前态 dump）。点「加书架」→ 按钮变「**已在书架**」，顶栏出现「**编辑书籍信息**」图标（仅在架书显示，与调研一致）；DB `books` = QA测试书一|QA作者甲|/book/1.html。证据 `07_a_detail_on_shelf_original.png`。
- 点编辑图标 → 「书籍信息编辑」页（书名/作者/简介三字段 + 取消/保存）：书名清空后输入「**验收改名甲**」、作者清空后输入「**验收作者甲**」，简介不动（证据 `08_a_edit_page_filled.png`）。点「保存」。
  - 注：本设备 `adb shell input text` 实测支持中文注入（首次尝试因漏发删除键导致追加而非替换，纠正后字段精确为目价值；QA 侧操作事故，无应用副作用）。
- 保存后 DB 立即 = **验收改名甲|验收作者甲** ✓。

### 3.2 步骤 3-4：详情页停留 ≥10s → 各处显示修改后内容

- 保存返回详情页后**停留 13 秒**（≥10s 要求）：期间保存后 `_reload()` 真实执行（站点日志 `05:09:28 GET /book/1.html 200`——书源返回的原名仍是「QA测试书一」）；13s 后详情页仍显示 **验收改名甲 / 验收作者甲**（证据 `09_a_detail_renamed_after_stay.png` + dump）。
- 返回书架：书名显示「**验收改名甲**」（证据 `10_a_bookshelf_renamed.png` + dump）。
- 附带操作（为第 5 步准备）：普通点按封面进阅读器一次使 chapters 落库（**chapters=2**，U7 分支条件「章节已缓存」成立；副作用 readRecord=1 登记，清理阶段处理）。阅读器往返后 DB 仍 验收改名甲|验收作者甲。

### 3.3 步骤 5（关键）：强制停止重启后仍保留

- `am force-stop` → monkey 重启（新 pid **3373**）→ 书架**仍显示「验收改名甲」**（证据 `11_a_after_restart_bookshelf.png` + dump）——修复前此步会恢复旧书名（调研 §1.2/§1.4 实证过的现象）。
- 长按封面 800ms 进详情页，**停留 12 秒**：
  - logcat（设备钟）：`首屏就绪 40ms name=验收改名甲 chapters=2 tocLoading=false` → **`U7 后台 info 刷新 118ms`** → `全量完成 190ms`——**致障的 U7 分支真实执行**（证据 `12a_a_logcat_u7_after_restart.txt`）；
  - 该次 U7 刷新经网络拉取书源详情页（站点日志 `05:10:46 GET /book/1.html 200`，书源解析返回值 name=「QA测试书一」非空）——即「书源返回内容与本地值不同」的覆盖场景真实发生；
  - 12s 后详情页仍显示 **验收改名甲 / 验收作者甲**（证据 `12_a_detail_renamed_after_restart.png` + dump），「书籍不存在」0 次、未自动返回；
  - **U7 回写后 DB 复核：`books` 仍 = 验收改名甲|验收作者甲**——门控（基本UTF8 源 `ruleBookInfo` 未配置 canReName → 保留本地值）生效，覆盖未发生。

### 3.4 判定与对应关系

- **A：PASS**。五步全部达成：修改后详情页/书架/重启后各处均显示修改后内容；且致障分支（U7 refresh=true 合并）在重启后真实执行并拉到了与本地不同的书源值，仍未覆盖——与修复语义（`mergeWebInfo` 门控：规则未配置且本地非空 → 保留本地值）完全一致。
- 交互语义如实登记（非缺陷，D-8 一致）：书架普通点按封面进阅读器、长按进详情页。
- 时间注记：设备钟与宿主机钟偏差随运行漂移（约 +15s 至 +33s）；logcat 为设备钟、站点日志为宿主机钟，本报告各按来源标注。

## 四、B 项：书源配置 canReName 时刷新使用书源内容（反向确认） —— **PASS**

### 4.1 临时书源构造（仓库之外）与导入

- 文件：`C:\Users\admin\AppData\Local\Temp\qa_helper\qa_rename_serve\qa_rename_tmp.json`（JSON 数组 1 源）——复制「QA网络-基本UTF8」全部规则（searchUrl/ruleSearch/ruleToc/ruleContent/ruleBookInfo 四规则逐字段一致），**仅在 `ruleBookInfo` 增加 `"canReName": "允许"`**（任务口径：值任意不为空文字；门控只查非空白、不求值——修复提交 `ad9e0ba758` 与调研文档 §1.3 一致）。书源名「QA网络-临时允许改名源」、分组「QA临时测试」、bookSourceUrl `http://127.0.0.1:18931/qa/rename-tmp`（仅标识用）。**未修改 `scripts/booksource_test_site/` 任何文件**。
- 供给：宿主机临时静态服务 `python -m http.server 18932 --directory qa_rename_serve`（后台任务）+ `adb reverse tcp:18932`（`reverse --list` 双条在列）；宿主机自测 200。
- 导入：网络导入 URL `http://127.0.0.1:18932/qa_rename_tmp.json` → 确认页 1/1 默认全选 → 确认（证据 `13_b_sources_list_two.png`：书源列表 2 个）。临时服务日志 `[05:11:38]/[05:11:53] GET /qa_rename_tmp.json 200`（隧道拉取确证）。
- DB 只读核验：`book_sources=2`；临时源行 `ruleBookInfo` = `{"name":...,"author":...,"intro":...,"tocUrl":...,"canReName":"允许"}`（json 实读）。

### 4.2 搜索范围限定与书二加架

- 搜索页「搜索范围」选择器 → 「书源」页签 → 仅勾选「QA网络-临时允许改名源」（dump `checked="true"` 实证，基本UTF8 保持未勾选）→ 确定 → 搜索页显示「**1 书源**」芯片；搜索 QA →「结果 2 · 进度 1/1」（证据 `14_b_search_results_temp_source.png`）。
- 打开 QA测试书二详情页：**来源：QA网络-临时允许改名源**（归属实证，排除误开基本UTF8 同名书）；原名 **QA测试书二 / QA作者乙**，共 1 章。点「加书架」→ 已在书架。
- 为使 U7 分支条件成立（在架 + 章节已缓存 + 在线书），经详情页「阅读」FAB 打开阅读器一次使书二章节落库（chapters：书一 2 + 书二 1 = 3；副作用 readRecord 累计 2，清理阶段处理），返回详情页。

### 4.3 改名 → 保存 → 停留 ≥10s → 被改回（核心判定）

- 编辑页：书名清空输入「**验收改名乙**」（作者/简介不动，证据 `15_b_edit_page_filled.png`）→ 保存 → DB 立即 = 验收改名乙。
- 保存后 `_reload()`（logcat 设备钟，证据 `16a_b_logcat_u7_overwrite.txt`）：`首屏就绪 4ms name=验收改名乙 chapters=1` → **`U7 后台 info 刷新 59ms`** → `全量完成 71ms`。该次 U7 的书源即临时源——`ruleBookInfo.canReName="允许"` **已配置 → 门控放行**，用书源解析值覆盖；站点日志宿主机钟 `05:13:36 GET /book/2.html 200`（书源返回原名「QA测试书二」）。
- **停留 13 秒后：详情页书名显示「QA测试书二」——被改回书源返回的原名** ✓（证据 `16_b_detail_name_reverted.png` + dump）。
- DB 复核：书二行 `name=QA测试书二、author=QA作者乙`（覆盖结果已回写）；**书一行仍 `验收改名甲|验收作者甲`**（基本UTF8 源未配置 canReName → 门控保留——A/B 两方向在同一 DB 内交叉印证）。
- 返回书架（经一次应用恢复，见事故登记②）：书架显示「QA测试书二」与「验收改名甲」各归其位（证据 `17_b_bookshelf_after_revert.png` + dump）。
- 附带副作用登记（修复设计保留的别名登记逻辑，非缺陷）：SharedPreferences `privacy_record_aliases_v1` 本次新增 3 条——A 手动改名 1 条（QA测试书一→book1）、B 手动改名 1 条（QA测试书二→book2）、B 隐式 U7 改名 1 条（验收改名乙→book2）；A 项 U7 刷新因门控保留本地值（before==after）未登记别名，与「隐式改名仅在书源显式配置 canReName 时仍可能发生」的设计一致。清理阶段按既往先例不触碰 shared_prefs，仅如实登记。

### 4.4 判定与事故登记

- **B：PASS**——书源配置 canReName 时，手动改书名保存后被后台刷新改回书源返回的原名（与原版 BookInfo.kt 语义一致）；修复没有把另一方向弄错。
- 事故登记（均无数据副作用）：① 搜索范围选择器前两次点按无可见文字状态反馈，改经「书源」页签 + dump `checked` 属性实证勾选生效后才确定；② B 完成后连续 3 次 Back 因返回栈比预期浅而退出至模拟器桌面（应用未被停止），monkey 恢复（同 pid 3373，无任何数据影响）；③ 一次 DB 查询引号误用（`LIKE "%…%"` 被设备 shell 剥引号）报语法错误，改单引号字面量后复核成功。

## 五、C 项：回归检查 —— **PASS**（封面经本地选择路径验证；网络候选路径记未验证，见 5.3）

### 5.1 详情页正常显示

- 书架长按「验收改名甲」封面 800ms 进详情页：书名/作者/来源/换源/已在书架/查看目录/书源/阅读记录/「在读 · 第1章」「最新 · 第2章」/「共 2 章 | 未读」/简介/阅读 FAB **完整渲染**；全 dump「**书籍不存在**」出现次数 **0**、未自动返回。证据 `18_c_detail_normal.png` + dump。

### 5.2 简介修改保留（核心）

- 编辑页简介字段清空输入「**验收简介丙**」（书名/作者字段保持 验收改名甲/验收作者甲 不动）→ 保存 → DB 立即：`customIntro=验收简介丙`、基础 `intro` 不变（用户值按设计存 customIntro，对齐原版）。证据 `19_c_edit_intro_filled.png`。
- 保存触发 `_reload()` → **U7 真实执行**（logcat `05:15:43 U7 后台 info 刷新 55ms`，站点 `/book/1.html` 拉取）→ **停留 13 秒后详情页简介显示「验收简介丙」** ✓（customIntro 展示层优先，U7 对基础 intro 的「非空即覆盖」不影响用户值——与修复说明「简介/封面不受门控影响、custom 字段保护」一致）。证据 `20_c_detail_intro_kept.png` + DB 复核（customIntro 保持）。
- 附带：该轮 U7 中书名/作者仍保留（门控持续生效，交叉印证 A）。

### 5.3 封面检查（本地选择路径验证通过；网络候选路径记未验证）

- 入口核查（只读源码）：详情页封面卡点击 → 「更换封面」页（`change_cover_screen.dart`）只提供两条路径——「网络封面候选」（`ChangeCoverNotifier` 按书名经 Rust `BookApi.searchCover` 搜索**真实网络**）与右上角「本地」（系统文件选择器）。**测试网站不提供任何图片资源**（`test_site_server.py` 无图片路由），网络候选也不出自测试网站 → 该路径在「只使用测试网站和测试书源」约束下不可验证，**记未验证**（原因如实登记）。
- 本地路径实测（QA 夹具）：生成 74 字节最小合法 PNG 推入 `/sdcard/Download/qa_cover_525.png`（清理阶段删除）→ 「本地」→ 系统文件选择器（documentsui）导航 Download → 选中该文件 → 回「更换封面」页提示「**已选择新封面**」→ 「使用该封面」→ DB：`customCoverUrl=/data/user/0/io.legado.flutter_legado/files/custom_covers/cover_2ae29aa273bf172a.png`（应用将所选图复制入自有目录管理）。证据 `21_c_cover_set.png`。
- 抗刷新验证：换封面路径本身不触发 `_reload()`（只 updateBook + 书架通知器刷新），故再经「返回书架 → 长按重进详情页」触发**进入即 U7**（logcat `05:17:45 U7 后台 info 刷新 43ms`）→ 停留 12 秒后 DB 复核：`name=验收改名甲、author=验收作者甲、customIntro=验收简介丙、customCoverUrl=…cover_2ae29aa273bf172a.png` **全部保留** ✓；详情页正常（证据 `22_c_cover_after_stay.png`、`23_c_cover_name_after_reentry.png`）。书二行仍 `QA测试书二|QA作者乙`（B 项刷回态未受扰动）。
- 注：应用把所选本地图片复制到 `files/custom_covers/` 自有目录属应用自身行为；删书后该文件是否清理由清理阶段实测登记（先例：应用私有目录文件不主动触碰）。

### 5.4 判定

- **C：PASS**——详情页正常无「书籍不存在」；简介修改保存后为修改后内容（U7 执行下保留）；封面经本地选择路径设置并在 U7 执行下保留（网络候选路径因测试网站无图片资源记未验证）。

## 六、清理 —— **完成，复核通过**

完整记录见证据 `26_cleanup_verification_record.txt`（§1-§10 逐操作核验汇总），日志存档 `26b_site_log_full.txt`（站点 30 行正文终态）/ `26c_tmpserve_log.txt`（临时服务 2 行终态）。

- **删书（UI，2 本）**：书架管理逐本确认删除《验收改名甲》《QA测试书二》→ 管理页空态「书架为空 / 请先在书架添加书籍」→ 书架空态「书架还空着，先去搜索书籍或从发现里添加吧！」，无 QA 残留节点；DB `books=0`、`chapters=0`（UI 删书章节联动清理，与既往一致）。附带事故登记：删首本后次本行上移致一次坐标点按落空，重新 dump 定位后成功（零副作用）。
- **删源（UI，2 个）**：书源管理「全选（2/2）」→「确定要删除选中的 2 个书源吗？」→ 确认 →「暂无书源」+ SnackBar「已删除所选书源」+「全选（0/0）」；含仓库外临时 canReName 源。DB `book_sources=0`、`book_groups=0`（分组标签随源删除消失，与既往一致）。
- **残留表精确 DELETE（run-as sqlite3，只删本次验证自产数据）**：readRecord 2→0（两书阅读器会话记录，UI 删书不清理阅读记录，既往一致模式）、readRecordDaily 1→0、cached_chapters 3→0（/book/1.html 第1/2章 + /book/2.html 第1章）、search_keywords 1→0（QA）、caches 3→1（删 config:searchScope/config:searchGroup——B 项搜索范围选择残留，**保留 config:threadCount** 应用自管配置）；各 changes()（2/1/3/1/2）与普查值逐一对账一致。`highlight_tag_rules` 既有行保留未触碰（非本次产生，先例一致）。
- **改名别名副作用（本次新观察，应用自清）**：会话中登记的 3 条别名（SharedPreferences `flutter.privacy_record_aliases_v1`：A 手动 1 条、B 手动 1 条、B 隐式 U7 1 条）经 UI 删书被**应用自身**按 bookUrl 清理（`bookshelf_manage_notifier.dart:67-71` / `bookshelf_manage_screen.dart:632` → `removeByBookUrl` → 空表时 `prefs.remove`，`privacy_record_alias_store.dart:143-145`）；终态实拉 shared_prefs（9,355 字节、111 键）核验**键已不存在、0 条残留**。QA 未手工触碰 shared_prefs；行为符合「审查 P2-3」设计意图，登记为观察项（非缺陷）。
- **服务与端口**：测试网站（18931）与临时静态服务（18932）后台任务 TaskStop ×2（killed）；`adb reverse --remove tcp:18931`/`tcp:18932` 退出码 0，`reverse --list` 空；netstat 无 LISTENING（仅 1 条本机探测 TIME_WAIT 瞬态）、curl 两端口均 000（连接拒绝）→ **端口释放确证**。
- **QA 夹具与文件**：/sdcard/Download/qa_cover_525.png（封面夹具）已删；files/custom_covers/cover_2ae29aa273bf172a.png（C 项选图后应用复制产物，删书后成孤儿）run-as 删除、目录现为空；/sdcard/ui.xml（本会话 dump 产物）rm 后终复核再生成、再 rm，复核不存在；/sdcard 今日日期 PNG 扫描为零（截图均 exec-out 直存宿主机）；旧批次遗留文件未触碰（先例口径）。宿主机临时 JSON 在仓库之外（不入 git）。
- **误建检查**：应用 HOME 无 stray legado.db；app_flutter/ 完好（legado.db 360,448B + shm + wal=0 checkpoint 正常，mtime 设备钟 05:19 = 终复核重启 threadCount 自动同步写入）。
- **终复核重启冒烟**：force-stop → monkey → 新 pid **5598** → 书架空态 dump（「书架还空着」×1、QA 残留节点 0、底部导航完整）→ `crash_log.txt` 不存在 → **重启后 DB 全表普查（35 表）非零仅 caches=1（threadCount）与 highlight_tag_rules=1（既有行），其余 33 表全 0——与导入前干净基线（§2.1）完全一致**。
- 全程约束遵守：未清除应用数据、未卸载应用、未修改应用源码与测试网站既有文件；DB 操作均为只读普查或精确 DELETE，只删本次验证自产测试数据。

## 七、结论汇总

| 项 | 内容 | 结论 |
|---|---|---|
| 一 | 构建与安装（debug 含 `ad9e0ba758`，Rust 不重编，32.1s 一次成功；冒烟 7/7；版本 526/2.0.525 + 安装时间双重确认） | **PASS** |
| 二 | 测试网站（18931 + adb reverse）+ 确认页取消勾选仅导入「基本UTF8」1 源 | **PASS** |
| A | 手动修改的书名/作者保留：改名保存 → 停留 13s → 书架/详情显示修改后值 → **强制停止重启后（新进程）致障 U7 分支真实执行（logcat 118ms + 站点拉到与本地不同的书源值）且仍不覆盖，DB 复核保留** | **PASS** |
| B | 仓库外临时源配置 `ruleBookInfo.canReName="允许"` → 改名保存 → U7 刷回书源返回的原名「QA测试书二」（logcat 59ms + 站点 200），书一不受扰（同 DB 交叉印证） | **PASS** |
| C | 回归：详情页正常（「书籍不存在」0 次）；简介修改 U7 执行下保留；封面本地选择路径设置并在 U7 执行下保留（customCoverUrl 落库） | **PASS**（网络候选路径记未验证，见下） |
| 清理 | 删书/删源/残留精确删除/别名应用自清核验/端口释放/夹具清理/终复核重启冒烟 + DB 普查回到干净基线 | **完成，复核通过** |

- **FAIL 项：无。**
- **未验证项：1 项——封面「网络封面候选」路径**（报告 §5.3）。原因：测试网站不提供任何图片资源（`test_site_server.py` 无图片路由），且该路径的候选经 Rust `BookApi.searchCover` 按书名搜索**真实网络**，不出自测试网站——在「只使用测试网站和测试书源进行验证」约束下不可构造，如实记未验证。封面保护本身已经本地选择路径实证（U7 执行下 customCoverUrl 保留）。
- `ad9e0ba758` 修复语义覆盖：① 规则未配置 canReName + 本地值非空 → U7 刷新**不覆盖**书名/作者（A 项关键证据：重启后致障分支实执、书源返回不同值仍保留）；② 规则配置 canReName（任意非空文字）→ U7 刷新**用书源值覆盖**（B 项刷回原名）；③ 其余字段（简介/封面/分类/字数/最新章等）维持「非空即覆盖」且用户值经 customIntro/customCoverUrl 保护（C 项）；④ 详情刷新回写后书架通知器刷新（`_notifyBookshelfAfterUpdate`）——B 项刷回后书架立即显示原名、A 项重启后书架显示保留值，两处间接实证。
- 观察项/事故登记汇总（均无数据副作用、均非缺陷判定项）：① 书架普通点按进阅读器、长按进详情页（交互语义，D-8 一致）；② 中文注入首次因漏发删除键致追加而非替换，纠正后精确（QA 侧操作）；③ 搜索范围选择器无可见状态反馈，改经 dump `checked` 属性实证；④ B 完成后 3 次 Back 退出至模拟器桌面（应用未停止），monkey 恢复（同 pid 3373）；⑤ DB 查询一次双引号误用报语法错误，改单引号字面量后成功；⑥ 删书后管理页行移位致一次点按落空，重 dump 定位成功；⑦ 设备钟随运行漂移 +15s→+33s（时间线各按来源标注）；⑧ 改名别名 3 条经应用删书路径自清（§六，设计行为）；⑨ 阅读器往返产生 readRecord/cached_chapters 副作用（既往一致模式，清理阶段精确删除）。
- 证据目录：`docs/evidence/batch_2.0.525_acceptance/`（00-26 号，含 26b/26c 日志存档与 26 清理记录）。