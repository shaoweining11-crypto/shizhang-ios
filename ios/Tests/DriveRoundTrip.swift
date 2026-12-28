import Foundation

private func check(_ condition: Bool, _ message: String, line: Int = #line) throws {
    if !condition { throw BookError("DriveRoundTrip.swift:\(line) — \(message)") }
}

private func mustRefuse(_ label: String, _ operation: () throws -> Void) throws {
    do { try operation() }
    catch { return }
    throw BookError("Unexpectedly accepted " + label)
}

private func compare(_ book: BookState, against url: URL) throws {
    let mac = try JSONDecoder().decode(BookState.self, from:Data(contentsOf:url))
    try check(book.base == mac.base && book.rows.map(\.id) == mac.rows.map(\.id), "Currency and transaction IDs")
    try check(book.accounts.map(\.historical) == mac.accounts.map(\.historical), "Historical accounts")
    try check(book.accounts.map { decimal($0.balance) } == mac.accounts.map { decimal($0.balance) }, "Balances")
    for (row, reference) in zip(book.rows, mac.rows) {
        try check(row.kind == reference.kind && row.account_id == reference.account_id &&
                  row.to_account_id == reference.to_account_id && row.refund_of == reference.refund_of &&
                  row.note == reference.note && row.merchant == reference.merchant, "Content for row \(row.id)")
        try check(row.base_amount.map(decimal) == reference.base_amount.map(decimal) &&
                  row.base_fee.map(decimal) == reference.base_fee.map(decimal) &&
                  row.report_amount.map(decimal) == reference.report_amount.map(decimal) &&
                  row.estimated == reference.estimated && row.fee_estimated == reference.fee_estimated,
                  "FX and manual quotes for row \(row.id)")
        // The Python iCloud importer identifies its provider. The native
        // app uses the same monthly format for local and server archives.
        var expectedSources = (reference.sources ?? []).compactMap(\.source)
        if expectedSources.last == "iCloud Monthly Ledger" {
            try check(row.workbook != nil, "Workbook link for row \(row.id)")
            expectedSources[expectedSources.count - 1] = "Monthly Ledger"
        }
        try check((row.sources ?? []).compactMap(\.source) == expectedSources,
                  "Source names for row \(row.id)")
    }
    let phone = book.report.current, desktop = mac.report.current
    try check(phone.ids == desktop.ids && phone.estimated == desktop.estimated &&
              phone.daily.map(decimal) == desktop.daily.map(decimal) &&
              decimal(phone.totals.balance) == decimal(desktop.totals.balance), "Monthly report")
}

private func edit(_ directory: URL) throws {
    let data = try Data(contentsOf:directory.appendingPathComponent("mac.json"))
    var codec = try DriveCodec(data:data)
    var book = try codec.state(month:"2024-02")
    try compare(book, against:directory.appendingPathComponent("reference.json"))
    try check(book.rows.first { $0.id == 4 }?.note == "Receipt A\\B\nSecond line\t/🍜", "Mac control characters")
    try check(book.rows.first { $0.id == 1 }?.workbook?.estimated == true, "Workbook estimate")
    try check(book.rows.first { $0.id == 2 }?.refund_of == nil, "Unlinked historical refund")
    for id in [1, 5] {
        var copy = book
        try mustRefuse("deleting an imported row") {
            try copy.remove(id)
            _ = try codec.encode(copy)
        }
    }
    for file in ["bad-hash.json","bad-entries.json"] {
        let damaged = try Data(contentsOf:directory.appendingPathComponent(file))
        try mustRefuse(file) { _ = try DriveCodec(data:damaged).state(month:"2024-02") }
    }
    try book.changeBase("SGD")
    try check(book.rows.first { $0.id == 4 }?.report_amount == "4.07", "Inactive Mac manual quote")
    try book.changeBase("USDT")
    try book.createAccount(["name":"Phone SGD Card 📱", "currency":"SGD", "opening_balance":"10"])
    guard let target = book.accounts.first(where: { $0.currency == "SGD" }) else { throw BookError("No SGD account") }
    try book.saveRate(BookRate(date:"2024-02-01",currency:"SGD",base:"USDT",rate:"0.75005"))
    try book.put(["id":1,"kind":"expense","merchant":"Test Noodle House/A","category":"Work Meal","date":"2024-02-01",
                  "amount":"8.30","account_id":1,"note":"Checked on phone"])
    try book.remove(6)
    try book.put(["kind":"transfer","date":"2024-02-08","account_id":3,"to_account_id":target.id,
                  "amount":"20.00","to_amount":"27.50","fee":"0.10"])
    guard let transfer = book.rows.first(where: { $0.kind == "transfer" }) else { throw BookError("No transfer") }
    try check(transfer.id > 7, "Deleted transaction ID must not be reused")
    let item: [String:Any] = ["kind":"expense","date":"2024-02-09","currency":"USD","amount":"2.20",
        "settlement_amount":"3.10","report_amount":"2.28123456","account_id":target.id,
        "merchant":"Phone \"Coffee/Shop\" ☕️","category":"Dining","note":"Reimbursement A\\B\nSecond line\t/🧾","remember":true]
    try book.put(item)
    guard let purchase = book.rows.first(where: { $0.date == "2024-02-09" }) else { throw BookError("No purchase") }
    try book.put(["kind":"refund","date":"2024-02-10","currency":"USD","amount":"0.29",
                  "account_id":target.id,"refund_of":purchase.id,"settlement_amount":"0.38",
                  "report_amount":"0.29000001"])
    try book.changeBase("CNY")
    var edit = item
    edit["id"] = purchase.id
    edit["report_amount"] = "16.20"
    try book.put(edit)
    try book.changeBase("USDT")
    let encoded = try codec.encode(book)
    try mustRefuse("replaying an old file revision") { _ = try codec.encode(book) }
    try encoded.write(to:directory.appendingPathComponent("phone.json"), options:.atomic)
    let reopened = try DriveCodec(data:encoded).state(month:"2024-02")
    try JSONEncoder().encode(reopened).write(to:directory.appendingPathComponent("phone-state.json"))
    print("PASS  Swift read Mac data, rejected damaged archives and protected historical/imported rows")
}

@main struct DriveRoundTrip {
    static func main() {
        do {
            guard CommandLine.arguments.count == 3 else { throw BookError("Run DriveRoundTrip.py") }
            let directory = URL(filePath:CommandLine.arguments[2], directoryHint:.isDirectory)
            switch CommandLine.arguments[1] {
            case "edit": try edit(directory)
            case "read":
                let raw = try Data(contentsOf:directory.appendingPathComponent("mac-return.json"))
                let book = try DriveCodec(data:raw).state(month:"2024-02")
                try compare(book, against:directory.appendingPathComponent("mac-reference.json"))
                try check(book.rows.contains { $0.note == "Mac reviewed test entry ✅" }, "Mac changes reached phone")
                print("PASS  Fresh Swift process read Mac changes, balances, quotes and report")
            default: throw BookError("Unknown test phase")
            }
        } catch {
            print("FAIL  \(error)")
            exit(1)
        }
    }
}
