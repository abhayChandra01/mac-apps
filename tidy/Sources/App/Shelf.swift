import AppKit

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
    private let remove = SoftButton("xmark", tip: "Take off the shelf")
    private var hovering = false
    var selected = false { didSet { if selected != oldValue { needsLayout = true; setAccessibilitySelected(selected) } } }
    static let tall: CGFloat = 54

    init(_ path: String) {
        self.path = path
        entry = Scan.stat(path)
        super.init(radius: 9)
        for l in [icon, name, detail] as [CALayer] { layer?.addSublayer(l) }
        icon.contentsGravity = .resizeAspect
        remove.symbolSize = 8.5
        remove.tint = { T.second }
        remove.action = { Shelf.shared.remove([path]) }
        addSubview(remove)
        toolTip = Format.trail(path)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        setAccessibilityLabel(Paths.name(path))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    var image: CGImage? { icon.contents.map { $0 as! CGImage } }
    var iconFrame: CGRect { icon.frame }

    override func layout() {
        super.layout()
        setFill(selected ? T.select : hovering ? T.hover : nil, soft: !selected && !hovering)
        let side: CGFloat = 34, left: CGFloat = 54, width = bounds.width - left - (hovering ? 30 : 10)
        icon.frame = CGRect(x: 10, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        icon.contentsScale = scale
        if let e = entry {
            let ready = Thumbs.shared.cached(e, size: side, scale: scale)
            icon.contents = ready ?? Art.icon(for: e, size: side, scale: scale)
            if ready == nil, Thumbs.wants(e) { _ = Thumbs.shared.load(e, size: side, scale: scale) { [weak self] in self?.icon.contents = $0 } }
        }
        remove.isHidden = !hovering
        remove.frame = CGRect(x: bounds.width - 28, y: ((bounds.height - 20) / 2).rounded(), width: 20, height: 20)
        let long = Txt.width(Paths.name(path), Txt.body) > width
        name.set(Paths.name(path), Txt.body, T.text, width: width, lines: long ? 2 : 1, scale: scale)
        let bytes = entry.flatMap { $0.size < 0 ? Sizes.shared.known[path] : $0.size }
        detail.set([bytes.map(Format.bytes), Format.trail(Paths.parent(path))].compactMap { $0 }.joined(separator: "  ·  "), Txt.small, T.third, width: width, scale: scale)
        name.place(left, (bounds.height - name.bounds.height - detail.bounds.height) / 2)
        detail.place(left, name.frame.maxY)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsLayout = true }
}

/// The shelf: a sidebar on the right that stays hidden until a drag reaches the right edge.
/// Every file has its own row. Dragging a row takes that file; dragging a selection takes all of it.
final class ShelfView: Card, NSDraggingSource {
    private let title = Label("Shelf", Txt.title), count = Label("", Txt.small, { T.third })
    private let hint = Label("Drop files here", Txt.bodyMedium, { T.second }), more = Label("Pick them up again in any folder", Txt.small, { T.third })
    private let all = SoftButton(title: "Select All"), clear = SoftButton(title: "Clear"), hide = SoftButton("xmark", tip: "Hide the shelf")
    private lazy var moveButton = Sheet.primary("Move here") { [weak self] in self?.send(.move) }
    private lazy var copyButton = Sheet.plain("Copy here") { [weak self] in self?.send(.copy) }
    private let scroll = NSScrollView(), content = Box(), glow = Quiet(), tray = Quiet()
    private var rows: [ShelfRow] = []
    private(set) var selection: Set<String> = []
    func rowPoint(_ path: String) -> (ShelfRow, CGPoint)? { rows.first { $0.path == path }.map { ($0, CGPoint(x: 90, y: $0.bounds.midY)) } }
    private var anchor: String?
    private var dropping = false
    private var dragged: [String] = []
    weak var root: RootView?
    static let wide: CGFloat = 264

    override init() {
        super.init()
        hide.symbolSize = 9.5
        hide.action = { [weak self] in self?.root?.hideShelf() }
        all.action = { [weak self] in
            guard let self else { return }
            self.takeFocus()
            self.select(self.allSelected ? [] : Set(self.rows.map(\.path)))
        }
        clear.action = { Shelf.shared.clear() }
        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        for v in [scroll, title, count, hint, more, all, clear, hide, copyButton, moveButton] as [NSView] { addSubview(v) }
        hint.centered = true; more.centered = true
        glow.cornerRadius = Metric.radius - 3
        glow.cornerCurve = .continuous
        glow.borderWidth = 1.5
        glow.opacity = 0
        layer?.addSublayer(glow)
        layer?.addSublayer(tray)
        registerForDraggedTypes(Drag.types)
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: Shelf.changed, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Shelf")
        fillRows()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Rows

    private var allSelected: Bool { !rows.isEmpty && selection.count == rows.count }

    /// Newest first. Rows for files that stay are kept, so only new ones animate in.
    private func fillRows() {
        var old = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) })
        rows = Shelf.shared.paths.reversed().map { p in
            let r = old.removeValue(forKey: p) ?? ShelfRow(p)
            if r.superview == nil { content.addSubview(r) }
            return r
        }
        old.values.forEach { $0.removeFromSuperview() }
        select(selection.intersection(Shelf.shared.held))
    }
    @objc private func changed() {
        let places = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.frame) })
        fillRows()
        layoutSubtreeIfNeeded()
        for r in rows {
            if let was = places[r.path] { Motion.slide(r.layer, from: CGPoint(x: 0, y: was.minY - r.frame.minY)) }
            else { Motion.fade(r.layer, from: 0, to: 1, 0.2); Motion.scale(r.layer, from: 0.8, damping: 18) }
        }
    }
    private func select(_ s: Set<String>) {
        selection = s
        rows.forEach { $0.selected = s.contains($0.path) }
        needsLayout = true
    }
    /// What the buttons act on: the selection, or everything when nothing is selected.
    private var chosen: [String] { Shelf.shared.paths.filter { selection.isEmpty || selection.contains($0) } }

    override func applyTheme() {
        super.applyTheme()
        glow.backgroundColor = T.accent.withAlphaComponent(T.dark ? 0.1 : 0.06).cgColor
        glow.borderColor = T.accent.withAlphaComponent(0.5).cgColor
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width, n = rows.count, none = n == 0
        title.frame = CGRect(x: 16, y: 11, width: 50, height: 20)
        count.text = none ? "" : selection.isEmpty ? Format.count(n, "item") : "\(selection.count) of \(n) selected"
        count.frame = CGRect(x: 66, y: 12, width: w - 110, height: 20)
        hide.frame = CGRect(x: w - 34, y: 9, width: 24, height: 24)
        for v in [all, clear, scroll, moveButton, copyButton] as [NSView] { v.isHidden = none }
        all.title = allSelected ? "Select None" : "Select All"
        all.frame = CGRect(x: 8, y: 39, width: all.fitting, height: 22)
        clear.frame = CGRect(x: w - 8 - clear.fitting, y: 39, width: clear.fitting, height: 22)
        let mid = bounds.height * 0.42
        hint.isHidden = !none; more.isHidden = !none; tray.isHidden = !none
        if none, let img = Sym.image("tray.and.arrow.down", 30, .light, dropping ? T.accentText : T.third, scale: scale) {
            tray.contents = img
            let iw = CGFloat(img.width) / scale, ih = CGFloat(img.height) / scale
            tray.frame = CGRect(x: ((w - iw) / 2).rounded(), y: (mid - 24 - ih).rounded(), width: iw, height: ih)
        }
        hint.frame = CGRect(x: 10, y: mid - 12, width: w - 20, height: 20)
        more.frame = CGRect(x: 10, y: mid + 9, width: w - 20, height: 18)
        let half = (w - 26) / 2, some = !selection.isEmpty && !allSelected
        moveButton.title = some ? "Move \(selection.count) here" : "Move all here"
        copyButton.title = some ? "Copy \(selection.count) here" : "Copy all here"
        moveButton.frame = CGRect(x: 10, y: bounds.height - 40, width: half, height: 30)
        copyButton.frame = CGRect(x: 16 + half, y: bounds.height - 40, width: half, height: 30)
        scroll.frame = CGRect(x: 0, y: 66, width: w, height: max(0, bounds.height - 66 - 48))
        for (i, r) in rows.enumerated() { r.frame = CGRect(x: 8, y: CGFloat(i) * (ShelfRow.tall + 2), width: w - 16, height: ShelfRow.tall) }
        content.frame = CGRect(x: 0, y: 0, width: w, height: max(CGFloat(n) * (ShelfRow.tall + 2), scroll.bounds.height))
        glow.frame = bounds.insetBy(dx: 4, dy: 4)
    }
    private func setDropping(_ on: Bool) {
        guard on != dropping else { return }
        dropping = on
        glow.opacity = on ? 1 : 0
        Motion.fade(glow, from: on ? 0 : 1, to: on ? 1 : 0, 0.16)
        if on { Motion.scale(tray, from: 1.25, damping: 14) }
        needsLayout = true
    }

    // MARK: Picking and taking files out

    override var mouseDownCanMoveWindow: Bool { false }
    /// Buttons take their own clicks. Everything else, rows included, belongs to the shelf.
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p).map { $0 is SoftButton ? $0 : self } }
    override func scrollWheel(with e: NSEvent) { scroll.scrollWheel(with: e) }
    override var acceptsFirstResponder: Bool { true }

    /// Only one place at a time has a selection, so it is always clear what a command will act on.
    private func takeFocus() { window?.makeFirstResponder(self); root?.panes.forEach { $0.items.deselect() } }

    private func row(at e: NSEvent) -> ShelfRow? {
        guard scroll.frame.contains(convert(e.locationInWindow, from: nil)) else { return nil }
        let p = content.convert(e.locationInWindow, from: nil)
        return rows.first { $0.frame.contains(p) }
    }
    override func mouseDown(with e: NSEvent) {
        takeFocus()
        guard let r = row(at: e) else { select([]); return }
        let cmd = e.modifierFlags.contains(.command), was = selection.contains(r.path)
        if e.clickCount == 2 { root?.active.navigate(Paths.parent(r.path), select: [Paths.name(r.path)]); return }
        if e.modifierFlags.contains(.shift), let a = rows.firstIndex(where: { $0.path == anchor }), let b = rows.firstIndex(where: { $0 === r }) {
            select(Set(rows[min(a, b)...max(a, b)].map(\.path)))
        } else {
            anchor = r.path
            if cmd { select(selection.symmetricDifference([r.path])) } else if !was { select([r.path]) }
        }
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if n.type == .leftMouseUp {
                if was && !cmd && !e.modifierFlags.contains(.shift) { select([r.path]) }
                return
            }
            if hypot(n.locationInWindow.x - e.locationInWindow.x, n.locationInWindow.y - e.locationInWindow.y) > 4 { break }
        }
        startDrag(e, from: r)
    }
    private func startDrag(_ e: NSEvent, from r: ShelfRow) {
        // A selected row brings the whole selection along. Any other row travels alone.
        dragged = (selection.contains(r.path) ? rows.map(\.path).filter(selection.contains) : [r.path]).filter(Paths.exists)
        guard !dragged.isEmpty else { Shelf.shared.prune(); return }
        let shown = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0) }), at = convert(e.locationInWindow, from: nil)
        let items = dragged.map { path -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
            if let s = shown[path], let img = s.image, scroll.documentVisibleRect.intersects(s.frame) {
                d.setDraggingFrame(s.convert(s.iconFrame, to: self), contents: NSImage(cgImage: img, size: s.iconFrame.size))
            } else { d.setDraggingFrame(CGRect(x: at.x, y: at.y, width: 1, height: 1), contents: nil) }
            return d
        }
        beginDraggingSession(with: items, event: e, source: self).draggingFormation = dragged.count > 1 ? .pile : .none
    }
    override func selectAll(_ s: Any?) { select(Set(rows.map(\.path))) }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: if selection.isEmpty { root?.hideShelf() } else { select([]) }
        case 51, 117: if !selection.isEmpty { Shelf.shared.remove(selection) }
        default: super.keyDown(with: e)
        }
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard !rows.isEmpty else { return nil }
        if let r = row(at: e), !selection.contains(r.path) { select([r.path]) }
        let m = NSMenu()
        for (t, a) in [("Move Here", #selector(moveHere)), ("Copy Here", #selector(copyHere)), ("Take off the Shelf", #selector(takeOff))] {
            m.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        return m
    }
    @objc func copy(_ s: Any?) {
        let list = chosen.filter(Paths.exists)
        guard !list.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(list.map { URL(fileURLWithPath: $0) as NSURL })
        Ops.shared.toast("Copied \(list.count == 1 ? Paths.name(list[0]) : Format.count(list.count, "item"))", symbol: "doc.on.doc", time: 1.6)
    }
    @objc private func moveHere() { send(.move) }
    @objc private func copyHere() { send(.copy) }
    @objc private func takeOff() { Shelf.shared.remove(Set(chosen)) }
    private func send(_ mode: FileJob.Mode) {
        guard let pane = root?.active else { return }
        let list = chosen
        let here = list.filter(Paths.exists)
        if !here.isEmpty { pane.transfer(mode, here, to: pane.folder) }
        Shelf.shared.remove(Set(list))
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { if operation != [] { Shelf.shared.remove(Set(dragged)) } }

    // MARK: Putting files in

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation {
        if i.draggingSource as? ShelfView === self || Drag.list(i).isEmpty { return [] }
        root?.dragMoved(i)
        setDropping(true)
        return i.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }
    override func draggingExited(_ i: NSDraggingInfo?) { setDropping(false) }
    override func draggingEnded(_ i: NSDraggingInfo) { setDropping(false); root?.dragFinished() }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { root?.keepShelf(); Shelf.shared.add(Drag.list(i)); return true }
}

/// A small tab that peeks in at the bottom right while files are being dragged, to show where the shelf is.
final class ShelfTab: Box {
    private let icon = Quiet(), label = TextLayer()
    init() {
        super.init(radius: 13)
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        layer?.addSublayer(icon)
        layer?.addSublayer(label)
        shadow = NSShadow()
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        layer?.shadowRadius = 8
        applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func applyTheme() {
        layer?.backgroundColor = T.raised
        layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        layer?.shadowOpacity = T.dark ? 0.5 : 0.2
        needsLayout = true
    }
    override func layout() {
        super.layout()
        if let img = Sym.image("tray.and.arrow.down", 16, .medium, T.accentText, scale: scale) {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: 13, width: w, height: h)
        }
        label.set("Shelf", Txt.tiny, T.second, width: bounds.width - 4, scale: scale)
        label.place((bounds.width - label.bounds.width) / 2, bounds.height - 25)
    }
}
