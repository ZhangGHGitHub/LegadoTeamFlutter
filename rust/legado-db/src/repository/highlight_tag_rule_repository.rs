//! HighlightTagRule Repository — highlight_tag_rules 表数据访问层
//!
//! 对齐参考版 `data/repository/HighlightTagRuleRepository.kt` 的核心面：
//! getEnabled / insert / update / delete / findById / moveOrder（拖拽排序
//! 未提供 FFI，契约 §2.57 差异登记；order 字段 JSON 保真）。
//!
//! id 口径：参考版实体默认 id 为 `System.currentTimeMillis()`，我方沿用
//! `highlightRules`/`replace_rules` 的自增主键惯例（id>0 按主键 upsert，
//! id=0 自增插入）。

use rusqlite::{params, Connection};

use legado_core::models::HighlightTagRule;
use legado_core::{LegadoError, LegadoResult};

/// 查询列（与 row_to_rule 的索引一一对应）
const SELECT_COLUMNS: &str = "SELECT id, title, pattern, enabled, \"order\"
    FROM highlight_tag_rules";

/// 高亮标签规则数据访问层
pub struct HighlightTagRuleRepository<'a> {
    conn: &'a Connection,
}

impl<'a> HighlightTagRuleRepository<'a> {
    pub fn new(conn: &'a Connection) -> Self {
        Self { conn }
    }

    /// 插入高亮标签规则，返回规则 ID
    ///
    /// id > 0 时按主键 upsert（INSERT OR REPLACE，对齐 `highlightRules`
    /// 惯例）；id = 0 时自增插入。
    pub fn insert(&self, rule: &HighlightTagRule) -> LegadoResult<i64> {
        if rule.id > 0 {
            self.conn
                .execute(
                    "INSERT OR REPLACE INTO highlight_tag_rules
                     (id, title, pattern, enabled, \"order\")
                     VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![
                        rule.id,
                        rule.title,
                        rule.pattern,
                        rule.enabled as i32,
                        rule.order,
                    ],
                )
                .map_err(|e| LegadoError::Database(format!("插入高亮标签规则失败: {e}")))?;
            Ok(rule.id)
        } else {
            self.conn
                .execute(
                    "INSERT INTO highlight_tag_rules
                     (title, pattern, enabled, \"order\")
                     VALUES (?1, ?2, ?3, ?4)",
                    params![rule.title, rule.pattern, rule.enabled as i32, rule.order,],
                )
                .map_err(|e| LegadoError::Database(format!("插入高亮标签规则失败: {e}")))?;
            Ok(self.conn.last_insert_rowid())
        }
    }

    /// 按 ID 删除，返回是否实际删除
    pub fn delete(&self, id: i64) -> LegadoResult<bool> {
        let rows = self
            .conn
            .execute("DELETE FROM highlight_tag_rules WHERE id = ?1", params![id])
            .map_err(|e| LegadoError::Database(format!("删除高亮标签规则失败: {e}")))?;
        Ok(rows > 0)
    }

    /// 全部规则（按 `"order"` 升序、同值按 id——求值/管理屏共用口径）
    pub fn find_all(&self) -> LegadoResult<Vec<HighlightTagRule>> {
        self.query(
            &format!("{SELECT_COLUMNS} ORDER BY \"order\" ASC, id ASC"),
            &[],
        )
    }

    /// 启用规则（对齐参考版 `getEnabled()`，详情页求值入口）
    pub fn find_enabled(&self) -> LegadoResult<Vec<HighlightTagRule>> {
        self.query(
            &format!("{SELECT_COLUMNS} WHERE enabled = 1 ORDER BY \"order\" ASC, id ASC"),
            &[],
        )
    }

    /// 按 ID 查询
    pub fn find_by_id(&self, id: i64) -> LegadoResult<Option<HighlightTagRule>> {
        let mut stmt = self
            .conn
            .prepare(&format!("{SELECT_COLUMNS} WHERE id = ?1"))
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;
        let mut rows = stmt
            .query_map(params![id], row_to_rule)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?;
        match rows.next() {
            Some(Ok(rule)) => Ok(Some(rule)),
            Some(Err(e)) => Err(LegadoError::Database(format!("查询失败: {e}"))),
            None => Ok(None),
        }
    }

    /// 规则总数
    pub fn count(&self) -> LegadoResult<i64> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM highlight_tag_rules", [], |row| {
                row.get(0)
            })
            .map_err(|e| LegadoError::Database(format!("计数查询失败: {e}")))?;
        Ok(count)
    }

    fn query(
        &self,
        sql: &str,
        params: &[&dyn rusqlite::ToSql],
    ) -> LegadoResult<Vec<HighlightTagRule>> {
        let mut stmt = self
            .conn
            .prepare(sql)
            .map_err(|e| LegadoError::Database(format!("准备查询失败: {e}")))?;
        let rows = stmt
            .query_map(params, row_to_rule)
            .map_err(|e| LegadoError::Database(format!("查询失败: {e}")))?
            .filter_map(|r| r.ok())
            .collect();
        Ok(rows)
    }
}

/// 行数据映射为 HighlightTagRule（列顺序与 SELECT_COLUMNS 一致）
fn row_to_rule(row: &rusqlite::Row<'_>) -> rusqlite::Result<HighlightTagRule> {
    let enabled: i32 = row.get(3)?;
    Ok(HighlightTagRule {
        id: row.get(0)?,
        title: row.get(1)?,
        pattern: row.get(2)?,
        enabled: enabled != 0,
        order: row.get(4)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_rule(title: &str, pattern: &str, enabled: bool, order: i32) -> HighlightTagRule {
        HighlightTagRule {
            id: 0,
            title: title.to_string(),
            pattern: pattern.to_string(),
            enabled,
            order,
        }
    }

    #[test]
    fn test_insert_autoincrement_and_find_all_order() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = HighlightTagRuleRepository::new(db.connection());
        let id1 = repo.insert(&make_rule("后", "b", true, 5)).unwrap();
        let id2 = repo.insert(&make_rule("前", "a", true, 1)).unwrap();
        assert!(id1 > 0 && id2 > id1, "自增主键递增");

        let all = repo.find_all().unwrap();
        assert_eq!(all.len(), 2);
        // order 升序：id2（order=1）在前
        assert_eq!(all[0].id, id2);
        assert_eq!(all[0].title, "前");
        assert_eq!(all[1].title, "后");
    }

    #[test]
    fn test_insert_same_order_tie_break_by_id() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = HighlightTagRuleRepository::new(db.connection());
        repo.insert(&make_rule("甲", "x", true, 0)).unwrap();
        repo.insert(&make_rule("乙", "y", true, 0)).unwrap();
        let all = repo.find_all().unwrap();
        assert_eq!(all[0].title, "甲", "同 order 按 id 升序");
        assert_eq!(all[1].title, "乙");
    }

    #[test]
    fn test_insert_with_explicit_id_replaces() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = HighlightTagRuleRepository::new(db.connection());
        let mut rule = make_rule("规则1", "abc", true, 0);
        let id = repo.insert(&rule).unwrap();
        rule.id = id;
        rule.title = "更新后".to_string();
        rule.enabled = false;
        repo.insert(&rule).unwrap();
        assert_eq!(repo.count().unwrap(), 1);
        let found = repo.find_by_id(id).unwrap().unwrap();
        assert_eq!(found.title, "更新后");
        assert!(!found.enabled, "enabled=false 应落库");
    }

    #[test]
    fn test_find_enabled_filters_disabled() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = HighlightTagRuleRepository::new(db.connection());
        repo.insert(&make_rule("启用", "a", true, 0)).unwrap();
        repo.insert(&make_rule("禁用", "b", false, 1)).unwrap();

        let enabled = repo.find_enabled().unwrap();
        assert_eq!(enabled.len(), 1);
        assert_eq!(enabled[0].title, "启用");
        assert_eq!(repo.find_all().unwrap().len(), 2, "find_all 不过滤");
    }

    #[test]
    fn test_delete() {
        let db = crate::init_in_memory_database().unwrap();
        let repo = HighlightTagRuleRepository::new(db.connection());
        let id = repo.insert(&make_rule("规则", "p", true, 0)).unwrap();
        assert!(repo.delete(id).unwrap());
        assert!(!repo.delete(id).unwrap(), "重复删除返回 false");
        assert!(repo.find_by_id(id).unwrap().is_none());
    }

    #[test]
    fn test_defaults_roundtrip() {
        // 缺省列：enabled 默认 1、order 默认 0、title/pattern 空串
        let db = crate::init_in_memory_database().unwrap();
        db.connection()
            .execute("INSERT INTO highlight_tag_rules (pattern) VALUES ('x')", [])
            .unwrap();
        let rule = HighlightTagRuleRepository::new(db.connection())
            .find_all()
            .unwrap()
            .remove(0);
        assert!(rule.enabled);
        assert_eq!(rule.order, 0);
        assert_eq!(rule.title, "");
    }
}
