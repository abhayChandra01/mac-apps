#!/bin/bash
cd "$(dirname "$0")/.."; OUT=$1; T=build/tests; mkdir -p $T; A=build/Islet.app/Contents/MacOS/Islet
export MallocSpaceEfficient=1
MallocStackLogging=lite $A >/dev/null 2>&1 & P=$!
$A > /dev/null 2>&1 & Q=$!
swiftc -Osize -module-name base tests/base.swift -o $T/base; $T/base & R=$!
for n in com.apple.system.powermanagement.assertions com.apple.system.powermanagement.assertions.anychange com.apple.coreaudio.running com.apple.mediaremote.nowPlayingInfoDidChange com.apple.audio.runningstate com.apple.system.powermanagement.assertions.timeout; do
  (perl -e 'alarm 22; exec @ARGV' notifyutil -v -w $n 2>&1 | while read l; do echo "NOTIFY $(date +%T) $l"; done) & done
sleep 5; echo "PLAY $(date +%T)"; afplay /System/Library/Sounds/Submarine.aiff -t 3 & sleep 2; pmset -g assertions | grep -iE 'audio|playback'; sleep 4; echo "PLAYED $(date +%T)"; afplay /System/Library/Sounds/Glass.aiff
footprint -f bytes $R | head -30
footprint -f bytes $Q | head -34
vmmap $Q | awk '/mapped file|Untagged|IOKit|shared memory|Malloc Small|IOAccel/ && !/ 0K +0K +0K/' | cut -c1-170 | head -40
heap -s $Q | sed -n '/COUNT/,$p' | head -50
malloc_history $P -callTree -invert 2>/dev/null | head -5
malloc_history $P -allBySize 2>/dev/null | cut -c1-900 | head -60 > $OUT/mh.log
strings -a /System/Library/PrivateFrameworks/MediaRemote.framework/Support/mediaremoted 2>/dev/null | grep -iE '^com\.apple\.(mediaremote|music|audio)[a-z.A-Z-]*$' | sort -u | head -60
kill $P $Q $R
