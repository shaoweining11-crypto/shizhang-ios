import SwiftUI
import Charts

struct StatisticsCurrencyMenu: View {
    @EnvironmentObject private var store: BookStore
    let title: String

    var body: some View {
        Menu {
            Section("Choose Base Currency · All Expenses Converted") {
                ForEach(store.book.currencies, id: \.self) { code in
                    Button {
                        Task {
                            do { try await store.changeBase(code) }
                            catch { store.notice = error.localizedDescription }
                        }
                    } label: {
                        Text(currencyName(code) + " · " + code)
                        if code == store.book.base { Image(systemName: "checkmark") }
                    }
                    .accessibilityIdentifier("statistics-code-" + code)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                Text("·").foregroundStyle(.secondary)
                Text(store.book.base).fontWeight(.semibold)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.bold())
            }
            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }
        .menuOrder(.fixed)
        .disabled(store.busy || store.previewing)
        .accessibilityLabel("Choose Statistics Base Currency").accessibilityValue(store.book.base)
        .accessibilityIdentifier("statistics-currency")
    }
}

struct SpendingSection: View {
    @EnvironmentObject private var store: BookStore
    let date: StatisticsDate
    let selectedPeriod: ReportPeriod
    @State private var selectedMonth: Int?
    @State private var expanded = false

    // Daily reports use the whole month's budget. For a full year the
    // budget month can change independently of the annual totals.
    private var monthNumber: Int {
        if date.month != 0 { return date.month }
        let home = StatisticsDate(store.book.homeMonth)
        return selectedMonth ?? (date.year == home.year ? home.month : (date.year < home.year ? 12 : 1))
    }

    var body: some View {
        let month = String(format: "%04d-%02d", date.year, monthNumber)
        let period = store.book.homePeriod(month)
        VStack(alignment: .leading, spacing: 12) {
            if date.month == 0 || date.day != 0 {
                HStack {
                    if date.month == 0 {
                        Picker("Budget Month", selection: Binding(get: { monthNumber }, set: { selectedMonth = $0 })) {
                            ForEach(1...12, id: \.self) { Text("\($0)").tag($0) }
                        }.labelsHidden().pickerStyle(.menu)
                        .accessibilityIdentifier("budget-month")
                    } else {
                        Text("\(date.month)")
                    }
                    Text("Whole-Month Net Spending").foregroundStyle(.secondary)
                    Spacer()
                    Text(period.spendingUnavailable ? "Rate Missing" : money(period.totals.net, store.book.base))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                }.font(.subheadline)
            }
            MonthlyBudget(period: period, month: month)
                .id(month + "/" + store.book.base)
            Divider()
            CategoryRanking(date: date, period: selectedPeriod)
            Divider()
            DisclosureGroup("Last 6 Months Trend", isExpanded: $expanded) {
                if expanded { SpendingTrend(period: period, month: month) }
            }.font(.subheadline)
        }
        .padding().glassPanel(radius: 24).privacySensitive()
    }
}

private struct MonthlyBudget: View {
    @EnvironmentObject private var store: BookStore
    let period: ReportPeriod
    let month: String
    @State private var editing: (code: String, name: String)?

    private func limits(_ code: String) -> [String: String] {
        store.budgets[month + "/" + code] ?? [:]
    }

    var body: some View {
        let base = store.book.base
        // Budgets live in the base currency only (changed 2026-12-28):
        // spending counts every currency, converted into the base.
        let codes = [base].filter { !limits($0).isEmpty }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Spending Budget").font(.headline).accessibilityAddTraits(.isHeader)
                Text("All Currencies · Converted to " + base).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if editing == nil {
                    Button("Set Budget", systemImage: "square.and.pencil") { editing = (base, "") }
                        .glassAction().accessibilityIdentifier("budget-edit")
                }
            }
            if let editing {
                BudgetEditor(month: month, code: editing.code, selected: editing.name,
                             budgets: limits(editing.code)) { self.editing = nil }
                    .id([editing.code, editing.name])
                if codes.contains(where: { limits($0).keys.contains(where: { !$0.isEmpty }) }) {
                    Divider()
                    Text("Category Budgets Set").font(.subheadline.weight(.semibold))
                    budgetRows(codes: codes, monthly: false)
                }
            } else if codes.contains(where: { limits($0)[""] != nil }) {
                budgetRows(codes: codes, monthly: true)
            } else {
                Text("Set a whole-month or category budget; get reminded at 80% usage and when over budget.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func budgetRows(codes: [String], monthly: Bool) -> some View {
        return Group {
            ForEach(codes, id: \.self) { code in
                // `period` already aggregates every currency converted into
                // the base currency, so budget progress counts all records.
                let report = period
                let budgets = limits(code)
                ForEach(budgets.keys.filter { $0.isEmpty == monthly }.sorted(), id: \.self) { name in
                    if let raw = budgets[name], decimal(raw) > 0 {
                        BudgetRow(period: report, code: code, name: name, raw: raw) {
                            editing = (code, name)
                        }
                    }
                }
            }
            Text("Tap an amount to edit the budget.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct BudgetRow: View {
    @EnvironmentObject private var store: BookStore
    let period: ReportPeriod
    let code: String
    let name: String
    let raw: String
    let edit: () -> Void

    private var title: String { name.isEmpty ? "Whole-Month Budget" : name }
    private var identifier: String {
        (name.isEmpty ? "month" : name) + (code == store.book.base ? "" : "-" + code)
    }
    private func label(_ value: Decimal) -> String { money(value.stringForBook(code), code) }

    var body: some View {
        let limit = decimal(raw)
        let spent = period.spent(name)
        let status = period.warning(name, raw)
        let color: Color = status == 2 ? .red : status == 1 ? .orange : .accentColor
        let ratio = max(0, spent / limit)
        let message = status == 2 ? "Over by " + label(spent - limit) : "Reached 80% of budget"
        let amounts = label(spent) + " / " + label(limit)
        let description = "\(title) \(code) \(amounts)" + (status > 0 ? ", " + message : "")
        VStack(alignment: .leading, spacing: 0) {
            Button(action: edit) {
                HStack {
                    Text(title).fontWeight(.medium)
                    Text(code).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(amounts)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(description)
            .accessibilityHint("Edit Budget")
            .accessibilityIdentifier("budget-row-" + identifier)

            HStack(spacing: 12) {
                ProgressView(value: NSDecimalNumber(decimal: min(1, ratio)).doubleValue)
                    .progressViewStyle(.linear).tint(color).accessibilityHidden(true)
                Text(ratio.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down)))
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.bottom, 4)
            if status > 0 {
                Label(message, systemImage: "bell.badge").foregroundStyle(color).font(.footnote)
            }
        }
    }
}

private struct SpendingTrend: View {
    @EnvironmentObject private var store: BookStore
    let period: ReportPeriod
    let month: String

    var body: some View {
        let history = (-5 ... -1).map {
            store.book.homePeriod(BookDate.shifted(month, $0))
        } + [period]
        VStack(alignment: .leading, spacing: 12) {
            trend(history)
            if history.contains(where: { !($0.missingSpending ?? []).isEmpty }) {
                Text("Entries missing rates in the trend are not counted in totals.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Net spending deducts refunds; transfers count fees only; income and balance adjustments are excluded.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(.top, 8)
    }

    private func trend(_ history: [ReportPeriod]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Net Spending — Last 6 Months").font(.headline)
            Chart(history, id: \.start) { item in
                BarMark(x: .value("Month", String(item.start.dropFirst(5).prefix(2))),
                        y: .value("Net Spending", Double(item.totals.net) ?? 0))
                    .foregroundStyle(item.start.hasPrefix(month) ? Color.accentColor : Color.secondary.opacity(0.45))
                    .cornerRadius(4)
                    .accessibilityLabel(String(item.start.prefix(7)))
                    .accessibilityValue(item.spendingUnavailable ? "Rate Missing" : money(item.totals.net, store.book.base))
            }.frame(height: 160)
            DisclosureGroup("Monthly Details") {
                ForEach(history, id: \.start) { row in
                    LabeledContent(String(row.start.prefix(7)), value: row.spendingUnavailable ? "Rate Missing" : money(row.totals.net, store.book.base))
                        .monospacedDigit()
                }
            }
        }
    }
}

private struct BudgetEditor: View {
    @EnvironmentObject private var store: BookStore
    let close: () -> Void
    let month: String
    let code: String
    let budgets: [String: String]
    @State private var name: String
    @State private var amount: String
    @State private var error: String?

    init(month: String, code: String, selected: String, budgets: [String: String], close: @escaping () -> Void) {
        self.close = close
        self.month = month
        self.code = code
        self.budgets = budgets
        _name = State(initialValue: selected)
        _amount = State(initialValue: budgets[selected] ?? "")
    }

    private var categories: [String] {
        let used = store.book.rows.filter { $0.kind == "expense" }.map(\.category)
        let custom = store.customCategories["expense"]?.keys.sorted() ?? []
        return Set(used + custom + Array(budgets.keys) + store.book.categories + ["Fee", "Uncategorized"])
            .subtracting([""]).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Budget Scope", selection: $name) {
                Text("Whole Month").tag("")
                ForEach(categories, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu).accessibilityIdentifier("budget-scope")
            .onChange(of: name) { _, next in amount = budgets[next] ?? ""; error = nil }
            TextField("Budget Amount (\(code))", text: $amount)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("budget-amount")
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .onSubmit { save(remove: false) }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Text("Budgets are saved on this device by month; amounts are in the base currency and are reminders only.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if budgets[name] != nil {
                    Button("Remove Budget", role: .destructive) { save(remove: true) }
                        .buttonStyle(.borderless).accessibilityIdentifier("budget-remove")
                }
                Spacer()
                Button("Cancel") { close() }.glassAction()
                Button("Save") { save(remove: false) }.glassAction(prominent: true)
                    .accessibilityIdentifier("budget-save")
            }
        }
    }

    private func save(remove: Bool) {
        do {
            let value = remove ? nil : try EntryValue.number(amount, code, "Budget Amount")
            try store.setBudget(month: month, currency: code, category: name, amount: value)
            close()
        } catch { self.error = error.localizedDescription }
    }
}
