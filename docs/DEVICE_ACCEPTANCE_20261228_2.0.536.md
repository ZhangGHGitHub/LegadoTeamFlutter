# 2.0.536 设备验证报告 —— 阅读主题背景图片与透明度、状态栏图标与「更多」弹层修复

- 验证日期：2026-12-28（UTC+8）
- 验证角色：QA 实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.536**（versionCode **537**），**debug 变体**
- 被测提交：仓库 HEAD `1a2519a04c`（仅比版本提交 `57f305fbef` 多一个文档提交；功能提交 `f44d6e11a7`）
- 本批改动（CHANGELOG [2.0.536] 实读）：
  - Added [UI] 阅读主题支持背景图片（日间、夜间分别设置，复制到应用自己的目录，显示在文字下方）；阅读主题支持背景透明度（0~100，默认 100，只作用于背景图）。
  - Changed [UI] 导出/分享带背景图片的主题打包入主题文件，导入恢复；导入增加大小与数量限制；主题列表卡片以背景图显示样张。
  - Fixed [UI] 退出阅读页时状态栏图标设置触发断言（2.0.535 iOS 构建失败）；「深色状态栏图标」开关不生效；从阅读页打开目录等其他页面使用应用统一状态栏样式、返回阅读页恢复；「更多」弹层最后一项无法完整滚动到屏幕内。
- Rust .so 处置：按任务书**不重新编译 Rust**；三 ABI `liblegado_ffi.so.meta` `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（与任务书 b7562c04… 一致）；构建日志 grep `cargo|rustc` 0 次命中。
- 设备：MuMu 模拟器「Test测试」实例（index 1），SM-G9900（1080x1920，density 480），Android 15；adb over TCP `192.168.100.62:5555`（MuMuManager `sh -v 1 -c "ip addr show"` 现场读取 wlan0），`adb shell id` = uid=2000(shell)。
- 证据目录：`docs/evidence/batch_2.0.536_acceptance/`
- 状态：**完成**

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 不重编、指纹校验通过），确认设备版本 2.0.536/537 |
| A | A1 背景图片显示在文字下方；A2 日/夜分别设置并随深浅模式切换；A3 透明度只影响图片；A4 清除图片回到背景色；A5 换图后章节边界翻页不报错；A6 导出再导入图片保留；A7 翻页流畅与内存对比 |
| B | B1 面板「深色状态栏图标」开关生效；B2 目录页用统一样式、返回恢复；B3 主屏键返回保持；B4 连续进出阅读页 5 次无崩溃与断言异常 |
| C | C1 「更多」弹层最后一项完整显示；C2 弹层只有一个拖动条 |
| D | D1 阅读位置保持；D2 无「上次运行发生崩溃」提示；D3 日夜背景颜色切换正常 |
| E | 可选：对照参考版 io.legato.kazusa 的背景图片设置入口与显示效果（只记录不评判） |
| 清理 | 删除导入书籍/主题/测试图片，恢复改动过的设置；不清除应用数据、不卸载应用；无 commit/push |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- 构建前进程检查：无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行。
- .so 指纹校验：三 ABI `.meta` 的 `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（与任务书一致），未重编 Rust；构建日志 grep `cargo|rustc` = 0。
- 构建：`flutter build apk --debug` EXIT=0（Gradle 31.2s，APK 335,927,680 字节）。日志 `00_build_log.txt`。
- 安装：`adb install -r` Success；`dumpsys package io.legado.flutter_legado` → **versionCode=537 / versionName=2.0.536**。
- 启动：`am start -n io.legado.flutter_legado/io.legado.flutter.MainActivity` → topResumedActivity=MainActivity；书架空态正常（`03_initial_home_default.png`）；crash buffer 无被测应用记录（仅有系统 launcher 在 am 启动前的旧记录）。
- 基线快照：`02_baseline_prefs.xml` / `02_baseline_prefs.txt`（app_theme_mode=dark、reader_theme_current_id=builtin-preset-1、reader_theme_list=[]、reader_layout_is_night=true、DB books=0/book_sources=0/cached_chapters=0）。
- 素材：`/sdcard/Pictures/qa536_day_bg.png`（纯橙底+蓝块+绿带）、`qa536_night_bg.png`（青底+品红块+黄带）、`/sdcard/Download/qa_book_536.txt`（20 章，每章 6 段）。`01_install_and_smoke.txt`。

## 二、A 组 · 背景图片与透明度 —— **PASS**（A1-A7 全过；含观察项）

- 测试主题：自建「QA主题536」（新建时位于深色模式，初始背景 #FF000000、文字白 #FFFFFFFF；新主题本身未改文字色）。
- **A1 选择背景图片显示在文字下方 —— PASS**
  - 长按主题面板显示「背景图片」日/夜双卡（`06_A1_theme_panel.png`）；白天卡选 `qa536_day_bg.png`、夜间卡选 `qa536_night_bg.png` 后两卡显示预览图。
  - 落盘（prefs 实读）：`bgImage=reader_backgrounds/23d8c7b8…png`、`bgType=2`、`nightBgImage=reader_backgrounds/f574489b…png`、`bgTypeNight=2`、`bgAlpha=100`；应用自有目录 `files/reader_backgrounds/` 出现两文件（1123 / 1318 字节，与源文件一致）。
  - 阅读页夜间图（深色模式）与日间图（浅色模式）均显示在文字下方，文字清晰：`08_A2_reader_night_image_clean.png`、`09_A2_reader_day_image.png`。
- **A2 日/夜分别设置并随深浅模式切换 —— PASS**
  - 深色模式（app_theme_mode=dark）：阅读页显示夜间图（青底/品红块/黄带），`08_A2_reader_night_image_clean.png`。
  - 切浅色（设置→外观→浅色，prefs `app_theme_mode=light`）：同一主题显示日间图（橙底/蓝块/绿带），`09_A2_reader_day_image.png`。两态像素主色不同且对应各自 PNG。
  - 主题列表卡片也以背景图显示样张：`07_A1_theme_list_bg_preview.png`。
- **A3 背景透明度只作用于图片 —— PASS**
  - 面板「背景透明度」滑条 100→50（`10_A3_panel_alpha_before.png`、`11_A3_panel_alpha50.png`；prefs `bgAlpha=50`）。
  - 阅读页截图对比（`09_A2_reader_day_image.png` vs `12_A3_reader_alpha50.png`，PIL 像素采样）：
    - 图片底色 (255,152,0) → (128,76,0)（50% 叠加在黑色背景上，半透明生效）；
    - 文字纯白像素数两图完全一致（139,493），文字像素仍为 (255,255,255) —— 透明度只影响图片，文字不变。
- **A4 清除图片后回到背景颜色 —— PASS**
  - 面板点白天卡右上角清除钮：`bgImage=""`、`bgType=0`，并按参考版语义复位日间背景色为默认 `#FFEEEEEE`（prefs 实读；夜间图保留）；孤儿清理删除了日图片文件（`files/reader_backgrounds` 仅剩夜间图）。
  - 阅读页背景变为纯色 (238,238,238)=#EEEEEE，无图片（`14_A4_reader_day_cleared_bgcolor.png`）。
  - 观察（非缺陷）：主题初始文字色为白色（创建时位于深色预设），清图复位浅色默认背景后白字在 #EEEEEE 上对比度低；与参考版清图复位默认色语义一致，用户可自行改文字色。
- **A5 更换图片后章节边界翻页不报错、不闪退 —— PASS**
  - 更换：白天图由日图替换为夜间图 PNG（`bgImage` 变为 f574…，旧图被回收；`15_A5_replaced_image.png` 显示青/粉/黄图）。
  - 从第1章第2页连续翻到第5页并跨入第2章（1/5 10.0%，`16_A5_chapter2_boundary.png`），再向左返回第1章第5页（5/5 5.0%，`17_A5_back_to_chapter1_boundary.png`）；两次跨章均无报错、无闪退，背景图正确显示。
  - 期间 logcat（`logcat -c` 后）：`grep -iE "FATAL EXCEPTION|Unhandled Exception|FlutterError|Assertion failed|E/flutter"` 命中 0 条。
- **A6 导出再导入图片保留 —— PASS**
  - 恢复日/夜双图（bgImage 23d8…、nightBgImage f574…、bgAlpha=50）后点面板「导出」→ 存至 `/sdcard/Pictures/QA主题536.zip`（1416 字节）。本地解包核对：`config.json` + 两张图片裸文件（23d8….png / f574….png），JSON 中 bgImage/nightBgImage 为包内裸名、bgType/bgTypeNight=2、bgAlpha=50（`19_A6_zip_listing.txt`，包副本 `19_A6_exported_theme.zip`）。
  - 删除原主题（`files/reader_backgrounds/` 清空）→ 在另一主题面板点「导入」选该 zip → 导入成功，生成新 id 主题「QA主题536」；prefs 中日/夜图标识与 bgAlpha=50 均恢复，`files/reader_backgrounds/` 两个图片文件按原字节大小恢复（1123/1318）；主题列表卡片显示日间图预览（`18_A6_imported_theme_list.png`）。
  - 观察（低置信，未定向复测）：删除/重新导入主题过程中从主题页返回阅读页，曾见阅读页从第1章第5页回到第1章第1页（另见 OBS-536-01）。
- **A7 翻页流畅、内存无明显增长 —— PASS**
  - 应用导入主题后阅读页（浅色，日图，alpha 50），记录 `dumpsys meminfo io.legado.flutter_legado`（`20_A7_meminfo_before.txt`）。
  - 连续向右翻页 20 次（跨 4 章，到第5章第5页 20.0%），翻页响应及时、无卡顿感、无错误日志；再记录 meminfo（`21_A7_meminfo_after.txt`）。
  - 内存对比：TOTAL PSS 389,491 KB → 393,530 KB（+4,039 KB，约 +1.0%）；Native Heap 69,976 → 70,548 KB（+572 KB）；Java Heap 11,304 → 10,992 KB。无明显增长；未采集 FPS/掉帧指标（如实说明）。

## 三、B 组 · 状态栏图标 —— **B1 FAIL，B2 FAIL（部分通过），B3 PASS（含说明），B4 PASS**

> 详细像素采样、prefs、VM Service 只读诊断见 `55_B_statusbar_diag.txt`。测试主题 QA主题536（导入后 id theme-1798405292070182-2）落盘设置：`darkStatusIcon=false`（日间侧切过）、`darkStatusIconNight=true`（夜间侧切过）。

- **B1 面板切换「深色状态栏图标」后状态栏图标随之改变 —— FAIL（缺陷 DEF-536-01）**
  - 浅色模式：初始 day 侧 `darkStatusIcon=true` 时阅读页图标 (99,78,48)（深色，背景 (247,195,119)）；面板开关切换为 false（`23_B1_panel_darkicon_off.png`，prefs 落盘 false）并返回阅读页后，图标仍为 (99,78,48)（`24_B1_reader_light_icons.png`、`25_B1_reader_after_wait.png`）——未变化。
  - 深色模式：夜间侧 `darkStatusIconNight=false`（图标白色 (255,255,255)）→ 面板开为 true（`30/31_B1_night_panel_*.png`，prefs 落盘 true）→ 返回阅读页图标仍为 (255,255,255)（`32_B1_reader_dark_icons_in_dark_mode.png`）；新开阅读页仍为白（`35_B1_reader_reopened_dark_icon.png`）；force-stop 冷启动后打开阅读页仍为白（`36_B1_coldstart_reader_darkicon.png`、`43_clean_open_reader.png`）。
  - 诊断（只读，见 `55_B_statusbar_diag.txt`）：VM Service 读取 `SystemBarService.readerStatusBarIconDark.value = true`（_onOverrideChanged 监听已挂载）、`SystemBarState.loaded=true`、`OpaquePageRouteObserver.routeStack=['/','/','/reader']`；手工调用 `SystemChrome.setSystemUIOverlayStyle(dark)` 图标立即变深 (38,41,41)（`38_probe_after_invoke_dark_style.png`）；手工调用 `SystemBarBinder._apply()` 图标也立即变深（`40_probe_after_invoke_apply.png`）。按 HOME 再返回，图标变深 (48,72,69)（`44_B3_after_home_clean.png`）——说明原生通道此前已收到 `lightStatusBarIcons=true`。
  - 证据链指向：Dart 覆盖值、SystemBarBinder 与原生通道均正常，但正常阅读流程中设置的覆盖样式在路由切换动画期间被 Flutter `RenderView._updateSystemChrome` 根据过渡中出现的 AppBar `AnnotatedRegion<SystemUiOverlayStyle>`（跟随 app 全局主题）覆盖，动画结束后阅读页无 AppBar 标注层不再恢复（推测根因，未改源码验证）。
- **B2 目录页使用应用统一状态栏样式、返回阅读页恢复主题设置 —— FAIL（部分通过）**
  - 目录页统一：浅色模式 TOC 图标 (98,98,98) 深色（`26_B2_toc_screen.png`）；深色模式 TOC 背景 (16,20,24)、图标白色 (255,255,255)（`33_B2_toc_dark_mode.png`、`45_B2_toc_clean_dark.png`）——符合 app 统一状态栏样式。
  - 返回恢复：深色模式（夜间 `darkStatusIconNight=true`，应深色图标）从 TOC 返回阅读页后图标仍为白色 (255,255,255)（`34_B2_reader_after_toc_dark.png`、`46_B2_reader_after_toc_clean_dark.png`）；浅色模式（日间 `darkStatusIcon=false`，应浅色图标）返回后仍为深色 (99,78,48)（`27_B2_back_to_reader.png`、`28_B2_reader_clean_after_toc.png`）——未恢复阅读主题设置（与 DEF-536-01 同源）。
- **B3 按主屏幕键再回到应用，状态栏图标保持正确 —— PASS（含说明）**
  - 干净状态（深色模式、夜间图标 true）：按 HOME 前图标白色 (255,255,255)（`43_clean_open_reader.png`，本身错误，归 DEF-536-01）；HOME → am start 返回后图标 (48,72,69) 深色（`44_B3_after_home_clean.png`），与阅读主题设置一致；页面内容/页码保持（第4章第4页）。
  - 说明：返回后状态正确（MainActivity.onPostResume 用缓存的原生值重应用），但返回前后不一致本身属于 DEF-536-01 的表现。
- **B4 连续进出阅读页 5 次无崩溃与 Flutter 断言 —— PASS**
  - 清空 logcat 后执行 5 轮「菜单→退出阅读→书架点卡片重开」；结束后应用 pid 仍存活，停在阅读页（位置保持第4章第4页 4/5 20.0%，dump 一致），`logcat` grep `E/flutter|FATAL EXCEPTION|Assertion|deactivated|Looking up|Unhandled` 命中 0 条，crash buffer 无记录；未出现 2.0.535 退出时的 `Looking up a deactivated widget's ancestor` 断言。

## 四、C 组 · 「更多」弹层 —— **PASS**

- **C1 最后一项完整显示 —— PASS**
  - 阅读页→菜单→设置→「更多」页签打开全高弹层（`47_C_more_sheet_initial.png`）。连续上滑 4 次到最大滚动位后 dump：边缘点击阈值 [168,325][912,426]、页面边距 [120,510][960,936]、顶栏按钮 [120,972][960,1464]、**共用布局 [108,1620][972,1824]**（Switch clickable=true）——共用布局卡片完整显示，底部距屏幕 96px；再次上滑位置不变（`48_C1_more_sheet_maxscroll.png`）。
- **C2 弹层只有一个拖动条 —— PASS**
  - 初始与最大滚动位截图（`47_C_more_sheet_initial.png`、`48_C1_more_sheet_maxscroll.png`）：顶部标题上方仅一个居中拖动条，无第二个拖动条。

## 五、D 组 · 回归 —— **PASS**（附观察项）

详见 `56_C_D_evidence.txt`。
- **D1 阅读、翻页、切换章节、切换深浅模式时阅读位置不变 —— PASS**
  - 第4章第4页（4/5 20.0%，DB 3|第4章|4）→ 右点翻页至第5页（5/5 20.0%）；退出后 DB 3|第4章|4。
  - 切浅色（app_theme_mode=light）→ 重开书：仍 5/5 20.0%，DB 3|第4章|4（`50_D1_D3_reader_light_after_switch.png`）。
  - 目录切第6章：第6章 1/5 30.0%，DB 5|第6章|0（`51_D1_chapter6_light.png`）。
  - 切深色（app_theme_mode=dark）→ 重开书：仍第6章 1/3 30.0%（预设1 每章3页），DB 5|第6章|0（`53_D3_preset1_dark.png`）。
- **D2 没有「上次运行发生崩溃」提示 —— PASS**
  - 全程多次 force-stop → am start；最后一次清理后启动 dump 为书架空态、无崩溃/停止运行类提示（`54_cleanup_bookshelf_baseline.png`）；prefs `crash_last_crash=false`；crash buffer 无被测应用记录；启动后 logcat 无 Flutter 错误/断言。
- **D3 日间、夜间背景颜色切换正常（应用预设1） —— PASS**
  - 当前主题 builtin-preset-1：浅色阅读页主背景 (255,255,255)=#FFFFFF、文字主色 (0,0,0)=#000000（`52_D3_preset1_light.png`）；深色阅读页主背景 (0,0,0)=#000000、文字主色 (255,255,255)=#FFFFFF（`53_D3_preset1_dark.png`）。
- **OBS-536-01（观察项，非缺陷结论）**：A6 删除/重新导入主题后返回阅读页曾见页码从第1章第5页回到第1章第1页；后续 D1 的 4 条定向路径均保持位置，未能复现，如实记录为观察项。

## 六、E 组 · 参考版对照（可选） —— **未验证**

- 未执行：时间用于核心 A-D 项；且为避免触碰同机参考版 `io.legato.kazusa` 的阅读数据/阅读记录（任务要求不要改动它们的数据），未在其内操作阅读页。如实记为未验证（可选）。

## 七、缺陷汇总

### DEF-536-01 「深色状态栏图标」开关在设备上仍不生效（B1 FAIL、B2 返回恢复 FAIL，严重度：中）

- **现象**：阅读主题面板中「深色状态栏图标」开关两向切换均正确落盘（`darkStatusIcon` / `darkStatusIconNight` prefs 实读），但阅读页状态栏图标在两向均不变，始终跟随应用全局主题样式：浅色模式日间侧关（false）后仍深色；深色模式夜间侧开（true）后仍白色。冷启动/重开阅读页同样不生效。
- **复现步骤**：①阅读页→设置→阅读主题→长按自建主题打开面板；②切换「深色状态栏图标」；③返回阅读页观察状态栏时间/电量图标颜色（示例：深色模式下夜间图标设为开，预期深色图标，实际白色）。
- **期望**：开关切换后阅读页状态栏图标深浅随阅读主题设置改变；从目录等其他页面返回阅读页后恢复该设置。
- **实际**：图标保持应用统一主题样式（浅色模式深色图标、深色模式白色图标）。
- **定位线索/证据链**（`55_B_statusbar_diag.txt`）：
  - Dart 侧覆盖值已正确置位：`SystemBarService.readerStatusBarIconDark.value == true`，`SystemBarBinder._onOverrideChanged` 已在其监听列表；`SystemBarState.loaded=true`；路由栈 `['/','/','/reader']`。
  - 手动调用 `SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.dark)` 或 `SystemBarBinder._apply()` 后，状态栏图标立即变深（像素 (38,41,41)），证明 SystemChrome / 原生通道均可用且 `_apply` 能正确应用覆盖值。
  - 按 HOME 再返回，图标变深（(48,72,69)）：MainActivity.onPostResume 用其缓存的 `systemBarLightIcons=true` 重应用——说明阅读页打开时原生通道确实收到过 true。
  - 结论：正常流程中覆盖样式在路由过渡期间被 Flutter `RenderView._updateSystemChrome` 按过渡页面（下层书架/上层目录或主题页）的 AppBar `AnnotatedRegion<SystemUiOverlayStyle>`（应用全局主题样式）覆盖；过渡结束阅读页无自身 `AnnotatedRegion`，不再恢复。单测/界面测试仅断言 SystemChrome 调用序列且测试页无 AppBar，未覆盖该设备场景。
- **建议**：阅读页用自身 `AnnotatedRegion<SystemUiOverlayStyle>`（按阅读主题当前日/夜状态图标设置）声明覆盖，或在路由过渡结束时重新应用并在过渡期间保持（由主代理/开发侧评估修复方案）。

### 非缺陷观察项

- **OBS-536-01** 主题删除/导入后返回阅读页曾见页码回退（低置信，未复现，详见 D 组）。
- **OBS-536-02** A4 清图按参考版语义将日间背景复位为 `#EEEEEE`，若主题文字色为白色（深色预设来源）对比度低；功能符合参考版语义，仅记录 UI 观感。

## 八、清理记录 —— **完成**（`57_cleanup_and_baseline_recheck.txt`、`54_cleanup_bookshelf_baseline.png`）

- **应用内数据**：UI 删除主题 QA主题536（`reader_theme_list=[]`、`files/reader_backgrounds/` 清空）；UI 删除书籍 qa_book_536（books=0、book_sources=0、cached_chapters=0；该书的 chapters/readRecord 行已随删除/补删清除；cache/file_picker 本批目录删除）；未清除应用数据、未卸载应用。
- **设备存储**：删除 `/sdcard/Pictures/qa536_day_bg.png`、`qa536_night_bg.png`、`QA主题536.zip`、`/sdcard/Download/qa_book_536.txt`、`/sdcard/qa536_dump.xml`、`/data/local/tmp/qa_prefs_restored.xml`；复核无 qa536 残留。
- **设置恢复**：恢复 `reader_bg_use_custom=false`、`reader_custom_bg_color=4278190080`、`reader_adv_custom_text_color=4278190080`、`reader_layout_day_custom_text_color=4278190080`、`deleteBookOriginal=true`、`lastBackup=1798299231682`，补回 `reader_theme_current_id=builtin-preset-1`；其余基线键核对保持（app_theme_mode=dark、reader_layout_is_night=true、reader_theme_list=[] 等）。最终全量 XML 与基线对比唯一差异：`lastBackup` 被应用启动自动刷新为 1798407129375（应用管理键，启动自动写入；非用户设置）。`crash_last_crash=false`。
- **环境**：`adb forward --remove tcp:37395/tcp:2038`，`adb forward --list` 为空；flutter attach 已退出；应用保持安装并停留在书架空态基线（`54_cleanup_bookshelf_baseline.png`）。
- **DB 终态**：books=0、book_sources=0、cached_chapters=0、book_groups=5、rssSources=4、caches=3、chapters=8（2.0.535 历史行）、readRecord=2（历史行）——与本批验证前基线一致。

## 九、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建安装（debug 2.0.536/537，.so 指纹 b7562c04… 一致，未重编 Rust） | **PASS** |
| A | A1 选择背景图片显示在文字下方 | **PASS** |
| A | A2 日/夜分别设置并随深浅模式切换（含列表样张） | **PASS** |
| A | A3 透明度只影响图片、文字不变 | **PASS** |
| A | A4 清除图片后回到背景颜色 | **PASS** |
| A | A5 换图后章节边界翻页不报错、不闪退 | **PASS** |
| A | A6 导出再导入图片保留 | **PASS** |
| A | A7 翻页流畅与内存对比（+4.0MB/+1.0%） | **PASS** |
| B | B1 面板「深色状态栏图标」开关生效 | **FAIL**（DEF-536-01，中） |
| B | B2 目录页用统一样式、返回恢复阅读主题设置 | **FAIL**（统一通过；返回未恢复，DEF-536-01） |
| B | B3 按主屏幕键返回后图标正确 | **PASS**（返回后与主题一致；返回前错误归 DEF-536-01） |
| B | B4 连续进出阅读页 5 次无崩溃与断言异常 | **PASS** |
| C | C1 「更多」弹层最后一项完整显示 | **PASS** |
| C | C2 「更多」弹层只有一个拖动条 | **PASS** |
| D | D1 阅读/翻页/切章/切深浅模式阅读位置保持 | **PASS**（附 OBS-536-01 观察项） |
| D | D2 无「上次运行发生崩溃」提示 | **PASS** |
| D | D3 日/夜背景颜色切换正常 | **PASS** |
| E | 参考版背景图片入口对照（可选） | **未验证**（未执行，原因见六） |
| 清理 | 数据/设置/环境恢复并复核 | **完成** |

- **缺陷**：DEF-536-01「深色状态栏图标」开关在设备上不生效（中；B1、B2 返回恢复）。
- **观察项**：OBS-536-01（低置信观察）、OBS-536-02（A4 文字对比度观感，非缺陷）。
- **总体结论**：2.0.536 的背景图片、日/夜双图、背景透明度、清除、换图后章节边界翻页、主题导出导入、内存表现均验证通过；「更多」弹层最后一项完整可滚且单拖动条通过；退出阅读页状态栏断言修复有效（5 次进出无断言）；深浅模式切换背景颜色与阅读位置正常。但「深色状态栏图标」开关修复在 Android 实机仍**不生效**（B1 FAIL、从目录等页面返回未恢复 B2），建议修复 DEF-536-01 后复核 B1/B2。
- 本批**无 commit、无 push**；未修改应用源码与测试文件，未重编 Rust。
