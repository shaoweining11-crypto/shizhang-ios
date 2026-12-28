import Foundation

// NOTE (2026-12-28): The budget UI no longer uses this per-currency
// projection. Budgets now count every currency converted into the base
// currency, via the ReportPeriod that BookState.homePeriod already
// aggregates. Retained for the per-currency query tests.
// Read only the original-currency results. The report's date range includes
// the current month cutoff, even on the daily and annual statistics screens.
struct BudgetSpending {
    private let month: ReportPeriod
    private let totals: [String: [ExpenseCurrencyTotal]]

    init(book: BookState, month: ReportPeriod, names: Set<String>) {
        self.month = month
        let rows = book.rows.filter { $0.date >= month.start && $0.date <= month.end }
        let groups = Dictionary(grouping: rows) { $0.spendingComponent?.category }
        var results = [String: [ExpenseCurrencyTotal]]()
        for name in names {
            // Use the exact category, never merchant keywords or a converted total.
            let selected = name.isEmpty ? rows : groups[name] ?? []
            results[name] = ExpenseQuery.evaluate(query: "net spending total", rows: selected,
                                                  today: book.today, base: book.base, hidden: true)?.totalsByCurrency
        }
        totals = results
    }

    // Project just the fields read by ReportPeriod.spent and .warning into a
    // view-local value. The book and the displayed report are never mutated.
    func progress(currency: String) -> ReportPeriod {
        func net(_ name: String) -> String {
            let amount = totals[name]?.first { $0.currency == currency }?.netTotal ?? 0
            return amount.stringForBook(currency)
        }
        var result = month
        result.totals.net = net("")
        result.categories = totals.keys.filter { !$0.isEmpty }.map {
            CategoryTotal(name: $0, amount: net($0), ids: [])
        }
        return result
    }
}
