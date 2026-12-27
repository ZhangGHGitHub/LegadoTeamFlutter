//! JS 宿主 `java.ajax` 网页编码识别回归（quickjs 档，步骤 5 第二轮·项二）
//!
//! 对齐点：
//! - 第四级自动探测改 `chardetng`（与主流程 `legado-fetcher`
//!   `web_book::decode_detected_or_lossy` 同语义）：Big5/Shift_JIS/EUC-JP/
//!   EUC-KR 等**无任何声明**（无 header charset、无 HTML meta）的编码页
//!   应正确还原正文；
//! - 解码入口剥离前导 UTF-8 BOM（EF BB BF，对齐上游
//!   `Utf8BomUtils.removeUTF8BOM`）：**两条路径**都要生效——
//!   1. 脚本请求路径：`legado-js` `network::decode_web_response`（经
//!      `java.ajax` 端到端）；
//!   2. 主流程解码入口：`legado-parser` `AnalyzeUrl::decode_response_bytes`
//!      （直接调用；此前 BOM 只在第四级自动探测处理，声明编码解码时
//!      BOM 字符会残留在结果中）。
//!
//! Mock：本地回环 HTTP/1.1 服务（模式同 `java_ajax_analyze_url.rs`），
//! 无外网依赖、不加 `#[ignore]`。

#![cfg(feature = "quickjs")]

use std::io::{Read, Write};
use std::net::SocketAddr;

use legado_js::engine::{JsEngine, QuickJsEngine};
use legado_js::host_api::current_source;
use legado_js::sandbox::SandboxConfig;
use legado_parser::AnalyzeUrl;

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

/// 长样本：探测（chardetng 统计模型）需要足够文本量才稳定，样本刻意偏长
const BIG5_TEXT: &str = "第一章 蕭炎崛起：斗氣大陸之上，強者如雲、萬族林立。加瑪帝國邊陲的小村庄裡，走出一名聞名大陸的斗者。他曾經是萬年難遇的天才，卻因緣故跌落為被人唾棄的廢物；憑藉堅毅的性子與機緣巧合，他重新崛起，一步步踏上大陸巔峰，成為舉世無雙的斗帝，書寫屬於自己的傳奇史詩。多年以後，人們仍舊記得那個從村落走出的少年，以及他曾經走過的每一段崎嶇道路。";

const SJIS_TEXT: &str = "第一章 はじまり：春の朝、校門の前に立つと、桜の花びらが風に舞って降り注ぐ。新しい学期が始まり、教室にもう一人の転校生が加わった。彼女は静かに微笑みながら自己紹介し、教室には温かい拍手が起こった。放課後、彼女は彼に誘われて学校の裏山へ出かけ、二人は小さな泉のそばに腰をおろした。風が木々を通じて通り抜け、葉々がささやき合っているようだった。遠くから鈴の音が聞こえ、二人は立ち止まって話題を見つめた。";

const EUCJP_TEXT: &str = SJIS_TEXT;

const EUCKR_TEXT: &str = "제1장 시작: 봄날 아침 학교 정문에 서면 벚꽃잎이 바람에 흔들리며 떨어진다. 새 학기가 시작되고 교실에 한 명의 전학생이 더 왔다. 그녀는 조용히 웃으며 자신을 소개했고, 교실 안에는 따뜻한 박수가 터졌다. 수업이 끝난 뒤 그녀는 그와 함께 학교 뒤쪽 언덕으로 나섰고, 두 사람은 작은 샘 옆에 자리를 잡았다. 바람이 나무들을 통해 통과하며 잎사귀들이 속삭이는 듯했다. 멀리서 방울 소리가 들렸고, 두 사람은 멈춰 서서 소리가 나는 쪽을 바라보았다.";

/// 本地回环服务：按路径返回各编码字节页（**无** header charset、**无**
/// HTML meta——纯第四级探测场景）；`/bom` 返回 UTF-8 BOM + 正文
fn spawn_encoding_server(max_conns: usize) -> SocketAddr {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind 127.0.0.1:0");
    let addr = listener.local_addr().expect("local_addr");

    let (big5_body, _, big5_err) = encoding_rs::BIG5.encode(BIG5_TEXT);
    assert!(!big5_err, "样本含 Big5 不可编码字符（测试数据缺陷）");
    let (sjis_body, _, sjis_err) = encoding_rs::SHIFT_JIS.encode(SJIS_TEXT);
    assert!(!sjis_err, "样本含 Shift_JIS 不可编码字符（测试数据缺陷）");
    let (eucjp_body, _, eucjp_err) = encoding_rs::EUC_JP.encode(EUCJP_TEXT);
    assert!(!eucjp_err, "样本含 EUC-JP 不可编码字符（测试数据缺陷）");
    let (euckr_body, _, euckr_err) = encoding_rs::EUC_KR.encode(EUCKR_TEXT);
    assert!(!euckr_err, "样本含 EUC-KR 不可编码字符（测试数据缺陷）");

    let mut bom_body = vec![0xEF, 0xBB, 0xBF];
    bom_body.extend_from_slice(BIG5_TEXT.as_bytes()); // 复用长文本的 UTF-8 形态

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
            let path = target.split('?').next().unwrap_or("/");
            // 刻意不带 charset 的 Content-Type + 纯文本正文（无 meta 可扫）
            // （Cow 借用语义 to_vec：循环内多次请求不 move）
            let body: Vec<u8> = match path {
                "/big5" => big5_body.to_vec(),
                "/sjis" => sjis_body.to_vec(),
                "/eucjp" => eucjp_body.to_vec(),
                "/euckr" => euckr_body.to_vec(),
                "/bom" => bom_body.clone(),
                _ => b"other".to_vec(),
            };
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = sock.write_all(resp.as_bytes());
            let _ = sock.write_all(&body);
            let _ = sock.flush();
        }
    });
    addr
}

/// 第四级探测：Big5/Shift_JIS/EUC-JP/EUC-KR 无声明编码页经 `java.ajax`
/// 正确还原正文（改前 `from_utf8_lossy` / 近似探测 → 乱码）
#[test]
fn java_ajax_undeclared_cjk_pages_decoded_via_detection() {
    let addr = spawn_encoding_server(8);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.encoding.detection", || {
        let cases = [
            ("/big5", BIG5_TEXT, "Big5"),
            ("/sjis", SJIS_TEXT, "Shift_JIS"),
            ("/eucjp", EUCJP_TEXT, "EUC-JP"),
            ("/euckr", EUCKR_TEXT, "EUC-KR"),
        ];
        for (path, expect, label) in cases {
            let script = format!(r#"java.ajax("http://{addr}{path}")"#);
            let out = JsEngine::eval(&engine, &script)
                .unwrap_or_else(|e| panic!("{label} 页请求失败: {e}"));
            assert_eq!(out, expect, "{label} 无声明编码页应由第四级探测正确解码");
        }
    });
}

/// 脚本请求路径 BOM：UTF-8 BOM 页经 `java.ajax` 解码后不得残留 U+FEFF
/// （入口 `strip_utf8_bom`；改前 BOM 字符会进入解码文本）
#[test]
fn java_ajax_utf8_bom_page_has_no_bom_char() {
    let addr = spawn_encoding_server(4);
    let engine = production_engine();
    current_source::with_current_source_tag("e2e.ajax.encoding.bom", || {
        let script = format!(r#"java.ajax("http://{addr}/bom")"#);
        let out = JsEngine::eval(&engine, &script).expect("BOM 页请求应成功");
        assert!(
            !out.contains('\u{feff}'),
            "解码结果不得残留 U+FEFF（BOM 应被剥离）；观测前 16 字: {:?}",
            out.chars().take(16).collect::<String>()
        );
        assert_eq!(out, BIG5_TEXT, "BOM 剥离后正文应逐字还原");
    });
}

/// 主流程解码入口 BOM：`AnalyzeUrl::decode_response_bytes` 对**声明编码**
/// 与**无声明**两路径都先剥 UTF-8 BOM（此前仅第四级自动探测处理 BOM，
/// 声明编码路径 BOM 字符残留——本用例锁定修复）
#[test]
fn analyze_url_decode_response_bytes_strips_utf8_bom() {
    let text = "带 BOM 的中文正文：步骤 5 第二轮对齐上游 Utf8BomUtils.removeUTF8BOM。";
    let mut bom_utf8 = vec![0xEF, 0xBB, 0xBF];
    bom_utf8.extend_from_slice(text.as_bytes());

    // 无声明（第四级探测）：BOM 剥离后按 UTF-8 还原
    assert_eq!(
        AnalyzeUrl::decode_response_bytes(&bom_utf8, None),
        text,
        "无声明 BOM 页应剥 BOM 后正确解码"
    );
    // 显式 UTF-8 声明：BOM 同样剥离
    assert_eq!(
        AnalyzeUrl::decode_response_bytes(&bom_utf8, Some("utf-8")),
        text,
        "显式 utf-8 声明的 BOM 页应剥 BOM 后正确解码"
    );
    // 显式非 UTF-8 声明（本轮修复点：声明编码路径此前不剥 BOM）
    let (gbk_body, _, gbk_err) = encoding_rs::GBK.encode(text);
    assert!(!gbk_err, "样本含 GBK 不可编码字符（测试数据缺陷）");
    let mut bom_gbk = vec![0xEF, 0xBB, 0xBF];
    bom_gbk.extend_from_slice(&gbk_body);
    assert_eq!(
        AnalyzeUrl::decode_response_bytes(&bom_gbk, Some("gbk")),
        text,
        "声明 gbk 的 BOM 页应剥 BOM 后按 GBK 正确解码（声明编码路径回归）"
    );
    // 无 BOM 回归：既有行为逐字不变
    assert_eq!(
        AnalyzeUrl::decode_response_bytes(text.as_bytes(), None),
        text,
        "无 BOM 页解码不得回归"
    );
    assert_eq!(
        AnalyzeUrl::decode_response_bytes(&gbk_body, Some("gbk")),
        text,
        "无 BOM 声明编码页解码不得回归"
    );
}
