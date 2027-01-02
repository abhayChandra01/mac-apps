import AppKit
import CoreText

/// Resolved colors for the current appearance. Views read these instead of drawing borders.
struct Theme {
    var dark: Bool
    var accent: NSColor
    var window: CGColor, sheet: CGColor, raised: CGColor, hover: CGColor, press: CGColor, field: CGColor
    var text: CGColor, second: CGColor, third: CGColor
    var select: CGColor, selectIdle: CGColor, accentText: CGColor, shadow: CGColor, danger: CGColor

    init(dark: Bool, accent: NSColor) {
        func c(_ w: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: w, green: w, blue: w, alpha: a) }
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        let a = accent.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.24, green: 0.48, blue: 0.96, alpha: 1)
        self.dark = dark
        self.accent = a
        window = dark ? rgb(25, 25, 27) : rgb(239, 239, 241)
        sheet = dark ? rgb(34, 34, 37) : rgb(254, 254, 255)
        raised = dark ? rgb(52, 52, 56) : rgb(255, 255, 255)
        hover = dark ? c(1, 0.055) : c(0, 0.04)
        press = dark ? c(1, 0.1) : c(0, 0.075)
        field = dark ? c(1, 0.07) : c(0, 0.05)
        text = dark ? c(1, 0.9) : c(0.07, 0.92)
        second = dark ? c(1, 0.55) : c(0, 0.52)
        third = dark ? c(1, 0.32) : c(0, 0.33)
        select = a.withAlphaComponent(dark ? 0.3 : 0.15).cgColor
        selectIdle = dark ? c(1, 0.09) : c(0, 0.065)
        accentText = (dark ? a.blended(withFraction: 0.25, of: .white) ?? a : a.blended(withFraction: 0.12, of: .black) ?? a).cgColor
        shadow = c(0, dark ? 0.5 : 0.18)
        danger = rgb(229, 72, 77)
    }

    static let accents: [(name: String, color: NSColor?)] = [
        ("System", nil),
        ("Blue", NSColor(srgbRed: 0.20, green: 0.49, blue: 0.97, alpha: 1)),
        ("Teal", NSColor(srgbRed: 0.07, green: 0.62, blue: 0.62, alpha: 1)),
        ("Green", NSColor(srgbRed: 0.22, green: 0.64, blue: 0.38, alpha: 1)),
        ("Amber", NSColor(srgbRed: 0.90, green: 0.58, blue: 0.12, alpha: 1)),
        ("Coral", NSColor(srgbRed: 0.93, green: 0.40, blue: 0.34, alpha: 1)),
        ("Violet", NSColor(srgbRed: 0.52, green: 0.40, blue: 0.92, alpha: 1)),
        ("Graphite", NSColor(srgbRed: 0.45, green: 0.47, blue: 0.51, alpha: 1)),
    ]

    @MainActor static func resolve() -> Theme {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var accent = NSColor.controlAccentColor
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? accent
        }
        return Theme(dark: dark, accent: accents.first { $0.name == Prefs.accent }?.color ?? accent)
    }
}

/// The current theme. Set once at launch and again when the appearance or accent changes.
nonisolated(unsafe) var T = Theme(dark: false, accent: .systemBlue)

@MainActor protocol Themed { func applyTheme() }

extension NSView {
    func refreshTheme() {
        (self as? Themed)?.applyTheme()
        subviews.forEach { $0.refreshTheme() }
    }
}

enum Metric {
    static let sidebar: CGFloat = 188
    static let gap: CGFloat = 8
    static let radius: CGFloat = 12
    static let topBar: CGFloat = 42
}

enum Prefs {
    private static var d: UserDefaults { .standard }
    static var accent: String { get { d.string(forKey: "accent") ?? "System" } set { d.set(newValue, forKey: "accent") } }
    static var hidden: Bool { get { d.bool(forKey: "hidden") } set { d.set(newValue, forKey: "hidden") } }
    static var folderSizes: Bool { get { d.bool(forKey: "folderSizes") } set { d.set(newValue, forKey: "folderSizes") } }
    static var inspector: Bool { get { d.bool(forKey: "inspector") } set { d.set(newValue, forKey: "inspector") } }
    static var sidebarHidden: Bool { get { d.bool(forKey: "sidebarHidden") } set { d.set(newValue, forKey: "sidebarHidden") } }
    static var roomy: Bool { get { d.bool(forKey: "roomy") } set { d.set(newValue, forKey: "roomy") } }
    static var look: Int { get { d.integer(forKey: "look") } set { d.set(newValue, forKey: "look") } }
    static var gridSize: Double { get { let v = d.double(forKey: "gridSize"); return v == 0 ? 72 : v } set { d.set(newValue, forKey: "gridSize") } }
    static var pins: [String] { get { d.stringArray(forKey: "pins") ?? [] } set { d.set(newValue, forKey: "pins") } }
    static var recents: [String] { get { d.stringArray(forKey: "recents") ?? [] } set { d.set(newValue, forKey: "recents") } }
    static var shelf: [String] { get { d.stringArray(forKey: "shelf") ?? [] } set { d.set(newValue, forKey: "shelf") } }
    /// The signature drawn in the page editor, as lines from 0 to 1. Kept on this Mac only.
    static var signature: [[CGPoint]] {
        get { d.data(forKey: "signature").flatMap { try? JSONDecoder().decode([[CGPoint]].self, from: $0) } ?? [] }
        set { if newValue.isEmpty { d.removeObject(forKey: "signature") } else { d.set(try? JSONEncoder().encode(newValue), forKey: "signature") } }
    }
    /// Which Tidy, by its signature, already asked for access at the start, and for the use of Pages, Numbers and Keynote.
    static var accessAsked: String { get { d.string(forKey: "accessAsked") ?? "" } set { d.set(newValue, forKey: "accessAsked") } }
    static var appsAsked: String { get { d.string(forKey: "appsAsked") ?? "" } set { d.set(newValue, forKey: "appsAsked") } }
    static var session: Data? { get { d.data(forKey: "session") } set { d.set(newValue, forKey: "session") } }
}

// MARK: Text

/// Text rendered to small bitmaps sized to the words, so a row costs a few kilobytes.
enum Txt {
    static let body = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let bodyMedium = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let heading = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    static let strong = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    static let small = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    static let tiny = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let title = NSFont.systemFont(ofSize: 15, weight: .semibold)

    static func image(_ s: String, _ font: NSFont, _ color: CGColor, width: CGFloat, lines: Int = 1, centered: Bool = false,
                      truncate: CTLineTruncationType = .middle, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        guard !s.isEmpty, width > 4 else { return nil }
        let attrs = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as [CFString: Any]
        let text = CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!
        var rows: [CTLine] = []
        let whole = CTLineCreateWithAttributedString(text)
        func cut(_ line: CTLine) -> CTLine {
            if CTLineGetTypographicBounds(line, nil, nil, nil) <= Double(width) { return line }
            let dots = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "…" as CFString, attrs as CFDictionary)!)
            return CTLineCreateTruncatedLine(line, Double(width), truncate, dots) ?? line
        }
        if lines > 1 && CTLineGetTypographicBounds(whole, nil, nil, nil) > Double(width) {
            let setter = CTTypesetterCreateWithAttributedString(text)
            let length = CFAttributedStringGetLength(text)
            var at = 0
            while at < length && rows.count < lines - 1 {
                let n = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(width)))
                rows.append(CTTypesetterCreateLine(setter, CFRange(location: at, length: n)))
                at += n
            }
            if at < length { rows.append(cut(CTTypesetterCreateLine(setter, CFRange(location: at, length: length - at)))) }
        } else { rows = [cut(whole)] }

        let ascent = ceil(font.ascender), lineHeight = ceil(font.ascender - font.descender + 1)
        let widths = rows.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
        let w = min(ceil(widths.max() ?? 0) + 1, width + 1), h = lineHeight * CGFloat(rows.count)
        guard let ctx = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldSmoothFonts(false)
        for (i, line) in rows.enumerated() {
            let x = centered ? (w - widths[i]) / 2 : 0
            ctx.textPosition = CGPoint(x: x, y: h - lineHeight * CGFloat(i) - ascent)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage().map { ($0, CGSize(width: w, height: h)) }
    }

    static func width(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// A layer with no implicit animations. Motion is always asked for.
class Quiet: CALayer {
    override func action(forKey event: String) -> CAAction? { nil }
}

final class TextLayer: Quiet {
    private var text = "", font: NSFont?, color: CGColor?, width = 0, lines = 0, scale: CGFloat = 0, centered = false, cut = CTLineTruncationType.middle
    /// Sets the text and sizes the layer to fit. The origin is left alone.
    /// `shared` is for words many rows repeat, such as "Folder": they are drawn once and reused.
    func set(_ s: String, _ font: NSFont, _ color: CGColor, width: CGFloat, lines: Int = 1, centered: Bool = false, scale: CGFloat,
             truncate: CTLineTruncationType = .middle, shared: Bool = false) {
        let w = Int(width)
        if s == text, font === self.font || font.isEqual(self.font), w == self.width, lines == self.lines, scale == self.scale, centered == self.centered, truncate == cut,
           let c = self.color, c === color || c == color { return }
        text = s; self.font = font; self.color = color; self.width = w; self.lines = lines; self.scale = scale; self.centered = centered; cut = truncate
        let r = shared ? TextCache.image(s, font, color, width: width, truncate: truncate, scale: scale)
                       : Txt.image(s, font, color, width: width, lines: lines, centered: centered, truncate: truncate, scale: scale)
        guard let r else { contents = nil; bounds.size = .zero; return }
        contentsScale = scale
        contents = r.image
        bounds.size = r.size
    }
    func place(_ x: CGFloat, _ y: CGFloat) { frame = CGRect(x: x.rounded(), y: y.rounded(), width: bounds.width, height: bounds.height) }
    func clear() { text = ""; font = nil; color = nil; contents = nil; bounds.size = .zero }
}

/// Short texts that repeat down a column. One bitmap serves every row that shows the same words.
enum TextCache {
    private struct Key: Hashable { var s: String, font: ObjectIdentifier, color: [CGFloat], width: Int, cut: UInt32, scale: CGFloat }
    nonisolated(unsafe) private static var store: [Key: (image: CGImage, size: CGSize)] = [:]
    nonisolated(unsafe) private static var bytes = 0
    static func image(_ s: String, _ font: NSFont, _ color: CGColor, width: CGFloat, truncate: CTLineTruncationType, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let k = Key(s: s, font: ObjectIdentifier(font), color: color.components ?? [], width: Int(width), cut: truncate.rawValue, scale: scale)
        if let hit = store[k] { return hit }
        guard let r = Txt.image(s, font, color, width: width, truncate: truncate, scale: scale) else { return nil }
        // Rows already on screen keep their bitmaps, so starting over is cheap.
        if bytes > 1 << 20 { clear() }
        bytes += r.image.bytesPerRow * r.image.height
        store[k] = r
        return r
    }
    static func clear() { store.removeAll(); bytes = 0 }
}

// MARK: Symbols

/// Tinted system symbols. Drawing one makes macOS load its vector engine, so the shapes are saved
/// after the first launch and later launches read small bitmaps instead.
@MainActor enum Sym {
    private struct Mask: Codable { var w: Int, h: Int, alpha: Data }
    private static var cache: [String: CGImage] = [:]
    private static var masks: [String: Mask] = {
        guard let d = try? Data(contentsOf: file) else { return [:] }
        return (try? PropertyListDecoder().decode([String: Mask].self, from: d)) ?? [:]
    }()
    private static var saving = false
    /// Symbols can change with macOS, so each system version keeps its own file.
    private static let file: URL = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/com.abhaychandra.folio/symbols-\(v.majorVersion).\(v.minorVersion).\(v.patchVersion).plist")
    }()

    static func image(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium, _ color: CGColor, scale: CGFloat = 2) -> CGImage? {
        let shape = "\(name)|\(size)|\(weight.rawValue)|\(scale)"
        let key = "\(shape)|\(color.components ?? [])"
        if let c = cache[key] { return c }
        guard let m = masks[shape] ?? draw(name, size, weight, scale, shape), let out = tint(m, color) else { return nil }
        if cache.count > 200 { cache.removeAll() }
        cache[key] = out
        return out
    }

    /// Pixels are stored blue, green, red, alpha.
    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }
    private static func tint(_ m: Mask, _ color: CGColor) -> CGImage? {
        guard m.alpha.count == m.w * m.h, let ctx = canvas(m.w, m.h), let px = ctx.data?.assumingMemoryBound(to: UInt8.self),
              let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        let bgr = [c.blueComponent, c.greenComponent, c.redComponent], opacity = c.alphaComponent
        for y in 0..<m.h {
            for x in 0..<m.w {
                let a = CGFloat(m.alpha[m.alpha.startIndex + y * m.w + x]) * opacity
                guard a > 0 else { continue }
                let at = y * ctx.bytesPerRow + x * 4
                for i in 0..<3 { px[at + i] = UInt8(min(255, max(0, bgr[i]) * a)) }
                px[at + 3] = UInt8(a)
            }
        }
        return ctx.makeImage()
    }

    private static func draw(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ scale: CGFloat, _ shape: String) -> Mask? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let img = base.withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
        let w = Int(ceil(img.size.width * scale)), h = Int(ceil(img.size.height * scale))
        guard let ctx = canvas(w, h) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let px = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var alpha = Data(count: w * h)
        for y in 0..<h { for x in 0..<w { alpha[y * w + x] = px[y * ctx.bytesPerRow + x * 4 + 3] } }
        let m = Mask(w: w, h: h, alpha: alpha)
        masks[shape] = m
        if !saving {
            saving = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                saving = false
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let e = PropertyListEncoder()
                e.outputFormat = .binary
                try? e.encode(masks).write(to: file, options: .atomic)
            }
        }
        return m
    }
    static func clear() { cache.removeAll() }
}

// MARK: Motion

/// Core Animation springs. They run in the window server, so they stay smooth while the app works.
@MainActor enum Motion {
#if DRIVER
    /// The test Macs have Reduce Motion switched on, which would leave every animation untested.
    static let reduced = false
#else
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
#endif

    static func spring(_ key: String, stiffness: CGFloat = 420, damping: CGFloat = 34) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: key)
        a.stiffness = stiffness
        a.damping = damping
        a.mass = 1
        a.duration = min(a.settlingDuration, 0.9)
        return a
    }

    /// Slides a layer from where it used to be to where it is now.
    static func slide(_ layer: CALayer?, from delta: CGPoint, stiffness: CGFloat = 420, damping: CGFloat = 34) {
        guard let layer, !reduced, abs(delta.x) + abs(delta.y) > 0.5 else { return }
        let a = spring("position", stiffness: stiffness, damping: damping)
        a.isAdditive = true
        a.fromValue = NSValue(point: delta)
        a.toValue = NSValue(point: .zero)
        layer.add(a, forKey: nil)
    }

    static func scale(_ layer: CALayer?, from: CGFloat, to: CGFloat = 1, stiffness: CGFloat = 420, damping: CGFloat = 26, center: CGPoint? = nil) {
        guard let layer, !reduced else { return }
        // Backing layers are anchored at a corner, so scaling needs a shift to look centered.
        let c = center ?? CGPoint(x: layer.bounds.width * (0.5 - layer.anchorPoint.x), y: layer.bounds.height * (0.5 - layer.anchorPoint.y))
        func m(_ s: CGFloat) -> CATransform3D {
            CATransform3DScale(CATransform3DMakeTranslation(c.x * (1 - s), c.y * (1 - s), 0), s, s, 1)
        }
        let a = spring("transform", stiffness: stiffness, damping: damping)
        a.fromValue = NSValue(caTransform3D: m(from))
        a.toValue = NSValue(caTransform3D: m(to))
        layer.add(a, forKey: "scale")
    }

    static func fade(_ layer: CALayer?, from: Float, to: Float, _ time: CFTimeInterval = 0.16, delay: CFTimeInterval = 0) {
        guard let layer else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = time
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if delay > 0 { a.beginTime = CACurrentMediaTime() + delay; a.fillMode = .backwards }
        layer.add(a, forKey: "fade")
    }

    /// Animates view frames set inside `body`.
    static func views(_ time: TimeInterval = 0.28, _ body: () -> Void, done: (() -> Void)? = nil) {
        if reduced { body(); done?(); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = time
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            c.allowsImplicitAnimation = true
            body()
        }, completionHandler: done)
    }
}

// MARK: Basic views

/// A flipped, layer-backed view that never allocates a backing store of its own.
class Box: NSView, Themed {
    var fill: (() -> CGColor?)? { didSet { applyTheme() } }
    init(radius: CGFloat = 0) {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    func applyTheme() { if let fill { layer?.backgroundColor = fill() } }
    /// Shadows and colors set before the view had a window are applied again here.
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { applyTheme() } }
    var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Changes the fill. With `soft`, the old color melts into the new one instead of switching.
    func setFill(_ color: CGColor?, soft: Bool, time: CFTimeInterval = 0.18) {
        guard let layer else { return }
        let old = layer.backgroundColor
        if old == color { return }
        let seen = layer.presentation()?.backgroundColor ?? old
        layer.backgroundColor = color
        guard soft, !Motion.reduced, window != nil, let from = seen ?? color?.copy(alpha: 0), let to = color ?? seen?.copy(alpha: 0) else {
            layer.removeAnimation(forKey: "fill"); return
        }
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = from
        a.toValue = to
        a.duration = time
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "fill")
    }
}

/// A soft card: rounded, lifted by a faint shadow, no outline.
class Card: Box {
    init() {
        super.init(radius: Metric.radius)
        fill = { T.sheet }
        shadow = NSShadow()
        layer?.shadowOffset = CGSize(width: 0, height: 1)
        layer?.shadowRadius = 5
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() {
        super.applyTheme()
        layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        layer?.shadowOpacity = T.dark ? 0.22 : 0.07
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: s), cornerWidth: Metric.radius, cornerHeight: Metric.radius, transform: nil)
    }
}

final class Label: Box {
    private let t = TextLayer()
    var text: String { didSet { if text != oldValue { needsLayout = true; setAccessibilityLabel(text) } } }
    var font: NSFont { didSet { needsLayout = true } }
    var color: () -> CGColor { didSet { needsLayout = true } }
    var centered = false
    var lines = 1
    init(_ text: String = "", _ font: NSFont = Txt.body, _ color: @escaping () -> CGColor = { T.text }) {
        self.text = text; self.font = font; self.color = color
        super.init()
        layer?.addSublayer(t)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { needsLayout = true }
    override func layout() {
        super.layout()
        t.set(text, font, color(), width: bounds.width, lines: lines, centered: centered, scale: scale)
        t.place(centered ? (bounds.width - t.bounds.width) / 2 : 0, (bounds.height - t.bounds.height) / 2)
    }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    var fitting: CGFloat { Txt.width(text, font) + 2 }
}

/// Icon and/or label button with a soft hover fill.
class SoftButton: Box {
    var symbol: String? { didSet { if symbol != oldValue { refresh() } } }
    var title: String? { didSet { if title != oldValue { refresh() } } }
    var action: () -> Void
    var isOn = false { didSet { if isOn != oldValue { refresh() } } }
    var enabled = true { didSet { if enabled != oldValue { refresh() } } }
    var symbolSize: CGFloat = 13
    var tint: (() -> CGColor)? { didSet { refresh() } }
    var idleFill: (() -> CGColor)? { didSet { refresh() } }
    private let icon = Quiet(), label = TextLayer()
    private(set) var hovering = false, pressing = false

    init(_ symbol: String? = nil, title: String? = nil, tip: String? = nil, _ action: @escaping () -> Void = {}) {
        self.symbol = symbol; self.title = title; self.action = action
        super.init(radius: 7)
        layer?.addSublayer(icon)
        layer?.addSublayer(label)
        toolTip = tip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tip ?? title)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { refresh() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func layout() { super.layout(); refresh() }
    func refresh() {
        let color = !enabled ? T.third : tint?() ?? (isOn ? T.accentText : T.dark ? CGColor(gray: 1, alpha: 0.72) : CGColor(gray: 0, alpha: 0.66))
        // Hover arrives at once and leaves softly, so sweeping across a toolbar never flickers.
        setFill(!enabled ? (idleFill == nil ? nil : T.field) : pressing ? T.press : isOn ? T.select : hovering ? T.hover : idleFill?(), soft: enabled && !pressing && !hovering)
        var x: CGFloat = 0
        var iw: CGFloat = 0
        if let symbol, let img = Sym.image(symbol, symbolSize, .medium, color, scale: scale) {
            icon.contents = img
            icon.contentsScale = scale
            iw = CGFloat(img.width) / scale
            icon.bounds.size = CGSize(width: iw, height: CGFloat(img.height) / scale)
        } else { icon.contents = nil }
        if let title { label.set(title, Txt.tiny, color, width: 300, scale: scale) } else { label.clear() }
        let gap: CGFloat = symbol != nil && title != nil ? 5 : 0
        x = ((bounds.width - iw - gap - label.bounds.width) / 2).rounded()
        icon.frame.origin = CGPoint(x: x, y: ((bounds.height - icon.bounds.height) / 2 * scale).rounded() / scale)
        label.place(x + iw + gap, (bounds.height - label.bounds.height) / 2)
    }
    var fitting: CGFloat {
        var w: CGFloat = 18
        if let symbol, let img = Sym.image(symbol, symbolSize, .medium, T.text, scale: 2) { w += CGFloat(img.width) / 2 }
        if let title { w += Txt.width(title, Txt.tiny) + (symbol != nil ? 5 : 0) + 2 }
        return w
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; pressing = false; refresh() }
    override func mouseDown(with event: NSEvent) { guard enabled else { return }; pressing = true; refresh(); Motion.scale(icon, from: 0.86) }
    override func mouseUp(with event: NSEvent) {
        guard pressing else { return }
        pressing = false
        refresh()
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func accessibilityPerformPress() -> Bool { guard enabled else { return false }; action(); return true }
}

/// A borderless text field on a soft fill.
final class SoftField: Box, NSTextFieldDelegate {
    let field = NSTextField()
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onMove: ((Int) -> Void)?
    private let icon = Quiet()
    private let symbol: String?
    init(_ placeholder: String, symbol: String? = nil, size: CGFloat = 12.5) {
        self.symbol = symbol
        super.init(radius: 8)
        fill = { T.field }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: size)
        field.placeholderString = placeholder
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        addSubview(field)
        layer?.addSublayer(icon)
    }
    required init?(coder: NSCoder) { fatalError() }
    var text: String { get { field.stringValue } set { field.stringValue = newValue } }
    override func applyTheme() { super.applyTheme(); needsLayout = true }
    override func layout() {
        super.layout()
        var x: CGFloat = 8
        if let symbol, let img = Sym.image(symbol, (field.font?.pointSize ?? 12) - 0.5, .medium, T.third, scale: scale) {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: 9, y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
            x = 9 + w + 5
        }
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = CGRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - x - 8, height: h)
    }
    func controlTextDidChange(_ n: Notification) { onChange?(field.stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): onSubmit?(); return onSubmit != nil
        case #selector(NSResponder.cancelOperation(_:)): onCancel?(); return onCancel != nil
        case #selector(NSResponder.moveUp(_:)): onMove?(-1); return onMove != nil
        case #selector(NSResponder.moveDown(_:)): onMove?(1); return onMove != nil
        default: return false
        }
    }
}

/// A small segmented control whose selection pill slides.
final class Segments: Box {
    private let pill = Quiet()
    private var buttons: [SoftButton] = []
    var onPick: ((Int) -> Void)?
    var selected = 0 { didSet { if selected != oldValue { needsLayout = true; moved = oldValue } } }
    private var moved: Int?
    init(symbols: [(String, String)] = [], titles: [String] = []) {
        super.init(radius: 8)
        fill = { T.field }
        pill.cornerRadius = 6
        pill.cornerCurve = .continuous
        pill.shadowOpacity = 0.12
        pill.shadowRadius = 1.5
        pill.shadowOffset = CGSize(width: 0, height: 0.5)
        layer?.addSublayer(pill)
        let items: [(String?, String?, String?)] = symbols.map { ($0.0, nil, $0.1) } + titles.map { (nil, $0, nil) }
        for (i, it) in items.enumerated() {
            let b = SoftButton(it.0, title: it.1, tip: it.2) { [weak self] in self?.onPick?(i) }
            b.symbolSize = 11.5
            b.layer?.cornerRadius = 6
            buttons.append(b)
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func applyTheme() { super.applyTheme(); pill.backgroundColor = T.dark ? CGColor(gray: 1, alpha: 0.16) : T.raised }
    override func layout() {
        super.layout()
        let w = (bounds.width - 4) / CGFloat(max(1, buttons.count))
        for (i, b) in buttons.enumerated() {
            b.frame = CGRect(x: 2 + w * CGFloat(i), y: 2, width: w, height: bounds.height - 4)
            b.tint = i == selected ? { T.text } : { T.second }
        }
        pill.frame = CGRect(x: 2 + w * CGFloat(selected), y: 2, width: w, height: bounds.height - 4)
        if let m = moved { Motion.slide(pill, from: CGPoint(x: CGFloat(m - selected) * w, y: 0)); moved = nil }
    }
}
