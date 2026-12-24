# Islet

A tiny Mac app that lives in the notch. Point at the notch and it opens; move away and it closes.

- **Music:** what is playing in any app (Spotify, Apple Music, browsers), with artwork, scrubbing and controls. Click the cover to go to the player. The closed notch shows the cover and an equaliser.
- **Shelf:** copy files and press Paste, or drag them to the notch, and they are held there. Drag one out, or all at once, or AirDrop them. Dragging out copies; hold Command to move. Files expire after a day by default.
- **Stats:** CPU, memory, GPU, network, disk and battery.
- **Timer:** a countdown that also shows in the closed notch.
- **Tools:** keep awake, snip to shelf, grab text from the screen, pick a colour, dark mode, mute the microphone, display off, lock.

Swipe sideways to change tabs. On a Mac without a notch, Islet draws one. Needs macOS 13 or later.

## Build

`./build.sh` makes a universal `build/Islet.app` (Xcode command line tools required).
`ARCHS=arm64 ./build.sh && ./tests/run.sh out` runs the end-to-end test, which moves the real pointer and uses the real clipboard: run it on a spare Mac or in CI. It deletes Islet's own saved shelf and settings first.

## Speed

- A pointer that slows down on the notch opens it on that very mouse event. One that is still moving fast gets 60 ms to leave again, so sweeping along the menu bar does not open it.
- The panel's layers are built and handed to the window server before anything else happens. Helper processes (the media reader, thumbnails, the dark mode and microphone readings) start 30 ms later.
- Stats shows numbers with the first frame: CPU is counted from the previous reading, and a sharper reading follows 0.3 s later.
- The panel closes 140 ms after the pointer leaves.
- `tests/bench.sh now ""` prints `us<n>` and `again<n>`: microseconds from "open" to the finished layer tree for tab n, first and second time.

## Memory

Version 1.1 (rim light, music wash, card edges, cover button) measures 8.1 MB idle and 9.8 MB at the end of the end-to-end test in the same setup as below.

`tests/bench.sh final ""` reproduces the first table's method (median of four launches, `phys_footprint`, macOS 27.0.1, Apple silicon VM). An empty AppKit window with default settings uses 8.6 MB in the same run.

| | First version | Now |
|---|---|---|
| Idle | 10.2 MB | 8.0 MB |
| After opening every tab | 12.4 MB | 8.7 MB |

The end-to-end test, which also copies, drags and plays music for two minutes, ends at 9.9 MB (14.0 MB for the first version).

What was tried, one after the other:

| # | Change | Effect | Kept |
|---|---|---|---|
| 1 | Restart once with the compact allocator (`main.swift`) | −2.0 MB idle, −3.6 MB after use | yes |
| 2 | Vision, Quick Look, AirDrop and login code in a separate short-lived binary | −0.1 MB after use | yes |
| 3 | Replace Core Audio with power-assertion broadcasts | −0.4 MB, but the broadcast never arrives | no |
| 4 | Turn off OS activity tracing | none | no |
| 5 | Keep only a 44 px cover while closed | −0.3 MB with music | yes |
| 6 | Fingerprint artwork in the media reader instead of keeping it | none measurable with small covers; avoids holding large ones | yes |
| 7 | Return freed pages after closing | −0.2 MB after use | yes |
| 8 | Leave out haptics | none | no |
| 9 | Leave out the drag watcher | none | no |
| 10 | Leave out promised-file drops | none | no |
| 11 | Let Music and Spotify announce tracks so the 4 MB reader can exit | −4 MB while they play | yes |
| 12 | Return freed pages after launch | none | no |
| 13 | Read the drag clipboard later | −0.1 MB, but only until the first click | no |

The media reader is a second process (`/usr/bin/perl` hosting `nowplaying.dylib`, about 4 MB). It runs while the panel is open or a browser plays, and exits otherwise.
Everything on screen is Core Animation layers drawn by the window server; icons are vector paths; tabs are built on open and dropped on close.

Changes to the notch layout live in `Sources/Notch.swift`, tabs in `Sources/Tabs.swift`.
