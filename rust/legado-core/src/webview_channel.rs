//! BackstageWebView DOM 执行通道（SOURCE_DIFF P1 完整 DOM WebView）
//!
//! 对齐 Kotlin `BackstageWebView.getStrResponse` 的挂起-唤醒机制：
//! Rust 解析/JS 宿主发起请求 → 生成 key 入队并阻塞等待 →
//! Flutter 订阅事件流用真实 WebView 执行 → `submit` 回传结果唤醒。
//!
//! # 语义与边界
//! - 默认超时 60s（对齐 `BackstageWebView` withTimeout）；规则级 Mode.WebJs 用 10s
//! - 无订阅者时请求方应走无头 QuickJS 回退（本模块 `has_subscribers`）
//! - 空结果允许唤醒（对齐原版 evaluateJavascript 返回 `""`/`null` 的可空语义）
//! - **边界**：DOM `document`/`window`/`result` 可用；Android 页内经原生
//!   Backstage 注入 `java`/`source`/`cache` JavascriptInterface；`cacheFirst`
//!   → `LOAD_CACHE_ELSE_NETWORK`

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::error::{LegadoError, LegadoResult};

/// 默认超时：60s（对齐 Kotlin BackstageWebView）
pub const DEFAULT_WEBVIEW_TIMEOUT: Duration = Duration::from_secs(60);

/// 规则级 Mode.WebJs / `@webjs` 超时：10s（对齐 AnalyzeRule.getWebJsResult）
pub const RULE_WEBVIEW_TIMEOUT: Duration = Duration::from_secs(10);

/// WebView 执行请求事件（推送给 Flutter 的载荷）
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WebViewRequest {
    /// 请求唯一标识（回传结果时使用）
    pub key: String,
    /// 动作：webView / webViewGetSource / webViewGetOverrideUrl
    pub action: String,
    pub html: String,
    pub url: String,
    pub js: String,
    #[serde(default)]
    pub source_regex: String,
    #[serde(default)]
    pub override_url_regex: String,
    #[serde(default)]
    pub cache_first: bool,
    #[serde(default)]
    pub delay_time: i64,
    /// 规则级 Mode.WebJs：注入 window.result，timeout 更短
    #[serde(default)]
    pub is_rule: bool,
    /// 规则级注入的 result JSON/文本（对齐 CacheManager webview_result）
    #[serde(default)]
    pub result: String,
    /// 当前 JS 执行上下文的书源 key（对齐上游 `tag=getSource()?.getKey()` 语义）
    ///
    /// 加法式字段（项 B/B1，设计文档 §2.2 G4）：Kotlin 侧非空时按 `is_rule`
    /// 同等口径注入 java/source/cache JavascriptInterface；旧端（不感知
    /// 本字段的反序列化器）经 `#[serde(default)]` 缺省为空串，兼容不破。
    #[serde(default)]
    pub source_key: String,
    /// 请求域已持有的 cookie 串（`k1=v1; k2=v2`，B4 由 Rust 侧按请求 URL 域
    /// 从 JS cookie store 取用后填入，Kotlin 侧 load 前经 CookieManager 写入）
    ///
    /// 加法式字段（项 B/B4）：同上，缺省空串兼容。
    #[serde(default)]
    pub cookie: String,
    pub created_at_ms: u64,
}

/// WebView 执行结果 + 回传元信息（批2a 加法式）
///
/// 与 [`WebViewRequest`] 的 `headers` 同批：URL 选项 `webView=true` 请求链
/// 需要重定向后的最终 URL 作为 baseUrl（对齐上游 `StrResponse.url` /
/// `priorResponse.isRedirect`），故结果通道携带 `final_url` 与 `is_redirect`。
/// 旧回传路径（`submit_webview_result` / `submit_webview_result_with_cookies`）
/// 缺省为空串 / `false`，等待方按「无元信息」处理（回退请求 URL）。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct WebViewResult {
    /// WebView 执行结果串（JS 结果 / 嗅探结果 / `[ERROR] ...` / 空串）
    pub result: String,
    /// 重定向/导航后的最终 URL（空串 = 未回传，调用方回退请求 URL）
    pub final_url: String,
    /// 是否发生重定向/页面跳转（对齐上游 `priorResponse.isRedirect`）
    pub is_redirect: bool,
}

impl WebViewResult {
    /// 仅携带结果串（旧回传语义）
    pub fn from_result(result: impl Into<String>) -> Self {
        Self {
            result: result.into(),
            final_url: String::new(),
            is_redirect: false,
        }
    }
}

enum Outcome {
    Done(WebViewResult),
}

struct Attempt {
    request: WebViewRequest,
    outcome: Mutex<Option<Outcome>>,
    cond: Condvar,
}

/// WebView 请求管理器（全局单例）
pub struct WebViewManager {
    attempts: Mutex<HashMap<String, Arc<Attempt>>>,
    subscribers: Mutex<Vec<Sender<WebViewRequest>>>,
    /// 请求级 headers（key → JSON 对象字符串，批2a 加法式字段）
    ///
    /// **为什么旁路而非 `WebViewRequest` 结构体字段**：本批 `legado-js` 由
    /// 其他线并行修改，其 `host_api/platform.rs` 以结构体字面量构造
    /// `WebViewRequest`（新增字段会破坏外部结构体字面量编译）；故 headers
    /// 按请求 key 旁路保存，由 `legado-ffi::api::webview_api::serialize_event`
    /// 合并进事件 JSON（对 Dart 侧仍是 `WebViewRequest` 事件的 `headers` 字段）。
    headers: Mutex<HashMap<String, String>>,
    seq: AtomicU64,
}

impl WebViewManager {
    fn new_leaked() -> &'static Self {
        Box::leak(Box::new(Self::new()))
    }

    fn new() -> Self {
        Self {
            attempts: Mutex::new(HashMap::new()),
            subscribers: Mutex::new(Vec::new()),
            headers: Mutex::new(HashMap::new()),
            seq: AtomicU64::new(0),
        }
    }

    fn new_key(&self) -> String {
        let seq = self.seq.fetch_add(1, Ordering::Relaxed);
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis())
            .unwrap_or(0);
        format!("webview-{ts}-{seq}")
    }

    /// 是否有 Flutter 侧订阅者（无订阅则调用方应无头回退）
    pub fn has_subscribers(&self) -> bool {
        let mut subs = self.subscribers.lock().unwrap_or_else(|e| e.into_inner());
        // 顺带清理断开的发送端
        subs.retain(|s| {
            // 空探测：不发送实际请求；用 try 无法探测，保留长度
            let _ = s;
            true
        });
        // 更可靠：广播前 retain send ok；此处仅看是否非空
        !subs.is_empty()
    }

    pub fn request(&'static self, req: WebViewRequest) -> WebViewHandle {
        self.request_inner(req, String::new())
    }

    /// 发起带逐请求 headers 的 WebView 请求（批2a 加法式）
    ///
    /// `headers` 为 JSON 对象字符串（如 `{"User-Agent":"...","Referer":"..."}`），
    /// 空串 = 无附加头。headers 先于广播写入旁路表，订阅者收到的首条事件即带
    /// `headers` 字段（`serialize_event` 合并）；请求结束/取消时清理。
    pub fn request_with_headers(
        &'static self,
        req: WebViewRequest,
        headers: String,
    ) -> WebViewHandle {
        self.request_inner(req, headers)
    }

    fn request_inner(&'static self, mut req: WebViewRequest, headers: String) -> WebViewHandle {
        let key = self.new_key();
        req.key = key.clone();
        if req.created_at_ms == 0 {
            req.created_at_ms = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as u64)
                .unwrap_or(0);
        }
        if !headers.is_empty() {
            let mut map = self.headers.lock().unwrap_or_else(|e| e.into_inner());
            map.insert(key.clone(), headers);
        }
        let attempt = Arc::new(Attempt {
            request: req.clone(),
            outcome: Mutex::new(None),
            cond: Condvar::new(),
        });
        {
            let mut attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
            attempts.insert(key, attempt.clone());
        }
        self.broadcast(req);
        WebViewHandle {
            attempt,
            manager: self,
        }
    }

    /// 读取某请求 key 的逐请求 headers JSON（无则空串）
    pub fn request_headers(&self, key: &str) -> String {
        self.headers
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(key)
            .cloned()
            .unwrap_or_default()
    }

    pub fn submit(&self, key: &str, result: &str) -> bool {
        self.finish(key, Outcome::Done(WebViewResult::from_result(result)))
    }

    /// 提交结果 + 最终 URL/重定向元信息（批2a 加法式）
    pub fn submit_with_meta(
        &self,
        key: &str,
        result: &str,
        final_url: &str,
        is_redirect: bool,
    ) -> bool {
        self.finish(
            key,
            Outcome::Done(WebViewResult {
                result: result.to_string(),
                final_url: final_url.to_string(),
                is_redirect,
            }),
        )
    }

    pub fn cancel(&self, key: &str) -> bool {
        self.finish(key, Outcome::Done(WebViewResult::default()))
    }

    fn finish(&self, key: &str, outcome: Outcome) -> bool {
        let attempt = {
            let mut attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
            attempts.remove(key)
        };
        match attempt {
            Some(attempt) => {
                // 请求结束即清理旁路 headers（防长期驻留）
                self.headers
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(key);
                let mut guard = attempt.outcome.lock().unwrap_or_else(|e| e.into_inner());
                if guard.is_none() {
                    *guard = Some(outcome);
                }
                attempt.cond.notify_all();
                true
            }
            None => false,
        }
    }

    pub fn subscribe(&self) -> Receiver<WebViewRequest> {
        let (tx, rx) = channel();
        {
            let mut subscribers = self.subscribers.lock().unwrap_or_else(|e| e.into_inner());
            subscribers.push(tx.clone());
        }
        for req in self.pending() {
            let _ = tx.send(req);
        }
        rx
    }

    pub fn pending(&self) -> Vec<WebViewRequest> {
        let attempts = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
        let mut list: Vec<WebViewRequest> = attempts
            .values()
            .filter(|a| {
                a.outcome
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .is_none()
            })
            .map(|a| a.request.clone())
            .collect();
        list.sort_by(|a, b| a.key.cmp(&b.key));
        list
    }

    fn broadcast(&self, request: WebViewRequest) {
        let mut subscribers = self.subscribers.lock().unwrap_or_else(|e| e.into_inner());
        subscribers.retain(|s| s.send(request.clone()).is_ok());
    }
}

/// 请求句柄
pub struct WebViewHandle {
    attempt: Arc<Attempt>,
    manager: &'static WebViewManager,
}

impl WebViewHandle {
    pub fn key(&self) -> &str {
        &self.attempt.request.key
    }

    /// 阻塞等待 WebView 执行结果（可空串；旧语义，丢弃元信息）
    pub fn wait(self, timeout: Duration) -> LegadoResult<String> {
        self.wait_result(timeout).map(|r| r.result)
    }

    /// 阻塞等待 WebView 执行结果 + 最终 URL/重定向元信息（批2a 加法式）
    pub fn wait_result(self, timeout: Duration) -> LegadoResult<WebViewResult> {
        let deadline = Instant::now() + timeout;
        let mut guard = self
            .attempt
            .outcome
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(outcome) = guard.as_ref() {
                let result = match outcome {
                    Outcome::Done(c) => c.clone(),
                };
                return Ok(result);
            }
            let now = Instant::now();
            if now >= deadline {
                drop(guard);
                self.manager.cancel(self.attempt.request.key.as_str());
                return Err(LegadoError::Timeout(
                    "webview execution timed out".to_string(),
                ));
            }
            let (next, _) = self
                .attempt
                .cond
                .wait_timeout(guard, deadline - now)
                .unwrap_or_else(|e| e.into_inner());
            guard = next;
        }
    }
}

static MANAGER: OnceLock<&'static WebViewManager> = OnceLock::new();

pub fn webview_manager() -> &'static WebViewManager {
    MANAGER.get_or_init(WebViewManager::new_leaked)
}

pub fn has_subscribers() -> bool {
    webview_manager().has_subscribers()
}

/// 发起并等待 WebView 执行（旧语义：仅返回结果串）
pub fn request_and_wait(req: WebViewRequest, timeout: Duration) -> LegadoResult<String> {
    let handle = webview_manager().request(req);
    handle.wait(timeout)
}

/// 发起并等待 WebView 执行，返回结果 + 最终 URL/重定向元信息（批2a 加法式）
///
/// `headers` 为逐请求请求头 JSON 对象串（空串 = 无）；调用方应在阻塞线程
/// （如 `tokio::task::spawn_blocking`）内调用本函数（内部 `Condvar` 阻塞）。
pub fn request_and_wait_with_meta(
    req: WebViewRequest,
    headers: String,
    timeout: Duration,
) -> LegadoResult<WebViewResult> {
    let handle = webview_manager().request_with_headers(req, headers);
    handle.wait_result(timeout)
}

pub fn submit_webview_result(key: &str, result: &str) -> bool {
    webview_manager().submit(key, result)
}

/// 提交结果 + 最终 URL/重定向元信息（批2a 加法式）
pub fn submit_webview_result_with_meta(
    key: &str,
    result: &str,
    final_url: &str,
    is_redirect: bool,
) -> bool {
    webview_manager().submit_with_meta(key, result, final_url, is_redirect)
}

pub fn cancel_webview_request(key: &str) -> bool {
    webview_manager().cancel(key)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    /// B1 加法式字段：旧 JSON（无 source_key/cookie）反序列化缺省为空串，兼容不破
    #[test]
    fn legacy_json_without_new_fields_deserializes() {
        let legacy = r#"{
            "key": "webview-1-0",
            "action": "webView",
            "html": "<p>x</p>",
            "url": "https://example.com",
            "js": "document.body.innerText",
            "source_regex": "",
            "override_url_regex": "",
            "cache_first": false,
            "delay_time": 0,
            "is_rule": false,
            "result": "",
            "created_at_ms": 1
        }"#;
        let req: WebViewRequest = serde_json::from_str(legacy).unwrap();
        assert_eq!(req.source_key, String::new());
        assert_eq!(req.cookie, String::new());
    }

    /// B1 加法式字段：含新字段的 JSON 往返（round-trip）保持
    #[test]
    fn new_fields_round_trip() {
        let req = WebViewRequest {
            key: "webview-2-0".into(),
            action: "webViewGetSource".into(),
            html: String::new(),
            url: "https://a.example.com".into(),
            js: String::new(),
            source_regex: "x".into(),
            override_url_regex: String::new(),
            cache_first: false,
            delay_time: 0,
            is_rule: false,
            result: String::new(),
            source_key: "https://source.example.com".into(),
            cookie: "acw_tc=1; session=2".into(),
            created_at_ms: 7,
        };
        let json = serde_json::to_string(&req).unwrap();
        assert!(json.contains("\"source_key\""));
        assert!(json.contains("\"cookie\""));
        let back: WebViewRequest = serde_json::from_str(&json).unwrap();
        assert_eq!(back, req);
    }

    #[test]
    fn submit_wakes_waiter() {
        let mgr = WebViewManager::new_leaked();
        let rx = mgr.subscribe();
        let handle = mgr.request(WebViewRequest {
            key: String::new(),
            action: "webView".into(),
            html: "<p>hi</p>".into(),
            url: "https://example.com".into(),
            js: "document.body.innerText".into(),
            source_regex: String::new(),
            override_url_regex: String::new(),
            cache_first: true,
            delay_time: 0,
            is_rule: true,
            result: "\"x\"".into(),
            source_key: String::new(),
            cookie: String::new(),
            created_at_ms: 0,
        });
        let key = handle.key().to_string();
        let waiter = thread::spawn(move || handle.wait(Duration::from_secs(5)));
        let evt = rx.recv_timeout(Duration::from_secs(2)).expect("event");
        assert_eq!(evt.key, key);
        assert!(mgr.submit(&key, "from-dom"));
        assert_eq!(waiter.join().unwrap().unwrap(), "from-dom");
    }

    fn sample_request() -> WebViewRequest {
        WebViewRequest {
            key: String::new(),
            action: "webView".into(),
            html: String::new(),
            url: "https://example.com".into(),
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
        }
    }

    /// 批2a：headers 旁路表随请求 key 保存，submit 清理；旧 request 路径恒空串
    #[test]
    fn headers_side_table_attached_and_cleared_on_finish() {
        let mgr = WebViewManager::new_leaked();
        let handle = mgr.request_with_headers(
            sample_request(),
            r#"{"User-Agent":"UA/1","Referer":"https://ref"}"#.into(),
        );
        let key = handle.key().to_string();
        assert_eq!(
            mgr.request_headers(&key),
            r#"{"User-Agent":"UA/1","Referer":"https://ref"}"#
        );
        assert!(mgr.submit(&key, "ok"));
        assert_eq!(mgr.request_headers(&key), "", "结束后 headers 必须清理");

        let plain = mgr.request(sample_request());
        let plain_key = plain.key().to_string();
        assert_eq!(mgr.request_headers(&plain_key), "", "旧路径缺省空串");
        assert!(mgr.cancel(&plain_key));
    }

    /// 批2a：submit_with_meta 回传 final_url / is_redirect，旧 wait 仍取结果串
    #[test]
    fn submit_with_meta_delivers_final_url_and_redirect_flag() {
        let mgr = WebViewManager::new_leaked();
        let handle = mgr.request(sample_request());
        let key = handle.key().to_string();
        let waiter = thread::spawn(move || handle.wait_result(Duration::from_secs(5)));
        assert!(mgr.submit_with_meta(&key, "<html>final</html>", "https://final.test/x", true));
        let res = waiter.join().unwrap().unwrap();
        assert_eq!(res.result, "<html>final</html>");
        assert_eq!(res.final_url, "https://final.test/x");
        assert!(res.is_redirect);

        // 旧 submit 路径：元信息缺省
        let handle2 = mgr.request(sample_request());
        let key2 = handle2.key().to_string();
        let waiter2 = thread::spawn(move || handle2.wait_result(Duration::from_secs(5)));
        assert!(mgr.submit(&key2, "legacy"));
        let res2 = waiter2.join().unwrap().unwrap();
        assert_eq!(res2.result, "legacy");
        assert_eq!(res2.final_url, "");
        assert!(!res2.is_redirect);
    }
}
