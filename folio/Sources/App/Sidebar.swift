import AppKit

struct Place { var title: String, path: String, symbol: String, removable = false, ejectable = false, usage: Double? = nil }

@MainActor enum Places {
    static let changed = Notification.Name("folio.places")
    /// Not a folder: opens the list of recently changed files.
    static let recent = "folio:recent"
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
    static let changed = Notification.Name("folio.shelf")
    private(set) var paths: [String] = Prefs.shelf.filter(Paths.exists)
    func add(_ list: [String]) {
        for p in list where !paths.contains(p) { paths.append(p) }
        save()
    }
    func remove(_ list: Set<String>) { paths.removeAll { list.contains($0) }; save() }
    func clear() { paths = []; save() }
    private func save() { Prefs.shelf = paths; NotificationCenter.default.post(name: Shelf.changed, object: nil) }
}

final class ShelfView: Box, NSDraggingSource {
    private let title = Label("Shelf", Txt.tiny, { T.third }), hint = Label("", Txt.small, { T.third })
    private let clear = SoftButton("xmark", tip: "Clear shelf") { Shelf.shared.clear() }
    private var layers: [Quiet] = []
    private var dropping = false
    weak var root: RootView?

    init() {
        super.init(radius: 10)
        clear.symbolSize = 8.5
        for v in [title, hint, clear] as [NSView] { addSubview(v) }
        hint.centered = true
        registerForDraggedTypes(Drag.types)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: Shelf.changed, object: nil)
        toolTip = "Drop files here to carry them to another folder"
    }
    required init?(coder: NSCoder) { fatalError() }
    var tall: CGFloat { Shelf.shared.paths.isEmpty ? 34 : 86 }
    @objc private func changed() {
        Motion.views(0.26) { superview?.needsLayout = true; superview?.layoutSubtreeIfNeeded() }
        needsLayout = true
        layoutSubtreeIfNeeded()
        for (i, l) in layers.enumerated() { Motion.scale(l, from: 0.7 + CGFloat(i) * 0.05, damping: 18) }
    }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        let paths = Shelf.shared.paths
        setFill(dropping ? T.select : paths.isEmpty ? (T.dark ? CGColor(gray: 1, alpha: 0.035) : CGColor(gray: 0, alpha: 0.028)) : T.hover, soft: true)
        clear.isHidden = paths.isEmpty
        title.isHidden = paths.isEmpty
        title.text = "Shelf  ·  \(paths.count)"
        title.frame = CGRect(x: 11, y: 7, width: bounds.width - 40, height: 14)
        clear.frame = CGRect(x: bounds.width - 25, y: 5, width: 18, height: 18)
        hint.text = paths.isEmpty ? (dropping ? "Drop to keep here" : "Drop files to hold") : ""
        hint.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        layers.forEach { $0.removeFromSuperlayer() }
        layers = []
        // The newest files fan out, like cards in a hand.
        let show = Array(paths.suffix(5)), side: CGFloat = 40
        let step = min(28, (bounds.width - 28 - side) / CGFloat(max(1, show.count - 1)))
        for (i, p) in show.enumerated() {
            guard let e = Scan.stat(p) else { continue }
            let l = Quiet()
            l.contentsGravity = .resizeAspect
            l.contentsScale = scale
            l.contents = Thumbs.shared.cached(e, size: side, scale: scale) ?? Art.icon(for: e, size: side, scale: scale)
            l.frame = CGRect(x: 12 + CGFloat(i) * step, y: 32, width: side, height: side)
            l.transform = CATransform3DMakeRotation((CGFloat(i) - CGFloat(show.count - 1) / 2) * 0.05, 0, 0, 1)
            layer?.addSublayer(l)
            layers.append(l)
            if l.contents != nil, Thumbs.wants(e), Thumbs.shared.cached(e, size: side, scale: scale) == nil {
                _ = Thumbs.shared.load(e, size: side, scale: scale) { [weak l] in l?.contents = $0 }
            }
        }
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {
        let paths = Shelf.shared.paths
        guard !paths.isEmpty else { return }
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if n.type == .leftMouseUp { menu(for: e).map { NSMenu.popUpContextMenu($0, with: e, for: self) }; return }
            if hypot(n.locationInWindow.x - e.locationInWindow.x, n.locationInWindow.y - e.locationInWindow.y) > 4 { break }
        }
        let items = paths.compactMap { p -> NSDraggingItem? in
            guard let en = Scan.stat(p), let img = Art.icon(for: en, size: 40, scale: scale) else { return nil }
            let d = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: p) as NSURL)
            d.setDraggingFrame(CGRect(x: 12, y: 32, width: 40, height: 40), contents: NSImage(cgImage: img, size: NSSize(width: 40, height: 40)))
            return d
        }
        guard !items.isEmpty else { return }
        beginDraggingSession(with: items, event: e, source: self).draggingFormation = .pile
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for (t, a) in [("Move All Here", #selector(moveHere)), ("Copy All Here", #selector(copyHere)), ("Clear Shelf", #selector(clearAll))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        return m
    }
    @objc private func moveHere() { root?.active.transfer(.move, Shelf.shared.paths, to: root!.active.folder); Shelf.shared.clear() }
    @objc private func copyHere() { root?.active.transfer(.copy, Shelf.shared.paths, to: root!.active.folder); Shelf.shared.clear() }
    @objc private func clearAll() { Shelf.shared.clear() }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { if operation != [] { Shelf.shared.clear() } }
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
    private let shelf = ShelfView()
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
        let top: CGFloat = 44, tall = shelf.tall
        shelf.frame = CGRect(x: 10, y: bounds.height - tall - 10, width: bounds.width - 12, height: tall)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, shelf.frame.minY - top - 8))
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
