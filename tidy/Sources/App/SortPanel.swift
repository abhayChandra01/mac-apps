import AppKit

/// How the folder is arranged, all in one place: what to sort by, which way, and what to show.
/// Changes apply at once and the panel stays open, so trying a few costs one click each.
final class SortPanel: Sheet {
    private weak var pane: PaneView?
    private let anchor: NSView
    private var keys: [(SortKey, SoftButton)] = []
    private var direction: Segments?
    private var toggles: [ToggleRow] = []
    private let title = Label("Sort by", Txt.tiny, { T.third })
    private let sizeLabel = Label("Icon size"), smaller = SoftButton("minus", tip: "Smaller icons"), bigger = SoftButton("plus", tip: "Bigger icons")
    private var key: SortKey?

    override var cardWidth: CGFloat { 268 }
    override var cardHeight: CGFloat { 14 + 20 + 3 * 36 + 8 + 28 + 12 + CGFloat(toggles.count) * 28 + (icons ? 30 : 0) + 8 }
    private var icons: Bool { pane?.state.look == .grid }

    init(_ pane: PaneView, from anchor: NSView) {
        self.pane = pane
        self.anchor = anchor
        super.init()
        card.addSubview(title)
        for (k, symbol) in [(SortKey.name, "textformat"), (.size, "chart.bar.fill"), (.added, "tray.and.arrow.down"), (.modified, "pencil"), (.created, "calendar"), (.kind, "square.on.circle")] {
            let b = SoftButton(symbol, title: k.title) { [weak self] in self?.pane?.sort(by: k); self?.refresh() }
            b.symbolSize = 11.5
            b.idleFill = { T.field }
            b.layer?.cornerRadius = 9
            keys.append((k, b))
            card.addSubview(b)
        }
        func toggle(_ t: String, _ get: @escaping () -> Bool, _ run: @escaping () -> Void) {
            let r = ToggleRow(t, get) { [weak self] in run(); self?.refresh() }
            toggles.append(r)
            card.addSubview(r)
        }
        toggle("Dividers by date, size or kind", { [weak pane] in pane?.state.order.grouped == true }) { [weak pane] in pane?.toggleGrouped(nil) }
        toggle("Folders first", { [weak pane] in pane?.state.order.foldersFirst == true }) { [weak pane] in pane?.toggleFoldersFirst(nil) }
        toggle("Folder sizes", { Prefs.folderSizes }) { NSApp.sendAction(#selector(BrowserWindow.toggleFolderSizes(_:)), to: nil, from: nil) }
        toggle("Hidden files", { Prefs.hidden }) { NSApp.sendAction(#selector(BrowserWindow.toggleHidden(_:)), to: nil, from: nil) }
        toggle("Roomy rows", { Prefs.roomy }) { NSApp.sendAction(#selector(BrowserWindow.toggleRoomy(_:)), to: nil, from: nil) }
        smaller.action = { [weak pane] in pane?.smallerIcons(nil) }
        bigger.action = { [weak pane] in pane?.biggerIcons(nil) }
        for v in [sizeLabel, smaller, bigger] as [NSView] { v.isHidden = !icons; card.addSubview(v) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        guard let pane else { return }
        let o = pane.order
        for (k, b) in keys { b.isOn = k == o.key }
        if key != o.key {
            key = o.key
            direction?.removeFromSuperview()
            let d = Segments(titles: o.key.directions)
            d.onPick = { [weak self] in self?.pane?.sort(ascending: $0 == 0); self?.refresh() }
            d.selected = o.ascending ? 0 : 1
            card.addSubview(d)
            direction = d
            needsLayout = true
        }
        direction?.selected = o.ascending ? 0 : 1
        toggles.forEach { $0.refresh() }
    }

    /// Hangs from its button instead of covering the middle of the window, and leaves the files undimmed.
    override func applyTheme() { super.applyTheme(); layer?.backgroundColor = nil }
    override func place(_ size: CGSize) -> CGPoint {
        let r = anchor.convert(anchor.bounds, to: self)
        return CGPoint(x: max(10, min(bounds.width - size.width - 10, r.maxX - size.width)), y: min(bounds.height - size.height - 10, r.maxY + 6))
    }
    override func appear() {
        Motion.fade(card.layer, from: 0, to: 1, 0.12)
        Motion.scale(card.layer, from: 0.9, stiffness: 560, damping: 30, center: CGPoint(x: card.bounds.width - 20, y: 0))
        window?.makeFirstResponder(self)
    }
    override func arrange(_ b: CGRect) {
        title.frame = CGRect(x: 16, y: 12, width: 120, height: 16)
        let w = (b.width - 24 - 6) / 2
        var y: CGFloat = 34
        for (i, k) in keys.enumerated() {
            k.1.frame = CGRect(x: 12 + CGFloat(i % 2) * (w + 6), y: y + CGFloat(i / 2) * 36, width: w, height: 30)
        }
        y += 3 * 36 + 6
        direction?.frame = CGRect(x: 12, y: y, width: b.width - 24, height: 28)
        y += 28 + 12
        for t in toggles { t.frame = CGRect(x: 8, y: y, width: b.width - 16, height: 28); y += 28 }
        sizeLabel.frame = CGRect(x: 16, y: y, width: 120, height: 28)
        smaller.frame = CGRect(x: b.width - 70, y: y + 2, width: 26, height: 24)
        bigger.frame = CGRect(x: b.width - 42, y: y + 2, width: 26, height: 24)
    }
}

/// A label and a small switch. The whole row is the click target.
final class ToggleRow: Box {
    private let text: String, get: () -> Bool, run: () -> Void
    private let label = TextLayer(), track = Quiet(), knob = Quiet()
    private var on = false, hovering = false
    init(_ text: String, _ get: @escaping () -> Bool, _ run: @escaping () -> Void) {
        self.text = text; self.get = get; self.run = run
        super.init(radius: 7)
        on = get()
        for l in [label, track, knob] as [CALayer] { layer?.addSublayer(l) }
        track.cornerRadius = 8
        knob.cornerRadius = 6
        knob.backgroundColor = CGColor(gray: 1, alpha: 1)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(text)
        setAccessibilityValue(on)
    }
    required init?(coder: NSCoder) { fatalError() }
    func refresh() {
        guard get() != on else { return }
        on.toggle()
        setAccessibilityValue(on)
        needsLayout = true
        Motion.slide(knob, from: CGPoint(x: on ? -11 : 11, y: 0))
    }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        setFill(hovering ? T.hover : nil, soft: !hovering)
        label.set(text, Txt.body, T.text, width: bounds.width - 54, scale: scale)
        label.place(8, (bounds.height - label.bounds.height) / 2)
        track.frame = CGRect(x: bounds.width - 35, y: bounds.midY - 8, width: 27, height: 16)
        track.backgroundColor = on ? T.accent.cgColor : T.dark ? CGColor(gray: 1, alpha: 0.18) : CGColor(gray: 0, alpha: 0.16)
        knob.frame = CGRect(x: track.frame.minX + (on ? 13 : 2), y: bounds.midY - 6, width: 12, height: 12)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsLayout = true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { run() } }
    override func accessibilityPerformPress() -> Bool { run(); return true }
}
