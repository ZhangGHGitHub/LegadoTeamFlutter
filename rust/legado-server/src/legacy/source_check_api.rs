//! 原版书源检验状态与检验会话端点（批30，4 条）
//!
//! 原版依据（upstream）：
//!
//! | 端点 | 原版实现 | 令牌 | 备注 |
//! |---|---|---|---|
//! | GET `/getBookSourcesForManagement?urls=` | `BookSourceCheckController.sources`（:22-43） | **有**（受保护读面，原版 `PROTECTED_HTTP_LOG_READ_ROUTES`；handler 前置校验 + `no-store`） | 返回 `{sources, states}`；`urls` 为 JSON 字符串数组，缺省全量；坏 JSON →「书源地址参数无效」 |
//! | GET `/getBookSourceCheckStates` | `BookSourceCheckController.states`（:15-20） | **有**（同受保护读面） | 返回 `{states, sessionToken}`（无进行中会话时 `sessionToken: null`） |
//! | POST `/startBookSourceCheck` | `BookSourceCheckController.start`（:48-85） | **有**（`PROTECTED_SOURCE_WRITE_ROUTES`） | 请求 `{sources:[BookSource], keyword}`；返回 `{sessionToken, sourceRevisions}`；校验提交源与库内 `checkContent()` 一致；单会话 |
//! | POST `/stopBookSourceCheck` | `BookSourceCheckController.stop`（:87-96） | **有** | 请求 `{sessionToken}`；会话不匹配 →「检验会话已结束或已更换」；成功 `data=""` |
//!
//! 令牌实现选择（审查批 P1-2）：两条 GET 在 handler 内用与
//! [`super::source_api::get_http_logs`] 同款
//! `load_js_source_api_config(...).has_valid_token(&headers)` 前置，而不是
//! 新增路由级中间件——GET 无请求体，不存在「未授权先读 body」的放大面；
//! 与既有受保护读端点保持同一实现，`create_router` 单测也无须额外挂载守卫。
//! `Cache-Control: no-store` 由 `web_assets::with_api_headers` 按路径追加。
//!
//! 状态机（对齐 `BookSourceCheckState.kt` / `BookSourceDao.kt` / `CheckSourceService.kt`）：
//! 1. 书源保存（新增/规则变更）→ 状态重建为 `NEEDS_CHECK`，生成新
//!    `revision` + `sourceRevision`；仅改启用/排序等不影响规则的字段时保留状态
//!    （见 [`legado_db::BookSourceRepository::insert_with_check_state`] /
//!    [`legado_db::BookSourceRepository::update_with_check_state`]）；
//! 2. `start`：校验提交源与库内内容一致后，单会话排队，逐源把状态重置为
//!    `NEEDS_CHECK`（新 `revision`、保留 `sourceRevision`），服务端后台
//!    **有界并发**检验（批42，见登记差异 2）；
//! 3. 每源完成：`finish_check` 以 `(url, revision, status='NEEDS_CHECK')` CAS
//!    写回 `PASSED`/`FAILED`/`UNCHECKABLE` + `detail` + `checkedAt`，并更新
//!    `book_sources.respondTime`；
//! 4. `stop`：取消并中止后台任务；未完成源保持 `NEEDS_CHECK`（与原版停止语义一致）。
//!
//! 前端消费（`modules/web/src` 新构建产物已内嵌）：
//! - 列表页打开 → `getBookSourcesForManagement` 取全量源 + 状态；
//! - `SourceCheckControls` 每 3 秒轮询 `getBookSourceCheckStates`；
//! - 检验按钮 → `startBookSourceCheck`；停止 → `stopBookSourceCheck`；
//! - 状态展示由前端把「本地内容快照」与 `state.sourceRevision` 比对后决定
//!   （`utils/sourceCheckState.js`），服务端只需保证 revision 语义正确。
//!
//! 登记差异（不改变网页端可见语义者优先说明）：
//! 1. **发现页检验（批42 已接入）**：`exploreUrl` 非空时取首个可用分类 URL，
//!    经 `legado-fetcher` 的发现链（AnalyzeUrl + `ruleExplore.bookList`，空则
//!    回退 `ruleSearch.bookList`）抓取首个书籍，再跑详情/目录/正文。失败口径：
//!    - 无可用分类（仅分组标题/空 URL）→ 失效分组「发现规则为空」；
//!    - `@js:` / `<js>` / 损坏分类 JSON 求值异常 → FAILED「发现规则求值失败: …」；
//!    - 请求/解析异常 → FAILED「发现页请求失败: …」；
//!    - 请求成功但列表与详情页都解析不出书 → 失效分组「发现失效」；
//!    - 发现书的目录/正文为空 → 失效分组「发现目录失效 / 发现正文失效」
//!      （搜索书对应「搜索目录失效 / 搜索正文失效」，对齐原版 `checkBook`）。
//!
//!    **非 quickjs 边界（批42b P3-7）**：未启用 quickjs 的构建只缺「JS 求值」
//!    能力——纯文本 `分类::URL` 与 JSON 分类数组仍正常解析，仅 `@js:` / `<js>`
//!    的 exploreUrl 无法求值。此时跳过发现项并按能力缺口登记（warn + stderr，
//!    不判 FAILED），不把 `Unavailable` 计入失效分组。
//!
//!    发现链是 `legado-fetcher` 新增的检验专用入口，ffi 旧 `explore_api` 仍
//!    保留自有 exploreKinds 实现（`[收敛项 B42-C1]`，见 `webbook_explore_first_book`
//!    与 `legado-ffi/src/api/explore_api.rs` 同名标记；后续批次收敛到单一入口）；
//! 2. **并发模型（批42）**：原版按 `AppConfig.threadCount`（默认 32）并行；本实现
//!    有界并发：缺省 CPU 核数夹逼 4~8，可经 caches `config:checkThreadCount`
//!    覆盖（硬上限 32）。单会话、停止（AbortHandle + JoinSet 连带取消在途工作
//!    线程）、CAS 写回语义不变；DB 写经 `AppState.db` 互斥锁串行；
//! 3. **校验配置来源**：原版读 SharedPreferences（`CheckSource.timeout` 等）；
//!    Rust 侧无对应 UI，改读 caches 表 `config:checkSourceTimeout` /
//!    `config:wSourceComment` / `config:checkDomain` / `config:checkSearch` /
//!    `config:checkDiscovery` / `config:checkInfo` / `config:checkCategory` /
//!    `config:checkContent` / `config:checkThreadCount`，缺键取原版默认值
//!    （180s / true / false / 五个 true / CPU 夹逼 4~8）；
//! 4. **调试通道互斥**：原版 `Debug.tryStartCheckSession` 与书源/RSS 调试共用
//!    通道；Rust 侧 WS 调试会话独立，本实现只保证「检验单会话」，
//!    不能阻止同时发起 WS 调试（登记）；
//! 5. `getBookSourcesForManagement` 的 `sources` 顺序按 `customOrder` 升序、
//!    `states` 按 `bookSourceUrl` 升序（原版无显式排序，属稳定化增强）；
//! 6. 不重建 `book_sources_part` 视图（Rust 无消费方，见 `schema.rs` v115 注）；
//! 7. **失败分组细节**：原版按失败类型维护「域名失效/js失效/网站失效/校验超时/
//!    搜索失效/发现失效…」等分组并拼进 `detail` 首段；本实现保留「域名失效/
//!    搜索失效/发现规则为空/发现失效/{搜索,发现}目录失效/{搜索,发现}正文失效」
//!    与超时/错误消息，网络/JS 类失败仍以消息形式呈现（原版分组只用于 detail
//!    组合、不落库），故这类 detail 会比原版少「网站失效/js失效」分组前缀。
//!    批42b P2-2：硬失败早退也携带**此前已累计**的失效分组（如搜索已判
//!    「搜索失效」后，发现规则求值又抛错），detail 首段不再丢失已判分组；
//! 8. **源地址可访问性（批42 已接入）**：`checkDomain=true` 时对源地址做 TCP
//!    探测（整体 1.6s 上限，单地址 500ms 子超时，批42b P3-5），对齐原版
//!    `isDomainReachable`（withTimeout 2000 / connect 1600）；不可达 → 失效
//!    分组「域名失效」+ FAILED「源地址不可访问」；非 http(s) → UNCHECKABLE。
//!    默认 `checkDomain=false` 与原版一致；
//! 9. **并行检验的流程变量作用域风险（登记项 B42-C2）**：`legado-fetcher` 的
//!    流程会话变量（`begin_book_flow` → `legado_js` 单槽 `FLOW_SCOPE`）是
//!    进程级单槽，多源并行时**不只会按空值降级**：A 源 `@put` 前后若 B 源
//!    切换了 scope，A 写入的会话变量会落进 B 的 `lgflow::{scope}` 命名空间，
//!    B 后续 `@get` 可读到 A 的值（跨源串读）；同理 B 的 `@put` 也会覆盖 A
//!    已写值。并行度 >1 且存在 ≥2 个使用 `@put`/`@get`/`java.put`/`java.get`
//!    的源时，`run_check_session` 输出一次可观测 warn（tracing + stderr）。
//!    彻底消除需把 variable_store 改为 task-local（跨宿主改动，登记项
//!    B42-C2 留待裁决）。

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::body::Bytes;
use axum::extract::{Query, State};
use axum::http::HeaderMap;
use axum::response::Response;
use serde::Deserialize;
use serde_json::{json, Value};

use legado_core::models::book_source_check_state::check_status;
use legado_core::models::{BookSource, BookSourceCheckState};
use legado_db::connection::in_transaction;
use legado_db::repository::book_source_check_state_repository::{
    BookSourceCheckStateRepository, BOOK_SOURCE_QUERY_CHUNK_SIZE,
};
use legado_db::repository::cache_repository::CacheRepository;
use legado_db::repository::Repository;
use legado_db::BookSourceRepository;
use legado_fetcher::source_check::{
    is_error_class_group, run_source_check, SourceCheckConfig, SourceCheckOutcome,
};

use super::source_api::load_js_source_api_config;
use super::source_api::token_error_response;
use super::{origin_of, to_response, ReturnData};
use crate::handlers::web_book::server_deps;
use crate::state::AppState;

/// caches 表校验配置键（对齐原版 `CheckSource` 的 CacheManager 键名，
/// 仅加 `config:` 前缀与本轨设置约定一致）
const CONFIG_CHECK_TIMEOUT: &str = "config:checkSourceTimeout";
const CONFIG_W_SOURCE_COMMENT: &str = "config:wSourceComment";
const CONFIG_CHECK_DOMAIN: &str = "config:checkDomain";
const CONFIG_CHECK_SEARCH: &str = "config:checkSearch";
const CONFIG_CHECK_DISCOVERY: &str = "config:checkDiscovery";
const CONFIG_CHECK_INFO: &str = "config:checkInfo";
const CONFIG_CHECK_CATEGORY: &str = "config:checkCategory";
const CONFIG_CHECK_CONTENT: &str = "config:checkContent";
/// 并行检验线程数（对齐原版 `AppConfig.threadCount` 的配置面；缺省按 CPU）
const CONFIG_CHECK_THREAD_COUNT: &str = "config:checkThreadCount";

/// 校验超时上限（毫秒）：防 caches 被写入超大值导致单源长期占用
const MAX_CHECK_TIMEOUT_MS: u64 = 600_000;

/// 并行检验默认并发下限 / 上限（按 CPU 数取夹逼，任务口径 4~8）
const CHECK_CONCURRENCY_MIN: usize = 4;
const CHECK_CONCURRENCY_MAX: usize = 8;
/// 配置显式覆盖的硬上限（防 caches 写入超大值打爆连接池/线程）
const CHECK_CONCURRENCY_HARD_MAX: usize = 32;

// 源地址 TCP 探测预算（原 `DOMAIN_PROBE_TIMEOUT` / `DOMAIN_PROBE_PER_ADDRESS_TIMEOUT`）
// 已随实现下沉到 `legado_fetcher::source_check`（server 与 ffi 共用一份）。

/// 默认并发数：CPU 核数夹逼到 4~8（原版默认 `threadCount=32`，本批按任务
/// 口径收敛；显式配置经 `config:checkThreadCount` 覆盖）
fn default_check_concurrency() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(CHECK_CONCURRENCY_MIN)
        .clamp(CHECK_CONCURRENCY_MIN, CHECK_CONCURRENCY_MAX)
}

/// 规范化并发数：显式配置夹逼到 1~32，非法回落默认
fn normalize_check_concurrency(configured: Option<usize>) -> usize {
    configured
        .filter(|n| *n > 0)
        .map(|n| n.min(CHECK_CONCURRENCY_HARD_MAX))
        .unwrap_or_else(default_check_concurrency)
}

/// 检验配置（`CheckSource` 对象字段的 Rust 对应物）
#[derive(Debug, Clone)]
pub struct CheckConfig {
    /// 单源超时（毫秒）
    pub timeout_ms: u64,
    /// 失败详情是否附书源注释里的 `// Error:` 首行
    pub w_source_comment: bool,
    /// 是否校验源地址可访问性（默认关，对齐原版）
    pub check_domain: bool,
    /// 是否校验搜索
    pub check_search: bool,
    /// 是否校验发现（批42 接入；`@js:`/`<js>` 规则依赖 quickjs，非 quickjs
    /// 构建按能力缺口跳过该源发现项，见模块登记 1 的边界说明）
    pub check_discovery: bool,
    /// 是否校验详情
    pub check_info: bool,
    /// 是否校验目录
    pub check_category: bool,
    /// 是否校验正文
    pub check_content: bool,
    /// 并行检验并发数（对齐原版 `AppConfig.threadCount`，本批夹逼 4~8/配置）
    pub concurrency: usize,
    /// 搜索关键词（默认「我的」，请求 keyword 非空时覆盖）
    pub keyword: String,
}

impl Default for CheckConfig {
    fn default() -> Self {
        Self {
            timeout_ms: 180_000,
            w_source_comment: true,
            check_domain: false,
            check_search: true,
            check_discovery: true,
            check_info: true,
            check_category: true,
            check_content: true,
            concurrency: default_check_concurrency(),
            keyword: "我的".to_string(),
        }
    }
}

fn parse_bool(raw: Option<String>, default: bool) -> bool {
    match raw.as_deref().map(str::trim) {
        Some("true") | Some("1") => true,
        Some("false") | Some("0") => false,
        _ => default,
    }
}

/// 从 caches 表读取校验配置（缺键取原版默认值）
///
/// 批2 T2-7 起为 `pub(crate)`：自研 REST `/api/sources/check`、`/check-batch`
/// 与 MCP `check_sources` 切换到完整规则链后，与本检验会话共用同一配置来源
/// （caches `config:check*` 键），保证「同一书源三种入口结论一致」。
pub(crate) async fn load_check_config(state: &Arc<AppState>) -> CheckConfig {
    let defaults = CheckConfig::default();
    let db = state.db.lock().await;
    let repo = CacheRepository::new(db.connection());
    let get = |key: &str| repo.get(key).ok().flatten();
    let timeout_ms = get(CONFIG_CHECK_TIMEOUT)
        .and_then(|v| v.trim().parse::<u64>().ok())
        .map(|v| v.clamp(1_000, MAX_CHECK_TIMEOUT_MS))
        .unwrap_or(defaults.timeout_ms);
    CheckConfig {
        timeout_ms,
        w_source_comment: parse_bool(get(CONFIG_W_SOURCE_COMMENT), defaults.w_source_comment),
        check_domain: parse_bool(get(CONFIG_CHECK_DOMAIN), defaults.check_domain),
        check_search: parse_bool(get(CONFIG_CHECK_SEARCH), defaults.check_search),
        check_discovery: parse_bool(get(CONFIG_CHECK_DISCOVERY), defaults.check_discovery),
        check_info: parse_bool(get(CONFIG_CHECK_INFO), defaults.check_info),
        check_category: parse_bool(get(CONFIG_CHECK_CATEGORY), defaults.check_category),
        check_content: parse_bool(get(CONFIG_CHECK_CONTENT), defaults.check_content),
        concurrency: normalize_check_concurrency(
            get(CONFIG_CHECK_THREAD_COUNT).and_then(|v| v.trim().parse::<usize>().ok()),
        ),
        keyword: defaults.keyword,
    }
}

// ─── 检验会话管理（对齐原版 Debug.check session 单例） ─────────────────────

struct ActiveCheck {
    token: String,
    cancel: Arc<AtomicBool>,
    abort: Option<tokio::task::AbortHandle>,
}

/// 进程内检验会话管理器：同一时刻最多一个检验会话（原版 `Debug.isChecking`）
pub struct SourceCheckManager {
    inner: StdMutex<Option<ActiveCheck>>,
    /// 粘滞搜索关键词（对齐原版全局 `CheckSource.keyword`，初始「我的」）：
    /// 请求带非空白 keyword 时更新，缺省时沿用上次值（P3-4）
    keyword: StdMutex<String>,
    process_token: String,
    next_session_id: AtomicU64,
}

impl Default for SourceCheckManager {
    fn default() -> Self {
        Self {
            inner: StdMutex::new(None),
            keyword: StdMutex::new("我的".to_string()),
            process_token: uuid::Uuid::new_v4().to_string(),
            next_session_id: AtomicU64::new(0),
        }
    }
}

impl SourceCheckManager {
    fn lock(&self) -> std::sync::MutexGuard<'_, Option<ActiveCheck>> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn keyword_lock(&self) -> std::sync::MutexGuard<'_, String> {
        self.keyword.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 当前粘滞关键词（`startBookSourceCheck` 缺省 keyword 时使用）
    pub fn keyword(&self) -> String {
        self.keyword_lock().clone()
    }

    /// 更新粘滞关键词（调用方负责 trim 与空白判定，对齐
    /// `BookSourceCheckController.start` 的 `takeIf { it.isNotEmpty() }`）
    pub fn set_keyword(&self, keyword: &str) {
        *self.keyword_lock() = keyword.to_string();
    }

    /// 当前进行中的会话令牌（`None` = 无检验）
    pub fn current_token(&self) -> Option<String> {
        self.lock().as_ref().map(|active| active.token.clone())
    }

    /// 尝试开始会话；已有会话返回 `None`（对齐 `Debug.tryStartCheckSession`）
    fn try_start(&self) -> Option<(String, Arc<AtomicBool>)> {
        let mut guard = self.lock();
        if guard.is_some() {
            return None;
        }
        let session_id = self.next_session_id.fetch_add(1, Ordering::SeqCst) + 1;
        let token = format!("{}:{}", self.process_token, session_id);
        let cancel = Arc::new(AtomicBool::new(false));
        *guard = Some(ActiveCheck {
            token: token.clone(),
            cancel: Arc::clone(&cancel),
            abort: None,
        });
        Some((token, cancel))
    }

    fn attach_abort(&self, token: &str, abort: tokio::task::AbortHandle) {
        if let Some(active) = self.lock().as_mut() {
            if active.token == token {
                active.abort = Some(abort);
            }
        }
    }

    /// 会话自然结束：仅当令牌匹配时清理
    fn finish(&self, token: &str) {
        let mut guard = self.lock();
        if guard.as_ref().is_some_and(|active| active.token == token) {
            *guard = None;
        }
    }

    /// 停止指定会话（令牌不匹配返回 false）
    fn stop(&self, token: &str) -> bool {
        let mut guard = self.lock();
        let Some(active) = guard.as_mut() else {
            return false;
        };
        if active.token != token {
            return false;
        }
        active.cancel.store(true, Ordering::SeqCst);
        if let Some(abort) = active.abort.take() {
            abort.abort();
        }
        *guard = None;
        true
    }

    /// 会话是否已被停止（令牌失效也视为停止）
    fn is_cancelled(&self, token: &str) -> bool {
        match self.lock().as_ref() {
            Some(active) if active.token == token => active.cancel.load(Ordering::SeqCst),
            _ => true,
        }
    }
}

// ─── 端点实现 ───────────────────────────────────────────────────────────────

fn post_data(body: &Bytes) -> Option<String> {
    let text = String::from_utf8_lossy(body);
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// GET `/getBookSourcesForManagement?urls=`（BookSourceCheckController.sources）
///
/// 令牌（审查批 P1-2）：原版 `HttpServer.kt:266-271` 把本端点纳入
/// `PROTECTED_HTTP_LOG_READ_ROUTES`，与 [`super::source_api::get_http_logs`]
/// 同一判定；响应含完整 `Vec<BookSource>`（`variable` 为登录态），必须
/// 前置校验后才查库。`no-store` 见 `web_assets::with_api_headers`。
pub async fn get_book_sources_for_management(
    State(state): State<Arc<AppState>>,
    Query(params): Query<HashMap<String, String>>,
    headers: HeaderMap,
) -> Response {
    let origin = origin_of(&headers);
    let uri = "/getBookSourcesForManagement";
    let config = load_js_source_api_config(&state).await;
    if !config.has_valid_token(&headers) {
        return token_error_response(uri, origin.as_deref());
    }
    let urls = match params.get("urls") {
        None => None,
        Some(raw) => match serde_json::from_str::<Vec<String>>(raw) {
            Ok(urls) => {
                let mut seen = HashSet::new();
                Some(
                    urls.into_iter()
                        .filter(|url| seen.insert(url.clone()))
                        .collect::<Vec<_>>(),
                )
            }
            Err(_) => {
                return to_response(
                    &ReturnData::error("书源地址参数无效"),
                    uri,
                    origin.as_deref(),
                )
            }
        },
    };

    let rd = {
        let db = state.db.lock().await;
        let source_repo = BookSourceRepository::new(db.connection());
        let state_repo = BookSourceCheckStateRepository::new(db.connection());
        let (sources, states): (Vec<BookSource>, Vec<BookSourceCheckState>) = match &urls {
            // 批30b P2-2：全量分支原 `unwrap_or_default()` 会把查询失败吞成空
            // 列表（前端表现为「没有书源」）；与 urls 分支一致返回错误信封。
            None => {
                let sources = match source_repo.find_all() {
                    Ok(rows) => rows,
                    Err(e) => {
                        return to_response(
                            &ReturnData::error(e.to_string()),
                            uri,
                            origin.as_deref(),
                        )
                    }
                };
                let states = match state_repo.find_all() {
                    Ok(rows) => rows,
                    Err(e) => {
                        return to_response(
                            &ReturnData::error(e.to_string()),
                            uri,
                            origin.as_deref(),
                        )
                    }
                };
                (sources, states)
            }
            Some(urls) => {
                let mut sources = Vec::new();
                for chunk in urls.chunks(BOOK_SOURCE_QUERY_CHUNK_SIZE) {
                    match source_repo.find_by_urls(chunk) {
                        Ok(rows) => sources.extend(rows),
                        Err(e) => {
                            return to_response(
                                &ReturnData::error(e.to_string()),
                                uri,
                                origin.as_deref(),
                            )
                        }
                    }
                }
                let existing: HashSet<&str> =
                    sources.iter().map(|s| s.book_source_url.as_str()).collect();
                let mut states = Vec::new();
                for chunk in urls.chunks(BOOK_SOURCE_QUERY_CHUNK_SIZE) {
                    match state_repo.find_by_urls(chunk) {
                        Ok(rows) => states.extend(
                            rows.into_iter()
                                .filter(|s| existing.contains(s.book_source_url.as_str())),
                        ),
                        Err(e) => {
                            return to_response(
                                &ReturnData::error(e.to_string()),
                                uri,
                                origin.as_deref(),
                            )
                        }
                    }
                }
                (sources, states)
            }
        };
        match serde_json::to_value(json!({
            "sources": sources,
            "states": states,
        })) {
            Ok(value) => ReturnData::success(value),
            Err(e) => ReturnData::error(e.to_string()),
        }
    };
    to_response(&rd, uri, origin.as_deref())
}

/// GET `/getBookSourceCheckStates`（BookSourceCheckController.states）
///
/// 令牌（审查批 P1-2）：同 [`get_book_sources_for_management`]——原版
/// `PROTECTED_HTTP_LOG_READ_ROUTES` 成员；响应含 `sessionToken` 与状态详情，
/// 未鉴权客户端不得轮询。
pub async fn get_book_source_check_states(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
) -> Response {
    let origin = origin_of(&headers);
    let uri = "/getBookSourceCheckStates";
    let config = load_js_source_api_config(&state).await;
    if !config.has_valid_token(&headers) {
        return token_error_response(uri, origin.as_deref());
    }
    let token = state.source_check.current_token();
    let rd = {
        let db = state.db.lock().await;
        match BookSourceCheckStateRepository::new(db.connection()).find_all() {
            Ok(states) => match serde_json::to_value(json!({
                "states": states,
                "sessionToken": token,
            })) {
                Ok(value) => ReturnData::success(value),
                Err(e) => ReturnData::error(e.to_string()),
            },
            Err(e) => ReturnData::error(e.to_string()),
        }
    };
    to_response(&rd, uri, origin.as_deref())
}

#[derive(Debug, Deserialize)]
struct StartRequest {
    #[serde(default)]
    sources: Option<Vec<BookSource>>,
    #[serde(default)]
    keyword: Option<String>,
}

#[derive(Debug, Deserialize)]
struct StopRequest {
    #[serde(rename = "sessionToken", default)]
    session_token: Option<String>,
}

/// 已校验的待检验源（源当前内容 + 状态快照）
struct SelectedSource {
    source: BookSource,
    state: BookSourceCheckState,
}

/// POST `/startBookSourceCheck`（BookSourceCheckController.start）
pub async fn start_book_source_check(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let origin = origin_of(&headers);
    let uri = "/startBookSourceCheck";
    let token_config = load_js_source_api_config(&state).await;
    if !token_config.has_valid_token(&headers) {
        return token_error_response(uri, origin.as_deref());
    }

    let request =
        match post_data(&body).and_then(|text| serde_json::from_str::<StartRequest>(&text).ok()) {
            Some(request) => request,
            None => return to_response(&ReturnData::error("检验参数无效"), uri, origin.as_deref()),
        };
    let mut seen = HashSet::new();
    let submitted: Vec<BookSource> = request
        .sources
        .unwrap_or_default()
        .into_iter()
        .filter(|source| seen.insert(source.book_source_url.clone()))
        .collect();
    if submitted.is_empty() {
        return to_response(
            &ReturnData::error("请选择需要检验的书源"),
            uri,
            origin.as_deref(),
        );
    }

    // 1) 提交源必须与库内版本一致（原版 current.checkContent() != source.checkContent()）
    let mut parts: Vec<SelectedSource> = Vec::new();
    let mut changed = false;
    {
        let db = state.db.lock().await;
        let source_repo = BookSourceRepository::new(db.connection());
        let state_repo = BookSourceCheckStateRepository::new(db.connection());
        for source in submitted {
            let current = match source_repo.find_by_url(&source.book_source_url) {
                Ok(current) => current,
                Err(e) => {
                    return to_response(&ReturnData::error(e.to_string()), uri, origin.as_deref())
                }
            };
            let state = match state_repo.find_by_url(&source.book_source_url) {
                Ok(state) => {
                    state.unwrap_or_else(|| BookSourceCheckState::missing(&source.book_source_url))
                }
                Err(e) => {
                    return to_response(&ReturnData::error(e.to_string()), uri, origin.as_deref())
                }
            };
            match current {
                Some(current) if current.check_content() == source.check_content() => {
                    parts.push(SelectedSource {
                        source: current,
                        state,
                    });
                }
                _ => changed = true,
            }
        }
    }
    if changed {
        return to_response(
            &ReturnData::error("书源尚未保存或设备版本已变更，请先保存或重新拉取"),
            uri,
            origin.as_deref(),
        );
    }

    // 2) 单会话占用（对齐 Debug.tryStartCheckSession）
    let Some((session_token, _cancel)) = state.source_check.try_start() else {
        return to_response(
            &ReturnData::error("书源调试通道占用中，请稍后重试"),
            uri,
            origin.as_deref(),
        );
    };

    let mut config = load_check_config(&state).await;
    // P3-4：请求 keyword trim 后非空 → 更新粘滞值；缺省 → 沿用上次（原版
    // `CheckSource.keyword` 是进程级全局，网页连续检验不重复传也会沿用）
    if let Some(keyword) = request.keyword.as_deref().map(str::trim) {
        if !keyword.is_empty() {
            state.source_check.set_keyword(keyword);
        }
    }
    config.keyword = state.source_check.keyword();

    // 3) 排队：逐源重置状态（对齐 BookSourceDao.beginCheck）
    let mut revisions: BTreeMap<String, String> = BTreeMap::new();
    let mut queued: Vec<SelectedSource> = Vec::new();
    {
        let db = state.db.lock().await;
        let prepared = in_transaction(db.connection(), "书源检验排队", |conn| {
            let state_repo = BookSourceCheckStateRepository::new(conn);
            for part in parts {
                let url = part.source.book_source_url.clone();
                let next = state_repo.begin_check(
                    &url,
                    part.source.last_update_time,
                    &part.state.revision,
                )?;
                let state = match next {
                    Some(state) => state,
                    None => part.state.clone(),
                };
                revisions.insert(url, state.source_revision.clone());
                queued.push(SelectedSource {
                    source: part.source,
                    state,
                });
            }
            Ok(())
        });
        if let Err(e) = prepared {
            state.source_check.finish(&session_token);
            return to_response(&ReturnData::error(e.to_string()), uri, origin.as_deref());
        }
    }

    // 4) 后台逐源检验（单任务；stop 通过 AbortHandle 中止）
    let task_state = Arc::clone(&state);
    let task_token = session_token.clone();
    let handle = tokio::spawn(async move {
        run_check_session(task_state, task_token, queued, config).await;
    });
    state
        .source_check
        .attach_abort(&session_token, handle.abort_handle());

    to_response(
        &ReturnData::success(json!({
            "sessionToken": session_token,
            "sourceRevisions": revisions,
        })),
        uri,
        origin.as_deref(),
    )
}

/// POST `/stopBookSourceCheck`（BookSourceCheckController.stop）
pub async fn stop_book_source_check(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let origin = origin_of(&headers);
    let uri = "/stopBookSourceCheck";
    let token_config = load_js_source_api_config(&state).await;
    if !token_config.has_valid_token(&headers) {
        return token_error_response(uri, origin.as_deref());
    }
    let request = post_data(&body).and_then(|text| serde_json::from_str::<StopRequest>(&text).ok());
    let matched = match request.and_then(|request| request.session_token) {
        Some(token) => state.source_check.stop(&token),
        None => false,
    };
    if !matched {
        return to_response(
            &ReturnData::error("检验会话已结束或已更换"),
            uri,
            origin.as_deref(),
        );
    }
    to_response(
        &ReturnData::success(Value::String(String::new())),
        uri,
        origin.as_deref(),
    )
}

// ─── 后台检验执行 ───────────────────────────────────────────────────────────

/// 检验结果（对齐原版 `CheckOutcome` + 失效分组）
#[derive(Debug, Clone)]
struct CheckOutcome {
    status: &'static str,
    message: String,
    invalid_groups: Vec<String>,
}

impl CheckOutcome {
    fn passed() -> Self {
        Self {
            status: check_status::PASSED,
            message: "校验成功".to_string(),
            invalid_groups: Vec::new(),
        }
    }

    /// 统一「校验失败:」前缀（原版 resultMessage 恒带该前缀）
    fn normalize_failed_message(message: impl Into<String>) -> String {
        let message = message.into();
        if message.starts_with("校验失败:") {
            message
        } else {
            format!("校验失败:{message}")
        }
    }

    fn failed(message: impl Into<String>) -> Self {
        Self {
            status: check_status::FAILED,
            message: Self::normalize_failed_message(message),
            invalid_groups: Vec::new(),
        }
    }

    /// 带失效分组的硬失败（批42b P2-2）：早退时也携带已累计分组
    fn failed_with_groups(message: impl Into<String>, groups: Vec<String>) -> Self {
        Self {
            status: check_status::FAILED,
            message: Self::normalize_failed_message(message),
            invalid_groups: groups,
        }
    }

    fn uncheckable() -> Self {
        Self {
            status: check_status::UNCHECKABLE,
            message: "无法校验:源地址不是http链接".to_string(),
            invalid_groups: Vec::new(),
        }
    }
}

/// 会话占用守卫：任务正常结束或 panic 展开时都释放会话（批30b P2-3）
///
/// 修复前只在 `run_check_session` 末尾调用 `finish(&token)`：任务 panic 时
/// future 被丢弃、该行不执行，会话永久占用（`getBookSourceCheckStates` 持续
/// 返回 sessionToken，新检验恒报「书源调试通道占用中」）。Drop 在 unwindsafe
/// 的栈展开中同样执行，故用守卫兜底。
struct SessionGuard {
    manager: Arc<SourceCheckManager>,
    token: String,
}

impl Drop for SessionGuard {
    fn drop(&mut self) {
        self.manager.finish(&self.token);
    }
}

/// 源是否可能使用流程会话变量（`@put`/`@get`，JS 源视为可能）
///
/// 批42b P2-5：用于在并行检验前识别 FLOW_SCOPE 串读高风险源。判定基于
/// 序列化后的规则文本（`@put`/`@get`/`java.put`/`java.get`），JS 源恒为真；
/// 宁可多报（规则里出现同名子串）也不漏报，告警只用于可观测性。
fn source_uses_flow_variables(source: &BookSource) -> bool {
    if source.is_js_source() {
        return true;
    }
    match serde_json::to_string(source) {
        Ok(json) => ["@put", "@get", "java.put", "java.get"]
            .iter()
            .any(|needle| json.contains(needle)),
        Err(_) => false,
    }
}

/// 后台检验会话：有界并发执行，每源完成立即写回（对齐 CheckSourceService）
///
/// 并发模型对齐原版 `flow.mapParallel(threadCount)`（有界协程并发）：
/// - 并发数取 `CheckConfig.concurrency`（缺省 CPU 核数夹逼 4~8，可用
///   `config:checkThreadCount` 覆盖）；
/// - 工作线程从共享队列取源，任一源完成即写回（不按顺序等待）；
/// - `stop` 通过 AbortHandle 中止本任务，`JoinSet` 随 future 丢弃一并中止
///   在途工作线程，未完成源保持 `NEEDS_CHECK`（与原版取消语义一致）；
/// - DB 写回仍经 `AppState.db` 互斥锁串行 + `finish_check` 的
///   `(url, revision, status='NEEDS_CHECK')` CAS，并发下不丢写、不覆盖新状态。
async fn run_check_session(
    state: Arc<AppState>,
    token: String,
    parts: Vec<SelectedSource>,
    config: CheckConfig,
) {
    // P2-3：守卫在函数返回/panic 展开时释放会话，替代末尾的显式 finish
    let _session_guard = SessionGuard {
        manager: Arc::clone(&state.source_check),
        token: token.clone(),
    };
    let total = parts.len();
    if total == 0 {
        return;
    }
    // P3-3：FetcherDeps（连接池 + 回调）会话级复用一次；原版共用 OkHttp
    // client。并发工作线程各自 clone（LegadoClient/注册表/闭包均为共享句柄）。
    let deps = server_deps(&state).map_err(|e| format!("抓取组件初始化失败: {e}"));
    let concurrency = config.concurrency.clamp(1, total);

    // 批42b P2-5：并行检验下 FLOW_SCOPE 串读的可观测告警（登记项 B42-C2）。
    // 单槽 scope 不只是「按空值降级」——A 的 @put 可能落进 B 的 scope，B 随后
    // @get 会读到 A 的值。仅在并行度 >1 且至少两个源可能使用流程会话变量时
    // 输出一次，避免对普通检验刷屏。
    if concurrency > 1 {
        let flow_sensitive: Vec<&str> = parts
            .iter()
            .filter(|part| source_uses_flow_variables(&part.source))
            .map(|part| part.source.book_source_url.as_str())
            .collect();
        if flow_sensitive.len() >= 2 {
            let message = format!(
                "书源检验并行度={concurrency}，其中 {} 个源使用流程会话变量（@put/@get/java.put）；\
                 legado-js FLOW_SCOPE 为进程级单槽，跨源变量可能互相串读（A 的 @put 可能写进 B 的 scope，\
                 登记项 B42-C2）: {}",
                flow_sensitive.len(),
                flow_sensitive.join(", ")
            );
            tracing::warn!("{message}");
            // 服务端未安装 tracing subscriber 时 warn 不可见，补 stderr 便于取证
            eprintln!("[书源检验] {message}");
        }
    }

    let queue = Arc::new(StdMutex::new(parts.into_iter()));
    let mut workers = tokio::task::JoinSet::new();
    for _ in 0..concurrency {
        let worker_state = Arc::clone(&state);
        let worker_token = token.clone();
        let worker_config = config.clone();
        let worker_deps = deps.clone();
        let worker_queue = Arc::clone(&queue);
        workers.spawn(async move {
            loop {
                // 取消检查：stop 后不再领取新源（在途请求由任务中止兜底）
                if worker_state.source_check.is_cancelled(&worker_token) {
                    break;
                }
                let next = {
                    let mut guard = worker_queue.lock().unwrap_or_else(|e| e.into_inner());
                    guard.next()
                };
                let Some(part) = next else {
                    break;
                };
                check_one_source(
                    &worker_state,
                    &worker_token,
                    part,
                    &worker_config,
                    &worker_deps,
                )
                .await;
            }
        });
    }
    while let Some(result) = workers.join_next().await {
        if let Err(e) = result {
            tracing::warn!("书源检验工作线程异常退出: {e}");
        }
    }
    // 会话释放交给 SessionGuard（P2-3：panic 展开也能清理）
}

/// 单源检验执行（快照复核 → 超时校验 → 写回）
async fn check_one_source(
    state: &Arc<AppState>,
    token: &str,
    part: SelectedSource,
    config: &CheckConfig,
    deps: &Result<legado_fetcher::deps::FetcherDeps, String>,
) {
    if state.source_check.is_cancelled(token) {
        return;
    }
    let url = part.source.book_source_url.clone();
    // 校验前快照复核（对齐 CheckSourceService：源/状态变更则结果不写回）
    let snapshot = {
        let db = state.db.lock().await;
        let source = BookSourceRepository::new(db.connection())
            .find_by_url(&url)
            .ok()
            .flatten();
        let stored_state = BookSourceCheckStateRepository::new(db.connection())
            .find_by_url(&url)
            .ok()
            .flatten();
        match (source, stored_state) {
            (Some(source), Some(stored_state)) => Some((source, stored_state)),
            _ => None,
        }
    };
    let Some((current, stored_state)) = snapshot else {
        return;
    };
    if current.last_update_time != part.source.last_update_time
        || stored_state.revision != part.state.revision
    {
        return;
    }

    let started = Instant::now();
    let outcome = match tokio::time::timeout(
        Duration::from_millis(config.timeout_ms),
        check_source(&current, config, deps),
    )
    .await
    {
        Ok(outcome) => outcome,
        Err(_) => CheckOutcome::failed("校验超时"),
    };
    let elapsed_ms = started.elapsed().as_millis() as i64;
    write_back_check_result(
        state,
        token,
        &url,
        &part.state.revision,
        &outcome,
        elapsed_ms,
        config,
    )
    .await;
}

/// 写回单源检验结果（对齐 `CheckSourceService.onEach` 的 detail/respondTime）
///
/// 批42b P2-1：**取消检查放在写回入口**。`stop` 的 AbortHandle 只能在 await
/// 点打断任务，若检查恰在 stop 前后返回（超时/请求完成），没有显式检查时
/// 结果仍会以 FAILED/UNCHECKABLE 覆盖「停止后保持 NEEDS_CHECK」语义。写回
/// 前再判一次会话令牌，已停止/已更换则直接丢弃本次结果。
async fn write_back_check_result(
    state: &Arc<AppState>,
    token: &str,
    url: &str,
    revision: &str,
    outcome: &CheckOutcome,
    elapsed_ms: i64,
    config: &CheckConfig,
) {
    if state.source_check.is_cancelled(token) {
        tracing::debug!("书源 {url} 检验会话已停止，丢弃在途结果（{outcome:?}）");
        return;
    }
    let detail = compose_detail(outcome, config.w_source_comment);
    // P3-1：对齐 `Debug.getRespondTime(..., status != FAILED)`——UNCHECKABLE
    // 也算成功、按实际耗时；仅 FAILED 叠加超时基数
    let respond_time = if outcome.status == check_status::FAILED {
        config.timeout_ms as i64 + elapsed_ms
    } else {
        elapsed_ms
    };

    let db = state.db.lock().await;
    let state_repo = BookSourceCheckStateRepository::new(db.connection());
    match state_repo.finish_check(url, revision, outcome.status, &detail, now_millis()) {
        Ok(true) => {
            if let Err(e) =
                BookSourceRepository::new(db.connection()).update_respond_time(url, respond_time)
            {
                tracing::warn!("更新书源 {url} 响应时间失败: {e}");
            }
        }
        Ok(false) => {
            tracing::debug!("书源 {url} 检验结果未写回：已变更或已删除");
        }
        Err(e) => tracing::warn!("写回书源 {url} 检验结果失败: {e}"),
    }
}

/// 单源检验（`legado-fetcher::source_check` 完整规则链的适配层）
///
/// 规则级判定（搜索→详情→目录→正文、发现链、域名探测、失效分组归类）全部由
/// [`legado_fetcher::source_check::run_source_check`] 承担——该实现同时被
/// `legado-ffi` 的 `checkSource` / `checkSourcesStream` 使用（单一实现原则）。
///
/// 本适配层只做三件事：
/// 1. 把 server 的 [`CheckConfig`] 映射为 [`SourceCheckConfig`]；
/// 2. 整源超时由调用方（[`check_one_source`]）以 `tokio::time::timeout` 施加，
///    与下沉前一致（原版 `withTimeout(CheckSource.timeout)` 语义）；
/// 3. 把 [`SourceCheckOutcome`] 转成 server 的 [`CheckOutcome`]，并按既有 detail
///    口径过滤：`域名失效`/`搜索失效`/`发现失效`/`发现规则为空`/`${bookType}目录
///    失效`/`${bookType}正文失效` 进 detail 首段；`校验超时`/`js失效`/`网站失效`
///    仅以消息形式呈现（批30 登记 7 的既有差异，不改变网页端可见行为）。
async fn check_source(
    source: &BookSource,
    config: &CheckConfig,
    deps: &Result<legado_fetcher::deps::FetcherDeps, String>,
) -> CheckOutcome {
    let deps = match deps {
        Ok(deps) => deps,
        // 抓取组件初始化失败：本次校验按失败返回（既有行为）
        Err(e) => return CheckOutcome::failed(e.clone()),
    };
    let check_config = SourceCheckConfig {
        keyword: config.keyword.clone(),
        // 整源超时由 check_one_source 外层 timeout 施加；内层给足预算即可
        timeout_ms: config.timeout_ms,
        check_domain: config.check_domain,
        check_search: config.check_search,
        check_discovery: config.check_discovery,
        check_info: config.check_info,
        check_category: config.check_category,
        check_content: config.check_content,
        w_source_comment: config.w_source_comment,
    };
    let outcome = run_source_check(deps, source, &check_config, None).await;
    outcome_to_check_outcome(outcome)
}

/// [`SourceCheckOutcome`] → server [`CheckOutcome`]
///
/// detail 首段只保留「分组判定」类失效分组（见 [`check_source`] 说明）；
/// 取消态在 server 会话路径不会出现（外层无取消令牌），故不特殊处理。
fn outcome_to_check_outcome(outcome: SourceCheckOutcome) -> CheckOutcome {
    let detail_groups: Vec<String> = outcome
        .invalid_groups
        .iter()
        .filter(|group| !is_error_class_group(group))
        .cloned()
        .collect();
    if let Some(failure) = outcome.failure {
        return CheckOutcome::failed_with_groups(failure, detail_groups);
    }
    if !outcome.invalid_groups.is_empty() {
        // 无硬失败、仅有分组：消息即分组串（对齐原版 `throw NoStackTraceException(finalCheckMessage)`）
        return CheckOutcome::failed_with_groups(outcome.invalid_group_text(), detail_groups);
    }
    if outcome.domain_unchecked {
        return CheckOutcome::uncheckable();
    }
    CheckOutcome::passed()
}

/// 失败详情拼接（对齐 CheckSourceService.onEach 的 detail 组合）
///
/// 原版：`失效分组 | message | // Error: 本次异常`，过滤空串、去重、
/// `" | "` 连接；`PASSED` 恒为空串。
///
/// 第三段来源（批30b P1-1 修正）：上游 `doCheckSource` 起始
/// `removeErrorComment()` 剥离历史 `// Error:` 块，失败时
/// `addErrorComment(本次异常)` 把 `// Error: {本次 message}` 前置，detail 再取
/// 其首行——所以第三段**恒为本次失败消息**，与库内注释无关。这里直接由
/// `outcome.message` 去「校验失败:」前缀生成：无注释源也有第三段、带历史错误
/// 的源不会显示旧文案。`UNCHECKABLE` 没有失败异常（上游不调用
/// `addErrorComment`），第三段不出现。
fn compose_detail(outcome: &CheckOutcome, w_source_comment: bool) -> String {
    if outcome.status == check_status::PASSED {
        return String::new();
    }
    let mut parts: Vec<String> = Vec::new();
    if !outcome.invalid_groups.is_empty() {
        parts.push(outcome.invalid_groups.join(", "));
    }
    if !outcome.message.is_empty() {
        parts.push(outcome.message.clone());
    }
    if w_source_comment && outcome.status == check_status::FAILED {
        let message = outcome
            .message
            .strip_prefix("校验失败:")
            .unwrap_or(&outcome.message);
        parts.push(format!("// Error: {message}"));
    }
    let mut distinct: Vec<String> = Vec::new();
    for part in parts {
        if !part.is_empty() && !distinct.contains(&part) {
            distinct.push(part);
        }
    }
    distinct.join(" | ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_compose_detail_passed_is_empty() {
        assert_eq!(compose_detail(&CheckOutcome::passed(), true), "");
    }

    #[test]
    fn test_compose_detail_matches_upstream_join() {
        let outcome =
            CheckOutcome::failed_with_groups("校验失败:搜索失效", vec!["搜索失效".to_string()]);
        assert_eq!(
            compose_detail(&outcome, true),
            "搜索失效 | 校验失败:搜索失效 | // Error: 搜索失效"
        );
        assert_eq!(
            compose_detail(&outcome, false),
            "搜索失效 | 校验失败:搜索失效"
        );
    }

    #[test]
    fn test_compose_detail_dedupes() {
        let outcome = CheckOutcome::failed_with_groups("校验失败:搜索失效", vec![]);
        assert_eq!(
            compose_detail(&outcome, true),
            "校验失败:搜索失效 | // Error: 搜索失效"
        );
    }

    /// P1-1 回归：第三段恒为本次失败消息（去「校验失败:」前缀）
    ///
    /// 上游 `doCheckSource` 起始 `removeErrorComment()` 剥离历史错误块，失败时
    /// `addErrorComment(本次异常)` 前置，detail 取其首行；因此第三段不能取库内
    /// 历史注释（修复前带历史错误的源会显示旧文案、无注释源恒缺第三段）。
    #[test]
    fn test_compose_detail_failed_uses_current_message() {
        let outcome = CheckOutcome::failed("正文为空");
        assert_eq!(
            compose_detail(&outcome, true),
            "校验失败:正文为空 | // Error: 正文为空"
        );
    }

    /// P1-1 回归：UNCHECKABLE 无失败异常，不取库内注释
    #[test]
    fn test_compose_detail_uncheckable_has_no_comment_part() {
        assert_eq!(
            compose_detail(&CheckOutcome::uncheckable(), true),
            "无法校验:源地址不是http链接"
        );
    }

    /// P1-1 回归：无历史注释的失败源也必须有第三段（修复前恒缺）
    #[test]
    fn test_compose_detail_failed_without_stored_comment_still_has_error_part() {
        let outcome = CheckOutcome::failed("搜索链接规则为空");
        assert_eq!(
            compose_detail(&outcome, true),
            "校验失败:搜索链接规则为空 | // Error: 搜索链接规则为空"
        );
    }

    /// P3-4：关键词进程级粘滞（对齐原版全局 `CheckSource.keyword`）
    #[test]
    fn test_session_manager_keyword_sticky() {
        let manager = SourceCheckManager::default();
        assert_eq!(manager.keyword(), "我的");
        manager.set_keyword("自定义");
        assert_eq!(manager.keyword(), "自定义");
        // 会话开关不影响粘滞值
        let (token, _) = manager.try_start().expect("首次应成功");
        manager.finish(&token);
        assert_eq!(manager.keyword(), "自定义");
    }

    /// P2-3：会话守卫在正常 drop 与 panic 展开时都释放会话
    #[test]
    fn test_session_guard_releases_on_drop() {
        let manager = Arc::new(SourceCheckManager::default());
        let (token, _) = manager.try_start().expect("首次应成功");
        {
            let _guard = SessionGuard {
                manager: Arc::clone(&manager),
                token: token.clone(),
            };
            assert_eq!(manager.current_token().as_deref(), Some(token.as_str()));
        }
        assert!(
            manager.current_token().is_none(),
            "guard drop 应释放会话（任务正常结束）"
        );
    }

    /// P2-3：任务 panic 时守卫仍释放会话，不会永久占用检验通道
    #[test]
    fn test_session_guard_releases_on_panic() {
        let manager = Arc::new(SourceCheckManager::default());
        let (token, _) = manager.try_start().expect("首次应成功");
        let panic_manager = Arc::clone(&manager);
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _guard = SessionGuard {
                manager: panic_manager,
                token,
            };
            panic!("模拟后台任务 panic");
        }));
        assert!(result.is_err(), "闭包应 panic");
        assert!(
            manager.current_token().is_none(),
            "panic 展开也必须释放会话（修复前永久占用）"
        );
    }

    /// 并发数规范化：显式配置夹逼 1~32，缺省按 CPU 夹逼 4~8
    #[test]
    fn test_normalize_check_concurrency() {
        assert_eq!(
            normalize_check_concurrency(Some(0)),
            default_check_concurrency()
        );
        assert_eq!(normalize_check_concurrency(Some(2)), 2);
        assert_eq!(normalize_check_concurrency(Some(6)), 6);
        assert_eq!(
            normalize_check_concurrency(Some(999)),
            CHECK_CONCURRENCY_HARD_MAX
        );
        let fallback = default_check_concurrency();
        assert!((CHECK_CONCURRENCY_MIN..=CHECK_CONCURRENCY_MAX).contains(&fallback));
        assert_eq!(normalize_check_concurrency(None), fallback);
    }

    #[test]
    fn test_parse_bool_defaults() {
        assert!(parse_bool(Some("true".to_string()), false));
        assert!(parse_bool(Some("1".to_string()), false));
        assert!(!parse_bool(Some("false".to_string()), true));
        assert!(!parse_bool(Some("0".to_string()), true));
        assert!(parse_bool(None, true));
        assert!(!parse_bool(Some("weird".to_string()), false));
    }

    #[test]
    fn test_session_manager_single_session_and_stop() {
        let manager = SourceCheckManager::default();
        assert!(manager.current_token().is_none());
        let (token, _) = manager.try_start().expect("首次应成功");
        assert_eq!(manager.current_token().as_deref(), Some(token.as_str()));
        assert!(manager.try_start().is_none(), "单会话约束");
        assert!(!manager.is_cancelled(&token));
        assert!(manager.stop(&token));
        assert!(manager.is_cancelled(&token));
        assert!(manager.current_token().is_none());
        assert!(!manager.stop(&token), "重复停止不匹配");
        let (second, _) = manager.try_start().expect("停止后可再开");
        assert_ne!(second, token);
        // 自然结束清理
        manager.finish(&second);
        assert!(manager.current_token().is_none());
    }

    /// `failed_with_groups` 对已带前缀的消息不重复加前缀
    #[test]
    fn test_failed_with_groups_prefix_is_idempotent() {
        let outcome = CheckOutcome::failed_with_groups(
            "校验失败:源地址不可访问",
            vec!["域名失效".to_string()],
        );
        assert_eq!(outcome.message, "校验失败:源地址不可访问");
        assert_eq!(
            compose_detail(&outcome, true),
            "域名失效 | 校验失败:源地址不可访问 | // Error: 源地址不可访问"
        );
    }

    /// 批42b P2-5：流程会话变量使用识别（并行串读告警的触发条件）
    #[test]
    fn test_source_uses_flow_variables() {
        let plain = BookSource {
            book_source_url: "https://plain.example.com".to_string(),
            ..BookSource::default()
        };
        assert!(!source_uses_flow_variables(&plain));

        let mut put_source = plain.clone();
        put_source.rule_search = Some(legado_core::models::SearchRule {
            book_list: Some("@put:{kind:小说}@css:.book".to_string()),
            ..Default::default()
        });
        assert!(source_uses_flow_variables(&put_source));

        let mut get_source = plain.clone();
        get_source.rule_content = Some(legado_core::models::ContentRule {
            content: Some("@get:{kind}@css:#content@text".to_string()),
            ..Default::default()
        });
        assert!(source_uses_flow_variables(&get_source));

        // mainJs 非空 → JS 源恒视为可能使用会话变量
        let mut js_source = plain.clone();
        js_source.main_js = Some("function search() { return '[]' }".to_string());
        assert!(source_uses_flow_variables(&js_source));
    }

    /// 批42b P2-1：会话停止后写回入口必须丢弃在途结果
    ///
    /// 端到端用例（`source_check_api_test.rs`）验证 stop 后的状态；取消与
    /// 写回之间的调度窗口无法稳定制造，故守卫本身在这里做直接覆盖：
    /// 同一份源 + revision，取消状态下调用不得落库，活跃会话下必须落库
    /// （对照组证明测试具备区分力）。
    #[tokio::test]
    async fn test_write_back_skipped_when_session_cancelled() {
        use legado_core::download_manager::DownloadManager;
        use tokio::sync::Mutex;

        let db = legado_db::init_in_memory_database().expect("内存库");
        let state = Arc::new(AppState {
            db: Mutex::new(db),
            search_cancelled: Arc::new(AtomicBool::new(false)),
            download_manager: Mutex::new(DownloadManager::new(1)),
            injected_paths: Default::default(),
            legacy_review: Default::default(),
            source_check: Default::default(),
        });
        let url = "https://cancel.example.com";
        let source = BookSource {
            book_source_url: url.to_string(),
            book_source_name: "取消写回源".to_string(),
            ..BookSource::default()
        };
        let revision = {
            let db = state.db.lock().await;
            BookSourceRepository::new(db.connection())
                .insert_with_check_state(&source)
                .expect("种源");
            BookSourceCheckStateRepository::new(db.connection())
                .find_by_url(url)
                .expect("查状态")
                .expect("状态存在")
                .revision
        };
        let config = CheckConfig::default();
        let outcome = CheckOutcome::failed("校验超时");

        // 1) 会话已停止 → 丢弃
        let (token, _) = state.source_check.try_start().expect("开始会话");
        assert!(state.source_check.stop(&token));
        write_back_check_result(&state, &token, url, &revision, &outcome, 10, &config).await;
        let (status, detail) = {
            let db = state.db.lock().await;
            let state = BookSourceCheckStateRepository::new(db.connection())
                .find_by_url(url)
                .expect("查状态")
                .expect("状态存在");
            (state.status, state.detail)
        };
        assert_eq!(status, check_status::NEEDS_CHECK, "取消后不得写回");
        assert_eq!(detail, "");

        // 2) 活跃会话 → 正常写回（对照）
        let (token, _) = state.source_check.try_start().expect("重新开始会话");
        write_back_check_result(&state, &token, url, &revision, &outcome, 10, &config).await;
        let (status, detail) = {
            let db = state.db.lock().await;
            let state = BookSourceCheckStateRepository::new(db.connection())
                .find_by_url(url)
                .expect("查状态")
                .expect("状态存在");
            (state.status, state.detail)
        };
        assert_eq!(status, check_status::FAILED, "活跃会话应写回");
        assert!(detail.starts_with("校验失败:校验超时"), "detail={detail}");
    }
}
