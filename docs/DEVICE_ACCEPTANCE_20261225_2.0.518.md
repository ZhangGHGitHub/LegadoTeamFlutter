# 2.0.518+519 实机验收报告 —— A 组 R54 / B 组 R55 / C 组 R51 / D 组 R53-A

- 验收日期：2026-12-25（03:20–03:42）
- 验收设备：MuMu 实例 0「Test2」，adb 端点 `192.168.100.63:5555`（Android 15，x86_64，1080×1920@480dpi）
- 被测包：`io.legado.flutter_legado` **2.0.518**（versionCode **519**，release）
- 证据目录：`docs/evidence/batch55_2.0.518_acceptance/`
- 结论概览：**10 项中 9 PASS、1 FAIL**（B2「双色圆形色板」未渲染，只显示单色圆心）；A1 慢拖生效、B5 恢复默认生效且不影响已保存主题、D2 备份真实落盘。

---

## 一、构建信息

### 1.1 构建命令与产物

实际脚本为 `flutter_legado/scripts/build-apk.ps1`（参数 `-Release`，须 pwsh 7）；本轮为携带三 ABI 并避免默认 adb 端点歧义，附加 `-BuildOnly -Targets "aarch64,armv7,x86_64"`，构建后手动 `adb install -r`。

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File flutter_legado/scripts/build-apk.ps1 \
  -Release -BuildOnly -Targets "aarch64,armv7,x86_64"
```

| 项 | 值 |
|---|---|
| 退出码 / Gradle 耗时 | 0 / `Running Gradle task 'assembleRelease'... 84.7s` |
| APK 路径 | `D:\OH-WorkSpace\LegadoTeam\legado\flutter_legado\build\app\outputs\flutter-apk\app-release.apk` |
| 大小 | 221,904,408 字节（211.6 MiB） |
| 文件 mtime | 2026-12-25 03:22:36 +0800 |
| SHA-256 | `522ac590ceccd6e54a7744fb3a52c6f83a5085bb306b99d9fcff640f313d58f9` |
| aapt badging | `package: name='io.legado.flutter_legado' versionCode='519' versionName='2.0.518'`，minSdk 24 / targetSdk 36 / compileSdk 36 |
| 静态分析 | `flutter analyze` → `No issues found! (ran in 13.0s)`，退出码 0（`analyze.log`） |
| 全量测试 | `flutter test` → `03:11 +6326 ~1: All tests passed!`，退出码 0（`flutter_test.log`） |

构建日志：`build.log`；环境/哈希明细：`env_info.txt`。

### 1.2 `.so` 复用（未重建，符合预期）

构建脚本指纹门禁输出（`build.log`）：

```
[Fingerprint] arm64-v8a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] armeabi-v7a 一致（指纹 2c28da5e37d27f35…）
[Fingerprint] x86_64 一致（指纹 2c28da5e37d27f35…）
>> FFI 面与源码均未变，复用现有 .so
=== FFI verify PASSED（FFI 面与 Rust 源码指纹一致，复用现有 .so） ===
```

| ABI | jniLibs mtime | jniLibs SHA-256 | quickjs | rustFingerprint | APK 内 stripped `.so` SHA-256 / 大小 |
|---|---|---|---|---|---|
| arm64-v8a | 2026-12-25 02:46:46 | `a3cb757827d884f33dfa5f74d7e96ddde0d053b8d9427a660a7ac194076de0e6` | true | 2c28da5e37d27f35… | `e4534a0aebeaecfd…` / 38,081,752 |
| armeabi-v7a | 2026-12-25 03:03:50 | `9781721c0fd1791be3635a8d6dfa838531fc5d4200577f3b88b8386047c85059` | false（按 P2-24/P2-25 故意不带 quickjs） | 2c28da5e37d27f35… | `6f07b327ef5fe5a0…` / 23,744,956 |
| x86_64 | 2026-12-25 02:48:13 | `749365ffe902d72052de23c873fad9084be8c38e1a7b1efa069d33678bd0950c` | true | 2c28da5e37d27f35… | `29797da7b6ecae12…` / 42,351,336 |

APK 内三份 stripped `.so` 与 `build/app/intermediates/stripped_native_libs/release/...` 逐字节一致（同 SHA-256），构建期间未重编 Rust（Fingerprint=REUSE，verify PASSED）；本轮行为差异仅可能来自 Dart 侧改动。

---

## 二、设备与显示

| 项 | 值 |
|---|---|
| 实例 | MuMu index 0「Test2」，`is_android_started=true`，`adb_port` 信息不作为连接依据 |
| adb 端点 | `192.168.100.63:5555`（MuMu 自带 adb 实测 `device`） |
| 系统 / 屏幕 | Android 15，x86_64，`wm size` 1080×1920，density 480（dpr=3） |
| 被测包 | `io.legado.flutter_legado`，versionName **2.0.518** / versionCode **519**，release |
| 覆盖安装 | `adb install -r` → `Success: streamed 221904408 bytes`；`firstInstallTime=2026-11-15 08:15:16` 保留，`lastUpdateTime=2026-12-25 03:23:24` |
| shell 身份 | 常规 `adb shell` uid=2000(shell)（非 root、无 su）；D2 验证备份文件存在时临时 `adb root`（uid=0）读取，结束已 `adb unroot` 恢复 uid=2000 |
| 根包 | 全部证据截图根包均为 `io.legado.flutter_legado` |

### 显示 / 输入 / 截图映射（每次 force-stop 后重新查询）

| 会话 | logical displayId | 截图 physical uniqueId（`screencap -d`） | 覆盖证据 |
|---|---|---|---|
| 会话 1（安装后首启） | **4** | `4619827144452474627` | A1/A2、B1–B5、C1_before_exit / C1_after_reenter、D1、D2 |
| 会话 2（第一次 force-stop 重启） | **5** | `4619826948029188612` | C1_after_relaunch、C1_cleanup_tasks_deleted |
| 会话 3（补采 B5 书籍详情页标题） | **6** | `4619827203584079877` | B5_section_headers_bookdetail_eye.png / .txt |

输入一律 `input -d <logicalId> ...`；截图一律 `exec-out screencap -p -d <physicalUniqueId>`（logical id 会返回 56 字节空图）。

### 证据文件元数据（字节 / IHDR / lum / 显示会话 / 根包）

命令：`python .tmp/qa55/img_meta.py docs/evidence/batch55_2.0.518_acceptance`（全量输出见 `metadata.txt`）。根包均为 `io.legado.flutter_legado`；除标注会话 2/3 外均为会话 1（logical 4 / phys `4619827144452474627`）。

| 文件 | 会话 | logical | physId | 字节 | IHDR | lum |
|---|---|---|---|---|---|---|
| `A1_before.png` | 1 | 4 | 4619827144452474627 | 372,005 | 1080x1920 bit=8 ctype=6 | 232.3 |
| `A1_slow_drag.png` | 1 | 4 | 4619827144452474627 | 371,762 | 1080x1920 bit=8 ctype=6 | 232.2 |
| `A2_before.png` | 1 | 4 | 4619827144452474627 | 372,005 | 1080x1920 bit=8 ctype=6 | 232.3 |
| `A2_fast_drag.png` | 1 | 4 | 4619827144452474627 | 371,762 | 1080x1920 bit=8 ctype=6 | 232.2 |
| `B1_theme_mode_icons.png` | 1 | 4 | 4619827144452474627 | 98,571 | 1080x1920 bit=8 ctype=6 | 234.7 |
| `B2_preset_cards.png` | 1 | 4 | 4619827144452474627 | 98,571 | 1080x1920 bit=8 ctype=6 | 234.7 |
| `B2_preset_cards_zoom.png` | 1 | 4 | 4619827144452474627 | 88,867 | 1920x700 bit=8 ctype=2 | 229.5 |
| `B3_custom_label.png` | 1 | 4 | 4619827144452474627 | 101,214 | 1080x1920 bit=8 ctype=6 | 233.8 |
| `B4_dynamic_selected.png` | 1 | 4 | 4619827144452474627 | 101,552 | 1080x1920 bit=8 ctype=6 | 221.5 |
| `B4_preset_caoye_selected.png` | 1 | 4 | 4619827144452474627 | 101,859 | 1080x1920 bit=8 ctype=6 | 236.1 |
| `B4_wallpaper_switch_on.png` | 1 | 4 | 4619827144452474627 | 198,216 | 1080x1920 bit=8 ctype=6 | 220.3 |
| `B5_after_restore_custom_selected.png` | 1 | 4 | 4619827144452474627 | 101,214 | 1080x1920 bit=8 ctype=6 | 233.8 |
| `B5_after_restore_toast.png` | 1 | 4 | 4619827144452474627 | 232,133 | 1080x1920 bit=8 ctype=6 | 218.0 |
| `B5_after_restore_top.png` | 1 | 4 | 4619827144452474627 | 98,990 | 1080x1920 bit=8 ctype=6 | 234.8 |
| `B5_bottom_restore_card.png` | 1 | 4 | 4619827144452474627 | 238,974 | 1080x1920 bit=8 ctype=6 | 233.5 |
| `B5_restore_confirm_dialog.png` | 1 | 4 | 4619827144452474627 | 212,503 | 1080x1920 bit=8 ctype=6 | 141.4 |
| `B5_saved_theme_after_restore.png` | 1 | 4 | 4619827144452474627 | 140,214 | 1080x1920 bit=8 ctype=6 | 142.5 |
| `B5_saved_theme_before.png` | 1 | 4 | 4619827144452474627 | 148,502 | 1080x1920 bit=8 ctype=6 | 143.4 |
| `B5_section_headers_bookdetail_eye.png` | **3** | **6** | **4619827203584079877** | 178,321 | 1080x1920 bit=8 ctype=6 | 232.7 |
| `B5_section_headers_eye_blur.png` | 1 | 4 | 4619827144452474627 | 202,808 | 1080x1920 bit=8 ctype=6 | 233.2 |
| `C1_after_reenter.png` | 1 | 4 | 4619827144452474627 | 88,817 | 1080x1920 bit=8 ctype=6 | 241.2 |
| `C1_after_relaunch.png` | **2** | **5** | **4619826948029188612** | 115,207 | 1080x1920 bit=8 ctype=6 | 240.6 |
| `C1_before_exit.png` | 1 | 4 | 4619827144452474627 | 88,817 | 1080x1920 bit=8 ctype=6 | 241.2 |
| `C1_cleanup_tasks_deleted.png` | **2** | **5** | **4619826948029188612** | 74,058 | 1080x1920 bit=8 ctype=6 | 229.5 |
| `D1_debug_dialog.png` | 1 | 4 | 4619827144452474627 | 198,030 | 1080x1920 bit=8 ctype=6 | 178.3 |
| `D1_after_run_row.png` | 1 | 4 | 4619827144452474627 | 88,645 | 1080x1920 bit=8 ctype=6 | 241.2 |
| `D1_task_created.png` | 1 | 4 | 4619827144452474627 | 62,902 | 1080x1920 bit=8 ctype=6 | 229.6 |
| `D2_after_run_row.png` | 1 | 4 | 4619827144452474627 | 130,557 | 1080x1920 bit=8 ctype=6 | 227.1 |
| `D2_debug_dialog.png` | 1 | 4 | 4619827144452474627 | 159,580 | 1080x1920 bit=8 ctype=6 | 179.5 |

---

## 三、4 组逐项结果表

| 组 | # | 场景 | 结果 | 关键证据 | 说明 |
|---|---|---|---|---|---|
| A | A1 | 长按选「天」→ 拖末端手柄 57px / **1500ms** | **PASS** | `A1_before.png`、`A1_slow_drag.png` | 选区「天」→「**天黄**」，仍 3/6 页；慢拖生效（修复前不变） |
| A | A2 | 同位置拖 57px / **600ms** | **PASS** | `A2_before.png`、`A2_fast_drag.png` | 选区「天」→「**天黄**」，无回归 |
| B | B1 | 主题模式三段带图标 | **PASS** | `B1_theme_mode_icons.png` | 跟随系统=对比度圆 / 浅色=太阳 / 深色=月亮，三段相连 |
| B | B2 | 主题预设卡：近方卡 + **双色圆形色板**，名称在卡下，横向滚动 | **FAIL** | `B2_preset_cards.png`、`B2_preset_cards_zoom.png`、`B2_pixel_analysis.txt` | 近方卡 / 名称在卡下 / 横向滚动均通过；**双色圆形色板未渲染**（只见 24dp 单色圆心）。详见第五节 |
| B | B3 | 预设「自定义」命名 | **PASS** | `B3_custom_label.png` | 预设行末尾出现「**自定义**」（原「默认」），选中态为主色描边 + 对勾 |
| B | B4 | 动态取色卡（首张）+ 点击后「跟随壁纸配色」同步开 | **PASS** | `B4_dynamic_selected.png`、`B4_wallpaper_switch_on.png`、`B4_switch_state_on.txt` | 预设行第一张为「动态取色」；点击后选中态生效、主题色切换为 Material You 取色；`跟随壁纸配色` Switch **checked=true** |
| B | B5 | 分区结构（约 6 个标题）+ 页尾「恢复默认主题配置」；确认后回默认且不影响已保存主题 | **PASS** | `B5_bottom_restore_card.png`、`B5_restore_confirm_dialog.png`、`B5_after_restore_toast.png`、`B5_after_restore_top.png`、`B5_after_restore_custom_selected.png`、`B5_saved_theme_before.png`、`B5_saved_theme_after_restore.png`、`B5_section_headers_*.png` | 6 个分区标题；页尾卡片存在；确认框 +「已恢复默认主题配置」；主题回 跟随系统 + 自定义选中 + 壁纸配色关闭；测试保存的主题 `QA_B55` 恢复前后均在 |
| C | C1 | 运行自动任务 → 退出再重进页面 | **PASS** | `C1_before_exit.png`、`C1_after_reenter.png`、`C1_after_relaunch.png` | 运行「更新书源」任务后行显示 `上次运行: 2026-12-25 03:36:04 · [FAIL] 更新书源失败：共校验 1 …`；退出重进仍显示（前两者字节/亮度一致）；进一步 force-stop 重启应用后仍在，证明已落库 |
| D | D1 | 运行「更新书源」任务（无 sourceUrl → 校验全部书源） | **PASS** | `D1_debug_dialog.png`（同 `.tmp` 实拍见下）、`D1_after_run_row.png` | 返回真实结果：`更新书源失败：共校验 1 个书源，0 个通过，1 个失败（QA25 段评源：搜索链接规则为空）`，`Elapsed: 0ms`；不再报「尚未实现」 |
| D | D2 | 运行「备份」任务 | **PASS** | `D2_debug_dialog.png`、`D2_after_run_row.png`、`D2_backup_ls.txt` | 返回 `备份完成：/data/user/0/io.legado.flutter_legado/app_flutter/backup/legado_backup_1798141029866.json`；文件真实存在（20,652 字节，2026-12-25 03:37:09），JSON 含 `version/backupTime/books` |

> D1/D2 的调试弹窗截图各自为对应任务的同一次运行实拍；D1 结果文字（`更新书源失败：共校验 1 个书源，0 个通过，1 个失败（QA25 段评源：搜索链接规则为空）`）在 `D1_debug_dialog.png` 中可逐字复核，同时行内摘要见 `D1_after_run_row.png`。

---

## 四、A 组实机过程（R54）

- 打开 `big_gbk_cn`，第 3/6 页，正文第 2 行「天黄叶…」，页脚 `big_gbk_cn 3/6 62.5%`。
- 长按第 2 行「天」（物理 90,215，`input swipe 90 215 90 215 800`）→ 选区仅「**天**」，两只 pin 圆心约 (72,296)/(125,296)（`A1_before.png`，与 `A2_before.png` 字节一致）。
- **A1**：`input swipe 125 296 182 296 1500` → 选区变为「**天黄**」（灰色高亮覆盖两字，末端 pin 跟随），浮条重新出现，仍 3/6 页（`A1_slow_drag.png`）。慢拖生效。
- 点击页面空白清选区（`input tap 540 1780`），再长按「天」重置；**A2**：`input swipe 125 296 182 296 600` → 同样「**天黄**」（`A2_fast_drag.png`）。快拖无回归。

## 五、B 组实机过程（R55）与 B2 失败详述

### 5.1 通过项

- **B1**：外观页顶部「主题模式」三段：跟随系统（对比度圆）、浅色（太阳）、深色（月亮），选中段为主色底（`B1_theme_mode_icons.png`）。
- **B3**：预设行横向滑到末尾，可见「**自定义**」卡（主色描边 + 对勾选中态），标签位于卡下；`B3_custom_label.png`。
- **B4**：预设行首张为「**动态取色**」（`B1_theme_mode_icons.png`）；点击后该卡显示主色描边与对勾，整页主题色切换为动态取色（顶部栏/强调色变为紫调），`B4_dynamic_selected.png`。随后向下滚动到「跟随壁纸配色」项，UI dump 该 `android.widget.Switch` 为 **`checked="true"`**，截图 `B4_wallpaper_switch_on.png`、文本 `B4_switch_state_on.txt`。
  - 辅助观察：改选固定预设「草野」后，同一 Switch 在当轮 dump 中为 `checked="false"`（反向联动成立；该次 dump 未单独落盘）。
- **B5**：
  - 页尾存在独立卡片「**恢复默认主题配置** / 恢复外观页设置，不影响已保存主题和封面」（`B5_bottom_restore_card.png`）。
  - 点击弹出确认框，标题「恢复默认主题配置」，正文说明「已保存的主题、封面图集和书籍封面不会被删除」，按钮「取消 / 重置」（`B5_restore_confirm_dialog.png`）。
  - 点「重置」后底部提示「**已恢复默认主题配置**」（`B5_after_restore_toast.png`）；顶部回到默认棕色主题、主题模式选中「跟随系统」（`B5_after_restore_top.png`），预设行末尾「自定义」重新选中（`B5_after_restore_custom_selected.png`）。
  - 恢复前后「主题管理」对话框均列出预先保存的 `QA_B55 白天主题`（`B5_saved_theme_before.png` / `B5_saved_theme_after_restore.png`），证明恢复默认不影响已保存主题。
  - 分区标题共 **6 个**：主题模式（`B1_theme_mode_icons.png`）、主界面（`B4_wallpaper_switch_on.png` / `B4_switch_state_on.txt`）、书籍详情页 + 护眼模式（`B5_section_headers_bookdetail_eye.png` / `.txt`）、模糊效果 + 容器设置（`B5_section_headers_eye_blur.png` / `B5_section_headers_dump.txt`）。

### 5.2 B2 失败详述（唯一失败项）

**场景**：我的 → 设置 → 外观，主题预设卡行（首屏）。

| 子要求 | 判定 | 实拍 |
|---|---|---|
| 近方卡（圆角方卡） | PASS | 每张卡为 64dp 圆角方形底色块（`B2_preset_cards.png`） |
| 名称在卡下 | PASS | 「动态取色 / 草野 / 柠檬 / 黑白 / 电子书 … 自定义」标签位于色块下方 |
| 横向滚动 | PASS | 一行横滑，可见 13+1 张卡，末尾为「自定义」 |
| **双色圆形色板** | **FAIL** | 卡片内只显示一个 **24dp 单色圆心**，外围 48dp 双半圆（tertiaryContainer/secondaryContainer）完全不可见 |

**期望行为**（参考版 3.26.19，`docs/parity_shots/ref_2.0.514_round2_20261128/ref_3.26.19_appearance_top.png`）：每张预设卡内是 48dp 双色圆形色板（左右两半取不同容器色），中央叠 24dp primary 圆心；例如「草野」左半浅青、右半浅绿。

**实际行为**（`B2_preset_cards.png`、`B2_preset_cards_zoom.png`）：所有卡片内仅有单一颜色的实心圆点，卡片底色为单一 surfaceContainer；无左右双色分半。

**像素级证据**（`B2_pixel_analysis.txt`，取自 `B2_preset_cards.png` 的「草野」卡区域 x 288–480, y 1368–1560）：

- 非卡片底色像素包围盒 72×72 px（= 24dp × dpr 3），即只有中央 primary 圆心；
- 期望的左/右半圆颜色 `RGB(188,236,231)`（`0xFFBCECE7`，tertiaryContainer，左半）与 `RGB(220,231,200)`（`0xFFDCE7C8`，secondaryContainer，右半）像素数均为 **0**；
- 卡片区域颜色主体仅 `RGB(238,239,227)`（surfaceContainer，30,568 px）与 `RGB(76,102,43)`（primary 圆心，3,916 px）。

**定位线索（仅描述，未改代码）**：实现位于 `flutter_legado/lib/src/screens/theme_config_screen.dart:3273-3282`，结构为 `SizedBox(48,48) > Stack > ClipOval > Row > [Expanded(ColoredBox(color: tertiary)), Expanded(ColoredBox(color: secondary))]`。这里 `ColoredBox` 无子节点，在 `Stack` 的宽松高度约束下按最小尺寸布局，高度塌缩为 0，双半圆不绘制；只剩同层 24dp `DecoratedBox(shape: circle)` 圆心可见。修复方向：给两半圆一个确定的 48×48 尺寸（如 `SizedBox.expand`/`Container(height:48)` 或 `Positioned.fill`），使 48dp 双色圆实际绘制。该问题不影响 B1/B3/B4/B5，但 B2 判据明确要求「双色圆形色板」，故 B2 判 **FAIL**。

---

## 六、C 组与 D 组实机过程（R51 / R53-A）

### 6.1 C1（R51 落库）

1. 我的 → 定时任务（初始「暂无定时任务」）→ 右下角 `+` 新建 `QA_B55_UPD`（类型「更新书源」，cron `0 8 * * *`）→ 添加（`D1_task_created.png`）。
2. 长按该任务 → 立即运行（`input tap` 走同一菜单项）；列表行显示「**上次运行: 2026-12-25 03:36:04 · [FAIL] 更新书源失败：共校验 1 …**」（`C1_before_exit.png`）。
3. 返回「我的」→ 再进入「定时任务」：同样显示上次运行时间与结果（`C1_after_reenter.png`，与 `C1_before_exit.png` 字节/亮度完全一致）。
4. 进一步 `am force-stop io.legado.flutter_legado` → 重启应用 → 进入定时任务：两条任务的上次运行时间与结果仍从 DB 读出（`C1_after_relaunch.png`：`QA_B55_UPD … 上次运行: 2026-12-25 03:36:04 · [FAIL] 更新书源失败：共校验 1 …`；`QA_B55_BAK … 上次运行: 2026-12-25 03:36:59 · [OK] 备份完成：/data/user/0/io.l…`）。

结论：R51 手动运行结果落库 + 重启后可见，**PASS**。

### 6.2 D1（更新书源真实执行）

长按 `QA_B55_UPD` → 调试（执行并查看结果日志），调试弹窗记录：

```
[00:00.000] Running QA_B55_UPD
[00:00.000] type=updateSources cron=0 8 * * *
[00:00.001] script: updateSources()
[00:00.001] Executing...
[00:00.002] 更新书源失败：共校验 1 个书源，0 个通过，1 个失败
            (QA25 段评源：搜索链接规则为空)
[FAIL] Elapsed: 0ms
- 更新书源失败：共校验 1 个书源，0 个通过，1 个失败
  (QA25 段评源：搜索链接规则为空)
```

- 不再返回「尚未实现」；进入真实校验链，按现有书源逐条校验并汇总通过/失败数；
- 当前设备仅存 1 个书源「QA25 段评源」，其搜索链接规则为空，故真实结果为 1 失败并给出原因。该失败是书源数据原因而非执行器占位；
- 判定：**PASS**（未实现占位已消除，返回真实结果/失败原因）。成功路径（有效书源）本轮环境不具备，未验证。

### 6.3 D2（备份真实落盘）

长按 `QA_B55_BAK` → 立即运行 / 调试，调试弹窗记录：

```
[00:00.008] script: backup()
[00:00.008] Executing...
[00:00.009] Task completed
[OK] Elapsed: 0ms
- 备份完成：/data/user/0/io.legado.flutter_legado/app_flutter/backup/legado_backup_1798141029866.json
```

文件存在性校验（`D2_backup_ls.txt`；因 release 包非 debuggable 且 adb shell 为 uid 2000，临时 `adb root` 读取后已 `adb unroot`）：

```
## adb shell id
uid=0(root) ...
## ls -la /data/user/0/io.legado.flutter_legado/app_flutter/backup/
-rw------- 1 u0_a57 u0_a57   445 2026-11-15 08:16 legado_backup_1794701762007.json
-rw------- 1 u0_a57 u0_a57 20365 2026-12-25 03:36 legado_backup_1798141019011.json
-rw------- 1 u0_a57 u0_a57 20652 2026-12-25 03:37 legado_backup_1798141029866.json
## stat
.../legado_backup_1798141029866.json | 20652 bytes | 2026-12-25 03:37:09.864000000 +0800
## head
{ "version": 7, "backupTime": 1798141029866, "books": [ { "author": "QA作者", ...
```

- 结果含实际落盘路径，且该文件真实存在（20,652 字节），内容为合法 JSON（version 7 / backupTime / books）；
- 判定：**PASS**。（注：调试弹窗动作会再次执行任务并生成新文件，故目录中出现 03:36/03:37 两份本轮测试备份；均在清理阶段删除，保留 2026-11-15 的原有备份。）

---

## 七、设备恢复确认

应用侧收尾（appearance 已由 B5 恢复默认；测试保存主题已删除；测试任务已删除）：

| 项 | 实测结果 | 证据 |
|---|---|---|
| 系统夜间模式 | `cmd uimode night auto` → `Night mode: auto`（结束复核仍 auto） | 终端输出 |
| 应用进程 | `am force-stop io.legado.flutter_legado` → `ps -A \| grep -c flutter_legado` = **0**；`dumpsys window windows \| grep flutter_legado` 无输出，前台 `com.microsoft.launcher/.Launcher` | 终端输出 |
| `/sdcard/*.xml` | 删除 `/sdcard/ui.xml` 后 `ls /sdcard/*.xml` → No such file or directory | 终端输出 |
| 测试定时任务 | `QA_B55_UPD`、`QA_B55_BAK` 已删除，列表恢复「暂无定时任务」 | `C1_cleanup_tasks_deleted.png` |
| 测试保存主题 | `QA_B55` 删除后「主题管理」弹窗恢复「暂无保存的主题配置」 | 当轮 UI dump（未单独落盘） |
| 主题/外观 | B5 恢复默认：主题模式「跟随系统」、调色板「自定义」、`跟随壁纸配色` 关闭（dump 无 checked）；临时保存的 `QA_B55` 已删 | `B5_after_restore_custom_selected.png`、`B5_after_restore_top.png` |
| 测试备份文件 | 删除本轮产生的 `legado_backup_1798141019011.json` 与 `legado_backup_1798141029866.json`；目录仅余原有 `legado_backup_1794701762007.json`（445 B，2026-11-15） | 终端 ls 输出 |
| adb 身份 | `adb unroot` → `id` 恢复 `uid=2000(shell)` | 终端输出 |
| 版本 | 仍为 **2.0.518 / 519**，`firstInstallTime` 保持 2026-11-15 08:15:16 | 终端输出 |
| 阅读进度 | 所有阅读器截图均显示 `3/6 62.5%`，未翻页 | `A1_*.png`、`A2_*.png` |

> 备注：B2 的代码缺陷未由 QA 修改（按 QA 职责只报告）。另 `adb root` 为 MuMu 调试路径（`ro.debuggable=0` 但 adbd 接受 root），仅用于 D2 文件存在性只读校验，已恢复。

---

## 八、结论与未证明项

1. **A 组（R54）2/2 PASS**：慢拖 57px/1500ms 生效（天→天黄），快拖 600ms 照常（天→天黄）。
2. **B 组（R55）4/5 PASS、1 FAIL**：B1/B3/B4/B5 通过，B5 恢复默认有效且不删除已保存主题；**B2 双色圆形色板未渲染（只显示 24dp 单色圆心）**，需修复 `theme_config_screen.dart:3273-3282` 的双半圆绘制尺寸。
3. **C 组（R51）1/1 PASS**：手动运行结果写入 DB，退出重进与 force-stop 重启后仍显示。
4. **D 组（R53-A）2/2 PASS**：更新书源进入真实校验并返回真实失败原因（1 个书源失败：搜索规则为空）；备份真实写出 JSON 文件并返回实际路径（文件存在，20,652 字节）。
5. 未证明项：D1 的「全部通过」成功路径（设备仅有 1 个搜索规则为空的书源）；C1 的定时调度路径（本轮仅验证手动运行 + 重启持久化，符合判据）；B2 的修复后复验待编码侧修复后进行。
