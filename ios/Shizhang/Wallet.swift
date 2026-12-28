import SwiftUI
import Charts

private func monthName(_ month: String) -> String {
    "\(Calendar.current.shortMonthSymbols[(Int(month.suffix(2)) ?? 1) - 1]) \(month.prefix(4))"
}

private struct MonthMenu: View {
    let month: String
    let choices: [String]
    let select: (String) -> Void

    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { key in
                Button { select(key) } label: {
                    if key == month { Label(monthName(key), systemImage: "checkmark") }
                    else { Text(monthName(key)) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(monthName(month)).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityHint("Select Month")
    }
}

private struct PrivacyButton: View {
    @EnvironmentObject var store: BookStore
    var body: some View {
        Button {
            store.hidden.toggle()
        } label: {
            Label(store.hidden ? "Show Amounts" : "Hide Amounts", systemImage: store.hidden ? "eye.slash" : "eye")
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(Circle())
        }
    }
}

private struct ReportNotes: View {
    var displayed: ReportPeriod? = nil
    @EnvironmentObject var store: BookStore
    var body: some View {
        let period = displayed ?? store.book.report.current
        if store.syncIssue != nil && !store.previewing {
            Button { Task { await store.refresh() } } label: {
                Label("Server ledger connection problem; tap to refresh", systemImage: "exclamationmark.icloud")
            }
        }
        if !period.missing.isEmpty {
            Button { store.openLedger(period.missing, title: "Missing Rates") } label: {
                Label("\(period.missing.count) entries are missing rates and are not counted in statistics", systemImage: "exclamationmark.triangle")
            }
        }
        if !period.estimated.isEmpty {
            Button { store.openLedger(period.estimated, title: "Estimated Rates") } label: {
                Label("\(period.estimated.count) entries use estimated rates", systemImage: "info.circle")
            }
        }
    }
}

private struct MonthCard: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 42
    let period: ReportPeriod
    let washes: [MonthCardWash]
    var isBack = false
    @Binding var comparison: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var month: String { String(period.start.prefix(7)) }
    private var title: String { "\(Calendar.current.shortMonthSymbols[(Int(month.suffix(2)) ?? 1) - 1]) Spending" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if isBack {
                    MonthMenu(month: month, choices: store.book.comparisonMonths) { comparison = $0 }
                        .accessibilityIdentifier("comparison-month")
                } else {
                    Text(monthName(month)).font(.subheadline.weight(.semibold))
                    if store.isDemo {
                        Text("Sample").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isBack {
                    Button { withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { comparison = nil } } label: {
                        Label("Collapse", systemImage: "chevron.up")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonBorderShape(.circle).glassAction()
                    .accessibilityIdentifier("collapse-month")
                } else {
                    PrivacyButton().buttonBorderShape(.circle).glassAction()
                }
            }
            .padding(.leading, 9)
            BaseShortcut(title: title).padding(.leading, 9)
            Button {
                let ids = (period.ids["net"] ?? []) + (period.missingSpending ?? [])
                store.openLedger(ids, title: monthName(month) + " · Spending")
            } label: {
                amount.font(.system(size: headlineSize, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, textSize.isAccessibilitySize ? 0 : 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, 9).padding(.bottom, 14)
            .accessibilityIdentifier(isBack ? "spending-comparison" : "spending-current")
        }
        .padding(12)
        .padding(.bottom, isBack ? 28 : 0)
        .glassGroup()
        .background { MonthCardSurface(washes: washes) }
    }

    private var amount: some View {
        Text(period.spendingUnavailable && !store.hidden ? "Rate Missing" : money(period.totals.net, store.book.base, hidden: store.hidden))
            .lineLimit(1).minimumScaleFactor(0.45).monospacedDigit()
            .contentTransition(.numericText())
    }

}

private struct MonthStack: View {
    @EnvironmentObject private var store: BookStore
    @State private var frontWashes: [MonthCardWash] = []
    @State private var backWashes: [MonthCardWash] = []

    private struct ArtRequest: Equatable {
        let snapshot: UUID
        let month: String
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var reveal: CGFloat = 52
    let front: ReportPeriod
    let back: ReportPeriod
    @Binding var comparison: String?

    var body: some View {
        let height = max(48, reveal)
        let previous = String(back.start.prefix(7))
        VStack(spacing: 0) {
            if comparison == nil {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { comparison = previous }
                } label: {
                    Text(monthName(previous))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 21)
                        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .accessibilityHint("Expand card and select month")
                .accessibilityIdentifier("expand-month")
            } else {
                MonthCard(period: back, washes: backWashes, isBack: true, comparison: $comparison)
                    .padding(.bottom, -28)
            }
            MonthCard(period: front, washes: frontWashes, comparison: $comparison)
                .zIndex(1)
        }
        .background {
            if comparison == nil {
                // The rear panel has the same height as the foreground panel.
                // Only its month header is visible and available to VoiceOver.
                MonthCardSurface(washes: backWashes).padding(.horizontal, 8).padding(.bottom, height)
            }
        }
        .foregroundStyle(Color(red: 0.10, green: 0.11, blue: 0.16))
        .tint(.black)
        .environment(\.colorScheme, .light)
        // The store replaces snapshotID on every book edit or base change.
        // Keep the rear artwork alive when its header expands or collapses.
        .onChange(of: ArtRequest(snapshot: store.snapshotID, month: front.start), initial: true) {
            frontWashes = MonthCardWash.layout(MonthCardShare.shares(in: front))
        }
        .onChange(of: ArtRequest(snapshot: store.snapshotID, month: back.start), initial: true) {
            backWashes = MonthCardWash.layout(MonthCardShare.shares(in: back))
        }
    }
}

private extension View {
    func walletGroup() -> some View {
        padding(.horizontal, 16).padding(.vertical, 4)
            .glassPanel(radius: 24)
    }

    func walletCanvas() -> some View {
        background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }
}

enum HomeSearch: Equatable {
    case idle, typing, results(String)
}

struct HomeSearchPrompt: View {
    @Binding var search: HomeSearch
    @State private var text = ""
    @FocusState private var focused: Bool

    private func cancel() {
        if search == .typing { search = .idle }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture(perform: cancel)
                .accessibilityHidden(true)
            LedgerSearchField(searchText: $text, focus: $focused, prompt: "Search merchants, notes, or ask a question",
                              isQuery: false, showCancel: true, onCancel: cancel)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .top))
                .onSubmit {
                    let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    search = term.isEmpty ? .idle : .results(term)
                }
        }
        .onAppear { focused = true }
        .onChange(of: focused) { _, active in if !active { cancel() } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            cancel()
        }
        .accessibilityAction(.escape, cancel)
    }
}

struct WalletScreen: View {
    @EnvironmentObject var store: BookStore

    // nil is the collapsed state. Its preview always follows the last calendar month.
    @State private var comparison: String?
    @Binding var search: HomeSearch

    var body: some View {
        let front = store.book.homePeriod(store.book.homeMonth)
        let back = store.book.homePeriod(comparison ?? store.book.previousHomeMonth)
        Group {
            if case .results(let term) = search {
                LedgerScreen(initialSearch: term, onCloseSearch: { search = .idle })
            } else {
                home(front: front, back: back)
            }
        }
        .navigationTitle("Shizhang")
        .onChange(of: store.book.homeMonth) { _, _ in comparison = nil }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if case .results = search {
                    PrivacyButton()
                } else {
                    Button("Search", systemImage: "magnifyingglass") { search = .typing }
                        .accessibilityIdentifier("home-search")
                }
                if !store.isServer {
                    Button("New Account", systemImage: "plus.rectangle.on.rectangle") { store.newAccount() }
                }
                Button("Refresh Ledger", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                    .accessibilityIdentifier("home-refresh")
                Button("Settings", systemImage: "gearshape") { store.walletPath.append(.settings) }
                    .accessibilityIdentifier("home-settings")
            }
        }
    }

    private func home(front: ReportPeriod, back: ReportPeriod) -> some View {
        let rows = store.book.todaysRows
        let spending = rows.reduce(into: DailySpending()) { $0.add($1) }
        return List {
            VStack(alignment: .leading, spacing: 16) {
                MonthStack(front: front, back: back, comparison: $comparison)
                ReportNotes(displayed: front).font(.subheadline)
                if comparison != nil, let missing = back.missingSpending, !missing.isEmpty {
                    let title = monthName(String(back.start.prefix(7)))
                    Button { store.openLedger(missing, title: title + " · Missing Rates") } label: {
                        Label("\(title) has \(missing.count) spending entries missing rates, not counted in the total", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                    }
                }
                recentHeader(spending)
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 10, trailing: 18))
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
            recentRows(rows)
                .listRowInsets(EdgeInsets(top: 0, leading: 34, bottom: 0, trailing: 34))
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .contentMargins(.bottom, 26, for: .scrollContent)
        .walletCanvas()
        .refreshable { await store.refresh() }
    }

    private func recentHeader(_ spending: DailySpending) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Recent Transactions").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(spending.label(base: store.book.base, hidden: store.hidden, title: "Today's Spending"))
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityIdentifier("home-today-spending")
            Spacer(minLength: 0)
            Button {
                store.openLedger(nil, title: "")
            } label: {
                HStack(spacing: 6) {
                    Text("Transactions").font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }
                .padding(.horizontal, 4)
            }
            .controlSize(.large).buttonBorderShape(.capsule).glassAction()
            .accessibilityIdentifier("all-transactions")
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func recentRows(_ rows: ArraySlice<LedgerRow>) -> some View {
        if rows.isEmpty {
            ContentUnavailableView {
                Label("No transactions today yet", systemImage: "receipt")
            } actions: {
                if store.book.accounts.isEmpty && !store.isServer { Button("Add Account") { store.newAccount() } }
                else { Button("Add Entry") { store.newEntry() } }
            }
            .listRowBackground(recentBackground(first: true, last: true))
        } else {
            ForEach(rows) { row in
                let first = row.id == rows.first?.id
                let last = row.id == rows.last?.id
                TransactionRow(row: row, compact: true)
                    .overlay(alignment: .bottom) {
                        if !last { Divider().padding(.leading, 52) }
                    }
                    .listRowBackground(recentBackground(first: first, last: last))
            }
        }
    }

    private func recentBackground(first: Bool, last: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: first ? 22 : 0,
                               bottomLeadingRadius: last ? 22 : 0,
                               bottomTrailingRadius: last ? 22 : 0,
                               topTrailingRadius: first ? 22 : 0)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .padding(.horizontal, 18)
    }
}

private struct StatisticsWheels: View {
    @Environment(\.dismiss) private var dismiss
    @State var date: StatisticsDate
    let years: ClosedRange<Int>
    let apply: (StatisticsDate) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(spacing: 0) {
                    Picker("Year", selection: $date.year) {
                        ForEach(years, id: \.self) { year in Text(String(year)).tag(year) }
                    }
                    Picker("Month", selection: $date.month) {
                        Text("———").tag(0)
                        ForEach(1...12, id: \.self) { month in Text("\(month)").tag(month) }
                    }
                    if date.month != 0 {
                        Picker("Day", selection: $date.day) {
                            Text("———").tag(0)
                            ForEach(1..<(date.days + 1), id: \.self) { day in Text("\(day)").tag(day) }
                        }
                    }
                }
                .pickerStyle(.wheel).labelsHidden()
                .onChange(of: date.days) { _, days in date.day = min(date.day, days) }
                Text(date.month == 0 ? "Full Year" : (date.day == 0 ? "Full Month" : "Single Day"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .navigationTitle("Statistics Period").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        date.day = min(date.day, date.days)
                        apply(date)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(346), .large])
        .presentationDragIndicator(.visible)
    }
}

struct StatisticsScreen: View {
    @EnvironmentObject private var store: BookStore
    @State private var choice: StatisticsDate?
    @State private var picking = false

    var body: some View {
        let date = choice ?? StatisticsDate(store.book.homeMonth)
        let report = store.book.statistics(date)
        StatisticsContent(date: date, period: report.current, prior: report.previous, picking: $picking)
            .sheet(isPresented: $picking) {
                let years = store.book.rows.compactMap { Int($0.date.prefix(4)) }
                    + store.budgets.keys.compactMap { Int($0.prefix(4)) }
                let current = StatisticsDate(store.book.homeMonth).year
                let first = min(current - 10, years.min() ?? current, date.year)
                let last = max(current + 1, years.max() ?? current, date.year)
                StatisticsWheels(date: date, years: first...last) { value in
                    choice = value == StatisticsDate(store.book.homeMonth) ? nil : value
                }
            }
    }
}

private struct StatisticsContent: View {
    let date: StatisticsDate
    let period: ReportPeriod
    let prior: ReportPeriod?
    @Binding var picking: Bool
    private var yearly: Bool { date.month == 0 }
    private var unit: String { yearly ? "Month" : "Day" }
    private var priorTitle: String { yearly ? "Last Year" : "Last Month" }
    @EnvironmentObject var store: BookStore
    @State private var cumulative = false
    @State private var selection: Int?
    private var values: [String] { cumulative ? period.cumulative : period.daily }
    private var previous: [String] {
        guard let prior, prior.missing.isEmpty, period.missing.isEmpty else { return [] }
        return cumulative ? prior.cumulative : prior.daily
    }
    private var day: Int { min(max(1, selection ?? values.count), values.count) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { picking = true } label: {
                        HStack(spacing: 6) {
                            Text(date.title).font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("statistics-date")
                    Spacer()
                    if date.day == 0 {
                        Picker("Trend", selection: $cumulative) {
                            Text(yearly ? "By Month" : "By Day").tag(false)
                            Text("Cumulative").tag(true)
                        }
                        .pickerStyle(.segmented).frame(maxWidth: 146)
                    }
                }.padding(.horizontal, 4)
                ReportNotes(displayed: period).font(.subheadline)
                VStack(alignment: .leading, spacing: 10) {
                    StatisticsCurrencyMenu(title: yearly ? "Yearly Net Spending" : (date.day == 0 ? "Monthly Net Spending" : "Daily Net Spending")).padding(.bottom, -6)
                    Button {
                        store.openLedger(period.spendingUnavailable ? period.missingSpending : period.ids["net"] ?? [], title: date.title + " · Net Spending")
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(period.spendingUnavailable && !store.hidden ? "Rate Missing" : money(period.totals.net, store.book.base, hidden: store.hidden))
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .lineLimit(1).minimumScaleFactor(0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    if store.hidden {
                        Button("Show Amounts & Trend", systemImage: "eye") { store.hidden = false }
                            .frame(maxWidth: .infinity, minHeight: 140)
                    } else if date.day == 0 && !values.isEmpty && !period.spendingUnavailable {
                        trend
                        Divider()
                        selectedDay
                    }
                }
                .padding(.vertical, 8).walletGroup()
                if store.hidden {
                    CategoryRanking(date: date, period: period)
                        .walletGroup()
                } else {
                    SpendingSection(date: date, selectedPeriod: period)
                }
                if !store.hidden && date == StatisticsDate(store.book.report.month) {
                    ForEach(store.book.insights.indices, id: \.self) { index in
                        let insight = store.book.insights[index]
                        Button { store.openLedger(insight.ids, title: insight.title) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(insight.title).font(.headline)
                                Text(insight.text).font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).walletGroup()
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 24)
        }
        .walletCanvas().navigationTitle("Statistics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: BookRoute.books) {
                    HStack(spacing: 5) { Image(systemName: "book.closed"); Text("Ledger") }
                }
                .accessibilityIdentifier("open-books")
            }
            ToolbarItem(placement: .topBarTrailing) { PrivacyButton() }
        }
        .refreshable { await store.refresh() }
        .onChange(of: date) { selection = nil }
    }

    private var trend: some View {
        let last = max(values.count, previous.count, 2)
        let ticks = Array(Set([1, last] + stride(from: 6, to: last - 2, by: 5).map { $0 })).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Label(yearly ? "\(date.year)" : "\(date.month)", systemImage: "minus")
                    .foregroundStyle(.blue)
                if !previous.isEmpty {
                    Label(priorTitle, systemImage: "ellipsis").foregroundStyle(.secondary)
                }
            }
            .font(.caption.weight(.medium))
            Chart {
                ForEach(previous.indices, id: \.self) { i in
                    LineMark(x: .value(unit, i + 1), y: .value(priorTitle, Double(previous[i]) ?? 0), series: .value("Period", priorTitle))
                        .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [4, 5]))
                        .foregroundStyle(.secondary.opacity(0.65))
                }
                ForEach(values.indices, id: \.self) { i in
                    LineMark(x: .value(unit, i + 1), y: .value("Net Spending", Double(values[i]) ?? 0), series: .value("Period", "Current"))
                        .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(.blue)
                }
                if day > 0 {
                    RuleMark(x: .value(unit, day)).foregroundStyle(.blue.opacity(0.22))
                    PointMark(x: .value(unit, day), y: .value("Net Spending", Double(values[day - 1]) ?? 0))
                        .symbolSize(65).foregroundStyle(.blue)
                }
            }
            .chartXScale(domain: 1...last)
            // Retain the selected day when the finger lifts so the detail button opens that day's entries.
            .chartXSelection(value: Binding(get: { selection }, set: { newValue in
                if let newValue { selection = min(values.count, max(1, newValue)) }
            }))
            .chartXAxis {
                AxisMarks(values: ticks) { value in
                    AxisValueLabel { if let n = value.as(Int.self) { Text("\(n)\(unit)") } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.notation(.compactName))
                }
            }
            .frame(height: 138)
        }
    }

    @ViewBuilder private var selectedDay: some View {
        if day > 0 {
            let title = (cumulative ? "Through " : "") + "\(unit) \(day)" + (cumulative ? " Cumulative Net Spending" : " Net Spending")
            Button {
                let key = (yearly ? String(date.year) : date.monthKey) + String(format: "-%02d", day)
                let eligible = Set(period.ids["net"] ?? [])
                let rows = store.book.rows.filter { eligible.contains($0.id) && (cumulative ? $0.date.prefix(key.count) <= key : $0.date.hasPrefix(key)) }
                store.openLedger(rows.map(\.id), title: date.title + " · " + title)
            } label: {
                HStack {
                    Text(title).font(.subheadline)
                    Spacer()
                    Text(money(values[day - 1], store.book.base)).font(.system(.headline, design: .rounded))
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tap to view entries; swipe up or down to switch dates")
            .accessibilityAdjustableAction { direction in
                selection = max(1, min(values.count, day + (direction == .increment ? 1 : -1)))
            }
        }
    }
}

struct CategoryRanking: View {
    let date: StatisticsDate
    let period: ReportPeriod
    @EnvironmentObject private var store: BookStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private let previewCount = 5

    private var title: String {
        if date.month == 0 { return "Full-Year Category Net Spending" }
        if date.day != 0 { return "Daily Category Net Spending" }
        return "Category Net Spending"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            rankingHeader
            ranking
        }
        .onChange(of: date) { expanded = false }
        .onChange(of: store.book.base) { expanded = false }
    }

    private var rankingHeader: some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            if period.categories.count > previewCount {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(expanded ? "Collapse" : "Show \(period.categories.count - previewCount) more categories")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("toggle-categories")
            }
        }
    }

    private var ranking: some View {
        let maximum = period.categories.map { abs(Double($0.amount) ?? 0) }.max() ?? 0
        return VStack(spacing: 0) {
            if period.categories.isEmpty {
                ContentUnavailableView(period.spendingUnavailable ? "Add Rates to View Categories" : "No Expenses or Refunds in the Selected Period", systemImage: "chart.bar")
            }
            ForEach(period.categories.prefix(expanded ? period.categories.count : previewCount), id: \.name) { item in
                if item.name != period.categories.first?.name { Divider() }
                Button {
                    store.openLedger(item.ids, title: date.title + " · " + item.name)
                } label: {
                    VStack(spacing: 7) {
                        HStack {
                            CategoryIcon(name: item.name, kind: "expense")
                            Text(item.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Text(money(item.amount, store.book.base, hidden: store.hidden))
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                        if !store.hidden && maximum > 0 {
                            ProgressView(value: abs(Double(item.amount) ?? 0), total: maximum)
                                .tint(decimal(item.amount) < 0 ? .secondary : .blue).accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("category-" + item.name)
            }
        }
    }
}

#if DEBUG
#Preview("Shizhang · Wallet") {
    let store = BookStore()
    BookRoot()
        .environmentObject(store)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onAppear { store.startDemo() }
}
#endif
