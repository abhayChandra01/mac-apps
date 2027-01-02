import PDFKit
import WebKit

/// Web pages and Markdown, set by macOS's own web engine. Scripts in the page don't run.
enum Web {
    static func pdf(file: String, paper: CGSize, to temp: String) throws {
        try pdf(paper: paper, margin: 24, zoom: 0.75, to: temp) { v in
            let u = URL(fileURLWithPath: file)
            v.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent())
        }
    }
    static func pdf(html: String, paper: CGSize, to temp: String) throws {
        try pdf(paper: paper, margin: 54, zoom: 1, to: temp) { $0.loadHTMLString(html, baseURL: nil) }
    }

    private static func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return false }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return true
    }

    private static let measure = """
    (function(){var o=[],y=window.scrollY,w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT),r=document.createRange(),n;
    function add(b,more){if(b.height>0)o.push([b.top+y,b.bottom+y+(more||0)]);}
    while((n=w.nextNode())&&o.length<80000){if(!n.data.trim())continue;r.selectNodeContents(n);var q=r.getClientRects();for(var i=0;i<q.length;i++)add(q[i]);}
    document.querySelectorAll('img,svg,canvas,video,tr').forEach(function(e){add(e.getBoundingClientRect());});
    document.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(function(e){add(e.getBoundingClientRect(),44);});
    return JSON.stringify({h:Math.max(document.documentElement.scrollHeight,document.body.scrollHeight),r:o});})()
    """
    private struct Measured: Decodable { var h: Double; var r: [[Double]] }

    private static func pdf(paper: CGSize, margin: CGFloat, zoom: CGFloat, to temp: String, load: (WKWebView) -> Void) throws {
        _ = NSApplication.shared
        let conf = WKWebViewConfiguration()
        conf.websiteDataStore = .nonPersistent()
        conf.defaultWebpagePreferences.allowsContentJavaScript = false
        conf.suppressesIncrementalRendering = true
        let room = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
        let v = WKWebView(frame: CGRect(origin: .zero, size: room), configuration: conf)
        v.appearance = NSAppearance(named: .aqua)
        v.pageZoom = zoom
        load(v)
        // A slow picture on the web must not hold everything up for long.
        _ = wait(20) { !v.isLoading && v.estimatedProgress >= 1 }
        var answer: Result<Any?, Error>?
        v.evaluateJavaScript(measure) { r, e in answer = e.map { .failure($0) } ?? .success(r) }
        guard wait(20, { answer != nil }), case .success(let json)? = answer, let text = json as? String,
              let m = try? JSONDecoder().decode(Measured.self, from: Data(text.utf8)) else { throw FSError("This page can't be laid out.") }
        let boxes = m.r.filter { $0.count == 2 }.map { (top: CGFloat($0[0]) * zoom, bottom: CGFloat($0[1]) * zoom) }
        let cuts = Conversions.breaks(height: max(1, CGFloat(m.h) * zoom), page: room.height, boxes: boxes)
        let out = PDFDocument()
        var top: CGFloat = 0
        for cut in cuts.prefix(5_000) {
            try autoreleasepool {
                let c = WKPDFConfiguration()
                c.rect = CGRect(x: 0, y: top, width: room.width, height: cut - top)
                var made: Result<Data, Error>?
                v.createPDF(configuration: c) { made = $0 }
                guard wait(30, { made != nil }), case .success(let d)? = made, let p = PDFDocument(data: d)?.page(at: 0) else { throw FSError("This page can't be turned into a PDF.") }
                // The paper's margins are added around the strip, so links in it keep working.
                let b = p.bounds(for: .mediaBox)
                let sheet = CGRect(x: b.minX - margin, y: b.maxY + margin - paper.height, width: paper.width, height: paper.height)
                p.setBounds(sheet, for: .mediaBox)
                p.setBounds(sheet, for: .cropBox)
                out.insert(p, at: out.pageCount)
            }
            top = cut
        }
        try PDFs.save(out, to: temp)
    }
}

/// Markdown to a plain, readable page. Reading it is left to macOS, which knows tables, code and nested lists.
enum Markdown {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(_ text: String, folder: String?, size: Double) -> String {
        let o = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let s = try? AttributedString(markdown: text, options: o) else { return page("<pre>\(escape(text))</pre>", size) }
        typealias Part = PresentationIntent.IntentType
        var out = "", open: [Part] = [], cells = 0
        func tag(_ k: PresentationIntent.Kind) -> String {
            switch k {
            case .paragraph: return "p"
            case .header(let l): return "h\(min(6, max(1, l)))"
            case .orderedList: return "ol"
            case .unorderedList: return "ul"
            case .listItem: return "li"
            case .codeBlock: return "pre"
            case .blockQuote: return "blockquote"
            case .table: return "table"
            case .tableHeaderRow, .tableRow: return "tr"
            case .tableCell: return "td"
            default: return ""
            }
        }
        func close(to n: Int) { while open.count > n { let t = tag(open.removeLast().kind); if !t.isEmpty { out += "</\(t)>" } } }
        for run in s.runs {
            let parts = Array((run.presentationIntent?.components ?? []).reversed())
            var same = 0
            while same < open.count && same < parts.count && open[same].identity == parts[same].identity { same += 1 }
            close(to: same)
            for p in parts[same...] {
                open.append(p)
                switch p.kind {
                case .thematicBreak: out += "<hr>"
                case .tableHeaderRow: cells = 0; out += "<tr class=head>"
                case .tableRow: cells = 0; out += "<tr>"
                case .tableCell(let i):
                    // Empty cells are left out of the text, so they are put back here.
                    while cells < i { out += "<td></td>"; cells += 1 }
                    cells += 1
                    out += "<td>"
                case .listItem(let n): out += "<li value=\(n)>"
                default: let t = tag(p.kind); if !t.isEmpty { out += "<\(t)>" }
                }
            }
            if parts.contains(where: { if case .thematicBreak = $0.kind { return true }; return false }) { continue }
            if let i = run.imageURL { out += picture(i, folder); continue }
            var t = String(s[run.range].characters)
            let how = run.inlinePresentationIntent ?? []
            if how.contains(.inlineHTML) || how.contains(.blockHTML) {
                if t.lowercased().hasPrefix("<br") { out += "<br>"; continue }
                t = t.replacingOccurrences(of: #"<!--[\s\S]*?-->|<[^>]*>"#, with: "", options: .regularExpression)
            }
            let code = parts.contains { if case .codeBlock = $0.kind { return true }; return false }
            var h = escape(t)
            if !code { h = h.replacingOccurrences(of: "\n", with: "<br>") }
            if how.contains(.code) { h = "<code>\(h)</code>" }
            if how.contains(.emphasized) { h = "<em>\(h)</em>" }
            if how.contains(.stronglyEmphasized) { h = "<strong>\(h)</strong>" }
            if how.contains(.strikethrough) { h = "<s>\(h)</s>" }
            if let l = run.link { h = "<a href=\"\(escape(l.absoluteString))\">\(h)</a>" }
            out += h
        }
        close(to: 0)
        return page(out, size)
    }

    /// Pictures beside the file are placed inside the page, which can't read the disk by itself.
    private static func picture(_ u: URL, _ folder: String?) -> String {
        if u.scheme == "http" || u.scheme == "https" { return "<img src=\"\(escape(u.absoluteString))\">" }
        guard let folder else { return "" }
        let name = u.relativeString.removingPercentEncoding ?? u.relativeString
        let p = u.isFileURL ? u.path : name.hasPrefix("/") ? name : Paths.join(folder, name)
        guard Conversions.pictures.contains(Paths.ext(p)), let d = try? Data(contentsOf: URL(fileURLWithPath: p)), d.count < 40_000_000 else { return "" }
        let e = Paths.ext(p), type = e == "svg" ? "svg+xml" : e == "jpg" ? "jpeg" : e
        return "<img src=\"data:image/\(type);base64,\(d.base64EncodedString())\">"
    }

    private static func page(_ body: String, _ size: Double) -> String {
        """
        <!doctype html><meta charset=utf-8><style>
        body{margin:0;font:\(size)px/1.5 "Helvetica Neue",sans-serif;color:#1b1b1f;overflow-wrap:break-word}
        h1{font-size:1.9em;line-height:1.2;margin:0 0 .6em}h2{font-size:1.4em;margin:1.3em 0 .45em}h3{font-size:1.15em;margin:1.2em 0 .4em}h4,h5,h6{font-size:1em;margin:1.1em 0 .3em}
        p,ul,ol,pre,table,blockquote{margin:0 0 .85em}ul,ol{padding-left:1.6em}li{margin:.18em 0}li>p{margin:0}li>ul,li>ol{margin:.15em 0}
        code,pre{font-family:Menlo,monospace;font-size:.84em;background:#f3f3f6;border-radius:4px}code{padding:.1em .3em}pre{padding:.8em 1em;white-space:pre-wrap;line-height:1.45}
        blockquote{padding:.1em 0 .1em 1em;color:#55555e;border-left:3px solid #d9d9e0}blockquote>p:last-child{margin:0}
        table{border-collapse:collapse}td{border:1px solid #d5d5dc;padding:.35em .7em;vertical-align:top}.head{font-weight:600;background:#f3f3f6}
        a{color:#1f5fd0}img{max-width:100%}hr{border:0;border-top:1px solid #d5d5dc;margin:1.6em 0}
        </style><body>\(body)
        """
    }
}
