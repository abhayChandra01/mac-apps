import Foundation

/// Rules for renaming many files at once. Pure, so the sheet can preview every keystroke.
struct RenameRule: Equatable {
    enum Mode: Int, CaseIterable { case replace, add, number, letterCase }
    enum Case: Int, CaseIterable { case lower, upper, title }
    var mode: Mode = .replace
    var find = ""
    var with = ""
    var useRegex = false
    var prefix = ""
    var suffix = ""
    var base = "File"
    var start = 1
    var digits = 2
    var letterCase: Case = .lower

    func apply(_ names: [(name: String, isDir: Bool)]) -> [String] {
        let regex = useRegex && !find.isEmpty ? try? NSRegularExpression(pattern: find) : nil
        return names.enumerated().map { i, item in
            let (stem, ext) = Paths.split(item.name, isDir: item.isDir)
            switch mode {
            case .replace:
                if find.isEmpty { return item.name }
                if useRegex {
                    guard let regex else { return item.name }
                    return regex.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: with) + ext
                }
                return stem.replacingOccurrences(of: find, with: with, options: .caseInsensitive) + ext
            case .add:
                return prefix + stem + suffix + ext
            case .number:
                let raw = String(start + i)
                return base + (base.isEmpty ? "" : " ") + String(repeating: "0", count: max(0, digits - raw.count)) + raw + ext
            case .letterCase:
                switch letterCase {
                case .lower: return stem.lowercased() + ext
                case .upper: return stem.uppercased() + ext
                case .title: return stem.capitalized + ext
                }
            }
        }
    }

    /// Indices of new names that can't be used: empty, reserved, repeated, or taken by a file outside the selection.
    static func problems(old: [String], new: [String], existing: Set<String>) -> IndexSet {
        var bad = IndexSet(), seen: [String: Int] = [:]
        let outside = Set(existing.map { $0.lowercased() }).subtracting(old.map { $0.lowercased() })
        for (i, n) in new.enumerated() {
            let key = n.lowercased()
            if !isValid(n) || outside.contains(key) { bad.insert(i) }
            if let first = seen[key] { bad.insert(first); bad.insert(i) }
            seen[key] = i
        }
        return bad
    }

    static func isValid(_ n: String) -> Bool {
        !n.trimmingCharacters(in: .whitespaces).isEmpty && n != "." && n != ".." && !n.contains("/") && n.utf8.count <= 255
    }
}
