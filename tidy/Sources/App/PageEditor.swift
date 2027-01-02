import AppKit

/// Arranges, turns, crops, marks and signs the pages of a PDF. Files of other kinds are converted first, out of sight.
final class PageEditor: Editor {
    private let reader = PageReader()
    private var history = History<[PageEdit]>([])
    private var facts: [String: [PageReader.Info]] = [:]
    private let canvas: PageCanvas, strip = PageStrip(), side = NSScrollView()
    private let files: [String], isPDF: Bool
    private var making: HelperRun?, at = 0, ready = false
    private let tools = Segments(symbols: [("cursorarrow", "Select and move"), ("highlighter", "Highlight"), ("textformat", "Add text"), ("crop", "Crop")])
    private let signButton = SoftButton("signature", tip: "Sign"), turnButton = SoftButton("rotate.right", tip: "Rotate pages"), dropButton = SoftButton("trash", tip: "Delete pages"), addButton = SoftButton("plus", title: "Add Pages")
    private let smaller = SoftButton("minus", tip: "Smaller"), bigger = SoftButton("plus", tip: "Bigger"), again = SoftButton(title: "New Signature")
    private let cropOne = Sheet.plain("Crop Page") {}, cropAll = Sheet.plain("Crop All") {}
    private let replace = Sheet.plain("Replace Original") {}, inApp = SoftButton("arrow.up.forward.app")
    private var pad: SignPad?
    private let wait = Label("", Txt.body, { T.second })
    override var changed: Bool { ready && history.changed }
    override var canUndo: Bool { history.canUndo }
    override var canRedo: Bool { history.canRedo }

    init(_ files: [String], combine: Bool) {
        self.files = files
        isPDF = !combine && Paths.ext(files[0]) == "pdf"
        canvas = PageCanvas(reader)
        super.init(files[0], title: combine ? Format.count(files.count, "file") : Paths.name(files[0]))
        side.documentView = strip
        side.drawsBackground = false
        side.hasVerticalScroller = true
        side.scrollerStyle = .overlay
        side.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(strip, selector: #selector(PageStrip.scrolled), name: NSView.boundsDidChangeNotification, object: side.contentView)
        wait.centered = true
        for v in [side, canvas, tools, signButton, turnButton, dropButton, addButton, smaller, bigger, again, cropOne, cropAll, replace, inApp, wait] as [NSView] { card.addSubview(v) }
        save.title = "Save PDF"
        replace.isHidden = !isPDF
        let suite = combine ? nil : Conversions.suite(Paths.ext(files[0]))
        inApp.isHidden = suite.map { !Suites.has($0) } ?? true
        inApp.title = suite.map { "Edit in " + $0.rawValue.capitalized }
        wire(suite)
        strip.image = { [weak self] e, size, scale, wanted, done in
            guard let self, let i = self.info(e) else { return }
            self.reader.draw(e, i, fit: size, scale: scale, marks: true, wanted: wanted, done)
        }
        strip.shape = { [weak self] e in self?.info(e).map { PageSpace.size(e.crop ?? $0.box, $0.rotation + e.turn) } ?? CGSize(width: 3, height: 4) }
        refresh()
        if isPDF { read(files[0]) } else { prepare(combine) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func wire(_ suite: Suite?) {
        tools.onPick = { [weak self] i in self?.pick(.init(rawValue: i) ?? .point) }
        signButton.action = { [weak self] in self?.sign(fresh: false) }
        again.action = { [weak self] in self?.canvas.removePicked(); self?.sign(fresh: true) }
        turnButton.action = { [weak self] in self?.turnPages() }
        dropButton.action = { [weak self] in self?.remove() }
        addButton.action = { [weak self] in self?.addPages() }
        smaller.action = { [weak self] in self?.canvas.resizePicked(0.85) }
        bigger.action = { [weak self] in self?.canvas.resizePicked(1.18) }
        cropOne.action = { [weak self] in self?.crop(all: false) }
        cropAll.action = { [weak self] in self?.crop(all: true) }
        replace.action = { [weak self] in self?.finish(replacing: true) }
        inApp.action = { [weak self] in
            guard let self, let s = suite, let app = Suites.paths[s.rawValue] else { return }
            NSWorkspace.shared.open([URL(fileURLWithPath: self.path)], withApplicationAt: URL(fileURLWithPath: app), configuration: NSWorkspace.OpenConfiguration())
            self.dismiss()
        }
        canvas.onMarks = { [weak self] m in
            guard let self, self.pages.indices.contains(self.at) else { return }
            var p = self.pages
            p[self.at].marks = m
            self.set(p)
        }
        canvas.onPick = { [weak self] in self?.refresh() }
        strip.onPick = { [weak self] i in self?.go(i) }
        strip.onOrder = { [weak self] list in
            guard let self else { return }
            let id = self.pages[self.at].id
            self.at = list.firstIndex { $0.id == id } ?? 0
            self.set(list)
        }
    }

    private var pages: [PageEdit] { history.now }
    private func info(_ e: PageEdit) -> PageReader.Info? { facts[e.file].flatMap { $0.indices.contains(e.page) ? $0[e.page] : nil } }

    // MARK: Opening

    private func prepare(_ combine: Bool) {
        let suite = Conversions.suite(Paths.ext(path))
        wait.text = combine ? "Putting the pages together…" : suite.map { "Converting with \($0.rawValue.capitalized)…" } ?? "Making a PDF…"
        var j = ConvertJob(files, to: .pdf)
        j.combine = combine; j.folder = scratch; j.name = "Pages"; j.apps = Suites.paths
        let r = HelperRun(j)
        making = r
        r.start { [weak self] made, e in
            guard let self, self.isOpen else { return }
            self.making = nil
            if let p = made.first { self.read(p) } else { self.failed(e ?? "This file can't be converted.") }
        }
    }
    private func failed(_ why: String) { wait.text = why; Motion.fade(wait.layer, from: 0, to: 1, 0.2) }
    private func read(_ p: String) {
        reader.open(p) { [weak self] i, e in
            guard let self, self.isOpen else { return }
            if let e { self.failed(e); return }
            self.facts[p] = i
            self.history = History(i.indices.map { PageEdit(file: p, page: $0) })
            self.ready = true
            self.wait.text = ""
            self.refresh()
            self.canvas.show(self.pages.first, self.pages.first.flatMap(self.info), from: 1)
        }
    }
    override func closed() { making?.cancel(); strip.image = nil; super.closed() }

    // MARK: Changes

    private func set(_ p: [PageEdit]) { history.set(p); at = max(0, min(at, p.count - 1)); refresh() }
    private func refresh() {
        let e = pages.indices.contains(at) ? pages[at] : nil
        if ready { strip.show(pages, at: at); canvas.show(e, e.flatMap(info)) }
        let m = canvas.pickedMark, cropping = canvas.tool == .crop
        for b in [smaller, bigger] { b.isHidden = m == nil || m?.kind == .highlight || cropping }
        again.isHidden = m?.kind != .ink || cropping
        cropOne.isHidden = !cropping; cropAll.isHidden = !cropping || pages.count < 2
        tools.selected = canvas.tool.rawValue
        for b in [signButton, turnButton, addButton, save, replace] { b.enabled = ready }
        dropButton.enabled = ready && (m != nil || pages.count > strip.chosen.count)
        dropButton.toolTip = m == nil ? "Delete pages" : "Remove this"
        replace.enabled = ready && history.changed
        if ready { status.text = pages.count == 1 ? "1 page" : "Page \(at + 1) of \(pages.count)" }
        needsLayout = true
    }
    private func go(_ i: Int) {
        guard pages.indices.contains(i) else { return }
        let way = i == at ? 0 : i > at ? 1 : -1
        at = i
        canvas.show(pages[i], info(pages[i]), from: way)
        refresh()
    }
    private func pick(_ t: PageCanvas.Tool) { guard ready else { return }; canvas.tool = t; refresh() }
    private func turnPages() {
        guard ready else { return }
        canvas.endTyping()
        var p = pages
        for i in p.indices where strip.chosen.contains(p[i].id) || i == at { p[i].turn = PageSpace.clean(p[i].turn + 90) }
        set(p)
    }
    private func remove() {
        guard ready else { return }
        if canvas.picked != nil { canvas.removePicked(); return }
        let gone = strip.chosen.union([pages[at].id])
        guard gone.count < pages.count else { NSSound.beep(); return }
        let left = pages.filter { !gone.contains($0.id) }
        at = min(at, left.count - 1)
        strip.chosen = [left[at].id]
        set(left)
    }
    private func crop(all: Bool) {
        let r = canvas.cropper.crop
        var p = pages
        guard r.width < 0.995 || r.height < 0.995 else { pick(.point); return }
        for i in p.indices where all || i == at { if let f = info(p[i]) { p[i].crop = PageCanvas.part(r, of: p[i], f) } }
        canvas.tool = .point
        set(p)
    }
    private func addPages() {
        guard let w = window else { return }
        let o = NSOpenPanel()
        o.allowsMultipleSelection = true
        o.allowedContentTypes = [.pdf, .image]
        o.directoryURL = URL(fileURLWithPath: Paths.parent(path))
        o.prompt = "Add"
        o.beginSheetModal(for: w) { [weak self] r in
            guard r == .OK, let self, !o.urls.isEmpty else { return }
            self.add(o.urls.map(\.path))
        }
    }
    /// Adds files after the page shown.
    func add(_ list: [String]) {
        var j = ConvertJob(list, to: .pdf)
        j.combine = true; j.folder = scratch; j.name = "Added " + UUID().uuidString
        status.text = "Adding pages…"
        HelperRun(j).start { [weak self] made, e in
            guard let self, self.isOpen else { return }
            guard let p = made.first else { self.status.text = e ?? "These pages can't be added."; return }
            self.reader.open(p) { i, e in
                guard self.isOpen else { return }
                if let e { self.status.text = e; return }
                self.facts[p] = i
                var all = self.pages
                let new = i.indices.map { PageEdit(file: p, page: $0) }
                all.insert(contentsOf: new, at: self.at + 1)
                self.at += 1
                self.strip.chosen = [new[0].id]
                self.set(all)
            }
        }
    }

    private func sign(fresh: Bool) {
        guard ready else { return }
        pick(.point)
        let saved = Prefs.signature
        if !fresh && !saved.isEmpty { canvas.sign(saved); return }
        guard pad == nil else { return }
        let p = SignPad { [weak self] lines in
            guard let self else { return }
            self.pad = nil
            self.window?.makeFirstResponder(self)
            if let lines { Prefs.signature = lines; self.canvas.sign(lines) }
        }
        pad = p
        card.addSubview(p)
        p.refreshTheme()
        needsLayout = true
        layoutSubtreeIfNeeded()
        Motion.fade(p.layer, from: 0, to: 1, 0.14)
        Motion.scale(p.layer, from: 0.92)
    }

    override func stepBack() { canvas.endTyping(); history.undo(); at = min(at, max(0, pages.count - 1)); refresh() }
    override func stepForward() { canvas.endTyping(); history.redo(); at = min(at, max(0, pages.count - 1)); refresh() }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 51, 117: remove()
        case 125, 124, 121: strip.pick(at + 1, [])
        case 126, 123, 116: strip.pick(at - 1, [])
        case 53 where canvas.tool != .point || canvas.picked != nil: canvas.picked = nil; pick(.point)
        default: super.keyDown(with: e)
        }
    }

    override func submit() { finish(replacing: false) }
    private func finish(replacing: Bool) {
        guard ready, let pane else { return }
        canvas.endTyping()
        // The pages may come from files in this panel's own folder, so it stays until they are saved.
        var j = ConvertJob([path], to: .pdf)
        j.pages = pages
        let stem = files.count > 1 ? "Combined" : Paths.split(Paths.name(path), isDir: false).stem
        j.name = replacing ? FileJob.tempPrefix + UUID().uuidString : stem + (isPDF ? " edited" : "")
        keepScratch = true
        let s = scratch
        Ops.shared.convert(j, title: isPDF ? "Edit PDF" : "Convert", replacing: replacing ? path : nil) { [weak pane] made in
            pane?.showMade(made)
            try? FileManager.default.removeItem(atPath: s)
        }
        dismiss()
    }

    override func arrange(_ b: CGRect) {
        super.arrange(b)
        let y: CGFloat = 12, h: CGFloat = 26
        var x = b.width - 12
        func right(_ v: NSView, _ w: CGFloat, _ gap: CGFloat = 4) { guard !v.isHidden else { return }; x -= w; v.frame = CGRect(x: x, y: y, width: w, height: h); x -= gap }
        right(dropButton, 30); right(turnButton, 30); right(signButton, 30, 8); right(tools, 148, 12)
        right(cropAll, cropAll.fitting + 8); right(cropOne, cropOne.fitting + 8)
        right(bigger, 28, 0); right(smaller, 28); right(again, again.fitting + 4)
        right(inApp, inApp.fitting + 6)
        title.frame.size.width = max(40, min(title.frame.width, x - 30))
        replace.frame = CGRect(x: cancel.frame.minX - 8 - 128, y: cancel.frame.minY, width: 128, height: 30)
        status.frame.size.width = max(40, (replace.isHidden ? cancel : replace).frame.minX - 30)
        let w: CGFloat = 132
        side.frame = CGRect(x: body.minX, y: body.minY, width: w, height: body.height - 32)
        addButton.frame = CGRect(x: body.minX + 4, y: body.maxY - 26, width: w - 8, height: 26)
        canvas.frame = CGRect(x: body.minX + w + 8, y: body.minY, width: max(80, body.width - w - 8), height: body.height)
        wait.frame = CGRect(x: canvas.frame.minX + 20, y: canvas.frame.midY - 10, width: canvas.frame.width - 40, height: 20)
        strip.fit(side.contentSize)
        pad?.frame = CGRect(x: canvas.frame.midX - 220, y: canvas.frame.midY - 130, width: 440, height: 260)
    }
}

/// Small pages down the side. Drag them into another order. Only the ones in view exist.
final class PageStrip: Box {
    private static let tall: CGFloat = 146
    private var pages: [PageEdit] = [], at = 0
    private var cells: [UUID: PageCell] = [:]
    var chosen: Set<UUID> = []
    var image: ((PageEdit, CGSize, CGFloat, @escaping @Sendable () -> Bool, @escaping @MainActor (CGImage?) -> Void) -> Void)?
    var shape: ((PageEdit) -> CGSize)?
    var onPick: ((Int) -> Void)?
    var onOrder: (([PageEdit]) -> Void)?
    private var held: UUID?, grab = CGPoint.zero, order: [PageEdit] = [], lifted = false

    func show(_ p: [PageEdit], at i: Int) {
        let jump = i != at
        pages = p; at = i
        chosen = chosen.intersection(p.map(\.id))
        if p.indices.contains(i), !chosen.contains(p[i].id) { chosen = [p[i].id] }
        resize()
        tile(animated: true)
        if jump { scrollToVisible(rect(i).insetBy(dx: 0, dy: -10)) }
    }
    func fit(_ s: CGSize) { if frame.width != s.width || frame.height < s.height { resize() }; tile() }
    private func resize() { setFrameSize(CGSize(width: enclosingScrollView?.contentSize.width ?? 132, height: max(enclosingScrollView?.contentSize.height ?? 0, CGFloat(pages.count) * PageStrip.tall + 6))) }
    private func rect(_ i: Int) -> CGRect { CGRect(x: 0, y: CGFloat(i) * PageStrip.tall, width: bounds.width, height: PageStrip.tall) }
    @objc func scrolled() { tile() }

    private func tile(animated: Bool = false) {
        let list = held == nil ? pages : order, vis = visibleRect.insetBy(dx: 0, dy: -PageStrip.tall)
        var seen = Set<UUID>()
        for (i, e) in list.enumerated() {
            let r = rect(i)
            guard r.intersects(vis) || e.id == held else { continue }
            seen.insert(e.id)
            let c: PageCell
            if let old = cells[e.id] { c = old } else { c = PageCell(); cells[e.id] = c; addSubview(c); c.frame = r; if animated { Motion.fade(c.layer, from: 0, to: 1, 0.2) } }
            if e.id != held && c.frame != r {
                let d = CGPoint(x: 0, y: c.frame.minY - r.minY)
                c.frame = r
                if animated { Motion.slide(c.layer, from: d) }
            }
            c.set(number: i + 1, on: chosen.contains(e.id), size: shape?(e) ?? CGSize(width: 3, height: 4))
            if c.page != e {
                c.page = e
                let t = c.next()
                image?(e, PageCell.room, scale, { t.live }) { [weak c] img in if t.live { c?.picture = img } }
            }
        }
        for (id, c) in cells where !seen.contains(id) { c.forget(); c.removeFromSuperview(); cells[id] = nil }
    }

    func pick(_ i: Int, _ mods: NSEvent.ModifierFlags) {
        guard pages.indices.contains(i) else { return }
        if mods.contains(.command) { if chosen.contains(pages[i].id) && chosen.count > 1 { chosen.remove(pages[i].id) } else { chosen.insert(pages[i].id) } }
        else if mods.contains(.shift) { chosen = Set(pages[min(i, at)...max(i, at)].map(\.id)) }
        else { chosen = [pages[i].id] }
        let go = chosen.contains(pages[i].id) ? i : pages.firstIndex { chosen.contains($0.id) } ?? i
        onPick?(go)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), i = Int(p.y / PageStrip.tall)
        guard p.y >= 0, pages.indices.contains(i) else { return }
        pick(i, e.modifierFlags)
        window?.makeFirstResponder(enclosingScrollView?.superview?.superview)
        guard e.modifierFlags.intersection([.command, .shift]).isEmpty, pages.count > 1 else { return }
        held = pages[i].id; order = pages; lifted = false
        grab = CGPoint(x: p.x, y: p.y - rect(i).minY)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let id = held, let c = cells[id] else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard let now = order.firstIndex(where: { $0.id == id }) else { return }
        if !lifted {
            guard abs(p.y - rect(now).minY - grab.y) > 4 else { return }
            lifted = true
            c.layer?.zPosition = 10
            c.lift(true)
        }
        c.frame.origin.y = max(-20, min(bounds.height - PageStrip.tall + 20, p.y - grab.y))
        let to = max(0, min(order.count - 1, Int((c.frame.midY / PageStrip.tall).rounded(.down))))
        if to != now { order.insert(order.remove(at: now), at: to) }
        autoscroll(with: e)
        tile(animated: true)
    }
    override func mouseUp(with e: NSEvent) {
        guard let id = held, let c = cells[id] else { held = nil; return }
        let new = order, was = lifted
        held = nil; lifted = false
        guard was else { return }
        c.lift(false)
        pages = new
        tile(animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak c] in c?.layer?.zPosition = 0 }
        onOrder?(new)
    }
}

/// Lets a drawing that is no longer wanted be skipped.
final class Ticket: @unchecked Sendable {
    private let lock = NSLock()
    private var on = true
    var live: Bool { lock.lock(); defer { lock.unlock() }; return on }
    func cancel() { lock.lock(); on = false; lock.unlock() }
}

final class PageCell: Box {
    static let room = CGSize(width: 96, height: 112)
    var page: PageEdit?
    private let back = Quiet(), paper = Quiet(), number = TextLayer()
    private var ticket = Ticket(), count = 0, on = false, size = CGSize(width: 3, height: 4)
    var picture: CGImage? { didSet { paper.contents = picture } }
    init() {
        super.init()
        back.cornerRadius = 8; back.cornerCurve = .continuous
        paper.backgroundColor = CGColor(gray: 1, alpha: 1)
        paper.shadowOpacity = 0.2; paper.shadowRadius = 2.5; paper.shadowOffset = CGSize(width: 0, height: 1)
        for l in [back, paper, number] as [CALayer] { layer?.addSublayer(l) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    func next() -> Ticket { ticket.cancel(); ticket = Ticket(); return ticket }
    func forget() { ticket.cancel() }
    func set(number n: Int, on o: Bool, size s: CGSize) {
        guard n != count || o != on || s != size else { return }
        count = n; on = o; size = s
        setAccessibilityLabel("Page \(n)")
        needsLayout = true
    }
    func lift(_ up: Bool) { Motion.scale(layer, from: up ? 1 : 1.05, to: up ? 1.05 : 1); paper.shadowOpacity = up ? 0.35 : 0.2; paper.shadowRadius = up ? 8 : 2.5 }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        back.frame = CGRect(x: 6, y: 3, width: bounds.width - 12, height: bounds.height - 6)
        back.backgroundColor = on ? T.select : nil
        let f = min(PageCell.room.width / max(1, size.width), PageCell.room.height / max(1, size.height)), w = (size.width * f).rounded(), h = (size.height * f).rounded()
        paper.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: 9 + ((PageCell.room.height - h) / 2).rounded(), width: w, height: h)
        paper.shadowPath = CGPath(rect: paper.bounds, transform: nil)
        number.set("\(count)", Txt.tiny, on ? T.accentText : T.second, width: 60, scale: scale)
        number.place((bounds.width - number.bounds.width) / 2, 9 + PageCell.room.height + 4)
    }
}

/// A place to draw a signature with the mouse or trackpad.
final class SignPad: Box {
    private let title = Label("Sign here", Txt.bodyMedium), field = Box(radius: 10), ink = CAShapeLayer(), line = Quiet()
    private let clear = Sheet.plain("Clear") {}, use = Sheet.primary("Use") {}, no = Sheet.plain("Cancel") {}
    private var mark = PageMark(kind: .ink)
    private let done: ([[CGPoint]]?) -> Void
    init(_ done: @escaping ([[CGPoint]]?) -> Void) {
        self.done = done
        super.init(radius: 14)
        fill = { T.raised }
        shadow = NSShadow()
        layer?.shadowColor = CGColor(gray: 0, alpha: 1); layer?.shadowOpacity = 0.3; layer?.shadowRadius = 24; layer?.shadowOffset = CGSize(width: 0, height: 10)
        field.fill = { CGColor(gray: 1, alpha: 1) }
        ink.fillColor = nil; ink.lineWidth = 2.6; ink.lineCap = .round; ink.lineJoin = .round
        ink.strokeColor = CGColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1)
        ink.actions = ["path": NSNull()]
        line.backgroundColor = CGColor(gray: 0, alpha: 0.14)
        field.layer?.addSublayer(line); field.layer?.addSublayer(ink)
        for v in [title, field, clear, use, no] as [NSView] { addSubview(v) }
        use.enabled = false
        clear.action = { [weak self] in self?.set([]) }
        no.action = { [weak self] in self?.close(nil) }
        use.action = { [weak self] in self?.close(self?.result) }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func close(_ r: [[CGPoint]]?) { Motion.views(0.14, { self.animator().alphaValue = 0 }, done: { self.removeFromSuperview() }); done(r) }
    func set(_ s: [[CGPoint]]) { mark.strokes = s; ink.path = mark.inkPath; use.enabled = s.contains { $0.count > 2 } }
    /// Sized so that its width is 1.
    private var result: [[CGPoint]]? {
        let all = mark.strokes.joined(), x0 = all.map(\.x).min() ?? 0, x1 = all.map(\.x).max() ?? 1, y0 = all.map(\.y).min() ?? 0, w = max(20, x1 - x0)
        return mark.strokes.map { $0.map { CGPoint(x: ($0.x - x0) / w, y: ($0.y - y0) / w) } }
    }
    override func layout() {
        super.layout()
        title.frame = CGRect(x: 18, y: 14, width: 200, height: 18)
        field.frame = CGRect(x: 14, y: 40, width: bounds.width - 28, height: bounds.height - 40 - 54)
        line.frame = CGRect(x: 24, y: field.bounds.height * 0.74, width: field.bounds.width - 48, height: 1)
        let y = bounds.height - 42
        use.frame = CGRect(x: bounds.width - 14 - 80, y: y, width: 80, height: 30)
        no.frame = CGRect(x: use.frame.minX - 88, y: y, width: 80, height: 30)
        clear.frame = CGRect(x: 14, y: y, width: 70, height: 30)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h is SoftButton ? h : h == nil ? nil : self }
    private var drawing = false
    override func mouseDown(with e: NSEvent) {
        let p = field.convert(e.locationInWindow, from: nil)
        drawing = field.bounds.contains(p)
        if drawing { set(mark.strokes + [[p]]) }
    }
    override func mouseDragged(with e: NSEvent) {
        guard drawing, !mark.strokes.isEmpty else { return }
        let p = field.convert(e.locationInWindow, from: nil)
        mark.strokes[mark.strokes.count - 1].append(CGPoint(x: max(0, min(field.bounds.width, p.x)), y: max(0, min(field.bounds.height, p.y))))
        ink.path = mark.inkPath
    }
    override func mouseUp(with e: NSEvent) { drawing = false; set(mark.strokes) }
}
