import AppKit

/// Runs one job, file by file. A file that fails doesn't stop the others.
enum Engine {
    static func run(_ job: ConvertJob, _ answer: (ConvertReply) -> Void) {
        if job.combine || job.pages != nil {
            answer(attempt(job, 0) { temp in
                if let p = job.pages { try PDFs.edit(p, to: temp) } else { try PDFs.combine(job.files, to: temp) }
                return false
            })
            return
        }
        let office = Office(job)
        for i in job.files.indices {
            autoreleasepool { answer(attempt(job, i) { try make(job, job.files[i], office, to: $0) }) }
        }
        office.finish()
    }

    /// Writes under a hidden name first, so a result appears only once it is complete.
    private static func attempt(_ job: ConvertJob, _ i: Int, _ work: (String) throws -> Bool) -> ConvertReply {
        guard job.files.indices.contains(i) else { return ConvertReply(index: i, error: "Nothing is selected.") }
        let f = job.files[i], dir = job.folder ?? Paths.parent(f), temp = Paths.join(dir, job.partial + "-\(i)")
        defer { try? FileManager.default.removeItem(atPath: temp) }
        do {
            guard access(dir, W_OK) == 0 else { throw FSError.posix("Can't save in \(Paths.name(dir))") }
            let folder = try work(temp)
            let stem = job.name ?? Paths.split(Paths.name(f), isDir: false).stem + (job.suffix ?? "")
            let path = Paths.join(dir, Paths.freeName(folder ? stem : stem + "." + job.target.ext, in: dir, isDir: folder))
            try FileJob.rename(temp, path)
            return ConvertReply(index: i, path: path)
        } catch { return ConvertReply(index: i, error: error.localizedDescription) }
    }

    static func picturePDF(_ f: String, _ edit: PictureEdit?, to temp: String) throws {
        guard let pdf = CGContext(URL(fileURLWithPath: temp) as CFURL, mediaBox: nil, nil) else { throw FSError("Can't save a PDF here.") }
        defer { pdf.closePDF() }
        try Pictures.page(f, edit, in: pdf)
    }

    /// True when the result is a folder.
    private static func make(_ job: ConvertJob, _ f: String, _ office: Office, to temp: String) throws -> Bool {
        let ext = Paths.ext(f), t = job.target, look = job.text ?? TextEdit()
        if Conversions.pictures.contains(ext) {
            if t == .pdf { try picturePDF(f, job.picture, to: temp); return false }
            let edit = job.picture ?? PictureEdit()
            let (img, info) = try Pictures.load(f, edit)
            try Pictures.write(img, info, t, quality: edit.quality, to: temp)
            return false
        }
        if ext == "pdf" {
            switch t {
            case .jpeg, .png, .heic: return try PDFs.pictures(f, t, to: temp)
            case .word: try Words.word(PDFs.words(f), to: temp)
            case .text: try PDFs.words(f).string.write(toFile: temp, atomically: false, encoding: .utf8)
            default: throw FSError("\(Paths.name(f)) is already a PDF.")
            }
            return false
        }
        if Conversions.web.contains(ext) { try Web.pdf(file: f, paper: look.paper, to: temp); return false }
        if Conversions.markdown.contains(ext) {
            try Web.pdf(html: Markdown.html(try look.text ?? Words.plain(f), folder: Paths.parent(f), size: look.size), paper: look.paper, to: temp)
            return false
        }
        if t == .excel, ext == "csv" || ext == "tsv" {
            let text = try Words.plain(f)
            try Tables.workbook(Tables.rows(text, separator: Tables.separator(text, ext: ext)), sheet: Paths.split(Paths.name(f), isDir: false).stem, to: temp)
            return false
        }
        if let s = Conversions.suite(ext), !(ext == "docx" && (t == .text || job.apps[s.rawValue] == nil)) {
            return try office.export(f, s, t, to: temp)
        }
        let rich = Conversions.rich.contains(ext) || ext == "docx"
        let text = rich ? try Words.rich(f) : Words.styled(try look.text ?? Words.plain(f), ext: ext, size: look.size)
        switch t {
        case .pdf: try Words.pdf(text, paper: look.paper, to: temp)
        case .word: try Words.word(text, to: temp)
        case .text: try text.string.replacingOccurrences(of: "\u{FFFC}", with: "").write(toFile: temp, atomically: false, encoding: .utf8)
        default: throw FSError("\(Paths.name(f)) can't become \(t.title).")
        }
        return false
    }
}

/// Keeps the apps that Tidy opened out of sight. They show their window for every document, and Keynote even comes
/// to the front, so asking once isn't enough. Apps that were open already are left alone.
final class Curtain {
    private let queue = DispatchQueue(label: "tidy.curtain", qos: .userInitiated)
    private var apps: [NSRunningApplication] = [], timer: DispatchSourceTimer?
    func hide(_ a: NSRunningApplication) {
        queue.sync {
            apps.append(a)
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.05)
            t.setEventHandler { [unowned self] in self.apps.forEach { $0.hide() } }
            t.resume()
            timer = t
        }
    }
    func stop() { queue.sync { timer?.cancel(); timer = nil; apps = [] } }
}

/// Word, Excel and PowerPoint files go through Pages, Numbers and Keynote. They open a private copy, so a document that is
/// already open there is never touched, and they are closed again only if they weren't running before.
final class Office {
    private let job: ConvertJob
    private var started: [NSRunningApplication] = []
    private var stop: DispatchSourceSignal?
    private let curtain = Curtain()
    init(_ job: ConvertJob) { self.job = job }

    private static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    /// The commands are checked against the app at this path, so it works for every version of the apps.
    static func script(app: String, source: String, result: String, format: String) -> String {
        """
        tell application \(quote(app))
        with timeout of 300 seconds
        set d to open (POSIX file \(quote(source)))
        try
        export d to (POSIX file \(quote(result))) as \(format)
        on error m number n
        close d saving no
        error m number n
        end try
        close d saving no
        end timeout
        end tell
        """
    }
    private static func format(_ t: Target) -> String {
        switch t {
        case .word: return "Microsoft Word"
        case .excel: return "Microsoft Excel"
        case .powerpoint: return "Microsoft PowerPoint"
        case .csv: return "CSV"
        default: return "PDF"
        }
    }

    func export(_ f: String, _ s: Suite, _ t: Target, to temp: String) throws -> Bool {
        let name = s.rawValue.capitalized
        guard let app = job.apps[s.rawValue], let id = Bundle(path: app)?.bundleIdentifier else { throw FSError("\(name) isn't installed. It's free in the App Store.") }
        let fm = FileManager.default, room = job.scratch + "/" + UUID().uuidString
        try fm.createDirectory(atPath: room, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: room) }
        let source = room + "/" + Paths.name(f), result = room + "/Result." + t.ext
        try fm.copyItem(atPath: f, toPath: source)
        try start(app, id, name)

        var error: NSDictionary?
        NSAppleScript(source: Office.script(app: app, source: source, result: result, format: Office.format(t)))?.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            switch code {
            case -1743, -1744: throw FSError("Tidy needs permission to use \(name). Turn it on in System Settings > Privacy & Security > Automation.")
            case -1712: throw FSError("\(name) took too long with \(Paths.name(f)). It may be waiting for an answer in its window.")
            default: throw FSError("\(name) couldn't convert \(Paths.name(f)). \(error[NSAppleScript.errorMessage] as? String ?? "")")
            }
        }
        // Sheets with several tables come back as a folder of files.
        var made = result
        if !fm.fileExists(atPath: made) {
            let others = ((try? fm.contentsOfDirectory(atPath: room)) ?? []).filter { $0.hasPrefix("Result") }
            guard let first = others.first else { throw FSError("\(name) didn't save a result for \(Paths.name(f)).") }
            made = room + "/" + first
        }
        let folder = Paths.isDirectory(made)
        if t == .csv { for p in folder ? ((try? fm.contentsOfDirectory(atPath: made)) ?? []).map({ Paths.join(made, $0) }) : [made] { Tables.trim(p) } }
        try fm.copyItem(atPath: made, toPath: temp)
        return folder
    }

    private func start(_ app: String, _ id: String, _ name: String) throws {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false; c.hides = true; c.addsToRecentItems = false
        var done = false, running: NSRunningApplication?, problem: Error?
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: c) { a, e in
            DispatchQueue.main.async { running = a; problem = e; done = true }
        }
        let end = Date().addingTimeInterval(60)
        while !done && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        guard let running else { throw FSError("\(name) couldn't be opened. \(problem?.localizedDescription ?? "")") }
        started.append(running)
        curtain.hide(running)
        guard stop == nil else { return }
        // Stopped halfway: an app that Tidy opened closes too.
        signal(SIGTERM, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        s.setEventHandler { [job] in running.forceTerminate(); job.clean(); exit(4) }
        s.resume()
        stop = s
    }

    func finish() {
        curtain.stop()
        for a in started {
            // Someone may have opened a document of their own in the meantime, which shows as the app being in front.
            if !a.isActive { a.terminate() }
        }
        started = []
    }
}
