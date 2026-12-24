import Foundation

/// One reversible step. Everything Folio does to files is recorded as these, so undo is generic.
enum Step {
    case moved(from: String, to: String)
    case created(String)
}

struct UndoRecord {
    var title: String
    var steps: [Step]
}

enum ConflictChoice { case keepBoth, replace, merge, skip, cancel }

struct Conflict {
    var source: Entry
    var existing: Entry
    var canMerge: Bool { source.isFolder && existing.isFolder && !source.isLink && !existing.isLink }
}

/// A copy or move of several items. Runs on whatever thread calls `run`.
///
/// Safety rules:
/// - A copy is written under a hidden temporary name and only renamed once it is complete.
/// - Replacing puts the old item in the Trash. Nothing is overwritten in place.
/// - A move to another disk deletes the original only after the whole copy succeeded.
final class FileJob {
    enum Mode { case copy, move }
    struct Progress { var done: Int64 = 0, total: Int64 = 0, item = "", finishedItems = 0 }

    let sources: [String]
    let destination: String
    let mode: Mode
    var resolve: (Conflict) -> (choice: ConflictChoice, forAll: Bool) = { _ in (.keepBoth, true) }
    var onProgress: ((Progress) -> Void)?

    private(set) var steps: [Step] = []
    private(set) var results: [String] = []
    private(set) var errors: [String] = []
    private var progress = Progress()
    private var sticky: ConflictChoice?
    private var lastReport = DispatchTime.now()
    private let lock = NSLock()
    private var stopped = false
    private var baseDone: Int64 = 0

    init(_ mode: Mode, _ sources: [String], to destination: String) {
        self.mode = mode
        self.sources = sources
        self.destination = destination
    }

    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    var undoRecord: UndoRecord? {
        steps.isEmpty ? nil : UndoRecord(title: mode == .copy ? "Copy" : "Move", steps: steps)
    }

    func run() {
        let destDevice = Paths.device(destination)
        // Items on the same disk are instant (rename or clone), so only the rest count toward progress.
        for s in sources where Paths.device(Paths.parent(s)) != destDevice {
            progress.total += Scan.measure(s, cancelled: { self.isCancelled }).bytes
        }
        if progress.total > 0, let free = FileJob.freeSpace(destination), free < progress.total {
            errors.append("There isn't enough space. This needs \(Format.bytes(progress.total)) and \(Format.bytes(free)) is free.")
            return
        }
        for s in sources {
            if isCancelled { break }
            progress.item = Paths.name(s)
            report(force: true)
            do { try transfer(s, into: destination, top: true) } catch let e as FSError where e.code == ECANCELED {
                break
            } catch { errors.append(error.localizedDescription) }
            progress.finishedItems += 1
        }
        report(force: true)
    }

    static func freeSpace(_ path: String) -> Int64? {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let i = v?.volumeAvailableCapacityForImportantUsage, i > 0 { return i }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }

    private func report(force: Bool = false) {
        let now = DispatchTime.now()
        guard force || now.uptimeNanoseconds - lastReport.uptimeNanoseconds > 60_000_000 else { return }
        lastReport = now
        onProgress?(progress)
    }

    private func transfer(_ source: String, into dir: String, top: Bool) throws {
        guard let src = Scan.stat(source) else { throw FSError.posix("Can't find \(Paths.name(source))", ENOENT) }
        let realSource = Paths.join(Paths.real(src.parent), src.name), realDir = Paths.real(dir)
        if src.isDirectory && !src.isLink && Paths.isInside(realDir, realSource) {
            throw FSError("\(src.name) can't go inside itself.")
        }
        var target = Paths.join(dir, src.name)
        let isDir = src.isDirectory && !src.isLink

        if Paths.real(src.parent) == realDir {
            if mode == .move { return }
            target = Paths.join(dir, Paths.freeName(src.name, in: dir, isDir: isDir, copyStyle: true))
        } else if let existing = Scan.stat(target) {
            // The same file reached by two paths, for example through a link to its folder.
            if existing.inode == src.inode && Paths.device(target) == Paths.device(source) && existing.inode != 0 && !src.isLink && isSameFile(source, target) {
                return
            }
            let c = Conflict(source: src, existing: existing)
            var choice: ConflictChoice
            if let s = sticky, s != .merge || c.canMerge { choice = s } else {
                let answer = resolve(c)
                choice = answer.choice
                if answer.forAll { sticky = choice }
            }
            if choice == .merge && !c.canMerge { choice = .keepBoth }
            switch choice {
            case .cancel:
                cancel()
                throw FSError("Cancelled", ECANCELED)
            case .skip:
                return
            case .keepBoth:
                target = Paths.join(dir, Paths.freeName(src.name, in: dir, isDir: isDir))
            case .merge:
                try merge(source, into: target)
                if top { results.append(target) }
                return
            case .replace:
                if Paths.isInside(realSource, Paths.join(realDir, existing.name)) {
                    throw FSError("\(src.name) is inside the folder it would replace.")
                }
                // Finish the slow part first, so a failed copy leaves the old item alone.
                if mode == .copy || Paths.device(src.parent) != Paths.device(dir) {
                    let temp = try stagedCopy(source, in: dir, isDir: isDir)
                    do {
                        try FileJob.trash(target, into: &steps)
                        try FileJob.rename(temp, target)
                    } catch { try? FileManager.default.removeItem(atPath: temp); throw error }
                    steps.append(.created(target))
                    if mode == .move { try removeOriginal(source, copy: target) }
                    if top { results.append(target) }
                    return
                }
                try FileJob.trash(target, into: &steps)
            }
        }

        if mode == .move && Paths.device(src.parent) == Paths.device(dir) {
            do {
                try FileJob.rename(source, target)
                steps.append(.moved(from: source, to: target))
                if top { results.append(target) }
                return
            } catch let e as FSError where e.code == EXDEV {}
        }
        let temp = try stagedCopy(source, in: dir, isDir: isDir)
        do { try FileJob.rename(temp, target) } catch { try? FileManager.default.removeItem(atPath: temp); throw error }
        steps.append(.created(target))
        if top { results.append(target) }
        if mode == .move { try removeOriginal(source, copy: target) }
    }

    private func isSameFile(_ a: String, _ b: String) -> Bool { Paths.real(a) == Paths.real(b) }

    /// The copy is complete and in place, so the original can go to its own disk's Trash.
    /// Some disks have none. The new copy is then the only one, so undo must not touch it.
    private func removeOriginal(_ path: String, copy: String) throws {
        var local: [Step] = []
        if (try? FileJob.trash(path, into: &local)) != nil { steps.append(contentsOf: local); return }
        steps.removeAll { if case .created(copy) = $0 { return true } else { return false } }
        do { try FileManager.default.removeItem(atPath: path) } catch {
            throw FSError("Copied \(Paths.name(path)), but the original couldn't be removed.")
        }
    }

    private func merge(_ source: String, into target: String) throws {
        var children: [String] = []
        try Scan.each(source) { children.append(String(cString: $0.name)); return true }
        for c in children.sorted() {
            if isCancelled { throw FSError("Cancelled", ECANCELED) }
            try transfer(Paths.join(source, c), into: target, top: false)
        }
        // Only an emptied folder is removed; skipped files stay where they were.
        if mode == .move { rmdir(source) }
    }

    // MARK: Copying

    static let tempPrefix = ".folio-partial-"

    private func stagedCopy(_ source: String, in dir: String, isDir: Bool) throws -> String {
        let temp = Paths.join(dir, FileJob.tempPrefix + UUID().uuidString)
        // On APFS this shares storage with the original, so even huge folders copy instantly.
        if clonefile(source, temp, UInt32(CLONE_NOFOLLOW)) == 0 { return temp }
        try? FileManager.default.removeItem(atPath: temp)
        do { try copyTree(source, temp) } catch {
            try? FileManager.default.removeItem(atPath: temp)
            throw error
        }
        return temp
    }

    private func copyTree(_ source: String, _ target: String) throws {
        if isCancelled { throw FSError("Cancelled", ECANCELED) }
        var s = Darwin.stat()
        guard lstat(source, &s) == 0 else { throw FSError.posix("Can't copy \(Paths.name(source))") }
        if s.st_mode & S_IFMT == S_IFDIR {
            guard mkdir(target, 0o700) == 0 else { throw FSError.posix("Can't create \(Paths.name(source))") }
            var children: [String] = []
            try Scan.each(source) { children.append(String(cString: $0.name)); return true }
            for c in children { try copyTree(Paths.join(source, c), Paths.join(target, c)) }
            // Permissions and dates go last, because adding children changes them.
            guard copyfile(source, target, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else {
                throw FSError.posix("Can't copy \(Paths.name(source))")
            }
            return
        }
        guard s.st_mode & S_IFMT == S_IFREG || s.st_mode & S_IFMT == S_IFLNK else {
            throw FSError("\(Paths.name(source)) isn't a regular file, so it can't be copied.")
        }
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        baseDone = progress.done
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx, what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS else { return COPYFILE_CONTINUE }
            let job = Unmanaged<FileJob>.fromOpaque(ctx).takeUnretainedValue()
            var copied: off_t = 0
            copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
            job.progress.done = job.baseDone + Int64(copied)
            job.report()
            return job.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(self).toOpaque())
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        if copyfile(source, target, state, flags) != 0 {
            let code = errno
            if isCancelled { throw FSError("Cancelled", ECANCELED) }
            throw FSError.posix("Can't copy \(Paths.name(source))", code)
        }
        progress.done = baseDone + Int64(s.st_size)
        report()
    }

    // MARK: Primitives

    /// Renames without ever overwriting.
    static func rename(_ from: String, _ to: String) throws {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        let label = Paths.name(from).hasPrefix(tempPrefix) ? Paths.name(to) : Paths.name(from)
        if code == EEXIST, let a = Scan.stat(from), let b = Scan.stat(to), a.inode == b.inode,
           a.name.lowercased() == b.name.lowercased() || a.name.precomposedStringWithCanonicalMapping == b.name.precomposedStringWithCanonicalMapping {
            // Only the letter case changed, so "to" is the same file.
            if Darwin.rename(from, to) == 0 { return }
        } else if code == ENOTSUP || code == EINVAL {
            // Some network and FAT disks lack the exclusive form.
            if Paths.exists(to) { throw FSError.posix("Can't use the name \(Paths.name(to))", EEXIST) }
            if Darwin.rename(from, to) == 0 { return }
            throw FSError.posix("Can't move \(label)")
        }
        if code == EXDEV { throw FSError.posix("Can't move \(label)", EXDEV) }
        throw FSError.posix(code == EEXIST ? "Can't use the name \(Paths.name(to))" : "Can't move \(label)", code)
    }

    static func trash(_ path: String, into steps: inout [Step]) throws {
        var out: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
        } catch {
            throw FSError("Can't move \(Paths.name(path)) to the Trash. \(error.localizedDescription)")
        }
        if let p = out?.path { steps.append(.moved(from: path, to: p)) }
    }
}

/// Small operations that finish at once.
enum FileActions {
    static func makeFolder(in dir: String, name: String = "New Folder") throws -> (path: String, undo: UndoRecord) {
        let path = Paths.join(dir, Paths.freeName(name, in: dir, isDir: true))
        guard mkdir(path, 0o777) == 0 else { throw FSError.posix("Can't create a folder here") }
        return (path, UndoRecord(title: "New Folder", steps: [.created(path)]))
    }

    static func makeFile(in dir: String, name: String = "Untitled.txt", contents: Data = Data()) throws -> (path: String, undo: UndoRecord) {
        let path = Paths.join(dir, Paths.freeName(name, in: dir, isDir: false))
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw FSError.posix("Can't create a file here") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: contents)
        return (path, UndoRecord(title: "New File", steps: [.created(path)]))
    }

    static func rename(_ path: String, to name: String) throws -> (path: String, undo: UndoRecord) {
        guard RenameRule.isValid(name) else { throw FSError("That name can't be used.") }
        let target = Paths.join(Paths.parent(path), name)
        try FileJob.rename(path, target)
        return (target, UndoRecord(title: "Rename", steps: [.moved(from: path, to: target)]))
    }

    /// Renames a set of files, including swaps such as a→b and b→a. Rolls back if any step fails.
    static func renameAll(_ pairs: [(from: String, to: String)]) throws -> UndoRecord {
        let work = pairs.filter { $0.from != $0.to }
        let taken = Set(work.map { $0.from.lowercased() })
        var steps: [Step] = []
        func go(_ a: String, _ b: String) throws { try FileJob.rename(a, b); steps.append(.moved(from: a, to: b)) }
        do {
            var parked: [(String, String)] = []
            for (from, to) in work {
                if taken.contains(to.lowercased()) && from.lowercased() != to.lowercased() {
                    let temp = Paths.join(Paths.parent(from), FileJob.tempPrefix + UUID().uuidString)
                    try go(from, temp)
                    parked.append((temp, to))
                }
            }
            let moved = Set(parked.map { $0.1 })
            for (from, to) in work where !moved.contains(to) { try go(from, to) }
            for (temp, to) in parked { try go(temp, to) }
        } catch {
            for case .moved(let a, let b) in steps.reversed() { try? FileJob.rename(b, a) }
            throw error
        }
        return UndoRecord(title: "Rename", steps: steps)
    }

    /// Deletes for good. One stubborn file doesn't stop the rest.
    static func delete(_ paths: [String]) throws {
        var errors: [Error] = []
        for p in paths { do { try FileManager.default.removeItem(atPath: p) } catch { errors.append(error) } }
        guard let first = errors.first else { return }
        throw FSError(errors.count == 1 ? first.localizedDescription : "\(errors.count) items couldn't be deleted. \(first.localizedDescription)")
    }

    static func trash(_ paths: [String]) -> (undo: UndoRecord?, errors: [String]) {
        var steps: [Step] = [], errors: [String] = []
        for p in paths { do { try FileJob.trash(p, into: &steps) } catch { errors.append(error.localizedDescription) } }
        return (steps.isEmpty ? nil : UndoRecord(title: "Move to Trash", steps: steps), errors)
    }

    /// Reverses a record. Returns the record that would redo it, plus anything that couldn't be reversed.
    static func undo(_ record: UndoRecord) -> (redo: UndoRecord?, errors: [String], touched: [String]) {
        var inverse: [Step] = [], errors: [String] = [], touched: [String] = []
        // A move between disks is "copy created" then "original trashed". If the original can't come back,
        // the copy is the only one left and has to stay.
        var keepCopy = false
        for step in record.steps.reversed() {
            do {
                switch step {
                case .moved(let from, let to):
                    keepCopy = true
                    guard Paths.exists(to) else { throw FSError("\(Paths.name(to)) is no longer where Folio left it.") }
                    let parent = Paths.parent(from)
                    if !Paths.exists(parent) { try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true) }
                    try FileJob.rename(to, from)
                    keepCopy = false
                    inverse.append(.moved(from: to, to: from))
                    touched.append(from)
                case .created(let path):
                    if keepCopy { keepCopy = false; continue }
                    guard Paths.exists(path) else { continue }
                    try FileJob.trash(path, into: &inverse)
                }
            } catch { errors.append(error.localizedDescription) }
        }
        return (inverse.isEmpty ? nil : UndoRecord(title: record.title, steps: inverse), errors, touched)
    }

    // MARK: Archives

    @discardableResult
    static func tool(_ exe: String, _ args: [String], cwd: String? = nil) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    static func compress(_ paths: [String]) throws -> (path: String, undo: UndoRecord) {
        guard let first = paths.first else { throw FSError("Nothing is selected.") }
        let dir = Paths.parent(first)
        let stem = paths.count == 1 ? Paths.split(Paths.name(first), isDir: Paths.isDirectory(first)).stem : "Archive"
        let temp = Paths.join(dir, FileJob.tempPrefix + UUID().uuidString + ".zip")
        defer { unlink(temp) }
        let code: Int32
        if paths.count == 1 {
            code = try tool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", first, temp])
        } else {
            let names = paths.map { "./" + ($0.hasPrefix(Paths.join(dir, "")) ? String($0.dropFirst(Paths.join(dir, "").count)) : Paths.name($0)) }
            code = try tool("/usr/bin/zip", ["-q", "-r", "-y", temp] + names, cwd: dir)
        }
        guard code == 0, Paths.exists(temp) else { throw FSError("Couldn't create the archive.") }
        let out = Paths.join(dir, Paths.freeName(stem + ".zip", in: dir, isDir: false))
        try FileJob.rename(temp, out)
        return (out, UndoRecord(title: "Compress", steps: [.created(out)]))
    }

    static func canExtract(_ e: Entry) -> Bool {
        e.kind == .archive && ["zip", "gz", "tgz", "tar", "bz2", "xz", "tbz", "txz", "7z", "rar"].contains(e.ext)
            && (!["gz", "bz2", "xz"].contains(e.ext) || e.name.lowercased().contains(".tar."))
    }

    static func extract(_ archive: String) throws -> (path: String, undo: UndoRecord) {
        let dir = Paths.parent(archive), name = Paths.name(archive)
        let temp = Paths.join(dir, FileJob.tempPrefix + UUID().uuidString)
        guard mkdir(temp, 0o777) == 0 else { throw FSError.posix("Can't extract here") }
        defer { try? FileManager.default.removeItem(atPath: temp) }
        let code = Paths.ext(name) == "zip"
            ? try tool("/usr/bin/ditto", ["-x", "-k", archive, temp])
            : try tool("/usr/bin/tar", ["-xf", archive, "-C", temp])
        guard code == 0 else { throw FSError("Couldn't extract \(name). It may be damaged or need a password.") }
        let items = try Scan.list(temp, hidden: true)
        guard !items.isEmpty else { throw FSError("\(name) is empty.") }
        let out: String
        if items.count == 1 {
            out = Paths.join(dir, Paths.freeName(items[0].name, in: dir, isDir: items[0].isDirectory))
            try FileJob.rename(items[0].path, out)
        } else {
            out = Paths.join(dir, Paths.freeName(Paths.split(name, isDir: false).stem, in: dir, isDir: true))
            try FileJob.rename(temp, out)
        }
        return (out, UndoRecord(title: "Extract", steps: [.created(out)]))
    }
}
