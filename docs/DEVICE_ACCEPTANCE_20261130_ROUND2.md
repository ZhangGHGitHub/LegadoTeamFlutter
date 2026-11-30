# 2.0.516+517 实机重验报告 —— R49 手柄拖拽 / R52+R53 自动任务（5 项 FAIL 重验）

- 验收日期：2026-11-30（本轮 19:56–20:29）
- 验收设备：MuMu 实例 0「Test2」（Android 15，SM-G9900 伪装，1080×1920@480dpi）
- 被测包：`io.legado.flutter_legado` 2.0.516（versionCode 517，release 变体）
- 对照基线：`docs/DEVICE_ACCEPTANCE_20261130_R49_R50_R48.md`（2.0.515，6 PASS / 5 FAIL / 1 存疑）
- 证据目录：`docs/evidence/batch49_r49_acceptance_round2/`（43 张，全部本轮实拍）
- 结论概览：**5 项重验中 3 项转 PASS（A3/A7/A8）、2 项仍 FAIL（A2 部分达成、D1 部分达成）；3 项回归全部 PASS**
- 报告编写：QA 子代理 ｜ 2026-11-30

---

## 一、`.so` 重建（三 ABI 显式指定）

### 1.1 重建前（陈旧）

`rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"`（重建前）：

```
[Fingerprint] arm64-v8a Rust 源码已变更（.so 指纹 c5601c4bc8466f0e… ≠ 当前 59526506e46ff66e…）→ .so 陈旧，需重编
[Fingerprint] armeabi-v7a Rust 源码已变更（c5601c4bc8466f0e… ≠ 59526506e46ff66e…）→ 陈旧
[Fingerprint] x86_64 Rust 源码已变更（c5601c4bc8466f0e… ≠ 59526506e46ff66e…）→ 陈旧
DECISION=REBUILD fingerprint=59526506e46ff66e7525e75aea45cd710cae1fa0fe476e269fc9046d7b444a4b
```

重建前 jniLibs 三个 `.so` 的 mtime 均为 2026-11-23（19:05/19:07/19:09），确认是旧产物。

### 1.2 重建命令与耗时

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/build-android.ps1 \
  -Mode release -Targets "aarch64,armv7,x86_64"
```

- NDK：`D:\Android\ndk\28.2.13676358`
- FRB content hash：`192145144`
- 单 ABI 编译耗时：arm64 4m19s、armv7 3m06s、x86_64 约 2m40s；退出码 0
- feature：arm64/x86_64 带 quickjs；armv7 按脚本预设不带 quickjs（与 CI 一致）
- 日志：`.tmp/so_build_round2.log`（本地临时，未入库）

### 1.3 重建后指纹（必须 REUSE）

```
[Fingerprint] arm64-v8a 一致（指纹 59526506e46ff66e…）
[Fingerprint] armeabi-v7a 一致（指纹 59526506e46ff66e…）
[Fingerprint] x86_64 一致（指纹 59526506e46ff66e…）
DECISION=REUSE fingerprint=59526506e46ff66e7525e75aea45cd710cae1fa0fe476e269fc9046d7b444a4b
```

| ABI | 重建后 mtime | 大小（字节） | quickjs | rustFingerprint（.meta） |
|---|---|---|---|---|
| arm64-v8a | 2026-11-30 20:01:24 | 54,858,200 | true | 59526506e46ff66e… |
| armeabi-v7a | 2026-11-30 20:04:31 | 36,463,556 | false | 59526506e46ff66e… |
| x86_64 | 2026-11-30 20:07:05 | 55,580,000 | true | 59526506e46ff66e… |

三个 ABI 一致，`.so` 均为本轮新编，**DECISION=REUSE**。

---

## 二、APK 信息

构建命令（脚本实际位于 `flutter_legado/scripts/build-apk.ps1`，参数名是 `-Release` 而非 `-Mode release`；pwsh 7.7.0）：

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File flutter_legado/scripts/build-apk.ps1 \
  -Release -BuildOnly -Targets "aarch64,armv7,x86_64"
```

| 项 | 值 |
|---|---|
| APK 路径 | `D:\OH-WorkSpace\LegadoTeam\legado\flutter_legado\build\app\outputs\flutter-apk\app-release.apk` |
| 大小 | 221,658,232 字节（211.4 MiB） |
| 文件 mtime | 2026-11-30 20:10:49 |
| SHA-256 | `2aff2f95abed91ac2362445caed57c5a3e5c35f22d78d413f796dbe207c91f5e` |
| aapt badging | `versionName='2.0.516' versionCode='517'`，minSdk 24 / targetSdk 36 |
| 构建前指纹判定 | REUSE（脚本日志 `>> FFI 面与源码均未变，复用现有 .so`） |

### 2.1 APK 内 `.so` 新鲜度（防旧产物）

APK 内 zip 条目时间戳被 Gradle 固定为 1981-01-01（可复现构建），不能用作新鲜度证据，故改为**内容比对**：把 APK 内三个 `lib/<abi>/liblegado_ffi.so` 与 Gradle 本轮 20:09 生成的 `stripped_native_libs/release/...` 逐字节比对：

| ABI | APK 内大小 | APK 内 SHA-256 前缀 | 20:09 strip 产物前缀 | 结果 |
|---|---|---|---|---|
| arm64-v8a | 37,900,760 | `d4a11f26…` | `d4a11f26…` | **MATCH** |
| armeabi-v7a | 23,763,260 | `8ecda107…` | `8ecda107…` | **MATCH** |
| x86_64 | 42,293,992 | `45b578e8…` | `45b578e8…` | **MATCH** |

`stripped_native_libs/release` 的 mtime 为 20:09:21（来自 20:01–20:07 重建的 jniLibs），因此 APK 内三 ABI 确为刚重建的产物。

---

## 三、安装

- MuMu 实例 0，adb 端点实测 `192.168.100.63:5555`（`adb devices` 为 `device`）
- 安装前：versionName **2.0.515** / versionCode **516**，lastUpdateTime 2026-11-30 18:29:09
- 命令：`adb -s 192.168.100.63:5555 install -r <APK 绝对路径>` → `Success: streamed 221658232 bytes`
- 安装后：versionName **2.0.516** / versionCode **517**，lastUpdateTime 2026-11-30 20:11:36，firstInstallTime 2026-11-15 08:15:16（数据保留）

---

## 四、取证环境与方法

| 项 | 实测值 |
|---|---|
| 应用窗口 logical displayId | **4**（`dumpsys window windows`：`Window #0 io.legado.flutter_legado/... mDisplayId=4`） |
| 截图 display 标记（physId） | `-d 4619827144452474627`（`dumpsys display` 的 mViewports：displayId=4，`uniqueId='local:4619827144452474627'`，physicalPort=3） |
| 输入 | `input -d 4 tap/swipe/motionevent`（应用窗口在独立逻辑 display，必须带 `-d`） |
| 根包校验 | `uiautomator dump` → 根节点 `package="io.legado.flutter_legado"`（dump 文件已删除，`ls /sdcard/*.xml` 计数 0） |
| 截图格式 | 全部 1080×1920、bit_depth=8、color_type=6（RGBA）、灰度均值 136.7–242.7（无全黑帧）；逐文件字节/IHDR/lum 见第六节 |
| 拖动实现 | ①常规拖动：`input swipe ... 300ms`（连续插值，全程 <500ms，不会触发长按）；②帧序列：`input motionevent DOWN/MOVE/UP` 以 20px 小步、步间 30–40ms 连发（约 120ms 内越过起拖阈值，仍不触发长按）——**未使用「先长按 500ms 再拖」的工作路径** |
| 拖动阈值实测 | 有效起拖阈值约 54px（30px 拖动无任何变化，56–60px 起效），与 kTouchSlop(18dp×3) 相符 |

---

## 五、逐项结果

> 说明：A2/A3/A8 均在第 3/6 页同一条正文（`秋风萧瑟，落叶纷纷。少年提剑而…`）上完成；字号 20，字距约 57px；手柄圆心 y=710，位于行底下方。

| # | 场景 | 结果 | 证据（`docs/evidence/batch49_r49_acceptance_round2/`） | 备注 |
|---|---|---|---|---|
| **A2** | 长按选词后按住**末端**圆柄常规拖动 | **FAIL**（4 项中 3 项达成） | `A2_1_selected.png`（起手前：单选「，」，块 320–377，pin 317/380，浮条在）→ `A2_2_onset.png`（起手帧：选区/双 pin 保持，浮条已收起）→ `A2_3_mid.png`（拖动中：块 320–437，+1 字，浮条保持收起）→ `A2_4_release.png`（松手：块 320–504，end pin 508，start pin 317 未动，浮条重现，页脚仍 3/6）；1 字宽复核 `A2_5_retest_before.png` → `A2_6_retest_after.png` | **选区保持 PASS**；**起手端点不跳 PASS**（start pin 恒为 317）；**不翻页 PASS**（3/6 不变，无翻页动画）；**「拖约 1 字宽只扩展 1 字符」FAIL**：57px（=1.00 字距）快速常规拖动后块 58→185px、end pin 380→508，实际扩展 **2 个字符**（「，」→「，落叶」）。原因：pin 绘制位置 380 比当前字右缘 377 多 3px，拖 57px 落到下一字（叶）内 3px，选择按「包含指针下字符」吸附，故连带 落+叶 两字。同一手势阶梯拖动 60px 的中途帧为 +1 字（`A2_3_mid`），松手后 80px 才 +2——即扩展量在边界处有 ±1 不稳定 |
| **A3** | 长按选词后按住**起点**圆柄常规拖动（向左） | **PASS** | `A3_1_selected.png`（块 320–377，pin 317/380）→ `A3_2_onset.png`（选区/pin 保持，浮条收起）→ `A3_3_mid.png`（块 260–377，start pin 257）→ `A3_4_release.png`（块 257–377，start pin 253，end pin 380 未动，页脚 3/6） | 选区保持、end 端不跳、向左扩展**恰 1 字符**（「，」→「。，」）、不翻页；常规起手（300–600ms 连续小步）全程未清选区 |
| **A8** | 长按单个汉字，左右两只 pin 分别常规拖动 | **PASS** | 末端 pin：`A8_1a_before.png`（单选「少」，pin 636/699）→ `A8_1b_onset.png` → `A8_1c_mid.png`（块 640–756，end 759）→ `A8_1d_release.png`（块 640–823，end 827，start 636 未动，页脚 3/6）；起点 pin：`A8_2a_before.png` → `A8_2b_onset.png` → `A8_2c_mid.png`（块 580–696，start 576）→ `A8_2d_release.png`（块 576–696，start 572，end 699 未动，页脚 3/6） | **抓起点就是起点、抓终点就是终点，无串位**；两方向选区均保持、均不翻页。末端方向继承 A2 的「扩展量偏多」现象（80px → 「少」扩成「少年提剑」，+3 字；起点方向同距离 80px 只 +1 字「。少」，左右不对称），但 A8 判据只要求角色不串，判定 PASS |
| **A7** | ① 选区活跃时正文横拖 700→300；② 选区活跃时快速点击正文空白 | **PASS** | ① `A7_before_swipe.png`（2/6 页+选区）→ `A7_after_body_swipe.png`（页脚仍 2/6，选区已清，无菜单）；② `A7_2a_before_tap.png`（选区在）→ `A7_2b_tap_with_selection.png`（与「无选区同页」逐字节一致：只清选区，未翻页/未出九宫格）→ `A7_2c_next_tap_recovered.png`（下一次点击正常翻到 3/6） | ① 横拖不再翻页（门控锁存到 pointerUp）；② 首次快速点击只清选区，**下一次点击恢复正常**。`A7_2b` 与 `A7_after_body_swipe` SHA-256 完全相同（`5487741800…`），`A7_2c` 与页 3/6 渲染逐字节一致（`b4c2987da2…`） |
| **D1** | 内置类型定时任务「立即运行」 | **FAIL**（3 项中 2 项达成） | 建任务：`D1_0_mine.png`→`D1_1_add_dialog.png`→`D1_2_name_typed.png`→`D1_3_dropdown.png`→`D1_4_type_selected.png`→`D1_5_task_list.png`；运行：`D1_6_task_options.png`→`D1_10_after_run_tap.png`；清理：`cleanup_confirm.png`→`cleanup_deleted.png` | **① PASS**：不再出现 `Parser error: unknown variant 'updateSources'`（R52 映射生效，任务确实进入 Rust 执行并返回失败）；**② FAIL**：结果行只显示 `上次运行: 2026-11-30 20:23:41 · [FAIL] Elapsed: 0ms`，**看不到「尚未实现」说明**——Rust `details` 为两行 `[FAIL] Elapsed: 0ms\n- 更新书源尚未实现：…`，而列表 `Text` 为 `maxLines: 2`，前缀「上次运行…」占第 1 行、`[FAIL] Elapsed` 占第 2 行，第 3 行（真正原因）被省略号截断；**③ PASS**：结果行文本可见且为失败态（非假成功） |
| A1（回归） | 长按出灰块 + 2 手柄 | **PASS** | `A8_1a_before.png`、`A2_1_selected.png` | 长按单个汉字即出现暖灰选区块 + 2 个空心圆点 pin + 浮条（复制/分享/浏览器/朗读/书签/笔/更多/齿轮） |
| A5（回归） | 复制选区文本并粘贴读回 | **PASS** | `A5_after_copy.png`（气泡「已复制到剪贴板」）、`A5_search_before.png`、`A5_paste_menu.png`、`A5_paste_result.png` | 复制当时选区为「，目光」（3 字），粘贴到书架搜索框读回 **「，目光」**，逐字一致；复制后灰块/pin 立即消失（R49 P1-1 语义保持） |
| C1（回归） | 我的→设置→外观 主题预览 | **PASS** | `C1_1_settings_page.png`、`C1_2_appearance_preview.png` | 标题「外观」下方手机示意图预览存在（圆角机身/刘海/卡片/底部指示点），当前「跟随系统」；未做主题切换（沿用默认态），预览与上一轮 2.0.515 逐像素同构 |

---

## 六、证据文件元数据（字节 / IHDR / lum）

命令：`python .tmp/qa_tools/img_meta.py docs/evidence/batch49_r49_acceptance_round2`

```
A0_open.png                    bytes=363424 IHDR=1080x1920 bit=8 ctype=6 lum=235.2
A2_1_selected.png              bytes=370128 IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A2_2_onset.png                 bytes=373199 IHDR=1080x1920 bit=8 ctype=6 lum=235.0
A2_3_mid.png                   bytes=373725 IHDR=1080x1920 bit=8 ctype=6 lum=234.8
A2_4_release.png               bytes=370677 IHDR=1080x1920 bit=8 ctype=6 lum=232.7
A2_5_retest_before.png         bytes=370128 IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A2_6_retest_after.png          bytes=370677 IHDR=1080x1920 bit=8 ctype=6 lum=232.7
A3_1_selected.png              bytes=370128 IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A3_2_onset.png                 bytes=373199 IHDR=1080x1920 bit=8 ctype=6 lum=235.0
A3_3_mid.png                   bytes=373329 IHDR=1080x1920 bit=8 ctype=6 lum=234.9
A3_4_release.png               bytes=370347 IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A5_after_copy.png              bytes=368642 IHDR=1080x1920 bit=8 ctype=6 lum=221.2
A5_paste_menu.png              bytes=98268  IHDR=1080x1920 bit=8 ctype=6 lum=234.3
A5_paste_result.png            bytes=56493  IHDR=1080x1920 bit=8 ctype=6 lum=242.1
A5_search_before.png           bytes=93714  IHDR=1080x1920 bit=8 ctype=6 lum=234.5
A7_2a_before_tap.png           bytes=361848 IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A7_2b_tap_with_selection.png   bytes=363424 IHDR=1080x1920 bit=8 ctype=6 lum=235.2
A7_2c_next_tap_recovered.png   bytes=369815 IHDR=1080x1920 bit=8 ctype=6 lum=235.3
A7_after_body_swipe.png        bytes=363424 IHDR=1080x1920 bit=8 ctype=6 lum=235.2
A7_before_swipe.png            bytes=361848 IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A8_1a_before.png               bytes=370475 IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A8_1b_onset.png                bytes=373613 IHDR=1080x1920 bit=8 ctype=6 lum=235.0
A8_1c_mid.png                  bytes=374118 IHDR=1080x1920 bit=8 ctype=6 lum=234.8
A8_1d_release.png              bytes=370807 IHDR=1080x1920 bit=8 ctype=6 lum=232.7
A8_2a_before.png               bytes=370475 IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A8_2b_onset.png                bytes=373613 IHDR=1080x1920 bit=8 ctype=6 lum=235.0
A8_2c_mid.png                  bytes=374115 IHDR=1080x1920 bit=8 ctype=6 lum=234.9
A8_2d_release.png              bytes=371038 IHDR=1080x1920 bit=8 ctype=6 lum=232.8
C1_1_settings_page.png         bytes=137823 IHDR=1080x1920 bit=8 ctype=6 lum=237.8
C1_2_appearance_preview.png    bytes=80482  IHDR=1080x1920 bit=8 ctype=6 lum=229.6
D1_0_mine.png                  bytes=170211 IHDR=1080x1920 bit=8 ctype=6 lum=235.6
D1_1_add_dialog.png            bytes=87968  IHDR=1080x1920 bit=8 ctype=6 lum=166.7
D1_2_name_typed.png            bytes=91097  IHDR=1080x1920 bit=8 ctype=6 lum=166.5
D1_3_dropdown.png              bytes=81054  IHDR=1080x1920 bit=8 ctype=6 lum=167.1
D1_4_type_selected.png         bytes=92195  IHDR=1080x1920 bit=8 ctype=6 lum=166.5
D1_5_task_list.png             bytes=60526  IHDR=1080x1920 bit=8 ctype=6 lum=229.7
D1_6_task_options.png          bytes=78237  IHDR=1080x1920 bit=8 ctype=6 lum=180.1
D1_8_tasklist_again.png        bytes=44482  IHDR=1080x1920 bit=8 ctype=6 lum=243.2
D1_10_after_run_tap.png        bytes=75079  IHDR=1080x1920 bit=8 ctype=6 lum=229.1
cleanup_confirm.png            bytes=74666  IHDR=1080x1920 bit=8 ctype=6 lum=140.1
cleanup_deleted.png            bytes=71554  IHDR=1080x1920 bit=8 ctype=6 lum=229.5
cleanup_mine.png               bytes=129350 IHDR=1080x1920 bit=8 ctype=6 lum=236.6
cleanup_sheet.png              bytes=78237  IHDR=1080x1920 bit=8 ctype=6 lum=180.1
```

---

## 七、与上一轮（2.0.515）对比

| # | 上一轮 | 本轮 2.0.516 | 变化 |
|---|---|---|---|
| A2 | FAIL（清选区 + 翻页） | **FAIL**（清选区/翻页已修；「1 字宽只扩 1 字」未达） | 核心破坏已修复，剩余扩展量偏差 |
| A3 | FAIL | **PASS** | **FAIL → PASS** |
| A7 | FAIL（横拖翻页、点击动作穿透） | **PASS** | **FAIL → PASS** |
| A8 | FAIL（双 pin 均走同一失败路径） | **PASS** | **FAIL → PASS** |
| D1 | FAIL（`unknown variant` 解析错误） | **FAIL**（协议已通；「尚未实现」原因被行截断） | 解析错误已修复，提示可见性未达 |
| A1 | PASS | PASS | 无回退 |
| A5 | PASS | PASS | 无回退 |
| C1 | PASS | PASS | 无回退 |

**结论：5 项 FAIL 中 3 项转 PASS（A3/A7/A8），2 项仍 FAIL（A2、D1），但两者的原始阻塞现象均已消除，剩余为次级判据。**

---

## 八、失败项详述

### A2：常规拖动扩展量不稳定，「拖约 1 字宽」可扩 2 字

**复现步骤（2.0.516/517，第 3/6 页）**

1. 长按「，」得到单选（灰块 320–377，两只 pin 圆心 x=317/380，y=710）。
2. 按住末端 pin 圆心 (380,710)，**不停顿**直接向右拖 57px（=1.00 字距，`input swipe 380 710 437 710 300`）。
3. 松手后：灰块变为 320–504，end pin 508，start pin 317 不动，页脚仍 3/6。

**期望**：拖 1 字宽 → 只多选 1 字（「，」→「，落」）。
**实际**：多选 2 字（「，」→「，落叶」）。

**定位线索（未改代码）**

- `reader_text_content.dart:_applyHandleDrag` → `_hitTestPage` → `paragraph.getPositionForOffset(...)`：落点字符索引被当作选区端点（含该字符）。
- 当前 pin 圆心 380 比该字单元格右缘 377 多 3px；57px 拖动落到下一字（叶，434–491）内 3px，于是同时纳入 落、叶 两字。
- 同一手势改为 80px 时稳定 +2 字；阶梯拖动 60px 的**中途帧**为 +1 字（`A2_3_mid`），说明边界处存在 ±1 的不稳定，且拖动中渲染可能落后一帧。
- 用户观感：pin 比手指跑得快（手指 57px，端点 128px）。

**影响**：不阻塞选区/不翻页（核心缺陷已修），但「1:1 吸附」判据未成立，精细选词会多选。

### D1：内置任务失败原因被结果行截断

**复现步骤**

1. 我的 → 定时任务 → + → 名称 `QA_R52`、类型「更新书源」、cron 默认 → 添加。
2. 长按任务行 → 立即运行。
3. 任务行显示：`上次运行: 2026-11-30 20:23:41 · [FAIL] Elapsed: 0ms`（`D1_10_after_run_tap.png`）。

**期望**：行内能看到「更新书源尚未实现：当前仅自定义 JS 任务会真实执行…」。
**实际**：只看到 `[FAIL] Elapsed: 0ms`；原因文本在 Rust `details` 的第二行，被 `maxLines: 2` 省略。

**定位线索（未改代码）**

- Rust：`rust/legado-core/src/auto_task.rs:142-146` → `details = "[FAIL] Elapsed: {n}ms\n- {message}"`，`message` 含「尚未实现」。
- Dart：`auto_task_state.dart:196-217` `runResultText` 优先取 `lastLog`（即 details）；`auto_task_screen.dart:358-368` 的 `Text` 为 `maxLines: 2`，且前缀 `AppStrings.autoTaskLastRun('<time>', runResultText)` 与 details 同行拼接，导致第 3 行（原因）被截断。
- 提交 `96cdc8d284` 声称「列表摘要显示 [FAIL] … - 未实现说明」，与实机不符（只显示到 `[FAIL] Elapsed`）。

**影响**：协议层已修复（不再 `unknown variant`），任务也不再假成功；但用户看不到「未实现」这一关键信息，容易误以为任务真的跑过而失败于其它原因。

---

## 九、设备恢复确认

| 项 | 状态 |
|---|---|
| 应用进程 | `am force-stop io.legado.flutter_legado` 后 `ps -A | grep -c flutter_legado` = **0** |
| 系统夜间模式 | 执行前 = 执行后 = `cmd uimode night` → **auto**（本轮未改动） |
| `/sdcard/*.xml` | 本轮 `uiautomator dump` 文件已删除，`ls /sdcard/ | grep -c xml` = **0** |
| 临时数据 | 定时任务 `QA_R52` 已删除（`cleanup_deleted.png`：「已删除任务：QA_R52」，列表恢复「暂无定时任务」）；搜索框粘贴内容已清除，未提交搜索、未新增搜索历史 |
| 阅读进度 | 由 2/6 前进到 3/6（验收操作副作用，非配置变更） |
| 主题/外观 | 未切换（C1 仅查看），仍为「跟随系统」+默认配色 |
| 版本 | 复核仍为 2.0.516 / 517 |
