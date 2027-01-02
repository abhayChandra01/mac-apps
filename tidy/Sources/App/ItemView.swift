import AppKit
import QuickLookThumbnailing

enum Look: Int, Codable, CaseIterable { case list, grid, columns, size }

/// Column positions for the list. The header and the rows share them, so they always line up.
struct Columns {
    @MainActor static var widths: [SortKey: CGFloat] = [.modified: 128, .size: 82, .kind: 104]
    var name = CGRect.zero, date: CGRect?, size: CGRect?, kind: CGRect?

    @MainActor init(width: CGFloat, nameOnly: Bool = false, location: Bool = false) {
        let left: CGFloat = 38, right = width - 16
        var x = right
        func take(_ k: SortKey, _ minimum: CGFloat) -> CGRect? {
            guard !nameOnly, width > minimum, let w = k == .kind && location ? max(190, width * 0.26) : Columns.widths[k] else { return nil }
            x -= w
            return CGRect(x: x, y: 0, width: w - 14, height: 0)
        }
        kind = take(.kind, 600)
        size = take(.size, 330)
        date = take(.modified, 440)
        name = CGRect(x: left, y: 0, width: max(40, x - left - 12), height: 0)
    }
}

struct RowState: Equatable {
    var selected = false, joinsAbove = false, joinsBelow = false
    var active = true, cut = false, shelved = false, hover = false, dropTarget = false, opened = false
    /// Being dragged right now, so the row steps back while its card follows the pointer.
    var lifted = false
}

/// One file. Used by every layout, so switching layouts moves the same views to new places.
final class ItemView: Box {
    private let bg = Quiet(), icon = Quiet(), name = TextLayer(), date = TextLayer(), size = TextLayer(), kind = TextLayer()
    private let bar = Quiet(), chevron = Quiet(), pill = Quiet()
    /// Marks files that are on the shelf. Made only for the few that need it.
    private var badge: Quiet?
    private var dots: [Quiet] = []
    private var request: QLThumbnailGenerator.Request?
    private var wanted = ""
    private(set) var entry: Entry?
    private var state = RowState()
    private var look = Look.list
    private var iconSide: CGFloat = 18
    private var where_: String?
    private var measured: Int64?
    private var share: CGFloat = 0, part = 0.0
    private var lines = 2, dateKey = SortKey.modified
    private var room: CGFloat = 0
    private var tags: [Int] = []

    init() {
        super.init()
        for l in [bg, bar, icon, pill, name, date, size, kind, chevron] { layer?.addSublayer(l) }
        bg.cornerCurve = .continuous
        pill.cornerCurve = .continuous
        pill.isHidden = true
        icon.contentsGravity = .resizeAspect
        icon.minificationFilter = .trilinear
        bar.cornerRadius = 1.25
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ e: Entry, look: Look, iconSide: CGFloat, location: String?, measured: Int64?, share: CGFloat, part: Double, lines: Int, dateKey: SortKey, state: RowState) {
        let changed = entry?.path != e.path || entry?.modified != e.modified || self.look != look || self.iconSide != iconSide
        if changed { stopLoading(); tags = Tags.dots(e.path) }
        entry = e
        self.look = look; self.iconSide = iconSide; self.where_ = location; self.measured = measured; self.share = share
        self.part = part; self.lines = lines; self.dateKey = dateKey
        self.state = state
        if changed { loadIcon() }
        render()
        setAccessibilityLabel([e.name, e.kind.title, bytes.map(Format.bytes), state.shelved ? "on the shelf" : nil].compactMap { $0 }.joined(separator: ", "))
        setAccessibilitySelected(state.selected)
    }

    func set(_ s: RowState) {
        guard s != state else { return }
        let was = state
        state = s
        // In the grid a selected name turns white on its pill, so the text is drawn again.
        if s.shelved != was.shelved || look == .grid && (s.selected != was.selected || s.active != was.active) { render() } else { paint() }
        if s.shelved != was.shelved {
            for l in [icon, name] as [CALayer] { Motion.fade(l, from: s.shelved ? 1 : ItemView.resting, to: l.opacity, 0.25) }
            if s.shelved { Motion.scale(badge, from: 0.3, damping: 16) }
        }
        if s.lifted != was.lifted { Motion.fade(layer, from: s.lifted ? 1 : 0.4, to: s.lifted ? 0.4 : 1, 0.16) }
        if s.dropTarget != was.dropTarget {
            icon.transform = s.dropTarget ? CATransform3DMakeScale(1.14, 1.14, 1) : CATransform3DIdentity
            if !Motion.reduced {
                let a = Motion.spring("transform.scale", stiffness: 500, damping: 18)
                a.fromValue = s.dropTarget ? 1 : 1.14
                a.toValue = s.dropTarget ? 1.14 : 1
                icon.add(a, forKey: "target")
            }
        }
        setAccessibilitySelected(s.selected)
    }

    func refreshTags() {
        guard let e = entry else { return }
        let t = Tags.dots(e.path)
        if t != tags { tags = t; render() }
    }
    private static let resting: Float = 0.36
    private var bytes: Int64? { entry.flatMap { $0.size < 0 ? measured : $0.size } }
    /// True when the name doesn't fit, so hovering shows all of it.
    var clipped: Bool { entry.map { Txt.width($0.name, Txt.body) > room * 0.96 } ?? false }
    override func applyTheme() { if entry != nil { loadIcon(); render() } }
    override func setFrameSize(_ s: NSSize) { let old = frame.size; super.setFrameSize(s); if s != old && entry != nil { render() } }

    func recycle() {
        stopLoading()
        entry = nil
        state = RowState()
        icon.contents = nil
        icon.transform = CATransform3DIdentity
        alphaValue = 1
        pill.isHidden = true
        badge?.removeFromSuperlayer(); badge = nil
        layer?.removeAllAnimations()
        icon.removeAllAnimations()
        name.clear(); date.clear(); size.clear(); kind.clear()
    }

    /// The folder "swallows" a drop.
    func gulp() {
        guard !Motion.reduced else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1.14, 0.88, 1.06, 1]
        a.keyTimes = [0, 0.35, 0.7, 1]
        a.duration = 0.42
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        icon.add(a, forKey: "gulp")
    }

    private func stopLoading() {
        if let r = request { QLThumbnailGenerator.shared.cancel(r); request = nil }
        wanted = ""
    }

    private func loadIcon() {
        guard let e = entry else { return }
        icon.contentsScale = scale
        if Thumbs.wants(e) {
            if let hit = Thumbs.shared.cached(e, size: iconSide, scale: scale) { icon.contents = hit; return }
            icon.contents = Art.icon(for: e, size: iconSide, scale: scale)
            let token = "\(e.path)|\(iconSide)"
            wanted = token
            request = Thumbs.shared.load(e, size: iconSide, scale: scale) { [weak self] img in
                guard let self, self.wanted == token else { return }
                self.request = nil
                self.icon.contents = img
                self.placeIcon()
                Motion.fade(self.icon, from: 0.3, to: 1, 0.18)
            }
        } else {
            icon.contents = Art.icon(for: e, size: iconSide, scale: scale)
        }
    }

    private var iconBox: CGRect {
        look == .grid
            ? CGRect(x: ((bounds.width - iconSide) / 2).rounded(), y: 8, width: iconSide, height: iconSide)
            : CGRect(x: 14, y: ((bounds.height - iconSide) / 2).rounded(), width: iconSide, height: iconSide)
    }

    /// Pictures get rounded corners, so the layer has to hug the picture.
    private func placeIcon() {
        guard let e = entry, let c = icon.contents else { return }
        let img = c as! CGImage
        var box = iconBox
        let isPicture = Thumbs.wants(e) && e.kind != .app && e.bits & Entry.package == 0 && img !== Art.icon(for: e, size: iconSide, scale: scale)
        if isPicture {
            let f = min(box.width / CGFloat(img.width), box.height / CGFloat(img.height))
            let w = CGFloat(img.width) * f, h = CGFloat(img.height) * f
            box = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
        }
        let t = icon.transform
        icon.transform = CATransform3DIdentity
        icon.frame = box
        icon.transform = t
        icon.cornerCurve = .continuous
        icon.cornerRadius = isPicture ? (look == .grid ? 6 : 3.5) : 0
        icon.masksToBounds = isPicture
    }

    private func render() {
        guard let e = entry else { return }
        placeIcon()
        let dim = e.isHidden ? T.second : T.text
        if look == .grid {
            let w = bounds.width - 12
            room = w * CGFloat(lines)
            name.set(e.name, Txt.body, state.selected && state.active ? CGColor(gray: 1, alpha: 1) : dim, width: w, lines: lines, centered: true, scale: scale)
            name.place((bounds.width - name.bounds.width) / 2, iconBox.maxY + 6)
            date.clear(); size.clear(); kind.clear()
            bar.isHidden = true
            chevron.contents = nil
        } else if look == .size {
            // Name and size on top, and below them how much of the folder this item takes up.
            let left = nameLeft, right = bounds.width - 18, big: CGFloat = 78
            let facts: CGFloat = bounds.width > 560 ? 190 : 0
            room = max(40, right - big - facts - left - 12 - (tags.isEmpty ? 0 : CGFloat(tags.count) * 5 + 9) - (state.shelved ? 18 : 0))
            name.set(e.name, Txt.body, dim, width: room, scale: scale)
            name.place(left, 6)
            size.set(bytes.map(Format.bytes) ?? (e.isLink ? "–" : "Counting…"), bytes == nil ? Txt.small : Txt.strong, bytes == nil ? T.third : T.text, width: big, scale: scale)
            size.place(right - size.bounds.width, 6)
            if facts > 0 {
                let what = e.kind == .other && !e.ext.isEmpty ? e.ext.uppercased() : e.kind.title
                kind.set("\(what)  ·  \(Format.date(e.modified))", Txt.small, T.second, width: facts - 12, scale: scale, truncate: .end, shared: true)
                kind.place(right - big - facts, 7)
            } else { kind.clear() }
            let percent = part * 100
            if part > 0 {
                date.set(percent < 1 ? "<1%" : "\(Int(percent.rounded()))%", Txt.small, T.third, width: 40, scale: scale, shared: true)
                date.place(right - date.bounds.width, 24)
            } else { date.clear() }
            bar.isHidden = part <= 0
            bar.frame = CGRect(x: left, y: 29, width: max(4, (right - 48 - left) * share), height: 4)
            chevron.contents = nil
        } else {
            let c = Columns(width: bounds.width, nameOnly: look == .columns, location: where_ != nil)
            let mid = bounds.height / 2
            let dotsWidth = tags.isEmpty ? 0 : CGFloat(tags.count) * 5 + 9
            var nameWidth = c.name.width - dotsWidth
            if look == .columns { nameWidth -= 14 }
            if state.shelved { nameWidth -= 18 }
            room = nameWidth
            name.set(e.name, Txt.body, dim, width: nameWidth, scale: scale)
            name.place(c.name.minX, mid - name.bounds.height / 2)
            put(date, c.date, Format.date(e.time(dateKey)), mid)
            put(kind, c.kind, where_ ?? (e.isFolder ? "Folder" : e.kind == .other && !e.ext.isEmpty ? e.ext.uppercased() : e.kind.title), mid, where_ == nil ? .end : .start)
            put(size, c.size, bytes.map(Format.bytes) ?? "–", share > 0 ? mid - 2 : mid)
            if let r = c.size, share > 0 {
                bar.isHidden = false
                bar.frame = CGRect(x: r.minX, y: mid + 6.5, width: max(3, (r.width - 4) * share), height: 2.5)
            } else { bar.isHidden = true }
            if look == .columns && e.isFolder, let img = Sym.image("chevron.right", 8.5, .semibold, T.third, scale: scale) {
                chevron.contents = img
                let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
                chevron.frame = CGRect(x: bounds.width - 16 - w, y: (bounds.height - h) / 2, width: w, height: h)
            } else { chevron.contents = nil }
        }
        placeDots()
        placeBadge()
        paint()
    }

    private var nameLeft: CGFloat { look == .size ? 54 : 38 }

    private func placeBadge() {
        guard state.shelved, let img = Sym.image("tray.and.arrow.down.fill", look == .grid ? 18 : 9.5, .medium, T.second, scale: scale) else { badge?.removeFromSuperlayer(); badge = nil; return }
        let b = badge ?? Quiet()
        if badge == nil { layer?.addSublayer(b); badge = b }
        b.contents = img
        let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
        let dots = tags.isEmpty ? 0 : CGFloat(tags.count) * 5 + 9
        b.frame = look == .grid
            ? CGRect(x: (iconBox.midX - w / 2).rounded(), y: (iconBox.midY - h / 2 + 3).rounded(), width: w, height: h)
            : CGRect(x: (name.frame.maxX + dots + 7).rounded(), y: (name.frame.midY - h / 2).rounded(), width: w, height: h)
    }

    private func put(_ t: TextLayer, _ r: CGRect?, _ s: String, _ mid: CGFloat, _ cut: CTLineTruncationType = .end) {
        guard let r else { t.clear(); return }
        t.set(s, Txt.small, T.second, width: r.width, scale: scale, truncate: cut, shared: true)
        t.place(r.minX, mid - t.bounds.height / 2)
    }

    private func placeDots() {
        while dots.count < tags.count {
            let d = Quiet()
            d.bounds.size = CGSize(width: 9, height: 9)
            d.cornerRadius = 4.5
            d.borderWidth = 1
            layer?.addSublayer(d)
            dots.append(d)
        }
        for (i, d) in dots.enumerated() {
            d.isHidden = i >= tags.count
            guard i < tags.count else { continue }
            d.backgroundColor = Tags.color(tags[i])
            d.borderColor = T.sheet
            let x = CGFloat(i) * 5
            d.position = look == .grid
                ? CGPoint(x: iconBox.maxX - 2 - x, y: iconBox.maxY - 4)
                : CGPoint(x: name.frame.maxX + 11 + x, y: name.frame.midY)
        }
    }

    private func paint() {
        let s = state
        if look == .grid {
            // The picture sits on a soft wash and the name on a pill, so a selection reads at a glance without a heavy block.
            let pad = min(8, (bounds.width - iconSide) / 2 - 2)
            bg.frame = iconBox.insetBy(dx: -pad, dy: -6)
            bg.cornerRadius = 10
            bg.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            pill.isHidden = !s.selected
            if s.selected {
                pill.frame = name.frame.insetBy(dx: -6, dy: -1.5)
                pill.cornerRadius = name.frame.height > 22 ? 8 : 6
                pill.backgroundColor = s.active ? T.accent.cgColor : T.selectIdle
            }
        } else {
            pill.isHidden = true
            bg.frame = CGRect(x: 6, y: 0, width: bounds.width - 12, height: bounds.height)
            bg.cornerRadius = 7
            // Neighboring selected rows merge into one shape.
            var m: CACornerMask = []
            if !s.joinsAbove { m.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
            if !s.joinsBelow { m.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
            bg.maskedCorners = m
        }
        bg.backgroundColor = s.dropTarget ? T.accent.withAlphaComponent(T.dark ? 0.5 : 0.3).cgColor
            : s.selected ? (s.active && look != .grid ? T.select : T.selectIdle) : s.opened ? T.selectIdle : s.hover ? T.hover : nil
        let alpha: CGFloat = s.lifted ? 0.4 : 1
        if alphaValue != alpha { alphaValue = alpha }
        if look == .size, let e = entry { bar.backgroundColor = Art.kindColor(e.kind).withAlphaComponent(s.shelved ? 0.3 : 0.8).cgColor; bar.cornerRadius = 2 }
        else { bar.backgroundColor = T.accent.withAlphaComponent(T.dark ? 0.55 : 0.4).cgColor; bar.cornerRadius = 1.25 }
        let faint: Float = s.shelved ? ItemView.resting : s.cut ? 0.4 : 1
        icon.opacity = min(faint, entry?.isHidden == true ? 0.7 : 1)
        name.opacity = faint
        for l in [date, size, kind] { l.opacity = s.shelved ? 0.5 : 1 }
    }

    /// Where the rename field goes.
    var nameFrame: CGRect {
        look == .grid
            ? CGRect(x: 4, y: iconBox.maxY + 3, width: bounds.width - 8, height: 22)
            : look == .size ? CGRect(x: nameLeft - 5, y: 3, width: room + 6, height: 22)
            : CGRect(x: Columns(width: bounds.width, nameOnly: look == .columns).name.minX - 5, y: (bounds.height - 22) / 2,
                     width: Columns(width: bounds.width, nameOnly: look == .columns).name.width + 6, height: 22)
    }
    /// The part that starts a file drag instead of a selection box.
    var grabFrame: CGRect {
        look == .grid ? iconBox.union(name.frame).insetBy(dx: -4, dy: -4) : CGRect(x: 6, y: 0, width: name.frame.maxX, height: bounds.height)
    }
    var iconFrame: CGRect { icon.frame }
    var iconImage: CGImage? { icon.contents.map { $0 as! CGImage } }

    /// What follows the mouse. Rows become a small card, so the name stays readable over other rows.
    func dragImage(card: Bool, count: Int = 1) -> (NSImage, CGRect) {
        let body = iconFrame.union(name.frame).insetBy(dx: card ? -9 : 0, dy: card ? -5 : 0)
        let r = card ? body.insetBy(dx: -12, dy: -12) : body
        let img = NSImage(size: r.size, flipped: true) { [icon, name] _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if card {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 9, color: CGColor(gray: 0, alpha: 0.28))
                // More cards peek out underneath when several files travel together.
                for k in (count > 1 ? [2, 1, 0] : [0]) {
                    let d = CGFloat(k) * 3.5
                    ctx.setFillColor(k == 0 ? T.raised : T.raised.copy(alpha: 0.82) ?? T.raised)
                    ctx.addPath(CGPath(roundedRect: body.offsetBy(dx: -r.minX + d, dy: -r.minY + d).insetBy(dx: d, dy: 0), cornerWidth: 9, cornerHeight: 9, transform: nil))
                    ctx.fillPath()
                }
                ctx.restoreGState()
            }
            for l in [icon, name] as [CALayer] {
                guard let c = l.contents else { continue }
                let f = l.frame.offsetBy(dx: -r.minX, dy: -r.minY)
                ctx.saveGState()
                ctx.translateBy(x: f.minX, y: f.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(c as! CGImage, in: CGRect(origin: .zero, size: f.size))
                ctx.restoreGState()
            }
            return true
        }
        return (img, r)
    }
}
