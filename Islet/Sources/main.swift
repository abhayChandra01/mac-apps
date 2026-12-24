import AppKit

if Helpers.run(CommandLine.arguments) { exit(0) }

final class App: NSObject, NSApplicationDelegate {
    let panel = NotchPanel(), view = NotchView()
    func applicationDidFinishLaunching(_ n: Notification) {
        panel.contentView = view
        view.arrange()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [view] _ in view.arrange() }
        NowPlaying.shared.begin()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
