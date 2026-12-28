import Foundation

@main struct MonthCardArtTests {
    @MainActor static func main() throws {
        func row(_ id: Int, _ kind: String, _ amount: String, _ name: String,
                 _ currency: String = "CNY", fee: String = "0", date: String = "2024-04-15") -> LedgerRow {
            LedgerRow(id: id, kind: kind, date: date, account_name: "Wallet", merchant: "Test",
                      amount: amount, currency: currency, category: name, note: "",
                      settlement_amount: amount, fee: fee,
                      account_currency: currency, account_id: 1)
        }
        var book = BookState.empty()
        book.rates = [
            BookRate(date: "2024-04-01", currency: "USD", base: "CNY", rate: "7"),
            BookRate(date: "2024-04-01", currency: "USDT", base: "CNY", rate: "6")
        ]
        book.rows = [
            row(1, "expense", "30.01", "Dining"), row(2, "refund", "10.01", "Dining"),
            row(3, "expense", "79.99", "Custom"), row(4, "refund", "25", "Entertainment"),
            row(5, "expense", "10", "Transport", "USD"), row(6, "expense", "5", "Travel", "USDT"),
            row(7, "transfer", "500", "Transport", "CNY", fee: "0.01"), row(8, "income", "800", "Other"),
            row(9, "adjustment", "100", "Other"), row(10, "expense", "80", "", date: "2024-03-31"),
            row(12, "expense", "9999", "Shopping", "EUR")
        ]
        let month = "2024-04"
        book.restoreDerivedFields(month: month)
        func shares(_ state: BookState, _ key: String = "2024-04") -> [String: Decimal] {
            let slices = MonthCardShare.shares(in: state.homePeriod(key))
            return Dictionary(uniqueKeysWithValues: slices.map { ($0.name, $0.fraction) })
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(book)
        let initial = shares(book)
        precondition(initial == ["Dining": decimal("0.1"), "Custom": decimal("0.39995"), "Fee": decimal("0.00005"),
                                 "Transport": decimal("0.35"), "Travel": decimal("0.15")])
        precondition(book.homePeriod(month).missingSpending == [12])
        precondition(initial == Dictionary(uniqueKeysWithValues: MonthCardShare.shares(
            in: book.statistics(StatisticsDate(month)).current).map { ($0.name, $0.fraction) }))
        let march = shares(book, "2024-03")
        precondition(march == ["Uncategorized": 1])
        let empty = shares(book, "2024-02")
        precondition(empty.isEmpty)
        let after = try encoder.encode(book)
        precondition(before == after)

        book.rows.append(row(11, "expense", "800", "Dining"))
        book.restoreDerivedFields(month: month)
        let added = shares(book)
        precondition(added["Dining"] == decimal("0.82"))
        book.rows.removeAll { $0.id == 11 }
        book.restoreDerivedFields(month: month)
        let removed = shares(book)
        precondition(removed == initial)

        try book.changeBase("USD")
        let usd = shares(book)
        precondition(usd["Transport"] == 10 / decimal("24.29"))
        precondition(usd["Dining"] == decimal("2.86") / decimal("24.29"))
        precondition(usd["Travel"] == nil && usd["Shopping"] == nil)
        try book.changeBase("USDT")
        let usdt = shares(book)
        precondition(usdt["Travel"] == 5 / decimal("21.66666668") && usdt["Transport"] == nil)
        try book.changeBase("JPY")
        precondition(shares(book).isEmpty)
        try book.changeBase("CNY")
        precondition(shares(book) == initial)
        let small = MonthCardWash.layout([MonthCardShare(name: "Dining", fraction: initial["Dining"]!)])
        let large = MonthCardWash.layout([MonthCardShare(name: "Dining", fraction: added["Dining"]!)])
        precondition(small[0].weight < large[0].weight && small[0].color == large[0].color)
        precondition(MonthCardWash.layout([]).isEmpty)

        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MonthCardPalette.color(for: "Custom", defaults: defaults)
        let second = MonthCardPalette.color(for: "New Category", defaults: defaults)
        precondition(first != second)
        precondition(first == MonthCardPalette.color(for: "Custom", defaults: UserDefaults(suiteName: suite)!))
        precondition(Set(MonthCardPalette.colors.values).count == MonthCardPalette.colors.count)
        print("PASS converted multi-currency card shares, edits, refunds, month, fees, custom colors and unchanged book")
    }
}
