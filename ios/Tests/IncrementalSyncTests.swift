import Foundation

/// Compiled against both App source trees. All credentials and files are
/// synthetic and live under the runner's disposable loopback directory.
@main struct IncrementalSyncTests {
    @MainActor static func main() async throws {
        let address = CommandLine.arguments[1]
        precondition(address.hasPrefix("http://127.0.0.1:"))
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        func mode(_ phase: String) throws {
            try Data(phase.utf8).write(to: folder.appendingPathComponent("phase"), options: .atomic)
        }
        func credential(_ file: String) throws -> String {
            try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        }
        let full = try credential("token.txt")
        let read = try credential("readonly_token.txt")
        let writer = BookStore(cache: .init(file: folder.appendingPathComponent("writer")))
        let cache = ServerBookCache(file: folder.appendingPathComponent("reader"))
        let reader = BookStore(cache: cache)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let day = BookDate.key()
        try mode("open")
        try await writer.openServer(address: address, token: full, restoring: true)
        try await reader.openServer(address: address, token: read, restoring: true)
        precondition(writer.openTiming.contains("Full Check"))
        precondition(writer.server?.atomicReplace == true && writer.server?.binaryReceipts == true)
        precondition(reader.readOnly && reader.book.rows.count == 1 && reader.book.rows[0].sid != nil)
        guard let session = writer.server else { throw BookError("No isolated connection") }
        func equivalent(_ store: BookStore) async throws {
            try mode("reference")
            let fresh = try await ServerBook.download(session, month: store.month)
            let same = try encoder.encode(fresh.state) == encoder.encode(store.book)
            precondition(same && fresh.syncData != nil && store.serverVersion == fresh.version && store.syncIssue == nil)
        }
        func item(_ name: String, _ amount: String = "10.50") -> [String: Any] {
            ["kind":"expense", "date":day, "merchant":name, "amount":amount, "category":"Dining", "currency":"CNY", "note":"Test"]
        }
        func merchant(_ name: String) throws -> LedgerRow {
            guard let row = writer.book.rows.first(where: { $0.merchant == name }) else { throw BookError("Test entry not found") }
            return row
        }
        let image = Data([137,80,78,71,13,10,26,10]) + Data(0...255) + Data([13,10])
        try mode("context-open")
        let legacy = try await ServerBook.open(session, month: writer.month, cache: nil, includePayments: true)
        precondition(legacy.session.identity?.username == session.identity?.username && legacy.payments.value != nil)
        precondition(legacy.book.syncData != nil && legacy.book.version == writer.serverVersion)
        // If an operation ID cannot be persisted, fail before contacting
        // the server. Use an ordinary file as a deterministic directory error.
        try mode("blocked-intent")
        var blocked = session
        blocked.pendingDirectory = folder.appendingPathComponent("occupied")
        try Data().write(to: blocked.pendingDirectory)
        do {
            _ = try await blocked.saveEntry(["date": day, "time":"11:15", "merchant":"Unsent",
                "kind":"expense", "currency":"CNY", "total":"1.00"], baseVersion: writer.serverVersion)
            fatalError("sent a mutation without durable operation tracking")
        } catch let problem as BookError {
            precondition(problem.message.contains("This operation was not sent") && !problem.message.contains(folder.path))
        }
        try mode("denied")
        do {
            _ = try await session.checkBook(base: legacy.book.syncBase)
            fatalError("access denied was retried")
        } catch is ServerSession.AccessDenied {}
        try mode("receipt")
        try await writer.saveTransaction(item("Original"), original: image)
        precondition(writer.writeTiming.contains("Incremental Check"))
        let initial = try merchant("Original")
        guard case .text(let sid) = initial.sid else { throw BookError("Receipt has no stable ID") }
        precondition(initial.receiptCount == 1 && initial.serverTime != nil)
        try mode("peer")
        await reader.refresh()
        precondition(reader.refreshTiming?.contains("Incremental Check") == true)
        let copy = reader.book.rows.first(where: { $0.sid == initial.sid })!
        async let one = reader.receiptEntry(copy)
        async let two = reader.receiptEntry(copy)
        let links = try await [one, two]
        precondition(links.allSatisfy { $0?.receipt_count == 1 })
        try await equivalent(reader)
        let original = try await session.receiptImage(sid: sid, number: 0)
        precondition(original == image)
        try mode("edit")
        var edit = item("Original", "8.25")
        edit["id"] = initial.id
        edit["date"] = BookDate.shifted(String(day.prefix(7)), -1) + "-01"
        try await writer.saveTransaction(edit)
        let moved = try merchant("Original")
        precondition(moved.sid == initial.sid && moved.date == edit["date"] as? String)
        try await equivalent(writer)
        try mode("refund")
        var refund = item("Linked", "2.25")
        refund["kind"] = "refund"
        refund["refund_of"] = moved.id
        try await writer.saveTransaction(refund)
        let linked = try merchant("Linked")
        let parent = try merchant("Original")
        precondition(linked.refund_of == parent.id && parent.sid == initial.sid)
        try await equivalent(writer)
        try mode("delete")
        try await writer.deleteTransaction(linked)
        precondition(writer.writeTiming.contains("Incremental Check"))
        try await equivalent(writer)
        try mode("replace")
        let old = try merchant("Original")
        var replacement = item("Income Record")
        replacement["kind"] = "income"
        replacement["category"] = "Salary"
        replacement["id"] = old.id
        try await writer.saveTransaction(replacement)
        let changed = try merchant("Income Record")
        precondition(changed.sid == initial.sid && changed.kind == "income" && changed.category == "Salary" && changed.receiptCount == 1)
        try await equivalent(writer)
        try mode("restart")
        await cache.flush()
        reader.exitBook()
        precondition(reader.refreshTiming == nil)
        try await reader.openServer(address: address, token: read, restoring: true)
        precondition(reader.openTiming.contains("Incremental Check"))
        try await equivalent(reader)
        try mode("broken-inline")
        try await writer.saveTransaction(item("Corrupt Response"))
        precondition(writer.writeTiming.contains("Redownloaded & Verified"))
        try await equivalent(writer)
        try mode("broken-peer")
        await reader.refresh()
        precondition(reader.refreshTiming?.contains("Redownloaded & Verified") == true)
        try await equivalent(reader)
        try mode("drop-history")
        try await writer.saveTransaction(item("Gap", "1.10"))
        try await equivalent(writer)
        try mode("gap")
        await reader.refresh()
        precondition(reader.refreshTiming?.contains("Full Check") == true)
        try await equivalent(reader)
        // A new original can arrive without a ledger rebuild. Also exercise a
        // proxy stripping the context header on just this response.
        guard case .text(let baselineSID) = try merchant("baseline").sid else { throw BookError("Missing ID") }
        let originalURL = folder.appendingPathComponent("users/1/receipts/originals/" + baselineSID)
        try image.write(to: originalURL, options: .atomic)
        let oldVersion = reader.serverVersion
        try mode("stripped-header")
        await reader.refresh()
        precondition(reader.serverVersion == oldVersion && reader.book.rows.first { $0.merchant == "baseline" }?.receiptCount == 1)
        try await equivalent(reader)
        try mode("receipt-revision")
        await writer.refresh()
        try await equivalent(writer)
        try mode("extra")
        try await writer.saveTransaction(item("Changed Pending Check"))
        try mode("mismatched-receipts")
        await reader.refresh()
        try await equivalent(reader)
        try mode("extra")
        try await writer.saveTransaction(item("Proxy-edited Response"))
        try mode("damaged-context")
        await reader.refresh()
        try await equivalent(reader)
        try mode("nochange")
        let generation = writer.snapshotID
        await writer.refresh()
        precondition(writer.refreshTiming?.contains("No Changes") == true)
        precondition(generation == writer.snapshotID && writer.syncIssue == nil)
        try mode("stale")
        _ = try await session.postEntry(["date":day, "time":"10:00", "kind":"transfer", "merchant":"Transfer Test",
            "total":"5", "currency":"CNY", "fee":"0.35", "to_currency":"USD", "to_amount":"0.68"])
        do {
            writer.sheet = .entry
            try await writer.deleteTransaction(changed)
            fatalError("stale delete committed")
        } catch is ServerSession.VersionConflict {}
        precondition(writer.serverVersion == nil)
        writer.sheet = nil
        for _ in 0..<250 where writer.serverVersion == nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(writer.serverVersion != nil && writer.syncIssue == nil)
        let transfer = try merchant("Transfer Test")
        precondition(transfer.kind == "transfer" && decimal(transfer.fee) == decimal("0.35") && (try? merchant("Income Record")) != nil)
        try await equivalent(writer)
        try mode("export")
        let export = try await writer.exportBook()
        let raw = try JSONSerialization.jsonObject(with: export) as! [String:Any]
        precondition(raw["sync"] == nil && raw["delta"] == nil)
        await reader.refresh()
        precondition(reader.server?.supportsEvents == true && reader.serverVersion == writer.serverVersion)
        func awaitUpdate(_ checks: Int) async throws {
            for _ in 0..<checks where reader.serverVersion != writer.serverVersion {
                try await Task.sleep(for:.milliseconds(20))
            }
            precondition(reader.serverVersion == writer.serverVersion && reader.syncIssue == nil)
        }
        func waitForPinnedReply(_ stage: String) async throws {
            let path = folder.appendingPathComponent(stage + "-ready").path
            for _ in 0..<500 {
                if FileManager.default.fileExists(atPath: path) { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw BookError("Did not receive the expected test response")
        }
        func releaseReply(_ stage: String) throws {
            try Data().write(to: folder.appendingPathComponent(stage + "-release"))
        }
        try mode("stream")
        let live = Task { await reader.monitorServer() }
        try await Task.sleep(for:.milliseconds(150))
        reader.sheet = .entry
        let initialVersion = reader.serverVersion
        try await writer.saveTransaction(item("Editing Notice 1"))
        try await writer.saveTransaction(item("Editing Notice 2"))
        try await Task.sleep(for:.milliseconds(120))
        precondition(reader.serverVersion == initialVersion)
        reader.sheet = nil
        try await awaitUpdate(120)
        live.cancel()
        await live.value
        reader.sceneChanged(.background)
        try await writer.saveTransaction(item("Back to Foreground"))
        reader.sceneChanged(.active)
        try await awaitUpdate(120)
        try mode("fallback")
        let fallback = Task { await reader.monitorServer() }
        try await writer.saveTransaction(item("Offline Polling"))
        try await awaitUpdate(400)
        fallback.cancel()
        await fallback.value
        try await equivalent(reader)
        // Seven writes while the peer's first response is held should
        // require only that read and one check of the newest generation.
        try mode("burst")
        let readerMonitor = Task { await reader.monitorServer() }
        let writerMonitor = Task { await writer.monitorServer() }
        try await Task.sleep(for: .milliseconds(150))
        let priorVersion = reader.serverVersion
        try await writer.saveTransaction(item("Consecutive Entry 1"))
        try await waitForPinnedReply("burst")
        for n in 2...7 { try await writer.saveTransaction(item("Consecutive Entry \(n)")) }
        precondition(reader.serverVersion == priorVersion)
        try releaseReply("burst")
        try await awaitUpdate(200)
        readerMonitor.cancel()
        writerMonitor.cancel()
        await readerMonitor.value
        await writerMonitor.value
        try await equivalent(reader)
        // A newer manual refresh wins if an earlier automatic check returns
        // after it. Both responses have valid but different book versions.
        try mode("overlap")
        try await writer.saveTransaction(item("Old Auto Check"))
        let earlier = Task { await reader.checkServer() }
        try await waitForPinnedReply("overlap")
        try await writer.saveTransaction(item("Newer Manual Refresh"))
        await reader.refresh()
        precondition(reader.serverVersion == writer.serverVersion)
        let latestSnapshot = reader.snapshotID
        try releaseReply("overlap")
        await earlier.value
        precondition(reader.snapshotID == latestSnapshot)
        try await equivalent(reader)
        // Several moves, new rows, deletion and a surviving linked refund must
        // all renumber identically to a full book, even after skipped versions.
        try mode("batch-base")
        try await writer.saveTransaction(item("Original Expense"))
        var partial = item("Partial Refund", "1.25")
        partial["kind"] = "refund"
        partial["refund_of"] = try merchant("Original Expense").id
        try await writer.saveTransaction(partial)
        await reader.refresh()
        try await equivalent(reader)
        try mode("batch-write")
        try await writer.deleteTransaction(merchant("Changed Pending Check"))
        for (offset, name) in ["Proxy-edited Response", "Editing Notice 1"].enumerated() {
            var change = item(name, "9.25")
            change["id"] = try merchant(name).id
            change["date"] = BookDate.shifted(String(day.prefix(7)), -1-offset) + "-02"
            try await writer.saveTransaction(change)
        }
        try await writer.saveTransaction(item("New 1"))
        try await writer.saveTransaction(item("New 2"))
        try mode("batch-read")
        await reader.refresh()
        try await equivalent(reader)
        try await equivalent(writer)
        // Cut the connection after commit. The operation receipt must
        // confirm exactly one POST, followed only by reads.
        try mode("lost-after-commit")
        let countBeforeLoss = writer.book.rows.count
        try await writer.saveTransaction(item("Response Lost"))
        precondition(writer.writeTiming.contains("Redownloaded & Verified"))
        precondition(writer.book.rows.count == countBeforeLoss + 1)
        precondition(writer.book.rows.filter { $0.merchant == "Response Lost" }.count == 1)
        try await equivalent(writer)
        // The server can also fail before any commit. Do not replay the
        // request on its own, even if the receipt lookup returns 404.
        try mode("lost-before-commit")
        do {
            try await writer.saveTransaction(item("Unsubmitted"))
            fatalError("unpublished write was reported as saved")
        } catch is ServerSession.UnconfirmedWrite {}
        precondition(writer.serverVersion == nil)
        try mode("recover-after-loss")
        await writer.refresh()
        precondition(writer.book.rows.count == countBeforeLoss + 1)
        precondition(!writer.book.rows.contains { $0.merchant == "Unsubmitted" })
        try await equivalent(writer)
        // A deliberate user retry first checks the original request ID.
        try mode("manual-retry")
        try await writer.saveTransaction(item("Unsubmitted"))
        precondition(writer.book.rows.filter { $0.merchant == "Unsubmitted" }.count == 1)
        try await equivalent(writer)
        await reader.refresh()
        try await equivalent(reader)
        for (phase, count) in [("rate-first", 1024), ("rate-next", 1027)] {
            try mode(phase)
            try await writer.saveTransaction(item(phase))
            await reader.refresh()
            precondition(reader.book.rates?.count == count && reader.serverVersion == writer.serverVersion)
            try await equivalent(reader)
            try await equivalent(writer)
        }
        try mode("rate-damaged")
        try await writer.saveTransaction(item("Rate Response Corrupt"))
        precondition(writer.book.rates?.count == 1030 && writer.book.rates?.last?.rate == "0.149")
        try await equivalent(writer)
        print("PASS: SSE after editor closes, foreground and disconnected polling")
        print("PASS: SID, binary receipt, month move, refund links, atomic replacement, cross-device delta, cache restart, corruption, gap, CAS, transfer fee, backup")
    }
}
