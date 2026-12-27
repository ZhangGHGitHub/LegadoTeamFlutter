# 调研报告：分组管理改造为底部面板 + 「[布局告警] A RenderFlex overflowed by 27 pixels on the right」定位

- 编写：调研子代理，2026-12-27
- 性质：只读调研。未修改任何源码、未执行 cargo/flutter 构建或测试命令；本文件为唯一写入产物。
- 任务：① 为「分组管理改底部面板（Bottom Sheet）」出实施方案（回答参考版结构、原版差异、我方现状、改造计划四问）；② 定位反复出现的「[布局告警] A RenderFlex overflowed by 27 pixels on the right」（回答日志出处、529 三次告警场景、嫌疑组件与尺寸、修复与复现测试四问）。

## 路径约定（全文缩写）

- `legado/` = `D:\OH-WorkSpace\LegadoTeam\legado`（我方项目；UI 在 `flutter_legado/`，文档在 `docs/`）
- `md3/` = `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（参考版，用户可见行为基线）
- `up/` = `D:\OH-WorkSpace\LegadoTeam\legado-upstream`（原版，语义基线）
- `sdk/` = `D:\Flutter\SDK\flutter\packages\flutter\lib\src`（Flutter SDK 源码）

## 结论速览

- 任务一：参考版分组管理是 `AppModalBottomSheet` 底部面板（高度上限 0.8×容器高、头部 startAction/标题/endAction 三区、内容为 160dp 自适应网格卡片 + 长按拖柄排序）；原版是 0.9×0.9 居中 DialogFragment。我方现为整页 `BookGroupScreen`（路由 `/book_groups`，3 个入口）。改造方案：新建 `group_manage_sheet.dart` 面板壳，持久化逻辑全部原样复用，`group_edit_dialog.dart`/`group_select_sheet.dart` 无需改动，BookApi/FFI/Rust 零改动；需改 3 个入口 + 删路由 + 调整约 10 个测试文件。估算 1.5~2.25 人日，主要风险为面板手势与列表拖拽冲突、几何断言测试回归。
- 任务二：「[布局告警]」由 `legado/flutter_legado/lib/main.dart:37-39` → `lib/src/services/crash_log_service.dart:229-232` 写入 app_log.txt，内容仅时间戳 + 单行消息（无堆栈、无法直接识别组件）。529 三次告警（10:50:35 / 10:51:05 / 10:57:02）均指向**书架管理页底部多选操作条 Row**（`bookshelf_manage_screen.dart:786-818`）：尺寸计算 48(Checkbox)+≈51(「已选 N 本」)+4×64(按钮)≈355 对比可用 328 → 溢出 ≈27px 精确吻合；同页两条告警的机制是 `_onBookshelfBooksChanged`（:113-131）清空选中使操作条销毁、回写勾选后重建（新 RenderFlex 实例、去重标志复位）。修复：压缩 4 个 TextButton（minimumSize 48×40、水平 padding 8）+ 计数文本 Flexible 省略；复现测试：1080×1920@3.0 画布下带勾选 pump 管理页并断言 `takeException() isNull`——修复前失败、修复后通过。

---

# 第一部分：分组管理改造为底部面板

## 1. 参考版面板完整结构（问题 1）

### 1.1 容器：AppModalBottomSheet

`md3/app/src/main/java/io/legado/app/ui/widget/components/modalBottomSheet/AppModalBottomSheet.kt`（274 行）

- 签名与参数：:48-59（title、startAction、endAction、content 等）。
- 双分支实现：miuix `WindowBottomSheet` 分支 :66-126（`enableWindowDim = true` :103，遮罩变暗窗口）；M3 `ModalBottomSheet` 分支 :128-228。
- M3 分支细节：
  - **展开状态**：`rememberBottomSheetState(initialValue = Hidden, enabledValues = {Hidden, Expanded})`，打开即完全展开 :129-132。
  - **高度**：`maxHeight = 容器高度 × 0.8f` :134-137（面板最高占屏幕 80%）。
  - **外观**：`containerColor = surfaceContainer`、顶部拖拽小横条 `BottomSheetDefaults.DragHandle`、`contentWindowInsets`、`sheetGesturesEnabled` :145-152。
  - **内容 Column**：`padding(start=16, end=16, bottom=16)` + `heightIn(max = maxHeight)` + `animateContentSize` :155-169。
  - **头部 Box**（底部 padding 16 :178）：startAction 居左 `CenterStart` :181-193；标题居中（titleMediumEmphasized、maxLines=1、ellipsis、**水平 padding 56** 避让两侧按钮）:195-205；endAction 居右 `CenterEnd` :207-219。
  - 内容区 `content()` :223。
- 关闭：`onDismissRequest` 回调（点遮罩 / 下拉 / 返回键触发）。

### 1.2 内容：GroupManageSheet

`md3/app/src/main/java/io/legado/app/ui/main/bookshelf/GroupManageSheet.kt`（378 行；:128-287 为面板 wrapper，:290-377 为网格项）

- **标题**：常态「分组管理」、编辑态切「分组编辑」:131（字符串 group_manage / group_edit）。
- **startAction（左侧）**：仅编辑态且 `groupId > 0 || groupId == Long.MIN_VALUE` 时显示「删除」（GroupDeleteAction）:132-145。
- **endAction（右侧）**：
  - 常态：「+」按钮（MediumTonalButton，Icons.Default.Add）+ `RoundDropdownMenu` **4 项** :146-201 —— 新建分组（group_add :156-165）、AI 智能分组（ai_auto_group :166-174）、标签分组规则（tag_group_add_rule :175-183）、标签分组同步（tag_group_sync :184-191）。
  - 编辑态：GroupResetCoverAction（重设/更换分组封面）:195-199。
- **内容区** `AnimatedContent(isEditing)` :203-259：列表态 ↔ 编辑态（GroupEditContent）切换。
  - 列表：`LazyVerticalGrid(GridCells.Adaptive(160.dp))`（GroupCardMinWidth=160.dp :73-74），横纵间距 8dp，`itemsIndexed(key = groupId)` :223-231。
  - **空态：无提示文案**——列表为空时网格渲染为空（:223-257 无 empty 分支）。
- **网格项 GroupManageGridItem** :290-377：
  - `ReorderableItem` + `GlassCard`（圆角 12，拖拽中 elevation 动画到 8dp）:305-313。
  - **长按拖拽手柄** `longPressDraggableHandle`（带触感反馈）:321-328；无障碍排序 `reorderAccessibility` :315-319。
  - 行内容 Row：Column（标题 AppText maxLines=2 + 12dp AppIcons.Edit 编辑图标 :346-357；副标题 bodySmall，取 `getManageName` 的 suffix、组名为空则 null :246-247 与 :359-367）+ `TinySwitch`（显示开关 :369-372）。
  - **行内无封面图**（封面仅在编辑态经 GroupResetCoverAction 使用 :195-199/:252）。
- **交互语义**：
  - 点按卡片 → 进入编辑态（onClickEdit :250-254、:340-342）。
  - TinySwitch → `viewModel.upGroup(group.copy(show = isChecked))`（show 持久化 :246-249）。
  - 拖拽排序 → onMoveItem：listData move + 每项 `copy(order = i)` + `upGroup(*updatedGroups)`（order 持久化 :237-243；排序持久化总览 :107-126）。
- **叠层面板**：TagGroupRuleEditSheet、AiAutoGroupSheet 可盖在本面板之上（:261-286）。

### 1.3 入口与打开时的书架背景状态

- **唯一入口**：书架更多菜单「分组管理」→ `onIntent(BookshelfIntent.ShowOverlay(BookshelfOverlay.GroupManageSheet))`，`md3/app/src/main/java/io/legado/app/ui/main/bookshelf/BookshelfScreen.kt:720-727`（grep 确认仅此一处调用）。
- **渲染方式**：同页 overlay —— `GroupManageSheet(show = activeOverlay == ..., onDismissRequest = { DismissOverlay })` BookshelfScreen.kt:1429-1432。
- **书架背景**：不会乱——书架保持在底部渲染，被 ModalBottomSheet 默认 scrim 变暗覆盖；面板是叠加层而非替换页面；barrier 覆盖全屏（含底部导航区域）。
- 关闭途径：点遮罩 / 下拉 / 返回键 → onDismissRequest → DismissOverlay。

### 1.4 移植到 Flutter 的要点对照

| 参考版行为 | 出处 | Flutter 对应做法 |
|---|---|---|
| 高度上限 0.8×容器高 | AppModalBottomSheet.kt:134-137 | `isScrollControlled: true` + LayoutBuilder/MediaQuery 约束 maxHeight≈0.8×屏高 |
| 打开即全展开 | :129-132 | showModalBottomSheet 默认行为即可 |
| 顶部拖拽小横条 | :150 dragHandle | Flutter sheet 无内置 handle，可自绘 Container 小横条（可选） |
| 头部三区（左动作/中标题/右动作） | :171-221 | Row[Leading, Expanded(居中省略标题), Trailing] |
| 标题水平 padding 56 | :195-205 | Expanded + ellipsis 即可达到同等避让 |
| 160dp 自适应网格 | :73-74/:223-229 | 我方现为单列列表，可保留列表形态（见 4.3 决策点） |
| 长按拖柄排序 | :321-328 | 封面 `ReorderableDragStartListener`（我方既有模式 book_group_screen.dart:360-381） |
| 面板叠加、书架变暗 | ModalBottomSheet 默认 scrim | showModalBottomSheet barrier（默认遮罩色） |

## 2. 原版形式与差异（问题 2）

### 2.1 原版形式

`up/app/src/main/java/io/legado/app/ui/book/group/GroupManageDialog.kt`（163 行）

- 形式：`BaseDialogFragment` + dialog_recycler_view 布局，**`setLayout(0.9f, 0.9f)` 居中对话框**（占屏幕 90%×90%）:43/:50-53。
- Toolbar：标题 group_manage :56-57；菜单 book_group_manage **仅一个图标** menu_add（`up/app/src/main/res/menu/book_group_manage.xml`：ic_add、add_group、showAsAction=always）:87-104；分组数达上限 63 时 toast「分组已达上限(63个)」:96-100。
- 行（`up/app/src/main/res/layout/item_book_group_manage.xml`）：组名 tv_group(weight=1) + 「编辑」文字钮 tv_edit + ThemeSwitch sw_show。
- 行交互 :116-144：tvEdit 点击 → `GroupEditDialog(bookGroup)` :131-137；swShow → `upGroup(copy(show=))` :138-143。
- 拖拽排序：ItemTouchHelper :67-69；拖拽换位 → order=index+1 → upGroup :146-160。
- 关闭：tvOk :70-74。
- 编辑对话框 `up/.../group/GroupEditDialog.kt`：`setLayout(0.9f, WRAP_CONTENT)` :69-72；**删除按钮 btnDelete 在编辑对话框内**（`groupId > 0 || Long.MIN_VALUE` 可见）:79-80；封面经 HandleFileContract 选择。
- 入口：`up/.../main/bookshelf/BaseBookshelfFragment.kt:212` `R.id.menu_group_manage -> showDialogFragment<GroupManageDialog>()`。

### 2.2 差异对照（原版 up vs 参考版 md3）

| 维度 | 原版（up） | 参考版（md3） |
|---|---|---|
| 形式 | 0.9×0.9 居中 DialogFragment | 底部面板，高度上限 0.8×屏高 |
| 添加入口 | toolbar 单图标（上限 63 toast） | 头部「+」下拉 4 项（新建/AI 分组/标签规则/标签同步） |
| 删除入口 | 编辑对话框内 btnDelete | 编辑态面板 startAction |
| 行内容 | 名称 +「编辑」文字钮 + 开关 | 卡片：名称(max2)+编辑图标+副标题+TinySwitch，整卡点按即编辑 |
| 拖拽 | ItemTouchHelper 整行拖 | 长按手柄拖（带触感） |
| AI/标签能力 | 无 | AI 智能分组、标签分组规则、标签同步 |
| 空态 | 无（RecyclerView 空） | 无（网格空） |

## 3. 我方现状：功能清单与依赖（问题 3）

### 3.1 页面与路由

- 整页实现：`legado/flutter_legado/lib/src/screens/book_group_screen.dart`（583 行；`BookGroupScreen` = ConsumerStatefulWidget :29-45）。
- 壳：AppScaffold（:219）+ LegadoAppBar（:220，标题 groupManageTitle「分组管理」`lib/src/l10n/app_strings.dart:2930`）。
- AppBar actions：标签分组规则入口 IconButton（ValueKey `'group-tag-rules-entry'`，Symbols.rule_rounded）:225-230；排序 PopupMenuButton`<_GroupSort>` :231-240；新建分组 IconButton（ValueKey `'group-add-entry'`，tooltip newGroup）:250-255。
- 注意 :241-249 注释：2.0.529 验收七-2 修复已把「新建分组」从 FAB 移到顶栏（引用参考版 GroupManageSheet.kt:128/147-156）——改面板后该修复语义需平移进新壳（见 4.3）。

### 3.2 功能清单（改造后全部需保留）

| # | 功能 | 位置（book_group_screen.dart，另注除外） |
|---|---|---|
| 1 | 数据加载（api.getBookGroups）+ Loading 态 | `_loadGroups` :47-67；`_buildBody` LoadingIndicator :280-292 |
| 2 | 错误态 + 重试 | `_buildBody` EmptyState+retry :293-306；`_showError` tonal SnackBar :204-214 |
| 3 | 空态提示 | EmptyState groupEmpty+groupEmptyHint（「点击右上角按钮创建第一个分组」）:307-315；字符串 app_strings.dart:5624-5630 |
| 4 | 排序三模式（顺序/名称/ book 数） | enum `_GroupSort` :23；`_sortedGroups` :102-115；PopupMenuButton :231-240；字符串 app_strings.dart:5620-5622 |
| 5 | 标签分组规则入口 | `_openTagGroupRules` :75-79 → `showTagGroupRulesSheet`（`lib/src/screens/tag_group_rules_sheet.dart:21`），关闭后 reload |
| 6 | 新建分组 | `_showEditDialog` :123-131 → `showGroupEditDialog`（`lib/src/widgets/bookshelf/group_edit_dialog.dart:25`） |
| 7 | 编辑分组 | 同上（带 group 参数；受保护组 onTap 也走编辑 :434） |
| 8 | 删除分组（确认框 + 受保护组守卫） | `_deleteGroup` :133-155（showConfirmDialog → api.deleteBookGroup → bookshelfNotifierProvider.refresh） |
| 9 | 显示/隐藏切换 | `_toggleShow` :157-175（api.bookGroupSetShow；注释 :157-165 说明 show 必须走专用单列写，updateBookGroup 桥只携带 id/groupName/cover/order） |
| 10 | 拖拽排序 + 持久化 | ReorderableListView（仅 sort==order 时）:304 起；`_persistOrder` :178-202（逐项 updateBookGroup + refresh；失败 reload+refresh） |
| 11 | 每分组书籍数统计（含伴生组语义） | `_bookCountOf` :86-100（伴生组 `companionGroupMatches` `lib/src/providers/bookshelf/bookshelf_state.dart:64` + `!isBookInPrivateGroup`；自定义组 `bookBelongsToCustomGroup` `lib/src/utils/book_group_match.dart:25`）；副标题 :389-393 |
| 12 | 封面显示（40×54、heroTag） | BookCover leading :363-381（heroTag `'book-cover:group:${groupId}'` :370/:380；可拖拽时包 ReorderableDragStartListener） |
| 13 | 分配书籍到分组（多选对话框） | `_assignBooks` :458-581（privacy ensureLoaded → 过滤 locked 书 → CheckboxListTile 多选 → `setBookGroup` + `nextGroupMaskOnAssign`/`nextGroupMaskOnRemove`（book_group_match.dart:50/:64，调用点 :563/:568）→ refresh → SnackBar） |
| 14 | 伴生组保护（groupId<=0 不可编辑/删除/分配） | `protectedGroup` :344；onTap :434；`_handleAction` :439-455；菜单项守卫 :411/:417 |
| 15 | 隐私联动隐藏计数 | `hideCount`（private+密码+locked）:347-350，隐藏时显示 '—' :391 |

### 3.3 依赖

- **状态管理（Riverpod）**：bookApiProvider；bookshelfNotifierProvider（分组写操作后 refresh，如 :141/:196）；privacyNotifierProvider（ensureLoaded/hasPassword，:462 起）；privacyContentProvider（refresh，group_edit_dialog.dart:155）。
- **BookApi（FFI/Rust 桥）**：getBookGroups、updateBookGroup、deleteBookGroup、bookGroupSetShow、addBookGroup、setBookGroupPrivate、setBookGroup（2^n 位掩码）。
- **子组件/工具**：group_edit_dialog.dart、tag_group_rules_sheet.dart、app_scaffold.dart、legado_app_bar.dart、book_cover.dart、empty_state.dart、loading_indicator.dart、confirm_dialog.dart、utils/error_message.dart、utils/book_group_match.dart。
- **模型/工具函数**：BookGroup（models.dart）；companionGroupMatches（bookshelf_state.dart:64）、bookBelongsToCustomGroup（book_group_match.dart:25）。

### 3.4 入口（3 处，全部 pushNamed 整页）

1. 书架分组 tab 面板「管理分组」ListTile（ValueKey `'bookshelf_group_manage_action'`）→ pop(manageAction)：`lib/src/screens/bookshelf_screen.dart:917/:955-963`；:969-972 `if (picked == manageAction) { ... Navigator.pushNamed(context, AppRoutes.bookGroups); return; }`。
2. 书架更多菜单项 `_CardMenuItem('groups', AppStrings.groupManagement, Symbols.view_carousel_rounded)`：bookshelf_screen.dart:1204；处理 :3153-3154。
3. 书架管理页溢出菜单 `case 'group_manage'`：`lib/src/screens/bookshelf_manage_screen.dart:452-454`。

### 3.5 测试文件（10 个）

- 直接 `home: BookGroupScreen()`：book_group_show_toggle_test.dart:51、book_group_add_entry_test.dart:38、book_group_delete_refresh_test.dart:38、book_group_privacy_test.dart:50、companion_group_manage_test.dart:135。
- 经路由 pushNamed(AppRoutes.bookGroups)：book_group_reorder_bookshelf_tab_test.dart:69/:83-84/:110、book_group_show_toggle_bookshelf_tab_test.dart:65/:76-77/:85/:98、bookshelf_folder_mode_test.dart:112（路由表注册）/:759。
- 屏幕覆盖/溢出护栏：screens_coverage_batch1_test.dart:79/:91/:101/:113/:143（5 处 pump）、screens_overflow_regress_test.dart:157（`('BookGroupScreen', const BookGroupScreen())`）。
- 特别注意：book_group_add_entry_test.dart（87 行）是 2.0.529 七-2 回归护栏——钉住「新建分组入口在顶栏（屏幕上半部）+ 全页无 FAB + 空态文案指引右上角」，几何断言 :61-69。

## 4. 实施方案（问题 4）

### 4.1 总体方案

新建 `legado/flutter_legado/lib/src/widgets/bookshelf/group_manage_sheet.dart`：

- 入口函数 `Future<void> showGroupManageSheet(BuildContext context)`（镜像 `showGroupSelectSheet` 风格；showModalBottomSheet 先例 group_select_sheet.dart:52-57）。
- 壳结构：`showModalBottomSheet(isScrollControlled: true, ...)` → 高度约束（建议 maxHeight ≈ 0.8×屏高，对齐参考版 AppModalBottomSheet.kt:134-137；用 LayoutBuilder 或 MediaQuery.sizeOf 实现）→ `Column[头部 Row, Expanded(列表/空态/错误/加载)]`。
- 头部 Row：左（排序 PopupMenuButton + 标签规则入口）/ 中（Expanded 居中标题「分组管理」+ ellipsis）/ 右（新建分组 IconButton）——把参考版头部三区（:171-221）映射到我方现有 3 个 action；ValueKey（'group-tag-rules-entry'/'group-add-entry'）平移保留。
- 列表主体：复用现有 `_buildBody` 四态分支（Loading/Error/Empty/ReorderableListView）；拖拽起手沿用「封面 ReorderableDragStartListener」（既有 :360-381），避免整行拖拽与面板手势冲突。
- 移除 book_group_screen.dart 的 AppScaffold+LegadoAppBar 壳（:216-260），全部逻辑方法（_loadGroups/_sortedGroups/_bookCountOf/_deleteGroup/_toggleShow/_persistOrder/_assignBooks/_handleAction/_showError 等）原样搬入面板 State。

### 4.2 可复用部分（原样搬移，零或极小改动）

- 全部数据/持久化逻辑：_loadGroups :47-67、_sortedGroups :102-115、_bookCountOf :86-100、_deleteGroup :133-155、_toggleShow :157-175、_persistOrder :178-202、_assignBooks :458-581、_handleAction :439-455、_showError :204-214。
- 行组件 `_buildGroupTile` :330-437（Card+ListTile+封面+开关+行菜单）可直接进面板列表。
- `group_edit_dialog.dart`（showGroupEditDialog :25）——**无需改动**：普通 AlertDialog，任何 context 可用；返回 bool、调用方 reload（既有模式 :123-131）。
- `tag_group_rules_sheet.dart`（showTagGroupRulesSheet :21）——**无需改动**：可叠层盖在管理面板上（参考版同构，GroupManageSheet.kt:261-286）。
- `group_select_sheet.dart`——**无需改动**：独立功能（书架多选「移入分组」），与本改造无耦合。
- 字符串/组件：AppStrings、EmptyState、LoadingIndicator、BookCover、showConfirmDialog 全部原样复用。

### 4.3 需要调整的部分

1. 壳与路由：AppScaffold+LegadoAppBar（:216-260）→ Column+头部 Row；删除 routes.dart:160/:405 与 book_group_screen.dart 顶栏相关 import（app_scaffold/legado_app_bar 视搬移结果取舍）。
2. 高度/滚动：`isScrollControlled: true` 必需（否则面板高度随内容自适应，长列表被截断）；先例 group_select_sheet.dart:52-57（其列表用 ConstrainedBox maxHeight 420 :180-181，管理面板建议改用 0.8×屏高的相对值以适配横屏）。
3. 空态文案：groupEmptyHint 现为「点击右上角按钮创建第一个分组」（app_strings.dart:5628-5630）——面板化后语义变为「面板右上角」，建议微调措辞（并同步 book_group_add_entry_test.dart:51 断言）。保留空态提示本身是我方对参考版的**有意差异**（参考版无空态提示，GroupManageSheet.kt:223-257），建议保留。
4. 入口几何断言：book_group_add_entry_test.dart:61-69「入口中心在屏幕上半部」在底部面板下必然失败（面板顶边可低于屏幕中线）→ 改为「入口位于面板头部区域」（与面板头部 rect 比较）。
5. 列表形态决策点：参考版为 160dp 自适应网格，我方为单列列表（含封面/书籍数/行菜单，信息量更大）。建议**保留单列列表**（功能不回退、改动最小）；若要求视觉对齐参考版再评估网格化（工作量另计）。
6. SnackBar context：_showError 用 ScaffoldMessenger（全局共享），面板 pop 后使用根 context，现有模式可延用。

### 4.4 入口/路由改动（3 处 + 删路由）

- bookshelf_screen.dart:971、:3154 → `showGroupManageSheet(context)`（替换 pushNamed）。
- bookshelf_manage_screen.dart:453 → 同上。
- routes.dart:160（`static const bookGroups = '/book_groups';`）、:405（`bookGroups: (_) => const BookGroupScreen(),`）删除；grep 确认 lib/ 内除上述 3 入口外无其它 `AppRoutes.bookGroups` 引用。
- 测试侧 4 处路由引用随 4.6 调整。

### 4.5 group_edit_dialog.dart / group_select_sheet.dart 是否改动

- **group_edit_dialog.dart：不改**。仅注意从面板调用时传面板 context（现有代码即传调用方 context，模式不变）。
- **group_select_sheet.dart：不改**。其头部 Row（:142-166）与新面板头部可共享样式属可选收敛，非必需。

### 4.6 测试调整（按文件）

| 文件 | 现状 | 调整 |
|---|---|---|
| book_group_add_entry_test.dart:38 | home: BookGroupScreen() | boot 改为「打开面板」（host 按钮调 showGroupManageSheet 或走书架入口）；几何断言 :61-69 改面板头部；:51 空态文案断言随措辞同步 |
| book_group_show_toggle_test.dart:51 / book_group_delete_refresh_test.dart:38 / book_group_privacy_test.dart:50 / companion_group_manage_test.dart:135 | home: BookGroupScreen() | 同上改 boot；行/开关断言不变（在 sheet 内 find） |
| book_group_reorder_bookshelf_tab_test.dart:69/:83-84/:110 | 路由表注册 + pushNamed | 改为书架入口点开面板或直接调 showGroupManageSheet；pop → 面板关闭 |
| book_group_show_toggle_bookshelf_tab_test.dart:65/:76-77/:85/:98 | 同上 | 同上 |
| bookshelf_folder_mode_test.dart:112/:759 | 路由表注册 | 路由表/期望改面板 |
| screens_coverage_batch1_test.dart:79/:91/:101/:113/:143 | 5 处 pump BookGroupScreen | 改 pump 面板内容组件（或删该组，由溢出护栏覆盖） |
| screens_overflow_regress_test.dart:157 | ('BookGroupScreen', const BookGroupScreen()) | 改面板形态（不能直接 pump screen，需 host 按钮或注册 sheet builder） |

### 4.7 API/契约改动

**无**。BookApi 7 个方法、FFI/Rust 桥、DB schema、备份契约全部不动；纯 Flutter UI 层改造。

### 4.8 工作量估算

- 新面板壳 + 头部 + 高度约束：约 0.5 人日。
- 逻辑搬移 + 入口改线 + 路由删除：约 0.25 人日。
- 测试调整（10 文件）+ 新增面板测试：约 0.5~1 人日。
- 实机回归（小屏/横屏/拖拽手势/键盘）：约 0.25~0.5 人日。
- 合计约 **1.5~2.25 人日**。可选：抽 GroupManageController 共享逻辑再 +0.25~0.5 人日（非必需）。

### 4.9 风险与缓解

| 风险 | 等级 | 缓解 |
|---|---|---|
| 小屏/横屏：面板过高被截断、列表不可用 | 中 | isScrollControlled + maxHeight 用相对值（0.8×高）；头部固定、列表独立滚动；横屏实机验证 |
| 手势冲突：列表滚动/拖拽排序 vs 面板下拉关闭 | 中 | 保留「封面拖拽起手」（既有 :360-381）；实机验证；必要时限制 sheet 拖拽起手区域 |
| 键盘：面板内无输入框；编辑对话框（autofocus TextField，group_edit_dialog.dart:55）是顶层 AlertDialog，由系统处理 insets | 低 | 无需额外处理；若未来把编辑搬进面板（参考版 AnimatedContent 模式）才需要 viewInsets padding——本次不做 |
| 底部导航栏：modal barrier 覆盖全屏（含底部导航），与参考版行为一致 | 低 | 无需处理；2.0.529 七-2 的 FAB 遮挡问题面板化后不复存在（无 FAB） |
| 测试几何断言回归（add_entry「上半部屏幕」） | 高（必然触发） | 随改造重写断言（4.6） |
| 关闭面板后书架状态 | 低 | 写操作均已 bookshelfNotifierProvider.refresh（既有），面板关闭不影响 |
| Hero tag（'book-cover:group:$id'，:370/:380）跨页动画 | 低（待实机确认） | 529 七-1 已登记书封面 hero 冲突线索（book_url tag）；分组封面 tag 仅管理页出现，理论无碰撞，改造后实机验证一次，必要时移除面板内 heroTag |

---

# 第二部分：「[布局告警] A RenderFlex overflowed by 27 pixels on the right」调研

## 5. 日志出处与内容（问题 5）

### 5.1 输出链路（已确认）

1. **Flutter 渲染层**：RenderFlex.paint() 在 assert 内绘制/上报溢出指示（仅 debug）：`sdk/rendering/flex.dart:1399-1456`（:1421-1455 debugOverflowHints）→ `sdk/rendering/debug_overflow_indicator.dart:212-267` `_reportOverflow` 构造 `FlutterError('A RenderFlex overflowed by 27 pixels on the right.')` 并 `FlutterError.reportError`（`sdk/foundation/assertions.dart:1192-1194` 直接回调 onError）。
2. **应用层 handler**：`legado/flutter_legado/lib/main.dart:37-39` `FlutterError.onError = (details) { CrashLogService.instance.logError(details.exception, details.stack); };`（runZonedGuarded 区域 handler 与 :40-43 PlatformDispatcher.onError 同样走 logError）。
3. **软告警分支**：`lib/src/services/crash_log_service.dart:203-207` `_softWarningMarkers = ['A RenderFlex overflowed by']`；:212-216 `isSoftWarning`；:229-232 软分支：`put('[布局告警] $error', ...)` + `logMessage('[布局告警] $error${stack == null ? '' : '\n$stack'}')`，**不写崩溃日志、不置崩溃标志**。
4. **落盘**：:651-667 logMessage 向 app_log.txt 追加 `'[time] message\n'`（1MB 上限；:102-112 初始化 crash_log.txt/app_log.txt/http_log.txt）；:672-680 时间格式 'yyyy-MM-dd H:mm:ss'。
- 最终日志行形如：`[2026-12-27 10:50:35] [布局告警] A RenderFlex overflowed by 27 pixels on the right.`（与 `legado/docs/DEVICE_ACCEPTANCE_20261227_2.0.529.md:172` 引用一致）。

### 5.2 日志内容能否识别组件？——不能

- 日志仅含：时间戳 + 单行异常消息，**无堆栈**——溢出的 FlutterErrorDetails 本身不带 stack（debug_overflow_indicator.dart:255-267 只传 exception/library/context/informationCollector），main.dart:38 直传 `details.stack`（null）→ crash_log_service.dart:230 走 `stack == null ? ''` 单行分支。
- 能识别组件的诊断（具体 widget、RenderObject 描述）在 **informationCollector**（debug_overflow_indicator.dart:255-267），Flutter 会输出到控制台，但**我方代码不记录 informationCollector** → 端上 app_log.txt 无法定位页面/组件（529 报告 :172「日志未指明具体页面」即此因）。
- **去重机制**：`_overflowReportNeeded` 是 per-RenderObject 实例标志（debug_overflow_indicator.dart:127，注释「print on the first occurrence, and once after each time that reassemble is called」），:327-340 report 门控与 reassemble 复位 → **同一溢出实例每会话只报一次**——解释了「告警稀疏但溢出持续存在」。
- 数字格式化：`_formatPixels`（debug_overflow_indicator.dart:129-135）对 >10.0 的值用 `toStringAsFixed(0)` → 「27」是 26.5~27.5 区间取整的结果。

### 5.3 附带发现（已确认）

- `crash_log_service.dart:156-169` `setupCrashHandler`（内含 FlutterError.onError 安装）**已定义但全仓库无调用点**（grep 确认）——实际生效 handler 是 main.dart:37-39。
- release 模式不上报：溢出指示与上报都在 assert 内（flex.dart:1421-1455），验收 APK 为 debug 变体，故告警只出现在 debug 实机。

## 6. 2.0.529 三次告警的场景定位（问题 6）

### 6.1 证据与方法

- 告警记录：`legado/docs/DEVICE_ACCEPTANCE_20261227_2.0.529.md:172`（§七-1 附带观察）：本批 10:50:35 / 10:51:05 / 10:57:02 三次；更早批次亦存在（01:12 / 02:28 / 02:44 / 09:29）。
- 方法：证据文件宿主 mtime + 验收报告操作时序 + 代码机制（5.2 去重、6.3 销毁重建）交叉比对。设备日志时间戳为设备时钟，宿主 mtime 为宿主机时钟，**两者偏移未确认**（见 6.5）。

### 6.2 逐条定位

| 告警（设备时间） | 定位场景 | 依据 |
|---|---|---|
| 10:50:35 | 书架管理页 B2 勾选（操作条实例 #1 首绘） | 529 报告 :109-112：B2 = 管理页勾选两本（底栏「已选 2 本」，截图 18）；证据 mtime：17@10:49:56（B1 末，管理页）、18_B2_two_checked@10:50:06、19@10:51:01（B2 末）、20@10:51:19（B3 起）→ 勾选发生在 10:49:56-10:50:06 窗口；若设备时钟比宿主快约 20-30s（6.5 假设），首绘上报恰落 10:50:2x-3x |
| 10:51:05 | 同一管理页：导入往返后勾选回写使操作条**重建**（实例 #2） | 529 报告 :111-112：管理页前台时触发导入 intent → 确认框 → 确认 → 详情页盖上 → 返回 → 原勾选保留；机制代码 `_onBookshelfBooksChanged`（bookshelf_manage_screen.dart:113-131，ref.listen 注册 :358-361）：load() 清空 selectedUrls → bottomBar 置 null（操作条 RenderFlex 销毁）→ 逐本 toggleSelect 回写 → bottomBar 重建（**新 RenderFlex 实例、去重标志复位** → 第二条告警）。导入往返耗时（约 10:50:1x-10:51:0x）与该条吻合 |
| 10:57:02 | 清理阶段：重进管理页全选（操作条新实例首绘） | 529 报告 :23/:224 清理序列与 D2/D3：截图 26@10:55:30、27@10:56:05（宿主），hero 错误（设备 10:56:28，报告 :160/:164-172）发生于阅读器→书架转场；随后清理重进管理页删书——:107 明确「返回键会 pop 管理页，再进为全新实例」→ 全选 → 操作条首绘 = 新实例 → 上报；宿主 10:56:4x + 设备偏移 ≈ 10:57:0x，吻合 |

- 总数对账：本批管理页带勾选进入恰好 3 次（B2 勾选 #1、B2 导入往返重建 #2、清理全选 #3），与 3 条告警一一对应——与 per-instance 去重机制（5.2）自洽，互为印证。

### 6.3 同页多条告警的机制（代码已确认）

`bookshelf_manage_screen.dart:442-444` `bottomBar: selectedCount > 0 ? _buildActionBar(theme, state) : null`——选中清零即卸载整个操作条子树；:113-131 `_onBookshelfBooksChanged` 先 load() 清空选中、再逐本 toggleSelect 回写 → 操作条以**新 RenderFlex 实例**重建 → 去重标志（debug_overflow_indicator.dart:127）随实例复位 → 产生第二条「[布局告警]」。这解释了为何一次管理页停留可出现多条告警（也是 6.2 中 10:50:35/10:51:05 两条同页的机制支撑）。

### 6.4 更早批次交叉核对

| 告警 | 批次/场景 | 依据 |
|---|---|---|
| 02:28:10 | 523：管理页勾选 1 本 → 底栏「换源」 | `legado/docs/evidence/batch_2.0.523_acceptance/` 39 号（mtime 02:28:43）操作序列「书架→更多→书架管理→勾选 QA测试书一（已选 1 本）→底部『换源』→确认框→开始任务」；站点日志 SLOW 请求 02:28:19（宿主）；523 报告 :366；app_log 原文：49_ghost_book_detail_tap_probe.txt:29-34（单行条目 01:12:11/02:28:10/02:44:01） |
| 02:44:01 | 523：清理阶段管理页勾选 3 本 → 批量删除 | 523 证据 47@02:42:37（阅读器回归）、48@02:47:14（清理末）；删除流程在其间；报告 :366 |
| 09:29（分钟级） | 528：管理页勾选 → 底栏「分组」→「移动到分组」面板 | 528 报告 §3.4 A4（:78-82）；证据 08@09:29:33（分组面板截图）、09@09:29:55；30_test_site_528.log（GET /book/1.html @09:29:39/45，宿主） |
| 01:12:11 | 522：**未确认** | 落在证据 37@01:11:47（管理页「换源」→「暂无可用书源」）与 38@01:12:04（阅读器 ch1）之间；39@01:12:08/40@01:12:25 为阅读器翻页。若设备时钟快约 20-25s，01:12:11 ≈ 宿主 01:11:46-51，指向管理页勾选操作条（与其它批次一致）；若设备≈宿主，则时刻落在阅读器窗口，但阅读器无已确认的溢出候选，且管理页勾选的上报反而缺失——两种解释互斥，存档证据不足以裁决，标「未确认」 |

### 6.5 未确认项（如实登记）

1. **设备时钟 vs 宿主时钟偏移**：唯一锚点是 hero 错误（设备 10:56:28）与截图 27（宿主 10:56:05）——偏移量级 10~30s，但档案中无设备时间直接记录（证据文件无设备时钟快照）。6.2 的秒级对齐依赖该偏移假设，标「未确认」；**页面/窗口级归属不受影响**（操作序列由报告正文 + 截图 mtime 锚定）。
2. **字体度量估算**：「已选 N 本」与按钮文本宽度按 M3 默认（bodySmall 12px / labelLarge 14px，app_typography.dart:138-149）估算，实机字形宽度未实测；但按钮 64px minimumSize 是硬约束（sdk/material/text_button.dart:493-556），总宽量级可靠。
3. 522 的 01:12:11 归属（见 6.4）。

## 7. 最可能溢出组件与尺寸计算（问题 7）

### 7.1 首要嫌疑（高置信）：书架管理页底部操作条 Row

`legado/flutter_legado/lib/src/screens/bookshelf_manage_screen.dart:778-822` `_buildActionBar`：

```
SafeArea → Padding(16,6,16,6)（:784-785）→ Row（:786-818）：
  Checkbox（:789-793）+ Text「已选 N 本」（:794-798，bodySmall）+ Spacer（:799）
  + TextButton 删除（:800-804）+ TextButton 分组（:805-808）
  + TextButton 置顶（:809-812）+ TextButton 换源（:813-817）
```

- 渲染条件：:442-444（`selectedCount > 0` 才渲染）——解释为何既有护栏测试漏检（screens_overflow_regress_test.dart:145 pump 管理页时**无勾选**，操作条不渲染）。
- 字符串：selectedCountManage = 「已选 N 本」（app_strings.dart:331-332）；删除:62、分组:135、置顶:103、换源:142。

### 7.2 尺寸计算（屏幕 1080px、density 480 → 逻辑宽 360）

| 项 | 宽度（逻辑 px） | 依据 |
|---|---|---|
| 可用宽 | 360 − 16×2 = **328** | Padding LTRB(16,6,16,6) :784-785 |
| Checkbox | **48** | M3 默认 MaterialTapTargetSize.padded（sdk/material/theme_data.dart:404；我方 app_theme.dart 未覆盖 materialTapTargetSize）→ Checkbox 尺寸 48×48（sdk/material/checkbox.dart:517-519；kMinInteractiveDimension=48.0，sdk/material/constants.dart:27） |
| Text「已选 N 本」 | **≈50.5-51.5（估算）** | bodySmall 12px/letterSpacing 0.4（app_typography.dart:138-143）：CJK 3 字 3×12=36 + 数字≈6.7 + 两空格≈6 + letterSpacing≈2.8 ≈ 51.5（Roboto 字形宽为估算，未实测） |
| 4×TextButton | **4×64 = 256** | M3 TextButton minimumSize=Size(64,40)（sdk/material/text_button.dart:493-556，:551-552）；文字宽+padding≈28.2+24=52.2 < 64 → minimumSize 主导（M3 padding 水平 12：sdk/material/text_button.dart:436-448；labelLarge 14px：app_typography.dart:144-149；app_theme.dart:407-411 仅设 foregroundColor+textStyle） |
| Spacer | 0 | 溢出时被挤为零 |
| **合计** | **≈354.5-355.5** | |
| **溢出** | **≈26.5-27.5 → toStringAsFixed(0) → 「27」** | sdk/rendering/debug_overflow_indicator.dart:129-135 |

**与日志「27 pixels」精确吻合**。且该组件是全部候选中唯一「仅勾选后出现、固定宽超可用宽」的 Row——同时解释：为何告警只出现在管理页勾选场景（6.4 四个批次全指管理页）、为何同页可多条（6.3 重建机制）、为何护栏测试漏检（7.1）。

### 7.3 排除的候选（附理由）

| 候选 | 位置 | 排除理由 |
|---|---|---|
| 书架批量模式顶栏 | bookshelf_screen.dart:508-558 | 6 个 IconButton×48 + leading 48 = 336 ≤ 360，不溢出；且 A 阶段（10:42-10:48）书架多选操作未产生告警（529 报告 :172 三条均在 B/清理窗口） |
| 书籍详情页 4 按钮行 | book_info_screen_builders.part.dart:1787-1834 | 每卡包 Expanded，横向不可能溢出 |
| 本地书导入确认框 | deep_link_service.dart:681-706 | 简单 AlertDialog（标题 + 两行 Text + 取消/导入）；B1（约 10:49:3x）弹出同款对话框未产生日志条目 |
| 管理页列表行 | bookshelf_manage_screen.dart:583-590 | Row[Checkbox, SizedBox(4), Expanded(InkWell), IconButton]——Expanded 吸收余量 |
| LegadoAppBar 标题 | legado_app_bar.dart:135-149 | _safeTitle 用 FittedBox 包裹 Text |
| 分组管理页行/菜单 | book_group_screen.dart:330-437 | ListTile trailing Row(Switch+PopupMenuButton) 受 ListTile 约束，无固定宽溢出源 |

### 7.4 置信度分级

- 「溢出组件 = 管理页操作条 Row」：**高置信**（尺寸计算吻合 27 + 四批次场景交叉核对全指管理页勾选 + 机制解释多条与漏检）。
- 「每条告警的秒级时间对齐」：**中置信**（依赖设备时钟偏移假设，6.5-1）。
- 「522 的 01:12:11 归属」：**未确认**（6.4/6.5-3）。

## 8. 修复建议与 Widget 测试复现（问题 8）

### 8.1 修复建议（bookshelf_manage_screen.dart:786-818）

目标：总宽 ≤ 328 且留文本缩放余量。

1. **压缩 4 个 TextButton**：各按钮 style 追加 `TextButton.styleFrom(minimumSize: const Size(48, 40), padding: const EdgeInsets.symmetric(horizontal: 8))` → 每钮 = max(48, 28.2+16≈44.2) = 48 → 4×48 = 192（省 64px）。
2. **计数文本改弹性**：Text 外包 `Flexible(child: Text(..., overflow: TextOverflow.ellipsis))`——系统大字体缩放下兜底。
3. 修复后总宽：48 + ≈51 + 192 ≈ **291 ≤ 328**（余量 37px）；textScale 1.3 时文本≈66、按钮≈4×53=212，总≈326 仍 ≤328，且 Flexible 兜底。
- 不推荐的替代：只给文本加 Flexible 不动按钮（48+256=304，文本仅剩 24px，「已选…」永远被截断，体验差）。
- 注意：Checkbox 不要压到 48 以下（M3 触标）；若未来还需更窄，考虑按钮图标化或操作条换行。

### 8.2 Widget 测试复现（修复前失败、修复后通过）

复用既有护栏的画布与 mock 模式（screens_overflow_regress_test.dart:116-130 `pumpScreen`：physicalSize 1080×1920 + devicePixelRatio 3.0 + UncontrolledProviderScope + MaterialApp(home: screen) + pump×300ms）：

```dart
testWidgets('BookshelfManageScreen 选中态 360dp 无 RenderFlex 溢出', (tester) async {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  // mock：bookApiProvider.overrideWithValue(含 ≥1 本书的 api) + audioServiceProvider
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: const MaterialApp(home: BookshelfManageScreen()),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
  // 勾选 1 本：此时仅有行内 Checkbox（操作条未渲染，bookshelf_manage_screen.dart:442-444）
  await tester.tap(find.byType(Checkbox).first);
  await tester.pumpAndSettle(); // 操作条首绘 → 溢出在此发生
  expect(tester.takeException(), isNull, reason: '底部操作条 360dp 溢出');
});
```

- **修复前**：RenderFlex 溢出在测试 debug 环境抛 FlutterError → `takeException()` 非 null → 测试**失败**（测试字体 Ahem 字形为正方形=fontSize，文本宽大于实机，溢出量约 50px，仍 >0，不影响护栏有效性）。
- **修复后**：无异常 → `takeException()` 为 null → **通过**。
- 关键点：**必须先勾选**使 selectedCount>0 触发操作条渲染——既有 screens_overflow_regress_test.dart:145 pump 管理页时无勾选，恰好漏掉此 bug。
- mock 参考：PrivacyMockBookApi（test/mocks/privacy_mock_book_api.dart，book_group_* 测试已用）或 screens_overflow_regress_test 同款 api。

### 8.3 附带建议

- 修复同时给 screens_overflow_regress_test 增加「选中态」变体，或新建独立文件（如 test/widget/bookshelf_manage_action_bar_overflow_test.dart）作为本修复的回归护栏。
- 若希望未来日志能直接识别组件，可在 main.dart:37-39 补记 informationCollector 内容——属增强项，非本修复必需（informationCollector 为回调列表，提取需逐一处理，成本中等）。

---

调研子代理
2026-12-27
