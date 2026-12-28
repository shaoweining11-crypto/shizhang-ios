import Foundation

/// The OCR model runs on device. Field extraction is deliberately conservative:
/// account numbers, discounts and pending orders must never become payments.
struct ReceiptLine: Sendable {
    var text: String
    var confidence: Float = 1
}

struct ReceiptDraft: Sendable, Equatable {
    var amount = ""
    var currency = ""
    var merchant = ""
    var date = ""
    var kind = "expense"
    var category = "Uncategorized"
    var fingerprint = ""
    var original: Data?
    var evidence = ""
    var warnings: [String] = []
    var canAutoSave = false
    var note: String { "Screenshot entry [screenshot:\(fingerprint)]" }
}

enum ReceiptParser {
    private static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
        }
    }

    static func parse(_ input: [ReceiptLine], fingerprint: String = "", today: String) -> ReceiptDraft {
        let lines = input.prefix(250).map { ReceiptLine(text: $0.text.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines), confidence: $0.confidence) }.filter { !$0.text.isEmpty }
        let text = lines.map(\.text).joined(separator: "\n")
        var result = ReceiptDraft(fingerprint: fingerprint, evidence: text)
        var warnings: [String] = []
        let blocked = ["payment failed", "payment failure", "transaction closed", "closed", "cancelled", "canceled", "pending payment", "pending", "awaiting payment", "unpaid", "not paid", "refund", "transfer", "repayment", "balance", "bill list", "transaction history"]
            .contains { text.localizedCaseInsensitiveContains($0) }
        let paidLines = lines.filter { line in
            ["payment successful", "payment completed", "transaction successful", "payment made", "successfully paid"].contains { line.text.localizedCaseInsensitiveContains($0) }
                || !matches(#"\bpaid\b"#, line.text).isEmpty
        }
        let paid = !paidLines.isEmpty
        if paidLines.count > 1 { warnings.append("The screenshot may contain multiple transactions; please check each one.") }
        if paidLines.contains(where: { $0.confidence < 0.9 }) { warnings.append("The payment status text needs checking.") }
        if blocked { warnings.append("Contains pending-payment, refund, transfer, or summary information; please check the transaction type and status.") }
        if !paid { warnings.append("No clear payment-success status found.") }
        if text.contains("Income") || text.localizedCaseInsensitiveContains("received") { result.kind = "income" }
        if result.kind == "income" { warnings.append("Income screenshots need manual review.") }

        struct Candidate { let amount: String; let currency: String; let score: Int; let confidence: Float }
        var candidates: [Candidate] = []
        let codes = BookCurrency.codes.sorted { $0.count > $1.count }.joined(separator: "|")
        let amountPattern = #"(?<![\d.,])(?:(\#(codes)|RMB|S\$|US\$|HK\$|€|£|¥|\$)\s*)?[-−+]?\s*([0-9]{1,3}(?:,[0-9]{3})+(?:\.[0-9]{1,8})?|[0-9]{1,14}(?:\.[0-9]{1,8})?)(?:\s*(yuan|\#(codes)))?(?![\d.]|,\d)"#
        func code(_ token: String) -> String {
            switch token.uppercased() {
            case "¥", "YUAN", "RMB", "CNY": return "CNY"
            case "S$", "SGD": return "SGD"
            case "US$", "USD": return "USD"
            case "€": return "EUR"
            case "£": return "GBP"
            case "HK$": return "HKD"
            default: return BookCurrency.names[token.uppercased()] == nil ? "" : token.uppercased()
            }
        }
        for (index, line) in lines.enumerated() {
            let value = line.text
            if ["discount", "original price", "markdown", "balance", "order no", "order number", "serial number", "phone number", "bank card", "last digits", "fee"].contains(where: { value.localizedCaseInsensitiveContains($0) }) { continue }
            let previous = index > 0 ? lines[index - 1].text : ""
            let label = ["amount paid", "paid amount", "payment amount", "amount received", "total", "grand total"]
                .contains { value.localizedCaseInsensitiveContains($0) || previous.localizedCaseInsensitiveCompare($0) == .orderedSame }
            let found = matches(amountPattern, value)
            if label && found.isEmpty && value.contains(where: \.isNumber) {
                warnings.append("The payment amount format is unclear; please check.")
            }
            for match in found {
                if !match[1].isEmpty, !match[3].isEmpty, code(match[1]) != code(match[3]) {
                    warnings.append("The currency markers before and after the amount disagree; please check.")
                    continue
                }
                let token = match[1].isEmpty ? match[3] : match[1]
                let raw = match[2].replacingOccurrences(of: ",", with: "")
                let hasSymbol = !token.isEmpty
                let standalone = value.replacingOccurrences(of: " ", with: "") == match[0].replacingOccurrences(of: " ", with: "")
                guard hasSymbol || label || (standalone && raw.contains(".")),
                      let amount = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), amount > 0,
                      amount < Decimal(100_000_000_000_000 as Int64) else { continue }
                let currency = code(token)
                let fraction = raw.split(separator: ".").dropFirst().first?.count ?? 0
                guard fraction <= BookCurrency.digits(currency) else { continue }
                candidates.append(Candidate(amount: NSDecimalNumber(decimal: amount).stringValue, currency: currency,
                                            score: (label ? 5 : 0) + (hasSymbol ? 3 : 0) + (standalone ? 2 : 0), confidence: line.confidence))
            }
        }
        candidates.sort { $0.score > $1.score }
        if let best = candidates.first {
            result.amount = best.amount
            result.currency = best.currency
            let ambiguous = candidates.contains { $0.score >= best.score - 1 && ($0.amount != best.amount || (!$0.currency.isEmpty && $0.currency != best.currency)) }
            if ambiguous { warnings.append("Multiple possible payment amounts were recognized.") }
            if best.confidence < 0.90 { warnings.append("The amount text is not clear enough.") }
        } else { warnings.append("No reliable amount recognized; please enter it manually.") }
        if result.currency.isEmpty { warnings.append("The currency is unclear; please choose one (a lone $ is not automatically USD).") }

        var dates: [String] = []
        for match in matches(#"(20[0-9]{2})[-/.](\d{1,2})[-/.](\d{1,2})"#, text) {
            guard let y = Int(match[1]), let m = Int(match[2]), let d = Int(match[3]) else {
                warnings.append("The date digits could not be recognized; please check.")
                continue
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            if let date = calendar.date(from: DateComponents(year: y, month: m, day: d)),
               calendar.component(.year, from: date) == y, calendar.component(.month, from: date) == m,
               calendar.component(.day, from: date) == d {
                let key = String(format: "%04d-%02d-%02d", y, m, d)
                if !dates.contains(key) { dates.append(key) }
            }
        }
        result.date = dates.first ?? today
        if dates.count != 1 { warnings.append(dates.isEmpty ? "No date found; using today for now." : "The screenshot contains multiple dates; please confirm the payment date.") }
        if result.date > today { warnings.append("The transaction date is later than today.") }
        if lines.contains(where: { $0.confidence < 0.9 && !matches(#"20[0-9]{2}[-/.]"#, $0.text).isEmpty }) {
            warnings.append("The date text is not clear enough.")
        }

        let merchantLabels = ["merchant full name", "merchant name", "merchant", "payee", "counterparty", "seller"]
        for (index, line) in lines.enumerated() {
            guard let label = merchantLabels.first(where: { line.text.lowercased().hasPrefix($0) }) else { continue }
            var name = String(line.text.dropFirst(label.count)).trimmingCharacters(in: CharacterSet(charactersIn: " :\t"))
            if name.isEmpty, index + 1 < lines.count { name = lines[index + 1].text }
            if name.count >= 2, name.count <= 100,
               !name.localizedCaseInsensitiveContains("amount"), !name.localizedCaseInsensitiveContains("time"), !name.localizedCaseInsensitiveContains("order"),
               name.rangeOfCharacter(from: .letters) != nil {
                result.merchant = name
                if line.confidence < 0.9 || (index + 1 < lines.count && lines[index + 1].confidence < 0.9) { warnings.append("The merchant text needs checking.") }
                break
            }
        }
        if result.merchant.isEmpty { warnings.append("No clear merchant name found.") }
        let categoryWords: [(String, [String])] = [
            ("Dining", ["restaurant", "coffee", "milk tea", "noodle house", "noodles", "cafe", "starbucks", "diner", "eatery"]),
            ("Transport", ["metro", "subway", "taxi", "didi", "bus", "railway", "uber"]),
            ("Shopping", ["supermarket", "convenience", "store", "taobao", "jd", "market"]),
            ("Entertainment", ["cinema", "movie", "game", "theater"]), ("Housing", ["rent", "water bill", "electricity bill", "gas bill"])
        ]
        result.category = categoryWords.first { $0.1.contains { result.merchant.localizedCaseInsensitiveContains($0) } }?.0 ?? "Uncategorized"
        if result.category == "Uncategorized" { warnings.append("The category needs checking.") }
        result.warnings = warnings
        result.canAutoSave = warnings.isEmpty && paid && !blocked && !result.amount.isEmpty && !fingerprint.isEmpty
        return result
    }
}
