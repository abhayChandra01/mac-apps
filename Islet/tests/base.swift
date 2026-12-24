// The least a Mac app with a window can use; the reference for the memory numbers.
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let p = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 200, height: 32), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
p.contentView!.wantsLayer = true
p.contentView!.layer!.backgroundColor = NSColor.black.cgColor
p.orderFrontRegardless()
app.run()
