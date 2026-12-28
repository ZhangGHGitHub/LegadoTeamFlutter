//! 数据库 Schema 定义（基于 AppDatabase v99 + Rust 轨扩展）
//!
//! 本模块包含所有核心表的 CREATE TABLE DDL 语句。
//! 调用 `init_schema()` 可一次性创建所有表。

use rusqlite::Connection;

use legado_core::{LegadoError, LegadoResult};

/// 当前 Schema 版本号
///
/// - v99：对齐上游 Room AppDatabase v99
/// - v100：Rust 轨自有扩展（rule_subs 补全 Kotlin RuleSub 字段）
/// - v101：偏离表修复（rssArticles/rssStars/readRecord/txtTocRules 补齐 Room 99.json 缺列）
/// - v102：cached_chapters 唯一索引由 chapter_url 单列改为 (book_url, chapter_url)
///   复合键（Task #16 P0：修复跨书缓存串本导致「正文显示为另一本书内容」）
/// - v103：book_sources 表补 `variable` 列（台账 §5.11-3，支撑契约 §2.3
///   setSourceVariable 书源自定义变量，幂等迁移，Task #63）
/// - v104：台账「schema v102 结构对齐专项」落地（版本号避开已被占用的 102/103）：
///   rssArticles/rssStars 主键重建、readRecord 主键重建、rssReadRecords/httpTTS
///   结构对齐 Room v95、rssSources 去掉 enableCookieJar 冗余列、search_keywords
///   对齐 word/usage/lastUseTime、coverRules 纳入建表清单。
/// - v105：D1 — ruleSubs/dictRules/keyboardAssists 对齐 Room 表名列名
///   （Migration104To105；清理 snake_case 旧表残留）
/// - v106：searchBooks 补 `bookScore` 列（换源页用户评分 -1/0/1，Migration105To106）
/// - v107：readRecordDaily 单位归一（存量毫秒 → 秒，Migration106To107；修复
///   2026-08-29 写路径把毫秒增量写入秒列导致的 1000 倍放大）
/// - v108：replace_rules 补 `scopeSource` 列（替换规则书源作用域开关，
///   对齐原版 `ReplaceRule.scopeSource` 独立列 defaultValue="0"，
///   支撑书源导入时按源作用域应用替换规则，Migration107To108）
/// - v109：books 补 `originBookUrl` 列（P2-8 换源根因修复：当前书源下该书的
///   详情页地址，换源事务写入；换源后 bookUrl 稳定主键保持旧源地址，
///   「抓取书籍页」路径优先用本列，为空回退 bookUrl，Migration108To109）
/// - v110：highlightRules 补 `uuid`/`applyToBody` 两列（P2-11，对齐原版
///   `HighlightRule.kt:21,27,40`：uuid 为规则身份 + 导入去重唯一索引，
///   applyToBody 控制正文匹配、与 applyToTitle 组成双开关；存量行 uuid
///   按 `DatabaseMigrations.kt:46-68` 同构随机回填，Migration109To110）
/// - v111：rssSources 补 `nextContentUrl` 列（审查批4 P1-2，对齐原版 Room
///   v104.json `rssSources.nextContentUrl`（TEXT 可空）与 `RssSource.kt:73`
///   「正文下一页规则」；Migration110To111）
/// - v112：新增 `servers` 表（批8 用户裁决②，逐列对齐原版 Room v104.json
///   `servers`：`id` INTEGER 主键 / `name` / `type` / `config` / `sortNumber`；
///   Flutter WebDAV 同步设置由偏好一次性迁移至该表，备份 v3 纳入；
///   Migration111To112）
/// - v113：原版 P0 数据兼容（批27，对齐原版 Room schema 113.json）：
///   `readRecord` 主键改为 `(deviceId, bookName, author)` 并补齐
///   `lastChapterTitle/lastChapterIndex/lastChapterPos/coverUrl/resolvedAuthor/
///   displayBookName/displayAuthor/metadataEditedAt` 8 列（章节快照 + 显示元数据），
///   新增 `index_readRecord_snapshot`/`index_readRecord_bookName_author` 两个索引；
///   新增 `book_memos` 表（书备忘，`bookUrl` 主键，无级联外键）。迁移 112→113
///   重建表**原样搬运**（不拆旧 `\u001Eauthors:` 合并串），并先探测
///   `displayBookName` 列保证上游「发列未升版本」场景幂等（Migration112To113）
/// - v114：规则字段往返保真（批28，对齐原版 Room schema 113.json 中较早加入
///   但此前未落地的两列）：`highlightRules` 补 `group`（TEXT DEFAULT ''，
///   对齐原版 `HighlightRule.group:38`：原版 `DatabaseMigrations.kt:63-66`
///   的 `migration_108_109` 增列）；`rssSources` 补 `enableReadRecord`
///   （INTEGER NOT NULL DEFAULT 1，对齐原版 `RssSource.kt:28-30`；
///   该列自原版 Room schema **112** 起存在，上游无独立 ALTER）。迁移 113→114
///   全部为 `add_column_if_not_exists`，幂等（Migration113To114）
/// - v115：书源检验状态（批30，对齐原版 Room schema 106 起新增的
///   `book_source_check_states` 与 `DatabaseMigrations.kt:108-121` 的
///   `migration_105_106`）：新增表 `book_source_check_states`
///   （`bookSourceUrl` 主键 + 外键 `book_sources(bookSourceUrl)`
///   ON DELETE CASCADE；`revision`/`sourceRevision`/`status`/`checkedAt`/
///   `detail` 全 NOT NULL），并为存量书源播种 `NEEDS_CHECK` 占位行
///   （revision/sourceRevision 随机；旧分组标签无法证明现行规则已检验）。
///   迁移 114→115 幂等（建表 IF NOT EXISTS + `INSERT OR IGNORE` 播种）。
///   **不重建 `book_sources_part` 视图**：该视图供 Android 列表联查使用，
///   Rust 侧网页管理端点直接返回「完整源 + 状态」两组数据（与原版
///   `BookSourceCheckController.sources` 同构），FFI 无该视图消费方
/// - v116：书籍阅读配置 `reverseTocDisplay`（批31，对齐原版
///   `Book.ReadConfig.reverseTocDisplay`，`Book.kt:502`）：**无 DDL**——
///   `books.readConfig` 为 JSON TEXT 列（与原版 Room 一致），新键随
///   ReadConfig 序列化写入、旧库缺键按 serde 默认 `false` 读取；迁移
///   115→116 为幂等版本登记（空操作），用于记录数据契约版本。
/// - v117：books 补 `disableReadRecord` 列（批35，对齐原版
///   `Book.disableReadRecord`，`Book.kt:120-122`）：单本书独立关闭阅读记录，
///   `INTEGER NOT NULL DEFAULT 0`（旧库/旧备份缺键 = false，既有行为不变）；
///   写入侧只在阅读记录写路径按书级开关跳过，不删除既有历史记录。
///   Migration116To117 幂等增列，并纳入开库自愈 `repair_legacy_columns`。
/// - v118：新增 `book_marks` 表（批7b-1 书签标记数据层，对齐参考版
///   `BookMarking.kt:21-46` 与 `BookMarkingDao.kt:13-87`）：`id` TEXT 主键 +
///   `bookUrl`/`bookName`/`bookAuthor`/`chapterIndex`（可空）/`anchorJson`
///   （NOT NULL）/`styleJson`（可空）/`note`/`chapterName`/`enabled`/
///   `createdAt`/`updatedAt`，索引 `(bookUrl, chapterIndex)`。书签标记与
///   既有 `bookmarks`（页面导航）、`highlights`（正文高亮记录）独立。
///   本条目原记「**不纳入备份**（与参考版一致）」——该前提有误，已被备份
///   格式 v6 推翻（审查 20261113 P1-1；依据参考版 `Backup.kt:71,158`：
///   `bookMarking.json` 属固定写出项，`Restore.kt:163-165` 读回；该能力自
///   参考版 `488a375` 起存在）；建表 DDL 本身不受影响。
///   Migration117To118 幂等建表 + 建索引，并纳入开库自愈 `repair_legacy_columns`。
/// - v119：`books` / `book_groups` 补 `isPrivate` 列（批9a 隐私与私密标记数据层，
///   对齐参考版 `Book.kt:89` 与 `BookGroup.kt:27`）：`INTEGER NOT NULL DEFAULT 0`，
///   单本私密标记与「所属私密分组」取并集（判定属消费方）；
///   Migration118To119 幂等增列，并纳入开库自愈 `repair_legacy_columns`。
/// - v120：新增 `book_character_profiles` 表（R42 阶段 2A 角色卡 Characters
///   手动闭环数据层，逐列对齐参考版 `BookKnowledge.kt:8-70` 的
///   `BookCharacterProfile` 与 Room schema v97+）：`id` TEXT 主键（UUID）+
///   `bookUrl`/`name`/`aliasesJson`（默认 `"[]"`）/`avatarUri`（可空）/
///   `tagsJson`（默认 `"[]"`）/`role`/`voiceGender`（默认 `'unknown'`）/
///   `voiceAgeBand`（默认 `'unknown'`）/`personality`/`summary`/`status`
///   （默认 1）/`source`（默认 `'user'`）/`confidence`（REAL 默认 1.0）/
///   `schemaVersion`（默认 1）/`createdAt`/`updatedAt`，共 17 列；
///   索引 `UNIQUE(bookUrl, name)`（一书一名唯一）与 `(bookUrl, updatedAt)`
///   （列表 `ORDER BY updatedAt DESC`）。**无外键**（对齐参考版
///   `foreignKeys = null` 与 `book_marks` 既有结论）；**不纳入备份**
///   （参考版 `Backup.kt`/`Restore.kt` 均无这 5 张角色表）。
///   Migration119To120 幂等建表 + 建索引，并纳入开库自愈 `repair_legacy_columns`。
/// - v121：新增 `highlight_tag_rules` / `tag_group_rules` 表（批3 高亮标签规则
///   与标签分组规则，契约 §2.57/§2.58，逐列对齐参考版 `HighlightTagRule.kt` /
///   `TagGroupRule.kt`）：`id` INTEGER 自增主键（参考版实体默认 id 为
///   `System.currentTimeMillis()`，我方沿用 `highlightRules`/`replace_rules`
///   自增主键惯例）、`title`/`pattern`/`groupName` TEXT NOT NULL DEFAULT ''、
///   `enabled` INTEGER NOT NULL DEFAULT 1（仅 highlight_tag_rules）、
///   `"order"` INTEGER NOT NULL DEFAULT 0（SQLite 关键字列名加引号）。
///   Migration120To121 幂等建表，并纳入开库自愈 `repair_legacy_columns`。
/// - v122：播种五条智能伴生分组行（智能伴生分组 D3，对齐参考版
///   `AppDatabase.kt` onOpen 种子与 `BookGroup.kt:30-44` 常量）：
///   `book_groups` 表插入 groupId -20..-24（在读/未读/已读/连载已读/
///   完本已读）、`"order"` -30..-26、`show` 0（默认隐藏），仅插
///   `groupId`/`groupName`/`"order"`/`show` 四列（其余列走表默认，
///   `isPrivate` 0 = UI 禁设私密）。成员按阅读进度判定（参考版
///   `BookDao.kt` 四条 SQL），不走 `books.group` 字段。无 DDL。
///   Migration121To122 幂等播种（`INSERT OR IGNORE`，不覆盖用户
///   改名/显隐/排序），并纳入开库自愈 `repair_legacy_columns`。
/// - v123：阅读记录明细与会话数据层（T2 第一批项 4，对齐参考版
///   `ReadRecordDetail.kt` / `ReadRecordSession.kt` 与 Room schema 133）：
///   新增 `readRecordDetail`（主键 `(deviceId, bookName, bookAuthor, date)`，
///   列 `readTime/readWords/firstReadTime/lastReadTime`）与
///   `readRecordSession`（自增 `id` + `deviceId/bookName/bookAuthor/bookUrl`
///   归属 + `startTime/endTime/words`）。两表无外键、本批仅写不查；
///   Migration122To123 幂等建表，并纳入开库自愈 `repair_legacy_columns`。
///   既有 `readRecord`/`readRecordDaily` 保留不动（热力图仍用 `readRecordDaily`）。
pub const SCHEMA_VERSION: u32 = 123;

/// 初始化全部 Schema（创建所有表）
pub fn init_schema(conn: &Connection) -> LegadoResult<()> {
    conn.execute_batch(CREATE_BOOKS)
        .map_err(|e| LegadoError::Database(format!("创建 books 表失败: {e}")))?;
    conn.execute_batch(CREATE_BOOK_GROUPS)
        .map_err(|e| LegadoError::Database(format!("创建 book_groups 表失败: {e}")))?;
    conn.execute_batch(CREATE_BOOK_SOURCES)
        .map_err(|e| LegadoError::Database(format!("创建 book_sources 表失败: {e}")))?;
    conn.execute_batch(CREATE_CHAPTERS)
        .map_err(|e| LegadoError::Database(format!("创建 chapters 表失败: {e}")))?;
    conn.execute_batch(CREATE_REPLACE_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 replace_rules 表失败: {e}")))?;
    conn.execute_batch(CREATE_SEARCH_BOOKS)
        .map_err(|e| LegadoError::Database(format!("创建 searchBooks 表失败: {e}")))?;
    conn.execute_batch(CREATE_SEARCH_KEYWORDS)
        .map_err(|e| LegadoError::Database(format!("创建 search_keywords 表失败: {e}")))?;
    conn.execute_batch(CREATE_COOKIES)
        .map_err(|e| LegadoError::Database(format!("创建 cookies 表失败: {e}")))?;
    conn.execute_batch(CREATE_RSS_SOURCES)
        .map_err(|e| LegadoError::Database(format!("创建 rssSources 表失败: {e}")))?;
    conn.execute_batch(CREATE_BOOKMARKS)
        .map_err(|e| LegadoError::Database(format!("创建 bookmarks 表失败: {e}")))?;
    conn.execute_batch(CREATE_RSS_ARTICLES)
        .map_err(|e| LegadoError::Database(format!("创建 rssArticles 表失败: {e}")))?;
    conn.execute_batch(CREATE_RSS_READ_RECORDS)
        .map_err(|e| LegadoError::Database(format!("创建 rssReadRecords 表失败: {e}")))?;
    conn.execute_batch(CREATE_RSS_STARS)
        .map_err(|e| LegadoError::Database(format!("创建 rssStars 表失败: {e}")))?;
    conn.execute_batch(CREATE_TXT_TOC_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 txtTocRules 表失败: {e}")))?;
    conn.execute_batch(CREATE_READ_RECORD)
        .map_err(|e| LegadoError::Database(format!("创建 readRecord 表失败: {e}")))?;
    conn.execute_batch(CREATE_READ_RECORD_DETAIL)
        .map_err(|e| LegadoError::Database(format!("创建 readRecordDetail 表失败: {e}")))?;
    conn.execute_batch(CREATE_READ_RECORD_SESSION)
        .map_err(|e| LegadoError::Database(format!("创建 readRecordSession 表失败: {e}")))?;
    conn.execute_batch(CREATE_AUTO_TASK_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 auto_task_rules 表失败: {e}")))?;
    conn.execute_batch(CREATE_CACHED_CHAPTERS)
        .map_err(|e| LegadoError::Database(format!("创建 cached_chapters 表失败: {e}")))?;
    conn.execute_batch(CREATE_CHAPTER_REVIEWS)
        .map_err(|e| LegadoError::Database(format!("创建 chapter_reviews 表失败: {e}")))?;
    conn.execute_batch(CREATE_RULE_SUBS)
        .map_err(|e| LegadoError::Database(format!("创建 ruleSubs 表失败: {e}")))?;
    conn.execute_batch(CREATE_CACHES)
        .map_err(|e| LegadoError::Database(format!("创建 caches 表失败: {e}")))?;
    conn.execute_batch(CREATE_HTTP_TTS)
        .map_err(|e| LegadoError::Database(format!("创建 httpTTS 表失败: {e}")))?;
    conn.execute_batch(CREATE_DICT_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 dictRules 表失败: {e}")))?;
    conn.execute_batch(CREATE_KEYBOARD_ASSISTS)
        .map_err(|e| LegadoError::Database(format!("创建 keyboardAssists 表失败：{e}")))?;
    conn.execute_batch(CREATE_COVER_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 coverRules 表失败: {e}")))?;
    conn.execute_batch(CREATE_DOWNLOAD_TASKS)
        .map_err(|e| LegadoError::Database(format!("创建 download_tasks 表失败：{e}")))?;
    conn.execute_batch(CREATE_HIGHLIGHTS)
        .map_err(|e| LegadoError::Database(format!("创建 highlights 表失败：{e}")))?;
    conn.execute_batch(CREATE_HIGHLIGHT_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 highlightRules 表失败：{e}")))?;
    conn.execute_batch(CREATE_SERVERS)
        .map_err(|e| LegadoError::Database(format!("创建 servers 表失败：{e}")))?;
    conn.execute_batch(CREATE_BOOK_MEMOS)
        .map_err(|e| LegadoError::Database(format!("创建 book_memos 表失败：{e}")))?;
    conn.execute_batch(CREATE_BOOK_SOURCE_CHECK_STATES)
        .map_err(|e| LegadoError::Database(format!("创建 book_source_check_states 表失败：{e}")))?;
    conn.execute_batch(CREATE_BOOK_MARKS)
        .map_err(|e| LegadoError::Database(format!("创建 book_marks 表失败：{e}")))?;
    conn.execute_batch(CREATE_BOOK_CHARACTER_PROFILES)
        .map_err(|e| LegadoError::Database(format!("创建 book_character_profiles 表失败：{e}")))?;
    conn.execute_batch(CREATE_HIGHLIGHT_TAG_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 highlight_tag_rules 表失败：{e}")))?;
    conn.execute_batch(CREATE_TAG_GROUP_RULES)
        .map_err(|e| LegadoError::Database(format!("创建 tag_group_rules 表失败：{e}")))?;

    // 创建索引
    conn.execute_batch(INDEXES)
        .map_err(|e| LegadoError::Database(format!("创建索引失败: {e}")))?;
    // book_marks 索引单列常量（迁移/开库自愈复用同一 DDL）
    conn.execute_batch(CREATE_BOOK_MARKS_INDEX)
        .map_err(|e| LegadoError::Database(format!("创建 book_marks 索引失败: {e}")))?;
    // book_character_profiles 索引单列常量（迁移/开库自愈复用同一 DDL）
    conn.execute_batch(CREATE_BOOK_CHARACTER_PROFILES_INDEXES)
        .map_err(|e| {
            LegadoError::Database(format!("创建 book_character_profiles 索引失败: {e}"))
        })?;

    Ok(())
}

// ---------------------------------------------------------------------------
// CREATE TABLE 语句
// ---------------------------------------------------------------------------

pub const CREATE_BOOKS: &str = "
CREATE TABLE IF NOT EXISTS books (
    bookUrl TEXT NOT NULL DEFAULT '',
    tocUrl TEXT NOT NULL DEFAULT '',
    origin TEXT NOT NULL DEFAULT 'loc_book',
    originName TEXT NOT NULL DEFAULT '',
    name TEXT NOT NULL DEFAULT '',
    author TEXT NOT NULL DEFAULT '',
    kind TEXT,
    customTag TEXT,
    coverUrl TEXT,
    customCoverUrl TEXT,
    intro TEXT,
    customIntro TEXT,
    charset TEXT,
    type INTEGER NOT NULL DEFAULT 0,
    \"group\" INTEGER NOT NULL DEFAULT 0,
    latestChapterTitle TEXT,
    latestChapterTime INTEGER NOT NULL DEFAULT 0,
    lastCheckTime INTEGER NOT NULL DEFAULT 0,
    lastCheckCount INTEGER NOT NULL DEFAULT 0,
    totalChapterNum INTEGER NOT NULL DEFAULT 0,
    durChapterTitle TEXT,
    durChapterIndex INTEGER NOT NULL DEFAULT 0,
    durVolumeIndex INTEGER NOT NULL DEFAULT 0,
    chapterInVolumeIndex INTEGER NOT NULL DEFAULT 0,
    durChapterPos INTEGER NOT NULL DEFAULT 0,
    durChapterTime INTEGER NOT NULL DEFAULT 0,
    wordCount TEXT,
    canUpdate INTEGER NOT NULL DEFAULT 1,
    disableReadRecord INTEGER NOT NULL DEFAULT 0,
    \"order\" INTEGER NOT NULL DEFAULT 0,
    originOrder INTEGER NOT NULL DEFAULT 0,
    variable TEXT,
    readConfig TEXT,
    syncTime INTEGER NOT NULL DEFAULT 0,
    infoHtml TEXT DEFAULT '',
    tocHtml TEXT DEFAULT '',
    downloadUrls TEXT DEFAULT '',
    coverOrigin TEXT DEFAULT '',
    originBookUrl TEXT NOT NULL DEFAULT '',
    isPrivate INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(bookUrl)
);
";

pub const CREATE_BOOK_GROUPS: &str = "
CREATE TABLE IF NOT EXISTS book_groups (
    groupId INTEGER NOT NULL,
    groupName TEXT NOT NULL,
    cover TEXT,
    \"order\" INTEGER NOT NULL,
    enableRefresh INTEGER NOT NULL DEFAULT 1,
    show INTEGER NOT NULL DEFAULT 1,
    bookSort INTEGER NOT NULL DEFAULT -1,
    onlyUpdateRead INTEGER NOT NULL DEFAULT 0,
    isPrivate INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(groupId)
);
";

pub const CREATE_BOOK_SOURCES: &str = "
CREATE TABLE IF NOT EXISTS book_sources (
    bookSourceUrl TEXT NOT NULL,
    bookSourceName TEXT NOT NULL,
    bookSourceGroup TEXT,
    bookSourceType INTEGER NOT NULL,
    bookUrlPattern TEXT,
    customOrder INTEGER NOT NULL DEFAULT 0,
    enabled INTEGER NOT NULL DEFAULT 1,
    enabledExplore INTEGER NOT NULL DEFAULT 1,
    jsLib TEXT,
    enabledCookieJar INTEGER DEFAULT 0,
    concurrentRate TEXT,
    header TEXT,
    loginUrl TEXT,
    loginUi TEXT,
    loginCheckJs TEXT,
    coverDecodeJs TEXT,
    bookSourceComment TEXT,
    variableComment TEXT,
    variable TEXT DEFAULT '',
    lastUpdateTime INTEGER NOT NULL,
    respondTime INTEGER NOT NULL,
    weight INTEGER NOT NULL,
    exploreUrl TEXT,
    exploreScreen TEXT,
    ruleExplore TEXT,
    searchUrl TEXT,
    ruleSearch TEXT,
    ruleBookInfo TEXT,
    ruleToc TEXT,
    ruleContent TEXT,
    ruleReview TEXT,
    mainJs TEXT,
    eventListener INTEGER NOT NULL DEFAULT 0,
    customButton INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(bookSourceUrl)
);
";

pub const CREATE_CHAPTERS: &str = "
CREATE TABLE IF NOT EXISTS chapters (
    url TEXT NOT NULL,
    title TEXT NOT NULL,
    isVolume INTEGER NOT NULL,
    baseUrl TEXT NOT NULL,
    bookUrl TEXT NOT NULL,
    \"index\" INTEGER NOT NULL,
    isVip INTEGER NOT NULL,
    isPay INTEGER NOT NULL,
    resourceUrl TEXT,
    tag TEXT,
    wordCount TEXT,
    start INTEGER,
    end INTEGER,
    startFragmentId TEXT,
    endFragmentId TEXT,
    variable TEXT,
    imgUrl TEXT,
    PRIMARY KEY(url, bookUrl),
    FOREIGN KEY(bookUrl) REFERENCES books(bookUrl) ON DELETE CASCADE
);
";

pub const CREATE_REPLACE_RULES: &str = "
CREATE TABLE IF NOT EXISTS replace_rules (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    name TEXT NOT NULL DEFAULT '',
    \"group\" TEXT,
    pattern TEXT NOT NULL DEFAULT '',
    replacement TEXT NOT NULL DEFAULT '',
    scope TEXT,
    scopeTitle INTEGER NOT NULL DEFAULT 0,
    scopeContent INTEGER NOT NULL DEFAULT 1,
    scopeSource INTEGER NOT NULL DEFAULT 0,
    excludeScope TEXT,
    isEnabled INTEGER NOT NULL DEFAULT 1,
    isRegex INTEGER NOT NULL DEFAULT 1,
    timeoutMillisecond INTEGER NOT NULL DEFAULT 3000,
    sortOrder INTEGER NOT NULL DEFAULT 0
);
";

pub const CREATE_SEARCH_BOOKS: &str = "
CREATE TABLE IF NOT EXISTS searchBooks (
    bookUrl TEXT NOT NULL,
    origin TEXT NOT NULL,
    originName TEXT NOT NULL,
    type INTEGER NOT NULL,
    name TEXT NOT NULL,
    author TEXT NOT NULL,
    kind TEXT,
    coverUrl TEXT,
    intro TEXT,
    wordCount TEXT,
    latestChapterTitle TEXT,
    tocUrl TEXT NOT NULL,
    time INTEGER NOT NULL,
    variable TEXT,
    originOrder INTEGER NOT NULL,
    chapterWordCountText TEXT,
    chapterWordCount INTEGER NOT NULL DEFAULT -1,
    respondTime INTEGER NOT NULL DEFAULT -1,
    bookScore INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(bookUrl),
    FOREIGN KEY(origin) REFERENCES book_sources(bookSourceUrl) ON DELETE CASCADE
);
";

/// search_keywords 表（对齐 Room v95：word/usage/lastUseTime，主键 word）
pub const CREATE_SEARCH_KEYWORDS: &str = "
CREATE TABLE IF NOT EXISTS search_keywords (
    word TEXT NOT NULL,
    usage INTEGER NOT NULL DEFAULT 1,
    lastUseTime INTEGER NOT NULL,
    PRIMARY KEY(word)
);
CREATE UNIQUE INDEX IF NOT EXISTS index_search_keywords_word ON search_keywords (word);
";

pub const CREATE_COOKIES: &str = "
CREATE TABLE IF NOT EXISTS cookies (
    url TEXT NOT NULL,
    cookie TEXT NOT NULL,
    PRIMARY KEY(url)
);
";

pub const CREATE_RSS_SOURCES: &str = "
CREATE TABLE IF NOT EXISTS rssSources (
    sourceUrl TEXT NOT NULL,
    sourceName TEXT NOT NULL,
    sourceIcon TEXT NOT NULL DEFAULT '',
    sourceGroup TEXT,
    sourceComment TEXT,
    enabled INTEGER NOT NULL DEFAULT 1,
    -- v114：是否记录阅读历史（原版 RssSource.enableReadRecord，NOT NULL DEFAULT 1）
    enableReadRecord INTEGER NOT NULL DEFAULT 1,
    sortUrl TEXT,
    customOrder INTEGER NOT NULL DEFAULT 0,
    lastUpdateTime INTEGER NOT NULL DEFAULT 0,
    header TEXT,
    enableJs INTEGER NOT NULL DEFAULT 1,
    loadWithBaseUrl INTEGER NOT NULL DEFAULT 1,
    variableComment TEXT,
    loginUrl TEXT,
    loginUi TEXT,
    loginCheckJs TEXT,
    coverDecodeJs TEXT,
    concurrentRate TEXT,
    ruleArticles TEXT,
    ruleNextPage TEXT,
    ruleTitle TEXT,
    rulePubDate TEXT,
    ruleDescription TEXT,
    ruleImage TEXT,
    ruleLink TEXT,
    ruleContent TEXT,
    nextContentUrl TEXT,
    style TEXT,
    articleStyle INTEGER NOT NULL DEFAULT 0,
    singleUrl INTEGER NOT NULL DEFAULT 0,
    jsLib TEXT,
    enabledCookieJar INTEGER DEFAULT 0,
    contentWhitelist TEXT,
    contentBlacklist TEXT,
    shouldOverrideUrlLoading TEXT,
    injectJs TEXT,
    preloadJs TEXT,
    startHtml TEXT,
    startStyle TEXT,
    startJs TEXT,
    showWebLog INTEGER NOT NULL DEFAULT 0,
    type INTEGER NOT NULL DEFAULT 0,
    preload INTEGER NOT NULL DEFAULT 0,
    cacheFirst INTEGER NOT NULL DEFAULT 0,
    searchUrl TEXT,
    PRIMARY KEY(sourceUrl)
);
";

pub const CREATE_BOOKMARKS: &str = "
CREATE TABLE IF NOT EXISTS bookmarks (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    bookName TEXT NOT NULL,
    bookAuthor TEXT NOT NULL,
    chapterIndex INTEGER NOT NULL,
    chapterPos INTEGER NOT NULL,
    chapterName TEXT NOT NULL,
    bookText TEXT NOT NULL,
    content TEXT NOT NULL,
    time INTEGER NOT NULL
);
";

/// rssArticles 表（对齐 Room v95：主键 (origin, link, sort)，link NOT NULL）
pub const CREATE_RSS_ARTICLES: &str = "
CREATE TABLE IF NOT EXISTS rssArticles (
    origin TEXT NOT NULL,
    sort TEXT NOT NULL,
    title TEXT NOT NULL,
    \"order\" INTEGER NOT NULL,
    link TEXT NOT NULL,
    pubDate TEXT,
    description TEXT,
    content TEXT,
    image TEXT,
    \"group\" TEXT NOT NULL DEFAULT '默认分组',
    \"read\" INTEGER NOT NULL DEFAULT 0,
    variable TEXT,
    type INTEGER NOT NULL DEFAULT 0,
    durPos INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(origin, link, sort)
);
";

/// rssReadRecords 表（对齐 Room v95：主键 record）
pub const CREATE_RSS_READ_RECORDS: &str = "
CREATE TABLE IF NOT EXISTS rssReadRecords (
    record TEXT NOT NULL,
    title TEXT,
    readTime INTEGER,
    \"read\" INTEGER NOT NULL DEFAULT 1,
    origin TEXT NOT NULL DEFAULT '',
    sort TEXT NOT NULL DEFAULT '',
    image TEXT,
    type INTEGER NOT NULL DEFAULT 0,
    durPos INTEGER NOT NULL DEFAULT 0,
    pubDate TEXT,
    PRIMARY KEY(record)
);
CREATE INDEX IF NOT EXISTS index_rssReadRecords_origin ON rssReadRecords (origin);
";

/// rssStars 表（对齐 Room v95：主键 (origin, link)，link NOT NULL）
pub const CREATE_RSS_STARS: &str = "
CREATE TABLE IF NOT EXISTS rssStars (
    origin TEXT NOT NULL,
    sort TEXT NOT NULL,
    title TEXT NOT NULL,
    starTime INTEGER NOT NULL,
    link TEXT NOT NULL,
    pubDate TEXT,
    description TEXT,
    content TEXT,
    image TEXT,
    \"group\" TEXT NOT NULL DEFAULT '默认分组',
    variable TEXT,
    type INTEGER NOT NULL DEFAULT 0,
    durPos INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(origin, link)
);
";

/// txtTocRules 表（对齐 Room 99.json 列集，v101 补齐 replacement）
pub const CREATE_TXT_TOC_RULES: &str = "
CREATE TABLE IF NOT EXISTS txtTocRules (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    name TEXT NOT NULL,
    rule TEXT NOT NULL,
    replacement TEXT NOT NULL DEFAULT '',
    serialNumber INTEGER NOT NULL DEFAULT 0,
    enable INTEGER NOT NULL DEFAULT 1,
    example TEXT
);
";

/// readRecord 表（v113，逐列对齐原版 Room schema 113.json）
///
/// 主键 `(deviceId, bookName, author)`：同设备同名书按作者分行记录，阅读时长
/// 不再合并到同一行；`lastChapter*`/`coverUrl` 为「书架删除后仍可展示」的章节
/// 快照，`display*`/`metadataEditedAt` 承载用户可编辑的显示元数据（编辑 UI 后续批）。
pub const CREATE_READ_RECORD: &str = "
CREATE TABLE IF NOT EXISTS readRecord (
    deviceId TEXT NOT NULL,
    bookName TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '',
    readTime INTEGER NOT NULL DEFAULT 0,
    lastRead INTEGER NOT NULL DEFAULT 0,
    lastChapterTitle TEXT,
    lastChapterIndex INTEGER NOT NULL DEFAULT -1,
    lastChapterPos INTEGER NOT NULL DEFAULT 0,
    coverUrl TEXT,
    resolvedAuthor TEXT,
    displayBookName TEXT NOT NULL DEFAULT '',
    displayAuthor TEXT NOT NULL DEFAULT '',
    metadataEditedAt INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(deviceId, bookName, author)
);
";

/// readRecordDetail 表（v123，逐列对齐参考版 `ReadRecordDetail.kt:7-30` /
/// Room schema 133）
///
/// 逐书逐日阅读明细：主键 `(deviceId, bookName, bookAuthor, date)`；
/// `readTime` 当天阅读时长（毫秒）、`readWords` 当天阅读字数（我方口径为章节
/// 真实字数，参考版为章节序号近似）、`firstReadTime`/`lastReadTime` 当天
/// 首次/最后一次阅读时间（毫秒时间戳）。无外键；本批仅写不查。
pub const CREATE_READ_RECORD_DETAIL: &str = "
CREATE TABLE IF NOT EXISTS readRecordDetail (
    deviceId TEXT NOT NULL,
    bookName TEXT NOT NULL,
    bookAuthor TEXT NOT NULL DEFAULT '',
    date TEXT NOT NULL,
    readTime INTEGER NOT NULL DEFAULT 0,
    readWords INTEGER NOT NULL DEFAULT 0,
    firstReadTime INTEGER NOT NULL DEFAULT 0,
    lastReadTime INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(deviceId, bookName, bookAuthor, date)
);
";

/// readRecordSession 表（v123，逐列对齐参考版 `ReadRecordSession.kt:9-47` /
/// Room schema 133）
///
/// 逐次阅读会话：`id` 自增主键；`deviceId/bookName/bookAuthor/bookUrl` 归属
/// （`bookUrl` 为空串表示未归属的历史会话）；`startTime`/`endTime` 会话起止
/// （毫秒时间戳）；`words` 本次会话字数（我方存章节真实字数，参考版存章节
/// 序号）。无外键；本批仅写不查。
pub const CREATE_READ_RECORD_SESSION: &str = "
CREATE TABLE IF NOT EXISTS readRecordSession (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    deviceId TEXT NOT NULL,
    bookName TEXT NOT NULL,
    bookAuthor TEXT NOT NULL DEFAULT '',
    bookUrl TEXT NOT NULL DEFAULT '',
    startTime INTEGER NOT NULL,
    endTime INTEGER NOT NULL,
    words INTEGER NOT NULL
);
";

/// book_memos 表（v113，逐列对齐原版 Room schema 113.json `book_memos`）
///
/// 书备忘：`bookUrl` 主键（一书一条），`content` 为 Markdown/纯文本原文，
/// `updatedAt` 为最后修改毫秒时间戳。原版注释明确**无级联外键**——导入时替换
/// 书架行不得连带删除备忘（`BookMemo.kt:5`）。
pub const CREATE_BOOK_MEMOS: &str = "
CREATE TABLE IF NOT EXISTS book_memos (
    bookUrl TEXT NOT NULL,
    content TEXT NOT NULL,
    updatedAt INTEGER NOT NULL,
    PRIMARY KEY(bookUrl)
);
";

/// book_marks 表（v118，逐列对齐参考版 `BookMarking.kt:21-46`）
///
/// 用户划线/高亮笔记（标记）：
/// - `id` TEXT 主键（参考版 UUID；FFI 保存空 id 时生成 UUID v4）；
/// - `bookUrl` 为创建时源地址，`bookName`+`bookAuthor` 为跨源关联键；
/// - `chapterIndex` 可空（参考版 `Int?`）；`anchorJson` 必填（定位锚点），
///   `styleJson` 可空（样式即类型，无 kind 列）；
/// - `enabled` 默认 1，`createdAt`/`updatedAt` 为 Unix 毫秒。
///
/// **DEFAULT 宽容口径**：参考版 Room schema **133** 的 `BookMarking` 建表语句
/// 未写 DEFAULT（列默认值由 Kotlin 实体构造器提供）；本 DDL 保留
/// `DEFAULT ''`/`DEFAULT 1`/`DEFAULT 0` 作为**宽容兜底**。经 FFI 写入恒为
/// 全列参数（`BookMarkingRepository::upsert` 显式绑定全部 12 列），无行为差异；
/// 保留 DEFAULT 仅便于手工/测试插入缺列数据。
///
/// 与既有 `bookmarks`（页面导航书签）和 `highlights`（正文高亮记录）独立，
/// **无外键**（参考版 `BookMarking` 未声明 `ForeignKey`）。
/// 备份口径：备份格式 v6 起纳入（对齐参考版 `Backup.kt:71,158` 的
/// `bookMarking.json`；批7b「与参考版一致不纳入备份」的登记前提有误，已在
/// 审查 20261113 P1-1 更正）。
pub const CREATE_BOOK_MARKS: &str = "
CREATE TABLE IF NOT EXISTS book_marks (
    id TEXT PRIMARY KEY NOT NULL,
    bookUrl TEXT NOT NULL,
    bookName TEXT NOT NULL DEFAULT '',
    bookAuthor TEXT NOT NULL DEFAULT '',
    chapterIndex INTEGER,
    anchorJson TEXT NOT NULL,
    styleJson TEXT,
    note TEXT NOT NULL DEFAULT '',
    chapterName TEXT NOT NULL DEFAULT '',
    enabled INTEGER NOT NULL DEFAULT 1,
    createdAt INTEGER NOT NULL DEFAULT 0,
    updatedAt INTEGER NOT NULL DEFAULT 0
);
";

/// book_marks 渲染/管理查询索引（对齐参考版 `Index(value = [\"bookUrl\", \"chapterIndex\"])`）
pub const CREATE_BOOK_MARKS_INDEX: &str =
    "CREATE INDEX IF NOT EXISTS index_book_marks_bookUrl_chapterIndex
     ON book_marks(bookUrl, chapterIndex);";

/// book_character_profiles 表（v120，逐列对齐参考版 `BookKnowledge.kt:8-70`
/// 的 `BookCharacterProfile`，Room schema v97+ 17 列）
///
/// 角色卡（人物档案）：
/// - `id` TEXT 主键（参考版 UUID 字符串；FFI 保存空 id 时生成 UUID v4）；
/// - `bookUrl` 书籍稳定主键；`name` 角色名——二者由唯一索引约束「一书一名唯一」；
/// - `aliasesJson` / `tagsJson` 为 JSON 数组字符串（FFI 原样存取，不解析）；
/// - `avatarUri` 可空（本地 `file://` URI）；
/// - `role` 为 `male_lead`/`female_lead`/`male_supporting`/`female_supporting`/`""`；
/// - `voiceGender` / `voiceAgeBand` 由参考版 v97 追加，DDL 默认 `'unknown'`
///   （后者存「声音池名」，非固定枚举）；
/// - `status`：`0`=DRAFT / `1`=ACTIVE / `2`=DISABLED / `3`=DELETED；
/// - `source`：`user` / `ai` / `import`；`confidence` 0–1（手动恒 1.0）；
/// - `schemaVersion` 行级 schema 版本；`createdAt`/`updatedAt` 为 Unix 毫秒。
///
/// **DEFAULT 口径**：参考版 Room schema 的实体默认值由 Kotlin 构造器提供，
/// 本 DDL 按契约把 `'[]'` / `''` / `'unknown'` / `1` / `'user'` / `1.0` 写进
/// DEFAULT 作为宽容兜底（FFI 写入恒为全列参数，无行为差异）。
///
/// **无外键**（参考版 `foreignKeys = null`，对齐 `book_marks` 结论）；
/// **不纳入备份**（参考版 `Backup.kt`/`Restore.kt` 无这 5 张角色表）。
pub const CREATE_BOOK_CHARACTER_PROFILES: &str = "
CREATE TABLE IF NOT EXISTS book_character_profiles (
    id TEXT PRIMARY KEY NOT NULL,
    bookUrl TEXT NOT NULL,
    name TEXT NOT NULL,
    aliasesJson TEXT NOT NULL DEFAULT '[]',
    avatarUri TEXT,
    tagsJson TEXT NOT NULL DEFAULT '[]',
    role TEXT NOT NULL DEFAULT '',
    voiceGender TEXT NOT NULL DEFAULT 'unknown',
    voiceAgeBand TEXT NOT NULL DEFAULT 'unknown',
    personality TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    status INTEGER NOT NULL DEFAULT 1,
    source TEXT NOT NULL DEFAULT 'user',
    confidence REAL NOT NULL DEFAULT 1.0,
    schemaVersion INTEGER NOT NULL DEFAULT 1,
    createdAt INTEGER NOT NULL DEFAULT 0,
    updatedAt INTEGER NOT NULL DEFAULT 0
);
";

/// book_character_profiles 索引（迁移/开库自愈复用同一 DDL）
///
/// - `index_book_character_profiles_bookUrl_name` **UNIQUE** `(bookUrl, name)`：
///   「一书一名唯一」硬约束（参考版 `BookKnowledge.kt:10-13`；`CastProfileMirror`
///   注释说明正因该约束，按名字兜底只能精确相等、不能 LIKE）；
/// - `index_book_character_profiles_bookUrl_updatedAt` `(bookUrl, updatedAt)`：
///   列表 `ORDER BY updatedAt DESC` 用。
pub const CREATE_BOOK_CHARACTER_PROFILES_INDEXES: &str = "
CREATE UNIQUE INDEX IF NOT EXISTS index_book_character_profiles_bookUrl_name
    ON book_character_profiles(bookUrl, name);
CREATE INDEX IF NOT EXISTS index_book_character_profiles_bookUrl_updatedAt
    ON book_character_profiles(bookUrl, updatedAt);
";

/// book_source_check_states 表（v115，逐列对齐原版 `BookSourceCheckState.kt`
/// 与 `DatabaseMigrations.kt:108-121` 的 `migration_105_106` DDL）
///
/// - `bookSourceUrl` 主键，外键指向 `book_sources.bookSourceUrl`，
///   `ON UPDATE NO ACTION ON DELETE CASCADE`（删源即删状态）；
/// - `revision`/`sourceRevision`/`status`/`detail` 均为 TEXT NOT NULL，
///   `checkedAt` 为 INTEGER NOT NULL（毫秒时间戳，未检验 0）；
/// - 本表是**设备本地元数据**，不进书源导入/导出 JSON 与备份。
pub const CREATE_BOOK_SOURCE_CHECK_STATES: &str = "
CREATE TABLE IF NOT EXISTS book_source_check_states (
    bookSourceUrl TEXT NOT NULL,
    revision TEXT NOT NULL,
    sourceRevision TEXT NOT NULL,
    status TEXT NOT NULL,
    checkedAt INTEGER NOT NULL,
    detail TEXT NOT NULL,
    PRIMARY KEY(bookSourceUrl),
    FOREIGN KEY(bookSourceUrl) REFERENCES book_sources(bookSourceUrl)
    ON UPDATE NO ACTION ON DELETE CASCADE
);
";

pub const CREATE_AUTO_TASK_RULES: &str = "
CREATE TABLE IF NOT EXISTS auto_task_rules (
    id TEXT NOT NULL,
    name TEXT NOT NULL,
    enable INTEGER NOT NULL,
    cron TEXT,
    loginUrl TEXT,
    loginUi TEXT,
    loginCheckJs TEXT,
    comment TEXT,
    script TEXT NOT NULL,
    header TEXT,
    jsLib TEXT,
    concurrentRate TEXT,
    enabledCookieJar INTEGER NOT NULL,
    customOrder INTEGER NOT NULL,
    lastRunAt INTEGER NOT NULL,
    lastResult TEXT,
    lastError TEXT,
    lastLog TEXT,
    PRIMARY KEY(id)
);
";

pub const CREATE_CACHED_CHAPTERS: &str = "
CREATE TABLE IF NOT EXISTS cached_chapters (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    book_url TEXT NOT NULL,
    chapter_index INTEGER NOT NULL,
    chapter_title TEXT NOT NULL DEFAULT '',
    chapter_url TEXT NOT NULL,
    content TEXT NOT NULL DEFAULT '',
    cached_at INTEGER NOT NULL,
    size_bytes INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_cached_chapters_book ON cached_chapters(book_url);
-- Task #16 P0：唯一键改为 (book_url, chapter_url) 复合键，避免不同书籍共用
-- 相同 chapter_url 时 INSERT OR REPLACE 跨书覆盖、查找串本（正文张冠李戴）。
-- 存量库经 Migration101To102 显式 DROP 旧的 idx_cached_chapters_url 后重建本索引。
CREATE UNIQUE INDEX IF NOT EXISTS idx_cached_chapters_book_url ON cached_chapters(book_url, chapter_url);
";

pub const CREATE_CHAPTER_REVIEWS: &str = "
CREATE TABLE IF NOT EXISTS chapter_reviews (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    book_url TEXT NOT NULL,
    chapter_index INTEGER NOT NULL,
    paragraph_index INTEGER NOT NULL DEFAULT -1,
    content TEXT NOT NULL DEFAULT '',
    author TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL,
    like_count INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_chapter_reviews_book_chapter ON chapter_reviews(book_url, chapter_index);
";

/// ruleSubs 表（对齐 Room `RuleSub`；version/isEnabled/createdAt 为 Rust 超集）
///
/// Room 列：id/name/url/type/customOrder/autoUpdate/update/updateInterval/
/// silentUpdate/js/showRule/sourceUrl。`type`：0 书源 / 1 订阅源 / 3 替换规则。
pub const CREATE_RULE_SUBS: &str = "
CREATE TABLE IF NOT EXISTS ruleSubs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL DEFAULT '',
    url TEXT NOT NULL UNIQUE,
    type INTEGER NOT NULL DEFAULT 0,
    customOrder INTEGER NOT NULL DEFAULT 0,
    autoUpdate INTEGER NOT NULL DEFAULT 0,
    \"update\" INTEGER NOT NULL DEFAULT 0,
    updateInterval INTEGER NOT NULL DEFAULT 0,
    silentUpdate INTEGER NOT NULL DEFAULT 0,
    js TEXT,
    showRule TEXT,
    sourceUrl TEXT,
    version TEXT DEFAULT '',
    isEnabled INTEGER NOT NULL DEFAULT 1,
    createdAt INTEGER NOT NULL DEFAULT 0
);
";

pub const CREATE_CACHES: &str = "
CREATE TABLE IF NOT EXISTS caches (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL DEFAULT '',
    deadline INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_caches_deadline ON caches(deadline);
";

/// httpTTS 表（对齐 Room v95 列集；`isEnabled` 为 Rust 轨超集，支撑启用开关 API）
pub const CREATE_HTTP_TTS: &str = "
CREATE TABLE IF NOT EXISTS httpTTS (
    id INTEGER NOT NULL,
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    contentType TEXT,
    pauseDuration INTEGER NOT NULL DEFAULT 0,
    concurrentRate TEXT DEFAULT '0',
    loginUrl TEXT,
    loginUi TEXT,
    header TEXT,
    jsLib TEXT,
    enabledCookieJar INTEGER DEFAULT 0,
    loginCheckJs TEXT,
    lastUpdateTime INTEGER NOT NULL DEFAULT 0,
    isEnabled INTEGER NOT NULL DEFAULT 1,
    PRIMARY KEY(id)
);
";

/// coverRules 表（纳入迁移体系，对齐 default_data / CoverRuleRepository DDL）
pub const CREATE_COVER_RULES: &str = "
CREATE TABLE IF NOT EXISTS coverRules (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL DEFAULT '',
    rule TEXT NOT NULL DEFAULT '',
    enable INTEGER NOT NULL DEFAULT 1
);
";

/// dictRules 表（对齐 Room `DictRule`；id 为 Rust 超集便于既有 id 基 CRUD）
///
/// Room 语义主键为 name（UNIQUE）；列：name/urlRule/showRule/enabled/sortNumber。
pub const CREATE_DICT_RULES: &str = "
CREATE TABLE IF NOT EXISTS dictRules (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL UNIQUE,
    urlRule TEXT DEFAULT '',
    showRule TEXT DEFAULT '',
    enabled INTEGER NOT NULL DEFAULT 1,
    sortNumber INTEGER NOT NULL DEFAULT 0
);
";

/// keyboardAssists 表（对齐 Room `KeyboardAssist`，主键 (type, key)）
pub const CREATE_KEYBOARD_ASSISTS: &str = "
CREATE TABLE IF NOT EXISTS keyboardAssists (
    type INTEGER NOT NULL DEFAULT 0,
    key TEXT NOT NULL DEFAULT '',
    value TEXT NOT NULL DEFAULT '',
    serialNo INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(type, key)
);
";

pub const CREATE_DOWNLOAD_TASKS: &str = "
CREATE TABLE IF NOT EXISTS download_tasks (
    id TEXT PRIMARY KEY NOT NULL,
    book_url TEXT NOT NULL DEFAULT '',
    chapter_url TEXT NOT NULL DEFAULT '',
    chapter_title TEXT NOT NULL DEFAULT '',
    chapter_index INTEGER NOT NULL DEFAULT 0,
    status INTEGER NOT NULL DEFAULT 0,
    progress REAL NOT NULL DEFAULT 0.0,
    priority INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL DEFAULT 0,
    completed_at INTEGER,
    error TEXT,
    fail_count INTEGER NOT NULL DEFAULT 0,
    last_retry_at INTEGER,
    next_retry_at INTEGER
);
";

/// highlights 表（v99 最终形态，对齐 Room schema 99.json）
///
/// 正文高亮记录：主键为 time（Unix 毫秒），bookUrl/chapterUrl 定位高亮所属书籍与章节。
pub const CREATE_HIGHLIGHTS: &str = "
CREATE TABLE IF NOT EXISTS highlights (
    time INTEGER NOT NULL,
    bookUrl TEXT NOT NULL DEFAULT '',
    chapterUrl TEXT NOT NULL DEFAULT '',
    bookName TEXT NOT NULL,
    bookAuthor TEXT NOT NULL,
    chapterIndex INTEGER NOT NULL,
    chapterPos INTEGER NOT NULL,
    chapterPosEnd INTEGER NOT NULL,
    layoutTitleLength INTEGER NOT NULL DEFAULT -1,
    chapterName TEXT NOT NULL,
    bookText TEXT NOT NULL,
    style TEXT NOT NULL,
    note TEXT NOT NULL,
    PRIMARY KEY(time)
);
CREATE INDEX IF NOT EXISTS index_highlights_bookUrl ON highlights (bookUrl);
";

/// highlightRules 表（对齐 Room schema 113.json：v101 增 uuid、v109 增 group）
///
/// 自动高亮规则：支持正则/普通文本匹配，scope 限定生效书籍范围；
/// uuid 为规则身份（唯一索引，导入按其去重，原版 DatabaseMigrations v100→101），
/// applyToBody 控制正文侧匹配（applyToTitle 控制标题侧，双开关缺一会把
/// 标题规则错误应用到正文，对齐原版 HighlightRule.kt:38-40）；
/// `"group"` 为规则分组（v114 补齐，原版 `HighlightRule.group`，
/// `@ColumnInfo(defaultValue = "")` / DDL `TEXT DEFAULT ''`）。
pub const CREATE_HIGHLIGHT_RULES: &str = "
CREATE TABLE IF NOT EXISTS highlightRules (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    uuid TEXT NOT NULL DEFAULT '',
    name TEXT NOT NULL,
    pattern TEXT NOT NULL,
    isRegex INTEGER NOT NULL,
    scope TEXT,
    isEnabled INTEGER NOT NULL,
    style TEXT NOT NULL,
    sortOrder INTEGER NOT NULL,
    timeoutMillisecond INTEGER NOT NULL,
    \"group\" TEXT DEFAULT '',
    applyToTitle INTEGER NOT NULL DEFAULT 0,
    applyToBody INTEGER NOT NULL DEFAULT 1
);
CREATE UNIQUE INDEX IF NOT EXISTS index_highlightRules_uuid
    ON highlightRules(uuid);
";

/// servers 表（v112，逐列对齐原版 Room v104.json `servers`）
///
/// 原版 `data/entities/Server.kt`：`id` 主键（默认 `System.currentTimeMillis()`）、
/// `name`、`type`（枚举 `WEBDAV`）、`config`（WebDavConfig JSON 字符串，可空）、
/// `sortNumber`。Room createSql 无 DEFAULT 子句，此处保持一致。
pub const CREATE_SERVERS: &str = "
CREATE TABLE IF NOT EXISTS servers (
    id INTEGER NOT NULL,
    name TEXT NOT NULL,
    type TEXT NOT NULL,
    config TEXT,
    sortNumber INTEGER NOT NULL,
    PRIMARY KEY(id)
);
";

/// 索引定义
pub const INDEXES: &str = "
CREATE UNIQUE INDEX IF NOT EXISTS index_books_name_author ON books (name, author);
CREATE INDEX IF NOT EXISTS index_book_sources_bookSourceUrl ON book_sources (bookSourceUrl);
CREATE INDEX IF NOT EXISTS index_chapters_bookUrl ON chapters (bookUrl);
CREATE UNIQUE INDEX IF NOT EXISTS index_chapters_bookUrl_index ON chapters (bookUrl, \"index\");
CREATE INDEX IF NOT EXISTS index_replace_rules_id ON replace_rules (id);
-- v113：阅读记录快照索引（原版 schema 113.json index_readRecord_snapshot，
-- lastRead 降序；承载「按显示书名/作者 + 最后阅读」的列表查询与恢复合并）
CREATE INDEX IF NOT EXISTS index_readRecord_snapshot ON readRecord
    (displayBookName ASC, displayAuthor ASC, lastRead DESC, deviceId ASC, bookName ASC, author ASC);
CREATE INDEX IF NOT EXISTS index_readRecord_bookName_author ON readRecord (bookName, author);
";

/// highlight_tag_rules 表（v121，批3 高亮标签规则，契约 §2.57）
///
/// 逐列对齐参考版 `data/entities/HighlightTagRule.kt`（Room 表
/// `highlight_tag_rules`）：`id`/`title`/`pattern`/`enabled`/`order`。
///
/// **id 口径差异（契约已登记）**：参考版实体默认 id 为
/// `System.currentTimeMillis()`，我方沿用 `highlightRules`/`replace_rules`
/// 的 `INTEGER PRIMARY KEY AUTOINCREMENT` 自增主键惯例（id=0 表示新增）。
/// `enabled` 默认 1（参考版实体默认 `true`）；`"order"` 为 SQLite 关键字
/// 列名，DDL/查询须加双引号。
pub const CREATE_HIGHLIGHT_TAG_RULES: &str = "
CREATE TABLE IF NOT EXISTS highlight_tag_rules (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    title TEXT NOT NULL DEFAULT '',
    pattern TEXT NOT NULL DEFAULT '',
    enabled INTEGER NOT NULL DEFAULT 1,
    \"order\" INTEGER NOT NULL DEFAULT 0
);
";

/// tag_group_rules 表（v121，批3 标签分组规则，契约 §2.58）
///
/// 逐列对齐参考版 `data/entities/TagGroupRule.kt`（Room 表
/// `tag_group_rules`）：`id`/`pattern`/`groupName`/`order`。参考版实体
/// **无 enabled**（全部规则参与归组），此处保持一致。id 口径差异同
/// [`CREATE_HIGHLIGHT_TAG_RULES`]（自增主键惯例）。
pub const CREATE_TAG_GROUP_RULES: &str = "
CREATE TABLE IF NOT EXISTS tag_group_rules (
    id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    pattern TEXT NOT NULL DEFAULT '',
    groupName TEXT NOT NULL DEFAULT '',
    \"order\" INTEGER NOT NULL DEFAULT 0
);
";
