# 调研结论：用户手动修改书名后是否会被后台刷新改回（2026-12-27）

调查范围：我方（Rust+Flutter，2.0.524）、Android 原版（legado-upstream）、参考版（legado-with-MD3）。现象来源：`docs/DEVICE_ACCEPTANCE_20261227_2.0.524.md` §7.2（D-8 观察项）。路径均相对各仓库根目录。

## 结论摘要

1. **我方：会被覆盖（与原版不一致）。** 改书名保存后详情页 `_reload()` 触发 U7 后台刷新书籍信息，`mergeWebInfo(refresh: true)` 用书源解析出的书名**无条件覆盖**本地书名/作者并整行写回 DB。书源规则 `canReName` 门控在 Rust 侧有实现，但详情刷新路径不传既有书名/作者（传空串），门控恒放行；Dart 合并层也完全不看该规则。
2. **原版/参考版：默认不会覆盖。** 书名/作者被书源值覆盖需要双条件：调用方 `canReName=true` **且** 书源显式配置了 `ruleBookInfo.canReName` 规则（只查非空，不求值）。在架书（tocUrl 非空）打开详情页**根本不刷新书籍信息**；手动刷新/下拉刷新/阅读器/书架自动更新等路径全部传 `canReName=false`。编辑保存后原版只重读 DB 上屏，不触发任何刷新。
3. 简介/封面在两个 Kotlin 版中基础字段总被刷新覆盖，但用户编辑值存入 `customIntro`/`customCoverUrl`，展示层优先自定义字段，故用户修改不丢。我方同样有 custom 字段保护，**简介/封面无同类丢失问题**；有同类问题的是**书名和作者**。
4. 建议：在 Dart `mergeWebInfo` 的 refresh=true 分支对 name/author 加与原版一致的门控（书源规则 canReName 非空或本地值为空才覆盖），改动最小、不伤 U7 既有意图。

---

## 一、我方的实现

### 1.1 修改书名保存时做了什么

`flutter_legado/lib/src/screens/edit_book_info_screen.dart`
- `_save()`（L231-300）：书名/作者直接写入 Book（L248-253 `copyWith(name, author, customCoverUrl, customIntro)`）；封面/简介与原始值不同才写 `customCoverUrl`/`customIntro`（L243-246，对齐原版）。
- 改名时先登记隐私别名（L260-267），再 `api.updateBook(updated)` 整行写库（L269-270 → Rust `rust/legado-ffi/src/api/bookshelf.rs:202-211` `update_book`），随后刷新书架通知器（L276），`Navigator.pop(context, true)`（L292）。
- **没有设置任何「禁止改名/已手动改名」标记**。我方 Book 模型（`flutter_legado/lib/src/models/book.dart`、`rust/legado-core/src/models/book.rs`）中也不存在书籍级改名字段（grep rename/canReName 无命中）。

### 1.2 详情页打开/保存后的后台刷新链路

- 编辑入口：详情页顶栏编辑图标仅在架书显示，保存返回 true 后 `_reload()`（`flutter_legado/lib/src/screens/book_info_screen.dart:355-375`，关键 L373-374）。
- `_reload()` → `_loadData()`（`flutter_legado/lib/src/screens/book_info_screen_load.part.dart:20-28, 89+`）。在架书章节已缓存 → 命中 **U7 分支**（L349-393，条件 L349-352：`chapters.isNotEmpty && _isOnlineBook && source != null`）：
  1. `api.webbookInfo(sourceJson, bookFetchUrl(b))`（L367-370）→ Rust FFI `webbook_info`（`rust/legado-ffi/src/api/web_book.rs:140-147`）→ `rust/legado-fetcher/src/web_book.rs:5443-5453`：`get_book_info_with_existing_and_vars(source, book_url, true, "", "", &variables)` —— **can_re_name=true 且 existing_name/existing_author 传空串**（L5451；同文件 L2235/2279/2375/5358 及 `rust/legado-ffi/src/api/search.rs:1533-1540,1616-1623` 同样传 `true,"",""`）。
  2. Rust 门控（`web_book.rs:1976-2002`）：`m_can_re_name = can_re_name && 规则canReName非空`；书名放行条件 `!parsed_name.is_empty() && (m_can_re_name || existing_name.is_empty())`（L1987-1991）。**existing_name 恒为空 → 门控恒放行**，返回值 name 必为书源解析值（JS 书源路径同：L5471-5483 以空名 Book + `true` 调 orchestrator）。
  3. `mergeWebInfo(b, infoJson, refresh: true)`（L372 → `flutter_legado/lib/src/utils/book_open_utils.dart:530-606`）：refresh 分支 **`name: freshName` 无条件覆盖（L563）**、`author: freshAuthor ?? book.author`（L564）；cover/intro/tocUrl/wordCount/latestChapterTitle/kind 亦非空即覆盖（L556-562）。仅当刷新 name 缺失才整体跳过（L539-540）。
  4. 在架书回写 DB：`_recordRenameAlias` + `api.updateBook(b)`（L375-383）——**旧书名由此写回**；回写后不通知书架，造成书架 UI（新名）与 DB（旧名）短暂不一致、重启后恢复旧名（与验收 §7.2 实证一致）。
- 其他 `_reload()` 触发点同样落入 U7 覆盖：下拉刷新（`book_info_screen_builders.part.dart:440`）、菜单「刷新」（L565-571 → `_refreshToc` L2214-2240，在架书末尾 L2235 `_reload()`）、桥接信号（`load.part.dart:11-17`）、换封面等（builders L2145 等）。
- 首屏补全分支用 `mergeWebInfo` 默认 refresh=false（`load.part.dart:279,296`），该分支非空书名/作者保留不覆盖（`book_open_utils.dart:599-600`），**无此问题**。
- 快速命中的原因：Rust 侧 45s TTL 的 `PageBodyCache`（`rust/legado-fetcher/src/web_book.rs:161-171`）复用了刚拉过的详情页 HTML（验收报告已引）。

### 1.3 「是否允许改名」开关在我方的情况

- 该开关是**书源级规则** `ruleBookInfo.canReName`，不是书籍级字段：
  - Rust 定义：`rust/legado-core/src/models/rule/book_info_rule.rs:26-27`（`can_re_name: Option<String>`，serde rename `canReName`，默认 None/未配置）。
  - Dart 模型：`flutter_legado/lib/src/models/rule/rule.dart:22`（`String? canReName`，默认 null）；书源编辑页可编辑（`flutter_legado/lib/src/screens/source_edit_screen.dart:255`，文案「允许修改书名作者（canReName）」`flutter_legado/lib/src/l10n/app_strings.dart:1508`）。
- 含义（与原版一致）：配置了（非空）即允许用书源解析值覆盖书名/作者；规则内容本身**不求值**，只查非空。
- 使用位置：仅 Rust `parse_book_info_from_body` 门控（`web_book.rs:1976-2002`）。真正生效的只有**换源路径**（`rust/legado-ffi/src/api/source_switch.rs:1090-1107, 1240-1248, 1598+`：传 `can_re_name=false` + 真实书名/作者）。**详情刷新路径（webbook_info）因不传既有书名/作者而门控失效**；Dart 侧无任何代码读取该规则做判断（`mergeWebInfo` 不看书源）。
- 用户手动改名后：没有任何代码会改动该书源规则（它属于书源、不属于书）；我方也没有书籍级标记可改——原版/参考版同样没有书籍级标记，保护靠「默认拒绝覆盖」的门控语义（见下）。

### 1.4 覆盖发生的具体位置（要害）

| 位置 | 作用 |
|---|---|
| `flutter_legado/lib/src/utils/book_open_utils.dart:563-564` | refresh=true 分支无条件覆盖 name/author（**覆盖点本体**） |
| `flutter_legado/lib/src/screens/book_info_screen_load.part.dart:372` | U7 以 refresh:true 调 mergeWebInfo（**触发点**） |
| 同文件 `:375-383` | 覆盖结果经 `api.updateBook` 写回 DB（**持久化点**），且不通知书架 |
| 同文件 `:349-352` | U7 触发条件：在架书章节已缓存即进入即刷新（原版无此行为） |
| `rust/legado-fetcher/src/web_book.rs:5451` | webbook_info 传 `true,"",""`，使 Rust 门控（L1987）恒放行（**门控失效点**） |
| `flutter_legado/lib/src/screens/book_info_screen.dart:373-374` | 编辑保存后 `_reload()` → 立即再入 U7（**验收观察到的 ~1s 覆盖的直接原因**） |

---

## 二、原版（legado-upstream）的做法

路径前缀 `app/src/main/java/io/legado/app/`。

### 2.1 覆盖门控（核心）

`model/webBook/BookInfo.kt`：
- L65：`val mCanReName = canReName && !infoRule.canReName.isNullOrBlank()` —— 调用方参数与书源规则**双条件**；规则串只查非空、不求值。
- L68-71：书名仅当 `it.isNotEmpty() && (mCanReName || book.name.isEmpty())` 才覆盖。
- L76-79：作者同门控。
- L83-119（分类/字数/最新章节）、L121-138（简介）、L140-153（封面链接）、L154-162（目录链接）：解析值非空即覆盖基础字段，**不受门控保护**。
- 规则字段定义：`data/entities/rule/BookInfoRule.kt:23`（`canReName: String? = null`，默认未配置）；编辑文案「允许修改书名作者（canReName）」`app/src/main/res/values-zh/strings.xml:593`。
- JS 书源路径：`model/jsSource/JsSourceMarshaller.kt:74-75`（name 看调用方 canReName；author 看 canReName 或本地为空）。

### 2.2 用户改书名后原版会不会「关掉开关」

**不会，也没有开关可关。** 编辑页 `ui/book/info/edit/BookInfoEditActivity.kt` `saveData()`（L131-167）：书名/作者直接写 book（L134,139），封面写 `customCoverUrl`（L153）、简介写 `customIntro`（L155），然后 `BookInfoEditViewModel.saveBook`（`edit/BookInfoEditViewModel.kt:34-74`）`bookDao.update` + 同步书签/阅读记录书名（L41-44）。保护完全来自刷新侧的默认拒绝门控：书源不配 canReName 规则 → 非空本地书名/作者永不被覆盖。

### 2.3 各刷新路径对书名/作者/简介/封面的处理

- **打开详情页**：`ui/book/info/BookInfoViewModel.kt` `upBook()`（L157-176）——仅 `tocUrl.isEmpty()`（未在架/新书）才 `loadBookInfo`（L165-166，canReName 默认 true，L231-233）；**在架书（tocUrl 非空）只加载章节，不刷新书籍信息**。
- **编辑保存返回**：`ui/book/info/BookInfoActivity.kt:183-189` → `upEditBook()`（`BookInfoViewModel.kt:604-610`）只重读 DB 上屏，**不触发任何刷新**。
- **手动刷新/下拉/JS 事件/书源编辑后**：`BookInfoActivity.kt:368-370, 458-462, 482-487, 1173-1176, 190-202` → `refreshBook()` → `loadBookInfo(book, false)`（`BookInfoViewModel.kt:227`）——**canReName 恒 false，书名/作者永不被覆盖**（本地为空才填）。
- **阅读器**：`ui/book/read/ReadBookViewModel.kt:219` `canReName = false`。
- **书架自动更新**：`ui/main/MainViewModel.kt:232-259`——配置了刷新书籍信息时 `canReName = false`（L235）且 DB 书名优先 `book.name = currentBook.name.ifBlank { book.name }`（L255-258）；否则仅 tocUrl 为空时默认 true 拉详情（L236-237，仍受书源规则门控）。
- 落库：`loadChapter` onSuccess 在架书 `bookDao.replace(oldBook, book)`（`BookInfoViewModel.kt:321-323`）——写入的是门控后的 book，customIntro/customCoverUrl 随对象保留。
- 简介/封面的用户保护在展示层：`data/entities/Book.kt` `getDisplayIntro()`（L185，customIntro 优先）、`getDisplayCover()`（L174-176，persistedCoverUrl ?: customCoverUrl ?: coverUrl）。

**结论：原版中手动改的书名不会被后台刷新改回**——唯一例外是书源显式配置了 `ruleBookInfo.canReName` 规则、且刷新走了 canReName=true 路径（未在架书进入详情、书架更新时 tocUrl 为空），这在架书场景基本不会发生。

---

## 三、参考版（legado-with-MD3）

**语义与原版一致**，门控与触发结构相同：
- `app/src/main/java/io/legado/app/model/webBook/BookInfo.kt:65-81`：同一双条件门控（逐行核对与原版相同）。
- `ui/book/info/BookInfoViewModel.kt`：`upBook()`（L1234-1270）同样仅 tocUrl 为空才 `loadBookInfo`（L1253-1254，canReName 默认 true，L1147-1149）；在架书只读 DB 章节。手动刷新 `MenuAction.Refresh`（L1590）→ `refreshCurrentBook`（L589-593）→ `refreshBook` → `loadBookInfo(book, canReName = false)`（L1143）。拆分长章节亦 false（L696）。阅读器 `ui/book/read/ReadBookLoadDelegate.kt:232` false。
- 编辑页 `ui/book/info/edit/BookInfoEditViewModel.kt` `save()`（L127-164）：书名/作者直写（L132-133）、customCoverUrl/customIntro（L144-145）、`bookRepository.update`（L153）——与原版相同，不设置任何标记。
- 与原版的小差别（不影响本问题结论）：编辑保存返回后走 `onInfoEdited()` → `upBook()` 完整重载（L603-617），原版 `upEditBook()` 只重读 DB 上屏；但在架书（tocUrl 非空）两条路径都不会刷新书籍信息。`loadBookInfo` 落库方式略异：MD3 在爬取成功后 `if (inBookshelf) loadedBook.save()`（L1175-1176），原版经 `loadChapter` 的 `bookDao.replace`——均写入门控后的数据。

---

## 四、结论与建议

### 4.1 我方与原版是否一致

**不一致**，两处偏差（叠加导致验收观察到的现象）：
1. **触发面**：我方对「章节已缓存的在线书」每次进入详情页都后台刷新书籍信息（U7，`book_info_screen_load.part.dart:349-393`），菜单刷新/下拉刷新也经 `_reload()` 落入同一分支；原版/参考版在架书打开详情**不刷新**书籍信息，手动刷新一律 `canReName=false`。
2. **覆盖语义**：我方 refresh=true 合并无条件覆盖 name/author（`book_open_utils.dart:563-564`），且 Rust `webbook_info` 不传既有书名/作者使门控恒失效（`rust/legado-fetcher/src/web_book.rs:5451`）；原版/参考版覆盖书名/作者必须「调用方 canReName=true 且书源规则 canReName 非空」，手动刷新路径恒 false。

注意：CHANGELOG（`CHANGELOG.md:2402`）记载的 U7 意图是修「评分/分类/完结态/字数等陈旧值」，并未打算改名——name/author 覆盖是实现「更新式合并」时的副作用，且代码注释（`load.part.dart:330-331` [审查 P2-3]）只登记了别名、未对齐原版门控。

### 4.2 作者/简介/封面是否有同样问题

- **作者：有**，与书名完全同路径同因（`book_open_utils.dart:564`），修复时应一并处理。
- **简介/封面：用户修改不会丢**。基础 intro/coverUrl 虽被 U7 非空覆盖（`book_open_utils.dart:557-558`），但编辑页把用户值写入 `customIntro`/`customCoverUrl`（`edit_book_info_screen.dart:243-246`），展示层一律自定义优先（如 `bookshelf_screen.dart:3062-3064`、`book_info_screen_builders.part.dart:2190`、封面 `customCoverUrl ?? coverUrl` 多处）——与原版展示层保护（`Book.kt:174-176,185`）等价。差别仅在：原版在架书打开详情不刷基础字段，我方每次进入都刷（刷新频率差异，非用户数据丢失）。

### 4.3 修改建议（按对齐程度排序）

- **方案 A（推荐，最小改动，Dart 合并层）**：给 `mergeWebInfo` 增加 canReName 门控参数（或传入书源规则），refresh=true 分支改为原版语义——`name` 仅当「书源 `ruleBookInfo.canReName` 非空 或 本地 name 为空」才覆盖，`author` 同理（对照 `BookInfo.kt:65-81`；规则只查非空不求值）。U7 调用点已有 `source` 对象（`load.part.dart:360`），Dart 模型已能取到该规则（`models/book_source.dart:52` + `models/rule/rule.dart:22`），无需改 FFI/Rust 签名。影响面：仅 refresh=true 分支；refresh=false（首屏补全）与其他调用方（如 `rss_article_detail_screen.dart:989`）不受影响；U7 对 kind/字数/最新章/封面/简介的既有意图完整保留。菜单刷新与下拉刷新经 `_reload()` 走同一分支，一并被治好，无需单独处理。
- **方案 B（更彻底，产品行为变更）**：在架书（tocUrl 非空）进入详情不再执行 U7 信息刷新，严格复刻原版「仅在架外/ tocUrl 为空时补详情」。会失去 U7「进入即补陈旧元数据」的效果，改动与回归面更大，不建议本轮做。
- **不建议**：为让 Rust 门控生效而给 `webbook_info` FFI 增加 existing_name/existing_author 参数——涉及 `ffi.rs`/`frb_generated.rs` 生成链，成本高；方案 A 在 Dart 层即可等价实现（Rust 门控保留现状，继续服务换源路径即可）。
- **配套小问题（可顺带修）**：U7 回写 DB 后不通知书架（`load.part.dart:375-383` 无 bookshelfNotifier 调用），即使书名不再被覆盖，字数/最新章等回写也会造成书架 UI 与 DB 短暂不一致（重启后才对齐）。建议回写成功后刷新书架通知器。
- 修复后「隐式改名」仅在书源显式配置 canReName 规则时仍可能发生（与原版一致），`_recordRenameAlias` 别名登记逻辑应保留。

### 4.4 未确认项

- 原版 `MainViewModel.kt:233` `takeRefreshBookInfo(request)` 的配置来源细节（书架更新任务何时勾选「刷新书籍信息」）未深入核对，不影响本结论（该路径已有 canReName=false + ifBlank 双保护）。
- 我方 JS 书源在 `webbook_info` 路径的 marshalled name 是否恒为解析值：由 `web_book.rs:5471-5483`（空名 Book + `true`）与 `JsSourceMarshaller.kt:74` 语义推断为「是」，未逐行核对 `legado-js/src/js_source/js_source_marshaller.rs` 实现。

---

只读调研子代理 ｜ 2026-12-27
