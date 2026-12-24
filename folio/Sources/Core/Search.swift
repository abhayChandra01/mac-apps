import Foundation

/// A parsed search such as `invoice kind:pdf >2mb week`.
struct Query {
    var terms: [String] = []
    var kinds: Set<Kind> = []
    var exts: Set<String> = []
    var minSize: Int64?
    var maxSize: Int64?
    var after: Int64?

    var isEmpty: Bool { terms.isEmpty && kinds.isEmpty && exts.isEmpty && minSize == nil && maxSize == nil && after == nil }

    static let kindWords: [String: Set<Kind>] = [
        "folder": [.folder], "folders": [.folder], "image": [.image], "images": [.image], "photo": [.image], "video": [.video], "videos": [.video],
        "audio": [.audio], "music": [.audio], "pdf": [.pdf], "doc": [.document, .pdf, .text], "docs": [.document, .pdf, .text, .sheet, .slides],
        "document": [.document, .pdf, .text], "sheet": [.sheet], "slides": [.slides], "code": [.code], "text": [.text],
        "archive": [.archive], "zip": [.archive], "app": [.app], "font": [.font], "disk": [.disk],
    ]

    init(_ text: String, now: Int64 = Int64(Date().timeIntervalSince1970)) {
        for word in text.split(separator: " ") {
            let w = word.lowercased()
            if w.hasPrefix("kind:") {
                kinds.formUnion(Query.kindWords[String(w.dropFirst(5))] ?? [])
            } else if w.hasPrefix("ext:") {
                let e = w.dropFirst(4)
                if !e.isEmpty { exts.insert(String(e.hasPrefix(".") ? e.dropFirst() : e)) }
            } else if w.hasPrefix(">"), let v = Query.bytes(w.dropFirst()) {
                minSize = v
            } else if w.hasPrefix("<"), let v = Query.bytes(w.dropFirst()) {
                maxSize = v
            } else if w.hasPrefix("date:") {
                let day: Int64 = 86400
                switch w.dropFirst(5) {
                case "today": after = now - day
                case "week": after = now - 7 * day
                case "month": after = now - 31 * day
                case "year": after = now - 366 * day
                default: break
                }
            } else {
                terms.append(w)
            }
        }
    }

    static func bytes(_ s: Substring) -> Int64? {
        let units: [(String, Double)] = [("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1)]
        for (u, f) in units where s.hasSuffix(u) {
            guard let v = Double(s.dropLast(u.count)), v.isFinite, v >= 0, v < 1e9 else { return nil }
            return Int64(v * f)
        }
        return Double(s).flatMap { $0 >= 0 && $0 < 1e15 ? Int64($0) : nil }
    }

    /// Higher is better. Nil means no match.
    func score(_ e: Entry) -> Int? {
        if !kinds.isEmpty && !kinds.contains(e.kind) { return nil }
        if !exts.isEmpty && !exts.contains(e.ext) { return nil }
        if let m = minSize, e.size < m { return nil }
        if let m = maxSize, e.size < 0 || e.size > m { return nil }
        if let a = after, e.modified < a { return nil }
        var total = 0
        for t in terms {
            guard let s = Query.match(t, e.name) else { return nil }
            total += s
        }
        return total
    }

    /// `term` must already be lowercased.
    static func match(_ term: String, _ name: String) -> Int? {
        var t = term, n = name
        let plain = t.withUTF8 { t in t.allSatisfy { $0 < 128 } }
        if !plain {
            return name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) == nil ? nil : 40
        }
        return t.withUTF8 { t in
            n.withUTF8 { n in
                let tc = t.count, nc = n.count
                if tc == 0 { return 0 }
                if tc > nc { return nil }
                func low(_ b: UInt8) -> UInt8 { b &- 65 < 26 ? b | 32 : b }
                var best: Int?
                var i = 0
                while i <= nc - tc {
                    if low(n[i]) == t[0] {
                        var k = 1
                        while k < tc && low(n[i + k]) == t[k] { k += 1 }
                        if k == tc {
                            if i == 0 { return tc == nc ? 120 : 100 }
                            let before = n[i - 1]
                            let boundary = before == 32 || before == 45 || before == 95 || before == 46
                            best = max(best ?? 0, boundary ? 70 : 40)
                        }
                    }
                    i += 1
                }
                return best
            }
        }
    }

    /// Loose match for the command palette: letters in order, rewarding runs and word starts.
    static func fuzzy(_ term: String, _ text: String) -> Int? {
        if term.isEmpty { return 0 }
        if let m = match(term.lowercased(), text) { return m * 10 - text.count }
        let t = Array(term.lowercased()), s = Array(text.lowercased())
        var ti = 0, score = 0, last = -2
        for (i, c) in s.enumerated() where ti < t.count && c == t[ti] {
            score += last == i - 1 ? 8 : (i == 0 || s[i - 1] == " " ? 6 : 1)
            last = i; ti += 1
        }
        return ti == t.count ? score - s.count / 4 : nil
    }
}

/// Walks a folder tree with a few threads and streams matches back.
final class Searcher {
    private let lock = NSCondition()
    private var stack: [String]
    private var busy = 0
    private var stopped = false
    private var found = 0
    let limit: Int
    private(set) var scanned = 0
    /// Folder names not worth walking into.
    var skip: Set<String> = []

    init(root: String, limit: Int = 5000) { stack = [root]; self.limit = limit }

    func cancel() { lock.lock(); stopped = true; lock.broadcast(); lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Blocks until finished. `onBatch` runs on the worker threads.
    func run(_ query: Query, hidden: Bool, threads: Int = 4, onBatch: @escaping ([Entry]) -> Void) {
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            while true {
                lock.lock()
                while stack.isEmpty && busy > 0 && !stopped { lock.wait() }
                if stopped || stack.isEmpty { lock.broadcast(); lock.unlock(); return }
                let dir = stack.removeLast()
                busy += 1
                lock.unlock()

                var hits: [Entry] = [], next: [String] = [], seen = 0
                try? Scan.each(dir) { raw in
                    seen += 1
                    let e = Scan.entry(raw, parent: dir)
                    if e.isHidden && !hidden { return true }
                    if query.score(e) != nil { hits.append(e) }
                    if hits.count == 1000 { let go = deliver(hits, onBatch); hits.removeAll(keepingCapacity: true); if !go { return false } }
                    if e.isFolder && !e.isLink && !skip.contains(e.name) && e.path != "/System/Volumes" && e.path != "/Volumes" { next.append(e.path) }
                    return true
                }
                lock.lock()
                scanned += seen
                stack.append(contentsOf: next)
                busy -= 1
                lock.broadcast()
                lock.unlock()
                _ = deliver(hits, onBatch)
            }
        }
    }

    /// Passes results on up to the limit. False once there is no point in looking further.
    private func deliver(_ hits: [Entry], _ onBatch: ([Entry]) -> Void) -> Bool {
        lock.lock()
        let part = hits.prefix(max(0, limit - found))
        found += part.count
        if found >= limit { stopped = true; lock.broadcast() }
        let go = !stopped
        lock.unlock()
        if !part.isEmpty { onBatch(Array(part)) }
        return go
    }
}
