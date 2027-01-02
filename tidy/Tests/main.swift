import CoreGraphics
import ImageIO
import Foundation

// A plain executable, so the tests need nothing but the compiler. Works in a scratch folder.
var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
let fm = FileManager.default
let root = Paths.real(NSTemporaryDirectory()) + "/tidy-tests-" + UUID().uuidString
try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
func dir(_ p: String) -> String { let d = root + "/" + p; try! fm.createDirectory(atPath: d, withIntermediateDirectories: true); return d }
@discardableResult func file(_ p: String, _ s: String = "x") -> String {
    let f = p.hasPrefix("/") ? p : root + "/" + p
    try! fm.createDirectory(atPath: Paths.parent(f), withIntermediateDirectories: true)
    try! s.write(toFile: f, atomically: false, encoding: .utf8)
    return f
}
func read(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
func names(_ d: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() }
func clean(_ d: String) -> Bool { !names(d).contains { $0.hasPrefix(FileJob.tempPrefix) } }

// MARK: Reading folders
do {
    let d = dir("scan")
    file("scan/b.txt", "hello"); file("scan/.hidden"); file("scan/é ü.pdf"); _ = dir("scan/Sub.folder"); _ = dir("scan/Tool.app")
    symlink(d + "/Sub.folder", d + "/link"); symlink("/nowhere", d + "/broken")
    let all = try Scan.list(d, hidden: true), seen = try Scan.list(d, hidden: false)
    check(all.count == 7 && seen.count == 6, "counts \(all.count) \(seen.count)")
    let by = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    check(by["b.txt"]?.size == 5 && by["b.txt"]?.kind == .text, "size and kind")
    check(by["é ü.pdf"] != nil || by["é ü.pdf".decomposedStringWithCanonicalMapping] != nil, "accented name")
    check(by["Sub.folder"]?.isFolder == true && by["Tool.app"]?.isFolder == false && by["Tool.app"]?.kind == .app, "packages are not folders")
    check(by["link"]?.isFolder == true && by["link"]?.isLink == true && by["broken"]?.isFolder == false, "links")
    check(abs((by["b.txt"]?.modified ?? 0) - Int64(Date().timeIntervalSince1970)) < 60, "modified date")
    check(Scan.stat(d + "/b.txt")?.size == 5 && Scan.stat(d + "/none") == nil, "stat")
    check((try? Scan.list(root + "/missing", hidden: false)) == nil, "missing folder throws")
    check(Scan.measure(d) >= 5, "measure")
}

// MARK: Folder sizes
do {
    let d = dir("sizes")
    for (p, n) in [("top", 10), ("a/one", 100), ("a/b/two", 1_000), ("a/b/c/three", 10_000), ("a/b/c/d/four", 100_000), ("a/b/c/d/e/five", 1_000_000), ("z/six", 7)] { file("sizes/" + p, String(repeating: "x", count: n)) }
    symlink(d + "/a", d + "/link")
    let link = Int64(Scan.stat(d + "/link")?.size ?? 0)
    let all = Scan.sizes(d) ?? [:]
    check(all[d + "/a"] == 1_111_100 && all[d + "/a/b"] == 1_111_000 && all[d + "/a/b/c"] == 1_110_000 && all[d + "/z"] == 7, "sizes of the folders inside \(all)")
    check((all[d] ?? 0) - 1_111_117 >= 0 && (all[d] ?? 0) - 1_111_117 <= max(link, 200), "the total is their sum \(all[d] ?? -1)")
    check(all.count == 5 && Scan.measure(d + "/a") == all[d + "/a"] && Scan.sizes(d, cancelled: { true }) == nil, "three levels down, and nothing when cancelled")

    final class Pane {}
    MainActor.assumeIsolated {
        let one = Pane(), two = Pane(), sizes = Sizes()
        let many = (1...9).map { i -> String in file("sizes/many/\(i)/f", "12345"); return d + "/many/\(i)" }
        @MainActor func settle(_ ok: @MainActor () -> Bool) -> Bool { let end = Date() + 5; while !ok() && Date() < end { RunLoop.main.run(until: Date() + 0.01) }; return ok() }
        // Leaving while folders still wait for their turn used to leave them without a size until the app was restarted.
        for _ in 1...20 { sizes.want(many, for: one) {}; sizes.stop(for: one) }
        var calls = 0
        sizes.want(many, for: one) { calls += 1 }
        check(settle { let k = sizes.known; return many.allSatisfy { k[$0] == 5 } } && calls == 9, "leaving and coming back counts every folder \(sizes.known.count) \(calls)")
        sizes.forget(under: d)
        sizes.want(many, for: one) {}; sizes.want([many[0], many[8]], for: two) {}; sizes.stop(for: one)
        check(settle { let k = sizes.known; return k[many[0]] == 5 && k[many[8]] == 5 }, "one pane leaving does not stop the other")
        sizes.forget(under: d)
        sizes.want([d], for: one) {}
        let done = settle { sizes.known[d] != nil }, k = sizes.known
        check(done && k[d + "/many"] == 45 && k[d + "/a/b"] == 1_111_000, "counting a folder also gives the folders inside")
    }
}

// MARK: Sorting and names
do {
    check(Sorter.natural("file 9", "File 10") < 0 && Sorter.natural("a", "B") < 0 && Sorter.natural("a2", "a02b") < 0 && Sorter.natural("a", "a") == 0, "natural order")
    func e(_ n: String, _ s: Int64 = 0, folder: Bool = false) -> Entry { Entry(name: n, parent: "/t", size: s, modified: s, created: 0, inode: 0, bits: folder ? Entry.dir : 0, kind: folder ? .folder : Kind.of(ext: Paths.ext(n))) }
    let list = [e("zeta.txt", 3), e("Élan.txt", 1), e("file10", 2), e("file2", 9), e("apps", folder: true), e("eagle", 4)]
    check(Sorter.sort(list, by: SortOrder()).map(\.name) == ["apps", "eagle", "Élan.txt", "file2", "file10", "zeta.txt"], "by name")
    check(Sorter.sort(list, by: SortOrder(key: .size, ascending: false)).map(\.name).prefix(3) == ["apps", "file2", "eagle"], "by size")
    // Big folders are sorted on several cores and merged; the result must match a plain sort.
    var big: [Entry] = []
    var seed: UInt64 = 42
    for i in 0..<20_000 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        big.append(e("\(["Scan", "img", "Ünder", "note"][Int(seed >> 60) % 4]) \(seed >> 40 % 5000).\(["jpg", "TXT", "pdf", ""][i % 4])", Int64(seed >> 50), folder: i % 9 == 0))
    }
    for order in [SortOrder(), SortOrder(key: .name, ascending: false), SortOrder(key: .size, grouped: false), SortOrder(key: .kind, ascending: false, foldersFirst: false), SortOrder(key: .modified, ascending: false, grouped: false)] {
        let fast = Sorter.sort(big, by: order)
        var ok = fast.count == big.count
        for i in 1..<fast.count where ok {
            let a = fast[i - 1], b = fast[i]
            if order.foldersFirst && a.isFolder != b.isFolder { ok = a.isFolder; continue }
            switch order.key {
            case .name:
                let c = Sorter.natural(a.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil), b.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil))
                ok = order.ascending ? c <= 0 : c >= 0
            case .size, .modified: ok = a.size == b.size || (a.size < b.size) == order.ascending
            case .kind: ok = a.kind == b.kind || (a.kind.rawValue < b.kind.rawValue) == order.ascending
            case .created, .added: break
            }
        }
        check(ok && Set(fast.map(\.name)).count == Set(big.map(\.name)).count, "big sort by \(order.key) \(order.ascending)")
    }
    check(Paths.ext("Photo.JPG") == "jpg" && Paths.ext(".zshrc") == "" && Paths.ext("a.b c") == "" && Paths.ext("x.") == "" && Paths.ext("noext") == "" && Paths.ext("a.tar.GZ") == "gz" && Paths.ext("v.ÉTÉ") == "été" && Paths.ext("a.averyveryverylongext") == "", "extensions")
    check(Paths.split("a.b.png", isDir: false) == ("a.b", ".png") && Paths.split("x.tar.gz", isDir: false) == ("x", ".tar.gz") && Paths.split(".zshrc", isDir: false) == (".zshrc", "") && Paths.split("v1.2", isDir: true) == ("v1.2", ""), "split")
    let d = dir("free"); file("free/a.txt"); file("free/a 2.txt"); file("free/a copy.txt")
    check(Paths.freeName("a.txt", in: d, isDir: false) == "a 3.txt" && Paths.freeName("a 2.txt", in: d, isDir: false) == "a 3.txt" && Paths.freeName("new", in: d, isDir: false) == "new", "free name")
    check(Paths.freeName("a.txt", in: d, isDir: false, copyStyle: true) == "a copy 2.txt", "copy name")
}

// MARK: Copy and move
do {
    let a = dir("cm/a"), b = dir("cm/b")
    file("cm/a/one.txt", "1"); file("cm/a/tree/deep/x.txt", "deep"); symlink("one.txt", a + "/ln")
    chmod(a + "/one.txt", 0o640)
    var j = FileJob(.copy, [a + "/one.txt", a + "/tree", a + "/ln"], to: b); j.run()
    check(j.errors.isEmpty && read(b + "/one.txt") == "1" && read(b + "/tree/deep/x.txt") == "deep" && clean(b), "copy \(j.errors)")
    check((try? fm.destinationOfSymbolicLink(atPath: b + "/ln")) == "one.txt", "link copied as a link")
    var s = stat(); stat(b + "/one.txt", &s); check(s.st_mode & 0o777 == 0o640, "permissions kept")
    let u = FileActions.undo(j.undoRecord!)
    check(names(b).isEmpty && u.errors.isEmpty, "undo copy")
    let r = FileActions.undo(u.redo!)
    check(read(b + "/tree/deep/x.txt") == "deep" && r.errors.isEmpty, "redo copy")

    j = FileJob(.copy, [a + "/one.txt"], to: a); j.run()
    check(names(a).contains("one copy.txt"), "same folder copy")
    j = FileJob(.move, [a + "/one.txt"], to: a); j.run()
    check(j.steps.isEmpty && read(a + "/one.txt") == "1", "same folder move does nothing")
    j = FileJob(.move, [a + "/tree"], to: a + "/tree/deep"); j.run()
    check(!j.errors.isEmpty && read(a + "/tree/deep/x.txt") == "deep", "no move into itself")
    symlink(a + "/tree/deep", root + "/cm/alias")
    j = FileJob(.copy, [a + "/tree"], to: root + "/cm/alias"); j.run()
    check(!j.errors.isEmpty && names(a + "/tree/deep") == ["x.txt"], "no copy into itself through a link")
    j = FileJob(.move, [root + "/cm/gone"], to: b); j.run()
    check(j.errors.count == 1, "missing source reports")
}

// MARK: Conflicts
do {
    func setUp() -> (String, String) {
        try? fm.removeItem(atPath: root + "/cf")
        file("cf/a/f.txt", "new"); file("cf/b/f.txt", "old"); file("cf/a/d/1", "new1"); file("cf/a/d/2", "new2"); file("cf/b/d/1", "old1"); file("cf/b/d/3", "old3")
        return (root + "/cf/a", root + "/cf/b")
    }
    func job(_ m: FileJob.Mode, _ c: ConflictChoice, _ f: [String]) -> (FileJob, String, String) {
        let (a, b) = setUp()
        let j = FileJob(m, f.map { a + "/" + $0 }, to: b)
        j.resolve = { _ in (c, true) }
        j.run()
        return (j, a, b)
    }
    var (j, a, b) = job(.copy, .keepBoth, ["f.txt"])
    check(read(b + "/f.txt") == "old" && read(b + "/f 2.txt") == "new", "keep both")
    (j, a, b) = job(.copy, .skip, ["f.txt"])
    check(read(b + "/f.txt") == "old" && names(b).count == 2 && j.steps.isEmpty, "skip")
    for m in [FileJob.Mode.copy, .move] {
        (j, a, b) = job(m, .replace, ["f.txt"])
        check(read(b + "/f.txt") == "new" && Paths.exists(a + "/f.txt") == (m == .copy) && clean(b), "replace \(m)")
        let u = FileActions.undo(j.undoRecord!)
        check(read(b + "/f.txt") == "old" && read(a + "/f.txt") == "new", "undo replace \(m) \(u.errors)")
    }
    (j, a, b) = job(.copy, .cancel, ["f.txt", "d"])
    check(j.isCancelled && j.steps.isEmpty && read(b + "/f.txt") == "old", "cancel")
    (j, a, b) = job(.move, .merge, ["d"])
    // Inside the merge, file clashes can't merge, so both are kept.
    check(read(b + "/d/1") == "old1" && read(b + "/d/1 2") == "new1" && read(b + "/d/2") == "new2" && read(b + "/d/3") == "old3" && !Paths.exists(a + "/d"), "merge \(names(b + "/d"))")
    _ = FileActions.undo(j.undoRecord!)
    check(names(b + "/d") == ["1", "3"] && read(a + "/d/1") == "new1", "undo merge")
    file("nest/x/x/keep.txt", "k")
    let n = FileJob(.move, [root + "/nest/x/x"], to: root + "/nest"); n.resolve = { _ in (.replace, true) }; n.run()
    check(!n.errors.isEmpty && read(root + "/nest/x/x/keep.txt") == "k", "never replaces the folder that holds the source")
}

// MARK: Rename
do {
    let d = dir("rn"); file("rn/a", "A"); file("rn/b", "B"); file("rn/c", "C")
    let u = try FileActions.renameAll([(d + "/a", d + "/b"), (d + "/b", d + "/a"), (d + "/c", d + "/C")])
    check(read(d + "/a") == "B" && read(d + "/b") == "A" && names(d).contains("C"), "swap and case \(names(d))")
    _ = FileActions.undo(u)
    check(read(d + "/a") == "A" && read(d + "/b") == "B" && names(d).contains("c"), "undo swap \(names(d))")
    file("rn/z", "Z")
    check((try? FileActions.renameAll([(d + "/a", d + "/q"), (d + "/b", d + "/z")])) == nil && read(d + "/a") == "A" && read(d + "/z") == "Z", "failed batch rolls back")
    check((try? FileActions.rename(d + "/a", to: "b")) == nil && read(d + "/b") == "B", "rename never overwrites")
    check((try? FileActions.rename(d + "/a", to: "x/y")) == nil && (try? FileActions.rename(d + "/a", to: "..")) == nil, "bad names")
    var r = RenameRule(); r.find = "IMG"; r.with = "Trip"
    check(r.apply([("IMG_1.jpg", false), ("img 2.JPG", false)]) == ["Trip_1.jpg", "Trip 2.JPG"], "replace rule")
    r.useRegex = true; r.find = "(\\d+)"; r.with = "<$1>"
    check(r.apply([("a12.txt", false)]) == ["a<12>.txt"], "pattern rule")
    r.find = "("; check(r.apply([("a", false)]) == ["a"], "broken pattern leaves names alone")
    r = RenameRule(); r.mode = .number; r.base = "Shot"; r.start = 9; r.digits = 2
    check(r.apply([("a.png", false), ("b.png", false)]) == ["Shot 09.png", "Shot 10.png"], "number rule")
    check(RenameRule.problems(old: ["a", "b"], new: ["c", "C"], existing: ["a", "b"]) == [0, 1] && RenameRule.problems(old: ["a"], new: ["z"], existing: ["a", "Z"]) == [0] && RenameRule.problems(old: ["a", "b"], new: ["b", "a"], existing: ["a", "b"]).isEmpty, "problems")
}

// MARK: Create, trash, archives
do {
    let d = dir("mk")
    let f1 = try FileActions.makeFolder(in: d), f2 = try FileActions.makeFolder(in: d)
    check(Paths.name(f1.path) == "New Folder" && Paths.name(f2.path) == "New Folder 2", "new folder")
    let t = try FileActions.makeFile(in: d, contents: Data("hi".utf8))
    check(read(t.path) == "hi", "new file")
    let tr = FileActions.trash([t.path])
    check(tr.errors.isEmpty && !Paths.exists(t.path), "trash \(tr.errors)")
    _ = FileActions.undo(tr.undo!)
    check(read(t.path) == "hi", "put back")
    file("mk/-odd name.txt", "odd"); file("mk/box/in.txt", "in")
    let one = try FileActions.compress([d + "/box"]), two = try FileActions.compress([d + "/-odd name.txt", d + "/box"])
    check(names(d).contains("box.zip") && names(d).contains("Archive.zip") && clean(d), "compress")
    let x1 = try FileActions.extract(one.path), x2 = try FileActions.extract(two.path)
    check(read(x1.path + "/in.txt") == "in" && Paths.name(x1.path) == "box 2", "extract one \(x1.path)")
    check(read(x2.path + "/-odd name.txt") == "odd" && Paths.name(x2.path) == "Archive" && clean(d), "extract many \(x2.path) \(names(x2.path))")
    file("mk/bad.zip", "not a zip")
    check((try? FileActions.extract(d + "/bad.zip")) == nil && clean(d), "damaged archive")
}

// MARK: Search
do {
    let d = dir("se")
    file("se/Invoice March.pdf", String(repeating: "x", count: 3000)); file("se/a/b/old-invoice.txt"); file("se/a/invoicing.app/Contents/invoice.txt"); file("se/a/pic.png")
    func run(_ s: String) -> [String] {
        var out: [String] = []; let l = NSLock()
        Searcher(root: d).run(Query(s), hidden: false) { b in l.lock(); out += b.map(\.name); l.unlock() }
        return out.sorted()
    }
    check(run("invoice") == ["Invoice March.pdf", "old-invoice.txt"], "name search \(run("invoice"))")
    check(run("kind:image") == ["pic.png"] && run("invoice >2kb") == ["Invoice March.pdf"] && run("ext:txt") == ["old-invoice.txt"], "filters")
    check(Query.match("inv", "Invoice")! > Query.match("inv", "old-invoice")! && Query.match("inv", "old-invoice")! > Query.match("nvo", "invoice")!, "ranking")
    check(Query.fuzzy("dwn", "Downloads") != nil && Query.fuzzy("xyz", "Downloads") == nil, "fuzzy")
    check(Query.bytes("1.5gb") == 1_500_000_000 && Query.bytes("x") == nil && Query("> <").terms.count == 2, "sizes")
}

// MARK: Duplicates and pictures
do {
    let d = dir("dup"), long = String(repeating: "abcdefgh", count: 20_000)
    file("dup/a.txt", long); file("dup/x/b.txt", long); file("dup/c.txt", long.dropLast() + "!"); file("dup/s1", "same"); file("dup/s2", "same"); file("dup/s3", "diff"); file("dup/e1", ""); file("dup/e2", "")
    link(d + "/a.txt", d + "/hard.txt")
    let g = Duplicates.find(in: d).map { Set($0.map(\.name)) }
    check(g.count == 2 && g[0].count == 2 && g[0].contains("b.txt") && !g[0].contains("c.txt") && g[1] == ["s1", "s2"], "duplicates \(g)")
    let c = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    let p = root + "/pic.jpg", dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: p) as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, c.makeImage()!, nil); CGImageDestinationFinalize(dst)
    func image(_ p: String) -> CGImage? { CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
    let png = try Pictures.run(.png, p), half = try Pictures.run(.half, p), turned = try Pictures.run(.rotate, p), again = try Pictures.run(.jpeg, p)
    check(Paths.name(png) == "pic.png" && image(png)?.width == 40 && image(half)?.width == 20 && image(turned)?.height == 40 && Paths.name(again) == "pic 2.jpg", "picture jobs")
    let pdf = try Pictures.combine([p, half]), both = try Pictures.combine([pdf, p])
    check(CGPDFDocument(URL(fileURLWithPath: pdf) as CFURL)?.numberOfPages == 2 && CGPDFDocument(URL(fileURLWithPath: both) as CFURL)?.numberOfPages == 3, "combine")
    check((try? Pictures.run(.png, root + "/dup/s1")) == nil && clean(root), "not a picture")
}

// MARK: Dividers and dates
do {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    func f(_ n: String, _ d: Date?, folder: Bool = false, size: Int64 = 1) -> Entry {
        Entry(name: n, parent: "/t", size: folder ? -1 : size, modified: 5, created: 7, inode: 0, bits: folder ? Entry.dir : 0, kind: folder ? .folder : Kind.of(ext: Paths.ext(n)), added: d.map { Int64($0.timeIntervalSince1970) } ?? 0)
    }
    let now = at(2027, 1, 1, 15)
    let list = [f("old.txt", at(2019, 5, 2)), f("nov.txt", at(2026, 11, 3)), f("now.txt", at(2027, 1, 1, 9)), f("Dir", at(2027, 1, 1, 8), folder: true), f("week.txt", at(2026, 12, 27)),
                f("yes.txt", at(2026, 12, 31)), f("month.txt", at(2026, 12, 10)), f("first.txt", at(2026, 12, 1, 1)), f("nov2.txt", at(2026, 11, 9))]
    let order = SortOrder(key: .added, ascending: false)
    let s = Sorter.sort(list, by: order, now: now), g = Grouping(order, now: now, calendar: cal)!
    check(s.map(\.name) == ["Dir", "now.txt", "yes.txt", "week.txt", "month.txt", "first.txt", "nov2.txt", "nov.txt", "old.txt"], "date added, folders first within a day \(s.map(\.name))")
    let parts = g.sections(s) { $0.size }
    check(parts.map(\.start) == [0, 2, 3, 4, 5, 6, 8] && parts.prefix(4).map(\.title) == ["Today", "Yesterday", "Previous 7 Days", "Previous 30 Days"] && parts[4].title.contains("2026") && parts[6].title == "2019", "dividers \(parts)")
    let up = SortOrder(key: .added), su = Sorter.sort(list, by: up, now: now)
    check(Grouping(up, now: now, calendar: cal)!.sections(su) { $0.size }.map(\.title) == parts.map(\.title).reversed(), "dividers, oldest first")
    check(f("a", nil).time(.added) == 7 && f("a", nil).time(.modified) == 5, "date added falls back to created")
    check(Grouping(SortOrder()) == nil && Grouping(SortOrder(key: .added, grouped: false)) == nil, "no dividers by name or when switched off")
    let sizes = [f("s.txt", nil, size: 10), f("B", nil, folder: true), f("m.mov", nil, size: 50_000_000), f("A", nil, folder: true), f("l.mov", nil, size: 20_000_000_000)]
    let bySize = SortOrder(key: .size, ascending: false), known: [String: Int64] = ["/t/A": 2_000_000_000]
    let z = Sorter.sort(sizes, by: bySize, folderSizes: known)
    check(z.map(\.name) == ["B", "l.mov", "A", "m.mov", "s.txt"], "size groups \(z.map(\.name))")
    check(Grouping(bySize)!.sections(z) { $0.size < 0 ? known[$0.path] ?? -1 : $0.size }.map(\.title) == ["Folders", "Over 10 GB", "1 to 10 GB", "10 to 100 MB", "Under 1 MB"], "size dividers")
    let flat = Sorter.sort(sizes, by: SortOrder(key: .size, ascending: false, foldersFirst: false, grouped: false), folderSizes: known)
    check(flat.map(\.name) == ["l.mov", "A", "m.mov", "s.txt", "B"], "largest first, folders mixed in")
    let kinds = Sorter.sort(sizes, by: SortOrder(key: .kind))
    check(Grouping(SortOrder(key: .kind))!.sections(kinds) { $0.size }.map(\.title) == ["Folders", "Video", "Text"], "kind dividers")
    // Windows saved by 0.2 must still open.
    let saved = try JSONDecoder().decode(SortOrder.self, from: Data(#"{"key":"created","ascending":false,"foldersFirst":true}"#.utf8))
    check(saved == SortOrder(key: .created, ascending: false), "older saved order")
    // The date added is what Finder shows, and it changes when a file moves to another folder.
    let d = dir("added/in"), p = file("added/a.txt")
    var times = [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)]
    utimes(p, &times)
    rename(p, d + "/a.txt")
    let e = try Scan.list(d, hidden: false)[0]
    let shown = (try URL(fileURLWithPath: d + "/a.txt").resourceValues(forKeys: [.addedToDirectoryDateKey])).addedToDirectoryDate
    check(e.modified == 1_000_000_000 && abs(e.added - Int64(shown?.timeIntervalSince1970 ?? 0)) <= 1 && abs(e.added - Int64(Date().timeIntervalSince1970)) < 60, "date added \(e.added) \(String(describing: shown))")
    check(Format.trail("/Users/x/Desktop/Work/a.pdf", home: "/Users/x") == "Desktop › Work › a.pdf" && Format.trail("/Users/x", home: "/Users/x") == "Home" && Format.trail("/Volumes/USB/b", home: "/Users/x") == "USB › b"
          && Format.trail("/Applications/Tidy.app", home: "/Users/x") == "Applications › Tidy.app" && Format.trail("/Users/x/Library/Mobile Documents/com~apple~CloudDocs/c", home: "/Users/x") == "iCloud Drive › c", "path from a known folder")
}

// MARK: Another disk
if CommandLine.arguments.count > 1 {
    for disk in CommandLine.arguments.dropFirst() {
        let src = dir("disk-src"); file("disk-src/t/n/x.txt", "deep"); file("disk-src/big.bin", String(repeating: "0123456789", count: 700_000))
        var j = FileJob(.copy, [src + "/t", src + "/big.bin"], to: disk)
        var last = FileJob.Progress(); j.onProgress = { last = $0 }
        j.run()
        check(j.errors.isEmpty && read(disk + "/t/n/x.txt") == "deep" && Scan.stat(disk + "/big.bin")?.size == 7_000_000 && last.done == last.total && last.total > 7_000_000, "copy to \(disk) \(j.errors) \(last)")
        check(clean(disk), "no leftovers on \(disk)")
        j = FileJob(.move, [src + "/t"], to: disk); j.resolve = { _ in (.keepBoth, true) }; j.run()
        check(j.errors.isEmpty && read(disk + "/t 2/n/x.txt") == "deep" && !Paths.exists(src + "/t"), "move to \(disk) \(j.errors)")
        let u = FileActions.undo(j.undoRecord!)
        check(read(src + "/t/n/x.txt") == "deep", "undo move from \(disk) \(u.errors)")
        // The Trash was emptied before Undo, so the moved copy is the only one left.
        let only = file("vol/only.txt", "only")
        let m = FileJob(.move, [only], to: disk); m.run()
        for case .moved(_, let trashed) in m.steps { try? fm.removeItem(atPath: trashed) }
        let lost = FileActions.undo(m.undoRecord!)
        check(!lost.errors.isEmpty && read(disk + "/only.txt") == "only", "undo never trashes the last copy on \(disk)")
        try? fm.removeItem(atPath: disk + "/only.txt")
        j = FileJob(.copy, [src + "/big.bin"], to: disk); j.resolve = { _ in (.replace, true) }; j.onProgress = { [unowned j] p in if p.done > 0 { j.cancel() } }
        j.run()
        check(Scan.stat(disk + "/big.bin")?.size == 7_000_000 && clean(disk), "stopping a replace keeps the old file")
        file("disk-src/huge.bin", ""); truncate(src + "/huge.bin", 40_000_000_000)
        j = FileJob(.move, [src + "/huge.bin"], to: disk); j.run()
        check(!j.errors.isEmpty && Paths.exists(src + "/huge.bin") && !Paths.exists(disk + "/huge.bin"), "full disk is refused up front")
        unlink(src + "/huge.bin")
    }
}

// MARK: Speed
do {
    let d = dir("many")
    for i in 0..<20_000 { close(open(d + "/file \(i).txt", O_CREAT | O_WRONLY, 0o644)) }
    let t0 = DispatchTime.now().uptimeNanoseconds
    let l = try Scan.list(d, hidden: false)
    let t1 = DispatchTime.now().uptimeNanoseconds
    let s = Sorter.sort(l, by: SortOrder())
    let t2 = DispatchTime.now().uptimeNanoseconds
    let old = try fm.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]).map { try $0.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]) }
    let t3 = DispatchTime.now().uptimeNanoseconds
    check(s.count == 20_000 && s[10].name == "file 10.txt" && old.count == 20_000, "20,000 files")
    print("speed 20k files: read \((t1 - t0) / 1_000_000) ms, sort \((t2 - t1) / 1_000_000) ms, FileManager read \((t3 - t2) / 1_000_000) ms")
}

try? fm.removeItem(atPath: root)
print("\(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
