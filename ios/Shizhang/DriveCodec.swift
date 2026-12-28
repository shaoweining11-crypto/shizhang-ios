import Foundation
import CryptoKit

// The desktop app uses a checksummed, data-only archive. Never upload a phone's
// derived report in place of that archive, or drop the original import metadata.
private typealias Record = [String: Any]
private typealias Tables = [String: [Record]]
private let malformed = BookError("The ledger format, entries, or links are incomplete. Please check on your Mac; the original file was not modified.")

private enum ArchiveJSON {
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Python json.dumps(sort_keys=True, ensure_ascii=False, separators=(',', ':')).
    // JSONSerialization.sortedKeys uses a locale-aware order unsuitable for hashes.
    static func bytes(_ value: Any) throws -> Data {
        var out = [UInt8]()
        try append(value, to: &out)
        return Data(out)
    }

    private static func string(_ value: String, to out: inout [UInt8]) {
        out.append(34)
        if value.utf8.allSatisfy({ $0 >= 32 && $0 != 34 && $0 != 92 }) {
            out.append(contentsOf: value.utf8)
        } else {
            for byte in value.utf8 {
                switch byte {
                case 34, 92: out.append(92); out.append(byte)
                case 8: out.append(contentsOf: [92,98])
                case 9: out.append(contentsOf: [92,116])
                case 10: out.append(contentsOf: [92,110])
                case 12: out.append(contentsOf: [92,102])
                case 13: out.append(contentsOf: [92,114])
                case 0..<32: out.append(contentsOf: String(format: "\\u%04x", byte).utf8)
                default: out.append(byte)
                }
            }
        }
        out.append(34)
    }

    private static func append(_ value: Any, to out: inout [UInt8]) throws {
        if let str = value as? String { string(str, to: &out) }
        else if value is NSNull { out.append(contentsOf: "null".utf8) }
        else if let n = value as? NSNumber {
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), let number = Int(n.stringValue) else { throw malformed }
            out.append(contentsOf: String(number).utf8)
        } else if let arr = value as? [Any] {
            out.append(91)
            for (i, child) in arr.enumerated() {
                if i > 0 { out.append(44) }
                try append(child, to: &out)
            }
            out.append(93)
        } else if let obj = value as? Record {
            out.append(123)
            for (i, key) in obj.keys.sorted().enumerated() {
                if i > 0 { out.append(44) }
                string(key, to: &out)
                out.append(58)
                try append(obj[key]!, to: &out)
            }
            out.append(125)
        } else { throw malformed }
    }

    /// Hash both the frozen prefix and the complete ordered table in one
    /// pass. Keep only a small buffer, even with years of daily quotations.
    static func verifyRates(_ rows: [BookRate], prefix: Int, previous: String, expected: String) throws {
        var digest = SHA256()
        var bytes: [UInt8] = [91]
        func finished() -> String {
            var copy = digest
            copy.update(data: bytes)
            copy.update(data: [UInt8(93)])
            return copy.finalize().map { String(format: "%02x", $0) }.joined()
        }
        for (offset, row) in rows.enumerated() {
            if offset == prefix, finished() != previous { throw malformed }
            guard row.id == offset + 1 else { throw malformed }
            if offset > 0 { bytes.append(44) }
            bytes.append(contentsOf: #"{"base":"#.utf8)
            string(row.base, to: &bytes)
            bytes.append(contentsOf: #","currency":"#.utf8)
            string(row.currency, to: &bytes)
            bytes.append(contentsOf: #","date":"#.utf8)
            string(row.date, to: &bytes)
            bytes.append(contentsOf: #","id":"#.utf8)
            bytes.append(contentsOf: String(offset+1).utf8)
            bytes.append(contentsOf: #","rate":"#.utf8)
            string(row.rate, to: &bytes)
            bytes.append(125)
            if bytes.count > 65536 {
                digest.update(data: bytes)
                bytes.removeAll(keepingCapacity: true)
            }
        }
        guard finished() == expected else { throw malformed }
    }

    /// All rows in a server snapshot normally have the same field names.
    /// Sort and escape those names once, keeping the canonical JSON spelling
    /// of each value. An unfamiliar row shape still uses the generic encoder.
    struct RowHasher {
        private struct Layout {
            let fields: [(key: String, prefix: [UInt8])]

            init(_ item: Record) {
                fields = item.keys.sorted().enumerated().map { i, key in
                    var prefix: [UInt8] = [i == 0 ? 123 : 44]
                    string(key, to: &prefix)
                    prefix.append(58)
                    return (key, prefix)
                }
            }

            func encode(_ item: Record, to bytes: inout [UInt8]) throws {
                let start = bytes.count
                if !fields.isEmpty, fields.count == item.count {
                    for (key, prefix) in fields {
                        guard let value = item[key] else {
                            bytes.removeSubrange(start...)
                            return try append(item, to: &bytes)
                        }
                        bytes.append(contentsOf: prefix)
                        try append(value, to: &bytes)
                    }
                    bytes.append(125)
                } else {
                    try append(item, to: &bytes)
                }
            }
        }

        private var transaction: Layout?
        private var posting: Layout?
        private var bytes: [UInt8] = []

        mutating func hash(_ sid: String, _ parent: String?, _ tx: Record, _ entries: [Record],
                           _ cells: String, _ count: Int) throws -> SHA256.Digest {
            if transaction == nil { transaction = Layout(tx) }
            bytes.removeAll(keepingCapacity: true)
            bytes.append(91)
            string(sid, to: &bytes)
            bytes.append(44)
            if let parent { string(parent, to: &bytes) } else { bytes.append(contentsOf: "null".utf8) }
            bytes.append(44)
            try transaction?.encode(tx, to: &bytes)
            bytes.append(contentsOf: [44,91])
            for (i, entry) in entries.enumerated() {
                if posting == nil { posting = Layout(entry) }
                if i > 0 { bytes.append(44) }
                try posting?.encode(entry, to: &bytes)
            }
            bytes.append(contentsOf: [93,44])
            string(cells, to: &bytes)
            bytes.append(44)
            bytes.append(contentsOf: String(count).utf8)
            bytes.append(93)
            return SHA256.hash(data: bytes)
        }
    }
}

struct DriveCodec {
    private var tables: Tables
    private var sequence: [String:Int]
    private var checksum: String
    private var validatedRates: [BookRate]?
    private var ratesDigest: String?
    private static let keys: Set<String> = [
        "settings","accounts","rates","rules","transactions","entries","import_batches","sources",
        "import_templates","audit_log","cloud_files","cloud_accounts","cloud_rows","transaction_quotes"
    ]

    static func archive(_ book: BookState) throws -> Data {
        var tables = Dictionary(uniqueKeysWithValues: keys.map { ($0, [Record]()) })
        tables["settings"] = [["key": "base", "value": book.base]]
        let payload: Record = ["format": "shizhang/1", "tables": tables, "sequence": [String: Int]()]
        let raw = try ArchiveJSON.bytes(["payload": payload, "sha256": ArchiveJSON.hash(ArchiveJSON.bytes(payload))])
        var codec = try DriveCodec(data: raw)
        var copy = book
        copy.revision = codec.checksum
        return try codec.encode(copy)
    }

    init(data: Data, restoredRates: [BookRate]? = nil) throws {
        guard data.count <= 128 * 1024 * 1024,
              let envelope = try JSONSerialization.jsonObject(with: data) as? Record else { throw malformed }
        try self.init(envelope:envelope, restoredRates:restoredRates)
    }

    private init(envelope: Record, restoredRates: [BookRate]?, payloadBytes: Data? = nil) throws {
        guard let digest = envelope["sha256"] as? String, var body = envelope["payload"] as? Record,
              body["format"] as? String == "shizhang/1", Set(body.keys) == ["format","tables","sequence"],
              var raw = body["tables"] as? Tables, let seq = body["sequence"] as? [String:Int],
              seq.allSatisfy({ Self.keys.contains($0.key) && (0..<Int.max-1).contains($0.value) })
        else { throw malformed }
        if let rates = restoredRates {
            guard raw["rates"] == nil else { throw malformed }
            raw["rates"] = try rates.map { rate -> Record in
                guard let id = rate.id else { throw malformed }
                return ["id": id, "date": rate.date, "base": rate.base, "currency": rate.currency, "rate": rate.rate]
            }
            body["tables"] = raw
        }
        let canonical = try payloadBytes ?? ArchiveJSON.bytes(body)
        guard ArchiveJSON.hash(canonical) == digest else {
            throw BookError("Ledger validation failed. Please refresh or check the server data.")
        }
        if raw["transaction_quotes"] == nil { raw["transaction_quotes"] = [] }
        guard Set(raw.keys) == Self.keys else { throw malformed }
        for name in ["transactions","accounts","rates","rules","audit_log"] {
            let rows = raw[name] ?? []
            let ids = rows.compactMap { $0["id"] as? Int }
            guard Set(ids).count == rows.count, ids.allSatisfy({ $0 > 0 && $0 < Int.max - 1 }) else { throw malformed }
        }
        validatedRates = restoredRates
        // Only the server compiler emits this canonical table layout. Reuse
        // the already verified bytes for both the independent FX commitment
        // and decoding, instead of encoding thousands of dictionaries twice.
        if restoredRates == nil, envelope["sync"] != nil,
           let begin = canonical.range(of: Data(",\"rates\":[".utf8)),
           let end = canonical[begin.upperBound...].range(of: Data("],\"rules\":[".utf8)) {
            let bytes = canonical[(begin.upperBound-1)...end.lowerBound]
            let decoded = try JSONDecoder().decode([BookRate].self, from: bytes)
            guard decoded.count == raw["rates"]?.count else { throw malformed }
            ratesDigest = ArchiveJSON.hash(bytes)
            validatedRates = decoded
        }
        checksum = digest
        sequence = seq
        tables = raw
    }

    private func decoded<T: Decodable>(_ records: [Record]) throws -> [T] {
        try JSONDecoder().decode([T].self, from: JSONSerialization.data(withJSONObject: records))
    }

    func state(month: String) throws -> BookState {
        try state(month:month, serverRows:false)
    }

    private func state(month: String, serverRows: Bool, patchCount: Int? = nil, rateKey: String? = nil) throws -> BookState {
        var book = BookState.empty()
        guard let settings = tables["settings"], settings.count == 1, settings[0]["key"] as? String == "base",
              let base = settings[0]["value"] as? String, book.currencies.contains(base) else { throw malformed }
        book.base = base
        book.highWater = sequence
        book.revision = checksum
        book.rates = try validatedRates ?? decoded(tables["rates"] ?? [])
        book.rules = try decoded(tables["rules"] ?? [])
        let historical = Set((tables["cloud_accounts"] ?? []).compactMap { $0["account_id"] as? Int })
        book.accounts = try decoded((tables["accounts"] ?? []).map { item in
            guard let id = item["id"] as? Int else { throw malformed }
            return item.merging(["balance":"0", "historical":historical.contains(id)]) { _, new in new }
        })
        let accounts = Dictionary(uniqueKeysWithValues: book.accounts.map { ($0.id, $0) })
        var quotes: [Int:[String:String]] = [:]
        for q in tables["transaction_quotes"] ?? [] {
            guard let id = q["transaction_id"] as? Int, let code = q["base"] as? String,
                  book.currencies.contains(code), let amount = q["amount"] as? String, decimal(amount) > 0,
                  quotes[id]?[code] == nil else { throw malformed }
            quotes[id, default: [:]][code] = amount
        }
        var sources: [Int:[LedgerRow.Source]] = [:]
        for record in tables["sources"] ?? [] {
            guard let id = record["transaction_id"] as? Int else { throw malformed }
            sources[id,default:[]].append(.init(source: record["source"] as? String))
        }
        var times = [Int:String]()
        var links: [Int:LedgerRow.WorkbookValue] = [:]
        for record in tables["cloud_rows"] ?? [] {
            guard let id = record["transaction_id"] as? Int, let raw = record["cells"] as? String,
                  let cells = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String], cells.count == 13
            else { throw malformed }
            let amount = abs(decimal(cells[6])), quote = abs(decimal(cells[5]))
            guard amount != 0, quote != 0 else { throw malformed }
            times[id] = cells[1]
            links[id] = .init(date: cells[0], amount: amount.stringForBook(cells[7]),
                              currency: cells[7], quote: quote.stringForBook("USDT"),
                              estimated: cells[12].contains("approx"))
            sources[id,default:[]].append(.init(source: "Monthly Ledger"))
        }
        let transactions = tables["transactions"] ?? []
        var rows: [LedgerRow]
        if serverRows {
            rows = try transactions.map { try Self.row($0, accounts: accounts) }
        } else {
            // Backups from other writers may contain additional Codable
            // attributes. Keep the original importer's complete field set.
            rows = try decoded(transactions.map { original in
                var item = original
                guard let id = item["account_id"] as? Int, let account = accounts[id] else { throw malformed }
                item["account_name"] = account.name
                item["account_currency"] = account.currency
                if let other = item["to_account_id"] as? Int {
                    guard let target = accounts[other], target.id != id else { throw malformed }
                    item["to_account_name"] = target.name
                    item["to_currency"] = target.currency
                }
                return item
            })
        }
        let ids = Set(rows.map(\.id))
        guard Set(quotes.keys).isSubset(of: ids), Set(sources.keys).isSubset(of: ids) else { throw malformed }
        var entries: [String: Decimal] = [:]
        for e in tables["entries"] ?? [] {
            guard let tx = e["transaction_id"] as? Int, let a = e["account_id"] as? Int,
                  let role = e["role"] as? String, let value = e["amount"] as? String,
                  let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) else { throw malformed }
            let key = "\(tx)/\(a)/\(role)"
            guard entries[key] == nil else { throw malformed }
            entries[key] = amount
        }
        var validDates = Set<String>()
        for i in rows.indices {
            let row = rows[i]
            guard book.currencies.contains(row.currency),
                  !validDates.insert(row.date).inserted || BookDate.parse(row.date) != nil,
                  ["expense","income","transfer","refund","adjustment"].contains(row.kind),
                  decimal(row.amount) != 0, (row.kind == "transfer") == (row.to_account_id != nil),
                  row.refund_of.map({ ids.contains($0) || ($0 > 0 && $0 <= (patchCount ?? 0)) }) ?? true else { throw malformed }
            for entry in Self.postings(row) {
                guard let a = entry["account_id"] as? Int, let role = entry["role"] as? String,
                      let amount = entry["amount"] as? String,
                      entries.removeValue(forKey: "\(row.id)/\(a)/\(role)") == decimal(amount) else { throw malformed }
            }
            rows[i].workbook = links[row.id]
            rows[i].serverTime = times[row.id]
            rows[i].sources = sources[row.id]
            rows[i].manualAmounts = quotes[row.id]
        }
        guard entries.isEmpty else { throw malformed }
        book.rows = rows
        if patchCount != nil { book.prepareRows(rateKey: rateKey) }
        else { book.restoreDerivedFields(month: month, rateKey: rateKey) }
        return book
    }

    // Read the persisted transaction fields directly. No intermediate copy
    // of the entire table as JSON with two extra account strings per row.
    private static func row(_ item: Record, accounts: [Int:LedgerAccount]) throws -> LedgerRow {
        func optional<T>(_ key: String) throws -> T? {
            guard let value = item[key], !(value is NSNull) else { return nil }
            guard let decoded = value as? T else { throw malformed }
            return decoded
        }
        guard let id = item["id"] as? Int, let kind = item["kind"] as? String,
              let date = item["date"] as? String, let accountID = item["account_id"] as? Int,
              let account = accounts[accountID], let merchant = item["merchant"] as? String,
              let amount = item["amount"] as? String, let currency = item["currency"] as? String,
              let category = item["category"] as? String, let note = item["note"] as? String,
              let settlement = item["settlement_amount"] as? String, let fee = item["fee"] as? String
        else { throw malformed }
        var row = try LedgerRow(id: id, kind: kind, date: date, account_name: account.name, merchant: merchant,
            amount: amount, currency: currency, category: category, note: note, settlement_amount: settlement,
            fee: fee, account_currency: account.currency, account_id: accountID,
            to_account_id: optional("to_account_id"), refund_of: optional("refund_of"))
        row.to_amount = try optional("to_amount")
        if let other = row.to_account_id {
            guard let target = accounts[other], target.id != accountID else { throw malformed }
            row.to_account_name = target.name
            row.to_currency = target.currency
        }
        return row
    }

    // Match the desktop's persisted decimal spelling. Its edit detector compares
    // the original strings before deciding whether to invalidate manual quotes.
    private static func exact(_ value: String, _ currency: String) -> String {
        let digits = BookCurrency.digits(currency)
        let parts = decimal(value).stringForBook(currency).split(separator: ".", omittingEmptySubsequences: false)
        if digits == 0 { return String(parts[0]) }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let padded = String(parts[0]) + "." + fraction + String(repeating: "0", count: max(0,digits-fraction.count))
        return currency == "USDT" && padded.hasSuffix("00") ? String(padded.dropLast(2)) : padded
    }

    private static func postings(_ row: LedgerRow) -> [Record] {
        let debit = row.kind == "expense" || row.kind == "transfer"
        var entries: [Record] = [["transaction_id":row.id,"account_id":row.account_id,"role":"main",
                                  "amount": (debit ? "-" : "") + exact(row.settlement_amount, row.account_currency)]]
        if let to = row.to_account_id, let value = row.to_amount {
            entries.append(["transaction_id":row.id,"account_id":to,"role":"target","amount":exact(value, row.to_currency ?? row.account_currency)])
            if decimal(row.fee) != 0 {
                entries.append(["transaction_id":row.id,"account_id":row.account_id,"role":"fee","amount":"-" + exact(row.fee, row.account_currency)])
            }
        }
        return entries
    }

    private static func transaction(_ row: LedgerRow) -> Record {
        var result: Record = ["id":row.id, "kind":row.kind, "date":row.date, "account_id":row.account_id,
            "amount":exact(row.amount, row.currency), "currency":row.currency, "merchant":row.merchant, "category":row.category,
            "note":row.note, "settlement_amount":exact(row.settlement_amount, row.account_currency), "fee":exact(row.fee, row.account_currency)]
        result["to_account_id"] = row.to_account_id as Any? ?? NSNull()
        result["to_amount"] = row.to_amount.map { exact($0, row.to_currency ?? row.account_currency) } as Any? ?? NSNull()
        result["refund_of"] = row.refund_of as Any? ?? NSNull()
        return result
    }

    // Use the same cloud_rows identity as the desktop, including occurrence counts
    // for genuinely identical purchases. Changes to old source rows require review.
    mutating func appendMonthly(_ records: [(line: Int, cells: [String])], month: String,
                                digest: String, selectedMonth: String) throws -> (data: Data, added: Int, duplicate: Int, possible: Int) {
        var book = try state(month: selectedMonth)
        var remaining = (tables["cloud_rows"] ?? []).filter { $0["month"] as? String == month }
        var pending: [(Int,[String],String)] = []
        for (line,cells) in records {
            let key = String(decoding: try ArchiveJSON.bytes(cells), as: UTF8.self)
            if let index = remaining.firstIndex(where: { $0["cells"] as? String == key }) {
                remaining.remove(at: index)
            } else { pending.append((line,cells,key)) }
        }
        guard remaining.isEmpty else { throw BookError("Entries already imported for this month were modified or removed. Please check the original monthly sheet on your Mac first; the phone will not overwrite existing entries.") }
        var possible = 0
        for (line,cells,key) in pending {
            let code = cells[7], value = decimal(cells[6])
            let kind = value > 0 ? "expense" : cells[3] == "Income" ? "income" : "refund"
            let amount = abs(value).stringForBook(code)
            if book.rows.contains(where: { $0.date == cells[0] && $0.kind == kind && $0.currency == code &&
                decimal($0.amount) == abs(value) && merchantKey($0.merchant) == merchantKey(cells[2]) && $0.workbook == nil }) { possible += 1 }
            var account: LedgerAccount?
            if let link = (tables["cloud_accounts"] ?? []).first(where: { $0["currency"] as? String == code }),
               let id = link["account_id"] as? Int { account = book.accounts.first { $0.id == id && $0.currency == code } }
            if account == nil {
                var name = "\(code) Historical Ledger", suffix = 2
                while book.accounts.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    name = "\(code) Historical Ledger \(suffix)"; suffix += 1
                }
                try book.createAccount(["name":name,"currency":code,"kind":"other"])
                book.accounts[book.accounts.count-1].historical = true
                account = book.accounts.last
                tables["cloud_accounts",default:[]].append(["currency":code,"account_id":account!.id])
            }
            guard let account, cells[0] >= account.opening_date else { throw BookError("An entry date is earlier than the historical account's opening date.") }
            let id = max(book.highWater?["transactions"] ?? 0, book.rows.map(\.id).max() ?? 0) + 1
            var row = LedgerRow(id:id,kind:kind,date:cells[0],account_name:account.name,merchant:cells[2],amount:amount,
                                currency:code,category:cells[3].isEmpty ? "Uncategorized" : cells[3],note:cells[12],
                                settlement_amount:amount,fee:"0",account_currency:code,account_id:account.id)
            row.workbook = .init(date:cells[0],amount:amount,currency:code,quote:abs(decimal(cells[5])).stringForBook("USDT"),estimated:cells[12].contains("approx"))
            row.sources = [.init(source:"Monthly Ledger")]
            book.rows.append(row)
            tables["cloud_rows",default:[]].append(["transaction_id":id,"month":month,"lineno":line,"cells":key,"edited":0])
        }
        tables["cloud_files",default:[]].removeAll { $0["month"] as? String == month }
        tables["cloud_files",default:[]].append(["month":month,"digest":digest])
        book.restoreDerivedFields(month: selectedMonth)
        let data = try encode(book)
        _ = try DriveCodec(data: data).state(month: selectedMonth)
        return (data,pending.count,records.count-pending.count,possible)
    }

    mutating func encode(_ book: BookState) throws -> Data {
        guard book.revision == checksum else { throw BookError("The ledger version has changed; please refresh and retry.") }
        var output = tables
        var seq = sequence
        output["settings"] = [["key":"base", "value":book.base]]
        output["accounts"] = book.accounts.map { a -> Record in
            ["id":a.id,"name":a.name,"kind":a.kind,"currency":a.currency,
             "opening_balance":Self.exact(a.opening_balance,a.currency),"opening_date":a.opening_date]
        }
        output["rates"] = try (book.rates ?? []).sorted { ($0.id ?? 0) < ($1.id ?? 0) }.map { q -> Record in
            guard let id = q.id else { throw malformed }
            return ["id":id,"date":q.date,"currency":q.currency,"base":q.base,"rate":q.rate]
        }
        var rules = tables["rules"] ?? []
        for rule in book.rules ?? [] {
            let key = merchantKey(rule.merchant)
            if let i = rules.firstIndex(where: { ($0["normalized"] as? String) == key || ($0["merchant"] as? String) == rule.merchant }) {
                rules[i]["category"] = rule.category
                rules[i]["merchant"] = rule.merchant
            } else {
                let id = max(seq["rules"] ?? 0, rules.compactMap { $0["id"] as? Int }.max() ?? 0) + 1
                rules.append(["id":id,"merchant":rule.merchant,"category":rule.category,"normalized":key])
            }
        }
        output["rules"] = rules
        let ordered = book.rows.sorted { $0.id < $1.id }
        let current = Set(ordered.map(\.id))
        let original = tables["transactions"] ?? []
        var previous: [Int:Record] = [:]
        for record in original { if let id = record["id"] as? Int { previous[id] = record } }
        let updated = ordered.map(Self.transaction)
        var changed: Set<Int> = []
        for record in updated {
            guard let id = record["id"] as? Int else { throw malformed }
            if let old = previous[id], !NSDictionary(dictionary: old).isEqual(to: record) { changed.insert(id) }
        }
        for link in (tables["sources"] ?? []) + (tables["cloud_rows"] ?? []) {
            guard let id = link["transaction_id"] as? Int, current.contains(id) else {
                throw BookError("This entry is linked to an original monthly sheet or import record; please check its source on your Mac before handling it.")
            }
        }
        output["cloud_rows"] = (tables["cloud_rows"] ?? []).map { link in
            var item = link
            if let id = link["transaction_id"] as? Int, changed.contains(id) { item["edited"] = 1 }
            return item
        }
        output["transactions"] = updated
        output["entries"] = ordered.flatMap(Self.postings)
        var amounts: [Record] = []
        for row in ordered {
            for (base, amount) in (row.manualAmounts ?? [:]).sorted(by: { $0.key < $1.key }) {
                amounts.append(["transaction_id":row.id,"base":base,"amount":Self.exact(amount,base)])
            }
        }
        output["transaction_quotes"] = amounts
        let added = current.subtracting(previous.keys).sorted()
        let removed = Set(previous.keys).subtracting(current).sorted()
        let auditID = max(seq["audit_log"] ?? 0, (tables["audit_log"] ?? []).compactMap { $0["id"] as? Int }.max() ?? 0) + 1
        let action = !added.isEmpty ? "Add Entry" : !removed.isEmpty ? "Delete Entry" : !changed.isEmpty ? "Edit Entry" :
            book.base != tables["settings"]?.first?["value"] as? String ? "Change Base Currency" :
            (output["accounts"]?.count != tables["accounts"]?.count ? "Add Account" : "Save Rate")
        let time = String(Date().ISO8601Format().prefix(19)).replacingOccurrences(of: "T", with: " ")
        let detail: Record = ["device":"iPhone","base":book.base,"added":added,"changed":changed.sorted(),"removed":removed]
        output["audit_log", default: []].append(["id":auditID,"created_at":time,"action":action,
                                                  "detail":String(decoding: try ArchiveJSON.bytes(detail), as: UTF8.self)])
        for name in ["accounts","rates","transactions","rules","audit_log"] {
            let maximum = (output[name] ?? []).compactMap { $0["id"] as? Int }.max() ?? 0
            if maximum > 0 { seq[name] = max(seq[name] ?? 0, maximum) }
        }
        let payload: Record = ["format":"shizhang/1","sequence":seq,"tables":output]
        let digest = try ArchiveJSON.hash(ArchiveJSON.bytes(payload))
        let raw = try ArchiveJSON.bytes(["payload":payload,"sha256":digest])
        guard raw.count <= 128 * 1024 * 1024 else { throw BookError("The ledger exceeds 128 MiB.") }
        validatedRates = nil
        tables = output
        sequence = seq
        checksum = digest
        return raw
    }
}

// A full download anchors the optional SID manifest to a verified shizhang/1
// payload. A delta can only be applied to that exact server snapshot. The
// encrypted cache keeps one 32-byte commitment per row in transaction-ID order.
extension DriveCodec {
    private struct Anchor: Codable {
        var version, revision, rates, digest, schema: String
        var leaves: Data
    }

    private static func schemaDigest(_ meta: Record) throws -> String {
        try ArchiveJSON.hash(ArchiveJSON.bytes(["accounts", "cloud_accounts", "settings"].map { key -> Any in
            guard let value = meta[key] else { throw malformed }
            return value
        }))
    }

    private static func committed(_ meta: Record, leaves: Data, digest: String) throws -> Anchor {
        guard let count = meta["count"] as? Int, count == leaves.count / 32,
              let version = meta["version"] as? String, !version.isEmpty,
              let revision = meta["revision"] as? String, revision.utf8.count == 64,
              let rates = meta["rates"] as? String, rates.utf8.count == 64 else { throw malformed }
        var bytes = try ArchiveJSON.bytes(meta)
        bytes.append(leaves)
        guard ArchiveJSON.hash(bytes) == digest else { throw malformed }
        return Anchor(version:version, revision:revision, rates:rates, digest:digest,
                      schema:try schemaDigest(meta), leaves:leaves)
    }

    private static func checkedSID(_ value: Any?) throws -> String {
        guard let sid = value as? String, sid.utf8.count == 16,
              sid.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw malformed }
        return sid
    }

    /// The server appends the manifest after an already canonical shizhang/1
    /// archive. Parse just the exact bytes covered by the payload hash. The
    /// version also binds the original envelope before the extra fields.
    private static func published(_ data: Data, version: String) throws -> (Record, Data)? {
        let prefix = Data(#"{"payload":"#.utf8)
        let boundary = Data(#","sha256":""#.utf8)
        let suffix = Data(#"","sync":"#.utf8)
        guard version.utf8.count == 16, data.starts(with: prefix),
              let end = data.range(of: boundary) else { return nil }
        let afterHash = end.upperBound + 64
        guard data.endIndex >= afterHash + suffix.count,
              data[afterHash...].starts(with: suffix) else { return nil }
        var original = SHA256()
        original.update(data: data[..<(afterHash+1)])
        original.update(data: Data([125]))
        let stamp = original.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        guard stamp == version else { throw malformed }
        let payload = data[data.startIndex+prefix.count..<end.lowerBound]
        var tail = Data([123])
        tail.append(data[(end.lowerBound+1)...])
        guard var envelope = try JSONSerialization.jsonObject(with: tail) as? Record,
              envelope["payload"] == nil, envelope["delta"] == nil, envelope["sync"] is Record,
              let body = try JSONSerialization.jsonObject(with: payload) as? Record else { throw malformed }
        envelope["payload"] = body
        return (envelope, payload)
    }

    static func serverSnapshot(data: Data, version: String, month: String, previous: BookState?,
                               syncData: Data?, restoredRates: [BookRate]?, receiptsVersion: String? = nil) throws
        -> (state: BookState, syncData: Data?, incremental: Bool) {
        guard data.count <= 128 * 1024 * 1024 else { throw malformed }
        let canonical = restoredRates == nil ? try published(data, version: version) : nil
        guard let envelope = try canonical?.0 ?? (JSONSerialization.jsonObject(with: data) as? Record) else { throw malformed }
        if let delta = envelope["delta"] as? Record {
            guard let previous, let syncData, restoredRates == nil,
                  let meta = delta["meta"] as? Record,
                  receiptsVersion == nil || meta["receipts"] as? String == receiptsVersion,
                  let checksum = envelope["sha256"] as? String, try ArchiveJSON.hash(ArchiveJSON.bytes(delta)) == checksum
            else { throw malformed }
            let anchor = try JSONDecoder().decode(Anchor.self, from: syncData)
            let (state, updated) = try apply(delta, version:version, month:month, previous:previous, anchor:anchor)
            return (state, updated, true)
        }
        let codec = try DriveCodec(envelope: envelope, restoredRates: restoredRates, payloadBytes: canonical?.1)
        guard let sync = envelope["sync"] as? Record else { return (try codec.state(month: month), nil, false) }
        var book = try codec.state(month: month, serverRows: true, rateKey: codec.ratesDigest)
        let tables = codec.tables
        guard let meta = sync["meta"] as? Record, let digest = sync["digest"] as? String,
              receiptsVersion == nil || meta["receipts"] as? String == receiptsVersion,
              meta["version"] as? String == version, meta["revision"] as? String == codec.checksum,
              meta["sequence"] as? [String:Int] == codec.sequence,
              let sids = sync["sids"] as? [String], sids.count == book.rows.count, Set(sids).count == sids.count,
              let links = sync["links"] as? [String:Int], Set(links.keys).isSubset(of: Set(sids)),
              let rates = meta["rates"] as? String, codec.ratesDigest == rates,
              let txs = tables["transactions"], let details = tables["cloud_rows"], details.count == txs.count
        else { throw malformed }
        for name in ["settings", "accounts", "cloud_accounts"] {
            guard let original = tables[name], let fields = meta[name] as? [Record],
                  try ArchiveJSON.bytes(original) == ArchiveJSON.bytes(fields) else { throw malformed }
        }
        var posts = [Int:[Record]]()
        for var entry in tables["entries"] ?? [] {
            guard let id = entry.removeValue(forKey:"transaction_id") as? Int else { throw malformed }
            posts[id, default:[]].append(entry)
        }
        var hasher = ArchiveJSON.RowHasher()
        var leaves = Data(capacity: sids.count * 32)
        for i in txs.indices {
            var tx = txs[i]
            guard tx.removeValue(forKey:"id") as? Int == i+1, details[i]["transaction_id"] as? Int == i+1,
                  let cells = details[i]["cells"] as? String, let entries = posts[i+1] else { throw malformed }
            let sid = try checkedSID(sids[i])
            let parent = tx.removeValue(forKey:"refund_of") as? Int
            if let parent, !(1...max(1,sids.count)).contains(parent) { throw malformed }
            let count = links[sid] ?? 0
            guard count >= 0 else { throw malformed }
            leaves.append(contentsOf: try hasher.hash(sid, parent.map { sids[$0-1] }, tx, entries, cells, count))
        }
        for i in book.rows.indices {
            let id = book.rows[i].id
            guard id > 0, id <= sids.count else { throw malformed }
            let sid = sids[id-1]
            book.rows[i].sid = .text(sid)
            book.rows[i].receiptCount = links[sid] ?? 0
        }
        let anchor = try committed(meta, leaves:leaves, digest:digest)
        try validateRefunds(book.rows)
        return (book, try JSONEncoder().encode(anchor), false)
    }

    private static func validateRefunds(_ rows: [LedgerRow]) throws {
        let linked = rows.filter { $0.refund_of != nil }
        if linked.isEmpty { return }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var totals = [Int:Decimal]()
        for row in linked {
            guard let id = row.refund_of, let sale = byID[id], row.kind == "refund",
                  sale.kind == "expense", row.date >= sale.date, row.currency == sale.currency,
                  row.account_id == sale.account_id, row.category == sale.category else { throw malformed }
            totals[id, default: 0] += abs(decimal(row.amount))
            guard totals[id]! <= abs(decimal(sale.amount)) else { throw malformed }
        }
    }

    private static func serverRates(_ delta: Record, previous: BookState, anchor: Anchor,
                                    current: Anchor, sequence: [String:Int]) throws -> [BookRate] {
        var rates = previous.rates ?? []
        if current.rates == anchor.rates {
            guard delta["rates_append"] == nil else { throw malformed }
            return rates
        }
        let prefix = rates.count
        guard let added = delta["rates_append"] as? [Record], (1...2048).contains(added.count),
              sequence["rates"] == prefix + added.count else { throw malformed }
        var dates = Set<String>()
        for record in added {
            guard record.count == 5, let id = record["id"] as? Int, id == rates.count+1,
                  let date = record["date"] as? String, !dates.insert(date).inserted || BookDate.parse(date) != nil,
                  let currency = record["currency"] as? String, let base = record["base"] as? String, currency != base,
                  let value = record["rate"] as? String, decimal(value) > 0 else { throw malformed }
            if let prior = rates.last {
                guard (prior.date, prior.currency, prior.base) < (date, currency, base) else { throw malformed }
            }
            rates.append(BookRate(date: date, currency: currency, base: base, rate: value, id: id))
        }
        try ArchiveJSON.verifyRates(rates, prefix: prefix, previous: anchor.rates, expected: current.rates)
        return rates
    }

    private static func apply(_ delta: Record, version: String, month: String, previous: BookState,
                              anchor: Anchor) throws -> (BookState, Data?) {
        guard let meta = delta["meta"] as? Record, let digest = delta["digest"] as? String,
              let count = meta["count"] as? Int, (0...1_000_000).contains(count),
              let changes = delta["changed"] as? [[Any]], changes.count <= 256,
              let removed = delta["deleted"] as? [String], Set(removed).count == removed.count,
              removed.count <= 256, anchor.leaves.count == previous.rows.count * 32,
              delta["base"] as? String == anchor.version, delta["base_hash"] as? String == anchor.digest,
              previous.revision == anchor.revision, meta["version"] as? String == version,
              try schemaDigest(meta) == anchor.schema,
              let sequence = meta["sequence"] as? [String:Int],
              sequence.allSatisfy({ keys.contains($0.key) && (0..<Int.max-1).contains($0.value) })
        else { throw malformed }
        // IDs are dense within this verified snapshot. Remap only integers,
        // never copy every LedgerRow into a hash table or re-sort the ledger.
        var oldIDs = [String](repeating: "", count: previous.rows.count + 1)
        var numbers = [String:Int](minimumCapacity: max(count, previous.rows.count))
        for row in previous.rows {
            guard case .text(let sid) = row.sid, !sid.isEmpty,
                  row.id > 0, row.id < oldIDs.count, oldIDs[row.id].isEmpty,
                  numbers.updateValue(row.id, forKey:sid) == nil else { throw malformed }
            oldIDs[row.id] = sid
        }
        var skip = Set(removed)
        for sid in removed {
            guard numbers.removeValue(forKey:sid) != nil else { throw malformed }
        }
        var slots = [Int:String](), leaves = [Int:Data]()
        for change in changes {
            guard change.count == 7, let id = change[0] as? Int, id > 0, id <= count else { throw malformed }
            let sid = try checkedSID(change[1])
            guard slots.updateValue(sid, forKey:id) == nil, skip.insert(sid).inserted else { throw malformed }
            numbers[sid] = id
            leaves[id] = Data(SHA256.hash(data: try ArchiveJSON.bytes(Array(change.dropFirst()))))
        }
        guard numbers.count == count else { throw malformed }
        var commitments = Data(capacity: count * 32)
        var oldID = 1, runStart = 1
        // Append contiguous spans of unchanged leaves at once. No per-row
        // Data slices for a one-line edit, append or delete.
        func flushRun() {
            if runStart < oldID { commitments.append(anchor.leaves[((runStart-1)*32)..<((oldID-1)*32)]) }
            runStart = oldID
        }
        for offset in 0..<count {
            let id = offset + 1
            if let leaf = leaves[id] {
                flushRun()
                commitments.append(leaf)
                continue
            }
            if oldID < oldIDs.count, skip.contains(oldIDs[oldID]) {
                flushRun()
                while oldID < oldIDs.count, skip.contains(oldIDs[oldID]) { oldID += 1 }
                runStart = oldID
            }
            guard oldID < oldIDs.count else { throw malformed }
            if oldID != id { numbers[oldIDs[oldID]] = id }
            oldID += 1
        }
        flushRun()
        guard oldIDs[oldID...].allSatisfy({ skip.contains($0) }) else { throw malformed }
        let current = try committed(meta, leaves:commitments, digest:digest)
        let rates = try serverRates(delta, previous: previous, anchor: anchor, current: current, sequence: sequence)
        var tables = Dictionary(uniqueKeysWithValues: keys.map { ($0, [Record]()) })
        for key in ["settings", "accounts", "cloud_accounts"] {
            guard let list = meta[key] as? [Record] else { throw malformed }
            tables[key] = list
        }
        var receiptCounts = [Int:Int]()
        for change in changes {
            guard let id = change[0] as? Int, var tx = change[3] as? Record,
                  let postings = change[4] as? [Record], let cells = change[5] as? String,
                  let n = change[6] as? Int, n >= 0 else { throw malformed }
            tx["id"] = id
            if !(change[2] is NSNull) {
                guard let parent = numbers[try checkedSID(change[2])] else { throw malformed }
                tx["refund_of"] = parent
            } else { tx["refund_of"] = NSNull() }
            tables["transactions"]!.append(tx)
            tables["cloud_rows"]!.append(["transaction_id":id, "cells":cells])
            for var posting in postings {
                posting["transaction_id"] = id
                tables["entries"]!.append(posting)
            }
            receiptCounts[id] = n
        }
        let codec = DriveCodec(validated:tables, sequence:sequence, revision:current.revision, rates:rates)
        let patch = try codec.state(month: month, serverRows: true, patchCount: count, rateKey: current.rates)
        // Both inputs are sorted by date and then descending ID. The
        // protocol preserves the relative order of all unchanged records.
        var merged = [LedgerRow]()
        merged.reserveCapacity(count)
        var next = 0
        let start = month + "-01"
        // Prior reports contain numeric IDs as well as amounts. Any change
        // to an earlier row, even just a shifted ID, invalidates their reuse.
        var earlierRowsUnchanged = patch.rows.last.map { $0.date >= start } ?? true
        func appendChange() throws {
            var row = patch.rows[next]
            guard let sid = slots[row.id], let receipts = receiptCounts[row.id] else { throw malformed }
            row.sid = .text(sid)
            row.receiptCount = receipts
            merged.append(row)
            next += 1
        }
        for var row in previous.rows {
            let sid = oldIDs[row.id]
            if skip.contains(sid) {
                if row.date < start { earlierRowsUnchanged = false }
                continue
            }
            guard let id = numbers[sid] else { throw malformed }
            if id != row.id && row.date < start { earlierRowsUnchanged = false }
            row.id = id
            if let parent = row.refund_of {
                guard parent > 0, parent < oldIDs.count, let remapped = numbers[oldIDs[parent]] else { throw malformed }
                row.refund_of = remapped
            }
            while next < patch.rows.count, BookState.newer(patch.rows[next], row) { try appendChange() }
            merged.append(row)
        }
        while next < patch.rows.count { try appendChange() }
        guard merged.count == count else { throw malformed }
        try validateRefunds(merged)
        var book = previous
        book.revision = current.revision
        book.highWater = sequence
        book.rows = merged
        if current.rates != anchor.rates {
            book.rates = rates
            book.restoreDerivedFields(month: month, rateKey: current.rates)
        } else {
            book.refreshServerTotals(month: month, earlierRowsUnchanged: earlierRowsUnchanged)
        }
        return (book, try JSONEncoder().encode(current))
    }

    private init(validated: Tables, sequence: [String:Int], revision: String, rates: [BookRate]) {
        self.tables = validated
        self.sequence = sequence
        checksum = revision
        validatedRates = rates
    }
}
