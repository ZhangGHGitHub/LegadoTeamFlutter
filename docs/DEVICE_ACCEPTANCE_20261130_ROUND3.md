# 2.0.517+518 终验报告 —— A2 / D1 重验 + A2b 线性 + A3/A8 回归

- 验收日期：2026-11-30（本轮 20:46–21:12）
- 验收设备：MuMu 实例 0，adb 端点 `192.168.100.63:5555`（Android 15，1080×1920@480dpi）
- 被测包：`io.legado.flutter_legado` **2.0.517**（versionCode **518**，release）
- 修复提交：`4b9a5d2347`（A2 末端吸附按插入位置左侧字符、D1 结果行折叠 `[FAIL] 原因`）
- 对照基线：`docs/DEVICE_ACCEPTANCE_20261130_ROUND2.md`（2.0.516/517，A2/D1 FAIL）
- 证据目录：`docs/evidence/batch49_r49_acceptance_round3/`（40 个文件：35 张 PNG + 5 段 MP4，全部本轮实拍）
- 结论概览：**4 项全部 PASS**（A2、A2b、D1、A3/A8 回归）；无失败项；1 条非判据观察项（见第六节）

---

## 一、APK 信息

构建命令（脚本实际路径 `flutter_legado/scripts/build-apk.ps1`，参数 `-Release`，pwsh 7）：

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File flutter_legado/scripts/build-apk.ps1 \
  -Release -BuildOnly -Targets "aarch64,armv7,x86_64"
```

| 项 | 值 |
|---|---|
| APK 路径 | `D:\OH-WorkSpace\LegadoTeam\legado\flutter_legado\build\app\outputs\flutter-apk\app-release.apk` |
| 大小 | 221,658,296 字节（211.4 MiB） |
| 文件 mtime | 2026-11-30 20:55:51 |
| SHA-256 | `946351cfa6040a1b795dbe4fee4bfee450e58c77abec00ef3074cbec3e9dab83` |
| aapt badging | `versionName='2.0.517' versionCode='518'`，minSdk 24 / targetSdk 36 |
| Gradle 耗时 | `Running Gradle task 'assembleRelease'... 118.5s`（`√ Built ... (211.4MB)`，退出码 0） |
| 构建前 `.so` 判定 | **REUSE**（日志：`>> FFI 面与源码均未变，复用现有 .so`） |

### 1.1 `.so` 复用（未重建，符合预期）

本轮为纯 Dart 改动，构建脚本的指纹门禁输出：

```
[Fingerprint] arm64-v8a 一致（指纹 59526506e46ff66e…）
[Fingerprint] armeabi-v7a 一致（指纹 59526506e46ff66e…）
[Fingerprint] x86_64 一致（指纹 59526506e46ff66e…）
=== FFI verify PASSED（FFI 面与 Rust 源码指纹一致，复用现有 .so） ===
```

jniLibs 三个 ABI 的 mtime 仍为 2026-11-30 20:01/20:04/20:07（ROUND2 重编产物，本轮未动）：

| ABI | jniLibs 大小（字节） | APK 内大小（字节） | APK 内 SHA-256 前缀 | ROUND2 记录前缀 | 结果 |
|---|---|---|---|---|---|
| arm64-v8a | 54,857,664 | 37,900,760 | `d4a11f26…` | `d4a11f26…` | **MATCH** |
| armeabi-v7a | 36,464,880 | 23,763,260 | `8ecda107…` | `8ecda107…` | **MATCH** |
| x86_64 | 55,579,576 | 42,293,992 | `45b578e8…` | `45b578e8…` | **MATCH** |

即 APK 内 `.so` 与 ROUND2 上机验证过的二进制逐字节一致（Gradle `stripped_native_libs/release` mtime 仍为 20:09，未重新 strip），本轮行为差异只可能来自 Dart 侧改动。

### 1.2 静态分析（独立复跑）

```
flutter analyze  →  No issues found! (ran in 18.2s)
```

---

## 二、安装

| 项 | 值 |
|---|---|
| 命令 | `adb -s 192.168.100.63:5555 install -r <APK 绝对路径>` → `Success: streamed 221658296 bytes` |
| 安装前 | versionName **2.0.516** / versionCode **517**，lastUpdateTime 2026-11-30 20:11:36 |
| 安装后 | versionName **2.0.517** / versionCode **518**，lastUpdateTime 2026-11-30 20:56:26 |
| 数据保留 | firstInstallTime **2026-11-15 08:15:16**（与 ROUND2 相同，升级安装未清数据） |

---

## 三、取证环境与方法

### 3.1 显示与输入通道（本轮与 ROUND2 不同，需按本轮实测）

| 项 | 实测值 |
|---|---|
| 应用窗口 logical displayId | **6**（`dumpsys window windows`：`Window #0 io.legado.flutter_legado/... mDisplayId=6`） |
| 截图 display 标记 | `local:4619827203584079877`（`dumpsys SurfaceFlinger --display-id`：`Display 4619827203584079877 (HWC display 5) ... "mumuscreen005"`） |
| 输入 | `input -d 6 tap/swipe` |
| 录屏 | `screenrecord --display-id 4619827203584079877 --time-limit 6 --bit-rate 12M` |
| 帧抽取 | OpenCV（`cv2.VideoCapture`）逐帧导出 PNG 后量化 |
| 截图格式 | 1080×1920、bit_depth=8；实时截图为 RGBA（ctype=6），录屏抽帧为 RGB（ctype=2），二者均非全黑帧（逐文件元数据见第七节） |

> 注：MuMu 每次启动应用会重建虚拟显示（ROUND2 为 displayId=4，本轮为 6），displayId/uniqueId 必须现场查询后再用，不能沿用旧值。

### 3.2 手势方法（未使用「先长按 500ms 再拖」）

- 所有判定手势均为 `input swipe` 连续插值注入：Android `input` 的 Swipe 在按住期间按约 5ms 间隔连续发 MOVE（57px 行程对应 ~120 个 MOVE，约 0.5px/步），是真机手指式的**连续小步**，不存在「先静止 500ms 再位移」的路径。
- 拖拽过程中用 `screenrecord` 录屏，事后逐帧量化灰块宽度与 pin 圆心，取得真实「拖动中帧」（手指未抬起）。
- 起手帧 = 录屏首帧：拖动前基线，选区与两只 pin 的位置与长按完成时一致（下压手柄本身不改选区/pin；浮条在录屏开始前已自动收起，故首帧无浮条）。

**注入方式受限说明（不构成判定依据）**：本轮尝试过 `input motionevent` 逐事件注入与 `/dev/input/event8` 原始 evdev 事件块（`dd bs=24`）。二者 DOWN/UP 均可被应用接收（能清选区/能触发滚动翻页），但 MOVE 流无法稳定驱动手柄拖动（每次 `input` 是独立进程，不构成同一手势；raw 事件批次又会被 InputReader 合并）。因此**所有判定一律使用 `input swipe`**，与 ROUND2 的判定路径同类（ROUND2 亦以 swipe 为判定手势）。

### 3.3 页面与字距基准（第 3/6 页，字号 20）

目标行：`秋风萧瑟，落叶纷纷。少年提剑而`（y≈590–683）。逐字格（本轮实测，行 590 灰块/墨迹边界）：

| 字符 | x 区间 | 宽度 |
|---|---|---|
| 。 | 257–320 | 63 |
| ， | 320–377 | 58 |
| 落 | 377–440 | 63 |
| 叶 | 440–504 | 64 |
| 。（少 前） | 576–640 | 64 |
| 少 | 640–696 | 56 |
| 年 | 696–759 | 63 |

ROUND2 记录的「57px ≈ 1 字距」与本轮「，」格宽 58px 一致；汉字格 63–64px。

---

## 四、逐项结果

> 每项证据均在 `docs/evidence/batch49_r49_acceptance_round3/`；`*_drag.mp4` 为整段录屏，`*_mid*` 为录屏中「手指未抬起」帧。

| # | 场景 | 结果 | 关键证据 | 备注 |
|---|---|---|---|---|
| **A2** | 长按选「，」后按住**末端圆柄**，连续拖 57px（=1.00 字距，「，」格宽 58） | **PASS** | `A2_1_before.png`（块 320–377，pin 317.0/380.5，浮条在）→ `A2_2_onset.png`（选区/pin 不变，浮条已自动收起）→ `A2_3_mid.png`（拖动中：块 320–443，末字符=落，pin 圆心 413 跟随手指，浮条收起）→ `A2_4_release.png`（松手：块 320–440，pin 444.0，起点 pin 317.0 未动，浮条恢复，页脚 3/6）；整段 `A2_drag.mp4` | **只扩 1 字**：块宽 58→121（1 字→2 字，121 与 A3 的「。，」2 字宽 121 一致）；逐帧序列只有 1 字→2 字两态，**无 3 字帧**；选区保持、起手不跳、不翻页（3/6） |
| **A2b** | 同上，连续拖 114px（=2.00 字距） | **PASS** | `A2b_1_before.png` → `A2b_2_onset.png` → `A2b_3_mid_2char.png`（拖动中 2 字「，落」）→ `A2b_3_mid.png`（拖动中 3 字「，落叶」，pin 跟随手指）→ `A2b_4_release.png`（松手：块 320–504，pin 508.0，起点 317.0 未动，页脚 3/6）；`A2b_drag.mp4` | 逐帧 1 字→2 字→3 字单调推进，**无跳变、无累积偏差**；终点 504 与 ROUND2「57px 误扩 2 字」的终点完全相同，但本轮以 114px（2 字距）到达（1:1 映射恢复） |
| **D1** | 我的 → 定时任务 → 新建「更新书源」任务 → 长按行 → 立即运行 | **PASS** | `D1_1_mine.png`→`D1_2_mine_scrolled.png`→`D1_3_task_list_empty.png`→`D1_4_add_dialog.png`→`D1_5_name_typed.png`→`D1_6_dropdown.png`→`D1_7_type_selected.png`→`D1_8_task_list.png`→`D1_9_task_options.png`→`D1_10_after_run.png`（含行放大 `D1_11_row_zoom.png`） | ① 无 `unknown variant`，任务进入 Rust 执行并返回失败；② 行第 2 行显示 **`[FAIL] 更新书源尚未实现：当前…`**（Rust 原因可见，不再只有 `Elapsed: 0ms`）；③ 行高与 ROUND2 逐行同位置（文本行 y 组 267–371 / 381–413 / 431–467，与 ROUND2 同组位置偏差 ≤3px，见 4.1） |
| **A3**（回归） | 长按选「，」后按住**起点圆柄**左拖 57px | **PASS** | `A3_1_before.png`（块 320–377，pin 317/380.5）→ `A3_2_onset.png` → `A3_3_mid.png`（拖动中 2 字「。，」，起点 pin 275 跟随手指）→ `A3_4_release.png`（块 **257–377**，起点 pin **253.0**，终点 pin 380.5 未动，页脚 3/6）；`A3_drag.mp4` | 起点手柄语义未被本次修复改动：向左**恰扩 1 字**（「，」→「。，」），终点不跳、不翻页 |
| **A8**（回归） | 长按单汉字「少」，两只 pin 分别拖 57px | **PASS** | 末端：`A8_1a_before.png`（块 640–696，pin 636/699.5）→`A8_1b_onset.png`→`A8_1c_mid.png`（2 字「少年」）→`A8_1d_release.png`（块 **640–759**，终点 pin **763.0**，起点 636.0 未动）；起点：`A8_2a_before.png`→`A8_2b_onset.png`→`A8_2c_mid.png`（2 字「。少」）→`A8_2d_release.png`（块 **576–696**，起点 pin **572.0**，终点 699.5 未动）；`A8_1_drag.mp4`、`A8_2_drag.mp4` | **抓哪只就是哪只、不串位**：拖末端时起点 pin 恒 636.0，拖起点时终点 pin 恒 699.5；两方向均**恰扩 1 字**、选区保持、页脚 3/6 |

### 4.1 D1 行高同一性（③ 行高不异常）

对 D1 结果行（x 150–900）做暗像素行分组，ROUND3 与 ROUND2 的文本行 y 区间：

```
ROUND3 D1_10_after_run.png        →  [(267,371), (381,413), (431,467)]
ROUND2 D1_10_after_run_tap.png    →  [(267,371), (381,413), (430,464)]
```

三组文本行起点/高度一致（±3px 内），`maxLines: 2` 布局未被撑高；差异只在第 2 行文本内容（`[FAIL] Elapsed: 0ms` → `[FAIL] 更新书源尚未实现：当前…`）。

---

## 五、与 ROUND2（2.0.516/517）对比

| # | ROUND2 | 本轮 2.0.517/518 | 变化 |
|---|---|---|---|
| **A2** | **FAIL**：57px 拖动块 320→504（「，」→「，落叶」，**+2 字**） | **PASS**：57px 拖动块 320→440（「，」→「，落」，**+1 字**）；114px（2 字距）到 504（+2 字） | **FAIL → PASS** |
| **A2b** | 未单独立项 | **PASS**：114px → 504（+2 字），逐帧 1→2→3 单调 | 新增（线性验证通过） |
| **D1** | **FAIL**：第 2 行只有 `[FAIL] Elapsed: 0ms`，原因被 `maxLines: 2` 截断 | **PASS**：第 2 行 `[FAIL] 更新书源尚未实现：当前…`，行高不变 | **FAIL → PASS** |
| **A3** | PASS | **PASS**（起点左拖 1 字，块 257–377） | 无回退 |
| **A8** | PASS | **PASS**（双 pin 各 +1 字、不串位） | 无回退 |

**核心量化对比**：ROUND2 用 57px 到达的终点 504（+2 字），本轮 57px 只到 440（+1 字），114px（2 字距）到达 504（+2 字）。末端吸附从「指针下字符含端」改为「插入位置左侧字符」后，拖动距离与扩展字数恢复 1:1（+1/+2 的吸附边界约为 1.45/2.5 字距，57px 与 114px 均在对应区间内）。

---

## 六、失败项详述 / 观察项

**本轮 4 项判据无失败项。**

非判据观察项（如实记录，未定性为缺陷，建议后续专项）：

- **手柄拖动对速度敏感**：57px 行程用 `input swipe` 600ms（≈95px/s）稳定生效（A2/A2b/A3/A8 均如此）；同一 57px 行程改为 **1500ms（≈38px/s）时选区无任何变化**。推测为段落长按识别器（500ms）在指针尚未越过 pan slop 时先赢得竞技场，手柄 pan 被淘汰。ROUND2 的判定手势同为 300–600ms，故本轮与 ROUND2 的对比口径一致；该现象不影响本轮 4 项结论，但若要求「慢速精细拖动」也可用，需要下轮单独立项确认（判据、手势速度与期望行为需先定义）。
- 录屏抽帧的「拖动中」灰块右缘会比松手后多 3–5px（拖动中高亮预览跟随 pin，松手后吸附到字格右缘），不影响字符数判定；报告中的字符数以松手帧与逐帧字符边界为准。

---

## 七、证据文件（数量 / 字节 / IHDR / 灰度均值）

命令：`python .tmp/qa_tools/img_meta.py docs/evidence/batch49_r49_acceptance_round3`

```
A2_1_before.png                bytes=370128   IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A2_2_onset.png                 bytes=989096   IHDR=1080x1920 bit=8 ctype=2 lum=231.1
A2_3_mid.png                   bytes=1008405  IHDR=1080x1920 bit=8 ctype=2 lum=233.1
A2_4_release.png               bytes=370365   IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A2b_1_before.png               bytes=370128   IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A2b_2_onset.png                bytes=989096   IHDR=1080x1920 bit=8 ctype=2 lum=231.1
A2b_3_mid_2char.png            bytes=1008930  IHDR=1080x1920 bit=8 ctype=2 lum=233.1
A2b_3_mid.png                  bytes=1009718  IHDR=1080x1920 bit=8 ctype=2 lum=233.0
A2b_4_release.png              bytes=370677   IHDR=1080x1920 bit=8 ctype=6 lum=232.7
A3_1_before.png                bytes=370128   IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A3_2_onset.png                 bytes=989096   IHDR=1080x1920 bit=8 ctype=2 lum=231.1
A3_3_mid.png                   bytes=1006875  IHDR=1080x1920 bit=8 ctype=2 lum=233.1
A3_4_release.png               bytes=370347   IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A8_1a_before.png               bytes=370475   IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A8_1b_onset.png                bytes=989112   IHDR=1080x1920 bit=8 ctype=2 lum=231.1
A8_1c_mid.png                  bytes=1009493  IHDR=1080x1920 bit=8 ctype=2 lum=233.1
A8_1d_release.png              bytes=370561   IHDR=1080x1920 bit=8 ctype=6 lum=232.8
A8_2a_before.png               bytes=370475   IHDR=1080x1920 bit=8 ctype=6 lum=232.9
A8_2b_onset.png                bytes=989112   IHDR=1080x1920 bit=8 ctype=2 lum=231.1
A8_2c_mid.png                  bytes=1004880  IHDR=1080x1920 bit=8 ctype=2 lum=233.1
A8_2d_release.png              bytes=371038   IHDR=1080x1920 bit=8 ctype=6 lum=232.8
D1_1_mine.png                  bytes=132636   IHDR=1080x1920 bit=8 ctype=6 lum=236.8
D1_2_mine_scrolled.png         bytes=174053   IHDR=1080x1920 bit=8 ctype=6 lum=235.4
D1_3_task_list_empty.png       bytes=55947    IHDR=1080x1920 bit=8 ctype=6 lum=243.0
D1_4_add_dialog.png            bytes=87968    IHDR=1080x1920 bit=8 ctype=6 lum=166.7
D1_5_name_typed.png            bytes=90481    IHDR=1080x1920 bit=8 ctype=6 lum=166.5
D1_6_dropdown.png              bytes=80337    IHDR=1080x1920 bit=8 ctype=6 lum=167.1
D1_7_type_selected.png         bytes=91480    IHDR=1080x1920 bit=8 ctype=6 lum=166.5
D1_8_task_list.png             bytes=59410    IHDR=1080x1920 bit=8 ctype=6 lum=229.7
D1_9_task_options.png          bytes=77143    IHDR=1080x1920 bit=8 ctype=6 lum=180.1
D1_10_after_run.png            bytes=78227    IHDR=1080x1920 bit=8 ctype=6 lum=229.0
D1_11_row_zoom.png             bytes=100878   IHDR=1125x450 bit=8 ctype=6 lum=233.3
D1_cleanup_1_sheet.png         bytes=97221    IHDR=1080x1920 bit=8 ctype=6 lum=179.8
D1_cleanup_2_confirm.png       bytes=93101    IHDR=1080x1920 bit=8 ctype=6 lum=136.5
D1_cleanup_3_deleted.png       bytes=70950    IHDR=1080x1920 bit=8 ctype=6 lum=229.4
```

录屏（MP4，screenrecord 原始产物，含连续拖动全程）：

| 文件 | 字节 | 解码帧数 | 内容 |
|---|---|---|---|
| `A2_drag.mp4` | 255,163 | 20 | 末端 pin 57px 拖动（1 字→2 字） |
| `A2b_drag.mp4` | 481,744 | 37 | 末端 pin 114px 拖动（1→2→3 字） |
| `A3_drag.mp4` | 261,551 | 25 | 起点 pin 57px 拖动（1 字→2 字） |
| `A8_1_drag.mp4` | 255,371 | 24 | 「少」末端 pin 57px |
| `A8_2_drag.mp4` | 259,253 | 24 | 「少」起点 pin 57px |

关键逐帧序列（行 590 灰块右缘，px）：

```
A2 : f0-1 377（1字）→ f6-17 443（2字，拖动中）→ 松手截图 440（2字）
A2b: f0-1 377（1字）→ f11-20 435~449（2字预览）→ f28+ 507（3字）→ 松手截图 504（3字）
A3 : f0 377（1字）→ f13+ 377/左缘 256（2字）→ 松手截图 257（2字）
A8a: f0 695（1字）→ f7+ 753~763（2字）→ 松手截图 759（2字）
A8b: f0 695（1字）→ f12+ 574（2字）→ 松手截图 576（2字）
```

（A2b 的 2 字预览右缘 435–449 为拖动中高亮跟随 pin 的渲染，松手后吸附为 504 的 3 字；见第六节观察项。）

---

## 八、设备恢复确认

| 项 | 状态 |
|---|---|
| 应用进程 | `am force-stop io.legado.flutter_legado` 后 `ps -A \| grep -c flutter_legado` = **0**；随后 MuMu 释放虚拟显示 6（对该 display `screencap -d` 返回 `Status: -2`），前台为 display 0 的 Launcher，确认应用无残留窗口 |
| 定时任务 | 测试任务 `QA_R3` 已删除（`D1_cleanup_3_deleted.png`：「已删除任务：QA_R3」，列表恢复「暂无定时任务」） |
| 临时注入文件 | `/data/local/tmp` 下本轮 `ev_*.bin`、`evtap.bin`、`r3_*.mp4/h264` 已全部 `rm`，`ls \| grep -cE '^(ev_\|evtap\|r3_)'` = **0** |
| `/sdcard/*.xml` | 本轮未使用 `uiautomator dump`，`ls /sdcard/ \| grep -c xml` = **0** |
| 系统夜间模式 | 结束态 `cmd uimode night` → **auto**（本轮未操作夜间模式） |
| 阅读进度 | 起始/结束均为第 **3/6** 页（期间一次诊断翻页到 4/6，已翻回 3/6） |
| 主题/外观 | 未切换，保持默认（本轮未进入外观设置） |
| 版本 | 复核仍为 **2.0.517 / 518** |

---

## 九、结论

1. **A2 PASS**：末端 pin 连续拖 57px（≈1 字宽）只扩 **1 个字符**（「，」→「，落」，块 58→121px）；选区保持、起手不跳、不翻页。ROUND2 的「+2 字」问题已修复。
2. **A2b PASS**：拖 114px（≈2 字宽）扩 **2 个字符**（块→185px，3 字）；逐帧 1→2→3 单调，无跳变/累积偏差，1:1 映射成立。
3. **D1 PASS**：内置类型任务「立即运行」不再报 `unknown variant`，列表行第 2 行可直接看到 **`[FAIL] 更新书源尚未实现：当前…`**，行高与 ROUND2 逐行同位置。
4. **A3/A8 回归 PASS**：起点手柄仍「恰扩 1 字」，双 pin 抓哪只动哪只、无串位；本次末端吸附修复未破坏既有语义。
5. 无失败项；1 条非判据观察项（慢速拖动 <500ms 内未越过 slop 时手柄不动，建议后续单独立项）。
