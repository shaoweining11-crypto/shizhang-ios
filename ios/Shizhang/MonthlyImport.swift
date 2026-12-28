import Foundation

struct MonthlyImportPreview: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    let expectedRevision, filename, month, total: String
    let added, duplicate, possible: Int
    let accountNames: [String]
    let items: [Item]
    struct Item: Identifiable, Sendable {
        let id: Int
        let date, merchant, kind, amount, currency: String
    }

    static func read(_ url: URL, original: Data, revision: String, selectedMonth: String) throws -> MonthlyImportPreview {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var failure: NSError?, result: Result<Data,Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { granted in
            result = Result {
                let info = try granted.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey])
                guard info.isRegularFile == true, let size = info.fileSize, size > 0, size <= 5 * 1024 * 1024 else { throw BookError("Please choose an XLSX monthly ledger of 5 MiB or less.") }
                return try Data(contentsOf: granted)
            }
        }
        if let failure { throw failure }
        guard let result else { throw BookError("Cannot read the monthly ledger; please download it to this device in Files first.") }
        return try prepare(raw: result.get(), filename: url.lastPathComponent, original: original,
                           revision: revision, selectedMonth: selectedMonth)
    }

    static func prepare(raw: Data, filename: String, original: Data, revision: String, selectedMonth: String) throws -> MonthlyImportPreview {
        let workbook = try MonthlyWorkbook.read(raw)
        var codec = try DriveCodec(data: original)
        let result = try codec.appendMonthly(workbook.records, month: workbook.month, digest: workbook.digest, selectedMonth: selectedMonth)
        let book = try DriveCodec(data: result.data).state(month: selectedMonth)
        let codes = Set(workbook.records.map { $0.cells[7] })
        return MonthlyImportPreview(data: result.added == 0 ? original : result.data,
            expectedRevision: revision, filename: filename, month: workbook.month, total: workbook.total.stringForBook("USDT"),
            added: result.added, duplicate: result.duplicate, possible: result.possible,
            accountNames: book.accounts.filter { $0.historical && codes.contains($0.currency) }.map(\.name),
            items: workbook.records.map { entry in
                let c = entry.cells, value = decimal(c[6])
                return Item(id:entry.line,date:c[0],merchant:c[2].isEmpty ? c[4] : c[2],
                            kind:value > 0 ? "Expense" : c[3] == "Income" ? "Income" : "Refund",
                            amount:abs(value).stringForBook(c[7]),currency:c[7])
            })
    }
}
