import Foundation

/// The countdown. Nothing ticks for it unless something on screen shows the digits.
final class Focus {
    static let shared = Focus()
    private(set) var total = Double(Prefs.timerMinutes * 60)
    private(set) var running = false
    private var left = Double(Prefs.timerMinutes * 60)
    private var end = 0.0
    private var fire: Timer?
    var onChange: (() -> Void)?
    var onDone: (() -> Void)?

    // Wall clock, so that sleep counts.
    var remaining: Double { running ? max(0, end - Date().timeIntervalSince1970) : left }
    var active: Bool { running || left < total }
    var text: String {
        let s = Int(remaining.rounded(.up))
        return s >= 3600 ? "\(s / 3600):" + two(s / 60 % 60) + ":" + two(s % 60) : "\(s / 60):" + two(s % 60)
    }
    private func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    func set(minutes: Int) { pause(quiet: true); Prefs.timerMinutes = minutes; total = Double(minutes * 60); left = total; onChange?() }
    func start() {
        guard !running else { return }
        if left <= 0 { left = total }
        end = Date().timeIntervalSince1970 + left
        running = true
        arm(); onChange?()
    }
    func pause(quiet: Bool = false) {
        guard running else { return }
        left = remaining; running = false
        fire?.invalidate(); fire = nil
        if !quiet { onChange?() }
    }
    func reset() { pause(quiet: true); left = total; onChange?() }
    func add(_ s: Double) {
        if running { end += s; arm() } else { left += s }
        total = max(total, remaining)
        onChange?()
    }
    private func arm() {
        fire?.invalidate()
        let t = Timer(fire: Date(timeIntervalSince1970: end), interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.running = false; self.total = Double(Prefs.timerMinutes * 60); self.left = self.total; self.fire = nil
            Child.run("/usr/bin/afplay", ["/System/Library/Sounds/Glass.aiff"])
            self.onDone?(); self.onChange?()
        }
        RunLoop.main.add(t, forMode: .common)
        fire = t
    }
}
