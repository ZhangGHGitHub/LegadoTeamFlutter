#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从真实 JSON 文件读取规则原文，输出精确字节分析（避免命令行转写失真）。"""
import json
import sys

path = r"D:/OH-WorkSpace/LegadoTeam/legado/.debug_20261227/sources_28931/qa_js_api.json"
with open(path, encoding="utf-8") as f:
    d = json.load(f)

for key in ("name", "author", "intro"):
    rule = d["ruleBookInfo"][key]
    code = rule[4:-5]  # 去掉 <js> 与 </js>
    b = code.encode("utf-8")
    print("=" * 70)
    print(f"[{key}] rule chars={len(rule)} rule bytes={len(rule.encode('utf-8'))}")
    print(f"[{key}] code chars={len(code)} code bytes={len(b)}")
    print(f"[{key}] code repr = {code!r}")
    # 每个字符的字节偏移
    pos = 0
    print(f"[{key}] 字符→字节偏移（最后 12 个字符）:")
    entries = []
    for ch in code:
        nb = len(ch.encode("utf-8"))
        entries.append((ch, pos, nb))
        pos += nb
    for ch, off, nb in entries[-12:]:
        print(f"    char={ch!r} byte_off={off} nb={nb}")
    print(f"[{key}] 末尾 10 字节 hex = {b[-10:].hex(' ')}")
    print(f"[{key}] 末尾 10 字符 = {code[-10:]!r}")
    # code_json（等价 serde_json::to_string：仅包双引号，本串无需转义时）
    cj = json.dumps(code, ensure_ascii=False)
    cb = cj.encode("utf-8")
    print(f"[{key}] code_json bytes={len(cb)} repr={cj!r}")
    print(f"[{key}] code_json 末尾 8 字节 hex = {cb[-8:].hex(' ')}")
    # 关键：找 ']' 字面量的引号位置
    i = code.rfind("']'")
    if i >= 0:
        bo = len(code[:i].encode("utf-8"))
        print(f"[{key}] 最后字面量 \"']\"  opening-quote char_idx={i} byte_off={bo} → col={bo+1}")
sys.exit(0)