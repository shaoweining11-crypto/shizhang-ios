import Foundation

@main struct PaymentSyncTests {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let address = args[1]
        let folder = URL(fileURLWithPath: args[2])
        let full = try String(contentsOf: folder.appendingPathComponent("token.txt"), encoding: .utf8)
        let read = try String(contentsOf: folder.appendingPathComponent("readonly_token.txt"), encoding: .utf8)
        let key = "ledger.display." + address
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: key) }
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "rates": [], "paymentMethods": ["Visa", "Salary Card"]
        ]), forKey: key)
        let remote = try ServerSession(address: address, token: full)
        _ = try await remote.putPaymentMethods(["Alipay", "VISA"], version: 0)
        let cache = ServerBookCache(file: folder.appendingPathComponent("snapshot"))
        let phone = BookStore(cache: cache)
        try await phone.openServer(address: address, token: read, restoring: true)
        precondition(phone.readOnly && phone.paymentMethods == ["Alipay", "VISA"])
        do {
            try await phone.savePaymentMethods([])
            fatalError("read-only edit")
        } catch is BookError {}
        phone.exitBook()
        try await phone.openServer(address: address, token: full, restoring: true)
        precondition(phone.paymentMethods == ["Alipay", "VISA", "Salary Card"])
        let original = phone.snapshotID
        let merged = try await remote.fetchPaymentMethods()
        precondition(merged?.version == 2 && merged?.names == phone.paymentMethods)
        let edited = ["CMB 1234", "Salary Card", "VISA", "Alipay"]
        try await phone.savePaymentMethods(edited)
        let saved = try await remote.fetchPaymentMethods()
        precondition(saved?.version == 3 && saved?.names == edited)
        let changed = ["Bank Card", "Alipay"]
        _ = try await remote.putPaymentMethods(changed, version: 3)
        do {
            try await phone.savePaymentMethods(["Old Version"])
            fatalError("stale edit")
        } catch is BookError {}
        precondition(phone.paymentMethods == changed)
        _ = try await remote.putPaymentMethods(["Bank Card"], version: 4)
        await phone.checkServer()
        precondition(phone.paymentMethods == ["Bank Card"] && phone.snapshotID == original)
        _ = try await remote.putPaymentMethods([], version: 5)
        await phone.refresh()
        precondition(phone.paymentMethods.isEmpty)
        await cache.flush()
        phone.exitBook()
        _ = try await remote.putPaymentMethods(["New Card"], version: 6)
        try await phone.openServer(address: address, token: full, restoring: true, allowPreview: true)
        precondition(phone.previewing && phone.paymentMethods.isEmpty)
        for _ in 0..<300 where phone.previewing { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!phone.previewing && phone.paymentMethods == ["New Card"])
        try await phone.savePaymentMethods([])
        let empty = try await remote.fetchPaymentMethods()
        precondition(empty?.version == 8 && empty?.names == [])
        print("PASS: legacy merge, read-only, ordering, conflicts, polling, clear, cache and restart")
    }
}
