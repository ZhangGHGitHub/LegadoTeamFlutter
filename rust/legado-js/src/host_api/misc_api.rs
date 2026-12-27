//! 杂项 API
//!
//! 对应 Kotlin 端 `JsExtensions` 中的 connect / getSource / getTag / ajaxTestAll /
//! toUrl / toast / logType 等方法。

/// connect - HTTP GET with headers，返回响应体
///
/// 对应 Kotlin: `connect(urlStr, header)` -> StrResponse
/// 简化实现：使用 legado-net 执行 GET 请求。
#[cfg(feature = "quickjs")]
pub fn connect(url: &str, header: &str) -> String {
    use crate::host_api::runtime_bridge::block_on;
    use std::collections::HashMap;

    let headers: Option<HashMap<String, String>> = if header.is_empty() {
        None
    } else {
        serde_json::from_str(header).ok()
    };

    let result = block_on(async {
        // 进程级共享池（2026-09-24 性能专项：不再每调用新建客户端/连接池；
        // 回环 URL 经 no_proxy 直连池，真实主机走默认池，语义不变）
        let client = match crate::host_api::network::shared_client_for_url(url) {
            Ok(c) => c,
            Err(e) => return format!("[ERROR] {}", e),
        };
        match client.get(url, headers).await {
            Ok(resp) => resp.body,
            Err(e) => format!("[ERROR] {}", e),
        }
    });
    result
}

/// connect 的非 quickjs fallback
#[cfg(not(feature = "quickjs"))]
pub fn connect(_url: &str, _header: &str) -> String {
    "[ERROR] connect requires quickjs feature".to_string()
}

/// getSource - 从 DB 获取书源 JSON
///
/// 对应 Kotlin: `getSource()` -> BaseSource?
/// 简化实现：返回空 JSON（实际需从全局上下文获取当前书源）
pub fn get_source(source_url: &str) -> String {
    if source_url.is_empty() {
        return "null".to_string();
    }
    // 返回一个最小的书源 JSON 结构
    serde_json::json!({
        "bookSourceUrl": source_url,
        "bookSourceName": "",
        "bookSourceType": 0,
        "enabled": true
    })
    .to_string()
}

/// getTag - 获取标签
///
/// 对应 Kotlin: `getTag()` -> String?
/// 简化实现：返回 source_url 作为 tag
pub fn get_tag(tag_name: &str) -> String {
    if tag_name.is_empty() {
        return "null".to_string();
    }
    tag_name.to_string()
}

/// ajaxTestAll - 批量测试 URL（书源调试入口）
///
/// 对应 Kotlin: `ajaxTestAll(urlList, timeout)` /
/// `ajaxTestAll(urlList, timeout, skipRateLimit)` -> Array<StrResponse>
/// （`JsExtensions.kt:219-234`，timeout 为必传位置参数、无单参用法）
///
/// 步骤 5 第二轮重写：由「串行裸 GET」改为与 `ajax` 完全相同的统一请求
/// 路径（`parse_analyze_url` → `prepare_request` → 发送 → `finalize_response`
/// ——URL 模板/`,{json}` 选项/webView/dnsIp/proxy/四级解码全部生效），批量
/// 机制在 `network::ajax_test_all_eval`（并发骨架参照 `ajax_all_eval`：有界
/// 并发 4、返回顺序与入参一致）。本函数为宿主入口：参数校验收口。
/// - `timeout` 必填：缺失（null/undefined/未传）→ 明确错误（原版无单参
///   用法，Rhino 靠两个重载的必传位置参数保证）；
/// - `skipRateLimit`：接受但不生效（我方脚本路径无限流器，2026-12-27
///   裁决，jsHelp 已注明）；
/// - 返回 StrResponse 形态 JSON 数组：每项 `{url, body, callTime,
///   statusCode}`——成功 `callTime` = 耗时 ms；失败 `callTime` = 错误码
///   （-2..-7，对原版 JVM 异常分类的**近似映射**，见
///   `network::ajax_test_error_code`）、`body` = 错误消息、`statusCode` = 0。
#[cfg(feature = "quickjs")]
pub fn ajax_test_all(
    urls: &str,
    timeout_ms: Option<i64>,
    skip_rate_limit: Option<bool>,
    eval_cb: Option<crate::host_api::network::JsEvalCallback<'_>>,
) -> String {
    // timeout 必填（原版 JsExtensions.kt:219-234 两个重载均为必传位置参数）
    let Some(timeout_ms) = timeout_ms else {
        return "[ERROR] ajaxTestAll: timeout 参数必填（对齐原版 ajaxTestAll(urlList, timeout[, skipRateLimit]) 形态，无单参用法）".to_string();
    };
    crate::host_api::network::ajax_test_all_eval(
        urls,
        timeout_ms,
        skip_rate_limit.unwrap_or(false),
        eval_cb,
    )
    .unwrap_or_else(|e| format!("[ERROR] {}", e))
}

/// 非 quickjs 构建的 eval 回调类型——与 quickjs 门控的
/// `network::JsEvalCallback` 同形（`network` 模块整体 quickjs 门控，该别名
/// 在本构建不可用，故本地镜像；factored type 亦满足 clippy::type_complexity）
#[cfg(not(feature = "quickjs"))]
type FallbackEvalCallback<'a> = &'a dyn Fn(&str, Option<&str>) -> Result<String, String>;

/// ajaxTestAll 的非 quickjs fallback
///
/// 签名与 quickjs 版一致（`eval_cb` 用 [`FallbackEvalCallback`] 镜像
/// `network::JsEvalCallback`——`network` 模块整体 quickjs 门控）。
#[cfg(not(feature = "quickjs"))]
pub fn ajax_test_all(
    _urls: &str,
    _timeout_ms: Option<i64>,
    _skip_rate_limit: Option<bool>,
    _eval_cb: Option<FallbackEvalCallback<'_>>,
) -> String {
    "[]".to_string()
}

/// toUrl - URL 拼接
///
/// 对应 Kotlin: `toURL(url, baseUrl)` -> JsURL
/// 将 path 和 query 拼接为完整 URL
pub fn to_url(path: &str, query: &str) -> String {
    if query.is_empty() {
        return path.to_string();
    }
    let separator = if path.contains('?') { "&" } else { "?" };
    format!("{}{}{}", path, separator, query)
}

/// toast - 日志输出 + UI 队列（对齐原版 appCtx.toastOnUi 的可见提示）
///
/// 对应 Kotlin: `toast(msg)` -> appCtx.toastOnUi(...)，返回 Unit→JS null。
/// 收集开启时入队 `{"action":"toast","message":...}` 由 Flutter 展示
/// SnackBar（登录表单「正在登录/登录成功/请先填写账号密码」等提示与
/// 原版一致可见）；未收集时仅输出 stderr 日志。
/// **返回值必须为空串**（对齐上游 void）：此前原样返回消息文本，URL 选项
/// `{"js":"java.toast('…');"}` 的返回值非空 → URL 被改写成提示文案 →
/// reqwest 裸 builder error（实机天脉漫画/大美书网）。
/// — DeepSeek Harness + Bridge（2026-08-14 登录消息对齐）
pub fn toast(msg: &str) -> String {
    eprintln!("[TOAST] {}", msg);
    crate::host_api::ui_action_queue::push_action(serde_json::json!({
        "action": "toast",
        "message": msg,
    }));
    String::new()
}

/// longToast - 长提示（UI 队列 + 日志输出替代）
///
/// 对应 Kotlin: `longToast(msg)` -> appCtx.longToastOnUi(...)，返回 Unit→JS
/// null（返回值语义同 [`toast`]，必须为空串）。
/// 与 toast 一致入队 UI 动作（Flutter 侧长停留 SnackBar）；未收集时
/// 仅输出 stderr 日志。
pub fn long_toast(msg: &str) -> String {
    eprintln!("[LONG_TOAST] {}", msg);
    crate::host_api::ui_action_queue::push_action(serde_json::json!({
        "action": "longToast",
        "message": msg,
    }));
    String::new()
}

// ============================================================
// toURL — JsURL 解析（对齐 Kotlin `utils/JsURL.kt`）
// ============================================================

/// JsURL 解析结果，字段对齐 Kotlin `JsURL`：
/// `host` / `origin`（protocol://host[:port]） / `pathname` /
/// `searchParams`（URL 解码后的键值对，无 query 时为 None）
#[derive(Debug, Clone, PartialEq)]
pub struct UrlParts {
    pub host: String,
    pub origin: String,
    pub pathname: String,
    pub search_params: Option<Vec<(String, String)>>,
}

/// 解析 URL 为 JsURL 结构，支持相对路径基于 baseUrl 解析
///
/// 对应 Kotlin: `toURL(urlStr, baseUrl?) -> JsURL`（内部 java.net.URL）。
/// 仅解析值，不做值解码以外的归一化，保持与 Kotlin JsURL 字段语义一致。
pub fn parse_js_url(url_str: &str, base_url: &str) -> Result<UrlParts, String> {
    let resolved = resolve_url(url_str, base_url)?;

    // 拆分 scheme 与剩余部分：protocol://rest
    let scheme_end = resolved
        .find("://")
        .ok_or_else(|| format!("Malformed URL: {}", url_str))?;
    let scheme = &resolved[..scheme_end];
    let rest = &resolved[scheme_end + 3..];

    // authority（host[:port]）到第一个 '/' '?' '#' 为止
    let auth_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let mut authority = &rest[..auth_end];
    let remainder = &rest[auth_end..];

    // 去除 userinfo（user:pass@host）
    if let Some(at) = authority.rfind('@') {
        authority = &authority[at + 1..];
    }
    if authority.is_empty() {
        return Err(format!("Malformed URL: {}", url_str));
    }

    // host[:port]：仅当冒号后全为数字时视为端口
    let (host, port) = match authority.rfind(':') {
        Some(i)
            if i + 1 < authority.len()
                && authority[i + 1..].chars().all(|c| c.is_ascii_digit()) =>
        {
            (authority[..i].to_string(), Some(&authority[i + 1..]))
        }
        _ => (authority.to_string(), None),
    };

    // origin：对齐 Kotlin JsURL（port > 0 时拼接端口）
    let origin = match port {
        Some(p) => format!("{}://{}:{}", scheme, host, p),
        None => format!("{}://{}", scheme, host),
    };

    // path 与 query（均截断到 fragment '#' 前）
    let (raw_path, raw_query) = match remainder.find('?') {
        Some(i) => (&remainder[..i], Some(&remainder[i + 1..])),
        None => (remainder, None),
    };
    let pathname = raw_path.split('#').next().unwrap_or("").to_string();
    let query = raw_query.map(|q| q.split('#').next().unwrap_or(""));

    // searchParams：对齐 Kotlin JsURL — 仅收集含 '=' 的键值对，值做 URL 解码
    let search_params = query.map(|q| {
        q.split('&')
            .filter_map(|pair| {
                let mut it = pair.splitn(2, '=');
                let key = it.next()?.to_string();
                let value = it.next()?;
                Some((key, url_decode_java(value)))
            })
            .collect()
    });

    Ok(UrlParts {
        host,
        origin,
        pathname,
        search_params,
    })
}

/// 相对 URL 基于 baseUrl 解析为绝对 URL（对齐 java.net.URL(base, url) 行为）
fn resolve_url(url_str: &str, base_url: &str) -> Result<String, String> {
    // 绝对 URL 直接使用
    if url_str.contains("://") {
        return Ok(url_str.to_string());
    }
    if base_url.is_empty() {
        return Err(format!("Malformed URL: {}", url_str));
    }

    let scheme_end = base_url
        .find("://")
        .ok_or_else(|| format!("Malformed base URL: {}", base_url))?;
    let scheme = &base_url[..scheme_end];
    let rest = &base_url[scheme_end + 3..];

    // 协议相对：//host/path
    if url_str.starts_with("//") {
        return Ok(format!("{}:{}", scheme, url_str));
    }

    let auth_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..auth_end];

    // 绝对路径：/path
    if url_str.starts_with('/') {
        return Ok(format!("{}://{}{}", scheme, authority, url_str));
    }

    // 仅 query：?a=b → 保留 base 的 path
    if url_str.starts_with('?') {
        let base_path = rest[..rest.find('?').unwrap_or(rest.len())]
            .split('#')
            .next()
            .unwrap_or("");
        return Ok(format!(
            "{}://{}{}{}",
            scheme, authority, base_path, url_str
        ));
    }

    // 相对路径：拼接 base 的目录部分（对齐 java.net.URL 去掉末段文件名）
    let base_tail = &rest[auth_end..];
    let base_path = base_tail[..base_tail.find('?').unwrap_or(base_tail.len())]
        .split('#')
        .next()
        .unwrap_or("");
    let dir = match base_path.rfind('/') {
        Some(i) => &base_path[..=i],
        None => "/",
    };
    Ok(format!("{}://{}{}{}", scheme, authority, dir, url_str))
}

/// Java `URLDecoder.decode(s, "UTF-8")` 语义：%XX 解码且 '+' → 空格
///
/// 手写实现（不依赖 percent-encoding crate，保证非 quickjs 构建可编译）；
/// 非法 %XX 序列原样保留，最终按 UTF-8 lossy 转字符串。
fn url_decode_java(input: &str) -> String {
    fn hex_digit(b: u8) -> Option<u8> {
        match b {
            b'0'..=b'9' => Some(b - b'0'),
            b'a'..=b'f' => Some(b - b'a' + 10),
            b'A'..=b'F' => Some(b - b'A' + 10),
            _ => None,
        }
    }

    let bytes = input.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            b'%' if i + 2 < bytes.len() => {
                match (hex_digit(bytes[i + 1]), hex_digit(bytes[i + 2])) {
                    (Some(h), Some(l)) => {
                        out.push(h * 16 + l);
                        i += 3;
                    }
                    _ => {
                        out.push(b'%');
                        i += 1;
                    }
                }
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// logType - 输出类型信息
///
/// 对应 Kotlin: `logType(any)` -> log(any.javaClass.name)
/// 在 Rust 侧返回值的类型描述
pub fn log_type(value: &str) -> String {
    let type_desc = if value.is_empty() {
        "null"
    } else if value.parse::<i64>().is_ok() {
        "java.lang.Long"
    } else if value.parse::<f64>().is_ok() {
        "java.lang.Double"
    } else if value == "true" || value == "false" {
        "java.lang.Boolean"
    } else if value.starts_with('{') || value.starts_with('[') {
        "org.json.JSONObject"
    } else {
        "java.lang.String"
    };
    eprintln!("[LOG_TYPE] {}", type_desc);
    type_desc.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_get_source_empty() {
        assert_eq!(get_source(""), "null");
    }

    #[test]
    fn test_get_source_with_url() {
        let json = get_source("https://example.com");
        let parsed: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed["bookSourceUrl"], "https://example.com");
    }

    #[test]
    fn test_get_tag() {
        assert_eq!(get_tag(""), "null");
        assert_eq!(get_tag("myTag"), "myTag");
    }

    #[test]
    fn test_to_url_no_query() {
        assert_eq!(to_url("https://a.com/path", ""), "https://a.com/path");
    }

    #[test]
    fn test_to_url_with_query() {
        assert_eq!(
            to_url("https://a.com/path", "key=val"),
            "https://a.com/path?key=val"
        );
        assert_eq!(
            to_url("https://a.com/path?x=1", "key=val"),
            "https://a.com/path?x=1&key=val"
        );
    }

    #[test]
    fn test_toast() {
        // [天脉漫画修正 | 2026-09-26] 返回空串对齐上游 Unit→null（返回消息
        // 文本曾致 URL 选项 js 把 URL 改写成提示文案 → 裸 builder error）
        let result = toast("hello");
        assert_eq!(result, "");
    }

    #[test]
    fn test_long_toast() {
        let result = long_toast("长提示内容");
        assert_eq!(result, "");
    }

    #[test]
    fn test_parse_js_url_full() {
        let parts = parse_js_url("https://ex.com:8080/a/b?x=1&y=%E4%B8%AD", "").unwrap();
        assert_eq!(parts.host, "ex.com");
        assert_eq!(parts.origin, "https://ex.com:8080");
        assert_eq!(parts.pathname, "/a/b");
        let params = parts.search_params.unwrap();
        assert_eq!(
            params,
            vec![("x".into(), "1".into()), ("y".into(), "中".into())]
        );
    }

    #[test]
    fn test_parse_js_url_no_port_no_query() {
        let parts = parse_js_url("http://ex.com/path/to.html", "").unwrap();
        assert_eq!(parts.host, "ex.com");
        assert_eq!(parts.origin, "http://ex.com");
        assert_eq!(parts.pathname, "/path/to.html");
        assert!(parts.search_params.is_none());
    }

    #[test]
    fn test_parse_js_url_relative_base() {
        // 相对路径：取 base 目录部分拼接
        let parts = parse_js_url("c.html", "https://ex.com/a/b.html").unwrap();
        assert_eq!(parts.pathname, "/a/c.html");
        assert_eq!(parts.host, "ex.com");

        // 绝对路径：替换整个 path
        let parts = parse_js_url("/c", "https://ex.com/a/b.html").unwrap();
        assert_eq!(parts.pathname, "/c");

        // 仅 query：保留 base path
        let parts = parse_js_url("?k=v", "https://ex.com/a/b.html").unwrap();
        assert_eq!(parts.pathname, "/a/b.html");
        assert_eq!(parts.search_params.unwrap(), vec![("k".into(), "v".into())]);
    }

    #[test]
    fn test_parse_js_url_plus_and_userinfo() {
        // '+' 解码为空格（Java URLDecoder 语义），userinfo 被剥离
        let parts = parse_js_url("http://user:pw@ex.com/p?q=a+b", "").unwrap();
        assert_eq!(parts.host, "ex.com");
        assert_eq!(
            parts.search_params.unwrap(),
            vec![("q".into(), "a b".into())]
        );
    }

    #[test]
    fn test_parse_js_url_invalid() {
        assert!(parse_js_url("not-a-url", "").is_err());
        assert!(parse_js_url("https://", "").is_err());
    }

    #[test]
    fn test_log_type() {
        assert_eq!(log_type(""), "null");
        assert_eq!(log_type("123"), "java.lang.Long");
        assert_eq!(log_type("3.14"), "java.lang.Double");
        assert_eq!(log_type("true"), "java.lang.Boolean");
        assert_eq!(log_type("{\"a\":1}"), "org.json.JSONObject");
        assert_eq!(log_type("hello"), "java.lang.String");
    }
}
