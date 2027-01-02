import Foundation

/// What a file is, decided from its extension. Drives icons, filter chips and `kind:` search.
enum Kind: UInt8, CaseIterable {
    case folder, image, video, audio, pdf, document, sheet, slides, code, text, archive, app, font, disk, other

    var title: String {
        switch self {
        case .folder: return "Folder"
        case .image: return "Image"
        case .video: return "Video"
        case .audio: return "Audio"
        case .pdf: return "PDF"
        case .document: return "Document"
        case .sheet: return "Spreadsheet"
        case .slides: return "Presentation"
        case .code: return "Code"
        case .text: return "Text"
        case .archive: return "Archive"
        case .app: return "App"
        case .font: return "Font"
        case .disk: return "Disk image"
        case .other: return "File"
        }
    }

    var plural: String {
        switch self {
        case .video, .audio, .code, .text: return title
        case .other: return "Other Files"
        case .pdf: return "PDFs"
        case .disk: return "Disk Images"
        default: return title + "s"
        }
    }

    private static let table: [String: Kind] = {
        let groups: [(Kind, String)] = [
            (.image, "png jpg jpeg heic heif gif webp tiff tif bmp svg ico icns raw cr2 cr3 nef arw dng avif psd ai eps sketch fig"),
            (.video, "mp4 mov m4v mkv avi webm mpg mpeg wmv flv 3gp mts prproj aep"),
            (.audio, "mp3 m4a wav aac flac aiff aif ogg opus wma mid midi caf"),
            (.pdf, "pdf"),
            (.document, "doc docx pages rtf rtfd odt epub"),
            (.sheet, "xls xlsx numbers csv tsv ods"),
            (.slides, "ppt pptx key odp"),
            (.code, "swift m mm h c cc cpp hpp js mjs ts jsx tsx py rb go rs java kt php html htm css scss sass less json xml yml yaml toml sh zsh bash fish sql lua pl r dart vue svelte ipynb gradle plist lock cs ex exs zig"),
            (.text, "txt md markdown log rst tex ini cfg conf env srt vtt"),
            (.archive, "zip gz tgz tar bz2 xz 7z rar zst tbz txz xip"),
            (.app, "app"),
            (.font, "ttf otf ttc woff woff2"),
            (.disk, "dmg iso img sparsebundle sparseimage pkg"),
        ]
        var t: [String: Kind] = [:]
        for (kind, list) in groups { for ext in list.split(separator: " ") { t[String(ext)] = kind } }
        return t
    }()

    static func of(ext: String) -> Kind { table[ext] ?? .other }

    static let packageExts: Set<String> = [
        "app", "bundle", "framework", "rtfd", "pages", "numbers", "key", "sparsebundle", "photoslibrary", "musiclibrary",
        "xcodeproj", "xcworkspace", "playground", "plugin", "kext", "pkg", "mpkg", "prefpane", "qlgenerator", "saver",
        "workflow", "scptd", "download", "fcpbundle", "imovielibrary", "logicx", "band", "tvlibrary", "appex", "xcarchive", "sketch",
    ]
}

/// One row. Small on purpose: folders with 100,000 files keep one of these per file.
struct Entry {
    static let dir: UInt8 = 1, link: UInt8 = 2, hidden: UInt8 = 4, package: UInt8 = 8, cloudOnly: UInt8 = 16

    var name: String
    var parent: String
    var size: Int64
    var modified: Int64
    var created: Int64
    var inode: UInt64
    var bits: UInt8
    var kind: Kind
    /// When the file arrived in its folder.
    var added: Int64 = 0

    func time(_ k: SortKey) -> Int64 { k == .added ? (added > 0 ? added : created) : k == .created ? created : modified }
    var path: String { Paths.join(parent, name) }
    var url: URL { URL(fileURLWithPath: path, isDirectory: bits & Entry.dir != 0) }
    /// A folder the user can walk into. Packages such as apps count as files.
    var isFolder: Bool { bits & (Entry.dir | Entry.package) == Entry.dir }
    var isDirectory: Bool { bits & Entry.dir != 0 }
    var isLink: Bool { bits & Entry.link != 0 }
    var isHidden: Bool { bits & Entry.hidden != 0 }
    var isCloudOnly: Bool { bits & Entry.cloudOnly != 0 }
    var ext: String { Paths.ext(name) }
}

enum Paths {
    static func join(_ a: String, _ b: String) -> String { a.hasSuffix("/") ? a + b : a + "/" + b }

    static func parent(_ p: String) -> String {
        guard p != "/", let i = p.lastIndex(of: "/") else { return "/" }
        return i == p.startIndex ? "/" : String(p[..<i])
    }

    static func name(_ p: String) -> String {
        guard p != "/", let i = p.lastIndex(of: "/") else { return p }
        return String(p[p.index(after: i)...])
    }

    /// Lowercased extension without the dot. Dotfiles such as `.zshrc` have none.
    static func ext(_ name: String) -> String {
        var n = name
        return n.withUTF8 { ext(bytes: $0) }
    }

    /// Works on the raw bytes, because this runs once for every file in a folder.
    static func ext(bytes b: UnsafeBufferPointer<UInt8>) -> String {
        var i = b.count - 1
        while i > 0 && b[i] != 46 { i -= 1 }
        guard i > 0 else { return "" }
        let length = b.count - i - 1
        guard length > 0, length <= 14 else { return "" }
        var ascii = true
        for k in (i + 1)..<b.count {
            if b[k] == 32 { return "" }
            if b[k] >= 128 { ascii = false }
        }
        if !ascii { return String(decoding: UnsafeBufferPointer(rebasing: b[(i + 1)...]), as: UTF8.self).lowercased() }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 14) { t in
            for k in 0..<length { let c = b[i + 1 + k]; t[k] = c &- 65 < 26 ? c | 32 : c }
            return String(decoding: UnsafeBufferPointer(rebasing: t[0..<length]), as: UTF8.self)
        }
    }

    /// "photo.final.png" becomes ("photo.final", ".png"). Folders keep dots in the stem.
    static func split(_ name: String, isDir: Bool) -> (stem: String, ext: String) {
        if isDir && !Kind.packageExts.contains(ext(name)) { return (name, "") }
        guard !ext(name).isEmpty, let i = name.lastIndex(of: ".") else { return (name, "") }
        for double in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"] where name.lowercased().hasSuffix(double) && name.count > double.count {
            let cut = name.index(name.endIndex, offsetBy: -double.count)
            return (String(name[..<cut]), String(name[cut...]))
        }
        return (String(name[..<i]), String(name[i...]))
    }

    static func isInside(_ child: String, _ folder: String) -> Bool {
        child == folder || child.hasPrefix(folder == "/" ? "/" : folder + "/")
    }

    static func exists(_ p: String) -> Bool {
        var s = stat()
        return lstat(p, &s) == 0
    }

    static func isDirectory(_ p: String) -> Bool {
        var s = stat()
        return stat(p, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
    }

    static func device(_ p: String) -> dev_t? {
        var s = stat()
        return stat(p, &s) == 0 ? s.st_dev : nil
    }

    static func real(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }

    /// First free name in the style "name 2.ext".
    static func freeName(_ name: String, in dir: String, isDir: Bool, copyStyle: Bool = false) -> String {
        if !copyStyle && !exists(join(dir, name)) { return name }
        var (stem, ext) = split(name, isDir: isDir)
        var n = 2
        if copyStyle {
            if let r = stem.range(of: #" copy( \d+)?$"#, options: .regularExpression) { stem = String(stem[..<r.lowerBound]) }
            stem += " copy"
            let first = stem + ext
            if !exists(join(dir, first)) { return first }
        } else if let r = stem.range(of: #" \d{1,4}$"#, options: .regularExpression), let v = Int(stem[r].dropFirst()) {
            stem = String(stem[..<r.lowerBound]); n = v + 1
        }
        while exists(join(dir, "\(stem) \(n)\(ext)")) { n += 1 }
        return "\(stem) \(n)\(ext)"
    }
}

struct FSError: LocalizedError {
    var message: String
    var code: Int32
    init(_ message: String, _ code: Int32 = 0) { self.message = message; self.code = code }
    var errorDescription: String? { message }
    var isPermission: Bool { code == EACCES || code == EPERM }

    static func posix(_ what: String, _ code: Int32 = errno) -> FSError {
        let why: String
        switch code {
        case EACCES, EPERM: why = "you don't have permission"
        case ENOSPC: why = "the disk is full"
        case ENOENT: why = "it no longer exists"
        case EROFS: why = "the disk is read-only"
        case EEXIST: why = "that name is already taken"
        case ENAMETOOLONG: why = "the name is too long"
        default: why = String(cString: strerror(code)).lowercased()
        }
        return FSError("\(what): \(why).", code)
    }
}
