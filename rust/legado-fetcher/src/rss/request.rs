//! RSS 列表请求构造与响应结构（批15a 骨架）
//!
//! 对齐原版 `Rss.getArticlesAwait`（`Rss.kt:39-84`）的请求段：
//!
//! ```text
//! AnalyzeUrl(sortUrl, page = page, key = key, baseUrl = rssSource.sourceUrl,
//!            source = rssSource, ...)  →  getStrResponseAwait()
//! ```
//!
//! 与书源共用同一套请求语义：
//! - 源静态 `header`（JSON map）→ 请求头；`enabledCookieJar == true` 时补内部
//!   标记头（复用 [`crate::web_book::apply_cookie_jar_marker_by_flag`]，单一实现，
//!   标记头在 `legado-net` 发送前剥离、绝不出网）；
//! - URL 模板 / `page` / `key` / urlOption header 由 [`AnalyzeUrl`] 解析
//!   （urlOption header 覆盖源同名 header，对齐原版 `AnalyzeUrl` 的 putAll 顺序）；
//! - **`proxy` 是代理配置而非 HTTP 头**：上游 `AnalyzeUrl` 把源 header 中的
//!   `proxy` 键提取到独立字段后删除（`AnalyzeUrl.kt:142-146`），发送时经
//!   `getProxyClient(proxy)` 派生代理客户端。步骤 5 第二轮起本模块与书源/
//!   搜索路径同口径：经 [`crate::web_book::take_proxy_option`] 提取（URL 选项
//!   `proxy` 优先、源 header `proxy` 键次之）并由
//!   [`crate::web_book::strip_proxy_header`] 剔除伪头（大小写不敏感），
//!   既保证代理生效、也保证凭据绝不出网；
//! - **字符集**：普通分支发送走 [`crate::web_book::send_http_raw_with_client`]
//!   （内部汇聚 [`crate::analyze_request::send_raw`]，兼消费 dnsIp/proxy/
//!   retry/followRedirects/`$timeout`）取原始字节，再经
//!   [`crate::web_book::decode_web_response`] 四级解码（显式 Charset →
//!   `Content-Type` → HTML meta → chardetng 统计探测），与书源抓取链/搜索链
//!   同口径；改前仅认 `Content-Type` charset、缺省 lossy UTF-8，GBK 源乱码
//!   （2026-10-26 审查 P1-3）；
//! - **地址选项（步骤 5 第二轮）**：urlRule 尾部 `,{json}` 高级请求选项
//!   （webView/webJs/webViewDelayTime/bodyJs/dnsIp/proxy）在
//!   [`fetch_list`] 消费——分支次序与书源/搜索路径一致（data URI 与 `type`
//!   优先于 webView）；列表与正文（`content.rs`）共用本函数，一处接线两处
//!   生效；
//! - **源级限流**：每次请求前经 [`RssRateLimit`] 取 `RssSource.concurrentRate`
//!   许可（复用书源 [`crate::rate_limit::RateLimiterRegistry`] 的 limiter map
//!   与固定窗口语义，对齐上游 `AnalyzeUrl` 内 `ConcurrentRateLimiter`
//!   `AnalyzeUrl.kt:129,449`）；空/`"0"`/非法不限流（2026-10-26 审查 P1-1）；
//! - 发送经 [`crate::analyze_request::send_raw`]，`followRedirects` / `retry`
//!   语义与书源搜索、正文一致（`data:` URI 亦沿用该模块的本地解码短路）；
//! - **登录头同源门控**（2026-10-26 审查 P1-2）：`loginHeader_<url>` 仅在
//!   请求 URL 与 `sourceUrl` 同源（scheme + host + port）时合并；跨域
//!   `nextUrl` / 分类 `sortUrl` 绝不携带登录凭据，见 [`is_same_origin`]。
//!
//! 批15b 起在此扩展：`sortUrl` 分类解析、`ruleNextPage` 分页、`loginCheckJs`。

use std::collections::HashMap;

use legado_core::models::RssSource;
use legado_core::{LegadoError, LegadoResult};
use legado_net::LegadoClient;
use legado_parser::AnalyzeUrl;

use crate::js_adapter::sanitize_js_lib_for_quickjs;
use crate::rate_limit::RateLimiterRegistry;
use crate::web_book::BodyJsContext;

/// 列表请求响应（正文 + 最终 URL + 状态码）
///
/// `final_url` 对齐原版 `StrResponse.url`（重定向后的最终地址），批15b 起
/// 供 `ruleNextPage` 相对路径拼装与 `checkRedirect` 使用。
/// `body` 已按四级字符集探测解码（与书源抓取链同口径）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RssListResponse {
    /// 响应正文（已解码）
    pub body: String,
    /// 重定向后的最终 URL
    pub final_url: String,
    /// HTTP 状态码
    pub status: u16,
}

/// 单次 RSS 请求的源级限流上下文（`concurrentRate` 空/非法即放行）
///
/// 复用书源 [`RateLimiterRegistry`]：key 为源 URL、窗口语义与书源一致；
/// 对齐上游 `AnalyzeUrl` 构造时持有的 `ConcurrentRateLimiter(source)`
/// （`AnalyzeUrl.kt:129`），每次 `getStrResponseAwait` 前 `withLimit`
/// （`AnalyzeUrl.kt:449`）。RSS 列表/正文的每一次网络请求（含正文分页）
/// 都必须先 `acquire`，避免与书源抢同一站点的配额。
#[derive(Clone, Copy)]
pub struct RssRateLimit<'a> {
    /// 进程级（宿主注入）限流注册表
    pub registry: &'a RateLimiterRegistry,
    /// 源 URL（limiter 键）
    pub source_url: &'a str,
    /// 源 `concurrentRate` 原始字符串
    pub concurrent_rate: Option<&'a str>,
}

impl<'a> RssRateLimit<'a> {
    /// 由 RSS 源构造限流上下文
    pub fn new(registry: &'a RateLimiterRegistry, source: &'a RssSource) -> Self {
        Self {
            registry,
            source_url: &source.source_url,
            concurrent_rate: source.concurrent_rate.as_deref(),
        }
    }

    /// 等待访问许可（超限时按固定窗口等待）
    pub async fn acquire(&self) {
        self.registry
            .acquire_by_source(self.source_url, self.concurrent_rate)
            .await;
    }
}

/// 源静态 header（JSON map）→ 请求头（含 CookieJar 写侧门控标记）
///
/// 对齐原版 `BaseSource.getHeaderMap()`：仅解析源静态 `header` 字段，
/// 不含登录头（等价原版 `Rss.kt:56` 构造 AnalyzeUrl 时的
/// `hasLoginHeader = false`）；登录头由 [`source_headers_with_login`]
/// 在**同源门控通过后**合并。
///
/// header 非法 JSON 时按空处理（与书源 `parse_source_headers` 同口径）；
/// `enabledCookieJar == Some(true)` 补 [`legado_net::COOKIE_JAR_HEADER`] 标记，
/// 只补不覆盖（源显式配置同名头时不重复写入）。
pub fn source_headers(source: &RssSource) -> Option<HashMap<String, String>> {
    source_headers_with_login(source, None)
}

/// 源静态 header + 登录头合并（批15b）
///
/// 对齐书源版 `RealBookSourceFetcher::parse_source_headers`
/// （`web_book.rs:955-988`）：
/// 1. 先解析源静态 `header`；
/// 2. 再合并 `loginHeader_<sourceUrl>`（覆盖同名键，对齐原版 `putAll` 顺序）；
/// 3. 最后补 CookieJar 写侧门控标记（只补不覆盖）。
///
/// **同源门控（2026-10-26 审查 P1-2）**：`login_header_json` 由调用方
/// 按 [`is_same_origin`] 判定后再传入（跨域 `nextUrl` 传 `None`），
/// 本函数自身不再判断目标站点——保证「登录头只在源自身站点出网」。
///
/// **已登记超集**：原版 `Rss.kt:56` 构造 `AnalyzeUrl` 时传
/// `hasLoginHeader = false`，即 RSS 列表请求不合并登录头；批15b 按任务
/// 要求合并（登录后列表请求需携带登录态），且收敛为**仅同源附加**
/// （跨域不外发），差异登记于 `docs/API_CONTRACT.md` §2.5 批15b 注。
pub fn source_headers_with_login(
    source: &RssSource,
    login_header_json: Option<&str>,
) -> Option<HashMap<String, String>> {
    let mut headers: HashMap<String, String> = source
        .header
        .as_deref()
        .and_then(|raw| serde_json::from_str::<HashMap<String, String>>(raw).ok())
        .unwrap_or_default();

    if let Some(raw) = login_header_json {
        if let Ok(login_headers) = serde_json::from_str::<HashMap<String, String>>(raw) {
            // 登录头覆盖源同名 header（对齐原版 loginHeader putAll 在后）
            headers.extend(login_headers);
        }
    }

    crate::web_book::apply_cookie_jar_marker_by_flag(&mut headers, source.enabled_cookie_jar);

    if headers.is_empty() {
        None
    } else {
        Some(headers)
    }
}

/// 判断请求 URL 与源 URL 是否同源（scheme + host + port 全等）
///
/// 登录凭据（`loginHeader_<url>` 中的 Authorization/Cookie 等）只允许发往
/// 源自身站点：RSS `ruleNextPage` / 分类 `sortUrl` 可以指向第三方域名，
/// 跨域请求一律不附加登录头（2026-10-26 审查 P1-2，收敛方向对齐原版
/// `Rss.kt:56 hasLoginHeader = false`）。
///
/// 端口按 scheme 默认值归一（`http` → 80、`https` → 443），显式写默认端口
/// 与省略端口视为同源；scheme/host 大小写不敏感。无法解析为绝对 URL
/// （`data:` URI、相对路径、畸形串）时返回 `false`——宁可不发凭据。
pub fn is_same_origin(request_url: &str, source_url: &str) -> bool {
    match (origin_of(request_url), origin_of(source_url)) {
        (Some(a), Some(b)) => a == b,
        _ => false,
    }
}

/// 提取 `(scheme, host, 有效端口)`；scheme/host 小写归一
fn origin_of(url: &str) -> Option<(String, String, u16)> {
    let url = url.trim();
    let sep = url.find("://")?;
    let scheme = url[..sep].to_ascii_lowercase();
    let rest = &url[sep + 3..];
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    // 丢弃 userinfo（`user:pass@host:port`）
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    if host_port.is_empty() {
        return None;
    }
    let (host, port_str) = if let Some(after_bracket) = host_port.strip_prefix('[') {
        // IPv6 字面量：`[::1]:8080`
        let close = after_bracket.find(']')?;
        (
            host_port[..close + 2].to_string(),
            host_port[close + 2..].strip_prefix(':'),
        )
    } else {
        match host_port.rsplit_once(':') {
            Some((h, p)) => (h.to_string(), Some(p)),
            None => (host_port.to_string(), None),
        }
    };
    if host.is_empty() {
        return None;
    }
    let port = match port_str {
        Some(p) if !p.is_empty() => p.parse::<u16>().ok()?,
        _ => match scheme.as_str() {
            "http" => 80,
            "https" => 443,
            // 其他 scheme 未显式给端口时无法定义默认值 → 不同源
            _ => return None,
        },
    };
    Some((scheme, host.to_ascii_lowercase(), port))
}

/// 构造列表请求（对齐原版 `AnalyzeUrl(sortUrl, page, key, baseUrl = sourceUrl)`）
///
/// `page` / `key` 在批15a 均可为 `None`（默认解析无分页、无搜索）。
pub fn build_list_analyze_url(
    sort_url: &str,
    page: Option<u32>,
    key: Option<&str>,
    base_url: &str,
    headers: Option<HashMap<String, String>>,
) -> AnalyzeUrl {
    AnalyzeUrl::new(sort_url, key, page, base_url, headers)
}

/// 发送列表/正文请求并校验 HTTP 状态
///
/// **行为登记（审查 P2-1）**：上游 `Rss.getArticlesAwait`（`Rss.kt:47-84`）
/// 取到 `StrResponse` 后**不校验状态码**，直接把 `res.body` 交给
/// `RssParserByRule.parseXML`；本实现保留既有的非 2xx 报错（比上游更严格，
/// 避免把错误页当正文解析），登记为差异而非「对齐上游」。webView 分支无
/// HTTP 状态码，取 200（搜索路径先例，上游 BackstageWebView 构造 200 响应）。
///
/// **限流（审查 P1-1）**：发送前先经 `rate_limit` 取源级许可（对齐上游
/// `AnalyzeUrl.getStrResponseAwait` 的 `concurrentRateLimiter.withLimit`）；
/// 正文分页的每一次请求也走本函数，故同样受限。
///
/// **字符集（审查 P1-3）**：普通分支取字节后经
/// [`crate::web_book::decode_web_response`] 四级解码（显式 charset →
/// `Content-Type` → HTML meta → 统计探测），不再只认响应头 charset；
/// webView 分支结果已是解码后字符串，跳过四级解码（防二次解码乱码）。
///
/// **地址选项（步骤 5 第二轮）**：分支次序与书源/搜索路径一致——data URI
/// 与 `type` 选项优先于 webView；`webView=true`（且无 `type`、非 data URI）
/// → [`crate::web_book::webview_fetch`] WebView 回流通道（等待上限 60s，
/// 无订阅者/`[ERROR]`/空结果/超时 → 明确错误、不静默回退，用户裁决
/// 2026-12-26）；其余普通分支经
/// [`crate::web_book::send_http_raw_with_client`] 发送（消费 proxy/dnsIp/
/// retry/followRedirects/`$timeout`），解码后 [`crate::web_book::
/// apply_body_js_option_with`] 执行 bodyJs——`body_js_context` 参数携带 RSS
/// 源绑定面（上游 RSS 请求传 `source = rssSource`，`Rss.kt:47-56,171-214`；
/// 由 [`rss_body_js_context`] 构造：`source`/jsLib/setup 脚本/`infoMap`
/// null 绑定可见，`book` 不注入），`None`（bodyJs 未配置）回落缺省执行器
/// 口径（key/page/baseUrl/cookie/result 绑定可用）。
///
/// `proxy` 接线对齐上游 `AnalyzeUrl.getClient()` → `getProxyClient(proxy)`：
/// 经 [`crate::web_book::take_proxy_option`] 提取（URL 选项 `proxy` 优先、
/// 源 header `proxy` 键次之——升级改前「仅认 URL 选项」口径）并剔除伪头，
/// 代理 URL 存在时本次请求改由 [`LegadoClient::with_proxy`] 派生的客户端
/// 发送（共享 CookieStore / 持久化后端；按请求派生、无跨请求缓存，RSS 列表
/// 请求频次低，成本可接受）。
pub async fn fetch_list(
    client: &LegadoClient,
    analyze_url: &AnalyzeUrl,
    source_headers: Option<HashMap<String, String>>,
    rate_limit: RssRateLimit<'_>,
    body_js_context: Option<BodyJsContext>,
) -> LegadoResult<RssListResponse> {
    let mut headers = merge_request_headers(analyze_url, source_headers);
    // 步骤 5 第二轮（批2C 同口径）：`proxy` 是代理配置而非 HTTP 头——提取
    // 代理配置并剔除伪头（大小写不敏感），防代理凭据随普通 HTTP 头外泄
    let proxy = crate::web_book::take_proxy_option(analyze_url, &mut headers);
    crate::web_book::strip_proxy_header(&mut headers);
    // WebView 路径请求头快照（与书源/搜索路径同序）：仅显式请求头
    let webview_headers = headers.clone();
    let headers_opt = if headers.is_empty() {
        None
    } else {
        Some(headers)
    };

    // [AnalyzeUrl.kt:449] 每次请求前取 concurrentRate 许可
    rate_limit.acquire().await;

    // 步骤 5 第二轮：webView 分支（data URI 与 `type` 已优先排除）
    if analyze_url.use_web_view()
        && analyze_url.response_type().is_none()
        && !analyze_url.is_data_uri()
    {
        let fetched = crate::web_book::webview_fetch(
            analyze_url,
            &webview_headers,
            headers_opt,
            client,
            proxy.as_deref(),
            legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT,
        )
        .await?;
        return Ok(RssListResponse {
            body: fetched.body,
            final_url: fetched.final_url,
            // WebView 分支无 HTTP 状态码：取 200（搜索路径先例）
            status: 200,
        });
    }

    // 普通分支（含 data URI / `type` / 无选项）：原始字节汇聚点发送
    let response = crate::web_book::send_http_raw_with_client(
        client,
        analyze_url,
        headers_opt,
        proxy.as_deref(),
    )
    .await?;

    if !response.is_success() {
        return Err(LegadoError::Network(format!(
            "获取 RSS 内容失败: HTTP {}（{}）",
            response.status,
            analyze_url.url()
        )));
    }

    // 四级解码与书源抓取链/搜索链同一实现（显式 charset 最高优先）
    let body = crate::web_book::decode_web_response(
        &response.body,
        &response.headers,
        analyze_url.charset(),
    );
    // 步骤 5 第二轮：bodyJs 响应解码后执行（`type` 非空时函数内守卫不执行）；
    // body_js_context 携带 RSS 源绑定面（见 [`rss_body_js_context`]）
    let body = crate::web_book::apply_body_js_option_with(body, analyze_url, body_js_context)?;

    Ok(RssListResponse {
        body,
        final_url: response.url,
        status: response.status,
    })
}

/// RSS bodyJs 上下文尾挂绑定：上游 evalJS 对 RSS 请求把 `infoMap` 绑定为
/// **null**（「可见的 null」）
///
/// 上游 `Rss.getArticlesAwait` / `Rss.getContentResponse` 构造 `AnalyzeUrl`
/// 时不传 `infoMap` 构造参数（`Rss.kt:47-56,171-214`；缺省
/// `AnalyzeUrl.kt:97` `private val infoMap: MutableMap<String, String>? =
/// null`），但 `evalJS` 绑定表仍执行 `bindings["infoMap"] = infoMap`
/// （`AnalyzeUrl.kt:411`）——Rhino `ScriptBindings.put` 对 null 值定义
/// 「可见的 null」绑定（`ScriptBindings.kt` `operator fun set` →
/// `Context.javaToJS(null)`），即 RSS bodyJs 中 `infoMap` 可见且值为 null。
/// 规则上下文（`AnalyzeRule`）不绑定 infoMap（`AnalyzeRule.kt:898-914`），
/// 故共享的 [`crate::source_setup::rss_source_js_setup_script`] 保持不变，
/// 本绑定仅由 [`rss_body_js_context`] 尾挂到 bodyJs 上下文的 setup 脚本。
const RSS_BODY_JS_INFO_MAP_NULL_BINDING: &str = "globalThis.infoMap = null;\n";

/// 构造 RSS 请求的 bodyJs 书源上下文（变量对齐上游 evalJS 绑定面）
///
/// 上游 RSS 请求构造 `AnalyzeUrl` 时传 `source = rssSource`
/// （列表 `Rss.kt:47-56`、正文 `Rss.kt:171-214`），`AnalyzeUrl.evalJS`
/// （`AnalyzeUrl.kt:395-424`）为 bodyJs 提供：`source`（RssSource 实例，
/// 字段 + BaseSource 方法）、`infoMap`（null，见
/// [`RSS_BODY_JS_INFO_MAP_NULL_BINDING`]）、`baseUrl`/`cookie`/`cache`/
/// `page`/`key`/`result`；jsLib 定义的函数经 `SharedJsScope.getScope(jsLib)`
/// 可见（`BaseSourceExtensions.kt:13-15`）。`book` 绑定为
/// `ruleData as? Book`（`AnalyzeUrl.kt:405`）——RSS 请求 ruleData 为
/// `RuleData()`/rssArticle（非 Book），绑定无书籍数据，本实现同样不为
/// RSS 提供 `book` 变量。
///
/// 本函数为 [`crate::web_book::apply_body_js_option_with`] 构造同一绑定面：
/// - `source_tag` = `source.source_url`（与 RSS 规则执行引擎 tag 同口径，
///   `content.rs::analyze_content_page`）；
/// - `js_lib` = sanitize 后的 `source.js_lib`（与
///   [`sanitize_js_lib_for_quickjs`] 同口径）；
/// - `setup_script` = 调用方已构造的
///   [`crate::source_setup::rss_source_js_setup_script`] 输出 + 尾挂
///   infoMap null 绑定（bodyJs 配置时 bodyJs 引擎与规则引擎不再共享同一
///   引擎缓存条目——缓存键含 setup_script 相等匹配，legado-js
///   `engine_cache::Entry::matches`；仅 bodyJs 配置时发生，成本可接受）；
/// - `book`/`speak_text`/`speak_speed` = `None` 不注入。
///
/// bodyJs 未配置时返回 `None`（与书源 `web_book::body_js_context` 同一
/// 守卫口径，调用方短路）→ 缺省执行器，行为与改动前完全一致。
pub(crate) fn rss_body_js_context(
    source: &RssSource,
    setup_script: Option<&str>,
    analyze_url: &AnalyzeUrl,
) -> Option<BodyJsContext> {
    if analyze_url
        .body_js()
        .map(str::trim)
        .unwrap_or("")
        .is_empty()
    {
        return None;
    }
    Some(BodyJsContext {
        source_tag: source.source_url.clone(),
        js_lib: source.js_lib.as_deref().map(sanitize_js_lib_for_quickjs),
        setup_script: Some(match setup_script {
            Some(script) => format!("{script}\n{RSS_BODY_JS_INFO_MAP_NULL_BINDING}"),
            None => RSS_BODY_JS_INFO_MAP_NULL_BINDING.to_string(),
        }),
        book: None,
        speak_text: None,
        speak_speed: None,
    })
}

/// 合并源 header 与 `AnalyzeUrl` 解析出的 urlOption header
///
/// urlOption header 覆盖同名键（对齐原版 `AnalyzeUrl.initUrl`：
/// `headers.putAll(urlOption.headers)` 在源 header 之后）。
///
/// `proxy` 键**不**在本函数剔除（步骤 5 第二轮改前口径升级）：调用方按搜索
/// 路径次序先 [`crate::web_book::take_proxy_option`]（提取代理配置：URL 选项
/// `proxy` 优先、本 map 的 `proxy` 键次之并移除）再
/// [`crate::web_book::strip_proxy_header`]（兜底大小写变体）后发送——改前
/// 本函数只 strip 不消费，源 header 的 `proxy` 键仅靠 `AnalyzeUrl` 构造期
/// 提取兜底、大小写变体直接丢弃。
fn merge_request_headers(
    analyze_url: &AnalyzeUrl,
    source_headers: Option<HashMap<String, String>>,
) -> HashMap<String, String> {
    let mut headers = source_headers.unwrap_or_default();
    headers.extend(analyze_url.headers().clone());
    headers
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};

    use crate::rate_limit::RateLimiterRegistry;

    /// 单篇文章的回环 feed 正文
    const FEED_BODY: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>代理回环</title>
<item><title>经代理取回</title><link>http://rss.invalid/a1</link></item>
</channel></rss>"#;

    /// 回环「代理」记录器：reqwest 对 HTTP 代理发送**绝对形式**请求行
    /// （`GET http://target/path HTTP/1.1`），故目标主机无需可解析；
    /// 服务器记录完整请求头并直接回 200 + feed 正文。
    fn spawn_proxy_server() -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("绑定回环代理端口");
        let port = listener.local_addr().expect("读取端口").port();
        let heads = Arc::new(Mutex::new(Vec::new()));
        let heads_thread = Arc::clone(&heads);
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut head = Vec::new();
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
                heads_thread
                    .lock()
                    .unwrap()
                    .push(String::from_utf8_lossy(&head).into_owned());
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml; charset=utf-8\r\n\
                     Content-Length: {}\r\nConnection: close\r\n\r\n{}",
                    FEED_BODY.len(),
                    FEED_BODY
                );
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.flush();
            }
        });
        (format!("http://127.0.0.1:{port}"), heads)
    }

    /// 回环测试客户端（no_proxy：未配置代理时测试流量直连）
    fn test_client() -> LegadoClient {
        LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..legado_net::LegadoClientConfig::default()
        })
        .expect("test http client")
    }

    /// 回环 feed 服务器：接受 `expect` 次请求，记录到达时刻并按指定
    /// Content-Type 回原始字节（供 GBK 解码与限流间隔断言）
    fn spawn_feed_server(
        content_type: &'static str,
        body: Vec<u8>,
        expect: usize,
    ) -> (String, Arc<Mutex<Vec<Instant>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("绑定回环端口");
        let port = listener.local_addr().expect("读取端口").port();
        let arrivals = Arc::new(Mutex::new(Vec::new()));
        let arrivals_thread = Arc::clone(&arrivals);
        std::thread::spawn(move || {
            for _ in 0..expect {
                let Ok((mut stream, _)) = listener.accept() else {
                    break;
                };
                let mut head = Vec::new();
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
                arrivals_thread.lock().unwrap().push(Instant::now());
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\n\
                     Content-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.write_all(&body);
                let _ = stream.flush();
            }
        });
        (format!("http://127.0.0.1:{port}"), arrivals)
    }

    /// 审查 P1-3：`Content-Type: charset=gbk` 的 feed 按四级解码正确还原
    /// （改前 `send_text` 只认响应头 charset 的 lossy UTF-8 路径也认 header，
    /// 但缺省 charset 的 GBK 会乱码；本用例钉住 header 级 + 原始字节链路）
    #[tokio::test]
    async fn fetch_list_decodes_gbk_feed_from_content_type() {
        let xml = "<?xml version=\"1.0\" encoding=\"GBK\"?>\
                   <rss version=\"2.0\"><channel><title>中文订阅</title>\
                   <item><title>GBK 标题</title><link>http://rss.invalid/g1</link></item>\
                   </channel></rss>";
        let (bytes, _, _) = encoding_rs::GBK.encode(xml);
        let (url, _) = spawn_feed_server("application/rss+xml; charset=gbk", bytes.into_owned(), 1);
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let page = crate::rss::fetch_articles(
            &test_client(),
            &RateLimiterRegistry::new(),
            &source,
            "",
            &source.source_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("应取回 GBK feed");
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].title, "GBK 标题", "GBK feed 不得乱码");
    }

    /// 审查 P1-3 负向锚：无 charset 头的 GBK feed 经第四级统计探测还原
    /// （改前 lossy UTF-8 会产出替换字符）
    #[tokio::test]
    async fn fetch_list_detects_gbk_without_charset_declaration() {
        let xml = "<?xml version=\"1.0\" encoding=\"GBK\"?>\
                   <rss version=\"2.0\"><channel><title>无声明订阅</title>\
                   <item><title>统计探测标题</title>\
                   <description>这是一段足够长的简体中文描述，用于统计字符集探测，\
                   包含常见的汉字与标点，让探测器有足够样本判断编码。</description>\
                   <link>http://rss.invalid/g2</link></item>\
                   </channel></rss>";
        let (bytes, _, _) = encoding_rs::GBK.encode(xml);
        let (url, _) = spawn_feed_server("application/rss+xml", bytes.into_owned(), 1);
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let page = crate::rss::fetch_articles(
            &test_client(),
            &RateLimiterRegistry::new(),
            &source,
            "",
            &source.source_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("应取回无声明 GBK feed");
        assert_eq!(
            page.items[0].title, "统计探测标题",
            "无 charset 声明时须由统计探测还原 GBK"
        );
    }

    /// 审查 P1-1：源 `concurrentRate = "1/200"` 时两次列表请求的到达间隔
    /// 必须 ≥ 窗口阈值（改前完全不限流，间隔 < 50ms）
    #[tokio::test]
    async fn fetch_list_honors_source_concurrent_rate() {
        let (url, arrivals) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            2,
        );
        let source = RssSource {
            source_url: url.clone(),
            concurrent_rate: Some("1/200".to_string()),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let client = test_client();
        for _ in 0..2 {
            crate::rss::fetch_articles(
                &client,
                &registry,
                &source,
                "",
                &source.source_url,
                None,
                None,
                None,
                None,
            )
            .await
            .expect("列表请求");
        }
        let arrivals = arrivals.lock().unwrap();
        assert_eq!(arrivals.len(), 2, "应恰好两次请求");
        let gap = arrivals[1].duration_since(arrivals[0]);
        assert!(
            gap >= Duration::from_millis(170),
            "同源 concurrentRate=1/200 时两次请求间隔须 ≥ 200ms 窗口（实测 {gap:?}）"
        );
    }

    /// 同源判定：scheme + host + 有效端口全等才算同源；
    /// 跨域 / 跨端口 / 跨 scheme / 非绝对 URL 一律不同源（不附加登录头）
    #[test]
    fn same_origin_requires_scheme_host_and_port() {
        assert!(is_same_origin(
            "https://example.com/feed?p=2",
            "https://example.com/feed"
        ));
        assert!(
            is_same_origin("https://example.com:443/feed", "https://EXAMPLE.com/feed"),
            "显式默认端口与省略端口等价，host 大小写不敏感"
        );
        assert!(
            is_same_origin("http://127.0.0.1:8080/a", "http://127.0.0.1:8080/"),
            "同 host 同端口"
        );
        assert!(
            !is_same_origin("https://other.example.com/feed", "https://example.com/feed"),
            "跨主机不得同源"
        );
        assert!(
            !is_same_origin("http://127.0.0.1:9090/a", "http://127.0.0.1:8080/"),
            "同 host 不同端口是不同源"
        );
        assert!(
            !is_same_origin("http://example.com/feed", "https://example.com/feed"),
            "跨 scheme 不得同源"
        );
        assert!(
            is_same_origin("http://[::1]:8080/a", "http://[::1]:8080/b"),
            "IPv6 字面量"
        );
        assert!(
            !is_same_origin("data:text/plain,hi", "https://example.com/feed"),
            "非绝对 URL 解析失败 → 不同源"
        );
        assert!(
            !is_same_origin("/relative?p=2", "https://example.com/feed"),
            "相对路径解析失败 → 不同源"
        );
    }

    /// `strip_proxy_header` 大小写不敏感：`proxy` / `Proxy` / `PROXY` 全部剔除，
    /// 其他头保留（上游只按精确小写键提取代理，本函数兜住其余大小写变体）
    #[test]
    fn strip_proxy_header_removes_all_case_variants() {
        let mut headers = HashMap::from([
            ("proxy".to_string(), "http://u:p@h:1".to_string()),
            ("Proxy".to_string(), "http://u:p@h:2".to_string()),
            ("PROXY".to_string(), "http://u:p@h:3".to_string()),
            ("X-Rss-Test".to_string(), "v".to_string()),
        ]);
        crate::web_book::strip_proxy_header(&mut headers);
        assert_eq!(headers.len(), 1, "仅保留非 proxy 头: {headers:#?}");
        assert_eq!(headers.get("X-Rss-Test").map(String::as_str), Some("v"));
    }

    /// 合并语义：urlOption header 覆盖源同名 header；步骤 5 第二轮口径——
    /// merge 不剔 `proxy` 键，由 take_proxy_option（消费 + 移除）+ strip
    /// 兜底完成（源 header 的 proxy 键既作为代理生效、又不进入发送头）
    #[test]
    fn merge_headers_url_option_wins_and_proxy_consumed_by_take() {
        let source_headers = HashMap::from([
            ("X-Test".to_string(), "source".to_string()),
            ("proxy".to_string(), "http://u:p@h:1".to_string()),
        ]);
        let analyze_url = AnalyzeUrl::new(
            r#"http://127.0.0.1/feed,{"headers":{"X-Test":"urlopt"}}"#,
            None,
            None,
            "http://127.0.0.1/",
            Some(source_headers.clone()),
        );

        let mut merged = merge_request_headers(&analyze_url, Some(source_headers));
        assert_eq!(
            merged.get("X-Test").map(String::as_str),
            Some("urlopt"),
            "urlOption header 应覆盖源 header"
        );
        let proxy = crate::web_book::take_proxy_option(&analyze_url, &mut merged);
        crate::web_book::strip_proxy_header(&mut merged);
        assert_eq!(
            proxy.as_deref(),
            Some("http://u:p@h:1"),
            "源 header 的 proxy 键应被消费为代理配置"
        );
        assert!(
            !merged.keys().any(|k| k.eq_ignore_ascii_case("proxy")),
            "proxy 配置键不得进入发送头: {merged:#?}"
        );
    }

    /// P1-1 端到端：源 header 的 `proxy` 既作为代理生效（请求走代理），
    /// 又绝不出网（代理侧收到的头里没有 `proxy`）。
    #[tokio::test]
    async fn fetch_list_routes_via_proxy_header_without_leaking_it() {
        let (proxy_url, heads) = spawn_proxy_server();
        // 目标主机不可解析：若未走代理，DNS 解析会直接失败
        let source = RssSource {
            source_url: "http://rss.invalid/feed".to_string(),
            header: Some(format!(r#"{{"proxy":"{proxy_url}","X-Rss-Test":"v"}}"#)),
            ..RssSource::default()
        };
        let client = test_client();

        let page = crate::rss::fetch_articles(
            &client,
            &RateLimiterRegistry::new(),
            &source,
            "",
            &source.source_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("应经回环代理取回 feed");
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].title, "经代理取回");

        let heads = heads.lock().unwrap();
        let head = heads.first().expect("代理应收到 1 次请求");
        let lower = head.to_ascii_lowercase();
        assert!(lower.contains("x-rss-test: v"), "源 header 应透传: {head}");
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "`proxy` 配置键不得作为 HTTP 头发送: {head}"
        );
        let request_line = head.lines().next().unwrap_or_default();
        assert!(
            request_line.starts_with("GET http://rss.invalid/feed"),
            "请求应经代理（绝对形式请求行）: {request_line}"
        );
    }

    // ─── 步骤 5 第二轮：地址选项消费（webView/webJs/webViewDelayTime/bodyJs/
    //     dnsIp/proxy；列表与正文共用 `fetch_list`，分支次序与书源/搜索路径
    //     一致：data URI 与 type 优先于 webView）───────────────────────────

    /// WebView 通道测试串行锁（全局单例通道；与 web_book.rs `WEBVIEW_TEST_LOCK`
    /// / search.rs `SEARCH_WEBVIEW_TEST_LOCK` 同语义）
    ///
    /// 持锁跨 await 的异步用例（`#[tokio::test]`）显式
    /// `#[allow(clippy::await_holding_lock)]`：该锁是测试进程级串行而非生产
    /// 锁，锁内 await 只等回环 WebView 回传，无同锁重入/死锁风险（先例：
    /// legado-ffi `toc_no_rederive_tests.rs`）。
    static RSS_WEBVIEW_TEST_LOCK: Mutex<()> = Mutex::new(());

    /// 清理 WebView 通道订阅者（与 search.rs `drain_search_webview_subscribers`
    /// 同语义：广播一次哑请求促使已断开 Sender 被剔除，再取消）
    fn drain_rss_webview_subscribers() {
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

    /// 回环服务器（指定状态码）：接受 `expect` 次请求、回固定状态码 + 正文
    /// （非 2xx 报错语义用）
    fn spawn_status_server(
        status: u16,
        body: &'static str,
        expect: usize,
    ) -> (String, Arc<Mutex<Vec<Instant>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("绑定回环端口");
        let port = listener.local_addr().expect("读取端口").port();
        let arrivals = Arc::new(Mutex::new(Vec::new()));
        let arrivals_thread = Arc::clone(&arrivals);
        std::thread::spawn(move || {
            for _ in 0..expect {
                let Ok((mut stream, _)) = listener.accept() else {
                    break;
                };
                let mut head = Vec::new();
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
                arrivals_thread.lock().unwrap().push(Instant::now());
                let reason = if (200..300).contains(&status) {
                    "OK"
                } else {
                    "Error"
                };
                let response = format!(
                    "HTTP/1.1 {status} {reason}\r\nContent-Type: application/rss+xml; charset=utf-8\r\n\
                     Content-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(response.as_bytes());
                let _ = stream.flush();
            }
        });
        (format!("http://127.0.0.1:{port}"), arrivals)
    }

    /// base64 编码（data URI 测试夹具）
    fn b64(s: &str) -> String {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD.encode(s)
    }

    /// 分类地址（列表）`,{"webView":true}`：经 WebView 回流通道取体
    /// （订阅者回传 feed → 解析成功；回环服务器零请求；bodyJs 不作用于
    /// webView 分支；通道事件字段正确）
    #[allow(clippy::await_holding_lock)] // 测试串行锁跨 await：见锁声明注释
    #[tokio::test]
    async fn fetch_list_webview_option_uses_channel_for_list_url() {
        let _lock = RSS_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_rss_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        let (url, seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        // 事件通道为全局共享广播：按本测试目标 URL 过滤、丢弃并行测试的无关事件
        let expected_url = format!("{url}/feed");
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
                &evt.key, FEED_BODY, "", false,
            );
            (evt, hit)
        });

        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        // 分类地址尾部带 webView + webJs + webViewDelayTime + bodyJs 选项
        let sort_url = format!("{url}/feed,")
            + r#"{"webView":true,"webJs":"document.title","webViewDelayTime":800,"bodyJs":"result.replace('经代理取回','不应出现')"}"#;
        let registry = RateLimiterRegistry::new();
        let page = crate::rss::fetch_articles(
            &test_client(),
            &registry,
            &source,
            "",
            &sort_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("webView 通道列表请求应成功");
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].title, "经代理取回",
            "WebView 回传正文应直达解析；bodyJs 不得作用于 webView 分支"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "webView 分支不得发普通 HTTP 请求（不静默回退）"
        );

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit, "submit 应命中进行中请求");
        assert_eq!(evt.url, expected_url);
        assert_eq!(evt.js, "document.title", "webJs 应进事件 js 字段");
        assert_eq!(evt.delay_time, 800, "webViewDelayTime 应进 delay_time");

        drain_rss_webview_subscribers();
    }

    /// 正文地址（与列表共用 `fetch_list`）`,{"webView":true}`：同样经 WebView
    /// 回流通道（回传正文直达；状态码取 200——webView 分支无 HTTP 状态）
    #[allow(clippy::await_holding_lock)] // 测试串行锁跨 await：见锁声明注释
    #[tokio::test]
    async fn fetch_list_webview_option_for_article_url() {
        let _lock = RSS_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_rss_webview_subscribers();

        let (url, seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let expected_url = format!("{url}/article/1");
        let url_filter = expected_url.clone();
        let article_body = "<article>正文内容</article>".to_string();
        let send_body = article_body.clone();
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
                &evt.key, &send_body, "", false,
            );
            (evt.url, hit)
        });

        let analyze_url = AnalyzeUrl::new(
            &(format!("{url}/article/1,") + r#"{"webView":true}"#),
            None,
            None,
            &url,
            None,
        );
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let resp = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect("webView 通道正文请求应成功");
        assert_eq!(resp.body, "<article>正文内容</article>");
        assert_eq!(resp.status, 200, "webView 分支无 HTTP 状态码，取 200");
        assert!(seen.lock().unwrap().is_empty());

        let (event_url, hit) = receiver.join().unwrap();
        assert!(hit);
        assert_eq!(event_url, expected_url);

        drain_rss_webview_subscribers();
    }

    /// webView 无订阅者：明确错误（文案说明 webView 要求与失败原因）、不回退
    /// 普通 HTTP（用户裁决 2026-12-26；RSS 侧错误上抛到刷新 UI 提示）
    #[allow(clippy::await_holding_lock)] // 测试串行锁跨 await：见锁声明注释
    #[tokio::test]
    async fn fetch_list_webview_without_subscriber_errors() {
        let _lock = RSS_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_rss_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        let (url, seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let analyze_url = AnalyzeUrl::new(
            &(format!("{url}/feed,") + r#"{"webView":true}"#),
            None,
            None,
            &url,
            None,
        );
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let err = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect_err("无订阅者必须报错");
        let msg = err.to_string();
        assert!(
            msg.contains("webView=true") && msg.contains("无 WebView 通道订阅者"),
            "错误文案应说明 webView 选项要求与失败原因: {msg}"
        );
        assert!(
            seen.lock().unwrap().is_empty(),
            "不得静默回退普通 HTTP（回环服务器零请求）"
        );

        drain_rss_webview_subscribers();
    }

    /// data URI 与 `type` 选项优先于 webView：两者都不得进 WebView 通道
    /// （无订阅者即证明未走通道；data URI 本地解码、type 走普通分支）
    #[allow(clippy::await_holding_lock)] // 测试串行锁跨 await：见锁声明注释
    #[tokio::test]
    async fn fetch_list_type_and_data_uri_take_priority_over_webview() {
        let _lock = RSS_WEBVIEW_TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        drain_rss_webview_subscribers();
        assert!(!legado_core::webview_channel::has_subscribers());

        // data URI（base64 形态携带选项）：本地解码，绝不进网络栈/WebView
        let data_url = format!(
            "data:text/plain;base64,{},{{\"webView\":true}}",
            b64(FEED_BODY)
        );
        let analyze_url = AnalyzeUrl::new(&data_url, None, None, "", None);
        let source = RssSource {
            source_url: "https://data-uri-rss.test".to_string(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let resp = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect("data URI 应本地解码成功");
        assert_eq!(resp.body, FEED_BODY, "data URI 优先于 webView");

        // type 选项：走普通分支 HTTP（RSS 普通分支不做 hex 编码——登记口径，
        // 解码后原样返回；若 webView 优先则无订阅者会报错）
        let (url, seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let analyze_url = AnalyzeUrl::new(
            &(format!("{url}/feed,") + r#"{"type":"hex","webView":true}"#),
            None,
            None,
            &url,
            None,
        );
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let resp = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect("type 优先应走普通分支成功");
        assert_eq!(resp.body, FEED_BODY);
        assert!(
            !seen.lock().unwrap().is_empty(),
            "type 优先规则应到达回环服务器（普通分支）"
        );

        drain_rss_webview_subscribers();
    }

    /// dnsIp：不可解析主机名经自定义解析直连指定 IP（Host 仍为原域名）
    #[tokio::test]
    async fn fetch_list_dns_ip_option_consumed() {
        // 回环「代理」服务器直接回 200 + feed：借用作 dnsIp 直连目标
        let (proxy_base, heads) = spawn_proxy_server();
        let proxy_port = proxy_base.rsplit(':').next().expect("端口");
        let analyze_url = AnalyzeUrl::new(
            &format!(r#"http://rssip-probe.invalid:{proxy_port}/feed,{{"dnsIp":"127.0.0.1"}}"#),
            None,
            None,
            "",
            None,
        );
        let source = RssSource {
            source_url: format!("http://rssip-probe.invalid:{proxy_port}"),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let resp = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect("dnsIp 自定义解析应直连 127.0.0.1");
        assert_eq!(resp.body, FEED_BODY);
        let head = heads.lock().unwrap().first().expect("应收到请求").clone();
        assert!(
            head.to_ascii_lowercase()
                .contains(&format!("host: rssip-probe.invalid:{proxy_port}")),
            "Host 头应保持原域名: {head}"
        );
    }

    /// proxy（URL 选项）：请求经指定代理发出（目标 `.invalid` 直连必失败）；
    /// `proxy` 伪头不出网
    #[tokio::test]
    async fn fetch_list_proxy_url_option_consumed() {
        let (proxy_url, heads) = spawn_proxy_server();
        let analyze_url = AnalyzeUrl::new(
            &format!(r#"http://rss-proxy-target.invalid/feed,{{"proxy":"{proxy_url}"}}"#),
            None,
            None,
            "",
            None,
        );
        let source = RssSource {
            source_url: "http://rss-proxy-target.invalid/feed".to_string(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let resp = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect("应经回环代理取回 feed");
        assert_eq!(resp.body, FEED_BODY);
        let head = heads
            .lock()
            .unwrap()
            .first()
            .expect("代理应收到请求")
            .clone();
        let request_line = head.lines().next().unwrap_or_default();
        assert!(
            request_line.starts_with("GET http://rss-proxy-target.invalid/feed"),
            "请求应经代理（绝对形式请求行）: {request_line}"
        );
        assert!(
            !head
                .lines()
                .any(|line| line.to_ascii_lowercase().starts_with("proxy:")),
            "proxy 配置键不得作为 HTTP 头发送: {head}"
        );
    }

    /// bodyJs：普通分支响应解码后执行（列表与正文共用；RSS 源上下文经
    /// [`rss_body_js_context`] 携带 setup 脚本，`result` 绑定可用；解析器
    /// 看到替换后正文）
    #[cfg(feature = "quickjs")]
    #[tokio::test]
    async fn fetch_list_body_js_option_consumed() {
        let (url, _seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        // 分类地址尾部 bodyJs：标题替换后交解析器
        let sort_url =
            format!("{url}/feed,") + r#"{"bodyJs":"result.replace('经代理取回','替换后标题')"}"#;
        let page = crate::rss::fetch_articles(
            &test_client(),
            &RateLimiterRegistry::new(),
            &source,
            "",
            &sort_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("bodyJs 请求应成功");
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].title, "替换后标题",
            "bodyJs 应在解析前替换响应正文"
        );
    }

    /// bodyJs 可读 RSS 源变量（分类地址路径）：对齐上游 `Rss.getArticlesAwait`
    /// 传 `source = rssSource`（`Rss.kt:47-56`）——`source` 字段/方法与
    /// `infoMap`（null 绑定）在 bodyJs 中可见
    #[cfg(feature = "quickjs")]
    #[tokio::test]
    async fn fetch_list_body_js_sees_rss_source_variables() {
        let (url, _seen) = spawn_feed_server(
            "application/rss+xml; charset=utf-8",
            FEED_BODY.as_bytes().to_vec(),
            1,
        );
        let source = RssSource {
            source_url: url.clone(),
            source_name: "测试订阅源".to_string(),
            ..RssSource::default()
        };
        // 分类地址尾部 bodyJs：把源变量与 infoMap 写进标题，解析器提取验证
        let sort_url = format!("{url}/feed,")
            + r#"{"bodyJs":"result.replace('经代理取回', source.getTag() + '|' + source.getKey() + '|' + source.sourceName + '|' + source.sourceUrl + '|' + String(infoMap))"}"#;
        let page = crate::rss::fetch_articles(
            &test_client(),
            &RateLimiterRegistry::new(),
            &source,
            "",
            &sort_url,
            None,
            None,
            None,
            None,
        )
        .await
        .expect("带源变量的 bodyJs 请求应成功");
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].title,
            format!("测试订阅源|{url}|测试订阅源|{url}|null"),
            "bodyJs 应可读 RSS 源名称/URL（字段与方法均可用），infoMap 应为 null"
        );
    }

    /// 未配置 bodyJs 的 RSS 源：上下文构造短路为 None（与书源
    /// `web_book::body_js_context` 同一守卫口径），fetch_list 行为与改动前
    /// 完全一致（缺省执行器 + bodyJs 守卫直通）
    #[test]
    fn rss_body_js_context_without_body_js_returns_none() {
        let source = RssSource {
            source_url: "https://rss.example.com/feed".to_string(),
            source_name: "测试订阅源".to_string(),
            ..RssSource::default()
        };
        let analyze_url = AnalyzeUrl::new("https://rss.example.com/feed", None, None, "", None);
        assert!(
            rss_body_js_context(&source, Some("globalThis.x = 1;"), &analyze_url).is_none(),
            "bodyJs 未配置时不应构造上下文"
        );
    }

    /// 配置 bodyJs 时：上下文携带源 tag / sanitize 后 jsLib / 调用方 setup
    /// 脚本 + infoMap null 尾挂绑定；book/speakText/speakSpeed 不注入
    /// （上游 RSS 请求 ruleData 非 Book，`AnalyzeUrl.kt:405` book 为 null）
    #[test]
    fn rss_body_js_context_carries_source_bindings() {
        let source = RssSource {
            source_url: "https://rss.example.com/feed".to_string(),
            js_lib: Some("importClass(Packages.java.lang);\nfunction f(){ return 1; }".to_string()),
            ..RssSource::default()
        };
        let analyze_url = AnalyzeUrl::new(
            "https://rss.example.com/feed,{\"bodyJs\":\"result\"}",
            None,
            None,
            "",
            None,
        );
        let ctx = rss_body_js_context(&source, Some("globalThis.s = 1;"), &analyze_url)
            .expect("bodyJs 配置时应构造上下文");
        assert_eq!(ctx.source_tag, "https://rss.example.com/feed");
        let js_lib = ctx.js_lib.as_deref().expect("jsLib 应携带");
        assert!(
            !js_lib.contains("importClass("),
            "jsLib 应经 sanitize（Rhino 特有行移除）: {js_lib}"
        );
        assert!(
            js_lib.contains("function f()"),
            "jsLib 函数定义应保留: {js_lib}"
        );
        let setup = ctx.setup_script.as_deref().expect("setup 脚本应携带");
        assert!(
            setup.contains("globalThis.s = 1;"),
            "应保留调用方 setup 脚本: {setup}"
        );
        assert!(
            setup.contains("globalThis.infoMap = null;"),
            "应尾挂 infoMap null 绑定（对齐上游 evalJS 对 RSS 绑定 infoMap=null）: {setup}"
        );
        assert!(ctx.book.is_none(), "RSS 不提供 book 变量");
        assert!(ctx.speak_text.is_none() && ctx.speak_speed.is_none());
    }

    /// 普通分支非 2xx 仍报错（已登记差异口径不动：上游不校验状态码，本实现
    /// 保留报错避免把错误页当正文解析）
    #[tokio::test]
    async fn fetch_list_non_2xx_still_errors() {
        let (url, arrivals) = spawn_status_server(404, "not-found", 1);
        let analyze_url = AnalyzeUrl::new(&format!("{url}/feed"), None, None, "", None);
        let source = RssSource {
            source_url: url.clone(),
            ..RssSource::default()
        };
        let registry = RateLimiterRegistry::new();
        let err = fetch_list(
            &test_client(),
            &analyze_url,
            None,
            RssRateLimit::new(&registry, &source),
            None,
        )
        .await
        .expect_err("非 2xx 应报错");
        assert!(
            err.to_string().contains("获取 RSS 内容失败: HTTP 404"),
            "错误文案应保持既有口径: {err}"
        );
        assert_eq!(arrivals.lock().unwrap().len(), 1, "缺省不重试（retry=0）");
    }

    /// 批15b：`<1,2,3>` 页码列表与 `{{key}}` 搜索词经 AnalyzeUrl 展开
    #[test]
    fn analyze_url_expands_page_list_and_search_key() {
        // 原版 RssSource.sortUrl 支持 `<1,2,3>` 页码与 `{{key}}` 搜索模板
        let analyze_url = build_list_analyze_url(
            "https://feed.example.com/list/<1,2,3>?q={{key}}&p={{page}}",
            Some(2),
            Some("搜索词"),
            "https://feed.example.com",
            None,
        );
        assert_eq!(
            analyze_url.url(),
            "https://feed.example.com/list/2?q=%E6%90%9C%E7%B4%A2%E8%AF%8D&p=2",
            "页码列表取第 2 项、{{key}} URL 编码、{{page}} 替换"
        );

        // 首页（page=1）
        let analyze_url = build_list_analyze_url(
            "https://feed.example.com/list/<1,2,3>",
            Some(1),
            None,
            "https://feed.example.com",
            None,
        );
        assert_eq!(analyze_url.url(), "https://feed.example.com/list/1");
    }

    /// 批15b：登录头覆盖源同名 header，其余源 header 保留；非法 JSON 忽略
    #[test]
    fn login_header_overrides_source_header() {
        let source = RssSource {
            source_url: "https://rss-header.example.com/feed".to_string(),
            header: Some(r#"{"X-Token":"source","X-Keep":"1"}"#.to_string()),
            ..RssSource::default()
        };
        let headers =
            source_headers_with_login(&source, Some(r#"{"X-Token":"login","X-New":"2"}"#))
                .expect("应产出头");
        assert_eq!(headers.get("X-Token").map(String::as_str), Some("login"));
        assert_eq!(headers.get("X-Keep").map(String::as_str), Some("1"));
        assert_eq!(headers.get("X-New").map(String::as_str), Some("2"));

        // 非法登录头 JSON：忽略，源 header 原样
        let headers = source_headers_with_login(&source, Some("not-json")).expect("源 header");
        assert_eq!(headers.get("X-Token").map(String::as_str), Some("source"));

        // 无源 header + 登录头：只产出登录头
        let source = RssSource {
            source_url: "https://rss-header.example.com/feed".to_string(),
            ..RssSource::default()
        };
        let headers =
            source_headers_with_login(&source, Some(r#"{"X-Login":"v"}"#)).expect("登录头");
        assert_eq!(headers.len(), 1);
        assert_eq!(headers.get("X-Login").map(String::as_str), Some("v"));
    }
}
