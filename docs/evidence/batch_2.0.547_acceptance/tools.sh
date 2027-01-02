#!/bin/bash
# 取证辅助函数（batch_2.0.547 正文长按菜单设备验收）
ADB="D:/Android/platform-tools/adb.exe"
S="-s 192.168.100.62:5555"
E="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

shot() { # shot NAME
  $ADB $S exec-out "screencap -p" > "$E/$1.png"
}
dump() { # dump NAME
  $ADB $S shell "uiautomator dump /data/local/tmp/ui.xml" > /dev/null 2>&1
  MSYS_NO_PATHCONV=1 $ADB $S exec-out "cat /data/local/tmp/ui.xml" > "$E/$1.xml"
}
cap() { # cap NAME  → png + xml
  shot "$1"; dump "$1"
}
tap() { $ADB $S shell "input -d 0 tap $1 $2"; }
swipe() { $ADB $S shell "input -d 0 swipe $1 $2 $3 $4 ${5:-300}"; }
me() { # me DOWN|MOVE|UP x y
  $ADB $S shell "input -d 0 motionevent $1 $2 $3"
}
logcatm() { # 清空 logcat
  $ADB $S logcat -c
}
px() { # px NAME x y  → 单像素颜色
  python -c "
import sys,zlib,struct
d=open(sys.argv[1],'rb').read()
pos=8;w=h=0;idat=b''
while pos<len(d):
  ln=struct.unpack('>I',d[pos:pos+4])[0];typ=d[pos+4:pos+8];dat=d[pos+8:pos+8+ln]
  if typ==b'IHDR': w,h,bd,ct=struct.unpack('>IIBB',dat[:10])
  elif typ==b'IDAT': idat+=dat
  pos+=12+ln
raw=zlib.decompress(idat)
bpp=4 if ct==6 else 3
stride=w*bpp
prev=bytearray(stride)
x=int(sys.argv[2]);y=int(sys.argv[3]);out=None
for row in range(h):
  f=raw[row*(stride+1)];line=bytearray(raw[row*(stride+1)+1:(row+1)*(stride+1)])
  if f==1:
    for i in range(bpp,stride): line[i]=(line[i]+line[i-bpp])&255
  elif f==2:
    for i in range(stride): line[i]=(line[i]+prev[i])&255
  elif f==3:
    for i in range(stride):
      a=line[i-bpp] if i>=bpp else 0; line[i]=(line[i]+((a+prev[i])>>1))&255
  elif f==4:
    for i in range(stride):
      a=line[i-bpp] if i>=bpp else 0;b=prev[i];c=prev[i-bpp] if i>=bpp else 0
      p=a+b-c;pa=abs(p-a);pb=abs(p-b);pc=abs(p-c)
      pr=a if (pa<=pb and pa<=pc) else (b if pb<=pc else c)
      line[i]=(line[i]+pr)&255
  if row==y: out=tuple(line[x*bpp:(x*bpp)+3]); break
  prev=line
print('%s (%d,%d) = %s' % (sys.argv[1].split('/')[-2]+'/'+sys.argv[1].split('/')[-1], x, y, out))
" "$E/$1.png" $2 $3
}
