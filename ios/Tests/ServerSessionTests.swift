import Foundation

// Offline fixtures for the CSV service. No saved credentials or network access.
@main struct ServerSessionTests {
    static func main() throws {
        func reject(_ label: String, _ body: () throws -> Void) throws {
            do { try body() } catch is BookError { return }
            throw BookError("Unexpected acceptance: " + label)
        }
        let raw = """
        {"version":"v1","count":1,"entries":{"1":{
         "month":"2026-12","csv_file":"test.csv","csv_line":2,"time":"12:30",
         "date":"2026-12-19","merchant":"Test Merchant","total":-0.12345678,"occurrence":1}}}
        """
        let index = try JSONDecoder().decode(ServerSession.Index.self, from: Data(raw.utf8))
        var row = LedgerRow(id: 1, kind: "refund", date: "2026-12-19", account_name: "Test",
                            merchant: "Test Merchant", amount: "0.12345678", currency: "USDT", category: "Other",
                            note: "", settlement_amount: "0.12345678", fee: "0", account_currency: "USDT", account_id: 1)
        let original = try index.checkedEntry(for: row, version: "v1")
        row.kind = "income"
        _ = try index.checkedEntry(for: row, version: "v1")
        try reject("stale identical row") { _ = try index.checkedEntry(for: row, version: "v0") }
        row.amount = "0.12345679"
        try reject("one USDT unit") { _ = try index.checkedEntry(for: row, version: "v1") }
        row.kind = "expense"
        row.amount = "0.12345678"
        try reject("wrong direction") { _ = try index.checkedEntry(for: row, version: "v1") }
        for response in [#"{"ok":false}"#, #"{"ok":true,"status":"duplicate"}"#, #"{"ok":true,"status":"skipped"}"#, "{}"] {
            try reject(response) { _ = try ServerSession.Mutation.checked(Data(response.utf8)) }
        }
        let insertion = try ServerSession.Mutation.checked(Data(#"{"ok":true,"version":"v2","count":2}"#.utf8))
        let new = ServerSession.IndexEntry(month: original.month, csv_file: original.csv_file, csv_line: 3,
                                           date: original.date, time: original.time, merchant: "Another Merchant",
                                           total: original.total, occurrence: 1)
        let rebuilt = ServerSession.Index(version: "v2", count: 2, entries: ["1":new, "2":original])
        let id = try rebuilt.originalID(original, after: insertion, previousCount: 1)
        precondition(id == 2)
        for unsafeIndex in [
            ServerSession.Index(version: "v3", count: 2, entries: rebuilt.entries),
            ServerSession.Index(version: "v2", count: 2, entries: ["1":original, "2":original]),
            ServerSession.Index(version: "v2", count: 1, entries: ["1":original]),
            ServerSession.Index(version: "v2", count: 2, entries: ["1":new, "2":new])
        ] {
            try reject("ambiguous or stale rebuild") {
                _ = try unsafeIndex.originalID(original, after: insertion, previousCount: 1)
            }
        }
        let sid = ServerEntryID.text("1234567890abcdef")
        row.sid = sid
        row.serverTime = "12:30"
        row.receiptCount = 2
        var repeated = row
        repeated.id = 3
        repeated.sid = .text("2222222222222222")
        var older = row
        older.date = "2026-12-18"
        older.id = 4
        var newer = row
        newer.date = "2026-12-27"
        newer.id = 2
        let projected = ServerSession.Index.projected([newer, repeated, row, older], version: "v1")
        for candidate in [older, row, repeated, newer] {
            let entry = try projected.checkedEntry(for: candidate, version: "v1")
            precondition(entry.occurrence == (candidate.id == 3 ? 2 : 1))
            precondition(entry.sid == candidate.sid && entry.receipt_count == 2)
        }
        var stale = row
        stale.sid = repeated.sid
        try reject("projected stale SID") { _ = try projected.checkedEntry(for: stale, version: "v1") }
        try reject("projected stale version") { _ = try projected.checkedEntry(for: row, version: "v0") }
        for day in ["2026-12-01", "2026-12-18", "2026-12-19", "2026-12-20", "2026-12-28"] {
            let duplicate = projected.hasDuplicate(excluding: older.id, date: day, time: "12:30",
                                                   merchant: row.merchant, total: decimal(row.amount))
            precondition(duplicate == (day == "2026-12-19"))
        }
        let edit: [String: Any] = ["kind": "expense", "notes": "Note", "currency": row.currency,
            "total": NSDecimalNumber(string: "0.12345678"), "merchant": row.merchant,
            "date": row.date, "time": "10:00", "items": ""]
        let patch = try ServerSession.editPayload(edit, old: row, sid: sid, version: "v1")
        precondition(Set(patch.keys) == ["sid", "version", "kind", "notes"])
        precondition(patch["notes"] as? String == "Note" && patch["version"] as? String == "v1")
        let changed = edit.merging(["total": NSDecimalNumber(string: "0.12345679")]) { _, new in new }
        let updated = try ServerSession.editPayload(changed, old: row, sid: sid, version: "v1")
        precondition((updated["total"] as? NSDecimalNumber)?.stringValue == "0.12345679")
        try reject("mismatched stable ID") {
            _ = try ServerSession.editPayload(edit, old: row, sid: .number(7), version: "v1")
        }
        try reject("missing edit version") {
            _ = try ServerSession.editPayload(edit, old: row, sid: sid, version: "")
        }
        let editBook = BookState.empty()
        for (kind, amount) in [("adjustment", "-7"), ("adjustment", "7"), ("transfer", "9")] {
            let input: [String: Any] = ["id": 1, "kind": kind, "amount": amount, "currency": "CNY",
                "to_currency": "USD", "to_amount": "1", "fee": "0.25"]
            let wire = try ServerSession.entryPayload(input, time: "10:10", book: editBook)
            precondition((wire["total"] as? NSDecimalNumber)?.stringValue == amount)
            row.kind = kind
            row.currency = "CNY"
            row.amount = "7"
            let fields = try ServerSession.editPayload(wire, old: row, sid: sid, version: "v1")
            if amount == "-7" { precondition((fields["total"] as? NSDecimalNumber)?.intValue == -7) }
            if kind == "transfer" { precondition(fields["fee"] as? String == "0.25") }
        }
        let sample = try BookState.sample()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for choice in ["current", "midnight", "different-month", "old-cache"] {
            var fast = sample
            let month = choice == "different-month" ? sample.previousHomeMonth : sample.homeMonth
            if choice == "midnight" { fast.today = BookDate.key(Date().addingTimeInterval(-86400)) }
            if choice == "old-cache" { fast.report.fullBeforePrevious = nil }
            // A stale period makes accidental reuse observable even if the
            // comparable day falls after all of last month's transactions.
            if choice != "current" { fast.report.previous.totals.balance = "invalid" }
            var complete = fast
            fast.refreshServerTotals(month: month, earlierRowsUnchanged: true)
            complete.refreshServerTotals(month: month)
            let equal = try encoder.encode(fast) == encoder.encode(complete)
            precondition(equal, "Unexpected cached period for " + choice)
        }
        print("PASS: period reuse, midnight, month switch and older snapshots")
        print("PASS: signed adjustments and transfer edits")
        print("PASS: minimal PUT, precision, stable ID and version checks")
        print("PASS: exact signed totals, rejected writes, stale versions and renumbered CSV entries")
    }
}
