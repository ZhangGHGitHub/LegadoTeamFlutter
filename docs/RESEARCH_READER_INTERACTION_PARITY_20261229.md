# 阅读页三处交互调研：正文长按菜单 / 章节跳转 / 自动翻页

> **阅读提示（主代理 2026-12-29 补注）**：本文是改动之前的调研快照。其中各节「我方」的描述（字段名、存储键、行号和行为）反映的是 2.0.541 及更早版本的实现。自动翻页已经在 2.0.542 改成参考版的形态，第三节的「3.3 我方」和「3.4 差异」表中「我方」一列不再代表当前代码；当前的做法以 `CHANGELOG.md` 的 2.0.542 条目和后续计划文档的记录为准。正文长按菜单和章节跳转尚未改动。
>
> **基准更新（主代理 2027-01-01 补注）**：从 2027-01-01 起，对照基准改为参考版最新正式版 3.26.34 的默认设置（用户 2026-12-29 决定），参考版源码的本机克隆已同步到 3.26.34 的发布标签。本文对参考版的描述依据的是 3.26.19 的源码，两版之间是否有变化，要在实现每一步之前重新核对。另外，此前在设备上采集的参考版界面是在菜单设置被修改过的状态下得到的，不能代表参考版的默认样式；默认样式下的采集结果见 `RESEARCH_REF_32634_DEFAULT_MENU_20270101.md`。

日期：2026-12-29
调研范围（只读）：参考版 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`、Android 原版 `D:\OH-WorkSpace\LegadoTeam\legado-upstream`、我方 `D:\OH-WorkSpace\LegadoTeam\legado`（Flutter 在 `flutter_legado\lib`）。
证据截图线索（来源 `docs\evidence\batch_2.0.521_acceptance`，仅作线索，结论以源码为准）：
- `61_reader_long_press.png`：我方长按后页面仍是纯正文，未见任何菜单或选区（与源码核实时需确认是长按未触发还是截图时机问题）。
- `60_reader_menu_open.png`：我方阅读菜单为底部圆角卡片，内有章节进度条（含 2/3、67% 等）与 5 个图标按钮。
- `62_reader_toc_chapter_jump.png`：我方目录是**全屏页面**（顶部返回+章节标题+3/3、搜索图标、⋮；下方 目录/书签/标注 三个 Tab；章节高亮行；右下角悬浮圆按钮）。
- `64_reader_auto_page_turn.png`：我方自动翻页时底部浮出一条胶囊：`自动翻页 − 10 秒 ＋ | 列表、停止、手机(图标)`。
- `67_ref_reader_menu.png`：参考版菜单是悬浮在正文上的**圆形深色图标按钮横排**（全文搜索/自动翻页/目录/朗读/设置），左下角显示书名+章节名，底栏有进度显示（1/14 0.0%）。
- `68_ref_toc.png`：参考版目录是**底部弹层**：顶部拖柄；封面+书名+当前章+`1 / 999`；来源；四个 Tab（信息/目录/书签/笔记）；搜索框“搜索章节…”+ 替换图标 + `#` 图标 + 排序图标 + ⋮；章节列表带字数。
- `69_ref_auto_turn.png` / `69b_ref_auto_turn_running.png`：参考版自动翻页运行时看不出常驻浮条（仅正文，底栏书名与 1/14 0.0% → 2/14 0.0%）。

---

## 一、正文长按菜单

### 1.1 参考版（legado-with-MD3）

#### 选区与手势（实现方式）
- 参考版阅读正文是 Compose Canvas 自绘（`ReaderCanvasSurface`），选区不是系统 `SelectionArea`，而是自定义选区模型。
- 相关模型文件：
  - `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3\app\src\main\java\io\legado\app\feature\reader\core\selection\ReaderSelection.kt`
  - `...\core\selection\ReaderSelectionBounds.kt`
  - `...\core\selection\ReaderSelectionCoordinates.kt`
  - `...\core\selection\ReaderSelectionDragState.kt`
  - `...\core\selection\ReaderSelectionLifecyclePolicy.kt`
  - `...\core\selection\ReaderSelectionMenuAnchor.kt`
  - `...\core\selection\ReaderSearchMatcher.kt`
- 长按判定：固定 600ms（注释写“旧 ReadView.longPressTimeout = 600L，不是平台 longPressTimeout”），阈值常量在 `ReaderCanvasSurface.kt:1881` 附近（`LONG_PRESS_TIMEOUT_MILLIS`）。长按成立后调用 `ReaderSelectionPolicy.startWord(page, x, y)` 选中**整词**（`ReaderCanvasSurface.kt:1084-1112`）。
- 长按成立会触发 `HapticFeedbackType.LongPress`（`ReaderCanvasSurface.kt:1108-1110`），并且长按一旦成立就吞掉抬手，不触发点击翻页（`ReaderCanvasSurface.kt:1088-1091` 注释与逻辑）。
- 长按成立时若 `!latestSelectionEnabled || latestAutoPageActive` 直接返回（即**自动翻页进行中禁用长按选区**）（`ReaderCanvasSurface.kt:1101`）。
- 拖动选区：
  - 长按后未越过拖选阈值时保持整词选区，只更新放大镜位置（`ReaderCanvasSurface.kt:1136-1153`，`ReaderSelectionDragState.update`）。
  - 越过阈值后按手指位置吸附到字符/行更新焦点端点；跨行、跨页可拖。
  - 拖动经过字符边界时触发 `HapticFeedbackType.TextHandleMove`（`ReaderCanvasSurface.kt:1225`）。
  - 存在放大镜（`selectionMagnifierSource`，`ReaderCanvasSurface.kt:1078/1104/1148-1150/1159-1160`）。
- 选区手柄（`ReaderCanvasSurface.kt:181-184, 1727-1838`）：
  - 造型：每端一个“竖线 + 底部小圆”的图钉式手柄。竖线沿选区首/末行矩形从 top 画到 bottom（圆头线帽，`StrokeCap.Round`），圆心在 `(x, bottom + radius)`（`ReaderCanvasSurface.kt:1783-1820`）。
  - 尺寸：圆半径 `SelectionHandleRadius = 7.dp`，描边 `SelectionHandleStrokeWidth = 2.dp`（`ReaderCanvasSurface.kt:181-182`）；颜色取选区色（`handleColor = selectionColor.copy(alpha = 1f)`，line 1758）；圆下带白色阴影（`setShadowLayer(4f*density, 0f, 2f*density, 0x40000000)`，line 1760-1765）。
  - 位置：首端在选区第一行矩形左边界，末端在最后一行右边界（按视觉端点 `visualStartEndpoint/visualEndEndpoint`，line 1821-1836）。
  - 命中热区：`28dp`（`handleHitRadius = 28f * density`，line 1028）；按手指到“竖线顶端—圆心”中轴线的最短距离判定（line 1044-1073）。
  - 拖动时整根手柄（竖线+圆）按同一偏移平移（固定 DOWN 时相对圆心的偏移，line 1166-1169、1786-1796），被拖动的那个手柄淡出（透明度动画 90ms 出/140ms 入，line 183-184、1730-1755），但手柄仍可作为触控区域拖动。
  - 选区外点击：若没有点中任一手柄热区，则清空选区并收起菜单，同时吞掉这次点击（line 1061-1082 `suppressTap = true`）。

#### 菜单内容、顺序、样式
- 菜单项模型：`ActionMenuItem(id, title, iconDrawable, intent, showState)`，`showState`：`0` 一级、`1` 折叠、`2` 隐藏（`ReadBookController.kt:3316-3349`）。默认 `showState = 0`（即全部为一级项）。
- 菜单项默认顺序（`ReadBookController.getActionMenuItems()`，`ReadBookController.kt:2153-2231`）：
  1. `menu_copy` —— 复制（`android.R.string.copy`）
  2. `menu_share_str` —— 分享
  3. `menu_browser` —— 浏览器
  4. `menu_aloud` —— 朗读
  5. `menu_bookmark` —— 书签
  6. `menu_mark` —— 笔记（`R.string.menu_mark`，zh-rCN 为“笔记”）
  7. `menu_dict` —— 字典
  8. `menu_replace` —— 替换
  9. `menu_edit` —— 编辑
  10. `menu_ai_clean` —— AI 净化
  11. `menu_ai_rewrite` —— AI 改写
  12. `menu_search_content` —— 全文搜索
  13. `menu_insert_bgm_before` —— 插入(前)
  14. `menu_insert_bgm_after` —— 插入(后)
  15. 其后追加系统 `Intent.ACTION_PROCESS_TEXT` 第三方条目（id=-1，标题取应用名，不参与配置排序）（`ReadBookController.kt:2183-2203`）。
- 用户可在 `textSelectMenuConfig`（JSON 数组，`SelectionMenuConfigItem(id, enabled, showState)`）中自定义顺序与分组；未配置时按上述默认顺序全部展示（`ReadBookController.kt:2204-2228`）。
- 若选区**包含章节标题**（`selection.includesTitle`），则过滤掉 `menu_mark`、`menu_ai_clean`、`menu_ai_rewrite` 三项（`ReadBookController.kt:573-577`）。
- 两种形态，由设置 `expandTextMenu`（“多行展示”，默认 `false`，`ReadSettings.kt:51`）切换：
  - 常规形态（`expandTextMenu = false`）：**单行横向浮条卡片**（Compose Popup），卡片内横向 `LazyRow` 依次摆放一级项（`showState==0`），右侧一条竖向分割线 + 一个图标按钮：若有折叠项则为 `⋮`（打开二级菜单），否则为设置齿轮（直接进入“编辑菜单项”）。卡片样式：`NormalCard`，`containerColor = surfaceBright`，`elevation = 6.dp`，`cornerRadius = 12.dp`（`TextActionSelectionMenu.kt:203-238`、`218-223`）。
  - 每个一级项：`Column`（可选 16dp 图标在上 + 4dp 间距 + 文案在下），文案 `labelMedium` 单行，图标大小 16dp；`showSelectMenuIcon`（“展示图标”，默认 `true`，`ReadSettings.kt:52`）控制是否显示图标（`TextActionSelectionMenu.kt:420-466`、`441-459`）。
  - 折叠项菜单（`MoreMenuView`）：点击 `⋮` 后弹出第二个 Popup 卡片，顶部是返回箭头行，其下为折叠项纵向列表（图标 20dp + 文案 12dp 间距），底部为“编辑菜单项”行（齿轮 + 文案 `edit_menu_items`）（`TextActionSelectionMenu.kt:257-307, 468-583`）。
  - 多行形态（`expandTextMenu = true`）：`MultiLineMenuView` 用 `FlowRow` 自动换行展示一级+折叠项，`maxHeight = 300.dp` 可纵向滚动，末尾有“编辑菜单项”行（`TextActionSelectionMenu.kt:166-190, 310-352`）。
- 菜单位置：跟随选区，用自定义 `TextMenuPositionProvider`（`TextActionSelectionMenu.kt:657-725`）：
  - 默认**贴在选区下沿展开**，并避开整个选区及末端选择柄：`x = startX`（选区首行左边），`y = endBottomY + cursorHandleClearance + textMargin`，其中 `cursorHandleClearance = 14.dp`（注释：选择柄圆心挂在行底下 7dp，直径再占 14dp），`textMargin = 4.dp`（line 677-699）。
  - 选区下方空间不够（`windowSize.height - endBottomY` 不够容纳卡片 + 4dp + 14dp + 12dp）而上边空间够时，改为**上翻**：`x = startX`，`y = startTopY - popupHeight + shadowPadding - textMargin`（line 686-697）。
  - 上下都放不下时仍贴选区下沿（line 698-699）。
  - 随后做水平/垂直边界夹取，水平边距 16dp（`marginHorizontal`），垂直边距 12dp（`marginVertical` / `constrainPositionY`，line 677-678、702-723）。
  - 遮罩：`shadowPadding = 12.dp`（菜单卡片外侧留白用于阴影，line 108）。
  - 弹出与收起动画：`SelectionMenuMotion.enter()/exit()`（`TextActionSelectionMenu.kt:163-164`，定义在 `...\ui\book\read\SelectionMenuMotion.kt`）。
  - Popup 属性：常规菜单 `focusable = false`、`dismissOnBackPress`/`dismissOnClickOutside` 在二级菜单打开时为 false（`TextActionSelectionMenu.kt:147-158`）。
- “笔记”一项是特殊入口：点击 `menu_mark` 先调 `onOpenQuickMarking()`；若打开的是“快速标记”（`MarkingSelectionMenu` 内联形态，`inlineMode`）则不再走普通点击分支（`TextActionSelectionMenu.kt:125-131`、`ReadBookRouteScreen.kt:1054-1075`）。快速标记卡片（`MarkingSelectionMenu.kt:88-381`）内容：预设颜色行（复用规则按钮 + 预设色圆点 + 取色器按钮）、标记效果 `LazyRow`（SOLID/BG/TEXT/WAVE/DASHED/STRIKE/HIGHLIGHT，`MarkingEffect.entries`）、备注输入框（占位 `bookmark_mark_note_hint`）、编辑既有标记时出现删除按钮；卡片同样跟随选区（`TextMenuPositionProvider`，`preferBelow = opensBelow`，宽度 = 窗口宽 - 32dp，`MarkingSelectionMenu.kt:119-164, 273-364`）。
- 菜单管理设置：`TextSelectMenuConfigSheet`（底部弹层），可切换“多行展示/展示图标”两个开关，分三组（一级菜单/折叠菜单/隐藏菜单）拖拽排序与整组移动（`TextSelectMenuConfigSheet.kt:67-330`）。入口：选区菜单右侧齿轮或 ⋮ 菜单底部“编辑菜单项”（`ReadBookRouteScreen.kt:994-996`）。

#### 各项点击后的行为（`ReadBookController.kt`）
- `onTextMenuItemClick(item)`（`ReadBookController.kt:2258-2293`）：
  - 第三方 `ACTION_PROCESS_TEXT` 条目：把选中文本放入 `Intent.EXTRA_PROCESS_TEXT` 后 `startActivity`（line 2259-2266）。
  - `menu_copy` → `activity.sendToClip(selectedText)`（复制到剪贴板）（line 2268）。
  - `menu_share_str` → `activity.share(selectedText)`（系统分享）（line 2269）。
  - `menu_browser` → 若选中的是 URL（`isAbsUrl`）用 `ACTION_VIEW` 打开链接，否则用 `ACTION_WEB_SEARCH` 浏览器搜索（line 2270-2286）。
  - 其余交给 `onMenuItemSelected(item.id)`（`ReadBookController.kt:2034-2111`）：
    - `menu_aloud` → `ReadBookIntent.TextActionAloud(selectedText, composeSelection?.bodyStart)`（从该处开始朗读）（line 2036-2044）。
    - `menu_bookmark` → `composeSelectionBookmark()` 成功后 `TextActionBookmark`（用选区创建书签），失败 toast `create_bookmark_error`（line 2046-2051）。
    - `menu_mark` → `composeSelectionBookmark(bodyOnly = true)` 成功后 `ReadBookIntent.OpenMarking(it)`（创建笔记/标记，失败 toast `create_bookmark_error`）（line 2053-2058）。
    - `menu_edit` → `ReadBookIntent.OpenContentEdit`（内容编辑）（line 2060-2063）。
    - `menu_replace` → `ReadBookIntent.TextActionReplace(selectedText)`（替换）（line 2065-2068）。
    - `menu_ai_clean` → 选区转 bookmark 后 `OpenAiTextClean(text, chapterIndex, chapterPosition)`，失败 toast `ai_text_clean_selection_error`（line 2070-2081）。
    - `menu_ai_rewrite` → 同上 `OpenAiTextRewrite`（line 2083-2094）。
    - `menu_search_content` → `TextActionSearchContent(selectedText)`（全文搜索）（line 2096-2099）。
    - `menu_dict` → `TextActionDict(selectedText)`（查字典）（line 2101-2104）。
    - `menu_insert_bgm_before/after` → `openBgmSceneAtSelection(before=…)`（打开 BGM 场景弹层，以选区所在段落为锚；选区含标题时此二项不可用）（line 2106-2124+）。
  - 菜单项处理完后统一 `onMenuActionFinally()`：关闭文本菜单、清空 `composeSelection/composeSelectedText`（`ReadBookController.kt:2146-2151`、2292）。

#### 设置项与默认值（参考版）
- `ReadSettings.kt:51-53`：`expandTextMenu: Boolean = false`、`showSelectMenuIcon: Boolean = true`、`textSelectMenuConfig: String = ""`。
- 持久化：DataStore keys 在 `ReadSettingsRepository.kt:540-542`，默认回退值在 `ReadSettingsRepository.kt:418-420`；读写 `ReadSettingsRepository.kt:163-167`。
- 备份：`BackupConfig.kt` 的 readPrefKeys（`BackupConfig.kt:197-...`）**未收录** `expandTextMenu` / `showSelectMenuIcon` / `textSelectMenuConfig`（grep 全仓仅 BackupConfig 命中 `autoReadSpeed`，见 1.3 节）。
  - **2027-01-02 更正**：本段原有结论「参考版不随备份导出长按菜单配置」是**错误推断**。`BackupConfig.keyIsNotIgnore`（`BackupConfig.kt:475-489`）里 readPrefKeys 只是「忽略阅读配置」勾选时的**过滤名单**，不是导出白名单；真正整键排除的只有 `alwaysIgnoredPreferenceKeys`，不在任何忽略组的键走 `else -> true`。三键既不在 `alwaysIgnoredPreferenceKeys` 也不在任何忽略组 → **任何忽略组合下都随 appPrefs 导出与恢复**（只是不受「忽略阅读配置」开关控制）。

### 1.2 Android 原版（legado-upstream）

#### 选区与手柄
- 正文渲染是自定义 View `ReadView`（`...\ui\book\read\page\ReadView.kt`），选区由 `curPage`（分页对象）管理。
- 长按阈值 600ms：`ReadView.kt:173-176`（`longPressTimeout = 600L`，`longPressRunnable`）；`ACTION_DOWN` 时 `postDelayed(longPressRunnable, longPressTimeout)`（`ReadView.kt:337-338`），移动超过 slop 取消（`ReadView.kt:384-386`）。
- 长按行为 `onLongPress()`（`ReadView.kt:677-762`）：
  - 默认用 `BreakIterator` 选中长按所在**整词**（line 706-759；`curPage.selectStartMoveIndex/selectEndMoveIndex`）；
  - 若设置 `AppConfig.longPressSelectParagraph` 打开，则选中**整段**（line 687-705）；
  - 长按起点由 `startX/startY` 转成 `TextPos`（`curPage.longPress`）。
- 放大镜：`ReadView` 内 `Magnifier(view)`（`ReadView.kt:872-882, 917-921`），长按/拖动时 `showTextMagnifier(x, y)`，抬手/取消时 `dismissTextMagnifier()`。
- 选区手柄：**不是画在 ReadView 里**，而是 `activity_book_read.xml:12-38` 上的两个 `ImageView`：
  - `cursor_left`（`paddingLeft=20dp`、`paddingBottom=16dp`、`src=@drawable/ic_cursor_left`）与 `cursor_right`（`paddingRight=20dp`、`paddingBottom=16dp`、`src=@drawable/ic_cursor_right`）；布局注释说内边距把 24×24dp 光标触摸范围向选区外侧和下方扩大到 44×40dp（`activity_book_read.xml:18-19`）。
  - 造型：`res/drawable/ic_cursor_left.xml` / `ic_cursor_right.xml`，24×24dp 矢量，一个圆角水滴/圆头块形状（fillColor `#595757`，path `M12,4h8v8c0,4.418-3.582,8-8,8s-8,3.582-8-8S7.582,4,12,4z` 等）。
  - 位置更新：`upSelectedStart(x,y,top)` / `upSelectedEnd(x,y)`（`ReadBookActivity.kt:1168-1184`，`SelectCursorGeometry` 计算），`onCancelSelect()` 隐藏（1189-1193）。
  - 拖动：`ReadBookActivity` 里对 `cursor_left/cursor_right` 的处理（`ReadBookActivity.kt:1120-1160`）：`ACTION_MOVE` 按手柄 id 调 `readView.selectStartMoveAtRaw/selectEndMoveAtRaw`（支持倒序交换 `getReverseStartCursor/getReverseEndCursor`）；`ACTION_UP` 时 `dismissTextMagnifier()` + `showTextActionMenu()`。
  - 选区建立后手指在正文上拖动 = 扩展选区（`ReadView.kt:388-393`）；点击选区外取消（`ReadView.kt:422-424`）。
- 长按选中后抬手显示菜单：`ACTION_UP`（`ReadView.kt:432-433`）与 `ACTION_CANCEL`（454-455）都调用 `callBack.showTextActionMenu()`。

#### 菜单内容、顺序、样式
- 实现：`TextActionMenu` 是 `PopupWindow`（`...\ui\book\read\TextActionMenu.kt:37-84`），内容 `res/layout/popup_action_menu.xml`：
  - 卡片背景 `@drawable/shape_card_view`，内边距 5dp，竖向 `LinearLayout`；
  - 第一行水平 `RecyclerView`（FlexboxLayoutManager，`flexDirection=row`、`flexWrap=wrap` 可换行），右侧一个 24dp `iv_menu_more`（`ic_more_vert`，没有更多项时 `gone`）；
  - 下方一个竖向 `recycler_view_more`（默认 `gone`）。
  - 菜单项条目布局 `res/layout/item_text.xml`：**仅一个 TextView，纯文字无图标**，14sp，`primaryText` 色，padding 5dp，单行。
- 菜单内容默认分组（`...\help\TextSelectMenuConfig.kt:59-75`）：
  - 首选组 `DEFAULT_BAR`（`TextSelectMenuConfig.kt:73`，显示在第一行水平条）：`replace`(替换) → `copy`(复制) → `bookmark`(书签) → `highlight`(高亮) → `aloud`(朗读) → `aloudFromHere`(从这开始朗读)
  - 更多组 `DEFAULT_MORE`（`TextSelectMenuConfig.kt:74`，点 `⋮` 后竖向列表）：`dict`(字典) → `search`(全文搜索) → `browser`(浏览器) → `share`(分享) → `processText`(第三方文本操作)
  - 菜单项枚举与顺序：`TextSelectMenuItem.kt:11-27`（`Replace, Copy, Bookmark, Highlight, Aloud, AloudFromHere, Dict, Search, Browser, Share, ProcessText`）。
  - 旧设置 `expandTextMenu=true` 时：`migrateFrom` 把全部键都放首选组、更多组为空（`TextSelectMenuConfig.kt:89-95`；`TextSelectMenuItem.kt:29-39` 读取/迁移）。
  - `TextSelectMenuConfig` 只有两组 `bar`/`more`（无“隐藏”组，`TextSelectMenuConfig.kt:5-8`）。
- 交互：点 `iv_menu_more` 时：第一行 RecyclerView 隐藏、切成返回箭头图标并显示 `recycler_view_more`（更多组竖向列表）；再点切回（`TextActionMenu.kt:68-77, 86-91`）；长按 `iv_menu_more` → 关闭菜单并 `callBack.onEditTextActionMenu()` → `showTextSelectMenuConfig()` 打开配置弹窗（`TextActionMenu.kt:78-82`、`ReadBookActivity.kt:1422-1428`）。
- 打开动作：`upMenu()/buildPartition()` 每次显示前按配置把内置项与 PROCESS_TEXT 项分进 `bar`/`more`（`TextActionMenu.kt:93-122`、`TextSelectMenuConfig.partitionItems` 21-44）。
- 位置：`show(view, windowHeight, startX, startTopY, startBottomY, endX, endBottomY)`（`TextActionMenu.kt:124-152`），**用硬编码 500 像素阈值**：
  - `startTopY > 500`：`Gravity.BOTTOM or Gravity.START`，x=startX，y=`windowHeight - startTopY`（即浮在选区上沿之上）；
  - 否则若 `endBottomY - startBottomY > 500`（选区高度超过 500px）：`Gravity.TOP or Gravity.START`，x=startX，y=startBottomY（选区下方）；
  - 否则：`Gravity.TOP or Gravity.START`，x=endX，y=endBottomY（选区末尾右下方）。
  - 坐标来源：`ReadBookActivity.showTextActionMenu()`（`ReadBookActivity.kt:1202-1212`）用 `binding.textMenuPosition`（选区起点）、`cursorLeft.y + height`、`cursorRight.x/y + height`。
  - PopupWindow 属性：`isTouchable = true`、`isOutsideTouchable = false`、`isFocusable = false`（`TextActionMenu.kt:52-54`）。

#### 各项点击后的行为
- `TextActionMenu.onMenuItemSelected`（`TextActionMenu.kt:198-231`）处理：`menu_copy` → `sendToClip(selectedText)`；`menu_share_str` → `share(selectedText)`；`menu_browser` → 选中内容若为 URL 用 `ACTION_VIEW` 否则 `ACTION_WEB_SEARCH`；其它（含 PROCESS_TEXT）→ 执行 `item.intent`（把选中文本放 `EXTRA_PROCESS_TEXT` 后 `startActivity`）。
- 内置项走 `ReadBookActivity.onMenuItemSelected(itemId)`（`ReadBookActivity.kt:1337-1412`）：
  - `menu_aloud_from_here` → `readView.aloudStartSelect()`（从选区处开始一直朗读）（1339-1341）。
  - `menu_aloud` → 按 `AppConfig.contentSelectSpeakMod`：`1` → `aloudStartSelect()`（从选区处一直朗读）；否则 `speak(binding.readView.getSelectText())`（只朗读选中文本）（1343-1349）。
    - 该模式也可在菜单里**长按“朗读”项**切换：`AppConfig.contentSelectSpeakMod` 在 0/1 之间翻转并 toast “切换为朗读选择内容 / 切换为从选择的地方开始一直朗读”（`TextActionMenu.kt:185-194`）。
  - `menu_bookmark` → `curPage.createBookmark()` 后弹 `BookmarkDialog`，失败 toast `create_bookmark_error`（1351-1359）。
  - `menu_highlight` → 取 `highlightLastStyle` 创建高亮 `createHighlight(style)`，失败 toast `create_highlight_error`；成功后 `ReadBook.addHighlight(highlight)` 并在同位置弹出高亮操作菜单 `showHighlightActionMenu`（含“高亮样式/高亮笔记”等，1332-1334 及 1361-1379）。
  - `menu_replace` → 打开 `ReplaceEditActivity`（以选中文本（按行 trim 后拼接）为 pattern，scope 拼上书名与书源 url）（1381-1398）。
  - `menu_search_content` → `viewModel.searchContentQuery = selectedText`，`openSearchActivity(selectedText)`（1400-1404）。
  - `menu_dict` → `DictDialog(selectedText)`（1406-1409）。
- 菜单动作收尾 `onMenuActionFinally()`：`textActionMenu.dismiss()` + `readView.cancelSelect()`（`ReadBookActivity.kt:1417-1420`）。
- 菜单配置弹窗：`TextSelectMenuConfigDialog`（`...\ui\book\read\config\TextSelectMenuConfigDialog.kt`），入口：长按菜单 `⋮` → `showTextSelectMenuConfig()`（`ReadBookActivity.kt:1426-1428`）。

#### 设置存储与备份（上游）
- `textSelectMenuConfig`：SharedPreferences 字符串 JSON `{bar:[...], more:[...]}`，`TextSelectMenuItem.loadTextSelectMenuConfig/saveTextSelectMenuConfig` 读写（`TextSelectMenuItem.kt:29-43`）。
- `expandTextMenu`：旧 boolean，仅迁移用（`TextSelectMenuItem.kt:32-36`）。
- 备份：上游 `BackupConfig.kt` 仅命中 `autoReadSpeed`（128 行），**未收录** `textSelectMenuConfig` / `expandTextMenu` / `showSelectMenuIcon`（grep 无结果）。
  - **2027-01-02 更正**：原结论「上游也不随备份导出长按菜单配置」同样错误。上游 `BackupConfig.keyIsNotIgnore`（`BackupConfig.kt:180-192`）的 readPrefKeys 只是「忽略阅读配置」勾选时的**过滤名单**；整键排除只看 `ignorePrefKeys`，其余走 `else -> true` → `textSelectMenuConfig` / `expandTextMenu` 在上游**始终随备份导出与恢复**（上游无 `showSelectMenuIcon` 键）。
- 上游**没有** `showSelectMenuIcon`（菜单无图标）与“菜单项隐藏”概念（只有 bar/more 两组）。

### 1.3 我方（legado / Flutter）

#### 选区与手柄
- 正文字符级选区（R49）在 `flutter_legado\lib\src\widgets\reader\reader_text_content.dart` 实现；`ReaderTextSelection` 模型（anchor/focus，章节 UTF-16 偏移，含端）与手柄常量在 `widgets\reader\reader_text_selection.dart:35-106`：
  - 手柄常量：`kReaderSelectionHandleRadius = 7.0`、`kReaderSelectionHandleStrokeWidth = 2.0`、`kReaderSelectionHandleHitRadius = 28.0`（`reader_text_selection.dart:25-31`，注释称对齐参考版 `ReaderCanvasSurface.kt:181-184`）。
- 长按入口：每个段落的 `GestureDetector`（`reader_text_content.dart:1552-1572`）：
  - `onLongPressStart` → `_startSelectionAt(details.globalPosition)`（`reader_text_content.dart:731-757`）：若按在手柄热区则接成手柄拖拽；否则 `_hitTestPage` → `_wordSelectionAt`（`reader_text_selection.dart` 的 `readerSelectionForWordAt` 按词边界扩成整词，`reader_text_content.dart:759-...`）。**未**设置自定义 600ms 超时，走 Flutter `GestureDetector` 默认长按时长（平台约 500ms，代码未显式指定时长）。
  - `onLongPressMoveUpdate` → `_extendSelectionTo` 拖选扩展；`onLongPressEnd` → 若有手柄拖拽则收尾，否则 `_showSelectionToolbar()`（`reader_text_content.dart:1557-1568`）。
  - 长按起选 vib（选词振动）：`selectVibrator` 为 true 时 `HapticFeedback.selectionClick()`（`text_selection_panel.dart:936-939`）；手柄拖动节流 60ms 触发 `selectionClick`（`reader_text_content.dart:960-977`）。注意用的是 `selectionClick` 而非参考版的 `LongPress`/`TextHandleMove` 反馈类型。
- 长按选择受 `selectText`（长按选择文本开关）门控：关闭时段落不挂长按 `GestureDetector`（`reader_text_content.dart:63, 1552`）。
- 手柄绘制：`_ReaderSelectionHandlesPainter`（`reader_text_content.dart:1985-2041`）：每条选区首/末行画一根 2dp 圆头竖线（行框顶→底）+ 行底下方一个 7dp 空心圆（`kReaderSelectionHandleRadius`）。**与参考版差异**：我方先用白色实心 `fillPaint` 画圆再描边（`reader_text_content.dart:2012, 2030-2031`），参考版只描边 + 白色阴影（`ReaderCanvasSurface.kt:1805-1819`）；我方无阴影层；圆心 y 会被钳到正文框内（`_handleCircleCenterY`，`reader_text_content.dart:1326-1333`，防页底末行圆跑出裁剪框，参考版无此收缩）。
- 手柄命中与拖拽：热区 28dp 胶囊（`_HandleLine.hitRect`，`reader_text_content.dart:1931-1938`）；拖拽时整根手柄按「指针 - grabOffset」平移（`reader_text_content.dart:2019-2031`），`ReaderSelectionToolbar` 在手柄拖动期间收起、松手后重弹（注释 `reader_text_content.dart:521, 948-949`）。
- 灰色选区绘制：根 Stack 的 `CustomPaint` + `IgnorePointer`（`reader_text_content.dart:1590-1607`，`ReaderSelectionHighlightPainter`），颜色 `Theme.of(context).colorScheme.primary.withValues(alpha: 0.28)`（`reader_text_content.dart:1337-1339`）。
- 空白处按下清选区：根 `Listener.onPointerDown` → `_handleRootPointerDown`（`reader_text_content.dart:1122-1145, 1581-1585`）。

#### 菜单内容、顺序、样式
- 控件：`ReaderSelectionToolbar`（`widgets\reader\text_selection_panel.dart:824-1246`），以 `OverlayEntry` 插到 `rootOverlay`（`text_selection_panel.dart:940, 961-1029`），字符级选区路径为非模态（`TapRegion`，点外部 `handle.dismiss()`），旧路径（无选区文本）为点击屏障（`text_selection_panel.dart:1002-1022, 955-957`）。
- 菜单项来源：`SelectionMenuConfig`（`models\selection_menu_config.dart`）：
  - id 与内置顺序对齐参考版 14 项：`menu_copy, menu_share_str, menu_browser, menu_aloud, menu_bookmark, menu_mark, menu_dict, menu_replace, menu_edit, menu_ai_clean, menu_ai_rewrite, menu_search_content, menu_insert_bgm_before, menu_insert_bgm_after`（`selection_menu_config.dart:37-52`）。
  - 已实现项（只渲染这些）：`copy, share, browser, aloud, bookmark, mark, dict, replace, edit, search`（10 项，`selection_menu_config.dart:54-66`）；AI 净化/AI 改写/插入 BGM 4 项未实现，配置 JSON 中保留但 `view` 过滤掉（`selection_menu_config.dart:8-11, 240-264`、`text_select_menu_config_sheet.dart:77-82`）。
  - 默认配置 `SelectionMenuConfig.defaults()` = 全部 `showState 0`（一级）（`selection_menu_config.dart:177-179`），空配置 `decode` 回落到它（`selection_menu_config.dart:209-234`）。因此默认一级区 10 项全在一级、折叠区为空。
- 形态：`build()` 中 `items = cfg.expandTextMenu ? view.active : view.primary`（`text_selection_panel.dart:1034-1036`）：
  - 常规（`expandTextMenu=false`）：横向 `SingleChildScrollView` 摆放一级项，**每两项之间插一条 `VerticalDivider`**（`text_selection_panel.dart:1103-1106`）；其后固定一个再分隔线 + “更多”按钮（`menu_more`，图标 `Icons.more_horiz`）+ 设置齿轮（`Icons.settings_outlined`）（`text_selection_panel.dart:1111-1141`）。“更多”按钮点击**不是参考版的折叠项列表**，而是收起浮条并打开底部弹层 `TextSelectionPanel.show(...)`（旧段落面板）（`text_selection_panel.dart:1121-1140`）；齿轮打开 `TextSelectMenuConfigSheet.showForReader`（管理/配置菜单）。
  - 多行（`expandTextMenu=true`）：`Wrap` 中放全部 active 项 + 齿轮（`text_selection_panel.dart:1070-1087`）。
  - 每个动作按钮 `_buildActionButton`（`text_selection_panel.dart:1217-1245`）：`InkWell` + `Column`，可选图标（`showIcon` 时 22dp、颜色 `colorScheme.primary`）+ 4dp 间距 + `labelSmall` 文案，水平/垂直 padding 10/8；**无标签别名单行约束；参考版图标 16dp（onSurface）+ labelMedium，且项间距为 startPadding 10/16、endPadding 8**。
  - 卡片容器：`Material(elevation: 6, borderRadius: BorderRadius.circular(12), color: Theme.of(context).colorScheme.surfaceContainerHighest)`（`text_selection_panel.dart:978-983`）——参考版用 `surfaceBright`、`NormalCard` 带阴影留白。
- 菜单定位：`_ReaderToolbarLayoutDelegate`（`text_selection_panel.dart:1330-1393`）：
  - 有 `selectionBounds` 时（字符级选区）：默认贴选区下沿：`below = bounds.bottom + (kReaderSelectionHandleRadius*2 + 4)`（14+4），上方 `above = bounds.top - childHeight - 4`；下方放得下用 below，否则上方够 12 用 above，否则仍 below；垂直夹取 12..(h-child-12)（`text_selection_panel.dart:1361-1377`）。
  - **水平位置与参考版不同**：我方 `left = (bounds.center.dx - childWidth/2).clamp(12, maxLeft)`——**相对选区水平居中**；参考版是 `x = startX`（选区首行左边界对齐）+ 水平 16dp 边距夹取（`TextActionSelectionMenu.kt:690-710`）。
  - 无 `selectionBounds` 的旧路径：`left = anchor.dx - 150`（展开时 12），`top = anchor.dy - 64`（`text_selection_panel.dart:1379-1384`）——按长按点/锚点定位，非参考版规则。
  - 界面宽约束 `maxWidth = screen.width - 24`（`text_selection_panel.dart:1349-1354, 1092`）；参考版为窗口宽 - 32dp（`TextActionSelectionMenu.kt:107`）。
- 各类动作的实际文本取自 `_actionText`（选区文本优先，否则整段 `text`，`text_selection_panel.dart:892-897`）；定位起点 `_actionChapterPos`（选区绝对起点优先，`899-900`）。
- 菜单项动作映射 `_actionFor`（`text_selection_panel.dart:1147-1215`）：
  - `menu_copy` → `selectionCopy`（剪贴板 + toast，`selection_menu_actions.dart:31-39`）
  - `menu_share_str` → `selectionShare`（`Share.share`，`selection_menu_actions.dart:41-54`）
  - `menu_browser` → `selectionOpenBrowser`（http(s) 链接走内置 browser 路由，否则 Bing 搜索走外部浏览器，`selection_menu_actions.dart:56-81`）
  - `menu_aloud` → `selectionReadAloud`（启动朗读 `startReadAloud(..., startChapterPos: chapterPos)`，不区分“只读选中/从此处一直读”，`selection_menu_actions.dart:83-111`）
  - `menu_bookmark` → `selectionAddBookmark`（用选区文本加书签，`selection_menu_actions.dart:113-165`）
  - `menu_mark` → `openMarkingForSelection` → `MarkingSheet.show`（笔记弹层，`text_selection_panel.dart:145-227, 1186-1203`）
  - `menu_dict` → `selectionLookupDict`（`showDictDialog`，`selection_menu_actions.dart:175-186`）
  - `menu_replace` → `selectionReplace`（push `AppRoutes.replaceRules` 并带选区文本，`selection_menu_actions.dart:167-173`）
  - `menu_edit` → `selectionEdit`（`showReaderEditContentDialog`，`selection_menu_actions.dart:207-210`）
  - `menu_search_content` → `selectionSearchContent`（push `AppRoutes.searchContent`，`selection_menu_actions.dart:188-205`）
  - 未实现 id（ai_clean/ai_rewrite/bgm）默认返回空操作（`text_selection_panel.dart:1212-1213`）。
  - 所有动作走 `_executed`：`onDismiss()` + `onExecuted`（清页面选区）（`text_selection_panel.dart:886-890`）。
- 菜单管理/配置 Sheet：`TextSelectMenuConfigSheet`（`widgets\reader\text_select_menu_config_sheet.dart:17-368`）：三组（一级/折叠/隐藏）、组内拖拽/上下移/移到某组、两开关“多行展示/展示图标”、恢复默认/取消/保存；未实现项不列出（`77-82`）。
- 旧路径（滚动模式回退渲染 `ReaderParagraphs`，`reader_text_content.dart:2140-2151`）：长按直接 `TextSelectionPanel.show(...)` 打开底部弹层，不弹浮条。
- 底部弹层 `TextSelectionPanel`（`text_selection_panel.dart:233-820`）：`showModalBottomSheet`；含标题“已选文本 + 字数”、高亮/关闭按钮、`SelectableText` 段落文本（原生选区精细调整，`438-478`）、提示文案、动作行（按 `menuView.active`，含 10 项图标按钮 + 齿轮管理，`487-527`）、高亮配色行（5 色 + 高亮备注对话框，`529-570, 728-810`）。
- 设置默认值（我方 `ReaderAdvancedConfig`，`screens\reader_config_panel_data.part.dart`）：`textSelectMenuConfig = ''`（364 行）、`expandTextMenu = false`（365 行）、`showSelectMenuIcon = true`（366 行）、`selectVibrator = false`（355 行）；读取 775-778 行，保存 932-935 行；键名 `PrefKeys.textSelectMenuConfig / expandTextMenu / showSelectMenuIcon`（`constants\pref_keys.dart:471, 474, 477`）。
- 截图 61 未显示浮条：与源码矛盾线索，可能是截图为长按过程中（未抬手/长按未识别）或按键被选区吞掉；**未确认**，需实机复测。

### 1.4 差异（我方 vs 参考版）

| 维度 | 参考版 | 我方 | 来源 |
|---|---|---|---|
| 菜单项清单（默认一级） | 14 项全一级：复制/分享/浏览器/朗读/书签/笔记/字典/替换/编辑/AI净化/AI改写/全文搜索/插入(前)/插入(后)，另有第三方 PROCESS_TEXT | 10 项（无 AI 2 项、无 BGM 2 项、无第三方 PROCESS_TEXT） | 参考 `ReadBookController.kt:2153-2203`；我方 `selection_menu_config.dart:54-66` |
| 一级项之间的分隔 | 无（仅项间 padding，右侧一条竖线与 ⋮/齿轮分隔） | **每两项之间一条 `VerticalDivider`** | 参考 `TextActionSelectionMenu.kt:368-417`；我方 `text_selection_panel.dart:1103-1106` |
| 右侧按钮 | 单一按钮：有折叠项时 `⋮`（打开二级折叠项列表 + 底部“编辑菜单项”），否则齿轮 | **固定 “更多”(…) + 齿轮两个按钮**；更多打开旧段落底部面板，不是折叠项列表 | 参考 `TextActionSelectionMenu.kt:385-416, 468-545`；我方 `text_selection_panel.dart:1111-1141` |
| 折叠项展示 | 二级 Popup 列表（纵向） | 仅 `expandTextMenu` 多行模式里显示 active（一级+折叠）；常规模式折叠项不显示（被“更多”底部面板取代） | 参考 `TextActionSelectionMenu.kt:257-307`；我方 `text_selection_panel.dart:1034-1036` |
| 图标尺寸/颜色 | 16dp，`onSurface` | 22dp，`colorScheme.primary` | 参考 `TextActionSelectionMenu.kt:441-464`；我方 `text_selection_panel.dart:1232-1238` |
| 卡片颜色 | `surfaceBright` | `surfaceContainerHighest` | 参考 `TextActionSelectionMenu.kt:220`；我方 `text_selection_panel.dart:981-983` |
| 水平落位 | `x = startX`（选区首行左边对齐），水平边距 16dp | `bounds.center.dx - 宽/2`（相对选区水平居中），水平边距 12dp | 参考 `TextActionSelectionMenu.kt:690-710`；我方 `text_selection_panel.dart:1374-1377` |
| 垂直落位 | 下方 `endBottomY + 14dp + 4dp`；上方 `startTopY - 高 - 4dp`；夹取 12dp | 同口径（14+4、4、12dp） | 参考 `TextActionSelectionMenu.kt:686-723`；我方 `text_selection_panel.dart:1361-1373` |
| 宽约束 | 窗口宽 - 32dp | 屏宽 - 24dp | 参考 `TextActionSelectionMenu.kt:107`；我方 `text_selection_panel.dart:1092, 1349-1354` |
| “笔记”项 | 点击走 `onOpenQuickMarking()`，可打开内联快速标记卡片 `MarkingSelectionMenu`（颜色行/效果行/备注框，跟随选区） | 点击直接打开 `MarkingSheet` 底部/独立弹层；无内联选择区快速标记卡片 | 参考 `TextActionSelectionMenu.kt:125-131, MarkingSelectionMenu.kt:88-381`；我方 `text_selection_panel.dart:1186-1203` |
| 长按判定 | 固定 600ms 自管时（`LONG_PRESS_TIMEOUT_MILLIS`） | `GestureDetector` 默认长按时长（未显式设为 600ms） | 参考 `ReaderCanvasSurface.kt:1084-1086, 1881`；我方 `reader_text_content.dart:1553-1570` |
| 长按/拖动振动 | `LongPress` / `TextHandleMove` | `selectionClick`（起选一次 + 手柄拖动节流 60ms） | 参考 `ReaderCanvasSurface.kt:1108-1110, 1225`；我方 `text_selection_panel.dart:936-939`、`reader_text_content.dart:960-977` |
| 手柄样式 | 2dp 竖线 + 7dp 空心圆（仅描边 + 白色阴影，无填充） | 同尺寸，但圆先白色填充再描边、无阴影；页底末行圆心会被钳入正文框 | 参考 `ReaderCanvasSurface.kt:1782-1819`；我方 `reader_text_content.dart:2007-2033, 1326-1333` |
| 自动翻页期间长按选区 | 禁用（`autoPageActive` 时 return） | 未按自动翻页门控（`selectText` 不看自动翻页） | 参考 `ReaderCanvasSurface.kt:1101`；我方 `reader_text_content.dart:1552`（仅看 `selectText`） |
| 选区含标题项 | 隐藏 `menu_mark`/`menu_ai_clean`/`menu_ai_rewrite` | 正文不选标题，无此分支 | 参考 `ReadBookController.kt:573-577`；我方 `reader_text_selection.dart:48-49` |
| 朗读项 | 参考版只有单个 `menu_aloud` 项，行为按 `ReadAloudSettings.contentSelectSpeakMode`（默认 0）：1 且有选区位置时从该位置一直读，否则只读选中文本（菜单内无长按切换）；**上游**才有 `aloud`/`aloudFromHere` 两项并支持长按 `aloud` 切换 `AppConfig.contentSelectSpeakMod` | 无该模式，固定从选区起点开始朗读 | 参考 `ReadBookViewModel.kt:1496-1506`、`ReadAloudSettings.kt:105`；上游 `TextActionMenu.kt:185-194`、`ReadBookActivity.kt:1339-1349`；我方 `selection_menu_actions.dart:83-111` |

---

## 二、章节跳转

### 2.1 参考版（legado-with-MD3）

#### 顶层入口
- 阅读菜单的底栏按钮池见 `ReadMenuActionDefs.kt:188-287`（共享图标池 `readMenuButtonInfos`）；与章节跳转直接相关的：
  - `"catalog"`（`Icons.AutoMirrored.Filled.List`，文案 `R.string.chapter_list` → zh-rCN “目录”）→ `onIntent(ReadBookIntent.OpenChapterList)`（`ReadMenuActionDefs.kt:195-199, 403-405`）。
  - `"prev_chapter"` / `"next_chapter"`（`ReadSkipPrevious/SkipNext`，文案“上一章/下一章”）→ `PrevChapter` / `NextChapter`（`ReadMenuActionDefs.kt:217-226, 436-441`）。
  - `"auto_page"`（`PlayArrow`，文案 `R.string.auto_next_page`，`isActive = state.isAutoPage`）：未自动翻页时点击 = `ToggleAutoPage` + `HideMenu`；自动翻页中点击 = 打开 `ReadBookMenuRoute.AutoRead` 设置页（`ReadMenuActionDefs.kt:190-194, 448-455`）。
- 顶栏/底栏/浮动图标行共用同一份 `buildReadMenuActionDefs`（`ReadMenuActionDefs.kt:366-487`）；`ReadBookMenuBarBottom.kt:213-290` 按配置 `bottomBarButtons` 分页渲染图标按钮（`HorizontalPager` + `itemsPerRow * rowCount` 分页）。
- 注意：截图中参考版菜单的 5 个圆形按钮（全文搜索/自动翻页/目录/朗读/设置）就是这份按钮池按默认配置渲染的结果（`ReadBookMenuBarBottom.kt:213-290`、`ReadBookMenuBarFloating.kt` 浮动形态）。

#### 阅读菜单内的章节进度条（章节跳转滑动条）
- `ReadBookMenuBarBottom.kt:121-209`：`AnimatedVisibility(visible = state.menuConfig.readSliderMode != "1")` 时显示一行“上一章按钮 + `ReadMenuSlider` + 下一章按钮”：
  - 上一章按钮 `BottomBarGlassIconButton(onClick = PrevChapter)`，图标 `ArrowBack`（line 170-178）。
  - 滑条 `ReadMenuSlider`（组件在 `...\ui\widget\components\reader\ReaderMenuPrimitives.kt`），`valueRange = 0f..sliderMax`，`steps = (seekMax - 1)`，`enabled = seekMax > 0`（line 180-197）。
  - 下一章按钮 `ArrowForward` → `NextChapter`（line 199-207）。
  - 拖动预览：`updateSliderValue` 时若 `progressBarBehavior == "page"` 则拖动即 `SkipToPage(target)`（实时预览页码），否则仅在松手 `commitSliderValue` 时 `SeekToChapter(target)`（`ReadBookMenuBarBottom.kt:96-119`）。
  - 进度语义：`ReadSeekUiState` 有 `seekProgress/seekMax`，同时有无障碍描述 `a11y_read_progress_page` / `a11y_read_progress_chapter`（按页/按章两种读法），说明进度条随 `progressBarBehavior`（`ReadSettings.kt` 中的阅读进度条行为）在“按页”与“按章”间切换（`ReadBookMenuBarBottom.kt:84-94`、`ReadBookViewModel.kt:2512-2527`，按页时 `seekProgress = position.pageIndex`、`seekMax = pageCount - 1`）。
  - `readSliderMode`（`ReadSettings.kt`/`ReadBookContract.kt:497`，默认 `"0"`）：`"0"` 显示滑条，`"1"` 隐藏滑条（`ReadBookMenuBarBottom.kt:161`）。
  - 顶部/底部菜单栏在拖动滑条时降低不透明度（`ReadBookMenuBar.kt:481-492`、`ReadBookMenuBarTitle.kt:94-98`，通过 `LocalSliderDragState` 提供）。
  - `SkipToPage` → `ReadBook.skipToPage(pageIndex)`（`ReadBookViewModel.kt:781`）；`SeekToChapter` 处理在 `ReadBookViewModel.kt:1020` 附近。

#### 目录（章节列表）：底部弹层 `ReaderBookSheet`
- 入口：`ReadBookIntent.OpenChapterList` → `openBookNavigation(ReaderBookSheetTab.Toc) { ReadBookEffect.OpenChapterList(bookUrl) }`（`ReadBookViewModel.kt:1075-1076`）；`ReadBookEffect.OpenChapterList` 在 `ReadBookRouteScreen.kt:369` 处理，显示 `ReaderBookSheetRoute(initialTab = Toc)`（具体调用见 `ReadBookRouteScreen.kt:860-934`）。
- 形态：`AppModalBottomSheet`，非全屏，最大高度 = 窗口高度的 `0.72`（`ReaderBookSheet.kt:244-263`）。
- 头部 `ReaderBookHeader`（`ReaderBookSheet.kt:370-469`）：
  - 封面（40dp 宽，`CoilBookCover`）；
  - 书名（可点进入完整书籍信息）；
  - 当前章节标题（在线书点按 = 打开本章 URL，长按 = 切换用浏览器打开当前 URL；`basicMarquee` 滚动）+ 右下 `TextCard` 显示 `当前章序号 / 总章数`（如 `1 / 999`，格式 `"$current / $total"`，`total<=0` 时显示 `--`）（line 414-442）；
  - 来源名（在线书且有 `originName` 时显示，点击弹出源菜单 `ReadMenuSourceDropdown`：登录/付费/编辑/禁用）（line 443-466）。
- Tab：`CardTabRow` 四个 Tab：信息 / 目录 / 书签 / 笔记（`ReaderBookSheetTab.Information/Toc/Bookmarks/Marks`，`ReaderBookSheet.kt:115-120, 275-298`）；Tab 长按（除笔记）关闭弹层并打开对应全屏页（目录长按 → `onOpenFullToc(page)` → 全屏 TOC）（line 288-294、188-202）；使用 `HorizontalPager` 左右滑动切换 Tab（line 299-342）。
- 目录页内容 `ReaderBookTocPage`（`ReaderBookSheet.kt:653-799`）：
  - 顶部一行：`CompactSearchField`（占位 `search_chapters` “搜索章节…”）+ 三个 `CompactToolIconBox`（`FindReplace` 使用替换规则、`Numbers` 显示字数、`SwapVert` 倒序）+ `⋮` 下拉菜单（`RoundDropdownMenu` → `ReaderBookTocMenu`）（line 728-778）。
  - `⋮` 菜单 `ReaderBookTocMenu`（`ReaderBookSheet.kt:1071-1115`）：下载全部 / 展开全部卷 / 收起全部卷 / 更新目录 / 本地目录规则（仅本地 txt）/ 长章分卷（仅在线）；各自 dispatch 对应 `TocIntent`。
  - 章节列表 `ReaderSheetChapterList`：`FastScrollLazyColumn`（快速滚动条），行高亮当前章（`isDur`），每行右侧显示下载状态图标/下载按钮；行点击 = `onChapterClick(item.id)` 跳转到该章（选区模式下切换选中）；行长按 = 进入多选（`ToggleSelection`）（line 803-849、855-1055）。
  - 多选模式下右下角出现 `AppFloatingActionButtonMenu` 悬浮按钮组（全选/反选/添加书签/下载选中/删除配音/删除听书音频/取消），`visible = selected`（line 677-711、787-796）。
  - 章节监听滚动定位：当章数/倒序/列表变化/当前章变化时自动 `scrollToItem(currentIndex)`（line 715-725）。
  - 点击章节回调：`onChapterClick = { index -> onChapterClick(index, 0) }`（跳转到该章第 0 个字符位置）（`ReaderBookSheet.kt:183`），在 `ReadBookRouteScreen.kt:885-893` 关闭弹层并 `ReadBookIntent.OpenChapterResult(index, chapterPos)`。
- 全屏目录页 `onOpenFullToc` → `...\ui\book\toc\TocScreen`（不是默认入口，仅长按 Tab 或完整目录时使用）；全屏目录入口属于参考版保留的旧路径。
- 还有另一种章节跳转：顶部章节标题点击/菜单？未在阅读菜单中发现“跳章输入框”；参考版**没有**章节号输入框跳章，跳章靠底部滑条 + 目录弹层（从以上源码扫描看无 `TextField` 输入章节号跳转逻辑）。

### 2.2 Android 原版（legado-upstream）

#### 阅读菜单里的章节进度条（滑条）
- 布局 `res/layout/view_read_menu.xml:256-291`：底部一行 `tv_pre`（上一章文字按钮） + `seek_read_page`（SeekBar） + `tv_next`（下一章文字按钮）。
- `ReadMenu.kt:524-555`：
  - `onStopTrackingTouch` 按 `AppConfig.progressBarBehavior`（默认 `"page"`，`AppConfig.kt:853-854`）：
    - `"page"` → `ReadBook.skipToPage(seekBar.progress)`；
    - `"chapter"` → 若 `confirmSkipToChapter` 未确认过，先弹确认框 `alert("章节跳转确认", "确定要跳转章节吗？")`（`yesButton` 记住已确认并 `callBack.skipToChapter(progress)`；`noButton`/`onCancelled` 调 `upSeekBar()` 复位）；已确认过直接 `callBack.skipToChapter(progress)`（534-551）。
    - `onStartTrackingTouch` 把菜单背景点击置空，`onStopTrackingTouch` 恢复（526-531）。
- 上限与当前值 `upSeekBar()`（`ReadMenu.kt:690-706`）：`"page"` → `max = 当前章 pageSize - 1`、`progress = durPageIndex`；`"chapter"` → `max = ReadBook.simulatedChapterSize - 1`、`progress = durChapterIndex`。
- 进度随翻页同步：`ReadBookActivity.upSeekBarProgress()`（`ReadBookActivity.kt:1674-1680`）同按 `progressBarBehavior` 取 `durPageIndex` 或 `durChapterIndex` 写回 `readMenu.setSeekPage`（`ReadMenu.kt:708-710`）。
- 上一章/下一章：`tvPre` → `ReadBook.moveToPrevChapter(upContent = true, toLast = false)`；`tvNext` → `ReadBook.moveToNextChapter(true)`（`ReadMenu.kt:581-584`）。
- 滑条跳章：`skipToChapter(index)`（`ReadBookActivity.kt:2664-2667`）：`ReadBook.saveCurrentBookProgress()` 后 `viewModel.openChapter(index)`。
- 菜单布局里进度条与亮度条等：`view_read_menu.xml:96-141` 亮度条（`seek_brightness`, max 255）；`view_read_menu.xml:144-238` 底部浮动按钮行 `fabSearch / fabAutoPage / fabReplaceRule / fabNightTheme`；`view_read_menu.xml:312-...` 目录（`ll_catalog`，`tv_catalog`=“目录”）、朗读、界面、设置、书评备忘等文字+图标按钮。

#### 目录（章节列表）
- 入口：菜单 `ll_catalog`（`ReadMenu.kt:586-591`）→ `runMenuOut { callBack.openChapterList() }` → `ReadBookActivity.openChapterList()`（`ReadBookActivity.kt:1848-1852`）：`tocActivity.launch(it.bookUrl)`，通过 `TocActivityResult` 接收选中章（`ReadBookActivity.kt:205-222`：读取 `index/pos/highlightLayoutTitleLength/highlightAnchorText/pdfPageIndex` 后 `viewModel.openChapter(...)`）。
- 形态：**独立全屏 Activity** `TocActivity`（`...\ui\book\toc\TocActivity.kt`），不是底部弹层：
  - 标题栏 + `TabLayout` + `ViewPager`（`TocActivity.kt:57-71`），Tab 用 `tabGravity = CENTER`；各 Tab 对应章节列表/书签/笔记等 Fragment（`ChapterListFragment.kt`、`BookmarkFragment.kt`、`HighlightFragment.kt`）；
  - Toolbar 里 `SearchView` 搜索章节（`TocActivity.kt:83-110`，`viewModel.searchKey = query`）；
  - 菜单 `res/menu/book_toc.xml`：倒序 `menu_reverse_toc`、使用替换 `menu_use_replace`、加载字数 `menu_load_word_count`、长章分卷 `menu_split_long_chapter`、展开目录 `menu_expand_toc`、目录正则 `menu_toc_regex`（仅本地 txt, `menu_group_text`）、导出书签/导出 markdown (`menu_export_bookmark` / `menu_export_md`)、日志 `menu_log`；各菜单组的显隐按当前 Tab 用 `onMenuOpened` 切换（`TocActivity.kt:80-198`）。
  - 章节列表布局 `fragment_chapter_list.xml` / `item_chapter_list.xml`（列表行）。
- 结论：上游的“目录/章节跳转”= 阅读菜单底部进度条（按页/按章）+ 独立全屏目录页；无弹层目录，无输入框跳章。

### 2.3 我方（legado / Flutter）

#### 章节跳转的主要入口
- 阅读菜单：`ReaderMenuPanel`（`widgets\reader\reader_menu_panel.dart`），底栏五键固定为“全文搜索/自动翻页/目录/朗读/设置”（`reader_menu_panel.dart:1455-1497`），行为：
  - “目录”按钮 → `onOpenCatalog` → `reader_screen.dart:1862` → `_openToc()`（`reader_screen.dart:1933-1950`）。
  - “自动翻页” → `onToggleAutoPage` → `_toggleAutoPage()`（`reader_screen.dart:1991-1997`）。
- 顶栏/双击等：菜单 `_performMenuAction` 里 `catalog` → `widget.onOpenCatalog()`（`reader_menu_panel.dart:772-773`）；点击分区动作 `catalog` → `_openToc()`（`reader_screen.dart:2134`）。

#### 进度条（章节跳转滑条，在阅读菜单内）
- `reader_menu_panel.dart:1686-1786` `_buildProgressRow`：
  - 文字行：左 `位置`（页模式：`页/章内页`；否则 `章/总章`），右 `整体进度百分比%`（`1709-1712, 1737-1743`）。**没有**参考版的左右“上一章/下一章”箭头按钮（注释说是为了对齐参考底行形态而移除，`1704-1708`）。
  - 滑条 `Slider`（key `reader-progress-slider`）：
    - 页模式（`progressBehavior == 'page'` 且该章页数 >1，`1696-1699`）：`min 0..max 章内页数-1`，`divisions = 页数-1`，`onChanged` 实时 `widget.onSeekPage!(value.toInt())`（→ `reader_screen.dart:1873-1874` → `_pageViewKey.currentState?.goToPage(page)`）（`1747-1761`）。
    - 章模式：`min 0..max 总章数-1`，`divisions = 总章数-1`，`onChanged` **每一步** `notifier.goToChapter(value.toInt())`（`1762-1781`）——拖动即跳章、无确认框。
  - 默认 `progressBarBehavior = 'page'`（`screens\reader_config_panel_data.part.dart:327`，读取判定 `722`，保存 `881`）。
  - 无 `readSliderMode`（菜单是否显示滑条）这个开关（参考版/上游均有；我方未实现，未在 Flutter 代码中找到）。
  - `readBarStyleFollowPage`：`styleFollowPage` 参数在 `reader_screen.dart:1878` → `reader_menu_panel.dart:68`（控制幕布跟随页，与滑条无关）。

#### 目录（章节列表）
- `TocScreen`（`screens\toc_screen.dart`），**独立全屏页面**（`Navigator.pushNamed(AppRoutes.toc, arguments: book)`，`reader_screen.dart:1939-1943`）：
  - 顶栏 `LegadoAppBar`（`toc_screen.dart:1181-1252`）：标题=当前章名 + `N / M`（`1199-1217`）；动作：搜索图标（点开顶栏 `TextField` 搜索，`1183-1195, 1219-1226`）、卷管理（目录 Tab 且有卷时，展开/折叠全部卷，`1231-1246`）、`⋮` 菜单（`1247-1251` → `_buildMenuItems`，`765-847`：txt 目录规则 / 长章分卷 / 重新解析目录 / 目录反转 / 目录显示反转 / 使用替换规则 / 加载字数 / 导出 / 导出 Markdown / 日志）。
  - `TabBar` 三个 Tab：目录 / 书签 / 标注（`1255-1275`），`TabBarView` 对应三页（`1277-1284`）。
  - 目录 Tab：章节列表；长按/下载图标重下章节（`1648-1676`）；点击章节 → `Navigator.of(context).pop(chapter.index)`（`1705`），回到阅读页后 `_openToc` 拿到 `int` → `goToChapter(result)`（`reader_screen.dart:1947-1949`）。
  - 右下角 FAB 展开菜单（`_buildJumpFab`，`1299-1334`）：定位当前章 / 到顶部 / 到底部 / 从当前章缓存。
  - 书签 Tab 点击 `pop(bookmark.chapterIndex)`（`1809`），标注 Tab 点击 `pop(chapterIndex)`（`2217`）。
  - 头部结构：只有顶栏（章名+N/M）+ TabBar；**没有**参考版的封面、书名、来源、`1 / 999` 徽标（均在 `TocScreen` 里不存在）。
  - 章节点击定位：参考版点章传 `chapterPos=0`；我方 `pop(chapter.index)`（等价 pos=0）。

### 2.4 差异（我方 vs 参考版）

| 维度 | 参考版 | 我方 | 来源 |
|---|---|---|---|
| 目录形态 | 底部弹层 `ReaderBookSheet`（`AppModalBottomSheet`，最大高 0.72 窗高） | **全屏页面** `TocScreen`（push 路由） | 参考 `ReaderBookSheet.kt:244-343`；我方 `toc_screen.dart:1181-1296`、`reader_screen.dart:1933-1950` |
| 目录头部 | 封面 + 书名 + 当前章标题 + `当前/总数` 徽标 + 来源名（可点弹源菜单） | 顶栏：当前章名 + `N / M`；无封面/书名/来源 | 参考 `ReaderBookSheet.kt:370-469`；我方 `toc_screen.dart:1199-1217` |
| Tab | 4 个：信息 / 目录 / 书签 / 笔记（可左右滑，Tab 长按进对应全屏页） | 3 个：目录 / 书签 / 标注；无“信息” | 参考 `ReaderBookSheet.kt:115-120, 275-342`；我方 `toc_screen.dart:1270-1275` |
| 章节搜索框 | 目录页内 `CompactSearchField`（常驻，“搜索章节…”）+ 3 个图标（替换规则/字数/倒序）+ `⋮` | 搜索按钮切顶栏 `TextField`；菜单集中在 `⋮` 下拉，无“字数/倒序”图标、无卷管理之外的其他入口 | 参考 `ReaderBookSheet.kt:728-778`；我方 `toc_screen.dart:765-847, 1183-1195, 1219-1251` |
| 当前章高亮/字数 | 高亮当前章行，右侧字数（可切）与下载状态 | 当前章标记 + 下载/重下按钮，字数由菜单控制 | 参考 `ReaderBookSheet.kt:803-849, 894-1055`；我方 `toc_screen.dart:1450-1720` |
| 目录滑条（菜单内） | 上一章按钮 + `ReadMenuSlider` + 下一章按钮；章模式松手才提交（`commitSliderValue → SeekToChapter`），页模式拖动实时 `SkipToPage` | 仅 “位置文字 + 百分比 + Slider”，**无上一章/下一章按钮**；章模式**拖动即连续 `goToChapter`**（无松手提交点、无确认框） | 参考 `ReadBookMenuBarBottom.kt:160-209, 96-119`；我方 `reader_menu_panel.dart:1686-1786` |
| 菜单显隐滑条 | `readSliderMode != "1"` 时显示滑条 | 无该开关，常显 | 参考 `ReadBookMenuBarBottom.kt:161`；我方 grep 无 `readSliderMode` |
| 菜单底栏按钮 | 按配置的按钮池（prev/next 等可配）；默认 5 键：搜索/自动翻页/目录/朗读/设置 | 固定 5 键，代码写死，无配置项 | 参考 `ReadMenuActionDefs.kt:188-287, 399-486`；我方 `reader_menu_panel.dart:1468-1497` |
| 跳章确认 | 参考版无确认（与上游不同：上游 `chapter` 模式首次会弹“章节跳转确认”） | 无确认 | 参考 `ReadBookViewModel.kt:1020-1023`；上游 `ReadMenu.kt:534-551`；我方 `reader_menu_panel.dart:1777-1780` |
| 目录关闭行为 | 弹层 dismiss；跳章后关闭弹层 | pop 回阅读页并传 `int` → `goToChapter` | 参考 `ReadBookRouteScreen.kt:885-893`；我方 `reader_screen.dart:1947-1949` |

---

## 三、自动翻页

### 3.1 参考版（legado-with-MD3）

#### 开启/停止
- 阅读菜单底栏按钮池 `"auto_page"`（`PlayArrow`，文案 `auto_next_page`，`isActive = state.isAutoPage`）：
  - 当前未自动翻页：点击 → `ReadBookIntent.ToggleAutoPage`，随后 `HideMenu`（关闭菜单进入自动翻页）（`ReadMenuActionDefs.kt:448-455`）。
  - 当前自动翻页中：点击 → `ReadBookIntent.OpenReadMenuRoute(ReadBookMenuRoute.AutoRead)`，打开自动翻页设置页（`ReadMenuActionDefs.kt:448-451`）。
- 自动翻页中点击屏幕（任意触发菜单的点击）：`showComposeActionMenu()` 判定 `isAutoPage` → 直接打开 `ReadBookMenuRoute.AutoRead`（而不是主菜单）（`ReadBookController.kt:626-634`）。
- 返回键（`BackHandler`）：`state.isAutoPage` 时执行 `StopAutoPage`（暂停/停止自动翻页）（`ReadBookRouteScreen.kt:240-248`）。
- `ToggleAutoPage` 处理：`ReadBookViewModel.kt:902` 发出 `ReadBookEffect.ToggleAutoPage` → `ReadBookController.kt:2510` → `onToggleAutoPage?.invoke() ?: toggleAutoPage()`；`toggleAutoPage()`（`ReadBookController.kt:2676-2684`）：若正在朗读则先停止朗读；若已在自动翻页则 `stopAutoPage()`，否则 `viewModel.setAutoPage(true)` 并启动息屏定时器 `onScreenOffTimerStart?.invoke()`。
- `stopAutoPage()`（`ReadBookController.kt:2686-2692`）：`viewModel.setAutoPage(false)`、`DismissSheet`、再次 `onScreenOffTimerStart?.invoke()`。
- `setAutoPage(active)` 写 `uiState.isAutoPage`（`ReadBookViewModel.kt:634-635`）。
- `StopAutoPage` intent：`ReadBookViewModel.kt:903` 发 `ReadBookEffect.StopAutoPage`；`ReadBookRouteScreen.kt:244` 等调用。

#### 设置界面（自动翻页设置页 = `AutoReadContent`）
- `AutoReadSheet.kt`（`AutoReadSheet` / `AutoReadContent`），被两处使用：
  - `ReadBookMenuBar.kt:883-905`：菜单路由 `ReadBookMenuRoute.AutoRead` 内的 `ReadBookMenuRoutePage(title = 自动翻页速度)` 中嵌入 `AutoReadContent`（自动翻页中点击屏幕或点击高亮的自动翻页按钮进入）。
  - `AutoReadSheet.kt:36-60`：`AppModalBottomSheet(title = auto_page_speed)` 包装同一套 `AutoReadContent`。
- 界面内容（`AutoReadSheet.kt:62-150`）：
  - 顶部居中显示“自动翻页速度” + 当前秒数（`%ds`，如 `10s`）（line 85-100）。
  - 一个 `TinySliderSettingItem`（标题“自动翻页速度”，描述为当前秒数），滑块范围 **`1f..120f`，`steps = 118`**（即整秒 1..120），拖动即写 `ReadBookIntent.UpdateConfig(ConfigUpdate.AutoReadSpeed(intSpeed))`（line 104-115）。
  - 三个动作按钮（`FilledTonalIconButton` + 下方 `labelSmall` 文案，行内 `SpaceEvenly`）：
    1. `ic_toc` 目录 → 关闭页并 `onOpenChapterList()`（`HideMenu` + `OpenChapterList`）（line 124-131、894-897）；
    2. `ic_auto_page_stop` 停止 → `onStopAutoPage()` 后关闭（line 132-139、898）；
    3. `ic_settings` 设置 → 关闭页并 `onShowPageAnimConfig()`（打开翻页动画配置页 `ShowPageAnimConfig`）（line 140-147、899-901）。
- **没有**“点击屏幕后的行为”选项；自动翻页期间点击屏幕固定为打开自动翻页设置页（`ReadBookController.kt:630`）。**没有**单独的“翻页间隔/速度”以外的自动翻页选项（如按页/按章、是否显示进度提示等均无独立开关）。

#### 默认值与范围
- `autoReadSpeed` 默认 **`10` 秒**（`ReadSettings.kt:56`，`ReadSettingsRepository.kt:423`），范围按上方滑块 `1..120` 秒（`AutoReadSheet.kt:75, 108`；`ReaderAutoPagePolicy.kt:13-14` 也 `coerceIn(1, 120)`）。
- 持久化：`ReadSettingsRepository.setAutoReadSpeed`（`ReadSettingsRepository.kt:173`），DataStore key `PreferKey.autoReadSpeed = "autoReadSpeed"`（`PreferKey.kt:107`）。
- 备份：`BackupConfig.kt:203` 的 `readPrefKeys` 包含 `PreferKey.autoReadSpeed` → **参考版自动翻页速度随备份导出**。

#### 自动翻页运行表现与停止条件
- 策略常量 `ReaderAutoPagePolicy.kt`：
  - `pageDurationMillis(speedSeconds) = speedSeconds.coerceIn(1, 120) * 1000L`（line 13-14）；
  - `visualMode(isEInkMode)`：墨水屏 = `DISCRETE`（逐页瞬切），否则 `PROGRESSIVE`（渐进推进下一页揭示）（line 10-11）。
  - `indicatorTopPx(progressPx, viewportHeightPx) = (progressPx - 1f).coerceAtLeast(0f)`：指示线位于揭示边缘上方 1px（line 17-18）。
- 运行逻辑 `ReaderCanvasSurface.kt`：
  - 状态变量 `autoPageRemainingMillis` 初始为 `pageDurationMillis(autoReadSpeedSeconds)`（line 383-384）。
  - `LaunchedEffect(autoPageActive, autoPagePaused, autoReadSpeedSeconds, ...)`（line 850-...）：
    - 未激活时重置剩余时间并返回（line 859-862）；
    - `autoPagePaused` 时暂停（不推进）——`autoPagePaused = state.menuVisible`（菜单打开时暂停）（line 864、`ReadBookRouteScreen.kt:745-746`）；
    - `DISCRETE`（墨水屏）：`delay(remaining)` 后若不能翻下一页则 `latestAutoPageStop()`，否则 `latestNextPage()`，并重置剩余时间（line 868-874）；
    - `PROGRESSIVE`：按 `elapsedMs / duration` 推进 `autoRevealPx`（line 887-...）；滚动模式下到书末**不自动关闭**（line 898 注释）；翻页模式下到达无法继续下一页时 `latestAutoPageStop()`（line 905-910）。
  - 运行期绘制（`ReaderCanvasSurface.kt:1683-1722`）：非滚动模式下把下一页预先录进快照层，按 `autoRevealPx` 从顶部裁切揭示下一页，并在揭示边缘画一条 1px 指示线，颜色 `autoPageIndicatorColor = LegadoTheme.colorScheme.primary`（`ReadBookRouteScreen.kt:716`）。
  - 自动翻页期间**禁用长按选区**（`ReaderCanvasSurface.kt:1101`）；翻页期间点击走 `showComposeActionMenu`（打开设置页）。
  - 没有常驻的浮动条/胶囊（从源码与截图 69/69b 均未见；进度只通过底栏“书名 + 页码/进度”与 1px 指示线体现，`ReadBookMenuBarTitle.kt`/底栏进度）。
- 自动翻页时如果开始朗读：`toggleAutoPage` 里若在朗读会先 `ReadAloud.stop`（`ReadBookController.kt:2677`），反之朗读流程也会先 `StopAutoPage`（`ReadBookController.kt:2660` 附近）。
- 自动翻页的“息屏定时器”：开启/关闭时都调用 `onScreenOffTimerStart?.invoke()`（`ReadBookController.kt:2682/2690`）——即息屏计时在自动翻页开关时重置（具体含义需查 `onScreenOffTimerStart` 绑定，未展开确认）。

### 3.2 Android 原版（legado-upstream）

#### 开启 / 停止
- 入口：阅读菜单底部浮动按钮 `fabAutoPage`（`view_read_menu.xml:180-185`，图标 `ic_auto_page`）；`ReadMenu.kt:565-569` → `runMenuOut { callBack.autoPage() }`。
- `ReadBookActivity.autoPage()`（`ReadBookActivity.kt:1800-1810`）：
  - 先 `ReadAloud.stop(this)`（自动翻页会停朗读）；
  - 若当前已在自动翻页 → `autoPageStop()`；
  - 否则 `binding.readView.autoPager.start()`、`binding.readMenu.setAutoPage(true)`（把菜单按钮图标切成 `ic_auto_page_stop`，`ReadMenu.kt:712-721`）、`screenTimeOut = -1L`、`screenOffTimerStart()`（保持常亮）。
- `autoPageStop()`（`ReadBookActivity.kt:1812-1819`）：`autoPager.stop()`、`readMenu.setAutoPage(false)`、`dismissDialogFragment<AutoReadDialog>()`、`upScreenTimeOut()`。
- 运行中点击屏幕 / 呼出菜单（`showActionMenu()`，`ReadBookActivity.kt:1781-1788`）：按优先级 `朗读中 → 朗读菜单`、`isAutoPage → showDialogFragment<AutoReadDialog>()`（自动翻页设置弹层）、`搜索结果显示中 → searchMenu`、否则 `readMenu.runMenuIn()`。
- 菜单显示/隐藏时 `onMenuShow()` 调 `autoPager.pause()`、`onMenuHide()` 调 `autoPager.resume()`（`ReadBookActivity.kt:2675-2684`）。
- 没有“返回键停止自动翻页”的显式逻辑（未在 ReadBookActivity 找到；上游靠菜单/弹层里的停止按钮）。

#### 设置弹层 `AutoReadDialog`
- `...\ui\book\read\config\AutoReadDialog.kt`，布局 `res/layout/dialog_auto_read.xml`：
  - 底部 Dialog（`Gravity.BOTTOM`，无 dim，`MATCH_PARENT x WRAP_CONTENT`，背景 `@color/background`）（`AutoReadDialog.kt:33-45`）；
  - 标题“自动翻页速度” `tvReadSpeedTitle` + 当前值 `tvReadSpeed`（`%ds`，下限 1 秒；`initData` 77-81）；
  - SeekBar `seekAutoRead`（`dialog_auto_read.xml:51` `android:max="120"`），初始 progress = `ReadBookConfig.autoReadSpeed`；拖动实时更新 `tvReadSpeed`；`onStopTrackingTouch` 写 `ReadBookConfig.autoReadSpeed = max(1, progress)` 并 `upTtsSpeechRate()`（同步朗读语速，91-94、118-124）；
  - 4 个按钮（`initEvent` 98-116）：
    - `llCatalog` 目录 → `callBack?.openChapterList()`（注意：此分支未 dismiss 弹层）；
    - `llMainMenu` 主菜单 → `callBack?.showMenuBar()` + `dismissAllowingStateLoss()`；
    - `llAutoPageStop` 停止自动翻页 → `callBack?.autoPageStop()`，并 `post { dismissAllowingStateLoss() }`；
    - `llSetting` 设置 → `showPageAnimConfig {}`（翻页动画配置，`upPageAnim` + `ReadBook.loadContent(false)`）。
  - 选项只有“速度”1..120 秒，无“点击屏幕行为”等其它选项。
- 默认值与存储：`ReadBookConfig.autoReadSpeed = appCtx.getPrefInt(PreferKey.autoReadSpeed, 10)`（`...\help\config\ReadBookConfig.kt:388`），setter `putPrefInt`（389-391）；key 见 `PreferKey.kt:136` `"autoReadSpeed"`。
  - 附注：`...\help\storage\Restore.kt:607` 有一处 `getPrefInt(PreferKey.autoReadSpeed, 46)` 的默认值 46（疑似恢复旧数据残留，未确认其用途）。

#### 运行表现与停止条件（`AutoPager.kt`）
- `start()`（`AutoPager.kt:30-41`）：`isRunning = true`，`isEInkMode = AppConfig.isEInkMode`，`readView.curPage.upSelectAble(false)`（**自动翻页期间禁用文字选择**）；墨水屏 → `postDelayed(this, autoReadSpeed * 1000L)`；非墨水屏 → `paint.color = ThemeStore.accentColor` + 记录时间 + `invalidate()`。
- `stop()`（43-55）：`removeCallbacks`、`upSelectAble(AppConfig.textSelectAble)`（恢复选择）、invalidate、reset、回收 canvasRecorder。
- `pause()/resume()`（57-76）：仅置 `isPausing` 并移除/重排回调。
- 翻页模式（非滚动）`onDraw()`（95-124）：把下一页录进 `canvasRecorder`，`withClip(0, 0, width, progress)` 画下一页（从顶部逐渐揭示），在 `progress-1 .. progress` 画 1px 指示线（accentColor），未暂停时 `postInvalidate()` 逐帧推进。
- `computeOffset()`（126-153）：`scrollOffsetRemain += height / (autoReadSpeed*1000) * elapsedTime`；滚动模式滚动；翻页模式 `progress += scrollOffset`，达到 `height` 时 `fillPage(NEXT)` 失败 → `stop()`，成功 → `reset()`。
- 墨水屏 `run()`（155-165）：`fillPage(NEXT)` 失败 → `stop()`，成功 → `postDelayed(this, speed*1000)`。
- 停止条件汇总：到达书末无法继续下一页（`stop()`）；用户点菜单停止按钮 / 弹层停止按钮；无其他自动停止。
- 无常驻浮条；反馈只有“下一页逐步揭示 + 1px 指示线”。
- 备份：上游 `BackupConfig.kt:128` 含 `autoReadSpeed` → 随备份导出。

### 3.3 我方（legado / Flutter）

#### 开启 / 停止
- 开关字段：`ReaderAdvancedConfig.autoPageTurn`（默认 `false`，`screens\reader_config_panel_data.part.dart:262`）；间隔 `autoPageTurnInterval`（默认 `10` 秒，263 行；读取 `593-595` 行：`prefs.getDouble('${_prefix}auto_interval') ?? 10` 再 `clamp(3, 120)` 附近）；方向 `autoPageTurnForward`（默认 `true` 下一章，264/596 行）。`_prefix = 'reader_adv_'`（`reader_config_panel_data.part.dart:7`）。
- 开启入口：阅读菜单底栏“自动翻页”按钮（`reader_menu_panel.dart:1474-1481`；`onToggleAutoPage`）→ `_toggleAutoPage()`（`reader_screen.dart:1991-1997`）：切换 `autoPageTurn` 并 `save()` + 推 Provider + `_syncAutoTimer()`。**不关闭菜单**，也不停止朗读（不同于参考版开启后 `HideMenu` / 停朗读）。
- 定时器 `_syncAutoTimer()`（`reader_screen.dart:999-1016`）：`Timer.periodic(Duration(seconds: seconds), …)`，`seconds = autoPageTurnInterval.round().clamp(3, 120)`；每次 tick：`cfg.autoPageTurnForward ? pageView.nextPageOrChapter() : pageView.prevPageOrChapter()`（**整页瞬间翻页**，按当前翻页动画模式执行）。未判断菜单可见性（菜单打开不暂停），未判断书末（由 `nextPageOrChapter` 自行处理），没有到达书末自动停止逻辑。
- 停止入口：
  - 菜单“自动翻页”按钮再次点击（`_toggleAutoPage`）；
  - 运行时浮条 `AutoTurnPanel` 的停止按钮（`auto_turn_panel.dart:102-106`，`onStop: _toggleAutoPage`，`reader_screen.dart:1841`）。
- 进入页面/配置变更时 `_syncAutoTimer()`（`reader_screen.dart:834, 2234`），dispose 时取消（`586`）。

#### 设置界面
- 位置：阅读菜单 `onOpenAdvancedConfig` → `_openAdvancedConfig`（`reader_screen.dart:1864, 2228-2229`）打开 `ReaderConfigPanel`（高级配置面板）；其中 `_groupCard(_buildAutoPageTurn())`（`screens\reader_config_panel.dart:217, 232, 288`）。
- `_buildAutoPageTurn`（`screens\reader_config_panel_builders.part.dart:61-134`）：
  - `SwitchListTile` “启用自动翻页”（`AppStrings.enableAutoPageTurn`）→ `autoPageTurn`；
  - 开启后显示间隔 `Slider`：`min: 3, max: 60, divisions: 57`（即整秒 3..60），文案 `AppStrings.autoPageTurnIntervalLabel(秒)`（`90-99`）；
  - 翻页方向 `SegmentedButton<bool>`：`true` = 下一章（`AppStrings.nextChapter`），`false` = 上一章（`109-127`）；
  - 拖动/切换即 `_commit()` 保存（`_commit` 在 State 里调 `_config.save()` 等），无确认。
- 选项与参考版/上游对比：
  - 我方的范围 3..60（设置页）与参考/上游的 1..120 不同；运行时浮条步进按 3..120 夹取（`auto_turn_panel.dart:43-44, 80-93`，`reader_screen.dart:2002`）——**配置页上限 60、浮条上限 120、定时器夹取 3..120，存在口径不一致**。
  - 我方多出“翻页方向（下一章/上一章）”配置，参考版/上游均无。
  - 我方**没有**“点击屏幕后的行为”选项；自动翻页进行中点击屏幕按九宫格配置（默认点击中央 = 显示菜单，`_handleTap`，`reader_screen.dart:2070-2147`），菜单可弹出但不暂停定时器。

#### 自动翻页运行表现
- 运行时浮条 `AutoTurnPanel`（`widgets\reader\auto_turn_panel.dart:12-117`，挂载在阅读页 `Positioned(bottom: 24)`，`reader_screen.dart:1827-1848`，条件 `autoPageTurn && !showControls && !aloudActive`）：
  - 胶囊 `Material(elevation:3, surfaceContainerHigh, 圆角 20)`，内容：“自动翻页”标签 + `−` / `10 秒` / `＋`（步进 `stepSeconds = 5`，范围 3..120，`42-44, 79-94`）+ 分隔线 + 目录 / 停止 / 设置（`Symbols.format_list_bulleted_rounded / stop_circle_rounded / style_rounded`）三个图标按钮（`96-111`）。
  - `onIntervalChanged` → `_setAutoPageInterval`（`reader_screen.dart:2000-2007`）：`clamp(3, 120)` 保存并重建定时器。
  - `onOpenCatalog` → `_openToc()`；`onOpenSettings` → `ReaderSettingsSheet.show(context)`（「界面」设置弹层，不是“自动翻页设置页”）。
- 无渐进揭示、无 1px 指示线（参考版/上游的 `AutoPager` 逐帧揭示下一页 + 指示线），也无墨水屏专用分支；每 N 秒调用一次翻页方法（走页面翻转动画）。
- 无“自动翻页时禁止长按选区”的门控（见 1.4 表）。
- 无“自动翻页时禁止朗读 / 朗读时停自动翻页”的互斥（`_toggleAutoPage` 不涉及 audio；`_onReadAloudTap` 也不停自动翻页）。

### 3.4 差异（我方 vs 参考版）

| 维度 | 参考版 | 我方 | 来源 |
|---|---|---|---|
| 开启入口 | 菜单底栏 `auto_page` 按钮：未开启→`ToggleAutoPage` + `HideMenu`；已开启→打开 `ReadBookMenuRoute.AutoRead` 页 | 菜单底栏“自动翻页”按钮：切换开关，**不关菜单**；再点即关 | 参考 `ReadMenuActionDefs.kt:448-455`；我方 `reader_menu_panel.dart:1474-1481`、`reader_screen.dart:1991-1997` |
| 默认速度 | `autoReadSpeed = 10` 秒（1..120） | `autoPageTurnInterval = 10` 秒（设置页 3..60；浮条/定时器 3..120） | 参考 `ReadSettings.kt:56`、`AutoReadSheet.kt:108`；我方 `reader_config_panel_data.part.dart:263`、`reader_config_panel_builders.part.dart:91-94`、`auto_turn_panel.dart:42-44` |
| 速度范围 | 1..120（滑块步进 1） | 设置页滑块 3..60（步进 1）；浮条步进 5，范围 3..120 | 参考 `AutoReadSheet.kt:75, 108`；我方 `reader_config_panel_builders.part.dart:92-94`、`auto_turn_panel.dart:42-44, 79-93` |
| 设置形态 | 菜单路由页 `ReadBookMenuRoutePage("自动翻页速度")` 内嵌 `AutoReadContent`：标题+秒数+滑块+3 按钮（目录/停止/设置→翻页动画配置） | 高级配置面板 `ReaderConfigPanel` 里的卡片：开关 + 滑块 + 方向段控；另有运行时底部浮条 `AutoTurnPanel`（−/10秒/＋/目录/停止/设置） | 参考 `AutoReadSheet.kt:62-150`、`ReadBookMenuBar.kt:883-905`；我方 `reader_config_panel_builders.part.dart:61-134`、`auto_turn_panel.dart:12-117` |
| 方向配置 | 无（固定向后翻页） | 有“下一章/上一章”分段控件（`autoPageTurnForward`） | 参考 `ReaderAutoPagePolicy.kt`/`AutoReadSheet.kt`；我方 `reader_config_panel_builders.part.dart:103-127` |
| 点击屏幕行为 | 自动翻页中点击屏幕 → 打开自动翻页设置页（`showComposeActionMenu` 判 `isAutoPage` → `ReadBookMenuRoute.AutoRead`） | 无专门分支：按九宫格配置执行（默认中央显示菜单） | 参考 `ReadBookController.kt:626-634`；我方 `reader_screen.dart:2070-2147` |
| 菜单打开时 | 自动翻页暂停（`autoPagePaused = state.menuVisible`） | 定时器不暂停（`Timer.periodic` 未判 `showControls`） | 参考 `ReadBookRouteScreen.kt:745-746`、`ReaderCanvasSurface.kt:864`；我方 `reader_screen.dart:1000-1016` |
| 运行时提示 | 翻页动画：下一页逐步揭示 + 揭示边缘 1px 指示线（primary 色）；墨水屏为逐页瞬切 | 无揭示/指示线；瞬间调用 `nextPageOrChapter`；底部常驻 `AutoTurnPanel` 胶囊（参考版无此胶囊） | 参考 `ReaderCanvasSurface.kt:1683-1722, 850-910`；我方 `reader_screen.dart:1006-1015, 1827-1848`、`auto_turn_panel.dart` |
| 停止条件 | 到书末翻页模式自动 `latestAutoPageStop()`（滚动模式到书末不自动关闭）；返回键 `BackHandler` 在 `isAutoPage` 时 `StopAutoPage`；设置页“停止”按钮 | 浮条停止/菜单按钮停止；无返回键停止逻辑；书末由 `nextPageOrChapter` 决定（未见自动关 section） | 参考 `ReadBookRouteScreen.kt:240-248`、`ReaderCanvasSurface.kt:874, 905-910`；我方 `auto_turn_panel.dart:102-106`、`reader_screen.dart:1006-1015` |
| 与朗读关系 | 开始自动翻页会 `ReadAloud.stop`；开始朗读会 `StopAutoPage` | 无互斥 | 参考 `ReadBookController.kt:2676-2692, 2660`；我方 `reader_screen.dart:1991-1997, 1968-1988` |
| 选区 | 自动翻页期间禁用长按选区 | 未禁用 | 参考 `ReaderCanvasSurface.kt:1101`；我方 `reader_text_content.dart:1552` |
| 设置存储键 | `autoReadSpeed`（prefs/DataStore，备份 `readPrefKeys` 包含） | `reader_adv_auto_page_turn` / `reader_adv_auto_interval` / `reader_adv_auto_forward`（SharedPreferences）；未使用 `autoReadSpeed` | 参考 `PreferKey.kt:107`、`BackupConfig.kt:203`；我方 `reader_config_panel_data.part.dart:7, 593-596, 810-812` |

---

## 四、实现所需的信息

### 4.1 三处改动各自需要修改的文件（我方 Flutter 侧）

#### ① 正文长按菜单
- `flutter_legado\lib\src\widgets\reader\text_selection_panel.dart` — `ReaderSelectionToolbar`（浮条形态、按钮/分隔线/更多/齿轮、`_ReaderToolbarLayoutDelegate` 落位、`TextSelectionPanel` 段落面板）。
- `flutter_legado\lib\src\widgets\reader\selection_menu_actions.dart` — 各菜单项动作执行器（复制/分享/浏览器/朗读/书签/替换/字典/全文搜索/编辑）。
- `flutter_legado\lib\src\models\selection_menu_config.dart` — 菜单 id/默认顺序/已实现项集合/`SelectionMenuConfig` 分组与编解码。
- `flutter_legado\lib\src\widgets\reader\text_select_menu_config_sheet.dart` — 菜单项配置 Sheet。
- `flutter_legado\lib\src\widgets\reader\reader_text_content.dart` — 长按手势入口（`GestureDetector`，1552-1572）、选区/手柄绘制（1985-2041）、选区灰块、手柄热区与拖拽。
- `flutter_legado\lib\src\widgets\reader\reader_text_selection.dart` — 选区模型、手柄常量、行内偏移映射。
- `flutter_legado\lib\src\screens\reader_config_panel_data.part.dart` — `ReaderAdvancedConfig` 的 `textSelectMenuConfig/expandTextMenu/showSelectMenuIcon/selectVibrator` 默认值、读写与保存。
- `flutter_legado\lib\src\models\...` 无需新增；`flutter_legado\lib\src\l10n\app_strings.dart`（若新增/改动菜单文案，如“编辑菜单项”“多行展示”“展示图标”等已有，新增才改）。
- 若做到参考版的“笔记内联快速标记卡（MarkingSelectionMenu）”：需改 `widgets\reader\marking_sheet.dart`（内联模式）并在 `text_selection_panel.dart` 的 `menu_mark` 分支接线；若补齐参考版 AI 净化/AI 改写/插入 BGM，则涉及 Rust/FFI 新能力（超出本次三处交互范围）。

#### ② 章节跳转
- `flutter_legado\lib\src\widgets\reader\reader_menu_panel.dart` — 进度条行 `_buildProgressRow`（1686-1786）、底栏五键（1462-1497）、`_performMenuAction`（`catalog`/`auto_page` 分支 772-798）。
- `flutter_legado\lib\src\screens\reader_screen.dart` — `_openToc`（1933-1950）、`onSeekPage` 接线（1873-1874）、菜单面板参数（progressBehavior 等）。
- `flutter_legado\lib\src\screens\toc_screen.dart` — 目录全屏页（若改为参考版底部弹层，需新建弹层组件或改造本页；含头部/Tab/搜索/菜单/FAB）。
- `flutter_legado\lib\src\providers\reader\reader_notifier.dart` — `goToChapter`（若需改为松手提交、加确认框等）。
- `flutter_legado\lib\src\screens\reader_config_panel_data.part.dart` — `progressBarBehavior`（默认 `'page'`，327 行）、如需新增 `readSliderMode` 等开关。
- `flutter_legado\lib\src\l10n\app_strings.dart` — 若有新增文案（章节搜索、上一章/下一章等已有）。
- 若目录改底部弹层并复用参考版头部（封面/书名/来源），需使用已有的书籍数据/覆盖/来源字段（`Book`、订阅源），可能还要动 `routes.dart`/`app_routes.dart`（`AppRoutes.toc` 注册）。

#### ③ 自动翻页
- `flutter_legado\lib\src\screens\reader_screen.dart` — `_syncAutoTimer`（999-1016）、`_toggleAutoPage`（1991-1997）、`_setAutoPageInterval`（2000-2007）、浮条挂载（1827-1848）、菜单面板参数传递（1858-1879）、`_handleTap`（若改自动翻页中点击行为）。
- `flutter_legado\lib\src\widgets\reader\auto_turn_panel.dart` — 运行时浮条（若按参考版移除或改造）。
- `flutter_legado\lib\src\screens\reader_config_panel_builders.part.dart` — `_buildAutoPageTurn`（设置 UI：开关/滑块 3..60/方向段控，61-134）。
- `flutter_legado\lib\src\screens\reader_config_panel.dart` — 挂载分组卡片（217/232/288 行附近）。
- `flutter_legado\lib\src\screens\reader_config_panel_data.part.dart` — `autoPageTurn/autoPageTurnInterval/autoPageTurnForward` 默认、读写、保存（10-12、262-264、593-596、810-812 行）；若对齐参考版需评估迁移到 `autoReadSpeed` 键。
- `flutter_legado\lib\src\widgets\reader\reader_page_view.dart` / `widgets\reader\turn\reader_turn_view.dart`（及 `turn\painters\*`）— 若实现参考版式“下一页逐步揭示 + 1px 指示线”/墨水屏分支需改翻页渲染层。
- `flutter_legado\lib\src\widgets\reader\reader_text_content.dart` — 若加“自动翻页时禁长按选区”门控需把状态透传到此（目前只有 `selectText`）。
- `flutter_legado\lib\src\l10n\app_strings.dart` — 若新增“自动翻页速度”等文案（部分已有）。

### 4.2 是否涉及 Rust / Flutter FFI、数据库、备份

- **不涉及 Rust/Flutter FFI**：三处交互涉及的设置/状态全部在 Flutter 侧的内存与 SharedPreferences（`reader_adv_*`、`textSelectMenuConfig`、`expandTextMenu`、`showSelectMenuIcon` 等，均由 `screens\reader_config_panel_data.part.dart` 的 `SharedPreferences` 读写：`810-812, 932-935`）。阅读配置面板数据只读 prefs，不读写 DB；章节跳转的章节读取走已有的 `ReaderNotifier`/Rust Bridge 接口（本次无需改契约）；不涉及 `docs/API_CONTRACT.md` 更新。
- **不涉及数据库表结构**：无新增表/字段；`textSelectMenuConfig`/`expandTextMenu`/`showSelectMenuIcon`/`selectVibrator` 均为偏好键（`constants\pref_keys.dart:471/474/477` 与 `selectVibrator` 字符串键）。
- **不需要新增依赖**：现有依赖已覆盖（`material_symbols_icons`、`share_plus`、`url_launcher`、`flutter_riverpod`、`shared_preferences` 等；参考版所需的 `ReorderableListView`/`Slider`/`Overlay`/`Wrap`/`TabBar` 都是 Flutter SDK 能力）。
- **备份/恢复影响（我方现状）**：
  - 我方备份 `appPrefs` 的采集规则：`RestoreIgnorePrefs.collectForBackup`（`services\restore_ignore_prefs.dart:401-422`）导出**除 `alwaysIgnoreKeys` / `backupExcludedKeys` 外的全部偏好**，并受恢复忽略选项过滤：`keyIsNotIgnore`（367-399）在 `ignore['readConfig'] == true` 时排除 `readPrefKeys` 内的键。
  - `textSelectMenuConfig`、`expandTextMenu`、`showSelectMenuIcon` **不在** `readPrefKeys`（`restore_ignore_prefs.dart`）也不在任何忽略组 → **任何忽略组合下都随 appPrefs 导出与恢复**（「忽略阅读配置」也不过滤它们，见 2027-01-02 更正）；`autoReadSpeed` 在 `readPrefKeys` 内 → 随备份导出，但勾选“忽略阅读配置”时不导出/不恢复。
  - 我方自动翻页实际使用的 `reader_adv_auto_page_turn` / `reader_adv_auto_interval` / `reader_adv_auto_forward` **不在** `readPrefKeys`（也不在 `alwaysIgnoreKeys`）→ 随备份导出，且**不受“忽略阅读配置”过滤**。
  - 我方代码中 `autoReadSpeed` 键目前**无文本阅读侧消费者**（grep 只命中 `restore_ignore_prefs.dart:124` 与漫画 `mangaAutoReadSpeed`）——《阅读》自动翻页不使用它。因此恢复参考版/上游备份里的 `autoReadSpeed` 不会影响我方文本自动翻页速度；反向我方备份也不会按参考版语义恢复。
  - 参考版：`BackupConfig.kt:203` 的 readPrefKeys 仅含 `autoReadSpeed`；未收录 `expandTextMenu/showSelectMenuIcon/textSelectMenuConfig`（grep 全仓无命中）。
    - **2027-01-02 更正**：readPrefKeys 是「忽略阅读配置」勾选时的**过滤名单**，不是导出白名单；三键不在任何忽略组 → 按 `keyIsNotIgnore` 的 `else -> true` 分支，参考版**同样始终导出/恢复**长按菜单配置（与自动翻页速度一起吃「忽略阅读配置」过滤的只有 `autoReadSpeed`）。
  - 上游：`BackupConfig.kt:128` 仅含 `autoReadSpeed`，同样未收录 `textSelectMenuConfig/expandTextMenu`（同上述更正：始终随备份导出/恢复）。
  - 结论/待确认（2027-01-02 更新）：长按菜单三键按参考版真实语义「始终随备份往返」——我方已撤回任何排除，无需再裁决；自动翻页速度若要兼容参考版备份，需要决定是否把 `reader_adv_auto_interval` 迁移到 `autoReadSpeed`（或双读）。

### 4.3 现有测试与建议补充的 Flutter 界面测试

现有相关测试（均可作为改动回归基线）：
- 长按/选区：`flutter_legado\test\widget\reader_selection_toolbar_test.dart`、`reader_char_selection_test.dart`、`reader_selection_turn_guard_test.dart`、`reader_wiring_1a_test.dart`、`text_selection_menu_test.dart`、`test\unit\reader_selection_mapping_test.dart`、`selection_menu_config_test.dart`、`test\unit\text_selection_offset_test.dart`。
- 目录：`test\widget\toc_reverse_display_test.dart`、`toc_volume_collapse_test.dart`、`toc_chapter_cache_state_test.dart`、`toc_persistence_writeback_test.dart`、`reader_toc_return_reload_test.dart`、`reader_toc_rule_dialog_test.dart`、`test\unit\read_config_reverse_toc_display_test.dart`。
- 自动翻页：`test\widget\auto_turn_panel_test.dart`、`test\unit\manga_auto_read_test.dart`（漫画）。

建议补充的 Flutter 界面测试（按改动落点）：
1. 长按菜单（widget test）：
   - 长按正文 600ms（或对齐后时长）后出现选区灰块 + 2 个手柄 + 浮条；浮条项顺序与配置一致；
   - 浮条水平落位在选区左边界对齐（若对齐参考版）且不越界（360dp/小屏）；
   - 无分隔线 / 单按钮 ⋮/齿轮行为（若改造）：点击折叠项按钮打开二级列表、点击“编辑菜单项”打开配置 Sheet；
   - “更多/折叠项”不再打开 `TextSelectionPanel`（或保留旧路径时专门断言）；
   - 带 `expandTextMenu=false/true` 两种形态、`showSelectMenuIcon=false` 时无图标；
   - 配置 Sheet 保存后浮条顺序/分组即时更新；
   - 自动翻页开启时长按不选区（若对齐）。
2. 章节跳转（widget test）：
   - 目录弹层形态（若改造）：点击目录打开弹层、4/3 个 Tab 切换、头部 `当前/总数` 文本、章节点击后弹层关闭并触发 `goToChapter`；
   - 进度条：页模式拖动只调 `goToPage`；章模式仅松手调 `goToChapter`（或按当前行为拖动即跳）与上下章按钮存在性；`progressBarBehavior='chapter'` 时显示 `章/总章`；
   - 目录搜索输入过滤、`readSliderMode='1'` 时滑条隐藏（若实现）。
3. 自动翻页（widget test）：
   - 菜单点击自动翻页后菜单关闭（若对齐参考版）、定时器按间隔翻页；开启后点击屏幕打开自动翻页设置页（若对齐）；
   - 设置页/浮条范围与默认值（1..120、默认 10、步进）、方向配置是否存在；
   - 自动翻页时菜单打开暂停、返回键停止、到书末自动停止（若对齐）；
   - 自动翻页时选中/长按禁用（若对齐）；
   - 备份恢复：`autoReadSpeed` 与 `reader_adv_auto_interval` 的迁移/兼容逻辑（若做键迁移）。

### 4.4 需要用户决定的地方

1. **目录形态：底部弹层 vs 全屏页**
   - 参考版：底部弹层 `ReaderBookSheet`，4 Tab（信息/目录/书签/笔记），头部含封面、书名、当前章标题、`当前/总数`、来源名（可弹源菜单）；搜索框常驻目录页顶部，另带替换/字数/倒序图标 + ⋮ 菜单。
   - 我方现状：全屏页 `TocScreen`，3 Tab（目录/书签/标注），顶栏仅当前章名 + `N / M`，搜索为顶栏切换输入框，菜单集中在 ⋮。
   - 改成参考版弹层是结构级改动（要新做底部弹层组件、头部、Tab 结构；是否保留“信息”Tab 需确认，我方当前没有“信息”Tab/来源弹层）。请决定是否按参考版改成弹层，以及 Tab 数量（3 还是 4）。

2. **长按菜单项集合与“标注/高亮”**
   - 参考版默认 14 项（含 AI 净化/AI 改写/插入 BGM 前后，另有系统 PROCESS_TEXT 第三方项）；我方仅 10 项实现（缺 AI 2 项、BGM 2 项、PROCESS_TEXT）。补齐 AI/BGM 需新增能力与 FFI，不在当前能力内。
   - 参考版菜单无独立“高亮”项（高亮通过“笔记/标记”内联卡片或 `MarkingEffect` 完成，且 `menu_mark` 走 `MarkingSelectionMenu` 快速标记卡）；我方保留了旧的“高亮”二级入口（在段落面板内）与 `MarkingSheet`。请决定：是否按参考版隐藏/替换旧“高亮”入口、是否引入内联快速标记卡、是否补齐 AI/BGM/PROCESS_TEXT 项（或保留我方现状）。
   - 参考版菜单的“笔记” `menu_mark` 对包含标题的选区会与 `menu_ai_clean/menu_ai_rewrite` 一起被过滤；我方无标题选区场景（正文不选标题）。

3. **长按菜单样式细节（是否严格对齐）**
   - 参考版：项间无分隔线、右侧单一 ⋮/齿轮、图标 16dp `onSurface`、卡片 `surfaceBright`、水平按选区起点左对齐、宽 = 窗宽−32dp。
   - 我方：项间有 `VerticalDivider`、固定“更多(…)+齿轮”两按钮、“更多”打开段落底部面板、图标 22dp `primary`、卡片 `surfaceContainerHighest`、水平选区居中、宽 = 屏宽−24dp。
   - 这些是用户可见的视觉/交互差异；是否全部按参考版改需要确认（尤其“更多”后者是打开段落面板还是折叠项列表）。

4. **长按判定与反馈**
   - 参考版/上游均是固定 600ms 长按时长、`LongPress`/`TextHandleMove` 振动；我方走 `GestureDetector` 默认长按时长 + `selectionClick` 振动。
   - 手柄细节：参考版空心圆仅描边 + 阴影；我方白色填充圆 + 无阴影 + 页底圆心内缩。是否对齐。

5. **章节跳转进度条行为**
   - 参考版：滑条两侧有上一章/下一章圆形图标按钮；章模式松手才跳（`commitSliderValue → SeekToChapter`），页模式拖动即 `SkipToPage`；有 `readSliderMode` 可隐藏滑条；无确认框。
   - 上游：进度条行是文字按钮 `tv_pre`（上一章） + `seek_read_page`（SeekBar） + 文字按钮 `tv_next`（下一章）；章模式首次跳转弹“章节跳转确认”对话框；`progressBarBehavior` 默认 `"page"`。
   - 我方：无上一章/下一章按钮；只有 `位置文字 + 百分比 + Slider`；章模式拖动即每步 `goToChapter`；无确认框；无 `readSliderMode`。若要对齐参考版，请确认是否恢复两侧章节按钮、章模式改为松手提交，并明确“章节跳转确认”按参考版（无）还是按上游保留。

6. **自动翻页的选项与范围**
   - 参考版/上游：只有速度 1..120 秒（默认 10），无方向配置；菜单里无运行时浮条。
   - 我方：设置页 3..60（默认 10）、方向“下一章/上一章”、运行时胶囊浮条（步进 5、范围 3..120）。
   - 请决定：是否改为参考版 1..120、是否移除“方向”配置、是否移除运行时浮条并改为参考版“自动翻页中点击屏幕 → 自动翻页设置页/菜单路由页”；浮条若保留，其范围/步进是否统一。

7. **自动翻页的交互语义**
   - 参考版：开启自动翻页会先停朗读、并隐藏菜单；菜单打开时暂停；返回键停止；到书末（翻页模式）自动停止；自动翻页期间禁止选区与长按；非墨水屏渐进揭示下一页 + 1px 指示线，墨水屏逐页瞬切；自动翻页中点击屏幕打开自动翻页设置页。
   - 上游：开启时停朗读并保持常亮；菜单显示/隐藏时 pause/resume；到书末停止；自动翻页期间 `upSelectAble(false)` 禁止选区；`AutoPager` 同款渐进揭示/1px 指示线；无返回键停止、无专门“点击屏幕打开设置页”（走 `showActionMenu` 判 `isAutoPage` 显示 `AutoReadDialog`，与参考一致）；设置页有目录/主菜单/停止/设置 4 按钮（参考版 AutoReadContent 为目录/停止/设置 3 按钮，无“主菜单”）。
   - 我方：无朗读互斥、不暂停、不禁止选区、无渐进/指示线、无书末自动停、无返回键停止。请确认是否按参考版补齐这些行为（以及是否同时对齐上游的“保持常亮/息屏定时器”逻辑——我方 `_reprioritizeKeepLight` 目前只在点击交互时调用，需确认自动翻页是否需要重排保持亮屏）。

8. **自动翻页速度存储键 / 备份**
   - 参考版/上游：`autoReadSpeed` 参与备份；我方文本自动翻页使用 `reader_adv_auto_interval`（不在 `readPrefKeys`，`autoReadSpeed` 对文本阅读无消费者）。
   - 请决定：是否把自动翻页速度迁移为/双读 `autoReadSpeed`（以兼容参考版/上游备份），以及“忽略阅读配置”恢复时是否包含 `reader_adv_auto_*`（目前不受该忽略项控制）。

9. **长按菜单配置的备份范围**（2027-01-02 已核实并更正，原“待确认”项关闭）
   - 参考版/上游：`textSelectMenuConfig`/`expandTextMenu`/`showSelectMenuIcon` 不在 `alwaysIgnoredPreferenceKeys`、也不在任何忽略组（readPrefKeys 只是「忽略阅读配置」勾选时的过滤名单，不是导出白名单）→ 按 `keyIsNotIgnore` 的 `else -> true`，**任何忽略组合下都随 appPrefs 导出与恢复**。
   - 我方：三者不在 `alwaysIgnoreKeys`、也不在 `readPrefKeys` → 同样始终随备份导出与恢复，与参考版一致（见 `test\unit\selection_menu_config_test.dart` 的断言）。

10. **菜单项分组与“隐藏”组**
    - 参考版配置 Sheet 有 3 组（一级/折叠/隐藏）并支持拖拽；上游只有 bar/more 两组；我方实现为 3 组（一级/折叠/隐藏），且折叠项在常规浮条中不显示（被“更多”面板替代）。若浮条改为参考版形态（折叠项二级列表），配置/折叠组的展示逻辑需同步调整——需确认是否按参考版实现二级折叠列表。

（以上“参考版/上游/我方”的行号均见前文章节。）

编写者：ZCode 主代理派发的调研子代理（主代理已阅读全文并据此安排实现） ｜ 2026-12-29
