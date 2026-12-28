//! Migration122To123 — 阅读记录逐书逐日明细 + 阅读会话两张新表（T2 第一批项 4）
//!
//! 参考版依据（`legado-with-MD3`）：
//! - `data/entities/readRecord/ReadRecordDetail.kt:7-30`：`readRecordDetail`
//!   主键 `(deviceId, bookName, bookAuthor, date)`，列 `readTime/readWords/
//!   firstReadTime/lastReadTime`；
//! - `data/entities/readRecord/ReadRecordSession.kt:9-47` 与 Room schema 133：
//!   `readRecordSession` 自增 `id` + `deviceId/bookName/bookAuthor/bookUrl` +
//!   `startTime/endTime/words`。
//!
//! 本批只做数据记录（建表 + 写入路径），查询接口与界面后续批；两表无外键，
//! 不触碰既有 `readRecord` / `readRecordDaily`（热力图仍用 `readRecordDaily`）。
//!
//! 幂等：`CREATE TABLE IF NOT EXISTS`。开库自愈
//! [`crate::migration::migrations::repair_legacy_columns`] 复用
//! [`ensure_read_record_session_v123`]，兜住「user_version 已到 123 但缺表」
//! 与手工构造旧库场景。

use rusqlite::Connection;

use legado_core::LegadoResult;

use crate::migration::Migration;
use crate::schema::{CREATE_READ_RECORD_DETAIL, CREATE_READ_RECORD_SESSION};

/// 幂等创建 `readRecordDetail` / `readRecordSession` 两张表（迁移与开库自愈共用）
pub fn ensure_read_record_session_v123(conn: &Connection) -> LegadoResult<()> {
    conn.execute_batch(CREATE_READ_RECORD_DETAIL).map_err(|e| {
        legado_core::LegadoError::Database(format!("创建 readRecordDetail 表失败: {e}"))
    })?;
    conn.execute_batch(CREATE_READ_RECORD_SESSION)
        .map_err(|e| {
            legado_core::LegadoError::Database(format!("创建 readRecordSession 表失败: {e}"))
        })?;
    Ok(())
}

/// 从 v122 升级到 v123：新增阅读记录明细与会话表
pub struct Migration122To123;

impl Migration for Migration122To123 {
    fn from_version(&self) -> u32 {
        122
    }

    fn to_version(&self) -> u32 {
        123
    }

    fn description(&self) -> &str {
        "新增 readRecordDetail（逐书逐日明细）与 readRecordSession（阅读会话）两张表"
    }

    fn up(&self, conn: &Connection) -> LegadoResult<()> {
        ensure_read_record_session_v123(conn)
    }

    fn down(&self, _conn: &Connection) -> LegadoResult<()> {
        // 新表保留不影响旧版本逻辑；回退只需降低 user_version（由注册表负责）。
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::migration::{table_exists, MigrationRegistry};

    /// 旧库（v122）升级后正常打开：既有数据完好、user_version 推进、新表存在
    #[test]
    fn test_migration_122_to_123_old_db_opens_with_new_tables() {
        let dir = std::env::temp_dir().join("legado_db_test_migration_122_123");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(format!("v122_{}.db", std::process::id()));
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
        }
        let path_str = path.to_str().expect("临时路径须为合法 UTF-8");

        // 构造 v122 旧库：用最新 schema 建表后删除 v123 新表并登记旧版本，
        // 写入存量 readRecord 行验证升级不丢数据。
        {
            let conn = Connection::open(&path).unwrap();
            crate::schema::init_schema(&conn).unwrap();
            conn.execute_batch("DROP TABLE readRecordDetail; DROP TABLE readRecordSession;")
                .unwrap();
            conn.execute(
                "INSERT INTO readRecord (deviceId, bookName, author, readTime, lastRead)
                 VALUES ('', '旧库书', '旧作者', 123456, 789)",
                [],
            )
            .unwrap();
            conn.pragma_update(None, "user_version", 122).unwrap();
        }

        // 通过 Database::open 实际开库（自动迁移 + 连接池初始化）
        {
            let db = crate::Database::open(path_str).expect("v122 旧库升级后应能正常打开");
            let conn = db.connection();
            assert_eq!(MigrationRegistry::current_version(conn).unwrap(), 123);
            assert!(table_exists(conn, "readRecordDetail").unwrap());
            assert!(table_exists(conn, "readRecordSession").unwrap());
            let (read_time, last_read): (i64, i64) = conn
                .query_row(
                    "SELECT readTime, lastRead FROM readRecord
                     WHERE bookName = '旧库书' AND author = '旧作者'",
                    [],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                )
                .unwrap();
            assert_eq!(read_time, 123456, "升级不得丢既有阅读记录");
            assert_eq!(last_read, 789);

            // 接入写入能力：新表可正常插入并读回（会话自增 id）
            conn.execute(
                "INSERT INTO readRecordDetail
                 (deviceId, bookName, bookAuthor, date, readTime, readWords,
                  firstReadTime, lastReadTime)
                 VALUES ('', '旧库书', '旧作者', '2026-12-28', 60000, 1200, 1000, 61000)",
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO readRecordSession
                 (deviceId, bookName, bookAuthor, bookUrl, startTime, endTime, words)
                 VALUES ('', '旧库书', '旧作者', 'u://book', 1000, 61000, 1200)",
                [],
            )
            .unwrap();
            let session_id: i64 = conn
                .query_row("SELECT id FROM readRecordSession LIMIT 1", [], |row| {
                    row.get(0)
                })
                .unwrap();
            assert!(session_id > 0);
        }

        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
        }
    }

    /// 幂等：重复执行迁移与自愈不报错
    #[test]
    fn test_migration_122_to_123_idempotent() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        conn.pragma_update(None, "user_version", 122).unwrap();

        let registry = MigrationRegistry::new();
        registry.migrate_to_latest(&conn).unwrap();
        assert_eq!(
            MigrationRegistry::current_version(&conn).unwrap(),
            crate::schema::SCHEMA_VERSION
        );
        Migration122To123.up(&conn).unwrap();
        ensure_read_record_session_v123(&conn).unwrap();
    }

    /// 开库自愈：user_version 已到 123 但缺表（如手工构造/旧备份）时补建
    #[test]
    fn test_repair_legacy_columns_heals_missing_read_record_session_tables() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        conn.execute_batch("DROP TABLE readRecordDetail; DROP TABLE readRecordSession;")
            .unwrap();
        conn.pragma_update(None, "user_version", 123).unwrap();

        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();
        assert!(table_exists(&conn, "readRecordDetail").unwrap());
        assert!(table_exists(&conn, "readRecordSession").unwrap());
        // 重复执行仍幂等
        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();
    }
}
