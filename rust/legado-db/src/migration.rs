//! 数据库迁移管理
//!
//! 提供基于版本号的增量迁移框架：
//! - `Migration` trait 定义单次迁移的行为（含 up/down）
//! - `MigrationRegistry` 注册表管理所有版本间的迁移
//! - 使用 SQLite `user_version` PRAGMA 追踪当前版本

pub mod book_characters_v120;
pub mod book_marks_v118;
pub mod companion_groups_v122;
pub mod daily_seconds_v107;
pub mod disable_read_record_v117;
pub mod highlight_rule_columns_v110;
pub mod migrations;
pub mod origin_book_url_v109;
pub mod privacy_flags_v119;
pub mod read_record_session_v123;
pub mod read_record_v113;
pub mod reverse_toc_display_v116;
pub mod room_align_v105;
pub mod rss_next_content_url_v111;
pub mod rule_fields_v114;
pub mod schema_align_v104;
pub mod scope_source_v108;
pub mod search_book_score_v106;
pub mod servers_table_v112;
pub mod source_check_state_v115;
pub mod tag_rules_v121;

use rusqlite::Connection;

use legado_core::{LegadoError, LegadoResult};

use crate::schema;

/// 迁移 trait：定义从版本 from_version 升级到 to_version 的行为
pub trait Migration: Send + Sync {
    /// 起始版本号
    #[allow(clippy::wrong_self_convention)]
    fn from_version(&self) -> u32;
    /// 目标版本号
    fn to_version(&self) -> u32;
    /// 迁移描述
    fn description(&self) -> &str;
    /// 执行升级
    fn up(&self, conn: &Connection) -> LegadoResult<()>;
    /// 执行回退
    fn down(&self, conn: &Connection) -> LegadoResult<()>;
}

/// 迁移注册表 — 管理所有版本间的迁移
pub struct MigrationRegistry {
    migrations: Vec<Box<dyn Migration>>,
}

impl MigrationRegistry {
    pub fn new() -> Self {
        let mut registry = Self {
            migrations: Vec::new(),
        };
        registry.register_defaults();
        registry
    }

    /// 注册所有内置迁移
    fn register_defaults(&mut self) {
        self.register(Box::new(migrations::Migration90To91));
        self.register(Box::new(migrations::Migration91To92));
        self.register(Box::new(migrations::Migration92To93));
        self.register(Box::new(migrations::Migration93To94));
        self.register(Box::new(migrations::Migration94To95));
        self.register(Box::new(migrations::Migration95To96));
        self.register(Box::new(migrations::Migration96To97));
        self.register(Box::new(migrations::Migration97To98));
        self.register(Box::new(migrations::Migration98To99));
        self.register(Box::new(migrations::Migration99To100));
        self.register(Box::new(migrations::Migration100To101));
        self.register(Box::new(migrations::Migration101To102));
        self.register(Box::new(migrations::Migration102To103));
        self.register(Box::new(schema_align_v104::Migration103To104));
        self.register(Box::new(room_align_v105::Migration104To105));
        self.register(Box::new(search_book_score_v106::Migration105To106));
        self.register(Box::new(daily_seconds_v107::Migration106To107));
        self.register(Box::new(scope_source_v108::Migration107To108));
        self.register(Box::new(origin_book_url_v109::Migration108To109));
        self.register(Box::new(highlight_rule_columns_v110::Migration109To110));
        self.register(Box::new(rss_next_content_url_v111::Migration110To111));
        self.register(Box::new(servers_table_v112::Migration111To112));
        self.register(Box::new(read_record_v113::Migration112To113));
        self.register(Box::new(rule_fields_v114::Migration113To114));
        self.register(Box::new(source_check_state_v115::Migration114To115));
        self.register(Box::new(reverse_toc_display_v116::Migration115To116));
        self.register(Box::new(disable_read_record_v117::Migration116To117));
        self.register(Box::new(book_marks_v118::Migration117To118));
        self.register(Box::new(privacy_flags_v119::Migration118To119));
        self.register(Box::new(book_characters_v120::Migration119To120));
        // 批3：新增 Migration120To121（highlight_tag_rules / tag_group_rules）
        self.register(Box::new(tag_rules_v121::Migration120To121));
        // 智能伴生分组 D3：新增 Migration121To122（播种五条伴生分组行）
        self.register(Box::new(companion_groups_v122::Migration121To122));
        // T2 项 4：新增 Migration122To123（readRecordDetail / readRecordSession 两表）
        self.register(Box::new(read_record_session_v123::Migration122To123));
    }

    /// 注册单个迁移
    pub fn register(&mut self, migration: Box<dyn Migration>) {
        self.migrations.push(migration);
        self.migrations.sort_by_key(|m| m.from_version());
    }

    /// 获取当前数据库版本（user_version）
    pub fn current_version(conn: &Connection) -> LegadoResult<u32> {
        let version: u32 = conn
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .map_err(|e| LegadoError::Database(format!("查询版本失败: {e}")))?;
        Ok(version)
    }

    /// 从指定版本迁移到最新版本
    pub fn migrate_to_latest(&self, conn: &Connection) -> LegadoResult<()> {
        let current = Self::current_version(conn)?;
        self.migrate_to(conn, schema::SCHEMA_VERSION, current)
    }

    /// 从当前版本迁移到目标版本
    pub fn migrate_to(&self, conn: &Connection, target: u32, current: u32) -> LegadoResult<()> {
        if current >= target {
            return Ok(());
        }

        // 如果是全新数据库（版本 0），直接初始化 schema
        if current == 0 {
            schema::init_schema(conn)?;
            conn.pragma_update(None, "user_version", target)
                .map_err(|e| LegadoError::Database(format!("设置版本失败: {e}")))?;
            return Ok(());
        }

        let applicable: Vec<_> = self
            .migrations
            .iter()
            .filter(|m| m.from_version() >= current && m.to_version() <= target)
            .collect();

        for migration in applicable {
            let from = migration.from_version();
            let to = migration.to_version();
            eprintln!("执行迁移 v{from} -> v{to}: {}", migration.description());
            // 每条迁移（含版本号推进）作为一个原子单元：中断/失败时整体回滚，
            // 避免残留 `*_vNNN` 临时表或「表已删但版本号未推进」的半成品态
            // 导致下次开库 "table already exists" 直接启动失败（B18）。
            let savepoint = format!("migration_v{to}");
            with_savepoint(
                conn,
                &savepoint,
                &format!("迁移 v{from} -> v{to}"),
                |conn| {
                    migration.up(conn)?;
                    conn.pragma_update(None, "user_version", to)
                        .map_err(|e| LegadoError::Database(format!("更新版本失败: {e}")))?;
                    Ok(())
                },
            )?;
        }

        Ok(())
    }

    /// 获取所有已注册的迁移列表
    pub fn list_migrations(&self) -> Vec<(u32, u32, &str)> {
        self.migrations
            .iter()
            .map(|m| (m.from_version(), m.to_version(), m.description()))
            .collect()
    }
}

impl Default for MigrationRegistry {
    fn default() -> Self {
        Self::new()
    }
}

/// 向后兼容的 MigrationManager 类型别名
pub type MigrationManager = MigrationRegistry;

/// 在 SAVEPOINT 内执行一段迁移逻辑（B18）
///
/// 用 SAVEPOINT 而非 `BEGIN`：迁移链可能被外层事务包裹（调用方已有事务），
/// SAVEPOINT 允许嵌套且失败时 `ROLLBACK TO` 只回滚本段。成功 `RELEASE`。
/// 失败路径上连接保持原有事务状态（不会留下悬空事务），由调用方决定外层回滚。
pub(crate) fn with_savepoint<T, F>(
    conn: &Connection,
    name: &str,
    context: &str,
    f: F,
) -> LegadoResult<T>
where
    F: FnOnce(&Connection) -> LegadoResult<T>,
{
    conn.execute_batch(&format!("SAVEPOINT {name}"))
        .map_err(|e| LegadoError::Database(format!("{context}: 开启保存点失败: {e}")))?;
    match f(conn) {
        Ok(value) => {
            conn.execute_batch(&format!("RELEASE {name}"))
                .map_err(|e| LegadoError::Database(format!("{context}: 释放保存点失败: {e}")))?;
            Ok(value)
        }
        Err(err) => {
            // 回滚失败不覆盖原始错误（原始错误更有诊断价值）
            let _ = conn.execute_batch(&format!("ROLLBACK TO {name}; RELEASE {name}"));
            Err(err)
        }
    }
}

/// 安全添加列（如果不存在）
///
/// column 允许传入带双引号的列名（如 `"group"`/`"read"` 等 SQLite 关键字列），
/// 存在性检测时会去除引号后再与 PRAGMA table_info 返回的裸列名比较。
pub(crate) fn add_column_if_not_exists(
    conn: &Connection,
    table: &str,
    column: &str,
    definition: &str,
) -> LegadoResult<()> {
    let bare = column.trim_matches('"');
    let sql = format!("PRAGMA table_info({table})");
    let mut stmt = conn
        .prepare(&sql)
        .map_err(|e| LegadoError::Database(format!("查询表结构失败: {e}")))?;

    let exists: bool = stmt
        .query_map([], |row| {
            let name: String = row.get(1)?;
            Ok(name == bare)
        })
        .map_err(|e| LegadoError::Database(format!("遍历表结构失败: {e}")))?
        .filter_map(|r| r.ok())
        .any(|b| b);

    if !exists {
        let alter = format!("ALTER TABLE {table} ADD COLUMN {column} {definition}");
        conn.execute_batch(&alter)
            .map_err(|e| LegadoError::Database(format!("ALTER TABLE 失败: {e}")))?;
    }
    Ok(())
}

/// 检查表是否存在
pub(crate) fn table_exists(conn: &Connection, table: &str) -> LegadoResult<bool> {
    let sql = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?";
    let count: i32 = conn
        .query_row(sql, [table], |row| row.get(0))
        .map_err(|e| LegadoError::Database(format!("查询表是否存在失败: {e}")))?;
    Ok(count > 0)
}

/// 检查列是否存在（供迁移幂等检测）
pub(crate) fn column_exists(conn: &Connection, table: &str, column: &str) -> LegadoResult<bool> {
    let bare = column.trim_matches('"');
    let sql = format!("PRAGMA table_info({table})");
    let mut stmt = conn
        .prepare(&sql)
        .map_err(|e| LegadoError::Database(format!("查询表结构失败: {e}")))?;
    let exists = stmt
        .query_map([], |row| {
            let name: String = row.get(1)?;
            Ok(name == bare)
        })
        .map_err(|e| LegadoError::Database(format!("遍历表结构失败: {e}")))?
        .filter_map(|r| r.ok())
        .any(|b| b);
    Ok(exists)
}

/// 返回表主键列名（按 pk 序号排序）
pub(crate) fn primary_key_columns(conn: &Connection, table: &str) -> LegadoResult<Vec<String>> {
    let sql = format!("PRAGMA table_info({table})");
    let mut stmt = conn
        .prepare(&sql)
        .map_err(|e| LegadoError::Database(format!("查询表结构失败: {e}")))?;
    let mut cols: Vec<(i32, String)> = stmt
        .query_map([], |row| {
            let name: String = row.get(1)?;
            let pk: i32 = row.get(5)?;
            Ok((pk, name))
        })
        .map_err(|e| LegadoError::Database(format!("遍历表结构失败: {e}")))?
        .filter_map(|r| r.ok())
        .filter(|(pk, _)| *pk > 0)
        .collect();
    cols.sort_by_key(|(pk, _)| *pk);
    Ok(cols.into_iter().map(|(_, n)| n).collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::connection::Database;

    /// 创建指定版本的数据库（不自动迁移）
    fn create_db_at_version(version: u32) -> Database {
        let db = Database::open_in_memory_raw().unwrap();
        let conn = db.connection();
        // 创建 v90 基础 schema（不含 mainJs 和 auto_task_rules）
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS book_sources (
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
                eventListener INTEGER NOT NULL DEFAULT 0,
                customButton INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(bookSourceUrl)
            );",
        )
        .unwrap();
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS books (
                bookUrl TEXT NOT NULL DEFAULT '',
                name TEXT NOT NULL DEFAULT '',
                author TEXT NOT NULL DEFAULT '',
                PRIMARY KEY(bookUrl)
            );",
        )
        .unwrap();
        conn.pragma_update(None, "user_version", version).unwrap();
        db
    }

    fn column_exists(conn: &Connection, table: &str, column: &str) -> bool {
        let sql = format!("PRAGMA table_info({table})");
        let mut stmt = conn.prepare(&sql).unwrap();
        let result = stmt
            .query_map([], |row| {
                let name: String = row.get(1)?;
                Ok(name == column)
            })
            .unwrap()
            .filter_map(|r| r.ok())
            .any(|b| b);
        result
    }

    #[test]
    fn test_migration_registry_list() {
        let registry = MigrationRegistry::new();
        let list = registry.list_migrations();
        // 批9a：新增 Migration118To119（isPrivate）→ 29
        // R42 阶段 2A：新增 Migration119To120（book_character_profiles）→ 30
        // 批3：新增 Migration120To121（highlight_tag_rules/tag_group_rules）→ 31
        // 智能伴生分组 D3：新增 Migration121To122（伴生分组播种）→ 32
        // T2 项 4：新增 Migration122To123（readRecordDetail / readRecordSession）→ 33
        assert_eq!(list.len(), 33);
        assert_eq!(list[0].0, 90);
        assert_eq!(list[0].1, 91);
    }

    #[test]
    fn test_migration_90_to_99_full_chain() {
        let db = create_db_at_version(90);
        let conn = db.connection();

        // v90 没有 mainJs 列
        assert!(!column_exists(conn, "book_sources", "mainJs"));
        // v90 没有 auto_task_rules 表
        assert!(!table_exists(conn, "auto_task_rules").unwrap());

        // 执行迁移到 v99
        let registry = MigrationRegistry::new();
        registry.migrate_to(conn, 99, 90).unwrap();

        // 验证版本
        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, 99);

        // 验证 mainJs 列存在
        assert!(column_exists(conn, "book_sources", "mainJs"));

        // 验证 auto_task_rules 表存在
        assert!(table_exists(conn, "auto_task_rules").unwrap());

        // 验证高亮相关表存在
        assert!(table_exists(conn, "highlights").unwrap());
        assert!(table_exists(conn, "highlightRules").unwrap());
    }

    #[test]
    fn test_migration_91_to_99() {
        let db = create_db_at_version(91);
        let conn = db.connection();
        // 手动添加 mainJs 列（模拟 v91 状态）
        conn.execute_batch("ALTER TABLE book_sources ADD COLUMN mainJs TEXT")
            .unwrap();

        assert!(column_exists(conn, "book_sources", "mainJs"));
        assert!(!table_exists(conn, "auto_task_rules").unwrap());

        let registry = MigrationRegistry::new();
        registry.migrate_to(conn, 99, 91).unwrap();

        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, 99);
        assert!(table_exists(conn, "auto_task_rules").unwrap());
    }

    #[test]
    fn test_migration_94_to_99() {
        let db = create_db_at_version(94);
        let conn = db.connection();
        conn.execute_batch("ALTER TABLE book_sources ADD COLUMN mainJs TEXT")
            .unwrap();
        conn.execute_batch(schema::CREATE_AUTO_TASK_RULES).unwrap();

        let registry = MigrationRegistry::new();
        registry.migrate_to(conn, 99, 94).unwrap();

        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, 99);
    }

    #[test]
    fn test_migration_no_op_when_current() {
        let db = create_db_at_version(99);
        let conn = db.connection();

        let registry = MigrationRegistry::new();
        registry.migrate_to(conn, 99, 99).unwrap();

        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, 99);
    }

    #[test]
    fn test_migration_93_to_94_creates_table() {
        let db = create_db_at_version(93);
        let conn = db.connection();
        conn.execute_batch("ALTER TABLE book_sources ADD COLUMN mainJs TEXT")
            .unwrap();

        assert!(!table_exists(conn, "auto_task_rules").unwrap());

        let registry = MigrationRegistry::new();
        registry.migrate_to(conn, 94, 93).unwrap();

        assert!(table_exists(conn, "auto_task_rules").unwrap());
        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, 94);
    }

    #[test]
    fn test_migration_93_to_94_down() {
        let db = create_db_at_version(94);
        let conn = db.connection();
        conn.execute_batch("ALTER TABLE book_sources ADD COLUMN mainJs TEXT")
            .unwrap();
        conn.execute_batch(schema::CREATE_AUTO_TASK_RULES).unwrap();

        // down should drop auto_task_rules
        let m = migrations::Migration93To94;
        m.down(conn).unwrap();
        assert!(!table_exists(conn, "auto_task_rules").unwrap());
    }

    #[test]
    fn test_fresh_db_auto_migration() {
        let db = Database::open_in_memory().unwrap();
        let conn = db.connection();
        let version = MigrationRegistry::current_version(conn).unwrap();
        assert_eq!(version, crate::schema::SCHEMA_VERSION);
        assert!(table_exists(conn, "auto_task_rules").unwrap());
        assert!(column_exists(conn, "book_sources", "mainJs"));
        assert!(table_exists(conn, "dictRules").unwrap());
        assert!(table_exists(conn, "keyboardAssists").unwrap());
        assert!(table_exists(conn, "ruleSubs").unwrap());
        assert!(column_exists(conn, "searchBooks", "bookScore"));
        assert!(column_exists(conn, "replace_rules", "scopeSource"));
        // [P2-8] books 补 originBookUrl 列（换源后当前书源详情页地址）
        assert!(column_exists(conn, "books", "originBookUrl"));
        // [P2-11] highlightRules 补 uuid/applyToBody 双列（导入去重 + 正文匹配开关）
        assert!(column_exists(conn, "highlightRules", "uuid"));
        assert!(column_exists(conn, "highlightRules", "applyToBody"));
        // [P1-2] rssSources 补 nextContentUrl（原版正文下一页规则）
        assert!(column_exists(conn, "rssSources", "nextContentUrl"));
        // [批28] highlightRules 补 group（规则分组）、rssSources 补 enableReadRecord
        assert!(column_exists(conn, "highlightRules", "group"));
        assert!(column_exists(conn, "rssSources", "enableReadRecord"));
        // [批3] v121 标签规则两表
        assert!(table_exists(conn, "highlight_tag_rules").unwrap());
        assert!(table_exists(conn, "tag_group_rules").unwrap());
    }

    #[test]
    fn test_table_exists_helper() {
        let db = Database::open_in_memory_raw().unwrap();
        let conn = db.connection();
        assert!(!table_exists(conn, "nonexistent").unwrap());
        conn.execute_batch("CREATE TABLE test_table (id INTEGER)")
            .unwrap();
        assert!(table_exists(conn, "test_table").unwrap());
    }
}
