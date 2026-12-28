import Foundation

@main struct SpendingBudgetTests {
    static func main() throws {
        let month = "2024-04"
        func row(_ id: Int, _ kind: String, _ code: String, _ value: String,
                 _ category: String = "Dining", fee: String = "0") -> LedgerRow {
            LedgerRow(id: id, kind: kind, date: month + "-19", account_name: "Test Account",
                      merchant: "Test", amount: value, currency: code, category: category,
                      note: "", settlement_amount: value, fee: fee, account_currency: code, account_id: 1)
        }
        var book = BookState.empty()
        book.rates = [BookRate(date: "2024-04-01", currency: "USD", base: "CNY", rate: "7"),
                      BookRate(date: "2024-04-01", currency: "USDT", base: "CNY", rate: "7"),
                      BookRate(date: "2024-04-20", currency: "EUR", base: "CNY", rate: "8")]
        book.rows = [row(1, "expense", "CNY", "100.10"), row(2, "refund", "CNY", "20.10"),
                     row(3, "income", "CNY", "300"), row(4, "adjustment", "CNY", "-10"),
                     row(5, "transfer", "CNY", "200", fee: "0.01"),
                     row(6, "expense", "USD", "5.00", "Transport"),
                     row(7, "expense", "USDT", "0.12345678", "Transport"),
                     row(8, "expense", "EUR", "42")]
        book.restoreDerivedFields(month: month)
        let cny = book.homePeriod(month)
        precondition(cny.spent("") == decimal("115.87") && cny.spent("Transport") == decimal("35.86"))
        precondition(cny.spent("Dining") == 80 && cny.spent("Fee") == decimal("0.01"))
        precondition(cny.warning("Dining", "100.01") == 0 && cny.warning("Dining", "100") == 1)
        precondition(cny.warning("Dining", "80") == 1 && cny.warning("", "115") == 2)
        precondition(cny.missingSpending == [8] && !cny.spendingUnavailable)
        precondition(book.homePeriod("2024-03").spent("") == 0)
        try book.changeBase("USD")
        let usd = book.homePeriod(month)
        precondition(usd.spent("") == decimal("16.43") && usd.spent("Transport") == 5)
        precondition(Set(usd.missingSpending ?? []) == [7, 8])
        precondition(usd.spent("") == decimal(book.statistics(StatisticsDate(month)).current.totals.net))
        try book.changeBase("JPY")
        precondition(book.homePeriod(month).spendingUnavailable)
        try book.changeBase("CNY")
        precondition(book.homePeriod(month).spent("") == cny.spent(""))
        print("PASS unified currencies, refunds, fees, missing rates, month, 80% and overspend")
    }
}
