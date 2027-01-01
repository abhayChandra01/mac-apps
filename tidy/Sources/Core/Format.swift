import Foundation

enum Format {
    static func bytes(_ n: Int64) -> String {
        if n < 0 { return "–" }
        if n < 1000 { return "\(n) B" }
        var v = Double(n) / 1000, unit = 0
        let units = ["KB", "MB", "GB", "TB", "PB"]
        while v >= 999.5 && unit < units.count - 1 { v /= 1000; unit += 1 }
        return (v < 9.95 && unit > 0 ? String(format: "%.1f", v) : String(format: "%.0f", v)) + " " + units[unit]
    }

    private static let time = make("jmm"), day = make("dMMM"), full = make("dMMMyyyy")
    private static func make(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    static func date(_ t: Int64, now: Date = Date()) -> String {
        if t <= 0 { return "–" }
        let d = Date(timeIntervalSince1970: TimeInterval(t)), cal = Calendar.current
        let start = cal.startOfDay(for: now)
        if d >= start && d < start.addingTimeInterval(86400) { return "Today, " + time.string(from: d) }
        if d >= start.addingTimeInterval(-86400) && d < start { return "Yesterday, " + time.string(from: d) }
        if cal.component(.year, from: d) == cal.component(.year, from: now) { return day.string(from: d) + ", " + time.string(from: d) }
        return full.string(from: d)
    }

    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n.formatted()) \(n == 1 ? one : many ?? one + "s")"
    }

    /// A path as people think of it, from a folder they know: "Desktop › Work › Plan.pdf".
    static func trail(_ path: String, home: String = NSHomeDirectory()) -> String {
        var p = path
        let cloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        if p == home { return "Home" }
        if Paths.isInside(p, cloud) { p = "iCloud Drive" + p.dropFirst(cloud.count) }
        else if Paths.isInside(p, home) { p = String(p.dropFirst(home.count)) }
        else if p.hasPrefix("/Volumes/") { p = String(p.dropFirst(9)) }
        return p.split(separator: "/").joined(separator: " › ")
    }

    /// Paths under the home folder read as "~/…".
    static func short(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
