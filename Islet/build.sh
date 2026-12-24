#!/bin/bash
# Builds build/Islet.app. ARCHS="arm64 x86_64" by default; set ARCHS=arm64 for a quick local build.
set -euo pipefail
cd "$(dirname "$0")"
ARCHS=${ARCHS:-"arm64 x86_64"}; MIN=13.0; APP=build/Islet.app
rm -rf build && mkdir -p $APP/Contents/{MacOS,Resources}
bins=(); libs=(); helpers=(); pids=()
for a in $ARCHS; do
  (swiftc -swift-version 5 -Osize -wmo -module-name Islet -target $a-apple-macos$MIN Sources/*.swift -o build/Islet-$a \
     -Xlinker -dead_strip -framework IOKit -framework CoreAudio) &
  pids+=($!)
  (swiftc -swift-version 5 -Osize -wmo -module-name IsletHelper -target $a-apple-macos$MIN Helper/main.swift -o build/IsletHelper-$a \
     -Xlinker -dead_strip) &
  pids+=($!)
  clang -Os -fobjc-arc -Wall -Wno-arc-performSelector-leaks -dynamiclib -target $a-apple-macos$MIN Helper/nowplaying.m \
     -framework Foundation -framework CoreGraphics -framework ImageIO -o build/nowplaying-$a.dylib
  bins+=(build/Islet-$a); libs+=(build/nowplaying-$a.dylib); helpers+=(build/IsletHelper-$a)
done
for p in "${pids[@]}"; do wait "$p"; done
lipo -create "${bins[@]}" -output $APP/Contents/MacOS/Islet
lipo -create "${libs[@]}" -output $APP/Contents/Resources/nowplaying.dylib
lipo -create "${helpers[@]}" -output $APP/Contents/MacOS/IsletHelper
strip -x $APP/Contents/MacOS/Islet $APP/Contents/MacOS/IsletHelper
cp Info.plist $APP/Contents/; cp LICENSES.md $APP/Contents/Resources/
[ -f Islet.icns ] && cp Islet.icns $APP/Contents/Resources/
codesign --force --sign - $APP/Contents/MacOS/IsletHelper
codesign --force --sign - $APP/Contents/Resources/nowplaying.dylib
codesign --force --sign - $APP
echo "built $APP"
