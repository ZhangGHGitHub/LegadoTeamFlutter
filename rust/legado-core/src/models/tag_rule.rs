//! 标签规则数据模型（批3：高亮标签规则 + 标签分组规则）
//!
//! 对齐参考版（legado-with-MD3）实体与纯函数：
//! - `HighlightTagRule` → `data/entities/HighlightTagRule.kt`（highlight_tag_rules 表）
//! - `TagGroupRule` → `data/entities/TagGroupRule.kt`（tag_group_rules 表）
//! - [`book_display_tag_list`] → `help/book/BookExtensions.kt:143-150 getDisplayTagList`
//! - [`parse_highlighted_tags`] → `help/book/BookExtensions.kt:381-428 parseHighlightedTags`
//!
//! serde 字段名与 Room 列名严格一致（camelCase / `order`），保证跨 FFI JSON
//! 序列化与 Android Room 数据库双向兼容。标签正则编译链与 §2.36 文本高亮
//! 规则一致：Java 方言适配（`adapt_java_regex`）→ `regex_safe` 统一安全
//! 编译，失败回退 `fancy-regex`，两者皆败由调用方跳过该条规则。

use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::content_processor::adapt_java_regex;
use crate::{compile_fancy_regex_safe, compile_regex_safe};

/// 高亮标签规则（highlight_tag_rules 表）
///
/// 对齐 Kotlin `HighlightTagRule`：书籍详情页标签按 `pattern` 正则分组
/// 高亮；`title` 为分组标题（可空白，空白时前端不渲染标题行）；
/// `order` 升序求值（同值按 id，DB 查询侧保证）。
///
/// 与参考版已知差异（契约 §2.57 登记）：参考版实体默认 id 为
/// `System.currentTimeMillis()`，我方沿用 `highlightRules`/`replace_rules`
/// 的自增主键惯例（id=0 表示未保存/新增）。
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[allow(non_snake_case)] // Room/FFI JSON 列名必须为 camelCase
pub struct HighlightTagRule {
    /// 规则 ID（自增主键，0 表示未保存）
    #[serde(default)]
    pub id: i64,
    /// 分组标题（可空白）
    #[serde(default)]
    pub title: String,
    /// 匹配正则（空 pattern 对齐参考版 `Regex("")` 语义：命中所有标签）
    #[serde(default)]
    pub pattern: String,
    /// 是否启用（仅启用规则参与求值，调用方过滤）
    #[serde(default = "default_true")]
    pub enabled: bool,
    /// 排序值（升序求值，同值按 id）
    #[serde(default)]
    pub order: i32,
}

impl Default for HighlightTagRule {
    fn default() -> Self {
        Self {
            id: 0,
            title: String::new(),
            pattern: String::new(),
            enabled: true,
            order: 0,
        }
    }
}

/// 标签分组规则（tag_group_rules 表）
///
/// 对齐 Kotlin `TagGroupRule`：标签命中 `pattern` 正则 → 书籍自动加入
/// `groupName` 分组（只加组、不摘手动分组）。参考版实体**无 enabled**，
/// 全部规则参与归组。
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[allow(non_snake_case)] // Room/FFI JSON 列名必须为 camelCase
pub struct TagGroupRule {
    /// 规则 ID（自增主键，0 表示未保存）
    #[serde(default)]
    pub id: i64,
    /// 匹配正则（空 pattern 对齐参考版 `Regex("")` 语义：命中所有标签）
    #[serde(default)]
    pub pattern: String,
    /// 目标分组名（不存在时按名建组）
    #[serde(default)]
    pub groupName: String,
    /// 排序值（升序应用，同值按 id）
    #[serde(default)]
    pub order: i32,
}

fn default_true() -> bool {
    true
}

/// 已编译的标签正则（`regex` crate 快速路径 / `fancy-regex` Java 方言回退）
#[derive(Debug, Clone)]
pub enum TagPattern {
    /// regex crate（安全编译入口产物）
    Std(Arc<regex::Regex>),
    /// fancy-regex 回退（lookbehind/backreference/原子组等 Java 方言）
    Fancy(fancy_regex::Regex),
}

impl TagPattern {
    /// `containsMatchIn` 语义：文本中任意位置命中即 true
    ///
    /// fancy-regex 运行期错误按「不命中」处理并 warn（对齐参考版单条
    /// 规则异常不影响整体的容错口径）。
    pub fn is_match(&self, text: &str) -> bool {
        match self {
            TagPattern::Std(re) => re.is_match(text),
            TagPattern::Fancy(re) => match re.is_match(text) {
                Ok(hit) => hit,
                Err(e) => {
                    log::warn!("[tag-rule] fancy-regex 运行失败，按不命中处理: {e}");
                    false
                }
            },
        }
    }
}

/// 编译标签正则（Java 方言适配 + 安全编译，fancy-regex 回退）
///
/// 编译失败（含 regex_safe 深度/长度预检拒绝）返回 `None`，由调用方
/// warn 并跳过该条规则（对齐参考版 `Regex()` 构造 try/catch 跳过）。
pub fn compile_tag_pattern(pattern: &str) -> Option<TagPattern> {
    let adapted = adapt_java_regex(pattern);
    if let Some(re) = compile_regex_safe(&adapted) {
        return Some(TagPattern::Std(re));
    }
    if let Some(re) = compile_fancy_regex_safe(&adapted) {
        return Some(TagPattern::Fancy(re));
    }
    None
}

/// 书籍显示标签列表（对齐参考版 `getDisplayTagList`，BookExtensions.kt:143-150）
///
/// `customTag` 与 `kind` 各自按 `,`/换行 `splitNotBlank`（trim + 去空白项）
/// 并 distinct，再展平 distinct（customTag 在前、kind 在后，保序）。
pub fn book_display_tag_list(custom_tag: &str, kind: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for field in [custom_tag, kind] {
        for tag in split_not_blank(field) {
            if !out.iter().any(|t| t == &tag) {
                out.push(tag);
            }
        }
    }
    out
}

/// `splitNotBlank(",", "\n")` 等价：按分隔符切分 → trim → 去空白项
fn split_not_blank(s: &str) -> Vec<String> {
    s.split([',', '\n'])
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .map(str::to_string)
        .collect()
}

/// 高亮标签分组（evaluate 输出；对齐参考版 `HighlightedTag`，
/// BookInfoContract.kt:20）
#[derive(Debug, Clone, PartialEq, Serialize)]
#[allow(non_snake_case)] // FFI JSON 字段名为 camelCase
pub struct HighlightedTagGroup {
    /// 分组标题（规则 title 空白时为 null，对齐 `takeIf { isNotBlank() }`）
    pub title: Option<String>,
    /// 命中该规则的标签（按输入顺序）
    pub labels: Vec<String>,
}

/// 高亮标签求值结果（契约 §2.57 `highlightTagRuleEvaluate` 返回结构）
#[derive(Debug, Clone, PartialEq, Serialize)]
#[allow(non_snake_case)] // FFI JSON 字段名为 camelCase
pub struct TagHighlightEvaluation {
    /// 高亮分组（组顺序 = 规则 order 顺序；无命中标签的组不输出）
    pub highlighted: Vec<HighlightedTagGroup>,
    /// 未命中任何规则的普通标签（保持输入顺序）
    pub regular: Vec<String>,
}

/// 高亮标签求值（对齐参考版 `parseHighlightedTags`，BookExtensions.kt:381-428）
///
/// - `rules` 须为**已过滤启用**的规则（参考版调用方 `getEnabled()` 口径）；
///   函数内部仍按 `(order, id)` 重排保证确定性；
/// - 正则编译失败的规则 warn 跳过（不报错）；
/// - 每个标签按规则顺序取**第一条命中**者归入该组（参考版 `break`），
///   未命中标签入 `regular`；
/// - 输出组顺序 = 规则顺序，仅输出有命中标签的组；title 空白 → `None`。
pub fn parse_highlighted_tags(
    rules: &[HighlightTagRule],
    tags: &[String],
) -> TagHighlightEvaluation {
    if rules.is_empty() {
        return TagHighlightEvaluation {
            highlighted: Vec::new(),
            regular: tags.to_vec(),
        };
    }

    // 按 (order, id) 排序（参考版 sortedBy { it.order } 为稳定排序，
    // 我方 DB 查询已按同口径排序，此处重排保证纯函数确定性）
    let mut ordered: Vec<&HighlightTagRule> = rules.iter().collect();
    ordered.sort_by_key(|r| (r.order, r.id));

    let mut compiled: Vec<(&HighlightTagRule, TagPattern)> = Vec::new();
    for rule in ordered {
        match compile_tag_pattern(&rule.pattern) {
            Some(pattern) => compiled.push((rule, pattern)),
            None => log::warn!(
                "[tag-rule] 无效正则（regex/fancy-regex 均编译失败），跳过规则 id={}，前64字符: {}",
                rule.id,
                rule.pattern.chars().take(64).collect::<String>()
            ),
        }
    }
    if compiled.is_empty() {
        return TagHighlightEvaluation {
            highlighted: Vec::new(),
            regular: tags.to_vec(),
        };
    }

    // 每组命中标签（None = 尚无命中，输出时丢弃）
    let mut groups: Vec<Option<Vec<String>>> = vec![None; compiled.len()];
    let mut regular: Vec<String> = Vec::new();
    for tag in tags {
        let mut matched = false;
        for (i, (_, pattern)) in compiled.iter().enumerate() {
            if pattern.is_match(tag) {
                groups[i].get_or_insert_with(Vec::new).push(tag.clone());
                matched = true;
                break;
            }
        }
        if !matched {
            regular.push(tag.clone());
        }
    }

    let highlighted = compiled
        .iter()
        .zip(groups)
        .filter_map(|((rule, _), labels)| {
            labels.map(|labels| HighlightedTagGroup {
                title: non_blank_title(&rule.title),
                labels,
            })
        })
        .collect();

    TagHighlightEvaluation {
        highlighted,
        regular,
    }
}

/// 参考版 `title.takeIf { it.isNotBlank() }` 等价：空白 → None，否则原样保留
fn non_blank_title(title: &str) -> Option<String> {
    if title.trim().is_empty() {
        None
    } else {
        Some(title.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rule(id: i64, title: &str, pattern: &str, enabled: bool, order: i32) -> HighlightTagRule {
        HighlightTagRule {
            id,
            title: title.to_string(),
            pattern: pattern.to_string(),
            enabled,
            order,
        }
    }

    fn tags(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    // ─── serde ───────────────────────────────────────────────

    #[test]
    fn test_highlight_tag_rule_serde_roundtrip() {
        let r = rule(7, "题材", "科幻|奇幻", true, 3);
        let json = serde_json::to_string(&r).unwrap();
        assert!(json.contains("\"enabled\""));
        assert!(json.contains("\"order\""));
        let decoded: HighlightTagRule = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded, r);
    }

    #[test]
    fn test_highlight_tag_rule_defaults() {
        // 缺省：enabled 默认 true（参考版实体默认），其余空值
        let decoded: HighlightTagRule = serde_json::from_str(r#"{"pattern": "a"}"#).unwrap();
        assert!(decoded.enabled);
        assert_eq!(decoded.id, 0);
        assert_eq!(decoded.title, "");
        assert_eq!(decoded.order, 0);
    }

    #[test]
    fn test_tag_group_rule_serde_roundtrip() {
        let r = TagGroupRule {
            id: 2,
            pattern: "校园".to_string(),
            groupName: "青春".to_string(),
            order: 1,
        };
        let json = serde_json::to_string(&r).unwrap();
        assert!(json.contains("\"groupName\""), "groupName 须为 camelCase");
        let decoded: TagGroupRule = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded, r);

        let blank: TagGroupRule = serde_json::from_str("{}").unwrap();
        assert_eq!(blank, TagGroupRule::default());
    }

    // ─── book_display_tag_list ───────────────────────────────

    #[test]
    fn test_display_tag_list_split_trim_dedup() {
        // customTag 在前、kind 在后；各自 splitNotBlank + distinct；整体 distinct
        let list = book_display_tag_list("科幻, 校园 ,科幻", "校园,玄幻\n科幻");
        assert_eq!(list, vec!["科幻", "校园", "玄幻"]);
    }

    #[test]
    fn test_display_tag_list_blank_and_null_like() {
        assert!(book_display_tag_list("", "").is_empty());
        assert!(book_display_tag_list(" ,\n , ", "").is_empty());
        assert_eq!(book_display_tag_list("", "悬疑"), vec!["悬疑"]);
        // \r 经 trim 一并去除（CRLF 数据宽容）
        assert_eq!(book_display_tag_list("a\r\nb", ""), vec!["a", "b"]);
    }

    // ─── parse_highlighted_tags ──────────────────────────────

    #[test]
    fn test_parse_first_match_wins_and_order() {
        let rules = vec![
            rule(1, "科幻", "科幻", true, 0),
            rule(2, "复合", "科幻|校园", true, 1),
        ];
        let result = parse_highlighted_tags(&rules, &tags(&["科幻", "校园", "历史"]));
        // 「科幻」首条规则命中即 break，不进「复合」组
        assert_eq!(result.highlighted.len(), 2);
        assert_eq!(result.highlighted[0].title.as_deref(), Some("科幻"));
        assert_eq!(result.highlighted[0].labels, tags(&["科幻"]));
        assert_eq!(result.highlighted[1].title.as_deref(), Some("复合"));
        assert_eq!(result.highlighted[1].labels, tags(&["校园"]));
        assert_eq!(result.regular, tags(&["历史"]));
    }

    #[test]
    fn test_parse_sorted_by_order_regardless_of_input() {
        // 输入乱序：order 大的规则后求值（首命中归属 order 小者）
        let rules = vec![
            rule(1, "后", "标签", true, 5),
            rule(2, "前", "标签", true, 1),
        ];
        let result = parse_highlighted_tags(&rules, &tags(&["标签"]));
        assert_eq!(result.highlighted.len(), 1);
        assert_eq!(result.highlighted[0].title.as_deref(), Some("前"));
    }

    #[test]
    fn test_parse_invalid_regex_skipped() {
        let rules = vec![rule(1, "坏", "(", true, 0), rule(2, "好", "校园", true, 1)];
        let result = parse_highlighted_tags(&rules, &tags(&["校园", "("]));
        // 坏规则跳过；「(」无规则命中入 regular
        assert_eq!(result.highlighted.len(), 1);
        assert_eq!(result.highlighted[0].labels, tags(&["校园"]));
        assert_eq!(result.regular, tags(&["("]));
    }

    #[test]
    fn test_parse_blank_title_is_none_and_empty_group_dropped() {
        let rules = vec![
            rule(1, "  ", "校园", true, 0),
            rule(2, "未命中组", "历史", true, 1),
        ];
        let result = parse_highlighted_tags(&rules, &tags(&["校园"]));
        assert_eq!(result.highlighted.len(), 1, "无命中的组不输出");
        assert_eq!(result.highlighted[0].title, None, "空白标题 → None");
    }

    #[test]
    fn test_parse_empty_rules_and_empty_tags() {
        // 无规则：全部入 regular（对齐参考版 rules.isEmpty() 分支）
        let result = parse_highlighted_tags(&[], &tags(&["a", "b"]));
        assert!(result.highlighted.is_empty());
        assert_eq!(result.regular, tags(&["a", "b"]));
        // 全部规则编译失败：同上
        let result = parse_highlighted_tags(&[rule(1, "t", "[", true, 0)], &tags(&["a"]));
        assert!(result.highlighted.is_empty());
        assert_eq!(result.regular, tags(&["a"]));
        // 空标签列表：空结果
        let result = parse_highlighted_tags(&[rule(1, "t", "a", true, 0)], &[]);
        assert!(result.highlighted.is_empty());
        assert!(result.regular.is_empty());
    }

    #[test]
    fn test_parse_empty_pattern_matches_all() {
        // 参考版 Regex("") 语义：空 pattern 命中所有标签
        let rules = vec![rule(1, "全部", "", true, 0)];
        let result = parse_highlighted_tags(&rules, &tags(&["a", "b"]));
        assert_eq!(result.highlighted.len(), 1);
        assert_eq!(result.highlighted[0].labels, tags(&["a", "b"]));
        assert!(result.regular.is_empty());
    }

    #[test]
    fn test_parse_java_dialect_and_fancy_fallback() {
        // \uXXXX Java 转义经 adapt_java_regex 适配为 \x{XXXX}
        let rules = vec![rule(1, "转义", r"\u6821园", true, 0)];
        let result = parse_highlighted_tags(&rules, &tags(&["校园"]));
        assert_eq!(result.highlighted[0].labels, tags(&["校园"]));
        // 后顾断言：regex crate 不支持 → fancy-regex 回退命中
        let rules = vec![rule(2, "后顾", r"(?<=科)幻", true, 0)];
        let result = parse_highlighted_tags(&rules, &tags(&["科幻", "幻想"]));
        assert_eq!(result.highlighted[0].labels, tags(&["科幻"]));
        assert_eq!(result.regular, tags(&["幻想"]));
    }

    #[test]
    fn test_evaluation_json_shape() {
        let rules = vec![rule(1, "题材", "科幻", true, 0)];
        let result = parse_highlighted_tags(&rules, &tags(&["科幻", "历史"]));
        let json = serde_json::to_value(&result).unwrap();
        assert_eq!(json["highlighted"][0]["title"], "题材");
        assert_eq!(json["highlighted"][0]["labels"][0], "科幻");
        assert_eq!(json["regular"][0], "历史");
        // title 空白 → JSON null（键保留）
        let rules = vec![rule(2, "", "历史", true, 0)];
        let result = parse_highlighted_tags(&rules, &tags(&["历史"]));
        let json = serde_json::to_value(&result).unwrap();
        assert_eq!(json["highlighted"][0]["title"], serde_json::Value::Null);
    }
}
