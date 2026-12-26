# 调研报告：标签分组规则在保存书籍信息、刷新目录时自动生效（步骤 5 第二轮）

- 任务来源：`docs/REFACTORING_NEXT_BATCHES_20261226.md` 「步骤 5 的具体内容」第 3 项（第 226 行：「标签分组在保存书籍信息、刷新目录时自动生效｜批3 契约 §2.58 差异①」）
- 调研日期：2026-12-27
- 调研方式：只读静态代码调查（我方 `D:\OH-WorkSpace\LegadoTeam\legado`、参考版 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`、原版 `D:\OH-WorkSpace\LegadoTeam\legado-upstream` 三库对照），未做任何实机验证
- 路径约定：下文「我方」文件路径相对 `D:\OH-WorkSpace\LegadoTeam\legado`；「参考版」相对 `D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`；「原版」相对 `D:\OH-WorkSpace\LegadoTeam\legado-upstream`

## 一、结论摘要

1. **我方现状**：标签分组规则的数据表、9 个对外接口中的 5 个（§2.58）、分组管理页入口均已具备（批3，提交 `fb5dc80af4`），但**全代码库没有任何一处会自动应用这些规则**——连契约 §2.58 差异①中承诺的「UI 在书籍信息编辑保存后调用 `tagGroupRuleApplyToBook`」也未接线（该方法只有测试调用，无生产调用方）。保存书籍信息、刷新目录、更新书籍信息、加入书架、换源五个时机全部不经过归组逻辑。
2. **参考版语义**：规则在 4 类时机自动生效——`Book.save()`（覆盖详情页保存/加入书架/更新书籍信息/备注/变量/分组等所有经实体保存的路径）、`RefreshTocUseCase`（书架更新目录）、`BookInfoEditViewModel.save`（书籍信息编辑保存）、规则/分组变更（增删改即全量自动归组）。规则**只读标签、只加组位**：不修改 `customTag`/`kind` 文本（无「关键词替换」行为，替换是 §2.8 替换规则的职责），`finalGroup = book.group | newGroupMask` 只加不摘；重复应用幂等；非法正则单条跳过不报错。
3. **原版语义**：原版**没有标签分组规则**（全库 grep `TagGroupRule`/`applyTagGroupRules` 零命中）。`customTag` 只是纯数据字段（无 UI 编辑入口），`kind` 由书源规则解析写入，详情页只展示 `kind`+字数。
4. **建议方案**：在 Rust 写入链挂钩子（FFI `update_book`/`add_book` 写前算掩码并入组、`refresh_toc` 目录事务内单书归组），不新增 FFI 方法、不动 BookApi 计数；契约改 §2.2 两行、§2.9 一行、§2.58 差异①登记。有 4 个决策点需要主代理/用户确认（见第五节），其中「加入书架时机是否挂钩子」「规则增删改是否同批对齐自动全量归组」影响范围最大。
5. **主要风险**：自动生效**不会覆盖用户手动修改的标签**（规则对标签只读）；**不会重复替换**（OR 位掩码幂等）；真实风险在于我方特有的「整书陈旧快照写回滚分组位」既有缺陷（规则位会被钩子重新补上，手动位不会），以及错误语义、server 路径、定时任务波及等决策点。

## 二、我方现状（证据）

### 2.1 数据结构

| 项 | 位置 | 说明 |
|---|---|---|
| 表 `tag_group_rules` | `rust/legado-db/src/migration/tag_rules_v121.rs:16-21` | `id` INTEGER 主键自增 / `pattern` TEXT / `groupName` TEXT / `"order"` INTEGER；DB v120→v121，幂等建表+开库自愈（同文件 :29-31） |
| 模型 `TagGroupRule` | `rust/legado-core/src/models/tag_rule.rs:67-82` | serde 字段名与 Room 列名一致（camelCase）；**无 enabled**（对齐参考版实体，参考版 `app/src/main/java/io/legado/app/data/entities/TagGroupRule.kt:8`） |
| 显示标签纯函数 | `rust/legado-core/src/models/tag_rule.rs:135-145` `book_display_tag_list` | `customTag`+`kind` 各按 `,`/换行切分、trim、去重保序（对齐参考版 `BookExtensions.kt:149 getDisplayTagList`） |
| 正则编译链 | `rust/legado-core/src/models/tag_rule.rs:120-129` `compile_tag_pattern` | Java 方言适配 → `regex_safe` → `fancy-regex` 回退，双败返回 None 由调用方 warn 跳过 |
| 备份口径 | `rust/legado-db/src/migration/tag_rules_v121.rs:27-28` | 两表**不纳入备份**（对齐参考版 Backup.kt/Restore.kt） |

### 2.2 归组实现（legado-db）

`rust/legado-db/src/repository/tag_group_applier.rs`：

- `apply_tag_group_rules_to_all`（:43-51）：全量同步，单事务，返回掩码变化书籍数；
- `apply_tag_group_rules_to_book`（:57-65）：单书归组，单事务，书不存在返回 false；
- `apply_inner`（:68-119）归组主体：规则空表直接返回 0（:70-72 快路径）；逐条编译（:73-76）；`groupName`→groupId 按名解析、未命中 `get_unused_id()` 建 2^n 组（:155-184，组默认列对齐参考版 `BookGroup` 实体默认：enableRefresh/show=true、bookSort=-1，参考版 `data/entities/BookGroup.kt:14-28`）；每书取 `book_display_tag_list(customTag, kind)`（:102-105），任一标签命中任一规则 → 组位 OR 入掩码（:106-111）；**`final_group = group | new_group_mask` 只加组不摘手动分组**（:112-113）；仅变化书经 `BookRepository::update_group` 单列回写（:114，实现见 `rust/legado-db/src/repository/book_repository.rs:267-277`，只改 `books."group"` 不整书回写）；
- 现有单测 8 个（:234-386）：建组加位、手动位保留+同名组复用、customTag/kind 双来源、多规则 OR、非法规则跳过、幂等二次应用（:330-340）、单书应用、空 pattern、事务回滚。

### 2.3 对外接口（9 个中的标签分组 5 个）

- Rust FFI 导出：`rust/legado-ffi/src/api/tag_rule_api.rs:62-88`（`tag_group_rule_list` :62 / `tag_group_rule_save` :67 / `tag_group_rule_delete` :74 / `tag_group_rule_sync` :79 / `tag_group_rule_apply_to_book` :84）；
- FRB Dart wrapper：`flutter_legado/lib/src/services/rust_api_content_ext.part.dart:330-353`；
- BookApi 抽象：`flutter_legado/lib/src/services/book_api.dart:2184-2211`；
- Mock：`flutter_legado/lib/src/services/mock_book_api_content_ext.part.dart:780-888`（`_mockApplyTagGroupRules` :845-882 真语义 Mock，`tagGroupRuleSync` :885、`tagGroupRuleApplyToBook` :888）；
- 契约登记：`docs/API_CONTRACT.md` §2.58（:2069-2086），方法行 :472-476。

### 2.4 界面入口与调用现状

- 入口：分组管理页 AppBar 按钮（`flutter_legado/lib/src/screens/book_group_screen.dart:321-327`）→ `_openTagGroupRules`（:72-76，sheet 关闭后重载分组）→ `showTagGroupRulesSheet`（`flutter_legado/lib/src/screens/tag_group_rules_sheet.dart:21-27`）；
- sheet 内：规则增删改（:84-107，保存/删除后**只刷新列表，不触发归组**）+「应用归组」按钮（:154-159）→ `_sync`（:53-82）→ `tagGroupRulesNotifierProvider.syncAll`（`flutter_legado/lib/src/providers/tag_rules/tag_group_rules_notifier.dart:68-77`）→ `tagGroupRuleSync` 全量；
- **`applyToBook`（notifier :81-91）没有任何生产调用方**：全库 grep `applyToBook` 仅命中 notifier 自身、两个测试文件（`flutter_legado/test/unit/tag_rules_notifier_test.dart:233-253`、`tag_rules_mock_test.dart:334`）与注释。契约 §2.58 差异①所述「供 UI 在书籍信息编辑保存后调用」未实施。

### 2.5 自动应用现状：零

以下写入链全部**不经过**归组逻辑（逐一核实）：

| 写入入口 | 位置 | 是否应用规则 |
|---|---|---|
| FFI `update_book`（整书全行写） | `rust/legado-ffi/src/api/bookshelf.rs:202-210` | 否（merge 受保护列 :60-95 不含 group 归组逻辑，`repo.update` 全行写 `group=?14` 见 `book_repository.rs:1000-1050`） |
| FFI `add_book`（upsert 加书架） | `rust/legado-ffi/src/api/bookshelf.rs:164-199` | 否 |
| FFI `refresh_toc`（刷目录） | `rust/legado-ffi/src/api/reader.rs:708-995` | 否（preUpdateJs 持久化 :750-762、章节事务 :908-975、派生字段单列写 :959-965，均无归组） |
| 换源 `switch_book_source(_prefetch)` | `rust/legado-ffi/src/api/source_switch.rs:751 / :1181` | 否 |
| 定时任务 RefreshToc/CacheChapters | `rust/legado-ffi/src/api/auto_task_api.rs:208-245`（调用 `reader::refresh_toc` :239/:281） | 否（随 refresh_toc） |
| legado-server Web API | `rust/legado-server/src/handlers/bookshelf.rs:82-107`（直接 `repo.update`）、`handlers/toc_update.rs`（独立目录刷新实现） | 否（不经 FFI 钩子面） |

### 2.6 书籍分类标签与自定义标签的流转路径（五个时机）

**A. 保存书籍信息（编辑页）**
`EditBookInfoScreen._save`（`flutter_legado/lib/src/screens/edit_book_info_screen.dart:231-300`）→ `api.updateBook(updated)`（:270）→ BookApi.updateBook（`book_api.dart:58`）→ Rust `update_book`（`bookshelf.rs:202`）整行写 → 书架通知器刷新（:276）。
**注意**：我方编辑页只编辑书名/作者/封面/简介（:248-253），**没有 customTag 编辑控件**；参考版编辑页经 kindList chips 编辑 customTag（`BookInfoEditViewModel.kt:68-77` 初始化、`BookInfoEditScreen.kt:411-543` UI）并在保存时赋值 customTag（:146）后立即归组（:147）。我方 customTag 目前**无任何 UI 编辑入口**（全库 grep：仅模型/展示/搜索过滤引用，如 `flutter_legado/lib/src/utils/book_display_tags.dart:17-36` 书架展示、`providers/bookshelf/bookshelf_state.dart:271` 搜索命中），写入来源仅导入/备份 JSON。此 UI 缺口是独立差异（见第四节差异 6），不属本项范围但影响「保存书籍信息」时机的语义完整度。

**B. 刷新目录**
- 详情页菜单「刷新」：`flutter_legado/lib/src/screens/book_info_screen_builders.part.dart:565-572`（case 'refresh'）→ `_refreshToc`（:2248-2259，在架走 `api.refreshToc` :2259）；
- 书架「更新全部」：`flutter_legado/lib/src/screens/bookshelf_screen.dart:2962-2964`（case 'update_all'）→ `_updateAllBooks`（:3071 起）逐本 `api.refreshToc`（:3112）；
- 详情页加载在架分支：`flutter_legado/lib/src/screens/book_info_screen_load.part.dart:321`；
- 定时任务：`auto_task_api.rs:239/:281`。
以上全部汇入 Rust `refresh_toc`（`reader.rs:708`）：preUpdateJs 持久化（:750-762）→ 抓目录（含 tocUrl 自愈重试 :822-862、空结果保护 :864-885）→ 章节事务（删旧插新+派生字段+清失效缓存 :908-975）。**全程无归组**。

**C. 换源**
`flutter_legado/lib/src/screens/change_source_screen.dart:332` → `ChangeSourceNotifier.applySource`（`flutter_legado/lib/src/providers/change_source/change_source_notifier.dart:168-197`）→ `api.switchSourcePrefetch`（:177）→ Rust `switch_book_source_prefetch`/`switch_book_source`（`source_switch.rs:1181/:751`）事务内重写书籍行。**无归组**（参考版同样不应用，见第三节）。

**D. 从搜索结果加入书架**
搜索结果点击 → 详情页（`flutter_legado/lib/src/screens/search_screen_builders.part.dart:629-631、:1174-1175` 路由 `AppRoutes.bookInfo`）→ 详情页「加入书架」`_toggleShelf`（`book_info_screen_builders.part.dart:2402` `notifier.addBook`）→ `BookshelfNotifier.addBook`（`flutter_legado/lib/src/providers/bookshelf/bookshelf_notifier.dart:250-262`）→ `api.addBook`（:253）→ Rust `add_book`（`bookshelf.rs:164`）。其余 add_book 调用方：阅读前临时落库 notShelf（builders :2638）、打开目录页临时落库（:2310）、书架添加网址（`bookshelf_screen.dart:3199/:3329`）、RSS `java.addBook`（`rss_article_detail_screen.dart:1005`）。**无归组**。

**E. 更新书籍信息（详情页 webbookInfo 回写）**
`book_info_screen_load.part.dart`：首载在架分支 `api.webbookInfo`（:305）→ `BookOpenUtils.mergeWebInfo`（:312，更新 kind 等字段，`flutter_legado/lib/src/utils/book_open_utils.dart:536、:586` `kind: freshKind ?? book.kind`）→ 在架 `api.updateBook(b)` 回写 DB（:349）；U7 后台刷新分支 `webbookInfo`（:390）→ `mergeWebInfo(refresh: true)`（:395-400）→ 在架 `api.updateBook(b)`（:406）。Rust `webbook_info`（`rust/legado-ffi/src/api/web_book.rs:140-147`）只抓取返回 JSON、**不落库**——落库全部经 Flutter 侧 `updateBook`。**无归组**。

## 三、基准语义

### 3.1 参考版（legado-with-MD3）：规则在哪些时机生效、怎样改变书籍

**生效时机（4 类，全部有据可查）：**

1. **`Book.save()`**（`app/src/main/java/io/legado/app/data/entities/Book.kt:449-455`）：保存前先对内存对象执行 `applyTagGroupRulesForBook(this)`（:450），再 update/insert。凡走实体保存的路径都会归组，调用方包括：
   - 详情页「加入书架」按钮：`BookInfoViewModel.kt:937` `book.save()`；
   - 详情页**更新书籍信息**：`loadBookInfo` 成功后在架 `loadedBook.save()`（`BookInfoViewModel.kt:1176`）；详情页「刷新」菜单 `refreshCurrentBook`（:589-593）→ `refreshBook`（:1119）→ `loadBookInfo`，同样落到 save()；
   - 详情页各类小保存 `saveBook`（:892-916，:903 `book.save()`）：可更新开关（:666）、书籍变量（:757）、备注 `saveRemark`（:878-890，:882）、封面（:1279）、分组变更 `upGroup`（:1454/:1471/:1486）等；
   - Web API `BookController.kt:242` `book.save()`；本地书 `LocalBook.kt:582/:627`；音频进度 `AudioPlay.kt:290`、`AudioPlayCoordinator.kt:197/:205`；拟人阅读 `SimulatedReadingSheet.kt:98`。
2. **`RefreshTocUseCase.execute`**（`app/src/main/java/io/legado/app/domain/usecase/RefreshTocUseCase.kt:45`）：抓目录+sync 后、`bookRepository.update/replace`（:46-51）前对内存书归组；调用方为书架「更新」`BookshelfViewModel.kt:1282-1286 updateToc`。
3. **书籍信息编辑保存**：`BookInfoEditViewModel.save`（`app/src/main/java/io/legado/app/ui/book/info/edit/BookInfoEditViewModel.kt:127-163`）——先赋 `book.customTag = kindList.joinToString(",")`（:146），再 `applyTagGroupRulesForBook(book)`（:147），后 `bookRepository.update(book)`（:153）。
4. **规则/分组变更即全量自动归组**：`TagGroupRuleViewModel` 的 insert/update/delete 各自动调用 `autoApplyRules()` 全量归组（`app/src/main/java/io/legado/app/ui/tagGroupRule/TagGroupRuleViewModel.kt:187-207`），另有手动 `syncGroups()`（:228-235，`GroupManageSheet.kt:189` SyncGroups intent）；分组管理仓库变更同样事务内全量归组：`BookGroupMutationRepository.kt` addGroup（带 pattern 时 :46）、saveGroup（:65）、saveTagGroupRule（:74）、deleteTagGroupRule（:81）。

**明确不生效的时机（对照用）：**
- 搜索/发现/首页/冲突解决快速加书架：`AddToBookshelfUseCase.kt:32` 直接 `bookRepository.insert(b)`，无归组；
- 按 URL 添加：`AddBookUseCase.kt:68/:72` 直接 insert；
- **换源**：`ChangeBookSourceUseCase.kt:112` 直接 `bookDao.insert(newBook)`，无归组；
- 详情页带 toc 的 `addToBookshelf(book, toc)`（`BookInfoViewModel.kt:1082-1103`，:1088 insert）；
- 详情页高亮求值 `refreshMeta`（:1292-1317）只做 §2.57 高亮分组，不归组。

**规则怎样改变书籍**：`applyTagGroupRulesForBook`（`BookExtensions.kt:507-547`）与全量版 `applyTagGroupRules`（:430-501）：
- 输入 = 书籍显示标签 `getDisplayTagList()` = customTag+kind 切分去重（:149-150）；
- 每条规则 `Regex(rule.pattern)` 构造失败 try/catch 跳过（:511-514），不影响其余规则；
- 任一标签 `containsMatchIn` 命中任一规则 → 该规则组位 OR 入 `newGroupMask`（:538-541）；
- `groupName` 按名解析，未命中 `getUnusedId()` 建新 `BookGroup`（:517-531）；
- **`finalGroup = book.group or newGroupMask`——只加组、绝不摘手动分组**（:543-546，注释原文「Tag rules only add matching groups; manually assigned groups are preserved.」）；
- **不修改标签本身**：customTag/kind 文本全程只读，没有任何「关键词替换/改写标签」行为（替换类规则是独立功能，契约 §2.8）；
- 单书版只改内存 `book.group`，由调用方落库（Book.save/RefreshTocUseCase/EditViewModel 均在归组后才写库）。

**出错表现**：
- 非法正则：静默跳过该条（`mapNotNull` + try/catch，:511-514），其余规则照常，无用户可见报错；
- 归组抛异常（如建组 DB 失败）：`Book.save()` 无捕获，异常上抛——`BookInfoEditViewModel.save` 的 `execute{}` onError 记日志「书籍信息保存失败」（:157-163），**书未保存**（因为归组发生在写库前）；`RefreshTocUseCase` 整体 `runCatching`（:25），onFailure（:56-63）给书打 `updateError` 类型标记，**章节也不落库**（归组在 insertChapters :53 之前）；
- 无规则/全部非法规则：直接 return，零写入；无标签的书不命中任何规则（含空 pattern，`any{}` 恒 false，我方 applier :360-370 测试同口径）。

### 3.2 原版（legado-upstream）：没有标签分组规则

- 全库 grep `TagGroupRule`/`tagGroupRule`/`applyTagGroupRules` **零命中**——原版无此功能（此功能为参考版特有，任务背景亦如此说明）；
- `customTag` 是纯数据字段：实体定义 `data/entities/Book.kt:62`，迁移透传 `Book.kt:460`、`help/book/BookExtensions.kt:282`；JS 补全语言列表提及 `ui/code/RuntimeObjectCompletionLanguage.kt:181`；**UI 无编辑入口**（`ui/book/info/edit/` 下 grep customTag 零命中，layout XML 亦零命中）；
- `kind`（分类标签）由书源规则解析写入：`model/webBook/BookInfo.kt:85-88`（`analyzeRule.getStringList(infoRule.kind)` 非空才覆盖 `book.kind`）；
- 详情页标签展示 = 字数+kind 切分：`data/entities/BaseBook.kt:42-53 getKindList`，渲染于 `ui/book/info/BookInfoActivity.kt:898-945 upKinds`（本地书追加文件大小）；
- `Book.save()`（`Book.kt:473-478`）只做 has→update/insert，无任何标签/分组附加逻辑。

## 四、差异逐条清单（我方 vs 参考版）

| # | 差异 | 我方证据 | 参考版证据 | 处置建议 |
|---|---|---|---|---|
| 1 | **保存书籍信息/更新书籍信息不自动归组**（本项核心） | `edit_book_info_screen.dart:270` updateBook 后无归组；`book_info_screen_load.part.dart:349/:406` 同 | `BookInfoEditViewModel.kt:147`；`BookInfoViewModel.kt:1176`→`Book.kt:450` | 本批实施（钩子见第五节） |
| 2 | **刷新目录不自动归组**（本项核心） | `reader.rs:708-995` 全程无归组 | `RefreshTocUseCase.kt:45` | 本批实施 |
| 3 | **加入书架不自动归组** | `bookshelf.rs:164-199` add_book 无归组；我方加书架入口在详情页按钮（`builders:2402`） | 详情页按钮走 `book.save()` 归组（`BookInfoViewModel.kt:937`）；搜索快速加书架**不**归组（`AddToBookshelfUseCase.kt:32`） | 决策点①：计划文案只列「保存书籍信息、刷新目录」两时机；参考版用户可见行为（详情页按钮）会归组。建议挂钩子，需确认 |
| 4 | **规则增删改不自动全量归组**（保存/删除只刷新列表；归组靠手动「应用归组」按钮） | `tag_group_rules_notifier.dart:43-62`；`tag_group_rules_sheet.dart:53-82`；契约 §2.58 `tagGroupRuleSave` 行明写「不立即触发归组」（`docs/API_CONTRACT.md:2082`） | `TagGroupRuleViewModel.kt:187-207` insert/update/delete 即全量归组；`BookGroupMutationRepository.kt:46/:65/:74/:81` | 决策点②：本批范围外还是同批对齐？契约现文案与参考版相反，若对齐需改契约 |
| 5 | **换源不自动归组** | `source_switch.rs:751/:1181` 无归组 | `ChangeBookSourceUseCase.kt:112` 同样无归组 | **无差异**，双方一致，不动 |
| 6 | 编辑页无 customTag 编辑控件（我方编辑页只有书名/作者/封面/简介） | `edit_book_info_screen.dart:113-149` 仅 4 个输入框 | `BookInfoEditScreen.kt:411-543` kindList chips 编辑 customTag | 独立 UI 缺口（标签编辑入口），建议另行登记，不并入本批 |
| 7 | Web API（legado-server）保存/刷目录路径不经过 FFI 钩子面 | `legado-server/src/handlers/bookshelf.rs:82-107`、`handlers/toc_update.rs` 独立实现 | `BookController.kt:242` book.save() 归组 | 决策点③：若 FFI 层挂钩子则 server 天然不覆盖；建议登记差异或另批接线 |
| 8 | 归组失败时的错误语义 | （现状无钩子，无从谈失败） | 归组在写库前，失败 ⇒ 保存/刷新整体失败（§3.1） | 决策点④：钩子设计需选择「写前失败上抛」（对齐）或「写后失败仅日志」（降级），见第五节 |
| 9 | id 自增 vs 时间戳；无拖拽排序 FFI | 契约 §2.58 差异③④（:2077） | `TagGroupRule.kt` 默认 id 时间戳；`TagGroupRuleViewModel` 有 MoveItem/SaveSortOrder intent（:60-61） | 已登记差异，本批不动（拖拽排序在计划文档 :239 另有待核实项） |

## 五、实施方案（建议）

### 5.1 总体思路

参考版把钩子放在**数据层**（实体 save()/use case/仓库），不在 UI 层。我方对应面是 Rust FFI 写入入口。按 AGENTS.md「UI 层只做界面渲染、交互与状态管理，不含业务逻辑」（`AGENTS.md:49`），**不建议**在 Flutter 各调用点逐个补 `tagGroupRuleApplyToBook` 调用（调用点多达 10+ 处，且定时任务路径根本不经过 UI，必然漏挂）。推荐 **Rust 写入链钩子**：

**钩子点 1：FFI `update_book`**（`rust/legado-ffi/src/api/bookshelf.rs:202`）
- 在 `merge_protected_columns` 之后、`repo.update(&book)` 之前：调用新拆出的纯函数计算该书组掩码（读规则表+`book_display_tag_list(book.custom_tag, book.kind)`+规则匹配，**不写书**），`book.group |= mask` 后随既有整行写一次落库（单写，不加写放大）；
- 语义对齐参考版 `Book.save()`/`BookInfoEditViewModel.save`：归组在写库前，失败上抛 ⇒ 保存失败（参考版 :157-163 行为）；
- 覆盖调用方：编辑页保存、详情页元数据回写（更新书籍信息）、U7 后台刷新、封面/分组/开关/变量/备注等全部整书写（参考版这些路径同样经 saveBook→save() 归组，语义一致）。

**钩子点 2：FFI `add_book`**（`bookshelf.rs:164`）——决策点①确认后实施
- 同名冲突预检之后、update/insert_new_book 之前，同钩子点 1 算掩码并入组；
- 覆盖详情页加入书架、阅读前/开目录临时落库、添加网址、RSS java.addBook。

**钩子点 3：FFI `refresh_toc`**（`reader.rs:708`）
- 在章节事务提交前（`reader.rs:908-975` 事务内、`tx.commit()` :973 之前）对本书执行单书归组（复用 applier 的 `apply_inner(&tx, Some(book_url))`，需将其暴露为事务内可用的 pub 函数，如 `apply_tag_group_rules_to_book_tx`）；规则失败 ⇒ 事务回滚 ⇒ 刷新失败，对齐参考版 `RefreshTocUseCase`（:45 归组在 :53 insertChapters 前，失败走 onFailure :56-63）；
- 一处钩子自动覆盖全部 4 条刷新路径（详情页 `_refreshToc`、书架更新全部、详情页加载分支、定时任务）；
- 空章节回退路径（`reader.rs:868-885` 提前返回旧目录、未写书籍行）建议**不**归组（参考版该场景走异常路径，本就不归组）；
- 差异登记：参考版失败还会给书打 `updateError` 标记（`RefreshTocUseCase.kt:57-60`），我方 `refresh_toc` 现无此机制，是否补打标记列为决策点④的子项。

**applier 拆分**（`rust/legado-db/src/repository/tag_group_applier.rs`）：
- 新增 `pub fn compute_book_group_mask(conn, custom_tag: &str, kind: &str) -> LegadoResult<i64>`：复用现有 `compile_rules`（:134-151）+ `resolve_group_id`（:155-184）+ 匹配循环（apply_inner :102-111 的等价逻辑），只算掩码不写书；空规则表/全部非法规则返回 0（快路径）；
- 新增 `pub fn apply_tag_group_rules_to_book_tx(tx: &rusqlite::Transaction<'_>, book_url: &str) -> LegadoResult<bool>`：内部调 `apply_inner(tx, Some(book_url))`，供 refresh_toc 事务内使用；
- 现有 `apply_tag_group_rules_to_all`/`apply_tag_group_rules_to_book`/FFI 5 方法/Mock/notifier/sheet **全部不动**（手动「应用归组」按钮保留）。

### 5.2 需要应用规则的时机清单（钩子覆盖映射）

| 时机 | 我方入口 | 钩子 | 参考版对应 |
|---|---|---|---|
| 保存书籍信息（编辑页） | `edit_book_info_screen.dart:270` → update_book | 钩子 1 | `BookInfoEditViewModel.kt:147` |
| 更新书籍信息（详情页回写/U7 后台刷新） | `book_info_screen_load.part.dart:349/:406` → update_book | 钩子 1 | `BookInfoViewModel.kt:1176` |
| 详情页其他整书保存（备注/变量/封面/分组/开关） | `book_info_screen_builders.part.dart:619/:632/:987/:2194/:2453` → update_book | 钩子 1 | `BookInfoViewModel.kt:666/:757/:882/:1279/:1454` |
| 刷新目录（详情页/书架更新全部/详情加载/定时任务） | `builders:2259`、`bookshelf_screen:3112`、`load:321`、`auto_task_api:239/:281` → refresh_toc | 钩子 3 | `RefreshTocUseCase.kt:45` |
| 加入书架（详情页按钮/临时落库/添加网址/RSS） | `builders:2310/:2402/:2638`、`bookshelf_screen:3199/:3329`、`rss:1005` → add_book | 钩子 2（决策点①） | 详情页按钮 `BookInfoViewModel.kt:937` 归组；搜索快速加书架 `AddToBookshelfUseCase.kt:32` 不归组 |
| 换源 | `change_source_notifier.dart:177` → switch_book_source | **不挂**（双方一致） | `ChangeBookSourceUseCase.kt:112` 不归组 |
| 规则增删改 | `tag_group_rules_notifier.dart:43-62` | 本批不动（决策点②） | `TagGroupRuleViewModel.kt:187-207` 自动全量归组 |

### 5.3 对外接口变化

**不新增、不修改任何 FFI/BookApi 方法签名**（5 个 §2.58 方法、FRB wrapper、Mock 接口面全部不变；BookApi 362、§2.x 364 计数不变）。变化是**既有方法的内部语义**（写入后/写入前自动归组），契约文档需改 4 处：

1. `docs/API_CONTRACT.md` §2.2 `updateBook` 行（:501）：追加「整书写前按标签分组规则（§2.58）自动计算并并入组掩码（只加不摘；规则失败中止保存，对齐参考版 Book.save()）」；
2. §2.2 `addBook` 行（:500）：同上追加（若决策点①确认挂钩子）；
3. §2.9 `refreshToc` 行（:863）：追加「目录落库事务内对本书自动应用标签分组规则（§2.58），规则失败回滚刷新」；
4. §2.58 差异①（:2077）：更新为「【日期｜已对齐】参考版在 Book.save()/TOC 刷新处钩子单书自动归组；我方在 FFI update_book/add_book/refresh_toc 写入链挂钩子（写前算掩码/事务内单书归组），tagGroupRuleApplyToBook 与手动全量同步入口保留」；同时按项目惯例在文档头部更新记录表加一行（注明「零方法计数变化」）。

流程约束：AGENTS.md:45 要求**契约先行**——先改 API_CONTRACT.md 冻结，再实施代码；跨轨变更需相关轨道负责人确认。另按惯例同步：`docs/REFACTORING_NEXT_BATCHES_20261226.md` 步骤 5 表第 3 项状态（:226）、`docs/REFACTORING_ACTIVE_PLAN.md`、`CHANGELOG.md`、`flutter_legado/assets/updateLog.md`、pubspec 版本递增（AGENTS.md:60）。

### 5.4 测试用例

**Rust 单元测试：**
- `tag_group_applier.rs`：`compute_book_group_mask` 系列——命中标签返回组位（含按名建组）、未命中返回 0、多规则 OR、非法规则跳过不建组、空规则表快路径、customTag/kind 双来源、空 pattern 命中所有有标签书（复用现有 :234-370 夹具模式）；`apply_tag_group_rules_to_book_tx` 在外部事务内生效且随事务回滚；
- `legado-ffi/src/api/bookshelf.rs` tests（现有 mod tests :736 起）：
  - update_book：命中书保存后 group 含规则位；无规则书 group 不变；非法规则下保存仍成功且不归组；规则致掩码计算失败时 update_book 返回错误且书未写入（若采写前上抛语义）；
  - update_book 陈旧快照场景：Dart 传 group=0 的旧快照 + 库内已有手动位 → 落库后 group=快照值|规则位（**如实记录快照回滚手动位的既有行为**，防回归误判）；
  - add_book：新书命中归组；upsert 分支（地址已存在）同样归组；
- `legado-ffi/src/api/reader.rs` tests（现有 refresh_toc_with_fetcher 注入基建，`web_book.rs:191` 起测试助手）：刷新成功+命中标签 → group 写入；未命中 → 不变；空章节回退路径 → 不归组；事务内归组失败 → 整体 Err 且章节回滚。

**Flutter 测试：**
- Mock 一致性：`mock_book_api_sources.part.dart:17 addBook / :33 updateBook`、`mock_book_api_reader_data.part.dart:504 refreshToc` 写库后调用既有 `_mockApplyTagGroupRules(bookUrl)`（`mock_book_api_content_ext.part.dart:845`）；`test/unit/tag_rules_mock_test.dart` 增补「updateBook/addBook/refreshToc 自动归组、二次调用幂等、无规则不变」用例；
- `test/unit/tag_rules_notifier_test.dart`、`test/widget/tag_group_rules_sheet_test.dart`：不改动（notifier/sheet 行为不变），跑通防回归；
- `test/unit/api_contract_test.dart`：确认方法计数不变（362/364）；
- 实机验收（设备档）：书架配置「科幻→某组」规则后，①编辑保存书籍信息 ②刷新目录 ③更新全部，经 sqlite/run-as 或分组管理页核对 group 位与分组计数。

## 六、风险与不确定点

1. **自动生效会不会覆盖用户手动修改过的标签？——不会。** 规则对 `customTag`/`kind` **只读**（applier 仅 SELECT，参考版同样只读，`BookExtensions.kt:538`），任何路径都不会改写标签文本；组掩码 `final = group | mask` 只加不摘（applier :112-113；参考版 :543-546 注释原文）。**但有两个次级效应**：①用户手动把规则加过的组位摘掉后，下一次保存/刷新会**重新加回**（参考版同语义，属功能固有行为，建议在验收说明中提示用户）；②我方特有的**整书陈旧快照回滚**既有缺陷——`merge_protected_columns`（`bookshelf.rs:60-95`）保护列**不含 group**，Dart 侧旧 Book 对象整书回写会把库内 group（含手动位与规则位）打回快照值；挂钩子后规则位会被重新补上，**手动位不会**。参考版靠「新对象内存归组后再写」天然回避此问题，我方架构性缺口依旧（若要治理需把 group 纳入受保护列合并，但分组变更流程 `builders:2451-2453` 依赖整书 group 写，牵动面大，**不建议混入本批**，建议单独登记）。
2. **重复应用会不会重复替换？——不会。** 归组是位掩码 OR，天然幂等：二次应用无变化即零写入（applier :113-116 判等后才写；既有测试 `test_idempotent_second_apply` :330-340、`test_apply_to_single_book` :353-354 已覆盖）。「关键词替换」不属于本功能——替换是替换规则（契约 §2.8）的职责，标签分组规则全程不触碰文本。
3. **错误语义决策点④**：参考版归组失败 ⇒ 保存/刷新整体失败（写前归组）。本方案钩子 1/2 写前上抛可完全对齐；钩子 3 若放事务内（推荐）对齐「刷新失败+章节回滚」，但参考版还会打 `updateError` 标记（`RefreshTocUseCase.kt:57-60`），我方 refresh_toc 无此机制——补打标记属额外改动，建议登记差异或另行裁决。若采「写后钩子+仅日志」的简化变体，则与参考版失败语义不一致，须在契约明示。
4. **加入书架时机决策点①**：计划文案只列两时机，但参考版用户可见的详情页「加入书架」按钮会归组（走 Book.save()），搜索页快速加书架不会。我方加书架唯一入口是详情页按钮（搜索点击进详情），挂钩子更贴近参考版可见行为；不挂钩子则贴近「搜索快速加书架」分支。需主代理/用户定夺。
5. **规则增删改自动归组决策点②**：参考版规则变更即全量归组（`TagGroupRuleViewModel.kt:187-207`），我方契约明写「不立即触发归组」（`API_CONTRACT.md:2082`）且 UI 只有手动按钮。同批对齐会改变现有用户可见交互（保存规则瞬间全书架重组、可能自动建组），且我方 sheet 已有「应用归组」按钮承载手动语义——建议本批不动、单独登记，或由用户裁决。
6. **定时任务与批量更新波及**：钩子 3 使书架「更新全部」N 本书产生 N 次规则编译+匹配（每次 update_book 同理）。参考版 Book.save() 亦每次调用即编译，量级相同；规则表为管理屏小表，编译成本可忽略，但批量场景日志 warn（非法规则）会重复出现，建议实现时对「同次调用内同规则」只 warn 一次或降为 debug（实现细节，非阻塞）。
7. **server Web API 路径决策点③**：参考版 Web 保存书走 `BookController.kt:242` book.save() 归组；我方 legado-server 处理器直连仓库（`handlers/bookshelf.rs:107`），FFI 钩子覆盖不到。若要求全路径一致需在 server 侧补接（另一处改动面），建议先登记差异。
8. **孤儿组**：写前算掩码可能先建组、随后书行写失败（或 add_book 冲突预检外的异常）→ 空组残留。参考版同样无事务包裹（Book.save 不归组入事务），行为一致，风险可接受；实现时可将「建组+书行写」纳入同一事务进一步收紧（我方 refresh_toc 钩子天然在事务内，update_book/add_book 是否包事务为实现期选择）。
9. **Mock 一致性**：不改 Mock 会导致 Mock 档 UI 测试与真机行为分叉（Mock 的 updateBook/addBook/refreshToc 现无归组，`mock_book_api_sources.part.dart:17/:33`、`mock_book_api_reader_data.part.dart:504`）。已列入 5.4 测试项。
10. **未确认项**：①参考版是否有定时任务/自动刷新对应路径（参考库 grep 未发现 RefreshToc 的自动任务调用方，我方 auto_task 为自有/上游功能，未深入比对）；②参考版 ReadBook 临时书保存是否走 Book.save()（未查证，不影响本项结论）；③参考版真机实际行为（本报告为纯静态代码调研，未做实机对拍）；④我方 `webbookInfo` 更新书籍信息路径中 `mergeWebInfo` 对 kind 的覆盖门控细节（`book_open_utils.dart:536-630` 只核对了 kind 取值行 :586，canReName 门控未逐行核对）。

## 七、给下游实施的入口建议

- 改动文件清单（按方案 5.1）：`rust/legado-db/src/repository/tag_group_applier.rs`（拆 compute/tx 两函数）、`rust/legado-ffi/src/api/bookshelf.rs`（update_book/add_book 钩子）、`rust/legado-ffi/src/api/reader.rs`（refresh_toc 事务内钩子）、`docs/API_CONTRACT.md`（5.3 四处）、Mock 两文件、上述测试文件；
- 实施顺序：契约冻结 → applier 拆分+单测 → FFI 钩子+单测 → Mock 同步 → Flutter 测试 → 文档/版本/日志同步 → 实机验收；
- 决策点①②③④（第五节表格与 4/5/7/3 条）建议在动工前由主代理汇总请用户裁决，其中①④直接影响代码形态，②③可先登记差异后批处理。

—— 调研子代理 ｜ 2026-12-27