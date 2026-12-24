#!/bin/bash
# Compares builds: bench.sh name "flags" name "flags" ... Four launches each, medians in KB. Each launch opens and closes every tab.
cd "$(dirname "$0")/.."; B=build/bench; mkdir -p $B; names=()
make() { mkdir -p $B/$1.app/Contents/{MacOS,Resources}; sed "s/app.islet.Islet/app.islet.$1/" Info.plist > $B/$1.app/Contents/Info.plist
  cp build/Islet.app/Contents/MacOS/IsletHelper $B/$1.app/Contents/MacOS/; cp build/Islet.app/Contents/Resources/nowplaying.dylib $B/$1.app/Contents/Resources/
  swiftc -swift-version 5 -Osize -wmo -module-name Islet -target arm64-apple-macos13.0 Sources/*.swift -D BENCH $2 -o $B/$1.app/Contents/MacOS/Islet -Xlinker -dead_strip -framework IOKit -framework CoreAudio 2>&1 | grep error; }
while [ $# -gt 0 ]; do names+=("$1"); make "$1" "$2" & shift 2; done; wait
swiftc -Osize -module-name base tests/base.swift -o $B/base; $B/base & Z=$!
for r in 1 2 3 4; do for n in "${names[@]}"; do perl -e 'alarm 28; exec @ARGV' $B/$n.app/Contents/MacOS/Islet > $B/$n.$r.txt 2>/dev/null & W="$W $!"; done; done
wait $W; echo "BENCH empty app, default allocator: $(footprint -f bytes $Z | awk '/phys_footprint:/{print int($2/1024)}')"; kill $Z
for n in "${names[@]}"; do python3 - $n $B/$n.*.txt <<'P'
import sys, re, statistics as st
r = {}
for f in sys.argv[2:]:
    for k, v in re.findall(r'(\w+)=(\d+)', open(f).read()): r.setdefault(k, []).append(int(v))
print('BENCH %-14s' % sys.argv[1], ' '.join(f'{k}={int(st.median(v))}' for k, v in r.items()))
P
done
