import Foundation
import Security
import CryptoKit

/// Talks to the ledger server on the VPS (book.example.com). The
/// server CSV is authoritative. DriveCodec validates the server archive.
/// Writes go through the entries
/// API and are always confirmed against the server's rebuilt book —
/// nothing is applied locally on faith.
private enum ServerKeychain {
    static let service = "com.example.shizhang.server"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func read(_ account: String) -> String? {
        var item = query(account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        let item = query(account)
        let changes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(item as CFDictionary, changes as CFDictionary)
        if updated == errSecSuccess { return true }
        if updated == errSecItemNotFound {
            let status = SecItemAdd(item.merging(changes) { _, new in new } as CFDictionary, nil)
            return status == errSecSuccess
        }
        return false
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

struct ServerSession: Sendable {
    let id = UUID()
    let baseURL: URL
    let token: String
    struct Identity: Decodable, Sendable {
        let username, kind: String
        let admin: Bool
    }
    var identity: Identity?
    var binaryReceipts = false
    var atomicReplace = false
    var supportsEvents = false
    var receiptsVersion: String?
    var pendingDirectory = URL.applicationSupportDirectory.appendingPathComponent(ServerKeychain.service + ".pending", isDirectory: true)

    static let defaultAddress = "https://book.example.com"
    static let expectedTokenLength = 43
    private static let addressKey = "server.address"
    private static let tokenKey = "server.token"
    private static let modeKey = "server.remembered"

    /// Strip all whitespace and invisible zero-width characters from a pasted token.
    static func normalizeToken(_ raw: String) -> String {
        String(raw.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0.value != 0x200B && $0.value != 0xFEFF
        })
    }

    /// Normalize and validate token format before sending any network request.
    static func validateToken(_ raw: String) throws -> String {
        let cleaned = normalizeToken(raw)
        guard !cleaned.isEmpty else {
            throw BookError("Please enter the server token.")
        }
        guard cleaned.count == expectedTokenLength else {
            throw BookError("The token length is wrong (currently \(cleaned.count) characters, expected \(expectedTokenLength)); it may not have been pasted in full.")
        }
        return cleaned
    }

    private struct SavedConfiguration: Codable {
        let address: String
        let token: String
    }
    private static let configurationKey = "server.configuration.v2"

    private static func storedConfiguration() -> SavedConfiguration? {
        if let encoded = ServerKeychain.read(configurationKey),
           let configuration = try? JSONDecoder().decode(SavedConfiguration.self, from: Data(encoded.utf8)) {
            return configuration
        }
        let defaults = UserDefaults.standard
        guard let oldToken = ServerKeychain.read(tokenKey) ?? defaults.string(forKey: tokenKey),
              let cleaned = try? validateToken(oldToken) else { return nil }
        let oldAddress = ServerKeychain.read(addressKey) ?? defaults.string(forKey: addressKey) ?? defaultAddress
        let configuration = SavedConfiguration(address: oldAddress, token: cleaned)
        return persist(configuration) ? configuration : nil
    }

    private static func persist(_ configuration: SavedConfiguration) -> Bool {
        guard let bytes = try? JSONEncoder().encode(configuration),
              ServerKeychain.save(String(decoding: bytes, as: UTF8.self), account: configurationKey) else { return false }
        // Only clear the legacy record after a successful Keychain write.
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: addressKey)
        defaults.removeObject(forKey: tokenKey)
        ServerKeychain.delete(addressKey)
        ServerKeychain.delete(tokenKey)
        return true
    }

    static var savedAddress: String { storedConfiguration()?.address ?? defaultAddress }
    static var savedToken: String? { storedConfiguration()?.token }

    static var remembered: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: modeKey) != nil { return defaults.bool(forKey: modeKey) }
        return ServerKeychain.read(modeKey) == "1"
    }
    static var savedConnection: (address: String, token: String)? {
        guard remembered, let config = storedConfiguration() else { return nil }
        return (config.address, config.token)
    }

    @discardableResult
    static func remember(address: String, token: String) -> Bool {
        guard let token = try? validateToken(token),
              persist(SavedConfiguration(address: address, token: token)) else {
            clearMode()
            return false
        }
        UserDefaults.standard.set(true, forKey: modeKey)
        ServerKeychain.delete(modeKey)
        return true
    }

    /// Only the nonsecret auto-connect preference lives in UserDefaults.
    static func clearMode() {
        UserDefaults.standard.set(false, forKey: modeKey)
        ServerKeychain.delete(modeKey)
    }

    static func forget() {
        [configurationKey, addressKey, tokenKey].forEach(ServerKeychain.delete)
        UserDefaults.standard.removeObject(forKey: addressKey)
        UserDefaults.standard.removeObject(forKey: tokenKey)
        clearMode()
    }

    init(address: String, token: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.hasSuffix("/") ? String(text.dropLast()) : text),
              url.scheme == "https" || url.scheme == "http", url.host != nil else {
            throw BookError("The server address is incorrect; please check and retry.")
        }
        self.baseURL = url
        self.token = try Self.validateToken(token)
    }

    struct PaymentList: Codable, Equatable, Sendable {
        let version: Int
        let names: [String]
    }
    struct PaymentConflict: Error { let current: PaymentList }
    struct Meta: Decodable {
        let version: String
        let count: Int
        var identity: Identity?
        var paymentMethods: PaymentList?
        struct Capabilities: Decodable {
            var receipt_binary: Bool?
            var delta: Bool?
            var atomic_replace: Bool?
            var sse: Bool?
        }
        var capabilities: Capabilities?
        var receipts_version: String?

        func hasChanges(since version: String?, count: Int, receipts: String?) -> Bool {
            if self.version != version || self.count != count { return true }
            if let receipts, let receipts_version { return receipts != receipts_version }
            return false
        }
    }
    struct SyncBase {
        let version: String
        let count: Int
        let receipts: String
    }
    struct IndexEntry: Decodable {
        let month: String
        let csv_file: String
        let csv_line: Int
        let date: String
        let time: String
        let merchant: String
        let total: Decimal
        let occurrence: Int
        var sid: ServerEntryID?
        var receipt_count: Int?
    }
    struct Index: Decodable {
        let version: String
        let count: Int
        let entries: [String: IndexEntry]
        private enum CodingKeys: CodingKey { case version, count, entries }
        var projection: [LedgerRow]?

        // Verified rows already have stable IDs, times and receipt counts.
        // Share the sorted array and look only at the requested day instead
        // of allocating a second full index on every incoming version.
        static func projected(_ rows: [LedgerRow], version: String) -> Self {
            Index(version: version, count: rows.count, entries: [:], projection: rows)
        }

        private static func day(_ date: String, in rows: [LedgerRow]) -> ArraySlice<LedgerRow> {
            var start = 0, end = rows.count
            while start < end {
                let mid = start + (end - start) / 2
                if rows[mid].date > date { start = mid + 1 } else { end = mid }
            }
            end = rows.count
            let first = start
            while start < end {
                let mid = start + (end - start) / 2
                if rows[mid].date == date { start = mid + 1 } else { end = mid }
            }
            return rows[first..<start]
        }

        private func entry(for displayed: LedgerRow) -> IndexEntry? {
            guard let projection else { return entries[String(displayed.id)] }
            let rows = Self.day(displayed.date, in: projection)
            guard let index = rows.firstIndex(where: { $0.id == displayed.id }) else { return nil }
            let row = rows[index]
            guard let time = row.serverTime, row.sid?.wireValue != nil else { return nil }
            let total = Self.signed(row)
            var occurrence = 1
            // The original CSV order within a day is ascending transaction ID.
            for prior in rows[(index+1)...] where prior.serverTime == time && prior.merchant == row.merchant
                && Self.signed(prior) == total { occurrence += 1 }
            let month = String(row.date.prefix(7))
            return IndexEntry(month: month, csv_file: "ledger-" + month + ".csv", csv_line: 0,
                date: row.date, time: time, merchant: row.merchant, total: total, occurrence: occurrence,
                sid: row.sid, receipt_count: row.receiptCount)
        }

        func hasDuplicate(excluding id: Int, date: String, time: String, merchant: String, total: Decimal) -> Bool {
            if let projection {
                return Self.day(date, in: projection).contains {
                    $0.id != id && $0.serverTime == time && $0.merchant == merchant && Self.signed($0) == total
                }
            }
            let key = String(id)
            return entries.contains { other, value in
                other != key && value.date == date && value.time == time && value.merchant == merchant && value.total == total
            }
        }

        private static func signed(_ row: LedgerRow) -> Decimal {
            let amount = decimal(row.amount)
            return row.kind == "adjustment" ? amount : (row.kind == "income" || row.kind == "refund" ? -abs(amount) : abs(amount))
        }

        func checkedEntry(for row: LedgerRow, version displayedVersion: String?) throws -> IndexEntry {
            let signed = Self.signed(row)
            guard version == displayedVersion, let entry = entry(for: row),
                  entry.date == row.date, entry.merchant == row.merchant, entry.total == signed,
                  row.sid == nil || entry.sid == nil || row.sid == entry.sid else {
                throw BookError("The server ledger has changed. Please close the details, refresh the entries, and try again.")
            }
            return entry
        }

        // A rebuild can renumber every row. Only delete from the exact index
        // produced by this insertion, using the old key and its occurrence.
        func originalID(_ old: IndexEntry, after insertion: Mutation, previousCount: Int) throws -> Int {
            let matches = entries.filter { _, entry in
                entry.date == old.date && entry.time == old.time && entry.merchant == old.merchant &&
                entry.total == old.total && entry.occurrence == old.occurrence
            }
            guard insertion.version == nil || insertion.version == version,
                  count == previousCount + 1, insertion.count == nil || insertion.count == count,
                  matches.count == 1, let key = matches.first?.key, let id = Int(key) else {
                throw BookError("Could not confirm the original record after adding; deletion stopped. Please refresh and check the entries.")
            }
            return id
        }
    }
    struct Mutation: Decodable {
        let ok: Bool
        let status: String?
        let version: String?
        let count: Int?
        var sid: ServerEntryID?

        static func checked(_ data: Data) throws -> Mutation {
            guard let result = try? JSONDecoder().decode(Self.self, from: data) else {
                throw BookError("Cannot confirm the server write result; please refresh and check the entries first.")
            }
            if ["duplicate", "duplicated", "skipped"].contains(result.status?.lowercased() ?? "") {
                throw BookError("The server skipped this record; an identical entry may already exist. Please refresh and check.")
            }
            guard result.ok else { throw BookError("The server did not confirm the operation succeeded; please refresh and check the entries.") }
            return result
        }
    }

    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        return components?.url ?? baseURL.appendingPathComponent(path)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let transport = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private static func supportsAccounts(_ url: URL) -> Bool {
        url.host != nil && url.user == nil && url.password == nil &&
        url.query == nil && url.fragment == nil &&
        (url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1"))
    }

    static func accountRequest(address: String, action: String, body: [String: Any]? = nil,
                               token: String? = nil) async throws -> Data {
        let target = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: target), supportsAccounts(url) else {
            throw BookError("Please use an HTTPS server address.")
        }
        var req = URLRequest(url: url.appendingPathComponent("api/" + action))
        req.timeoutInterval = action == "admin/backup" ? 180 : 45
        if let body {
            req.httpMethod = "POST"
            req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Request-ID")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw BookError("The server did not respond.") }
        switch http.statusCode {
        case 200: return data
        case 401: throw BookError(token == nil ? "Please check the username, password, and account status." : "The connection has expired; please log in again.")
        case 403: throw BookError("The current connection is not allowed to perform this operation.")
        case 404: throw BookError("The server does not support this feature, or the user does not exist.")
        case 429: throw BookError("Too many requests; please try again later.")
        default:
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw BookError(message ?? "The server operation failed; please try again later.")
        }
    }

    func account(_ action: String, _ body: [String: Any]? = nil) async throws -> Data {
        try await Self.accountRequest(address: baseURL.absoluteString, action: action, body: body, token: token)
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, returnBook: Bool = false,
                         baseVersion: String? = nil, includeIdentity: Bool = false,
                         contentType: String = "application/json", requestID: String? = nil, sync: Bool = false,
                         context: Bool = false, base: SyncBase? = nil) async throws -> (Data, HTTPURLResponse) {
        if (path.hasPrefix("api/receipts/") || path.hasSuffix("/with-receipt")) && !Self.supportsAccounts(baseURL) {
            throw BookError("Receipt originals require an HTTPS connection.")
        }
        var req = URLRequest(url: endpoint(path, query: query))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpMethod = method
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        if context { req.setValue("1", forHTTPHeaderField: "X-Sync-Context") }
        if includeIdentity || context { req.setValue("1", forHTTPHeaderField: "X-Include-Identity") }
        if path == "api/ledger", !query.isEmpty || context {
            req.setValue("1", forHTTPHeaderField: "X-Include-Payment-Methods")
        }
        if let version = base?.version ?? baseVersion { req.setValue(version, forHTTPHeaderField: "X-Book-Base") }
        if let base { req.setValue(String(base.count), forHTTPHeaderField: "X-Book-Count") }
        if let receipts = base?.receipts ?? (returnBook ? receiptsVersion : nil) {
            req.setValue(receipts, forHTTPHeaderField: "X-Book-Receipts")
        }
        if returnBook { req.setValue("return=representation", forHTTPHeaderField: "Prefer") }
        if sync || returnBook {
            req.setValue("1", forHTTPHeaderField: "X-Sync")
            req.setValue("append", forHTTPHeaderField: "X-Sync-Rates")
        }
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 30
        if let body {
            req.httpBody = body
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let requestID { req.setValue(requestID, forHTTPHeaderField: "X-Request-ID") }
        let (data, response) = try await Self.transport.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw BookError("The server did not respond.") }
        return (data, http)
    }

    private func failure(_ data: Data, _ status: Int) -> BookError {
        if status == 401 { return BookError("The server token is incorrect (401); please update the token in \"Settings → Server Connection Settings\" or on the connection page.") }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = object["error"] as? String, !message.isEmpty {
            if message == "not_found" { return BookError("This entry was not found on the server; the ledger may have been updated. Please refresh and retry.") }
            return BookError("The server rejected the request (\(status)): \(message)")
        }
        return BookError("The server request failed (\(status)).")
    }

    struct AccessDenied: LocalizedError {
        var errorDescription: String? { "The login has expired or the account cannot access the ledger; please reconnect." }
    }

    private func requireAccess(_ http: HTTPURLResponse) throws {
        if http.statusCode == 401 || http.statusCode == 403 { throw AccessDenied() }
    }

    func fetchIdentity() async throws -> Identity? {
        guard Self.supportsAccounts(baseURL) else { return nil }
        // Legacy servers without /me may connect without account information.
        let (data, http) = try await request("GET", "api/me")
        try requireAccess(http)
        if http.statusCode == 404 || http.statusCode == 405 { return nil }
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        return try JSONDecoder().decode(Identity.self, from: data)
    }

    /// Old servers ignore the extra headers and return ordinary metadata.
    /// A compatible server can also return the verified change in the same read.
    func checkBook(base: SyncBase?) async throws -> (meta: Meta, archive: Archive?) {
        let (data, http) = try await request("GET", "api/ledger", query: [URLQueryItem(name: "meta", value: "1")],
                                              includeIdentity: true, sync: base != nil, context: base != nil, base: base)
        try requireAccess(http)
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        do {
            if base != nil, let meta = try Self.context(data, http) {
                return (meta, Archive(data, meta.version, response: http))
            }
            return (try JSONDecoder().decode(Meta.self, from: data), nil)
        } catch {
            // A proxy may strip just the context header or damage the
            // envelope. Retry the read once without asking for a patch.
            guard base != nil else { throw BookError("The ledger information returned by the server could not be parsed.") }
            try Task.checkCancellation()
            return try await checkBook(base: nil)
        }
    }

    private static func context(_ data: Data, _ http: HTTPURLResponse) throws -> Meta? {
        guard http.value(forHTTPHeaderField: "X-Sync-Context") == "1" else { return nil }
        struct Envelope: Decodable { let context: Meta }
        guard data.count <= 128 * 1024 * 1024,
              let meta = try? JSONDecoder().decode(Envelope.self, from: data).context,
              let identity = meta.identity, !identity.username.isEmpty,
              ["read", "full", "session"].contains(identity.kind), !meta.version.isEmpty, meta.count >= 0,
              meta.version == http.value(forHTTPHeaderField: "X-Ledger-Version"),
              String(meta.count) == http.value(forHTTPHeaderField: "X-Ledger-Count"),
              let receipts = meta.receipts_version, !receipts.isEmpty,
              receipts == http.value(forHTTPHeaderField: "X-Receipts-Version")
        else { throw BookError("The sync information returned by the server is inconsistent; please refresh again.") }
        return meta
    }

    func fetchPaymentMethods() async throws -> PaymentList? {
        let (data, http) = try await request("GET", "api/payment-methods")
        try requireAccess(http)
        if http.statusCode == 404 || http.statusCode == 405 { return nil }
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        return try JSONDecoder().decode(PaymentList.self, from: data)
    }

    func putPaymentMethods(_ names: [String], version: Int) async throws -> PaymentList {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try encoder.encode(PaymentList(version: version, names: names))
        // The compare-and-set version makes two identical requests one operation.
        let id = requestKey("payment-methods", data: body)
        let (data, http) = try await request("PUT", "api/payment-methods", body: body, requestID: id)
        try requireAccess(http)
        if http.statusCode == 409 {
            throw PaymentConflict(current: try JSONDecoder().decode(PaymentList.self, from: data))
        }
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        let confirmed = try JSONDecoder().decode(PaymentList.self, from: data)
        guard confirmed.names == names, confirmed.version >= version else {
            throw BookError("Cannot confirm whether the payment methods were saved; please refresh and check.")
        }
        return confirmed
    }

    /// The full ledger archive plus the version the server stamped on it.
    func ledger(sync: Bool = false, context: Bool = false) async throws -> Archive {
        let (data, http) = try await request("GET", "api/ledger", sync: sync, context: context)
        try requireAccess(http)
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        guard let version = http.value(forHTTPHeaderField: "X-Ledger-Version"), !version.isEmpty else {
            if context {
                try Task.checkCancellation()
                return try await ledger(sync: sync)
            }
            throw BookError("The ledger returned by the server is missing a version number.")
        }
        var archive = Archive(data, version, response: http)
        // If optional context is damaged, independently fetch identity and
        // payment settings. The archive still has to pass all its own checks.
        if context { archive.context = try? Self.context(data, http) }
        return archive
    }

    func changes(since version: String, base: SyncBase? = nil) async throws -> Archive? {
        let (data, http) = try await request("GET", "api/sync", query: [URLQueryItem(name: "since", value: version)],
                                             sync: true, base: base)
        try requireAccess(http)
        guard http.statusCode == 200, let next = http.value(forHTTPHeaderField: "X-Ledger-Version"),
              !next.isEmpty, next != version else { return nil }
        return Archive(data, next, response: http)
    }

    struct VersionEvent: Decodable, Sendable {
        let version, receipts_version: String
        let payment_version: Int
    }

    // A stream carries version hints only. Authorization and all actual data
    // still pass through the checked metadata and snapshot paths.
    func events(_ receive: @escaping @MainActor @Sendable (VersionEvent?) -> Void) async throws {
        guard Self.supportsAccounts(baseURL) else { throw URLError(.unsupportedURL) }
        var req = URLRequest(url: endpoint("api/events"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 45
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await Self.transport.bytes(for: req)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        try requireAccess(http)
        guard http.statusCode == 200, http.mimeType == "text/event-stream" else { throw URLError(.badServerResponse) }
        try await withTaskCancellationHandler {
            var line = Data(), event = "", value = Data()
            for try await byte in bytes {
                if byte == 13 { continue }
                guard byte == 10 else {
                    guard line.count < 4096 else { throw URLError(.cannotParseResponse) }
                    line.append(byte)
                    continue
                }
                let text = String(decoding: line, as: UTF8.self)
                line.removeAll(keepingCapacity: true)
                if text.isEmpty {
                    if event == "version" {
                        let change = try JSONDecoder().decode(VersionEvent.self, from: value)
                        try Task.checkCancellation()
                        await receive(change)
                    }
                    event = ""
                    value.removeAll(keepingCapacity: true)
                } else if text.hasPrefix("event:") {
                    event = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if text.hasPrefix("data:") {
                    guard value.count + text.utf8.count <= 4096 else { throw URLError(.cannotParseResponse) }
                    value.append(contentsOf: text.dropFirst(5).utf8)
                } else if text.hasPrefix(":") {
                    await receive(nil)
                }
            }
        } onCancel: { bytes.task.cancel() }
    }

    func receiptImage(sid: String, number: Int) async throws -> Data {
        guard sid.range(of: "^[a-f0-9]{16}$", options: .regularExpression) != nil, number >= 0 else {
            throw BookError("Invalid receipt ID.")
        }
        let (data, http) = try await request("GET", "api/receipts/\(sid)/\(number)")
        guard http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true else {
            throw BookError("Cannot read the receipt original; please refresh and retry.")
        }
        return data
    }

    func index() async throws -> Index {
        guard let index = try await optionalIndex() else { throw BookError("The server did not provide a ledger index.") }
        return index
    }

    // A legacy server may not have an index. Other errors (including stale
    // versions or invalid credentials) must not silently detach the original.
    func optionalIndex() async throws -> Index? {
        let (data, http) = try await request("GET", "api/index")
        try requireAccess(http)
        if http.statusCode == 404 || http.statusCode == 405 { return nil }
        guard http.statusCode == 200 else { throw failure(data, http.statusCode) }
        do { return try JSONDecoder().decode(Index.self, from: data) }
        catch { throw BookError("The ledger index returned by the server could not be parsed.") }
    }

    /// Map an editor payload onto the server entries API. The CSV the server
    /// appends carries one currency and a signed total (expenses positive,
    /// income and refunds negative). The server assigns the account by currency.
    static func entryPayload(_ item: [String: Any], time: String, book: BookState, index: Index? = nil, version: String? = nil) throws -> [String: Any] {
        guard let kind = item["kind"] as? String,
              ["expense", "income", "refund"].contains(kind) ||
              (["transfer", "adjustment"].contains(kind) && item["id"] != nil) else {
            throw BookError("The server does not support transfers and balance adjustments yet.")
        }
        guard let currency = item["currency"] as? String, book.currencies.contains(currency) else {
            throw BookError("Please choose a bookkeeping currency.")
        }
        if let accountID = item["account_id"] as? Int {
            guard let account = book.accounts.first(where: { $0.id == accountID }), account.currency == currency else {
                throw BookError("Please check the currency and account.")
            }
        }
        guard item["settlement_amount"] == nil else { throw BookError("The server does not support cross-currency settlement.") }
        let amount = decimal(item["amount"] as? String ?? "0")
        guard kind == "adjustment" ? amount != 0 : amount > 0 else { throw BookError("Please check the amount.") }
        var note = item["note"] as? String ?? ""
        var category = item["category"] as? String ?? ""
        var parentSID: Any?
        if kind == "refund" {
            // Legacy rebuilds only see the CSV fields, and check Income first.
            if category.trimmingCharacters(in: .whitespacesAndNewlines) == "Income" { category = "Refund" }
            if !note.contains("Refund") { note = note.isEmpty ? "Refund" : "Refund · " + note }
            guard note.unicodeScalars.count <= 1000 else { throw BookError("Please shorten the note to leave room for the refund marker.") }
            if let parent = item["refund_of"] {
                guard let id = parent as? Int,
                      let original = book.rows.first(where: { $0.id == id && $0.kind == "expense" }),
                      original.currency == currency else { throw BookError("Please re-select an original expense in the same currency.") }
                let indexed = try index?.checkedEntry(for: original, version: version)
                if let a = original.sid, let b = indexed?.sid, a != b {
                    throw BookError("The original expense identifier has changed; please refresh the ledger first.")
                }
                parentSID = original.sid?.wireValue ?? indexed?.sid?.wireValue
            }
        }
        var payload: [String: Any] = [
            "kind": kind,
            "date": item["date"] as? String ?? BookDate.key(),
            "time": time,
            "merchant": item["merchant"] as? String ?? "",
            "category": category,
            "items": "",
            "total": NSDecimalNumber(decimal: kind == "income" || kind == "refund" ? -amount : amount),
            "currency": currency,
            "notes": note
        ]
        if kind == "transfer" {
            guard let target = item["to_currency"] as? String, target != currency,
                  let received = item["to_amount"] as? String, decimal(received) > 0,
                  let fee = item["fee"] as? String, decimal(fee) >= 0 else { throw BookError("Please check the transfer details.") }
            payload["to_currency"] = target
            payload["to_amount"] = received
            payload["fee"] = fee
        }
        payload["refund_of"] = parentSID
        return payload
    }

    static func confirmed(_ saved: [String: Any], before: [LedgerRow], after: [LedgerRow]) -> Bool {
        guard let kind = saved["kind"] as? String, let code = saved["currency"] as? String,
              let amount = saved["amount"] as? String, let date = saved["date"] as? String else { return false }
        let value = decimal(amount)
        let method = PaymentMethod.decode(saved["note"] as? String ?? "").name
        func matches(_ row: LedgerRow) -> Bool {
            row.kind == kind && row.currency == code && row.date == date && decimal(row.amount) == value &&
                (kind != "expense" || row.payment.name == method)
        }
        let oldID = saved["id"] as? Int
        let expected = before.filter { $0.id != oldID && matches($0) }.count + 1
        return after.filter(matches).count == expected
    }

    struct UnconfirmedWrite: LocalizedError {
        var errorDescription: String? { "The server may have written it; please close the editor and refresh to check the entries. Do not resubmit." }
    }

    // Older services send a mutation receipt only. Never retry a write on a
    // missing response. A nil archive means the caller must read the ledger.
    struct Archive {
        let data: Data
        let version: String
        let reuseRates: Bool
        let binaryReceipts, atomicReplace, supportsEvents: Bool
        let receiptsVersion: String?
        let count: Int?
        var context: Meta?

        init(_ data: Data, _ version: String, response: HTTPURLResponse, reuseRates: Bool = false) {
            self.data = data
            self.version = version
            self.reuseRates = reuseRates
            count = response.value(forHTTPHeaderField: "X-Ledger-Count").flatMap(Int.init)
            binaryReceipts = response.value(forHTTPHeaderField: "X-Receipt-Binary") == "1"
            atomicReplace = response.value(forHTTPHeaderField: "X-Atomic-Replace") == "1"
            supportsEvents = response.value(forHTTPHeaderField: "X-Ledger-Events") == "1"
            receiptsVersion = response.value(forHTTPHeaderField: "X-Receipts-Version")
        }
    }
    // Derive an opaque, credential-scoped filename. No merchant, amount,
    // token, receipt or plaintext request is persisted.
    private func requestKey(_ purpose: String, data: Data, original: Data? = nil) -> String {
        var mac = HMAC<SHA256>(key: SymmetricKey(data: Data(token.utf8)))
        mac.update(data: Data("\(baseURL.absoluteString)\u{0}\(identity?.username ?? "")\u{0}\(purpose)\u{0}".utf8))
        mac.update(data: data)
        if let original { mac.update(data: Data(SHA256.hash(data: original))) }
        return mac.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct Pending: Codable {
        let id: UUID
        let time: String?
        static let lock = NSLock()
    }

    private func begin(_ method: String, payload: [String: Any], original: Data?) throws -> (Pending, URL, Bool) {
        var fields = payload
        // A manual retry can cross a minute boundary. Keep the first time
        // with the same UUID until the outcome is known, including on restart.
        let time = method == "POST" ? fields.removeValue(forKey: "time") as? String : nil
        let fingerprint = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        let name = requestKey(method, data: fingerprint, original: original)
        let url = pendingDirectory.appendingPathComponent(name)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(token.utf8)),
                                         salt: Data("shizhang.pending.v1".utf8), info: Data(name.utf8), outputByteCount: 32)
        return try Pending.lock.withLock {
            // Only a missing file permits a new ID. A protected or damaged
            // marker may belong to a write that already reached the server.
            do {
                let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
                return (try JSONDecoder().decode(Pending.self, from: AES.GCM.open(box, using: key)), url, true)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // First submission.
            } catch {
                throw BookError("This operation was not sent. Cannot read the local operation ID; please unlock the device and refresh to check the previous entries.")
            }
            let operation = Pending(id: UUID(), time: time)
            do {
                let data = try AES.GCM.seal(JSONEncoder().encode(operation), using: key).combined
                guard let data else { throw BookError("Cannot create an operation ID.") }
                try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
            } catch {
                throw BookError("This operation was not sent. Cannot save the local operation ID; please unlock the device, check available space, and retry.")
            }
            return (operation, url, false)
        }
    }

    private func confirmedRequest(_ operation: Pending, status: String, sid: ServerEntryID?) async throws -> Mutation? {
        let (data, http) = try await request("GET", "api/requests/" + operation.id.uuidString)
        if http.statusCode == 404 || http.statusCode == 405 { return nil }
        guard http.statusCode == 200, let result = try? Mutation.checked(data), result.status == status,
              result.version?.isEmpty == false, result.sid?.wireValue != nil, sid == nil || result.sid == sid else {
            throw UnconfirmedWrite()
        }
        return result
    }

    private func encodedEntry(_ payload: [String: Any], original: Data?) throws -> (Data, String) {
        if let original, binaryReceipts {
            let boundary = "shizhang-" + UUID().uuidString
            var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"entry\"\r\nContent-Type: application/json\r\n\r\n".utf8)
            body.reserveCapacity(original.count + 4096)
            body.append(try JSONSerialization.data(withJSONObject: payload))
            body.append(contentsOf: "\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"receipt\"; filename=\"original\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
            body.append(original)
            body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
            return (body, "multipart/form-data; boundary=" + boundary)
        }
        var fields = payload
        if let original { fields["receipt"] = original.base64EncodedString() }
        return (try JSONSerialization.data(withJSONObject: fields), "application/json")
    }

    struct VersionConflict: LocalizedError {
        var errorDescription: String? { "The ledger has changed; please refresh before editing." }
    }

    private func sendEntry(_ payload: [String: Any], method: String, sid: ServerEntryID? = nil,
                           baseVersion: String? = nil, original: Data? = nil, returnBook: Bool) async throws -> (Archive?, Mutation?) {
        let path = original == nil ? "api/entries" : "api/entries/with-receipt"
        let status = method == "DELETE" ? "deleted" : (method == "POST" ? "appended" : "updated")
        let (operation, file, pending) = try begin(method, payload: payload, original: original)
        var resolved = false
        defer { if resolved { try? FileManager.default.removeItem(at: file) } }
        if pending, let result = try await confirmedRequest(operation, status: status, sid: sid) {
            resolved = true
            return (nil, result)
        }
        var fields = payload
        fields["request_id"] = operation.id.uuidString
        if let time = operation.time { fields["time"] = time }
        let (body, type) = try encodedEntry(fields, original: original)
        do {
            let (data, http) = try await request(method, path, body: body, returnBook: returnBook,
                                                 baseVersion: baseVersion, contentType: type, requestID: operation.id.uuidString)
            if (400..<500).contains(http.statusCode), http.statusCode != 408 {
                resolved = !pending
                try requireAccess(http)
                if http.statusCode == 409 {
                    if let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any], info["error"] as? String == "has_refunds" {
                        throw BookError("Please handle the linked refunds first.")
                    }
                    throw VersionConflict()
                }
                throw failure(data, http.statusCode)
            }
            if returnBook, http.statusCode == 200, http.value(forHTTPHeaderField: "Preference-Applied") == "return=representation" {
                guard let version = http.value(forHTTPHeaderField: "X-Ledger-Version"), !version.isEmpty,
                      http.value(forHTTPHeaderField: "X-Entry-Status") == status,
                      sid == nil || sid == .text(http.value(forHTTPHeaderField: "X-Entry-Sid") ?? "")
                else { throw UnconfirmedWrite() }
                resolved = true
                let reuse = http.value(forHTTPHeaderField: "X-Rates-From")
                if let reuse, reuse != baseVersion { return (nil, nil) }
                return (Archive(data, version, response: http, reuseRates: reuse != nil), nil)
            }
            if http.statusCode == 200, let receipt = try? JSONDecoder().decode(Mutation.self, from: data),
               ["duplicate", "duplicated", "skipped"].contains(receipt.status?.lowercased() ?? "") {
                resolved = true
                throw BookError("The server skipped this record; an identical entry may already exist. Please refresh and check.")
            }
            let receipt = try checkedPostResponse(data, status: http.statusCode)
            if method == "DELETE" {
                guard receipt.status == status, receipt.sid == nil || sid == nil || receipt.sid == sid else {
                    throw UnconfirmedWrite()
                }
            } else if let sid {
                guard receipt.status == "updated", receipt.sid == sid, receipt.version?.isEmpty == false
                else { throw UnconfirmedWrite() }
            }
            resolved = true
            return (nil, receipt)
        } catch let error as BookError { throw error }
        catch let error as VersionConflict { throw error }
        catch let error as AccessDenied { throw error }
        catch {
            // Only query the committed outcome. Never blindly replay a write.
            if let result = try? await confirmedRequest(operation, status: status, sid: sid) {
                resolved = true
                return (nil, result)
            }
            throw UnconfirmedWrite()
        }
    }

    func saveEntry(_ payload: [String: Any], editing sid: ServerEntryID? = nil, baseVersion: String? = nil,
                   deleting: Bool = false, original: Data? = nil) async throws -> Archive? {
        try await sendEntry(payload, method: deleting ? "DELETE" : (sid == nil ? "POST" : "PUT"),
                            sid: sid, baseVersion: baseVersion, original: original, returnBook: true).0
    }

    // Send only the edited fields. Resending an unchanged amount/date is
    // prohibited for a purchase with refunds. Preserve CSV-only details.
    static func editPayload(_ payload: [String: Any], old: LedgerRow, sid: ServerEntryID,
                            version: String) throws -> [String: Any] {
        guard let stable = sid.wireValue, !version.isEmpty, old.sid == nil || old.sid == sid,
              payload["kind"] as? String == old.kind,
              let total = (payload["total"] as? NSDecimalNumber)?.decimalValue
        else { throw BookError("Please refresh before editing this entry.") }
        var changes: [String: Any] = ["sid": stable, "version": version, "kind": old.kind]
        for (field, value) in [("merchant", old.merchant), ("category", old.category),
                               ("notes", old.note), ("date", old.date), ("currency", old.currency)] {
            if let text = payload[field] as? String, text != value { changes[field] = text }
        }
        let oldTotal = decimal(old.amount)
        if old.kind == "adjustment" ? total != oldTotal : abs(total) != abs(oldTotal) {
            changes["total"] = payload["total"]
        }
        if old.kind == "transfer" {
            for key in ["to_currency", "to_amount", "fee"] { changes[key] = payload[key] }
        }
        changes["refund_of"] = payload["refund_of"]
        return changes
    }

    func postEntry(_ payload: [String: Any]) async throws -> Mutation {
        guard let result = try await sendEntry(payload, method: "POST", returnBook: false).1 else { throw UnconfirmedWrite() }
        return result
    }

    func checkedPostResponse(_ data: Data, status: Int) throws -> Mutation {
        if (400..<500).contains(status) && status != 408 { throw failure(data, status) }
        guard status == 200, let mutation = try? Mutation.checked(data) else { throw UnconfirmedWrite() }
        return mutation
    }

    func deleteEntry(id: Int, version: String) async throws -> Mutation {
        guard let result = try await sendEntry(["id": id, "version": version], method: "DELETE", returnBook: false).1 else {
            throw UnconfirmedWrite()
        }
        return result
    }
}
