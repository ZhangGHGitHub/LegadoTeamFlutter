//! JsExtensions 网络相关方法
//!
//! 书源规则中常用的网络请求方法，对应 Kotlin JsExtensions 中的 ajax/connect/get/post/head 等。
//! 使用 `legado-net::LegadoClient` 异步网络栈，通过 `runtime_bridge::block_on` 提供同步接口。

#![cfg(feature = "quickjs")]

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{Duration, Instant};

use crate::host_api::runtime_bridge::block_on;
use chardetng::{EncodingDetector, Iso2022JpDetection, Utf8Detection};
use legado_core::LegadoError;
use legado_net::{
    default_user_agent, parse_dns_ips, CookiePersistence, CookieStore, DnsIpResolver, LegadoClient,
    LegadoClientConfig, LegadoRequest, Method, ResponseDecoder, COOKIE_JAR_HEADER,
};
use legado_parser::{AnalyzeUrl, RequestMethod};

/// 默认请求超时（毫秒），与 Kotlin 端一致
const DEFAULT_TIMEOUT_MS: u64 = 30_000;

/// ajaxAll 有界并发数
const AJAX_ALL_CONCURRENCY: usize = 4;

/// body 反序列化：兼容字符串、对象/数组（书山聚合等源 `url,{json}` 的
/// body 是嵌套对象，须转 JSON 字符串，否则 serde 解析失败 → ajax 返回 [ERROR]）
fn de_body<'de, D>(de: D) -> Result<Option<String>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let v = Option::<serde_json::Value>::deserialize(de)?;
    Ok(v.map(|b| match b {
        serde_json::Value::String(s) => s,
        other => other.to_string(),
    }))
}

/// HTTP 请求选项（用于 `ajax` 通用接口）
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct HttpOptions {
    /// HTTP 方法：GET / POST / HEAD / PUT / DELETE
    #[serde(default)]
    pub method: Option<String>,
    /// 请求 URL
    #[serde(default)]
    pub url: String,
    /// 请求头
    #[serde(default)]
    pub headers: Option<HashMap<String, String>>,
    /// 请求体（POST/PUT 时使用；兼容字符串或 JSON 对象/数组）
    #[serde(default, deserialize_with = "de_body")]
    pub body: Option<String>,
    /// 超时毫秒数
    #[serde(default)]
    pub timeout_ms: Option<u64>,
}

/// HTTP 响应（用于 `ajax` 通用接口返回）
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HttpResponse {
    /// HTTP 状态码
    pub status_code: u16,
    /// 响应体文本
    pub body: String,
    /// 响应头
    pub headers: HashMap<String, String>,
    /// 最终 URL（connect/StrResponse raw.request.url 兼容）
    #[serde(default)]
    pub url: String,
}

/// 从 JSON 字符串解析请求头
fn parse_headers(headers_json: Option<&str>) -> Option<HashMap<String, String>> {
    headers_json.and_then(|s| serde_json::from_str::<HashMap<String, String>>(s).ok())
}

/// 判断 URL 是否指向本地回环地址（127.0.0.1 / ::1 / localhost，http/https）
///
/// 供 `connect_no_redirect` 决定 `no_proxy`：reqwest 默认客户端在
/// HTTP_PROXY/HTTPS_PROXY 存在时连回环地址也走代理，会把本地测试流量
/// 劫持到死代理；回环豁免对齐 legado-net 约定（cda70a0c54）。
fn is_loopback_url(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    for scheme in ["http://", "https://"] {
        let Some(rest) = lower.strip_prefix(scheme) else {
            continue;
        };
        // host 段：到第一个 ':' 或 '/' 为止；[::1] 带方括号形式
        let host = rest.split([':', '/']).next().unwrap_or("");
        let host = host
            .strip_prefix('[')
            .unwrap_or(host)
            .strip_suffix(']')
            .unwrap_or(host);
        if host == "127.0.0.1" || host == "::1" || host == "localhost" {
            return true;
        }
    }
    false
}

/// 进程级共享客户端池（性能专项 2026-09-24）
///
/// 此前每次 JS 网络调用（ajax/get/post/head/connect/ajaxAll/connectNR/
/// downloadFile/字体下载…）都 `LegadoClient::new` 新建客户端——即新建
/// reqwest 连接池，每调用重复 TCP+TLS 握手（真实站点实测每页多 ~38ms；
/// 本地 HTTPS mock 实测新建 10/50 页分别多 10/50 次 TLS 握手）。
/// 现收敛为进程级单例池：`LegadoClient` 是 `Clone`（内部全 `Arc`），
/// clone 廉价且**共享同一连接池**（keep-alive 复用）。语义逐池保持等价：
///
/// - 默认池：默认配置（系统/环境变量代理、跟随重定向、60s 读超时）
/// - 回环池：`no_proxy` 直连（P2-17 约定 cda70a0c54：HTTP_PROXY 存在时
///   reqwest 连 127.0.0.1 也走代理，死代理环境下本地流量会被劫持）
/// - 不跟随重定向池：`follow_redirects=false`（connectNR 拦截 302 取
///   Location 头），回环/非回环分池（代理语义同前两条）
///
/// 读超时：各池统一用 `LegadoClientConfig::default()`（60s）；所有
/// `send(LegadoRequest)` 调用点均带**逐请求** `timeout`（reqwest 逐请求
/// 超时覆盖客户端级），有效超时与修复前逐客户端配置一致。
///
/// Cookie：共享池的内存 CookieStore 跨调用累积（按域 upsert），与 FFI
/// 主链路共享客户端、上游 OkHttp 单客户端 + cookieJar 语义一致（改进
/// 不回退）；JS 层 `merge_js_cookies` 按域合并注入不受影响。
///
/// **Cookie 持久化（设计项 A，2026-09-26）**：池支持注入
/// [`CookiePersistence`] 后端（[`set_client_cookie_persistence`]，
/// first-wins，由 `legado-ffi::ffi::db_open` 注入 DB 实现）——客户端
/// 构建/重建时从后端预载已持久化 cookie 进内存 jar，响应 Set-Cookie
/// 同步写回（按域 upsert，含无 Expires 的会话 cookie）。修复 x81zws
/// WAF 状态机跨进程断链（根因：JS 桥池客户端仅内存 jar，冷启动即失
/// Set-Cookie 种下的状态；见 `.tmp/engine_forensic_d/report_d.md` §2 /
/// `design_upstream_aligned.md` §3 项 A）。未注册后端时（CLI/测试路
/// 径）行为等价 `LegadoClient::new`（纯内存 jar，语义不变）。
///
/// **共享内存 Cookie store（脑裂修复，x81zws 根因，2026-09-26）**：
/// 此前四池各建独立内存罐，与 FFI 主链路（搜索 POST 走的
/// `legado-ffi::http_state::shared_client`）互不通气——主链路 403
/// Set-Cookie 重种只落 FFI 罐 + DB，`java.ajax` 侧罐内仍是启动时
/// `load_all` 的旧值 → App 内确定性失败（上游单客户端单 CookieStore
/// 无此问题）。修复：`legado-ffi::db_open` 经
/// [`set_client_cookie_store`] 注入 FFI 侧进程级共享 store 实例
/// （first-wins），四池构建/重建时复用同一 `Arc<RwLock<CookieStore>>`
/// ——任一侧 403 重种同轮对另一侧可见（上游同款闭环）；池 reset 重建
/// 客户端不丢 store 内容（合并预载，内存值同名冲突时胜出）。未注册
/// 共享 store 时（CLI/测试路径）各池保持独立内存罐（原语义不变）。
///
/// **锁序不变式**（仿 `legado-ffi::http_state::shared_client`）：客户端
/// 构建（含持久化后端 `load_all` 的 DB I/O）在持有池槽位**写锁之前**
/// 完成——槽位锁临界区不做 DB/sink 调用；并发首建时各线程自建，槽位
/// 内先装者胜（败者构建直接丢弃——其 jar 是后端全新加载、无在途写
/// 入，丢弃无数据损失）。
///
/// 池槽位注册表：`OnceLock` 惰性创建 4 槽数组，每槽
/// `RwLock<Option<LegadoClient>>`（`Option` 供
/// [`reset_shared_client_pools`] 置空后下次访问按当前配置重建）
static POOL_SLOTS: OnceLock<[RwLock<Option<LegadoClient>>; 4]> = OnceLock::new();

/// 池标识（loopback/no_redirect 两配置轴的 4 种组合，语义逐池保持）
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PoolKind {
    /// 默认池：默认配置（系统/环境变量代理、跟随重定向、60s 读超时）
    Default,
    /// 回环池：`no_proxy` 直连（P2-17 约定 cda70a0c54）
    Loopback,
    /// 不跟随重定向池：`follow_redirects=false`（connectNR 拦截 302 取
    /// Location 头）
    NoRedirect,
    /// 不跟随重定向回环池：`no_proxy` + `follow_redirects=false`
    NoRedirectLoopback,
}

impl PoolKind {
    /// 全部池（reset 遍历顺序）
    const ALL: [PoolKind; 4] = [
        PoolKind::Default,
        PoolKind::Loopback,
        PoolKind::NoRedirect,
        PoolKind::NoRedirectLoopback,
    ];

    /// 标志 → 池标识
    fn from_flags(loopback: bool, no_redirect: bool) -> Self {
        match (loopback, no_redirect) {
            (false, false) => PoolKind::Default,
            (true, false) => PoolKind::Loopback,
            (false, true) => PoolKind::NoRedirect,
            (true, true) => PoolKind::NoRedirectLoopback,
        }
    }

    /// 池配置（与改造前四池配置逐项一致）
    fn config(&self) -> LegadoClientConfig {
        match self {
            PoolKind::Default => LegadoClientConfig::default(),
            PoolKind::Loopback => LegadoClientConfig {
                no_proxy: true,
                ..Default::default()
            },
            PoolKind::NoRedirect => LegadoClientConfig {
                follow_redirects: false,
                ..Default::default()
            },
            PoolKind::NoRedirectLoopback => LegadoClientConfig {
                follow_redirects: false,
                no_proxy: true,
                ..Default::default()
            },
        }
    }
}

/// 取池槽位引用
fn pool_slot(kind: PoolKind) -> &'static RwLock<Option<LegadoClient>> {
    let slots = POOL_SLOTS.get_or_init(|| {
        [
            RwLock::new(None),
            RwLock::new(None),
            RwLock::new(None),
            RwLock::new(None),
        ]
    });
    &slots[kind as usize]
}

/// Cookie 持久化后端钩子（设计项 A）
///
/// 由 `legado-ffi::ffi::db_open` 在 DB 初始化后、一切 JS 执行前注入
/// （具体类型 `legado-ffi::http_state::DbCookiePersistence`：DB 未就
/// 绪时 `load_all` 降级为空、`save` 仅记日志，不影响网络请求）。
static CLIENT_COOKIE_PERSISTENCE: OnceLock<Arc<dyn CookiePersistence>> = OnceLock::new();

/// 注册 Cookie 持久化后端（first-wins，仿
/// `legado-js::host_api::cookie_store::set_cookie_sink`）
///
/// 返回本次注册是否生效：重复注册忽略并返回 `false`（不覆盖首个实例）。
pub fn set_client_cookie_persistence(p: Arc<dyn CookiePersistence>) -> bool {
    CLIENT_COOKIE_PERSISTENCE.set(p).is_ok()
}

/// 共享内存 Cookie store 钩子（脑裂修复，2026-09-26）
///
/// 由 `legado-ffi::ffi::db_open` 注入 FFI 侧进程级共享 store 实例
/// （`legado-ffi::http_state::shared_cookie_store()`，与 FFI 主链路
/// `shared_client()` 同一罐）——四池构建/重建复用该实例，任一侧 403
/// Set-Cookie 重种同轮对另一侧可见（上游单客户端单 CookieStore 语义，
/// x81zws 根因）。
static CLIENT_COOKIE_STORE: OnceLock<Arc<RwLock<CookieStore>>> = OnceLock::new();

/// 注册共享内存 Cookie store（first-wins，同 [`set_client_cookie_persistence`]）
///
/// 返回本次注册是否生效：重复注册忽略并返回 `false`（不覆盖首个实例）。
///
/// **附带的 JS 罐写穿（P2-2）**：注册（无论是否 first-wins 命中）都把
/// [`legado_net::CookieWriteObserver`] 挂到 net 层——HTTP 层（含 3xx 逐跳）
/// 写回 App 罐/DB 后，经 `host_api::cookie_store::sync_cookie_from_http`
/// 镜像进 `GLOBAL_COOKIES`，使 `java.getCookie` 在同进程运行期立即可见 HTTP
/// 新 cookie（此前只有启动回填一条路径）。观察者注册本身 first-wins 且无
/// 副作用，重复调用安全。
pub fn set_client_cookie_store(store: Arc<RwLock<CookieStore>>) -> bool {
    let registered = CLIENT_COOKIE_STORE.set(store).is_ok();
    let _ = legado_net::set_cookie_write_observer(Arc::new(JsCookieWriteObserver));
    registered
}

/// HTTP 写回 → JS 罐写穿观察者
struct JsCookieWriteObserver;

impl legado_net::CookieWriteObserver for JsCookieWriteObserver {
    fn on_cookies_saved(&self, domain: &str, cookie_string: &str) {
        crate::host_api::cookie_store::sync_cookie_from_http(domain, cookie_string);
    }
}

/// 书源 `enabledCookieJar` 查询钩子（批 2 写侧门控）
///
/// JS 桥（`java.ajax` / `java.connect(NR)` / `java.get/post/head` / `ajaxAll`
/// / `httpGet`/`httpPost`/`httpHead`）在发送前按**当前书源开关**决定是否给
/// 请求头补 [`COOKIE_JAR_HEADER`] 标记：
/// - 开启（`Some(true)`）→ 宿主写侧（legado-net）把响应 `Set-Cookie` 写回
///   内存 jar 并按域持久化；
/// - 关闭 / 未绑定书源 / 查不到 → 不写回；**读侧**按请求 URL 属域的 cookie
///   注入（`merge_js_cookies` / `cookies_for_url`）**无条件**，不受本开关影响。
///
/// 对齐上游 `JsExtensions.kt:532-534/559-561/586-588`：`java.get/post/head`
/// 仅 `getSource()?.enabledCookieJar == true` 才放 `cookieJarHeader`；
/// `java.ajax`/`connect` 与主链路同（读无条件、写门控）。
///
/// tag（book_source_url）→ 开关的解析由宿主注入（first-wins，仿
/// [`set_client_cookie_persistence`]）：`legado-ffi::ffi::Bridge::db_open`
/// 注册基于 `BookSourceRepository` 的 DB 查询（legado-js 自身不依赖 DB）。
/// 未注册（CLI/测试路径）或查不到 → None = 按关（对齐上游
/// `source?.enabledCookieJar == true` 的 null→false）。
/// 书源开关查询闭包类型（tag → `enabledCookieJar`）
pub type SourceCookieJarLookup = Arc<dyn Fn(&str) -> Option<bool> + Send + Sync>;

static SOURCE_COOKIE_JAR_LOOKUP: OnceLock<SourceCookieJarLookup> = OnceLock::new();

/// 注册书源开关查询（first-wins）
///
/// 返回本次注册是否生效：重复注册忽略并返回 `false`（不覆盖首个实例）。
pub fn set_source_cookie_jar_lookup(f: SourceCookieJarLookup) -> bool {
    SOURCE_COOKIE_JAR_LOOKUP.set(f).is_ok()
}

/// 当前线程书源是否开启 CookieJar 写侧门控（无绑定/未注册/查不到 → false）
///
/// 由 [`apply_source_cookie_jar_gate`] 在各 JS 网络入口统一消费；
/// `legado-ffi` 侧同名语义入口见 `web_book::apply_cookie_jar_marker`。
pub(crate) fn current_source_cookie_jar_enabled() -> bool {
    let Some(tag) = crate::host_api::current_source::current_source_tag() else {
        return false;
    };
    SOURCE_COOKIE_JAR_LOOKUP
        .get()
        .and_then(|lookup| lookup(&tag))
        == Some(true)
}

/// 按当前书源开关向请求头补写侧标记（只补不覆盖：显式同名键保持原值）
fn apply_source_cookie_jar_gate(headers: &mut HashMap<String, String>) {
    if !current_source_cookie_jar_enabled() {
        return;
    }
    if headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case(COOKIE_JAR_HEADER))
    {
        return;
    }
    headers.insert(COOKIE_JAR_HEADER.to_string(), "1".to_string());
}

/// `downloadFile` 的请求头准备（书源级 headers → URL 选项 headers → 会话
/// Cookie → 非 GET body 的 Content-Type 兜底 → CookieJar 写侧门控）
///
/// 合并顺序对齐上游 `AnalyzeUrl`（R30）：
/// 1. 书源 header 规则执行结果（`global_headers`，按 tag 隔离）作为底；
/// 2. URL 尾部 `,{...}` 的 `headers` **覆盖**同名书源头（`AnalyzeUrl.kt:274-276`
///    直接 `headerMap[key] = value`）；
/// 3. `setCookie()` 把会话 Cookie 合并进已有 `Cookie` 头（已有键胜、缺键补）；
/// 4. 非 GET 带 body 且无显式 `Content-Type` 时按 body 形态兜底
///    （`postJson` / `postForm` 的等价近似，与 `ajax` 同一实现）；
/// 5. 书源开启 CookieJar 时补写侧标记（批 2 门控）。
///
/// 只服务于文件下载入口，`ajax` 仍走 [`merge_global_cookie`] 的既有顺序。
pub(crate) fn prepare_download_headers(
    url: &str,
    option_headers: HashMap<String, String>,
    body: &Option<String>,
) -> HashMap<String, String> {
    let mut headers = ensure_json_content_type(merge_global_cookie(option_headers, url), body);
    apply_source_cookie_jar_gate(&mut headers);
    headers
}

/// 重置全部 4 个池槽位（仿 `legado-ffi::http_state::reset_shared_client`）
///
/// 置空后下次 [`shared_client`] 调用按当前配置重建（构建时读取此刻已
/// 注册的持久化后端）。供 `db_open` 在注入钩子后兜底重建：正常时序
/// db_open 先于一切 JS 执行、池尚未构建（reset 为空操作）；若某路径
/// 已先行构建池，reset 保证重建后的客户端携带持久化后端。
pub fn reset_shared_client_pools() {
    for kind in PoolKind::ALL {
        *pool_slot(kind)
            .write()
            .unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
    }
}

/// 以显式持久化后端 + 共享 store 构建池客户端（测试入口：不触碰全局
/// 钩子，确定性覆盖已注册/未注册分支组合）
fn build_pool_client_with(
    kind: PoolKind,
    persistence: Option<Arc<dyn CookiePersistence>>,
    store: Option<Arc<RwLock<CookieStore>>>,
) -> Result<LegadoClient, String> {
    let mut config = kind.config();
    // 文本收集路径（client.get/post/head/send）安装四级解码（显式 charset →
    // Content-Type → HTML meta → 启发式探测回退），补齐 JS 宿主响应解码；
    // raw 路径仍由调用方显式解码（见 `decode_web_response`）。
    if config.response_decoder.is_none() {
        config.response_decoder = Some(ResponseDecoder::new(|bytes, headers| {
            decode_web_response(bytes, headers, None)
        }));
    }
    match (store, persistence) {
        // 共享 store 已注册（脑裂修复）：复用同一实例；携带持久化后端
        // 时合并预载（内存值同名冲突时胜出，重建不丢内容；DB I/O 在
        // 槽位写锁之前完成，见模块头锁序不变式）
        (Some(s), p) => LegadoClient::with_cookie_store(config, s, p),
        // 未注册共享 store：等价改造前行为（纯内存 jar，独立实例）
        (None, Some(p)) => LegadoClient::with_cookie_persistence(config, p),
        (None, None) => LegadoClient::new(config),
    }
    .map_err(|e| format!("build client error: {e}"))
}

/// 以当前已注册的持久化后端 + 共享 store 构建池客户端（未注册时为
/// `None`）
fn build_pool_client(kind: PoolKind) -> Result<LegadoClient, String> {
    build_pool_client_with(
        kind,
        CLIENT_COOKIE_PERSISTENCE.get().cloned(),
        CLIENT_COOKIE_STORE.get().cloned(),
    )
}

/// 取进程级共享客户端（池由 `loopback`/`no_redirect` 选择）
///
/// 首次调用构建并安装（已注册持久化后端时构建即预载；未注册时等价
/// `LegadoClient::new`）；并发竞争时复用先装入者（同配置，无副作用）。
/// 锁序不变式：构建不持槽位写锁（见模块头说明）。
fn shared_client(loopback: bool, no_redirect: bool) -> Result<LegadoClient, String> {
    let kind = PoolKind::from_flags(loopback, no_redirect);
    // 快路径：已初始化则直接 clone 返回
    {
        let guard = pool_slot(kind)
            .read()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if let Some(client) = guard.as_ref() {
            return Ok(client.clone());
        }
    }
    // 慢路径：先构建（含持久化后端 load_all，不持槽位锁），再短暂持
    // 写锁装入
    let client = build_pool_client(kind)?;
    let mut guard = pool_slot(kind)
        .write()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    // 并发首次构建时再次检查：他线程已装入则返回其结果（自身构建丢弃）
    if let Some(existing) = guard.as_ref() {
        return Ok(existing.clone());
    }
    *guard = Some(client.clone());
    Ok(client)
}

/// 按 URL 取共享客户端：回环 URL（127.0.0.1/::1/localhost）用 `no_proxy`
/// 直连池（P2-17 约定 cda70a0c54），真实主机用默认池（系统/环境变量
/// 代理配置不变，生产行为不受影响）。
pub(crate) fn shared_client_for_url(url: &str) -> Result<LegadoClient, String> {
    shared_client(is_loopback_url(url), false)
}

/// 取不跟随重定向的共享客户端（connectNR 语义：拦截 302 取 Location 头），
/// 回环/非回环分池（代理语义同 `shared_client_for_url`）。
fn shared_client_no_redirect(url: &str) -> Result<LegadoClient, String> {
    shared_client(is_loopback_url(url), true)
}

/// JS 求值回调：`(code, result_json) -> 求值结果文本`
///
/// `result_json` 非空时对应上游 `AnalyzeUrl.evalJS(js, result)` 的
/// `bindings["result"]` 绑定（URL 选项 `js` / `bodyJs`）。
// pub（步骤 5 第二轮）：`misc_api::ajax_test_all` 等 network 模块外的宿主
// 入口需转发当前上下文求值闭包（类型名跨模块引用）
pub type JsEvalCallback<'a> = &'a dyn Fn(&str, Option<&str>) -> Result<String, String>;

/// 模板/bodyJs 求值上下文
///
/// - 由 JS 宿主注册闭包传入当前 QuickJS 上下文的嵌套求值（见
///   `quickjs_impl::eval_js_in_current_ctx`），可访问书源 jsLib/setup 全局；
/// - 无回调（直接 Rust 调用/单测）时退回独立 `QuickJsExecutor`，保证模板
///   自足表达式与生产语义一致。
#[derive(Clone, Copy)]
struct JsEval<'a> {
    callback: Option<JsEvalCallback<'a>>,
}

impl<'a> JsEval<'a> {
    fn from_option(callback: Option<JsEvalCallback<'a>>) -> Self {
        Self { callback }
    }

    fn eval(&self, code: &str, result_json: Option<&str>) -> Result<String, String> {
        match self.callback {
            Some(cb) => cb(code, result_json),
            None => {
                use legado_parser::JsExecutor;
                let tag = crate::host_api::current_source::current_source_tag()
                    .unwrap_or_else(|| "js-ajax-template".to_string());
                let executor = crate::executor::QuickJsExecutor::new(&tag);
                match result_json {
                    Some(r) => executor.execute_js_with_result(code, r),
                    None => executor.execute_js(code),
                }
            }
        }
    }
}

/// 将 [`JsEval`] 适配为 `legado_parser::JsExecutor`（供
/// `AnalyzeUrl::parse_with_js` 复用模板/选项 JS 语义）
struct CallbackExecutor<'a> {
    eval: JsEval<'a>,
}

// SAFETY: CallbackExecutor 仅在 parse_analyze_url 的同步调用栈内使用，
// 不跨线程传递、不存储；Send/Sync 仅为满足 JsExecutor trait 约束
// （parse_with_js 同步调用 execute_js）。
unsafe impl Send for CallbackExecutor<'_> {}
unsafe impl Sync for CallbackExecutor<'_> {}

impl legado_parser::JsExecutor for CallbackExecutor<'_> {
    fn execute_js(&self, js_code: &str) -> Result<String, String> {
        self.eval.eval(js_code, None)
    }

    fn execute_js_with_result(&self, js_code: &str, result_json: &str) -> Result<String, String> {
        self.eval.eval(js_code, Some(result_json))
    }
}

/// 解析 URL 模板与 `,{json}` 选项（统一经 `legado_parser::AnalyzeUrl`）
///
/// 对齐上游 `JsExtensions.ajax/connect` 构造 `AnalyzeUrl`：模板
/// `@js:`/`<js>`/`{{}}`、分页/变量替换、`charset`/`type`/`retry`/`proxy`/
/// `followRedirects`/`timeout`/`bodyJs`/`js` 等选项解析与 `data:` URI 判定
/// 全部复用单一实现，避免 JS 宿主与书源主链路语义漂移。
fn parse_analyze_url(template: &str, eval: JsEval<'_>) -> Result<AnalyzeUrl, String> {
    let variables: HashMap<String, String> = HashMap::new();
    let executor = CallbackExecutor { eval };
    AnalyzeUrl::parse_with_js(template, &variables, 0, &executor)
        .map_err(|e| format!("AnalyzeUrl 解析失败: {e}"))
}

/// 调用方对 `AnalyzeUrl` 解析结果的显式覆盖（各 JS 入口参数）
#[derive(Default)]
struct RequestOptions {
    /// 显式 HTTP 方法（覆盖 URL 选项 method）
    method: Option<Method>,
    /// 显式请求头参数
    headers: HashMap<String, String>,
    /// true：显式 headers 覆盖 URL 选项 headers；false：URL 选项覆盖显式参数
    headers_win: bool,
    /// 显式请求体参数
    body: Option<String>,
    /// true：显式 body 覆盖 URL 选项 body；false：URL 选项 body 存在时优先
    body_win: bool,
    /// 显式 callTimeout / 逐请求超时（毫秒）
    call_timeout_ms: Option<u64>,
    /// 强制不跟随重定向（connectNR / Jsoup get/post/head 语义）
    force_no_redirect: bool,
    /// 是否合并全局书源请求头与会话 Cookie（`AnalyzeUrl` source header 语义）
    include_global_headers: bool,
}

/// 已解析、可直接发送的请求计划（所有字段自持，可跨 async 并发）
#[derive(Clone)]
struct PreparedRequest {
    url: String,
    method: Method,
    headers: HashMap<String, String>,
    body: Option<String>,
    timeout: Option<Duration>,
    proxy: Option<String>,
    retry: u32,
    follow_redirects: bool,
    charset: Option<String>,
    response_type: Option<String>,
    body_js: Option<String>,
    data_uri_bytes: Option<Vec<u8>>,
    /// URL 选项 `webView`（步骤 5 第二轮：与主流程 `fetch_page` 同样消费，
    /// 派发见 [`send_plan_typed`]；`type` 选项优先于 webView——对齐上游
    /// `getStrResponseAwait` 与主流程的分支次序）
    use_web_view: bool,
    /// URL 选项 `webJs`：WebView 中执行的 JS（缺省 WebView 收集 outerHTML）
    web_js: Option<String>,
    /// URL 选项 `webViewDelayTime`：WebView 等待延时（毫秒）
    web_view_delay_time: u64,
    /// URL 选项 `dnsIp`：自定义域名解析（逗号分隔 IP，非法段跳过；
    /// 空 = 回落系统 DNS。与主流程共用 `legado_net::dns_ip` 实现）
    dns_ip: String,
}

/// 一次响应（统一 raw / text 路径）
#[derive(Clone)]
struct RawResponse {
    status: u16,
    headers: HashMap<String, String>,
    body: Vec<u8>,
    url: String,
    /// `body` 已是解码后 Unicode 文本的字节形态（步骤 5 第二轮：webView
    /// 分支回流结果）——[`finalize_response`] 不得再解码/补 XML 前缀/执行
    /// `bodyJs`（对齐上游 `executeStrRequest` webView 分支直接返回）
    pre_decoded: bool,
}

/// 校验并解析 JS 宿主入口的 HTTP 方法（对齐既有入口允许集）
fn parse_method_strict(name: &str, entry: &str) -> Result<Method, String> {
    match name.to_uppercase().as_str() {
        "GET" => Ok(Method::Get),
        "POST" => Ok(Method::Post),
        "HEAD" => Ok(Method::Head),
        "PUT" => Ok(Method::Put),
        "DELETE" => Ok(Method::Delete),
        other => Err(format!("{entry}: unsupported method '{}'", other)),
    }
}

/// POST body 无显式 Content-Type 时按形态兜底（对齐上游 `postJson` /
/// `postForm`：JSON 形态 → application/json；表单形态 → form-urlencoded）
fn ensure_post_content_type(headers: &mut HashMap<String, String>, body: &str) {
    if body.is_empty()
        || headers
            .keys()
            .any(|k| k.eq_ignore_ascii_case("content-type"))
    {
        return;
    }
    let trimmed = body.trim_start();
    if trimmed.starts_with('{') || trimmed.starts_with('[') {
        headers.insert(
            "Content-Type".to_string(),
            "application/json; charset=UTF-8".to_string(),
        );
    } else if trimmed.contains('=') && !trimmed.contains(' ') {
        headers.insert(
            "Content-Type".to_string(),
            "application/x-www-form-urlencoded".to_string(),
        );
    }
}

/// 由 URL 模板 + 覆盖项构建请求计划（`AnalyzeUrl` 语义单一来源）
fn prepare_request(
    template: &str,
    eval: JsEval<'_>,
    options: RequestOptions,
) -> Result<PreparedRequest, String> {
    let analyze = parse_analyze_url(template, eval)?;
    let url = analyze.url().to_string();
    if url.trim().is_empty() {
        return Err("url is required".to_string());
    }
    let method = options.method.unwrap_or_else(|| match analyze.method() {
        RequestMethod::Get => Method::Get,
        RequestMethod::Post => Method::Post,
        RequestMethod::Head => Method::Head,
    });
    // 请求头合并：全局书源头（putGlobalHeaders + 会话 Cookie）→ 显式参数 /
    // URL 选项 headers（按各入口优先级）
    let mut headers = if options.include_global_headers {
        merge_global_cookie(HashMap::new(), &url)
    } else {
        HashMap::new()
    };
    if options.headers_win {
        headers.extend(analyze.headers().clone());
        headers.extend(options.headers.clone());
    } else {
        headers.extend(options.headers.clone());
        headers.extend(analyze.headers().clone());
    }
    // proxy：URL 选项 `proxy` 或 headers 内的 `proxy` 键（上游 AnalyzeUrl
    // 构造期提取并从 headerMap 删除；绝不作为普通 HTTP 头出网）
    let mut proxy = analyze
        .proxy()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    if let Some(key) = headers
        .keys()
        .find(|k| k.eq_ignore_ascii_case("proxy"))
        .cloned()
    {
        if let Some(value) = headers.remove(&key) {
            if proxy.is_none() && !value.trim().is_empty() {
                proxy = Some(value.trim().to_string());
            }
        }
    }
    // body：仅 POST 发送（对齐 AnalyzeUrl executeStrRequest 的 when(method)）
    let body = if method == Method::Post {
        let from_url = analyze.body().map(|_| analyze.request_body().to_string());
        if options.body_win {
            options.body.clone().or(from_url)
        } else {
            from_url.or_else(|| options.body.clone())
        }
    } else {
        None
    };
    if method == Method::Post {
        if let Some(b) = body.as_deref() {
            ensure_post_content_type(&mut headers, b);
        }
    }
    // 写侧门控（批 2）：按当前书源开关补 CookieJar 标记（读侧不受影响）
    apply_source_cookie_jar_gate(&mut headers);
    let timeout = if let Some(ms) = options.call_timeout_ms {
        Some(Duration::from_millis(ms))
    } else if let Some(ms) = analyze.timeout() {
        // 上游 `$timeout`（readTimeout）派生 callTimeout = max(60s, 2×timeout)
        Some(Duration::from_millis(ms.saturating_mul(2)).max(Duration::from_secs(60)))
    } else {
        Some(Duration::from_millis(DEFAULT_TIMEOUT_MS))
    };
    let follow_redirects = !options.force_no_redirect && analyze.follow_redirects() != Some(false);
    let data_uri_bytes = if analyze.is_data_uri() {
        Some(
            analyze
                .get_byte_array_if_data_uri()
                .ok_or_else(|| "data: URI 内容解码失败".to_string())?,
        )
    } else {
        None
    };
    // 步骤 5 第二轮：webView / webJs / webViewDelayTime / dnsIp 四选项与
    // 主流程同样从 AnalyzeUrl 消费（此前脚本路径静默丢弃——选项解析在
    // legado_parser 已就绪，仅发送层未接线）
    Ok(PreparedRequest {
        url,
        method,
        headers,
        body,
        timeout,
        proxy,
        retry: analyze.retry(),
        follow_redirects,
        charset: analyze.charset().map(str::to_string),
        response_type: analyze.response_type().map(str::to_string),
        body_js: analyze.body_js().map(str::to_string),
        data_uri_bytes,
        use_web_view: analyze.use_web_view(),
        web_js: analyze
            .web_js()
            .filter(|s| !s.is_empty())
            .map(str::to_string),
        web_view_delay_time: analyze.web_view_delay_time(),
        dns_ip: analyze.dns_ip().unwrap_or("").trim().to_string(),
    })
}

/// 为请求计划选择客户端（回环免代理 / 不跟随重定向 / per-request proxy / dnsIp）
fn client_for_plan(plan: &PreparedRequest) -> Result<LegadoClient, String> {
    let base = match plan.proxy.as_deref() {
        Some(_) => shared_client_for_url(&plan.url)?,
        None if !plan.follow_redirects => shared_client_no_redirect(&plan.url)?,
        None => shared_client_for_url(&plan.url)?,
    };
    match plan.proxy.as_deref() {
        Some(proxy) => {
            let proxied = base
                .with_proxy(proxy)
                .map_err(|e| format!("build proxy client error: {e}"))?;
            // 派生次序对齐上游 `AnalyzeUrl.getClient()`（AnalyzeUrl.kt:638-670）：
            // 先代理派生（getProxyClient），再覆盖 DNS 解析（步骤 5 第二轮）
            let derived = apply_dns_ip_override(proxied, plan)?;
            if plan.follow_redirects {
                Ok(derived)
            } else {
                derived
                    .no_redirect_variant()
                    .map_err(|e| format!("build no-redirect client error: {e}"))
            }
        }
        None => apply_dns_ip_override(base, plan),
    }
}

/// dnsIp 派生（步骤 5 第二轮）：解析出至少一个合法 IP 时覆盖域名解析
///
/// 与主流程（`legado-fetcher` `request_options::send_raw_with_dns_ip` /
/// `web_book::send_http_raw_with_client`）共用 `legado_net::dns_ip` 同一份
/// 实现，语义保持主流程现状不变：错误地址段跳过、适用于所有域名、允许与
/// 代理同时生效（全部段非法 → 空列表 → 回落系统 DNS）。派生沿用其余全部
/// 客户端配置（`LegadoClient::with_dns_resolver`，与 `with_proxy` 同模式）。
fn apply_dns_ip_override(
    client: LegadoClient,
    plan: &PreparedRequest,
) -> Result<LegadoClient, String> {
    let ips = parse_dns_ips(&plan.dns_ip);
    if ips.is_empty() {
        return Ok(client);
    }
    client
        .with_dns_resolver(Arc::new(DnsIpResolver::new(ips)))
        .map_err(|e| format!("build dnsIp client error: {e}"))
}

/// 发送一次请求（不含重试）
///
/// 步骤 5 第二轮：错误类型由 `String` 改为 [`LegadoError`]（`LegadoClient`
/// 本就返回该类型，此前在发送层转字符串丢失了变体信息）——`ajaxTestAll`
/// 需按错误变体/链路归类上游错误码（超时/DNS/连接拒绝等），普通入口经
/// [`send_plan_async`] 包装仍返回字符串（对外行为不变）。
async fn send_request_once(
    client: &LegadoClient,
    plan: &PreparedRequest,
) -> Result<RawResponse, LegadoError> {
    let headers = if plan.headers.is_empty() {
        None
    } else {
        Some(plan.headers.clone())
    };
    match &plan.method {
        Method::Get => {
            let resp = client
                .get_raw_with_timeout(&plan.url, headers, plan.timeout)
                .await?;
            Ok(RawResponse {
                status: resp.status,
                headers: resp.headers,
                body: resp.body,
                url: resp.url,
                pre_decoded: false,
            })
        }
        Method::Post => {
            let body = plan.body.as_deref().unwrap_or("");
            let resp = client
                .post_raw_with_timeout(&plan.url, body, headers, plan.timeout)
                .await?;
            Ok(RawResponse {
                status: resp.status,
                headers: resp.headers,
                body: resp.body,
                url: resp.url,
                pre_decoded: false,
            })
        }
        other => {
            let request = LegadoRequest {
                url: plan.url.clone(),
                method: other.clone(),
                headers: plan.headers.clone(),
                body: plan.body.clone(),
                timeout: plan.timeout,
            };
            let resp = client.send(&request).await?;
            Ok(RawResponse {
                status: resp.status,
                headers: resp.headers,
                body: resp.body.into_bytes(),
                url: resp.url,
                pre_decoded: false,
            })
        }
    }
}

/// 普通 HTTP 发送 + retry 语义：响应非 2xx/3xx 时立即重发，至多 retry 次
/// （总尝试 = retry + 1），对齐上游 OkHttpUtils.newCallResponse（2xx/3xx
/// 与传输错误不重试）。webView POST 预检复用本函数（与主流程
/// `webview_fetch_with_rules` 的预检汇聚点同语义）。
async fn send_http_with_retry(
    client: &LegadoClient,
    plan: &PreparedRequest,
) -> Result<RawResponse, LegadoError> {
    let mut retries_remaining = plan.retry;
    loop {
        let response = send_request_once(client, plan).await?;
        if (200..400).contains(&response.status) || retries_remaining == 0 {
            return Ok(response);
        }
        retries_remaining -= 1;
    }
}

/// 发送请求（类型化错误版）：`data:` URI 本地短路 → `webView` 分支 →
/// 普通 HTTP（retry + 跟随/不跟随重定向 + proxy/dnsIp 派生）
///
/// 分支次序对齐主流程 `fetch_page` 与上游 `getStrResponseAwait`：
/// data URI → `type`（hex，在 [`finalize_response`] 层短路）→ `webView` →
/// 普通请求；`type` 选项存在时不进 WebView（上游 webView 分支前的
/// `type != null` 提前返回同语义）。
async fn send_plan_typed(plan: &PreparedRequest) -> Result<RawResponse, LegadoError> {
    if let Some(bytes) = &plan.data_uri_bytes {
        return Ok(RawResponse {
            status: 200,
            headers: HashMap::new(),
            body: bytes.clone(),
            url: plan.url.clone(),
            pre_decoded: false,
        });
    }
    if plan.use_web_view && plan.response_type.is_none() {
        return send_plan_webview(plan).await;
    }
    let client = client_for_plan(plan).map_err(LegadoError::Internal)?;
    send_http_with_retry(&client, plan).await
}

/// [`send_plan_typed`] 的字符串错误包装（既有入口行为不变）
async fn send_plan_async(plan: &PreparedRequest) -> Result<RawResponse, String> {
    send_plan_typed(plan).await.map_err(|e| e.to_string())
}

fn send_plan_blocking(plan: &PreparedRequest) -> Result<RawResponse, String> {
    block_on(send_plan_async(plan))
}

/// 构造 WebView 事件 `headers` 字段（JSON 对象字符串）——与主流程
/// `legado-fetcher` `web_book::serialize_webview_headers` 同语义：
/// - 剔除内部 `CookieJar` 标记头（写侧门控标记不得经 WebView `loadUrl`
///   附加头外泄）；
/// - 缺 `User-Agent` 时补进程默认 UA（对齐上游 `BaseSource.getHeaderMap`
///   缺省注入 UA + `BackstageWebView` 以 `headerMap[UA]` 设 userAgentString）；
/// - 属域 JS cookie 不在此重复（cookie 经 `WebViewRequest.cookie` 由
///   CookieManager 预写；`plan.headers` 中脚本显式给出的 Cookie 头按主流程
///   同口径透传）。
fn serialize_webview_headers_for_script(headers: &HashMap<String, String>) -> String {
    let mut map = headers.clone();
    map.retain(|k, _| !k.eq_ignore_ascii_case(COOKIE_JAR_HEADER));
    if !map.keys().any(|k| k.eq_ignore_ascii_case("user-agent")) {
        map.insert("User-Agent".to_string(), default_user_agent());
    }
    serde_json::to_string(&map).unwrap_or_default()
}

/// 脚本路径 URL 选项 `webView=true` 分支（步骤 5 第二轮）
///
/// 建模自主流程 `legado-fetcher` `web_book::webview_fetch_with_rules`，差异：
/// 无正文规则穿透参数（脚本路径没有 rule webJs/sourceRegex）、等待经
/// `spawn_blocking` 承载（同步等待形态参照 `platform.rs` `java.webView`，
/// 但不阻塞 tokio worker——批量入口 `ajaxAll`/`ajaxTestAll` 的 buffered
/// 并发不被 Condvar 阻塞卡死）。语义对齐点：
/// - 无订阅者（桌面/服务端/无头环境）→ 明确错误，**不降级普通 HTTP**
///   （用户裁决 2026-12-26，docs/REFACTORING_NEXT_BATCHES_20261226.md）；
/// - POST：先经统一路径发普通请求预检（保留 retry/proxy/dnsIp/timeout），
///   非 2xx → 错误；响应体四级解码后作为 `html`、以最终 URL 载入 WebView
///   （对齐上游 `AnalyzeUrl.kt:462-481`）；
/// - GET：直接以解析后 URL 载入；
/// - `webJs` → WebView 内执行 JS；`webViewDelayTime` → 等待延时；
///   `source_key` 留空（不注入 java/source/cache 接口）；`cookie` 预填
///   属域 JS cookie；headers 处理同主流程（见
///   [`serialize_webview_headers_for_script`]）；
/// - 等待上限 60s（[`legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT`]）；
/// - 回流结果已是解码后 Unicode 文本 → `pre_decoded` 标记，调用方不得
///   再解码（防二次解码乱码）。
async fn send_plan_webview(plan: &PreparedRequest) -> Result<RawResponse, LegadoError> {
    let url = plan.url.clone();
    if !legado_core::webview_channel::has_subscribers() {
        return Err(LegadoError::Internal(format!(
            "URL 选项 webView=true 需要 WebView 能力，但当前无 WebView 通道订阅者（桌面/服务端/无头环境不可用；请求 {url}）"
        )));
    }

    let (webview_url, webview_html) = if plan.method == Method::Post {
        // POST 预检：与主流程一致——先经统一汇聚点发普通 POST（保留
        // retry/proxy/dnsIp/timeout 语义），非 2xx 直接报错，响应体解码后
        // 作为 html 载入 WebView
        let client = client_for_plan(plan).map_err(LegadoError::Internal)?;
        let response = send_http_with_retry(&client, plan).await?;
        if !(200..300).contains(&response.status) {
            return Err(LegadoError::Network(format!(
                "HTTP {} for {}",
                response.status, url
            )));
        }
        let final_url = if response.url.is_empty() {
            url.clone()
        } else {
            response.url.clone()
        };
        let body = decode_web_response(&response.body, &response.headers, plan.charset.as_deref());
        (final_url, body)
    } else {
        (url.clone(), String::new())
    };

    let headers_json = serialize_webview_headers_for_script(&plan.headers);
    let req = legado_core::webview_channel::WebViewRequest {
        key: String::new(),
        action: "webView".to_string(),
        html: webview_html,
        url: webview_url.clone(),
        js: plan.web_js.clone().unwrap_or_default(),
        source_regex: String::new(),
        override_url_regex: String::new(),
        cache_first: false,
        delay_time: plan.web_view_delay_time as i64,
        is_rule: false,
        result: String::new(),
        // 留空：参考版 URL 选项路径 isRule=false → 不注入 java/source/cache
        // 接口（与主流程 webview_fetch_with_rules 同口径）
        source_key: String::new(),
        cookie: crate::host_api::cookie_store::cookies_for_url(&webview_url),
        created_at_ms: 0,
    };
    // 发起与等待拆分（同主流程批2C 形态）：入表 + 广播取 handle，再经
    // `spawn_blocking` 承载 Condvar 阻塞等待（任务不可取消，脚本路径无
    // 外部取消源——platform.rs `java.webView` 同步等待先例，故不设取消守卫）
    let handle =
        legado_core::webview_channel::webview_manager().request_with_headers(req, headers_json);
    let wait_timeout = legado_core::webview_channel::DEFAULT_WEBVIEW_TIMEOUT;
    let waited = tokio::task::spawn_blocking(move || handle.wait_result(wait_timeout))
        .await
        .map_err(|e| LegadoError::Internal(format!("WebView 等待任务失败: {e}")))?;
    let outcome = waited.map_err(|e| match e {
        LegadoError::Timeout(_) => {
            LegadoError::Timeout(format!("URL 选项 webView=true 等待 WebView 超时（{url}）"))
        }
        other => LegadoError::Internal(format!("URL 选项 webView=true 执行失败（{url}）：{other}")),
    })?;
    if outcome.result.starts_with("[ERROR]") || outcome.result.trim().is_empty() {
        return Err(LegadoError::Internal(format!(
            "URL 选项 webView=true 执行失败（{url}）：{}",
            if outcome.result.trim().is_empty() {
                "WebView 返回空结果"
            } else {
                outcome.result.as_str()
            }
        )));
    }
    let final_url = if outcome.final_url.trim().is_empty() {
        webview_url
    } else {
        outcome.final_url
    };
    Ok(RawResponse {
        status: 200,
        headers: HashMap::new(),
        body: outcome.result.into_bytes(),
        url: final_url,
        pre_decoded: true,
    })
}

/// 最终响应体处理：`type` 非空 → 原始字节 hex（上游 `HexUtil.encodeHexStr`）；
/// webView 回流（`pre_decoded`）→ 原样返回；否则四级解码 + XML 前缀补齐 +
/// `bodyJs` 二次处理
fn finalize_response(
    plan: &PreparedRequest,
    raw: RawResponse,
    eval: JsEval<'_>,
) -> Result<String, String> {
    if plan.response_type.is_some() {
        return Ok(crate::host_api::encoding::hex_encode_bytes(&raw.body));
    }
    // webView 分支（步骤 5 第二轮）：结果已是解码后 Unicode 文本——不再
    // 解码、不补 XML 前缀、不执行 bodyJs（对齐上游 executeStrRequest 的
    // webView 分支直接返回）
    if raw.pre_decoded {
        return Ok(String::from_utf8_lossy(&raw.body).into_owned());
    }
    let mut body = decode_web_response(&raw.body, &raw.headers, plan.charset.as_deref());
    if is_xml_content_type(&raw.headers)
        && !body.trim_start().to_ascii_lowercase().starts_with("<?xml")
    {
        body = format!("<?xml version=\"1.0\"?>{body}");
    }
    if let Some(body_js) = plan.body_js.as_deref() {
        let result_json = serde_json::to_string(&body).unwrap_or_else(|_| "\"\"".to_string());
        body = eval.eval(body_js, Some(&result_json))?;
    }
    Ok(body)
}

/// Content-Type 是否 XML（对齐上游 `xmlContentTypeRegex`）
fn is_xml_content_type(headers: &HashMap<String, String>) -> bool {
    headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case("content-type"))
        .map(|(_, v)| {
            let lower = v.to_ascii_lowercase();
            let mime = lower.split(';').next().unwrap_or("").trim();
            (mime.starts_with("application/") || mime.starts_with("text/")) && mime.contains("xml")
        })
        .unwrap_or(false)
}

// ============================================================
// 响应解码（对齐上游 OkHttpUtils.ResponseBody.text + EncodingDetect）
// ============================================================

/// 四级响应解码：显式 charset → Content-Type 头 → HTML meta → 探测回退
///
/// 前三级对齐原版 `ResponseBody.text()`（`explicit` = UrlOption.charset 最高
/// 优先，随后 `contentType()?.charset()`，再 `EncodingDetect.getHtmlEncode`
/// 的 meta 扫描）；第四级对齐其 meta 无果后的 ICU4J `CharsetDetector`
/// 统计探测，缺省 UTF-8。
///
/// 实现说明（步骤 5 第二轮对齐主流程）：
/// - 解码入口先剥离前导 UTF-8 BOM（对齐上游 `Utf8BomUtils.removeUTF8BOM`，
///   此前仅第四级自动探测经 `for_bom` 处理 BOM——声明编码路径的 BOM 字符
///   会残留在解码文本中）；
/// - 第四级采用 `chardetng` 统计探测，与主流程 `legado-fetcher`
///   `web_book::decode_detected_or_lossy` 同语义（Big5/Shift_JIS/EUC-JP/
///   EUC-KR 等无声明编码页可正确还原；此前为 `encoding_rs` BOM → 严格
///   UTF-8 → GB18030 试解码近似，未声明 Big5 等回 lossy UTF-8 的已知边界
///   已消除）。
fn decode_web_response(
    bytes: &[u8],
    headers: &HashMap<String, String>,
    explicit: Option<&str>,
) -> String {
    // 上游 Utf8BomUtils.removeUTF8BOM 语义：带声明编码解码前同样剥离
    let bytes = strip_utf8_bom(bytes);
    let candidates = [
        explicit
            .filter(|s| !s.trim().is_empty())
            .map(str::to_string),
        charset_from_content_type(headers),
        charset_from_html_meta(bytes),
    ];
    for label in candidates.into_iter().flatten() {
        if let Some(decoded) = decode_with_label(bytes, &label) {
            return decoded;
        }
    }
    decode_detected_or_lossy(bytes)
}

/// 剥离前导 UTF-8 BOM（EF BB BF）——对齐上游 `Utf8BomUtils.removeUTF8BOM`
///
/// UTF-16 BOM（FF FE / FE FF）不在此列：由第四级 `Encoding::for_bom`
/// 权威处理（与主流程同口径）。
fn strip_utf8_bom(bytes: &[u8]) -> &[u8] {
    bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes)
}

fn decode_with_label(bytes: &[u8], label: &str) -> Option<String> {
    let encoding = encoding_rs::Encoding::for_label(label.trim().as_bytes())?;
    let (decoded, _, _) = encoding.decode(bytes);
    Some(decoded.into_owned())
}

/// 第四级回退：BOM 权威 → chardetng 统计探测（步骤 5 第二轮：与主流程
/// `legado-fetcher` `web_book::decode_detected_or_lossy` 同语义）
///
/// - BOM（UTF-16 等）命中 → 按 BOM 编码无损解码（BOM 字节剥离）；
/// - chardetng 探测为 UTF-8（`Utf8Detection::Allow`）→ lossy UTF-8；
/// - 探测为其它编码（Big5/Shift_JIS/EUC-JP/EUC-KR/GBK 等）→ 无损试解码，
///   含替换字符（解码失败）时回落 lossy UTF-8。
fn decode_detected_or_lossy(bytes: &[u8]) -> String {
    if let Some((encoding, bom_len)) = encoding_rs::Encoding::for_bom(bytes) {
        return encoding
            .decode_without_bom_handling(&bytes[bom_len..])
            .0
            .into_owned();
    }
    let mut detector = EncodingDetector::new(Iso2022JpDetection::Deny);
    let _ = detector.feed(bytes, true);
    let guessed = detector.guess(None, Utf8Detection::Allow);
    if guessed == encoding_rs::UTF_8 {
        return String::from_utf8_lossy(bytes).into_owned();
    }
    match guessed.decode_without_bom_handling_and_without_replacement(bytes) {
        Some(decoded) => decoded.into_owned(),
        None => String::from_utf8_lossy(bytes).into_owned(),
    }
}

fn charset_from_content_type(headers: &HashMap<String, String>) -> Option<String> {
    let value = headers
        .iter()
        .find(|(name, _)| name.eq_ignore_ascii_case("content-type"))
        .map(|(_, value)| value.as_str())?;
    extract_charset_assignment(value)
}

fn extract_charset_assignment(value: &str) -> Option<String> {
    let lower = value.to_ascii_lowercase();
    let start = lower.find("charset")? + "charset".len();
    let tail = &value[start..];
    let equal = tail.find('=')?;
    let value = tail[equal + 1..].trim();
    let value = value.trim_start_matches(['"', '\'']);
    let charset = value.split([';', ' ', '"', '\'']).next().unwrap_or("");
    (!charset.is_empty()).then(|| charset.to_string())
}

fn charset_from_html_meta(bytes: &[u8]) -> Option<String> {
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(16 * 1024)]);
    let meta_re = regex::Regex::new(r##"(?is)<meta\b[^>]*>"##).ok()?;
    let attr_re = regex::Regex::new(
        r##"(?is)([a-z_:][a-z0-9_:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"##,
    )
    .ok()?;
    for tag in meta_re.find_iter(&head).map(|m| m.as_str()) {
        let mut attrs: HashMap<String, String> = HashMap::new();
        for caps in attr_re.captures_iter(tag) {
            let name = caps
                .get(1)
                .map(|m| m.as_str().to_ascii_lowercase())
                .unwrap_or_default();
            let value = caps
                .get(2)
                .or_else(|| caps.get(3))
                .or_else(|| caps.get(4))
                .map(|m| m.as_str().to_string())
                .unwrap_or_default();
            attrs.insert(name, value);
        }
        if let Some(charset) = attrs.get("charset").filter(|v| !v.trim().is_empty()) {
            return Some(charset.trim().to_string());
        }
        let is_content_type = attrs
            .get("http-equiv")
            .is_some_and(|v| v.eq_ignore_ascii_case("content-type"));
        if is_content_type {
            if let Some(cs) = attrs
                .get("content")
                .and_then(|v| extract_charset_assignment(v))
            {
                return Some(cs);
            }
        }
    }
    None
}

// ============================================================
// JS 宿主网络入口（统一 AnalyzeUrl 语义）
// ============================================================

/// httpGet(url, headers?) → 同步 HTTP GET，返回响应体文本
///
/// 对齐 AnalyzeUrl 语义：URL 模板/`,{json}` 选项（charset/type/retry/proxy/
/// followRedirects 等）经 `prepare_request` 生效；响应体按四级解码。
pub fn http_get(url: &str, headers: Option<&str>) -> Result<String, String> {
    http_get_eval(url, headers, None)
}

/// [`http_get`] 的当前上下文 JS 求值版本（模板 `{{}}`/`@js:` 求值用）
pub fn http_get_eval(
    url: &str,
    headers: Option<&str>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let options = RequestOptions {
        method: Some(Method::Get),
        headers: parse_headers(headers).unwrap_or_default(),
        headers_win: true,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("httpGet error: {}", e))?;
    finalize_response(&plan, raw, eval)
}

/// httpPost(url, body, headers?) → 同步 HTTP POST，返回响应体文本
///
/// 对齐 AnalyzeUrl 语义（method 强制 POST；URL 选项/charset/retry/proxy 生效）
pub fn http_post(url: &str, body: &str, headers: Option<&str>) -> Result<String, String> {
    http_post_eval(url, body, headers, None)
}

/// [`http_post`] 的当前上下文 JS 求值版本
pub fn http_post_eval(
    url: &str,
    body: &str,
    headers: Option<&str>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let options = RequestOptions {
        method: Some(Method::Post),
        headers: parse_headers(headers).unwrap_or_default(),
        headers_win: true,
        body: Some(body.to_string()),
        body_win: true,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("httpPost error: {}", e))?;
    finalize_response(&plan, raw, eval)
}

/// httpHead(url) → HEAD 请求，返回响应头 JSON 字符串
pub fn http_head(url: &str) -> Result<String, String> {
    http_head_eval(url, None)
}

/// [`http_head`] 的当前上下文 JS 求值版本
pub fn http_head_eval(url: &str, eval_cb: Option<JsEvalCallback<'_>>) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let options = RequestOptions {
        method: Some(Method::Head),
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("httpHead error: {}", e))?;
    serde_json::to_string(&raw.headers).map_err(|e| format!("httpHead serialize error: {}", e))
}

/// `java.ajax(url, callTimeout)` 第二参 → 逐请求超时（毫秒）
///
/// 原版语义（`JsExtensions.kt:134 ajax(url: Any, callTimeout: Long?)` →
/// `AnalyzeUrl` 链路到 OkHttp `callTimeout(it, TimeUnit.MILLISECONDS)`，
/// `AnalyzeUrlNetworkOptions.kt:117-119`）：
/// - `null` / 缺省 → `None`（沿用全局默认，行为与单参形态一致）；
/// - `0` → OkHttp 语义「不设 call timeout」（0 合法、不立即超时）——
///   本实现最接近映射为 `None`（不覆盖默认请求超时）；**不得**下传
///   `Duration::ZERO`（reqwest 对零时长 sleep 立即到期，会把原版可用形态
///   变成必失败）；
/// - `1..=Integer.MAX_VALUE` → `Some(ms)`；
/// - `< 0` 或 `> Integer.MAX_VALUE` → Err：原版 OkHttp `checkDuration`
///   抛 IllegalArgumentException，被 `ajax` 的 `runCatching` 捕获后返回
///   `stackTraceStr`（错误文本，非抛到 JS）；本实现以既有 `[ERROR]` 惯例承载。
pub fn call_timeout_to_request_timeout(
    call_timeout_ms: Option<i64>,
) -> Result<Option<u64>, String> {
    match call_timeout_ms {
        None => Ok(None),
        Some(0) => Ok(None),
        Some(t) if t < 0 => Err(format!(
            "ajax: callTimeout {t} 非法（原版 OkHttp checkDuration: timeout < 0）"
        )),
        Some(t) if t > i64::from(i32::MAX) => Err(format!(
            "ajax: callTimeout {t} 超过原版 OkHttp 上限 Integer.MAX_VALUE 毫秒"
        )),
        Some(t) => Ok(Some(t as u64)),
    }
}

/// ajax(options) → 通用 AJAX 请求（无显式 callTimeout，保持既有行为）
///
/// 支持两种输入（对齐原版 JsExtensions.ajax + 既有 options JSON 兼容）：
/// 1. URL 字符串（可含 `,{json}` 选项 / 模板 `{{}}`/`@js:`/`<js>`）→ 返回
///    **纯响应体文本**（原版 ajax 返回 StrResponse.body）；
/// 2. 标准 JSON `{"url":..., "method":..., "headers":..., "body":...}` →
///    返回 HttpResponse JSON（我方既有扩展形态，测试/内部调用兼容）。
pub fn ajax(input: &str) -> Result<String, String> {
    ajax_with_timeout(input, None)
}

/// 带调用方显式超时的 ajax 入口（`java.ajax` 第二参透传路径）
pub fn ajax_with_timeout(input: &str, call_timeout_ms: Option<u64>) -> Result<String, String> {
    ajax_with_timeout_eval(input, call_timeout_ms, None)
}

/// [`ajax_with_timeout`] 的当前上下文 JS 求值版本
pub fn ajax_with_timeout_eval(
    input: &str,
    call_timeout_ms: Option<u64>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let input = input.trim();
    if input.is_empty() {
        return Err("ajax: url is required".to_string());
    }
    if input.starts_with('{') {
        let opts: HttpOptions =
            serde_json::from_str(input).map_err(|e| format!("ajax parse options error: {}", e))?;
        if opts.url.is_empty() {
            return Err("ajax: url is required".to_string());
        }
        // 地址选项 method 对齐（与 URL 字符串路径同型，步骤 5 第二轮补充，
        // 独立审查建议 1，2026-12-27）：对象未显式写 method 时不再强制
        // GET 覆盖——留 `None` 给 `prepare_request` 回落 `AnalyzeUrl::method()`
        // （url 尾部地址选项 `,{"method":"POST"}` 可指定；缺省 GET）。
        // 对象显式写了 method 时仍以它为准。内部调用方核查（2026-12-27）：
        // JSON 形态仅 JS 入口透传（quickjs_impl ajax 注册）与既有测试使用，
        // 无依赖「强制 GET」的调用方（测试均显式传 method 或裸 URL）。
        let method = opts
            .method
            .as_deref()
            .map(|m| parse_method_strict(m, "ajax"))
            .transpose()?;
        let options = RequestOptions {
            method,
            headers: opts.headers.clone().unwrap_or_default(),
            headers_win: true,
            body: opts.body.clone(),
            body_win: true,
            call_timeout_ms: call_timeout_ms.or(opts.timeout_ms),
            include_global_headers: true,
            ..Default::default()
        };
        let plan = prepare_request(&opts.url, eval, options)?;
        let raw = send_plan_blocking(&plan).map_err(|e| format!("ajax request error: {}", e))?;
        let body = finalize_response(&plan, raw.clone(), eval)?;
        let result = HttpResponse {
            status_code: raw.status,
            body,
            headers: raw.headers,
            url: raw.url,
        };
        return serde_json::to_string(&result).map_err(|e| format!("ajax serialize error: {}", e));
    }
    // URL 字符串（可含 `,{json}` 选项 / 模板）：返回纯响应体文本
    let opts = HttpOptions {
        url: input.to_string(),
        timeout_ms: call_timeout_ms,
        ..Default::default()
    };
    ajax_request_body_eval(&opts, eval)
}

/// 合并书源请求头与会话 Cookie（对齐 Android AnalyzeUrl(source).getHeaderMap）
///
/// - 全局请求头（GLOBAL_HEADERS）：setup 阶段执行书源 header @js 规则后经
///   java.putGlobalHeaders 写入（书山聚合固定 X-Novel-Token 等），按当前书源
///   tag 隔离；JS 显式传入的 headers 优先。
/// - 会话 Cookie（GLOBAL_COOKIES）：书山登录/`java.setCookie` 写入的
///   X-Novel-Token 等。**上游同步（2026-09-23 用户裁决）：按请求 URL 的属域
///   取**（`cookie_store::cookies_for_url`，写读两侧均归一为
///   `getSubDomain(url)` 等价域名键，单一真源
///   [`legado_net::cookie_store::cookie_domain_key`]），去掉书源 tag 维度——
///   cookie 属于域名而非书源，同域 cookie 跨书源共享（对齐上游
///   `CookieManager.loadRequest` 按请求 URL 取 cookie 的语义）。
///   **按键合并**进已有 Cookie 头（已有同名键胜、非冲突 JS 键追加；
///   键查找大小写不敏感）——对齐上游 `AnalyzeUrl.setCookie` →
///   `CookieManager.mergeCookies` 语义。
///   不变式保留：**不相关域名的 cookie 绝不携带**（P2-19 核心修复，不得回退）。
fn merge_global_cookie(mut headers: HashMap<String, String>, url: &str) -> HashMap<String, String> {
    let tag = crate::host_api::current_source::current_source_tag();
    if let Some(t) = tag.as_deref() {
        for (k, v) in crate::host_api::global_headers::headers_for(t) {
            headers.entry(k).or_insert(v);
        }
    }
    crate::host_api::cookie_store::merge_js_cookies(&mut headers, url);
    headers
}

/// 对齐原版 AnalyzeUrl POST 分支：body 非空且未显式指定 Content-Type 时按
/// JSON 发送（postJson(body)）——书山 /details、/catalog 等服务端校验
/// Content-Type，缺省返回「缺少必要参数」（curl 实测 application/json 必带）。
/// 仅当 body 是 JSON 形态（{/[ 开头）才设 JSON Content-Type：书山 /login 等
/// 表单接口（email=..&password=..）若被标 JSON 会解析出空字段（实测
/// 「邮箱和密码不能为空」），须保持默认 application/x-www-form-urlencoded。
fn ensure_json_content_type(
    mut headers: HashMap<String, String>,
    body: &Option<String>,
) -> HashMap<String, String> {
    let has_ct = headers
        .keys()
        .any(|k| k.eq_ignore_ascii_case("content-type"));
    if has_ct {
        return headers;
    }
    if let Some(b) = body {
        let t = b.trim_start();
        if t.starts_with('{') || t.starts_with('[') {
            // JSON 形态 body：对齐原版 postJson(body)
            headers.insert(
                "Content-Type".to_string(),
                "application/json;charset=UTF-8".to_string(),
            );
        } else if t.contains('=') && !t.contains(' ') {
            // 表单形态 body（email=..&password=..）：显式 form-urlencoded，
            // 避免 reqwest 自动 text/plain 导致服务端解析空字段
            headers.insert(
                "Content-Type".to_string(),
                "application/x-www-form-urlencoded".to_string(),
            );
        }
    }
    headers
}

/// 「url,{json}」/裸 URL 请求，返回**纯响应体文本**（对齐原版 JsExtensions.ajax
/// 返回 StrResponse.body；七猫 qmParse 等直接 JSON.parse 响应体）
///
/// 单测入口（`ajax` URL 字符串路径经 [`ajax_request_body_eval`] 承载）
#[cfg(test)]
fn ajax_request_body(opts: &HttpOptions) -> Result<String, String> {
    ajax_request_body_eval(opts, JsEval { callback: None })
}

fn ajax_request_body_eval(opts: &HttpOptions, eval: JsEval<'_>) -> Result<String, String> {
    if opts.url.is_empty() {
        return Err("ajax: url is required".to_string());
    }
    // 地址选项 method 对齐原版（步骤 5 第二轮补充，2026-12-27）：调用方未显式
    // 传 method 时**不再**强制以 GET 覆盖 URL 地址选项——留 `None` 给
    // `prepare_request` 回落 `AnalyzeUrl::method()`（原版
    // `AnalyzeUrl.kt:266-273` 构造期消费 `UrlOption.getMethod()`：缺省
    // GET、地址选项 `,{"method":"POST"}` 可指定 POST/HEAD；`JsExtensions.ajax`
    // 不强制 method）。调用方显式传 method 时仍优先。body 维持既有消费
    // （原版 `UrlOption.body` 字段存在且构造期消费，`prepare_request` 的
    // `analyze.body()` 回落为既有对齐逻辑，本改动未新增）。
    let method = opts
        .method
        .as_deref()
        .map(|m| parse_method_strict(m, "ajax"))
        .transpose()?;
    let options = RequestOptions {
        method,
        headers: opts.headers.clone().unwrap_or_default(),
        headers_win: true,
        body: opts.body.clone(),
        body_win: true,
        call_timeout_ms: opts.timeout_ms,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(&opts.url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("ajax request error: {}", e))?;
    finalize_response(&plan, raw, eval)
}

/// ajaxAll(urls_json) → 批量并发请求（有界并发）
///
/// 每个 URL 均经 `AnalyzeUrl` 解析（模板/charset/type/retry/proxy/data: URI），
/// 返回 JSON 数组（每个 URL 的响应体，失败为空字符串）；顺序与输入一致。
pub fn ajax_all(urls_json: &str) -> Result<String, String> {
    ajax_all_eval(urls_json, None)
}

/// [`ajax_all`] 的当前上下文 JS 求值版本
pub fn ajax_all_eval(
    urls_json: &str,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    // 空输入 = 空列表（宿主入参宽松收敛：JS null/undefined → 空串，见
    // quickjs_impl::LooseStrList；空数组 `[]` 同样命中），不视为 parse 错误
    if urls_json.trim().is_empty() {
        return Ok("[]".to_string());
    }
    let eval = JsEval::from_option(eval_cb);
    let urls: Vec<String> =
        serde_json::from_str(urls_json).map_err(|e| format!("ajaxAll parse error: {}", e))?;
    let plans: Vec<Option<PreparedRequest>> = urls
        .iter()
        .map(|url| {
            prepare_request(
                url,
                eval,
                RequestOptions {
                    include_global_headers: true,
                    ..Default::default()
                },
            )
            .ok()
        })
        .collect();
    let raws: Vec<Result<RawResponse, String>> = block_on(async {
        use futures::stream::{self, StreamExt};
        stream::iter(plans.iter().cloned().map(|plan| async move {
            match plan {
                Some(plan) => send_plan_async(&plan).await,
                None => Err("ajaxAll: invalid url".to_string()),
            }
        }))
        // buffered：保持输入顺序（上游 mapAsync 语义；旧 buffer_unordered 会乱序）
        .buffered(AJAX_ALL_CONCURRENCY)
        .collect()
        .await
    });
    let mut bodies = Vec::with_capacity(urls.len());
    for (plan, raw) in plans.into_iter().zip(raws) {
        let body = match (plan, raw) {
            (Some(plan), Ok(raw)) => finalize_response(&plan, raw, eval).unwrap_or_default(),
            _ => String::new(),
        };
        bodies.push(body);
    }
    serde_json::to_string(&bodies).map_err(|e| format!("ajaxAll serialize error: {}", e))
}

/// ajaxTestAll 单项返回（对齐上游 `StrResponse` 字段形态，步骤 5 第二轮）
///
/// 上游字段 `raw`/`errorBody`（OkHttp 对象）我方无对应数据不返回；HTTP
/// 状态码以 `statusCode` 返回（上游经 `code()` 访问 raw.code——失败项上游
/// 造 200 合成响应，我方以 0 表示「无 HTTP 响应」，jsHelp 已注明）。
#[derive(Serialize)]
struct AjaxTestItem {
    /// 成功 = 最终 URL（对齐上游 `StrResponse.url()` = networkResponse 的
    /// 请求 URL；重定向后为最后一跳）；失败 = 解析后请求 URL / 模板原文
    url: String,
    /// 成功 = 四级解码后响应体文本；失败 = 错误消息（对齐上游
    /// `StrResponse(url, e.message)`）
    body: String,
    /// 成功 = 请求耗时 ms（发送区间——prepare/解码/bodyJs 不计入，近似）；
    /// 失败 = 错误码（[`ajax_test_error_code`] 近似映射，非原版一一对应）
    #[serde(rename = "callTime")]
    call_time: i64,
    /// HTTP 状态码（失败/无响应 = 0）
    #[serde(rename = "statusCode")]
    status_code: u16,
}

/// ajaxTestAll 失败项错误码——对原版错误码的**近似映射**（步骤 5 第二轮）
///
/// 原版（`AnalyzeUrl.kt:557-577`，isTest=true 捕获）按 JVM 异常类型分类：
/// SocketTimeoutException → -2、UnknownHostException → -3、ConnectException
/// → -4、SocketException → -5、SSLException → -6、InterruptedIOException
/// （含 timeout 标志）→ -1、其它 → -7。我方 `LegadoError` 无异常类型信息
/// （reqwest 错误链经 `LegadoClient` 拼接为字符串），只能按变体 + 链路关键
/// 字近似归类——**与原版并非一一对应**（同一失败在不同网络环境/平台可能
/// 落入相邻错误码），此为固有近似（代码注释与 jsHelp 均已声明）；集成测试
/// 只钉死可确定类别（-2 超时 / -3 DNS / -4 连接拒绝 / -7 其它）。
/// 原版 -1（InterruptedIOException 中断）我方脚本路径无对应取消语义，不映射。
///
/// 关键字同时匹配**英文措辞**与 **locale 无关的 errno 码**：OS 层错误文本
/// 随系统语言本地化（中文 Windows 连接拒绝为「由于目标计算机积极拒绝，
/// 无法连接。 (os error 10061)」，实测集成测试命中），英文关键字在该环境
/// 失配——errno 码（Windows 10061=WSAECONNREFUSED / 10054=WSAECONNRESET，
/// POSIX 111=ECONNREFUSED / 104=ECONNRESET）不随 locale 变化，作稳定锚点。
/// DNS 类不受影响：std 的 getaddrinfo 失败前缀「failed to lookup address
/// information」出自 Rust std（非本地化），`lookup` 关键字恒命中。
fn ajax_test_error_code(err: &LegadoError) -> i64 {
    match err {
        LegadoError::Timeout(_) => -2,
        LegadoError::Network(msg) => {
            let lower = msg.to_ascii_lowercase();
            if lower.contains("dns")
                || lower.contains("resolve")
                || lower.contains("lookup")
                || lower.contains("no such host")
            {
                -3
            } else if lower.contains("refused")
                || lower.contains("拒绝")
                || lower.contains("os error 10061")
                || lower.contains("os error 111")
            {
                -4
            } else if lower.contains("certificate")
                || lower.contains("tls")
                || lower.contains("ssl")
                || lower.contains("handshake")
            {
                -6
            } else if lower.contains("reset")
                || lower.contains("aborted")
                || lower.contains("broken pipe")
                || lower.contains("closed")
                || lower.contains("os error 10054")
                || lower.contains("os error 104")
            {
                -5
            } else {
                -7
            }
        }
        // 其它变体（Internal/解析失败/WebView 分支错误等）→ 原版「其它错误」类
        _ => -7,
    }
}

/// ajaxTestAll(urls_json, timeout_ms, skip_rate_limit) → JSON 数组（StrResponse 形态）
///
/// 宿主入口（timeout 必填校验等）在 `misc_api::ajax_test_all`；本函数承载
/// 统一请求路径的批量机制（与 `ajax_all_eval` 同族）。
///
/// 步骤 5 第二轮：由串行裸 GET 改为与 `ajax` 完全相同的统一请求路径
/// （`parse_analyze_url` → `prepare_request` → `send_plan_typed` →
/// `finalize_response`）——URL 模板 `{{}}`/`@js:`、`,{json}` 选项
/// （charset/type/retry/proxy/followRedirects/webView/dnsIp/headers…）、
/// 四级解码与 bodyJs 全部生效（项一的 webView/dnsIp 接线随统一路径自动
/// 贯通）。并发骨架参照 `ajax_all_eval`：有界并发 [`AJAX_ALL_CONCURRENCY`]
/// （4，原版 threadCount 语义我方无对应配置，登记差异）、`buffered` 保序
/// （返回顺序与入参一致）。
///
/// 单项失败不中断批次（对齐上游 isTest=true 语义）：`callTime` 为错误码
/// （[`ajax_test_error_code`] 近似映射）、`body` 为错误消息。
pub fn ajax_test_all_eval(
    urls_json: &str,
    timeout_ms: i64,
    skip_rate_limit: bool,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    // skipRateLimit：我方脚本路径无限流器（限流属主流程 DomainRateLimiter
    // 面，书源请求从未限速），参数接受但不生效（2026-12-27 裁决，jsHelp 注明）
    let _ = skip_rate_limit;
    // 空输入 = 空列表（同 ajaxAll 收敛口径：null/undefined → 空串、`[]`）
    if urls_json.trim().is_empty() {
        return Ok("[]".to_string());
    }
    let eval = JsEval::from_option(eval_cb);
    let urls: Vec<String> =
        serde_json::from_str(urls_json).map_err(|e| format!("ajaxTestAll parse error: {}", e))?;
    // timeout 映射（ajax 族 callTimeout 同口径）：0 → 不设逐请求超时（回落
    // URL 选项 `$timeout`/默认派生）；负值/超 Integer.MAX_VALUE → 各项直接
    // 失败 -7（对齐上游逐请求 OkHttp checkDuration 异常被 isTest 捕获的
    // 表现；原版 >Int.MaxValue 实为 Rhino 转换期整调用抛错，我方按项
    // -7 呈现，登记为近似差异）
    let timeout = call_timeout_to_request_timeout(Some(timeout_ms));
    // 逐项预解析须在 JS 线程完成（模板/选项求值依赖当前上下文）；解析
    // 失败（含 timeout 非法）保留错误消息，批内该项直接失败
    let prepared_items: Vec<(String, Result<PreparedRequest, String>)> = urls
        .iter()
        .map(|url| {
            let prepared = match &timeout {
                Ok(call_timeout_ms) => prepare_request(
                    url,
                    eval,
                    RequestOptions {
                        call_timeout_ms: *call_timeout_ms,
                        include_global_headers: true,
                        ..Default::default()
                    },
                ),
                Err(e) => Err(e.clone()),
            };
            (url.clone(), prepared)
        })
        .collect();
    // 并发发送（有界 4、保序）：计时区间 = 发送段（prepare/解码/bodyJs 不
    // 计入 callTime，近似——原版计时含请求执行全程）
    let results: Vec<Result<(u64, RawResponse), LegadoError>> = block_on(async {
        use futures::stream::{self, StreamExt};
        stream::iter(prepared_items.iter().map(|(_, prepared)| async move {
            match prepared.as_ref() {
                Ok(plan) => {
                    let start = Instant::now();
                    let raw = send_plan_typed(plan).await?;
                    Ok((start.elapsed().as_millis() as u64, raw))
                }
                // 预解析失败不发请求：包装为 Internal 统一走错误归类（-7）
                Err(msg) => Err(LegadoError::Internal(msg.clone())),
            }
        }))
        .buffered(AJAX_ALL_CONCURRENCY)
        .collect()
        .await
    });
    let mut items = Vec::with_capacity(urls.len());
    for ((template, prepared), result) in prepared_items.into_iter().zip(results) {
        let item = match (prepared, result) {
            // 预解析失败（模板/选项解析、timeout 非法）：body = 解析错误
            // 消息、url = 模板原文（无解析后 URL 可用）
            (Err(msg), _) => AjaxTestItem {
                url: template,
                body: msg,
                call_time: -7,
                status_code: 0,
            },
            // 发送失败：callTime = 错误码（近似映射）、body = 错误消息
            // （对齐上游 StrResponse(url, e.message) + putCallTime(code)）
            (Ok(plan), Err(err)) => AjaxTestItem {
                url: plan.url,
                body: err.to_string(),
                call_time: ajax_test_error_code(&err),
                status_code: 0,
            },
            // 成功：body = 四级解码/bodyJs 后文本；finalize（bodyJs 求值）
            // 失败按上游语义归入该项错误（-7），状态码保留实际响应
            (Ok(plan), Ok((elapsed_ms, raw))) => {
                let status = raw.status;
                // 最终 URL 优先（上游 StrResponse.url() = networkResponse 的
                // 请求 URL；重定向后为最后一跳），缺省回落请求 URL
                let url = if raw.url.is_empty() {
                    plan.url.clone()
                } else {
                    raw.url.clone()
                };
                match finalize_response(&plan, raw, eval) {
                    Ok(body) => AjaxTestItem {
                        url,
                        body,
                        call_time: elapsed_ms as i64,
                        status_code: status,
                    },
                    Err(e) => AjaxTestItem {
                        url,
                        body: e,
                        call_time: -7,
                        status_code: status,
                    },
                }
            }
        };
        items.push(item);
    }
    serde_json::to_string(&items).map_err(|e| format!("ajaxTestAll serialize error: {}", e))
}

/// connectFull(url, method?, headers?, body?, timeoutMs?) → 完整 HTTP 响应 JSON
///
/// 对应 Kotlin: `connect(urlStr, header, callTimeout): StrResponse`
/// 增强版：支持指定 HTTP 方法（GET/POST/HEAD/PUT/DELETE），返回完整响应。
/// URL 模板与 `,{json}` 选项（charset/type/retry/proxy/followRedirects 等）
/// 经 `AnalyzeUrl` 生效。
///
/// 返回 JSON：`{"status_code":200,"body":"...","headers":{...},"url":"..."}`
pub fn connect_full(
    url: &str,
    method: Option<&str>,
    headers_json: Option<&str>,
    body: Option<&str>,
    timeout_ms: Option<u64>,
) -> Result<String, String> {
    connect_full_eval(url, method, headers_json, body, timeout_ms, None)
}

/// [`connect_full`] 的当前上下文 JS 求值版本
pub fn connect_full_eval(
    url: &str,
    method: Option<&str>,
    headers_json: Option<&str>,
    body: Option<&str>,
    timeout_ms: Option<u64>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let method = match method {
        Some(m) => Some(parse_method_strict(m, "connect")?),
        None => None,
    };
    let headers: HashMap<String, String> = headers_json
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    let options = RequestOptions {
        method,
        headers,
        headers_win: false,
        body: body.map(|s| s.to_string()),
        body_win: true,
        call_timeout_ms: timeout_ms,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("connect request error: {}", e))?;
    let body = finalize_response(&plan, raw.clone(), eval)?;
    let result = HttpResponse {
        status_code: raw.status,
        body,
        headers: raw.headers,
        url: raw.url,
    };
    serde_json::to_string(&result).map_err(|e| format!("connect serialize error: {}", e))
}

/// connectNR(url, method?, headers?, body?, timeoutMs?) → 完整响应 JSON（不跟随重定向）
///
/// 对齐原版 JsExtensions.get/post/head 的 jsoup 语义（.followRedirects(false)）：
/// 拦截重定向场景（天悦小说 java.post(...).header("Location")）必须拿到
/// 302 响应的 Location 头；跟随重定向后头信息丢失 → header 返回 null。
/// URL 模板与 `,{json}` 选项经 `AnalyzeUrl` 生效（强制不跟随重定向）。
pub fn connect_no_redirect(
    url: &str,
    method: Option<&str>,
    headers_json: Option<&str>,
    body: Option<&str>,
    timeout_ms: Option<u64>,
) -> Result<String, String> {
    connect_no_redirect_eval(url, method, headers_json, body, timeout_ms, None)
}

/// [`connect_no_redirect`] 的当前上下文 JS 求值版本
pub fn connect_no_redirect_eval(
    url: &str,
    method: Option<&str>,
    headers_json: Option<&str>,
    body: Option<&str>,
    timeout_ms: Option<u64>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let method = match method {
        Some(m) => Some(parse_method_strict(m, "connectNR")?),
        None => None,
    };
    let headers: HashMap<String, String> = headers_json
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    let options = RequestOptions {
        method,
        headers,
        headers_win: false,
        body: body.map(|s| s.to_string()),
        body_win: true,
        call_timeout_ms: timeout_ms,
        force_no_redirect: true,
        include_global_headers: true,
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("connectNR request error: {}", e))?;
    let body = finalize_response(&plan, raw.clone(), eval)?;
    let result = HttpResponse {
        status_code: raw.status,
        body,
        headers: raw.headers,
        url: raw.url,
    };
    serde_json::to_string(&result).map_err(|e| format!("connectNR serialize error: {}", e))
}

/// headFull(url, headers?) → HEAD 请求完整响应 JSON
///
/// 对应 Kotlin: `head(urlStr, headers): Connection.Response`
pub fn head_full(url: &str, headers_json: Option<&str>) -> Result<String, String> {
    head_full_eval(url, headers_json, None)
}

/// [`head_full`] 的当前上下文 JS 求值版本
pub fn head_full_eval(
    url: &str,
    headers_json: Option<&str>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let headers: HashMap<String, String> = headers_json
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    let options = RequestOptions {
        method: Some(Method::Head),
        headers,
        headers_win: false,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("head request error: {}", e))?;
    let body = finalize_response(&plan, raw.clone(), eval)?;
    let result = HttpResponse {
        status_code: raw.status,
        body,
        headers: raw.headers,
        url: raw.url,
    };
    serde_json::to_string(&result).map_err(|e| format!("head serialize error: {}", e))
}

/// postFull(url, body, headers?) → POST 请求完整响应 JSON
///
/// 对应 Kotlin: `post(urlStr, body, headers): Connection.Response`
pub fn post_full(url: &str, body: &str, headers_json: Option<&str>) -> Result<String, String> {
    post_full_eval(url, body, headers_json, None)
}

/// [`post_full`] 的当前上下文 JS 求值版本
pub fn post_full_eval(
    url: &str,
    body: &str,
    headers_json: Option<&str>,
    eval_cb: Option<JsEvalCallback<'_>>,
) -> Result<String, String> {
    let eval = JsEval::from_option(eval_cb);
    let headers: HashMap<String, String> = headers_json
        .and_then(|s| serde_json::from_str(s).ok())
        .unwrap_or_default();
    let options = RequestOptions {
        method: Some(Method::Post),
        headers,
        headers_win: false,
        body: Some(body.to_string()),
        body_win: true,
        include_global_headers: true,
        ..Default::default()
    };
    let plan = prepare_request(url, eval, options)?;
    let raw = send_plan_blocking(&plan).map_err(|e| format!("post request error: {}", e))?;
    let body = finalize_response(&plan, raw.clone(), eval)?;
    let result = HttpResponse {
        status_code: raw.status,
        body,
        headers: raw.headers,
        url: raw.url,
    };
    serde_json::to_string(&result).map_err(|e| format!("post serialize error: {}", e))
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};

    use super::*;

    /// 判断响应体是否为有效 JSON 对象（httpbin 风格回显；区分 404/错误页）
    fn is_valid_response(body: &str) -> bool {
        !body.is_empty() && body.trim_start().starts_with('{')
    }

    /// 本地回环 mock 服务器读到的一个 HTTP/1.1 请求
    struct MockRequest {
        method: String,
        path: String,
        query: String,
        headers: Vec<(String, String)>,
        body: String,
    }

    impl MockRequest {
        /// 请求头 → JSON 对象（/get、/headers 回显用；键保持服务器收到时的大小写）
        fn headers_json(&self) -> serde_json::Value {
            let mut map = serde_json::Map::new();
            for (k, v) in &self.headers {
                map.insert(k.clone(), serde_json::Value::String(v.clone()));
            }
            serde_json::Value::Object(map)
        }

        /// query 串 → args 映射（httpbin /get 回显用；值保持 URL 编码原样）
        fn args_json(&self) -> serde_json::Value {
            let mut map = serde_json::Map::new();
            for kv in self.query.split('&').filter(|s| !s.is_empty()) {
                let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
                map.insert(k.to_string(), serde_json::Value::String(v.to_string()));
            }
            serde_json::Value::Object(map)
        }
    }

    /// 逐字节读取一个完整 HTTP/1.1 请求（头到 `\r\n\r\n` + Content-Length body）
    fn read_mock_http_request(sock: &mut std::net::TcpStream) -> Option<MockRequest> {
        let mut head: Vec<u8> = Vec::new();
        let mut byte = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") {
            if sock.read_exact(&mut byte).is_err() {
                return None;
            }
            head.push(byte[0]);
            if head.len() > 65_536 {
                return None;
            }
        }
        let head_str = String::from_utf8_lossy(&head).into_owned();
        let mut lines = head_str.lines();
        let request_line = lines.next().unwrap_or_default();
        let mut parts = request_line.split_whitespace();
        let method = parts.next().unwrap_or("GET").to_uppercase();
        let target = parts.next().unwrap_or("/");
        let (path, query) = match target.split_once('?') {
            Some((p, q)) => (p, q),
            None => (target, ""),
        };
        let mut headers = Vec::new();
        for line in lines {
            if line.is_empty() {
                continue;
            }
            if let Some((k, v)) = line.split_once(':') {
                headers.push((k.trim().to_string(), v.trim().to_string()));
            }
        }
        let content_length = headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
            .and_then(|(_, v)| v.parse::<usize>().ok())
            .unwrap_or(0);
        let mut body_buf = vec![0u8; content_length];
        if content_length > 0 && sock.read_exact(&mut body_buf).is_err() {
            return None;
        }
        Some(MockRequest {
            method,
            path: path.to_string(),
            query: query.to_string(),
            headers,
            body: String::from_utf8_lossy(&body_buf).into_owned(),
        })
    }

    /// 最小本地回环 httpbin 风格 mock 服务器（本模块 10 例真联网用例的确定性替身，
    /// 替代 `https://httpbin.org/...`——外部 503/验证页/断网会让软断言用例静默通过）。
    ///
    /// 按用例实际断言逐一核对，复刻所需 httpbin 行为子集：
    /// - `GET /get`     → `{"url","args","headers","origin"}`（回显 query/请求头，httpbin 签名）
    /// - `GET /headers` → `{"headers":{...}}`（回显请求头）
    /// - `POST /post`   → `{"data","json","headers","url"}`（回显 body；body 为 JSON 时附解析结果）
    /// - HEAD 任意路由  → 200（仅响应头、无 body）
    /// - 其他路由       → 404 `{"error":"not found"}`（「故意破坏」对照用）
    ///
    /// std `TcpListener` + 单线程模式（与 `spawn_search_loopback_server` /
    /// `spawn_cookie_echo_server` 同款；legado-js 的 quickjs tokio feature 无 net）；
    /// 回环流量经 `no_proxy` 豁免系统/环境变量代理（P2-17 约定，见
    /// 回环共享池 `PoolKind::Loopback` / `PoolKind::NoRedirectLoopback`）。
    fn spawn_httpbin_mock(max_conns: usize) -> std::net::SocketAddr {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        let origin = addr.to_string();
        std::thread::spawn(move || {
            for stream in listener.incoming().take(max_conns) {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                let Some(req) = read_mock_http_request(&mut sock) else {
                    continue;
                };
                let (status, body) = if req.method == "HEAD" {
                    ("200 OK", String::new())
                } else if req.path == "/get" {
                    // httpbin /get 回显：url 为完整请求 URL，origin 为 host（去端口）
                    let host = origin.split_once(':').map_or(origin.as_str(), |(h, _)| h);
                    (
                        "200 OK",
                        serde_json::json!({
                            "url": format!("http://{origin}{path}", path = req.path),
                            "args": req.args_json(),
                            "headers": req.headers_json(),
                            "origin": host,
                        })
                        .to_string(),
                    )
                } else if req.path == "/headers" {
                    (
                        "200 OK",
                        serde_json::json!({ "headers": req.headers_json() }).to_string(),
                    )
                } else if req.path == "/post" {
                    let mut v = serde_json::json!({
                        "data": req.body,
                        "headers": req.headers_json(),
                        "url": format!("http://{origin}{}", req.path),
                    });
                    if let Ok(parsed) = serde_json::from_str::<serde_json::Value>(&req.body) {
                        v["json"] = parsed;
                    }
                    ("200 OK", v.to_string())
                } else {
                    ("404 Not Found", r#"{"error":"not found"}"#.to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {len}\r\nConnection: close\r\n\r\n{body}",
                    len = body.len()
                );
                let _ = sock.write_all(resp.as_bytes());
            }
        });
        addr
    }

    /// 测试 http_get 基本请求（本地回环 mock：`/get` 回显 url/args/headers）
    #[test]
    fn test_http_get_basic() {
        let addr = spawn_httpbin_mock(4);
        let body =
            http_get(&format!("http://{addr}/get"), None).expect("http_get 到本地回环 mock 应成功");
        assert!(is_valid_response(&body), "响应应为 JSON 对象: {body}");
        assert!(body.contains("/get"), "回显 URL 应含请求路径: {body}");
        assert!(
            body.contains("\"url\""),
            "响应应含 httpbin 风格回显 url 字段: {body}"
        );
    }

    /// 测试 http_get 带自定义 headers（本地回环 mock：`/headers` 回显请求头）
    ///
    /// 头名大小写不敏感比对：reqwest 在 wire 上把请求头名小写化发送（hyper
    /// `HeaderName` 规范），mock 忠实回显 wire 形态（`x-custom-header`）；
    /// 原 httpbin 用例的客户端保留原始大小写，此处按 HTTP 头语义等价放宽。
    #[test]
    fn test_http_get_with_headers() {
        let addr = spawn_httpbin_mock(4);
        let headers = r#"{"X-Custom-Header": "test-value"}"#;
        let body = http_get(&format!("http://{addr}/headers"), Some(headers))
            .expect("http_get 到本地回环 mock 应成功");
        assert!(is_valid_response(&body), "响应应为 JSON 对象: {body}");
        let lower = body.to_ascii_lowercase();
        assert!(
            lower.contains("x-custom-header"),
            "响应应包含自定义请求头（大小写不敏感）: {body}"
        );
        assert!(
            lower.contains("test-value"),
            "响应应包含自定义请求头的值: {body}"
        );
    }

    /// 测试 http_post 基本请求（本地回环 mock：`/post` 回显 data/json）
    #[test]
    fn test_http_post_basic() {
        let addr = spawn_httpbin_mock(4);
        let body = http_post(
            &format!("http://{addr}/post"),
            r#"{"key": "value"}"#,
            Some(r#"{"Content-Type": "application/json"}"#),
        )
        .expect("http_post 到本地回环 mock 应成功");
        assert!(is_valid_response(&body), "响应应为 JSON 对象: {body}");
        assert!(!body.is_empty(), "POST 响应体不应为空");
        assert!(body.contains("key"), "响应应包含请求体中的 key: {body}");
        assert!(body.contains("value"), "响应应包含请求体中的 value: {body}");
    }

    /// 测试 http_head 返回 headers JSON（本地回环 mock：HEAD `/get`）
    #[test]
    fn test_http_head() {
        let addr = spawn_httpbin_mock(4);
        let headers_json =
            http_head(&format!("http://{addr}/get")).expect("http_head 到本地回环 mock 应成功");
        let parsed: HashMap<String, String> =
            serde_json::from_str(&headers_json).expect("httpHead 应返回有效 JSON");
        assert!(!parsed.is_empty(), "HEAD 响应应含响应头: {parsed:?}");
        assert!(
            parsed
                .keys()
                .any(|k| k.eq_ignore_ascii_case("content-type")),
            "应含 mock 服务器返回的 Content-Type 响应头: {parsed:?}"
        );
    }

    /// 测试 ajax 通用接口（GET，本地回环 mock：`/get` 回显）
    #[test]
    fn test_ajax_get() {
        let addr = spawn_httpbin_mock(4);
        let opts = serde_json::json!({
            "method": "GET",
            "url": format!("http://{addr}/get"),
            "headers": {"Accept": "application/json"}
        });
        let resp_json = ajax(&opts.to_string()).expect("ajax GET 到本地回环 mock 应成功");
        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("ajax 响应应可解析");
        assert_eq!(
            resp.status_code, 200,
            "mock 服务器应返回 200: {}",
            resp.body
        );
        assert!(!resp.body.is_empty(), "GET 响应体不应为空");
        assert!(
            is_valid_response(&resp.body),
            "响应应为 JSON 对象: {}",
            resp.body
        );
        assert!(
            resp.body.contains("/get"),
            "回显 URL 应含请求路径: {}",
            resp.body
        );
    }

    /// 原版「url,{json}」格式外网诊断：依赖 httpbin.org，不能作为离线 CI 门禁。
    /// URL option 解析由本地 AnalyzeUrl/JS bridge 回归覆盖。
    #[test]
    #[ignore = "依赖 httpbin.org，外部 503/验证页会改变响应体格式"]
    fn test_ajax_url_option_format_returns_body() {
        let input =
            r#"https://httpbin.org/get,{"method":"GET","headers":{"Accept":"application/json"}}"#;
        let result = ajax(input);
        if let Ok(body) = result {
            let head: String = body.chars().take(80).collect();
            assert!(
                body.trim_start().starts_with('{'),
                "应返回纯响应体文本(JSON)，而非 HttpResponse 包装: {}",
                head
            );
        }
    }

    /// 测试 ajax 通用接口（POST，本地回环 mock：`/post` 回显 data/json）
    #[test]
    fn test_ajax_post() {
        let addr = spawn_httpbin_mock(4);
        let opts = serde_json::json!({
            "method": "POST",
            "url": format!("http://{addr}/post"),
            "body": "{\"hello\": \"world\"}",
            "headers": {"Content-Type": "application/json"},
            "timeout_ms": 10000
        });
        let resp_json = ajax(&opts.to_string()).expect("ajax POST 到本地回环 mock 应成功");
        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("ajax 响应应可解析");
        assert_eq!(
            resp.status_code, 200,
            "mock 服务器应返回 200: {}",
            resp.body
        );
        assert!(
            resp.body.contains("hello"),
            "回显体应含请求字段 hello: {}",
            resp.body
        );
        assert!(
            resp.body.contains("world"),
            "回显体应含请求值 world: {}",
            resp.body
        );
    }

    /// 测试 ajax 空 URL 应报错
    #[test]
    fn test_ajax_empty_url() {
        let opts = r#"{"method": "GET", "url": ""}"#;
        let result = ajax(opts);
        assert!(result.is_err(), "空 URL 应返回错误");
        assert!(result.unwrap_err().contains("url is required"));
    }

    /// 测试 ajax 不支持的 HTTP 方法
    #[test]
    fn test_ajax_unsupported_method() {
        let opts = r#"{"method": "PATCH", "url": "https://httpbin.org/patch"}"#;
        let result = ajax(opts);
        assert!(result.is_err(), "PATCH 方法应返回错误");
        assert!(result.unwrap_err().contains("unsupported method"));
    }

    /// 测试 ajaxAll 批量并发请求（本地回环 mock：3 个并发 `/get` 回显）
    #[test]
    fn test_ajax_all() {
        let addr = spawn_httpbin_mock(8);
        let urls = serde_json::json!([
            format!("http://{addr}/get"),
            format!("http://{addr}/get"),
            format!("http://{addr}/get")
        ]);
        let results_json = ajax_all(&urls.to_string()).expect("ajaxAll 到本地回环 mock 应成功");
        let results: Vec<String> = serde_json::from_str(&results_json).expect("结果应可解析");
        assert_eq!(results.len(), 3, "应返回 3 个结果");
        for body in &results {
            assert!(
                is_valid_response(body),
                "每个响应体都应为 JSON 对象: {body}"
            );
            assert!(
                body.contains("/get"),
                "回显 URL 应含请求路径（httpbin 标识的本地等价物）: {body}"
            );
        }
    }

    /// 测试 ajaxAll 无效 JSON 输入
    #[test]
    fn test_ajax_all_invalid_json() {
        let result = ajax_all("not a json array");
        assert!(result.is_err(), "无效 JSON 应返回错误");
        assert!(result.unwrap_err().contains("parse error"));
    }

    /// 测试 parse_headers 解析正确 / 异常输入
    #[test]
    fn test_parse_headers() {
        let valid = r#"{"Authorization": "Bearer token123"}"#;
        let map = parse_headers(Some(valid));
        assert!(map.is_some());
        assert_eq!(
            map.unwrap().get("Authorization").unwrap(),
            "Bearer token123"
        );

        // 无效 JSON 返回 None
        let map = parse_headers(Some("not json"));
        assert!(map.is_none());

        // None 返回 None
        let map = parse_headers(None);
        assert!(map.is_none());
    }

    /// 四个进程级共享池均可构建，且重复取回同一实例（槽位注册表幂等，
    /// 2026-09-24 性能专项：不再每调用新建客户端/连接池）；注册共享
    /// store 钩子后四池共用同一 CookieStore（脑裂修复），reset 后四池
    /// 全部可重建且 store 内容不丢（设计项 A + 脑裂修复）
    #[test]
    fn test_shared_client_pools() {
        let _lock = lock_pool_test();
        register_test_persistence();
        register_test_store();
        reset_shared_client_pools();
        for (loopback, no_redirect) in [(false, false), (true, false), (false, true), (true, true)]
        {
            assert!(
                shared_client(loopback, no_redirect).is_ok(),
                "共享池 (loopback={loopback}, no_redirect={no_redirect}) 应构建成功"
            );
        }
        // 幂等：两次取回共享同一实例（cookie_store 内部分配指针一致）
        let a = shared_client(false, false).expect("默认池");
        let b = shared_client(false, false).expect("默认池");
        assert!(
            std::ptr::eq(
                std::sync::Arc::as_ptr(a.cookie_store()),
                std::sync::Arc::as_ptr(b.cookie_store())
            ),
            "同一池两次取回应为同一实例（连接池复用前提）"
        );
        // 脑裂修复：注册共享 store 后不同池共用同一 CookieStore
        // （FFI 主链路与 JS 桥池同罐，上游单客户端单 CookieStore 语义）
        let c = shared_client(true, false).expect("回环池");
        assert!(
            std::ptr::eq(
                std::sync::Arc::as_ptr(a.cookie_store()),
                std::sync::Arc::as_ptr(c.cookie_store())
            ),
            "注册共享 store 后回环池与默认池应共用同一 CookieStore（脑裂修复）"
        );
        // reset 后四池全部可重建（重建走当前持久化钩子 + 共享 store；
        // store 指针不变、客户端实例必变）
        let before_reset = shared_client(true, false).expect("回环池（reset 前）");
        reset_shared_client_pools();
        for (loopback, no_redirect) in [(false, false), (true, false), (false, true), (true, true)]
        {
            let rebuilt = shared_client(loopback, no_redirect).expect("reset 后共享池应重建成功");
            assert!(
                std::sync::Arc::ptr_eq(before_reset.cookie_store(), rebuilt.cookie_store()),
                "reset 后共享池应复用同一 CookieStore（内容不丢）"
            );
        }
        let after_reset = shared_client(true, false).expect("回环池（reset 后）");
        assert_ne!(
            before_reset.client_id(),
            after_reset.client_id(),
            "reset 后应重建底层客户端实例"
        );
    }

    /// 共享池 keep-alive 复用证明（2026-09-24 性能专项）：
    /// 同一共享客户端连发 N 次 → 服务端仅 1 次 accept（池内 keep-alive 复用）；
    /// 每请求新建 LegadoClient → N 次 accept（修复前行为，回归对照）。
    /// HTTP 层计数等价反映 TLS 层成本：每新建连接 = 1 次 TCP + 1 次 TLS 握手。
    ///
    /// # 偶发失败加固（2026-10-07）
    ///
    /// **偶发证据**：`b7ffa8365f` 轮 Rust CI（job 112368502807 首次尝试）红于
    /// ①断言（实测 2 次 accept）；同作业重跑绿、最新轮绿、本地连跑 10 次全绿。
    /// CI 日志可读出测试体耗时 ≈10.08s（共享池锁释放 16:08:10.2768 → panic
    /// 16:08:20.3559），与 mock 服务器 10s 读超时吻合。
    ///
    /// **机理**（本地实测复现；产品代码无缺陷）：
    /// - 触发源（客户端连接池，良性）：reqwest/hyper-util `one_connection_for`
    ///   固定让 `checkout` 与 `connect_to` 赛跑；若上一响应连接的异步归还
    ///   （`try_send_request` 的 `on_idle` 任务落池）尚未完成，checkout 为
    ///   Pending，客户端会额外开一条 TCP 连接（该连接照常入池复用）。本地
    ///   20 万次无间隔连续请求实测 6 次幻影连接（≈3e-5/请求，逐连接请求数
    ///   如 [11304, 8696]、[20000, 0]）——CI 每轮 4 次请求转换，量级相符。
    /// - 放大器（测试夹具）：原夹具单线程串行 accept，第二条连接要等第一条
    ///   连接读超时（10s `SO_RCVTIMEO`）才被 accept → 落在新连接上的请求被
    ///   卡 ≈10s（仍成功：客户端读超时 60s）。确定性演示：第二条连接发起
    ///   请求后 9.9986s 收到响应、accept=2——与 CI 的「2 次 accept + 测试体
    ///   ~10s」签名一致。
    ///
    /// **加固**（回归区分度不退让：修复前「每请求新建客户端」= 5 次 accept 必红）：
    /// - ① 请求间插入 `POOL_RETURN_GAP`（10ms）：等上一响应连接归还连接池后
    ///   再发下一请求 ⇒ checkout 首轮即 Ready ⇒ hyper-util 不启动 `connect_to`。
    ///   实测：无间隔 6 幻影/20 万请求 → 1ms 间隔 0 幻影/20 万请求；加固后
    ///   形状回放 1000 轮（5 请求/轮 + 10ms 间隔）0 失败。
    /// - ② 夹具改并发 accept（每连接独立线程）：残余竞争即时呈现为
    ///   「accept=2 断言失败」，不再被 10s 读超时放大成停顿/掩盖失败时序。
    /// - 断言口径不变：①恰 1 次 accept；②恰 N 次新增 accept（1+N 总数）。
    #[test]
    fn test_shared_pool_reuses_keep_alive() {
        let _lock = lock_pool_test();
        register_test_persistence();
        const N: usize = 5;
        let (addr, accepts) = spawn_counting_keep_alive_server(N + N + 2);
        let base = format!("http://{addr}/");

        // ① 共享客户端（回环池）连发 N 次：应仅 1 次 accept
        let client = shared_client_for_url(&base).expect("共享池");
        block_on(async {
            for i in 0..N {
                if i > 0 {
                    // 见上方加固①②：留给上一响应连接归还连接池的时间窗
                    tokio::time::sleep(POOL_RETURN_GAP).await;
                }
                let resp = client.get(&base, None).await.expect("共享池 GET 应成功");
                assert!(resp.status == 200, "状态码应为 200: {}", resp.status);
            }
        });
        let shared_accepts = accepts.load(std::sync::atomic::Ordering::SeqCst);
        assert_eq!(
            shared_accepts, 1,
            "共享池 {N} 次请求应复用同一连接（1 次 accept），实测 {shared_accepts}"
        );

        // ② 每请求新建客户端（修复前行为）连发 N 次：应 N 次 accept
        block_on(async {
            for _ in 0..N {
                let fresh = LegadoClient::new(LegadoClientConfig {
                    no_proxy: true,
                    ..Default::default()
                })
                .expect("新建客户端");
                let resp = fresh.get(&base, None).await.expect("新建客户端 GET 应成功");
                assert!(resp.status == 200, "状态码应为 200: {}", resp.status);
            }
        });
        let total_accepts = accepts.load(std::sync::atomic::Ordering::SeqCst);
        assert_eq!(
            total_accepts,
            1 + N,
            "新建客户端 {N} 次请求应新建 {N} 连接（共 {N}+1 次 accept）"
        );
    }

    /// 共享池连续请求的最小间隔（加固①②：等上一响应连接归还连接池再发
    /// 下一请求，规避 hyper-util checkout/connect 竞争产生的幻影连接；
    /// 实测 1ms 已 0/20 万，取 10 倍余量）
    const POOL_RETURN_GAP: std::time::Duration = std::time::Duration::from_millis(10);

    /// 最小 keep-alive 计数服务器：统计 accept 次数（连接数证据），
    /// 同一连接循环处理多个请求（HTTP/1.1 keep-alive）
    ///
    /// **并发 accept（2026-10-07 加固②）**：每连接独立线程处理；原串行
    /// 版本中第二条连接会滞留内核 backlog，直到第一条连接读超时（10s）
    /// 才被 accept，把客户端侧良性的一次性重连放大成「10s 停顿 + accept
    /// 计数 2」（`test_shared_pool_reuses_keep_alive` 偶发失败根因）。
    /// 并发版让 accept 计数只反映「客户端是否真的开了第二条连接」。
    fn spawn_counting_keep_alive_server(
        max_conns: usize,
    ) -> (
        std::net::SocketAddr,
        std::sync::Arc<std::sync::atomic::AtomicUsize>,
    ) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        let accepts = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let counter = std::sync::Arc::clone(&accepts);
        std::thread::spawn(move || {
            for stream in listener.incoming().take(max_conns) {
                let Ok(mut sock) = stream else { continue };
                counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                std::thread::spawn(move || {
                    let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                    // keep-alive：同一连接循环处理请求，直到客户端关闭
                    while let Some(req) = read_mock_http_request(&mut sock) {
                        let _body = if req.method == "HEAD" {
                            String::new()
                        } else {
                            "ok".to_string()
                        };
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                            _body.len(),
                            _body
                        );
                        if sock.write_all(resp.as_bytes()).is_err() {
                            break;
                        }
                    }
                });
            }
        });
        (addr, accepts)
    }

    // ── Cookie 持久化 + 共享 store 共享池（设计项 A + 脑裂修复，2026-09-26）
    //
    // 根因（`.tmp/engine_forensic_d/report_d.md` §2）：JS 桥池客户端此前
    // 仅内存 jar，冷启动即失 Set-Cookie 种下的 WAF 状态机 cookie，状态机
    // 跨进程断链（x81zws.com）；且四池与 FFI 主链路各持独立内存罐，主
    // 链路 403 重种 JS 侧不可见（脑裂，App 内确定性失败）。修复：池构建
    // 路径注入 CookiePersistence 后端 + 共享 CookieStore 实例（均
    // first-wins），构建/重建时合并预载 + 写回。以下用例触碰进程级全局
    // 状态（池槽位 + 持久化钩子 + 共享 store 钩子），统一持
    // POOL_TEST_LOCK 串行。

    /// 池用例串行锁（池槽位 + 持久化钩子为进程级共享）：串行化
    /// 「注册 → 请求 → 断言 → 重置」段，避免并行用例互相清掉对方的槽/行
    static POOL_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn lock_pool_test() -> std::sync::MutexGuard<'static, ()> {
        POOL_TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// 内存版 CookiePersistence 测试替身（模拟 `legado-ffi::http_state::DbCookiePersistence`
    /// 的 DB 写回，不涉真实数据库）
    ///
    /// `save` 与生产 DB 同语义：载荷是本次变更键（P1-1），按键并集合并、
    /// 同名 incoming 胜。
    #[derive(Default)]
    struct RecordingPersistence {
        rows: std::sync::Mutex<HashMap<String, String>>,
    }

    impl RecordingPersistence {
        /// 预置一条持久化行（域键 → cookie 串）
        fn seed(&self, domain: &str, cookie: &str) {
            self.rows
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .insert(domain.to_string(), cookie.to_string());
        }

        /// 读一条持久化行
        fn get(&self, domain: &str) -> Option<String> {
            self.rows
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .get(domain)
                .cloned()
        }

        /// 清空全部持久化行
        fn clear(&self) {
            self.rows.lock().unwrap_or_else(|p| p.into_inner()).clear();
        }
    }

    impl CookiePersistence for RecordingPersistence {
        fn load_all(&self) -> Vec<(String, String)> {
            self.rows
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .clone()
                .into_iter()
                .collect()
        }

        fn save(&self, tag: &str, cookie: &str) {
            let mut rows = self.rows.lock().unwrap_or_else(|p| p.into_inner());
            let merged = match rows.get(tag) {
                Some(existing) => CookieStore::merge_cookies_str(existing, cookie)
                    .unwrap_or_else(|| cookie.to_string()),
                None => cookie.to_string(),
            };
            rows.insert(tag.to_string(), merged);
        }
    }

    /// 进程级共享测试持久化实例：`set_client_cookie_persistence` 为
    /// first-wins，所有触碰池的用例必须共享同一实例（首注册胜者恒为该
    /// 共享实例，而非某用例的临时实例）
    static TEST_PERSISTENCE: OnceLock<Arc<RecordingPersistence>> = OnceLock::new();

    fn test_persistence() -> Arc<RecordingPersistence> {
        Arc::clone(TEST_PERSISTENCE.get_or_init(|| Arc::new(RecordingPersistence::default())))
    }

    /// 把共享测试实例注册进全局钩子（幂等；first-wins 返回值忽略）
    ///
    /// 传入的是 `test_persistence()` 克隆出的新 `Arc`（不独占 `OnceLock`
    /// 内实例的所有权），由参数位完成到 `Arc<dyn CookiePersistence>`
    /// 的 unsized 收敛。
    fn register_test_persistence() {
        let _ = set_client_cookie_persistence(test_persistence());
    }

    /// 写侧门控标记头（批 2）：客户端级用例显式模拟生产注入口
    ///
    /// 生产环境标记由主链路（fetch_page/search）或 JS 桥（按当前书源开关）
    /// 注入；本 helper 仅供直接驱动 `LegadoClient` 的池/冷启动/脑裂机制用例
    /// 显式开启写回。
    fn cookie_jar_marker_headers() -> Option<HashMap<String, String>> {
        let mut headers = HashMap::new();
        headers.insert(COOKIE_JAR_HEADER.to_string(), "1".to_string());
        Some(headers)
    }

    /// 测试用书源开关注册表（tag → enabledCookieJar）
    ///
    /// `set_source_cookie_jar_lookup` 为 first-wins 全局钩子：全 crate 测试
    /// 共享同一实例（仿 `TEST_PERSISTENCE`），各用例用唯一 tag 避免串扰。
    static TEST_SOURCE_GATES: OnceLock<std::sync::Mutex<std::collections::HashMap<String, bool>>> =
        OnceLock::new();

    fn test_source_gates() -> &'static std::sync::Mutex<std::collections::HashMap<String, bool>> {
        TEST_SOURCE_GATES.get_or_init(|| std::sync::Mutex::new(std::collections::HashMap::new()))
    }

    /// 注册测试用书源开关查询（幂等；first-wins 返回值忽略）
    fn register_test_source_cookie_jar_lookup() {
        let _ = set_source_cookie_jar_lookup(Arc::new(|tag: &str| {
            test_source_gates()
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .get(tag)
                .copied()
        }));
    }

    /// 进程级共享测试 store 实例（脑裂修复用例的共享罐；仿
    /// `TEST_PERSISTENCE`——first-wins 钩子下所有触碰池的用例必须
    /// 共享同一实例）
    static TEST_STORE: OnceLock<Arc<RwLock<CookieStore>>> = OnceLock::new();

    fn test_store() -> Arc<RwLock<CookieStore>> {
        Arc::clone(TEST_STORE.get_or_init(|| Arc::new(RwLock::new(CookieStore::new()))))
    }

    /// 把共享测试 store 注册进全局钩子（幂等；first-wins 返回值忽略）
    fn register_test_store() {
        let _ = set_client_cookie_store(test_store());
    }

    /// 最小 WAF 403 状态机 mock（设计项 A：模拟 x81zws 的 403+Set-Cookie
    /// 挑战；与 `spawn_cookie_echo_on` 同款 std `TcpListener` 模式）
    ///
    /// 行为：请求**不含** `p219_cold=WAF-VAL-7f3b` Cookie 时判为 WAF
    /// 挑战 → 403 + `Set-Cookie: p219_cold=WAF-VAL-7f3b; Path=/`（种下
    /// 状态机会话键，会话 cookie 无 Expires，照常被持久化）；含该
    /// Cookie 时判为状态机通过 → 200，并把 Cookie 请求头原样回显到
    /// `{"cookie":"<原值>"}`。
    fn spawn_waf_403_echo_server(max_conns: usize) -> std::net::SocketAddr {
        const WAF_COOKIE: &str = "p219_cold=WAF-VAL-7f3b";
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        std::thread::spawn(move || {
            for stream in listener.incoming().take(max_conns) {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                // GET 请求无 body：读到 \r\n\r\n 即请求头结束
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    if sock.read_exact(&mut byte).is_err() {
                        break;
                    }
                    head.push(byte[0]);
                    if head.len() > 65_536 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head);
                let cookie_value = head_str.lines().find_map(|line| {
                    let (name, value) = line.split_once(':')?;
                    name.trim()
                        .eq_ignore_ascii_case("cookie")
                        .then(|| value.trim().to_string())
                });
                let (status, set_cookie_line, body) = match cookie_value {
                    Some(v) if v.contains(WAF_COOKIE) => (
                        "200 OK",
                        String::new(),
                        format!(
                            r#"{{"cookie":{}}}"#,
                            serde_json::to_string(&v).expect("cookie value 序列化")
                        ),
                    ),
                    _ => (
                        "403 Forbidden",
                        format!("Set-Cookie: {WAF_COOKIE}; Path=/\r\n"),
                        r#"{"error":"waf"}"#.to_string(),
                    ),
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\n{set_cookie_line}Content-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = sock.write_all(resp.as_bytes());
            }
        });
        addr
    }

    /// 设计项 A 钩子 first-wins 语义：二次注册返回 false 且不覆盖首实例；
    /// reset 重建后装入的客户端仍指向首注册实例（共享 store 内容不丢，
    /// 脑裂修复：store 指针不变、客户端实例必变）
    #[test]
    fn test_set_client_cookie_persistence_first_wins() {
        let _lock = lock_pool_test();
        register_test_persistence();
        register_test_store();
        // 二次注册（临时实例）必须被忽略
        assert!(
            !set_client_cookie_persistence(Arc::new(RecordingPersistence::default())),
            "二次注册应返回 false（first-wins，不覆盖）"
        );
        // 先 reset 再取「首次构建」：排空前序用例在 store 注册前预填的
        // 池槽位（那些客户端走无共享 store 路径，store 指针与重建
        // 后的必然不等，flaky 根因）
        reset_shared_client_pools();
        // reset 重建：装入的客户端仍指向首注册实例
        let before = shared_client(true, false).expect("回环池（首次构建）");
        reset_shared_client_pools();
        let after = shared_client(true, false).expect("回环池（reset 后重建）");
        assert!(
            std::sync::Arc::ptr_eq(before.cookie_store(), after.cookie_store()),
            "reset 后池应复用同一 CookieStore（内容不丢，脑裂修复）"
        );
        assert_ne!(
            before.client_id(),
            after.client_id(),
            "reset 后池应重建新客户端实例"
        );
        let bound = after
            .cookie_persistence()
            .expect("注册持久化后，池客户端必须携带持久化后端");
        let shared: Arc<dyn CookiePersistence> = test_persistence();
        assert!(
            Arc::ptr_eq(bound, &shared),
            "客户端应指向首注册实例（未被二次注册覆盖）"
        );
    }

    /// 设计项 A 冷启动恢复：403+Set-Cookie 种下状态机 cookie → 写回持久化
    /// 后端 → reset 重建（冷启动模拟）→ 新客户端同域请求携带该 cookie
    /// 通过状态机（200）；P2-19 反例：不相关域（::1 自键 ≠ 127.0.0.1）
    /// 请求头绝不携带
    #[test]
    fn test_persistence_cold_start_same_domain_carried_foreign_never() {
        let _lock = lock_pool_test();
        let fake = test_persistence();
        register_test_persistence();
        fake.clear();
        reset_shared_client_pools();

        let addr = spawn_waf_403_echo_server(4);
        let url = format!("http://{addr}/waf");

        // ① 初始态（无 cookie）：WAF 挑战 403 + Set-Cookie 种状态机
        //（批 2 写侧门控：本用例直接驱动客户端机制，显式携带标记头模拟生产
        //  注入；无标记 = 不写回为现行不变式，由 net/fetcher 套件钉死）
        let client1 = shared_client(true, false).expect("回环池（首次构建）");
        let resp1 = block_on(async { client1.get(&url, cookie_jar_marker_headers()).await })
            .expect("首请求应成功（403 非错误）");
        assert_eq!(
            resp1.status, 403,
            "无状态机 cookie 时 WAF 应回 403 挑战: {}",
            resp1.status
        );

        // 写回证据：持久化后端必须持有该域 cookie 行（含会话 cookie）
        let row = fake
            .get("127.0.0.1")
            .expect("Set-Cookie 写回必须进持久化后端（会话 cookie 也持久化）");
        assert!(
            row.contains("p219_cold=WAF-VAL-7f3b"),
            "持久化行必须含 WAF 状态机键: {row}"
        );

        // ② 冷启动模拟：重置池 → 重建（新客户端 jar 从持久化后端预载）
        reset_shared_client_pools();
        let client2 = shared_client(true, false).expect("回环池（冷启动重建）");

        // 同域（127.0.0.1）请求必须携带重载的 cookie → 状态机通过 200
        let resp2 =
            block_on(async { client2.get(&url, None).await }).expect("第二请求（冷启动后）应成功");
        assert_eq!(
            resp2.status, 200,
            "冷启动重建后应携带重载 cookie 通过状态机（200）: {}",
            resp2.status
        );
        assert!(
            resp2.body.contains("p219_cold=WAF-VAL-7f3b"),
            "回显 Cookie 头必须含 WAF 状态机键（同域携带证据）: {}",
            resp2.body
        );

        // P2-19 反例（真实请求）：不相关域 ::1（IP 字面量自键 ≠ 127.0.0.1）
        // 请求头不携带该域 cookie
        let foreign_addr = spawn_ipv6_cookie_echo_server(1);
        let foreign_url = format!("http://{foreign_addr}/echo");
        let resp_foreign =
            block_on(async { client2.get(&foreign_url, None).await }).expect("不相关域请求应成功");
        let echoed: serde_json::Value =
            serde_json::from_str(&resp_foreign.body).expect("回显体 JSON");
        let foreign_cookie = echoed
            .get("cookie")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        assert!(
            !foreign_cookie.contains("p219_cold"),
            "不相关域（::1）请求头不携带 127.0.0.1 域 cookie（P2-19 不变式：\
             cookie 持久化与取用一律走 ETLD+1 归一域键，禁止整包跨域注入）: {foreign_cookie}"
        );

        // P2-19 反例（jar 层）：重建后客户端 jar 在不相关域不可见该 cookie
        let foreign_view = client2
            .cookie_store()
            .read()
            .unwrap_or_else(|p| p.into_inner())
            .get_cookie_string("http://[::1]:1/");
        assert!(
            !foreign_view.contains("p219_cold"),
            "重建 jar 的不相关域 cookie 应为空（IP 字面量自键 ::1 ≠ 127.0.0.1）: {foreign_view}"
        );

        // 收尾：清共享实例并重置池（不留残留给后续用例）
        fake.clear();
        reset_shared_client_pools();
    }

    /// 脑裂回归（x81zws 根因，2026-09-26）：两客户端（回环池 ≙ FFI 主
    /// 链路对回环请求的等价 / 不跟随重定向回环池 ≙ JS 桥 connectNR）
    /// 共享同一内存 CookieStore 后——
    ///
    /// 两池均取 `no_proxy` 直连回环池（P2-17 约定：127.0.0.1 等回环
    /// URL 必须绕过系统/环境变量代理；若走默认池，代理接管时 403
    /// 挑战可能来自代理而非 WAF mock，Set-Cookie 不下发，重种断言
    /// 失去归因性）。
    ///
    /// ① client1 请求吃 403 + Set-Cookie（重种落共享 store）→
    ///    **client2 的下一个请求头必须携带该 cookie**（200 过状态机；
    ///    修复前各池独立 jar，此场景必败——App 内搜索确定性失败的
    ///    复现）；
    /// ② `clear_cookie` 的 J 层清除（清共享 store 域）→ 403 重种 →
    ///    同轮另一客户端可见（上游同款闭环：清与重种同一 store）。
    ///
    /// 修复前红态：`build_pool_client_with(kind, p, None)` 各池独立建
    /// 罐，client1 的重种只进 client1 自身 jar + 持久化后端；已构建且
    /// 不 reset 的 client2 下一请求仍用旧 jar → WAF 状态机再挑战 403。
    /// 绿态：池复用同一 `Arc<RwLock<CookieStore>>`，重种同轮跨池可见。
    #[test]
    fn test_split_brain_shared_store_cross_pool_same_round() {
        let _lock = lock_pool_test();
        let fake = test_persistence();
        register_test_persistence();
        register_test_store();
        fake.clear();
        // 清共享 store 残留 WAF 键（防跨用例污染，保证以下断言可
        // 归因于本用例的 403 重种）
        test_store()
            .write()
            .unwrap_or_else(|p| p.into_inner())
            .remove_domain("127.0.0.1");
        reset_shared_client_pools();

        let addr = spawn_waf_403_echo_server(4);
        let url = format!("http://{addr}/waf");

        // 双客户端预建（模拟 App 内搜索主链路与 JS 桥同时存活），
        // 且必须同罐（脑裂修复前提）；均为 no_proxy 直连回环池
        // （P2-17：回环 URL 不经过系统/环境变量代理）
        let client1 =
            shared_client(true, false).expect("回环池（client1，FFI 主链路对回环请求的等价）");
        let client2 =
            shared_client(true, true).expect("不跟随重定向回环池（client2，JS 桥 connectNR 等价）");
        assert!(
            std::sync::Arc::ptr_eq(client1.cookie_store(), client2.cookie_store()),
            "两池必须共享同一 CookieStore（脑裂修复前提）"
        );

        // ① client1 首请求：无 WAF cookie → 403 挑战 + Set-Cookie 重种
        //（批 2 写侧门控：显式携带标记头模拟生产注入口，同冷启动用例）
        let resp1 = block_on(async { client1.get(&url, cookie_jar_marker_headers()).await })
            .expect("client1 首请求应成功（403 非错误）");
        assert_eq!(
            resp1.status, 403,
            "无状态机 cookie 时 WAF 应回 403 挑战: {}",
            resp1.status
        );
        // 重种证据：共享 store 域键已含 WAF 键（用真实 `url` 解析域键；
        // 勿写字面量模板——`assert!` 无参时不做字符串插值）
        {
            let shared = test_store();
            let store = shared.read().unwrap_or_else(|p| p.into_inner());
            assert!(
                store
                    .get_cookie_string(&url)
                    .contains("p219_cold=WAF-VAL-7f3b"),
                "403 Set-Cookie 重种必须落共享 store"
            );
        }

        // ② client2 下一请求（中间无池 reset，与预建同一实例）：
        // 请求头必须携带该 cookie → 200 过状态机（修复前必败场景）
        let resp2 = block_on(async { client2.get(&url, None).await })
            .expect("client2 请求应成功（同轮重种应过状态机）");
        assert_eq!(
            resp2.status, 200,
            "client1 403 重种后 client2 下一请求必须携带该 cookie（共享 store 同轮可见）: {}",
            resp2.status
        );
        assert!(
            resp2.body.contains("p219_cold=WAF-VAL-7f3b"),
            "client2 回显 Cookie 头必须含 WAF 状态机键: {}",
            resp2.body
        );

        // ③ clear_cookie 的 J 层清除（清共享 store 域）→ 403 重种 →
        //    同轮另一客户端可见（清与重种同一 store，上游同款闭环）
        test_store()
            .write()
            .unwrap_or_else(|p| p.into_inner())
            .remove_domain("127.0.0.1");
        // 批 2 写侧门控：清除后的 403 重种请求同样显式携带标记头
        let resp3 = block_on(async { client2.get(&url, cookie_jar_marker_headers()).await })
            .expect("清除后 client2 再挑战请求应成功");
        assert_eq!(
            resp3.status, 403,
            "J 层清除后下一请求应再被 WAF 挑战（重种闭环前提）: {}",
            resp3.status
        );
        let resp4 = block_on(async { client1.get(&url, None).await })
            .expect("同轮重种后 client1 请求应成功");
        assert_eq!(
            resp4.status, 200,
            "清除后 403 重种必须同轮对 client1 可见（清/重种同一共享 store）: {}",
            resp4.status
        );

        // 收尾：清共享实例并重置池（不留残留给后续用例）
        fake.clear();
        test_store()
            .write()
            .unwrap_or_else(|p| p.into_inner())
            .remove_domain("127.0.0.1");
        reset_shared_client_pools();
    }

    /// 批 2 门控用例服务器：记录每个请求头全文，响应 200 +
    /// `Set-Cookie: p219_jsgate=GATE-VAL; Path=/` + JSON 体
    ///
    /// POST/PUT 入口（表驱动用例）按 `Content-Length` 读尽请求体后再响应，
    /// 避免服务端未读 body 即关闭连接触发 RST 吞掉响应；HEAD 入口响应体为空。
    fn spawn_gate_recording_server(
        max_conns: usize,
    ) -> (std::net::SocketAddr, Arc<std::sync::Mutex<Vec<String>>>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        let seen = Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming().take(max_conns) {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    if sock.read_exact(&mut byte).is_err() {
                        break;
                    }
                    head.push(byte[0]);
                    if head.len() > 65_536 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head).into_owned();
                // POST/PUT 请求体读尽（GET/HEAD Content-Length 缺省 0）
                let content_length = head_str
                    .lines()
                    .find_map(|line| {
                        let (k, v) = line.split_once(':')?;
                        k.eq_ignore_ascii_case("content-length")
                            .then(|| v.trim().parse::<usize>().ok())
                            .flatten()
                    })
                    .unwrap_or(0);
                if content_length > 0 {
                    let mut body_buf = vec![0u8; content_length];
                    if sock.read_exact(&mut body_buf).is_err() {
                        continue;
                    }
                }
                let is_head = head_str
                    .lines()
                    .next()
                    .is_some_and(|l| l.to_ascii_uppercase().starts_with("HEAD "));
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(head_str);
                }
                let body = if is_head { "" } else { r#"{"ok":true}"# };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nSet-Cookie: p219_jsgate=GATE-VAL; Path=/\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = sock.write_all(resp.as_bytes());
            }
        });
        (addr, seen)
    }

    /// 批 2：JS 桥（`ajax` 路径）写侧门控开/关/未绑定三态
    ///
    /// - 开（tag 对应源 `enabledCookieJar=true`）→ 响应 `Set-Cookie` 落库，
    ///   且标记头发送前剥离（服务器收到的请求头不含 `CookieJar`）；
    /// - 关（false）→ 不落库；
    /// - 未绑定 tag → 查不到 → 不落库。
    #[test]
    fn test_ajax_cookie_jar_gate_by_current_source() {
        use crate::host_api::current_source;

        let _lock = lock_pool_test();
        register_test_persistence();
        register_test_source_cookie_jar_lookup();
        let fake = test_persistence();
        fake.clear();
        reset_shared_client_pools();

        const TAG_ON: &str = "https://jsgate-on.example.com/";
        const TAG_OFF: &str = "https://jsgate-off.example.com/";
        {
            let mut gates = test_source_gates()
                .lock()
                .unwrap_or_else(|p| p.into_inner());
            gates.insert(TAG_ON.to_string(), true);
            gates.insert(TAG_OFF.to_string(), false);
        }

        // ① 开：响应 Set-Cookie 落库 + 标记头剥离
        let (addr_on, seen_on) = spawn_gate_recording_server(2);
        current_source::with_current_source_tag(TAG_ON, || {
            ajax(&format!(r#"{{"url":"http://{addr_on}/echo"}}"#)).expect("开态 ajax 应成功")
        });
        let saved_on = fake.get("127.0.0.1").unwrap_or_default();
        assert!(
            saved_on.contains("p219_jsgate=GATE-VAL"),
            "开态（书源 enabledCookieJar=true）ajax 响应 Set-Cookie 必须落库: {saved_on:?}"
        );
        let head_on = seen_on
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .join("\n")
            .to_ascii_lowercase();
        assert!(
            !head_on.contains("cookiejar:"),
            "内部标记头必须发送前剥离（不得出网）: {head_on}"
        );

        // ② 关：tag → false → 不落库
        fake.clear();
        let (addr_off, _seen_off) = spawn_gate_recording_server(2);
        current_source::with_current_source_tag(TAG_OFF, || {
            ajax(&format!(r#"{{"url":"http://{addr_off}/echo"}}"#)).expect("关态 ajax 应成功")
        });
        assert_eq!(
            fake.get("127.0.0.1"),
            None,
            "关态（enabledCookieJar=false）ajax 响应 Set-Cookie 不得落库"
        );

        // ③ 未绑定 tag（None）→ 不落库
        fake.clear();
        let (addr_unbound, _seen_unbound) = spawn_gate_recording_server(2);
        current_source::clear_current_source_tag();
        ajax(&format!(r#"{{"url":"http://{addr_unbound}/echo"}}"#)).expect("未绑定 ajax 应成功");
        assert_eq!(
            fake.get("127.0.0.1"),
            None,
            "未绑定书源 ajax 响应 Set-Cookie 不得落库（未注册/查不到按关）"
        );

        // 收尾：清共享实例并重置池（不留残留给后续用例）
        fake.clear();
        reset_shared_client_pools();
    }

    /// 批 2 收尾：JS 桥其余 9 个网络入口的表驱动写侧门控三态用例
    ///
    /// 入口：`http_get` / `http_post` / `http_head` / `ajax_request_body` /
    /// `ajax_all` / `connect_full` / `connect_no_redirect` / `head_full` /
    /// `post_full`（`ajax` 标准 JSON 路径已有深度用例；其 "url,{json}" 分支
    /// 由本表的 `ajax_request_body` 直调覆盖）。每个入口断言三态：
    /// - 开（tag → enabledCookieJar=true）→ 响应 Set-Cookie 落库，
    ///   且内部标记头 wire 上不存在（发送前剥离）；
    /// - 关（false）→ 不落库；
    /// - 未绑定 tag → 不落库。
    ///
    /// 本用例只钉「接线存在性 + 门控行为」，不做入口各自的深度行为断言。
    #[test]
    fn test_js_network_entrypoints_cookie_jar_gate_three_states_table() {
        use crate::host_api::current_source;

        let _lock = lock_pool_test();
        register_test_persistence();
        register_test_source_cookie_jar_lookup();
        let fake = test_persistence();

        const TAG_ON: &str = "https://jsgate-table-on.example.com/";
        const TAG_OFF: &str = "https://jsgate-table-off.example.com/";
        {
            let mut gates = test_source_gates()
                .lock()
                .unwrap_or_else(|p| p.into_inner());
            gates.insert(TAG_ON.to_string(), true);
            gates.insert(TAG_OFF.to_string(), false);
        }

        /// 入口调用表：名称 +（url → Result）；闭包内只做一行调用，
        /// 钉各入口到 `apply_source_cookie_jar_gate` 的接线存在性。
        type EntryCall = fn(&str) -> Result<String, String>;
        let entries: &[(&str, EntryCall)] = &[
            ("http_get", |url| http_get(url, None)),
            ("http_post", |url| http_post(url, "a=1", None)),
            ("http_head", |url| http_head(url)),
            ("ajax_request_body", |url| {
                ajax_request_body(&HttpOptions {
                    url: url.to_string(),
                    ..Default::default()
                })
            }),
            ("ajax_all", |url| {
                ajax_all(&serde_json::json!([url]).to_string())
            }),
            ("connect_full", |url| {
                connect_full(url, Some("GET"), None, None, Some(10_000))
            }),
            ("connect_no_redirect", |url| {
                connect_no_redirect(url, Some("GET"), None, None, None)
            }),
            ("head_full", |url| head_full(url, None)),
            ("post_full", |url| post_full(url, "a=1", None)),
        ];

        for (name, call) in entries {
            // ① 开（enabledCookieJar=true）：Set-Cookie 落库 + 标记不出网
            fake.clear();
            reset_shared_client_pools();
            let (addr_on, seen_on) = spawn_gate_recording_server(2);
            let url_on = format!("http://{addr_on}/echo");
            current_source::with_current_source_tag(TAG_ON, || {
                call(&url_on).unwrap_or_else(|e| panic!("{name} 开态调用失败: {e}"));
            });
            assert!(
                fake.get("127.0.0.1")
                    .unwrap_or_default()
                    .contains("p219_jsgate=GATE-VAL"),
                "{name} 开态（enabledCookieJar=true）响应 Set-Cookie 必须落库"
            );
            let head_on = seen_on
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .join("\n")
                .to_ascii_lowercase();
            assert!(
                !head_on.contains("cookiejar:"),
                "{name} 内部标记头必须发送前剥离（不得出网）: {head_on}"
            );

            // ② 关（false）：不落库
            fake.clear();
            reset_shared_client_pools();
            let (addr_off, _seen_off) = spawn_gate_recording_server(2);
            let url_off = format!("http://{addr_off}/echo");
            current_source::with_current_source_tag(TAG_OFF, || {
                call(&url_off).unwrap_or_else(|e| panic!("{name} 关态调用失败: {e}"));
            });
            assert_eq!(
                fake.get("127.0.0.1"),
                None,
                "{name} 关态（enabledCookieJar=false）响应 Set-Cookie 不得落库"
            );

            // ③ 未绑定 tag：不落库
            fake.clear();
            reset_shared_client_pools();
            let (addr_unbound, _seen_unbound) = spawn_gate_recording_server(2);
            let url_unbound = format!("http://{addr_unbound}/echo");
            current_source::clear_current_source_tag();
            call(&url_unbound).unwrap_or_else(|e| panic!("{name} 未绑定态调用失败: {e}"));
            assert_eq!(
                fake.get("127.0.0.1"),
                None,
                "{name} 未绑定书源响应 Set-Cookie 不得落库（查不到按关）"
            );
        }

        // 收尾：清共享实例并重置池（不留残留给后续用例）
        fake.clear();
        reset_shared_client_pools();
    }

    /// 未注册路径回归：不触碰全局钩子时，显式 `None` 构建（无共享
    /// store、无持久化后端）等价改造前 `LegadoClient::new`（jar 为空）；
    /// 注册路径则预载后端行
    #[test]
    fn test_pool_build_without_persistence_is_plain_new() {
        let client =
            build_pool_client_with(PoolKind::Default, None, None).expect("未注册路径构建应成功");
        assert!(
            client.cookie_persistence().is_none(),
            "未注册路径不得携带持久化后端（等价改造前 LegadoClient::new）"
        );
        let store = client
            .cookie_store()
            .read()
            .unwrap_or_else(|p| p.into_inner());
        assert_eq!(
            store.get_cookie_string("http://127.0.0.1:1/"),
            "",
            "未注册路径 jar 应为空"
        );
        drop(store);

        let fake = RecordingPersistence::default();
        fake.seed("127.0.0.1", "legacy_check=OK-1");
        let persistence: Arc<dyn CookiePersistence> = Arc::new(fake);
        let client2 = build_pool_client_with(PoolKind::Loopback, Some(persistence.clone()), None)
            .expect("注册路径构建应成功");
        assert!(
            client2.cookie_persistence().is_some(),
            "注册路径必须携带持久化后端"
        );
        let store = client2
            .cookie_store()
            .read()
            .unwrap_or_else(|p| p.into_inner());
        assert!(
            store
                .get_cookie_string("http://127.0.0.1:1/")
                .contains("legacy_check=OK-1"),
            "注册路径构建必须预载持久化 cookie 进 jar"
        );

        // 共享 store 路径：复用既有 store 实例（指针一致）+ 持久化后端
        // 合并预载（空 store 全量预载；已含域内存值同名冲突时胜出）
        let shared = Arc::new(RwLock::new(CookieStore::new()));
        let client3 = build_pool_client_with(
            PoolKind::Loopback,
            Some(persistence.clone()),
            Some(shared.clone()),
        )
        .expect("共享 store 路径构建应成功");
        assert!(
            std::sync::Arc::ptr_eq(client3.cookie_store(), &shared),
            "共享 store 路径必须复用传入的 store 实例（脑裂修复）"
        );
        let store = client3
            .cookie_store()
            .read()
            .unwrap_or_else(|p| p.into_inner());
        assert!(
            store
                .get_cookie_string("http://127.0.0.1:1/")
                .contains("legacy_check=OK-1"),
            "共享 store 路径构建必须预载持久化 cookie 进复用 jar"
        );
        // 内存值同名冲突时胜出：jar 已有值不得被后端旧值覆盖
        drop(store);
        client3
            .cookie_store()
            .write()
            .unwrap_or_else(|p| p.into_inner())
            .set_cookies_from_string("127.0.0.1", "legacy_check=MEM-WINS");
        let client4 = build_pool_client_with(
            PoolKind::Loopback,
            Some(persistence.clone()),
            Some(shared.clone()),
        )
        .expect("共享 store 路径构建应成功");
        let store = client4
            .cookie_store()
            .read()
            .unwrap_or_else(|p| p.into_inner());
        assert!(
            store
                .get_cookie_string("http://127.0.0.1:1/")
                .contains("legacy_check=MEM-WINS"),
            "合并预载同名键内存值必须胜出（不丢在途状态）"
        );
    }

    /// 测试 connect_full 不支持的 HTTP 方法
    #[test]
    fn test_connect_full_unsupported_method() {
        let result = connect_full("https://httpbin.org/get", Some("PATCH"), None, None, None);
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("unsupported method"));
    }

    /// 测试 connect_full GET 请求（返回完整响应 JSON，本地回环 mock：`/get` 回显）
    #[test]
    fn test_connect_full_get() {
        let addr = spawn_httpbin_mock(4);
        let resp_json = connect_full(
            &format!("http://{addr}/get"),
            Some("GET"),
            None,
            None,
            Some(10000),
        )
        .expect("connect_full GET 到本地回环 mock 应成功");
        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("响应应可解析");
        assert_eq!(
            resp.status_code, 200,
            "mock 服务器应返回 200: {}",
            resp.body
        );
        assert!(!resp.body.is_empty(), "GET 响应体不应为空");
        assert!(
            is_valid_response(&resp.body),
            "响应应为 JSON 对象: {}",
            resp.body
        );
    }

    /// 测试 head_full 返回完整响应 JSON（本地回环 mock：HEAD `/get`）
    #[test]
    fn test_head_full() {
        let addr = spawn_httpbin_mock(4);
        let resp_json = head_full(&format!("http://{addr}/get"), None)
            .expect("head_full 到本地回环 mock 应成功");
        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("响应应可解析");
        assert_eq!(
            resp.status_code, 200,
            "HEAD 请求应得到 200 状态码（mock 服务器行为）"
        );
    }

    /// 测试 post_full 返回完整响应 JSON
    ///
    /// 目标必须是 httpbin `/post`（POST `/get` 返回 405，200 守卫恒不成立，
    /// 断言空转——P2-19 审查发现）；本地 mock 同样只对 `/post` 回显。
    #[test]
    fn test_post_full() {
        let addr = spawn_httpbin_mock(4);
        let resp_json = post_full(
            &format!("http://{addr}/post"),
            r#"{"key":"value"}"#,
            Some(r#"{"Content-Type":"application/json"}"#),
        )
        .expect("post_full 到本地回环 mock 应成功");
        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("响应应可解析");
        assert_eq!(
            resp.status_code, 200,
            "mock 服务器应返回 200: {}",
            resp.body
        );
        // mock /post 回显请求 JSON（`data`/`json` 字段），`key` 必须出现
        assert!(
            resp.body.contains("key"),
            "回显体应含请求字段 key: {}",
            resp.body
        );
    }

    /// 最小本地回环 Cookie 回显服务器（P2-19 泄漏复现的确定性替身）
    ///
    /// 行为：把收到的 `Cookie` **请求头**原样回显到 200 响应体的
    /// `{"cookie":"<原值>"}`；请求不带 Cookie 头时回显 `{"cookie":null}`。
    ///
    /// 与 P2-17 的 `spawn_search_loopback_server` 同款 std `TcpListener` 模式
    /// （legado-js 的 quickjs tokio feature 无 net）；回环流量经 `no_proxy`
    /// 豁免系统/环境变量代理（见回环共享池 `PoolKind::Loopback` /
    /// connectNR 约定）。
    fn spawn_cookie_echo_server(max_conns: usize) -> std::net::SocketAddr {
        spawn_cookie_echo_on("127.0.0.1:0", max_conns)
    }

    /// IPv6 回环 `[::1]` 版 Cookie 回显服务器（设计项 A 的 P2-19 反例
    /// 用：`::1` 的 IP 字面量自键 ≠ `127.0.0.1`，为真正的不相关域）
    fn spawn_ipv6_cookie_echo_server(max_conns: usize) -> std::net::SocketAddr {
        spawn_cookie_echo_on("[::1]:0", max_conns)
    }

    /// 回显服务器通用实现（绑定地址参数化：`127.0.0.1:0` / `[::1]:0`）
    fn spawn_cookie_echo_on(bind_addr: &str, max_conns: usize) -> std::net::SocketAddr {
        let listener = std::net::TcpListener::bind(bind_addr)
            .unwrap_or_else(|_| panic!("bind {bind_addr} 失败"));
        let addr = listener.local_addr().expect("local_addr");
        std::thread::spawn(move || {
            for stream in listener.incoming().take(max_conns) {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                // GET 请求无 body：读到 \r\n\r\n 即请求头结束
                let mut head: Vec<u8> = Vec::new();
                let mut byte = [0u8; 1];
                while !head.ends_with(b"\r\n\r\n") {
                    if sock.read_exact(&mut byte).is_err() {
                        break;
                    }
                    head.push(byte[0]);
                    if head.len() > 65_536 {
                        break;
                    }
                }
                let head_str = String::from_utf8_lossy(&head);
                // 头名忽略大小写匹配，但**保留 Cookie 值原样**（回显必须逐字节忠实，
                // 否则断言会因大小写失真误判）
                let cookie_value = head_str.lines().find_map(|line| {
                    let (name, value) = line.split_once(':')?;
                    name.trim()
                        .eq_ignore_ascii_case("cookie")
                        .then(|| value.trim().to_string())
                });
                let body = match cookie_value {
                    Some(value) => format!(
                        r#"{{"cookie":{}}}"#,
                        serde_json::to_string(&value).expect("cookie value 序列化")
                    ),
                    None => r#"{"cookie":null}"#.to_string(),
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = sock.write_all(resp.as_bytes());
            }
        });
        addr
    }

    /// 回环回显用例共享的串行锁（跨测试模块——回环域名键 `127.0.0.1` 同时被
    /// source_engine.rs 等模块的回环用例共用）：cookie 全局存储为进程级共享，
    /// 锁串行化「写 → 请求 → 断言 → 清理」段，避免并行用例互相清掉对方的键
    ///（中毒恢复语义同 `legado-ffi::test_support::GLOBAL_STORE_TEST_LOCK`）。
    fn lock_cookie_echo_test() -> std::sync::MutexGuard<'static, ()> {
        crate::host_api::cookie_store::lock_cookie_store_test()
    }

    /// P2-19「跨源不泄漏」用例**改写为上游语义**（2026-09-23 用户裁决：同步上游
    /// 「cookie 属于域名，不属于书源」）：
    /// - 同域共享：向回环域（IP 字面量自键 `127.0.0.1`）写一次 cookie，
    ///   在**不同书源上下文**（TAG_A / TAG_B）发同一回环请求，均必须携带——
    ///   cookie 取用口径是「请求 URL 属域」，与书源 tag 无关（原「tag 维度」
    ///   语义已废）；
    /// - P2-19 不变式保留：异域（`f.book.com.cn`）写入的 cookie **绝不携带**
    ///   进回环请求。
    ///
    /// 原用例断言「源 B 的 cookie 不得出现在源 A 的请求头」；新口径下源 A/B 的
    /// book.com.cn 域 cookie 本就不属回环域，故改写为「异域不携带」+「同域共享」。
    #[test]
    fn test_p219_ajax_cookie_same_domain_shared_foreign_never_carried() {
        use crate::host_api::{cookie_store, current_source};

        const TAG_A: &str = "https://www.a.book.com.cn/";
        const TAG_B: &str = "https://www.b.book.com.cn/";
        const FOREIGN_URL: &str = "https://www.f.book.com.cn/";
        const FOREIGN_KEY: &str = "f.book.com.cn"; // com.cn 多段 TLD → 末三段

        let addr = spawn_cookie_echo_server(4);
        let loopback_key = format!("http://{addr}/"); // 归一后域名键 = "127.0.0.1"
        let _lock = lock_cookie_echo_test();
        cookie_store::clear_cookies(&loopback_key);
        cookie_store::clear_cookies(FOREIGN_URL);
        cookie_store::clear_cookies(FOREIGN_KEY);
        cookie_store::set_cookie(&loopback_key, "p219_sync", "SYNC-VAL-1f8a");
        // 异域 cookie：绝不泄漏进回环请求（P2-19 不变式）
        cookie_store::set_cookie(FOREIGN_URL, "p219_foreign", "F-VAL-6c2e");

        // 书源 A 上下文
        let resp_a = current_source::with_current_source_tag(TAG_A, || {
            ajax(&format!(r#"{{"url":"http://{addr}/echo"}}"#))
                .expect("ajax to loopback cookie-echo server (tag A)")
        });
        // 书源 B 上下文：同一请求 URL → 同域 cookie 跨书源共享
        let resp_b = current_source::with_current_source_tag(TAG_B, || {
            ajax(&format!(r#"{{"url":"http://{addr}/echo"}}"#))
                .expect("ajax to loopback cookie-echo server (tag B)")
        });

        cookie_store::clear_cookies(&loopback_key);
        cookie_store::clear_cookies(FOREIGN_URL);
        cookie_store::clear_cookies(FOREIGN_KEY);
        drop(_lock);

        for (ctx, resp_json) in [("A", resp_a), ("B", resp_b)] {
            let resp: HttpResponse = serde_json::from_str(&resp_json).expect("ajax 响应 JSON");
            assert_eq!(resp.status_code, 200, "回显服务器应返回 200: {}", resp.body);
            let echoed: serde_json::Value = serde_json::from_str(&resp.body).expect("回显体 JSON");
            let cookie_str = echoed
                .get("cookie")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            assert!(
                cookie_str.contains("p219_sync=SYNC-VAL-1f8a"),
                "同域（回环）cookie 必须跨书源共享（上游语义：cookie 属于域名），\
                 书源 {ctx} 上下文实际 Cookie 为: {cookie_str}"
            );
            assert!(
                !cookie_str.contains("p219_foreign"),
                "异域 cookie 绝不携带（P2-19 不变式），书源 {ctx} 上下文实际 Cookie 为: {cookie_str}"
            );
        }
    }

    /// P2-19「未归属不携带」用例**改写为上游语义**（2026-09-23 用户裁决：同步上游，
    /// 本批取消 P2-19 的「未归属不携带」收紧）：未归属上下文（字典规则/自动任务
    /// 等无书源绑定的 JS 执行路径）向某域发请求时，**仍必须携带该域 cookie**——
    /// 上游 `CookieManager.loadRequest` 按**请求 URL** 取 cookie，与书源上下文无关。
    /// 异域（x/y.book.com.cn）cookie 依旧绝不携带（P2-19 不变式保留）。
    #[test]
    fn test_p219_ajax_cookie_unowned_carries_request_domain_cookie() {
        use crate::host_api::{cookie_store, current_source};

        const TAG_X: &str = "https://www.x.book.com.cn/";
        const TAG_Y: &str = "https://www.y.book.com.cn/";
        const DK_X: &str = "x.book.com.cn"; // com.cn 多段 TLD → 末三段
        const DK_Y: &str = "y.book.com.cn";

        let addr = spawn_cookie_echo_server(2);
        let loopback_key = format!("http://{addr}/"); // 归一后域名键 = "127.0.0.1"
        let _lock = lock_cookie_echo_test();
        cookie_store::clear_cookies(&loopback_key);
        cookie_store::clear_cookies(TAG_X);
        cookie_store::clear_cookies(TAG_Y);
        cookie_store::clear_cookies(DK_X);
        cookie_store::clear_cookies(DK_Y);
        cookie_store::set_cookie(&loopback_key, "p219_unowned", "UN-VAL-3d9e");
        // 异域 cookie：未归属请求异域时依旧绝不携带
        cookie_store::set_cookie(TAG_X, "p219_tokenX", "X-VAL-5e2b");
        cookie_store::set_cookie(TAG_Y, "p219_tokenY", "Y-VAL-c44a");

        current_source::clear_current_source_tag(); // 确保未归属
        let resp_json = ajax(&format!(r#"{{"url":"http://{addr}/echo"}}"#))
            .expect("ajax to loopback cookie-echo server");

        cookie_store::clear_cookies(&loopback_key);
        cookie_store::clear_cookies(TAG_X);
        cookie_store::clear_cookies(TAG_Y);
        cookie_store::clear_cookies(DK_X);
        cookie_store::clear_cookies(DK_Y);
        drop(_lock);

        let resp: HttpResponse = serde_json::from_str(&resp_json).expect("ajax 响应 JSON");
        assert_eq!(resp.status_code, 200, "回显服务器应返回 200: {}", resp.body);
        let echoed: serde_json::Value = serde_json::from_str(&resp.body).expect("回显体 JSON");
        let cookie_str = echoed
            .get("cookie")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        assert!(
            cookie_str.contains("p219_unowned=UN-VAL-3d9e"),
            "未归属上下文请求回环域时必须携带该域 cookie（上游语义，本批取消收紧），实际: {cookie_str}"
        );
        assert!(
            !cookie_str.contains("p219_tokenX") && !cookie_str.contains("p219_tokenY"),
            "异域 cookie 绝不携带（P2-19 不变式），实际: {cookie_str}"
        );
    }

    /// `merge_global_cookie` 单元口径（上游同步改写）：Cookie 头按**请求 URL** 的
    /// 属域取（不再按当前书源 tag）——请求 URL 属域写过的 cookie 必须携带，
    /// 不相关域名的 cookie 绝不注入（P2-19 不变式）。不走真实网络，确定性快。
    #[test]
    fn test_merge_global_cookie_keyed_by_request_url() {
        use crate::host_api::{cookie_store, current_source};

        let _lock = cookie_store::lock_cookie_store_test();

        // book.com.cn（com.cn 多段 TLD → 末三段）与 other-site.com（.com 末两段）
        const REQ_URL: &str = "https://unit-a.book.com.cn/page";
        const OTHER_URL: &str = "https://unit-b.other-site.com/page";
        const DK_A: &str = "book.com.cn";
        const DK_B: &str = "other-site.com";

        cookie_store::clear_cookies(REQ_URL);
        cookie_store::clear_cookies(OTHER_URL);
        cookie_store::clear_cookies(DK_A);
        cookie_store::clear_cookies(DK_B);
        cookie_store::set_cookie(REQ_URL, "p219_uA", "uA-val");
        cookie_store::set_cookie(OTHER_URL, "p219_uB", "uB-val");

        current_source::clear_current_source_tag();
        let headers_a = merge_global_cookie(HashMap::new(), REQ_URL);
        let headers_b = merge_global_cookie(HashMap::new(), OTHER_URL);

        cookie_store::clear_cookies(REQ_URL);
        cookie_store::clear_cookies(OTHER_URL);
        cookie_store::clear_cookies(DK_A);
        cookie_store::clear_cookies(DK_B);

        let cookie_a = headers_a.get("Cookie").cloned().unwrap_or_default();
        assert!(
            cookie_a.contains("p219_uA=uA-val"),
            "请求 URL 属域写过的 cookie 必须携带: {cookie_a}"
        );
        assert!(
            !cookie_a.contains("p219_uB"),
            "不相关域名的 cookie 绝不携带（P2-19 不变式）: {cookie_a}"
        );
        let cookie_b = headers_b.get("Cookie").cloned().unwrap_or_default();
        assert!(
            cookie_b.contains("p219_uB=uB-val"),
            "请求 URL 属域写过的 cookie 必须携带: {cookie_b}"
        );
        assert!(
            !cookie_b.contains("p219_uA"),
            "不相关域名的 cookie 绝不携带（P2-19 不变式）: {cookie_b}"
        );
    }

    /// 未归属上下文单元口径（上游同步改写）：Cookie 头按**请求 URL** 属域取——
    /// 请求 URL 属域未写过 cookie 时不注入 Cookie 头（异域已写入的 cookie
    /// 绝不注入，P2-19 不变式）。用例域为独有域名，避免与并行用例共享键。
    #[test]
    fn test_merge_global_cookie_unowned_no_cookie_for_unwritten_domain() {
        use crate::host_api::{cookie_store, current_source};

        let _lock = cookie_store::lock_cookie_store_test();

        // 独有域名（本用例专用，不与其它并行用例共享键）
        const WRITE_URL: &str = "https://unitz.unitzeta.com/"; // → 域名键 unitzeta.com
        const REQ_URL: &str = "https://unitq.uniteta.com/x"; // → 域名键 uniteta.com
        const DK_WRITE: &str = "unitzeta.com";
        const DK_REQ: &str = "uniteta.com";

        cookie_store::clear_cookies(WRITE_URL);
        cookie_store::clear_cookies(DK_WRITE);
        cookie_store::clear_cookies(DK_REQ);
        cookie_store::set_cookie(WRITE_URL, "p219_uZ", "uZ-val");

        current_source::clear_current_source_tag(); // 确保未归属
        let headers = merge_global_cookie(HashMap::new(), REQ_URL);
        cookie_store::clear_cookies(WRITE_URL);
        cookie_store::clear_cookies(DK_WRITE);
        cookie_store::clear_cookies(DK_REQ);

        assert!(
            !headers.contains_key("Cookie"),
            "请求 URL 属域未写过 cookie 时不得注入 Cookie 头（异域 cookie 绝不注入）: {:?}",
            headers.get("Cookie")
        );
    }

    // ─── JS 宿主 HTTP 对齐 AnalyzeUrl 语义回归（批2b） ───

    /// 原始字节 HTTP 响应夹具
    struct RawHttpReply {
        status_line: &'static str,
        headers: Vec<(String, String)>,
        body: Vec<u8>,
    }

    /// 通用回环原始 HTTP 服务：`handler(请求, 连接序号) -> 原始响应`
    fn spawn_raw_http_server<F>(max_conns: usize, handler: F) -> std::net::SocketAddr
    where
        F: Fn(&MockRequest, usize) -> RawHttpReply + Send + Sync + 'static,
    {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
        let addr = listener.local_addr().expect("local_addr");
        let handler = Arc::new(handler);
        std::thread::spawn(move || {
            for (idx, stream) in listener.incoming().take(max_conns).enumerate() {
                let Ok(mut sock) = stream else { continue };
                let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
                let Some(req) = read_mock_http_request(&mut sock) else {
                    continue;
                };
                let reply = handler(&req, idx);
                let mut resp = format!("HTTP/1.1 {}\r\n", reply.status_line);
                for (k, v) in &reply.headers {
                    resp.push_str(&format!("{k}: {v}\r\n"));
                }
                resp.push_str(&format!(
                    "Content-Length: {}\r\nConnection: close\r\n\r\n",
                    reply.body.len()
                ));
                let _ = sock.write_all(resp.as_bytes());
                let _ = sock.write_all(&reply.body);
                let _ = sock.flush();
            }
        });
        addr
    }

    /// 四级解码：显式 charset → Content-Type → HTML meta（含 http-equiv）→
    /// 探测回退（BOM/UTF-8/GB18030）；显式最高优先不被头/meta 覆盖。
    #[test]
    fn test_decode_web_response_four_levels() {
        // 第三级：HTML meta charset（无 header charset）
        let html = "<html><head><meta charset=\"gbk\"></head><body>中文测试</body></html>";
        let (gbk_meta, _, _) = encoding_rs::GBK.encode(html);
        assert_eq!(
            decode_web_response(&gbk_meta, &HashMap::new(), None),
            html,
            "meta charset=gbk 页面应正确解码"
        );

        // http-equiv 形态
        let html_equiv = "<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=gbk\"></head><body>兼容声明</body></html>";
        let (gbk_equiv, _, _) = encoding_rs::GBK.encode(html_equiv);
        assert_eq!(
            decode_web_response(&gbk_equiv, &HashMap::new(), None),
            html_equiv,
            "http-equiv content-type charset 应正确解码"
        );

        // 第二级：Content-Type charset
        let mut headers = HashMap::new();
        headers.insert(
            "Content-Type".to_string(),
            "text/html; charset=gbk".to_string(),
        );
        let (gbk_plain, _, _) = encoding_rs::GBK.encode("中文测试");
        assert_eq!(
            decode_web_response(&gbk_plain, &headers, None),
            "中文测试",
            "Content-Type charset=gbk 应正确解码"
        );

        // 第一级：显式 charset 最高优先（覆盖 header/meta）
        let utf8_decoded = encoding_rs::UTF_8.decode(&gbk_plain).0.into_owned();
        assert_eq!(
            decode_web_response(&gbk_plain, &headers, Some("utf-8")),
            utf8_decoded,
            "显式 charset 必须最高优先（不得被 header/meta 覆盖）"
        );

        // 第四级：无任何声明时回退（GBK 字节经 GB18030 无损还原）
        assert_eq!(
            decode_web_response(&gbk_plain, &HashMap::new(), None),
            "中文测试",
            "无声明 GBK 页应由回退解码还原"
        );

        // BOM 去 BOM
        let mut bom = vec![0xEF, 0xBB, 0xBF];
        bom.extend_from_slice("带BOM".as_bytes());
        assert_eq!(
            decode_web_response(&bom, &HashMap::new(), None),
            "带BOM",
            "UTF-8 BOM 应去除后解码"
        );
    }

    /// charset 语义：`url,{"charset":"gbk"}` 对无 header charset 的 GBK 页
    /// 正确解码（改前忽略选项 → 乱码）
    #[test]
    fn test_ajax_url_option_charset_gbk_without_header_charset() {
        let text = "中文测试-显式charset";
        let (bytes, _, _) = encoding_rs::GBK.encode(text);
        let body = bytes.into_owned();
        let addr = spawn_raw_http_server(4, move |_req, _idx| RawHttpReply {
            status_line: "200 OK",
            headers: vec![("Content-Type".to_string(), "text/html".to_string())],
            body: body.clone(),
        });
        let out = ajax(&format!("http://{addr}/gbk,{{\"charset\":\"gbk\"}}"))
            .expect("ajax charset 选项请求应成功");
        assert_eq!(out, text, "显式 charset=gbk 应正确还原中文");
    }

    /// meta 探测语义：无 header charset、仅 `<meta charset="gbk">` 的页面经
    /// `java.ajax` 正确解码（对齐原版 `ResponseBody.text` → `EncodingDetect`）
    #[test]
    fn test_ajax_gbk_meta_charset_detected_without_header_charset() {
        let html =
            "<html><head><meta charset=\"gbk\"></head><body>目录章节：中文测试</body></html>";
        let (bytes, _, _) = encoding_rs::GBK.encode(html);
        let body = bytes.into_owned();
        let addr = spawn_raw_http_server(2, move |_req, _idx| RawHttpReply {
            status_line: "200 OK",
            headers: vec![("Content-Type".to_string(), "text/html".to_string())],
            body: body.clone(),
        });
        let out = ajax(&format!("http://{addr}/meta")).expect("meta 探测请求应成功");
        assert_eq!(out, html, "meta charset=gbk 页面应正确解码");
    }

    /// `type:"hex"` 语义：响应体为原始字节的 hex 编码（不做文本解码）
    #[test]
    fn test_ajax_url_option_type_hex_returns_raw_bytes_hex() {
        let payload = vec![0x00u8, 0x01, 0xfe, 0xff];
        let addr = spawn_raw_http_server(2, move |_req, _idx| RawHttpReply {
            status_line: "200 OK",
            headers: vec![(
                "Content-Type".to_string(),
                "application/octet-stream".to_string(),
            )],
            body: payload.clone(),
        });
        let out =
            ajax(&format!("http://{addr}/bin,{{\"type\":\"hex\"}}")).expect("type=hex 请求应成功");
        assert_eq!(out, "0001feff", "type=hex 应返回原始字节的小写 hex");
    }

    /// retry 语义：响应非 2xx/3xx 时按 `retry` 重发（总尝试 = retry + 1）
    #[test]
    fn test_ajax_url_option_retry_counts_attempts() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = Arc::clone(&hits);
        let addr = spawn_raw_http_server(4, move |_req, idx| {
            hits_srv.fetch_add(1, Ordering::SeqCst);
            if idx < 2 {
                RawHttpReply {
                    status_line: "500 Internal Server Error",
                    headers: vec![],
                    body: b"err".to_vec(),
                }
            } else {
                RawHttpReply {
                    status_line: "200 OK",
                    headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                    body: b"RETRY-OK".to_vec(),
                }
            }
        });
        let out = ajax(&format!("http://{addr}/retry,{{\"retry\":2}}")).expect("retry 请求应成功");
        assert_eq!(out, "RETRY-OK", "retry=2 应拿到第 3 次成功响应");
        assert_eq!(
            hits.load(Ordering::SeqCst),
            3,
            "retry=2 应总尝试 3 次（1 次首发 + 2 次重发）"
        );
    }

    /// proxy 语义：`url,{"proxy":"http://..."}` 经指定代理发出（目标域名
    /// 不可解析也能通过代理拿到响应，证明代理配置生效且不直连目标）
    #[test]
    fn test_ajax_url_option_proxy_routes_through_proxy() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = Arc::clone(&hits);
        let proxy_addr = spawn_raw_http_server(2, move |_req, _idx| {
            hits_srv.fetch_add(1, Ordering::SeqCst);
            RawHttpReply {
                status_line: "200 OK",
                headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                body: b"PROXY-OK".to_vec(),
            }
        });
        let target = "http://legado-proxy-target.invalid/proxied";
        let out = ajax(&format!("{target},{{\"proxy\":\"http://{proxy_addr}\"}}"))
            .expect("proxy 选项应经代理返回响应");
        assert_eq!(out, "PROXY-OK", "应返回代理响应体");
        assert_eq!(hits.load(Ordering::SeqCst), 1, "应恰好经代理请求一次");
    }

    /// data: URI 语义：本地解码不发网络请求；`type:hex` 返回解码字节 hex
    #[test]
    fn test_ajax_data_uri_local_decode_and_hex() {
        let plain = ajax("data:text/plain;base64,aGVsbG8=").expect("data URI 应本地解码");
        assert_eq!(plain, "hello", "data: URI base64 应解码为 hello");
        let hex_out = ajax("data:text/plain;base64,aGVsbG8=,{\"type\":\"hex\"}")
            .expect("data URI + type=hex 应成功");
        assert_eq!(
            hex_out, "68656c6c6f",
            "data: URI + type=hex 应返回解码字节 hex"
        );
    }

    /// 模板求值语义：`{{}}`、`@js:` 整段 URL 与 URL 选项 `bodyJs` 均经
    /// AnalyzeUrl/JS 求值生效
    #[test]
    fn test_ajax_url_template_js_and_body_js_evaluated() {
        let addr = spawn_raw_http_server(4, |req, _idx| {
            let body = if req.query.is_empty() {
                req.path.clone()
            } else {
                format!("{}?{}", req.path, req.query)
            };
            RawHttpReply {
                status_line: "200 OK",
                headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                body: body.into_bytes(),
            }
        });
        let out = ajax(&format!("http://{addr}/t?x={{{{1+2}}}}")).expect("{{}} 模板请求应成功");
        assert_eq!(out, "/t?x=3", "{{1+2}} 应求值为 3");

        let out = ajax(&format!("@js:'http://{addr}/from-js'")).expect("@js: 整段 URL 求值应成功");
        assert_eq!(out, "/from-js", "@js: 应求值出完整 URL");

        let out = ajax(&format!(
            "http://{addr}/body,{{\"bodyJs\":\"result.toUpperCase()\"}}"
        ))
        .expect("bodyJs 请求应成功");
        assert_eq!(out, "/BODY", "bodyJs 应拿到 result 绑定并改写响应体");
    }

    /// followRedirects 语义：`followRedirects:false` 时不跟随 302
    #[test]
    fn test_ajax_url_option_follow_redirects_false() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let final_hits = Arc::new(AtomicUsize::new(0));
        let final_srv = Arc::clone(&final_hits);
        let addr = spawn_raw_http_server(4, move |req, _idx| {
            if req.path == "/final" {
                final_srv.fetch_add(1, Ordering::SeqCst);
                RawHttpReply {
                    status_line: "200 OK",
                    headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                    body: b"final-body".to_vec(),
                }
            } else {
                RawHttpReply {
                    status_line: "302 Found",
                    headers: vec![("Location".to_string(), "/final".to_string())],
                    body: b"redirect-body".to_vec(),
                }
            }
        });
        let out = ajax(&format!(
            "http://{addr}/start,{{\"followRedirects\":false}}"
        ))
        .expect("followRedirects=false 请求应成功");
        assert_eq!(out, "redirect-body", "不跟随重定向应返回 302 原响应体");
        assert_eq!(
            final_hits.load(Ordering::SeqCst),
            0,
            "followRedirects=false 不得请求重定向目标 /final"
        );
    }

    // ─── 步骤 5 第二轮：脚本路径 webView 分支 / ajaxTestAll 错误码 ───

    /// WebView 通道测试串行锁（全局单例通道；lib 测试并行下隔离订阅者状态）
    static WEBVIEW_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    /// 清理 WebView 通道订阅者（模式同 `legado-fetcher` `web_book.rs`）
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

    /// 直接构造 webView POST 计划（URL 字符串路径现可经地址选项
    /// `,{"method":"POST"}` 指定方法——步骤 5 第二轮补充生效；本单测仍直接
    /// 构造以聚焦 `send_plan_webview` 的预检/回流语义，不依赖选项解析链路）
    fn webview_post_plan(url: &str) -> PreparedRequest {
        PreparedRequest {
            url: url.to_string(),
            method: Method::Post,
            headers: HashMap::new(),
            body: Some("a=1".to_string()),
            timeout: None,
            proxy: None,
            retry: 0,
            follow_redirects: true,
            charset: None,
            response_type: None,
            body_js: None,
            data_uri_bytes: None,
            use_web_view: true,
            web_js: None,
            web_view_delay_time: 0,
            dns_ip: String::new(),
        }
    }

    /// webView POST 预检：先经统一汇聚点发普通 POST（保留 body），响应体
    /// 解码后作为 WebView `html`、以响应 URL 载入；回流结果 `pre_decoded`
    /// 原样返回（不再解码）
    #[test]
    fn test_send_plan_webview_post_preflights_http_then_loads_html() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();

        let post_seen: Arc<std::sync::Mutex<Vec<String>>> =
            Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen_for_handler = Arc::clone(&post_seen);
        let addr = spawn_raw_http_server(4, move |req, _idx| {
            if let Ok(mut guard) = seen_for_handler.lock() {
                guard.push(format!("{} {}", req.method, req.path));
            }
            if req.method == "POST" && req.path == "/post" && req.body == "a=1" {
                RawHttpReply {
                    status_line: "200 OK",
                    headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                    body: b"posted-html".to_vec(),
                }
            } else {
                RawHttpReply {
                    status_line: "200 OK",
                    headers: vec![],
                    body: b"unexpected".to_vec(),
                }
            }
        });

        let rx = legado_core::webview_channel::webview_manager().subscribe();
        let receiver = std::thread::spawn(move || {
            let evt = rx
                .recv_timeout(Duration::from_secs(5))
                .expect("应收到 webView 事件");
            let hit = legado_core::webview_channel::submit_webview_result_with_meta(
                &evt.key,
                "post-result",
                "",
                false,
            );
            (evt, hit)
        });

        let plan = webview_post_plan(&format!("http://{addr}/post"));
        let raw = block_on(send_plan_webview(&plan)).expect("webView POST 应成功");
        assert!(
            raw.pre_decoded,
            "webView 回流应标记 pre_decoded（不再解码）"
        );
        assert_eq!(String::from_utf8_lossy(&raw.body), "post-result");
        assert_eq!(
            raw.url,
            format!("http://{addr}/post"),
            "未回传 final_url 应回落预检最终 URL"
        );

        let (evt, hit) = receiver.join().unwrap();
        assert!(hit, "submit 应命中进行中请求");
        assert_eq!(evt.action, "webView");
        assert_eq!(evt.html, "posted-html", "POST 响应体应作为 WebView html");
        assert_eq!(evt.url, format!("http://{addr}/post"));
        assert_eq!(
            post_seen.lock().unwrap().as_slice(),
            ["POST /post"],
            "预检应恰发起一次 POST（body 透传）"
        );

        drain_webview_subscribers();
    }

    /// webView POST 预检非 2xx → 明确报错（不进 WebView 通道）
    #[test]
    fn test_send_plan_webview_post_preflight_non_2xx_errors() {
        let _lock = WEBVIEW_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        drain_webview_subscribers();
        // 订阅者检查先于预检（与主流程 webview_fetch_with_rules 同次序）：
        // 须先订阅才能到达预检分支。预检失败发生在事件广播之前——无需
        // receiver 线程，订阅仅用于通过能力检查。
        let rx = legado_core::webview_channel::webview_manager().subscribe();

        let addr = spawn_raw_http_server(4, |_req, _idx| RawHttpReply {
            status_line: "500 Internal Server Error",
            headers: vec![],
            body: b"boom".to_vec(),
        });
        let plan = webview_post_plan(&format!("http://{addr}/post"));
        // RawResponse 无 Debug 派生（生产结构不动）：match 取代 expect_err
        let err = match block_on(send_plan_webview(&plan)) {
            Ok(raw) => panic!("预检 500 应报错，却成功返回: status={}", raw.status),
            Err(e) => e,
        };
        let msg = err.to_string();
        assert!(
            msg.contains("HTTP 500") && msg.contains("/post"),
            "错误应携带状态码与 URL；观测: {msg}"
        );
        drop(rx);
        drain_webview_subscribers();
    }

    /// ajaxTestAll 失败项错误码近似分类器：Timeout→-2、DNS→-3、拒绝→-4、
    /// 中断→-5、证书/TLS→-6、其它/非网络变体→-7（与原版非一一对应，
    /// 代码注释与 jsHelp 已声明近似性）
    #[test]
    fn test_ajax_test_error_code_classification() {
        assert_eq!(ajax_test_error_code(&LegadoError::Timeout("t".into())), -2);
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Request failed: error sending request <- dns error: lookup failed".into()
            )),
            -3
        );
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Connection failed: tcp connect error: connection refused".into()
            )),
            -4
        );
        // locale 无关锚点：中文 Windows 连接拒绝（OS 文本本地化，errno 10061）
        // 与 POSIX ECONNREFUSED（errno 111）——集成测试实测中文环境命中前者
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Network error: Connection failed: error sending request <- client error (Connect) <- tcp connect error <- 由于目标计算机积极拒绝，无法连接。 (os error 10061)".into()
            )),
            -4
        );
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Connection failed: tcp connect error <- os error 111".into()
            )),
            -4
        );
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Request failed: connection reset by peer".into()
            )),
            -5
        );
        // 连接中断的 errno 锚点：Windows 10054 / POSIX 104
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Network error: Connection failed: 远程主机强迫关闭了一个现有的连接。 (os error 10054)".into()
            )),
            -5
        );
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network(
                "Request failed: invalid certificate for host <- tls handshake failed".into()
            )),
            -6
        );
        assert_eq!(
            ajax_test_error_code(&LegadoError::Network("Request failed: odd".into())),
            -7
        );
        // 非网络变体（Internal/解析失败/WebView 分支错误等）→ 其它类
        assert_eq!(ajax_test_error_code(&LegadoError::Internal("x".into())), -7);
        assert_eq!(ajax_test_error_code(&LegadoError::Parser("x".into())), -7);
    }

    /// 步骤 5 第二轮补充：ajax URL 字符串路径的地址选项 `method` 生效
    /// （对齐原版 `AnalyzeUrl.kt:266-273` 构造期消费 `UrlOption.getMethod()`：
    /// 缺省 GET、地址选项可指定 POST/HEAD；`JsExtensions.ajax` 不强制 method）。
    /// 改前 `ajax_request_body_eval` 恒以 `Some(GET)` 覆盖地址选项 → 指定
    /// POST 仍发 GET。请求体保持为空（本用例地址选项不含 body；原版
    /// `UrlOption.body` 字段的既有消费逻辑未动）。
    #[test]
    fn test_ajax_url_option_method_is_sent_as_specified() {
        let seen = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let seen_for_handler = Arc::clone(&seen);
        let addr = spawn_raw_http_server(2, move |req, _idx| {
            seen_for_handler
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .push(req.method.clone());
            RawHttpReply {
                status_line: "200 OK",
                headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                body: b"method-probe-ok".to_vec(),
            }
        });

        // ① 地址选项指定 POST → 服务器应记录到 POST
        let post_url = format!("http://{addr}/probe,{{\"method\":\"POST\"}}");
        let out = ajax(&post_url).expect("method=POST 地址选项请求应成功");
        assert_eq!(out, "method-probe-ok", "POST 请求响应体应正常返回");

        // ② 裸 URL（无地址选项）→ 仍应为 GET（默认行为回归）
        let get_url = format!("http://{addr}/probe");
        let out = ajax(&get_url).expect("裸 URL 请求应成功");
        assert_eq!(out, "method-probe-ok", "GET 请求响应体应正常返回");

        let methods = seen.lock().unwrap_or_else(|p| p.into_inner()).clone();
        assert_eq!(
            methods,
            vec!["POST".to_string(), "GET".to_string()],
            "地址选项 method=POST 应以 POST 发出；未指定时仍应为 GET；观测: {methods:?}"
        );
    }

    /// 独立审查建议 1（2026-12-27）：ajax **JSON 对象形态**未显式写 method
    /// 时同样回落 url 尾部地址选项的 method（与 URL 字符串路径同型；改前
    /// 强制 GET 覆盖地址选项）；对象显式写了 method 时仍以它为准。
    #[test]
    fn test_ajax_object_form_method_falls_back_to_url_option() {
        let seen = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let seen_for_handler = Arc::clone(&seen);
        let addr = spawn_raw_http_server(2, move |req, _idx| {
            seen_for_handler
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .push(req.method.clone());
            RawHttpReply {
                status_line: "200 OK",
                headers: vec![("Content-Type".to_string(), "text/plain".to_string())],
                body: b"object-form-ok".to_vec(),
            }
        });

        // ① 对象未写 method、url 尾部地址选项 method=POST → 应以 POST 发出
        //    （raw string 内 `\"` 为 JSON 文本所需的字面反斜杠转义）
        let input = format!(r#"{{"url":"http://{addr}/probe1,{{\"method\":\"POST\"}}"}}"#);
        let out = ajax(&input).expect("JSON 对象形态 method 回落请求应成功");
        let resp: HttpResponse = serde_json::from_str(&out).expect("HttpResponse JSON 应可解析");
        assert_eq!(resp.status_code, 200, "观测: {out}");

        // ② 对象显式 method=GET、url 尾部地址选项 method=POST → 显式值优先
        let input2 =
            format!(r#"{{"method":"GET","url":"http://{addr}/probe2,{{\"method\":\"POST\"}}"}}"#);
        let out2 = ajax(&input2).expect("显式 method 请求应成功");
        let resp2: HttpResponse = serde_json::from_str(&out2).expect("HttpResponse JSON 应可解析");
        assert_eq!(resp2.status_code, 200, "观测: {out2}");

        let methods = seen.lock().unwrap_or_else(|p| p.into_inner()).clone();
        assert_eq!(
            methods,
            vec!["POST".to_string(), "GET".to_string()],
            "对象未写 method 应回落 url 地址选项；显式写了以对象为准；观测: {methods:?}"
        );
    }
}
