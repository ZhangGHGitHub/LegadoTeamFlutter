//! JS 宿主 `java.ajax`/`java.connect` 对齐 `AnalyzeUrl` 语义回归（quickjs 档）
//!
//! 批2b 对齐点（上游 `JsExtensions.kt:130-218` → `AnalyzeUrl.kt`）：
//! - URL 模板 `{{}}`/`@js:` 在当前书源 JS 上下文求值（可访问脚本全局）；
//! - 响应解码四级（显式 charset → Content-Type → HTML meta → 探测回退）；
//! - `url,{json}` 选项（charset/type/retry/proxy/followRedirects/bodyJs）生效。
//!
//! Mock：本地回环 HTTP/1.1 单线程服务（`std::TcpListener`，模式同
//! `java_ajax_call_timeout.rs`），无外网依赖、不加 `#[ignore]`。

#![cfg(feature = "quickjs")]

use std::io::{Read, Write};
use std::net::SocketAddr;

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

/// 逐字节读到请求头 `\r\n\r\n`（GET 无 body，本 mock 够用）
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

/// 本地回环服务：
/// - `/gbk*` / `/connect-gbk*` → GBK 页面（`<meta charset="gbk">`，无 header charset）
/// - 其余 → 回显请求目标路径（`text/plain`），用于断言模板求值结果
fn spawn_loopback_server(max_conns: usize) -> SocketAddr {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
    let addr = listener.local_addr().expect("local_addr");
    let html = "<html><head><meta charset=\"gbk\"></head><body>目录章节：中文测试</body></html>";
    let (gbk_bytes, _, _) = encoding_rs::GBK.encode(html);
    let gbk_body = gbk_bytes.into_owned();
    std::thread::spawn(move || {
        for stream in listener.incoming().take(max_conns) {
            let Ok(mut sock) = stream else { continue };
            let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
            let Some(head) = read_http_head(&mut sock) else {
                continue;
            };
            let target = head
                .lines()
                .next()
                .and_then(|line| line.split_whitespace().nth(1))
                .unwrap_or("/");
            let (content_type, body): (&str, Vec<u8>) =
                if target.starts_with("/gbk") || target.starts_with("/connect-gbk") {
                    ("text/html", gbk_body.clone())
                } else {
                    ("text/plain", target.as_bytes().to_vec())
                };
            let resp_head = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = sock.write_all(resp_head.as_bytes());
            let _ = sock.write_all(&body);
            let _ = sock.flush();
        }
    });
    addr
}

/// `java.ajax` 模板求值在当前 QuickJS 上下文进行：脚本全局 `__token` /
/// `__host` 对 `{{}}` 与 `@js:` 可见（对齐上游 AnalyzeUrl.evalJS）。
#[test]
fn java_ajax_url_templates_evaluate_in_current_context() {
    let addr = spawn_loopback_server(8);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.java.ajax.analyze-url.template", || {
        let script = format!(
            r#"
            globalThis.__host = "http://{addr}";
            globalThis.__token = "T-42";
            var a = java.ajax(__host + "/echo?t={{{{__token}}}}");
            var b = java.ajax("@js:__host + '/echo?from=js'");
            JSON.stringify([a, b]);
            "#
        );
        let out = JsEngine::eval(&engine, &script).expect("java.ajax 模板用例执行失败");
        let arr: Vec<String> = serde_json::from_str(&out).expect("结果应为 JSON 数组");
        assert_eq!(arr.len(), 2, "应返回两个响应体: {out}");
        assert_eq!(arr[0], "/echo?t=T-42", "{{{{__token}}}} 应在当前上下文求值");
        assert_eq!(arr[1], "/echo?from=js", "@js: 整段 URL 应在当前上下文求值");
    });
}

/// `java.ajax` 对无 header charset 的 GBK 页面按 `<meta charset="gbk">` 解码
#[test]
fn java_ajax_gbk_meta_page_decoded_via_bridge() {
    let addr = spawn_loopback_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.java.ajax.analyze-url.gbk", || {
        let script = format!(r#"java.ajax("http://{addr}/gbk")"#);
        let out = JsEngine::eval(&engine, &script).expect("GBK meta 用例执行失败");
        assert!(
            out.contains("目录章节") && out.contains("中文测试"),
            "GBK meta 页面应正确解码为中文: {out}"
        );
    });
}

/// `java.connect` 同样经 AnalyzeUrl：`url,{"charset":"gbk"}` 选项生效
#[test]
fn java_connect_url_option_charset_gbk_decoded() {
    let addr = spawn_loopback_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.java.connect.analyze-url.charset", || {
        let script =
            format!(r#"java.connect('http://{addr}/connect-gbk,{{"charset":"gbk"}}').body()"#);
        let out = JsEngine::eval(&engine, &script).expect("connect charset 用例执行失败");
        assert!(
            out.contains("目录章节") && out.contains("中文测试"),
            "connect URL 选项 charset=gbk 应正确解码: {out}"
        );
    });
}
