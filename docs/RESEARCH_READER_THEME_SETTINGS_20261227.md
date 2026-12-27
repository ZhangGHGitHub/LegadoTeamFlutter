# 阅读主题长按面板四项设置：可行性与工作量调研报告

- 调研日期：2026-12-27
- 调研对象：参考版阅读主题长按面板（BgTextConfigSheet）中我方缺失的四项设置
  1. 日间和夜间两种背景颜色（日夜双色背景）
  2. 背景图片
  3. 背景透明度
  4. 深色状态下的图标样式（暗色状态栏图标）
- 代码库根目录（下文相对路径均以此为前缀）：
  - 我方：`D:\OH-WorkSpace\LegadoTeam\legado`（Flutter 端在 `flutter_legado/`）
  - 参考版：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（Kotlin/Compose，下文路径前缀 `app/src/main/java/io/legado/app/`，简写 `…/`）
  - 上游原版：`D:\OH-WorkSpace\LegadoTeam\legado-upstream`（同前缀简写）
- 调研方式：只读源码/文档核对，未修改任何文件、未运行构建或测试命令。所有结论均附 file:line；无法核实处标注「未确认」。

## 一、结论摘要表

| 项目 | 结论 | 需要用户决定的点 | 工作量估算（人日） |
|---|---|---|---|
| 1. 日夜双色背景 | 可直接实现。数据结构、解析链路、面板 UI 在参考版均有明确对应物，我方渲染层只需按模式取色 | 旧主题迁移时夜间色默认值：继承日间色（推荐，零行为变化）还是照参考版给纯黑 #000000 | 3–4.5 |
| 2. 背景图片 | 可实现，但需先决策导出/分享格式与存储方案，属四项中最大改动 | 导出格式：JSON 存图片标识（跨设备丢图，省 1.5–2 天）vs zip 打包图片（参考版语义）；是否做内置图片网格（建议不做，参考版自己也是 TODO） | 4.5–8 |
| 3. 背景透明度 | 技术简单，但单独实现无视觉效果：参考版/上游的 alpha 只作用于背景图层，纯色背景下不可见 | 是否与第 2 项捆绑实现（推荐捆绑，滑条 0–100 默认 100）；若坚持单独做需接受「纯色下无变化」 | 0.5–1（随第 2 项） |
| 4. 暗色状态栏图标 | 可直接实现。改动集中在阅读器状态栏覆盖层，与全局 SystemBarBinder 的交互需小心 | 默认值与应用时机：建议照参考版 日=true/夜=false、仅工具栏隐藏时生效；显示值建议照上游取「当前模式」值（参考版面板有一处日/写不一致小 quirk） | 1.5–2 |

总计：约 9.5–15.5 人日。建议分两批：第一批第 1+4 项（4.5–6.5 人日，风险低）；第二批第 2+3 项（5–9 人日，依赖导出格式决策）。

## 二、参考版（legado-with-MD3）四项行为的精确语义

### 2.1 数据模型：一份样式快照含日/夜/(EInk) 三套背景字段

`…/ui/book/read/ReadBookContract.kt:74-118` `data class ReadBookStyleConfig`（面板入参）：
- `:77` `val bgAlpha: Float = 1f`（契约默认占位；实际值来自 Config，见 2.3）
- 日：`bgType=0`、`bgStr="#EEEEEE"`；夜：`bgTypeNight`、`bgStrNight="#000000"`；EInk：`bgTypeEInk`、`bgStrEInk="#FFFFFF"`；`darkStatusIcon=true` / `darkStatusIconNight=false` / `darkStatusIconEInk=true`；另有 `isDayBgImage = bgType != 0` 等派生。

`…/help/config/ReadBookConfig.kt` 持久化 Config（主题列表即其 JSON 数组）：
- `:537-538` `bgStr="#EEEEEE"`（白天背景）、`bgStrNight="#000000"`（夜间背景）；`:547` `bgStrEInk="#FFFFFF"`
- `:548` `bgAlpha: Int = 100`（背景透明度，0–100）
- `:549-550` `bgType` 注释「0:颜色, 1:assets图片, 2其它图片」，`bgTypeNight` 同语义
- `:552-554` `darkStatusIcon` 注释「白天是否暗色状态栏」=true / Night=false / EInk=true
- `:728-737` 序列化键：bgStr/bgStrNight/bgStrEInk/bgAlpha/bgType/bgTypeNight/darkStatusIcon*（备份、导出、导入同一套 JSON）
- `:807-817` `currentModeValue`：按当前模式（日/夜/EInk）读写字段的统一入口
- `:956-957` `withCurBg(bgType, bg)` → `ReadStyleResolver.withCurrentBackground`（按当前模式写背景）
- `:965-980` `resetToDefaults` 会连同 bgType/bgStr/bgTypeNight/bgStrNight 一起复位

模式解析 `…/help/config/ReadStyleResolver.kt`：
- `:27-32` `isNightThemeCompat`：themeMode "1"→日、"2"→夜、否则跟系统
- `:34-35` EInk：appTheme=="4"；`:37-41` ReadStyleMode 三枚举
- `:48-59` `currentMode/isNightTheme`，含会话级覆盖 `isDarkThemeOverride`（`…/model/ReadSessionState.kt:19-21`，注释明确「仅当前阅读会话内有效，不参与持久化」）
- `:84-93` `currentBackground` 按模式取 (bgType, bgStr)；`:95-122` `backgroundPath`：bgType!=2 → null（颜色/内置图）；裸文件名 → `<externalFiles>/bg/<name>`；否则绝对路径/content 路径或 assets 归一化
- `:141-178` `currentBackgroundDrawable`：type0 解析颜色；type1 从 assets `bg/` 解码并 resize；type2 从文件解码并 resize；捕获 OOM；失败回落纯色 surface

### 2.2 面板 UI（BgTextConfigSheet）四项各自的行为

`…/ui/book/read/sheet/BgTextConfigSheet.kt`（311 行）：
- `:70-80` 派生值：`darkStatusIcon = styleConfig.darkStatusIcon`（:71，注意是「日」值，见 2.4 quirk）；`bgAlpha = styleConfig.bgAlpha`（:72）；`dayBgColor = bgType==0 ? parse(bgStr) else 0`，解析失败默认 0xFFEEEEEE（:73-76）；`nightBgColor` 同构默认 0xFF000000（:77-80 区域，nightBgColor/dayBgImage/nightBgImage 见 :76-83）
- 背景色（日夜双色）：`:150-158` `TinyColorModeSettingItem` = 日/夜胶囊开关 + 色块；`:192-209` 打开 ColorPickerSheet，选定后按胶囊的 isNight 写 `BgStrNight`+`BgTypeNight(0)` 或 `BgStr`+`BgType(0)`（选色即强制回到颜色模式）。胶囊的日/夜是面板内独立切换，与 App 当前模式无关。
- 背景图片：`:160-176` `TinyBgImageModeSettingItem` = 日/夜两张图片卡（可展开），`onClearImage` 复位 `BgType(0)+BgStr("#EEEEEE")` / `BgTypeNight(0)+BgStrNight("#000000")`；选图经 `onSelectImageForMode(isNight)`（:59-68 签名）→ `…/ui/book/read/ReadBookRouteScreen.kt:286-297` 系统选图器（"image/*"）+ `pendingReadStyleImageIsNight` 记录目标模式 → `:451-457` effect 触发 → `…/ui/book/read/ReadStyleDelegate.kt:255-271` `applyBackgroundImageForMode`：`saveBackgroundImage`（:319-324 contentResolver 流式拷贝）→ `gateway.setCurrentBackgroundImageForMode(path, isNight)` → `UpdateBackground`。落盘：`…/data/repository/ReadStyleRepository.kt:106-120` `<externalFiles>/bg/<baseName>_<System.currentTimeMillis>().<ext>`（默认 read_bg.jpg），返回绝对路径；写库 `…/data/repository/ReadBookStyleConfigRepository.kt:294-303`：`if (isNight) copy(bgTypeNight=2, bgStrNight=path) else copy(bgType=2, bgStr=path)`。
- 背景透明度：`:178-186` `TinySliderSettingItem`，`valueRange = 0f..100f, steps = 99`（即 0–100 整数、步进 1），`onValueChange → ConfigUpdate.BgAlpha(it.toInt())`；入库 `ReadBookStyleConfigRepository.kt:394` `mutateEffective { copy(bgAlpha = value) }`（分享布局时写 shareConfig，否则写当前样式）。
- 暗色状态栏图标：`:142-148` `TinySwitchSettingItem` → `ConfigUpdate.StatusIconDark`；`ReadBookContract.kt:1846-1851` 注释明确「唯一生效路径 setLightStatusBar(curStatusIconDark())，见 ReadBookController:318」，只发 `UpdateSystemUi`；入库 `ReadBookStyleConfigRepository.kt:427-428` `mutateCurrentStyle { withCurStatusIconDark }`（按当前 App 模式写日/夜/EInk 之一，`ReadBookConfig.kt:914-918`）。
- `:188` `// TODO: Add background image grid from assets`——参考版自己未实现内置图片网格（上游原版有，见第三节）。
- `:107-137` 动作卡 编辑/删除(styleSelect>=5)/恢复/导入/导出；`:225-273` 恢复=预设选择对话框（DefaultData.readConfigs → ApplyPresetTheme）。

### 2.3 背景图片的渲染、透明度作用层与性能处理

- 模式→背景值：`ReadBookRouteScreen.kt:593-613` 按 `isEInkMode/isDarkTheme` 取 backgroundType/Value；`usesImageBackground = bgType != 0`；图片模式下 placeholder 用 surface 色，纯色模式解析失败回落（非 EInk 深色→黑，否则白）；`readerSurfaceColor = 图片 ? meanColorArgb ?: placeholder : 纯色`。
- 透明度作用层：`…/feature/reader/core/model/ReaderBackgroundAlpha.kt:4` `readerBackgroundAlpha(percent) = (percent/100f).coerceIn(0f,1f)`；`ReadBookRouteScreen.kt:680-697` 注释「背景由画布自己负责……画布可见时一律让出根层，否则每个翻页帧都要重画一次未压缩的全屏背景位图」，根层 `ReaderBackgroundSurface(backgroundImage, backgroundImageAlpha=readerBackgroundAlpha(bgAlpha))`；`:704-713` `ReaderCanvasSurface(backgroundColor=readerSurfaceColor, backgroundImage, backgroundRevision, backgroundImageAlpha)`。页面绘制 `…/feature/reader/ReaderCanvasSurface.kt:2409-2417` `drawPageBackgroundImage`：bounds=全屏，`image.alpha = (alpha.coerceIn(0f,1f)*255)`，注释「页面本体与仿真折页的纸背共用」。
- 即：alpha 乘在「背景图层」上。纯色背景下页面底色为不透明均值/解析色，alpha 无视觉变化（与上游 LayerDrawable 机制一致，见 3.2；我方代码注释也持此理解：`flutter_legado/lib/src/screens/reader_theme_screen.dart:21-22`「bgAlpha 在参考版仅作用于背景图，我方无背景图故不涉及」）。
- 性能：解码即 resize 到视图尺寸（`ReadStyleResolver.kt:141-178`，含 inSampleSize 与 OOM 捕获，`ReadSessionState.kt:31-39` loadBackground(width,height) + getMeanColor）；均值色提取供占位/根层（`ReadSessionState.kt:31-39`）；异步加载带 generation 计数取消（`…/ui/book/read/ReadBookController.kt:2802-2818`，状态 `:3299-3301` ReaderBackgroundState(drawable, meanColorArgb, revision)）；页面快照位图池按 `backgroundArgb/backgroundImageIdentity/backgroundImageAlpha` 键控命中免重录（`ReaderCanvasSurface.kt:2298-2311, :2348+`）；过渡动画 alpha（`:2964-2974`）。
- 平铺/拉伸：页面背景图按全屏 bounds 绘制（拉伸铺满，非平铺）；主题网格卡预览同样按模式渲染背景、AsyncImage FillBounds=stretch、仅预览（`…/ui/book/read/sheet/ThemeListContent.kt` 网格卡，前期已读，行为记录于调研笔记）。未发现针对阅读背景图的模糊（blur）处理——「无模糊」为已核对范围内结论。
- 备份/导出：主题列表整体存 `filesDir/readConfig.json`（`ReadStyleRepository.kt:33-36, :38-70` 原子写、GSON 数组）；全量备份文件列表含 readConfig.json（`…/help/storage/Backup.kt:94`），勾选「忽略阅读配置」时按 readPrefKeys 过滤（`…/help/storage/BackupConfig.kt:69,146,172,429,441-442`）。单主题导出=zip：config.json + 背景图文件 + 字体/规则，导出时把 bgStr 改写为裸文件名（`ReadStyleRepository.kt:122-154`）；导入时 type2 图片拷回 `<externalFiles>/bg`（`:271-287`）；分享=外层 zip 包单份 zip（`:161-174`）。删除主题时回收未引用背景图（`:72-104` getAllPicBgStr/clearBgAndCache）。

### 2.4 暗色状态栏图标的语义、默认与生效路径

- 语义：`darkStatusIcon=true` 表示状态栏图标用深色（配浅色背景）；生效实现 `…/utils/ActivityExtensions.kt:112-122` `setLightStatusBar(isLightBar)`：API R+ 走 insetsController `APPEARANCE_LIGHT_STATUS_BARS`（true ⇒ 深色图标）。
- 默认：日=true、夜=false、EInk=true（`ReadBookConfig.kt:552-554`）。
- 生效时机：`ReadBookController.kt:1901-1905`——工具栏隐藏时用 `curStatusIconDark()`（当前模式值，`ReadBookConfig.kt:920-925`）；工具栏显示时改按菜单条背景亮度 `ColorUtils.isColorLight(resolvedMenuBgColor)`（`ReadBookConfig.kt:154-178`，readBarStyle==1 跟随阅读背景时图片取均值色）。
- 设置入口：面板开关（2.2），写入按当前模式（`withCurStatusIconDark`）。
- Quirk（已确认）：面板开关的「显示值」取日字段（`ReadBookViewModel.kt:1946` `darkStatusIcon = dur.getDarkStatusIcon()`，getDarkStatusIcon 返回日值 `ReadBookConfig.kt:946` 区域），而「写入」按当前模式——夜间模式下显示与写入目标不一致。上游原版对话框显示的是当前模式值（`legado-upstream …/ui/book/read/config/BgTextConfigDialog.kt:236` `isChecked = curStatusIconDark()`），语义更自洽。我方实现建议取上游语义。

## 三、上游原版（legado-upstream）做法与我方差异

### 3.1 数据与设置入口（与参考版同源，字段语义一致）

- `…/help/config/ReadBookConfig.kt`：`:457-460` bgAlpha getter/setter；`:912` `bgAlpha: Int = 100`；`:916-918` darkStatusIcon 日=true/夜=false/EInk=true；`:1096-1106` `setCurStatusIconDark/getCurStatusIconDark` 按 AppConfig 模式分派；`:1124-1140` `setCurBg(bgType, bg)` 按当前模式写 EInk/夜/日字段；`:1161` `curBgDrawable(width, height)`；`:1246-1252` 序列化含全部四项字段。
- 对话框 `…/ui/book/read/config/BgTextConfigDialog.kt`：
  - 背景图两个来源：`:228-230` assets `bg/` 内置图网格（`BgAdapter`，点击 `…/ui/book/read/config/BgAdapter.kt:43` `setCurBg(1, it)`）；`:219-226` 图标按钮 → `:101-103` 系统选图器（HandleFileContract.IMAGE）→ `:717-780` `setBgFromUri`：http(s) 下载或本地 uri，均存 `<externalFiles>/bg/<md5>.<ext>`（支持 `.9.png` 双扩展名，:736-737、:761-762），再 `setCurBg(2, fileName)`（:748、:773）。
  - 颜色选择：`…/ui/book/read/ReadBookActivity.kt:2582` `setCurBg(0, "#hex")`。
  - 透明度：`:251` `sbBgAlpha.progress = bgAlpha`、`:397` SeekBar 监听（SeekBar 即 0–100 进度）。
  - 暗色状态栏图标：`:236` 显示当前模式值；`:283-285` 切换 → `setCurStatusIconDark(isChecked)` + `ReadBookActivity.upSystemUiVisibility()`。
  - 恢复预设：`:275-281` selector 选预设 → `durConfig = defaultConfigs[i].copy()` + EventBus。
- 长按入口：`…/ui/book/read/config/ReadStyleDialog.kt:240` 缩略图 `item.curBgDrawable(100, 150)`；`:258-262` `onLongClick → showBgTextConfig(position)`（先选中再开对话框）。

### 3.2 渲染与透明度的原版机制（与参考版 Canvas 方案的关键差异）

- `…/ui/book/read/page/PageView.kt`：`:111` 调 `upBg()`；`:334-341` `upBg()` 设根视图背景为 `LayerDrawable`，底层 `:337` `ReadBookConfig.bgMeanColor.toDrawable()`、上层为当前背景 drawable（均值色在 `ReadBookConfig.kt:291-300` `upBg` 中由 `curBgDrawable` 结果提取：BitmapDrawable 取位图均值色、ColorDrawable 取色值，`:222` bgMeanColor 字段）；`:347-348` `upBgAlpha()`：`ReadBookConfig.bg.alpha = (bgAlpha/100f*255).toInt()`——alpha 只加在上层。
- 推论（原版语义，已核源码）：纯色背景下上层与底层同色，alpha 降低时透出的是同色底层 → 视觉无变化；alpha 仅在图片/透明背景（或 .9.png）下有实际意义。这解释了参考版为何把 bgAlpha 归入「背景图」语义。
- 与参考版差异：原版是 Android View 体系（LayerDrawable + 根视图 alpha），参考版是 Compose Canvas（位图池 + 均值色占位 + 画布/根层分工）；两者字段语义、默认值、导出 JSON 完全同源。

### 3.3 与我方的总体差异

我方为 Flutter widget 渲染（无 Canvas 位图池），主题持久化在 Dart SharedPreferences（参考版/上游在 Kotlin 侧 readConfig.json / DurConfig），备份走 Rust DB + Dart 注入 appPrefs（见第四节）。四项设置在原版的「按当前模式分字段」语义（setCurBg/setCurStatusIconDark/currentModeValue）是我方对齐的核心参照。

## 四、我方现状（legado/flutter_legado）

### 4.1 阅读页渲染：纯色、无背景图能力

- 根：`lib/src/screens/reader_screen.dart:1344-1345` `Scaffold(backgroundColor: state.backgroundColor)`。
- 页：`lib/src/widgets/reader/reader_text_content.dart:44,112,170-171` 每页 `Container(color: backgroundColor)`；`lib/src/widgets/reader/reader_page_view.dart:1184`（测量）、`:2419`、`:2731`（分页页）、`:2471`（`ReaderTurnView(backPageColor: state.backgroundColor)` 翻页背面）全部消费同一 `state.backgroundColor`。
- 即：整条链路只有一个不透明 ARGB 色值，没有任何图片背景层、没有 alpha 概念、没有均值色提取。`state.backgroundColor` 为单值 Color，日/夜切换靠重解析（4.3）。

### 4.2 主题数据结构与持久化

- 模型 `lib/src/models/reader_theme.dart`：`:74-101` `ReaderThemeStyle` 仅 `backgroundColor`（int ARGB，:78 默认 0xFFFFFFFF、:101）、`textColor`（:79，0=按背景明暗自动）、`bgImage`（:91 默认 ''，:133）；`:14-16` 文件头注释明确「我方阅读页当前没有背景图能力（仅有背景色），故 bgImage 字段仅做导入/导出透传占位，应用主题时忽略」。无夜间背景、无 bgAlpha、无 darkStatusIcon 字段。`:26` `kReaderThemeSchemaVersion = 1`。`:198-212` toJson / `:246-267` fromJson（缺字段走默认，天然向前兼容新增字段）。`:323` `presetBackgroundIndex`（背景色命中预设表返回索引）。
- 存储 `lib/src/services/reader_theme_service.dart`：`:28` `reader_theme_list`（自建主题 JSON 数组）、`:31` `reader_theme_current_id`、`:34` `themeGridColumns`、`:45` `reader_builtin_theme_overrides`（内置主题内容覆盖）；全部 SharedPreferences，不进 Rust（`:1-15` 文件头注释）。
- Notifier `lib/src/providers/reader/reader_theme_notifier.dart`：`:248-261` `updateThemeStyle`（改样式即落盘）、`:350-389` `applyPresetToTheme`、`:397-407` `restoreDefaults`。
- 面板 `lib/src/screens/reader_theme_screen.dart`：`:674-689` 长按=应用+开面板（对齐参考版）；`:710-847` 面板=标题/名称/六动作卡（编辑/删除/恢复/导入/导出/分享）+ 仅一行背景色编辑（`:823-838`）；`:12-25` 文件头差异说明明确承认「参考版的深色状态图标/背景图/背景透明度/日夜双色背景我方无对应能力，未实现……日夜切换钮未实现」。`:1709-1729` 网格卡为「背景色+文字色样张」（无图预览）。
- 导入/导出：`:33` 已 import file_picker，但 `:374-398` 仅允许 `.json`；`:430-470` 导出/分享=纯 JSON（Share.shareXFiles），无图片打包——与参考版 zip（config.json+图片）不同。

### 4.3 背景解析与日/夜现状（部分实现：仅「默认值随主题」）

- 预设表 `lib/src/providers/reader/reader_state.dart:71-87`：white/green/brown/eyeProtect/dark(0xFF1A1A1A)。
- 解析 `:89-118` `resolveReaderBackground`：显式自定义（`reader_bg_use_custom`+`reader_custom_bg_color`）> 显式预设索引（`reader_bg_color_index`）> 主题默认（深色→纯黑 0xFF000000，亮色→白）。注释明确「用户显式选择过的背景一律保留，不随主题切换变化」。
- 应用 `lib/src/providers/reader/reader_notifier.dart`：`:138-178` 加载时解析；`:112-123` `ref.listen(themeNotifierProvider)` 主题模式变化 → `:180-213` `reapplyBackgroundForCurrentTheme`（显式自定义/显式索引直接 early-return，只有「从未显式设置」才随主题重解析）。
- 主题应用侧 `lib/src/screens/reader_theme_screen.dart:1083-1116`：改主题背景色 → `_applyThemeBackgroundIfCurrent` 命中预设走 `updateBackgroundColor(预设色)`、否则走 `updateCustomBackgroundColor`——即命名主题的背景被写入「用户显式选择」链路，之后主题切换不会再用主题值重解析（与日夜双色需求冲突点，见 5.4）。
- 日/夜切换入口：阅读器底栏夜间 FAB `lib/src/widgets/reader/reader_bottom_bar.dart:248-275`（`toggleDayNight` 切全局 ThemeMode + `updateBackgroundColor(white/dark)` 同步预设背景，注释「贴近原版日/夜配置桶切换观感」）；阅读设置面板月亮按钮 `lib/src/widgets/reader/reader_settings_sheet.dart:652-703`（dark↔white 预设一键切换）。主题列表页无日/夜切换钮（reader_theme_screen.dart:22 自述）。
- 高级配置分桶先例：`lib/src/screens/reader_config_panel_data.part.dart:6` `ReaderAdvancedConfig`（前缀 `reader_adv_`），`:372` 已有 `reader_layout_day_`/`reader_layout_night_` 前缀分桶、`:388-394` `reader_layout_is_night`——但背景色本身不在分桶内（走 `reader_bg_color_index` 单值）。

### 4.4 状态栏图标现状：全局单点、与主题无关

- `lib/src/services/system_bar_service.dart:19-86` `SystemBarService.apply`：`:34-35` 图标明暗由 `appBarColor` 亮度推算，`:58-63` 写 `statusBarIconBrightness/statusBarBrightness`，并经 MethodChannel 同步原生（:72-84）。
- 调用单点 `lib/src/widgets/system_bar_binder.dart:11,51`（app.dart 挂载，全局主题驱动）；阅读器自身不设状态栏图标样式（`lib/src/screens/reader_screen.dart:529-531` 只处理 hideStatusBar/hideNavigationBar 的 overlay 显隐）。
- 即：「暗色状态栏图标」目前完全跟随全局 AppBar 颜色，无按主题/按模式的能力。

### 4.5 既有相关能力（可复用/需协调）

- 壁纸图片存储范式 `lib/src/services/theme_background_image_store.dart:1-23`：md5 命名 + 按槽位分目录、偏好存 Support 目录相对标识（iOS 容器路径不可迁移）、32MB 上限 + 解码校验、`.9.png` 双扩展名、cleanupOrphansSync 回收孤儿——背景图存储可直接复用此范式。
- 应用级 AMOLED：`lib/src/constants/pref_keys.dart:318` `themeAmoled`；`lib/src/providers/ui_settings/ui_settings_notifier.dart:256,626-627,910-913`（全局主题引擎参数，作用于 App 主题而非阅读器）。
- 阅读背景「纯黑」：仅存在于 `resolveReaderBackground` 深色默认（reader_state.dart:95-97,113-117），对齐参考版实测截图；与「夜间主题背景色」是两回事（前者是未显式设置时的默认，后者是主题数据字段）。
- 备份链路：`lib/src/services/restore_ignore_prefs.dart:14` `appPrefs` 注入键、`:112-113` `readPrefKeys`、`:157` `reader_bg_color_index`、`:174-183` 主题库四键已登记（随备份往返、受「忽略阅读配置」过滤）。新增 pref 键必须同步登记。
- Rust 侧：`lib/src/services/rust_api.dart:189-238` `_injectReadBookConfig` 向 Rust 注入 JS 书源可见的 readBookConfig JSON：`:199-204` bgStr 由预设索引映射；`:210` `'bgType': bgIndex`（注意：此处 bgType 实际传的是预设索引，与原版 0/1/2 语义不一致，属既有偏差）；`:224` `'darkStatusIcon': !isDark`（仅 JS 可见）。Rust 侧仅内存存储（rust config_api.rs RwLock），主题持久化完全不经过 Rust。

### 4.6 环境检查

- `flutter_legado/analysis_options.yaml` 存在（静态分析配置齐备）。按本次任务只读约束未运行 `dart analyze`/`flutter test`，项目静态健康度未评估——「未确认」，建议实现批次开工前先跑一次基线。

## 五、实现方案

### 5.1 数据结构变更（models/reader_theme.dart）

`ReaderThemeStyle` 新增（均带默认值，fromJson 缺字段自动回落，旧 JSON 零成本兼容）：
- `nightBackgroundColor`（int?，null=未设置→继承日间色，见 5.4 迁移决策）
- `bgAlpha`（int，0–100，默认 100；对齐 ReadBookConfig.kt:548）
- `darkStatusIconDay`/`darkStatusIconNight`（bool?，默认 true/false；对齐 :552-553；EInk 我方无该模式，不做）
- 背景图：复用/改造现有 `bgImage` 占位字段为真实能力，建议拆 `dayBgImage`/`nightBgImage`（存 Support 相对标识或空串=颜色模式），或引入 `bgType`（0=颜色,2=文件；1=assets 不做）+ `bgStr` 双字段完全对齐参考版键名（利于将来与参考版 JSON 互认）。
- `kReaderThemeSchemaVersion` 升 2（reader_theme.dart:26，导入仅提示不拒绝，语义不变）。

### 5.2 需要改动的文件（我方）

1. `lib/src/models/reader_theme.dart`——字段、toJson/fromJson、normalized、presetBackgroundIndex 兼容。
2. `lib/src/services/reader_background_image_store.dart`（新建）——照 theme_background_image_store.dart 范式：md5 命名、Support 相对标识、大小/解码校验、孤儿回收；另存「阅读背景图」槽位目录。
3. `lib/src/providers/reader/reader_state.dart`——`resolveReaderBackground` 增加「命名主题日夜双色」解析路径与模式入参；ReaderState 增 `backgroundAlpha`、`statusBarIconDark`（或并入现有字段）。
4. `lib/src/providers/reader/reader_notifier.dart`——主题应用/重解析：区分「主题显式背景」与「用户手动显式背景」（现 reapplyBackgroundForCurrentTheme 的 early-return 规则会冻结主题背景，见 5.4）；主题模式切换时按新模式的日/夜色重应用。
5. `lib/src/screens/reader_theme_screen.dart`——面板增：日/夜色胶囊（对齐 TinyColorModeSettingItem）、日/夜图片卡（选图/清除复位）、透明度滑条（0–100）、暗色状态栏图标开关；网格卡预览支持图片与当前模式色；（可选）列表顶行日/夜切换钮。
6. 阅读渲染层 `lib/src/screens/reader_screen.dart`、`lib/src/widgets/reader/reader_page_view.dart`、`reader_text_content.dart`、`turn/`——背景图层：纯色路径不变；图片路径需解码（cacheWidth 限尺寸）+ 页面/根层绘制 + alpha；翻页动画 `backPageColor`（reader_page_view.dart:2471）与滚动模式需同步背景；文字色自动判定（textColor=0 按背景明暗）在图片模式下需均值色或固定回落策略。
7. 状态栏：阅读器进入时按主题 `darkStatusIcon*` 覆盖 `SystemChrome.setSystemUIOverlayStyle`（或扩展 SystemBarService 支持「阅读器临时覆盖」），退出恢复全局（system_bar_binder.dart:51 单点）；与 hideStatusBar 设置（reader_screen.dart:529-531）协调。
8. `lib/src/services/restore_ignore_prefs.dart`——若引入新 pref 键（如自定义背景图标识）须登记进 readPrefKeys（:113 起）。
9. `lib/src/services/rust_api.dart:189-238`——可选：注入 JSON 补 night 字段/修正 bgType 语义偏差（:210）；非必需（JS 书源不消费这四项）。
10. 测试：`test/` 下 codec 迁移、resolveReaderBackground 日夜矩阵、面板 widget 测试、状态栏覆盖测试。

Dart-Rust 接口：四项设置均不需要新增 FFI 接口——主题持久化在 Dart SharedPreferences（reader_theme_service.dart:1-15），渲染全在 Flutter 侧。Rust 唯一触点是最多更新注入 JSON（5.2 第 9 条，可选）。

### 5.3 备份/导出/导入

- 备份：主题存 pref JSON，新增字段随 `reader_theme_list` 自动往返；「忽略阅读配置」过滤已覆盖主题键（restore_ignore_prefs.dart:174-183）。背景图文件本体不在备份内——若走「JSON 存标识」方案，跨设备恢复后图片缺失需按「无图回落纯色」处理（theme_background_image_store 已有同类回落语义可参照）。
- 导出/分享（决策点 D1）：方案 a=保持纯 JSON（图片以路径/标识透传，跨设备丢图，改动小）；方案 b=对齐参考版 zip（config.json+图片文件，bgStr 改裸文件名，导入拷回——参考版 ReadStyleRepository.kt:122-154,271-287 全套语义，另需引入 archiver 类依赖与 zip 读写，约 +1.5–2 人日）。

### 5.4 数据迁移与旧主题兼容

- 旧主题 JSON 无新字段：fromJson 默认回落，夜间背景未设置 → 建议解析为「继承日间色」（行为与现状完全一致）；若决策为「夜间默认纯黑」（参考版 :538 语义），所有旧主题在深色模式下外观突变——不推荐默认如此。
- 「显式选择冻结」规则冲突：现状用户显式选过背景后，主题切换不再改背景（reader_notifier.dart:198-204 early-return）。引入日夜双色后需区分三种来源：用户手动显式（保留冻结）、命名主题背景（随主题+模式重解析）、主题默认（随主题）。建议给 `reader_bg_use_custom`/`reader_bg_color_index` 链路加「来源=主题」标记，或主题应用时改走独立的「主题背景通道」而不写用户显式键。这是第 1 项最大的逻辑改动点。
- 内置主题钉死规则不变：内置主题背景色不可改（reader_theme_screen.dart:23-25），但「恢复→应用预设」可整份替换（含新字段），builtinOverrides 链路（reader_theme_service.dart:142-195）天然兼容。

### 5.5 工作量估算（人日，含自测）

| 项 | 明细 | 估算 |
|---|---|---|
| 1 日夜双色 | 模型+codec+迁移 0.5–1；解析/应用链路（含来源标记重构）1；面板日/夜胶囊+列表切换钮 1；网格卡预览 0.5；测试 0.5–1 | 3–4.5 |
| 2 背景图片 | 存储 service 1；模型 0.5；渲染层（解码缓存/页面+翻页+滚动模式/文字色自动）2–3；面板图片卡+选图 1；网格卡图预览 0.5；导出方案 a 0.5 / b 2；测试 1–1.5 | 4.5–8 |
| 3 透明度 | 模型+滑条+图片层 alpha（随第 2 项渲染层） | 0.5–1 |
| 4 暗色图标 | 模型+面板开关 0.5；阅读器状态栏覆盖/恢复+hideStatusBar 协调 1；测试 0.5 | 1.5–2 |

### 5.6 主要风险

- 翻页性能：我方每页 `Container(color)`（reader_text_content.dart:170-171）是 widget 树绘制，图片背景若逐页解码会随页数放大；需单次解码（cacheWidth 限到视口尺寸）+ 共享 ImageProvider/RepaintBoundary。参考版为此做了位图池+generation 取消（ReaderCanvasSurface.kt:2298-2311、ReadBookController.kt:2802-2818），我方不必照搬但必须避免每帧重解码。滚动模式多页纵向堆叠：逐页贴图会重复，需决策「整屏一层」还是「逐页」；翻页动画背面色（reader_page_view.dart:2471）要同步。
- 纯黑覆盖与显式冻结规则：见 5.4，处理不当会出现「改了主题夜间色不生效」或「主题背景覆盖用户手动选择」两类回归。
- 与应用级 AMOLED/全局壁纸的关系：阅读器背景不透明时盖住全局壁纸（ThemeBackgroundLayer），无冲突；但第 3 项若被用户期待为「透出壁纸」则语义完全不同——参考版/上游 alpha 只作用于阅读背景图层自身，建议维持原义并在文案中说明。
- 状态栏全局单点：SystemBarBinder 统一同步（system_bar_binder.dart:11-51），阅读器临时覆盖后必须在退出/主题变化时恢复，否则污染其它页面；与 immersive/hideStatusBar 分支（reader_screen.dart:529-531）交互需测。
- 导出兼容：方案 a 下分享的主题在别的设备丢图；与参考版 zip 格式互不兼容（我方解析不了 zip，参考版也读不了我方 JSON——现状即如此，非新增回归）。
- 既有偏差顺带修正机会：rust_api.dart:210 `'bgType': bgIndex` 语义错位，若第 2 项落地可顺带对齐（非必需，JS 书源不消费）。

## 六、可直接实现 vs 需用户决定

可直接实现（决策点均为小默认值，附推荐）：
- 第 1 项 日夜双色背景。决策 D2：旧主题夜间色默认=继承日间色（推荐，零行为变化）还是参考版式纯黑。
- 第 4 项 暗色状态栏图标。决策 D3：默认值照参考版 日=true/夜=false（推荐）；显示值照上游取当前模式（推荐，规避参考版日/写不一致 quirk，2.4）；生效时机照参考版「工具栏隐藏时用主题值、显示时随菜单条亮度」（ReadBookController.kt:1901-1905）。

需用户先决定（结构性）：
- 第 2 项 背景图片。决策 D1：导出/分享格式 a) 纯 JSON 透传图片标识（省 1.5–2 人日，跨设备丢图）vs b) zip 打包图片（参考版语义）。推荐：若「分享主题」是常用场景选 b，否则先 a 后补 b。决策 D4：是否做 assets 内置图片网格——建议不做（参考版自己留 TODO，BgTextConfigSheet.kt:188；上游有 BgAdapter，若将来要可直接移植清单）。
- 第 3 项 背景透明度。决策 D5：单独做无视觉效果（纯色背景下 alpha 不可见，原版/参考版机制决定，3.2/2.3），建议与第 2 项捆绑、滑条 0–100 默认 100（BgTextConfigSheet.kt:178-186 语义）。若用户坚持单独交付，需接受「仅在设置了背景图后才可见」。

## 七、未确认项

- 我方项目静态健康度：按只读约束未运行 `dart analyze`（analysis_options.yaml 已确认存在），基线诊断数未评估。
- 参考版主题网格卡预览的 AsyncImage/FillBounds 细节为前期通读记录（ThemeListContent.kt），本次未逐行复核行号。
- 上游 `curBgDrawable(width,height)`（ReadBookConfig.kt:1161）内部的解码/缩放细节未展开阅读；原版背景图是否模糊处理：未发现相关代码，按「无」处理。
- 参考版纯色背景下 `modifier.background(background)` 是否也乘 alpha：未逐行复核 ReaderCanvasSurface.kt:2763 区域；但均值色占位层+我方注释（reader_theme_screen.dart:21-22）与上游 LayerDrawable 机制（3.2）均支持「alpha 仅对图片层有视觉意义」的结论。

---

编写：调研子代理 ｜ 2026-12-27
