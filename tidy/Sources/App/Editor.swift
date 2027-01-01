import AppKit

/// Earlier and later versions of whatever is being edited.
struct History<Value: Equatable> {
    private(set) var now: Value
    private var past: [Value] = [], future: [Value] = []
    private let first: Value
    init(_ v: Value) { now = v; first = v }
    var changed: Bool { now != first }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    mutating func set(_ v: Value) {
        guard v != now else { return }
        past.append(now)
        if past.count > 200 { past.removeFirst() }
        future = []
        now = v
    }
    mutating func undo() { if let v = past.popLast() { future.append(now); now = v } }
    mutating func redo() { if let v = future.popLast() { past.append(now); now = v } }
}

/// The large panel behind "Convert and Edit". It grows out of the file, and nothing is written until Save.
class Editor: Sheet, NSMenuItemValidation {
    weak var pane: PaneView?
    /// The file's icon, in window coordinates.
    var from: CGRect?
    let path: String
    let title: Label, status = Label("", Txt.small, { T.second })
    let save = Sheet.primary("Save") {}, cancel = Sheet.plain("Cancel") {}, keep = Sheet.plain("Keep Editing") {}
    /// Files made along the way. Removed when the panel closes.
    let scratch = NSTemporaryDirectory() + "tidy-edit-" + UUID().uuidString
    private var asking = false
    private(set) var isOpen = true
    override var cardWidth: CGFloat { 1080 }
    override var cardHeight: CGFloat { 860 }
    /// Everything between the title and the buttons.
    private(set) var body = CGRect.zero

    init(_ path: String, title t: String) {
        self.path = path
        title = Label(t, Txt.title)
        super.init()
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        for v in [title, status, save, cancel, keep] as [NSView] { card.addSubview(v) }
        keep.isHidden = true
        save.action = { [weak self] in self?.submit() }
        cancel.action = { [weak self] in self?.leave() }
        keep.action = { [weak self] in self?.ask(false) }
        onClose = { [weak self] in self?.closed() }
    }
    required init?(coder: NSCoder) { fatalError() }

    // What each editor fills in.
    var changed: Bool { false }
    var canUndo: Bool { false }
    var canRedo: Bool { false }
    func stepBack() {}
    func stepForward() {}
    /// Set when Save still needs the files in `scratch`. Whoever saves removes them.
    var keepScratch = false
    func closed() {
        isOpen = false
        defer { Memory.release() }
        if keepScratch { return }
        let s = scratch
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(atPath: s) }
    }

    func leave() { if changed && !asking { ask(true) } else { dismiss() } }
    private var said = ""
    private func ask(_ on: Bool) {
        asking = on
        if on { said = status.text }
        status.text = on ? "Your changes aren't saved." : said
        save.isHidden = on; keep.isHidden = !on
        cancel.title = on ? "Discard" : "Cancel"
        needsLayout = true
    }
    // Starts below the tabs, so the window's own buttons stay clear of it.
    override var margin: CGSize { CGSize(width: 32, height: Metric.topBar + 16) }
    override func place(_ size: CGSize) -> CGPoint { CGPoint(x: (bounds.width - size.width) / 2, y: max(Metric.topBar, (bounds.height - size.height) / 2)) }
    override func appear() {
        Motion.fade(layer, from: 0, to: 1, 0.16)
        let c = from.map { card.convert($0, from: nil) }.map { CGPoint(x: $0.midX, y: $0.midY) }
        Motion.scale(card.layer, from: 0.72, stiffness: 380, damping: 33, center: c)
        window?.makeFirstResponder(firstField ?? self)
    }
    override func arrange(_ b: CGRect) {
        title.frame = CGRect(x: 20, y: 15, width: max(80, min(title.fitting, b.width * 0.34)), height: 20)
        let y = b.height - 44
        save.frame = CGRect(x: b.width - 16 - 96, y: y, width: 96, height: 30)
        keep.frame = CGRect(x: b.width - 16 - 110, y: y, width: 110, height: 30)
        cancel.frame = CGRect(x: (save.isHidden ? keep : save).frame.minX - 8 - 84, y: y, width: 84, height: 30)
        status.frame = CGRect(x: 20, y: y + 6, width: max(40, cancel.frame.minX - 130), height: 18)
        body = CGRect(x: 12, y: 50, width: b.width - 24, height: max(60, b.height - 50 - 56))
    }
    override func mouseDown(with e: NSEvent) { if !card.frame.contains(convert(e.locationInWindow, from: nil)) { leave() } }
    override func cancelOperation(_ s: Any?) { leave() }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { leave() } else if e.keyCode == 36 || e.keyCode == 76 { submit() }
    }

    // ⌘Z and ⌘W belong to the panel while it is open.
    @objc func undoFile(_ s: Any?) { stepBack() }
    @objc func redoFile(_ s: Any?) { stepForward() }
    @objc func closeCurrentTab(_ s: Any?) { leave() }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(undoFile(_:)): i.title = "Undo"; return canUndo
        case #selector(redoFile(_:)): i.title = "Redo"; return canRedo
        default: return true
        }
    }
}

/// A rectangle with handles over a picture or page. Values run from 0 to 1, from the top left.
final class CropView: Box {
    static let edge: CGFloat = 12
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1) { didSet { needsLayout = true } }
    /// Width divided by height on screen, or free.
    var ratio: CGFloat? { didSet { if let r = ratio { fit(r) } } }
    /// Called while dragging, and once more with `true` when the drag ends.
    var onChange: ((CGRect, Bool) -> Void)?
    private let shade = CAShapeLayer(), line = CAShapeLayer(), grips = CAShapeLayer()
    private var grab: (x: Int, y: Int)?, start = CGPoint.zero, was = CGRect.zero

    init() {
        super.init()
        shade.fillRule = .evenOdd
        shade.fillColor = CGColor(gray: 0, alpha: 0.5)
        line.fillColor = nil; line.strokeColor = CGColor(gray: 1, alpha: 0.9); line.lineWidth = 1
        grips.fillColor = nil; grips.strokeColor = CGColor(gray: 1, alpha: 1); grips.lineWidth = 3; grips.lineCap = .round
        grips.shadowOpacity = 0.4; grips.shadowRadius = 2; grips.shadowOffset = .zero
        for l in [shade, line, grips] { l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]; layer?.addSublayer(l) }
        setAccessibilityElement(true)
        setAccessibilityLabel("Crop")
    }
    required init?(coder: NSCoder) { fatalError() }
    private var inner: CGRect { bounds.insetBy(dx: CropView.edge, dy: CropView.edge) }
    private var shown: CGRect {
        let i = inner
        return CGRect(x: i.minX + crop.minX * i.width, y: i.minY + crop.minY * i.height, width: crop.width * i.width, height: crop.height * i.height)
    }
    private func fit(_ r: CGFloat) {
        let i = inner
        guard i.width > 0, i.height > 0 else { return }
        let s = CGRect(x: 0, y: 0, width: i.width, height: i.height)
        let w = min(s.width, s.height * r), h = w / r
        crop = CGRect(x: (s.width - w) / 2 / i.width, y: (s.height - h) / 2 / i.height, width: w / i.width, height: h / i.height)
        onChange?(crop, true)
    }
    override func layout() {
        super.layout()
        let r = shown
        let p = CGMutablePath(); p.addRect(inner); p.addRect(r); shade.path = p
        let l = CGMutablePath(); l.addRect(r)
        let thirds: [CGFloat] = [1.0 / 3, 2.0 / 3]
        for k in thirds {
            l.move(to: CGPoint(x: r.minX + r.width * k, y: r.minY)); l.addLine(to: CGPoint(x: r.minX + r.width * k, y: r.maxY))
            l.move(to: CGPoint(x: r.minX, y: r.minY + r.height * k)); l.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * k))
        }
        line.path = l
        let g = CGMutablePath(), n = min(18, r.width / 3, r.height / 3)
        let across: [(CGFloat, CGFloat)] = [(r.minX, n), (r.maxX, -n)], along: [(CGFloat, CGFloat)] = [(r.minY, n), (r.maxY, -n)]
        for (x, dx) in across { for (y, dy) in along {
            g.move(to: CGPoint(x: x + dx, y: y)); g.addLine(to: CGPoint(x: x, y: y)); g.addLine(to: CGPoint(x: x, y: y + dy))
        } }
        grips.path = g
        for s in [shade, line, grips] { s.frame = bounds }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), r = shown, near: CGFloat = 14
        start = p; was = r
        let x = abs(p.x - r.minX) < near ? -1 : abs(p.x - r.maxX) < near ? 1 : 0, y = abs(p.y - r.minY) < near ? -1 : abs(p.y - r.maxY) < near ? 1 : 0
        grab = r.insetBy(dx: -near, dy: -near).contains(p) ? (x, y) : nil
    }
    override func mouseDragged(with e: NSEvent) {
        guard let g = grab else { return }
        let p = convert(e.locationInWindow, from: nil)
        set(CropView.drag(was, g, CGPoint(x: p.x - start.x, y: p.y - start.y), in: inner, ratio: ratio), false)
    }
    override func mouseUp(with e: NSEvent) { if grab != nil { grab = nil; onChange?(crop, true) } }
    private func set(_ r: CGRect, _ end: Bool) {
        let i = inner
        crop = CGRect(x: (r.minX - i.minX) / i.width, y: (r.minY - i.minY) / i.height, width: r.width / i.width, height: r.height / i.height)
        onChange?(crop, end)
    }
    /// `g` says which sides move: -1 is left or top, 1 is right or bottom, and 0 for both moves the whole rectangle.
    static func drag(_ r: CGRect, _ g: (x: Int, y: Int), _ d: CGPoint, in b: CGRect, ratio: CGFloat?) -> CGRect {
        if g.x == 0 && g.y == 0 { return CGRect(x: max(b.minX, min(b.maxX - r.width, r.minX + d.x)), y: max(b.minY, min(b.maxY - r.height, r.minY + d.y)), width: r.width, height: r.height) }
        let least: CGFloat = 28
        var x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
        if g.x < 0 { x0 = max(b.minX, min(x1 - least, x0 + d.x)) } else if g.x > 0 { x1 = min(b.maxX, max(x0 + least, x1 + d.x)) }
        if g.y < 0 { y0 = max(b.minY, min(y1 - least, y0 + d.y)) } else if g.y > 0 { y1 = min(b.maxY, max(y0 + least, y1 + d.y)) }
        guard let k = ratio else { return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }
        // The side that wasn't grabbed stays where it is, and the other follows the shape.
        var w = g.x == 0 ? (y1 - y0) * k : x1 - x0
        let wide = g.x < 0 ? r.maxX - b.minX : b.maxX - r.minX, tall = g.y < 0 ? r.maxY - b.minY : b.maxY - r.minY
        w = min(w, wide, tall * k)
        let h = w / k
        return CGRect(x: g.x < 0 ? r.maxX - w : r.minX, y: g.y < 0 ? r.maxY - h : r.minY, width: w, height: h)
    }
}

// MARK: Pictures

final class PictureEditor: Editor {
    private var history = History(PictureEdit())
    private var target: Target
    private let own: Target?
    private let targets: [Target] = [.jpeg, .png, .heic, .pdf]
    private let stage = Box(radius: 10), picture = Quiet(), cropper = CropView()
    private let left = SoftButton("rotate.left", tip: "Rotate left"), right = SoftButton("rotate.right", tip: "Rotate right")
    private let shapes = Segments(titles: ["Free", "Square", "4:3", "3:2", "16:9"])
    private let formats = Segments(titles: ["JPEG", "PNG", "HEIC", "PDF"]), sizes = Segments(titles: ["Full", "¾", "½", "¼"])
    private let slider = NSSlider(value: 88, minValue: 30, maxValue: 100, target: nil, action: nil)
    private let labels = ["Format", "Size", "Quality"].map { Label($0, Txt.tiny, { T.third }) }
    private let pixels = Label("", Txt.small, { T.second }), weight = Label("", Txt.small, { T.second })
    private var image: CGImage?, turned: CGImage?, full = CGSize.zero
    private var measuring: HelperRun?, token = 0
    private let scales = [1, 0.75, 0.5, 0.25]
    override var changed: Bool { history.changed }
    override var canUndo: Bool { history.canUndo }
    override var canRedo: Bool { history.canRedo }

    init(_ path: String) {
        let e = Paths.ext(path)
        own = ["jpg", "jpeg"].contains(e) ? .jpeg : e == "png" ? .png : ["heic", "heif"].contains(e) ? .heic : nil
        target = own == .jpeg ? .png : .jpeg
        // Most people who edit a photo want a photo back, and PDF is one click away.
        if own == .jpeg { target = .jpeg }
        super.init(path, title: Paths.name(path))
        stage.fill = { T.dark ? CGColor(gray: 0.1, alpha: 1) : CGColor(gray: 0.93, alpha: 1) }
        stage.layer?.addSublayer(picture)
        stage.addSubview(cropper)
        cropper.isHidden = true
        slider.controlSize = .small
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(slid)
        slider.setAccessibilityLabel("Quality")
        for v in ([stage, left, right, shapes, formats, sizes, slider, pixels, weight] as [NSView]) + labels { card.addSubview(v) }
        left.action = { [weak self] in self?.turn(-1) }
        right.action = { [weak self] in self?.turn(1) }
        shapes.onPick = { [weak self] i in
            guard let self else { return }
            self.shapes.selected = i
            self.cropper.ratio = [nil, 1, 4.0 / 3, 3.0 / 2, 16.0 / 9][i]
        }
        formats.onPick = { [weak self] i in guard let self else { return }; self.target = self.targets[i]; self.refresh() }
        sizes.onPick = { [weak self] i in guard let self else { return }; var v = self.history.now; v.size = self.scales[i]; self.history.set(v); self.refresh() }
        cropper.onChange = { [weak self] r, end in
            guard let self else { return }
            var v = self.history.now
            v.crop = r.width > 0.995 && r.height > 0.995 ? nil : r
            if end { self.history.set(v) }
            self.count(v)
            if end { self.measure() }
        }
        status.text = "Opening…"
        refresh()
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A screen-sized copy is enough to edit on. The full picture is only read by the helper.
    private func load() {
        let p = path
        DispatchQueue.global(qos: .userInitiated).async {
            var img: CGImage?, size = CGSize.zero
            if Paths.ext(p) == "svg" {
                if let n = NSImage(contentsOfFile: p) { img = n.cgImage(forProposedRect: nil, context: nil, hints: nil); let f = max(1024, max(n.size.width, n.size.height) * 2) / max(1, n.size.width, n.size.height); size = CGSize(width: n.size.width * f, height: n.size.height * f) }
            } else if let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
                img = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary)
                if let i = img, let d = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let w = d[kCGImagePropertyPixelWidth] as? CGFloat, let h = d[kCGImagePropertyPixelHeight] as? CGFloat {
                    size = (w > h) == (i.width > i.height) ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
                }
            }
            let i = img, z = size
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOpen else { return }
                guard let i else { self.status.text = "This picture can't be read."; self.save.enabled = false; return }
                self.image = i; self.turned = i; self.full = z
                self.status.text = ""
                self.cropper.isHidden = false
                self.refresh()
                Motion.fade(self.picture, from: 0, to: 1, 0.2)
            }
        }
    }

    private func turn(_ by: Int) {
        guard image != nil else { return }
        var v = history.now
        v.turn = ((v.turn + by) % 4 + 4) % 4
        if let c = v.crop { v.crop = by > 0 ? CGRect(x: 1 - c.maxY, y: c.minX, width: c.height, height: c.width) : CGRect(x: c.minY, y: 1 - c.maxX, width: c.height, height: c.width) }
        history.set(v)
        shapes.selected = 0; cropper.ratio = nil
        refresh()
        if !Motion.reduced {
            let a = Motion.spring("transform.rotation.z", stiffness: 300, damping: 28)
            a.fromValue = -CGFloat(by) * .pi / 2; a.toValue = 0
            picture.add(a, forKey: "turn")
            Motion.fade(cropper.layer, from: 0, to: 1, 0.3)
        }
    }
    @objc private func slid() { var v = history.now; v.quality = slider.doubleValue / 100; history.set(v); refresh() }
    override func stepBack() { history.undo(); refresh() }
    override func stepForward() { history.redo(); refresh() }

    private var shownTurn = 0
    private func refresh() {
        let v = history.now
        if let i = image, shownTurn != v.turn || turned == nil {
            shownTurn = v.turn
            turned = v.turn == 0 ? i : PictureEditor.turn(i, v.turn) ?? i
        }
        picture.contents = turned
        cropper.crop = v.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        formats.selected = targets.firstIndex(of: target) ?? 0
        sizes.selected = scales.firstIndex(of: v.size) ?? 0
        slider.doubleValue = v.quality * 100
        slider.isEnabled = target != .png
        labels[2].color = { [target] in target == .png ? T.third.copy(alpha: 0.15) ?? T.third : T.third }
        save.title = "Save \(target.title)"
        count(v)
        measure()
        needsLayout = true
    }
    private static func turn(_ i: CGImage, _ t: Int) -> CGImage? {
        let w = t % 2 == 0 ? i.width : i.height, h = t % 2 == 0 ? i.height : i.width, r = CGRect(x: 0, y: 0, width: i.width, height: i.height)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: i.colorSpace?.model == .rgb ? i.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.concatenate(PageSpace.shown(r, t * 90))
        c.draw(i, in: r)
        return c.makeImage()
    }
    private func count(_ v: PictureEdit) {
        guard full.width > 0 else { pixels.text = ""; return }
        let s = v.turn % 2 == 0 ? full : CGSize(width: full.height, height: full.width), c = v.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        pixels.text = "\(Int((s.width * c.width * v.size).rounded())) × \(Int((s.height * c.height * v.size).rounded()))"
    }

    private var job: ConvertJob {
        var j = ConvertJob([path], to: target)
        let v = history.now
        j.picture = target == .pdf && !history.changed ? nil : v
        return j
    }
    /// Saves a trial copy in the background to learn how large the file will be.
    private func measure() {
        guard image != nil else { return }
        measuring?.cancel()
        token += 1
        let t = token
        weight.text = "Measuring…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isOpen, self.token == t else { return }
            var j = self.job
            j.folder = self.scratch; j.name = "trial-\(t)"
            let r = HelperRun(j)
            self.measuring = r
            r.start { [weak self] made, e in
                guard let self, self.token == t else { return }
                self.weight.text = made.first.flatMap { Scan.stat($0) }.map { "About " + Format.bytes($0.size) } ?? e ?? ""
                made.forEach { unlink($0) }
            }
        }
    }
    override func closed() { measuring?.cancel(); super.closed() }

    override func submit() {
        guard image != nil, let pane else { return }
        var j = job
        if target == own { j.suffix = " edited" }
        pane.convert(j)
        dismiss()
    }
    override func arrange(_ b: CGRect) {
        super.arrange(b)
        let side: CGFloat = 212, panel = CGRect(x: body.maxX - side, y: body.minY, width: side, height: body.height)
        stage.frame = CGRect(x: body.minX, y: body.minY, width: max(80, body.width - side - 16), height: body.height)
        let w = min(260, max(150, stage.frame.maxX - title.frame.maxX - 90))
        shapes.frame = CGRect(x: stage.frame.maxX - w, y: 12, width: w, height: 26)
        right.frame = CGRect(x: shapes.frame.minX - 36, y: 12, width: 28, height: 26)
        left.frame = CGRect(x: right.frame.minX - 30, y: 12, width: 28, height: 26)
        var y = panel.minY + 2
        labels[0].frame = CGRect(x: panel.minX, y: y, width: 100, height: 16); y += 20
        formats.frame = CGRect(x: panel.minX, y: y, width: side, height: 28); y += 44
        labels[1].frame = CGRect(x: panel.minX, y: y, width: 100, height: 16); y += 20
        sizes.frame = CGRect(x: panel.minX, y: y, width: side, height: 28); y += 44
        labels[2].frame = CGRect(x: panel.minX, y: y, width: 100, height: 16); y += 20
        slider.frame = CGRect(x: panel.minX - 2, y: y, width: side + 4, height: 20); y += 38
        pixels.frame = CGRect(x: panel.minX, y: y, width: side, height: 16); y += 20
        weight.frame = CGRect(x: panel.minX, y: y, width: side, height: 16)
        if let i = turned {
            let room = stage.bounds.insetBy(dx: 22, dy: 22), f = min(room.width / CGFloat(i.width), room.height / CGFloat(i.height), 2)
            let z = CGSize(width: CGFloat(i.width) * f, height: CGFloat(i.height) * f)
            picture.bounds = CGRect(origin: .zero, size: z)
            picture.position = CGPoint(x: stage.bounds.midX, y: stage.bounds.midY)
            cropper.frame = CGRect(x: stage.bounds.midX - z.width / 2, y: stage.bounds.midY - z.height / 2, width: z.width, height: z.height).insetBy(dx: -CropView.edge, dy: -CropView.edge)
        }
    }
}

// MARK: Text

final class TextEditor: Editor {
    private let view: NSTextView, scroll = NSScrollView(), original: String
    private var look = TextEdit()
    private let sizes = Segments(titles: ["Small", "Medium", "Large"]), papers = Segments(titles: ["A4", "Letter"])
    private let points = [9.5, 11, 13.5]
    override var changed: Bool { view.string != original }
    override var canUndo: Bool { view.undoManager?.canUndo == true }
    override var canRedo: Bool { view.undoManager?.canRedo == true }

    init(_ path: String, _ text: String) {
        original = text
        let v = NSTextView(usingTextLayoutManager: false)
        view = v
        super.init(path, title: Paths.name(path))
        v.string = text
        v.isRichText = false
        v.allowsUndo = true
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.drawsBackground = false
        v.textContainerInset = NSSize(width: 22, height: 20)
        v.isVerticallyResizable = true
        v.autoresizingMask = .width
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        v.textContainer?.widthTracksTextView = true
        scroll.documentView = v
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 10
        for x in [scroll, sizes, papers] as [NSView] { card.addSubview(x) }
        sizes.onPick = { [weak self] i in self?.sizes.selected = i; self?.style() }
        papers.onPick = { [weak self] i in self?.papers.selected = i; self?.look.letter = i == 1 }
        sizes.selected = 1
        papers.selected = look.letter ? 1 : 0
        save.title = "Save PDF"
        status.text = Conversions.markdown.contains(Paths.ext(path)) ? "Saved as a formatted page. The original file stays as it is." : "The original file stays as it is."
        firstField = v
        style()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func style() {
        look.size = points[sizes.selected]
        let s = CGFloat(look.size) * 1.2, code = Kind.of(ext: Paths.ext(path)) == .code || Conversions.markdown.contains(Paths.ext(path))
        view.font = code ? .monospacedSystemFont(ofSize: s * 0.9, weight: .regular) : .systemFont(ofSize: s)
    }
    override func applyTheme() {
        super.applyTheme()
        view.textColor = NSColor(cgColor: T.text)
        view.insertionPointColor = T.accent
        scroll.layer?.backgroundColor = T.field
    }
    override func stepBack() { view.undoManager?.undo() }
    override func stepForward() { view.undoManager?.redo() }
    override func submit() {
        guard let pane else { return }
        var j = ConvertJob([path], to: .pdf)
        look.text = view.string
        j.text = look
        pane.convert(j)
        dismiss()
    }
    override func arrange(_ b: CGRect) {
        super.arrange(b)
        papers.frame = CGRect(x: b.width - 12 - 110, y: 12, width: 110, height: 26)
        sizes.frame = CGRect(x: papers.frame.minX - 10 - 190, y: 12, width: 190, height: 26)
        scroll.frame = body
    }
}
