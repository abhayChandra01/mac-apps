import AppKit

/// Keeps the apps that Tidy opened out of sight. They show their window for every document, and Keynote even comes
/// to the front, so asking once isn't enough. Apps that were open already are left alone.
final class Curtain {
    private let queue = DispatchQueue(label: "tidy.curtain", qos: .userInitiated)
    private var apps: [NSRunningApplication] = [], timer: DispatchSourceTimer?
    func hide(_ a: NSRunningApplication) {
        queue.sync {
            apps.append(a)
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.05)
            t.setEventHandler { [unowned self] in self.apps.forEach { $0.hide() } }
            t.resume()
            timer = t
        }
    }
    func stop() { queue.sync { timer?.cancel(); timer = nil; apps = [] } }
}
