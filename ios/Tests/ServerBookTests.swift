import Foundation
import CryptoKit

@main struct ServerBookTests {
    // Use the disposable session to write authenticated v3 fixtures. They
    // must reach the field parser, even when ordinary damaged files would
    // have been rejected by the outer encrypted container.
    private static func rejectMalformedFields(_ cache: ServerBookCache, _ session: ServerSession, _ month: String) async throws {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(session.token.utf8)),
            salt: Data("shizhang.server-book.v1".utf8), info: Data(session.baseURL.absoluteString.utf8), outputByteCount: 32)
        let schema = Data("shizhang.snapshot.v3".utf8)
        let saved = try Data(contentsOf: cache.file)
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: saved), using: key, authenticating: schema)
        let sid = Data("s0123456789abcdef".utf8)
        let maximum = Data("i\(Int.max)".utf8)
        let cases: [(Data, Data)] = [
            (Data("plain ASCII".utf8), Data([0x61, 0xc0, 0x80])),
            (Data("Multi-line\nMonthly Ledger".utf8), Data([0xf0, 0x9f, 0x92])),
            (maximum, maximum + Data("0".utf8)),
            (maximum, Data("i12x".utf8)),
            (sid, Data("x0123456789abcdef".utf8)),
            (sid, Data([0x73, 0xfe])),
        ]
        for (pattern, invalid) in cases {
            guard let range = bytes.range(of: pattern) else { throw BookError("Missing packed field fixture") }
            var malformed = bytes
            malformed.replaceSubrange(range, with: invalid)
            guard let sealed = try AES.GCM.seal(malformed, using: key, authenticating: schema).combined else {
                throw BookError("Missing encrypted fixture")
            }
            try sealed.write(to: cache.file, options: [.atomic, .completeFileProtection])
            let read = await cache.preview(session, month: month)
            precondition(read == nil, "Malformed packed field was accepted")
        }
        try saved.write(to: cache.file, options: [.atomic, .completeFileProtection])
        print("PASS: invalid UTF-8, overflow, bad integers and SID tags rejected")
    }

    @MainActor static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let cache = ServerBookCache(file: folder.appendingPathComponent("cache"))
        let address = CommandLine.arguments[2]
        let token = String(repeating: "x", count: 43)
        let connection = try ServerSession(address: address, token: token)
        let month = BookDate.currentMonth
        var sample = try BookState.sample()
        sample.rows = (1...2000).map { i in
            var row = sample.rows[0]
            row.id = i
            row.merchant = "synthetic-merchant"
            return row
        }
        let archive = try DriveCodec.archive(sample)
        try archive.write(to: folder.appendingPathComponent("ledger"))
        func mode(_ name: String) throws {
            try Data(name.utf8).write(to: folder.appendingPathComponent("mode"), options: .atomic)
        }
        func waitForCache(_ expected: Bool) async throws {
            for _ in 0..<300 where cache.exists != expected { try await Task.sleep(for: .milliseconds(10)) }
            precondition(cache.exists == expected)
        }
        try mode("baseline")
        let start = ContinuousClock.now
        _ = try await connection.account("me")
        let old = try await ServerBook.download(connection, month: month)
        print("serial, full \(archive.count) bytes:", start.duration(to: .now))
        try mode("cold")
        let coldStart = ContinuousClock.now
        let cold = try await ServerBook.open(connection, month: month, cache: cache)
        print("parallel, full:", coldStart.duration(to: .now))
        precondition(!cold.reused && cold.book.state.revision == old.state.revision)
        var stripped = try JSONSerialization.jsonObject(with: archive) as! [String: Any]
        var payload = stripped["payload"] as! [String: Any]
        var tables = payload["tables"] as! [String: Any]
        tables.removeValue(forKey: "rates")
        payload["tables"] = tables
        stripped["payload"] = payload
        let delta = try JSONSerialization.data(withJSONObject: stripped)
        let restored = try DriveCodec(data: delta, restoredRates: old.state.rates).state(month: month)
        precondition(restored.revision == old.state.revision)
        do {
            _ = try DriveCodec(data: delta, restoredRates: [])
            fatalError("wrong exchange rates accepted")
        } catch is BookError {}
        cache.save(cold.book, for: cold.session)
        try await waitForCache(true)
        let encrypted = try Data(contentsOf: cache.file)
        precondition(encrypted.range(of: Data("synthetic-merchant".utf8)) == nil)
        precondition(encrypted.range(of: Data("alice".utf8)) == nil)
        try mode("warm")
        let warmStart = ContinuousClock.now
        let warm = try await ServerBook.open(connection, month: month, cache: cache)
        print("parallel, version match:", warmStart.duration(to: .now))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let same = try encoder.encode(old.state) == encoder.encode(warm.book.state)
        precondition(warm.reused && same)
        var packedState = old.state
        packedState.rows[0].note = "☘️\u{0}\\\n"
        packedState.rows[0].sid = .text("0123456789abcdef")
        packedState.rows[0].serverTime = "10:11"
        packedState.rows[0].receiptCount = 2
        packedState.rows[1].sid = .number(52)
        packedState.rows[2].sid = .number(Int.max)
        packedState.rows[3].sid = .number(Int.min)
        packedState.rows[4].sid = nil
        packedState.rows[4].note = "\u{0}\u{7f} plain ASCII"
        packedState.rows[4].estimated = true
        packedState.rows[4].fee_estimated = nil
        packedState.rows[5].note = "e\u{0301} \u{fffd} \u{80}"
        packedState.rows[0].workbook = .init(date: "2026-11-03", amount: "3.44", currency: "CNY", quote: "0.5", estimated: true)
        packedState.rows[0].sources = [.init(source: nil), .init(source: "Multi-line\nMonthly Ledger")]
        packedState.rows[0].manualAmounts = ["USDT":"0.03"]
        packedState.rows[1].manualAmounts = [:]
        packedState.rows[0].fee_rate_id = 17
        packedState.rows[0].fee_estimated = false
        packedState.rates = [.init(date: "2026-11-02", currency: "CNY", base: "USDT", rate: "0.1", id: 17)]
        let sync = Data([0, 13, 10, 0xfe, 0xff])
        cache.save(.init(state: packedState, version: "v1", syncData: sync), for: cold.session)
        await cache.flush()
        let restoredPacked = await cache.preview(cold.session, month: month)
        let exact = try encoder.encode(packedState) == encoder.encode(restoredPacked?.book.state)
        precondition(exact && restoredPacked?.book.syncData == sync)
        try await rejectMalformedFields(cache, cold.session, month)
        try encrypted.write(to: cache.file)
        let meta = ServerSession.Meta(version: "v1", count: 2000)
        let otherMonth = BookDate.shifted(month, -1)
        precondition(cache.read(warm.session, meta: meta, month: otherMonth)?.state.report.month == otherMonth)
        var other = try ServerSession(address: address, token: String(repeating: "y", count: 43))
        other.identity = warm.session.identity
        precondition(cache.read(other, meta: meta, month: month) == nil)
        other = try ServerSession(address: address + "/other", token: token)
        other.identity = warm.session.identity
        precondition(cache.read(other, meta: meta, month: month) == nil)
        let wrongServer = await cache.preview(other, month: month)
        precondition(wrongServer == nil)
        for scenario in ["revoked", "denied", "new-user"] {
            try mode(scenario)
            do {
                _ = try await ServerBook.verify(connection, username: "alice", version: "v1", count: 2000)
                fatalError("invalid identity accepted")
            } catch is ServerSession.AccessDenied {}
        }
        try mode("slow")
        let store = BookStore(cache: cache)
        let began = ContinuousClock.now
        try await store.openServer(address: address, token: token, restoring: true, allowPreview: true)
        print("2000 rows, local display state ready:", began.duration(to: .now))
        precondition(store.active && store.previewing && store.readOnly && store.book.rows.count == 2000)
        precondition(store.serverVersion == nil && store.fetchedAt == nil && store.server?.identity?.admin == false)
        do {
            try await store.saveTransaction([:])
            fatalError("writable before verification")
        } catch is BookError {}
        for _ in 0..<500 where store.previewing { try await Task.sleep(for: .milliseconds(25)) }
        precondition(!store.previewing && !store.readOnly && store.serverVersion == "v1")
        print("verified:", began.duration(to: .now))
        try await Task.sleep(for: .milliseconds(350))
        store.exitBook()
        try mode("offline")
        try await store.openServer(address: address, token: token, restoring: true, allowPreview: true)
        for _ in 0..<100 where store.syncIssue == nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(store.active && store.readOnly && store.previewing && store.syncIssue != nil)
        try mode("changed-live")
        await store.refresh()
        precondition(!store.previewing && store.readOnly && store.serverVersion == "v2" && store.syncIssue == nil)
        try mode("unchanged-live")
        let generation = store.snapshotID
        await store.refresh()
        precondition(store.snapshotID == generation && store.syncIssue == nil)
        await cache.flush()
        let changed = await cache.preview(connection, month: month)
        precondition(changed?.book.version == "v2")
        store.exitBook()
        try encrypted.write(to: cache.file)
        for scenario in ["revoked", "denied", "offline"] {
            try mode(scenario)
            do {
                _ = try await ServerBook.open(connection, month: month, cache: cache)
                fatalError("opened unauthorized cache")
            } catch { }
        }
        for scenario in ["changed", "wrong-count", "new-user", "legacy", "damaged"] {
            try mode(scenario)
            if scenario == "damaged" { try encrypted.dropLast().write(to: cache.file) }
            let result = try await ServerBook.open(connection, month: month, cache: cache)
            precondition(!result.reused && result.book.version == "v2")
        }
        var recovering = connection
        recovering.pendingDirectory = folder.appendingPathComponent("pending")
        try mode("lost")
        do {
            _ = try await recovering.saveEntry(["merchant": "recovery", "time": "01:00"])
            fatalError("unconfirmed mutation")
        } catch is ServerSession.UnconfirmedWrite {}
        let pending = try FileManager.default.contentsOfDirectory(at: recovering.pendingDirectory, includingPropertiesForKeys: nil)
        let marker = try Data(contentsOf: pending[0])
        precondition(pending.count == 1 && marker.range(of: Data("recovery".utf8)) == nil)
        var restarted = try ServerSession(address: address, token: token)
        restarted.pendingDirectory = recovering.pendingDirectory
        // An unreadable existing ID is not a new submission. Preserve the
        // damaged bytes and do not contact the server with a different ID.
        try mode("damaged-pending")
        let truncated = Data(marker.dropLast())
        try truncated.write(to: pending[0])
        do {
            _ = try await restarted.saveEntry(["merchant": "recovery", "time": "01:01"])
            fatalError("overwrote a damaged operation")
        } catch let failure as BookError {
            precondition(failure.message.contains("This operation was not sent") && !failure.message.contains(folder.path))
        }
        let preserved = try Data(contentsOf: pending[0])
        precondition(preserved == truncated)
        try marker.write(to: pending[0])
        try mode("recovered")
        _ = try await restarted.saveEntry(["merchant": "recovery", "time": "01:01"])
        let completed = try FileManager.default.contentsOfDirectory(at: recovering.pendingDirectory, includingPropertiesForKeys: nil)
        precondition(completed.isEmpty)
        cache.save(cold.book, for: cold.session)
        cache.clear()
        try await waitForCache(false)
        print("PASS: equality, isolation, fallback, permissions, calendar and removal")
    }
}
