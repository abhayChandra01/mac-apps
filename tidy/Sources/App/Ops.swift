import AppKit

/// Runs file work in the background, keeps undo history and reports through small pills.
@MainActor final class Ops {
    static let shared = Ops()
    private var undoStack: [UndoRecord] = [], redoStack: [UndoRecord] = []
    /// Work runs one job at a time, so undo order always matches what happened.
    private let queue = DispatchQueue(label: "tidy.ops", qos: .userInitiated)
    private(set) var busy = 0
    private var jobs: [FileJob] = []
    private var conversions: [HelperRun] = []
    /// Conversions have their own line, so a slow one never holds up a copy.
    private let converting = DispatchQueue(label: "tidy.convert", qos: .userInitiated)

    /// Before quitting: stops copies and gives them a moment to remove their unfinished files.
    func stopAll() {
        jobs.forEach { $0.cancel() }
        conversions.forEach { $0.cancel() }
        let idle = DispatchSemaphore(value: 0)
        queue.async { idle.signal() }
        _ = idle.wait(timeout: .now() + 3)
    }

    var undoTitle: String? { undoStack.last?.title }
    var redoTitle: String? { redoStack.last?.title }
    private var root: RootView? { (NSApp.keyWindow?.windowController as? BrowserWindow ?? BrowserWindow.all.last)?.root }

    func toast(_ text: String, symbol: String = "checkmark", undo: Bool = false, time: TimeInterval = 4) {
        var action: PillAction?
        if undo { action = PillAction(title: "Undo") { Ops.shared.undo() } }
        root?.toasts.show(text, symbol: symbol, action: action, time: time)
    }
    private func fail(_ errors: [String]) {
        guard let f = errors.first else { return }
        toast(errors.count > 1 ? "\(f) And \(errors.count - 1) more." : f, symbol: "exclamationmark.triangle", time: 8)
    }
    private func push(_ r: UndoRecord?) {
        guard let r else { return }
        undoStack.append(r)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
    }

    /// Short work that returns the paths to select afterward.
    func quick(_ title: String, toast show: Bool = true, busy label: String? = nil, _ work: @escaping () throws -> ([String], UndoRecord?), done: @escaping ([String]) -> Void) {
        let pill = label.flatMap { root?.toasts.progress($0, cancel: nil) }
        busy += 1
        queue.async {
            let r = Result { try work() }
            DispatchQueue.main.async {
                self.busy -= 1
                pill?.finish()
                switch r {
                case .success(let (paths, undo)):
                    self.push(undo)
                    done(paths)
                    if show && undo != nil { self.toast(Ops.past(title), undo: true) }
                case .failure(let e):
                    self.fail([e.localizedDescription])
                    done([])
                }
            }
        }
    }
    private static func past(_ t: String) -> String {
        ["Rename": "Renamed", "Compress": "Archive created", "Extract": "Extracted", "Paste": "Pasted"][t] ?? t
    }

    func transfer(_ mode: FileJob.Mode, _ paths: [String], to dir: String, done: @escaping ([String]) -> Void) {
        guard !paths.isEmpty else { return }
        let job = FileJob(mode, paths, to: dir)
        let count = paths.count == 1 ? Paths.name(paths[0]) : Format.count(paths.count, "item"), place = PathBar.title(dir), host = root
        var pill: ProgressPill?
        var finished = false, asking = false
        busy += 1
        jobs.append(job)
        // Most jobs finish instantly. Only slow ones show progress.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !finished && !asking { pill = host?.toasts.progress("\(mode == .copy ? "Copying" : "Moving") \(count) to \(place)") { job.cancel() } }
        }
        job.onProgress = { p in DispatchQueue.main.async { pill?.update(p) } }
        job.resolve = { c in
            let gate = DispatchSemaphore(value: 0)
            var answer: (ConflictChoice, Bool) = (.cancel, true)
            DispatchQueue.main.async {
                guard let w = host?.window_ else { gate.signal(); return }
                asking = true
                w.show(ConflictSheet(c, many: paths.count > 1 || c.canMerge) { answer = $0; gate.signal() })
            }
            gate.wait()
            return answer
        }
        queue.async {
            job.run()
            DispatchQueue.main.async {
                finished = true
                self.busy -= 1
                self.jobs.removeAll { $0 === job }
                pill?.finish()
                self.push(job.undoRecord)
                done(job.results)
                if !job.errors.isEmpty { self.fail(job.errors) }
                else if job.isCancelled { self.toast("Stopped", symbol: "xmark", undo: job.undoRecord != nil) }
                else if !job.results.isEmpty { self.toast("\(mode == .copy ? "Copied" : "Moved") \(count) to \(place)", undo: job.undoRecord != nil) }
            }
        }
    }

    /// Converts in the helper. With `replacing`, the result takes the place of that file, which goes to the Trash.
    func convert(_ job: ConvertJob, title: String = "Convert", replacing: String? = nil, done: @escaping ([String]) -> Void) {
        guard !job.files.isEmpty else { return }
        let run = HelperRun(job), total = job.combine || job.pages != nil ? 1 : job.files.count, host = root
        let what = job.files.count == 1 ? Paths.name(job.files[0]) : Format.count(job.files.count, "file")
        var pill: ProgressPill?, finished = false, count = 0
        busy += 1
        conversions.append(run)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard !finished else { return }
            pill = host?.toasts.progress("\(title == "Convert" ? "Converting" : "Saving") \(what)") { run.cancel() }
            pill?.count(count, of: total)
        }
        converting.async {
            var made: [String] = [], errors: [String] = [], steps: [Step] = []
            run.run { r in
                if let p = r.path { made.append(p); steps.append(.created(p)) }
                if let e = r.error { errors.append(e) }
                DispatchQueue.main.async { count += 1; pill?.count(count, of: total) }
            }
            if let old = replacing, let new = made.first {
                steps = []
                do {
                    try FileJob.trash(old, into: &steps)
                    try FileJob.rename(new, old)
                    steps.append(.created(old))
                    made = [old]
                } catch {
                    errors.append(error.localizedDescription)
                    if !steps.isEmpty { _ = FileActions.undo(UndoRecord(title: title, steps: steps)) }
                    unlink(new)
                    steps = []; made = []
                }
            }
            DispatchQueue.main.async {
                finished = true
                self.busy -= 1
                self.conversions.removeAll { $0 === run }
                pill?.finish()
                self.push(steps.isEmpty ? nil : UndoRecord(title: title, steps: steps))
                done(made)
                if !errors.isEmpty { self.fail(errors) }
                else if run.isCancelled { self.toast("Stopped", symbol: "xmark", undo: !steps.isEmpty) }
                else if !made.isEmpty { self.toast(made.count == 1 ? "Saved \(Paths.name(made[0]))" : "Converted \(Format.count(made.count, "file"))", undo: true) }
            }
        }
    }

    func trash(_ paths: [String], done: @escaping () -> Void) {
        busy += 1
        queue.async {
            let r = FileActions.trash(paths)
            DispatchQueue.main.async {
                self.busy -= 1
                self.push(r.undo)
                done()
                if !r.errors.isEmpty { self.fail(r.errors) } else { self.toast("Moved \(paths.count == 1 ? Paths.name(paths[0]) : Format.count(paths.count, "item")) to Trash", symbol: "trash", undo: r.undo != nil) }
            }
        }
    }

    func undo() { step(from: \.undoStack, to: \.redoStack, word: "Undid") }
    func redo() { step(from: \.redoStack, to: \.undoStack, word: "Redid") }
    private func step(from: ReferenceWritableKeyPath<Ops, [UndoRecord]>, to: ReferenceWritableKeyPath<Ops, [UndoRecord]>, word: String) {
        guard busy == 0, let r = self[keyPath: from].popLast() else { NSSound.beep(); return }
        busy += 1
        queue.async {
            let out = FileActions.undo(r)
            DispatchQueue.main.async {
                self.busy -= 1
                if let inverse = out.redo { self[keyPath: to].append(inverse) }
                if out.errors.isEmpty { self.toast("\(word) \(r.title.lowercased())", symbol: word == "Undid" ? "arrow.uturn.backward" : "arrow.uturn.forward", time: 2.5) } else { self.fail(out.errors) }
                BrowserWindow.all.forEach { $0.everyPane { $0.prefsChanged() } }
            }
        }
    }
}

struct PillAction { var title: String; var run: () -> Void }

/// Bottom-center pills: results with Undo, and progress with Cancel.
final class ToastStack: Box {
    private var pills: [Pill] = []

    func show(_ text: String, symbol: String, action: PillAction?, time: TimeInterval) {
        // A new result replaces the previous one. Progress stays.
        for p in pills where !(p is ProgressPill) { remove(p) }
        let p = Pill(text, symbol: symbol, action: action)
        p.close = { [weak self, weak p] in if let p { self?.remove(p) } }
        add(p)
        p.expire(after: time)
    }
    func progress(_ text: String, cancel: (() -> Void)?) -> ProgressPill {
        let p = ProgressPill(text, cancel: cancel)
        p.close = { [weak self, weak p] in if let p { self?.remove(p) } }
        add(p)
        return p
    }
    private func add(_ p: Pill) {
        pills.append(p)
        addSubview(p)
        arrange(animated: false)
        Motion.fade(p.layer, from: 0, to: 1, 0.16)
        Motion.slide(p.layer, from: CGPoint(x: 0, y: 22))
        Motion.scale(p.layer, from: 0.94)
    }
    private func remove(_ p: Pill) {
        guard let i = pills.firstIndex(where: { $0 === p }) else { return }
        pills.remove(at: i)
        Motion.views(0.18, { p.animator().alphaValue = 0 }, done: { p.removeFromSuperview() })
        arrange(animated: true)
    }
    private func arrange(animated: Bool) {
        var y = bounds.height - 44
        for p in pills.reversed() {
            let w = min(p.fitting, bounds.width - 20), h = p.tall
            let r = CGRect(x: ((bounds.width - w) / 2).rounded(), y: y - h, width: w, height: h)
            if animated { Motion.views(0.2) { p.animator().frame = r } } else { p.frame = r }
            y -= h + 8
        }
    }
    override func layout() { super.layout(); arrange(animated: false) }
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self ? nil : h }
}

class Pill: Box {
    fileprivate let label: Label, icon = Quiet(), symbol: String
    fileprivate var button: SoftButton?
    var close: (() -> Void)?
    var tall: CGFloat { 34 }

    init(_ text: String, symbol: String, action: PillAction?) {
        label = Label(text, Txt.bodyMedium)
        self.symbol = symbol
        super.init(radius: 17)
        fill = { T.raised }
        shadow = NSShadow()
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        layer?.addSublayer(icon)
        addSubview(label)
        if let action {
            let b = SoftButton(title: action.title) { [weak self] in action.run(); self?.close?() }
            b.tint = { T.accentText }
            b.layer?.cornerRadius = 11
            addSubview(b)
            button = b
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    var fitting: CGFloat { 38 + label.fitting + (button.map { $0.fitting + 10 } ?? 14) }
    func expire(after t: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self else { return }
            // Stay while the pointer is on it.
            if let w = self.window, self.bounds.contains(self.convert(w.mouseLocationOutsideOfEventStream, from: nil)) { self.expire(after: 1); return }
            self.close?()
        }
    }
    override func applyTheme() {
        super.applyTheme()
        layer?.shadowColor = CGColor(gray: 0, alpha: 1)
        layer?.shadowOpacity = T.dark ? 0.5 : 0.16
        needsLayout = true
    }
    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 17, cornerHeight: 17, transform: nil)
        if let img = Sym.image(symbol, 12, .semibold, symbol == "exclamationmark.triangle" ? T.danger : T.second, scale: scale) {
            icon.contents = img
            let w = CGFloat(img.width) / scale, h = CGFloat(img.height) / scale
            icon.frame = CGRect(x: (14 + (14 - w) / 2).rounded(), y: ((34 - h) / 2).rounded(), width: w, height: h)
        }
        let bw = button.map { $0.fitting } ?? 0
        label.frame = CGRect(x: 36, y: 8, width: bounds.width - 36 - (bw > 0 ? bw + 10 : 12), height: 18)
        button?.frame = CGRect(x: bounds.width - bw - 6, y: 6, width: bw, height: 22)
    }
}

final class ProgressPill: Pill {
    private let track = Quiet(), bar = Quiet()
    private let detail = Label("", Txt.small, { T.second })
    private var part: CGFloat = 0
    init(_ text: String, cancel: (() -> Void)?) {
        super.init(text, symbol: "arrow.triangle.2.circlepath", action: cancel.map { PillAction(title: "Stop", run: $0) })
        for l in [track, bar] { l.cornerRadius = 1.5; layer?.addSublayer(l) }
        addSubview(detail)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var tall: CGFloat { 56 }
    override var fitting: CGFloat { max(320, super.fitting) }
    func update(_ p: FileJob.Progress) {
        part = p.total > 0 ? CGFloat(min(1, Double(p.done) / Double(p.total))) : 0
        detail.text = p.total > 0 ? "\(Format.bytes(p.done)) of \(Format.bytes(p.total))  ·  \(p.item)" : p.item
        needsLayout = true
    }
    /// Counts finished files. A single file has nothing to count, so its bar glides until it is done.
    func count(_ n: Int, of total: Int) {
        guard total <= 1 else { part = CGFloat(n) / CGFloat(total); detail.text = "\(n) of \(total)"; needsLayout = true; return }
        part = 0.28
        detail.text = ""
        layoutSubtreeIfNeeded()
        guard !Motion.reduced, bar.animation(forKey: "glide") == nil else { return }
        let a = CABasicAnimation(keyPath: "position.x")
        a.isAdditive = true
        a.fromValue = 0; a.toValue = (bounds.width - 52) * 0.72
        a.duration = 0.9; a.autoreverses = true; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bar.add(a, forKey: "glide")
    }
    func finish() { close?() }
    override func layout() {
        super.layout()
        detail.frame = CGRect(x: 36, y: 25, width: bounds.width - 52, height: 16)
        track.frame = CGRect(x: 36, y: 45, width: bounds.width - 52, height: 3)
        track.backgroundColor = T.field
        bar.frame = CGRect(x: 36, y: 45, width: max(3, (bounds.width - 52) * part), height: 3)
        bar.backgroundColor = T.accent.cgColor
    }
}
