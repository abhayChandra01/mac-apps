#if DRIVER
import AppKit
import Quartz

/// CI only: walks through the app, saves screenshots and prints memory and timing.
@MainActor enum Driver {
    static let out = ProcessInfo.processInfo.environment["FOLIO_OUT"] ?? "/tmp/shots"
    static var w: BrowserWindow { BrowserWindow.all.last! }
    static var pane: PaneView { w.root.active }

    static func start() { Task { @MainActor in await run(); print("driver done"); exit(0) } }
    static func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    static func shot(_ name: String, delay: Double = 0.8) async {
        await wait(delay)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.window!.windowNumber)", "\(out)/\(name).png"]
        try? p.run()
        while p.isRunning { await wait(0.05) }
        print("shot \(name) \(memory())")
    }
    static func memory() -> String {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return String(format: "%.1f MB", Double(info.phys_footprint) / 1_048_576)
    }
    static func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        NSApp.sendEvent(e)
    }
    static func pick(_ names: String...) { pane.items.select(names: Set(names)) }
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)") }

    static func run() async {
        let home = NSHomeDirectory(), docs = home + "/Documents"
        setvbuf(stdout, nil, _IOLBF, 0)
        await wait(1.2)
        if let s = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) {
            w.window!.setFrame(CGRect(x: s.frame.midX - 550, y: s.frame.midY - 340, width: 1100, height: 680), display: true)
            print("screen scale \(s.backingScaleFactor)")
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        await wait(1)
        print("idle memory \(memory())")
        pane.navigate(docs)
        await shot("01-list")
        pick("Brand Guide.pdf", "Budget 2026.xlsx", "Contract.docx")
        await shot("02-selected")
        pane.navigate(home + "/Pictures"); pane.setLook(.grid)
        await shot("03-grid", delay: 2.5)
        pane.navigate(home); await shot("04-home-grid")
        w.toggleInspector(nil); pane.navigate(home + "/Pictures")
        await wait(0.6)
        if let f = pane.items.entries.first(where: { $0.kind == .image }) { pick(f.name) }
        await shot("05-inspector", delay: 1.8)
        w.toggleInspector(nil)
        w.newTab(at: docs, background: false); pane.setLook(.list)
        w.newTab(at: home + "/Downloads", background: false)
        w.root.openBeside(home + "/Pictures")
        await shot("06-split", delay: 1.5)
        Shelf.shared.add([docs + "/Contract.docx", home + "/Pictures/Dunes.jpg", docs + "/Brand Guide.pdf"])
        await shot("07-shelf", delay: 1)
        w.root.closeSplit()
        pane.navigate(home); pane.setLook(.map)
        await shot("08-map", delay: 2)
        pane.navigate(docs); pane.setLook(.columns)
        await wait(0.6)
        w.window!.makeFirstResponder(pane.window!.firstResponder)
        key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        await wait(0.5)
        await shot("09-columns")
        pane.setLook(.list); await wait(0.4)
        pane.search("a"); await shot("10-search", delay: 1.5)
        key(53, "\u{1b}"); pane.items.window?.makeFirstResponder(pane.items); key(53, "\u{1b}")
        await wait(0.5)
        w.palette(nil); await wait(0.3)
        (w.root.subviews.compactMap { $0 as? Palette }.first)?.type("do")
        await shot("11-palette", delay: 1)
        w.root.subviews.compactMap { $0 as? Sheet }.forEach { $0.dismiss() }
        pane.navigate(home + "/Downloads"); await wait(0.6)
        pane.items.selectAll(nil); pane.rename(nil)
        await shot("12-rename")
        w.root.subviews.compactMap { $0 as? Sheet }.forEach { $0.dismiss() }
        await wait(0.4)

        // Real operations through the same code the buttons use.
        pane.navigate(docs); await wait(0.6)
        let before = pane.items.entries.count
        pick("Contract.docx"); pane.duplicate(nil); await wait(0.9)
        check(pane.items.entries.contains { $0.name == "Contract copy.docx" } && pane.current.map(\.name) == ["Contract copy.docx"], "duplicate selects the copy")
        await shot("13-toast", delay: 0.1)
        Ops.shared.undo(); await wait(0.9)
        check(pane.items.entries.count == before, "undo duplicate")
        pane.newFolder(nil); await wait(0.9)
        check(pane.items.isRenaming, "new folder starts renaming")
        await shot("14-newfolder", delay: 0.1)
        (w.window!.firstResponder as? NSTextView)?.insertText("Zebra", replacementRange: NSRange(location: 0, length: 10))
        key(36, "\r"); await wait(0.9)
        check(Paths.isDirectory(docs + "/Zebra") && pane.current.first?.name == "Zebra", "typed name is applied and stays selected")
        pick("Notes.md"); pane.cut(nil)
        check(pane.items.cut.count == 1, "cut marks the file")
        pane.navigate(docs + "/Zebra"); await wait(0.5); pane.paste(nil); await wait(0.9)
        check(Paths.exists(docs + "/Zebra/Notes.md") && !Paths.exists(docs + "/Notes.md"), "cut and paste moves")
        Ops.shared.undo(); await wait(0.7)
        check(Paths.exists(docs + "/Notes.md"), "undo move")
        try? "made elsewhere".write(toFile: docs + "/Zebra/outside.txt", atomically: true, encoding: .utf8)
        await wait(1.2)
        check(pane.items.entries.contains { $0.name == "outside.txt" }, "sees changes made by other apps")
        pane.goUp(nil); await wait(0.6)
        check(pane.current.first?.name == "Zebra", "going up selects the folder you left")
        pane.moveToTrash(nil); await wait(0.9)
        check(!Paths.exists(docs + "/Zebra"), "trash"); Ops.shared.undo(); await wait(0.7); check(Paths.exists(docs + "/Zebra"), "undo trash")
        pick("Contract.docx"); pane.transfer(.copy, [docs + "/Contract.docx"], to: home + "/Downloads"); await wait(0.8)
        pane.transfer(.copy, [docs + "/Contract.docx"], to: home + "/Downloads")
        await shot("15-conflict", delay: 0.9)
        w.root.subviews.compactMap { $0 as? Sheet }.forEach { $0.dismiss() }
        await wait(0.5)
        pane.navigate(home + "/Empty"); await shot("16-empty")

        // Clicks through the real event path.
        pane.navigate(home); pane.setLook(.list); await wait(0.7)
        let r = pane.items.convert(pane.items.rect(1), to: nil), at = NSPoint(x: r.minX + 60, y: r.midY)
        for n in 1...2 {
            for t in [NSEvent.EventType.leftMouseUp, .leftMouseDown].reversed() {
                let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber, context: nil, eventNumber: n, clickCount: n, pressure: 1)!
                NSApp.postEvent(e, atStart: false)
            }
        }
        let expected = pane.items.entries[1].path
        await wait(0.9)
        check(pane.folder == expected, "double click opens \(expected) got \(pane.folder)")

        NSApp.appearance = NSAppearance(named: .darkAqua); await wait(0.5)
        pane.navigate(docs); pick("Budget 2026.xlsx"); await shot("17-dark-list")
        pane.navigate(home + "/Pictures"); pane.setLook(.grid); await shot("18-dark-grid", delay: 2)
        pane.setLook(.list)

        // Speed and memory with a very large folder.
        let big = home + "/Big"
        let t0 = DispatchTime.now().uptimeNanoseconds
        pane.navigate(big)
        while pane.items.entries.count < 1000 || pane.items.folder != big { await wait(0.002) }
        print("open 50,000 files: \((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) ms, \(memory())")
        await wait(0.5)
        var worst = 0.0, total = 0.0
        for i in 0..<300 {
            let a = DispatchTime.now().uptimeNanoseconds
            pane.items.scroll(NSPoint(x: 0, y: CGFloat(i) * 61))
            pane.items.tile()
            CATransaction.flush()
            let ms = Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6
            worst = max(worst, ms); total += ms
        }
        print(String(format: "scroll step: average %.2f ms, worst %.2f ms, %@", total / 300, worst, memory()))
        pane.navigate(docs); await wait(1.5)
        print("after leaving big folder \(memory())")
        w.window!.close(); await wait(1.5)
        print("window closed \(memory())")
    }
}
#endif
