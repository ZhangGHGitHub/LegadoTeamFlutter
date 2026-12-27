//! JS 宿主 `java.ajax` URL 选项 `webView` / `dnsIp` 回归（quickjs 档，
//! 步骤 5 第二轮·项一）
//!
//! 对齐点（上游 `AnalyzeUrl.kt` 选项链路 + 主流程 `legado-fetcher`
//! `web_book::webview_fetch_with_rules` 语义）：
//! - `dnsIp`：自定义域名解析（逗号分隔 IP、非法段跳过、全非法回落系统
//!   DNS），请求经解析结果出网但保留原 Host 头（SNI/虚拟主机语义）；
//! - `webView=true`：经 WebView 通道同步等待回流——无订阅者（桌面/服务端/
//!   无头环境）明确报错、**不静默回退普通 HTTP**；有订阅者时 GET 直接载入、
//!   headers 剔除 `CookieJar` 标记头 / 缺 UA 补默认 / 属域 cookie 预填
//!   `WebViewRequest.cookie`；`webJs`/`webViewDelayTime` 透传；`source_key`
//!   留空；回流结果原样返回（`pre_decoded`，不再解码）；
//! - `type` 选项优先于 `webView`（对齐上游 `getStrResponseAwait` 分支次序：
//!   `type != null` 提前返回，不进 WebView）。
//!
//! Mock：本地回环 HTTP/1.1 服务（模式同 `java_ajax_analyze_url.rs`）+
//! `legado_core::webview_channel` 测试订阅者（模式同 `legado-fetcher`
//! `web_book.rs` webView 测试）。WebView 通道为全局单例：涉及订阅者状态
//! 的用例以 `WEBVIEW_TEST_LOCK` 串行。

#![cfg(feature = "quickjs")]

use std::io::{Read, Write};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use legado_js::engine::{JsEngine, QuickJsEngine};
use legado_js::host_api::current_source;
use legado_js::sandbox::SandboxConfig;

/// 与生产 `QuickJsExecutor` fresh 路径同源的引擎配置
fn production_engine() -> QuickJsEngine {
    QuickJsEngine::new(
        SandboxConfig::default()
            .with_allow_script_run(true)
            .with_memory_limit(64 * 1024 * 1024),
    )
    .expect("生产同源引擎创建失败")
}

/// 逐字节读到请求头 `\r\n\r\n`
fn read_http_head(sock: &mut std::net::TcpStream) -> Option<String> {
    let mut buf: Vec<u8> = Vec::new();
    let mut byte = [0u8; 1];
    while !buf.ends_with(b"\r\n\r\n") {
        sock.read_exact(&mut byte).ok()?;
        buf.push(byte[0]);
        if buf.len() > 65_536 {
            return None;
        }
    }
    Some(String::from_utf8_lossy(&buf).into_owned())
}

/// 本地回环服务：任意路径返回固定正文，并记录收到的完整请求头
/// （dnsIp 用例断言 Host 头保留原域名；「零请求」断言用 seen 判空）
fn spawn_recording_server(
    max_conns: usize,
    body: &'static str,
) -> (SocketAddr, Arc<Mutex<Vec<String>>>) {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
    let addr = listener.local_addr().expect("local_addr");
    let seen: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let seen_srv = Arc::clone(&seen);
    std::thread::spawn(move || {
        for stream in listener.incoming().take(max_conns) {
            let Ok(mut sock) = stream else { continue };
            let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
            let Some(head) = read_http_head(&mut sock) else {
                continue;
            };
            if let Ok(mut guard) = seen_srv.lock() {
                guard.push(head);
            }
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = sock.write_all(resp.as_bytes());
            let _ = sock.flush();
        }
    });
    (addr, seen)
}

/// WebView 通道测试串行锁（全局单例通道；测试并行下隔离订阅者状态）
static WEBVIEW_TEST_LOCK: Mutex<()> = Mutex::new(());

/// 清理 WebView 通道订阅者：广播一次哑请求促使已断开 Sender 被剔除，再取消
/// （模式同 `legado-fetcher` `web_book.rs` 同名 helper；只可在无存活
/// receiver 线程时调用——哑请求会广播给在订阅者）
fn drain_webview_subscribers() {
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

// ─── dnsIp（自定义域名解析） ───

/// `dnsIp=127.0.0.1`：`.invalid` 域名经自定义解析路由到回环服务器，
/// 且出网请求保留原 Host 头（虚拟主机/SNI 语义不丢）
#[test]
fn java_ajax_dns_ip_option_routes_to_custom_ip() {
    let (addr, seen) = spawn_recording_server(4, "dnsip-route-ok");
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.dnsip.route", || {
        let script = format!(
            r#"java.ajax("http://dnsip-route-script.invalid:{port}/page,{{\"dnsIp\":\"127.0.0.1\"}}")"#
        );
        let out = JsEngine::eval(&engine, &script)
            .expect("dnsIp 路由请求应成功（.invalid 域名经自定义解析出网）");
        assert_eq!(out, "dnsip-route-ok", "应命中回环服务器；观测: {out}");
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 1, "应恰发起一次请求；观测: {seen:?}");
        let host = seen[0]
            .lines()
            .find(|l| l.to_ascii_lowercase().starts_with("host:"))
            .unwrap_or_default();
        assert!(
            host.to_ascii_lowercase()
                .contains(&format!("dnsip-route-script.invalid:{port}")),
            "出网请求应保留原域名 Host 头: {host}"
        );
    });
}

/// `dnsIp` 非法段跳过（逗号分隔）：`"bad, 127.0.0.1"` 与合法项并存时
/// 语义保持主流程现状——跳过非法段、按合法 IP 解析
#[test]
fn java_ajax_dns_ip_option_skips_invalid_segments() {
    let (addr, seen) = spawn_recording_server(4, "dnsip-skip-ok");
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.dnsip.skip", || {
        let script = format!(
            r#"java.ajax("http://dnsip-skip-script.invalid:{port}/page,{{\"dnsIp\":\"bad, 127.0.0.1\"}}")"#
        );
        let out = JsEngine::eval(&engine, &script).expect("非法段跳过后应按合法 IP 解析成功");
        assert_eq!(out, "dnsip-skip-ok", "应命中回环服务器；观测: {out}");
        assert_eq!(seen.lock().unwrap().len(), 1, "应恰发起一次请求");
    });
}

/// `dnsIp` 全部段非法 → 空列表 → 回落系统 DNS：`.invalid` 域名确定性
/// 解析失败（不回环、不出网），请求明确报错
#[test]
fn java_ajax_dns_ip_option_all_invalid_falls_back_to_system_dns() {
    let (addr, seen) = spawn_recording_server(4, "should-not-be-hit");
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.dnsip.fallback", || {
        let script = format!(
            r#"java.ajax("http://dnsip-fallback-script.invalid:{port}/page,{{\"dnsIp\":\"not-an-ip\"}}")"#
        );
        let out = JsEngine::eval(&engine, &script)
            .expect("宿主边界应返回错误文本（[ERROR] 惯例），不抛 JS 异常");
        assert!(
            out.contains("[ERROR]"),
            "全非法 dnsIp 回落系统 DNS 后 .invalid 应解析失败报错；观测: {out}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "DNS 失败不得命中回环服务器；观测: {seen:?}"
        );
    });
}

// ─── webView（WebView 通道分流） ───

/// 无订阅者（桌面/服务端/无头环境）→ 明确报错，**不静默回退普通 HTTP**
/// （用户裁决 2026-12-26；回环服务器零请求）
#[test]
fn java_ajax_webview_option_without_subscriber_errors_without_fallback() {
    let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    drain_webview_subscribers();
    assert!(!legado_core::webview_channel::has_subscribers());

    let (addr, seen) = spawn_recording_server(4, "should-not-be-hit");
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.webview.no-subscriber", || {
        let script = format!(r#"java.ajax("http://127.0.0.1:{port}/page,{{\"webView\":true}}")"#);
        let out = JsEngine::eval(&engine, &script)
            .expect("宿主边界应返回错误文本（[ERROR] 惯例），不抛 JS 异常");
        assert!(
            out.contains("[ERROR]")
                && out.contains("webView=true")
                && out.contains("无 WebView 通道订阅者"),
            "错误文案应说明 webView 选项要求与失败原因；观测: {out}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "不得静默回退普通 HTTP（回环服务器零请求）"
        );
    });
}

/// 有订阅者（GET）：经 WebView 通道回流——结果原样返回（不再解码）；
/// 不发普通 HTTP；事件字段（action/url/html/js/delay_time/is_rule/
/// source_key/cookie）与 headers 处理（剔除 `CookieJar` 标记头、透传
/// 显式头、缺 UA 补默认）对齐主流程
#[test]
fn java_ajax_webview_option_routes_channel_with_headers_and_meta() {
    let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    drain_webview_subscribers();

    let (addr, seen) = spawn_recording_server(4, "http-should-not-be-hit");
    let port = addr.port();
    // 属域 cookie 预写：应经 `WebViewRequest.cookie` 预填（CookieManager
    // 写侧语义；headers 注入由 cookie_store 统一处理，此处只断言事件字段）
    let page_url = format!("http://127.0.0.1:{port}/page");
    legado_js::host_api::cookie_store::set_cookie(&page_url, "p5r2_wv", "wv-val");

    let rx = legado_core::webview_channel::webview_manager().subscribe();
    let receiver = std::thread::spawn(move || {
        let evt = rx
            .recv_timeout(Duration::from_secs(5))
            .expect("应收到 webView 事件");
        let headers = legado_core::webview_channel::webview_manager().request_headers(&evt.key);
        let hit = legado_core::webview_channel::submit_webview_result_with_meta(
            &evt.key,
            "<html>script-webview-result</html>",
            "https://final.script.test/redirected",
            true,
        );
        (evt, headers, hit)
    });

    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.webview.get", || {
        let script = format!(
            r#"java.ajax("http://127.0.0.1:{port}/page,{{\"webView\":true,\"webJs\":\"document.title\",\"webViewDelayTime\":1500,\"headers\":{{\"CookieJar\":\"1\",\"X-Custom\":\"v1\"}}}}")"#
        );
        let out = JsEngine::eval(&engine, &script).expect("webView 通道请求应成功（有订阅者）");
        // pre_decoded：回流结果原样返回，不再解码/不执行 bodyJs
        assert_eq!(
            out, "<html>script-webview-result</html>",
            "WebView 回流结果应原样返回；观测: {out}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "webView GET 分支不得发普通 HTTP 请求（不静默回退）"
        );
    });

    let (evt, headers_json, hit) = receiver.join().unwrap();
    assert!(hit, "submit 应命中进行中请求");
    assert_eq!(evt.action, "webView");
    assert_eq!(evt.url, format!("http://127.0.0.1:{port}/page"));
    assert_eq!(evt.html, "", "GET 分支 html 应为空（直接载入 URL）");
    assert_eq!(evt.js, "document.title", "webJs 选项应透传");
    assert_eq!(evt.delay_time, 1500, "webViewDelayTime 选项应透传");
    assert!(!evt.is_rule, "URL 选项路径 is_rule 恒 false");
    assert!(
        evt.source_key.is_empty(),
        "source_key 必须留空（防 Android 按非空规则额外注入 JS 接口）"
    );
    assert!(
        evt.cookie.contains("p5r2_wv=wv-val"),
        "属域 JS cookie 应预填 WebViewRequest.cookie: {}",
        evt.cookie
    );

    let headers: serde_json::Value =
        serde_json::from_str(&headers_json).expect("headers 应为 JSON 对象串");
    let obj = headers.as_object().expect("headers 应为 JSON 对象");
    assert!(
        !obj.keys().any(|k| k.eq_ignore_ascii_case("cookiejar")),
        "CookieJar 标记头必须剔除（不得经 loadUrl 附加头外泄）: {headers}"
    );
    assert_eq!(
        headers["X-Custom"], "v1",
        "显式 headers 选项应透传: {headers}"
    );
    assert!(
        headers["User-Agent"]
            .as_str()
            .is_some_and(|s| !s.is_empty()),
        "缺 UA 时应补进程默认 UA: {headers}"
    );

    legado_js::host_api::cookie_store::clear_cookies(&page_url);
    drain_webview_subscribers();
}

/// `type` 选项优先于 `webView`：`type=hex` 时走普通请求 + hex 输出，
/// 不进 WebView（无订阅者也不报错——对齐上游 `type != null` 提前返回）
#[test]
fn java_ajax_type_option_takes_priority_over_webview() {
    let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    drain_webview_subscribers();
    assert!(!legado_core::webview_channel::has_subscribers());

    let (addr, seen) = spawn_recording_server(4, "OK");
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.webview.type-priority", || {
        let script = format!(
            r#"java.ajax("http://127.0.0.1:{port}/hex,{{\"webView\":true,\"type\":\"hex\"}}")"#
        );
        let out =
            JsEngine::eval(&engine, &script).expect("type 优先于 webView：应走普通请求路径成功");
        assert_eq!(out, "4f4b", "'OK' 的 hex 编码（type 分支）；观测: {out}");
        assert_eq!(seen.lock().unwrap().len(), 1, "应恰发起一次普通请求");
    });
}
