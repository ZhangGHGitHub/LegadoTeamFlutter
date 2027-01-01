import sys, zlib, struct

sys.stdout.reconfigure(encoding='utf-8', errors='replace')

def load(path):
    d = open(path, 'rb').read()
    pos = 8
    w = h = ct = 0
    idat = b''
    while pos < len(d):
        ln = struct.unpack('>I', d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        dat = d[pos + 8:pos + 8 + ln]
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', dat[:10])
        elif typ == b'IDAT':
            idat += dat
        pos += 12 + ln
    raw = zlib.decompress(idat)
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    rows = []
    prev = bytearray(stride)
    for row in range(h):
        f = raw[row * (stride + 1)]
        line = bytearray(raw[row * (stride + 1) + 1:(row + 1) * (stride + 1)])
        if f == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 255
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        rows.append(line)
        prev = line
    return w, h, bpp, rows

def pxat(rows, bpp, x, y):
    return tuple(rows[y][x * bpp:x * bpp + 3])

mode = sys.argv[1]
path = sys.argv[2]
w, h, bpp, rows = load(path)

if mode == 'p':
    x, y = int(sys.argv[3]), int(sys.argv[4])
    print('%s (%d,%d) = %s' % (path.split('/')[-1], x, y, pxat(rows, bpp, x, y)))
elif mode == 'row':
    y = int(sys.argv[3])
    x0 = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    x1 = int(sys.argv[5]) if len(sys.argv) > 5 else w - 1
    last = None
    for x in range(x0, x1 + 1):
        c = pxat(rows, bpp, x, y)
        if c != last:
            print('x=%d %s' % (x, c))
            last = c
elif mode == 'col':
    x = int(sys.argv[3])
    y0 = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    y1 = int(sys.argv[5]) if len(sys.argv) > 5 else h - 1
    last = None
    for y in range(y0, y1 + 1):
        c = pxat(rows, bpp, x, y)
        if c != last:
            print('y=%d %s' % (y, c))
            last = c
elif mode == 'panel':
    # 找底部面板边界：以 (x=540) 列、y=1200..h-1 找主色变化；再在面板内部行找左右缘
    base = pxat(rows, bpp, 4, 4)
    print('page bg =', base)
    ytop = None
    for y in range(1000, h):
        c = pxat(rows, bpp, 540, y)
        if c != base:
            ytop = y
            print('panel top (x=540) = y %d %s' % (y, c))
            break
    ybot = None
    for y in range(h - 1, 1000, -1):
        c = pxat(rows, bpp, 540, y)
        if c != base:
            ybot = y
            print('panel bottom (x=540) = y %d %s' % (y, c))
            break
    if ytop is not None:
        yy = ybot - 40 if ybot else ytop + 100
        left = right = None
        for x in range(0, w):
            if pxat(rows, bpp, x, yy) != base:
                left = x
                break
        for x in range(w - 1, -1, -1):
            if pxat(rows, bpp, x, yy) != base:
                right = x
                break
        print('panel row y=%d left=%s right=%s' % (yy, left, right))
        if ytop and ybot:
            print('panel px h=%d w=%s' % (ybot - ytop + 1, (right - left + 1) if left is not None else '?'))
