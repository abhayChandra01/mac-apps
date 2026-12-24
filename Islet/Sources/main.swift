import AppKit

if Helpers.run(CommandLine.arguments) { exit(0) }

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
