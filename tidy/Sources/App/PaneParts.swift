import AppKit

/// Filters under the search field.
final class ChipBar: Box {
    private let kinds: [(String, Set<Kind>)] = [
        ("Folders", [.folder]), ("Images", [.image]), ("Videos", [.video]), ("Audio", [.audio]),
        ("Documents", [.document, .pdf, .text, .sheet, .slides]), ("Code", [.code]), ("Archives", [.archive, .disk]), ("Apps", [.app]),
    ]
    private var chips: [SoftButton] = []
    private let here = SoftButton(title: "This folder"), mac = SoftButton(title: "This Mac")
    private var on: Int?
    var onPick: (() -> Void)?
    var onScope: ((Bool) -> Void)?
    var active: Set<Kind> { on.map { kinds[$0].1 } ?? [] }

    init() {
        super.init()
        for b in [here, mac] { addSubview(b) }
        here.action = { [weak self] in self?.scope(false) }
        mac.action = { [weak self] in self?.scope(true) }
        for (i, k) in kinds.enumerated() {
            let b = SoftButton(title: k.0) { [weak self] in
                guard let self else { return }
                self.on = self.on == i ? nil : i
                self.mark()
                self.onPick?()
            }
            chips.append(b)
            addSubview(b)
        }
        for b in chips + [here, mac] { b.layer?.cornerRadius = 11 }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func scope(_ all: Bool) { here.isOn = !all; mac.isOn = all; onScope?(all) }
    private func mark() { for (i, c) in chips.enumerated() { c.isOn = i == on } }
    func reset(folder: String, everywhere: Bool) {
        on = nil
        mark()
        here.title = "In " + (folder.count > 22 ? folder.prefix(20) + "…" : folder)
        here.isOn = !everywhere; mac.isOn = everywhere
        needsLayout = true
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 12
        for b in [here, mac] { b.frame = CGRect(x: x, y: 4, width: b.fitting + 2, height: 22); x += b.frame.width + 2 }
        x += 12
        for c in chips {
            let w = c.fitting + 2
            c.frame = CGRect(x: x, y: 4, width: w, height: 22)
            c.isHidden = x + w > bounds.width - 8
            x += w + 2
        }
    }
}

/// Count on the left, quick actions on the right when something is selected.
final class FooterView: Box {
    enum Action: CaseIterable { case look, rename, zip, unzip, share, shelf, trash }
    var onAction: ((Action) -> Void)?
    private let label = Label("", Txt.small, { T.second }), space = Label("", Txt.small, { T.third }), place = Label("", Txt.small, { T.third })
    private var buttons: [(Action, SoftButton)] = []
    private var count = 0, extract = false

    init() {
        super.init()
        addSubview(label)
        addSubview(space)
        addSubview(place)
        let spec: [(Action, String, String)] = [(.look, "eye", "Quick Look"), (.rename, "pencil", "Rename"), (.zip, "archivebox", "Compress"),
                                                (.unzip, "arrow.up.bin", "Extract"), (.share, "square.and.arrow.up", "Share"),
                                                (.shelf, "tray.and.arrow.down", "Keep on shelf"), (.trash, "trash", "Move to Trash")]
        for (a, s, tip) in spec {
            let b = SoftButton(s, tip: tip) { [weak self] in self?.onAction?(a) }
            b.symbolSize = 12
            b.isHidden = true
            buttons.append((a, b))
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// `where_` is the path of the selection, shown after its size.
    func set(_ text: String, free: Int64?, where_: String = "", selected: Int, extract: Bool) {
        label.text = text
        place.text = where_.isEmpty ? "" : "·  " + where_
        space.text = free.map { Format.bytes($0) + " free" } ?? ""
        let appear = count == 0 && selected > 0
        count = selected
        self.extract = extract
        needsLayout = true
        if appear {
            layoutSubtreeIfNeeded()
            for (i, b) in buttons.filter({ !$0.1.isHidden }).enumerated() {
                Motion.fade(b.1.layer, from: 0, to: 1, 0.14, delay: Double(i) * 0.012)
                Motion.slide(b.1.layer, from: CGPoint(x: 0, y: 6))
            }
        }
    }
    override func layout() {
        super.layout()
        var x = bounds.width - 8
        for (a, b) in buttons.reversed() {
            b.isHidden = count == 0 || (a == .unzip) && !extract || (a == .zip) && extract
            if b.isHidden { continue }
            x -= 26
            b.frame = CGRect(x: x, y: 3, width: 26, height: 24)
        }
        let room = max(20, (count > 0 ? x : bounds.width - 100) - 20), used = min(room, label.fitting)
        label.frame = CGRect(x: 14, y: 0, width: place.text.isEmpty ? room : used, height: bounds.height)
        place.isHidden = place.text.isEmpty || room - used < 60
        place.frame = CGRect(x: 14 + used + 6, y: 0, width: max(20, room - used - 6), height: bounds.height)
        let w = space.fitting
        space.isHidden = count > 0
        space.frame = CGRect(x: bounds.width - 14 - w, y: 0, width: w, height: bounds.height)
    }
}

final class EmptyView: Box {
    private let icon = Quiet(), title = Label("", .systemFont(ofSize: 14, weight: .semibold)), detail = Label("", Txt.body, { T.second })
    private let button = SoftButton(title: "")
    private var symbol = "tray"
    var onAction: (() -> Void)?
    init() {
        super.init()
        layer?.addSublayer(icon)
        for v in [title, detail] { v.centered = true; addSubview(v) }
        button.idleFill = { T.field }
        button.action = { [weak self] in self?.onAction?() }
        addSubview(button)
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ symbol: String, _ t: String, _ d: String, _ action: String?) {
        self.symbol = symbol
        title.text = t; detail.text = d
        button.title = action
        button.isHidden = action == nil
        needsLayout = true
    }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        let mid = bounds.height * 0.42
        if let img = Sym.image(symbol, 30, .light, T.third, scale: scale) {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: mid - 30 - h, width: w, height: h)
        }
        title.frame = CGRect(x: 20, y: mid - 14, width: bounds.width - 40, height: 20)
        detail.frame = CGRect(x: 20, y: mid + 8, width: bounds.width - 40, height: 18)
        let w = button.fitting + 12
        button.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: mid + 38, width: w, height: 26)
    }
    /// Clicks and drops outside the button belong to the file area underneath.
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self ? nil : h }
}

/// Folder columns side by side, each one a file list of its own.
final class ColumnsView: Box, ItemsHost {
    private struct Column { let path: String; let scroll: NSScrollView; let items: ItemsView }
    private weak var pane: PaneView?
    private let outer = NSScrollView(), content = Box()
    private var list: [Column] = []
    private let width: CGFloat = 212
    private(set) weak var focus: ItemsView?
    private var token = 0

    func repaint() { list.forEach { $0.items.repaint() } }

    init(pane: PaneView) {
        self.pane = pane
        super.init()
        outer.documentView = content
        outer.drawsBackground = false
        outer.hasHorizontalScroller = true
        outer.scrollerStyle = .overlay
        outer.autohidesScrollers = true
        addSubview(outer)
    }
    required init?(coder: NSCoder) { fatalError() }

    var selected: [Entry] { focus?.selected ?? [] }

    func show(_ path: String, _ entries: [Entry]) {
        if let first = list.first, first.path == path { first.items.show(entries, change: .live); refreshDeeper(); return }
        trim(to: 0)
        push(path, entries)
    }

    private func refreshDeeper() {
        guard let pane else { return }
        for c in list.dropFirst() {
            guard Paths.isDirectory(c.path), let e = try? Scan.list(c.path, hidden: Prefs.hidden) else { trim(to: list.firstIndex { $0.path == c.path } ?? 1); return }
            c.items.show(Sorter.sort(e, by: pane.order), change: .live)
        }
    }

    private func trim(to n: Int) {
        while list.count > n { list.removeLast().scroll.removeFromSuperview() }
    }

    private func push(_ path: String, _ entries: [Entry]) {
        let v = ItemsView(), s = NSScrollView()
        v.look = .columns
        v.folder = path
        v.host = self
        s.documentView = v
        s.drawsBackground = false
        s.hasVerticalScroller = true
        s.scrollerStyle = .overlay
        s.autohidesScrollers = true
        s.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)), name: NSView.boundsDidChangeNotification, object: s.contentView)
        content.addSubview(s)
        list.append(Column(path: path, scroll: s, items: v))
        arrange()
        v.show(entries)
        if list.count > 1 {
            Motion.fade(s.layer ?? v.layer, from: 0, to: 1, 0.16)
            Motion.slide(v.layer, from: CGPoint(x: -14, y: 0))
        } else { focus = v }
    }
    @objc private func moved(_ n: Notification) { list.first { $0.scroll.contentView === n.object as? NSView }?.items.tile() }

    private func arrange() {
        content.frame = CGRect(x: 0, y: 0, width: max(bounds.width, CGFloat(list.count) * width), height: bounds.height)
        for (i, c) in list.enumerated() {
            c.scroll.frame = CGRect(x: CGFloat(i) * width, y: 0, width: width, height: bounds.height)
            c.items.fit()
            c.items.tile()
        }
    }
    override func layout() { super.layout(); outer.frame = bounds; arrange() }

    func itemsSelected(_ v: ItemsView) {
        focus = v
        guard let i = list.firstIndex(where: { $0.items === v }), let pane else { return }
        pane.selectionChanged()
        let sel = v.selected
        guard sel.count == 1, let e = sel.first, e.isFolder else { trim(to: i + 1); mark(); arrange(); return }
        if i + 1 < list.count && list[i + 1].path == e.path { return }
        token += 1
        let t = token, order = pane.order, hidden = Prefs.hidden
        DispatchQueue.global(qos: .userInitiated).async {
            let entries = Sorter.sort((try? Scan.list(e.path, hidden: hidden)) ?? [], by: order)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == t, self.list.count > i, self.list[i].items === v else { return }
                self.trim(to: i + 1)
                self.push(e.path, entries)
                self.mark()
                self.content.scrollToVisible(CGRect(x: CGFloat(i + 1) * self.width, y: 0, width: self.width, height: 1))
            }
        }
    }
    /// Shows the trail of folders that led here.
    private func mark() {
        for (i, c) in list.enumerated() { c.items.openedPath = i + 1 < list.count ? list[i + 1].path : nil; c.items.active = c.items === focus; c.items.repaint() }
    }
    func itemsFocused(_ v: ItemsView) {
        focus = v
        mark()
        pane.map { $0.root?.focus($0) }
        pane?.selectionChanged()
    }
    func itemsKey(_ v: ItemsView, _ e: NSEvent) -> Bool {
        guard let i = list.firstIndex(where: { $0.items === v }) else { return false }
        if e.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            if e.keyCode == 124, i + 1 < list.count {
                let n = list[i + 1].items
                window?.makeFirstResponder(n)
                if n.selection.isEmpty && !n.entries.isEmpty { n.select(IndexSet(integer: 0), lead: 0) }
                return true
            }
            if e.keyCode == 123 { if i > 0 { v.deselect(); window?.makeFirstResponder(list[i - 1].items) }; return true }
        }
        return pane?.itemsKey(v, e) ?? false
    }
    func itemsOpen(_ v: ItemsView, _ e: [Entry]) { pane?.open(e) }
    func itemsMenu(_ v: ItemsView) -> NSMenu? { focus = v; return pane?.contextMenu() }
    func itemsRename(_ v: ItemsView, _ e: Entry, to n: String) { pane?.itemsRename(v, e, to: n) }
    func itemsDrop(_ i: NSDraggingInfo, into f: String, _ op: NSDragOperation) -> Bool { pane?.itemsDrop(i, into: f, op) ?? false }
    func itemsSpring(_ v: ItemsView, _ e: Entry) { if let i = v.entries.firstIndex(where: { $0.path == e.path }) { v.select(IndexSet(integer: i), lead: i) } }
    func itemsMeasured(_ e: Entry) -> Int64? { nil }
    func itemsSwipe(_ v: ItemsView, back: Bool) -> Bool { false }
}
