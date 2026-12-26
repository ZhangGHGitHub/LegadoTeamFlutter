//! TagGroupRule Repository — tag_group_rules 表数据访问层
//!
//! 对齐参考版 `data/repository/TagGroupRuleRepository.kt` 的核心面：
//! getAll / insert / update / delete（管理屏 CRUD；归组应用见
//! [`crate::repository::tag_group_applier`]）。
//!
//! 参考版实体**无 enabled**（全部规则参与归组），id 口径同
//! [`super::highlight_tag_rule_repository`]（自增主键惯例，契约 §2.58 登记）。

use rusqlite::{params, Connection};

use legado_core::models::TagGroupRule;
use legado_core::{LegadoError, LegadoResult};

/// 查询列（与 row_to_rule 的索引一一对应）
const SELECT_COLUMNS: &str = "SELECT id, pattern, groupName, \"order\"
    FROM tag_group_rules";

/// 标签分组规则数据访问层
pub struct TagGroupRuleRepository<'a> {
    conn: &'a Connection,
}

impl<'a> TagGroupRuleRepository<'a> {
    pub fn new(conn: &'a Connection) -> Self {
        Self { conn }
    }

    /// 插入标签分组规则，返回规则 ID
    ///
    /// id > 0 时按主键 upsert（INSERT OR REPLACE）；id = 0 时自增插入。
    pub fn insert(&self, rule: &TagGroupRule) -> LegadoResult<i64> {
        if rule.id > 0 {
            self.conn
                .execute(
                    "INSERT OR REPLACE INTO tag_group_rules
                     (id, pattern, groupName, \"order\")
                     VALUES (?1, ?2, ?3, ?4)",
                    params![rule.id, rule.pattern, rule.groupName, rule.order,],
                )
                .map_err(|e| LegadoError::Database(format!("插入标签分组规则失败: {e}")))?;
            Ok(rule.id)
        } else {
            self.conn
                .execute(
                    "INSERT INTO tag_group_rules
                     (pattern, groupName, \"order\")
                     VALUES (?1, ?2, ?3)",
                    params![rule.pattern, rule.groupName, rule.order,],
                )
                .map_err(|e| LegadoError::Database(format!("插入标签分组规则失败: {e}")))?;
            Ok(self.conn.last_insert_rowid())
        }
    }

    /// 按 ID 删除，返回是否实际删除（不级联删除已建组与书籍组归属，
    /// 对齐参考版）
    pub fn delete(&self, id: i64) -> LegadoResult<bool> {
        let rows = self
            .conn
            .execute("DELETE FROM tag_group_rules WHERE id = ?1", params![id])
            .map_err(|e| LegadoError::Database(format!("删除标签分组规则失败: {e}")))?;
        Ok(rows > 0)
    }

    /// 全部规则（按 `"order"` 升序、同值按 id——归组应用/管理屏共用口径）
    pub fn find_all(&self) -> LegadoResult<Vec<TagGroupRule>> {
        let mut stmt = self
            .conn
            .prepare(&format!("{SELECT_COLUMNS} ORDER BY \"order\" ASC, id ASC"))
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;
        let rows = stmt
            .query_map([], row_to_rule)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }

    /// 规则总数
    pub fn count(&self) -> LegadoResult<i64> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM tag_group_rules", [], |row| row.get(0))
            .map_err(|e| LegadoError::Database(format!("计数查询失败: {e}")))?;
        Ok(count)
    }
}

/// 行数据映射为 TagGroupRule（列顺序与 SELECT_COLUMNS 一致）
fn row_to_rule(row: &rusqlite::Row<'_>) -> rusqlite::Result<TagGroupRule> {
    Ok(TagGroupRule {
        id: row.get(0)?,
        pattern: row.get(1)?,
        groupName: row.get(2)?,
        order: row.get(3)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_rule(pattern: &str, group_name: &str, order: i32) -> TagGroupRule {
        TagGroupRule {
            id: 0,
            pattern: pattern.to_string(),
            groupName: group_name.to_string(),
            order,
        }
    }

    #[test]
    fn test_insert_autoincrement_and_find_all_order() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = TagGroupRuleRepository::new(db.connection());
        let id1 = repo.insert(&make_rule("b", "组B", 5)).unwrap();
        let id2 = repo.insert(&make_rule("a", "组A", 1)).unwrap();
        assert!(id1 > 0 && id2 > id1);

        let all = repo.find_all().unwrap();
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].groupName, "组A", "order 升序");
        assert_eq!(all[1].groupName, "组B");
    }

    #[test]
    fn test_insert_with_explicit_id_replaces() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = TagGroupRuleRepository::new(db.connection());
        let mut rule = make_rule("p", "g", 0);
        let id = repo.insert(&rule).unwrap();
        rule.id = id;
        rule.groupName = "改后".to_string();
        repo.insert(&rule).unwrap();
        assert_eq!(repo.count().unwrap(), 1);
        let all = repo.find_all().unwrap();
        assert_eq!(all[0].groupName, "改后");
    }

    #[test]
    fn test_delete() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = TagGroupRuleRepository::new(db.connection());
        let id = repo.insert(&make_rule("p", "g", 0)).unwrap();
        assert!(repo.delete(id).unwrap());
        assert!(!repo.delete(id).unwrap());
        assert_eq!(repo.count().unwrap(), 0);
    }

    #[test]
    fn test_defaults_roundtrip() {
        // 缺省列：order 默认 0、pattern/groupName 空串
        let db = crate::init_in_memory_database().unwrap();
        db.connection()
            .execute("INSERT INTO tag_group_rules (groupName) VALUES ('g')", [])
            .unwrap();
        let rule = TagGroupRuleRepository::new(db.connection())
            .find_all()
            .unwrap()
            .remove(0);
        assert_eq!(rule.order, 0);
        assert_eq!(rule.pattern, "");
        assert_eq!(rule.groupName, "g");
    }
}
