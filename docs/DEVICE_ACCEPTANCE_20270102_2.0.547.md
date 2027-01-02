# 2.0.547 设备验证报告 —— 正文长按菜单（浮条样式 / 折叠项 / 笔记快捷标记卡 / 多行展示 / 手柄描边 / 回归）

- 验证日期：2027-01-02（UTC+8）
- 验证角色：qa-engineer 设备验收子代理（只做验证与取证，未修改应用源码与测试文件，未 git commit）
- 被测版本：`io.legado.flutter_legado` **2.0.547**（versionCode **548**），**debug 变体**
- 被测提交：仓库 HEAD `393f83e8c4`（版本递增 2.0.547+548）；功能提交 `bbd07c98b1`（feat(ui): 正文长按菜单对齐参考版：浮条样式、折叠项列表与笔记快捷标记卡片）
- Rust .so：按前几轮做法不重新编译；构建日志 `grep -cE "cargo|rustc"` = 0
- 设备：MuMu「Test测试」实例（index 1）：SM-G9900 / Android 15 / 1080x1920 / density 480 / adb shell uid=2000（非 root）
- 端点：`192.168.100.62:5555`（执行前重新探测：MuMuManager `info -v all` index=1 `Test测试` `player_state=start_finished` → `sh -v 1 -c "ip addr show"` → `inet 192.168.100.62/24` → `adb connect` → `adb devices -l` 显示 `device product:r9q model:SM_G9900`）
- 对照基准：参考版 `io.legato.kazusa` 3.26.34（源码 `ReaderCanvasSurface.kt` / `TextActionSelectionMenu.kt` 与 `docs/RESEARCH_READER_INTERACTION_PARITY_20261229.md`「一、正文长按菜单」）
- 证据目录：`docs/evidence/batch_2.0.547_acceptance/`
- 坐标换算：density 480，3 像素 = 1 dp；竖屏 1080×1920 = 360×640dp
- 状态：**已完成**

---

## 〇、验证结果表

| 项 | 内容 | 结论 |
|---|---|---|
| 环境 | 构建 / 安装 / 版本确认 | **PASS**（2.0.547 / versionCode 548；BUILD_EXIT=0；INSTALL_EXIT=0；cargo/rustc=0） |
| 长按时序 | 500/600/650/700ms 长按触发时序（自管 600ms） | **PASS**（600ms 前无选区、650ms 起选区出现，与参考版 600ms 一致） |
| 浮条截图 | 长按浮条 + 结构导出 | **PASS**（`our_09_toolbar.png/.xml`） |
| 浮条样式量化 | 项间分隔线 / 右侧单按钮 / 图标 16dp / 卡片 surfaceBright·elevation6·圆角12 / 水平落位 / 宽 ≤ 屏宽−32dp / 垂直落位 | **PASS**（含上翻落位实测；startX 见 OBS-547-03） |
| 折叠项列表 | 某项设折叠 → 右 ⋮ → 二级列表 → 点折叠项执行并收菜单 → 恢复配置 | **PASS** |
| 笔记快捷标记卡 | 选字点笔记 → 快捷标记卡 → 点色/效果落库 → 备注 450ms 防抖 → 重开同位置既有标记+删除 → 删除消失 | **PASS**（落库表为 `book_marks`，见 OBS-547-01） |
| 多行展示 | expandTextMenu=true 多行菜单 ≤300dp 可滚动，末尾编辑菜单项行 | **PASS** |
| 手柄圆点描边+白影 | our_10_handles_zoom.png 像素值 + 源码对照参考版 | **PASS**（白色圆盘 + 选区色描边 + 下移 2dp 25% 黑阴影，与参考版逐笔一致） |
| 回归 | 复制/分享/字典等动作、翻页/选区/菜单关闭、logcat crash=0 | **PASS** |
| 清理 | 删测试书/清记录/恢复 prefs 与 DB 基线 | **完成**（终态 DB 与 546 干净基线逐表零差异；prefs md5 与 547 基线一致） |

---

## 一、环境与版本

| 项 | 内容 |
|---|---|
| 端点探测 | MuMuManager `info -v all` → index=1 `Test测试`，`is_android_started=true`、`player_state=start_finished`；`sh -v 1 -c "ip addr show"` → `inet 192.168.100.62/24`；`adb connect 192.168.100.62:5555` → `adb devices -l` 显示 `192.168.100.62:5555 device product:r9q model:SM_G9900` |
| 构建 | `flutter build apk --debug` → **BUILD_EXIT=0**（Gradle 27.8s）；`grep -cE "cargo\|rustc"` = **0**（未重编 Rust）；APK **336,221,627 字节**；`00_build_log.txt` |
| 安装 | `adb install -r app-debug.apk` → `Success: streamed 336221627 bytes`、`INSTALL_EXIT=0`（保留数据，未卸载/未清数据），`00_install_log.txt` |
| 版本确认 | `dumpsys package io.legado.flutter_legado` → **versionName=2.0.547 / versionCode=548 / DEBUGGABLE**；lastUpdateTime=2027-01-02 13:02:54；firstInstallTime=2026-11-19 08:20:16（未变） |
| 参考版 | `io.legato.kazusa` **3.26.34**（versionCode 19103） |
| 验证前基线 | prefs：`00_baseline_prefs.xml` md5 **1e248ff70f70d68e53beb8fd39591975**；DB：`00_baseline_legado.db` user_version=123、integrity=ok、books=1、chapters=28、readRecord=2、readRecordDetail=0、readRecordSession=0、readRecordDaily=2（**注意：本轮基线在测试书已导入后捕获，见 OBS-547-02**） |
| 测试书 | `qa_book_547.txt`（135,837 字节，留档于证据目录），本地导入（`our_01`~`our_05`） |
| 设备时钟 | 比宿主快约 36 s（宿主 16:52:05 = 设备 16:52:41），日志时间戳以设备为准 |
| 稳定性 | 全程 `adb logcat -b crash \| grep -c io.legado.flutter_legado` = **0** |

---

## 二、长按时序（证据 our_06~our_08）

正文长按已改为自管时长（源码 `reader_text_content.dart:33` `_kReaderLongPressTimeout = Duration(milliseconds: 600)`，`RawGestureDetector` 显式指定，对齐参考版 `LONG_PRESS_TIMEOUT_MILLIS=600L`）。

设备实测（同一点位长按，截图 + 选区高亮像素计数）：

| 时长 | 证据 | 选区高亮像素（y260..880） | 浮条 |
|---|---|---|---|
| 未按（基线） | `our_05_reader.png/.xml` | 5153（基线噪声） | 无 |
| 500ms | `our_06_press500ms.png/.xml` | 5153 | 无 |
| 600ms | `our_07_press600ms.png/.xml` | 5153 | 无 |
| 650ms | `our_08_press650ms.png` | **14157** | 无（选区刚建立） |
| 700ms | `our_08_press700ms.png` | 14157 | 无（按住中） |
| 松手 | `our_09_toolbar.png/.xml` | 选区保持 | **浮条出现** |

结论：长按阈值落在 **600~650ms**（600ms 时未触发、650ms 已建立选区），与参考版 600ms 阈值一致（50ms 采样粒度内的正常偏差）。**PASS**。

---

## 三、浮条样式量化（证据 our_09_toolbar.xml + 像素测量）

`our_09_toolbar.xml` 浮条结构：

- 横向滚动区 `HorizontalScrollView` `[48,893][897,1079]`，内含一级项：复制 `[48,893][200,1079]`、分享 `[200,893][335,1079]`、浏览器 `[335,893][509,1079]`、朗读 `[509,893][644,1079]`、书签 `[644,893][778,1079]`、笔记 `[778,893][897,1079]`（其余项横向滚动）
- 右侧单按钮 `[900,926][1032,1046]`，content-desc「管理选择菜单」（齿轮）
- 选区段落节点 `[60,267][1020,1124]`（第1章第1段，long-clickable）

### 3.1 逐项量化对照

| 检查项 | 参考版预期 | 实测 | 结论 |
|---|---|---|---|
| 项间分隔线 | 无（仅项间 padding） | 项节点连续相接（复制右 200 = 分享左 200，…），**无分隔线** | **PASS** |
| 右侧按钮 | 单按钮（有折叠项 ⋮ / 无折叠项齿轮） | 仅 1 个「管理选择菜单」齿轮节点，无独立「更多」按钮 | **PASS** |
| 按钮前竖线 | 一条竖向分割线 | x=897~899 存在 3px 竖线（色 97,90,88，y≈885..1016），位于滚动区与按钮之间 | **PASS** |
| 图标尺寸 | 16dp | 复制项图标字形 bbox 39×44px = 13.0×14.7dp（16dp 名义框内字形占位） | **PASS** |
| 图标颜色 | onSurface | 图标字形暖灰（143~193 灰阶），与 onSurface 灰阶一致（非旧版 primary 彩色） | **PASS** |
| 卡片颜色 | surfaceBright | 卡片面 (106,106,106)，比阅读菜单底面板 surface (76,76,76) 更亮，符合 surfaceBright（源码 `text_selection_panel.dart:1074` 显式 `surfaceBright`） | **PASS** |
| elevation | 6.dp | 源码 `Material(elevation: 6)`；截图卡片四周有投影（角落 (53,53,53) 过渡） | **PASS** |
| 圆角 | 12.dp | 左上角曲线圆心 (84,929)，半径实测 36px=12dp（y=895→x73，y=928→x48） | **PASS** |
| 宽约束 | ≤ 窗宽 − 32dp | 卡片 48..1031 = **984px = 328dp = 360−32dp** | **PASS** |
| 卡片高度 | — | 893..1079 = 187px = 62.3dp | — |

### 3.2 垂直落位（下翻：endBottomY + 14dp + 4dp）

选区结束行底 `endBottomY` ≈ 839px（选区高亮连续带下缘）。卡片上沿 893px：893 − 839 = **54px = 18dp = 14dp（选择柄净空）+ 4dp（文字边距）** → 与参考版 `y = endBottomY + cursorHandleClearance(14) + textMargin(4)` 一致。**PASS**

### 3.3 垂直落位（上翻：startTopY − 高 − 4dp）

底部选字（第4段，选区高亮 y≈1570..1700，`our_42_bottom_selection`）：卡片上沿 1372px，选区上沿 1570px → 1570 − 1372 = 198px = 186px（卡高）+ 12px（4dp）→ 与参考版 `y = startTopY − popupHeight − 4dp` 一致（下方空间不足自动上翻）。垂直夹取 12dp 在源码 `.clamp(_marginVertical, maxTop)`。**PASS**

### 3.4 水平落位与 16dp 边距

- 卡片左 48px = 16dp、右 1031px = 1080−48（16dp 边距）。
- 源码 `_ReaderToolbarLayoutDelegate` 已实现 `left = (selectionStartX ?? bounds.left).clamp(16, maxLeft)`（`text_selection_panel.dart:1688`，对齐参考版 `x = startX`，不再相对选区居中）。
- **默认 10 个一级项时卡片恒为最大宽 328dp**（内容超宽横向滚动），`maxLeft = 屏宽 − 卡宽 − 16 = 16`，故左缘恒被夹取到 16dp（48px），此时 startX 与居中两种算法结果相同、无法从像素区分（OBS-547-03）。本次实测左 48px 与参考版在同等「卡片撑满」场景一致。

---

## 四、折叠项列表（证据 our_12~our_25）

流程：齿轮 → 「编辑选择菜单」配置 → 字典「移动到」→「移至折叠」→ 保存 → 重选 → 右按钮变 ⋮ → 点 ⋮ → 二级列表 → 点「字典」执行 → 恢复配置。

| 步骤 | 证据 | 结果 |
|---|---|---|
| 配置弹层三组（一级 10 / 折叠 / 隐藏）+ 移动菜单 | `our_12`~`our_14` | 「编辑选择菜单」含「一级菜单（10）/折叠菜单/已隐藏项目」三组 + 上移/下移/移动到 + 恢复默认/取消/保存 |
| 字典移至折叠 | `our_14_dict_moved_collapsed.xml` | 一级菜单（9）、折叠菜单（1） |
| 保存后重选，右按钮变 ⋮ | `our_17_toolbar_with_more.xml` | 右侧按钮 content-desc「更多」（⋮），替换了齿轮「管理选择菜单」 |
| 点 ⋮ 出二级列表 | `our_18_more_menu_open.xml` | **返回** `[432,641][1032,761]` → **字典** `[432,764][1032,896]` → **编辑菜单项** `[432,899][1032,1019]`（顶部返回箭头 + 折叠项 + 底部编辑菜单项，与参考版结构一致） |
| 点折叠项执行并收菜单 | `our_19_dict_executed.xml` | 点「字典」→ 弹出词典对话框（选中文本「设」，海词/有道等 6 个 Tab），浮条与二级列表已收起 |
| 恢复配置 | `our_22`~`our_25` | 编辑菜单项 → 折叠菜单（1）→ 字典「移动到」→ 移至一级 → 保存；重选后右按钮回到齿轮「管理选择菜单」（`our_26_before_mark.xml`） |

**结论（折叠项列表）**：**PASS**。设折叠后右侧单按钮为 ⋮；二级列表结构（返回箭头 + 折叠项 + 编辑菜单项）与参考版一致；点折叠项执行动作并收菜单；配置已恢复。

---

## 五、笔记快捷标记卡（证据 our_26~our_34 + DB 快照）

流程：选字 → 点「笔记」→ 快捷标记卡 → 点预设色落库 → 点效果落库 → 备注防抖落库 → 重开同位置出删除按钮 → 删除消失。

### 5.1 卡片结构与尺寸（`our_27_marking_card.xml`）

- 卡片容器 `[48,608][1032,1109]` → **宽 984px = 328dp = 窗宽−32dp** ✓
- 预设色行 `HorizontalScrollView` `[78,644][1002,722]`（约 10 个色圆点 + 取色器，横向可滚）
- 效果行 `HorizontalScrollView` `[78,746][1002,917]`：**7 种效果** = 单实线 / 波浪线 / 虚线 / 删除线 / 荧光 / 背景色 / 字体色
- 备注框 `EditText` `[78,941][1002,1073]`
- 源码 `ReaderQuickMarkingCard`（`quick_marking_card.dart`，key `quick-marking-card/colors/effects/note/delete`）

### 5.2 落库验证（实际表为 `book_marks`，OBS-547-01）

| 操作 | 证据 | DB `book_marks` 结果 |
|---|---|---|
| 点预设色 | `our_28_mark_color_tapped` / `db_after_color.db` | 新增 1 行：anchorJson `selectedText="设"、chapterPosition=14`；styleJson `bgColor=871647304`（0x33F3E0C8，BG 效果 20% alpha） |
| 点「波浪线」 | `db_after_effect.db` | styleJson 更新为 `underlineMode=3、underlineColor=4294199368`（wave） |
| 备注输入 `qa-note-547` | `our_29_note_filled` / `db_after_note.db` | note=`qa-note-547`，updatedAt 更新（450ms 防抖） |
| 重开同位置 | `our_33_marking_reopen.xml` | 备注框回显 `qa-note-547`，出现**「删除笔记」**按钮 `[611,1097][1002,1241]` |
| 点删除笔记 | `our_34_marking_deleted` / `db_after_delete.db` | `book_marks` 计数 0（删除消失） |

**结论（笔记快捷标记卡）**：**PASS**。卡片宽 328dp、预设色+取色器+7 效果+备注框齐全；点色/效果实时落库（`book_marks`）、备注 450ms 防抖落库；重开同位置识别既有标记并显示删除按钮；删除后 DB 归零。

---

## 六、多行展示（expandTextMenu=true）（证据 our_35~our_41）

| 步骤 | 证据 | 结果 |
|---|---|---|
| 打开配置，多行展示开 | `our_36_multiline_toggled.xml` | 「多行展示」checked=true |
| 保存后长按 | `our_38_multiline_menu.xml` | 多行 FlowRow 布局：第1行 复制/分享/浏览器/朗读，第2行 书签/笔记/字典/替换/编辑，第3行 **全文搜索 + 「编辑菜单项」**（末尾行） |
| 高度 | 同上 | 608..1166 = 558px = 186dp（< 300dp，全部项装下无需滚动） |
| 源码约束 | `text_selection_panel.dart:1185-1191` | `_buildMultiLineMenu` 用 `BoxConstraints(maxHeight: 300)` + `Wrap`（超 300dp 纵滚） |
| 恢复 | `our_41_back_singleline.xml` | 多行展示关 + 保存后回到单行浮条（齿轮按钮） |

**结论（多行展示）**：**PASS**。多行换行排布、末尾「编辑菜单项」行、最大高 300dp 可纵滚（源码约束，10 项时 186dp 未触发滚动）。

---

## 七、手柄圆点描边 + 白影（证据 our_10_handles_zoom.png + 源码核对）

参考版实现（`ReaderCanvasSurface.kt:1925-1986`）：

1. `handleShadowPaint`：`color = Color.White.toArgb()` + `setShadowLayer(4dp 模糊, 0, 2dp 下移, 0x40000000=25% 黑)` → 白色圆盘并带下方黑色柔和阴影；
2. `drawCircle(handleColor, radius, center, style = Stroke(2dp))` → 选区色 2dp 描边。

即参考版为「**白色圆盘 + 选区色 2dp 描边 + 下移 2dp 的 25% 黑阴影**」（研究文档 §1.4 中「空心圆/无填充」为笔误：`color=Color.White` 实为白色填充）。

我方 2.0.547（`reader_text_content.dart:2055-2113`）逐笔对应：

| 笔 | 参考版 | 我方 2.0.547 | 一致 |
|---|---|---|---|
| 阴影 | `setShadowLayer(4dp, 0, 2dp, 0x40000000)` | `MaskFilter.blur(sigma 2.4)` + 下移 `_shadowOffsetY=2dp` + `Color(0x40000000)` | **一致** |
| 圆盘 | `drawCircle(color=White, radius=7dp)` | `fillPaint = Colors.white` + `drawCircle(radius 7dp)` | **一致** |
| 描边 | `Stroke(2dp)` 选区色 | `circlePaint` 选区色 + `strokeWidth 2dp` | **一致** |
| 竖线 | `drawLine(2dp, StrokeCap.Round)` | `linePaint` 2dp + `StrokeCap.round` | **一致** |

像素证据（`our_10_handles_zoom.png`）：手柄竖线选区色 (217,207,206)；圆点处白色 (255,255,255) 圆盘 + 选区色描边环；下移阴影在深色背景上为 25% 黑（偏暗、肉眼弱，属预期）。**PASS**。

---

## 八、回归（证据 our_43~our_50）

| 检查 | 方法/证据 | 结果 |
|---|---|---|
| 复制 | 点「复制」→ 浮条收起 + 选区清空，无崩溃（`our_43/our_44`） | **PASS** |
| 分享 | 点「分享」→ 系统分享面板弹出（标题「分享文本」+ 选中文本「设」+ 复制按钮 + 阅读/阅读·搜索/阅读·导入 目标，`our_46_share_sheet`） | **PASS** |
| 字典 | 折叠项「字典」→ 词典对话框（本地/海词中文/海词英文/有道/哔哩/百度汉语 6 Tab，`our_19`） | **PASS** |
| 翻页 | 右滑下一页 → 页号 1/22→（内容 desc 出现 2/22、3/22，`our_48_next_page`） | **PASS** |
| 阅读菜单开/关 | 点中央打开（目录/朗读/全文搜索/上一章/下一章可见，`our_49`）→ 再点中央关闭（`our_50`） | **PASS** |
| 选区关闭 | 点卡片外（TapRegion）关闭标记卡/浮条（`our_30/our_31`） | **PASS** |
| 布局告警 | 本轮 `logcat -d \| grep -ciE "RenderFlex overflowed"` = **0**；app_log.txt 保持 25 行（本轮 0 新增） | **PASS** |
| 崩溃 | 全程 `logcat -b crash` 计数 = **0** | **PASS** |

---

## 九、清理记录

| 项 | 清理前 | 清理后 |
|---|---|---|
| 测试书 | books=1（qa_book_547）、chapters=28 | 删 `books where name='qa_book_547'`、`chapters where bookUrl like '%qa_book_547%'` ⇒ books=0、chapters=8（仅基线 2+6） |
| 测试记录 | readRecordDetail=1、readRecordSession=1（均 qa_book_547） | 删除；`sqlite_sequence.readRecordSession` 归位 54 ⇒ readRecordDetail=0、readRecordSession=0 |
| 标记 | book_marks=0（已删除） | book_marks=0 |
| DB | user_version=123、integrity=ok | 写回后 **integrity=ok**；终态 `cl_04_db_veryfinal.db` 与 546 干净基线 `00_baseline_legado.db` **逐表逐行 diff tables: []** |
| prefs | 测试期间写入 `readSliderMode=0`、`reader_adv_custom_text_color=4294967295` | 用 `00_baseline_prefs.xml` 写回；`cl_05_prefs_veryfinal.xml` md5 **1e248ff70f70d68e53beb8fd39591975** = 547 基线；重启后仍一致 |
| 外部文件 | `/sdcard/Download/qa_book_547.txt`（135,837 字节）、`cache/file_picker/1798866235054` | 全部删除；`/data/local/tmp` 临时文件已删 |
| 应用状态 | — | 重启 `cl_01_final_home` / `cl_03_final_home2`：书架空态「书架还空着，先去搜索书籍或从书籍里添加吧！」；`logcat -b crash` = 0 |

---

## 十、证据索引（主要文件）

| 证据 | 内容 |
|---|---|
| `00_build_log.txt`、`00_install_log.txt`、`00_baseline_prefs.xml`、`00_baseline_legado.db` | 构建（BUILD_EXIT=0、Gradle 27.8s、cargo/rustc=0、APK 336,221,627）、安装（streamed 336221627）、基线 prefs（md5 1e248ff7）/DB |
| `qa_book_547.txt` | 测试书留档（135,837 字节） |
| `our_01`~`our_05` | 首页/更多/选择器/导入对话框/阅读页 |
| `our_06`~`our_08` | 长按时序（500/600/650/700ms） |
| `our_09_toolbar.png/.xml` | 长按浮条 + 结构导出（浮条样式量化依据） |
| `our_10_handles_zoom.png`、`our_11_toolbar_crop.png` | 手柄放大、浮条裁剪 |
| `our_12`~`our_25` | 折叠项列表全流程（配置→折叠→⋮→二级列表→执行→恢复） |
| `our_26`~`our_34` | 笔记快捷标记卡全流程（卡片→点色→效果→备注→重开删除） |
| `our_35`~`our_41` | 多行展示全流程（开→多行菜单→恢复单行） |
| `our_42` | 底部选字上翻落位 |
| `our_43`~`our_50` | 回归（复制/分享/翻页/菜单开关） |
| `cl_01`~`cl_05` | 清理终态（空书架、DB/prefs 终态、crash=0） |
| `db_after_*.db`、`db_clean_state.db`、`db_cleaned_final.db`、`db_preclean.db` | DB 落库快照（含 WAL） |
| `dbq.py`、`tools.sh`、`an.py` | 取证脚本（DB 计数/标记、截图/结构采集、像素采样） |

---

## 十一、结论与观察项

**验证结论：正文长按菜单 2.0.547 全部验证项 PASS，未发现缺陷。**

- **浮条样式**：项间无分隔线、右侧单按钮（折叠项时 ⋮/无折叠项时齿轮）+ 一条竖线、图标 16dp（onSurface）、卡片 surfaceBright + elevation 6 + 圆角 12dp、宽 = 窗宽−32dp（328dp）、垂直落位下翻 endBottomY+14+4 / 上翻 startTopY−高−4 / 夹取 12dp —— 逐项量化与参考版一致。
- **折叠项列表**：设折叠 → 右 ⋮ → 二级列表（返回箭头 + 折叠项 + 编辑菜单项）→ 点折叠项执行并收菜单，配置可恢复。
- **笔记快捷标记卡**：宽 328dp、预设色+取色器+7 效果+备注框齐全；点色/效果/备注实时落库（450ms 防抖）；重开同位置出删除按钮；删除后 DB 归零。
- **多行展示**：换行排布 + 最大高 300dp 可纵滚 + 末尾「编辑菜单项」行。
- **手柄**：白色圆盘 + 选区色 2dp 描边 + 下移 2dp 25% 黑阴影，与参考版源码逐笔一致。
- **回归**：复制/分享/字典/翻页/选区/菜单开关均正常，无崩溃（crash=0）、无布局告警。
- **清理**：测试书与测试记录删除，prefs 写回 547 基线（md5 一致），终态 DB 与 546 干净基线逐表逐行零差异，书架空态。

**观察项（非缺陷）**：

- **OBS-547-01** `dbq.py` 的 `markings` 命令查询表名 `book_marking` 与实际不符：快捷标记落库表为 **`book_marks`**（`id/bookUrl/bookName/bookAuthor/chapterIndex/anchorJson/styleJson/note/chapterName/enabled/createdAt/updatedAt`），锚点与样式存于 `anchorJson`/`styleJson` JSON（含 `selectedText/chapterPosition/normalizedTextHash` 与 `underlineMode/bgColor/textColor`）。本报告 §5 的落库证据以 `book_marks` 实测为准；建议后续修正 dbq.py。
- **OBS-547-02** 本轮 `00_baseline_legado.db` 是在测试书已导入后捕获的（books=1、chapters=28），与 546 轮基线（books=0、chapters=8）口径不同。清理按任务要求「删测试书」执行，终态 books=0/chapters=8，并与 546 干净基线逐表逐行比对一致（diff tables: []）。
- **OBS-547-03** 单行浮条在默认 10 个一级项时内容超宽横向滚动、卡片恒为「窗宽−32dp」最大宽，故左缘恒被水平夹取到 16dp（48px），此时「startX 左对齐」与「居中」像素不可区分。源码已实现 startX 左对齐（`selectionStartX ?? bounds.left`，对齐参考版），但需把大部分项折叠、使卡片收窄后才能从像素层面直接观测。

编写者：qa-engineer（设备验收子代理） ｜ 2027-01-02
