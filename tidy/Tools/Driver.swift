#if DRIVER
import AppKit

/// CI only: walks through the app, saves screenshots and prints memory and timing.
@MainActor enum Driver {
    static let out = ProcessInfo.processInfo.environment["TIDY_OUT"] ?? "/tmp/shots"
    static var w: BrowserWindow { BrowserWindow.all.last! }
    static var pane: PaneView { w.root.active }

    static func start() {
        print(String(format: "launch: window up %.0f ms after the process started", sinceLaunch()))
        print("launch stages: " + marks.joined(separator: ", "))
        Task { @MainActor in
            while pane.items.entries.isEmpty { await wait(0.002) }
            print(String(format: "launch: first folder listed after %.0f ms", sinceLaunch()))
            await run(); print("driver done"); exit(0)
        }
    }
    static var marks: [String] = []
    /// How often a pane laid itself out. Scrolling alone should not cause any.
    static var layouts = 0
    static func mark(_ what: String) { marks.append(String(format: "%@ %.0f", what, sinceLaunch())) }
    static func sinceLaunch() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let t = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }
    static func ms(_ since: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - since) / 1e6 }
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
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        let mb = 1_048_576.0
        return String(format: "%.1f MB (heap %.1f used of %.1f)", Double(info.phys_footprint) / mb, Double(heap.size_in_use) / mb, Double(heap.size_allocated) / mb)
    }
    static func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.window!.windowNumber,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        NSApp.sendEvent(e)
    }
    static func pick(_ names: String...) { pane.items.select(names: Set(names)) }
    /// Blank symbols once slipped through because only the layout was checked.
    static func symbolsVisible() -> Bool {
        for name in ["folder", "clock", "chevron.left", "doc.text"] {
            guard let img = Sym.image(name, 13, .medium, CGColor(red: 1, green: 0, blue: 0, alpha: 1)), let data = img.dataProvider?.data as Data? else { return false }
            var solid = 0
            for y in 0..<img.height { for x in 0..<img.width where data[y * img.bytesPerRow + x * 4 + 3] > 200 && data[y * img.bytesPerRow + x * 4 + 2] > 200 { solid += 1 } }
            if solid < 10 || solid > img.width * img.height * 9 / 10 { return false }
        }
        return true
    }
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)") }

    /// A point in a view as global screen coordinates measured from the top left.
    static func screen(_ v: NSView, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let p = v.window!.convertPoint(toScreen: v.convert(NSPoint(x: x, y: y), to: nil))
        return CGPoint(x: p.x, y: NSScreen.screens[0].frame.maxY - p.y)
    }
    static func full(_ name: String) async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let f = w.window!.frame, top = NSScreen.screens[0].frame.maxY - f.maxY
        p.arguments = ["-x", "-C", "-R", "\(Int(f.minX)),\(Int(top)),\(Int(f.width)),\(Int(f.height))", "\(out)/\(name).png"]
        try? p.run()
        while p.isRunning { await wait(0.05) }
    }
    nonisolated static func post(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
    static func mouse(_ pts: [CGPoint], drag: Bool) async {
        let p = pts[0]
        await background { post(.mouseMoved, p); usleep(150_000); post(.leftMouseDown, p); usleep(60_000); post(.leftMouseUp, p) }
    }
    static func mouse(_ a: CGPoint, _ b: CGPoint, middle: (() async -> Void)? = nil) async {
        await background {
            post(.mouseMoved, a); usleep(200_000); post(.leftMouseDown, a); usleep(80_000)
            for i in 1...24 { let f = CGFloat(i) / 24; post(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)); usleep(16_000) }
            usleep(250_000)
        }
        if let middle { await middle() }
        await background { post(.leftMouseDragged, CGPoint(x: b.x + 1, y: b.y)); usleep(60_000); post(.leftMouseUp, b) }
    }
    nonisolated static func background(_ f: @escaping () -> Void) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { f(); c.resume() } }
    }

    static func places(_ name: String) -> [String] {
        let home = NSHomeDirectory()
        return (FileManager.default.enumerator(atPath: home + "/Documents")?.compactMap { $0 as? String } ?? []).filter { Paths.name($0) == name }.map { home + "/Documents/" + $0 }
    }

    /// A slow screenshot in the middle of a drag counts as holding over the folder, and that opens it.
    static func back(_ path: String) async { if pane.folder != path { print("back from \(pane.folder)"); pane.navigate(path); await wait(0.6) } }

    /// The file area is as wide as its pane, a full grid row reaches the right edge, and every visible file sits where it should.
    static func fills() -> String? {
        let v = pane.items
        if abs(v.frame.width - pane.bounds.width) > 20 { return "files \(v.frame.width) wide in a pane \(pane.bounds.width) wide" }
        let firstRow = v.entries.indices.filter { v.rect($0).minY == v.rect(0).minY }
        let free = v.frame.width - v.rect(firstRow.last!).maxX
        if firstRow.count < v.entries.count && free > v.rect(0).width { return "\(free) free beside the first row" }
        for (i, e) in v.entries.enumerated() {
            guard let c = v.cell(for: e) else { continue }
            if c.frame != v.rect(i) { return "\(e.name) is at \(c.frame), not \(v.rect(i))" }
            if let l = c.layer, abs(l.frame.minX - c.frame.minX) > 1 { return "\(e.name) is drawn at \(l.frame), not \(c.frame)" }
            if let l = c.layer?.presentation(), abs(l.frame.minX - c.frame.minX) > 1 { return "\(e.name) still shows at \(l.frame), not \(c.frame)" }
        }
        return nil
    }
    /// Side panels opening and closing over a folder with many files, in a small and a large window, slowly and quickly.
    static func panels() async {
        let many = NSHomeDirectory() + "/Many"
        try? FileManager.default.createDirectory(atPath: many, withIntermediateDirectories: true)
        for n in 1...60 { try? FileManager.default.createDirectory(atPath: many + "/Folder \(n)", withIntermediateDirectories: true) }
        let full = w.window!.frame, back = pane.folder, look = pane.state.look
        pane.navigate(many); pane.setLook(.grid)
        for wide in [CGFloat(720), 1100] {
            w.window!.setFrame(CGRect(x: full.minX, y: full.minY, width: wide, height: full.height), display: true); await wait(0.5)
            for (gap, down) in [(0.9, CGFloat(0)), (0.9, 300), (0.12, 0), (0.05, 300)] {
                pane.items.scroll(NSPoint(x: 0, y: down)); await wait(0.1)
                pick("Folder 2")
                for panel in ["right", "left"] {
                    for _ in 1...2 {
                        if panel == "right" { w.toggleInspector(nil) } else { w.toggleSidebar(nil) }
                        await wait(gap)
                    }
                    await wait(0.9)
                    let bad = fills()
                    check(bad == nil, "files fill the space after the \(panel) sidebar, window \(Int(wide)), pause \(gap), scrolled \(Int(down)) \(bad ?? "")")
                }
                // The button itself, as a person clicks it.
                if gap == 0.9 {
                    let b = w.root.subviews.compactMap { $0 as? SoftButton }.first { $0.toolTip == "Details" }!
                    for _ in 1...2 { await mouse([screen(b, b.bounds.midX, b.bounds.midY)], drag: false); await wait(0.9) }
                    let bad = fills()
                    check(bad == nil, "the same with real clicks \(bad ?? "")")
                }
            }
        }
        w.window!.setFrame(full, display: true)
        pane.navigate(back); pane.setLook(look); await wait(0.6)
    }

    /// Follows a view on screen for half a second and checks that it really moves in small steps.
    static func glide(_ what: String, _ v: NSView, _ start: () -> Void) async {
        var seen: [CGFloat] = [], at: [Int] = [], looks = 0
        let t = DispatchTime.now().uptimeNanoseconds
        start()
        for _ in 1...45 { await wait(0.01); if ms(t) < 300 { looks += 1 }; if let x = v.layer?.presentation()?.frame.minX, x != seen.last { seen.append(x); at.append(Int(ms(t))) } }
        // Per frame of 1/60 s, because a slow test Mac sometimes looks only every third frame. A jump of the whole
        // width (284 points) still fails when it is seen up to three frames late.
        let step = zip(zip(seen, seen.dropFirst()), zip(at, at.dropFirst())).map { abs($0.1 - $0.0) / max(1, CGFloat($1.1 - $1.0) / 16.7) }.max() ?? 0
        print("Reduce Motion on this Mac: \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), positions \(seen.map { Int($0) }) at ms \(at)")
        // Moving for the whole time means most looks find it somewhere new. A view that jumps is seen in two places at most.
        check(seen.count >= max(4, min(9, looks / 2 + 1)) && step < 80, "\(what) is animated: \(seen.count) positions in \(looks) looks, largest step \(Int(step)) points a frame")
    }
    static func row(_ n: String) -> CGPoint {
        guard let i = pane.items.entries.firstIndex(where: { $0.name == n }) else {
            check(false, "\(n) should be listed in \(pane.folder), which shows \(pane.items.folder): \(pane.items.entries.map(\.name))")
            return screen(pane.items, 10, pane.items.bounds.maxY - 4)
        }
        let r = pane.items.rect(i)
        return screen(pane.items, r.minX + 60, r.midY)
    }

    /// Repeats drags, undo and the split view quickly, to catch faults that only show up now and then.
    static func stress() async {
        let home = NSHomeDirectory(), docs = home + "/Documents"
        for n in 1...10 {
            print("stress \(n)")
            pane.navigate(docs); await wait(0.4)
            pick("Logo.svg", "Notes.md", "schema.sql"); await wait(0.1)
            await mouse(row("Notes.md"), row("Taxes")); await wait(0.7)
            check(Paths.exists(docs + "/Taxes/Notes.md"), "stress \(n) drag three")
            Ops.shared.undo(); await wait(n % 2 == 0 ? 0.1 : 0.6)
            w.root.openBeside(home + "/Pictures"); await wait(n % 3 == 0 ? 0.1 : 0.5)
            w.root.focusOther(); await wait(0.3)
            let other = w.root.panes[1].items
            await mouse(row("Notes.md"), screen(other, 120, other.bounds.maxY - 60)); await wait(0.7)
            check(Paths.exists(home + "/Pictures/Notes.md"), "stress \(n) drag across")
            Ops.shared.undo(); await wait(0.5)
            check(Paths.exists(docs + "/Notes.md"), "stress \(n) undo")
            w.root.closeSplit(); await wait(0.2)
        }
        print("stress done")
    }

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
        check(symbolsVisible(), "symbols are drawn")
        if ProcessInfo.processInfo.environment["TIDY_HOLD"] != nil { pane.navigate(docs); await wait(1); print("hold \(memory())"); await wait(ProcessInfo.processInfo.environment["TIDY_HOLD"] == "long" ? 12 : 0.5); print("hold end \(memory())"); return }
        if ProcessInfo.processInfo.environment["TIDY_STRESS"] != nil { await stress(); return }
        pane.navigate(docs)
        await shot("01-list")
        pick("Brand Guide.pdf", "Budget 2026.xlsx", "Contract.docx")
        await shot("02-selected")
        pane.navigate(home + "/Pictures"); pane.setLook(.grid)
        await shot("03-grid", delay: 2.5)
        pick("Fjord.jpg", "Lavender.jpg"); await shot("03b-grid-selected", delay: 0.5); pane.items.deselect()
        pane.navigate(home); await shot("04-home-grid")
        w.toggleInspector(nil); pane.navigate(home + "/Pictures")
        await wait(0.6)
        if let f = pane.items.entries.first(where: { $0.kind == .image }) { pick(f.name) }
        await shot("05-inspector", delay: 1.8)
        w.toggleInspector(nil); await wait(0.6)
        await shot("05b-inspector-closed", delay: 0.1)
        await panels()
        w.newTab(at: docs, background: false); pane.setLook(.list)
        w.newTab(at: home + "/Downloads", background: false)
        w.root.openBeside(home + "/Pictures")
        await shot("06-split", delay: 1.5)
        Shelf.shared.add([docs + "/Contract.docx", home + "/Pictures/Dunes.jpg", docs + "/Brand Guide.pdf"])
        await shot("07-shelf", delay: 1)
        w.root.closeSplit(); await wait(0.4)
        pane.navigate(docs); pane.setLook(.list); await wait(0.5)
        let shelf = w.root.shelf, room = pane.frame
        check(shelf.isHidden && w.root.shelfState == .hidden, "the shelf is hidden even while it holds files")
        await glide("opening the shelf", shelf) { w.toggleShelf(nil) }
        await glide("closing the shelf", shelf) { w.toggleShelf(nil) }; await wait(0.4)
        w.toggleShelf(nil)
        await shot("07c-shelf-open", delay: 0.9)
        check(!shelf.isHidden && abs(shelf.frame.maxX - (w.root.bounds.width - Metric.gap)) < 1 && shelf.frame.height == pane.frame.height && pane.frame.maxX < shelf.frame.minX, "the shelf is a full right sidebar and the files make room")
        pane.setLook(.grid); await shot("07d-shelved-grid", delay: 1)
        check(fills() == nil, "the grid fits beside the shelf \(fills() ?? "")")
        w.toggleInspector(nil); await wait(0.6); check(pane.frame.maxX < shelf.frame.minX, "the shelf and the details panel share the right side"); w.toggleInspector(nil); await wait(0.6)
        w.toggleShelf(nil); await wait(0.9)
        check(shelf.isHidden && pane.frame == room && fills() == nil, "closing the shelf gives the space back \(fills() ?? "")")
        pane.setLook(.list)
        Shelf.shared.clear(); await wait(0.4)
        pane.navigate(home); pane.setLook(.size)
        await shot("08-size", delay: 2)
        let sizes = pane.items.entries.map { $0.size < 0 ? Sizes.shared.known[$0.path] ?? -1 : $0.size }
        check(sizes == sizes.sorted(by: >) && (sizes.first ?? 0) > 0 && !sizes.contains(-1), "the Size view lists the biggest first, folders included \(sizes)")
        check(!pane.items.counting, "every folder has a size")
        // Every folder inside is known from counting this one, so it opens complete.
        pane.navigate(docs); await wait(0.25)
        check(pane.items.folder == docs && !pane.items.counting, "a folder inside opens with its sizes ready")
        // Without sizes, nothing claims a share of the total.
        Sizes.shared.forget(under: docs); pane.items.measuredChanged()
        check(pane.items.counting, "missing sizes are noticed"); await shot("08b-counting", delay: 0)
        pane.navigate(home); pane.navigate(docs); pane.navigate(home); await wait(0.1); pane.navigate(docs)
        await wait(1.5)
        check(pane.items.folder == docs && !pane.items.counting, "going back and forth while counting still finishes"); await shot("08c-counted", delay: 0)
        pane.navigate(home); await wait(0.6)
        pane.setLook(.list); await wait(0.3)
        check(pane.order.key == .name && pane.items.entries.first?.name == pane.items.entries.sorted { Sorter.natural($0.name, $1.name) < 0 }.first { $0.isFolder }?.name, "leaving the Size view restores the usual order")
        pane.navigate(docs); await wait(0.5)
        pane.sort(by: .added); await wait(0.4)
        check(pane.items.sections.first?.title == "Today" && !pane.order.ascending, "date added has dividers \(pane.items.sections)")
        pick("Notes.md"); await shot("27-date-added")
        w.show(SortPanel(pane, from: w.root.subviews.compactMap { $0 as? PaneView }.first!.subviews.compactMap { $0 as? SoftButton }.first { $0.toolTip == "Sort and view options" }!))
        await shot("28-sort-panel")
        w.root.subviews.compactMap { $0 as? Sheet }.forEach { $0.dismiss() }
        pane.sort(by: .modified); pane.setLook(.grid); await shot("29-dividers-grid", delay: 1.2)
        // Every file must be found again at its own place, dividers or not.
        for l in [Look.grid, .list, .size] {
            pane.setLook(l); await wait(0.3)
            check(pane.items.entries.indices.allSatisfy { pane.items.index(at: CGPoint(x: pane.items.rect($0).midX, y: pane.items.rect($0).midY)) == $0 }, "clicks land on the right file in \(l)")
        }
        pane.setLook(.grid); await wait(0.3)
        pane.items.select(IndexSet(integer: 0), lead: 0); w.window!.makeFirstResponder(pane.items)
        for _ in 0..<40 { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
        check((pane.items.selection.first ?? 0) >= (pane.items.sections.last?.start ?? 0), "arrow keys walk through every divider")
        for _ in 0..<40 { key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!)) }
        check((pane.items.selection.first ?? 99) < (pane.items.sections.dropFirst().first?.start ?? 99), "and back to the top")
        pane.sort(by: .kind); pane.setLook(.list); await shot("30-kinds")
        pane.sort(by: .name); pane.items.deselect(); await wait(0.3)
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

        // A real mouse, moved by the system.
        pane.navigate(docs); pane.items.deselect(); await wait(0.8)
        let tabsBefore = w.root.tabs.subviews.count
        let plus = w.root.tabs.subviews.compactMap { $0 as? SoftButton }.last!
        await mouse([screen(plus, plus.bounds.midX, plus.bounds.midY)], drag: false); await wait(0.8)
        check(w.root.tabs.subviews.count == tabsBefore + 1, "clicking + opens a tab")
        w.closeCurrentTab(nil); await wait(0.8)
        let from = row("Logo.svg"), into = row("Travel")
        await mouse(from, into, middle: { await full("19-dragging") }); await wait(1.2)
        check(Paths.exists(docs + "/Travel/Logo.svg") && !Paths.exists(docs + "/Logo.svg"), "dragging a file onto a folder moves it")
        Ops.shared.undo(); await wait(0.9)
        await back(docs)
        pick("Logo.svg", "Notes.md", "schema.sql"); await wait(0.3)
        await mouse(row("Notes.md"), row("Taxes"), middle: { await full("25-dragging-many") }); await wait(1.2)
        check(Paths.exists(docs + "/Taxes/Notes.md") && Paths.exists(docs + "/Taxes/schema.sql"), "dragging three files moves all of them")
        print("Notes.md is in \(places("Notes.md"))")
        Ops.shared.undo(); await wait(0.9)
        check(Paths.exists(docs + "/Notes.md") && Paths.exists(docs + "/Logo.svg"), "undo brings all three back")
        await back(docs)
        // Letting go just before, while and just after the folder underneath springs open.
        for hold in [0.35, 0.45, 0.5, 0.55, 0.65] {
            pick("Logo.svg", "Notes.md", "schema.sql"); await wait(0.2)
            await mouse(row("Notes.md"), row("Taxes"), middle: { await wait(hold) })
            for _ in 1...60 { if Paths.exists(docs + "/Taxes/Notes.md") && Paths.exists(docs + "/Taxes/schema.sql") { break }; await wait(0.05) }
            check(places("Notes.md") == [docs + "/Taxes/Notes.md"] && Paths.exists(docs + "/Taxes/schema.sql"), "letting go after \(hold) s lands in the folder, now showing \(pane.folder): \(places("Notes.md"))")
            await wait(0.4)
            if !Paths.exists(docs + "/Notes.md") { Ops.shared.undo(); await wait(0.9) }
            await back(docs)
        }
        await mouse(row("Notes.md"), row("Taxes"), middle: { await wait(1.3) }); await wait(1.2)
        check(pane.folder == docs + "/Taxes", "holding a drag over a folder opens it")
        check(Paths.exists(docs + "/Taxes/Notes.md") && !Paths.exists(docs + "/Notes.md"), "dropping in the opened folder moves the file there")
        Ops.shared.undo(); await wait(0.9)
        check(Paths.exists(docs + "/Notes.md") && !pane.items.entries.contains { $0.name == "Notes.md" }, "undo takes it out of the opened folder again")
        await back(docs)
        w.root.openBeside(home + "/Pictures"); await wait(1)
        w.root.focusOther(); await wait(0.3)
        let r2 = w.root.panes[1].items
        await mouse(row("Notes.md"), screen(r2, 120, r2.bounds.maxY - 60), middle: { await full("26-drop-zone") }); await wait(1.2)
        check(Paths.exists(home + "/Pictures/Notes.md"), "dragging to the other pane moves it")
        Ops.shared.undo(); await wait(0.9)
        w.root.closeSplit(); await wait(0.5)
        pane.items.deselect(); Prefs.folderSizes = true; pane.prefsChanged(); await shot("20-sizes", delay: 1.4); Prefs.folderSizes = false
        pane.showRecent(nil); await shot("21-recent", delay: 1.4)
        pane.navigate(home); await wait(0.5)
        try? FileManager.default.copyItem(atPath: home + "/Pictures/Dunes.jpg", toPath: home + "/Downloads/Dunes (1).jpg")
        pane.findDuplicates(nil); await shot("22-duplicates", delay: 1.8)
        check(pane.current.count >= 1 && !pane.current.contains { $0.name == "Dunes.jpg" }, "duplicates preselects the copies")

        pane.navigate(home + "/Pictures"); await wait(0.8); pick("Fjord.jpg"); pane.quickLook(nil); await wait(1.5)
        check(NSApp.windows.contains { $0.className.contains("QLPreviewPanel") && $0.isVisible }, "Quick Look opens")
        await full("23-quicklook")
        pane.quickLook(nil); await wait(0.6)

        NSApp.appearance = NSAppearance(named: .darkAqua); await wait(0.5)
        pane.navigate(docs); await wait(0.6); pick("Budget 2026.xlsx"); await shot("17-dark-list")
        pane.navigate(home + "/Pictures"); pane.setLook(.grid); await shot("18-dark-grid", delay: 2)
        pane.setLook(.list)

        // The shelf with a real mouse.
        pane.navigate(docs); await wait(0.8)
        let s0 = w.root.shelf, r0 = w.root
        func corner() -> CGPoint { screen(r0, r0.bounds.width - 40, r0.bounds.height - 60) }
        func edge() -> CGPoint { screen(r0, r0.bounds.width - 18, 260) }
        func onShelf(_ n: String) -> CGPoint {
            guard let (v, p) = s0.rowPoint(docs + "/" + n) else { check(false, "\(n) should be on the shelf"); return screen(s0, 90, 90) }
            return screen(v, p.x, p.y)
        }
        // A short drag inside the folder must leave it hidden.
        let a = row("Notes.md")
        await mouse(a, CGPoint(x: a.x + 60, y: a.y + 30)) { check(s0.isHidden, "a drag inside the folder leaves the shelf hidden"); await full("31a-drag-hint") }
        await wait(0.8); await back(docs)
        check(s0.isHidden && Shelf.shared.paths.isEmpty && Paths.exists(docs + "/Notes.md"), "and nothing moves")
        // The slide during a drag, without a mouse so it can be followed closely.
        await glide("the shelf sliding in during a drag", s0) { r0.slideIn(.over) }
        r0.hideShelf(); await wait(0.6)
        // Out to the corner and back again: it comes and goes.
        await mouse(row("Notes.md"), corner()) {
            check(!s0.isHidden && r0.shelfState == .over, "dragging a file to the bottom right corner brings the shelf in")
            await full("31b-drag-to-corner")
            let c = corner(), mid = screen(pane, 200, pane.bounds.height - 60)
            await background { for i in 1...12 { let f = CGFloat(i) / 12; post(.leftMouseDragged, CGPoint(x: c.x + (mid.x - c.x) * f, y: c.y + (mid.y - c.y) * f)); usleep(16_000) }; usleep(600_000) }
            check(r0.shelfState == .hidden, "moving away sends it off again")
            await background { for i in 1...12 { let f = CGFloat(i) / 12; post(.leftMouseDragged, CGPoint(x: mid.x + (c.x - mid.x) * f, y: mid.y + (c.y - mid.y) * f)); usleep(16_000) }; usleep(500_000) }
        }
        await wait(0.9)
        check(Shelf.shared.paths == [docs + "/Notes.md"] && r0.shelfState == .docked && Paths.exists(docs + "/Notes.md"), "dropping it there keeps it on the shelf and the file stays where it is \(Shelf.shared.paths) \(r0.shelfState)")
        w.toggleShelf(nil); await wait(0.7)
        await mouse(row("Logo.svg"), edge()); await wait(0.9)
        check(Shelf.shared.paths.count == 2 && r0.shelfState == .docked, "the right edge works the same way")
        // The folder drag from the request.
        await mouse(row("Taxes"), screen(s0, 130, s0.bounds.height - 120)); await wait(0.9)
        check(Shelf.shared.paths.count == 3, "a folder can be dropped on the open shelf")
        await shot("31-on-shelf", delay: 0.1)
        // One at a time.
        await mouse(onShelf("Logo.svg"), row("Travel")); await wait(1.2)
        check(Paths.exists(docs + "/Travel/Logo.svg") && Set(Shelf.shared.paths) == [docs + "/Notes.md", docs + "/Taxes"], "one file can be dragged out on its own")
        Ops.shared.undo(); await wait(0.9)
        await back(docs)
        // All together.
        Shelf.shared.add([docs + "/Logo.svg", docs + "/Contract.docx"]); await wait(0.5)
        pick("Budget 2026.xlsx")
        await mouse([onShelf("Logo.svg")], drag: false); await wait(0.3)
        check(s0.selection == [docs + "/Logo.svg"], "a click selects one file on the shelf")
        check(NSApp.target(forAction: #selector(PaneView.moveToTrash(_:))) == nil, "Move to Trash cannot reach the folder while the shelf has the focus")
        NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil); await wait(0.2)
        check(s0.selection.count == 4 && pane.items.selection.isEmpty, "Select All selects everything on the shelf and nothing in the folder")
        await shot("31c-shelf-all", delay: 0.2)
        await mouse(onShelf("Notes.md"), row("Travel")) { await full("31d-dragging-all") }
        await wait(1.3)
        check(["Notes.md", "Logo.svg", "Contract.docx", "Taxes"].allSatisfy { Paths.exists(docs + "/Travel/" + $0) } && Shelf.shared.paths.isEmpty, "a selection is dragged out together")
        await wait(0.8)
        check(s0.isHidden, "an empty shelf hides itself")
        Ops.shared.undo(); await wait(1)
        await back(docs)
        check(["Notes.md", "Logo.svg", "Contract.docx", "Taxes"].allSatisfy { Paths.exists(docs + "/" + $0) }, "undo brings all of them back")
        Shelf.shared.add([docs + "/Notes.md"]); w.toggleShelf(nil); await wait(0.6)
        Shelf.shared.clear(); await wait(1)
        check(s0.isHidden && Paths.exists(docs + "/Notes.md"), "clearing the shelf closes it and leaves the files alone")

        // 0.2 crashed when the pointer was below the last row of a grid. Every spot is tried here, with few files and many, with and without dividers.
        let few = home + "/Few"
        try? FileManager.default.createDirectory(atPath: few, withIntermediateDirectories: true)
        for n in 1...3 { try? "note".write(toFile: few + "/note \(n).txt", atomically: true, encoding: .utf8) }
        var wrong = 0
        for folder in [few, docs] {
            pane.navigate(folder); await wait(0.5)
            for l in [Look.grid, .list, .size] { for k in [SortKey.name, .added] {
                pane.setLook(l); pane.sort(by: k)
                let v = pane.items
                for y in stride(from: CGFloat(-50), through: max(v.bounds.height, 900) + 3000, by: 9) {
                    for x in stride(from: CGFloat(-20), through: v.bounds.width + 40, by: 31) {
                        // Rows answer for their whole height, even just outside the edges.
                        if let i = v.index(at: CGPoint(x: x, y: y)), !v.rect(i).insetBy(dx: l == .grid ? 0 : -60, dy: 0).contains(CGPoint(x: x, y: y)) { wrong += 1 }
                    }
                }
            } }
        }
        check(wrong == 0, "every spot finds the right file or none (\(wrong) wrong)")
        pane.navigate(few); pane.setLook(.grid); pane.sort(by: .name); await wait(0.6)
        let under = screen(pane.items, 80, pane.items.visibleRect.maxY - 12), first = pane.items.rect(0)
        await background { for i in 0...30 { post(.mouseMoved, CGPoint(x: under.x + CGFloat(i) * 12, y: under.y - CGFloat(i % 5) * 20)); usleep(12_000) } }
        await mouse(screen(pane.items, first.midX, first.minY + 40), under); await wait(0.6)
        check(Paths.exists(few + "/note 1.txt") && pane.items.entries.count == 3, "pointing and dragging below the last row is safe")
        pane.setLook(.list)

        // Speed and memory with a very large folder.
        let big = home + "/Big"
        for _ in 0..<2 {
            let z = DispatchTime.now().uptimeNanoseconds
            var seen = 0
            try? Scan.each(big) { _ in seen += 1; return true }
            print(String(format: "50,000 files: system call alone %.0f ms (%d)", ms(z), seen))
            let a = DispatchTime.now().uptimeNanoseconds
            let raw = (try? Scan.list(big, hidden: false)) ?? []
            let read = ms(a), b = DispatchTime.now().uptimeNanoseconds
            let byName = Sorter.sort(raw, by: SortOrder())
            let name = ms(b), c = DispatchTime.now().uptimeNanoseconds
            _ = Sorter.sort(raw, by: SortOrder(key: .kind))
            print(String(format: "50,000 files: read %.0f ms, sort by name %.0f ms, sort by kind %.0f ms (%d)", read, name, ms(c), byName.count))
        }
        let t0 = DispatchTime.now().uptimeNanoseconds
        pane.navigate(big)
        while pane.items.entries.count < 1000 || pane.items.folder != big { await wait(0.002) }
        print("open 50,000 files: \((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) ms, \(memory())")
        await wait(0.5)
        // Shared test machines vary a lot, so each measurement runs three times. Compare the fastest passes.
        for pass in 1...3 {
            var worst = 0.0, total = 0.0
            layouts = 0
            for i in 0..<300 {
                let a = DispatchTime.now().uptimeNanoseconds
                pane.items.scroll(NSPoint(x: 0, y: CGFloat(i) * 61))
                pane.items.tile()
                CATransaction.flush()
                let t = ms(a)
                worst = max(worst, t); total += t
            }
            print(String(format: "scroll step, pass %d: average %.2f ms, worst %.2f ms, %d pane layouts, %@", pass, total / 300, worst, layouts, memory()))
        }
        await shot("24-scrolled", delay: 0.4)
        let g0 = DispatchTime.now().uptimeNanoseconds
        pane.sort(by: .added)
        print(String(format: "sort 50,000 files by date added with dividers: %.0f ms, %@", ms(g0), memory()))
        for pass in 1...3 {
            var total = 0.0, worst = 0.0
            for i in 0..<300 {
                let a = DispatchTime.now().uptimeNanoseconds
                pane.items.scroll(NSPoint(x: 0, y: CGFloat(i) * 61))
                pane.items.tile()
                CATransaction.flush()
                let t = ms(a); worst = max(worst, t); total += t
            }
            print(String(format: "scroll step with dividers, pass %d: average %.2f ms, worst %.2f ms", pass, total / 300, worst))
        }
        pane.sort(by: .name)
        // Whole screens at a time, as a hard flick does.
        for pass in 1...3 {
            var flick = 0.0, flickWorst = 0.0
            for i in 0..<60 {
                let a = DispatchTime.now().uptimeNanoseconds
                pane.items.scroll(NSPoint(x: 0, y: 30_000 + CGFloat(i) * 700))
                pane.items.tile()
                CATransaction.flush()
                let t = ms(a)
                flick += t; flickWorst = max(flickWorst, t)
            }
            print(String(format: "full page redraw, pass %d: average %.2f ms, worst %.2f ms", pass, flick / 60, flickWorst))
        }
        pane.navigate(docs); await wait(2.5)
        print("after leaving big folder \(memory())")
        w.window!.close(); await wait(1.5)
        print("window closed \(memory())")
        let foot = Process()
        foot.executableURL = URL(fileURLWithPath: "/bin/sh")
        foot.arguments = ["-c", "heap -sortBySize \(getpid()) 2>/dev/null | head -45 | cut -c1-130"]
        try? foot.run(); foot.waitUntilExit()
    }
}
#endif
