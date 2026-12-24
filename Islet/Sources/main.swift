import AppKit

// macOS picks a speed-first allocator that leaves about 2 MB of half-empty pages behind. The compact mode can only be
// chosen before a process starts, so start over once with it set. Same pid, and it takes about a millisecond.
if getenv("MallocSpaceEfficient") == nil {
    setenv("MallocSpaceEfficient", "1", 1)
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETEXEC))
    var pid = pid_t(0)
    posix_spawn(&pid, Child.me, nil, &attr, CommandLine.unsafeArgv, environ)
}
unsetenv("MallocSpaceEfficient")          // apps opened from here should keep their own defaults

final class App: NSObject, NSApplicationDelegate {
    let panel = NotchPanel(), view = NotchView()
    func applicationDidFinishLaunching(_ n: Notification) {
        panel.contentView = view
        view.arrange()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [view] _ in view.arrange() }
        NowPlaying.shared.begin()
        #if BENCH
        bench(view)
        #endif
    }
}

#if BENCH
func bench(_ v: NotchView) {
    func say(_ s: String) { print("\(s)=\(Int(Sampler.ownFootprint() / 1024))", terminator: " "); fflush(stdout) }
    var t = 4.0
    func at(_ d: Double, _ f: @escaping () -> Void) { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    at(0) { say("idle") }
    // us<n>: microseconds from "open" to the finished layer tree being handed to the window server.
    func timed(_ i: Int, _ n: String = "us") { let t = CACurrentMediaTime(); v.open(i); CATransaction.flush(); print("\(n)\(i)=\(Int((CACurrentMediaTime() - t) * 1e6))", terminator: " ") }
    for i in 0..<6 { at(0.3) { timed(i) }; at(0.9) { say("t\(i)"); v.close() }; at(0.6) {} }
    at(2) { say("closed") }
    for r in 0..<2 { for i in 0..<6 { at(0.2) { r == 1 ? timed(i, "again") : v.open(i) }; at(0.5) { v.close() }; at(0.5) {} } }
    at(3) { say("cycled"); print(""); exit(0) }
}
#endif
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
