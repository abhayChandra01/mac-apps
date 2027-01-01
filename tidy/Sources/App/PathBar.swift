import AppKit

/// Clickable folders from the disk down to here. Each one accepts drops.
final class Crumb: Box {
    let path: String
    private let label = TextLayer()
    private let isLast: Bool
    private let text: String
    private var hovering = false, dropping = false
    var go: ((String) -> Void)?
    var drop: ((NSDraggingInfo, String, NSDragOperation) -> Bool)?
    var spring: Timer?

    init(_ path: String, _ text: String, last: Bool) {
        self.path = path; self.text = text; isLast = last
        super.init(radius: 6)
        layer?.addSublayer(label)
        registerForDraggedTypes(Drag.types)
        toolTip = Format.short(path)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var font: NSFont { isLast ? .systemFont(ofSize: 12.5, weight: .semibold) : Txt.body }
    var fitting: CGFloat { Txt.width(text, font) + 13 }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        setFill(dropping ? T.select : hovering && !isLast ? T.hover : nil, soft: !hovering && !dropping)
        label.set(text, font, isLast || hovering ? T.text : T.second, width: bounds.width - 8, scale: scale)
        label.place((bounds.width - label.bounds.width) / 2, (bounds.height - label.bounds.height) / 2)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsLayout = true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { go?(path) } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { go?(path); return true }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        let op = Drag.operation(i, into: path)
        dropping = op != []
        needsLayout = true
        spring = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.isLast { self.go?(self.path) } }
        }
        RunLoop.main.add(spring!, forMode: .eventTracking)
        return op
    }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { Drag.operation(i, into: path) }
    override func draggingExited(_ i: NSDraggingInfo?) { spring?.invalidate(); dropping = false; needsLayout = true }
    override func draggingEnded(_ i: NSDraggingInfo) { draggingExited(i) }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { drop?(i, path, Drag.operation(i, into: path)) ?? false }
}

final class PathBar: Box {
    var go: ((String) -> Void)?
    var drop: ((NSDraggingInfo, String, NSDragOperation) -> Bool)?
    var onTyped: ((String) -> Void)?
    private var crumbs: [Crumb] = []
    private var arrows: [Quiet] = []
    private var field: SoftField?
    var path = "" { didSet { if path != oldValue { endEdit(); build() } } }

    static func title(_ path: String) -> String {
        if path == NSHomeDirectory() { return "Home" }
        if path == "/" { return (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Mac" }
        if path == NSHomeDirectory() + "/.Trash" { return "Trash" }
        if path.hasSuffix("/com~apple~CloudDocs") { return "iCloud Drive" }
        return Paths.name(path).replacingOccurrences(of: ":", with: "/")
    }

    private func build() {
        crumbs.forEach { $0.removeFromSuperview() }
        arrows.forEach { $0.removeFromSuperlayer() }
        arrows = []
        var list: [String] = [path], p = path
        let home = NSHomeDirectory()
        // Inside the home folder, "Home" is the root people think in.
        while p != "/" && p != home && !(Paths.parent(p) == "/Volumes") { p = Paths.parent(p); list.insert(p, at: 0) }
        crumbs = list.enumerated().map { i, p in
            let c = Crumb(p, PathBar.title(p), last: i == list.count - 1)
            c.go = { [weak self] in
                guard let self else { return }
                if $0 == self.path { self.edit() } else { self.go?($0) }
            }
            c.drop = { [weak self] in self?.drop?($0, $1, $2) ?? false }
            addSubview(c)
            return c
        }
        for _ in crumbs.dropFirst() { let a = Quiet(); layer?.addSublayer(a); arrows.append(a) }
        needsLayout = true
    }

    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        field?.frame = bounds
        // When space is short, middle folders go first and the current one stays.
        var widths = crumbs.map(\.fitting)
        let gap: CGFloat = 11
        var hidden = Set<Int>()
        func total() -> CGFloat { widths.enumerated().reduce(0) { $0 + (hidden.contains($1.offset) ? 0 : $1.element + gap) } - gap }
        var next = 1
        while total() > bounds.width && next < crumbs.count - 1 { hidden.insert(next); next += 1 }
        if total() > bounds.width && crumbs.count > 1 { hidden.insert(0) }
        if total() > bounds.width, let last = widths.indices.last { widths[last] = max(30, bounds.width) }
        var x: CGFloat = 0, first = true
        let img = Sym.image("chevron.compact.right", 10, .medium, T.third, scale: scale)
        for (i, c) in crumbs.enumerated() {
            c.isHidden = hidden.contains(i) || field != nil
            if i > 0 { arrows[i - 1].isHidden = c.isHidden || first }
            if hidden.contains(i) { continue }
            if i > 0 && !first, let img {
                let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
                arrows[i - 1].contents = img
                arrows[i - 1].frame = CGRect(x: x + (gap - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
                x += gap
            }
            c.frame = CGRect(x: x, y: (bounds.height - 22) / 2, width: widths[i], height: 22)
            x += widths[i]
            first = false
        }
    }

    override func mouseUp(with e: NSEvent) { edit() }
    override func mouseDown(with e: NSEvent) {}
    override var mouseDownCanMoveWindow: Bool { false }

    func edit() {
        guard field == nil else { return }
        let f = SoftField("Type a path, such as ~/Documents")
        f.text = Format.short(path)
        f.onSubmit = { [weak self, weak f] in
            guard let self, let f else { return }
            let t = (f.text as NSString).expandingTildeInPath
            self.endEdit()
            self.onTyped?(t)
        }
        f.onCancel = { [weak self] in self?.endEdit(); self?.onTyped?("") }
        addSubview(f)
        field = f
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(f.field)
        f.field.currentEditor()?.selectAll(nil)
        Motion.fade(f.layer, from: 0, to: 1, 0.12)
    }
    private func endEdit() { field?.removeFromSuperview(); field = nil; needsLayout = true }
}

/// Column titles. Click to sort, drag an edge to resize.
final class HeaderView: Box {
    var order = SortOrder() { didSet { needsLayout = true } }
    var onSort: ((SortKey) -> Void)?
    var onResize: (() -> Void)?
    var locationTitle = false { didSet { needsLayout = true } }
    /// The Size view has two columns of its own.
    var sizes = false { didSet { if sizes != oldValue { needsLayout = true; window?.invalidateCursorRects(for: self) } } }
    /// The date column follows the sorting, so sorting by Date Added shows that date.
    private var dateKey: SortKey { order.key.isDate ? order.key : .modified }
    private let labels = [SortKey.name, .modified, .size, .kind].map { ($0, TextLayer()) }
    private let arrow = Quiet()
    init() {
        super.init()
        labels.forEach { layer?.addSublayer($0.1) }
        layer?.addSublayer(arrow)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    private func rects() -> [(SortKey, CGRect)] {
        if sizes { return [(.name, CGRect(x: 54, y: 0, width: 120, height: 0)), (.size, CGRect(x: bounds.width - 18 - 46, y: 0, width: 46, height: 0))] }
        let c = Columns(width: bounds.width, location: locationTitle)
        return [(.name, c.name), (.modified, c.date), (.size, c.size), (.kind, c.kind)].compactMap { k, r in r.map { (k, $0) } }
    }
    override func layout() {
        super.layout()
        let rects = Dictionary(uniqueKeysWithValues: rects())
        arrow.contents = nil
        for (k, l) in labels {
            guard let r = rects[k] else { l.clear(); continue }
            let on = order.key == k || k == .modified && order.key.isDate
            l.set(k == .kind && locationTitle ? "Location" : k == .modified ? dateKey.title : k.title, .systemFont(ofSize: 10.5, weight: on ? .semibold : .medium), on ? T.second : T.third, width: r.width, scale: scale)
            l.place(r.minX, (bounds.height - l.bounds.height) / 2)
            if on, let img = Sym.image(order.ascending ? "chevron.up" : "chevron.down", 7.5, .bold, T.second, scale: scale) {
                arrow.contents = img
                let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
                arrow.frame = CGRect(x: l.frame.maxX + 4, y: (bounds.height - h) / 2, width: w, height: h)
            }
        }
    }
    private func edge(at x: CGFloat) -> SortKey? { sizes ? nil : rects().first { $0.0 != .name && abs($0.1.minX - 7 - x) < 5 }?.0 }
    override func resetCursorRects() {
        for (k, r) in rects() where k != .name && !sizes { addCursorRect(CGRect(x: r.minX - 12, y: 0, width: 10, height: bounds.height), cursor: .resizeLeftRight) }
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let k = edge(at: p.x), let start = Columns.widths[k] {
            while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), n.type == .leftMouseDragged {
                Columns.widths[k] = max(60, min(260, start + p.x - convert(n.locationInWindow, from: nil).x))
                needsLayout = true
                onResize?()
            }
            window?.invalidateCursorRects(for: self)
            return
        }
        if let hit = rects().first(where: { p.x >= $0.1.minX - 6 && p.x < $0.1.maxX + 8 }) { onSort?(hit.0 == .modified ? dateKey : hit.0) }
    }
}
