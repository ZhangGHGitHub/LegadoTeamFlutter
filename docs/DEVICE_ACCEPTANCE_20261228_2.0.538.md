# 2.0.538 设备验证报告 —— 隐藏状态栏/隐藏导航栏回归缺陷 DEF-537-01 修复

- 验证日期：2026-12-28（UTC+8）
- 验证角色：QA 实机验收子代理（只做验证与取证，不修改应用源码与测试文件）
- 被测版本：`io.legado.flutter_legado` **2.0.538**（versionCode **539**），**debug 变体**
- 被测提交：仓库 HEAD `77ebfb7c38`（版本提交）；修复提交 `ebee2273bf`（fix(ui): 阅读页接管系统栏显示模式，修复隐藏状态栏和导航栏不生效）
- 本批改动（`git show ebee2273bf` 实读）：阅读页显示期间接管系统栏显示模式，全局同步只更新样式；阅读页被目录页等整页覆盖时暂停隐藏、返回恢复隐藏；退出阅读页后按应用设置恢复显示；浮层不重新应用隐藏设置；新增界面测试 9 个与单元测试。
- Rust .so 处置：按任务书**不重新编译 Rust**；三 ABI `liblegado_ffi.so.meta` `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（与任务书一致）；构建日志 grep `cargo|rustc` 0 次命中。
- 设备：MuMu 模拟器「Test测试」实例（index 1），SM-G9900（1080x1920，density 480），Android 15；端点现场探测：`MuMuManager.exe sh -v 1 -c "ip addr show"` → wlan0 `192.168.100.62/24`；`adb connect 192.168.100.62:5555`；`adb shell id` = uid=2000(shell)。
- 证据目录：`docs/evidence/batch_2.0.538_acceptance/`
- 状态：**完成**

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 不重编、指纹校验通过），确认设备版本 2.0.538/539 |
| H | H1 隐藏状态栏；H2 隐藏导航栏（含同时开启）；H3 隐藏期间切换图标/开关菜单/主题面板返回；H4 目录页显示系统栏与返回再隐藏（含动画观察）；H5 退出阅读页恢复；H6 HOME 返回现象；H7 关闭隐藏立即恢复与图标一致 |
| R | R1 切换图标开关/目录返回恢复/冷启动图标正确；R2 阅读位置不变 + 无崩溃提示；R3 连续进出 5 次无崩溃断言 |
| 清理 | 删除导入书籍/主题/测试图片，恢复改动过的设置（含隐藏状态栏、隐藏导航栏）；不清除应用数据、不卸载应用；无 commit/push |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。
详细证据见 `55_H_evidence.txt`、`56_R_evidence.txt`、`57_cleanup_and_baseline_recheck.txt`。

## 一、构建与安装 —— **PASS**

- 构建前进程检查：无 cargo.exe / rustc.exe / dart.exe / flutter_tester.exe 运行。
- .so 指纹校验：三 ABI `.meta` 的 `rustFingerprint` 一致 `b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`（与任务书一致），未重编 Rust；构建日志 grep `cargo|rustc` = 0。
- 构建：`flutter build apk --debug` EXIT=0（Gradle 13.7s，APK 335,926,524 字节）。日志 `00_build_log.txt`。
- 安装：`adb install -r` Success；`dumpsys package io.legado.flutter_legado` → **versionCode=539 / versionName=2.0.538**。
- 启动：`am start -n io.legado.flutter_legado/io.legado.flutter.MainActivity` → 书架空态正常；基线快照 `02_baseline_prefs.xml` / `02_baseline_prefs.txt`（app_theme_mode=dark、reader_theme_current_id=builtin-preset-1、reader_theme_list=[]、hideStatusBar=false、hideNavigationBar=false、DB books=0/book_sources=0/cached_chapters=0）。`01_install_and_smoke.txt`。
- 素材：`/sdcard/Pictures/qa538_day_bg.png`、`qa538_night_bg.png`、`/sdcard/Download/qa_book_538.txt`（20 章，每章 6 段）；导入书籍 qa_book_538 并新建自建主题「QA主题538」（日/夜背景图，bgAlpha=100；深色夜间 darkStatusIconNight 初始 false，H3 时设为 true）。

### 本机系统栏观测条件（重要）

- `qemu.hw.mainkeys=1`；`dumpsys window windows` 无 `NavigationBar` 窗口；`dumpsys window displays` 的 `InsetsState` 无 `navigationBars` source（只有 statusBars / mandatorySystemGestures(顶部 72) / tappableElement / ime）；截图中没有屏幕导航栏按键/手势条。**本机无法对导航栏做截图可见性对比**；导航栏显示/隐藏通过 `logcat` 的 `InsetsController: Setting requestedVisibleTypes` 位图验证（-9 全显示；-10 隐藏 statusBars；-11 隐藏 navigationBars；-12 同时隐藏 statusBars+navigationBars；位值 statusBars=1/navigationBars=2/ime=8）。
- 状态栏隐藏的验证同时使用：截图顶部像素采样、`dumpsys window displays` 的 `InsetsSource type=statusBars visible` 值、`SurfaceFlinger` 的 StatusBar 图层状态、logcat requestedVisibleTypes、以及阅读页内容 bound top 值（可见布局 top=144；隐藏布局 top=123，内容上移 21px）。

## 二、H 组 · 隐藏状态栏 / 隐藏导航栏 —— **H1-H5、H7 PASS（附 OBS-538-01）；H6 现象已记录（保持隐藏）**

- **H1 隐藏状态栏 —— PASS（附 OBS-538-01 截图残影说明）**
  - 开启「隐藏状态栏」后关闭菜单：`04_H1_hidden_statusbar.png`。系统侧确认隐藏：`dumpsys window displays` → `InsetsSource type=statusBars visible=false`；`SurfaceFlinger` → `Layer [72] StatusBar invisible reason=hidden by parent or layer flag, bounds={0,-72,...}, ty=-72`；logcat requestedVisibleTypes 从 -9 变为 -10；阅读页内容 bound top 从 144 变为 123（上移 21px）。
  - 截图像素：顶部时间/电量图标由纯白 (255,255,255) 变为半透明 (140,195,188)（约 55% 不透明度，顶部左侧非背景像素 1598→460），顶部仍可见淡淡的旧图标残影（见 OBS-538-01）。
  - 退出阅读页再进入后仍隐藏：`07_H1_after_reopen_reader.png`（Insets statusBars visible=false、layout top=123、requestedVisibleTypes -10）；`08_H1_wait_more.png` 与 07 字节完全相同（隐藏期间残影时钟停在 07:02 不刷新）；翻页后 `13_H2_after_page_turn_hidden.png` 仍 layout top=123、Insets false。
- **H2 隐藏导航栏 / 两项同时开启 —— PASS（系统请求层；本机无屏幕导航栏，视觉截图对比受限）**
  - 打开「隐藏导航栏」Switch（prefs hideNavigationBar=true、hideStatusBar=true、两开关 checked）并关闭菜单：logcat `07:06:25 InsetsController: Setting requestedVisibleTypes to -12 (was -9)`（statusBars 与 navigationBars 均请求隐藏）；`dumpsys` Insets statusBars visible=false；`12_H2_both_hidden.png` 布局 top=123；翻页正常（`13_H2_after_page_turn_hidden.png`）。
  - 本机无屏幕导航栏（见上），导航栏视觉隐藏/显示无法截图对比；上述 requestedVisibleTypes 位变化（-9 ↔ -12）为系统侧证据，如实标注限制。
- **H3 隐藏期间的其他操作（均保持隐藏） —— PASS**
  - 打开再关闭阅读菜单：`09_H3_menu_open_statusbar.png`（菜单展开时状态栏显示，图标 (255,255,255)，背景菜单遮罩 (76,94,92)，requestedVisibleTypes 回 -9）→ `10_H3_menu_closed_hidden.png`（关闭后 Insets statusBars visible=false、layout top=123、requestedVisibleTypes -10，残影 (140,195,188)）。
  - 切换「深色状态栏图标」开关并从主题面板返回：prefs `darkStatusIconNight=true`；经主题面板/设置/菜单逐层返回并关闭菜单后：`11_H3_icon_toggled_hidden.png`，Insets statusBars visible=false、layout top=123、requestedVisibleTypes -10，隐藏保持（顶部残影保持 (140,195,188)）。
  - 两项同时开启时，菜单开关与从目录页返回/关菜单后仍回到 requestedVisibleTypes -12，隐藏保持（见 H4）。
- **H4 目录页显示状态栏和导航栏、返回再隐藏 —— PASS**
  - 隐藏状态（两项均开）下从阅读页打开目录：`14_H4_toc_show_bars.png`，目录页背景 (16,20,24)、顶部时间/电量图标纯白 (255,255,255) 完整可见；logcat `07:08:30 requestedVisibleTypes -9 (was -11)`（statusBars+navigationBars 均请求显示）。
  - 返回阅读页：Back 键返回时 `15_H4_toc_back_t0.png`（目录）→ `15_H4_toc_back_t1/t2.png`（阅读页菜单展开态，图标深色 (30,38,37)，背景遮罩 (76,94,92)）；关闭菜单后 `16_H4_after_toc_menu_closed_hidden.png`：Insets statusBars visible=false、layout top=123，logcat `07:08:50 -11 → 07:09:05 -12`，隐藏恢复。
  - 目录选择第2章返回：`17_H4_toc_select_chapter_hidden.png`，第2章 1/5 10.0%，layout top=123，Insets false，logcat `07:09:30.551 -11 → 07:09:30.567 -12`。
  - 动画观察：按返回前后多帧截图（0/0.4/1.1/3.1s）未捕获到黑屏或白屏闪烁帧，未见明显跳动；状态栏从目录页可见切回阅读页隐藏，只有阅读页菜单在返回瞬间展开（状态栏短暂显示）随后关菜单隐藏，属正常过渡。未录制高帧率视频，仅据上述时序截图与 InsetsController 日志描述。
- **H5 退出阅读页恢复应用设置 —— PASS**
  - 隐藏状态（两项均开）下退出阅读页：`20_H5_after_exit_visible.png`、`21_H5_after_exit_both_visible.png`（详情页）与 `22_H5_bookshelf_restored.png`（书架页），顶部时间/电量图标恢复纯白 (255,255,255) 完整可见；Insets statusBars visible=true；内容 bound top=144；logcat `07:12:59 -12 → 07:13:13 -11（菜单）→ 07:13:19 -9`（退出后状态栏与导航栏均请求显示）。导航栏请求位恢复 -9（视觉受限同 H2）。
  - 另一次仅隐藏状态栏退出：`05_H5_after_exit_bookshelf.png`（详情页）、`06_H5_bookshelf_visible.png`（书架页）顶部图标均完整纯白。
- **H6 按主屏幕键再回到应用（记录实际现象） —— 已记录：保持隐藏**
  - 阅读页隐藏状态（两项均开）按 HOME → 等 2s → `am start` 返回应用：`18_H6_after_home_hidden.png` 与返回前 17 截图一致（顶部状态栏残影、layout top=123、Insets statusBars visible=false）；logcat 无 requestedVisibleTypes 回到 -9 的记录；状态栏/导航栏保持隐藏，未恢复显示。
- **H7 关闭隐藏后立即恢复显示、图标与主题一致 —— PASS**
  - 将「隐藏状态栏」「隐藏导航栏」两个 Switch 关掉（prefs 均 false、开关 unchecked）并关闭菜单：`19_H7_after_unhide_reader.png`，顶部时间/电量图标完整显示且颜色 (0,48,43) 深色（与夜间 darkStatusIconNight=true 主题设置一致；另一次独立验证同样为 (0,48,43)）；背景 (0,121,107)；Insets statusBars visible=true；layout top=144；logcat `07:11:14 requestedVisibleTypes -9 (was -11)`（全部显示，含 navigationBars 请求恢复）。

## 三、R 组 · 回归 —— **PASS**

- **R1 抽验 2.0.537 已通过三项 —— PASS**
  - 切换「深色状态栏图标」开关图标随之改变：`23_R1_visible_dark_icons.png`（true→(0,48,43) 深色）→ 切 false `24_R1_icon_toggle_off.png`（(255,255,255) 白色）→ 再切 true `25_R1_icon_toggle_on_again.png`（(0,48,43) 深色），prefs 两向落盘一致。
  - 目录页返回恢复：`26_R1_toc.png`（bg(16,20,24)、图标 (255,255,255) 应用统一深色样式）→ `27_R1_after_toc_reader.png`（返回阅读页后菜单展开态 bg(76,94,92)、图标 (30,38,37) 深色=主题设置恢复）。
  - 冷启动直接进入阅读页：force-stop → am start → 点书架卡片 → `28_R1_cold_reader.png`：第2章 1/5 10.0%，背景 (0,121,107)，图标 (0,48,43) 深色，与 darkStatusIconNight=true 一致。
- **R2 阅读位置保持 + 无「上次运行发生崩溃」提示 —— PASS**
  - 位置：翻页（第2章 1/5→2/5 10.0%）；目录切第5章（第5章 1/5 25.0%，DB 4|第5章|0）；退出→设置外观切浅色（app_theme_mode=light）→重开书仍第5章 1/5 25.0%，DB 4|第5章|0（`29_R2_light_reader_position.png`）。
  - 无崩溃提示：全程多次 force-stop/am start；清理后最终启动书架空态（`30_cleanup_bookshelf_baseline.png`），无崩溃/停止运行提示；prefs `crash_last_crash=false`；crash buffer 无被测应用记录；启动 logcat 无 Flutter 错误/断言。
- **R3 连续进出阅读页 5 次 —— PASS**
  - logcat -c 后执行 5 轮「菜单→退出阅读→书架点卡片重开」；结束后停在阅读页第5章 1/5 25.0%，进程 pid 存活；logcat grep `E/flutter|FATAL EXCEPTION|Assertion|deactivated|Looking up|Unhandled` 0 条；crash buffer 无被测应用记录。

## 四、缺陷与观察项

- **缺陷：未发现**（DEF-537-01 修复复验：状态栏/导航栏的隐藏请求、目录页暂停隐藏、返回再隐藏、退出恢复、HOME 保持、关闭隐藏立即恢复均按预期工作；R 组回归全部通过）。
- **OBS-538-01（观察项，截图残影）**：在状态栏隐藏状态（Android 系统侧确认 `InsetsSource statusBars visible=false`、`SurfaceFlinger` 中 `StatusBar` 图层 `invisible` 且 `bounds={0,-72,...}` 移出屏幕、内容布局上移 21px、logcat requestedVisibleTypes 排除 statusBars）下，`adb exec-out screencap` 截图顶部仍可见约 55% 不透明度的状态栏时间/电量残影（如 (140,195,188)，可见态为 (255,255,255)；隐藏期间残影时钟不刷新，菜单短暂展开后刷新）。该现象与系统层“已隐藏”状态不一致，疑与本机 SystemUI/模拟器截图合成表现有关，非应用请求状态异常；按任务要求如实记录，不纳入缺陷判定。建议如需以截图“完全无图标”作为验收标准，在真机或其他模拟器复核该显现。
- **未验证/受限项**：H2/H4/H5 的**屏幕导航栏**可见性截图对比未验证——本机 `qemu.hw.mainkeys=1`，无屏幕导航栏窗口/InsetsSource；已通过 logcat `requestedVisibleTypes` 的 navigationBars 位（-9 显示 / -12 隐藏）完成系统请求层验证。

## 五、清理记录 —— **完成**（`57_cleanup_and_baseline_recheck.txt`、`30_cleanup_bookshelf_baseline.png`）

- **应用内数据**：UI 应用内置预设1 → UI 删除自建主题「QA主题538」（`reader_theme_list=[]`、`files/reader_backgrounds/` 清空）；UI 删除书籍「qa_book_538」（books=0、book_sources=0、cached_chapters=0，该书 chapters/readRecord 行清除）；未清除应用数据、未卸载应用。
- **设备存储**：删除 `/sdcard/Pictures/qa538_day_bg.png`、`qa538_night_bg.png`、`/sdcard/Download/qa_book_538.txt`、`/sdcard/qa538_dump.xml`；复核无 qa538 残留。
- **设置恢复**：恢复 `app_theme_mode=dark`、`reader_layout_is_night=true`、`reader_adv_custom_text_color=4278190080`、`reader_layout_day_custom_text_color=4278190080`、`reader_bg_use_custom=false`，补回 `reader_theme_current_id=builtin-preset-1`；两个隐藏开关 `hideStatusBar=false`、`hideNavigationBar=false` 已确认。最终全量 prefs XML 与基线 `02_baseline_prefs.xml` 对比（含字符串文本值）**0 处差异**。诊断用 `policy_control` 已删除（恢复 null）。
- **环境**：无 adb forward；应用保持安装并停留在书架空态基线（`30_cleanup_bookshelf_baseline.png`）；Rust 未编译未改动。
- **DB 终态**：books=0、book_sources=0、cached_chapters=0、book_groups=5、rssSources=4、caches=3、chapters=8（历史遗留）、readRecord=2（历史遗留）——与验证前基线一致。

## 六、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建安装（debug 2.0.538/539，.so 指纹 b7562c04… 一致，未重编 Rust） | **PASS** |
| H | H1 隐藏状态栏（退出重进仍隐藏） | **PASS**（附 OBS-538-01 截图残影） |
| H | H2 隐藏导航栏 / 同时开启（系统请求层） | **PASS**（本机无屏幕导航栏，视觉对比受限） |
| H | H3 隐藏期间切图标/开关菜单/主题面板返回仍隐藏 | **PASS** |
| H | H4 目录页显示状态栏和导航栏、返回再隐藏（含动画观察） | **PASS**（导航栏视觉受限） |
| H | H5 退出阅读页恢复状态栏和导航栏 | **PASS**（导航栏视觉受限） |
| H | H6 HOME 返回现象 | **已记录：保持隐藏** |
| H | H7 关闭隐藏立即恢复、图标与主题一致 | **PASS** |
| R | R1 图标开关/目录返回/冷启动图标正确 | **PASS** |
| R | R2 阅读位置保持、无「上次运行发生崩溃」提示 | **PASS** |
| R | R3 连续进出阅读页 5 次无崩溃与 Flutter 断言 | **PASS** |
| 清理 | 数据/设置/环境恢复并复核（prefs 与基线 0 差异） | **完成** |

- **缺陷**：无（DEF-537-01 修复复验通过）。
- **观察项**：OBS-538-01（隐藏状态栏时截图顶部保留约 55% 不透明度的时间/电量残影；系统 Insets/SurfaceFlinger 已确认隐藏，按现象记录，不判定为应用缺陷）。
- **验证限制**：本机无屏幕导航栏，导航栏显示/隐藏仅完成系统请求位（requestedVisibleTypes）验证，未做截图可见性对比。
- **总体结论**：2.0.538 对 DEF-537-01 的修复在 SM-G9900 实机验证通过：阅读页隐藏状态栏/导航栏生效且在菜单/主题面板/目录页/退出/HOME/关闭开关各路径行为符合预期，R 组回归全部通过。
- 本批**无 commit、无 push**；未修改应用源码与测试文件，未重编 Rust。
