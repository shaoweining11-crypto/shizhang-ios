import Foundation
import CryptoKit
import zlib

// Read only bounded ZIP members in memory; never extract files or evaluate Excel formulas.
private struct WorkbookZIP {
    struct Entry { let offset, size, packed, method, checksum: Int }
    let data: Data
    var entries: [String:Entry] = [:]
    private func number(_ offset: Int, _ count: Int) throws -> Int {
        guard offset >= 0, offset + count <= data.count else { throw BookError("The Excel archive is incomplete.") }
        return (0..<count).reduce(0) { $0 | Int(data[offset + $1]) << ($1 * 8) }
    }
    init(_ data: Data) throws {
        self.data = data
        guard data.count >= 22, data.count <= 5 * 1024 * 1024 else { throw BookError("Please choose an XLSX monthly ledger of 5 MiB or less.") }
        var end: Int?
        for i in stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1) {
            if try number(i, 4) == 0x06054b50, i + 22 + (try number(i + 20, 2)) == data.count { end = i; break }
        }
        guard let end, try number(end + 4, 2) == 0, try number(end + 6, 2) == 0 else { throw BookError("Not a complete XLSX file.") }
        let count = try number(end + 10, 2), start = try number(end + 16, 4)
        guard count > 0, count <= 512, try number(end + 8, 2) == count,
              start + (try number(end + 12, 4)) == end else { throw BookError("The Excel workbook is too large or in an unsupported format.") }
        var cursor = start, total = 0
        for _ in 0..<count {
            guard try number(cursor, 4) == 0x02014b50, try number(cursor + 8, 2) & 1 == 0,
                  try number(cursor + 34, 2) == 0 else { throw BookError("Encrypted or multi-volume Excel files are not supported.") }
            let method = try number(cursor + 10, 2), packed = try number(cursor + 20, 4), size = try number(cursor + 24, 4)
            let nameSize = try number(cursor + 28, 2), extra = try number(cursor + 30, 2), comment = try number(cursor + 32, 2)
            let offset = try number(cursor + 42, 4), checksum = try number(cursor + 16, 4)
            guard [0,8].contains(method), size <= 12 * 1024 * 1024, cursor + 46 + nameSize + extra + comment <= end,
                  let name = String(data: data.subdata(in: cursor+46..<cursor+46+nameSize), encoding: .utf8),
                  entries[name] == nil else { throw BookError("An Excel component is invalid or duplicated.") }
            total += size
            guard total <= 32 * 1024 * 1024 else { throw BookError("The Excel file is too large when expanded.") }
            entries[name] = Entry(offset: offset, size: size, packed: packed, method: method, checksum: checksum)
            cursor += 46 + nameSize + extra + comment
        }
        guard cursor == end else { throw BookError("The Excel archive directory is invalid.") }
    }
    func read(_ name: String) throws -> Data {
        guard let e = entries[name], try number(e.offset, 4) == 0x04034b50,
              try number(e.offset + 6, 2) & 1 == 0, try number(e.offset + 8, 2) == e.method else { throw BookError("Excel is missing a valid \(name).") }
        let start = e.offset + 30 + (try number(e.offset + 26, 2)) + (try number(e.offset + 28, 2))
        guard start + e.packed <= data.count else { throw BookError("An Excel component is incomplete.") }
        let packed = data.subdata(in: start..<start+e.packed)
        let result: Data
        if e.method == 0 { result = packed }
        else {
            var output = Data(count: max(1, e.size)), stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw BookError("Cannot decompress the Excel file.") }
            defer { inflateEnd(&stream) }
            let status = packed.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { buffer in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(packed.count)
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == e.size, stream.total_in == e.packed else { throw BookError("Excel decompression verification failed.") }
            result = output.prefix(e.size)
        }
        let checksum = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        guard result.count == e.size, checksum == e.checksum else { throw BookError("Excel data verification failed.") }
        return result
    }
}

private final class WorkbookXML: NSObject, XMLParserDelegate {
    final class Node {
        let name: String, attributes: [String:String]
        var children: [Node] = [], text = ""
        init(_ name: String, _ attributes: [String:String]) { self.name = name; self.attributes = attributes }
        func first(_ name: String) -> Node? { children.first { $0.name == name } }
        var allText: String { text + children.map(\.allText).joined() }
    }
    private var stack: [Node] = [], root: Node?, count = 0, failure: Error?
    static func parse(_ data: Data) throws -> Node {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              text.range(of: #"<!\s*(DOCTYPE|ENTITY)\b"#, options: [.regularExpression,.caseInsensitive]) == nil else { throw BookError("The Excel XML encoding or declaration is not supported.") }
        let delegate = WorkbookXML(), parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), delegate.failure == nil, let root = delegate.root else { throw delegate.failure ?? BookError("The Excel XML is incomplete.") }
        return root
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String:String]) {
        count += 1
        guard count <= 300000, stack.count < 32 else { failure = BookError("The Excel sheet is too complex."); parser.abortParsing(); return }
        let node = Node(String(elementName.split(separator: ":").last ?? ""), attributes)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
}

struct MonthlyWorkbook: Sendable {
    static let headers = ["Date","Time","Merchant","Category","Item","Base Currency (USDT)","Original Amount","Currency","Original Price","Discount","Fees","Order No.","Note"]
    let month, digest: String
    let records: [(line: Int, cells: [String])]
    var total: Decimal { records.reduce(0) { $0 + decimal($1.cells[5]) } }

    static func read(_ raw: Data) throws -> MonthlyWorkbook {
        let zip = try WorkbookZIP(raw)
        func xml(_ path: String) throws -> WorkbookXML.Node { try WorkbookXML.parse(zip.read(path)) }
        let workbook = try xml("xl/workbook.xml"), relationships = try xml("xl/_rels/workbook.xml.rels")
        guard let sheet = workbook.first("sheets")?.children.first(where: { $0.attributes["name"] == "Details" }),
              let id = sheet.attributes.first(where: { $0.key.hasSuffix(":id") })?.value,
              let relationship = relationships.children.first(where: { $0.attributes["Id"] == id }),
              relationship.attributes["TargetMode"] != "External", let target = relationship.attributes["Target"] else {
            throw BookError("Please choose a monthly ledger XLSX containing a \"Details\" sheet.")
        }
        let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        guard path.range(of: #"^xl/worksheets/[^/]+\.xml$"#, options: .regularExpression) != nil else { throw BookError("The Excel details path is invalid.") }
        let shared = try zip.entries["xl/sharedStrings.xml"] == nil ? [] : xml("xl/sharedStrings.xml").children.map(\.allText)
        var dateStyles: Set<Int> = []
        if zip.entries["xl/styles.xml"] != nil {
            let styles = try xml("xl/styles.xml")
            var dateFormats = Set(Array(14...22) + Array(27...36) + Array(45...47) + Array(50...58))
            for node in styles.first("numFmts")?.children ?? [] {
                let code = (node.attributes["formatCode"] ?? "").replacingOccurrences(of: #""[^"]*"|\[[^\]]*\]|\\."#, with: "", options: .regularExpression).lowercased()
                if code.contains("y") || code.contains("d"), let id = Int(node.attributes["numFmtId"] ?? "") { dateFormats.insert(id) }
            }
            for (i, node) in (styles.first("cellXfs")?.children ?? []).enumerated() {
                if dateFormats.contains(Int(node.attributes["numFmtId"] ?? "0") ?? 0) { dateStyles.insert(i) }
            }
        }
        let use1904 = ["1","true"].contains(workbook.first("workbookPr")?.attributes["date1904"] ?? "")
        guard let data = try xml(path).first("sheetData") else { throw BookError("The details sheet is empty.") }
        guard data.children.count <= 3100 else { throw BookError("At most 3,000 detail rows can be imported at a time.") }
        var rows: [(Int,[String])] = [], previous = 0
        for node in data.children where node.name == "row" {
            guard let line = Int(node.attributes["r"] ?? "\(previous+1)"), line > previous, line <= 1048576 else { throw BookError("Invalid Excel row number.") }
            previous = line
            var values: [String] = []
            for cell in node.children where cell.name == "c" {
                var column = values.count
                if let ref = cell.attributes["r"] {
                    let letters = ref.prefix { $0 >= "A" && $0 <= "Z" }
                    guard !letters.isEmpty, letters.count <= 3, Int(ref.dropFirst(letters.count)) == line else { throw BookError("Invalid Excel cell reference.") }
                    column = letters.utf8.reduce(0) { $0 * 26 + Int($1) - 64 } - 1
                }
                guard column >= values.count, column < 128 else { throw BookError("Excel has duplicate columns or too many columns.") }
                guard cell.first("f") == nil else { throw BookError("Details row \(line) contains a formula; please paste as values in Excel before importing.") }
                let type = cell.attributes["t"] ?? "n"
                var value = cell.first("v")?.allText ?? ""
                switch type {
                case "inlineStr": value = cell.first("is")?.allText ?? ""
                case "s":
                    guard let index = Int(value), shared.indices.contains(index) else { throw BookError("Invalid Excel text index.") }
                    value = shared[index]
                case "e": throw BookError("Details row \(line) contains an Excel error value.")
                case "n" where !value.isEmpty:
                    if dateStyles.contains(Int(cell.attributes["s"] ?? "0") ?? 0) {
                        guard let number = Double(value), number >= 0, number < 3000000,
                              let start = BookDate.parse(use1904 ? "1904-01-01" : number >= 60 ? "1899-12-30" : "1899-12-31"),
                              let date = BookDate.calendar.date(byAdding: .day, value: Int(number), to: start) else { throw BookError("Invalid Excel date.") }
                        value = BookDate.key(date)
                    } else if value.lowercased().contains("e") || value.split(separator: ".")[0].filter(\.isNumber).count > 15 {
                        throw BookError("Details row \(line) may lose numeric precision; please store long order numbers as text.")
                    }
                default: break
                }
                guard value.count <= 4096 else { throw BookError("An Excel cell is too long.") }
                values += Array(repeating: "", count: column-values.count)
                values.append(value.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if values.contains(where: { !$0.isEmpty }) { rows.append((line,values)) }
        }
        guard rows.first?.1 == headers else { throw BookError("The details header does not match the monthly ledger format.") }
        var records: [(line: Int,cells: [String])] = [], check: Decimal?, month: String?, total: Decimal = 0
        for (line, original) in rows.dropFirst() {
            var cells = Array((original + Array(repeating: "", count: 13)).prefix(13))
            do {
                guard !original.dropFirst(13).contains(where: { !$0.isEmpty }) else { throw BookError("Content exists outside the header columns.") }
                if cells[0].isEmpty && cells[4] == "Total (Net)" {
                    guard check == nil, let value = strictDecimal(cells[5]) else { throw BookError("The total row is invalid or duplicated.") }
                    check = value; continue
                }
                guard BookDate.parse(cells[0]) != nil, BookCurrency.codes.contains(cells[7]) else { throw BookError("Invalid date or currency.") }
                let period = String(cells[0].prefix(7))
                guard month == nil || month == period else { throw BookError("The monthly ledger contains more than one month.") }
                month = period
                cells[5] = try amount(cells[5], code: "USDT")
                cells[6] = try amount(cells[6], code: cells[7])
                let value = decimal(cells[6]), quote = decimal(cells[5])
                guard (value < 0) == (quote < 0) else { throw BookError("The original and base currency amounts have inconsistent signs.") }
                if value < 0 {
                    guard cells[3] == "Income" || cells[4].contains("Refund") || cells[12].contains("Refund") else { throw BookError("Please state in the category or note whether a negative amount is income or a refund.") }
                } else if cells[3] == "Income" { throw BookError("Income amounts must be negative.") }
                guard cells[2].count <= 200, cells[3].count <= 40, cells[12].count <= 1000 else { throw BookError("The merchant, category, or note is too long.") }
                total += quote
                records.append((line,cells))
            } catch { throw BookError("Details row \(line): \(error.localizedDescription)") }
        }
        guard let month, !records.isEmpty, records.count <= 3000 else { throw BookError("Please choose a monthly ledger containing 1 to 3,000 detail rows.") }
        if let check, abs(check-total) > decimal("0.0000001") { throw BookError("The details do not add up to the net total; please check the original sheet.") }
        return MonthlyWorkbook(month: month, digest: SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(), records: records)
    }
    private static func strictDecimal(_ value: String) -> Decimal? {
        guard value.count <= 50, value.range(of: #"^[+-]?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }
    private static func amount(_ value: String, code: String) throws -> String {
        guard let number = strictDecimal(value), abs(number) < 100000000000000 else { throw BookError("Invalid \(code) amount.") }
        let normalized = number.stringForBook(code)
        guard decimal(normalized) != 0, abs(number-decimal(normalized)) <= decimal("0.000000000001") else { throw BookError("The \(code) amount is zero or has incorrect precision.") }
        let places = BookCurrency.digits(code), parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        if places == 0 { return normalized }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        return String(parts[0]) + "." + fraction + String(repeating: "0", count: places-fraction.count)
    }
}
