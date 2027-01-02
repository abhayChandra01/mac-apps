import CoreGraphics
import CoreText
import Foundation

/// What a file can be turned into.
enum Target: String, Codable, CaseIterable {
    case pdf, jpeg, png, heic, word, excel, powerpoint, csv, text

    var title: String {
        switch self {
        case .pdf: return "PDF"
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .word: return "Word"
        case .excel: return "Excel"
        case .powerpoint: return "PowerPoint"
        case .csv: return "CSV"
        case .text: return "Plain Text"
        }
    }
    var ext: String {
        switch self {
        case .jpeg: return "jpg"
        case .word: return "docx"
        case .excel: return "xlsx"
        case .powerpoint: return "pptx"
        case .text: return "txt"
        default: return rawValue
        }
    }
}

/// Apple's office apps, which read and write Office files far better than macOS does by itself.
enum Suite: String, Codable, CaseIterable { case pages, numbers, keynote }

/// Which conversions make sense for which files. Only these are offered in menus.
enum Conversions {
    static let pictures: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp", "avif", "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "svg"]
    static let rich: Set<String> = ["rtf", "rtfd", "doc", "odt"]
    static let web: Set<String> = ["html", "htm"]
    static let markdown: Set<String> = ["md", "markdown"]

    static func isText(_ ext: String) -> Bool {
        let k = Kind.of(ext: ext)
        return (k == .text || k == .code) && !web.contains(ext) && ext != "ipynb"
    }
    /// The app that has to do the work, if macOS can't do it well alone.
    static func suite(_ ext: String) -> Suite? {
        switch ext {
        case "docx", "pages": return .pages
        case "xlsx", "numbers", "csv", "tsv": return .numbers
        case "pptx", "key": return .keynote
        default: return nil
        }
    }

    static func targets(_ ext: String, has: (Suite) -> Bool) -> [Target] {
        if pictures.contains(ext) {
            return [.pdf, .jpeg, .png, .heic].filter { t in
                !(t == .jpeg && (ext == "jpg" || ext == "jpeg") || t == .png && ext == "png" || t == .heic && (ext == "heic" || ext == "heif"))
            }
        }
        if ext == "pdf" { return [.jpeg, .png, .word, .text] }
        if rich.contains(ext) { return [.pdf, .word, .text] }
        if web.contains(ext) || markdown.contains(ext) { return [.pdf] }
        if let s = suite(ext) {
            guard has(s) else { return ext == "docx" ? [.pdf, .text] : ext == "csv" || ext == "tsv" ? [.excel] : [] }
            switch ext {
            case "docx": return [.pdf, .text]
            case "pages": return [.pdf, .word]
            case "xlsx": return [.pdf, .csv]
            case "numbers": return [.pdf, .excel, .csv]
            case "csv", "tsv": return [.pdf, .excel]
            case "key": return [.pdf, .powerpoint]
            default: return [.pdf]
            }
        }
        if isText(ext) { return Kind.of(ext: ext) == .text ? [.pdf, .word] : [.pdf] }
        return []
    }
    /// What every file in a selection can become.
    static func shared(_ exts: Set<String>, has: (Suite) -> Bool) -> [Target] {
        guard let first = exts.first else { return [] }
        let rest = exts.dropFirst().map { Set(targets($0, has: has)) }
        return targets(first, has: has).filter { t in rest.allSatisfy { $0.contains(t) } }
    }
    /// True when only the words survive, which the menu has to say.
    static func wordsOnly(_ ext: String, _ t: Target, has: (Suite) -> Bool) -> Bool {
        ext == "pdf" && t == .word || ext == "doc" && t != .text || ext == "docx" && t == .pdf && !has(.pages)
    }

    /// Where to cut a long page so that no line, picture or table row is sliced in half.
    static func breaks(height: CGFloat, page: CGFloat, boxes: [(top: CGFloat, bottom: CGFloat)]) -> [CGFloat] {
        guard height > 0, page > 10 else { return [] }
        let list = boxes.filter { $0.bottom - $0.top < page * 0.75 }.sorted { $0.top < $1.top }
        var out: [CGFloat] = [], at: CGFloat = 0, from = 0
        while at + page < height - 0.5 {
            var cut = at + page
            while from < list.count && list[from].top < at - page { from += 1 }
            var moved = true
            while moved {
                moved = false
                var i = from
                while i < list.count && list[i].top < cut - 0.5 {
                    if list[i].bottom > cut + 0.5 { cut = list[i].top; moved = true; break }
                    i += 1
                }
            }
            if cut < at + page * 0.25 { cut = at + page }
            out.append(cut)
            at = cut
        }
        out.append(height)
        return out
    }
}

// MARK: Edits

/// Changes to a picture, in the order they apply: turn, crop, resize.
struct PictureEdit: Codable, Equatable {
    /// Quarter turns clockwise.
    var turn = 0
    /// Part to keep, from 0 to 1, measured from the top left of the turned picture.
    var crop: CGRect?
    /// Part of the original size, from 0 to 1.
    var size: Double = 1
    var quality = 0.88
}

/// Something added on top of a page. Positions are in the page's own space, so they survive turning and cropping.
struct PageMark: Codable, Equatable {
    enum Kind: String, Codable { case highlight, text, ink }
    var id = UUID()
    var kind: Kind
    var rects: [CGRect] = []
    var text = ""
    var size: CGFloat = 14
    /// Top left corner of a text, as it reads.
    var at = CGPoint.zero
    /// How far the page was turned when the text was placed, so that it reads upright.
    var angle = 0
    var strokes: [[CGPoint]] = []
    var width: CGFloat = 1.6

    private static func font(_ s: CGFloat) -> CTFont { CTFontCreateWithName("Helvetica" as CFString, s, nil) }
    private func lines() -> [CTLine] {
        let a = [kCTFontAttributeName: PageMark.font(size), kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        return text.components(separatedBy: "\n").map { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, ($0.isEmpty ? " " : $0) as CFString, a)!) }
    }
    /// From text space (start at the top left, going down) to page space.
    private var textSpace: CGAffineTransform { CGAffineTransform(translationX: at.x, y: at.y).rotated(by: CGFloat(angle) * .pi / 180) }

    var bounds: CGRect {
        switch kind {
        case .highlight: return rects.reduce(CGRect.null) { $0.union($1) }
        case .ink: return strokes.joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -width, dy: -width)
        case .text:
            let l = lines(), w = l.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
            let h = size * 1.25 * CGFloat(l.count) + 2
            return CGRect(x: 0, y: -h, width: CGFloat(w) + 2, height: h).applying(textSpace)
        }
    }
    mutating func move(_ d: CGPoint) {
        at = CGPoint(x: at.x + d.x, y: at.y + d.y)
        rects = rects.map { $0.offsetBy(dx: d.x, dy: d.y) }
        strokes = strokes.map { $0.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) } }
    }
    var inkPath: CGPath {
        let p = CGMutablePath()
        for s in strokes where !s.isEmpty {
            p.move(to: s[0])
            if s.count == 1 { p.addLine(to: CGPoint(x: s[0].x + 0.1, y: s[0].y)) }
            // Curves through the middle of each pair of points look drawn rather than plotted.
            for i in 1..<max(1, s.count) {
                let m = CGPoint(x: (s[i - 1].x + s[i].x) / 2, y: (s[i - 1].y + s[i].y) / 2)
                p.addQuadCurve(to: m, control: s[i - 1])
                if i == s.count - 1 { p.addLine(to: s[i]) }
            }
        }
        return p
    }
    /// Draws in page space. The preview and the saved file both come through here, so they match.
    func draw(_ c: CGContext) {
        c.saveGState()
        switch kind {
        case .highlight:
            c.setBlendMode(.multiply)
            c.setFillColor(PageMark.yellow)
            rects.forEach { c.fill($0) }
        case .ink:
            c.setStrokeColor(CGColor(srgbRed: 0.05, green: 0.08, blue: 0.3, alpha: 1))
            c.setLineWidth(width); c.setLineCap(.round); c.setLineJoin(.round)
            c.addPath(inkPath); c.strokePath()
        case .text:
            c.concatenate(textSpace)
            for (i, l) in lines().enumerated() {
                c.textMatrix = .identity
                c.textPosition = CGPoint(x: 1, y: -size * (1 + 1.25 * CGFloat(i)))
                CTLineDraw(l, c)
            }
        }
        c.restoreGState()
    }
    static let yellow = CGColor(srgbRed: 1, green: 0.88, blue: 0.3, alpha: 0.75)
}

/// One page of the result: where it comes from and what changed.
struct PageEdit: Codable, Equatable {
    var id = UUID()
    var file: String
    var page: Int
    /// Added degrees clockwise.
    var turn = 0
    /// Part to keep, in page space.
    var crop: CGRect?
    var marks: [PageMark] = []
}

/// From a page's own space to the page as it is shown, with the origin at the bottom left.
enum PageSpace {
    static func clean(_ r: Int) -> Int { ((r % 360) + 360) % 360 }
    static func size(_ box: CGRect, _ rotation: Int) -> CGSize {
        clean(rotation) % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }
    static func shown(_ box: CGRect, _ rotation: Int) -> CGAffineTransform {
        let move = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        switch clean(rotation) {
        case 90: return move.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width))
        case 180: return move.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height))
        case 270: return move.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0))
        default: return move
        }
    }
}

struct TextEdit: Codable, Equatable {
    var text: String?
    var size: Double = 11
    var letter = TextEdit.usesLetter
    var paper: CGSize { letter ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842) }
    static var usesLetter: Bool { ["US", "CA", "MX", "PH", "CL", "CO"].contains(Locale.current.region?.identifier ?? "") }
}

// MARK: Work for the helper

/// Sent to the helper as JSON. It runs, answers line by line, and quits, so its memory goes back to macOS each time.
struct ConvertJob: Codable {
    var files: [String]
    var target: Target
    /// One result from all the files.
    var combine = false
    var picture: PictureEdit?
    var pages: [PageEdit]?
    var text: TextEdit?
    /// Name of the result without its extension. The file's own name otherwise.
    var name: String?
    /// Added to the file's own name, such as " small".
    var suffix: String?
    /// Folder for the result. Beside the original otherwise.
    var folder: String?
    /// Where Pages, Numbers and Keynote are.
    var apps: [String: String] = [:]
    /// Marks this job's unfinished files, so that they can be removed if it is stopped.
    var token = UUID().uuidString

    init(_ files: [String], to target: Target) { self.files = files; self.target = target }
    var partial: String { FileJob.tempPrefix + token }
    /// Removes what a stopped job left behind.
    func clean() {
        for d in Set(folder.map { [$0] } ?? files.map(Paths.parent)) {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where n.hasPrefix(partial) { try? FileManager.default.removeItem(atPath: Paths.join(d, n)) }
        }
        try? FileManager.default.removeItem(atPath: scratch)
    }
    /// A private folder for files that other apps have to open.
    var scratch: String { NSTemporaryDirectory() + "tidy-" + token }
}

struct ConvertReply: Codable {
    var index = 0
    var path: String?
    var error: String?
}
