import AppKit
import QuickLookThumbnailing

/// Preview and details for the selection.
final class Inspector: Card {
    private let picture = Quiet()
    private let name = Label("", .systemFont(ofSize: 13.5, weight: .semibold)), kind = Label("", Txt.small, { T.second })
    private var rows: [(Label, Label)] = []
    private var tagButtons: [TagDot] = []
    private let tagTitle = Label("Tags", Txt.small, { T.third })
    private var entry: Entry?, count = 0
    private var request: QLThumbnailGenerator.Request?
    private var token = 0
    var onTags: (() -> Void)?

    override init() {
        super.init()
        picture.contentsGravity = .resizeAspect
        picture.cornerCurve = .continuous
        layer?.addSublayer(picture)
        name.centered = true; name.lines = 2; kind.centered = true
        addSubview(name)
        addSubview(kind)
        addSubview(tagTitle)
        for _ in 0..<6 {
            let r = (Label("", Txt.small, { T.third }), Label("", Txt.small))
            rows.append(r)
            addSubview(r.0)
            addSubview(r.1)
        }
        for (i, t) in Tags.names.enumerated() {
            let d = TagDot(i)
            d.action = { [weak self] in
                guard let self, let e = self.entry else { return }
                Tags.toggle(t, [e.path])
                self.updateTags()
                self.onTags?()
            }
            tagButtons.append(d)
            addSubview(d)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ sel: [Entry], folder: String) {
        let e = sel.count == 1 ? sel[0] : sel.isEmpty ? Scan.stat(folder) ?? Scan.stat(Paths.real(folder)) : nil
        count = sel.count
        token += 1
        let t = token
        if let r = request { QLThumbnailGenerator.shared.cancel(r); request = nil }
        let same = e != nil && e?.path == entry?.path && e?.modified == entry?.modified
        entry = e
        var info: [(String, String)] = []
        if let e {
            name.text = PathBar.title(e.path)
            kind.text = e.isFolder ? "Folder" : [e.kind == .other ? "File" : e.kind.title, Format.bytes(e.size)].filter { $0 != "–" }.joined(separator: "  ·  ")
            info = [("Modified", Format.date(e.modified)), ("Created", Format.date(e.created)), ("Where", Format.short(e.parent))]
            if e.isFolder, let s = Sizes.shared.known[e.path] { info.insert(("Size", Format.bytes(s)), at: 0) }
            if !same {
                let side: CGFloat = 128
                picture.contents = Art.icon(for: e, size: side, scale: scale)
                fitPicture(rounded: false)
                if Thumbs.wants(e) {
                    if e.kind == .app { picture.contents = Thumbs.appIcon(e.path, px: Int(side * scale)) } else {
                        let r = QLThumbnailGenerator.Request(fileAt: e.url, size: CGSize(width: 200, height: 150), scale: scale, representationTypes: .thumbnail)
                        request = r
                        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { [weak self] rep, _ in
                            let img = rep?.cgImage
                            DispatchQueue.main.async {
                                guard let self, self.token == t, let img else { return }
                                self.picture.contents = img
                                self.fitPicture(rounded: true)
                                Motion.fade(self.picture, from: 0.2, to: 1, 0.2)
                            }
                        }
                    }
                }
                Motion.scale(picture, from: 0.93)
            }
            extra(e, t, info)
        } else {
            name.text = Format.count(sel.count, "item")
            let bytes = sel.reduce(Int64(0)) { $0 + max(0, $1.isFolder ? Sizes.shared.known[$1.path] ?? 0 : $1.size) }
            kind.text = bytes > 0 ? Format.bytes(bytes) : ""
            let groups = Dictionary(grouping: sel, by: \.kind).sorted { $0.value.count > $1.value.count }
            info = groups.prefix(5).map { ($0.key.title, $0.value.count.formatted()) }
            picture.contents = sel.first.flatMap { Art.icon(for: $0, size: 128, scale: scale) }
            fitPicture(rounded: false)
        }
        put(info)
        updateTags()
        needsLayout = true
    }
    private func put(_ info: [(String, String)]) {
        for (i, r) in rows.enumerated() {
            r.0.text = i < info.count ? info[i].0 : ""
            r.1.text = i < info.count ? info[i].1 : ""
        }
        needsLayout = true
    }
    /// Slower facts arrive after the panel is already on screen.
    private func extra(_ e: Entry, _ t: Int, _ base: [(String, String)]) {
        let path = e.path
        DispatchQueue.global(qos: .utility).async {
            var more: [(String, String)] = []
            if e.kind == .image, let s = CGImageSourceCreateWithURL(e.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
               let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
                more.append(("Dimensions", "\(w) × \(h)"))
            }
            if e.isFolder {
                var n = 0
                try? Scan.each(path) { _ in n += 1; return true }
                more.append(("Contains", Format.count(n, "item")))
            }
            guard !more.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in if let self, self.token == t { self.put(more + base) } }
        }
    }
    private func updateTags() {
        let on = entry.map { Tags.read($0.path) } ?? []
        for (i, b) in tagButtons.enumerated() { b.isOn = on.contains(Tags.names[i]); b.isHidden = entry == nil }
        tagTitle.isHidden = entry == nil
    }
    private var pictureBox: CGRect { CGRect(x: 16, y: 22, width: bounds.width - 32, height: 140) }
    private func fitPicture(rounded: Bool) {
        guard let c = picture.contents else { return }
        let img = c as! CGImage
        let f = min(pictureBox.width / CGFloat(img.width), pictureBox.height / CGFloat(img.height), 1 / (scale == 0 ? 1 : scale) * (rounded ? 10 : 1))
        let w = CGFloat(img.width) * f, h = CGFloat(img.height) * f
        picture.frame = CGRect(x: pictureBox.midX - w / 2, y: pictureBox.midY - h / 2, width: w, height: h)
        picture.cornerRadius = rounded ? 8 : 0
        picture.masksToBounds = rounded
        self.rounded = rounded
    }
    private var rounded = false
    override func layout() {
        super.layout()
        fitPicture(rounded: rounded)
        let w = bounds.width - 32
        name.frame = CGRect(x: 16, y: 172, width: w, height: 36)
        kind.frame = CGRect(x: 16, y: 208, width: w, height: 16)
        var y: CGFloat = 242
        for r in rows where !r.0.text.isEmpty {
            r.0.frame = CGRect(x: 16, y: y, width: 74, height: 16)
            r.1.frame = CGRect(x: 92, y: y, width: bounds.width - 106, height: 16)
            y += 22
        }
        y += 10
        tagTitle.frame = CGRect(x: 16, y: y, width: 60, height: 18)
        for (i, b) in tagButtons.enumerated() { b.frame = CGRect(x: 88 + CGFloat(i) * 17, y: y + 1, width: 16, height: 16) }
    }
}

final class TagDot: Box {
    private let dot = Quiet(), ring = Quiet()
    private let index: Int
    var action: (() -> Void)?
    var isOn = false { didSet { if isOn != oldValue { needsLayout = true; Motion.scale(dot, from: 0.6, damping: 16) } } }
    init(_ i: Int) {
        index = i
        super.init()
        layer?.addSublayer(ring)
        layer?.addSublayer(dot)
        toolTip = Tags.names[i]
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(Tags.names[i] + " tag")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        ring.frame = bounds
        ring.cornerRadius = bounds.width / 2
        ring.backgroundColor = isOn ? Tags.color(index).copy(alpha: 0.3) : nil
        dot.frame = bounds.insetBy(dx: 3.5, dy: 3.5)
        dot.cornerRadius = dot.bounds.width / 2
        dot.backgroundColor = Tags.color(index).copy(alpha: isOn ? 1 : 0.55)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { action?() }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
}
