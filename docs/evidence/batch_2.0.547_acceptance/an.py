import sys, numpy as np
from PIL import Image

def load(p):
    return np.asarray(Image.open(p).convert('RGB')).astype(int)

def show(p, pts):
    a = load(p)
    for (x, y) in pts:
        print(f'  ({x},{y}) = {tuple(a[y,x])}')

if __name__ == '__main__':
    cmd = sys.argv[1]
    if cmd == 'show':
        pts = [tuple(int(v) for v in s.split(',')) for s in sys.argv[3:]]
        print(sys.argv[2]); show(sys.argv[2], pts)
