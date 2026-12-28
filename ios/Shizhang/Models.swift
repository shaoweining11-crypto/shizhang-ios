import Foundation

// Fifty fiat currencies and the existing USDT ledger. Keep the most-used
// codes first, and use the same list for input, decoding and reporting.
enum BookCurrency {
    static let entries: [(String, String)] = [
        ("CNY", "Chinese Yuan"), ("SGD", "Singapore Dollar"), ("USD", "US Dollar"),
        ("USDT", "Tether"), ("EUR", "Euro"), ("JPY", "Japanese Yen"),
        ("GBP", "Pound Sterling"), ("HKD", "Hong Kong Dollar"), ("TWD", "New Taiwan Dollar"),
        ("MOP", "Macanese Pataca"), ("KRW", "South Korean Won"), ("THB", "Thai Baht"),
        ("MYR", "Malaysian Ringgit"), ("IDR", "Indonesian Rupiah"), ("VND", "Vietnamese Dong"),
        ("PHP", "Philippine Peso"), ("INR", "Indian Rupee"), ("AUD", "Australian Dollar"),
        ("CAD", "Canadian Dollar"), ("NZD", "New Zealand Dollar"), ("CHF", "Swiss Franc"),
        ("RUB", "Russian Ruble"), ("AED", "UAE Dirham"), ("SAR", "Saudi Riyal"),
        ("TRY", "Turkish Lira"), ("BRL", "Brazilian Real"), ("MXN", "Mexican Peso"),
        ("ZAR", "South African Rand"), ("SEK", "Swedish Krona"), ("NOK", "Norwegian Krone"),
        ("DKK", "Danish Krone"), ("PLN", "Polish Zloty"), ("CZK", "Czech Koruna"),
        ("HUF", "Hungarian Forint"), ("RON", "Romanian Leu"), ("ISK", "Icelandic Krona"),
        ("ILS", "Israeli New Shekel"), ("KWD", "Kuwaiti Dinar"), ("QAR", "Qatari Riyal"),
        ("BHD", "Bahraini Dinar"), ("OMR", "Omani Rial"), ("EGP", "Egyptian Pound"),
        ("PKR", "Pakistani Rupee"), ("BDT", "Bangladeshi Taka"), ("LKR", "Sri Lankan Rupee"),
        ("KZT", "Kazakhstani Tenge"), ("ARS", "Argentine Peso"), ("CLP", "Chilean Peso"),
        ("COP", "Colombian Peso"), ("PEN", "Peruvian Sol"), ("NGN", "Nigerian Naira"),
    ]
    static let codes = entries.map { $0.0 }
    static let names = Dictionary(uniqueKeysWithValues: entries)
    static func digits(_ code: String) -> Int {
        switch code {
        case "USDT": 8
        case "KWD", "BHD", "OMR": 3
        case "JPY", "KRW", "VND", "ISK", "CLP": 0
        default: 2
        }
    }
}

func currencyName(_ code: String) -> String { BookCurrency.names[code] ?? code }

struct BookState: Codable {
    var today, revision, base: String
    var accounts: [LedgerAccount]
    var rows: [LedgerRow]
    var categories, currencies: [String]
    var report: BookReport
    var insights: [BookInsight]
    var sync_id: String?
    var remote: RemoteInfo?
    var rates: [BookRate]?
    var rules: [BookRule]?
    var highWater: [String:Int]?
    struct RemoteInfo: Codable { var backup: String? }
}

struct BookRate: Codable {
    var date, currency, base, rate: String
    var id: Int? = nil
}
struct BookRule: Codable { var merchant, category: String }
struct LedgerAccount: Identifiable, Codable {
    var id: Int
    var name, kind, currency, balance, opening_balance, opening_date: String
    var historical: Bool
}
// A CSV service SID is stable across rebuilds. Keep its JSON type and never
// substitute the transient transaction number used in the rebuilt archive.
enum ServerEntryID: Codable, Equatable {
    case text(String), number(Int)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let id = try? value.decode(Int.self) { self = .number(id) }
        else { self = .text(try value.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let id): try value.encode(id)
        case .text(let id): try value.encode(id)
        }
    }
    var wireValue: Any? {
        switch self {
        case .number(let id): return id > 0 ? id : nil
        case .text(let id): return id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : id
        }
    }
}

// Keep payment labels readable in the existing CSV/XLSX notes column. Only
// expenses use the prefix. An empty prefix escapes a note that starts like one.
enum PaymentMethod {
    static let cash = "Cash"
    static let none = "None"
    private static let prefix = "[Shizhang payment: "

    // Older clients can still have a custom Cash entry on the server. Hide it
    // behind the built-in row without removing it from synchronized data.
    static func visibleCustomNames(_ names: [String]) -> [String] {
        names.filter { $0 != cash }
    }

    static func preservingCash(in edited: [String], original: [String]) -> [String] {
        guard let index = original.firstIndex(of: cash) else { return edited }
        var result = edited
        result.insert(cash, at: min(index, result.count))
        return result
    }

    static func checkedName(_ input: String, excluding names: [String]) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw BookError("Please enter a payment method name.") }
        guard name.unicodeScalars.count <= 32 else { throw BookError("Names are limited to 32 characters.") }
        guard name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !name.contains("]") else { throw BookError("Names cannot contain control characters, line breaks, or a right bracket \"]\".") }
        guard name.filter(\.isNumber).count < 12 else { throw BookError("Use a short card name and the last digits only; do not enter a full card number.") }
        guard !([none, cash, "Change"] + names).contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { throw BookError("A payment method with this name already exists; please choose another name.") }
        return name
    }

    static func encode(_ name: String, note: String) throws -> String {
        guard !name.isEmpty || note.hasPrefix(prefix) else { return note }
        let value = prefix + name + "]" + (note.isEmpty ? "" : " " + note)
        guard value.unicodeScalars.count <= 1000 else { throw BookError("Please shorten the note to leave room for the payment method.") }
        return value
    }

    static func decode(_ value: String) -> (name: String, note: String) {
        guard value.hasPrefix(prefix), let end = value.firstIndex(of: "]") else { return ("", value) }
        let name = String(value[..<end].dropFirst(prefix.count))
        let rest = value[value.index(after: end)...]
        guard name.unicodeScalars.count <= 32, rest.isEmpty || rest.first == " " else { return ("", value) }
        return (name, String(rest.dropFirst()))
    }
}

struct LedgerRow: Identifiable, Codable {
    var id: Int
    var kind, date, account_name, merchant, amount, currency, category, note, settlement_amount, fee, account_currency: String
    var account_id: Int
    var to_account_id, refund_of: Int?
    var sid: ServerEntryID?
    var serverTime: String?
    var receiptCount: Int?
    var to_amount, report_amount, base_amount, to_account_name, to_currency, base_fee: String?
    var estimated, fee_estimated: Bool?
    var rate_date, fee_rate_date: String?
    var rate_id, fee_rate_id: Int?
    // The server returns only the current base's override. A local book keeps
    // every override with its original currency when switching report bases.
    var manualAmounts: [String:String]?
    var workbook: WorkbookValue?
    struct WorkbookValue: Codable {
        let date, amount, currency, quote: String
        let estimated: Bool
    }
    var sources: [Source]?
    struct Source: Codable { var source: String? }
    var payment: (name: String, note: String) {
        kind == "expense" ? PaymentMethod.decode(note) : ("", note)
    }
    var displayName: String {
        if !merchant.isEmpty { return merchant }
        if kind == "transfer" { return account_name + " → " + (to_account_name ?? "") }
        return category.isEmpty ? typeName : category
    }
    var typeName: String {
        ["expense":"Expense","income":"Income","refund":"Refund","transfer":"Transfer","adjustment":"Balance Adjustment"][kind] ?? kind
    }
}
struct BookReport: Codable {
    var month: String
    var current, previous: ReportPeriod
    var fullPrevious: ReportPeriod?
    var fullBeforePrevious: ReportPeriod?
}
struct BookTotals: Codable {
    var net, income, balance, expense, refund: String
}
struct ReportPeriod: Codable {
    var start, end: String
    var totals: BookTotals
    var ids: [String:[Int]]
    var categories: [CategoryTotal]
    var daily, cumulative: [String]
    var estimated: [Int]
    var missing: [Int] { ids["missing"] ?? [] }
    var missingSpending: [Int]?
}
struct CategoryTotal: Codable { var name, amount: String; var ids: [Int] }
struct BookInsight: Codable { var title, text, period: String; var ids: [Int] }

struct BookError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum BookDate {
    static var calendar: Calendar { Calendar(identifier: .gregorian) }
    static func key(_ date: Date = Date()) -> String {
        let p = calendar.dateComponents([.year,.month,.day], from: date)
        return String(format: "%04d-%02d-%02d",p.year ?? 0,p.month ?? 0,p.day ?? 0)
    }
    static func parse(_ string: String) -> Date? {
        let p = string.split(separator:"-").compactMap { Int($0) }
        guard p.count == 3, let date = calendar.date(from: DateComponents(year:p[0], month:p[1], day:p[2])),
              key(date) == string else { return nil }
        return date
    }
    static func shifted(_ month: String, _ delta: Int) -> String {
        guard let date = parse(month + "-01"), let result = calendar.date(byAdding:.month,value:delta,to:date) else { return month }
        return String(key(result).prefix(7))
    }
    static var currentMonth: String { String(key().prefix(7)) }
}

func decimal(_ value: String) -> Decimal {
    Decimal(string:value,locale:Locale(identifier:"en_US_POSIX")) ?? 0
}

func money(_ value: String, _ currency: String, hidden: Bool = false) -> String {
    if hidden { return "••••••" }
    let symbol = ["CNY":"¥","USD":"US$","SGD":"S$","USDT":"₮"][currency] ?? currency+" "
    let d = decimal(value)
    let digits = BookCurrency.digits(currency)
    let amount = abs(d).formatted(.number.locale(Locale(identifier:"en_US")).precision(.fractionLength(min(2, digits)...digits)))
    return (d < 0 ? "−" : "") + symbol + amount
}

extension Decimal {
    func stringForBook(_ code: String) -> String {
        var source = self, rounded = Decimal()
        NSDecimalRound(&rounded,&source,BookCurrency.digits(code),.plain)
        return NSDecimalNumber(decimal:rounded).stringValue
    }
}
