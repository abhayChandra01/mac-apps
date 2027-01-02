import AppKit

/// A card centered over a dimmed window. Used instead of separate dialogs.
class Sheet: Box {
    let card = Box(radius: 16)
    var cardWidth: CGFloat { 380 }
    var cardHeight: CGFloat { 200 }
    var top: CGFloat? { nil }
    /// Space kept free around the card, both sides together.
    var margin: CGSize { CGSize(width: 40, height: 40) }
    var onClose: (() -> Void)?
    weak var firstField: NSView?
    private var closing = false

    override init(radius: CGFloat = 0) {
        super.init(radius: 0)
        card.fill = { T.dark ? CGColor(srgbRed: 0.17, green: 0.17, blue: 0.185, alpha: 1) : T.raised }
        card.shadow = NSShadow()
        card.layer?.shadowRadius = 34
        card.layer?.shadowOffset = CGSize(width: 0, height: 14)
        addSubview(card)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() {
        layer?.backgroundColor = CGColor(gray: 0, alpha: T.dark ? 0.36 : 0.13)
        card.layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        card.layer?.shadowOpacity = T.dark ? 0.6 : 0.24
    }
    override func layout() {
        super.layout()
        let w = min(cardWidth, bounds.width - margin.width), h = min(cardHeight, bounds.height - margin.height)
        let at = place(CGSize(width: w, height: h))
        card.frame = CGRect(x: at.x.rounded(), y: at.y.rounded(), width: w, height: h)
        card.layer?.shadowPath = CGPath(roundedRect: card.bounds, cornerWidth: 16, cornerHeight: 16, transform: nil)
        arrange(card.bounds)
    }
    func arrange(_ b: CGRect) {}
    func place(_ size: CGSize) -> CGPoint { CGPoint(x: (bounds.width - size.width) / 2, y: top ?? (bounds.height - size.height) * 0.42) }
    func appear() {
        Motion.fade(layer, from: 0, to: 1, 0.14)
        Motion.scale(card.layer, from: 0.95, stiffness: 520, damping: 32)
        window?.makeFirstResponder(firstField ?? self)
    }
    func dismiss() {
        guard !closing else { return }
        closing = true
        onClose?()
        let w = window?.windowController as? BrowserWindow
        Motion.scale(card.layer, from: 1, to: 0.97)
        Motion.views(0.13, { self.animator().alphaValue = 0 }, done: { self.removeFromSuperview() })
        w?.root.focusFiles()
    }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { dismiss() } else if e.keyCode == 36 || e.keyCode == 76 { submit() }
    }
    func submit() {}
    override func cancelOperation(_ s: Any?) { dismiss() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) { if !card.frame.contains(convert(e.locationInWindow, from: nil)) { dismiss() } }
    override func mouseMoved(with e: NSEvent) {}
    override func scrollWheel(with e: NSEvent) {}

    static func primary(_ title: String, danger: Bool = false, _ run: @escaping () -> Void) -> SoftButton {
        let b = SoftButton(title: title, run)
        b.tint = { CGColor(gray: 1, alpha: 1) }
        b.idleFill = { danger ? T.danger : (T.accent.blended(withFraction: 0.08, of: .black) ?? T.accent).cgColor }
        b.layer?.cornerRadius = 9
        return b
    }
    static func plain(_ title: String, _ run: @escaping () -> Void) -> SoftButton {
        let b = SoftButton(title: title, run)
        b.idleFill = { T.field }
        b.layer?.cornerRadius = 9
        return b
    }
}

final class ConfirmSheet: Sheet {
    private let title: Label, detail: Label, ok: SoftButton, no: SoftButton
    private let run: () -> Void
    override var cardWidth: CGFloat { 360 }
    override var cardHeight: CGFloat { 146 }
    init(_ t: String, _ d: String, button: String, _ run: @escaping () -> Void) {
        title = Label(t, Txt.title); detail = Label(d, Txt.body, { T.second })
        self.run = run
        ok = Sheet.primary(button, danger: true) {}
        no = Sheet.plain("Cancel") {}
        super.init()
        ok.action = { [weak self] in self?.submit() }
        no.action = { [weak self] in self?.dismiss() }
        for v in [title, detail, ok, no] as [NSView] { card.addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func submit() { run(); dismiss() }
    override func arrange(_ b: CGRect) {
        title.frame = CGRect(x: 22, y: 22, width: b.width - 44, height: 20)
        detail.frame = CGRect(x: 22, y: 48, width: b.width - 44, height: 18)
        let w = (b.width - 52) / 2
        no.frame = CGRect(x: 22, y: b.height - 50, width: w, height: 30)
        ok.frame = CGRect(x: 30 + w, y: b.height - 50, width: w, height: 30)
    }
}

/// Two files want the same name. Shows both, newest marked, before anything happens.
final class ConflictSheet: Sheet {
    private let title: Label, detail = Label("Pick what happens. Replaced items go to the Trash.", Txt.small, { T.second })
    private var faces: [(Box, Quiet, Label, Label, Label)] = []
    private var buttons: [SoftButton] = []
    private let every = SoftButton(title: "Do this for all")
    private var answer: ((ConflictChoice, Bool)) -> Void
    private var done = false
    private let many: Bool
    override var cardWidth: CGFloat { 440 }
    override var cardHeight: CGFloat { many ? 290 : 256 }

    init(_ c: Conflict, many: Bool, _ answer: @escaping ((ConflictChoice, Bool)) -> Void) {
        title = Label("“\(c.source.name)” is already here", Txt.title)
        self.answer = answer
        self.many = many
        super.init()
        card.addSubview(title)
        card.addSubview(detail)
        for (e, name, newer) in [(c.existing, "Already here", c.existing.modified > c.source.modified), (c.source, "Incoming", c.source.modified > c.existing.modified)] {
            let box = Box(radius: 11), icon = Quiet()
            box.fill = { T.field }
            icon.contents = Thumbs.shared.cached(e, size: 40, scale: 2) ?? Art.icon(for: e, size: 40, scale: 2)
            icon.contentsGravity = .resizeAspect
            box.layer?.addSublayer(icon)
            let a = Label(newer ? name + "  ·  newer" : name, Txt.bodyMedium, { newer ? T.accentText : T.text })
            let b = Label(Format.date(e.modified), Txt.small, { T.second }), s = Label(e.isFolder ? "Folder" : Format.bytes(e.size), Txt.small, { T.second })
            for l in [a, b, s] { box.addSubview(l) }
            card.addSubview(box)
            faces.append((box, icon, a, b, s))
        }
        var options: [(String, ConflictChoice)] = [("Skip", .skip), ("Replace", .replace), ("Keep Both", .keepBoth)]
        if c.canMerge { options.insert(("Merge", .merge), at: 2) }
        for (i, o) in options.enumerated() {
            let b = i == options.count - 1 ? Sheet.primary(o.0) {} : Sheet.plain(o.0) {}
            b.action = { [weak self] in self?.finish(o.1) }
            buttons.append(b)
            card.addSubview(b)
        }
        every.symbol = "circle"
        every.symbolSize = 12
        every.isHidden = !many
        every.action = { [weak self] in guard let b = self?.every else { return }; b.isOn.toggle(); b.symbol = b.isOn ? "checkmark.circle.fill" : "circle" }
        card.addSubview(every)
        onClose = { [weak self] in self?.reply(.cancel) }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func reply(_ c: ConflictChoice) { guard !done else { return }; done = true; answer((c, every.isOn)) }
    private func finish(_ c: ConflictChoice) { reply(c); dismiss() }
    override func submit() { finish(.keepBoth) }
    override func arrange(_ b: CGRect) {
        title.frame = CGRect(x: 22, y: 20, width: b.width - 44, height: 20)
        detail.frame = CGRect(x: 22, y: 43, width: b.width - 44, height: 16)
        let w = (b.width - 54) / 2
        for (i, f) in faces.enumerated() {
            f.0.frame = CGRect(x: 22 + CGFloat(i) * (w + 10), y: 74, width: w, height: 110)
            f.1.frame = CGRect(x: 12, y: 10, width: 40, height: 40)
            f.2.frame = CGRect(x: 12, y: 54, width: w - 20, height: 16)
            f.3.frame = CGRect(x: 12, y: 71, width: w - 20, height: 15)
            f.4.frame = CGRect(x: 12, y: 87, width: w - 20, height: 15)
        }
        every.frame = CGRect(x: 14, y: 194, width: every.fitting + 6, height: 24)
        let n = CGFloat(buttons.count), bw = (b.width - 44 - (n - 1) * 8) / n
        for (i, x) in buttons.enumerated() { x.frame = CGRect(x: 22 + CGFloat(i) * (bw + 8), y: b.height - 50, width: bw, height: 30) }
    }
}

/// Rename many files with a live before and after.
final class RenameSheet: Sheet {
    private let list: [Entry]
    private var rule = RenameRule()
    private let title: Label, modes = Segments(titles: ["Replace", "Add", "Number", "Case"])
    private let a = SoftField("Find"), b = SoftField("Replace with")
    private let regex = SoftButton(title: "Pattern", tip: "Treat Find as a regular expression")
    private let cases = Segments(titles: ["lower case", "UPPER CASE", "Title Case"])
    private let preview = RenamePreview(), scroll = NSScrollView()
    private let status = Label("", Txt.small, { T.second })
    private let ok: SoftButton, no: SoftButton
    private var names: [String] = [], bad = IndexSet()
    private let existing: [String: Set<String>]
    private let done: ([String]) -> Void
    override var cardWidth: CGFloat { 560 }
    override var cardHeight: CGFloat { 460 }

    init(_ list: [Entry], _ done: @escaping ([String]) -> Void) {
        self.list = list
        self.done = done
        title = Label("Rename \(Format.count(list.count, "item"))", Txt.title)
        ok = Sheet.primary("Rename") {}
        no = Sheet.plain("Cancel") {}
        var ex: [String: Set<String>] = [:]
        for d in Set(list.map(\.parent)) { ex[d] = Set(((try? Scan.list(d, hidden: true)) ?? []).map(\.name)) }
        existing = ex
        super.init()
        scroll.documentView = preview
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(preview, selector: #selector(RenamePreview.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for v in [title, modes, a, b, regex, cases, scroll, status, ok, no] as [NSView] { card.addSubview(v) }
        modes.onPick = { [weak self] in self?.setMode($0) }
        cases.onPick = { [weak self] in self?.cases.selected = $0; self?.rule.letterCase = .init(rawValue: $0) ?? .lower; self?.update() }
        regex.action = { [weak self] in guard let self else { return }; self.regex.isOn.toggle(); self.update() }
        for f in [a, b] {
            f.onChange = { [weak self] _ in self?.update() }
            f.onSubmit = { [weak self] in self?.submit() }
            f.onCancel = { [weak self] in self?.dismiss() }
        }
        a.field.nextKeyView = b.field
        b.field.nextKeyView = a.field
        ok.action = { [weak self] in self?.submit() }
        no.action = { [weak self] in self?.dismiss() }
        firstField = a.field
        setMode(0)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setMode(_ i: Int) {
        modes.selected = i
        rule.mode = .init(rawValue: i) ?? .replace
        let m = rule.mode
        a.isHidden = m == .letterCase; b.isHidden = m == .letterCase
        cases.isHidden = m != .letterCase
        regex.isHidden = m != .replace
        a.field.placeholderString = m == .replace ? "Find" : m == .add ? "Before the name" : "New name"
        b.field.placeholderString = m == .replace ? "Replace with" : m == .add ? "After the name" : "Start at 1"
        a.text = m == .number ? "File" : ""
        b.text = ""
        needsLayout = true
        update()
        if m != .letterCase { window?.makeFirstResponder(a.field) }
    }
    private func update() {
        switch rule.mode {
        case .replace: rule.find = a.text; rule.with = b.text; rule.useRegex = regex.isOn
        case .add: rule.prefix = a.text; rule.suffix = b.text
        case .number:
            rule.base = a.text
            rule.start = max(0, min(1_000_000_000, Int(b.text) ?? 1))
            rule.digits = max(2, String(rule.start + list.count).count)
        case .letterCase: break
        }
        names = rule.apply(list.map { ($0.name, $0.isFolder) })
        bad = IndexSet()
        // Files from different folders (search results) are checked folder by folder.
        for (dir, ex) in existing {
            let idx = list.indices.filter { list[$0].parent == dir }
            for p in RenameRule.problems(old: idx.map { list[$0].name }, new: idx.map { names[$0] }, existing: ex) { bad.insert(idx[p]) }
        }
        let changed = zip(list, names).filter { $0.name != $1 }.count
        status.text = bad.isEmpty ? (changed == 0 ? "No changes yet" : "\(changed.formatted()) will change") : "\(Format.count(bad.count, "name")) can't be used"
        status.color = { [bad] in bad.isEmpty ? T.second : T.danger }
        ok.enabled = bad.isEmpty && changed > 0
        preview.set(list.map(\.name), names, bad)
    }
    override func submit() {
        guard ok.enabled else { NSSound.beep(); return }
        let pairs = zip(list, names).map { ($0.path, Paths.join($0.parent, $1)) }, out = names, done = done
        Ops.shared.quick("Rename") { ([], try FileActions.renameAll(pairs.map { (from: $0.0, to: $0.1) })) } done: { _ in done(out) }
        dismiss()
    }
    override func arrange(_ r: CGRect) {
        title.frame = CGRect(x: 22, y: 20, width: 260, height: 20)
        modes.frame = CGRect(x: r.width - 22 - 256, y: 17, width: 256, height: 26)
        let w = (r.width - 44 - 8 - (rule.mode == .replace ? 74 : 0)) / 2
        a.frame = CGRect(x: 22, y: 58, width: w, height: 30)
        b.frame = CGRect(x: 30 + w, y: 58, width: w, height: 30)
        regex.frame = CGRect(x: r.width - 22 - 66, y: 60, width: 66, height: 26)
        cases.frame = CGRect(x: 22, y: 58, width: r.width - 44, height: 30)
        scroll.frame = CGRect(x: 14, y: 100, width: r.width - 28, height: r.height - 164)
        preview.frame = CGRect(x: 0, y: 0, width: scroll.bounds.width, height: max(scroll.bounds.height, preview.tall))
        preview.scrolled()
        status.frame = CGRect(x: 22, y: r.height - 46, width: 240, height: 18)
        ok.frame = CGRect(x: r.width - 22 - 100, y: r.height - 50, width: 100, height: 30)
        no.frame = CGRect(x: r.width - 130 - 90, y: r.height - 50, width: 90, height: 30)
    }
}

final class RenamePreview: Box {
    private var old: [String] = [], new: [String] = [], bad = IndexSet()
    private var rows: [(TextLayer, TextLayer)] = []
    var tall: CGFloat { CGFloat(old.count) * 24 + 8 }
    func set(_ o: [String], _ n: [String], _ b: IndexSet) { old = o; new = n; bad = b; scrolled() }
    override func applyTheme() { scrolled() }
    @objc func scrolled() {
        let vis = visibleRect
        guard vis.height > 0 else { return }
        let first = max(0, Int(vis.minY / 24) - 1), last = min(old.count, Int(vis.maxY / 24) + 2)
        while rows.count < last - first { let r = (TextLayer(), TextLayer()); layer?.addSublayer(r.0); layer?.addSublayer(r.1); rows.append(r) }
        let w = bounds.width / 2 - 16
        for (k, r) in rows.enumerated() {
            let i = first + k
            guard i < last else { r.0.clear(); r.1.clear(); continue }
            let same = old[i] == new[i], y = 4 + CGFloat(i) * 24
            r.0.set(old[i], Txt.body, T.second, width: w, scale: scale)
            r.0.place(8, y + (24 - r.0.bounds.height) / 2)
            r.1.set(new[i].isEmpty ? "(empty)" : new[i], same ? Txt.body : Txt.bodyMedium, bad.contains(i) ? T.danger : same ? T.third : T.accentText, width: w, scale: scale)
            r.1.place(bounds.width / 2 + 8, y + (24 - r.1.bounds.height) / 2)
        }
    }
}

/// ⌘K: go to any folder or run any command by typing a few letters.
final class Palette: Sheet {
    struct Item { var title: String, detail: String, symbol: String, isFolder = false; var run: () -> Void }
    private let source: [Item]
    private let deep: ((String, @escaping ([Item]) -> Void) -> Void)
    private var shown: [Item] = []
    private let field = SoftField("Go to a folder or run a command", symbol: "magnifyingglass", size: 15)
    private var rows: [PaletteRow] = []
    private var pick = 0
    private let limit = 9
    override var cardWidth: CGFloat { 540 }
    override var cardHeight: CGFloat { 58 + CGFloat(max(1, shown.count)) * 36 + 10 }
    override var top: CGFloat? { max(50, bounds.height * 0.16) }

    init(_ items: [Item], deep: @escaping (String, @escaping ([Item]) -> Void) -> Void) {
        source = items
        self.deep = deep
        super.init()
        field.fill = { nil }
        field.onChange = { [weak self] in self?.filter($0) }
        field.onSubmit = { [weak self] in self?.submit() }
        field.onCancel = { [weak self] in self?.dismiss() }
        field.onMove = { [weak self] in self?.move($0) }
        card.addSubview(field)
        for i in 0..<limit {
            let r = PaletteRow()
            r.onClick = { [weak self] in self?.pick = i; self?.submit() }
            r.onHover = { [weak self] in self?.pick = i; self?.mark() }
            rows.append(r)
            card.addSubview(r)
        }
        firstField = field.field
        filter("")
    }
    required init?(coder: NSCoder) { fatalError() }
    func type(_ s: String) { field.text = s; filter(s) }
    private func filter(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        var ranked: [Item] = []
        if t.isEmpty { ranked = Array(source.prefix(limit)) } else {
            var scored: [(score: Int, index: Int)] = []
            for (i, item) in source.enumerated() {
                guard let m = Query.fuzzy(t, item.title) else { continue }
                scored.append((m + (item.isFolder ? 2 : 0), i))
            }
            scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            ranked = scored.prefix(limit).map { source[$0.index] }
        }
        shown = ranked
        if t.hasPrefix("/") || t.hasPrefix("~") || (t.count > 1 && shown.count < limit) {
            deep(t) { [weak self] more in
                guard let self, self.field.text.trimmingCharacters(in: .whitespaces) == t else { return }
                let have = Set(self.shown.filter(\.isFolder).map(\.detail))
                self.shown = Array((self.shown + more.filter { !have.contains($0.detail) }).prefix(self.limit))
                self.refresh()
            }
        }
        pick = 0
        refresh()
    }
    private func refresh() {
        for (i, r) in rows.enumerated() { r.isHidden = i >= shown.count; if i < shown.count { r.set(shown[i]) } }
        mark()
        needsLayout = true
    }
    private func mark() { for (i, r) in rows.enumerated() { r.on = i == pick } }
    private func move(_ d: Int) { guard !shown.isEmpty else { return }; pick = (pick + d + shown.count) % shown.count; mark() }
    override func submit() {
        guard shown.indices.contains(pick) else { return }
        let run = shown[pick].run
        dismiss()
        DispatchQueue.main.async { run() }
    }
    override func arrange(_ b: CGRect) {
        field.frame = CGRect(x: 8, y: 6, width: b.width - 16, height: 44)
        for (i, r) in rows.enumerated() { r.frame = CGRect(x: 8, y: 54 + CGFloat(i) * 36, width: b.width - 16, height: 35) }
    }
}

final class PaletteRow: Box {
    private let icon = Quiet(), name = TextLayer(), detail = TextLayer()
    private var item: Palette.Item?
    var on = false { didSet { if on != oldValue { needsLayout = true } } }
    var onClick: (() -> Void)?, onHover: (() -> Void)?
    init() {
        super.init(radius: 9)
        for l in [icon, name, detail] { layer?.addSublayer(l) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ i: Palette.Item) { item = i; setAccessibilityLabel(i.title); needsLayout = true }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        layer?.backgroundColor = on ? T.select : nil
        guard let item else { return }
        let img = item.isFolder ? Art.folder(20, scale) : Sym.image(item.symbol, 13, .medium, on ? T.accentText : T.second, scale: scale)
        if let img {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: (20 - w / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
        }
        detail.set(item.detail, Txt.small, T.third, width: bounds.width * 0.45, scale: scale)
        detail.place(bounds.width - 12 - detail.bounds.width, (bounds.height - detail.bounds.height) / 2)
        name.set(item.title, Txt.bodyMedium, T.text, width: bounds.width - 60 - detail.bounds.width, scale: scale)
        name.place(38, (bounds.height - name.bounds.height) / 2)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { onHover?() }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
