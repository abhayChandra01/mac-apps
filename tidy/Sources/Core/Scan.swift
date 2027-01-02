import Foundation

/// Reads folders with `getattrlistbulk`, which returns names, sizes and dates for many files per
/// system call. That is the main reason big folders open quickly.
enum Scan {
    // Declared here because the C macros import with mixed signedness.
    private static let cName: UInt32 = 0x1, cType: UInt32 = 0x8, cCreated: UInt32 = 0x200, cModified: UInt32 = 0x400
    private static let cFlags: UInt32 = 0x40000, cFileID: UInt32 = 0x0200_0000, cAdded: UInt32 = 0x1000_0000, cError: UInt32 = 0x2000_0000, cReturned: UInt32 = 0x8000_0000
    private static let fLength: UInt32 = 0x200
    private static let bufferSize = 128 * 1024

    struct Raw {
        var name: UnsafePointer<CChar>
        var type: UInt32
        var created: Int64
        var modified: Int64
        var flags: UInt32
        var inode: UInt64
        var size: Int64
        var added: Int64 = 0
    }

    /// Calls `body` for each child. Return false from `body` to stop early.
    static func each(_ path: String, _ body: (Raw) -> Bool) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FSError.posix("Can't open \(Paths.name(path))") }
        defer { close(fd) }

        var want = attrlist()
        want.bitmapcount = 5
        want.commonattr = cReturned | cName | cType | cCreated | cModified | cFlags | cFileID | cAdded | cError
        want.fileattr = fLength
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        while true {
            let count = getattrlistbulk(fd, &want, buffer, bufferSize, 0)
            if count == 0 { return }
            if count < 0 {
                if errno == EINTR { continue }
                throw FSError.posix("Can't read \(Paths.name(path))")
            }
            var item = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(item.loadUnaligned(as: UInt32.self))
                var p = item + 4
                let common = p.loadUnaligned(as: UInt32.self)
                let file = p.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
                p += 20
                var failed = false
                if common & cError != 0 { failed = p.loadUnaligned(as: UInt32.self) != 0; p += 4 }
                var name: UnsafePointer<CChar>?
                if common & cName != 0 {
                    let offset = Int(p.loadUnaligned(as: Int32.self))
                    name = (p + offset).assumingMemoryBound(to: CChar.self)
                    p += 8
                }
                var raw = Raw(name: name ?? UnsafePointer(bitPattern: 1)!, type: 0, created: 0, modified: 0, flags: 0, inode: 0, size: 0)
                if common & cType != 0 { raw.type = p.loadUnaligned(as: UInt32.self); p += 4 }
                if common & cCreated != 0 { raw.created = p.loadUnaligned(as: Int64.self); p += 16 }
                if common & cModified != 0 { raw.modified = p.loadUnaligned(as: Int64.self); p += 16 }
                if common & cFlags != 0 { raw.flags = p.loadUnaligned(as: UInt32.self); p += 4 }
                if common & cFileID != 0 { raw.inode = p.loadUnaligned(as: UInt64.self); p += 8 }
                // Not every disk format keeps this date. Those files fall back to the day they were made.
                if common & cAdded != 0 { raw.added = p.loadUnaligned(as: Int64.self); p += 16 }
                if file & fLength != 0 { raw.size = p.loadUnaligned(as: Int64.self) }
                if name != nil && !failed && !body(raw) { return }
                item += length
            }
        }
    }

    static func entry(_ raw: Raw, parent: String) -> Entry {
        let utf8 = UnsafeBufferPointer(start: UnsafeRawPointer(raw.name).assumingMemoryBound(to: UInt8.self), count: strlen(raw.name))
        let name = String(decoding: utf8, as: UTF8.self)
        var bits: UInt8 = 0
        if raw.type == 2 { bits |= Entry.dir }
        if raw.type == 5 {
            bits |= Entry.link
            if Paths.isDirectory(Paths.join(parent, name)) { bits |= Entry.dir }
        }
        if raw.name.pointee == 46 || raw.flags & 0x8000 != 0 { bits |= Entry.hidden }
        if raw.flags & 0x4000_0000 != 0 { bits |= Entry.cloudOnly }
        let ext = Paths.ext(bytes: utf8)
        if bits & Entry.dir != 0 && Kind.packageExts.contains(ext) { bits |= Entry.package }
        let isFolder = bits & (Entry.dir | Entry.package) == Entry.dir
        return Entry(name: name, parent: parent, size: bits & Entry.dir != 0 ? -1 : raw.size, modified: raw.modified,
                     created: raw.created, inode: raw.inode, bits: bits, kind: isFolder ? .folder : Kind.of(ext: ext), added: raw.added)
    }

    static func list(_ path: String, hidden: Bool) throws -> [Entry] {
        var out: [Entry] = []
        try each(path) { raw in
            let e = entry(raw, parent: path)
            if hidden || !e.isHidden { out.append(e) }
            return true
        }
        return out
    }

    /// One entry for a path, or nil when it is gone.
    static func stat(_ path: String) -> Entry? {
        var s = Darwin.stat()
        guard lstat(path, &s) == 0 else { return nil }
        let type: UInt32 = s.st_mode & S_IFMT == S_IFDIR ? 2 : s.st_mode & S_IFMT == S_IFLNK ? 5 : 1
        return Paths.name(path).withCString {
            entry(Raw(name: $0, type: type, created: Int64(s.st_birthtimespec.tv_sec), modified: Int64(s.st_mtimespec.tv_sec),
                      flags: s.st_flags, inode: UInt64(s.st_ino), size: Int64(s.st_size)), parent: Paths.parent(path))
        }
    }

    /// Total bytes below a path. Never follows links and never leaves the disk it started on.
    static func measure(_ path: String, cancelled: () -> Bool = { false }) -> Int64 { sizes(path, depth: 0, cancelled: cancelled)?[path] ?? 0 }

    /// The size of a folder and of the folders inside it, a few levels down, from one walk through its files.
    /// Nil when it was cancelled or the path is gone.
    static func sizes(_ path: String, depth: Int = 3, most: Int = 20_000, cancelled: () -> Bool = { false }) -> [String: Int64]? {
        var s = Darwin.stat()
        guard lstat(path, &s) == 0 else { return nil }
        guard s.st_mode & S_IFMT == S_IFDIR else { return [path: Int64(s.st_size)] }
        let device = s.st_dev
        // Parents always come before their folders, so adding up from the end reaches the top last.
        var parts: [(path: String, parent: Int, bytes: Int64)] = [(path, -1, 0)]
        var stack: [(path: String, part: Int, level: Int)] = [(path, 0, 0)]
        while let dir = stack.popLast() {
            if cancelled() { return nil }
            try? each(dir.path) { raw in
                if raw.type == 2 {
                    let child = Paths.join(dir.path, String(cString: raw.name))
                    // A folder whose device differs is another disk mounted inside this one.
                    var cs = Darwin.stat()
                    if lstat(child, &cs) == 0 && cs.st_dev == device {
                        var part = dir.part
                        if dir.level < depth && parts.count < most { part = parts.count; parts.append((child, dir.part, 0)) }
                        stack.append((child, part, dir.level + 1))
                    }
                } else { parts[dir.part].bytes += raw.size }
                return true
            }
        }
        if cancelled() { return nil }
        for i in parts.indices.reversed() where parts[i].parent >= 0 { parts[parts[i].parent].bytes += parts[i].bytes }
        return Dictionary(parts.map { ($0.path, $0.bytes) }) { a, _ in a }
    }
}
