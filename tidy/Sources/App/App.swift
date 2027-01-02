import AppKit
import UniformTypeIdentifiers

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var watch: [Any] = []

    func applicationWillFinishLaunching(_ n: Notification) {
        #if DRIVER
        Driver.mark("will launch")
        #endif
        NSApp.mainMenu = Menus.build()
        #if DRIVER
        Driver.mark("menus")
        #endif
        let m = NSAppleEventManager.shared()
        // Sent by other apps for "Show in Finder" once Tidy is the file viewer.
        m.setEventHandler(self, andSelector: #selector(reveal(_:reply:)), forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(kAEMakeObjectsVisible))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        #if DRIVER
        Driver.mark("did launch")
        #endif
        setLook()
        T = Theme.resolve()
        watch.append(NSApp.observe(\.effectiveAppearance) { _, _ in DispatchQueue.main.async { AppDelegate.retheme() } })
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { AppDelegate.retheme() } }
        // Under memory pressure, caches go first.
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        p.setEventHandler { MainActor.assumeIsolated { Thumbs.shared.trim(); Art.clear(); Sym.clear(); TextCache.clear() } }
        p.resume()
        watch.append(p)
        #if DRIVER
        Driver.mark("theme")
        #endif
        #if !DRIVER
        Access.begin()
        #endif
        if BrowserWindow.all.isEmpty {
            let w = BrowserWindow.restored()
            #if DRIVER
            Driver.mark("window built")
            #endif
            w.showWindow(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        #if DRIVER
        Driver.start()
        #else
        Access.askIfNeeded(BrowserWindow.all.last)
        #endif
    }

    static func retheme() {
        T = Theme.resolve()
        Art.clear()
        Sym.clear()
        TextCache.clear()
        BrowserWindow.all.forEach { $0.root.refreshTheme() }
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { if let w = BrowserWindow.all.first { w.window?.deminiaturize(nil) } else { BrowserWindow.restored().showWindow(nil) } }
        return true
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        BrowserWindow.all.last?.save()
        guard Ops.shared.busy > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Files are still being copied"
        alert.informativeText = "Quitting now stops the copy. Unfinished files are not kept."
        alert.addButton(withTitle: "Keep Copying")
        alert.addButton(withTitle: "Quit Anyway")
        if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        Ops.shared.stopAll()
        return .terminateNow
    }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    func application(_ a: NSApplication, open urls: [URL]) { go(urls.filter(\.isFileURL).map(\.path), reveal: false) }
    @objc private func reveal(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let d = e.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        let list = d.descriptorType == DescType(typeAEList) ? (1...max(1, d.numberOfItems)).compactMap { d.atIndex($0) } : [d]
        go(list.compactMap { $0.coerce(toDescriptorType: DescType(typeFileURL)).flatMap { URL(dataRepresentation: $0.data, relativeTo: nil)?.path } }, reveal: true)
    }
    private func go(_ paths: [String], reveal: Bool) {
        guard !paths.isEmpty else { return }
        let w = BrowserWindow.all.last ?? BrowserWindow.restored()
        w.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        for (dir, list) in Dictionary(grouping: paths, by: { reveal || !Paths.isDirectory($0) ? Paths.parent($0) : $0 }) {
            w.newTab(at: dir, background: false)
            let names = list.filter { $0 != dir }.map(Paths.name)
            if !names.isEmpty { w.root.active.navigate(dir, select: names) }
        }
    }

    @objc func newWindow(_ s: Any?) {
        let from = BrowserWindow.all.last
        let w = BrowserWindow(tabs: [TabState(panes: [PaneState(path: from?.root.active.folder ?? NSHomeDirectory())])])
        if let f = from?.window?.frame { w.window?.setFrame(f.offsetBy(dx: 26, dy: -26), display: false) }
        w.showWindow(nil)
    }
    @objc func showAccess(_ s: Any?) {
        let w = BrowserWindow.all.last ?? BrowserWindow.restored()
        w.showWindow(nil)
        w.show(AccessSheet())
    }
    @objc func pickAccent(_ s: NSMenuItem) { Prefs.accent = s.title; AppDelegate.retheme() }
    @objc func pickLook(_ s: NSMenuItem) { Prefs.look = s.tag; setLook() }
    private func setLook() { NSApp.appearance = Prefs.look == 1 ? NSAppearance(named: .aqua) : Prefs.look == 2 ? NSAppearance(named: .darkAqua) : nil }

    // MARK: Default file manager

    private var isDefault: Bool {
        CFPreferencesCopyValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String == Bundle.main.bundleIdentifier
    }
    /// `NSFileViewer` is the setting other apps consult for "Show in Finder".
    @objc func toggleDefault(_ s: Any?) {
        let on = !isDefault
        CFPreferencesSetValue("NSFileViewer" as CFString, on ? Bundle.main.bundleIdentifier as CFString? : nil, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        let app = on ? Bundle.main.bundleURL : NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
        if let app {
            NSWorkspace.shared.setDefaultApplication(at: app, toOpen: .folder) { e in
                DispatchQueue.main.async {
                    Ops.shared.toast(e == nil ? (on ? "Folders now open in Tidy. Restart apps that are already open." : "Folders open in Finder again") : "macOS didn't allow that for every app. “Show in Finder” will still use Tidy.",
                                     symbol: e == nil ? "checkmark" : "exclamationmark.triangle", time: 6)
                }
            }
        }
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(pickAccent(_:)): i.state = i.title == Prefs.accent ? .on : .off
        case #selector(pickLook(_:)): i.state = i.tag == Prefs.look ? .on : .off
        case #selector(toggleDefault(_:)): i.state = isDefault ? .on : .off
        default: break
        }
        return true
    }
}

@main @MainActor enum Main {
    private static let delegate = AppDelegate()
    static func main() {
        #if DRIVER
        Driver.mark("main")
        #endif
        let app = NSApplication.shared
        #if DRIVER
        Driver.mark("app object")
        #endif
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
