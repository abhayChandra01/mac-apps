import AppKit

struct TabState: Codable {
    var panes: [PaneState]
    var active = 0
    var path: String { panes[min(active, panes.count - 1)].path }
}

final class TabPill: Box {
    let label = TextLayer(), close = SoftButton("xmark", tip: "Close tab")
    private let icon = Quiet()
    var title = "" { didSet { if title != oldValue { needsLayout = true; setAccessibilityLabel(title) } } }
    var path = "" { didSet { needsLayout = true; toolTip = Format.short(path) } }
    var on = false { didSet { if on != oldValue { needsLayout = true } } }
    var alone = false { didSet { if alone != oldValue { needsLayout = true } } }
    fileprivate var hovering = false, dropping = false
    fileprivate var spring: Timer?
    weak var strip: TabStrip?

    init() {
        super.init(radius: 8)
        layer?.addSublayer(icon)
        layer?.addSublayer(label)
        close.symbolSize = 8
        close.isHidden = true
        addSubview(close)
        registerForDraggedTypes(Drag.types)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        setFill(dropping ? T.select : alone ? nil : on ? T.sheet : hovering ? T.hover : nil, soft: !hovering && !dropping, time: 0.14)
        layer?.shadowOpacity = on && !alone ? (T.dark ? 0.2 : 0.07) : 0
        layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        layer?.shadowRadius = 2.5
        layer?.shadowOffset = CGSize(width: 0, height: 0.5)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)
        if let img = Art.folder(16, scale) {
            icon.contents = img
            icon.contentsScale = scale
            icon.frame = CGRect(x: 9, y: (bounds.height - 16) / 2, width: 16, height: 16)
        }
        label.set(title, on ? Txt.bodyMedium : Txt.body, on ? T.text : T.second, width: bounds.width - 32 - (hovering && !alone ? 22 : 8), scale: scale, truncate: .end)
        label.place(30, (bounds.height - label.bounds.height) / 2)
        close.isHidden = !hovering || alone
        close.frame = CGRect(x: bounds.width - 22, y: (bounds.height - 16) / 2, width: 16, height: 16)
        close.layer?.cornerRadius = 5
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsLayout = true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) { strip?.press(self, e) }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { close.action() } }
    override func accessibilityPerformPress() -> Bool { strip?.pick(self); return true }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        let o = Drag.operation(i, into: path)
        dropping = o != []
        needsLayout = true
        spring = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in MainActor.assumeIsolated { if let self { self.strip?.pick(self) } } }
        RunLoop.main.add(spring!, forMode: .eventTracking)
        return o
    }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { Drag.operation(i, into: path) }
    override func draggingExited(_ i: NSDraggingInfo?) { spring?.invalidate(); dropping = false; needsLayout = true }
    override func draggingEnded(_ i: NSDraggingInfo) { draggingExited(i) }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { strip?.onDrop?(i, path, Drag.operation(i, into: path)) ?? false }
}

/// Tabs. They share the row with the window buttons, so they cost no extra height.
final class TabStrip: Box {
    private var pills: [TabPill] = []
    private let plus = SoftButton("plus", tip: "New tab")
    private(set) var current = 0
    var onPick: ((Int) -> Void)?, onClose: ((Int) -> Void)?, onNew: (() -> Void)?, onMove: ((Int, Int) -> Void)?
    var onDrop: ((NSDraggingInfo, String, NSDragOperation) -> Bool)?
    private var dragging: TabPill?

    init() {
        super.init()
        plus.symbolSize = 11.5
        plus.action = { [weak self] in self?.onNew?() }
        addSubview(plus)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Which tab a click on its close button is about to remove.
    private var closing: Int?

    func update(_ paths: [String], current: Int) {
        let before = pills.map { ($0, $0.frame.minX) }, had = pills.count
        var added: TabPill?
        // One tab fewer: take out the one that closed, so its neighbors slide over to fill the gap.
        if paths.count == had - 1 {
            let i = min(closing ?? self.current, had - 1)
            pills.remove(at: i).removeFromSuperview()
        }
        closing = nil
        while pills.count > paths.count { pills.removeLast().removeFromSuperview() }
        while pills.count < paths.count {
            let p = TabPill()
            p.strip = self
            p.close.action = { [weak self, weak p] in
                if let self, let p, let i = self.pills.firstIndex(where: { $0 === p }) { self.closing = i; self.onClose?(i) }
            }
            // A new tab opens right after the one in front.
            if paths.count == had + 1 && had > 0 { pills.insert(p, at: min(self.current + 1, pills.count)); added = p } else { pills.append(p) }
            addSubview(p)
        }
        self.current = current
        for (i, p) in pills.enumerated() {
            p.title = PathBar.title(paths[i])
            p.path = paths[i]
            p.on = i == current
            p.alone = paths.count == 1
        }
        arrange(animated: false)
        if pills.count != had && had > 0 && window != nil {
            for (p, x) in before where p.superview != nil { Motion.slide(p.layer, from: CGPoint(x: x - p.frame.minX, y: 0)) }
            Motion.slide(plus.layer, from: CGPoint(x: (pills.count > had ? -1 : 1) * min(60, tabWidth), y: 0))
        }
        if let added {
            Motion.fade(added.layer, from: 0, to: 1, 0.18)
            Motion.scale(added.layer, from: 0.82)
        }
    }
    func pick(_ p: TabPill) { if let i = pills.firstIndex(where: { $0 === p }) { onPick?(i) } }

    private var tabWidth: CGFloat { min(176, max(56, (bounds.width - 34) / CGFloat(max(1, pills.count)) - 3)) }
    private func arrange(animated: Bool) {
        let w = tabWidth
        for (i, p) in pills.enumerated() where p !== dragging {
            let r = CGRect(x: CGFloat(i) * (w + 3), y: (bounds.height - 28) / 2, width: w, height: 28)
            if animated { Motion.views(0.22) { p.animator().frame = r } } else { p.frame = r }
        }
        plus.frame = CGRect(x: CGFloat(pills.count) * (w + 3) + 2, y: (bounds.height - 24) / 2, width: 26, height: 24)
    }
    override func layout() { super.layout(); arrange(animated: false) }

    /// Click selects. Dragging reorders while the others make room.
    fileprivate func press(_ p: TabPill, _ e: NSEvent) {
        pick(p)
        guard pills.count > 1 else {
            window?.performDrag(with: e)
            return
        }
        let start = e.locationInWindow.x, origin = p.frame.minX
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), n.type == .leftMouseDragged {
            let dx = n.locationInWindow.x - start
            if dragging == nil && abs(dx) < 4 { continue }
            dragging = p
            p.layer?.zPosition = 5
            let w = tabWidth + 3
            p.frame.origin.x = max(0, min(CGFloat(pills.count - 1) * w, origin + dx))
            let to = Int((p.frame.midX / w).rounded(.down)), from = pills.firstIndex { $0 === p }!
            if to != from && pills.indices.contains(to) {
                pills.remove(at: from)
                pills.insert(p, at: to)
                current = to
                onMove?(from, to)
                arrange(animated: true)
            }
        }
        if dragging != nil { dragging = nil; p.layer?.zPosition = 0; arrange(animated: true) }
    }
}
