import Foundation

enum SortKey: String, Codable, CaseIterable {
    case name, modified, created, size, kind
    var title: String {
        switch self {
        case .name: return "Name"
        case .modified: return "Modified"
        case .created: return "Created"
        case .size: return "Size"
        case .kind: return "Kind"
        }
    }
}

struct SortOrder: Codable, Equatable {
    var key: SortKey = .name
    var ascending = true
    var foldersFirst = true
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

    static func sort(_ entries: [Entry], by order: SortOrder, folderSizes: [String: Int64] = [:]) -> [Entry] {
        // Accented names sort next to their plain letters. Plain ASCII names skip the extra work.
        let keys: [String] = entries.map {
            var n = $0.name
            let ascii = n.withUTF8 { $0.allSatisfy { $0 < 128 } }
            return ascii ? n : n.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        }
        func size(_ e: Entry) -> Int64 { e.size >= 0 ? e.size : (folderSizes[e.path] ?? -1) }
        let sizes: [Int64] = order.key == .size ? entries.map(size) : []
        func byName(_ i: Int, _ j: Int) -> Bool {
            let c = natural(keys[i], keys[j])
            return c != 0 ? c < 0 : entries[i].name < entries[j].name
        }
        let up = order.ascending
        let sorted = entries.indices.sorted { i, j in
            let a = entries[i], b = entries[j]
            if order.foldersFirst && a.isFolder != b.isFolder { return a.isFolder }
            switch order.key {
            case .name:
                return up ? byName(i, j) : byName(j, i)
            case .modified:
                if a.modified != b.modified { return (a.modified < b.modified) == up }
            case .created:
                if a.created != b.created { return (a.created < b.created) == up }
            case .size:
                if sizes[i] != sizes[j] { return (sizes[i] < sizes[j]) == up }
            case .kind:
                if a.kind != b.kind { return (a.kind.rawValue < b.kind.rawValue) == up }
                let x = a.ext, y = b.ext
                if x != y { return (x < y) == up }
            }
            return byName(i, j)
        }
        return sorted.map { entries[$0] }
    }
}
