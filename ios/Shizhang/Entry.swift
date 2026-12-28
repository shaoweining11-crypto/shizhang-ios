import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Exact values shared by the two editors

private struct EntryIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum EntryValue {
    static let locale = Locale(identifier: "en_US_POSIX")

    static func day(_ input: String) -> Date {
        let parts = input.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return Date() }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
        return Calendar(identifier: .gregorian).date(from: components) ?? Date()
    }

    static func dateString(_ day: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        return String(format: "%04d-%02d-%02d", calendar.component(.year, from: day),
                      calendar.component(.month, from: day), calendar.component(.day, from: day))
    }

    static func text(_ input: String, _ title: String, limit: Int) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { throw EntryIssue("Please remove line breaks, tabs, or other control characters.") }
        guard value.unicodeScalars.count <= limit else { throw EntryIssue("\(title) is limited to \(limit) characters.") }
        return value
    }

    // A decimal keypad can produce a localized decimal mark. Never parse a
    // monetary field through Double, and never round an over-precise input.
    static func number(_ input: String, _ code: String, _ title: String,
                       signed: Bool = false, zero: Bool = false) throws -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: locale)
            .replacingOccurrences(of: "−", with: "-")
        if let mark = Locale.current.decimalSeparator, mark != "." {
            value = value.replacingOccurrences(of: mark, with: ".")
        }
        guard !value.isEmpty else { throw EntryIssue("Please enter \(title).") }
        guard value.count <= 50, value.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#,
                                             options: .regularExpression) != nil else {
            throw EntryIssue("Please enter \(title) as a number, without currency symbols or thousands separators.")
        }
        let precision = BookCurrency.digits(code)
        let fraction = value.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first ?? ""
        guard fraction.dropFirst(precision).allSatisfy({ $0 == "0" }) else {
            throw EntryIssue("\(title) supports at most \(precision) decimal places.")
        }
        guard let decimal = Decimal(string: value, locale: locale), !decimal.isNaN,
              abs(decimal) < Decimal(100_000_000_000_000 as Int64) else {
            throw EntryIssue("\(title) is outside the recordable range.")
        }
        if !signed && decimal < 0 { throw EntryIssue("\(title) cannot be negative.") }
        if !zero && decimal == 0 { throw EntryIssue("\(title) cannot be zero.") }
        return NSDecimalNumber(decimal: decimal).stringValue
    }

    static func decimal(_ text: String) -> Decimal {
        Decimal(string: text, locale: locale) ?? 0
    }

    static func symbol(_ currency: String) -> String {
        ["CNY": "¥", "SGD": "S$", "USD": "US$", "USDT": "₮"][currency] ?? currency
    }

    static func invert(_ text: String) -> String {
        if text.hasPrefix("-") || text.hasPrefix("−") { return String(text.dropFirst()) }
        return "-" + (text.hasPrefix("+") ? String(text.dropFirst()) : text)
    }
}

private enum EntryKind: String, CaseIterable, Identifiable {
    case expense, income, transfer, refund, adjustment
    var id: String { rawValue }
    var title: String {
        switch self {
        case .expense: return "Expense"
        case .income: return "Income"
        case .transfer: return "Transfer"
        case .refund: return "Refund"
        case .adjustment: return "Balance Adjustment"
        }
    }
    var hasCategory: Bool { self == .expense || self == .income }
    var accountCurrencyOnly: Bool { self == .transfer || self == .adjustment }
    var serverSupported: Bool { self == .expense || self == .income || self == .refund }
    var amountTitle: String { self == .transfer ? "Transfer Amount" : title + " Amount" }
}

private struct EntryDraft {
    var kind: EntryKind = .expense
    var day = Date()
    var accountID = 0, targetID = 0, parentID = 0
    var amount = "", currency = "", settled = "", received = "", fee = "", quote = ""
    var merchant = "", category = "", note = ""
    var paymentMethod = ""
    var remember = false

    mutating func setAccount(_ account: LedgerAccount, accounts: [LedgerAccount]) {
        accountID = account.id
        currency = account.currency
        if !accounts.contains(where: { $0.id == targetID && $0.id != accountID }) {
            targetID = accounts.first(where: { $0.id != accountID })?.id ?? 0
        }
        received = ""
        settled = ""
        fee = ""
        quote = ""
    }

    mutating func useOriginal(_ row: LedgerRow, resetAmount: Bool) {
        parentID = row.id
        accountID = row.account_id
        currency = row.currency
        merchant = row.merchant
        category = row.category
        if resetAmount { amount = "" }
        quote = ""
        settled = ""
        if EntryValue.dateString(day) < row.date { day = EntryValue.day(row.date) }
    }

    mutating func prepare(book: BookState, existing: LedgerRow?, refund: LedgerRow?) {
        day = EntryValue.day(book.today)
        if let account = book.accounts.first(where: { !$0.historical }) ?? book.accounts.first {
            setAccount(account, accounts: book.accounts)
        }
        if let row = existing {
            kind = EntryKind(rawValue: row.kind) ?? .expense
            day = EntryValue.day(row.date)
            accountID = row.account_id
            currency = row.currency
            amount = row.amount
            merchant = row.merchant
            category = row.category
            (paymentMethod, note) = row.payment
            parentID = row.refund_of ?? 0
            settled = row.currency == row.account_currency ? "" : row.settlement_amount
            quote = row.report_amount ?? ""
            targetID = row.to_account_id ?? book.accounts.first(where: { $0.id != row.account_id })?.id ?? 0
            received = row.to_amount ?? ""
            fee = EntryValue.decimal(row.fee) == 0 ? "" : row.fee
        } else if let refund {
            kind = .refund
            useOriginal(refund, resetAmount: true)
        }
    }
}

// MARK: - Reusable native sheet components

private extension View {
    func entryCard() -> some View {
        self.padding(.horizontal, 16).padding(.vertical, 2).glassPanel(radius: 23)
    }

    @ViewBuilder func entryNumberPad() -> some View {
        #if os(iOS)
        self.keyboardType(.decimalPad).autocorrectionDisabled()
        #else
        self
        #endif
    }
}

private struct EntryFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let confirm: String
    let busy: Bool
    let blocked: Bool
    let message: String?
    @Binding var error: String?
    let submit: () -> Void
    var cash = false
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let message {
                        Label(message, systemImage: blocked ? "exclamationmark.circle" : "info.circle")
                            .font(.subheadline).foregroundStyle(blocked ? Color.orange : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if cash { content }
                    else { VStack(spacing: 16) { content }.glassGroup() }
                }
                .frame(maxWidth: 600)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .disabled(busy)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: cash ? .systemBackground : .systemGroupedBackground).ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if cash {
                    Button(action: submit) {
                        if busy { ProgressView() }
                        else { Label(confirm, systemImage: "arrow.right") }
                    }
                    .glassAction(prominent: true)
                    .controlSize(.large).buttonBorderShape(.capsule).tint(.green)
                    .disabled(busy || blocked).accessibilityLabel(confirm)
                    .accessibilityIdentifier("cash-next")
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(Color(uiColor: .systemBackground))
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !cash { Button(action: submit) {
                        if busy { ProgressView().controlSize(.small) }
                        else { Text(confirm).fontWeight(.semibold) }
                    }
                    .disabled(busy || blocked)
                    .accessibilityLabel(busy ? "Saving" : confirm) }
                }
                #if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    }
                }
                #endif
            }
        }
        .interactiveDismissDisabled(busy)
        .alert("Could Not Save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }
}

private struct EntryLine<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    let name: String
    let icon: String
    var category: CategoryIcon? = nil
    @ViewBuilder var content: Content

    var body: some View {
        let row = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: 12))
        row {
            Label {
                Text(name).font(.subheadline.weight(.medium))
            } icon: {
                Group {
                    if let category { category }
                    else { Image(systemName: icon) }
                }.font(.body).foregroundStyle(.secondary).frame(width: 21)
            }.fixedSize(horizontal: true, vertical: false)
            content
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
                .accessibilityLabel(name)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .padding(.vertical, size.isAccessibilitySize ? 7 : 0)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.trailing)
    }
}

private struct EntryAmount: View {
    @Binding var amount: String
    let title: String
    let currency: String
    let choices: [String]
    let signed: Bool
    let choose: (String) -> Void
    var payment: PaymentShortcut?

    private var pointSize: CGFloat {
        switch amount.count {
        case ...7: return 54
        case 8...11: return 37
        case 12...16: return 26
        default: return 19
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(EntryValue.symbol(currency)).font(.system(size: pointSize * 0.6, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text(amount.isEmpty ? "0.00" : amount)
                    .hidden().accessibilityHidden(true).lineLimit(1).truncationMode(.head)
                    .frame(minWidth: 64, minHeight: 64)
                    .overlay {
                        TextField(title, text: $amount, prompt: Text("0.00"))
                            .textFieldStyle(.plain).multilineTextAlignment(.center)
                            .entryNumberPad().accessibilityLabel("\(title), \(currency)")
                            .frame(minHeight: 44)
                    }
            }
            .font(.system(size: pointSize, weight: .semibold, design: .rounded)).monospacedDigit()
            HStack(spacing: 10) {
                if signed {
                    Button { amount = EntryValue.invert(amount) } label: {
                        Image(systemName: "plus.forwardslash.minus").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Toggle Sign")
                }
                if choices.count > 1 {
                    EntryChoices(choices: choices, currency: currency, choose: choose, payment: payment)
                } else {
                    Text(currency).foregroundStyle(.secondary).frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Transaction editor

private extension EntryDraft {
    mutating func changeKind(to value: EntryKind, book: BookState) {
        guard value != kind else { return }
        if kind == .refund || value == .refund {
            amount = ""
            merchant = ""
        }
        kind = value
        paymentMethod = ""
        parentID = 0
        remember = false
        category = ""
        if let source = book.accounts.first(where: { $0.id == accountID }) {
            setAccount(source, accounts: book.accounts)
        }
    }

    func payload(book: BookState, existing: LedgerRow?, isServer: Bool = false) throws -> [String: Any] {
        guard book.currencies.contains(currency) else { throw EntryIssue("Please choose a bookkeeping currency.") }
        let date = EntryValue.dateString(day)
        let value = try EntryValue.number(amount, currency, kind.amountTitle, signed: kind == .adjustment)
        let payee = try EntryValue.text(merchant, "Merchant", limit: 200)
        let tag = try EntryValue.text(category, "Category", limit: 40)
        var item: [String: Any] = [
            "kind": kind.rawValue, "account_id": accountID, "date": date,
            "currency": currency, "amount": value, "merchant": payee, "category": tag,
            "note": try EntryValue.text(note, "Note", limit: 1000)
        ]
        if kind == .expense {
            item["note"] = try PaymentMethod.encode(paymentMethod, note: item["note"] as? String ?? "")
        }
        if let existing { item["id"] = existing.id }
        // The CSV endpoint takes an original amount and code. A currency's
        // first transaction need not have an existing account ID on the phone.
        if isServer {
            if kind.accountCurrencyOnly, existing?.kind == kind.rawValue {
                item["account_id"] = nil
                if kind == .transfer {
                    guard let target = existing?.to_currency else { throw EntryIssue("Missing destination currency.") }
                    item["to_currency"] = target
                    item["to_amount"] = try EntryValue.number(received, target, "Received Amount")
                    item["fee"] = fee.isEmpty ? "0" : try EntryValue.number(fee, currency, "Fee", zero: true)
                }
                return item
            }
            guard kind.serverSupported else { throw EntryIssue("The server does not support this type yet.") }
            item["account_id"] = nil
            if kind != .refund || parentID == 0 { return item }
        }
        guard let source = book.accounts.first(where: { $0.id == accountID }) else {
            throw EntryIssue("Please choose an account.")
        }
        guard date >= source.opening_date else {
            throw EntryIssue("The transaction date cannot be earlier than the opening date \(source.opening_date) of \"\(source.name)\".")
        }
        if kind.hasCategory && remember {
            guard !payee.isEmpty, !tag.isEmpty, tag != "Uncategorized" else {
                throw EntryIssue("Please enter a merchant and a specific category, or turn off \"Remember This Category\".")
            }
            item["remember"] = true
        }
        if !isServer && currency != source.currency {
            item["settlement_amount"] = try EntryValue.number(settled, source.currency, "Actual Settlement Amount")
        }
        if !isServer && !kind.accountCurrencyOnly && currency != book.base && source.currency != book.base {
            let input = quote.trimmingCharacters(in: .whitespacesAndNewlines)
            item["report_amount"] = input.isEmpty ? "" : try EntryValue.number(input, book.base, "Converted Amount")
        }
        if kind == .transfer {
            guard let target = book.accounts.first(where: { $0.id == targetID && $0.id != accountID }) else {
                throw EntryIssue("Please choose a different destination account.")
            }
            guard date >= target.opening_date else {
                throw EntryIssue("The transfer date cannot be earlier than the opening date \(target.opening_date) of \"\(target.name)\".")
            }
            item["to_account_id"] = target.id
            if target.currency != source.currency {
                item["to_amount"] = try EntryValue.number(received, target.currency, "Actual Received Amount")
            }
            let input = fee.trimmingCharacters(in: .whitespacesAndNewlines)
            item["fee"] = input.isEmpty ? "0" : try EntryValue.number(input, source.currency, "Fee", zero: true)
        }
        if kind == .refund && !(isServer && parentID == 0) && !(existing?.kind == "refund" && existing?.refund_of == nil && parentID == 0) {
            guard let row = book.rows.first(where: { $0.id == parentID && $0.kind == "expense" }),
                  row.id != existing?.id, row.account_id == source.id, row.currency == currency else {
                throw EntryIssue("Please choose the original expense to refund.")
            }
            guard date >= row.date else { throw EntryIssue("The refund date cannot be earlier than the original expense date \(row.date).") }
            let available = Self.remaining(row, rows: book.rows, excluding: existing?.id)
            guard EntryValue.decimal(value) <= available else {
                throw EntryIssue("This expense still has \(money(available.stringForBook(currency), currency)) refundable.")
            }
            item["refund_of"] = row.id
        }
        return item
    }

    static func remaining(_ row: LedgerRow, rows: [LedgerRow], excluding id: Int?) -> Decimal {
        rows.reduce(EntryValue.decimal(row.amount)) { result, refund in
            refund.refund_of == row.id && refund.id != id ? result - EntryValue.decimal(refund.amount) : result
        }
    }
}

private struct EntryExpensePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private let expenses: [LedgerRow]
    private let refunded: [Int: Decimal]
    let select: (LedgerRow) -> Void

    init(rows: [LedgerRow], excluding id: Int?, select: @escaping (LedgerRow) -> Void) {
        var totals: [Int: Decimal] = [:]
        for row in rows where row.id != id {
            if let parent = row.refund_of { totals[parent, default: 0] += EntryValue.decimal(row.amount) }
        }
        refunded = totals
        expenses = rows.filter {
            $0.kind == "expense" && $0.id != id && EntryValue.decimal($0.amount) > totals[$0.id, default: 0]
        }
        self.select = select
    }

    private var results: [LedgerRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return expenses }
        return expenses.filter {
            [$0.displayName, $0.date, $0.account_name, $0.amount, $0.note, $0.category, "#\($0.id)"]
                .contains(where: { $0.localizedStandardContains(text) })
        }
    }

    var body: some View {
        let rows = results
        NavigationStack {
            List(rows) { row in
                Button {
                    select(row)
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.displayName).font(.body.weight(.medium)).lineLimit(1)
                            Text("\(row.date) · \(row.account_name)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        let left = EntryValue.decimal(row.amount) - refunded[row.id, default: 0]
                        Text(money(left.stringForBook(row.currency), row.currency))
                            .font(.body.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                    }.padding(.vertical, 5).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No Refundable Expenses" : "Expense Not Found",
                                           systemImage: "doc.text.magnifyingglass")
                }
            }
            .navigationTitle("Select Original Expense")
            .searchable(text: $query, prompt: "Merchant, account, amount, or date")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

enum TransactionField: String, Identifiable {
    case edit = "Edit Entry", refund = "Record Refund", date = "Transaction Date", category = "Category"
    case merchant = "Merchant", note = "Note", amount = "Amount", account = "Account"
    case payment = "Payment Method"
    var id: String { rawValue }
}

private struct CustomCategory: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: BookStore
    let kind: String
    let choose: (String) -> Void
    @State private var name = ""
    @State private var emoji = "🏷️"
    @State private var error: String?
    private let icons = ["🏷️","🍜","🥤","☕️","🍓","🛒","🛍️","👕","💄","🧴","🏠","💡","📱","🚕","🚇","⛽️","✈️","🏖️","🎬","🎮","🎤","🎨","📚","🎓","🏋️","⚽️","🐾","🍼","💊","🦷","🌷","🎁","❤️","💼","💰","🧧","💳","📈","🛠️","✨"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Text(emoji).font(.title)
                        TextField("Category Name", text: $name)
                            .accessibilityIdentifier("category-name")
                    }.padding().glassPanel(radius: 21)
                    Text("Choose Icon").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))], spacing: 10) {
                        ForEach(icons, id: \.self) { icon in
                            Button { emoji = icon } label: {
                                Text(icon).font(.title2).frame(width: 46, height: 46)
                                    .background(emoji == icon ? Color.accentColor.opacity(0.16) : .clear, in: Circle())
                            }.accessibilityAddTraits(emoji == icon ? .isSelected : [])
                        }
                    }
                    Text("Icons are stored on this device. Using the same category name updates the icon without changing historical statistics.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }.padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Custom Category").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        do {
                            let title = try EntryValue.text(name, "Category", limit: 40)
                            guard !title.isEmpty else { throw EntryIssue("Please enter a category name.") }
                            try store.saveCategory(title, emoji: emoji, kind: kind)
                            choose(title)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct CategoryGrid: View {
    @Binding var selection: String
    let kind: String
    let choices: [String]
    @State private var adding = false

    var body: some View {
        VStack(spacing: 16) {
            Button { adding = true } label: {
                Label("Custom Category", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .glassAction()
            .accessibilityIdentifier("custom-category")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94))], spacing: 10) {
                ForEach(choices, id: \.self) { name in
                    let selected = selection == name
                    Button { selection = name } label: {
                        VStack(spacing: 6) {
                            CategoryIcon(name: name, kind: kind).font(.title3)
                            Text(name).font(.subheadline).lineLimit(2)
                        }
                        .foregroundStyle(selected ? Color.white : .primary)
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .background(selected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .sheet(isPresented: $adding) {
            CustomCategory(kind: kind) { selection = $0 }
        }
    }
}

struct CategoryIcon: View {
    @EnvironmentObject private var store: BookStore
    let name: String
    let kind: String

    var body: some View {
        Group {
            if let emoji = store.categoryEmoji(name, kind: kind) {
                Text(emoji)
            } else {
                Image(systemName: categorySymbol(name))
            }
        }
        .accessibilityHidden(true)
    }
}

struct PaymentNameEditor {
    var presented = false
    var previous: String?
    var input = ""

    mutating func open(_ name: String? = nil) {
        previous = name
        input = name ?? ""
        presented = true
    }
}

struct PaymentNameAlert: ViewModifier {
    @EnvironmentObject private var store: BookStore
    @Binding var editor: PaymentNameEditor
    @Binding var issue: String?
    var onSave: ((String?, String) -> Void)?

    func body(content: Content) -> some View {
        let previous = editor.previous
        content.alert(previous == nil ? "Add Payment Method" : "Rename Payment Method", isPresented: $editor.presented) {
            TextField("e.g. CMB 1234, Salary Card, or Alipay", text: $editor.input)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button(previous == nil ? (onSave == nil ? "Add" : "Add and Select") : "OK") {
                let input = editor.input
                Task {
                    do {
                        var names = store.paymentMethods
                        let value = try PaymentMethod.checkedName(input, excluding: names.filter { $0 != previous })
                        if let previous {
                            guard let index = names.firstIndex(of: previous) else {
                                throw BookError("The payment methods have changed; please choose again.")
                            }
                            names[index] = value
                        } else { names.append(value) }
                        try await store.savePaymentMethods(names)
                        issue = nil
                        onSave?(previous, value)
                    } catch { issue = error.localizedDescription }
                }
            }
        } message: {
            Text("Enter only a nickname or the card's last digits; never a full card number.")
        }
    }
}

private struct PaymentChoices: View {
    @EnvironmentObject private var store: BookStore
    @Binding var selection: String
    var onSelect: () -> Void = {}
    @State private var editor = PaymentNameEditor()
    @State private var issue: String?

    private func choice(_ name: String, icon: String) -> some View {
        Button {
            selection = name
            onSelect()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(.secondary)
                Text(name.isEmpty ? PaymentMethod.none : name).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer()
                if selection == name {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                }
            }.frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == name ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                choice("", icon: "minus.circle")
                Divider()
                choice(PaymentMethod.cash, icon: "banknote")
            }.entryCard()
            VStack(spacing: 0) {
                ForEach(PaymentMethod.visibleCustomNames(store.paymentMethods), id: \.self) { name in
                    HStack {
                        choice(name, icon: "creditcard")
                        Menu {
                            Button("Rename", systemImage: "pencil") {
                                editor.open(name)
                            }
                            Button("Remove from List", systemImage: "trash", role: .destructive) {
                                Task {
                                    do {
                                        try await store.savePaymentMethods(store.paymentMethods.filter { $0 != name })
                                    } catch { issue = error.localizedDescription }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                        }.accessibilityLabel("Manage " + name)
                    }
                    Divider()
                }
                if !selection.isEmpty && selection != PaymentMethod.cash && !store.paymentMethods.contains(selection) {
                    choice(selection, icon: "clock")
                    Divider()
                }
                Button {
                    editor.open()
                } label: {
                    Label("Add a Bank Card or Custom Method", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                }.accessibilityIdentifier("payment-add")
            }.entryCard()
            Text(store.paymentStatus + "Saved entries keep their original names.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 12)
            if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
        }
        .disabled(store.busy)
        .modifier(PaymentNameAlert(editor: $editor, issue: $issue) { previous, value in
            if previous == nil || previous == selection { selection = value }
            if previous == nil { onSelect() }
        })
    }
}

struct TransactionEditor: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    let field: TransactionField
    @State private var choosingCategory = false
    @State private var choosingPayment = false
    let existing: LedgerRow?
    let refund: LedgerRow?
    @State private var draft = EntryDraft()
    @State private var prepared = false
    @State private var busy = false
    @State private var error: String?
    @State private var pickingOriginal = false
    @State private var addingAccount = false
    @State private var amountStage = true
    @State private var scanning = false
    @State private var receipt: ReceiptDraft?
    @State private var duplicateConfirmation = false
    @State private var autoAfterScan = false

    init(existing: LedgerRow? = nil, refund: LedgerRow? = nil, field: TransactionField = .edit) {
        self.field = field
        self.existing = existing
        self.refund = refund
    }

    private var source: LedgerAccount? { store.book.accounts.first { $0.id == draft.accountID } }
    private var target: LedgerAccount? { store.book.accounts.first { $0.id == draft.targetID } }
    private var original: LedgerRow? {
        guard draft.parentID != 0 else { return nil }
        return store.book.rows.first { $0.id == draft.parentID }
    }
    private var historicalRefund: Bool {
        existing?.kind == "refund" && existing?.refund_of == nil && draft.kind == .refund
    }
    private var serverRefundOptional: Bool { store.isServer && draft.kind == .refund }
    private func setCurrency(_ code: String) {
        guard code != draft.currency else { return }
        draft.currency = code
        draft.settled = ""
        draft.quote = ""
        if store.isServer {
            draft.accountID = store.book.accounts.first(where: { $0.currency == code })?.id ?? 0
        }
    }

    private var canEditKind: Bool { draft.kind.serverSupported || existing?.kind == draft.kind.rawValue }
    private var blocked: Bool {
        !prepared || (!store.isServer && source == nil) || (draft.kind == .transfer && target == nil)
            || (store.isServer && (!canEditKind || store.serverVersion == nil))
            || (draft.kind == .refund && !historicalRefund && !serverRefundOptional && original == nil)
            || store.busy
    }
    private var message: String? {
        if store.isServer && store.serverVersion == nil && !store.busy {
            return "Please close the editor and refresh to check the server entries, to avoid duplicate entries."
        }
        if !store.isServer && store.book.accounts.isEmpty { return "Create an account first to start bookkeeping." }
        if store.isServer && !canEditKind { return "The server does not support this entry type yet." }
        if draft.kind == .transfer && target == nil { return "A transfer needs two different accounts." }
        if historicalRefund { return "The historical monthly sheet is not linked to an original expense; this refund's original link state will be kept." }
        if serverRefundOptional {
            return "Refunds offset spending. After choosing the original expense, the original-order link is also submitted if the server provides a stable identifier."
        }
        return nil
    }

    private var paymentShortcut: PaymentShortcut? {
        guard draft.kind == .expense else { return nil }
        return PaymentShortcut(name: draft.paymentMethod) { choosingPayment = true }
    }

    private var cashStage: Bool { amountStage && existing == nil && refund == nil && draft.kind.hasCategory }

    var body: some View {
        EntryFrame(title: existing != nil ? field.rawValue : (refund == nil ? "Add Entry" : "Record Refund"),
                   confirm: cashStage ? "Next" : "Save", busy: busy, blocked: blocked, message: message, error: $error, submit: submit, cash: cashStage) {
            if existing != nil && field != .edit {
                fieldEditor
            } else if store.isServer || source != nil {
                if refund == nil && !(store.isServer && draft.kind.accountCurrencyOnly) { kindSelector }
                if cashStage {
                    PhoneAmountPad(amount: clearingQuote(\.amount), currency: draft.currency, choose: setCurrency, payment: paymentShortcut)
                    HStack {
                        if !store.isServer {
                            Picker("Payment Account", selection: Binding(get: { draft.accountID }, set: { id in
                                if let account = store.book.accounts.first(where: { $0.id == id }) {
                                    draft.setAccount(account, accounts: store.book.accounts)
                                }
                            })) {
                                ForEach(store.book.accounts) { Text("\($0.name) · \($0.currency)").tag($0.id) }
                            }.pickerStyle(.menu).tint(.primary)
                            Spacer()
                        }
                        Button { scanning = true } label: { Label("Recognize Screenshot", systemImage: "viewfinder") }
                            .buttonStyle(.plain)
                    }.font(.subheadline).frame(minHeight: 44)
                } else {
                    if let receipt { ReceiptReview(receipt: receipt) }
                    if draft.kind == .refund && !historicalRefund { originalSection }
                    EntryAmount(amount: clearingQuote(\.amount), title: draft.kind.amountTitle, currency: draft.currency,
                                choices: draft.kind.hasCategory || historicalRefund || (serverRefundOptional && original == nil)
                                    ? store.book.currencies : [],
                                signed: draft.kind == .adjustment, choose: setCurrency, payment: paymentShortcut)
                    if draft.kind.hasCategory { classification }
                    accountSection
                }
            }
            if !store.busy && !store.isServer && (store.book.accounts.isEmpty || (draft.kind == .transfer && target == nil)) {
                Button { addingAccount = true } label: {
                    Label("New Account", systemImage: "plus.circle").frame(minHeight: 44)
                }
            }
        }
        .onAppear {
            guard !prepared else { return }
            draft.prepare(book: store.book, existing: existing, refund: refund)
            if store.isServer && existing == nil && refund == nil {
                setCurrency(store.book.base)
            }
            prepared = true
            if let pending = store.receipt {
                apply(pending, accountID: store.receiptAccountID ?? draft.accountID, automatic: false)
                store.receipt = nil
                store.receiptAccountID = nil
            }
        }
        .sheet(isPresented: $choosingPayment) {
            NavigationStack {
                ScrollView {
                    PaymentChoices(selection: $draft.paymentMethod) { choosingPayment = false }.padding(16)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle("Payment Method").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { choosingPayment = false } }
                }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $choosingCategory) {
            NavigationStack {
                ScrollView { categoryGrid.padding(16) }
                    .background(Color(uiColor: .systemGroupedBackground))
                    .navigationTitle("Select Category").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { choosingCategory = false } }
                    }
            }
        }
        .sheet(isPresented: $scanning, onDismiss: {
            if autoAfterScan { autoAfterScan = false; save() }
        }) { ReceiptImportSheet(accountID: draft.accountID, accept: apply).environmentObject(store) }
        .confirmationDialog("The ledger already has this screenshot, or a same-day entry with the same merchant and amount", isPresented: $duplicateConfirmation, titleVisibility: .visible) {
            Button("It Is a Different Entry; Save Anyway") { save() }
            Button("Go Back and Check", role: .cancel) {}
        }
        .sheet(isPresented: $pickingOriginal) {
            EntryExpensePicker(rows: store.book.rows, excluding: existing?.id) { row in
                draft.useOriginal(row, resetAmount: true)
            }
        }
        .sheet(isPresented: $addingAccount, onDismiss: {
            if let selected = source ?? store.book.accounts.first {
                draft.setAccount(selected, accounts: store.book.accounts)
            }
        }) { AccountEditor().environmentObject(store) }
    }

    @ViewBuilder private var kindSelector: some View {
        Picker("Entry Type", selection: Binding(get: { draft.kind }, set: { value in
            let currency = draft.currency
            draft.changeKind(to: value, book: store.book)
            if store.isServer { setCurrency(currency) }
        })) {
            ForEach(EntryKind.allCases.filter { !store.isServer || $0.serverSupported }) { kind in
                Text(kind == .adjustment ? "Adjust" : kind.title).tag(kind)
            }
        }.pickerStyle(.segmented)
    }

    private func apply(_ result: ReceiptDraft, accountID: Int, automatic: Bool) {
        receipt = result
        draft.changeKind(to: EntryKind(rawValue: result.kind) ?? .expense, book: store.book)
        var targetAccount = store.book.accounts.first(where: { $0.id == accountID })
        if store.isServer, !result.currency.isEmpty, targetAccount?.currency != result.currency,
           let matching = store.book.accounts.first(where: { $0.currency == result.currency }) {
            targetAccount = matching
        }
        if let account = targetAccount { draft.setAccount(account, accounts: store.book.accounts) }
        draft.amount = result.amount
        if !result.currency.isEmpty { setCurrency(result.currency) }
        draft.day = EntryValue.day(result.date)
        draft.merchant = result.merchant
        draft.category = store.book.rules?.first { merchantKey($0.merchant) == merchantKey(result.merchant) }?.category ?? result.category
        draft.note = result.note
        amountStage = false
        let resolvedID = targetAccount?.id ?? accountID
        let duplicate = store.receiptDuplicate(result, accountID: resolvedID)
        if duplicate { receipt?.warnings.append("Possible duplicate bill; please check existing entries first.") }
        autoAfterScan = automatic && result.canAutoSave && !duplicate && targetAccount?.currency == result.currency
    }

    private func submit() {
        if cashStage {
            do { _ = try EntryValue.number(draft.amount, draft.currency, "Amount"); amountStage = false }
            catch { self.error = error.localizedDescription }
        } else if let receipt, store.receiptDuplicate(receipt, accountID: draft.accountID) {
            duplicateConfirmation = true
        } else { save() }
    }

    private func clearingQuote<Value: Equatable>(_ key: WritableKeyPath<EntryDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: key] }, set: { newValue in
            guard draft[keyPath: key] != newValue else { return }
            draft[keyPath: key] = newValue
            draft.quote = ""
        })
    }

    private var originalSection: some View {
        VStack(spacing: 0) {
            EntryLine(name: "Original Expense", icon: "link") {
                if let original {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(original.displayName).lineLimit(1)
                        Text("\(original.date) · \(money(original.amount, original.currency))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button("Select Original Expense") { pickingOriginal = true }
                }
            }
            if let original {
                Divider()
                let left = EntryDraft.remaining(original, rows: store.book.rows, excluding: existing?.id)
                let value = left.stringForBook(original.currency)
                HStack {
                    Text("\(money(value, original.currency)) refundable").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Refund All") { draft.amount = value; draft.quote = "" }.disabled(left <= 0)
                }.frame(minHeight: 48)
                if refund == nil {
                    Divider()
                    Button("Change Original Expense") { pickingOriginal = true }.frame(minHeight: 44)
                }
            }
        }.entryCard()
    }

    @ViewBuilder private var fieldEditor: some View {
        switch field {
        case .date:
            DatePicker("Transaction Date", selection: clearingQuote(\.day), displayedComponents: .date)
                .datePickerStyle(.graphical).entryCard()
        case .category:
            categoryGrid
        case .merchant:
            merchantLine.entryCard()
        case .note:
            TextField("Note", text: $draft.note, axis: .vertical)
                .lineLimit(3...8).padding(.vertical, 12).entryCard()
        case .amount:
            EntryAmount(amount: clearingQuote(\.amount), title: draft.kind.amountTitle, currency: draft.currency,
                        choices: [], signed: draft.kind == .adjustment, choose: setCurrency)
            if draft.currency != source?.currency && !store.isServer {
                EntryLine(name: "Actual Settlement", icon: "creditcard") {
                    TextField("Required", text: clearingQuote(\.settled)).entryNumberPad()
                }.entryCard()
            }
        case .account:
            accountSection
        case .payment:
            PaymentChoices(selection: $draft.paymentMethod)
        case .edit, .refund:
            EmptyView()
        }
    }

    private var categoryGrid: some View {
        CategoryGrid(selection: $draft.category, kind: draft.kind.rawValue, choices: categories)
    }

    private var categories: [String] {
        let custom = store.customCategories[draft.kind.rawValue]?.keys.sorted() ?? []
        let common = draft.kind == .income ? ["Salary", "Bonus", "Interest", "Red Packet"] : ["Dining", "Transport", "Shopping", "Entertainment", "Housing"]
        let more = draft.kind == .income
            ? ["Part-time", "Investment Income", "Rental Income", "Reimbursement", "Business Income", "Resale", "Other Income"]
            : ["Supermarket", "Takeout", "Coffee & Tea", "Daily Goods", "Clothing", "Beauty", "Electronics", "Utilities", "Telecom", "Subscriptions",
               "Travel", "Medical", "Education", "Fitness", "Pets", "Childcare", "Social", "Car", "Repairs", "Insurance", "Financial Services"] + store.book.categories
        let defaults = common + custom + more
        var seen = Set<String>()
        var result = defaults.filter { !$0.isEmpty && seen.insert($0).inserted }
        for row in store.book.rows where row.kind == draft.kind.rawValue && !row.category.isEmpty {
            if seen.insert(row.category).inserted { result.append(row.category) }
        }
        return result
    }

    private var suggestedCategory: String? {
        let name = draft.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let match = store.book.rules?.first(where: {
            $0.merchant.localizedCaseInsensitiveCompare(name) == .orderedSame
        }), match.category != draft.category else { return nil }
        return match.category
    }

    private var classification: some View {
        let choices = categories
        let quick = choices.prefix(draft.kind == .expense ? 5 : 4)
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(quick, id: \.self) { name in
                        let selected = draft.category == name
                        Button { draft.category = name } label: {
                            VStack(spacing: 5) {
                                CategoryIcon(name: name, kind: draft.kind.rawValue)
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                                    .frame(width: 42, height: 42)
                                    .background(selected ? Color.accentColor : Color.accentColor.opacity(0.09), in: Circle())
                                Text(name).font(.caption.weight(.medium))
                                    .foregroundStyle(selected ? Color.accentColor : .primary)
                            }.frame(minWidth: 47)
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.vertical, 14)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            EntryLine(name: "Category", icon: "tag", category: draft.category.isEmpty ? nil :
                        CategoryIcon(name: draft.category, kind: draft.kind.rawValue)) {
                HStack(spacing: 4) {
                    TextField("Select or enter a category", text: $draft.category)
                    Button {
                        choosingCategory = true
                    } label: {
                        Image(systemName: "chevron.down.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel("All Categories").accessibilityIdentifier("all-categories")
                }
            }
            Divider()
            merchantLine
            if let suggestion = suggestedCategory {
                Button { draft.category = suggestion } label: {
                    Label("Categorized as \"\(suggestion)\" by merchant rule", systemImage: "wand.and.stars")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
            if !store.isDemo && !store.isServer && (!draft.merchant.isEmpty || draft.remember) {
                Divider()
                Toggle("Remember This Category", isOn: $draft.remember).font(.subheadline).frame(minHeight: 50)
            }
        }.entryCard()
    }

    private var merchantLine: some View {
        let name = draft.kind == .transfer ? "Transfer Summary" : (draft.kind == .adjustment ? "Adjustment Reason" : "Merchant")
        return EntryLine(name: name, icon: draft.kind.accountCurrencyOnly ? "text.alignleft" : "bag") {
            TextField(draft.kind.accountCurrencyOnly ? "Optional" : "Merchant or counterparty", text: $draft.merchant)
        }
    }

    private var accountSection: some View {
        VStack(spacing: 0) {
            if draft.kind == .expense {
                Button { choosingPayment = true } label: {
                    EntryLine(name: "Payment Method", icon: "creditcard") {
                        HStack(spacing: 6) {
                            Text(draft.paymentMethod.isEmpty ? PaymentMethod.none : draft.paymentMethod)
                                .foregroundStyle(draft.paymentMethod.isEmpty ? Color.secondary : Color.primary)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityLabel("Payment Method")
                .accessibilityValue(draft.paymentMethod.isEmpty ? PaymentMethod.none : draft.paymentMethod)
                .accessibilityIdentifier("payment-method")
                Divider()
            }
            if store.isServer && draft.kind == .transfer, let target {
                EntryLine(name: "Received · \(target.currency)", icon: "banknote") {
                    TextField("Required", text: $draft.received).entryNumberPad()
                }
                Divider()
                EntryLine(name: "Fee · \(draft.currency)", icon: "creditcard") {
                    TextField("0", text: $draft.fee).entryNumberPad()
                }
                Divider()
            }
            if !store.isServer, let source {
                EntryLine(name: draft.kind == .transfer ? "Source Account" : "Account", icon: "wallet.pass") {
                    if draft.kind == .refund && !historicalRefund && (!store.isServer || original != nil) {
                        Text(original == nil ? "Follows the original expense" : "\(source.name) · \(source.currency)").foregroundStyle(.secondary)
                    } else {
                        Picker("Account", selection: Binding(get: { draft.accountID }, set: { id in
                            if let selected = store.book.accounts.first(where: { $0.id == id }), id != source.id {
                                draft.setAccount(selected, accounts: store.book.accounts)
                            }
                        })) {
                            ForEach(store.book.accounts) { row in
                                Text("\(row.name) · \(row.currency)").tag(row.id)
                            }
                        }.labelsHidden().pickerStyle(.menu)
                    }
                }
                if draft.kind == .transfer, let target {
                    Divider()
                    EntryLine(name: "Destination Account", icon: "arrow.down.left") {
                        Picker("Destination Account", selection: $draft.targetID) {
                            ForEach(store.book.accounts.filter { $0.id != source.id }) { row in
                                Text("\(row.name) · \(row.currency)").tag(row.id)
                            }
                        }.labelsHidden().pickerStyle(.menu)
                            .onChange(of: draft.targetID) { _, _ in draft.received = "" }
                    }
                    if target.currency != source.currency {
                        Divider()
                        EntryLine(name: "Received · \(target.currency)", icon: "banknote") {
                            TextField("Required", text: $draft.received).entryNumberPad()
                        }
                    }
                    Divider()
                    EntryLine(name: "Fee · \(source.currency)", icon: "receipt") {
                        TextField("0.00", text: $draft.fee).entryNumberPad()
                    }
                }
                if draft.currency != source.currency {
                    Divider()
                    EntryLine(name: "Actual Settlement · \(source.currency)", icon: "creditcard") {
                        TextField("Required", text: clearingQuote(\.settled)).entryNumberPad()
                    }
                }
                if !store.isServer && !draft.kind.accountCurrencyOnly && draft.currency != store.book.base && source.currency != store.book.base {
                    Divider()
                    EntryLine(name: "Converted · \(store.book.base)", icon: "globe") {
                        TextField("Optional", text: $draft.quote).entryNumberPad()
                    }
                }
                Divider()
            }
            EntryLine(name: "Transaction Date", icon: "calendar") {
                DatePicker("Transaction Date", selection: clearingQuote(\.day), displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.compact)
            }
            if !draft.kind.hasCategory {
                Divider()
                merchantLine
            }
            Divider()
            EntryLine(name: "Note", icon: "pencil.line") {
                TextField("Optional", text: $draft.note, axis: .vertical).lineLimit(1...6)
            }
        }.entryCard()
    }

    private func save() {
        guard !busy, !blocked else { return }
        busy = true
        Task { @MainActor in
            do {
                let item = try draft.payload(book: store.book, existing: existing, isServer: store.isServer)
                try await store.saveTransaction(item, original: receipt?.original)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}

// MARK: - Account editor

struct AccountEditor: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    @State private var name = ""
    @State private var kind = "bank"
    @State private var currency = ""
    @State private var opening = ""
    @State private var day = EntryValue.day("2000-01-01")

    private var code: String { currency.isEmpty ? store.book.base : currency }

    var body: some View {
        EntryFrame(title: "New Account", confirm: "Create", busy: busy, blocked: store.busy,
                   message: nil, error: $error, submit: save) {
            EntryAmount(amount: $opening, title: "Opening Balance", currency: code, choices: store.book.currencies,
                        signed: true) { currency = $0 }
            VStack(spacing: 0) {
                EntryLine(name: "Account Name", icon: "wallet.pass") {
                    TextField("e.g. Everyday Savings Card", text: $name)
                }
                Divider()
                EntryLine(name: "Account Type", icon: "square.grid.2x2") {
                    Picker("Account Type", selection: $kind) {
                        Label("Savings Card", systemImage: "building.columns").tag("bank")
                        Label("Credit Card", systemImage: "creditcard").tag("credit")
                        Label("E-Wallet", systemImage: "wallet.pass").tag("wallet")
                        Label("Cash", systemImage: "banknote").tag("cash")
                        Label("Other Account", systemImage: "tray").tag("other")
                    }.pickerStyle(.menu).labelsHidden()
                }
                Divider()
                EntryLine(name: "Opening Date", icon: "calendar") {
                    DatePicker("Opening Date", selection: $day, displayedComponents: .date)
                        .labelsHidden().datePickerStyle(.compact)
                }
            }.entryCard()
            Text("The opening balance may be left empty; enter debts as negative numbers. An account can only record entries on or after its opening date.")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func save() {
        guard !busy, !store.busy else { return }
        busy = true
        Task { @MainActor in
            do {
                let title = try EntryValue.text(name, "Account Name", limit: 50)
                guard !title.isEmpty else { throw EntryIssue("Please enter an account name.") }
                let input = opening.trimmingCharacters(in: .whitespacesAndNewlines)
                let balance = try EntryValue.number(input.isEmpty ? "0" : input, code, "Opening Balance", signed: true, zero: true)
                try await store.saveAccount([
                    "name": title, "kind": kind, "currency": code,
                    "opening_balance": balance, "opening_date": EntryValue.dateString(day)
                ])
                dismiss()
            } catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}
