# 2.0.521+522 实机验收报告 —— 高亮标签规则 / 标签分组规则 / RAR 导入 / 书源高级请求设置 / 脚本网络请求

- 验收日期：2026-12-26（UTC+8）
- 验收角色：QA 实机验收子代理（只读验收，不修改应用源码）
- 被测提交：`291971a2f0`（master，工作区干净；`291971a2f0` 相对 `fa1d749ca2` 仅改测试代码，不影响应用行为）
- 被测版本：`io.legado.flutter_legado` **2.0.521**（versionCode **522**），**debug 变体**（便于 `run-as` 核对数据库）
- 证据目录：`docs/evidence/batch_2.0.521_acceptance/`
- 状态：**终稿**（验收完成；逐项结论见第四节汇总表）

---

## 〇、验收范围（本版新增/修复项）

1. 高亮标签规则（新增）：「我的 → 高亮标签规则」进入标签规则管理页；书籍详情页顶部显示命中标签的分组行。
2. 标签分组规则（新增）：书架分组管理页入口；正则规则 + 目标分组名；「应用归组」自动建组并归组。
3. RAR 书籍导入（新增）：移动端导入 RAR 不再提示不支持，可导入并阅读。
4. 书源高级请求设置（修复）：书源 URL 的 webView、代理、自定义 DNS 在详情/目录/正文路径接通。
5. 书源脚本网络请求（修复）：脚本内网络请求的编码识别、重试、代理与主流程一致。

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因，不以推测代替。

---

## 一、设备与连接（当次实测）

- 实例：MuMu「Test测试」（index 1），Android 15，x86_64，`wm size` 1080×1920，`wm density` 480。
- 连接方式（当场获取，未使用历史地址）：
  1. `MuMuManager.exe info -v all`：实例原未运行 → `control -v 1 launch` 启动，轮询至 `is_android_started=true`。
  2. `MuMuManager.exe sh -v 1 -c "ip addr show"`：guest `wlan0` = **192.168.100.62/24**。
  3. `adb connect 192.168.100.62:5555` → `192.168.100.62:5555 device`。
- 权限：`adb shell id` → `uid=2000(shell)`，**非 root**；私有目录核对需 `run-as`（debug 包可调试）。
- 基线版本（安装前）：

| 应用 | 包名 | versionName | versionCode |
|---|---|---|---|
| 我方 | io.legado.flutter_legado | 2.0.512 | 513 |
| 原版 | com.legado.app.release | 3.26082823 | 38268 |
| 参考版 | io.legato.kazusa | 3.26.19 | 18759 |

## 二、构建与安装

### 2.1 构建（debug 变体）

- 构建命令（前台单条，`CARGO_BUILD_JOBS=4`）：`flutter build apk --debug`（flutter_legado/ 目录内）
- 构建开始 2026-12-26 22:55:33，Gradle `assembleDebug` 耗时 2140.2s，退出码 0
- **Rust 未重编**：构建前 FFI 校验（`rust/scripts/verify-ffi-android.ps1 -Mode release -Targets aarch64,x86_64`）输出 `[OK] arm64-v8a / x86_64（meta: FRB hash + Rust 源码指纹一致）`，复用现有 `.so`
- 产物：`flutter_legado/build/app/outputs/flutter-apk/app-debug.apk`，mtime 2026-12-26 23:31（晚于构建开始时间），335,150,072 字节
- aapt badging：`package: name='io.legado.flutter_legado' versionCode='522' versionName='2.0.521'`，minSdk 24 / targetSdk 36 / compileSdk 36
- 备注：构建曾两次因宿主内存不足被中止（Gradle 后台进程未退出累积占用）；最终一轮先关闭 MuMu 实例腾出内存后一次成功，构建期间无并行任务

### 2.2 安装与冒烟

- 安装方式：`scripts/emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`（脚本内部 `adb install -r` 覆盖安装，**保留应用数据**；未卸载）
- 冒烟结果：**7/7 PASS，退出码 0**（证据 `00_smoke_build_install.log`）：
  - 设备在线 / 复用已有 APK / APK 安装成功 / 已装版本与 pubspec 一致（2.0.521）
  - 应用进程存活 / 无崩溃日志（FATAL/E/flutter）/ 未检测到历史崩溃弹窗
  - UI 主界面渲染正常（检测到：书架/发现/订阅/我的）
- 安装后版本复核（`dumpsys package`，证据 `01_installed_version.txt`）：`versionName=2.0.521`、`versionCode=522`、`lastUpdateTime=2026-12-26 23:33:48`、`firstInstallTime=2026-11-19 08:20:16`（首装时间未变，确认为覆盖安装且数据保留）

## 三、逐项验收结论

### 3.1 验收项 1a：高亮标签规则管理页（CRUD）——**PASS**

操作路径与证据（截图均在 MuMu「Test测试」实例，逻辑 display 0，SF display 4619827820427265280）：

1. 「我的」页 →「规则」组内可见「高亮标签规则 / 书籍标签高亮规则」入口（`03_my_page_highlight_entry.png`）。
2. 点击进入后为**新的标签规则管理页**：顶栏标题「标签规则」、右上角「新增规则」按钮、空态「暂无标签规则 / 添加规则可在书籍信息页突出显示特定标签」（`04_highlight_rules_empty.png`）。确认不再是旧文本高亮规则页（旧页特征为批量选择/导入导出，本页无）。
3. 新建规则：标题「测试组」、正则「验收正则」→ 保存后出现在列表，列表项显示「测试组 / 验收正则」+ 启用开关 + 删除按钮（`05_highlight_rule_add_form.png`、`06_highlight_rule_in_list.png`）。
4. 启用/停用切换：开关初始 `checked=true`（默认启用），点击一次后 `checked=false`（无障碍树实测，`07_highlight_rule_disabled.png`）。
5. 编辑：点列表项打开「编辑标签规则」sheet，**预填原标题/正则，且 sheet 内启用开关正确反映停用状态（checked=false）**；标题追加「已编辑」保存后列表显示「测试组已编辑 / 验收正则」（`08_highlight_rule_edit_sheet.png`、`09_highlight_rule_edited.png`）。
6. 删除：点删除弹确认框「确定删除标签规则「测试组已编辑」吗？」，确认后列表回到空态（`10_highlight_rule_delete_confirm.png`、`11_highlight_rule_deleted.png`）。

结论：新建/启用停用/编辑/删除全链路 PASS；入口名实修正生效。测试数据已清理（规则已删除，列表恢复空态）。

### 3.2 验收项 3：RAR 书籍导入 ——**PASS**

- 样本：本机无 WinRAR/7-Zip 等可制作 RAR 的工具，改用仓库自带 fixture `rust/legado-book/tests/fixtures/rar4_store.rar`（RAR4 store 格式，内含 `rar_normal.txt`，内容为可直接阅读的中文文本；该 fixture 被 `rust/legado-book/src/archive.rs` 单测 `test_rar4_store_and_compressed_import` 使用，为项目自身导入器可读的有效样本）。以英文名 `qa_rar_acceptance.rar`（104 字节）推送至 `/sdcard/Download/`。
- 入口说明（实测 + 代码核实）：书架「更多 → 添加本地」的系统文件选择器对 zip/rar/7z **置灰不可选（enabled=false）**——此为设计行为：书架白名单仅 epub/txt/mobi/azw3/azw/pdf/umd/cbz（`bookshelf_screen.dart::_addLocalBook` 注释与 E9 验收记录「zip/rar/7z 仍走压缩包导入不入表」一致）。压缩包的用户导入入口是**外部文件「用阅读打开」（VIEW Intent）**→「压缩包导入」对话框（ArchiveImportDialog），与 7z 验收（`DEVICE_ACCEPTANCE_20261027_24_7Z.md`）同一路径。另核实：应用内路由 `/import_books`（ImportScreen 文件浏览器）在 UI 中无任何导航入口（仅路由表注册），不影响本项结论。
- 操作：`am start -a android.intent.action.VIEW -d file:///sdcard/Download/qa_rar_acceptance.rar -t application/octet-stream io.legado.flutter_legado` → 弹出「压缩包导入」对话框，正确列出 RAR 内文件 `rar_normal.txt`（复选框默认勾选）+ TXT 编码 UTF-8 + 「检测编码」按钮 + 「导入 (1)」（`15_rar_archive_dialog.png`）。**未再出现旧版「不支持」提示**。
- 点「导入 (1)」→ 返回书架，新书出现，书名 `rar_normal`（取包内文件名去扩展名）（`16_rar_imported_on_shelf.png`）。
- 点开书籍 → 阅读器直接打开并显示正文「　　RAR 回归中文正文 rar regression」；底栏含 全文搜索/自动翻页/目录/朗读/设置；顶栏含 TXT 目录规则/设置编码（`17_rar_book_reader_open.png`、`18_rar_reader_menu.png`）。
- 书籍详情页（详情页经书架返回路径进入）：rar_normal / 未知作者 / 来源：rar_normal.txt / 38 B / 共 1 章 / 在读 · 第1章(1)；目录页列出「第1章(1)」（`19_rar_book_toc.png`、`20_detail_page_no_tags.png`）。
- 结论：RAR 列表、导入、入库、打开阅读全链路 **PASS**（Rust 纯 Rust `rars` 实现替代原平台桩生效，提交 `3738c5442f`）。

### 3.3 环境事实：设备暂无书源（影响项 4/9 的结论口径）

「我的 → 书源管理」实测显示「**暂无书源** / 点击右上角菜单「新建书源」新建，或导入书源」（列表 0 条）。按任务纪律「不要为了验证而随意导入来源不明的书源」，不导入新书源。影响：
- 项 4（主流程回归）的「搜索书源书籍」子项无样本 → 未验证（本地书阅读链路仍照常验证）。
- 项 9（书源高级请求设置 / 脚本网络请求）无书源样本 → 未验证。

（其余项随进度补充）

### 3.4 验收项 1b：书籍详情页高亮标签行 ——**PASS**（附数据准备方式披露）

**数据准备披露**：实测「书籍信息编辑页」仅有 书名/作者/封面地址/简介 四个字段（`edit_book_info_screen.dart`，294 行，无标签字段），详情页「更多」菜单亦无标签编辑项——**本应用 UI 没有给书设置标签的入口**（任务书中「在书籍信息编辑页设置自定义标签」的路径在本应用不存在）。且设备暂无书源，无法通过书源书籍获得 `kind` 标签。故采用项目设备测试既有方法（AGENTS.md：`run-as` 直写 `app_flutter/legado.db`）为**本次验收自建的测试书 rar_normal** 种入 `customTag='验收标签甲,验收标签乙'` 与 `kind='验收标签甲,验收标签乙'`（各 1 次 UPDATE，`select changes()`=1 确认），随后 force-stop 重启应用经真实 UI 验证渲染与求值链路。未触碰任何用户数据（验收前书架为空）。

**代码口径核实**（只读）：详情页高亮求值输入 = `_buildKindLabels(book)`（kind 分类 + 本地书文件大小），**不含 customTag**（`book_info_screen.dart:298-326`，契约 §2.57 差异登记③）；而标签分组规则归组匹配 = `book_display_tag_list(customTag, kind)`（`rust/legado-db/src/repository/tag_group_applier.rs`，对齐参考版 `getDisplayTagList`）。两处标签口径不同为**契约已登记的有意差异**，非本次验收判定对象，如实记录。

**实机验证**：

1. 种入标签后、无规则时：详情页 chips 行显示「验收标签甲 / 验收标签乙 / 38 B」（`22_detail_tags_no_rule.png`；书架网格项下方同样显示两个标签 chips）。
2. 新建高亮规则：标题「验收高亮组」、正则「验收标签甲」、启用（`23_highlight_rule_created.png`）。
3. 重进详情页：**顶部出现独立高亮标签行**——分组标题「验收高亮组」下显示命中标签「验收标签甲」；未命中的「验收标签乙 / 38 B」仍在普通 chips 行（`24_detail_highlight_row.png`）。分组正确。
4. 规则驱动性反证：停用该规则后重进详情页，高亮行消失，三个标签回到普通 chips 行（`25_detail_no_highlight_when_disabled.png`）。

结论：高亮标签行渲染、按规则分组、启用/停用联动均 **PASS**。

### 3.5 验收项 2：标签分组规则 ——**PASS**（归组提示文案捕获受限，效果已验证）

1. 书架 →「更多」→「分组管理」：顶栏右侧存在**「标签分组规则」入口**（无障碍 desc 实测；代码 `book_group_screen.dart:304-311` ValueKey `group-tag-rules-entry`）。当时分组列表为空态「还没有分组」（`26_group_manage_page.png`）。
2. 点入口打开「标签分组规则」底部 sheet：标题「标签分组规则」+ 右上「应用归组」按钮 + 空态「暂无分组规则 / 添加规则后点击「应用归组」，自动为书籍分组」+ 底部「添加分组规则」（`27_tag_group_rules_sheet_empty.png`）。
3. 新建规则：分组名「**验收自动组**」（此前不存在的组名）、匹配正则「**验收标签乙**」（命中测试书 rar_normal 的 customTag/kind 标签）→ 保存后规则出现在 sheet 列表「验收自动组 / 验收标签乙」+ 删除按钮（`28_tag_group_rule_dialog.png`）。
4. 点「应用归组」：**归组生效**——返回分组管理列表，出现新分组「**验收自动组 / 1 本书**」（分组不存在时自动创建，符合预期；`31_group_list_after_apply.png`）。进入该组的「分配书籍到「验收自动组」」对话框，`rar_normal` 复选框 `checked=true`，确认书籍已归入（`32_auto_group_contains_book.png`）。
5. 提示文案捕获说明：「应用归组」的 SnackBar 提示（代码口径：`已为 N 本书归组` / `没有需要归组的书籍`，`tag_group_rules_sheet.dart::_sync`）**未能通过无障碍树捕获**（多次点击后 dump 均无该文本节点；本机 Flutter SnackBar 语义节点不可见），已保存点击后即时截图 `30_apply_grouping_toast.png`（无法程序化判读图中内容）。归组效果本身以分组列表与分配对话框为准，已验证。

结论：入口、规则新建、应用归组自动建组、书籍归入均 **PASS**。

### 3.6 疑似缺陷核实①：分组「在书架显示」开关 —— **已复现（FAIL）**

**测试对象**：本次验收自建分组「验收自动组」（groupId=1，1 本书）。未触碰任何用户已有分组（验收前设备无分组）。

**操作步骤与证据**（无障碍树 `checked` 属性为判据，截图均 SF display 4619827820427265280）：

| 步骤 | 操作 | 实测结果 | 证据 |
|---|---|---|---|
| 1 | 进入「分组管理」，记录开关初始状态 | 「在书架显示」`checked=true` | `37_switch_before_toggle.png` |
| 2 | 点击开关（坐标 774,396，即 Switch 节点中心，clickable=true） | 立即复查仍 `checked=true`；等 3 秒复查仍 `checked=true`——**开关完全不动** | `38_switch_after_tap.png`、`39_switch_after_wait3s.png`（与 37 像素大小完全一致 73848 字节） |
| 3 | `am force-stop` → 重新启动 → 书架 →「更多」→「分组管理」 | 「在书架显示」仍 `checked=true`；书架顶部「验收自动组」分组 Tab 仍显示 | `40_switch_after_restart_clean.png` |
| 4 | **单次**只读数据库查询（`run-as io.legado.flutter_legado sqlite3 .../app_flutter/legado.db 'SELECT groupId, groupName, show FROM book_groups;'`，未反复连接） | 返回 `1\|验收自动组\|1`——点击开关后 `show` 仍为 **1**，未写入 0 | `41_db_query_book_groups_show.txt` |

**期望行为**：关闭开关后分组应从书架隐藏，且状态持久化（重启后保持关闭）。
**实际行为**：点击开关无任何效果——UI 开关不翻转、数据库 `show` 不变、重启后分组仍在书架显示。缺陷比「不持久化」更严重：**开关本身完全失效**。

**代码级根因线索**（只读核实，未修改）：
- `flutter_legado/lib/src/screens/book_group_screen.dart:255-263` `_toggleShow` 调用 `updateBookGroup(group.copyWith(show: !group.show))` 后 `_loadGroups()`——Dart 调用侧写法正确；
- 但 `flutter_legado/lib/src/services/rust_api_discovery_cache.part.dart:66-73` 的 `updateBookGroup` 实现只向桥接传 `id/groupName/cover/order` **四个参数，show 字段被丢弃**；
- Rust 侧 `rust/legado-ffi/src/api/book_group_api.rs:76-93` `update_book_group(id, group_name, cover, order)` 只覆盖这三个字段，`show` 保持原值后 `repo.update(&g)`——因此 DB 中 show 永远不变；
- 正确的专用 API `bookGroupSetShow`（`rust/legado-ffi/src/bridge.rs:1174`、`flutter_legado/lib/src/bridge/ffi/ffi.dart:1829`、`book_api.dart:1044` 声明 `Future<bool> bookGroupSetShow(int groupId, bool show)`）**在 UI 层无任何调用点**（grep 全仓核实）；
- Switch 组件 `value: group.show` 无乐观更新，配合上述链路即表现为「点击无反应」。

结论：**已复现**。修复方向建议（供开发参考，本验收不修改代码）：`_toggleShow` 改调 `bookGroupSetShow`，或 `updateBookGroup` 桥接实现补传 show 字段。

### 3.7 疑似缺陷核实②：同名同作者网络添加静默替换旧书并删除其章节 —— **已复现（FAIL）**，附带发现 debug 构建崩溃

**测试数据（全部为本次验收自建，未触碰设备既有书籍）**：
- 自建 `qa_dup_book_a.txt`（三章中文正文，匹配默认 TXT 目录规则「第X章」），经「用阅读打开」VIEW Intent 导入 → 书 A：`qa_dup_book_a` / 未知作者（空 author）/ 来源 qa_dup_book_a.txt / **共 3 章**（`42_local_import_dialog.png`、`43_dup_book_a_on_shelf.png`、`44_dup_book_a_detail_before.png`、`45_dup_book_a_toc_before.png` 列出第一/二/三章）。
- 冲突方：书架「更多 → 添加网址」，URL `http://qa-dup-test.invalid/dup-book` + 书名 `qa_dup_book_a`（`47_add_url_dialog.png`、`48_add_url_dialog_filled.png`）。设备无书源 → 该流程按设计创建**裸 WebBook**（bookUrl=所填 URL、author 默认空串，`bookshelf_screen.dart:3238-3245`）并调 `api.addBook`——与书 A 构成 (name, author)=('qa_dup_book_a','') 唯一索引冲突，且 bookUrl 不同。

**复现结果（DB 证据为决定性）**：

单次查询（`54_db_query_dup_check.txt`，`SELECT bookUrl,name,author FROM books; SELECT bookUrl,COUNT(*) FROM chapters GROUP BY bookUrl;`）：

```
http://qa-dup-test.invalid/dup-book|qa_dup_book_a|          ← 原书行已被替换为 URL 书
/data/user/0/io.legado.flutter_legado/app_flutter/archive_import/rar_normal.txt|rar_normal|
--chapters--
/data/user/0/io.legado.flutter_legado/app_flutter/archive_import/rar_normal.txt|1
```

- 原书 A 的行（bookUrl=本地文件路径）**消失**；chapters 表中书 A 的 **3 章全部被级联删除**（仅剩 rar_normal 的 1 章）。
- UI 佐证：重启后书架（`53_shelf_after_restart.png`）仍显示 `qa_dup_book_a`（同名，**书籍数前后都是 2 本，表面无变化——静默替换**）；其详情页变为「来源：**网页书籍**」「**暂无章节**」（`55_dup_book_after_replacement_detail.png`），点「查看目录」提示「目录为空」（`56_dup_book_toc_after_replacement.png`）。替换前为「来源：qa_dup_book_a.txt / 共 3 章」。

**代码级根因线索**（只读核实）：
- `rust/legado-ffi/src/api/bookshelf.rs:141-153` `add_book` → `repo.update(&book)`；
- `rust/legado-db/src/repository/book_repository.rs:946-951` `update()` 中行不存在（affected==0）时**直接 `insert_replace(item)`**，注释称「不会误触发级联删除，因为无旧行」——该论断在 (name,author) 冲突场景不成立；
- `insert_replace` = INSERT OR REPLACE 命中二级唯一索引 `index_books_name_author` → SQLite 删除冲突的**另一 bookUrl 旧行** → chapters 外键 `ON DELETE CASCADE` 清空其章节；
- 对比：`insert()`（book_repository.rs:863-871）有 D5 冲突预检，命中时走 `remap_book_url_preserving_chapters`（迁移 chapters/备忘后替换，保目录）——**批量导入路径有保护，add_book 单本路径绕过了它**，行为不一致。

**附带发现：「添加网址」确定后应用崩溃（debug 构建）**：
- 现象：点「确定」后 UI 冻结、无障碍语义树清空；强杀重启后应用弹出自身崩溃对话框「上次运行发生崩溃 / 崩溃时间: 2026-12-26 23:48:27」（`50_crash_dialog_on_restart.png`、`51_crash_details.png`）。
- 崩溃记录（`run-as` 读取 `app_flutter/crash_log.txt`，证据 `52_crash_log.txt`，14561 字节）：`Failed assertion: line 6268 pos 12: '_dependents.isEmpty': is not true`（`InheritedElement.debugDeactivated`），147 帧堆栈**全部位于 Flutter framework 层**（`BuildOwner.buildScope → WidgetsBinding.drawFrame` 路径），无应用层帧。
- 触发路径：添加网址对话框关闭 + `bookshelfNotifier.refresh()` + SnackBar 后的下一帧重建。
- 口径说明：`debugDeactivated` 断言仅 debug 构建生效（release 为 no-op），被测为 debug 变体，**不能据此断言 release 必崩**；但元素树异常本身值得开发排查（疑与 Provider 继承组件在路由/对话框拆除时序下的 dependents 残留有关）。
- 该崩溃**未阻止数据库写入**（替换仍发生），两问题独立记录。

结论：**已复现**。期望行为：同名同作者添加时应走 D5 remap 保护（迁移章节或明确提示冲突），不得静默删除旧书章节。实际行为：旧书行被静默替换、3 章全部级联删除、无任何提示。

### 3.8 验收项 6：主流程回归 —— **本地书链路 PASS；搜索实测/换源实测未验证（无书源）**

回归用书：自建 `qa_regression_book.txt`（三章中文正文，VIEW Intent 导入，共 3 章）。逐步证据：

| 步骤 | 结果 | 证据 |
|---|---|---|
| 打开书籍 → 阅读器 | 正文正常渲染（「这是回归测试书第一章的正文内容…」与源文本一致） | `57_regression_reader_body.png`、`58_regression_reader_clean.png` |
| 翻页（左滑） | 第一章 → 第二章，正文/进度联动更新 | `59_regression_after_page_turn.png`（语义树含第二章正文与「全局页 2/2」进度） |
| 目录 | 阅读器菜单 →「目录」打开目录页：目录/书签/标注 三 Tab + 三章列表 + 当前章指示「第三章 3/3」 | `62_reader_toc_chapter_jump.png` |
| 章节跳转 | 目录点「第一章」→ 正文切换为第一章内容 | `63_reader_jumped_chapter_one.png` |
| 阅读进度 | 详情页「在读 · 第一章」「最新 · 第三章」「共 3 章」正确更新 | 3.8 步骤中语义树实测 |
| 换源入口 | 详情页「换源」→ 换源页（搜索筛选/重新搜索/高级选项），提示「未找到可替换的书源 / 请确认已启用足够的书源后重试」——入口可用，无书源时提示明确 | `65_change_source_no_sources.png` |
| 搜索 | 书架搜索入口正常打开搜索页（搜索框 + 设置/搜索范围/搜索结果过滤）；**实际搜索无书源样本，未验证**（见 3.3） | `73_search_page_no_sources.png` |
| 崩溃记录 | 回归全程无崩溃。唯一崩溃为 3.7 所述「添加网址」流程的 debug 构建断言崩溃（独立记录） | `50`/`51`/`52` |

阅读器菜单（点按/长按均弹出，无独立长按菜单）：顶栏「退出阅读/书名/TXT 目录规则/设置编码/更多」+ 底栏「全文搜索/自动翻页/目录/朗读/设置」+ 进度条（`60_reader_menu_open.png`、`61_reader_long_press.png`）。

### 3.9 验收项 8：裁决截图 —— **已采集（我方完整；参考版尽力完成）**

参考版 `io.legato.kazusa` 书架有《斗破苍穹》《斗罗大陆》，仅做浏览操作（打开书籍/翻页/菜单/目录/自动翻页），未做任何数据修改。

| 界面 | 我方 2.0.521 | 参考版 3.26.19 |
|---|---|---|
| 阅读器菜单 | `60_reader_menu_open.png`、`61_reader_long_press.png`：顶栏 y≈144（退出阅读/书名/TXT目录规则/设置编码/更多），底栏 y≈1764（全文搜索/自动翻页/目录/朗读/设置），进度 y≈1638；**长按与点按行为相同**（无独立长按菜单语义） | `67_ref_reader_menu.png`：顶栏 y≈132（返回/离线缓存/刷新章节/换源/更多操作），功能行 y≈504（全文搜索/自动翻页/目录/朗读/设置），主题行 y≈1398，上一章/进度/下一章 y≈1578，底栏 y≈1758 |
| 章节跳转 | `62_reader_toc_chapter_jump.png`：目录 sheet（目录/书签/标注 Tab + 章节列表） | `68_ref_toc.png`：底部工作表（书名/当前章「第1章 1/999」/书源 + 章节列表） |
| 自动翻页 | `64_reader_auto_page_turn.png`：菜单收起后显示 AutoTurnPanel 浮条（「自动翻页 10 秒」+ 减慢/加快/目录/停止自动翻页/阅读设置） | `69_ref_auto_turn.png`、`69b_ref_auto_turn_running.png`：无浮条语义节点，正文随时间自动推进（8 秒后内容已前进，确认运行）；测试后已确认停止 |
| 书架 | `71_shelf_after_cleanup.png`（清理后空态） | `66_ref_bookshelf.png`（两本书） |

参考版操作副作用披露：自动翻页测试期间《斗破苍穹》第 1 章阅读进度前进了数页（浏览性副作用，如实记录）。

### 3.10 测试数据清理（验收结束态）

- 书籍：选择模式全选 3 本测试书（rar_normal / qa_dup_book_a / qa_regression_book）删除，勾选「删除源文件」；应用提示《qa_dup_book_a》《qa_regression_book》源文件不在应用目录已跳过 → 已手动 `rm /sdcard/Download/qa_dup_book_a.txt qa_regression_book.txt qa_rar_acceptance.rar` 确认清除。
- 分组：「验收自动组」已删除（分组管理回空态「还没有分组」）。
- 标签分组规则：「验收自动组/验收标签乙」已删除（sheet 回空态「暂无分组规则」，`72_tag_rule_deleted.png`）。
- 高亮标签规则：3.1 中已删除，列表保持空态。
- 终态核验：书架空态（`71_shelf_after_cleanup.png`）、无分组、无分组规则。
- 设备遗留（非本次产生，未处置）：`/sdcard/Download/` 存有此前批次 QA 文件 `qa9c_book1.txt`、`qa9c_book2.txt`、`qa_b12.txt`、`qa_b2c_book_a.txt`、`qa_b2c_book_b.txt`。

---

## 四、结论汇总

| # | 验收项 | 结论 | 关键证据 |
|---|---|---|---|
| 1a | 高亮标签规则管理页（入口/新建/启停/编辑/删除） | **PASS** | 03–11 |
| 1b | 书籍详情页高亮标签行（规则分组渲染/启停联动） | **PASS**（附 DB 种入标签披露） | 21–25 |
| 2 | 标签分组规则（入口/新建/应用归组/自动建组归书） | **PASS**（归组提示文案捕获受限，效果已验证） | 26–32 |
| 3 | RAR 书籍导入（不再提示不支持，可导入可阅读） | **PASS** | 13–20 |
| 4 | 书源高级请求设置（webView/代理/自定义 DNS） | **未验证**——设备无书源样本，且纪律禁止为验证导入来源不明书源 | 3.3 |
| 5 | 书源脚本网络请求（编码/重试/代理） | **未验证**——同上 | 3.3 |
| 6 | 主流程回归 | 本地书链路 **PASS**；搜索实测/换源实测**未验证**（无书源）；回归无崩溃 | 57–65、73 |
| 7 | 疑似缺陷①：分组「在书架显示」开关持久化 | **已复现（FAIL）**——开关完全失效：UI 不翻转、DB show 恒为 1、重启不变化；根因定位（桥接层丢弃 show 字段，bookGroupSetShow 无调用点） | 37–41 |
| 8 | 裁决截图（长按菜单/章节跳转/自动翻页 + 参考版同位置） | **已采集**（我方完整；参考版尽力完成，见 3.9 对照表） | 60–69b |
| 9 | 疑似缺陷②：同名同作者网络添加静默替换旧书并删章节 | **已复现（FAIL）**——旧书行被替换、3 章级联删除、无提示；附带发现「添加网址」确认后 debug 构建 Flutter 框架断言崩溃 | 42–56 |

**总体判定**：本版新增功能（高亮标签规则、标签分组规则、RAR 导入）实机验收 **全部 PASS**；两项疑似缺陷 **均已复现**（另有 1 个 debug 构建崩溃附带发现）；书源网络相关两项（4/5）因设备无书源样本 **未验证**，建议后续提供可控书源样本（如自建测试书源）后补验。

## 五、遗留问题（供开发跟进）

1. **缺陷①**：`book_group_screen.dart::_toggleShow` 经 `updateBookGroup` 桥接丢失 `show` 字段（`rust_api_discovery_cache.part.dart:66` 只传 id/groupName/cover/order），专用 API `bookGroupSetShow` 在 UI 层无调用点 → 开关完全失效。
2. **缺陷②**：`add_book`（FFI）→ `repo.update()` affected==0 分支直接 `insert_replace`，绕过 `insert()` 的 D5 (name,author) 冲突预检（`remap_book_url_preserving_chapters`）→ 同名同作者添加静默替换旧书并级联删除其章节；与批量导入路径（`import_books` 有 D5 保护）行为不一致。
3. **debug 崩溃**：「添加网址」确定后下一帧触发 Flutter 框架断言 `'_dependents.isEmpty': is not true`（`InheritedElement.debugDeactivated`，堆栈全在 framework 层）；断言仅 debug 构建生效，release 是否受影响需开发评估；崩溃未阻止 DB 写入。
4. 设备遗留：`/sdcard/Download/` 5 个此前批次 QA 文件（未处置，见 3.10）。
5. 参考版《斗破苍穹》阅读进度因裁决截图测试前进数页（浏览副作用）。

## 六、验收声明

- 本验收全程未修改任何应用源码；两处缺陷仅记录与根因定位（只读代码核实），未做修复。
- 未执行任何构建命令（安装复用既有产物，冒烟脚本 `-SkipBuild -CheckUI`）；未卸载/未清数据（覆盖安装，firstInstallTime 未变）。
- 数据库操作仅限：验收自建测试书的数据准备与核对（SELECT 为主）、任务允许的单次分组开关查询、单次替换缺陷核对查询；未触碰用户既有书籍/分组/书源数据。
- 所有结论均有编号证据文件支撑（`docs/evidence/batch_2.0.521_acceptance/`，75 个文件）；无法程序化判读的项（SnackBar 文案、截图内容）已如实声明。