//! ReadRecord Repository - readRecord 表 CRUD（schema v113）
//!
//! v113 起主键为 `(deviceId, bookName, author)`（对齐原版 Room schema 113.json）：
//! 同设备同名书按作者分行记录，写入侧**不再合并作者**。历史遗留的合并作者串
//! （`\u{1E}authors:[...]`，旧版「同书不同作者共用一条记录」的产物）在迁移时
//! 原样保留，仅由 [`decode_read_record_authors`] 解码用于展示/搜索标识。

use chrono::{Datelike, Local, TimeZone};
use rusqlite::{params, Connection, OptionalExtension, Row};
use serde::{Deserialize, Serialize};

use legado_core::models::Book;
use legado_core::{LegadoError, LegadoResult};

/// 旧合并作者串前缀（仅解码历史数据，写入侧不再产生）
const AUTHORS_PREFIX: &str = "\u{1E}authors:";

/// 连续阅读会话合并阈值（20 分钟，对齐参考版
/// `ReadRecordSession.kt:7` `CONTINUOUS_READ_SESSION_GAP_MILLIS`）
pub const CONTINUOUS_READ_SESSION_GAP_MS: i64 = 20 * 60 * 1000;

/// readRecord 全列（顺序与建表语句一致，供 SELECT/INSERT 复用）
const COLUMNS: &str = "deviceId, bookName, author, readTime, lastRead, lastChapterTitle, \
                       lastChapterIndex, lastChapterPos, coverUrl, resolvedAuthor, \
                       displayBookName, displayAuthor, metadataEditedAt";

/// 阅读记录（13 字段，对齐原版 Room v113 `ReadRecord` 实体）
///
/// serde 键名对齐 Room 列/原版备份 `readRecord.json`（camelCase）；`alias` 兼容
/// 历史备份的 snake_case 旧键（备份格式 v1 时期由仓库结构体无 rename 直出，
/// `device_id`/`book_name`/`read_time`/`last_read` 四键），恢复时双形态均可解析。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReadRecord {
    /// 设备标识（单设备模型下本机固定空串）
    #[serde(default, rename = "deviceId", alias = "device_id")]
    pub device_id: String,
    #[serde(default, rename = "bookName", alias = "book_name")]
    pub book_name: String,
    /// 作者（v113 起为物理主键的一部分；旧合并串原样保留）
    #[serde(default)]
    pub author: String,
    #[serde(default, rename = "readTime", alias = "read_time")]
    pub read_time: i64,
    /// 最后阅读时间（毫秒时间戳）
    #[serde(default, rename = "lastRead", alias = "last_read")]
    pub last_read: i64,
    /// 最后阅读章节标题快照（书架删除后仍可展示）
    #[serde(default, rename = "lastChapterTitle")]
    pub last_chapter_title: Option<String>,
    /// 最后阅读章节索引快照（-1 表示未知）
    #[serde(default = "default_chapter_index", rename = "lastChapterIndex")]
    pub last_chapter_index: i32,
    /// 最后阅读章节内位置快照
    #[serde(default, rename = "lastChapterPos")]
    pub last_chapter_pos: i32,
    /// 封面 URL 快照（本地缓存路径或网络 URL）
    #[serde(default, rename = "coverUrl")]
    pub cover_url: Option<String>,
    /// 旧备份中作者为空时还原出的作者（保持空白作者账户稳定）
    #[serde(default, rename = "resolvedAuthor")]
    pub resolved_author: Option<String>,
    /// 显示书名（用户编辑后的展示值；空串回退 bookName）
    #[serde(default, rename = "displayBookName")]
    pub display_book_name: String,
    /// 显示作者（用户编辑后的展示值；空串回退 author/resolvedAuthor）
    #[serde(default, rename = "displayAuthor")]
    pub display_author: String,
    /// 显示元数据最后编辑时间（毫秒；0 表示未编辑，恢复时按物理键派生显示值）
    #[serde(default, rename = "metadataEditedAt")]
    pub metadata_edited_at: i64,
}

/// `lastChapterIndex` 的 serde 默认值（对齐原版实体 `-1`）
fn default_chapter_index() -> i32 {
    -1
}

/// 阅读记录逐书逐日明细（对齐参考版 `ReadRecordDetail.kt:7-30`，schema v123）
///
/// 主键 `(deviceId, bookName, bookAuthor, date)`；`read_time` 为当天阅读时长
/// （毫秒），`read_words` 为当天阅读字数（我方口径：章节真实字数），
/// `first_read_time`/`last_read_time` 为当天首次/最后一次阅读时间（毫秒）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadRecordDetail {
    #[serde(default)]
    pub device_id: String,
    #[serde(default)]
    pub book_name: String,
    #[serde(default)]
    pub book_author: String,
    #[serde(default)]
    pub date: String,
    #[serde(default)]
    pub read_time: i64,
    #[serde(default)]
    pub read_words: i64,
    #[serde(default)]
    pub first_read_time: i64,
    #[serde(default)]
    pub last_read_time: i64,
}

/// 阅读会话（对齐参考版 `ReadRecordSession.kt:9-47`，schema v123）
///
/// `id` 为自增主键；`book_url` 为副本归属（空串表示历史未归属会话）；
/// `start_time`/`end_time` 为会话起止毫秒时间戳；`words` 为本次会话累计字数
/// （我方口径：章节真实字数；参考版存章节序号近似）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadRecordSession {
    #[serde(default)]
    pub id: i64,
    #[serde(default)]
    pub device_id: String,
    #[serde(default)]
    pub book_name: String,
    #[serde(default)]
    pub book_author: String,
    #[serde(default)]
    pub book_url: String,
    #[serde(default)]
    pub start_time: i64,
    #[serde(default)]
    pub end_time: i64,
    #[serde(default)]
    pub words: i64,
}

/// 归一阅读记录身份（对齐参考版 `ReadRecordIdentity.kt`）
///
/// 折叠连续空白（含 Unicode 空白/分隔符）为单个空格并去除首尾空白；空串保持
/// 空串（表示确实未知作者）。
pub fn normalize_read_record_identity(value: &str) -> String {
    value.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// 会话按本地自然日拆分后的单日片段
struct SessionDaySegment {
    /// 本地日期 `YYYY-MM-DD`
    date: String,
    /// 本日段时长（毫秒）
    duration: i64,
    /// 本日段开始（毫秒）
    segment_start: i64,
    /// 本日段结束（毫秒，次日零点或会话结束）
    segment_end: i64,
}

/// 取下一个本地自然日零点的毫秒时间戳（DST 跳过零点时回退到 01:00）
fn next_local_midnight_ms(date: chrono::NaiveDate, cursor_ms: i64) -> i64 {
    let Some(next_date) = date.succ_opt() else {
        return cursor_ms + 24 * 60 * 60 * 1000;
    };
    let midnight = next_date
        .and_hms_opt(0, 0, 0)
        .and_then(|naive| Local.from_local_datetime(&naive).earliest());
    if let Some(dt) = midnight {
        return dt.timestamp_millis();
    }
    // 极端时区（DST 跳过零点）：取当日 01:00，保证循环有进展
    next_date
        .and_hms_opt(1, 0, 0)
        .and_then(|naive| Local.from_local_datetime(&naive).earliest())
        .map(|dt| dt.timestamp_millis())
        .unwrap_or(cursor_ms + 24 * 60 * 60 * 1000)
}

/// 把会话按本地时区自然日午夜拆分为逐日片段（对齐参考版 `durationByDate`
/// 与 `boundsOnDate`）
fn split_session_by_local_date(start_ms: i64, end_ms: i64) -> LegadoResult<Vec<SessionDaySegment>> {
    if end_ms <= start_ms {
        return Ok(Vec::new());
    }
    let mut cursor = start_ms;
    let mut segments = Vec::new();
    while cursor < end_ms {
        let local = Local.timestamp_millis_opt(cursor).single().ok_or_else(|| {
            LegadoError::Database(format!("阅读会话时间戳无法解析为本地时间: {cursor}"))
        })?;
        let date = local.date_naive();
        let next_midnight = next_local_midnight_ms(date, cursor);
        let segment_end = end_ms.min(next_midnight);
        if segment_end <= cursor {
            // 防御：理论上不会发生；避免异常时区导致死循环
            return Err(LegadoError::Database(format!(
                "阅读会话跨日拆分无进展: cursor={cursor}, end={end_ms}"
            )));
        }
        segments.push(SessionDaySegment {
            date: format!("{:04}-{:02}-{:02}", date.year(), date.month(), date.day()),
            duration: segment_end - cursor,
            segment_start: cursor,
            segment_end,
        });
        cursor = segment_end;
    }
    Ok(segments)
}

impl Default for ReadRecord {
    fn default() -> Self {
        Self {
            device_id: String::new(),
            book_name: String::new(),
            author: String::new(),
            read_time: 0,
            last_read: 0,
            last_chapter_title: None,
            last_chapter_index: -1,
            last_chapter_pos: 0,
            cover_url: None,
            resolved_author: None,
            display_book_name: String::new(),
            display_author: String::new(),
            metadata_edited_at: 0,
        }
    }
}

impl ReadRecord {
    /// 归一显示元数据（对齐上游 `ReadRecord.withDisplayMetadata`）
    ///
    /// - `metadata` 有编辑（`metadataEditedAt > 0`）且不旧于当前记录 → 采用其显示值；
    /// - 否则若当前已有编辑 → 保留当前显示值；
    /// - 都未编辑过 → 按物理键派生：`displayBookName = bookName`，
    ///   `displayAuthor = author`（为空时回落 `resolvedAuthor`）。
    pub fn with_display_metadata(mut self, metadata: Option<&Self>) -> Self {
        let edited = metadata.filter(|m| {
            m.metadata_edited_at > 0 && m.metadata_edited_at >= self.metadata_edited_at
        });
        let (book, author, edited_at) = match edited {
            Some(source) => (
                source.display_book_name.clone(),
                source.display_author.clone(),
                source.metadata_edited_at,
            ),
            None if self.metadata_edited_at > 0 => (
                self.display_book_name.clone(),
                self.display_author.clone(),
                self.metadata_edited_at,
            ),
            None => (
                self.book_name.clone(),
                if self.author.is_empty() {
                    self.resolved_author.clone().unwrap_or_default()
                } else {
                    self.author.clone()
                },
                0,
            ),
        };
        self.display_book_name = book;
        self.display_author = author;
        self.metadata_edited_at = edited_at;
        self
    }
}

/// 解码 author 列值为作者列表（对齐上游 `ReadRecordAuthors.decode`）
///
/// - 空白值返回空列表（上游返回 {""}，合并/匹配时会被非空过滤，等价）；
/// - 无前缀视为单一作者；
/// - 前缀后 JSON 解析失败时返回空列表（上游 getOrNull 后同样被过滤）。
///
/// 公开供上层构建阅读记录索引使用（如搜索结果阅读记录标识，
/// 对齐上游 `ReadRecordIndex.of` 对 author 列的解码）。
pub fn decode_read_record_authors(value: &str) -> Vec<String> {
    if value.trim().is_empty() {
        return Vec::new();
    }
    if let Some(json) = value.strip_prefix(AUTHORS_PREFIX) {
        serde_json::from_str::<Vec<String>>(json)
            .map(|arr| {
                let mut out: Vec<String> = Vec::new();
                for a in arr {
                    // 保持插入顺序并去重（上游 linkedSetOf 语义）
                    if !a.trim().is_empty() && !out.contains(&a) {
                        out.push(a);
                    }
                }
                out
            })
            .unwrap_or_default()
    } else {
        vec![value.to_string()]
    }
}

/// 恢复合并（对齐上游 `mergeRestoredReadRecord`，`ReadRecordMerge.kt`）
///
/// `current` 为库内同主键记录（物理键 `deviceId/bookName/author` 相同）：
/// - 章节快照取 `lastRead` 较新者（其无快照时回退另一侧）；
/// - `readTime`：本机记录取两侧最大（防旧备份回滚时长），他机记录以传入为准；
/// - `lastRead` 取两侧最大；`coverUrl` 取较新者非空值，否则回退另一侧；
/// - `resolvedAuthor` 优先保留库内值；显示元数据按 `metadataEditedAt` 选择。
pub fn merge_restored_read_record(
    current: Option<&ReadRecord>,
    incoming: &ReadRecord,
    local_device: bool,
) -> ReadRecord {
    let Some(current) = current else {
        return incoming.clone().with_display_metadata(None);
    };
    // 物理键不同（调用方按主键查找，理论不会发生）：直接采用传入记录
    if current.device_id != incoming.device_id
        || current.book_name != incoming.book_name
        || current.author != incoming.author
    {
        return incoming.clone().with_display_metadata(None);
    }

    let (latest, previous) = if incoming.last_read >= current.last_read {
        (incoming, current)
    } else {
        (current, incoming)
    };
    let chapter = if latest.last_chapter_index >= 0
        || latest
            .last_chapter_title
            .as_deref()
            .is_some_and(|title| !title.trim().is_empty())
    {
        latest
    } else {
        previous
    };
    let cover_url = latest
        .cover_url
        .as_deref()
        .filter(|url| !url.trim().is_empty())
        .map(str::to_string)
        .or_else(|| previous.cover_url.clone());

    let mut merged = incoming.clone();
    merged.read_time = if local_device {
        current.read_time.max(incoming.read_time)
    } else {
        incoming.read_time
    };
    merged.last_read = current.last_read.max(incoming.last_read);
    merged.last_chapter_title = chapter.last_chapter_title.clone();
    merged.last_chapter_index = chapter.last_chapter_index;
    merged.last_chapter_pos = chapter.last_chapter_pos;
    merged.cover_url = cover_url;
    merged.resolved_author = current
        .resolved_author
        .clone()
        .or_else(|| incoming.resolved_author.clone());
    merged.with_display_metadata(Some(current))
}

/// 行 → 记录
fn record_from_row(row: &Row<'_>) -> rusqlite::Result<ReadRecord> {
    Ok(ReadRecord {
        device_id: row.get(0)?,
        book_name: row.get(1)?,
        author: row.get(2)?,
        read_time: row.get(3)?,
        last_read: row.get(4)?,
        last_chapter_title: row.get(5)?,
        last_chapter_index: row.get(6)?,
        last_chapter_pos: row.get(7)?,
        cover_url: row.get(8)?,
        resolved_author: row.get(9)?,
        display_book_name: row.get(10)?,
        display_author: row.get(11)?,
        metadata_edited_at: row.get(12)?,
    })
}

/// 阅读记录数据访问层
pub struct ReadRecordRepository<'a> {
    conn: &'a Connection,
}

impl<'a> ReadRecordRepository<'a> {
    pub fn new(conn: &'a Connection) -> Self {
        Self { conn }
    }

    /// 本机 deviceId（Rust 侧单设备固定空串）
    pub const LOCAL_DEVICE_ID: &'static str = "";

    /// 添加/更新阅读记录（FFI 既有签名：只带书名与时长）
    ///
    /// 定位该书的「主记录」后只更新其 `readTime`：
    /// 优先 `author = ''` 的旧式本机记录，其次 `lastRead` 最新的一行。
    /// 不存在的书按本机空作者新建（`author=''`）。快照/显示字段保持不变。
    pub fn upsert(&self, book_name: &str, read_time: i64) -> LegadoResult<()> {
        match self.primary_record(book_name)? {
            Some(existing) => {
                self.conn
                    .execute(
                        "UPDATE readRecord SET readTime = ?1
                         WHERE deviceId = ?2 AND bookName = ?3 AND author = ?4",
                        params![
                            read_time,
                            existing.device_id,
                            existing.book_name,
                            existing.author
                        ],
                    )
                    .map_err(|e| LegadoError::Database(format!("更新阅读记录失败: {e}")))?;
            }
            None => self.insert_local_row(book_name, "", read_time)?,
        }
        Ok(())
    }

    /// 添加/更新阅读记录（全字段版，覆盖 deviceId/author/lastRead）
    ///
    /// 主键冲突时只更新 `readTime/lastRead`，**保留**章节快照/封面/显示元数据
    /// （旧实现用 INSERT OR REPLACE 会把 v113 新列清空，每次保存阅读进度即丢快照）。
    pub fn upsert_full(
        &self,
        device_id: &str,
        book_name: &str,
        author: &str,
        read_time: i64,
        last_read: i64,
    ) -> LegadoResult<()> {
        self.conn
            .execute(
                "INSERT INTO readRecord
                 (deviceId, bookName, author, readTime, lastRead, displayBookName, displayAuthor)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?2, CASE WHEN ?3 = '' THEN '' ELSE ?3 END)
                 ON CONFLICT(deviceId, bookName, author) DO UPDATE SET
                   readTime = excluded.readTime,
                   lastRead = excluded.lastRead",
                params![device_id, book_name, author, read_time, last_read],
            )
            .map_err(|e| LegadoError::Database(format!("更新阅读记录失败: {e}")))?;
        Ok(())
    }

    /// 新增/更新本机某作者记录（按新主键 upsert，不做作者合并）
    ///
    /// 主键冲突时只更新 `readTime`，保留 `lastRead` 与快照字段。
    pub fn insert_with_author(
        &self,
        book_name: &str,
        author: &str,
        read_time: i64,
    ) -> LegadoResult<()> {
        self.insert_local_row(book_name, author, read_time)
    }

    /// 本机记录 upsert（仅 `readTime`，保留其余列）
    fn insert_local_row(&self, book_name: &str, author: &str, read_time: i64) -> LegadoResult<()> {
        self.conn
            .execute(
                "INSERT INTO readRecord
                 (deviceId, bookName, author, readTime, displayBookName, displayAuthor)
                 VALUES ('', ?1, ?2, ?3, ?1, ?2)
                 ON CONFLICT(deviceId, bookName, author) DO UPDATE SET
                   readTime = excluded.readTime",
                params![book_name, author, read_time],
            )
            .map_err(|e| LegadoError::Database(format!("更新阅读记录失败: {e}")))?;
        Ok(())
    }

    /// 备份恢复写入（对齐原版 `Restore.kt` + `mergeRestoredReadRecord`）
    ///
    /// 按物理主键 `(deviceId, bookName, author)` 查找库内记录：
    /// 无同键记录 → 直接整行写入；有 → 按 [`merge_restored_read_record`] 合并后
    /// 整行 REPLACE。`local_device = deviceId == ''`（Rust 单设备模型）。
    ///
    /// 供备份恢复使用；不触碰 readRecordDaily 热力图聚合面（恢复不产生阅读时长）。
    pub fn upsert_restore(&self, record: &ReadRecord) -> LegadoResult<()> {
        let current = self.get_by_pk(&record.device_id, &record.book_name, &record.author)?;
        let merged = merge_restored_read_record(
            current.as_ref(),
            record,
            record.device_id == Self::LOCAL_DEVICE_ID,
        );
        self.write_row(&merged)
    }

    /// 整行写入（13 列，主键冲突时整行替换）
    pub fn write_row(&self, record: &ReadRecord) -> LegadoResult<()> {
        self.conn
            .execute(
                "INSERT OR REPLACE INTO readRecord
                 (deviceId, bookName, author, readTime, lastRead, lastChapterTitle,
                  lastChapterIndex, lastChapterPos, coverUrl, resolvedAuthor,
                  displayBookName, displayAuthor, metadataEditedAt)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)",
                params![
                    record.device_id,
                    record.book_name,
                    record.author,
                    record.read_time,
                    record.last_read,
                    record.last_chapter_title,
                    record.last_chapter_index,
                    record.last_chapter_pos,
                    record.cover_url,
                    record.resolved_author,
                    record.display_book_name,
                    record.display_author,
                    record.metadata_edited_at
                ],
            )
            .map_err(|e| LegadoError::Database(format!("写入阅读记录失败: {e}")))?;
        Ok(())
    }

    /// 按完整主键 `(deviceId, bookName, author)` 查询记录
    pub fn get_by_pk(
        &self,
        device_id: &str,
        book_name: &str,
        author: &str,
    ) -> LegadoResult<Option<ReadRecord>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM readRecord
             WHERE deviceId = ?1 AND bookName = ?2 AND author = ?3"
        );
        let mut stmt = self
            .conn
            .prepare(&sql)
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;
        let record = stmt
            .query_row(params![device_id, book_name, author], record_from_row)
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;
        Ok(record)
    }

    /// 该书的「主记录」：同书多作者时优先 `author = ''` 的旧式本机行，
    /// 其次 `lastRead` 最新者（无匹配返回 `None`）
    fn primary_record(&self, book_name: &str) -> LegadoResult<Option<ReadRecord>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM readRecord WHERE bookName = ?1
             ORDER BY (author = '') DESC, lastRead DESC, readTime DESC
             LIMIT 1"
        );
        let mut stmt = self
            .conn
            .prepare(&sql)
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;
        let record = stmt
            .query_row(params![book_name], record_from_row)
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;
        Ok(record)
    }

    /// 更新指定书籍主记录的最后阅读时间（lastRead 列）
    pub fn update_last_read(&self, book_name: &str, last_read: i64) -> LegadoResult<bool> {
        let Some(existing) = self.primary_record(book_name)? else {
            return Ok(false);
        };
        let affected = self
            .conn
            .execute(
                "UPDATE readRecord SET lastRead = ?1
                 WHERE deviceId = ?2 AND bookName = ?3 AND author = ?4",
                params![
                    last_read,
                    existing.device_id,
                    existing.book_name,
                    existing.author
                ],
            )
            .map_err(|e| LegadoError::Database(format!("更新 lastRead 失败: {e}")))?;
        Ok(affected > 0)
    }

    /// 提交一次阅读会话（事务），对齐参考版 `ReadRecordRepository.saveReadSession`
    ///
    /// 流程（参考版 `ReadRecordRepository.kt:359-417`）：
    /// 1. 非法会话（`endTime <= startTime`）跳过，返回 `false`；
    /// 2. 书级 `disableReadRecord` 为真时跳过（不写会话/明细）；
    /// 3. 书名/作者按参考版 `ReadRecordIdentity` 空白折叠归一化；
    /// 4. 同一本书已存在覆盖该段区间的会话（开始时间不晚于本段开始、结束
    ///    时间不早于本段结束）则幂等跳过（兼容两次会话合并后的重复提交）；
    /// 5. 与同书同副本最近会话间隔 ≤20 分钟时并入同一会话（`endTime` 取新结束、
    ///    `words` 累加），否则插入新会话；
    /// 6. 按本地时区自然日拆分时长，逐日累加 `readRecordDetail`（`readWords`
    ///    只计入会话开始日期；`firstReadTime/lastReadTime` 取本日段起止）。
    ///
    /// **本方法只写 `readRecordSession` 与 `readRecordDetail` 两张新表**：
    /// 不读写既有 `readRecord`（累计总时长/最后阅读时间），也不改动
    /// `readRecordDaily`（全库按日秒数）。这两项仍由既有 `putReadRecord`
    /// 写路径（Dart `_upReadTime` → `read_record_upsert`）独家维护——原有写路径
    /// 以「累计绝对值覆盖」更新 `readRecord.readTime`，会话若再按增量累加，
    /// 两者会互相覆盖/重复计量，故此处彻底不碰。
    ///
    /// 两条已确定的口径：
    /// - 会话字数只计入会话开始那一天（跨零点时后续日期 `readWords` 记 0），
    ///   与参考版一致；
    /// - 间隔 20 分钟以内的相邻会话在写入时合并为同一个会话并把字数相加。
    ///   参考版是在展示时合并、不累加字数（它记录的是章节序号）；我方记录的是
    ///   章节真实字数，故合并时累加。
    ///
    /// 返回 `true` 表示实际写入（新会话或并入既有会话），`false` 表示跳过/重复。
    pub fn save_read_session(&self, session: &ReadRecordSession) -> LegadoResult<bool> {
        if session.end_time <= session.start_time {
            return Ok(false);
        }
        let book_name = normalize_read_record_identity(&session.book_name);
        let book_author = normalize_read_record_identity(&session.book_author);
        let device_id = session.device_id.clone();
        let book_url = session.book_url.clone();

        // 书级开关守卫（参考版 saveReadSession:363-368）：只跳过这本书的写入
        let trimmed_url = book_url.trim();
        if !trimmed_url.is_empty() {
            let disabled: Option<i64> = self
                .conn
                .query_row(
                    "SELECT disableReadRecord FROM books WHERE bookUrl = ?1",
                    params![trimmed_url],
                    |row| row.get(0),
                )
                .optional()
                .map_err(|e| LegadoError::Database(format!("查询书籍阅读记录开关失败: {e}")))?;
            if disabled.unwrap_or(0) != 0 {
                return Ok(false);
            }
        }

        crate::connection::in_transaction(self.conn, "提交阅读会话", |conn| {
            // 1) 幂等去重：同一本书已存在覆盖该段区间的会话（开始时间不晚于
            //    本段开始、结束时间不早于本段结束）即视为重复，直接跳过——
            //    两次会话合并为一条记录后，再提交其中任意一段也不会新增记录
            //    或重复累加逐日明细。
            let existing_id: Option<i64> = conn
                .query_row(
                    "SELECT id FROM readRecordSession
                     WHERE deviceId = ?1 AND bookName = ?2 AND bookAuthor = ?3
                       AND bookUrl = ?4 AND startTime <= ?5 AND endTime >= ?6
                     LIMIT 1",
                    params![
                        device_id,
                        book_name,
                        book_author,
                        book_url,
                        session.start_time,
                        session.end_time
                    ],
                    |row| row.get(0),
                )
                .optional()
                .map_err(|e| LegadoError::Database(format!("查询阅读会话失败: {e}")))?;
            if existing_id.is_some() {
                return Ok(false);
            }

            // 2) 连续会话合并（20 分钟以内并入同一会话）或插入新会话
            let latest: Option<(i64, i64, i64)> = conn
                .query_row(
                    "SELECT id, endTime, words FROM readRecordSession
                     WHERE deviceId = ?1 AND bookName = ?2 AND bookAuthor = ?3
                       AND bookUrl = ?4
                     ORDER BY endTime DESC, id DESC LIMIT 1",
                    params![device_id, book_name, book_author, book_url],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                )
                .optional()
                .map_err(|e| LegadoError::Database(format!("查询最近阅读会话失败: {e}")))?;
            let mut merged = false;
            if let Some((id, last_end, last_words)) = latest {
                if session.start_time >= last_end
                    && session.start_time - last_end <= CONTINUOUS_READ_SESSION_GAP_MS
                {
                    conn.execute(
                        "UPDATE readRecordSession SET endTime = ?1, words = ?2 WHERE id = ?3",
                        params![
                            session.end_time,
                            last_words.saturating_add(session.words),
                            id
                        ],
                    )
                    .map_err(|e| LegadoError::Database(format!("合并阅读会话失败: {e}")))?;
                    merged = true;
                }
            }
            if !merged {
                conn.execute(
                    "INSERT INTO readRecordSession
                     (deviceId, bookName, bookAuthor, bookUrl, startTime, endTime, words)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![
                        device_id,
                        book_name,
                        book_author,
                        book_url,
                        session.start_time,
                        session.end_time,
                        session.words
                    ],
                )
                .map_err(|e| LegadoError::Database(format!("写入阅读会话失败: {e}")))?;
            }

            // 3) 跨零点按本地日期拆分，逐日累加明细
            let segments = split_session_by_local_date(session.start_time, session.end_time)?;
            let start_date = segments.first().map(|s| s.date.as_str()).unwrap_or("");
            for seg in &segments {
                // 对齐参考版：words 只计入会话开始日期
                let words_delta = if seg.date == start_date {
                    session.words
                } else {
                    0
                };
                if seg.duration <= 0 && words_delta <= 0 {
                    continue;
                }
                conn.execute(
                    "INSERT INTO readRecordDetail
                     (deviceId, bookName, bookAuthor, date, readTime, readWords,
                      firstReadTime, lastReadTime)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                     ON CONFLICT(deviceId, bookName, bookAuthor, date) DO UPDATE SET
                       readTime = readRecordDetail.readTime + excluded.readTime,
                       readWords = readRecordDetail.readWords + excluded.readWords,
                       firstReadTime = CASE
                         WHEN readRecordDetail.firstReadTime <= 0 THEN excluded.firstReadTime
                         WHEN excluded.firstReadTime <= 0 THEN readRecordDetail.firstReadTime
                         ELSE MIN(readRecordDetail.firstReadTime, excluded.firstReadTime)
                       END,
                       lastReadTime = MAX(readRecordDetail.lastReadTime, excluded.lastReadTime)",
                    params![
                        device_id,
                        book_name,
                        book_author,
                        seg.date,
                        seg.duration,
                        words_delta,
                        seg.segment_start,
                        seg.segment_end
                    ],
                )
                .map_err(|e| LegadoError::Database(format!("更新阅读明细失败: {e}")))?;
            }

            // 4) 到此为止：只写会话表与逐日明细表。
            //    既有 readRecord（累计总时长/最后阅读时间）与 readRecordDaily（全库按日秒数）
            //    一律不改动，仍由 Dart `_upReadTime` → `read_record_upsert` 写路径独家维护。
            Ok(true)
        })
    }

    /// 获取指定书籍的主记录（含 author，对齐上游 `ReadRecordDao.getRecord` 的书名维度）
    pub fn get_record(&self, book_name: &str) -> LegadoResult<Option<ReadRecord>> {
        self.primary_record(book_name)
    }

    /// 获取指定书籍主记录的 author 列
    pub fn get_author(&self, book_name: &str) -> LegadoResult<Option<String>> {
        Ok(self.primary_record(book_name)?.map(|r| r.author))
    }

    /// 返回有阅读记录的书名列表（对齐上游 `ReadRecordDao.flowBooks` 的书名维度）
    pub fn list_books(&self) -> LegadoResult<Vec<String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT DISTINCT bookName FROM readRecord ORDER BY bookName ASC")
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let names = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(names)
    }

    /// 获取所有阅读记录（全 13 列，按 readTime 降序）
    pub fn find_all(&self) -> LegadoResult<Vec<ReadRecord>> {
        let sql = format!("SELECT {COLUMNS} FROM readRecord ORDER BY readTime DESC, lastRead DESC");
        let mut stmt = self
            .conn
            .prepare(&sql)
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;

        let rows = stmt
            .query_map([], record_from_row)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }

    /// 获取指定书籍的主记录
    pub fn find_by_book_name(&self, book_name: &str) -> LegadoResult<Option<ReadRecord>> {
        self.get_record(book_name)
    }

    /// 删除指定书籍的阅读记录（v113 起删除该书**全部作者**的行）
    ///
    /// [T2 项 4] 同步清理该书的逐日明细（readRecordDetail）与会话
    /// （readRecordSession），避免删记录后残留孤儿统计行（对齐参考版
    /// `deleteReadRecord` 删除 readRecord/detail/session 三表）。三表删除在
    /// 同一事务内完成；明细/会话按原始书名与归一化书名同时匹配（写入时
    /// 书名经过空白折叠归一化）。
    pub fn delete_by_book_name(&self, book_name: &str) -> LegadoResult<bool> {
        // 会话/明细中的书名经过空白折叠归一化，删除时同时按原始书名与
        // 归一化后的书名匹配；三张表的删除放进同一事务，避免只删一部分。
        let normalized_book_name = normalize_read_record_identity(book_name);
        crate::connection::in_transaction(self.conn, "删除书籍阅读记录", |conn| {
            let affected = conn
                .execute(
                    "DELETE FROM readRecord WHERE bookName = ?1",
                    params![book_name],
                )
                .map_err(|e| LegadoError::Database(format!("删除阅读记录失败: {e}")))?;
            conn.execute(
                "DELETE FROM readRecordDetail WHERE bookName = ?1 OR bookName = ?2",
                params![book_name, normalized_book_name],
            )
            .map_err(|e| LegadoError::Database(format!("删除阅读明细失败: {e}")))?;
            conn.execute(
                "DELETE FROM readRecordSession WHERE bookName = ?1 OR bookName = ?2",
                params![book_name, normalized_book_name],
            )
            .map_err(|e| LegadoError::Database(format!("删除阅读会话失败: {e}")))?;
            Ok(affected > 0)
        })
    }

    /// 清空所有阅读记录，返回删除的行数
    ///
    /// [批43 B10] 同时清空 `readRecordDaily` 每日时长聚合：此前只删 `readRecord`，
    /// 用户「清空阅读记录」后热力图仍显示历史每日时长，与「已清空」自相矛盾。
    /// 返回值仍是 `readRecord` 的删除行数（既有 FFI 语义不变）。
    pub fn clear_all(&self) -> LegadoResult<usize> {
        self.ensure_daily_table()?;
        crate::connection::in_transaction(self.conn, "清空阅读记录", |conn| {
            let affected = conn
                .execute("DELETE FROM readRecord", [])
                .map_err(|e| LegadoError::Database(format!("清空阅读记录失败: {e}")))?;
            conn.execute("DELETE FROM readRecordDaily", [])
                .map_err(|e| LegadoError::Database(format!("清空每日阅读时长失败: {e}")))?;
            // [T2 项 4] 同步清空逐日明细与阅读会话（对齐参考版 clearReadRecords）
            conn.execute("DELETE FROM readRecordDetail", [])
                .map_err(|e| LegadoError::Database(format!("清空阅读明细失败: {e}")))?;
            conn.execute("DELETE FROM readRecordSession", [])
                .map_err(|e| LegadoError::Database(format!("清空阅读会话失败: {e}")))?;
            Ok(affected)
        })
    }

    /// 获取阅读记录总数
    pub fn count(&self) -> LegadoResult<i64> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM readRecord", [], |row| row.get(0))
            .map_err(|e| LegadoError::Database(format!("计数查询失败: {e}")))?;
        Ok(count)
    }

    // ─── [热力图每日时长契约] 每日时长聚合（热力图"每日时长"模式数据源）────────

    /// 确保 readRecordDaily 表存在（CREATE TABLE IF NOT EXISTS，无数据迁移需求）
    fn ensure_daily_table(&self) -> LegadoResult<()> {
        self.conn
            .execute(
                "CREATE TABLE IF NOT EXISTS readRecordDaily (\
                 date TEXT PRIMARY KEY,\
                 durationSeconds INTEGER NOT NULL DEFAULT 0)",
                [],
            )
            .map_err(|e| LegadoError::Database(format!("创建 readRecordDaily 表失败: {e}")))?;
        Ok(())
    }

    /// 向指定日期累计阅读秒数（增量 upsert）
    ///
    /// 日期格式：`YYYY-MM-DD`（本地时区）。
    /// 由 FFI `read_record_upsert` 自动调用，无需 Dart 侧额外调用。
    pub fn add_daily_seconds(&self, date: &str, seconds: i64) -> LegadoResult<()> {
        self.ensure_daily_table()?;
        self.conn
            .execute(
                "INSERT INTO readRecordDaily (date, durationSeconds) VALUES (?1, ?2)\
                 ON CONFLICT(date) DO UPDATE SET durationSeconds = durationSeconds + ?2",
                params![date, seconds],
            )
            .map_err(|e| LegadoError::Database(format!("更新每日阅读时长失败: {e}")))?;
        Ok(())
    }

    /// 按年查询每日阅读时长列表（热力图"每日时长"模式数据源）
    ///
    /// 返回按日期升序排列的 (date, durationSeconds) 对。
    pub fn list_daily_year(&self, year: i32) -> LegadoResult<Vec<(String, i64)>> {
        self.ensure_daily_table()?;
        let prefix = format!("{year:04}-%");
        let mut stmt = self
            .conn
            .prepare(
                "SELECT date, durationSeconds FROM readRecordDaily \
                 WHERE date LIKE ?1 ORDER BY date ASC",
            )
            .map_err(|e| LegadoError::Database(format!("准备每日时长查询失败: {e}")))?;
        let rows = stmt
            .query_map(params![prefix], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .map_err(|e| LegadoError::Database(format!("查询每日时长失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }

    /// 查询全部每日阅读时长（备份收集用，按日期升序）
    ///
    /// [批43 B1] `readRecordDaily` 此前不在任何备份链，换机后 `readRecord.readTime`
    /// 有值而每日统计为空，热力图与累计时长自相矛盾。备份创建侧经本方法收集全量。
    pub fn list_all_daily(&self) -> LegadoResult<Vec<(String, i64)>> {
        self.ensure_daily_table()?;
        let mut stmt = self
            .conn
            .prepare("SELECT date, durationSeconds FROM readRecordDaily ORDER BY date ASC")
            .map_err(|e| LegadoError::Database(format!("准备每日时长查询失败: {e}")))?;
        let rows = stmt
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .map_err(|e| LegadoError::Database(format!("查询每日时长失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }

    /// 备份恢复：按 **max 合并** 单日时长（同日取较大值），返回是否发生写入
    ///
    /// [批43 B1] 恢复语义为「取较大值」而非累加或覆盖：
    /// - 累加会让「同一备份恢复两次」的每日时长翻倍；
    /// - 直接覆盖会让旧备份把恢复后本机新增的阅读时长回滚。
    ///
    /// `date` 为空白或 `seconds < 0` 时跳过（返回 `false`），不写畸形行。
    pub fn restore_daily_seconds(&self, date: &str, seconds: i64) -> LegadoResult<bool> {
        if date.trim().is_empty() || seconds < 0 {
            return Ok(false);
        }
        self.ensure_daily_table()?;
        let affected = self
            .conn
            .execute(
                "INSERT INTO readRecordDaily (date, durationSeconds) VALUES (?1, ?2) \
                 ON CONFLICT(date) DO UPDATE SET durationSeconds = \
                   CASE WHEN excluded.durationSeconds > durationSeconds \
                        THEN excluded.durationSeconds ELSE durationSeconds END",
                params![date, seconds],
            )
            .map_err(|e| LegadoError::Database(format!("恢复每日阅读时长失败: {e}")))?;
        Ok(affected > 0)
    }
}

/// 删书前写入阅读记录快照（对齐原版 `Book.saveReadRecordSnapshot`，
/// `legado-upstream/.../data/entities/ReadRecord.kt:105-118`）
///
/// 原版在删除书架行之前，把当前阅读进度与封面写入同 `(deviceId, bookName,
/// author)` 的 `readRecord` 行，保证删书后历史阅读记录仍能展示这些信息：
/// 1. `lastChapterIndex = book.durChapterIndex`、
///    `lastChapterPos = book.durChapterPos`；
/// 2. `book.durChapterTitle` 非空时覆盖 `lastChapterTitle`；
/// 3. 书架存在该书对应章节行时，以 `chapters.title` 刷新 `lastChapterTitle`
///    （对齐 `refreshChapterTitle`）；
/// 4. 封面取显示封面（`customCoverUrl` 优先，其次 `coverUrl`）非空时覆盖。
///
/// 无对应阅读记录时不做任何写入；仅在字段有变化时执行 UPDATE。
/// 定位口径：先按书籍作者精确匹配，找不到再按作者为空串匹配，最后回退
/// 仓储的「选取主记录」方法（与 `read_record_api::upsert_read_record`
/// 的选取口径一致）——阅读器写路径（`putReadRecord`）写入的记录作者为空串，
/// 只按 `book.author` 精确查找会永远找不到。找到后只更新快照相关列。
pub fn save_read_record_snapshot(conn: &Connection, book: &Book) -> LegadoResult<()> {
    let repo = ReadRecordRepository::new(conn);
    let mut record = match repo.get_by_pk(
        ReadRecordRepository::LOCAL_DEVICE_ID,
        &book.name,
        &book.author,
    )? {
        Some(record) => record,
        None => match repo.get_by_pk(ReadRecordRepository::LOCAL_DEVICE_ID, &book.name, "")? {
            Some(record) => record,
            None => match repo.get_record(&book.name)? {
                Some(record) => record,
                None => return Ok(()),
            },
        },
    };
    let original = record.clone();

    record.last_chapter_index = book.dur_chapter_index;
    record.last_chapter_pos = book.dur_chapter_pos;
    if let Some(title) = book
        .dur_chapter_title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
    {
        record.last_chapter_title = Some(title.to_string());
    }
    let display_cover = book
        .custom_cover_url
        .as_deref()
        .map(str::trim)
        .filter(|c| !c.is_empty())
        .or_else(|| {
            book.cover_url
                .as_deref()
                .map(str::trim)
                .filter(|c| !c.is_empty())
        });
    if let Some(cover) = display_cover {
        record.cover_url = Some(cover.to_string());
    }

    // refreshChapterTitle：按 bookUrl + lastChapterIndex 取章节表标题覆盖
    if record.last_chapter_index >= 0 && crate::migration::table_exists(conn, "chapters")? {
        let chapter_title: Option<String> = conn
            .query_row(
                "SELECT title FROM chapters WHERE bookUrl = ?1 AND \"index\" = ?2 LIMIT 1",
                params![book.book_url, record.last_chapter_index],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| LegadoError::Database(format!("查询章节标题失败: {e}")))?;
        if let Some(title) = chapter_title {
            if !title.trim().is_empty() {
                record.last_chapter_title = Some(title);
            }
        }
    }

    if record.last_chapter_title == original.last_chapter_title
        && record.last_chapter_index == original.last_chapter_index
        && record.last_chapter_pos == original.last_chapter_pos
        && record.cover_url == original.cover_url
    {
        return Ok(());
    }

    conn.execute(
        "UPDATE readRecord
         SET lastChapterTitle = ?1, lastChapterIndex = ?2,
             lastChapterPos = ?3, coverUrl = ?4
         WHERE deviceId = ?5 AND bookName = ?6 AND author = ?7",
        params![
            record.last_chapter_title,
            record.last_chapter_index,
            record.last_chapter_pos,
            record.cover_url,
            record.device_id,
            record.book_name,
            record.author
        ],
    )
    .map_err(|e| LegadoError::Database(format!("写入阅读记录快照失败: {e}")))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_upsert_and_find() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book1", 1000).unwrap();

        let record = repo.find_by_book_name("book1").unwrap();
        assert!(record.is_some());
        let r = record.unwrap();
        assert_eq!(r.book_name, "book1");
        assert_eq!(r.read_time, 1000);
    }

    #[test]
    fn test_upsert_replaces_existing() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book1", 1000).unwrap();
        repo.upsert("book1", 2000).unwrap();

        assert_eq!(repo.count().unwrap(), 1);
        let r = repo.find_by_book_name("book1").unwrap().unwrap();
        assert_eq!(r.read_time, 2000);
    }

    #[test]
    fn test_find_all_ordered() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book_a", 100).unwrap();
        repo.upsert("book_b", 300).unwrap();
        repo.upsert("book_c", 200).unwrap();

        let all = repo.find_all().unwrap();
        assert_eq!(all.len(), 3);
        assert_eq!(all[0].book_name, "book_b");
        assert_eq!(all[1].book_name, "book_c");
        assert_eq!(all[2].book_name, "book_a");
    }

    #[test]
    fn test_find_by_book_name_not_found() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        let result = repo.find_by_book_name("nonexistent").unwrap();
        assert!(result.is_none());
    }

    #[test]
    fn test_delete_by_book_name() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book1", 1000).unwrap();
        repo.upsert("book2", 2000).unwrap();

        assert!(repo.delete_by_book_name("book1").unwrap());
        assert!(!repo.delete_by_book_name("book1").unwrap());
        assert_eq!(repo.count().unwrap(), 1);
    }

    #[test]
    fn test_clear_all() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book1", 1000).unwrap();
        repo.upsert("book2", 2000).unwrap();
        repo.upsert("book3", 3000).unwrap();

        let deleted = repo.clear_all().unwrap();
        assert_eq!(deleted, 3);
        assert_eq!(repo.count().unwrap(), 0);
    }

    /// [批43 B10] `clear_all` 同步清空 readRecordDaily（每日时长聚合）
    ///
    /// 修复前红态：只删 `readRecord`，清空阅读记录后热力图仍显示历史每日时长。
    #[test]
    fn test_clear_all_also_clears_daily_seconds() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.upsert("book1", 1000).unwrap();
        repo.add_daily_seconds("2026-03-01", 120).unwrap();
        repo.add_daily_seconds("2026-03-02", 240).unwrap();
        assert_eq!(repo.list_all_daily().unwrap().len(), 2);

        repo.clear_all().unwrap();
        assert!(
            repo.list_all_daily().unwrap().is_empty(),
            "清空阅读记录必须同时清空 readRecordDaily（B10）"
        );
    }

    /// [批43 B1] restore_daily_seconds 按 max 合并：同日取较大值，缺失日期插入
    #[test]
    fn test_restore_daily_seconds_takes_max() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        repo.add_daily_seconds("2026-01-01", 500).unwrap();

        assert!(repo.restore_daily_seconds("2026-01-01", 100).unwrap());
        assert_eq!(
            repo.list_all_daily().unwrap(),
            vec![("2026-01-01".to_string(), 500)],
            "备份值更小时不得回滚库内时长"
        );

        assert!(repo.restore_daily_seconds("2026-01-01", 800).unwrap());
        assert!(repo.restore_daily_seconds("2026-01-02", 900).unwrap());
        assert_eq!(
            repo.list_all_daily().unwrap(),
            vec![
                ("2026-01-01".to_string(), 800),
                ("2026-01-02".to_string(), 900),
            ],
            "备份值更大时取较大值，缺失日期插入"
        );

        // 幂等：再恢复一次不累加
        repo.restore_daily_seconds("2026-01-02", 900).unwrap();
        assert_eq!(
            repo.list_all_daily().unwrap(),
            vec![
                ("2026-01-01".to_string(), 800),
                ("2026-01-02".to_string(), 900),
            ]
        );

        // 非法输入跳过
        assert!(!repo.restore_daily_seconds("  ", 10).unwrap());
        assert!(!repo.restore_daily_seconds("2026-01-03", -1).unwrap());
        assert_eq!(repo.list_all_daily().unwrap().len(), 2);
    }

    #[test]
    fn test_count() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());
        assert_eq!(repo.count().unwrap(), 0);
        repo.upsert("book1", 1000).unwrap();
        assert_eq!(repo.count().unwrap(), 1);
        repo.upsert("book2", 2000).unwrap();
        assert_eq!(repo.count().unwrap(), 2);
    }

    // ─── author 解码（旧合并串，仅展示/搜索标识）────────────────

    /// 空白/单作者/集合三种形态
    #[test]
    fn test_decode_authors() {
        assert!(decode_read_record_authors("").is_empty());
        assert!(decode_read_record_authors("   ").is_empty());
        assert_eq!(
            decode_read_record_authors("作者A"),
            vec!["作者A".to_string()]
        );

        let set_value = format!("{AUTHORS_PREFIX}[\"作者A\",\"作者B\"]");
        assert_eq!(
            decode_read_record_authors(&set_value),
            vec!["作者A".to_string(), "作者B".to_string()]
        );
        // 空白项过滤 + 去重
        let dup = format!("{AUTHORS_PREFIX}[\"作者A\",\" \",\"作者A\"]");
        assert_eq!(decode_read_record_authors(&dup), vec!["作者A".to_string()]);
    }

    /// 非法 JSON 集合值：解析失败按空列表处理，不残留垃圾数据
    #[test]
    fn test_decode_authors_invalid_json_falls_back() {
        let bad = format!("{AUTHORS_PREFIX}not-json");
        assert!(decode_read_record_authors(&bad).is_empty());
    }

    // ─── v113 主键：同名不同作者分行 ─────────────────────────────

    /// 同书名两个作者：两行独立存在，时长互不覆盖
    #[test]
    fn test_insert_with_author_keeps_separate_rows() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.insert_with_author("同名书", "作者A", 100).unwrap();
        repo.insert_with_author("同名书", "作者B", 200).unwrap();

        assert_eq!(repo.count().unwrap(), 2, "同名不同作者应分行");
        let rows = repo.find_all().unwrap();
        let a = rows.iter().find(|r| r.author == "作者A").unwrap();
        let b = rows.iter().find(|r| r.author == "作者B").unwrap();
        assert_eq!(a.read_time, 100);
        assert_eq!(b.read_time, 200);
    }

    /// 同作者重复写入：只更新 readTime，仍为一行
    #[test]
    fn test_insert_with_author_same_author_updates() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.insert_with_author("书", "作者A", 100).unwrap();
        repo.insert_with_author("书", "作者A", 300).unwrap();

        assert_eq!(repo.count().unwrap(), 1);
        let record = repo.get_record("书").unwrap().unwrap();
        assert_eq!(record.author, "作者A");
        assert_eq!(record.read_time, 300);
    }

    /// 旧式 upsert（无作者）优先命中空作者行；无空作者行时更新 lastRead 最新的行
    #[test]
    fn test_legacy_upsert_targets_primary_row() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        // 只有带作者的行：更新 lastRead 最新者
        repo.insert_with_author("书", "作者A", 100).unwrap();
        repo.insert_with_author("书", "作者B", 200).unwrap();
        repo.upsert("书", 999).unwrap();
        let rows = repo.find_all().unwrap();
        assert_eq!(rows.len(), 2);
        let b = rows.iter().find(|r| r.author == "作者B").unwrap();
        assert_eq!(b.read_time, 999, "无空作者行时应更新 lastRead 最新的主记录");

        // 存在空作者行：优先更新空作者行
        repo.upsert_full("", "书", "", 50, 500).unwrap();
        repo.upsert("书", 777).unwrap();
        let blank = repo
            .get_by_pk("", "书", "")
            .unwrap()
            .expect("空作者行应存在");
        assert_eq!(blank.read_time, 777);
    }

    /// get_author：存在/不存在两种情况
    #[test]
    fn test_get_author() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.insert_with_author("书", "作者A", 100).unwrap();
        assert_eq!(repo.get_author("书").unwrap().as_deref(), Some("作者A"));
        assert_eq!(repo.get_author("不存在").unwrap(), None);
    }

    /// list_books：书名去重并按书名排序
    #[test]
    fn test_list_books() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        assert!(repo.list_books().unwrap().is_empty());

        repo.upsert("b书", 10).unwrap();
        repo.upsert("a书", 20).unwrap();
        repo.upsert("c书", 30).unwrap();
        repo.insert_with_author("c书", "另一作者", 40).unwrap();

        assert_eq!(
            repo.list_books().unwrap(),
            vec!["a书".to_string(), "b书".to_string(), "c书".to_string()]
        );
    }

    /// get_record：旧接口 upsert 写入的记录 author 为空字符串，可正常读取
    #[test]
    fn test_get_record_legacy_row() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert("legacy", 123).unwrap();
        let record = repo.get_record("legacy").unwrap().unwrap();
        assert_eq!(record.author, "");
        assert_eq!(record.read_time, 123);
        assert!(repo.get_record("none").unwrap().is_none());
    }

    // ─── v101/v113 新字段 ────────────────────────────────────────

    /// 全字段写入后 get_record / find_all / get_by_pk 均能完整读回
    #[test]
    fn test_upsert_full_new_fields_roundtrip() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert_full("device-1", "书A", "作者A", 500, 42)
            .unwrap();

        let record = repo.get_record("书A").unwrap().unwrap();
        assert_eq!(record.device_id, "device-1");
        assert_eq!(record.book_name, "书A");
        assert_eq!(record.author, "作者A");
        assert_eq!(record.read_time, 500);
        assert_eq!(record.last_read, 42);
        // 新行显示字段按物理键派生（对齐上游 withDisplayMetadata）
        assert_eq!(record.display_book_name, "书A");
        assert_eq!(record.display_author, "作者A");
        assert_eq!(record.last_chapter_index, -1);

        let by_pk = repo.get_by_pk("device-1", "书A", "作者A").unwrap().unwrap();
        assert_eq!(by_pk.read_time, 500);

        let all = repo.find_all().unwrap();
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].device_id, "device-1");
        assert_eq!(all[0].last_read, 42);
    }

    /// 旧接口 upsert 写入的记录：新字段回落列默认值（''/0/-1/None）
    #[test]
    fn test_legacy_upsert_new_field_defaults() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert("旧接口", 10).unwrap();
        let record = repo.get_record("旧接口").unwrap().unwrap();
        assert_eq!(record.device_id, "");
        assert_eq!(record.last_read, 0);
        assert_eq!(record.last_chapter_index, -1);
        assert_eq!(record.last_chapter_pos, 0);
        assert_eq!(record.last_chapter_title, None);
        assert_eq!(record.cover_url, None);
        assert_eq!(record.resolved_author, None);
        assert_eq!(record.metadata_edited_at, 0);
        assert_eq!(record.display_book_name, "旧接口");
        assert_eq!(record.display_author, "");
    }

    /// upsert_full 重复写入只更新 readTime/lastRead，章节快照/显示元数据保留
    #[test]
    fn test_upsert_full_preserves_snapshot_columns() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        let mut record = ReadRecord {
            book_name: "快照书".to_string(),
            author: "作者A".to_string(),
            read_time: 100,
            last_read: 10,
            ..Default::default()
        };
        record = record.with_display_metadata(None);
        record.last_chapter_title = Some("第十章".to_string());
        record.last_chapter_index = 9;
        record.last_chapter_pos = 88;
        record.cover_url = Some("https://cover.example/1.jpg".to_string());
        record.metadata_edited_at = 5;
        record.display_book_name = "显示书名".to_string();
        record.display_author = "显示作者".to_string();
        repo.write_row(&record).unwrap();

        repo.upsert_full("", "快照书", "作者A", 300, 30).unwrap();
        let row = repo.get_by_pk("", "快照书", "作者A").unwrap().unwrap();
        assert_eq!(row.read_time, 300);
        assert_eq!(row.last_read, 30);
        assert_eq!(row.last_chapter_title.as_deref(), Some("第十章"));
        assert_eq!(row.last_chapter_index, 9);
        assert_eq!(row.last_chapter_pos, 88);
        assert_eq!(
            row.cover_url.as_deref(),
            Some("https://cover.example/1.jpg")
        );
        assert_eq!(row.display_book_name, "显示书名");
        assert_eq!(row.display_author, "显示作者");
        assert_eq!(row.metadata_edited_at, 5);
    }

    /// update_last_read：存在时更新主记录，不存在时返回 false
    #[test]
    fn test_update_last_read() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert("书B", 100).unwrap();
        assert!(repo.update_last_read("书B", 77).unwrap());
        assert_eq!(repo.get_record("书B").unwrap().unwrap().last_read, 77);
        assert!(!repo.update_last_read("不存在", 1).unwrap());
    }

    /// [热力图每日时长契约] add_daily_seconds：同日多次累加，按日累计
    #[test]
    fn test_daily_add_accumulates_same_date() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.add_daily_seconds("2026-08-29", 600).unwrap();
        repo.add_daily_seconds("2026-08-29", 900).unwrap();
        let rows = repo.list_daily_year(2026).unwrap();
        assert_eq!(rows, vec![("2026-08-29".to_string(), 1500)]);
    }

    /// [热力图每日时长契约] list_daily_year：跨年隔离 + 日期升序
    #[test]
    fn test_daily_list_year_filter_and_order() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.add_daily_seconds("2026-01-02", 100).unwrap();
        repo.add_daily_seconds("2026-08-29", 300).unwrap();
        repo.add_daily_seconds("2025-12-31", 999).unwrap();

        let rows = repo.list_daily_year(2026).unwrap();
        assert_eq!(
            rows,
            vec![
                ("2026-01-02".to_string(), 100),
                ("2026-08-29".to_string(), 300),
            ]
        );
        let rows_2025 = repo.list_daily_year(2025).unwrap();
        assert_eq!(rows_2025, vec![("2025-12-31".to_string(), 999)]);
        assert!(repo.list_daily_year(2024).unwrap().is_empty());
    }

    // ─── 恢复合并语义（upsert_restore，对齐原版 mergeRestoredReadRecord）──────

    /// 非本机记录直接整行插入：deviceId 归属正确，author/lastRead 落库
    #[test]
    fn test_restore_foreign_device_row_inserted() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        // 本机已有同书名记录（不同 author，互不干扰）
        repo.upsert_full("", "书A", "作者甲", 100, 10).unwrap();

        repo.upsert_restore(&ReadRecord {
            device_id: "device-A".to_string(),
            book_name: "书A".to_string(),
            author: "作者甲".to_string(),
            read_time: 500,
            last_read: 50,
            ..Default::default()
        })
        .unwrap();

        assert_eq!(repo.count().unwrap(), 2);
        let all = repo.find_all().unwrap();
        let foreign = all.iter().find(|r| r.device_id == "device-A").unwrap();
        assert_eq!(foreign.book_name, "书A");
        assert_eq!(foreign.read_time, 500);
        assert_eq!(foreign.last_read, 50);
        assert_eq!(foreign.author, "作者甲");
        // 本机记录不受非本机记录影响
        let local = all.iter().find(|r| r.device_id.is_empty()).unwrap();
        assert_eq!(local.read_time, 100);
    }

    /// 同名不同作者：恢复时按物理键分行，不合并时长
    #[test]
    fn test_restore_same_name_different_author_separate_rows() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert_full("", "书B", "作者乙", 200, 20).unwrap();
        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书B".to_string(),
            author: "作者丙".to_string(),
            read_time: 100,
            last_read: 5,
            ..Default::default()
        })
        .unwrap();

        assert_eq!(repo.count().unwrap(), 2, "同名不同作者应分行");
        let rows = repo.find_all().unwrap();
        assert_eq!(
            rows.iter()
                .find(|r| r.author == "作者乙")
                .unwrap()
                .read_time,
            200
        );
        assert_eq!(
            rows.iter()
                .find(|r| r.author == "作者丙")
                .unwrap()
                .read_time,
            100
        );
    }

    /// 同键本机记录传入较旧：readTime/lastRead 保留库内值，快照按较新者合并
    #[test]
    fn test_restore_local_older_keeps_times_and_merges_snapshot() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        let mut current = ReadRecord {
            device_id: String::new(),
            book_name: "书C".to_string(),
            author: "作者丁".to_string(),
            read_time: 200,
            last_read: 20,
            ..Default::default()
        };
        current.last_chapter_title = Some("库内章节".to_string());
        current.last_chapter_index = 8;
        current.last_chapter_pos = 80;
        current.cover_url = Some("https://cover.example/old.jpg".to_string());
        repo.write_row(&current).unwrap();

        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书C".to_string(),
            author: "作者丁".to_string(),
            read_time: 100,
            last_read: 5,
            last_chapter_title: Some("备份章节".to_string()),
            last_chapter_index: 2,
            last_chapter_pos: 20,
            cover_url: Some("https://cover.example/new.jpg".to_string()),
            ..Default::default()
        })
        .unwrap();

        assert_eq!(repo.count().unwrap(), 1);
        let row = repo.get_record("书C").unwrap().unwrap();
        assert_eq!(row.read_time, 200, "库内较新 readTime 不得被旧值覆盖");
        assert_eq!(row.last_read, 20, "lastRead 取两侧最大");
        assert_eq!(row.last_chapter_title.as_deref(), Some("库内章节"));
        assert_eq!(row.last_chapter_index, 8);
        assert_eq!(row.last_chapter_pos, 80);
        // 快照跟随较新记录（库内），封面也取较新者的非空值
        assert_eq!(
            row.cover_url.as_deref(),
            Some("https://cover.example/old.jpg")
        );
    }

    /// 同键本机记录传入较新：readTime/lastRead 覆盖，快照取传入值
    #[test]
    fn test_restore_local_incoming_newer_overwrites() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert_full("", "书D", "作者戊", 50, 5).unwrap();
        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书D".to_string(),
            author: "作者戊".to_string(),
            read_time: 999,
            last_read: 99,
            last_chapter_title: Some("备份章节".to_string()),
            last_chapter_index: 3,
            last_chapter_pos: 30,
            ..Default::default()
        })
        .unwrap();

        assert_eq!(repo.count().unwrap(), 1);
        let row = repo.get_record("书D").unwrap().unwrap();
        assert_eq!(row.read_time, 999);
        assert_eq!(row.last_read, 99);
        assert_eq!(row.last_chapter_title.as_deref(), Some("备份章节"));
        assert_eq!(row.last_chapter_index, 3);
        assert_eq!(row.last_chapter_pos, 30);
    }

    /// 库内无同键记录：直接整行写入（显示字段按物理键派生）
    #[test]
    fn test_restore_missing_row_inserted() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书E".to_string(),
            author: "作者己".to_string(),
            read_time: 42,
            last_read: 7,
            ..Default::default()
        })
        .unwrap();

        let row = repo.get_record("书E").unwrap().unwrap();
        assert_eq!(row.author, "作者己");
        assert_eq!(row.read_time, 42);
        assert_eq!(row.last_read, 7);
        assert_eq!(row.display_book_name, "书E");
        assert_eq!(row.display_author, "作者己");
    }

    /// 显示元数据：库内有编辑（metadataEditedAt>0）且不旧于传入 → 保留库内显示值
    #[test]
    fn test_restore_display_metadata_newer_edited_wins() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        let edited = ReadRecord {
            book_name: "书F".to_string(),
            author: "作者庚".to_string(),
            read_time: 100,
            last_read: 10,
            metadata_edited_at: 50,
            display_book_name: "编辑书名".to_string(),
            display_author: "编辑作者".to_string(),
            ..Default::default()
        };
        repo.write_row(&edited).unwrap();

        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书F".to_string(),
            author: "作者庚".to_string(),
            read_time: 200,
            last_read: 20,
            metadata_edited_at: 10,
            display_book_name: "旧编辑".to_string(),
            display_author: "旧作者".to_string(),
            ..Default::default()
        })
        .unwrap();

        let row = repo.get_record("书F").unwrap().unwrap();
        assert_eq!(row.read_time, 200);
        assert_eq!(row.display_book_name, "编辑书名");
        assert_eq!(row.display_author, "编辑作者");
        assert_eq!(row.metadata_edited_at, 50);
    }

    /// 显示元数据：传入编辑时间更新 → 采用传入显示值
    #[test]
    fn test_restore_display_metadata_incoming_edited_wins() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = ReadRecordRepository::new(db.connection());

        let old = ReadRecord {
            book_name: "书G".to_string(),
            author: "作者辛".to_string(),
            read_time: 100,
            last_read: 10,
            metadata_edited_at: 10,
            display_book_name: "旧书名".to_string(),
            display_author: "旧作者".to_string(),
            ..Default::default()
        };
        repo.write_row(&old).unwrap();

        repo.upsert_restore(&ReadRecord {
            device_id: String::new(),
            book_name: "书G".to_string(),
            author: "作者辛".to_string(),
            read_time: 200,
            last_read: 20,
            metadata_edited_at: 90,
            display_book_name: "新书名".to_string(),
            display_author: "新作者".to_string(),
            ..Default::default()
        })
        .unwrap();

        let row = repo.get_record("书G").unwrap().unwrap();
        assert_eq!(row.display_book_name, "新书名");
        assert_eq!(row.display_author, "新作者");
        assert_eq!(row.metadata_edited_at, 90);
    }

    // ─── T2 项 4：阅读会话 / 逐日明细（v123）─────────────────────

    use chrono::{Local, TimeZone};

    /// 构造本地时间毫秒时间戳（测试用）
    fn local_ms(y: i32, m: u32, d: u32, h: u32, min: u32) -> i64 {
        Local
            .with_ymd_and_hms(y, m, d, h, min, 0)
            .single()
            .expect("本地时间构造失败")
            .timestamp_millis()
    }

    fn make_session(
        book_name: &str,
        book_author: &str,
        book_url: &str,
        start_time: i64,
        end_time: i64,
        words: i64,
    ) -> ReadRecordSession {
        ReadRecordSession {
            id: 0,
            device_id: String::new(),
            book_name: book_name.to_string(),
            book_author: book_author.to_string(),
            book_url: book_url.to_string(),
            start_time,
            end_time,
            words,
        }
    }

    /// 读取全部明细：date, readTime, readWords, firstReadTime, lastReadTime
    fn detail_rows(conn: &Connection) -> Vec<(String, i64, i64, i64, i64)> {
        let mut stmt = conn
            .prepare(
                "SELECT date, readTime, readWords, firstReadTime, lastReadTime
                 FROM readRecordDetail ORDER BY date",
            )
            .unwrap();
        stmt.query_map([], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
            ))
        })
        .unwrap()
        .map(|r| r.unwrap())
        .collect()
    }

    /// 读取全部会话：id, startTime, endTime, words
    fn session_rows(conn: &Connection) -> Vec<(i64, i64, i64, i64)> {
        let mut stmt = conn
            .prepare("SELECT id, startTime, endTime, words FROM readRecordSession ORDER BY id")
            .unwrap();
        stmt.query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .unwrap()
        .map(|r| r.unwrap())
        .collect()
    }

    /// 会话跨零点按本地日期拆分：两日明细各累加对应时长，字数只计入开始日期
    #[test]
    fn test_save_read_session_cross_midnight_splits_detail() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        // 预置既有总时长记录与全库按日秒数：会话提交后必须原样保留
        repo.upsert_full("", "跨日书", "作者甲", 123_456, 789)
            .unwrap();
        repo.add_daily_seconds("2026-06-15", 60).unwrap();
        let records_before = serde_json::to_string(&repo.find_all().unwrap()).unwrap();
        let daily_before = repo.list_all_daily().unwrap();

        let start = local_ms(2026, 6, 15, 23, 50);
        let end = local_ms(2026, 6, 16, 0, 10);
        let midnight = local_ms(2026, 6, 16, 0, 0);
        assert_eq!(end - start, 20 * 60 * 1000);

        let written = repo
            .save_read_session(&make_session(
                "跨日书",
                "作者甲",
                "https://book.example/cross",
                start,
                end,
                3000,
            ))
            .unwrap();
        assert!(written, "首次提交应写入");

        let details = detail_rows(conn);
        assert_eq!(
            details,
            vec![
                (
                    "2026-06-15".to_string(),
                    10 * 60 * 1000,
                    3000,
                    start,
                    midnight
                ),
                ("2026-06-16".to_string(), 10 * 60 * 1000, 0, midnight, end),
            ],
            "跨零点会话应按本地日期拆成两段，字数只计入开始日期"
        );

        let sessions = session_rows(conn);
        assert_eq!(sessions.len(), 1);
        assert_eq!(
            (sessions[0].1, sessions[0].2, sessions[0].3),
            (start, end, 3000)
        );

        assert_eq!(
            serde_json::to_string(&repo.find_all().unwrap()).unwrap(),
            records_before,
            "会话提交后 readRecord 的所有行与字段必须完全不变"
        );
        assert_eq!(
            repo.list_all_daily().unwrap(),
            daily_before,
            "会话提交后 readRecordDaily 必须不变"
        );
    }

    /// 两次会话间隔 ≤20 分钟并入同一会话；超过 20 分钟另起新会话
    #[test]
    fn test_save_read_session_merges_within_20_minutes() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let t0 = local_ms(2026, 6, 15, 10, 0);
        let t1 = t0 + 60_000;
        // 第二次会话开始 = 第一次结束 + 恰好 20 分钟（边界值应合并）
        let t2 = t1 + CONTINUOUS_READ_SESSION_GAP_MS;
        let t3 = t2 + 30_000;
        assert!(repo
            .save_read_session(&make_session("连续书", "作者乙", "u://cont", t0, t1, 100))
            .unwrap());
        assert!(repo
            .save_read_session(&make_session("连续书", "作者乙", "u://cont", t2, t3, 200))
            .unwrap());

        let sessions = session_rows(conn);
        assert_eq!(sessions.len(), 1, "20 分钟内间隔应并入同一会话");
        assert_eq!(
            (sessions[0].1, sessions[0].2, sessions[0].3),
            (t0, t3, 300),
            "合并后取最早开始、最新结束，words 累加"
        );
        let details = detail_rows(conn);
        assert_eq!(details.len(), 1);
        assert_eq!(
            (details[0].1, details[0].2, details[0].3, details[0].4),
            (90_000, 300, t0, t3),
            "明细时长/字数/首末阅读时间按两次会话累计"
        );

        // 第三次会话与最近会话间隔 20 分钟 + 1ms → 另起会话
        let t4 = t3 + CONTINUOUS_READ_SESSION_GAP_MS + 1;
        let t5 = t4 + 10_000;
        assert!(repo
            .save_read_session(&make_session("连续书", "作者乙", "u://cont", t4, t5, 50))
            .unwrap());
        let sessions = session_rows(conn);
        assert_eq!(sessions.len(), 2, "超过 20 分钟应另起会话");
        assert_eq!((sessions[1].1, sessions[1].2, sessions[1].3), (t4, t5, 50));
        assert_eq!(
            detail_rows(conn)[0].1,
            100_000,
            "逐日明细继续累加第三次会话时长"
        );

        // 会话提交不触碰既有 readRecord / readRecordDaily
        assert!(
            repo.get_by_pk("", "连续书", "作者乙").unwrap().is_none(),
            "会话提交不得在 readRecord 建行"
        );
        assert!(
            repo.list_all_daily().unwrap().is_empty(),
            "readRecordDaily 不得变化"
        );
    }

    /// 同一次会话重复提交幂等去重：不重复写会话/明细
    #[test]
    fn test_save_read_session_dedup_same_session() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let start = local_ms(2026, 6, 15, 12, 0);
        let end = start + 60_000;
        let session = make_session("去重书", "作者丙", "u://dedup", start, end, 800);

        assert!(repo.save_read_session(&session).unwrap());
        assert!(
            !repo.save_read_session(&session).unwrap(),
            "重复提交应返回 false"
        );

        assert_eq!(session_rows(conn).len(), 1, "不得产生重复会话");
        let details = detail_rows(conn);
        assert_eq!(details.len(), 1);
        assert_eq!(
            (details[0].1, details[0].2),
            (60_000, 800),
            "明细不得重复累加"
        );
        assert!(
            repo.get_by_pk("", "去重书", "作者丙").unwrap().is_none(),
            "会话提交不得在 readRecord 建行（总时长只由原有写路径维护）"
        );
        assert!(
            repo.list_all_daily().unwrap().is_empty(),
            "readRecordDaily 不得变化"
        );
    }

    /// 书级 disableReadRecord=true 时跳过写入；重新开启后恢复
    #[test]
    fn test_save_read_session_skips_disabled_book() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let book_url = "https://book.example/disabled";
        conn.execute(
            "INSERT INTO books (bookUrl, name, author, disableReadRecord)
             VALUES (?1, '关闭书', '作者丁', 1)",
            params![book_url],
        )
        .unwrap();

        let start = local_ms(2026, 6, 15, 13, 0);
        let end = start + 60_000;
        let session = make_session("关闭书", "作者丁", book_url, start, end, 500);
        assert!(
            !repo.save_read_session(&session).unwrap(),
            "书级关闭应跳过写入"
        );
        assert!(session_rows(conn).is_empty());
        assert!(detail_rows(conn).is_empty());
        assert!(repo.get_by_pk("", "关闭书", "作者丁").unwrap().is_none());

        conn.execute(
            "UPDATE books SET disableReadRecord = 0 WHERE bookUrl = ?1",
            params![book_url],
        )
        .unwrap();
        assert!(
            repo.save_read_session(&session).unwrap(),
            "重新开启后应恢复写入"
        );
        assert_eq!(session_rows(conn).len(), 1);
    }

    /// 书名/作者归一化：折叠连续空白并去首尾空白；非法会话跳过
    #[test]
    fn test_save_read_session_normalizes_identity_and_rejects_invalid() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let start = local_ms(2026, 6, 15, 14, 0);
        let end = start + 60_000;
        // 非法时间区间
        assert!(!repo
            .save_read_session(&make_session("书", "作者", "u://x", end, start, 10))
            .unwrap());
        assert!(!repo
            .save_read_session(&make_session("书", "作者", "u://x", start, start, 10))
            .unwrap());

        assert!(repo
            .save_read_session(&make_session(
                "  归一  书\t名  ",
                " 作者　甲的 名字 ",
                "u://norm",
                start,
                end,
                321,
            ))
            .unwrap());

        // 归一化后的书名/作者落在会话表；readRecord 不被创建
        let (session_book, session_author): (String, String) = conn
            .query_row(
                "SELECT bookName, bookAuthor FROM readRecordSession LIMIT 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert_eq!(session_book, "归一 书 名");
        assert_eq!(session_author, "作者 甲的 名字");
        assert!(
            repo.get_by_pk("", "归一 书 名", "作者 甲的 名字")
                .unwrap()
                .is_none(),
            "会话提交不得在 readRecord 建行"
        );
        let details = detail_rows(conn);
        assert_eq!(details.len(), 1);
        assert_eq!(details[0].2, 321);
    }

    /// 删书路径写阅读记录快照：章节索引/位置/章节标题（以 chapters 刷新）/封面
    #[test]
    fn test_delete_book_writes_read_record_snapshot() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let book_url = "https://book.example/snapshot";
        conn.execute(
            "INSERT INTO books (bookUrl, name, author, durChapterIndex, durChapterPos,
                                durChapterTitle, coverUrl, customCoverUrl)
             VALUES (?1, '快照书', '快照作者', 2, 42, '旧标题', 'https://cover.example/o.jpg',
                     'https://cover.example/custom.jpg')",
            params![book_url],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO chapters (url, title, isVolume, baseUrl, bookUrl, \"index\", isVip, isPay)
             VALUES ('https://book.example/snapshot/ch2', '第二章 真实标题', 0,
                     'https://book.example', ?1, 2, 0, 0)",
            params![book_url],
        )
        .unwrap();
        repo.upsert("快照书", 1000).unwrap();

        // 无阅读记录的另一本书：删除不得创建快照行
        conn.execute(
            "INSERT INTO books (bookUrl, name, author) VALUES ('u://no-record', '无记录书', '甲')",
            [],
        )
        .unwrap();

        crate::BookRepository::new(conn)
            .delete_by_url(book_url)
            .unwrap();
        crate::BookRepository::new(conn)
            .delete_by_url("u://no-record")
            .unwrap();

        // 阅读器真实写入路径（putReadRecord）创建的记录作者为空串，
        // 书作者非空时快照仍应命中该主记录
        let record = repo.get_by_pk("", "快照书", "").unwrap().unwrap();
        assert_eq!(record.last_chapter_index, 2, "快照应写入阅读章节索引");
        assert_eq!(record.last_chapter_pos, 42, "快照应写入章节内位置");
        assert_eq!(
            record.last_chapter_title.as_deref(),
            Some("第二章 真实标题"),
            "存在章节行时应以 chapters.title 刷新章节标题"
        );
        assert_eq!(
            record.cover_url.as_deref(),
            Some("https://cover.example/custom.jpg"),
            "封面应优先取 customCoverUrl"
        );
        assert_eq!(record.read_time, 1000, "快照不改变阅读时长");
        assert!(repo.get_by_pk("", "无记录书", "甲").unwrap().is_none());
        assert!(crate::BookRepository::new(conn)
            .find_by_url(book_url)
            .unwrap()
            .is_none());
    }

    /// 删书快照定位优先级：作者精确匹配优先于空作者行；两者都没有时回退主记录
    #[test]
    fn test_delete_book_snapshot_locates_exact_then_blank_then_primary() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        // 1) 书作者精确匹配的行优先于 author='' 的行
        let book_url = "https://book.example/snap-priority";
        conn.execute(
            "INSERT INTO books (bookUrl, name, author, durChapterIndex, durChapterPos)
             VALUES (?1, '优先级书', '书作者', 5, 55)",
            params![book_url],
        )
        .unwrap();
        repo.upsert_full("", "优先级书", "", 100, 10).unwrap();
        repo.upsert_full("", "优先级书", "书作者", 200, 20).unwrap();
        crate::BookRepository::new(conn)
            .delete_by_url(book_url)
            .unwrap();
        let exact = repo.get_by_pk("", "优先级书", "书作者").unwrap().unwrap();
        assert_eq!(exact.last_chapter_index, 5);
        assert_eq!(exact.last_chapter_pos, 55);
        let blank = repo.get_by_pk("", "优先级书", "").unwrap().unwrap();
        assert_eq!(blank.last_chapter_index, -1, "非命中行不得被更新");

        // 2) 无精确作者也无空作者行：回退仓储的选取主记录
        let book_url2 = "https://book.example/snap-primary";
        conn.execute(
            "INSERT INTO books (bookUrl, name, author, durChapterIndex, durChapterPos)
             VALUES (?1, '回退书', '书作者二', 3, 33)",
            params![book_url2],
        )
        .unwrap();
        repo.upsert_full("", "回退书", "其他作者", 300, 30).unwrap();
        crate::BookRepository::new(conn)
            .delete_by_url(book_url2)
            .unwrap();
        let primary = repo.get_by_pk("", "回退书", "其他作者").unwrap().unwrap();
        assert_eq!(primary.last_chapter_index, 3);
        assert_eq!(primary.last_chapter_pos, 33);
    }

    /// 合并后的会话再提交其中一段：不新增记录、不重复累加明细
    #[test]
    fn test_save_read_session_dedup_segment_after_merge() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let t0 = local_ms(2026, 6, 15, 11, 0);
        let t1 = t0 + 60_000;
        let t2 = t1 + 5 * 60 * 1000;
        let t3 = t2 + 30_000;
        let first = make_session("合并去重书", "作者甲", "u://merge-dedup", t0, t1, 100);
        let second = make_session("合并去重书", "作者甲", "u://merge-dedup", t2, t3, 200);
        assert!(repo.save_read_session(&first).unwrap());
        assert!(repo.save_read_session(&second).unwrap());
        assert_eq!(session_rows(conn).len(), 1);
        let details_before = detail_rows(conn);

        // 合并后的会话覆盖 [t0, t3]：再提交其中任意一段都应视为重复
        assert!(
            !repo.save_read_session(&first).unwrap(),
            "合并后重提前半段应幂等跳过"
        );
        assert!(
            !repo.save_read_session(&second).unwrap(),
            "合并后重提后半段应幂等跳过"
        );
        let sessions = session_rows(conn);
        assert_eq!(sessions.len(), 1, "不得新增重复会话");
        assert_eq!(
            (sessions[0].1, sessions[0].2, sessions[0].3),
            (t0, t3, 300),
            "既有会话不得被改动"
        );
        assert_eq!(detail_rows(conn), details_before, "逐日明细不得重复累加");
    }

    /// 按书名删除阅读记录：会话/明细同时按归一化书名匹配，并在同一事务清理
    #[test]
    fn test_delete_by_book_name_matches_normalized_session_name() {
        let db = crate::init_in_memory_database().unwrap();
        let conn = db.connection();
        let repo = ReadRecordRepository::new(conn);

        let start = local_ms(2026, 6, 15, 12, 0);
        let end = start + 60_000;
        // 会话写入时书名被归一化为「归一 书名」
        assert!(repo
            .save_read_session(&make_session(
                "  归一   书名 ",
                "作者",
                "u://norm-delete",
                start,
                end,
                100,
            ))
            .unwrap());
        repo.upsert("归一  书名", 500).unwrap();

        // 调用方传入的原始书名与归一化结果不同（多个空格），仍应命中
        assert!(repo.delete_by_book_name("归一  书名").unwrap());
        assert!(session_rows(conn).is_empty(), "会话应按归一化书名删除");
        assert!(detail_rows(conn).is_empty(), "明细应按归一化书名删除");
        assert_eq!(repo.count().unwrap(), 0, "readRecord 行应删除");
    }
}
