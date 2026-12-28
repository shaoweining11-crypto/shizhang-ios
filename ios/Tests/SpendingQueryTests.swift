import Foundation

@main struct SpendingQueryTests {
    static func row(_ id: Int, _ kind: String, _ merchant: String, _ amount: String,
                    _ category: String, account: Int = 1, currency: String = "CNY",
                    settled: String? = nil, fee: String = "0") -> LedgerRow {
        LedgerRow(id: id, kind: kind, date: "2026-12-19", account_name: "Test Account",
                  merchant: merchant, amount: amount, currency: currency, category: category,
                  note: "", settlement_amount: settled ?? amount, fee: fee, account_currency: "CNY",
                  account_id: account)
    }
    static func main() {
        let day = "2026-12-19"
        let rows = [
            row(1, "expense", "DiDi", "10", "Transport"),
            row(2, "expense", "City Bike Share", "3", "Transport", account: 2),
            row(3, "expense", "Test Taxi", "7", "Transport", account: 3),
            row(4, "income", "Salary", "100", "Salary", account: 2),
            row(5, "transfer", "Own Account", "40", "", account: 2, fee: "0.5"),
            row(6, "refund", "Test Merchant", "2", "Other", account: 2),
            row(7, "expense", "Overseas Merchant", "5", "Other", account: 2, currency: "USD", settled: "35"),
            row(8, "income", "Project Bonus", "60", "Bonus"),
            row(9, "expense", "Taobao", "5", "Shopping", account: 3),
            row(10, "expense", "JD", "7", "Shopping", account: 3)
        ]
        var daily = DailySpending()
        var converted = rows[6]
        converted.base_amount = "35.10"
        daily.add(converted)
        daily.add(rows[3])
        var refund = rows[5]
        refund.base_amount = "2.20"
        daily.add(refund)
        var transfer = rows[4]
        transfer.base_fee = "0.50"
        daily.add(transfer)
        precondition(daily.net == decimal("33.40") && daily.label(base: "CNY", hidden: false) == "Spending ¥33.40")
        precondition(daily.label(base: "CNY", hidden: true) == "Spending ••••••")
        let today = [converted, rows[3], refund, transfer].reduce(into: DailySpending()) { $0.add($1) }
        precondition(today.label(base: "CNY", hidden: false, title: "Today's Spending") == "Today's Spending ¥33.40")
        precondition(today.label(base: "CNY", hidden: true, title: "Today's Spending") == "Today's Spending ••••••")
        precondition(DailySpending().label(base: "CNY", hidden: false, title: "Today's Spending") == "Today's Spending ¥0.00")
        var estimated = DailySpending()
        converted.base_amount = "1234.567"
        converted.estimated = true
        estimated.add(converted)
        precondition(estimated.label(base: "CNY", hidden: false, title: "Today's Spending") == "Today's Spending ≈ ¥1,234.57")
        var missing = DailySpending()
        missing.add(rows[6])
        precondition(missing.missing == 1 && missing.label(base: "USD", hidden: false) == "Spending · Rate Missing")
        precondition(missing.label(base: "USD", hidden: false, title: "Today's Spending") == "Today's Spending · Rate Missing")
        missing.add(refund)
        precondition(missing.net == decimal("-2.20") && missing.missing == 1)
        precondition(categorySymbol("Coffee & Tea") != categorySymbol("Transport"))
        precondition(categorySymbol("Salary") != categorySymbol("Bonus"))
        let euro = [row(21, "expense", "Bakery", "6", "Dining", currency: "EUR")]
        for query in ["How much did I spend in euros today", "How much did I spend in EUR today"] {
            let result = ExpenseQuery.evaluate(query: query, rows: rows + euro, today: day, base: "CNY", hidden: false)
            precondition(result?.rows.map(\.id) == [21])
        }
        let card = CardSpending.compute(accountIDs: [1, 2], rows: rows, period: .today, today: day)
        precondition(card.netSpending == Decimal(string: "46.5")!)
        precondition(Set(card.ids) == [1, 2, 5, 6, 7])
        func q(_ query: String) -> ExpenseQueryResult {
            ExpenseQuery.evaluate(query: query, rows: rows, today: day, base: "CNY", hidden: false)!
        }
        precondition(Set(q("How much did I spend on taxis today").rows.map(\.id)) == [1, 3])
        precondition(q("How much did I spend on DiDi today").rows.map(\.id) == [1])
        precondition(q("How much did I transfer today").totalsByCurrency.first?.netTotal == 40)
        precondition(q("How much was refunded today").totalsByCurrency.first?.netTotal == 2)
        precondition(!q("How much did I spend in CNY today").rows.contains(where: { $0.id == 7 }))
        precondition(q("How much salary this month").rows.map(\.id) == [4])
        precondition(q("How much bonus this month").rows.map(\.id) == [8])
        precondition(q("How much income this month").totalsByCurrency.first?.netTotal == 160)
        precondition(q("How much in fees today").totalsByCurrency.first?.netTotal == decimal("0.5"))
        precondition(q("How much did I spend on Taobao today").rows.map(\.id) == [9])
        precondition(!q("Merchant ranking this month").breakdown.isEmpty)
        for query in ["Spent on Feb 30, 2026", "Spending in the last 0 days", "Expenses in the last 367 days", "Spent in month 13", "Spending on 2026-02-29"] {
            let result = q(query)
            precondition(result.plan.invalidDate && result.rows.isEmpty && result.totalsByCurrency.isEmpty)
        }
        precondition(q("Spending on Feb 29, 2024").plan.startDate == "2024-02-29")
        precondition(q("Spending last December").plan.startDate == "2025-12-01")
        precondition(q("Spending this December").rows.count == q("Spending this month").rows.count)
        print("PASS: currency card, deterministic query, refund, transfer and currency filters")
    }
}
