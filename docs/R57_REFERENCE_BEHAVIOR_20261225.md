# R57 参考版行为核实：主题风格 / 纯黑深色模式（2026-12-25）

对象：参考版 kazusa `io.legato.kazusa` 3.26.19（实机 + 源码）
目的：核实「纯黑深色模式」在非参数化（内置色板）路径下是否显示/生效，为 R57 的 A/B/C 裁决提供依据。
本文件只做调研记录，未改动我方任何代码或数据。

---

## 1. 参考版源码证据

### 1.1 版本对应

- 源码仓：`D:/OH-WorkSpace/LegadoTeam/legado-with-MD3`，HEAD `701943e`（2026-10-28 11:15，`chore: 同步参考版 main@bba5c64（官方 tarball，git fetch 受 TLS 阻断）`）
- `app/version.properties:1-4`：`VERSION_MAJOR=3 / VERSION_MINOR=26 / VERSION_PATCH=19 / VERSION_SUFFIX=0` → **3.26.19**
- 实机 `dumpsys package io.legato.kazusa`：`versionName=3.26.19`，`minSdk=26`，`targetSdk=37`，`lastUpdateTime=2026-10-28 11:47:24`（与源码同步时间吻合）
- 唯一不一致：实机 `versionCode=18759`，而 `app/build.gradle.kts:59` 的兜底值为 `32640`（`System.getenv("COMMIT_NUMBER")?.let { 10000 + it } ?: 32640`，发布构建时由环境变量覆盖）。versionName/targetSdk 与 UI 行为均一致，判定源码与实机 3.26.19 对应。
- UI 行为交叉验证：实机「主题风格」弹窗仅 `Material Design` / `Miuix`（源码 `arrays.xml:262-265`）；Miuix 外观页无「纯黑深色模式」（源码 `ThemeConfigScreen.kt:254-262`）；与 `docs/parity_shots/ref_2.0.514_round2_20261128/` 基线 XML/截图一致。

### 1.2 设置项与可见性

| 项 | 位置 | 说明 |
|---|---|---|
| 键名 `pure_black` | `app/src/main/java/io/legado/app/constant/PreferKey.kt:365` | 纯黑深色模式 |
| 模型字段 `isPureBlack` | `app/src/main/java/io/legado/app/domain/model/settings/ThemeSettings.kt:6` | 默认 false |
| 读取默认值 | `app/src/main/java/io/legado/app/data/repository/FeatureSettingsRepositories.kt:355` | `compatDsBoolean(PreferKey.pureBlack) ?: false` |
| 开关可见性 | `app/src/main/java/io/legado/app/ui/config/themeConfig/ThemeConfigScreen.kt:129-130, 253-262` | `isMiuixEngine = ThemeResolver.isMiuixEngine(composeEngine)`；`if (!isMiuixEngine) SwitchSettingItem(title = pure_black, ...)` |
| Miuix 判定 | `app/src/main/java/io/legado/app/ui/theme/ThemeResolver.kt:98-100` | `composeEngine.equals("miuix", ignoreCase = true)` |

结论：**开关仅在非 Miuix（即 Material Design）引擎下显示**；不按主题模式、appTheme、paletteStyle 或明暗做可见性过滤（`ThemeConfigScreen.kt:254` 无其他条件）。

「主题风格」的真实含义（重要术语校正）：

- `app/src/main/res/values-zh-rCN/strings.xml:2022`：`compose_engine` = **主题风格**
- `app/src/main/res/values/arrays.xml:262-265` / `values-zh-rCN/arrays.xml:196-199`：`composeEngine` 选项只有 **`Material Design`、`Miuix`**，**不存在「关闭」选项**
- 「调色板样式」= `palette_style`（`strings.xml:2016`），只出现在自定义主题 `CustomThemeScreen.kt:121`、主题编辑 `EditThemeSheet.kt:104`、阅读/漫画菜单（`SystemMenuPage.kt:283`、`MangaSettingsPanel.kt:649`），**外观主页面没有**该行；且选项为 tonalSpot/neutral/... 等参数化风格，无「关闭/none」。

### 1.3 生效路径

- `AppTheme.kt:80` 读取 `isPureBlack`；`AppTheme.kt:122-131` 无论 `appThemeMode` 是 Dynamic、内置预设（GR/Lemon/WH/...）还是 Custom，都把 `isAmoled = isPureBlack` 传给 `ThemeEngine.getColorScheme(...)`（唯一例外是「Custom + 深度个性化 + 用户自定义四色」分支 `AppTheme.kt:107-119`，该分支直接 `generateColorScheme`，不经 ThemeEngine）。
- `ThemeEngine.kt:41-66`：先 `resolveBaseColorScheme`（`ThemeEngine.kt:79-101` 分 Dynamic / Custom / 内置预设三类），再统一 `.applyAmoledIfNeeded(darkTheme, isAmoled)`（`ThemeEngine.kt:63-64`）。
- `ThemeEngine.kt:132-143`：`if (!darkTheme || !isAmoled) return this`，否则覆盖 `surface = Color.Black`、`background = Color.Black`、`surfaceContainerLow = #0A0A0A`、`surfaceContainer = #121212`。
- 即：**AMOLED 是配色方案解析后的后置覆盖，不依赖 paletteStyle / appTheme，只受 `isDark && isPureBlack` 控制**。Custom 分支的 `CustomColorScheme.kt:21,30` 虽传 `isAmoled = false`，但随后仍被 ThemeEngine 的后置覆盖层处理。
- 其他复用路径同样生效：`ThemeOverride.kt:33-40, 74-88`（阅读/覆盖主题）、`OpaqueColorScheme.kt:45`。
- 旧 XML 界面：`BaseActivity.kt:294-295` 也按 `isPureBlack` 设置 `ThemeOverlay_PureBlack`；`res/xml/pref_config_theme.xml:35-36` 的旧 pref 文件已无引用（仅注释提及）。

Miuix 路径：

- `ThemeComponents.kt:70-190` 的 `MiuixThemeWrapper` **完全不读取 `isPureBlack`**，只用 `darkTheme`、`useMiuixMonet`、`paletteStyle`、`materialVersion` 构造 Miuix 自己的 `ThemeController`。因此 Miuix 引擎下纯黑设置不参与配色；其暗色背景/卡片是 Miuix 自带暗色（实测 `#000000` / `#242424`）。

---

## 2. 实机证据

### 2.1 环境与操作方式

- 设备：`adb -s 192.168.100.63:5555`，1080x1920，density 480
- 捕获时 kazusa 位于逻辑 display **45**，其 SurfaceFlinger display id = `4619827756885290796`（`local:4619827756885290796`，mumuscreen044）
- 点击：`adb shell input -d 45 tap X Y`；截图：`adb exec-out screencap -p -d 4619827756885290796`；XML：`uiautomator dump /data/local/tmp/ui.xml` 后 pull
- 证据目录：`D:/OH-WorkSpace/LegadoTeam/legado/docs/parity_shots/r57_ref_20261225/`（截图 17 张 + XML 16 份）
- 我方 `io.legado.flutter_legado` 在另一 display（44），全程未操作、未改数据

### 2.2 初始状态（操作前）

- 主题模式：`跟随系统`（系统当前为浅色）
- 配色卡片：`动态取色` 选中
- 主题风格：`Material Design`
- 纯黑深色模式：`关`（可点击、可见）
- 证据：`ref_3.26.19_appearance_initial_light_follow_system_dynamic.png`、`ref_initial_appearance_top.xml`、`ref_3.26.19_appearance_initial_mid_pure_black_off.png`、`ref_initial_appearance_mid_pure_black_off.xml`

### 2.3 「主题风格」可选项

点击「主题风格」后弹窗仅两项：

- `Material Design`（当前勾选）
- `Miuix`

无「关闭」选项。证据：`ref_3.26.19_theme_style_dialog_material_miuix.png`、`ref_theme_style_dialog_material_miuix.xml`；Miuix 下再次打开同样只有这两项：`ref_3.26.19_miuix_theme_style_dialog.png`、`ref_miuix_theme_style_dialog.xml`。

### 2.4 像素实测（主题模式=深色，Material Design）

采样点：`bg` = 页面空白背景 `(20,300)`；`card` = 设置卡片 `(540,1250)`；差异率 = 整屏 2,073,600 像素中 RGB 发生变化的占比。

| 场景（均深色） | 纯黑开关 | 截图 | bg 实测 | card 实测 | 差异率 |
|---|---|---|---|---|---|
| 动态取色（系统动态色） | 关 | `ref_3.26.19_dark_dynamic_pure_black_off.png` / `.xml` | `(16,20,24)` `#101418` | `(25,28,32)` `#191C20` | — |
| 动态取色（系统动态色） | 开 | `ref_3.26.19_dark_dynamic_pure_black_on.png` / `.xml` | `(0,0,0)` `#000000` | `(10,10,10)` `#0A0A0A` | **93.4%** |
| 草野（内置预设色板） | 关 | `ref_3.26.19_dark_caoye_pure_black_off.png` / `.xml` | `(18,20,14)` `#12140E` | `(26,28,22)` `#1A1C16` | — |
| 草野（内置预设色板） | 开 | `ref_3.26.19_dark_caoye_pure_black_on.png` / `.xml` | `(0,0,0)` `#000000` | `(10,10,10)` `#0A0A0A` | **93.4%** |
| 自定义主题（参数化，调色板样式=柔和/TonalSpot） | 关 | `ref_3.26.19_dark_custom_tonal_spot_pure_black_off.png` / `.xml` | `(25,17,19)` `#191113` | `(34,25,28)` `#22191C` | — |
| 自定义主题（参数化，调色板样式=柔和/TonalSpot） | 开 | `ref_3.26.19_dark_custom_tonal_spot_pure_black_on.png` / `.xml` | `(0,0,0)` `#000000` | `(10,10,10)` `#0A0A0A` | **94.2%** |

说明：

- 「草野」是外观页内置预设主题，不经过 `paletteStyle` 参数化，最接近我方「配色风格=关闭（内置色板）」的语义；参考版在该路径下纯黑开关**仍然生效**。
- 自定义主题页确认调色板样式为「柔和」（`ref_3.26.19_custom_theme_screen_palette_style_tonal_spot.png`、`ref_custom_theme_screen.xml`），代表参数化路径；纯黑开关同样生效。
- 浅色模式：初始状态为「跟随系统」（系统浅色）时开关可见但关闭；源码 `ThemeEngine.kt:136` 在 `!darkTheme` 时直接返回，浅色下勾选无效果（未单独截图，非必需）。

### 2.5 Miuix 引擎下

- 将主题风格切到 `Miuix` 后，应用回到主界面，主题模式/配色/纯黑设置保留；随后进入外观页：
  - 顶部/滚动后均**没有「纯黑深色模式」行**（`ref_3.26.19_miuix_appearance_top_no_pure_black.png`、`ref_miuix_appearance_top.xml`、`ref_miuix_appearance_scrolled.xml`；全文无「纯黑」）
  - Miuix 暗色主界面实测：背景 `(0,0,0)`、卡片 `(36,36,36)`（`ref_3.26.19_miuix_dark_main.png`），是 Miuix 原生暗色，不随纯黑开关变化（源码 `ThemeComponents.kt` 不读 `isPureBlack`）
- 切回 `Material Design` 后，外观页恢复显示「纯黑深色模式」。

### 2.6 恢复原状

已恢复为初始组合并核对 XML/截图：主题模式=`跟随系统`（checked）、配色=`动态取色`（勾选）、主题风格=`Material Design`、纯黑深色模式=`关`。证据：`ref_3.26.19_restored_final.png`、`ref_restored_final.xml`（浅色背景 `(248,249,255)` 与初始一致）。

---

## 3. 明确结论

1. **参考版没有「主题风格=关闭」**。参考版「主题风格」是 Compose 引擎选择（`compose_engine`），仅 `Material Design` / `Miuix` 两项；我方「配色风格=关闭（内置色板）」对应参考版的“非参数化/内置调色板”路径（预设主题或动态取色），而不是参考版的「主题风格」选项。
2. **主题风格=Material Design（非 Miuix）时**：
   - ① 开关**显示**：外观页始终显示（浅色、深色、跟随系统，动态取色、内置预设、自定义主题下均显示）；
   - ② 开关**生效**：仅暗色生效；对所有配色来源生效——包括内置预设色板（草野，最接近我方 `themeStyle=none`）、动态取色，以及参数化自定义主题（调色板样式=柔和/TonalSpot）。实测开=纯黑 `#000000`、卡片 `#0A0A0A`，关=对应深色表面，整屏约 93–94% 像素改变。
3. **主题风格=Miuix 时**：开关隐藏（外观页无此项），Miuix 主题不消费 `isPureBlack`（Miuix 暗色自带 `#000000` 背景，与开关无关）。
4. **参数化引擎（自定义主题 + 调色板样式）下**：纯黑开关确实生效（`#000000`），但这并非其生效前提——参考版在非参数化的内置/动态配色下同样生效。

---

## 4. 对我方 A/B/C 的倾向建议

**建议选 A：让 AMOLED 在 `themeStyle == 'none'`（内置色板）下也生效。**

理由：

- 参考版把纯黑视为配色方案解析后的后置覆盖（`ThemeEngine.kt:63-64, 132-143`），不依赖 `paletteStyle`；在内置预设色板（草野）与动态取色下都实测生效。我方 `themeStyle='none'` 正对应这类内置色板路径，若保持现状（仅 `themeStyle != 'none'` 才传 `amoledDark`，`flutter_legado/lib/app.dart:521-531`），就会出现“开关可见可点但像素零变化”的假开关，与参考版行为不一致。
- **不推荐 B**：参考版并没有“仅参数化才显示/生效”；它反而在非参数化路径下也显示并生效。若我方改为仅参数化引擎下显示，会把参考版原本可用的内置色板 AMOLED 能力砍掉，parity 差距更大。
- **C 仅登记**：若本轮冻结不改，至少登记为 parity gap；但从参考版行为看，A 才是对齐修法。
- 实现提示（不改代码，仅供复核）：参考版 AMOLED 覆盖 `surface/background=#000000`、`surfaceContainerLow=#0A0A0A`、`surfaceContainer=#121212`；我方参数化路径覆盖角色更多（`flutter_legado/lib/src/theme/theme_engine_parameterized.dart:98-127`，含 `surfaceContainerLowest` / `surfaceContainerHigh`）。A 落地时需统一内置色板下的覆盖角色集合，保证与参数化路径视觉一致；另参考版对阅读/覆盖主题（`ThemeOverride.kt`）也应用纯黑，若我方有等价覆盖层可一并核对。
- 我方当前无 Miuix 引擎（`flutter_legado` 仅注释/字阶参考），暂无需参考版的“Miuix 下隐藏开关”逻辑；未来若引入 Miuix 再补该隐藏条件。

---

## 5. 证据清单（`docs/parity_shots/r57_ref_20261225/`）

截图（PNG，1080x1920）：

- `ref_3.26.19_appearance_initial_light_follow_system_dynamic.png` — 初始外观页（跟随系统/动态取色/纯黑关/Material Design）
- `ref_3.26.19_appearance_initial_mid_pure_black_off.png` — 初始滚动到纯黑开关处（关）
- `ref_3.26.19_theme_style_dialog_material_miuix.png` — 主题风格弹窗（Material Design / Miuix）
- `ref_3.26.19_dark_dynamic_pure_black_off.png` / `_on.png` — 深色+动态取色 纯黑 关/开
- `ref_3.26.19_dark_caoye_pure_black_off.png` / `_on.png` / `_on_2.png` — 深色+草野 纯黑 关/开
- `ref_3.26.19_custom_theme_selected.png` — 选中自定义主题
- `ref_3.26.19_custom_theme_screen_palette_style_tonal_spot.png` — 自定义主题页（调色板样式=柔和）
- `ref_3.26.19_dark_custom_tonal_spot_pure_black_off.png` / `_on.png` — 深色+自定义+柔和 纯黑 关/开
- `ref_3.26.19_miuix_dark_main.png` — 切到 Miuix 后主界面（纯黑设置仍为开，但 Miuix 原生暗色）
- `ref_3.26.19_miuix_appearance_top_no_pure_black.png` — Miuix 外观页（无纯黑开关）
- `ref_3.26.19_miuix_theme_style_dialog.png` — Miuix 下的主题风格弹窗
- `ref_3.26.19_restored_state_mid.png`、`ref_3.26.19_restored_final.png` — 恢复初始状态

XML（uiautomator）：

- `ref_initial_home.xml`、`ref_initial_appearance_top.xml`、`ref_initial_appearance_mid_pure_black_off.xml`
- `ref_theme_style_dialog_material_miuix.xml`、`ref_miuix_theme_style_dialog.xml`
- `ref_dark_dynamic_pure_black_off.xml` / `_on.xml`
- `ref_dark_caoye_pure_black_off.xml` / `_on.xml`
- `ref_custom_theme_screen.xml`、`ref_dark_custom_tonal_spot_pure_black_off.xml` / `_on.xml`
- `ref_palette_row_end_custom_transparent.xml`（配色行横向滚动到末端的「自定义」「透明」）
- `ref_miuix_appearance_top.xml`、`ref_miuix_appearance_scrolled.xml`
- `ref_restored_final.xml`
