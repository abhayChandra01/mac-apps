import AppKit

if Helpers.run(CommandLine.arguments) { exit(0) }

#if P1
// macOS picks a speed-first allocator that leaves about 2 MB of half-empty pages behind. The compact mode can only be
// chosen before a process starts, so start over once with it set. Same pid, and it takes about a millisecond.
if getenv("MallocSpaceEfficient") == nil {
    setenv("MallocSpaceEfficient", "1", 1)
    #if P4
    setenv("OS_ACTIVITY_MODE", "disable", 1)
    #endif
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETEXEC))
    var pid = pid_t(0)
    posix_spawn(&pid, Child.me, nil, &attr, CommandLine.unsafeArgv, environ)
}
#endif

final class App: NSObject, NSApplicationDelegate {
    let panel = NotchPanel(), view = NotchView()
    func applicationDidFinishLaunching(_ n: Notification) {
        panel.contentView = view
        view.arrange()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [view] _ in view.arrange() }
        #if !NOAUDIO
        NowPlaying.shared.begin()
        #endif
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
    for i in 0..<6 { at(0.3) { v.open(i) }; at(0.9) { say("t\(i)"); v.close() }; at(0.6) {} }
    at(2) { say("closed") }
    for _ in 0..<2 { for i in 0..<6 { at(0.2) { v.open(i) }; at(0.5) { v.close() }; at(0.5) {} } }
    at(3) { say("cycled"); print(""); exit(0) }
}
#endif
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
