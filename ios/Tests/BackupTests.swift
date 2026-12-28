import Foundation

@main struct BackupTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-test-" + UUID().uuidString)
        let directory = root.appendingPathComponent("Ledger/Shizhang Data")
        let recovery = root.appendingPathComponent("recovery/backup.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var assertions = 0
        func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try value() else { throw BookError(label) }
            assertions += 1
        }
        func reject(_ label: String, _ action: () throws -> Void) throws {
            do { try action() } catch { assertions += 1; return }
            throw BookError("Accepted " + label)
        }
        var book = BookState.empty()
        try book.createAccount(["name": "Test Wallet", "currency": "CNY", "opening_balance": "100", "opening_date": "2024-01-01"])
        try book.put(["kind": "expense", "account_id": book.accounts[0].id, "date": "2026-12-16", "amount": "28.50", "merchant": "Pine Cafe", "category": "Dining"])
        let first = try DriveCodec.archive(book)
        let path = directory.appendingPathComponent("Personal Ledger.json")
        try first.write(to: path)
        let decoded = try DriveCodec(data: first).state(month: "2026-12")
        try check(decimal(decoded.accounts[0].balance) == decimal("71.50"), "exact restored balance")
        try check(decoded.rows.count == 1, "archived rows")
        let preview = try BackupPreview.read(path, revision: "expected", month: "2026-12")
        try check(preview.accounts == 1 && preview.transactions == 1 && preview.expectedRevision == "expected", "preview")
        let file = try DriveFile(folder: directory)
        let session = DriveSession(file: file, version: first)
        var next = decoded
        try next.put(["kind": "expense", "account_id": next.accounts[0].id, "date": "2026-12-17", "amount": "0.01", "merchant": "Another Entry"])
        var codec = try DriveCodec(data: first)
        let second = try codec.encode(next)
        let restored = try session.restoring(second, month: "2026-12", recoveryURL: recovery)
        try check(restored.1.rows.count == 2 && decimal(restored.1.accounts[0].balance) == decimal("71.49"), "restore transactions/balances")
        try check(Data(contentsOf: recovery) == first, "pre-restore recovery exact bytes")
        try check(file.read() == second, "replacement exact bytes")
        try reject("stale restore") { _ = try session.restoring(first, month: "2026-12", recoveryURL: recovery) }
        try reject("corrupt restore") { _ = try restored.0.restoring(Data("{}".utf8), month: "2026-12", recoveryURL: recovery) }
        try check(file.read() == second, "failure leaves ledger unchanged")
        try check(Data(contentsOf: recovery) == first, "failure leaves recovery unchanged")
        try reject("recovery copy failure") { _ = try restored.0.restoring(first, month: "2026-12", recoveryURL: path.appendingPathComponent("invalid")) }
        try check(file.read() == second, "copy failure leaves ledger unchanged")
        print("PASS \(assertions) backup round-trip, recovery and conflict checks")
    }
}
