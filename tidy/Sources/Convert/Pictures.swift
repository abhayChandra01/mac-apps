import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Picture work. Every call writes a new file and leaves the original alone.
enum Pictures {
    static func isVector(_ path: String) -> Bool { Paths.ext(path) == "svg" }

    /// The picture upright and with the edit applied.
    static func load(_ path: String, _ edit: PictureEdit) throws -> (image: CGImage, info: [CFString: Any]) {
        let bad = FSError("\(Paths.name(path)) can't be read as a picture.")
        var img: CGImage, props: [CFString: Any] = [:]
        if isVector(path) { img = try rasterize(path) } else {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), CGImageSourceGetCount(src) > 0,
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { throw bad }
            props = p
            let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
            let scaled = edit.crop == nil ? edit.size : 1
            let side = max(1, Int((Double(max(w, h)) * scaled).rounded()))
            // The thumbnail call also applies the camera's rotation, so results are never sideways.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
            guard w > 0, h > 0, let i = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { throw bad }
            img = i
        }
        let turn = ((edit.turn % 4) + 4) % 4
        if turn != 0 {
            let w = CGFloat(img.width), h = CGFloat(img.height), flat = turn % 2 == 0
            guard let c = canvas(flat ? img.width : img.height, flat ? img.height : img.width, like: img) else { throw FSError("\(Paths.name(path)) is too large to rotate.") }
            c.concatenate(PageSpace.shown(CGRect(x: 0, y: 0, width: w, height: h), turn * 90))
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let r = c.makeImage() else { throw FSError("\(Paths.name(path)) couldn't be rotated.") }
            img = r
        }
        if let k = edit.crop {
            let w = CGFloat(img.width), h = CGFloat(img.height)
            let r = CGRect(x: (k.minX * w).rounded(), y: (k.minY * h).rounded(), width: max(1, (k.width * w).rounded()), height: max(1, (k.height * h).rounded()))
            guard let cut = img.cropping(to: r) else { throw FSError("\(Paths.name(path)) couldn't be cropped.") }
            img = cut
        }
        if edit.size < 1 && (edit.crop != nil || isVector(path)) {
            let w = max(1, Int((Double(img.width) * edit.size).rounded())), h = max(1, Int((Double(img.height) * edit.size).rounded()))
            guard let c = canvas(w, h, like: img) else { throw FSError("\(Paths.name(path)) couldn't be resized.") }
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let r = c.makeImage() else { throw FSError("\(Paths.name(path)) couldn't be resized.") }
            img = r
        }
        return (img, props)
    }

    static func hasAlpha(_ i: CGImage) -> Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(i.alphaInfo) }
    private static func canvas(_ w: Int, _ h: Int, like i: CGImage, opaque: Bool = false) -> CGContext? {
        let info = (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        // Keeps wide color where it can.
        if let s = i.colorSpace, s.model == .rgb, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: s, bitmapInfo: info) { return c }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
    }
    /// JPEG has no transparency, so clear parts become white instead of black.
    private static func onWhite(_ i: CGImage) -> CGImage {
        guard hasAlpha(i), let c = canvas(i.width, i.height, like: i, opaque: true) else { return i }
        let r = CGRect(x: 0, y: 0, width: i.width, height: i.height)
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r)
        c.draw(i, in: r)
        return c.makeImage() ?? i
    }
    private static func rasterize(_ path: String) throws -> CGImage {
        guard let n = NSImage(contentsOfFile: path), n.size.width > 0, n.size.height > 0 else { throw FSError("\(Paths.name(path)) can't be read as a picture.") }
        let f = min(8000, max(1024, max(n.size.width, n.size.height) * 2)) / max(n.size.width, n.size.height)
        let w = max(1, Int(n.size.width * f)), h = max(1, Int(n.size.height * f))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw FSError("\(Paths.name(path)) is too large.") }
        draw(n, in: c, CGRect(x: 0, y: 0, width: w, height: h))
        guard let i = c.makeImage() else { throw FSError("\(Paths.name(path)) can't be drawn.") }
        return i
    }
    private static func draw(_ n: NSImage, in c: CGContext, _ r: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        n.draw(in: r)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func write(_ image: CGImage, _ info: [CFString: Any], _ target: Target, quality: Double, to temp: String) throws {
        let type: UTType = target == .png ? .png : target == .heic ? .heic : .jpeg
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: temp) as CFURL, type.identifier as CFString, 1, nil) else { throw FSError("Can't save a picture here.") }
        // Date taken, camera and place carry over. The size and rotation are new.
        var keep: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1]
        if var exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil; exif[kCGImagePropertyExifPixelYDimension] = nil
            keep[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { tiff[kCGImagePropertyTIFFOrientation] = 1; keep[kCGImagePropertyTIFFDictionary] = tiff }
        for k in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] { if let v = info[k] { keep[k] = v } }
        CGImageDestinationAddImage(d, target == .png ? image : onWhite(image), keep as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw FSError("This picture can't be saved as \(target.title).") }
    }

    /// Adds a page that fits the picture. Photos go in as JPEG, so the PDF is about as large as the photo.
    static func page(_ path: String, _ edit: PictureEdit?, in pdf: CGContext) throws {
        func page(_ w: CGFloat, _ h: CGFloat, _ body: (CGRect) -> Void) {
            let f = 842 / max(w, h)
            var box = CGRect(x: 0, y: 0, width: w * f, height: h * f)
            pdf.beginPage(mediaBox: &box)
            body(box)
            pdf.endPage()
        }
        if edit == nil {
            if isVector(path), let n = NSImage(contentsOfFile: path), n.size.width > 0, n.size.height > 0 {
                page(n.size.width, n.size.height) { draw(n, in: pdf, $0) }
                return
            }
            if ["jpg", "jpeg"].contains(Paths.ext(path)), let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let s = CGImageSourceCreateWithData(data as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
               (p[kCGImagePropertyOrientation] as? Int ?? 1) == 1, let made = CGDataProvider(data: data as CFData),
               let img = CGImage(jpegDataProviderSource: made, decode: nil, shouldInterpolate: true, intent: .defaultIntent), img.colorSpace?.model != .cmyk {
                page(CGFloat(img.width), CGFloat(img.height)) { pdf.draw(img, in: $0) }
                return
            }
        }
        var (img, _) = try load(path, edit ?? PictureEdit())
        if !hasAlpha(img) && Paths.ext(path) != "png" {
            let data = NSMutableData()
            if let d = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: max(0.5, edit?.quality ?? 0.92)] as CFDictionary)
                if CGImageDestinationFinalize(d), let made = CGDataProvider(data: data), let j = CGImage(jpegDataProviderSource: made, decode: nil, shouldInterpolate: true, intent: .defaultIntent) { img = j }
            }
        }
        page(CGFloat(img.width), CGFloat(img.height)) { pdf.draw(img, in: $0) }
    }
}
