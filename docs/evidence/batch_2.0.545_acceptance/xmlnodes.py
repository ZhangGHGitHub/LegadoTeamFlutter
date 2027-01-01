import re, sys

sys.stdout.reconfigure(encoding='utf-8', errors='replace')

def parse(path):
    s = open(path, encoding='utf-8', errors='replace').read()
    out = []
    for t in re.findall(r'<node[^>]*>', s):
        d = re.search(r'content-desc="([^"]*)"', t).group(1)
        x = re.search(r'text="([^"]*)"', t).group(1)
        b = [int(v) for v in re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', t).groups()]
        chk = re.search(r'checked="([^"]*)"', t).group(1)
        clk = re.search(r'clickable="([^"]*)"', t).group(1)
        out.append((b, d, x, chk, clk))
    return out

for path in sys.argv[1:]:
    print("=== " + path)
    for b, d, x, chk, clk in parse(path):
        label = d if d else x
        if not label:
            continue
        print("[%d,%d][%d,%d] dp=(%.1f,%.1f)-(%.1f,%.1f) checked=%s clickable=%s :: %s" % (
            b[0], b[1], b[2], b[3], b[0]/3, b[1]/3, b[2]/3, b[3]/3, chk, clk, label[:90].replace("\n", "\\n")))
