# R54 专项排查报告：手柄拖动机制与速度敏感性（2026-12-25）

- 排查日期：2026-12-25
- 排查设备：MuMu 实例 0「Test2」（Android 15，1080×1920@480dpi，dpr=3），adb 端点 `192.168.100.63:5555`
- 被测包：`io.legado.flutter_legado` 2.0.517（versionCode 518，release）
  - 排查用包：`docs/evidence/batch54_r54_investigation/` 对应构建（含临时 `[R54DBG]` 日志，已从源码删除、未提交），构建时间 2026-12-25 02:34:18，221,953,208 字节，SHA-256 `2bf113cf…`，安装 lastUpdateTime 02:35:05
  - 修复验证包：同上版本、无调试日志，构建时间 2026-12-25 02:49:41，221,920,612 字节，SHA-256 `4958d7e4…`，安装 lastUpdateTime 02:52:40
- 结论：**R54 两个矛盾均已解释；缺陷成立（慢速拖动整段手势空转），已修复并给出红→绿测试与实机复验**
- 证据目录：`docs/evidence/batch54_r54_investigation/`

---

## 一、结论摘要

1. **快拖 57px/600ms 走的是「手柄 pan」路径**，但 pan **不是靠自己越过 kPanSlop 获胜的**：段落长按识别器在指针位移越过 `touchSlop`（本机 **8dp = 24px**）时先自判负（`onLongPressCancel`），竞技场只剩 pan 一个成员，`GestureArenaManager` 默认把胜利判给 pan。`PanGestureRecognizer` 自身需要 `panSlop`（本机 16dp = 48px），但此时根本不需要它。日志时间线：`longPressCancel t=256ms → panStart t=256ms（同帧）→ panUpdate(24px 挂起位移) → setSelection t=340ms`。
2. **慢拖 57px/1500ms 走的是「段落长按」路径**：到达 24px 需要约 632ms > 长按 500ms deadline，长按先 `resolve(accepted)` 自宣获胜 → pan 被淘汰（`onPanCancel t=500ms`）→ `onLongPressStart` 收到按下点，落在 28dp 手柄热区内 → `_startSelectionAt` 按设计 bail（`_longPressOrigin = null`）→ 后续 121 个 `onLongPressMoveUpdate` 全部因 `origin == null` 早退 → 选区不变。**不是选区被长按重建，也不是 swipe 插值语义导致**。
3. **两个矛盾的统一解释：500ms 与位移的竞速决定竞技场胜者。**
   - ①「57px < kPanSlop 却生效」：库存前提本身有误——本机 `MediaQuery.gestureSettings.touchSlop = 8.0dp`（Android view 上报 `physicalTouchSlop=24px / dpr 3`），所以长按 pre-accept slop = **24px**、`panSlop` = **48px**，不是 18dp/36dp（54px/108px）。更关键的是 pan 在 24px 就因「对手判负 → 竞技场默认判胜」被 accept（`arena.dart:251-263`），57px 中第一次选区变化发生在移动约 32px（t=340ms）处，两者都远小于任何「108px」。
   - ②「同样 57px 慢拖完全无效」：慢拖到达 24px 的时间 = 1500 × 24/57 ≈ **632ms > 500ms**，长按先赢；快拖到达 24px 的时间 = 600 × 24/57 ≈ **253ms < 500ms**，长按先输。pan 自己与时长无关，但**竞技场对手长按与时长强相关**，于是整体表现为时长敏感。
4. **修复**：长按在手柄热区上赢得竞技场时，把同一手势接成手柄拖拽（`_startSelectionAt` → `_handleSideAt` + `_beginHandleDrag`；`_extendSelectionTo` 优先续接 `_updateHandleDrag`；`onLongPressEnd` / `_cancelLongPress` 收尾）。修复后实机慢拖 57px/1500ms 选中「天 → 天黄」，快拖 57px/600ms 仍「落 → 落叶」。
5. **对终验 A2 的裁决**：A2 的 PASS 走的是正确的 pan 路径（不是长按重建），但它是「长按判负后竞技场默认判胜」的搭便车，而非手册假设的「pan 越过 kPanSlop」；慢拖确实是可用性缺陷，与库存文档的判断一致。

---

## 二、排查方法

1. 在 `flutter_legado/lib/src/widgets/reader/reader_text_content.dart` 加临时 `[R54DBG]` 打点（已删除，未提交），覆盖：
   - 手柄 pan：`_beginHandleDrag` / `_updateHandleDrag` / `_endHandleDrag` / `_cancelHandleDrag`
   - 长按：`_startSelectionAt` / `_cancelLongPress` / `_extendSelectionTo`（含 slop 与 originNull 分支）/ `_setSelection` / `_clearSelection`
   - 根 `Listener`：`onPointerDown`（含 MediaQuery `touchSlop`/`panSlop`/`dpr` 与手柄热区 `geom`）、临时 `onPointerUp`/`onPointerCancel`
   - 每条日志带 `t = 相对 pointerDown 的毫秒数`，避免 `debugPrint` 节流影响时间线判读
2. 重建 release APK（`flutter_legado/scripts/build-apk.ps1 -Release -BuildOnly`，`.so` 复用，纯 Dart 改动），`adb install -r`。
3. 设备复跑（logcat tag `flutter` 过滤 `[R54DBG]`）：
   - 长按选词：`input -d 3 swipe 375 612 375 612 800` → 选中「落」（选区偏移 543-543）
   - **快拖**：末端 pin 圆心 (444,706) → (501,706)，`input swipe … 600`
   - **慢拖**：重置到第 2 行「天」后，末端 pin 圆心 (125,296) → (182,296)，`input swipe … 1500`
   - 每次前后 `screencap`，并用像素分析定位 pin 圆心 / 选区灰块
4. 对照 Flutter 3.44.8 SDK 源码确认识别器语义（见 §四）。

> 设备注意：安装/重启后应用窗口 `mDisplayId` 从 2 变为 3（`dumpsys window windows`），`displayId=3 → uniqueId='local:4619826888814064386'`（`dumpsys display` 的 `mViewports`）；截图按该 uniqueId、输入用 `input -d 3`。

---

## 三、实测两条路径（logcat 原始序列）

坐标均为 Flutter 逻辑像素（物理 ÷ 3）；`t` 为相对本次 `pointerDown` 的毫秒。

### 3.1 快拖 57px / 600ms（末端 pin，`log_04_fast.txt`）

| t (ms) | 事件 | 关键字段 |
|---|---|---|
| 0 | `pointerDown` | pos=(148.0,235.3)=物理(444,706)；`onHandle:true`；sel=543-543；**touchSlop:8.0, panSlop:16.0, dpr:3.0** |
| 256 | `longPressCancel` | `onHandle:true`（长按位移越 8dp=24px 自判负） |
| 256 | `panStart` | `side:end`，pos=按下点(148.0,235.3)（`DragStartBehavior.down`） |
| 256 | `panUpdate` | pos=(156.2,235.3)＝挂起的 24px 位移一次性补上 |
| 340 | `setSelection` | 543-543 → **543-544**（「落」→「落叶」） |
| 599 | `pointerUp` / `panEnd` | pos=(167.0,235.3)＝物理(501,706)，sel=543-544 |

- 全程 **没有 `longPressStart`**；`panUpdate` 共 42 条（约 8~9ms 一条，位移线性），确认 `input swipe` 是连续小步、无「先静止」。
- 到达 24px 的时刻 = 256ms（理论 600×24/57≈253ms），< 500ms → 长按先输。
- 选区变化发生在移动约 32px 处（< panSlop 48px，更 < 108px）。

### 3.2 慢拖 57px / 1500ms（末端 pin，`log_07_slow.txt`）

| t (ms) | 事件 | 关键字段 |
|---|---|---|
| 0 | `pointerDown` | pos=(41.7,98.7)=物理(125,296)；`onHandle:true`；sel=478-478（「天」） |
| 500 | `panCancel` | pan 被长按自宣获胜淘汰（`onPanCancel`） |
| 500 | `longPressStart` | pos=**按下点**(41.7,98.7)；`onHandle:true`；`bail:true` |
| 507…1492 | `longPressMove` ×121 | 全部 `bail: originNull`，sel 始终 478-478 |
| 1500 | `pointerUp` | pos=(60.7,98.7)=物理(182,296)（总位移 57px）；sel=478-478 |

- 全程 **没有 `panStart` / `panUpdate`**（pan 已被淘汰，不会再来）。
- 到达 24px 的时刻 ≈ 632ms > 500ms → 长按先赢。

### 3.3 修复前实机行为对照（截图）

| 档位 | 前 | 后 | 判定 |
|---|---|---|---|
| 快拖 57px/600ms | `03_longpress.png`（「落」） | `04_fast_after.png`（「落叶」） | 生效 |
| 慢拖 57px/1500ms | `06_slow_before.png`（「天」） | `07_slow_after.png`（仍「天」） | **无效**（复现 R54） |

---

## 四、机制（SDK 源码证据）

- 手柄热区是 Stack 顶层的 `GestureDetector(behavior: translucent)`（`reader_text_content.dart:1551-1569`），translucent 不拦截下层命中 → 同一次按下同时进入「手柄 `PanGestureRecognizer`」与「段落 `LongPressGestureRecognizer`」的同一个手势竞技场。
- 长按 pre-accept slop 默认取 `gestureSettings?.touchSlop ?? kTouchSlop`（`fluttersdk/packages/flutter/lib/src/gestures/recognizer.dart:634-651`），位移越过即 `resolve(rejected)`（同文件 `handleEvent` 约 704-720）；`deadline` 默认 `kLongPressTimeout = 500ms`，到期 `didExceedDeadline → resolve(accepted)`（`long_press.dart`，并回调 `onLongPressStart`，其 `globalPosition` 为 `_longPressOrigin`＝**按下点**）。
- 竞技场只剩 1 个成员时其余识别器被默认判胜：`arena.dart:251-263` `_tryToResolveArena` → `_resolveByDefault`（微任务）；pan 被 accept 后 `DragGestureRecognizer.acceptGesture` 直接 `_checkDrag`（`monodrag.dart:738-843`，`onlyAcceptDragOnThreshold` 默认 `false`、`GestureDetector` 未开启），把 `_pendingDragOffset` 作为首个 `onPanUpdate` 补齐。这正是「24px 就能起手、不需要 panSlop」的原因。
- `panSlop = gestureSettings.panSlop = touchSlop × 2`（`gesture_settings.dart:41`）；`PanGestureRecognizer.hasSufficientGlobalDistanceToAccept` 用 `computePanSlop`（`monodrag.dart:1085-1091`）。
- `MediaQuery.gestureSettings` 来自 view（`DeviceGestureSettings.fromView`，`gesture_settings.dart:29-34`）；本机上报 `physicalTouchSlop = 24px`，dpr=3 → `touchSlop = 8.0dp`。页设置 `pageTouchSlop = 0`（默认）时不覆盖，故全文按 8dp 计算，而非 `kTouchSlop = 18dp`。

### 对库存清单三个「可能解释」的裁决

- ㈠「选区变化来自段落长按路径而非手柄 pan」：**快拖不成立**（快拖里长按在 256ms 就判负，根本没有 `longPressStart`）；**慢拖部分成立但是反向的**——慢拖是长按赢了，可长按在热区上按设计 bail，恰恰因此导致「无效」，而不是选区被重建。
- ㈡「`input swipe` 分步插值语义」：**不成立**。42 条 `panUpdate` 显示位移与时间线性（约 0.5px/步），且胜负只取决于「到 24px 的时刻 vs 500ms」。
- ㈢「translucent 与段落长按同场竞争」：**成立**——竞争本身是 R49 的有意设计（手柄按在手柄上时长按让位），缺陷在于「长按赢时」没有接续手柄拖拽，留下整段空转。

---

## 五、修复

### 根因

手柄拖拽起手只挂在手柄 `GestureDetector` 的 pan 回调上；慢拖时段落长按先赢、pan 被淘汰，没有任何路径建立 `_handleDrag` 状态，后续移动被长按回调吞掉（`origin == null` 早退）。

### 方案（最小改动：长按赢在手柄上时把同一手势接成手柄拖拽）

`flutter_legado/lib/src/widgets/reader/reader_text_content.dart`：

| 位置 | 改动 |
|---|---|
| `:670-684` `_startSelectionAt` | `onHandle` 分支由「仅 bail」改为：`_handleSideAt(down)` → `_beginHandleDrag(side, down)`，后续移动续接拖拽 |
| `:714-720` `_extendSelectionTo` | 若 `_handleDrag.value != null`（慢拖手柄起手）→ `_updateHandleDrag(pos)` 并返回；否则维持原长按字符级扩展 |
| `:704-711` `_cancelLongPress` | 手柄起手的长按被取消（指针取消等）时 `_cancelHandleDrag()` 收尾 |
| `:1421-1428` `onLongPressEnd` | 拖拽中走 `_endHandleDrag()`（清拖拽 + 重算几何 + 重弹浮条），否则原 `_showSelectionToolbar()` |
| `:759-762` `_beginHandleDrag` 文档 | 注明两个入口：pan 获胜（快拖）/ 长按在手柄上起手（慢拖），均传按下点 |
| `:1023-1042` `_handleSideAt`（新增） | 按与 `_buildHandleHitBox` 同一套热区几何反查侧别；两侧都命中（极近/重叠）时取圆心更近的一只，与 `_resolveHandleHitRects` 的「最近 pin」口径一致 |

不改布局、不改手柄几何/热区、不改手势竞技场结构；快拖 pan 路径与正文长按起选路径保持原样。

### 红 → 绿测试

新增 3 个测试（前 2 个在修复前实测失败，修复后通过；第 3 个为慢拖的翻页门控回归）：

| 文件:行 | 测试 | 修复前 | 修复后 |
|---|---|---|---|
| `test/widget/reader_char_selection_test.dart:915` | 慢速拖动：长按赢得竞技场后仍能拖末端手柄（R54） | **FAIL**（按 600ms 后拖 8×5dp：`after.endInclusive` 未变，选区停在 `ab`） | PASS |
| `test/widget/reader_char_selection_test.dart:983` | 慢速拖动：长按赢得竞技场后仍能拖起点 pin，抓起点就是起点 | **FAIL**（`Expected: 'start' Actual: <null>`，`debugDraggingSide` 为空＝从未建立拖拽） | PASS |
| `test/widget/reader_selection_turn_guard_test.dart:291` | 故障1c：慢速起手（长按赢竞技场）拖手柄仍可拖且不得翻页（R54） | 未单独跑红（同机理，`endInclusive` 断言不成立；作为慢拖翻页门控回归） | PASS |

### 实机复验（修复后终版 APK，无调试日志）

| 档位 | 前 | 后 | 结果 |
|---|---|---|---|
| 快拖 57px/600ms（末端 pin 「落」） | `10_fix_longpress.png` pin 圆心 380.5 / 444.5 | `11_fix_fast_after.png`：pin 380.5 / **508.5**，选中「落叶」 | 生效（+1 字，与修复前一致） |
| 慢拖 57px/1500ms（末端 pin 「天」） | `12_fix_slow_before.png` pin 圆心 72.5 / 125.5（「天」） | `13_fix_slow_after.png`：pin 72.5 / **189.0**，选中「天黄」，浮条重现，仍在 3/6 页 | **生效（修复前不变）** |

（`08_fix_launch.png` 书架、`09_fix_open_book.png` 进入 3/6 页后基线；`10_fix_longpress.png` 长按选「落」；`12_fix_slow_before.png` 重置到「天」后的基线。）

---

## 六、门禁

| 项 | 命令 | 结果 |
|---|---|---|
| 静态分析 | `flutter analyze` | `No issues found!` |
| 选区测试 | `flutter test test/widget/reader_char_selection_test.dart` | `+26: All tests passed!` |
| 翻页门控测试 | `flutter test test/widget/reader_selection_turn_guard_test.dart` | `+14: All tests passed!` |
| widget 全量 | `flutter test test/widget/` | `+2417: All tests passed!`（基线 2409：+3 本单新增，其余为同工作区其它线新增测试） |
| unit 全量 | `flutter test test/unit/` | `+3836 ~1: All tests passed!`（与基线一致：3836 + 1 skipped） |
| 调试日志清理 | `grep -n "R54DBG\|_r54" reader_text_content.dart` | 无匹配，未提交任何 `[R54DBG]` |
| 设备恢复 | `cmd uimode night auto`、`am force-stop`、`rm /sdcard/*.xml` | night=auto；进程数 0；残留 xml 0 |

> 注：全量 widget 首轮（02:37-02:42）曾出现 1 个与 R54 无关的失败 `theme_config_test.dart: R55 ④ 动态取色卡…`（同工作区 R55 线当时正在编辑 `theme_config_screen.dart` / `custom_theme_screen.dart`，一度使整仓编译失败）；待其编辑完成后复查 `flutter analyze` 通过、两套全量重跑均全绿（上表）。本单未触碰 `theme_config_screen.dart` 等他人文件。

---

## 七、剩余不确定与建议

1. **本机 `touchSlop` 由设备上报（8dp）**；不同真机 8~18dp 不等，长按判负/获胜的分界时间（`500ms` 对应行程 = `touchSlop / 速度`）会随设备漂移。修复后两条路径都汇入同一个 `_handleDrag` 状态机，行为不再依赖谁赢竞技场；但分界点仍存在，只是不再表现为「失效」。
2. **慢拖前 500ms 仍无拖动反馈**（长按 deadline 到点才建立拖拽）。这是「不绕开竞技场」的最小修复代价；用户自然慢拖在 8dp(24px) 内停住 500ms 的窗口很小，且 500ms 后即跟随。若产品要求「按下即可零延迟拖」，需改为根 `Listener` 直接驱动（移除手柄 `GestureDetector` pan），影响面更大，建议另立项评估。
3. **快拖起手依赖「长按判负 → 竞技场默认判胜」**：依赖 `onlyAcceptDragOnThreshold=false`（SDK 默认）与竞技场内仅 pan/长按两方。若未来在同一段落竞技场加入新的识别器（如 tap/双击），胜者可能再变；已用「常规起手（多行页）」「慢速起手（末端/起点）」「翻页门控」等测试兜底。
4. **设备端仅复验了末端 pin 的慢拖**；起点 pin 慢拖由单测 `reader_char_selection_test.dart:983` 覆盖（起点向左扩展、终点不动、无跳行），未在实机单独截图。
5. **终版验证 APK 构建时工作区包含其它线（R55 主题等）未提交改动**：只影响无关模块；R54 提交仅含 `reader_text_content.dart`、两个测试文件、本报告与 `docs/evidence/batch54_r54_investigation/`。

---

## 八、证据清单（`docs/evidence/batch54_r54_investigation/`）

| 文件 | 说明 |
|---|---|
| `01_launch.png` / `02_open_book.png` | 修复前（带 `[R54DBG]` 构建）书架与 3/6 页基线 |
| `03_longpress.png` | 长按选「落」（选区 543-543），pin 380.5 / 444.5 |
| `04_fast_after.png` | 快拖 57px/600ms 后：「落叶」（543-544） |
| `05_reset_attempt_on_handle.png` | 在旧手柄热区上长按被识别为 onHandle（选区不变）——佐证热区覆盖范围 |
| `06_slow_before.png` / `07_slow_after.png` | 慢拖前/后：仍为「天」（478-478），修复前无效复现 |
| `log_03_longpress.txt` | 长按起选日志（`longPressStart t=500`、`setSelection 543-543`） |
| `log_04_fast.txt` | 快拖全量日志（`pointerDown t=0 → longPressCancel t=256 → panStart t=256 → setSelection t=340 → panEnd t=599`） |
| `log_07_slow.txt` | 慢拖全量日志（`pointerDown t=0 → panCancel t=500 → longPressStart t=500 bail → longPressMove×121 originNull → pointerUp t=1500`） |
| `08_fix_launch.png` / `09_fix_open_book.png` | 修复后终版 APK 书架与 3/6 页基线 |
| `10_fix_longpress.png` | 修复后长按选「落」（pin 380.5 / 444.5） |
| `11_fix_fast_after.png` | 修复后快拖 57px/600ms：「落叶」（pin 380.5 / 508.5） |
| `12_fix_slow_before.png` | 修复后慢拖基线：「天」（pin 72.5 / 125.5） |
| `13_fix_slow_after.png` | 修复后慢拖 57px/1500ms：「天黄」（pin 72.5 / 189.0），浮条重现、3/6 页 |
