//! 词典查询 API（Task #137：对齐 Android 原版字典规则体系）
//!
//! 提供词典查询（API_CONTRACT.md §3 需求 4：`dictLookup`）。
//!
//! ## 原版机制（`app/src/main/java/io/legado/app/`）
//!
//! Android 原版不使用静态词典，而是「字典规则（dict_rules）」体系：
//! - `data/entities/DictRule.kt`：规则实体（name 主键 / urlRule / showRule /
//!   enabled / sortNumber），`DictRule.search(word)` 执行查询：
//!   `AnalyzeUrl(urlRule, key = word)` 取响应 body → showRule 为空直接返回，
//!   否则 `AnalyzeRule.getString(showRule, mContent = body)` 解析；
//! - `data/dao/DictRuleDao.kt`：`enabled` 查询按 sortNumber 排序，
//!   阅读器字典弹窗（`ui/dict/DictViewModel`）逐条执行启用规则，每规则一个页签；
//! - `help/DefaultData.kt` + `assets/defaultData/dictRules.json`：
//!   内置默认 5 个字典源（海词中文 / 海词英文 / 有道 / 哔哩 / 百度汉语），
//!   版本升级时 `importDefaultDictRules` 写入。
//!
//! ## 本实现（Rust 轨）
//!
//! - 数据源为 `dict_rules` 表（`DictRuleRepository`）；表为空时注入原版默认
//!   5 源（`legado_db::DictRuleRepository::seed_default_rules`，
//!   对标 Kotlin `importDefaultDictRules`）；
//! - 查询链路复用项目既有能力：`legado_parser::AnalyzeUrl`（urlRule 模板/
//!   `{{key}}` 替换/请求选项/data: URI）+ `legado_net::LegadoClient`（HTTP）
//!   + `legado_parser::AnalyzeRule`（showRule CSS/XPath/JsonPath/正则）
//!   + `legado-js` QuickJS（`@js:` 规则，经 `JsExecutor` 注入，需 quickjs 特性）；
//! - JS 作用域对齐 Kotlin `AnalyzeUrl/AnalyzeRule.evalJS` 的绑定语义：
//!   以 `var key/word/result = <JSON 字符串字面量>` 前置注入
//!   （同 `js_executor::execute_login_check_response` 的 result 注入模式）；
//! - 各启用规则的结果逐条写入 `definitions`（前缀 `【规则名】` 区分来源，
//!   原版为每规则独立页签，本契约 DictEntry 为扁平列表）；规则执行失败
//!   （网络错误 / JS 报错）仅记日志并跳过，不中断整体查询；
//! - `phonetic` 恒为空字符串：原版规则产出 HTML 释义文本，无结构化音标
//!   （保留字段以兼容已冻结的 Dart `DictEntry` 模型）。
//!
//! ## 与原版的行为差异（已在 API_CONTRACT.md 登记）
//!
//! - 未启用任何规则 / 数据库未初始化：返回空 `definitions`（非异常，
//!   契约「未收录返回空列表」语义沿用）；
//! - 原版部分默认规则的 showRule 依赖 Rhino 专属能力
//!   （`JavaImporter`/`Packages.org.jsoup`/`cache.putMemory` 等），
//!   QuickJS 环境无法等价复现；规则数据以原版 JSON 为准不做改写，
//!   此类规则执行失败时按上述跳过策略处理；
//! - 入参仅 trim 归一化、不再小写：原版将选中文本原样传给规则
//!   （中文词不适用小写化）；
//! - 释义文本做了轻量 HTML → 纯文本转换（`DictEntry.definitions` 为纯文本列表，
//!   原版则在 WebView 中渲染 HTML）。

use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use regex::Regex;
use serde::Serialize;

use legado_core::{LegadoError, LegadoResult};
use legado_db::{DictRule, DictRuleRepository};
use legado_parser::{AnalyzeRule, AnalyzeUrl, JsExecutor};

use crate::db_state::with_database;

/// 单条字典规则的请求超时（秒）
///
/// 原版无显式超时（跟随全局 OkHttp 配置）；此处限制单规则耗时，
/// 避免离线场景下 5 个规则串行拖垮查询。
const DICT_RULE_TIMEOUT_SECS: u64 = 15;

/// 词典条目 DTO
///
/// 序列化字段对齐 Dart `DictEntry` 模型：`word` / `phonetic` / `definitions`。
#[derive(Debug, Clone, Serialize)]
pub struct DictEntry {
    /// 归一化后的单词（trim）
    pub word: String,
    /// 音标（字典规则链路无结构化音标，恒为空字符串）
    pub phonetic: String,
    /// 释义条目列表（每条对应一个启用字典规则的结果，前缀 `【规则名】`）
    pub definitions: Vec<String>,
}

/// 查询词典释义（字典规则引擎）
///
/// 对标 Kotlin `ui/dict/DictViewModel.initData + search`：
/// 加载全部启用规则（按 sortNumber 排序）→ 逐条执行 `DictRule.search(word)`。
///
/// - 数据库未初始化：降级返回空 `definitions`（保持旧版「非异常」语义）；
/// - 表为空：先注入原版默认 5 个字典源；
/// - 单规则失败（网络/JS 错误）仅记日志跳过。
pub fn dict_lookup(word: &str) -> LegadoResult<DictEntry> {
    let key = word.trim().to_string();

    if !crate::db_state::is_initialized() {
        // 数据库未初始化：与旧静态表时代的「无异常」语义保持一致
        return Ok(empty_entry(key));
    }

    let rules = with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        // 对标 Kotlin DefaultData.importDefaultDictRules：表为空时注入原版默认 5 源
        repo.seed_default_rules()?;
        repo.find_enabled()
    })?;

    // 无启用规则：返回空 definitions（契约约定非异常）
    let mut definitions = Vec::new();
    for rule in rules {
        match search_dict_rule(&rule, &key) {
            Ok(text) => {
                let text = html_to_text(&text);
                if !text.trim().is_empty() {
                    definitions.push(format!("【{}】{}", rule.name, text.trim()));
                }
            }
            Err(e) => {
                // 原版在独立页签内展示单规则错误；本契约为扁平列表，失败仅记日志跳过
                log::warn!("字典规则 [{}] 查询「{}」失败: {}", rule.name, key, e);
            }
        }
    }

    Ok(DictEntry {
        word: key,
        phonetic: String::new(),
        definitions,
    })
}

// ─── 字典规则管理（API_CONTRACT.md §2.45）─────────────────────────────
//
// 供管理页（CRUD/启停/排序/导入）使用，直接改变 dict_lookup 的查询行为：
// 启停/排序改变「哪些规则执行、以何序执行」，增删/导入改变规则集合。
// 对标 Kotlin `DictRuleViewModel`（upSortNumber/enableSelection/
// disableSelection/importDefault）+ `ImportDictRuleDialog`（GSON 数组/
// 单对象，REPLACE by name）。

/// 字典规则 DTO（序列化字段对齐契约 §2.45：camelCase）
#[derive(Debug, Clone, Serialize)]
pub struct DictRuleDto {
    pub id: i64,
    pub name: String,
    #[serde(rename = "urlRule")]
    pub url_rule: String,
    #[serde(rename = "showRule")]
    pub show_rule: String,
    pub enabled: bool,
    #[serde(rename = "sortNumber")]
    pub sort_number: i32,
}

impl From<&DictRule> for DictRuleDto {
    fn from(r: &DictRule) -> Self {
        Self {
            id: r.id,
            name: r.name.clone(),
            url_rule: r.url_rule.clone(),
            show_rule: r.show_rule.clone(),
            enabled: r.is_enabled,
            sort_number: r.sort_order,
        }
    }
}

/// 列出全部字典规则（空表先注入原版默认 5 源，`ORDER BY sortNumber, id`）
pub fn dict_rule_list() -> LegadoResult<Vec<DictRuleDto>> {
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        // 表为空时注入原版默认 5 源（对标 dict_lookup 的 seed 行为）
        repo.seed_default_rules()?;
        let rules = repo.list_all_ordered()?;
        Ok(rules.iter().map(DictRuleDto::from).collect::<Vec<_>>())
    })
}

/// 新增一条字典规则（enabled=1, sortNumber=0）
///
/// name 重复时因 UNIQUE 约束返回错误（对标原版 name 主键语义）。
pub fn dict_rule_add(name: &str, url_rule: &str, show_rule: &str) -> LegadoResult<i64> {
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        repo.insert(name, url_rule, show_rule)
    })
}

/// 更新字典规则（按 id，改 name/urlRule/showRule）
pub fn dict_rule_update(
    id: i64,
    name: &str,
    url_rule: &str,
    show_rule: &str,
) -> LegadoResult<bool> {
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        repo.update(id, name, url_rule, show_rule)
    })
}

/// 删除字典规则（按 id）
pub fn dict_rule_delete(id: i64) -> LegadoResult<bool> {
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        repo.delete(id)
    })
}

/// 设置字典规则启用/禁用（按 id）
pub fn dict_rule_set_enabled(id: i64, enabled: bool) -> LegadoResult<bool> {
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        repo.set_enabled(id, enabled)
    })
}

/// 按给定 ID 顺序重编号 sortNumber（0..n，对标 upSortNumber）
///
/// `ids_json` 为 JSON 数组（如 `[3,1,2]`），表示拖拽后的完整有序 ID 列表。
pub fn dict_rule_reorder(ids_json: &str) -> LegadoResult<i32> {
    let ids: Vec<i64> = serde_json::from_str(ids_json)
        .map_err(|e| LegadoError::Database(format!("解析 reorder IDs 失败: {e}")))?;
    with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        repo.reorder(&ids)?;
        Ok(ids.len() as i32)
    })
}

/// 导入字典规则（GSON 数组/单对象，REPLACE by name），返回导入条数
///
/// `kind` = "text"：`json_or_url` 为 JSON 文本（数组或单对象）；
/// `kind` = "url"：`json_or_url` 为 URL，先用既有抓取链路取 body 再解析。
/// 对标 Kotlin `ImportDictRuleDialog`（REPLACE by name）；解析/抓取失败
/// **返回明确错误**（导入是显式动作，与 dict_lookup 的静默跳过不同）。
pub fn dict_rule_import(json_or_url: &str, kind: &str) -> LegadoResult<i32> {
    let body = match kind {
        "url" => fetch_url_body(json_or_url)?,
        _ => json_or_url.to_string(),
    };

    let rules = parse_import_rules(&body)?;

    let count = with_database(|db| {
        let repo = DictRuleRepository::new(db.connection());
        for rule in &rules {
            // REPLACE by name：同名覆盖（保留 id），异名插入
            repo.upsert_by_name(rule)?;
        }
        Ok(rules.len() as i32)
    })?;

    Ok(count)
}

/// 抓取 URL body（对齐 dict_lookup 的 AnalyzeUrl 用法，复用 fetch_body）
fn fetch_url_body(url: &str) -> LegadoResult<String> {
    if url.trim().is_empty() {
        return Err(LegadoError::Database("导入 URL 为空".to_string()));
    }
    // 纯 URL（非规则模板）：构建单变量请求走既有取体链路
    let analyze_url = AnalyzeUrl::parse(url, &HashMap::new(), 1)
        .map_err(|e| LegadoError::Database(format!("解析导入 URL 失败: {e}")))?;
    // 写侧 CookieJar 门控：导入动作无源上下文（上游 ImportDictRuleDialog
    // 同为显式导入、不经 BaseSource），恒不补标记。
    // 步骤 5 第二轮：webView 分支外层预算放宽到 65s（60s 等待上限 + 5s 余量，
    // [`dict_fetch_timeout`]）
    let timeout = dict_fetch_timeout(&analyze_url);
    let body = crate::runtime::block_on(async {
        match tokio::time::timeout(timeout, fetch_body(&analyze_url, None)).await {
            Ok(result) => result,
            Err(_) => Err(format!("抓取超时（>{}s）: {url}", timeout.as_secs())),
        }
    })
    .map_err(LegadoError::Database)?;
    Ok(body)
}

/// 解析导入 JSON（数组或单对象）为规则列表
///
/// 字段对齐原版 `DictRule`（name/urlRule/showRule/enabled/sortNumber），
/// 缺省 enabled=true、sortNumber=0（GSON 语义）。
fn parse_import_rules(body: &str) -> LegadoResult<Vec<DictRule>> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return Err(LegadoError::Database("导入内容为空".to_string()));
    }

    // 复用原版模型（serde 字段名 camelCase 对齐 GSON）
    type LegacyRule = legado_core::models::DictRule;

    let legacy: Vec<LegacyRule> = if trimmed.starts_with('[') {
        serde_json::from_str(trimmed)
            .map_err(|e| LegadoError::Database(format!("解析导入 JSON 数组失败: {e}")))?
    } else {
        let single: LegacyRule = serde_json::from_str(trimmed)
            .map_err(|e| LegadoError::Database(format!("解析导入 JSON 单对象失败: {e}")))?;
        vec![single]
    };

    Ok(legacy
        .into_iter()
        .filter(|r| !r.name.trim().is_empty())
        .map(|m| DictRule {
            id: 0,
            name: m.name.trim().to_string(),
            url_rule: m.url_rule,
            show_rule: m.show_rule,
            is_enabled: m.enabled,
            sort_order: m.sort_number,
        })
        .collect())
}

/// 执行单条字典规则查询（对标 Kotlin `DictRule.search`）
///
/// 流程：`AnalyzeUrl(urlRule, key)` 构建请求（含 `@js:` / `{{key}}` /
/// data: URI / 请求选项解析）→ HTTP 或 data: URI 取 body →
/// showRule 为空直接返回 body，否则经 `AnalyzeRule` 链路解析。
pub(crate) fn search_dict_rule(rule: &DictRule, key: &str) -> Result<String, String> {
    // 1. 构建请求（对标 AnalyzeUrl(urlRule, key = word)）
    let analyze_url = build_request(rule, key)?;

    // 2. 取响应 body（单规则超时保护）
    // 写侧 CookieJar 门控：DictRule 无 enabledCookieJar 字段（上游
    // DictRule.search 构造 AnalyzeUrl 不传 source），恒不补标记。
    // 步骤 5 第二轮：webView 分支外层预算放宽到 65s（60s 等待上限 + 5s 余量，
    // [`dict_fetch_timeout`]，研究决策点 B：15s 硬包裹会截断 WebView 等待）；
    // 普通分支保持 15s。
    let timeout = dict_fetch_timeout(&analyze_url);
    let body = crate::runtime::block_on(async {
        match tokio::time::timeout(timeout, fetch_body(&analyze_url, None)).await {
            Ok(result) => result,
            Err(_) => Err(format!(
                "请求超时（>{}s）: {}",
                timeout.as_secs(),
                analyze_url.url()
            )),
        }
    })?;

    // 3. showRule 解析（对标 AnalyzeRule.getString(showRule, mContent = body)）
    apply_show_rule(&rule.name, &rule.show_rule, &body, analyze_url.url(), key)
}

// ─── 请求构建 / 发送 ────────────────────────────────────────────

/// 构建字典规则请求
///
/// - quickjs 构建：`AnalyzeUrl::parse_with_js` 支持 `@js:` urlRule 与
///   `{{java.xxx()}}` 内嵌表达式（对齐 Kotlin `AnalyzeUrl.analyzeJs` +
///   `replaceKeyPageJs`，JS 作用域含 key 绑定）；
/// - 非 quickjs 构建：仅做变量替换的 `AnalyzeUrl::parse`，
///   依赖 JS 的规则将自然失败（跳过策略见 [`dict_lookup`]）。
fn build_request(rule: &DictRule, key: &str) -> Result<AnalyzeUrl, String> {
    let tag = engine_tag(&rule.name);
    // Kotlin AnalyzeUrl 构造时把 key 绑定进 JS 作用域，此处经前置注入等价实现
    let executor = DictScopeExecutor::new(base_js_executor(&tag), key, &rule.url_rule);
    let mut vars = HashMap::new();
    vars.insert("key".to_string(), key.to_string());
    vars.insert("word".to_string(), key.to_string());

    #[cfg(feature = "quickjs")]
    {
        AnalyzeUrl::parse_with_js(&rule.url_rule, &vars, 1, &executor).map_err(|e| e.to_string())
    }
    #[cfg(not(feature = "quickjs"))]
    {
        let _ = executor;
        AnalyzeUrl::parse(&rule.url_rule, &vars, 1).map_err(|e| e.to_string())
    }
}

/// 取响应 body：data: URI 直接解码，webView 选项走回流通道，其余普通 HTTP
///
/// `pub(crate)`：cover_api（契约 §2.4.8 searchCoverRules）与 txt_toc_rule_api
/// （TXT 目录规则测试）复用同一取体链路——步骤 5 第二轮起三处一并获得地址
/// 选项（webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy）消费，属预期。
///
/// 分支次序与搜索路径（`search_single_source`）/书源路径（`fetch_page`）一致：
/// data URI 与 `type` 选项优先于 webView；`webView=true`（且无 `type`、非
/// data URI）→ WebView 回流通道（等待上限 [`DEFAULT_WEBVIEW_TIMEOUT`] 60s，
/// 无订阅者/`[ERROR]`/空结果/超时 → 明确错误、不静默回退普通 HTTP，用户裁决
/// 2026-12-26）；其余 → `send_http_raw_with_client`（消费 proxy/dnsIp/retry/
/// followRedirects/`$timeout`）→ 四级编码识别 → bodyJs（上游 `DictRule.search`
/// 不传 source → 无书源上下文，缺省执行器口径；`type` 非空时函数内守卫不执行）。
///
/// `cookie_jar_enabled`：写侧 CookieJar 门控开关（批 2 收尾接线）——
/// `Some(true)` 时经 `web_book::apply_cookie_jar_marker_by_flag` 补内部标记头
/// （只补不覆盖），响应 `Set-Cookie` 才写回；`None`/`Some(false)` 不补。
/// 调用方逐个核对（上游同口径）：
/// - [`search_dict_rule`]：`DictRule` 无 `enabledCookieJar` 字段，上游
///   `DictRule.search` 构造 `AnalyzeUrl` 亦不传 source → 恒 `None`；
/// - [`fetch_url_body`]：导入动作无源上下文 → 恒 `None`；
/// - `cover_api::search_one_cover_rule`：上游 `BookCover.searchCover` 以
///   `CoverRule`（: BaseSource，含 `enabledCookieJar`）作 source → 传该开关。
pub(crate) async fn fetch_body(
    analyze_url: &AnalyzeUrl,
    cookie_jar_enabled: Option<bool>,
) -> Result<String, String> {
    // data: URI（如百度汉语规则的 data:;base64,{{...}}）无需网络
    if analyze_url.is_data_uri() {
        return analyze_url
            .get_byte_array_if_data_uri()
            .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
            .ok_or_else(|| "data: URI 解码失败".to_string());
    }

    let url = analyze_url.url();
    if url.is_empty() {
        return Err("AnalyzeUrl 解析后 URL 为空".to_string());
    }

    let client = crate::http_state::shared_client().map_err(|e| e.to_string())?;
    let mut headers = compose_fetch_headers(analyze_url, cookie_jar_enabled).unwrap_or_default();
    // 步骤 5 第二轮（批2C 同口径）：`proxy` 是代理配置而非 HTTP 头——提取
    // 代理配置（URL 选项 `proxy` 优先、header `proxy` 键次之）并剔除伪头
    //（大小写不敏感），防代理凭据随普通 HTTP 头外泄。
    let proxy = legado_fetcher::web_book::take_proxy_option(analyze_url, &mut headers);
    legado_fetcher::web_book::strip_proxy_header(&mut headers);
    // WebView 路径请求头快照（与 fetch_page/搜索路径同序）：仅显式请求头
    //（CookieJar 内部标记头由 `serialize_webview_headers` 剔除，不进事件头）
    let webview_headers = headers.clone();
    let headers_opt = if headers.is_empty() {
        None
    } else {
        Some(headers)
    };

    // webView 分支（data URI / `type` 已优先排除）：结果已是解码后 Unicode
    // 字符串，跳过四级解码；bodyJs 不作用于 webView 分支（上游
    // AnalyzeUrl.kt:523-526 同口径，由普通分支独占调用保证）
    if fetch_body_uses_web_view(analyze_url) {
        let fetched = legado_fetcher::web_book::webview_fetch(
            analyze_url,
            &webview_headers,
            headers_opt,
            &client,
            proxy.as_deref(),
            legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
        )
        .await
        .map_err(|e| e.to_string())?;
        return Ok(fetched.body);
    }

    // 普通分支（含 `type` 选项）：原始字节 + 四级编码识别（显式 charset →
    // Content-Type → HTML meta → 统计探测 → lossy UTF-8），对齐搜索/书源
    // 路径（改前 send_text 只认 Content-Type，meta-only GBK 页乱码）
    let raw = legado_fetcher::web_book::send_http_raw_with_client(
        &client,
        analyze_url,
        headers_opt,
        proxy.as_deref(),
    )
    .await
    .map_err(|e| format!("网络请求失败: {e}"))?;
    if !raw.is_success() {
        return Err(format!("HTTP {}", raw.status));
    }
    let body = legado_fetcher::web_book::decode_web_response(
        &raw.body,
        &raw.headers,
        analyze_url.charset(),
    );
    // bodyJs：响应解码后对返回内容执行（与搜索、书源请求相同机制；
    // 本函数错误形态为 String，LegadoError 转字符串上抛）
    let body = legado_fetcher::web_book::apply_body_js_option_with(body, analyze_url, None)
        .map_err(|e| e.to_string())?;
    Ok(body)
}

/// `fetch_body` 是否走 WebView 回流通道（分支条件与 `fetch_body` 及搜索路径
/// 一致：data URI 与 `type` 选项优先于 webView）
fn fetch_body_uses_web_view(analyze_url: &AnalyzeUrl) -> bool {
    analyze_url.use_web_view()
        && analyze_url.response_type().is_none()
        && !analyze_url.is_data_uri()
}

/// webView 分支外层超时的余量（秒）——审查建议 2（2026-12-27）
///
/// WebView 等待上限 [`DEFAULT_WEBVIEW_TIMEOUT`] 为 60s；外层预算若同为 60s，
/// 边界上外层可能先超时，把 WebView 通道的明确错误（无订阅者/超时/`[ERROR]`）
/// 掩盖成笼统的「请求超时」文案。外层留 5s 余量（65s），让内层错误先浮出。
const WEBVIEW_OUTER_MARGIN_SECS: u64 = 5;

/// 规则取体的外层超时预算（步骤 5 第二轮，研究决策点 B；审查建议 1+2
/// 2026-12-27 起三处共用）
///
/// 普通分支保持既有 15s 硬上限；webView 分支放宽到
/// [`DEFAULT_WEBVIEW_TIMEOUT`]（60s，与书源/搜索路径一致）+ [`WEBVIEW_OUTER_MARGIN_SECS`]
/// 余量（65s）——原版字典无外层超时、BackstageWebView 等待 60s，15s 包裹会把
/// WebView 等待截断；外层不留余量则在 60s 边界先超时、掩盖 WebView 明确错误。
///
/// `pub(crate)`（审查建议 1）：字典（[`search_dict_rule`] / [`fetch_url_body`]）、
/// `cover_api::search_one_cover_rule`、`txt_toc_rule_api::fetch_url_body` 三处
/// 共用同一取体链路（[`fetch_body`]），外层预算同口径。
pub(crate) fn dict_fetch_timeout(analyze_url: &AnalyzeUrl) -> Duration {
    if fetch_body_uses_web_view(analyze_url) {
        legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT
            + Duration::from_secs(WEBVIEW_OUTER_MARGIN_SECS)
    } else {
        Duration::from_secs(DICT_RULE_TIMEOUT_SECS)
    }
}

/// 组装取体请求头：AnalyzeUrl 规则 headers + 按源开关补写侧 CookieJar 标记
///
/// 独立成纯函数便于单测（接线存在性）：无 headers 且未补标记时返回 `None`，
/// 保持改前「空 headers → None」的发送形态。
fn compose_fetch_headers(
    analyze_url: &AnalyzeUrl,
    cookie_jar_enabled: Option<bool>,
) -> Option<HashMap<String, String>> {
    let mut headers = analyze_url.headers().clone();
    // 写侧门控（批 2 残差接线）：`Some(true)` 补内部标记头，发送前由
    // legado-net 剥离（绝不出网）；None/false 按关。
    legado_fetcher::web_book::apply_cookie_jar_marker_by_flag(&mut headers, cookie_jar_enabled);
    if headers.is_empty() {
        None
    } else {
        Some(headers)
    }
}

// ─── showRule 解析 ──────────────────────────────────────────────

/// 应用 showRule（对标 Kotlin `AnalyzeRule.getString(showRule, mContent = body)`）
///
/// - 空规则：直接返回 body（对齐 `DictRule.search` 的 isBlank 分支）；
/// - 含 `@js:` 的规则：原版 `splitSourceRule` 将 `selector@js:code` 拆为
///   级联子规则逐级执行；此处实现单级拆分（选择器结果作为 JS 的 `result`
///   绑定后再执行，覆盖默认 5 源的规则形态）；
/// - 纯选择器规则：交 `AnalyzeRule` 自动路由（CSS/XPath/JsonPath/正则）。
fn apply_show_rule(
    rule_name: &str,
    show_rule: &str,
    body: &str,
    base_url: &str,
    key: &str,
) -> Result<String, String> {
    let rule = show_rule.trim();
    if rule.is_empty() {
        return Ok(body.to_string());
    }

    let tag = engine_tag(rule_name);
    match rule.find("@js:") {
        None => build_analyzer(body, base_url, &tag, key)
            .get_string(rule)
            .map_err(|e| format!("showRule 解析失败: {e}")),
        Some(idx) => {
            let selector = rule[..idx].trim();
            let js_code = &rule[idx + "@js:".len()..];

            // 前置选择器（若有）先解析，结果作为 JS 的 result 绑定
            let intermediate = if selector.is_empty() {
                body.to_string()
            } else {
                build_analyzer(body, base_url, &tag, key)
                    .get_string(selector)
                    .map_err(|e| format!("showRule 选择器解析失败: {e}"))?
            };

            let executor = DictScopeExecutor::new(base_js_executor(&tag), key, &intermediate);
            executor.execute_js(js_code)
        }
    }
}

/// 构建规则解析器（注入字典作用域 JS 执行器，使 showRule 中的
/// `result` / `key` 绑定可用；无 quickjs 时 JS 规则降级报错）
fn build_analyzer(content: &str, base_url: &str, tag: &str, key: &str) -> AnalyzeRule {
    let executor = DictScopeExecutor::new(base_js_executor(tag), key, content);
    AnalyzeRule::with_js_executor(
        content.to_string(),
        base_url.to_string(),
        Arc::new(executor),
    )
}

// ─── JS 作用域执行器 ────────────────────────────────────────────

/// 引擎池缓存标签（按规则名分桶，同书源 URL 分桶模式）
fn engine_tag(rule_name: &str) -> String {
    format!("dict:{rule_name}")
}

/// 取底层 JS 执行器（quickjs 特性开启时为引擎池适配器，否则 None）
#[cfg(feature = "quickjs")]
fn base_js_executor(tag: &str) -> Option<Arc<dyn JsExecutor>> {
    Some(Arc::new(crate::js_executor::QuickJsExecutor::new(tag)))
}

#[cfg(not(feature = "quickjs"))]
fn base_js_executor(_tag: &str) -> Option<Arc<dyn JsExecutor>> {
    None
}

/// 字典规则 JS 作用域执行器
///
/// 对标 Kotlin `AnalyzeUrl.evalJS` / `AnalyzeRule.evalJS` 的脚本绑定
/// （`bindings["key"]` / `bindings["result"]` 等）：QuickJS 无等价
/// bindings 注入口，故以 `globalThis.key/word/result = <JSON 字面量>;`
/// 前置注入后再执行（同 `js_executor::execute_login_check_response` 的既有模式；
/// [能力对账批次 2] var → globalThis 属性注入，不注册全局 var 条目）。
struct DictScopeExecutor {
    base: Option<Arc<dyn JsExecutor>>,
    prelude: String,
}

impl DictScopeExecutor {
    fn new(base: Option<Arc<dyn JsExecutor>>, key: &str, result: &str) -> Self {
        // [能力对账批次 2 | #702/#850] var → globalThis 属性注入（不注册全局
        // var 条目，与规则块顶层 let 声明不再冲突；读路径等价）
        let prelude = format!(
            "globalThis.key = {};\nglobalThis.word = {};\nglobalThis.result = {};\n",
            js_string_literal(key),
            js_string_literal(key),
            js_string_literal(result),
        );
        Self { base, prelude }
    }
}

impl JsExecutor for DictScopeExecutor {
    fn execute_js(&self, js_code: &str) -> Result<String, String> {
        match &self.base {
            Some(base) => base.execute_js(&format!("{}{}", self.prelude, js_code)),
            None => Err("未启用 JS 引擎（quickjs 特性未编译），@js 规则不可用".to_string()),
        }
    }
}

/// 生成 JS 字符串字面量（JSON 字符串是合法的 JS 字符串字面量，
/// 天然处理引号/反斜杠/换行转义）
fn js_string_literal(s: &str) -> String {
    serde_json::to_string(s).unwrap_or_else(|_| "''".to_string())
}

// ─── HTML → 纯文本 ──────────────────────────────────────────────

/// 块级标签（转换为换行）
static BLOCK_TAG_RE: OnceLock<Regex> = OnceLock::new();
/// 任意 HTML 标签（剥离）
static ANY_TAG_RE: OnceLock<Regex> = OnceLock::new();

/// 轻量 HTML → 纯文本转换
///
/// 原版在 WebView 中渲染规则产出的 HTML；本契约 `definitions` 为纯文本
/// 列表，故做保守转换：块级标签转换行 → 剥离剩余标签 → 解码常见实体。
/// 不追求完整 HTML 语义（非本层职责），仅保证释义可读。
fn html_to_text(html: &str) -> String {
    let block_re = BLOCK_TAG_RE.get_or_init(|| {
        Regex::new(r"(?i)<br\s*/?>|</(?:p|div|h[1-6]|li|ul|ol|tr|table|section|blockquote)>")
            .expect("块级标签正则编译失败")
    });
    let any_re = ANY_TAG_RE.get_or_init(|| Regex::new(r"<[^>]+>").expect("标签剥离正则编译失败"));

    let s = block_re.replace_all(html, "\n");
    let s = any_re.replace_all(&s, "");
    let s = decode_html_entities(&s);

    // 压缩多余空行并去除行首尾空白
    let mut out = String::with_capacity(s.len());
    let mut blank = false;
    for line in s.lines() {
        let line = line.trim();
        if line.is_empty() {
            if !blank && !out.is_empty() {
                out.push('\n');
                blank = true;
            }
        } else {
            if blank {
                out.push('\n');
            }
            if !out.is_empty() && !out.ends_with('\n') {
                out.push('\n');
            }
            out.push_str(line);
            blank = false;
        }
    }
    out
}

/// 解码常见 HTML 实体（&amp; 最后处理，避免二次解码）
fn decode_html_entities(s: &str) -> String {
    s.replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// 空结果条目
fn empty_entry(word: String) -> DictEntry {
    DictEntry {
        word,
        phonetic: String::new(),
        definitions: Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 清空 dict_rules 表（测试隔离；持 ensure_test_db 串行锁调用）
    fn clear_dict_rules() {
        with_database(|db| {
            let repo = DictRuleRepository::new(db.connection());
            repo.delete_all()
        })
        .unwrap();
    }

    /// 插入测试规则（启用）
    fn insert_rule(name: &str, url_rule: &str, show_rule: &str) -> i64 {
        with_database(|db| {
            let repo = DictRuleRepository::new(db.connection());
            repo.insert_record(&DictRule {
                id: 0,
                name: name.to_string(),
                url_rule: url_rule.to_string(),
                show_rule: show_rule.to_string(),
                is_enabled: true,
                sort_order: 100, // 避开默认 5 源的 0..4 排序区间
            })
        })
        .unwrap()
    }

    /// 规则查询路径：data: URI urlRule（免网络）+ 空 showRule 直返 body
    #[test]
    fn test_lookup_data_uri_rule() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        insert_rule(
            "本地测试",
            "data:text/plain;charset=utf-8,hello-{{key}}",
            "",
        );

        let entry = dict_lookup("  world  ").unwrap();
        assert_eq!(entry.word, "world"); // 仅 trim，不再小写
        assert!(entry.phonetic.is_empty());
        assert_eq!(entry.definitions.len(), 1);
        assert_eq!(entry.definitions[0], "【本地测试】hello-world");

        clear_dict_rules();
    }

    /// showRule CSS 选择器路径（data: URI HTML + 选择器提取）
    #[test]
    fn test_lookup_show_rule_css() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        insert_rule(
            "CSS测试",
            "data:text/html;charset=utf-8,<html><body><p id='def'>n. 测试释义</p></body></html>",
            "#def",
        );

        let entry = dict_lookup("word").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert!(entry.definitions[0].contains("n. 测试释义"));

        clear_dict_rules();
    }

    /// 失败规则跳过：不可达规则不影响其余规则的结果
    #[test]
    fn test_lookup_failed_rule_skipped() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        insert_rule("不可达", "http://127.0.0.1:1/dict?q={{key}}", "");
        insert_rule("正常", "data:text/plain;charset=utf-8,ok", "");

        let entry = dict_lookup("x").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert!(entry.definitions[0].starts_with("【正常】"));

        clear_dict_rules();
    }

    /// 无启用规则：返回空 definitions（非异常）
    #[test]
    fn test_lookup_no_enabled_rules() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        with_database(|db| {
            let repo = DictRuleRepository::new(db.connection());
            let id = repo.insert_record(&DictRule {
                id: 0,
                name: "禁用规则".into(),
                url_rule: "data:text/plain,unused".into(),
                show_rule: "".into(),
                is_enabled: false,
                sort_order: 1,
            })?;
            repo.set_enabled(id, false)
        })
        .unwrap();

        let entry = dict_lookup("anything").unwrap();
        assert!(entry.definitions.is_empty());

        clear_dict_rules();
    }

    /// 表为空时注入原版默认 5 源（对标 DefaultData.importDefaultDictRules）
    #[test]
    fn test_lookup_seeds_defaults_when_empty() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        let seeded = with_database(|db| {
            let repo = DictRuleRepository::new(db.connection());
            repo.seed_default_rules()
        })
        .unwrap();
        assert_eq!(seeded, 5);

        let names = with_database(|db| {
            let repo = DictRuleRepository::new(db.connection());
            Ok::<Vec<String>, legado_core::LegadoError>(
                repo.find_all()
                    .unwrap()
                    .into_iter()
                    .map(|r| r.name)
                    .collect(),
            )
        })
        .unwrap();
        assert_eq!(
            names,
            vec!["海词中文", "海词英文", "有道", "哔哩", "百度汉语"]
        );

        clear_dict_rules();
    }

    /// `@js:` urlRule + showRule 链路（quickjs 特性下验证 JS 作用域注入）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_lookup_js_rules() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        // urlRule 为纯 @js：返回 data: URI；showRule 为纯 @js：消费 result
        insert_rule(
            "JS测试",
            "@js:'data:text/plain;charset=utf-8,js-' + key",
            "@js:'jsdef:' + result",
        );

        let entry = dict_lookup("abc").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert_eq!(entry.definitions[0], "【JS测试】jsdef:js-abc");

        clear_dict_rules();
    }

    /// 序列化字段对齐 Dart DictEntry 模型
    #[test]
    fn test_serialization_fields() {
        let entry = DictEntry {
            word: "book".into(),
            phonetic: "".into(),
            definitions: vec!["【测试】n. 书".into()],
        };
        let json = serde_json::to_value(&entry).unwrap();
        assert!(json.get("word").is_some());
        assert!(json.get("phonetic").is_some());
        assert!(json.get("definitions").is_some());
        assert!(json["definitions"].is_array());
    }

    /// HTML → 纯文本转换
    #[test]
    fn test_html_to_text() {
        let html = "<h3>拼音</h3><br><p>释义一&nbsp;&amp;</p><script>x()</script>尾部";
        let text = html_to_text(html);
        assert!(text.contains("拼音"));
        assert!(text.contains("释义一 &"));
        assert!(!text.contains('<'));
        assert!(!text.contains("script"));
        assert!(text.contains("尾部"));
    }

    // ─── 导入解析（纯函数，无需 DB）────────────────────────────────────────

    /// 导入解析：GSON 数组（enabled/sortNumber 缺省对齐 GSON 语义）
    #[test]
    fn test_import_parse_rules_array() {
        let json = r#"[{"name":"A","urlRule":"http://a","showRule":"sa","enabled":true,"sortNumber":0},{"name":"B","urlRule":"http://b","showRule":"sb"}]"#;
        let rules = parse_import_rules(json).unwrap();
        assert_eq!(rules.len(), 2);
        assert_eq!(rules[0].name, "A");
        assert_eq!(rules[0].url_rule, "http://a");
        assert!(rules[0].is_enabled);
        // B 缺省 enabled（GSON 默认 true）与 sortNumber（默认 0）
        assert!(rules[1].is_enabled);
        assert_eq!(rules[1].sort_order, 0);
    }

    /// 导入解析：单对象（非数组）
    #[test]
    fn test_import_parse_rules_single() {
        let json = r#"{"name":"X","urlRule":"http://x","showRule":"sx"}"#;
        let rules = parse_import_rules(json).unwrap();
        assert_eq!(rules.len(), 1);
        assert_eq!(rules[0].name, "X");
        assert!(rules[0].is_enabled);
    }

    /// 导入解析：错误与过滤（空/非法 JSON、空 name 过滤）
    #[test]
    fn test_import_parse_rules_errors_and_filter() {
        assert!(parse_import_rules("").is_err());
        assert!(parse_import_rules("   ").is_err());
        assert!(parse_import_rules("not json").is_err());
        assert!(parse_import_rules(r#"[{"name":"A" broken"#).is_err());
        // 空 name 条目被过滤，其余保留
        let rules = parse_import_rules(r#"[{"name":"","urlRule":"x"},{"name":"B","urlRule":"y"}]"#)
            .unwrap();
        assert_eq!(rules.len(), 1);
        assert_eq!(rules[0].name, "B");
    }

    /// 取体请求头组装（批 2 残差接线）：None/false → 不补且空 headers 维持
    /// `None` 形态；Some(true) → 补标记；规则 headers 保留、同名键只补不覆盖。
    #[test]
    fn test_compose_fetch_headers_cookie_jar_gate() {
        let plain = AnalyzeUrl::parse("http://example.com/x", &HashMap::new(), 1).unwrap();
        assert!(compose_fetch_headers(&plain, None).is_none());
        assert!(compose_fetch_headers(&plain, Some(false)).is_none());

        let headers = compose_fetch_headers(&plain, Some(true)).expect("Some(true) 应产出标记头");
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("1")
        );

        // 规则 headers 保留 + 标记追加
        let with_rule = AnalyzeUrl::parse(
            r#"http://example.com/x,{"headers":{"X-Test":"1"}}"#,
            &HashMap::new(),
            1,
        )
        .unwrap();
        let headers = compose_fetch_headers(&with_rule, None).unwrap();
        assert_eq!(headers.get("X-Test").map(String::as_str), Some("1"));
        let headers = compose_fetch_headers(&with_rule, Some(true)).unwrap();
        assert_eq!(headers.get("X-Test").map(String::as_str), Some("1"));
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("1")
        );

        // 同名键只补不覆盖（跟随上游同名机制）
        let same_name = AnalyzeUrl::parse(
            r#"http://example.com/x,{"headers":{"CookieJar":"rule"}}"#,
            &HashMap::new(),
            1,
        )
        .unwrap();
        let headers = compose_fetch_headers(&same_name, Some(true)).unwrap();
        assert_eq!(
            headers
                .get(legado_net::COOKIE_JAR_HEADER)
                .map(String::as_str),
            Some("rule")
        );
    }

    // ─── 步骤 5 第二轮：地址选项消费（webView/webJs/webViewDelayTime/bodyJs/
    //     dnsIp/proxy；分支次序与搜索路径一致：data URI 与 type 优先于 webView）───

    /// WebView 通道测试串行锁（全局单例通道；与 search.rs `SEARCH_WEBVIEW_TEST_LOCK`
    /// 同语义，隔离订阅者状态）
    static DICT_WEBVIEW_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    /// 清理 WebView 通道订阅者（与 search.rs `drain_search_webview_subscribers`
    /// 同语义：广播一次哑请求促使已断开 Sender 被剔除，再取消）
    fn drain_dict_webview_subscribers() {
        let mgr = legado_core::webview_channel::webview_manager();
        let handle = mgr.request(legado_core::webview_channel::WebViewRequest {
            key: String::new(),
            action: "webView".into(),
            html: String::new(),
            url: "https://drain.test/".into(),
            js: String::new(),
            source_regex: String::new(),
            override_url_regex: String::new(),
            cache_first: false,
            delay_time: 0,
            is_rule: false,
            result: String::new(),
            source_key: String::new(),
            cookie: String::new(),
            created_at_ms: 0,
        });
        let key = handle.key().to_string();
        mgr.cancel(&key);
    }

    /// 回环探针服务器：记录每个请求头全文（含请求行；Content-Length 请求体
    /// 读尽后丢弃），按指定状态码回固定正文。返回（端口，记录的头）。
    fn spawn_dict_server(
        status: u16,
        body: &'static str,
    ) -> (u16, Arc<std::sync::Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    match stream.read(&mut byte) {
                        Ok(1) => head.push(byte[0]),
                        _ => break,
                    }
                    if head.len() > 16 * 1024 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head).to_string();
                let content_len = head_str
                    .lines()
                    .find_map(|line| {
                        let (k, v) = line.split_once(':')?;
                        if k.eq_ignore_ascii_case("content-length") {
                            v.trim().parse::<usize>().ok()
                        } else {
                            None
                        }
                    })
                    .unwrap_or(0);
                if content_len > 0 {
                    let mut body_buf = vec![0u8; content_len];
                    let _ = stream.read_exact(&mut body_buf);
                }
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(head_str);
                }
                let reason = if (200..300).contains(&status) {
                    "OK"
                } else {
                    "Error"
                };
                let resp = format!(
                    "HTTP/1.1 {status} {reason}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// webView 有订阅者：字典规则经 WebView 回流通道取体（回环服务器零请求、
    /// 通道事件字段正确、bodyJs 不作用于 webView 分支）
    #[test]
    fn test_dict_webview_rule_uses_channel_with_subscriber() {
        let _lock = DICT_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_dict_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        // 回环服务器：webView GET 分支不得对其发起任何普通 HTTP 请求
        let (port, seen) = spawn_dict_server(200, "plain-body");
        insert_rule(
            "WebView字典",
            &(format!(r#"http://127.0.0.1:{port}/dict?q=word,"#)
                + r#"{"webView":true,"webJs":"document.title","webViewDelayTime":1200,"bodyJs":"result.replace('old','new')"}"#),
            "",
        );
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        // 事件通道为全局共享广播：按本测试目标 URL 过滤、丢弃并行测试的无关事件
        let expected_url = format!("http://127.0.0.1:{port}/dict?q=word");
        let url_filter = expected_url.clone();
        let receiver = std::thread::spawn(move || {
            let evt = loop {
                let e = rx
                    .recv_timeout(Duration::from_secs(5))
                    .expect("应收到 webView 事件");
                if e.url == url_filter {
                    break e;
                }
            };
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "old-definition",
                "",
                false,
            );
            (evt, hit)
        });

        let entry = dict_lookup("word").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert_eq!(
            entry.definitions[0], "【WebView字典】old-definition",
            "WebView 回传正文应直达释义；bodyJs 不得作用于 webView 分支"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "webView 分支不得发普通 HTTP 请求（不静默回退）"
        );

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit, "submit 应命中进行中请求");
        assert_eq!(evt.url, expected_url);
        assert_eq!(evt.js, "document.title", "webJs 应进事件 js 字段");
        assert_eq!(evt.delay_time, 1200, "webViewDelayTime 应进 delay_time");

        drain_dict_webview_subscribers();
        clear_dict_rules();
    }

    /// webView 无订阅者：明确错误（文案说明 webView 要求与失败原因）、不回退
    /// 普通 HTTP；`dict_lookup` 层逐规则 catch 跳过（其余规则不受影响）
    #[test]
    fn test_dict_webview_rule_without_subscriber_errors_and_skips() {
        let _lock = DICT_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_dict_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        let (port, seen) = spawn_dict_server(200, "plain-body");
        let url_rule = format!(r#"http://127.0.0.1:{port}/dict?q=word,{{"webView":true}}"#);

        // 直调单规则：错误文案明确（用户裁决 2026-12-26：不静默回退）
        let rule = DictRule {
            id: 0,
            name: "无订阅者字典".to_string(),
            url_rule: url_rule.clone(),
            show_rule: String::new(),
            is_enabled: true,
            sort_order: 100,
        };
        let err = search_dict_rule(&rule, "word").unwrap_err();
        assert!(
            err.contains("webView=true") && err.contains("无 WebView 通道订阅者"),
            "错误文案应说明 webView 选项要求与失败原因: {err}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "不得静默回退普通 HTTP（回环服务器零请求）"
        );

        // dict_lookup 层：该规则失败仅记日志跳过，正常规则不受影响
        insert_rule("无订阅者字典", &url_rule, "");
        insert_rule("正常", "data:text/plain;charset=utf-8,ok", "");
        let entry = dict_lookup("word").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert!(entry.definitions[0].starts_with("【正常】"));

        drain_dict_webview_subscribers();
        clear_dict_rules();
    }

    /// data URI 与 `type` 选项优先于 webView（分支次序对齐 fetch_page/搜索
    /// 路径）：两者都不得进 WebView 通道（无订阅者即证明未走通道）
    #[test]
    fn test_dict_type_and_data_uri_take_priority_over_webview() {
        let _lock = DICT_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_dict_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        let (port, seen) = spawn_dict_server(200, "type-priority-ok");
        // type 选项优先于 webView（字典普通分支不做 hex 编码——登记口径，
        // 解码后原样返回文本）；若 webView 优先则无订阅者会报错
        insert_rule(
            "type优先",
            &format!(r#"http://127.0.0.1:{port}/x,{{"type":"hex","webView":true}}"#),
            "",
        );
        // data URI 优先于 webView（base64 形态携带选项，书山 bookUrl 同形态；
        // "aGVsbG8=" = "hello"）
        insert_rule(
            "dataURI优先",
            r#"data:text/plain;base64,aGVsbG8=,{"webView":true}"#,
            "",
        );

        let entry = dict_lookup("word").unwrap();
        // 两条规则均经普通分支/data URI 分支成功（无需 WebView 订阅者）；
        // 同 sort_order 下顺序不定，按内容断言
        assert_eq!(
            entry.definitions.len(),
            2,
            "两规则都应成功（data URI 与 type 优先于 webView）"
        );
        let type_def = entry
            .definitions
            .iter()
            .find(|d| d.starts_with("【type优先】"))
            .expect("type 优先规则应有释义");
        assert!(
            type_def.contains("type-priority-ok"),
            "type 优先应走普通分支解码返回文本: {type_def}"
        );
        let data_def = entry
            .definitions
            .iter()
            .find(|d| d.starts_with("【dataURI优先】"))
            .expect("data URI 优先规则应有释义");
        assert!(
            data_def.contains("hello"),
            "data URI 应本地解码: {data_def}"
        );
        assert!(
            !seen.lock().unwrap().is_empty(),
            "type 优先规则应到达回环服务器（普通分支）"
        );

        drain_dict_webview_subscribers();
        clear_dict_rules();
    }

    /// dnsIp：不可解析主机名经自定义解析直连指定 IP（Host 仍为原域名）
    #[test]
    fn test_dict_dns_ip_option_consumed() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        let (port, seen) = spawn_dict_server(200, "dnsip-dict-ok");
        insert_rule(
            "dnsIp字典",
            &format!(r#"http://dictip-probe.invalid:{port}/x,{{"dnsIp":"127.0.0.1"}}"#),
            "",
        );

        let entry = dict_lookup("word").unwrap();
        assert_eq!(
            entry.definitions.len(),
            1,
            "dnsIp 自定义解析应直连 127.0.0.1"
        );
        assert!(entry.definitions[0].contains("dnsip-dict-ok"));
        let head = seen
            .lock()
            .unwrap()
            .first()
            .expect("回环服务器应收到请求")
            .clone();
        assert!(
            head.to_ascii_lowercase()
                .contains(&format!("host: dictip-probe.invalid:{port}")),
            "Host 头应保持原域名: {head}"
        );

        clear_dict_rules();
    }

    /// proxy（URL 选项）：请求经指定代理发出（目标 `.invalid` 直连必失败）；
    /// `proxy` 伪头不出网
    #[test]
    fn test_dict_proxy_option_consumed() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        let (proxy_port, heads) = spawn_dict_server(200, "proxy-dict-ok");
        let proxy_url = format!("http://127.0.0.1:{proxy_port}");
        insert_rule(
            "proxy字典",
            &format!(r#"http://proxy-target.invalid/d,{{"proxy":"{proxy_url}"}}"#),
            "",
        );

        let entry = dict_lookup("word").unwrap();
        assert_eq!(entry.definitions.len(), 1, "应经回环代理取回");
        assert!(entry.definitions[0].contains("proxy-dict-ok"));
        let head = heads
            .lock()
            .unwrap()
            .first()
            .expect("代理应收到 1 次请求")
            .clone();
        let request_line = head.lines().next().unwrap_or_default();
        assert!(
            request_line.starts_with("GET http://proxy-target.invalid/d"),
            "请求应经代理（绝对形式请求行）: {request_line}"
        );
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "proxy 配置键不得作为 HTTP 头发送: {head}"
        );

        clear_dict_rules();
    }

    /// bodyJs：普通分支响应解码后执行（字典无书源上下文 → 缺省执行器口径，
    /// `key`/`result` 绑定可用）
    #[cfg(feature = "quickjs")]
    #[test]
    fn test_dict_body_js_option_consumed() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        let (port, _seen) = spawn_dict_server(200, "old-def");
        insert_rule(
            "bodyJs字典",
            &format!(
                r#"http://127.0.0.1:{port}/x?q={{key}},{{"bodyJs":"result.replace('old','new') + '|' + key"}}"#
            ),
            "",
        );

        let entry = dict_lookup("word").unwrap();
        assert_eq!(entry.definitions.len(), 1);
        assert_eq!(
            entry.definitions[0], "【bodyJs字典】new-def|word",
            "bodyJs 应替换响应正文且 key 绑定可用"
        );

        clear_dict_rules();
    }

    /// 无地址选项规则回归：普通分支行为不变（2xx 返回 body；非 2xx 报
    /// `HTTP {status}` → 规则跳过，既有口径不动）
    #[test]
    fn test_dict_plain_rule_behavior_unchanged() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        let (port, seen) = spawn_dict_server(200, "plain-ok");
        let (port404, _seen404) = spawn_dict_server(404, "not-found");
        insert_rule("plain字典", &format!("http://127.0.0.1:{port}/x"), "");
        insert_rule("404字典", &format!("http://127.0.0.1:{port404}/x"), "");

        let entry = dict_lookup("word").unwrap();
        assert_eq!(
            entry.definitions.len(),
            1,
            "非 2xx 规则应跳过（既有 HTTP 状态码报错口径不变）"
        );
        assert_eq!(entry.definitions[0], "【plain字典】plain-ok");
        assert!(!seen.lock().unwrap().is_empty(), "普通规则应照常到达服务器");

        clear_dict_rules();
    }

    // ─── CRUD 全流程（经 API 层，DB 隔离）────────────────────────────────

    /// add → list → update → set_enabled → reorder → delete 全链路
    #[test]
    fn test_dict_rule_crud_flow() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        // add（enabled=1, sortNumber=0）
        let id = dict_rule_add("自定义源", "http://x.com/{{key}}", "json.data").unwrap();
        assert!(id > 0);

        // list（表非空，不再 seed 默认 5 源）
        let list = dict_rule_list().unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].name, "自定义源");
        assert_eq!(list[0].sort_number, 0);

        // update（改 name/urlRule/showRule）
        assert!(dict_rule_update(id, "自定义源2", "http://y.com/{{key}}", "xpath://x").unwrap());
        let list = dict_rule_list().unwrap();
        assert_eq!(list[0].name, "自定义源2");
        assert_eq!(list[0].url_rule, "http://y.com/{{key}}");

        // set_enabled（禁用）
        assert!(dict_rule_set_enabled(id, false).unwrap());
        let list = dict_rule_list().unwrap();
        assert!(!list[0].enabled);

        // reorder（多规则重编号）
        let id2 = dict_rule_add("源B", "http://b.com", "").unwrap();
        let id3 = dict_rule_add("源C", "http://c.com", "").unwrap();
        // 新顺序：[id3, id, id2]
        let count = dict_rule_reorder(&format!("[{id3},{id},{id2}]")).unwrap();
        assert_eq!(count, 3);
        let list = dict_rule_list().unwrap();
        assert_eq!(list.len(), 3);
        // ORDER BY sortNumber,id → id3(0), id(1), id2(2)
        assert_eq!(list[0].id, id3);
        assert_eq!(list[0].sort_number, 0);
        assert_eq!(list[1].id, id);
        assert_eq!(list[1].sort_number, 1);
        assert_eq!(list[2].id, id2);
        assert_eq!(list[2].sort_number, 2);

        // delete
        assert!(dict_rule_delete(id).unwrap());
        assert!(!dict_rule_delete(999_999).unwrap()); // 不存在 → false
        let list = dict_rule_list().unwrap();
        assert_eq!(list.len(), 2);
        assert!(!list.iter().any(|r| r.id == id));

        clear_dict_rules();
    }

    /// 导入 REPLACE by name：异名插入、同名覆盖（保留 id、条数稳定）
    #[test]
    fn test_dict_rule_import_upsert_by_name() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();

        // 首次导入：数组两条（新名插入）
        let json1 = r#"[{"name":"导入源A","urlRule":"http://a","showRule":"sa"},{"name":"导入源B","urlRule":"http://b","showRule":"sb"}]"#;
        assert_eq!(dict_rule_import(json1, "text").unwrap(), 2);
        let list = dict_rule_list().unwrap();
        let id_a = list.iter().find(|r| r.name == "导入源A").unwrap().id;

        // 二次导入：A 同名覆盖（urlRule 变化，id 保留），B 同名覆盖，加一条新名
        let json2 = r#"[{"name":"导入源A","urlRule":"http://a2","showRule":"sa2"},{"name":"导入源B","urlRule":"http://b2","showRule":"sb2"},{"name":"导入源C","urlRule":"http://c","showRule":"sc"}]"#;
        assert_eq!(dict_rule_import(json2, "text").unwrap(), 3);
        let list = dict_rule_list().unwrap();
        assert_eq!(list.len(), 3);
        let a = list.iter().find(|r| r.name == "导入源A").unwrap();
        assert_eq!(a.id, id_a, "REPLACE by name 应保留原 id");
        assert_eq!(a.url_rule, "http://a2", "同名应覆盖 urlRule");

        // 单对象导入
        assert_eq!(
            dict_rule_import(
                r#"{"name":"导入源D","urlRule":"http://d","showRule":"sd"}"#,
                "text"
            )
            .unwrap(),
            1
        );
        assert_eq!(dict_rule_list().unwrap().len(), 4);

        // 导入失败 → 明确错误（非法 JSON）
        assert!(dict_rule_import("not json", "text").is_err());

        clear_dict_rules();
    }

    /// reorder 非法 JSON → 明确错误
    #[test]
    fn test_dict_rule_reorder_bad_json() {
        let _db_guard = crate::db_state::ensure_test_db();
        clear_dict_rules();
        assert!(dict_rule_reorder("not a json array").is_err());
        assert!(dict_rule_reorder(r#"{"a":1}"#).is_err());
        clear_dict_rules();
    }
}
