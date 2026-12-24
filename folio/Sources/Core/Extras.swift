import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Finds files with identical contents. Sizes are compared first, then a short sample, and only
/// likely matches are read in full.
enum Duplicates {
    static func find(in root: String, cancelled: () -> Bool = { false }) -> [[Entry]] {
        var bySize: [Int64: [Entry]] = [:], seen = Set<UInt64>()
        var stack = [root]
        while let dir = stack.popLast() {
            if cancelled() { return [] }
            try? Scan.each(dir) { raw in
                let e = Scan.entry(raw, parent: dir)
                if e.isHidden || e.isLink || e.isCloudOnly { return true }
                if e.isFolder { stack.append(e.path) } else if !e.isDirectory && e.size > 0 && seen.insert(e.inode).inserted {
                    // Hard links share an inode, so removing one frees nothing.
                    bySize[e.size, default: []].append(e)
                }
                return true
            }
        }
        var groups: [[Entry]] = []
        for (size, list) in bySize where list.count > 1 {
            if cancelled() { return [] }
            let sampled = Dictionary(grouping: list) { digest($0.path, limit: 64 * 1024) }
            for (key, some) in sampled where key != nil && some.count > 1 {
                if size <= 64 * 1024 { groups.append(some); continue }
                for (k, same) in Dictionary(grouping: some, by: { cancelled() ? nil : digest($0.path, limit: nil) }) where k != nil && same.count > 1 { groups.append(same) }
            }
        }
        // Biggest savings first. The oldest file leads each group, as the likely original.
        func looksCopied(_ e: Entry) -> Int { Paths.split(e.name, isDir: false).stem.range(of: #"( copy( \d+)?| \(\d+\)| \d)$"#, options: .regularExpression) == nil ? 0 : 1 }
        return groups.map { $0.sorted { ($0.created, looksCopied($0), $0.path) < ($1.created, looksCopied($1), $1.path) } }
            .sorted { $0[0].size * Int64($0.count - 1) > $1[0].size * Int64($1.count - 1) }
    }

    private static func digest(_ path: String, limit: Int?) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        if let limit {
            guard let d = try? h.read(upToCount: limit) else { return nil }
            sha.update(data: d)
        } else {
            while true {
                var done = false, failed = false
                autoreleasepool {
                    do { if let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sha.update(data: d) } else { done = true } } catch { failed = true }
                }
                if failed { return nil }
                if done { break }
            }
        }
        return Data(sha.finalize())
    }
}

/// Small picture jobs that otherwise need Preview. Every one writes a new file and leaves the original alone.
enum Pictures {
    enum Job { case jpeg, png, half, rotate }

    static func run(_ job: Job, _ path: String) throws -> String {
        let name = Paths.name(path), dir = Paths.parent(path)
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { throw FSError("\(name) can't be read as a picture.") }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let side = job == .half ? max(1, max(w, h) / 2) : max(w, h)
        // The thumbnail call also applies the camera's rotation, so results are never sideways.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard side > 0, var img = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { throw FSError("\(name) can't be read as a picture.") }
        let stem = Paths.split(name, isDir: false).stem
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo)
        var type = UTType.jpeg, out = stem + ".jpg"
        switch job {
        case .jpeg: break
        case .png: type = .png; out = stem + ".png"
        case .half, .rotate:
            if hasAlpha { type = .png }
            out = stem + (job == .half ? " small" : " rotated") + (hasAlpha ? ".png" : ".jpg")
        }
        if job == .rotate {
            guard let c = CGContext(data: nil, width: img.height, height: img.width, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FSError("\(name) is too large to rotate.") }
            c.translateBy(x: 0, y: CGFloat(img.width))
            c.rotate(by: -.pi / 2)
            c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            guard let r = c.makeImage() else { throw FSError("\(name) couldn't be rotated.") }
            img = r
        }
        let target = Paths.join(dir, Paths.freeName(out, in: dir, isDir: false))
        let temp = Paths.join(dir, FileJob.tempPrefix + UUID().uuidString)
        defer { unlink(temp) }
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: temp) as CFURL, type.identifier as CFString, 1, nil) else { throw FSError("Can't save a picture here.") }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw FSError("Can't save a picture here.") }
        try FileJob.rename(temp, target)
        return target
    }

    /// One page per picture, or every page of each PDF, in the order given.
    static func combine(_ paths: [String]) throws -> String {
        guard let first = paths.first else { throw FSError("Nothing is selected.") }
        let dir = Paths.parent(first), temp = Paths.join(dir, FileJob.tempPrefix + UUID().uuidString)
        defer { unlink(temp) }
        guard let pdf = CGContext(URL(fileURLWithPath: temp) as CFURL, mediaBox: nil, nil) else { throw FSError("Can't save a PDF here.") }
        var pages = 0
        func page(_ size: CGRect, _ draw: () -> Void) {
            var box = size
            pdf.beginPage(mediaBox: &box)
            draw()
            pdf.endPage()
            pages += 1
        }
        for p in paths {
            let url = URL(fileURLWithPath: p) as CFURL
            if Paths.ext(p) == "pdf" {
                guard let doc = CGPDFDocument(url), doc.numberOfPages > 0 else { throw FSError("\(Paths.name(p)) can't be read as a PDF.") }
                for n in 1...doc.numberOfPages {
                    guard let pg = doc.page(at: n) else { continue }
                    let turned = pg.rotationAngle % 180 != 0, m = pg.getBoxRect(.cropBox)
                    let r = CGRect(x: 0, y: 0, width: turned ? m.height : m.width, height: turned ? m.width : m.height)
                    page(r) { pdf.concatenate(pg.getDrawingTransform(.cropBox, rect: r, rotate: 0, preserveAspectRatio: true)); pdf.drawPDFPage(pg) }
                }
            } else {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3000]
                guard let s = CGImageSourceCreateWithURL(url, nil), let img = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else { throw FSError("\(Paths.name(p)) can't be read as a picture.") }
                let f = 842 / CGFloat(max(img.width, img.height)), r = CGRect(x: 0, y: 0, width: CGFloat(img.width) * f, height: CGFloat(img.height) * f)
                page(r) { pdf.draw(img, in: r) }
            }
        }
        pdf.closePDF()
        guard pages > 0 else { throw FSError("There was nothing to combine.") }
        let target = Paths.join(dir, Paths.freeName("Combined.pdf", in: dir, isDir: false))
        try FileJob.rename(temp, target)
        return target
    }
}
