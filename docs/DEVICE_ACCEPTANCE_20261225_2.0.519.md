# 2.0.519+520 实机复验报告 —— 验收 B2（主题预设卡双色圆形色板）修复确认 + B1/B3 回归

- 验收日期：2026-12-25（03:52–03:59）
- 验收设备：MuMu 实例 0「Test2」，adb 端点 `192.168.100.63:5555`（Android 15，x86_64，1080×1920@480dpi，dpr=3）
- 被测包：`io.legado.flutter_legado` **2.0.519**（versionCode **520**，release）
- 修复提交：`2b4946e35e`（`fix(ui): 主题预设卡双色半圆色板尺寸塌缩（验收 B2）`）；版本递增提交 `ee4f81fc6d`
- 证据目录：`docs/evidence/batch56_2.0.519_b2/`
- 结论概览：**B2 PASS（双色圆形色板已渲染，像素级确认）**；回归 **B1 PASS / B3 PASS**；本轮无 FAIL、无阻塞

---

## 一、构建信息

### 1.1 构建命令与产物

实际脚本为 `flutter_legado/scripts/build-apk.ps1`（参数 `-Release`，须 pwsh 7）；与上轮一致：为携带三 ABI 并避免默认 adb 端点歧义，附加 `-BuildOnly -Targets "aarch64,armv7,x86_64"`，构建后手动 `adb install -r`。

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File flutter_legado/scripts/build-apk.ps1 \
  -Release -BuildOnly -Targets "aarch64,armv7,x86_64"
```

| 项 | 值 |
|---|---|
| 退出码 / Gradle 耗时 | 0 / `Running Gradle task 'assembleRelease'... 74.0s` |
| APK 路径 | `D:/OH-WorkSpace/LegadoTeam/legado/flutter_legado/build/app/outputs/flutter-apk/app-release.apk` |
| 大小 | 221,904,444 字节（211.6 MiB） |
| 文件 mtime | 2026-12-25 03:54:26 +0800 |
| SHA-256 | `46f0700368097b220b2574019344958e973692adcaf00229645c9bb8d3ed878b` |
| aapt badging | `package: name='io.legado.flutter_legado' versionCode='520' versionName='2.0.519'`，minSdk 24 / targetSdk 36 / compileSdk 36 |
| 静态分析 | `flutter analyze` → `No issues found! (ran in 12.5s)`，退出码 0（`analyze.log`） |
| 回归 Widget 测试 | `flutter test test/widget/theme_config_test.dart` → `+18: All tests passed!`，退出码 0（`theme_config_test.log`，含修复新增的「预设卡双色圆双半圆 48×48 渲染尺寸」用例） |

构建日志：`build.log`。

### 1.2 `.so` 复用（未重建，符合预期）

构建脚本指纹门禁输出（`build.log`）：

```
[Fingerprint] arm64-v8a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] armeabi-v7a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] x86_64 一致（指纹 2c28da5e37d27f35…）
>> FFI 面与源码均未变，复用现有 .so
=== FFI verify PASSED（FFI 面与 Rust 源码指纹一致，复用现有 .so） ===
[OK] arm64-v8a (meta: FRB hash + Rust 源码指纹一致)
[OK] armeabi-v7a (meta: FRB hash + Rust 源码指纹一致)
[OK] x86_64 (meta: FRB hash + Rust 源码指纹一致)
```

| ABI | jniLibs mtime | jniLibs SHA-256 | APK 内 stripped `.so` SHA-256 / 大小 | 与 2.0.518 比对 |
|---|---|---|---|---|
| arm64-v8a | 2026-12-25 02:46:46 | `a3cb757827d884f33dfa5f74d7e96ddde0d053b8d9427a660a7ac194076de0e6` | `e4534a0aebeaecfd4ef6768edac4250021f75c6cd9dcf3f35e3103e0276a3bce` / 38,081,752 | 完全一致 |
| armeabi-v7a | 2026-12-25 03:03:50 | `9781721c0fd1791be3635a8d6dfa838531fc5d4200577f3b88b8386047c85059` | `6f07b327ef5fe5a0db6aed71ac5cace53adf7cf1b5c3309beca4eac84e031c40` / 23,744,956 | 完全一致 |
| x86_64 | 2026-12-25 02:48:13 | `749365ffe902d72052de23c873fad9084be8c38e1a7b1efa069d33678bd0950c` | `29797da7b6ecae127a4e4d97e9d7bd5afe94cc694b93a2a7c7f881c3e7afb28f` / 42,351,336 | 完全一致 |

> 三份 APK 内 `.so` 与 2.0.518 验收（`docs/DEVICE_ACCEPTANCE_20261225_2.0.518.md` 第 1.2 节）所列哈希逐字节一致，jniLibs mtime 未变，证明构建期间未重编 Rust（Fingerprint=REUSE，verify PASSED）；本轮行为差异仅来自 Dart 侧 `2b4946e35e` 改动。

---

## 二、设备与安装

| 项 | 值 |
|---|---|
| 实例 / 端点 | MuMu 实例 0，`adb -s 192.168.100.63:5555` → `device`（本机 MuMu 自带 adb） |
| 系统 / 屏幕 | Android 15，x86_64，`wm size` 1080×1920，density 480（dpr=3） |
| 安装方式 | `adb install -r app-release.apk` → `Success: streamed 221904444 bytes` |
| 版本复核 | `versionName=2.0.519` / `versionCode=520`，`minSdk=24` / `targetSdk=36` |
| 升级保留 | `firstInstallTime=2026-11-15 08:15:16` 保留，`lastUpdateTime=2026-12-25 03:56:42` |
| 启动 | `am start -n io.legado.flutter_legado/io.legado.flutter.MainActivity`，书架页正常显示（书源/书籍数据保留） |
| 根包 | `mCurrentFocus=Window{72c565a u0 io.legado.flutter_legado/io.legado.flutter.MainActivity}`，全部证据截图根包均为 `io.legado.flutter_legado` |

### 显示 / 输入 / 截图映射（每次 force-stop 后重新查询，本轮实测）

| 项 | 值 |
|---|---|
| 应用窗口所在逻辑显示 | **displayId 7**（`dumpsys window windows` 中 `io.legado.flutter_legado/...MainActivity` 的 `mDisplayId=7`） |
| 截图用物理 uniqueId | **`4619827052952829958`**（`dumpsys display` 的 `mViewports`：`displayId=7, uniqueId='local:4619827052952829958'`） |
| 输入 | 一律 `input -d 7 ...`（实测导航：我的→设置→外观→横向滑动均生效） |
| 截图 | 一律 `exec-out screencap -p -d 4619827052952829958`（1080×1920，非空有效图） |
| 对照探针 | display 0（phys `4619827820427265280`）为桌面；display 8（phys `4619827621058019847`）为空视口；仅 display 7 呈现应用，已通过样本亮度/字节数核实（有效图 257,266 B，空视口 12,504 B） |

环境与清理实拍：`env_info.txt`、`cleanup.txt`。

---

## 三、复验结果总表

| # | 场景 | 通过标准 | 结果 | 关键证据 | 说明 |
|---|---|---|---|---|---|
| **B2** | 我的 → 设置 → 外观 → 主题预设区 | 每张卡内双色圆形色板：左右两半不同色（左 tertiaryContainer / 右 secondaryContainer）+ 中央 24dp 圆心 | **PASS** | `B2_preset_cards.png`、`B2_caoye_card_zoom.png`、`B2_preset_cards_zoom.png`、`B2_pixel_analysis.txt` | 修复生效：草野卡左半 `#BCECE7` 5954 px、右半 `#DCE7C8` 5954 px、圆心 `#4C662B` 3916 px；左右子区采样分别为 (188,236,231) 与 (220,231,200)；其余可见卡同样双色 |
| **B2-回归 B1** | 同页主题模式三段带图标 | 跟随系统 / 浅色 / 深色 三段均带图标 | **PASS** | `B1_theme_mode_icons.png`、`B2_preset_cards.png` | 「跟随系统」= 对比度圆、「浅色」= 太阳、「深色」= 月亮，选中段主色底（延续 2.0.518） |
| **B2-回归 B3** | 预设行末仍有「自定义」 | 行尾可见「自定义」卡且选中态正常 | **PASS** | `B3_custom_label.png`、`B3_row_end_ui_dump.txt` | 横滑至末尾：「隐海修会 / 乐队 / 透明 / 自定义」；「自定义」位于 [840,1368]-[1032,1644]，主色描边 + 对勾选中态，未受本次修改破坏 |

---

## 四、B2 修复确认详述（像素级证据）

### 4.1 场景与实拍

路径：应用书架页 → 底部「我的」→ 列表「设置」（外观 / 高级 / 阅读界面 / 备份 / 缓存）→ 「外观」。外观页首屏目标区域（UI dump：`B2_appearance_ui_dump.txt`）：

```
主题模式 [48,1008][1032,1158] android.view.View
跟随系统 [102,1194][423,1314] android.view.View
浅色 [435,1194][701,1314] android.view.View
深色 [713,1194][978,1314] android.view.View
动态取色 [48,1368][240,1644] android.view.View
草野 [288,1368][480,1644] android.view.View
柠檬 [528,1368][720,1644] android.view.View
黑白 [768,1368][960,1644] android.view.View
电子书 [1008,1368][1032,1644] android.view.View
```

拍照：`B2_preset_cards.png`（1080×1920，display 7 / phys `4619827052952829958`）。首次进入时主题状态为默认（主题模式「跟随系统」、调色板「自定义」选中），四张可见预设卡均未选中。

### 4.2 像素统计（`B2_pixel_analysis.txt`）

采样区域为每张卡 64dp 色块区 `y=1368..1560`（dpr=3 → 192×192 px）。

| 卡 | 左半（tertiaryContainer） | 右半（secondaryContainer） | 中心 24dp 圆心（primary） | 卡片底（surfaceContainer） |
|---|---|---|---|---|
| 动态取色 | `#EBDCFF` RGB(235,220,255) **5954 px**，bbox x72..143 y1392..1535（72×144） | `#D3E4F6` RGB(211,228,246) **5954 px**，bbox x144..215（72×144） | `#29638A` RGB(41,99,138) 3916 px，bbox 72×72 | `#EBEEF3` 18348 px |
| **草野** | **`#BCECE7` RGB(188,236,231) 5954 px**，bbox x=312..383 y=1392..1535（72×144） | **`#DCE7C8` RGB(220,231,200) 5954 px**，bbox x=384..455 y=1392..1535（72×144） | `#4C662B` RGB(76,102,43) 3916 px，bbox x348..419 y1428..1499（72×72） | `#EEEFE3` 18348 px |
| 柠檬 | `#C5ECCE` RGB(197,236,206) 5954 px，72×144 | `#EEE2BC` RGB(238,226,188) 5954 px，72×144 | `#6D5E0F` RGB(109,94,15) 3916 px，72×72 | `#F4EDDF` 18348 px |
| 黑白 | `#777375` RGB(119,115,117) 5956 px，72×144 | `#E2DFDE` RGB(226,223,222) 5954 px，72×144 | `#5C5C5C` RGB(92,92,92) 3932 px，72×72 | `#F1EDEC` 18348 px |

几何与期望完全吻合（dpr=3）：48dp 双色圆 → 144 px 直径；左半 24dp=72 px 宽、48dp=144 px 高；右半同尺寸紧贴（x=383/384 分界）；中央 24dp 圆心 72×72 px。两半色块面积各约 5954 px，与 π×72²/2 − π×36²/2 ≈ 6107 px 扣除抗锯齿边缘后高度一致。

### 4.3 子区采样（只靠直方图不够时的旁证）

| 子区（像素坐标） | 采样结果（主色） |
|---|---|
| 草野左半环 `(316..346, 1440..1490)` | RGB(188,236,231) = `#BCECE7`，**1498 / 1500 px** |
| 草野右半环 `(420..452, 1440..1490)` | RGB(220,231,200) = `#DCE7C8`，**1598 / 1600 px** |
| 草野圆心 `(352..416, 1432..1496)` | RGB(76,102,43) = `#4C662B` 为主（3644 / 4096 px），边缘为左右两半色 |

左右子区颜色明确不同，且与 `md3_colors.dart` 中 `gr`（草野）调色板 `tertiaryContainer=0xFFBCECE7` / `secondaryContainer=0xFFDCE7C8` / `primary=0xFF4C662B` 精确一致。

### 4.4 与 2.0.518 失败证据对照

`docs/evidence/batch55_2.0.518_acceptance/B2_pixel_analysis.txt`（上一轮）：

```
期望双色半圆颜色 RGB(220, 231, 200) 像素数: 0
期望双色半圆颜色 RGB(188, 236, 231) 像素数: 0
非卡片底色像素 bbox: (348, 419, 1428, 1499) 宽 72 高 72
```

本轮（`B2_pixel_analysis.txt`）：同色像素数 **各 5954**，包围盒 144×144 的双色圆 + 中央 72×72 圆心。**B2 由 FAIL 转 PASS**。

### 4.5 视觉证据

- `B2_caoye_card_zoom.png`（草野卡 3× 放大）：左半浅青、右半浅绿、中央深绿圆心，边界清晰无塌缩；卡下为「草野」名称。
- `B2_preset_cards_zoom.png`（整行 2× 放大）：动态取色 / 草野 / 柠檬 / 黑白 四张可见卡均为双色圆。
- 行尾复核（`B3_custom_label.png`）：隐海修会 `#B3EBFF|#D9E2FF`、乐队 `#DCE1FF|#FFD9DF`、透明左右均为 `#FBFBFB`（透明主题两容器色相同，属调色板设计，非缺陷）；「自定义」卡被选中，其 40dp 对勾覆盖层遮住圆形，符合选中态设计。

---

## 五、B1 / B3 回归详述

- **B1**（`B1_theme_mode_icons.png`，取自 `B2_preset_cards.png` y=980..1340）：主题模式三段相连，「跟随系统」带对比度圆图标（选中、主色底白字），「浅色」带太阳图标，「深色」带月亮图标。与 2.0.518 一致，无回归。
- **B3**（`B3_custom_label.png`、`B3_row_end_ui_dump.txt`）：在预设行上四次 `input -d 7 swipe 950 1464 180 1464 250` 滑至末尾，dump 显示：

```
千禧年 [48,1368][72,1644]
隐海修会 [120,1368][312,1644]
乐队 [360,1368][552,1644]
透明 [600,1368][792,1644]
自定义 [840,1368][1032,1644]
```

「自定义」仍位于预设行末尾，标签在卡下，卡片主色描边 + 对勾选中态；未被本次 `ClipOval`/`SizedBox` 改动破坏。随后四次反向 swipe 将预设行滚回首屏（`动态取色` / `草野` 回到原位），未触发卡片点击/选中变更。

---

## 六、设备恢复确认

| 项 | 实测结果（`cleanup.txt`） |
|---|---|
| 系统夜间模式 | `cmd uimode night auto` → `Night mode: auto`（结束复核仍 `auto`） |
| 应用进程 | `am force-stop io.legado.flutter_legado` → `ps -A \| grep -c flutter_legado` = **0**；`mCurrentFocus=Window{6c3f3e3 u0 com.microsoft.launcher/com.microsoft.launcher.Launcher}` |
| `/sdcard/*.xml` | `rm -f /sdcard/ui.xml` 后 `ls /sdcard/*.xml` → `No such file or directory` |
| 预设行位置 | 已滑回首屏（`动态取色`、`草野` 可见于初始坐标） |
| 主题 / 外观状态 | 本轮未点击任何预设卡或切换项；主题保持默认（跟随系统 + 自定义选中），与上轮 B5 恢复默认后状态一致 |
| 测试任务 / 主题 / 备份 | 本轮未创建定时任务、未保存主题、未运行备份任务（未执行写入类操作），无新增待清理数据 |
| 应用版本 | 仍为 **2.0.519 / 520**，`firstInstallTime=2026-11-15 08:15:16` 保留 |
| adb 身份 | 全程常规 `adb shell`，`id` = `uid=2000(shell)`（本轮未使用 adb root） |
| 根包 | 最后前台应用为 `io.legado.flutter_legado`；force-stop 后前台为 `com.microsoft.launcher/.Launcher` |

> 备注：`ls /data/user/0/.../app_flutter/backup/` 以 shell 身份返回 Permission denied（本轮未 root）；本轮未产生备份文件，无需清理。

---

## 七、结论与未证明项

1. **构建**：2.0.519+520 release APK 构建成功（退出码 0，Gradle 74.0s），aapt 校验 `versionName=2.0.519 / versionCode=520`，SHA-256 `46f07003…ed878b`，大小 221,904,444 字节；三 ABI `.so` 与 2.0.518 逐字节一致（REUSE，verify PASSED）；`flutter analyze` 零诊断；`theme_config_test.dart` 18/18 通过。
2. **安装**：`install -r` 成功，设备版本 2.0.519/520 复核通过，数据保留（`firstInstallTime` 未变）。
3. **B2（上轮唯一 FAIL）→ PASS**：草野卡像素级证明双色圆形色板已真实渲染——左半 `#BCECE7` 5954 px / 右半 `#DCE7C8` 5954 px（各 72×144 px = 24dp×48dp），中央 `#4C662B` 圆心 72×72 px（24dp）；左右子区采样各 1498/1500 与 1598/1600 px；同屏可见的 动态取色/柠檬/黑白 也均为双色，与 2.0.518 的 0 px 形成明确对照。
4. **回归**：B1 三段图标完好（PASS）；B3 行尾「自定义」及选中态完好（PASS）。
5. **未证明/限制**：本轮仅复验 B2 与 B1/B3 回归，未重跑 A/C/D 组及全量 `flutter test`（上轮各 PASS 项行为路径未改动）；「透明」主题左右两半同色属调色板定义（`#FBFBFB`），不作为双色判据；其余未滚入视野的预设卡未逐张做像素统计（可见的 7 张已覆盖）。

---

## 八、证据清单（`docs/evidence/batch56_2.0.519_b2/`）

| 文件 | 说明 |
|---|---|
| `B2_preset_cards.png` | 外观页首屏整屏实拍（display 7 / phys `4619827052952829958`，1080×1920） |
| `B2_caoye_card_zoom.png` | 「草野」卡 3× 放大（624×888） |
| `B2_preset_cards_zoom.png` | 预设行 2× 放大（2040×620） |
| `B2_pixel_analysis.txt` | 四卡色彩直方图 / 包围盒 / 子区采样 / 旧证据对照 |
| `B2_appearance_ui_dump.txt` | 外观页 UI dump 文本（坐标依据） |
| `B1_theme_mode_icons.png` | 主题模式三段图标截图（1080×360） |
| `B3_custom_label.png` | 预设行末尾「自定义」截图（1080×1920） |
| `B3_row_end_ui_dump.txt` | 行尾 UI dump（含「自定义」坐标） |
| `build.log` | 构建全量日志（Fingerprint / FFI verify / Gradle） |
| `analyze.log` | `flutter analyze` 输出 |
| `theme_config_test.log` | `theme_config_test.dart` 18 项通过日志（含修复新增 B2 用例） |
| `env_info.txt` | 设备 / 包版本 / 焦点 / 显示视口 / 夜间模式采集 |
| `cleanup.txt` | 恢复确认终端输出（含 `id`） |
| `metadata.txt` | 证据 PNG 字节 / IHDR / 亮度元数据 |
