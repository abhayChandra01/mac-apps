#!/bin/bash
cd "$(dirname "$0")/.."; OUT=$1; B=build/bench; mkdir -p $B build/tests; T=build/tests; PL=$T/Player.app/Contents/MacOS/player
player() { mkdir -p $T/Player.app/Contents/MacOS; swiftc -O tests/player.swift -o $T/Player.app/Contents/MacOS/player
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.spotify.client</string><key>CFBundleExecutable</key><string>player</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' > $T/Player.app/Contents/Info.plist
  codesign -f -s - $T/Player.app 2>/dev/null; }
player & clang -O tests/names.c -o $T/names
{ for f in /System/Library/PrivateFrameworks/MediaRemote.framework/Support/mediaremoted /usr/sbin/coreaudiod /System/Library/CoreServices/powerd.bundle/powerd /usr/libexec/audioaccessoryd /usr/sbin/audioclocksyncd; do strings -a $f 2>/dev/null; done
  echo com.apple.springboard.nowPlayingAppChanged; } | grep -E '^com\.apple\.[A-Za-z0-9._-]+$|^_?kMR[A-Za-z]+Notification$|^com\.apple\.iokit' | sort -u > $T/names.txt; wc -l $T/names.txt
$T/names 14 < $T/names.txt > $T/fired.txt &
wait %1; sleep 2; echo "FIRED --- audio" >> $T/fired.txt; afplay /System/Library/Sounds/Glass.aiff; sleep 1; echo "FIRED --- player starts" >> $T/fired.txt
$PL > $T/pl.log & PP=$!; sleep 3; echo "FIRED --- skip" >> $T/fired.txt; kill -USR1 $PP; sleep 1.5; echo "FIRED --- skip" >> $T/fired.txt; kill -USR1 $PP; sleep 1.5; cat $T/fired.txt
lib() { clang -Os -fobjc-arc -Wno-arc-performSelector-leaks -dynamiclib -target arm64-apple-macos13.0 Helper/nowplaying.m -framework Foundation -framework CoreGraphics -framework ImageIO "$@"; }
lib -DLEAN -o $B/lean.dylib
make() { local n=$1 l=$2; shift 2; mkdir -p $B/$n.app/Contents/{MacOS,Resources}; sed "s/app.islet.Islet/app.islet.$n/" Info.plist > $B/$n.app/Contents/Info.plist
  cp $B/$l.dylib $B/$n.app/Contents/Resources/nowplaying.dylib
  swiftc -swift-version 5 -Osize -wmo -module-name Islet -target arm64-apple-macos13.0 Sources/*.swift -D BENCH "$@" -o $B/$n.app/Contents/MacOS/Islet -Xlinker -dead_strip -framework IOKit -framework CoreAudio 2>&1 | grep error; }
F="-D P1 -D P5"
make a-start lean -D P1 & make b-split lean $F -D NOHELPERS & make c-act lean $F -D NOHELPERS -D P4 & make d-relief lean $F -D NOHELPERS -D P7 & make x-audio lean $F -D NOHELPERS -D NOAUDIO & make x-monitor lean $F -D NOHELPERS -D NOMONITOR & wait $(jobs -p | grep -v "^$PP$")
for r in 1 2 3 4; do for d in $B/*.app; do n=$(basename $d .app); perl -e 'alarm 28; exec @ARGV' $d/Contents/MacOS/Islet > $B/$n.$r.txt 2>&1 & W="$W $!"; done; done
MallocSpaceEfficient=1 perl -e 'sleep 20' & P1=$!; MallocSpaceEfficient=1 perl -e 'use DynaLoader;DynaLoader::dl_load_file("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",0);sleep 20' & P2=$!
sleep 3; for p in $P1 $P2; do echo "HELPER bare $(footprint -f bytes $p | awk '/phys_footprint:/{print int($2/1024)}')"; done
wait $W; kill $PP
cat $B/*.txt | head -0; for n in a-start b-split c-act d-relief x-audio x-monitor; do python3 - $n $B/$n.*.txt <<'P'
import sys,re,statistics as st
r={}
for f in sys.argv[2:]:
    for k,v in re.findall(r'(\w+)=(\d+)',open(f).read()): r.setdefault(k,[]).append(int(v))
print('BENCH %-10s'%sys.argv[1],' '.join(f'{k}={int(st.median(v))}' for k,v in r.items()))
P
done
