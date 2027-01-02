// Draws the app icon at every size macOS asks for.
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
func draw(_ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    c.scaleBy(x: s, y: s)
    func fill(_ p: CGPath, _ a: CGColor, _ b: CGColor) {
        c.saveGState(); c.addPath(p); c.clip()
        let r = p.boundingBox
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [a, b] as CFArray, locations: nil)!, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
        c.restoreGState()
    }
    func round(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
    func shadow(_ p: CGPath, _ y: CGFloat, _ blur: CGFloat, _ a: CGFloat) {
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: y * s), blur: blur * s, color: CGColor(gray: 0, alpha: a)); c.addPath(p); c.setFillColor(.white); c.fillPath(); c.restoreGState()
    }
    let tile = round(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    shadow(tile, -12, 26, 0.3)
    fill(tile, rgb(252, 252, 253), rgb(226, 230, 238))
    // Two sheets rising out of a folder.
    let back = round(CGRect(x: 236, y: 300, width: 552, height: 400), 60)
    fill(back, rgb(38, 96, 214), rgb(28, 78, 186))
    for (x, y, w, tone) in [(290, 420, 444, 0.86), (262, 380, 500, 1.0)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        let p = round(CGRect(x: x, y: y, width: w, height: 330), 40)
        shadow(p, -4, 18, 0.18)
        fill(p, CGColor(gray: tone, alpha: 1), CGColor(gray: tone * 0.94, alpha: 1))
    }
    let front = round(CGRect(x: 212, y: 262, width: 600, height: 336), 72)
    shadow(front, -10, 34, 0.28)
    fill(front, rgb(110, 172, 255), rgb(48, 118, 244))
    c.addPath(round(CGRect(x: 216, y: 266, width: 592, height: 328), 68)); c.setStrokeColor(CGColor(gray: 1, alpha: 0.35)); c.setLineWidth(6); c.strokePath()
    return c.makeImage()!
}
for (n, k) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(out)/icon_\(n)x\(n)\(k == 2 ? "@2x" : "").png") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, draw(n * k), nil); CGImageDestinationFinalize(d)
}
