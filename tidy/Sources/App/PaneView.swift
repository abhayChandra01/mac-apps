import AppKit

struct PaneState: Codable {
    var path: String
    var look: Look = .list
    var order = SortOrder()
    var back: [String] = []
    var forward: [String] = []
    var selected: [String] = []
    var scroll: Double = 0
}

/// One folder on screen: path, files and status. A split tab shows two of these.
final class PaneView: Card, ItemsHost, NSMenuItemValidation {
    weak var root: RootView?
    private(set) var state = PaneState(path: NSHomeDirectory())
    private let backButton = SoftButton("chevron.left", tip: "Back"), forwardButton = SoftButton("chevron.right", tip: "Forward")
    private let pathBar = PathBar()
    private let looks = Segments(symbols: [("list.bullet", "List"), ("square.grid.2x2", "Grid"), ("rectangle.split.3x1", "Columns"), ("chart.bar.xaxis", "Biggest first")])
    private let more = SoftButton("arrow.up.arrow.down", tip: "Sort and view options")
    private let search = SoftField("Search. Try kind:pdf, >10mb or date:week", symbol: "magnifyingglass")
    private let closeSearch = SoftButton("xmark", tip: "Close search")
    private let chips = ChipBar()
    private let header = HeaderView()
    private let scroll = NSScrollView()
    let items = ItemsView()
    private var columns: ColumnsView?
    /// The Size view sorts on its own, biggest first, and leaves the folder's usual order alone.
    private var sizeUp = false
    private let empty = EmptyView()
    private let footer = FooterView()
    private var all: [Entry] = []
    private var watcher: Watcher?
    private var token = 0
    /// Names to select once the list arrives. Kept here because a change on disk can start a newer load in between.
    private var wanted: (path: String, names: Set<String>)?
    private var searching = false
    private var searcher: Searcher?
    private var everywhere = false
    private var hits: [Entry] = []
    private var sizeRefresh = false
    private var recent = false, comparing = false
    private var failure: FSError?
    private(set) var focused = true
    /// Softens the line where rows slide under the column titles.
    private let edge = CAGradientLayer()
    /// Lights up while a drag is about to land in this folder.
    private let glow = Quiet()

    override init() {
        super.init()
        scroll.documentView = items
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        items.host = self
        for v in [backButton, forwardButton, pathBar, looks, more, header, scroll, empty, footer] as [NSView] { addSubview(v) }
        for v in [search, closeSearch, chips] as [NSView] { v.isHidden = true; addSubview(v) }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(shelfChanged), name: Shelf.changed, object: nil)
        more.symbolSize = 11.5
        edge.actions = ["opacity": NSNull(), "colors": NSNull(), "bounds": NSNull(), "position": NSNull()]
        edge.startPoint = CGPoint(x: 0.5, y: 0)
        edge.endPoint = CGPoint(x: 0.5, y: 1)
        edge.opacity = 0
        edge.zPosition = 4
        glow.cornerRadius = 9
        glow.cornerCurve = .continuous
        glow.borderWidth = 1
        glow.opacity = 0
        glow.zPosition = 5
        layer?.addSublayer(edge)
        layer?.addSublayer(glow)
        backButton.action = { [weak self] in self?.goBack(nil) }
        forwardButton.action = { [weak self] in self?.goForward(nil) }
        pathBar.go = { [weak self] in self?.navigate($0) }
        pathBar.drop = { [weak self] in self?.itemsDrop($0, into: $1, $2) ?? false }
        pathBar.onTyped = { [weak self] in self?.typedPath($0) }
        looks.onPick = { [weak self] in self?.setLook(Look(rawValue: $0) ?? .list) }
        more.action = { [weak self] in self?.showOptions() }
        header.onSort = { [weak self] k in
            guard let self else { return }
            if self.order.key == k { self.sort(ascending: !self.order.ascending) } else if !self.sizing { self.sort(by: k) }
        }
        header.onResize = { [weak self] in self?.items.reconfigure() }
        search.onChange = { [weak self] _ in self?.runSearch() }
        search.onCancel = { [weak self] in self?.endSearch() }
        search.onSubmit = { [weak self] in self?.focusFiles(selectFirst: true) }
        search.onMove = { [weak self] d in if d > 0 { self?.focusFiles(selectFirst: true) } }
        closeSearch.action = { [weak self] in self?.endSearch() }
        chips.onPick = { [weak self] in self?.runSearch() }
        chips.onScope = { [weak self] in self?.everywhere = $0; self?.runSearch() }
        footer.onAction = { [weak self] in self?.footerAction($0) }
        empty.onAction = { [weak self] in self?.emptyAction() }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    override func layout() {
        super.layout()
        #if DRIVER
        Driver.layouts += 1
        #endif
        let w = bounds.width, bar: CGFloat = 40
        backButton.frame = CGRect(x: 8, y: 8, width: 24, height: 24)
        forwardButton.frame = CGRect(x: 32, y: 8, width: 24, height: 24)
        let narrow = w < 380
        looks.isHidden = narrow || searching
        more.title = searching || w < 540 ? nil : sizing ? order.key.directions[order.ascending ? 0 : 1] : order.key.title
        let wide = more.title == nil ? 26 : more.fitting + 4
        looks.frame = CGRect(x: w - 8 - wide - 4 - 116, y: 8, width: 116, height: 24)
        more.frame = CGRect(x: w - 8 - wide, y: 8, width: wide, height: 24)
        let right = narrow ? w - 38 : looks.frame.minX - 8
        pathBar.frame = CGRect(x: 60, y: 6, width: max(20, right - 60), height: 28)
        search.frame = CGRect(x: 60, y: 6, width: max(60, w - 60 - 66), height: 28)
        closeSearch.frame = CGRect(x: w - 62, y: 8, width: 26, height: 24)
        var y = bar
        chips.frame = CGRect(x: 0, y: y, width: w, height: 30)
        if searching { y += 32 }
        let list = state.look == .list || state.look == .size || searching
        header.isHidden = !list
        if list { header.frame = CGRect(x: 0, y: y, width: w, height: 22); y += 22 }
        let foot: CGFloat = 30
        let body = CGRect(x: 0, y: y, width: w, height: max(0, bounds.height - y - foot))
        scroll.frame = body
        scroll.tile()
        // Titles line up with the rows even when a mouse makes the scroll bar take up room.
        if list { header.frame.size.width = scroll.contentView.bounds.width }
        columns?.frame = body
        empty.frame = body
        footer.frame = CGRect(x: 0, y: bounds.height - foot, width: w, height: foot)
        edge.frame = CGRect(x: 0, y: body.minY, width: w, height: 12)
        glow.frame = body.insetBy(dx: 5, dy: 1)
        items.fit()
        items.tile()
        fadeEdge()
    }
    @objc private func resized() {
        guard !fitting else { return }
        fitting = true
        items.fit()
        items.tile()
        fitting = false
    }
    private var fitting = false
    @objc private func shelfChanged() { items.repaint(); columns?.repaint() }
    @objc private func scrolled() { items.tile(); fadeEdge() }
    private func fadeEdge() {
        let y = scroll.isHidden ? 0 : scroll.contentView.bounds.minY
        let o = Float(max(0, min(1, y / 14)))
        if edge.opacity != o { edge.opacity = o }
    }
    override func applyTheme() {
        super.applyTheme()
        edge.colors = [T.sheet, T.sheet.copy(alpha: 0) ?? T.sheet]
        glow.backgroundColor = T.accent.withAlphaComponent(T.dark ? 0.1 : 0.06).cgColor
        glow.borderColor = T.accent.withAlphaComponent(0.32).cgColor
    }
    func itemsDropHover(_ v: ItemsView, _ on: Bool) {
        let o: Float = on ? 1 : 0
        guard glow.opacity != o else { return }
        glow.opacity = o
        Motion.fade(glow, from: 1 - o, to: o, 0.16)
    }
    func itemsSwipe(_ v: ItemsView, back: Bool) -> Bool {
        guard back ? !state.back.isEmpty : !state.forward.isEmpty else { return false }
        if back { goBack(nil) } else { goForward(nil) }
        return true
    }
    func itemsZoom(_ v: ItemsView, _ size: Double) {
        Prefs.gridSize = size
        root?.panes.forEach { $0.items.show($0.items.entries, change: .layout) }
    }

    func setFocused(_ f: Bool, split: Bool) {
        focused = f
        items.active = f
        // In a split, the resting pane steps back slightly.
        Motion.views(0.2) { self.animator().alphaValue = f || !split ? 1 : 0.82 }
    }

    // MARK: State

    var snapshot: PaneState {
        var s = state
        s.selected = items.selected.prefix(200).map(\.name)
        s.scroll = scroll.contentView.bounds.minY
        return s
    }

    func restore(_ s: PaneState) {
        if searching { endSearch(reload: false) }
        state = s
        looks.selected = s.look.rawValue
        load(change: .none, select: s.selected, scrollTo: s.scroll)
    }

    var folder: String { state.path }
    var folderURL: URL { URL(fileURLWithPath: state.path) }

    func navigate(_ path: String, select: [String] = [], change: ItemsView.Change = .enter) {
        var isDir = Paths.isDirectory(path), target = path, pick = select
        if !isDir && Paths.exists(path) { target = Paths.parent(path); pick = [Paths.name(path)]; isDir = true }
        guard isDir else { Ops.shared.toast("That folder doesn't exist.", symbol: "questionmark.folder"); return }
        if searching { endSearch(reload: false) }
        if target != state.path {
            state.back.append(state.path)
            if state.back.count > 60 { state.back.removeFirst() }
            state.forward = []
        }
        state.path = target
        let up = Paths.isInside(state.back.last ?? "", target)
        load(change: up ? .back : change, select: pick)
        Recents.visit(target)
    }

    private func typedPath(_ p: String) {
        window?.makeFirstResponder(items)
        if !p.isEmpty { navigate(p) }
    }

    @objc func goBack(_ s: Any?) {
        guard let p = state.back.popLast() else { return }
        let from = state.path
        state.forward.append(from)
        state.path = p
        if searching { endSearch(reload: false) }
        load(change: .back, select: Paths.parent(from) == p ? [Paths.name(from)] : [])
    }
    @objc func goForward(_ s: Any?) {
        guard let p = state.forward.popLast() else { return }
        state.back.append(state.path)
        state.path = p
        if searching { endSearch(reload: false) }
        load(change: .enter)
    }
    @objc func goUp(_ s: Any?) {
        guard state.path != "/" else { return }
        navigate(Paths.parent(state.path), select: [Paths.name(state.path)], change: .back)
    }
    @objc func goHome(_ s: Any?) { navigate(NSHomeDirectory()) }
    @objc func goToFolder(_ s: Any?) { pathBar.edit() }
    @objc func reload(_ s: Any?) { Sizes.shared.forget(under: state.path); load(change: .live) }

    /// Reads the folder off the main thread, then shows it.
    private func load(change: ItemsView.Change, select: [String] = [], scrollTo: Double? = nil) {
        token += 1
        let t = token, path = state.path, hidden = Prefs.hidden, order = self.order, known = Sizes.shared.known
        if !select.isEmpty { wanted = (path, Set(select)) } else if wanted?.path != path { wanted = nil }
        let isNew = items.folder != path
        if isNew || watcher == nil {
            watcher = Watcher(path) { [weak self] in MainActor.assumeIsolated { self?.diskChanged() } }
            Sizes.shared.stop(for: self)
        }
        pathBar.path = path
        backButton.enabled = !state.back.isEmpty
        forwardButton.enabled = !state.forward.isEmpty
        root?.paneMoved(self)
        // Loaded again once the question at the start is answered.
        if Access.asking && Access.isPrivate(path) { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var list: [Entry] = [], problem: FSError?
            do { list = Sorter.sort(try Scan.list(path, hidden: hidden), by: order, folderSizes: known) } catch { problem = error as? FSError }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == t else { return }
                self.items.folder = path
                self.failure = problem
                self.all = list
                if isNew { self.items.deselect(); self.scroll.contentView.scroll(to: .zero) }
                let names = self.wanted?.names
                self.wanted = nil
                if self.searching { return }
                self.present(change)
                if let names { self.items.select(names: names, reveal: scrollTo == nil) }
                if let y = scrollTo, y > 0 { self.items.scroll(NSPoint(x: 0, y: y)); self.items.tile() }
                self.measureFolders()
                Memory.tidy()
            }
        }
    }

    private func present(_ change: ItemsView.Change) {
        items.showLocation = searching
        items.look = searching ? .list : state.look == .grid || sizing ? state.look : .list
        items.grouping = recent ? SortOrder(key: .modified, ascending: false) : comparing || sizing || state.look == .columns && !searching ? nil : order
        items.dateKey = order.key.isDate ? order.key : .modified
        header.locationTitle = searching
        header.sizes = sizing
        header.order = order
        let shown = searching ? hits : all
        let special = !searching && state.look == .columns
        scroll.isHidden = special
        if !special { items.show(shown, change: change) }
        if !searching && state.look == .columns {
            if columns == nil { let c = ColumnsView(pane: self); addSubview(c, positioned: .below, relativeTo: empty); columns = c }
            columns?.show(state.path, all)
        } else { columns?.removeFromSuperview(); columns = nil }
        if special && !items.entries.isEmpty { items.show([]) }
        updateCut()
        updateEmpty()
        updateFooter()
        needsLayout = true
    }

    private func updateEmpty() {
        let none = searching ? hits.isEmpty && search.text.count + chips.active.count > 0 : all.isEmpty
        empty.isHidden = !none
        guard none else { return }
        if searching {
            empty.set("magnifyingglass", searcher == nil ? "No matches" : "Searching…", everywhere ? "Nothing on this Mac has that name." : "Nothing in this folder or below it.", nil)
        } else if let f = failure {
            empty.set("lock", f.isPermission ? "Tidy needs your permission" : "Can't open this folder",
                      f.isPermission ? "macOS keeps this folder private until you allow it." : f.message, f.isPermission ? "Open Privacy Settings" : nil)
        } else if state.path == NSHomeDirectory() + "/.Trash" {
            empty.set("trash", "Trash is empty", "", nil)
        } else {
            empty.set("tray", "Nothing here yet", "Drop files here, or start with a new folder.", "New Folder")
        }
    }
    private func emptyAction() {
        if failure?.isPermission == true {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        } else { newFolder(nil) }
    }

    private func diskChanged() {
        if items.isRenaming { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.diskChanged() }; return }
        load(change: .live)
    }

    // MARK: Looks and sorting

    func setLook(_ l: Look) {
        guard l != state.look else { return }
        state.look = l
        looks.selected = l.rawValue
        let picked = Set(current.map(\.name))
        // Columns have no dividers and the Size view has its own order.
        all = Sorter.sort(all, by: order, folderSizes: Sizes.shared.known)
        present(.layout)
        if !picked.isEmpty && l != .columns { items.select(names: picked) }
        measureFolders()
        root?.changed()
        window?.makeFirstResponder(l == .columns ? columns?.focus : items)
    }
    func setOrder(_ o: SortOrder) {
        state.order = o
        comparing = false
        rearrange()
    }
    /// What the files on screen are sorted by.
    var order: SortOrder {
        if searching { return state.order }
        if state.look == .size { return SortOrder(key: .size, ascending: sizeUp, foldersFirst: false, grouped: false) }
        var o = state.order
        if state.look == .columns { o.grouped = false }
        return o
    }
    private var sizing: Bool { state.look == .size && !searching }
    /// Picking a sorting in the Size view goes back to the list, where it applies.
    func sort(by k: SortKey) {
        if sizing { if k == .size { return }; setLook(.list) }
        var o = state.order
        if o.key == k { return }
        o.key = k
        o.ascending = k.startsAscending
        setOrder(o)
    }
    func sort(ascending up: Bool) {
        if sizing { sizeUp = up; rearrange(); return }
        var o = state.order
        o.ascending = up
        setOrder(o)
    }
    private func rearrange() {
        let known = Sizes.shared.known
        all = Sorter.sort(all, by: order, folderSizes: known)
        if searching && !recent { hits = Sorter.sort(hits, by: order, folderSizes: known) }
        present(.live)
        measureFolders()
        root?.changed()
    }
    @objc func lookList(_ s: Any?) { setLook(.list) }
    @objc func lookGrid(_ s: Any?) { setLook(.grid) }
    @objc func lookColumns(_ s: Any?) { setLook(.columns) }
    @objc func lookSize(_ s: Any?) { setLook(.size) }
    @objc func sortBy(_ s: NSMenuItem) {
        guard let k = (s.representedObject as? String).flatMap(SortKey.init) else { return }
        sort(by: k)
    }
    @objc func toggleGrouped(_ s: Any?) { var o = state.order; o.grouped.toggle(); setOrder(o) }
    @objc func toggleFoldersFirst(_ s: Any?) { var o = state.order; o.foldersFirst.toggle(); setOrder(o) }
    @objc func biggerIcons(_ s: Any?) { iconStep(16) }
    @objc func smallerIcons(_ s: Any?) { iconStep(-16) }
    private func iconStep(_ d: Double) {
        Prefs.gridSize = max(40, min(168, Prefs.gridSize + d))
        root?.panes.forEach { $0.items.show($0.items.entries, change: .layout) }
    }

    /// The button names the current sorting, and opens the panel that changes it.
    private func showOptions() { root?.focus(self); root?.window_?.show(SortPanel(self, from: more)) }

    private func measureFolders() {
        // Sorting by size means little without the folders, so they are measured then too.
        guard !Access.asking, !searching, state.look != .columns, order.key == .size || Prefs.folderSizes && state.look == .list else { return }
        Sizes.shared.want(all.filter { $0.size < 0 && !$0.isLink }.map(\.path), for: self) { [weak self] in self?.sizesArrived() }
    }
    /// Results come in bursts, so they are shown a few times a second at most.
    private func sizesArrived() {
        guard !sizeRefresh else { return }
        sizeRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.sizeRefresh = false
            if self.order.key == .size && self.state.look != .columns && !self.searching {
                self.all = Sorter.sort(self.all, by: self.order, folderSizes: Sizes.shared.known)
                self.items.show(self.all, change: .live)
            } else { self.items.measuredChanged() }
            self.updateFooter()
        }
    }
    func itemsMeasured(_ e: Entry) -> Int64? { Prefs.folderSizes || order.key == .size ? Sizes.shared.known[e.path] : nil }

    func prefsChanged() { load(change: .live); needsLayout = true }

    // MARK: Search

    @objc func find(_ s: Any?) {
        if searching { window?.makeFirstResponder(search.field); return }
        searching = true
        // The list may have been in the Size view's order.
        if state.look == .size || state.look == .columns { all = Sorter.sort(all, by: order, folderSizes: Sizes.shared.known) }
        hits = all
        for v in [search, closeSearch, chips] as [NSView] { v.isHidden = false; Motion.fade(v.layer, from: 0, to: 1, 0.16) }
        pathBar.isHidden = true
        chips.reset(folder: PathBar.title(state.path), everywhere: everywhere)
        present(.live)
        layoutSubtreeIfNeeded()
        Motion.slide(chips.layer, from: CGPoint(x: 0, y: -8))
        window?.makeFirstResponder(search.field)
    }
    func search(_ text: String) { find(nil); search.text = text; runSearch() }

    private func endSearch(reload: Bool = true) {
        guard searching else { return }
        searcher?.cancel(); searcher = nil
        searching = false
        everywhere = false
        recent = false; comparing = false
        search.text = ""
        search.field.placeholderString = "Search. Try kind:pdf, >10mb or date:week"
        for v in [search, closeSearch, chips] as [NSView] { v.isHidden = true }
        pathBar.isHidden = false
        hits = []
        root?.sidebar.mark(state.path)
        if reload { load(change: .live); window?.makeFirstResponder(items) }
    }

    private func runSearch() {
        searcher?.cancel()
        searcher = nil
        comparing = false
        var q = Query(search.text)
        q.kinds.formUnion(chips.active)
        if q.isEmpty && !everywhere { hits = all; present(.none); return }
        // This folder answers at once; deeper folders stream in behind it.
        let order = state.order
        func ranked(_ list: [Entry]) -> [Entry] {
            if recent { return newest(list) }
            guard !q.terms.isEmpty, order == SortOrder() else { return Sorter.sort(list, by: order) }
            var scored: [(entry: Entry, score: Int)] = list.map { ($0, q.score($0) ?? 0) }
            scored.sort { $0.score != $1.score ? $0.score > $1.score : Sorter.natural($0.entry.name, $1.entry.name) < 0 }
            return scored.map(\.entry)
        }
        hits = everywhere ? [] : ranked(all.filter { q.score($0) != nil })
        if q.isEmpty { present(.none); return }
        let s = Searcher(root: everywhere ? "/" : state.path, limit: recent ? .max : 5000)
        if recent { s.skip = ["node_modules", "Library", "DerivedData"] }
        searcher = s
        present(.none)
        let newestOnly = recent
        let own = everywhere || recent ? Set<String>() : Set(hits.map(\.path)), hidden = Prefs.hidden
        let lock = NSLock()
        var found: [Entry] = [], scheduled = false
        func flush() {
            lock.lock()
            let now = found
            scheduled = false
            lock.unlock()
            guard self.searcher === s else { return }
            hits = ranked((everywhere || recent ? [] : hits.filter { own.contains($0.path) }) + now)
            present(.none)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.12) {
            if s.isCancelled { return }
            s.run(q, hidden: hidden) { batch in
                lock.lock()
                found.append(contentsOf: batch.filter { !own.contains($0.path) })
                // Only the newest files are shown, so the rest needn't stay in memory.
                if newestOnly && found.count > 900 { found = newest(found) }
                let go = !scheduled
                scheduled = true
                lock.unlock()
                if go { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { flush() } }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searcher === s else { return }
                flush()
                self.searcher = nil
                found = []
                Memory.tidy()
                self.updateEmpty()
                self.updateFooter()
            }
        }
    }

    /// Lists files with identical contents and preselects every copy except the oldest.
    @objc func findDuplicates(_ s: Any?) {
        let dir = state.path
        find(nil)
        searcher?.cancel()
        let job = Searcher(root: dir)
        searcher = job
        comparing = true
        hits = []
        search.text = ""
        search.field.placeholderString = "Files with identical contents"
        present(.none)
        empty.isHidden = false
        empty.set("square.on.square", "Comparing files…", "Only files of the same size are read.", nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let groups = Duplicates.find(in: dir, cancelled: { job.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searcher === job else { return }
                self.searcher = nil
                self.hits = groups.flatMap { $0 }
                self.present(.none)
                if groups.isEmpty { self.empty.isHidden = false; self.empty.set("checkmark.circle", "No duplicates", "Every file here is one of a kind.", nil); return }
                let originals = Set(groups.map { $0[0].path })
                self.items.select(IndexSet(self.hits.indices.filter { !originals.contains(self.hits[$0].path) }))
                let extra = groups.reduce(Int64(0)) { $0 + $1[0].size * Int64($1.count - 1) }
                Ops.shared.toast("The extra copies are selected. Moving them to Trash frees \(Format.bytes(extra)).", symbol: "square.on.square", time: 8)
                self.window?.makeFirstResponder(self.items)
            }
        }
    }
    /// Files changed in the last week, anywhere in the home folder.
    @objc func showRecent(_ s: Any?) {
        if state.path != NSHomeDirectory() { navigate(NSHomeDirectory()) }
        recent = true
        search("date:week")
        root?.sidebar.mark(Places.recent)
    }

    private func focusFiles(selectFirst: Bool) {
        window?.makeFirstResponder(items)
        if selectFirst && items.selection.isEmpty && !items.entries.isEmpty { items.select(IndexSet(integer: 0), lead: 0) }
    }

    // MARK: Footer

    /// What commands act on, whichever layout is showing.
    var current: [Entry] {
        if !searching, let c = columns { return c.selected }
        return items.selected
    }

    func updateFooter() {
        let sel = current
        let list = searching ? hits : all
        let known = Sizes.shared.known
        if sel.isEmpty {
            var t = Format.count(list.count, searching ? "result" : "item")
            if searching && searcher != nil { t += " so far" }
            if order.key == .size && !searching && items.total > 0 { t += "  ·  " + Format.bytes(items.total) + (items.counting ? " so far" : "") }
            footer.set(t, free: searching ? nil : FileJob.freeSpace(state.path), selected: 0, extract: false)
        } else {
            let bytes = sel.reduce(Int64(0)) { $0 + max(0, $1.size < 0 ? known[$1.path] ?? 0 : $1.size) }
            footer.set("\(sel.count.formatted()) selected" + (bytes > 0 ? "  ·  " + Format.bytes(bytes) : ""), free: nil, where_: trail(sel), selected: sel.count, extract: sel.allSatisfy(FileActions.canExtract))
        }
    }
    /// Where the selection is, from a folder people know. Several files show the folder they share.
    private func trail(_ sel: [Entry]) -> String {
        if sel.count == 1 { return Format.trail(sel[0].path) }
        return Set(sel.map(\.parent)).count == 1 ? Format.trail(sel[0].parent) : ""
    }
    private func footerAction(_ a: FooterView.Action) {
        switch a {
        case .look: quickLook(nil)
        case .rename: rename(nil)
        case .zip: compress(nil)
        case .unzip: extract(nil)
        case .share: share(nil)
        case .shelf: addToShelf(nil)
        case .trash: moveToTrash(nil)
        }
    }

    // MARK: ItemsHost

    func itemsOpen(_ v: ItemsView, _ list: [Entry]) { open(list) }
    func itemsSelected(_ v: ItemsView) { selectionChanged() }
    func selectionChanged() {
        updateFooter()
        root?.selectionChanged(self)
        refreshPreview()
    }
    func itemsFocused(_ v: ItemsView) { root?.focus(self) }
    func itemsSpring(_ v: ItemsView, _ e: Entry) { navigate(e.path) }
    func itemsKey(_ v: ItemsView, _ e: NSEvent) -> Bool {
        let plain = e.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch e.keyCode {
        case 49 where plain: quickLook(nil); return true
        case 48 where plain && root?.panes.count == 2: root?.focusOther(); return true
        case 51 where plain && searching == false: goBack(nil); return true
        case 53 where searching: endSearch(); return true
        default: return false
        }
    }
    func itemsMenu(_ v: ItemsView) -> NSMenu? { contextMenu() }

    func itemsRename(_ v: ItemsView, _ e: Entry, to name: String) {
        Ops.shared.quick("Rename") { let r = try FileActions.rename(e.path, to: name); return ([r.path], r.undo) } done: { [weak self] paths in
            self?.load(change: .live, select: paths.map(Paths.name))
        }
    }

    func itemsDrop(_ info: NSDraggingInfo, into dir: String, _ op: NSDragOperation) -> Bool {
        let paths = Drag.list(info)
        if paths.isEmpty {
            let promises = info.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
            let q = OperationQueue()
            for p in promises { p.receivePromisedFiles(atDestination: URL(fileURLWithPath: dir), options: [:], operationQueue: q) { _, _ in } }
            return !promises.isEmpty
        }
        transfer(op == .copy ? .copy : .move, paths, to: dir)
        return true
    }

    func transfer(_ mode: FileJob.Mode, _ paths: [String], to dir: String) {
        Ops.shared.transfer(mode, paths, to: dir) { [weak self] results in
            guard let self, dir == self.state.path, !results.isEmpty else { return }
            self.load(change: .live, select: results.map(Paths.name))
        }
    }

    // MARK: Opening

    func open(_ list: [Entry]) {
        if let f = list.first, list.count == 1, f.isFolder { navigate(f.path); return }
        for e in list {
            if e.isFolder { root?.window_?.newTab(at: e.path, background: true) } else { NSWorkspace.shared.open(e.url) }
        }
    }
    @objc func openSelection(_ s: Any?) { open(current) }
    @objc func openInNewTab(_ s: Any?) { for e in current where e.isFolder { root?.window_?.newTab(at: e.path, background: false) } }
    @objc func openInOtherPane(_ s: Any?) { if let e = current.first, e.isFolder { root?.openBeside(e.path) } }
    @objc func openWith(_ s: NSMenuItem) {
        guard let app = s.representedObject as? URL else { return }
        NSWorkspace.shared.open(current.map(\.url), withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc func openTerminal(_ s: Any?) {
        let dir = current.count == 1 && current[0].isFolder ? current[0].path : state.path
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: dir)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc func revealOriginal(_ s: Any?) { if let e = current.first { let p = Paths.real(e.path); navigate(Paths.parent(p), select: [Paths.name(p)]) } }

    // MARK: Creating and editing

    private func made(_ paths: [String]) { load(change: .live, select: paths.map(Paths.name)); renameSoon(paths) }
    /// New items open their name for editing straight away.
    private func renameSoon(_ paths: [String]) {
        guard paths.count == 1, state.look == .list || state.look == .grid else { return }
        let name = Paths.name(paths[0])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, let i = self.items.entries.firstIndex(where: { $0.name == name }) else { return }
            self.items.beginRename(i)
        }
    }
    @objc func newFolder(_ s: Any?) {
        let dir = state.path
        Ops.shared.quick("New Folder", toast: false) { let r = try FileActions.makeFolder(in: dir); return ([r.path], r.undo) } done: { [weak self] in self?.made($0) }
    }
    @objc func newFile(_ s: Any?) {
        let dir = state.path
        Ops.shared.quick("New File", toast: false) { let r = try FileActions.makeFile(in: dir); return ([r.path], r.undo) } done: { [weak self] in self?.made($0) }
    }
    @objc func newFolderWithSelection(_ s: Any?) {
        let dir = state.path, paths = current.map(\.path)
        guard !paths.isEmpty else { newFolder(s); return }
        Ops.shared.quick("New Folder with Selection", toast: false) {
            let r = try FileActions.makeFolder(in: dir)
            let job = FileJob(.move, paths, to: r.path)
            job.run()
            if let e = job.errors.first { throw FSError(e) }
            return ([r.path], UndoRecord(title: "New Folder with Selection", steps: r.undo.steps + job.steps))
        } done: { [weak self] in self?.made($0) }
    }
    @objc func rename(_ s: Any?) {
        let list = current
        if list.count > 1 { root?.window_?.show(RenameSheet(list) { [weak self] names in self?.load(change: .live, select: names) }); return }
        guard let e = list.first else { return }
        if state.look == .columns { setLook(.list) }
        if let i = items.entries.firstIndex(where: { $0.path == e.path }) { items.beginRename(i) }
    }
    @objc func duplicate(_ s: Any?) {
        let paths = current.map(\.path)
        if let f = paths.first { transfer(.copy, paths, to: Paths.parent(f)) }
    }
    @objc func moveToTrash(_ s: Any?) {
        let paths = current.map(\.path)
        guard !paths.isEmpty else { return }
        let next = items.selection.first
        Ops.shared.trash(paths) { [weak self] in
            guard let self else { return }
            self.load(change: .live)
            // Keep the keyboard where it was, on the file that moved up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if let n = next, self.items.selection.isEmpty, !self.items.entries.isEmpty, !self.searching {
                    let i = min(n, self.items.entries.count - 1)
                    self.items.select(IndexSet(integer: i), lead: i)
                }
            }
        }
    }
    @objc func deleteNow(_ s: Any?) {
        let list = current
        guard !list.isEmpty else { return }
        let what = list.count == 1 ? "“\(list[0].name)”" : Format.count(list.count, "item")
        root?.window_?.show(ConfirmSheet("Delete \(what) for good?", "This skips the Trash and can't be undone.", button: "Delete") {
            Ops.shared.quick("Delete", toast: false) {
                try FileActions.delete(list.map(\.path))
                return ([], nil)
            } done: { [weak self] _ in self?.load(change: .live) }
        })
    }
    @objc func compress(_ s: Any?) {
        let paths = current.map(\.path)
        guard !paths.isEmpty else { return }
        Ops.shared.quick("Compress", busy: "Compressing \(Format.count(paths.count, "item"))") { let r = try FileActions.compress(paths); return ([r.path], r.undo) } done: { [weak self] in
            self?.load(change: .live, select: $0.map(Paths.name))
        }
    }
    @objc func extract(_ s: Any?) {
        for e in current where FileActions.canExtract(e) {
            Ops.shared.quick("Extract", busy: "Extracting \(e.name)") { let r = try FileActions.extract(e.path); return ([r.path], r.undo) } done: { [weak self] in
                self?.load(change: .live, select: $0.map(Paths.name))
            }
        }
    }
    @objc func toggleTag(_ s: NSMenuItem) {
        guard let t = s.representedObject as? String else { return }
        Tags.toggle(t, current.map(\.path))
        items.refreshTags()
        root?.selectionChanged(self)
    }
    @objc func share(_ s: Any?) {
        let urls = current.map(\.url)
        guard !urls.isEmpty else { return }
        NSSharingServicePicker(items: urls).show(relativeTo: footer.bounds, of: footer, preferredEdge: .minY)
    }
    @objc func addToShelf(_ s: Any?) { Shelf.shared.add(current.map(\.path)); root?.showShelf() }
    @objc func addPin(_ s: Any?) { Places.pin(current.filter(\.isFolder).map(\.path)) }
    @objc func setWallpaper(_ s: Any?) {
        guard let e = current.first, e.kind == .image, let screen = window?.screen else { return }
        do { try NSWorkspace.shared.setDesktopImageURL(e.url, for: screen, options: [:]) } catch { Ops.shared.toast(error.localizedDescription, symbol: "exclamationmark.triangle") }
    }

    /// Selects what a conversion made, unless the person has moved on to another folder.
    func showMade(_ paths: [String]) {
        if searching || paths.contains(where: { Paths.parent($0) == state.path }) { load(change: .live, select: paths.map(Paths.name)) }
    }
    @objc func emptyTrash(_ s: Any?) {
        let trash = NSHomeDirectory() + "/.Trash"
        guard let list = try? Scan.list(trash, hidden: true) else {
            Ops.shared.toast("Allow Full Disk Access for Tidy in Privacy Settings to manage the Trash.", symbol: "lock", time: 6); return
        }
        guard !list.isEmpty else { Ops.shared.toast("Trash is already empty", symbol: "trash"); return }
        root?.window_?.show(ConfirmSheet("Empty the Trash?", "\(Format.count(list.count, "item")) will be gone for good.", button: "Empty Trash") {
            Ops.shared.quick("Empty Trash", toast: false, busy: "Emptying Trash") {
                try FileActions.delete(list.map(\.path))
                return ([], nil)
            } done: { [weak self] _ in self?.load(change: .live) }
        })
    }

    // MARK: Clipboard

    @objc func cut(_ s: Any?) { putOnClipboard(cutting: true) }
    @objc func copy(_ s: Any?) { putOnClipboard(cutting: false) }
    private func putOnClipboard(cutting: Bool) {
        let list = current
        guard !list.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(list.map { $0.url as NSURL })
        Clip.cut = cutting ? Set(list.map(\.path)) : []
        Clip.stamp = pb.changeCount
        root?.window_?.everyPane { $0.updateCut() }
        Ops.shared.toast("\(cutting ? "Cut" : "Copied") \(list.count == 1 ? list[0].name : Format.count(list.count, "item"))", symbol: cutting ? "scissors" : "doc.on.doc", time: 1.6)
    }
    func updateCut() { items.cut = Clip.live; items.repaint() }
    @objc func paste(_ s: Any?) { paste(moving: !Clip.live.isEmpty) }
    @objc func pasteMoving(_ s: Any?) { paste(moving: true) }
    private func paste(moving: Bool) {
        let pb = NSPasteboard.general, dir = state.path
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            transfer(moving ? .move : .copy, urls.map(\.path), to: dir)
            if moving { Clip.cut = []; pb.clearContents(); root?.window_?.everyPane { $0.updateCut() } }
            return
        }
        // Anything else on the clipboard becomes a file.
        var file: (String, Data)?
        if let d = pb.data(forType: .png) { file = ("Pasted image.png", d) }
        else if let t = pb.data(forType: .tiff), let d = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { file = ("Pasted image.png", d) }
        else if let t = pb.string(forType: .string), !t.isEmpty { file = ("Pasted text.txt", Data(t.utf8)) }
        guard let (name, data) = file else { return }
        Ops.shared.quick("Paste") { let r = try FileActions.makeFile(in: dir, name: name, contents: data); return ([r.path], r.undo) } done: { [weak self] in
            self?.load(change: .live, select: $0.map(Paths.name))
        }
    }
    @objc func copyPath(_ s: Any?) {
        let list = current.isEmpty ? [state.path] : current.map(\.path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(list.joined(separator: "\n"), forType: .string)
        Ops.shared.toast("Path copied", symbol: "link", time: 1.6)
    }

    // MARK: Menu

    func contextMenu() -> NSMenu {
        let m = NSMenu(), sel = current
        m.autoenablesItems = true
        @discardableResult func add(_ t: String, _ a: Selector, _ symbol: String? = nil, key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = m.addItem(withTitle: t, action: a, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return i
        }
        if sel.isEmpty {
            add("New Folder", #selector(newFolder(_:)), "folder.badge.plus")
            add("New File", #selector(newFile(_:)), "doc.badge.plus")
            add("Paste", #selector(paste(_:)), "doc.on.clipboard")
            m.addItem(.separator())
            add("Copy Folder Path", #selector(copyPath(_:)), "link")
            add("Open in Terminal", #selector(openTerminal(_:)), "terminal")
            add("Find Duplicates", #selector(findDuplicates(_:)), "square.on.square")
            if state.path.hasSuffix("/.Trash") { add("Empty Trash…", #selector(emptyTrash(_:)), "trash") }
            return m
        }
        let one = sel.count == 1 ? sel[0] : nil
        add("Open", #selector(openSelection(_:)), "arrow.up.forward.square")
        if sel.contains(where: \.isFolder) {
            add("Open in New Tab", #selector(openInNewTab(_:)), "plus.rectangle.on.rectangle")
            if one != nil { add("Open Beside", #selector(openInOtherPane(_:)), "rectangle.split.2x1") }
        } else if let first = sel.first {
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: first.url).prefix(12)
            if !apps.isEmpty {
                let sub = NSMenu()
                for a in apps {
                    let i = sub.addItem(withTitle: a.deletingPathExtension().lastPathComponent, action: #selector(openWith(_:)), keyEquivalent: "")
                    i.representedObject = a
                    let img = NSWorkspace.shared.icon(forFile: a.path)
                    img.size = NSSize(width: 16, height: 16)
                    i.image = img
                }
                add("Open With", #selector(openWith(_:)), "square.grid.2x2").submenu = sub
            }
        }
        add("Quick Look", #selector(quickLook(_:)), "eye")
        m.addItem(.separator())
        addConversions(to: m, sel)
        add("Cut", #selector(cut(_:)), "scissors")
        add("Copy", #selector(copy(_:)), "doc.on.doc")
        add("Copy Path", #selector(copyPath(_:)), "link")
        add("Duplicate", #selector(duplicate(_:)), "plus.square.on.square")
        m.addItem(.separator())
        add(sel.count > 1 ? "Rename \(sel.count) Items…" : "Rename", #selector(rename(_:)), "pencil")
        if sel.allSatisfy(FileActions.canExtract) { add("Extract Here", #selector(extract(_:)), "arrow.up.bin") }
        add("Compress", #selector(compress(_:)), "archivebox")
        add("New Folder with Selection", #selector(newFolderWithSelection(_:)), "folder.badge.plus")
        add("Keep on Shelf", #selector(addToShelf(_:)), "tray.and.arrow.down")
        if sel.allSatisfy(\.isFolder) { add("Pin to Sidebar", #selector(addPin(_:)), "pin") }
        if one?.isLink == true { add("Show Original", #selector(revealOriginal(_:)), "arrow.turn.down.right") }
        if sel.allSatisfy({ Conversions.pictures.contains($0.ext) || $0.ext == "pdf" }) {
            let sub = NSMenu()
            if sel.allSatisfy({ Conversions.pictures.contains($0.ext) }) {
                for (n, t) in ["Half Size", "Rotate Right"].enumerated() { sub.addItem(withTitle: t, action: #selector(pictureJob(_:)), keyEquivalent: "").tag = n }
            }
            if sel.count > 1 { sub.addItem(withTitle: "Combine into PDF", action: #selector(combinePDF(_:)), keyEquivalent: "") }
            if sub.numberOfItems > 0 { add("Quick Actions", #selector(pictureJob(_:)), "wand.and.stars").submenu = sub }
        }
        if one?.kind == .image { add("Set as Wallpaper", #selector(setWallpaper(_:)), "photo.on.rectangle") }
        let tags = NSMenu()
        let has = sel.map { Set(Tags.read($0.path)) }
        for (n, t) in Tags.names.enumerated() {
            let i = tags.addItem(withTitle: t, action: #selector(toggleTag(_:)), keyEquivalent: "")
            i.representedObject = t
            i.state = has.allSatisfy { $0.contains(t) } ? .on : .off
            i.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
                NSColor(cgColor: Tags.color(n))?.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        add("Tags", #selector(toggleTag(_:)), "tag").submenu = tags
        add("Share…", #selector(share(_:)), "square.and.arrow.up")
        m.addItem(.separator())
        add("Move to Trash", #selector(moveToTrash(_:)), "trash")
        return m
    }

    /// Commands that act on the selected files.
    static let onFiles: Set<Selector> = [
        #selector(openSelection(_:)), #selector(openInNewTab(_:)), #selector(openInOtherPane(_:)), #selector(rename(_:)), #selector(duplicate(_:)),
        #selector(cut(_:)), #selector(copy(_:)), #selector(moveToTrash(_:)), #selector(deleteNow(_:)), #selector(compress(_:)), #selector(share(_:)),
        #selector(addToShelf(_:)), #selector(quickLook(_:)), #selector(newFolderWithSelection(_:)), #selector(extract(_:)),
        #selector(convertToPDF(_:)), #selector(convertTo(_:)), #selector(convertAndEdit(_:)),
    ]

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        let n = current.count
        switch i.action {
        case #selector(goBack(_:)): return !state.back.isEmpty
        case #selector(goForward(_:)): return !state.forward.isEmpty
        case #selector(goUp(_:)): return state.path != "/"
        case #selector(lookList(_:)): i.state = state.look == .list ? .on : .off; return true
        case #selector(lookGrid(_:)): i.state = state.look == .grid ? .on : .off; return true
        case #selector(lookColumns(_:)): i.state = state.look == .columns ? .on : .off; return true
        case #selector(lookSize(_:)): i.state = state.look == .size ? .on : .off; return true
        case #selector(sortBy(_:)): i.state = i.representedObject as? String == order.key.rawValue ? .on : .off; return true
        case #selector(toggleGrouped(_:)): i.state = state.order.grouped ? .on : .off; return true
        case #selector(toggleFoldersFirst(_:)): i.state = state.order.foldersFirst ? .on : .off; return true
        case #selector(extract(_:)): return n > 0 && current.allSatisfy(FileActions.canExtract)
        case #selector(convertToPDF(_:)): return targets.contains(.pdf)
        case #selector(convertTo(_:)): return i.hasSubmenu || canConvert(to: i)
        case #selector(convertAndEdit(_:)): return canEdit
        case #selector(paste(_:)), #selector(pasteMoving(_:)):
            return NSPasteboard.general.availableType(from: [.fileURL, .png, .tiff, .string]) != nil
        case let a?: return n > 0 || !PaneView.onFiles.contains(a)
        default: return true
        }
    }

    // MARK: Quick Look

    /// Quick Look's framework costs several megabytes, so it loads on first use instead of at launch.
    /// That means talking to its panel by selector rather than by type.
    private static var previewPanel: NSPanel? {
        _ = Bundle(path: "/System/Library/Frameworks/Quartz.framework/Frameworks/QuickLookUI.framework")?.load()
        guard let c = NSClassFromString("QLPreviewPanel") as? NSObject.Type else { return nil }
        return c.perform(NSSelectorFromString("sharedPreviewPanel"))?.takeUnretainedValue() as? NSPanel
    }
    private static var previewing: NSPanel?

    @objc func quickLook(_ s: Any?) {
        if let p = PaneView.previewing, p.isVisible { p.orderOut(nil); return }
        guard !current.isEmpty, let p = PaneView.previewPanel else { return }
        PaneView.previewing = p
        p.makeKeyAndOrderFront(nil)
    }
    private func refreshPreview() {
        guard let p = PaneView.previewing, p.isVisible, p.value(forKey: "dataSource") as AnyObject? === self else { return }
        p.perform(NSSelectorFromString("reloadData"))
    }
    @objc(acceptsPreviewPanelControl:) func acceptsPreview(_ p: NSPanel) -> Bool { true }
    @objc(beginPreviewPanelControl:) func beginPreview(_ p: NSPanel) { p.setValue(self, forKey: "dataSource"); p.setValue(self, forKey: "delegate") }
    @objc(endPreviewPanelControl:) func endPreview(_ p: NSPanel) {}
    @objc(numberOfPreviewItemsInPreviewPanel:) func previewCount(_ p: NSPanel) -> Int { current.count }
    @objc(previewPanel:previewItemAtIndex:) func previewItem(_ p: NSPanel, _ i: Int) -> Any? {
        let c = current
        return i >= 0 && i < c.count ? c[i].url as NSURL : nil
    }
    @objc(previewPanel:handleEvent:) func previewEvent(_ p: NSPanel, _ e: NSEvent) -> Bool {
        guard e.type == .keyDown else { return false }
        items.keyDown(with: e)
        return true
    }
    /// The preview grows out of the file's icon and shrinks back into it.
    @objc(previewPanel:sourceFrameOnScreenForPreviewItem:) func previewOrigin(_ p: NSPanel, _ item: Any) -> NSRect {
        guard let path = (item as? NSURL)?.path, let e = current.first(where: { $0.path == path }), let c = items.cell(for: e), let w = window else { return .zero }
        return w.convertToScreen(c.convert(c.iconFrame, to: nil))
    }
}

/// What "Recent" lists: the 300 files changed last.
private func newest(_ list: [Entry]) -> [Entry] {
    Array(list.filter { !$0.isFolder && $0.size > 0 }.sorted { $0.modified > $1.modified }.prefix(300))
}

/// Files waiting to be moved by Paste, shown faded until then.
@MainActor enum Clip {
    static var cut: Set<String> = [], stamp = -1
    static var live: Set<String> { NSPasteboard.general.changeCount == stamp ? cut : [] }
}

@MainActor enum Recents {
    static func visit(_ p: String) {
        var r = Prefs.recents.filter { $0 != p }
        r.insert(p, at: 0)
        Prefs.recents = Array(r.prefix(24))
    }
}
