#!/bin/bash
# 取证辅助函数
ADB="D:/Android/platform-tools/adb.exe"
S="-s 192.168.100.62:5555"
HWC="4619827820427265280"
E="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

shot() { # shot NAME
  $ADB $S exec-out "screencap -p -d $HWC" > "$E/$1.png"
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
