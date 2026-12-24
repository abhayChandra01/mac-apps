// Drives the real app with real input events: move/click/drag/scroll, plus a HiDPI switch for screenshots.
import AppKit
func post(_ t: CGEventType, _ p: CGPoint, _ clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!
    e.setIntegerValueField(.mouseEventClickState, value: clicks)
    e.post(tap: .cghidEventTap)
}
var at = CGEvent(source: nil)!.location
func glide(_ to: CGPoint, _ t: CGEventType = .mouseMoved, steps: Int = 24) {
    let s = at
    for i in 1...steps { let k = CGFloat(i) / CGFloat(steps); at = CGPoint(x: s.x + (to.x - s.x) * k, y: s.y + (to.y - s.y) * k); post(t, at); usleep(8000) }
}
var a = Array(CommandLine.arguments.dropFirst())
func n() -> CGFloat { CGFloat(Double(a.removeFirst())!) }
while !a.isEmpty {
    switch a.removeFirst() {
    case "move": glide(CGPoint(x: n(), y: n()))
    case "click": glide(CGPoint(x: n(), y: n()), steps: 10); usleep(120_000); post(.leftMouseDown, at); usleep(50_000); post(.leftMouseUp, at)
    case "drag":
        glide(CGPoint(x: n(), y: n()), steps: 10); usleep(200_000); post(.leftMouseDown, at); usleep(200_000)
        glide(CGPoint(x: n(), y: n()), .leftMouseDragged, steps: 60); usleep(700_000); post(.leftMouseUp, at)
    case "dragvia":          // from, via, to: pauses at the middle point like a person aiming at the notch
        glide(CGPoint(x: n(), y: n()), steps: 10); usleep(200_000); post(.leftMouseDown, at); usleep(200_000)
        glide(CGPoint(x: n(), y: n()), .leftMouseDragged, steps: 50); usleep(600_000)
        glide(CGPoint(x: n(), y: n()), .leftMouseDragged, steps: 15); usleep(500_000); post(.leftMouseUp, at)
    case "cmd":              // Command + a key, by virtual key code
        let k = CGKeyCode(n())
        CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: true)!.post(tap: .cghidEventTap); usleep(60000)
        defer { CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: false)!.post(tap: .cghidEventTap); usleep(200_000) }
        for d in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: d)!; e.flags = .maskCommand; e.post(tap: .cghidEventTap); usleep(60000) }
    case "scroll":
        let d = Int32(n())
        for _ in 0..<8 { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: d, wheel3: 0)!.post(tap: .cghidEventTap); usleep(16000) }
    case "sleep": usleep(UInt32(n() * 1_000_000))
    case "where": print(CGEvent(source: nil)!.location)
    case "hidpi":
        let o = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let m = (CGDisplayCopyAllDisplayModes(CGMainDisplayID(), o) as! [CGDisplayMode])
        m.forEach { print($0.width, $0.height, $0.pixelWidth) }
        if let b = m.filter({ $0.pixelWidth == $0.width * 2 && $0.width >= 900 }).min(by: { $0.width < $1.width }) { print("set", b.width, CGDisplaySetDisplayMode(CGMainDisplayID(), b, nil).rawValue); sleep(2) }
    default: break
    }
}
