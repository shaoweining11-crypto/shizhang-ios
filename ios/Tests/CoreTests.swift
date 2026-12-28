// Compile the app's Foundation sources unchanged with run.py, outside Xcode.
import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ valid: Bool, _ message: String, line: Int = #line) throws {
    if !valid { throw Failure("CoreTests.swift:\(line) — \(message)") }
}

private func rejects(_ label: String, _ operation: () throws -> Void) throws {
    do { try operation() }
    catch is BookError { return }
    throw Failure("Expected BookError for \(label)")
}

private func testLocalBook() throws {
    try check(BookDate.parse("2023-02-29") == nil && BookDate.parse("2024-02-29") != nil,
              "Impossible dates must not roll over")
    try check(BookDate.shifted("2024-01", -1) == "2023-12", "Calendar year boundary")
    try check(money("-1234.50", "CNY") == "−¥1,234.50", "Signed amount display")
    try check(!money("12.34", "USD", hidden: true).contains(where: { $0.isNumber }), "Privacy mode")
    let sample = try BookState.sample()
    try check(!sample.rows.isEmpty && sample.sync_id == nil, "Local sample cannot identify as a remote book")
    var local = BookState.empty()
    try local.createAccount(["name":" A ", "opening_balance":"100", "opening_date":"2024-01-01"])
    try local.createAccount(["name":"B", "currency":"USD"])
    try rejects("duplicate account") { try local.createAccount(["name":"a"]) }
    local.selectMonth("2024-02")
    let purchase: [String:Any] = ["date":"2024-02-03", "kind":"expense", "amount":"20.50",
                                  "category":"Dining", "merchant":"Test", "account_id":1]
    for invalid in ["0", "-2", "1e3", "1.234", "100000000000000"] {
        try rejects("invalid amount \(invalid)") {
            try local.put(purchase.merging(["amount":invalid]) { _, new in new })
        }
    }
    try rejects("before opening") { try local.put(purchase.merging(["date":"2023-12-31"]) { _, new in new }) }
    try local.put(purchase)
    let refund: [String:Any] = ["date":"2024-02-04", "kind":"refund", "account_id":1,
                                "amount":"5", "refund_of":1]
    try local.put(refund)
    try rejects("over-refund") { try local.put(refund.merging(["amount":"15.51"]) { _, new in new }) }
    try rejects("delete parent before refund") { try local.remove(1) }
    try local.put(purchase.merging(["id":1, "category":"Shopping"]) { _, new in new })
    try check(local.rows.first?.category == "Shopping", "Linked refund follows category change")
    let transfer: [String:Any] = ["date":"2024-02-29", "kind":"transfer", "account_id":1, "amount":"70",
                                  "to_account_id":2, "to_amount":"10", "fee":"1.25"]
    try rejects("self-transfer") { try local.put(transfer.merging(["to_account_id":1]) { _, new in new }) }
    try local.put(transfer)
    try check(local.accounts.map { decimal($0.balance) } == [decimal("13.25"), 10], "Two-sided transfer")
    try check(decimal(local.report.current.totals.net) == decimal("16.75"), "Only the fee counts as spending")
    try local.remove(2)
    try local.remove(1)
    try check(decimal(local.accounts[0].balance) == decimal("28.75"), "Removing purchase and refund reverses both")
    print("PASS  Local dates, privacy, validation, refunds, transfers and balances")
}

private func testReport(_ book: BookState) throws {
    try check(book.remote != nil && book.sync_id.flatMap(UUID.init(uuidString:)) != nil, "VPS metadata")
    try check(book.rows.count == 8 && book.accounts.count == 3 && !book.insights.isEmpty, "Decoded WSGI state")
    try check(book.rules?.first?.category == "Dining" && book.rates?.first?.currency == "USD", "Rules and rates")
    let expected = book.report.current
    try check(expected.daily.count == 29 && expected.estimated.count == 1 && expected.missing.count == 1,
              "Leap month includes estimated and missing conversions")
    try check(decimal(expected.totals.net) == decimal("35.65"), "Server net")
    var local = book
    local.selectMonth("2024-01")
    try check(decimal(local.report.current.totals.net) == 7, "Earlier month")
    local.selectMonth("2024-02")
    let actual = local.report.current
    try check(expected.ids == actual.ids && expected.estimated == actual.estimated, "Report drill-down IDs")
    try check(expected.daily.map(decimal) == actual.daily.map(decimal) &&
              expected.cumulative.map(decimal) == actual.cumulative.map(decimal), "Daily and cumulative spending")
    func amounts(_ t: BookTotals) -> [Decimal] { [t.income, t.expense, t.refund, t.net, t.balance].map(decimal) }
    try check(amounts(expected.totals) == amounts(actual.totals), "Cached report must match Python totals")
    try check(amounts(local.report.previous.totals) == amounts(book.report.previous.totals), "Previous period")
    try check(expected.categories.count == actual.categories.count && expected.categories.allSatisfy { category in
        actual.categories.contains { $0.name == category.name && decimal($0.amount) == decimal(category.amount)
            && $0.ids == category.ids }
    }, "Category totals and drill-down IDs")
    print("PASS  Python API decoding and offline monthly report parity")
}

private struct CurrencyStep: Decodable {
    let base: String?
    let quote: BookRate?
    let expected: BookState
}

private func testCurrencySteps(_ initial: BookState, _ folder: URL) throws {
    let data = try Data(contentsOf:folder.appendingPathComponent("steps.json"))
    let steps = try JSONDecoder().decode([CurrencyStep].self, from:data)
    var local = initial
    func totals(_ p:ReportPeriod) -> [Decimal] {
        let t = p.totals
        return [t.balance,t.expense,t.income,t.refund,t.net].map(decimal)
    }
    for (i, step) in steps.enumerated() {
        if let base = step.base { try local.changeBase(base) }
        if let quote = step.quote { try local.saveRate(quote) }
        let expected = step.expected, label = "step \(i + 1) \(expected.base)"
        try check(local.base == expected.base && local.rates?.count == expected.rates?.count, label)
        try check(local.accounts.map(\.balance) == initial.accounts.map(\.balance), "Balance changed at " + label)
        try check(local.rows.map(\.id) == initial.rows.map(\.id), "Rows changed at " + label)
        for (row, target) in zip(local.rows, expected.rows) {
            let context = "\(label), transaction \(row.id)"
            try check(row.amount == target.amount && row.currency == target.currency &&
                      row.settlement_amount == target.settlement_amount && row.fee == target.fee &&
                      row.to_amount == target.to_amount, "Posting changed at " + context)
            try check(row.base_amount.map(decimal) == target.base_amount.map(decimal) &&
                      row.base_fee.map(decimal) == target.base_fee.map(decimal) &&
                      row.report_amount == target.report_amount, "Conversion mismatch at " + context)
            try check(row.estimated == target.estimated && row.fee_estimated == target.fee_estimated &&
                      row.rate_date == target.rate_date && row.fee_rate_date == target.fee_rate_date &&
                      row.rate_id == target.rate_id && row.fee_rate_id == target.fee_rate_id, "Quote mismatch at " + context)
        }
        for (actual, reference) in [(local.report.current,expected.report.current),
                                    (local.report.previous,expected.report.previous)] {
            try check(actual.ids == reference.ids && actual.estimated == reference.estimated &&
                      actual.missing == reference.missing && totals(actual) == totals(reference) &&
                      actual.daily.map(decimal) == reference.daily.map(decimal), "Monthly report mismatch at " + label)
        }
        // Preserve local-only manual values when serializing outside their original base.
        local = try JSONDecoder().decode(BookState.self, from:JSONEncoder().encode(local))
    }
    try check(local.rows.first { $0.merchant == "Manual Conversion" }?.report_amount == "21.71", "Manual amount restored")
    print("PASS  \(steps.count) Python/Swift base and rate changes, original postings and fees, missing and manual values")
}

private func testMultiCurrency() throws {
    var book = BookState.empty()
    try check(Set(book.currencies).count == 51 && book.currencies.contains("USDT"), "50 fiat currencies plus USDT")
    for code in book.currencies {
        try book.changeBase(code)
        try check(currencyName(code) != code, "Missing currency label for " + code)
    }
    try book.changeBase("CNY")
    for (code, rate) in [("CNY","1"), ("SGD","5"), ("USD","7"), ("USDT","7.1")] {
        try book.createAccount(["name":code, "currency":code])
        if code != "CNY" { try book.saveRate(BookRate(date:"2000-01-01",currency:code,base:"CNY",rate:rate)) }
        try book.put(["account_id":book.accounts.last!.id,"date":"2024-01-01","kind":"expense","amount":"10"])
    }
    try book.put(["account_id":1,"date":"2024-01-03","kind":"refund","amount":"1","refund_of":1])
    try book.put(["account_id":1,"date":"2024-01-03","kind":"income","amount":"999"])
    try book.put(["account_id":1,"date":"2023-12-31","kind":"expense","amount":"12"])
    book.selectMonth("2024-01")
    try check(decimal(book.report.current.totals.net) == 200, "Combined expenses less refunds, excluding income")
    try check(book.report.fullPrevious?.end == "2023-12-31" && book.report.fullPrevious?.totals.net == "12", "Full previous month across year boundary")
    try check(book.report.fullBeforePrevious?.start == "2023-11-01" && book.report.fullBeforePrevious?.end == "2023-11-30", "Two months ago across year boundary")
    book.selectMonth("2024-03")
    try check(book.report.fullPrevious?.end == "2024-02-29", "Home card includes full leap February")
    try check(book.report.fullBeforePrevious?.totals.net == "200", "Two-month card uses expenses less refunds, excluding income")
    try check(Set(book.report.fullBeforePrevious?.ids["net"] ?? []) == Set([1, 2, 3, 4, 5]), "Two-month card drill-down matches its total")
    book.selectMonth("2023-03")
    try check(book.report.fullPrevious?.end == "2023-02-28" && book.report.fullBeforePrevious?.end == "2023-01-31", "Non-leap months use calendar boundaries")
    book.selectMonth(BookDate.currentMonth)
    let first = BookDate.parse(BookDate.currentMonth + "-01")!
    let end = BookDate.calendar.date(byAdding: .day, value: -1, to: first)!
    try check(book.report.fullPrevious?.end == BookDate.key(end), "Previous month must not stop at today's day number")
    let twoMonthStart = BookDate.calendar.date(byAdding: .month, value: -1, to: first)!
    let twoMonthEnd = BookDate.calendar.date(byAdding: .day, value: -1, to: twoMonthStart)!
    try check(book.report.fullBeforePrevious?.end == BookDate.key(twoMonthEnd), "Two-month card must not stop at today's day number")
    try book.createAccount(["name":"JPY", "currency":"JPY"])
    try rejects("fractional yen") { try book.put(["account_id":5,"date":"2024-01-01","kind":"expense","amount":"1.1"]) }
    try book.createAccount(["name":"KWD", "currency":"KWD"])
    try book.put(["account_id":6,"date":"2024-01-01","kind":"expense","amount":"1.123"])
    book.selectMonth("2024-01")
    try check(book.report.current.missingSpending?.count == 1 && book.report.current.totals.net == "200", "Missing rate must not change the spending total")
    book.selectMonth("2024-03")
    try check(book.report.fullBeforePrevious?.missingSpending?.count == 1 && book.report.fullBeforePrevious?.totals.net == "200", "Two-month card retains missing-rate records without adding them to the total")
    book.selectMonth("2024-01")
    try book.changeBase("KWD")
    try check(book.report.current.totals.net == "1.123", "Three decimal amount")
}

private func testLocalRates() throws {
    var sample = try BookState.sample()
    let balances = sample.accounts.map(\.balance)
    for base in ["USD","SGD","USDT","CNY"] {
        try sample.changeBase(base)
        try check(sample.rows.allSatisfy { $0.base_amount != nil } && sample.accounts.map(\.balance) == balances,
                  "Fully quoted example in " + base)
    }
    try rejects("unsupported base") { try sample.changeBase("XXX") }
    var book = BookState.empty()
    try book.createAccount(["name":"USD Card","currency":"USD"])
    try book.saveRate(BookRate(date:"2024-01-01",currency:"USD",base:"CNY",rate:"7.235"))
    for text in ["-1", "0", "1e2", "12345678901", "0.0000000000001"] {
        try rejects("invalid rate " + text) {
            try book.saveRate(BookRate(date:"2024-01-01",currency:"USD",base:"CNY",rate:text))
        }
    }
    try rejects("identical currencies") {
        try book.saveRate(BookRate(date:"2024-01-01",currency:"CNY",base:"CNY",rate:"1"))
    }
    var purchase: [String:Any] = ["kind":"expense","date":"2024-01-12","amount":"1","account_id":1]
    try book.put(purchase)
    try check(book.rows[0].base_amount == "7.24", "New row uses half-up rounding")
    purchase["id"] = 1
    purchase["report_amount"] = "7.19"
    try book.put(purchase)
    try book.changeBase("SGD")
    purchase["report_amount"] = "1.39"
    try book.put(purchase)
    try book.changeBase("CNY")
    purchase["report_amount"] = nil
    purchase["merchant"] = "Updated Name"
    try book.put(purchase)
    try check(book.rows[0].report_amount == "7.19", "Non-financial edits preserve overrides")
    try book.changeBase("SGD")
    try check(book.rows[0].report_amount == "1.39", "Separate override per base")
    purchase["amount"] = "2"
    try book.put(purchase)
    try check(book.rows[0].base_amount == nil, "Changed posting invalidates old manual amounts")
    try book.changeBase("CNY")
    try check(book.rows[0].base_amount == "14.47" && book.rows[0].estimated == true, "Edit revalues from current rate")
    try book.saveRate(BookRate(date:"2024-01-01",currency:"USD",base:"CNY",rate:"7.1",id:1))
    try check(book.rows[0].base_amount == "14.2", "Editing a stored rate revalues existing rows")
    print("PASS  Fixed sample rates, rate validation, manual override retention and edit invalidation")
}

private func writeRequest(_ payload: [String:Any], _ folder: URL) throws {
    let bytes = try JSONSerialization.data(withJSONObject:payload, options:[.sortedKeys])
    try bytes.write(to:folder.appendingPathComponent("request.json"), options:.atomic)
}

@MainActor private func testQueue(_ book: BookState, _ folder: URL, _ cache: CacheFile) throws {
    let client = try BookClient(domain: " LEDGER.EXAMPLE.INVALID ")
    try check(client.domain == "ledger.example.invalid", "Domain normalization")
    for invalid in ["https://ledger.example.invalid", "user@ledger.example.invalid", "127.0.0.1",
                    "ledger.example.invalid/path", "ledger.example.invalid:8888", "a..invalid"] {
        try rejects("invalid domain") { _ = try BookClient(domain: invalid) }
    }
    let item: [String:Any] = ["kind":"expense", "amount":"12.30", "account_id":1, "date":"2024-02-29",
                              "category":"Transport", "merchant":"Offline Metro", "note":"Cross-process retry"]
    let queued = try Outgoing(item:item, book:book)
    let transfer = try Outgoing(item:["kind":"transfer", "amount":"70", "account_id":1, "date":"2024-02-29",
                                      "to_account_id":2, "to_amount":"10"], book:book)
    var changed = book
    changed.sync_id = nil
    try rejects("old server") { _ = try Outgoing(item:item, book:changed) }
    try rejects("edit in queue") { _ = try Outgoing(item:item.merging(["id":2]) { _, new in new }, book:book) }
    let refund: [String:Any] = ["kind":"refund", "amount":"1", "date":"2024-02-29", "account_id":1, "refund_of":2]
    _ = try book.checkedRow(refund)
    try rejects("offline refund") { _ = try Outgoing(item:refund, book:book) }
    changed = book
    changed.base = "USD"
    try rejects("changed base") { _ = try queued.payload(current:changed) }
    changed = book
    changed.accounts[0].name += "Renamed"
    try rejects("renamed source") { _ = try queued.payload(current:changed) }
    changed = book
    changed.accounts[1].currency = "SGD"
    try rejects("changed destination currency") { _ = try transfer.payload(current:changed) }
    changed.accounts.remove(at:1)
    try rejects("deleted destination") { _ = try transfer.payload(current:changed) }
    // Unrelated account edits and a different revision must still allow retry.
    changed.revision = "updated"
    try writeRequest(queued.payload(current:book), folder)
    try check(!cache.exists, "Fresh test directory")
    try cache.write(BookCache(domain:client.domain, book:book, queue:[queued, transfer], fetchedAt:Date()))
    let read = try CacheFile(directory:folder).read()
    try check(read.domain == client.domain && read.queue.map(\.id) == [queued.id, transfer.id], "Queue persisted in order")
    _ = try read.queue[0].payload(current:changed)
    print("PASS  Domain validation, cache round trip, stable request ID and account guards")
}

@main struct CoreTests {
    @MainActor static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw Failure("Run with ios/Tests/run.py") }
            let folder = URL(filePath:CommandLine.arguments[2], directoryHint:.isDirectory)
            let cache = CacheFile(directory:folder)
            let data = try Data(contentsOf:folder.appendingPathComponent("book.json"))
            let book = try JSONDecoder().decode(BookState.self, from:data)
            switch CommandLine.arguments[1] {
            case "enqueue":
                try testLocalBook()
                try testReport(book)
                try testQueue(book, folder, cache)
            case "rates":
                try testCurrencySteps(book, folder)
                try testLocalRates()
                try testMultiCurrency()
                try testHomeDatesAndSpending()
            case "retry":
                let saved = try cache.read()
                try check(saved.book.revision != book.revision && saved.queue.count == 2, "Lost write response")
                try writeRequest(saved.queue[0].payload(current:book), folder)
                print("PASS  Fresh Swift process retried an unacknowledged write from disk")
            case "restore":
                let previous = try cache.read()
                try check(previous.book.sync_id != book.sync_id && previous.queue.count == 2, "Restore changed identity")
                for item in previous.queue {
                    try rejects("old queue on a restored book") { _ = try item.payload(current:book) }
                }
                try cache.clear()
                try check(!cache.exists, "Local cache cleared")
                print("PASS  Fresh Swift process refused both queued writes after real fixture restore")
            default: throw Failure("Unknown test phase")
            }
        } catch {
            print("FAIL  \(error)")
            exit(1)
        }
    }
}

private func testHomeDatesAndSpending() throws {
    var book = BookState.empty()
    for code in ["CNY", "USD", "USDT", "JPY"] {
        try book.createAccount(["name":code, "currency":code])
    }
    for (date, amount) in [("2026-11-30","11"), ("2026-12-01","12"), ("2026-12-20","20"), ("2026-12-21","100")] {
        try book.put(["account_id":1, "date":date, "kind":"expense", "amount":amount])
    }
    // Statistics can point anywhere without moving the two home cards.
    book.selectMonth("2024-01")
    book.today = "2026-12-20"
    let front = book.homePeriod(book.homeMonth)
    let back = book.homePeriod(book.previousHomeMonth)
    try check(front.totals.net == "32" && Set(front.ids["net"] ?? []) == [2,3], "December through today only")
    try check(back.totals.net == "11" && back.ids["net"] == [1], "November includes the last day only in November")
    try check(book.todaysRows.map(\.id) == [3], "No yesterday or future row in recent transactions")
    let yearly = book.statistics(StatisticsDate("2026"))
    try check(yearly.current.totals.net == "143" && yearly.current.daily.suffix(2) == ["11", "132"]
              && yearly.current.cumulative.last == "143", "Annual net and monthly chart")
    try check(yearly.previous?.totals.net == "0" && yearly.current.categories.first?.ids.count == 4, "Annual category IDs")
    let monthly = book.statistics(StatisticsDate("2026-12"))
    try check(monthly.current.totals.net == "132" && monthly.previous?.totals.net == "11", "Whole month and prior")
    let single = book.statistics(StatisticsDate("2026-12-20"))
    try check(single.current.totals.net == "20" && single.current.ids["net"] == [3] && single.previous == nil, "Exact date")
    try check(StatisticsDate("2024-02").days == 29 && StatisticsDate("2025-02").days == 28 &&
              StatisticsDate("2026").days == 0, "Gregorian wheel limits")
    print("PASS  Year, month, single date, category IDs, cumulative chart, leap year")
    book.today = "2027-01-01"
    try check(book.previousHomeMonth == "2026-12" && book.homePeriod(book.previousHomeMonth).totals.net == "132", "January rolls back to December")
    try check(book.todaysRows.isEmpty && book.comparisonMonths.first == "2026-12", "No stale transactions on an empty day")
    print("PASS  November/December separation, December/January rollover, independent statistics and today-only rows")

    var ledger = BookState.empty()
    ledger.accounts = book.accounts
    let date = "2026-12-20"
    try ledger.saveRate(BookRate(date:date, currency:"USDT", base:"CNY", rate:"7"))
    try ledger.saveRate(BookRate(date:date, currency:"USD", base:"USDT", rate:"0.99"))
    try ledger.put(["account_id":1,"date":date,"kind":"expense","amount":"70"])
    try ledger.put(["account_id":2,"date":date,"kind":"expense","amount":"10"])
    try ledger.put(["account_id":2,"date":date,"kind":"refund","refund_of":2,"amount":"2"])
    try ledger.put(["account_id":3,"date":date,"kind":"expense","amount":"3.12345678"])
    try ledger.put(["account_id":2,"date":date,"kind":"transfer","amount":"25","to_account_id":3,"to_amount":"24.90","fee":"0.5"])
    try ledger.put(["account_id":1,"date":date,"kind":"income","amount":"1000"])
    try ledger.put(["account_id":1,"date":date,"kind":"adjustment","amount":"1000"])
    try ledger.put(["account_id":4,"date":date,"kind":"expense","amount":"100"])
    let totals = CurrencySpending(ledger)
    try check(totals.amounts == ["CNY":70,"USD":decimal("11.62345678"),"JPY":100], "USDT joins USD once and only fees count")
    try check(totals.total == decimal("21.53845678") && totals.missing == [8], "USDT uses historical quotes, not USD nominal grouping")
    try check(Set(totals.ids["USD"] ?? []) == [2,3,4,5] && ledger.base == "CNY", "USD drilldown, no change to base")
    try ledger.changeBase("USDT")
    try check(CurrencySpending(ledger).total == totals.total, "Independent of displayed base")
    ledger.today = date
    try check(ledger.todaysRows.count == 8, "No six-row limit")
    print("PASS  Original currencies, USD grouping, actual USDT quotes, missing rates, refunds and transfer fees")
}
