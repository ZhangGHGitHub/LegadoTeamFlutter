# 深色主题一比一对账台账（DARK THEME PARITY LEDGER）

> 建账日期：2026-09-19（台账编号 20260920） ｜ 规范：[SCREEN_1TO1_PARITY_SPEC_20260914.md](SCREEN_1TO1_PARITY_SPEC_20260914.md)（§一.3 配色/明暗主题纳入一比一）
> 屏清单与批次划分沿用 [SCREEN_1TO1_PARITY_LEDGER_20260914.md](SCREEN_1TO1_PARITY_LEDGER_20260914.md) 的 43 屏（批 1×16 + 批 2×10 + 批 3×11 + 批 4×6）。
> 口径：视觉一比一（2026-09-14 修订）——深色态以参考版（io.legato.kazusa）实机深色截图为准；实现层 Material Design 3。
> 本轮范围：台账建立 + 静态审计（不依赖参考截图的客观缺陷盘点）。**未改任何 UI 代码；未使用设备/模拟器（截图比对留第二批）。**
> 状态图例：⬜ 未开工 ｜ 🔄 审计/比对中 ｜ ✅ 闭环
> 分级定义：**客观问题**=深色下必然异常（与主题无关的固定浅色/固定深色）；**疑似问题**=深色下可能异常或观感存疑（依赖参考截图裁决）；**已登记例外**=有 parity 量化依据/功能语义的硬编码（注释锚点齐全，不改）。

---

## 一、深色参考素材盘点（结论：部分 → **优先 7 屏已补采 2026-09-20**）

**补采轮（2026-09-20，MuMu Test `192.168.1.19:5555`，参考版 `io.legato.kazusa`）**：优先 7 屏深色参考已采并入 `docs/parity_shots/ref_dark_20260920/`（8 图 + 8 dump + manifest.json）——01 深色切换凭证（背景 lum≈49）、3-4 外观（lum≈70）、3-5 主题（lum≈28）、1-8 详情（lum≈28）、1-10 阅读正文（lum=0）、1-11 阅读菜单（顶栏≈8/底栏≈24）、1-13 内容搜索（lum≈19）、2-8 书源编辑器 QR。每屏均过独有元素断言 + 像素 DARK 判定；失败屏未落盘、卡点如实登记（「黑白」主题卡在该构建点击不选中 → 改走「主题模式=深色」，标 done_partial）。**其余 36 屏深色参考仍缺**。
**本轮两个需裁决的发现**：① **2-8 形态差异**：kazusa 的二维码入口是**全屏扫描器**（标题+图库按钮+取景框），我方 `source_edit_screen_dialogs.part.dart` 为**嵌入式 QrPainter/QrImageView 对话框**——按「视觉基准=参考版」口径，我方形态是否需改为全屏扫描器待裁决；② **3-5 主题卡名称集合不一致**：kazusa 12 卡与内置 12 套仅少数同名（柠檬/八月/透明等），**不可按名称做 1:1 映射**；`ref_batch3/theme_colors_ref.json` 的 fail_all 应改判为「网格可达、颜色可采，但名称集合不一致」。

（历史）屏级深色实机截图此前仅 1 张：

| 类别 | 结论 | 证据 |
|---|---|---|
| 屏级深色实机截图（参考侧） | **仅 1 张** | `docs/parity_shots/ref_batch3/04_appearance_dark.png`（设置·外观页，灰度均值 36.2，0916 夜采）；唯一配对我方对照+差分：`docs/parity_shots/ours_2.0.266/04_appearance_dark.png`（均值 52.3，0914 台账 3-4 行已记） |
| 源码级暗色调色板 | **齐全（2 套）** | `app/src/main/assets/defaultData/themeConfig.json`：4 套主题中 2 套暗色——「黑白」套（primary #303030 / accent #E0E0E0 / bg #424242 / bottom #424242，`isNightTheme=true`，**暗色对齐锚点**）、「A屏黑」套（全 #000000 底 + 白字，OLED） |
| 参考配色量化文件 | **不含 dark scheme** | `docs/parity_shots/ref_batch3/theme_colors_ref.json` 属批 3 阶段 D（2026-09-16），`status="fail_all"`（参考版 12 内置主题卡网格不存在，rgb 全 null），仅浅色 12 卡量化 |
| 我方深色基线图 | 非参考侧，不计 | `docs/parity_shots/baseline_flutter/15_dark_mode.png` 属我方归档 |

**结论**：深色参考素材 = **部分**。屏级深色实机截图仅「设置·外观」1 屏（43 屏的 1/43），其余 42 屏深色参考须补采（外部输入，见 §五）；源码级 2 套暗色调色板可作为配色裁决依据先行使用。

> **2026-11-21 回销核实（R43）**：经全仓 `docs/**` 图片亮度扫描（PIL 灰度均值 <90 判深色）+ 逐屏目视核对，**42 个「❌待补采」屏中 11 屏已存在参考版深色实机证据、1 屏部分存在**，已在本表逐行改为「✅已补采 / 🔄部分已补采」并注明证据路径（1-1 / 1-3 / 1-8 / 1-10 / 1-11 / 1-13 / 2-1 / 2-3 / 2-8 / 3-1 / 3-5 共 11 屏全量；2-10 仅 Web 服务开启态）。这些证据此前散落在 `materials_1301/evidence/kz*.png`、`materials_1031b/*kz*.png`、`materials_1105/ref_kazusa_*.png`、`materials_1101d/ref_*.png` 与 `parity_shots/ref_dark_20260920|21/`，本台账此前未回销。**剩 30 屏仍为真待办**（详见 `docs/LEDGER_VERIFICATION_20261121.md`）。
>
> **2026-11-23 二次核实（R43 剩余 30 屏，扩大搜索面）**：本轮把检索面从 `docs/**` 扩到**仓库根级未入库临时目录**（`.tmp/`、`tmp_debug/`、`tmp_qa7a/` 等，上一轮未覆盖），并对 `docs/**` 全部 6702 张图片重跑同口径亮度扫描（另剔除 47 张纯黑占位图）。结果：**新增 1 屏全量回销（3-3 设置主页）+ 1 屏部分回销（1-6 搜索）**；其余 28 屏确认仍无参考版深色截图。详见 `docs/LEDGER_VERIFICATION_20261123.md`。**（该轮「28 屏」口径已被下条 2026-11-23 C 类改判更新为「24 屏真缺 + 4 屏 ⛔不适用」）**
>
> **2026-11-23 R43 A 类 19 屏 + 2-9 实机补采（本轮新增，真采非回销）**：用改造后的 `scripts/parity_capture_ref.py`（支持 `--display-id` / `--phys-id` / 冷启后重探 / dump 落点反证 / 三层截图闸门）在 MuMu 实例 0「Test2」（**实测端点 `192.168.100.63:5555`**，参考版 `io.legato.kazusa` 3.26.19）采到 **20 屏 / 21 帧**，全部落 `docs/parity_shots/ref_dark_20261123/`（`r43_<屏号>_<屏名>.png/.xml`）。深色基线走路径 B（`cmd uimode night yes`，采完还原 auto）。逐屏三层校验（>1024B / 1080×1920 / dump 根包 `io.legato.kazusa`）+ 灰度均值 <90 全部通过（lum 20.0–45.8）。**2-9 为采非空编辑器，经授权临时写入 `qa_tmp`(a→b) 一条规则，采完 `DELETE` 并复查 count=0，无残留**。台账对应行已由「❌待补采」改为「✅已补采」并注明路径与 logical/physical id。**剩余 8 屏仍为 ❌**，但均为 B 类（1-12/1-15/1-16/2-4，需交互探索或前置数据）或 C 类（3-7/3-10/3-11/4-6，参考版无此入口应改判），不属本轮 A 类范围（**C 类 4 屏已于同日按下方改判条处理**）。详见该目录 `README.md` §九。
>
> **2026-11-23 证据归档（补上一段的持久化缺口）**：3-3 的参考版深色证据已从 `.tmp/` **复制归档**到 `docs/parity_shots/ref_dark_20261123/`（`b3_kazusa_settings.png`，lum 28.1），并附同批 31 张参考版帧（深色 6 / 浅色对照 16 / 裁剪 8 / 09-14 首页溢出 1）+ 7 份 `package="io.legato.kazusa"` 的 uiautomator dump 作归属旁证，说明见该目录 `README.md`。**3-3 由此从「✅（证据未入库）」升级为持久化闭环。** `.tmp/` 原件未删（复制非移动），仍被 `.gitignore:89` 忽略。
>
> **2026-11-23 C 类 4 屏改判（口径修正，非补采动作）**：经 R43 评估三重印证，**3-7 字体 / 3-10 定时任务 / 3-11 高亮标注列表 / 4-6 超低频深页**四屏**参考版根本不存在对应入口**，本表已由「❌待补采」改为「**⛔ 参考版无此入口**」（图例见 §四首行）。三重印证：① 0914 台账已定案（`SCREEN_1TO1_PARITY_LEDGER_20260914.md:66/69/70/81` 与 `:268/269`）；② APK 二进制零命中（`resources.arsc` 3.39MB + 4 个 dex 26.4MB 搜「定时任务」「高亮标注」均零命中）；③ R43 实测参考版「我的」页全量枚举仅 7 项（设置/书签/阅读记录/缓存管理/文件管理/关于/退出），无定时任务/高亮标注入口。**真缺计数由 28 → 24 屏**；剩余 24 屏中 A 类 19 屏已于 `ref_dark_20261123/` 采到，**真实待办仅剩 B 类 4 屏**（1-12/1-15/1-16/2-4，需交互探索或前置数据）。改判依据详见 `R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3 与 §十一。

## 二、我方深色实现现状（摸底结论：机制齐全）

| 维度 | 现状 | 证据 |
|---|---|---|
| MaterialApp 级 darkTheme | **存在**，与 theme 对称构建 | `lib/app.dart:242`（darkTheme 构建，含壁纸透明 Scaffold 分支）/ `app.dart:271`（`darkTheme: darkTheme` 挂载） |
| 主题切换机制 | **三态齐全且持久化**：system（默认）/ light / dark，`ThemeMode` 驱动 `MaterialApp.themeMode` 全局实时切换 | `lib/src/providers/theme/theme_notifier.dart`（`setThemeMode` 持久化；`toggleDayNight` 写明确 light/dark，对齐原版 "1"日/"2"夜）；`theme_state.dart`（`@Default(ThemeMode.system)`） |
| 暗色 ColorScheme 来源（三源叠加） | ① **md3DarkScheme**：13 套调色板**全部含完整暗色半套**（逐 role 47 个 M3 tonal role，与亮色对称，逐一核对无误；生成器 `tool/gen_md3_colors.py` 维护，来源 HapeLee 参考仓库 values-night/colors.xml）② **自定义 Night 四色**（primary/accent/background/bottomBackground 非 null 时按「自定义>内置」覆盖）③ **参数化引擎/壁纸取色**（`buildParameterizedRoles(..., amoledDark)` / `DynamicColorBuilder` dark 取 `darkDynamic?.primary/tertiary`） | `lib/src/theme/md3_colors.dart`（13 套 dark 半套；`md3DarkScheme` line 1579 起）；`lib/src/theme/app_theme.dart`（`AppTheme.palette(brightness, ...)` brightness==dark 走 `md3DarkScheme`；`_onColor` 按 `estimateBrightnessForColor` 动态算前景） |
| 暗色对齐锚点 | 参考版「黑白」套：primary #303030 / accent #E0E0E0 / background #424242 / bottom #424242；我方 def 暗色锚点 surface 0xFF424242 / onSurface 0xFFEDE6E4 与之对应（0914 台账阶段 D 2.0.270 已闭环 def 套） | `themeConfig.json`（isNightTheme=true）；`md3_colors.dart` def dark（line 1452-1500） |
| 遗留 iOS 槽位体系 | **基本孤儿化**：`app_colors.dart` 97 处 Color(0x) 全为槽位定义（light*/dark* 成对），外部引用仅 1 处且合法（`settings_screen.dart:168-170` `AppColors.iosGreenDark/Light` 按 `theme.brightness` 分支）；`lightColorScheme`/`darkColorScheme` 两个 const ColorScheme **零引用** | `lib/src/theme/app_colors.dart`；全库 grep `AppColors.` 仅 11 行（10 行是同名扩展 `AppColorsExt`，与槽位体系无关） |
| 其他 ThemeData 构造 | `lib/main.dart:124` `theme: ThemeData.dark()` 为 **Rust 引擎初始化失败错误页**（非主应用主题，非 43 屏），合理保留 | `lib/main.dart:124` |

**结论**：主题切换/暗色 ColorScheme/调色板暗色覆盖三层机制齐全且干净，**43 屏主路径无「漏建 darkTheme」类结构性缺口**；问题集中在屏幕级硬编码色（见 §三）。

## 三、静态审计结果（flutter_legado/lib 全量 grep + 逐条定性）

扫描模式：`Colors.white/black 直赋`、`Color(0x...) 硬编码`、`Color.fromARGB/fromRGBO`、`ColorScheme.light()/dark()` 写死构造、`Brightness.light/dark` 写死、硬编码色 `.withOpacity/.withValues` 叠加、`ThemeData.light()/dark()`。

- `Color.fromARGB/fromRGBO`：**0 处**
- `ColorScheme.light()/ColorScheme.dark()` 写死：**0 处**（app_colors.dart 用 `ColorScheme(...)` 直接构造，属孤儿槽位体系）
- `Brightness.light/dark`：全部为**主题构建合法位**（md3_colors/app_theme/app.dart/app_colors）或 **运行时分支**（`Theme.of(context).brightness == Brightness.dark` / `estimateBrightnessForColor`），无写死
- 硬编码色 withOpacity/withValues 叠加：仅 2 处（见下 §三.C 疑似 + §三.E 合法）

### A. 客观问题（深色下必然异常）

| # | 位置 | 屏 | 描述 | 分级 |
|---|---|---|---|---|
| A1 | `lib/src/widgets/manga/manga_config_sheet.dart:103/114/127/324/369/387/402/427/432` + `:379` | 漫画/漫剧设置弹层（**不在 43 屏清单，漫画体系单独登记**） | 整张 sheet 固定 iOS 浅色调色板：分组背景 #F2F2F7、卡片 `Colors.white`、主字 #1C1C1E、次字 #8E8E93、分割线 #E5E5EA、选中底 #C7C7CC——深色下必然「白卡+浅底+深字」观感全异 | 客观（P1，方案=scheme 化，无需参考截图） |

**43 屏主路径内：无客观必然异常。** 43 屏内全部硬编码点均为已登记例外（§三.B）、疑似（§三.C）或自成深色体系/功能色（§三.D/E）。

### B. 已登记例外（有 parity 量化依据或功能语义，注释锚点齐全——本轮不改，深色形态待参考截图裁决）

| # | 位置 | 屏 | 描述 | 深色裁决依赖 |
|---|---|---|---|---|
| B1 | `lib/src/screens/book_info_screen.dart:147-148` | 1-8 书籍详情 | 「阅读」FAB 绿底 #AFF2C4 / 深绿字 #0B5130（PARITY C1 D3，ref 08 量化 (175,242,196)/(11,81,48)） | ref 08 深色态（补采后裁决保持/改调） |
| B2 | `lib/src/screens/book_info_screen_builders.part.dart:1008` | 1-8 书籍详情 | 状态词「已读/未读」绿色 #4CAF50（ref 08 状态词绿调，台账 0917 反馈批七 H4） | 同 B1 |
| B3 | `lib/src/screens/search_content_screen.dart:607`（+`:637` 选中白字） | 1-13 全文搜索 | 「仅本书」胶囊 #526070 深色实底+白字（ref 13 量化 (82,96,112)；该色本身偏深，深色态大概率保持） | ref 13 深色态确认 |
| B4 | `lib/src/screens/source_edit_screen_dialogs.part.dart:91-93`（QrPainter 黑/白）+ `:136`（QrImageView 白底） | 2-8 书源编辑器 | 二维码黑白 + 白底=扫码语义（UI_MD3_ALIGNMENT_PLAN B10 例外，注释锚点齐全） | 扫码白底惯例上应保留；仅需参考侧确认对话框形态 |

### C. 疑似问题（深色下可能异常/观感存疑）

| # | 位置 | 屏 | 描述 | 处理建议 |
|---|---|---|---|---|
| C1 | `lib/src/screens/replace_rules_screen.dart:101` | 2-9 替换净化编辑器 | 搜索框 `fillColor: Colors.white.withValues(alpha: 0.2)`：亮色下白 0.2 近隐形、深色下呈灰白填充，两态行为不一致，未走 scheme | 无需截图即可修：改 `colorScheme.surfaceContainerHighest`（Batch A） |
| C2 | `lib/src/screens/reader_screen.dart:511-517` | 1-10 阅读器正文 | 「全局页 X/Y」徽标 `Colors.black54` 底 + `Colors.white` 字：纯黑预设背景下徽标底近隐形、仅剩悬浮白字 | 无需截图可修（`surfaceContainerHighest`+`onSurface`）；或对照参考阅读器深色态裁决（Batch A 候选） |
| C3 | `lib/src/widgets/paragraph_layout_engine.dart:176-177` | 1-10 关联 | `ParagraphConfig` 默认 `backgroundColor=Colors.white` / `textColor=Colors.black`——调用方（`reader_page_view.dart:533`）恒以 state 派生色覆写，**死默认值**（代码异味，无功能影响） | 低优：删除默认参数或改 `Colors.transparent`（Batch A 顺手项） |
| C4 | `lib/src/screens/settings_screen.dart:168-170` | 3-3 设置主页 | 引用孤儿 iOS 槽位 `AppColors.iosGreenDark/Light`（按 `theme.brightness` 分支，视觉无异常，属槽位体系清理项） | 改 `colorScheme`（Batch A 顺手项，随 app_colors.dart 孤儿化清理） |

### D. 自成深色/黑底体系（非异常，不在 43 屏，单独登记不改）

| 位置 | 说明 |
|---|---|
| `lib/src/screens/reader_comic_screen.dart`（23 处 Color(0x) + 9 处 Colors.white/black：#1A1A1A 底/#2A2A2A 控件/#444444/#666666/#888888 字等） | 漫画阅读器自成黑底白控件体系（漫画恒黑底，对齐原版行为），深色下无异常 |
| `lib/src/screens/video_screen.dart`（7 处：Colors.black 底/白控件） | 视频页黑底体系，同上 |
| `lib/src/widgets/page_flip_widget.dart:537-713`（8 处）/ `widgets/reader/turn/painters/simulation_curl_painter.dart:11-32`（4 处）/ `widgets/reader/turn/painters/cover_page_painter.dart:134` | 翻页/卷曲阴影渐变色（功能装饰，不随主题） |
| `lib/src/providers/reader/reader_state.dart:72-76/172` + `widgets/reader/reader_settings_sheet.dart:78-93`（16 色） | 阅读器背景色板（白/护眼/深灰/黑等预设+自定义亮度分支），功能性配色，合法 |
| `lib/src/widgets/reader/text_selection_panel.dart:31-35` | 正文长按高亮色板（琥珀/绿/蓝/粉/橙，用户可选功能色），合法 |
| `lib/src/services/rust_api.dart:202-203` | 阅读配置注入 Rust 的背景色 hex（`isDark ? #1A1A1A : #FFFFFF` 分支），合法 |

### E. 合法位（核对无误，不动）

- `routes.dart:450`（modal barrier black54）/ `reader_settings_sheet.dart:880`（black54 scrim）/ `swipe_action.dart:113/118`（彩色滑动动作底白图标）/ `source_debug_screen.dart:293`（tonal chip 白 on 色，注释齐全）/ `bookshelf_screen.dart:421`（0x14 中性薄覆盖）/ `book_info_screen_builders.part.dart:818-819`（卡阴影半透明）/ `system_bar_service.dart:25/35-45/61-66`（状态/导航栏半透明黑）
- `app_theme.dart:199`（`_onColor` 返回白，合法）/ `app_navigation_bars.dart:176`（`Colors.black.withValues(alpha: isDark ? 0.2 : 0.1)` 已分支）/ `review_column.dart:31`、`reader_bottom_bar.dart:246-265`、`welcome_screen.dart:184`、`reader_screen.dart:97/164`、`theme_colors_notifier.dart:61`、`theme_config_screen.dart:1127`（均为运行时 brightness 分支/校验）
- `main.dart:124`（Rust 失败错误页 `ThemeData.dark()`，非主主题、非 43 屏）

## 四、43 屏 × 深色对账表

> 「深色参考素材」列：✅=已有参考侧深色实机截图；❌=待补采（外部输入）；⛔=参考版无此入口（不适用，非补采欠账，2026-11-23 C 类改判）。
> 静态审计发现/客观问题/疑似问题：填「—」=该屏无命中。优先级：P0 客观异常 > P1 有疑似项的核心屏 > P2 有已登记例外/疑似的次核心屏 > P3 仅待深色截图比对的常规屏。批次=修复批次（A=无需参考截图 / B=须对照参考截图）。

### 第 1 批：高频核心（16 屏）

| # | 屏 | 深色参考素材 | 静态审计发现 | 客观问题 | 疑似问题 | 优先级 | 批次 |
|---|---|---|---|---|---|---|---|
| 1-1 | 底部导航（五页签） | ✅已补采（2026-11-21 核实）：`materials_1301/evidence/kz1_home.png`（书架深色，五页签底栏完整）+ `kz9_longpress.png`（我的页深色，选中态高亮） | —（`navigation/app_navigation_bars.dart:262/274` isDark 分支合法；台账原引 `:164/176` 为旧行号，2026-11-21 实测已漂移） | — | — | P3 | B |
| 1-2 | 首页页签 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-2_home_tab.png` + `.xml`（1080×1920，lum 37.5；最近阅读/累计阅读 2 本/阅读时长 8.3 小时/今日阅读目标环） | — | — | — | P3 | B |
| 1-3 | 书架（含空态） | ✅已补采（2026-11-21 核实）：`materials_1301/evidence/kz1_home.png`（深色书架·四分组 tab·两书网格）+ `materials_1101d/ref_00_launch.png`（深色书架·顶栏圆底搜索/⋮·四分组 tab） | —（`bookshelf_screen.dart:421` 中性薄覆盖合法） | — | — | P3 | B |
| 1-4 | 书架溢出菜单 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-4_shelf_overflow.png` + `.xml`（lum 45.8；远程书籍/添加本地/更新目录/布局设置/分组管理/添加网址/选择模式/书架管理/导出书单/导入书单/日志 11 项全枚举） | — | — | — | P3 | B |
| 1-5 | 书架批量多选态 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-5_shelf_select_mode.png` + `.xml`（lum 38.1；「已选0本 · 共3本」+ 顶栏批量操作钮） | — | — | — | P3 | B |
| 1-6 | 搜索 | 🔄部分已补采（2026-11-23 二次核实）：`parity_shots/ref_dark_20260921/07_ref_transparent_dark_search_graybg.png` + `.xml`（720×1280；dump 实测 `package=io.legato.kazusa`，文本「搜索 / 搜索书名、作者 / 搜索历史 / 没有内容哦」= 搜索页空态）；**限定**：该帧为「透明主题 + 注入 128 灰测试背景」的 sCL 诊断帧（`RECAPTURE_20260921.md` §2），页面底色非自然深色底，**仅可用于深色文字/图标角色核对，不可作整屏深色基线**；`06_ref_transparent_dark_search.png` 为同屏白底对照（lum 255），亦非深色整屏  **2026-12-25 我方 2.0.519 自然深色整屏基线**：`ours_2.0.519/06_search_dark.png` + `.xml`（lum 62.6，bg #101418，历史卡 rgb(89,89,89)，与浅色结构同构；**非**透明主题诊断帧）→ 取代此前仅有的诊断帧，**本屏深色参考/我方均齐**。 | — | — | 输入盒/hint/返回图标深色角色已有实测锚点 | P3 | B |
| 1-7 | 搜索结果页 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-7_search_results.png` + `.xml`（lum 33.8；「结果 175 · 进度 27/60」+ 结果项 + 封面） | — | — | — | P3 | B |
| 1-8 | 书籍详情 | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/08_book_info.png` + `.xml`（背景 lum≈27.6） | `book_info_screen.dart:147-148`（B1）；`book_info_screen_builders.part.dart:1008`（B2）；`builders:818-819` 阴影合法 | —（B1/B2 为已登记例外，非客观异常） | 绿 FAB/状态词绿深色形态存疑 | P2 | B（依赖 ref 08 深色） |
| 1-9 | 目录页 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-9_toc.png` + `.xml`（lum 34.3；信息/目录/书签/笔记 四页签 + 章节列表 + 字数胶囊 2990字） | — | — | — | P3 | B |
| 1-10 | 阅读器正文 | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/10_reader.png` + `.xml`（正文均值 (0,0,0)、浅字 max 173，非空白）  **2026-12-25 深色复验（2.0.519）**：`ours_2.0.519/10_reader_dark.png` + `.xml`。 | `reader_screen.dart:511-517`（C2）；`paragraph_layout_engine.dart:176-177`（C3 死默认）；`reader_page_view.dart:784-785` 亮度自适应合法 | — | C2 纯黑底徽标近隐形 | P2 | A（C2/C3 可无截图修；C2 亦可留 B 对照） |
| 1-11 | 阅读器菜单 | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/11_reader_menu.png` + `.xml`；另 `materials_1031b/34_kz_menu.png`（阅读器菜单态：顶部五圆钮 + 底栏五键）、`35_kz_readcfg1.png`（阅读界面 Sheet）、`36~39_kz_more_tab*.png`（更多 tab 四帧）——`DEVICE_ACCEPTANCE_20261031_BATCH1A.md` §7.1 明载 35~39 为参考版基准  **2026-12-25 深色复验（2.0.519）**：`ours_2.0.519/11_reader_menu_dark.png` + `.xml`。 | `reader_settings_sheet.dart:880` black54 合法 | — | — | P3 | B |
| 1-12 | 正文长按菜单 | ✅已补采（2026-11-24）：`parity_shots/r43_b_class_20261124/1-12_long_press_menu.png` + `.xml`（1080×1920，lum 32.2，dump 根包 `io.legato.kazusa`，11 节点；浮条 7 项：复制/分享/浏览器/朗读/书签/笔记/齿轮；选中区灰块 + 上下蓝色圆点手柄） | `text_selection_panel.dart:31-35` 高亮色板合法 | — | — | P3 | B |

| 1-13 | 全文搜索 | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/13_search_content.png` + `.xml`（背景 lum≈18.8） | `search_content_screen.dart:607/637`（B3，ref 13 量化） | — | 胶囊深色形态存疑（色本身偏深，大概率保持） | P2 | B（依赖 ref 13 深色） |
| 1-14 | 目录·书签页签 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_1-14_toc_bookmark.png` + `.xml`（lum 31.1；书签页签选中 + `暂无书签` 空态 + 页签行） | — | — | — | P3 | B |
| 1-15 | 章节跳转 | ✅已补采（2026-11-28）：`parity_shots/r43_b_class_20261124/1-15_chapter_jump_dark.png` + `.xml`（1080×1920，lum 37.9，dump 根包 `io.legato.kazusa`，93 节点；全屏目录 + 右下 FAB 展开四胶囊：定位至当前阅读/移至顶部/移至底部/一键缓存） | — | — | — | P3 | B |

| 1-16 | 自动翻页 | ✅已补采（2026-11-28）：`parity_shots/r43_b_class_20261124/1-16_auto_flip_dark.png` + `.xml`（1080×1920，lum 32.1，dump 根包 `io.legato.kazusa`，61 节点；阅读器菜单内「自动翻页速度 10s」+ 滑杆（− 10 +）+ 目录/停止/设置；运行态已反证：间隔取帧页码 7/15→8/15、11/15→12/15） | — | — | — | P3 | B |


### 第 2 批：发现与源管理（10 屏）

| # | 屏 | 深色参考素材 | 静态审计发现 | 客观问题 | 疑似问题 | 优先级 | 批次 |
|---|---|---|---|---|---|---|---|
| 2-1 | 发现（分组 chips） | ✅已补采（2026-11-21 核实）：`materials_1301/evidence/kz6_settings_night.png`（发现页深色·五源列表 + 分组 chips 两行；同内容另见 `kz5_reader_settings.png`/`kz7_settings_other.png`/`kz8_other_tab.png`，见执行记录的证据完整性告警） | — | — | — | P3 | B |
| 2-2 | 发现溢出菜单 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_2-2_discover_overflow.png` + `.xml`（lum 30.8；全部/出版书源/代理书源/聚合书源/快速书源/漫画书源/轻文书源/特殊书源/通常书源/同人书源/图片书源 11 项全枚举） | — | — | — | P3 | B |
| 2-3 | 发现源二级页（chips） | ✅已补采（2026-11-21 核实）：`materials_1301/evidence/kz8b.png`（霹雳书屋展开态·3 列 chips 两行：全部小说/男频/女频/电子图书/无CP/纯爱，深色） | — | — | — | P3 | B |
| 2-4 | 发现源二级页（下拉） | ✅已补采（2026-11-28）：`parity_shots/r43_b_class_20261124/2-4_discover_dropdown_dark.png`（114 节点） + `2-4_dropdown_options_dark.png`（下拉展开，15 节点） + `2-4_pre_open_dark.png`（同屏 chips 对照，107 节点）；源=听小说APP，三个整行宽 `⌃⌄`（频道 男频/类别 分类/排序 热播，各 w=984），与同屏 chips（w≈312 三列方块）形成对照；lum 32-36（2026-11-21 核实：`kz8b.png` 为 chips 型源展开态，非下拉选择器型源；参考侧仍未采到下拉型源深色态） | — | — | — | P3 | B |

| 2-5 | 发现分类书单 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_2-5_discover_category.png` + `.xml`（lum 33.5；「玄幻」分类书单：书名/作者·最新章/简介/玄幻·连载 标签，5 条完整条目） | — | — | — | P3 | B |
| 2-6 | 换源/书源 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_2-6_change_source.png` + `.xml`（lum 32.5；「换源」标题 + 筛选框 + 候选源列表：77读书/无极书院/蚂蚁阅读/笔趣阁，各含作者·最新章） | — | — | — | P3 | B |
| 2-7 | 书源管理 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_2-7_book_source_manage.png` + `.xml`（lum 33.1；「书源 / 全部」+ 源列表：绿色小说/七猫小说·API/半夏小说/52书库/得奇小说网/77读书，各含分组标签 + 启用开关 + 编辑 + 菜单） | — | — | — | P3 | B |
| 2-8 | 书源编辑器 | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/09_source_editor_qr_dialog.png` + `.xml`（顶栏 lum≈18.8；参考=全屏扫描器形态） | `source_edit_screen_dialogs.part.dart:91-93/136`（B4，B10 扫码语义例外） | — | QR 对话框深色形态（白底惯例保留） | P2 | B（B4 例外仅需形态确认） |
| 2-9 | 替换净化编辑器 | ✅已补采（2026-11-23 R43 补采，**含临时规则写入/清除记录**）：编辑器 `parity_shots/ref_dark_20261123/r43_2-9_replace_rule_editor.png` + `.xml`（lum 42.5；规则名称/分组/匹配规则/替换为/标题·内容/使用正则表达式/特定范围/排除范围）；列表页 `r43_2-9_replace_rule.png` + `.xml`（lum 22.2）。为采到非空编辑器，经 root sqlite3 临时写入 `qa_tmp`(a→b) 一条规则，采完立即 `DELETE FROM replace_rules WHERE name='qa_tmp'`，复查 count=0 | `replace_rules_screen.dart:101`（C1） | — | C1 白 0.2 填充两态不一致（参考侧实测搜索框为中性 surface 容器，未见纯白叠加） | P2 | A |
| 2-10 | RSS 源二级页/Web 服务 | 🔄部分已补采（2026-11-21 核实）：Web 服务开启态 ✅ `materials_1105/ref_kazusa_running.png`（深色，开关开 + 地址 `http://192.168.100.62:1122` + 复制/浏览器两钮）；RSS 源二级页深色态 ❌仍缺（参考侧订阅无源不可达，与 0914 台账 2-10 同口径）  **2026-12-25 我方 2.0.519 深色**：`ours_2.0.519/12_web_service_dark.png` + `.xml`（我的页自然深色、Web 服务卡开关关闭态，bg #101418，卡 #1D2024，lum 37.7）——仍非开启展开态/RSS 二级页，部分状态。 | — | — | — | P3 | B |

### 第 3 批：我的与设置（11 屏）

| # | 屏 | 深色参考素材 | 静态审计发现 | 客观问题 | 疑似问题 | 优先级 | 批次 |
|---|---|---|---|---|---|---|---|
| 3-1 | 我的 | ✅已补采（2026-11-21 核实）：`materials_1105/ref_kazusa_my_top.png`（停止态）、`ref_kazusa_my_stopped.png`、`ref_kazusa_running.png`（运行态，含地址 `http://192.168.100.62:1122` + 复制/浏览器两钮）；另 `materials_1301/evidence/kz9_longpress.png`（深色我的页，选中态高亮） | — | — | — | P3 | B |
| 3-2 | 阅读记录 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_3-2_read_record.png` + `.xml`（lum 35.4；累计阅读成就 已读 2 本书/共阅读 8小时18分钟 + 按日期分组的记录行） | — | — | — | P3 | B |
| 3-3 | 设置主页 | ✅已补采（2026-11-23 二次核实，**证据已归档入库**）：`docs/parity_shots/ref_dark_20261123/b3_kazusa_settings.png`（1080×1920，lum 28.1，参考版深色「设置」主页：外观/高级/阅读界面/封面设置/下载与缓存/备份与恢复/AI 设置/翻译设置 八项纯文字行 + 右 chevron，**无图标无副题**；底色实测 `rgb(21,19,11)` 页面 / `rgb(30,27,19)` 卡片行）；同批我方对照 `.tmp/b3_ours_settings.png`（浅色，带图标+副题）可作配对差分（我方帧未归档，仅存 `.tmp/`）。归档说明与屏号映射见 `docs/parity_shots/ref_dark_20261123/README.md`（含归属旁证 `attribution_20260916_settings_home_ui_set2.xml`，`package="io.legato.kazusa"` 且八项文本逐项吻合） | `settings_screen.dart:168-170`（C4，孤儿槽位引用） | — | C4 槽位体系清理（视觉无异常） | P3 | A（顺手项） |
| 3-4 | 设置·外观 | ✅ **ref_batch3/04_appearance_dark.png**（唯一屏级深色参考）；追加（2026-11-21）：`materials_1101d/ref_00_launch.png`/`ref_01_eye_group.png`/`ref_02_eye_enabled.png`/`ref_03_color_temp_dialog.png`/`ref_eye_i0\|i50\|i100.png`（外观页深色 + 护眼 0/50/100 强度 + 色温弹窗）；`parity_shots/ref_dark_20260921/04_appearance_clean_dark*.png`（默认动态取色深色干净基线）。**2026-12-25 深色复验（2.0.519）**：`ours_2.0.519/04_appearance_dark.png` + `.xml`（R50/R55 对齐后；旧 2.0.266 配对作废） | — | — | 既有差分（均值 36.2 vs 52.3）待 2.0.270 后复验深色态 | P1 | B |
| 3-5 | 主题设置（12 色卡） | ✅已补采（2026-11-21 核实）：`parity_shots/ref_dark_20260920/05_theme.png` + `.xml`（横滑 12 卡，可见 4 卡 swatch rgb 已采）；`ref_dark_20260921/04_appearance_clean_dark*.png`（默认动态取色深色基线） | — | — | 12 色卡深色形态 + def 套暗色锚点（#303030 系）核对 | P1 | B（须补采 12 卡深色 + def 暗色锚点复核） |
| 3-6 | 设置·备份与恢复 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_3-6_settings_backup.png` + `.xml`（lum 31.8；WebDav 设置/服务器地址/账号/子文件夹 legado/设备名称/测试 WebDav 配置/同步阅读进度） | — | — | — | P3 | B |
| 3-7 | 字体（Tt 入口） | **⛔ 参考版无此入口**（不适用，非补采欠账）。依据：① 0914 台账 `SCREEN_1TO1_PARITY_LEDGER_20260914.md:268` 已定案「参考版**无独立字号/Tt 页**——「阅读界面」页实为显示/菜单参数，字号在**阅读器内部**调整」；② R43 实测「设置 → 阅读界面」dump 58 节点全为 `屏幕显示与亮度/屏幕方向/屏幕超时/隐藏状态栏/隐藏导航栏/填充刘海区域/菜单标题显示方式/菜单不透明度`，滚到底仍无字号/字体项。参考版字号在阅读器设置 Sheet（`阅读界面` 面板）。详见 `R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3 | — | — | — | P3 | —（无需参考截图） |
| 3-8 | 朗读 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_3-8_tts_settings.png` + `.xml`（lum 33.9；朗读设置：角色声音池/背景音乐池/变声器/朗读胶囊设置/朗读引擎与音色/多角色识别/正则角色管理） | — | — | — | P3 | B |
| 3-9 | 分组管理 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_3-9_group_manage.png` + `.xml`（lum 32.0；分组管理 sheet 双列卡：在读/未读/已读/连载已读/完本已读/小说/漫画/全部/本地/音频/网络未分组/本地未分组） | — | — | — | P3 | B |
| 3-10 | 定时任务 | **⛔ 参考版无此入口**（不适用，非补采欠账）。**三重印证**：① 0914 台账 `SCREEN_1TO1_PARITY_LEDGER_20260914.md:269` 已记录「参考侧「高级」页无该项（已枚举全字段）→ 判**参考版无此入口**」；② **APK 二进制零命中**——`resources.arsc`（3.39MB）+ 4 个 dex（26.4MB）搜「定时任务」**零命中**（仅 `定时` 5 处，均为朗读定时关闭语义）；③ R43 实测参考版「我的」页全量枚举仅 `设置/书签/阅读记录/缓存管理/文件管理/关于/退出` **7 项**，无「定时任务」。详见 `R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3 | — | — | — | P3 | —（无需参考截图） |
| 3-11 | 高亮标注列表 | **⛔ 参考版无此入口**（不适用，非补采欠账）。**三重印证**：① **APK 二进制零命中**——`resources.arsc`（3.39MB）+ 4 个 dex（26.4MB）搜「高亮标注」**零命中**（`高亮` 仅 `高亮规则/复用高亮规则` 等 9 处，属阅读样式规则）；② R43 实测参考版「我的」页仅「书签」入口，打开为「所有书签」空态（31 节点 `暂无书签`），**无「高亮标注」列表页**；③ 我方 3-11 对应 `all_bookmarks_screen`（书签列表），参考侧对应页已由 1-14（目录·书签页签）覆盖。详见 `R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3 | — | — | — | P3 | —（无需参考截图） |

### 第 4 批：长尾深页（6 屏）

| # | 屏 | 深色参考素材 | 静态审计发现 | 客观问题 | 疑似问题 | 优先级 | 批次 |
|---|---|---|---|---|---|---|---|
| 4-1 | TXT 目录规则 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_4-1_txt_toc_rule.png` + `.xml`（lum 34.4；目录(去空白)/目录/目录(匹配简介)/目录(古典、轻小说备用)/数字(纯数字标题)/大写数字(纯数字标题)… + 示例行） | — | — | — | P3 | B |
| 4-2 | 字典规则 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_4-2_dict_rule.png` + `.xml`（lum 24.0；百度汉语/海词英文 两条规则 + 启用开关 + 编辑/删除） | — | — | — | P3 | B |
| 4-3 | 文件管理 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_4-3_file_manage.png` + `.xml`（lum 20.0；筛选·文件管理 面包屑 + root/cache/files） | — | — | — | P3 | B |
| 4-4 | 关于页 | ✅已补采（2026-11-23 R43 补采）：`parity_shots/ref_dark_20261123/r43_4-4_about.png` + `.xml`（lum 29.2；阅读 3.26.19/全新设计的阅读 3.0/项目主页·GitHub·更新三钮/开发人员/用户隐私与协议/开源许可/免责声明/崩溃日志） | — | — | — | P3 | B |
| 4-5 | 首页模块管理二级页 | ✅已补采（2026-11-23 R43 补采，**本次任务明确要求采此屏**）：`parity_shots/ref_dark_20261123/r43_4-5_home_module.png` + `.xml`（lum 29.5；首页模块管理 sheet：+ 新建自定义集 / 浏览书源模块）。注：0914 台账记载「用户裁决暂不实施」系指**我方不实现该功能**，本屏为**参考侧证据采集**，不改变该裁决 | — | — | — | P3 | B（随裁决，证据仅供对照） |
| 4-6 | 超低频深页（书源调试/登录源/续读电池/朗读更多设置） | **⛔ 参考版无此入口**（不适用，非补采欠账）。依据：① 0914 台账 `SCREEN_1TO1_PARITY_LEDGER_20260914.md:81` 明载「原登记「维持不采」；批 4 到达时再请示是否豁免」；② 该「屏」实为 **4 个分散子页拼盘**（书源调试/登录源/续读电池/朗读更多设置），**无统一入口**，不构成一个可比对的屏；③ 其中「朗读更多设置」已被 3-8（朗读设置）覆盖。**R43 评估建议维持豁免**。详见 `R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3 | — | — | — | P3 | —（无需参考截图） |

### 43 屏之外单独登记（漫画/漫剧体系 + 全局）

| 位置 | 屏/域 | 分级 | 说明 |
|---|---|---|---|
| `lib/src/widgets/manga/manga_config_sheet.dart:103-432` | 漫画设置弹层（manga 域） | **客观 A1**（P1，Batch A 可修） | 整 sheet 固定 iOS 浅色板，深色下必然异常；scheme 化无需参考截图 |
| `lib/src/screens/reader_comic_screen.dart` / `lib/src/screens/video_screen.dart` / 翻页 3 个 painter / 阅读背景色板 / 高亮色板 / `rust_api.dart:202-203` | 漫画/视频/翻页/阅读配色域 | 自成黑底体系/功能色（§三.D） | 不改；深色下无异常 |
| `lib/src/theme/app_colors.dart`（97 槽位 + 2 个 const ColorScheme 零引用） | 全局主题域 | 孤儿代码（§三.E/C4） | 建议第二批随 C4 一并清理或留档 |
| `lib/main.dart:124` | Rust 失败错误页 | 合理（`ThemeData.dark()` 兜底） | 不改 |

## 五、第二批修复建议切分

### Batch A：无需参考截图即可修（硬编码色 scheme 化 + 代码清理，本批可全量执行）

| # | 项 | 位置 | 改法 |
|---|---|---|---|
| A-1 | 【A1，客观 P1】漫画设置弹层 scheme 化 | `manga_config_sheet.dart` 9 处 Color(0x) + `:379` | 浅底板（F2F2F7/白卡/1C1C1E/8E8E93/E5E5EA/C7C7CC）→ `colorScheme.surfaceContainerHighest/surface/onSurface/onSurfaceVariant/outlineVariant/secondaryContainer` |
| A-2 | 【C1，P2】替换净化搜索框填充 | `replace_rules_screen.dart:101` | `Colors.white.withValues(alpha:0.2)` → `colorScheme.surfaceContainerHighest`（或 `outlineVariant`） |
| A-3 | 【C2，P2】阅读器全局页徽标 | `reader_screen.dart:511-517` | black54+白字 → `colorScheme.surfaceContainerHighest`+`onSurface`（或留待 B 批对照参考阅读器深色态后裁决） |
| A-4 | 【C3，低优】段落排版死默认 | `paragraph_layout_engine.dart:176-177` | 删除默认参数或改 `Colors.transparent`（调用方恒覆写） |
| A-5 | 【C4，低优】孤儿 iOS 槽位清理 | `settings_screen.dart:168-170`（+ 视情况整个 `app_colors.dart`） | 改 `colorScheme.tertiary/error` 等 M3 槽位；`app_colors.dart` 孤儿化清理随主代理裁决 |

### Batch B：必须对照参考截图才能修（外部输入依赖）

| # | 项 | 依赖（外部输入清单） |
|---|---|---|
| B-1 | 43 屏全量深色实机比对（**2026-12-25 更新**：我方 2.0.519 基线已重采，`parity_shots/ours_2.0.519/`：`06_search_dark.png`（1-6 自然深色整屏，lum 62.6，取代诊断帧）、`12_web_service_dark.png`（2-10 Web 服务卡关闭态整屏，lum 37.7）、`04_appearance_dark.png`（3-4 复验）、`10_reader_dark.png`/`11_reader_menu_dark.png`（1-10/1-11 复验）；另 AMOLED 第二套 5 帧 `C_*_amoled.png`（采于临时 配色风格=Tonal Spot + AMOLED，已复原）。现况：**0 屏 ❌** + 2 屏仍部分（1-6 参考侧仅诊断帧 / 2-10 仅 Web 服务单态） + 4 屏 ⛔不适用；3-4 复验已做；1-12/1-15/1-16/2-4 见 `parity_shots/r43_b_class_20261124/`） | **剩余待做**：① 1-6 搜索的**参考侧**自然深色整屏（我方已有，参考仅诊断帧）；② 2-10 的 RSS 二级页深色（现为我方 Web 服务卡关闭态）；③「黑白」套（#303030）**跳过**（我方 `黑白` 为 MD3 wh，深色 bg #141313，与参考 #303030 无一一对应；参考暗色锚点由 def「自定义」承担）；AMOLED 套已采 5 帧；④ 归档按规范 `docs/parity_shots/ref_dark_<YYYYMMDD>/` |
| B-2 | 【B1/B2】1-8 绿 FAB + 状态词绿深色形态裁决 | ref 08 深色截图 |
| B-3 | 【B3】1-13 「仅本书」胶囊深色形态确认 | ref 13 深色截图 |
| B-4 | 【B4】2-8 QR 对话框深色形态确认（扫码白底预期保留） | ref 09 深色截图 |
| B-5 | 3-5 主题设置 12 色卡深色态 + def 套暗色锚点（#303030/#E0E0E0/#424242 系）核对 | 参考 12 主题卡网格深色补采（现 `theme_colors_ref.json` fail_all 无 dark scheme） |
| B-6 | 3-4 既有深色差分（36.2 vs 52.3）2.0.270 后复验 | 复用 ref_batch3/04_appearance_dark.png（已有）+ 我方重采 |

**外部输入清单（汇总）**：①参考版实机深色截图（黑白套 + A屏黑套，优先级屏见 B-1；归档 ref_dark_<YYYYMMDD>/）②参考版 12 主题卡网格深色补采（解决 fail_all）③（可选）参考版漫画/视频域深色行为确认（若漫画域纳入一比一范围）。

## 六、执行记录

- **2026-09-20 用户裁决（形态类）**：**深色/形态差异一律以参考版为准**。据此：A1 扫码改**全屏扫描器**形态；**A2 主题页同步风格版**——布局（横滑一行）+ **名称/顺序/颜色一并对齐**（需先采参考 12 卡名称与颜色事实）；A3 先**重采参考版默认主题的干净基线**（现采集疑被其柠檬强调色污染）再对齐页面 IA；A4 入口按参考版语义（**证据不足时先报告不猜**，避免把"点书开读"弄反）；A5 菜单键集收敛到参考版 5 键（字号/亮度按参考版位置仍在阅读器内）；A6 输入盒先复核是否采集污染再对齐。另：**深色剩余 36 屏参考补采继续推进**（不需用户输入）。
- **2026-09-20 用户裁决（代码级缓议）**：**A-4 选②**——`ParagraphConfig` 死默认改为必填（编译期拦住漏传），单独立小批 + code-reviewer 审查（承重区）；**A-5 选"整体删除"**——先全仓确认无动态引用（含字符串取色）→ 在用的 1 处消费方一并**改 MD3 风格** → 跑全量测试 → 删除 `app_colors.dart`；**N6 选②**——保留「字体（Tt 入口）」页但**先收起来**（隐藏入口/降存在感）并正式登记为**授权偏离**（原口径"勿删勿改待裁决"作废）。
- **2026-09-20 用户裁决（设备与排期）**：设备口径定案——**MuMu「Test测试」实例统一承担自测与用户验收**，雷电不再修复、5554/5558 档位废弃（AGENTS.md 已改，提交 `c302191eb7`）。**可选排期两项（P1-1 项2 聚合下沉、P1-2 项3 逐项对齐评估）放在顺序最后做**。

- **2026-09-20 Batch B 前半完成**（我方采集 + 配对差分，证据 `docs/parity_shots/ours_dark_20260920/`，报告 `DARK_DELTA_20260920.md`）：我方深色 9/9 屏采集成功（MuMu Test；两次首跑失败为环境问题已补采，如实留痕），8 组配对量化完成。**必须改 1 项**：**M1 阅读器深色态正文背景为纯白**（参考纯黑，Δlum 213–255，8 屏中唯一方向性大色差）——已另行派修（阅读器为承重区，按谨慎口径：仅改深色态背景默认，不动排版/翻页管线）。**待裁决 6 项**：A1 扫码全屏扫描器 vs 页内；A2 主题横滑行 vs 网格 + 主题集映射方式；A3 04 页面 IA 与暖调基准（注意参考暖调疑为其 build 柠檬强调色残留）；A4 1-8 入口长按 vs 单击；A5 1-11 菜单键集是否收敛（参考 5 键、我方为超集）；A6 1-13 输入盒/仅本书细节（低优）。01/13 整体无需改。本轮 0 次崩溃弹窗（与 M2 误报修复待合验）。

## 六、执行记录

- **2026-09-20 Batch A 完成**（提交 `c1616a1fc3`）：A-1 漫画弹层 10 色 scheme 化（把手槽位偏离台账原议 secondaryContainer→outlineVariant，理由：着色容器语义不合中性把手；伴随 _card 包 transparency Material 的结构性修复，零像素变化）；A-2 替换规则搜索框 fillColor 统一 surfaceContainerHighest；A-3 阅读器徽标 onSurfaceVariant+surface（亮色等效论证 + 暗色观感留 Batch B 复核三要点已标注）。新增 manga_config_sheet_test.dart 2 项；flutter analyze 0；flutter test 1508 全过。A-4（排版引擎死默认，承重区）与 A-5（app_colors.dart 整体处置）按红线缓议，需单独 review/裁决。

- 2026-09-19 建账：静态审计全量 grep（6 类模式）+ 逐条定性完成；未改代码、未用设备；台账首版发布。
- 下一步：Batch A 五项可独立排期修复（其中 A-1 为唯一客观 P1）；Batch B 阻塞于外部输入清单①②。

- **2026-09-21 队列③ 闭环（提交 `14752aba63`，版本 2.0.302+303）**：**A-4** ParagraphConfig 死默认改必填（28 构造点核对、25 处测试补显式色、行为不变；漏传颜色=编译错误）；**A-5** `app_colors.dart` 整体删除（全仓无引用验证后；唯一消费方设置页 Web 服务卡强调色 → `colorScheme.primary`，**有意可见变更**，随 0914 台账 3-1 屏补采复验）；**N6** 字体入口收起（页面/路由保留，阅读器面板可进）。已过 code-reviewer（结论：可提交，无 P0/P1）。门禁：analyze 0 / test 1584 全过（删除前后各一轮）。遗留 P3：`settings_screen.dart` 变量名 green→accent、失效文档（design_system/UI_MD3_* 提到 AppColors 的三处）同步。

- **2026-09-21 用户裁决：A4 采用「B 方案（对齐）」**，实施形态取**重构版模式**（详情页 + 立即自动开读）。依据（三处源码核实）：原版 `startActivityForBook`（`style1/books/BooksFragment.kt:302`、`style2/BookshelfFragment2.kt:310`）与参考版 Compose `onClick→onOpenBookshelfBook`（`BookItem.kt:91` / `MainScreen.kt:556-568` / `MainNavGraph.kt:338-351` 无未读判断）**均为单击直开书**；重构版参考源 `_openBook` 为 `BookInfoPage(openReaderImmediately: true)`（`bookshelf_style1_page.dart:568-573`）——**三方一致，仅我方"未读书→详情页"偏离**。落地要求：① 去掉 `bookshelf_screen.dart:724-727` 未读特例（或改为详情页+自动开读）；② 阅读器**零进度兜底**（现无该处理，属承重区）→ 必须 code-reviewer + 设备验证；③ 实机验证点：未读书单击直达正文首章、返回后进度写回、长按仍进详情。

- **2026-09-21 ⑨a/⑦b 闭环（提交 `1869dbb289` ⑨a、`a37a0cd1fd` ⑦b、A6 回退）**：
  - **A2 主题页已同步风格版**：9 处改名 + 参考顺序 + 横滑一行 64dp 方卡（选中 2dp 描边/40dp 圆点勾选）；「动态取色/自定义」仅登记不新增；选色逻辑/持久化/色值零改。
  - **A6 搜索输入盒：回退 `surfaceContainerLow`**（⑦b 实测：参考 composeEngine=material → 填充槽 sCL；透明板深色盒全透明透现，我方原 `isDark ? onSurface` 与参考矛盾）；hint/图标深色态改 `onSurface`；注释换为已裁决口径 + 新增 2 条哨兵色 widget 测试。
  - **Transparent 深色 sCL：参考值 0x00FFFFFF 与我方一致 → 无需改动**（灰白底重采 + alpha 合成自检；旧批 0x8F000000 判为背景图缺失时兜底，标注推断）。
  - **A3 干净基线已入库**（默认动态取色主题 + 深色外观页顶部/中部帧）；**A3 页面 IA 对齐尚未实施**（列为 ⑦c 待办）。

- **2026-09-21 A4 实施 + 审查（code-reviewer：pass/可提交，无 P0/P1）**：实现为"详情页 + 立即自动开读"（`BookInfoArgs(openReaderImmediately)`、`_autoStartScheduled` 守卫、目录非空且全量加载完成后 postFrame 开读；书架未读分支改推该参数；长按与已读分流不变）。**阅读器零进度经代码+实机双证无需补丁**；实机五项通过（未读单击直达首章 / 返回后 dci 0→1 写回 / 长按仍详情 / 已读无回归 / 应用零崩溃）。审查要求同批补齐：① 回调加**栈顶校验**（防用户抢先点 FAB 后二次压栈）；② "仅首入触发"落实（首轮加载完成即消费机会，避免后续 reload/桥接刷新把用户拽进阅读器）；③ 3 条 widget 测试（正面/空目录负例/只 push 一次）；④ 取证重采（`a4b2_03` 与长按图 md5 相同且内容为详情页，"返回落点"证据无效 → 重采 + 补"未读长按不自动开读"负例）。**审查附带 P3 观察（非本次引入，登记）**：书架从阅读器返回后不刷新（内存 Book 进度陈旧，`bookshelf_screen.dart` 仅下拉刷新；无功能损失，因详情页会取 DB 最新进度）；`_openReader` 的 `copyWith(bookType:)` 在 typeBits=0 时清内存 notShelf 位（不写库，无污染）。

- **2026-11-21 台账回销核实（R43，只读调研 + 台账回写，未改产品代码）**：对 42 个「❌待补采」屏做全仓证据反查（`docs/**` 全部 6703 张图片按 16×16 缩略图灰度均值扫描，<90 判深色，再逐屏目视确认内容与屏号匹配），**11 屏确认已有参考版深色实机证据并回销**：
  - `1-1 底部导航`、`1-3 书架` ← `materials_1301/evidence/kz1_home.png`（+ `kz9_longpress.png` 选中态）、`materials_1101d/ref_00_launch.png`
  - `1-8 书籍详情`、`1-10 阅读器正文`、`1-11 阅读器菜单`、`1-13 全文搜索`、`2-8 书源编辑器(扫码)` ← `parity_shots/ref_dark_20260920/08|10|11|13|09_*.png` + 同名 `.xml`
  - `2-1 发现`、`2-3 发现源展开(chips)` ← `materials_1301/evidence/kz6_settings_night.png`（发现页深色）、`kz8b.png`（展开态 3 列 chips）
  - `3-1 我的` ← `materials_1105/ref_kazusa_my_top.png` / `ref_kazusa_my_stopped.png` / `ref_kazusa_running.png`
  - `3-5 主题设置 12 色卡` ← `parity_shots/ref_dark_20260920/05_theme.png`（横滑 12 卡，含 swatch rgb 采样）+ `ref_dark_20260921/04_appearance_clean_dark*.png`
  - 追加证据（不改变屏号归属，补记于对应行）：`1-11` 另见 `materials_1031b/34_kz_menu.png`、`35_kz_readcfg1.png`、`36~39_kz_more_tab*.png`（阅读器菜单/字号背景面板/更多 tab 四帧深色）。
  - **剩余 30 屏仍为真待办**（1-2/1-4/1-5/1-6/1-7/1-9/1-12/1-14/1-15/1-16、2-2/2-4/2-5/2-6/2-7/2-9、3-2/3-3/3-6/3-7/3-8/3-9/3-10/3-11、4-1/4-2/4-3/4-4/4-5/4-6），参考侧仍缺对应深色实机截图；`2-10` 为部分（仅 Web 服务开启态有证据，RSS 源二级页仍缺）。逐屏对照表与判定依据见 `docs/LEDGER_VERIFICATION_20261121.md`。
  - **口径说明**：`materials_1031c/1031d/1031e`、`materials_1101e/1102/1104*/1107/1109a/1110d` 等目录中的深色图经核实为**我方应用**实机截图（批次验收证据），不计入参考侧素材；`ref_batch3/04_appearance_dark.png` 仍为 3-4 的唯一原始深色参考（本轮由 `ref_dark_20260920/21` 补充）。
  - **证据完整性告警（2026-11-21 新发现）**：`materials_1301/evidence/` 下 `kz2_reader_open.png` / `kz3_reader_menu.png` / `kz4_tap_top.png` 三文件字节相同（md5 `17b573eb`）且**内容均为书架**；`kz5_reader_settings.png` / `kz7_settings_other.png` 相同（md5 `a97093c5`）、`kz6_settings_night.png` / `kz7b_settings_other.png` 相同（md5 `edebb3f4`），**内容均为发现页**。因此 `P43_WAVE1_DEVICE_QA_20260929.md:122-127` 对 kz2/kz3/kz4/kz5/kz6 的「阅读器/阅读设置 dialog」描述失实，**不可作为 1-10/1-11 深色基准**。本轮 1-10/1-11 改用 `ref_dark_20260920/10_reader.png`、`11_reader_menu.png` 与 `materials_1031b/35~39_kz_*.png`（后者经 `DEVICE_ACCEPTANCE_20261031_BATCH1A.md` §7.1 登记为参考版基准）。

- **2026-11-23 台账二次回销核实（R43 剩余 30 屏，只读调研 + 台账回写，未改产品代码；HEAD `6f32c2e115`）**：上一轮只扫 `docs/**`，本轮扩大到**仓库根级未入库目录**（`.tmp/` 535 png、`tmp_debug/` 3057 图 + 3928 xml、`tmp_qa7a/` 108 图），并对 `docs/**` 全部 6702 张重跑同口径（16×16 灰度均值 <90）。**新增回销**：
  - `3-3 设置主页` ← `docs/parity_shots/ref_dark_20261123/b3_kazusa_settings.png`（参考版深色设置主页八项纯文字行；同批 `.tmp/b3_ours_settings.png` 为浅色我方对照，未归档仅存 `.tmp/`）。**判定依据**：该帧无图标/无副题，与我方 `settings_home_screen.dart` 的「图标+标题+副题」卡片结构明显不同，且同批 `b3_kazusa_*` 与 `b3_ours_*` 成对采集（14:15~14:32 时间戳连续），可确认参考侧。**2026-11-23 已归档入库**（原 `.tmp/` 路径，复制非移动，`.tmp/` 原件保留）。
  - `1-6 搜索` ← `parity_shots/ref_dark_20260921/07_ref_transparent_dark_search_graybg.png` + `.xml`（`package=io.legato.kazusa` 实测；仅「透明主题 + 注入灰底」sCL 诊断帧，作**部分**回销）。
  - **仍为真待办 28 屏**（**该轮口径**；已被下条 2026-11-23 C 类改判更新为 **24 屏**）：1-2/1-4/1-5/1-7/1-9/1-12/1-14/1-15/1-16、2-2/2-4/2-5/2-6/2-7/2-9、3-2/3-6/3-7/3-8/3-9/3-10/3-11、4-1/4-2/4-3/4-4/4-5/4-6。
  - **证据完整性告警（新增）**：①`docs/**` 内 47 张图为**纯黑占位**（`evidence/batch31/*_shot_3.png` 等 17 张、`parity_shots/verify_ui_20260922/*` 20 张、`materials_1113e/b26_reader.png` 等），亮度扫描会误判为「深色」，本轮已全部剔除；②`.tmp/` 为 gitignore 目录，其中参考版证据（`b3_kazusa_*.png` 实测 22 张，**其中深色仅 6 张**，其余 16 张为浅色对照）原**未入库**，台账回销依赖非持久文件——**已于 2026-11-23 归档到 `docs/parity_shots/ref_dark_20261123/` 解决**；③`materials_1031b/33_kazusa_home.png` 与 `materials_1301/evidence/kz1_home.png` 内容同为书架页，但前者为蓝色选中态、后者为黄绿选中态（不同主题套），非重复文件。
  - 逐屏对照表见 `docs/LEDGER_VERIFICATION_20261123.md`。

- **2026-11-23 C 类 4 屏改判（只改文档，未改产品代码/证据文件；HEAD `15aa98cea4`）**：把 3-7 字体 / 3-10 定时任务 / 3-11 高亮标注列表 / 4-6 超低频深页四行状态由「❌待补采」改为「**⛔ 参考版无此入口**」，逐行注明三重印证依据（0914 台账定案 + APK 二进制零命中 + R43 实测「我的」页仅 7 项）。同步更新：§四 图例增补 ⛔ 定义、§一 增补本改判说明段、§五 B-1 计数由「28 屏 ❌待补采」改为「24 屏 ❌待补采 + 4 屏 ⛔不适用」。
  - **计数变化**：真缺 **28 → 24 屏**。其中 24 屏的 A 类 19 屏已于 `ref_dark_20261123/` 实机采到（R43 采集线 `540cf6a27b`），**台账真实待办 = B 类 4 屏**（1-12 正文长按菜单 / 1-15 章节跳转 / 1-16 自动翻页 / 2-4 发现源下拉型），另 2-10 RSS 源二级页、1-6 搜索仍为部分态。
  - **B 类 4 屏核实结论**：逐项核对 `docs/parity_shots/ref_dark_20261123/` 文件清单与 `_r43_capture_records.json`，**均无对应截图/dump**；该目录 `README.md` §9.8 亦明载 4 屏「本轮未采，不在本任务范围」。`git show --name-only 540cf6a27b 3e2fb9959d` 中无任何 1-12/1-15/1-16/2-4 命名文件（唯一 `select` 命中为 `r43_1-5_shelf_select_mode`，属 1-5 批量多选态，非 2-4 下拉选择器）。**4 屏仍为待办，未被意外采到**。
  - 依据正本：`docs/R43_REMAINING_CAPTURE_PLAN_20261123.md` §4.3（C 类判定）、§十一（改判执行记录）。
