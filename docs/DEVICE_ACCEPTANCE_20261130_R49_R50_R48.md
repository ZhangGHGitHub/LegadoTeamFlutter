# 2.0.515+516 实机验收报告 —— R49 字符级选区 / R50 外观主题预览 / R48 自动任务结果

- 验收日期：2026-11-30
- 验收设备：MuMu 实例 0「Test2」（Android 15，SM-G9900 伪装，1080×1920@480dpi）
- 被测包：`io.legado.flutter_legado` 2.0.515（versionCode 516，release 变体）
- 结论概览：**12 项中 6 项通过（A4 为有条件通过）、5 项失败、1 项存疑**（A 组核心手柄拖拽在真机上被破坏，另发现自动任务协议阻塞缺陷）
- 报告编写：QA 子代理 ｜ 2026-11-30

---

## 一、安装信息

| 项 | 值 |
|---|---|
| APK 路径 | `D:\OH-WorkSpace\LegadoTeam\legado\flutter_legado\build\app\outputs\flutter-apk\app-release.apk` |
| APK 大小 | 221,576,100 字节（约 211 MiB） |
| APK 构建时间 | 2026-11-28 15:51（文件 mtime，本轮未重新构建） |
| SHA-256 | `c5f4ea1867f524c94d8ea0e5985dc435e17a39b7a9cc2ba258cb984e5ceb042d` |
| APK 版本（aapt dump badging） | `versionName='2.0.515' versionCode='516'`，minSdk 24 / targetSdk 36 |
| 安装前设备版本 | versionName 2.0.515 / versionCode 516（firstInstall 2026-11-15 08:15:16，lastUpdate 2026-11-28 15:52:26） |
| 安装命令 | `adb -s 192.168.100.63:5555 install -r <APK 绝对路径>` → `Success: streamed 221576100 bytes` |
| 安装后设备版本复核 | versionName **2.0.515** / versionCode **516**，lastUpdateTime 2026-11-30 18:29:09 |

说明：设备上原有包已是 2.0.515/516（上一轮安装），本轮按流程再次 `install -r` 覆盖安装并复核版本，未发生版本回退。

---

## 二、设备信息

| 项 | 实测值 |
|---|---|
| MuMu 实例 | index 0「Test2」，`is_android_started=true`，`player_state=start_finished` |
| adb 端点 | `192.168.100.63:5555`（`adb devices` 实测 `device`；MuMuManager 报 `adb_port=16384` 未采信） |
| `adb shell id` | `uid=2000(shell)`，非 root（无 su） |
| 型号 / 系统 | `SM-G9900` / Android 15（`ro.build.version.release=15`） |
| 分辨率 / 密度 | `wm size 1080x1920` / `wm density 480` |
| 逻辑屏 → 物理屏映射 | `dumpsys display` 的 `mViewports`：displayId=**2** → `uniqueId='local:4619827767814508545'`，port=1（应用窗口 displayId=2，`dumpsys input` 中该触屏 Viewport 亦为 displayId=2） |
| 截图命令 | `adb exec-out screencap -p -d 4619827767814508545`，全部文件 1080×1920、bit_depth=8、color_type=6（RGBA），灰度均值 230–252（无全黑帧） |
| 截图根包校验 | `uiautomator dump` 根节点 `package="io.legado.flutter_legado"`（bounds `[0,0][1080,1920]`） |
| 书架 | 非空：`big_gbk_cn`（章节 25/26，共 6 页；页脚 1/6–6/6 65.0%–62.5%）、`QA25 段评书` |
| 正文排版 | 字号约 20（字宽 ≈55.5px 物理）、行距 ≈102px、每页约 16 行，属普通多行页 |

---

## 三、12 项逐项结果

> 证据目录：`docs/evidence/batch49_r49_acceptance/`
> 说明：`A0_page_context.png`、`A2_before_1char.png`、`C1_before_v2514_no_preview.png` 为上轮残留，本轮未复用；其余为本轮实拍。

| # | 场景 | 结果 | 证据 | 备注 |
|---|---|---|---|---|
| A1 | 长按一个词 | **PASS** | `A1_longpress.png`、`A1_longpress_zoom.png` | 长按选中 1 字（「秋」/「城」/「穿」），有时扩成 2 字（「城门」）；出现灰（暖灰）选区块 + 2 个空心圆点手柄 + 浮条（复制/分享/浏览器/朗读/书签/笔/更多/齿轮）。**不再整段选中**。单行选区两只圆点同排位于行底（与设计一致），非「一上一下」 |
| A2 | 按住可见末端圆柄拖动（P0 修复点） | **FAIL** | `A2_before_drag.png`、`A2_drag_frame1_onset.png`、`A2_drag_frame2_selection_gone.png`、`A2_drag_frame5_pageturn.png`、`A2_after_pageturn.png`；工作路径对照 `A2w_*`、`A2_onechar_drag_after.png` | **常规「按住圆柄即拖」会整段选区消失并翻页**（本轮复现 3 次）。帧对照：起手帧（~20ms）选区仍在且浮条已被收起；~0.2s 帧选区已消失；随后页面翻页。仅当先在手柄上长按（>500ms）再抬手、然后再拖时拖动才生效（`A2w_*`：起点圆柄不动、被拖端跟随手指、无跳行）。**A2 的「拖约 1 字宽只扩 1 字」只在工作路径可观察**（`A2_onechar_drag_after.png`：起手点不在字边界时，62px≈1.1 字宽位移按字吸附扩了 2 字） |
| A3 | 按住可见起点圆柄拖动 | **FAIL** | `A3_before_drag.png`、`A3_drag_frame2_selection_gone.png`、`A3_drag_frame4_pageturn.png`；长按后拖 `A3_hold_then_drag_onset.png`、`A3_hold_then_drag_pageturn.png` | 同一缺陷：从可见起点圆柄向左拖，选区先消失，随后触发翻页动画（→ 上一页）。先长按再拖同样翻页 |
| A4 | 拖手柄期间浮条收起 / 松手重现 | **PASS**（仅工作路径可证） | `A2w_workaround_dragging.png`（拖动中无浮条）、`A2w_workaround_after_release_bar_back.png`（松手后浮条重现） | 浮条在指针按下即由 TapRegion 收起、松手后按新选区重弹；但常规拖动路径因 A2 缺陷无法完成一次完整拖动，该项只在工作路径成立 |
| A5 | 点「复制」→ 粘贴到别处 | **PASS** | `A5_copy_before.png`、`A5_after_copy.png`、`A5_paste_result.png` | 复制后气泡提示「已复制到剪贴板」；到书架搜索框长按 → Paste，读回字段值 = **「穿过漫天黄叶」**（与复制时选区 6 字完全一致，非整段） |
| A6 | 复制后立刻点正文右侧九宫格 | **PASS** | `A5_after_copy.png`（复制后灰块/手柄已消失）、`A6_after_copy_tap_right.png`（5/6 → 6/6） | 复制动作已按 R49 P1-1 修复清空选区，随后第一次点击即正常翻页，未被吞 |
| A7 | 选区态下横向拖正文（非手柄）→ 不翻页、不加书签 | **FAIL**（横拖分支） | `A7_before_swipe.png`（5/6 + 选区）、`A7_after_body_swipe.png`（6/6，无选区）；单击对照 `A7_control_before_tap.png`（4/6+选区）、`A7_control_tap_with_selection.png`（3/6） | 选区态下从正文中部 700,1000 横拖到 300,1000，页面被翻到 6/6。下滑书签分支**未逐项验证**（横拖门控已失效，下滑存在同样风险；该开关是否启用来不及确认） |
| A8 | 长按单个汉字，左右两只 pin 分别拖 | **FAIL** | 复用 `A2_*`、`A3_*`（两次均为单汉字选区，分别抓末端/起点 pin） | 单汉字选区下两只可见 pin 都按 A2/A3 的同一路径失败（清选区 + 翻页），「抓起点就是起点、抓终点就是终点」无法成立；工作路径下起点 pin 拖动保持起点不动，未做双向角色交叉验证 |
| B1 | 拖动中手柄跟手感 | **存疑（不可评估）** | `A2w_workaround_dragging.png` | 常规拖动会破坏选区，无法评估「跟手」；仅在工作路径看到被拖端跟随手指、无明显跳变/延迟（单帧证据，非连续录像） |
| B2 | 页底最后一行的圆点 | **PASS**（附取舍记录） | `B2_bottomline_handles.png`、`B2_bottomline_zoom.png` | 选区在页面最后一行（第 16 行）时，两只圆点完整可见（圆心已内缩，圆底距屏幕底约 170px，未被裁切）；**圆点不压末行文字**（圆在行底之下），只有 pin 竖线穿过所选字符（设计如此） |
| C1 | 我的→设置→外观 主题预览 | **PASS** | `C1_appearance_preview_default.png`（浅色+默认）、`C1_appearance_preview_dark.png`（深色）、`C1_appearance_preview_palette_bw.png`（深色+黑白） | 标题「外观」下方有手机示意图预览（圆角机身/刘海/卡片/底部指示点），**无文字标签**；切换深色→预览变暗，切换「黑白」配色→预览变灰，说明随主题/配色实时变化；预览区点击无任何响应（截图字节完全一致），不可点 |
| D1 | 定时任务「运行」显示脚本返回/日志 | **FAIL**（展示达标、执行阻塞） | `D1_run_failure_protocol.png`、`D1_task_deleted.png` | 设备上原本**无定时任务**，本轮临时新建 RefreshToc 任务 `QA_R48` 后「立即运行」，结果区显示完整错误文本：`运行任务失败: Parser error: Failed to parse TaskProtocol: unknown variant 'refreshToc', expected one of 'RefreshToc', 'CacheChapters', 'UpdateSources', 'Backup', 'Notify', 'Custom' at line 1 column 22`。即 R48 的「显示文本而非只有成功/失败」已生效，但**所有内置任务类型实际都无法执行**（协议枚举大小写不匹配），成功分支的「脚本返回内容」未能验证 |

---

## 四、失败项详述

### A2 / A3 / A8：可见手柄拖拽在真机上清除选区并翻页（核心失败）

**现象（可复现）**

1. 正文普通多行页，长按一个字 → 出现灰块 + 两只圆点 pin + 浮条。
2. 手指按住**可见圆点**（末端或起点 pin 均可），随即向左右拖动（不刻意停顿）。
3. 观察到：起手约 0.2s 内**整段选区灰块与两只 pin 全部消失**，浮条也不回；继续横拖会触发**翻页**（前进或后退由拖动方向决定）；抬手后无选区。
4. 同一手势若改为「先在 pin 上按住 >500ms（长按触发）→ 抬手 → 再拖」，拖动才生效：固定端不动、被拖端跟随、无跳行；松手后浮条重现。

**证据**

- A2 连拍：`A2_drag_frame1_onset.png`（起手帧：选区仍在、浮条已收起）→ `A2_drag_frame2_selection_gone.png`（选区消失）→ `A2_drag_frame5_pageturn.png`（翻页动画）→ `A2_after_pageturn.png`（落页）。
- A3 连拍：`A3_drag_frame2_selection_gone.png`（选区消失）→ `A3_drag_frame4_pageturn.png`（翻页动画到上一页）。
- 工作路径对照：`A2w_workaround_onset.png` / `A2w_workaround_dragging.png` / `A2w_workaround_after_release_bar_back.png`（起点 pin 停在 x≈301 不动，被拖端跟随到 x≈425，随后扩到 x≈528，无跳行）。

**定位线索（代码级，未改动任何代码）**

- `flutter_legado/lib/src/widgets/reader/reader_text_content.dart`
  - `_cancelLongPress()`（约 693-700 行）：`_longPressOnHandle` 为 false 时直接 `_clearSelection()`。该标志只在**长按已触发**（`onLongPressStart` → `_startSelectionAt`）时才置 true。
  - 手柄热区 `GestureDetector` 是 Stack 里位于正文之上的 `HitTestBehavior.translucent` 层（`_buildHandleHitBox`，约 1477-1496 行），translucent 会**同时**把下方段落的长按识别器留在竞技场里。
  - **推断链路（待编码侧加日志确认）**：常规拖动时 pan 先于 500ms 越过 slop 获胜 → 段落长按被 reject → `onLongPressCancel` → `_cancelLongPress()` → 因标志仍为 false 而**清空选区**；选区清空后 `selectionActive` 变 false，翻页门控随即放开，剩余横移被当成翻页手势。该链路与真机现象（起手约 0.2s 内选区消失、随后翻页）一致；`onLongPressCancel` 的调用时机在真机/测试桩下可能不同，故标为推断。
  - 这与同文件注释「按在手柄上时不得清选区，否则手柄刚起手选区就消失」的设计意图相反，属该守卫的**触发时机缺口**：守卫只覆盖「长按已先触发」的情形。
- 现有回归测试为何未拦住：`flutter_legado/test/widget/reader_char_selection_test.dart`「多行页从可见圆心起手」本机实测通过（`flutter test ... --plain-name "多行页从可见圆心起手"` → All tests passed），但它在测试桩环境（独立段落/固定行高/合成手势序列）里跑，未能复现真机「同一段落连续行 + 手指连续移动」下手柄 pan 与段落长按的竞技场竞争，因此对该路径没有覆盖力。精确根因（是否为 `onLongPressCancel` 的时序/竞技场差异）需编码侧加日志复验。

**用户视角**：R49 的核心「字符级选区手柄拖拽」在真机首次操作即失效，并伴随误翻页。

---

### A7：选区态下横向拖正文仍会翻页

- 选区存在（`A7_before_swipe.png`，5/6 页「目」被选中）时，从正文中部横拖（700,1000 → 300,1000，400ms），页面被翻到 6/6（`A7_after_body_swipe.png`），选区消失。
- 同类现象：选区活跃时**单击正文任意位置**也会「清选区 + 执行点击动作」（如 4/6→3/6 翻页，见 `A7_control_before_tap.png` → `A7_control_tap_with_selection.png`）。代码定位线索：`flutter_legado/lib/src/widgets/reader/reader_page_view.dart:1363-1364` 在 `onPointerUp/onPointerCancel` 里复位 `_selectionTapSuppressed`；快速点击（<100ms）时 tap 的 `onTapDown/onTapUp` 在抬手后才回调，读到已复位的抑制标记，于是点击动作照常执行。R49 设计「选区态第一次点击只清选区、不动作」在真机未成立。
- 下滑书签分支未单独验证（该开关是否开启未确认；横拖门控既已失效，下滑不添加书签同样存疑）。

---

### D1：内置定时任务全部无法执行（协议枚举大小写不匹配）

- 现象：新建「刷新目录」任务 → 立即运行 → 全屏报错（`D1_run_failure_protocol.png`）：
  `运行任务失败: Parser error: Failed to parse TaskProtocol: unknown variant 'refreshToc', expected one of 'RefreshToc', 'CacheChapters', 'UpdateSources', 'Backup', 'Notify', 'Custom' at line 1 column 22`
- 代码定位线索：`flutter_legado/lib/src/providers/auto_task/auto_task_notifier.dart:221-224` 组包 `{'action': task?.taskType ?? 'noop', 'taskId': id}`，而 `taskType` 取值为 Dart 侧 camelCase（`refreshToc`/`updateSources`/`backup`）；Rust `rust/legado-core/src/auto_task.rs:18-31` 的 `TaskAction` 枚举按 serde 默认外部标签解析，期望 `RefreshToc` 等 PascalCase。
- 影响：这不是 R48 展示改造的回归（R48 恰好把这条 FFI 错误文本显示出来了，属「展示已改善」的正面证据），但它是**任务功能本身的阻塞缺陷**：任何内置类型都无法运行，R48 的成功分支（脚本返回文本）无法实机证明。
- 复现步骤：我的 → 定时任务 → + 新建（名称任意、类型「刷新目录」、cron 默认）→ 长按任务行 → 立即运行。
- 清理：验证后已删除该临时任务（`D1_task_deleted.png`，列表恢复「暂无定时任务」）。

---

## 五、设备恢复确认

| 项 | 状态 |
|---|---|
| 系统夜间模式 | 执行前实测 `cmd uimode night` = `no`；按验收清单要求执行 `cmd uimode night auto`，复核 = `auto`（注：与本轮开始前的 `no` 不同，系按清单要求设置） |
| 应用进程 | `am force-stop io.legado.flutter_legado` 后 `ps -A | grep -c flutter_legado` = 0 |
| `/sdcard/*.xml` | 已删除本轮 `uiautomator dump` 产生的 `/sdcard/ui.xml`，复核 `ls /sdcard/*.xml` 计数 = 0 |
| 临时数据 | 本轮新建的定时任务 `QA_R48` 已删除；外观页主题改动已复原（模式「跟随系统」+ 配色「默认」，复原后预览采样色与改前完全一致：bg 245,245,245 / card 250,218,211 / notch 83,67,62） |
| 版本 | 复核仍为 2.0.515 / 516 |

---

## 六、总结与阻塞清单

**通过（6）**：A1、A4（仅工作路径可证，有条件）、A5、A6、B2、C1。

**失败（5）**：A2、A3、A7、A8、D1。

**存疑（1）**：B1（拖动路径不可用，无法评估跟手感）。

**阻塞项（需修复后复验）**

1. **P0**：可见 pin 手柄常规拖动先清选区、再翻页（A2/A3/A8）——R49 核心交互在真机不可用。
2. **P1**：选区态下点击/横拖的「本次手势抑制」失效（A7；`_selectionTapSuppressed` 在 pointerUp 复位早于 tap 回调）。
3. **P1**：定时任务协议 `action` 枚举大小写不匹配，内置类型全部无法执行（D1）。

**未证明项（如实声明）**：B1 跟手感（拖动不可用，无法评估）；A7 下滑添加书签分支；D1 成功路径的「脚本返回内容」展示。
