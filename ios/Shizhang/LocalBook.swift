import Foundation

// Match the server's direct and inverse quote history. There is no cross
// conversion through an intermediate currency or implicit USD/USDT peg.
private final class ExchangeTable {
    private static let validated = NSCache<NSString, ExchangeTable>()

    static func server(base: String, rates: [BookRate]?, key: String?) -> ExchangeTable {
        guard let key else { return ExchangeTable(base:base, rates:rates) }
        let id = (base + "-" + key) as NSString
        if let existing = validated.object(forKey:id) { return existing }
        let table = ExchangeTable(base:base, rates:rates)
        validated.countLimit = 4
        validated.setObject(table, forKey:id)
        return table
    }

    let base: String
    private var history: [String:[BookRate]] = [:]

    init(base: String, rates: [BookRate]?) {
        self.base = base
        let applicable = (rates ?? []).filter { ($0.base == base || $0.currency == base) && decimal($0.rate) > 0 }
        for rate in applicable.sorted(by: { a, b in
            if a.date != b.date { return a.date < b.date }
            if (a.base == base) != (b.base == base) { return b.base == base }
            return (a.id ?? 0) < (b.id ?? 0)
        }) {
            history[rate.base == base ? rate.currency : rate.base, default: []].append(rate)
        }
    }

    private func convert(_ candidates: [(String,String)], on date: String) -> (String?, BookRate?) {
        if let actual = candidates.first(where: { $0.0 == base }) { return (actual.1, nil) }
        for (code, amount) in candidates {
            guard let quotes = history[code] else { continue }
            var low = 0, high = quotes.count
            while low < high {
                let mid = (low + high) / 2
                if quotes[mid].date <= date { low = mid + 1 } else { high = mid }
            }
            guard low > 0 else { continue }
            let quote = quotes[low - 1], rate = decimal(quote.rate)
            let value = quote.base == base ? decimal(amount) * rate : decimal(amount) / rate
            return (value.stringForBook(base), quote)
        }
        return (nil, nil)
    }

    func apply(to row: inout LedgerRow) {
        let source = row.account_currency
        row.report_amount = row.manualAmounts?[base]
        if let original = row.workbook, base == "USDT", row.report_amount == nil,
           original.currency == row.currency, original.date == row.date,
           original.amount == row.amount || decimal(original.amount) == abs(decimal(row.amount)),
           ["income","expense","refund"].contains(row.kind) {
            row.base_amount = original.quote
            row.estimated = original.estimated
            row.rate_date = nil
            row.rate_id = nil
        } else {
            var candidates = [(source, row.settlement_amount)]
            if row.currency != source { candidates.append((row.currency, row.amount)) }
            if row.kind == "transfer", let target = row.to_currency, target != source, let amount = row.to_amount {
                candidates.append((target, amount))
            }
            let (value, quote) = row.report_amount.map { ($0, nil as BookRate?) } ?? convert(candidates, on:row.date)
            row.base_amount = value
            row.estimated = quote != nil
            row.rate_date = quote?.date
            row.rate_id = quote?.id
        }
        // Fees always belong to the source account, even when the transfer
        // principal is already known in the destination's currency.
        let (fee, feeQuote) = decimal(row.fee) == 0 ? ("0", nil) : convert([(source, row.fee)], on:row.date)
        row.base_fee = fee
        row.fee_estimated = feeQuote != nil
        row.fee_rate_date = feeQuote?.date
        row.fee_rate_id = feeQuote?.id
    }
}

// Rebuild account balances and reports from the original postings.
extension BookState {
    static func empty() -> BookState {
        let today = BookDate.key()
        let zero = BookTotals(net:"0",income:"0",balance:"0",expense:"0",refund:"0")
        let period = ReportPeriod(start:today,end:today,totals:zero,ids:[:],categories:[],daily:[],cumulative:[],estimated:[])
        return BookState(today:today,revision:"",base:"CNY",accounts:[],rows:[],
            categories:["Dining","Transport","Shopping","Housing","Utilities","Entertainment","Travel","Medical","Education","Social","Financial Services","Other","Uncategorized"],
            currencies:BookCurrency.codes,report:BookReport(month:BookDate.currentMonth,current:period,previous:period),insights:[])
    }

    static func sample() throws -> BookState {
        var state = empty()
        // Fixed, synthetic quotes for demonstration only.
        for (code, value) in [("SGD","5.30"), ("USD","7.20"), ("USDT","7.23")] {
            try state.saveRate(BookRate(date:"2000-01-01", currency:code, base:"CNY", rate:value))
        }
        try state.createAccount(["name":"Everyday Wallet","kind":"wallet","currency":"CNY","opening_balance":"2300"])
        try state.createAccount(["name":"Savings Card","kind":"bank","currency":"CNY","opening_balance":"12000"])
        // Synthetic foreign purchases settled on the same card, for the
        // currency summary and its drill-down.
        let earlier = BookDate.shifted(state.homeMonth, -2) + "-10"
        for (code, amount, settled) in [("USD","12","86.40"), ("USDT","3","21.69"), ("SGD","16","84.80")] {
            try state.put(["date":earlier, "kind":"expense", "merchant":"Travel Expense", "category":"Travel",
                           "account_id":2, "currency":code, "amount":amount, "settlement_amount":settled])
        }
        let items: [(Int,String,String,String,Int)] = [
            (31,"Last Month's Salary","Salary","18600",2),(29,"City Bookstore","Shopping","258",2),(20,"Starry Cinema","Entertainment","69",1),
            (13,"Salary Payment","Salary","18600",2),(12,"Rent","Housing","3680",2),(5,"City Bookstore","Shopping","96.70",1),
            (4,"Light Theater","Entertainment","98",1),(3,"DiDi","Transport","42.80",1),(2,"Grain Canteen","Dining","78.60",1),
            (1,"Hema","Shopping","253.60",2),(1,"Metro Ride","Transport","35.40",1),(0,"Corner Cafe","Dining","28.50",1),
            (0,"Project Bonus","Bonus","800",2),(0,"Pine Bistro","Dining","86",1),(0,"City Bookstore","Shopping","158.30",2),(0,"Daylight Coffee","Dining","32.50",1)]
        for (days,merchant,category,amount,id) in items {
            let date = BookDate.calendar.date(byAdding:.day,value: -days,to:Date()) ?? Date()
            let kind = ["Salary","Bonus"].contains(category) ? "income" : "expense"
            try state.put(["date":BookDate.key(date),"amount":amount,"account_id":id,"category":category,"merchant":merchant,"kind":kind])
        }
        return state
    }

    mutating func changeBase(_ code:String) throws {
        let next = code.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        guard currencies.contains(next) else { throw BookError("Please choose a supported base currency.") }
        guard next != base else { return }
        revalue(in:next)
    }

    mutating func saveRate(_ rate:BookRate) throws {
        var quote = rate
        quote.currency = quote.currency.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        quote.base = quote.base.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        guard currencies.contains(quote.currency), currencies.contains(quote.base), quote.base != quote.currency,
              BookDate.parse(quote.date) != nil else { throw BookError("Please check the rate date and choose two different currencies.") }
        let text = quote.rate.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.count <= 50,
              text.range(of:#"^\+?(?:[0-9]+(?:\.[0-9]{0,12}0*)?|\.[0-9]{1,12}0*)$"#, options:.regularExpression) != nil,
              decimal(text) > 0, decimal(text) < 10000000000 else {
            throw BookError("The rate must be greater than zero, with at most 10 integer digits and 12 decimal places.")
        }
        quote.rate = NSDecimalNumber(decimal:decimal(text)).stringValue
        var all = rates ?? []
        let match = all.firstIndex { $0.currency == quote.currency && $0.base == quote.base && $0.date == quote.date }
        if let id = quote.id {
            guard let index = all.firstIndex(where: { $0.id == id }) else { throw BookError("The exchange rate does not exist.") }
            guard match == nil || match == index else { throw BookError("A rate for this currency already exists on that date.") }
            all[index] = quote
        } else if let index = match {
            quote.id = all[index].id
            all[index] = quote
        } else {
            quote.id = max(highWater?["rates"] ?? 0, all.compactMap(\.id).max() ?? 0) + 1
            all.append(quote)
        }
        rates = all.sorted { ($0.date, $0.id ?? 0) > ($1.date, $1.id ?? 0) }
        revalue(in:base)
    }

    private mutating func revalue(in next:String) {
        for index in rows.indices {
            if let manual = rows[index].report_amount {
                if rows[index].manualAmounts == nil { rows[index].manualAmounts = [:] }
                rows[index].manualAmounts?[base] = manual
            }
        }
        base = next
        restoreDerivedFields(month: report.month)
    }

    mutating func createAccount(_ item: [String:Any]) throws {
        let name = (item["name"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, !accounts.contains(where:{$0.name.caseInsensitiveCompare(name) == .orderedSame}) else {
            throw BookError("Please enter an unused account name.")
        }
        let currency = item["currency"] as? String ?? base
        let initial = item["opening_balance"] as? String ?? ""
        let opening = try verified(initial.isEmpty ? "0" : initial,currency,signed:true,zero:true)
        let start = item["opening_date"] as? String ?? "2000-01-01"
        guard BookDate.parse(start) != nil else { throw BookError("Please check the opening date.") }
        let account = LedgerAccount(id:max(highWater?["accounts"] ?? 0, accounts.map(\.id).max() ?? 0)+1,name:name,kind:item["kind"] as? String ?? "bank",
                                    currency:currency,balance:opening,opening_balance:opening,opening_date:start,historical:false)
        accounts.append(account)
    }

    private func verified(_ text:String,_ currency:String,signed:Bool=false,zero:Bool=false) throws -> String {
        let places = BookCurrency.digits(currency)
        guard currencies.contains(currency), text.range(of:#"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#,options:.regularExpression) != nil,
              let x = Decimal(string:text,locale:Locale(identifier:"en_US_POSIX")), abs(x) < 100000000000000,
              signed || x >= 0, zero || x != 0, decimal(x.stringForBook(currency)) == x else {
            throw BookError("Please check the \(currency) amount; at most \(places) decimal places are supported.")
        }
        return x.stringForBook(currency)
    }

    func checkedRow(_ item: [String:Any]) throws -> LedgerRow {
        func text(_ key:String) -> String { (item[key] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
        func id(_ key:String) -> Int? { item[key] as? Int ?? Int(text(key)) }
        let kind = text("kind"), date = text("date")
        guard ["expense","income","adjustment","refund","transfer"].contains(kind),BookDate.parse(date) != nil,
              let src = accounts.first(where:{$0.id == id("account_id")}),date >= src.opening_date else {
            throw BookError("Please check the account, date, and entry type.")
        }
        let ident = id("id") ?? max(highWater?["transactions"] ?? 0, rows.map(\.id).max() ?? 0)+1
        let code = text("currency").isEmpty ? src.currency : text("currency")
        guard !["transfer","adjustment"].contains(kind) || code == src.currency else { throw BookError("Please use the account currency.") }
        let amount = try verified(text("amount"),code,signed:kind == "adjustment")
        let actual = code == src.currency ? amount : try verified(text("settlement_amount"),src.currency)
        var row = LedgerRow(id:ident,kind:kind,date:date,account_name:src.name,merchant:text("merchant"),amount:amount,currency:code,
                            category:text("category"),note:text("note"),settlement_amount:actual,fee:"0",account_currency:src.currency,account_id:src.id)
        let oldRow = rows.first { $0.id == ident }
        if id("id") != nil && oldRow == nil { throw BookError("The original entry no longer exists; please refresh and check.") }
        row.sources = oldRow?.sources
        row.workbook = oldRow?.workbook
        if kind == "transfer" {
            guard let dest = accounts.first(where:{$0.id == id("to_account_id")}),dest.id != src.id,date >= dest.opening_date else {
                throw BookError("Please choose a different destination account and check the opening date.")
            }
            row.to_account_id = dest.id; row.to_account_name = dest.name; row.to_currency = dest.currency
            row.to_amount = dest.currency == code ? amount : try verified(text("to_amount"),dest.currency)
            row.fee = try verified(text("fee").isEmpty ? "0" : text("fee"),src.currency,zero:true)
            row.category = "Transfer"
        } else if kind == "refund", oldRow?.workbook != nil, oldRow?.kind == "refund", oldRow?.refund_of == nil, id("refund_of") == nil {
            if row.category.isEmpty { row.category = "Other Income" }
        } else if kind == "refund" {
            guard let original = rows.first(where:{$0.id == id("refund_of") && $0.kind == "expense" && $0.id != ident}),
                  original.date <= date,original.account_id == src.id,original.currency == code else {
                throw BookError("Please check the original expense, date, currency, and refund account.")
            }
            let refunded = rows.filter{$0.refund_of == original.id && $0.id != ident}.reduce(Decimal.zero){$0 + decimal($1.amount)}
            guard refunded + decimal(amount) <= decimal(original.amount) else { throw BookError("Total refunds cannot exceed the original expense.") }
            row.refund_of = original.id; row.category = original.category
            if row.merchant.isEmpty { row.merchant = original.merchant }
        } else if kind == "adjustment" { row.category = "Balance Adjustment" }
        else if row.category.isEmpty { row.category = kind == "income" ? "Other Income" : "Uncategorized" }
        let refunds = rows.filter{$0.refund_of == ident}
        if !refunds.isEmpty {
            guard kind == "expense",refunds.allSatisfy({$0.account_id == src.id && $0.currency == code && $0.date >= date}),
                  refunds.reduce(Decimal.zero,{$0 + decimal($1.amount)}) <= decimal(amount) else {
                throw BookError("Please handle the refunds linked to this expense first.")
            }
        }
        // Editing description or category keeps overrides. A different posting
        // invalidates all of them, matching the transaction_quotes table.
        var overrides: [String:String] = [:]
        if let old = rows.first(where: { $0.id == ident }), old.kind == kind, old.date == date,
           old.account_id == src.id, old.currency == code, decimal(old.amount) == decimal(amount),
           decimal(old.settlement_amount) == decimal(actual) {
            overrides = old.manualAmounts ?? [:]
            overrides[base] = old.report_amount
        }
        if item.keys.contains("report_amount") {
            let manual = text("report_amount")
            if manual.isEmpty { overrides[base] = nil }
            else {
                guard ["expense","income","refund"].contains(kind), code != base, src.currency != base else {
                    throw BookError("This entry already has a base-currency amount, or manual conversion is not supported for it.")
                }
                overrides[base] = try verified(manual, base)
            }
        }
        row.manualAmounts = overrides.isEmpty ? nil : overrides
        let link = row.workbook
        if !src.historical { row.workbook = nil }
        ExchangeTable(base:base, rates:rates).apply(to:&row)
        if !src.historical { row.workbook = link }
        return row
    }

    mutating func put(_ item: [String:Any]) throws {
        let row = try checkedRow(item)
        rows.removeAll{$0.id == row.id}
        rows.append(row)
        if let n = highWater?["transactions"] { highWater?["transactions"] = max(n, row.id) }
        if item["remember"] as? Bool == true, !row.merchant.isEmpty {
            let key = merchantKey(row.merchant)
            var saved = rules ?? []
            saved.removeAll { merchantKey($0.merchant) == key }
            saved.append(BookRule(merchant: row.merchant, category: row.category))
            rules = saved
        }
        for i in rows.indices where rows[i].refund_of == row.id { rows[i].category = row.category }
        rows.sort { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
        rebuild()
    }

    mutating func remove(_ id:Int) throws {
        guard !rows.contains(where:{$0.refund_of == id}) else { throw BookError("Please handle the linked refunds first.") }
        rows.removeAll{$0.id == id}
        rebuild()
    }

    mutating func restoreDerivedFields(month: String, rateKey: String? = nil) {
        prepareRows(rateKey: rateKey)
        refreshServerTotals(month: month)
    }

    // A verified delta needs values and ordering for its changed rows only.
    // Its partial balances and reports would be discarded after the merge.
    mutating func prepareRows(rateKey: String?) {
        let table = ExchangeTable.server(base: base, rates: rates, key: rateKey)
        let historical = Set(accounts.filter(\.historical).map(\.id))
        for i in rows.indices {
            let link = rows[i].workbook
            if !historical.contains(rows[i].account_id) { rows[i].workbook = nil }
            table.apply(to: &rows[i])
            rows[i].workbook = link
        }
        rows.sort(by: Self.newer)
    }

    static func newer(_ a: LedgerRow, _ b: LedgerRow) -> Bool {
        a.date == b.date ? a.id > b.id : a.date > b.date
    }

    /// The delta merge and full restore both supply date / ID ordered rows.
    mutating func refreshServerTotals(month: String, earlierRowsUnchanged: Bool = false) {
        rebuild(month: month, earlierRowsUnchanged: earlierRowsUnchanged)
    }

    private mutating func rebuild(month: String? = nil, earlierRowsUnchanged: Bool = false) {
        var totals: [Int:Decimal] = [:]
        for row in rows {
            let amount = decimal(row.settlement_amount)
            var change = (row.kind == "expense" || row.kind == "transfer") ? -amount : amount
            if row.fee != "0" && row.fee != "0.00" && row.fee != "0.00000000" { change -= decimal(row.fee) }
            totals[row.account_id,default:0] += change
            if let dest = row.to_account_id { totals[dest,default:0] += decimal(row.to_amount ?? "0") }
        }
        for i in accounts.indices {
            let a = accounts[i]
            accounts[i].balance = (decimal(a.opening_balance) + (totals[a.id] ?? 0)).stringForBook(a.currency)
        }
        updatePeriods(month ?? report.month, earlierRowsUnchanged: earlierRowsUnchanged)
    }

    mutating func selectMonth(_ month:String) {
        updatePeriods(month, earlierRowsUnchanged: false)
    }

    private mutating func updatePeriods(_ month: String, earlierRowsUnchanged: Bool) {
        guard let first = BookDate.parse(month+"-01"),
              let prior = BookDate.calendar.date(byAdding:.month,value:-1,to:first) else { return }
        let previousDay = today
        today = BookDate.key()
        let days = BookDate.calendar.range(of:.day,in:.month,for:first)?.count ?? 30
        let cutoff = today.hasPrefix(month) ? Int(today.suffix(2)) ?? days : days
        if earlierRowsUnchanged, previousDay == today, report.month == month,
           report.fullPrevious != nil, report.fullBeforePrevious != nil {
            report.current = period(month, cutoff)
            insights = []
            return
        }
        let priorDays = BookDate.calendar.range(of:.day,in:.month,for:prior)?.count ?? 30
        let priorMonth = String(BookDate.key(prior).prefix(7))
        let full = period(priorMonth, priorDays)
        let comparable = cutoff < days && cutoff < priorDays ? period(priorMonth, cutoff) : full
        report = BookReport(month: month, current: period(month, cutoff), previous: comparable,
                            fullPrevious: full, fullBeforePrevious: completeMonth(BookDate.shifted(month, -2)))
        insights = []
    }

    // Rows are ordered by descending calendar date, then descending id.
    var todaysRows: ArraySlice<LedgerRow> {
        rows.drop(while: { $0.date > today }).prefix(while: { $0.date == today })
    }

    // Home uses the device calendar, independently of the statistics selection.
    var homeMonth: String { String(today.prefix(7)) }
    var previousHomeMonth: String { BookDate.shifted(homeMonth, -1) }

    func homePeriod(_ month: String) -> ReportPeriod {
        if report.month == month { return report.current }
        if let cached = report.fullPrevious, cached.start.hasPrefix(month), month != homeMonth { return cached }
        if let cached = report.fullBeforePrevious, cached.start.hasPrefix(month), month != homeMonth { return cached }
        if month == homeMonth, let day = Int(today.suffix(2)) { return period(month, day) }
        return completeMonth(month)
    }

    // Include a full year of choices plus any earlier months with transactions.
    var comparisonMonths: [String] {
        var choices = Set((1...12).map { BookDate.shifted(homeMonth, -$0) })
        let cutoff = BookDate.shifted(homeMonth, -12)
        for row in rows.reversed() {
            let key = String(row.date.prefix(7))
            if key >= cutoff { break }
            choices.insert(key)
        }
        return choices.sorted(by: >)
    }

    // Completed calendar months include every day, even on the first of the next month.
    func completeMonth(_ month: String) -> ReportPeriod {
        let first = BookDate.parse(month + "-01")
        let days = first.flatMap { BookDate.calendar.range(of: .day, in: .month, for: $0)?.count } ?? 30
        return period(month, days)
    }

    func statistics(_ date: StatisticsDate) -> (current: ReportPeriod, previous: ReportPeriod?) {
        if date.month == 0 {
            func annual(_ year: Int) -> ReportPeriod {
                aggregate(start: String(year) + "-01-01", end: String(year) + "-12-31", count: 12) {
                    Int($0.dropFirst(5).prefix(2))
                }
            }
            return (annual(date.year), annual(date.year - 1))
        }
        if date.day > 0 {
            let key = date.monthKey + String(format: "-%02d", date.day)
            return (aggregate(start: key, end: key, count: 1) { _ in 1 }, nil)
        }
        if date.monthKey == report.month { return (report.current, report.previous) }
        return (completeMonth(date.monthKey), completeMonth(BookDate.shifted(date.monthKey, -1)))
    }

    private func period(_ month:String,_ count:Int) -> ReportPeriod {
        aggregate(start: month + "-01", end: month + String(format: "-%02d", count), count: count) {
            Int($0.suffix(2))
        }
    }

    private func aggregate(start: String, end: String, count: Int, bucket: (String) -> Int?) -> ReportPeriod {
        var ids:[String:[Int]] = [:], catIDs:[String:[Int]] = [:], cats:[String:Decimal] = [:]
        var daily = Array(repeating:Decimal.zero,count:count), estimates:[Int] = []
        var totals:[String:Decimal] = [:]
        var missingSpending: [Int] = []
        for row in rows where row.date >= start && row.date <= end {
            let transfer = row.kind == "transfer"
            if row.kind == "adjustment" || (transfer && decimal(row.fee) == 0) { continue }
            guard let raw = transfer ? row.base_fee : row.base_amount else {
                ids["missing", default: []].append(row.id)
                if row.kind != "income" { missingSpending.append(row.id) }
                continue
            }
            let kind = transfer ? "expense" : row.kind
            let value = decimal(raw)
            totals[kind,default:0] += value
            ids[kind,default:[]].append(row.id); ids["total",default:[]].append(row.id)
            if (transfer ? row.fee_estimated : row.estimated) == true { estimates.append(row.id) }
            guard kind != "income" else { continue }
            let category = transfer ? "Fee" : (row.category.isEmpty ? "Uncategorized" : row.category)
            let net = kind == "refund" ? -value : value
            ids["net",default:[]].append(row.id)
            cats[category,default:0] += net; catIDs[category,default:[]].append(row.id)
            if let index = bucket(row.date), (1...count).contains(index) { daily[index - 1] += net }
        }
        let income = totals["income"] ?? 0, expense = totals["expense"] ?? 0, refund = totals["refund"] ?? 0
        let net = expense - refund
        let summary = BookTotals(net:net.stringForBook(base),income:income.stringForBook(base),balance:(income-net).stringForBook(base),
                                 expense:expense.stringForBook(base),refund:refund.stringForBook(base))
        let categories = cats.map{ CategoryTotal(name:$0.key,amount:$0.value.stringForBook(base),ids:catIDs[$0.key] ?? []) }
            .sorted { a, b in
                let lhs = decimal(a.amount), rhs = decimal(b.amount)
                return lhs == rhs ? a.name < b.name : lhs > rhs
            }
        var running:Decimal = 0
        let cumulative = daily.map{running += $0;return running.stringForBook(base)}
        return ReportPeriod(start:start,end:end,totals:summary,ids:ids,categories:categories,daily:daily.map{$0.stringForBook(base)},cumulative:cumulative,estimated:estimates,missingSpending:missingSpending)
    }
}

func merchantKey(_ value: String) -> String {
    value.precomposedStringWithCompatibilityMapping
        .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

// Group the original amounts for display only. Never use the USD grouping
// to revalue a transaction or alter the book's reporting currency.
struct CurrencySpending {
    private(set) var amounts: [String: Decimal] = [:]
    private(set) var ids: [String: [Int]] = [:]
    private(set) var total: Decimal = 0
    private(set) var convertedCount = 0
    private(set) var missing: [Int] = []

    init(_ book: BookState) {
        let table = ExchangeTable(base: "USDT", rates: book.rates)
        for var row in book.rows {
            guard let component = row.spendingComponent else { continue }
            let transfer = row.kind == "transfer"
            let code = component.currency
            let group = code == "USDT" ? "USD" : code
            let sign: Decimal = row.kind == "refund" ? -1 : 1
            amounts[group, default: 0] += component.amount
            ids[group, default: []].append(row.id)

            if book.base != "USDT" { table.apply(to: &row) }
            guard let quote = transfer ? row.base_fee : row.base_amount else {
                missing.append(row.id)
                continue
            }
            total += sign * decimal(quote)
            convertedCount += 1
        }
    }
}

// Zero is the first wheel row ("———") for an entire year or month.
struct StatisticsDate: Equatable {
    var year: Int
    var month: Int
    var day: Int = 0

    init(_ key: String) {
        year = Int(key.prefix(4)) ?? BookDate.calendar.component(.year, from: Date())
        month = Int(key.dropFirst(5).prefix(2)) ?? 0
        day = Int(key.dropFirst(8).prefix(2)) ?? 0
    }

    var monthKey: String { String(format: "%04d-%02d", year, month) }
    var days: Int {
        guard let first = BookDate.parse(monthKey + "-01") else { return 0 }
        return BookDate.calendar.range(of: .day, in: .month, for: first)?.count ?? 0
    }
    var title: String {
        "\(year)" + (month == 0 ? "" : "-\(month)") + (day == 0 ? "" : "-\(day)")
    }
}


extension LedgerRow {
    // Original amounts are only used for the per-currency ledger breakdown.
    var spendingComponent: (currency: String, category: String, amount: Decimal)? {
        if kind == "transfer" {
            let value = decimal(fee)
            return value > 0 ? (account_currency, "Fee", value) : nil
        }
        guard kind == "expense" || kind == "refund" else { return nil }
        return (currency, category.isEmpty ? "Uncategorized" : category,
                kind == "refund" ? -decimal(amount) : decimal(amount))
    }
}

// Use the same converted amounts, refunds, fees and missing-rate exclusions
// for statistics, budget progress and the notice after saving a transaction.
extension ReportPeriod {
    var spendingUnavailable: Bool {
        (ids["net"] ?? []).isEmpty && !(missingSpending ?? []).isEmpty
    }

    func spent(_ name: String) -> Decimal {
        if name.isEmpty { return decimal(totals.net) }
        return decimal(categories.first { $0.name == name }?.amount ?? "0")
    }

    func warning(_ name: String, _ limit: String) -> Int {
        let value = spent(name), budget = decimal(limit)
        guard budget > 0 else { return 0 }
        if value > budget { return 2 }
        return value * 5 >= budget * 4 ? 1 : 0
    }
}
