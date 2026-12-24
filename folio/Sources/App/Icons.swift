import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Folio draws its own folder and document icons. One bitmap is shared by every file that looks the same.
@MainActor enum Art {
    private static var cache: [String: CGImage] = [:]
    static func clear() { cache.removeAll() }

    static func kindColor(_ k: Kind) -> NSColor {
        func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        switch k {
        case .folder: return T.accent
        case .image: return c(46, 170, 140)
        case .video: return c(126, 99, 226)
        case .audio: return c(232, 86, 132)
        case .pdf: return c(226, 72, 66)
        case .document: return c(58, 122, 226)
        case .sheet: return c(38, 160, 92)
        case .slides: return c(236, 138, 44)
        case .code: return c(74, 98, 138)
        case .text: return c(134, 140, 150)
        case .archive: return c(178, 134, 72)
        case .app: return c(80, 150, 240)
        case .font: return c(96, 96, 108)
        case .disk, .other: return c(142, 146, 154)
        }
    }

    static func kindSymbol(_ k: Kind) -> String {
        switch k {
        case .folder: return "folder.fill"
        case .image: return "photo.fill"
        case .video: return "play.fill"
        case .audio: return "music.note"
        case .pdf: return "doc.richtext.fill"
        case .document: return "text.alignleft"
        case .sheet: return "tablecells.fill"
        case .slides: return "rectangle.on.rectangle.angled.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .text: return "text.alignleft"
        case .archive: return "shippingbox.fill"
        case .app: return "app.fill"
        case .font: return "textformat"
        case .disk: return "externaldrive.fill"
        case .other: return "doc.fill"
        }
    }

    /// Glyph pressed into well-known folders.
    static func folderSymbol(_ path: String) -> String? {
        let home = NSHomeDirectory()
        switch path {
        case home: return "house.fill"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc.fill"
        case home + "/Downloads": return "arrow.down"
        case home + "/Pictures": return "photo.fill"
        case home + "/Movies": return "film.fill"
        case home + "/Music": return "music.note"
        case home + "/Library", "/Library": return "building.columns.fill"
        case home + "/Public", "/Users": return "person.2.fill"
        case home + "/Developer": return "hammer.fill"
        case "/Applications", home + "/Applications": return "square.grid.2x2.fill"
        case "/System": return "gearshape.fill"
        default: return nil
        }
    }

    static func icon(for e: Entry, size: CGFloat, scale: CGFloat) -> CGImage? {
        if e.isFolder { return folder(size, scale, symbol: folderSymbol(e.path)) }
        return page(e.kind, e.ext, size, scale)
    }

    private static func canvas(_ size: CGFloat, _ scale: CGFloat, _ key: String, _ draw: (CGContext, CGFloat) -> Void) -> CGImage? {
        let k = "\(key)|\(size)|\(scale)|\(T.dark)"
        if let c = cache[k] { return c }
        let px = Int(size * scale)
        guard px > 0, let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Everything is drawn on a 100-point board with the origin at the bottom left.
        ctx.scaleBy(x: CGFloat(px) / 100, y: CGFloat(px) / 100)
        ctx.interpolationQuality = .high
        draw(ctx, size)
        let img = ctx.makeImage()
        if cache.count > 160 { cache.removeAll() }
        cache[k] = img
        return img
    }

    private static func gradient(_ ctx: CGContext, _ path: CGPath, _ top: NSColor, _ bottom: NSColor) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let b = path.boundingBox
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [])
        ctx.restoreGState()
    }

    private static func symbol(_ ctx: CGContext, _ name: String, _ color: CGColor, center: CGPoint, height: CGFloat, maxWidth: CGFloat = 60) {
        guard let img = Sym.image(name, 40, .semibold, color, scale: 2) else { return }
        var h = height, w = height * CGFloat(img.width) / CGFloat(img.height)
        if w > maxWidth { h *= maxWidth / w; w = maxWidth }
        ctx.draw(img, in: CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
    }

    static func folder(_ size: CGFloat, _ scale: CGFloat, symbol sym: String? = nil) -> CGImage? {
        let accent = T.accent
        return canvas(size, scale, "folder|\(sym ?? "")|\(accent.redComponent)\(accent.greenComponent)\(accent.blueComponent)") { ctx, size in
            func mix(_ f: CGFloat, _ c: NSColor) -> NSColor { accent.blended(withFraction: f, of: c) ?? accent }
            let small = size < 28
            // Back panel with its tab.
            let back = CGMutablePath()
            let r: CGFloat = small ? 9 : 8
            let l: CGFloat = 5, rt: CGFloat = 95, top: CGFloat = 85, tab: CGFloat = 38, step: CGFloat = 76, bot: CGFloat = 14
            back.move(to: CGPoint(x: l, y: bot + r))
            back.addLine(to: CGPoint(x: l, y: top - r))
            back.addQuadCurve(to: CGPoint(x: l + r, y: top), control: CGPoint(x: l, y: top))
            back.addLine(to: CGPoint(x: tab - 4, y: top))
            back.addCurve(to: CGPoint(x: tab + 10, y: step), control1: CGPoint(x: tab + 3, y: top), control2: CGPoint(x: tab + 3, y: step))
            back.addLine(to: CGPoint(x: rt - r, y: step))
            back.addQuadCurve(to: CGPoint(x: rt, y: step - r), control: CGPoint(x: rt, y: step))
            back.addLine(to: CGPoint(x: rt, y: bot + r))
            back.addQuadCurve(to: CGPoint(x: rt - r, y: bot), control: CGPoint(x: rt, y: bot))
            back.addLine(to: CGPoint(x: l + r, y: bot))
            back.addQuadCurve(to: CGPoint(x: l, y: bot + r), control: CGPoint(x: l, y: bot))
            back.closeSubpath()
            if !small {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -size * scale / 90), blur: size * scale / 22, color: CGColor(gray: 0, alpha: 0.2))
                ctx.addPath(back)
                ctx.setFillColor(mix(0.1, .black).cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }
            gradient(ctx, back, mix(0.08, .black), mix(0.2, .black))
            if !small {
                // A sheet of paper just showing above the front panel.
                let paper = CGPath(roundedRect: CGRect(x: 12, y: 40, width: 76, height: 32), cornerWidth: 4, cornerHeight: 4, transform: nil)
                gradient(ctx, paper, NSColor(white: 1, alpha: 0.95), NSColor(white: 0.86, alpha: 0.95))
            }
            let front = CGPath(roundedRect: CGRect(x: l, y: bot, width: rt - l, height: small ? 53 : 52), cornerWidth: r, cornerHeight: r, transform: nil)
            gradient(ctx, front, mix(0.4, .white), mix(0.12, .white))
            if !small {
                // Light catching the top edge.
                ctx.saveGState()
                ctx.addPath(front)
                ctx.clip()
                ctx.addPath(CGPath(roundedRect: CGRect(x: l + 0.7, y: bot - 8, width: rt - l - 1.4, height: 59.2), cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.42))
                ctx.setLineWidth(1.4)
                ctx.strokePath()
                ctx.restoreGState()
            }
            if let sym, !small { symbol(ctx, sym, mix(0.28, .black).withAlphaComponent(0.5).cgColor, center: CGPoint(x: 50, y: 40), height: 22) }
        }
    }

    static func page(_ kind: Kind, _ ext: String, _ size: CGFloat, _ scale: CGFloat) -> CGImage? {
        let small = size < 28
        return canvas(size, scale, "page|\(kind.rawValue)|\(small ? "" : ext)") { ctx, size in
            let color = kindColor(kind)
            if small {
                // At row size a page is only noise, so use a tinted tile with a glyph.
                let tile = CGPath(roundedRect: CGRect(x: 7, y: 7, width: 86, height: 86), cornerWidth: 25, cornerHeight: 25, transform: nil)
                ctx.addPath(tile)
                ctx.setFillColor(color.withAlphaComponent(T.dark ? 0.26 : 0.15).cgColor)
                ctx.fillPath()
                let ink = T.dark ? color.blended(withFraction: 0.35, of: .white) ?? color : color
                symbol(ctx, kindSymbol(kind), ink.cgColor, center: CGPoint(x: 50, y: 50), height: 56, maxWidth: 62)
                return
            }
            let l: CGFloat = 17, rt: CGFloat = 83, b: CGFloat = 7, t: CGFloat = 94, r: CGFloat = 8, fold: CGFloat = 20
            let p = CGMutablePath()
            p.move(to: CGPoint(x: l, y: b + r))
            p.addLine(to: CGPoint(x: l, y: t - r))
            p.addQuadCurve(to: CGPoint(x: l + r, y: t), control: CGPoint(x: l, y: t))
            p.addLine(to: CGPoint(x: rt - fold, y: t))
            p.addLine(to: CGPoint(x: rt, y: t - fold))
            p.addLine(to: CGPoint(x: rt, y: b + r))
            p.addQuadCurve(to: CGPoint(x: rt - r, y: b), control: CGPoint(x: rt, y: b))
            p.addLine(to: CGPoint(x: l + r, y: b))
            p.addQuadCurve(to: CGPoint(x: l, y: b + r), control: CGPoint(x: l, y: b))
            p.closeSubpath()
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -size * scale / 90), blur: size * scale / 18, color: CGColor(gray: 0, alpha: 0.26))
            ctx.addPath(p)
            ctx.setFillColor(.white)
            ctx.fillPath()
            ctx.restoreGState()
            gradient(ctx, p, .white, NSColor(white: T.dark ? 0.88 : 0.955, alpha: 1))
            // Folded corner.
            let f = CGMutablePath()
            f.move(to: CGPoint(x: rt - fold, y: t))
            f.addLine(to: CGPoint(x: rt - fold, y: t - fold + 5))
            f.addQuadCurve(to: CGPoint(x: rt - fold + 5, y: t - fold), control: CGPoint(x: rt - fold, y: t - fold))
            f.addLine(to: CGPoint(x: rt, y: t - fold))
            f.closeSubpath()
            gradient(ctx, f, NSColor(white: 0.93, alpha: 1), NSColor(white: 0.82, alpha: 1))
            symbol(ctx, kindSymbol(kind), color.withAlphaComponent(0.85).cgColor, center: CGPoint(x: 50, y: 53), height: 24, maxWidth: 36)
            if !ext.isEmpty, ext.count <= 6,
               let label = Txt.image(ext.uppercased(), .systemFont(ofSize: 11, weight: .bold), color.cgColor, width: 90, scale: 3) {
                let w = min(50, label.size.width), h = label.size.height * w / label.size.width
                ctx.draw(label.image, in: CGRect(x: 50 - w / 2, y: 22 - h / 2, width: w, height: h))
            }
        }
    }
}

/// Previews and app icons, kept in a small cache that drops the least recently used first.
@MainActor final class Thumbs {
    static let shared = Thumbs()
    private var store: [String: (image: CGImage, tick: Int)] = [:]
    private var bytes = 0, tick = 0
    private let limit = 10 << 20
    private var failed: Set<String> = []

    static func wants(_ e: Entry) -> Bool {
        if e.isCloudOnly || e.size == 0 { return false }
        switch e.kind {
        case .image, .video, .pdf, .app: return true
        case .document, .sheet, .slides: return e.size > 0
        default: return e.bits & Entry.package != 0
        }
    }

    private func key(_ e: Entry, _ px: Int) -> String { "\(px)|\(e.modified)|\(e.path)" }

    func cached(_ e: Entry, size: CGFloat, scale: CGFloat) -> CGImage? {
        let k = key(e, Int(size * scale))
        guard let hit = store[k] else { return nil }
        tick += 1
        store[k]!.tick = tick
        return hit.image
    }

    /// Returns a request that can be cancelled when the row scrolls away.
    func load(_ e: Entry, size: CGFloat, scale: CGFloat, _ done: @escaping (CGImage) -> Void) -> QLThumbnailGenerator.Request? {
        let k = key(e, Int(size * scale))
        if failed.contains(k) { return nil }
        if e.kind == .app || e.bits & Entry.package != 0 {
            let path = e.path
            DispatchQueue.main.async { [weak self] in
                guard let img = Thumbs.appIcon(path, px: Int(size * scale)) else { return }
                self?.insert(k, img)
                done(img)
            }
            return nil
        }
        let request = QLThumbnailGenerator.Request(fileAt: e.url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, error in
            let img = rep?.cgImage
            let gone = (error as? QLThumbnailError)?.code == .requestCancelled
            DispatchQueue.main.async {
                guard let img else { if !gone { self?.fail(k) }; return }
                self?.insert(k, img)
                done(img)
            }
        }
        return request
    }

    static func appIcon(_ path: String, px: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSWorkspace.shared.icon(forFile: path).draw(in: CGRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private func insert(_ k: String, _ img: CGImage) {
        guard store[k] == nil else { return }
        tick += 1
        store[k] = (img, tick)
        bytes += img.bytesPerRow * img.height
        guard bytes > limit else { return }
        for (key, v) in store.sorted(by: { $0.value.tick < $1.value.tick }) {
            if bytes <= limit * 3 / 4 { break }
            bytes -= v.image.bytesPerRow * v.image.height
            store[key] = nil
        }
    }

    private func fail(_ k: String) { if failed.count > 1000 { failed.removeAll() }; failed.insert(k) }

    func trim() { store.removeAll(); failed.removeAll(); bytes = 0 }
}

/// Finder tags, read straight from the file's attribute.
enum Tags {
    static let names = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]
    static func color(_ index: Int) -> CGColor {
        let c: [(CGFloat, CGFloat, CGFloat)] = [(255, 95, 87), (255, 159, 64), (247, 206, 70), (87, 200, 100), (74, 144, 250), (176, 110, 232), (150, 152, 158)]
        let v = c[max(0, min(6, index))]
        return CGColor(srgbRed: v.0 / 255, green: v.1 / 255, blue: v.2 / 255, alpha: 1)
    }
    private static let attr = "com.apple.metadata:_kMDItemUserTags"

    static func read(_ path: String) -> [String] {
        let n = getxattr(path, attr, nil, 0, 0, XATTR_NOFOLLOW)
        guard n > 0 else { return [] }
        var data = Data(count: n)
        let got = data.withUnsafeMutableBytes { getxattr(path, attr, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return list.map { String($0.split(separator: "\n").first ?? "") }
    }
    /// Positions in `names`, for the colored dots.
    static func dots(_ path: String) -> [Int] { read(path).compactMap { names.firstIndex(of: $0) } }

    static func toggle(_ tag: String, _ paths: [String]) {
        let all = paths.map { ($0, read($0)) }
        let remove = all.allSatisfy { $0.1.contains(tag) }
        for (p, tags) in all {
            let next = remove ? tags.filter { $0 != tag } : tags.contains(tag) ? tags : tags + [tag]
            try? (URL(fileURLWithPath: p) as NSURL).setResourceValue(next, forKey: .tagNamesKey)
        }
    }
}
