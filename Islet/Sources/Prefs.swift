import Foundation

enum Prefs {
    private static let d = UserDefaults.standard
    static var keepHours: Int {              // 0 = until removed
        get { d.object(forKey: "keepHours") as? Int ?? 24 } set { d.set(newValue, forKey: "keepHours") }
    }
    static var liveStats: Bool { get { d.bool(forKey: "liveStats") } set { d.set(newValue, forKey: "liveStats") } }
    static var quietTracks: Bool { get { d.bool(forKey: "quietTracks") } set { d.set(newValue, forKey: "quietTracks") } }
    static var noHaptics: Bool { get { d.bool(forKey: "noHaptics") } set { d.set(newValue, forKey: "noHaptics") } }
    static var tab: Int { get { d.integer(forKey: "tab") } set { if newValue != tab { d.set(newValue, forKey: "tab") } } }
    static var timerMinutes: Int { get { d.object(forKey: "timerMinutes") as? Int ?? 25 } set { d.set(newValue, forKey: "timerMinutes") } }
}
