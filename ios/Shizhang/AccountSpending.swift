import Foundation

/// Per-card independent period selection for home screen currency/account cards.
enum CardPeriod: Equatable, Hashable {
    case today
    case yesterday
    case recentDay(String)
    case month
    case custom(start: String, end: String)

    static func shiftDay(_ key: String, by delta: Int) -> String {
        guard let date = BookDate.parse(key),
              let shifted = BookDate.calendar.date(byAdding: .day, value: delta, to: date) else { return key }
        return BookDate.key(shifted)
    }

    static func shortDate(_ key: String, relativeTo today: String) -> String {
        guard let date = BookDate.parse(key) else { return key }
        let month = BookDate.calendar.component(.month, from: date)
        let day = BookDate.calendar.component(.day, from: date)
        if key.prefix(4) == today.prefix(4) {
            return String(format: "%d/%d", month, day)
        }
        return String(format: "%@/%d/%d", String(key.prefix(4).suffix(2)), month, day)
    }

    static func chineseDate(_ key: String, relativeTo today: String) -> String {
        guard let date = BookDate.parse(key) else { return key }
        let cal = BookDate.calendar
        let month = cal.component(.month, from: date)
        let day = cal.component(.day, from: date)
        let weekday = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][cal.component(.weekday, from: date) - 1]
        if key == Self.shiftDay(today, by: -2) { return "Day Before Yesterday (\(month)/\(day))" }
        if key.prefix(4) == today.prefix(4) {
            return "\(weekday), \(month)/\(day)"
        }
        return "\(key.prefix(4))/\(month)/\(day) \(weekday)"
    }

    func dateRange(today: String) -> (start: String, end: String) {
        switch self {
        case .today:
            return (today, today)
        case .yesterday:
            let y = Self.shiftDay(today, by: -1)
            return (y, y)
        case .recentDay(let day):
            return (day, day)
        case .month:
            return (Self.shiftDay(today, by: -29), today)
        case .custom(let start, let end):
            return start <= end ? (start, end) : (end, start)
        }
    }

    func chipTitle(today: String) -> String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .recentDay(let day):
            if day == today { return "Today" }
            if day == Self.shiftDay(today, by: -1) { return "Yesterday" }
            if day == Self.shiftDay(today, by: -2) { return "Day Before Yesterday" }
            return Self.shortDate(day, relativeTo: today)
        case .month: return "One Month"
        case .custom(let start, let end):
            let s = min(start, end)
            let e = max(start, end)
            if s == e { return Self.shortDate(s, relativeTo: today) }
            return "\(Self.shortDate(s, relativeTo: today))–\(Self.shortDate(e, relativeTo: today))"
        }
    }

    func summaryLabel(today: String) -> String {
        switch self {
        case .today: return "Today's Spending"
        case .yesterday: return "Yesterday's Spending"
        case .recentDay(let day):
            if day == today { return "Today's Spending" }
            if day == Self.shiftDay(today, by: -1) { return "Yesterday's Spending" }
            return "\(Self.shortDate(day, relativeTo: today)) Spending"
        case .month: return "Last Month's Spending"
        case .custom(let start, let end):
            let s = min(start, end)
            let e = max(start, end)
            if s == e { return "\(Self.shortDate(s, relativeTo: today)) Spending" }
            return "\(Self.shortDate(s, relativeTo: today))–\(Self.shortDate(e, relativeTo: today)) Spending"
        }
    }

    func ledgerTitle(accountName: String, today: String) -> String {
        "\(accountName) · \(summaryLabel(today: today))"
    }
}

/// Exact decimal spending summary matching Excel's expense-only summary (income
/// and balance adjustments excluded; refunds offset expenses; transfer fees count
/// as spending in the source account currency).
struct CardSpending {
    let expense: Decimal
    let refund: Decimal
    let netSpending: Decimal
    let ids: [Int]
    let start: String
    let end: String

    static func compute(accountIDs: Set<Int>, rows: [LedgerRow], period: CardPeriod, today: String) -> CardSpending {
        let range = period.dateRange(today: today)
        var expense: Decimal = 0
        var refund: Decimal = 0
        var ids: [Int] = []
        for row in rows where accountIDs.contains(row.account_id) && row.date >= range.start && row.date <= range.end {
            switch row.kind {
            case "expense":
                expense += decimal(row.settlement_amount)
                ids.append(row.id)
            case "refund":
                refund += decimal(row.settlement_amount)
                ids.append(row.id)
            case "transfer":
                let fee = decimal(row.fee)
                if fee > 0 {
                    expense += fee
                    ids.append(row.id)
                }
            default:
                // Income and balance adjustments do not enter home account card spending.
                continue
            }
        }
        return CardSpending(
            expense: expense,
            refund: refund,
            netSpending: expense - refund,
            ids: ids,
            start: range.start,
            end: range.end
        )
    }

    static func recentDays(accountIDs: Set<Int>, rows: [LedgerRow], today: String, count: Int = 14) -> [(day: String, spending: Decimal)] {
        var totals: [String: Decimal] = [:]
        for row in rows where accountIDs.contains(row.account_id) {
            switch row.kind {
            case "expense":
                totals[row.date, default: 0] += decimal(row.settlement_amount)
            case "refund":
                totals[row.date, default: 0] -= decimal(row.settlement_amount)
            case "transfer":
                let fee = decimal(row.fee)
                if fee > 0 { totals[row.date, default: 0] += fee }
            default:
                continue
            }
        }
        return (2..<(2 + count)).map { offset in
            let day = CardPeriod.shiftDay(today, by: -offset)
            return (day: day, spending: totals[day] ?? 0)
        }
    }
}

// Use the same converted amounts as the monthly report, including manual quotes.
// Accumulate only the rows that passed the ledger's active filters.
struct DailySpending {
    private(set) var net: Decimal = 0
    private(set) var missing = 0
    private var included = 0
    private var estimated = false

    mutating func add(_ row: LedgerRow) {
        let fee = row.kind == "transfer"
        guard row.kind == "expense" || row.kind == "refund" || (fee && decimal(row.fee) > 0) else { return }
        guard let amount = fee ? row.base_fee : row.base_amount else { missing += 1; return }
        let value = decimal(amount)
        net += row.kind == "refund" ? -value : value
        included += 1
        if (fee ? row.fee_estimated : row.estimated) == true { estimated = true }
    }

    func label(base: String, hidden: Bool, title: String = "Spending") -> String {
        if hidden { return title + " ••••••" }
        if included == 0 && missing > 0 { return title + " · Rate Missing" }
        let amount = money(net.stringForBook(base), base)
        return title + (estimated ? " ≈ " : " ") + amount
    }
}

func categorySymbol(_ name: String) -> String {
    ["Groceries":"cart.fill", "Transportation":"car.fill", "Rent":"house.fill", "Fee":"creditcard.fill",
     "Coffee":"cup.and.saucer.fill", "Income":"arrow.down.left", "Dining":"fork.knife", "Transport":"car.fill", "Shopping":"bag.fill", "Entertainment":"film.fill",
     "Housing":"house.fill", "Salary":"banknote.fill", "Bonus":"gift.fill", "Interest":"percent",
     "Other Income":"tray.and.arrow.down.fill", "Supermarket":"cart.fill", "Takeout":"takeoutbag.and.cup.and.straw",
     "Coffee & Tea":"cup.and.saucer.fill", "Daily Goods":"basket.fill", "Clothing":"tshirt.fill", "Beauty":"sparkles",
     "Electronics":"desktopcomputer", "Utilities":"bolt.fill", "Telecom":"phone.fill", "Subscriptions":"repeat",
     "Travel":"airplane", "Medical":"cross.case.fill", "Education":"book.fill", "Fitness":"figure.run",
     "Pets":"pawprint.fill", "Childcare":"figure.2.and.child.holdinghands", "Social":"gift.fill",
     "Financial Services":"creditcard.fill", "Insurance":"shield.fill", "Car":"car.side.fill", "Repairs":"wrench.fill",
     "Red Packet":"envelope.fill", "Part-time":"briefcase.fill", "Investment Income":"chart.line.uptrend.xyaxis",
     "Rental Income":"house.fill", "Reimbursement":"receipt.fill", "Business Income":"storefront.fill", "Resale":"arrow.triangle.2.circlepath"][name] ?? "tag.fill"
}
