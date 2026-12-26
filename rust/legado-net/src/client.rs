//! HTTP 客户端封装模块
//!
//! 参考 Kotlin `HttpHelper.kt` 基于 reqwest 构建，特性包括：
//! - 可配置的超时、UA、代理（含 SOCKS5 用户名/密码认证）
//! - 信任所有证书（与原 Kotlin SSLHelper.unsafeSSLSocketFactory 一致）
//! - 自动重定向
//! - 透明解压缩（gzip/brotli/deflate，对齐上游 OkHttp）
//! - Cookie 管理集成（可选 DB 持久化，由上层注入 [`CookiePersistence`]）；
//!   **单罐语义**（P2-2）：reqwest 内置 jar 已关闭，App 罐经
//!   [`crate::cookie_jar::AppCookieJar`] 作为 `cookie_provider` 提供，由 reqwest
//!   `CookieService` **逐跳**注入/写回（含 3xx）；规则/JS/登录 Cookie 走请求级
//!   overlay（见 [`crate::cookie_jar`]）
//! - 默认 Keep-Alive / Cache-Control 头
//! - 可选重试（指数退避）和按域名限流
//! - UA 轮换与代理池中间件
//! - SSL/TLS 配置（证书验证控制、自定义 CA）

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{Duration, Instant};

use reqwest::dns::{Name, Resolve, Resolving};
use reqwest::redirect::Policy;
use reqwest::ClientBuilder;

use legado_core::{LegadoError, LegadoResult};

use crate::cookie_jar::{
    persist_cookie_pairs, with_cookie_context, AppCookieJar, CookieRequestContext,
};
use crate::cookie_store::{CookiePersistence, CookieStore};
use crate::http_log::HttpLogCapture;
use crate::middleware::MiddlewareChain;
use crate::proxy::{ProxyConfig, ProxyMiddleware, ProxyPool};
use crate::rate_limit::DomainRateLimiter;
use crate::response::LegadoResponse;
use crate::retry::{RetryConfig, RetryExecutor};
use crate::ssl_config::SslConfig;
use crate::user_agent::{UserAgentMiddleware, UserAgentRotator};

/// `Arc<dyn Resolve>` 的 Sized 包装（P3-8）
///
/// reqwest `ClientBuilder::dns_resolver<R: Resolve + 'static>(Arc<R>)` 泛型
/// 隐含 `R: Sized` 界限，`Arc<dyn Resolve>` 无法直接传入。本包装将解析
/// 1:1 委托内层 resolver，仅服务于 [`LegadoClient::with_dns_resolver`]
/// 派生路径（dnsIp 按请求自定义解析）；缺省解析路径
/// （`custom_hosts::resolver()`）不受影响。
struct DynResolveBox(Arc<dyn Resolve + 'static>);

impl Resolve for DynResolveBox {
    fn resolve(&self, name: Name) -> Resolving {
        self.0.resolve(name)
    }
}

/// 缺省 User-Agent：桌面 Chrome 形态（**全仓唯一缺省 UA 字面量**）
///
/// 上游对齐（`AppConfig.kt:803-809` `getPrefUserAgent()` 缺省值）：所有未
/// 显式配置 UA 的请求（含 JS 桥 ajax，`HttpHelper.kt:74-77` 拦截器）都
/// 携带该浏览器 UA；"Legado/1.0" 会被反爬站点识别为非浏览器而拒绝/返回
/// 空列表。
///
/// 该常量被两侧网络客户端共同引用——FFI 主链路（`legado-ffi` search.rs
/// `ensure_default_user_agent` / image_api）与 JS 桥四个共享客户端池
/// （`LegadoClientConfig::default()`，legado-js host_api/network.rs 池
/// 配置逐项派生自 Default）——同 UA 指纹使 WAF 与 UA 绑定的 cookie 能
/// 跨层复用（`.tmp/engine_forensic_d/report_d.md`；此前 Default 为
/// "Legado/1.0"，主链路已补注入而 JS 桥四池漏网，指纹不一致致 WAF
/// cookie 跨层失效）。漂移防护：
/// `legado-ffi search.rs::test_default_user_agent_matches_net_client_default`。
pub const DEFAULT_USER_AGENT: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";

/// 写侧 CookieJar 门控标记头（对齐上游 `CookieManager.cookieJarHeader = "CookieJar"`）
///
/// **语义（对齐上游 `AnalyzeUrl.setCookie` + `HttpHelper` 网络拦截器）**：
/// - 请求头中存在该键（存在即启用，值不参与判定）→ 响应 `Set-Cookie` 写回
///   内存 CookieStore 并按域持久化（[`LegadoClient::collect_response`] /
///   [`LegadoClient::collect_raw_response`]）；
/// - 不存在该键 → 写侧整体跳过（响应 cookie 不进内存 jar、不落 DB）；
/// - 该头是**内部标记**，发送前在 [`apply_headers_and_cookies`] 中剥离，
///   绝不发往真实服务器（对齐上游拦截器 `requestBuilder.removeHeader`）；
/// - 读侧（App 罐 cookie 注入，由 [`crate::cookie_jar::AppCookieJar`] 在合并
///   规则 overlay 后输出）**无条件**，不受本标记影响。
///
/// **同名风险（跟随上游）**：书源 header/规则 header 若自带同名 `CookieJar`
/// 键会被判定为启用（上游 `AnalyzeUrl` 在关闭时移除该键、启用时覆写为 "1"；
/// 本实现为「只补不覆盖」）。此为上游同名机制固有风险，不另造私有变体。
pub const COOKIE_JAR_HEADER: &str = "CookieJar";

/// 请求头中是否存在写侧 CookieJar 标记（键名大小写不敏感，存在即启用）
///
/// 对齐上游 `HttpHelper.kt:86` `request.header(cookieJarHeader) != null`。
pub fn cookie_jar_marker_present(headers: Option<&HashMap<String, String>>) -> bool {
    headers
        .map(|h| h.keys().any(|k| k.eq_ignore_ascii_case(COOKIE_JAR_HEADER)))
        .unwrap_or(false)
}

/// 响应解码闭包类型别名（降低字段类型复杂度）
type ResponseDecoderFn = dyn Fn(&[u8], &HashMap<String, String>) -> String + Send + Sync;

/// 响应体文本解码器（`(原始字节, 响应头) -> 解码文本`）
///
/// 缺省（`None`）时 [`LegadoClient::collect_response`] 沿用 reqwest
/// `Response::text()` 语义（按 `Content-Type` 的 charset 解码、缺省 UTF-8）。
/// 注册后（如 `legado-js` quickjs 档安装四级解码）改为先读取无损字节再交由
/// 解码器，从而补齐 HTML `<meta charset>` 探测与统计/启发式回退；显式
/// `charset`（`UrlOption.charset`）等调用方自身解码路径走 raw 接口，不受
/// 本配置影响。
#[derive(Clone)]
pub struct ResponseDecoder(Arc<ResponseDecoderFn>);

impl ResponseDecoder {
    /// 以闭包构造解码器
    pub fn new<F>(f: F) -> Self
    where
        F: Fn(&[u8], &HashMap<String, String>) -> String + Send + Sync + 'static,
    {
        Self(Arc::new(f))
    }

    /// 解码响应体原始字节
    pub fn decode(&self, bytes: &[u8], headers: &HashMap<String, String>) -> String {
        (self.0)(bytes, headers)
    }
}

impl std::fmt::Debug for ResponseDecoder {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("ResponseDecoder(..)")
    }
}

/// HTTP 客户端配置
///
/// 默认值参考 `HttpHelper.kt` 中 `okHttpClient` 的构建参数。
#[derive(Debug, Clone)]
pub struct LegadoClientConfig {
    /// 连接超时，默认 15s（对应 OkHttp `.connectTimeout(15, TimeUnit.SECONDS)`）
    pub connect_timeout: Duration,
    /// 请求总超时，默认 60s（对齐 OkHttp `.callTimeout(60, TimeUnit.SECONDS)`）
    ///
    /// **命名注意**：reqwest `.timeout()` 是**整次请求**超时（连接 + 发送 +
    /// 等待/读取响应），与 OkHttp `readTimeout` 的「两次读操作间空闲上限」
    /// 语义不同；本字段对齐上游 `callTimeout`，**不是 read-idle**。OkHttp 的
    /// `readTimeout(60s)` 在 reqwest 中无直接对应原语；单请求可用
    /// [`LegadoClient::get_with_timeout`] 等方法覆写本值（`$timeout` 派生用）。
    pub read_timeout: Duration,
    /// User-Agent 字符串（轮换优先级低于 `user_agents`）
    ///
    /// 缺省值 [`DEFAULT_USER_AGENT`] 是「未显式定制」哨兵：请求期
    /// [`LegadoClient::request_default_user_agent`] 会改读进程级全局
    /// （[`crate::user_agent::default_user_agent`]，即 `config:userAgent`）；
    /// 显式设为其它值时按显式值发送（不随全局设置漂移）。
    pub user_agent: String,
    /// 代理配置（单一代理，兼容旧接口）
    pub proxy: Option<ProxyConfig>,
    /// 是否接受无效证书，默认 true（对应 `SSLHelper.unsafeSSLSocketFactory`）
    pub accept_invalid_certs: bool,
    /// 是否跟随重定向，默认 true（对应 `.followRedirects(true)`）
    pub follow_redirects: bool,
    /// 重试配置（None 表示不启用重试）
    pub retry: Option<RetryConfig>,
    /// 每域名最大并发数（None 表示不限流）
    pub rate_limit: Option<usize>,
    /// 自定义 UA 列表（启用后自动添加 UA 轮换中间件）
    pub user_agents: Option<Vec<String>>,
    /// 代理池（启用后自动添加代理中间件）
    pub proxies: Option<Vec<ProxyConfig>>,
    /// SSL/TLS 配置（如设置则覆盖 `accept_invalid_certs`）
    pub ssl: Option<SslConfig>,
    /// 强制直连（禁用系统/环境代理）。默认 false 沿用 reqwest 系统代理探测；
    /// 自定义 hosts 覆盖语义（§2.20.3）要求命中域名直连目标 IP，使用方
    /// （如 hosts e2e 测试）应置 true 防止系统代理架空 hosts 解析。
    pub no_proxy: bool,
    /// 响应体文本解码器（None 沿用 reqwest `Response::text()` 语义）
    ///
    /// 仅影响文本收集路径 [`LegadoClient::collect_response`]；raw / 流式
    /// 接口始终返回无损字节。`with_proxy` / `no_redirect_variant` 派生的
    /// 客户端沿用本配置。
    pub response_decoder: Option<ResponseDecoder>,
}

impl Default for LegadoClientConfig {
    fn default() -> Self {
        Self {
            connect_timeout: Duration::from_secs(15),
            read_timeout: Duration::from_secs(60),
            // 缺省 UA 对齐上游浏览器形态（见 [`DEFAULT_USER_AGENT`] 文档）：
            // 此前 "Legado/1.0" 仅被 FFI 主链路补注入覆盖，JS 桥四池漏网，
            // 两客户端 UA 指纹不一致致 WAF cookie 跨层失效。
            // 批9b-4：Default 保持内置常量作为「未显式定制」哨兵；请求期
            // 由 [`LegadoClient::request_default_user_agent`] 读取进程级全局
            // （config:userAgent），显式定制的 config.user_agent 仍优先。
            user_agent: DEFAULT_USER_AGENT.to_string(),
            proxy: None,
            accept_invalid_certs: true,
            follow_redirects: true,
            retry: None,
            rate_limit: None,
            user_agents: None,
            proxies: None,
            ssl: None,
            no_proxy: false,
            response_decoder: None,
        }
    }
}

/// 客户端构建计数器（进程级单调递增）
///
/// 每次 `LegadoClient` 构建取一个唯一实例 ID。用于区分「共享同一
/// CookieStore 的重建客户端」（池 reset / hosts 变更重建后 store 指针
/// 不变但 client_id 必变），供上层做脑裂修复后的回归断言。
static CLIENT_BUILD_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Legado HTTP 客户端
///
/// 基于 `reqwest::Client`，附带 Cookie 存储、可选重试、按域名限流，
/// 以及可选的 UA 轮换和代理池中间件。
#[derive(Clone)]
pub struct LegadoClient {
    client: reqwest::Client,
    cookie_store: Arc<RwLock<CookieStore>>,
    config: LegadoClientConfig,
    retry_executor: Option<Arc<RetryExecutor>>,
    domain_rate_limiter: Option<Arc<DomainRateLimiter>>,
    middleware_chain: Option<Arc<MiddlewareChain>>,
    ua_rotator: Option<Arc<UserAgentRotator>>,
    proxy_pool: Option<Arc<ProxyPool>>,
    /// Cookie 持久化后端（可选，由上层注入，如 legado-ffi 的 DB 实现）
    cookie_persistence: Option<Arc<dyn CookiePersistence>>,
    /// 实例 ID（构建时取号；clone 共享同一 ID，见 [`Self::client_id`]）
    client_id: u64,
    /// 不跟随重定向的派生客户端（惰性构建 + 实例级缓存，见
    /// [`Self::no_redirect_variant`]；clone 共享缓存）
    no_redirect: Arc<OnceLock<LegadoClient>>,
    /// DNS 解析器覆盖（P3-8：书源 URL 选项 `dnsIp` 按请求自定义解析，经
    /// [`Self::with_dns_resolver`] 注入）。派生其他客户端（[`Self::with_proxy`]
    /// / [`Self::no_redirect_variant`]）时**沿用本字段**，确保自定义解析在
    /// 派生客户端上同样生效（否则 `dnsIp` + `followRedirects=false` 组合下
    /// 不跟随客户端会退回缺省解析、请求发往错误地址）。`None` = 缺省
    /// 进程级 `custom_hosts::resolver()`。
    dns_resolver_override: Option<Arc<dyn Resolve + 'static>>,
}

impl LegadoClient {
    /// 根据配置创建新的 HTTP 客户端
    pub fn new(config: LegadoClientConfig) -> LegadoResult<Self> {
        Self::build(config, None)
    }

    /// 创建带 Cookie 持久化后端的 HTTP 客户端
    ///
    /// 构建时立即从后端加载已持久化的 Cookie 到内存 CookieStore；
    /// 后续响应中的 Set-Cookie 变更会同步写回后端（按域名 upsert）。
    pub fn with_cookie_persistence(
        config: LegadoClientConfig,
        persistence: Arc<dyn CookiePersistence>,
    ) -> LegadoResult<Self> {
        Self::build(config, Some(persistence))
    }

    /// 创建复用既有内存 Cookie 存储的 HTTP 客户端（跨客户端共享 store）
    ///
    /// `store` 实例被所有持有它的客户端/池共享（如 FFI 主链路与 JS 桥四池
    /// 共享同一 `Arc<RwLock<CookieStore>>`），对齐上游单客户端单
    /// CookieStore 语义：client1 请求 403 Set-Cookie 重种后，client2 的
    /// 下一个请求即携带该 Cookie（脑裂修复，x81zws 根因）。携带
    /// `persistence` 时构建期以后端 `load_all` **合并预载**（内存已有
    /// 域按名冲突时内存值胜——重建不丢在途状态；内存没有的域补载），
    /// 响应 Set-Cookie 照常经后端写回。
    pub fn with_cookie_store(
        config: LegadoClientConfig,
        store: Arc<RwLock<CookieStore>>,
        persistence: Option<Arc<dyn CookiePersistence>>,
    ) -> LegadoResult<Self> {
        Self::build_with_store(config, persistence, Some(store))
    }

    /// 内部构建入口：可选携带 Cookie 持久化后端
    fn build(
        config: LegadoClientConfig,
        cookie_persistence: Option<Arc<dyn CookiePersistence>>,
    ) -> LegadoResult<Self> {
        Self::build_with_store(config, cookie_persistence, None)
    }

    /// 内部构建入口：可选复用既有 Cookie store + 可选持久化后端
    ///
    /// - `existing = None`：全新 store（可选从后端 `load_all` 预载，
    ///   等价原 `build` 语义）；
    /// - `existing = Some(store)`：**复用该 store 实例**（不丢内容）；
    ///   携带持久化后端时按域合并预载（见 [`Self::with_cookie_store`]）。
    ///
    /// 锁口径：后端 `load_all`（DB I/O）在 store 写锁**之外**执行；
    /// 合并预载在短 J 写锁临界区内完成（无 I/O），与
    /// `save_cookies_from_response` 的 J 锁纪律一致。
    ///
    /// DNS 解析：默认挂进程级 `custom_hosts::resolver()`（契约 §2.20.3）；
    /// 按请求自定义解析（dnsIp）经 [`Self::with_dns_resolver`] 派生，见
    /// [`Self::build_with_store_resolver`] 的 `dns_resolver_override`。
    fn build_with_store(
        config: LegadoClientConfig,
        cookie_persistence: Option<Arc<dyn CookiePersistence>>,
        existing: Option<Arc<RwLock<CookieStore>>>,
    ) -> LegadoResult<Self> {
        Self::build_with_store_resolver(config, cookie_persistence, existing, None)
    }

    /// 内部构建入口：同 [`Self::build_with_store`]，额外支持 DNS 解析器覆盖
    ///
    /// `dns_resolver_override = None` → 进程级 `custom_hosts::resolver()`
    /// （既有行为逐字节不变）；`Some(resolver)` → 本次构建改用覆盖解析器
    /// （P3-8：dnsIp 按请求自定义解析，其余配置全部沿用）。
    fn build_with_store_resolver(
        config: LegadoClientConfig,
        cookie_persistence: Option<Arc<dyn CookiePersistence>>,
        existing: Option<Arc<RwLock<CookieStore>>>,
        dns_resolver_override: Option<Arc<dyn Resolve + 'static>>,
    ) -> LegadoResult<Self> {
        // Cookie store：复用共享实例或新建（可选从持久化后端预载）
        //
        // P2-2 单罐根治：reqwest 需要 `cookie_provider` 持有 App 罐适配器，
        // 因此罐必须在 builder 构建**之前**就绪（原实现先建客户端、后建罐）。
        let cookie_store = match existing {
            // 复用共享 store（跨客户端/池，脑裂修复）：内容不丢；携带
            // 持久化后端时合并预载（内存按域优先，后端补缺）
            Some(store) => {
                if let Some(ref persistence) = cookie_persistence {
                    let entries = persistence.load_all(); // DB I/O 在 J 锁外
                    let count = entries.len();
                    let mut guard = store.write().unwrap_or_else(|p| p.into_inner());
                    for (domain, loaded) in &entries {
                        let existing_str = guard.domain_cookie_string(domain);
                        if existing_str.is_empty() {
                            guard.set_cookies_from_string(domain, loaded);
                        } else if let Some(merged) =
                            CookieStore::merge_cookies_str(loaded, &existing_str)
                        {
                            // 合并结果整体重写该域（同名键内存值胜，
                            // merge_cookies_str 后者覆盖前者）
                            guard.set_cookies_from_string(domain, &merged);
                        }
                    }
                    log::info!(
                        "共享 Cookie store 合并预载持久化后端 {} 条域名 Cookie 记录",
                        count
                    );
                }
                store
            }
            None => {
                let mut store = CookieStore::new();
                if let Some(ref persistence) = cookie_persistence {
                    let entries = persistence.load_all();
                    let count = entries.len();
                    store.load_persisted(entries);
                    log::info!("从持久化后端加载 {} 条域名 Cookie 记录", count);
                }
                Arc::new(RwLock::new(store))
            }
        };

        // P2-2 单罐根治（方案 B2）：关闭 reqwest 内置 jar，把 App 罐适配成
        // `reqwest::cookie::CookieStore`。reqwest 的 `CookieService` 位于
        // `FollowRedirect` **内层**，对每一跳请求注入、每一跳响应写回——
        // 因此 3xx 的 `Set-Cookie` 与链内新会话天然落到本罐/DB，重定向、
        // 方法改写、超时、重试语义仍全部由 reqwest 提供。
        let mut builder = ClientBuilder::new()
            .connect_timeout(config.connect_timeout)
            .timeout(config.read_timeout)
            .user_agent(&config.user_agent)
            .cookie_provider(Arc::new(AppCookieJar::new(
                Arc::clone(&cookie_store),
                cookie_persistence.clone(),
            )));

        // SSL 配置：优先使用 ssl 字段，否则回退到 accept_invalid_certs
        if let Some(ref ssl) = config.ssl {
            // P3-5：自定义 CA 解析失败显式上抛（不再静默按默认根证书连接）
            builder = ssl.apply(builder)?;
        } else if config.accept_invalid_certs {
            builder = builder.danger_accept_invalid_certs(true);
        }

        // 重定向策略（P2-19）：跟随链显式放宽到 20 跳，对齐上游 OkHttp
        // 默认（`MAX_FOLLOW_UPS = 20`）。reqwest `Policy::default()` 仅 10 跳
        // （`Policy::limited(10)`），长重定向链（站点跳登录页再跳回等）会
        // 在第 11 跳提前报 "error following redirect"。
        // 第 21 跳仍会停止：`Policy::limited(20)` 在 `previous.len() > 20`
        // 时报 TooManyRedirects（previous 含初始 URL），即最多跟随 20 跳。
        if config.follow_redirects {
            builder = builder.redirect(Policy::limited(20));
        } else {
            builder = builder.redirect(Policy::none());
        }

        // 单一代理（兼容旧接口）
        if let Some(ref proxy_cfg) = config.proxy {
            let proxy = crate::proxy::to_reqwest_proxy(proxy_cfg)?;
            builder = builder.proxy(proxy);
        } else if config.no_proxy {
            // 强制直连：屏蔽系统/环境代理探测，保证 hosts 覆盖直连语义
            builder = builder.no_proxy();
        }

        // 自定义 hosts DNS 覆盖（契约 §2.20.3，Task #73）：
        // resolver 每次解析实时读取全局映射，setCustomHosts 变更对已构建
        // 的客户端即时生效（命中映射直连 IP，未命中回落系统 DNS）。
        // P3-8：`dns_resolver_override` 非空（[`Self::with_dns_resolver`]
        // 派生，dnsIp 按请求自定义解析）时优先使用覆盖解析器——缺省
        // None 路径与改前逐字节一致。
        match dns_resolver_override.as_ref() {
            // Sized 包装：reqwest `dns_resolver` 泛型不接受 `Arc<dyn Resolve>`
            Some(resolver) => {
                builder = builder.dns_resolver(Arc::new(DynResolveBox(Arc::clone(resolver))))
            }
            None => builder = builder.dns_resolver(crate::custom_hosts::resolver()),
        }

        let client = builder
            .build()
            .map_err(|e| LegadoError::Network(format!("Failed to build HTTP client: {}", e)))?;

        // 限流器
        let domain_rate_limiter = config
            .rate_limit
            .map(|n| Arc::new(DomainRateLimiter::new(n)));

        // 重试执行器
        let retry_executor = config
            .retry
            .as_ref()
            .map(|c| Arc::new(RetryExecutor::new(c.clone())));

        // UA 轮换器
        let ua_rotator = config
            .user_agents
            .as_ref()
            .map(|agents| Arc::new(UserAgentRotator::with_agents(agents.clone())));

        // 代理池
        let proxy_pool = config
            .proxies
            .as_ref()
            .map(|proxies| Arc::new(ProxyPool::new(proxies.clone())));

        // 构建中间件链
        let middleware_chain = {
            let mut chain = MiddlewareChain::new();
            if let Some(ref rotator) = ua_rotator {
                chain.add(UserAgentMiddleware::new(Arc::clone(rotator)));
            }
            if let Some(ref pool) = proxy_pool {
                chain.add(ProxyMiddleware::new(Arc::clone(pool)));
            }
            if chain.is_empty() {
                None
            } else {
                Some(Arc::new(chain))
            }
        };

        Ok(Self {
            client,
            cookie_store,
            config,
            retry_executor,
            domain_rate_limiter,
            middleware_chain,
            ua_rotator,
            proxy_pool,
            cookie_persistence,
            client_id: CLIENT_BUILD_COUNTER.fetch_add(1, Ordering::SeqCst),
            no_redirect: Arc::new(OnceLock::new()),
            dns_resolver_override,
        })
    }

    /// 获取 UA 轮换器引用（如有）
    pub fn ua_rotator(&self) -> Option<&Arc<UserAgentRotator>> {
        self.ua_rotator.as_ref()
    }

    /// 获取代理池引用（如有）
    pub fn proxy_pool(&self) -> Option<&Arc<ProxyPool>> {
        self.proxy_pool.as_ref()
    }

    /// 获取中间件链引用（如有）
    pub fn middleware_chain(&self) -> Option<&Arc<MiddlewareChain>> {
        self.middleware_chain.as_ref()
    }

    /// 获取 CookieStore 引用
    pub fn cookie_store(&self) -> &Arc<RwLock<CookieStore>> {
        &self.cookie_store
    }

    /// 获取 Cookie 持久化后端引用（如有）
    pub fn cookie_persistence(&self) -> Option<&Arc<dyn CookiePersistence>> {
        self.cookie_persistence.as_ref()
    }

    /// 实例 ID（构建时取号，进程级唯一；clone 共享同一 ID）
    ///
    /// 用于区分「共享同一 CookieStore 的重建客户端」：池 reset / hosts
    /// 变更重建后 `cookie_store()` 指针不变但 `client_id()` 必变。
    pub fn client_id(&self) -> u64 {
        self.client_id
    }

    /// 本客户端请求期兜底 User-Agent（无调用方显式 UA 时使用）
    ///
    /// - `config.user_agent` 等于内置 [`DEFAULT_USER_AGENT`]（视为「未显式
    ///   定制」）→ 每次请求读取进程级全局
    ///   [`crate::user_agent::default_user_agent`]（`config:userAgent`；
    ///   未设置/空白回落内置默认）——用户修改设置后已构建客户端即时生效；
    /// - 显式定制为其它值 → 保持显式值，不随全局设置漂移。
    ///
    /// 对齐原版 `HttpHelper.kt:70-77` 拦截器每请求读取 `AppConfig.userAgent`。
    fn request_default_user_agent(&self) -> String {
        if self.config.user_agent == DEFAULT_USER_AGENT {
            crate::user_agent::default_user_agent()
        } else {
            self.config.user_agent.clone()
        }
    }

    /// 获取重试执行器引用（如有）
    pub fn retry_executor(&self) -> Option<&Arc<RetryExecutor>> {
        self.retry_executor.as_ref()
    }

    /// 获取域名限流器引用（如有）
    pub fn domain_rate_limiter(&self) -> Option<&Arc<DomainRateLimiter>> {
        self.domain_rate_limiter.as_ref()
    }

    /// 发送 GET 请求
    pub async fn get(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<LegadoResponse> {
        self.get_with_timeout(url, headers, None).await
    }

    /// 发送 GET 请求（可覆写本请求的总超时）
    ///
    /// `timeout` 直接设置 reqwest `RequestBuilder::timeout`：**整次请求**总超时
    /// （连接 + 发送 + 等待/读取响应），覆盖客户端默认 `.timeout(read_timeout)`；
    /// `None` 沿用客户端默认。上游 `$timeout`（OkHttp readTimeout）派生
    /// callTimeout 的接线经此覆写单请求总超时（reqwest 无 read-idle 原语）。
    pub async fn get_with_timeout(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
        timeout: Option<Duration>,
    ) -> LegadoResult<LegadoResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie（读侧不受影响）
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        // 请求级 Cookie 上下文（写侧门控 + 规则/JS Cookie overlay）：provider
        // 回调只拿得到 (headers, url)，只能经 task-local 传入
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        // HTTP 日志采集上下文（开关关闭时为 None，零额外开销；原版拦截器同款门控）
        let log = HttpLogCapture::start("GET", url, headers.as_ref(), "");
        let headers = Arc::new(headers);
        let url = url.to_string();
        let url_for_retry = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                async move {
                    // 每次尝试（重试）视为新的一次重定向链：清空「链内已刷新」集合
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.get(&url);
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        self.execute_with_retry_and_limit(
            url_for_retry.as_str(),
            save_cookies,
            cookie_ctx,
            log,
            factory,
        )
        .await
    }

    /// 发送 GET 请求并返回原始字节（用于图片等二进制资源）
    ///
    /// 注意：响应体经 [`Self::get`] 的 `response.text()` 收集后再转回字节——
    /// 非 UTF-8 字节会变成 U+FFFD，且网络层没有大小上限。二进制/大文件下载
    /// 请用 [`Self::get_bytes_capped`]（P1-1 / P1-2）。
    pub async fn get_bytes(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<Vec<u8>> {
        let resp = self.get(url, headers).await?;
        Ok(resp.body.into_bytes())
    }

    /// 发送 GET 请求并按**流式上限**读取原始字节（下载：二进制无损 + 内存有界）
    ///
    /// 与 [`Self::get_bytes`] 的区别（P1-1 / P1-2）：
    /// - 响应体经 [`crate::response::LegadoStreamResponse::next_chunk`] 逐块
    ///   累计，超过 `max_bytes` 立即中止，**不把完整响应体读入内存**；
    ///   `Content-Length` 已声明超限时在读取任何 body 字节前快速拒绝；
    /// - 全程不做 UTF-8 文本解码（`response.text()` 会把非 UTF-8 字节替换成
    ///   U+FFFD），返回的字节可原样落盘；
    /// - 非 2xx 返回 [`LegadoError::Network`]（对齐上游 `URL.openStream()` 对
    ///   错误状态抛异常，避免把错误页当下载结果写入磁盘）。
    ///
    /// 请求语义（默认头 / Cookie 注入与写侧门控 / 客户端级重试 / 按域名限流 /
    /// UA 轮换与代理中间件）与 [`Self::get_raw`] 一致；域名限流许可随响应体
    /// 消费结束释放（[`Self::send_stream`] 持有）。
    pub async fn get_bytes_capped(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
        max_bytes: u64,
    ) -> LegadoResult<Vec<u8>> {
        let mut request = crate::request::LegadoRequest::get(url);
        if let Some(headers) = headers {
            request.headers = headers;
        }
        let mut response = self.send_stream(&request).await?;

        if !response.is_success() {
            return Err(LegadoError::Network(format!(
                "HTTP {}: {url}",
                response.status()
            )));
        }

        // Content-Length 快拒：声明值已超限时不必读 body（声明值可被服务端
        // 伪造得更小，逐块累计仍会兜底）
        if let Some(declared) = response.content_length() {
            if declared > max_bytes {
                return Err(download_limit_error(url, declared, max_bytes));
            }
        }

        let mut body = Vec::new();
        while let Some(chunk) = response.next_chunk().await? {
            let received = body.len() as u64 + chunk.len() as u64;
            if received > max_bytes {
                return Err(download_limit_error(url, received, max_bytes));
            }
            body.extend_from_slice(&chunk);
        }
        Ok(body)
    }

    /// 发送 GET 请求并返回无损原始字节响应（Task #113：TTS 音频等二进制资源）
    ///
    /// 与 [`get_bytes`](Self::get_bytes) 的区别：本方法直接读取 `resp.bytes()`，
    /// 不经过 UTF-8 文本解码（避免二进制音频被有损转换），并保留状态码/响应头，
    /// 保留重试与限流机制。
    pub async fn get_raw(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<crate::response::LegadoRawResponse> {
        self.get_raw_with_timeout(url, headers, None).await
    }

    /// 发送 GET 请求并返回无损原始字节（可覆写本请求的总超时）
    ///
    /// `timeout` 语义同 [`Self::get_with_timeout`]：整次请求总超时，覆盖客户端
    /// 默认值；`None` 沿用默认。
    pub async fn get_raw_with_timeout(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
        timeout: Option<Duration>,
    ) -> LegadoResult<crate::response::LegadoRawResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        let log = HttpLogCapture::start("GET", url, headers.as_ref(), "");
        let headers = Arc::new(headers);
        let url = url.to_string();
        let url_for_retry = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.get(&url);
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        // 限流：获取域名许可（在整个重试期间持有）
        let _permit = if let Some(ref limiter) = self.domain_rate_limiter {
            let domain = crate::rate_limit::extract_domain(&url_for_retry);
            let slot = limiter.get_or_create(&domain);
            Some(slot.acquire().await?)
        } else {
            None
        };

        let result = if let Some(ref executor) = self.retry_executor {
            executor
                .execute_with_retry(|| async { factory().await.map_err(map_reqwest_error) })
                .await
        } else {
            factory().await.map_err(map_reqwest_error)
        };
        let response = match result {
            Ok(response) => response,
            Err(e) => {
                // 失败只记一条（重试耗尽后一次性提交，对齐原版单次调用单记录）
                if let Some(capture) = log {
                    capture.finish_failure(e.to_string());
                }
                return Err(e);
            }
        };

        self.collect_raw_response(response, &url_for_retry, save_cookies, &cookie_ctx, log)
            .await
    }

    /// 发送 POST 请求并返回无损原始字节（供 charset=gbk 等响应解码）
    pub async fn post_raw(
        &self,
        url: &str,
        body: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<crate::response::LegadoRawResponse> {
        self.post_raw_with_timeout(url, body, headers, None).await
    }

    /// 发送 POST 请求并返回无损原始字节（可覆写本请求的总超时）
    ///
    /// `timeout` 语义同 [`Self::get_with_timeout`]：整次请求总超时，覆盖客户端
    /// 默认值；`None` 沿用默认。
    pub async fn post_raw_with_timeout(
        &self,
        url: &str,
        body: &str,
        headers: Option<HashMap<String, String>>,
        timeout: Option<Duration>,
    ) -> LegadoResult<crate::response::LegadoRawResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        let log = HttpLogCapture::start("POST", url, headers.as_ref(), body);
        let headers = Arc::new(headers);
        let url = url.to_string();
        let body = body.to_string();
        let url_for_retry = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                let body = body.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.post(&url).body(body);
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        let _permit = if let Some(ref limiter) = self.domain_rate_limiter {
            let domain = crate::rate_limit::extract_domain(&url_for_retry);
            let slot = limiter.get_or_create(&domain);
            Some(slot.acquire().await?)
        } else {
            None
        };

        let result = if let Some(ref executor) = self.retry_executor {
            executor
                .execute_with_retry(|| async { factory().await.map_err(map_reqwest_error) })
                .await
        } else {
            factory().await.map_err(map_reqwest_error)
        };
        let response = match result {
            Ok(response) => response,
            Err(e) => {
                if let Some(capture) = log {
                    capture.finish_failure(e.to_string());
                }
                return Err(e);
            }
        };

        self.collect_raw_response(response, &url_for_retry, save_cookies, &cookie_ctx, log)
            .await
    }

    /// 发送 POST 请求
    pub async fn post(
        &self,
        url: &str,
        body: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<LegadoResponse> {
        self.post_with_timeout(url, body, headers, None).await
    }

    /// 发送 POST 请求（可覆写本请求的总超时）
    ///
    /// `timeout` 语义同 [`Self::get_with_timeout`]：整次请求总超时，覆盖客户端
    /// 默认值；`None` 沿用默认。
    pub async fn post_with_timeout(
        &self,
        url: &str,
        body: &str,
        headers: Option<HashMap<String, String>>,
        timeout: Option<Duration>,
    ) -> LegadoResult<LegadoResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        let log = HttpLogCapture::start("POST", url, headers.as_ref(), body);
        let headers = Arc::new(headers);
        let url = url.to_string();
        let body = body.to_string();
        let url_for_retry = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                let body = body.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.post(&url).body(body);
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        self.execute_with_retry_and_limit(
            url_for_retry.as_str(),
            save_cookies,
            cookie_ctx,
            log,
            factory,
        )
        .await
    }

    /// 发送 multipart/form-data 上传请求（§2.51 直链上传专用出口）
    ///
    /// 与 [`Self::post`] 同语义：默认头 / UA / DB Cookie 合并 / 写侧 `CookieJar`
    /// 门控 / 代理 / 限流 / 客户端级重试 / HTTP 日志采集逐项一致；差异仅在请求体
    /// ——按 [`MultipartPart`] 列表手工构造 multipart 字节（对齐上游
    /// `OkHttpUtils.postMultipart`：文本字段 `addFormDataPart(name, value)`，
    /// 文件部件 `addFormDataPart(name, fileName, requestBody)`）。
    ///
    /// `media_type` 对应上游 `MultipartBody.Builder.setType(type)`：缺省或
    /// `multipart/form-data` 时构造 `multipart/form-data; boundary=…`；显式
    /// 其它值原样作为整体 Content-Type 前缀（仍追加 boundary）。
    ///
    /// **日志不落文件内容**：HTTP 采集只记录「部件数 + 字节数」摘要，避免把
    /// 数十 MB 上传体写入环形日志。
    pub async fn post_multipart(
        &self,
        url: &str,
        parts: &[MultipartPart],
        media_type: Option<&str>,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<LegadoResponse> {
        let boundary = generate_multipart_boundary();
        let (body, content_type) = build_multipart_body(parts, media_type, &boundary)?;
        // P1-1：共享客户端 `.timeout(read_timeout)` 是**总请求**超时（连接 +
        // 发送 + 等待响应），100 MiB 载荷在慢链路上必然超过 60s。上传出口按
        // 实际载荷大小覆写单请求超时，避免大文件被客户端级超时提前掐断。
        let request_timeout = upload_request_timeout(&self.config, body.len());
        // 整体 Content-Type 由请求体决定（对齐 OkHttp：`body.contentType()`
        // 在发送时覆盖手动设置的同名头）；Content-Length 由 reqwest 按实际体长
        // 生成。用户选项里的同名头一并剔除，避免残留旧值导致服务端解析失败。
        let mut headers = headers;
        if let Some(h) = headers.as_mut() {
            h.retain(|k, _| {
                !k.eq_ignore_ascii_case("content-type") && !k.eq_ignore_ascii_case("content-length")
            });
        }
        // Bytes 让重试工厂每次 clone 只增引用计数（大文件不重复拷贝）
        let body = bytes::Bytes::from(body);
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        let log_body = format!(
            "[multipart 上传体已省略：{} 个部件，{} 字节]",
            parts.len(),
            body.len()
        );
        let log = HttpLogCapture::start("POST", url, headers.as_ref(), &log_body);
        // 请求级 Cookie 上下文（写侧门控 + 规则/JS Cookie overlay）
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        let headers = Arc::new(headers);
        let url = url.to_string();
        let url_for_retry = url.clone();
        let content_type = Arc::new(content_type);
        let fallback_ua = self.request_default_user_agent();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = self.client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                let body = body.clone();
                let content_type = Arc::clone(&content_type);
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client
                            .post(&url)
                            .header("Content-Type", content_type.as_str())
                            .body(body)
                            // P1-1：覆写客户端级总超时（按载荷大小估算的上传预算）
                            .timeout(request_timeout);
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        self.execute_with_retry_and_limit(
            url_for_retry.as_str(),
            save_cookies,
            cookie_ctx,
            log,
            factory,
        )
        .await
    }

    /// 发送 HEAD 请求
    pub async fn head(
        &self,
        url: &str,
        headers: Option<HashMap<String, String>>,
    ) -> LegadoResult<LegadoResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie
        let save_cookies = cookie_jar_marker_present(headers.as_ref());
        let cookie_ctx = build_cookie_context(url, headers.as_ref(), save_cookies);
        let log = HttpLogCapture::start("HEAD", url, headers.as_ref(), "");
        let headers = Arc::new(headers);
        let url = url.to_string();
        let url_for_retry = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.head(&url);
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        self.execute_with_retry_and_limit(
            url_for_retry.as_str(),
            save_cookies,
            cookie_ctx,
            log,
            factory,
        )
        .await
    }

    /// 发送通用请求（基于 `LegadoRequest`）
    pub async fn send(
        &self,
        request: &crate::request::LegadoRequest,
    ) -> LegadoResult<LegadoResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        let method = request.method.to_reqwest();
        let url = request.url.clone();
        let body = request.body.clone();
        let timeout = request.timeout;
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie
        let save_cookies = cookie_jar_marker_present(Some(&request.headers));
        let cookie_ctx = build_cookie_context(&request.url, Some(&request.headers), save_cookies);
        let method_label = request.method.as_str();
        let log = HttpLogCapture::start(
            method_label,
            &request.url,
            Some(&request.headers),
            request.body.as_deref().unwrap_or(""),
        );
        let headers = Arc::new(Some(request.headers.clone()));

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                let body = body.clone();
                let method = method.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.request(method, &url);
                        if let Some(ref b) = body {
                            req = req.body(b.clone());
                        }
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        self.execute_with_retry_and_limit(&request.url, save_cookies, cookie_ctx, log, factory)
            .await
    }

    /// 发送通用请求并返回**流式**原始字节响应（大文件：字节流直写盘）
    ///
    /// 与 [`Self::send`] 同语义：URL/方法/请求体/超时/默认头/Cookie 注入与写侧
    /// 门控（`CookieJar` 标记）/客户端级重试/按域名限流/UA 轮换与代理中间件
    /// 逐项一致；差异仅在于响应体**不在此处读取**——返回
    /// [`crate::response::LegadoStreamResponse`] 供调用方经
    /// [`crate::response::LegadoStreamResponse::next_chunk`] 逐块消费（音频文件
    /// 可达数十 MB，禁止整文件入内存）。域名限流许可随响应持有至流结束/结构
    /// 丢弃，与 [`Self::get_raw`] 在响应体读完后释放等价。
    ///
    /// **timing 事件**：本路径不产生 `timing::emit_request`（TTFB 与 body 时长
    /// 的分界要在调用方消费完响应体后才可知，此处不伪造 body 时长）。
    pub async fn send_stream(
        &self,
        request: &crate::request::LegadoRequest,
    ) -> LegadoResult<crate::response::LegadoStreamResponse> {
        let client = self.client.clone();
        let fallback_ua = self.request_default_user_agent();
        let method = request.method.to_reqwest();
        let url = request.url.clone();
        let body = request.body.clone();
        let timeout = request.timeout;
        // 写侧门控：请求头携带 CookieJar 标记才写回响应 cookie（读侧不受影响）
        let save_cookies = cookie_jar_marker_present(Some(&request.headers));
        let cookie_ctx = build_cookie_context(&request.url, Some(&request.headers), save_cookies);
        let log = HttpLogCapture::start(
            request.method.as_str(),
            &request.url,
            Some(&request.headers),
            request.body.as_deref().unwrap_or(""),
        );
        let headers = Arc::new(Some(request.headers.clone()));
        // cookie 写回需要原始请求 URL（closure 消费 url 之后仍可用）
        let original_url = url.clone();

        let factory = {
            let ctx_for_send = Arc::clone(&cookie_ctx);
            move || {
                let client = client.clone();
                let cookie_ctx = Arc::clone(&ctx_for_send);
                let fallback_ua = fallback_ua.clone();
                let headers = Arc::clone(&headers);
                let url = url.clone();
                let body = body.clone();
                let method = method.clone();
                async move {
                    cookie_ctx.begin_attempt();
                    with_cookie_context(cookie_ctx, async move {
                        let mut req = client.request(method, &url);
                        if let Some(ref b) = body {
                            req = req.body(b.clone());
                        }
                        if let Some(t) = timeout {
                            req = req.timeout(t);
                        }
                        req = apply_default_headers_static(req);
                        req =
                            apply_headers_and_cookies(req, (*headers).clone(), fallback_ua.clone());
                        req.send().await
                    })
                    .await
                }
            }
        };

        // 限流：获取域名许可（持有至响应体消费结束——随响应结构一并释放）
        let permit = if let Some(ref limiter) = self.domain_rate_limiter {
            let domain = crate::rate_limit::extract_domain(&request.url);
            let slot = limiter.get_or_create(&domain);
            Some(slot.acquire().await?)
        } else {
            None
        };

        let result = if let Some(ref executor) = self.retry_executor {
            executor
                .execute_with_retry(|| async { factory().await.map_err(map_reqwest_error) })
                .await
        } else {
            factory().await.map_err(map_reqwest_error)
        };
        let raw_response = match result {
            Ok(response) => response,
            Err(e) => {
                if let Some(capture) = log {
                    capture.finish_failure(e.to_string());
                }
                return Err(e);
            }
        };

        // 全量捕获最终响应的 Set-Cookie（HashMap 会折叠同名多值，见
        // `collect_set_cookie_values` 文档）；provider 已逐跳写回的路径下
        // 不再重复落库（`wrote_any`），故先判写回条件、条件成立才收集，
        // 省一次响应头分配（P2-2 写放大）
        let final_writeback = save_cookies && !cookie_ctx.wrote_any();
        let set_cookie_values = if final_writeback {
            collect_set_cookie_values(raw_response.headers())
        } else {
            Vec::new()
        };
        let final_url = raw_response.url().to_string();
        let stream = crate::response::LegadoStreamResponse::new(raw_response, permit);
        // 流式路径响应体尚未读取（无 peep 能力）：只记录响应头/状态，body 留空
        if let Some(capture) = log {
            let content_type = stream.content_type().map(String::as_str);
            capture.finish_success(stream.status() as i32, stream.headers(), "", content_type);
        }
        // 写侧 CookieJar 门控：Set-Cookie 随响应头到达，立即写回（与 get_raw
        // 在响应体读完后写回的可见结果一致；流式路径不能等 body 结束）
        if final_writeback {
            self.save_cookies_from_response(&original_url, &final_url, &set_cookie_values);
        }
        Ok(stream)
    }

    /// 创建使用自定义代理的客户端副本（对应 Kotlin `getProxyClient`）
    ///
    /// 保留原客户端的 Cookie 持久化后端（共享同一 `Arc`）与既有
    /// Cookie store 实例（共享同一 `Arc`，副本与原件同罐——脑裂修复
    /// 后 `with_proxy` 不得另开新 store）。
    pub fn with_proxy(&self, proxy_url: &str) -> LegadoResult<Self> {
        let mut config = self.config.clone();
        config.proxy = Some(ProxyConfig::from_url(proxy_url));
        // P3-8：沿用本实例的 DNS 解析器覆盖（`dnsIp` 自定义解析），确保
        // 代理派生不丢失自定义解析（与 `no_redirect_variant` 同口径）。
        Self::build_with_store_resolver(
            config,
            self.cookie_persistence.clone(),
            Some(self.cookie_store.clone()),
            self.dns_resolver_override.clone(),
        )
    }

    /// 创建仅替换 DNS 解析方式的客户端副本（P3-8，书源 URL 选项 `dnsIp`）
    ///
    /// 沿用本实例**全部配置**（连接/总超时、UA、SSL 证书策略、重定向、
    /// 代理、限流、重试、UA 轮换、代理池、响应解码器）并复用**同一**
    /// CookieStore 与持久化后端（与 [`Self::with_proxy`] 派生同语义——
    /// 副本与原件同罐），仅构建期把域名解析实现替换为 `resolver`。
    ///
    /// 对齐上游 `AnalyzeUrl.getClient()`（AnalyzeUrl.kt:638-670）：`dnsIp`
    /// 非空时先 `getProxyClient(proxy)` 派生代理客户端，再 `newBuilder()`
    /// 覆盖 `dns { hostname -> inetAddress ?: Dns.SYSTEM }`——调用方应先
    /// [`Self::with_proxy`]（如有代理）再经本方法覆盖解析。
    ///
    /// 派生成本与 [`Self::with_proxy`] 相同（新建 reqwest 连接池 + 携带
    /// 持久化后端时一次 `load_all` 合并预载）；`dnsIp` 请求低频，按请求
    /// 派生可接受。缺省路径（不经本方法）仍挂进程级
    /// `custom_hosts::resolver()`，行为不变。
    pub fn with_dns_resolver(&self, resolver: Arc<dyn Resolve + 'static>) -> LegadoResult<Self> {
        Self::build_with_store_resolver(
            self.config.clone(),
            self.cookie_persistence.clone(),
            Some(self.cookie_store.clone()),
            Some(resolver),
        )
    }

    /// 派生「不跟随重定向」客户端（P2-19 批3，urlOption `followRedirects=false`）
    ///
    /// 除 `follow_redirects=false` 外沿用本实例配置，并复用**同一**
    /// CookieStore 与持久化后端（Set-Cookie 写回/共享罐语义不变）。首次构建
    /// 后缓存于本实例（clone 共享同一 `OnceLock`），后续请求复用该连接池
    /// ——对齐上游 `AnalyzeUrl.getClient()` → `buildRequestClient`
    /// （OkHttp `newBuilder()` 派生客户端共享连接池/调度器）；reqwest 无共享
    /// 池 API，故以实例级缓存第二池等价（FFI 主链路共享客户端 clone 四处
    /// 复用 → 进程级第二池）。
    ///
    /// 并发首次构建时先装入者胜（同配置、构建无副作用）。`follow_redirects`
    /// 为 `true`/缺省时调用方不应使用本方法（沿用原客户端即可，20 跳策略
    /// 见 [`Self::build_with_store`]）。
    ///
    /// **构建权衡（审查 P3 确认）**：首次派生复用 [`Self::build_with_store`]，
    /// 携带持久化后端时会再执行一次 `load_all` 合并预载（DB I/O；内存值同名
    /// 冲突时胜出、幂等，且不持任何池槽位锁）——一次性成本，缓存后不再发生；
    /// 取舍与 `http_state::shared_client` 主客户端构建同款（重启/重建场景以
    /// DB 兜底补齐内存缺口，避免第二池冷启动丢持久化 Cookie）。
    pub fn no_redirect_variant(&self) -> LegadoResult<Self> {
        if let Some(client) = self.no_redirect.get() {
            return Ok(client.clone());
        }
        let mut config = self.config.clone();
        config.follow_redirects = false;
        // P3-8 修正：沿用本实例的 DNS 解析器覆盖（`dnsIp` 自定义解析），
        // 否则 `dnsIp` + `followRedirects=false` 组合下不跟随客户端会退回
        // 缺省解析、请求发往错误地址（审查发现）。
        let variant = Self::build_with_store_resolver(
            config,
            self.cookie_persistence.clone(),
            Some(Arc::clone(&self.cookie_store)),
            self.dns_resolver_override.clone(),
        )?;
        let _ = self.no_redirect.set(variant.clone());
        // 并发竞争时返回先装入者（同配置，等价）
        Ok(self.no_redirect.get().cloned().unwrap_or(variant))
    }

    // ---------- 内部方法 ----------

    /// 带重试和限流的请求执行核心
    ///
    /// `factory` 是一个请求工厂：每次调用时重建 RequestBuilder 并发送，
    /// 以支持重试时重新发起请求（`RequestBuilder` 在 `send()` 后被消费）。
    ///
    /// `cookie_ctx`：请求级 Cookie 上下文（写侧门控 + overlay；每次尝试由
    /// 工厂内 `begin_attempt` 重置链内已刷新集合）。最终响应的兜底写回仅
    /// 在 provider 未写过（`wrote_any` 为假）时执行，避免同一响应重复落库。
    ///
    /// `log` 为 HTTP 日志采集上下文（开关关闭时为 None）：**重试耗尽后只在
    /// 最终结果处提交一条**（成功或失败），对齐原版拦截器「一次调用一条记录」。
    async fn execute_with_retry_and_limit<F, Fut>(
        &self,
        url: &str,
        save_cookies: bool,
        cookie_ctx: Arc<CookieRequestContext>,
        log: Option<HttpLogCapture>,
        factory: F,
    ) -> LegadoResult<LegadoResponse>
    where
        F: Fn() -> Fut,
        Fut: std::future::Future<Output = Result<reqwest::Response, reqwest::Error>>,
    {
        let t0 = Instant::now();

        // 限流：获取域名许可（在整个重试期间持有）
        let _permit = if let Some(ref limiter) = self.domain_rate_limiter {
            let domain = crate::rate_limit::extract_domain(url);
            let slot = limiter.get_or_create(&domain);
            Some(slot.acquire().await?)
        } else {
            None
        };

        let result = if let Some(ref executor) = self.retry_executor {
            executor
                .execute_with_retry(|| async { factory().await.map_err(map_reqwest_error) })
                .await
        } else {
            factory().await.map_err(map_reqwest_error)
        };
        let raw_response = match result {
            Ok(response) => response,
            Err(e) => {
                if let Some(capture) = log {
                    capture.finish_failure(e.to_string());
                }
                return Err(e);
            }
        };

        // 分段计时：TTFB=发送到收到响应头；对端地址用于判断 IPv4/IPv6
        let ttfb = t0.elapsed();
        let remote = raw_response.remote_addr();

        let response = self
            .collect_response(raw_response, url, save_cookies, &cookie_ctx, log)
            .await?;

        let body_dur = t0.elapsed() - ttfb;
        crate::timing::emit_request(url, ttfb, body_dur, remote);

        Ok(response)
    }

    /// 收集响应数据并保存 Cookie
    ///
    /// `save_cookies`：写侧门控（请求头带 [`COOKIE_JAR_HEADER`] 标记时为 true）。
    /// false 时响应 `Set-Cookie` 整体跳过（不进内存 jar、不落 DB）；读侧注入
    /// 由 App 罐适配器无条件完成，与此无关。
    ///
    /// `cookie_ctx`：本逻辑请求的上下文；provider 已在每跳响应头到达时写回
    /// （含 3xx）。此处仅在 provider 未写过时兜底写最终响应（防御上下文丢失），
    /// 避免重复 DB 写。
    ///
    /// `log`：HTTP 日志采集上下文（成功/响应体读取失败时在此提交一条）。
    async fn collect_response(
        &self,
        response: reqwest::Response,
        original_url: &str,
        save_cookies: bool,
        cookie_ctx: &Arc<CookieRequestContext>,
        log: Option<HttpLogCapture>,
    ) -> LegadoResult<LegadoResponse> {
        let final_url = response.url().to_string();
        let status = response.status().as_u16();

        // 全量 Set-Cookie（HashMap 收头会折叠同名多值，故先单独取）；
        // provider 已逐跳写回时无需兜底，先判条件再收集（P2-2）
        let final_writeback = save_cookies && !cookie_ctx.wrote_any();
        let set_cookie_values = if final_writeback {
            collect_set_cookie_values(response.headers())
        } else {
            Vec::new()
        };

        // 收集响应头
        let mut headers = HashMap::new();
        for (name, value) in response.headers() {
            if let Ok(v) = value.to_str() {
                headers.insert(name.as_str().to_string(), v.to_string());
            }
        }

        // 保存 Set-Cookie 到 CookieStore（仅带写侧标记的请求；provider 已写则跳过）
        if final_writeback {
            self.save_cookies_from_response(original_url, &final_url, &set_cookie_values);
        }

        // 读取响应体：
        // - 注册了 [`ResponseDecoder`]（legado-js quickjs 档安装四级解码）→
        //   读取无损字节后交解码器，补 HTML meta / 探测回退；
        // - 未注册 → 保持 reqwest `Response::text()` 既有正确路径（Content-Type
        //   charset / UTF-8）不变。
        let body = if let Some(decoder) = self.config.response_decoder.as_ref() {
            match response.bytes().await {
                Ok(bytes) => decoder.decode(&bytes, &headers),
                Err(e) => {
                    let msg = format!("Failed to read response body: {}", e);
                    if let Some(capture) = log {
                        capture.finish_failure(msg.clone());
                    }
                    return Err(LegadoError::Network(msg));
                }
            }
        } else {
            match response.text().await {
                Ok(body) => body,
                Err(e) => {
                    let msg = format!("Failed to read response body: {}", e);
                    if let Some(capture) = log {
                        capture.finish_failure(msg.clone());
                    }
                    return Err(LegadoError::Network(msg));
                }
            }
        };

        if let Some(capture) = log {
            let content_type = response_header(&headers, "content-type");
            capture.finish_success(status as i32, &headers, &body, content_type);
        }

        Ok(LegadoResponse {
            status,
            headers,
            body,
            url: final_url,
        })
    }

    /// 收集二进制响应数据并保存 Cookie（Task #113：无损字节读取，对照 [`collect_response`](Self::collect_response)）
    ///
    /// `save_cookies` / `cookie_ctx` 语义同 [`Self::collect_response`]（写侧门控 +
    /// provider 去重）。
    /// `log` 同 [`Self::collect_response`]：仅在采集开启时把字节按有损 UTF-8
    /// 解码进日志（二进制体由上层按 `Content-Type` 判为 `[binary body omitted]`）。
    async fn collect_raw_response(
        &self,
        response: reqwest::Response,
        original_url: &str,
        save_cookies: bool,
        cookie_ctx: &Arc<CookieRequestContext>,
        log: Option<HttpLogCapture>,
    ) -> LegadoResult<crate::response::LegadoRawResponse> {
        let final_url = response.url().to_string();
        let status = response.status().as_u16();

        // 全量 Set-Cookie（HashMap 收头会折叠同名多值）；provider 已逐跳
        // 写回时无需兜底，先判条件再收集（P2-2）
        let final_writeback = save_cookies && !cookie_ctx.wrote_any();
        let set_cookie_values = if final_writeback {
            collect_set_cookie_values(response.headers())
        } else {
            Vec::new()
        };

        // 收集响应头
        let mut headers = HashMap::new();
        for (name, value) in response.headers() {
            if let Ok(v) = value.to_str() {
                headers.insert(name.as_str().to_string(), v.to_string());
            }
        }

        // 保存 Set-Cookie 到 CookieStore（仅带写侧标记的请求；provider 已写则跳过）
        if final_writeback {
            self.save_cookies_from_response(original_url, &final_url, &set_cookie_values);
        }

        // 读取原始字节（不经 UTF-8 解码）
        let body = match response.bytes().await {
            Ok(bytes) => bytes.to_vec(),
            Err(e) => {
                let msg = format!("Failed to read response bytes: {}", e);
                if let Some(capture) = log {
                    capture.finish_failure(msg.clone());
                }
                return Err(LegadoError::Network(msg));
            }
        };

        if let Some(capture) = log {
            let text = String::from_utf8_lossy(&body);
            let content_type = response_header(&headers, "content-type");
            capture.finish_success(status as i32, &headers, &text, content_type);
        }

        Ok(crate::response::LegadoRawResponse {
            status,
            headers,
            body,
            url: final_url,
        })
    }

    /// 把最终响应的全量 `Set-Cookie` 写回 App 罐
    ///
    /// 正常路径下 reqwest 的 `CookieService` 已在**每一跳**响应头到达时经
    /// [`crate::cookie_jar::AppCookieJar::set_cookies`] 写回（含 3xx），本函数
    /// 只在 provider 未写过时兜底（防御请求级上下文丢失），由调用方用
    /// `cookie_ctx.wrote_any()` 去重，避免同一响应重复落库。
    ///
    /// `set_cookie_values` 必须是**全量**多条（不得先折叠成 HashMap——同名
    /// 多值折叠会丢掉除最后一条外的全部 `Set-Cookie`，见
    /// [`collect_set_cookie_values`]）。解析后的 `pairs` 交给
    /// [`persist_cookie_pairs`]，后者只把本次键值对（而非整域视图）传给
    /// DB 与 JS 罐写穿（P1-1）。
    ///
    /// 锁纪律与锁序不变式见 [`persist_cookie_pairs`]（D → J → 释放 J →
    /// 持久化 → 释放 D → JS 罐写穿 observer）；`cookies` 行与 JS 侧共享，
    /// 空视图不删行（「本次未贡献可解析 name=value」不能证明 jar 独占该行）。
    fn save_cookies_from_response(
        &self,
        original_url: &str,
        final_url: &str,
        set_cookie_values: &[String],
    ) {
        if set_cookie_values.is_empty() {
            return;
        }
        // 优先使用 final_url 提取 domain
        let url_for_cookie = if final_url.is_empty() {
            original_url
        } else {
            final_url
        };
        let domain = extract_domain_for_cookie(url_for_cookie);
        let pairs: Vec<(String, String)> = set_cookie_values
            .iter()
            .filter_map(|value| crate::cookie_jar::parse_set_cookie_pair(value))
            .collect();
        if pairs.is_empty() {
            return;
        }
        persist_cookie_pairs(
            &self.cookie_store,
            self.cookie_persistence.as_deref(),
            &domain,
            &pairs,
        );
    }
}

/// 全量提取响应中的 `Set-Cookie`（同名多值逐条保留）
///
/// `LegadoResponse.headers` 是 `HashMap`（文档口径「每个头取最后一个值」），
/// `HeaderMap::iter()` 对同名多值逐条产出、`HashMap::insert` 后者覆盖前者
/// ——直接用 headers map 取 `Set-Cookie` 只会保留最后一条，普通 200 登录
/// 响应同样受影响（P2-2 附加缺陷）。写回路径必须先取全量。
fn collect_set_cookie_values(headers: &reqwest::header::HeaderMap) -> Vec<String> {
    headers
        .get_all(reqwest::header::SET_COOKIE)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .map(str::to_owned)
        .collect()
}

/// 将 reqwest::Error 映射为 LegadoError
///
/// **错误链必须透传**（V-B 网络排查教训）：reqwest `Display` 只含最外层
/// （"error sending request for url"），DNS 解析失败 / TCP 拒绝 / TLS 握手
/// 失败等真因全在 `source()` 链里。600 域名全挂时只看最外层无法区分
/// 「宿主无网」「DNS 污染」「TLS 证书」三类故障，故逐级拼出完整链。
fn reqwest_error_chain(e: &reqwest::Error) -> String {
    let mut msg = e.to_string();
    let mut src: Option<&dyn std::error::Error> = std::error::Error::source(e);
    let mut depth = 0;
    while let Some(s) = src {
        depth += 1;
        msg.push_str(&format!(" <- {}", s));
        if depth >= 5 {
            break;
        }
        src = s.source();
    }
    msg
}

/// 将 reqwest::Error 映射为 LegadoError
fn map_reqwest_error(e: reqwest::Error) -> LegadoError {
    let chain = reqwest_error_chain(&e);
    if e.is_timeout() {
        LegadoError::Timeout(format!("Request timeout: {chain}"))
    } else if e.is_connect() {
        LegadoError::Network(format!("Connection failed: {chain}"))
    } else {
        LegadoError::Network(format!("Request failed: {chain}"))
    }
}

/// [`LegadoClient::get_bytes_capped`] 的超限错误
///
/// `size` 为 `Content-Length` 声明值（快速拒绝路径）或已接收字节数（逐块
/// 累计路径）；两条路径共用同一措辞，便于上层统一识别/转发。
fn download_limit_error(url: &str, size: u64, max_bytes: u64) -> LegadoError {
    LegadoError::Network(format!(
        "下载超出大小上限：{url} 响应体 {size} 字节，超过上限 {max_bytes} 字节"
    ))
}

/// 取响应头值（键名不区分大小写；缺失返回 None）
///
/// HTTP 日志采集用：`Content-Type` 决定响应体是否按二进制省略
/// （对齐原版 `HttpLogSanitizer.isText(mediaType)`）。
fn response_header<'a>(headers: &'a HashMap<String, String>, name: &str) -> Option<&'a str> {
    headers
        .iter()
        .find(|(key, _)| key.eq_ignore_ascii_case(name))
        .map(|(_, value)| value.as_str())
}

/// 应用默认请求头（静态版本，不依赖 &self）
fn apply_default_headers_static(req: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
    req.header("Keep-Alive", "300")
        .header("Connection", "Keep-Alive")
        .header("Cache-Control", "no-cache")
}

// ---------- multipart（§2.51 直链上传） ----------

/// multipart 表单部件（对齐上游 `OkHttpUtils.postMultipart` 的两类部件）
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MultipartPart {
    /// 普通文本字段：`addFormDataPart(name, value.toString())`
    Text {
        /// 表单字段名
        name: String,
        /// 字段值（调用方已完成字符串化）
        value: String,
    },
    /// 文件部件：`addFormDataPart(name, fileName, requestBody)`
    File {
        /// 表单字段名
        name: String,
        /// 上传文件名（压缩时已改为 `<原名>.zip`）
        file_name: String,
        /// 部件 Content-Type（None → `application/octet-stream`）
        content_type: Option<String>,
        /// 文件字节（`Bytes` 让多部件共享同一载荷仅增引用计数，不逐部件拷贝）
        data: bytes::Bytes,
    },
}

/// 生成 multipart boundary（进程内单调 + 时间戳，无需额外随机数依赖）
fn generate_multipart_boundary() -> String {
    static BOUNDARY_COUNTER: AtomicU64 = AtomicU64::new(0);
    let seq = BOUNDARY_COUNTER.fetch_add(1, Ordering::Relaxed);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    format!("----LegadoBoundary{nanos:032x}{seq:016x}")
}

/// 转义 multipart 头参数中的引号/换行（对齐 OkHttp 的百分号转义口径）
fn escape_multipart_quoted(value: &str) -> String {
    value
        .replace('"', "%22")
        .replace('\r', "%0D")
        .replace('\n', "%0A")
}

/// 校验并归一 multipart 头里的 MIME 值（P2-10）
///
/// 拒绝 CR/LF 与非 ASCII 控制字符，防止部件 Content-Type 头注入或畸形头
/// （`name`/`file_name` 已按 OkHttp 口径百分号转义，MIME 值不允许转义）。
/// 空/空白值回退 `application/octet-stream`。
fn validate_multipart_media_type(raw: &str) -> LegadoResult<&str> {
    let mime = raw.trim();
    if mime.is_empty() {
        return Ok("application/octet-stream");
    }
    if !mime.is_ascii() || mime.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return Err(LegadoError::Ffi(format!(
            "multipart Content-Type 非法（含控制字符或非 ASCII）: {mime:?}"
        )));
    }
    Ok(mime)
}

/// 上传单请求超时（P1-1）
///
/// 共享客户端在构建期设置了 `.timeout(read_timeout)`（总请求超时）；上传
/// 出口按载荷大小覆写：`connect_timeout + 传输预算 + read_timeout`，传输
/// 速度按 256 KiB/s 的保守下限估算（100 MiB ≈ 400s）。小载荷至少保持
/// `read_timeout`，不因覆写缩短既有口径。
fn upload_request_timeout(config: &LegadoClientConfig, body_len: usize) -> Duration {
    const UPLOAD_RATE_FLOOR_BYTES_PER_SEC: u64 = 256 * 1024;
    let len = body_len as u64;
    let transfer_secs = len.div_ceil(UPLOAD_RATE_FLOOR_BYTES_PER_SEC);
    (config.connect_timeout + Duration::from_secs(transfer_secs) + config.read_timeout)
        .max(config.read_timeout)
}

/// 构造 multipart/form-data 请求体与整体 Content-Type
///
/// 返回 `(body_bytes, content_type)`；`content_type` 形如
/// `multipart/form-data; boundary=<boundary>`（显式 `media_type` 非空时以其
/// 为前缀，追加 boundary 参数）。
///
/// P1-2/P2-10：一次性按部件字节数预分配请求体容量（避免大载荷反复扩容
/// 拷贝），并对整体/部件 Content-Type 做头注入校验。
pub fn build_multipart_body(
    parts: &[MultipartPart],
    media_type: Option<&str>,
    boundary: &str,
) -> LegadoResult<(Vec<u8>, String)> {
    use std::io::Write;

    // 预分配：boundary 行 + 各部件头（粗略上界）+ 载荷字节 + 结束行
    let mut capacity = 0usize;
    for part in parts {
        capacity = capacity
            .saturating_add(boundary.len() + 6)
            .saturating_add(96);
        capacity = match part {
            MultipartPart::Text { name, value } => capacity
                .saturating_add(name.len())
                .saturating_add(value.len()),
            MultipartPart::File {
                name,
                file_name,
                content_type,
                data,
            } => capacity
                .saturating_add(name.len())
                .saturating_add(file_name.len())
                .saturating_add(content_type.as_deref().map(str::len).unwrap_or(0))
                .saturating_add(data.len()),
        };
    }
    capacity = capacity.saturating_add(boundary.len() + 8);
    let mut body = Vec::with_capacity(capacity);

    for part in parts {
        // 每个部件：--boundary CRLF 头 CRLF CRLF 内容 CRLF
        let _ = write!(body, "--{boundary}\r\n");
        match part {
            MultipartPart::Text { name, value } => {
                let _ = write!(
                    body,
                    "Content-Disposition: form-data; name=\"{}\"\r\n\r\n",
                    escape_multipart_quoted(name)
                );
                body.extend_from_slice(value.as_bytes());
            }
            MultipartPart::File {
                name,
                file_name,
                content_type,
                data,
            } => {
                let _ = write!(
                    body,
                    "Content-Disposition: form-data; name=\"{}\"; filename=\"{}\"\r\n",
                    escape_multipart_quoted(name),
                    escape_multipart_quoted(file_name)
                );
                let mime = content_type
                    .as_deref()
                    .map(validate_multipart_media_type)
                    .transpose()?
                    .unwrap_or("application/octet-stream");
                let _ = write!(body, "Content-Type: {mime}\r\n\r\n");
                body.extend_from_slice(data);
            }
        }
        body.extend_from_slice(b"\r\n");
    }
    let _ = write!(body, "--{boundary}--\r\n");

    let media = match media_type {
        Some(raw) => {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                "multipart/form-data"
            } else {
                validate_multipart_media_type(trimmed)?
            }
        }
        None => "multipart/form-data",
    };
    Ok((body, format!("{media}; boundary={boundary}")))
}

/// 合并 DB Cookie 与规则/自定义 Cookie 头（**按键合并、规则优先**）
///
/// 对齐上游 `AnalyzeUrl.setCookie` 中 `mergeCookies(dbCookie, ruleCookie)`：
/// 同键冲突时规则值胜，非冲突键两者都保留；任一侧为空时原样返回另一侧
/// （避免无谓的重序列化）。
///
/// **P2-2 后仅作单测参照**：实际合并已由 App 罐适配器在 reqwest
/// `CookieService` 内逐跳完成（[`crate::cookie_jar::merge_overlay_cookie_string`]，
/// 同一「规则优先」语义 + 链内新值接管）；保留本纯函数钉死 P1-2 语义基线。
#[cfg(test)]
fn merge_cookie_headers(db_cookie: &str, rule_cookie: &str) -> String {
    if db_cookie.is_empty() {
        rule_cookie.to_string()
    } else if rule_cookie.is_empty() {
        db_cookie.to_string()
    } else {
        // merge_cookies_str(a, b)：b（规则）覆盖 a（DB）的同名键
        CookieStore::merge_cookies_str(db_cookie, rule_cookie)
            .unwrap_or_else(|| rule_cookie.to_string())
    }
}

/// 应用自定义请求头（对齐上游 `AnalyzeUrl.setCookie` 语义，静态版本）
///
/// - 默认头之外的自定义头**原样应用**（语义不变，含 UA=`"null"` 移除特判）；
/// - `User-Agent`：调用方未显式提供（键名大小写不敏感）时，注入
///   `fallback_ua`（由 [`LegadoClient::request_default_user_agent`] 按
///   「显式定制 > 进程级全局 > 内置默认」解析）——对齐原版
///   `HttpHelper.kt:70-77` OkHttp 拦截器的每请求读取
///   `AppConfig.userAgent`：用户修改设置后无需重建客户端/连接池即生效；
///   已显式配置的书源/规则/接口 UA 永不覆盖；
/// - **`Cookie` 头不再在此拼装**（P2-2 单罐根治）：调用方的
///   `Cookie`（书源 header / JS `merge_js_cookies` / loginHeader）由
///   [`build_cookie_context`] 提取为请求级 overlay，最终 Cookie 头由
///   App 罐适配器（[`crate::cookie_jar::AppCookieJar`]）在 reqwest
///   `CookieService` 内逐跳合并生成——显式头会**完全屏蔽** reqwest 的
///   罐注入（其注入条件是「请求没有 Cookie 头」），是 3xx 会话丢失的根因
///   之一。
fn apply_headers_and_cookies(
    mut req: reqwest::RequestBuilder,
    headers: Option<HashMap<String, String>>,
    fallback_ua: String,
) -> reqwest::RequestBuilder {
    // 调用方是否显式提供了 UA（含 "null" 移除语义：提供过就不再补全局 UA）
    let mut has_user_agent = false;

    // 其余自定义头原样应用（跳过 Cookie，交由 app 罐适配器逐跳合并）
    if let Some(hdrs) = headers {
        for (name, value) in hdrs {
            if name.eq_ignore_ascii_case("cookie") {
                continue; // 规则/JS/登录 Cookie 走 overlay，不设显式头（见函数文档）
            }
            // 写侧门控标记头：内部头，发送前剥离（对齐上游 HttpHelper 网络
            // 拦截器 `requestBuilder.removeHeader(cookieJarHeader)`）
            if name.eq_ignore_ascii_case(COOKIE_JAR_HEADER) {
                continue;
            }
            // 特殊处理: UA 为 "null" 时移除（对应 Kotlin 拦截器逻辑）
            if name.to_lowercase() == "user-agent" {
                has_user_agent = true;
                if value == "null" {
                    continue;
                }
            }
            req = req.header(&name, &value);
        }
    }

    // 批9b-4：调用方未显式设置 UA → 注入请求期兜底 UA（默认配置下为
    // 进程级全局 config:userAgent；未设置/空白回落内置 DEFAULT_USER_AGENT）。
    // 显式 UA 优先，绝不覆盖。
    if !has_user_agent {
        req = req.header("User-Agent", fallback_ua);
    }

    req
}

/// 构造请求级 Cookie 上下文（写侧门控 + 规则/JS/登录 Cookie overlay）
///
/// - `save`：对齐上游 `HttpHelper.kt:86-97` 的写侧门控——请求头带
///   [`COOKIE_JAR_HEADER`] 标记时，reqwest 每一跳响应的 `Set-Cookie` 都写回
///   App 罐并按域持久化；无标记时 provider 整体跳过写侧；
/// - `overlay`：调用方 `Cookie` 头（大小写不敏感）解析为 `name → value`，
///   首跳按 P1-2 语义覆盖罐视图同名值；本次链中被响应刷新过的同名键在后续
///   跳让罐新值接管（[`crate::cookie_jar::merge_overlay_cookie_string`]）；
/// - overlay 归属域键取**请求 URL**：跨站重定向后 provider 的域键不匹配，
///   规则/登录 Cookie 不跨站泄漏（对齐 reqwest 跨站删 `Cookie` 头语义）。
///
/// **读侧无条件**（既有语义，不随本标记变化）：罐内该域 cookie 始终注入，
/// 与上游「读写均门控」的差异是本站既有取舍（回归用例
/// `test_without_cookie_jar_marker_skips_writeback_read_side_unchanged`）。
fn build_cookie_context(
    url: &str,
    headers: Option<&HashMap<String, String>>,
    save: bool,
) -> Arc<CookieRequestContext> {
    let rule_cookie = headers
        .and_then(|h| {
            h.iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.as_str())
        })
        .unwrap_or_default();
    let overlay = CookieStore::cookie_string_to_map(rule_cookie);
    Arc::new(CookieRequestContext::new(
        save,
        crate::cookie_store::cookie_domain_key(url),
        overlay,
    ))
}

/// 从 URL 提取 cookie domain（ETLD+1，对齐上游 `NetworkUtils.getSubDomain`）
///
/// 解析失败时回退为 URL 本身（保持「仍能按原 URL 记录 Cookie」的旧行为）。
fn extract_domain_for_cookie(url: &str) -> String {
    crate::cookie_store::cookie_domain_key(url).unwrap_or_else(|| url.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// 连接池复用验证：同一 host 的两次顺序请求应命中同一条 TCP 连接（keep-alive）
    ///
    /// 本地最小 HTTP/1.1 监听器统计 accept 次数：reqwest 池生效时 2 请求 → 仅 1
    /// accept；若每次新建连接则 2 accepts。该测试保证「共享客户端 + keep-alive」
    /// 在重复搜索时确实省去 connect+TLS（docs/LEGADO_NET_TIMING_2026-08-25.md §七）。
    #[tokio::test]
    async fn test_connection_pool_reuses_keep_alive() {
        use std::sync::atomic::{AtomicUsize, Ordering};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let accepts = Arc::new(AtomicUsize::new(0));
        let server_accepts = accepts.clone();

        // 最小 HTTP/1.1 服务器：读请求头 → 200 keep-alive 响应；同一 socket 继续等下一个请求
        let server = tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            while let Ok((mut sock, _)) = listener.accept().await {
                server_accepts.fetch_add(1, Ordering::SeqCst);
                let mut head: Vec<u8> = Vec::new();
                // 单连接处理循环：连接断开/关闭时 break 'conn，外层继续 accept 下一连接
                'conn: loop {
                    head.clear();
                    // 逐字节读到 \r\n\r\n（GET 无请求体）；读失败或客户端关闭则未读全
                    let complete = loop {
                        let mut b = [0u8; 1];
                        let n = match sock.read(&mut b).await {
                            Ok(n) => n,
                            Err(_) => break false, // 读失败：连接已断
                        };
                        if n == 0 {
                            break false; // 客户端已关闭
                        }
                        head.push(b[0]);
                        if head.ends_with(b"\r\n\r\n") {
                            break true;
                        }
                    };
                    if !complete {
                        break 'conn; // 连接断开/关闭：结束本连接，等待下一 accept
                    }
                    let resp =
                        b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok";
                    if sock.write_all(resp).await.is_err() {
                        break 'conn; // 写失败：连接已断
                    }
                }
            }
        });

        // no_proxy=true：回环测试流量不得经系统/环境变量代理路由
        //（2026-09-19 死代理实测：HTTP_PROXY 存在时本用例 127.0.0.1 流量被代理劫持而失败）
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();
        let r1 = client.get(&format!("http://{addr}/r1"), None).await;
        let r2 = client.get(&format!("http://{addr}/r2"), None).await;
        assert!(r1.is_ok() && r2.is_ok());

        assert_eq!(
            accepts.load(Ordering::SeqCst),
            1,
            "两次顺序请求应复用同一条 keep-alive 连接（仅一次 accept）"
        );
        // 断言已完成。服务器任务此刻仍阻塞在读请求/accept 上；drop 句柄后
        // 任务随 #[tokio::test] 的 runtime 销毁被取消，不悬挂、不影响断言
        drop(server);
    }

    #[test]
    fn test_default_config() {
        let cfg = LegadoClientConfig::default();
        assert_eq!(cfg.connect_timeout, Duration::from_secs(15));
        assert_eq!(cfg.read_timeout, Duration::from_secs(60));
        assert!(cfg.accept_invalid_certs);
        assert!(cfg.follow_redirects);
        assert!(cfg.retry.is_none());
        assert!(cfg.rate_limit.is_none());
    }

    /// 缺省 UA 回归防护：必须保持浏览器形态（上游 `AppConfig.kt:803-809`
    /// 桌面 Chrome UA），且与 FFI 主链路 `ensure_default_user_agent` 同串
    /// （跨 crate 钉死见 legado-ffi search.rs::test_default_user_agent_matches_net_client_default）
    #[test]
    fn test_default_user_agent_is_browser_ua() {
        // 全局 UA 覆盖为进程级状态：与本模块其他 UA 用例串行（批9b-4）
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        let cfg = LegadoClientConfig::default();
        assert_eq!(cfg.user_agent, DEFAULT_USER_AGENT);
        assert!(
            cfg.user_agent.starts_with("Mozilla/5.0")
                && cfg.user_agent.contains("Chrome/")
                && cfg.user_agent.contains("Safari/537.36"),
            "缺省 UA 应为桌面 Chrome 形态: {}",
            cfg.user_agent
        );
    }

    #[test]
    fn test_build_client() {
        let client = LegadoClient::new(LegadoClientConfig::default());
        assert!(client.is_ok());
    }

    #[test]
    fn test_build_client_with_proxy() {
        let cfg = LegadoClientConfig {
            proxy: Some(ProxyConfig::from_url("http://127.0.0.1:7890")),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg);
        assert!(client.is_ok());
    }

    /// P3-8：`with_dns_resolver` 派生——与主客户端共享同一 CookieStore
    /// （无脑裂），派生成功且原客户端不受影响。与 `with_proxy` 同派生模式
    /// （克隆配置 + 共享 Cookie 罐/持久化，仅构建期替换解析器）；dnsIp
    /// 功能判别（解析生效/配置继承）见 legado-fetcher
    /// `request_options::tests::send_raw_with_dns_ip_*`。
    #[test]
    fn test_with_dns_resolver_derives_sharing_cookie_store() {
        struct NoopResolver;
        impl Resolve for NoopResolver {
            fn resolve(&self, _name: Name) -> Resolving {
                Box::pin(async {
                    let addrs: reqwest::dns::Addrs =
                        Box::new(Vec::<std::net::SocketAddr>::new().into_iter());
                    Ok(addrs)
                })
            }
        }

        let base = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..Default::default()
        })
        .unwrap();
        let derived = base
            .with_dns_resolver(Arc::new(NoopResolver))
            .expect("dns resolver 派生应成功");
        assert!(
            Arc::ptr_eq(base.cookie_store(), derived.cookie_store()),
            "派生客户端应与主客户端共享同一 CookieStore（无脑裂）"
        );
        // 同罐实证：主客户端写入的 cookie 派生客户端可读（同一罐，非副本）
        base.cookie_store()
            .write()
            .unwrap()
            .set_cookies_from_string("p38-share.test", "share_probe=1");
        assert!(
            derived
                .cookie_store()
                .read()
                .unwrap()
                .domain_cookie_string("p38-share.test")
                .contains("share_probe=1"),
            "主客户端写入的 Cookie 派生客户端应可读（共享同一罐）"
        );
    }

    #[test]
    fn test_build_client_with_retry() {
        let cfg = LegadoClientConfig {
            retry: Some(RetryConfig::default()),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg).unwrap();
        assert!(client.retry_executor().is_some());
    }

    #[test]
    fn test_build_client_with_rate_limit() {
        let cfg = LegadoClientConfig {
            rate_limit: Some(5),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg).unwrap();
        assert!(client.domain_rate_limiter().is_some());
    }

    #[test]
    fn test_build_client_with_all_middleware() {
        let cfg = LegadoClientConfig {
            retry: Some(RetryConfig {
                max_retries: 5,
                ..Default::default()
            }),
            rate_limit: Some(10),
            proxy: Some(ProxyConfig::from_url("socks5://127.0.0.1:1080")),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg);
        assert!(client.is_ok());
        let client = client.unwrap();
        assert!(client.retry_executor().is_some());
        assert!(client.domain_rate_limiter().is_some());
    }

    #[test]
    fn test_build_client_with_user_agents() {
        let cfg = LegadoClientConfig {
            user_agents: Some(vec!["UA-Test/1.0".to_string(), "UA-Test/2.0".to_string()]),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg).unwrap();
        assert!(client.ua_rotator().is_some());
        assert!(client.middleware_chain().is_some());
        let rotator = client.ua_rotator().unwrap();
        assert_eq!(rotator.len(), 2);
    }

    #[test]
    fn test_build_client_with_proxy_pool() {
        let cfg = LegadoClientConfig {
            proxies: Some(vec![
                ProxyConfig::from_url("http://p1:8080"),
                ProxyConfig::from_url("http://p2:8080"),
            ]),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg).unwrap();
        assert!(client.proxy_pool().is_some());
        assert_eq!(client.proxy_pool().unwrap().len(), 2);
    }

    #[test]
    fn test_build_client_with_ssl_config() {
        let cfg = LegadoClientConfig {
            ssl: Some(SslConfig::unsafe_ssl()),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg);
        assert!(client.is_ok());
    }

    #[test]
    fn test_build_client_with_socks5_credentials() {
        // SOCKS5 携带 user:pass 凭据的客户端应构建成功
        //（reqwest socks feature 原生解析代理 URL 中的凭据，不实际连接）
        let cfg = LegadoClientConfig {
            proxy: Some(
                crate::proxy::parse_proxy_config("socks5://alice:secret@127.0.0.1:1080").unwrap(),
            ),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg);
        assert!(client.is_ok());
    }

    /// P3-5：坏自定义 CA 必须在客户端构建期显式失败（修复前静默忽略 → Ok）
    #[test]
    fn test_build_client_with_invalid_custom_ca_fails_explicitly() {
        let cfg = LegadoClientConfig {
            ssl: Some(SslConfig::with_ca("this is not a valid PEM")),
            ..Default::default()
        };
        let err = match LegadoClient::new(cfg) {
            Ok(_) => panic!("坏 CA 应 fail-fast 而不是静默按默认根证书连接"),
            Err(e) => e,
        };
        let msg = err.to_string();
        assert!(
            msg.contains("自定义 CA") && msg.contains("PEM 解析失败"),
            "错误须明确指向自定义 CA 配置: {msg}"
        );
    }

    #[test]
    fn test_build_client_with_full_config() {
        let cfg = LegadoClientConfig {
            user_agents: Some(vec!["Bot/1.0".to_string()]),
            proxies: Some(vec![ProxyConfig::from_url("http://proxy:8080")]),
            ssl: Some(SslConfig::default()),
            retry: Some(RetryConfig::default()),
            rate_limit: Some(5),
            ..Default::default()
        };
        let client = LegadoClient::new(cfg).unwrap();
        assert!(client.ua_rotator().is_some());
        assert!(client.proxy_pool().is_some());
        assert!(client.retry_executor().is_some());
        assert!(client.domain_rate_limiter().is_some());
        assert!(client.middleware_chain().is_some());
    }

    // ─── gzip 透明解压缩测试 ──────────────────────────────

    /// 启动一个一次性本地 HTTP 服务器，返回 gzip 压缩的响应体
    ///
    /// 返回监听地址（如 `127.0.0.1:53211`）。验证 reqwest 启用 gzip feature 后
    /// 自动设置 Accept-Encoding 并透明解压响应体（对齐上游 OkHttp 行为）。
    async fn spawn_gzip_server(plain_body: &'static str) -> std::net::SocketAddr {
        use flate2::write::GzEncoder;
        use flate2::Compression;
        use std::io::Write;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        // 预构造 gzip 压缩体
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(plain_body.as_bytes()).unwrap();
        let gzipped = encoder.finish().unwrap();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut stream, _)) = listener.accept().await {
                // 读取请求头（简化：读到空行为止，不关心具体内容）
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf).await;
                // 返回 gzip 压缩响应（仅支持单次请求）
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    gzipped.len()
                );
                let _ = stream.write_all(response.as_bytes()).await;
                let _ = stream.write_all(&gzipped).await;
                let _ = stream.flush().await;
            }
        });
        addr
    }

    #[tokio::test]
    async fn test_gzip_response_decompressed() {
        let plain = "你好，这是一段用于验证 gzip 透明解压的响应文本。hello gzip!";
        let addr = spawn_gzip_server(plain).await;

        // no_proxy=true：回环测试流量不得经系统/环境变量代理路由
        //（2026-09-19 死代理实测：HTTP_PROXY 存在时本用例 127.0.0.1 流量被代理劫持而失败）
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();
        let resp = client
            .get(&format!("http://{}/", addr), None)
            .await
            .expect("请求 gzip 服务器失败");
        assert_eq!(resp.status, 200);
        // reqwest 应已透明解压：body 为原始明文而非压缩字节
        assert_eq!(resp.body, plain);
    }

    // ─── Cookie 持久化测试（内存模拟后端） ────────────────────

    /// 测试用内存持久化后端
    ///
    /// `save` 与生产 `DbCookiePersistence` 同语义：`cookie` 是**本次变更的
    /// 键值对**（P1-1 后不再传整域视图），按键并集合并、同名 incoming 胜。
    #[derive(Default)]
    struct MockPersistence {
        data: Mutex<HashMap<String, String>>,
    }

    impl crate::cookie_store::CookiePersistence for MockPersistence {
        fn load_all(&self) -> Vec<(String, String)> {
            let guard = self.data.lock().unwrap();
            guard.iter().map(|(k, v)| (k.clone(), v.clone())).collect()
        }

        fn save(&self, tag: &str, cookie: &str) {
            let mut data = self.data.lock().unwrap();
            let merged = match data.get(tag) {
                Some(existing) => CookieStore::merge_cookies_str(existing, cookie)
                    .unwrap_or_else(|| cookie.to_string()),
                None => cookie.to_string(),
            };
            data.insert(tag.to_string(), merged);
        }
    }

    #[test]
    fn test_cookie_persistence_load_on_build() {
        // 后端预置 Cookie，构建客户端时应载入内存 CookieStore
        let persistence = Arc::new(MockPersistence::default());
        persistence.save("example.com", "session=abc123; theme=dark");

        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig::default(),
            persistence.clone(),
        )
        .unwrap();
        let store = client.cookie_store().read().unwrap();
        assert_eq!(
            store.get_key("example.com", "session"),
            Some("abc123".to_string())
        );
        assert_eq!(
            store.get_key("example.com", "theme"),
            Some("dark".to_string())
        );
    }

    #[test]
    fn test_cookie_persistence_writeback_on_set_cookie() {
        // 模拟响应 Set-Cookie 后应写回后端
        let persistence = Arc::new(MockPersistence::default());
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig::default(),
            persistence.clone(),
        )
        .unwrap();

        client.save_cookies_from_response(
            "https://www.example.com/page",
            "https://www.example.com/page",
            &["token=xyz789".to_string()],
        );

        // 内存与后端均应包含新 Cookie
        let store = client.cookie_store().read().unwrap();
        assert_eq!(
            store.get_key("example.com", "token"),
            Some("xyz789".to_string())
        );
        drop(store);
        let saved = persistence.data.lock().unwrap().get("example.com").cloned();
        assert_eq!(saved, Some("token=xyz789".to_string()));
    }

    #[test]
    fn test_cookie_persistence_not_attached_by_default() {
        // 默认构建不携带持久化后端，行为不变
        let client = LegadoClient::new(LegadoClientConfig::default()).unwrap();
        assert!(client.cookie_persistence().is_none());
    }

    // ─── 重要 1：并发同域双写（per-domain 写通道） ─────────────

    /// 并发测试用：带「慢落库」闸门的假持久化后端
    ///
    /// P1-1 后 `save` 载荷是**本次变更的键值对**（不再外传整域视图）；
    /// 本替身与生产 `DbCookiePersistence` 同语义做按键并集合并（incoming
    /// 胜）。写回串不含 `fast_when_contains` 的写方延迟 `slow_ms`，用于在
    /// `domain_write_lock`（D）缺失/失效时扩大「读-合并-写」交错窗口：
    /// 带该标记的写方先落库，随后被延迟写方以合并语义补齐并集——最终
    /// 落库行仍必须等于内存终态。
    struct GatedPersistence {
        data: Mutex<HashMap<String, String>>,
        /// 快速落库标记：写回串包含之 = 立即落库；否则慢落库
        fast_when_contains: String,
        /// 慢落库时长（毫秒）
        slow_ms: u64,
    }

    impl crate::cookie_store::CookiePersistence for GatedPersistence {
        fn load_all(&self) -> Vec<(String, String)> {
            let guard = self.data.lock().unwrap();
            guard.iter().map(|(k, v)| (k.clone(), v.clone())).collect()
        }

        fn save(&self, tag: &str, cookie: &str) {
            // 闸门：不含快速标记 → 慢落库，拉大合并窗口
            if !cookie.contains(&self.fast_when_contains) {
                std::thread::sleep(std::time::Duration::from_millis(self.slow_ms));
            }
            let mut data = self.data.lock().unwrap();
            // 生产同款合并 upsert（键并集、同名 incoming 胜）
            let merged = match data.get(tag) {
                Some(existing) => CookieStore::merge_cookies_str(existing, cookie)
                    .unwrap_or_else(|| cookie.to_string()),
                None => cookie.to_string(),
            };
            data.insert(tag.to_string(), merged);
        }
    }

    /// Cookie 串按键值对排序（顺序无关的等价断言辅助）
    fn cookie_set_sorted(cookie_str: &str) -> Vec<String> {
        let mut parts: Vec<String> = cookie_str
            .split(';')
            .map(|p| p.trim().to_string())
            .filter(|p| !p.is_empty())
            .collect();
        parts.sort();
        parts
    }

    /// 重要 1：并发同域双写，persist 后的最终状态必须等于内存终态
    ///
    /// P1-1 后写回载荷是**本次变更键**（不再外传整域视图），落库实现按键
    /// 并集合并——两线程并发写不同键时必须都留在库内（无丢更新），且最终
    /// 落库行与内存终态一致。慢落库闸门放大「读-合并-写」交错窗口：若
    /// 按域写通道（D）或合并语义失效，可能出现只留单键的落库行。
    #[test]
    fn test_concurrent_same_domain_persist_equals_memory() {
        const URL: &str = "https://www.concurrent-write.test/";
        let domain = extract_domain_for_cookie(URL);

        let persistence = Arc::new(GatedPersistence {
            data: Mutex::new(HashMap::new()),
            fast_when_contains: "kB=".to_string(),
            slow_ms: 200,
        });
        let client = Arc::new(
            LegadoClient::with_cookie_persistence(
                LegadoClientConfig::default(),
                persistence.clone(),
            )
            .unwrap(),
        );

        let a_values = vec!["kA=A".to_string()];
        let b_values = vec!["kB=B".to_string()];

        let c_a = client.clone();
        let c_b = client.clone();
        let handle_a = std::thread::spawn(move || {
            c_a.save_cookies_from_response(URL, URL, &a_values);
        });
        let handle_b = std::thread::spawn(move || {
            c_b.save_cookies_from_response(URL, URL, &b_values);
        });
        handle_a.join().unwrap();
        handle_b.join().unwrap();

        // 内存终态（两线程 jar 写入均已完成）
        let memory = {
            let store = client.cookie_store().read().unwrap();
            store.domain_cookie_string(&domain)
        };
        let saved = persistence
            .data
            .lock()
            .unwrap()
            .get(&domain)
            .cloned()
            .unwrap_or_default();

        // persist 后的最终落库状态必须等于内存终态
        assert_eq!(
            cookie_set_sorted(&saved),
            cookie_set_sorted(&memory),
            "并发同域双写：persist 后的最终落库状态必须等于内存终态（修复前过期落库可最后落库）: persisted={saved}, memory={memory}"
        );
        // 且落库行必须含双写两个键
        let saved_set = cookie_set_sorted(&saved);
        assert!(
            saved_set.contains(&"kA=A".to_string()) && saved_set.contains(&"kB=B".to_string()),
            "落库行必须含并发双写的两个键: {saved_set:?}"
        );
    }

    // ─── 重要 3：空 jar 视图不得删除共享行 ─────────────────────

    /// 重要 3：空 jar 视图（Set-Cookie 无可解析 name=value，如 `Secure; Path=/`）
    /// 不得删除该域的整条共享行
    ///
    /// 同一 DB 行由 JS 侧（sink upsert）与 HTTP jar 写回共同写入
    /// （union 合并、同键 incoming 胜）。「jar 视图为空」只说明**本次**
    /// Set-Cookie 未贡献可解析的 name=value，不能证明该行 jar 独占——
    /// 整行删除会抹掉 JS 侧 `setCookie` 写入的键（进程内内存仍命中，
    /// 重启后 JS 键丢失）。
    #[test]
    fn test_empty_jar_view_does_not_delete_shared_row() {
        let persistence = Arc::new(MockPersistence::default());
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig::default(),
            persistence.clone(),
        )
        .unwrap();

        // 模拟 JS 侧已为该域写入一个键（持久化层已有该行，且未经过 jar：
        // 客户端构建在预置行之前，jar 内该域为空）
        persistence.save("example.com", "js_key=js_val");

        // 触发一次「空 jar 视图」保存：Set-Cookie 无 name=value（解析被跳过）
        client.save_cookies_from_response(
            "https://www.example.com/page",
            "https://www.example.com/page",
            &["Secure; Path=/".to_string()],
        );

        let persisted = persistence.data.lock().unwrap();
        assert_eq!(
            persisted.get("example.com").map(String::as_str),
            Some("js_key=js_val"),
            "空 jar 视图不得删除共享行（该行含 JS 侧键；修复前整行删除导致 JS 键丢失）: {:?}",
            persisted.get("example.com")
        );
    }

    // ─── P1-1 复现：多段 TLD 站点 Cookie 隔离 ─────────────────

    /// P1-1 最小复现：两个不同 `.com.cn` 站各 Set-Cookie 一次后互访，
    /// 不应携带对方 Cookie，且持久化后端应为两条独立域名行（非塌缩的 `com.cn`）。
    #[test]
    fn test_multi_tld_sites_cookies_isolated_p1_1_repro() {
        let persistence = Arc::new(MockPersistence::default());
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig::default(),
            persistence.clone(),
        )
        .unwrap();

        // a 站 Set-Cookie
        client.save_cookies_from_response(
            "https://a.example.com.cn/",
            "https://a.example.com.cn/",
            &["siteA=alice".to_string()],
        );
        // b 站 Set-Cookie
        client.save_cookies_from_response(
            "https://b.other.com.cn/",
            "https://b.other.com.cn/",
            &["siteB=bob".to_string()],
        );

        // 持久化后端：应为两条独立域名行，而非塌缩成单行 `com.cn`
        let persisted = persistence.data.lock().unwrap();
        assert!(
            persisted.contains_key("example.com.cn"),
            "a 站域名行应为 example.com.cn"
        );
        assert!(
            persisted.contains_key("other.com.cn"),
            "b 站域名行应为 other.com.cn"
        );
        assert!(
            !persisted.contains_key("com.cn"),
            "不应存在塌缩的 com.cn 行"
        );
        drop(persisted);

        // 互访：各站请求 Cookie 仅携带自身 Cookie
        let store = client.cookie_store().read().unwrap();
        let a_cookie = store.get_cookie_string("https://a.example.com.cn/");
        let b_cookie = store.get_cookie_string("https://b.other.com.cn/");
        assert!(
            a_cookie.contains("siteA=alice"),
            "a 站应携带自身 cookie: {a_cookie}"
        );
        assert!(
            !a_cookie.contains("siteB=bob"),
            "a 站不应携带 b 站 cookie: {a_cookie}"
        );
        assert!(
            b_cookie.contains("siteB=bob"),
            "b 站应携带自身 cookie: {b_cookie}"
        );
        assert!(
            !b_cookie.contains("siteA=alice"),
            "b 站不应携带 a 站 cookie: {b_cookie}"
        );
    }

    // ─── P1-2：规则 Cookie 优先合并 ──────────────────────────

    /// P1-2 单测：`merge_cookie_headers` 按键合并、规则优先
    #[test]
    fn test_merge_cookie_headers_rule_priority_p1_2() {
        // 规则为空 → DB 原样
        assert_eq!(merge_cookie_headers("a=1; b=2", ""), "a=1; b=2");
        // DB 为空 → 规则原样
        assert_eq!(merge_cookie_headers("", "token=rule"), "token=rule");
        // 双方均空 → 空
        assert_eq!(merge_cookie_headers("", ""), "");
        // 同键冲突规则胜 + 非冲突键都保留
        let merged = merge_cookie_headers("a=1; b=2", "b=3; c=4");
        let map = crate::cookie_store::CookieStore::cookie_string_to_map(&merged);
        assert_eq!(
            map.get("a"),
            Some(&"1".to_string()),
            "DB 独有键应保留: {merged}"
        );
        assert_eq!(
            map.get("b"),
            Some(&"3".to_string()),
            "同键冲突应规则值胜: {merged}"
        );
        assert_eq!(
            map.get("c"),
            Some(&"4".to_string()),
            "规则独有键应保留: {merged}"
        );
        // 防「拼接式」误实现（`"{db}; {rule}"` 也能通过上面的 map 断言）：
        // 同键只允许出现一次，且 DB 旧值不得残留
        assert_eq!(
            merged.matches("b=").count(),
            1,
            "同键不得出现两次: {merged}"
        );
        assert!(
            !merged.contains("b=2"),
            "冲突键的 DB 值必须被覆盖: {merged}"
        );
    }

    /// P1-2 端到端：DB Cookie 与规则 Cookie 头同时存在时，请求实际携带的是
    /// 按键合并（规则优先）后的结果，而非 DB 整体替换。
    #[tokio::test]
    async fn test_cookie_merge_rule_priority_e2e_p1_2() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        // 最小 HTTP 服务器：读请求头，将收到的 Cookie 头原样回显为响应体
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            while let Ok((mut sock, _)) = listener.accept().await {
                let mut head: Vec<u8> = Vec::new();
                loop {
                    let mut b = [0u8; 1];
                    let n = match sock.read(&mut b).await {
                        Ok(n) => n,
                        Err(_) => return,
                    };
                    if n == 0 {
                        return;
                    }
                    head.push(b[0]);
                    if head.ends_with(b"\r\n\r\n") {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head).to_string();
                let cookie_value = head_str
                    .lines()
                    .find(|l| l.to_lowercase().starts_with("cookie:"))
                    .map(|l| {
                        l.split_once(':')
                            .map(|(_, v)| v)
                            .unwrap_or("")
                            .trim()
                            .to_string()
                    })
                    .unwrap_or_default();
                let body = format!("Cookie: {cookie_value}");
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                if sock.write_all(resp.as_bytes()).await.is_err() {
                    return;
                }
                let _ = sock.shutdown().await;
            }
        });

        // 预置 DB Cookie（IP 域名键为 127.0.0.1）
        let persistence = Arc::new(MockPersistence::default());
        persistence.save("127.0.0.1", "dbcookie=fromDB; dbonly=dbvalue");
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence,
        )
        .unwrap();

        // 规则 Cookie 头：与 DB 的 dbcookie 冲突（规则应胜）+ 规则独有键
        let mut headers = HashMap::new();
        headers.insert(
            "Cookie".to_string(),
            "dbcookie=fromRule; ruleonly=rulevalue".to_string(),
        );

        let resp = client
            .get(&format!("http://{addr}/"), Some(headers))
            .await
            .expect("请求回显 Cookie 服务器失败");
        let body = resp.body.as_str();
        assert!(
            body.contains("dbcookie=fromRule"),
            "同键冲突应规则 Cookie 胜: {body}"
        );
        assert!(
            !body.contains("dbcookie=fromDB"),
            "DB 同名 Cookie 应被规则覆盖: {body}"
        );
        assert!(
            body.contains("ruleonly=rulevalue"),
            "规则独有 Cookie 应保留: {body}"
        );
        assert!(
            body.contains("dbonly=dbvalue"),
            "DB 非冲突 Cookie 应保留: {body}"
        );
    }

    /// P3-4 钉死：非 Cookie 自定义头（Referer/X-*）经 `apply_headers_and_cookies`
    /// 仍原样到达服务端；UA="null" 不下发（保留旧拦截器语义，防合并重构误伤）
    #[tokio::test]
    async fn test_custom_headers_preserved_and_null_ua_skipped() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        // 最小 HTTP 服务器：把收到的请求头整体回显为响应体
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut head: Vec<u8> = Vec::new();
                loop {
                    let mut b = [0u8; 1];
                    let n = match sock.read(&mut b).await {
                        Ok(n) => n,
                        Err(_) => return,
                    };
                    if n == 0 {
                        return;
                    }
                    head.push(b[0]);
                    if head.ends_with(b"\r\n\r\n") {
                        break;
                    }
                }
                let body = String::from_utf8_lossy(&head).to_string();
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                if sock.write_all(resp.as_bytes()).await.is_err() {
                    return;
                }
                let _ = sock.shutdown().await;
            }
        });

        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        // 自定义头：Referer / X-* 必须到达；UA="null" 必须被跳过（不下发字面 "null"）
        let mut headers = HashMap::new();
        headers.insert(
            "Referer".to_string(),
            "https://referer.example/".to_string(),
        );
        headers.insert("X-Custom".to_string(), "v1".to_string());
        headers.insert("user-agent".to_string(), "null".to_string());

        let resp = client
            .get(&format!("http://{addr}/"), Some(headers))
            .await
            .expect("请求回显服务器失败");
        let body = resp.body.to_ascii_lowercase();
        assert!(
            body.contains("referer: https://referer.example/"),
            "Referer 自定义头应到达: {}",
            resp.body
        );
        assert!(
            body.contains("x-custom: v1"),
            "X-* 自定义头应到达: {}",
            resp.body
        );
        assert!(
            !body.contains("user-agent: null"),
            "UA=\"null\" 不应下发（沿用旧拦截器跳过语义）: {}",
            resp.body
        );
    }

    // ─── 批9b-4：全局 User-Agent（config:userAgent）请求期注入 ─────────

    /// 一次性回显服务器：把收到的完整请求头原样写入响应体
    async fn spawn_header_echo_server() -> std::net::SocketAddr {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut head: Vec<u8> = Vec::new();
                loop {
                    let mut b = [0u8; 1];
                    let n = match sock.read(&mut b).await {
                        Ok(n) => n,
                        Err(_) => return,
                    };
                    if n == 0 {
                        return;
                    }
                    head.push(b[0]);
                    if head.ends_with(b"\r\n\r\n") {
                        break;
                    }
                }
                let body = String::from_utf8_lossy(&head).to_string();
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
                let _ = sock.shutdown().await;
            }
        });
        addr
    }

    fn ua_header_line(body: &str, ua: &str) -> bool {
        body.to_ascii_lowercase()
            .lines()
            .any(|line| line.trim() == format!("user-agent: {}", ua.to_ascii_lowercase()))
    }

    /// 无显式 header → 请求期注入全局 UA（已构建客户端也即时生效）
    ///
    /// 语义基准：原版 `HttpHelper.kt:70-77` 每请求读取 `AppConfig.userAgent`。
    #[tokio::test]
    async fn test_global_user_agent_applied_when_header_missing() {
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        let addr = spawn_header_echo_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        // 先构建客户端、后设置全局：证明请求期读取，无需重建客户端
        crate::user_agent::set_default_user_agent(Some("GlobalUA/9.9"));

        let resp = client
            .get(&format!("http://{addr}/"), None)
            .await
            .expect("请求回显服务器失败");
        assert!(
            ua_header_line(&resp.body, "GlobalUA/9.9"),
            "未显式设置 UA 时应注入全局 UA: {}",
            resp.body
        );
    }

    /// 显式 UA（任意大小写键名）优先于全局，绝不被覆盖
    #[tokio::test]
    async fn test_explicit_user_agent_header_wins_over_global() {
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        let addr = spawn_header_echo_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        crate::user_agent::set_default_user_agent(Some("GlobalUA/9.9"));

        let mut headers = HashMap::new();
        headers.insert("user-agent".to_string(), "SourceUA/1.0".to_string());
        let resp = client
            .get(&format!("http://{addr}/"), Some(headers))
            .await
            .expect("请求回显服务器失败");
        assert!(
            ua_header_line(&resp.body, "SourceUA/1.0"),
            "书源/规则显式 UA 必须保留: {}",
            resp.body
        );
        assert!(
            !ua_header_line(&resp.body, "GlobalUA/9.9"),
            "显式 UA 存在时不得再注入全局 UA: {}",
            resp.body
        );
    }

    /// 全局空/纯空白 → 回落内置 DEFAULT_USER_AGENT
    #[tokio::test]
    async fn test_blank_global_user_agent_falls_back_to_builtin() {
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        let addr = spawn_header_echo_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        crate::user_agent::set_default_user_agent(Some("   "));
        let resp = client
            .get(&format!("http://{addr}/"), None)
            .await
            .expect("请求回显服务器失败");
        assert!(
            ua_header_line(&resp.body, DEFAULT_USER_AGENT),
            "全局 UA 为空白时应回落内置默认: {}",
            resp.body
        );
    }

    /// Default 的 UA 是「未显式定制」哨兵：不随设置时点的全局值冻结
    /// （全局在请求期读取，见 `request_default_user_agent`）
    #[test]
    fn test_default_config_user_agent_is_sentinel() {
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        crate::user_agent::set_default_user_agent(Some("BuildTimeUA/2.0"));
        assert_eq!(
            LegadoClientConfig::default().user_agent,
            DEFAULT_USER_AGENT,
            "Default 必须保持内置哨兵，不能冻结构建期全局值"
        );

        let explicit = LegadoClientConfig {
            user_agent: "ExplicitUA/3.0".to_string(),
            ..LegadoClientConfig::default()
        };
        assert_eq!(explicit.user_agent, "ExplicitUA/3.0");
    }

    /// 显式定制 `LegadoClientConfig.user_agent` 的客户端优先于全局设置
    #[tokio::test]
    async fn test_explicit_client_config_user_agent_wins_over_global() {
        let _ua_guard = crate::user_agent::UaTestGuard::new();
        let addr = spawn_header_echo_server().await;
        crate::user_agent::set_default_user_agent(Some("GlobalUA/9.9"));

        let client = LegadoClient::new(LegadoClientConfig {
            user_agent: "ExplicitClientUA/3.0".to_string(),
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/"), None)
            .await
            .expect("请求回显服务器失败");
        assert!(
            ua_header_line(&resp.body, "ExplicitClientUA/3.0"),
            "显式定制的客户端 UA 应保留: {}",
            resp.body
        );
        assert!(
            !ua_header_line(&resp.body, "GlobalUA/9.9"),
            "显式定制时不得被全局设置覆盖: {}",
            resp.body
        );
    }

    // ─── P2-19：重定向上限 20 跳（对齐上游 OkHttp） ─────────────

    /// 本地重定向链服务器（离线回环，不依赖公网）
    ///
    /// 路径约定（`N` 为链内序号）：
    /// - `/a/N`：`N < 20` → 302 `Location: /a/{N+1}`；`N == 20` → 200 `chain-a-final`
    ///   —— 恰好 20 跳后到达终态；
    /// - `/b/N`：`N <= 20` → 302 `Location: /b/{N+1}`；`N >= 21` → 200 `chain-b-final`
    ///   —— 第 21 跳目标存在但不应被客户端触达（若被触达则计数暴露）。
    ///
    /// 返回 `(监听地址, 总请求计数, /b/21 命中计数)`；计数在响应写出**前**
    /// 递增，故客户端收到响应时计数必已更新，断言无竞态。
    async fn spawn_redirect_chain_server() -> (
        std::net::SocketAddr,
        Arc<std::sync::atomic::AtomicUsize>,
        Arc<std::sync::atomic::AtomicUsize>,
    ) {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        fn chain_index(path: &str, prefix: &str) -> Option<usize> {
            path.strip_prefix(prefix)?.parse().ok()
        }

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let total = Arc::new(AtomicUsize::new(0));
        let b21_hits = Arc::new(AtomicUsize::new(0));
        let total_srv = Arc::clone(&total);
        let b21_srv = Arc::clone(&b21_hits);

        tokio::spawn(async move {
            while let Ok((mut sock, _)) = listener.accept().await {
                let total = Arc::clone(&total_srv);
                let b21 = Arc::clone(&b21_srv);
                tokio::spawn(async move {
                    // 读取请求头至 \r\n\r\n（GET 无请求体）
                    let mut head: Vec<u8> = Vec::new();
                    loop {
                        let mut b = [0u8; 1];
                        match sock.read(&mut b).await {
                            Ok(0) | Err(_) => return,
                            Ok(_) => {}
                        }
                        head.push(b[0]);
                        if head.ends_with(b"\r\n\r\n") {
                            break;
                        }
                    }
                    let head_str = String::from_utf8_lossy(&head);
                    let path = head_str
                        .lines()
                        .next()
                        .and_then(|l| l.split_whitespace().nth(1))
                        .unwrap_or("/")
                        .to_string();
                    total.fetch_add(1, Ordering::SeqCst);

                    let (status_line, location, body) = if let Some(n) = chain_index(&path, "/a/") {
                        if n < 20 {
                            ("302 Found", Some(format!("/a/{}", n + 1)), String::new())
                        } else {
                            ("200 OK", None, "chain-a-final".to_string())
                        }
                    } else if let Some(n) = chain_index(&path, "/b/") {
                        if n >= 21 {
                            b21.fetch_add(1, Ordering::SeqCst);
                        }
                        if n <= 20 {
                            ("302 Found", Some(format!("/b/{}", n + 1)), String::new())
                        } else {
                            ("200 OK", None, "chain-b-final".to_string())
                        }
                    } else {
                        ("404 Not Found", None, "not-found".to_string())
                    };

                    let mut resp = format!("HTTP/1.1 {status_line}\r\n");
                    if let Some(loc) = location {
                        resp.push_str(&format!("Location: {loc}\r\n"));
                    }
                    resp.push_str(&format!(
                        "Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    ));
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                });
            }
        });

        (addr, total, b21_hits)
    }

    /// P2-19：`follow_redirects=true` 必须能跟随 20 跳（reqwest 旧默认 10 跳会中途失败）
    ///
    /// 链 `/a/0 → ... → /a/20`：恰好 20 次 302 后到达终态 200。若上限仍为
    /// `Policy::default()`（= `limited(10)`），客户端会在 `/a/10` 处返回
    /// "error following redirect"，本用例必红。
    #[tokio::test]
    async fn test_follow_redirects_follows_20_hops() {
        let (addr, total, _b21) = spawn_redirect_chain_server().await;
        // no_proxy=true：回环测试流量不得经系统/环境变量代理路由
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/a/0"), None)
            .await
            .expect("20 跳重定向链应成功（Policy::limited(20)）");

        assert_eq!(resp.status, 200, "20 跳后应到达终态 200");
        assert_eq!(resp.body, "chain-a-final");
        assert!(
            resp.url.ends_with("/a/20"),
            "最终 URL 应为第 20 跳目标 /a/20: {}",
            resp.url
        );
        assert_eq!(
            total.load(std::sync::atomic::Ordering::SeqCst),
            21,
            "应恰好发出 21 次请求（初始 /a/0 + 20 次重定向）"
        );
    }

    /// P2-19：重定向链超过 20 跳时必须停止，第 21 跳目标不得被请求
    ///
    /// 链 `/b/0 → ... → /b/21`（`/b/21` 为终态 200）：客户端在收到 `/b/20`
    /// 的 302 时判定第 21 跳超限并返回 "error following redirect"。若上限被
    /// 放宽到 >= 21，请求会成功到达 `/b/21`（命中计数暴露），本用例必红。
    #[tokio::test]
    async fn test_follow_redirects_stops_at_21st_hop() {
        let (addr, total, b21_hits) = spawn_redirect_chain_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let err = client
            .get(&format!("http://{addr}/b/0"), None)
            .await
            .expect_err("第 21 跳必须被判超限而失败");
        let msg = format!("{err}");
        assert!(
            msg.contains("redirect"),
            "错误应来自重定向策略（error following redirect）: {msg}"
        );
        assert_eq!(
            b21_hits.load(std::sync::atomic::Ordering::SeqCst),
            0,
            "第 21 跳目标 /b/21 不得被请求"
        );
        assert_eq!(
            total.load(std::sync::atomic::Ordering::SeqCst),
            21,
            "应恰好请求 /b/0../b/20 共 21 次后停止"
        );
    }

    /// P2-19 回归：`follow_redirects=false` 仍为 `Policy::none()`——302 原样返回
    #[tokio::test]
    async fn test_no_follow_redirects_returns_302_unchanged() {
        let (addr, total, _b21) = spawn_redirect_chain_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            follow_redirects: false,
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/a/0"), None)
            .await
            .expect("Policy::none() 下 302 应作为普通响应返回");
        assert_eq!(resp.status, 302, "不跟随策略下应返回 302 原响应");
        assert_eq!(
            total.load(std::sync::atomic::Ordering::SeqCst),
            1,
            "Policy::none() 不得发出第 2 次请求"
        );
    }

    /// P2-19 批3：`no_redirect_variant` 实例级缓存、复用同一 CookieStore，
    /// 且不改变原客户端策略（原客户端仍跟随 20 跳）
    #[tokio::test]
    async fn test_no_redirect_variant_caches_and_shares_cookie_store() {
        let (addr, total, _b21) = spawn_redirect_chain_server().await;
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let v1 = client.no_redirect_variant().unwrap();
        let v2 = client.no_redirect_variant().unwrap();
        assert_eq!(
            v1.client_id(),
            v2.client_id(),
            "两次派生应命中同一缓存实例（第二池复用）"
        );
        assert_ne!(v1.client_id(), client.client_id(), "派生客户端是独立实例");
        assert!(
            Arc::ptr_eq(v1.cookie_store(), client.cookie_store()),
            "派生客户端必须复用同一 CookieStore（Set-Cookie/共享罐语义不变）"
        );

        let no_redirect_resp = v1.get(&format!("http://{addr}/a/0"), None).await.unwrap();
        assert_eq!(no_redirect_resp.status, 302, "派生客户端不跟随重定向");
        assert_eq!(
            total.load(std::sync::atomic::Ordering::SeqCst),
            1,
            "派生客户端不得跟随（仅 1 次请求）"
        );

        let default_resp = client
            .get(&format!("http://{addr}/a/0"), None)
            .await
            .unwrap();
        assert_eq!(default_resp.status, 200, "原客户端策略不受影响");
        assert_eq!(
            total.load(std::sync::atomic::Ordering::SeqCst),
            22,
            "原客户端仍跟随 20 跳（1 + 21 次请求）"
        );
    }

    // ─── 写侧 CookieJar 门控（标记头机制，批 1） ─────────────

    /// 回环服务器：记录收到的请求头全文，响应 200 + `Set-Cookie: gate_srv=...`
    ///
    /// 返回 `(地址, 最近一次请求头全文)`；请求头在写响应**之前**记录，故客户端
    /// 收到响应时记录必已就绪（无竞态）。
    async fn spawn_set_cookie_recorder() -> (std::net::SocketAddr, Arc<Mutex<String>>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let seen = Arc::new(Mutex::new(String::new()));
        let seen_srv = Arc::clone(&seen);
        tokio::spawn(async move {
            while let Ok((mut sock, _)) = listener.accept().await {
                let seen = Arc::clone(&seen_srv);
                tokio::spawn(async move {
                    // 读取请求头至 \r\n\r\n（GET 无请求体）
                    let mut head: Vec<u8> = Vec::new();
                    loop {
                        let mut b = [0u8; 1];
                        match sock.read(&mut b).await {
                            Ok(0) | Err(_) => return,
                            Ok(_) => {}
                        }
                        head.push(b[0]);
                        if head.ends_with(b"\r\n\r\n") {
                            break;
                        }
                    }
                    if let Ok(mut guard) = seen.lock() {
                        *guard = String::from_utf8_lossy(&head).to_string();
                    }
                    let body = "ok";
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nSet-Cookie: gate_srv=srv1\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                });
            }
        });
        (addr, seen)
    }

    fn marker_headers() -> HashMap<String, String> {
        let mut headers = HashMap::new();
        headers.insert(COOKIE_JAR_HEADER.to_string(), "1".to_string());
        headers
    }

    /// 有标记（`CookieJar: 1`）→ 响应 Set-Cookie 落库；标记头**不得发往服务器**；
    /// 读侧 DB cookie 注入无条件保留（两态回归，见下一用例）。
    #[tokio::test]
    async fn test_cookie_jar_marker_enables_writeback_and_is_stripped() {
        let (addr, seen) = spawn_set_cookie_recorder().await;
        let persistence = Arc::new(MockPersistence::default());
        persistence.save("127.0.0.1", "dbcookie=fromDB");
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence.clone(),
        )
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/"), Some(marker_headers()))
            .await
            .expect("带标记请求应成功");
        assert_eq!(resp.status, 200);

        // 写侧：Set-Cookie 应写回持久化后端（P1-1 后载荷仅本次键，
        // 生产同款合并 upsert 保留库内既有键）
        let saved = persistence
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert!(
            saved.contains("gate_srv=srv1"),
            "有标记时 Set-Cookie 必须落库: {saved:?}"
        );
        assert!(
            saved.contains("dbcookie=fromDB"),
            "落库行应保留库内既有键（合并 upsert，incoming 胜）: {saved:?}"
        );

        // 标记头不得出网；读侧 DB cookie 无条件注入
        let head = seen.lock().unwrap().clone();
        let lower = head.to_ascii_lowercase();
        assert!(
            !lower.contains("cookiejar:"),
            "写侧门控标记头是内部头，必须发送前剥离: {head}"
        );
        assert!(
            lower.contains("cookie: dbcookie=fromdb"),
            "读侧 DB cookie 注入不受标记影响: {head}"
        );
    }

    /// 无标记 → 响应 Set-Cookie 跳过写回（内存 jar 与持久化后端均不落）；
    /// 读侧 DB cookie 仍无条件注入（回归断言）。
    #[tokio::test]
    async fn test_without_cookie_jar_marker_skips_writeback_read_side_unchanged() {
        let (addr, seen) = spawn_set_cookie_recorder().await;
        let persistence = Arc::new(MockPersistence::default());
        persistence.save("127.0.0.1", "dbcookie=fromDB");
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence.clone(),
        )
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/"), None)
            .await
            .expect("无标记请求应成功");
        assert_eq!(resp.status, 200);

        // 无标记：Set-Cookie 不落持久化后端（行仍为预载值）
        let saved = persistence
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert_eq!(saved, "dbcookie=fromDB", "无标记时响应 Set-Cookie 不得落库");

        // 内存 jar 同样不写入（写侧整体跳过）
        {
            let store = client.cookie_store().read().unwrap();
            assert!(
                store.get_key("127.0.0.1", "gate_srv").is_none(),
                "无标记时内存 jar 也不得写入响应 cookie"
            );
        }

        // 读侧无条件注入不变
        let head = seen.lock().unwrap().clone();
        assert!(
            head.to_ascii_lowercase()
                .contains("cookie: dbcookie=fromdb"),
            "无标记时读侧 DB cookie 仍必须注入: {head}"
        );
    }

    /// `get_raw`（二进制通道，collect_raw_response）同样受门控：
    /// 带标记落库；无标记不落库。
    #[tokio::test]
    async fn test_cookie_jar_gate_applies_to_raw_response_collect() {
        // 有标记 → 落库
        let (addr_on, _seen_on) = spawn_set_cookie_recorder().await;
        let persistence_on = Arc::new(MockPersistence::default());
        let client_on = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence_on.clone(),
        )
        .unwrap();
        let raw = client_on
            .get_raw(&format!("http://{addr_on}/"), Some(marker_headers()))
            .await
            .expect("get_raw 带标记应成功");
        assert_eq!(raw.status, 200);
        let saved_on = persistence_on
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert!(
            saved_on.contains("gate_srv=srv1"),
            "get_raw 有标记时 Set-Cookie 必须落库: {saved_on:?}"
        );

        // 无标记 → 不落库
        let (addr_off, _seen_off) = spawn_set_cookie_recorder().await;
        let persistence_off = Arc::new(MockPersistence::default());
        let client_off = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence_off.clone(),
        )
        .unwrap();
        let raw_off = client_off
            .get_raw(&format!("http://{addr_off}/"), None)
            .await
            .expect("get_raw 无标记应成功");
        assert_eq!(raw_off.status, 200);
        assert!(
            persistence_off.data.lock().unwrap().is_empty(),
            "get_raw 无标记时响应 Set-Cookie 不得落库"
        );
    }

    /// 写侧标记头跨重定向不得复活（批 1 补强）：302 → 302 → 200 多跳夹具，
    /// 记录每一跳请求头全文；首发请求带 `CookieJar` 标记时——
    /// - 所有跳（含第 2 跳及其后续）请求头都不得出现 `cookiejar:` 键
    ///   （标记在首发前由 `apply_headers_and_cookies` 剥离，reqwest 跟随
    ///   重定向沿用已剥离集合）；
    /// - 终态响应 `Set-Cookie` 仍按首发标记写回（门控语义不被重定向破坏）。
    #[tokio::test]
    async fn test_cookie_jar_marker_stays_stripped_across_redirect_hops() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let seen: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        tokio::spawn(async move {
            while let Ok((mut sock, _)) = listener.accept().await {
                let seen = Arc::clone(&seen_srv);
                tokio::spawn(async move {
                    // 读取请求头至 \r\n\r\n（GET 无请求体）
                    let mut head: Vec<u8> = Vec::new();
                    loop {
                        let mut b = [0u8; 1];
                        match sock.read(&mut b).await {
                            Ok(0) | Err(_) => return,
                            Ok(_) => {}
                        }
                        head.push(b[0]);
                        if head.ends_with(b"\r\n\r\n") {
                            break;
                        }
                    }
                    let head_str = String::from_utf8_lossy(&head).into_owned();
                    let path = head_str
                        .lines()
                        .next()
                        .and_then(|l| l.split_whitespace().nth(1))
                        .unwrap_or("/")
                        .to_string();
                    if let Ok(mut guard) = seen.lock() {
                        guard.push(head_str);
                    }
                    let (status_line, location, body, set_cookie) = match path.as_str() {
                        "/start" => ("302 Found", Some("/hop2"), String::new(), ""),
                        "/hop2" => ("302 Found", Some("/final"), String::new(), ""),
                        _ => (
                            "200 OK",
                            None,
                            "final-hit".to_string(),
                            "Set-Cookie: gate_srv=srv1\r\n",
                        ),
                    };
                    let mut resp = format!("HTTP/1.1 {status_line}\r\n");
                    if let Some(loc) = location {
                        resp.push_str(&format!("Location: {loc}\r\n"));
                    }
                    resp.push_str(set_cookie);
                    resp.push_str(&format!(
                        "Content-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    ));
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.shutdown().await;
                });
            }
        });

        let persistence = Arc::new(MockPersistence::default());
        let client = LegadoClient::with_cookie_persistence(
            LegadoClientConfig {
                no_proxy: true,
                ..LegadoClientConfig::default()
            },
            persistence.clone(),
        )
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/start"), Some(marker_headers()))
            .await
            .expect("302→302→200 重定向链应成功");

        assert_eq!(resp.status, 200);
        assert_eq!(resp.body, "final-hit");
        assert!(resp.url.ends_with("/final"), "最终 URL: {}", resp.url);

        let heads = seen.lock().unwrap().clone();
        assert_eq!(heads.len(), 3, "应恰好 3 次请求（/start → /hop2 → /final）");
        for (i, head) in heads.iter().enumerate() {
            let lower = head.to_ascii_lowercase();
            assert!(
                !lower.contains("cookiejar:"),
                "第 {} 跳请求头不得携带内部标记（首发前剥离，跟随重定向不得复活）: {head}",
                i + 1
            );
        }

        // 写回仍由首发标记决定：终态（reqwest 内部消化中间 302）Set-Cookie 落库
        let saved = persistence
            .data
            .lock()
            .unwrap()
            .get("127.0.0.1")
            .cloned()
            .unwrap_or_default();
        assert!(
            saved.contains("gate_srv=srv1"),
            "有标记时终态响应 Set-Cookie 必须落库: {saved:?}"
        );
    }

    /// 标记头识别大小写不敏感（HTTP 头名不区分大小写；对齐上游
    /// `request.header(cookieJarHeader) != null` 语义）
    #[test]
    fn test_cookie_jar_marker_presence_is_case_insensitive() {
        let mut headers = HashMap::new();
        headers.insert("cookiejar".to_string(), "anything".to_string());
        assert!(cookie_jar_marker_present(Some(&headers)));
        assert!(!cookie_jar_marker_present(None));
        assert!(!cookie_jar_marker_present(Some(&HashMap::new())));
    }

    // ─── get_bytes_capped（P1-1 有上限 + P1-2 二进制无损） ───

    /// 一次性回环服务：返回固定 body
    ///
    /// - `declared_len`：`Content-Length` 声明值；`None` 时不发该头，响应体
    ///   以 `Connection: close` 的 EOF 定界（用于验证「边读边判上限」）；
    /// - `hold_after_send`：写完 body 后保持连接不关闭的时长（模拟慢/大
    ///   响应：若调用方读完整 body 才会阻塞，逐块上限则应立即中止）。
    async fn spawn_capped_test_server(
        status: u16,
        body: Vec<u8>,
        declared_len: Option<usize>,
        hold_after_send: Duration,
    ) -> std::net::SocketAddr {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut sock, _)) = listener.accept().await {
                let mut buf = [0u8; 4096];
                let _ = sock.read(&mut buf).await;
                let mut head =
                    format!("HTTP/1.1 {status} OK\r\nContent-Type: application/octet-stream\r\n");
                if let Some(len) = declared_len {
                    head.push_str(&format!("Content-Length: {len}\r\n"));
                }
                head.push_str("Connection: close\r\n\r\n");
                let _ = sock.write_all(head.as_bytes()).await;
                let _ = sock.write_all(&body).await;
                let _ = sock.flush().await;
                if !hold_after_send.is_zero() {
                    tokio::time::sleep(hold_after_send).await;
                }
                let _ = sock.shutdown().await;
            }
        });
        addr
    }

    fn capped_test_client(read_timeout: Duration) -> LegadoClient {
        // no_proxy=true：回环测试流量不得经系统/环境变量代理路由
        LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            read_timeout,
            ..LegadoClientConfig::default()
        })
        .unwrap()
    }

    /// P1-2：非 UTF-8 二进制（含 0xFF/0x80 与非法序列 0xC3 0x28）必须
    /// **逐字节一致**返回；`get_bytes` 的 `response.text()` 路径会把它变成
    /// U+FFFD，本用例锁死 capped 接口的无损语义。
    #[tokio::test]
    async fn test_get_bytes_capped_preserves_non_utf8_bytes() {
        const BINARY: &[u8] = &[0x00, 0xff, 0x80, 0x1f, 0xc3, 0x28];
        let addr =
            spawn_capped_test_server(200, BINARY.to_vec(), Some(BINARY.len()), Duration::ZERO)
                .await;
        let client = capped_test_client(Duration::from_secs(10));

        let bytes = client
            .get_bytes_capped(&format!("http://{addr}/binary.dat"), None, 1024)
            .await
            .expect("二进制下载应成功");

        assert_eq!(
            bytes, BINARY,
            "非 UTF-8 字节必须原样返回（text() 路径会把它们替换为 U+FFFD）"
        );
    }

    /// P1-1：`Content-Length` 已声明超限 → 不读 body 直接拒绝
    ///
    /// 服务端声明 1MiB、实际不发送 body 并保持连接 5s；客户端 read_timeout
    /// 设为 1s。若实现先读完 body 再判上限，会得到超时错误（红）；快速拒绝
    /// 则立即返回大小上限错误。
    #[tokio::test]
    async fn test_get_bytes_capped_rejects_declared_oversize_before_reading_body() {
        let addr =
            spawn_capped_test_server(200, Vec::new(), Some(1024 * 1024), Duration::from_secs(5))
                .await;
        let client = capped_test_client(Duration::from_secs(1));

        let err = client
            .get_bytes_capped(&format!("http://{addr}/huge.bin"), None, 1024)
            .await
            .expect_err("声明超限应报错");

        let msg = err.to_string();
        assert!(
            msg.contains("下载超出大小上限"),
            "应为大小上限错误（而非读完 body 后的超时）: {msg}"
        );
    }

    /// P1-1：服务端不声明 `Content-Length`（EOF 定界）且 body 超限 →
    /// 逐块累计中止，不等待完整 body 结束
    ///
    /// 服务端写入 64KiB 后保持连接 5s；客户端 read_timeout 1s。若实现先
    /// 收完整 body 再判上限会超时（红）；逐块判定则在读到 ~1KiB 时立即
    /// 中止（绿）。
    #[tokio::test]
    async fn test_get_bytes_capped_aborts_streaming_over_limit() {
        let body = vec![0x42u8; 64 * 1024];
        let addr = spawn_capped_test_server(200, body, None, Duration::from_secs(5)).await;
        let client = capped_test_client(Duration::from_secs(1));

        let err = client
            .get_bytes_capped(&format!("http://{addr}/stream.bin"), None, 1024)
            .await
            .expect_err("流式超限应报错");

        let msg = err.to_string();
        assert!(
            msg.contains("下载超出大小上限"),
            "应在上限处中止（而非等待 EOF/超时）: {msg}"
        );
    }

    /// 非 2xx 不返回错误页字节（对齐上游 `URL.openStream()` 抛异常）
    #[tokio::test]
    async fn test_get_bytes_capped_rejects_non_success_status() {
        let addr = spawn_capped_test_server(
            404,
            b"<html>not found</html>".to_vec(),
            Some(22),
            Duration::ZERO,
        )
        .await;
        let client = capped_test_client(Duration::from_secs(10));

        let err = client
            .get_bytes_capped(&format!("http://{addr}/missing.bin"), None, 1024)
            .await
            .expect_err("404 应报错而不是返回错误页");

        assert!(err.to_string().contains("HTTP 404"), "err = {err}");
    }

    /// `ResponseDecoder` 配置：注册后 `collect_response` 读取原始字节交
    /// 解码器（补 meta/探测回退的接入点）；未注册时保持既有
    /// `response.text()` 路径（Content-Type charset / UTF-8）不变。
    #[tokio::test]
    async fn test_response_decoder_hook_used_for_text_response() {
        let payload = vec![0xD6u8, 0xD0, 0xCE, 0xC4]; // GBK "中文"
        let addr =
            spawn_capped_test_server(200, payload.clone(), Some(payload.len()), Duration::ZERO)
                .await;
        let decoder = ResponseDecoder::new(|bytes, headers| {
            let ct = headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("content-type"))
                .map(|(_, v)| v.as_str())
                .unwrap_or("");
            format!("{}|{}|{}", bytes.len(), ct, String::from_utf8_lossy(bytes))
        });
        let client = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            response_decoder: Some(decoder),
            ..LegadoClientConfig::default()
        })
        .unwrap();

        let resp = client
            .get(&format!("http://{addr}/gbk"), None)
            .await
            .expect("带解码器的 GET 应成功");
        assert_eq!(
            resp.body,
            format!(
                "4|application/octet-stream|{}",
                String::from_utf8_lossy(&payload)
            ),
            "注册解码器后应把无损字节与响应头交给解码器"
        );

        // 未注册解码器：既有 reqwest text() 路径逐字不变（ASCII 回归）
        let plain = LegadoClient::new(LegadoClientConfig {
            no_proxy: true,
            ..LegadoClientConfig::default()
        })
        .unwrap();
        let addr2 = spawn_capped_test_server(
            200,
            b"plain-ok".to_vec(),
            Some(b"plain-ok".len()),
            Duration::ZERO,
        )
        .await;
        let resp2 = plain
            .get(&format!("http://{addr2}/plain"), None)
            .await
            .expect("默认路径 GET 应成功");
        assert_eq!(resp2.body, "plain-ok");
    }
}
