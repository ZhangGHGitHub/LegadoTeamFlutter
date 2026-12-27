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
    apply_tag_group_rules_to_all, apply_tag_group_rules_to_all_tx, apply_tag_group_rules_to_book,
    HighlightTagRuleRepository, TagGroupRuleRepository,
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
///
/// [步骤 5 第二轮 | 2026-12-27]（契约 §2.58）：保存与「全书架重新归组」
/// 在同一事务内提交——规则落库后对全部书籍应用 [`apply_tag_group_rules_to_all_tx`]
/// （只加不摘），任一步失败整体回滚（不会出现"规则已存但未归组"的中间态）。
/// 非法正则在编译链中 warn 跳过，不阻断保存。
pub fn tag_group_rule_save(rule_json: &str) -> LegadoResult<i64> {
    let rule: TagGroupRule = serde_json::from_str(rule_json)
        .map_err(|e| LegadoError::Parser(format!("解析标签分组规则 JSON 失败: {e}")))?;
    with_database(|db| {
        let conn = db.connection();
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启分组规则保存事务失败: {e}")))?;
        let id = TagGroupRuleRepository::new(conn).insert(&rule)?;
        apply_tag_group_rules_to_all_tx(&tx)?;
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交分组规则保存事务失败: {e}")))?;
        Ok(id)
    })
}

/// 按 ID 删除标签分组规则，返回是否实际删除（不级联删组/书籍归属）
///
/// [步骤 5 第二轮 | 2026-12-27]（契约 §2.58）：与保存对称——删除与全量
/// 重新归组同事务提交。删除规则**不**摘除书籍既有组位（归组语义只加不摘），
/// 重新归组只按剩余规则补加，因此删除后书籍掩码不会变化（除非其余规则
/// 此前因故未应用过）。
pub fn tag_group_rule_delete(id: i64) -> LegadoResult<bool> {
    with_database(|db| {
        let conn = db.connection();
        let tx = conn
            .unchecked_transaction()
            .map_err(|e| LegadoError::Database(format!("开启分组规则删除事务失败: {e}")))?;
        let removed = TagGroupRuleRepository::new(conn).delete(id)?;
        apply_tag_group_rules_to_all_tx(&tx)?;
        tx.commit()
            .map_err(|e| LegadoError::Database(format!("提交分组规则删除事务失败: {e}")))?;
        Ok(removed)
    })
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

        let id_bad = highlight_tag_rule_save(
            r#"{"title": "坏", "pattern": "(", "enabled": true, "order": 0}"#,
        )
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

    /// 读取书籍当前组掩码（测试辅助）
    fn group_of(book_url: &str) -> i64 {
        with_database(|db| {
            db.connection()
                .query_row(
                    "SELECT \"group\" FROM books WHERE bookUrl = ?1",
                    rusqlite::params![book_url],
                    |row| row.get(0),
                )
                .map_err(|e| LegadoError::Database(e.to_string()))
        })
        .unwrap()
    }

    /// 造测试书（唯一 bookUrl/tag，避免共享库碰撞）
    fn insert_test_book(book_url: &str, custom_tag: &str) {
        with_database(|db| {
            db.connection()
                .execute(
                    "INSERT OR REPLACE INTO books (bookUrl, name, customTag, kind, \"group\")
                     VALUES (?1, ?2, ?3, '校园', 0)",
                    rusqlite::params![book_url, book_url, custom_tag],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            Ok(())
        })
        .unwrap();
    }

    /// 清理测试书与其组位
    fn cleanup_test_book(book_url: &str) {
        with_database(|db| {
            db.connection()
                .execute(
                    "UPDATE books SET \"group\" = 0 WHERE bookUrl = ?1",
                    rusqlite::params![book_url],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            db.connection()
                .execute(
                    "DELETE FROM books WHERE bookUrl = ?1",
                    rusqlite::params![book_url],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            Ok(())
        })
        .unwrap();
    }

    /// 标签分组规则 CRUD + 保存/删除自动全量归组闭环
    ///（唯一书名/组名隔离共享库；步骤 5 第二轮：save/delete 同事务全量归组）
    #[test]
    fn test_tag_group_rule_crud_and_apply() {
        let _guard = crate::db_state::ensure_test_db();
        const BOOK: &str = "book://批3归组测试书A2";
        const TOKEN: &str = "批3归组token甲2";
        const GROUP: &str = "批3归组测试组A2";

        insert_test_book(BOOK, TOKEN);

        let id = tag_group_rule_save(&format!(
            r#"{{"pattern": "{TOKEN}", "groupName": "{GROUP}", "order": 0}}"#
        ))
        .unwrap();
        assert!(id > 0);
        assert!(tag_group_rule_list()
            .unwrap()
            .iter()
            .any(|r| r.id == id && r.groupName == GROUP));

        // [步骤 5 第二轮] 保存规则后已自动全量归组：本书掩码即刻置位
        let gid = group_of(BOOK);
        assert!(
            gid > 0 && gid.count_ones() == 1,
            "保存规则后应自动归组（新组位为 2^n），got {gid}"
        );
        // 二次单书归组无变化（掩码已含）
        assert!(!tag_group_rule_apply_to_book(BOOK).unwrap());
        // 书不存在 → false
        assert!(!tag_group_rule_apply_to_book("book://批3不存在书2").unwrap());

        // [步骤 5 第二轮] 删除规则：删除成功；归组语义只加不摘 → 掩码保持
        assert!(tag_group_rule_delete(id).unwrap());
        assert_eq!(group_of(BOOK), gid, "删除规则不应摘除既有组位");

        // 清理：删规则（不存在）+ 清组位 + 删组 + 删书
        assert!(!tag_group_rule_delete(id).unwrap());
        cleanup_test_book(BOOK);
        with_database(|db| {
            db.connection()
                .execute(
                    "DELETE FROM book_groups WHERE groupName = ?1",
                    rusqlite::params![GROUP],
                )
                .map_err(|e| LegadoError::Database(e.to_string()))?;
            Ok(())
        })
        .unwrap();
    }

    /// [步骤 5 第二轮 A.4/A.6] 保存规则后对全部书架书籍自动归组；
    /// 多规则叠加、非法正则不阻断保存、删除规则不摘组位
    #[test]
    fn test_tag_group_rule_save_auto_apply_all_books() {
        let _guard = crate::db_state::ensure_test_db();
        const BOOK_A: &str = "book://批3自动归组书甲3";
        const BOOK_B: &str = "book://批3自动归组书乙3";
        const TOKEN_A: &str = "批3自动归组token甲3";
        const TOKEN_B: &str = "批3自动归组token乙3";
        const GROUP_A: &str = "批3自动归组组甲3";
        const GROUP_B: &str = "批3自动归组组乙3";

        insert_test_book(BOOK_A, TOKEN_A);
        insert_test_book(BOOK_B, TOKEN_B);
        assert_eq!(group_of(BOOK_A), 0);
        assert_eq!(group_of(BOOK_B), 0);

        // 规则1：只命中书甲
        let id_a = tag_group_rule_save(&format!(
            r#"{{"pattern": "{TOKEN_A}", "groupName": "{GROUP_A}", "order": 0}}"#
        ))
        .unwrap();
        let mask_a = group_of(BOOK_A);
        assert!(mask_a > 0 && mask_a.count_ones() == 1);
        assert_eq!(group_of(BOOK_B), 0, "未命中规则的书不应被归组");

        // 规则2（非法正则）：保存成功（warn 跳过），既有归组不受影响
        let id_bad =
            tag_group_rule_save(r#"{"pattern": "(", "groupName": "批3坏组3", "order": 1}"#)
                .unwrap();
        assert_eq!(group_of(BOOK_A), mask_a);
        assert_eq!(group_of(BOOK_B), 0);

        // 规则3：命中书乙；书甲掩码叠加书乙的组位（只加不摘、可叠加）
        let id_b = tag_group_rule_save(&format!(
            r#"{{"pattern": "{TOKEN_B}", "groupName": "{GROUP_B}", "order": 2}}"#
        ))
        .unwrap();
        let mask_b = group_of(BOOK_B);
        assert!(mask_b > 0 && mask_b.count_ones() == 1);
        assert_eq!(group_of(BOOK_A), mask_a, "书甲不应被规则3改动");

        // 删除规则1：书甲掩码保持（只加不摘）
        assert!(tag_group_rule_delete(id_a).unwrap());
        assert_eq!(group_of(BOOK_A), mask_a);

        // 清理
        for rid in [id_a, id_bad, id_b] {
            let _ = tag_group_rule_delete(rid);
        }
        cleanup_test_book(BOOK_A);
        cleanup_test_book(BOOK_B);
        with_database(|db| {
            for g in [GROUP_A, GROUP_B, "批3坏组3"] {
                db.connection()
                    .execute(
                        "DELETE FROM book_groups WHERE groupName = ?1",
                        rusqlite::params![g],
                    )
                    .map_err(|e| LegadoError::Database(e.to_string()))?;
            }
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
