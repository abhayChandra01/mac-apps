import Foundation

enum SortKey: String, Codable, CaseIterable {
    case name, size, added, modified, created, kind
    var title: String {
        switch self {
        case .name: return "Name"
        case .added: return "Date Added"
        case .modified: return "Modified"
        case .created: return "Created"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
    var isDate: Bool { self == .added || self == .modified || self == .created }
    /// What the two directions mean for this key, ascending first.
    var directions: [String] {
        switch self {
        case .name, .kind: return ["A to Z", "Z to A"]
        case .size: return ["Smallest first", "Largest first"]
        case .added, .modified, .created: return ["Oldest first", "Newest first"]
        }
    }
    /// Dates and sizes are most useful from the top down.
    var startsAscending: Bool { self == .name || self == .kind }
}

struct SortOrder: Codable, Equatable {
    var key: SortKey = .name
    var ascending = true
    var foldersFirst = true
    /// Dividers such as "Today" between files.
    var grouped = true
}
extension SortOrder {
    /// Windows saved by an older version have no `grouped` value.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(key: try c.decode(SortKey.self, forKey: .key), ascending: try c.decode(Bool.self, forKey: .ascending),
                  foldersFirst: try c.decode(Bool.self, forKey: .foldersFirst), grouped: try c.decodeIfPresent(Bool.self, forKey: .grouped) ?? true)
    }
}

enum Sorter {
    /// Compares like Finder: ignores case and reads digits as numbers, so "file 9" comes before "file 10".
    static func natural(_ a: String, _ b: String) -> Int {
        var a = a, b = b
        return a.withUTF8 { x in b.withUTF8 { y in natural(x, y) } }
    }

    static func natural(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
        var i = 0, j = 0
        let n = a.count, m = b.count
        while i < n && j < m {
            var x = a[i], y = b[j]
            if x &- 48 < 10 && y &- 48 < 10 {
                while i < n && a[i] == 48 { i += 1 }
                while j < m && b[j] == 48 { j += 1 }
                let si = i, sj = j
                while i < n && a[i] &- 48 < 10 { i += 1 }
                while j < m && b[j] &- 48 < 10 { j += 1 }
                if i - si != j - sj { return (i - si) - (j - sj) }
                for k in 0..<(i - si) where a[si + k] != b[sj + k] { return Int(a[si + k]) - Int(b[sj + k]) }
                continue
            }
            if x &- 65 < 26 { x |= 32 }
            if y &- 65 < 26 { y |= 32 }
            if x != y { return Int(x) - Int(y) }
            i += 1; j += 1
        }
        return (n - i) - (m - j)
    }

    /// Sorts through plain arrays of bytes and numbers, so comparing two files touches no strings,
    /// and splits big folders across processor cores.
    static func sort(_ entries: [Entry], by order: SortOrder, folderSizes: [String: Int64] = [:], now: Date = Date()) -> [Entry] {
        let n = entries.count
        if n < 2 { return entries }
        // Every name back to back in one buffer. Accented names sort next to their plain letters.
        var bytes: [UInt8] = [], starts: [Int32] = []
        bytes.reserveCapacity(n * 20)
        starts.reserveCapacity(n + 1)
        for e in entries {
            starts.append(Int32(bytes.count))
            var name = e.name
            let ascii = name.withUTF8 { $0.allSatisfy { $0 < 128 } }
            if ascii { name.withUTF8 { bytes.append(contentsOf: $0) } }
            else { bytes.append(contentsOf: name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).utf8) }
        }
        starts.append(Int32(bytes.count))
        let first = order.foldersFirst
        let folder: [Bool] = first ? entries.map(\.isFolder) : []
        let number: [Int64]
        switch order.key {
        case .name: number = []
        case .modified, .created, .added: number = entries.map { $0.time(order.key) }
        case .size: number = entries.map { $0.size >= 0 ? $0.size : (folderSizes[$0.path] ?? -1) }
        case .kind: number = entries.map { Int64($0.kind.rawValue) }
        }
        let exts: [String] = order.key == .kind ? entries.map(\.ext) : []
        let up = order.ascending, key = order.key
        let groups = Grouping(order, now: now), split = groups != nil
        let group: [Int32] = groups.map { g in (0..<n).map { g.rank(entries[$0], size: number[$0]) } } ?? []

        var index = [Int32](unsafeUninitializedCapacity: n) { b, count in
            for i in 0..<n { b[i] = Int32(i) }
            count = n
        }
        bytes.withUnsafeBufferPointer { kb in
            starts.withUnsafeBufferPointer { sb in
                func byName(_ i: Int, _ j: Int) -> Bool {
                    let a = UnsafeBufferPointer(rebasing: kb[Int(sb[i])..<Int(sb[i + 1])]), b = UnsafeBufferPointer(rebasing: kb[Int(sb[j])..<Int(sb[j + 1])])
                    let c = natural(a, b)
                    return c != 0 ? c < 0 : entries[i].name < entries[j].name
                }
                let less: (Int32, Int32) -> Bool = { x, y in
                    let i = Int(x), j = Int(y)
                    if split && group[i] != group[j] { return (group[i] < group[j]) == up }
                    if first && folder[i] != folder[j] { return folder[i] }
                    switch key {
                    case .name: return up ? byName(i, j) : byName(j, i)
                    case .modified, .created, .added, .size:
                        if number[i] != number[j] { return (number[i] < number[j]) == up }
                    case .kind:
                        if number[i] != number[j] { return (number[i] < number[j]) == up }
                        if exts[i] != exts[j] { return (exts[i] < exts[j]) == up }
                    }
                    return byName(i, j)
                }
                let parts = n >= 6000 ? min(4, max(1, ProcessInfo.processInfo.activeProcessorCount)) : 1
                if parts == 1 { index.sort(by: less); return }
                let step = (n + parts - 1) / parts
                index.withUnsafeMutableBufferPointer { buf in
                    DispatchQueue.concurrentPerform(iterations: parts) { p in
                        let lo = p * step, hi = min(n, lo + step)
                        if lo < hi { var run = UnsafeMutableBufferPointer(rebasing: buf[lo..<hi]); run.sort(by: less) }
                    }
                }
                // Merge the sorted runs two at a time.
                var runs: [Range<Int>] = stride(from: 0, to: n, by: step).map { $0..<min(n, $0 + step) }
                var from = index, to = [Int32](repeating: 0, count: n)
                while runs.count > 1 {
                    var next: [Range<Int>] = []
                    var r = 0
                    while r < runs.count {
                        let a = runs[r]
                        guard r + 1 < runs.count else {
                            for k in a { to[k] = from[k] }
                            next.append(a); r += 1; continue
                        }
                        let b = runs[r + 1]
                        var i = a.lowerBound, j = b.lowerBound, k = a.lowerBound
                        while i < a.upperBound && j < b.upperBound {
                            if less(from[j], from[i]) { to[k] = from[j]; j += 1 } else { to[k] = from[i]; i += 1 }
                            k += 1
                        }
                        while i < a.upperBound { to[k] = from[i]; i += 1; k += 1 }
                        while j < b.upperBound { to[k] = from[j]; j += 1; k += 1 }
                        next.append(a.lowerBound..<b.upperBound)
                        r += 2
                    }
                    runs = next
                    swap(&from, &to)
                }
                index = from
            }
        }
        return index.map { entries[Int($0)] }
    }
}
