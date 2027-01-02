// CI only: fills a pretend home folder with believable files.
import AppKit
let home = CommandLine.arguments[1], fm = FileManager.default
func dir(_ p: String) { try! fm.createDirectory(atPath: home + "/" + p, withIntermediateDirectories: true) }
func blob(_ p: String, _ n: Int, daysAgo: Double) {
    try! Data(count: n).write(to: URL(fileURLWithPath: home + "/" + p)); age(p, daysAgo)
}
func age(_ p: String, _ d: Double) { try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-d * 86400)], ofItemAtPath: home + "/" + p) }
for d in ["Desktop", "Documents/Client Work/Acme", "Documents/Client Work/Northwind", "Documents/Taxes/2025", "Documents/Travel", "Downloads", "Pictures/Screenshots", "Movies", "Music", "Developer/website", "Empty", "Public"] { dir(d) }
func photo(_ p: String, _ colors: [(CGFloat, CGFloat, CGFloat)], _ w: Int, _ h: Int, hills: Int) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func col(_ i: Int, _ a: CGFloat = 1) -> CGColor { let v = colors[i % colors.count]; return CGColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: a) }
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [col(0), col(1)] as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: 0, y: h), options: [])
    c.setFillColor(col(2)); c.fillEllipse(in: CGRect(x: Double(w) * 0.62, y: Double(h) * 0.6, width: Double(h) * 0.17, height: Double(h) * 0.17))
    for k in 0..<hills {
        let base = Double(h) * (0.52 - Double(k) * 0.11), path = CGMutablePath()
        path.move(to: .zero)
        for x in stride(from: 0, through: w, by: 4) { path.addLine(to: CGPoint(x: Double(x), y: base + sin(Double(x) / Double(w) * (4 + Double(k) * 1.7) + Double(k) * 2) * Double(h) * 0.07)) }
        path.addLine(to: CGPoint(x: w, y: 0)); path.closeSubpath()
        c.addPath(path); c.setFillColor(col(3 + k)); c.fillPath()
    }
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: home + "/" + p) as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}
photo("Pictures/Dunes.jpg", [(0.98, 0.72, 0.5), (0.45, 0.62, 0.86), (1, 0.95, 0.82), (0.86, 0.52, 0.34), (0.68, 0.36, 0.26), (0.4, 0.2, 0.2)], 1800, 1200, hills: 3)
photo("Pictures/Fjord.jpg", [(0.75, 0.88, 0.94), (0.2, 0.42, 0.66), (1, 1, 1), (0.32, 0.52, 0.62), (0.16, 0.34, 0.44), (0.07, 0.18, 0.26)], 1800, 1200, hills: 3)
photo("Pictures/Lavender.jpg", [(0.97, 0.78, 0.84), (0.5, 0.46, 0.8), (1, 0.93, 0.8), (0.56, 0.42, 0.74), (0.4, 0.27, 0.6), (0.23, 0.15, 0.4)], 1200, 1800, hills: 3)
photo("Pictures/Meadow.jpg", [(0.93, 0.95, 0.76), (0.52, 0.76, 0.9), (1, 0.97, 0.75), (0.52, 0.7, 0.36), (0.32, 0.54, 0.28), (0.16, 0.34, 0.2)], 1800, 1200, hills: 3)
photo("Pictures/Night Ridge.jpg", [(0.25, 0.24, 0.45), (0.05, 0.07, 0.18), (0.95, 0.93, 0.8), (0.17, 0.18, 0.36), (0.1, 0.11, 0.24), (0.04, 0.05, 0.12)], 1800, 1000, hills: 3)
photo("Pictures/Sunrise.jpg", [(1, 0.82, 0.58), (0.88, 0.46, 0.5), (1, 0.96, 0.85), (0.72, 0.34, 0.42), (0.5, 0.22, 0.36), (0.26, 0.12, 0.26)], 1500, 1500, hills: 3)
photo("Desktop/Cover idea.jpg", [(0.8, 0.9, 0.88), (0.24, 0.55, 0.55), (1, 1, 0.9), (0.2, 0.46, 0.46), (0.1, 0.3, 0.33)], 1600, 1000, hills: 2)
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let pdf = CGContext(URL(fileURLWithPath: home + "/Documents/Brand Guide.pdf") as CFURL, mediaBox: &box, nil)!
pdf.beginPDFPage(nil)
pdf.setFillColor(CGColor(srgbRed: 0.13, green: 0.3, blue: 0.55, alpha: 1)); pdf.fill(CGRect(x: 0, y: 420, width: 595, height: 422))
pdf.setFillColor(CGColor(gray: 0.8, alpha: 1)); for i in 0..<9 { pdf.fill(CGRect(x: 60, y: 350 - i * 30, width: i % 3 == 2 ? 300 : 470, height: 10)) }
pdf.endPDFPage(); pdf.closePDF()
for (p, n, d) in [("Documents/Budget 2026.xlsx", 84_300, 0.1), ("Documents/Contract.docx", 45_120, 1.2), ("Documents/Pitch Deck.key", 0, 3), ("Documents/Notes.md", 3_420, 0.02), ("Documents/Meeting recording.m4a", 18_400_000, 6),
                  ("Documents/Logo.svg", 8_100, 12), ("Documents/schema.sql", 12_900, 30), ("Documents/Résumé 2026.pdf", 210_000, 45), ("Documents/archive-2024.zip", 7_800_000, 400),
                  ("Downloads/IMG_2041.jpg", 2_400_000, 0.3), ("Downloads/IMG_2042.jpg", 2_700_000, 0.3), ("Downloads/IMG_2043.jpg", 1_900_000, 0.3), ("Downloads/Figma.dmg", 142_000_000, 2), ("Downloads/invoice-0091.pdf", 88_000, 4), ("Downloads/fonts.zip", 5_400_000, 9),
                  ("Movies/Launch teaser.mp4", 96_000_000, 5), ("Movies/Drone test.mov", 210_000_000, 20), ("Music/Demo mix.wav", 41_000_000, 8), ("Developer/website/index.html", 4_300, 1), ("Developer/website/bundle.js", 900_000, 1), ("Documents/Client Work/Acme/Proposal.docx", 60_000, 2), ("Documents/Client Work/Acme/Scope.xlsx", 22_000, 2), ("Documents/Travel/Itinerary.txt", 900, 3)] {
    if p.hasSuffix(".key") { blob(p, 6_200_000, daysAgo: d) } else { blob(p, n, daysAgo: d) }
}
try? (URL(fileURLWithPath: home + "/Documents/Contract.docx") as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
try? (URL(fileURLWithPath: home + "/Documents/Budget 2026.xlsx") as NSURL).setResourceValue(["Green", "Blue"], forKey: .tagNamesKey)
dir("Big")
for i in 0..<50_000 { close(open(home + "/Big/Scan \(i).\(["jpg", "txt", "pdf", "mp3"][i % 4])", O_CREAT | O_WRONLY, 0o644)) }
print("demo ready")
