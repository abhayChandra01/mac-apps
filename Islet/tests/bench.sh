#!/bin/bash
# Memory experiments: one build per line of flags, plus malloc settings on the plain build. All run side by side.
cd "$(dirname "$0")/.."; B=build/bench; mkdir -p $B
make() { local n=$1; shift; mkdir -p $B/$n.app/Contents/{MacOS,Resources}; sed "s/app.islet.Islet/app.islet.$n/" Info.plist > $B/$n.app/Contents/Info.plist
  cp build/Islet.app/Contents/Resources/nowplaying.dylib $B/$n.app/Contents/Resources/
  swiftc -swift-version 5 -Osize -wmo -module-name Islet -target arm64-apple-macos13.0 ${SRC:-Sources/*.swift} -D BENCH "$@" -o $B/$n.app/Contents/MacOS/Islet -Xlinker -dead_strip -framework IOKit -framework CoreAudio 2>&1 | grep error; }
make base & make nohelpers -D NOHELPERS & make noaudio -D NOAUDIO & make nohaptic -D NOHAPTIC & wait
make nomonitor -D NOMONITOR & make nopromise -D NOPROMISE & make relief -D RELIEF & wait
go() { local n=$1 l=$2; shift 2; env "$@" $B/$n.app/Contents/MacOS/Islet > $B/$l.txt 2>/dev/null & }
for n in base nohelpers noaudio nohaptic nomonitor nopromise relief; do go $n $n A=1; done
sleep 1
go base env-space MallocSpaceEfficient=1; go base env-nonano MallocNanoZone=0; go base env-nosecure MallocSecureAllocator=0
go base env-mag1 MallocMaxMagazines=1; go base env-nosec-space MallocSecureAllocator=0 MallocSpaceEfficient=1 MallocNanoZone=0; go base env-noact OS_ACTIVITY_MODE=disable
go relief relief-space MallocSpaceEfficient=1
wait
for f in $B/*.txt; do printf "BENCH %-16s %s\n" $(basename $f .txt) "$(cat $f)"; done
