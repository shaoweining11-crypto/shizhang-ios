import SwiftUI

private func matchesCurrency(_ code: String, _ query: String) -> Bool {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return term.isEmpty || code.localizedCaseInsensitiveContains(term) || currencyName(code).contains(term)
}

struct PaymentShortcut {
    let name: String
    let open: () -> Void
}

struct EntryChoices: View {
    let choices: [String]
    let currency: String
    let choose: (String) -> Void
    let payment: PaymentShortcut?
    @State private var showing = false
    @State private var query = ""

    private func capsule(_ title: String, placeholder: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption.bold()).fixedSize()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(placeholder ? Color.secondary : Color.primary)
            .frame(maxWidth: payment == nil ? nil : .infinity)
        }
        .controlSize(.large).buttonBorderShape(.capsule).glassAction()
    }

    var body: some View {
        HStack(spacing: 10) {
            currencyButton
            if let payment {
                capsule(payment.name.isEmpty ? "Payment Method" : payment.name,
                        placeholder: payment.name.isEmpty, action: payment.open)
                    .accessibilityLabel("Payment Method")
                    .accessibilityValue(payment.name.isEmpty ? PaymentMethod.none : payment.name)
                    .accessibilityIdentifier("entry-payment")
            }
        }
    }

    private var currencyButton: some View {
        capsule("\(currencyName(currency)) · \(currency)") { query = ""; showing = true }
        .accessibilityLabel("Choose Bookkeeping Currency").accessibilityValue(currency)
        .accessibilityIdentifier("entry-currency")
        .sheet(isPresented: $showing) {
            NavigationStack {
                List(choices.filter { matchesCurrency($0, query) }, id: \.self) { code in
                    Button {
                        choose(code)
                        showing = false
                    } label: {
                        HStack {
                            Text(currencyName(code))
                            Text(code).foregroundStyle(.secondary)
                            Spacer()
                            if code == currency { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.frame(minHeight: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("entry-code-" + code)
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Currency name or code")
                .navigationTitle("Bookkeeping Currency").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showing = false } } }
            }
        }
    }
}

struct BaseShortcut: View {
    @EnvironmentObject var store: BookStore
    let title: String
    var body: some View {
        Button { store.sheet = .currency } label: {
            HStack(spacing: 6) {
                Text(title).font(.subheadline.weight(.medium))
                Text("·").foregroundStyle(.secondary)
                Text(store.book.base).font(.system(.subheadline, design: .rounded, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose Base Currency").accessibilityValue(currencyName(store.book.base))
        .accessibilityIdentifier("base-currency")
    }
}

struct BaseCurrencySheet: View {
    @EnvironmentObject var store: BookStore
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @State private var selection: String
    @State private var error: String?
    @State private var saving = false
    init(current: String) { _selection = State(initialValue: current) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { ExchangeRatesScreen() } label: {
                        Label("Online Lookup & Historical Rates", systemImage: "arrow.left.arrow.right")
                    }.disabled(selection != store.book.base || saving)
                } footer: {
                    Text(selection == store.book.base
                         ? "This device totals in the selected base currency; original currencies are unchanged. Entries missing a rate are not included in totals yet."
                         : "After saving, totals use \(currencyName(selection)); then add the matching rates.")
                }
                Section {
                    ForEach(store.book.currencies.filter { matchesCurrency($0, query) }, id: \.self) { code in
                        Button { selection = code } label: {
                            HStack(spacing: 10) {
                                Text(currencyName(code)).font(.body.weight(.medium))
                                Text(code).font(.system(.subheadline, design: .rounded)).foregroundStyle(.secondary)
                                Spacer()
                                if selection == code {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                                }
                            }
                            .frame(minHeight: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(saving || store.busy)
                        .accessibilityIdentifier("base-code-" + code)
                        .accessibilityAddTraits(selection == code ? .isSelected : [])
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Currency name or code")
            .navigationTitle("Base Currency").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: commit) {
                        if saving { ProgressView() } else { Text("Save").fontWeight(.semibold) }
                    }.disabled(saving || store.busy || selection == store.book.base)
                }
            }
            .alert("Could Not Switch Base Currency", isPresented: Binding(get: {error != nil}, set: { if !$0 {error = nil} })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .interactiveDismissDisabled(saving)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func commit() {
        saving = true
        Task {
            do { try await store.changeBase(selection); dismiss() }
            catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

struct RateNavigation: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            ExchangeRatesScreen()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}
