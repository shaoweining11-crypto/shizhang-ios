import SwiftUI

struct BooksScreen: View {
    @EnvironmentObject private var store: BookStore
    @State private var result: (snapshot: UUID, spending: CurrencySpending)?

    var body: some View {
        let snapshot = store.snapshotID
        List {
            if let result, result.snapshot == snapshot {
                totals(result.spending)
            } else {
                ProgressView("Summarizing…")
            }
        }
        .navigationTitle("Ledger")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(store.hidden ? "Show Amounts" : "Hide Amounts", systemImage: store.hidden ? "eye.slash" : "eye") {
                    store.hidden.toggle()
                }
            }
        }
        .refreshable { await store.refresh() }
        .task(id: snapshot) {
            guard result?.snapshot != snapshot else { return }
            let book = store.book
            let spending = await Task.detached(priority: .userInitiated) {
                CurrencySpending(book)
            }.value
            guard !Task.isCancelled, snapshot == store.snapshotID else { return }
            result = (snapshot, spending)
        }
    }

    @ViewBuilder private func totals(_ spending: CurrencySpending) -> some View {
        Section {
            if spending.amounts.isEmpty {
                Text("No spending records yet").foregroundStyle(.secondary)
            }
            ForEach(spending.amounts.keys.sorted(), id: \.self) { code in
                Button {
                    store.openLedger(spending.ids[code] ?? [], title: code + " · Total Spending")
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(code).font(.headline)
                            Text(currencyName(code)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        value(spending.amounts[code] ?? 0, code: code)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spending-" + code)
            }
            HStack {
                Text(spending.missing.isEmpty ? "Total Spending" : "Converted Subtotal")
                Spacer()
                if spending.missing.count > 0 && spending.convertedCount == 0 {
                    Text("Rate Missing")
                } else {
                    value(spending.total, code: "USDT")
                }
                Text("USDT")
            }
            .font(.headline).padding(.vertical, 8)
            .accessibilityIdentifier("spending-usdt-total")
        } header: {
            Text("All Time · Spending by Currency")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if !spending.missing.isEmpty {
                    Button {
                        store.openLedger(spending.missing, title: "Missing USDT Rates")
                    } label: {
                        Label("\(spending.missing.count) entries are missing rates and are not included in the USDT total", systemImage: "exclamationmark.triangle")
                    }
                }
                Text("Refunds offset expenses; transfers count fees only. USDT is shown merged into USD at 1:1, and totals use each entry's original converted amount or historical rate.")
            }
        }
    }

    private func value(_ amount: Decimal, code: String) -> some View {
        let digits = BookCurrency.digits(code == "USD" ? "USDT" : code)
        return Text(store.hidden ? "••••••" : amount.formatted(.number.locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(min(2, digits)...digits))))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
    }
}
