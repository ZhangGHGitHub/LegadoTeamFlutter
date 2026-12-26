//! AnalyzeUrl 选项 `dnsIp` 的自定义解析请求实现（批2a）
//!
//! 参考版 `AnalyzeUrl.getClient()`（`AnalyzeUrl.kt:623-655`）在 `dnsIp != null`
//! 时为本次请求派生客户端并设置 `dns { hostname -> inetAddress ?: Dns.SYSTEM }`：
//! 本次请求的所有主机名都解析到 `dnsIp` 指定的 IP（逗号分隔多 IP，解析失败
//! 回落系统 DNS）。
//!
//! # 为什么是独立请求实现而不是 `LegadoClient` 派生
//!
//! `legado-net` 的 `LegadoClient` 在 `build_with_store` 内固定挂载全局
//! `custom_hosts::resolver()`，本批 `legado-net` 由其他线修改（禁止改动），
//! 不提供「单次请求自定义 DNS」派生入口；且 `custom_hosts` 是进程级全局映射，
//! 临时改写会污染并发请求。因此这里在 `legado-fetcher` 内以 `reqwest::Client`
//! 构造一次性客户端，并复用 `legado-net` 的公开原语（`AppCookieJar` /
//! `CookieRequestContext` / `HttpLogCapture` / `ProxyConfig`），保持：
//! - 共享同一 `CookieStore` 与持久化后端（与主客户端同罐，无脑裂）；
//! - `followRedirects` / `retry` / `$timeout` 派生总超时语义与
//!   [`crate::analyze_request`] 汇聚点一致；
//! - 代理（`proxy`）与 dnsIp 可同时生效（上游 `getClient()` 先
//!   `getProxyClient(proxy)` 再 `newBuilder().dns{...}`）；
//! - HTTP 日志采集（`HttpLogCapture`）同样记录，不绕过采集面。
//!
//! 已知边界：仅实现 `send_raw`（原始字节）路径——`web_book` 抓取链统一经
//! `decode_web_response` 四级解码；`send_text` 路径（搜索/词典）不在批2a
//! 接线范围（见 `docs/WEBVIEW_CHANNEL_CHECK_20261226.md` 建议接线点）。

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use legado_core::{LegadoError, LegadoResult};
use legado_net::{LegadoClient, LegadoRawResponse};
use legado_parser::{AnalyzeUrl, RequestMethod};
use reqwest::dns::{Addrs, Name, Resolve, Resolving};

use crate::analyze_request::derived_request_timeout;

/// 解析 `dnsIp` 选项值（对齐上游 `parseIpsFromString`：逗号分隔，非法段跳过）
///
/// 返回空列表表示无可解析 IP → 调用方应回落系统 DNS（对齐上游
/// `inetAddress ?: Dns.SYSTEM.lookup(hostname)`）。
pub fn parse_dns_ips(raw: &str) -> Vec<IpAddr> {
    raw.split(',')
        .filter_map(|part| part.trim().parse::<IpAddr>().ok())
        .collect()
}

/// dnsIp 专用 resolver：把任意主机名解析到固定 IP 列表（端口 0，由 hyper 按
/// URL 实际端口替换；与 `legado_net::custom_hosts::CustomHostsResolver` 同口径）。
pub struct DnsIpResolver {
    ips: Vec<IpAddr>,
}

impl DnsIpResolver {
    pub fn new(ips: Vec<IpAddr>) -> Self {
        Self { ips }
    }
}

impl Resolve for DnsIpResolver {
    fn resolve(&self, _name: Name) -> Resolving {
        let addrs: Vec<SocketAddr> = self
            .ips
            .iter()
            .copied()
            .map(|ip| SocketAddr::new(ip, 0))
            .collect();
        Box::pin(async move {
            let addrs: Addrs = Box::new(addrs.into_iter());
            Ok(addrs)
        })
    }
}

/// 发送并返回原始字节响应（`dnsIp` 自定义解析版本）
///
/// 语义与 [`crate::analyze_request::send_raw`] 对齐（method / retry /
/// followRedirects / `$timeout` / 代理 / 共享 Cookie 罐与写侧门控 / HTTP
/// 日志采集）；`dns_ip` 为空或非法 IP 时回落普通 `send_raw`（含代理派生）。
pub async fn send_raw_with_dns_ip(
    base_client: &LegadoClient,
    analyze_url: &AnalyzeUrl,
    headers: Option<HashMap<String, String>>,
    dns_ip: &str,
    proxy: Option<&str>,
) -> LegadoResult<LegadoRawResponse> {
    let ips = parse_dns_ips(dns_ip);
    if ips.is_empty() {
        // 上游 dnsIp 解析失败 → 回落系统 DNS（仍消费 proxy）
        return match proxy {
            Some(p) => {
                let client = base_client.with_proxy(p)?;
                crate::analyze_request::send_raw(&client, analyze_url, headers).await
            }
            None => crate::analyze_request::send_raw(base_client, analyze_url, headers).await,
        };
    }

    let url = analyze_url.url().to_string();
    let body = analyze_url.request_body().to_string();
    let is_post = *analyze_url.method() == RequestMethod::Post;
    let timeout = derived_request_timeout(analyze_url.timeout());

    // 一次性客户端：dnsIp 解析 + 共享 Cookie 罐 + 重定向策略 + 可选代理
    let jar = Arc::new(legado_net::AppCookieJar::new(
        base_client.cookie_store().clone(),
        base_client.cookie_persistence().cloned(),
    ));
    let mut builder = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs(60))
        .danger_accept_invalid_certs(true)
        .cookie_provider(jar)
        .dns_resolver(Arc::new(DnsIpResolver::new(ips)));
    builder = if analyze_url.follow_redirects() == Some(false) {
        builder.redirect(reqwest::redirect::Policy::none())
    } else {
        builder.redirect(reqwest::redirect::Policy::limited(20))
    };
    if let Some(proxy_url) = proxy {
        let cfg = legado_net::ProxyConfig::from_url(proxy_url);
        builder = builder.proxy(legado_net::proxy::to_reqwest_proxy(&cfg)?);
    }
    let client = builder
        .build()
        .map_err(|e| LegadoError::Network(format!("dnsIp 客户端构建失败: {e}")))?;

    // 请求级 Cookie 上下文（写侧门控 + 规则/JS/登录 Cookie overlay），与
    // LegadoClient 的 build_cookie_context 同口径
    let save_cookies = legado_net::cookie_jar_marker_present(headers.as_ref());
    let rule_cookie = headers
        .as_ref()
        .and_then(|h| {
            h.iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("cookie"))
                .map(|(_, v)| v.as_str())
        })
        .unwrap_or_default();
    let overlay = legado_net::CookieStore::cookie_string_to_map(rule_cookie);
    let domain = legado_net::cookie_store::cookie_domain_key(&url);
    let cookie_ctx = Arc::new(legado_net::CookieRequestContext::new(
        save_cookies,
        domain,
        overlay,
    ));

    let log = legado_net::HttpLogCapture::start(
        if is_post { "POST" } else { "GET" },
        &url,
        headers.as_ref(),
        &body,
    );

    let mut retries_remaining = analyze_url.retry();
    loop {
        cookie_ctx.begin_attempt();
        let send_result = legado_net::with_cookie_context(cookie_ctx.clone(), {
            let client = client.clone();
            let url = url.clone();
            let body = body.clone();
            let headers = headers.clone();
            async move {
                let mut req = if is_post {
                    client.post(&url).body(body)
                } else {
                    client.get(&url)
                };
                if let Some(t) = timeout {
                    req = req.timeout(t);
                }
                req = apply_headers(req, headers.as_ref());
                req.send().await
            }
        })
        .await;

        let response = match send_result {
            Ok(r) => r,
            Err(e) => {
                let err = map_reqwest_error(e);
                if let Some(capture) = log {
                    capture.finish_failure(err.to_string());
                }
                return Err(err);
            }
        };
        let status = response.status().as_u16();
        if (200..400).contains(&status) || retries_remaining == 0 {
            return collect_raw(response, log).await;
        }
        retries_remaining -= 1;
    }
}

/// 应用请求头（对齐 `LegadoClient::apply_default_headers_static` +
/// `apply_headers_and_cookies`：默认头、UA 兜底、跳过 Cookie 与内部标记头）
fn apply_headers(
    mut req: reqwest::RequestBuilder,
    headers: Option<&HashMap<String, String>>,
) -> reqwest::RequestBuilder {
    req = req
        .header("Keep-Alive", "300")
        .header("Connection", "Keep-Alive")
        .header("Cache-Control", "no-cache");
    let mut has_user_agent = false;
    if let Some(hdrs) = headers {
        for (name, value) in hdrs {
            if name.eq_ignore_ascii_case("cookie")
                || name.eq_ignore_ascii_case(legado_net::COOKIE_JAR_HEADER)
            {
                continue;
            }
            if name.eq_ignore_ascii_case("user-agent") {
                has_user_agent = true;
                if value == "null" {
                    continue;
                }
            }
            req = req.header(name.as_str(), value.as_str());
        }
    }
    if !has_user_agent {
        req = req.header("User-Agent", legado_net::default_user_agent());
    }
    req
}

/// 收集原始字节响应（对齐 `LegadoClient::collect_raw_response`）
async fn collect_raw(
    response: reqwest::Response,
    log: Option<legado_net::HttpLogCapture>,
) -> LegadoResult<LegadoRawResponse> {
    let final_url = response.url().to_string();
    let status = response.status().as_u16();
    let mut headers = HashMap::new();
    for (name, value) in response.headers() {
        if let Ok(v) = value.to_str() {
            headers.insert(name.as_str().to_string(), v.to_string());
        }
    }
    let body = match response.bytes().await {
        Ok(bytes) => bytes.to_vec(),
        Err(e) => {
            let msg = format!("Failed to read response bytes: {e}");
            if let Some(capture) = log {
                capture.finish_failure(msg.clone());
            }
            return Err(LegadoError::Network(msg));
        }
    };
    if let Some(capture) = log {
        let text = String::from_utf8_lossy(&body);
        let content_type = headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("content-type"))
            .map(|(_, v)| v.as_str());
        capture.finish_success(status as i32, &headers, &text, content_type);
    }
    Ok(LegadoRawResponse {
        status,
        headers,
        body,
        url: final_url,
    })
}

/// reqwest 错误映射（对齐 `legado-net::client::map_reqwest_error` 分类）
fn map_reqwest_error(e: reqwest::Error) -> LegadoError {
    if e.is_timeout() {
        LegadoError::Timeout(format!("Request timeout: {e}"))
    } else if e.is_connect() {
        LegadoError::Network(format!("Connection failed: {e}"))
    } else {
        LegadoError::Network(format!("Request failed: {e}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_dns_ips_splits_and_skips_invalid() {
        assert_eq!(
            parse_dns_ips("1.2.3.4"),
            vec!["1.2.3.4".parse::<IpAddr>().unwrap()]
        );
        assert_eq!(
            parse_dns_ips(" 1.2.3.4 , 5.6.7.8 , bad , "),
            vec![
                "1.2.3.4".parse::<IpAddr>().unwrap(),
                "5.6.7.8".parse::<IpAddr>().unwrap()
            ]
        );
        assert!(parse_dns_ips("").is_empty());
        assert!(parse_dns_ips("not-an-ip").is_empty());
    }

    #[tokio::test]
    async fn dns_ip_resolver_maps_any_host_to_configured_ip() {
        use futures::FutureExt;
        let resolver = DnsIpResolver::new(vec!["127.0.0.1".parse().unwrap()]);
        let name = "anything.invalid".parse::<reqwest::dns::Name>().unwrap();
        let addrs = resolver.resolve(name).await.expect("resolve ok");
        let list: Vec<SocketAddr> = addrs.collect();
        assert_eq!(list, vec![SocketAddr::new("127.0.0.1".parse().unwrap(), 0)]);
        // 空 IP 列表（不应走到这里，仅语义防御）
        let empty = DnsIpResolver::new(Vec::new());
        let name2 = "x.invalid".parse::<reqwest::dns::Name>().unwrap();
        let out = empty
            .resolve(name2)
            .now_or_never()
            .unwrap()
            .unwrap()
            .collect::<Vec<_>>();
        assert!(out.is_empty());
    }
}
