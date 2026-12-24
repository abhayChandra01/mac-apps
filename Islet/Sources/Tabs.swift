import AppKit
import IOKit.pwr_mgt

/// One page of the open panel. `layer` is 600 x 158 with y pointing down.
class Tab {
    static let count = 6
    static func make(_ i: Int, _ ui: NotchView) -> Tab {
        switch i {
        case 0: return MusicTab(ui)
        case 1: return ShelfTab(ui)
        case 2: return StatsTab(ui)
        case 3: return TimerTab(ui)
        case 4: return ToolsTab(ui)
        default: return SettingsTab(ui)
        }
    }
    let layer = Layer()
    unowned let ui: NotchView
    var parts: [CALayer] = []                 // animated in, one after the other
    var interval: Double { 0 }
    init(_ ui: NotchView) { self.ui = ui }
    func build() {}
    func reload() {}
    func tick() {}
    func close() {}
    func scroll(_ d: CGFloat) -> Bool { false }
    func add(_ l: CALayer) { layer.addSublayer(l); parts.append(l) }
    /// Starting another process takes a few milliseconds; the panel's first frame goes out before that.
    func afterFrame(_ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in if self != nil { f() } }
    }
}

// MARK: Music

final class MusicTab: Tab {
    private let art = Layer(), glow = Layer(), wash = Layer()
    private var track: Layer!
    private var title: Text!, artist: Text!, now: Text!, left: Text!
    private var bar: Button!, fill: Layer!, knob: Layer!, bars: Bars!
    private var playIcon: Shape!, pauseIcon: Shape!
    private var shownTitle = "", shownArt: CGImage?, scrubbing = false
    private var full: [CALayer] = [], empty: [CALayer] = []
    private static let barX: CGFloat = 196, barW: CGFloat = 330
    override var interval: Double { 1 }

    override func build() {
        // The cover lights the panel: a wide, soft wash of its colour behind everything.
        wash.frame = CGRect(x: -30, y: 28, width: 400, height: 84)
        wash.shadowPath = CGPath(ellipseIn: wash.bounds, transform: nil)
        wash.shadowRadius = 56; wash.shadowOpacity = 0.3; wash.shadowOffset = .zero
        layer.addSublayer(wash)
        glow.frame = CGRect(x: 30, y: 24, width: 92, height: 92)
        glow.cornerRadius = 20
        glow.shadowRadius = 22; glow.shadowOpacity = 0.55; glow.shadowOffset = .zero
        glow.shadowPath = CGPath(rect: glow.bounds, transform: nil)
        art.frame = CGRect(x: 22, y: 16, width: 108, height: 108)
        art.cornerRadius = 16; art.cornerCurve = .continuous; art.masksToBounds = true
        art.backgroundColor = Palette.card
        art.contentsGravity = .resizeAspectFill
        add(glow); add(art)
        title = makeText("", size: 17, weight: .semibold, frame: CGRect(x: 150, y: 17, width: 384, height: 22))
        artist = makeText("", size: 13, color: Palette.secondary, frame: CGRect(x: 150, y: 41, width: 384, height: 18))
        bars = Bars.make(center: CGPoint(x: 564, y: 30), color: Palette.primary, height: 18)
        now = makeText("0:00", size: 11, weight: .medium, color: Palette.secondary, frame: CGRect(x: 150, y: 71, width: 42, height: 14), digits: true)
        left = makeText("", size: 11, weight: .medium, color: Palette.secondary, frame: CGRect(x: 532, y: 71, width: 46, height: 14), align: .right, digits: true)

        bar = Button()
        bar.frame = CGRect(x: Self.barX, y: 68, width: Self.barW, height: 20)
        bar.over = Palette.clear
        bar.label = "Playback position"
        track = roundRect(CGRect(x: 0, y: 7.5, width: Self.barW, height: 5), 2.5, Palette.white(0.16))
        fill = roundRect(CGRect(x: 0, y: 7.5, width: 0, height: 5), 2.5, Palette.primary)
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        fill.position = CGPoint(x: 0, y: 10)
        knob = roundRect(CGRect(x: -6, y: 4, width: 12, height: 12), 6, Palette.white(1))
        knob.setValue(0, forKeyPath: "transform.scale")
        bar.addSublayer(track); bar.addSublayer(fill); bar.addSublayer(knob)
        bar.onHover = { [unowned self] h in
            let on = h || self.scrubbing
            spring(self.knob, "transform.scale", to: on ? 1.0 : 0.0, stiffness: 420, damping: 24)
            for l in [self.track!, self.fill!] { spring(l, "transform.scale.y", to: on ? 1.5 : 1.0, stiffness: 420, damping: 26) }
        }
        bar.drag = { [unowned self] p, done in self.scrub(p.x, done) }

        let y: CGFloat = 116, cx: CGFloat = 364
        let (prev, _) = iconButton(Icon.prev, size: 18, center: CGPoint(x: cx - 62, y: y), box: 36, label: "Previous", fill: true) { NowPlaying.shared.previous() }
        let (next, _) = iconButton(Icon.next, size: 18, center: CGPoint(x: cx + 62, y: y), box: 36, label: "Next", fill: true) { NowPlaying.shared.next() }
        let (play, p1) = iconButton(Icon.play, size: 20, center: CGPoint(x: cx, y: y), box: 44, label: "Play or pause", color: Palette.black, fill: true, rest: Palette.primary) { [unowned self] in
            NowPlaying.shared.toggle(); self.ui.haptic()
        }
        play.over = Palette.white(1)
        playIcon = p1
        pauseIcon = makeIcon(Icon.pause, size: 20, at: CGPoint(x: 22, y: 22), color: Palette.black, width: 0.8, fill: true)
        play.addSublayer(pauseIcon)
        // The cover is a way back to whatever is playing.
        let cover = makeButton(art.frame, radius: 16, label: "Open the player", over: Palette.clear) { [unowned self] in
            let app = NowPlaying.shared.track.app
            guard !app.isEmpty else { return }
            Child.run("/usr/bin/open", ["-b", app]); self.ui.close()
        }
        cover.onHover = { [unowned self] h in ease(self.art, "opacity", to: Float(h ? 0.82 : 1), 0.15) }
        full = [title, artist, bars, now, bar, left, prev, play, next, cover]
        full.forEach(add)

        let note = makeIcon(Icon.music, size: 34, at: CGPoint(x: 76, y: 70), color: Palette.tertiary, width: 2)
        let e1 = makeText("Nothing playing", size: 17, weight: .semibold, frame: CGRect(x: 150, y: 30, width: 300, height: 22))
        let e2 = makeText("Play something in any app and it shows up here.", size: 13, color: Palette.secondary, frame: CGRect(x: 150, y: 55, width: 400, height: 18))
        let b = pillButton(Icon.play, "Open Music", frame: CGRect(x: 150, y: 86, width: 118, height: 30)) { [unowned self] in
            Child.run("/usr/bin/open", ["-b", "com.apple.Music"]); self.ui.close()
        }
        empty = [note, e1, e2, b]
        empty.forEach(add)
        show(first: true)
    }

    override func reload() { show(first: false) }

    private func show(first: Bool) {
        let n = NowPlaying.shared, has = n.hasTrack
        full.forEach { $0.isHidden = !has }
        empty.forEach { $0.isHidden = has }
        glow.isHidden = !has || n.art == nil
        wash.isHidden = glow.isHidden
        guard has else { art.contents = nil; shownArt = nil; shownTitle = ""; return }
        if shownTitle != n.track.title || first {
            shownTitle = n.track.title
            title.text = n.track.title
            artist.text = [n.track.artist, n.track.album].filter { !$0.isEmpty }.joined(separator: " — ")
            if !first { enter([title, artist], dy: 8, delay: 0, step: 0.04) }
        }
        if shownArt !== n.art || first {
            shownArt = n.art
            art.contents = n.art
            glow.shadowColor = n.tint
            if first { wash.shadowColor = n.tint } else { ease(wash, "shadowColor", to: n.tint, 0.6) }
            bars.tint(n.tint)
            if !first { spring(art, "transform.scale", to: 1.0, from: 0.86, stiffness: 300, damping: 18); ease(art, "opacity", to: Float(1), from: Float(0.2), 0.25) }
        }
        bars.playing(n.track.playing)
        morph(playIcon, !n.track.playing, first); morph(pauseIcon, n.track.playing, first)
        spring(art, "transform.scale", to: n.track.playing ? 1.0 : 0.93, stiffness: 240, damping: 20)
        if !scrubbing { progress() }
    }

    private func morph(_ s: Shape, _ on: Bool, _ now: Bool) {
        if now { s.opacity = on ? 1 : 0; return }
        guard (s.opacity == 1) != on else { return }
        ease(s, "opacity", to: Float(on ? 1 : 0), 0.14)
        spring(s, "transform.scale", to: on ? 1.0 : 0.5, from: on ? 0.5 : 1.0, stiffness: 420, damping: 20)
    }

    /// One linear animation to the end of the track instead of a redraw per tick.
    private func progress() {
        let n = NowPlaying.shared, d = n.track.duration
        guard d > 0 else { fill.removeAllAnimations(); fill.bounds.size.width = 0; times(); return }
        let x = Self.barW * n.elapsed / d
        fill.removeAnimation(forKey: "bounds.size.width"); knob.removeAnimation(forKey: "position.x")
        if n.track.playing, n.track.rate > 0 {
            let rest = (d - n.elapsed) / n.track.rate
            ease(fill, "bounds.size.width", to: Self.barW, from: x, rest, curve: .linear)
            ease(knob, "position.x", to: Self.barW, from: x, rest, curve: .linear)
        } else { fill.bounds.size.width = x; knob.position.x = x }
        times()
    }

    private func times() {
        let n = NowPlaying.shared
        now.text = Self.clock(n.elapsed)
        left.text = n.track.duration > 0 ? "-" + Self.clock(n.track.duration - n.elapsed) : "Live"
    }
    static func clock(_ t: Double) -> String {
        let s = Int(max(t, 0)), m = s / 60 % 60, r = s % 60
        return s >= 3600 ? "\(s / 3600):\(m < 10 ? "0" : "")\(m):\(r < 10 ? "0" : "")\(r)" : "\(m):\(r < 10 ? "0" : "")\(r)"
    }
    override func tick() { if !scrubbing, NowPlaying.shared.track.playing { times() } }

    private func scrub(_ x: CGFloat, _ done: Bool) {
        let d = NowPlaying.shared.track.duration
        guard d > 0 else { return }
        let x = min(max(x, 0), Self.barW), t = d * Double(x / Self.barW)
        scrubbing = !done
        fill.removeAnimation(forKey: "bounds.size.width"); knob.removeAnimation(forKey: "position.x")
        fill.bounds.size.width = x; knob.position.x = x
        now.text = Self.clock(t); left.text = "-" + Self.clock(d - t)
        if done { NowPlaying.shared.seek(t); progress() }
    }
}

// MARK: Shelf

final class Tile: Button {
    var item: Shelf.Item!
    var cross: Button!
    func openFile() { Child.run("/usr/bin/open", [item.url.path]) }
}

final class ShelfTab: Tab {
    private let view = Layer(), strip = Layer(), frame = Shape()
    private var tiles: [Tile] = [], hint: [CALayer] = []
    private var buttons: [Button] = []
    private var offset: CGFloat = 0
    private static let w: CGFloat = 424, step: CGFloat = 86

    override func build() {
        view.frame = CGRect(x: 22, y: 10, width: Self.w, height: 132)
        view.masksToBounds = true
        view.cornerRadius = 16; view.cornerCurve = .continuous
        view.backgroundColor = Palette.white(0.045)
        strip.frame = view.bounds
        view.addSublayer(strip)
        frame.frame = view.bounds
        frame.path = CGPath(roundedRect: view.bounds.insetBy(dx: 1, dy: 1), cornerWidth: 15, cornerHeight: 15, transform: nil)
        frame.fillColor = nil
        frame.strokeColor = Palette.white(0.2)
        frame.lineWidth = 1.5
        frame.lineDashPattern = [6, 5]
        view.addSublayer(frame)
        add(view)

        let icon = makeIcon(Icon.shelf, size: 28, at: CGPoint(x: Self.w / 2, y: 44), color: Palette.secondary)
        let t1 = makeText("Drop files here", size: 14, weight: .semibold, frame: CGRect(x: 0, y: 66, width: Self.w, height: 18), align: .center)
        let t2 = makeText("or copy something and press Paste", size: 12, color: Palette.secondary, frame: CGRect(x: 0, y: 86, width: Self.w, height: 16), align: .center)
        hint = [icon, t1, t2]
        hint.forEach(view.addSublayer)

        let x: CGFloat = 460, w: CGFloat = 118
        func b(_ n: Int, _ i: StaticString, _ s: String, _ f: @escaping () -> Void) -> Button {
            let b = pillButton(i, s, frame: CGRect(x: x, y: 10 + CGFloat(n) * 34, width: w, height: 30), action: f)
            add(b); buttons.append(b)
            return b
        }
        _ = b(0, Icon.paste, "Paste") { [unowned self] in self.ui.paste() }
        let all = b(1, Icon.layers, "Drag all") {}
        all.dragItems = { Shelf.shared.items }
        _ = b(2, Icon.share, "AirDrop") { [unowned self] in
            Child.helper(["--airdrop"] + Shelf.shared.items.map { $0.url.path }); self.ui.close()
        }
        _ = b(3, Icon.trash, "Clear") { Shelf.shared.clear() }
        fill(first: true)
        setDropping(ui.dropping)
    }

    override func reload() { fill(first: false) }
    override var interval: Double { 1 }                 // keeps the Paste button in step with the clipboard
    override func tick() { dim() }

    private func dim() {
        let has = !Shelf.shared.items.isEmpty
        for (i, b) in buttons.enumerated() { b.opacity = (i == 0 ? Shelf.clip() != nil : has) ? 1 : 0.35 }
    }

    private func fill(first: Bool) {
        let items = Shelf.shared.items
        hint.forEach { $0.isHidden = !items.isEmpty }
        if !ui.dropping { frame.isHidden = !items.isEmpty }
        dim()
        let old = tiles
        for t in old where !items.contains(where: { $0.id == t.item.id }) {
            ease(t, "opacity", to: Float(0), 0.15); spring(t, "transform.scale", to: 0.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { t.removeFromSuperlayer() }
        }
        tiles = items.enumerated().map { n, item in
            let p = CGPoint(x: 10 + CGFloat(n) * Self.step + 40, y: 66)
            if let t = old.first(where: { $0.item.id == item.id }) {
                if t.position != p { spring(t, "position", to: NSValue(point: p), stiffness: 300, damping: 26) }
                return t
            }
            let t = tile(item)
            t.position = p
            strip.addSublayer(t)
            if !first { spring(t, "transform.scale", to: 1.0, from: 0.4, stiffness: 340, damping: 18); ease(t, "opacity", to: Float(1), from: Float(0), 0.15) }
            return t
        }
        if first { enter(tiles, delay: 0.06) }
        clamp()
        let make = { [weak self] in Shelf.shared.makeThumbs(items) { self?.thumbs() } }
        if first { afterFrame(make) } else { make() }
    }

    private func tile(_ i: Shelf.Item) -> Tile {
        let t = Tile()
        t.bounds = CGRect(x: 0, y: 0, width: 80, height: 112)
        t.cornerRadius = 12; t.cornerCurve = .continuous
        t.over = Palette.white(0.1)
        t.item = i
        t.label = i.name
        t.dragItems = { [i] }
        let img = Layer()
        img.name = "thumb"
        img.frame = CGRect(x: 12, y: 12, width: 56, height: 56)
        img.contentsGravity = .resizeAspect
        img.contents = Shelf.shared.thumb(i)
        t.addSublayer(img)
        let name = makeText(i.name, size: 11, weight: .medium, frame: CGRect(x: 4, y: 76, width: 72, height: 14), align: .center)
        name.truncationMode = .middle
        t.addSublayer(name)
        var st = stat(), size = "Folder"
        if stat(i.url.path, &st) == 0, st.st_mode & S_IFMT != S_IFDIR { size = bytes(Double(st.st_size)) }
        t.addSublayer(makeText(size, size: 10, color: Palette.secondary, frame: CGRect(x: 4, y: 91, width: 72, height: 13), align: .center))
        let (x, _) = iconButton(Icon.x, size: 9, center: CGPoint(x: 69, y: 11), box: 18, label: "Remove \(i.name)", rest: Palette.rgb(0x3A3A3C)) { Shelf.shared.remove(i.id) }
        x.over = Palette.red
        x.isHidden = true
        t.cross = x
        t.addSublayer(x)
        t.onHover = { [unowned t] h in
            t.cross.isHidden = !h
            if h { spring(t.cross, "transform.scale", to: 1.0, from: 0.3, stiffness: 460, damping: 20) }
        }
        return t
    }

    private func thumbs() {
        for t in tiles {
            guard let l = t.sublayers?.first(where: { $0.name == "thumb" }), l.contents == nil, let i = Shelf.shared.thumb(t.item) else { continue }
            l.contents = i
            ease(l, "opacity", to: Float(1), from: Float(0), 0.2)
            spring(l, "transform.scale", to: 1.0, from: 0.7, stiffness: 320, damping: 18)
        }
    }

    func setDropping(_ on: Bool) {
        frame.isHidden = !on && !tiles.isEmpty
        frame.strokeColor = on ? Palette.blue : Palette.white(0.2)
        ease(view, "backgroundColor", to: on ? Palette.rgb(0x5AC8FA, 0.14) : Palette.white(0.045), 0.2)
        spring(view, "transform.scale", to: on ? 1.015 : 1.0, stiffness: 300, damping: 16)
        frame.removeAnimation(forKey: "ants")
        if on {
            let a = CABasicAnimation(keyPath: "lineDashPhase")
            a.fromValue = 0; a.toValue = -11; a.duration = 0.5; a.repeatCount = .infinity
            frame.add(a, forKey: "ants")
        }
    }

    private var limit: CGFloat { max(0, CGFloat(tiles.count) * Self.step + 14 - Self.w) }
    private func clamp() { offset = min(max(offset, 0), limit); strip.position.x = Self.w / 2 - offset }
    override func scroll(_ d: CGFloat) -> Bool {
        guard limit > 0 else { return false }
        offset -= d; clamp()
        return true
    }
}

// MARK: Stats

final class StatsTab: Tab {
    private struct Dial { let arc: Shape, value: Text, note: Text, line: Shape, area: Shape }
    private var dials: [Dial] = []
    private var netIn: Text!, netOut: Text!, disk: Text!, diskBar: Layer!, power: Text!, powerBar: Layer!
    private static var history: [[Float]] = [[], [], []]
    private static let points = 30
    override var interval: Double { 1 }

    override func build() {
        for (i, (name, color)) in [("CPU", Palette.blue), ("Memory", Palette.purple), ("GPU", Palette.teal)].enumerated() {
            let card = roundRect(CGRect(x: 22 + CGFloat(i) * 130, y: 10, width: 122, height: 132), 16, Palette.card)
            card.masksToBounds = true
            let (track, arc) = makeRing(center: CGPoint(x: 61, y: 42), radius: 27, width: 6, color: color)
            let v = makeText("–", size: 14, weight: .bold, frame: CGRect(x: 31, y: 33, width: 60, height: 18), align: .center, digits: true)
            let t = makeText(name, size: 11, weight: .semibold, color: color, frame: CGRect(x: 12, y: 79, width: 60, height: 14))
            let n = makeText(i == 0 ? "\(ProcessInfo.processInfo.activeProcessorCount) cores" : "", size: 10, weight: .medium, color: Palette.secondary,
                             frame: CGRect(x: 48, y: 80, width: 62, height: 13), align: .right, digits: true)
            let line = Shape(), area = Shape()
            for s in [area, line] { s.frame = CGRect(x: 0, y: 98, width: 122, height: 34); s.contentsScale = screenScale }
            line.fillColor = nil; line.strokeColor = color; line.lineWidth = 1.5; line.lineJoin = .round; line.lineCap = .round
            area.fillColor = color.copy(alpha: 0.14)
            [area, line, track, arc, v, t, n].forEach(card.addSublayer)
            add(card)
            dials.append(Dial(arc: arc, value: v, note: n, line: line, area: area))
        }
        func row(_ n: Int, _ i: StaticString, _ c: CGColor) -> Layer {
            let r = roundRect(CGRect(x: 412, y: 10 + CGFloat(n) * 46, width: 166, height: 40), 12, Palette.card)
            r.addSublayer(makeIcon(i, size: 15, at: CGPoint(x: 20, y: 20), color: c))
            add(r)
            return r
        }
        func meter(_ r: Layer, _ c: CGColor) -> (Text, Layer) {
            let t = makeText("", size: 11, weight: .semibold, frame: CGRect(x: 38, y: 7, width: 120, height: 14), digits: true)
            r.addSublayer(t)
            r.addSublayer(roundRect(CGRect(x: 38, y: 27, width: 116, height: 4), 2, Palette.white(0.12)))
            let b = roundRect(CGRect(x: 38, y: 27, width: 0, height: 4), 2, c)
            b.anchorPoint = CGPoint(x: 0, y: 0.5); b.position = CGPoint(x: 38, y: 29)
            r.addSublayer(b)
            return (t, b)
        }
        let net = roundRect(CGRect(x: 412, y: 10, width: 166, height: 40), 12, Palette.card)
        for (x, i, c) in [(CGFloat(16), Icon.down, Palette.green), (92, Icon.up, Palette.orange)] {
            net.addSublayer(makeIcon(i, size: 12, at: CGPoint(x: x, y: 20), color: c, width: 2))
        }
        netIn = makeText("0 KB", size: 11, weight: .semibold, frame: CGRect(x: 26, y: 13, width: 58, height: 14), digits: true)
        netOut = makeText("0 KB", size: 11, weight: .semibold, frame: CGRect(x: 102, y: 13, width: 58, height: 14), digits: true)
        net.addSublayer(netIn); net.addSublayer(netOut)
        add(net)
        (disk, diskBar) = meter(row(1, Icon.disk, Palette.primary), Palette.white(0.75))
        let hasBattery = Sampler.power().0 != nil
        (power, powerBar) = meter(row(2, hasBattery ? Icon.battery : Icon.clock, Palette.green), Palette.green)

        // Numbers are on screen with the first frame: this reading covers the time since the last one, and a
        // second, sharper one follows a moment later.
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.tick() }
    }

    override func tick() {
        let s = ui.sampler.sample(full: true)
        let v = [s.cpu, s.mem, s.gpu ?? 0]
        for (i, d) in dials.enumerated() {
            spring(d.arc, "strokeEnd", to: max(v[i], 0.004), stiffness: 120, damping: 18)
            d.value.text = i == 2 && s.gpu == nil ? "–" : "\(Int((v[i] * 100).rounded()))%"
            if Self.history[i].isEmpty { Self.history[i] = [Float](repeating: Float(v[i]), count: Self.points - 1) }
            Self.history[i].append(Float(v[i]))
            if Self.history[i].count > Self.points { Self.history[i].removeFirst() }
            graph(d, Self.history[i])
        }
        dials[1].note.text = "\(bytes(s.memUsed, base: 1024))"
        netIn.text = bytes(s.netIn) + "/s"; netOut.text = bytes(s.netOut) + "/s"
        disk.text = bytes(s.diskFree) + " free"
        spring(diskBar, "bounds.size.width", to: 116 * (1 - s.diskFree / max(s.diskTotal, 1)), stiffness: 90, damping: 18)
        if let b = s.battery {
            power.text = "\(b)%" + (s.charging ? " · Plugged in" : "")
            spring(powerBar, "bounds.size.width", to: 116 * Double(b) / 100, stiffness: 90, damping: 18)
        } else {
            var t = timespec(); clock_gettime(CLOCK_MONOTONIC, &t)
            let h = t.tv_sec / 3600
            power.text = h >= 48 ? "Up \(h / 24) days" : h > 0 ? "Up \(h) h \(t.tv_sec / 60 % 60) min" : "Up \(t.tv_sec / 60) min"
            powerBar.bounds.size.width = 116
        }
    }

    private func graph(_ d: Dial, _ h: [Float]) {
        guard h.count > 1 else { return }
        let p = CGMutablePath(), dx = 122 / CGFloat(Self.points - 1), x0 = 122 - CGFloat(h.count - 1) * dx
        var last = CGPoint.zero
        for (i, v) in h.enumerated() {            // rounded through the midpoints, so the line flows
            let q = CGPoint(x: x0 + CGFloat(i) * dx, y: 30 - CGFloat(min(v, 1)) * 26)
            if i == 0 { p.move(to: q) } else { p.addQuadCurve(to: CGPoint(x: (last.x + q.x) / 2, y: (last.y + q.y) / 2), control: last) }
            last = q
        }
        p.addLine(to: last)
        d.line.path = p
        let a = p.mutableCopy()!
        a.addLine(to: CGPoint(x: 122, y: 34)); a.addLine(to: CGPoint(x: x0, y: 34)); a.closeSubpath()
        d.area.path = a
    }
}

// MARK: Timer

final class TimerTab: Tab {
    private var arc: Shape!, digits: Text!, sub: Text!, go: Button!, goText: Text!, chips: [(Int, Button)] = []
    override var interval: Double { 1 }

    override func build() {
        let c = CGPoint(x: 92, y: 76)
        let ring = makeRing(center: c, radius: 56, width: 8, color: Palette.orange)
        arc = ring.arc
        add(ring.track); add(arc)
        digits = makeText("", size: 25, weight: .bold, frame: CGRect(x: 32, y: 58, width: 120, height: 32), align: .center, digits: true)
        sub = makeText("", size: 11, weight: .medium, color: Palette.secondary, frame: CGRect(x: 42, y: 90, width: 100, height: 14), align: .center)
        add(digits); add(sub)
        for (i, m) in [5, 15, 25, 45, 60].enumerated() {
            let b = pillButton(nil, "\(m) min", frame: CGRect(x: 190 + CGFloat(i) * 78, y: 24, width: 70, height: 34)) { [unowned self] in Focus.shared.set(minutes: m); self.ui.haptic() }
            chips.append((m, b)); add(b)
        }
        go = makeButton(CGRect(x: 190, y: 78, width: 148, height: 42), radius: 14, label: "Start", rest: Palette.orange, over: Palette.rgb(0xFFB878)) { [unowned self] in
            Focus.shared.running ? Focus.shared.pause() : Focus.shared.start(); self.ui.haptic()
        }
        goText = makeText("Start", size: 14, weight: .semibold, color: Palette.black, frame: CGRect(x: 0, y: 12, width: 148, height: 18), align: .center)
        go.addSublayer(goText)
        add(go)
        add(pillButton(Icon.plus, "5 min", frame: CGRect(x: 346, y: 78, width: 88, height: 42)) { Focus.shared.add(300) })
        add(pillButton(Icon.reset, "Reset", frame: CGRect(x: 442, y: 78, width: 92, height: 42)) { Focus.shared.reset() })
        reload()
    }

    override func reload() {
        let f = Focus.shared
        goText.text = f.running ? "Pause" : f.active ? "Resume" : "Start"
        go.label = goText.text
        sub.text = f.running ? "remaining" : f.active ? "paused" : "ready"
        for (m, b) in chips {
            let on = !f.active && m == Prefs.timerMinutes
            b.isOn = on
            b.restyle(rest: on ? Palette.rgb(0xFFA45C, 0.28) : Palette.card, over: on ? Palette.rgb(0xFFA45C, 0.36) : Palette.white(0.16))
        }
        tick()
    }
    override func tick() {
        let f = Focus.shared
        digits.text = f.text
        ease(arc, "strokeEnd", to: f.remaining / max(f.total, 1), f.running ? 1 : 0.3, curve: f.running ? .linear : .easeOut)
    }
}

// MARK: Tools

final class ToolsTab: Tab {
    static let awake = KeepAwake()
    private var tiles: [Button] = [], icons: [Shape] = [], subs: [Text] = []
    private static var mic: Bool?, dark: Bool?

    override func build() {
        let list: [(StaticString, String, String, () -> Void)] = [
            (Icon.coffee, "Keep awake", "Off", { [unowned self] in Self.awake.toggle(); self.reload() }),
            (Icon.snip, "Snip", "To the shelf", { [unowned self] in self.ui.close(); Self.snip() }),
            (Icon.text, "Grab text", "To the clipboard", { [unowned self] in self.ocr() }),
            (Icon.pipette, "Pick colour", "Copies the hex", { [unowned self] in self.pick() }),
            (Icon.moon, "Dark mode", "", { [weak self] in Child.helper(["--dark", "toggle"]) { Self.dark = $0.hasPrefix("1"); self?.reload() } }),
            (Icon.mic, "Microphone", "", { [weak self] in Child.helper(["--mic", "toggle"]) { Self.setMic($0); self?.reload() } }),
            (Icon.displayOff, "Display off", "Sleeps the screen", { [unowned self] in self.ui.close(now: true); Child.run("/usr/bin/pmset", ["displaysleepnow"]) }),
            (Icon.lock, "Lock", "Locks right away", { [unowned self] in self.ui.close(now: true); Child.helper(["--lock"]) }),
        ]
        for (i, t) in list.enumerated() {
            let b = makeButton(CGRect(x: 22 + CGFloat(i % 4) * 140, y: 10 + CGFloat(i / 4) * 69, width: 136, height: 63), radius: 16, label: t.1,
                               rest: Palette.card, over: Palette.cardHover, action: t.3)
            let s = makeIcon(t.0, size: 18, at: CGPoint(x: 24, y: 31))
            b.addSublayer(s)
            b.addSublayer(makeText(t.1, size: 12, weight: .semibold, frame: CGRect(x: 44, y: 16, width: 90, height: 16)))
            let sub = makeText(t.2, size: 10, color: Palette.secondary, frame: CGRect(x: 44, y: 33, width: 90, height: 14))
            b.addSublayer(sub)
            b.onHover = { [unowned s] h in if h { drawOn(s) } }
            add(b)
            tiles.append(b); icons.append(s); subs.append(sub)
        }
        reload()
        afterFrame { [weak self] in
            Child.helper(["--dark"]) { Self.dark = $0.hasPrefix("1"); self?.reload() }
            Child.helper(["--mic"]) { Self.setMic($0); self?.reload() }
        }
    }
    private static func setMic(_ s: String) { mic = s.hasPrefix("none") ? nil : s.hasPrefix("1") }

    override func reload() {
        func set(_ i: Int, _ on: Bool, _ sub: String, _ c: CGColor) {
            tiles[i].isOn = on
            tiles[i].restyle(rest: on ? c : Palette.card, over: on ? c : Palette.cardHover)
            icons[i].strokeColor = on ? Palette.black : Palette.primary
            (tiles[i].sublayers?[1] as? Text)?.foregroundColor = on ? Palette.black : Palette.primary
            subs[i].foregroundColor = on ? Palette.rgb(0, 0.6) : Palette.secondary
            subs[i].text = sub
        }
        set(0, Self.awake.on, Self.awake.on ? "On" : "Off", Palette.orange)
        set(4, Self.dark == true, Self.dark == true ? "On" : "Off", Palette.purple)
        set(5, Self.mic == true, Self.mic == nil ? "No input" : Self.mic! ? "Muted" : "Live", Palette.red)
        icons[5].path = iconPath(Self.mic == true ? Icon.micOff : Icon.mic, 18)
    }

    private static func snip() {
        let u = Shelf.shared.slot("Screenshot \(Shelf.stamp()).png")
        Child.run("/usr/sbin/screencapture", ["-i", u.path]) { _ in
            if access(u.path, F_OK) == 0 { Shelf.shared.add([u], owned: true) } else { rmdir(u.deletingLastPathComponent().path) }
        }
    }
    private func ocr() {
        let ui = self.ui
        ui.close()
        Child.helper(["--ocr"]) { [weak ui] in
            guard let n = Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            ui?.peek(n > 0 ? "Copied \(n) characters" : "No text found", icon: Icon.text, tint: Palette.blue, seconds: 2)
        }
    }
    private func pick() {
        let ui = self.ui
        ui.close()
        Child.helper(["--pick"]) { [weak ui] in
            let s = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) { ui?.peek("Copied \(s)", icon: Icon.pipette, tint: Palette.rgb(v), seconds: 2) }
        }
    }
}

final class KeepAwake {
    private var id = IOPMAssertionID(0)
    var on: Bool { id != 0 }
    func toggle() {
        if on { IOPMAssertionRelease(id); id = 0; return }
        IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Islet: keep awake" as CFString, &id)
    }
}

// MARK: Settings

final class SettingsTab: Tab {
    private var rows: [(Button, Layer, Layer, () -> Bool)] = [], chips: [(Int, Button)] = [], mem: Text!
    private static var login = false
    override var interval: Double { 2 }

    override func build() {
        toggle(0, 0, "Open at login", { Self.login }) { [weak self] in
            Child.helper(["--login", Self.login ? "off" : "on"]) { Self.login = $0.hasPrefix("1"); self?.reload() }
        }
        toggle(1, 0, "CPU and memory in the closed notch", { Prefs.liveStats }) { Prefs.liveStats.toggle() }
        toggle(0, 1, "Haptic feedback", { !Prefs.noHaptics }) { Prefs.noHaptics.toggle() }
        toggle(1, 1, "Show new tracks", { !Prefs.quietTracks }) { Prefs.quietTracks.toggle() }
        add(makeText("Keep shelf files for", size: 12, weight: .medium, color: Palette.secondary, frame: CGRect(x: 22, y: 90, width: 130, height: 16)))
        for (i, (h, s)) in [(1, "1 hour"), (24, "1 day"), (168, "1 week"), (0, "Forever")].enumerated() {
            let b = pillButton(nil, s, frame: CGRect(x: 150 + CGFloat(i) * 72, y: 84, width: 66, height: 28)) { [unowned self] in
                Prefs.keepHours = h; Shelf.shared.refresh(); self.reload()
            }
            chips.append((h, b)); add(b)
        }
        add(pillButton(Icon.power, "Quit Islet", frame: CGRect(x: 466, y: 84, width: 112, height: 28), tint: Palette.red) { NSApp.terminate(nil) })
        mem = makeText("", size: 11, color: Palette.tertiary, frame: CGRect(x: 22, y: 124, width: 556, height: 14), digits: true)
        add(mem)
        reload(); tick()
        afterFrame { [weak self] in Child.helper(["--login"]) { Self.login = $0.hasPrefix("1"); self?.reload() } }
    }

    private func toggle(_ col: Int, _ row: Int, _ s: String, _ get: @escaping () -> Bool, _ flip: @escaping () -> Void) {
        let b = makeButton(CGRect(x: 22 + CGFloat(col) * 282, y: 8 + CGFloat(row) * 37, width: 274, height: 32), radius: 11, label: s, rest: Palette.card) { [weak self] in
            flip(); self?.reload(); self?.ui.haptic()
        }
        b.addSublayer(makeText(s, size: 12, weight: .medium, frame: CGRect(x: 12, y: 8, width: 215, height: 16)))
        let sw = roundRect(CGRect(x: 234, y: 7.5, width: 30, height: 17), 8.5, Palette.white(0.18)), k = roundRect(CGRect(x: 2, y: 2, width: 13, height: 13), 6.5, Palette.white(1))
        sw.addSublayer(k); b.addSublayer(sw)
        rows.append((b, sw, k, get))
        add(b)
    }

    override func reload() {
        for (b, sw, k, get) in rows {
            let on = get()
            b.isOn = on
            ease(sw, "backgroundColor", to: on ? Palette.green : Palette.white(0.18), 0.18)
            spring(k, "position.x", to: on ? 21.5 : 8.5, stiffness: 420, damping: 26)
        }
        for (h, b) in chips {
            let on = h == Prefs.keepHours
            b.isOn = on
            b.restyle(rest: on ? Palette.white(0.26) : Palette.card, over: on ? Palette.white(0.3) : Palette.white(0.16))
        }
    }
    override func tick() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        mem.text = "Islet \(v) · using \(bytes(Sampler.ownFootprint(), base: 1024)) of memory right now"
    }
}
