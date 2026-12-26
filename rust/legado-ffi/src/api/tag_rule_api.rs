//! 标签规则 FFI API（批3，契约 §2.57/§2.58）
//!
//! - 高亮标签规则（highlight_tag_rules 表）：CRUD + 详情页标签高亮求值；
//! - 标签分组规则（tag_group_rules 表）：CRUD + 全量/单书归组。
//!
//! 通过 JSON 序列化传参，遵循项目「复杂类型 FFI 用 JSON」决策。
//! 求值/归组的正则编译链与 §2.36 文本高亮一致（Java 方言适配 +
//! `regex_safe` 安全编译 + fancy-regex 回退，非法正则 warn 跳过）；
//! 纯函数语义在 `legado_core::models::tag_rule`（可单测）。

use legado_core::models::{
    parse_highlighted_tags, HighlightTagRule, TagGroupRule, TagHighlightEvaluation,
};
use legado_core::{LegadoError, LegadoResult};
use legado_db::{
    apply_tag_group_rules_to_all, apply_tag_group_rules_to_book, HighlightTagRuleRepository,
    TagGroupRuleRepository,
};

use crate::db_state::with_database;

// ─── 高亮标签规则（契约 §2.57）───────────────────────────────

/// 获取全部高亮标签规则（按 `"order"` 升序、同值按 id）
pub fn highlight_tag_rule_list() -> LegadoResult<Vec<HighlightTagRule>> {
    with_database(|db| HighlightTagRuleRepository::new(db.connection()).find_all())
}

/// 保存高亮标签规则，返回规则 ID
///
/// `rule_json` 为 HighlightTagRule JSON；id=0 自增新增，id>0 按主键
/// upsert（对齐 `highlight_rule_save` 惯例）。
pub fn highlight_tag_rule_save(rule_json: &str) -> LegadoResult<i64> {
    let rule: HighlightTagRule = serde_json::from_str(rule_json)
        .map_err(|e| LegadoError::Parser(format!("解析高亮标签规则 JSON 失败: {e}")))?;
    with_database(|db| HighlightTagRuleRepository::new(db.connection()).insert(&rule))
}

/// 按 ID 删除高亮标签规则，返回是否实际删除
pub fn highlight_tag_rule_delete(id: i64) -> LegadoResult<bool> {
    with_database(|db| HighlightTagRuleRepository::new(db.connection()).delete(id))
}

/// 详情页标签高亮求值（契约 §2.57 `highlightTagRuleEvaluate`）
///
/// `tags_json` 为字符串数组 JSON（详情页标签来源，如 kind 分类 +
/// 本地书文件大小）；仅启用规则参与，按 `(order, id)` 升序，每个标签
/// 取第一条命中规则（`legado_core::models::parse_highlighted_tags`，
/// 对齐参考版 `parseHighlightedTags`）。
pub fn highlight_tag_rule_evaluate(tags_json: &str) -> LegadoResult<TagHighlightEvaluation> {
    let tags: Vec<String> = serde_json::from_str(tags_json)
        .map_err(|e| LegadoError::Parser(format!("解析标签列表 JSON 失败: {e}")))?;
    with_database(|db| {
        let rules = HighlightTagRuleRepository::new(db.connection()).find_enabled()?;
        Ok(parse_highlighted_tags(&rules, &tags))
    })
}

// ─── 标签分组规则（契约 §2.58）───────────────────────────────

/// 获取全部标签分组规则（按 `"order"` 升序、同值按 id）
pub fn tag_group_rule_list() -> LegadoResult<Vec<TagGroupRule>> {
    with_database(|db| TagGroupRuleRepository::new(db.connection()).find_all())
}

/// 保存标签分组规则，返回规则 ID（id=0 自增新增，id>0 按主键 upsert）
pub fn tag_group_rule_save(rule_json: &str) -> LegadoResult<i64> {
    let rule: TagGroupRule = serde_json::from_str(rule_json)
        .map_err(|e| LegadoError::Parser(format!("解析标签分组规则 JSON 失败: {e}")))?;
    with_database(|db| TagGroupRuleRepository::new(db.connection()).insert(&rule))
}

/// 按 ID 删除标签分组规则，返回是否实际删除（不级联删组/书籍归属）
pub fn tag_group_rule_delete(id: i64) -> LegadoResult<bool> {
    with_database(|db| TagGroupRuleRepository::new(db.connection()).delete(id))
}

/// 全量归组：对全部书籍应用标签分组规则（单事务），返回掩码变化书籍数
pub fn tag_group_rule_sync() -> LegadoResult<i64> {
    with_database(|db| apply_tag_group_rules_to_all(db.connection()))
}

/// 单书归组，返回该书掩码是否变化；书不存在返回 `false`
pub fn tag_group_rule_apply_to_book(book_url: &str) -> LegadoResult<bool> {
    with_database(|db| apply_tag_group_rules_to_book(db.connection(), book_url))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 高亮标签规则 CRUD + 求值闭环
    #[test]
    fn test_highlight_tag_rule_crud_and_evaluate() {
        let _guard = crate::db_state::ensure_test_db();

        // 新增（id=0 自增）
        let id = highlight_tag_rule_save(
            r#"{"title": "题材", "pattern": "科幻|奇幻", "enabled": true, "order": 1}"#,
        )
        .unwrap();
        assert!(id > 0);

        // 列表包含
        let list = highlight_tag_rule_list().unwrap();
        assert!(list.iter().any(|r| r.id == id && r.title == "题材"));

        // 覆盖保存（id>0 upsert）：改为禁用 + 改标题
        let updated = format!(
            r#"{{"id": {id}, "title": "题材2", "pattern": "科幻", "enabled": false, "order": 1}}"#
        );
        assert_eq!(highlight_tag_rule_save(&updated).unwrap(), id);

        // 求值：禁用规则不参与 → 全部入 regular
        let eval = highlight_tag_rule_evaluate(r#"["科幻", "历史"]"#).unwrap();
        assert!(
            eval.highlighted
                .iter()
                .all(|g| g.title.as_deref() != Some("题材2")),
            "禁用规则不应参与求值"
        );

        // 重新启用并换 pattern → 命中分组
        let re_enabled = format!(
            r#"{{"id": {id}, "title": "题材", "pattern": "科幻", "enabled": true, "order": 1}}"#
        );
        highlight_tag_rule_save(&re_enabled).unwrap();
        let eval = highlight_tag_rule_evaluate(r#"["科幻", "历史"]"#).unwrap();
        assert_eq!(eval.highlighted.len(), 1);
        assert_eq!(eval.highlighted[0].title.as_deref(), Some("题材"));
        assert_eq!(eval.highlighted[0].labels, vec!["科幻".to_string()]);
        assert_eq!(eval.regular, vec!["历史".to_string()]);

        // 删除
        assert!(highlight_tag_rule_delete(id).unwrap());
        assert!(!highlight_tag_rule_delete(id).unwrap());
    }

    #[test]
    fn test_highlight_tag_rule_invalid_json() {
        let _guard = crate::db_state::ensure_test_db();
        assert!(highlight_tag_rule_save("{invalid").is_err());
        assert!(highlight_tag_rule_evaluate("{invalid").is_err());
        assert!(highlight_tag_rule_evaluate(r#"{"a": 1}"#).is_err());
    }

    /// 求值多规则 order 排序 + 非法正则跳过（共享库用唯一 pattern 隔离）
    #[test]
    fn test_highlight_tag_rule_evaluate_order_and_invalid() {
        let _guard = crate::db_state::ensure_test_db();
        const TOKEN_A: &str = "批3求值甲token";
        const TOKEN_B: &str = "批3求值乙token";

        let id_bad = highlight_tag_rule_save(&format!(
            r#"{{"title": "坏", "pattern": "(", "enabled": true, "order": 0}}"#
        ))
        .unwrap();
        let id_late = highlight_tag_rule_save(&format!(
            r#"{{"title": "乙", "pattern": "{TOKEN_B}", "enabled": true, "order": 9}}"#
        ))
        .unwrap();
        let id_early = highlight_tag_rule_save(&format!(
            r#"{{"title": "甲", "pattern": "{TOKEN_A}|{TOKEN_B}", "enabled": true, "order": 1}}"#
        ))
        .unwrap();

        let eval = highlight_tag_rule_evaluate(&format!(r#"["{TOKEN_A}", "{TOKEN_B}"]"#)).unwrap();
        // 坏规则跳过；两标签均被 order=1 的「甲」首命中（break 语义）
        assert_eq!(eval.highlighted.len(), 1);
        assert_eq!(eval.highlighted[0].title.as_deref(), Some("甲"));
        assert_eq!(eval.highlighted[0].labels.len(), 2);
        assert!(eval.regular.is_empty());

        highlight_tag_rule_delete(id_bad).unwrap();
        highlight_tag_rule_delete(id_late).unwrap();
        highlight_tag_rule_delete(id_early).unwrap();
    }

    /// 标签分组规则 CRUD + 单书归组闭环（唯一书名/组名隔离共享库）
    #[test]
    fn test_tag_group_rule_crud_and_apply() {
        let _guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "book://批3归组测试书A";
        const GROUP: &str = "批3归组测试组A";

        // 造书（唯一 bookUrl，避免共享库碰撞）
        with_database(|db| {
            db.connection()
                .execute(
                    "INSERT OR REPLACE INTO books (bookUrl, name, customTag, kind, \"group\")
                     VALUES (?1, '批3归组测试书A', '科幻', '校园', 0)",
                    rusqlite::params![BOOK],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            Ok(())
        })
        .unwrap();

        let id = tag_group_rule_save(&format!(
            r#"{{"pattern": "科幻", "groupName": "{GROUP}", "order": 0}}"#
        ))
        .unwrap();
        assert!(id > 0);
        assert!(tag_group_rule_list()
            .unwrap()
            .iter()
            .any(|r| r.id == id && r.groupName == GROUP));

        // 单书归组 → 掩码变化
        assert!(tag_group_rule_apply_to_book(BOOK).unwrap());
        let gid: i64 = with_database(|db| {
            db.connection()
                .query_row(
                    "SELECT \"group\" FROM books WHERE bookUrl = ?1",
                    rusqlite::params![BOOK],
                    |row| row.get(0),
                )
                .map_err(|e| LegadoError::Database(e.to_string()))
        })
        .unwrap();
        assert!(
            gid > 0 && gid.count_ones() == 1,
            "新组位应为 2^n，got {gid}"
        );
        // 二次归组无变化
        assert!(!tag_group_rule_apply_to_book(BOOK).unwrap());
        // 书不存在 → false
        assert!(!tag_group_rule_apply_to_book("book://批3不存在书").unwrap());

        // 清理：删规则 + 清组位 + 删组 + 删书
        assert!(tag_group_rule_delete(id).unwrap());
        with_database(|db| {
            db.connection()
                .execute(
                    "UPDATE books SET \"group\" = 0 WHERE bookUrl = ?1",
                    rusqlite::params![BOOK],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            db.connection()
                .execute(
                    "DELETE FROM book_groups WHERE groupName = ?1",
                    rusqlite::params![GROUP],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            db.connection()
                .execute(
                    "DELETE FROM books WHERE bookUrl = ?1",
                    rusqlite::params![BOOK],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            Ok(())
        })
        .unwrap();
    }

    #[test]
    fn test_tag_group_rule_invalid_json() {
        let _guard = crate::db_state::ensure_test_db();
        assert!(tag_group_rule_save("{invalid").is_err());
    }
}
