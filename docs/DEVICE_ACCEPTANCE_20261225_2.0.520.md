# 2.0.520+521 实机验收报告 —— R57 纯黑深色模式在默认配色风格（内置色板）下生效

- 验收日期：2026-12-25（17:52–18:02，UTC+8）
- 验收设备：MuMu 实例 0「Test2」，adb 端点 `192.168.100.63:5555`（Android 15，x86_64，1080×1920，density 480）
- 被测包：`io.legado.flutter_legado` **2.0.520**（versionCode **521**，release）
- 被测提交：`46ca449e95`（`fix(ui): 纯黑深色模式在默认配色风格（内置色板）下生效`），版本递增已含在 `pubspec.yaml`
- 证据目录：`docs/parity_shots/r57_ours_20261225/`
- 结论：**PASS**（无 FAIL、无阻塞）

---

## 一、构建与安装

### 1.1 构建

按脚本 `param()` 实际参数，用 PowerShell 7 调用（无修改任何源码）：

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File flutter_legado/scripts/build-apk.ps1 -Release -BuildOnly -SkipRust
```

| 项 | 值 |
|---|---|
| pwsh 版本 | PowerShell 7.7.1 |
| 退出码 / Gradle 耗时 | 0 / `Running Gradle task 'assembleRelease'... 91.5s` |
| APK 路径 | `D:/OH-WorkSpace/LegadoTeam/legado/flutter_legado/build/app/outputs/flutter-apk/app-release.apk` |
| 大小 | 221,920,872 字节（211.6 MiB） |
| 文件 mtime | 2026-12-25 17:54 +0800 |
| SHA-256 | `1889aba2169a0bf7dd2a6c2f00cb020a6827a662101dec737fd7c65e3e1ed3cc` |
| aapt badging | `package: name='io.legado.flutter_legado' versionCode='521' versionName='2.0.520'`；minSdk 24 / targetSdk 36 / compileSdk 36 |
| 静态分析 | `flutter analyze` → `No issues found! (ran in 8.9s)`，退出码 0 |

`.so` 复用（Rust 未改动，符合预期）：

```
[Fingerprint] arm64-v8a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] x86_64 一致（指纹 2c28da5e37d27f35…）
[OK] arm64-v8a (meta: FRB hash + Rust 源码指纹一致)
[OK] x86_64 (meta: FRB hash + Rust 源码指纹一致)
=== FFI verify PASSED（FFI 面与 Rust 源码指纹一致，复用现有 .so） ===
```

APK 内三 ABI `liblegado_ffi.so` SHA-256 与 2.0.519 验收（`docs/DEVICE_ACCEPTANCE_20261225_2.0.519.md`）一致：arm64-v8a `e4534a0a…` / armeabi-v7a `6f07b327…` / x86_64 `29797da7…`，确认未重编 Rust，本轮差异仅来自 Dart 侧 `46ca449e95`。

### 1.2 安装与版本复核

```
adb -s 192.168.100.63:5555 install -r flutter_legado/build/app/outputs/flutter-apk/app-release.apk
→ Performing Streamed Install / Success: streamed 221920872 bytes / Success
```

`dumpsys package io.legado.flutter_legado`：`versionName=2.0.520`、`versionCode=521`、`lastUpdateTime=2026-12-25 17:56:09`、`firstInstallTime=2026-11-15 08:15:16`（同签名覆盖安装，数据保留）。环境与版本原始记录见 `env_info.txt`。

---

## 二、设备、显示与操作映射（当次实测）

- `adb devices`：`192.168.100.63:5555 device`；`wm size` 1080×1920，`wm density` 480。
- 重启我方应用后，窗口落在 **逻辑 displayId 46**；`dumpsys display` 的 viewport 映射：`displayId=46 → uniqueId='local:4619827526959437357'`（mumuscreen045）。
- 操作方式：点击/滑动 `adb shell input -d 46 ...`；截图 `adb exec-out screencap -p -d 4619827526959437357`；XML `uiautomator dump /data/local/tmp/ui.xml` 后 pull（dump 内容根节点 `package="io.legado.flutter_legado"`，语义文本在 `content-desc`）。
- 同期参考版 kazusa 位于 display 45、display 47 为空视口，全程未操作、无干扰。
- 注：逻辑 display id 每次 force-stop 后可能变化，本轮实测为 46（不是此前记录的 44）。

---

## 三、初始状态（操作前）

入口路径：书架 → 底部「我的」→「设置」→「外观」（`dumpsys window` 确认焦点窗口为 `io.legado.flutter_legado/...MainActivity`）。

| 项 | 初始值 | 依据 |
|---|---|---|
| 主题模式 | 跟随系统（系统浅色） | `ours_2.0.520_appearance_initial.png`（跟随系统段高亮 `#795548`，浅色/深色段 `#E2E2E2`）；`ours_2.0.520_appearance_initial.xml` |
| 配色风格 | **关闭（内置色板）** | `ours_2.0.520_appearance_initial_scrolled.png`、`ours_2.0.520_restored_final_colorstyle_check.xml`（`content-desc="配色风格\n关闭（内置色板）"`） |
| 色板（预设行） | 自定义（`def`，末尾项） | 初始可见的「动态取色/草野/柠檬/黑白」均无勾选描边；恢复时选中「自定义」后截图与初始逐像素 0 差异（见 §4.6），与 2.0.519 验收记录一致 |
| 纯黑深色模式 | 关 | XML `checked="false"` |
| 页面背景 | `#F5F5F5` | 像素采样 `(20,300)` |

证据：`ours_2.0.520_appearance_initial.png` / `.xml`、`ours_2.0.520_appearance_initial_scrolled.png`。

---

## 四、实机操作与实测结果

### 4.1 深色 + 配色风格=关闭（内置色板）+ 色板=自定义（def）—— 主判据

1. 点「深色」（bounds `[713,1194][978,1314]`）→ 页面变深色；截图确认深色段高亮 `#D9CFCE`、跟随系统段 `#646464`（Flutter Semantics 未把分段选中态写入 XML，`checked` 均为 false，故以截图高亮像素佐证）。
2. 纯黑开关处于关 → 截图 `ours_2.0.520_dark_default_amoled_off.png` + XML（`checked="false"`）。
3. 点纯黑开关（`[48,1656][1032,1872]` 行右侧，约 900,1764），等 2 秒 → 截图 `ours_2.0.520_dark_default_amoled_on.png` + XML（`checked="true"`）。

| 状态 | 页面背景 (20,300) | 卡片区 (60–1020, 1180–1320) | 全屏主色 top | 与「关」差异率 |
|---|---|---|---|---|
| 关 | `(16,20,24)` **`#101418`** | `#1D2024`（surfaceContainerLow） | `#101418` ×1,215,448 | — |
| 开 | `(0,0,0)` **`#000000`** | `#0A0A0A`（surfaceContainerLow） | `#000000` ×1,219,135、`#0A0A0A` ×459,935、`#121212` ×56,490 | **85.16%**（1,765,841 / 2,073,600 像素改变） |

判定：背景由 `#101418` 变为纯黑 `#000000`，卡片由 `#1D2024` 变为 `#0A0A0A`，并出现 `#121212` 层级，与 CHANGELOG 与参考版覆盖取值一致 → **PASS**。

### 4.2 内置预设色板「草野」（gr）抽验（配色风格仍为 关闭（内置色板））

点预设行「草野」（bounds `[288,1368][480,1644]`）后测开/关：

| 状态 | 背景 (20,300) | 全屏主色 top | 差异率 |
|---|---|---|---|
| 关（`checked="false"`） | `(18,20,14)` **`#12140E`** | `#12140E` ×1,215,448、`#1A1C16` ×459,879 | — |
| 开（`checked="true"`） | `(0,0,0)` **`#000000`** | `#000000` ×1,219,135、`#0A0A0A` ×459,873、`#121212` ×56,525 | **85.16%**（1,765,830 像素改变） |

判定：`#12140E → #000000`、卡片 `#1A1C16 → #0A0A0A`，与 `docs/R57_REFERENCE_BEHAVIOR_20261225.md` 参考版草野实测值（关 `#12140E`/`#1A1C16`，开 `#000000`/`#0A0A0A`）完全一致 → **PASS**。

### 4.3 浅色模式不受影响

在浅色 + 默认色板（def）下，先保持纯黑开截图（`ours_2.0.520_light_default_amoled_on.png`，XML `checked="true"`），再关纯黑截图（`ours_2.0.520_light_default_amoled_off.png`，XML `checked="false"`）：

| 状态 | 背景 (20,300) | 全屏主色 top | 差异 |
|---|---|---|---|
| 开 | `(245,245,245)` `#F5F5F5` | `#F5F5F5` ×1,215,480、`#F0F0F0` ×459,864 | — |
| 关 | `(245,245,245)` `#F5F5F5` | `#F5F5F5` ×1,215,480、`#F0F0F0` ×459,864 | 仅 0.631%（13,088 px），差异包围盒 `(816,1716)–(971,1811)`，即纯黑开关控件自身 |

判定：浅色背景/卡片零变化，差异只在开关旋钮区域 → **PASS（浅色不受影响）**。

### 4.4 参数化路径回归（配色风格=Tonal Spot（默认））

临时把「配色风格」由 关闭（内置色板）切到 `Tonal Spot（默认）`（参数化引擎）后，深色下测开/关：

| 状态 | 背景 (20,300) | 全屏主色 top | 差异率 |
|---|---|---|---|
| 关（`checked="false"`） | `(26,17,14)` `#1A110E` | `#1A110E` ×1,215,448、`#231A16` ×459,845 | — |
| 开（`checked="true"`） | `(0,0,0)` `#000000` | `#000000` ×1,219,135、`#0A0A0A` ×459,853、`#121212` ×56,448 | **85.16%**（1,765,868 像素改变） |

判定：公共层重构后参数化路径仍生效 → **PASS（无回归）**。

### 4.5 恢复初始状态

- 恢复动作：纯黑关（点击开关）、配色风格切回「关闭（内置色板）」、色板选回「自定义」、主题模式切回「跟随系统」。
- 校验：`ours_2.0.520_restored_final.png` 与 `ours_2.0.520_appearance_initial.png` 逐像素 **0 差异（0.0000%）**，背景 `#F5F5F5`；`ours_2.0.520_restored_final.xml` 中纯黑 `checked="false"`；`ours_2.0.520_restored_final_colorstyle_check.xml` 中 `配色风格=关闭（内置色板）`。
- 中途第一次恢复（`ours_2.0.520_restored.png`）同样与初始 0 差异。

---

## 五、结论

| 判据 | 期望 | 实测 | 结果 |
|---|---|---|---|
| 1. 默认配色风格（关闭/内置色板）+ 深色 + 纯黑开 | 背景 `#000000`；卡片 `#0A0A0A`/`#121212` | 背景 `#000000`；`#0A0A0A`、`#121212` | **PASS** |
| 2. 同场景纯黑关 | 恢复原深色 `#101418` 左右 | 背景 `#101418`、卡片 `#1D2024` | **PASS** |
| 3. 关→开像素有变化 | 差异率 > 0 | 85.16%（1,765,841 px） | **PASS** |
| 4. 另一内置色板（草野） | 开=`#000000`/`#0A0A0A`，关=`#12140E`/`#1A1C16` | 实测一致 | **PASS** |
| 5. 浅色不受影响 | 背景保持浅色 | `#F5F5F5` 不变，差异仅开关控件 | **PASS** |
| 6. 参数化路径无回归 | 开=`#000000`、关保留参数化深色 | `#1A110E → #000000`，差异 85.16% | **PASS** |
| 7. 恢复初始状态 | 与初始一致 | 逐像素 0 差异 | **PASS** |

**验收结论：R57 修复在实机（发布版 2.0.520+521）PASS。** 此前「默认配色风格（内置色板）下勾选纯黑开关像素零变化」的缺陷已消除；未发现回归或阻塞项。

---

## 六、证据清单（`docs/parity_shots/r57_ours_20261225/`）

截图（PNG，1080×1920，display 46 / phys `local:4619827526959437357`）：

- `ours_2.0.520_appearance_initial.png` — 初始外观页（跟随系统 / 关闭（内置色板）/ 纯黑关）
- `ours_2.0.520_appearance_initial_scrolled.png` — 初始向下滚动，显示「配色风格：关闭（内置色板）」
- `ours_2.0.520_dark_default_amoled_off.png` — 深色 + def，纯黑关（背景 `#101418`）
- `ours_2.0.520_dark_default_amoled_on.png` — 深色 + def，纯黑开（背景 `#000000`，差异 85.16%）
- `ours_2.0.520_light_default_amoled_on.png` / `ours_2.0.520_light_default_amoled_off.png` — 浅色 + def，纯黑开/关（背景均 `#F5F5F5`）
- `ours_2.0.520_dark_caoye_amoled_off.png` / `ours_2.0.520_dark_caoye_amoled_on.png` — 深色 + 草野，纯黑关/开
- `ours_2.0.520_dark_tonalspot_amoled_off.png` / `ours_2.0.520_dark_tonalspot_amoled_on.png` — 深色 + Tonal Spot（参数化），纯黑关/开
- `ours_2.0.520_restored.png` — 首次恢复后外观页
- `ours_2.0.520_restored_final.png` — 最终恢复后外观页（与初始逐像素一致）

XML（uiautomator，语义在 `content-desc`）：

- `ours_2.0.520_appearance_initial.xml`（纯黑 `checked="false"`）
- `ours_2.0.520_dark_default_amoled_off.xml`（`false`）/ `ours_2.0.520_dark_default_amoled_on.xml`（`true`）
- `ours_2.0.520_light_default_amoled_on.xml`（`true`）/ `ours_2.0.520_light_default_amoled_off.xml`（`false`）
- `ours_2.0.520_dark_caoye_amoled_off.xml`（`false`）/ `ours_2.0.520_dark_caoye_amoled_on.xml`（`true`）
- `ours_2.0.520_dark_tonalspot_amoled_off.xml`（`false`）/ `ours_2.0.520_dark_tonalspot_amoled_on.xml`（`true`）
- `ours_2.0.520_restored.xml`（`false`）、`ours_2.0.520_restored_final.xml`（`false`）
- `ours_2.0.520_restored_final_colorstyle_check.xml`（配色风格=关闭（内置色板））

其他：

- `pixel_analysis.txt` — 全场景像素采样/差异率原始输出
- `env_info.txt` — 设备、版本、display 映射与焦点窗口记录

---

## 七、说明与限制

- Flutter 的「主题模式」三段按钮未在 Android Semantics 中暴露选中态（XML 中 `checked` 恒为 false），本次以截图高亮像素（深色：选中段 `#D9CFCE` vs `#646464`；浅色：选中段 `#795548` vs `#E2E2E2`）与页面明暗像素共同确认；纯黑开关的 `checked` 在 XML 中可正常读取并已逐一记录。
- 我方「配色风格」语义为参数化引擎选择（`none` = 关闭（内置色板）），本轮主判据全程保持该值；「草野」是预设色板卡片（内置调色板），对应参考版文档中用来代表非参数化内置色板的预设，故作为第 4 步抽验。
- 整屏差异率 85.16% 低于参考版文档的 93.4%：被测页面不同（我方为外观页，含主题预览插图、色板控件、文字等不随纯黑变化的元素），判据以背景/卡片具体色值与差异显著为正为准。
- 本轮未修改任何源码，未执行 git commit；`git status` 仅新增 `docs/parity_shots/r57_ours_20261225/`（与本报告）。
