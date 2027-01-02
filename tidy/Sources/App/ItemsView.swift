import AppKit

@MainActor protocol ItemsHost: AnyObject {
    func itemsOpen(_ view: ItemsView, _ entries: [Entry])
    func itemsSelected(_ view: ItemsView)
    func itemsMenu(_ view: ItemsView) -> NSMenu?
    func itemsRename(_ view: ItemsView, _ entry: Entry, to name: String)
    func itemsDrop(_ info: NSDraggingInfo, into folder: String, _ op: NSDragOperation) -> Bool
    func itemsSpring(_ view: ItemsView, _ entry: Entry)
    func itemsFocused(_ view: ItemsView)
    func itemsKey(_ view: ItemsView, _ event: NSEvent) -> Bool
    func itemsMeasured(_ entry: Entry) -> Int64?
    /// A drag is over empty space, about to land in the folder itself.
    func itemsDropHover(_ view: ItemsView, _ on: Bool)
    /// A sideways swipe or a mouse's back and forward buttons. True when the host acted on it.
    func itemsSwipe(_ view: ItemsView, back: Bool) -> Bool
    func itemsZoom(_ view: ItemsView, _ size: Double)
}
extension ItemsHost {
    func itemsDropHover(_ view: ItemsView, _ on: Bool) {}
    func itemsSwipe(_ view: ItemsView, back: Bool) -> Bool { false }
    func itemsZoom(_ view: ItemsView, _ size: Double) {}
}

/// Draws any number of files with only as many views as fit on screen.
/// Row positions are plain arithmetic, so 100 files and 100,000 files scroll the same.
final class ItemsView: Box, NSDraggingSource, NSTextFieldDelegate {
    weak var host: ItemsHost?
    private(set) var entries: [Entry] = []
    private(set) var selection = IndexSet()
    private var cells: [String: ItemView] = [:]
    private var pool: [ItemView] = []
    private var shown: Range<Int> = 0..<0
    var look: Look = .list
    var folder = ""
    var showLocation = false
    var cut: Set<String> = []
    var openedPath: String?
    var active = true { didSet { if active != oldValue { repaint() } } }
    private var lead: Int?, anchor: Int?
    private var hover: Int?
    private var dropIndex: Int?
    private var springTimer: Timer?
    private let marquee = Quiet()
    private var editor: NSTextField?
    private var editing: Entry?
    private var typed = "", typedAt = Date.distantPast
    private var largest: Int64 = 0
    private(set) var total: Int64 = 0
    /// Some folders have no size yet. Until they all do, shares of the total would be wrong, so none are shown.
    private(set) var counting = false
    /// Set before `show` to divide the files, for example by day.
    var grouping: SortOrder?
    /// Which date the list shows.
    var dateKey = SortKey.modified
    private(set) var sections: [Section] = []
    /// Where the first row of each section starts.
    private var tops: [CGFloat] = []
    private var bottom: CGFloat = 0, packed = false
    private var measuredFor: (n: Int, h: CGFloat) = (0, 0)
    private var heads: [Int: SectionHead] = [:]
    private var nameLines = 2
    private var lifting = false, dropHover = false
    /// Where files were just dropped, so they can fly from there to their rows.
    private var arrival: (point: CGPoint, time: Date)?
    private var swipeX: CGFloat = 0, swipeY: CGFloat = 0, swipeDone = true
    private var zoomFrom = 0.0, zoom = 0.0

    init() {
        super.init()
        marquee.cornerRadius = 4
        marquee.isHidden = true
        marquee.zPosition = 10
        layer?.addSublayer(marquee)
        registerForDraggedTypes(Drag.types)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Files")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Geometry

    var rowHeight: CGFloat { look == .size ? 44 : Prefs.roomy ? 32 : 26 }
    var iconSide: CGFloat { look == .grid ? CGFloat(Prefs.gridSize) : look == .size ? 28 : Prefs.roomy ? 20 : 18 }
    private let headHeight: CGFloat = 30
    private var unit: CGFloat { look == .grid ? cellSize.height : rowHeight }
    private let pad: CGFloat = 6
    private var cellSize: CGSize { CGSize(width: iconSide + 46, height: iconSide + 16 + 17 * CGFloat(nameLines)) }
    private var perRow: Int { look == .grid ? max(1, Int((bounds.width - 2 * pad) / cellSize.width)) : 1 }

    /// Sections are few, so finding one is a handful of comparisons however many files there are.
    private func last(_ n: Int, _ test: (Int) -> Bool) -> Int? {
        var lo = 0, hi = n
        while lo < hi { let m = (lo + hi) / 2; if test(m) { lo = m + 1 } else { hi = m } }
        return lo > 0 ? lo - 1 : nil
    }
    private func section(of i: Int) -> Int { last(sections.count) { sections[$0].start <= i } ?? 0 }
    private func end(_ k: Int) -> Int { k + 1 < sections.count ? sections[k + 1].start : entries.count }
    private func startsSection(_ i: Int) -> Bool { !sections.isEmpty && sections[section(of: i)].start == i }

    private func arrange(force: Bool = false) {
        let n = perRow, h = unit
        if !force && measuredFor == (n, h) { return }
        measuredFor = (n, h)
        tops = []
        var y = pad, most = sections.isEmpty ? entries.count : 0
        for (k, s) in sections.enumerated() {
            y += headHeight
            tops.append(y)
            let count = end(k) - s.start
            most = max(most, count)
            y += CGFloat((count + n - 1) / n) * h + 4
        }
        if sections.isEmpty { y += CGFloat((entries.count + n - 1) / n) * h }
        bottom = y + pad
        packed = most < n
    }
    /// The first file whose row ends below `y`, and one past the last file whose row starts above it.
    private func lower(_ y: CGFloat) -> Int {
        let n = perRow
        if sections.isEmpty { return min(entries.count, max(0, Int((y - pad) / unit)) * n) }
        guard let k = last(tops.count, { tops[$0] - headHeight <= y }) else { return 0 }
        return min(end(k), sections[k].start + Int(max(0, y - tops[k]) / unit) * n)
    }
    private func upper(_ y: CGFloat) -> Int {
        let n = perRow
        if sections.isEmpty { return min(entries.count, Int((max(0, y - pad) / unit).rounded(.up)) * n) }
        guard let k = last(tops.count, { tops[$0] - headHeight <= y }) else { return 0 }
        return min(end(k), sections[k].start + Int((max(0, y - tops[k]) / unit).rounded(.up)) * n)
    }

    func rect(_ i: Int) -> CGRect {
        arrange()
        let k = sections.isEmpty ? 0 : section(of: i)
        let top = sections.isEmpty ? pad : tops[k], i = sections.isEmpty ? i : i - sections[k].start
        if look != .grid { return CGRect(x: 0, y: top + CGFloat(i) * rowHeight, width: bounds.width, height: rowHeight) }
        let n = perRow, stride = ((bounds.width - 2 * pad) / CGFloat(n))
        // With few files the grid stays packed to the left instead of spreading out.
        let step = packed ? cellSize.width : stride
        return CGRect(x: (pad + CGFloat(i % n) * step + (step - cellSize.width) / 2).rounded(), y: top + CGFloat(i / n) * cellSize.height,
                      width: cellSize.width, height: cellSize.height)
    }

    func index(at p: CGPoint) -> Int? {
        guard !entries.isEmpty, p.y >= pad else { return nil }
        arrange()
        var top = pad, from = 0, to = entries.count
        if !sections.isEmpty {
            guard let k = last(tops.count, { tops[$0] <= p.y }) else { return nil }
            top = tops[k]; from = sections[k].start; to = end(k)
        }
        let row = from + Int((p.y - top) / unit) * perRow
        guard row < to else { return nil }
        return look != .grid ? row : (row..<min(row + perRow, to)).first { rect($0).insetBy(dx: 2, dy: 1).contains(p) }
    }

    private var contentHeight: CGFloat { arrange(); return bottom }

    func fit() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let size = CGSize(width: clip.bounds.width, height: 0)
        if frame.width != size.width {
            setFrameSize(NSSize(width: size.width, height: frame.height))
            // Rows follow the new width straight away, not on the next scroll.
            if !entries.isEmpty { shown = 0..<0; tile(force: true) }
        }
        let h = max(contentHeight, clip.bounds.height - clip.contentInsets.top - clip.contentInsets.bottom)
        if frame.height != h { setFrameSize(NSSize(width: size.width, height: h)) }
    }

    // MARK: Data

    enum Change { case none, live, enter, back, layout }

    func show(_ new: [Entry], change: Change = .none) {
        endRename(commit: false)
        // A drag may be under way. Its target is a row number, which means another folder once the rows change.
        if let i = dropIndex, i >= new.count || i >= entries.count || new[i].path != entries[i].path { setDrop(nil) }
        let before = cells.mapValues { $0.frame }
        let keep = Set(selection.compactMap { $0 < entries.count ? entries[$0].path : nil })
        let leadPath = lead.flatMap { $0 < entries.count ? entries[$0].path : nil }
        entries = new
        addUp()
        if look == .grid {
            // Long names get a third line. Short ones keep the grid compact.
            let fits = Int((iconSide + 34) / 6.6 * 1.7)
            nameLines = entries.contains { $0.name.utf8.count > fits } ? 3 : 2
        }
        let old = sections.map(\.title)
        sections = grouping.flatMap { Grouping($0) }?.sections(entries) { sizeOf($0) ?? -1 } ?? []
        arrange(force: true)
        if old != sections.map(\.title) || change != .live { dropHeads() }
        selection = IndexSet()
        lead = nil; anchor = nil; hover = nil; dropIndex = nil
        if !keep.isEmpty {
            for (i, e) in entries.enumerated() where keep.contains(e.path) {
                selection.insert(i)
                if e.path == leadPath { lead = i; anchor = i }
            }
            if lead == nil { lead = selection.first; anchor = lead }
        }
        fit()
        shown = 0..<0
        tile(force: true)
        let landing = change == .live ? arrival.flatMap { Date().timeIntervalSince($0.time) < 5 ? $0.point : nil } : nil
        switch change {
        case .none: break
        case .live, .layout:
            for (path, cell) in cells {
                if let old = before[path] {
                    let now = cell.frame
                    Motion.slide(cell.layer, from: change == .layout && old.size != now.size
                        ? CGPoint(x: old.midX - now.midX, y: old.midY - now.midY) : CGPoint(x: old.minX - now.minX, y: old.minY - now.minY))
                } else if let from = landing {
                    // Dropped files travel from the pointer to where they now live.
                    let now = cell.frame
                    Motion.fade(cell.layer, from: 0, to: 1, 0.12)
                    Motion.slide(cell.layer, from: CGPoint(x: from.x - now.midX, y: from.y - now.midY))
                    Motion.scale(cell.layer, from: 0.5, damping: 30)
                } else {
                    Motion.fade(cell.layer, from: 0, to: 1, 0.2)
                    if before.count > 0 || entries.count == 1 { Motion.scale(cell.layer, from: change == .live ? 0.86 : 0.95) }
                }
            }
            if landing != nil && cells.keys.contains(where: { before[$0] == nil }) { arrival = nil }
        case .enter, .back:
            Motion.fade(layer, from: 0, to: 1, 0.13)
            if let layer, !Motion.reduced {
                let a = Motion.spring("transform.translation.x", stiffness: 640, damping: 44)
                a.fromValue = change == .enter ? 14 : -14
                a.toValue = 0
                layer.add(a, forKey: "enter")
            }
        }
        if keep.count != selection.count { host?.itemsSelected(self) }
    }

    /// Lays out the rows in view and recycles the rest.
    func tile(force: Bool = false) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let vis = clip.bounds
        arrange()
        let first = lower(vis.minY - unit), last = upper(vis.maxY + unit)
        placeHeads(vis.insetBy(dx: 0, dy: -40), fresh: force)
        let range = first < last ? first..<last : 0..<0
        if range == shown && !force { return }
        shown = range
        var next: [String: ItemView] = [:]
        next.reserveCapacity(range.count)
        var missing: [(Int, String)] = []
        for i in range {
            let p = entries[i].path
            if let c = cells.removeValue(forKey: p) { next[p] = c; if force { setUp(c, i) } } else { missing.append((i, p)) }
        }
        for c in cells.values { retire(c) }
        for (i, p) in missing {
            let c = pool.popLast() ?? ItemView()
            if c.superview == nil { addSubview(c) }
            c.isHidden = false
            next[p] = c
            setUp(c, i)
        }
        cells = next
        // Keep a few spares for scrolling and let the rest go.
        while pool.count > 24 { pool.removeLast().removeFromSuperview() }
    }

    private func retire(_ c: ItemView) { c.recycle(); c.isHidden = true; pool.append(c) }

    private func placeHeads(_ vis: CGRect, fresh: Bool) {
        if sections.isEmpty { if !heads.isEmpty { dropHeads() }; return }
        var k = last(tops.count) { tops[$0] - headHeight <= vis.minY } ?? 0
        var gone = Set(heads.keys)
        while k < tops.count && tops[k] - headHeight < vis.maxY {
            gone.remove(k)
            let old = heads[k], h = old ?? SectionHead()
            if old == nil { layer?.addSublayer(h); heads[k] = h; if fresh { Motion.fade(h, from: 0, to: 1, 0.2) } }
            if old == nil || fresh {
                let f = CGRect(x: 0, y: tops[k] - headHeight, width: bounds.width, height: headHeight)
                h.set(sections[k].title, count: end(k) - sections[k].start, frame: f, scale: scale)
            }
            k += 1
        }
        for g in gone { heads.removeValue(forKey: g)?.removeFromSuperlayer() }
    }
    private func dropHeads() { heads.values.forEach { $0.removeFromSuperlayer() }; heads = [:] }

    private func sizeOf(_ e: Entry) -> Int64? { e.size < 0 ? host?.itemsMeasured(e) : e.size }
    private func addUp() {
        largest = 0; total = 0; counting = false
        for e in entries { let size = sizeOf(e), b = max(0, size ?? 0); if size == nil && !e.isLink { counting = true }; largest = max(largest, b); total += b }
    }

    private func setUp(_ c: ItemView, _ i: Int) {
        let e = entries[i], r = rect(i)
        if c.frame != r { c.frame = r }
        let bytes = sizeOf(e)
        let wanted = largest > 0 && !counting && (look == .size || look == .list && (Prefs.folderSizes || grouping?.key == .size))
        let share = wanted ? CGFloat(Double(max(0, bytes ?? 0)) / Double(largest)) : 0
        let shown = share > 0.03 || look == .size ? share : 0
        c.configure(e, look: look, iconSide: iconSide, location: showLocation ? Format.short(e.parent) : nil,
                    measured: e.size < 0 ? bytes : nil, share: shown, part: total > 0 && !counting ? Double(max(0, bytes ?? 0)) / Double(total) : 0,
                    lines: nameLines, dateKey: dateKey, state: state(i))
    }

    private func state(_ i: Int) -> RowState {
        let sel = selection.contains(i)
        let shelf = Shelf.shared.held
        let path = cut.isEmpty && openedPath == nil && shelf.isEmpty ? "" : entries[i].path
        return RowState(selected: sel, joinsAbove: sel && selection.contains(i - 1) && !startsSection(i), joinsBelow: sel && selection.contains(i + 1) && !startsSection(i + 1),
                        active: active, cut: cut.contains(path), shelved: shelf.contains(path), hover: hover == i && !sel, dropTarget: dropIndex == i, opened: openedPath == path && !path.isEmpty,
                        lifted: lifting && sel)
    }

    func repaint() { for i in shown where i < entries.count { cells[entries[i].path]?.set(state(i)) } }
    func reconfigure() { shown = 0..<0; fit(); tile(force: true) }
    func refreshTags() { cells.values.forEach { $0.refreshTags() } }
    func measuredChanged() {
        addUp()
        for i in shown where i < entries.count { if let c = cells[entries[i].path] { setUp(c, i) } }
    }
    override func applyTheme() {
        marquee.backgroundColor = T.accent.withAlphaComponent(0.13).cgColor
        marquee.borderColor = T.accent.withAlphaComponent(0.35).cgColor
        marquee.borderWidth = 0.5
        if !heads.isEmpty { dropHeads(); tile(force: true) }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); cells.values.forEach { $0.applyTheme() } }

    /// Drops every view, for panes that are not on screen.
    func unload() { cells.values.forEach { $0.removeFromSuperview() }; pool.forEach { $0.removeFromSuperview() }; cells = [:]; pool = []; shown = 0..<0; entries = []; selection = []; sections = []; dropHeads(); arrange(force: true) }

    // MARK: Selection

    var selected: [Entry] { selection.compactMap { $0 < entries.count ? entries[$0] : nil } }

    func select(_ s: IndexSet, lead: Int? = nil, scroll: Bool = true) {
        // Files can disappear while the mouse is still down, so never keep a row that no longer exists.
        let s = s.last.map { $0 < entries.count } ?? true ? s : s.filteredIndexSet { $0 < entries.count }
        let changed = s != selection
        selection = s
        if let l = lead, l < entries.count { self.lead = l; if scroll { reveal(l) } }
        repaint()
        if changed { host?.itemsSelected(self); NSAccessibility.post(element: self, notification: .selectedChildrenChanged) }
    }

    func select(names: Set<String>, reveal show: Bool = true) {
        let s = IndexSet(entries.indices.filter { names.contains(entries[$0].name) })
        anchor = s.first
        select(s, lead: s.first, scroll: show)
    }

    func reveal(_ i: Int) {
        guard i < entries.count else { return }
        var r = rect(i).insetBy(dx: 0, dy: -pad)
        // The first row brings its divider into view too.
        if !sections.isEmpty && i - sections[section(of: i)].start < perRow { r.origin.y -= headHeight; r.size.height += headHeight }
        scrollToVisible(r)
        tile()
    }

    override func selectAll(_ sender: Any?) { select(IndexSet(entries.indices)) }
    func deselect() { select(IndexSet()) }
    func invert() { select(IndexSet(entries.indices).subtracting(selection)) }

    func cell(for e: Entry) -> ItemView? { cells[e.path] }

    private func move(_ d: Int, extend: Bool) {
        guard !entries.isEmpty else { return }
        let from = lead ?? (d > 0 ? -1 : entries.count)
        var to = from + d
        if abs(d) > 1 && (to < 0 || to >= entries.count) {
            // Moving down from the second-to-last grid row lands on the last file.
            if d > 0 && from / perRow < (entries.count - 1) / perRow { to = entries.count - 1 } else if look == .grid && abs(d) == perRow { return }
        }
        go(max(0, min(entries.count - 1, to)), extend)
    }
    /// Up and down in the grid. With dividers a row can be short, so the next row is found section by section.
    private func step(_ d: Int, extend: Bool) {
        guard look == .grid, !sections.isEmpty, let from = lead, from < entries.count else { move(d * perRow, extend: extend); return }
        let n = perRow, k = section(of: from), at = from - sections[k].start, column = at % n
        if d > 0 {
            if at / n < (end(k) - sections[k].start - 1) / n { go(min(from + n, end(k) - 1), extend) }
            else if k + 1 < sections.count { go(min(end(k) + column, end(k + 1) - 1), extend) }
        } else if at >= n { go(from - n, extend) }
        else if k > 0 {
            let first = sections[k - 1].start, count = sections[k].start - first
            go(first + min((count - 1) / n * n + column, count - 1), extend)
        }
    }
    private func go(_ to: Int, _ extend: Bool) {
        if extend, let a = anchor { select(IndexSet(min(a, to)...max(a, to)), lead: to) } else { anchor = to; select(IndexSet(integer: to), lead: to) }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { host?.itemsFocused(self); return true }

    override func keyDown(with e: NSEvent) {
        if host?.itemsKey(self, e) == true { return }
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        let shift = mods.contains(.shift), plain = mods.subtracting(.shift).isEmpty
        let page = max(1, Int(visibleRect.height / unit) - 1) * perRow
        switch (e.keyCode, plain) {
        case (125, true): step(1, extend: shift)
        case (126, true): step(-1, extend: shift)
        case (124, true) where look == .grid: move(1, extend: shift)
        case (123, true) where look == .grid: move(-1, extend: shift)
        case (121, _): move(page, extend: shift)
        case (116, _): move(-page, extend: shift)
        case (115, _): if !entries.isEmpty { move(-entries.count, extend: shift); reveal(0) }
        case (119, _): if !entries.isEmpty { move(entries.count, extend: shift); reveal(entries.count - 1) }
        case (36, true), (76, true): if selection.count == 1, let i = selection.first { beginRename(i) }
        case (53, true): deselect()
        default:
            guard mods.subtracting(.shift).isEmpty, let c = e.characters, let s = c.unicodeScalars.first, s.value >= 32, s.value < 0xF700, s.value != 127 else {
                super.keyDown(with: e); return
            }
            typeSelect(c)
        }
    }

    private func typeSelect(_ c: String) {
        let now = Date()
        typed = now.timeIntervalSince(typedAt) < 0.9 ? typed + c.lowercased() : c.lowercased()
        typedAt = now
        guard let i = entries.firstIndex(where: { $0.name.lowercased().hasPrefix(typed) }) else { return }
        anchor = i
        select(IndexSet(integer: i), lead: i)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { setHover(index(at: convert(e.locationInWindow, from: nil))) }
    override func mouseExited(with e: NSEvent) { setHover(nil) }
    private func setHover(_ i: Int?) {
        guard i != hover else { return }
        hover = i
        repaint()
        // A name that had to be shortened shows in full while the pointer rests on it.
        let e = i.flatMap { $0 < entries.count ? entries[$0] : nil }
        toolTip = e.flatMap { cells[$0.path]?.clipped == true ? $0.name : nil }
    }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with e: NSEvent) {
        endRename(commit: true)
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil), hit = index(at: p)
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        guard let i = hit else {
            if !cmd && !shift { deselect() }
            track(from: p, base: cmd || shift ? selection : IndexSet())
            return
        }
        if e.clickCount == 2 && !cmd && !shift { host?.itemsOpen(self, [entries[i]]); return }
        let was = selection.contains(i)
        if shift, let a = anchor {
            select(IndexSet(min(a, i)...max(a, i)), lead: i, scroll: false)
        } else if cmd {
            anchor = i
            var s = selection
            if was { s.remove(i) } else { s.insert(i) }
            select(s, lead: i, scroll: false)
        } else if !was {
            anchor = i
            select(IndexSet(integer: i), lead: i, scroll: false)
        }
        let cell = cells[entries[i].path]
        let onFile = was || cell.map { $0.grabFrame.contains($0.convert(p, from: self)) } ?? true
        // Wait to see whether this is a click or a drag.
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let q = convert(n.locationInWindow, from: nil)
            if n.type == .leftMouseUp {
                if was && !cmd && !shift && selection.count > 1 { anchor = i; select(IndexSet(integer: i), lead: i, scroll: false) }
                return
            }
            if hypot(q.x - p.x, q.y - p.y) > 4 {
                if onFile && selection.contains(i) { startDrag(e) } else { track(from: p, base: IndexSet()) }
                return
            }
        }
    }

    /// Selection box.
    private func track(from start: CGPoint, base: IndexSet) {
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.03)
        defer { NSEvent.stopPeriodicEvents(); marquee.isHidden = true }
        var last: NSEvent?
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if n.type == .leftMouseUp { return }
            if n.type == .leftMouseDragged { last = n }
            guard let l = last else { continue }
            _ = autoscroll(with: l)
            let q = convert(l.locationInWindow, from: nil)
            let box = CGRect(x: min(start.x, q.x), y: min(start.y, q.y), width: abs(q.x - start.x), height: abs(q.y - start.y))
            guard box.width + box.height > 4 else { continue }
            marquee.isHidden = false
            marquee.frame = box.intersection(bounds)
            var hit = IndexSet()
            let a = lower(box.minY), b = upper(box.maxY)
            if a < b { for i in a..<b where look != .grid || rect(i).insetBy(dx: 10, dy: 8).intersects(box) { hit.insert(i) } }
            select(base.symmetricDifference(hit), lead: hit.first ?? lead, scroll: false)
            tile()
        }
    }

    /// Two fingers sideways go back and forward, as in Safari. The folder changes once per swipe.
    override func scrollWheel(with e: NSEvent) {
        if e.phase == .began { swipeX = 0; swipeY = 0; swipeDone = !NSEvent.isSwipeTrackingFromScrollEventsEnabled }
        if !swipeDone && e.hasPreciseScrollingDeltas && e.momentumPhase.isEmpty && (e.phase == .began || e.phase == .changed) {
            swipeX += e.scrollingDeltaX
            swipeY += e.scrollingDeltaY
            if abs(swipeY) > 28 { swipeDone = true }
            else if abs(swipeX) > 64 && abs(swipeX) > abs(swipeY) * 2.5 {
                swipeDone = true
                let right = e.isDirectionInvertedFromDevice ? swipeX > 0 : swipeX < 0
                if host?.itemsSwipe(self, back: right) == true { return }
            }
        }
        super.scrollWheel(with: e)
    }
    override func swipe(with e: NSEvent) { if e.deltaX != 0 { _ = host?.itemsSwipe(self, back: e.deltaX > 0) } }
    override func otherMouseDown(with e: NSEvent) {
        if e.buttonNumber == 3 || e.buttonNumber == 4 { _ = host?.itemsSwipe(self, back: e.buttonNumber == 3) } else { super.otherMouseDown(with: e) }
    }
    /// Pinch to resize grid icons.
    override func magnify(with e: NSEvent) {
        guard look == .grid else { return }
        if e.phase == .began { zoomFrom = Prefs.gridSize; zoom = 0 }
        if zoomFrom == 0 { zoomFrom = Prefs.gridSize }
        zoom += Double(e.magnification)
        let size = (max(40, min(168, zoomFrom * (1 + zoom))) / 8).rounded() * 8
        if size != Prefs.gridSize { host?.itemsZoom(self, size) }
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        if let i = index(at: convert(e.locationInWindow, from: nil)) {
            if !selection.contains(i) { anchor = i; select(IndexSet(integer: i), lead: i, scroll: false) }
        } else { deselect() }
        return host?.itemsMenu(self)
    }

    // MARK: Rename

    func beginRename(_ i: Int) {
        guard i < entries.count else { return }
        endRename(commit: true)
        reveal(i)
        guard let c = cells[entries[i].path] else { return }
        let e = entries[i]
        let f = NSTextField(string: e.name)
        f.cell = CenteredCell(textCell: e.name)
        f.isEditable = true
        f.isSelectable = true
        f.font = Txt.body
        f.alignment = look == .grid ? .center : .left
        f.focusRingType = .none
        f.isBordered = false
        f.drawsBackground = true
        f.backgroundColor = NSColor(cgColor: T.raised) ?? .textBackgroundColor
        f.wantsLayer = true
        f.layer?.cornerRadius = 6
        f.layer?.borderWidth = 1.5
        f.layer?.borderColor = T.accent.withAlphaComponent(0.7).cgColor
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = self
        var box = c.nameFrame.offsetBy(dx: c.frame.minX, dy: c.frame.minY)
        // Room to type, without covering the whole row.
        if look == .grid { box = box.insetBy(dx: -10, dy: 0) } else { box.size.width = min(box.width, max(180, Txt.width(e.name, Txt.body) + 60)) }
        f.frame = box
        addSubview(f)
        editor = f
        editing = e
        window?.makeFirstResponder(f)
        let stem = Paths.split(e.name, isDir: e.isFolder).stem
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        Motion.fade(f.layer, from: 0, to: 1, 0.1)
    }

    var isRenaming: Bool { editor != nil }

    func endRename(commit: Bool) {
        guard let f = editor, let e = editing else { return }
        let text = f.stringValue
        editor = nil; editing = nil
        f.delegate = nil
        let focused = f.currentEditor() != nil
        f.removeFromSuperview()
        if focused { window?.makeFirstResponder(self) }
        if commit && text != e.name { host?.itemsRename(self, e, to: text) }
    }
    func controlTextDidEndEditing(_ n: Notification) { endRename(commit: true) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.cancelOperation(_:)) { endRename(commit: false); return true }
        if s == #selector(NSResponder.insertNewline(_:)) { endRename(commit: true); return true }
        return false
    }

    // MARK: Drag out

    private func startDrag(_ e: NSEvent) {
        var items: [NSDraggingItem] = []
        let mouse = convert(e.locationInWindow, from: nil), card = look != .grid
        let many = selection.count
        // The file under the pointer leads; it carries the count when others ride along.
        let lead = index(at: mouse).flatMap { selection.contains($0) ? $0 : nil } ?? selection.first { cells[entries[$0].path] != nil }
        for i in selection {
            let entry = entries[i]
            let item = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
            if let c = cells[entry.path], !card || many == 1 || i == lead {
                let (img, r) = c.dragImage(card: card, count: i == lead ? many : 1)
                // A card hangs just below the pointer, clear of the row being aimed at.
                // macOS adds its own count badge beside the pointer, so a pile sits a little further right.
                item.setDraggingFrame(card ? CGRect(origin: CGPoint(x: mouse.x + (many > 1 ? 16 : 2), y: mouse.y + 4), size: r.size) : r.offsetBy(dx: c.frame.minX, dy: c.frame.minY), contents: img)
            } else if card {
                // In a list one card stands for the whole pile.
                item.setDraggingFrame(CGRect(x: mouse.x + 2, y: mouse.y + 4, width: 1, height: 1), contents: nil)
            } else {
                item.setDraggingFrame(rect(i), contents: nil)
            }
            items.append(item)
        }
        guard !items.isEmpty else { return }
        let s = beginDraggingSession(with: items, event: e, source: self)
        s.draggingFormation = card ? .none : .pile
        s.animatesToStartingPositionsOnCancelOrFail = true
        lifting = true
        repaint()
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : [.copy, .move, .link, .generic, .delete]
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        Drag.root(self)?.dragFinished()
        lifting = false
        repaint()
        // The Dock's Trash reports a delete and leaves the moving to us.
        if operation == .delete { NSApp.sendAction(#selector(PaneView.moveToTrash(_:)), to: nil, from: self) }
    }

    // MARK: Drag in

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        Drag.root(self)?.dragMoved(info)
        let p = convert(info.draggingLocation, from: nil)
        let vis = visibleRect
        if p.y > vis.maxY - 26 && vis.maxY < bounds.maxY { scroll(NSPoint(x: 0, y: min(bounds.maxY - vis.height, vis.minY + 10))) }
        if p.y < vis.minY + 26 && vis.minY > 0 { scroll(NSPoint(x: 0, y: max(0, vis.minY - 10))) }
        var target: Int?
        if let i = index(at: p), entries[i].isFolder, !Drag.paths(info).contains(entries[i].path) { target = i }
        setDrop(target)
        let op = Drag.operation(info, into: target.map { entries[$0].path } ?? folder)
        setDropHover(target == nil && op != [])
        return op
    }
    private func setDropHover(_ on: Bool) {
        guard on != dropHover else { return }
        dropHover = on
        host?.itemsDropHover(self, on)
    }
    private func setDrop(_ i: Int?) {
        guard i != dropIndex else { return }
        dropIndex = i
        repaint()
        springTimer?.invalidate()
        guard let i else { return }
        // Hold over a folder to open it.
        springTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dropIndex == i, i < self.entries.count else { return }
                let e = self.entries[i]
                self.setDrop(nil)
                self.host?.itemsSpring(self, e)
            }
        }
        RunLoop.main.add(springTimer!, forMode: .eventTracking)
    }
    override func draggingExited(_ i: NSDraggingInfo?) { setDrop(nil); setDropHover(false) }
    override func draggingEnded(_ i: NSDraggingInfo) { setDrop(nil); setDropHover(false); Drag.root(self)?.dragFinished() }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let target = dropIndex.flatMap { $0 < entries.count ? entries[$0] : nil }
        let into = target?.path ?? folder
        let op = Drag.operation(info, into: into)
        setDrop(nil)
        setDropHover(false)
        guard op != [], host?.itemsDrop(info, into: into, op) == true else { return false }
        if let t = target { cells[t.path]?.gulp() } else { arrival = (convert(info.draggingLocation, from: nil), Date()) }
        return true
    }

    override func accessibilityChildren() -> [Any]? { shown.compactMap { $0 < entries.count ? cells[entries[$0].path] : nil } }
}

/// Keeps text vertically centered while editing.
final class CenteredCell: NSTextFieldCell {
    private func inset(_ r: NSRect) -> NSRect {
        let h = ceil(cellSize(forBounds: r).height)
        return NSRect(x: r.minX + 3, y: r.minY + ((r.height - h) / 2).rounded(), width: r.width - 6, height: h)
    }
    override func drawingRect(forBounds r: NSRect) -> NSRect { super.drawingRect(forBounds: inset(r)) }
    override func edit(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, event: NSEvent?) { super.edit(withFrame: inset(r), in: v, editor: editor, delegate: delegate, event: event) }
    override func select(withFrame r: NSRect, in v: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) { super.select(withFrame: inset(r), in: v, editor: editor, delegate: delegate, start: start, length: length) }
}

/// "Today", how many, and a soft line across to the edge.
final class SectionHead: Quiet {
    private let title = TextLayer(), count = TextLayer(), line = Quiet()
    override init() { super.init(); for l in [title, count, line] { addSublayer(l) } }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ text: String, count n: Int, frame f: CGRect, scale: CGFloat) {
        frame = f
        title.set(text, Txt.heading, T.second, width: max(40, f.width - 90), scale: scale, truncate: .end)
        title.place(16, f.height - title.bounds.height - 5)
        count.set(n.formatted(), Txt.small, T.third, width: 60, scale: scale, shared: true)
        count.place(title.frame.maxX + 6, title.frame.midY - count.bounds.height / 2)
        let x = count.frame.maxX + 10
        line.frame = CGRect(x: x, y: title.frame.midY.rounded(), width: max(0, f.width - 18 - x), height: 1)
        line.backgroundColor = T.press
    }
}

/// Shared drag rules for rows, tabs, the sidebar and the path bar.
@MainActor enum Drag {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    private static var sequence = -1, cached: Set<String> = [], ordered: [String] = []

    /// The window's contents, which decide when the shelf slides in.
    static func root(_ v: NSView) -> RootView? { (v.window?.windowController as? BrowserWindow)?.root }

    /// Reading the pasteboard is slow, so it happens once per drag.
    private static func load(_ info: NSDraggingInfo) {
        guard info.draggingSequenceNumber != sequence else { return }
        sequence = info.draggingSequenceNumber
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        ordered = urls.map(\.path)
        cached = Set(ordered)
    }
    static func paths(_ info: NSDraggingInfo) -> Set<String> { load(info); return cached }
    static func list(_ info: NSDraggingInfo) -> [String] { load(info); return ordered }

    /// Same disk moves, another disk copies. Option always copies and Command always moves.
    static func operation(_ info: NSDraggingInfo, into folder: String) -> NSDragOperation {
        let list = list(info), mask = info.draggingSourceOperationMask
        if folder.isEmpty { return [] }
        if list.isEmpty { return .copy }
        if cached.contains(folder) || cached.contains(where: { Paths.isInside(folder, $0) }) { return [] }
        if mask == .copy { return .copy }
        let home = list.allSatisfy { Paths.parent($0) == folder }
        if mask.contains(.move) && (Paths.device(list[0]) == Paths.device(folder) || !mask.contains(.copy)) { return home ? [] : .move }
        if mask.contains(.copy) { return .copy }
        return mask.contains(.generic) && !home ? .move : []
    }
}
