import AppKit

@MainActor enum Menus {
    static func keys(_ i: NSMenuItem) -> String {
        guard !i.keyEquivalent.isEmpty else { return "" }
        let m = i.keyEquivalentModifierMask
        var s = ""
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        if m.contains(.shift) || i.keyEquivalent != i.keyEquivalent.lowercased() { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        let names: [Int: String] = [NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", 8: "⌫", 13: "↩", 9: "⇥", 32: "Space"]
        let u = Int(i.keyEquivalent.unicodeScalars.first!.value)
        return s + (names[u] ?? i.keyEquivalent.uppercased())
    }

    static func build() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ fill: (NSMenu) -> Void) {
            let item = NSMenuItem(), m = NSMenu(title: title)
            fill(m)
            item.submenu = m
            bar.addItem(item)
        }
        @discardableResult func add(_ m: NSMenu, _ t: String, _ a: Selector, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = m.addItem(withTitle: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = k.isEmpty ? [] : mods
            i.tag = tag
            return i
        }
        func arrow(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        let back = "\u{8}"

        menu("Tidy") { m in
            add(m, "About Tidy", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            m.addItem(.separator())
            add(m, "Access to Files…", #selector(AppDelegate.showAccess(_:)))
            let accent = m.addItem(withTitle: "Accent Color", action: nil, keyEquivalent: ""), sub = NSMenu()
            for a in Theme.accents { sub.addItem(withTitle: a.name, action: #selector(AppDelegate.pickAccent(_:)), keyEquivalent: "") }
            accent.submenu = sub
            let look = m.addItem(withTitle: "Appearance", action: nil, keyEquivalent: ""), looks = NSMenu()
            for (i, t) in ["Match System", "Light", "Dark"].enumerated() { looks.addItem(withTitle: t, action: #selector(AppDelegate.pickLook(_:)), keyEquivalent: "").tag = i }
            look.submenu = looks
            add(m, "Use Tidy for Folders", #selector(AppDelegate.toggleDefault(_:)))
            m.addItem(.separator())
            add(m, "Hide Tidy", #selector(NSApplication.hide(_:)), "h")
            add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            m.addItem(.separator())
            add(m, "Quit Tidy", #selector(NSApplication.terminate(_:)), "q")
        }
        menu("File") { m in
            add(m, "New Window", #selector(AppDelegate.newWindow(_:)), "n")
            add(m, "New Tab", #selector(BrowserWindow.newTab(_:)), "t")
            add(m, "New Folder", #selector(PaneView.newFolder(_:)), "n", [.command, .shift])
            add(m, "New File", #selector(PaneView.newFile(_:)), "n", [.command, .option])
            add(m, "New Folder with Selection", #selector(PaneView.newFolderWithSelection(_:)), "n", [.command, .control])
            m.addItem(.separator())
            add(m, "Open", #selector(PaneView.openSelection(_:)), "o")
            add(m, "Open in New Tab", #selector(PaneView.openInNewTab(_:)), "o", [.command, .option])
            add(m, "Open Beside", #selector(PaneView.openInOtherPane(_:)), "o", [.command, .shift])
            add(m, "Quick Look", #selector(PaneView.quickLook(_:)), "y")
            add(m, "Open in Terminal", #selector(PaneView.openTerminal(_:)), "t", [.command, .option])
            m.addItem(.separator())
            add(m, "Rename", #selector(PaneView.rename(_:)), "r", [.command, .shift])
            add(m, "Duplicate", #selector(PaneView.duplicate(_:)), "d")
            add(m, "Compress", #selector(PaneView.compress(_:)), "z", [.command, .option])
            add(m, "Extract Here", #selector(PaneView.extract(_:)), "e", [.command, .option])
            m.addItem(.separator())
            add(m, "Convert to PDF", #selector(PaneView.convertToPDF(_:)), "p", [.command, .shift])
            let to = m.addItem(withTitle: "Convert To", action: nil, keyEquivalent: ""), kinds = NSMenu()
            for t in Target.allCases where t != .pdf { kinds.addItem(withTitle: t.title, action: #selector(PaneView.convertTo(_:)), keyEquivalent: "").representedObject = t.rawValue }
            to.submenu = kinds
            add(m, "Convert and Edit…", #selector(PaneView.convertAndEdit(_:)), "e", [.command, .shift])
            m.addItem(.separator())
            add(m, "Keep on Shelf", #selector(PaneView.addToShelf(_:)), "s")
            add(m, "Share…", #selector(PaneView.share(_:)))
            m.addItem(.separator())
            add(m, "Move to Trash", #selector(PaneView.moveToTrash(_:)), back)
            add(m, "Empty Trash…", #selector(PaneView.emptyTrash(_:)), back, [.command, .shift])
            add(m, "Delete Immediately…", #selector(PaneView.deleteNow(_:)), back, [.command, .option])
            m.addItem(.separator())
            add(m, "Close Tab", #selector(BrowserWindow.closeCurrentTab(_:)), "w")
            add(m, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
            add(m, "Reopen Closed Tab", #selector(BrowserWindow.reopenTab(_:)), "t", [.command, .shift])
        }
        menu("Edit") { m in
            add(m, "Undo", #selector(BrowserWindow.undoFile(_:)), "z")
            add(m, "Redo", #selector(BrowserWindow.redoFile(_:)), "z", [.command, .shift])
            m.addItem(.separator())
            add(m, "Cut", #selector(PaneView.cut(_:)), "x")
            add(m, "Copy", #selector(PaneView.copy(_:)), "c")
            add(m, "Paste", #selector(PaneView.paste(_:)), "v")
            add(m, "Paste and Move", #selector(PaneView.pasteMoving(_:)), "v", [.command, .option])
            add(m, "Copy Path", #selector(PaneView.copyPath(_:)), "c", [.command, .option])
            add(m, "Select All", #selector(NSResponder.selectAll(_:)), "a")
            m.addItem(.separator())
            add(m, "Search", #selector(PaneView.find(_:)), "f")
            add(m, "Recent Files", #selector(PaneView.showRecent(_:)), "f", [.command, .shift])
            add(m, "Find Duplicates", #selector(PaneView.findDuplicates(_:)))
            add(m, "Command Palette", #selector(BrowserWindow.palette(_:)), "k")
        }
        menu("View") { m in
            for (i, (t, s)) in [("List", #selector(PaneView.lookList(_:))), ("Grid", #selector(PaneView.lookGrid(_:))), ("Columns", #selector(PaneView.lookColumns(_:))), ("Size", #selector(PaneView.lookSize(_:)))].enumerated() {
                add(m, t, s, "\(i + 1)", [.command, .control])
            }
            let sort = m.addItem(withTitle: "Sort By", action: nil, keyEquivalent: ""), keys = NSMenu()
            for (i, k) in SortKey.allCases.enumerated() { add(keys, k.title, #selector(PaneView.sortBy(_:)), "\(i + 1)", [.command, .option]).representedObject = k.rawValue }
            keys.addItem(.separator())
            add(keys, "Dividers", #selector(PaneView.toggleGrouped(_:)))
            add(keys, "Folders First", #selector(PaneView.toggleFoldersFirst(_:)))
            sort.submenu = keys
            m.addItem(.separator())
            add(m, "Split View", #selector(BrowserWindow.toggleSplit(_:)), "\\")
            add(m, "Switch Pane", #selector(BrowserWindow.focusOtherPane(_:)), "\\", [.command, .control])
            add(m, "Move to Other Pane", #selector(BrowserWindow.moveToOtherPane(_:)), "m", [.command, .option])
            add(m, "Copy to Other Pane", #selector(BrowserWindow.copyToOtherPane(_:)), "c", [.command, .control])
            m.addItem(.separator())
            add(m, "Sidebar", #selector(BrowserWindow.toggleSidebar(_:)), "s", [.command, .control])
            add(m, "Details", #selector(BrowserWindow.toggleInspector(_:)), "i")
            add(m, "Shelf", #selector(BrowserWindow.toggleShelf(_:)), "s", [.command, .option])
            add(m, "Hidden Files", #selector(BrowserWindow.toggleHidden(_:)), ".", [.command, .shift])
            add(m, "Folder Sizes", #selector(BrowserWindow.toggleFolderSizes(_:)), "j", [.command, .shift])
            add(m, "Roomy Rows", #selector(BrowserWindow.toggleRoomy(_:)))
            m.addItem(.separator())
            add(m, "Bigger Icons", #selector(PaneView.biggerIcons(_:)), "=")
            add(m, "Smaller Icons", #selector(PaneView.smallerIcons(_:)), "-")
            add(m, "Refresh", #selector(PaneView.reload(_:)), "r")
        }
        menu("Go") { m in
            add(m, "Back", #selector(PaneView.goBack(_:)), "[")
            add(m, "Forward", #selector(PaneView.goForward(_:)), "]")
            add(m, "Enclosing Folder", #selector(PaneView.goUp(_:)), arrow(NSUpArrowFunctionKey))
            add(m, "Open Selected", #selector(PaneView.openSelection(_:)), arrow(NSDownArrowFunctionKey))
            add(m, "Home", #selector(PaneView.goHome(_:)), "h", [.command, .shift])
            add(m, "Go to Folder…", #selector(PaneView.goToFolder(_:)), "g", [.command, .shift])
            m.addItem(.separator())
            add(m, "Next Tab", #selector(BrowserWindow.nextTab(_:)), "\t", .control)
            add(m, "Previous Tab", #selector(BrowserWindow.previousTab(_:)), "\t", [.control, .shift])
            for n in 1...9 { let i = add(m, "Tab \(n)", #selector(BrowserWindow.tabNumber(_:)), "\(n)", .command, tag: n); i.isHidden = true; i.allowsKeyEquivalentWhenHidden = true }
        }
        menu("Window") { m in
            add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            add(m, "Zoom", #selector(NSWindow.performZoom(_:)))
            add(m, "Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
            NSApp.windowsMenu = m
        }
        return bar
    }
}
