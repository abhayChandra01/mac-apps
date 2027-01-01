import AppKit
import PDFKit

/// Reading, changing and writing PDFs.
enum PDFs {
    static func open(_ path: String) throws -> PDFDocument {
        guard let d = PDFDocument(url: URL(fileURLWithPath: path)), d.pageCount > 0 || d.isLocked else { throw FSError("\(Paths.name(path)) can't be read as a PDF.") }
        if d.isLocked { throw FSError("\(Paths.name(path)) is locked with a password.") }
        return d
    }
    static func save(_ d: PDFDocument, to temp: String) throws {
        guard d.pageCount > 0 else { throw FSError("There are no pages to save.") }
        guard d.write(to: URL(fileURLWithPath: temp)) else { throw FSError("Can't save a PDF here.") }
    }

    /// One picture for each page. Several pages go into a folder of their own.
    static func pictures(_ path: String, _ target: Target, to temp: String) throws -> Bool {
        let doc = try open(path), many = doc.pageCount > 1
        if many { guard mkdir(temp, 0o777) == 0 else { throw FSError.posix("Can't create a folder here") } }
        let digits = max(2, String(doc.pageCount).count)
        for n in 0..<doc.pageCount {
            try autoreleasepool {
                guard let p = doc.page(at: n) else { return }
                let s = PageSpace.size(p.bounds(for: .cropBox), p.rotation), f = min(200 / 72, 8000 / max(s.width, s.height, 1))
                let w = max(1, Int(s.width * f)), h = max(1, Int(s.height * f))
                guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw FSError("Page \(n + 1) is too large.") }
                c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
                c.scaleBy(x: f, y: f)
                p.draw(with: .cropBox, to: c)
                guard let i = c.makeImage() else { throw FSError("Page \(n + 1) can't be drawn.") }
                let name = "Page " + String(repeating: "0", count: digits - String(n + 1).count) + "\(n + 1)." + target.ext
                try Pictures.write(i, [:], target, quality: 0.88, to: many ? Paths.join(temp, name) : temp)
            }
        }
        return many
    }

    static func words(_ path: String) throws -> NSAttributedString {
        let doc = try open(path), out = NSMutableAttributedString()
        for n in 0..<doc.pageCount {
            autoreleasepool {
                guard let s = doc.page(at: n)?.attributedString, s.length > 0 else { return }
                if out.length > 0 { out.append(NSAttributedString(string: "\n\n")) }
                out.append(s)
            }
        }
        guard !out.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FSError("\(Paths.name(path)) has no text to copy. It may be a scan.") }
        return out
    }

    static func combine(_ files: [String], to temp: String) throws {
        let out = PDFDocument()
        for (i, f) in files.enumerated() {
            try autoreleasepool {
                var from = f
                let made = temp + "-\(i).pdf"
                defer { unlink(made) }
                if Paths.ext(f) != "pdf" { try Engine.picturePDF(f, nil, to: made); from = made }
                let d = try open(from)
                for n in 0..<d.pageCount { if let p = d.page(at: n) { out.insert((p.copy() as? PDFPage) ?? p, at: out.pageCount) } }
            }
        }
        try save(out, to: temp)
    }

    /// Applies the page editor's changes. Pages stay real pages: text can still be selected, and links and form fields are kept.
    static func edit(_ pages: [PageEdit], to temp: String) throws {
        guard let first = pages.first else { throw FSError("There are no pages to save.") }
        var docs: [String: PDFDocument] = [:]
        for f in Set(pages.map(\.file)) { docs[f] = try open(f) }
        // The first file's document is reused, which keeps its bookmarks and details.
        let out = docs[first.file]!
        let own = (0..<out.pageCount).compactMap { out.page(at: $0) }
        let simple = pages.allSatisfy { $0.file == first.file } && pages.map(\.page) == Array(0..<own.count)
        if !simple { while out.pageCount > 0 { out.removePage(at: out.pageCount - 1) } }
        var used = Set<Int>()
        for (i, e) in pages.enumerated() {
            let page: PDFPage
            if e.file == first.file {
                guard own.indices.contains(e.page) else { throw FSError("\(Paths.name(e.file)) changed while it was open.") }
                page = used.insert(e.page).inserted ? own[e.page] : (own[e.page].copy() as! PDFPage)
            } else {
                guard let p = docs[e.file]?.page(at: e.page)?.copy() as? PDFPage else { throw FSError("\(Paths.name(e.file)) changed while it was open.") }
                page = p
            }
            if !simple { out.insert(page, at: i) }
            if let c = e.crop { page.setBounds(c, for: .cropBox) }
            if e.turn != 0 { page.rotation = PageSpace.clean(page.rotation + e.turn) }
            for m in e.marks {
                if m.kind == .highlight {
                    for r in m.rects {
                        let a = PDFAnnotation(bounds: r, forType: .highlight, withProperties: nil)
                        a.color = NSColor(srgbRed: 1, green: 0.88, blue: 0.3, alpha: 1)
                        // Other apps find the corners here, in this order: top left, top right, bottom left, bottom right.
                        a.quadrilateralPoints = [CGPoint(x: 0, y: r.height), CGPoint(x: r.width, y: r.height), .zero, CGPoint(x: r.width, y: 0)].map { NSValue(point: $0) }
                        page.addAnnotation(a)
                    }
                } else { page.addAnnotation(Drawn(m)) }
            }
        }
        try save(out, to: temp)
    }

    /// Text and signatures are saved as drawings, so they look the same in every app.
    private final class Drawn: PDFAnnotation {
        private let mark: PageMark
        init(_ m: PageMark) { mark = m; super.init(bounds: m.bounds, forType: .stamp, withProperties: nil); contents = m.text }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(with box: PDFDisplayBox, in c: CGContext) { mark.draw(c) }
    }
}

/// Text files, rich text and older Word files.
enum Words {
    static func plain(_ path: String) throws -> String {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { throw FSError.posix("Can't read \(Paths.name(path))", errno == 0 ? EIO : errno) }
        guard d.count < 30_000_000 else { throw FSError("\(Paths.name(path)) is too long to convert.") }
        if let s = String(data: d, encoding: .utf8) { return s }
        if d.prefix(4096).contains(0) && !(d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF])) { throw FSError("\(Paths.name(path)) isn't a text file.") }
        var s: NSString?
        guard NSString.stringEncoding(for: d, encodingOptions: nil, convertedString: &s, usedLossyConversion: nil) != 0, let s else { throw FSError("\(Paths.name(path)) isn't a text file.") }
        return s as String
    }
    static func rich(_ path: String) throws -> NSMutableAttributedString {
        do { return try NSMutableAttributedString(url: URL(fileURLWithPath: path), options: [:], documentAttributes: nil) } catch { throw FSError("\(Paths.name(path)) can't be read.") }
    }
    static func styled(_ text: String, ext: String, size: Double) -> NSAttributedString {
        let code = Kind.of(ext: ext) == .code || ext == "log"
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = code ? 1.1 : 1.25
        style.defaultTabInterval = 28
        style.tabStops = []
        let font = code ? NSFont(name: "Menlo", size: size * 0.82) ?? .monospacedSystemFont(ofSize: size * 0.82, weight: .regular) : NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)
        return NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.black])
    }

    /// Sets text on pages. It stays text: it can be selected and searched in the PDF.
    static func pdf(_ text: NSAttributedString, paper: CGSize, to temp: String) throws {
        let margin: CGFloat = 54, room = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
        let store = NSTextStorage(attributedString: text), lay = NSLayoutManager()
        // Pictures wider than the page shrink to fit.
        store.enumerateAttribute(.attachment, in: NSRange(location: 0, length: store.length)) { v, _, _ in
            guard let a = v as? NSTextAttachment else { return }
            let s = a.bounds.isEmpty ? a.image?.size ?? a.attachmentCell?.cellSize() ?? .zero : a.bounds.size
            let f = min(1, room.width / max(1, s.width), room.height * 0.95 / max(1, s.height))
            if f < 1 { a.bounds = CGRect(x: 0, y: 0, width: s.width * f, height: s.height * f) }
        }
        store.addLayoutManager(lay)
        var box = CGRect(origin: .zero, size: paper)
        guard let pdf = CGContext(URL(fileURLWithPath: temp) as CFURL, mediaBox: &box, nil) else { throw FSError("Can't save a PDF here.") }
        let total = lay.numberOfGlyphs
        var at = 0, pages = 0
        repeat {
            let c = NSTextContainer(size: room)
            c.lineFragmentPadding = 0
            lay.addTextContainer(c)
            lay.ensureLayout(for: c)
            let r = lay.glyphRange(for: c)
            if pages > 0 && r.length == 0 { break }
            autoreleasepool {
                pdf.beginPDFPage(nil)
                pdf.saveGState()
                pdf.translateBy(x: 0, y: paper.height)
                pdf.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
                lay.drawBackground(forGlyphRange: r, at: CGPoint(x: margin, y: margin))
                lay.drawGlyphs(forGlyphRange: r, at: CGPoint(x: margin, y: margin))
                NSGraphicsContext.restoreGraphicsState()
                pdf.restoreGState()
                pdf.endPDFPage()
            }
            pages += 1
            at = NSMaxRange(r)
        } while at < total && pages < 20_000
        pdf.closePDF()
    }

    static func word(_ s: NSAttributedString, to temp: String) throws {
        let d = try s.data(from: NSRange(location: 0, length: s.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        try d.write(to: URL(fileURLWithPath: temp))
    }
}
