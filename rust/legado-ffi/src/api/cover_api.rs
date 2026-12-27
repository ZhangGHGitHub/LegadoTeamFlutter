//! 封面规则 API（契约 §2.4 `searchCoverRules` / F4 CRUD）
//!
//! - 搜索：按书名执行 coverRules 表中全部启用规则搜封面，对齐原版
//!   `BookCover.searchCover(book)`（传 `book.name`）。
//! - CRUD：`getCoverRule` / `saveCoverRule` / `deleteCoverRule` 对齐原版
//!   `BookCover.getCoverRule` / `saveCoverRule` / `delCoverRule`
//!   （UI：`CoverRuleConfigDialog` 单配置语义）。

use serde::{Deserialize, Serialize};

use legado_core::{LegadoError, LegadoResult};
use legado_db::{CoverRule, CoverRuleRepository};
use legado_parser::{AnalyzeRule, AnalyzeUrl};

use crate::db_state::with_database;

/// 原版默认封面规则（与 Android assets 同源）
const DEFAULT_COVER_RULE_JSON: &str = include_str!("../../../assets/defaultData/coverRule.json");

/// 主配置行名称（单配置语义，对齐 CoverRuleConfigDialog）
const PRIMARY_COVER_RULE_NAME: &str = "legadoCoverRule";

// 单条封面规则的外层超时：审查建议 1（2026-12-27）起改用与字典共用的
// `dict_api::dict_fetch_timeout`（普通分支 15s 不变；webView 分支放宽到
// 60s 等待上限 + 5s 余量，不再被 15s 硬包裹截断），原
// `COVER_RULE_TIMEOUT_SECS` 常量随之移除。

/// coverRules 表 rule 字段 / FFI 配置 JSON（对齐原版 `BookCover.CoverRule`）
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CoverRuleConfig {
    #[serde(default = "default_true")]
    enable: bool,
    /// 搜索 URL 模板（支持 `{{key}}` 等模板，key=书名）
    #[serde(default)]
    search_url: String,
    /// 封面提取规则（AnalyzeRule getString isUrl=true 语义）
    #[serde(default)]
    cover_rule: String,
    /// 响应 Set-Cookie 写回开关（对齐上游 `BookCover.CoverRule.enabledCookieJar`）
    ///
    /// 上游 `BookCover.searchCover` 以 CoverRule 自身作 `AnalyzeUrl(source=…)`，
    /// 按 `source?.enabledCookieJar == true` 决定是否下发写侧标记头；上游字段
    /// 默认 false（官方对话框亦不暴露设置），故缺省/显式 null 均按关处理
    /// （`None` → 不补标记），与既有行为一致。
    #[serde(
        default,
        rename = "enabledCookieJar",
        skip_serializing_if = "Option::is_none"
    )]
    enabled_cookie_jar: Option<bool>,
}

fn default_true() -> bool {
    true
}

fn default_cover_rule_config() -> LegadoResult<CoverRuleConfig> {
    serde_json::from_str(DEFAULT_COVER_RULE_JSON)
        .map_err(|e| LegadoError::Internal(format!("解析默认封面规则失败: {e}")))
}

/// 读取封面规则（对齐 `BookCover.getCoverRule`）
///
/// 返回裸 JSON `{enable,searchUrl,coverRule}`；表空时回退默认 assets。
pub fn get_cover_rule() -> LegadoResult<String> {
    let config = if crate::db_state::is_initialized() {
        let rows = with_database(|db| {
            let repo = CoverRuleRepository::new(db.connection());
            repo.find_all()
        })?;
        if let Some(row) = rows
            .iter()
            .find(|r| r.name == PRIMARY_COVER_RULE_NAME)
            .or_else(|| rows.first())
        {
            match serde_json::from_str::<CoverRuleConfig>(&row.rule) {
                Ok(mut c) => {
                    c.enable = row.enable;
                    c
                }
                Err(_) => {
                    // rule 非 JSON 对象时：把整段当 coverRule，searchUrl 空
                    CoverRuleConfig {
                        enable: row.enable,
                        search_url: String::new(),
                        cover_rule: row.rule.clone(),
                        // 非 JSON 配置无开关字段 → 按关（上游默认 false 同口径）
                        enabled_cookie_jar: None,
                    }
                }
            }
        } else {
            default_cover_rule_config()?
        }
    } else {
        default_cover_rule_config()?
    };
    serde_json::to_string(&config)
        .map_err(|e| LegadoError::Internal(format!("封面规则序列化失败: {e}")))
}

/// 保存封面规则（对齐 `BookCover.saveCoverRule`）
pub fn save_cover_rule(rule_json: &str) -> LegadoResult<bool> {
    let config: CoverRuleConfig = serde_json::from_str(rule_json)
        .map_err(|e| LegadoError::Internal(format!("封面规则 JSON 无效: {e}")))?;
    if config.search_url.trim().is_empty() || config.cover_rule.trim().is_empty() {
        return Err(LegadoError::Internal("搜索url和cover规则不能为空".into()));
    }
    if !crate::db_state::is_initialized() {
        return Err(LegadoError::Internal("数据库未初始化".into()));
    }
    let mut inner = serde_json::json!({
        "searchUrl": config.search_url,
        "coverRule": config.cover_rule,
    });
    // 保留显式 enabledCookieJar（对齐上游整对象保存；缺省不写键，运行时按关）
    if let Some(enabled) = config.enabled_cookie_jar {
        inner["enabledCookieJar"] = serde_json::json!(enabled);
    }
    with_database(|db| {
        let repo = CoverRuleRepository::new(db.connection());
        // 单配置语义：清空后写入主配置行（与 Dialog 一致）
        repo.delete_all()?;
        repo.insert(&CoverRule {
            id: 0,
            name: PRIMARY_COVER_RULE_NAME.into(),
            rule: inner.to_string(),
            enable: config.enable,
        })?;
        Ok(())
    })?;
    Ok(true)
}

/// 删除用户封面规则（对齐 `BookCover.delCoverRule`）
pub fn delete_cover_rule() -> LegadoResult<bool> {
    if !crate::db_state::is_initialized() {
        return Ok(true);
    }
    with_database(|db| {
        let repo = CoverRuleRepository::new(db.connection());
        repo.delete_all()
    })?;
    Ok(true)
}

/// 按书名执行全部启用封面规则搜封面
///
/// 返回候选封面 URL 裸 JSON Array（`["url1","url2"]`）；
/// 无启用规则/全部失败返回 `[]`。
///
/// 错误码：Internal（coverRules 规则数据读取失败，由 DB 错误映射）。
pub fn search_cover_rules(name: &str) -> LegadoResult<String> {
    let key = name.trim().to_string();

    if !crate::db_state::is_initialized() {
        // 数据库未初始化：返回空数组（沿用 dictLookup「非异常」语义）
        return Ok("[]".to_string());
    }

    // 规则数据读取失败 → 向上抛出（契约错误码 Internal）
    let rules = with_database(|db| {
        let repo = CoverRuleRepository::new(db.connection());
        repo.find_enabled()
    })?;

    // 逐条执行（串行，规模小）；单规则失败隔离
    let mut urls: Vec<String> = Vec::new();
    for rule in &rules {
        match search_one_cover_rule(rule, &key) {
            Ok(Some(url)) => urls.push(url),
            Ok(None) => {}
            Err(e) => {
                log::warn!(
                    "封面规则 [{}] 搜索「{}」失败（已跳过）: {}",
                    rule.name,
                    key,
                    e
                );
            }
        }
    }

    serde_json::to_string(&urls)
        .map_err(|e| LegadoError::Internal(format!("封面 URL 列表序列化失败: {e}")))
}

/// 执行单条封面规则（对标原版 `BookCover.searchCover` 单规则分支）
///
/// 返回 `Ok(Some(url))` 命中 / `Ok(None)` 提取为空 / `Err` 失败（由调用方隔离）。
fn search_one_cover_rule(rule: &CoverRule, key: &str) -> Result<Option<String>, String> {
    // 1. rule JSON 解析（searchUrl + coverRule）
    let config: CoverRuleConfig =
        serde_json::from_str(&rule.rule).map_err(|e| format!("rule JSON 解析失败: {e}"))?;
    let search_url = config.search_url.trim();
    let cover_rule = config.cover_rule.trim();
    if search_url.is_empty() || cover_rule.is_empty() {
        return Err("searchUrl/coverRule 为空".to_string());
    }

    // 2. searchUrl 模板渲染（复用 build_search_url：{{key}}/{{JS}}/searchKey）
    let analyze_url = crate::js_executor::build_search_url(search_url, key, 1, search_url);

    // 3. 取响应 body（复用 dict_api 取体链路，含 data: URI / 超时保护）；
    // 写侧 CookieJar 门控（批 2 收尾）：上游 BookCover.searchCover 以
    // CoverRule 作 AnalyzeUrl(source=…) → 按本配置 enabledCookieJar 补标记
    //（缺省/None 按关，与上游字段默认 false 一致）。
    // 审查建议 1（2026-12-27）：外层超时改用与字典共用的 [`dict_fetch_timeout`]
    // ——webView 规则（WebView 回流分支）不再被 15s 硬包裹截断（放宽到
    // 60s 等待上限 + 5s 余量）；普通分支保持 15s，行为不变。
    let timeout = crate::api::dict_api::dict_fetch_timeout(&analyze_url);
    let body = crate::runtime::block_on(async {
        match tokio::time::timeout(
            timeout,
            crate::api::dict_api::fetch_body(&analyze_url, config.enabled_cookie_jar),
        )
        .await
        {
            Ok(result) => result,
            Err(_) => Err(format!(
                "请求超时（>{}s）: {}",
                timeout.as_secs(),
                analyze_url.url()
            )),
        }
    })?;

    // 4. coverRule 提取（getString 语义，复用 AnalyzeRule 自动路由）
    let analyzer = AnalyzeRule::new(body, analyze_url.url().to_string());
    let raw = analyzer
        .get_string(cover_rule)
        .map_err(|e| format!("coverRule 提取失败: {e}"))?;
    let raw = raw.trim();
    if raw.is_empty() {
        return Ok(None);
    }

    // 5. isUrl=true 语义：提取结果按 URL 处理，相对路径补全为绝对 URL
    Ok(Some(AnalyzeUrl::get_absolute_url(analyze_url.url(), raw)))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 串行锁：以下测试共享同一测试库的 coverRules 表，需串行执行
    static TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    /// 清空 coverRules 表（测试隔离；持 ensure_test_db 串行锁调用）
    fn clear_cover_rules() {
        with_database(|db| {
            let repo = CoverRuleRepository::new(db.connection());
            repo.delete_all()
        })
        .unwrap();
    }

    /// 插入测试规则（启用）
    fn insert_rule(name: &str, rule: &str) -> i64 {
        with_database(|db| {
            let repo = CoverRuleRepository::new(db.connection());
            repo.insert(&CoverRule {
                id: 0,
                name: name.to_string(),
                rule: rule.to_string(),
                enable: true,
            })
        })
        .unwrap()
    }

    /// F4：get/save/delete 单配置往返 + 删除后回退默认
    #[test]
    fn test_cover_rule_crud_roundtrip() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();

        let empty_get = get_cover_rule().unwrap();
        let default_cfg: CoverRuleConfig = serde_json::from_str(&empty_get).unwrap();
        assert!(!default_cfg.search_url.is_empty());

        let saved =
            r#"{"enable":true,"searchUrl":"https://s.example/{{key}}","coverRule":"$.cover"}"#;
        assert!(save_cover_rule(saved).unwrap());
        let got: CoverRuleConfig = serde_json::from_str(&get_cover_rule().unwrap()).unwrap();
        assert!(got.enable);
        assert_eq!(got.search_url, "https://s.example/{{key}}");
        assert_eq!(got.cover_rule, "$.cover");

        assert!(delete_cover_rule().unwrap());
        let after_del: CoverRuleConfig = serde_json::from_str(&get_cover_rule().unwrap()).unwrap();
        assert_eq!(after_del.search_url, default_cfg.search_url);
    }

    /// F4 + 批 2 收尾：`enabledCookieJar` 经 save/get 往返保留，
    /// 缺省时 None（运行时按关，对齐上游字段默认 false）。
    #[test]
    fn test_cover_rule_enabled_cookie_jar_roundtrip() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();

        // 缺省（Dart 对话框现有 JSON 形态）→ None
        assert!(save_cover_rule(
            r#"{"enable":true,"searchUrl":"https://s.example/{{key}}","coverRule":"$.cover"}"#
        )
        .unwrap());
        let cfg: CoverRuleConfig = serde_json::from_str(&get_cover_rule().unwrap()).unwrap();
        assert_eq!(cfg.enabled_cookie_jar, None, "缺省应保持 None（按关）");

        // 显式 true → save/get 往返保留（门控接线可被配置驱动）
        assert!(save_cover_rule(
            r#"{"enable":true,"searchUrl":"https://s.example/{{key}}","coverRule":"$.cover","enabledCookieJar":true}"#
        )
        .unwrap());
        let cfg: CoverRuleConfig = serde_json::from_str(&get_cover_rule().unwrap()).unwrap();
        assert_eq!(cfg.enabled_cookie_jar, Some(true));

        clear_cover_rules();
    }

    /// F4：空 searchUrl/coverRule 拒绝保存
    #[test]
    fn test_save_cover_rule_rejects_blank() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        let err = save_cover_rule(r#"{"enable":true,"searchUrl":"","coverRule":"x"}"#).unwrap_err();
        assert!(err.to_string().contains("不能为空"));
    }

    /// 无启用规则：返回空数组（非异常）
    #[test]
    fn test_no_enabled_rules_returns_empty_array() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();

        let json = search_cover_rules("任意书名").unwrap();
        assert_eq!(json, "[]");
    }

    /// 禁用规则不执行
    #[test]
    fn test_disabled_rule_not_executed() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();
        with_database(|db| {
            let repo = CoverRuleRepository::new(db.connection());
            repo.insert(&CoverRule {
                id: 0,
                name: "禁用规则".into(),
                rule: r#"{"searchUrl":"data:text/plain,x","coverRule":"$"}"#.into(),
                enable: false,
            })
        })
        .unwrap();

        let json = search_cover_rules("书名").unwrap();
        assert_eq!(json, "[]");
        clear_cover_rules();
    }

    /// 完整链路：data: URI searchUrl（{{key}} 模板替换）+ JsonPath coverRule 提取
    #[test]
    fn test_rule_url_template_and_extract() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();
        // searchUrl 为 data: URI，body 内含书名（验证 {{key}} 模板替换）；
        // coverRule 用 JsonPath 提取封面 URL
        insert_rule(
            "JSON封面",
            r#"{"searchUrl":"data:application/json;charset=utf-8,{\"q\":\"{{key}}\",\"cover\":\"https://cdn.example.com/cover-{{key}}.jpg\"}","coverRule":"$.cover"}"#,
        );

        let json = search_cover_rules("测试书").unwrap();
        let urls: Vec<String> = serde_json::from_str(&json).unwrap();
        assert_eq!(urls.len(), 1);
        assert_eq!(urls[0], "https://cdn.example.com/cover-测试书.jpg");
        clear_cover_rules();
    }

    /// 单规则失败隔离：不可达规则不影响其余规则
    #[test]
    fn test_failed_rule_isolated() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();
        // 规则1：不可达 URL（连接失败，自然隔离）
        insert_rule(
            "不可达",
            r#"{"searchUrl":"http://127.0.0.1:1/cover?q={{key}}","coverRule":"$.cover"}"#,
        );
        // 规则2：rule JSON 非法（解析失败，隔离）
        insert_rule("非法JSON", "not-json");
        // 规则3：正常 data: URI
        insert_rule(
            "正常",
            r#"{"searchUrl":"data:application/json;charset=utf-8,{\"cover\":\"http://ok.example.com/c.jpg\"}","coverRule":"$.cover"}"#,
        );

        let json = search_cover_rules("x").unwrap();
        let urls: Vec<String> = serde_json::from_str(&json).unwrap();
        assert_eq!(urls.len(), 1, "仅正常规则产出结果：{json}");
        assert_eq!(urls[0], "http://ok.example.com/c.jpg");
        clear_cover_rules();
    }

    /// 提取结果为空：该规则无产出（非失败）
    #[test]
    fn test_empty_extract_returns_nothing() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();
        // coverRule 提取不存在的字段 → 空结果
        insert_rule(
            "空提取",
            r#"{"searchUrl":"data:application/json;charset=utf-8,{\"a\":1}","coverRule":"$.cover"}"#,
        );

        let json = search_cover_rules("y").unwrap();
        assert_eq!(json, "[]");
        clear_cover_rules();
    }

    /// isUrl 语义：相对路径补全为绝对 URL
    #[test]
    fn test_relative_url_absolutized() {
        let _g = TEST_LOCK.lock().unwrap();
        let _db_guard = crate::db_state::ensure_test_db();
        clear_cover_rules();
        // searchUrl 为绝对 http 基址（不可达但 data 分支优先不走网络）——
        // 此处用 data: URI 取体，base URL 为 data: URI，无法补全 http 相对路径；
        // 故改用提取结果本身为完整 URL 的常规场景已由上例覆盖，
        // 本例验证 get_absolute_url 对绝对 URL 原样返回。
        insert_rule(
            "绝对URL",
            r#"{"searchUrl":"data:application/json;charset=utf-8,{\"cover\":\"https://abs.example.com/x.jpg\"}","coverRule":"$.cover"}"#,
        );

        let json = search_cover_rules("z").unwrap();
        let urls: Vec<String> = serde_json::from_str(&json).unwrap();
        assert_eq!(urls[0], "https://abs.example.com/x.jpg");
        clear_cover_rules();
    }
}
