import Foundation

@main struct BudgetBarTests {
    static func main() throws {
        func row(_ id: Int, _ kind: String, _ amount: String, _ code: String = "CNY",
                 category: String = "Dining", fee: String = "0", date: String = "2024-04-01") -> LedgerRow {
            LedgerRow(id: id, kind: kind, date: date, account_name: "Test Account", merchant: "Dining",
                      amount: amount, currency: code, category: category, note: "",
                      settlement_amount: code == "CNY" ? amount : "777", fee: fee,
                      account_currency: "CNY", account_id: 1)
        }
        var book = BookState.empty()
        book.rows = [
            row(1, "expense", "1200.01"), row(2, "refund", "0.01"),
            row(3, "expense", "55", "USD"), row(4, "expense", "0.12345678", "USDT"),
            row(5, "transfer", "500", "USD", fee: "0.02"), row(6, "income", "600"),
            row(7, "adjustment", "50"), row(8, "expense", "2", category: ""),
            row(9, "expense", "15", date: "2024-03-31"), row(10, "refund", "4", "EUR")
        ]
        book.restoreDerivedFields(month: "2024-04")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(book)
        let month = book.homePeriod("2024-04")
        let amounts = BudgetSpending(book: book, month: month, names: ["", "Dining", "Fee", "Uncategorized"])
        let cny = amounts.progress(currency: "CNY")
        precondition(cny.spent("") == decimal("1202.02") && cny.spent("Dining") == 1200)
        precondition(cny.spent("Fee") == decimal("0.02") && cny.spent("Uncategorized") == 2)
        precondition(amounts.progress(currency: "USD").spent("Dining") == 55)
        precondition(amounts.progress(currency: "USDT").spent("") == decimal("0.12345678"))
        precondition(amounts.progress(currency: "EUR").spent("") == -4)
        precondition(amounts.progress(currency: "JPY").spent("") == 0)

        for (limit, expected) in [("1500.01", 0), ("1500", 1), ("1200", 1), ("1199.99", 2)] {
            precondition(cny.warning("Dining", limit) == expected)
        }
        let after = try encoder.encode(book)
        precondition(before == after)
        print("PASS exact budget thresholds, original currencies, refunds, fees, precision, unchanged book")
    }
}
