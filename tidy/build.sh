#!/bin/bash
# Builds Tidy.app into tidy/build. Needs only Xcode's command line tools.
#   ./build.sh          release app for Apple silicon and Intel
#   ./build.sh test     file engine tests
#   ./build.sh driver   app with the screenshot driver, for CI
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
FLAGS=(-swift-version 5 -Osize -wmo -suppress-warnings)
case "${1:-app}" in
test)
  swiftc "${FLAGS[@]}" Sources/Core/*.swift Tests/main.swift -o build/tests
  shift; exec build/tests "$@" ;;
driver)
  swiftc "${FLAGS[@]}" -D DRIVER Sources/Core/*.swift Sources/App/*.swift Tools/Driver.swift -o build/Tidy-driver ;;
app)
  APP=build/Tidy.app
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  for arch in arm64 x86_64; do
    swiftc "${FLAGS[@]}" -target $arch-apple-macos14.0 Sources/Core/*.swift Sources/App/*.swift -Xlinker -dead_strip -o build/Tidy-$arch
  done
  lipo -create build/Tidy-arm64 build/Tidy-x86_64 -output "$APP/Contents/MacOS/Tidy"
  strip -x "$APP/Contents/MacOS/Tidy"
  cp Resources/Info.plist "$APP/Contents/"
  swiftc -swift-version 5 -suppress-warnings Tools/icon.swift -o build/icon
  build/icon build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
  codesign --force --sign - "$APP"
  du -sh "$APP" ;;
esac
