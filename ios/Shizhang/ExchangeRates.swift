import SwiftUI

private extension BookRate {
    var exchangeKey: String { "\(date)/\(currency)/\(base)" }
    var quotation: String { "1 \(currency) = \(rate) \(base)" }
}

private struct RateSession: Identifiable {
    let id = UUID()
    let original: BookRate?
}

private struct RateReplacement: Identifiable {
    let id = UUID()
    let original: BookRate
    let replacement: BookRate
}

private struct QuoteRequest: Identifiable {
    let id = UUID()
    let from: String
    let to: String
    let day: String
}

private extension BookStore {
    var rateRestriction: String? {
        if busy { return "The ledger is syncing; please wait." }
        return nil
    }
}

struct ExchangeRatesScreen: View {
    @EnvironmentObject private var store: BookStore
    #if DEBUG
    @State private var session: RateSession? = ProcessInfo.processInfo.arguments.contains("-add-rate") ? RateSession(original: nil) : nil
    #else
    @State private var session: RateSession?
    #endif

    private var rates: [BookRate] {
        let base = store.book.base
        return (store.book.rates ?? []).filter { $0.currency == base || $0.base == base }
            .sorted { a, b in
                if a.date != b.date { return a.date > b.date }
                if a.base == base && b.base != base { return true }
                if a.base != base && b.base == base { return false }
                return a.exchangeKey < b.exchangeKey
            }
    }

    var body: some View {
        let history = rates
        List {
            Section {
                LabeledContent("Base Currency", value: store.book.base)
                Button("Add Rate", systemImage: "plus.circle") { session = RateSession(original: nil) }
                    .disabled(store.rateRestriction != nil || !store.book.currencies.contains { $0 != store.book.base })
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let reason = store.rateRestriction {
                        Label(reason, systemImage: "info.circle")
                    }
                    if store.isDemo { Text("The initial rates in the sample ledger are for demonstration only.") }
                    else { Text("Supplementary rates apply only on this device. If no online quote is available, enter them manually.") }
                    Text("The ledger prefers actual settlement amounts. When conversion is needed, it uses the rate from the transaction day or the most recent earlier one. When back-filling old entries, you can set the effective date to the transaction day or earlier.")
                }
            }
            if history.isEmpty {
                ContentUnavailableView("No Matching Rates", systemImage: "arrow.left.arrow.right",
                    description: Text("If you only record in \(store.book.base), no rates are needed."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(history, id: \.exchangeKey) { rate in
                        Button { session = RateSession(original: rate) } label: {
                            rateLabel(rate)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.rateRestriction != nil || store.hidden)
                        .accessibilityHint(store.hidden ? "Show amounts to edit" : "Edit rate")
                    }
                } header: {
                    Text("Historical Rates · \(history.count)")
                } footer: {
                    if store.hidden {
                        Text("Rate values are hidden. Tap the eye icon at the top right to view or edit.")
                    } else {
                        Text("When both directions are quoted on the same day, the quote targeting \(store.book.base) is preferred. USD and USDT rates are set separately.")
                    }
                }
            }
        }
        .navigationTitle("Historical Rates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(store.hidden ? "Show Amounts" : "Hide Amounts", systemImage: store.hidden ? "eye.slash" : "eye") {
                    store.hidden.toggle()
                }
            }
        }
        .sheet(item: $session) { session in
            ExchangeRateEditor(original: session.original, book: store.book).environmentObject(store)
        }
    }

    private func rateLabel(_ rate: BookRate) -> some View {
        HStack(spacing: 12) {
            Image(systemName: rate.base == store.book.base ? "arrow.down.left" : "arrow.up.right")
                .font(.subheadline.weight(.medium)).foregroundStyle(.teal)
                .frame(width: 36, height: 36).background(Color.teal.opacity(0.11), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(store.hidden ? "1 \(rate.currency) = •••••• \(rate.base)" : rate.quotation)
                    .font(.system(.body, design: .rounded, weight: .medium)).monospacedDigit()
                    .multilineTextAlignment(.leading)
                Text("Effective \(rate.date)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if store.rateRestriction == nil && !store.hidden {
                Image(systemName: "pencil").font(.subheadline).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }.padding(.vertical, 6).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

private struct ExchangeRateEditor: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var enteringRate: Bool
    let original: BookRate?
    let home: String
    @State private var foreign: String
    @State private var inverse: Bool
    @State private var day: Date
    @State private var input: String
    @State private var replacement: RateReplacement?
    @State private var saving = false
    @State private var error: String?
    @State private var request: QuoteRequest?
    @State private var quote: RateQuote?
    @State private var lookupError: String?
    @State private var applied = false

    init(original: BookRate?, book: BookState) {
        self.original = original
        home = book.base
        let inverse = original?.currency == book.base
        let other = inverse ? original?.base : original?.currency
        _foreign = State(initialValue: other ?? book.currencies.first { $0 != book.base } ?? "")
        _inverse = State(initialValue: inverse)
        _day = State(initialValue: BookDate.parse(original?.date ?? book.today) ?? Date())
        _input = State(initialValue: original?.rate ?? "")
    }

    private var source: String { original?.currency ?? (inverse ? home : foreign) }
    private var target: String { original?.base ?? (inverse ? foreign : home) }
    private var effective: String { original?.date ?? BookDate.key(day) }
    private var current: BookRate? {
        store.book.rates?.first { $0.date == effective && $0.currency == source && $0.base == target }
    }
    private var reciprocalExists: Bool {
        store.book.rates?.contains { $0.date == effective && $0.currency == target && $0.base == source } == true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if original != nil {
                        LabeledContent("Effective Date", value: effective)
                        LabeledContent("Quote Direction", value: "\(source) → \(target)")
                    } else {
                        DatePicker("Effective Date", selection: $day, displayedComponents: .date)
                        Picker("Foreign Currency", selection: $foreign) {
                            ForEach(store.book.currencies.filter { $0 != home }, id: \.self) { code in
                                Text("\(currencyName(code)) · \(code)").tag(code)
                            }
                        }.onChange(of: foreign) { _, _ in input = "" }
                        Picker("Quote Direction", selection: $inverse) {
                            Text("\(foreign) → \(home)").tag(false)
                            Text("\(home) → \(foreign)").tag(true)
                        }.pickerStyle(.segmented)
                            .onChange(of: inverse) { _, _ in input = "" }
                    }
                } footer: {
                    if original != nil { Text("Only the value can be changed when editing. To change the date or direction, add a new rate.") }
                }
                Section {
                    HStack(spacing: 8) {
                        Text("1 \(source) =").foregroundStyle(.secondary)
                        TextField("Rate", text: Binding(get: { input }, set: { input = $0; applied = false }))
                            .keyboardType(.decimalPad).focused($enteringRate)
                            .multilineTextAlignment(.trailing).monospacedDigit()
                            .accessibilityLabel("How much \(target) 1 \(source) buys")
                        Text(target).foregroundStyle(.secondary)
                    }.font(.system(.body, design: .rounded, weight: .medium)).frame(minHeight: 44)
                } header: {
                    Text("Effective Rate")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Enter a number greater than 0 with at most 12 decimal places. After saving, historical entries using this rate are reconverted.")
                        if current != nil && original == nil {
                            Label("A quote in this direction already exists for that day; you will be asked to confirm replacing it before saving.", systemImage: "info.circle")
                        }
                        if reciprocalExists {
                            Text("A reverse quote already exists for that day. Both records are kept; conversion prefers \(foreign) → \(home).")
                        }
                        if let reason = store.rateRestriction, !saving { Text(reason) }
                    }
                }
                onlineSection
            }
            .disabled(saving)
            .task(id: request?.id) {
                if let request { await lookup(request) }
            }
            .onChange(of: effective) { _, _ in clearQuote() }
            .onChange(of: source) { _, _ in clearQuote() }
            .onChange(of: target) { _, _ in clearQuote() }
            .navigationTitle(original == nil ? "Add Rate" : "Edit Rate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: prepare) {
                        if saving { ProgressView().controlSize(.small) }
                        else { Text("Save").fontWeight(.semibold) }
                    }.disabled(saving || store.rateRestriction != nil || input.isEmpty || foreign.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { enteringRate = false }
                }
            }
            .alert("Replace Existing Rate?", isPresented: Binding(get: { replacement != nil },
                  set: { if !$0 { replacement = nil } }), presenting: replacement) { match in
                Button("Replace", role: .destructive) { save(match.replacement, replacing: match.original) }
                Button("Cancel", role: .cancel) {}
            } message: { match in
                Text("\(match.original.date)\nOriginal quote  \(match.original.quotation)\nNew quote  \(match.replacement.quotation)\nHistorical entries depending on this rate will be reconverted.")
            }
            .alert("Could Not Save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }.interactiveDismissDisabled(saving)
    }

    private var onlineSection: some View {
        Section {
            Button {
                enteringRate = false
                clearQuote()
                request = QuoteRequest(from: source, to: target, day: effective)
            } label: {
                HStack {
                    Label(request == nil ? "Online Lookup" : "Looking Up…", systemImage: "globe")
                    Spacer()
                    if request != nil { ProgressView().controlSize(.small) }
                }
            }
            .disabled(request != nil || foreign.isEmpty)
            if let quote {
                LabeledContent("Source", value: quote.source)
                LabeledContent("Actual Quote Date", value: quote.date)
                if quote.date != effective {
                    Text("No quote for the selected date. The rate below is from \(quote.date) and takes effect from \(effective) once saved.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("1 \(source) = \(quote.rate) \(target)")
                    .font(.system(.headline, design: .rounded)).monospacedDigit()
                Button {
                    enteringRate = false
                    input = quote.rate
                    applied = true
                } label: {
                    Label(applied ? "Filled In, Pending Save" : "Fill In", systemImage: applied ? "checkmark" : "arrow.up.to.line")
                }.disabled(applied)
            } else if let lookupError {
                Text("\(lookupError) You can enter the rate manually.").font(.subheadline).foregroundStyle(.secondary)
            }
        } footer: {
            Text("The lookup sends only the currency and date. After tapping Fill In, check the rate, then tap Save to write it to the ledger.")
        }
    }

    private func clearQuote() {
        if applied { input = "" }
        applied = false
        request = nil
        quote = nil
        lookupError = nil
    }

    private func lookup(_ query: QuoteRequest) async {
        defer { if request?.id == query.id { request = nil } }
        do {
            let result = try await OnlineRates.lookup(from: query.from, to: query.to, date: query.day)
            guard !Task.isCancelled, request?.id == query.id,
                  query.from == source, query.to == target, query.day == effective else { return }
            guard BookDate.parse(result.date) != nil, result.date <= query.day else {
                throw BookError("The returned quote date does not apply to the selected date.")
            }
            quote = result
        } catch {
            guard !Task.isCancelled, request?.id == query.id else { return }
            lookupError = error.localizedDescription
        }
    }

    private func prepare() {
        guard !saving, replacement == nil, store.rateRestriction == nil else { return }
        enteringRate = false
        do {
            let number = try normalizedRate()
            let match = current
            if let original, match?.id != original.id || match?.rate != original.rate {
                throw BookError("The original rate has changed. Please close and reopen this record.")
            }
            if match != nil && store.hidden {
                throw BookError("A rate in this direction already exists for that day. Please show amounts, then check and edit the original record.")
            }
            if let match, decimal(number) == decimal(match.rate) {
                throw BookError("The same quote is already saved for that day; no need to add it again.")
            }
            let rate = BookRate(date: effective, currency: source, base: target, rate: number, id: match?.id)
            if let match {
                replacement = RateReplacement(original: match, replacement: rate)
            } else {
                save(rate, replacing: nil)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ rate: BookRate, replacing previous: BookRate?) {
        guard !saving else { return }
        guard store.book.base == home, rate.currency != rate.base, current?.exchangeKey == previous?.exchangeKey,
              current?.id == previous?.id, current?.rate == previous?.rate else {
            error = "The ledger or rates have changed; please return to the list and check again."
            return
        }
        if let reason = store.rateRestriction { error = reason; return }
        saving = true
        Task { @MainActor in
            do {
                try await store.saveRate(rate)
                dismiss()
            } catch {
                saving = false
                self.error = error.localizedDescription
            }
        }
    }

    private func normalizedRate() throws -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: posix)
        if let mark = Locale.current.decimalSeparator, mark != "." {
            text = text.replacingOccurrences(of: mark, with: ".")
        }
        guard text.count <= 50, text.range(of: #"^(?:[0-9]+(?:\.[0-9]{0,12})?|\.[0-9]{1,12})$"#,
                                            options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: posix), value > 0, value < 10_000_000_000 else {
            throw BookError("Please enter a rate greater than 0 and less than 10 billion, with at most 12 decimal places.")
        }
        return NSDecimalNumber(decimal: value).stringValue
    }
}
