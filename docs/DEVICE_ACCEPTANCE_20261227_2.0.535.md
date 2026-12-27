# 2.0.535 设备验证报告 —— 阅读主题日间/夜间背景颜色、状态栏图标深浅、预加载批量获取正文、换源目录脚本 book 变量

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.535**（versionCode **536**），**debug 变体**
- 被测提交：仓库最新 `456590fd82`（版本递增提交；代码改动在 `a2d7acb00d`「feat: 阅读主题日夜双色背景与状态栏图标深浅；预加载批量获取正文；换源目录脚本 book 变量」）
- 改动依据（CHANGELOG [2.0.535] 实读）：
  - Added [UI] 阅读主题支持日间和夜间两种背景颜色：每个主题可分别设置日间/夜间背景色与文字色；内置主题夜间颜色照参考版；已有主题夜间沿用原色；长按主题在面板中切换日/夜分别设置。
  - Added [UI] 阅读主题可设置状态栏图标深浅：日间默认深色图标、夜间默认浅色图标，长按面板可改。
  - Added [Rust] 阅读时预加载支持批量获取正文：支持批量的源一次取回多章；不支持时行为不变；切换书籍/退出阅读器取消未完成任务；新增接口 preDownloadContentBatch、cancelPreDownloadContentBatch（方法总数 365→367）。
  - Changed [Rust] 换源流程通过已知目录页获取目录时网页脚本可用 book 变量。
- Rust .so 处置：按任务书**不重新编译 Rust**（构建日志 grep `cargo|rustc` 命中 0 次交叉印证）。三 ABI `liblegado_ffi.so.meta` 的 `rustFingerprint` 三架构一致 **`b7562c049f84e0a4bf25d1ea96b015daad01267fa47ef704b50424c345d3ed4e`**，与任务书声明（b7562c04…）一致，校验通过。
- 设备：SM-G9900（1080x1920，density 480），adb over TCP `192.168.100.62:5555`。
- 证据目录：`docs/evidence/batch_2.0.535_acceptance/`
- 状态：**完成**

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust .so 不重编、指纹校验通过），确认设备版本 2.0.535/536 |
| A | A1 预设1 日间/夜间背景文字色随深浅模式切换；A2 切换前后阅读位置保持；A3 自定义主题夜间沿用原背景色；A4 手动背景色优先于主题夜间色；A5 纯黑模式开关；A6 长按主题面板日/夜背景设置；A7 共用布局开关下文字色按模式生效 |
| B | B1 阅读页状态栏图标深浅随模式；B2 退出阅读页恢复；B3 面板「深色状态栏图标」开关生效 |
| C | C1 批量书源预加载后缓存正文带批量标记；C2 预加载中退出重开正常；C3 不支持批量的源行为不变、内容无标记 |
| D | D1 网络书换源后目录/正文正常 |
| E | 基本书源搜索/详情/正文、目录页回归；全程结束强停再开无「上次运行发生崩溃」提示 |
| 清理 | 删除导入书源/书籍/缓存/主题/规则，恢复改动过的设置（深色模式、纯黑、共用布局等），移除端口转发与临时文件，停止测试站；**不清除应用数据、不卸载应用**；本批**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

## 一、构建与安装 —— **PASS**

- .so 指纹校验：三 ABI .meta `rustFingerprint` 一致 `b7562c04…`（与任务书一致），未重编 Rust。
- 构建：`flutter build apk --debug` EXIT=0（Gradle assembleDebug 26.8s，APK 335,833,788 字节）。构建日志 `00_build_log.txt`。
- 安装：`adb install -r` Success；`dumpsys package` → **versionCode=536 / versionName=2.0.535**。
- 首开冒烟：launcher activity 为 `io.legado.flutter.MainActivity`，前台可见；crash buffer 无被测应用崩溃记录。证据 `01_install_and_smoke.txt`。
- 基线快照 `02_baseline_prefs.txt`：系统 Night mode no；flutter.app_theme_mode=dark；reader_theme_current_id=builtin-preset-1；themeAmoled 缺省（关）；preDownloadNum 缺省（默认10）；shareLayout=false；reader_bg_color_index=0；reader_bg_use_custom=false；reader_theme_list=[]；DB books=0、book_sources=0、cached_chapters=0、caches=3。

## 二、A 组 · 阅读主题的日间和夜间背景颜色 —— **PASS**（A1-A7 全过；A7 操作中发现附带布局缺陷 DEF-535-02）

- **A1 预设1 日/夜背景文字色随模式切换 —— PASS**
  - 浅色模式：阅读页背景 #FFFFFF、文字 #000000（`03_A1_reader_light.png` 像素采样主色 (255,255,255)/(0,0,0)）。
  - 切深色（设置→外观→深色）：背景纯黑 #000000、文字白 #FFFFFF（`04_A1_reader_dark.png`）。
  - 切回浅色：恢复日色（`05_A1_reader_light_restored.png`）。
- **A2 切换前后阅读位置保持 —— PASS**
  - 深色切换前后均停留在第2章，正文段落1-2 的语义节点坐标逐一致（dump 对比），进度 100.0% 不变。
- **A3 自定义主题夜间沿用原背景色 —— PASS**
  - 自建「QA主题535」：日背景 #B3E5FC、未设夜背景（nightBackgroundColor=null → 继承日色）。深色模式下阅读页夜间背景仍为 #B3E5FC（`08_A3_custom_theme_light.png` / `09_A3_custom_theme_dark.png` 两态背景像素一致）。
- **A4 手动背景色优先于主题夜间色 —— PASS**
  - 应用预设1后手动选背景色棕色 #D4A574（`reader_bg_color_index=2`）：深色模式背景仍为棕色而非纯黑（`11_A4_manual_bg_dark.png`），浅色模式仍为棕色（`12_A4_manual_bg_light.png`）——手动色在两态均优先。
- **A5 纯黑/AMOLED 开关 —— PASS**
  - 基准：预设3 夜间背景 #3C3F43（`13_A5_preset3_night_base.png`）。
  - 开「纯黑深色模式」：app UI 表面变纯黑——书架背景 (0,0,0)（`14_A5_trueblack_on.png`、`15_A5_trueblack_bookshelf_on.png`）；阅读页背景仍 #3C3F43（themeAmoled 走 app 主题引擎 amoledDark，只影响 app UI 表面；阅读页背景走主题通道，语义正确，非缺陷）。
  - 关纯黑：书架恢复 (16,20,24)；开关恢复原状（themeAmoled 语义 false，基线为缺省，清理阶段备注）。
- **A6 长按自建主题面板 —— PASS**
  - 长按「QA主题535」卡片：弹出面板含「深色状态栏图标」开关行、日/夜背景颜色切换胶囊、圆形旋钮（`10_A6_night_color_dark.png`）。
  - 点胶囊非旋钮区域：日↔夜切换，旋钮位置左右联动（AnimatedAlign）。
  - 点旋钮弹色板选夜间背景 #37474F：落盘 nightBg；深色模式阅读页背景像素 (55,71,79)=#37474F ✓。
- **A7 「日间和夜间共用布局」开关 —— PASS**
  - 开关位置：阅读设置→「更多」全高弹层最底部（见 DEF-535-02 可达性问题）。
  - 打开开关（prefs `shareLayout=true` 落盘验证）→ 应用预设1：日文字色写共用桶 `reader_layout_share_custom_text_color=0xFF000000`、夜文字色写夜槽键 `reader_adv_custom_text_color_night=0xFFFFFFFF`（prefs 实读）。
  - 深色模式：阅读页黑底 (0,0,0) 白字 (255,255,255)，正文清晰可读（`16_A7_share_dark.png`）。
  - 切浅色模式：白底 (255,255,255) 黑字 (0,0,0)（`17_A7_share_light.png`）。
  - 开关恢复原状：`shareLayout=false`（prefs 实读验证）。
  - 代码语义交叉印证：`reader_shared_layout_text_color_test.dart` 断言同行为（日值→共用桶、夜值→夜槽键、按模式取用）。

## 三、B 组 · 状态栏图标深浅 —— **B1/B2 PASS，B3 FAIL（缺陷 DEF-535-01）**

- **B1 阅读页状态栏图标随模式深浅 —— PASS**
  - 浅色阅读页：状态栏图标深灰 (102,102,102)；深色阅读页：图标白 (255,255,255)。两态图标形状像素数一致（1895），仅颜色随模式变化（预设1：日图标深/夜图标浅，符合内置定义）。
- **B2 退出阅读页恢复其他页面样式 —— PASS**
  - 退出阅读回书架：浅色下状态栏图标 (98,98,98)（`06_B2_bookshelf_light_statusbar.png`）、深色下 (255,255,255)（`07_B2_bookshelf_dark_statusbar.png`）——阅读页的图标覆盖被正确清除，恢复 app 常规样式。
- **B3 长按面板「深色状态栏图标」开关生效 —— FAIL（DEF-535-01）**
  - 开关持久化两向均正确：面板切「深色状态栏图标」→ `darkStatusIconNight=true` 落盘；日间侧 → `darkStatusIcon=false` 落盘（prefs 实读）。
  - 但设备状态栏图标两向均不变：深色模式+night=true → 图标仍白（预期变深）；浅色模式+day=false → 图标仍深（预期变浅）。已排除面板开着/关面板/重进阅读器三种时机，均无效。
  - 根因假设（证据链）：`system_bar_service.dart:87-95` 向原生通道传**推算值** `lightStatusBarIcons` 而非含用户 override 的 `iconDark`；`MainActivity.kt:676-699` 用该推算值设 `WindowInsetsController` appearance，**覆盖** Flutter 侧 overlay style。Dart 层链路正确（`reader_status_bar_icon_test.dart` 只断言 ValueNotifier 值，故单测不拦截此缺陷）；B1 默认行为正常仅因默认值与推算一致。

## 四、C 组 · 阅读时的预加载使用批量获取正文 —— **PASS**（C1-C3 全过）

- **C1 批量书源预加载后缓存带批量标记 —— PASS**
  - 临时批量书源「QA批量-预加载535」（仓库外脚本，contentBatch 逐章 `java.cacheContent` 写标记串，maxBatchSize=3，6 章书「QA预加载书一」，经 `adb reverse tcp:18933` 接入）。
  - 打开第1章停住不翻页等 15 秒：`cached_chapters` 实查——第1章（index 0）为实际页面正文 344B；index 1-5（第2-6章）全部为批量标记串「预加载批量标记-章{index+1}-idx{index}」各 31B，与批量脚本拼接规则一致。证据 `19_C1_batch_cache_db.txt`。
- **C2 预加载中退出阅读器重开同一本书正常 —— PASS**
  - 为制造真实「预加载中」窗口，给批量站章节页注入 1.5s/章延迟（临时脚本，仓库外）。
  - 周期1：开书→抓取活跃期（约3秒，服务器日志在案）→菜单退出→重开：第1章正常渲染、翻页到第2章正常、无崩溃。
  - 周期2（严格）：清空该书缓存行→开书→2.5 秒抓取活跃中立即退出→退出后 DB 四行全为完整 344B 正文（无半行/损坏）→重开：从第2章恢复（位置保持）、翻页到第3章正常。证据 `20_C2_C3_evidence.txt`。
  - 补充观察：从第3章重开时，批量预加载只为**未缓存**的后续章（idx4、idx5）写标记，已缓存的 idx3 不被覆盖——批量路径按缺口补抓。
  - 诚实备注：重复开书时缓存写入走显示/预览/普通抓取路径（真实正文）；退出时刻前后仍有已派发 HTTP 请求完成写缓存（外部不可区分「取消前已派发」与「取消泄漏」），未见任务损坏或崩溃。
- **C3 不支持批量的源行为不变 —— PASS**
  - 「QA网络-基本UTF8」源书籍「QA测试书一」（主站 18931，无延迟）：清空缓存行后从第1章开书停住 10 秒——后续章第2章自动抓取缓存（主站日志 /chapter/1、/chapter/2 各一次，DB idx1=真实正文 193B）。
  - 标记检查：该书缓存行含「预加载批量标记」的行数 = **0**（内容无标记）。
  - 翻页到第2章（100.0%）真实正文渲染正常——预加载正常、翻页正常、内容无标记。证据 `20_C2_C3_evidence.txt`。

## 五、D 组 · 换源 —— **PASS**

- **D1 网络书换源后目录/正文正常 —— PASS**
  - 对象：QA测试书一，源 QA网络-基本UTF8 → **QA网络-GBK-meta声明**（同站 18931 另一测试书源）。
  - 流程：阅读页菜单→换源→面板列出匹配书源→点卡片→确认对话框（「切换后将重新获取目录与章节内容」）→切换。
  - 换源后 DB：`origin=…/qa/gbk-meta`、`originName=QA网络-GBK-meta声明`；阅读位置保持（第2章）。
  - 主站日志印证换源流程重取链：`/book/1.html` → `/toc/1.html`（经已知目录页获取目录，与 CHANGELOG 描述一致）→ `/chapter/2.html`（当前章重取）。
  - 目录正常打开（两章列表渲染、进度 2/2）；目录点第1章→正文真实渲染、`/chapter/1.html` 重取、位置跟踪正常。
  - 证据 `21_D1_source_switch_evidence.txt`。
  - 备注：测试书源 ruleToc 为选择器规则（无 JS），「网页脚本可用 book 变量」代码路径未被本设备测试直接触发（允许范围内无带 JS 目录规则的测试书源），如实说明；D1 按任务书标准判定。

## 六、E 组 · 回归 —— **PASS**

- **基本书源搜索 —— PASS**：书架搜索「QA」，结果列表 3 条正常渲染；主站日志 `[19:47:16] /search/utf8?q=QA 200` 与 `/search/gbk?q=QA 200`（两测试书源各命中一次）。
- **书籍详情 —— PASS**：详情页名称/作者/来源/简介/「共 2 章」/查看目录/阅读按钮均正常；日志 `[19:47:23] /book/1.html 200`。
- **目录页 —— PASS**：两章列表（含字数）正常渲染。
- **正文 —— PASS**：目录点第2章 → 阅读页真实正文渲染（「第2章 QA正文标记二」+ 段落 1/2），进度 100.0%。
- **强停再开 —— PASS**：`am force-stop` → `am start` launcher activity → dump 13 节点全为书架主界面元素，**无「上次运行发生崩溃」类提示**；crash buffer 无被测应用崩溃记录；`topResumedActivity=…MainActivity` 前台正常。
- 证据 `22_E_regression_evidence.txt`（本组前四项 dump 为会话过程记录，证据文件以服务器日志摘录 + 强停再开记录固化）。

## 七、缺陷汇总

### DEF-535-01 「深色状态栏图标」开关在设备上不生效（B3，严重度：中）

- **现象**：长按主题面板中「深色状态栏图标」开关切换后，设置持久化正确（`darkStatusIcon` / `darkStatusIconNight` 两向均落盘验证），但设备状态栏图标深浅在两向均不变：深色模式+night=true 图标仍为白色；浅色模式+day=false 图标仍为深色。
- **复现步骤**：①阅读页打开菜单→设置→阅读主题→长按任一主题卡片弹面板；②切换「深色状态栏图标」开关（任一方向）；③观察状态栏图标——不变。开面板/关面板/退出重进阅读器三种时机均复现。
- **期望**：开关切换后阅读页状态栏图标深浅随之改变（夜间侧开=图标深色、日间侧关=图标浅色）。
- **实际**：图标始终保持按背景推算的默认值。
- **定位线索**：`flutter_legado/lib/src/services/system_bar_service.dart:87-95` 原生通道传推算值 `lightStatusBarIcons`（未含 override）；`flutter_legado/android/app/src/main/kotlin/io/legado/flutter/MainActivity.kt:676-699` 以该值设 appearance 覆盖 Flutter overlay style。widget 测试 `reader_status_bar_icon_test.dart` 仅断言 Dart 层 ValueNotifier，不覆盖原生渲染，故未拦截。
- **证据**：B3 验证过程 dump/prefs 记录（见三、B 组）；未单独存截图（图标两态对比已在 B1 证据中体现基线行为）。

### DEF-535-02 「更多」弹层最后一项「共用布局」最大滚动无法完整入屏（A7 附带发现，严重度：低）

- **现象**：阅读设置「更多」全高弹层中，最后一项「共用布局」在列表滚到底（静止位置）时语义 bounds=[108,1872][972,1920]——仅卡片顶部 48px 可见（标题文字顶部约 12px 在屏幕底缘勉强露出，`18_A7_layout_defect_maxscroll.png` 像素扫描 y1908-1919/x112-260 有暗像素、其余为纯背景 (240,240,240)），标题全文/副标题/开关控件均渲染在屏幕下缘之外。
- **复现步骤**：①阅读页→菜单→设置→「更多」页签打开全高弹层；②上滑列表到底（多次滑动）；③静止后 dump：「共用布局」项稳定在 [108,1872][972,1920]（间隔 1 秒 4 次 dump 一致）；④再上滑会过冲至 [108,1620][972,1824]（瞬态）后回弹到同一静止位。
- **期望**：最大滚动位置最后一项完整可见（对齐弹层底部内边距）。
- **实际**：可滚动范围差约一个卡片高度（≈192px）。开关功能仍可盲操（点可见条带可切换，两向已验证生效），但标签不可见，可用性受损。
- **证据**：`18_A7_layout_defect_maxscroll.png`、`18_A7_layout_defect_maxscroll_dump.txt`。
- **备注**：无法判定是否本版本新引入（任务书禁止重建旧版本对照）；「更多」全高弹层形态为早前批次迁移产物。

### OBS-535-01 阅读位置回退观察项（非缺陷结论）

- A 组多步操作后曾发现 QA测试书一 `durChapterIndex` 从第2章变第1章（DB `durChapterTime` 为近期时间）。定向复测三条路径均正常保持：干净翻页→退出阅读→重开 ✓；主题页往返 ✓；A2 深浅模式切换 ✓。未能定位唯一复现路径，如实记录为观察项，不作为缺陷结论。

## 八、清理记录 —— **完成**（证据 `23_cleanup_and_baseline_recheck.txt`）

- **应用内数据清理**（强停后 `run-as sqlite3` 执行；未清除应用数据、未卸载应用）：
  - 删书籍 2（QA测试书一、QA预加载书一）、删书源 3（QA网络-基本UTF8、QA网络-GBK-meta声明、QA批量-预加载535）、删 `cached_chapters` 全部测试行、清搜索历史 `search_keywords` 与 `searchBooks` → 五表均 count=0（基线 0）。
  - 规则表核查：coverRules/dictRules/highlightRules/replace_rules/txtTocRules/tag_group_rules/keyboardAssists/auto_task_rules/ruleSubs/httpTTS 全部 count=0（测试书源规则存于 book_sources JSON，随源删除）。
  - 保留表与基线一致：rssSources=4、book_groups=5、caches=3。
- **设置恢复**（强停后修改 `shared_prefs/FlutterSharedPreferences.xml` 写回，重启后终核全部保持）：
  - `app_theme_mode` light→**dark**（基线 dark）；`reader_font_size` 20.0→**28.0**（基线 28，A1 应用预设1时被 `_applyTheme` 写入 20）；`reader_theme_list` →**[]**（删自建 QA主题535，基线 []）；`reader_layout_is_night` false→**true**（基线 true）。
  - 删 `themeAmoled` 键（恢复基线 absent；A5 写入的 false 语义同默认关）；删 `reader_adv_custom_text_color_night` 键（A7 shareLayout 保存产生的夜槽键，基线 absent，shareLayout=false 时不被读取）。
  - `reader_layout_night_custom_text_color` 4287152495(预设3绿)→**4294967295**(白)，与日桶 4278190080(黑) 配对对齐当前主题预设1（基线快照未记录该两键原值，按语义对齐并在证据文件说明）。
  - 复核已保持基线：`reader_theme_current_id=builtin-preset-1`、`shareLayout=false`、`reader_bg_color_index=0`、`reader_bg_use_custom=false`、`reader_adv_custom_text_color=4278190080`。
  - 备注：应用主题时写入的布局扩展键（`reader_layout_day/night/share_*` 的 margin/padding/letter_spacing 等）基线快照未记录原值，现值均为默认语义（应用读取时回落默认），予以保留。
- **环境清理**：主测试站 18931 与批量临时站 18933 进程已停止；`adb reverse --remove tcp:18931/tcp:18933`（reverse 列表现为空）；本地临时目录 `C:/Users/admin/AppData/Local/Temp/qa_helper/` 整目录删除；本批设备侧 dump（b1-b4/c1-c3/d.xml）删除。
  - 备注：/sdcard 上存在大量**历史 QA 会话**遗留的 uiautomator dump xml（ui*/p_*/m1_* 等数百个，非本批产生），未越权删除，建议另行统一清理。
- **清理后终验**：启动 → 书架空态文案「书架还空着…」渲染正常、深色背景 (16,20,24)；**全程结束强停再开**：dump 无「崩溃/上次运行/停止运行」类节点、crash buffer 无记录、前台 MainActivity 正常——无「上次运行发生崩溃」提示，PASS。

## 九、结论汇总

| 组 | 项 | 结论 |
|---|---|---|
| 一 | 构建安装（debug 2.0.535/536，.so 指纹 b7562c04… 一致，未重编 Rust） | **PASS** |
| A | A1 预设1 日/夜背景文字色随模式切换 | **PASS** |
| A | A2 切换前后阅读位置保持 | **PASS** |
| A | A3 自定义主题夜间沿用原背景色 | **PASS** |
| A | A4 手动背景色优先于主题夜间色 | **PASS** |
| A | A5 纯黑/AMOLED 开关 | **PASS** |
| A | A6 长按自建主题面板（日/夜背景、状态栏图标行、旋钮） | **PASS** |
| A | A7 「日间和夜间共用布局」开关下文字色按模式生效 | **PASS**（操作中发现 DEF-535-02） |
| B | B1 阅读页状态栏图标随模式深浅 | **PASS** |
| B | B2 退出阅读页恢复 | **PASS** |
| B | B3 长按面板「深色状态栏图标」开关生效 | **FAIL**（DEF-535-01，中） |
| C | C1 批量书源预加载后缓存带批量标记 | **PASS** |
| C | C2 预加载中退出阅读器重开正常 | **PASS**（含诚实备注） |
| C | C3 不支持批量的源行为不变、内容无标记 | **PASS** |
| D | D1 网络书换源后目录/正文正常 | **PASS**（JS 目录规则 book 变量路径未直接触发，如实备注） |
| E | 基本书源搜索/详情/正文/目录页回归 | **PASS** |
| E | 全程结束强停再开无「上次运行发生崩溃」提示 | **PASS**（验证两次：E 组内 + 清理后终验） |
| 清理 | 数据/设置/环境恢复基线并复核 | **完成** |

- **缺陷**：DEF-535-01「深色状态栏图标」开关设备上不生效（中，B3）；DEF-535-02 「更多」弹层最后一项最大滚动无法完整入屏（低，A7 附带）。
- **观察项**：OBS-535-01 阅读位置回退（定向复测未再现，非缺陷结论）。
- **总体结论**：2.0.535 四项新增/变更（主题日夜双色背景、状态栏图标深浅、预加载批量获取正文、换源 book 变量）主路径在 SM-G9900 实机验证**总体可用**；存在 1 个中severity缺陷（状态栏图标 override 不生效，B3）与 1 个低severity布局缺陷（DEF-535-02），建议修复 DEF-535-01 后复核 B3。
- 本批**无 commit、无 push**；未修改应用源码与测试网站既有文件。