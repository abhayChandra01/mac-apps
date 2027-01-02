import AppKit

/// Everything inside the window: sidebar, tabs, one or two panes and the inspector.
final class RootView: Box {
    weak var window_: BrowserWindow?
    let sidebar = SidebarView(), tabs = TabStrip(), toasts = ToastStack()
    private(set) var panes: [PaneView] = []
    private(set) var activeIndex = 0
    private var inspector: Inspector?
    private var handle = SplitHandle()
    var ratio: CGFloat = 0.5
    private let sideButton = SoftButton("sidebar.left", tip: "Show or hide sidebar"), findButton = SoftButton("magnifyingglass", tip: "Search (⌘F)")
    private let splitButton = SoftButton("rectangle.split.2x1", tip: "Two folders side by side"), infoButton = SoftButton("sidebar.right", tip: "Details")
    private let shelfButton = SoftButton("tray.full", tip: "Shelf")

    /// Hidden most of the time. `over` floats above the files while a drag is under way, so nothing moves under
    /// the pointer. `docked` is a real sidebar the files make room for.
    enum ShelfState { case hidden, over, docked }
    private var madeShelf: ShelfView?
    /// Built the first time it is needed, so a window that never uses it pays nothing.
    var shelf: ShelfView {
        if let s = madeShelf { return s }
        let s = ShelfView()
        s.root = self
        s.isHidden = true
        addSubview(s, positioned: .below, relativeTo: toasts)
        madeShelf = s
        s.frame = shelfFrame
        return s
    }
    private var shelfFrame: CGRect {
        CGRect(x: shelfState == .hidden ? bounds.width + 12 : bounds.width - Metric.gap - ShelfView.wide, y: Metric.topBar,
               width: ShelfView.wide, height: max(60, bounds.height - Metric.topBar - Metric.gap))
    }
    private(set) var shelfState = ShelfState.hidden
    private var shelfTab: ShelfTab?
    private var dragStart: CGPoint?, dragArmed = false, dragWatch: DispatchWorkItem?

    init() {
        super.init()
        fill = { T.window }
        for v in [sidebar, tabs, handle, sideButton, findButton, splitButton, infoButton, shelfButton] as [NSView] { addSubview(v) }
        addSubview(toasts)
        shelfButton.isHidden = true
        shelfButton.action = { [weak self] in self?.window_?.toggleShelf(nil) }
        registerForDraggedTypes(Drag.types)
        NotificationCenter.default.addObserver(self, selector: #selector(shelfChanged), name: Shelf.changed, object: nil)
        shelfChanged()
        sidebar.root = self
        handle.onDrag = { [weak self] x in self?.dragSplit(x) }
        sideButton.action = { [weak self] in self?.window_?.toggleSidebar(nil) }
        findButton.action = { [weak self] in self?.active.find(nil) }
        splitButton.action = { [weak self] in self?.window_?.toggleSplit(nil) }
        infoButton.action = { [weak self] in self?.window_?.toggleInspector(nil) }
        setPanes(1)
        if Prefs.inspector { setInspector(true) }
    }
    required init?(coder: NSCoder) { fatalError() }

    var active: PaneView { panes[min(activeIndex, panes.count - 1)] }

    func setPanes(_ n: Int) {
        while panes.count > n { let p = panes.removeLast(); p.items.unload(); p.removeFromSuperview() }
        while panes.count < n {
            let p = PaneView()
            p.root = self
            addSubview(p, positioned: .below, relativeTo: madeShelf ?? toasts)
            panes.append(p)
        }
        activeIndex = min(activeIndex, n - 1)
        splitButton.isOn = n == 2
        handle.isHidden = n < 2
        updateFocus()
        needsLayout = true
    }

    func openBeside(_ path: String) {
        if panes.count == 1 {
            let from = bounds
            setPanes(2)
            var s = PaneState(path: path)
            s.look = panes[0].state.look
            layoutSubtreeIfNeeded()
            panes[1].restore(s)
            Motion.fade(panes[1].layer, from: 0, to: 1, 0.2)
            Motion.slide(panes[1].layer, from: CGPoint(x: min(80, from.width / 8), y: 0))
        } else { panes[1 - activeIndex].navigate(path) }
        focus(panes[1 - activeIndex])
        focusFiles()
        changed()
    }
    /// Closes the pane that isn't in use.
    func closeSplit() {
        guard panes.count == 2 else { return }
        if activeIndex == 1 { let keep = panes[1].snapshot; panes[0].restore(keep) }
        activeIndex = 0
        setPanes(1)
        layoutSubtreeIfNeeded()
        focusFiles()
        changed()
    }

    func focus(_ p: PaneView) {
        guard let i = panes.firstIndex(where: { $0 === p }) else { return }
        let moved = i != activeIndex
        activeIndex = i
        updateFocus()
        if moved { window_?.syncTitles() }
        sidebar.mark(p.folder)
        selectionChanged(p)
    }
    func focusOther() { guard panes.count == 2 else { return }; focus(panes[1 - activeIndex]); focusFiles() }
    func focusFiles() { window?.makeFirstResponder(active.items) }
    private func updateFocus() { for (i, p) in panes.enumerated() { p.setFocused(i == activeIndex, split: panes.count == 2) } }

    func paneMoved(_ p: PaneView) {
        if p === active { sidebar.mark(p.folder) }
        window_?.syncTitles()
        selectionChanged(p)
        changed()
    }
    func changed() { window_?.saveSoon() }
    func selectionChanged(_ p: PaneView) { if p === active { inspector?.show(p.current, folder: p.folder) } }

    func setInspector(_ on: Bool) {
        infoButton.isOn = on
        if on, inspector == nil {
            let i = Inspector()
            i.onTags = { [weak self] in self?.panes.forEach { $0.items.refreshTags() } }
            addSubview(i, positioned: .below, relativeTo: madeShelf ?? toasts)
            i.frame = CGRect(x: bounds.width, y: Metric.topBar, width: 224, height: max(0, bounds.height - Metric.topBar - Metric.gap))
            inspector = i
            i.show(active.current, folder: active.folder)
        } else if !on, let i = inspector {
            inspector = nil
            Motion.views(0.2, { i.animator().alphaValue = 0 }, done: { i.removeFromSuperview() })
        }
    }

    // MARK: Shelf

    @objc private func shelfChanged() {
        let n = Shelf.shared.paths.count, had = !shelfButton.isHidden
        shelfButton.title = n > 0 ? "\(n)" : nil
        shelfButton.isHidden = n == 0
        needsLayout = true
        if n > 0 && window != nil { Motion.scale(shelfButton.layer, from: had ? 1.2 : 0.5, damping: 16) }
        // Nothing left to show, so it steps aside on its own.
        if n == 0 && shelfState == .docked {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in if Shelf.shared.paths.isEmpty { self?.hideShelf() } }
        }
    }
    func slideIn(_ s: ShelfState) {
        shelf.isHidden = false
        shelf.alphaValue = 1
        shelfState = s
        shelfButton.isOn = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        // A looser spring than the rest of the app, so it lands with a small bounce.
        Motion.slide(shelf.layer, from: CGPoint(x: ShelfView.wide + 20, y: 0), stiffness: 330, damping: 25)
    }
    func showShelf() {
        switch shelfState {
        case .docked: return
        case .over: shelfState = .docked; animateLayout()
        case .hidden:
            Shelf.shared.prune()
            shelf.isHidden = false
            shelfState = .docked
            shelfButton.isOn = true
            animateLayout()
        }
    }
    func hideShelf() {
        guard shelfState != .hidden else { return }
        shelfState = .hidden
        shelfButton.isOn = false
        if window?.firstResponder === shelf { focusFiles() }
        animateLayout()
    }
    /// Files were dropped on it, so it stays and the folder makes room.
    func keepShelf() { showShelf() }

    private func atEdge(_ p: CGPoint) -> Bool {
        guard p.y > Metric.topBar else { return false }
        return p.x > bounds.width - 44 || p.x > bounds.width - 130 && p.y > bounds.height - 150
    }
    /// Called for every step of a file drag over this window.
    func dragMoved(_ i: NSDraggingInfo) {
        guard !(i.draggingSource is ShelfView), !Drag.list(i).isEmpty else { return }
        let p = convert(i.draggingLocation, from: nil)
        // A drag that leaves the window says nothing more, so silence counts as the end.
        dragWatch?.cancel()
        let watch = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dragFinished() } }
        dragWatch = watch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: watch)
        if dragStart == nil {
            dragStart = p
            dragArmed = !atEdge(p)
            if shelfState == .hidden { peek(true) }
        }
        // Files that already sit at the edge can be picked up without the shelf jumping in.
        if !dragArmed, let s = dragStart, !atEdge(p) || hypot(p.x - s.x, p.y - s.y) > 90 { dragArmed = true }
        if shelfState == .hidden && dragArmed && atEdge(p) { peek(false); slideIn(.over) }
        else if shelfState == .over && p.x < shelf.frame.minX - 20 { hideShelf(); peek(true) }
    }
    func dragFinished() {
        dragWatch?.cancel()
        dragWatch = nil
        guard dragStart != nil else { return }
        dragStart = nil
        peek(false)
        if shelfState == .over { hideShelf() }
    }
    private func peek(_ on: Bool) {
        guard on else { shelfTab?.removeFromSuperview(); shelfTab = nil; return }
        guard shelfTab == nil else { return }
        let t = ShelfTab()
        addSubview(t, positioned: .below, relativeTo: toasts)
        shelfTab = t
        needsLayout = true
        layoutSubtreeIfNeeded()
        Motion.slide(t.layer, from: CGPoint(x: 60, y: 0), stiffness: 330, damping: 22)
    }
    /// The gaps between panes, the top bar and the details panel take no files, but a drag across them still counts.
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { dragMoved(i); return [] }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { dragMoved(i); return [] }
    override func draggingEnded(_ i: NSDraggingInfo) { dragFinished() }

    func animateLayout() {
        // While the animation runs, scroll views still report their old width. Once it ends the files are
        // laid out again at the final width, so they always fill the space a closed side panel leaves.
        Motion.views(0.3, { self.needsLayout = true; self.layoutSubtreeIfNeeded() }, done: { [weak self] in
            guard let self else { return }
            self.panes.forEach { $0.needsLayout = true }
            self.layoutSubtreeIfNeeded()
            self.panes.forEach { $0.items.reconfigure() }
            if self.shelfState == .hidden { self.madeShelf?.isHidden = true }
        })
    }

    override func layout() {
        super.layout()
        let gap = Metric.gap, top = Metric.topBar
        let side: CGFloat = Prefs.sidebarHidden ? 0 : Metric.sidebar
        sidebar.frame = CGRect(x: side - Metric.sidebar, y: 0, width: Metric.sidebar, height: bounds.height)
        let left = side + gap
        let full = window?.styleMask.contains(.fullScreen) == true
        sideButton.frame = CGRect(x: Prefs.sidebarHidden ? (full ? 10 : 84) : side - 28, y: (top - 24) / 2, width: 28, height: 24)
        var x = bounds.width - gap - 28
        for b in [infoButton, splitButton, findButton] { b.frame = CGRect(x: x, y: (top - 24) / 2, width: 28, height: 24); x -= 30 }
        if !shelfButton.isHidden { let w = shelfButton.fitting; shelfButton.frame = CGRect(x: x + 28 - w, y: (top - 24) / 2, width: w, height: 24); x -= w + 2 }
        let start = Prefs.sidebarHidden ? sideButton.frame.maxX + 8 : left
        tabs.frame = CGRect(x: start, y: 0, width: max(60, x + 24 - start), height: top)
        // In a narrow window the shelf floats above the files instead of squeezing them.
        let docked = shelfState == .docked && bounds.width - left - 2 * gap - ShelfView.wide > 260
        let info: CGFloat = max(inspector == nil ? 0 : 224 + gap, docked ? ShelfView.wide + gap : 0)
        let area = CGRect(x: left, y: top, width: max(120, bounds.width - left - gap - info), height: max(60, bounds.height - top - gap))
        inspector?.frame = CGRect(x: area.maxX + gap, y: top, width: 224, height: area.height)
        if panes.count == 2 {
            let w = ((area.width - gap) * ratio).rounded()
            panes[0].frame = CGRect(x: area.minX, y: top, width: w, height: area.height)
            panes[1].frame = CGRect(x: area.minX + w + gap, y: top, width: area.width - w - gap, height: area.height)
            handle.frame = CGRect(x: area.minX + w, y: top, width: gap, height: area.height)
        } else { panes[0].frame = area }
        madeShelf?.frame = shelfFrame
        shelfTab?.frame = CGRect(x: bounds.width - 52, y: bounds.height - 112, width: 52, height: 66)
        toasts.frame = CGRect(x: area.minX, y: 0, width: area.width, height: bounds.height)
        subviews.compactMap { $0 as? Sheet }.forEach { $0.frame = bounds }
    }
    private func dragSplit(_ x: CGFloat) {
        guard panes.count == 2 else { return }
        let a = panes[0].frame.minX, w = panes[1].frame.maxX - a
        let r = max(0.25, min(0.75, (x - a) / w))
        ratio = abs(r - 0.5) < 0.015 ? 0.5 : r
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
    /// Menu commands reach the active pane even when nothing in it has focus.
    override func supplementalTarget(forAction a: Selector, sender: Any?) -> Any? {
        // While the shelf has the focus, Move to Trash and the like must not reach files selected in the folder beside it.
        if window?.firstResponder is ShelfView && PaneView.onFiles.contains(a) { return nil }
        // The same goes for an open editor: a shortcut there is never meant for the files behind it.
        if subviews.contains(where: { $0 is Editor }) { return nil }
        return active.responds(to: a) ? active : super.supplementalTarget(forAction: a, sender: sender)
    }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseUp(with e: NSEvent) { if e.clickCount == 2 && convert(e.locationInWindow, from: nil).y < Metric.topBar { window?.performZoom(nil) } }
}

final class SplitHandle: Box {
    var onDrag: ((CGFloat) -> Void)?
    private let grip = Quiet()
    init() { super.init(); grip.cornerRadius = 1.5; grip.opacity = 0; layer?.addSublayer(grip) }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func layout() { super.layout(); grip.backgroundColor = T.third; grip.frame = CGRect(x: bounds.midX - 1.5, y: bounds.midY - 18, width: 3, height: 36) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { grip.opacity = 1; Motion.fade(grip, from: 0, to: 1) }
    override func mouseExited(with e: NSEvent) { grip.opacity = 0; Motion.fade(grip, from: 1, to: 0) }
    override func mouseDown(with e: NSEvent) {}
    override func mouseDragged(with e: NSEvent) { if let s = superview { onDrag?(s.convert(e.locationInWindow, from: nil).x) } }
}

final class BrowserWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    static var all: [BrowserWindow] = []
    let root = RootView()
    private var tabs: [TabState] = []
    private var current = 0
    private var closed: [TabState] = []
    private var savePending = false

    init(tabs start: [TabState], current: Int = 0) {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: true)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.minSize = NSSize(width: 520, height: 340)
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior = [.fullScreenPrimary]
        w.setFrameAutosaveName("main")
        super.init(window: w)
        // An empty toolbar moves the window buttons down, in line with the tabs.
        let bar = NSToolbar()
        w.toolbar = bar
        w.toolbarStyle = .unifiedCompact
        w.titlebarSeparatorStyle = .none
        w.delegate = self
        w.contentView = root
        root.window_ = self
        if !w.setFrameUsingName("main") { w.center() }
        root.tabs.onPick = { [weak self] in self?.pick($0) }
        root.tabs.onClose = { [weak self] in self?.closeTab($0) }
        root.tabs.onNew = { [weak self] in self?.newTab(nil) }
        root.tabs.onMove = { [weak self] in self?.moveTab($0, $1) }
        root.tabs.onDrop = { [weak self] in self?.root.active.itemsDrop($0, into: $1, $2) ?? false }
        tabs = start.filter { !$0.panes.isEmpty }
        if tabs.isEmpty { tabs = [TabState(panes: [PaneState(path: NSHomeDirectory())])] }
        self.current = min(max(0, current), tabs.count - 1)
        BrowserWindow.all.append(self)
        w.layoutIfNeeded()
        bring()
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    private func store() { tabs[current] = TabState(panes: root.panes.map(\.snapshot), active: root.activeIndex) }
    /// Only the visible tab has views. The rest are a few strings each.
    private func bring() {
        let t = tabs[current]
        root.setPanes(min(2, t.panes.count))
        root.layoutSubtreeIfNeeded()
        for (p, s) in zip(root.panes, t.panes) { p.restore(s) }
        root.focus(root.panes[min(t.active, root.panes.count - 1)])
        root.focusFiles()
        syncTitles()
    }
    func syncTitles() {
        guard tabs.indices.contains(current) else { return }
        var paths = tabs.map(\.path)
        paths[current] = root.active.folder
        root.tabs.update(paths, current: current)
        window?.title = PathBar.title(root.active.folder)
        window?.representedURL = nil
    }
    private func pick(_ i: Int) {
        guard i != current, tabs.indices.contains(i) else { return }
        store()
        current = i
        bring()
        saveSoon()
    }
    func newTab(at path: String, background: Bool) {
        var s = PaneState(path: path)
        s.look = root.active.state.look == .size ? .list : root.active.state.look
        s.order = root.active.state.order
        store()
        tabs.insert(TabState(panes: [s]), at: current + 1)
        if !background { current += 1; bring() } else { syncTitles() }
        saveSoon()
    }
    private func closeTab(_ i: Int) {
        if tabs.count == 1 { window?.performClose(nil); return }
        store()
        closed.append(tabs.remove(at: i))
        if i < current || current == tabs.count { current -= 1; syncTitles() }
        bring()
        saveSoon()
    }
    private func moveTab(_ from: Int, _ to: Int) {
        store()
        tabs.insert(tabs.remove(at: from), at: to)
        current = to
        saveSoon()
    }
    @objc func newTab(_ s: Any?) { newTab(at: root.active.folder, background: false) }
    @objc func closeCurrentTab(_ s: Any?) { closeTab(current) }
    @objc func reopenTab(_ s: Any?) { guard let t = closed.popLast() else { return }; store(); tabs.insert(t, at: current + 1); current += 1; bring() }
    @objc func nextTab(_ s: Any?) { pick((current + 1) % tabs.count) }
    @objc func previousTab(_ s: Any?) { pick((current + tabs.count - 1) % tabs.count) }
    @objc func tabNumber(_ s: NSMenuItem) { pick(s.tag == 9 ? tabs.count - 1 : s.tag - 1) }

    // MARK: Parts

    func everyPane(_ f: (PaneView) -> Void) { root.panes.forEach(f) }
    func show(_ s: Sheet) {
        root.subviews.compactMap { $0 as? Sheet }.forEach { $0.dismiss() }
        root.addSubview(s)
        s.frame = root.bounds
        s.refreshTheme()
        s.layoutSubtreeIfNeeded()
        s.appear()
    }
    @objc func toggleSidebar(_ s: Any?) { Prefs.sidebarHidden.toggle(); root.animateLayout() }
    @objc func toggleInspector(_ s: Any?) { Prefs.inspector.toggle(); root.setInspector(Prefs.inspector); root.animateLayout() }
    @objc func toggleShelf(_ s: Any?) { if root.shelfState == .hidden { root.showShelf() } else { root.hideShelf() } }
    @objc func toggleSplit(_ s: Any?) { if root.panes.count == 2 { root.closeSplit() } else { root.openBeside(root.active.folder) } }
    @objc func toggleHidden(_ s: Any?) { Prefs.hidden.toggle(); BrowserWindow.all.forEach { $0.everyPane { $0.prefsChanged() } } }
    @objc func toggleFolderSizes(_ s: Any?) { Prefs.folderSizes.toggle(); BrowserWindow.all.forEach { $0.everyPane { $0.prefsChanged() } } }
    @objc func toggleRoomy(_ s: Any?) { Prefs.roomy.toggle(); BrowserWindow.all.forEach { $0.everyPane { $0.items.reconfigure() } } }
    @objc func focusOtherPane(_ s: Any?) { root.focusOther() }
    @objc func moveToOtherPane(_ s: Any?) { toOther(.move) }
    @objc func copyToOtherPane(_ s: Any?) { toOther(.copy) }
    private func toOther(_ m: FileJob.Mode) {
        guard root.panes.count == 2 else { return }
        let from = root.active, to = root.panes[1 - root.activeIndex]
        to.transfer(m, from.current.map(\.path), to: to.folder)
    }
    @objc func undoFile(_ s: Any?) { Ops.shared.undo() }
    @objc func redoFile(_ s: Any?) { Ops.shared.redo() }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(undoFile(_:)): i.title = Ops.shared.undoTitle.map { "Undo " + $0 } ?? "Undo"; return Ops.shared.undoTitle != nil
        case #selector(redoFile(_:)): i.title = Ops.shared.redoTitle.map { "Redo " + $0 } ?? "Redo"; return Ops.shared.redoTitle != nil
        case #selector(toggleHidden(_:)): i.state = Prefs.hidden ? .on : .off
        case #selector(toggleFolderSizes(_:)): i.state = Prefs.folderSizes ? .on : .off
        case #selector(toggleRoomy(_:)): i.state = Prefs.roomy ? .on : .off
        case #selector(toggleSplit(_:)): i.state = root.panes.count == 2 ? .on : .off
        case #selector(toggleInspector(_:)): i.state = Prefs.inspector ? .on : .off
        case #selector(toggleShelf(_:)): i.state = root.shelfState == .hidden ? .off : .on
        case #selector(toggleSidebar(_:)): i.state = Prefs.sidebarHidden ? .off : .on
        case #selector(moveToOtherPane(_:)), #selector(copyToOtherPane(_:)): return root.panes.count == 2 && !root.active.current.isEmpty
        case #selector(focusOtherPane(_:)): return root.panes.count == 2
        case #selector(reopenTab(_:)): return !closed.isEmpty
        default: break
        }
        return true
    }

    // MARK: Palette

    @objc func palette(_ s: Any?) {
        var items: [Palette.Item] = []
        var seen = Set<String>()
        func folder(_ p: String, _ title: String? = nil) {
            guard seen.insert(p).inserted, Paths.isDirectory(p) else { return }
            items.append(.init(title: title ?? PathBar.title(p), detail: Format.short(p), symbol: "folder", isFolder: true) { [weak self] in self?.root.active.navigate(p) })
        }
        for p in Prefs.recents.dropFirst().prefix(5) { folder(p) }
        for p in Places.favorites() + Places.locations() { folder(p.path, p.title) }
        for p in Prefs.recents { folder(p) }
        // Every menu command is a palette command, so nothing needs listing twice.
        for top in NSApp.mainMenu?.items ?? [] where top.submenu !== NSApp.windowsMenu {
            for i in top.submenu?.items ?? [] where i.action != nil && !i.isHidden && i.submenu == nil && i.action != #selector(palette(_:)) && i.action != #selector(tabNumber(_:)) {
                items.append(.init(title: i.title, detail: Menus.keys(i), symbol: i.image == nil ? "command" : "command") { NSApp.sendAction(i.action!, to: i.target, from: i) })
            }
            // "Convert To" is a submenu, and its entries need their first words to make sense here.
            for m in top.submenu?.items ?? [] where m.title == "Convert To" {
                for i in m.submenu?.items ?? [] where root.active.canConvert(to: i) { items.append(.init(title: "Convert to " + i.title, detail: "", symbol: "command") { NSApp.sendAction(i.action!, to: nil, from: i) }) }
            }
        }
        let home = NSHomeDirectory()
        var running: Searcher?
        show(Palette(items) { [weak self] text, reply in
            running?.cancel()
            if text.hasPrefix("/") || text.hasPrefix("~") {
                // Complete a typed path.
                let full = (text as NSString).expandingTildeInPath
                let dir = text.hasSuffix("/") ? full : Paths.parent(full), stem = text.hasSuffix("/") ? "" : Paths.name(full).lowercased()
                let hits = ((try? Scan.list(dir, hidden: stem.hasPrefix("."))) ?? []).filter { $0.isFolder && $0.name.lowercased().hasPrefix(stem) }
                reply(Sorter.sort(hits, by: SortOrder()).prefix(9).map { e in .init(title: e.name, detail: Format.short(e.path), symbol: "folder", isFolder: true) { self?.root.active.navigate(e.path) } })
                return
            }
            let search = Searcher(root: home, limit: 60)
            running = search
            var q = Query("")
            q.terms = [text.lowercased()]
            q.kinds = [.folder]
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
                let lock = NSLock()
                var found: [Entry] = []
                search.run(q, hidden: false, threads: 3) { b in lock.lock(); found += b; lock.unlock() }
                // Good names first, then the shallowest folder.
                var scored: [(entry: Entry, score: Int)] = found.map { ($0, (q.score($0) ?? 0) * 4 - $0.path.count) }
                scored.sort { $0.score > $1.score }
                let best = scored.prefix(9).map(\.entry)
                DispatchQueue.main.async {
                    guard running === search else { return }
                    reply(best.map { e in .init(title: e.name, detail: Format.short(e.path), symbol: "folder", isFolder: true) { self?.root.active.navigate(e.path) } })
                }
            }
        })
    }

    // MARK: Session

    func saveSoon() {
        guard !savePending else { return }
        savePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.savePending = false; self?.save() }
    }
    func save() {
        guard tabs.indices.contains(current) else { return }
        store()
        struct Session: Codable { var tabs: [TabState]; var current: Int }
        Prefs.session = try? JSONEncoder().encode(Session(tabs: tabs, current: current))
    }
    static func restored() -> BrowserWindow {
        struct Session: Codable { var tabs: [TabState]; var current: Int }
        guard let d = Prefs.session, var s = try? JSONDecoder().decode(Session.self, from: d) else { return BrowserWindow(tabs: []) }
        // Folders may have gone since last time.
        for t in s.tabs.indices { for p in s.tabs[t].panes.indices where !Paths.isDirectory(s.tabs[t].panes[p].path) { s.tabs[t].panes[p].path = NSHomeDirectory() } }
        return BrowserWindow(tabs: s.tabs, current: s.current)
    }
    func windowWillClose(_ n: Notification) {
        save()
        root.subviews.compactMap { $0 as? Sheet }.forEach { $0.onClose?() }
        root.panes.forEach { $0.items.unload() }
        BrowserWindow.all.removeAll { $0 === self }
        Thumbs.shared.trim()
        Art.clear()
        Memory.release()
    }
    func windowDidBecomeKey(_ n: Notification) { everyPane { $0.updateCut() } }
    func windowDidEnterFullScreen(_ n: Notification) { root.needsLayout = true }
    func windowDidExitFullScreen(_ n: Notification) { root.needsLayout = true }
    /// Out of sight, the picture cache isn't worth its memory.
    func windowDidMiniaturize(_ n: Notification) { Thumbs.shared.trim() }
}
