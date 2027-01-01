import AppKit

struct Place { var title: String, path: String, symbol: String, removable = false, ejectable = false, usage: Double? = nil }

@MainActor enum Places {
    static let changed = Notification.Name("tidy.places")
    /// Not a folder: opens the list of recently changed files.
    static let recent = "tidy:recent"
    static func favorites() -> [Place] {
        let h = NSHomeDirectory()
        var list = [Place(title: "Recent", path: recent, symbol: "clock"), Place(title: "Home", path: h, symbol: "house"), Place(title: "Desktop", path: h + "/Desktop", symbol: "menubar.dock.rectangle"),
                    Place(title: "Documents", path: h + "/Documents", symbol: "doc"), Place(title: "Downloads", path: h + "/Downloads", symbol: "arrow.down.circle"),
                    Place(title: "Pictures", path: h + "/Pictures", symbol: "photo"), Place(title: "Movies", path: h + "/Movies", symbol: "film"),
                    Place(title: "Music", path: h + "/Music", symbol: "music.note"), Place(title: "Applications", path: "/Applications", symbol: "square.grid.2x2")]
        list += Prefs.pins.filter { Paths.isDirectory($0) }.map { Place(title: PathBar.title($0), path: $0, symbol: "folder", removable: true) }
        return list
    }
    static func locations() -> [Place] {
        var out: [Place] = []
        let cloud = NSHomeDirectory() + "/Library/Mobile Documents/com~apple~CloudDocs"
        if Paths.exists(cloud) { out.append(Place(title: "iCloud Drive", path: cloud, symbol: "icloud")) }
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsBrowsableKey]
        for u in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [] {
            guard let v = try? u.resourceValues(forKeys: keys), v.volumeIsBrowsable != false else { continue }
            let total = Double(v.volumeTotalCapacity ?? 0), free = Double(FileJob.freeSpace(u.path) ?? 0)
            let root = u.path == "/"
            out.append(Place(title: v.volumeName ?? u.lastPathComponent, path: u.path,
                             symbol: v.volumeIsLocal == false ? "network" : root || v.volumeIsInternal == true ? "internaldrive" : "externaldrive",
                             ejectable: !root && (v.volumeIsEjectable == true || v.volumeIsRemovable == true || v.volumeIsInternal != true || v.volumeIsLocal == false),
                             usage: total > 0 ? max(0, min(1, 1 - free / total)) : nil))
        }
        out.append(Place(title: "Trash", path: NSHomeDirectory() + "/.Trash", symbol: "trash"))
        return out
    }
    static func pin(_ paths: [String]) {
        for p in paths where !Prefs.pins.contains(p) && !favorites().contains(where: { $0.path == p }) { Prefs.pins.append(p) }
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static func unpin(_ p: String) { Prefs.pins.removeAll { $0 == p }; NotificationCenter.default.post(name: changed, object: nil) }
}

final class PlaceRow: Box {
    let place: Place
    private let icon = Quiet(), label = TextLayer(), track = Quiet(), bar = Quiet()
    private var hovering = false, dropping = false
    private var eject: SoftButton?
    var isOn = false { didSet { if isOn != oldValue { needsLayout = true; if isOn { Motion.scale(icon, from: 0.8) } } } }
    var go: ((String, Bool) -> Void)?
    var drop: ((NSDraggingInfo, String, NSDragOperation) -> Bool)?

    init(_ p: Place) {
        place = p
        super.init(radius: 7)
        for l in [icon, label, track, bar] { layer?.addSublayer(l) }
        if p.path != Places.recent { registerForDraggedTypes(Drag.types) }
        toolTip = p.path == Places.recent ? "Files changed in the last week" : Format.short(p.path) + (p.usage.map { "  ·  \(Int($0 * 100))% full" } ?? "")
        if p.ejectable {
            let b = SoftButton("eject.fill", tip: "Eject") {
                let u = URL(fileURLWithPath: p.path)
                FileManager.default.unmountVolume(at: u, options: [.allPartitionsAndEjectDisk]) { e in
                    DispatchQueue.main.async { Ops.shared.toast(e.map { $0.localizedDescription } ?? "\(p.title) can be unplugged", symbol: e == nil ? "eject" : "exclamationmark.triangle") }
                }
            }
            b.symbolSize = 9
            addSubview(b)
            eject = b
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(p.title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        // The highlight for the current place is one shared pill that the sidebar slides from row to row.
        setFill(dropping ? T.select : hovering && !isOn ? T.hover : nil, soft: !hovering && !dropping)
        let c = isOn ? T.accentText : T.dark ? CGColor(gray: 1, alpha: 0.6) : CGColor(gray: 0, alpha: 0.55)
        if let img = Sym.image(place.symbol, 12.5, .medium, c, scale: scale) {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: (18 - w / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
        }
        let showBar = place.usage != nil
        label.set(place.title, isOn ? Txt.bodyMedium : Txt.body, T.text, width: bounds.width - 38 - (showBar ? 40 : 6) - (eject != nil ? 20 : 0), scale: scale, truncate: .end)
        label.place(34, (bounds.height - label.bounds.height) / 2)
        if let u = place.usage {
            let x = bounds.width - 38
            track.cornerRadius = 1.5; bar.cornerRadius = 1.5
            track.frame = CGRect(x: x, y: bounds.midY - 1.5, width: 28, height: 3)
            bar.frame = CGRect(x: x, y: bounds.midY - 1.5, width: max(3, 28 * u), height: 3)
            track.backgroundColor = T.press
            bar.backgroundColor = u > 0.92 ? T.danger : T.second
        }
        eject?.frame = CGRect(x: bounds.width - 60, y: (bounds.height - 18) / 2, width: 20, height: 18)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsLayout = true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { go?(place.path, e.modifierFlags.contains(.command)) } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { go?(place.path, false); return true }
    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let t = m.addItem(withTitle: "Open in New Tab", action: #selector(openTab), keyEquivalent: "")
        t.target = self
        if place.removable { let i = m.addItem(withTitle: "Remove from Sidebar", action: #selector(unpin), keyEquivalent: ""); i.target = self }
        return m
    }
    @objc private func openTab() { go?(place.path, true) }
    @objc private func unpin() { Places.unpin(place.path) }

    private func op(_ i: NSDraggingInfo) -> NSDragOperation {
        if place.path.hasSuffix("/.Trash") { return Drag.list(i).isEmpty ? [] : .move }
        return Drag.operation(i, into: place.path)
    }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        let o = op(i)
        dropping = o != []
        if dropping { Motion.scale(icon, from: 1.25) }
        needsLayout = true
        return o
    }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { op(i) }
    override func draggingExited(_ i: NSDraggingInfo?) { dropping = false; needsLayout = true }
    override func draggingEnded(_ i: NSDraggingInfo) { draggingExited(i) }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        if place.path.hasSuffix("/.Trash") { Ops.shared.trash(Drag.list(i)) {}; return true }
        return drop?(i, place.path, op(i)) ?? false
    }
}

/// Files parked for later. They stay where they are on disk; the shelf only remembers them.
@MainActor final class Shelf {
    static let shared = Shelf()
    static let changed = Notification.Name("tidy.shelf")
    private(set) var paths: [String] = Prefs.shelf.filter(Paths.exists)
    /// The same paths, for the quick "is this file on the shelf" that every row asks.
    private(set) lazy var held = Set(paths)
    func add(_ list: [String]) {
        for p in list where held.insert(p).inserted { paths.append(p) }
        save()
    }
    func remove(_ list: Set<String>) { paths.removeAll { list.contains($0) }; save() }
    func clear() { paths = []; save() }
    /// Forgets files that have since been moved or deleted.
    func prune() { let here = paths.filter(Paths.exists); if here.count != paths.count { paths = here; save() } }
    private func save() { held = Set(paths); Prefs.shelf = paths; NotificationCenter.default.post(name: Shelf.changed, object: nil) }
}

/// One file on the shelf. Clicks and drags are handled by the shelf itself.
final class ShelfRow: Box {
    let path: String
    private let entry: Entry?
    private let icon = Quiet(), name = TextLayer(), detail = TextLayer()
    private let drop = SoftButton("xmark", tip: "Take off the shelf")
    var full = false { didSet { if full != oldValue { needsLayout = true } } }

    init(_ path: String) {
        self.path = path
        entry = Scan.stat(path)
        super.init(radius: 7)
        for l in [icon, name, detail] as [CALayer] { layer?.addSublayer(l) }
        icon.contentsGravity = .resizeAspect
        drop.symbolSize = 8
        drop.tint = { T.third }
        drop.action = { Shelf.shared.remove([path]) }
        addSubview(drop)
        toolTip = Format.trail(path)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        setAccessibilityLabel(Paths.name(path))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self ? nil : h }

    private func twoLines(_ width: CGFloat) -> Bool { Txt.width(Paths.name(path), Txt.body) > width - 66 }
    func tall(_ width: CGFloat) -> CGFloat { full ? (twoLines(width) ? 58 : 42) : 27 }
    var image: CGImage? { icon.contents.map { $0 as! CGImage } }
    var iconFrame: CGRect { icon.frame }

    override func layout() {
        super.layout()
        let side: CGFloat = full ? 28 : 18, left: CGFloat = full ? 44 : 34
        icon.frame = CGRect(x: full ? 9 : 10, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        icon.contentsScale = scale
        if let e = entry {
            icon.contents = Thumbs.shared.cached(e, size: side, scale: scale) ?? Art.icon(for: e, size: side, scale: scale)
            if Thumbs.wants(e), Thumbs.shared.cached(e, size: side, scale: scale) == nil {
                _ = Thumbs.shared.load(e, size: side, scale: scale) { [weak self] in self?.icon.contents = $0 }
            }
        }
        drop.isHidden = !full
        drop.frame = CGRect(x: bounds.width - 23, y: ((bounds.height - 18) / 2).rounded(), width: 18, height: 18)
        let lines = full && twoLines(bounds.width) ? 2 : 1
        name.set(Paths.name(path), Txt.body, T.text, width: bounds.width - left - (full ? 24 : 8), lines: lines, scale: scale)
        guard full else { detail.clear(); name.place(left, (bounds.height - name.bounds.height) / 2); return }
        let bytes = entry.flatMap { $0.size < 0 ? Sizes.shared.known[path] : $0.size }
        detail.set([bytes.map(Format.bytes), Format.trail(Paths.parent(path))].compactMap { $0 }.joined(separator: "  ·  "), Txt.small, T.third, width: bounds.width - left - 24, scale: scale, truncate: .end)
        name.place(left, (bounds.height - name.bounds.height - detail.bounds.height) / 2)
        detail.place(left, name.frame.maxY)
    }
}

/// Small, it lists the newest files at the foot of the sidebar. Open, it takes over the whole sidebar.
final class ShelfView: Box, NSDraggingSource {
    private let title = Label("Shelf", Txt.tiny, { T.second }), hint = Label("", Txt.small, { T.third }), rest = Label("", Txt.small, { T.third })
    private let clear = SoftButton("xmark", tip: "Clear shelf") { Shelf.shared.clear() }
    private let expand = SoftButton("chevron.up", tip: "Open the shelf")
    private lazy var moveButton = Sheet.primary("Move here") { [weak self] in self?.moveHere() }
    private lazy var copyButton = Sheet.plain("Copy here") { [weak self] in self?.copyHere() }
    private let scroll = NSScrollView(), content = Box()
    private var rows: [ShelfRow] = []
    private var dropping = false
    private var dragged: [String] = []
    private(set) var open = false
    weak var root: RootView?
    private let few = 3, many = 300

    init() {
        super.init(radius: 10)
        layer?.masksToBounds = true
        clear.symbolSize = 8.5
        expand.symbolSize = 9.5
        expand.action = { [weak self] in self.map { $0.setOpen(!$0.open) } }
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        for v in [scroll, title, hint, rest, clear, expand, copyButton, moveButton] as [NSView] { addSubview(v) }
        hint.centered = true
        registerForDraggedTypes(Drag.types)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: Shelf.changed, object: nil)
        fillRows()
    }
    required init?(coder: NSCoder) { fatalError() }

    var tall: CGFloat {
        let n = Shelf.shared.paths.count
        return n == 0 ? 34 : 30 + CGFloat(min(n, few)) * 27 + (n > few ? 20 : 0) + 6
    }

    /// Newest first. Rows for files that stay are kept, so only new ones animate in.
    private func fillRows() {
        let want = Array(Shelf.shared.paths.reversed().prefix(open ? many : few))
        var old = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
        rows = want.map { p in
            let r = old.removeValue(forKey: p) ?? ShelfRow(p)
            r.full = open
            if r.superview == nil { content.addSubview(r) }
            return r
        }
        old.values.forEach { $0.removeFromSuperview() }
        needsLayout = true
    }

    @objc private func changed() {
        if open && Shelf.shared.paths.isEmpty { setOpen(false); return }
        let before = Set(rows.map(\.path)), places = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.frame) })
        fillRows()
        settle()
        for r in rows {
            if let was = places[r.path] { Motion.slide(r.layer, from: CGPoint(x: 0, y: was.minY - r.frame.minY)) }
            else if !before.contains(r.path) { Motion.fade(r.layer, from: 0, to: 1, 0.2); Motion.scale(r.layer, from: 0.8, damping: 18) }
        }
    }

    /// Springs up over the whole sidebar, and back down again.
    func setOpen(_ on: Bool) {
        guard on != open else { return }
        open = on
        if on { Shelf.shared.prune() }
        expand.symbol = on ? "chevron.down" : "chevron.up"
        expand.toolTip = on ? "Close the shelf" : "Open the shelf"
        fillRows()
        settle()
        for (i, r) in rows.prefix(14).enumerated() {
            Motion.fade(r.layer, from: 0, to: 1, 0.18, delay: Double(i) * 0.018)
            Motion.slide(r.layer, from: CGPoint(x: 0, y: on ? 16 : -10))
        }
    }

    private func settle() {
        let was = frame
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        needsLayout = true
        layoutSubtreeIfNeeded()
        if was.height > 0 { Motion.grow(layer, from: was, to: frame, damping: open ? 23 : 27) }
    }

    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        let n = Shelf.shared.paths.count, none = n == 0, w = bounds.width
        setFill(dropping ? T.select : none ? (T.dark ? CGColor(gray: 1, alpha: 0.035) : CGColor(gray: 0, alpha: 0.028)) : T.hover, soft: true)
        for v in [clear, title, expand, scroll] as [NSView] { v.isHidden = none }
        title.text = "Shelf  ·  \(n)"
        title.frame = CGRect(x: 11, y: 8, width: w - 60, height: 14)
        expand.frame = CGRect(x: w - 45, y: 6, width: 20, height: 18)
        clear.frame = CGRect(x: w - 24, y: 6, width: 18, height: 18)
        hint.text = none ? (dropping ? "Drop to keep here" : "Drop files to hold") : ""
        hint.frame = CGRect(x: 0, y: 0, width: w, height: none ? bounds.height : 0)
        rest.isHidden = none || open || n <= few
        rest.text = "\(n - few) more"
        rest.frame = CGRect(x: 34, y: 30 + CGFloat(few) * 27, width: w - 44, height: 18)
        moveButton.isHidden = !open; copyButton.isHidden = !open
        let half = (w - 22) / 2
        moveButton.frame = CGRect(x: 8, y: bounds.height - 38, width: half, height: 30)
        copyButton.frame = CGRect(x: 14 + half, y: bounds.height - 38, width: half, height: 30)
        scroll.frame = CGRect(x: 0, y: 30, width: w, height: max(0, open ? bounds.height - 30 - 46 : CGFloat(min(n, few)) * 27))
        var y: CGFloat = 0
        for r in rows { let h = r.tall(w - 8); r.frame = CGRect(x: 4, y: y, width: w - 8, height: h); y += h }
        content.frame = CGRect(x: 0, y: 0, width: w, height: max(y, scroll.bounds.height))
    }

    // MARK: Taking files out

    override var mouseDownCanMoveWindow: Bool { false }
    /// Buttons take their own clicks. Everything else, rows included, belongs to the shelf.
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p).map { $0 is SoftButton ? $0 : self } }
    override func scrollWheel(with e: NSEvent) { if open { scroll.scrollWheel(with: e) } else { super.scrollWheel(with: e) } }
    /// Small, the shelf moves as one pile. Open, a row can be picked on its own and the title still takes everything.
    override func mouseDown(with e: NSEvent) {
        let all = Shelf.shared.paths
        guard !all.isEmpty else { return }
        let p = content.convert(e.locationInWindow, from: nil)
        let row = open && scroll.frame.contains(convert(e.locationInWindow, from: nil)) ? rows.first { $0.frame.contains(p) } : nil
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if n.type == .leftMouseUp {
                if let r = row { root?.active.navigate(Paths.parent(r.path), select: [Paths.name(r.path)]) } else if !open { setOpen(true) }
                return
            }
            if hypot(n.locationInWindow.x - e.locationInWindow.x, n.locationInWindow.y - e.locationInWindow.y) > 4 { break }
        }
        dragged = row.map { [$0.path] } ?? all
        let shown = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
        let items = dragged.filter(Paths.exists).map { path -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
            let at = convert(e.locationInWindow, from: nil)
            if let r = shown[path], let img = r.image {
                d.setDraggingFrame(r.convert(r.iconFrame, to: self), contents: NSImage(cgImage: img, size: r.iconFrame.size))
            } else { d.setDraggingFrame(CGRect(x: at.x, y: at.y, width: 1, height: 1), contents: nil) }
            return d
        }
        guard !items.isEmpty else { Shelf.shared.prune(); return }
        beginDraggingSession(with: items, event: e, source: self).draggingFormation = .pile
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard !Shelf.shared.paths.isEmpty else { return nil }
        let m = NSMenu()
        for (t, a) in [("Move All Here", #selector(moveHere)), ("Copy All Here", #selector(copyHere)), ("Clear Shelf", #selector(clearAll))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        return m
    }
    @objc private func moveHere() { send(.move) }
    @objc private func copyHere() { send(.copy) }
    private func send(_ mode: FileJob.Mode) {
        guard let pane = root?.active else { return }
        let list = Shelf.shared.paths.filter(Paths.exists)
        if !list.isEmpty { pane.transfer(mode, list, to: pane.folder) }
        Shelf.shared.clear()
    }
    @objc private func clearAll() { Shelf.shared.clear() }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { if operation != [] { Shelf.shared.remove(Set(dragged)) } }

    // MARK: Putting files in

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        if i.draggingSource as? ShelfView === self || Drag.list(i).isEmpty { return [] }
        dropping = true
        needsLayout = true
        return i.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }
    override func draggingExited(_ i: NSDraggingInfo?) { dropping = false; needsLayout = true }
    override func draggingEnded(_ i: NSDraggingInfo) { draggingExited(i) }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { Shelf.shared.add(Drag.list(i)); return true }
}

final class SidebarView: Box {
    weak var root: RootView? { didSet { shelf.root = root } }
    private var rows: [PlaceRow] = []
    private let content = Box(), scroll = NSScrollView()
    let shelf = ShelfView()
    private var locationsTitle = Label("Locations", Txt.tiny, { T.third })
    private var split = 0
    private var on = ""
    private let pill = Quiet()

    init() {
        super.init()
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        pill.cornerRadius = 7
        pill.cornerCurve = .continuous
        pill.opacity = 0
        content.layer?.addSublayer(pill)
        addSubview(scroll)
        addSubview(shelf)
        let c = NotificationCenter.default, w = NSWorkspace.shared.notificationCenter
        c.addObserver(self, selector: #selector(rebuild), name: Places.changed, object: nil)
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            w.addObserver(self, selector: #selector(rebuild), name: n, object: nil)
        }
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        let a = Places.favorites(), b = Places.locations()
        split = a.count
        rows = (a + b).map { p in
            let r = PlaceRow(p)
            r.go = { [weak self] path, tab in
                if path == Places.recent { self?.root?.active.showRecent(nil) } else if tab { self?.root?.window_?.newTab(at: path, background: false) } else { self?.root?.active.navigate(path) }
            }
            r.drop = { [weak self] in self?.root?.active.itemsDrop($0, into: $1, $2) ?? false }
            content.addSubview(r)
            return r
        }
        content.addSubview(locationsTitle)
        mark(on)
        needsLayout = true
    }
    func mark(_ path: String) {
        let moved = path != on
        on = path
        for r in rows { r.isOn = r.place.path == path }
        placePill(animated: moved)
    }
    override func applyTheme() { super.applyTheme(); pill.backgroundColor = T.selectIdle }
    private func placePill(animated: Bool) {
        guard let row = rows.first(where: { $0.isOn }) else {
            if pill.opacity != 0 { pill.opacity = 0; if animated { Motion.fade(pill, from: 1, to: 0, 0.14) } }
            return
        }
        let was = pill.frame, shown = pill.opacity != 0
        pill.frame = row.frame
        pill.opacity = 1
        guard animated, window != nil, row.frame.height > 0 else { return }
        if shown { Motion.slide(pill, from: CGPoint(x: 0, y: was.midY - row.frame.midY)) } else { Motion.fade(pill, from: 0, to: 1, 0.14) }
    }
    override func layout() {
        super.layout()
        // Open, the shelf covers everything under the window buttons and the places step out of sight.
        let top: CGFloat = 44, tall = shelf.open ? max(120, bounds.height - top - 10) : shelf.tall
        let seen: CGFloat = shelf.open ? 0 : 1
        if scroll.alphaValue != seen { Motion.views(shelf.open ? 0.07 : 0.2) { scroll.animator().alphaValue = seen } }
        shelf.frame = CGRect(x: 10, y: bounds.height - tall - 10, width: bounds.width - 12, height: tall)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, (shelf.open ? bounds.height - shelf.tall - 10 : shelf.frame.minY) - top - 8))
        var y: CGFloat = 4
        for (i, r) in rows.enumerated() {
            if i == split { y += 12; locationsTitle.frame = CGRect(x: 18, y: y, width: 120, height: 16); y += 20 }
            r.frame = CGRect(x: 10, y: y, width: bounds.width - 12, height: 26)
            y += 27
        }
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(y + 4, scroll.bounds.height))
        placePill(animated: false)
    }
}
