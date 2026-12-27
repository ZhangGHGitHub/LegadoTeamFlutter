//! 书源有效性检查处理器
//!
//! 提供以下端点：
//! - POST /api/sources/check       — 检查单个书源有效性
//! - POST /api/sources/check-batch — 批量检查书源（并行）
//!
//! 令牌面（审查批 P2）：两条均以「方法 + 路径」形式登记在
//! `legacy::source_write_api::PROTECTED_SOURCE_WRITE_ROUTES`，生产入口
//! （`server::attach_source_write_token_guard`）在 body 提取前校验
//! `x-legado-token`。请求体可携带任意 `BookSource`，`searchUrl` 会被直接
//! 出站请求；`check-batch` 并发上限 20。
//!
//! 已登记的残余（本批未改，避免范围膨胀）：`searchUrl`/`bookSourceUrl`
//! **没有**内网/保留地址校验，也不限制重定向跳数目标——持有令牌的调用方
//! 仍可把设备当作 SSRF 探针。后续批次建议复用
//! `handlers::source_update::{validate_repo_url, is_disallowed_ip}` 的字面量
//! 校验（含逐跳重定向）并补 DNS 解析级校验。
//!
//! # 批2 T2-7：校验实现统一到完整规则链
//!
//! 切换前本模块与 MCP `check_sources` 使用简化链
//! （`legado_net::source_checker::SourceChecker`：searchUrl 字符串替换 +
//! GET + 取首个 href，searchUrl 有响应即判搜索通过），与主流程
//! （legacy 检验会话 `legacy::source_check_api` / FFI `checkSource`）所用的
//! 完整规则链（[`legado_fetcher::source_check::run_source_check`]，
//! 搜索→详情→目录→正文四步 + 规则级失效分组 + 发现链 + 域名探测）并存，
//! 同一书源经不同入口校验结论可能不同（审核 SUG-13，
//! `docs/RESEARCH_T2_BATCH1_FIELDS_AND_APIS_20261227.md` 项 7）。
//! 现三条入口统一走完整链，校验配置同源
//! （[`load_check_config`]：caches `config:check*` 键，缺键取原版默认值）。
//!
//! **响应 schema 不变**（`CheckResult` 键集与 `CheckBatchResponse` 包装
//! 保持原样），但以下字段含义随实现切换而变化：
//! - `search_ok`/`toc_ok`/`content_ok`：从简化链三步口径变为完整链的步骤
//!   状态（含「搜索失效/目录失效/正文失效」等规则级判定）；
//! - `search_error`/`toc_error`/`content_error`：完整链的步骤错误消息；
//!   若整体校验存在硬失败（`failure`）或失效分组而三个步骤错误均未落值
//!   （如 `checkDomain=true` 时的「域名失效」早退），失败消息写入
//!   `search_error`，避免响应呈现「各步全过」的假象；
//! - `captcha`/`redirect`：简化链的验证码识别与重定向详情检测随切换移除，
//!   恒为 `null`（字段保留以兼容 schema）；
//! - `total_time_ms`：完整链校验的真实耗时（整源超时预算取
//!   `config:checkSourceTimeout`，默认 180s，较简化链明显变长）；
//! - `cancelled`：本入口无取消通道，恒为 `false`（完整链的取消语义仅
//!   legacy 检验会话使用）。
//!
//! 请求级 `keyword` 语义微调：切换前 `keyword` 缺省回落「我的」、**不 trim**；
//! 现在非空白 `keyword` 经 trim 后覆盖默认值（与 legacy 会话
//! `startBookSourceCheck` 的 `takeIf { isNotEmpty }` 口径一致）。

use std::sync::Arc;
use std::time::Instant;

use axum::extract::State;
use axum::Json;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::task;

use crate::error::ApiError;
use crate::handlers::web_book::server_deps;
use crate::legacy::source_check_api::{load_check_config, CheckConfig};
use crate::state::AppState;
use legado_core::models::BookSource;
use legado_fetcher::source_check::{run_source_check, SourceCheckConfig, SourceCheckOutcome};
use legado_net::source_checker::CheckResult;

/// 单个书源检查请求
#[derive(Debug, Deserialize)]
pub struct CheckSourceRequest {
    /// 完整书源对象
    pub source: BookSource,
    /// 可选搜索关键词
    pub keyword: Option<String>,
}

/// 批量检查请求
#[derive(Debug, Deserialize)]
pub struct CheckBatchRequest {
    /// 书源列表
    pub sources: Vec<BookSource>,
    /// 可选搜索关键词
    pub keyword: Option<String>,
    /// 最大并发数（默认 5）
    pub concurrency: Option<usize>,
}

/// 批量检查响应
#[derive(Debug, Serialize)]
pub struct CheckBatchResponse {
    pub results: Vec<CheckResult>,
    pub total: usize,
    pub passed: usize,
    pub failed: usize,
}

/// 应用请求级关键词覆盖（非空白 trim 后生效，否则保留配置默认「我的」）
pub(crate) fn apply_keyword(config: &mut CheckConfig, keyword: Option<&str>) {
    if let Some(keyword) = keyword.map(str::trim).filter(|k| !k.is_empty()) {
        config.keyword = keyword.to_string();
    }
}

/// 主流程 [`CheckConfig`] → fetcher 完整链 [`SourceCheckConfig`]
///
/// 与 `legacy::source_check_api::check_source` 的映射逐字段一致
/// （单一映射口径，MCP `check_sources` 复用本函数）。
pub(crate) fn to_source_check_config(config: &CheckConfig) -> SourceCheckConfig {
    SourceCheckConfig {
        keyword: config.keyword.clone(),
        timeout_ms: config.timeout_ms,
        check_domain: config.check_domain,
        check_search: config.check_search,
        check_discovery: config.check_discovery,
        check_info: config.check_info,
        check_category: config.check_category,
        check_content: config.check_content,
        w_source_comment: config.w_source_comment,
    }
}

/// [`SourceCheckOutcome`] → 响应 [`CheckResult`]（schema 不变，含义映射见
/// 模块文档「响应 schema」节）
pub(crate) fn outcome_to_check_result(
    source_url: &str,
    outcome: &SourceCheckOutcome,
    total_time_ms: i64,
) -> CheckResult {
    let mut search_error = outcome.search_error.clone();
    let toc_error = outcome.toc_error.clone();
    let content_error = outcome.content_error.clone();
    // 硬失败/失效分组存在但三个步骤错误均未落值（如 checkDomain 的
    // 「域名失效」早退、发现链早退）：把失败消息放入 search_error，
    // 避免响应呈现「各步全过、整体失败」的矛盾形态
    if search_error.is_none() && toc_error.is_none() && content_error.is_none() {
        if let Some(failure) = outcome.failure.as_ref() {
            search_error = Some(failure.clone());
        } else if !outcome.invalid_groups.is_empty() {
            search_error = Some(outcome.invalid_group_text());
        }
    }
    CheckResult {
        source_url: source_url.to_string(),
        search_ok: outcome.search_ok,
        toc_ok: outcome.toc_ok,
        content_ok: outcome.content_ok,
        search_error,
        toc_error,
        content_error,
        total_time_ms,
        // 简化链的验证码检测/重定向详情检测已随切换移除（模块文档登记）
        captcha: None,
        redirect: None,
        cancelled: outcome.cancelled,
    }
}

/// 汇总校验失败消息（MCP `check_sources` 文本行用）：硬失败消息与失效
/// 分组在前，步骤错误在后（去重、过滤空串与 `skipped` 占位）
pub(crate) fn collect_outcome_errors(outcome: &SourceCheckOutcome) -> Vec<String> {
    let mut errors: Vec<String> = Vec::new();
    if let Some(failure) = outcome.failure.as_deref().filter(|f| !f.is_empty()) {
        errors.push(failure.to_string());
    }
    for group in &outcome.invalid_groups {
        if !errors.contains(group) {
            errors.push(group.clone());
        }
    }
    for error in [
        outcome.search_error.as_deref(),
        outcome.toc_error.as_deref(),
        outcome.content_error.as_deref(),
    ]
    .into_iter()
    .flatten()
    {
        if !error.is_empty() && error != "skipped" && !errors.contains(&error.to_string()) {
            errors.push(error.to_string());
        }
    }
    errors
}

/// 依赖初始化失败等前置错误的全失败结果（对齐旧实现 create_checker 失败
/// 兜底形态：search_error 记原因、后两步 `skipped`）
fn failed_result(source_url: &str, error: &str) -> CheckResult {
    CheckResult {
        source_url: source_url.to_string(),
        search_ok: false,
        toc_ok: false,
        content_ok: false,
        search_error: Some(error.to_string()),
        toc_error: Some("skipped".to_string()),
        content_error: Some("skipped".to_string()),
        total_time_ms: 0,
        captcha: None,
        redirect: None,
        cancelled: false,
    }
}

/// POST /api/sources/check — 检查单个书源有效性
pub async fn check_source(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CheckSourceRequest>,
) -> Result<Json<Value>, ApiError> {
    let mut config = load_check_config(&state).await;
    apply_keyword(&mut config, req.keyword.as_deref());
    let deps = server_deps(&state)?;
    let check_config = to_source_check_config(&config);

    let started = Instant::now();
    // 完整链的网络/解析异常一律收敛进结果（不向上抛错），与主流程一致
    let outcome = run_source_check(&deps, &req.source, &check_config, None).await;
    let elapsed_ms = started.elapsed().as_millis() as i64;

    Ok(Json(json!(outcome_to_check_result(
        &req.source.book_source_url,
        &outcome,
        elapsed_ms,
    ))))
}

/// POST /api/sources/check-batch — 批量检查书源（并行）
///
/// 并发模型保持切换前不变：请求级 `concurrency`（缺省 5，夹逼 1~20）信号量；
/// 逐源独立 `FetcherDeps`（连接池 + Cookie 持久化按源隔离，理由见切换前
/// P3-7 注释——共享客户端会让书源 A 的会话 Cookie 串到同域的书源 B）。
pub async fn check_batch(
    State(state): State<Arc<AppState>>,
    Json(req): Json<CheckBatchRequest>,
) -> Result<Json<Value>, ApiError> {
    let mut config = load_check_config(&state).await;
    apply_keyword(&mut config, req.keyword.as_deref());
    let concurrency = req.concurrency.unwrap_or(5).clamp(1, 20);
    let check_config = to_source_check_config(&config);

    // 使用信号量控制并发
    let semaphore = Arc::new(tokio::sync::Semaphore::new(concurrency));
    let mut handles = Vec::with_capacity(req.sources.len());
    // 任务启动前记录书源地址（与 handles 同序）：任务 panic 时兜底结果
    // 仍能写明是哪一个书源（审查可选项）
    let mut source_urls = Vec::with_capacity(req.sources.len());

    for source in req.sources {
        source_urls.push(source.book_source_url.clone());
        let sem = Arc::clone(&semaphore);
        let batch_state = Arc::clone(&state);
        let check_config = check_config.clone();
        let handle = task::spawn(async move {
            let _permit = sem.acquire().await;
            let deps = match server_deps(&batch_state) {
                Ok(deps) => deps,
                Err(e) => {
                    return failed_result(
                        &source.book_source_url,
                        &format!("failed to create checker: {e}"),
                    )
                }
            };
            let started = Instant::now();
            let outcome = run_source_check(&deps, &source, &check_config, None).await;
            let elapsed_ms = started.elapsed().as_millis() as i64;
            outcome_to_check_result(&source.book_source_url, &outcome, elapsed_ms)
        });
        handles.push(handle);
    }

    let mut results = Vec::with_capacity(handles.len());
    for (idx, handle) in handles.into_iter().enumerate() {
        match handle.await {
            Ok(result) => results.push(result),
            Err(e) => {
                results.push(failed_result(
                    &source_urls[idx],
                    &format!("task panicked: {e}"),
                ));
            }
        }
    }

    let total = results.len();
    let passed = results.iter().filter(|r| r.all_ok()).count();
    let failed = total - passed;

    let resp = CheckBatchResponse {
        results,
        total,
        passed,
        failed,
    };

    Ok(Json(json!(resp)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Method, Request, StatusCode};
    use legado_core::models::rule::SearchRule;
    use tokio::sync::Mutex;
    use tower::ServiceExt;

    use crate::routes::create_router;
    use crate::state::AppState;

    fn make_test_state() -> Arc<AppState> {
        let db = legado_db::init_in_memory_database().unwrap();
        Arc::new(AppState {
            db: Mutex::new(db),
            search_cancelled: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            download_manager: tokio::sync::Mutex::new(
                legado_core::download_manager::DownloadManager::new(3),
            ),
            injected_paths: Default::default(),
            legacy_review: Default::default(),
            source_check: Default::default(),
        })
    }

    /// 启动返回固定 HTML 的回环 mock 源站（与 fetcher
    /// `tests/source_check_rules.rs` 同形态：任意路径同响应）
    async fn start_mock_site(body: String) -> String {
        use axum::routing::get;
        use axum::Router;

        let app = Router::new().fallback(get(
            move || async move { axum::response::Html(body.clone()) },
        ));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            let _ = axum::serve(listener, app).await;
        });
        format!("http://{addr}")
    }

    /// 只校验搜索步骤的配置（隔离搜索断言，避免依赖详情/目录/正文 mock）
    async fn seed_search_only_config(state: &Arc<AppState>) {
        use legado_db::repository::cache_repository::CacheRepository;
        let db = state.db.lock().await;
        let cache = CacheRepository::new(db.connection());
        for (key, value) in [
            ("config:checkSearch", "true"),
            ("config:checkDiscovery", "false"),
            ("config:checkInfo", "false"),
            ("config:checkCategory", "false"),
            ("config:checkContent", "false"),
            ("config:checkDomain", "false"),
            ("config:checkSourceTimeout", "10000"),
        ] {
            cache.put(key, value, 0).unwrap();
        }
    }

    /// 规则命中的搜索源（bookList 选择器 + 首条字段规则）
    fn mock_source(base: &str) -> BookSource {
        let mut source = BookSource {
            book_source_url: "https://mock.example.com".to_string(),
            book_source_name: "T2-7 mock 源".to_string(),
            search_url: Some(format!("{base}/search?q={{key}}")),
            ..BookSource::default()
        };
        source.rule_search = Some(SearchRule {
            book_list: Some("@css:.book".to_string()),
            name: Some("@css:.name@text".to_string()),
            author: Some("@css:.author@text".to_string()),
            book_url: Some("@css:.name@href".to_string()),
            ..Default::default()
        });
        source
    }

    async fn post_check(app: &axum::Router, uri: &str, body: &str) -> (StatusCode, Value) {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::POST)
                    .uri(uri)
                    .header("Content-Type", "application/json")
                    .body(Body::from(body.to_string()))
                    .unwrap(),
            )
            .await
            .unwrap();
        let status = resp.status();
        let bytes = axum::body::to_bytes(resp.into_body(), 4 * 1024 * 1024)
            .await
            .unwrap();
        let value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
        (status, value)
    }

    const SEARCH_HTML: &str = r#"<html><body>
<div class="book"><a class="name" href="/book/1">测试书</a><span class="author">作者甲</span></div>
</body></html>"#;

    /// 校验成功：规则命中 → 搜索步骤通过、响应 schema 完整
    #[tokio::test]
    async fn test_check_source_passes_with_valid_rules() {
        let base = start_mock_site(SEARCH_HTML.to_string()).await;
        let state = make_test_state();
        seed_search_only_config(&state).await;
        let app = create_router(Arc::clone(&state));

        let source = mock_source(&base);
        let body = serde_json::to_string(&json!({ "source": source })).unwrap();
        let (status, value) = post_check(&app, "/api/sources/check", &body).await;

        assert_eq!(status, StatusCode::OK);
        assert_eq!(value["source_url"], "https://mock.example.com");
        assert_eq!(value["search_ok"], true, "实际响应: {value}");
        // schema 键集保持切换前不变
        for key in [
            "source_url",
            "search_ok",
            "toc_ok",
            "content_ok",
            "search_error",
            "toc_error",
            "content_error",
            "total_time_ms",
            "captcha",
            "redirect",
            "cancelled",
        ] {
            assert!(value.get(key).is_some(), "响应缺少键 {key}: {value}");
        }
        // 简化链特有检测已移除：恒 null
        assert!(value["captcha"].is_null());
        assert!(value["redirect"].is_null());
        assert!(value["total_time_ms"].as_i64().is_some());
    }

    /// 校验失败（假阳回归）：searchUrl 有响应但 bookList 规则不命中 →
    /// 完整链判「搜索失效」（旧简化链会因「有 href」误判通过）
    #[tokio::test]
    async fn test_check_source_fails_when_rules_do_not_match() {
        let base = start_mock_site(
            r#"<html><body><p>no results</p><a href="/book/1">looks like a book</a></body></html>"#
                .to_string(),
        )
        .await;
        let state = make_test_state();
        seed_search_only_config(&state).await;
        let app = create_router(Arc::clone(&state));

        let mut source = mock_source(&base);
        source.rule_search = Some(SearchRule {
            book_list: Some("@css:.missing".to_string()),
            ..Default::default()
        });
        let body = serde_json::to_string(&json!({ "source": source })).unwrap();
        let (status, value) = post_check(&app, "/api/sources/check", &body).await;

        assert_eq!(status, StatusCode::OK);
        assert_eq!(value["search_ok"], false, "实际响应: {value}");
        assert!(
            value["search_error"]
                .as_str()
                .is_some_and(|e| e.contains("搜索失效")),
            "应携带「搜索失效」错误消息，实际: {value}"
        );
    }

    /// 无效书源（无搜索规则，最接近「书源不可校验」形态）：
    /// `search_error` 记录「搜索链接规则为空」，不崩溃、不 5xx
    #[tokio::test]
    async fn test_check_source_invalid_source_records_message() {
        let state = make_test_state();
        seed_search_only_config(&state).await;
        let app = create_router(Arc::clone(&state));

        let source = BookSource {
            book_source_url: "https://empty.example.com".to_string(),
            book_source_name: "空规则源".to_string(),
            ..BookSource::default()
        };
        let body = serde_json::to_string(&json!({ "source": source })).unwrap();
        let (status, value) = post_check(&app, "/api/sources/check", &body).await;

        assert_eq!(status, StatusCode::OK);
        assert_eq!(value["search_ok"], false);
        assert_eq!(value["search_error"], "搜索链接规则为空");
    }

    /// 批量检查：好源 + 坏源 → total/passed/failed 统计与逐源结果
    #[tokio::test]
    async fn test_check_batch_mixed_sources() {
        let base = start_mock_site(SEARCH_HTML.to_string()).await;
        let state = make_test_state();
        seed_search_only_config(&state).await;
        let app = create_router(Arc::clone(&state));

        let mut bad = mock_source(&base);
        bad.book_source_url = "https://bad.example.com".to_string();
        bad.rule_search = Some(SearchRule {
            book_list: Some("@css:.missing".to_string()),
            ..Default::default()
        });
        let body = serde_json::to_string(&json!({
            "sources": [mock_source(&base), bad],
            "concurrency": 2,
        }))
        .unwrap();
        let (status, value) = post_check(&app, "/api/sources/check-batch", &body).await;

        assert_eq!(status, StatusCode::OK);
        assert_eq!(value["total"], 2);
        assert_eq!(value["passed"], 1, "实际响应: {value}");
        assert_eq!(value["failed"], 1);
        let results = value["results"].as_array().unwrap();
        assert_eq!(results.len(), 2);
        assert!(results.iter().any(|r| r["search_ok"] == true));
        assert!(results.iter().any(|r| r["search_ok"] == false));
    }

    /// 空批量：零源 → total/passed/failed 均为 0
    #[tokio::test]
    async fn test_check_batch_empty_sources() {
        let state = make_test_state();
        let app = create_router(Arc::clone(&state));
        let body = serde_json::to_string(&json!({ "sources": [] })).unwrap();
        let (status, value) = post_check(&app, "/api/sources/check-batch", &body).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(value["total"], 0);
        assert_eq!(value["passed"], 0);
        assert_eq!(value["failed"], 0);
    }

    #[test]
    fn test_apply_keyword_trims_and_falls_back() {
        let mut config = CheckConfig::default();
        apply_keyword(&mut config, None);
        assert_eq!(config.keyword, "我的");
        apply_keyword(&mut config, Some("  "));
        assert_eq!(config.keyword, "我的", "空白关键词不应覆盖默认值");
        apply_keyword(&mut config, Some(" 科幻 "));
        assert_eq!(config.keyword, "科幻", "非空白关键词应 trim 后覆盖");
    }

    #[test]
    fn test_outcome_mapping_puts_failure_into_search_error_when_steps_silent() {
        // 硬失败但步骤错误未落值（如域名失效早退形态）
        let outcome = SourceCheckOutcome {
            invalid_groups: vec!["域名失效".to_string()],
            failure: Some("源地址不可访问".to_string()),
            search_ok: true,
            toc_ok: true,
            content_ok: true,
            ..Default::default()
        };
        let result = outcome_to_check_result("https://a.example.com", &outcome, 12);
        assert_eq!(result.search_error.as_deref(), Some("源地址不可访问"));
        assert_eq!(result.source_url, "https://a.example.com");
        assert_eq!(result.total_time_ms, 12);
        assert!(result.captcha.is_none());
        assert!(result.redirect.is_none());
        assert!(!result.cancelled);

        // 步骤错误已落值时不覆盖
        let outcome = SourceCheckOutcome {
            search_ok: false,
            search_error: Some("搜索失效".to_string()),
            failure: Some("x".to_string()),
            ..Default::default()
        };
        let result = outcome_to_check_result("https://a.example.com", &outcome, 0);
        assert_eq!(result.search_error.as_deref(), Some("搜索失效"));
    }

    #[test]
    fn test_collect_outcome_errors_order_and_dedup() {
        let outcome = SourceCheckOutcome {
            invalid_groups: vec!["搜索失效".to_string(), "搜索失效".to_string()],
            failure: Some("搜索失效".to_string()),
            search_ok: false,
            search_error: Some("搜索失效".to_string()),
            toc_error: Some("skipped: search failed".to_string()),
            content_error: Some("skipped".to_string()),
            ..Default::default()
        };
        let errors = collect_outcome_errors(&outcome);
        // 「搜索失效」只出现一次；"skipped" 占位被过滤；步骤错误保留
        assert_eq!(errors.iter().filter(|e| *e == "搜索失效").count(), 1);
        assert!(!errors.iter().any(|e| *e == "skipped"));
        assert!(errors.iter().any(|e| e.starts_with("skipped: ")));
    }
}
