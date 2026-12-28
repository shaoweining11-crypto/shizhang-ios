import Foundation

@main struct PaymentTests {
    static func main() throws {
        let card = "CMB 1234"
        let note = "Lunch, AA · [screenshot:abc]"
        let marker = try PaymentMethod.encode(card, note: note)
        for text in ["", note, marker] {
            for method in ["", PaymentMethod.cash, card] {
                let stored = try PaymentMethod.encode(method, note: text)
                let parsed = PaymentMethod.decode(stored)
                precondition(parsed.name == method && parsed.note == text)
            }
        }
        let synced = [card, "Cash", "Alipay"]
        let visible = PaymentMethod.visibleCustomNames(synced)
        precondition([PaymentMethod.cash] + visible == ["Cash", card, "Alipay"])
        precondition(PaymentMethod.preservingCash(in: visible, original: synced) == synced)
        precondition(PaymentMethod.preservingCash(in: ["Alipay"], original: synced) == ["Alipay", "Cash"])
        precondition(PaymentMethod.preservingCash(in: [card], original: []) == [card])
        let legacy = "[Shizhang payment: Change] Lunch"
        let parsed = PaymentMethod.decode(legacy)
        precondition(parsed.name == "Change" && parsed.note == "Lunch")
        let encoded = try PaymentMethod.encode(parsed.name, note: parsed.note)
        precondition(encoded == legacy)
        for invalid in ["  ", "Cash", "Change", "None", "BANK", "1234 5678 9012", "a\nb", "a]b", String(repeating: "X", count: 33)] {
            precondition((try? PaymentMethod.checkedName(invalid, excluding: ["Bank"])) == nil)
        }
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let stage = Int(CommandLine.arguments[2])!
        let methods = [card, PaymentMethod.cash, ""]
        let book = stage == 0 ? BookState.empty() : try DriveCodec(data: Data(contentsOf: path)).state(month: "2026-12")
        if stage > 0 {
            precondition(book.rows.count == 1)
            let row = book.rows[0]
            precondition(row.payment.name == methods[stage-1] && row.payment.note == note)
            precondition(row.amount == "35.00" && row.category == "Dining" && row.currency == "CNY")
            if stage == methods.count { return }
        }
        let item: [String: Any] = ["kind": "expense", "date": "2026-12-01", "merchant": "Test Merchant",
                                   "amount": "35", "currency": "CNY", "category": "Dining",
                                   "note": try PaymentMethod.encode(methods[stage], note: note)]
        var payload = try ServerSession.entryPayload(item, time: "11:00", book: book)
        if stage > 0 {
            payload = try ServerSession.editPayload(payload, old: book.rows[0], sid: .text(CommandLine.arguments[3]), version: "test")
            precondition(Set(payload.keys) == ["sid", "version", "kind", "notes"])
        }
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: payload))
    }
}
