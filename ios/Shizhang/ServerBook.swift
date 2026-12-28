import Foundation
import CryptoKit

/// A validated server snapshot, before local exchange rates or display settings.
struct ServerBook {
    let state: BookState
    let version: String
    var decodeTime: TimeInterval = 0
    var binaryReceipts = false
    var atomicReplace = false
    var supportsEvents = false
    var receiptsVersion: String?
    var syncData: Data?
    // Report only the path that actually passed verification. This is not
    // stored in the encrypted snapshot or inferred from request headers.
    enum Verification: String {
        case full = "Full Check", incremental = "Incremental Check"
        case reusedRates = "Reused Rates, Verified", reloaded = "Redownloaded & Verified"
    }
    var verification: Verification = .full

    var syncBase: ServerSession.SyncBase? {
        guard syncData != nil, let receiptsVersion else { return nil }
        return .init(version: version, count: state.rows.count, receipts: receiptsVersion)
    }

    static func download(_ session: ServerSession, month: String, archive: ServerSession.Archive? = nil,
                         previous: ServerBook? = nil, incremental: Bool = false) async throws -> Self {
        func decode(_ reply: ServerSession.Archive, base: ServerBook?) throws -> Self {
            let started = Date()
            let decoded = try DriveCodec.serverSnapshot(data: reply.data, version: reply.version, month: month,
                previous: base?.state, syncData: base?.syncData, restoredRates: reply.reuseRates ? base?.state.rates : nil,
                receiptsVersion: reply.receiptsVersion)
            guard reply.count == nil || reply.count == decoded.state.rows.count else {
                throw BookError("The ledger entry count does not match; please refresh.")
            }
            return Self(state: decoded.state, version: reply.version, decodeTime: Date().timeIntervalSince(started),
                        binaryReceipts: reply.binaryReceipts, atomicReplace: reply.atomicReplace, supportsEvents: reply.supportsEvents,
                        receiptsVersion: reply.receiptsVersion, syncData: decoded.syncData,
                        verification: decoded.incremental ? .incremental : (reply.reuseRates ? .reusedRates : .full))
        }
        // On any gap or damaged reply retry only the read, never the mutation.
        if let archive, let fresh = try? decode(archive, base: previous) { return fresh }
        if archive == nil, incremental, let previous, previous.syncData != nil {
            do {
                if let changes = try await session.changes(since: previous.version, base: previous.syncBase) {
                    try Task.checkCancellation()
                    return try decode(changes, base: previous)
                }
            } catch let denied as ServerSession.AccessDenied { throw denied }
            catch { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let reply = try await session.ledger(sync: true)
        try Task.checkCancellation()
        if var fresh = try? decode(reply, base: nil) {
            if archive != nil || incremental { fresh.verification = .reloaded }
            return fresh
        }
        let full = try await session.ledger()
        try Task.checkCancellation()
        let started = Date()
        let state = try DriveCodec(data: full.data).state(month: month)
        guard full.count == nil || full.count == state.rows.count else {
            throw BookError("The ledger entry count does not match; please refresh.")
        }
        return Self(state: state, version: full.version, decodeTime: Date().timeIntervalSince(started),
                    binaryReceipts: full.binaryReceipts, atomicReplace: full.atomicReplace, supportsEvents: full.supportsEvents,
                    receiptsVersion: full.receiptsVersion, verification: .reloaded)
    }

    static func verify(_ connection: ServerSession, username: String, version: String, count: Int,
                       base: ServerSession.SyncBase? = nil) async throws
        -> (session: ServerSession, unchanged: Bool, paymentMethods: ServerSession.PaymentList?,
            incremental: Bool, archive: ServerSession.Archive?) {
        let (meta, archive) = try await connection.checkBook(base: base)
        var session = connection
        if let identity = meta.identity { session.identity = identity }
        else { session.identity = try await connection.fetchIdentity() }
        guard session.identity?.username == username else { throw ServerSession.AccessDenied() }
        session.binaryReceipts = meta.capabilities?.receipt_binary == true
        session.atomicReplace = meta.capabilities?.atomic_replace == true
        session.supportsEvents = meta.capabilities?.sse == true
        session.receiptsVersion = meta.receipts_version
        let unchanged = archive == nil && !meta.hasChanges(since: version, count: count, receipts: base?.receipts)
        return (session, unchanged, meta.paymentMethods,
                meta.capabilities?.delta == true && meta.version != version, archive)
    }

    struct Payments {
        var value: ServerSession.PaymentList?
        var failed = false
    }

    private static func fetchPayments(_ session: ServerSession, enabled: Bool) async throws -> Payments {
        guard enabled else { return Payments() }
        do { return Payments(value: try await session.fetchPaymentMethods()) }
        catch let denied as ServerSession.AccessDenied { throw denied }
        catch { return Payments(failed: true) }
    }

    static func open(_ connection: ServerSession, month: String, cache: ServerBookCache?, includePayments: Bool = false) async throws
        -> (session: ServerSession, book: Self, reused: Bool, payments: Payments) {
        var session = connection
        if let cache, cache.exists {
            // A verified local anchor lets the server send any missing rows
            // along with identity and payment preferences on the first request.
            async let local = cache.preview(connection, month: month)
            let base = includePayments ? await local?.book.syncBase : nil
            let (meta, archive) = try await connection.checkBook(base: base)
            if let identity = meta.identity { session.identity = identity }
            else { session.identity = try await connection.fetchIdentity() }
            session.binaryReceipts = meta.capabilities?.receipt_binary == true
            session.atomicReplace = meta.capabilities?.atomic_replace == true
            session.supportsEvents = meta.capabilities?.sse == true
            session.receiptsVersion = meta.receipts_version
            try Task.checkCancellation()
            let remote = Payments(value: meta.paymentMethods)
            var previous: ServerBook?
            if let preview = await local {
                if preview.username == session.identity?.username {
                    if archive == nil, !meta.hasChanges(since: preview.book.version,
                        count: preview.book.state.rows.count, receipts: preview.book.receiptsVersion) {
                        return (session, preview.book, true, remote)
                    }
                    if archive != nil || (meta.capabilities?.delta == true && preview.book.version != meta.version) {
                        previous = preview.book
                    }
                }
            } else if let legacy = cache.readLegacy(session, meta: meta, month: month) {
                return (session, legacy, true, remote)
            }
            let snapshot = try await download(session, month: month, archive: archive, previous: previous, incremental: previous != nil)
            session.receiptsVersion = snapshot.receiptsVersion ?? meta.receipts_version
            return (session, snapshot, false, remote)
        }
        let first = includePayments ? try await connection.ledger(sync: true, context: true) : nil
        let context = first?.context
        // On older servers start the missing requests concurrently with
        // decoding. Never download the successful initial archive twice.
        async let identity = context == nil ? try await connection.fetchIdentity() : context?.identity
        async let payments = fetchPayments(connection, enabled: includePayments && context?.paymentMethods == nil)
        let book = try await download(session, month: month, archive: first)
        session.identity = try await identity
        session.binaryReceipts = book.binaryReceipts
        session.atomicReplace = book.atomicReplace
        session.supportsEvents = book.supportsEvents
        session.receiptsVersion = book.receiptsVersion
        let lists = try await payments
        return (session, book, false, context?.paymentMethods.map { Payments(value: $0) } ?? lists)
    }
}

/// One encrypted file per remembered connection. Only the server and Keychain
/// token are needed to decrypt it. Permissions always come from a live request.
struct ServerBookCache: Sendable {
    static let shared = ServerBookCache(file: URL.cachesDirectory.appendingPathComponent("server-book.bin"))
    private static let writes = DispatchQueue(label: "shizhang.server-book", qos: .utility)
    let file: URL
    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    private func key(_ session: ServerSession) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(session.token.utf8)),
                              salt: Data("shizhang.server-book.v1".utf8),
                              info: Data(session.baseURL.absoluteString.utf8), outputByteCount: 32)
    }

    private static let schema = Data("shizhang.snapshot.v3".utf8)
    private struct Snapshot: Codable {
        let username, version: String
        let savedAt: Date
        var state: BookState
        var receiptsVersion: String?
    }

    // Only the frequently repeated rows and rates use packed fields. Keep
    // the rest of BookState Codable. Bytes FE/FF never occur in valid UTF-8,
    // so empty, absent and arbitrary multiline text remain distinct.
    // This layout is private to authenticated v3 snapshots. Bump the schema
    // and extend the round-trip test when adding fields to LedgerRow/BookRate.
    private struct Packed {
        var bytes: [UInt8] = []
        var offset = 0
        static let invalid = BookError("The snapshot is corrupted; please sync again.")

        mutating func write(_ value: String?) {
            if let value { bytes.append(contentsOf: value.utf8); bytes.append(0xff) }
            else { bytes.append(0xfe) }
        }
        mutating func write(_ value: Int?) { write(value.map(String.init)) }
        mutating func write(_ value: Bool?) { write(value.map { $0 ? "1" : "0" }) }

        mutating func field() throws -> String? {
            guard offset < bytes.count else { throw Self.invalid }
            if bytes[offset] == 0xfe { offset += 1; return nil }
            let start = offset
            // Dates, currency codes and decimal strings dominate large snapshots.
            // Detect ASCII while locating the terminator. Only those bytes are
            // known-valid UTF-8. Reject malformed sequences in all other fields.
            var combined: UInt8 = 0
            while offset < bytes.count, bytes[offset] != 0xff {
                combined |= bytes[offset]
                offset += 1
            }
            guard offset < bytes.count else { throw Self.invalid }
            let value: String?
            if combined < 0x80 {
                value = String(decoding: bytes[start..<offset], as: UTF8.self)
            } else if #available(iOS 18, macOS 15, *) {
                value = String(validating: bytes[start..<offset], as: UTF8.self)
            } else {
                value = String(bytes: bytes[start..<offset], encoding: .utf8)
            }
            guard let text = value else { throw Self.invalid }
            offset += 1
            return text
        }
        mutating func text() throws -> String {
            guard let value = try field() else { throw Self.invalid }
            return value
        }
        mutating func number() throws -> Int? {
            // Decode common nonnegative IDs without a temporary string.
            // Let Int handle signs, boundary values and overflow as before.
            var end = offset
            var n = 0
            while end < bytes.count, (48...57).contains(bytes[end]), n <= (Int.max - 9) / 10 {
                n = 10 * n + Int(bytes[end] - 48)
                end += 1
            }
            if end > offset, end < bytes.count, bytes[end] == 0xff {
                offset = end + 1
                return n
            }
            guard let value = try field() else { return nil }
            guard let integer = Int(value) else { throw Self.invalid }
            return integer
        }
        mutating func required() throws -> Int {
            guard let value = try number() else { throw Self.invalid }
            return value
        }
        mutating func flag() throws -> Bool? {
            guard offset < bytes.count else { throw Self.invalid }
            let bit = bytes[offset]
            if bit == 0xfe { offset += 1; return nil }
            guard (bit == 48 || bit == 49), offset + 1 < bytes.count, bytes[offset + 1] == 0xff else {
                throw Self.invalid
            }
            offset += 2
            return bit == 49
        }
        mutating func entryID() throws -> ServerEntryID? {
            guard offset < bytes.count else { throw Self.invalid }
            let tag = bytes[offset]
            offset += 1
            switch tag {
            case 0xfe: return nil
            case UInt8(ascii: "s"): return .text(try text())
            case UInt8(ascii: "i"): return .number(try required())
            default: throw Self.invalid
            }
        }

        mutating func pack(_ snapshot: Snapshot, sync: Data?) throws -> Data {
            var header = snapshot
            header.state.rows = []
            header.state.rates = nil
            bytes.reserveCapacity(snapshot.state.rows.count * 200 + (snapshot.state.rates?.count ?? 0) * 40)
            bytes.append(contentsOf: try JSONEncoder().encode(header))
            bytes.append(0xff)
            write(snapshot.state.rates?.count)
            for rate in snapshot.state.rates ?? [] {
                write(rate.date); write(rate.currency); write(rate.base); write(rate.rate); write(rate.id)
            }
            write(snapshot.state.rows.count)
            for row in snapshot.state.rows {
                write(row.id); write(row.kind); write(row.date); write(row.account_name); write(row.merchant)
                write(row.amount); write(row.currency); write(row.category); write(row.note)
                write(row.settlement_amount); write(row.fee); write(row.account_currency); write(row.account_id)
                write(row.to_account_id); write(row.refund_of)
                switch row.sid {
                case .text(let value): write("s" + value)
                case .number(let value): write("i" + String(value))
                case nil: write(nil as String?)
                }
                write(row.serverTime); write(row.receiptCount)
                write(row.to_amount); write(row.report_amount); write(row.base_amount); write(row.to_account_name)
                write(row.to_currency); write(row.base_fee); write(row.estimated); write(row.fee_estimated)
                write(row.rate_date); write(row.fee_rate_date); write(row.rate_id); write(row.fee_rate_id)
                write(row.manualAmounts?.count)
                if let amounts = row.manualAmounts { for (currency, amount) in amounts { write(currency); write(amount) } }
                write(row.workbook?.date)
                if let link = row.workbook {
                    write(link.amount); write(link.currency); write(link.quote); write(link.estimated)
                }
                write(row.sources?.count)
                for source in row.sources ?? [] { write(source.source) }
            }
            write(sync?.count)
            var data = Data(bytes)
            if let sync { data.append(sync) }
            return data
        }

        mutating func unpack() throws -> (Snapshot, Data?) {
            guard let end = bytes.firstIndex(of: 0xff) else { throw Self.invalid }
            var saved = try JSONDecoder().decode(Snapshot.self, from: Data(bytes[..<end]))
            offset = end + 1
            if let count = try number() {
                guard (0...(bytes.count - offset) / 5).contains(count) else { throw Self.invalid }
                var rates: [BookRate] = []
                rates.reserveCapacity(count)
                for _ in 0..<count {
                    rates.append(try BookRate(date: text(), currency: text(), base: text(), rate: text(), id: number()))
                }
                saved.state.rates = rates
            }
            let count = try required()
            guard (0...(bytes.count - offset) / 30).contains(count) else { throw Self.invalid }
            var rows: [LedgerRow] = []
            rows.reserveCapacity(count)
            for _ in 0..<count {
                var row = try LedgerRow(id: required(), kind: text(), date: text(), account_name: text(), merchant: text(),
                                        amount: text(), currency: text(), category: text(), note: text(),
                                        settlement_amount: text(), fee: text(), account_currency: text(), account_id: required(),
                                        to_account_id: number(), refund_of: number())
                row.sid = try entryID()
                row.serverTime = try field(); row.receiptCount = try number()
                row.to_amount = try field(); row.report_amount = try field(); row.base_amount = try field()
                row.to_account_name = try field(); row.to_currency = try field(); row.base_fee = try field()
                row.estimated = try flag(); row.fee_estimated = try flag()
                row.rate_date = try field(); row.fee_rate_date = try field()
                row.rate_id = try number(); row.fee_rate_id = try number()
                if let count = try number() {
                    guard (0...(bytes.count - offset) / 2).contains(count) else { throw Self.invalid }
                    var amounts: [String:String] = [:]
                    for _ in 0..<count {
                        let currency = try text()
                        amounts[currency] = try text()
                    }
                    row.manualAmounts = amounts
                }
                if let date = try field() {
                    let amount = try text(), currency = try text(), quote = try text()
                    guard let estimated = try flag() else { throw Self.invalid }
                    row.workbook = .init(date: date, amount: amount, currency: currency, quote: quote, estimated: estimated)
                }
                if let count = try number() {
                    guard (0...(bytes.count - offset)).contains(count) else { throw Self.invalid }
                    row.sources = try (0..<count).map { _ in LedgerRow.Source(source: try field()) }
                }
                rows.append(row)
            }
            saved.state.rows = rows
            let length = try number()
            guard (length ?? 0) == bytes.count - offset else { throw Self.invalid }
            return (saved, length == nil ? nil : Data(bytes[offset...]))
        }
    }

    struct Preview {
        let username: String
        let savedAt: Date
        let book: ServerBook
    }

    // This runs off the main actor. No credentials, permissions or display
    // overrides are copied into the encrypted snapshot.
    func preview(_ session: ServerSession, month: String) async -> Preview? {
        load(session, month: month)
    }

    private func load(_ session: ServerSession, month: String) -> Preview? {
        do {
            let started = Date()
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
            let key = key(session)
            var saved: Snapshot
            var syncData: Data?
            if let data = try? AES.GCM.open(box, using: key, authenticating: Self.schema) {
                var packed = Packed(bytes: Array(data))
                (saved, syncData) = try packed.unpack()
            } else {
                let data = try AES.GCM.open(box, using: key, authenticating: Data("shizhang.snapshot.v2".utf8))
                saved = try JSONDecoder().decode(Snapshot.self, from: data)
            }
            guard !saved.username.isEmpty, !saved.version.isEmpty else { return nil }
            if saved.state.today != BookDate.key() || saved.state.report.month != month {
                saved.state.selectMonth(month)
            }
            return Preview(username: saved.username, savedAt: saved.savedAt,
                           book: ServerBook(state: saved.state, version: saved.version,
                                            decodeTime: Date().timeIntervalSince(started),
                                            receiptsVersion: saved.receiptsVersion, syncData: syncData))
        } catch { return nil }
    }

    func read(_ session: ServerSession, meta: ServerSession.Meta, month: String) -> ServerBook? {
        guard let user = session.identity?.username, !user.isEmpty, !meta.version.isEmpty else { return nil }
        if let preview = load(session, month: month) {
            guard user == preview.username, !meta.hasChanges(since: preview.book.version,
                count: preview.book.state.rows.count, receipts: preview.book.receiptsVersion) else { return nil }
            return preview.book
        }
        return readLegacy(session, meta: meta, month: month)
    }

    fileprivate func readLegacy(_ session: ServerSession, meta: ServerSession.Meta, month: String) -> ServerBook? {
        guard let user = session.identity?.username, !user.isEmpty, !meta.version.isEmpty else { return nil }
        // Upgrade a 2.3.5 snapshot only after authenticating online.
        do {
            let started = Date()
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
            let context = try JSONEncoder().encode([user, meta.version])
            let data = try AES.GCM.open(box, using: key(session), authenticating: context)
            var state = try JSONDecoder().decode(BookState.self, from: data)
            guard state.rows.count == meta.count else { return nil }
            if state.today != BookDate.key() || state.report.month != month { state.selectMonth(month) }
            return ServerBook(state: state, version: meta.version, decodeTime: Date().timeIntervalSince(started))
        } catch { return nil }
    }

    // Enqueue only after BookStore accepts the result. A late poll must never
    // replace a newer write or recreate the cache after the user forgets a book.
    func save(_ book: ServerBook, for session: ServerSession) {
        guard let user = session.identity?.username, !user.isEmpty else { clear(); return }
        Self.writes.async {
            do {
                var packed = Packed()
                let data = try packed.pack(Snapshot(username: user, version: book.version, savedAt: Date(), state: book.state,
                                                     receiptsVersion: book.receiptsVersion),
                                           sync: book.syncData)
                let box = try AES.GCM.seal(data, using: key(session), authenticating: Self.schema)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try box.combined?.write(to: file, options: [.atomic, .completeFileProtection])
            } catch { /* Caching is optional, including when storage is full. */ }
        }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            Self.writes.async { continuation.resume() }
        }
    }

    func clear() {
        Self.writes.async { try? FileManager.default.removeItem(at: file) }
    }
}
