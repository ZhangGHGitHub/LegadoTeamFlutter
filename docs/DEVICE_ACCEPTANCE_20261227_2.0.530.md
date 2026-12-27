# 2.0.530+531 设备验证报告 —— 搜索封面动画标签冲突修复、分组管理页新建按钮位置、筛选删除选中集修正

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.530**（versionCode **531**），**debug 变体**
- 被测提交：仓库最新 `865082a709`（版本递增提交；代码改动在 `5aa082b134`「fix(ui): 搜索结果的封面动画标签重复、分组管理页新建按钮位置与删除后的选中项」）
- 改动依据：`CHANGELOG.md` [2.0.530] 一节实读——Fixed 三项：① 搜索结果里同一本书多条结果时切换页面触发封面过渡动画错误（多书源返回同一本书→地址相同的卡片带相同动画标签→每次切换页面记录一次「同一页面中存在重复的封面动画标签」错误、下次启动提示「上次运行发生崩溃」；现在地址相同的书只有第一条参与封面过渡动画；发现页书籍卡片使用单独动画标签；宽屏模式右侧详情面板封面不参与过渡）；② 分组管理页「新建分组」按钮从右下角移到右上角，不再遮挡底部导航栏（此前点底部「我的」实际打开「新建分组」对话框）；③ 筛选状态下删除所选的书之后，选中集合里不再保留用户看不见的书。
- 上一轮关联：529 批报告七-1 登记的缺陷线索（Hero 标签冲突 10:56:28，`book-cover:http://127.0.0.1:18931/book/1.html`）即本项 ① 的实机发现；七-2 观察（新建分组按钮遮挡「我的」tab）即本项 ②。
- 证据目录：`docs/evidence/batch_2.0.530_acceptance/`（20 件）
- 状态：**终稿**

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust 无改动不重编，.so 与 529 相同），确认设备版本 2.0.530/531 |
| A | A1 前置检查 crash_log.txt 与遗留记录处理；A2 多源搜索同地址多条结果→详情页/搜索页/书架/阅读器逐级切换复现序列；A3 crash_log.txt 无新增、mtime 不变；A4 强停重启无「上次运行发生崩溃」提示 |
| B | B1 分组管理页「新建分组」在右上角、右下角无悬浮按钮、底部无遮挡；B2 原误触位置点「我的」正常打开我的页；B3 右上角新建对话框正常、空列表提示文案 |
| C | 筛选状态部分显示→多选全选→删除→仍多选、已选 0、无不可见书残留选中集 |
| D | 标签分组规则：新建规则（匹配 QA→QA规则组）；标签命中规则的书保存书籍信息→自动入组、分组自动创建 |
| E | 回归：基本书源搜索/详情/正文；书架多选移入分组；结束后 crash_log.txt 无新增 |
| 清理 | 删除导入书源、书籍、分组、规则、推送文件、端口转发；**不清除应用数据、不卸载应用**；本批**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- 构建协议按内存协议执行：关 MuMu 实例（tasklist 确认无进程）→ `flutter build apk --debug`（本批唯一一次 flutter build，EXIT=0，Gradle assembleDebug 26.5s）→ `gradlew --stop`（1 Daemon stopped）→ 重启实例（boot_completed=1）。
- **零 cargo/rustc 验证**：构建日志 grep `cargo|rustc` 命中 **0** 次——Rust 未重编，.so 沿用 529 产物（任务书声明指纹相同）。
- 安装：`adb install -r` Success（streamed 335,569,608 bytes）。
- 版本确认：`dumpsys package` → **versionCode=531 / versionName=2.0.530**（minSdk 24 / targetSdk 36）。
- 启动冒烟：进程存活（pidof 2226）、前台 `io.legado.flutter.MainActivity`、无崩溃弹窗。
- 证据：`02_build_log_530.txt`（构建日志全文）、`03_install_verify.txt`。

## 二、A 组 · 封面过渡动画标签冲突（本版重点）

### A1 前置检查与遗留记录处理 —— **完成**

- `app_flutter/crash_log.txt`：**文件不存在**（`head`/`ls` 实测 No such file or directory）。原因代码实读：崩溃对话框确认处理调用 `clearCrashLog()`（`widgets/crash_log_dialog.dart:181`）——上一轮点「确定」关闭弹窗时应用已删除该文件。弹窗数据源为文件驱动（`main.dart:46` `getLastCrashLog()` → `app.dart:267` 非空才弹）。上一轮该次崩溃完整记录已归档于 529 批证据 `30_crash_log_hero_1056.txt`。
- prefs `flutter.crash_last_crash` 残留 = **true**（惰性标记：`checkAndResetCrashFlag` 在 lib/ 内无调用方，grep 仅命中定义 `crash_log_service.dart:128`；弹窗不由该标记驱动）。**处理**：force-stop 后 sed 翻转为 false，复查 `value="false"` ✓。
- `backup/` 目录仅含 12-26 旧备份 json，无今日崩溃副本；`app_flutter/` 清单如实登记。
- 证据：`01_A1_crash_state_check.txt`。**A3 基线：crash_log.txt 不存在。**

### A2 复现 529 操作序列（多源搜索同地址多条结果） —— **PASS**

- 场景前置成立（无需造数据）：关键词 QA、全部 13 源搜索得 9 条结果，列表内同时存在
  「QA测试书一」「QA-BODYJS-OK测试书一」「keep-alive: 300」——多个源（基本UTF8/GBK×2/
  ajaxTestAll/脚本请求一致性/慢响应/bodyJs/请求头回显）的搜索页都返回 href=/book/1.html
  且基地址均为 127.0.0.1:18931 → resolve_url 解析为**同一绝对地址**
  http://127.0.0.1:18931/book/1.html（/book/2.html 同理）；去重键为「书名|作者|书源」
  三段不含 bookUrl、桶内聚合键为「书名+作者」不含 origin——不同名条目互不聚合、
  同址条目并存。设备端佐证：searchBooks 缓存行「QA测试书一|http://127.0.0.1:18931/
  book/1.html|QA网络-慢响应」。与 529 崩溃标签 `book-cover:http://127.0.0.1:18931/
  book/1.html` 完全同型。证据：`04_A2_scenario_evidence.txt`。
- 序列执行（每步停留 3-10 秒待动画完成）：
  1. 点「QA测试书一」→ 详情页 ✓；2. 返回搜索页 ✓；3. 返回书架 ✓；
  4. 重新进入搜索（历史项 QA，网站日志证 13 源全部再次请求）；
  5. 点上滑后的「QA-BODYJS-OK测试书一」（同址重复条目）→ 详情页 ✓；
  6. 点「阅读」→ 阅读器 ✓（网站日志实证：/book/1.html、/toc/1.html、
     /chapter/1.html、/chapter/2.html 均 200，正文已加载）；
  7. 逐级返回至书架 ✓。
- 全程无「上次运行发生崩溃」弹窗；进程 pid 2226 全程未变（无崩溃重启）。

### A3 crash_log.txt 检查 —— **PASS**

- 序列执行后：`app_flutter/` 内无任何崩溃相关文件；crash_log.txt 仍**不存在**
  （与 A1 基线一致，无新增记录）；prefs `flutter.crash_last_crash` 保持 **false**
  （若序列中触发 logError 会被写回 true——未发生）。
- 对照：529 同型序列下每次切页记录一次 Hero 断言错误并生成 crash_log.txt。

### A4 强停重启 —— **PASS**

- force-stop → 重开：新进程 **4031**（确系重新启动），直达书架页，全节点文本扫描
  「崩溃」字样 → **无**「上次运行发生崩溃」提示。截图：`05_A4_clean_restart.png`。

**A 组结论：A1-A4 全部 PASS。529 七-1 缺陷线索在 531 上不复现。**
证据：`06_A2_sequence_A3_A4.txt`。

## 三、B 组 · 分组管理页「新建分组」按钮位置

### B1 按钮位置 —— **PASS**

- 分组管理页（531）dump：顶栏自左向右 Back / 标题「分组管理」/ 标签分组规则 [696,102][804,210] / 排序方式 [828,102][936,210] / **「新建分组」[960,102][1068,210] —— 右上角顶栏内**（529 为右下角悬浮按钮）。
- 底部区域（y>240 除空态文本外）**无任何节点**：无悬浮按钮、无底部导航栏、右下角为空背景 → 页面底部不再有被按钮遮挡的区域。
- 附加直接验证：在分组管理页点 529 误触坐标 (972,1800) → 节点数不变（16）、无「新建分组/分组名」字样 → **DIALOG_PRESENT=False**，原误触位置已无任何控件。
- 证据：`07_B1_group_screen_531.png`、`09_B_group_results.txt`。

### B2 原误触位置点「我的」 —— **PASS**（按任务书说明实际情况）

- 实际情况：531 分组管理页为**整页覆盖、看不到底部导航栏**（dump 无 y1680-1920 区域节点）。按任务书指示：返回书架 → 点底部「我的」位置 (972,1800) → 打开的是**「我的」页面**（帮助/我的标题/Web 服务/规则/书源管理/替换净化/TXT 目录规则/字典规则 + 底部 5 tab），**不是**「新建分组」对话框。
- 结合 B1 附加验证：529 误触链路（右下角按钮与「我的」tab 重叠）在 531 已不存在。

### B3 新建对话框与空列表提示 —— **PASS**

- 点右上角「新建分组」→ 对话框正常打开：标题 [192,472][888,556]、输入框 ×2、开关「设为隐私分组（请先在隐私设置中设置密码）」、取消 [443,1376][635,1520] / 保存 [659,1376][888,1520]。截图：`08_B3_new_group_dialog.png`。
- 点「取消」→ 对话框关闭（节点数回到 16），未创建分组（book_groups 基线 0 保持，清理阶段复核）。
- 分组列表为空时页面提示「**点击右上角按钮创建第一个分组**」✓（另有「还没有分组」空态）。

**B 组结论：B1/B2/B3 全部 PASS。529 七-2 观察项在 531 已修复。**

## 四、C 组 · 筛选状态下删除所选的书

### C1 筛选态删除所选 —— **PASS**

- 备书：搜索 QA → 详情「加书架」加入 QA测试书一（/book/1.html）、QA测试书二（/book/2.html），书架两本可见。
- 长按搜索钮进入书架内过滤（directToSearch 开启时长按=过滤，代码实读 bookshelf_screen.dart:1108-1128）→ 输入「书一」→ 只显示书一（书二隐藏）✓。
- 「更多」→「选择模式」→ 多选顶栏动作集出现，摘要卡「已选0本 · 共1本」。
- 点「全选」→ 点「删除选中」→ 确认框正文「**已选1本**」——过滤态全选只选可见书（selectAll=visibleGroupBooks，notifier:392-396 实读），不可见书二未纳入。截图 `10_C1_filter_delete_dialog.png`。
- 执行删除后逐项核对：
  - **仍处多选状态** ✓（顶栏 取消选择/搜索/全选/反选/下载/移入分组/删除选中 完整）；
  - **已选数量 0** ✓（摘要卡「**已选0本 · 共0本**」）；
  - **无不可见书残留选中集** ✓（已选 0 = 选中集为空；DB 复核 books 仅剩书二——未被误删、未被选中）。
- 收尾：取消选择 → 清除关键词（书二正常显示、无勾选）→ 退出过滤。截图 `11_C1_after_delete.png`。
- 修复语义对照（5aa082b134 diff）：deleteSelectedBooks 重拉后选中集收敛为「可见 ∩ 已选」，移出已删除与当前不可见的已选书。
- 证据：`12_C_group_results.txt`。

## 五、D 组 · 标签分组规则（529 批未验证项补验）

### D1 规则创建 + 保存书籍信息自动入组 —— **PASS**

- 机制实读：保存规则与全书架归组同事务（tag_rule_api.rs:72，契约 §2.58）；compile_rules 对每条有效规则按需建组（resolve_group_id）；匹配 = 显示标签（customTag+kind）任一命中 pattern 正则 → group_id OR 入掩码（只加不摘）；书籍保存路径（update_book）写入前 compute_book_group_mask 计算分组并入（契约 §2.2）。
- 执行：分组管理页 → 标签分组规则面板（空态「暂无分组规则」）→ 添加分组规则 → 分组名「QA规则组」+ 匹配模式「QA」→ 保存。
- 结果核对：
  - 规则落库：tag_group_rules **id=6 | pattern=QA | groupName=QA规则组** ✓
  - 分组自动创建：book_groups **groupId=1 | QA规则组**（规则保存事务内建组）✓
  - 书二详情页 → 编辑书籍信息 → 我的标签「添加」→ 输入「QA」→ 保存（触发单书归组）。
  - DB：books → **QA测试书二 | customTag=QA | group=1**（入 QA规则组）✓
  - UI 书架：分组标签出现「全部 Tab 1 of 2」+「**QA规则组 Tab 2 of 2**」，书卡显示「QA」标签 chip（截图 `13_D1_shelf_group_tab.png`）。
  - UI 分组管理页：「**QA规则组 · 1 本书**」行（截图 `14_D1_group_management.png`）。
- 附带观察（登记备查，非缺陷判定）：书二未开阅读器时详情页曾显示「在读 · 第1章」（与「未读」并存），且 11:42 前后某次触摸序列意外进入阅读器产生真实进度（网站日志 /chapter/3.html 200、readRecord/readRecordDaily 各 1 行、durChapterTime≈11:43）——「在读」显示先于章节抓取出现，来源待查；非 530 改动面，清理阶段移除全部进度残留。
- 证据：`15_D_group_results.txt`。

## 六、E 组 · 回归

### E1 基本书源的搜索 / 详情 / 正文 —— **PASS**

- 搜索范围限定单源「QA网络-基本UTF8」：UI「结果 2 · 进度 1/1」+「**1 书源**」徽标；网站日志仅 **/search/utf8?q=QA** 一条请求（11:45:07），其余 12 源零请求——范围限定生效，基本源搜索正常。
- 详情：QA测试书二详情页「**来源：QA网络-基本UTF8**」标注正确，宫格/简介/阅读钮齐全。
- 正文：点「阅读」→ 阅读器顶栏「第1章 QA正文标记三 / 1/1 100.0%」（书二有 A2 期进度，按最后位置打开），正文段落节点已渲染；网站日志 /book/2.html 200，章节命中本地缓存（11:42 已抓取）——正文加载链路正常。
- 逐级返回书架 ✓。

### E2 书架多选状态的移入分组 —— **PASS**

- 备组：分组管理 → 新建分组 → 「QA临时组」保存（**兼复验 B3 保存路径**）→ DB `groupId=2 | QA临时组 | order=1`。对话框两输入框语义实读（group_edit_dialog.dart:53-62）：分组名 + 封面 URL（可空）。
- 序列：更多 → 选择模式 → 点书二卡（摘要卡「已选1本 · 共1本」）→ 移入分组 → 「分组选择」面板点 QA临时组行（行内 CheckBox checked=true，QA规则组保持 false）→ 确认。
- 核对：DB **books.group 1→2**（替换语义：moveSelectedToGroup 逐本 setBookGroup 直写传入值，notifier:523-530 实读；面板多选按组 ID 位掩码叠加）；UI 分组 tab「全部 + QA规则组」→「全部 + **QA临时组**」，点组 tab 书二在组内（截图 `16_E2_move_to_group_tab.png`）；确认后「已选0本 · 共1本」仍处多选态——与代码注释「清空选中但保持选择模式（对齐参考版）」一致。
- 过程记录（QA 工具侧，非应用缺陷）：首次用 %XX 编码输组名被字面存入（`adb input text` 不解码），随即经 UI 删除该组——顺带实证分组删除路径与确认文案（「分组内的书籍不会被删除」）正常；改 UTF-8 直输重建成功。

### E3 全程结束后 crash_log 终查 —— **PASS**

- pidof = **4031**（与 A4 重启后一致，E1/E2 全程无崩溃重启）；crash_log.txt 仍不存在；prefs `crash_last_crash=false`。
- `logcat --pid=4031` 全量 692 行仅启动期模拟器噪声（Zygote/libnb/TTS/gralloc 等），无 Flutter 错误、无 Hero/重复动画标签断言；关键词扫描（hero|duplicate|动画标签|assert）全 buffer 零命中。
- logcat 中多次「Fatal signal 11 (SIGSEGV) … Shutdown thread」经 crash buffer 溯源为 **uiautomator 工具进程**（Cmdline: uiautomator, uid 2000 shell，__cxa_finalize/exit 退出阶段已知无害崩溃）——QA 自身 dump 工具的环境噪声，与被测应用无关，登记备查。

**E 组结论：E1/E2/E3 全部 PASS。**
证据：`17_E_group_results.txt`。

## 七、缺陷与观察登记

### 缺陷 —— **0 项**

本版三个修复点（① 搜索封面动画标签冲突、② 分组管理页新建按钮位置、③ 筛选删除后选中集）实机验证全部通过，未发现新缺陷；529 批七-1 缺陷线索（Hero 标签冲突）与七-2 观察（新建按钮遮挡「我的」tab）在 531 上均不复现/已修复。

### 观察项（登记备查，非缺陷判定）

1. **「在读」显示先于章节抓取出现**（D 组附带）：书二在从未打开阅读器的情况下，详情页曾显示「在读 · 第1章 QA正文标记三」（与「未读」并存）；11:42 前后某次触摸序列（C1 收尾窗口）意外进入阅读器产生真实进度（网站日志 /chapter/3.html 200、readRecord/readRecordDaily 各 1 行）。「在读」先于抓取出现的来源待查——非 530 改动面，证据见 `15_D_group_results.txt` 附带观察节。
2. **有进度书卡点击直入阅读器**：书架点书二卡直接进入阅读器（按最后位置 1/1 100%）而非详情页——与参考版语义一致（进详情另有入口），非缺陷。
3. **空分组不再出现在书架分组 tab**：书二移出 QA规则组后，该组（0 本书）tab 自动消失，仅显示有成员的组——行为合理，登记备查。
4. **uiautomator 工具退出期 SIGSEGV**（环境噪声）：logcat 中多次「Fatal signal 11 (SIGSEGV) … Shutdown thread」经 crash buffer 溯源为 QA 自身 dump 工具进程（Cmdline: uiautomator, uid 2000 shell，__cxa_finalize/exit），与被测应用（pid 全程 4031 无重启）无关。
5. **QA 工具侧误操作记录**（非应用缺陷）：E2 备组时首次用 %XX 编码输入组名，`adb shell input text` 不解码百分号编码 → 建出字面名「QA%E4%B8%B4…」的组；随即经 UI 删除（顺带实证分组删除路径与确认文案正常），改 UTF-8 直输重建成功。教训：中文/特殊字符须明文直输，不可用 URL 编码。

## 八、清理与基线复原

按任务书硬性要求执行，**未清除应用数据、未卸载应用**；全程细节见证据 `20_cleanup_record.txt`。

- **UI 清理**：书二（多选删除，DB 级联 books/chapters→0）→ 标签分组规则 id=6（确认文案「已创建的分组与书籍归属将保留」与代码语义一致）→ QA规则组/QA临时组（Show menu→删除）→ 13 书源（书源管理批量全选→删除，book_source_check_states 级联→0）。
- **DB 清理**（force-stop 后防回写）：readRecord/readRecordDaily（书二进度）、cached_chapters（3 行）、caches 中 config:searchGroup/config:searchScope（E1 范围限定写入）、searchBooks（7 行）、search_keywords（QA 历史）→ 全部归零；prefs 无范围相关残留键。
- **设备与宿主**：`adb reverse --remove tcp:18931`（list 空）；/sdcard/ui.xml 删除；本批书源为 URL 导入、**无推送文件**；网站日志归档 `18_site_530.log`（111 行）后停后台任务，宿主 :18931 无监听。
- **基线复核**（终查全表）：books=0、book_sources=0、book_groups=0、tag_group_rules=0、chapters=0、cached_chapters=0、readRecord=0、readRecordDaily=0、searchBooks=0、search_keywords=0、caches=1（仅 config:threadCount）、highlight_tag_rules=1（**id=2 验收高亮组基线保留**）——与验证起点完全一致。
- **终态冒烟**：冷启动新进程 7835，无崩溃弹窗、crash_log.txt 不存在、prefs crash_last_crash=false、书架空态（「书架还空着…」）、分组 tab 回「全部 Tab 1 of 1」、无 QA 残留。截图 `19_final_smoke_empty_shelf.png`。

## 九、结论汇总

| 项 | 内容 | 结论 | 证据 |
|---|---|---|---|
| 一 | 构建与安装（debug 531/2.0.530，零 cargo 重编） | **PASS** | 02、03 |
| A1 | 前置检查 crash_log 与遗留记录处理 | **完成** | 01 |
| A2 | 529 复现序列（同址多结果全路由切换） | **PASS** | 04、06 |
| A3 | crash_log.txt 无新增、mtime 不变 | **PASS** | 06 |
| A4 | 强停重启无「上次运行发生崩溃」 | **PASS** | 05、06 |
| B1 | 新建分组右上角、无 FAB、底部无遮挡 | **PASS** | 07、09 |
| B2 | 原误触位置点「我的」正常（分组管理页整页覆盖已说明） | **PASS** | 09 |
| B3 | 新建对话框正常 + 空列表提示文案 | **PASS** | 08、09 |
| C1 | 筛选删除所选：仍多选、已选 0、无隐藏残留 | **PASS** | 10、11、12 |
| D1 | 标签分组规则创建 + 保存书籍信息自动入组/建组 | **PASS** | 13、14、15 |
| E1 | 基本书源搜索/详情/正文回归 | **PASS** | 17 |
| E2 | 书架多选移入分组回归 | **PASS** | 16、17 |
| E3 | 全程结束后 crash_log 终查 | **PASS** | 17 |
| 清理 | 源/书/组/规则/缓存/进度/转发/网站任务，DB 回基线，终态冒烟 | **完成** | 18、19、20 |

**总计：13 项验证项全部 PASS（另有 A1 前置检查完成），0 FAIL，0 未验证，0 新缺陷，5 项观察登记。2.0.530（531）三项修复实机验收通过。**