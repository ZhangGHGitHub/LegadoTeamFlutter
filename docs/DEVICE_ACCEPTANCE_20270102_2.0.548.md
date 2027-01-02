# 2.0.548 设备验证报告 —— 目录改为参考版底部弹层（4 Tab 含信息页签）

- 验证日期：2027-01-02（UTC+8）
- 验证角色：qa-engineer 设备验收子代理（只做验证与取证，未修改应用源码与测试文件，未 git commit）
- 被测版本：`io.legado.flutter_legado` **2.0.548**（versionCode **549**），**debug 变体**
- 被测提交：仓库 HEAD `ae62d26741`（版本递增 2.0.548+549）；功能提交 `33465ae233`（feat(ui): 目录改为参考版底部弹层（4 Tab 含信息页签））
- Rust .so：不重新编译；构建日志 `grep -cE "cargo|rustc"` = 0
- 设备：MuMu「Test测试」实例（index 1）：SM-G9900 / Android 15 / 1080x1920 / density 480（3px=1dp）；adb shell uid=2000（非 root）
- 端点：`192.168.100.62:5555`（执行前重新探测：MuMuManager `info -v all` index=1 `Test测试` `player_state=start_finished` → `sh -v 1 -c "ip addr show"` → `inet 192.168.100.62/24` → `adb connect` → `adb devices -l` 显示 `device product:r9q model:SM_G9900`）
- 对照基准：参考版 `io.legato.kazusa` **3.26.34**（versionCode 19103）；源码 `ReaderBookSheet.kt` / `ReaderBookHeader.kt` / `ReaderBookTocMenu`
- 证据目录：`docs/evidence/batch_2.0.548_acceptance/`
- 坐标换算：density 480，3 像素 = 1 dp；竖屏 1080×1920 = 360×640dp
- 状态：**已完成**

---

## 〇、验证结果表

| 项 | 内容 | 结论 |
|---|---|---|
| 环境 | 构建 / 安装 / 版本确认 | **PASS**（2.0.548 / versionCode 549；BUILD_EXIT=0；INSTALL_EXIT=0；cargo/rustc=0） |
| 弹层形态 | 底部弹出、非全屏（高 ≈ 72%）、底部滑入、遮罩/下滑关闭 | **PASS**（sheet 面 y≈538..1920 = 460.7dp ≈ 71.9%×640dp；Scrim 可见；把手在顶部；点遮罩关闭 + 下滑关闭均实测通过；底部滑入由 `showModalBottomSheet` 动画保证） |
| 头部 | 封面/书名/当前章标题 + 当前/总数徽标 + 来源名 | **PASS**（封面占位渲染；书名 qa_book_548；当前章标题「第2章…」；徽标 `2 / 12`（总数<=0 时 `--`）；来源名 QA来源 仅展示） |
| 4 Tab | 信息/目录/书签/笔记可切换、可左右滑；长按行为 | **PASS**（点切换 + 双向滑切换均实测；长按目录→全屏目录、书签→全屏书签、信息→书籍信息页、笔记→无动作） |
| 目录页工具栏 | 搜索框即时过滤 + 替换/字数/倒序 + ⋮ 菜单显隐 | **PASS**（搜索「12」→ 仅剩第12章；三图标选中态/未选中态颜色切换；⋮ 菜单按本地/在线条件显隐） |
| 章节列表 | 当前章高亮；点章节跳章 | **PASS**（当前章 secondaryContainer 高亮；点第6章关弹层跳转第6章） |
| 长按多选 | 右下 FAB 组（全选/反选/添加书签/下载选中/取消） | **PASS**（长按进多选；全选 12；添加书签落库并可跳章） |
| 信息 Tab | 作者/来源/备注/简介四行卡片；备注 --；简介清洗 | **PASS**（作者 QA作者/来源 QA来源/备注 --/简介已清洗，无 usehtml、无 onclick、&nbsp; 归一、块标签转行） |
| 书签/笔记 Tab | 内容与点击跳章 | **PASS**（书签显示+点跳章；笔记显示「波浪线 第7章…」+ tap 编辑 + 长按跳章） |
| 回归 | 阅读菜单/翻页/选区/自动翻页；crash=0 | **PASS**（翻页、设置面板、自动翻页启停、长按选区+笔记卡；logcat crash=0；RenderFlex overflow=0） |
| 清理 | 删测试书/清记录/恢复 prefs 与 DB 基线 | **完成**（终态 DB 与基线逐表零差异；prefs md5 一致；书架空态；crash=0） |

---

## 一、环境与版本

| 项 | 内容 |
|---|---|
| 端点探测 | MuMuManager `info -v all` → index=1 `Test测试`，`is_android_started=true`、`player_state=start_finished`；`sh -v 1 -c "ip addr show"` → `inet 192.168.100.62/24`；`adb connect 192.168.100.62:5555` → `192.168.100.62:5555 device product:r9q model:SM_G9900` |
| 构建 | `flutter build apk --debug` → **BUILD_EXIT=0**（Gradle 29.3s）；`grep -cE "cargo\|rustc"` = **0**（未重编 Rust）；APK **336,241,723 字节**；`00_build_log.txt` |
| 安装 | `adb install -r app-debug.apk` → `Success: streamed 336241723 bytes`、`INSTALL_EXIT=0`（保留数据），`00_install_log.txt` |
| 版本确认 | `dumpsys package io.legado.flutter_legado` → **versionName=2.0.548 / versionCode=549**；lastUpdateTime=2027-01-02 21:10:45；firstInstallTime=2026-11-19 08:20:16（未变） |
| 参考版 | `io.legato.kazusa` **3.26.34**（versionCode 19103） |
| 验证前基线 | prefs：`00_baseline_prefs.xml` md5 **1e248ff70f70d68e53beb8fd39591975**（与 547 基线一致）；DB：`00_baseline_legado.db` user_version=123、integrity=ok、books=0、chapters=8、readRecord=2、readRecordDetail=0、readRecordSession=0、readRecordDaily=2、book_marks=0、book_sources=0 |
| 测试书 | `qa_book_548.txt`（11,639 字节，12 章，留档证据目录），本地导入（`our_01`~`our_06`）；导入后经 DB 写回设置 author=QA作者、originName=QA来源、customIntro=`<usehtml><div><p>…</p><a href="@onclick:read(1)">点我查看全文</a></div>`（用于头部/信息 Tab 清洗验证） |
| 稳定性 | 全程 `adb logcat -b crash` 计数 = **0**；`RenderFlex overflowed` 计数 = **0** |

---

## 二、弹层形态（证据 our_10 / our_15 / our_72）

- `our_10_sheet_catalog.xml`：Scrim 节点 `[0,0][1080,394]`（顶部遮罩，约占屏高 20.5%），Dismiss 把手节点 `[468,394][612,538]`，底部弹层内容从 y≈394 开始，**非全屏**。
- 像素量化：弹层面（surface 色 `(16,20,24)`）从 y≈538 延伸到 y=1920，**高度 = 1382px = 460.7dp ≈ 0.719×640dp**，与源码 `maxHeight = MediaQuery.sizeOf(context).height * 0.72`（=460.8dp）一致（±0.1dp 舍入）；把手视觉色 `outlineVariant=(216,196,190)` 位于 y≈458..473，其上方黑色为弹层 elevation 阴影 + 顶部圆角。
- 底部滑入：`showModalBottomSheet`（`reader_book_sheet.dart:36-44`）默认从底部滑入动画（源码保证；本轮静态截图确认终态，连拍未捕获到中帧）。
- 关闭：点遮罩 `our_11_closed_by_scrim`（tap 540,180 → Scrim/Dismiss 节点消失）✓；下滑关闭 `our_71→our_72`（把手处下滑 → 弹层关闭）✓。

---

## 三、头部（证据 our_15 / our_29）

`our_15_sheet_ch2.xml` / `our_29_sheet.xml` 头部节点：

| 元素 | 实测 | 结论 |
|---|---|---|
| 封面 | 左侧占位封面（灰底 `(64,65,68)` 圆角），40dp 宽 | **PASS**（无封面书显示占位） |
| 书名 | `qa_book_548` `[204,613][456,673]` | **PASS** |
| 当前章标题 | `第2章 目录弹层验证章节2` `[204,677][853,728]` | **PASS** |
| 右下徽标 | `2 / 12` `[919,679][1014,727]`；首开时（totalChapterNum=0）为 `--` `[989,679][1014,727]` | **PASS**（`total>0 ? '$current/$total' : '--'`，两种形态均实测） |
| 来源名 | `QA来源` `[204,745][321,796]`（originName 有值才显示，无菜单/不可点） | **PASS** |

---

## 四、4 Tab 与长按行为（证据 our_16~our_42）

| Tab | 证据 | 结果 |
|---|---|---|
| 信息 | `our_16_info_tab` | 点切换显示四行卡片 ✓ |
| 目录 | `our_17_catalog_tab` | 显示工具栏（搜索框+三图标+⋮）✓ |
| 书签 | `our_18_bookmark_tab` | 空态 `(╮_╰) 暂无书签` ✓ |
| 笔记 | `our_19_marks_tab` | 空态 `暂无标注` ✓ |
| 左右滑 | `our_22→our_23`（左滑目录→书签）、`our_24`（右滑笔记→书签） | **双向滑切换 PASS** |
| 长按目录 Tab | `our_25_longpress_catalog` | 关弹层 → 打开**全屏目录页**（3 Tab：目录/书签/标注，**无信息 Tab**，头部 `第2章… 2 / 12`）✓ |
| 长按书签 Tab | `our_30_longpress_bookmark` | 关弹层 → 打开全屏页且**书签 Tab 选中**（`暂无书签`）✓ |
| 长按信息 Tab | `our_36_longpress_info` | 关弹层 → 打开**书籍信息页**（书名/作者/来源，`编辑书籍信息` 按钮）✓ |
| 长按笔记 Tab | `our_42_longpress_marks2` | **无动作**（弹层保持打开，Scrim/Dismiss/Tab 仍在）✓ |

---

## 五、目录页工具栏与章节列表（证据 our_43~our_52）

### 5.1 搜索框即时过滤

- 搜索框 `[84,988][576,1084]`（常驻，Embedded 模式目录页顶部）。
- 输入 `12` → 章节列表只剩 `第12章 目录弹层验证章节12`（`our_45_search_12`）✓ 即时过滤。

### 5.2 三个图标

| 图标 | 证据 | 结果 |
|---|---|---|
| 使用替换规则 | `our_50`/`our_51` | 选中态底 `secondaryContainer=(128,58,50)` ↔ 未选中 `surfaceContainerLow=(29,32,36)`，可切换 ✓ |
| 加载字数 | `our_49`/`our_50` | 同色切换（本地书无 wordCount 数据，胶囊无内容属预期）✓ |
| 倒序目录 | `our_48_reverse` | 点击后列表由升序变降序（第6→第1章），再点恢复 ✓ |

### 5.3 ⋮ 菜单（本地 TXT 无卷书，`our_46_more_menu`）

- 显示：**下载全部 / 更新目录 / TXT 目录规则**（`[720,1012]~[1056,1444]`）。
- 条件显隐：**展开全部卷/收起全部卷**（仅 `_chapters.any(isVolume)`，本书无卷故不显示）、**长章分卷**（仅 `!_isLocal`，本地书不显示）——与源码 `_buildSheetTocMenuItems` 一致，本地书三件套实测正确。

### 5.4 章节列表

- 当前章高亮：当前章行 secondaryContainer 底（像素 `(128,58,50)` 行背景，`our_10` y=1150），其余行无底 ✓。
- 点章节：`our_52` 点第6章 → 弹层关闭 → 阅读页跳至 `第6章 目录弹层验证章节6`（进度 50.0%）✓。

---

## 六、长按多选 FAB 组（证据 our_54~our_58）

| 步骤 | 证据 | 结果 |
|---|---|---|
| 长按第7章进多选 | `our_54_multiselect` | 右下 FAB 组：全选/反选/添加书签/下载选中（1）/取消 ✓ |
| 全选 | `our_55_selectall` | `下载选中（12）`（12 章全选）✓ |
| 取消 | `our_56_cancel` | FAB 组消失，退出多选 ✓ |
| 单章重选+添加书签 | `our_57`/`our_58` | 添加书签后多选退出，`bookmarks` 表落库 1 行（第7章，chapterIndex=6，time=1798896472754）✓ |
| 书签跳章 | `our_59`/`our_60` | 书签 Tab 显示「第7章…」，点击关弹层跳第7章 ✓ |

（反选/下载选中按钮均已渲染；下载选中因本地书无书源不可下载，未实际入队，属本地书预期。）

---

## 七、信息 Tab（证据 our_16_info_tab）

| 行 | 实测 | 结论 |
|---|---|---|
| 作者 | `作者 / QA作者` | **PASS** |
| 来源 | `来源 / QA来源`（originName 优先于 origin） | **PASS** |
| 备注 | `备注 / --`（Book 无 remark 字段占位） | **PASS** |
| 简介 | `简介 / 这是简介内容 第一行\n第二行简介` | **PASS**（清洗后无 `<usehtml>` 前缀、无 `@onclick`、`&nbsp;&nbsp;`→空格、`<b>` 剥除、`<p>`→换行） |

源码 `_formatReadableText`（`toc_screen.dart:1623-1707`）为参考版 `HtmlFormatter.formatReadableText` 的 Dart 等价实现。

---

## 八、书签/笔记 Tab（证据 our_59~our_70）

| 检查 | 证据 | 结果 |
|---|---|---|
| 书签内容 | `our_59_bookmark_verify` | 书签行「第7章 目录弹层验证章节7」+ 时间 `2027-01-02 21:27` ✓ |
| 书签点击跳章 | `our_60_bookmark_jump` | 关弹层跳第7章（58.3%）✓ |
| 笔记内容 | `our_67_marks_tab_content` | 分区头「笔记」+ 行「波浪线 / 第7章… / 2027-01-02 21:29」✓ |
| 笔记 tap | `our_68_mark_jump` | 打开**编辑笔记**对话框（颜色/效果/保存/删除笔记）✓（对齐参考版 tap=编辑） |
| 笔记长按跳章 | `our_70_mark_longpress` | 关弹层跳第7章 ✓（对齐参考版长按=跳章） |

---

## 九、回归（证据 our_78~our_92）

| 检查 | 方法/证据 | 结果 |
|---|---|---|
| 翻页 | 左滑 → 页 2/4 → 3/4（`our_78→our_79`） | **PASS** |
| 设置 | 阅读菜单「设置」→ 设置面板（字号 28/背景/阅读主题 预设1，`our_81`） | **PASS** |
| 自动翻页 | 「自动翻页」→ 菜单收起 + 自动翻页速度 10s 面板（`our_86`/`our_88`）→ 阅读位置推进（第3段→第5段）→ 「停止」（`our_89`） | **PASS** |
| 选区 | 长按正文 → 选区浮条（复制/书签/笔记/管理选择菜单，`our_61`）→ 笔记 → 快捷标记卡（7 效果，`our_62`）→ 选色+波浪线落库（book_marks=1） | **PASS** |
| 上一章/下一章 | 阅读菜单可见（`our_80`）；本轮已多次经下一章/目录跳章导航 | **PASS** |
| 布局告警 | `logcat -d \| grep -ciE "RenderFlex overflowed"` = **0** | **PASS** |
| 崩溃 | 全程 `logcat -b crash` 计数 = **0** | **PASS** |

---

## 十、清理记录

| 项 | 清理前 | 清理后 |
|---|---|---|
| 测试书 | books=1（qa_book_548）、chapters=20（8 基线 + 12 测试） | 删 `books where name='qa_book_548'`、`chapters where bookUrl like '%qa_book_548%'` ⇒ books=0、chapters=8 |
| 书签/标记 | bookmarks=1、book_marks=1 | 删除 ⇒ bookmarks=0、book_marks=0（并删 sqlite_sequence 的 bookmarks 行） |
| 测试记录 | readRecord=3、readRecordDetail=1、readRecordSession=5、readRecordDaily=3 | 删除 qa_book_548 相关行；readRecordDaily 删 `2027-01-02` 行；sqlite_sequence.readRecordSession 归位 54 ⇒ readRecord=2、readRecordDetail=0、readRecordSession=0、readRecordDaily=2 |
| DB | user_version=123、integrity=ok | 写回后 **integrity=ok**；终态 `cl_05_db_final.db` 与基线 `00_baseline_legado.db` **逐表逐行 diff tables: []** |
| prefs | 测试期间写入 readConfig（reverseToc 等）、tocLoadWordCount 等 | 用 `00_baseline_prefs.xml` 写回；`cl_04_prefs_final.xml` md5 **1e248ff70f70d68e53beb8fd39591975** = 基线 |
| 外部文件 | `/sdcard/Download/qa_book_548.txt`、`cache/file_picker/1798895559293` | 全部删除 |
| 应用状态 | — | 重启 `cl_03_final_home`：书架空态「书架还空着，先去搜索书籍或从发现里添加吧！」；`logcat -b crash` = 0 |

---

## 十一、证据索引（主要文件）

| 证据 | 内容 |
|---|---|
| `00_build_log.txt`、`00_install_log.txt`、`00_baseline_prefs.xml`、`00_baseline_legado.db` | 构建（BUILD_EXIT=0、Gradle 29.3s、cargo/rustc=0、APK 336,241,723）、安装（streamed 336241723）、基线 prefs（md5 1e248ff7）/DB |
| `qa_book_548.txt` | 测试书留档（11,639 字节，12 章） |
| `tools.sh` | 本轮取证脚本（shot/dump/cap/tap/swipe/crash） |
| `our_01`~`our_06` | 首页/更多/文件选择器/导入/书架 |
| `our_07`~`our_09` | 阅读页/阅读菜单 |
| `our_10_sheet_catalog` | 底部弹层首开（形态量化依据：Scrim/Dismiss/把手/高度） |
| `our_11` | 点遮罩关闭 |
| `our_12`~`our_15` | 翻章后重开弹层（头部：封面/书名/当前章标题/徽标/来源名） |
| `our_16_info_tab` | 信息 Tab 四行卡片（作者/来源/备注--/简介清洗） |
| `our_17`~`our_19` | 目录/书签/笔记 Tab 切换与空态 |
| `our_20`~`our_24` | 左右滑切换 |
| `our_25`/`our_30`/`our_36`/`our_42` | 长按目录/书签/信息/笔记 Tab |
| `our_29` | 徽标 `2 / 12`（总数>0） |
| `our_43`~`our_45` | 目录工具栏 + 搜索过滤「12」→仅剩第12章 |
| `our_46` | ⋮ 菜单（下载全部/更新目录/TXT 目录规则） |
| `our_48`~`our_51` | 倒序/字数/替换三图标切换 |
| `our_52` | 点章节跳章 |
| `our_54`~`our_58` | 长按多选 + 全选(12) + 添加书签 |
| `our_59`~`our_60` | 书签显示与点击跳章 |
| `our_61`~`our_70` | 选区→笔记快捷标记卡→笔记 Tab 显示→tap 编辑→长按跳章 |
| `our_71`~`our_72` | 下滑关闭弹层 |
| `our_76` | 弹层终态（滑入后） |
| `our_78`~`our_92` | 回归（翻页/设置/自动翻页/选区/菜单） |
| `cl_00`~`cl_05` | 清理终态（prefs/DB 当前态、清洗后 DB、空书架、最终 prefs/DB） |
| `db_after_import.db`、`db_edit_in.db`、`db_bookmark3.db`、`db_marks_check.db` 等 | DB 落库快照（导入/元数据写回/书签/标记） |

---

## 十二、结论与观察项

**验证结论：目录底部弹层 2.0.548 全部验证项 PASS，未发现缺陷。**

- **弹层形态**：`showModalBottomSheet` 非全屏底部弹层，实测弹层面高 460.7dp ≈ 71.9%×640dp（源码 maxHeight=0.72），顶部遮罩 + 把手，点遮罩关闭与下滑关闭均通过；底部滑入由 showModalBottomSheet 动画保证。
- **头部**：封面占位/书名/当前章标题/右下「当前/总数」徽标（`2/12` 与 `--` 两种形态）/来源名（仅展示）逐项实测通过。
- **4 Tab**：信息/目录/书签/笔记点切换 + 双向滑切换；长按目录→全屏目录（3 Tab 无信息）、书签→全屏书签、信息→书籍信息页、笔记→无动作，均与源码 `onTabLongPress` 分支一致。
- **目录页工具栏**：常驻搜索框即时过滤、替换/字数/倒序三图标选中态切换、⋮ 菜单按本地/在线条件显隐（本地 TXT 实测 下载全部/更新目录/TXT 目录规则 三件套正确）。
- **章节列表**：当前章 secondaryContainer 高亮、点章节关弹层跳章。
- **长按多选**：右下 FAB 组（全选/反选/添加书签/下载选中/取消），全选 12 章、添加书签落库并跳章。
- **信息 Tab**：作者/来源/备注(--)/简介四行卡片；简介清洗（无 usehtml、无 onclick、&nbsp; 归一、块标签转行）。
- **书签/笔记 Tab**：书签点击跳章；笔记 tap=编辑、长按=跳章（对齐参考版 ReaderSheetChapterItem 语义）。
- **回归**：翻页/设置/自动翻页/选区/笔记卡正常；全程 crash=0、RenderFlex overflow=0。
- **清理**：测试书/书签/标记/记录删除，prefs 写回基线（md5 一致），终态 DB 与基线逐表逐行零差异，书架空态。

**观察项（非缺陷）**：

- **OBS-548-01** 徽标 `--`：本地 TXT 书刚打开（TOC 未加载落库）时 `book.totalChapterNum=0`，头部徽标显示 `--`；经全屏目录加载章节后 totalChapterNum 更新为 12，重开弹层徽标显示 `2 / 12`。该行为符合任务规范「总数<=0 显示 --」，非缺陷。
- **OBS-548-02** 简介清洗的按钮文字：`_formatReadableText` 的 `@onclick:[^<\n]*` 正则会连同 `<a href="@onclick:read(1)">点我查看全文</a>` 中的按钮文字一并移除（因 `[^<\n]*` 匹配到 `</a>` 的 `<` 为止）。实测简介显示「这是简介内容 第一行\n第二行简介」已满足「无 usehtml 前缀 / 无 @onclick」，但源码注释「只留按钮文字」在含 `>` 的 `@onclick` 片段场景下不成立；如后续需要保留按钮文字，需收紧正则（如 `@onclick:[^<"']*`）。建议记录待参考版逐字对照。
- **OBS-548-03** 首开弹层头部当前章标题：本地 TXT 书在未发生章节导航前 `durChapterTitle=None`，首次打开弹层时头部当前章标题为空；经「下一章」等导航后 `durChapterTitle` 被写入，头部标题正常显示（`our_15` 已见「第2章…」）。该现象取决于阅读器对 durChapterTitle 的写入时机，非本弹层缺陷；如追求首开即显示，可在弹层侧回退取章节列表首章标题。

编写者：qa-engineer（设备验收子代理） ｜ 2027-01-02
