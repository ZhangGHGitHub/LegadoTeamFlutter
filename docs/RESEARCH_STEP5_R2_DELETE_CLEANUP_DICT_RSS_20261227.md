# 步骤 5 第二轮调研：删书数据清理、导入副本删除、字典与 RSS 选项接线

> 日期：2026-12-27 ｜ 性质：只读调研 + 实施方案（未改任何源码，未运行构建/测试）
> 三套代码：我方 `D:\OH-WorkSpace\LegadoTeam\legado`；原版（语义基准）`legado-upstream`；参考版（用户可见行为基准，HapeLee legado-with-MD3）`legado-with-MD3`。两者冲突处分别写明，不自行选择。
> 任务来源：`docs/REFACTORING_NEXT_BATCHES_20261226.md`「实机验收与缺陷修复后新增的事项（2026-12-27）」第 285-287 行（删书两小事）与「步骤 5 的具体内容」第 13 项（第 236 行：字典与 RSS 两处可选接线点，来源「批2a 方案文档的后置可选项」）。
> 第 13 项的「后置可选项」原始出处：`docs/WEBVIEW_CHANNEL_CHECK_20261226.md:176`——`rust/legado-ffi/src/api/dict_api.rs:407`、`rust/legado-fetcher/src/rss/request.rs:265`（「参考版同样经 AnalyzeUrl，但批2a 可先不动」）。批2C 方案文档 `docs/BATCH2C_SEARCH_URL_OPTIONS_PLAN_20261226.md` 是搜索路径的同主题方案（标题即「书源 URL 高级请求设置」），本文将其作为接线先例引用。

---

## 结论摘要

1. **(a) 删书数据清理**：我方删书只删 `books` 一行（`book_repository.rs:140-145`），仅 `chapters` 经外键级联（`schema.rs:330`）。`highlights`（划线高亮，实机已证孤儿行）、`book_memos`（原版删书会删）残留无用数据；`bookmarks`/`book_marks`/`readRecord`/角色卡两基准均**有意保留**，不得清理。原版删书 = 删 memo + 删 books（chapters 级联）+ 阅读记录快照保留；参考版删书 = 删 books + 显式删 chapters，其余全保留。
2. **(b) 导入副本删除**：副本由 `books.bookUrl` 指向（本地书 bookUrl 即文件路径）。「删除源文件」现只对**信任根内**（Documents 根 + temp 根）且过白名单校验的文件生效。三个真实缺口：① VIEW Intent 导入的持久副本落在 `files/external_import/`（信任根外）→ 永远跳过（2.0.522 实机证据）；② 压缩包导入选编码转换时 bookUrl 指向 `archive_import/converted/<名>`，**原解压文件**无记录指向 → 永久孤儿（代码事实，未实机）；③ 无转换的压缩包导入副本在 Documents 根内、**可以正常删除**（2.0.521 实机证据：rar_normal 无告警）。原版/参考版的压缩包导入模型与我方不同：解压到外部缓存临时目录（下次启动自删），书文件另存一份到用户书籍目录，删书时删的是那份持久副本。
3. **(c) 字典与 RSS 接线**：两个接线点即 `dict_api.rs:407`（`fetch_body` 内 `send_text` 调用）与 `rss/request.rs:265`（`fetch_list` 内 `send_raw` 调用）。书源/规则地址尾部的 `,{json}` 高级请求选项（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy）我方 `AnalyzeUrl` **已解析**（`analyze_url.rs:731,1212`），但这两条路径**不消费**；原版与参考版的字典、RSS（列表与正文）都走同一个 `AnalyzeUrl.getStrResponseAwait()`，选项天然生效（含 webView 分支）。批2a/批2C 已把选项消费组件提为 `pub`（`web_book.rs:940,1030,1195,1274`），接线可直接复用搜索路径先例（`search.rs:1320-1400`）。**零 FFI/Dart 改动**。

---

## 一、事项 (a)：删除书籍未清理划线高亮等书相关数据

### 1.1 现状（我方）

**删除入口与调用链**（已确认）：

| 入口 | 位置 | 最终调用 |
|---|---|---|
| 书架管理·批量删除（勾选「删除源文件」） | `flutter_legado/lib/src/screens/bookshelf_screen.dart:652` → `bookshelf_notifier.dart:417-446`（`deleteSelectedBooks`） | Rust `delete_books(urls, delete_original)`（`rust/legado-ffi/src/api/bookshelf.rs:413-466`） |
| 书架管理·单本删除 | `bookshelf_manage_screen.dart:630`（`_confirmDeleteSingle`） | Rust `delete_book(book_url)`（`bookshelf.rs:245-250`） |
| 详情页「移出书架」 | `book_info_screen_builders.part.dart:2380` → `notifier.removeBook`（`bookshelf_notifier.dart:303-320`） | 同上 `delete_book` |
| 阅读器退出时清理未入架临时书 | `reader_screen.dart:1180`（`_removeNotShelfBook`） | 同上 `delete_book` |

- `delete_book`（单本，`bookshelf.rs:245-250`）：仅 `repo.delete_by_url(book_url)`，**不删任何文件、不做任何关联清理**。
- `delete_books`（批量，`bookshelf.rs:413-466`）三阶段：① 短连接查库（:429-436）；② 文件删除（仅 `delete_original=true` 且本地/WebDAV 书，:446-451，细节见第二部分）；③ 单事务逐本 `delete_by_url`（:454-463）。**事务内只有 books 表的删除**。
- `BookRepository::delete_by_url`（`rust/legado-db/src/repository/book_repository.rs:140-145`）：`DELETE FROM books WHERE bookUrl = ?1`，一条语句。

**逐表核实**（数据库 `foreign_keys = ON`，`rust/legado-db/src/connection.rs:37,208-209`；下表「键」指与书关联的列）：

| 表 | 与书关联的键 | 外键 | 删书时现状 | DDL 出处 |
|---|---|---|---|---|
| `chapters` | bookUrl | **FK → books，ON DELETE CASCADE** | **级联删除 ✓** | `schema.rs:311-333`（FK 在 :330） |
| `highlights`（划线高亮记录） | bookUrl（另有 bookName/bookAuthor） | 无 | **残留孤儿行 ✗** | `schema.rs:865-881` |
| `book_memos`（书籍备注） | bookUrl（主键） | 无 | **残留孤儿行 ✗** | `schema.rs:566-572` |
| `bookmarks`（页面导航书签） | 仅 bookName+bookAuthor（**无 bookUrl 列**） | 无 | 不清理（两基准均有意保留，见 1.2） | `schema.rs:451-462` |
| `book_marks`（划线笔记/标注） | bookUrl（创建时源）+ bookName/bookAuthor | 无 | 不清理（参考版有意保留，跨源设计） | `schema.rs:595-609` |
| `readRecord`（阅读记录） | deviceId+bookName+author | 无 | 不清理（有意保留） | `schema.rs:542-558` |
| `book_character_profiles`（角色卡） | bookUrl | 无 | 不清理（参考版删书也不清理） | `schema.rs:638-657` |
| `cached_chapters`（离线缓存正文） | book_url | 无 | 不清理 ✗（原版/参考版删**本地书**时清缓存目录） | `schema.rs:720-735` |
| `chapter_reviews`（段评/本章热评） | book_url | 无 | 不清理（两基准删书也不删，一致） | `schema.rs:738-749` |
| `download_tasks`（下载任务） | book_url | 无 | 不清理（我方独有表，基准无对应） | `schema.rs:843-858` |

**实机证据**（已确认）：`docs/DEVICE_ACCEPTANCE_20261227_2.0.522.md:167`——「高亮记录（highlights 表 1 行）｜删书后残留孤儿行（无级联），按 bookUrl 精确 DELETE｜highlights 表 0 行」。即验收时删书后 highlights 残留，由测试人员手工 DELETE 收尾。`REFACTORING_NEXT_BATCHES_20261226.md:286` 将其登记为缺陷。

**阅读器写 highlights 的链路**（已确认）：划线高亮面板「保存高亮」→ `text_selection_panel.dart:793` `highlightAdd` → FFI → `highlight_api.rs:36` `highlight_add` → `highlights` 表。目录页「标注」Tab 对应 `book_marks` 表（`book_marking_repository.rs`，仅按 id 删除，无按书删除方法）。

**已有但未接入删书链的清理能力**（已确认）：
- `HighlightRepository::delete_by_book(book_url)`（`highlight_repository.rs:95-102`）已存在且有单测（:407-418）；FFI `highlightDeleteByBook` 已暴露到 Dart（`ffi.dart:2859`、`book_api.dart:2031`），但**没有任何删书流程调用它**（Dart 侧仅桥接声明，无 UI 调用点）。
- `BookMemoRepository::delete(book_url)`（`book_memo_repository.rs:69-79`）已存在，仅备份/恢复链路使用（`backup_api.rs`）。
- `CacheBookRepository::delete_by_book(book_url)`（`cache_book_repository.rs:252`）已存在，用于缓存管理/下载链路（`cache_download_api.rs:1172` 等），删书链路未调用。

### 1.2 基准语义

**原版（legado-upstream）**——删书逻辑分布在三处，全部核实：

1. 批量入口 `BookshelfManageViewModel.deleteBook`（`app/src/main/java/io/legado/app/ui/book/manage/BookshelfManageViewModel.kt:97-108`）：
   - 每本先 `it.saveReadRecordSnapshot()`（阅读记录**保留**并落快照，:99）；
   - `appDb.bookDao.delete(*books)`（:100）；
   - 本地书 → `LocalBook.deleteBook(it, deleteOriginal)`（清缓存目录 + 删封面文件 + 可选删源文件，:102-103）；在线书 → 书源回调 `DEL_BOOK_SHELF`（:104-106）。
2. 详情页入口 `BookInfoViewModel.delBook`（`BookInfoViewModel.kt:574-585`）→ `Book.delete()`（`data/entities/Book.kt:481-487`）：清 ReadBook 全局态 → `saveReadRecordSnapshot()` → `appDb.bookDao.delete(this)`；随后同样仅本地书走 `LocalBook.deleteBook`。
3. **DAO 层真正删了什么**（`data/dao/BookDao.kt`）：
   - `delete(vararg book)`（:378-382，`@Transaction`）：逐本 `deleteMemo(it.bookUrl)` + `deleteRows(*book)`；
   - `deleteMemo`（:368-370）：`delete from book_memos where bookUrl = :bookUrl`——**book_memos 会删**；
   - `deleteRows`（:366，Room `@Delete`）：只删 `books` 行；`chapters` 经实体外键级联（`data/entities/BookChapter.kt:31-39`，`onDelete = CASCADE`）；
   - 临时书清理 `deleteNotShelfBook`（:428-431）同样先删 memo（:421-426）。
4. **原版不删的**（已逐一核实 DAO 与全部调用点）：
   - `highlights`：`BookHighlightDao`（`data/dao/BookHighlightDao.kt`）**没有**按 bookUrl 删除的方法（只有按实体 `@Delete`、按 time 等）；全库检索无任何「删书时清 highlights」的调用——**原版删书后 highlights 同样残留孤儿行**（原版自身即如此）；
   - `bookmarks`：`BookmarkDao` 只有 `renameBook`（改名同步）、单条 update/delete，无按书删除；书签按 bookName+bookAuthor 关联（`Bookmark.kt:16-27`，无 bookUrl 列），跨源保留是设计意图；
   - `readRecord`：有意保留（`saveReadRecordSnapshot`，`data/entities/ReadRecord.kt:105-119`，删书前把书行数据抄进记录供「书架删除后仍可展示」）。
5. 单本删除入口的删源文件开关来自设置：`BookshelfManageActivity.kt:504` `viewModel.deleteBook(listOf(book), LocalConfig.deleteBookOriginal)`；批量入口用界面复选框（:433 `checkBox.isChecked`）。

**参考版（legado-with-MD3）**——`domain/usecase/DeleteBooksUseCase.kt`（全文 26 行）：

1. `getDeletableBooks` 查书 → 逐本：本地书 `localBookGateway.deleteBook(bookUrl, deleteOriginal)`（实现 `data/repository/LocalBookRepository.kt:10-13` → `LocalBook.deleteBook`，`model/localBook/LocalBook.kt:486-501`：清缓存目录 + 删封面 + deleteOriginal 时无条件删 bookUrl 文件，`runCatching` 包裹）；在线书 → 回调；
2. `bookRepository.deleteChaptersByBook(bookUrl)`（:22，显式删章，`BookDomainRepositoryImpl.kt:70-72` → `BookChapterDao.delByBook`）；
3. `bookRepository.deleteBooks(...)`（:24，`BookDomainRepositoryImpl.kt:63-68` → `BookDao.delete`，`data/dao/BookDao.kt:817-818`，纯 Room `@Delete`，**无 memo 删除**——参考版没有 book_memos 表，全库检索无 BookMemo）；
4. `chapters` 实体同样带 FK CASCADE（`BookChapter.kt:31-39`），显式删除是双保险；
5. **参考版不删的**：`book_marks`（`BookMarkingDao` 只有按 id 删除；实体注释明确「与 bookmarks 不同，book_marks 认书名+作者跨源关联」，`BookMarkingDao.kt:31-34`）、`bookmarks`（实体带 bookUrl「创建时的源（源指纹）：跳转校验用。bookmarks 仍按书名+作者关联，换源后保留」，`Bookmark.kt:22-25`）、阅读记录、`BookKnowledge` 角色表（`BookKnowledgeDao` 只有按角色/条目删除，删书流程不调用）。参考版**没有** `highlights` 表（只有 HighlightRule/HighlightTagRule 规则表），用户划线笔记即 `book_marks`。

### 1.3 差异逐条（我方 vs 原版 vs 参考版）

| # | 数据 | 我方现状 | 原版 | 参考版 | 判定 |
|---|---|---|---|---|---|
| 1 | chapters | 级联删 ✓ | 级联删 ✓ | 显式删 + 级联 ✓ | 一致 |
| 2 | highlights | 残留 ✗ | **也残留**（无清理代码） | 无此表 | 我方与原版一致的「残留」，但验收期望清理（2.0.522:167），属**严于原版**的修复项 |
| 3 | book_memos | 残留 ✗ | **删**（BookDao.kt:368-370,378-382） | 无此表 | 我方应对齐原版：删书时删 memo |
| 4 | bookmarks | 不清理 | 不清理（跨源保留） | 不清理（跨源保留） | 一致，**不得清理**（且我方表无 bookUrl 列，客观上无法按书清理） |
| 5 | book_marks | 不清理 | 无此表 | 不清理（跨源保留） | 一致，**不得清理** |
| 6 | readRecord | 不清理 | 不清理 + 删前落快照 | 不清理 | 保留一致；我方快照列（lastChapterTitle 等）现仅备份/恢复写入（`read_record_api.rs` 的 upsert 只写 read_time/last_read，:90-127），「删前快照刷新」原版有而我方无——次要差距，登记备查，不属本缺陷 |
| 7 | 角色卡 | 不清理 | 无此表 | 不清理 | 一致，不清理 |
| 8 | cached_chapters | 不清理 ✗ | 本地书删时清缓存**目录**（BookHelp.kt:146-149）；在线书缓存不清 | 同原版结构（LocalBook.deleteBook 清缓存目录） | 我方为 DB 表；是否随删书清理属**决策点**（见 1.4） |
| 9 | chapter_reviews | 不清理 | 不清理（表存在，删书不涉及） | 同原版 | 一致 |
| 10 | 单本删除删源文件 | 单本路径**永不删文件** | 单本按 `LocalConfig.deleteBookOriginal` 设置可删（BookshelfManageActivity.kt:504） | 单本走同一 UseCase，带 deleteOriginal | 现状差异，非本次报告缺陷，登记备查 |

### 1.4 实施方案

**改动文件与函数**：

1. `rust/legado-ffi/src/api/bookshelf.rs`
   - 新增私有 helper（如 `cleanup_book_related_data(conn, book_url) -> LegadoResult<()>`），在**两处**调用：
     - `delete_book`（:245-250）：把裸 `repo.delete_by_url` 包进事务，事务内先清理再删书；
     - `delete_books` 阶段 3 事务（:454-463）：逐本 `delete_by_url` 前先清理。
   - 清理内容（按 1.3 判定）：
     - `highlights`：复用 `HighlightRepository::delete_by_book`（highlight_repository.rs:95）；
     - `book_memos`：复用 `BookMemoRepository::delete`（book_memo_repository.rs:69）；
     - `cached_chapters`（**决策点 A**）：复用 `CacheBookRepository::delete_by_book`（cache_book_repository.rs:252）。建议清理：原版/参考版删本地书都清缓存目录，我方 DB 缓存行不清则是纯垃圾；对在线书属**严于原版**（原版在线书缓存保留），需登记。若裁决保守，可只对本地铁（`is_local_storage_book`）清理。
   - 明确**不清理**：bookmarks、book_marks、readRecord、book_character_profiles、chapter_reviews、download_tasks（理由见 1.3；download_tasks 若有在途任务指向已删书，属另一话题，登记不处理）。
2. 不需要改 `book_repository.rs` 的 `delete_by_url` 本身（保持单表语义，清理由调用方编排，避免影响备份恢复等其它调用点——`delete_by_url` 在 `backup_api.rs`、测试等处另有使用）。

**对外接口（Dart↔Rust）变化**：**无**。`delete_book`/`delete_books` 签名与返回（`DeleteBooksOutcome`/`DeleteBooksResult`）不变；Dart UI 不变（清理失败会随事务回滚整体报既有错误，无需新文案）。`API_CONTRACT.md` 建议在 §2.2 deleteBooks 注记区补一句「删书连带清理 highlights/book_memos（/cached_chapters）」的加法式说明（方法数不变）。

**测试用例**（扩展 `bookshelf.rs` 现有测试组 :1440-1780）：

1. 删书（批量，deleteOriginal 任意）后：highlights 该 bookUrl 行清零、book_memos 该行清零；他书行保留。
2. 决策点 A 若采纳：cached_chapters 该 book_url 行清零。
3. 保留项断言：预置 bookmarks/book_marks/readRecord/book_character_profiles/chapter_reviews 行，删书后全部仍在。
4. 单本 `delete_book` 路径同样断言（当前单本路径连事务都没有，注意并发语义不变）。
5. 清理失败回滚：构造清理 SQL 失败（可用不存在表名注入或 mock），断言 books 行仍在（整体回滚）。
6. 回归：现有 `test_delete_books_*` 系列（:1453-1780）全绿。

### 1.5 风险与不确定点

- **清理 vs 复现的取舍**：按 bookUrl 删 highlights 后，若用户以同一书源重新添加同一本书（bookUrl 相同），旧高亮不会回来。验收期望（2.0.522:167「按 bookUrl 精确 DELETE」）支持清理；但与「书签跨源保留」的 legado 哲学存在口径差——highlights 与 bookmarks 不同，原版就没有跨源保留设计（按 bookUrl 精确归属），清理语义自然。建议按验收期望执行并在契约登记「严于原版」。
- **决策点 A（cached_chapters）**：见上，需主代理/用户裁决清理范围（全部书 vs 仅本地书 vs 不清理）。
- 单本删除路径当前无事务、无文件删除；本方案给单本路径加事务属行为增强，需确认不影响「移出书架」「临时书清理」两个调用点的既有语义（它们只删记录，加清理后语义一致）。
- readRecord「删前快照刷新」缺失（1.3 #6）未在本方案内处理；若后续做阅读记录 UI（第二梯队）需一并考虑。

---

## 二、事项 (b)：勾选「删除源文件」时压缩包导入副本不被删除

### 2.1 现状（我方）

**「导入副本」的识别——书籍记录中指向它的字段是 `books.bookUrl`**（已确认）：本地书导入时 `book.book_url = file_path` 原样存传入路径（`rust/legado-ffi/src/api/book_import.rs:87`），`origin = "loc_book"`（:91）、`book_type = LOCAL(0x1000)`（:100-105）。本地书没有单独的「副本路径」字段——bookUrl 既是书籍标识又是文件路径（iOS 侧可为相对可迁移标识，`db_state.rs:47-68`；Android 为绝对路径）。

**四条导入路径与副本落盘位置**（已确认）：

| 路径 | 副本位置 | bookUrl 指向 | 出处 |
|---|---|---|---|
| ① 应用内「导入」页浏览选择 | **无副本**，原地引用 | 原文件路径（可能在外部存储） | `import_screen.dart:229-245`（直接 `importLocalBook(path)`，无拷贝） |
| ② 压缩包导入（zip/rar/7z） | `<Documents>/archive_import/<文件名>` | 解压产物路径 | `archive_import_dialog.dart:315-322`（解压到 docsDir/archive_import）、:372-418（逐个 `importLocalBook(importPath)`） |
| ②' 压缩包导入 + 编码转换（选非 UTF-8） | 解压产物 `<Documents>/archive_import/<名>` + 转换产物 `<Documents>/archive_import/converted/<名>` | **转换产物路径** | `archive_import_dialog.dart:380-415`（转换后经 `output_path` 导入）；`legado-book/src/encoding.rs:152-157,216-217`（输出到同目录 `converted/` 子目录、保持原名）；**导入成功后原解压文件不清理**（:417-430 无清理代码） |
| ③ VIEW Intent（「用阅读打开」外部文件） | 书籍后缀持久副本：`<filesDir>/external_import/<安全文件名>`；非书籍后缀（json/压缩包）落 `<cacheDir>/external_import/` 用后即删 | 持久副本路径 | 原生 `MainActivity.kt:547-585`（`handleCopyContentUri`：`baseDir = if (persistent) filesDir else cacheDir`，:563-564）；Dart 侧 `deep_link_service.dart:625-645`（书籍后缀 persistent=true）、:508-537（非书籍分支用后删除） |
| ④ WebDAV 导入 | `Directory.systemTemp/legado_remote_books/<hash>/<file>` 临时落盘 | 缓存文件路径 | `bookshelf.rs:286-288` 注释；测试 :1504-1530 |

Android 目录关系（已确认）：DB 固定 `<getApplicationDocumentsDirectory()>/legado.db`（`rust_api.dart:396-402`），即「Documents 根」= Dart 的应用文档目录（实机为 `<data>/app_flutter`，证据：2.0.526 验收书书 bookUrl=`…/app_flutter/archive_import/rar_normal.txt`，`DEVICE_ACCEPTANCE_20261227_2.0.526.md` §3.1）；`filesDir`（`<data>/files`）是其**兄弟目录**，不在 Documents 根内。Rust 侧 `documents_root()` = DB 文件父目录（`db_state.rs:78-84`）。

**「删除源文件」的现行条件**（已确认，`bookshelf.rs`）：

- 准入：`is_local_storage_book(book)`（:270-278，origin=loc_book/webDav 或 type 本地位）；
- 校验 `validate_local_file_path`（:322-372）：空值/含 `://` 拒绝；相对标识拒 `..`；`symlink_metadata` 拒绝符号链接与不存在；`canonicalize` 后必须落在 `trusted_file_roots()`（:292-301）= **Documents 根（DB 父目录）+ `std::env::temp_dir()`** 之一内；必须是普通文件；扩展名在 `DELETABLE_LOCAL_FILE_EXTS` 白名单（:257-263，txt/epub/mobi/…/zip/音视频）；
- 失败语义：返回中文提示收入 `warnings`，**不阻断**记录删除（:374-389、:446-451）。

**三种副本场景的实际删除结果**：

| 场景 | 结果 | 证据 |
|---|---|---|
| 压缩包导入（无转换、导入成功）：副本在 `<Documents>/archive_import/`，根内 + 白名单内 | **能删 ✓** | 代码链路 + 2.0.521 实机：三本书勾选删除，仅《qa_dup_book_a》《qa_regression_book》告警「源文件不在应用目录已跳过」，压缩包导入的 rar_normal **无告警**（其文件被应用删除）——`DEVICE_ACCEPTANCE_20261226_2.0.521.md:210` |
| 压缩包导入 + 编码转换：bookUrl=`archive_import/converted/<名>` 可删；**原解压文件 `archive_import/<名>` 无任何记录指向，永不删** | **残留 ✗** | 代码事实（`archive_import_dialog.dart:417-430` 导入成功后不清理原解压文件；删除逻辑只认 bookUrl）。**未实机**——历次验收均用默认 UTF-8，未走转换分支 |
| VIEW Intent 导入：副本在 `<filesDir>/external_import/`，**信任根外** → 「原文件不在应用 Documents/Cache 目录内，已跳过文件删除」 | **残留 ✗（实机已证）** | `DEVICE_ACCEPTANCE_20261227_2.0.522.md:170`（qa522_book 删书时提示后 run-as 手删）、:174（上一批次遗留的 qa_dup_book_a.txt、qa_regression_book.txt 两个孤儿副本仍在 external_import/）、:86（该类书 bookUrl=external_import 路径） |
| 压缩包导入失败项：解压文件**有意保留**供「导入」页重试 | 设计如此，非缺陷 | `archive_import_dialog.dart:270-272`（注释）、:3519-3520（提示文案「解压文件保留在应用文档/archive_import 目录，可重试」）；2.0.526 验收残留登记 `DEVICE_ACCEPTANCE_20261227_2.0.526.md:93,154`（清理阶段手工删） |

> 对缺陷表述的校正（重要）：`REFACTORING_NEXT_BATCHES_20261226.md:287` 写「通过压缩包导入的书籍副本（导入时解压到应用私有目录的文本文件）不会被删除」。按代码与实机证据，**无转换的压缩包导入副本其实能删**（2.0.521 实证）；真正删不掉的是 ③ 的 `files/external_import/` 持久副本（实机实证，但它是 VIEW Intent 拷贝而非「解压」）与 ②' 转换场景的原解压文件（代码实证，未实机）。缺陷表述可能把两者合并了。**哪个是用户实际遇到的场景未确认**——建议实施前用「压缩包导入 + 编码转换」与「用阅读打开 txt」两条路径各复现一次。

### 2.2 基准语义

**原版（legado-upstream）**——压缩包导入模型与我方根本不同（已确认）：

1. `LocalBook.importArchiveFile`（`model/localBook/LocalBook.kt:388-408`）：`ArchiveUtils.deCompress` 把压缩包解压到 **`TEMP_PATH` = 外部缓存目录 `externalCache/ArchiveTemp`**，注释「临时目录 下次启动自动删除」（`utils/ArchiveUtils.kt:16-19`）；
2. 每个解压文件经 `saveBookFile(FileInputStream(it), …)` **另存一份到用户书籍目录**（`defaultBookTreeUri`，SAF 树，`LocalBook.kt:539-560+`），书行 bookUrl = 该持久副本的 URI；
3. 书行打标：`origin = "loc_book::<压缩包名>"` + `addType(BookType.archive)`，注释「以便解压文件被删后再解压」（:403-405）——书文件丢失时可从原压缩包重解压；
4. 删书 + deleteOriginal → `LocalBook.deleteBook`（:530-538）：`BookHelp.clearCache(book)`（清下载缓存目录，`help/book/BookHelp.kt:146-149`）+ 删 coverUrl 文件 + `FileDoc.fromUri(book.getLocalUri(), false).delete()` **删除 bookUrl 指向的持久副本**（受 SAF 授权约束；`getLocalUri` 见 `help/book/BookExtensions.kt:117-140+`，URI 失效时会尝试默认书目录/导入目录寻址）。**没有目录信任边界的概念**——bookUrl 指哪删哪。
5. 即：原版的「导入副本」= 用户书籍目录里的那份持久文件，删书必删它；解压临时文件在外部缓存、下次启动自删，不构成残留。

**参考版（legado-with-MD3）**——同原版结构（已确认）：

1. `importArchiveFile`（`model/localBook/LocalBook.kt:378-399`）与原版一致：解压到 `TEMP_PATH` → `saveBookFile` 另存用户书籍目录 → 打标 `origin`/`BookType.archive`；
2. 删书走 `DeleteBooksUseCase` → `LocalBookRepository.deleteBook`（:10-13）→ `LocalBook.deleteBook`（:486-501）：清缓存 + 删封面 + deleteOriginal 时 `bookUrl.isContentScheme()` 则 `DocumentFile.delete()`，否则 `FileUtils.delete(book.bookUrl)`——同样无信任边界、bookUrl 指哪删哪；
3. 书文件丢失时的重解压兜底：`getBookInputStream`（:99-103，按 origin 里的压缩包名重解压）。

**普通方式导入的本地文本文件在基准里的处理**：原版/参考版经 SAF 选文件导入时**原地引用**（bookUrl = 用户所选文件的 URI，不拷贝）；删书勾选 deleteOriginal 时直接删该 URI 文件（用户已授权）。我方对应路径 ①（应用内导入页）也是原地引用，但删除受信任根限制——外部存储（如 `/sdcard/Download`）的文件会被跳过并提示（2.0.521:210 实机即此行为），这是批35b P2-1 有登记的**有意偏离**（信任边界，`API_CONTRACT.md` 批35b 条目：「根外/越界一律返回中文提示且不删文件、不阻断记录删除」）。

### 2.3 差异逐条

| # | 项 | 我方 | 原版/参考版 |
|---|---|---|---|
| 1 | 压缩包解压位置 | `<Documents>/archive_import/`（持久，bookUrl 直接指向解压产物） | 外部缓存 `ArchiveTemp`（临时，下次启动自删）；书文件另存用户书籍目录 |
| 2 | 删书删源文件的边界 | 信任根（Documents 根 + temp 根）+ 扩展名白名单 + 普通文件 + 非符号链接 | 无边界，bookUrl 指哪删哪（SAF/文件权限兜底） |
| 3 | VIEW Intent 导入副本 | 拷到 `<filesDir>/external_import/`（信任根外）→ 删书必跳过 → 孤儿累积 | 无此机制（SAF 原地引用；「用阅读打开」走 FileAssociation → importFile 原地） |
| 4 | 编码转换产物 | 转换产物被导入（bookUrl 指向它），**原解压文件成孤儿** | 无编码转换分支（解压即另存，临时目录自删） |
| 5 | 导入失败残留 | 有意保留供重试（提示文案告知） | 临时目录下次启动自删，无重试语义 |
| 6 | 书文件丢失兜底 | 无（archive 类型未打标，origin 无压缩包名） | `BookType.archive` + origin 带压缩包名，可重解压 |

### 2.4 实施方案

**删除条件应当是什么**（按任务要求明确）：仅当 ① 该书是本地/WebDAV 书（`is_local_storage_book`）、② 用户勾选了「删除源文件」（`delete_original=true`）、③ 目标文件通过既有安全校验（信任根/白名单/普通文件/非符号链接）时，才删除「这本书的记录所指向的副本及其同源导入产物」。不得扩大为「按文件名猜测删除」。

**改动要点**（两个独立缺口，可分别裁决）：

**缺口 ①（external_import 副本删不掉）**——三选一：

- **方案 A（推荐）：Dart 初始化时把 `<filesDir>/external_import` 作为附加信任根传给 Rust**。先例：TTS/JS/图片/音频缓存目录都是 Dart 初始化时传给 Rust（`rust_api.dart:79-93`、:241-243）。Rust 侧 `trusted_file_roots()`（bookshelf.rs:292-301）增加该可选根（全局态，未设置时行为不变）。优点：新旧书都能删、边界仍然收窄到导入副本目录（`filesDir/nav_icons` 等其它内容不受影响）；缺点：**新增一个 FFI 初始化方法**（加法式）。
- 方案 B：原生持久拷贝改落 `<Documents>/external_import/`（`MainActivity.kt:563` 的 `filesDir` 改为应用文档目录）。新书天然在根内、零 FFI 变化；但**存量书**（bookUrl 仍指旧 `files/` 路径）删书时依旧跳过，孤儿继续累积，除非再做一次性迁移/兼容根。
- 方案 C：A+B 组合（新拷贝进 Documents + 附加根兜底存量）。最彻底，改动面最大。
- 不建议：把整个 `filesDir` 设为信任根（会放行 nav_icons 等无关目录，边界过宽）。

**缺口 ②（转换场景的原解压文件孤儿）**——建议放在删书链处理（与任务给出的条件口径一致）：

- `delete_local_book_file`（bookshelf.rs:381-389）成功删除 bookUrl 文件后（或删除前），若该路径形如 `<根>/archive_import/converted/<名>`，则计算同源原解压文件 `<根>/archive_import/<名>`：
  - 仅当 `delete_original=true`（调用方已保证）；
  - **先查库确认没有其它书籍记录的 bookUrl 等于该原文件路径**（`BookRepository::find_by_url`，防止用户同时把原文件当另一本书导入时误删）；
  - 存在且通过同一套 `validate_local_file_path` 校验 → 一并删除；失败只收集中文提示入 `warnings`，不阻断。
- 可选补充（不必须）：`archive_import_dialog.dart` 在转换产物导入成功后即删原解压文件（从源头杜绝孤儿）；但这改变「失败保留重试」语义的边界（转换成功但入库失败时原文件已删，重试只能重解压），**建议只做删书链方案**，保留导入链现状。
- 存量已孤儿化的原解压文件（书已删、转换产物已删、原文件还在）无法由删书链补救——是否做一次性清理属另一决策，登记不展开。

**对外接口（Dart↔Rust）变化**：

- 缺口 ① 方案 A：**新增 FFI 方法**（如 `setImportCopyRoot(path: String)` 或并入现有初始化序列），`frb_generated` 再生成，Dart 初始化接线一处；契约需登记（加法式）。方案 B/C 则无 FFI 变化（B 改原生 Kotlin）。
- 缺口 ②：**无接口变化**（纯 Rust 内部逻辑 + 复用既有 `warnings` 通道）。
- `delete_books` 返回结构 `DeleteBooksOutcome{deleted, missing, warnings}` 不变。

**测试用例**：

1. 构造 `<temp>/archive_import/foo.txt` + `<temp>/archive_import/converted/foo.txt`，书 bookUrl=转换产物：`delete_books([url], true)` → 两文件均消失、记录删除；`delete_original=false` → 两文件均保留。
2. 同场景但另有一本书 bookUrl=原解压文件：删转换书 → 原文件保留（占用检查生效）。
3. external_import 根（方案 A）：设置附加根后，bookUrl=`<根>/external_import/foo.txt` 的书可删文件；未设置附加根时行为同现状（跳过 + 中文提示）。
4. 安全回归：附加根内的符号链接/目录/白名单外扩展名仍拒绝（复用现有 :1676-1780 系列用例模式）。
5. 现有 `test_delete_books_*` 全量回归。
6. 实机补验（建议）：「压缩包导入 + 选 GBK 转换」与「用阅读打开 txt」两路径各导一本，删书勾选后 `run-as` 核验目录终态——同时确证 2.1 中标注「未实机」的缺口 ② 是否为用户实际所遇。

### 2.5 风险与不确定点

- 缺陷表述与实机证据存在口径差（见 2.1 校正段）：**用户实际遇到的到底是哪个场景未确认**，实施前建议先复现。
- 方案 A 的附加根是全局可变状态，需考虑 Web 服务/多入口并发初始化时序（与现有缓存目录初始化同模式，风险低）。
- 缺口 ② 的「同源原文件」推断依赖路径约定（`converted/` 子目录 + 同名）；若用户手工挪动文件，推断失效——失效时静默跳过即可（提示可选）。
- 存量孤儿（已删书的 external_import/converted 原文件）不在本方案范围。
- 原版/参考版无信任边界模型，我方边界是有意偏离（批35b 已登记）；本方案在边界内开口子（附加根 + 同源文件），不改变边界原则。

---

## 三、事项 (c)：字典与 RSS 两处可选接线点

### 3.1 「后置可选项」指什么（已确认）

`docs/WEBVIEW_CHANNEL_CHECK_20261226.md:171-176`（批2a 核查文档 §3.2「建议接线点」）列出的接线点中，主体是书源抓取/搜索路径，末行：

> 后置可选项：`rust/legado-ffi/src/api/dict_api.rs:407`、`rust/legado-fetcher/src/rss/request.rs:265`（参考版同样经 `AnalyzeUrl`，但批2a 可先不动）

结合批2C 方案（`BATCH2C_SEARCH_URL_OPTIONS_PLAN_20261226.md` 标题与 §一）确认语义：**「书源地址设置高级请求选项」= 写在地址规则尾部的 `,{json}` 选项**（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy 等），由 `AnalyzeUrl` 构造时解析（我方 `legado-parser/src/analyze_url.rs:731` `extract_config`、:1212 `apply_option`；`AnalyzeUrl::new`/`parse`/`parse_with_js` 三条构造路径都会解析）。批2a 已让书源详情/目录/正文路径消费这些选项，批2C 已让搜索路径消费（先例见下）；**字典查询与 RSS 请求这两条路径还没接线**——选项被解析进 `AnalyzeUrl` 对象但发送时被忽略。任务描述中的推测（「在字典和 RSS 源这两类请求中还没有接入」）**成立**；精确说，字典规则地址与 RSS 源地址（分类地址/正文地址）尾部都可以写这些选项。

### 3.2 现状（我方）

**字典路径**（已确认）：

- 入口 `dict_lookup`（`rust/legado-ffi/src/api/dict_api.rs:89-123`，同步 FFI，`ffi.rs:1389-1390`）→ 逐条启用规则 `search_dict_rule`（:318-341）：`build_request`（:353-369，`AnalyzeUrl::parse_with_js`/`parse`，**选项已解析**）→ `crate::runtime::block_on(timeout(15s, fetch_body(...)))`（:326-338，`DICT_RULE_TIMEOUT_SECS = 15`，:66）。
- **接线点即 `fetch_body`（:385-417）内的 `send_text` 调用（:407）**：`legado_fetcher::analyze_request::send_text(&client, analyze_url, headers)`——纯 HTTP 文本请求（reqwest 文本语义），**不消费** webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy 六选项（`analyze_request.rs:212-240` 只处理 method/timeout/followRedirects/retry/data-uri）。
- `fetch_body` 是 `pub(crate)` 共享链路，另两个消费方：封面规则搜索 `cover_api.rs:215`、TXT 目录规则测试 `txt_toc_rule_api.rs:313`；`fetch_url_body`（:252-266，导入动作取体）也走它。

**RSS 路径**（已确认）：

- 列表：`rss/mod.rs:131-152`（`build_list_analyze_url` → `fetch_list`）；正文：`rss/content.rs:274`（同样 `request::fetch_list`）。同步 FFI 入口（`ffi.rs:1118-1122,1175-1186`）经 `api/rss.rs:357,719` 的 `runtime::block_on` 驱动 async。
- **接线点即 `fetch_list`（`rust/legado-fetcher/src/rss/request.rs:242-286`）内的 `send_raw` 调用（:265）**。已消费：`analyze_url.proxy()` → 派生代理客户端（:253-260）、合并头时剔除 proxy 伪头（`merge_request_headers`，:296-311）、源级限流（:263）、四级解码（:275-279）、非 2xx 报错（:267-272，较原版更严格的已登记差异 :226-231）。**不消费**：webView/webJs/webViewDelayTime/bodyJs/dnsIp。
- 注意：RSS 的 proxy 消费与搜索/书源路径的 `take_proxy_option` 口径略不同——`take_proxy_option`（web_book.rs:940-956）是「URL 选项 proxy 优先、源 header 的 proxy 键次之」；RSS 现只认 URL 选项 proxy，源 header 的 proxy 键仅被剔除不被消费（RssSource 是否有 header 字段未深查，**未确认**）。

**可复用组件**（批2a/批2C 已提为 `pub`，已确认）：`web_book.rs` 的 `take_proxy_option`（:940）、`WebViewFetchResult`（:983）、`webview_fetch`（:1030，等待超时已参数化 + 取消守卫）、`send_http_raw_with_client`（:1195，消费 proxy/dnsIp/retry/followRedirects，内含 data URI 守卫）、`apply_body_js_option`（:1274）/`apply_body_js_option_with`（:1284）。搜索路径接线先例：`search.rs:1320-1321`（take_proxy_option + strip）、:1346-1400（`use_web_view() && response_type().is_none() && !is_data_uri()` → `webview_fetch`，否则 `send_http_raw_with_client` + 解码后 `apply_body_js_option_with`）。

### 3.3 基准语义

**原版（legado-upstream）**——字典与 RSS 与书源抓取走**同一个** `AnalyzeUrl.getStrResponseAwait()`，选项天然生效（已确认）：

- 选项解析：`AnalyzeUrl.kt:258-298`——构造时从 ruleUrl 尾部截取 `,{json}` 反序列化为 `UrlOption`（webView/webJs/dnsIp/proxy/webViewDelayTime/bodyJs/type/retry/timeout/followRedirects/charset/header 等），写入实例字段。
- 字典：`DictRule.search`（`data/entities/DictRule.kt:40-49`）——`AnalyzeUrl(urlRule, key = word)`（**不传 source**）→ `getStrResponseAwait()`。
- RSS 列表：`Rss.getArticlesAwait`（`model/rss/Rss.kt:39-56`）——`AnalyzeUrl(sortUrl, page, key, baseUrl = sourceUrl, source = rssSource, …)` → `getStrResponseAwait()`；RSS 正文：`getContentResponse`（:170-190）——`AnalyzeUrl(url, baseUrl = article.origin, source = rssSource, …)` → 同一路径。
- 消费点：`getStrResponseAwait`（:454-470）→ `executeStrRequest`（:472-530+）：`type != null` 先走 hex 短路（:461-463 之前）；`this.useWebView && useWebView` → **BackstageWebView 分支**（:482-517：POST 先 HTTP 取响应体再载入 WebView，GET 直接载入；`javaScript = webJs ?: jsStr`、`delayTime = webViewDelayTime`）；否则普通 OkHttp（`getClient()` 内消费 dnsIp/proxy，:639-652）；bodyJs 在响应处理后应用（批2C 文档引 `AnalyzeUrl.kt:548-551`：webView=true 或 type 非空时不执行）。
- 封面规则（`fetch_body` 的共享消费方）：`BookCover.searchCover`（`model/BookCover.kt:244-256`）同样 `AnalyzeUrl(config.searchUrl, book.name, source = config)` → `getStrResponseAwait()`——选项同样生效。

**参考版（legado-with-MD3）**——结构相同，行号略移（已确认）：

- 选项解析：`AnalyzeUrl.kt:245-280`；`getStrResponseAwait`（:433-448）→ `executeStrRequest`（:451-500+）：`useWebView` 分支 :461-491（POST 分支**没有**原版的 `shouldReturnRedirectBeforeWebView` 提前返回检查，其余同原版）；dnsIp 消费 :624-645。
- 字典：`DictRule.kt:40-48`（与原版同构，不传 source）。
- RSS：`Rss.kt:33-81`（列表，`source = rssSource`）、`getContentAwait`（:99-110+，正文）。
- 即 WEBVIEW_CHANNEL_CHECK 文档「参考版同样经 AnalyzeUrl」的说法**核实成立**：参考版的字典与 RSS 请求同样经过带选项消费的 `AnalyzeUrl`，规则尾部写了 `,{"webView":true}` 就会走 BackstageWebView。

### 3.4 差异逐条

| # | 项 | 我方 | 原版/参考版 |
|---|---|---|---|
| 1 | 字典规则地址尾部选项 | 解析但**不消费**（send_text 纯 HTTP） | 解析且消费（同一 getStrResponseAwait，含 webView 分支） |
| 2 | RSS 分类/正文地址尾部选项 | 解析但**不消费**（send_raw；仅 proxy 经派生客户端部分消费） | 解析且消费（同上） |
| 3 | dnsIp/bodyJs/webViewDelayTime | 两路径均不消费 | 均消费 |
| 4 | 封面规则搜索（共享 fetch_body） | 不消费 | 消费（BookCover 同路径） |
| 5 | 字典单规则超时 | 15s 硬上限包裹整个取体（dict_api.rs:66,326-338） | 无此外层包裹；BackstageWebView 等待 60s（BackstageWebView.kt:74） |
| 6 | RSS 非 2xx | 报错（已登记差异，request.rs:226-231） | 不校验状态码直接解析（Rss.kt:59+） |
| 7 | 无 WebView 订阅者（桌面/服务端）时 | ——（未接线，无此场景） | 原版/参考版在 Android 恒有 WebView；桌面不在其范围 |

### 3.5 实施方案

**改动文件与函数**（复用批2C 先例，分支次序对齐 `fetch_page`/`search_single_source`：data URI 与 `type` 优先于 webView）：

1. **字典**：`rust/legado-ffi/src/api/dict_api.rs` 的 `fetch_body`（:385-417）
   - 头组装后（`compose_fetch_headers`，:423-437）补 `take_proxy_option` + `strip_proxy_header`（现只 strip 不 take——`compose_fetch_headers` 未消费 proxy 键）；
   - 分支：`use_web_view() && response_type().is_none() && !is_data_uri()` → `web_book::webview_fetch`（等待超时取值见决策点 B）；否则普通分支——**决策点 C**：(i) 最小改动保留 `send_text`（仅新增 webView 分支与 proxy/dnsIp 消费需另行处理），或 (ii) 对齐批2C 改 `send_http_raw_with_client` + `decode_web_response` 四级解码 + `apply_body_js_option_with`（顺带修复字典页 GBK meta 编码乱码隐患，但属行为变化需登记）。推荐 (ii)，与搜索/书源路径同构。
   - WebView 结果已是解码后字符串，跳过 `decode_web_response`（web_book.rs:1024-1026 注释口径）。
   - 影响面：`fetch_body` 的三个消费方（字典、封面规则、TXT 目录规则测试）一并获得选项消费——封面与原版对齐（3.3 #4），TXT 目录规则测试为我方自有功能，选项生效属无害增强。
2. **RSS**：`rust/legado-fetcher/src/rss/request.rs` 的 `fetch_list`（:242-286）
   - 同样补 `take_proxy_option` 口径（升级现 :253-260 的仅-URL-选项 proxy 消费）；
   - 分支同上 → `webview_fetch` / `send_http_raw_with_client`；
   - 现有四级解码（:275-279）保留在普通分支；webView 分支跳过解码；`apply_body_js_option_with` 加在解码后；
   - 非 2xx 报错语义（:267-272）在普通分支保留（已登记差异不动）；webView 分支沿用 `webview_fetch` 内部语义（POST 预检非 2xx 报错）。
   - 列表与正文（content.rs:274）共用 `fetch_list`，一处接线两处生效。
3. **执行模型注意**：两路径都在同步 FFI 经 `runtime::block_on` 驱动（dict_api.rs:326；api/rss.rs:357,719）。`webview_fetch` 的等待在 `spawn_blocking` 线程（Condvar），block_on 线程驱动 runtime 等待 JoinHandle，Dart 经 FRB 回投结果——无死锁理论问题，但阻塞池（64 线程）共享，字典多规则连续 WebView 查询会逐个占用（每规则一次），RSS 批量刷新多源时同理。**等待超时取值（决策点 B）**：原版字典无外层超时、WebView 等 60s；我方字典有 15s 硬包裹——若不改包裹，webView 规则的有效等待 ≤15s（超时由 `tokio::time::timeout` 截断，取消守卫会立即释放通道，不会泄漏）；建议webView 分支把该包裹放宽到 `DEFAULT_WEBVIEW_TIMEOUT`（60s，与书源路径一致）或至少登记「字典 WebView 等待上限 15s」偏差。RSS 无外层包裹，直接用 60s。
4. **降级语义**：沿用 2026-12-26 用户裁决——无订阅者/`[ERROR]`/超时 → 明确错误、不静默回退（web_book.rs:1003-1007,1064-1073）。字典侧该错误被 `dict_lookup` 的逐规则 catch 吞掉仅记日志（dict_api.rs:113-117）——无 WebView 环境下带 webView 选项的字典规则将静默无释义，需在契约/日志口径登记；RSS 侧错误上抛到刷新 UI 提示。

**对外接口（Dart↔Rust）变化**：**无**。全部为 Rust 内部接线；无 FFI 签名变化、无 Dart/Android 改动、无数据结构变化。契约建议：`API_CONTRACT.md` §2.3 注记区补一句「URL 选项消费范围扩至字典/封面/TXT 目录规则测试/RSS 列表与正文」（加法式说明）。

**测试用例**：

1. 字典规则 urlRule 尾部 `,{"webView":true}`：有订阅者（测试通道）→ 走 webview_fetch（断言通道收到请求、返回体跳过二次解码）；无订阅者 → 规则跳过仅日志（dict_lookup 不报错）。
2. 字典规则 `,{"type":"hex"}` / data URI：优先级在 webView 之前（对齐 fetch_page 分支次序）。
3. 字典规则 `,{"dnsIp":…}`/`,{"proxy":…}`/`bodyJs`：普通分支消费断言（仿 search.rs:2382-2455 回归测试模式）。
4. RSS 分类地址/正文地址同 1-3 组合；`fetch_list` 的非 2xx 报错语义在普通分支不变。
5. 无选项规则回归：现有字典/RSS 测试全绿（默认路径字节级不变——若采纳决策点 C(ii)，需新增编码解码行为变化的对照测试）。
6. 决策点 B 若选「放宽字典超时」：15s 截断用例改为 60s 口径 + 取消守卫释放断言。

### 3.6 风险与不确定点

- **决策点 B（字典 WebView 等待预算）**与**决策点 C（字典普通分支是否顺带切四级解码）**需主代理/用户定夺；C(ii) 会改变字典页现有编码行为（修乱码 vs 引入变化），建议单独登记。
- 桌面无 WebView 平台：带选项的字典规则从「静默普通 HTTP 成功」变为「静默跳过（日志）」、RSS 从「普通 HTTP 成功」变为「明确报错」——用户可见变化，须入 CHANGELOG（与批2C 搜索路径同一裁决口径）。
- RSS 源是否有 header 字段、其 proxy 键口径（3.2 末段）未深查，接线时以 `take_proxy_option` 统一口径即可覆盖。
- 实机验证需要构造带 `,{"webView":…}` 选项的测试字典规则与 RSS 源（现有 11 个 QA 书源不含字典/RSS 选项样本）——测试素材需准备。
- 字典多规则串行 + 每规则一次 WebView 等待，最坏耗时上升（原版同构，风险接受）。

---

## 四、三项对外接口影响汇总

| 项 | Dart↔Rust 接口 | Dart/Android 改动 | 契约文档 |
|---|---|---|---|
| (a) 删书清理 | **无**（签名与返回结构不变） | 无 | §2.2 deleteBooks 注记加一句 |
| (b) 副本删除 | 缺口①方案 A：**新增一个 FFI 初始化方法**（加法式）；缺口②：无 | 方案 A 需 Dart 初始化接线一处；方案 B 改原生 Kotlin 一行 | 批35b 信任根注记补附加根说明 |
| (c) 字典/RSS 接线 | **无** | 无 | §2.3 注记补消费范围 |

## 五、未确认事项清单

1. (b) 用户实际遇到的残留场景（external_import 孤儿 vs 转换原文件孤儿 vs 两者）——代码与实机证据指向①③两类，缺陷表述合并含糊；建议实施前按 2.4 测试用例 6 复现确认。
2. (b) 缺口②（转换原文件孤儿）为代码级事实，**未经实机验证**（历次验收未走编码转换分支）。
3. (c) RssSource 是否存在 header 字段及其 proxy 键语义，未深查。
4. (a) readRecord 快照列（lastChapterTitle 等）除备份/恢复外是否有其它写入方，仅检索了 FFI api 目录与 Dart reader 目录，未全库穷尽。
5. 我方 `bookmarks` 表无 bookUrl「源指纹」列（参考版 Bookmark.kt:22-25 有），属既有 schema 差异，与本次清理无关，仅登记。

---

编写者：调研子代理 ｜ 2026-12-27