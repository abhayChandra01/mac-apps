import Foundation
import Compression

/// Rows and columns of a CSV file, and the Excel file made from them. Numbers can do this too, but it adds the
/// file's name as an extra first row.
enum Tables {
    /// The sign between columns: the one that is used most in the first line.
    static func separator(_ text: String, ext: String) -> UInt8 {
        if ext == "tsv" { return 9 }
        var count: [UInt8: Int] = [44: 0, 59: 0, 9: 0], quoted = false
        for c in text.utf8 {
            if c == 34 { quoted.toggle() } else if !quoted {
                if c == 10 || c == 13 { break }
                if let n = count[c] { count[c] = n + 1 }
            }
        }
        // A comma wins a tie.
        return count.max { ($0.value, $0.key == 44 ? 1 : 0) < ($1.value, $1.key == 44 ? 1 : 0) }!.key
    }

    static func rows(_ text: String, separator s: UInt8) -> [[String]] {
        var out: [[String]] = [], row: [String] = [], cell: [UInt8] = [], quoted = false, open = false
        let all = Array(text.utf8)
        var i = all.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        func endCell() { row.append(String(decoding: cell, as: UTF8.self)); cell.removeAll(keepingCapacity: true); open = false }
        func endRow() { endCell(); out.append(row); row = [] }
        while i < all.count {
            let c = all[i]
            if quoted {
                if c == 34 { if i + 1 < all.count && all[i + 1] == 34 { cell.append(34); i += 1 } else { quoted = false } } else { cell.append(c) }
            } else if c == 34 && !open { quoted = true; open = true } else if c == s { endCell() } else if c == 10 || c == 13 {
                if c == 13 && i + 1 < all.count && all[i + 1] == 10 { i += 1 }
                endRow()
            } else { cell.append(c); open = true }
            i += 1
        }
        if open || !cell.isEmpty || !row.isEmpty { endRow() }
        return out
    }

    /// Numbers fills its tables up with empty columns. Removes those that are empty in every row.
    static func trim(_ path: String) {
        guard let d = FileManager.default.contents(atPath: path), let text = String(data: d, encoding: .utf8) else { return }
        let list = rows(text, separator: 44), widest = list.map(\.count).max() ?? 0
        let used = list.map { ($0.lastIndex { !$0.isEmpty } ?? -1) + 1 }.max() ?? 0
        guard used > 0, used < widest else { return }
        let lines = list.map { r in
            r.prefix(used).map { c in c.utf8.contains { $0 == 44 || $0 == 34 || $0 == 10 || $0 == 13 } ? "\"" + c.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : c }.joined(separator: ",")
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Only plain numbers that Excel keeps exactly. Phone numbers, codes with a leading zero and long ids stay text.
    static func isNumber(_ s: String) -> Bool {
        var u = Substring(s)
        if u.first == "-" { u = u.dropFirst() }
        let p = u.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count <= 2, !u.isEmpty, u.utf8.count <= 16, p.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }) else { return false }
        return (p[0] == "0" || p[0].first != "0") && p.joined().utf8.count <= 15
    }

    private static func letters(_ n: Int) -> String {
        var n = n + 1, s = ""
        while n > 0 { s = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + s; n = (n - 1) / 26 }
        return s
    }
    private static func safe(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\t", "\n", "\r": out.unicodeScalars.append(c)
            default: if c.value >= 32 && c.value != 0xFFFE && c.value != 0xFFFF { out.unicodeScalars.append(c) } // Others aren't allowed in the file.
            }
        }
        return out
    }

    static func workbook(_ rows: [[String]], sheet: String, to path: String) throws {
        guard rows.count <= 1_048_576, (rows.map(\.count).max() ?? 0) <= 16_384 else { throw FSError("This table has more rows or columns than Excel can open.") }
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", pack = "http://schemas.openxmlformats.org/package/2006"
        var data = head + "<worksheet xmlns=\"\(main)\"><sheetData>"
        for (y, r) in rows.enumerated() {
            data += "<row r=\"\(y + 1)\">"
            for (x, c) in r.enumerated() where !c.isEmpty {
                let at = letters(x) + String(y + 1)
                data += isNumber(c) ? "<c r=\"\(at)\"><v>\(c)</v></c>" : "<c r=\"\(at)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(safe(c))</t></is></c>"
            }
            data += "</row>"
        }
        data += "</sheetData></worksheet>"
        // Excel allows 31 characters in a sheet's name, and not these.
        let clean = String(sheet.filter { !"[]:*?/\\'".contains($0) }.prefix(31))
        let name = safe(clean.isEmpty ? "Sheet 1" : clean).replacingOccurrences(of: "\"", with: "&quot;")
        try zip([
            ("[Content_Types].xml", head + "<Types xmlns=\"\(pack)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>"),
            ("_rels/.rels", head + "<Relationships xmlns=\"\(pack)/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
            ("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"\(name)\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"),
            ("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(pack)/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"),
            ("xl/worksheets/sheet1.xml", data),
        ]).write(to: URL(fileURLWithPath: path))
    }

    // MARK: The zip file around it

    private static let table: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
    private static func zip(_ files: [(String, String)]) throws -> Data {
        var out = Data(), list = Data()
        func put(_ d: inout Data, _ v: Int, _ bytes: Int) { for i in 0..<bytes { d.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
        for (name, text) in files {
            let raw = Array(text.utf8), at = out.count
            let crc = raw.reduce(UInt32.max) { table[Int(($0 ^ UInt32($1)) & 255)] ^ ($0 >> 8) } ^ .max
            var small = [UInt8](repeating: 0, count: raw.count + 1024)
            let n = compression_encode_buffer(&small, small.count, raw, raw.count, nil, COMPRESSION_ZLIB)
            guard n > 0, at + n < Int(UInt32.max) else { throw FSError("This table is too large to convert.") }
            var info = Data()
            for (v, b) in [(20, 2), (0x800, 2), (8, 2), (0, 2), (0x21, 2), (Int(crc), 4), (n, 4), (raw.count, 4), (name.utf8.count, 2), (0, 2)] { put(&info, v, b) }
            put(&out, 0x0403_4B50, 4); out += info; out += Data(name.utf8); out += Data(small[0..<n])
            put(&list, 0x0201_4B50, 4); put(&list, 20, 2); list += info
            for (v, b) in [(0, 2), (0, 2), (0, 2), (0, 4), (at, 4)] { put(&list, v, b) }
            list += Data(name.utf8)
        }
        let start = out.count
        out += list
        put(&out, 0x0605_4B50, 4)
        for (v, b) in [(0, 2), (0, 2), (files.count, 2), (files.count, 2), (list.count, 4), (start, 4), (0, 2)] { put(&out, v, b) }
        return out
    }
}
