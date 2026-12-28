import SwiftUI

private enum LedgerKind: String, CaseIterable, Identifiable {
    case all, expense, income, transfer, refund, adjustment
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All Types"
        case .expense: return "Expense"
        case .income: return "Income"
        case .transfer: return "Transfer"
        case .refund: return "Refund"
        case .adjustment: return "Balance Adjustment"
        }
    }
}

private enum LedgerTime: Equatable {
    case all
    case year(Int)
    case month(Int, Int)
    case day(Int, Int, Int)

    var prefix: String {
        switch self {
        case .all: ""
        case .year(let y): String(format: "%04d", y)
        case .month(let y, let m): String(format: "%04d-%02d", y, m)
        case .day(let y, let m, let d): String(format: "%04d-%02d-%02d", y, m, d)
        }
    }

    var title: String {
        switch self {
        case .all: "All Time"
        case .year(let y): "\(y)"
        case .month(let y, let m): "\(y)/\(m)"
        case .day(let y, let m, let d): "\(y)/\(m)/\(d)"
        }
    }
}

private struct LedgerTimeMenu: View {
    let years: [Int]
    @Binding var selection: LedgerTime

    var body: some View {
        Menu {
            Menu("Month") {
                ForEach(years, id: \.self) { year in
                    Menu(String(year)) {
                        ForEach(1...12, id: \.self) { month in
                            option("\(month)", .month(year, month))
                        }
                    }
                }
            }
            Menu("Day") {
                ForEach(years, id: \.self) { year in
                    Menu(String(year)) {
                        ForEach(1...12, id: \.self) { month in
                            Menu(String(month)) {
                                ForEach(days(year, month), id: \.self) { day in
                                    option("\(day)", .day(year, month, day))
                                }
                            }
                        }
                    }
                }
            }
            Menu("Year") {
                ForEach(years, id: \.self) { year in
                    option("\(year)", .year(year))
                }
            }
            if selection != .all {
                Divider()
                option("All Time", .all)
            }
        } label: {
            filterLabel(selection.title, icon: "calendar")
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("ledger-time")
    }

    private func days(_ year: Int, _ month: Int) -> Range<Int> {
        let calendar = BookDate.calendar
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = calendar.range(of: .day, in: .month, for: first) else { return 1..<1 }
        return range
    }

    private func option(_ title: String, _ value: LedgerTime) -> some View {
        Button { selection = value } label: {
            if selection == value { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

private func filterLabel(_ title: String, icon: String) -> some View {
    HStack(spacing: 5) {
        Image(systemName: icon)
        Text(title)
    }
    .frame(minHeight: 44)
    .padding(.horizontal, 13)
    .glassPanel(radius: 22, interactive: true)
}

private extension LedgerRow {
    var isCredit: Bool { kind == "income" || kind == "refund" }
    func signedAmount(hidden: Bool) -> String {
        let amountText = money(amount, currency, hidden: hidden)
        guard !hidden else { return amountText }
        switch kind {
        case "expense": return "−" + amountText
        case "income", "refund": return "+" + amountText
        case "adjustment" where decimal(amount) > 0: return "+" + amountText
        default: return amountText
        }
    }
}

private extension Color {
    static let ledgerCredit = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.38, green: 0.85, blue: 0.76, alpha: 1)
            : UIColor(red: 0.02, green: 0.46, blue: 0.40, alpha: 1)
    })
}

private struct LedgerIcon: View {
    let row: LedgerRow
    var size: CGFloat = 40
    var body: some View {
        Group {
            switch row.kind {
            case "transfer": Image(systemName: "arrow.left.arrow.right")
            case "adjustment": Image(systemName: "slider.horizontal.3")
            case "refund": Image(systemName: "arrow.uturn.backward")
            default: CategoryIcon(name: row.category, kind: row.kind)
            }
        }
            .font(.system(size: size * 0.43, weight: .medium))
            .foregroundStyle(row.isCredit ? Color.ledgerCredit : Color.primary.opacity(0.76))
            .frame(width: size, height: size)
            .background((row.isCredit ? Color.ledgerCredit : Color.primary).opacity(row.isCredit ? 0.10 : 0.055), in: Circle())
            .accessibilityHidden(true)
    }
}

struct TransactionRow: View {
    @EnvironmentObject private var store: BookStore
    @State private var pending: UUID?
    @State private var error: String?
    let row: LedgerRow
    var compact = false

    var body: some View {
        Button { store.showDetail(row) } label: {
            LedgerRowView(row: row, compact: compact)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transaction-\(row.id)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Edit", systemImage: "pencil") { store.sheet = .edit(row) }
                .tint(.blue).disabled(store.busy || store.readOnly)
            Button("Delete", systemImage: "trash") { pending = store.snapshotID }
                .tint(.red).disabled(store.busy || store.readOnly)
        }
        .confirmationDialog("Delete this entry?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { snapshot in
            Button("Delete Entry", role: .destructive) {
                Task { @MainActor in
                    guard store.snapshotID == snapshot else {
                        error = "The ledger has been updated; please review the entry again."
                        return
                    }
                    do { try await store.deleteTransaction(row) }
                    catch { self.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("\(row.date) · \(row.displayName) · \(row.signedAmount(hidden: store.hidden))\nThis cannot be undone after deletion.")
        }
        .alert("Delete Failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}

private struct LedgerRowView: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let row: LedgerRow

    var compact = false

    private var subtitle: String {
        let label = row.kind == "expense" || row.kind == "income" ? row.category : row.typeName
        let method = store.hidden ? "" : row.payment.name
        let source = method.isEmpty ? row.account_name : method
        return label.isEmpty || label == row.displayName ? source : label + " · " + source
    }

    var body: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        HStack(spacing: 12) {
            LedgerIcon(row: row)
            layout {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.displayName).font(.body.weight(.medium)).lineLimit(large ? 3 : 1)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(large ? 2 : 1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(row.signedAmount(hidden: store.hidden))
                    .font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(row.isCredit && !store.hidden ? Color.ledgerCredit : .primary)
                    .lineLimit(1).minimumScaleFactor(0.62).layoutPriority(1)
            }
            if !large {
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 60 : 66, alignment: .leading)
        .padding(.vertical, compact ? 4 : 2)
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
        .accessibilityHint("View entry details")
    }
}

private struct LedgerDay: Identifiable {
    let id: String
    var rows: [LedgerRow] = []
    var spending = DailySpending()
    func title(today: String) -> String {
        if id == today { return "Today" }
        guard let date = BookDate.parse(id) else { return id }
        if let yesterday = BookDate.calendar.date(byAdding: .day, value: 1, to: date), BookDate.key(yesterday) == today {
            return "Yesterday"
        }
        let year = id.prefix(4) == today.prefix(4) ? "" : String(id.prefix(4)) + "/"
        let month = BookDate.calendar.component(.month, from: date)
        let day = BookDate.calendar.component(.day, from: date)
        let weekday = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][BookDate.calendar.component(.weekday, from: date) - 1]
        return "\(year)\(month)/\(day) \(weekday)"
    }
}

// Tab selection and sheet changes also publish through BookStore. Reuse the
// last result until the book, drill-down, privacy mode or local filters change.
private final class LedgerResults {
    struct Key: Equatable {
        let snapshot: UUID
        let drillDown: UUID?
        let hidden: Bool
        let text: String
        let kind: LedgerKind
        let time: LedgerTime
    }
    struct Value {
        let query: ExpenseQueryResult?
        let days: [LedgerDay]
        let count: Int
    }
    private var last: (key: Key, value: Value)?

    private var availableYears: (snapshot: UUID, values: [Int])?

    func years(in book: BookState, snapshot: UUID) -> [Int] {
        if let availableYears, availableYears.snapshot == snapshot { return availableYears.values }
        var years = Set(book.rows.compactMap { Int($0.date.prefix(4)) })
        if let current = Int(book.today.prefix(4)) { years.insert(current) }
        let values = years.sorted(by: >)
        availableYears = (snapshot, values)
        return values
    }

    func result(for key: Key, compute: () -> Value) -> Value {
        if let last, last.key == key { return last.value }
        let value = compute()
        last = (key, value)
        return value
    }
}

struct LedgerSearchField: View {
    @Binding var searchText: String
    let focus: FocusState<Bool>.Binding
    var prompt: LocalizedStringKey = "Search merchants/notes, or ask \"How much did I spend on food last month\""
    let isQuery: Bool
    let showCancel: Bool
    let onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: isQuery ? "sparkles" : "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isQuery ? Color.accentColor : Color.secondary)
                TextField(prompt, text: $searchText)
                    .font(.subheadline)
                    .focused(focus)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("ledger-search-field")
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .glassPanel(radius: 24, interactive: true)
            if showCancel {
                Button("Cancel") {
                    searchText = ""
                    focus.wrappedValue = false
                    onCancel?()
                }
                .font(.subheadline)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
}

struct LedgerScreen: View {
    @EnvironmentObject private var store: BookStore
    @State private var results = LedgerResults()
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceSearchMotion
    private var searching: Bool { searchFocused || !searchText.isEmpty }
    @State private var kind = LedgerKind.all
    @State private var time = LedgerTime.all
    @State private var scopeCleared = false
    var scope: LedgerScope?
    var onCloseSearch: (() -> Void)?

    init(scope: LedgerScope? = nil, initialSearch: String = "", onCloseSearch: (() -> Void)? = nil) {
        self.scope = scope
        self.onCloseSearch = onCloseSearch
        _searchText = State(initialValue: initialSearch)
    }

    private var activeScope: LedgerScope? {
        guard !scopeCleared, scope?.generation == store.filterGeneration else { return nil }
        return scope
    }

    private var nlResult: ExpenseQueryResult? {
        guard activeScope?.ids == nil, !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return ExpenseQuery.evaluate(
            query: searchText,
            rows: store.book.rows,
            today: store.book.today,
            base: store.book.base,
            hidden: store.hidden
        )
    }

    private func computeFilteredDays(queryResult: ExpenseQueryResult?) -> [LedgerDay] {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ids = activeScope?.ids
        let prefix = time.prefix
        let hidden = store.hidden
        let sourceRows = queryResult?.rows ?? store.book.rows
        // Entries are sorted by descending date and ID.
        var result: [LedgerDay] = []
        for row in sourceRows {
            if let ids, !ids.contains(row.id) { continue }
            if !prefix.isEmpty && queryResult == nil && !row.date.hasPrefix(prefix) { continue }
            if queryResult == nil && kind != .all && row.kind != kind.rawValue { continue }
            if queryResult == nil && !text.isEmpty {
                var fields = [row.displayName, row.category, row.account_name, row.to_account_name ?? "",
                              row.typeName, row.date, row.currency, "#\(row.id)"]
                if !hidden { fields += [row.payment.name, row.payment.note, row.amount] }
                if let sources = row.sources { fields += sources.compactMap(\.source) }
                guard fields.contains(where: { $0.localizedStandardContains(text) }) else { continue }
            }
            if result.last?.id != row.date { result.append(LedgerDay(id: row.date)) }
            let index = result.count - 1
            result[index].rows.append(row)
            result[index].spending.add(row)
        }
        return result
    }

    private var hasFilters: Bool { kind != .all || time != .all || activeScope?.ids != nil || !searchText.isEmpty }

    @ViewBuilder var body: some View {
        if onCloseSearch != nil {
            content
        } else {
            content
                .navigationTitle("Transactions")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(store.hidden ? "Show Amounts" : "Hide Amounts", systemImage: store.hidden ? "eye.slash" : "eye") {
                            store.hidden.toggle()
                        }
                    }
                }
        }
    }

    private var content: some View {
        let key = LedgerResults.Key(snapshot: store.snapshotID,
                                    drillDown: activeScope?.generation,
                                    hidden: store.hidden, text: searchText, kind: kind, time: time)
        let result = results.result(for: key) {
            let query = nlResult
            let days = computeFilteredDays(queryResult: query)
            return .init(query: query, days: days, count: days.reduce(0) { $0 + $1.rows.count })
        }
        let days = result.days
        let queryResult = result.query
        return VStack(spacing: 0) {
            // Keep the search field anchored in normal layout beneath the title so
            // cold-launching straight into the ledger tab never triggers the iOS 26/27
            // .searchable bottom-placement glitch.
            searchHeader(queryResult: queryResult)
            List {
                Section {
                    controls(count: result.count, showingQuery: queryResult != nil)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                if days.isEmpty {
                    ContentUnavailableView {
                        Label(hasFilters ? "No Matching Entries" : "No Entries Yet", systemImage: hasFilters ? "magnifyingglass" : "receipt")
                    } description: {
                        Text(hasFilters ? "Try other keywords or a natural-language question, e.g. \"How much did I spend on food last month\"." : "After recording your first transaction, you can view the details here.")
                    } actions: {
                        if hasFilters { Button("View All", action: clear) }
                        else { Button("Add Entry") { store.newEntry() } }
                    }
                    .listRowBackground(Color.clear)
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.rows) { row in
                            TransactionRow(row: row)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 52 }
                        }
                    } header: {
                        dayHeader(day)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .contentMargins(.top, 4, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await store.refresh() }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func dayHeader(_ day: LedgerDay) -> some View {
        let title = Text(day.title(today: store.book.today))
        let amount = Text(day.spending.label(base: store.book.base, hidden: store.hidden))
        let count = Text("\(day.rows.count)").font(.caption).foregroundStyle(.secondary)
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    title
                    amount
                    Spacer(minLength: 0)
                    count
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack { title; Spacer(); count }
                    amount
                }
            }
            if day.spending.missing > 0 && !store.hidden {
                Text("\(day.spending.missing) entries are missing rates and are not counted in spending").font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.headline).foregroundStyle(.primary)
        .textCase(nil).accessibilityElement(children: .combine)
        .accessibilityIdentifier("ledger-day-" + day.id)
    }

    @ViewBuilder private func searchHeader(queryResult: ExpenseQueryResult?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LedgerSearchField(searchText: $searchText, focus: $searchFocused, isQuery: queryResult != nil,
                              showCancel: searching || onCloseSearch != nil, onCancel: onCloseSearch)
            if searchFocused && searchText.isEmpty && activeScope?.ids == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ExpenseQuery.examples, id: \.self) { prompt in
                            Button {
                                searchText = prompt
                                searchFocused = false
                            } label: {
                                Text(prompt)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let result = queryResult {
                querySummaryCard(result)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemGroupedBackground))
        .animation(reduceSearchMotion ? nil : .smooth(duration: 0.23), value: searching)
    }

    private func querySummaryCard(_ result: ExpenseQueryResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("Smart Summary", systemImage: "text.magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                ForEach(result.plan.filterChips, id: \.self) { chip in
                    Text(chip)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 0)
            }
            if result.plan.invalidDate {
                Text("Invalid date or day count; please check the date, or enter the last 1 to 366 days.").font(.subheadline).foregroundStyle(.secondary)
            } else if result.totalsByCurrency.isEmpty {
                Text("No entries match the criteria.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.totalsByCurrency) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(money(item.netTotal.stringForBook(item.currency), item.currency, hidden: store.hidden))
                                .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                            Text(item.currency).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            if item.refund > 0 {
                                Text("Includes refund offset \(money(item.refund.stringForBook(item.currency), item.currency, hidden: store.hidden))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(item.count)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let baseTotal = result.baseTotal {
                        Text("About \(money(baseTotal.stringForBook(store.book.base), store.book.base, hidden: store.hidden)) in base currency")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if result.totalsByCurrency.count > 1 && result.missingBaseCount > 0 {
                        Text("Multiple currencies with some rates missing; totals are exact per currency.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if result.plan.wantsBreakdown && !result.breakdown.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(result.breakdown.prefix(8)) { item in
                                HStack(spacing: 4) {
                                    Text(item.merchant).font(.caption.weight(.medium)).lineLimit(1)
                                    Text(money(item.total.stringForBook(item.currency), item.currency, hidden: store.hidden))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    if item.count > 1 {
                                        Text("×\(item.count)").font(.caption2).foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func controls(count: Int, showingQuery: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let scope = activeScope {
                Button(action: clear) {
                    HStack {
                        Text(store.hidden || scope.title.isEmpty ? "Selected Entries" : scope.title)
                            .multilineTextAlignment(.leading)
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityHint("Clear filters")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    if !showingQuery { filters }
                    Spacer(minLength: 0)
                    countLabel(count)
                }
                VStack(alignment: .leading, spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { filters }
                        VStack(alignment: .leading, spacing: 10) { filters }
                    }
                    countLabel(count)
                }
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.medium))
            .glassGroup()
        }
    }

    @ViewBuilder private var filters: some View {
        Menu {
            Picker("Entry Type", selection: $kind) {
                ForEach(LedgerKind.allCases) { value in Text(value.title).tag(value) }
            }
        } label: {
            filterLabel(kind.title, icon: "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("ledger-kind")
        LedgerTimeMenu(years: results.years(in: store.book, snapshot: store.snapshotID), selection: $time)
    }

    private func countLabel(_ count: Int) -> some View {
        Text("\(count)")
            .monospacedDigit().foregroundStyle(.secondary)
            .frame(minHeight: 44).padding(.horizontal, 14)
            .glassPanel(radius: 22)
            .accessibilityLabel("\(count) transactions in total")
            .accessibilityIdentifier("ledger-count")
    }

    private func clear() {
        kind = .all
        time = .all
        searchText = ""
        scopeCleared = true
    }
}


struct LedgerDetail: View {
    let row: LedgerRow
    var body: some View {
        NavigationStack {
            LedgerRecord(id: row.id, root: true)
                .navigationDestination(for: Int.self) { id in LedgerRecord(id: id, root: false) }
        }
    }
}

private struct LedgerRecord: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    @State private var editor: TransactionField?
    @State private var confirming = false
    @State private var deleting = false
    @State private var error: String?
    let id: Int
    let root: Bool

    var body: some View {
        Group {
            if let current = store.book.rows.first(where: { $0.id == id }) {
                details(current)
                    .sheet(item: $editor) { action in
                        switch action {
                        case .refund: TransactionEditor(refund: current).environmentObject(store)
                        default: TransactionEditor(existing: current, field: action).environmentObject(store)
                        }
                    }
                    .confirmationDialog("Delete this entry?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Delete Entry", role: .destructive) { delete(current) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Deleting recalculates the related account balances and income/expense statistics. This cannot be undone.")
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Edit") { editor = .edit }.disabled(store.busy || deleting || store.readOnly)
                        }
                    }
            } else {
                ContentUnavailableView("Entry Not Found", systemImage: "doc.questionmark",
                                       description: Text("This transaction may have been deleted on another device."))
            }
        }
        .navigationTitle("Entry Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if root {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(deleting)
                }
            }
        }
        .interactiveDismissDisabled(deleting)
        .alert("Delete Failed", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func details(_ row: LedgerRow) -> some View {
        let links = store.book.rows.filter { $0.refund_of == row.id }
        let remaining = links.reduce(decimal(row.amount)) { $0 - decimal($1.amount) }
        let imported = !store.isServer && !(row.sources ?? []).isEmpty
        return List {
            Section {
                VStack(spacing: 0) {
                    heading(row)
                    if store.isServer && !store.hidden && !store.previewing {
                        ReceiptLink(row: row).id(row.id).buttonStyle(.borderless)
                    }
                }.listRowBackground(Color.clear)
            }
            Section {
                editable(.date, row.date)
                editable(.merchant, row.merchant.isEmpty ? "Not Provided" : row.merchant)
                if row.kind == "expense" {
                    editable(.payment, store.hidden ? "Hidden" : (row.payment.name.isEmpty ? PaymentMethod.none : row.payment.name))
                }
                if !store.isServer && row.kind != "refund" {
                    editable(.account, row.account_name, title: row.kind == "transfer" ? "Source Account" : "Account")
                } else {
                    line("Account", row.account_name)
                }
                if row.kind == "expense" || row.kind == "income" {
                    editable(.category, row.category.isEmpty ? "Uncategorized" : row.category,
                             category: CategoryIcon(name: row.category, kind: row.kind))
                } else if !row.category.isEmpty {
                    line("Category", row.category)
                }
                amounts(row)
                editable(.note, store.hidden ? "Hidden" : (row.payment.note.isEmpty ? "Not Provided" : row.payment.note))
                if let sources = row.sources?.compactMap(\.source), !sources.isEmpty {
                    line("Source", store.isServer ? "Server Ledger" : sources.joined(separator: ", "))
                }
                line("Entry No.", "#\(row.id)")
            }
            if row.kind == "refund" {
                Section {
                    if let original = row.refund_of {
                        NavigationLink(value: original) { line("Original Expense", "View Original #\(original)") }
                    } else {
                        line("Original Expense", "Historical monthly sheet not linked to an original")
                    }
                }
            }
            if row.kind == "expense" {
                Section {
                    ForEach(links) { refund in
                        NavigationLink(value: refund.id) {
                            line(refund.date, value(refund.amount, refund.currency))
                        }
                    }
                    if !links.isEmpty {
                        line("Refundable Balance", value(remaining.stringForBook(row.currency), row.currency))
                    }
                    if remaining > 0 {
                        Button { editor = .refund } label: {
                            Label("Record Refund", systemImage: "arrow.uturn.backward")
                        }.disabled(store.busy || deleting || store.readOnly)
                    }
                } header: {
                    if !links.isEmpty { Text("Linked Refunds") }
                }
            }
            Section {
                if !store.readOnly && !imported && links.isEmpty {
                    Button(role: .destructive) { confirming = true } label: {
                        HStack {
                            Text(deleting ? "Deleting…" : "Delete Entry")
                            if deleting { Spacer(); ProgressView().controlSize(.small) }
                        }
                    }.disabled(store.busy || deleting || store.readOnly)
                }
            } footer: {
                if store.readOnly {
                    Text("This is a read-only connection.")
                } else if store.busy {
                    Text("The ledger is being read or written; please wait.")
                } else if !links.isEmpty {
                    Text("This expense has linked refunds; please handle the refunds before deleting.")
                } else if imported {
                    Text("This entry comes from an import batch; to delete it, undo the corresponding import first.")
                }
            }
        }.listStyle(.insetGrouped).listSectionSpacing(18)
    }

    private func heading(_ row: LedgerRow) -> some View {
        VStack(spacing: 9) {
            LedgerIcon(row: row, size: 64)
            Text(row.displayName).font(.title3.weight(.medium)).multilineTextAlignment(.center)
            Button { editor = .amount } label: {
                Text(row.signedAmount(hidden: store.hidden))
                .font(.system(.largeTitle, design: .rounded, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.48)
                .foregroundStyle(row.isCredit && !store.hidden ? Color.ledgerCredit : .primary)
            }
            .buttonStyle(.plain).disabled(store.busy || deleting || store.readOnly)
            .accessibilityHint("Edit Amount")
            HStack(spacing: 8) {
                Text("\(row.typeName) · \(row.currency)").font(.subheadline).foregroundStyle(.secondary)
                Button(store.hidden ? "Show Amounts" : "Hide Amounts", systemImage: store.hidden ? "eye.slash" : "eye") {
                    store.hidden.toggle()
                }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
            }
        }.padding(.top, 8).frame(maxWidth: .infinity)
    }

    @ViewBuilder private func amounts(_ row: LedgerRow) -> some View {
        if row.currency != row.account_currency {
            line("Actual Settlement", value(row.settlement_amount, row.account_currency))
        }
        if row.kind == "transfer" {
            if let account = row.to_account_name { line("Destination Account", account) }
            if let amount = row.to_amount, let code = row.to_currency { line("Actual Received", value(amount, code)) }
            line("Fee", value(row.fee, row.account_currency))
            if decimal(row.fee) != 0 && row.account_currency != store.book.base {
                line("Counted as Expense", conversion(row.base_fee, estimated: row.fee_estimated == true))
            }
        } else if row.currency != store.book.base && row.account_currency != store.book.base && row.kind != "adjustment" {
            line(row.report_amount == nil ? "Base Currency Conversion" : "Manual Conversion", conversion(row.base_amount, estimated: row.estimated == true))
        }
    }

    private func value(_ amount: String, _ currency: String) -> String {
        money(amount, currency, hidden: store.hidden)
    }

    private func conversion(_ amount: String?, estimated: Bool) -> String {
        guard let amount else { return "Missing Rate" }
        return (estimated && !store.hidden ? "≈ " : "") + value(amount, store.book.base)
    }

    private func editable(_ field: TransactionField, _ value: String, title: String? = nil, category: CategoryIcon? = nil) -> some View {
        Button { editor = field } label: {
            HStack(spacing: 8) {
                if let category {
                    LabeledContent(field.rawValue) {
                        HStack(spacing: 5) { category; Text(value) }.foregroundStyle(.primary)
                    }.padding(.vertical, 4)
                } else {
                    line(title ?? field.rawValue, value)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(store.busy || deleting || store.readOnly)
        .accessibilityIdentifier("edit-" + field.rawValue)
        .accessibilityHint("Edit " + field.rawValue)
    }

    private func line(_ title: String, _ text: String) -> some View {
        LabeledContent {
            Text(text).multilineTextAlignment(.trailing).foregroundStyle(.primary)
        } label: {
            Text(title).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }

    private func delete(_ row: LedgerRow) {
        guard !deleting, !store.busy else { return }
        deleting = true
        Task { @MainActor in
            do {
                try await store.deleteTransaction(row)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                deleting = false
            }
        }
    }
}
