//! Migration121To122 — 播种五条智能伴生分组行（智能伴生分组 D3）
//!
//! 参考版依据（`legado-with-MD3`）：
//! - `data/AppDatabase.kt` `onOpen` 种子段：`insert into book_groups
//!   (groupId, groupName, 'order', show) select <id>, <名称>, <order>, 0
//!   where not exists (...)` 五行（默认隐藏）；
//! - `data/entities/BookGroup.kt:30-44`：`IdReading=-20` / `IdUnread=-21` /
//!   `IdReadFinished=-22` / `IdReadFinishedUpdate=-23` /
//!   `IdReadFinishedComplete=-24`；
//! - `data/dao/BookDao.kt`：成员按阅读进度判定（`durChapterIndex` /
//!   `durChapterPos` / `totalChapterNum` / `canUpdate` 四条 SQL），
//!   **不走 `books.group` 字段**——UI 所有「移入分组」入口均过滤
//!   `groupId > 0`，负数编号永不写入书籍分组位掩码。
//!
//! 种子行（与参考版逐值一致）：
//!
//! | groupId | groupName | order | show |
//! |---------|-----------|-------|------|
//! | -20     | 在读      | -30   | 0    |
//! | -21     | 未读      | -29   | 0    |
//! | -22     | 已读      | -28   | 0    |
//! | -23     | 连载已读  | -27   | 0    |
//! | -24     | 完本已读  | -26   | 0    |
//!
//! 仅插入 `groupId`/`groupName`/`"order"`/`show` 四列（与参考版种子同列集），
//! 其余列走表默认值（`cover` NULL、`enableRefresh` 1、`bookSort` -1、
//! `onlyUpdateRead` 0、`isPrivate` 0），兼容 v119 之前尚无 `isPrivate`
//! 列的旧库形态。
//!
//! 幂等：`INSERT OR IGNORE`（`book_groups` 除主键外无唯一约束），同 id 行
//! 已存在时跳过——用户改名/显隐/排序结果不被覆盖，重复执行不产生重复行。
//! 开库自愈 [`crate::migration::migrations::repair_legacy_columns`] 复用
//! [`ensure_companion_groups_v122`]，兜住「新库首开」「版本已到 122 但缺行
//! （如手工构造的旧备份恢复后）」「版本号门禁失效」三类场景。
//!
//! 备份：导出走 `find_all()` 全行（含五行）；恢复为逐行 upsert
//! （`INSERT OR REPLACE`，无清表语义）→ 旧备份（无伴生组行）恢复后五行
//! 仍保留，且下次开库自愈再兜底。

use rusqlite::{params, Connection};

use legado_core::LegadoResult;

use crate::migration::{column_exists, table_exists, Migration};

/// 五条伴生分组种子行（groupId, groupName, order）——逐值对齐参考版
/// `AppDatabase.kt` onOpen 种子段与 `BookGroup.kt:30-44` 常量
const COMPANION_GROUP_SEEDS: [(i64, &str, i32); 5] = [
    (-20, "在读", -30),
    (-21, "未读", -29),
    (-22, "已读", -28),
    (-23, "连载已读", -27),
    (-24, "完本已读", -26),
];

/// 幂等播种五条伴生分组行（迁移与开库自愈共用）
///
/// 可在任意版本安全重复执行：
/// - `book_groups` 表不存在时直接跳过（新库首开时 `repair_legacy_columns`
///   先于 `init_schema` 运行）；
/// - 表缺少本应用标准列（`show` 等）时跳过：真实旧库（上游/参考版
///   `BookGroup` 实体自始含 `show`）不会出现该形态，仅手工构造的最小
///   测试夹具（如 `privacy_flags_v119` 的 v118 表）会命中——此时本仓库
///   全列查询同样不可用，播种跳过而非阻断开库；
/// - 行已存在（含用户改名/显隐/排序后的行）时 `INSERT OR IGNORE` 跳过，
///   不覆盖用户数据、不产生重复行。
pub fn ensure_companion_groups_v122(conn: &Connection) -> LegadoResult<()> {
    if !table_exists(conn, "book_groups")? {
        return Ok(());
    }
    if !column_exists(conn, "book_groups", "show")? {
        return Ok(());
    }
    for (group_id, group_name, order) in COMPANION_GROUP_SEEDS {
        conn.execute(
            "INSERT OR IGNORE INTO book_groups (groupId, groupName, \"order\", show)
             VALUES (?1, ?2, ?3, 0)",
            params![group_id, group_name, order],
        )
        .map_err(|e| {
            legado_core::LegadoError::Database(format!("播种伴生分组「{group_name}」失败: {e}"))
        })?;
    }
    Ok(())
}

/// 从 v121 升级到 v122：播种五条智能伴生分组行
pub struct Migration121To122;

impl Migration for Migration121To122 {
    fn from_version(&self) -> u32 {
        121
    }

    fn to_version(&self) -> u32 {
        122
    }

    fn description(&self) -> &str {
        "播种五条智能伴生分组行（在读/未读/已读/连载已读/完本已读，groupId -20..-24，order -30..-26，默认隐藏 show=0）"
    }

    fn up(&self, conn: &Connection) -> LegadoResult<()> {
        ensure_companion_groups_v122(conn)
    }

    fn down(&self, _conn: &Connection) -> LegadoResult<()> {
        // 伴生组行是展示层元数据：旧版本书架按 show=0 过滤不显示，
        // 保留行不影响旧版本逻辑；回退只需降低 user_version（由注册表负责）。
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::migration::MigrationRegistry;
    use crate::{BookGroup, BookGroupRepository};

    /// 按 groupId 升序读取全部负数编号行（groupId, groupName, order, show）
    fn companion_rows(conn: &Connection) -> Vec<(i64, String, i32, i32)> {
        let mut stmt = conn
            .prepare(
                "SELECT groupId, groupName, \"order\", show FROM book_groups
                 WHERE groupId < 0 ORDER BY groupId",
            )
            .unwrap();
        stmt.query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .unwrap()
        .map(|r| r.unwrap())
        .collect()
    }

    /// 新库（init_schema + 播种）：五行齐备，id/名称/order/show 与参考版一致
    #[test]
    fn test_ensure_companion_groups_v122_seeds_five_rows() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        ensure_companion_groups_v122(&conn).unwrap();

        assert_eq!(
            companion_rows(&conn),
            vec![
                (-24, "完本已读".to_string(), -26, 0),
                (-23, "连载已读".to_string(), -27, 0),
                (-22, "已读".to_string(), -28, 0),
                (-21, "未读".to_string(), -29, 0),
                (-20, "在读".to_string(), -30, 0),
            ],
            "五条伴生分组行应逐值对齐参考版 AppDatabase.kt 种子"
        );
        // 其余列走表默认：isPrivate=0（UI 禁设私密）、enableRefresh=1、cover NULL
        let (is_private, enable_refresh): (i32, i32) = conn
            .query_row(
                "SELECT isPrivate, enableRefresh FROM book_groups WHERE groupId = -20",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert_eq!(is_private, 0);
        assert_eq!(enable_refresh, 1);
    }

    /// 幂等：重复执行不产生重复行；用户改名/显隐/排序结果不被覆盖
    #[test]
    fn test_ensure_companion_groups_v122_idempotent_and_preserves_edits() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        ensure_companion_groups_v122(&conn).unwrap();

        // 用户修改（分组管理页允许的三种操作：改名/显隐/拖拽排序）
        conn.execute(
            "UPDATE book_groups SET groupName = '在追', show = 1, \"order\" = 3
             WHERE groupId = -20",
            [],
        )
        .unwrap();

        ensure_companion_groups_v122(&conn).unwrap();
        ensure_companion_groups_v122(&conn).unwrap();

        let count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM book_groups WHERE groupId < 0",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(count, 5, "重复播种不得产生重复行");
        let (name, show, order): (String, i32, i32) = conn
            .query_row(
                "SELECT groupName, show, \"order\" FROM book_groups WHERE groupId = -20",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .unwrap();
        assert_eq!(name, "在追", "播种不得覆盖用户改名");
        assert_eq!(show, 1, "播种不得覆盖用户显隐设置");
        assert_eq!(order, 3, "播种不得覆盖用户排序");
    }

    /// 表不存在时安全跳过（新库首开：repair 先于 init_schema 运行）
    #[test]
    fn test_ensure_companion_groups_v122_skips_missing_table() {
        let conn = Connection::open_in_memory().unwrap();
        // 空库（无 book_groups 表）：不报错、不建表
        ensure_companion_groups_v122(&conn).unwrap();
        assert!(!crate::migration::table_exists(&conn, "book_groups").unwrap());
    }

    /// 表缺应用标准列（`show`）时跳过不报错
    ///
    /// `privacy_flags_v119` 的 v118 手工夹具即该形态（仅
    /// groupId/groupName/"order"）；真实旧库（上游/参考版 `BookGroup`
    /// 实体自始含 `show`）不会出现，播种不得阻断开库自愈/迁移。
    #[test]
    fn test_ensure_companion_groups_v122_skips_nonstandard_table() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch(
            "CREATE TABLE book_groups (
                groupId INTEGER NOT NULL,
                groupName TEXT NOT NULL,
                \"order\" INTEGER NOT NULL,
                PRIMARY KEY(groupId)
            );",
        )
        .unwrap();

        ensure_companion_groups_v122(&conn).unwrap();

        let count: i64 = conn
            .query_row("SELECT COUNT(*) FROM book_groups", [], |row| row.get(0))
            .unwrap();
        assert_eq!(count, 0, "缺 show 列应跳过播种而非写库报错");
    }

    /// 注册表路径：v121 旧库 → v122 版本推进且补种五行，既有用户分组完好
    #[test]
    fn test_migration_121_to_122_via_registry_advances_version() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        // v121 形态：无伴生组行，只有用户分组
        conn.execute(
            "INSERT INTO book_groups (groupId, groupName, \"order\") VALUES (1, '科幻', 0)",
            [],
        )
        .unwrap();
        conn.pragma_update(None, "user_version", 121).unwrap();

        MigrationRegistry::new().migrate_to_latest(&conn).unwrap();
        assert_eq!(
            MigrationRegistry::current_version(&conn).unwrap(),
            crate::schema::SCHEMA_VERSION
        );
        assert_eq!(
            companion_rows(&conn).len(),
            5,
            "v122 迁移应补种五条伴生分组行"
        );
        let (name,): (String,) = conn
            .query_row(
                "SELECT groupName FROM book_groups WHERE groupId = 1",
                [],
                |row| Ok((row.get(0)?,)),
            )
            .unwrap();
        assert_eq!(name, "科幻", "升级不得丢既有数据");

        // 重复迁移（版本已最新）：幂等不报错
        MigrationRegistry::new().migrate_to_latest(&conn).unwrap();
        assert_eq!(companion_rows(&conn).len(), 5);
    }

    /// 开库自愈路径：user_version 已到 122 但缺行（如手工构造的旧备份恢复），
    /// `repair_legacy_columns` 兜住
    #[test]
    fn test_repair_legacy_columns_heals_missing_companion_groups() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        // 模拟「版本已到 122 但缺行」：先播种再删除负数组行
        ensure_companion_groups_v122(&conn).unwrap();
        conn.execute("DELETE FROM book_groups WHERE groupId < 0", [])
            .unwrap();
        conn.pragma_update(None, "user_version", 122).unwrap();

        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();
        assert_eq!(companion_rows(&conn).len(), 5, "自愈应补种缺失的伴生分组行");
        // 幂等：再次执行不报错、不重复
        crate::migration::migrations::repair_legacy_columns(&conn).unwrap();
        assert_eq!(companion_rows(&conn).len(), 5);
    }

    /// 备份恢复场景：旧备份（无伴生组行）逐行 upsert 恢复后五行仍保留
    ///
    /// 恢复侧机制 = `BookGroupRepository::upsert` 逐行 `INSERT OR REPLACE`
    /// （`backup_api.rs` 分组恢复同此，无清表语义）：备份里没有的行不受影响。
    #[test]
    fn test_companion_groups_survive_backup_restore() {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        ensure_companion_groups_v122(&conn).unwrap();

        // 模拟旧备份恢复：备份仅含一个用户分组行（无伴生组行），逐行 upsert
        let repo = BookGroupRepository::new(&conn);
        repo.upsert(&BookGroup {
            group_id: 7,
            group_name: "旧备份组".to_string(),
            cover: None,
            order: 0,
            enable_refresh: true,
            show: true,
            book_sort: -1,
            only_update_read: false,
            is_private: false,
        })
        .unwrap();

        assert_eq!(
            companion_rows(&conn).len(),
            5,
            "旧备份恢复不得清除伴生分组行"
        );
        let (name,): (String,) = conn
            .query_row(
                "SELECT groupName FROM book_groups WHERE groupId = 7",
                [],
                |row| Ok((row.get(0)?,)),
            )
            .unwrap();
        assert_eq!(name, "旧备份组", "备份行应正常恢复");
    }
}
