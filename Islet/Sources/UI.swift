import AppKit

// Everything on screen is a bare CALayer. No NSViews per control, no SwiftUI, no images for icons:
// shapes are rasterised by the window server, so they cost this process almost nothing.

let noAnim = NSNull()

/// Layers whose implicit animations are off; all motion is explicit.
class Layer: CALayer { override func action(forKey event: String) -> CAAction? { noAnim } }
final class Shape: CAShapeLayer { override func action(forKey event: String) -> CAAction? { noAnim } }
final class Text: CATextLayer {
    override func action(forKey event: String) -> CAAction? { noAnim }
    var text: String {
        get { string as? String ?? "" }
        set { if newValue != string as? String { string = newValue } }
    }
}

enum Palette {
    static func rgb(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
    }
    static func white(_ a: CGFloat) -> CGColor { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: a) }
    static let black = rgb(0)
    static let clear = white(0)
    static let primary = white(0.96)
    static let secondary = white(0.55)
    static let tertiary = white(0.32)
    static let card = white(0.07)
    static let cardHover = white(0.13)
    static let hairline = white(0.07)
    static let blue = rgb(0x5AC8FA)
    static let purple = rgb(0xB79CFF)
    static let teal = rgb(0x5EEAD4)
    static let green = rgb(0x4ADE80)
    static let orange = rgb(0xFFA45C)
    static let red = rgb(0xFF6B6B)
}

var screenScale: CGFloat = 2

enum Align { case left, center, right }

func makeText(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: CGColor = Palette.primary,
              frame: CGRect, align: Align = .left, digits: Bool = false) -> Text {
    let t = Text()
    t.contentsScale = screenScale
    t.font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    t.fontSize = size
    t.foregroundColor = color
    t.alignmentMode = align == .left ? .left : align == .center ? .center : .right
    t.truncationMode = .end
    t.frame = frame
    t.string = s
    return t
}

func roundRect(_ r: CGRect, _ radius: CGFloat, _ color: CGColor) -> Layer {
    let l = Layer()
    l.frame = r
    l.cornerRadius = radius
    l.cornerCurve = .continuous
    l.backgroundColor = color
    if color === Palette.card { edge(l) }
    return l
}

/// A hairline of light around a card, so that it reads as a surface and not as a hole.
func edge(_ l: CALayer) {
    l.borderWidth = 1 / screenScale
    l.borderColor = Palette.hairline
}

/// Parses the M/L/C/Z strings that tools/gen_icons.py writes.
func iconPath(_ s: StaticString, _ size: CGFloat) -> CGPath {
    let p = CGMutablePath(), k = size / 24
    var v = [CGFloat](), cur: Double = 0, scale: Double = 0, neg = false, has = false, op: UInt8 = 0
    v.reserveCapacity(6)
    func number() {
        if has { v.append(CGFloat(neg ? -cur : cur) * k) }
        cur = 0; scale = 0; neg = false; has = false
    }
    func command() {
        number()
        switch op {
        case 77: p.move(to: CGPoint(x: v[0], y: v[1]))
        case 76: p.addLine(to: CGPoint(x: v[0], y: v[1]))
        case 67: p.addCurve(to: CGPoint(x: v[4], y: v[5]), control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3]))
        case 90: p.closeSubpath()
        default: break
        }
        v.removeAll(keepingCapacity: true)
    }
    for c in UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount) {
        switch c {
        case 48...57:
            has = true
            if scale == 0 { cur = cur * 10 + Double(c - 48) } else { cur += Double(c - 48) * scale; scale /= 10 }
        case 46: scale = 0.1; has = true
        case 45: neg = true
        case 32: number()
        default: command(); op = c
        }
    }
    command()
    return p
}

func makeIcon(_ i: StaticString, size: CGFloat, at c: CGPoint, color: CGColor = Palette.primary, width: CGFloat = 1.7, fill: Bool = false) -> Shape {
    let s = Shape()
    s.bounds = CGRect(x: 0, y: 0, width: size, height: size)
    s.position = c
    s.path = iconPath(i, size)
    s.strokeColor = color
    s.fillColor = fill ? color : nil
    s.lineWidth = width
    s.lineCap = .round
    s.lineJoin = .round
    s.contentsScale = screenScale
    return s
}

func makeRing(center: CGPoint, radius: CGFloat, width: CGFloat, color: CGColor) -> (track: Shape, arc: Shape) {
    func ring(_ c: CGColor) -> Shape {
        let s = Shape()
        s.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        s.position = center
        let p = CGMutablePath()
        p.addArc(center: CGPoint(x: radius, y: radius), radius: radius, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        s.path = p
        s.fillColor = nil
        s.strokeColor = c
        s.lineWidth = width
        s.lineCap = .round
        s.contentsScale = screenScale
        return s
    }
    let arc = ring(color)
    arc.strokeEnd = 0
    return (ring(Palette.white(0.09)), arc)
}

// MARK: motion

/// Spring from wherever the layer is right now, so every animation can be interrupted midway.
func spring(_ l: CALayer, _ key: String, to: Any, from: Any? = nil, delay: Double = 0, stiffness: CGFloat = 300, damping: CGFloat = 30) {
    let a = CASpringAnimation(keyPath: key)
    a.mass = 1
    a.stiffness = stiffness
    a.damping = damping
    a.fromValue = from ?? (l.presentation() ?? l).value(forKeyPath: key)
    a.toValue = to
    a.duration = min(a.settlingDuration, 1.2)
    if delay > 0 {
        a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + delay
        a.fillMode = .backwards
    }
    l.setValue(to, forKeyPath: key)
    l.add(a, forKey: key)
}

func ease(_ l: CALayer, _ key: String, to: Any, from: Any? = nil, _ duration: Double, delay: Double = 0,
          curve: CAMediaTimingFunctionName = .easeOut) {
    let a = CABasicAnimation(keyPath: key)
    a.fromValue = from ?? (l.presentation() ?? l).value(forKeyPath: key)
    a.toValue = to
    a.duration = duration
    a.timingFunction = CAMediaTimingFunction(name: curve)
    if delay > 0 {
        a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + delay
        a.fillMode = .backwards
    }
    l.setValue(to, forKeyPath: key)
    l.add(a, forKey: key)
}

/// The staggered entrance every tab uses.
func enter(_ layers: [CALayer], dx: CGFloat = 0, dy: CGFloat = 12, delay: Double = 0.03, step: Double = 0.018) {
    for (i, l) in layers.enumerated() {
        let d = delay + Double(min(i, 9)) * step      // a long list must not keep the last items waiting
        let o = l.opacity
        ease(l, "opacity", to: o, from: 0, 0.18, delay: d)
        if dy != 0 { spring(l, "transform.translation.y", to: 0, from: dy, delay: d, stiffness: 340, damping: 28) }
        if dx != 0 { spring(l, "transform.translation.x", to: 0, from: dx, delay: d, stiffness: 340, damping: 30) }
    }
}

/// "Draws" an icon's strokes on.
func drawOn(_ s: Shape, delay: Double = 0) { ease(s, "strokeEnd", to: 1, from: 0, 0.45, delay: delay, curve: .easeInEaseOut) }

// MARK: controls

class Button: Layer {
    var action: (() -> Void)?
    var drag: ((CGPoint, Bool) -> Void)?       // local point, finished
    var dragItems: (() -> [Shelf.Item])?       // files this button hands out when dragged
    var label = ""
    var isOn = false
    var rest = Palette.clear, over = Palette.cardHover
    private(set) var hovered = false
    var onHover: ((Bool) -> Void)?

    func setHover(_ h: Bool) {
        guard h != hovered else { return }
        hovered = h
        ease(self, "backgroundColor", to: h ? over : rest, h ? 0.08 : 0.2)
        onHover?(h)
    }
    func setPressed(_ p: Bool) {
        spring(self, "transform.scale", to: p ? 0.94 : 1.0, stiffness: 600, damping: p ? 44 : 20)
    }
    func restyle(rest: CGColor, over: CGColor) {
        self.rest = rest; self.over = over
        ease(self, "backgroundColor", to: hovered ? over : rest, 0.18)
    }
}

func makeButton(_ frame: CGRect, radius: CGFloat, label: String, rest: CGColor = Palette.clear, over: CGColor = Palette.cardHover,
                action: @escaping () -> Void) -> Button {
    let b = Button()
    b.frame = frame
    b.cornerRadius = radius
    b.cornerCurve = .continuous
    b.rest = rest; b.over = over
    b.backgroundColor = rest
    if rest === Palette.card { edge(b) }
    b.label = label
    b.action = action
    return b
}

func iconButton(_ i: StaticString, size: CGFloat = 15, center: CGPoint, box: CGFloat = 28, label: String, color: CGColor = Palette.primary,
                fill: Bool = false, rest: CGColor = Palette.clear, action: @escaping () -> Void) -> (Button, Shape) {
    let b = makeButton(CGRect(x: center.x - box / 2, y: center.y - box / 2, width: box, height: box), radius: box / 2, label: label,
                       rest: rest, action: action)
    let s = makeIcon(i, size: size, at: CGPoint(x: box / 2, y: box / 2), color: color, fill: fill)
    b.addSublayer(s)
    return (b, s)
}

func pillButton(_ i: StaticString?, _ title: String, frame: CGRect, tint: CGColor = Palette.primary, rest: CGColor = Palette.card,
                action: @escaping () -> Void) -> Button {
    let b = makeButton(frame, radius: min(frame.height / 2, 11), label: title, rest: rest, over: Palette.white(0.16), action: action)
    let h = frame.height
    if let i { b.addSublayer(makeIcon(i, size: 13, at: CGPoint(x: 18, y: h / 2), color: tint)) }
    let x: CGFloat = i == nil ? 0 : 31
    b.addSublayer(makeText(title, size: 12, weight: .medium, color: tint,
                           frame: CGRect(x: x, y: (h - 16) / 2, width: frame.width - x - (i == nil ? 0 : 6), height: 16), align: i == nil ? .center : .left))
    return b
}
