//! JS 宿主 `java.ajaxTestAll` 回归（quickjs 档，步骤 5 第二轮·项三）
//!
//! 对齐点（上游 `JsExtensions.kt:219-234` + `AnalyzeUrl.kt` isTest 批量）：
//! - 参数 `(urls, timeout[, skipRateLimit])`：timeout 必填（缺失显式报错，
//!   上游无单参用法）；skipRateLimit 接受但不生效（我方脚本路径无限流器）；
//! - 每项走与 `java.ajax` **完全相同**的统一请求路径（`parse_analyze_url` →
//!   `prepare_request` → `send_plan_typed` → `finalize_response`）——URL 选项
//!   （dnsIp/headers/webView…）自动生效；
//! - 返回 JSON 数组（上游 `StrResponse` camelCase 形态）：`url`/`body`/
//!   `callTime`/`statusCode`；成功 `callTime` = 耗时 ms，失败 = 错误码
//!   （近似映射：超时 -2 / DNS -3 / 连接拒绝 -4 / 连接中断 -5 / 证书 -6 /
//!   其它 -7；集成测试只钉死可确定类别）；
//! - 并发维持 `AJAX_ALL_CONCURRENCY`（4），**返回顺序与入参一致**；
//! - 单项失败不中断批次（isTest=true 语义）。
//!
//! Mock：本地回环 HTTP/1.1 服务（模式同 `java_ajax_analyze_url.rs`）+
//! 已关闭端口（连接拒绝）+ `.invalid` 域名（确定性 DNS 失败），无外网依赖。

#![cfg(feature = "quickjs")]

use std::io::{Read, Write};
use std::net::SocketAddr;
use std::time::Duration;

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

/// 逐字节读到请求头 `\r\n\r\n`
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

/// 已关闭回环端口（连接拒绝 -4 场景）：绑定后立即释放，端口无人监听
fn closed_loopback_port() -> u16 {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
    let port = listener.local_addr().expect("local_addr").port();
    drop(listener);
    port
}

/// ajaxTestAll 专用回环服务：
/// - `/ok` → 200 `all-ok`（即时）
/// - `/slow` → 延迟 300ms 后 200 `slow-ok`（成功项 callTime > 0 断言）
/// - `/slow-timeout` → 延迟 2000ms 后 200（配合批量 timeout 800 → -2）
/// - `/echo-headers` → 200 `{"headers":{...}}`（回显请求头，键保持收到时大小写）
/// - `/notfound` → 404 `{"error":"not found"}`
/// - 其它 → 404
fn spawn_test_all_server(max_conns: usize) -> SocketAddr {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
    let addr = listener.local_addr().expect("local_addr");
    std::thread::spawn(move || {
        for stream in listener.incoming().take(max_conns) {
            let Ok(mut sock) = stream else { continue };
            let _ = sock.set_read_timeout(Some(std::time::Duration::from_secs(10)));
            let Some(head) = read_http_head(&mut sock) else {
                continue;
            };
            let mut lines = head.lines();
            let target = lines
                .next()
                .and_then(|line| line.split_whitespace().nth(1))
                .unwrap_or("/")
                .to_string();
            let path = target.split('?').next().unwrap_or("/").to_string();
            let headers: Vec<(String, String)> = lines
                .filter_map(|line| line.split_once(':'))
                .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
                .collect();
            let (status, body): (&str, String) = match path.as_str() {
                "/ok" => ("200 OK", "all-ok".to_string()),
                "/slow" => {
                    std::thread::sleep(Duration::from_millis(300));
                    ("200 OK", "slow-ok".to_string())
                }
                "/slow-timeout" => {
                    std::thread::sleep(Duration::from_millis(2000));
                    ("200 OK", "slow-timeout-ok".to_string())
                }
                "/echo-headers" => {
                    let map: serde_json::Map<String, serde_json::Value> = headers
                        .into_iter()
                        .map(|(k, v)| (k, serde_json::Value::String(v)))
                        .collect();
                    ("200 OK", serde_json::json!({ "headers": map }).to_string())
                }
                "/notfound" => (
                    "404 Not Found",
                    serde_json::json!({ "error": "not found" }).to_string(),
                ),
                _ => (
                    "404 Not Found",
                    serde_json::json!({ "error": "not found" }).to_string(),
                ),
            };
            let resp = format!(
                "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = sock.write_all(resp.as_bytes());
            let _ = sock.flush();
        }
    });
    addr
}

/// 混合列表：成功（即时/延迟）、DNS 失败（-3）、连接拒绝（-4）、404 项
/// （statusCode 404、成功路径 callTime ≥ 0）——**保序**且单项失败不中断批次
#[test]
fn ajax_test_all_mixed_results_codes_and_order() {
    let addr = spawn_test_all_server(12);
    let closed = closed_loopback_port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.mixed", || {
        let script = format!(
            r#"java.ajaxTestAll([
                "http://{addr}/ok",
                "http://{addr}/slow",
                "http://ajaxtestall-dns-script.invalid:81/x",
                "http://127.0.0.1:{closed}/x",
                "http://{addr}/notfound"
            ], 5000)"#
        );
        let out = JsEngine::eval(&engine, &script)
            .unwrap_or_else(|e| panic!("ajaxTestAll 混合批次不应抛 JS 异常: {e}"));
        let arr: Vec<serde_json::Value> = serde_json::from_str(&out)
            .unwrap_or_else(|e| panic!("应返回 JSON 数组（StrResponse 形态）: {out}（{e}）"));
        assert_eq!(arr.len(), 5, "返回条数应与入参一致；观测: {out}");

        // 保序：各项 url 与入参逐项对应
        assert!(
            arr[0]["url"].as_str().is_some_and(|u| u.contains("/ok")),
            "第 1 项 url 应为 /ok；观测: {out}"
        );
        assert!(
            arr[1]["url"].as_str().is_some_and(|u| u.contains("/slow")),
            "第 2 项 url 应为 /slow；观测: {out}"
        );
        assert!(
            arr[2]["url"]
                .as_str()
                .is_some_and(|u| u.contains("ajaxtestall-dns-script.invalid")),
            "第 3 项 url 应为 .invalid 域名；观测: {out}"
        );
        assert!(
            arr[3]["url"]
                .as_str()
                .is_some_and(|u| u.contains(&format!("127.0.0.1:{closed}"))),
            "第 4 项 url 应为已关闭端口；观测: {out}"
        );
        assert!(
            arr[4]["url"]
                .as_str()
                .is_some_and(|u| u.contains("/notfound")),
            "第 5 项 url 应为 /notfound；观测: {out}"
        );

        // 成功项（即时）：statusCode 200、正文还原、callTime ≥ 0
        assert_eq!(arr[0]["statusCode"], 200, "观测: {out}");
        assert_eq!(arr[0]["body"], "all-ok", "观测: {out}");
        assert!(
            arr[0]["callTime"].as_i64().is_some_and(|t| t >= 0),
            "成功项 callTime 应为耗时 ms（≥0）；观测: {out}"
        );
        // 成功项（延迟 300ms）：callTime > 0
        assert_eq!(arr[1]["statusCode"], 200, "观测: {out}");
        assert_eq!(arr[1]["body"], "slow-ok", "观测: {out}");
        assert!(
            arr[1]["callTime"].as_i64().is_some_and(|t| t > 0),
            "延迟成功项 callTime 应 > 0；观测: {out}"
        );
        // DNS 失败：错误码 -3（近似映射）、无 HTTP 响应
        assert_eq!(
            arr[2]["callTime"], -3,
            "DNS 解析失败应归类 -3；观测 item[2]: {}",
            arr[2]
        );
        assert_eq!(arr[2]["statusCode"], 0, "观测: {out}");
        // 连接拒绝：错误码 -4
        assert_eq!(
            arr[3]["callTime"], -4,
            "连接拒绝应归类 -4；观测 item[3]: {}",
            arr[3]
        );
        assert_eq!(arr[3]["statusCode"], 0, "观测: {out}");
        // 404 项：成功路径（状态码保留）、正文为响应体
        assert_eq!(arr[4]["statusCode"], 404, "观测: {out}");
        assert!(
            arr[4]["body"]
                .as_str()
                .is_some_and(|b| b.contains("not found")),
            "404 项 body 应为响应体；观测: {out}"
        );
        assert!(
            arr[4]["callTime"].as_i64().is_some_and(|t| t >= 0),
            "404 项走成功路径 callTime ≥ 0；观测: {out}"
        );
    });
}

/// 批量 timeout 生效：2000ms 延迟页 + timeout 800 → 超时项错误码 -2
/// （若无逐请求超时，该项会成功返回 200——本用例同时钉死 timeout 传导）
#[test]
fn ajax_test_all_timeout_applies_per_request() {
    let addr = spawn_test_all_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.timeout", || {
        let script = format!(r#"java.ajaxTestAll(["http://{addr}/slow-timeout"], 800)"#);
        let out = JsEngine::eval(&engine, &script)
            .unwrap_or_else(|e| panic!("ajaxTestAll 不应抛 JS 异常: {e}"));
        let arr: Vec<serde_json::Value> =
            serde_json::from_str(&out).unwrap_or_else(|e| panic!("应返回 JSON 数组: {out}（{e}）"));
        assert_eq!(arr.len(), 1, "观测: {out}");
        assert_eq!(
            arr[0]["callTime"], -2,
            "超时项应归类 -2（timeout 应传导到逐请求超时）；观测 item[0]: {}",
            arr[0]
        );
        assert_eq!(arr[0]["statusCode"], 0, "观测: {out}");
    });
}

/// 统一路径贯通：URL 选项 `dnsIp` 在 ajaxTestAll 项内生效
/// （`.invalid` 域名经 127.0.0.1 解析命中回环服务器，成功项）
#[test]
fn ajax_test_all_url_option_dns_ip_takes_effect() {
    let addr = spawn_test_all_server(4);
    let port = addr.port();
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.dnsip", || {
        let script = format!(
            r#"java.ajaxTestAll(["http://ajaxtestall-dnsip-script.invalid:{port}/ok,{{\"dnsIp\":\"127.0.0.1\"}}"], 5000)"#
        );
        let out = JsEngine::eval(&engine, &script)
            .unwrap_or_else(|e| panic!("ajaxTestAll 不应抛 JS 异常: {e}"));
        let arr: Vec<serde_json::Value> =
            serde_json::from_str(&out).unwrap_or_else(|e| panic!("应返回 JSON 数组: {out}（{e}）"));
        assert_eq!(arr.len(), 1, "观测: {out}");
        assert_eq!(
            arr[0]["statusCode"], 200,
            "dnsIp 选项应生效（.invalid 域名经自定义解析命中回环）；观测: {out}"
        );
        assert_eq!(arr[0]["body"], "all-ok", "观测: {out}");
        assert!(
            arr[0]["callTime"].as_i64().is_some_and(|t| t >= 0),
            "成功项 callTime ≥ 0；观测: {out}"
        );
    });
}

/// 统一路径贯通：URL 选项 `headers` 在 ajaxTestAll 项内生效
/// （回显服务器证实自定义头出网）
#[test]
fn ajax_test_all_url_option_headers_take_effect() {
    let addr = spawn_test_all_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.headers", || {
        let script = format!(
            r#"java.ajaxTestAll(["http://{addr}/echo-headers,{{\"headers\":{{\"X-Test-All\":\"v-all\"}}}}"], 5000)"#
        );
        let out = JsEngine::eval(&engine, &script)
            .unwrap_or_else(|e| panic!("ajaxTestAll 不应抛 JS 异常: {e}"));
        let arr: Vec<serde_json::Value> =
            serde_json::from_str(&out).unwrap_or_else(|e| panic!("应返回 JSON 数组: {out}（{e}）"));
        assert_eq!(arr.len(), 1, "观测: {out}");
        assert_eq!(arr[0]["statusCode"], 200, "观测: {out}");
        let echoed = arr[0]["body"]
            .as_str()
            .and_then(|b| serde_json::from_str::<serde_json::Value>(b).ok())
            .unwrap_or(serde_json::Value::Null);
        let headers = echoed["headers"].as_object().cloned().unwrap_or_default();
        let found = headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("x-test-all"))
            .map(|(_, v)| v.as_str().unwrap_or(""));
        assert_eq!(
            found,
            Some("v-all"),
            "headers 选项应生效（自定义头出网）；观测: {out}"
        );
    });
}

/// timeout 必填（上游无单参用法）：缺失显式报错；空数组/null 收敛 "[]"；
/// 三参调用（skipRateLimit=true）接受且不改变行为
#[test]
fn ajax_test_all_param_shapes() {
    let addr = spawn_test_all_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.params", || {
        // 缺 timeout → 显式报错
        let no_timeout = JsEngine::eval(&engine, r#"java.ajaxTestAll(["http://x/"])"#)
            .unwrap_or_else(|e| panic!("入参收敛不应抛 JS 异常: {e}"));
        assert!(
            no_timeout.contains("timeout 参数必填"),
            "缺 timeout 应显式报错；观测: {no_timeout}"
        );

        // 空数组 / null → "[]"（不发起任何请求）
        let empty = JsEngine::eval(&engine, "java.ajaxTestAll([], 5000)")
            .unwrap_or_else(|e| panic!("空数组入参不应抛 JS 异常: {e}"));
        assert_eq!(empty, "[]", "空数组应收敛为空列表；观测: {empty}");
        let null_out = JsEngine::eval(&engine, "java.ajaxTestAll(null, 5000)")
            .unwrap_or_else(|e| panic!("null 入参不应抛 JS 异常: {e}"));
        assert_eq!(null_out, "[]", "null 应收敛为空列表；观测: {null_out}");

        // 三参调用（skipRateLimit=true，接受但不生效）：行为与两参一致
        let ok_url = format!(r#"http://{addr}/ok"#);
        let three_args = JsEngine::eval(
            &engine,
            &format!(r#"java.ajaxTestAll(["{ok_url}"], 5000, true)"#),
        )
        .unwrap_or_else(|e| panic!("三参调用不应抛 JS 异常: {e}"));
        let arr: Vec<serde_json::Value> = serde_json::from_str(&three_args)
            .unwrap_or_else(|e| panic!("应返回 JSON 数组: {three_args}（{e}）"));
        assert_eq!(arr.len(), 1, "观测: {three_args}");
        assert_eq!(arr[0]["statusCode"], 200, "观测: {three_args}");
        assert_eq!(arr[0]["body"], "all-ok", "观测: {three_args}");
    });
}

/// 独立审查建议 2（2026-12-27）：第三参**显式 null** 与不传一样按 false
/// 处理（原版把 null 当 false）。rquickjs `Opt<bool>` 只认 undefined、不认
/// 显式 null——改前 `java.ajaxTestAll(urls, 5000, null)` 在参数转换时抛
/// 脚本异常；现改 `RhinoOptBool`（与 timeout 的 RhinoOptLong 同型：
/// 缺失/null/undefined → None → 按 false）。
#[test]
fn ajax_test_all_explicit_null_skip_rate_limit_treated_as_false() {
    let addr = spawn_test_all_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajaxtestall.null3rd", || {
        let ok_url = format!(r#"http://{addr}/ok"#);
        let out = JsEngine::eval(
            &engine,
            &format!(r#"java.ajaxTestAll(["{ok_url}"], 5000, null)"#),
        )
        .unwrap_or_else(|e| panic!("第三参显式 null 不应抛 JS 异常（应按 false 处理）: {e}"));
        let arr: Vec<serde_json::Value> =
            serde_json::from_str(&out).unwrap_or_else(|e| panic!("应返回 JSON 数组: {out}（{e}）"));
        assert_eq!(arr.len(), 1, "观测: {out}");
        assert_eq!(arr[0]["statusCode"], 200, "观测: {out}");
        assert_eq!(arr[0]["body"], "all-ok", "观测: {out}");
        assert!(
            arr[0]["callTime"].as_i64().is_some_and(|t| t >= 0),
            "成功项 callTime ≥ 0；观测: {out}"
        );
    });
}
