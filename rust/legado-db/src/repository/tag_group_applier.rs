//! 标签分组 applier（批3，契约 §2.58）
//!
//! 对齐参考版 `help/book/BookExtensions.kt`：
//! - [`apply_tag_group_rules_to_all`] ← `applyTagGroupRules`（:430-501，
//!   `runInTransaction` 全量同步）；
//! - [`apply_tag_group_rules_to_book`] ← `applyTagGroupRulesForBook`
//!   （:507+，单书轻量版；参考版由 `Book.save()` / `RefreshTocUseCase`
//!   钩子调用，我方改由 UI 在书籍信息编辑保存后显式调用，契约 §2.58
//!   差异登记①）。
//!
//! 归组语义（对齐参考版）：
//! 1. 逐条编译规则正则（Java 方言适配 + 安全编译，失败 warn 跳过）；
//! 2. `groupName` → groupId 解析：按名查 `book_groups`，未命中则
//!    `get_unused_id()` 建新组（2^n 位掩码，组默认列对齐参考版
//!    `BookGroup` 实体默认：enableRefresh/show=true、bookSort=-1）；
//! 3. 每书显示标签 = `book_display_tag_list(customTag, kind)`（参考版
//!    `getDisplayTagList`），任一标签命中任一规则 → 该规则组位 OR 入
//!    `newGroupMask`；
//! 4. **`finalGroup = book.group | newGroupMask`——只加组、不摘手动分组**；
//! 5. 仅掩码变化的书回写（单列 UPDATE，不整书回写）。
//!
//! [步骤 5 第二轮 | 2026-12-27] 自动生效钩子面（契约 §2.2/§2.9/§2.58）：
//! - [`compute_book_group_mask`]：纯掩码计算（不写书行），供 FFI
//!   `update_book`/`add_book` 与 legado-server 保存路径**写前**并入；
//! - [`apply_tag_group_rules_to_book_tx`] / [`apply_tag_group_rules_to_all_tx`]：
//!   在调用方既有事务内生效的变体，供 `refresh_toc` 章节事务与规则
//!   保存/删除事务使用（失败随事务整体回滚）。
//!
//! 手动入口 [`apply_tag_group_rules_to_all`] / [`apply_tag_group_rules_to_book`]
//! （契约 §2.58 `tagGroupRuleSync`/`tagGroupRuleApplyToBook`）保持不变。

use std::collections::HashMap;

use rusqlite::params;
use rusqlite::Connection;

use legado_core::models::{book_display_tag_list, compile_tag_pattern, TagGroupRule, TagPattern};
use legado_core::{LegadoError, LegadoResult};

use crate::repository::book_group_repository::{BookGroup, BookGroupRepository};
use crate::repository::book_repository::BookRepository;
use crate::repository::tag_group_rule_repository::TagGroupRuleRepository;

/// 已编译规则 + 其目标分组 ID
struct CompiledRule {
    pattern: TagPattern,
    group_id: i64,
}

/// 全量同步：对全部书籍应用标签分组规则（单事务），返回掩码变化的书籍数
///
/// 契约 §2.58 `tagGroupRuleSync`。
pub fn apply_tag_group_rules_to_all(conn: &Connection) -> LegadoResult<i64> {
    let tx = conn
        .unchecked_transaction()
        .map_err(|e| LegadoError::Database(format!("标签归组事务失败: {e}")))?;
    let changed = apply_inner(&tx, None)?;
    tx.commit()
        .map_err(|e| LegadoError::Database(format!("标签归组事务提交失败: {e}")))?;
    Ok(changed)
}

/// 单书归组（单事务），返回该书掩码是否变化；书不存在返回 `false`
///
/// 契约 §2.58 `tagGroupRuleApplyToBook`（参考版 `applyTagGroupRulesForBook`
/// 轻量版：参考版只改内存 `book.group` 由调用方落库，我方直接单列回写）。
pub fn apply_tag_group_rules_to_book(conn: &Connection, book_url: &str) -> LegadoResult<bool> {
    let tx = conn
        .unchecked_transaction()
        .map_err(|e| LegadoError::Database(format!("标签归组事务失败: {e}")))?;
    let changed = apply_inner(&tx, Some(book_url))? > 0;
    tx.commit()
        .map_err(|e| LegadoError::Database(format!("标签归组事务提交失败: {e}")))?;
    Ok(changed)
}

/// [步骤 5 第二轮] 事务内单书归组：在调用方既有事务内生效，失败随事务
/// 整体回滚（本函数不开启/提交事务）。
///
/// 供 FFI `refresh_toc` 与 legado-server 目录刷新的章节事务使用
/// （契约 §2.9 `refreshToc`：目录落库事务内对本书应用规则，失败回滚）。
pub fn apply_tag_group_rules_to_book_tx(
    tx: &rusqlite::Transaction<'_>,
    book_url: &str,
) -> LegadoResult<bool> {
    Ok(apply_inner(tx, Some(book_url))? > 0)
}

/// [步骤 5 第二轮] 事务内全量归组：在调用方既有事务内生效，失败随事务
/// 整体回滚（本函数不开启/提交事务）。
///
/// 供 FFI `tag_group_rule_save`/`tag_group_rule_delete` 使用（契约 §2.58：
/// 规则保存/删除之后在同一事务内对书架全部书籍重新分组，同成功同失败）。
pub fn apply_tag_group_rules_to_all_tx(tx: &rusqlite::Transaction<'_>) -> LegadoResult<i64> {
    apply_inner(tx, None)
}

/// [步骤 5 第二轮] 纯掩码计算：按标签分组规则计算一本书应加入的组位，
/// **不写书行**（调用方在写入前把结果 OR 入待写书的 `group`，只加不摘）。
///
/// 与 [`apply_inner`] 共用同一规则编译链（[`compile_rules`]）与匹配语义
/// （[`match_group_mask`]）：非法正则单条 warn 跳过（不建组）；命中的规则
/// 按需建组（组 ID 必须真实存在，`groupName` 按名复用）。空规则表或全部
/// 非法规则返回 0（快路径，不建组）。
///
/// 供 FFI `update_book`/`add_book` 与 legado-server 书籍保存路径使用
/// （契约 §2.2：写入前按规则计算分组并并入 `group`；计算或建组失败时
/// 本次保存/添加失败，对齐参考版 `Book.save()`）。每次调用编译一次规则，
/// 单次调用内每条非法规则至多输出一条 warn；**不做跨调用去重**——书架
/// 「更新全部」等逐本刷新场景中每本书各自独立调用，同一条非法规则会对
/// N 本书输出 N 条 warn（[审查修正 | 2026-12-27] 原注释「批量场景不逐书
/// 刷屏」与实际不符）。
pub fn compute_book_group_mask(
    conn: &Connection,
    custom_tag: &str,
    kind: &str,
) -> LegadoResult<i64> {
    let rules = TagGroupRuleRepository::new(conn).find_all()?;
    if rules.is_empty() {
        return Ok(0);
    }
    let compiled = compile_rules(conn, &rules)?;
    if compiled.is_empty() {
        return Ok(0);
    }
    Ok(match_group_mask(&compiled, custom_tag, kind))
}

/// 单书匹配主体：显示标签任一命中规则 → 该规则组位 OR 入掩码
/// （[`apply_inner`] 与 [`compute_book_group_mask`] 共用，保证两条路径
/// 匹配语义恒一致）
fn match_group_mask(compiled: &[CompiledRule], custom_tag: &str, kind: &str) -> i64 {
    let tags = book_display_tag_list(custom_tag, kind);
    let mut new_group_mask: i64 = 0;
    for rule in compiled {
        if tags.iter().any(|tag| rule.pattern.is_match(tag)) {
            new_group_mask |= rule.group_id;
        }
    }
    new_group_mask
}

/// 归组主体：`only_url` 为 None 时扫全表，Some 时只处理该书
fn apply_inner(conn: &Connection, only_url: Option<&str>) -> LegadoResult<i64> {
    let rules = TagGroupRuleRepository::new(conn).find_all()?;
    if rules.is_empty() {
        return Ok(0);
    }
    let compiled = compile_rules(conn, &rules)?;
    if compiled.is_empty() {
        return Ok(0);
    }

    let sql = if only_url.is_some() {
        "SELECT bookUrl, customTag, kind, \"group\" FROM books WHERE bookUrl = ?1"
    } else {
        "SELECT bookUrl, customTag, kind, \"group\" FROM books"
    };
    let mut stmt = conn
        .prepare(sql)
        .map_err(|e| LegadoError::Database(format!("准备书籍扫描失败: {e}")))?;

    let mut changed: i64 = 0;
    // 具名行映射 + match 分支传参（避免 Vec<&dyn ToSql> 的 unsizing 与
    // `params![]` 内联临时数组的生命周期问题）
    let rows = match only_url {
        Some(url) => stmt.query_map(params![url], map_book_row),
        None => stmt.query_map([], map_book_row),
    }
    .map_err(|e| LegadoError::Database(format!("书籍扫描失败: {e}")))?;

    // 单列回写复用 `BookRepository::update_group`（同一事务连接，避免
    // 内联 SQL 双路径；code-review F2）
    let book_repo = BookRepository::new(conn);
    for row in rows {
        let (book_url, custom_tag, kind, group) =
            row.map_err(|e| LegadoError::Database(format!("书籍扫描失败: {e}")))?;
        let new_group_mask = match_group_mask(
            &compiled,
            custom_tag.as_deref().unwrap_or(""),
            kind.as_deref().unwrap_or(""),
        );
        // 标签规则只加组、不摘手动分组（对齐参考版 original comment）
        let final_group = group | new_group_mask;
        if final_group != group && book_repo.update_group(&book_url, final_group)? {
            changed += 1;
        }
    }
    Ok(changed)
}

/// 书籍扫描行映射：(bookUrl, customTag, kind, "group")
fn map_book_row(
    row: &rusqlite::Row<'_>,
) -> rusqlite::Result<(String, Option<String>, Option<String>, i64)> {
    Ok((
        row.get::<_, String>(0)?,
        row.get::<_, Option<String>>(1)?,
        row.get::<_, Option<String>>(2)?,
        row.get::<_, i64>(3)?,
    ))
}

/// 编译规则并解析 groupName → groupId（按需建组；非法正则 warn 跳过）
fn compile_rules(conn: &Connection, rules: &[TagGroupRule]) -> LegadoResult<Vec<CompiledRule>> {
    let group_repo = BookGroupRepository::new(conn);
    let mut cache: HashMap<String, i64> = HashMap::new();
    let mut out: Vec<CompiledRule> = Vec::new();
    for rule in rules {
        let Some(pattern) = compile_tag_pattern(&rule.pattern) else {
            log::warn!(
                "[tag-group] 无效正则（regex/fancy-regex 均编译失败），跳过规则 id={}，前64字符: {}",
                rule.id,
                rule.pattern.chars().take(64).collect::<String>()
            );
            continue;
        };
        let group_id = resolve_group_id(conn, &group_repo, &rule.groupName, &mut cache)?;
        out.push(CompiledRule { pattern, group_id });
    }
    Ok(out)
}

/// groupName → groupId：按名命中已有组（仅 `groupId > 0`），否则
/// `get_unused_id()` 建新组（组默认列对齐参考版 `BookGroup` 实体默认值）
///
/// [伴生分组审查修正 | 20261227] 按名解析只匹配正数编号：伴生分组
/// （-20..-24，「在读/未读/已读/连载已读/完本已读」）成员按阅读进度
/// 判定、不走 `books.group` 位掩码。规则分组名若与伴生分组重名，命中
/// 负数行按「没有找到分组」处理（新建正数编号组），否则负数会被 OR 进
/// 书籍 `group`——负数不是合法组位，会污染所有自建分组判定。
fn resolve_group_id(
    _conn: &Connection,
    group_repo: &BookGroupRepository<'_>,
    name: &str,
    cache: &mut HashMap<String, i64>,
) -> LegadoResult<i64> {
    if let Some(id) = cache.get(name) {
        return Ok(*id);
    }
    let id = match group_repo.find_by_name(name)? {
        Some(group) if group.group_id > 0 => group.group_id,
        _ => {
            let new_id = group_repo.get_unused_id()?;
            group_repo.insert(&BookGroup {
                group_id: new_id,
                group_name: name.to_string(),
                cover: None,
                order: 0,
                enable_refresh: true,
                show: true,
                book_sort: -1,
                only_update_read: false,
                is_private: false,
            })?;
            new_id
        }
    };
    cache.insert(name.to_string(), id);
    Ok(id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::repository::tag_group_rule_repository::TagGroupRuleRepository;
    use rusqlite::Connection;

    fn setup() -> Connection {
        let conn = Connection::open_in_memory().unwrap();
        crate::schema::init_schema(&conn).unwrap();
        conn
    }

    fn insert_book(conn: &Connection, url: &str, custom_tag: &str, kind: &str, group: i64) {
        conn.execute(
            "INSERT INTO books (bookUrl, name, customTag, kind, \"group\")
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![url, url, custom_tag, kind, group],
        )
        .unwrap();
    }

    fn book_group(conn: &Connection, url: &str) -> i64 {
        conn.query_row(
            "SELECT \"group\" FROM books WHERE bookUrl = ?1",
            params![url],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn insert_rule(conn: &Connection, pattern: &str, group_name: &str, order: i32) -> i64 {
        TagGroupRuleRepository::new(conn)
            .insert(&TagGroupRule {
                id: 0,
                pattern: pattern.to_string(),
                groupName: group_name.to_string(),
                order,
            })
            .unwrap()
    }

    fn group_named(conn: &Connection, name: &str) -> Option<i64> {
        BookGroupRepository::new(conn)
            .find_by_name(name)
            .unwrap()
            .map(|g| g.group_id)
    }

    #[test]
    fn test_apply_creates_group_and_adds_bit() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "校园", 0);
        insert_rule(&conn, "科幻", "未来", 0);

        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 1);
        let gid = group_named(&conn, "未来").expect("应按名建组");
        assert_eq!(gid.count_ones(), 1, "新组 ID 须为 2^n");
        assert_eq!(book_group(&conn, "b1"), gid);
    }

    #[test]
    fn test_manual_group_preserved_and_reused_group() {
        let conn = setup();
        // 预建同名组 + 书已有手动分组位
        BookGroupRepository::new(&conn)
            .insert(&BookGroup {
                group_id: 4,
                group_name: "青春".to_string(),
                cover: None,
                order: 0,
                enable_refresh: true,
                show: true,
                book_sort: -1,
                only_update_read: false,
                is_private: false,
            })
            .unwrap();
        insert_book(&conn, "b1", "", "校园", 8);
        insert_rule(&conn, "校园", "青春", 0);

        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 1);
        // 手动位 8 保留，新加组位 4
        assert_eq!(book_group(&conn, "b1"), 8 | 4);
        assert_eq!(
            BookGroupRepository::new(&conn).find_all().unwrap().len(),
            1,
            "同名组应复用不重建"
        );
    }

    /// [伴生分组审查修正 | 20261227] 规则分组名与伴生分组重名（「已读」=
    /// -22）：按「没有找到分组」处理、新建正数编号分组；书籍 `group`
    /// 永不写入负数（伴生组成员按阅读进度判定、不走 books.group，
    /// 负数会污染所有自建分组判定）；二次应用复用同名正数组不重建。
    #[test]
    fn test_rule_named_like_companion_group_never_writes_negative_id() {
        let conn = setup();
        // 播种五条伴生分组行（init_schema 本身不播种，对齐真实开库形态）
        crate::migration::companion_groups_v122::ensure_companion_groups_v122(&conn).unwrap();
        insert_book(&conn, "b1", "玄幻", "", 0);
        insert_rule(&conn, "玄幻", "已读", 0);

        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 1);
        let group = book_group(&conn, "b1");
        assert!(group > 0, "规则命中应 OR 入正数组位，实际: {group}");

        // 新建了正数「已读」分组，且书命中该组
        let new_gid: i64 = conn
            .query_row(
                "SELECT groupId FROM book_groups WHERE groupName = '已读' AND groupId > 0",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(group, new_gid);
        // 伴生分组种子行完好（名称未被改写、五行齐全）
        let companion_name: String = conn
            .query_row(
                "SELECT groupName FROM book_groups WHERE groupId = -22",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(companion_name, "已读", "伴生分组行不应被规则解析改写");
        let companion_count: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM book_groups WHERE groupId < 0",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(companion_count, 5);

        // 二次应用：find_by_name 只匹配正数 → 复用同名正数组，不重建
        assert_eq!(
            apply_tag_group_rules_to_all(&conn).unwrap(),
            0,
            "二次应用无变化（组位已存在）"
        );
        let positive_named: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM book_groups WHERE groupName = '已读' AND groupId > 0",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(positive_named, 1, "同名正数组应复用不重建");
    }

    #[test]
    fn test_display_tag_list_source_custom_and_kind() {
        let conn = setup();
        // customTag 与 kind 都是标签来源（参考版 getDisplayTagList）
        insert_book(&conn, "b1", "玄幻", "", 0);
        insert_book(&conn, "b2", "", "都市", 0);
        insert_rule(&conn, "玄幻|都市", "混合源", 0);

        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 2);
        let gid = group_named(&conn, "混合源").unwrap();
        assert_eq!(book_group(&conn, "b1"), gid);
        assert_eq!(book_group(&conn, "b2"), gid);
    }

    #[test]
    fn test_multiple_rules_or_masks() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻,校园", "", 0);
        insert_rule(&conn, "科幻", "组A", 0);
        insert_rule(&conn, "校园", "组B", 1);

        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 1);
        let a = group_named(&conn, "组A").unwrap();
        let b = group_named(&conn, "组B").unwrap();
        assert_eq!(book_group(&conn, "b1"), a | b, "多规则命中应 OR 多位");
    }

    #[test]
    fn test_invalid_regex_skipped_and_no_rules_noop() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);
        insert_rule(&conn, "(", "坏组", 0);
        assert_eq!(
            apply_tag_group_rules_to_all(&conn).unwrap(),
            0,
            "全非法规则 → 无变化"
        );
        assert!(group_named(&conn, "坏组").is_none(), "非法规则不应建组");

        // 好规则照常生效
        insert_rule(&conn, "科幻", "好组", 1);
        assert_eq!(apply_tag_group_rules_to_all(&conn).unwrap(), 1);

        // 无规则：直接 0
        let conn2 = setup();
        insert_book(&conn2, "b1", "科幻", "", 0);
        assert_eq!(apply_tag_group_rules_to_all(&conn2).unwrap(), 0);
    }

    #[test]
    fn test_idempotent_second_apply() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);
        insert_rule(&conn, "科幻", "组", 0);
        assert_eq!(apply_tag_group_rules_to_all(&conn).unwrap(), 1);
        assert_eq!(
            apply_tag_group_rules_to_all(&conn).unwrap(),
            0,
            "二次应用无变化（位已存在）"
        );
    }

    #[test]
    fn test_apply_to_single_book() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);
        insert_book(&conn, "b2", "科幻", "", 0);
        insert_rule(&conn, "科幻", "组", 0);

        assert!(apply_tag_group_rules_to_book(&conn, "b1").unwrap());
        assert_eq!(book_group(&conn, "b1"), group_named(&conn, "组").unwrap());
        assert_eq!(book_group(&conn, "b2"), 0, "单书应用不动其他书");

        // 已归组再应用 → 无变化
        assert!(!apply_tag_group_rules_to_book(&conn, "b1").unwrap());
        // 书不存在 → false
        assert!(!apply_tag_group_rules_to_book(&conn, "nope").unwrap());
    }

    #[test]
    fn test_empty_pattern_matches_all_books_with_tags() {
        let conn = setup();
        // 空 pattern = Regex("") 命中任何标签；但无标签的书不命中
        // （对齐参考版：任一标签命中才归组，空标签列表 any{} 恒 false）
        insert_book(&conn, "b1", "任意题材", "", 0);
        insert_book(&conn, "b2", "", "任意分类", 0);
        insert_book(&conn, "b3", "", "", 0);
        insert_rule(&conn, "", "全部", 0);
        let changed = apply_tag_group_rules_to_all(&conn).unwrap();
        assert_eq!(changed, 2, "有两标签的书均命中，无标签书不命中");
    }

    #[test]
    fn test_rollback_on_update_failure() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);
        insert_rule(&conn, "科幻", "组", 0);
        // 建组成功后、回写前失败：事务回滚，书掩码与新建组均不残留
        conn.execute_batch(
            "CREATE TRIGGER block_group_update BEFORE UPDATE ON books
             BEGIN SELECT RAISE(ABORT, 'blocked'); END;",
        )
        .unwrap();
        assert!(apply_tag_group_rules_to_all(&conn).is_err());
        assert_eq!(book_group(&conn, "b1"), 0, "回滚后书掩码不变");
        assert!(group_named(&conn, "组").is_none(), "回滚后新建组不应残留");
    }

    // ─── 步骤 5 第二轮 A.1：compute_book_group_mask / *_tx 变体 ───────────

    /// [A.1] compute_book_group_mask：纯计算——命中返回组位（建组副作用允许），
    /// 未命中/无规则/全非法规则返回 0，且**不写书籍行**
    #[test]
    fn test_compute_book_group_mask_pure() {
        let conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);

        // 无规则 → 0
        assert_eq!(compute_book_group_mask(&conn, "科幻", "").unwrap(), 0);

        insert_rule(&conn, "科幻", "组", 0);
        let mask = compute_book_group_mask(&conn, "科幻", "").unwrap();
        assert!(mask > 0 && mask.count_ones() == 1, "命中应返回 2^n 组位");
        assert_eq!(group_named(&conn, "组").unwrap(), mask);
        // 纯计算：书籍行不被写（与 apply_* 的关键差异）
        assert_eq!(book_group(&conn, "b1"), 0, "compute 不应写书籍行");

        // 未命中 → 0
        assert_eq!(compute_book_group_mask(&conn, "历史", "").unwrap(), 0);
        // kind 也是标签来源
        insert_rule(&conn, "校园", "组2", 1);
        let mask2 = compute_book_group_mask(&conn, "", "校园").unwrap();
        assert!(mask2 > 0 && mask2.count_ones() == 1);

        // 多规则命中 → OR 多位
        let both = compute_book_group_mask(&conn, "科幻,校园", "").unwrap();
        assert_eq!(both, mask | mask2);

        // 全非法规则 → 0（warn 跳过语义在编译链，compute 不报错）
        let conn2 = setup();
        insert_rule(&conn2, "(", "坏组", 0);
        assert_eq!(compute_book_group_mask(&conn2, "科幻", "").unwrap(), 0);
        assert!(group_named(&conn2, "坏组").is_none(), "非法规则不应建组");
    }

    /// [A.1/A.3] apply_*_tx 变体：事务内应用（自身不开启/提交事务），
    /// 提交后生效；未提交（drop）则整体回滚（书掩码与新建组均不残留）
    #[test]
    fn test_apply_tx_variants_commit_and_rollback() {
        let mut conn = setup();
        insert_book(&conn, "b1", "科幻", "", 0);
        insert_book(&conn, "b2", "科幻", "", 0);
        insert_rule(&conn, "科幻", "组", 0);

        // 提交路径：单书 tx 变体
        {
            let tx = conn.transaction().unwrap();
            assert!(apply_tag_group_rules_to_book_tx(&tx, "b1").unwrap());
            tx.commit().unwrap();
        }
        let gid = group_named(&conn, "组").unwrap();
        assert_eq!(book_group(&conn, "b1"), gid, "提交后掩码生效");
        assert_eq!(book_group(&conn, "b2"), 0, "单书 tx 不动其他书");

        // 回滚路径：全量 tx 变体，未提交即 drop
        {
            let tx = conn.transaction().unwrap();
            assert!(apply_tag_group_rules_to_all_tx(&tx).unwrap() >= 1);
            // 事务内可见（同一连接读到未提交写；经 Deref 借 tx）
            assert_eq!(book_group(&tx, "b2"), gid);
        }
        assert_eq!(
            book_group(&conn, "b2"),
            0,
            "未提交 drop → 整体回滚，书掩码不残留"
        );

        // 回滚路径：单书 tx 变体，调用方事务后续失败（以不提交模拟）
        {
            let tx = conn.transaction().unwrap();
            assert!(apply_tag_group_rules_to_book_tx(&tx, "b2").unwrap());
            assert_eq!(book_group(&tx, "b2"), gid);
        }
        assert_eq!(
            book_group(&conn, "b2"),
            0,
            "applier 写入随未提交事务整体回滚（A.3 失败回滚语义）"
        );
    }
}
