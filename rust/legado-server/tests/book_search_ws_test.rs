//! 批2 T2-8：原版 `/searchBook` WebSocket 图书搜索通道集成测试
//!
//! 协议基准：upstream `BookSearchWebSocket.kt`（10s 首包窗口、首包
//! `{key}` 解析、空 key「输入不能为空」、每源结果推送、「Search finish」
//! 关闭）与 `WebSocketServer.kt`（三条路径统一子协议令牌鉴权）。
//! 参考版 `legado-with-MD3/.../BookSearchWebSocket.kt` 的增量推送口径
//! （只发未推送过的新增书籍）为用户可见行为基准。
//!
//! 覆盖：
//! 1. 正常搜索流：关键词 → 搜索结果 JSON（原版 SearchBook 键集）→
//!    close 1000「Search finish」；
//! 2. 多源聚合：两源各回一本书 → 全部送达；
//! 3. 精准搜索：`config:precisionSearch=true` 时不命中关键词 → 无结果、
//!    正常关闭；
//! 4. 搜索范围：`config:searchScope` 分组/单源限定；
//! 5. 启用书源为空 → close 1000「io.legado.app.exception.
//!    NoStackTraceException: 启用书源为空」；
//! 6. 鉴权：缺省 required=true 无令牌/错令牌 → 403；正确令牌子协议放行；
//! 7. 首包协议：10s 无首包 → close 1008「认证超时」；非 JSON →
//!    close 1008「认证数据格式错误」；空 key → send「输入不能为空」+
//!    close 1000「Search finish」；
//! 8. 消息大小上限（审查建议 3）：超限首包（300 KB > 256 KB 消息上限）
//!    连接被关闭、服务端保持健康（新连接可正常完成搜索）。

use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use legado_core::models::rule::SearchRule;
use legado_core::models::BookSource;
use legado_db::repository::cache_repository::CacheRepository;
use legado_db::repository::Repository;
use legado_db::{BookSourceRepository, Database};
use legado_server::server::serve_web;
use tokio::net::{TcpListener, TcpStream};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::{connect_async, MaybeTlsStream, WebSocketStream};

type Ws = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// 起服串行锁：保证「端口对探测 → 交 serve_web」的窗口内无同进程竞争者
static SERVER_START_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// 测试端口对分配游标（与 `legacy_ws_test.rs` 同段；两个测试二进制由 cargo
/// 串行运行，不会互相碰撞）
static NEXT_TEST_PORT: std::sync::atomic::AtomicU16 = std::sync::atomic::AtomicU16::new(46000);

async fn wait_tcp_ready(addr: &str, attempts: usize) -> bool {
    for _ in 0..attempts {
        if TcpStream::connect(addr).await.is_ok() {
            return true;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    false
}

fn allocate_port_pair() -> Option<(TcpListener, u16)> {
    use std::sync::atomic::Ordering;
    for _ in 0..500 {
        let port = NEXT_TEST_PORT.fetch_add(2, Ordering::Relaxed);
        let ws_port = port.checked_add(1)?;
        if port >= 48000 {
            return None;
        }
        let Ok(main) = std::net::TcpListener::bind(("127.0.0.1", port)) else {
            continue;
        };
        if std::net::TcpListener::bind(("127.0.0.1", ws_port)).is_err() {
            continue;
        }
        main.set_nonblocking(true).ok()?;
        return TcpListener::from_std(main)
            .ok()
            .map(|listener| (listener, ws_port));
    }
    None
}

async fn start_server_with<F>(make_db: F) -> (String, String, tokio::task::JoinHandle<()>)
where
    F: Fn() -> Database,
{
    let _start_guard = SERVER_START_LOCK.lock().await;
    for _ in 0..20 {
        let Some((listener, ws_port)) = allocate_port_pair() else {
            panic!("测试端口段 46000..48000 已耗尽");
        };
        let port = listener.local_addr().unwrap().port();
        let http_addr = format!("127.0.0.1:{port}");
        let ws_addr = format!("127.0.0.1:{ws_port}");
        let db = make_db();
        let handle = tokio::spawn(async move {
            let _ = serve_web(listener, db).await;
        });
        if wait_tcp_ready(&http_addr, 600).await && wait_tcp_ready(&ws_addr, 100).await {
            return (http_addr, ws_addr, handle);
        }
        handle.abort();
        let _ = handle.await;
    }
    panic!("连续 20 次尝试均未能启动服务（port+1 端口持续被占用）");
}

fn new_db() -> Database {
    legado_db::init_in_memory_database().unwrap()
}

fn disable_token(db: &Database) {
    CacheRepository::new(db.connection())
        .put("config:jsSourceApiTokenRequired", "false", 0)
        .unwrap();
}

fn seed_cache(db: &Database, key: &str, value: &str) {
    CacheRepository::new(db.connection())
        .put(key, value, 0)
        .unwrap();
}

fn seed_source(db: &Database, source: BookSource) {
    BookSourceRepository::new(db.connection())
        .insert(&source)
        .unwrap();
}

async fn connect(
    url: &str,
    protocols: Option<&str>,
) -> Result<Ws, tokio_tungstenite::tungstenite::Error> {
    let mut request = url.into_client_request().unwrap();
    if let Some(protocols) = protocols {
        request.headers_mut().insert(
            "sec-websocket-protocol",
            HeaderValue::from_str(protocols).unwrap(),
        );
    }
    connect_async(request).await.map(|(ws, _resp)| ws)
}

/// 收集文本帧直至关闭帧/错误，返回 `(texts, (close_code, close_reason))`
async fn collect_until_close(mut ws: Ws) -> (Vec<String>, Option<(u16, String)>) {
    let mut texts = Vec::new();
    let mut close = None;
    while let Some(item) = ws.next().await {
        match item {
            Ok(Message::Text(text)) => texts.push(text.to_string()),
            Ok(Message::Close(frame)) => {
                if let Some(frame) = frame {
                    close = Some((u16::from(frame.code), frame.reason.to_string()));
                }
                break;
            }
            Ok(_) => {}
            Err(_) => break,
        }
    }
    (texts, close)
}

// ─── mock 源站 ──────────────────────────────────────────────────────────────

/// 启动回环 mock 源站：任意路径返回同一搜索页（书籍条目可参数化）
async fn start_mock_search_site(book_html: String) -> String {
    use axum::response::Html;
    use axum::routing::get;

    let app = axum::Router::new().fallback(get(move || async move {
        Html(format!("<html><body>{book_html}</body></html>"))
    }));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    format!("http://{addr}")
}

fn book_entry(href: &str, name: &str, author: &str) -> String {
    format!(
        r#"<div class="book"><a class="name" href="{href}">{name}</a><span class="author">{author}</span></div>"#
    )
}

fn search_rules() -> SearchRule {
    SearchRule {
        book_list: Some("@css:.book".to_string()),
        name: Some("@css:.name@text".to_string()),
        author: Some("@css:.author@text".to_string()),
        book_url: Some("@css:.name@href".to_string()),
        ..Default::default()
    }
}

fn mock_source(url: &str, name: &str, group: Option<&str>) -> BookSource {
    BookSource {
        book_source_url: url.to_string(),
        book_source_name: name.to_string(),
        book_source_group: group.map(|g| g.to_string()),
        enabled: true,
        search_url: Some(format!("{url}/search?q={{key}}")),
        rule_search: Some(search_rules()),
        ..Default::default()
    }
}

// ─── 1. 正常搜索流 ──────────────────────────────────────────────────────────

#[tokio::test]
async fn test_search_book_normal_flow_returns_books_then_finish() {
    let base = start_mock_search_site(book_entry(
        "https://src.example.com/book/1",
        "测试书",
        "作者甲",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        seed_source(&db, mock_source(&base, "mock 源", None));
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .expect("握手应成功（免令牌模式）");
    ws.send(Message::Text(
        serde_json::json!({ "key": "测试" }).to_string().into(),
    ))
    .await
    .unwrap();

    let (texts, close) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws))
        .await
        .expect("搜索应在 30s 内完成");
    assert!(!texts.is_empty(), "应收到搜索结果消息");
    // 消息为原版 SearchBook 键集的 JSON 数组
    let payload: serde_json::Value = serde_json::from_str(&texts[0]).expect("结果应为 JSON");
    let books = payload.as_array().expect("结果应为 JSON 数组");
    assert!(!books.is_empty());
    let first = &books[0];
    for key in [
        "bookUrl",
        "origin",
        "originName",
        "type",
        "name",
        "author",
        "tocUrl",
        "time",
    ] {
        assert!(first.get(key).is_some(), "缺少原版键 {key}: {first}");
    }
    assert_eq!(first["name"], "测试书");
    assert_eq!(first["originName"], "mock 源");
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    handle.abort();
}

// ─── 2. 多源聚合增量推送 ────────────────────────────────────────────────────

#[tokio::test]
async fn test_search_book_multiple_sources_all_delivered() {
    // 两个独立 mock 站点：两源各回一本书（bookUrl 不同 → 聚合后均为新增）
    let base_a = start_mock_search_site(book_entry(
        "https://src-a.example.com/book/1",
        "书甲",
        "作者甲",
    ))
    .await;
    let base_b = start_mock_search_site(book_entry(
        "https://src-b.example.com/book/2",
        "书乙",
        "作者乙",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        seed_source(&db, mock_source(&base_a, "源甲", None));
        seed_source(&db, mock_source(&base_b, "源乙", None));
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text(
        serde_json::json!({ "key": "书" }).to_string().into(),
    ))
    .await
    .unwrap();

    let (texts, close) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws))
        .await
        .expect("搜索应在 30s 内完成");
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    let mut delivered: Vec<serde_json::Value> = Vec::new();
    for text in &texts {
        let payload: serde_json::Value = serde_json::from_str(text).unwrap();
        delivered.extend(payload.as_array().unwrap().iter().cloned());
    }
    let names: Vec<String> = delivered
        .iter()
        .map(|b| b["name"].as_str().unwrap_or("").to_string())
        .collect();
    assert!(names.contains(&"书甲".to_string()), "实际: {texts:?}");
    assert!(names.contains(&"书乙".to_string()), "实际: {texts:?}");
    handle.abort();
}

// ─── 3. 精准搜索过滤 ────────────────────────────────────────────────────────

#[tokio::test]
async fn test_search_book_precision_filter_drops_non_matching() {
    let base = start_mock_search_site(book_entry(
        "https://src.example.com/book/1",
        "测试书",
        "作者甲",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        seed_cache(&db, "config:precisionSearch", "true");
        seed_source(&db, mock_source(&base, "mock 源", None));
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    // 关键词与书名/作者/分类均不命中 → 精准模式无结果
    ws.send(Message::Text(
        serde_json::json!({ "key": "不存在的关键词" })
            .to_string()
            .into(),
    ))
    .await
    .unwrap();

    let (texts, close) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws))
        .await
        .expect("搜索应在 30s 内完成");
    assert!(texts.is_empty(), "精准搜索不应推送不命中结果: {texts:?}");
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    handle.abort();
}

// ─── 4. 搜索范围 ────────────────────────────────────────────────────────────

#[tokio::test]
async fn test_search_book_scope_limits_sources() {
    let base_a = start_mock_search_site(book_entry(
        "https://src-a.example.com/book/1",
        "书甲",
        "作者甲",
    ))
    .await;
    let base_b = start_mock_search_site(book_entry(
        "https://src-b.example.com/book/2",
        "书乙",
        "作者乙",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        // 范围限定为分组「甲组」→ 只有源甲参与
        seed_cache(&db, "config:searchScope", "甲组");
        seed_source(&db, mock_source(&base_a, "源甲", Some("甲组")));
        seed_source(&db, mock_source(&base_b, "源乙", Some("乙组")));
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text(
        serde_json::json!({ "key": "书" }).to_string().into(),
    ))
    .await
    .unwrap();

    let (texts, close) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws))
        .await
        .expect("搜索应在 30s 内完成");
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    let joined = texts.join("\n");
    assert!(joined.contains("书甲"), "范围内源应参与: {texts:?}");
    assert!(!joined.contains("书乙"), "范围外源不应参与: {texts:?}");
    handle.abort();
}

#[tokio::test]
async fn test_search_book_single_source_scope() {
    let base_a = start_mock_search_site(book_entry(
        "https://src-a.example.com/book/1",
        "书甲",
        "作者甲",
    ))
    .await;
    let base_b = start_mock_search_site(book_entry(
        "https://src-b.example.com/book/2",
        "书乙",
        "作者乙",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        // 单源范围（原版 SearchScope「名称::URL」形态）
        seed_cache(&db, "config:searchScope", &format!("源乙::{base_b}"));
        seed_source(&db, mock_source(&base_a, "源甲", None));
        seed_source(&db, mock_source(&base_b, "源乙", None));
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text(
        serde_json::json!({ "key": "书" }).to_string().into(),
    ))
    .await
    .unwrap();

    let (texts, close) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws))
        .await
        .expect("搜索应在 30s 内完成");
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    let joined = texts.join("\n");
    assert!(!joined.contains("书甲"), "单源范围外不应参与: {texts:?}");
    assert!(joined.contains("书乙"), "单源范围内应参与: {texts:?}");
    handle.abort();
}

// ─── 5. 启用书源为空 ────────────────────────────────────────────────────────

#[tokio::test]
async fn test_search_book_empty_scope_cancels_with_original_message() {
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text(
        serde_json::json!({ "key": "任意" }).to_string().into(),
    ))
    .await
    .unwrap();

    let (_texts, close) = collect_until_close(ws).await;
    assert_eq!(
        close,
        Some((
            1000,
            "io.legado.app.exception.NoStackTraceException: 启用书源为空".to_string()
        ))
    );
    handle.abort();
}

// ─── 6. 鉴权（原版 WebSocketServer.serve 对全部三条路径统一校验）────────────

#[tokio::test]
async fn test_search_book_requires_token_protocol_by_default() {
    let (_http_addr, ws_addr, handle) = start_server_with(new_db).await;

    // 缺省 required=true 且未配置令牌 → 无子协议 403
    let err = connect(&format!("ws://{ws_addr}/searchBook"), None)
        .await
        .expect_err("缺令牌应被拒绝");
    match err {
        tokio_tungstenite::tungstenite::Error::Http(resp) => {
            assert_eq!(resp.status(), 403);
        }
        other => panic!("期望 403 握手失败，实际: {other}"),
    }

    // 配置令牌后：错误令牌子协议仍 403，正确令牌放行
    let (_http_addr2, ws_addr2, handle2) = start_server_with(|| {
        let db = new_db();
        seed_cache(&db, "config:jsSourceApiToken", "secret");
        db
    })
    .await;

    let err = connect(
        &format!("ws://{ws_addr2}/searchBook"),
        Some("legado, legado.token.WRONG"),
    )
    .await
    .expect_err("错误令牌应被拒绝");
    match err {
        tokio_tungstenite::tungstenite::Error::Http(resp) => {
            assert_eq!(resp.status(), 403);
        }
        other => panic!("期望 403 握手失败，实际: {other}"),
    }

    // "secret" 的 base64url（无 padding）= c2VjcmV0
    let mut ws = connect(
        &format!("ws://{ws_addr2}/searchBook"),
        Some("legado, legado.token.c2VjcmV0"),
    )
    .await
    .expect("正确令牌应放行");
    // 空 key → 「输入不能为空」+ Search finish（顺带验证首包协议）
    ws.send(Message::Text(
        serde_json::json!({ "key": "" }).to_string().into(),
    ))
    .await
    .unwrap();
    let (texts, close) = collect_until_close(ws).await;
    assert_eq!(texts, vec!["输入不能为空".to_string()]);
    assert_eq!(close, Some((1000, "Search finish".to_string())));

    handle.abort();
    handle2.abort();
}

// ─── 7. 首包协议（超时/格式/空 key）─────────────────────────────────────────

#[tokio::test]
async fn test_search_book_auth_timeout_closes_1008() {
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        db
    })
    .await;

    let ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    // 不发送任何消息：10s 认证窗口过后应收到 close 1008「认证超时」
    let (_texts, close) = tokio::time::timeout(Duration::from_secs(20), collect_until_close(ws))
        .await
        .expect("应在认证窗口后关闭");
    assert_eq!(close, Some((1008, "认证超时".to_string())));
    handle.abort();
}

#[tokio::test]
async fn test_search_book_non_json_first_message_closes_1008() {
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text("not json".to_string().into()))
        .await
        .unwrap();
    let (_texts, close) = collect_until_close(ws).await;
    assert_eq!(close, Some((1008, "认证数据格式错误".to_string())));

    // JSON 数组同样判格式错误（GSON Map<String,String> 解析失败口径）
    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text("[1,2]".to_string().into()))
        .await
        .unwrap();
    let (_texts, close) = collect_until_close(ws).await;
    assert_eq!(close, Some((1008, "认证数据格式错误".to_string())));
    handle.abort();
}

#[tokio::test]
async fn test_search_book_blank_key_sends_cannot_empty_message() {
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        db
    })
    .await;

    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .unwrap();
    ws.send(Message::Text(
        serde_json::json!({ "key": "   " }).to_string().into(),
    ))
    .await
    .unwrap();
    let (texts, close) = collect_until_close(ws).await;
    assert_eq!(texts, vec!["输入不能为空".to_string()]);
    assert_eq!(close, Some((1000, "Search finish".to_string())));
    handle.abort();
}

// ─── 8. 消息大小上限（审查建议 3）───────────────────────────────────────────

#[tokio::test]
async fn test_search_book_oversized_first_message_closes_and_server_stays_healthy() {
    let base = start_mock_search_site(book_entry(
        "https://src.example.com/book/1",
        "测试书",
        "作者甲",
    ))
    .await;
    let (_http_addr, ws_addr, handle) = start_server_with(|| {
        let db = new_db();
        disable_token(&db);
        seed_source(&db, mock_source(&base, "mock 源", None));
        db
    })
    .await;

    // 1) 超限首包（300 KB > 256 KB 消息上限，且超 64 KB 单帧上限）：
    //    连接应被关闭（close 1009 MessageTooBig 或传输层断开），不返回搜索结果
    let mut ws = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .expect("握手本身应成功（上限在读取消息阶段检查）");
    let huge = "x".repeat(300 * 1024);
    let _ = ws.send(Message::Text(huge.into())).await;
    let (texts, close) = tokio::time::timeout(Duration::from_secs(10), collect_until_close(ws))
        .await
        .expect("超限连接应在 10s 内被关闭（服务端未挂起等待）");
    assert!(
        texts.is_empty(),
        "超限首包不应返回任何搜索结果，实际: {texts:?}"
    );
    // tungstenite 对 MessageTooBig 的拒绝可能表现为 close 帧（1009）或
    // 传输层直接断开（close=None）；两者都表示连接已按上限关闭
    if let Some((code, _)) = &close {
        assert_eq!(
            *code, 1009,
            "超限消息关闭码应为 1009（MessageTooBig），实际: {close:?}"
        );
    }

    // 2) 服务端不受影响：新连接仍能正常完成一次搜索
    let mut ws2 = connect(&format!("ws://{ws_addr}/searchBook"), Some("legado"))
        .await
        .expect("超限连接关闭后服务端应保持健康");
    ws2.send(Message::Text(
        serde_json::json!({ "key": "测试" }).to_string().into(),
    ))
    .await
    .unwrap();
    let (texts2, close2) = tokio::time::timeout(Duration::from_secs(30), collect_until_close(ws2))
        .await
        .expect("正常搜索应在 30s 内完成");
    assert!(!texts2.is_empty(), "应收到搜索结果消息");
    assert_eq!(close2, Some((1000, "Search finish".to_string())));
    handle.abort();
}
