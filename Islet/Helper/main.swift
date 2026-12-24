import AppKit
import CoreAudio
import QuickLookThumbnailing
import ServiceManagement
import Vision

/// `IsletHelper --something`: short-lived children for the jobs that need heavy frameworks. A separate binary, because
/// even linking Vision, Quick Look and ServiceManagement costs the resident app memory.
enum Helpers {
    static func run(_ a: [String]) -> Bool {
        guard a.count > 1, a[1].hasPrefix("--") else { return false }
        switch a[1] {
        case "--thumbs": thumbs(Int(a[2]) ?? 112, Array(a.dropFirst(3)))
        case "--airdrop": airdrop(a.dropFirst(2).map { URL(fileURLWithPath: $0) })
        case "--pick": pick()
        case "--ocr": ocr()
        case "--mic": mic(toggle: a.count > 2)
        case "--login": login(a.count > 2 ? a[2] : "")
        case "--dark": dark(toggle: a.count > 2)
        case "--lock": lock()
        default: return false
        }
        return true
    }

    private static func say(_ s: String) { print(s); fflush(stdout) }

    private static func thumbs(_ side: Int, _ pairs: [String]) {
        var left = pairs.count / 2
        if left == 0 { return }
        func save(_ img: CGImage?, _ dst: String) {
            defer { left -= 1; if left == 0 { exit(0) } }
            guard let img, let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            var d = Data(count: side * side * 4)
            d.withUnsafeMutableBytes { p in
                guard let c = CGContext(data: p.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: cs,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                c.interpolationQuality = .high
                let k = CGFloat(side) / CGFloat(max(img.width, img.height)), w = CGFloat(img.width) * k, h = CGFloat(img.height) * k
                let r = CGRect(x: (CGFloat(side) - w) / 2, y: (CGFloat(side) - h) / 2, width: w, height: h)
                c.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); c.clip()
                c.draw(img, in: r)
            }
            try? d.write(to: URL(fileURLWithPath: dst), options: .atomic)
        }
        _ = NSApplication.shared
        for n in stride(from: 0, to: pairs.count - 1, by: 2) {
            let src = URL(fileURLWithPath: pairs[n]), dst = pairs[n + 1]
            let r = QLThumbnailGenerator.Request(fileAt: src, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { t, _ in
                DispatchQueue.main.async {
                    if let t { save(t.cgImage, dst); return }
                    var rect = NSRect(x: 0, y: 0, width: side, height: side)
                    save(NSWorkspace.shared.icon(forFile: src.path).cgImage(forProposedRect: &rect, context: nil, hints: nil), dst)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(1) }
        RunLoop.main.run()
    }

    private final class AirDrop: NSObject, NSSharingServiceDelegate {
        func sharingService(_ s: NSSharingService, didShareItems items: [Any]) { exit(0) }
        func sharingService(_ s: NSSharingService, didFailToShareItems items: [Any], error: Error) { exit(1) }
    }
    private static func airdrop(_ urls: [URL]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let d = AirDrop()
        guard let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: urls) else { return }
        s.delegate = d
        DispatchQueue.main.async { app.activate(ignoringOtherApps: true); s.perform(withItems: urls) }
        withExtendedLifetime(d) { app.run() }
    }

    private static func pick() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let s = NSColorSampler()
        DispatchQueue.main.async {
            s.show { c in
                if let c = c?.usingColorSpace(.sRGB) {
                    let hex = String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(hex, forType: .string)
                    say(hex)
                }
                exit(0)
            }
        }
        app.run()
    }

    private static func ocr() {
        let tmp = NSTemporaryDirectory() + "islet-ocr-\(getpid()).png"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-x", tmp]
        try? p.run(); p.waitUntilExit()
        defer { unlink(tmp) }
        guard access(tmp, F_OK) == 0 else { say("cancelled"); return }
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(url: URL(fileURLWithPath: tmp)).perform([r])
        let s = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        if !s.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
        say("\(s.count)")
    }

    /// Prints 1 when the default input is muted.
    private static func mic(toggle: Bool) {
        func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
        var dev = AudioObjectID(0), n = UInt32(4), a = addr(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &dev)
        guard dev != 0 else { say("none"); return }
        var m = addr(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput), v = UInt32(0)
        if AudioObjectHasProperty(dev, &m), AudioObjectGetPropertyData(dev, &m, 0, nil, &n, &v) == 0 {
            if toggle { v = v == 0 ? 1 : 0; AudioObjectSetPropertyData(dev, &m, 0, nil, 4, &v) }
            say("\(v)"); return
        }
        // Devices without a mute switch: use the input level.
        var l = addr(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput), f = Float32(0)
        guard AudioObjectGetPropertyData(dev, &l, 0, nil, &n, &f) == 0 else { say("none"); return }
        if toggle { f = f > 0.01 ? 0 : 0.75; AudioObjectSetPropertyData(dev, &l, 0, nil, 4, &f) }
        say(f > 0.01 ? "0" : "1")
    }

    private static func login(_ a: String) {
        let s = SMAppService.mainApp
        if a == "on" { try? s.register() }
        if a == "off" { try? s.unregister() }
        say(s.status == .enabled ? "1" : "0")
    }

    private static func dark(toggle: Bool) {
        typealias Get = @convention(c) () -> Bool
        typealias Set = @convention(c) (Bool) -> Void
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let g = dlsym(h, "SLSGetAppearanceThemeLegacy"), let s = dlsym(h, "SLSSetAppearanceThemeLegacy") else { say("none"); return }
        let get = unsafeBitCast(g, to: Get.self), set = unsafeBitCast(s, to: Set.self)
        if toggle { set(!get()) }
        say(get() ? "1" : "0")
    }

    private static func lock() {
        typealias Lock = @convention(c) () -> Void
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY), let f = dlsym(h, "SACLockScreenImmediate") else { return }
        unsafeBitCast(f, to: Lock.self)()
    }
}

exit(Helpers.run(CommandLine.arguments) ? 0 : 64)
