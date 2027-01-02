import CryptoKit
import Foundation

/// Finds files with identical contents. Sizes are compared first, then a short sample, and only
/// likely matches are read in full.
enum Duplicates {
    static func find(in root: String, cancelled: () -> Bool = { false }) -> [[Entry]] {
        var bySize: [Int64: [Entry]] = [:], seen = Set<UInt64>()
        var stack = [root]
        while let dir = stack.popLast() {
            if cancelled() { return [] }
            try? Scan.each(dir) { raw in
                let e = Scan.entry(raw, parent: dir)
                if e.isHidden || e.isLink || e.isCloudOnly { return true }
                if e.isFolder { stack.append(e.path) } else if !e.isDirectory && e.size > 0 && seen.insert(e.inode).inserted {
                    // Hard links share an inode, so removing one frees nothing.
                    bySize[e.size, default: []].append(e)
                }
                return true
            }
        }
        var groups: [[Entry]] = []
        for (size, list) in bySize where list.count > 1 {
            if cancelled() { return [] }
            let sampled = Dictionary(grouping: list) { digest($0.path, limit: 64 * 1024) }
            for (key, some) in sampled where key != nil && some.count > 1 {
                if size <= 64 * 1024 { groups.append(some); continue }
                for (k, same) in Dictionary(grouping: some, by: { cancelled() ? nil : digest($0.path, limit: nil) }) where k != nil && same.count > 1 { groups.append(same) }
            }
        }
        // Biggest savings first. The oldest file leads each group, as the likely original.
        func looksCopied(_ e: Entry) -> Int { Paths.split(e.name, isDir: false).stem.range(of: #"( copy( \d+)?| \(\d+\)| \d)$"#, options: .regularExpression) == nil ? 0 : 1 }
        return groups.map { $0.sorted { ($0.created, looksCopied($0), $0.path) < ($1.created, looksCopied($1), $1.path) } }
            .sorted { $0[0].size * Int64($0.count - 1) > $1[0].size * Int64($1.count - 1) }
    }

    private static func digest(_ path: String, limit: Int?) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        if let limit {
            guard let d = try? h.read(upToCount: limit) else { return nil }
            sha.update(data: d)
        } else {
            while true {
                var done = false, failed = false
                autoreleasepool {
                    do { if let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) } else { done = true } } catch { failed = true }
                }
                if failed { return nil }
                if done { break }
            }
        }
        return Data(sha.finalize())
    }
}
