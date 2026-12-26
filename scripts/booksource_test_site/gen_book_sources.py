#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Legado 书源测试模板生成脚本（仅用 Python 标准库）。

用途：
    sources/ 目录下的测试书源模板使用固定占位符 `__HOST__` / `__PORT__`
    表示测试网站所在主机的局域网地址与端口（运行网站的电脑局域网地址
    每次可能不同）。本脚本读取全部模板，把占位符替换为本机当前的
    局域网地址（或 --host 指定值）与端口，输出可直接导入应用的书源
    JSON 文件到 --outdir（默认本目录 out/）。

输出：
    <outdir>/<模板同名>.json      逐个书源文件（单个对象）
    <outdir>/all_sources.json     全部书源合并为一个 JSON 数组
                                  （应用「导入网址/本地文件」均支持数组形态）

运行（务必用 -X utf8，模板含中文）：
    python -X utf8 gen_book_sources.py [--host 192.168.1.100] [--port 18931]
                                       [--outdir out] [--template-dir sources]

    --host 缺省时自动探测本机局域网 IPv4（UDP connect 探测法，不实际发包）；
    探测失败回退 127.0.0.1（仅适合 adb reverse / 本机回环场景）。
    提示：模拟器经 MuMu NAT 访问宿主机时，也可用 --host 127.0.0.1 配合
    `adb reverse tcp:<端口> tcp:<端口>`（见 README.md）。
"""
from __future__ import annotations

import argparse
import json
import socket
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOST_TOKEN = "__HOST__"
PORT_TOKEN = "__PORT__"


def detect_lan_ip() -> str:
    """尽力探测本机局域网 IPv4。失败回 127.0.0.1。"""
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


def main():
    parser = argparse.ArgumentParser(
        description="把书源模板中的 __HOST__/__PORT__ 占位符替换为本机局域网地址，输出可导入的书源 JSON")
    parser.add_argument("--host", default=None,
                        help="测试网站主机地址（缺省自动探测本机局域网 IPv4）")
    parser.add_argument("--port", type=int, default=18931,
                        help="测试网站端口（默认 18931，须与 test_site_server.py --port 一致）")
    parser.add_argument("--outdir", default=str(HERE / "out"),
                        help="输出目录（默认 <脚本目录>/out）")
    parser.add_argument("--template-dir", default=str(HERE / "sources"),
                        help="模板目录（默认 <脚本目录>/sources）")
    args = parser.parse_args()

    host = args.host or detect_lan_ip()
    port = str(args.port)
    template_dir = Path(args.template_dir)
    outdir = Path(args.outdir)

    templates = sorted(template_dir.glob("*.json"))
    if not templates:
        sys.stderr.write("错误：模板目录 %s 下没有 *.json 文件\n" % template_dir)
        return 2

    outdir.mkdir(parents=True, exist_ok=True)
    all_sources = []
    errors = []
    for fp in templates:
        text = fp.read_text(encoding="utf-8")
        replaced = text.replace(HOST_TOKEN, host).replace(PORT_TOKEN, port)
        # 校验：占位符必须清零，且结果仍是合法 JSON
        if HOST_TOKEN in replaced or PORT_TOKEN in replaced:
            errors.append("%s：替换后仍残留占位符" % fp.name)
            continue
        try:
            obj = json.loads(replaced)
        except json.JSONDecodeError as exc:
            errors.append("%s：替换后 JSON 解析失败：%s" % (fp.name, exc))
            continue
        out_fp = outdir / fp.name
        out_fp.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n",
                          encoding="utf-8")
        all_sources.append(obj)
        print("已生成 %s（%s）" % (out_fp, obj.get("bookSourceName", fp.stem)))

    if errors:
        for e in errors:
            sys.stderr.write("错误：%s\n" % e)
        return 1

    combined = outdir / "all_sources.json"
    combined.write_text(json.dumps(all_sources, ensure_ascii=False, indent=2) + "\n",
                        encoding="utf-8")
    print("已合并 %d 个书源 -> %s" % (len(all_sources), combined))
    print("完成：主机 %s:%s。应用导入方式见 README.md（导入网址可直接用 "
          "http://%s:%s/sources.json，无需本脚本）。" % (host, port, host, port))
    return 0


if __name__ == "__main__":
    sys.exit(main())