//! AnalyzeUrl 选项 `dnsIp` 的自定义解析请求实现（批2a；P3-8 审查修正）
//!
//! 参考版 `AnalyzeUrl.getClient()`（`AnalyzeUrl.kt:638-670`）在 `dnsIp != null`
//! 时为本次请求派生客户端：先 `getProxyClient(proxy)`（如有代理），再
//! `newBuilder()` 设置 `dns { hostname -> inetAddress ?: Dns.SYSTEM }`——
//! 本次请求的所有主机名都解析到 `dnsIp` 指定的 IP（逗号分隔多 IP，解析失败
//! 回落系统 DNS）。**派生客户端沿用主客户端其余全部配置**。
//!
//! # 实现方式（P3-8 修正）
//!
//! 批2a 时 `legado-net` 冻结（禁止改动）、不提供「单次请求自定义 DNS」派生
//! 入口，本模块曾以 `reqwest::Client` 手写一次性客户端——连接/总超时写死
//! 15s/60s、`danger_accept_invalid_certs(true)` 无条件接受无效证书（安全
//! 隐患），且 retry/Cookie 上下文/HTTP 日志等约 150 行与 `LegadoClient`
//! 主流程重复。审查 P3-8 要求「沿用主流程客户端的配置，只替换域名解析
//! 方式」，主流程配置定义在 `legado-net` 的 `LegadoClientConfig` +
//! `build_with_store`（客户端实例不暴露配置读取），故对 `legado-net` 做
//! 最小加法改动：新增 [`LegadoClient::with_dns_resolver`] 派生方法（与
//! `with_proxy` 同模式——克隆配置、共享同一 CookieStore 与持久化后端，
//! 仅构建期替换解析器）。本模块随之简化为：
//!
//! ```text
//! proxy 派生（with_proxy，如有）→ with_dns_resolver(DnsIpResolver)
//!   → analyze_request::send_raw 汇聚点
//! ```
//!
//! 由此自动获得与主流程一致的全部语义：
//! - 超时（连接/总超时/$timeout 派生）、UA、SSL 证书策略（`ssl` 配置优先、
//!   `accept_invalid_certs` 回退——不再无条件接受无效证书）、重定向策略、
//!   代理池/UA 轮换中间件、限流与重试执行器；
//! - `followRedirects` / `retry` / `$timeout`（[`crate::analyze_request`]
//!   汇聚点）；
//! - 共享同一 `CookieStore` 与持久化后端（与主客户端同罐，无脑裂）、
//!   写侧 CookieJar 门控与请求级 Cookie 上下文；
//! - HTTP 日志采集（`HttpLogCapture`），不绕过采集面。
//!
//! 已知边界：仅实现 `send_raw`（原始字节）路径——`web_book` 抓取链统一经
//! `decode_web_response` 四级解码；`send_text` 路径（搜索/词典）不在批2a
//! 接线范围（见 `docs/WEBVIEW_CHANNEL_CHECK_20261226.md` 建议接线点）。

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;

use legado_core::LegadoResult;
use legado_net::{LegadoClient, LegadoRawResponse};
use legado_parser::AnalyzeUrl;
use reqwest::dns::{Addrs, Name, Resolve, Resolving};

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
/// P3-8 修正：不再手写一次性 `reqwest::Client`（写死超时/无条件接受无效
/// 证书），改为 [`LegadoClient::with_dns_resolver`] 派生——沿用主流程
/// 客户端全部配置、仅替换域名解析方式；随后统一经
/// [`crate::analyze_request::send_raw`] 汇聚点发送（method / retry /
/// followRedirects / `$timeout` / 代理 / 共享 Cookie 罐与写侧门控 / HTTP
/// 日志采集与主流程一致）。`dns_ip` 为空或非法 IP 时回落普通 `send_raw`
/// （含代理派生）。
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

    // 派生次序对齐上游 `AnalyzeUrl.getClient()`（AnalyzeUrl.kt:638-670）：
    // 先代理派生（`getProxyClient(proxy)`），再覆盖 DNS 解析
    //（`newBuilder().dns { ... }`）。两步派生均沿用主客户端配置并共享
    // 同一 CookieStore / 持久化后端（见 `LegadoClient::with_proxy` /
    // `with_dns_resolver` 文档）。
    let derived = match proxy {
        Some(p) => base_client.with_proxy(p)?,
        None => base_client.clone(),
    };
    let client = derived.with_dns_resolver(Arc::new(DnsIpResolver::new(ips)))?;
    crate::analyze_request::send_raw(&client, analyze_url, headers).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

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

    /// 回环测试服务器（std 线程）：读请求头后延迟 `delay_ms` 再回固定正文；
    /// 记录每次请求头串（P3-8 配置继承判别用）
    fn spawn_delay_server(delay_ms: u64, body: &'static str) -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_srv = Arc::clone(&seen);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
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
                let head_str = String::from_utf8_lossy(&head).to_string();
                if let Ok(mut guard) = seen_srv.lock() {
                    guard.push(head_str);
                }
                if delay_ms > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                }
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, seen)
    }

    /// 回环测试服务器：`/redirect` 返回 302（`Location: /target`），其余路径
    /// 返回 200；按到达顺序记录每个请求路径（dnsIp + followRedirects=false
    /// 组合判别用——不跟随重定向时只应收到 1 次 `/redirect`）
    fn spawn_redirect_server() -> (u16, Arc<Mutex<Vec<String>>>) {
        use std::io::{Read, Write};
        use std::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind 回环服务器");
        let port = listener.local_addr().unwrap().port();
        let paths = Arc::new(Mutex::new(Vec::new()));
        let paths_srv = Arc::clone(&paths);
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut head: Vec<u8> = Vec::new();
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
                let head_str = String::from_utf8_lossy(&head);
                let path = head_str
                    .lines()
                    .next()
                    .and_then(|line| line.split_whitespace().nth(1))
                    .unwrap_or("")
                    .to_string();
                if let Ok(mut guard) = paths_srv.lock() {
                    guard.push(path.clone());
                }
                let resp = if path.starts_with("/redirect") {
                    "HTTP/1.1 302 Found\r\nLocation: /target\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 9\r\nConnection: close\r\n\r\ntarget-ok"
                };
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.flush();
            }
        });
        (port, paths)
    }

    /// P3-8：dnsIp 派生客户端沿用主流程配置——自定义 UA 照常外发。
    /// 改前手写一次性客户端不携带主流程客户端配置（UA/超时/证书策略/中间件
    /// 全丢），本用例钉死「只替换域名解析方式、其余沿用」的派生语义
    /// （对齐上游 `AnalyzeUrl.getClient()`：`getProxyClient` 后仅覆盖 `dns`）。
    #[tokio::test]
    async fn send_raw_with_dns_ip_inherits_main_client_user_agent() {
        let (port, seen) = spawn_delay_server(0, "ua-ok");
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            user_agent: "P38-InheritUA/9.9".to_string(),
            ..Default::default()
        })
        .expect("test http client");
        let analyze_url = AnalyzeUrl::parse(
            &format!("http://dnsip-ua.invalid:{port}/page"),
            &HashMap::new(),
            1,
        )
        .expect("解析 URL");
        let raw = send_raw_with_dns_ip(&client, &analyze_url, None, "127.0.0.1", None)
            .await
            .expect("dnsIp 派生请求应成功");
        assert_eq!(String::from_utf8_lossy(&raw.body), "ua-ok");
        let head = seen
            .lock()
            .unwrap()
            .first()
            .cloned()
            .expect("回环服务器应收到请求");
        assert!(
            head.to_ascii_lowercase().contains("p38-inheritua/9.9"),
            "自定义 UA 应沿用主流程客户端配置外发: {head}"
        );
    }

    /// P3-8：dnsIp 派生客户端沿用主流程 `read_timeout`——慢服务器 700ms +
    /// 派生客户端 read_timeout 200ms 应超时。判别项：改前手写客户端总超时
    /// 写死 60s，本用例会「成功」（超时不继承即红）。
    #[tokio::test]
    async fn send_raw_with_dns_ip_inherits_read_timeout() {
        let (port, _seen) = spawn_delay_server(700, "late-ok");
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            read_timeout: std::time::Duration::from_millis(200),
            ..Default::default()
        })
        .expect("test http client");
        let analyze_url = AnalyzeUrl::parse(
            &format!("http://dnsip-timeout.invalid:{port}/page"),
            &HashMap::new(),
            1,
        )
        .expect("解析 URL");
        let err = send_raw_with_dns_ip(&client, &analyze_url, None, "127.0.0.1", None)
            .await
            .expect_err("200ms read_timeout 下 700ms 慢响应应超时（旧 60s 写死会放行）");
        assert!(
            matches!(err, legado_core::LegadoError::Timeout(_)),
            "应为超时错误（read_timeout 继承自主流程客户端）: {err:?}"
        );
    }

    /// P3-8 修正：`dnsIp` 自定义解析 + `followRedirects=false` 组合——自定义
    /// 解析在「不跟随重定向」派生客户端（`no_redirect_variant`）上同样生效。
    ///
    /// 判别项（审查发现的缺陷）：
    /// - 改前 `no_redirect_variant` 用缺省解析，`.invalid` 域系统 DNS 无法
    ///   解析 → 请求直接 Err（dnsIp 在不跟随客户端上失效，请求发往错误地址）；
    /// - 改后自定义解析把 `.invalid` 映射到 127.0.0.1 → 请求成功并返回 302；
    /// - 302 原样返回（不跟随）+ 服务器只收到 1 次 `/redirect` 请求
    ///   → `followRedirects=false` 同时生效。
    #[tokio::test]
    async fn send_raw_with_dns_ip_combined_with_follow_redirects_false() {
        let (port, paths) = spawn_redirect_server();
        let client = LegadoClient::new(legado_net::LegadoClientConfig {
            no_proxy: true,
            ..Default::default()
        })
        .expect("test http client");
        let analyze_url = AnalyzeUrl::parse(
            &format!(
                "http://dnsip-noredirect.invalid:{port}/redirect,{{\"followRedirects\":false}}"
            ),
            &HashMap::new(),
            1,
        )
        .expect("解析 URL");
        let raw = send_raw_with_dns_ip(&client, &analyze_url, None, "127.0.0.1", None)
            .await
            .expect(
                "dnsIp 自定义解析应把 .invalid 映射到 127.0.0.1 并成功（改前缺省解析会 DNS Err）",
            );
        // followRedirects=false：302 原样返回、不跟随（自定义解析在不跟随客户端生效）
        assert_eq!(raw.status, 302, "302 应原样返回（重定向未跟随）");
        let recorded = paths.lock().unwrap().clone();
        assert_eq!(
            recorded.len(),
            1,
            "不应跟随重定向：服务器只应收到 1 次请求: {recorded:?}"
        );
        assert!(
            recorded[0].starts_with("/redirect"),
            "请求应落在 /redirect: {recorded:?}"
        );
    }
}
