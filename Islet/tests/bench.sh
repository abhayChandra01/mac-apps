#!/bin/bash
cd "$(dirname "$0")/.."; OUT=$1; B=build/bench; mkdir -p $B build/tests; T=build/tests
for n in com.apple.system.powermanagement.assertions com.apple.system.powermanagement.assertions.anychange; do
  (perl -e 'alarm 12; exec @ARGV' script -q /dev/null notifyutil -v -w $n < /dev/null 2>&1 | while read l; do echo "NOTIFY $(date +%T) $l"; done) & done
swiftc -O tests/player.swift -o $T/player &
sleep 2; echo "PLAY $(date +%T)"; afplay /System/Library/Sounds/Submarine.aiff -t 2; echo "PLAYED $(date +%T)"
lib() { clang -Os -fobjc-arc -Wno-arc-performSelector-leaks -dynamiclib -target arm64-apple-macos13.0 Helper/nowplaying.m -framework Foundation -framework CoreGraphics -framework ImageIO "$@"; }
lib -o $B/full.dylib; lib -DLEAN -o $B/lean.dylib
make() { local n=$1 l=$2; shift 2; mkdir -p $B/$n.app/Contents/{MacOS,Resources}; sed "s/app.islet.Islet/app.islet.$n/" Info.plist > $B/$n.app/Contents/Info.plist
  cp $B/$l.dylib $B/$n.app/Contents/Resources/nowplaying.dylib
  swiftc -swift-version 5 -Osize -wmo -module-name Islet -target arm64-apple-macos13.0 Sources/*.swift -D BENCH "$@" -o $B/$n.app/Contents/MacOS/Islet -Xlinker -dead_strip -framework IOKit -framework CoreAudio 2>&1 | grep error; }
make s0 full & make s1 full -D P1 & make s2 full -D P1 -D NOHELPERS & make s3 full -D P1 -D NOHELPERS -D P3 & make s4 full -D P1 -D NOHELPERS -D P3 -D P4 & 
F="-D P1 -D NOHELPERS -D P3 -D P4"
make s5 full $F -D P5 & make s6 lean $F -D P5 & make s7 lean $F -D P5 -D P7 & make x-nohaptic lean $F -D P5 -D NOHAPTIC & make x-nomonitor lean $F -D P5 -D NOMONITOR & make x-nopromise lean $F -D P5 -D NOPROMISE & wait
$T/player > /dev/null & PL=$!
sleep 1
for r in 1 2; do for d in $B/*.app; do n=$(basename $d .app); perl -e 'alarm 28; exec @ARGV' $d/Contents/MacOS/Islet > $B/$n.$r.txt 2>&1 & W="$W $!"; done; done
sleep 7; afplay /System/Library/Sounds/Glass.aiff &
sleep 9; for h in $(pgrep -f nowplaying.dylib); do echo "HELPER $(ps -o command= -p $h | grep -oE '[sx][^/]*\.app') $(footprint -f bytes $h | awk '/phys_footprint:/{print int($2/1024)}')"; done | sort | awk '{k=$2;a[k]=a[k]" "$3}END{for(k in a)print "HELPER",k,a[k]}' | sort
wait $W; kill $PL
for f in $B/*.txt; do printf "BENCH %-14s %s\n" $(basename $f .txt) "$(cat $f)"; done
