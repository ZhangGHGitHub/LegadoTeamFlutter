//! 原版 `/searchBook` WebSocket 图书搜索通道（批2 T2-8 挂载）
//!
//! 对齐 upstream `io.legado.app.web.socket.BookSearchWebSocket` 与
//! `WebSocketServer` 的路由/鉴权语义（原版 vue 图书搜索页
//! `modules/web/src/api/api.ts` 的 `search()` 客户端为实际消费方）。
//! 我方自研 `/api/ws/search`（[`super::search_ws`]，进度消息协议）保留不动，
//! 两者协议不同、互不替代。
//!
//! # 协议逐条对照（原版依据）
//!
//! | 语义 | 原版依据 | 本实现 |
//! |---|---|---|
//! | 路径 `/searchBook`，独立端口 `port+1` | `WebSocketServer.kt:33-55` | [`super::original::legacy_ws_routes`] 挂载 |
//! | 鉴权：`Sec-WebSocket-Protocol` 子协议令牌校验（与 `/bookSourceDebug` 同一规则） | `WebSocketServer.kt:19-28`（`serve()` 对 `WEBSOCKET_ROUTES` **全部三条路径**统一校验，含 `/searchBook`）；vue 客户端 `api.ts` 的 `search()` 同样携带 `sourceApiTokenWebSocketProtocols(token)` | 复用 [`super::original`] 的 `validate_websocket_protocol` / `forbidden_response` |
//! | 建连后 10s 内未收到首包 → close 1008「认证超时」 | `BookSearchWebSocket.kt:36-47,139` | 复用 `read_first_message`（同窗口、同关闭帧） |
//! | 首包非 JSON / JSON 非对象 → close 1008「认证数据格式错误」 | `BookSearchWebSocket.kt:73-78,100-104`（`isJson` + Gson `Map<String,String>` 双检） | 复用 `parse_first_message`（Gson 宽松标量转字符串同语义） |
//! | 首包 `key` 空/空白 → send「输入不能为空」+ close 1000「Search finish」 | `BookSearchWebSocket.kt:80-86`（`R.string.cannot_empty`） | 同 |
//! | 单连接单搜索：`requestReceived` 后忽略后续消息 | `BookSearchWebSocket.kt:71` | 同（泵循环忽略客户端后续消息） |
//! | 收到 key 后每 30s 心跳 ping（payload `ping`） | `BookSearchWebSocket.kt:49-59,88-90` | 同（`interval_at` 首 tick 在 30s 后） |
//! | 搜索范围 `AppConfig.searchScope`：空=全部启用源；`名称::URL`=单源；逗号分隔=分组名列表；命中为空回落全部启用源 | `SearchScope.getBookSourceParts()`（`SearchScope.kt`）；`BookSearchWebSocket.kt:113` | [`resolve_scope_sources`]（caches `config:searchScope`，Dart `setConfig('searchScope')` 同键） |
//! | 启用书源为空 → close 1000，原因 `io.legado.app.exception.NoStackTraceException: 启用书源为空` | `SearchModel.kt` `onSearchCancel(NoStackTraceException("启用书源为空"))` + `BookSearchWebSocket.kt:130-133`（`exception?.toString()`） | 同文案（[`MSG_EMPTY_SCOPE_CANCEL`]） |
//! | 每源搜索 30s 超时；单源异常吞掉不影响其它源 | `SearchModel.kt` `withTimeout(30000L)` + `mapParallelSafe`（`FlowExtensions.kt:59-70` 逐源 catch） | 同（逐源 `timeout` + 错误收敛为空结果） |
//! | 并发度 `AppConfig.threadCount` | `SearchModel.kt` `mapParallelSafe(threadCount)` | caches `config:threadCount`（缺省 16，夹逼 1~32；对齐 ffi `DEFAULT_THREAD_COUNT`） |
//! | 结果聚合：按 key 分桶归并（equal/tags/contains/other），精准搜索开关 `precisionSearch` | `SearchModel.kt` `mergeItems` + `PreferKey.precisionSearch` 过滤 | `legado_core::search_aggregate::aggregate_search_books`（跨端单一真源，Dart/原版语义对齐）；caches `config:precisionSearch` |
//! | 搜索结束 → close 1000「Search finish」 | `BookSearchWebSocket.kt:128` | 同 |
//!
//! # 与原版/参考版的登记差异
//!
//! 1. **增量推送（参考版用户可见行为优先）**：原版每源回包后重发**全量**
//!    聚合列表（`onSearchSuccess(searchBooks)`，`BookSearchWebSocket.kt:124-126`），
//!    而 vue 前端 `setSearchBooks` 对收到的每条书籍直接 push（只对照书架去重、
//!    不对照已收结果），全量重发会在页面上产生重复条目。参考版
//!    `legado-with-MD3/.../BookSearchWebSocket.kt` 改为**只发新增书籍**
//!    （`sentBookUrls` 按 bookUrl 去重）——本实现取参考版的增量口径：消息
//!    形态不变（SearchBook JSON 数组），前端可见行为与参考版一致且无重复。
//! 2. **单连接单搜索**：原版忽略首包后的所有消息；参考版允许同连接多次搜索
//!    （每次取消上一次）。按任务口径「协议与原版保持一致」取原版（忽略后续
//!    消息）；前端每次搜索都新建连接，两口径对用户不可区分。
//! 3. **搜索范围收窄不回写**：原版 `getBookSourceParts` 会把失效分组从
//!    scope 中剔除并持久化（`SearchScope.update`）；本实现只读不回写
//!    （WS 搜索为只读通道，不产生共享设置副作用）。
//! 4. **SearchBook.tocUrl 恒为空串**：原版搜索链路的 `SearchBook.tocUrl`
//!    由规则求值填充；我方 `WebSearchResult` 无该字段（审核登记），前端
//!    搜索页跳转使用 `bookUrl`，不受影响。
//! 5. **依赖初始化失败**：原版无对应形态（App 内客户端常驻）；本实现以
//!    close 1011 + 错误消息结束（罕见路径，登记）。
//! 6. **鉴权口径**：原版对 `/searchBook` 与调试路径同一子协议令牌校验
//!    （`WebSocketServer.serve` 统一入口）；参考版 Ktor WS 端口**无任何**
//!    令牌校验（`KtorServer.kt` `startWebSocket`）。本实现按原版执行
//!    （与既有 `/bookSourceDebug`、`/rssSourceDebug` 路由一致，且内嵌
//!    vue 前端的 `search()` 客户端本来就会携带令牌子协议）。
//! 7. **并发上限与原版不同**：原版搜索线程池为 `min(threadCount,
//!    AppConst.MAX_THREAD=9)`（`SearchModel.kt`）；我方主流程搜索
//!    （`legado-ffi` `api::search`）实测否决 9 限流（单源 CPU 工作降至
//!    毫秒级后无争用必要），采用 `config:threadCount` 缺省 16、硬上限 32
//!    （runtime `max_blocking_threads=64` 匹配口径）。本 WS 接口与主流程
//!    同口径，不采用原版的 9 上限。
//! 8. **不写搜索历史**：原版 App 内搜索入口会把关键词写入搜索历史库
//!    （`SearchViewModel.kt:173` `searchKeywordDao.insert`；原版 WS 通道
//!    本身不写）；本接口为只读通道，同样不写搜索历史，无副作用。

use std::collections::HashSet;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{FromRequestParts, Request, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde_json::{json, Value};
use tokio::sync::mpsc;

use legado_core::models::{BookSource, SearchBook};
use legado_core::web_book::WebSearchResult;
use legado_core::LegadoError;
use legado_db::repository::cache_repository::CacheRepository;
use legado_db::{BookSourceRepository, Database};

use super::original::{
    close_with, forbidden_response, is_websocket_request, parse_first_message, read_first_message,
    send_text, send_then_close, validate_websocket_protocol, FirstMessage, CLOSE_INTERNAL_ERROR,
    CLOSE_NORMAL, CLOSE_POLICY_VIOLATION, CLOSE_REASON_BAD_AUTH, HEARTBEAT_INTERVAL,
    LEGADO_WS_PROTOCOL, MSG_CANNOT_EMPTY,
};
use crate::handlers::web_book::server_deps;
use crate::legacy::source_api::load_js_source_api_config;
use crate::state::AppState;

/// 原版搜索结束关闭原因（`BookSearchWebSocket.kt:31` `SEARCH_FINISH`）
const SEARCH_FINISH: &str = "Search finish";
/// 原版启用书源为空的取消原因（`SearchModel.search` →
/// `onSearchCancel(NoStackTraceException("启用书源为空"))` →
/// `exception?.toString()`，Kotlin 异常 toString 形态逐字保留）
const MSG_EMPTY_SCOPE_CANCEL: &str = "io.legado.app.exception.NoStackTraceException: 启用书源为空";
/// 搜索范围配置键（原版 `AppConfig.searchScope`；Dart `setConfig('searchScope')`
/// 经 `legado-db::app_config::CONFIG_PREFIX` 落同一 caches 键）
const CONFIG_SEARCH_SCOPE: &str = "config:searchScope";
/// 精准搜索开关（原版 `PreferKey.precisionSearch`，缺省 false）
const CONFIG_PRECISION_SEARCH: &str = "config:precisionSearch";
/// 并发度（原版 `AppConfig.threadCount`；caches `config:threadCount`）
const CONFIG_THREAD_COUNT: &str = "config:threadCount";
/// 搜索并发缺省——与主流程一致：`legado-ffi` `api::search`
/// `DEFAULT_SEARCH_CONCURRENCY`（= `config_api::DEFAULT_THREAD_COUNT`，
/// 对齐参考版 `DownloadCacheSettings.threadCount = 16`）
const DEFAULT_SEARCH_CONCURRENCY: usize = 16;
/// 搜索并发硬上限——与主流程一致：`legado-ffi` `api::search`
/// `MAX_SEARCH_CONCURRENCY`。本架构 runtime `max_blocking_threads=64`、
/// 单源约 2 个 spawn_blocking，32 并发即匹配池容量。**并非**原版
/// `AppConst.MAX_THREAD=9` 口径（原版搜索线程池 min(threadCount, 9)，
/// 主流程实测否决 9 限流，见模块文档登记差异 7）
const MAX_SEARCH_CONCURRENCY: usize = 32;
/// 单源搜索超时（原版 `SearchModel.kt` `withTimeout(30000L)`）
const PER_SOURCE_TIMEOUT: Duration = Duration::from_secs(30);
/// 单条消息大小上限：首包只是搜索关键词（正常几十字节），256 KB 已极宽裕；
/// 超限连接由 tungstenite 以 close 1009（MessageTooBig）关闭，服务端不会
/// 缓冲超限数据（默认 64 MB 上限过宽，收紧防滥用）
const WS_MAX_MESSAGE_SIZE: usize = 256 * 1024;
/// 单帧大小上限：64 KB/帧，严于消息上限；多帧拼装的消息仍允许至 256 KB
const WS_MAX_FRAME_SIZE: usize = 64 * 1024;
/// 搜索任务异常结束的关闭原因（本实现自有形态，见模块文档差异 5）
const CLOSE_REASON_SEARCH_FAILED: &str = "搜索任务异常结束";

// ─── 握手与路由入口 ─────────────────────────────────────────────────────────

/// `/searchBook`（`WebSocketServer.kt:44-46`）
///
/// 握手前检查顺序与调试路径一致：是否 WS 请求 → 子协议令牌鉴权 → 升级。
pub async fn search_book_ws(State(state): State<Arc<AppState>>, request: Request) -> Response {
    let (mut parts, _body) = request.into_parts();
    if !is_websocket_request(&parts.headers) {
        // 原版非 WS 请求落到 NanoHTTPD 默认 404（无正文）
        return StatusCode::NOT_FOUND.into_response();
    }
    let config = load_js_source_api_config(&state).await;
    if !validate_websocket_protocol(&parts.headers, &config) {
        return forbidden_response();
    }
    let ws = match WebSocketUpgrade::from_request_parts(&mut parts, &state).await {
        Ok(ws) => ws,
        Err(rejection) => return rejection.into_response(),
    };
    // 回选 `legado`（客户端恰好提供时才设置响应头；浏览器/ws 客户端均接受）；
    // 消息/帧上限收紧（首包仅关键词，见 [`WS_MAX_MESSAGE_SIZE`] 注释）
    ws.max_message_size(WS_MAX_MESSAGE_SIZE)
        .max_frame_size(WS_MAX_FRAME_SIZE)
        .protocols([LEGADO_WS_PROTOCOL])
        .on_upgrade(move |socket| handle_search_book(socket, state))
}

/// 搜索会话事件（搜索任务 → 连接泵）
enum SearchEvent {
    /// 一批新增书籍（聚合后、按 bookUrl 去重未推送过的）
    Books(Vec<SearchBook>),
    /// 搜索完成 → close 1000「Search finish」
    Finished,
    /// 取消 → close 1000 + 原因（原版 `onSearchCancel` 口径）
    Cancelled(String),
    /// 搜索任务自身失败 → close 1011 + 消息（登记差异 5）
    Failed(String),
}

// ─── 会话主流程 ─────────────────────────────────────────────────────────────

/// `/searchBook` 连接处理（`BookSearchWebSocket`）
async fn handle_search_book(mut socket: WebSocket, state: Arc<AppState>) {
    // 首包：10s 认证窗口（超时/二进制/读错误已在 read_first_message 内回写关闭帧）
    let Some(text) = read_first_message(&mut socket).await else {
        return;
    };
    // 首包只读 `key`（原版 `BookSearchWebSocket.kt:80`；`tag` 字段不读取）
    let key = match parse_first_message(&text) {
        FirstMessage::Parsed { key, .. } => key,
        FirstMessage::InvalidFormat => {
            close_with(&mut socket, CLOSE_POLICY_VIOLATION, CLOSE_REASON_BAD_AUTH).await;
            return;
        }
    };
    let key = key.unwrap_or_default();
    if key.trim().is_empty() {
        // 原版 :82-86：send「输入不能为空」+ close 1000「Search finish」
        send_then_close(&mut socket, MSG_CANNOT_EMPTY, CLOSE_NORMAL, SEARCH_FINISH).await;
        return;
    }

    // 原版 :71：requestReceived 后忽略后续消息（单连接单搜索，差异 2）
    let (tx, rx) = mpsc::unbounded_channel();
    let task = tokio::spawn(run_book_search(state, key, tx));
    pump_search_session(&mut socket, rx, task).await;
}

/// 事件泵：转发搜索结果、发送心跳、响应客户端关闭（对齐原版
/// `startHeartbeat` + `onClose` 取消语义）
async fn pump_search_session(
    socket: &mut WebSocket,
    mut rx: mpsc::UnboundedReceiver<SearchEvent>,
    task: tokio::task::JoinHandle<()>,
) {
    // interval_at 的首个 tick 在 now + period，等价于原版「收到 key 后 30s 才发首个 ping」
    let mut heartbeat = tokio::time::interval_at(
        tokio::time::Instant::now() + HEARTBEAT_INTERVAL,
        HEARTBEAT_INTERVAL,
    );
    loop {
        tokio::select! {
            biased;
            event = rx.recv() => match event {
                Some(SearchEvent::Books(books)) => {
                    let payload = Value::Array(books.iter().map(search_book_to_value).collect());
                    if send_text(socket, &payload.to_string()).await.is_err() {
                        break;
                    }
                }
                Some(SearchEvent::Finished) => {
                    close_with(socket, CLOSE_NORMAL, SEARCH_FINISH).await;
                    break;
                }
                Some(SearchEvent::Cancelled(reason)) => {
                    close_with(socket, CLOSE_NORMAL, &reason).await;
                    break;
                }
                Some(SearchEvent::Failed(message)) => {
                    close_with(socket, CLOSE_INTERNAL_ERROR, &message).await;
                    break;
                }
                // 任务未发终止事件即退出（理论不可达：run_book_search 必发其一）
                None => {
                    close_with(socket, CLOSE_INTERNAL_ERROR, CLOSE_REASON_SEARCH_FAILED).await;
                    break;
                }
            },
            incoming = socket.recv() => match incoming {
                Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                // 原版：首包后的客户端消息一律忽略（单连接单搜索）
                Some(Ok(_)) => {}
            },
            _ = heartbeat.tick() => {
                if socket
                    .send(Message::Ping(axum::body::Bytes::from_static(b"ping")))
                    .await
                    .is_err()
                {
                    break;
                }
            }
        }
    }
    // 原版 onClose：cancel() + searchModel?.close()（在途搜索随任务中止）
    task.abort();
}

// ─── 搜索执行 ───────────────────────────────────────────────────────────────

/// 搜索主流程：范围解析 → 并发逐源搜索 → 聚合增量推送 → 终止事件
async fn run_book_search(
    state: Arc<AppState>,
    key: String,
    tx: mpsc::UnboundedSender<SearchEvent>,
) {
    // 范围与配置（DB 读在锁内完成，随后立即释放 guard）
    let (sources, precision, concurrency) = {
        let db = state.db.lock().await;
        let cache = CacheRepository::new(db.connection());
        let get = |k: &str| cache.get(k).ok().flatten();
        let scope = get(CONFIG_SEARCH_SCOPE).unwrap_or_default();
        let precision = get(CONFIG_PRECISION_SEARCH)
            .as_deref()
            .map(str::trim)
            .is_some_and(|v| v == "true" || v == "1");
        let concurrency = get(CONFIG_THREAD_COUNT)
            .and_then(|v| v.trim().parse::<usize>().ok())
            .filter(|n| *n > 0)
            .map(|n| n.min(MAX_SEARCH_CONCURRENCY))
            .unwrap_or(DEFAULT_SEARCH_CONCURRENCY);
        let sources = resolve_scope_sources(&db, &scope);
        drop(db);
        (sources, precision, concurrency)
    };

    if sources.is_empty() {
        // 原版：onSearchCancel(NoStackTraceException("启用书源为空"))
        let _ = tx.send(SearchEvent::Cancelled(MSG_EMPTY_SCOPE_CANCEL.to_string()));
        return;
    }

    let deps = match server_deps(&state) {
        Ok(deps) => deps,
        Err(e) => {
            let _ = tx.send(SearchEvent::Failed(format!("抓取依赖初始化失败: {e}")));
            return;
        }
    };

    // 并发逐源搜索（原版 mapParallelSafe：单源异常吞掉、不影响其它源）
    let (batch_tx, mut batch_rx) = mpsc::unbounded_channel::<Vec<SearchBook>>();
    let semaphore = Arc::new(tokio::sync::Semaphore::new(concurrency));
    let mut join_set = tokio::task::JoinSet::new();
    for source in sources {
        let permit_sem = Arc::clone(&semaphore);
        let source_tx = batch_tx.clone();
        let deps = deps.clone();
        let key = key.clone();
        join_set.spawn(async move {
            let _permit = permit_sem.acquire().await;
            match search_one_source(&deps, &source, &key).await {
                Ok(books) if !books.is_empty() => {
                    let _ = source_tx.send(books);
                }
                // 单源失败/超时/解析异常：原版 mapParallelSafe 静默跳过
                _ => {}
            }
        });
    }
    drop(batch_tx);

    // 聚合 + 增量推送（原版 mergeItems 分桶归并；参考版 sentBookUrls 增量口径）
    let keep_other = !precision;
    let mut accumulated: Vec<SearchBook> = Vec::new();
    let mut sent_urls: HashSet<String> = HashSet::new();
    loop {
        tokio::select! {
            biased;
            batch = batch_rx.recv() => match batch {
                Some(items) => {
                    accumulated.extend(items);
                    let aggregated =
                        legado_core::search_aggregate::aggregate_search_books(
                            &accumulated,
                            &key,
                            keep_other,
                        );
                    // 参考版口径：只推 bookUrl 未推送过的新增书籍
                    let fresh: Vec<SearchBook> = aggregated
                        .into_iter()
                        .filter(|book| sent_urls.insert(book.book_url.clone()))
                        .collect();
                    if !fresh.is_empty() && tx.send(SearchEvent::Books(fresh)).is_err() {
                        break;
                    }
                }
                None => break,
            },
            joined = join_set.join_next() => {
                if let Some(Err(e)) = joined {
                    tracing::warn!("书源搜索任务异常: {e}");
                }
            }
        }
    }
    let _ = tx.send(SearchEvent::Finished);
}

/// 单源搜索（30s 超时，对齐原版 `withTimeout(30000L)`）→ SearchBook 列表
async fn search_one_source(
    deps: &legado_fetcher::deps::FetcherDeps,
    source: &BookSource,
    key: &str,
) -> legado_core::LegadoResult<Vec<SearchBook>> {
    let source_json = serde_json::to_string(source)?;
    let raw = match tokio::time::timeout(
        PER_SOURCE_TIMEOUT,
        legado_fetcher::web_book::webbook_search(deps.clone(), &source_json, key, 1),
    )
    .await
    {
        Ok(result) => result?,
        Err(_) => {
            return Err(LegadoError::Timeout(format!(
                "书源 {} 搜索超时",
                source.book_source_url
            )))
        }
    };
    let results: Vec<WebSearchResult> = serde_json::from_str(&raw)?;
    let now_millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    Ok(results
        .into_iter()
        .map(|item| search_book_from_web_result(item, source, now_millis))
        .collect())
}

/// `WebSearchResult` → 原版 `SearchBook` 形态（字段映射见实体
/// `data/entities/SearchBook.kt`；tocUrl/variable 等搜索链路无值字段登记差异 4）
fn search_book_from_web_result(
    item: WebSearchResult,
    source: &BookSource,
    time: i64,
) -> SearchBook {
    SearchBook {
        book_url: item.book_url,
        origin: if item.source_url.is_empty() {
            source.book_source_url.clone()
        } else {
            item.source_url
        },
        origin_name: source.book_source_name.clone(),
        book_type: item.book_type,
        name: item.name,
        author: item.author,
        kind: item.kind,
        cover_url: item.cover_url,
        intro: item.intro,
        word_count: item.word_count,
        latest_chapter_title: item.latest_chapter,
        // 原版默认 -1（`@ColumnInfo(defaultValue = "-1")`）
        chapter_word_count: -1,
        respond_time: -1,
        time,
        ..Default::default()
    }
}

/// `SearchBook` → 原版实体键集的 JSON（Gson 口径：null 字段省略；
/// 我方模型加法式字段 bookScore/hasReadRecord/readRecordAuthor/origins
/// 不输出，保持与原版 `SearchBook` 序列化键集一致）
fn search_book_to_value(book: &SearchBook) -> Value {
    let mut map = serde_json::Map::new();
    map.insert("bookUrl".into(), json!(book.book_url));
    map.insert("origin".into(), json!(book.origin));
    map.insert("originName".into(), json!(book.origin_name));
    map.insert("type".into(), json!(book.book_type));
    map.insert("name".into(), json!(book.name));
    map.insert("author".into(), json!(book.author));
    if let Some(kind) = book.kind.as_deref() {
        map.insert("kind".into(), json!(kind));
    }
    if let Some(cover) = book.cover_url.as_deref() {
        map.insert("coverUrl".into(), json!(cover));
    }
    if let Some(intro) = book.intro.as_deref() {
        map.insert("intro".into(), json!(intro));
    }
    if let Some(word_count) = book.word_count.as_deref() {
        map.insert("wordCount".into(), json!(word_count));
    }
    if let Some(latest) = book.latest_chapter_title.as_deref() {
        map.insert("latestChapterTitle".into(), json!(latest));
    }
    map.insert("tocUrl".into(), json!(book.toc_url));
    map.insert("time".into(), json!(book.time));
    if let Some(variable) = book.variable.as_deref() {
        map.insert("variable".into(), json!(variable));
    }
    map.insert("originOrder".into(), json!(book.origin_order));
    if let Some(text) = book.chapter_word_count_text.as_deref() {
        map.insert("chapterWordCountText".into(), json!(text));
    }
    map.insert("chapterWordCount".into(), json!(book.chapter_word_count));
    map.insert("respondTime".into(), json!(book.respond_time));
    Value::Object(map)
}

// ─── 搜索范围解析（SearchScope.getBookSourceParts 等价物）───────────────────

/// 解析搜索范围为书源列表
///
/// 原版 `SearchScope.getBookSourceParts()`（`SearchScope.kt`）：
/// - scope 空 → 全部启用源（`allEnabledPart`）；
/// - 含 `::` → 单源（`substringAfter("::")` 为书源 URL）；
/// - 其它 → 逗号分隔分组名，逐组取启用源（`getEnabledPartByGroup`）；
/// - 命中为空 → 回落全部启用源。
///
/// 结果按 bookSourceUrl 去重、`customOrder` 升序（原版 hashSet +
/// `sortedBy { it.customOrder }`）。差异 3：原版会把失效分组从 scope 剔除并
/// 持久化，本实现只读不回写。
fn resolve_scope_sources(db: &Database, scope: &str) -> Vec<BookSource> {
    let repo = BookSourceRepository::new(db.connection());
    let scope = scope.trim();
    let mut sources: Vec<BookSource> = Vec::new();
    if let Some((_, url)) = scope.split_once("::") {
        if let Ok(Some(source)) = repo.find_by_url(url.trim()) {
            sources.push(source);
        }
    } else if !scope.is_empty() {
        for group in scope.split(',').map(str::trim).filter(|g| !g.is_empty()) {
            if let Ok(group_sources) = repo.find_by_group(group) {
                sources.extend(group_sources.into_iter().filter(|s| s.enabled));
            }
        }
    }
    if sources.is_empty() {
        sources = repo.find_enabled().unwrap_or_default();
    }
    let mut seen: HashSet<String> = HashSet::new();
    sources.retain(|s| seen.insert(s.book_source_url.clone()));
    sources.sort_by_key(|s| s.custom_order);
    sources
}

// ─── 单元测试 ───────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;
    use legado_db::repository::Repository;
    use legado_db::BookSourceRepository;

    fn seed_source(db: &Database, source: BookSource) {
        BookSourceRepository::new(db.connection())
            .insert(&source)
            .unwrap();
    }

    fn source(url: &str, name: &str, group: Option<&str>, enabled: bool, order: i32) -> BookSource {
        BookSource {
            book_source_url: url.to_string(),
            book_source_name: name.to_string(),
            book_source_group: group.map(|g| g.to_string()),
            enabled,
            custom_order: order,
            ..Default::default()
        }
    }

    #[test]
    fn search_book_to_value_matches_original_key_set() {
        let book = SearchBook {
            book_url: "https://a.example/book/1".to_string(),
            origin: "https://a.example".to_string(),
            origin_name: "源甲".to_string(),
            book_type: 0,
            name: "测试书".to_string(),
            author: "作者甲".to_string(),
            kind: Some("玄幻".to_string()),
            cover_url: None,
            intro: Some("简介".to_string()),
            word_count: None,
            latest_chapter_title: Some("第1章".to_string()),
            toc_url: String::new(),
            time: 1_700_000_000_000,
            variable: None,
            origin_order: 0,
            chapter_word_count_text: None,
            chapter_word_count: -1,
            respond_time: -1,
            ..Default::default()
        };
        let value = search_book_to_value(&book);
        let map = value.as_object().unwrap();
        // 原版实体键集（Gson null 省略）：coverUrl/wordCount/variable/
        // chapterWordCountText 为 None 不输出
        let expected_keys = [
            "bookUrl",
            "origin",
            "originName",
            "type",
            "name",
            "author",
            "kind",
            "intro",
            "latestChapterTitle",
            "tocUrl",
            "time",
            "originOrder",
            "chapterWordCount",
            "respondTime",
        ];
        for key in expected_keys {
            assert!(map.contains_key(key), "缺少原版键 {key}: {value}");
        }
        // 我方加法式字段不得出现在原版 WS 消息中
        for key in ["bookScore", "hasReadRecord", "readRecordAuthor", "origins"] {
            assert!(!map.contains_key(key), "多余键 {key}: {value}");
        }
        assert_eq!(
            map.len(),
            expected_keys.len(),
            "键集应恰为原版形态: {value}"
        );
        assert_eq!(map["chapterWordCount"], json!(-1));
        assert_eq!(map["respondTime"], json!(-1));
        assert_eq!(map["bookUrl"], json!("https://a.example/book/1"));
    }

    #[test]
    fn search_book_from_web_result_maps_fields() {
        let source = source("https://a.example", "源甲", None, true, 0);
        let item = WebSearchResult {
            name: "测试书".to_string(),
            author: "作者甲".to_string(),
            book_url: "https://a.example/book/1".to_string(),
            cover_url: Some("https://a.example/cover.jpg".to_string()),
            intro: None,
            latest_chapter: Some("第1章".to_string()),
            source_url: String::new(),
            kind: None,
            word_count: None,
            book_type: 0,
        };
        let book = search_book_from_web_result(item, &source, 42);
        assert_eq!(
            book.origin, "https://a.example",
            "source_url 空时回落书源 URL"
        );
        assert_eq!(book.origin_name, "源甲");
        assert_eq!(book.latest_chapter_title.as_deref(), Some("第1章"));
        assert_eq!(book.chapter_word_count, -1);
        assert_eq!(book.respond_time, -1);
        assert_eq!(book.time, 42);
    }

    #[test]
    fn resolve_scope_empty_falls_back_to_all_enabled() {
        let db = legado_db::init_in_memory_database().unwrap();
        seed_source(&db, source("https://a.example", "甲", Some("g1"), true, 2));
        seed_source(&db, source("https://b.example", "乙", Some("g2"), true, 1));
        seed_source(&db, source("https://c.example", "丙", None, false, 0));

        let sources = resolve_scope_sources(&db, "");
        let urls: Vec<&str> = sources.iter().map(|s| s.book_source_url.as_str()).collect();
        assert_eq!(
            urls,
            vec!["https://b.example", "https://a.example"],
            "应只含启用源且按 customOrder 升序"
        );
    }

    #[test]
    fn resolve_scope_group_and_single_source() {
        let db = legado_db::init_in_memory_database().unwrap();
        seed_source(
            &db,
            source("https://a.example", "甲", Some("玄幻"), true, 0),
        );
        seed_source(
            &db,
            source("https://b.example", "乙", Some("玄幻"), true, 1),
        );
        seed_source(
            &db,
            source("https://c.example", "丙", Some("都市"), true, 2),
        );
        seed_source(
            &db,
            source("https://d.example", "丁", Some("都市"), false, 3),
        );

        // 逗号分隔分组：只取该组启用源
        let sources = resolve_scope_sources(&db, "玄幻");
        let urls: Vec<&str> = sources.iter().map(|s| s.book_source_url.as_str()).collect();
        assert_eq!(urls, vec!["https://a.example", "https://b.example"]);

        // 多分组
        let sources = resolve_scope_sources(&db, "玄幻, 都市 ");
        assert_eq!(sources.len(), 3, "都市组应过滤禁用源: {sources:?}");

        // 单源（名称::URL）
        let sources = resolve_scope_sources(&db, "任意名称::https://c.example");
        assert_eq!(sources.len(), 1);
        assert_eq!(sources[0].book_source_url, "https://c.example");

        // 分组全部失效 → 回落全部启用源
        let sources = resolve_scope_sources(&db, "不存在的分组");
        assert_eq!(sources.len(), 3);
    }

    #[test]
    fn resolve_scope_deduplicates_and_sorts() {
        let db = legado_db::init_in_memory_database().unwrap();
        seed_source(&db, source("https://a.example", "甲", Some("g1"), true, 5));
        seed_source(&db, source("https://b.example", "乙", Some("g1"), true, 1));
        // scope 重复分组名 → 同一书源命中两次 → 按 bookSourceUrl 去重；
        // 结果按 customOrder 升序（find_by_group 为分组精确匹配，
        // 单分组列不会同时命中两个分组名）
        let sources = resolve_scope_sources(&db, "g1,g1");
        let urls: Vec<&str> = sources.iter().map(|s| s.book_source_url.as_str()).collect();
        assert_eq!(urls, vec!["https://b.example", "https://a.example"]);
    }
}
