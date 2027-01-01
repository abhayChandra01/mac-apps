import Foundation

/// A run of files under one divider, such as "Today" or "Over 10 GB".
struct Section: Equatable { var start: Int, title: String }

/// Decides which divider a file belongs under. Sorting compares the group first, so "folders first"
/// applies inside each group and a group is always one unbroken run.
struct Grouping {
    private let order: SortOrder
    /// Where each date group begins, newest first.
    private var starts: [Int64] = [], titles: [String] = []
    private static let steps: [Int64] = [1_000_000, 10_000_000, 100_000_000, 1_000_000_000, 10_000_000_000]
    private static let sizes = ["Under 1 MB", "1 to 10 MB", "10 to 100 MB", "100 MB to 1 GB", "1 to 10 GB", "Over 10 GB"]

    /// Names need no dividers, so sorting by name has no groups.
    init?(_ order: SortOrder, now: Date = Date(), calendar cal: Calendar = .current) {
        guard order.grouped, order.key != .name else { return nil }
        self.order = order
        guard order.key.isDate else { return }
        let today = cal.startOfDay(for: now)
        func add(_ d: Date, _ t: String) { starts.append(Int64(d.timeIntervalSince1970)); titles.append(t) }
        func back(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today) ?? today.addingTimeInterval(-86400 * Double(n)) }
        add(today, "Today")
        add(back(1), "Yesterday")
        add(back(7), "Previous 7 Days")
        add(back(30), "Previous 30 Days")
        // Then by month for this year and last year, and by year before that.
        let month = DateFormatter(), year = DateFormatter()
        for f in [month, year] { f.calendar = cal; f.timeZone = cal.timeZone }
        month.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        year.setLocalizedDateFormatFromTemplate("yyyy")
        let limit = back(30), thisYear = cal.component(.year, from: now)
        func first(_ y: Int, _ m: Int) -> Date? { cal.date(from: DateComponents(year: y, month: m, day: 1)) }
        for y in [thisYear, thisYear - 1] {
            for m in (1...12).reversed() { if let d = first(y, m), d < limit { add(d, month.string(from: d)) } }
        }
        for y in stride(from: thisYear - 2, through: 1970, by: -1) { if let d = first(y, 1) { add(d, year.string(from: d)) } }
    }

    /// Groups in sorting order: a higher rank is newer, bigger or later in the list of kinds.
    func rank(_ e: Entry, size: Int64) -> Int32 {
        let front: Int32 = order.ascending ? -1 : 99
        switch order.key {
        case .name: return 0
        case .kind: return e.isFolder && order.foldersFirst ? front : Int32(e.kind.rawValue)
        case .size:
            if size < 0 { return order.foldersFirst ? front : -1 }
            return Int32(Grouping.steps.firstIndex { size < $0 } ?? Grouping.steps.count)
        case .modified, .created, .added:
            let t = e.time(order.key)
            if t <= 0 { return 0 }
            var lo = 0, hi = starts.count
            while lo < hi { let m = (lo + hi) / 2; if starts[m] <= t { hi = m } else { lo = m + 1 } }
            return Int32(starts.count - lo)
        }
    }
    private func title(_ r: Int32, _ e: Entry) -> String {
        switch order.key {
        case .name: return ""
        case .kind: return e.kind.plural
        case .size: return r < 0 || r == 99 ? "Folders" : Grouping.sizes[Int(r)]
        case .modified, .created, .added: return r <= 0 ? "No Date" : titles[starts.count - Int(r)]
        }
    }

    /// Finds the dividers in an already sorted list by jumping from group to group.
    func sections(_ list: [Entry], size: (Entry) -> Int64) -> [Section] {
        var out: [Section] = [], i = 0
        while i < list.count {
            let r = rank(list[i], size: size(list[i]))
            out.append(Section(start: i, title: title(r, list[i])))
            var lo = i + 1, hi = list.count
            while lo < hi { let m = (lo + hi) / 2; if rank(list[m], size: size(list[m])) == r { lo = m + 1 } else { hi = m } }
            i = lo
        }
        return out
    }
}
