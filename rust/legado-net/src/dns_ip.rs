//! AnalyzeUrl 选项 `dnsIp` 的自定义 DNS 解析（主流程与脚本路径共用实现）
//!
//! 参考版 `AnalyzeUrl.getClient()`（`AnalyzeUrl.kt:638-670`）在 `dnsIp != null`
//! 时为本次请求派生客户端：先 `getProxyClient(proxy)`（如有代理），再
//! `newBuilder()` 设置 `dns { hostname -> inetAddress ?: Dns.SYSTEM }`——
//! 本次请求的所有主机名都解析到 `dnsIp` 指定的 IP（逗号分隔多 IP，非法段
//! 跳过；全部非法时回落系统 DNS）。
//!
//! 本模块原属 `legado-fetcher` 的 `request_options`（批2a），步骤 5 第二轮
//! 下沉到 `legado-net`：脚本请求路径（`legado-js` 的 `host_api::network`）
//! 与主流程（`legado-fetcher`）共用同一份解析与 resolver 实现，语义保持
//! 主流程现状不变——错误地址跳过、适用于所有域名、允许与代理同时生效
//! （派生次序：先代理派生，再覆盖 DNS，见 `legado-fetcher`
//! `request_options::send_raw_with_dns_ip` 与 `legado-js` `client_for_plan`）。
//!
//! 写法参照 [`crate::custom_hosts::CustomHostsResolver`]（同为 reqwest
//! [`Resolve`] 实现，命中返回端口 0 的 IP 列表，由 hyper 按 URL 实际端口
//! 替换）。

use std::net::{IpAddr, SocketAddr};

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
/// URL 实际端口替换；与 [`crate::custom_hosts::CustomHostsResolver`] 同口径）。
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

// ─── 测试 ────────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    /// 原 `legado-fetcher::request_options` 同名测试随实现一并迁入（语义不变）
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
        let resolver = DnsIpResolver::new(vec!["127.0.0.1".parse().unwrap()]);
        let name = "anything.invalid".parse::<Name>().unwrap();
        let addrs = resolver.resolve(name).await.expect("resolve ok");
        let list: Vec<SocketAddr> = addrs.collect();
        assert_eq!(list, vec![SocketAddr::new("127.0.0.1".parse().unwrap(), 0)]);
        // 空 IP 列表（不应走到这里，仅语义防御）
        let empty = DnsIpResolver::new(Vec::new());
        let name2 = "x.invalid".parse::<Name>().unwrap();
        let out = empty.resolve(name2).await.unwrap().collect::<Vec<_>>();
        assert!(out.is_empty());
    }
}
