#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""探针服务器（调试子代理 2026-12-27 第三项排查专用，端口 18932）。

目的：区分 WebView 后台路径 60s 无回传的两个子假设——
  H2a：页面 load 事件未触发 → onPageFinished 不会被调用 → eval 从未排程；
  H2b：页面生命周期全部正常，但 evaluateJavascript 回调丢失 → 结果从未回传。

手段：探针页在每个生命周期节点向服务器发一个一次性 Image 请求
（/p-parse、/p-dcl、/p-load、/p-render400、/p-t400、/p-t1600、/p-t5000），
服务器按到达时间打点。另提供 /sources-probe.json 供应用「通过网址导入」
一个 searchUrl 指向探针页、URL 选项与真实书源完全一致的探针书源。
"""
import http.server
import json
import socketserver
import time
import urllib.parse

PORT = 18932
START = time.time()


def log(msg):
    print("[probe %8.3fs] %s" % (time.time() - START, msg), flush=True)


PAGE = """<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>QA 探针页</title>
<script>
// v2：改用 fetch/XHR 探针——首版用 Image() 被 WebViewBridge 的
// settings.blockNetworkImage=true 拦截（2026-12-27 实测发现），
// fetch/XHR 不受该设置影响。
function __p(n){
  try{
    if (window.fetch) { fetch('/p-'+n+'?t='+Date.now(), {cache:'no-store'}); }
    else { var x=new XMLHttpRequest(); x.open('GET','/p-'+n+'?t='+Date.now(),true); x.send(); }
  }catch(e){}
}
__p('parse');
document.addEventListener('DOMContentLoaded', function(){ __p('dcl'); });
window.addEventListener('load', function(){
  __p('load');
  setTimeout(function(){ __p('t400'); }, 400);
  setTimeout(function(){ __p('t1600'); }, 1600);
  setTimeout(function(){ __p('t5000'); }, 5000);
  setTimeout(function(){ __p('t10000'); }, 10000);
});
</script>
</head><body>
<div id="out"></div>
<script>
setTimeout(function(){
  document.getElementById('out').innerHTML =
    '<div class="book"><a class="title" href="/probe/book1">探针书一·QA</a><span class="author">探针甲</span></div>' +
    '<div class="book"><a class="title" href="/probe/book2">探针书二·QA</a><span class="author">探针乙</span></div>';
  __p('render400');
}, 400);
</script>
</body></html>
""".encode("utf-8")

SOURCE = [{
    "bookSourceUrl": "http://127.0.0.1:18932/probe",
    "bookSourceName": "QA探针-WebView生命周期",
    "bookSourceGroup": "QA网络测试",
    "bookSourceType": 0,
    "bookSourceComment": "探针书源：searchUrl 指向带生命周期打点的探针页，URL 选项与 QA网络-WebView脚本页 完全一致；用于区分 load 事件未触发(H2a)与 eval 回调丢失(H2b)。",
    "enabled": True,
    "enabledExplore": False,
    "customOrder": 99,
    "searchUrl": "http://127.0.0.1:18932/probe/search?q={{key}},{\"webView\":true,\"webJs\":\"document.documentElement.outerHTML\",\"webViewDelayTime\":1500}",
    "ruleSearch": {
        "bookList": "class.book",
        "name": "class.title@text",
        "author": "class.author@text",
        "bookUrl": "class.title@href",
    },
}]
SOURCE_JSON = json.dumps(SOURCE, ensure_ascii=False).encode("utf-8")

# v2 探针书源：webJs 先向服务器发一个 fetch 探针（证明 evaluateJavascript
# 确实被调用且在渲染进程里执行了），再返回 outerHTML（保持正常语义）。
# 判定矩阵：
#   /p-eval-executed 到达 + ~2s 成功  → 全链路通（与前三轮矛盾，需再查）
#   /p-eval-executed 到达 + 60s 超时  → S2：eval 回调/信封回传丢失
#   /p-eval-executed 未到 + 60s 超时  → S2'：onPageFinished 未送达，eval 未排程
SOURCE2 = [{
    "bookSourceUrl": "http://127.0.0.1:18932/probe2",
    "bookSourceName": "QA探针2-eval探针",
    "bookSourceGroup": "QA网络测试",
    "bookSourceType": 0,
    "bookSourceComment": "探针书源2：webJs=fetch探针+outerHTML，用于判定 evaluateJavascript 是否被调用。",
    "enabled": True,
    "enabledExplore": False,
    "customOrder": 98,
    "searchUrl": "http://127.0.0.1:18932/probe/search?q={{key}},{\"webView\":true,\"webJs\":\"fetch('/p-eval-executed?t='+Date.now());document.documentElement.outerHTML\",\"webViewDelayTime\":1500}",
    "ruleSearch": {
        "bookList": "class.book",
        "name": "class.title@text",
        "author": "class.author@text",
        "bookUrl": "class.title@href",
    },
}]
SOURCE2_JSON = json.dumps(SOURCE2, ensure_ascii=False).encode("utf-8")


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        log("ACCESS %s %s" % (self.command, self.path))

    def _send(self, code, body, ctype="text/html; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        p = u.path
        if p == "/sources-probe.json":
            self._send(200, SOURCE_JSON, "application/json; charset=utf-8")
        elif p == "/sources-probe2.json":
            self._send(200, SOURCE2_JSON, "application/json; charset=utf-8")
        elif p.startswith("/p-"):
            log("PROBE %s  query=%s" % (p, u.query))
            self._send(204, b"", "text/plain")
        elif p == "/favicon.ico":
            self._send(404, b"not found", "text/plain")
        else:
            # 其余一律回探针页（任何导航都被打点覆盖）
            self._send(200, PAGE)


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    with Server(("127.0.0.1", PORT), Handler) as httpd:
        log("listening on 127.0.0.1:%d" % PORT)
        httpd.serve_forever()