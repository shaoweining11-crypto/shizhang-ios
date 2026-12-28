import SwiftUI

struct PhoneAmountPad: View {
    @Binding var amount: String
    let currency: String
    let choose: (String) -> Void
    let payment: PaymentShortcut?
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var tapCount = 0
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", ".", "0", "⌫"]
    private var symbol: String { ["CNY": "¥", "USD": "$", "SGD": "S$", "USDT": "₮"][currency] ?? currency }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 10) {
                EntryChoices(choices: BookCurrency.codes, currency: currency, choose: choose, payment: payment)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(symbol).font(.system(size: 30, weight: .regular, design: .rounded))
                    Text(amount.isEmpty ? "0" : amount)
                        .font(.system(size: 64, weight: .regular, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                }
                .lineLimit(1).minimumScaleFactor(0.3).frame(maxWidth: .infinity, minHeight: 88)
                .accessibilityElement(children: .ignore).accessibilityLabel("Amount, \(currency) \(amount.isEmpty ? "0" : amount)")
            }.padding(.top, 8)
            keysGrid.glassGroup()

        }
        .sensoryFeedback(.selection, trigger: tapCount)
    }

    private var keysGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: 3), spacing: 14) {
            ForEach(keys, id: \.self) { key in
                Button { press(key) } label: {
                    Group {
                        if key == "⌫" { Image(systemName: "delete.left").font(.system(size: 24, weight: .regular)) }
                        else { Text(key).font(.system(size: 34, weight: .regular)) }
                    }
                    // The system circle style adds its own insets around the label.
                    .frame(width: 54, height: 54)
                    .contentShape(Circle())
                }
                .buttonBorderShape(.circle).glassAction().foregroundStyle(.primary)
                .accessibilityLabel(key == "⌫" ? "Delete One Digit" : key == "." ? "Decimal Point" : key)
                .accessibilityIdentifier("cash-key-\(key)")
            }
        }.frame(maxWidth: 302)
    }

    private func press(_ key: String) {
        var next = amount
        if key == "⌫" { if !next.isEmpty { next.removeLast() } }
        else if key == "." { if BookCurrency.digits(currency) > 0 && !next.contains(".") { next = (next.isEmpty ? "0" : next) + "." } }
        else {
            let parts = next.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count > 1 && parts[1].count >= (BookCurrency.digits(currency)) { return }
            if parts.count == 1 && next.count >= 14 { return }
            next = next == "0" ? key : next + key
        }
        guard amount != next else { return }
        withAnimation(calm ? nil : .spring(response: 0.26, dampingFraction: 0.72)) { amount = next }
        tapCount += 1
    }
}
