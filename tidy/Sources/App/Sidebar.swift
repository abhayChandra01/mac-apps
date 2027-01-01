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

final class SidebarView: Box {
    weak var root: RootView?
    private var rows: [PlaceRow] = []
    private let content = Box(), scroll = NSScrollView()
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
        let top: CGFloat = 44
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top - 8))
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
