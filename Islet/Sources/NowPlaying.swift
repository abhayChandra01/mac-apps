import AppKit
import CoreAudio

/// What is playing, from any app. The metadata reader is a separate process that only lives while
/// audio is running or the panel is open; an idle Mac runs nothing at all.
final class NowPlaying {
    static let shared = NowPlaying()

    struct Track: Equatable {
        var title = "", artist = "", album = "", app = ""
        var duration = 0.0, rate = 0.0
        var playing = false
    }
    private(set) var track = Track()
    private(set) var art: CGImage?
    private(set) var tint = Palette.white(1)
    private var baseElapsed = 0.0, baseTime = CACurrentMediaTime()
    var hasTrack: Bool { !track.title.isEmpty }
    var elapsed: Double {
        let e = baseElapsed + (track.playing ? (CACurrentMediaTime() - baseTime) * track.rate : 0)
        return track.duration > 0 ? min(e, track.duration) : e
    }
    /// (track changed, artwork changed)
    var onChange: ((Bool, Bool) -> Void)?

    private var child: Child?
    private var buffer = Data()
    private var stopWork: DispatchWorkItem?
    private var device = AudioObjectID(0)
    private var failures = 0
    var panelOpen = false { didSet { if panelOpen { start(); if (art?.width ?? 208) < 208 { child?.send("a") } } else { stopSoon() } } }

    func begin() {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in self?.watchDevice() }
        watchDevice()
        for n in Self.announcers.values {
            DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if self.child == nil { self.start() } else { self.stopSoon() }
            }
        }
    }

    private func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private lazy var runningChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.audioChanged() }

    private func watchDevice() {
        var run = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        if device != 0 { AudioObjectRemovePropertyListenerBlock(device, &run, .main, runningChanged) }
        var a = address(kAudioHardwarePropertyDefaultOutputDevice), size = UInt32(4)
        device = 0
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &device)
        if device != 0 { AudioObjectAddPropertyListenerBlock(device, &run, .main, runningChanged) }
        audioChanged()
    }

    private var audioRunning: Bool {
        var a = address(kAudioDevicePropertyDeviceIsRunningSomewhere), size = UInt32(4), v = UInt32(0)
        guard device != 0 else { return false }
        return AudioObjectGetPropertyData(device, &a, 0, nil, &size, &v) == 0 && v != 0
    }

    private func audioChanged() { audioRunning ? start() : stopSoon() }

    /// Players that broadcast every change themselves. While one of these plays, the reader only wakes up per track.
    private static let announcers = ["com.apple.Music": "com.apple.Music.playerInfo", "com.spotify.client": "com.spotify.client.PlaybackStateChanged"]

    private var wanted: Bool {
        if panelOpen { return true }
        #if !NOANNOUNCE
        if track.playing, Self.announcers[track.app] != nil { return false }
        #endif
        return track.playing || audioRunning
    }

    private func stopSoon() {
        // Sound without metadata (a call, a game) gets a minute for a player to turn up.
        let noise = !panelOpen && !track.playing && audioRunning
        guard child != nil, !wanted || noise else { return }
        stopWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.wanted || (noise && !self.panelOpen && !self.track.playing) else { return }
            self.child?.stop()
            self.child = nil
        }
        stopWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (noise ? 60 : 6), execute: w)
    }

    #if P5
    /// The closed notch shows 22 points of artwork, so that is all it keeps.
    func shrinkArt() {
        guard let a = art, a.width > 44, let c = CGContext(data: nil, width: 44, height: 44, bitsPerComponent: 8, bytesPerRow: 176, space: a.colorSpace!, bitmapInfo: a.bitmapInfo.rawValue) else { return }
        c.interpolationQuality = .high
        c.draw(a, in: CGRect(x: 0, y: 0, width: 44, height: 44))
        art = c.makeImage()
    }
    #endif

    private func start() {
        stopWork?.cancel()
        guard child == nil, failures < 4, let lib = Bundle.main.path(forResource: "nowplaying", ofType: "dylib") else { return }
        let script = "use DynaLoader;my $h=DynaLoader::dl_load_file($ARGV[0],0) or exit 2;my $s=DynaLoader::dl_find_symbol($h,'islet_nowplaying') or exit 3;DynaLoader::dl_install_xsub('main::go',$s);go();"
        let c = Child()
        buffer.removeAll()
        let ok = c.start("/usr/bin/perl", ["-e", script, lib], wantsInput: true, data: { [weak self] in self?.receive($0) }, end: { [weak self, weak c] in
            guard let self, self.child === c else { return }
            self.child = nil
            self.failures += 1
        })
        if ok { child = c }
    }

    private func receive(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 10) {
            let f = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self).split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 10, let bytes = Int(f[6]) else { buffer.removeAll(); return }
            let start = nl + 1
            guard buffer.endIndex - start >= max(bytes, 0) else { return }
            var t = Track()
            t.playing = f[0] == "1"
            t.duration = Double(f[2]) ?? 0
            t.rate = Double(f[3]) ?? 1
            t.app = String(f[4]); t.title = String(f[7]); t.artist = String(f[8]); t.album = String(f[9])
            let artChanged = bytes >= 0
            if bytes > 0 { art = Self.image(Data(buffer[start..<start + bytes])) } else if bytes == 0 { art = nil }
            #if P5
            if !panelOpen { shrinkArt() }
            #endif
            tint = Palette.rgb(UInt32(f[5], radix: 16) ?? 0xffffff)
            // Rebuilt rather than trimmed, so a big artwork frame does not leave a big buffer behind.
            buffer = Data(buffer[(start + max(bytes, 0))...])
            failures = 0
            let changed = t.title != track.title || t.artist != track.artist
            baseElapsed = Double(f[1]) ?? 0
            baseTime = CACurrentMediaTime()
            track = t
            onChange?(changed, artChanged)
            if !t.playing || !panelOpen { stopSoon() }
        }
    }

    static func image(_ d: Data) -> CGImage? {
        let side = Int(Double(d.count / 4).squareRoot())
        guard side > 0, let p = CGDataProvider(data: d as CFData), let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: control
    private func command(_ n: Int) { start(); child?.send("c \(n)") }
    func toggle() {
        baseElapsed = elapsed; baseTime = CACurrentMediaTime()
        track.playing.toggle()
        if track.playing && track.rate == 0 { track.rate = 1 }
        command(2)
        onChange?(false, false)
    }
    func next() { command(4) }
    func previous() { command(5) }
    func seek(_ s: Double) {
        baseElapsed = s; baseTime = CACurrentMediaTime()
        child?.send("s \(s)")
    }
}
