//! 数据模型模块

pub mod book;
pub mod book_chapter;
pub mod book_character;
pub mod book_marking;
pub mod book_source;
pub mod book_source_check_state;
pub mod download_task;
pub mod highlight;
pub mod misc;
pub mod rss_source;
pub mod rule;
pub(crate) mod serde_utils;
pub mod tag_rule;

pub use book::book_type;
pub use book::{Book, ReadConfig};
pub use book_chapter::BookChapter;
pub use book_character::BookCharacter;
pub use book_marking::BookMarking;
pub use book_source::book_source_type;
pub use book_source::BookSource;
pub use book_source_check_state::{check_status as book_source_check_status, BookSourceCheckState};
pub use download_task::{DownloadStatus, DownloadTask};
pub use highlight::{BookHighlight, HighlightRule};
pub use rss_source::RssSource;

pub use rule::{
    row_ui_type, BookInfoRule, BookListRule, ContentRule, ExploreKind, ExploreRule, FlexChildStyle,
    ReviewRule, RowUi, SearchRule, TocRule,
};

pub use misc::{
    AutoTaskRule, BookCacheInfo, BookChapterReview, BookGroup, BookProgress, BookSourcePart,
    Bookmark, Cache, Cookie, DictRule, HttpTts, KeyboardAssist, ReadRecord, ReadRecordShow,
    ReplaceBook, ReplaceRule, RssArticle, RssReadRecord, RssStar, RuleSub, SearchBook,
    SearchKeyword, Server, ServerType, TxtTocRule, WebDavConfig,
};

pub use tag_rule::{
    book_display_tag_list, compile_tag_pattern, parse_highlighted_tags, HighlightTagRule,
    HighlightedTagGroup, TagGroupRule, TagHighlightEvaluation, TagPattern,
};
