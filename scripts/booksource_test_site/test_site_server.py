#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Legado 重构项目 —— 书源网络功能验收测试网站（仅用 Python 标准库）。

用途：
    为模拟器/设备上的书源网络功能验收提供完全可控的本地站点：
    搜索结果页（UTF-8 / GBK-meta / GBK-无声明）、书籍详情页、目录页、
    正文页、必须执行网页脚本才显示内容的页面（WebView/webJs 验证）、
    前 N 次请求返回 503 的可配置重试接口（失败重试验证）、
    回显收到的请求头的接口（请求头内容/代理伪头剔除验证）、
    慢响应接口（等待时间验证），以及内置「HTTP 代理模式」
    （proxy 选项验证，仅支持 http 明文代理）。

    配套测试书源模板在 sources/ 目录（占位符 __HOST__ / __PORT__），
    可用 gen_book_sources.py 生成本机地址版本；本服务器也会在
    /sources.json 按请求 Host 动态生成全部书源（供应用「导入网址」）。

端点一览（详见同目录 README.md）：
    /                      端点索引页
    /search/utf8?q=        UTF-8 搜索页（响应头声明 charset=utf-8）
    /search/gbk?q=         GBK 搜索页（响应头不声明编码，页内 meta charset=gbk）
    /search/gbk-bare?q=    GBK 搜索页（响应头与页内均无任何编码声明，靠统计探测）
    /search/bodyjs?q=      搜索页（标题含 QA-BODY-MARK 标记，供 bodyJs 替换验证）
    /book/1.html /book/2.html          书籍详情页（UTF-8）
    /toc/1.html /toc/2.html            目录页（UTF-8）
    /chapter/1..3.html                正文页（UTF-8）
    /webjs/search?q=       搜索页：书籍列表由页面脚本延时写入（直接请求为空）
    /webjs/book1           详情页：书名/作者/简介由页面脚本延时写入（直接请求为空）
    /flaky/<kind>/<n>      kind=search|book：该路径前 n 次请求返回 503，之后返回正常页面
    /flaky/reset           重置全部失败计数器
    /echo/headers?q=       HTML 页：把收到的每个请求头渲染成一条「书籍」
    /echo/json             JSON：收到的全部请求头
    /jsapi/gbk-text        GBK 字节纯文本（无任何编码声明），供脚本 java.ajax 编码识别验证
    /jsapi/big5-text       Big5 字节纯文本（无任何编码声明），供脚本第四级探测验证
    /jsapi/sjis-text       Shift_JIS 字节纯文本（无任何编码声明），供脚本第四级探测验证
    /jsapi/flaky-text      文本：第 1 次请求 503，之后 200，供脚本重试验证
    /jsapi/echo            JSON：收到的全部请求头（供脚本自定义头透传验证）
    /slow/<秒>             延迟指定秒数后返回 UTF-8 搜索页（0..30 秒，越界夹取）
    /qa/<任意>             书源 bookSourceUrl 占位页（恒 200，便于书源校验通过）
    /sources.json          按请求 Host 动态替换占位符后的全部书源 JSON 数组

代理模式（无需额外端口）：
    请求行为绝对形式 URI（如 `GET http://host/path HTTP/1.1`）时按正向代理处理：
    - 目标主机以 `.invalid` 结尾（QA 专用不可解析测试域）→ 回环到本站处理，
      并注入请求头 `X-QA-Via-Proxy: 1` 作为「经过代理」标记；
    - 其它主机 → 尽力转发（仅 http；https/CONNECT 不支持，返回 501）。

运行：
    python -X utf8 test_site_server.py --port 18931 [--bind 0.0.0.0]

    默认绑定 0.0.0.0，使模拟器/局域网设备可经本机局域网地址访问。
    所有请求与特殊事件（代理模式/失败重试/慢响应）打印到 stdout，
    建议重定向到日志文件留证。Ctrl+C 退出。
"""
from __future__ import annotations

import argparse
import html
import http.client
import json
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent
SOURCES_DIR = HERE / "sources"
DEFAULT_PORT = 18931

# ============================================================
# 失败计数器（/flaky/<kind>/<n> 与 /jsapi/flaky-text 共用）
# ============================================================
_FLAKY_LOCK = threading.Lock()
_FLAKY_COUNTERS: dict[str, int] = {}


def flaky_should_fail(path: str, n: int) -> bool:
    """该路径累计第几次的判定：前 n 次返回 True（应失败），之后 False。"""
    with _FLAKY_LOCK:
        seen = _FLAKY_COUNTERS.get(path, 0)
        _FLAKY_COUNTERS[path] = seen + 1
    return seen < n


def flaky_reset_all() -> int:
    with _FLAKY_LOCK:
        count = len(_FLAKY_COUNTERS)
        _FLAKY_COUNTERS.clear()
    return count


def detect_lan_ip() -> str:
    """尽力探测本机局域网 IPv4（UDP connect 不实际发包）。失败回 127.0.0.1。"""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("223.5.5.5", 80))
        return str(s.getsockname()[0])
    except OSError:
        try:
            return socket.gethostbyname(socket.gethostname())
        except OSError:
            return "127.0.0.1"
    finally:
        s.close()


# ============================================================
# 页面内容构造
# ============================================================
BOOKS = [
    ("QA测试书一", "QA作者甲", "/book/1.html"),
    ("QA测试书二", "QA作者乙", "/book/2.html"),
]


def _esc(s: str) -> str:
    return html.escape(s, quote=True)


def _book_entry(title: str, author: str, href: str, single_quotes: bool = False) -> str:
    """一条 class.book 搜索结果。href 默认双引号属性；
    href 内含双引号（URL 选项 JSON）时须传 single_quotes=True 改用单引号属性。"""
    q = "'" if single_quotes else '"'
    return (
        f'<div class="book">'
        f'<a class="title" href={q}{href}{q}>{_esc(title)}</a>'
        f'<span class="author">{_esc(author)}</span>'
        f"</div>"
    )


def search_page_html(keyword: str = "", books=None, extra_note: str = "",
                     meta_charset: str | None = "utf-8") -> str:
    books = books if books is not None else BOOKS
    if meta_charset:
        head_meta = f'<meta charset="{meta_charset}">'
    else:
        head_meta = ""
    parts = [
        "<!DOCTYPE html>",
        f'<html><head>{head_meta}<title>QA搜索页</title></head>',
        "<body>",
        "<h1>QA搜索页</h1>",
    ]
    if extra_note:
        parts.append(f"<p>{_esc(extra_note)}</p>")
    if keyword:
        parts.append(f"<p>关键词：{_esc(keyword)}</p>")
    parts.extend(_book_entry(t, a, h) for t, a, h in books)
    parts.append("</body></html>")
    return "\n".join(parts)


def gbk_meta_page_html(keyword: str = "") -> str:
    """GBK 搜索页：响应头不声明编码，页内 meta charset=gbk（编码识别第 3 级）。"""
    return search_page_html(keyword, meta_charset="gbk",
                            extra_note="GBK-meta 页：响应头无编码声明，页内 meta 声明 gbk")


def gbk_bare_page_html(keyword: str = "") -> str:
    """GBK 搜索页：响应头与页内均无编码声明（编码识别第 4 级统计探测）。
    附较长纯中文文本提高探测命中率。"""
    body = search_page_html(keyword, meta_charset=None,
                            extra_note="GBK-bare 页：无任何编码声明，依赖统计探测")
    filler = "中文编码探测填充文本。" * 30
    return body.replace("</body>", f"<p>{filler}</p></body>")


def bodyjs_page_html() -> str:
    """bodyJs 验证页：标题含 QA-BODY-MARK 标记，书源 bodyJs 应将其替换。"""
    return search_page_html(
        books=[
            ("QA-BODY-MARK测试书一", "QA作者甲", "/book/1.html"),
            ("QA-BODY-MARK测试书二", "QA作者乙", "/book/2.html"),
        ],
        extra_note="bodyJs 验证页：书名中的 QA-BODY-MARK 应被书源 bodyJs 替换为 QA-BODYJS-OK",
    )


def flaky_search_page() -> str:
    """重试验证搜索页（/flaky/search/<n> 成功后的响应体）。
    书二的详情 href 内嵌 URL 选项 retry=2（单引号属性包裹 JSON），
    用于验证详情路径（主流程）的失败重试。"""
    entries = [
        _book_entry("QA重试书一", "QA作者甲", "/book/1.html"),
        # 单引号属性：属性值内含双引号的 URL 选项 JSON
        _book_entry(
            "QA重试书二",
            "QA作者乙",
            '/flaky/book/2,{"retry":2}',
            single_quotes=True,
        ),
    ]
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA重试搜索页</title></head>',
            "<body>",
            "<h1>QA重试搜索页</h1>",
            "<p>书二详情 URL 内嵌 retry 选项：前两次请求 503，第三次应成功。</p>",
            *entries,
            "</body></html>",
        ]
    )


def flaky_book_page() -> str:
    return book_page_html("QA重试书二", "QA作者乙", "重试验证用书籍详情（/flaky/book 成功后返回）。", "/toc/2.html")


def book_page_html(name: str, author: str, intro: str, toc_href: str) -> str:
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA书籍详情</title></head>',
            "<body>",
            f'<div class="name">{_esc(name)}</div>',
            f'<div class="author">{_esc(author)}</div>',
            f'<div class="intro">{_esc(intro)}</div>',
            f'<a class="toc" href="{toc_href}">目录</a>',
            "</body></html>",
        ]
    )


def toc_page_html(chapters) -> str:
    items = "\n".join(
        f'<li><a href="{href}">{_esc(title)}</a></li>' for title, href in chapters
    )
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA目录页</title></head>',
            "<body>",
            f'<ul id="list">\n{items}\n</ul>',
            "</body></html>",
        ]
    )


def chapter_page_html(chapter_no: int, para_count: int = 2) -> str:
    paras = "\n".join(
        f"<p>QA正文标记-章节{chapter_no}-段落{i}。这是用于验收的测试正文，内容可控、可判定。</p>"
        for i in range(1, para_count + 1)
    )
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA正文页</title></head>',
            f"<body><h1>第{chapter_no}章 QA正文标记</h1>",
            f'<div id="content">\n{paras}\n</div>',
            "</body></html>",
        ]
    )


# WebView 专用页：直接请求拿不到内容，脚本延时写入。
WEBJS_SEARCH_JS = """
setTimeout(function () {
  var kw = '';
  var m = location.search.match(/[?&]q=([^&]*)/);
  if (m) { try { kw = decodeURIComponent(m[1]); } catch (e) { kw = m[1]; } }
  var opt = '{"webView":true,"webJs":"document.documentElement.outerHTML","webViewDelayTime":1200}';
  // 标记字符串拆分拼接：直接请求本页时原始 HTML 中不出现完整渲染标记
  var n1 = 'WebView渲染' + '书一·';
  var n2 = 'WebView渲染' + '书二·';
  var a1 = 'QA作者' + '甲';
  var a2 = 'QA作者' + '乙';
  document.getElementById('qa-results').innerHTML =
    '<div class="book"><a class="title" href="/book/1.html">' + n1 + kw + '</a><span class="author">' + a1 + '</span></div>' +
    '<div class="book"><a class="title" href="/webjs/book1,' + opt.replace(/"/g, '&quot;') + '">' + n2 + kw + '</a><span class="author">' + a2 + '</span></div>';
}, 400);
"""

WEBJS_SEARCH_HTML = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>QA WebView 搜索页</title></head>
<body>
<h1>QA WebView 搜索页（脚本渲染）</h1>
<p>直接请求本页只能看到空的 #qa-results 容器；书籍列表由页面脚本在加载后延时写入。</p>
<div id="qa-results"></div>
<script>__JS__</script>
</body></html>""".replace("__JS__", WEBJS_SEARCH_JS.strip())

WEBJS_BOOK_JS = """
setTimeout(function () {
  // 标记字符串拆分拼接：直接请求本页时原始 HTML 中不出现完整渲染标记
  document.getElementById('qa-book-detail').innerHTML =
    '<div class="name">' + 'WebView渲染书' + '二' + '</div>' +
    '<div class="author">' + 'QA作者' + '乙' + '</div>' +
    '<div class="intro">' + '本页书名/作者/简介由脚本渲染，须经 WebView 与 webJs 才能取到。' + '</div>' +
    '<a class="toc" href="/toc/2.html">目录</a>';
}, 400);
"""

WEBJS_BOOK_HTML = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>QA WebView 书籍详情</title></head>
<body>
<h1>QA WebView 书籍详情页（脚本渲染）</h1>
<p>直接请求本页拿不到书名；详情由页面脚本在加载后延时写入。</p>
<div id="qa-book-detail"></div>
<script>__JS__</script>
</body></html>""".replace("__JS__", WEBJS_BOOK_JS.strip())

# /jsapi/gbk-text：GBK 字节纯文本，无任何编码声明（响应头无 charset、无 meta）。
JSAPI_GBK_TEXT = "中文编码识别一致性测试文本。书源脚本内直接发起的网络请求应与主流程使用同一解码链。" * 6
# /jsapi/big5-text：Big5 字节纯文本（繁体中文），无任何编码声明（步骤 5 第二轮：
# 第四级统计探测 Big5 页验证）。文本刻意偏长——探测对短文本可能误判。
JSAPI_BIG5_TEXT = "中文編碼識別一致性測試文本。書源腳本內直接發起的網絡請求應與主流程使用同一解碼鏈，第四級統計探測應能正確還原 Big5 繁體中文頁面的正文內容。" * 6
# /jsapi/sjis-text：Shift_JIS 字节纯文本（日文），无任何编码声明（同上验证）。
JSAPI_SJIS_TEXT = "文字エンコード識別一貫性テスト文書。書源スクリプト内の直接リクエストはメインフローと同じデコードチェーンを使うべきで、第四級統計検出は Shift_JIS 日本語ページの本文を正しく復元できるはずだ。" * 6

FLAKY_FAIL_BODY = "QA-FLAKY-FAIL"
FLAKY_OK_BODY = "QA-FLAKY-OK-重试成功"


def echo_headers_html(pairs) -> str:
    entries = "\n".join(
        _book_entry(f"{name}: {value}", "QA请求头回显", "/book/1.html")
        for name, value in pairs
    )
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA请求头回显</title></head>',
            "<body>",
            "<h1>QA请求头回显</h1>",
            f"<p>服务器收到的每个请求头渲染为一条书籍（共 {len(pairs)} 条）。</p>",
            entries,
            "</body></html>",
        ]
    )


def index_html() -> str:
    rows = [
        ("/search/utf8?q=", "UTF-8 搜索页（响应头声明 charset）"),
        ("/search/gbk?q=", "GBK 搜索页（头不声明，meta 声明 gbk）"),
        ("/search/gbk-bare?q=", "GBK 搜索页（无任何声明，统计探测）"),
        ("/search/bodyjs?q=", "搜索页（标题含 QA-BODY-MARK，供 bodyJs 验证）"),
        ("/book/1.html", "书籍详情页（UTF-8）"),
        ("/toc/1.html", "目录页（UTF-8，2 章）"),
        ("/chapter/1.html", "正文页（UTF-8）"),
        ("/webjs/search?q=", "搜索页：列表由脚本渲染（WebView/webJs 验证）"),
        ("/webjs/book1", "详情页：内容脚本渲染（WebView 详情级验证）"),
        ("/flaky/search/2?q=", "前 2 次 503 后成功（搜索级重试验证）"),
        ("/flaky/book/2", "前 2 次 503 后成功（详情级重试验证）"),
        ("/flaky/reset", "重置全部失败计数器"),
        ("/echo/headers?q=", "请求头回显（每条头一个搜索结果）"),
        ("/echo/json", "请求头回显（JSON）"),
        ("/jsapi/gbk-text", "GBK 无声明纯文本（脚本编码识别验证）"),
        ("/jsapi/big5-text", "Big5 无声明纯文本（脚本编码识别验证）"),
        ("/jsapi/sjis-text", "Shift_JIS 无声明纯文本（脚本编码识别验证）"),
        ("/jsapi/flaky-text", "首次 503 后 200（脚本重试验证）"),
        ("/jsapi/echo", "请求头回显 JSON（脚本自定义头验证）"),
        ("/slow/6", "延迟 6 秒后返回搜索页（等待时间验证）"),
        ("/sources.json", "按请求 Host 生成全部测试书源 JSON 数组"),
    ]
    items = "\n".join(f"<li><code>{_esc(p)}</code> — {_esc(d)}</li>" for p, d in rows)
    return "\n".join(
        [
            "<!DOCTYPE html>",
            '<html><head><meta charset="utf-8"><title>QA 书源测试网站</title></head>',
            "<body>",
            "<h1>Legado 书源网络功能验收测试网站</h1>",
            f"<p>本机局域网地址：{_esc(detect_lan_ip())}；监听端口见启动参数。</p>",
            "<ul>",
            items,
            "</ul>",
            "<p>代理模式：向本端口发送绝对形式 URI 请求（如 curl -x http://本机:端口 "
            "http://qa-proxy-target.invalid:端口/echo/headers）即按正向代理处理，"
            ".invalid 测试域回环到本站并注入 X-QA-Via-Proxy: 1。</p>",
            "</body></html>",
        ]
    )


# ============================================================
# 请求处理器
# ============================================================
class QATestHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "QATestSite/1.0"

    # ---------- 基础设施 ----------

    def log_message(self, fmt, *args):
        sys.stdout.write(
            "[%s] %s %s\n" % (time.strftime("%H:%M:%S"), self.address_string(), fmt % args)
        )
        sys.stdout.flush()

    def qa_event(self, msg: str):
        sys.stdout.write("[QA-SITE %s] %s\n" % (time.strftime("%H:%M:%S"), msg))
        sys.stdout.flush()

    def _send(self, status: int, body: bytes, content_type: str, extra=None):
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            # 应用取消搜索/断开连接属正常现象，不留崩溃栈
            self.qa_event("client aborted: %s %s" % (self.command, self.path))

    def _send_text(self, status: int, text: str, content_type: str = "text/html; charset=utf-8", extra=None):
        self._send(status, text.encode("utf-8"), content_type, extra)

    def _send_bytes(self, status: int, data: bytes, content_type: str, extra=None):
        self._send(status, data, content_type, extra)

    def _header_pairs(self):
        return [(name, value) for name, value in self.headers.items()]

    # ---------- 入口分发 ----------

    def do_GET(self):
        self._dispatch()

    def do_HEAD(self):
        self._dispatch()

    def _dispatch(self):
        try:
            if self.path.startswith("http://") or self.path.startswith("https://"):
                self._handle_proxy_mode()
            else:
                self._route_normal()
        except Exception as exc:  # 单请求异常不拖垮服务
            self.qa_event("handler error: %r" % (exc,))
            try:
                self._send_text(500, json.dumps({"error": str(exc)}, ensure_ascii=False),
                                "application/json; charset=utf-8")
            except Exception:
                pass

    # ---------- 代理模式（绝对形式 URI 请求行） ----------

    def _handle_proxy_mode(self):
        target = urlsplit(self.path)
        host = (target.hostname or "").lower()
        self.qa_event("PROXY-MODE method=%s target=%s" % (self.command, self.path))
        if target.scheme != "http":
            self._send_text(
                501,
                json.dumps({"error": "QA 测试网站代理模式仅支持 http 明文代理（不支持 https/CONNECT）"},
                           ensure_ascii=False),
                "application/json; charset=utf-8",
            )
            return
        if host.endswith(".invalid"):
            # QA 模拟：不可解析测试域回环到本站，注入代理标记头
            self._proxy_loopback(target)
            return
        # 防自转发死循环：目标主机是本机标识且端口与本站监听端口一致时，
        # 按回环处理（转发给自身会再次收到绝对形式 URI，无限循环耗尽端口）
        own_port = int(self.server.server_address[1])
        local_names = {"127.0.0.1", "localhost", "0.0.0.0",
                       detect_lan_ip(), socket.gethostname().lower()}
        if (target.port or (443 if target.scheme == "https" else 80)) == own_port \
                and host in local_names:
            self.qa_event("PROXY-MODE target 即本站端口，按回环处理: %s" % self.path)
            self._proxy_loopback(target)
            return
        self._proxy_forward(host, target.port)

    def _proxy_loopback(self, target) -> None:
        """代理模式回环：改写为源站形式请求行在本站处理，注入代理标记头。"""
        self.headers["X-QA-Via-Proxy"] = "1"
        self.path = target.path or "/"
        if target.query:
            self.path += "?" + target.query
        self.qa_event("PROXY-MODE loopback -> 本站: %s" % self.path)
        self._route_normal()

    def _proxy_forward(self, host: str, port):
        try:
            conn = http.client.HTTPConnection(host, port or 80, timeout=30)
            fwd = {
                k: v for k, v in self._header_pairs()
                if k.lower() not in ("proxy", "proxy-connection", "connection")
            }
            fwd["X-QA-Via-Proxy"] = "1"
            conn.request(self.command, self.path, headers=fwd)
            resp = conn.getresponse()
            body = resp.read()
            ctype = resp.getheader("Content-Type", "text/plain; charset=utf-8")
            self._send(resp.status, body, ctype, {"X-QA-Via-Proxy": "1"})
            conn.close()
        except OSError as exc:
            self.qa_event("PROXY-MODE forward failed: %r" % (exc,))
            self._send_text(502, json.dumps({"error": "代理转发失败: %s" % exc}, ensure_ascii=False),
                            "application/json; charset=utf-8")

    # ---------- 正常路由 ----------

    def _route_normal(self):
        split = urlsplit(self.path)
        path = split.path
        query = parse_qs(split.query)
        keyword = (query.get("q") or [""])[0]
        cmd = self.command

        if cmd not in ("GET", "HEAD"):
            self._send_text(405, "QA 测试网站仅支持 GET/HEAD", "text/plain; charset=utf-8")
            return

        # --- 索引与书源 ---
        if path == "/":
            self._send_text(200, index_html())
            return
        if path == "/sources.json":
            self._serve_sources_json()
            return
        if path.startswith("/qa/"):
            self._send_text(200, "QA 测试网站书源占位页面：%s" % path, "text/plain; charset=utf-8")
            return

        # --- 搜索页 ---
        if path == "/search/utf8":
            self._send_text(200, search_page_html(keyword))
            return
        if path == "/search/gbk":
            data = gbk_meta_page_html(keyword).encode("gbk")
            self._send_bytes(200, data, "text/html")  # 故意不声明 charset
            return
        if path == "/search/gbk-bare":
            data = gbk_bare_page_html(keyword).encode("gbk")
            self._send_bytes(200, data, "text/html")  # 无任何编码声明
            return
        if path == "/search/bodyjs":
            self._send_text(200, bodyjs_page_html())
            return

        # --- 书籍/目录/正文（UTF-8 静态页） ---
        if path == "/book/1.html":
            self._send_text(200, book_page_html("QA测试书一", "QA作者甲",
                            "这是一本用于网络功能验收的 UTF-8 测试书。", "/toc/1.html"))
            return
        if path == "/book/2.html":
            self._send_text(200, book_page_html("QA测试书二", "QA作者乙",
                            "第二本测试书，用于验证列表规则解析多条目。", "/toc/2.html"))
            return
        if path == "/toc/1.html":
            self._send_text(200, toc_page_html([
                ("第1章 QA正文标记一", "/chapter/1.html"),
                ("第2章 QA正文标记二", "/chapter/2.html"),
            ]))
            return
        if path == "/toc/2.html":
            self._send_text(200, toc_page_html([
                ("第1章 QA正文标记三", "/chapter/3.html"),
            ]))
            return
        if path in ("/chapter/1.html", "/chapter/2.html", "/chapter/3.html"):
            self._send_text(200, chapter_page_html(int(path.split("/")[-1][0])))
            return

        # --- WebView 专用页 ---
        if path == "/webjs/search":
            self._send_text(200, WEBJS_SEARCH_HTML)
            return
        if path == "/webjs/book1":
            self._send_text(200, WEBJS_BOOK_HTML)
            return

        # --- 失败重试（flaky） ---
        if path == "/flaky/reset":
            n = flaky_reset_all()
            self._send_text(200, json.dumps({"ok": True, "cleared": n}, ensure_ascii=False),
                            "application/json; charset=utf-8")
            return
        if path.startswith("/flaky/"):
            segs = [s for s in path.split("/") if s]
            # /flaky/<kind>/<n>
            if len(segs) == 3 and segs[0] == "flaky" and segs[1] in ("search", "book"):
                try:
                    n = int(segs[2])
                except ValueError:
                    n = -1
                if n >= 0:
                    key = "/flaky/%s/%d" % (segs[1], n)
                    if flaky_should_fail(key, n):
                        with _FLAKY_LOCK:
                            seen = _FLAKY_COUNTERS.get(key, 0)
                        self.qa_event("FLAKY %s 第 %d 次请求 -> 503" % (key, seen))
                        self._send_text(503, FLAKY_FAIL_BODY, "text/plain; charset=utf-8")
                    else:
                        self.qa_event("FLAKY %s 请求 -> 200（失败次数已用尽）" % key)
                        if segs[1] == "search":
                            self._send_text(200, flaky_search_page())
                        else:
                            self._send_text(200, flaky_book_page())
                    return
            self._send_text(404, "QA 测试网站：/flaky 用法为 /flaky/<search|book>/<n>",
                            "text/plain; charset=utf-8")
            return

        # --- 请求头回显 ---
        if path in ("/echo/headers", "/echo/json"):
            pairs = self._header_pairs()
            if path == "/echo/json":
                merged: dict[str, str] = {}
                for name, value in pairs:
                    merged[name] = (merged[name] + ", " + value) if name in merged else value
                self._send_text(200, json.dumps(merged, ensure_ascii=False, indent=1),
                                "application/json; charset=utf-8")
            else:
                self._send_text(200, echo_headers_html(pairs))
            return

        # --- 脚本 API 配套端点 ---
        if path == "/jsapi/gbk-text":
            self._send_bytes(200, JSAPI_GBK_TEXT.encode("gbk"), "text/plain")  # 无 charset 声明
            return
        if path == "/jsapi/big5-text":
            self._send_bytes(200, JSAPI_BIG5_TEXT.encode("big5"), "text/plain")  # 无 charset 声明
            return
        if path == "/jsapi/sjis-text":
            self._send_bytes(200, JSAPI_SJIS_TEXT.encode("cp932"), "text/plain")  # 无 charset 声明
            return
        if path == "/jsapi/flaky-text":
            key = "/jsapi/flaky-text"
            if flaky_should_fail(key, 1):
                self.qa_event("FLAKY %s 第 1 次请求 -> 503" % key)
                self._send_text(503, FLAKY_FAIL_BODY, "text/plain; charset=utf-8")
            else:
                self._send_text(200, FLAKY_OK_BODY, "text/plain; charset=utf-8")
            return
        if path == "/jsapi/echo":
            merged = {}
            for name, value in self._header_pairs():
                merged[name] = (merged[name] + ", " + value) if name in merged else value
            self._send_text(200, json.dumps(merged, ensure_ascii=False, indent=1),
                            "application/json; charset=utf-8")
            return

        # --- 慢响应 ---
        if path.startswith("/slow/"):
            try:
                delay = float(path[len("/slow/"):])
            except ValueError:
                delay = -1
            if delay < 0:
                self._send_text(404, "QA 测试网站：/slow/<秒> 用法（0..30）",
                                "text/plain; charset=utf-8")
                return
            delay = min(delay, 30.0)
            self.qa_event("SLOW %s 等待 %.1f 秒后响应" % (path, delay))
            time.sleep(delay)
            self._send_text(200, search_page_html(keyword, extra_note="慢响应页：已等待 %.1f 秒" % delay))
            return

        self._send_text(404, "QA 测试网站：未找到 %s（见 / 索引页）" % _esc(path),
                        "text/plain; charset=utf-8")

    # ---------- /sources.json 动态生成 ----------

    def _serve_sources_json(self):
        host_header = self.headers.get("Host", "")
        if ":" in host_header:
            host, port = host_header.rsplit(":", 1)
        elif host_header:
            host, port = host_header, str(self.server.server_address[1])
        else:
            host, port = "127.0.0.1", str(self.server.server_address[1])
        templates = sorted(SOURCES_DIR.glob("*.json")) if SOURCES_DIR.is_dir() else []
        sources = []
        for fp in templates:
            text = fp.read_text(encoding="utf-8")
            text = text.replace("__HOST__", host).replace("__PORT__", port)
            sources.append(json.loads(text))
        body = json.dumps(sources, ensure_ascii=False, indent=2)
        self.qa_event("SERVE /sources.json host=%s port=%s sources=%d" % (host, port, len(sources)))
        self._send_text(200, body, "application/json; charset=utf-8")


def main():
    parser = argparse.ArgumentParser(
        description="Legado 书源网络功能验收测试网站（仅 Python 标准库）")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT,
                        help="监听端口（默认 %d）" % DEFAULT_PORT)
    parser.add_argument("--bind", default="0.0.0.0",
                        help="绑定地址（默认 0.0.0.0，供局域网/模拟器访问）")
    args = parser.parse_args()

    server = ThreadingHTTPServer((args.bind, args.port), QATestHandler)
    server.daemon_threads = True
    lan_ip = detect_lan_ip()
    sys.stdout.write(
        "QA 测试网站已启动：http://127.0.0.1:%d/（本机局域网地址 %s，端口 %d）\n"
        "书源动态导入地址：http://%s:%d/sources.json\n"
        "按 Ctrl+C 退出。\n" % (args.port, lan_ip, args.port, lan_ip, args.port)
    )
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        sys.stdout.write("收到中断，正在关闭……\n")
    finally:
        server.server_close()
        sys.stdout.flush()


if __name__ == "__main__":
    main()