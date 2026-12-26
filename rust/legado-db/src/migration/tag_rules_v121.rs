//! Migration120To121 — 新增 `highlight_tag_rules` / `tag_group_rules` 表
//! （批3 高亮标签规则 + 标签分组规则，契约 §2.57/§2.58）
//!
//! 逐列对齐参考版实体：
//! - `HighlightTagRule.kt`（表 `highlight_tag_rules`）：`id`/`title`/`pattern`/`enabled`/`order`
//! - `TagGroupRule.kt`（表 `tag_group_rules`）：`id`/`pattern`/`groupName`/`order`
//!
//! ```sql
//! CREATE TABLE IF NOT EXISTS highlight_tag_rules (
//!     id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
//!     title TEXT NOT NULL DEFAULT '',
//!     pattern TEXT NOT NULL DEFAULT '',
//!     enabled INTEGER NOT NULL DEFAULT 1,
//!     "order" INTEGER NOT NULL DEFAULT 0
//! );
//! CREATE TABLE IF NOT EXISTS tag_group_rules (
//!     id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
//!     pattern TEXT NOT NULL DEFAULT '',
//!     groupName TEXT NOT NULL DEFAULT '',
//!     "order" INTEGER NOT NULL DEFAULT 0
//! );
//! ```
//!
//! id 口径差异（契约 §2.57/§2.58 已登记）：参考版实体默认 id 为
//! `System.currentTimeMillis()`，我方沿用 `highlightRules`/`replace_rules`
//! 的自增主键惯例。两表**无外键、无索引**（管理屏全量小表查询，
//! `ORDER BY "order", id` 内存排序代价可忽略）。**不纳入备份**
//! （参考版 `Backup.kt`/`Restore.kt` 均无这两张表）。
//!
//! 幂等：`CREATE TABLE IF NOT EXISTS`，配合 `user_version` 门禁；
//! 开库自愈 `repair_legacy_columns` 复用 [`ensure_tag_rules_v121`]
//! 兜住「版本号已到 121 但缺表」场景。

use rusqlite::Connection;

use legado_core::LegadoResult;

use crate::migration::Migration;
use crate::schema::{CREATE_HIGHLIGHT_TAG_RULES, CREATE_TAG_GROUP_RULES};

/// 幂等建表（迁移与开库自愈共用）
///
/// 可在任意版本安全重复执行：表已存在时为空操作。
pub fn ensure_tag_rules_v121(conn: &Connection) -> LegadoResult<()> {
    conn.execute_batch(CREATE_HIGHLIGHT_TAG_RULES)
        .map_err(|e| {
            legado_core::LegadoError::Database(format!("创建 highlight_tag_rules 表失败: {e}"))
        })?;
    conn.execute_batch(CREATE_TAG_GROUP_RULES).map_err(|e| {
        legado_core::LegadoError::Database(format!("创建 tag_group_rules 表失败: {e}"))
    })
}

/// 从 v120 升级到 v121：建 `highlight_tag_rules` 与 `tag_group_rules` 表
pub struct Migration120To121;

impl Migration for Migration120To121 {
    fn from_version(&self) -> u32 {
        120
    }

    fn to_version(&self) -> u32 {
        121
    }

    fn description(&self) -> &str {
        "新增 highlight_tag_rules / tag_group_rules 表（批3 高亮标签规则 + 标签分组规则：id/title/pattern/enabled/order 与 id/pattern/groupName/order）"
    }

    fn up(&self, conn: &Connection) -> LegadoResult<()> {
        ensure_tag_rules_v121(conn)
    }

    fn down(&self, _conn: &Connection) -> LegadoResult<()> {
        // SQLite 不支持通用的 DROP 回滚语义；表保留不影响旧版本逻辑。
        // 回退只需降低 user_version（由注册表负责）。
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::migration::MigrationRegistry;

    fn table_exists(conn: &Connection, table: &str) -> bool {
        conn.query_row(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?1",
            [table],
            |row| row.get::<_, i64>(0),
        )
        .map(|c| c > 0)
        .unwrap()
    }

    fn column_exists(conn: &Connection, table: &str, column: &str) -> bool {
        conn.query_row(
            &format!("SELECT COUNT(*) FROM pragma_table_info('{table}') WHERE name = ?1"),
            [column],
            |row| row.get::<_, i64>(0),
        )
        .map(|c| c > 0)
        .unwrap()
    }

    /// 建表后两表列齐备（对齐参考版实体列）
    #[test]
    fn test_migration_120_to_121_creates_tables() {
        let conn = Connection::open_in_memory().unwrap();
        Migration120To121.up(&conn).unwrap();

        for column in ["id", "title", "pattern", "enabled", "order"] {
            assert!(
                column_exists(&conn, "highlight_tag_rules", column),
                "highlight_tag_rules 表应含 {column} 列"
            );
        }
        for column in ["id", "pattern", "groupName", "order"] {
            assert!(
                column_exists(&conn, "tag_group_rules", column),
                "tag_group_rules 表应含 {column} 列"
            );
        }
        // 参考版 TagGroupRule 无 enabled
        assert!(
            !column_exists(&conn, "tag_group_rules", "enabled"),
            "tag_group_rules 不应有 enabled 列（对齐参考版实体）"
        );

        // 默认值兜底：enabled=1、order=0、文本列空串
        conn.execute(
            "INSERT INTO highlight_tag_rules (pattern) VALUES ('科幻')",
            [],
        )
        .unwrap();
        let (enabled, order): (i64, i64) = conn
            .query_row(
                "SELECT enabled, \"order\" FROM highlight_tag_rules WHERE pattern = '科幻'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert_eq!(enabled, 1);
        assert_eq!(order, 0);

        conn.execute(
            "INSERT INTO tag_group_rules (pattern, groupName) VALUES ('校园', '青春')",
            [],
        )
        .unwrap();
        let (title,): (String,) = conn
            .query_row(
                "SELECT title FROM highlight_tag_rules WHERE pattern = '科幻'",
                [],
                |row| Ok((row.get(0)?,)),
            )
            .unwrap();
        assert_eq!(title, "", "title 缺省应为空串");
        let (group_name,): (String,) = conn
            .query_row(
                "SELECT groupName FROM tag_group_rules WHERE pattern = '校园'",
                [],
                |row| Ok((row.get(0)?,)),
            )
            .unwrap();
        assert_eq!(group_name, "青春");

        // 自增主键：id=0/缺省插入自动分配且互不重复
        conn.execute(
            "INSERT INTO highlight_tag_rules (title, pattern) VALUES ('a', 'x')",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO highlight_tag_rules (title, pattern) VALUES ('b', 'y')",
            [],
        )
        .unwrap();
        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM highlight_tag_rules", [], |row| {
                row.get(0)
            })
            .unwrap();
        // 共 3 行：前文默认值兜底验证插入 1 行 + 此处自增插入 2 行
        assert_eq!(count, 3);
    }

    /// 幂等：重复执行不报错，数据保留
    #[test]
    fn test_ensure_tag_rules_v121_idempotent() {
        let conn = Connection::open_in_memory().unwrap();
        ensure_tag_rules_v121(&conn).unwrap();
        conn.execute(
            "INSERT INTO tag_group_rules (pattern, groupName) VALUES ('p', 'g')",
            [],
        )
        .unwrap();

        ensure_tag_rules_v121(&conn).unwrap();
        ensure_tag_rules_v121(&conn).unwrap();

        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM tag_group_rules", [], |row| row.get(0))
            .unwrap();
        assert_eq!(count, 1, "重复建表不得丢数据");
    }

    /// 注册表路径：v120 旧库 → v121 版本推进且两表存在，旧数据完好
    #[test]
    fn test_migration_120_to_121_via_registry_advances_version() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        conn.execute("DROP TABLE highlight_tag_rules", []).unwrap();
        conn.execute("DROP TABLE tag_group_rules", []).unwrap();
        // v120 形态：既有关键表有数据
        conn.execute(
            "INSERT INTO book_marks (id, bookUrl, anchorJson) VALUES ('m1', 'https://a/1', '{}')",
            [],
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 120).unwrap();

        let registry = MigrationRegistry::new();
        registry.migrate_to_latest(&conn).unwrap();
        assert_eq!(
            MigrationRegistry::current_version(&conn).unwrap(),
            crate::schema::SCHEMA_VERSION
        );
        assert!(table_exists(&conn, "highlight_tag_rules"));
        assert!(table_exists(&conn, "tag_group_rules"));

        // v120 存量数据完好
        let marks: i64 = conn
            .query_row("SELECT COUNT(*) FROM book_marks", [], |row| row.get(0))
            .unwrap();
        assert_eq!(marks, 1, "升级不得丢既有数据");

        registry.migrate_to_latest(&conn).unwrap();
        assert_eq!(
            MigrationRegistry::current_version(&conn).unwrap(),
            crate::schema::SCHEMA_VERSION
        );
    }

    /// 开库自愈路径：user_version 已到 121 但缺表，`repair_legacy_columns` 兜住
    #[test]
    fn test_repair_legacy_columns_heals_missing_tag_rules() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        conn.execute("DROP TABLE highlight_tag_rules", []).unwrap();
        conn.execute("DROP TABLE tag_group_rules", []).unwrap();
        conn.pragma_update(None, "user_version", 121).unwrap();

        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();

        assert!(table_exists(&conn, "highlight_tag_rules"), "自愈应重建缺表");
        assert!(table_exists(&conn, "tag_group_rules"), "自愈应重建缺表");
        // 幂等：再次执行不报错
        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();
    }
}
