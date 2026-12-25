# 台账重采 —— 我方 2.0.519 基线（P1/P2/P3 + 深色 + 第二套深色）

- 日期：2026-12-25（13:06–13:5x，设备时钟 CST）
- 设备：MuMu 实例 0「Test2」，adb 端点 `192.168.100.63:5555`（Android 15 / SM-G9900 伪装 / 1080×1920@480dpi）
- 被测包：`io.legado.flutter_legado` **2.0.519（versionCode 520，release）**
- 产出目录：`docs/parity_shots/ours_2.0.519/`（**20 PNG + 20 同名 XML**）
- 范围：A 组浅色 9 屏（10 帧，含 3-4 下滑帧）+ B 组深色 5 屏 + C 组可选第二套深色 A屏黑（AMOLED）5 屏
- 未改任何代码、未改任何台账文件（仅新增本报告与证据目录）
- 本地过程日志（gitignore 的 `.tmp/`，不入库）：`.tmp/recapture_519_light.log`、`.tmp/recapture_519_dark.log`、`.tmp/recapture_519_c.log`、`.tmp/recapture_519_c2.log`、`.tmp/recapture_519_results.json`；驱动 `.tmp/recapture_519.py`、`.tmp/recapture_519_c2.py`

---

## 1. 设备与版本实测

| 项 | 实测值 | 证据命令 |
|---|---|---|
| adb | `D:\Program Files\MuMuPlayer\nx_main\adb.exe`（1.0.41 / 36.0.0；不在 PATH，显式路径调用） | `adb version` |
| 端点 | `192.168.100.63:5555` → `device` | `adb devices` |
| 型号 / 系统 | `SM-G9900` / `ro.build.version.release=15`（SDK 35） | `getprop` |
| 屏幕 / 密度 | 1080×1920 / 480dpi | `wm size; wm density` |
| **安装前设备版本** | `versionName=2.0.519` / `versionCode=520`，`firstInstallTime=2026-11-15 08:15:16`，`lastUpdateTime=2026-12-25 03:56:42` | `dumpsys package io.legado.flutter_legado` |
| 本轮安装动作 | **未重装**（设备已是目标版本 2.0.519+520，`--only` 回包校验直接通过） | 驱动 `check_version()` |
| **安装后设备版本** | 同前（本轮无写包操作，版本未变） | 同上 |
| 本地产物 APK | `flutter_legado/build/app/outputs/flutter-apk/app-release.apk`，221,904,444 字节，mtime 2026-12-25 03:54，SHA-256 `46f0700368097b220b2574019344958e973692adcaf00229645c9bb8d3ed878b`（与 `DEVICE_ACCEPTANCE_20261225_2.0.519.md` 一致，对应设备 lastUpdateTime 03:56:42） | `sha256sum` / `ls -l` |
| 系统夜间模式 | 开始时 `auto`；A 组期间 `cmd uimode night no`；B/C 组期间 `cmd uimode night yes`；**结束恢复 `auto`（复核输出 `Night mode: auto`）** | `cmd uimode night` |
| 应用进程 | 结束时 `am force-stop io.legado.flutter_legado`，`ps -A \| grep -c flutter_legado` = **0** | 结束时复核 |
| `/sdcard/*.xml` | 结束时 `rm -f /sdcard/*.xml /sdcard/.parity_ui.xml /sdcard/.parity_shot.png`，复核 `No such file or directory` | 结束时复核 |

### 1.1 设备数据状态（影响采集路径，如实登记）

| 项 | 实测 | 对采集的影响 |
|---|---|---|
| 书架 | `big_gbk_cn`（本地 TXT，共 40 章，在读第 25 章）+ `QA25 段评书`（2 章）；本批全部阅读/详情/目录基线的数据主体为 `big_gbk_cn` | 脚本默认读 `斗罗大陆`；本轮按实机数据改用 `big_gbk_cn` |
| 搜索书源 | 搜索历史「测试」触发搜索报 `书源搜索失败：Parser error: 书源未配置 searchUrl`，结果 0 | 搜索路径不可用；1-8 详情改走「书架长按书卡」直达详情（2.0.519 实测长按即进详情页） |
| TXT 目录规则 | 0 条（空态「暂无目录规则」） | `01_txt_toc_rule.png` 为**空态**版本 |
| 我的页（2.0.519 新布局） | 顶部：帮助/我的/**Web 服务卡**/规则（书源管理、替换净化、TXT 目录规则、字典规则）；下滑后：定时任务/MCP 服务/其他（AI 聊天、设置、书签、阅读记录、缓存管理、文件管理、关于、退出） | Web 服务卡首屏直接可达；设置需下滑 1 次 |
| 外观页初始状态 | 主题模式「跟随系统」、配色风格「关闭（内置色板）」、纯黑深色模式关、配色预设「自定义」（def） | 系统 night=yes 时跟随系统即自然深色；C 组需先切配色风格才能让 AMOLED 生效（见 §4） |

### 1.2 显示映射（多逻辑显示陷阱——本轮逐次重探）

- 每次 `am force-stop` 后 logical display id 都变（本轮首帧 13 → 末帧 41；中间 34–38 为 C 组），physical uniqueId 也同步变化。
- 本轮所有帧均按 **`dumpsys display` 的 `displayId → uniqueId('local:XXX')` 映射**取 `screencap -p -d <physId>`；`input -d <logical>`、`uiautomator dump --display <logical>`。
- 全部 20 份 XML 根节点 `package` 均为 **`io.legado.flutter_legado`**（唯一可靠归属反证，逐份程序断言通过）；
  全部 20 张 PNG 均 `IHDR=1080x1920`、`min≠max`；浅色 10 帧 lum 230.2–242.6（>200），深色 5 帧 lum 19.7–62.6（<90），AMOLED 5 帧 lum 5.6–29.7。
- 截图前均经 `probe_display`：应用窗口 `mDisplayId` → `dumpsys display` 映射；未使用 SurfaceFlinger 顺序猜 id。

---

## 2. 逐帧校验表

> 校验口径：PNG 尺寸取 IHDR；lum = PIL `Image.convert("L")` 全图灰度均值（0–255），min/max 为灰度极值；根包 = 同名 `.xml` 首个 `<node package="...">`；全部文件字节数 = 磁盘实际大小。所有帧 `min≠max`。
> 说明：`logical` 与 `physId` 均为**截图当时**实测值（每帧 cold_start 后重探，互不相同）。

### A 组：我方浅色新基线（9 屏 / 10 帧）

| 屏 | 文件 | logical | physId | 根包 | 字节 | IHDR | lum (min/max) | 判定 |
|---|---|---:|---|---|---:|---|---|---|---|
| 1-10 阅读器正文 | `10_reader.png` | 13 | 4619827106603731468 | io.legado.flutter_legado | 369815 | 1080x1920 | 235.3 (51/255) | ✅ |
| 1-11 阅读器菜单 | `11_reader_menu.png` | 14 | 4619827293253378061 | io.legado.flutter_legado | 387617 | 1080x1920 | 230.2 (27/255) | ✅ |
| 3-4 外观（首屏） | `04_appearance.png` | 15 | 4619827581455741454 | io.legado.flutter_legado | 103713 | 1080x1920 | 234.1 (29/255) | ✅ |
| 3-4 外观（下滑帧） | `04b_appearance_scrolled.png` | 15 | 4619827581455741454 | io.legado.flutter_legado | 165916 | 1080x1920 | 233.1 (29/255) | ✅ |
| 1-9 目录 | `09_toc.png` | 16 | 4619826851682279951 | io.legado.flutter_legado | 147791 | 1080x1920 | 238.7 (20/245) | ✅ |
| 1-8 书籍详情 | `08_book_info.png` | 17 | 4619827210700952848 | io.legado.flutter_legado | 362766 | 1080x1920 | 236.7 (29/255) | ✅ |
| 1-2 首页 | `01_home_page.png` | 18 | 4619826980576867857 | io.legado.flutter_legado | 169605 | 1080x1920 | 237.0 (20/255) | ✅ |
| 1-6 搜索 | `06_search.png` | 19 | 4619827204495097106 | io.legado.flutter_legado | 93677 | 1080x1920 | 234.5 (29/245) | ✅ |
| 1-13 全文搜索 | `13_search_content.png` | 20 | 4619827166650602771 | io.legado.flutter_legado | 84448 | 1080x1920 | 240.7 (29/245) | ✅ |
| 4-1 TXT 目录规则 | `01_txt_toc_rule.png` | 21 | 4619827064234534164 | io.legado.flutter_legado | 58840 | 1080x1920 | 242.6 (29/245) | ✅ |

- 04b 为 04 截图后在同一会话内一次上滑（`540,1500 → 540,500, 350ms`）再采，故与 04 共用 logical=15 / physId。
- `08_book_info` 根包/内容节点：`big_gbk_cn`、`未知作者`、`来源：big_gbk_cn.txt`、`换源`、`96.8 KB`、卡片 `已在书架/查看目录/书源/阅读记录`、`在读 · 第25章 风起长安`、`最新 · 第40章 风起长安`、`共 40 章 | 已读 25 章`、右下绿色 `阅读` FAB。

### B 组：自然深色（5 屏）

| 屏 | 文件 | logical | physId | 根包 | 字节 | IHDR | lum (min/max) | 判定 |
|---|---|---:|---|---|---:|---|---|---|---|
| 1-6 搜索 深色 | `06_search_dark.png` | 22 | 4619827567115228949 | io.legado.flutter_legado | 97276 | 1080x1920 | 62.6 (19/232) | ✅ |
| 2-10 Web 服务 深色 | `12_web_service_dark.png` | 23 | 4619826883185188630 | io.legado.flutter_legado | 137342 | 1080x1920 | 37.7 (19/232) | ✅ |
| 3-4 外观 深色（复验） | `04_appearance_dark.png` | 24 | 4619827609491768599 | io.legado.flutter_legado | 107162 | 1080x1920 | 37.9 (0/232) | ✅ |
| 1-10 阅读器 深色 | `10_reader_dark.png` | 25 | 4619827888530559000 | io.legado.flutter_legado | 369988 | 1080x1920 | 19.7 (0/204) | ✅ |
| 1-11 菜单 深色 | `11_reader_menu_dark.png` | 26 | 4619827194711165721 | io.legado.flutter_legado | 390895 | 1080x1920 | 29.7 (0/228) | ✅ |

### C 组（可选）：第二套深色 —— A屏黑 / AMOLED（5 屏）

> 采集前提：临时设「配色风格 = Tonal Spot（默认）」+「纯黑深色模式 = 开」（原因见 §4.1）；名称前缀 `C_` 区分，不代表默认内置色板基线。
> 采完已复原：纯黑深色模式 → 关（Switch `checked=false` 复核）、配色风格 → 关闭（内置色板）（dump 复核），复原截图 `c2_restore_appearance.png`（`.tmp/`，背景回到 rgb(16,20,24)）。

| 屏 | 文件 | logical | physId | 根包 | 字节 | IHDR | lum (min/max) | 判定 |
|---|---|---:|---|---|---:|---|---|---|---|
| 3-4 外观 AMOLED | `C_04_appearance_amoled.png` | 34 | 4619827527759502369 | io.legado.flutter_legado | 175261 | 1080x1920 | 22.6 (0/228) | ✅ |
| 1-10 阅读器 AMOLED | `C_10_reader_amoled.png` | 35 | 4619826836014301986 | io.legado.flutter_legado | 369988 | 1080x1920 | 19.7 (0/204) | ✅ |
| 1-11 菜单 AMOLED | `C_11_reader_menu_amoled.png` | 36 | 4619827044810107171 | io.legado.flutter_legado | 390939 | 1080x1920 | 29.7 (0/228) | ✅ |
| 1-13 全文搜索 AMOLED | `C_13_search_content_amoled.png` | 37 | 4619827582430416164 | io.legado.flutter_legado | 86197 | 1080x1920 | 5.6 (0/228) | ✅ |
| 1-8 详情 AMOLED | `C_08_book_info_amoled.png` | 38 | 4619827676068747301 | io.legado.flutter_legado | 304271 | 1080x1920 | 19.2 (0/255) | ✅ |

- 背景实测：`C_04_appearance_amoled` 背景 rgb(0,0,0)、卡片 rgb(10,10,10)；`C_13_search_content_amoled` 背景 rgb(0,0,0)、卡片 rgb(10,10,10)；`C_08_book_info_amoled` 底 rgb(0,0,0)；`C_04` 截图为滚到「主题模式」起始的视口（为露出 `配色风格` 行），不含顶部手机预览。
- `C_10_reader_amoled.png` 与 `10_reader_dark.png` 同字节（369,988 B）——阅读器正文在普通深色下底色已是 (0,0,0)，AMOLED 无额外像素差。

---

## 3. 与旧基线的可见变化

### 3.1 3-4 外观（对照 `ours_2.0.514/04_appearance.png` + 参考 `ref_2.0.514_round2_20261128/ref_3.26.19_appearance_top|mid|bottom.png`）

旧 2.0.514 基线：顶部**无手机预览**；「主题模式」三段**无图标**；预设行为**分体圆角矩形+圆点**（首屏 草野/柠檬/黑白/电子书，**无动态取色**）；「主题引擎」分区头下有 配色风格 / 纯黑深色模式 / 切换图标 / 字体大小。  
新 2.0.519（`04_appearance.png` / `04b_appearance_scrolled.png`）5 项核对：

| R55 五项 | 新版实测 | 结论 |
|---|---|---|
| ① 主题模式三段带图标 | 三段胶囊：`跟随系统`=对比度圆、`浅色`=太阳、`深色`=月亮；选中段 `跟随系统` 底色 rgb(121,85,72)（def primary），未选段浅灰 | **已体现**；三段带图标与 ref 一致（ref 选中色为蓝，属当前调色板差异） |
| ② 主题预设双色圆形色板 | 首屏 4 张卡均为**双色圆(48dp=144px 直径)+24dp 圆心**。像素实测（整卡区域）：动态取色 左(241,219,255) 5954px / 右(214,228,247) 5954px / 心(51,97,141) 3916px；草野 左(188,236,231)/右(220,231,200)/心(76,102,43)，各 5954/5954/3916px；柠檬 左(197,236,206)/右(238,226,188)/心(109,94,15)；黑白 左(119,115,117)/右(226,223,222)/心(92,92,92)。左右半 bbox 宽各 72px、高 144px，圆心 72×72 | **已体现**（与 2.0.519 验收的 B2 像素值一致） |
| ③ 命名（预设「自定义」） | 预设行横滑 1 次后 dump：`千禧年 / 隐海修会 / 乐队 / 透明 / 自定义`（`自定义` 位于行尾 [840,1368]-[1032,1644]）；旧 2.0.514 标签集合无「自定义」 | **已体现**（行尾实机 dump 确认，未点击） |
| ④ 动态取色卡 | 预设行**首位**出现 `动态取色` 卡（[48,1368]-[240,1644]，双色圆+圆心，见上表像素），旧 2.0.514 首屏从 `草野` 起无此卡；设备当前选中为 `自定义`(def)，故该卡未显示选中描边/对勾（ref 图中选中的是动态取色） | **已体现**（存在 + 可切换入口；当前未选中） |
| ⑤ 分区结构/页尾恢复默认 | 首屏：手机预览（R50 恢复）→ 主题模式 → 预设行 → 纯黑深色模式 → 字体设置；下滑：配色风格/对比度 → 切换图标 → 字体大小 → 主题管理 → 背景图片 → 导出主题 → 导入主题 → 启动界面样式 → 沉浸式状态栏/导航栏；页尾（滚到底）：容器不透明度 → 背景图虚化 → 关闭设置分组圆角 → 覆盖卡片圆角 → 覆盖卡片边框 → 显示分隔线 → **恢复默认主题配置**（副标题「恢复外观页设置，不影响已保存主题和封面」）。旧「主题引擎」分区头已移除 | **已体现（有保留差异）**；对照 ref：ref 独有「预见性返回手势 / 阅读界面共享元素动画 / 容器背景不透明度 / 关闭设置分组圆角」等部分项与排布不同（R55 台账已登记「参考独有项本轮不新增 / 顺序略有差异」）；我方保留导出/导入主题、启动界面样式、沉浸式栏等独有能力 |

其他：参考/我方**预览手机示意**均存在于页顶（R50 恢复后与 ref 对齐）；预览颜色随当前配色变化。深色态 `04_appearance_dark.png` 同构（手机预览变暗、双色圆与三段图标相同、背景 rgb(16,20,24)），旧 2.0.514 深色基线同样为旧布局。

### 3.2 1-10 阅读器正文 / 1-11 阅读器菜单（R49 后）

**1-10 阅读器正文**（`10_reader.png` vs `ours_2.0.514/05_reader.png` vs `ours_2.0.262/10_reader.png`）

| 指标 | 2.0.262 旧基线 | 2.0.514 基线 | **2.0.519 本轮** |
|---|---|---|---|
| 正文字符行数 | 13 | 16 | **16** |
| 行距（像素） | 102.0 | 102.0 | **102.0** |
| 字形高度（像素） | 56 | 56 | **56** |
| 顶部状态条 | 有（`20:41 第三章… 19.6%`） | 无 | **无** |
| 底部左/右 | `第三章 双生武魂(一)` / `4/10 19.6%` | `big_gbk_cn` / `5/6 72.5%` | **`big_gbk_cn` / `3/6 62.5%`** |

- 与 2.0.514 相比：**排版指标完全一致**（16 行 / 102px / 56px），差异仅为阅读进度（5/6 72.5% → 3/6 62.5%）与数据（旧图同为 big_gbk_cn）。
- 与 2.0.262 相比：去掉了顶部状态行（腾出 3 行正文）、底栏左从章节名改书名——即 R4/R5 已生效后的形态。
- R49 的字符级选区（灰选区块 + 两只圆点手柄 + 浮条）属于**长按交互态**，不是菜单收起静帧的可见元素；本批 1-10 为普通正文基线，不含选区态（选区态归 1-12，不在本轮采集）。

**1-11 阅读器菜单**（`11_reader_menu.png`）

- `ours_2.0.514/` 内**没有** `11_reader_menu.png`（该目录仅 01_shelf/02_shelf_overflow/03_shelf_select_mode/04_appearance/05_reader 及对应 _dark），因此**无 2.0.514 同屏直接对照**。
- 对照 2.0.262 旧基线（`ours_2.0.262/11_reader_menu.png`）：旧版是整页式面板（顶栏 斗罗大陆 + 换源/刷新/下载/更多；快捷图标行 搜索/目录/朗读/设置/换源；亮度条 + 进度条 `4/10 20%`；底部 章节梗概 / AI 改写 / 全文搜索 / 自动翻页 / 目录）。  
  2.0.519 为**紧凑浮层版**：顶行 `退出阅读` / `TXT 目录规则` / `设置编码` / 书名 `big_gbk_cn` / `更多`；章节行 `第25章 风起长安` + 来源徽标 `big_gbk_cn.txt`；进度 `40%, 3/6`；底行五键 `全文搜索 / 自动翻页 / 目录 / 朗读 / 设置`（无亮度条，M5 默认关闭）。整体是 M1–M5 收敛后的形态。
- **R49 与 1-11 的关系（实测/代码核对）**：`reader_menu_panel.dart` 自 2026-11-28 起 **0 次提交**；R49 提交只改 `reader_text_content.dart` / `reader_page_view.dart` / `reader_screen.dart`（选区模型、手柄、翻页门控）。菜单展开态**未见**新增选区/复制/标注入口；R49 新能力在长按选区态（对应 1-12）。**任务原假设「1-11 菜单 R49 后应含新选区能力」与实测不符，如实登记。**

### 3.3 深色 1-6 搜索 / 2-10 Web 服务（自然整屏）

- **1-6 搜索 深色** `06_search_dark.png`：**自然深色整屏**（不是透明主题诊断帧）。页面背景 rgb(16,20,24)=#101418（def 深色 surface），历史卡 rgb(89,89,89)，文字浅色；lum 62.6，min/max 19/232；布局与浅色 `06_search.png` 完全同构（顶栏 3 圆钮 / 大标题「搜索」/ 胶囊输入条 / 搜索历史+清空 / 6 条历史行）。对比旧 2.0.514 深色目录无此屏；此前 B-1 行「1-6 仅透明主题诊断帧」已可用本帧取代。
- **2-10 Web 服务 深色** `12_web_service_dark.png`：**我的页**自然深色整屏（顶部 Web 服务卡、规则组四行、底部五页签），背景 #101418、Web 服务卡 rgb(29,32,36)=#1D2024、底栏 rgb(78,78,78)；lum 37.7。注意：该帧是 Web 服务卡**开关关闭**的自然页（非「开启展开 URL」单态，也不是 RSS 源二级页）；如台账需要 RSS 源二级页或开启态，另行补采。

### 3.4 其余浅色屏 vs 各自旧基线（简述）

| 屏 | 旧基线 | 本轮实测变化 |
|---|---|---|
| 1-9 目录 `09_toc.png` | `ours_2.0.262/09_toc.png` | 结构不变：顶行 `第25章 风起长安 25 / 40` + 搜索 + ⋮；三页签 目录/书签/标注（标注仍为第 3 页签，属台账保留项）；当前章整行淡色高亮；右下 FAB（☰<）。差异=主题色（新 def 粉棕系 vs 旧灰）与数据（40 章/51 章） |
| 1-8 详情 `08_book_info.png` | `ours_2.0.261/08_book_info.png` | **布局显著变化**：封面由约半屏大图缩至约 1/3 屏、与书名并排；移除 连载/玄幻/字数 标签行；新增 `96.8 KB` 胶囊；四图标卡 `已在书架/查看目录/书源/阅读记录` 保留；新增 `在读·第25章 风起长安`、`最新·第40章 风起长安` 两行；章节信息 `共 40 章 | 已读 25 章`；右下绿色 `阅读` FAB。旧基线已失效 |
| 1-2 首页 `01_home_page.png` | `ours_2.0.259/01_home_page.png` | 布局不变；底栏第 4 页签图标由「报纸/列表」变为 **RSS 波纹**（2.0.263 C3 对齐）；选中页签胶囊改为当前主题粉底；数据：最近阅读 big_gbk_cn 63%、累计 3 本、1.0 小时、目标 – / 30 |
| 1-6 搜索 `06_search.png` | `ours_2.0.259/06_search.png` | 结构与 2.0.259 一致（3 圆钮/大标题/胶囊输入条/搜索历史/清空/整行历史）；仅历史数据不同（测试、singleonly、qatest… vs 玄幻/斗罗大陆） |
| 1-13 全文搜索 `13_search_content.png` | `ours_2.0.261/13_search_content.png` | 结构不变：标题「搜索内容」、输入条 hint「搜索...」、搜索历史/清空/仅本书胶囊；历史 chips 换为当前 6 条（可换行）。无新增/移除控件 |
| 4-1 TXT 目录规则 `01_txt_toc_rule.png` | `ours_2.0.274/01_txt_toc_rule.png` | 页面骨架一致（左上圆形返回、右上 ⋮、左对齐标题「TXT 目录规则」、右下 + FAB）；**数据状态不同**：旧图 4 条规则；本轮设备 0 条 → 空态「暂无目录规则 / 点击右下角 + 添加识别章节标题的正则规则」 |

> 深色 B 组其余屏（3-4/1-10/1-11）与 `ours_2.0.514` 的深色基线对照：旧 2.0.514 仅有 `04_appearance_dark.png`（旧外观布局），无 1-10/1-11 深色图；本轮 3 帧为 2.0.519 当前深色基线。

---

## 4. 未完成 / 存疑项（如实）

### 4.1 C 组「黑白 #303030」套未采；「A屏黑」套有重要前置发现

1. **「黑白」套跳过**：参考版 kazusa 的「黑白」是内置 4 主题之一（primary #303030 / bg #424242）。我方 2.0.519 没有同名同值一一对应：我方 `黑白` 是 MD3 wh 预设（深色 bg #141313、primary #C7C6C6），而参考 #303030/#424242 语义在我方由 `自定义`(def) 调色板承担（`md3_colors.dart` 注释：暗色锚点源自 kazusa 黑白，D9 后 surface 改为 #101418）。B 组已采的即 def 默认深色。切换预设会持久化且映射歧义，按任务「不要强求」跳过；如需「第二套=我方 wh 预设」可另行专项采。
2. **A屏黑（纯黑深色模式 / AMOLED）默认配色风格下不生效（实测缺陷线索）**：
   - 第一步尝试（默认「配色风格 = 关闭（内置色板）」）：在 `04_appearance` 点 `纯黑深色模式` Switch，a11y `checked` 变 `true`，但 5 帧像素与 B 组深色基线**零变化**（`04_appearance` 背景仍 rgb(16,20,24)、lum 38.2；`13_search_content` 背景仍 (16,20,24)；`10/11` 同字节），日志见 `.tmp/recapture_519_c.log`。  
   - 代码定位：`lib/app.dart:517-530` 仅当 `uiTheme.themeStyle != 'none'` 才走 `buildParameterizedRoles(..., amoledDark: uiTheme.themeAmoled)`；`themeStyle == 'none'`（默认内置色板）分支完全忽略 `themeAmoled`。
   - 第二步（`C_*` 5 帧有效）：临时把 `配色风格` 设为 `Tonal Spot（默认）` 再开 AMOLED，背景变 rgb(0,0,0)、卡片 rgb(10,10,10)（见 §2 C 表），随后已复原为 `关闭（内置色板）` + AMOLED 关。  
   - 因此 C 组 5 帧是「**参数化 Tonal Spot 配色 + AMOLED**」的第二套深色，不是默认内置色板形态；且 `10_reader` 在两种深色下均已是纯黑（同字节），reader 页面不能体现该开关差异。此「默认关闭配色风格时 AMOLED 开关无效果」是否属预期，请主代理裁决/登记。
3. C 组只覆盖 P1 的 3-4 / 1-10 / 1-11 / 1-13 / 1-8 五屏（可复用同一数据路径）；未覆盖 2-8 书源编辑器 / 3-5 主题设置色卡网格 / 2-10。

### 4.2 其他未证明/边界

- **1-11 无 2.0.514 基线**：`ours_2.0.514/` 不存在 11_reader_menu；本报告 1-11 的旧对照取自 `ours_2.0.262/`，差异更大（跨多版本重构），不能作为「514→519 微小差异」引用。
- **R49 选区能力未在本批静帧出现**：1-10 为菜单收起正文、1-11 为菜单展开；长按选区（灰块/两圆点手柄/浮条/拖拽）属 1-12，需另采（`r43_b_class_20261124/` 与 `docs/evidence/batch49_r49_acceptance*/` 有历史证据）。
- **搜索链路不可用**：设备书源无 `searchUrl`，1-8/1-9 改由书架长按书卡直达详情；因此本轮 1-8 为本地 TXT 书的详情（`未知作者`、`来源 big_gbk_cn.txt`、无分类/字数标签），与旧基线（网络书 斗罗大陆）除布局外还有数据维度差异；不可把数据差异误判为 UI 差异。
- **4-1 仅空态**：设备 TXT 目录规则 0 条，未创建规则（避免改动用户数据）；有规则态未采。
- **2-10 深色**：采的是我的页（Web 服务卡关闭）整屏，不是 Web 服务开启展开态、也不是 RSS 源二级页。
- 未运行 Dart/Flutter 单测或 analyze：本轮无代码改动（仅文档与截图），不属于验证范围。

---

## 5. 复现要点

1. **adb 与环境**
   ```bash
   ADB="/d/Program Files/MuMuPlayer/nx_main/adb.exe"
   "$ADB" devices                                  # 192.168.100.63:5555 device
   "$ADB" -s 192.168.100.63:5555 shell "dumpsys package io.legado.flutter_legado | grep versionName"
   ```
   - `adb` 不在 PATH；`scripts/parity_capture_ours.py` 默认 `DEFAULT_DEVICE=192.168.1.19:5555`，需 `--device` 或像本轮驱动那样覆盖 `DEV/ADB/OUT_DIR`。
2. **多逻辑显示（必须逐次重探）**
   - 每屏 `am force-stop` + `am start -n io.legado.flutter_legado/io.legado.flutter.MainActivity` + 等待 8s；
   - `dumpsys window` / `dumpsys window windows` 取 `mDisplayId=<logical>`；
   - `dumpsys display` 的 `DisplayInfo{displayId N ... uniqueId "local:XXX"}`（或 mViewports）取 **physId**；
   - `input -d <logical> tap/swipe/keyevent`；`uiautomator dump --display <logical> /sdcard/ui.xml`；`exec-out screencap -p -d <physId>`；
   - 根节点 `package` 必须 `io.legado.flutter_legado`；PNG <1KB / 非 1080×1920 拒绝落盘。
3. **夜间模式**
   ```bash
   "$ADB" -s 192.168.100.63:5555 shell "cmd uimode night no"   # A 组
   "$ADB" -s 192.168.100.63:5555 shell "cmd uimode night yes"  # B/C 组
   "$ADB" -s 192.168.100.63:5555 shell "cmd uimode night auto" # 收尾（复核 Night mode: auto）
   ```
   应用主题模式=跟随系统，故系统 night 直接驱动浅/深。
4. **导航路径（2.0.519 实机）**
   - 首页：冷启 → 底栏 tab 文本含 `首页\nTab 1 of 5`，回退坐标 (108,1800)。
   - 搜索 / 目录等：书架 tab (324,1800) → 顶栏 `搜索` content-desc center 实测 (900,96)（旧坐标 (882,168) 已错位，落空）。
   - 1-10：书架 → 点书卡 `big_gbk_cn`（desc，中心 (188,1035)）→ 等 6s（阅读器正文，无顶部状态条，底栏 `big_gbk_cn 3/6 62.5%`）。
   - 1-11：1-10 之后 tap 正文中心 (540,960) → 菜单浮层（断言 `全文搜索/自动翻页/退出阅读`）。
   - 1-13：1-11 菜单 → 点 `全文搜索`（[96,1704]-[216,1824]）。
   - 1-8：书架**长按**书卡（同点 swipe 950ms）→ 直接进入书籍详情。
   - 1-9：详情页点 `查看目录`（[297,996]-[525,1203]）。
   - 3-4：我的 tab (972,1800) → 下滑一次 (540,1500→540,500) → 点首行 `设置` → 设置主页点首行 `外观`；04 采完再上滑一次得 04b；预设行横滑 (950,1464→180,1464, 250ms) 可看到行尾 `自定义`。
   - 4-1：我的 tab（顶态无需滚动）→ 点首行 `TXT 目录规则`。
   - 2-10：我的 tab 顶态即可见 `Web 服务` 卡。
5. **校验脚本**
   ```bash
   PYTHONIOENCODING=utf-8 python .tmp/recapture_519.py --stage light   # A 组
   PYTHONIOENCODING=utf-8 python .tmp/recapture_519.py --stage dark    # B 组
   PYTHONIOENCODING=utf-8 python .tmp/recapture_519_c2.py              # C 组（Tonal Spot + AMOLED，含复原）
   ```
   每帧落盘同名 `.xml` 并记录 bytes/IHDR/lum/min-max/rootpkg/logical/physId 到 `.tmp/recapture_519_results.json`。
   （C 组第一次尝试的 `.tmp/recapture_519_c.py` 仅用于确认默认配色风格下 AMOLED 无效，已由 c2 取代。）
6. **收尾复原（已执行并复核）**
   - `cmd uimode night auto` → `Night mode: auto`
   - `am force-stop io.legado.flutter_legado` → `ps -A | grep -c flutter_legado` = 0
   - `rm -f /sdcard/*.xml /sdcard/.parity_ui.xml /sdcard/.parity_shot.png` → `ls /sdcard/*.xml` No such file or directory
   - 主题状态复原：配色风格=关闭（内置色板）、纯黑深色模式=关（Switch checked=false）、预设保持「自定义」、主题模式=跟随系统（`.tmp/c2_restore_appearance.png` 与 dump 复核）
   - 未创建 TXT 目录规则、未修改书籍/书源/搜索历史等业务数据（仅 UI 操作与主题开关的开关复原）。

---

## 6. 结论

- A 组 9 屏 + 04b 全部合格（浅色 lum 230–243、1080×1920、根包正确）。
- B 组 5 屏全部合格（深色 lum 19.7–62.6 <90）；`06_search_dark` 与 `12_web_service_dark` 为自然深色整屏，可用于回销 B-1 行 ①②③。
- C 组采到 5 屏 A屏黑（AMOLED + Tonal Spot），但发现**默认配色风格=关闭时纯黑深色模式不生效**（代码路径 `app.dart:517-530`），「黑白」套按可选条款跳过；详见 §4.1。
- 台账回写建议：用 `ours_2.0.519/` 替换 1-10、1-11、3-4、1-9、1-8、1-2、1-6、1-13、4-1 的我方基线；深色 1-6 / 2-10 / 3-4 / 1-10 / 1-11 用 B 组；`ours_2.0.514/` 的 04 外观基线作废（见 §3.1 差异）。
