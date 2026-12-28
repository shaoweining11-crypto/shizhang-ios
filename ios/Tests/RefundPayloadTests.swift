import Foundation

@main struct RefundPayloadTests {
    static func main() throws {
        let date = "2026-12-20"
        var book = BookState.empty()
        try book.createAccount(["name": "Test Account", "currency": "CNY"])
        try book.put(["date": date, "account_id": 1, "kind": "expense", "merchant": "Test Merchant",
                      "category": "Dining", "amount": "35"])
        let parent = book.rows[0].id
        var refund: [String: Any] = ["kind": "refund", "amount": "7.25", "date": date,
                                     "category": "Dining", "currency": "CNY", "merchant": "Test Merchant"]
        func wire(_ item: [String: Any], index: ServerSession.Index? = nil) throws -> [String: Any] {
            try ServerSession.entryPayload(item, time: "11:20", book: book, index: index, version: "v1")
        }
        func reject(_ block: () throws -> Void) {
            do { try block(); fatalError("invalid entry accepted") }
            catch is BookError {} catch { fatalError("unexpected error: \\(error)") }
        }
        let unlinked = try wire(refund)
        precondition(unlinked["refund_of"] == nil)
        refund["refund_of"] = parent
        refund["note"] = "Original Note"
        let legacy = try wire(refund)
        precondition(legacy["refund_of"] == nil)
        precondition((legacy["notes"] as? String)?.contains("Original Note") == true)
        let raw = """
        {"version":"v1","count":1,"entries":{"1":{"month":"2026-12","csv_file":"test.csv","csv_line":2,
        "time":"11:00","date":"2026-12-20","merchant":"Test Merchant","total":35,"occurrence":1,"sid":"stable-42"}}}
        """
        let index = try JSONDecoder().decode(ServerSession.Index.self, from: Data(raw.utf8))
        let linked = try wire(refund, index: index)
        precondition(linked["refund_of"] as? String == "stable-42")
        let stale = ServerSession.Index(version: "v2", count: 1, entries: index.entries)
        reject { _ = try wire(refund, index: stale) }
        book.rows[0].sid = .number(987)
        reject { _ = try wire(refund, index: index) }
        refund["id"] = 8
        refund["note"] = "Partial Refund, Original Note"
        refund["category"] = "Income"
        let edited = try wire(refund)
        precondition(edited["refund_of"] as? Int == 987 && edited["notes"] as? String == "Partial Refund, Original Note")
        refund["refund_of"] = 999
        reject { _ = try wire(refund) }
        refund["refund_of"] = nil
        refund["id"] = nil
        for kind in ["income", "expense"] {
            var item = refund
            item["kind"] = kind
            item["category"] = kind == "income" ? "Income" : "Dining"
            item["note"] = "Original Note"
            let payload = try wire(item)
            precondition(payload["kind"] as? String == kind && payload["refund_of"] == nil)
            precondition(payload["notes"] as? String == "Original Note")
            precondition((payload["total"] as? NSDecimalNumber)?.decimalValue == (kind == "expense" ? 7.25 : -7.25))
        }
        var row = book.rows[0]
        row.kind = "refund"
        row.amount = "7.25"
        var income = row
        income.kind = "income"
        precondition(!ServerSession.confirmed(refund, before: [], after: [income]))
        precondition(!ServerSession.confirmed(refund, before: [row], after: [row]))
        precondition(!ServerSession.confirmed(refund, before: [], after: [row, row]))
        precondition(ServerSession.confirmed(refund, before: [income], after: [income, row]))
        let session = try ServerSession(address: "https://test.invalid", token: String(repeating: "x", count: 43))
        for status in [500, 503, 408, 200] {
            do {
                _ = try session.checkedPostResponse(Data("rebuild failed".utf8), status: status)
                fatalError("ambiguous write treated as success")
            } catch is ServerSession.UnconfirmedWrite {}
        }
        reject { _ = try session.checkedPostResponse(Data(), status: 400) }
        let cases = [unlinked, legacy, linked, edited]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: cases))
    }
}
