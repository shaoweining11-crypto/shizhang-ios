import Foundation

@main struct ReceiptTests {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            guard condition() else { throw NSError(domain: label, code: 1) }
            count += 1
        }
        func parse(_ text: String, confidence: Float = 1) -> ReceiptDraft {
            ReceiptParser.parse(text.components(separatedBy: "\n").map { ReceiptLine(text: $0, confidence: confidence) }, fingerprint: "fixture", today: "2026-12-17")
        }
        let paid = "Payment Successful\nMerchant: Pine Cafe\nTotal ¥28.50\nTransaction Time 2026-12-16 13:30:00\nOrder No. 202612161330001234"
        let good = parse(paid)
        try check(parse(paid.replacingOccurrences(of: "¥", with: "EUR ")).currency == "EUR", "Euro receipt")
        try check(parse(paid.replacingOccurrences(of: "¥28.50", with: "1.234 KWD")).amount == "1.234", "Three decimal receipt")
        try check(good.amount == "28.5" && good.currency == "CNY", "amount/currency")
        try check(good.date == "2026-12-16" && good.merchant == "Pine Cafe", "date/merchant")
        try check(good.canAutoSave && good.category == "Dining", "complete receipt")
        try check(parse(paid + "\nOriginal Price ¥38.50\nDiscount ¥10.00").amount == "28.5", "discount is not payment")
        try check(!parse(paid + "\nPayment Amount ¥58.50").canAutoSave, "ambiguous amounts")
        for status in ["Payment Failed", "Pending Payment", "Refund Successful", "Transfer Successful", "Cancelled", "Transaction Closed", "Unpaid"] {
            try check(!parse(paid.replacingOccurrences(of: "Payment Successful", with: status)).canAutoSave, status)
        }
        try check(!parse(paid, confidence: 0.7).canAutoSave, "low OCR confidence")
        try check(!parse(paid.replacingOccurrences(of: "¥", with: "$" )).canAutoSave, "ambiguous dollar")
        try check(parse(paid.replacingOccurrences(of: "¥", with: "S$" )).currency == "SGD", "SGD")
        try check(parse(paid.replacingOccurrences(of: "¥28.50", with: "USD 1,280.50")).amount == "1280.5", "thousands")
        for bad in ["¥1,23.45", "¥1,000,20", "¥28.50 USD", "USD 28.50 yuan"] {
            let draft = parse(paid.replacingOccurrences(of: "¥28.50", with: bad))
            try check(!draft.canAutoSave && draft.amount.isEmpty, "unsafe amount: \(bad)")
        }
        try check(!parse(paid.replacingOccurrences(of: "2026-12-16", with: "2026-١٢-١٦")).canAutoSave, "unrecognized date digits")
        try check(!parse(paid.replacingOccurrences(of: "2026-12-16", with: "2026-02-30")).canAutoSave, "invalid date")
        try check(!parse(paid.replacingOccurrences(of: "2026-12-16", with: "2027-01-01")).canAutoSave, "future date")
        try check(!parse(paid + "\nCreated 2026-12-15").canAutoSave, "multiple dates")
        try check(!parse("Order No. 20261216\nLast Digits 1234\n2026-12-16 10:30").canAutoSave, "numbers aren't payment")
        try check(parse("Payment Successful\nMerchant Name\nPine Cafe\nTotal\n¥28.50\n2026-12-16").canAutoSave, "split labels")
        try check(!parse(paid.replacingOccurrences(of: "28.50", with: "0.00")).canAutoSave, "zero amount")
        try check(!parse(paid.replacingOccurrences(of: "Merchant: Pine Cafe", with: "Other Text")).canAutoSave, "missing merchant")
        try check(parse(paid.replacingOccurrences(of: "¥28.50", with: "USDT 0.12345678")).amount == "0.12345678", "exact 8-place token")
        print("PASS \(count) receipt extraction and automatic-entry guard checks")
    }
}
