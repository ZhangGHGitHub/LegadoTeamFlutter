# 标签分组规则排序能力调研（只读调研）

> 调研时间：2026-12-28。三个代码位置：参考版 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`、Android 原版 `D:\OH-WorkSpace\LegadoTeam\legado-upstream`、我方 `D:\OH-WorkSpace\LegadoTeam\legado`。

## 0. 结论摘要

1. **参考版**：`TagGroupRuleViewModel` 确实具备排序能力（`MoveItem` / `SaveSortOrder` intent + 基类 `moveItemInList` + 仓储 `moveOrder` + 实体/表 `order` 字段）。**但当前参考版没有「标签分组规则列表页」**：标签分组规则只有一个编辑弹窗 `TagGroupRuleEditSheet`，入口在书架分组管理页 `GroupManageSheet` 的「+」菜单里；全仓没有任何界面派发 `TagGroupRuleIntent.MoveItem` / `SaveSortOrder`。排序能力在 ViewModel/数据层已具备，但**当前无法从界面触发**（属于共享基类带来的未接线能力；是否有历史列表页或是否待实现——未确认）。
2. **参考版用户可见的分组排序**：`GroupManageSheet` 里的**书籍分组卡片网格（BookGroup，不是标签分组规则）**支持长按拖动排序，拖动结束立即批量写库。
3. **排序对匹配结果的影响**：参考版与我方都**不影响**归组结果/匹配优先级——归组是遍历全部命中规则做按位 OR，没有首命中覆盖或中断；`order` 只影响列表显示顺序（参考版唯一实际读取 `order` 的地方是 DAO `ORDER BY` 与 ViewModel 排序；归组函数本身不按 order 做取舍）。
4. **Android 原版**：全仓未找到 `TagGroupRule` / `tag_group` / `TagGroup` 任何标识符，**原版无此功能**，因此无同类交互/保存方式可对照，无原版与参考版冲突。
5. **我方**：数据库表/字段、`TagGroupRule` 模型、`tagGroupRuleList` 已带 `order`（列表按 `order ASC, id ASC` 返回）；**没有排序 FFI、没有 BookApi 方法、Flutter 界面无任何排序入口**。新增规则 `order=0`，故当前列表实际按 `id` 升序（创建顺序）显示。
6. **需要裁决**：参考版当前用户不可见的「标签规则排序」是否要补，属于产品裁决项（见 §4）。

---

## 1. 参考版事实（legado-with-MD3）

### 1.1 实体/表与字段
- 表名 `tag_group_rules`，实体字段：`id`（主键，默认 `System.currentTimeMillis()`）、`pattern`、`groupName`、`order`（Int，默认 0）。
  - `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3\app\src\main\java\io\legado\app\data\entities\TagGroupRule.kt:7-14`（`@Entity(tableName = "tag_group_rules")` 第 7 行；`var order: Int = 0` 第 13 行）。
- DAO 查询一律按 `order` 排序：
  - `...\app\src\main\java\io\legado\app\data\dao\TagGroupRuleDao.kt:15-19`（`flowAll`：`ORDER BY \`order\``；`getAll`：`ORDER BY \`order\` ASC`）；`maxOrder` 查询在第 39-40 行；`replaceAll` 在第 45-51 行。
- 数据库注册：
  - `...\app\src\main\java\io\legado\app\data\AppDatabase.kt:138-139`（`@Database(version = 133)`）；`:150` 实体列表包含 `TagGroupRule::class`；`:330` `abstract val tagGroupRuleDao`。
  - `order` 列具体由哪次 Room 自动迁移加入：**未确认**（AppDatabase 使用大量 `AutoMigration`，未找到针对 `tag_group_rules` 的显式迁移 SQL）。

### 1.2 排序数据层/ViewModel 能力（存在但未被界面接线）
- 仓储的批量重编号：
  - `...\app\src\main\java\io\legado\app\data\repository\TagGroupRuleRepository.kt:58-63`：`moveOrder(rules)` 将传入列表按索引重写 `order = index`，再 `dao.update(*updatedRules)` 批量更新（一次全量落库）。
  - 同文件 `:37-41` `update`、`:65` `getMaxOrder()`。
- ViewModel 的排序意图：
  - `...\app\src\main\java\io\legado\app\ui\tagGroupRule\TagGroupRuleViewModel.kt:64-65`：`MoveItem -> moveItemInList(from, to)`、`SaveSortOrder -> saveSortOrder()`。
  - 同文件 `:162-168` `saveSortOrder()`：取 `_localItems`，调用 `repository.moveOrder(currentLocal.map { it.rule })`，然后清空 `_localItems`。**注意这里只保存顺序，不调用 `autoApplyRules()`**（对比 `update/insert/delete` 在 `:187-200` 会调用 `autoApplyRules()`）。
  - 同文件 `:97` `filterData` 返回 `filtered.sortedBy { it.order }`（列表显示按 order）。
  - 同文件 `:139-142` `hasChanged` 只比较 `groupName` / `pattern`（导入去重不比较 order）。
- 基类的本地重排：
  - `...\app\src\main\java\io\legado\app\base\BaseRuleViewModel.kt:133-139` `moveItemInList(from, to)`：修改 `uiState.value.items` 的副本，写入 `_localItems`（**只改内存，不落库**）。
  - `:76-88` `itemsFlow`：当 `_localItems != null` 且未搜索/未分组过滤时用本地列表覆盖；`:141-149` 搜索/分组过滤变化会清空 `_localItems`（即筛选态下本地拖拽被重置）。
  - `:48-56` `LocalItems` 为 `MutableStateFlow<List<T>?>`；`SaveSortOrder` 正是把 `_localItems` 交给仓储落库。
- intent 定义：
  - `...\app\src\main\java\io\legado\app\ui\tagGroupRule\TagGroupRuleContract.kt:45-46`：`MoveItem(from, to)`、`SaveSortOrder`。

### 1.3 界面实际接线情况（关键发现）
- 参考版 `ui/tagGroupRule` 目录只有 3 个文件：`TagGroupRuleContract.kt`、`TagGroupRuleEditSheet.kt`、`TagGroupRuleViewModel.kt`（无 `TagGroupRuleScreen` / 列表页）。
- 全仓 grep `TagGroupRuleIntent.MoveItem` / `TagGroupRuleIntent.SaveSortOrder`：只在 `TagGroupRuleViewModel.kt:64-65` 自身出现，**没有任何调用点/界面派发**（对 `legado-with-MD3` 全目录搜索 `--include=*.kt` 的结果里，其它命中均为 `BgmPool`/`ReplaceRule`/`HighlightTagRule`/`DictRule`/`TxtTocRule`/`RssSource`/`BookSource` 等其它规则，不是标签分组规则）。
- 标签分组规则唯一的界面入口：
  - `...\app\src\main\java\io\legado\app\ui\main\bookshelf\GroupManageSheet.kt:175-183`：「+」菜单 → `TagGroupRuleEditSheet`（新增）；`:261-280` 挂载 `TagGroupRuleEditSheet`，保存派发 `TagGroupRuleIntent.SaveRule(rule, isNew)`。
  - `...\app\src\main\java\io\legado\app\ui\tagGroupRule\TagGroupRuleEditSheet.kt:41-151`：仅「分组名称 + 匹配正则」两输入框 + 保存 FAB + 复制/粘贴菜单。
  - 编辑时保留原 `order`：`TagGroupRuleEditSheet.kt:51-65`（`initial.copy(pattern = pattern, groupName = groupName)`）；新增时 `TagGroupRule()` 默认 `order = 0`。
- 因此：**参考版当前版本用户无法对标签分组规则做拖拽/按钮排序**；`MoveItem` / `SaveSortOrder` 是沿用 `BaseRuleViewModel` 的未接线能力。

### 1.4 参考版同类界面的排序交互范式（供对照，非标签分组规则）
- 其它规则列表屏（高亮标签规则、替换规则、字典规则、TXT 目录规则、RSS 源、书源等）统一采用：
  - 列表项整体/long-press 拖拽手柄：`...\app\src\main\java\io\legado\app\ui\widget\components\card\SelectionItemCard.kt:327-368`（`ReorderableItem` + `Modifier.longPressDraggableHandle(...)` 第 358 行；`reorderAccessibility` 第 318-324 行提供无障碍上移/下移）。
  - 拖动中只更新本地列表（`MoveItem -> moveItemInList`）；**拖动结束立即保存**（`LaunchedEffect(reorderableState.isAnyItemDragging) { if (!...isAnyItemDragging) SaveSortOrder }`）：
    - `...\app\src\main\java\io\legado\app\ui\highlightTagRule\HighlightTagRuleScreen.kt:105`（MoveItem）、`:217-221`（drag end → SaveSortOrder）、`:322-330`（ReorderableSelectionItem）。
    - `...\app\src\main\java\io\legado\app\ui\replace\ReplaceRuleScreen.kt:139`（MoveItem）、`:232-235`（drag end → SaveSortOrder）、`:426-436`（ReorderableSelectionItem）。
  - 即参考版规则列表通用约定是「长按拖动，拖完立即保存」，不是退出页面时保存；「上移/下移」仅作为无障碍操作路径存在（`reorderAccessibility`）。
- **书籍分组管理网格（BookGroup，不是标签规则）**：
  - `...\app\src\main\java\io\legado\app\ui\main\bookshelf\GroupManageSheet.kt:105-126`：`rememberReorderableLazyGridState` 拖动时改本地 `listData`；`LaunchedEffect(reorderableState.isAnyItemDragging)` 在拖动结束时把 `listData` 重写 `order=index` 并 `viewModel.upGroup(*updatedGroups)` 落库；`onMoveItem`（无障碍移动）也立即重写并落库（`:237-243`）。
  - 网格卡片交互：`:305-328` `ReorderableItem` + `longPressDraggableHandle`（长按拖动，带触感反馈）。

### 1.5 排序是否影响匹配优先级
- 归组函数 `applyTagGroupRules`：
  - `...\app\src\main\java\io\legado\app\help\book\BookExtensions.kt:444-501`（全量）；单书版 `:507-547`。
  - 编译全部规则 `:452-459`；对每本书遍历全部 `compiledRules`，任一标签命中就 `newGroupMask = newGroupMask or (groupCache[...])`（`:485-489`），**没有 break / 覆盖 / 首命中语义**；最终 `finalGroup = book.group or newGroupMask`（`:491`）。单书版 `:538-542` 同语义。
  - 调用方 `...\app\src\main\java\io\legado\app\data\repository\TagGroupRuleApplier.kt:10-17`；ViewModel 的 `autoApplyRules` 在 `TagGroupRuleViewModel.kt:202-208`（`repository.getAll()` 按 order 取全部规则再应用，但结果与顺序无关）。
- 结论：**排序只影响列表显示顺序**（DAO 排序 + `filterData` 排序）；不影响多条规则同时命中时的结果与优先级。
- 备注（次要、非优先级）：建组时按规则列表顺序解析/创建缺失的 BookGroup（`:463-479`），因此新组的掩码位分配顺序可能受规则顺序影响，但最终每本书命中的组集合不变。
- 对比：高亮标签规则 `parseHighlightedTags` 才有「按 order 排序后每标签首命中规则 break」的优先级语义（`BookExtensions.kt:389-412`），与标签分组规则不同。

---

## 2. Android 原版事实（legado-upstream）

- 全仓搜索 `TagGroupRule`、`tag_group`、`TagGroup`（`app/`、`modules/`、全部扩展名）**零命中**；搜索 `applyTagGroupRules` 亦零命中。
- 原版 `BookGroup` 只有 `order` 字段用于书籍分组排序（`D:\OH-WorkSpace\LegadoTeam\legado-upstream\app\src\main\java\io\legado\app\data\entities\BookGroup.kt:18-20`），与「标签分组规则」无关；原版书籍分组管理在 `...\ui\book\group\GroupManageDialog.kt`。
- 结论：**原版不存在标签分组规则功能**，因此不存在同类交互/保存方式；原版与参考版之间**没有**针对该功能的实质冲突可对照（标签分组规则是参考版新增能力）。若原版以其他名称存在类似「按标签自动归组」功能：**未确认**（按现有标识符未找到）。

---

## 3. 我方现状（D:\OH-WorkSpace\LegadoTeam\legado）

### 3.1 Rust 侧
- 表结构（已有 `order` 列，**无需迁移**）：
  - `D:\OH-WorkSpace\LegadoTeam\legado\rust\legado-db\src\schema.rs:971-984`：`CREATE_TAG_GROUP_RULES` 定义 `tag_group_rules(id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, pattern TEXT NOT NULL DEFAULT '', groupName TEXT NOT NULL DEFAULT '', "order" INTEGER NOT NULL DEFAULT 0)`。
  - 迁移：`...\rust\legado-db\src\migration\tag_rules_v121.rs:16-21`（DDL 注释）、`:44-52`（`ensure_tag_rules_v121` 幂等建表）、`:55-79`（`Migration120To121`）；开库自愈在 `...\rust\legado-db\src\migration\migrations.rs`（见该文件引用/注册）。`SCHEMA_VERSION` 已含 v121（`schema.rs:109` 注释、`:194-197` 建表初始化）。
- 模型：
  - `...\rust\legado-core\src\models\tag_rule.rs:62-82`：`TagGroupRule { id, pattern, groupName, order }`（`order` 第 80-81 行，serde `order` 字段）。
- 仓储 `TagGroupRuleRepository`（文件 `...\rust\legado-db\src\repository\tag_group_rule_repository.rs`）：
  - `:16-17` 查询列 `SELECT id, pattern, groupName, "order" FROM tag_group_rules`。
  - `:32-54` `insert`（id>0 按主键 `INSERT OR REPLACE` upsert，id=0 自增插入；写入 `order` 原值）。
  - `:58-64` `delete`。
  - `:67-78` `find_all`：`ORDER BY "order" ASC, id ASC`（列表与归组共用）。
  - `:81-87` `count`。
  - **没有** `update_order` / `reorder` / 批量顺序更新函数（只有逐条 `insert` upsert 能改 `order`）。
- 归组应用 `...\rust\legado-db\src\repository\tag_group_applier.rs`：
  - `:118` / `:145` `find_all()` 取规则；`:132-141` `match_group_mask` 遍历全部规则，命中即 `new_group_mask |= rule.group_id`（无优先级、与顺序无关）；`:184` `final_group = group | new_group_mask`。
- FFI API（`...\rust\legado-ffi\src\api\tag_rule_api.rs`）：
  - `:62-64` `tag_group_rule_list()`；`:72-86` `tag_group_rule_save(rule_json)`（保存 + 同事务全量归组）；`:94-106` `tag_group_rule_delete(id)`（删除 + 同事务全量归组）；`:109-111` `tag_group_rule_sync()`；`:114-116` `tag_group_rule_apply_to_book(book_url)`。
  - **无排序函数**。
  - FFI 导出 `...\rust\legado-ffi\src\ffi.rs:3894-3918` 仅上述 5 个（`list/save/delete/sync/apply_to_book`）。

### 3.2 接口契约（docs\API_CONTRACT.md）
- §2.58 标签分组规则（5 个方法）：`D:\OH-WorkSpace\LegadoTeam\legado\docs\API_CONTRACT.md:2148-2164`。
  - `:2152` 表字段说明含 `"order" INTEGER NOT NULL DEFAULT 0（升序排序，同值按 id）`。
  - `:2156` 已知差异末尾明确写着「**④ 无拖拽排序 FFI**」。
  - 方法行仅 `:2160-2164`：`tagGroupRuleList` / `tagGroupRuleSave` / `tagGroupRuleDelete` / `tagGroupRuleSync` / `tagGroupRuleApplyToBook`，**没有批量保存顺序或类似方法**。
- 表 B 映射 `:487-491` 对应 5 个 `tag_group_rule_*`；现有总数口径：`:2416` 附录合计 **367**，`:2421` BookApi **365**，`:301` 表 B 185 对（如需新增方法须同步计数）。
- 同项目已有可复用的「全量重排」先例：
  - 替换规则排序 `reorderReplaceRules(List<int> ids)`（契约 `:878`、`:482`，说明 `:60`）：FFI `replace_rule_reorder(String idsJson)` → `legado-db\src\repository\replace_rule_repository.rs:223`（全量 id 校验、单事务重编号 `0..n-1`、重复/缺失/未知 id 一律报错零写入）。
  - Flutter 实现：`flutter_legado\lib\src\services\book_api.dart:757-764`；`rust_api_reader_data.part.dart:201-206`；`mock_book_api_reader_data.part.dart:114+`；Notifier `replace_rule_notifier.dart:111-174`；界面 `replace_rules_screen.dart:348-355`（`ReorderableListView.builder`）+ `:867-915`（拖动手柄 `ReorderableDragStartListener`）。

### 3.3 Flutter 侧
- 列表页/编辑页：
  - 列表：`D:\OH-WorkSpace\LegadoTeam\legado\flutter_legado\lib\src\screens\tag_group_rules_sheet.dart`（底部 sheet，不是独立页面）。
    - `:232-258` `_buildBody`：`ListView.builder` 直接渲染 `state.rules`（`:248-257`），**没有 `ReorderableListView`、没有拖动手柄、没有上移/下移按钮**。
    - `:260-290` `_buildRuleTile`：`ListTile` + 尾部删除按钮，无拖拽/长按排序。
    - 编辑对话框：`:333-503`，`_save` 在 `:430-437` 构造 `TagGroupRule(id: base?.id ?? 0, pattern, groupName, order: base?.order ?? 0)`——编辑保留原 order，**新增规则 order=0**。
  - 入口：`...\flutter_legado\lib\src\widgets\bookshelf\group_manage_sheet.dart:126-130` `_openTagGroupRules()` → `showTagGroupRulesSheet(context)`；`:281` 菜单调用；`:412` 菜单文案 `AppStrings.tagGroupRulesEntry`。
    - 该分组管理页**有**书籍分组（BookGroup）拖拽排序：`:467-533`（`LongPressDraggable`/`DragTarget`，拖完落库 `_persistOrder`），但那是 `BookGroup`，不是标签分组规则（`TagGroupRule`）。
- 数据读取接口与排序：
  - Provider/Notifier：`...\flutter_legado\lib\src\providers\tag_rules\tag_group_rules_notifier.dart:25-114`；`load()` `:30-42` 调用 `BookApi.tagGroupRuleList()`，用 `_decode` 原序解析，**不做本地排序**。
  - 模型：`...\flutter_legado\lib\src\providers\tag_rules\tag_rules_state.dart:88-141` `TagGroupRule {id, pattern, groupName, order}`（`order` :104-105，`toJson` :118-123）。
  - BookApi 抽象：`...\flutter_legado\lib\src\services\book_api.dart:2230-2257`（5 方法，**无排序方法**）。
  - Rust 实现：`...\flutter_legado\lib\src\services\rust_api_content_ext.part.dart:330-353`（5 方法）。
  - Mock 实现：`...\flutter_legado\lib\src\services\mock_book_api_content_ext.part.dart:780-907`；`tagGroupRuleList` `:788-792` 按 `_compareTagRuleOrder` 排序，比较器 `:677-684` 为 `(order, id)` 升序（对齐 Rust）。
  - 生成桥接：`flutter_legado\lib\src\bridge\frb_generated.dart` / `rust\legado-ffi\src\frb_generated.rs`（桥接由 `flutter_rust_bridge_codegen generate` 生成，见 `rust\DEVELOPMENT.md:169-178`；`rust\scripts\generate-bridge.ps1` / `.sh`）。
- 现有测试：
  - `flutter_legado\test\unit\tag_rules_notifier_test.dart`（列表解析/加载/保存/删除/同步等）。
  - `flutter_legado\test\widget\tag_group_rules_sheet_test.dart`（sheet 列表、保存、删除、同步等）。
  - Rust 侧：`tag_group_rule_repository.rs:100-166` 单元测试；`legado-ffi\src\api\tag_rule_api.rs:118-380` FFI 测试。

### 3.4 我方结论
- **当前没有任何排序能力**：没有排序 FFI / BookApi 方法 / Notifier 方法 / 界面拖拽或按钮入口。
- 列表显示顺序由 `tag_group_rules` 表的 `order ASC, id ASC` 决定（Rust `TagGroupRuleRepository::find_all`，`tag_group_rule_repository.rs:70`；Mock 同口径 `mock_book_api_content_ext.part.dart:677-684,790`）。
- 由于：新增规则 `order` 恒为 0（`tag_group_rules_sheet.dart:435`：`base?.order ?? 0`），现有编辑也不改 `order`，所以**当前所有规则 order 均为 0，实际显示顺序 = id 升序（创建顺序）**。除非外部直接用 `tagGroupRuleSave` 写入不同 `order`（例如其他调用方/工具构造 JSON），否则 order 字段不会变化。
- 排序不影响归组结果（`tag_group_applier.rs:132-141` 全部命中规则按位 OR，无先后权重）。

---

## 4. 差异结论与需裁决项

- **我方缺什么**：
  - 若要支持标签分组规则排序：缺 Rust 批量重排顺序 API（仓储函数 + FFI）、契约方法、BookApi/RustApi/Mock 实现、Notifier 排序方法、Flutter 界面排序交互（拖拽/手柄或上移下移）。
  - 数据库不需要迁移：`"order"` 列已在 v121 建表（`schema.rs:971-984`、`tag_rules_v121.rs:16-21`）。
- **参考版 vs 原版**：原版无此功能，无实质冲突。参考版本身 UI 层**没有**标签分组规则列表与排序入口（View/ViewModel 层未接线）；因此「参考版支持标签规则拖拽排序」只在数据层/ViewModel 层成立，用户可见层不成立。
- **需要用户裁决**：
  1. 计划项「参考版的标签规则是否支持拖拽排序；若支持，需补排序能力」的事实前提需要修正：参考版 `TagGroupRuleViewModel` 有排序代码但当前没有列表页派发。是否仍要补「标签分组规则排序」功能，由用户/主代理裁决：
     - 方案 A（严格用户可见对齐）：参考版当前用户不可见排序入口，我方可不补；仅把契约 §2.58「④ 无拖拽排序 FFI」的表述补充说明参考版未接线即可。
     - 方案 B（对齐参考版规则列表通用范式 / 补齐未接线能力）：按下方 §5 补 `tagGroupRuleReorder` + 界面拖拽排序（长按拖动，拖完立即保存；或沿用我方替换规则屏的拖动手柄 + `ReorderableListView`）。
  2. 若补，交互范式二选一（参考版规则列表是整项长按拖动 + 无障碍上移/下移；我方替换规则屏是右侧拖动手柄 + `ReorderableDragStartListener`）——两边都有先例，需要裁决采用哪种（或按参考版长按整项）。
- **另一处未确认**：参考版 `TagGroupRuleEditSheet` 只有编辑弹窗、缺少列表页/删除入口是否属有意设计或待补功能——**未确认**（仅从当前代码可确认不存在列表界面；git 历史仅一次提交 `488a375`，未见删除记录）。

---

## 5. 最小改动方案（若裁决补排序）

> 前提：沿用项目既有 `reorderReplaceRules`（批12）的全量 id 排序范式；**不需要数据库迁移**（`"order"` 已有）。

### 5.1 Rust 侧
- `rust\legado-db\src\repository\tag_group_rule_repository.rs`：
  - 新增 `pub fn reorder(&self, ids: &[i64]) -> LegadoResult<i32>`（或接收 `&Connection` 的事务由调用方控制，照 `ReplaceRuleRepository::reorder` 的实现与测试口径）。语义建议与 `reorderReplaceRules` 一致：
    - 入参为**当前库中全部**规则 id 的目标顺序；校验无重复、无缺失、无未知 id，否则返回参数错误且**零写入**；
    - 单事务内按索引写 `UPDATE tag_group_rules SET "order" = ?1 WHERE id = ?2`（`"order"` 需双引号），返回更新条数；
    - 边界口径照 `ReplaceRuleRepository::reorder` 先例（`replace_rule_repository.rs:222-294`）：空 ids 直接返回 0（不校验、不开事务）；合法集在单事务内逐行 `UPDATE ... SET "order" = 序号 WHERE id = ?`（`"order"` 需双引号）；返回更新条数。
  - 不需要调用 `apply_tag_group_rules_to_all`：参考版 `saveSortOrder`（`TagGroupRuleViewModel.kt:162-168`）仅 `moveOrder`，且归组结果与 order 无关（我方 `tag_group_applier.rs:132-141` 同样无关）；是否在重排后重新归组需在契约中写清（建议不重排归组，避免无意义副作用）。
- `rust\legado-ffi\src\api\tag_rule_api.rs`：
  - 新增 `pub fn tag_group_rule_reorder(ids_json: &str) -> LegadoResult<i32>`：解析 JSON 数组 `Vec<i64>` → `with_database(|db| repo.reorder(&ids))`（错误消息风格参照 `tag_group_rule_save` 的 JSON 解析错误）。
- `rust\legado-ffi\src\ffi.rs`：
  - 新增桥接函数（建议名 `tag_group_rule_reorder(ids_json: String) -> Result<i32, BridgeError>`），位置紧邻 `tag_group_rule_apply_to_book`（`:3894-3918` 之后）。
- 重新生成桥接：`flutter_rust_bridge_codegen generate`（或 `rust\scripts\generate-bridge.ps1` / `.sh`，见 `rust\DEVELOPMENT.md:169-178`），更新 `rust\legado-ffi\src\frb_generated.rs`、`flutter_legado\lib\src\bridge\frb_generated.dart`、`flutter_legado\lib\src\bridge\ffi\ffi.dart` 等生成文件。

### 5.2 接口层与契约
- `docs\API_CONTRACT.md`：
  - §2.58（`:2148-2164`）新增一行方法：
    - `tagGroupRuleReorder(List<int> ids)`：入参 `ids`（全量规则 id 顺序，Dart 序列化为 JSON 数组经 FFI `ids_json` 传输）；返回 `Future<int>`（重排条数）；重复/缺失/未知 id 一律参数错误且零写入；单事务重写 `"order" = 0..n-1`；不触发归组（顺序不影响归组结果）。
  - 同时更新 §2.58 已知差异 `:2156` 的第 ④ 条（把「无拖拽排序 FFI」改为已支持/说明参考版未接线），并补齐：
    - 表 B（`:487-491` 附近）新增 `tagGroupRuleReorder` ↔ `tag_group_rule_reorder`；
    - 计数：`:2416` 附录合计 367→368、`:2421` BookApi 365→366、`:301` 表 B 185→186、同名行 350→351；顶部变更记录补一行；
    - 如项目有契约测试（`test/unit/api_contract_test.dart`、`test/unit/api_contract_test` 类脚本），需同步让程序化计数闭合。
  - 是否还需要更新文档中的「方法模块保持 N」等计数：按当前契约计数规则处理（见 `:2416`、`:2421`）。

### 5.3 Flutter 侧
- `flutter_legado\lib\src\services\book_api.dart`（`:2230-2257` 区块）：新增 `Future<int> tagGroupRuleReorder(List<int> ids);`（doc 注明契约 §2.58）。
- `flutter_legado\lib\src\services\rust_api_content_ext.part.dart`（`:330-353`）：实现 `Future<int> tagGroupRuleReorder(List<int> ids) => bridge.tagGroupRuleReorder(idsJson: jsonEncode(ids));`（照 `reorderReplaceRules` 的 `rust_api_reader_data.part.dart:201-206` 写法）。
- `flutter_legado\lib\src\services\mock_book_api_content_ext.part.dart`（`:780-907`）：实现 `tagGroupRuleReorder`：校验 id 集合为全量、重写 `order = index`、不触发归组（Mock 顺序供列表/归组读取，语义对齐 Rust）；若测试需断言调用参数，可加 `_reorderTagGroupRuleCalls` / 末次 ids 记录（参照 `mock_book_api_store.part.dart:107-114` 的替换规则做法，或在现有 mock 文件加字段）。
- `flutter_legado\lib\src\providers\tag_rules\tag_group_rules_notifier.dart`：
  - 新增 `Future<bool> reorder(int oldIndex, int newIndex)`（或 `reorderList(List<int> ids)`）：乐观更新本地 `rules` 并重写 `order=0..n-1` → 调 `api.tagGroupRuleReorder(...)` → 失败 `load()` 回滚并置 `error`；照 `replace_rule_notifier.dart:111-174` 的 `_commitOrder` 写法；可加串行门闩避免在途请求交错。
- `flutter_legado\lib\src\screens\tag_group_rules_sheet.dart`：
  - 把 `_buildBody` 的 `ListView.builder`（`:248-257`）改为可重排列表：
    - 若采用**参考版规则列表范式**：整项长按拖动 + 无障碍上移/下移（Flutter 可用 `ReorderableListView.builder` 默认长按拖动，或 `ReorderableDelayedDragStartListener`）；
    - 若采用**我方替换规则屏范式**：`ReorderableListView.builder` + 尾部拖动手柄 `ReorderableDragStartListener`（见 `replace_rules_screen.dart:348-355, 867-915`），尾部删除按钮保留；
    - `onReorderItem`/`onReorder` 中调用 Notifier.reorder（拖完立即保存，符合参考版规则列表「拖完即存」）；**编辑对话框仍保留 `order: base?.order ?? 0` 改为对新增规则合理赋值**（建议新增规则 `order = 当前规则数 / max(order)+1`，避免新规则插入后因 order 同为 0 被 id 排序挤到旧规则之后与界面位置不一致——具体口径需实现时统一；参考版新增默认 0 也存在同样 tie-break 行为）。
  - 现有 `tag-group-rule-sync` / `tag-group-rule-add` / 删除 key 保持不变，避免破坏现有 widget 测试。
- `flutter_legado\lib\src\providers\tag_rules\tag_rules_state.dart`：无需改结构（`TagGroupRule` 已有 `order` 与 `copyWith(order:)`）；如需列表排序辅助可复用。

### 5.4 建议补的测试
- Rust 单元测试（`rust\legado-db\src\repository\tag_group_rule_repository.rs`）：
  - `test_reorder_renumbers_zero_based`：插入乱序 order 的规则 → `reorder(&[id2,id1,id3])` → `find_all` 顺序与 `order=0,1,2` 正确。
  - `test_reorder_rejects_duplicate_missing_unknown_and_empty`：重复 id / 缺失 id / 未知 id 均返回错误且零写入（回读 order 不变）；空库 `reorder([])` 返回 0。
- Rust FFI 测试（`rust\legado-ffi\src\api\tag_rule_api.rs`）：
  - `tag_group_rule_reorder` 经 JSON 数组调用后 `tag_group_rule_list` 顺序改变；非法 JSON / 非数组 / 非法 id 集合返回错误；验证重排不改变书籍 `group` 掩码（不触发归组）。
- Flutter 单元测试（`flutter_legado\test\unit\tag_rules_notifier_test.dart`）：
  - `reorder` 成功：一次批量调用 `tagGroupRuleReorder` 且入参为全量 id 顺序，`state.rules` 顺序与 `order` 更新为 `0..n-1`；
  - `reorder` 失败：`load()` 回滚并设置 error；Mock 实现同样覆盖全量校验/零写入。
- Flutter widget 测试（`flutter_legado\test\widget\tag_group_rules_sheet_test.dart`）：
  - 列表可拖拽（`tester.drag` 长按/拖动手柄）后验证调用 `tagGroupRuleReorder(ids 顺序)`；已有序列表拖到新位置顺序变化；
  - 现有新增/编辑/删除/同步测试全部回归（新增规则 order 口径与现有断言一致）。
- 契约测试：`flutter_legado\test\unit\api_contract_test.dart`（如存在，按 `docs/API_CONTRACT.md` 方法计数与同名行/表 B 自动计数校验）需同步更新并通过。

---

## 6. 未确认 / 边界说明

1. 参考版 `TagGroupRuleViewModel` 的 `MoveItem` / `SaveSortOrder` 是否曾在历史版本有对应列表屏、或是否计划后续接入：**未确认**（当前工作区无调用点；该目录 git 历史仅 1 条提交 `488a375`，无删除文件记录）。
2. 参考版 `tag_group_rules` 表的 `order` 列由哪次 Room 迁移引入：**未确认**（`AppDatabase.kt` 仅见 `version = 133` 与实体注册，未见显式针对该表的迁移/自动迁移条目）。
3. 参考版是否存在以其他命名（非 `TagGroupRule` / `tag_group` / `TagGroup`）实现的同类「标签自动归组」列表与排序：**未确认**（按现有标识符全仓搜索未找到）。
4. Android 原版是否存在以其他命名/模块方式实现的同类功能：**未确认**（`TagGroupRule` / `tag_group` / `TagGroup` / `applyTagGroupRules` 全仓零命中）。
5. 我方 `TagGroupRulesNotifier.reorder` 串行门闩与新增规则 order 分配的最小实现细节属于实现设计，需实现时结合现有 `replace_rule_notifier` 与参考版默认 `order=0` 口径确定；参考版本身新规则也是 `order=0`（未显式赋新 order），因此若要「新增规则落在末尾」，需额外明确口径（**需裁决/实现时确认**）。
6. 本次调研全程只读，未修改任何项目文件、未运行编译/测试、未执行 git 写操作；未读取 `docs\evidence`。

编写者：ZCode 主代理派发的调研子代理（主代理已对照参考版源码核实关键结论） ｜ 2026-12-28
