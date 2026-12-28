//! 阅读记录 API
//!
//! 提供阅读记录的增删查操作，通过 ReadRecordRepository 访问数据库。

use serde::Serialize;

use legado_core::LegadoResult;
use legado_db::ReadRecordRepository;

use crate::db_state::with_database;

/// 阅读记录 DTO（camelCase 对齐 Flutter `ReadRecord.fromJson`）
///
/// v113（批27）：13 字段对齐原版 `readRecord.json`/Room 实体；主键
/// `(deviceId, bookName, author)`，同名不同作者分行返回。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReadRecordDto {
    pub book_name: String,
    pub author: String,
    pub read_time: i64,
    pub last_read: i64,
    #[serde(default)]
    pub device_id: String,
    pub last_chapter_title: Option<String>,
    pub last_chapter_index: i32,
    pub last_chapter_pos: i32,
    pub cover_url: Option<String>,
    pub resolved_author: Option<String>,
    pub display_book_name: String,
    pub display_author: String,
    pub metadata_edited_at: i64,
}

/// 获取所有阅读记录（13 字段，按 readTime 降序）
pub fn get_read_records() -> LegadoResult<Vec<ReadRecordDto>> {
    with_database(|db| {
        let repo = ReadRecordRepository::new(db.connection());
        let records = repo.find_all()?;
        Ok(records
            .into_iter()
            .map(|r| ReadRecordDto {
                book_name: r.book_name,
                author: r.author,
                read_time: r.read_time,
                last_read: r.last_read,
                device_id: r.device_id,
                last_chapter_title: r.last_chapter_title,
                last_chapter_index: r.last_chapter_index,
                last_chapter_pos: r.last_chapter_pos,
                cover_url: r.cover_url,
                resolved_author: r.resolved_author,
                display_book_name: r.display_book_name,
                display_author: r.display_author,
                metadata_edited_at: r.metadata_edited_at,
            })
            .collect())
    })
}

/// 读取指定书籍的当前阅读时长；无记录时返回 0
pub fn get_read_time(book_name: &str) -> LegadoResult<i64> {
    with_database(|db| {
        let repo = ReadRecordRepository::new(db.connection());
        Ok(repo
            .get_record(book_name)?
            .map(|r| r.read_time)
            .unwrap_or(0))
    })
}

/// [批35b P3-1] 书级开关跳过写入时 [`upsert_read_record`] 的返回哨兵
///
/// Dart `putReadRecord` 据此返回 `false`，阅读器把本轮已累加的时长从
/// 会话基数回滚（否则关闭期间/陈旧副本窗口的时长会在同会话重开后补记）。
/// readTime 是累计毫秒数，正常值恒 `>= 0`，`-1` 不会与真实值冲突。
pub const READ_RECORD_SKIPPED: i64 = -1;

/// 添加/更新阅读记录，返回阅读时长；写入 lastRead=当前毫秒（对齐原版 upReadTime）
///
/// [热力图每日时长契约] 同步累加当日阅读时长到 readRecordDaily（热力图"每日时长"数据源）：
/// 按下限整秒差值入账，仅 > 0 时累加（本地时区日期，YYYY-MM-DD）。
///
/// readTime 单位为毫秒，而 readRecordDaily 契约为秒（readRecordDailyList 返回
/// `[{date, seconds}]`）。取「各自下限整秒再作差」而非「差值再除 1000」：两者对单次
/// 累加等价，但前者不会因频繁的小增量同步被反复截断丢秒，累计值不随调用次数漂移。
///
/// [批35b P3-1] 书级开关跳过时返回 [`READ_RECORD_SKIPPED`]（-1），供调用方
/// 回滚会话基数；正常写入返回传入的 `read_time`。
pub fn upsert_read_record(
    book_name: &str,
    read_time: i64,
    book_url: Option<&str>,
) -> LegadoResult<i64> {
    with_database(|db| {
        // [批35] 书籍级阅读记录开关守卫（对齐参考版
        // `ReadRecordRepository.saveReadSession` 写前判断）：
        // `book_url` 非空且该书 disableReadRecord=true 时整次跳过，
        // readRecord 与 readRecordDaily 均零写入；书籍不存在按无记录处理
        // （临时书/未落库书不阻断阅读）。Dart 侧另有本地短路，此处是
        // 「详情页切换后阅读器仍持有旧 Book 副本」的第二道保险。
        if let Some(url) = book_url.map(str::trim).filter(|u| !u.is_empty()) {
            let book_repo = legado_db::BookRepository::new(db.connection());
            if book_repo.is_read_record_disabled(url)? {
                return Ok(READ_RECORD_SKIPPED);
            }
        }
        let repo = ReadRecordRepository::new(db.connection());
        let existing = repo.get_record(book_name)?;
        let old_read_time = existing.as_ref().map(|r| r.read_time).unwrap_or(0);
        let seconds_delta = read_time / 1000 - old_read_time / 1000;
        let last_read = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let (device_id, author) = match existing {
            Some(r) => (r.device_id, r.author),
            None => (String::new(), String::new()),
        };
        repo.upsert_full(&device_id, book_name, &author, read_time, last_read)?;
        if seconds_delta > 0 {
            let today = chrono::Local::now().format("%Y-%m-%d").to_string();
            repo.add_daily_seconds(&today, seconds_delta)?;
        }
        Ok(read_time)
    })
}

/// 提交一次阅读会话（T2 第一批项 4，契约 §2.12 `readRecordCommitSession`）
///
/// 构造本机（`deviceId = ""`）会话并交给
/// [`legado_db::ReadRecordRepository::save_read_session`] 事务处理：
/// 书级 `disableReadRecord` 跳过、书名/作者归一化、同会话幂等去重、
/// 跨零点按日拆分明细、每段会话单独保存（不在写入时合并相邻会话）。
///
/// 只写 `readRecordSession` 与 `readRecordDetail`（契约 §2.12 最终口径）：
/// 不读写既有 `readRecord`（累计总时长/最后阅读时间），也不改动
/// `readRecordDaily`（全库按日秒数）——两者仍由 [`upsert_read_record`]
/// 写路径独家维护。
///
/// 返回是否实际写入（`false` = 书级关闭跳过、重复提交或 `end_time <= start_time`）。
pub fn commit_read_session(
    book_name: &str,
    book_author: &str,
    book_url: &str,
    start_time: i64,
    end_time: i64,
    words: i64,
) -> LegadoResult<bool> {
    with_database(|db| {
        let repo = ReadRecordRepository::new(db.connection());
        let session = legado_db::ReadRecordSession {
            id: 0,
            device_id: ReadRecordRepository::LOCAL_DEVICE_ID.to_string(),
            book_name: book_name.to_string(),
            book_author: book_author.to_string(),
            book_url: book_url.to_string(),
            start_time,
            end_time,
            words,
        };
        repo.save_read_session(&session)
    })
}

/// 删除指定书籍的阅读记录
pub fn delete_read_record(book_name: &str) -> LegadoResult<bool> {
    with_database(|db| {
        let repo = ReadRecordRepository::new(db.connection());
        repo.delete_by_book_name(book_name)
    })
}

/// 清空所有阅读记录
pub fn clear_read_records() -> LegadoResult<bool> {
    with_database(|db| {
        let repo = ReadRecordRepository::new(db.connection());
        repo.clear_all()?;
        Ok(true)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use legado_db::repository::Repository;

    #[test]
    fn test_read_record_crud() {
        let _db_guard = crate::db_state::ensure_test_db();

        // 添加记录
        let rt = upsert_read_record("测试书籍", 5000, None).unwrap();
        assert_eq!(rt, 5000);

        // 获取列表
        let records = get_read_records().unwrap();
        assert!(records.iter().any(|r| r.book_name == "测试书籍"));

        // 更新记录
        upsert_read_record("测试书籍", 8000, None).unwrap();
        let records = get_read_records().unwrap();
        let rec = records.iter().find(|r| r.book_name == "测试书籍").unwrap();
        assert_eq!(rec.read_time, 8000);

        // 删除记录
        assert!(delete_read_record("测试书籍").unwrap());
        let records = get_read_records().unwrap();
        assert!(!records.iter().any(|r| r.book_name == "测试书籍"));
    }

    /// [热力图每日时长契约] upsert 增量同步 readRecordDaily（热力图"每日时长"契约）：
    /// 无记录时增量 = 全量；已有时增量 = 差值；get_read_time 如实反映当前值。
    /// 单位口径（2026-09-11 修复）：readTime 为毫秒、readRecordDaily 契约为秒，
    /// 入账值按整秒差值折算（5000ms → 5s，3000ms 增量 → +3s）。
    #[test]
    fn test_upsert_syncs_daily_duration() {
        let _db_guard = crate::db_state::ensure_test_db();
        let today = chrono::Local::now().format("%Y-%m-%d").to_string();
        let year: i32 = today[..4].parse().unwrap();

        let before = daily_seconds_today(&today, year);

        // 无记录 → 增量为全量 5000ms = 5s
        upsert_read_record("每日聚合书", 5000, None).unwrap();
        assert_eq!(get_read_time("每日聚合书").unwrap(), 5000);
        // 已有 → 增量为差值 3000ms = 3s
        upsert_read_record("每日聚合书", 8000, None).unwrap();
        assert_eq!(get_read_time("每日聚合书").unwrap(), 8000);

        // 共享测试库中其他用例也会向当日累加，只断言本书两次增量（5s+3s=8s）均已入账
        let after = daily_seconds_today(&today, year);
        assert_eq!(
            after - before,
            8,
            "当日聚合应恰增 8 秒（5000ms+3000ms），实际增量: {}",
            after - before
        );
        // 查询不存在的书返回 0
        assert_eq!(get_read_time("无此书").unwrap(), 0);
    }

    /// [批27b P1-1 | 2026-10-28] 同名不同作者：写路径只以「主记录」旧值算每日增量
    ///
    /// 两行同名书：主记录 P（`author=''`，readTime=100_000ms）与另一作者 S
    /// （readTime=900_000ms）。upsert 传入主记录口径的新时长 160_000ms 后：
    /// - 主记录 readTime = 160_000（不吸收 S 的 900_000）；
    /// - S 行原样保留（写路径只碰主记录）；
    /// - readRecordDaily 仅 +60 秒（160_000/1000 − 100_000/1000）。
    ///
    /// Dart 侧会话基数必须同口径（`reader_notifier._primaryReadRecord`）：
    /// 若基数改为两行求和（旧实现），本用例的 900_000ms 会在每次会话被重复
    /// 叠加进主记录（红→绿回归锚点）。
    #[test]
    fn test_upsert_uses_primary_row_for_daily_delta() {
        let _db_guard = crate::db_state::ensure_test_db();
        let today = chrono::Local::now().format("%Y-%m-%d").to_string();
        let year: i32 = today[..4].parse().unwrap();
        let book = "主记录口径书";

        with_database(|db| {
            let repo = ReadRecordRepository::new(db.connection());
            repo.upsert_full("", book, "", 100_000, 10)?;
            repo.upsert_full("", book, "另一作者", 900_000, 99)?;
            Ok(())
        })
        .unwrap();

        let before = daily_seconds_today(&today, year);
        upsert_read_record(book, 160_000, None).unwrap();
        let after = daily_seconds_today(&today, year);

        assert_eq!(
            after - before,
            60,
            "每日增量应只按主记录差值（160s−100s），实际增量: {}",
            after - before
        );

        let records = get_read_records().unwrap();
        let primary = records
            .iter()
            .find(|r| r.book_name == book && r.author.is_empty())
            .expect("主记录应存在");
        assert_eq!(primary.read_time, 160_000);
        let other = records
            .iter()
            .find(|r| r.book_name == book && r.author == "另一作者")
            .expect("另一作者行应存在");
        assert_eq!(other.read_time, 900_000, "其他作者行不得被写路径覆盖");
    }

    /// 读取当日聚合秒数（无当日行返回 0）
    fn daily_seconds_today(today: &str, year: i32) -> i64 {
        with_database(|db| {
            let repo = ReadRecordRepository::new(db.connection());
            repo.list_daily_year(year)
        })
        .unwrap()
        .iter()
        .find(|(d, _)| d == today)
        .map(|(_, s)| *s)
        .unwrap_or(0)
    }

    /// [批35] 书级开关为真时写路径整次跳过（readRecord 与每日时长零写入），
    /// 重新开启后恢复写入。
    #[test]
    fn test_upsert_read_record_skips_when_book_disabled() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://batch35-read-record-guard.example.com/book/1";
        let book_name = "批35阅读记录守卫书";
        let today = chrono::Local::now().format("%Y-%m-%d").to_string();
        let year = chrono::Local::now()
            .format("%Y")
            .to_string()
            .parse::<i32>()
            .unwrap();

        with_database(|db| {
            let repo = legado_db::BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&legado_core::models::Book {
                book_url: book_url.to_string(),
                name: book_name.to_string(),
                origin: "https://batch35.example.com".to_string(),
                ..legado_core::models::Book::default()
            })
        })
        .expect("测试书入库失败");
        let _ = delete_read_record(book_name);

        let _ =
            crate::api::bookshelf::set_read_record_disabled(book_url, true).expect("开关置真失败");
        let before = daily_seconds_today(&today, year);
        let returned = upsert_read_record(book_name, 90_000, Some(book_url)).unwrap();
        assert_eq!(
            returned, READ_RECORD_SKIPPED,
            "跳过写入时应返回哨兵 -1（Dart 侧据此回滚会话基数）"
        );
        assert!(
            !get_read_records()
                .unwrap()
                .iter()
                .any(|r| r.book_name == book_name),
            "关闭后不得创建阅读记录"
        );
        assert_eq!(
            daily_seconds_today(&today, year),
            before,
            "关闭后不得累加每日阅读时长"
        );

        let _ =
            crate::api::bookshelf::set_read_record_disabled(book_url, false).expect("开关置假失败");
        upsert_read_record(book_name, 90_000, Some(book_url)).unwrap();
        assert!(
            get_read_records()
                .unwrap()
                .iter()
                .any(|r| r.book_name == book_name),
            "重新开启后应恢复写入"
        );

        // 清理（共享测试库不留固定行）
        let _ = delete_read_record(book_name);
        with_database(|db| {
            let _ = legado_db::BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }

    /// [批43 B10] `clear_read_records` 同步清空 readRecordDaily
    ///
    /// 修复前红态：只清 `readRecord`，清空后热力图「每日时长」仍显示历史值，
    /// 与「已清空」自相矛盾。
    #[test]
    fn test_clear_read_records_clears_daily_seconds() {
        let _db_guard = crate::db_state::ensure_test_db();
        let today = chrono::Local::now().format("%Y-%m-%d").to_string();
        let year: i32 = today[..4].parse().unwrap();

        // 写入一条阅读记录并产生当日时长
        upsert_read_record("清空每日书", 4000, None).unwrap();
        let before = daily_seconds_today(&today, year);
        assert!(before > 0, "写路径应产生当日时长");

        clear_read_records().unwrap();

        assert!(
            get_read_records().unwrap().is_empty(),
            "clearReadRecords 应清空 readRecord"
        );
        assert_eq!(
            daily_seconds_today(&today, year),
            0,
            "clearReadRecords 必须同时清空 readRecordDaily（B10）"
        );
    }

    /// [T2 项 4] `read_record_commit_session` 端到端：只写入会话 + 逐日明细，
    /// 既有 readRecord（总时长/最后阅读时间）与 readRecordDaily 完全不变，
    /// 重复提交幂等去重。
    #[test]
    fn test_read_record_commit_session_writes_session_detail_only() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book = "FFI会话提交书";
        let author = "FFI作者";
        let _ = delete_read_record(book);
        let today = chrono::Local::now().format("%Y-%m-%d").to_string();
        let year: i32 = today[..4].parse().unwrap();

        // 预置既有阅读记录（由原有 putReadRecord 写路径维护）：会话提交后必须原样保留
        upsert_read_record(book, 90_000, None).unwrap();
        let records_before = serde_json::to_string(&get_read_records().unwrap()).unwrap();
        let daily_before = daily_seconds_today(&today, year);

        let start = 1_800_000_000_000i64;
        let end = start + 120_000;
        assert!(
            commit_read_session(book, author, "u://ffi-session", start, end, 1500).unwrap(),
            "首次提交应写入"
        );
        assert!(
            !commit_read_session(book, author, "u://ffi-session", start, end, 1500).unwrap(),
            "同会话重复提交应去重"
        );

        // 只写两张新表：readRecord 全部行与字段、readRecordDaily 必须完全不变
        assert_eq!(
            serde_json::to_string(&get_read_records().unwrap()).unwrap(),
            records_before,
            "会话提交后 readRecord 的所有行和字段必须完全不变"
        );
        assert_eq!(
            daily_seconds_today(&today, year),
            daily_before,
            "会话提交后 readRecordDaily 必须不变"
        );

        let (session_count, detail_count, detail_time, detail_words): (i64, i64, i64, i64) =
            with_database(|db| {
                let conn = db.connection();
                let session_count: i64 = conn
                    .query_row(
                        "SELECT COUNT(*) FROM readRecordSession WHERE bookName = ?1",
                        rusqlite::params![book],
                        |row| row.get(0),
                    )
                    .map_err(|e| legado_core::LegadoError::Database(format!("查询失败: {e}")))?;
                let (detail_count, detail_time, detail_words): (i64, i64, i64) = conn
                    .query_row(
                        "SELECT COUNT(*), COALESCE(SUM(readTime), 0), COALESCE(SUM(readWords), 0)
                         FROM readRecordDetail WHERE bookName = ?1",
                        rusqlite::params![book],
                        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                    )
                    .map_err(|e| legado_core::LegadoError::Database(format!("查询失败: {e}")))?;
                Ok((session_count, detail_count, detail_time, detail_words))
            })
            .unwrap();
        assert_eq!(session_count, 1, "不得产生重复会话");
        assert_eq!(detail_count, 1, "应写入一条逐日明细");
        assert_eq!(detail_time, 120_000);
        assert_eq!(detail_words, 1500);

        let _ = delete_read_record(book);
    }

    /// [T2 项 4] 书级开关为真时 `read_record_commit_session` 整次跳过
    #[test]
    fn test_read_record_commit_session_skips_disabled_book() {
        let _db_guard = crate::db_state::ensure_test_db();
        let book_url = "https://t2-read-record-session-guard.example.com/book/1";
        let book_name = "FFI关闭记录会话书";

        with_database(|db| {
            let repo = legado_db::BookRepository::new(db.connection());
            let _ = repo.delete_by_url(book_url);
            repo.insert(&legado_core::models::Book {
                book_url: book_url.to_string(),
                name: book_name.to_string(),
                author: "FFI作者".to_string(),
                origin: "https://t2-guard.example.com".to_string(),
                ..legado_core::models::Book::default()
            })
        })
        .expect("测试书入库失败");
        let _ = delete_read_record(book_name);
        let _ =
            crate::api::bookshelf::set_read_record_disabled(book_url, true).expect("开关置真失败");

        let start = 1_800_001_000_000i64;
        let end = start + 60_000;
        assert!(
            !commit_read_session(book_name, "FFI作者", book_url, start, end, 300).unwrap(),
            "书级关闭应跳过"
        );
        let counts: (i64, i64) = with_database(|db| {
            let conn = db.connection();
            let sessions: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM readRecordSession WHERE bookName = ?1",
                    rusqlite::params![book_name],
                    |row| row.get(0),
                )
                .map_err(|e| legado_core::LegadoError::Database(format!("查询失败: {e}")))?;
            let records: i64 = conn
                .query_row(
                    "SELECT COUNT(*) FROM readRecord WHERE bookName = ?1",
                    rusqlite::params![book_name],
                    |row| row.get(0),
                )
                .map_err(|e| legado_core::LegadoError::Database(format!("查询失败: {e}")))?;
            Ok((sessions, records))
        })
        .unwrap();
        assert_eq!(counts, (0, 0), "关闭后不得写入会话/阅读记录");

        let _ = crate::api::bookshelf::set_read_record_disabled(book_url, false);
        assert!(
            commit_read_session(book_name, "FFI作者", book_url, start, end, 300).unwrap(),
            "重新开启后应恢复写入"
        );

        let _ = delete_read_record(book_name);
        with_database(|db| {
            let _ = legado_db::BookRepository::new(db.connection()).delete_by_url(book_url);
            Ok(())
        })
        .ok();
    }
}
