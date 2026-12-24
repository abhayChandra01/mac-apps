import AppKit

/// Files being held. Files copied in Finder are referenced, not duplicated; clipboard images, text and
/// promised files are written to the shelf's own folder and deleted from there when removed.
final class Shelf {
    static let shared = Shelf()

    struct Item {
        let id: String
        var url: URL
        var bookmark: Data?
        let added: Double
        let owned: Bool
        var name: String { url.lastPathComponent }
    }
    private(set) var items: [Item] = []
    var onChange: (() -> Void)?
    private var expiry: Timer?
    private var seen = 0                      // pasteboard change already shelved

    private let dir: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Islet", isDirectory: true)
        try? FileManager.default.createDirectory(at: u.appendingPathComponent("Files"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: u.appendingPathComponent("Thumbs"), withIntermediateDirectories: true)
        return u
    }()
    private var index: URL { dir.appendingPathComponent("shelf.plist") }
    func thumbURL(_ i: Item) -> URL { dir.appendingPathComponent("Thumbs/\(i.id)") }

    init() {
        if let d = try? Data(contentsOf: index), let list = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [[String: Any]] {
            for e in list {
                guard let id = e["id"] as? String, let path = e["path"] as? String, let added = e["added"] as? Double else { continue }
                items.append(Item(id: id, url: URL(fileURLWithPath: path), bookmark: e["bookmark"] as? Data, added: added, owned: e["owned"] as? Bool ?? false))
            }
        }
        refresh()
    }

    private func save() {
        let list = items.map { i -> [String: Any] in
            var e: [String: Any] = ["id": i.id, "path": i.url.path, "added": i.added, "owned": i.owned]
            if let b = i.bookmark { e["bookmark"] = b }
            return e
        }
        if let d = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) { try? d.write(to: index, options: .atomic) }
    }

    /// Follows files that moved, drops ones that are gone or expired.
    func refresh() {
        let limit = Prefs.keepHours, now = Date().timeIntervalSince1970
        var gone: [Item] = [], moved = false
        items = items.compactMap { i in
            var i = i
            if limit > 0, now - i.added > Double(limit) * 3600 { gone.append(i); return nil }
            if access(i.url.path, F_OK) != 0 {
                var stale = false
                guard let b = i.bookmark, let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
                      access(u.path, F_OK) == 0 else { gone.append(i); return nil }
                i.url = u; moved = true
            }
            return i
        }
        gone.forEach(discard)
        if moved || !gone.isEmpty { save() }
        if !gone.isEmpty { onChange?() }
        schedule()
    }

    private func schedule() {
        expiry?.invalidate(); expiry = nil
        guard Prefs.keepHours > 0, let first = items.map(\.added).min() else { return }
        let t = Timer(timeInterval: max(first + Double(Prefs.keepHours) * 3600 - Date().timeIntervalSince1970, 1) + 1, repeats: false) { [weak self] _ in self?.refresh() }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        expiry = t
    }

    private func discard(_ i: Item) {
        unlink(thumbURL(i).path)
        if i.owned { try? FileManager.default.removeItem(at: i.url.deletingLastPathComponent()) }   // owned files sit alone in Files/<uuid>/
    }

    func add(_ urls: [URL], owned: Bool = false) {
        var added = false
        for u in urls where owned || !items.contains(where: { $0.url.path == u.path }) {
            items.insert(Item(id: UUID().uuidString, url: u, bookmark: try? u.bookmarkData(options: .minimalBookmark),
                              added: Date().timeIntervalSince1970, owned: owned), at: 0)
            added = true
        }
        guard added else { return }
        save(); schedule(); onChange?()
    }

    func remove(_ id: String) {
        guard let n = items.firstIndex(where: { $0.id == id }) else { return }
        discard(items.remove(at: n))
        save(); schedule(); onChange?()
    }

    func clear() {
        items.forEach(discard); items = []
        save(); schedule(); onChange?()
    }

    /// A private folder for one new file, so that names never collide.
    func slot(_ name: String) -> URL {
        let d = dir.appendingPathComponent("Files/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(name)
    }

    static func stamp() -> String {
        var t = time(nil), l = tm(), b = [CChar](repeating: 0, count: 32)
        localtime_r(&t, &l)
        strftime(&b, 32, "%Y-%m-%d at %H.%M.%S", &l)
        return String(cString: b)
    }

    // MARK: clipboard

    enum Clip { case files, image, link, text }

    /// Looks at types only; contents are read when the person presses Paste.
    static func clip(_ pb: NSPasteboard = .general) -> Clip? {
        guard let t = pb.types else { return nil }
        if t.contains(.fileURL) { return .files }
        if t.contains(.png) || t.contains(.tiff) { return .image }
        if t.contains(.URL) { return .link }
        if t.contains(.string) { return .text }
        return nil
    }
    var freshClip: Clip? { NSPasteboard.general.changeCount == seen ? nil : Self.clip() }

    @discardableResult
    func paste() -> Bool {
        let pb = NSPasteboard.general
        guard take(pb) else { return false }
        seen = pb.changeCount
        return true
    }

    @discardableResult
    func take(_ pb: NSPasteboard) -> Bool {
        if let u = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { add(u); return true }
        if let p = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !p.isEmpty {
            for r in p {
                let d = slot("x").deletingLastPathComponent()
                r.receivePromisedFiles(atDestination: d, options: [:], operationQueue: .main) { [weak self] u, e in if e == nil { self?.add([u], owned: true) } }
            }
            return true
        }
        for (type, ext) in [(NSPasteboard.PasteboardType.png, "png"), (.tiff, "tiff")] {
            if let d = pb.data(forType: type) { return write(d, "Image \(Self.stamp()).\(ext)") }
        }
        if let s = pb.string(forType: .URL) ?? pb.string(forType: .string).flatMap({ $0.hasPrefix("https://") && !$0.contains(where: \.isWhitespace) ? $0 : nil }),
           let u = URL(string: s), let d = try? PropertyListSerialization.data(fromPropertyList: ["URL": s], format: .xml, options: 0) {
            return write(d, "\(u.host ?? "Link").webloc")
        }
        if let s = pb.string(forType: .string), !s.isEmpty {
            let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Text"
            let safe = String(line.map { "/:\\".contains($0) ? "-" : $0 }.prefix(32)).trimmingCharacters(in: .whitespaces)
            return write(Data(s.utf8), "\(safe.isEmpty || safe.hasPrefix(".") ? "Text" : safe).txt")
        }
        return false
    }

    private func write(_ d: Data, _ name: String) -> Bool {
        let u = slot(name)
        guard (try? d.write(to: u)) != nil else { return false }
        add([u], owned: true)
        return true
    }

    /// Snippets go back out as text as well as a file.
    func writer(_ i: Item) -> NSPasteboardItem {
        let p = NSPasteboardItem()
        p.setString(i.url.absoluteString, forType: .fileURL)
        if i.owned, let d = try? Data(contentsOf: i.url, options: .mappedIfSafe), d.count < 200_000 {
            if i.url.pathExtension == "txt" { p.setString(String(decoding: d, as: UTF8.self), forType: .string) }
            if i.url.pathExtension == "webloc", let x = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: String], let s = x["URL"] {
                p.setString(s, forType: .URL); p.setString(s, forType: .string)
            }
        }
        return p
    }

    // MARK: thumbnails (made by a child process, memory-mapped here)

    static let thumbSide = 112
    func thumb(_ i: Item) -> CGImage? {
        guard let d = try? Data(contentsOf: thumbURL(i), options: .alwaysMapped), d.count == Self.thumbSide * Self.thumbSide * 4 else { return nil }
        return NowPlaying.image(d)
    }
    func makeThumbs(_ list: [Item], done: @escaping () -> Void) {
        let need = list.filter { access(thumbURL($0).path, F_OK) != 0 }
        guard !need.isEmpty else { return }
        Child.helper(["--thumbs", "\(Self.thumbSide)"] + need.flatMap { [$0.url.path, thumbURL($0).path] }) { _ in done() }
    }
}
