import AppKit

// PDFKit costs memory in every app that links it, so it loads when a PDF is first edited, as Quick Look does.
// These protocols name the few parts used here.
@objc private protocol PDFDoc {
    var pageCount: Int { get }
    var isLocked: Bool { get }
    @objc(pageAtIndex:) func page(at i: Int) -> AnyObject?
    @objc(selectionFromPage:atPoint:toPage:atPoint:) func selection(_ a: AnyObject, _ p: CGPoint, _ b: AnyObject, _ q: CGPoint) -> AnyObject?
}
@objc private protocol PDFSheet {
    var rotation: Int { get }
    @objc(boundsForBox:) func bounds(_ box: Int) -> CGRect
    @objc(drawWithBox:toContext:) func draw(_ box: Int, _ c: CGContext)
}
@objc private protocol PDFPart {
    func selectionsByLine() -> [AnyObject]
    @objc(boundsForPage:) func bounds(_ page: AnyObject) -> CGRect
}

/// Reads and draws pages on a queue of its own. Nothing here changes a file.
final class PageReader: @unchecked Sendable {
    struct Info { var box: CGRect, rotation: Int }
    private let queue = DispatchQueue(label: "tidy.pages", qos: .userInitiated)
    private var docs: [String: AnyObject] = [:]
    private static let cropBox = 1

    private static func load(_ path: String) -> AnyObject? {
        _ = Bundle(path: "/System/Library/Frameworks/PDFKit.framework")?.load()
        guard let c: AnyClass = NSClassFromString("PDFDocument"), let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else { return nil }
        // alloc and init by hand, because the class is only known by name.
        typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias Init = @convention(c) (UnsafeMutableRawPointer, Selector, NSURL) -> UnsafeMutableRawPointer?
        guard let raw = unsafeBitCast(send, to: Alloc.self)(c, NSSelectorFromString("alloc")),
              let made = unsafeBitCast(send, to: Init.self)(raw, NSSelectorFromString("initWithURL:"), URL(fileURLWithPath: path) as NSURL) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(made).takeRetainedValue()
    }
    private func doc(_ path: String) -> PDFDoc? { docs[path].map { unsafeBitCast($0, to: PDFDoc.self) } }
    private func sheet(_ path: String, _ n: Int) -> (AnyObject, PDFSheet)? {
        guard let d = doc(path), n < d.pageCount, let p = d.page(at: n) else { return nil }
        return (p, unsafeBitCast(p, to: PDFSheet.self))
    }

    /// Answers with the size of every page, or says what is wrong.
    func open(_ path: String, _ done: @escaping @MainActor ([Info], String?) -> Void) {
        queue.async {
            var info: [Info] = [], problem: String?
            if let d = PageReader.load(path) {
                self.docs[path] = d
                let doc = unsafeBitCast(d, to: PDFDoc.self)
                if doc.isLocked { problem = "\(Paths.name(path)) is locked with a password." } else {
                    for n in 0..<doc.pageCount { if let p = self.sheet(path, n)?.1 { info.append(Info(box: p.bounds(PageReader.cropBox), rotation: p.rotation)) } }
                    if info.isEmpty { problem = "\(Paths.name(path)) has no pages." }
                }
            } else { problem = "\(Paths.name(path)) can't be read as a PDF." }
            let i = info, e = problem
            DispatchQueue.main.async { done(i, e) }
        }
    }

    /// Draws a page with its changes. `marks` are left out where they are shown as layers that can be moved.
    func draw(_ e: PageEdit, _ i: Info, fit: CGSize, scale: CGFloat, marks: Bool, wanted: @escaping @Sendable () -> Bool = { true }, _ done: @escaping @MainActor (CGImage?) -> Void) {
        queue.async {
            guard wanted() else { return }
            let img = autoreleasepool { self.image(e, i, fit, scale, marks) }
            DispatchQueue.main.async { done(img) }
        }
    }
    private func image(_ e: PageEdit, _ i: Info, _ fit: CGSize, _ scale: CGFloat, _ marks: Bool) -> CGImage? {
        guard let p = sheet(e.file, e.page)?.1 else { return nil }
        let box = e.crop ?? i.box, turn = i.rotation + e.turn, size = PageSpace.size(box, turn)
        let s = min(fit.width / size.width, fit.height / size.height) * scale
        let w = max(1, Int((size.width * s).rounded())), h = max(1, Int((size.height * s).rounded()))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.scaleBy(x: s, y: s)
        c.saveGState()
        // PDFKit turns the page by itself. Undo that, then apply the turn and crop wanted here.
        c.concatenate(PageSpace.shown(i.box, i.rotation).inverted().concatenating(PageSpace.shown(box, turn)))
        p.draw(PageReader.cropBox, c)
        c.restoreGState()
        if marks && !e.marks.isEmpty {
            c.concatenate(PageSpace.shown(box, turn))
            e.marks.forEach { $0.draw(c) }
        }
        return c.makeImage()
    }

    /// The lines of text between two points, in page space.
    func lines(_ e: PageEdit, _ a: CGPoint, _ b: CGPoint, _ done: @escaping @MainActor ([CGRect]) -> Void) {
        queue.async {
            var out: [CGRect] = []
            if let (p, _) = self.sheet(e.file, e.page), let s = self.doc(e.file)?.selection(p, a, p, b) {
                out = unsafeBitCast(s, to: PDFPart.self).selectionsByLine().map { unsafeBitCast($0, to: PDFPart.self).bounds(p) }.filter { $0.width > 0.5 && $0.height > 0.5 }
            }
            let r = out
            DispatchQueue.main.async { done(r) }
        }
    }
}

/// The large page. Marks are layers of their own, so dragging one only moves a layer.
final class PageCanvas: Box, NSTextFieldDelegate {
    enum Tool: Int { case point, highlight, text, crop }
    var tool = Tool.point { didSet { if tool != oldValue { endTyping(); picked = nil; cropper.isHidden = tool != .crop; cropper.crop = CGRect(x: 0, y: 0, width: 1, height: 1); window?.invalidateCursorRects(for: self); needsLayout = true } } }
    private let reader: PageReader
    private(set) var page: PageEdit?
    private var info: PageReader.Info?
    private let paper = Quiet(), marks = Quiet(), ring = CAShapeLayer(), live = CAShapeLayer()
    let cropper = CropView()
    private var layers: [UUID: CALayer] = [:]
    private var token = 0, drawn: (PageEdit, CGSize)?
    private var toPage = CGAffineTransform.identity, toView = CGAffineTransform.identity, zoom: CGFloat = 1, frameOfPage = CGRect.zero
    var picked: UUID? { didSet { if picked != oldValue { outline(); onPick?() } } }
    /// New marks for the page shown.
    var onMarks: (([PageMark]) -> Void)?
    var onPick: (() -> Void)?
    private var down = CGPoint.zero, moving: PageMark?, moved = false
    private var typing: NSTextField?, typed: PageMark?

    init(_ r: PageReader) {
        reader = r
        super.init(radius: 10)
        fill = { T.dark ? CGColor(gray: 0.1, alpha: 1) : CGColor(gray: 0.91, alpha: 1) }
        paper.backgroundColor = CGColor(gray: 1, alpha: 1)
        paper.shadowOpacity = 0.18; paper.shadowRadius = 8; paper.shadowOffset = CGSize(width: 0, height: 3)
        marks.masksToBounds = true
        ring.fillColor = nil; ring.lineWidth = 1.5; ring.lineDashPattern = [4, 3]
        live.fillColor = PageMark.yellow.copy(alpha: 0.4)
        for l in [ring, live] { l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()] }
        for l in [paper, marks, live, ring] { layer?.addSublayer(l) }
        cropper.isHidden = true
        addSubview(cropper)
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityLabel("Page")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { super.applyTheme(); ring.strokeColor = T.accent.cgColor }

    /// `from` is where the new page comes in: 1 from below, -1 from above, 0 for a change on the same page.
    func show(_ e: PageEdit?, _ i: PageReader.Info?, from: Int = 0) {
        if e?.id != page?.id { endTyping(); picked = nil }
        page = e; info = i
        if let p = picked, e?.marks.contains(where: { $0.id == p }) != true { picked = nil }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if from != 0 {
            for l in [paper, marks] { Motion.slide(l, from: CGPoint(x: 0, y: CGFloat(from) * 26)); Motion.fade(l, from: 0.3, to: 1, 0.16) }
        }
    }

    override func layout() {
        super.layout()
        guard let e = page, let i = info else { paper.isHidden = true; marks.sublayers = nil; layers = [:]; return }
        paper.isHidden = false
        let box = e.crop ?? i.box, turn = i.rotation + e.turn, size = PageSpace.size(box, turn), room = bounds.insetBy(dx: 24, dy: 20)
        guard room.width > 10, room.height > 10, size.width > 0, size.height > 0 else { return }
        zoom = min(room.width / size.width, room.height / size.height)
        let w = (size.width * zoom).rounded(), h = (size.height * zoom).rounded()
        frameOfPage = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
        paper.frame = frameOfPage; marks.frame = frameOfPage; ring.frame = bounds; live.frame = bounds
        paper.shadowPath = CGPath(rect: paper.bounds, transform: nil)
        toView = PageSpace.shown(box, turn).concatenating(CGAffineTransform(a: zoom, b: 0, c: 0, d: -zoom, tx: frameOfPage.minX, ty: frameOfPage.maxY))
        toPage = toView.inverted()
        cropper.frame = frameOfPage.insetBy(dx: -CropView.edge, dy: -CropView.edge)
        // The picture of the page changes only when the page itself does, not when something on it moves.
        var bare = e; bare.marks = []
        if drawn?.0 != bare || drawn?.1 != frameOfPage.size {
            let same = drawn?.0.id == e.id && drawn?.0.turn == e.turn && drawn?.0.crop == e.crop
            drawn = (bare, frameOfPage.size)
            if !same { paper.contents = nil }
            token += 1
            let t = token
            reader.draw(bare, i, fit: frameOfPage.size, scale: scale, marks: false) { [weak self] img in
                guard let self, self.token == t else { return }
                self.paper.contents = img
                self.place() // Highlights show the page through them.
            }
        }
        place()
    }
    private func place() {
        let list = page?.marks ?? []
        for (id, l) in layers where !list.contains(where: { $0.id == id }) || id == typed?.id { l.removeFromSuperlayer(); layers[id] = nil }
        for m in list where m.id != typed?.id { put(m) }
        outline()
    }
    private func put(_ m: PageMark) {
        // From page space to the layer that covers the page.
        var t = toView.concatenating(CGAffineTransform(translationX: -frameOfPage.minX, y: -frameOfPage.minY))
        let l: CALayer
        switch m.kind {
        case .text:
            let r = m.bounds.applying(t).integral
            l = layers[m.id] ?? Quiet()
            let c = CGContext(data: nil, width: max(1, Int(r.width * scale)), height: max(1, Int(r.height * scale)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.scaleBy(x: scale, y: scale)
            c?.translateBy(x: 0, y: r.height); c?.scaleBy(x: 1, y: -1)
            c?.translateBy(x: -r.minX, y: -r.minY)
            c?.concatenate(t)
            if let c { m.draw(c) }
            l.contents = c?.makeImage()
            l.frame = r
        case .highlight:
            // Like a marker pen, and like the saved file, the words under it stay dark. So the layer holds
            // the piece of the page it covers, multiplied with the colour.
            let r = m.bounds.applying(t).integral.intersection(marks.bounds)
            l = layers[m.id] ?? Quiet()
            guard !r.isEmpty, let c = CGContext(data: nil, width: max(1, Int(r.width * scale)), height: max(1, Int(r.height * scale)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { l.contents = nil; break }
            c.scaleBy(x: scale, y: scale)
            let up = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -r.minX, ty: r.maxY)
            c.clip(to: m.rects.map { $0.applying(t).applying(up) })
            if let img = paper.contents, CFGetTypeID(img as CFTypeRef) == CGImage.typeID {
                c.draw(img as! CGImage, in: marks.bounds.applying(up))
            }
            c.concatenate(t.concatenating(up))
            m.draw(c)
            l.contents = c.makeImage()
            l.frame = r
        case .ink:
            let s = layers[m.id] as? CAShapeLayer ?? CAShapeLayer()
            s.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "lineWidth": NSNull()]
            s.frame = marks.bounds
            s.path = m.inkPath.copy(using: &t)
            s.fillColor = nil; s.strokeColor = CGColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1)
            s.lineWidth = m.width * zoom; s.lineCap = .round; s.lineJoin = .round
            l = s
        }
        if l.superlayer == nil { marks.addSublayer(l); layers[m.id] = l }
    }
    private func outline() {
        guard let m = (moving ?? page?.marks.first { $0.id == picked }), m.id != typed?.id, picked != nil else { ring.path = nil; return }
        ring.path = CGPath(roundedRect: m.bounds.applying(toView).insetBy(dx: -5, dy: -5), cornerWidth: 5, cornerHeight: 5, transform: nil)
    }

    // MARK: Changes

    private func change(_ m: PageMark) {
        guard var list = page?.marks else { return }
        if let i = list.firstIndex(where: { $0.id == m.id }) { list[i] = m } else { list.append(m) }
        onMarks?(list)
    }
    var pickedMark: PageMark? { page?.marks.first { $0.id == picked } }
    func removePicked() { if let p = picked, let list = page?.marks { picked = nil; onMarks?(list.filter { $0.id != p }) } }
    func resizePicked(_ f: CGFloat) {
        guard var m = pickedMark else { return }
        let b = m.bounds
        if m.kind == .text { m.size = max(6, min(96, (m.size * f).rounded())) } else if m.kind == .ink {
            guard b.width * f > 12, b.width * f < 1200 else { return }
            m.strokes = m.strokes.map { $0.map { CGPoint(x: b.midX + ($0.x - b.midX) * f, y: b.midY + ($0.y - b.midY) * f) } }
            m.width = max(0.5, m.width * f)
        }
        change(m)
    }
    /// Places a signature in the middle of what is shown, ready to be dragged.
    func sign(_ lines: [[CGPoint]]) {
        let all = lines.joined(), w = frameOfPage.width * 0.3
        guard page != nil, let high = all.map(\.y).max() else { return }
        let at = CGPoint(x: frameOfPage.midX - w / 2, y: frameOfPage.midY - high * w / 2)
        var m = PageMark(kind: .ink)
        m.strokes = lines.map { $0.map { CGPoint(x: at.x + $0.x * w, y: at.y + $0.y * w).applying(toPage) } }
        m.width = 2 / zoom
        change(m)
        picked = m.id
        if let l = layers[m.id] { Motion.fade(l, from: 0, to: 1, 0.2) }
    }
    /// What the crop rectangle covers, from 0 to 1, turned into page space for any page.
    static func part(_ r: CGRect, of e: PageEdit, _ i: PageReader.Info) -> CGRect {
        let box = e.crop ?? i.box, turn = i.rotation + e.turn, s = PageSpace.size(box, turn)
        return CGRect(x: r.minX * s.width, y: (1 - r.maxY) * s.height, width: r.width * s.width, height: r.height * s.height).applying(PageSpace.shown(box, turn).inverted())
    }

    // MARK: Typing on the page

    private func type(_ m: PageMark) {
        endTyping()
        typed = m
        let f = NSTextField(string: m.text), p = m.at.applying(toView), s = m.size * zoom
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.font = NSFont(name: "Helvetica", size: s)
        f.textColor = .black
        f.appearance = NSAppearance(named: .aqua)
        f.placeholderString = "Type here"
        f.delegate = self
        f.cell?.isScrollable = true
        f.frame = CGRect(x: p.x - 2, y: p.y - 1, width: max(120, frameOfPage.maxX - p.x), height: ceil(s * 1.35))
        addSubview(f)
        typing = f
        place()
        window?.makeFirstResponder(f)
    }
    func endTyping() {
        guard let f = typing, var m = typed else { return }
        typing = nil; typed = nil
        m.text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = page?.marks.contains { $0.id == m.id } == true
        f.removeFromSuperview()
        if m.text.isEmpty { if old, let l = page?.marks { onMarks?(l.filter { $0.id != m.id }) } } else { change(m); picked = m.id }
        place()
    }
    func controlTextDidEndEditing(_ n: Notification) {
        let typedOn = typing != nil
        endTyping()
        if typedOn, let s = superview?.superview { window?.makeFirstResponder(s) }
    }

    // MARK: Mouse

    override func resetCursorRects() {
        switch tool {
        case .highlight, .text: addCursorRect(frameOfPage, cursor: .iBeam)
        default: break
        }
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {
        if typing != nil { endTyping() }
        window?.makeFirstResponder(superview?.superview)
        down = convert(e.locationInWindow, from: nil)
        moved = false
        guard let page, let i = info else { return }
        switch tool {
        case .point:
            let hit = page.marks.last { $0.bounds.applying(toView).insetBy(dx: -5, dy: -5).contains(down) }
            picked = hit?.id
            if e.clickCount == 2, let hit, hit.kind == .text { type(hit) } else { moving = hit }
        case .text:
            if let hit = page.marks.last(where: { $0.kind == .text && $0.bounds.applying(toView).insetBy(dx: -4, dy: -4).contains(down) }) { type(hit); return }
            guard frameOfPage.contains(down) else { return }
            var m = PageMark(kind: .text)
            m.angle = PageSpace.clean(i.rotation + page.turn)
            m.at = CGPoint(x: down.x, y: down.y - m.size * zoom * 0.65).applying(toPage)
            type(m)
        default: break
        }
    }
    private func span(_ p: CGPoint) -> CGRect { CGRect(x: min(p.x, down.x), y: min(p.y, down.y), width: abs(p.x - down.x), height: abs(p.y - down.y)).intersection(frameOfPage) }
    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if abs(p.x - down.x) + abs(p.y - down.y) > 2 { moved = true }
        guard moved, let page else { return }
        if tool == .point, var m = moving, let start = page.marks.first(where: { $0.id == m.id }) {
            let a = down.applying(toPage), b = p.applying(toPage)
            m = start
            m.move(CGPoint(x: b.x - a.x, y: b.y - a.y))
            moving = m
            put(m); outline()
        } else if tool == .highlight {
            token2 += 1
            let t = token2
            reader.lines(page, down.applying(toPage), p.applying(toPage)) { [weak self] r in
                guard let self, self.token2 == t else { return }
                let path = CGMutablePath()
                r.forEach { path.addRect($0, transform: self.toView) }
                if r.isEmpty { path.addRect(self.span(p)) }
                self.live.path = path
            }
        }
    }
    private var token2 = 0
    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        defer { moving = nil }
        guard moved, let page else { return }
        if tool == .point, let m = moving { change(m) } else if tool == .highlight {
            token2 += 1
            let area = span(p).applying(toPage), id = page.id
            reader.lines(page, down.applying(toPage), p.applying(toPage)) { [weak self] r in
                guard let self, self.page?.id == id else { return }
                self.live.path = nil
                // A scan has no text to follow, so the dragged area itself is marked.
                let rects = r.isEmpty ? (area.width > 3 && area.height > 3 ? [area] : []) : r
                guard !rects.isEmpty else { return }
                var m = PageMark(kind: .highlight)
                m.rects = rects
                self.change(m)
            }
        }
    }
}
