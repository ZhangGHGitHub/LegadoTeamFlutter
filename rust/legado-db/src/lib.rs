//! legado-db: 数据库层（基于 rusqlite）
//!
//! 提供完整的 SQLite 数据库访问能力，包括：
//!
//! - [`connection`] — 连接管理与 PRAGMA 配置（含自动迁移）
//! - [`schema`] — 全量表结构 DDL（v114，29 张表）
//! - [`repository`] — Repository 模式的数据访问层（29 个 Repository）
//! - [`migration`] — 基于版本号的增量迁移框架（MigrationRegistry）
//! - [`import`] — Room JSON 数据导入工具
//! - [`default_data`] — 默认数据导入（JSON 格式）
//! - [`app_config`] — 正文净化等跨进程共享配置（caches `config:` 键）
//!
//! # Examples
//!
//! ```rust
//! use legado_db::init_in_memory_database;
//!
//! // 初始化内存数据库（用于测试）
//! let db = init_in_memory_database().unwrap();
//! let conn = db.connection();
//!
//! // 执行查询
//! let count: i64 = conn
//!     .query_row("SELECT COUNT(*) FROM books", [], |row| row.get(0))
//!     .unwrap_or(0);
//! assert_eq!(count, 0);
//! ```

pub mod app_config;
pub mod connection;
pub mod default_data;
pub mod import;
pub mod migration;
pub mod repository;
pub mod rule_big_data;
pub mod rule_sub_apply;
pub mod schema;

pub use connection::Database;
pub use import::RoomImporter;
pub use migration::MigrationRegistry;
pub use repository::auto_task_repository::AutoTaskRepository;
pub use repository::book_chapter_repository::BookChapterRepository;
pub use repository::book_character_repository::{
    clamp_limit as book_character_clamp_limit, BookCharacterRepository,
    DEFAULT_LIST_LIMIT as BOOK_CHARACTER_DEFAULT_LIST_LIMIT,
    MAX_LIST_LIMIT as BOOK_CHARACTER_MAX_LIST_LIMIT,
};
pub use repository::book_group_repository::{BookGroup, BookGroupRepository};
pub use repository::book_marking_repository::BookMarkingRepository;
pub use repository::book_memo_repository::{BookMemo, BookMemoRepository};
pub use repository::book_repository::{delete_book_with_memos, BookRepository};
pub use repository::book_source_check_state_repository::{
    BookSourceCheckStateRepository, BOOK_SOURCE_QUERY_CHUNK_SIZE,
};
pub use repository::book_source_repository::BookSourceRepository;
pub use repository::bookmark_repository::BookmarkRepository;
pub use repository::cache_book_repository::CacheBookRepository;
pub use repository::cache_repository::CacheRepository;
pub use repository::cookie_repository::CookieRepository;
pub use repository::cover_rule_repository::{CoverRule, CoverRuleRepository};
pub use repository::dict_rule_repository::{default_dict_rules, DictRule, DictRuleRepository};
pub use repository::download_task_repository::DownloadTaskRepository;
pub use repository::highlight_repository::HighlightRepository;
pub use repository::highlight_rule_repository::HighlightRuleRepository;
pub use repository::highlight_tag_rule_repository::HighlightTagRuleRepository;
pub use repository::http_tts_repository::{HttpTts, HttpTtsRepository};
pub use repository::keyboard_assist_repository::{KeyboardAssist, KeyboardAssistRepository};
pub use repository::read_record_repository::{
    decode_read_record_authors, merge_restored_read_record, normalize_read_record_identity,
    ReadRecord, ReadRecordDetail, ReadRecordRepository, ReadRecordSession,
    CONTINUOUS_READ_SESSION_GAP_MS,
};
pub use repository::replace_rule_repository::ReplaceRuleRepository;
pub use repository::review_repository::ReviewRepository;
pub use repository::rss_article_repository::{RssArticleRecord, RssArticleRepository};
pub use repository::rss_read_record_repository::{
    RssReadRecordMeta, RssReadRecordRepository, RssReadRecordRow,
};
pub use repository::rss_source_repository::RssSourceRepository;
pub use repository::rss_star_repository::{RssStarRecord, RssStarRepository};
pub use repository::rule_sub_repository::{RuleSubRecord, RuleSubRepository};
pub use repository::search_book_repository::SearchBookRepository;
pub use repository::search_keyword_repository::SearchKeywordRepository;
pub use repository::server_repository::{
    ServerRepository, DEFAULT_WEBDAV_SERVER_ID, DEFAULT_WEBDAV_SERVER_NAME,
};
pub use repository::tag_group_applier::{
    apply_tag_group_rules_to_all, apply_tag_group_rules_to_all_tx, apply_tag_group_rules_to_book,
    apply_tag_group_rules_to_book_tx, compute_book_group_mask,
};
pub use repository::tag_group_rule_repository::TagGroupRuleRepository;
pub use repository::txt_toc_rule_repository::{TxtTocRuleRecord, TxtTocRuleRepository};
pub use rule_sub_apply::{apply_rule_subscription, RuleSubApplyOutcome};
pub use schema::SCHEMA_VERSION;

use legado_core::LegadoResult;

/// 初始化数据库：打开连接 → 自动迁移 → 返回 Database 实例
///
/// 注意：Database::open 已内置自动迁移，此函数为向后兼容保留。
pub fn init_database(path: &str) -> LegadoResult<Database> {
    Database::open(path)
}

/// 初始化内存数据库（用于测试）
pub fn init_in_memory_database() -> LegadoResult<Database> {
    Database::open_in_memory()
}
