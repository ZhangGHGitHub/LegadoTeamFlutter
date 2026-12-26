# D4 换源与加入书架：同名书冲突处理与数据迁移面板 — 实施方案

日期：2026-12-26
性质：只读调研 + 方案设计（未修改任何源码、未运行构建/测试、未提交）
三个代码库：
- 我方：`D:\OH-WorkSpace\LegadoTeam\legado`（Rust `rust/` + Flutter `flutter_legado/lib/`）
- 参考版：`D:\OH-WorkSpace\LegadoTeam\legado-with-MD3`（Kotlin，用户可见行为目标基准）
- 原版：`D:\OH-WorkSpace\LegadoTeam\legado-upstream`（Kotlin，语义交叉核对）

所有结论均实际打开三个代码库源码核对，附文件与行号；拿不准处明确标注「未确认」。

---

## 0. 结论摘要

1. **参考版**在「搜索/发现/首页推荐/详情页加书架」与「换源时作为新书添加」命中同名书时，弹出冲突面板：候选列表（多本单选）+「共存 / 迁移」两按钮 + 设置按钮打开 7 项「要携带的数据」选项（默认全勾选）。同名判定 = 书名 NFKC 规范化 + 空白折叠后相同，且作者兼容（任一方为空即兼容），排除自身 bookUrl，排除 notShelf 临时书。
2. **原版**没有任何冲突面板与迁移选项：加书架静默继承同名同作者书的阅读进度；换源 `migrateTo` 静默全量迁移。冲突面板与逐项选项**均为参考版新增**。
3. **我方现状**：换源是「同行就地更新」（bookUrl 稳定主键），仅简单确认对话框；各加书架入口无查重无面板；书架同名判断只有 Flutter 展示层键集（绿点标记），Rust 有 `find_by_name_author` 但未暴露 FFI。**现存隐患**：`bookshelf_add` 走 `update → insert_replace` 路径，同名同作者不同 bookUrl 时会经 UNIQUE 索引静默替换旧书并级联删除其章节（代码推演确认，未实测，见 §3.6）。
4. **三大架构冲突需裁决**（§4.1，不自行取舍）：① 我方 `books(name,author)` UNIQUE 索引仍在，「两本并存」需删唯一索引的 DB 迁移；② 我方换源为就地更新，参考版「删旧插新」的迁移选项语义在我方换源入口基本是空操作，需决定换源入口是否引入选项面板；③ 我方 Book 无 `remark`（备注）字段/列，「备注和自定义简介」迁移项只能覆盖 customIntro 或先补列。
5. **推荐方案**：冲突查询 + 冲突解决各新增 1 个 Rust 复合 FFI（先更新 `docs/API_CONTRACT.md` 冻结契约），Flutter 侧新增 `ShelfConflictController` + 冲突面板 + 选项面板，接入 6 个加书架入口；换源入口维持就地更新现状（差异写入文档）。估算 **约 18.5 人日**（裁决项另计，见 §4.6）。

---

## 1. 参考版行为分析（问题 1）

### 1.1 触发条件（同名书判定规则）

核心用例 `FindBookshelfConflictUseCase`（`app/src/main/java/io/legado/app/domain/usecase/FindBookshelfConflictUseCase.kt:25-40`）：

- 候选来源：`BookDao.getShelfBookSummaries()`（`app/src/main/java/io/legado/app/data/dao/BookDao.kt:729-744`），SQL 条件 `WHERE type & notShelf = 0` —— **已下架（notShelf）的临时书不算冲突**（源码注释明确）。
- 判定三条件（`FindBookshelfConflictUseCase.kt:25-40`）：
  1. `bookKey(incoming.name) == bookKey(shelf.name)`；
  2. `BookMatchKey.authorCompatible(incoming.author, shelf.author)`；
  3. `shelf.bookUrl != incoming.bookUrl`（排除自身）。
- 排序：`sortedByDescending { it.durChapterTime }`（最近阅读优先）。

规范化规则（`app/src/main/java/io/legado/app/domain/model/BookMatchKey.kt:15-23`）：
- `BookMatchKey.of(value) = ReadRecordIdentity.bookName(Normalizer.normalize(value, Form.NFKC))` —— 先 Unicode NFKC，再书名规范化；
- `ReadRecordIdentity.bookName`（`app/src/main/java/io/legado/app/data/entities/readRecord/ReadRecordIdentity.kt:9-24`）= 空白折叠（`[\p{Z}\s]+` → 单空格）+ trim；
- `authorCompatible(left, right) = left.isBlank() || right.isBlank() || left == right` —— **作者任一方为空即视为兼容**，否则要求全等（注意：作者是原样比较，未做 NFKC/空白规范化，与书名规则不同——源码事实，照录）。

### 1.2 面板样式与选项默认值

面板组件 `BookshelfConflictSheet`（`app/src/main/java/io/legado/app/ui/widget/components/conflict/BookshelfConflictSheet.kt:88-194`）：
- 标题区 +「书架中已有的作品」候选卡片列表（封面、书名、作者、源名、章节数）；
- 多候选时 `AppRadioButton` 单选，单候选默认选中；
- 底部「共存 / 迁移」两按钮（`ConfirmDismissButtonsRow`）+ 右上设置按钮打开选项子面板；
- 解析中显示进度指示；成功/失败 toast 文案见 `BookshelfConflictController.kt:73-121`（`bookshelf_conflict_coexist_done / migrate_done / toc_failed / resolve_failed`）；
- 中文文案：`app/src/main/res/values-zh-rCN/strings.xml:3744-3762`（「检测到可能重复的作品」「共存」「迁移」「要携带的数据」等）；
- 冲突场景 `showDeleteDownloaded=false`（`BookshelfConflictSheet.kt:187`）——「删除已下载章节」项在加书架冲突面板中**隐藏**。

选项默认值 `ChangeSourceMigrationOptions`（`app/src/main/java/io/legado/app/domain/usecase/ChangeBookSourceUseCase.kt:23-33`），9 个 bool：

| 选项 | 默认 | 面板文案（ChangeSourceMigrationOptionsSheet.kt:78-99） |
|---|---|---|
| migrateChapters | true | （隐含，无独立勾选框） |
| migrateReadingProgress | true | 阅读进度（勾选时提示「若新源总章节比进度更少，阅读进度将调整至最后一章」，:81-88） |
| migrateGroup | true | 分组和排序 |
| migrateCover | true | 自定义封面 |
| migrateCategory | true | 分类与标签 |
| migrateRemark | true | 备注和自定义简介 |
| migrateAuthor | true | 作者 |
| migrateReadConfig | true | 阅读设置 |
| deleteDownloadedChapters | false | 删除已下载章节（仅换源面板显示） |

选项持久化：`ChangeSourceSettings`（`app/src/main/java/io/legado/app/domain/model/settings/ChangeSourceSettings.kt`，32 行，`migrationOptions()`）；面板内改动经 `ChangeSourceMigrationOptionsSaver`（`BookshelfConflictSheet.kt:50-77`）回写。

### 1.3 迁移 / 并存各写哪些字段到哪本书

两种语义都在 `app/src/main/java/io/legado/app/domain/usecase/BookMigration.kt`：

**迁移 `migrateInto`（:19-77）——旧书数据写入新书，随后旧书被删除**（换源语义，见 1.4）：
- 总章节数：`totalChapterNum = chapters.size`；
- 阅读进度：勾选时 `BookHelp.getDurChapter(durChapterIndex, durChapterTitle, chapters, totalChapterNum).coerceIn(0, chapters.lastIndex)` 按章节标题/序号把旧进度**重映射**到新目录；未勾选时重置为第 0 章 + `System.currentTimeMillis()`；
- 分组排序：`group` + `order`；
- 封面：`customCoverUrl`；分类标签：`customTag`；
- 备注简介：`customIntro` + `remark`（备注为 Book 独立字段，`Book.kt:73`）；
- 作者：`author`；
- 无条件：`canUpdate`、`disableReadRecord`；`config.fixedType` 时写 `type`；
- 阅读设置：`readConfig`；`wordCount` 为空时补旧值；`removeType(updateError)`。

**并存 `copyMigratableFieldsTo`（:85-117）——旧书字段复制到新书，旧书原样保留**：
- `group`（仅 group，不含 order）/ `customCoverUrl` / `customTag` / `customIntro` + `remark` / `author` / `readConfig`；
- 勾进度时：`durChapterIndex/Title/Pos/Time` **原样复制**（不重映射——与迁移语义不同，源码事实）；
- `wordCount` 空补。
- 并存**不搬阅读记录会话**（迁移才调 `readRecordRepository.reassignBookReadSessions(oldBook, newBook)`，`ChangeBookSourceUseCase.kt:96-123`）。

**冲突解析用例** `ResolveBookshelfConflictUseCase.kt`：
- coexist（:50-70）：新书目录抓取失败**降级**为空列表继续入库；
- migrate（:78-103）：目录为空抛 `BookTocUnavailableException`（:32-35）**中止不降级**（迁移是破坏性操作，拿不到新目录就不做）；
- `prepareNewBook`（:105-107）去 notShelf 位；`insertBook`（:130-138）`order==0` 时取 `getMinOrder()-1`（新书排书架最前）。

**换源主流程** `ChangeBookSourceUseCase.changeTo`（`ChangeBookSourceUseCase.kt:96-123`）：applyMigration → 缓存处理（勾 deleteDownloadedChapters → clearCache，否则 updateCacheFolder）→ 事务{删旧书章节、删旧书、插新书、勾 migrateChapters 时插新章节} → `reassignBookReadSessions` → 勾 migrateChapters 时 `ReadBook.onChapterListUpdated`。

### 1.4 入口清单与参数差异

| 入口 | 文件:行 | 参数差异 |
|---|---|---|
| 搜索页加书架 | `SearchViewModel.kt:96,139-141` → `SearchScreen.kt:790-795` | `conflictController.addToShelf(SearchBook)`，**无预载目录**——解析时由用例现场抓 toc |
| 发现页加书架 | `ExploreShowViewModel.kt:99,137-160` → `ExploreShowScreen.kt:269` | 同上，`addToShelf(intent.book)` |
| 首页推荐加书架 | `HomepageViewModel.kt:108,1048-1059` → `HomeScreen.kt:369-374` | 同上 |
| 详情页加书架 | `BookInfoViewModel.kt:925-955`（先查重）、`:1023-1073`（resolve） | **传入已加载的 `currentChapterList`** 避免二次抓取；另有「书架操作」面板展示重复副本（`:987-1004 refreshShelfDuplicates` 复用同一查重用例） |
| 换源面板「作为新书」 | `ChangeSourceSheet.kt:186-232`（performAction 查重）、`:502-540`（冲突接入） | coexist → `loadShelfBook` + `copyMigratableFieldsTo` + `onAddAsNew`；migrate → `onReplaceConflict(oldBook, source, newBook, toc, options)`；`:574-584` 换源设置按钮开选项 Sheet（initialOptions 取持久化值，**显示删除已下载章节项**） |
| 书籍详情页换源 | `BookInfoScreen.kt:551-571,610-621` | `onReplaceConflict` → `ReplaceConflictingBook` intent |
| 书架管理单本/批量换源 | `BookshelfManageScreen.kt:770-816` | 批量换源选项 Sheet 提示「选项只对本次操作生效」 |

面板宿主 `BookshelfConflictController`（`app/src/main/java/io/legado/app/ui/book/conflict/BookshelfConflictController.kt`，126 行）：`:46-58 addToShelf`、`:60-66 coexist/migrate`、`:73-121 resolve`（成功/失败 toast）。搜索/发现/首页共用同一 controller 类型。

---

## 2. 原版做法与参考版差异（问题 2）

原版（`legado-upstream`，分支 integration/upstream-latest）**没有冲突面板，也没有迁移选项**，同场景做法：

- **详情页加书架**：`BookInfoViewModel.kt:537-563` —— `bookDao.getBook(name, author)` 精确匹配（`BookDao.kt:128-129`）命中时**静默复制** `durChapterIndex/Pos/Title` 到新书，无任何对话框；
- **同名入库**：`BookDao.insert`（:220-238）`OnConflictStrategy.REPLACE` + `Book.kt:37` `Index(value=["name","author"], unique=true)` —— 同名同作者不同 bookUrl 的书**静默替换旧行**（含 memo 迁移）；
- **换源**：`BookInfoViewModel.kt:457-483 changeTo` → `Book.migrateTo`（`Book.kt:443-467`）**静默全量迁移**（getDurChapter 进度映射、durChapterTime、group、order、customCoverUrl、persistedCoverUrl、customIntro、customTag、canUpdate、readConfig），无用户选项；`BookSourceChange.kt:7-17 replaceBookAfterSourceChange` 事务内 replace/insert + 章节重建；
- **搜索页**：仅在架标记展示（`SearchViewModel.kt:88-116` 书架键集，`SearchAdapter.kt:120-122` 绿点/橙点），点击进详情页，无拦截无面板；
- **换源对话框**：`dialog_book_change_source.xml` 无迁移选项 checkbox。

**参考版新增**（原版没有的）：冲突检测用例、冲突面板 UI、共存/迁移双语义、7+1 项迁移选项及其持久化、阅读会话平移 `reassignBookReadSessions`、toc 失败的降级/中止区分、`(name,author)` 唯一索引取消（`Book.kt:36-38` `unique=false`，schema `app/schemas/io.legado.app.data.AppDatabase/133.json` 确认）、「备注 remark」字段（`Book.kt:73`，我方与原版语义见 §4.1 冲突③）。

---

## 3. 我方现状调研（问题 3）

### 3.1 换源路径与界面

- 界面：`flutter_legado/lib/src/screens/change_source_screen.dart`（1271 行）。`:97-100` 现有选项开关仅 4 个**抓取类**选项（_checkAuthor/_loadWordCount/_loadInfo/_loadToc，config 持久化）；`:303-350 _applySource` 仅简单确认对话框（`AppStrings.switchSourceTitle/switchSourceConfirm`）→ `applySource`。**无迁移面板、无「作为新书添加」选项**（grep「作为新书/addAsNew」无命中）。
- Notifier：`flutter_legado/lib/src/providers/change_source/change_source_notifier.dart:168-198 applySource` → `BookApi.switchSourcePrefetch`。
- Rust：`rust/legado-ffi/src/api/source_switch.rs`（4452 行）`:751 switch_book_source`、`:916-1050 commit_source_switch`、`:1181 switch_book_source_prefetch`。
- **关键架构事实**：`commit_source_switch` 是**同一行就地更新**（bookUrl 稳定主键不变）：只改 origin/originName/tocUrl/originBookUrl/name/author（canReName 门控）/cover/intro/kind/wordCount/downloadUrls + 目录派生字段；单事务内 update + 删旧章节 + 插新章节；进度 4 列 [B-3] 从 UPDATE 结构性排除，天然保留。与参考版「删旧书+插新书（bookUrl 改变）」语义根本不同。

### 3.2 各加书架入口路径

| 入口 | 文件:行 | 现状 |
|---|---|---|
| 详情页加书架 | `flutter_legado/lib/src/screens/book_info_screen_builders.part.dart:2305-2370 _toggleShelf`（另 :2273/:2414/:2586 有 addBook 调用） | 直接 `notifier.addBook`，**无查重无面板** |
| 搜索结果 | `flutter_legado/lib/src/screens/search_screen_builders.part.dart:632-636`（点击直达详情页）、`:937-955 _shelfKeySet/_isInBookshelf` | 仅绿点展示（对标原版 SearchViewModel 键集），加书架实际发生在详情页 |
| 发现页批量加书架 | `flutter_legado/lib/src/screens/explore_show_screen.dart:57-100 _addLoadedBooksToShelf`（批量 `importBooks`，Rust 判重）；`explore_book_list.dart:744-757 _isInShelf` 仅展示 | 无冲突面板 |
| 阅读器退出加书架 | `flutter_legado/lib/src/screens/reader_screen.dart:1140 _showAddToShelfDialog` | 简单确认框 |
| 书架按 URL 添加 | `flutter_legado/lib/src/screens/bookshelf_screen.dart:3246`（existingUrls 判重 skip） | 只按 bookUrl 判重，同名不同 URL 不拦 |
| 书单导入 | `flutter_legado/lib/src/screens/bookshelf_screen.dart:3403`（`'$name|$author'` 判重 skip） | Flutter 侧字符串键 skip，非面板 |

Notifier：`flutter_legado/lib/src/providers/bookshelf/bookshelf_notifier.dart:250-263 addBook` → `api.addBook`。

### 3.3 迁移相关 Rust 接口与 FFI（对照 docs/API_CONTRACT.md）

可复用的现有接口：
- `bookshelf_add / bookshelf_update`（`rust/legado-ffi/src/ffi.rs:237-247`；`rust/legado-ffi/src/api/bookshelf.rs:141-154 add_book、:156-167 update_book`；契约 §2.2 :493-563）；
- `update_read_config_field`（bookshelf.rs:178-197；契约 §2.2，单键写，规避整书 readConfig 覆盖）；
- `update_reading_progress`（bookshelf.rs:605+；契约 §2.9 :851；字段级单列写 + 越界收敛 [B-9]）；
- `set_book_group / reorder_books`（契约 §2.2/§2.14）；
- `switch_source_prefetch`（契约 §2.4 :653-654）；`import_books`（bookshelf.rs:588-594，走 RoomImporter → `BookRepository::insert`）；
- Flutter 侧抽象：`flutter_legado/lib/src/services/book_api.dart`（:55 addBook、:58 updateBook、:68 updateReadConfigField、:129 setBookGroup、:132 importBooks、:436 switchSourcePrefetch、:792 updateReadingProgress）；实现 `rust_api_sources.part.dart:20-27`、`rust_api_search_rss.part.dart:194`、`mock_book_api.dart`。

Rust 仓储层已有但**未暴露 FFI** 的能力：
- `BookRepository::find_by_name_author`（`rust/legado-db/src/repository/book_repository.rs:84-110`，SQL 精确 `name=? AND author=?`，无规范化）；
- `remap_book_url_preserving_chapters`（:686-728：迁移 chapters/highlights/cached_chapters/download_tasks/book_memos → 删旧行 → insert_replace）；
- `insert` 的 D5 冲突预检（:833-869：bookUrl 不存在但 (name,author) 与他书冲突 → 走 remap 保章节替换）。

**不存在的等价物**（grep 全 rust/ 确认）：
- `getDurChapter` 等价的「进度按新目录重映射」逻辑：不存在（dur_chapter 相关命中仅为字段定义、import_old、进度单列写）；
- `reassignBookReadSessions` 等价物：不需要——我方 readRecord 主键 `(deviceId, bookName, author)`（`rust/legado-db/src/schema.rs:539-557`），按书名+作者键控，书行替换后会话自动跟随（与参考版按 bookUrl 键控不同，这是对我方有利的架构差异）；
- `book_memos` 无 FFI（契约批 27 明确「只做数据层与备份」）；
- NFKC 规范化依赖：`rust/*/Cargo.toml` 无 `unicode-normalization` 之类依赖（grep 无命中），书名规范化需在 Rust 新增依赖或放 Dart 侧（见 §4.3）。

### 3.4 更新书籍信息时的受保护字段

`merge_protected_columns`（`rust/legado-ffi/src/api/bookshelf.rs:60-90`）：整书快照写（update_book）时，**origin / originName / tocUrl / originBookUrl / totalChapterNum / latestChapterTitle / latestChapterTime** 7 列强制取库内值（防快照过期覆盖）；`merge_missing_user_switches`（:92-118）：`disableReadRecord` 缺键时保留库内值。另外 `BookRepository::update`（book_repository.rs:871-955）的 UPDATE 语句**结构性排除** durChapterTitle/durChapterIndex/durChapterPos/durChapterTime 4 个进度列（[B-3]）。注意：受保护列机制**不含** group/customTag/customCoverUrl/customIntro/readConfig/author——这些列整书写时以传入快照为准（快照过期有覆盖风险，契约批 32b 已登记 readConfig 未建模键丢失 P3-7）。

### 3.5 书架同名书判断能力现状

- Flutter 展示层：搜索页 `_shelfKeySet/_isInBookshelf`、发现页 `_isInShelf`、书架书单导入 `'$name|$author'` 键集——**仅用于在架标记/去重 skip，无冲突检测与面板**；
- Rust：`find_by_name_author` 存在但仅内部使用（D5 预检），未暴露 FFI；无规范化（精确 SQL 匹配，全角/空白差异会漏判）；
- Flutter 全库 grep「conflict」无命中——**冲突面板 UI 完全不存在**。

### 3.6 现状隐患（代码推演确认，未实测）

`add_book`（bookshelf.rs:141-154）调 `repo.update(&book)`；`update` 在 affected==0 时**直接** `insert_replace`（book_repository.rs:871-955），**绕过** `insert()` 的 D5 预检（:833-869）。由于 `books` 存在 `CREATE UNIQUE INDEX index_books_name_author`（`rust/legado-db/src/schema.rs:930`）且 `foreign_keys=ON`（`rust/legado-db/src/connection.rs:37`）、chapters FK `ON DELETE CASCADE`（schema.rs:330），推演结论：**从详情页/按 URL 添加一本与书架中某书同名同作者但 bookUrl 不同的书时，旧书行被 INSERT OR REPLACE 静默替换，其 chapters 被级联删除**（book_memos/highlights 等无 FK 级联，成为孤儿行）。对照：`import_books` 批量路径走 `insert()`，有 D5 remap 保章节——两条路径行为不一致。此隐患正是冲突面板要根治的问题之一；是否已有用户受影响**未确认**（需实测或查日志）。

另一边缘（推演）：换源时 canReName 开启且新书名+作者与书架另一本书相同，`commit_source_switch` 的 UPDATE 会触发 UNIQUE 约束错误导致换源失败——现有代码未见防护，**未实测**。

---

## 4. 实施方案（问题 4）

### 4.1 三大架构冲突与可选方案（需裁决，本文不自行取舍）

**冲突①：`books(name,author)` UNIQUE 索引 vs「两本并存」**
我方 schema.rs:930 仍为 UNIQUE（原版同）；参考版已改 `unique=false`（Book.kt:36-38，133.json）。「共存」语义必须有同名同作者两行。
- 方案 A（对齐参考版）：DB 迁移 SCHEMA_VERSION 121→122，`DROP INDEX index_books_name_author` + 建普通索引（迁移框架已存在：`rust/legado-db/src/migration/migrations.rs`）。连带影响：`insert()` D5 预检与 `remap_book_url_preserving_chapters` 语义需重设计（索引删除后 INSERT 不再冲突，D5 变为死代码，需改为显式冲突询问）；`find_by_name_author` 由单行 Option 变多行；备份/恢复与 `import_old` 的判重假设需复查。历史库安全性：因索引一直唯一，存量库不可能已有同名同作者双行，迁移本身无损。
- 方案 B（保守）：保留 UNIQUE 索引，冲突面板**只提供「迁移（替换）」**，去掉「共存」按钮。改动小、无 DB 迁移，但与参考版用户可见行为不一致（缺共存），且「静默替换」变为「确认后替换」。
- 方案 C（折中）：本期先按 B 上线迁移语义，共存作为后续批次（需 A 的 DB 迁移）。
- **推荐**：A（唯一与参考版用户可见行为一致的选项），但按 AGENTS.md 红线（与参考版实质差异须暂停该项、给选项待裁决），**索引删除决策必须先经用户裁决**。

**冲突②：换源语义（就地更新 vs 删旧插新）**
参考版换源冲突面板只在「作为新书添加」时触发（新书 bookUrl 可能与书架书冲突）；我方换源是同行就地更新，不产生第二本书，且我方 ChangeSourceSheet 无「作为新书」选项（§3.1）。参考版的「迁移选项」在我方换源流程中大部分是空操作（行不删，数据天然保留；name/author/cover/intro/wordCount 的覆盖已由 canReName 门控 + 现有 4 个抓取选项控制）。
- 方案 A1（推荐）：换源入口**维持就地更新现状**，不引入迁移选项面板；冲突面板只接入 6 个加书架入口。理由：bookUrl 稳定使我方在书签/划线/缓存/下载任务维度天然优于参考版（无需 reassign/搬家）；参考版面板是其「删旧插新」架构的补偿设计，照搬到我方是语义错位。此差异需在交付文档中向用户明示。
- 方案 A2：为对齐参考版界面，在换源页加「要携带的数据」选项面板，把 7 个选项反向映射为「是否用新书源信息覆盖对应字段」（author 已有 _checkAuthor 雏形）。工作量 +2 人日，语义与参考版不完全等价（参考版选项控制「旧→新搬运」，我方只能控制「新覆盖旧」）。
- **推荐 A1**，A2 供裁决。

**冲突③：`remark`（备注）字段缺失**
参考版 Book 有 `remark`（Book.kt:73）+ 编辑 UI；我方 books 表无 remark 列（schema.rs:210+ 无此列）、Rust Book 模型无（legado-core/src/models/book.rs:170-290）、Flutter Book 模型无（models/book.dart:280-340）、详情页无备注编辑入口（grep 无命中）。迁移项「备注和自定义简介」中 customIntro 我方可映射，remark 无处可映射。
- 方案 A：本期该项仅映射 `customIntro`，面板文案改为「自定义简介」；remark 作为独立需求后补（加列 + 模型 + FFI + 编辑 UI，估 +3 人日，且属「原版不存在功能」需授权——原版 Book 也无 remark，是参考版新增字段）。
- 方案 B：本期一并补 remark 全链路，完整对齐参考版。
- **推荐 A**（remark 编辑是独立功能，混入本需求会显著扩大范围），待裁决。

### 4.2 迁移数据项 × 接口映射总表

以「加书架冲突」场景为准（换源入口按冲突②方案 A1 不接入面板）：

| 迁移项 | 现有接口可覆盖？ | 缺口与做法 |
|---|---|---|
| 目录/章节（migrateChapters） | 部分：`commit_source_switch` 内部有删旧章节+插新章节，但绑定换源流程；`import_books` 走 insert | 需新复合 FFI 内实现「抓取新书 toc → 写章节」；toc 获取复用 source_switch 现有抓取基建（**未确认**其可独立复用的粒度，实施时先验证） |
| 阅读进度（重映射） | 否 | 需移植 `BookHelp.getDurChapter`（原版 BookHelp.kt:828+）为 Rust helper（legado-core）；并存场景按参考版原样复制 dur_chapter_*（不重映射） |
| 分组和排序（group/order） | 是（Book 字段，插入前合并即可） | 无缺口；order==0 → min(order)-1 逻辑在 Rust 复合 FFI 内实现 |
| 自定义封面（customCoverUrl） | 是（Book 字段） | 无缺口。注意我方无 persistedCoverUrl 列（参考版有），迁移只涉及 customCoverUrl，与参考版一致 |
| 分类与标签（customTag） | 是（Book 字段） | 无缺口 |
| 备注和自定义简介 | customIntro 是；remark 否 | 见冲突③裁决 |
| 作者（author） | 是（Book 字段） | 无缺口 |
| 阅读设置（readConfig） | 是——**从库内旧行取原始 JSON 串直接复制到新书**，天然规避契约批 32b「整书 updateBook 写 readConfig 丢未建模键」问题 | 无缺口（勿走 update_book 整书路径） |
| 删除已下载章节 | 不适用 | 参考版冲突场景本就隐藏此项（BookshelfConflictSheet.kt:187）；我方换源就地更新也不涉及 |
| 阅读会话平移 | 不需要 | 我方 readRecord 按 (deviceId, bookName, author) 键控（schema.rs:539-557），行替换后自动跟随 |
| 旧书附属数据（划线/书签/缓存/下载任务/书便签） | 参考版不处理（除会话）；我方 D5 remap 已迁移 chapters/highlights/cached_chapters/download_tasks/book_memos | 「迁移」模式建议复用 `remap_book_url_preserving_chapters`（book_repository.rs:686-728）语义，优于参考版（避免孤儿行）；「并存」模式旧书不动，无此问题 |

**需要改数据库的项**：仅冲突①（删唯一索引，若裁决为 A）；冲突③方案 B 则加 remark 列。其余迁移项均写入既有列，无 schema 变更。

### 4.3 新增接口设计（契约变更，先更新 docs/API_CONTRACT.md 冻结）

按 AGENTS.md 纪律：FFI 边界变更前先更新契约；Rust 轨先行（跨轨阻塞项）。

1. **`find_shelf_conflicts(book_name: String, book_author: String, exclude_book_url: String) -> Vec<ShelfBookSummary>`**
   - 返回：bookUrl/name/author/originName/totalChapterNum/durChapterTime 轻量投影（对标参考版 getShelfBookSummaries，BookDao.kt:729-744）；
   - 规则：NFKC + 空白折叠书名匹配、authorCompatible、排除 exclude_book_url、`type & 1024 = 0`（我方 NOT_SHELF 位一致，legado-core/src/models/book.rs:51）、dur_chapter_time 倒序；
   - 规范化实现二选一：(a) Rust 新增 `unicode-normalization` crate 依赖（纯 Rust、体积小；**新增依赖需按仓库流程确认**）；(b) Dart 侧规范化后传参、Rust 精确匹配。推荐 (a)（单一事实源，避免两端漂移）；
   - 建议挂接位置：`rust/legado-ffi/src/api/bookshelf.rs` 新函数 + `ffi.rs` 导出 + `bridge/ffi/ffi.dart` 生成 + `book_api.dart`/`rust_api_*.part.dart`/`mock_book_api*.part.dart` 三处实现。
2. **`resolve_shelf_conflict(incoming_book_json: String, existing_book_url: String, mode: String /* "coexist"|"migrate" */, options_json: String) -> String`**（返回落地后的新书 JSON）
   - 单事务复合操作，Rust 侧编排：
     - coexist：抓新书 toc（失败降级空目录，对齐 ResolveBookshelfConflictUseCase.kt:50-70）→ 以 incoming 为基础按 options 从旧行合并字段（构造完整 Book 后一次 insert，避免中间态）→ order==0 取 min-1 → 插入（**依赖冲突①方案 A 的索引删除**；方案 B 下此模式不存在）；
     - migrate：抓新书 toc（失败抛错中止，对齐 :78-103）→ 移植 getDurChapter 重映射进度 → 复用 remap 语义迁移旧书附属数据 → 字段按 options 合并 → 删旧行插新书（方案 B 下经 INSERT OR REPLACE 天然替换）；
   - options_json 字段名与参考版 9 bool 对齐（migrate_chapters/migrate_reading_progress/migrate_group/migrate_cover/migrate_category/migrate_remark/migrate_author/migrate_read_config），便于对照测试。
3. 契约文档新增小节（建议 §2.2 书架操作下增补 2 方法 + 批注），登记：批 27 book_memos 无 FFI 的约束在 migrate 模式内部处理（Rust 事务内直接 SQL，不经 FFI，无契约冲突）。

### 4.4 界面实现与入口接入（Flutter）

新增文件（建议命名，遵循现有目录规范）：
- `flutter_legado/lib/src/models/shelf_conflict.dart`：`ShelfConflictCandidate` + `ShelfConflictMigrationOptions`（7 bool，默认全 true，对标参考版默认值）；
- `flutter_legado/lib/src/providers/bookshelf/shelf_conflict_controller.dart`：Riverpod Notifier，持有候选列表/选中项/面板开关/解析中状态（对标 BookshelfConflictController.kt:46-121），供多入口共用；
- `flutter_legado/lib/src/widgets/shelf_conflict_sheet.dart`：冲突面板（候选卡片列表 + 多候选单选 + 共存/迁移按钮 + 设置入口 + 进度指示），文案对齐 strings.xml:3744-3762；
- `flutter_legado/lib/src/widgets/shelf_migration_options_sheet.dart`：选项面板（7 勾选项 + 进度提示文案「若新源总章节比进度更少，阅读进度将调整至最后一章」）；选项持久化走现有 settings 服务（对标 ChangeSourceSettings.kt）；
- BookApi 抽象 + RustApi/MockBookApi 实现各 +2 方法。

入口接入（6 处，均为「加书架点击 → 先 find_shelf_conflicts → 命中开面板 / 未命中直加」）：
1. 详情页 `_toggleShelf`（book_info_screen_builders.part.dart:2305-2370）——已加载 toc 时可考虑传参跳过二次抓取（参考版 BookInfoViewModel.kt:1023-1073 做法；v1 可统一由 Rust 抓取，简化契约）；
2. 阅读器退出加书架（reader_screen.dart:1140，替换现有确认框逻辑为查重优先）；
3. 书架按 URL 添加（bookshelf_screen.dart:3246）；
4. 书单导入（bookshelf_screen.dart:3403，现有 skip 逻辑升级为面板或保持批量 skip——建议保持 skip，批量场景逐本弹面板体验差，**待裁决**）；
5. 发现页批量加书架（explore_show_screen.dart:57-100，同上建议：批量保持 importBooks 现状 + D5 remap，单本入口才弹面板，**待裁决**）；
6. 搜索页（无独立加书架按钮，经详情页入口覆盖，无需单独接入）。

换源入口：按冲突②方案 A1 不改动（若裁决 A2 则 change_source_screen.dart:97-100/:303-350 扩展）。

### 4.5 推荐方案与改动文件清单

推荐组合：冲突①A（删唯一索引，待裁决）+ 冲突②A1（换源不接入）+ 冲突③A（remark 后补）。

Rust 轨（先行）：
- `rust/legado-db/src/schema.rs`（SCHEMA_VERSION 122 + 索引变更）、`rust/legado-db/src/migration/migrations.rs`（迁移步骤）、`rust/legado-db/src/repository/book_repository.rs`（find_by_name_author 多行化/D5 重设计/冲突查询）、`rust/legado-core/src/models/book.rs` 或新 helper（进度重映射移植）；
- `rust/legado-ffi/src/api/bookshelf.rs`（2 新 FFI）、`rust/legado-ffi/src/ffi.rs`（导出）、`rust/legado-ffi/src/api/source_switch.rs`（如 toc 抓取复用需拆函数）；
- `docs/API_CONTRACT.md`（新小节冻结）。

Flutter 轨：
- 新增：models/shelf_conflict.dart、providers/bookshelf/shelf_conflict_controller.dart、widgets/shelf_conflict_sheet.dart、widgets/shelf_migration_options_sheet.dart；
- 修改：services/book_api.dart、services/rust_api_sources.part.dart、services/rust_api_search_rss.part.dart（或新 part）、services/mock_book_api*.part.dart、bridge/ffi/ffi.dart（生成）、screens/book_info_screen_builders.part.dart、screens/reader_screen.dart、screens/bookshelf_screen.dart、providers/bookshelf/bookshelf_notifier.dart、settings 持久化、字符串资源。

### 4.6 工作量估算（人日）

| 工作项 | 估算 |
|---|---|
| Rust：冲突查询 FFI + 书名规范化（含依赖决策） | 1.5 |
| Rust：resolve 复合 FFI（coexist+migrate+进度重映射移植+事务+remap 复用） | 3.5 |
| Rust：schema 迁移（删唯一索引）+ D5/remap 语义重设计 + 备份导入复查 | 1.5 |
| Rust：集成测试 | 2 |
| 契约更新 + frb 代码生成 + BookApi/RustApi/Mock 三处实现 | 1 |
| Flutter：模型 + 选项持久化 | 1 |
| Flutter：冲突面板 + 选项面板 UI | 2.5 |
| Flutter：ShelfConflictController | 1 |
| Flutter：入口接入（3-4 处面板化） | 1.5 |
| 文案 + widget 测试 | 1 |
| 联调回归 + 文档 | 1.5 |
| **合计** | **约 18.5** |
| 增项：remark 全链路（冲突③B） | +3 |
| 增项：换源选项面板（冲突②A2） | +2 |

### 4.7 主要风险

1. **UNIQUE 索引删除的连带面**（冲突①A）：D5 预检/remap/备份恢复/import_old 判重假设全部要复查；漏改会导致重复书或导入回归。缓解：迁移前后各跑全量集成测试；灰度批次。
2. **进度重映射移植偏差**：getDurChapter 是启发式（按旧章数比例 + 标题近邻搜索，BookHelp.kt:828+），移植后与参考版行为可能有细微差异。缓解：以原版 Kotlin 实现为基准写对照测试（同输入同输出）。
3. **静默替换隐患的存量数据**（§3.6）：若已有用户踩过，其旧书章节已被级联删除，本方案无法追溯恢复。缓解：实施前实测确认隐患存在性与影响面。
4. **toc 抓取在冲突解析内的网络依赖**：面板打开后解析需抓目录（搜索/发现入口无预载 toc），弱网下耗时长；参考版以进度指示 + 失败降级/中止处理，我方需同等体验。
5. **换源 canReName 撞 UNIQUE 约束**（§3.6 边缘）：索引删除（冲突①A）后此风险自动消失；若选方案 B 保留索引，需单独加防护。
6. **批量入口语义**（书单导入/发现批量）：逐本弹面板不现实，保持 skip/remap 则与参考版行为有差异，需明示。

---

## 5. 测试设计（问题 5）

原则：每项迁移数据至少一条测试；同时覆盖「迁移后旧书信息按选项保留或更新」与「并存时两本互不影响」。Rust 集成测试放 `rust/legado-db/tests/integration_test.rs` 与 legado-ffi 测试；Flutter 测试用 MockBookApi + widget test。

### 5.1 Rust：冲突查询（find_shelf_conflicts）
- T1 规范化匹配：书架书「凡人 修仙传」（含全角/多空格变体「凡人　修仙传」），incoming 各种空白/全角写法均判命中；大小写作者「Zhang San」vs「zhang san」——按参考版事实作者原样比较不命中（固化该差异，防意外「修复」）；
- T2 作者兼容：incoming 作者为空 → 命中；书架作者为空 → 命中；双方非空不同 → 不命中；
- T3 排除自身 bookUrl + notShelf 临时书（type&1024≠0）不出现在候选；候选按 dur_chapter_time 倒序。

### 5.2 Rust：并存模式（coexist，依赖冲突①A）
- T4 并存基本盘：同名同作者两行共存，bookUrl 不同；`find_shelf_conflicts` 返回 2 候选；
- T5 进度项：勾进度 → 新书 dur_chapter_* 与旧书一致（原样复制语义）；不勾 → 新书进度为空/零值，旧书进度不变；
- T6 分组项：勾 → 新书 group 同旧书、order 不继承（参考版并存仅复制 group）；不勾 → 新书默认分组；旧书 group/order 两模式下均不变；
- T7 封面/标签/简介/作者项：各勾与不勾各一条断言（custom_cover_url/custom_tag/custom_intro/author 复制或缺省），旧书字段不变；
- T8 阅读设置：旧书 read_config 含未建模键（如 `{"fontSize":18,"legacyKey":"x"}`）→ 复制后新书 read_config **逐字节一致**（验证不经整书 updateBook 路径）；
- T9 互不影响总测：并存后改新书进度/分组/删除新书 → 旧书全部字段与章节数不变（反向同理）；
- T10 toc 失败降级：新书源 toc 抓取失败 → coexist 仍成功入库（空目录），不抛错。

### 5.3 Rust：迁移模式（migrate）
- T11 进度重映射：旧书 durChapterIndex=50/60 章、durChapterTitle=「第五十一章 …」，新书目录 30 章且含同名标题 → 重映射后 idx 落在标题匹配章且 `coerceIn(0, 29)`；新书目录更短无标题匹配 → 按比例映射 + 收敛到末章（对齐面板提示文案）；
- T12 不勾进度：迁移后新书 durChapterIndex=0、durChapterTime=当前时间戳；
- T13 迁移字段全量：勾全项 → 新书 group/order/custom_cover_url/custom_tag/custom_intro/author/read_config/wordCount（空补）逐项等于旧书值；逐项取消 → 对应字段保持新书源值/缺省；
- T14 旧书处置：migrate 后旧 bookUrl 行不存在；chapters 被新书目录替换；book_memos/highlights/cached_chapters/download_tasks 按 remap 语义迁移到新 bookUrl（无孤儿行）；readRecord（按 name+author 键控）自动跟随，无需搬家；
- T15 toc 不可用中止：新书目录为空/抓取失败 → migrate 抛错（BookTocUnavailable 语义），**DB 零变更**（旧书原样在架）；
- T16 order 规则：新书 order==0 → 取 min(order)-1；
- T17 契约回归：migrate 全程不触碰 §3.4 受保护 7 列的库内值语义（新书 origin 等取新书源值，旧书行已删）。

### 5.4 Flutter
- T18 面板结构：单候选无单选钮；多候选默认选中最近阅读；「共存/迁移」按钮与设置入口可点；不出现「删除已下载章节」项（对齐 BookshelfConflictSheet.kt:187）；
- T19 选项默认值与持久化：7 项默认勾选；改动后重开面板恢复上次值（settings 持久化）；进度项勾选时提示文案展示；
- T20 入口链路（详情页/阅读器退出/按 URL 添加三处参数化）：MockBookApi 令 find_shelf_conflicts 命中 → 点加书架弹面板而非直加；选共存/迁移 → resolve 调用参数正确（mode/options）→ 成功 toast + 书架列表刷新；
- T21 未命中直加：find_shelf_conflicts 返回空 → 不弹面板，直接 addBook（回归现有行为）；
- T22 失败提示：resolve 抛错 → 失败 toast（对齐参考版 resolve_failed/toc_failed 文案），面板可重试或关闭。

---

## 6. 未确认事项

1. §3.6 静默替换隐患为**代码推演确认、未实测**（本任务禁止运行构建/测试）；影响面（是否有存量用户数据受损）未确认。
2. 换源 canReName 撞 UNIQUE 约束边缘：推演确认无防护代码，未实测。
3. `source_switch` 的 toc 抓取基建能否独立复用于 resolve FFI：未拆分验证，实施首日需 spike。
4. 新增 `unicode-normalization` crate 依赖是否需走额外审批流程：未确认仓库依赖管理规约细节。
5. 参考版并存场景「order 不复制」与迁移场景「order 复制」的差异是有意设计还是疏忽：源码事实照录（BookMigration.kt:85-117 vs :19-77），设计意图未确认。
6. 我方 `type` 位掩码与参考版完全一致性：NOT_SHELF=1024 已核对一致（book.rs:51），其余位（local 等）未逐位比对，冲突查询只用到 notShelf 位，风险低。
7. 参考版 `authorCompatible` 对作者不做规范化（书名做）：源码事实，我方是否照搬该不对称规则需产品确认（本文按「照搬参考版」设计）。

---

只读调研子代理 ｜ 2026-12-26
