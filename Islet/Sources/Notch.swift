import AppKit

final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // AppKit would otherwise push the window below the menu bar.
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

/// The whole interface: one view, one layer tree. Tabs are built when shown and thrown away on close.
final class NotchView: NSView, NSDraggingSource {
    static let openWidth: CGFloat = 600, contentHeight: CGFloat = 158
    static let margin: CGFloat = 32           // room for the shadow and for springs to overshoot

    enum State { case closed, peek, open }
    private(set) var state = State.closed
    private var hovering = false              // closed, pointer on the notch
    private(set) var dropping = false
    private var dragSession = false

    private var notch = CGSize(width: 190, height: 32)
    var openSize: CGSize { CGSize(width: Self.openWidth, height: notch.height + Self.contentHeight) }

    private let stage = Layer(), body = Shape(), rim = Shape(), clip = Layer(), clipMask = Shape()
    private var wings: Layer?, wingKind = Wing.none, wingLeft: CALayer?, wingRight: CALayer?
    private var wingWidth: CGFloat = 0
    private var chrome: Layer?, tabButtons: [(Button, Shape)] = [], tabPill: Layer?, pastePill: Button?
    private var tab: Tab?, tabIndex = 0
    private var peekLayer: Layer?

    private var openWork: DispatchWorkItem?, closeWork: DispatchWorkItem?, settleWork: DispatchWorkItem?, peekWork: DispatchWorkItem?
    private var ticker: Timer?
    private var hot: Button?, pressed: Button?, pressPoint = CGPoint.zero
    private var scrollX: CGFloat = 0, scrollLocked = false
    let sampler = Sampler()

    // MARK: setup

    init() {
        super.init(frame: .zero)
        let root = Layer()
        root.isGeometryFlipped = true
        layer = root
        wantsLayer = true
        root.addSublayer(stage)
        body.fillColor = Palette.black
        body.shadowColor = Palette.black
        body.shadowOpacity = 0
        body.shadowRadius = 15
        body.shadowOffset = CGSize(width: 0, height: 7)
        stage.addSublayer(body)
        // A faint line of light along the sides and the bottom, so the panel keeps its outline on a dark wallpaper.
        rim.fillColor = nil
        rim.strokeColor = Palette.white(0.11)
        rim.lineWidth = 1
        rim.opacity = 0
        stage.addSublayer(rim)
        stage.addSublayer(clip)
        registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))

        watchDrags()
        _ = sampler.sample(full: false)           // so the first look at Stats already has a CPU reading
        NowPlaying.shared.onChange = { [weak self] track, art in self?.playingChanged(track, art) }
        Shelf.shared.onChange = { [weak self] in self?.tab?.reload(); self?.refreshChrome(); self?.updateWings() }
        Focus.shared.onChange = { [weak self] in self?.tab?.reload(); self?.updateWings() }
        Focus.shared.onDone = { [weak self] in self?.peek("Time's up", icon: Icon.timer, tint: Palette.orange, seconds: 5) }
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private weak var place: NSScreen?

    func arrange() {
        let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        guard let s else { return }
        place = s
        screenScale = s.backingScaleFactor
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
        } else {
            let bar = s.frame.maxY - s.visibleFrame.maxY
            notch = CGSize(width: 190, height: bar > 20 ? min(bar, 38) : 28)
        }
        if state == .open { close(now: true) }
        layoutWindow()
        updateWings(force: true)
        setShape(animated: false)
    }

    private var closedWidth: CGFloat { notch.width + wingWidth * 2 }

    private func layoutWindow() {
        guard let s = place, let w = window else { return }
        let m = Self.margin
        let size = state == .open ? CGSize(width: openSize.width + m * 2, height: openSize.height + m + 4)
            : state == .peek ? CGSize(width: max(closedWidth, 300) + m * 2, height: notch.height + 34 + m)
            : CGSize(width: closedWidth + 24, height: notch.height + 6)
        let f = NSRect(x: (s.frame.midX - size.width / 2).rounded(), y: s.frame.maxY - size.height, width: size.width, height: size.height)
        if w.frame != f { w.setFrame(f, display: false) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.position = CGPoint(x: f.width / 2, y: 0)
        CATransaction.commit()
        clip.frame = CGRect(x: -openSize.width / 2, y: 0, width: openSize.width, height: openSize.height + 20)
    }

    // MARK: shape

    /// Same element count for every size, so any two shapes interpolate.
    private func path(_ w: CGFloat, _ h: CGFloat, ear e: CGFloat, corner r: CGFloat, dx: CGFloat = 0, closed: Bool = true) -> CGPath {
        let p = CGMutablePath(), x = w / 2, k = r * 0.45, t = CGAffineTransform(translationX: dx, y: 0)
        p.move(to: CGPoint(x: -x - e, y: 0), transform: t)
        p.addCurve(to: CGPoint(x: -x, y: e), control1: CGPoint(x: -x - e * 0.45, y: 0), control2: CGPoint(x: -x, y: e * 0.55), transform: t)
        p.addLine(to: CGPoint(x: -x, y: h - r), transform: t)
        p.addCurve(to: CGPoint(x: -x + r, y: h), control1: CGPoint(x: -x, y: h - k), control2: CGPoint(x: -x + k, y: h), transform: t)
        p.addLine(to: CGPoint(x: x - r, y: h), transform: t)
        p.addCurve(to: CGPoint(x: x, y: h - r), control1: CGPoint(x: x - k, y: h), control2: CGPoint(x: x, y: h - k), transform: t)
        p.addLine(to: CGPoint(x: x, y: e), transform: t)
        p.addCurve(to: CGPoint(x: x + e, y: 0), control1: CGPoint(x: x, y: e * 0.55), control2: CGPoint(x: x + e * 0.45, y: 0), transform: t)
        if closed { p.closeSubpath() }
        return p
    }

    private func setShape(animated: Bool = true) {
        let w: CGFloat, h: CGFloat, e: CGFloat, r: CGFloat, k: CGFloat, c: CGFloat
        switch state {
        case .open: (w, h, e, r, k, c) = (openSize.width, openSize.height, 12, 32, 380, 30)
        case .peek: (w, h, e, r, k, c) = (max(closedWidth, 300), notch.height + 32, 9, 20, 340, 27)
        case .closed: (w, h, e, r, k, c) = (closedWidth + (hovering ? 8 : 0), notch.height + (hovering ? 3 : 0), 6, 11, 420, hovering ? 24 : 39)
        }
        let p = path(w, h, ear: e, corner: r), m = path(w, h, ear: e, corner: r, dx: openSize.width / 2)
        let line = path(w, h, ear: e, corner: r, closed: false)
        if clip.mask == nil { clipMask.path = body.path.map { _ in path(closedWidth, notch.height, ear: 6, corner: 11, dx: openSize.width / 2) }; clip.mask = clipMask }
        if animated {
            spring(body, "path", to: p, stiffness: k, damping: c)
            spring(clipMask, "path", to: m, stiffness: k, damping: c)
            spring(rim, "path", to: line, stiffness: k, damping: c)
            ease(body, "shadowOpacity", to: Float(state == .closed ? 0 : 0.5), 0.22)
            ease(rim, "opacity", to: Float(state == .closed ? 0 : 1), state == .closed ? 0.1 : 0.3)
        } else {
            body.removeAllAnimations(); clipMask.removeAllAnimations(); rim.removeAllAnimations()
            body.path = p; clipMask.path = m; rim.path = line
            body.shadowOpacity = 0; rim.opacity = 0
        }
    }

    // MARK: open and close

    func open(_ index: Int? = nil) {
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
        settleWork?.cancel(); settleWork = nil
        guard state != .open else { if let index { select(index) }; return }
        endPeek()
        state = .open; hovering = false
        Shelf.shared.refresh()
        layoutWindow()
        setShape()
        if let w = wings { ease(w, "opacity", to: Float(0), 0.12) }
        dropContent()
        buildChrome()
        tabIndex = -1
        select(index ?? min(max(Prefs.tab, 0), Tab.count - 1))
        haptic()
        // The media reader is another process; starting it waits until the first frame is on its way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in if self?.state == .open { NowPlaying.shared.panelOpen = true } }
    }

    func close(now: Bool = false) {
        closeWork?.cancel(); closeWork = nil
        guard state == .open else { return }
        state = .closed; dropping = false
        hot = nil; pressed = nil
        ticker?.invalidate(); ticker = nil
        NowPlaying.shared.panelOpen = false
        for l in [chrome, tab?.layer] as [Layer?] {
            guard let l else { continue }
            ease(l, "opacity", to: Float(0), 0.1)
            ease(l, "transform.scale", to: 0.95, 0.18)
        }
        setShape(animated: !now)
        updateWings()
        let w = DispatchWorkItem { [weak self] in self?.settle() }
        settleWork = w
        now ? w.perform() : DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: w)
    }

    /// Everything the panel needed is released once the closing animation has finished.
    private func settle() {
        guard state == .closed else { return }
        dropContent()
        NowPlaying.shared.shrinkArt()
        updateWings(force: true)
        layoutWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { malloc_zone_pressure_relief(nil, 0) }
    }

    private func dropContent() {
        tab?.close(); tab?.layer.removeFromSuperlayer(); tab = nil
        chrome?.removeFromSuperlayer(); chrome = nil
        tabButtons = []; tabPill = nil; pastePill = nil
        hot = nil; pressed = nil
    }

    func haptic() {
        if !Prefs.noHaptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    // MARK: tabs

    private static let tabIcons: [(StaticString, String)] = [(Icon.music, "Music"), (Icon.shelf, "Shelf"), (Icon.stats, "Stats"),
                                                           (Icon.timer, "Timer"), (Icon.tools, "Tools"), (Icon.gear, "Settings")]

    private func buildChrome() {
        let c = Layer()
        c.frame = CGRect(x: 0, y: 0, width: openSize.width, height: notch.height)
        let y = notch.height / 2 + 1
        let pill = roundRect(CGRect(x: 0, y: y - 12, width: 32, height: 24), 12, Palette.white(0.14))
        c.addSublayer(pill)
        tabPill = pill
        for (i, t) in Self.tabIcons.enumerated() {
            let x = i < 5 ? 34 + CGFloat(i) * 34 : openSize.width - 34
            let (b, s) = iconButton(t.0, size: 14, center: CGPoint(x: x, y: y), box: 26, label: t.1) { [weak self] in self?.select(i) }
            b.over = Palette.clear
            b.onHover = { [weak s] h in guard let s else { return }; spring(s, "transform.scale", to: h ? 1.15 : 1.0, stiffness: 400, damping: 16) }
            c.addSublayer(b)
            tabButtons.append((b, s))
        }
        clip.addSublayer(c)
        chrome = c
        refreshChrome()
        enter(tabButtons.map { $0.0 }, dy: -6, delay: 0.02, step: 0.014)
    }

    /// The Paste button follows the clipboard, on every tab.
    private func refreshChrome() {
        guard let c = chrome else { return }
        let clip = Shelf.shared.freshClip
        let title: String? = clip == .files ? "Paste file" : clip == .image ? "Paste image" : nil
        if title == pastePill?.label { return }
        pastePill?.removeFromSuperlayer(); pastePill = nil
        guard let title else { return }
        let w: CGFloat = title.count > 10 ? 116 : 104
        let b = pillButton(Icon.paste, title, frame: CGRect(x: openSize.width - 58 - w, y: notch.height / 2 - 11, width: w, height: 24),
                           tint: Palette.black, rest: Palette.primary) { [weak self] in self?.paste() }
        b.over = Palette.white(1)
        c.addSublayer(b)
        pastePill = b
        spring(b, "transform.scale", to: 1.0, from: 0.6, delay: 0.12, stiffness: 420, damping: 18)
        ease(b, "opacity", to: Float(1), from: Float(0), 0.15, delay: 0.12)
    }

    func paste() {
        guard Shelf.shared.paste() else { return }
        haptic()
        select(1)
        refreshChrome()
    }

    func select(_ i: Int) {
        guard i != tabIndex, state == .open else { return }
        let dir: CGFloat = tabIndex < 0 ? 0 : i > tabIndex ? 1 : -1
        if let old = tab {
            old.close()
            let l = old.layer
            ease(l, "opacity", to: Float(0), 0.1)
            ease(l, "transform.translation.x", to: -24 * dir, 0.14)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { l.removeFromSuperlayer() }
        }
        hot = nil; pressed = nil
        tabIndex = i
        Prefs.tab = i == 5 ? 0 : i
        for (n, (_, s)) in tabButtons.enumerated() { ease(s, "strokeColor", to: n == i ? Palette.primary : Palette.white(0.5), 0.2) }
        if let p = tabPill, i < tabButtons.count {
            spring(p, "position", to: NSValue(point: tabButtons[i].0.position), from: dir == 0 ? NSValue(point: tabButtons[i].0.position) : nil, stiffness: 420, damping: 30)
            if dir != 0 {                         // the pill stretches on its way, like a drop
                let a = CAKeyframeAnimation(keyPath: "bounds.size.width")
                a.values = [32, 44, 32]; a.keyTimes = [0, 0.4, 1]; a.duration = 0.3
                a.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
                p.add(a, forKey: "stretch")
            }
        }
        drawOn(tabButtons[i].1, delay: dir == 0 ? 0.08 : 0)
        let t = Tab.make(i, self)
        t.layer.frame = CGRect(x: 0, y: notch.height, width: openSize.width, height: Self.contentHeight)
        clip.insertSublayer(t.layer, at: 0)
        tab = t
        t.build()
        enter(t.parts, dx: dir * 22, dy: dir == 0 ? 10 : 0, delay: dir == 0 ? 0.03 : 0.01)
        if dir == 0 { spring(t.layer, "transform.scale", to: 1.0, from: 0.96, stiffness: 380, damping: 30) }
        setTicker(t.interval)
    }

    func setTicker(_ s: Double) {
        ticker?.invalidate(); ticker = nil
        guard s > 0 else { return }
        let t = Timer(timeInterval: s, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = s * 0.1
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        if state == .open { tab?.tick(); refreshChrome() } else { tickWings() }
    }

    // MARK: closed notch

    private enum Wing { case none, music, focus, stats, shelf }

    private func wantedWing() -> Wing {
        if Focus.shared.active { return .focus }
        if NowPlaying.shared.track.playing { return .music }
        if Prefs.liveStats { return .stats }
        return Shelf.shared.items.isEmpty ? .none : .shelf
    }

    func updateWings(force: Bool = false) {
        guard state == .closed else { return }
        let k = wantedWing()
        if k == wingKind, !force, wings?.opacity == 1 { updateWingValues(); return }
        let width: CGFloat = k == .none ? 0 : k == .focus || k == .stats ? 54 : 38
        let grew = width != wingWidth
        wings?.removeFromSuperlayer()
        wings = nil; wingLeft = nil; wingRight = nil
        wingKind = k; wingWidth = width
        if grew {
            // Grow the window first; shrinking waits until the shape has finished moving.
            if (window?.frame.width ?? 0) < closedWidth + 24 { layoutWindow() }
            else if settleWork == nil || settleWork!.isCancelled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in if self?.state == .closed { self?.layoutWindow() } }
            }
            setShape()
        }
        ticker?.invalidate(); ticker = nil
        guard k != .none else { return }
        let w = Layer()
        w.frame = clip.bounds
        let mid = openSize.width / 2, y = notch.height / 2
        let l = CGPoint(x: mid - notch.width / 2 - width / 2 + 4, y: y), r = CGPoint(x: mid + notch.width / 2 + width / 2 - 4, y: y)
        let left: CALayer, right: CALayer
        switch k {
        case .music:
            let a = roundRect(CGRect(x: l.x - 11, y: y - 11, width: 22, height: 22), 6, Palette.white(0.15))
            a.masksToBounds = true
            a.contentsGravity = .resizeAspectFill
            a.contents = NowPlaying.shared.art
            left = a
            right = Bars.make(center: r, color: NowPlaying.shared.tint)
        case .focus:
            let (track, arc) = makeRing(center: l, radius: 8, width: 2.6, color: Palette.orange)
            w.addSublayer(track)
            left = arc
            right = makeText("", size: 12, weight: .semibold, color: Palette.orange, frame: CGRect(x: r.x - 26, y: y - 8, width: 52, height: 16), align: .center, digits: true)
        case .stats:
            left = makeText("", size: 11, weight: .semibold, color: Palette.blue, frame: CGRect(x: l.x - 24, y: y - 7, width: 48, height: 15), align: .center, digits: true)
            right = makeText("", size: 11, weight: .semibold, color: Palette.purple, frame: CGRect(x: r.x - 24, y: y - 7, width: 48, height: 15), align: .center, digits: true)
        default:
            left = makeIcon(Icon.layers, size: 15, at: l, color: Palette.primary)
            right = makeText("", size: 12, weight: .semibold, frame: CGRect(x: r.x - 14, y: y - 8, width: 28, height: 16), align: .center, digits: true)
        }
        w.addSublayer(left); w.addSublayer(right)
        clip.addSublayer(w)
        wings = w; wingLeft = left; wingRight = right
        for (l, dx) in [(left, CGFloat(14)), (right, CGFloat(-14))] {
            ease(l, "opacity", to: Float(1), from: Float(0), 0.2, delay: 0.1)
            spring(l, "transform.translation.x", to: 0, from: dx, delay: 0.08, stiffness: 260, damping: 22)
        }
        updateWingValues()
        if k == .focus, Focus.shared.running { setTicker(1) }
        if k == .stats { setTicker(3) }
    }

    private func tickWings() {
        if wingKind == .stats || wingKind == .focus { updateWingValues() }
    }

    private func updateWingValues() {
        switch wingKind {
        case .music:
            wingLeft?.contents = NowPlaying.shared.art
            (wingRight as? Bars)?.tint(NowPlaying.shared.tint)
        case .focus:
            let f = Focus.shared
            (wingRight as? Text)?.text = f.text
            (wingLeft as? Shape)?.strokeEnd = f.remaining / f.total
            if f.running, ticker == nil { setTicker(1) }
            if !f.running { ticker?.invalidate(); ticker = nil }
        case .stats:
            let s = sampler.sample(full: false)
            (wingLeft as? Text)?.text = "\(Int((s.cpu * 100).rounded()))%"
            (wingRight as? Text)?.text = "\(Int((s.mem * 100).rounded()))%"
        case .shelf: (wingRight as? Text)?.text = "\(Shelf.shared.items.count)"
        case .none: break
        }
    }

    private func playingChanged(_ track: Bool, _ art: Bool) {
        if state == .open { tab?.reload() } else {
            updateWings()
            let p = NowPlaying.shared.track
            if track, p.playing, !Prefs.quietTracks { peek(p.artist.isEmpty ? p.title : "\(p.title) · \(p.artist)", icon: Icon.music, tint: NowPlaying.shared.tint, seconds: 2.6) }
        }
    }

    // MARK: peek

    /// A short line under the notch: new track, timer finished.
    func peek(_ s: String, icon: StaticString, tint: CGColor, seconds: Double) {
        guard state != .open, !hovering, !hinting || icon.utf8Start == Icon.shelf.utf8Start else { return }
        peekWork?.cancel()
        peekLayer?.removeFromSuperlayer()
        state = .peek
        layoutWindow()
        let w = max(closedWidth, 300), l = Layer()
        l.frame = CGRect(x: (openSize.width - w) / 2, y: notch.height, width: w, height: 28)
        l.addSublayer(makeIcon(icon, size: 13, at: CGPoint(x: 24, y: 12), color: tint))
        l.addSublayer(makeText(s, size: 12, weight: .medium, frame: CGRect(x: 40, y: 4, width: w - 58, height: 16)))
        clip.addSublayer(l)
        peekLayer = l
        setShape()
        enter(l.sublayers ?? [], dy: -8, delay: 0.08)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .peek else { return }
            self.endPeek()
            self.setShape()
            let settle = DispatchWorkItem { [weak self] in self?.settleWork = nil; if self?.state == .closed { self?.updateWings(); self?.layoutWindow() } }
            self.settleWork = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: settle)
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func endPeek() {
        peekWork?.cancel(); peekWork = nil
        if state == .peek { state = .closed }
        guard let l = peekLayer else { return }
        peekLayer = nil
        ease(l, "opacity", to: Float(0), 0.12)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { l.removeFromSuperlayer() }
    }

    // MARK: pointer

    private func stagePoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - bounds.width / 2, y: p.y) }

    private func inside(_ p: CGPoint) -> Bool {
        let q = stagePoint(p)
        switch state {
        case .open: return abs(q.x) <= openSize.width / 2 + 6 && q.y >= -4 && q.y <= openSize.height + 6
        case .peek: return abs(q.x) <= max(closedWidth, 300) / 2 && q.y >= -4 && q.y <= notch.height + 32
        case .closed: return abs(q.x) <= closedWidth / 2 && q.y >= -4 && q.y <= notch.height
        }
    }
    private var pointer: CGPoint {
        guard let w = window else { return .zero }
        return convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    }

    private var lastMove: (p: CGPoint, t: Double)?

    private func track(_ p: CGPoint, _ time: Double = 0) {
        if inside(p) {
            closeWork?.cancel(); closeWork = nil
            if state == .open { hover(p); return }
            // A pointer that has slowed down on the notch means it: open at once. One that is flying along the
            // menu bar gets a moment to leave again.
            var slow = false
            if let l = lastMove, time > l.t, time - l.t < 0.1 { slow = hypot(p.x - l.p.x, p.y - l.p.y) / CGFloat(time - l.t) < 900 }
            lastMove = time > 0 ? (p, time) : nil
            if slow { open(); return }
            guard openWork == nil else { return }
            hovering = true
            if state == .closed { setShape() }
            let w = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.openWork = nil
                if self.inside(self.pointer) { self.open() } else { self.unhover() }
            }
            openWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
        } else {
            lastMove = nil
            openWork?.cancel(); openWork = nil
            unhover()
            if state == .open { hover(nil); closeSoon(0.14) }
        }
    }

    private func unhover() {
        guard hovering else { return }
        hovering = false
        if state == .closed { setShape() }
    }

    private func closeSoon(_ s: Double) {
        guard closeWork == nil, !dragSession, pressed == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closeWork = nil
            if !self.inside(self.pointer) { self.close() }
        }
        closeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    override func mouseEntered(with e: NSEvent) { track(convert(e.locationInWindow, from: nil), e.timestamp) }
    override func mouseMoved(with e: NSEvent) { track(convert(e.locationInWindow, from: nil), e.timestamp) }
    override func mouseExited(with e: NSEvent) { track(pointer) }

    private func button(at p: CGPoint) -> Button? {
        guard state == .open else { return nil }
        // CALayer.hitTest gives up at the clip layer's shape mask, so walk the tree here.
        func find(_ l: CALayer, _ p: CGPoint) -> Button? {
            guard !l.isHidden, l.opacity > 0 else { return nil }
            let q = l.convert(p, from: l.superlayer), within = l.bounds.contains(q)
            if l.masksToBounds, !within { return nil }
            for s in (l.sublayers ?? []).reversed() { if let b = find(s, q) { return b } }
            return within ? l as? Button : nil
        }
        return find(stage, p)
    }

    private func hover(_ p: CGPoint?) {
        let b = p.flatMap(button(at:))
        guard b !== hot else { return }
        // A button nested in a hovered tile keeps the tile hovered.
        if let h = hot, !(b.map { $0.isInside(h) } ?? false) { h.setHover(false) }
        if let t = b?.parentButton, t !== hot { t.setHover(true) }
        if let h = hot?.parentButton, h !== b, h !== b?.parentButton { h.setHover(false) }
        hot = b
        b?.setHover(true)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if state != .open { open(); return }
        pressPoint = p
        pressed = button(at: p)
        guard let b = pressed else { return }
        if let d = b.drag { d(b.convert(p, from: layer), false) } else { b.setPressed(true) }
        if e.clickCount == 2 { (b as? Tile)?.openFile() }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let b = pressed else { return }
        let p = convert(e.locationInWindow, from: nil)
        if let d = b.drag { d(b.convert(p, from: layer), false); return }
        if let items = b.dragItems?(), !items.isEmpty, hypot(p.x - pressPoint.x, p.y - pressPoint.y) > 4 {
            b.setPressed(false); pressed = nil
            beginDrag(items, e)
        }
    }

    override func mouseUp(with e: NSEvent) {
        guard let b = pressed else { return }
        pressed = nil
        let p = convert(e.locationInWindow, from: nil)
        if let d = b.drag { d(b.convert(p, from: layer), true) } else {
            b.setPressed(false)
            if button(at: p) === b { b.action?() }
        }
        track(p)
    }

    override func scrollWheel(with e: NSEvent) {
        if state != .open { if e.scrollingDeltaY > 2 { open() }; return }
        let dx = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : 0
        if e.phase == .began { scrollX = 0; scrollLocked = false }
        if tab?.scroll(dx == 0 ? e.scrollingDeltaY : dx) == true { return }
        guard e.momentumPhase == [], !scrollLocked else { return }
        scrollX += dx
        if abs(scrollX) > 45 {
            scrollLocked = true
            let n = tabIndex + (scrollX < 0 ? 1 : -1)
            if n >= 0, n < Tab.count { select(n); haptic() }
        }
    }

    // MARK: dragging in

    /// A file drag that starts anywhere makes the notch reach down with a drop target, so nobody has to
    /// aim at the screen edge (where macOS opens Mission Control). Costs nothing until a mouse button drags.
    private var dragCount = NSPasteboard(name: .drag).changeCount
    private var dragCheck = 0.0, hinting = false
    private var monitor: Any?

    private func watchDrags() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] e in
            guard let self else { return }
            if e.type == .leftMouseUp { self.endHint(); return }
            guard !self.hinting, self.state == .closed, e.timestamp - self.dragCheck > 0.06 else { return }
            self.dragCheck = e.timestamp
            let pb = NSPasteboard(name: .drag)
            guard pb.changeCount != self.dragCount else { return }
            self.dragCount = pb.changeCount
            guard let t = pb.types, t.contains(.fileURL) || t.contains(where: { NSFilePromiseReceiver.readableDraggedTypes.contains($0.rawValue) }) else { return }
            self.hinting = true
            self.peek("Drop here to hold it", icon: Icon.shelf, tint: Palette.blue, seconds: 60)
        }
    }

    private func endHint() {
        guard hinting else { return }
        hinting = false
        if state == .peek { peekWork?.perform() }
    }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        guard (i.draggingSource as? NotchView) !== self else { return [] }
        closeWork?.cancel(); closeWork = nil
        dropping = true; hinting = false
        open(1)
        (tab as? ShelfTab)?.setDropping(true)
        haptic()
        return .copy
    }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { (i.draggingSource as? NotchView) === self ? [] : .copy }
    override func draggingExited(_ i: NSDraggingInfo?) {
        dropping = false
        (tab as? ShelfTab)?.setDropping(false)
        closeSoon(0.35)
    }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { Shelf.shared.take(i.draggingPasteboard) }
    override func concludeDragOperation(_ i: NSDraggingInfo?) {
        dropping = false
        (tab as? ShelfTab)?.setDropping(false)
        haptic()
        closeSoon(1.2)
    }

    // MARK: dragging out

    private var dragged: [Shelf.Item] = []

    private func beginDrag(_ items: [Shelf.Item], _ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let list = items.enumerated().map { n, i -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: Shelf.shared.writer(i))
            let o = CGFloat(min(n, 4)) * 5
            let img = Shelf.shared.thumb(i).map { NSImage(cgImage: $0, size: NSSize(width: 56, height: 56)) } ?? NSWorkspace.shared.icon(forFile: i.url.path)
            d.setDraggingFrame(NSRect(x: p.x - 28 + o, y: p.y - 28 + o, width: 56, height: 56), contents: img)
            return d
        }
        dragged = items
        dragSession = true
        let s = beginDraggingSession(with: list, event: e, source: self)
        s.animatesToStartingPositionsOnCancelOrFail = true
    }
    /// Copy by default so the original stays put; hold Command to move it.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .outsideApplication ? (NSEvent.modifierFlags.contains(.command) ? [.move, .copy, .generic] : .copy) : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }
    func draggingSession(_ s: NSDraggingSession, movedTo p: NSPoint) {
        // Get out of the way as soon as the file leaves the panel.
        if state == .open, !inside(pointer) { close() }
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        dragSession = false
        if operation.contains(.move) { dragged.forEach { Shelf.shared.remove($0.id) } }
        dragged = []
        if state == .open { closeSoon(0.3) }
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        guard state == .open, let root = layer, let w = window else {
            let e = Press(self) { [weak self] in self?.open() }
            e.setAccessibilityLabel("Islet"); e.setAccessibilityFrameInParentSpace(bounds)
            return [e]
        }
        var out: [Any] = []
        func walk(_ l: CALayer) {
            if let b = l as? Button, !b.label.isEmpty, !b.isHidden, b.opacity > 0 {
                let e = Press(self) { b.action?() }
                e.setAccessibilityLabel(b.label)
                e.setAccessibilityValue(b.isOn ? 1 : 0)
                let r = root.convert(b.bounds, from: b)
                e.setAccessibilityFrame(w.convertToScreen(convert(r, to: nil)))
                out.append(e)
            }
            l.sublayers?.forEach(walk)
        }
        walk(root)
        return out
    }

    private final class Press: NSAccessibilityElement {
        let run: () -> Void
        init(_ parent: NSView, _ run: @escaping () -> Void) {
            self.run = run
            super.init()
            setAccessibilityParent(parent); setAccessibilityRole(.button)
        }
        override func accessibilityPerformPress() -> Bool { run(); return true }
    }
}

extension Button {
    var parentButton: Button? {
        var l = superlayer
        while let c = l { if let b = c as? Button { return b }; l = c.superlayer }
        return nil
    }
    func isInside(_ o: Button) -> Bool { parentButton === o }
}

/// The equaliser. Animated by the window server; this process does no work while it runs.
final class Bars: Layer {
    static func make(center: CGPoint, color: CGColor, height: CGFloat = 14) -> Bars {
        let b = Bars()
        b.frame = CGRect(x: center.x - 9, y: center.y - height / 2, width: 18, height: height)
        for (i, v) in [0.45, 0.9, 0.6, 1.0].enumerated() {
            let l = Layer()
            l.bounds = CGRect(x: 0, y: 0, width: 3, height: height)
            l.position = CGPoint(x: 1.5 + CGFloat(i) * 5, y: height / 2)
            l.cornerRadius = 1.5
            l.backgroundColor = color
            b.addSublayer(l)
            b.set(l, i, v, true)
        }
        return b
    }
    private func set(_ l: CALayer, _ i: Int, _ v: Double, _ on: Bool) {
        l.setValue(0.25, forKeyPath: "transform.scale.y")
        guard on else { l.removeAllAnimations(); return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
        a.values = [0.25, v, 0.4, v * 0.75, 0.3, v * 0.9, 0.25]
        a.duration = [1.1, 0.9, 1.25, 1.0][i]
        a.repeatCount = .infinity
        a.calculationMode = .cubic
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
        l.add(a, forKey: "eq")
    }
    func playing(_ on: Bool) {
        for (i, l) in (sublayers ?? []).enumerated() where (l.animation(forKey: "eq") != nil) != on { set(l, i, [0.45, 0.9, 0.6, 1.0][i], on) }
    }
    func tint(_ c: CGColor) { sublayers?.forEach { $0.backgroundColor = c } }
}
