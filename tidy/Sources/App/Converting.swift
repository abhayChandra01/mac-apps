import AppKit

/// One run of the helper program. Converting there keeps Tidy itself small: whatever a big file needs is given back when the helper quits.
final class HelperRun: @unchecked Sendable {
    let job: ConvertJob
    private let process = Process(), lock = NSLock()
    private var stopped = false, started = false
    init(_ job: ConvertJob) { self.job = job }

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        if started && process.isRunning { process.terminate() }
    }

    /// Returns once the helper is done. `each` is called for every file as it finishes.
    func run(_ each: (ConvertReply) -> Void) {
        let input = Pipe(), output = Pipe(), name = "TidyConvert"
        let dir = Bundle.main.executableURL?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
        process.executableURL = dir.appendingPathComponent(name)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        // A helper that quits early must not take Tidy down with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        lock.lock()
        if stopped { lock.unlock(); return }
        do { try process.run(); started = true } catch {
            lock.unlock()
            each(ConvertReply(error: "Tidy's converter is missing. Install Tidy again."))
            return
        }
        lock.unlock()
        try? input.fileHandleForWriting.write(contentsOf: (try? JSONEncoder().encode(job)) ?? Data())
        try? input.fileHandleForWriting.close()
        var rest = Data(), seen = Set<Int>()
        while true {
            let d = output.fileHandleForReading.availableData
            if d.isEmpty { break }
            rest.append(d)
            while let n = rest.firstIndex(of: 10) {
                if let r = try? JSONDecoder().decode(ConvertReply.self, from: rest[rest.startIndex..<n]) { seen.insert(r.index); each(r) }
                rest = Data(rest[rest.index(after: n)...])
            }
        }
        process.waitUntilExit()
        job.clean()
        guard !isCancelled else { return }
        let all = job.combine || job.pages != nil ? 0..<1 : job.files.indices
        for i in all where !seen.contains(i) { each(ConvertReply(index: i, error: "\(Paths.name(job.files[i])) couldn't be converted.")) }
    }

    /// For editors: runs on the side and answers on the main thread.
    @MainActor func start(_ done: @escaping @MainActor ([String], String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var made: [String] = [], problem: String?
            self.run { r in if let p = r.path { made.append(p) }; if let e = r.error { problem = problem ?? e } }
            let m = made, e = problem
            DispatchQueue.main.async { if !self.isCancelled { done(m, e) } }
        }
    }
}

/// Where Pages, Numbers and Keynote are, if they are installed.
@MainActor enum Suites {
    private static var found: [Suite: String] = [:], checked = Date.distantPast
    private static func look() {
        guard Date().timeIntervalSince(checked) > 30 else { return }
        checked = Date()
        found = [:]
        for s in Suite.allCases {
            let n = s.rawValue.capitalized
            let urls = ["com.apple.iWork.\(n)", "com.apple.\(n)"].compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            if let u = urls.first { found[s] = u.path }
        }
    }
    static func has(_ s: Suite) -> Bool { look(); return found[s] != nil }
    static var paths: [String: String] { look(); return Dictionary(uniqueKeysWithValues: found.map { ($0.key.rawValue, $0.value) }) }
}

extension PaneView {
    /// What the whole selection can become.
    var targets: [Target] {
        let sel = current
        guard !sel.isEmpty, !sel.contains(where: \.isFolder) else { return [] }
        return Conversions.shared(Set(sel.map(\.ext)), has: Suites.has)
    }
    func canConvert(to i: NSMenuItem) -> Bool { (i.representedObject as? String).flatMap(Target.init).map { targets.contains($0) } ?? false }
    private var mergeable: Bool { current.count > 1 && current.allSatisfy { !$0.isFolder && (Conversions.pictures.contains($0.ext) || $0.ext == "pdf") } }
    var canEdit: Bool { mergeable || current.count == 1 && !current[0].isFolder && (current[0].ext == "pdf" || targets.contains(.pdf)) }

    func addConversions(to m: NSMenu, _ sel: [Entry]) {
        func item(_ menu: NSMenu, _ t: String, _ a: Selector, _ symbol: String? = nil) -> NSMenuItem {
            let i = menu.addItem(withTitle: t, action: a, keyEquivalent: "")
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return i
        }
        func title(_ t: Target) -> String { t.title + (sel.contains { Conversions.wordsOnly($0.ext, t, has: Suites.has) } ? " (text only)" : "") }
        let list = targets
        guard !list.isEmpty || canEdit else { return }
        if list.contains(.pdf) { _ = item(m, "Convert to " + title(.pdf), #selector(convertToPDF(_:)), "doc.richtext") }
        let others = list.filter { $0 != .pdf }
        if !others.isEmpty {
            let sub = NSMenu()
            for t in others { item(sub, title(t), #selector(convertTo(_:))).representedObject = t.rawValue }
            item(m, "Convert To", #selector(convertTo(_:)), "arrow.triangle.2.circlepath").submenu = sub
        }
        if canEdit { _ = item(m, mergeable ? "Combine and Edit…" : sel[0].ext == "pdf" ? "Edit PDF…" : "Convert and Edit…", #selector(convertAndEdit(_:)), "slider.horizontal.3") }
        m.addItem(.separator())
    }

    private func job(_ t: Target) -> ConvertJob {
        var j = ConvertJob(current.map(\.path), to: t)
        j.apps = Suites.paths
        return j
    }
    @objc func convertToPDF(_ s: Any?) { convert(job(.pdf)) }
    @objc func convertTo(_ s: NSMenuItem) { if let t = (s.representedObject as? String).flatMap(Target.init) { convert(job(t)) } }
    func convert(_ j: ConvertJob, title: String = "Convert", replacing: String? = nil) {
        Ops.shared.convert(j, title: title, replacing: replacing) { [weak self] in self?.showMade($0) }
    }

    @objc func pictureJob(_ s: NSMenuItem) {
        // Files that differ in kind keep their own kind, so each kind is a job of its own.
        for (t, list) in Dictionary(grouping: current, by: { e -> Target in ["heic", "heif"].contains(e.ext) ? .heic : ["jpg", "jpeg", "raw", "cr2", "cr3", "nef", "arw", "dng"].contains(e.ext) ? .jpeg : .png }) {
            var j = ConvertJob(list.map(\.path), to: t)
            j.picture = s.tag == 0 ? PictureEdit(size: 0.5) : PictureEdit(turn: 1)
            j.suffix = s.tag == 0 ? " small" : " rotated"
            convert(j)
        }
    }
    @objc func combinePDF(_ s: Any?) {
        var j = job(.pdf)
        j.combine = true
        j.name = "Combined"
        convert(j, title: "Combine")
    }

    @objc func convertAndEdit(_ s: Any?) {
        guard canEdit, let e = current.first, let w = root?.window_ else { return }
        let cell = items.cell(for: e), from = cell.map { $0.convert($0.iconFrame, to: nil) }
        let editor: Editor
        if mergeable { editor = PageEditor(current.map(\.path), combine: true) }
        else if Conversions.pictures.contains(e.ext) { editor = PictureEditor(e.path) }
        else if e.size < 1_500_000, Conversions.isText(e.ext) || Conversions.markdown.contains(e.ext), let t = try? String(contentsOfFile: e.path, encoding: .utf8) { editor = TextEditor(e.path, t) }
        else { editor = PageEditor([e.path], combine: false) }
        editor.pane = self
        editor.from = from
        w.show(editor)
    }
}
