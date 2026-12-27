# 2.0.537 设备验证报告 —— 状态栏图标缺陷 DEF-536-01 修复复验

- 验证日期：2026-12-28（UTC+8）
- 验证角色：QA 实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.537**（versionCode **538**），**debug 变体**
- 被测提交：仓库 HEAD `d6eae42d52`（版本提交）；修复提交 `618e12df95`（fix: 阅读页持续声明状态栏样式，修复「深色状态栏图标」开关不生效）
- 本批改动（`git show 618e12df95` 实读）：阅读页在组件树最外层以 `AnnotatedRegion<SystemUiOverlayStyle>` 持续声明状态栏样式；样式计算抽为 `SystemBarService.resolveOverlayStyleForTheme` 与应用全局下发共用；覆盖值/主题变化时更新声明；带标题栏的其他页面仍用应用统一样式；新增 5 个回归测试。
- Rust .so 处置：按任务书**不重新编译 Rust**；三 ABI `liblegado_ffi.so.meta` `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（b7562c04… 与任务书一致）；构建日志 grep `cargo|rustc` 0 次命中。
- 设备：MuMu 模拟器「Test测试」实例（index 1），SM-G9900（1080x1920，density 480），Android 15；端点现场探测：`MuMuManager.exe info -v all`（index 1 在线）；`MuMuManager.exe sh -v 1 -c "ip addr show"` → wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555`；`adb shell id` = uid=2000(shell)。
- 基线快照：`02_baseline_prefs.xml` / `02_baseline_prefs.txt`（app_theme_mode=dark、reader_theme_current_id=builtin-preset-1、reader_theme_list=[]、DB books=0/book_sources=0/cached_chapters=0）。
- 证据目录：`docs/evidence/batch_2.0.537_acceptance/`
- 状态：**完成**

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 不重编、指纹校验通过），确认设备版本 2.0.537/538 |
| B | B1 浅色日间开关双向；B2 深色夜间开关双向；B3 目录页统一样式与返回恢复（浅/深）；B4 冷启动直入阅读页（浅/深）；B5 HOME 返回与翻页后保持；B6 切深浅模式后进入阅读页；B7 连续进出阅读页 5 次无崩溃与断言；B8 隐藏状态栏附加观察；B9 可选嵌套阅读页 |
| D | D1 阅读/翻页/切换章节/切换深浅模式时阅读位置不变；D2 无「上次运行发生崩溃」提示；D3 日夜背景颜色切换正常 |
| 清理 | 删除导入书籍/主题/测试图片，恢复改动过的设置；不清除应用数据、不卸载应用；无 commit/push |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- 构建前进程检查：无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行。
- .so 指纹校验：三 ABI `.meta` 的 `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（与任务书一致），未重编 Rust；构建日志 grep `cargo|rustc` = 0。
- 构建：`flutter build apk --debug` EXIT=0（Gradle 14.5s，APK 335,924,308 字节）。日志 `00_build_log.txt`。
- 安装：`adb install -r` Success；`dumpsys package io.legado.flutter_legado` → **versionCode=538 / versionName=2.0.537**。
- 启动：`am start -n io.legado.flutter_legado/io.legado.flutter.MainActivity` → 书架空态正常；基线快照 `02_baseline_prefs.xml` / `02_baseline_prefs.txt`。`01_install_and_smoke.txt`。
- 素材：`/sdcard/Pictures/qa537_day_bg.png`（橙底+蓝块+绿带）、`qa537_night_bg.png`（青底+品红块+黄带）、`/sdcard/Download/qa_book_537.txt`（20 章，每章 6 段），导入书籍 qa_book_537 并新建自建主题「QA主题537」（日/夜背景图，bgAlpha=100，日 darkStatusIcon 默认 true、夜 darkStatusIconNight 默认 false）。

## 二、B 组 · 状态栏图标修复复验 —— **B1-B7 PASS；B8 现象见下；B9 未验证**

> 详细像素采样与截图对应见 `55_B_evidence.txt`。采样方法：截图顶部时间区域 (20,20)-(150,65) 非背景主色；深色背景 (0,121,107)（夜间青底图）、浅色背景 (255,152,0)（日间橙底图）。
> 黑色 60% 叠加在背景上 = 背景×0.4：浅色背景 (255,152,0) → 深色图标 (102,61,0)；深色背景 (0,121,107) → 深色图标 (0,48,43)；浅色图标为 (255,255,255)。

- **B1 浅色模式日间「深色状态栏图标」双向 —— PASS**
  - 初始/冷启动 day=true：背景 (255,152,0)、图标 (102,61,0) 深色（`14_B6_light_reader.png`、`15_B4_light_cold_reader.png`）。
  - 开→关：面板开关 checked→未选（`16_B1_light_panel_on.png`、`17_B1_light_panel_off.png`，prefs `darkStatusIcon=false`）；返回等动画结束后背景 (255,152,0)、图标 (255,255,255) 浅色（`18_B1_light_day_off_reader.png`）。
  - 关→开：返回后背景 (255,152,0)、图标 (102,61,0) 深色，prefs `darkStatusIcon=true`（`21_B1_light_day_on_again_reader.png`）。两向均随开关改变。
- **B2 深色模式夜间「深色状态栏图标」双向 —— PASS**
  - 初始/冷启动 night=false：背景 (0,121,107)、图标 (255,255,255) 浅色（`03_B4_dark_cold_reader.png`）。
  - 关→开：面板（`04_B2_dark_panel_off.png`、`05_B2_dark_panel_on.png`，prefs `darkStatusIconNight=true`）→ 返回等动画结束背景 (0,121,107)、图标 (0,48,43) 深色（`06_B2_dark_night_on_reader.png`）。
  - 开→关：`07_B2_dark_panel_off_again.png`（prefs false）→ 返回图标 (255,255,255) 浅色（`08_B2_dark_night_off_reader.png`）。两向均随开关改变。
- **B3 目录页统一风格与返回恢复（浅/深各一次） —— PASS**
  - 深色（先设 night=true）：阅读页前 bg(0,121,107) 图标 (0,48,43)（`09_B3_dark_reader_pre_toc.png`）；目录页 bg(16,20,24) 图标 (255,255,255) 应用统一浅色图标（`10_B3_dark_toc.png`）；返回阅读页图标 (30,38,37) 深色，恢复阅读主题设置（`11_B3_dark_after_toc_reader.png`）。
  - 浅色（先设 day=false）：目录页 bg(245,245,245) 图标 (98,98,98) 应用统一深色图标（`19_B3_light_toc.png`）；返回阅读页图标 (255,255,255) 浅色，恢复阅读主题设置（`20_B3_light_after_toc_reader.png`）。
- **B4 冷启动后直接进入阅读页（浅/深各一次） —— PASS**
  - 深色（night=false）：force-stop → am start → 点卡片直接进入阅读页，背景 (0,121,107)、图标 (255,255,255) 浅色，与主题 night=false 一致（`03_B4_dark_cold_reader.png`）。
  - 浅色（day=true）：force-stop → am start → 进入阅读页，背景 (255,152,0)、图标 (102,61,0) 深色，与主题 day=true 一致（`15_B4_light_cold_reader.png`）。
- **B5 按主屏幕键再回到应用、再翻一页 —— PASS**
  - 深色 night=true：返回后图标 (0,48,43) 深色（`12_B5_after_home_reader.png`）；右点翻一页后仍 (0,48,43) 深色，页码 2/5 5.0%（`13_B5_after_flip_page.png`）。
- **B6 在应用设置中切换深浅模式后进入阅读页（浅/深各一次） —— PASS**
  - 深色→浅色（prefs app_theme_mode=light）进入阅读页：背景 (255,152,0)、图标 (102,61,0) 与日间设置一致（`14_B6_light_reader.png`）。
  - 浅色→深色（prefs app_theme_mode=dark）进入阅读页：背景 (0,121,107)、图标 (0,48,43) 与夜间设置一致（`22_B6_dark_reader.png`）。
- **B7 连续进出阅读页至少 5 次 —— PASS**
  - 清空 logcat 后执行 5 轮「菜单→退出阅读→书架点卡片重开」；结束后读者页停在第1章第2页 2/5 5.0%，进程 pid 仍存活；`logcat` grep `E/flutter|FATAL EXCEPTION|Assertion|deactivated|Looking up|Unhandled` 命中 0 条，crash buffer 无被测应用记录。
- **B8 附加观察：开启「隐藏状态栏」后的现象 —— 仅记录实际现象**
  - 操作：阅读页→设置→更多→滚动→开启「隐藏状态栏」Switch（`23_B8_more_hide_status_on.png`，prefs `flutter.hideStatusBar=true`，再次打开开关仍为 checked）；随后关闭菜单、退出重进阅读页、切换夜间「深色状态栏图标」(true→false)、从目录页返回。
  - 实际现象：**状态栏在全部阶段仍然显示**，未观察到隐藏效果（时间 06:19/06:20/06:21/06:22/06:23 与电池图标均在屏幕顶部可见）：
    - 关闭菜单后 `24_B8_reader_hidden_statusbar.png`：bg(0,121,107)、顶部图标 (140,195,188)（半透明白色）；
    - 退出重进阅读页后 `25_B8_reader_hidden_status_active.png`：状态栏仍显示，图标 (140,195,188)；
    - 再关菜单 `26_B8_after_close_menu_hidden.png`、切换夜间图标 off 返回 `27_B8_toggle_icon_reader.png`、目录返回 `28_B8_after_toc_reader.png`：状态栏均仍可见（28 背景 (76,94,92) 为菜单浮层遮罩下，图标白色 (255,255,255)）。
  - 记录：因此“切换图标开关/从目录页返回后是否仍保持隐藏”无从表现为隐藏；实际是一直可见，且图标颜色仍随主题设置与页面切换（与 B1-B3 修复行为一致）。仅作附加现象记录，不纳入本批修复项的 PASS/FAIL 判定（任务要求记录实际现象即可）。
- **B9 可选：在阅读页之上再打开另一本书的阅读页 —— 未验证**
  - 原因：检查阅读页顶栏与右上「更多」菜单（添加书签 / 高亮规则 / 使用替换规则 / 重新分段 / 管理替换规则 / 文字处理 / 有效替换规则 / 查看目录 / 目录显示反转 / 界面设置 / 日/夜切换 / 上一章）及设置面板，界面中**没有**“在阅读页之上打开另一本书阅读页”的入口；无法执行。

## 三、D 组 · 回归 —— **PASS**

详见 `56_D_regression.txt`。
- **D1 阅读、翻页、切换章节、切换深浅模式时阅读位置不变 —— PASS**
  - 翻页：第1章第2页 2/5 5.0%（DB 0|第1章|1）→ 右点翻页 → 3/5 5.0%。
  - 切章：目录选第6章 → 第6章 1/5 30.0%，DB 5|第6章|0。
  - 切深浅模式：退出→设置外观切浅色（app_theme_mode=light）→重开书仍第6章 1/5 30.0%，DB 5|第6章|0（`29_D1_D3_light_qa_reader.png`）；应用预设1（浅色）后仍第6章 1/3 30.0%（`30_D3_preset1_light.png`）；再切深色（app_theme_mode=dark）重开书仍第6章 1/3 30.0%，DB 5|第6章|0（`31_D3_preset1_dark.png`）。
- **D2 没有「上次运行发生崩溃」的提示 —— PASS**
  - 多次 force-stop → am start；清理后最终启动 dump 为书架空态、无崩溃/停止运行类提示（`32_cleanup_bookshelf_baseline.png`）；prefs `crash_last_crash=false`；crash buffer 无被测应用记录；启动后 logcat 无 Flutter 错误/断言。
- **D3 日间、夜间背景颜色切换正常（应用预设1） —— PASS**
  - 浅色 `30_D3_preset1_light.png`：主背景 (255,255,255)=#FFFFFF、文字 (0,0,0)=#000000、状态栏图标 (102,102,102)。
  - 深色 `31_D3_preset1_dark.png`：主背景 (0,0,0)=#000000、文字 (255,255,255)=#FFFFFF、状态栏图标白色 (255,255,255)。

## 四、缺陷与观察项

- **DEF-536-01 修复复验结果：PASS（已修复，未发现新缺陷）**
  - 2.0.536 中「深色状态栏图标」开关在设备上不生效、从目录页返回不恢复的缺陷，本批 B1-B7 全部通过：浅/深模式双向切换、面板返回、目录页统一与返回恢复、冷启动直入、HOME 返回及翻页后、设置切换深浅模式后进入，状态栏图标均与阅读主题设置一致（像素采样见上）。
- **OBS-537-01（附加观察，非缺陷判定）**：本机 2.0.537 上开启阅读页「隐藏状态栏」后，状态栏仍一直可见（含退出重进阅读页、切换状态栏图标开关、目录页返回）；详见 B8 与 `55_B_evidence.txt`。按要求仅记录实际现象。
- **未验证项**：B9 嵌套阅读页（界面无该入口）。

## 五、清理记录 —— **完成**（`57_cleanup_and_baseline_recheck.txt`、`32_cleanup_bookshelf_baseline.png`）

- **应用内数据**：UI 删除自建主题「QA主题537」（`reader_theme_list=[]`、`files/reader_backgrounds/` 清空）；UI 删除书籍「qa_book_537」（books=0、book_sources=0、cached_chapters=0；该书 chapters/readRecord 行清除，`cache/file_picker` 本批空目录删除）；未清除应用数据、未卸载应用。
- **设备存储**：删除 `/sdcard/Pictures/qa537_day_bg.png`、`qa537_night_bg.png`、`/sdcard/Download/qa_book_537.txt`、`/sdcard/qa537_dump.xml`；复核无 qa537 残留。
- **设置恢复**：恢复 `reader_adv_custom_text_color=4278190080`、`reader_layout_day_custom_text_color=4278190080`、`reader_bg_use_custom=false`，补回 `reader_theme_current_id=builtin-preset-1`；`hideStatusBar=false`、`app_theme_mode=dark`、`reader_layout_is_night=true`、`reader_theme_list=[]` 等保持基线。最终全量 prefs XML 与基线 `02_baseline_prefs.xml` 对比 **0 处差异**。
- **环境**：无 adb forward；应用保持安装并停留在书架空态基线（`32_cleanup_bookshelf_baseline.png`）；Rust 未编译未改动。
- **DB 终态**：books=0、book_sources=0、cached_chapters=0、book_groups=5、rssSources=4、caches=3、chapters=8（历史遗留）、readRecord=2（历史遗留）——与验证前基线一致。

## 六、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建安装（debug 2.0.537/538，.so 指纹 b7562c04… 一致，未重编 Rust） | **PASS** |
| B | B1 浅色模式日间开关双向切换，返回后图标随之改变 | **PASS** |
| B | B2 深色模式夜间开关双向切换，返回后图标随之改变 | **PASS** |
| B | B3 目录页应用统一样式、返回恢复阅读主题设置（浅/深各一次） | **PASS** |
| B | B4 冷启动后直接进入阅读页图标符合设置（浅/深各一次） | **PASS** |
| B | B5 HOME 返回后图标正确、翻页后仍正确 | **PASS** |
| B | B6 应用设置切换深浅模式后进入阅读页图标符合设置（浅/深各一次） | **PASS** |
| B | B7 连续进出阅读页 5 次无崩溃与 Flutter 断言异常 | **PASS** |
| B | B8 隐藏状态栏附加观察（记录实际现象） | **已记录**（状态栏仍一直可见，非本批修复项判定） |
| B | B9 可选嵌套阅读页 | **未验证**（界面无入口） |
| D | D1 阅读位置保持（翻页/切章/切深浅模式） | **PASS** |
| D | D2 无「上次运行发生崩溃」提示 | **PASS** |
| D | D3 日/夜背景颜色切换正常 | **PASS** |
| 清理 | 数据/设置/环境恢复并复核（prefs 与基线 0 差异） | **完成** |

- **缺陷**：无（DEF-536-01 修复复验通过；未发现新缺陷）。
- **观察项**：OBS-537-01（开启「隐藏状态栏」后状态栏仍一直可见，仅记录）。
- **未验证**：B9（界面无嵌套阅读页入口）。
- **总体结论**：2.0.537 对状态栏图标缺陷 DEF-536-01 的修复在 SM-G9900 实机上验证通过，B1-B7 全部 PASS；D 回归全部 PASS；无新缺陷。
- 本批**无 commit、无 push**；未修改应用源码与测试文件，未重编 Rust。
