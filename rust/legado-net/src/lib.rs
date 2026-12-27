//! legado-net: HTTP 客户端（基于 reqwest）
//!
//! 参考 Kotlin 实现 `HttpHelper.kt` / `CookieManager.kt` / `CookieStore.kt` / `AnalyzeUrl.kt`，
//! 为 Legado Rust 提供完整的网络层，包括：
//!
//! - [`client`] — `LegadoClient` HTTP 客户端封装
//! - [`request`] — `LegadoRequest` 请求结构
//! - [`response`] — `LegadoResponse` 响应结构
//! - [`cookie_store`] — `CookieStore` Cookie 管理
//! - [`cookie_jar`] — App Cookie 罐 ↔ reqwest `CookieService` 适配器（单罐根治）
//! - [`rss`] — RSS/Atom Feed 解析器
//! - [`cover`] — 封面图片下载与缓存
//! - [`http_log`] — HTTP 请求日志采集接口（可插拔实现，对齐原版 `HttpLogInterceptor`）
//! - [`middleware`] — 请求中间件框架
//! - [`retry`] — 请求重试机制（指数退避）
//! - [`rate_limit`] — 请求限流器（按域名）
//! - [`user_agent`] — User-Agent 轮换器
//! - [`proxy`] — 代理池管理
//! - [`ssl_config`] — SSL/TLS 配置

pub mod client;
pub mod cookie_jar;
pub mod cookie_store;
pub mod cover;
pub mod custom_hosts;
pub mod direct_link_upload;
/// `dnsIp` 选项自定义 DNS 解析（步骤 5 第二轮自主流程 `legado-fetcher`
/// `request_options` 下沉，主流程与脚本请求路径共用同一实现）
pub mod dns_ip;
pub mod http_log;
pub mod middleware;
pub mod proxy;
pub mod rate_limit;
pub mod remote_book;
pub mod request;
pub mod response;
pub mod retry;
pub mod rss;
pub mod rule_update_client;
pub mod source_checker;
pub mod ssl_config;
pub mod timing;
// P3-3：原 `url_template` 模块（第二套基础 URL 模板解析器）已删除——全仓
// 无消费方、与真实实现 legado_parser::AnalyzeUrl 双轨漂移。URL 模板解析
// 统一走 legado_parser::AnalyzeUrl（parse/parse_with_js）。
pub mod user_agent;
pub mod verification;
pub mod webdav;

// 测试专用：SOCKS5 凭据代理 e2e（内置最小 SOCKS5/HTTP 测试服务器）
#[cfg(test)]
mod socks5_e2e;

// 常用类型重导出
pub use client::{
    cookie_jar_marker_present, LegadoClient, LegadoClientConfig, MultipartPart, ResponseDecoder,
    COOKIE_JAR_HEADER,
};
pub use cookie_jar::{
    set_cookie_write_observer, with_cookie_context, AppCookieJar, CookieRequestContext,
    CookieWriteObserver,
};
pub use cookie_store::{CookiePersistence, CookieStore};
pub use cover::CoverCache;
pub use custom_hosts::{
    apply_custom_hosts, clear_custom_hosts, lookup_ips, resolver, CustomHostsResolver,
};
pub use dns_ip::{parse_dns_ips, DnsIpResolver};
pub use http_log::{
    install_recorder, is_recording_enabled, recorder_installed, scope_debug_request_sink,
    set_recording_enabled, DebugRequestSink, HttpLogCapture, HttpLogEntry, HttpLogRecorder,
};
pub use middleware::{Middleware, MiddlewareChain};
pub use proxy::{parse_proxy_config, ProxyConfig, ProxyCredentials, ProxyPool, ProxyType};
pub use rate_limit::{DomainRateLimiter, RateLimiter};
pub use request::{LegadoRequest, Method};
pub use response::{LegadoRawResponse, LegadoResponse, LegadoStreamResponse};
pub use retry::{RetryConfig, RetryExecutor};
pub use rss::{fetch_feed, parse_default_items, parse_feed, DefaultFeedItem, RssArticle, RssFeed};
pub use rule_update_client::{
    extract_subscription_version, fetch_subscription, has_subscription_update, merge_subscription,
    should_update, MergeResult, RuleSubscription, UpdateResult,
};
pub use source_checker::{
    CancelToken, CaptchaInfo, CheckResult, CheckerConfig, RedirectInfo, SourceChecker,
};
pub use ssl_config::SslConfig;
pub use user_agent::{
    default_user_agent, set_default_user_agent, UserAgentMiddleware, UserAgentRotator,
};
pub use verification::{VerificationFlightRegistry, VerificationResult};
