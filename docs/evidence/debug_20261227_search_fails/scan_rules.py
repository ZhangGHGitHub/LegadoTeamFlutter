#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""扫描全部测试书源模板：提取 <js>...</js> 代码，用迷你词法状态机检查
字符串字面量是否闭合（忽略转义；不处理注释/正则字面量——测试站规则足够简单）。"""
import json
import re
from pathlib import Path

TPL = Path(r"D:/OH-WorkSpace/LegadoTeam/legado/scripts/booksource_test_site/sources")

def scan_code(code: str):
    """返回 (是否未闭合, 未闭合的引号种类, 行内偏移说明)"""
    i = 0
    n = len(code)
    stack = []  # 简易：只检查最外层字符串状态
    in_str = None
    while i < n:
        c = code[i]
        if in_str:
            if c == '\\':
                i += 2
                continue
            if c == in_str:
                in_str = None
        else:
            if c in ("'", '"'):
                in_str = c
            elif c == '`':
                in_str = '`'
        i += 1
    if in_str:
        return True, in_str
    return False, None

def walk_rules(obj, path=""):
    """递归找出所有字符串值，凡含 <js> 的都提取代码检查。"""
    hits = []
    if isinstance(obj, dict):
        for k, v in obj.items():
            hits += walk_rules(v, f"{path}.{k}")
    elif isinstance(obj, list):
        for idx, v in enumerate(obj):
            hits += walk_rules(v, f"{path}[{idx}]")
    elif isinstance(obj, str):
        for m in re.finditer(r"<js>([\s\S]*?)</js>", obj):
            code = m.group(1)
            bad, q = scan_code(code)
            if bad:
                hits.append((path, code, q))
        # 也检查 @js: 形态（贪婪到行尾/串尾）
        for m in re.finditer(r"@js:([\s\S]*)$", obj):
            code = m.group(1)
            bad, q = scan_code(code)
            if bad:
                hits.append((path + " (@js:)", code, q))
    return hits

total = 0
for fp in sorted(TPL.glob("*.json")):
    with open(fp, encoding="utf-8") as f:
        d = json.load(f)
    total += 1
    hits = walk_rules(d)
    if hits:
        print(f"[FAIL] {fp.name}:")
        for path, code, q in hits:
            print(f"    位置 {path}")
            print(f"    代码 = {code!r}")
            print(f"    未闭合引号 = {q!r}；代码长度 chars={len(code)}")
    else:
        print(f"[ OK ] {fp.name}")
print(f"\n共扫描 {total} 个模板")