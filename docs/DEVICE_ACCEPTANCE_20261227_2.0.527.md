# 2.0.527+528 设备验证报告 —— 阅读主题长按面板、详情页自定义标签与正则检查（`81f4bfaf64`）+ 书源请求处理对齐原版四项语义（`89759115d6`）设备回归

- 验证日期：2026-12-27（UTC+8）
- 验证角色：QA 实机验收子代理（只读验证，不修改应用源码与测试网站既有文件）
- 被测版本：`io.legado.flutter_legado` **2.0.527**（versionCode **528**），**debug 变体**
- 被测提交：仓库最新 `31fa2b58f7`（= 版本递增提交；改动主体 `89759115d6`「书源请求处理对齐原版四项语义」+ `81f4bfaf64`「阅读主题长按面板、详情页自定义标签与正则检查」）
- 改动依据：`CHANGELOG.md` 2.0.527 一节 + 两提交 diff 实读——
  - `89759115d6`：webView 选项字符串语义（`"0"` 按开启，对齐原版）、网页正文只加载一次（地址选项 webJs 优先、缺省用正文规则脚本；sourceRegex 非空进入嗅探模式）、bodyJs 脚本变量补齐（java/cache/cookie/source/infoMap/函数库/baseUrl/key/page/result）、自定义 DNS 请求检查证书 + 相同超时（含不跟随重定向/代理场景）
  - `81f4bfaf64`：长按阅读主题弹出样式设置面板（对齐 BgTextConfigSheet：编辑/删除/恢复/导入/导出/分享 + 背景颜色；内置主题不能改名/删除/改色）；「恢复」= 应用内置预设、不删除主题；「恢复默认主题」移至右上角菜单；内置主题替换内容存 `reader_builtin_theme_overrides`（随备份往返、受忽略阅读配置约束）；详情页显示自定义标签（customTag 在前、去重、分类逗号+换行分隔）；正则未通过本地检查只提示不阻断保存（执行引擎支持更丰富语法）
- 证据目录：`docs/evidence/batch_2.0.527_acceptance/`
- 状态：**终稿**——一、二、三（A）、四（B）、五（C）、六（D）、七（清理）全部完成并落盘；清理逐项核验输出见 `docs/evidence/batch_2.0.527_acceptance/40_cleanup_verification_record.txt`

---

## 〇、验证范围

| 项 | 内容 |
|---|---|
| 一 | 重新构建并安装（debug，Rust `.so` 已预建不重编），确认设备版本 2.0.527/528 |
| 二 | 测试网站启动（端口 18931，adb reverse）+ 导入全部 11 个测试书源 + 导入前基线普查（主题/规则/DB） |
| A | 阅读主题长按面板：A1 长按自建主题弹面板（标题=主题名）；A2 面板内容（动作行/背景色行；内置主题编辑/删除禁用、背景色不可改）；A3 「恢复」→ 内置选择列表，选中后当前主题名+样式变为所选内置的、总数不变、面板保持、阅读页即时换肤；A4 「恢复」后的主题只改背景色 → 其他样式不变；A5 导出/分享/导入；A6 持久化（强杀重开保留替换）+「恢复默认主题」（前置：基线无私建主题——已普查成立） |
| B | 详情页自定义标签：添加自定义标签 → 详情页标签行显示、排序在分类前、相同标签不重复、有高亮规则命中时高亮；设备既有 1 条标签高亮规则不得删除 |
| C | 正则检查不再阻止保存：标签高亮规则/文本高亮规则/标签分组规则三页面，各填「通不过页面检查、但执行引擎支持」的正则 → 页面提示但保存成功、规则入列；验后删除所建三条规则 |
| D | 书源回归（重点，`89759115d6`）：D1 至少 6 源逐个搜索都有结果（基本UTF8 另走搜索→详情→目录→正文全流程）；D2 临时源搜索地址 webView 选项为字符串 `"0"` 仍返回 2 本；D3 临时源正文地址带 webView=true + 正文规则 webJs，正文正确且章节页恰被请求 1 次（favicon 等辅助请求除外）；D4 自定义 DNS 源搜索成功（证书检查改动在 HTTP 站点上无法触发，如实登记） |
| 清理 | 删除导入书源、验证加入的书籍、临时书源文件、创建的主题与规则、端口转发；关闭测试网站确认端口释放。**不清除应用数据、不卸载应用**；本批次**无 commit、无 push** |

结论标记：**PASS / FAIL / 未验证**。未验证项如实写明原因。

---

## 一、构建与安装 —— **PASS**

### 1.1 构建（debug 变体，含 `31fa2b58f7`；Rust 不重编）

- 顺序按防内存协议：MuMu 实例 1 先关 → `CARGO_BUILD_JOBS=4` 前台单条 `flutter build apk --debug`（flutter_legado/ 内）→ GradleDaemon 清理 → 再启动实例。构建期间未做其他事情。
- Gradle `assembleDebug` **38.9s**，构建一次成功；产物 `flutter_legado/build/app/outputs/flutter-apk/app-debug.apk` **335,507,280 字节**（mtime 宿主机钟 07:02）。
- **Rust 未重编**：构建日志 cargo/rustc 匹配 **0** 次（grep 实测；任务说明 `.so` 已按当前源码预建，与日志一致）。
- aapt badging（build-tools/36.1.0）：**`versionCode='528' versionName='2.0.527'`**，minSdk 24 / targetSdk 36 / compileSdk 36。
- 证据：`01_flutter_build.log`、`02_build_apk_facts.txt`。

### 1.2 安装与冒烟（版本确认）

- 连接：`MuMuManager sh -v 1 -c "ip addr show"` → guest wlan0 = **192.168.100.62**（与既往批次相同）；`adb connect 192.168.100.62:5555`。
- `scripts/emulator_smoke_test.ps1 -Device 192.168.100.62:5555 -SkipBuild -CheckUI`：**7/7 PASS，退出码 0**（在线 / 复用 APK / 安装成功 / 已装版本与 pubspec 一致 2.0.527 / 进程存活 / 无崩溃日志 / 无历史崩溃弹窗 / UI 主界面正常——书架/发现/订阅/我的）。证据 `00_smoke_build_install.log`。
- 版本双重确认：**`versionCode=528 / versionName=2.0.527`、lastUpdateTime=2026-12-27 07:03:16**（已更新）；`firstInstallTime=2026-11-19 08:20:16` 未变（覆盖安装、数据保留、未卸载）。证据 `03_installed_version.txt`。
- 安装后未再运行任何构建命令（全批次仅此一次构建）。
- 设备钟与宿主机钟偏差 +15~33s：本报告时间线各按来源标注（站点日志=宿主机钟；logcat/DB=设备钟）。

## 二、测试网站与书源导入（全部 11 源）+ 基线普查 —— **PASS**

### 2.1 测试网站与端口转发

- 测试网站（宿主机后台任务）：`python -X utf8 scripts/booksource_test_site/test_site_server.py --port 18931`，日志 `C:\Users\admin\AppData\Local\Temp\qa_helper\site_527.log`；`sources.json` 动态出 11 源（`__HOST__/__PORT__` 按请求 Host 替换）。
- `adb reverse tcp:18931 tcp:18931` 注册成功（`reverse --list` 可见 host 条目）。
- 站点日志锚点（宿主机钟）：`SERVE /sources.json sources=11` 共 3 次（07:03:37×2、07:04:37×1，含 QA 预自测与应用拉取）。

### 2.2 导入前基线普查（证据 `04_baseline_survey.txt`）

- **DB**（run-as sqlite3 只读）：36 个表对象（35 业务表 + sqlite_sequence）；`books=0、book_sources=0、chapters=0、readRecord=0、readRecordDaily=0、cached_chapters=0、search_keywords=0、tag_group_rules=0、book_groups=0` 等全部为 0；`caches=1`（仅 config:threadCount，应用自管）；`highlight_tag_rules=1` **既有行**：id=2「验收高亮组」pattern=「验收标签甲」enabled=0（禁用，Rust 求值侧 find_enabled() 不取）——任务 B 明言不得删除，全程未触碰。与 2.0.526 批次清理终态完全一致（干净起点）。
- **主题**（shared_prefs 只读普查）：`flutter.reader_theme_list / reader_theme_current_id / reader_builtin_theme_overrides / themeGridColumns` **四键均不存在** → 设备无任何自建主题、无内置覆盖残留、未曾应用过命名主题、网格列数默认。→ A6「恢复默认主题」的执行前置条件成立（本次验证创建的所有自建主题均属「本次会话自建」）。内置主题名单基线以进入主题页后首次 dump 为准记录（见 A 项）。

### 2.3 书源导入（11 源全量）

- 路径：我的 (972,1800) → 书源管理 (540,1026) → 右上角「更多选项」(1014,156) → 「网络导入」(720,714) → URL 对话框输入框 (540,957) 输入 `http://127.0.0.1:18931/sources.json` → 「导入」(773,1173) → 确认页（全选 N/N，证据 `05_import_confirm_page.png`）→ 「确认」(917,1824)。
- 导入后：书源列表 11 源（证据 `06_sources_list_after_import.png`）；DB `book_sources=11`。11 源名单：QA网络-基本UTF8 / bodyJs加工 / dnsIp自定义解析 / GBK无声明 / GBK-meta声明 / 请求头回显 / 脚本请求一致性 / 代理请求 / 失败重试 / 慢响应 / WebView脚本页。

## 三、A 项：阅读主题长按面板（A1-A6） —— **PASS**（A5 分享子项受设备单处理器环境影响，如实登记）

### 3.0 A0 基线（进入主题页首查，证据 `26_A0_theme_baseline.png`、`26a_A0_dump.xml`）

- 入口链：阅读器 → 底栏「设置」→ 设置面板「阅读主题」入口卡（初始副标题「未应用主题（自定义）」）→ 主题页（标题「阅读主题」，工具栏：切换为列表/网格列数/管理主题/更多）。
- 内置主题名单基线（代码常量 kBuiltInReaderThemes 一致，reader_theme.dart:520-563 实读）：**微信读书、预设1、预设2、预设3、预设4** 共 5 卡 + 「新建主题」卡；**无任何自建主题**（与 §2.2 shared_prefs 四键不存在的普查一致）。
- 预设常量（代码实读）：预设1 bg #FFFFFF/text #000000；**预设2 bg #DDC090/text #3E3422**；预设3 bg #C2D8AA/text #596C44；**预设4 bg #DBB8E2/text #68516C**；微信读书 bg #C0EDC6/字号 24/行距 1.42。

### 3.1 A1 新建 → 应用 → 长按弹面板（标题=主题名） —— **PASS**

- 新建：主题页「新建主题」卡 → 「新建主题」对话框（默认名「主题1」，37 字符余量计数）→ 清空改名的 `QA-theme-A` → 确定 → 网格 +1 卡（`dump_527_96`）。
- 应用：点按 QA-theme-A 卡 → SnackBar「已应用「QA-theme-A」」（dump 捕获 [0,1731][1080,1920]）。
- 长按：长按该卡（1200ms）→ **样式设置面板弹出，标题 = `QA-theme-A`**（[48,1410][321,1482]），副标题「自建主题」——标题即主题名 ✓。

### 3.2 A2 面板内容与内置禁用态 —— **PASS**

- 自建主题面板（证据 `27`/`27a`/`27b`）：动作行 = **编辑/删除/恢复/导入/导出/分享** 六卡全部可用（HorizontalScrollView 横向滚动，前 5 卡 + 滚动后分享卡，dump 双证）；**背景色行**存在（[48,1791][936,1857]）；面板为模态 bottom sheet（Scrim 上方）。
- 内置主题面板（长按「微信读书」，证据 `28`/`28a`）：标题=「微信读书」、副标题「内置主题」；**编辑 clickable=false、删除 clickable=false（置灰禁用）**；恢复/导入/导出可用；**背景色行点按（990,1824）无任何响应、无选色节点出现（不可改）** ✓。

### 3.3 A3 「恢复」→ 内置选择列表 → 名+样式变所选 —— **PASS（prefs 数值证据）**

- 对已应用的 QA-theme-A：长按 → 面板 → 「恢复」→ **内置选择列表对话框**（微信读书/预设1/预设2/预设3/预设4 五项，`dump_527_102`）→ 选「预设2」。
- 结果逐项核对：
  - **面板保持打开、标题变化**：面板仍开（Scrim/动作行俱在），标题 `QA-theme-A` → **`预设2`**，副标题仍「自建主题」（`dump_527_103`）✓
  - **总数不变**：自建主题仍 1 个；网格 = 5 内置 + 1 自建（名显「预设2」）+ 新建卡（`dump_527_104`、截图 `29`）✓
  - **名+样式变所选内置的**：重启前 prefs 实读 `reader_theme_list`——`name="预设2"`、`backgroundColor="#FFDDC090"`、`textColor="#FF3E3422"`（与内置预设2 常量逐值一致）；`reader_theme_current_id` = 该自建主题 id ✓
  - **使用中的主题 → 阅读页即时换肤**：阅读器未重启，正文段落 content-desc 换行即发生变化（对比 `dump_527_107` 与改主题前 dump），截图 `30_A3_reader_after_restore.png` ✓
- 附带观察：恢复后网格出现两张名为「预设2」的卡（内置 + 被改名的自建）——语义为「自建主题内容被替换为所选预设」，与任务口径一致，登记形态观察。

### 3.4 A4 恢复后只改背景色 → 其他样式不变 —— **PASS（prefs 全字段对比 + 阅读页换行对比）**

- 对已恢复的主题（预设2 样式）：长按 → 面板 → 背景色行 → **选色对话框**（标题「背景颜色」，18 个色块 6×3 网格，无标签节点）→ 点第 1 色块 → 立即生效、面板保持。
- prefs 前后对比（`reader_theme_list` 逐字段）：`backgroundColor #FFDDC090 → #FFFFFFFF`（已改）；**`fontSize=20.0`、`lineHeight=1.7`、`textColor=#FF3E3422`、letterSpacing=0.1、paragraphIndent=2、paragraphSpacing=2.0、margin 24/24/20/20、fontFamily/titleFont/textBold/italic/bgImage 全部不变** ✓
- 阅读页对比：改色前后正文段落 content-desc **逐字一致**（含 `&#10;` 换行位置——「…章节2-段落1。/这是用于验收的测试正文，内容/可控、可判定。」），字号/行距未变 → 换行不变；背景已变白色（截图 `31_A4_reader_after_bgchange.png`，prefs 为数值依据；本模型不支持读图，视觉对比以 prefs+换行 dump 为准）✓

### 3.5 A5 导出 / 分享 / 导入 —— **PASS（分享子项受设备环境限制，如实登记）**

- **导出**：面板「导出」→ 系统 SAF 目录选择器（树模式）：Download 根目录提示「无法使用此文件夹/为保护您的隐私，请选择其他文件夹」→ 新建子文件夹 `qa_export_527` → 「使用此文件夹」→ 授权对话框「要允许阅读访问 qa_export_527 中的文件吗？」→ 「允许」→ **文件生成：`/sdcard/Download/qa_export_527/预设2.json`（515 字节）**，内容实读为合法 JSON：`type=legado.readerTheme, schema=1, id/name/style 全量`，与当前主题 prefs 逐值一致（含 A4 改后的白色背景）——**文件生成且含主题设置** ✓（证据 `32_A5_exported_theme.json`；面板导出后保持打开）。
- **分享**：面板动作行滚动至「分享」→ 点击。**应用侧分享调用三次实证**（logcat ActivityTaskManager START 记录）：每次均 `act=android.intent.action.CHOOSER → com.android.intentresolver/.ChooserActivityLauncher`（result code=0）随即 `act=android.intent.action.SEND typ=application/json clip={application/json …}` 派发——分享意图携带主题 JSON 文件正确发出。**可见的列表式选择面板未出现**：本设备该 content-type 的唯一处理器是设备**预装**的旧 legado 包 `com.legado.app.release`（非本验证产物，未触碰）的 `FileAssociationActivity`，系统对单目标自动解析直接启动该 translucent activity（约 2 秒后 onDestroy，logcat 生命周期记录完整）。**判定**：分享调用与系统解析行为已证；「系统分享面板（列表形态）」因设备仅一个处理器触发 Android 单目标自动解析而未呈现——属设备环境+系统机制，非应用缺陷，如实登记（截图 `33` 为分享时点屏幕记录）。
- **导入**：面板「导入」→ SAF 打开选择器（记忆位置直达 qa_export_527，见「预设2.json 07:31, 515 B, JSON 文档」）→ 点选文件 → 回流主题面板（保持打开）→ 关面板核对：**主题列表 +1**——网格自建卡变为「预设2」+「**预设2 (2)**」（同名冲突自动加后缀改名，无重名覆盖）；prefs `reader_theme_list` 2 条，导入条目新 id、**样式与导出文件逐值一致**（bg #FFFFFFFF/text #FF3E3422/fontSize 20.0）✓

### 3.6 A6 持久化 + 「恢复默认主题」 —— **PASS**

- 前置核查（任务口径）：基线普查（§2.2）设备无任何自建主题；本次会话自建的自定义主题仅「QA-theme-A（后恢复更名为预设2）」与导入的「预设2 (2)」——**全部属本次验证自建 → 执行条件成立**。
- **内置主题恢复替换**：长按内置「微信读书」→ 面板（编辑/删除置灰）→ 「恢复」→ 选「预设4」→ 面板标题变「预设4」（副标题仍内置主题）；prefs 实读：**`reader_builtin_theme_overrides` 写入** `{"builtin-wechat-read":{…name:"预设4", style: bg #FFDBB8E2/text #FF68516C（=预设4 常量）…}}`，`reader_theme_current_id=builtin-wechat-read`；网格第一卡显示「预设4」（替换的可见形态，截图 `34`）。
- **强杀 + 重开 → 替换保留**：`am force-stop` → 重启（新 pid 8249）→ prefs 文件实读：overrides 键内容原样、current_id 原样、自建主题数 2 原样；UI 导航回主题页：网格第一卡仍「预设4」、自建卡俱在（截图 `35`）✓
- **「恢复默认主题」在右上角菜单**：主题页「更多」(1008,156) 菜单项 = 新建主题/从文件导入/从剪贴板导入/**恢复默认主题**（`dump_527_130`）✓ → 点击 → 确认框「**将删除全部自建主题，并把阅读样式恢复为内置「预设1」**，是否继续？」取消/恢复（`dump_527_131`）→ 「恢复」→ 结果：**网格回到基线**（微信读书名复原、预设1-4、自建「预设2」「预设2 (2)」全部删除、新建卡复位，截图 `36`）；prefs 实读：`reader_theme_list=[]`、`reader_theme_current_id=builtin-preset-1`（应用预设1，与确认框文案一致）、`reader_builtin_theme_overrides` 键清除（absent）✓
- 残留说明：基线时 `reader_theme_current_id` 键不存在（默认即预设1 语义）；执行恢复默认主题后该键存在且值为 `builtin-preset-1`——语义等价于基线默认态，登记于清理记录（不清除应用数据原则下不做人为删键）。

## 四、B 项：详情页自定义标签 —— **PASS（渲染/排序/去重/高亮达标；「添加」步骤无 UI 入口，以 DB 夹具补充验证并如实登记）**

### 4.1 前置排查：设备与代码均无「为书籍添加自定义标签」的 UI 入口

任务口径为「在修改书籍信息的地方」给书籍添加自定义标签。只读排查结论——**该入口不存在**：

- `flutter_legado/lib/src/screens/edit_book_info_screen.dart`（全文 301 行实读）：编辑页字段仅 **书名 / 作者 / 封面URL / 简介**（网络书另有「角色卡」入口）；`_save` 仅 `book.copyWith(name, author, customCoverUrl, customIntro)` —— **不含 customTag**。
- 详情页「更多」菜单 case 全枚举（`book_info_screen_builders.part.dart` :498-741）：customBtn/edit/readRecord/readRecordDisabled/refresh/copyBookUrl/copyTocUrl/canUpdate/splitLongChapter/log/togglePrivate/login/top/clearCache/cacheDownloads/deleteAlert/bookVariable/sourceVariable/updateTask/upload/group —— **无标签编辑项**。
- 全仓库 `customTag` 普查：仅模型定义、详情页渲染（`_buildKindLabels`）、mock 数据与注释——**无任何 UI 写入入口**；书籍 JSON 导入路径（书单导入 Book.fromJson）理论上尊重完整 JSON 含 customTag，但设备验证未走该路径。
- 实机印证：书一详情页 dump（证据 `22b_B_detail_dump.xml`）顶栏与应用栏仅 返回/编辑书籍信息/分享/更多，无任何标签编辑节点，与代码排查一致。

**判定**：「通过 UI 添加自定义标签」这一步在设备上**无入口可走**（任务前提不成立）。CHANGELOG 2.0.527 的表述为「详情页**显示**自定义标签」（显示侧对齐原版），添加 UI 可能属尚未实现的功能面——是否登记为功能缺口由开发侧判断，本 QA 不据此判 FAIL，如实登记现象与排查证据。

### 4.2 补充验证（DB 夹具路径，非任务预期路径，已标注）：渲染 / 排序 / 去重 / 高亮

为验证 2.0.527 的**显示侧**改动，采用夹具路径（明确标注：不经过「添加 UI」，因 4.1 所述入口不存在）：

1. `am force-stop` 停应用 → run-as sqlite3 精确 UPDATE：`books.customTag='QA-tag-A,QA-tag-A,QA-tag-B'`（**含重复项**）、`books.kind='QA-cat-A'`（WHERE bookUrl='http://127.0.0.1:18931/book/1.html'，changes()=1，SELECT 复核一致）→ 重启应用（新 pid 5256，确保从 DB 新鲜读取、无内存回写覆盖）。
2. 经真实 UI 创建临时标签高亮规则：**QA-temp-hl**，pattern=`QA-tag-B`，启用开关默认开（DB 复核 id=3、enabled=1）；既有 id=2「验收高亮组」未触碰。
3. 书架 → 点书一 → 详情页标签行 dump（证据 `22b_B_detail_dump.xml`）+ 截图（证据 `22_B_detail_tagrow.png`）：
   - **高亮行**：规则标题 `QA-temp-hl` [48,1020][233,1068] + 命中标签 `QA-tag-B` [48,1074][248,1146] —— 存在匹配高亮规则时该标签进入高亮行并附规则标题 ✓
   - **标签行**：`QA-tag-A` [39,1170][263,1254] + `QA-cat-A`（分类）[287,1170][509,1254]
   - **去重**：customTag 输入含 `QA-tag-A` 两次 → 页面仅显示一个 ✓
   - **排序**：自定义标签（QA-tag-A）在分类（QA-cat-A）**之前** ✓
4. 三项判据（排序/去重/高亮）全部达标；高亮行位于标签行上方、带规则标题，与代码排查（`_buildHighlightTagRow` / `_loadTagHighlight` → FFI `highlightTagRuleEvaluate` → Rust find_enabled() 只取启用规则）一致。

### 4.3 观察项（非判据项）：书架卡片标签 chips 不去重

书架网格卡片书名下方同步显示标签 chips：实际显示 `QA-tag-A`、`QA-tag-A` **两个相同 chip**（证据 `22a_B_shelf_card_tags_observation.png`，dump_527_57）——卡片渲染路径未去重（疑为取前 2 个 chip 的原样展示），与详情页标签行（已去重）是两条代码路径。任务口径聚焦「详情页标签行」，此项登记为观察，不判 FAIL。

### 4.4 B 项判定

- **渲染 / 排序（自定义标签在分类前）/ 去重 / 高亮命中**：**PASS**（DB 夹具路径，已在 4.2 明确标注非任务预期路径）。
- **「在修改书籍信息的地方添加自定义标签」**：**无 UI 入口**（4.1 排查证据存档）——任务前提不成立，如实登记，不据此判应用 FAIL；是否属功能缺口留待开发侧判断。

## 五、C 项：正则检查不再阻止保存（三页面） —— **PASS**（C-3 提示条设备 dump 未直接捕获，如实登记；保存不阻断三页面均设备实证）

方法学备注：任务示例正则 `(?>科幻)`（原子组）取自 `81f4bfaf64` 修改的测试文件（highlight_tag_rules_screen_test.dart / tag_group_rules_sheet_test.dart）；设备侧 `adb input text` 无法输入 CJK 字符（`cmd clipboard` 在本设备未实现，实测「No shell command implementation」），故采用**同机制 ASCII 等价正则 `(?>QA)`**——宿主机 Dart 探针实测 `RegExp('(?>QA)')` 与 `RegExp('(?>科幻)')` 均抛 **FormatException**（Dart 正则不支持原子组；执行引擎为 Rust 双引擎 regex crate + fancy-regex 回退，支持原子组等更丰富语法），页面本地校验失败路径与保存行为同机制等价。

### 5.1 C-1 标签高亮规则页 —— **PASS（提示捕获 + 保存不阻断 + 入列，全设备实证）**

- 路径：我的 → 高亮标签规则（标题「标签规则」）→ 新增规则 → 名称 `QA-temp-atomic` + 正则 `(?>QA)` → 保存。
- **提示**：保存后 SnackBar「正则未通过本地校验，已按原样保存；执行引擎支持更丰富语法，若规则未生…」（AppStrings.highlightInvalidRegex，dump 捕获于 [0,1671][1080,1920]）——证据 `23_C1_atomic_hint_and_list.png`、`23a_C1_dump_snackbar.xml`。
- **保存不阻断 + 入列**：规则行 `QA-temp-atomic|(?>QA)` 出现在列表；DB `highlight_tag_rules` 复核 id=4、pattern=`(?>QA)` **原样存储**、enabled=1。
- 既有行 id=2「验收高亮组」全程未触碰。

### 5.2 C-2 文本高亮规则页 —— **PASS（提示捕获 + 保存不阻断 + 入列，全设备实证）**

- 路径：阅读器 → 顶栏「更多」→ 菜单「高亮规则」→ 新增规则 → 名称 `QA-temp-hl-text` + 正则 `(?>QA)` + **打开「使用正则表达式」开关**（该校验仅在 isRegex 时执行，highlight_rules_screen.dart:1221 `if (_isRegex)`）→ 保存。
- 代码机制（diff 实读）：校验失败仅 `showSnackBar(highlightInvalidRegex)`、**无 return**（提交注释「本地校验不通过只弹非阻断提示，照常保存」）。
- **提示**：SnackBar 同文案 dump 捕获——证据 `24_C2_dump_snackbar.xml`。
- **保存不阻断 + 入列**：列表行 `QA-temp-hl-text|(?>QA)|正则|全局生效`；DB `highlightRules` 复核：name/pattern 原样、isRegex=1、isEnabled=1、uuid 生成、scope 空、group 空、applyToBody=1。

### 5.3 C-3 标签分组规则 —— **PASS（保存不阻断设备实证；提示条设备 dump 未直接捕获，登记如实）**

- 路径：书架 → 更多 → 分组管理 → 「标签分组规则」→ 添加分组规则 → 分组名 `QA-temp-group` + 正则 `(?>QA)` → 保存。
- **保存不阻断 + 入列（设备实证 ×3）**：①首次添加——DB `tag_group_rules` 行 id=2、pattern=`(?>QA)` 原样、列表行 `QA-temp-group|(?>QA)`；②删除后重加——同样成功；③编辑既有规则直接保存——同样成功（校验在 `_save` 内无条件执行，代码实读确认）。
- **提示条未直接捕获（如实登记）**：三次保存后 1~2s 内 dump 均未出现提示文案节点。候选解释：模态 bottom sheet + 对话框堆叠下，SnackBar 经 `ScaffoldMessenger.of(context)`（对话框上下文）锚定到面板之下的页面，被模态面板遮挡且 dump 层级/时序未捕获（C-1/C-2 为整页 Scaffold、保存后面板关闭，故捕获成功）。**机制佐证**：提交 diff（`return;` 移除、同款 `highlightInvalidRegex` SnackBar）、仓库 widget 测试 tag_group_rules_sheet_test.dart 断言提示文案 findsOneWidget（提交说明载测试全过）、C-1/C-2 同款提示文案设备捕获。**观察项登记（非缺陷判定）**：本页面堆叠下提示对用户可能实际不可见（被面板遮挡 + 4s 时限），是否属 UX 缺口留待开发侧确认；「不阻断保存」这一验收点不受影响。

### 5.4 验后清理（C 所建三条规则 + B 所建一条，全部删除并复核）

- 标签分组规则：面板删除（确认框「确定删除分组规则「QA-temp-group」吗？」）→ 空态「暂无分组规则」，DB `tag_group_rules` COUNT=0——证据 `25_C3_group_rule_deleted_empty.xml`。
- 标签高亮规则：删除 `QA-temp-atomic`、`QA-temp-hl`（各自确认框）→ 列表仅剩既有行「验收高亮组|验收标签甲」，DB 复核仅剩 id=2——证据 `25a_tagrules_after_deletes.xml`。
- 文本高亮规则：删除 `QA-temp-hl-text`（确认框「确定删除吗？」）→ 空态「暂无高亮规则」，DB `highlightRules` COUNT=0——证据 `25b_text_hl_rule_deleted_empty.xml`。

## 六、D 项：书源回归（`89759115d6` 重点） —— **D1/D2/D3 PASS；D4 搜索 PASS、证书检查改动未验证**

### 6.1 D1 六个测试书源逐个搜索都有结果 —— **PASS**

搜索范围选择器（书源 tab 为 radio 单选：点行=仅选中该行）逐源切换、关键词 `QA`、各源结果以截图为证：

| # | 书源 | 结果 | 证据 / 日志锚点（宿主机钟） |
|---|---|---|---|
| 1 | QA网络-基本UTF8 | 搜到 2 本（QA测试书一/书二），另走完整流程见下 | `07_d1_basic_utf8_results.png`；07:07:14 GET /search/utf8?q=QA 200 |
| 2 | QA网络-WebView脚本页 | 搜到 2 本（WebView渲染书一·QA / WebView渲染书二·QA）——脚本 400ms 渲染后 webJs 取 DOM 路径生效 | `11_d1_webview_results.png`；07:09:19 GET /webjs/search?q=QA 200 + /favicon.ico 404（WebView 内核附带） |
| 3 | QA网络-bodyJs加工 | 搜到结果，标题经 bodyJs 加工（站点模板 QA-BODY-MARK → 页面显示 QA-BODYJS-OK）——bodyJs 选项路径生效 | `12_d1_bodyjs_results.png`；07:09:47 GET /search/bodyjs?q=QA 200 |
| 4 | QA网络-dnsIp自定义解析 | 搜到结果——searchUrl 主机为 `qa-dns-target.invalid`，经书源 dnsIp 选项解析到本站 | `13_d1_dnsip_results.png`；07:10:09 GET /search/utf8?q=QA 200 |
| 5 | QA网络-代理请求 | 搜到结果——请求经代理选项以**绝对 URI** 发往 `qa-proxy-target.invalid:18931/echo/headers?q=QA`，站点代理模式回环处理 | `14_d1_proxy_results.png`；07:10:32 PROXY-MODE loopback → /echo/headers?q=QA 200 |
| 6 | QA网络-脚本请求一致性 | 搜到结果；且**脚本确实发出网络请求**（详见下方专项） | `15_d1_jsapi_results.png`；07:11:07 GET /search/utf8?q=QA 200 |

**基本UTF8 完整流程**（搜索→详情→目录→正文）：搜索 2 本（`07`）→ 详情 book/1.html（QA测试书一/QA作者甲，`08_d1_detail_book1.png`；07:07:23 GET /book/1.html + /toc/1.html 200）→ 目录 2 章（`09_d1_toc_book1.png`；07:07:31 GET /toc/1.html 200）→ 正文第1/2章内容正确（QA正文标记-章节N-段落I，中文无乱码；`10_d1_body_ch1.png`；07:07:38 GET /chapter/1.html + /chapter/2.html 200，章节连读含预载）。全书链路无乱码、无阻断。

**脚本请求一致性专项**（脚本发网络请求的证明）：该书源 searchUrl 为普通 /search/utf8，`ruleBookInfo` 的 name/author/intro 为 `<js>` 检测脚本，经 jsLib（java.ajax）调用三类站点端点。打开**未在架**的书二详情（07:11:42）触发检测，站点日志逐条为证：
- `GET /jsapi/gbk-text 200`（编码识别一致性检测，GBK 字节响应）
- `GET /jsapi/flaky-text` 第 1 次 **503** → 重试 → 第 2 次 **200**（`{"retry":1}` 重试语义生效；站点 FLAKY 日志行「第 1 次请求 -> 503」）
- `GET /jsapi/echo 200` ×2（自定义请求头 `X-QA-Js-Header=js-ok` 路径）
- 证据 `16_d1_jsapi_detail_detections.png`（书一详情——已在架，命中既有书架记录，检测未重跑）、`17_d1_jsapi_book2_detections.png`（书二详情——未在架，检测执行）。

**观察项（登记，非缺陷）**：脚本检测出的书名/作者**未覆盖显示**在详情页——`mergeWebInfo`（book_open_utils.dart:536+）语义：refresh=false 时本地非空 name 保留（仅填补缺失）、refresh=true 时受 canReName 规则门控（`89759115d6` 对齐原版 BookInfo.kt L65-79 的修复）；qa_js_api 源未配置 canReName → 检测结果计算并发出网络请求（站点日志为证）但不显示。属设计内行为（对齐原版），脚本请求一致性本身已证明。

另：07:10:51 有 /echo/headers?q=QA 直接请求 3 次（同一秒）——该路径属「请求头回显」源（不在 D1 必验 6 源内），多次请求判为搜索操作过程中的重复触发，站点均 200、无副作用；六源判定以各源截图为准。

### 6.2 D2 临时源搜索地址 webView 选项为字符串 `"0"` —— **PASS**

- 临时书源构造（**仓库外**文件 `C:\Users\admin\AppData\Local\Temp\qa_helper\tmp_serve_527\qa_tmp_527.json`，宿主机临时静态服务 `python -m http.server 18932` + `adb reverse tcp:18932` 供给，网络导入；未修改 `scripts/booksource_test_site/` 任何既有文件）：
  - 源①「QA网络-临时WebView0」：基于 WebView脚本页，searchUrl 嵌入选项 `{"webView":"0","webJs":"document.documentElement.outerHTML","webViewDelayTime":1500}` —— **webView 值为字符串 `"0"`**。
- 预期语义（`rust/legado-parser/src/analyze_url.rs` :1163-1168 实读 + 测试 `test_webview_option_value_matrix` 钉扎）：`String(s) => !s.isEmpty && s != "false"` → `"0"` 按**开启**处理。
- 实机：搜索范围选临时源① → 关键词 QA → **搜到 2 本**（WebView渲染书一·QA / WebView渲染书二·QA，证据 `18_d2_webview0_results.png`）；站点日志 07:14:34 GET /webjs/search?q=QA 200（本次会话第 2 次命中，第 1 次为 D1 WebView脚本页源）+ /favicon.ico 404（WebView 内核特征）——若 `"0"` 被当作关闭，脚本不执行、列表应为空。
- **判定：PASS**（`"0"` 按开启，原版语义对齐）。

### 6.3 D3 临时源正文 webView=true + 正文规则 webJs：只加载一次 —— **PASS**

- 临时书源②「QA网络-临时WebView正文」（同一 JSON 文件）：searchUrl 普通 /search/utf8；`ruleToc.chapterUrl = "tag.a@href@js:result+',{\"webView\":true,\"webViewDelayTime\":800}'"`（**@js 链式**给提取的章节 href 追加 URL 选项——URL 选项内嵌逗号分隔，split_url_option 取首个逗号，analyze_url.rs:1043）；`ruleContent = { content: id.content@html, webJs: document.documentElement.outerHTML }`。
- 实机流程（用**未在架**的书二避免书架记录冲突）：搜索 QA → 书二详情（来源显示「QA网络-临时WebView正文」，证据 `19_d3_detail_tmpsource.png`；07:15:34 GET /book/2.html + /toc/2.html 200）→ 目录 1 章「第1章 QA正文标记三」（证据 `20_d3_toc_tmpsource.png`；07:15:43 GET /toc/2.html 200）→ 打开正文（证据 `21_d3_body_webview.png`）：正文渲染正确（QA正文标记-章节3-段落1/2）。
- **站点日志对账（章节页请求次数）**：`/chapter/3.html` 在日志中共 2 条——
  - 07:15:28：**QA 自己的 curl 探针**（宿主侧内容核对命令，非应用请求；命令与会话记录可复现，已甄别登记）；
  - 07:15:51：**应用请求，恰 1 次**——同秒伴随 `/favicon.ico 404`（favicon 为 WebView/浏览器内核附带请求特征，纯 HTTP 直取不会产生；任务口径明确 favicon 等辅助请求除外），且与「打开章节」动作时刻吻合。
  - 修复前行为应为直接抓取 + WebView 二次加载 = 2 次应用请求；实测 **1 次** → 「网页只加载一次」（地址选项 webJs 优先、不再二次 hook，web_book.rs 测试 `test_get_content_webview_single_load_no_second_hook` 的设备侧对应）成立。
- 附带登记：/toc/2.html 共 3 次请求（07:15:34 详情补全 / 07:15:43 目录页打开 / 07:15:51 阅读器打开时）——目录页重复拉取不属 D3 计数口径（口径仅章节页），登记为观察。
- **判定：PASS**（正文正确 + 章节页应用请求恰 1 次）。

### 6.4 D4 自定义 DNS 源搜索 + 证书检查改动 —— **搜索 PASS；证书检查改动未验证**

- **搜索 PASS**：dnsIp 源（searchUrl 主机 `qa-dns-target.invalid` + dnsIp 选项解析）搜到结果（6.1 表 #4，证据 `13`；07:10:09 日志 200）。
- **证书检查改动未验证**：`89759115d6` 的「自定义 DNS 请求检查证书 + 相同超时（含不跟随重定向/代理场景）」需要 **HTTPS 端点 + 证书校验失败场景**才能触发；测试网站为纯 HTTP（无 TLS 监听），设备上无法构造该路径。**如实登记未验证**，不以仓库内单元测试覆盖代替设备证明。

## 七、清理 —— **PASS**（全部完成、逐项对账）

> 完整核验输出汇总（每步命令+复核值）：`docs/evidence/batch_2.0.527_acceptance/40_cleanup_verification_record.txt`（§1-§8）；测试网站日志全文存档 `39_site_log_full.txt`。

### 7.1 删除验证加入的书籍（1 本）

- 本次验证仅《QA测试书一》入架（D1 完整流程加入；书二全程未在架），书架管理删除：确认框「确定要删除《QA测试书一》吗？」→ 删除；管理页空态「书架为空 / 请先在书架添加书籍」（截图 `37_cleanup_book_deleted.png`）。
- DB：books=0、chapters=0（章节随删书联动清理，无孤儿）。

### 7.2 删除全部测试书源（13 = 导入 11 + 自建临时 2）

- 书源管理 →「全选（13/13）」→ 删除 →「确定要删除选中的 13 个书源吗？」→ 删除；页面「暂无书源」+ SnackBar「已删除所选书源」+「全选（0/0）」（截图 `38_cleanup_sources_deleted.png`）。
- DB：book_sources=0、book_groups=0。

### 7.3 创建的主题与规则

- 主题：A6「恢复默认主题」已回基线（`reader_theme_list=[]`、`current_id=builtin-preset-1`、overrides 键清除；截图 `36`），本次自建主题全部删除。
- 规则：C 项所建 4 条规则已全部删除（§5.4），DB 复核 highlightRules=0、tag_group_rules=0；**既有 highlight_tag_rules id=2「验收高亮组」保留未触碰**。

### 7.4 残留表精确 DELETE（changes() 逐一对账）

- 全表普查非零 6 张（含既有规则 1）→ 5 组精确 DELETE：cached_chapters=3（18931 缓存章）、readRecord=1（QA测试书一）、readRecordDaily=1（2026-12-27）、search_keywords=1（QA）、caches=2（searchScope/searchGroup；**threadCount 保留**）——changes() 与普查值逐一对账一致，删后复核全 0。
- DELETE 在 force-stop 后执行（杜绝运行中应用回写配置行），终复核再重启验证。

### 7.5 设备/宿主文件与端口

- `/sdcard/Download/qa_export_527`（A5 导出目录）：首试「Text file busy」（SAF/FUSE 句柄）、内容复核已空、rmdir 重试成功、复核不存在；`/sdcard/ui.xml` 终复核 dump 后删除；宿主临时书源文件（`tmp_serve_527/qa_tmp_527.json`）已删除；`scripts/booksource_test_site/` 全程只读未改。
- 测试网站（18931）与临时静态服务（18932）：两后台任务已停止（status: cancelled），netstat 无 :18931/:18932 任何条目实证进程死亡；`adb reverse` ×2 移除、`reverse --list` 空；curl 两端口 → **000（连接拒绝）→ 端口释放确证**。

### 7.6 终复核重启冒烟 + 约束遵守

- force-stop → monkey 重启 → 新 pid 8858 → 书架空态「书架还空着，先去搜索书籍或从发现里添加吧！」、QA 残留节点扫描=0、crash_log.txt 不存在（截图 `41_cleanup_final_empty_shelf.png`）。
- 重启后 DB 全表普查：非零仅 highlight_tag_rules=1（既有）+ caches=1（threadCount，应用自管）+ sqlite_sequence 内部元数据；**其余业务表全 0，与导入前基线一致**。
- 约束遵守：未清除应用数据、未卸载应用；DB 仅只读普查与精确 DELETE（只删本次自产数据）；本批**无 commit、无 push**。

## 八、结论汇总（终稿）

| 项 | 内容 | 结论 |
|---|---|---|
| 一 | 构建与安装（debug 含 `31fa2b58f7`，Rust `.so` 预建不重编，38.9s 一次成功；冒烟 7/7；版本 528/2.0.527 + 安装时间双重确认） | **PASS** |
| 二 | 测试网站（18931 + adb reverse）+ 11 源全量导入 + 导入前基线普查（DB 干净、主题四键不存在、既有高亮规则未触碰） | **PASS** |
| A | 阅读主题长按面板 A1-A6：新建/应用/长按弹面板（标题=主题名）；六动作卡+背景色行、内置编辑/删除置灰且背景色不可改；恢复→内置列表→名+样式变所选（prefs 逐值核对内置常量）、总数不变、面板保持标题变、阅读页即时换肤；只改背景色余字段全不变（阅读页换行逐字一致）；导出 SAF 全链路文件含主题设置、分享调用三次实证（单目标自动解析登记）、导入列表+1 样式一致；内置替换 overrides 强杀重开保留、右上角菜单「恢复默认主题」前置成立执行后回基线 | **PASS**（分享面板列表形态受设备唯一处理器环境限制，登记） |
| B | 详情页自定义标签：渲染/排序/去重/高亮达标（DB 夹具路径）；「添加」无 UI 入口（前提不成立，排查证据存档）；书架卡片不去重登记观察 | **PASS**（附前提登记与观察项） |
| C | 三页面正则 `(?>QA)`（等价替代 `(?>科幻)`，Dart 探针同抛 FormatException）：提示不阻断保存、规则原样入列；C-1/C-2 提示条设备捕获，C-3 保存不阻断设备实证×3、提示条 dump 未捕获（机制佐证：diff+widget 测试+同款捕获；模态堆叠下可见性登记观察）；验后四条规则全删、DB 复核干净 | **PASS**（附 C-3 提示捕获登记） |
| D1 | 六源逐个搜索都有结果（基本UTF8 全流程、WebView、bodyJs、dnsIp、代理、脚本请求一致性专项） | **PASS**（附 canReName 门控观察） |
| D2 | 临时源 webView=`"0"` 搜索仍返回 2 本 | **PASS** |
| D3 | 临时源正文 webView+webJs 正文正确、章节页应用请求恰 1 次 | **PASS**（curl 探针已甄别） |
| D4 | dnsIp 搜索成功；证书检查改动（HTTPS 场景） | **搜索 PASS；证书检查未验证**（HTTP 站点无法触发，如实登记） |
| 清理 | 删书 1 本/删源 13 个（UI+DB 双核验）；规则 4 条与主题全删回基线、既有规则未触碰；残留表 5 组精确 DELETE changes() 对账清零；设备导出目录/ui.xml/宿主临时源文件清理；两端口 reverse 移除+curl 000 释放确证；终复核重启冒烟（空书架、残留节点 0、无崩溃、DB 回基线） | **PASS** |