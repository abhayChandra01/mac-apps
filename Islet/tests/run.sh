#!/bin/bash
# End-to-end run on a Mac without a notch: real pointer events, real pasteboard, real drags.
# Writes screenshots, memory readings and pass/fail lines to $1.
cd "$(dirname "$0")/.."; OUT=$1; mkdir -p "$OUT"; T=build/tests; mkdir -p $T
player() { mkdir -p $T/Player.app/Contents/MacOS; swiftc -O tests/player.swift -o $T/Player.app/Contents/MacOS/player
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.spotify.client</string><key>CFBundleExecutable</key><string>player</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' > $T/Player.app/Contents/Info.plist
  codesign -f -s - $T/Player.app 2>/dev/null; }
swiftc -O tests/drive.swift -o $T/drive & player & wait
D=$T/drive; A=build/Islet.app/Contents/MacOS/Islet; H=build/Islet.app/Contents/MacOS/IsletHelper
ok() { if eval "$2" >/dev/null 2>&1; then echo "PASS $1"; else echo "FAIL $1"; fi; }
for m in dark mic; do a=$($H --$m); b=$($H --$m toggle); c=$($H --$m toggle); ok "$m switches on and back ($a $b $c)" "[ $a$b$c = 010 -o $a$b$c = 101 ]"; done
kb() { footprint -f bytes "$1" 2>/dev/null | awk '/phys_footprint:/{print int($2/1024); exit}'; }
mem() { sleep "${2:-0.4}"; local h=$(pgrep -f nowplaying.dylib | head -1); echo "MEM $1 app=$(kb $P)KB helper=$([ -n "$h" ] && kb $h || echo 0)KB"; }
W=1024
shot() { screencapture -x -R$((W/2-330)),0,660,230 "$OUT/$1.png"; }
X0=$((W/2-300)); tab() { $D click $((X0+34+34*$1)) 16 sleep 0.75; }
rm -rf ~/Library/Application\ Support/Islet; defaults delete app.islet.Islet 2>/dev/null
$D move 200 500
W=$(osascript -e 'tell application "Finder" to get item 3 of (get bounds of window of desktop)' 2>/dev/null || echo 1024); echo "width $W"; X0=$((W/2-300))
open build/Islet.app; sleep 4; P=$(pgrep -x Islet); mem idle; shot 00-closed
$D move $((W/2)) 10 sleep 0.12; shot 01-opening; sleep 0.7; tab 0; shot 02-music-empty; mem open-music-empty
$D move 200 500 sleep 0.1; shot 03-closing; sleep 0.8; shot 04-closed; mem closed-again
# music
$T/Player.app/Contents/MacOS/player > "$OUT/player.log" 2>&1 & M=$!
sleep 3; $D move $((W/2)) 10 sleep 1.5; shot 05-music; mem open-music
ok "track title reached the app" "pgrep -f nowplaying.dylib"
$D click $((X0+426)) 146 sleep 1; ok "next button" "grep -q next $OUT/player.log"; shot 06-next
$D click $((X0+364)) 146 sleep 1; ok "play/pause button" "grep -Eq 'toggle|pause' $OUT/player.log"; shot 07-paused
$D click $((X0+364)) 146 sleep 0.6 click $((X0+400)) 108 sleep 0.8; ok "seek" "grep -q seek $OUT/player.log"; shot 08-seek
$D move 200 500 sleep 1.2; shot 09-music-closed; mem music-closed
sleep 6; ok "reader sleeps while Spotify plays" "! pgrep -f nowplaying.dylib"; mem music-closed-later
kill -USR1 $M; sleep 1.4; shot 09-track-peek; sleep 3; shot 09-track-after; ok "track change while closed" "grep -q skipped $OUT/player.log"
# shelf
F=$T/files; mkdir -p $F; echo hello > "$F/Notes.md"; cp "$OUT/05-music.png" "$F/Screenshot.png"; cp /System/Library/CoreServices/DefaultDesktop.heic $F/Wallpaper.heic 2>/dev/null
osascript -e 'tell application "Finder"' -e activate -e "set w to make new Finder window to (POSIX file \"$PWD/$F\" as alias)" -e 'select every item of target of w' -e 'end tell' >/dev/null; sleep 1
$D cmd 8 sleep 0.8; screencapture -x "$OUT/10-finder-copy.png"; osascript -e 'tell application "Finder" to close every window'
$D move $((W/2)) 10 sleep 1; shot 10-paste-pill
tab 1; $D click $((X0+519)) 55 sleep 2; shot 11-shelf; mem open-shelf
ok "copy 3 files in Finder, press Paste" "[ \$(plutil -p ~/Library/Application\ Support/Islet/shelf.plist | grep -c '\"path\"') = 3 ]"
rm -f ~/Desktop/{Notes.md,Screenshot.png,Wallpaper.heic}
$D drag $((X0+72)) 95 300 520 sleep 2; ok "drag one file out to the desktop" "ls ~/Desktop/Wallpaper.heic"; screencapture -x "$OUT/12-dragged-out.png"
ok "dragging out leaves the original" "ls $F/Wallpaper.heic"
# drop a file in: a Finder window at a known place
mkdir -p $T/in; echo x > "$T/in/Dropped.txt"
osascript -e "tell application \"Finder\"" -e "activate" -e "set w to make new Finder window to (POSIX file \"$PWD/$T/in\" as alias)" -e "set current view of w to icon view" -e "set bounds of w to {100, 300, 700, 650}" -e "set position of item 1 of w to {150, 100}" -e "end tell" >/dev/null 2>&1
sleep 1.5; screencapture -x "$OUT/13-finder.png"
($D dragvia ${DROPX:-427} ${DROPY:-452} $((W/2+60)) 90 $((W/2)) 48 sleep 1 & sleep 1.45; shot 14-dropping; wait $!); shot 14-dropped
ok "drop a file on the notch" "plutil -p ~/Library/Application\ Support/Islet/shelf.plist | grep -q Dropped.txt"
$D move 200 600 sleep 1.6; shot 14-shelf-closed
# other tabs
$D move $((W/2)) 10 sleep 1; tab 2; sleep 4; shot 15-stats; mem open-stats
tab 3; shot 16-timer; $D click $((X0+264)) 129 sleep 1.2; shot 17-timer-running; mem open-timer
tab 4; sleep 1; shot 18-tools; mem open-tools; $D click $((X0+90)) 71 sleep 0.4; ok "keep awake" "pmset -g assertions | grep -q 'Islet: keep awake'"; shot 19-awake; $D click $((X0+90)) 71
$D click $((X0+566)) 16 sleep 0.8; shot 20-settings; mem open-settings
$D move 200 600 sleep 1.2; shot 21-timer-closed; mem timer-closed
kill $M; $D move $((W/2)) 10 sleep 1; tab 3; $D click $((X0+488)) 129 sleep 0.4 move 200 600; sleep 11; shot 22-end; mem idle-after-everything
ok "music helper gone when idle" "! pgrep -f nowplaying.dylib"
for i in 1 2 3 4 5 6; do $D move $((W/2)) 10 sleep 0.4 click $((X0+34+34*(i%5))) 16 sleep 0.2 move 200 600 sleep 0.55; done; mem after-6-cycles 1
C0=$(ps -o cputime= -p $P); sleep 5; C1=$(ps -o cputime= -p $P); echo "CPU idle over 5 s: $C0 -> $C1"
ok "still running" "kill -0 $P"
ls ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -i islet && cp ~/Library/Logs/DiagnosticReports/Islet* "$OUT/"
[ -n "$DEEP" ] && { footprint $P; heap $P | head -60; vmmap --summary $P | tail -50; } > "$OUT/deep.txt" 2>&1
kill $P; true
