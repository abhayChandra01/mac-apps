import AppKit
import Security

/// What macOS lets Tidy do. Everything is asked for together when Tidy first opens, not folder by folder later.
@MainActor enum Access {
    /// True while the first question is open. Private folders wait for the answer, so macOS doesn't ask about them one by one.
    private(set) static var asking = false
    private static let folders = ["Desktop", "Documents", "Downloads"].map { NSHomeDirectory() + "/" + $0 }

    /// Full Disk Access. There is no call that tells, but this file can only be opened with it. Trying also puts Tidy in the list in System Settings.
    static var full: Bool {
        let f = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if f >= 0 { close(f) }
        return f >= 0
    }
    static func isPrivate(_ path: String) -> Bool { path.hasPrefix("/Volumes/") || folders.contains { path == $0 || path.hasPrefix($0 + "/") } }

    /// macOS ties its answers to this. Without a certificate it changes with every version, and macOS forgets the answers.
    static let identity: String = {
        var code: SecCode?, fixed: SecStaticCode?, rule: SecRequirement?, text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopyDesignatedRequirement(fixed, [], &rule) == errSecSuccess, let rule, SecRequirementCopyString(rule, [], &text) == errSecSuccess, let text else { return "unknown" }
        return text as String
    }()
    static var suites: [Suite] { Suite.allCases.filter(Suites.has) }
    static var appsDone: Bool { suites.isEmpty || Prefs.appsAsked == identity }

    /// Called before the first window reads anything.
    static func begin() { asking = Prefs.accessAsked != identity && !(full && appsDone) }
    static func askIfNeeded(_ w: BrowserWindow?) { if asking { if let w { w.show(AccessSheet()) } else { end() } } }
    static func hold() { asking = true }
    static func end() {
        guard asking else { return }
        asking = false
        BrowserWindow.all.forEach { $0.everyPane { $0.prefsChanged() } }
    }

    /// The three questions of macOS right after each other.
    static func askFolders(_ done: @escaping @MainActor () -> Void) {
        let list = folders
        DispatchQueue.global(qos: .userInitiated).async {
            for f in list { _ = try? FileManager.default.contentsOfDirectory(atPath: f) }
            DispatchQueue.main.async { done() }
        }
    }

    /// Asks for Pages, Numbers and Keynote. macOS only asks about an app that is running, so each opens out of sight for a moment.
    static func askApps(_ done: @escaping @MainActor () -> Void) {
        let paths = Suites.paths
        ask(suites.compactMap { paths[$0.rawValue] }) { Prefs.appsAsked = identity; done() }
    }
    private static func ask(_ list: [String], _ done: @escaping @MainActor () -> Void) {
        guard let path = list.first else { done(); return }
        let rest = Array(list.dropFirst())
        guard let id = Bundle(path: path)?.bundleIdentifier else { ask(rest, done); return }
        let open = !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false; c.hides = !open; c.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: c) { app, _ in
            DispatchQueue.main.async {
                guard let app else { ask(rest, done); return }
                let curtain = Curtain()
                if !open { curtain.hide(app) }
                DispatchQueue.global(qos: .userInitiated).async {
                    let target = NSAppleEventDescriptor(bundleIdentifier: id)
                    _ = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
                    DispatchQueue.main.async {
                        curtain.stop()
                        if !open { app.terminate() }
                        ask(rest, done)
                    }
                }
            }
        }
    }
    static func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
}

/// The one question at the start.
final class AccessSheet: Sheet {
    private let title = Label("Give Tidy access once", Txt.title)
    private let detail = Label("Then macOS won't ask again for every folder you open.", Txt.body, { T.second })
    private let files = AccessRow("internaldrive", "All your files", "Desktop, Documents, Downloads, disks and Trash")
    private let apps = AccessRow("doc.richtext", "Pages, Numbers and Keynote", "To convert Word, Excel and PowerPoint files")
    private let hint = Label("", Txt.small, { T.second })
    private let go = Sheet.primary("Give Access") {}, each = Sheet.plain("Ask for Each Folder") {}
    private var watch: NSObjectProtocol?, busy = false, sent = false
    /// An older Tidy asked before. Its switch still looks on after an update, but macOS no longer accepts it.
    private let updated = !Prefs.accessAsked.isEmpty && Prefs.accessAsked != Access.identity
    override var cardWidth: CGFloat { 420 }
    override var cardHeight: CGFloat { apps.isHidden ? 222 : 280 }

    init() {
        super.init()
        for v in [title, detail, files, apps, hint, go, each] as [NSView] { card.addSubview(v) }
        apps.isHidden = Access.suites.isEmpty
        go.action = { [weak self] in self?.submit() }
        each.action = { [weak self] in self?.folders() }
        onClose = { [weak self] in
            if let o = self?.watch { NotificationCenter.default.removeObserver(o) }
            Prefs.accessAsked = Access.identity
            Access.end()
        }
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        files.done = Access.full
        apps.done = Access.appsDone
        each.isHidden = files.done
        go.title = files.done && apps.done ? "Done" : sent ? "Open Settings Again" : "Give Access"
        hint.text = busy ? "Choose Allow in each question." : sent && !files.done ? updated ? "Turn Tidy off and on again in the list, then Quit & Reopen." : "Turn on Tidy in the list, then choose Quit & Reopen." : ""
        needsLayout = true
    }
    /// Back from System Settings.
    private func check() {
        guard !busy else { return }
        refresh()
        if sent && files.done && apps.done { dismiss() }
    }
    /// The apps first, because macOS restarts Tidy once it may see all files.
    override func submit() {
        guard !busy else { return }
        if !apps.done {
            busy = true; refresh()
            Access.askApps { [weak self] in
                guard let self else { return }
                self.busy = false; self.refresh()
                self.submit()
            }
        } else if !files.done { sent = true; refresh(); Access.openSettings() } else { dismiss() }
    }
    private func folders() {
        guard !busy else { return }
        busy = true; refresh()
        Access.askFolders { [weak self] in self?.busy = false; self?.dismiss() }
    }
    // A click beside it is easily made by accident, and would bring back the questions for each folder.
    override func mouseDown(with e: NSEvent) {}
    override func arrange(_ b: CGRect) {
        let w = b.width - 44
        title.frame = CGRect(x: 22, y: 22, width: w, height: 20)
        detail.frame = CGRect(x: 22, y: 46, width: w, height: 18)
        files.frame = CGRect(x: 22, y: 80, width: w, height: 50)
        apps.frame = CGRect(x: 22, y: 138, width: w, height: 50)
        hint.frame = CGRect(x: 22, y: b.height - 78, width: w, height: 16)
        let half = (w - 8) / 2, y = b.height - 50
        each.frame = CGRect(x: 22, y: y, width: half, height: 30)
        go.frame = each.isHidden ? CGRect(x: 22, y: y, width: w, height: 30) : CGRect(x: 30 + half, y: y, width: half, height: 30)
    }
}

/// One kind of access, with a tick once it is there.
private final class AccessRow: Box {
    private let icon = NSImageView(), tick = NSImageView(), name: Label, detail: Label
    var done = false { didSet { tick.isHidden = !done; setAccessibilityValue(done ? "allowed" : "not allowed yet") } }
    init(_ symbol: String, _ t: String, _ d: String) {
        name = Label(t, Txt.bodyMedium); detail = Label(d, Txt.small, { T.second })
        super.init(radius: 10)
        fill = { T.field }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        tick.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        for v in [icon, tick, name, detail] as [NSView] { addSubview(v) }
        tick.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityLabel(t + ". " + d)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { super.applyTheme(); icon.contentTintColor = T.accent; tick.contentTintColor = .systemGreen }
    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 12, y: 13, width: 24, height: 24)
        tick.frame = CGRect(x: bounds.width - 32, y: 15, width: 20, height: 20)
        name.frame = CGRect(x: 48, y: 8, width: bounds.width - 90, height: 18)
        detail.frame = CGRect(x: 48, y: 26, width: bounds.width - 90, height: 16)
    }
}
