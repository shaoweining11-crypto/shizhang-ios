import SwiftUI

enum BookTab: String, CaseIterable {
    case wallet = "Home", stats = "Statistics", ledger = "Transactions"
    var icon: String {
        switch self {
        case .wallet: "house"
        case .stats: "chart.bar"
        case .ledger: "list.bullet.rectangle"
        }
    }
}

struct LedgerScope: Hashable {
    let generation: UUID
    let ids: Set<Int>
    let title: String
}

enum BookRoute: Hashable {
    case books, settings, paymentMethods
    case ledger(LedgerScope?)
}

enum BookSheet: Identifiable {
    case entry, account, edit(LedgerRow), detail(LedgerRow), currency, rates, shortcuts, ai, source
    var id: String {
        switch self {
        case .entry: "entry"
        case .account: "account"
        case .edit(let row): "edit-\(row.id)"
        case .detail(let row): "row-\(row.id)"
        case .currency: "currency"
        case .rates: "rates"
        case .shortcuts: "shortcuts"
        case .ai: "ai"
        case .source: "source"
        }
    }
}

@MainActor final class BookStore: ObservableObject {
    static let shared = BookStore()
    // Revisions and numeric row IDs may be reused across different books.
    private(set) var snapshotID = UUID()
    @Published private(set) var book = BookState.empty() {
        didSet { snapshotID = UUID() }
    }
    @Published private(set) var customCategories: [String: [String: String]] = [:]
    @Published private(set) var paymentMethods: [String] = []
    @Published private var paymentVersion: Int?
    @Published private(set) var paymentIssue: String?
    var paymentStatus: String {
        if let paymentIssue { return paymentIssue }
        if previewing { return "Showing the local cache; will sync when online." }
        if paymentVersion != nil { return "Frequently used methods and their order sync to other devices on the same account." }
        return isDemo ? "The demo list is valid only for this session." : "The server does not support sync; frequently used methods are stored only on this device."
    }
    @Published var hidden = false
    @Published var tab = BookTab.wallet
    @Published var sheet: BookSheet? {
        didSet { if sheet == nil { resumeCheck() } }
    }
    @Published var walletPath: [BookRoute] = []
    @Published var statsPath: [BookRoute] = []
    @Published private(set) var filterGeneration = UUID()
    @Published var notice: String?
    @Published private(set) var budgets: [String: [String: String]] = [:]
    @Published var budgetNotice: String?
    @Published var receipt: ReceiptDraft?
    var receiptAccountID: Int?
    @Published private(set) var busy = false {
        didSet { if !busy { resumeCheck() } }
    }
    @Published private(set) var active = false
    @Published private(set) var isDemo = false

    @Published private(set) var syncIssue: String?
    // The timestamp is visible only in Settings. A no-change poll must not
    // rebuild the ledger, chart or glass dock during a gesture.
    private(set) var fetchedAt: Date? {
        willSet { if tab == .wallet && walletPath.last == .settings { objectWillChange.send() } }
    }
    @Published private(set) var isServer = false
    @Published private(set) var serverVersion: String?
    @Published private(set) var serverHost: String?
    @Published private(set) var autoConnecting = false
    @Published private(set) var startupError: String?
    @Published private(set) var server: ServerSession?
    @Published private var foreground = true
    private var checking = false {
        didSet { if !checking { resumeCheck() } }
    }
    private var pendingVersion: ServerSession.VersionEvent?
    private var conflictSession: UUID?
    private var deniedSession: UUID?
    private var lastFrame: Date?
    private var monitorID: UUID?

    struct MonitorKey: Equatable {
        let id: UUID
        let events: Bool
    }
    var monitorKey: MonitorKey? {
        guard let server, foreground else { return nil }
        return MonitorKey(id: server.id, events: server.supportsEvents)
    }
    private var autoConnectAttempted = false
    private var suppressAutoConnect = false
    var month: String { book.report.month }
    @Published private(set) var previewDate: Date?
    private var previewVersion: String?
    var previewing: Bool { previewDate != nil }
    var readOnly: Bool { previewing || server?.identity?.kind == "read" }
    private var indexTask: Task<ServerSession.Index?, Error>?
    private var indexGeneration = UUID()
    private let cache: ServerBookCache

    private func localIndex(_ session: ServerSession, version: String) -> ServerSession.Index? {
        guard let original = serverSnapshot, original.version == version, original.syncData != nil,
              original.receiptsVersion == session.receiptsVersion else { return nil }
        return .projected(original.state.rows, version: version)
    }

    private func prepareIndex() {
        indexTask?.cancel()
        indexTask = nil
        indexGeneration = UUID()
        guard !readOnly, let session = server, let version = serverVersion,
              localIndex(session, version: version) == nil else { return }
        indexTask = Task(priority: .utility) { try await session.optionalIndex() }
    }

    // Share both the in-flight request and its successful result, including
    // on read-only accounts. Do not cache errors or an unrelated revision.
    private func sharedIndex(_ session: ServerSession) async throws -> ServerSession.Index? {
        guard let version = serverVersion, server?.id == session.id else { throw BookError("Please refresh the ledger first.") }
        if let local = localIndex(session, version: version) { return local }
        if indexTask == nil {
            indexGeneration = UUID()
            indexTask = Task { try await session.optionalIndex() }
        }
        let generation = indexGeneration
        do {
            let value = try await indexTask?.value
            guard server?.id == session.id, serverVersion == version, indexGeneration == generation,
                  value == nil || value?.version == version else { throw ServerSession.VersionConflict() }
            return value
        } catch {
            if indexGeneration == generation {
                indexTask = nil
                if error is ServerSession.AccessDenied, !busy { invalidateConnection() }
            }
            throw error
        }
    }

    private func currentIndex(_ session: ServerSession) async throws -> ServerSession.Index {
        guard let index = try await sharedIndex(session) else { throw BookError("The server did not provide a ledger index.") }
        return index
    }

    func receiptEntry(_ row: LedgerRow) async throws -> ServerSession.IndexEntry? {
        guard let session = server, let version = serverVersion else { return nil }
        let idx = try await currentIndex(session)
        guard server?.id == session.id, serverVersion == version else { return nil }
        return try idx.checkedEntry(for: row, version: version)
    }

    // Server data only, never merged with local rates or display preferences.
    private var serverSnapshot: ServerBook?
    private(set) var openTiming = ""
    private(set) var writeTiming = ""
    // Render diagnostics only while Settings is visible. An unchanged
    // check must not trigger another published update on every tab.
    private var lastRefresh: (mode: String, seconds: TimeInterval)?
    var refreshTiming: String? {
        guard let lastRefresh else { return nil }
        let time = lastRefresh.seconds < 1
            ? String(format: "%.1f ms", lastRefresh.seconds * 1000)
            : String(format: "%.2f s", lastRefresh.seconds)
        return lastRefresh.mode + " · " + time
    }
    private static func elapsed(_ start: Date) -> String { String(format: "%.2f s", Date().timeIntervalSince(start)) }

    init(cache: ServerBookCache = .shared) {
        self.cache = cache
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        #if targetEnvironment(simulator)
        if args.contains("-test-account-ui") { suppressAutoConnect = true }
        #endif
        if args.contains("-demo") {
            startDemo()
            if args.contains("-usd") { try? book.changeBase("USD") }
            if args.contains("-currency") { sheet = .currency }
            if args.contains("-rates") { sheet = .rates }
            if args.contains("-stats") { tab = .stats }
            if args.contains("-history") { walletPath = [.ledger(nil)] }
            if args.contains("-settings") { walletPath = [.settings] }
            if args.contains("-books") { tab = .stats; statsPath = [.books] }
            if args.contains("-entry") { sheet = .entry }
            if args.contains("-detail"), let row = book.rows.first { sheet = .detail(row) }
        }
        #endif
    }

    // Invalidate ID-based scopes in both stacks when the underlying book changes.
    private func clearFilter() { filterGeneration = UUID() }

    private func resetNavigation() {
        walletPath = []
        statsPath = []
        tab = .wallet
    }

    func openLedger(_ ids: [Int]?, title: String) {
        let scope = ids.map { LedgerScope(generation: filterGeneration, ids: Set($0), title: title) }
        switch tab {
        case .wallet, .ledger: walletPath.append(.ledger(scope)); tab = .wallet
        case .stats: statsPath.append(.ledger(scope))
        }
    }

    func newEntry() {
        guard !busy else { return }
        guard !previewing else { notice = "Showing a snapshot; you can record entries after the online check completes."; return }
        guard !readOnly else { notice = "This is a read-only connection."; return }
        sheet = !isServer && book.accounts.isEmpty ? .account : .entry
    }
    func newAccount() { sheet = .account }
    func showDetail(_ row: LedgerRow) {
        guard !busy else { return }
        sheet = .detail(row)
    }

    func startDemo(replacing: Bool = false) {
        guard (!active || replacing), !busy else { return }
        do {
            budgets = [:]
            budgetNotice = nil
            book = try .sample()
            server = nil
            previewDate = nil
            previewVersion = nil
            prepareIndex()
            serverSnapshot = nil
            serverVersion = nil
            serverHost = nil
            customCategories = [:]
            paymentMethods = []
            paymentVersion = nil
            paymentIssue = nil
            isServer = false
            isDemo = true
            syncIssue = nil
            startupError = nil
            suppressAutoConnect = true
            clearFilter()
            if replacing {
                sheet = nil
                resetNavigation()
            }
            active = true
        } catch { notice = error.localizedDescription }
    }

    // During editing, coalesce just the latest notification. Drain it when
    // the editor closes or an in-flight write/version check finishes.
    private func resumeCheck() {
        guard !busy else { return }
        if let deniedSession, server?.id == deniedSession {
            self.deniedSession = nil
            invalidateConnection()
            return
        }
        guard !checking, sheet == nil, foreground, !previewing, active else { return }
        // A rejected write invalidates numeric IDs. Fetch a fresh archive
        // after the editor closes, even if there is no stream or new event.
        if let conflictSession, server?.id == conflictSession {
            Task {
                guard self.conflictSession == conflictSession, server?.id == conflictSession else { return }
                await checkServer()
            }
            return
        }
        guard let change = pendingVersion else { return }
        pendingVersion = nil
        guard change.version != serverVersion || change.payment_version != (paymentVersion ?? 0) ||
              change.receipts_version != server?.receiptsVersion else { return }
        let sessionID = server?.id
        Task {
            guard server?.id == sessionID else { return }
            if checking || busy || sheet != nil {
                if pendingVersion == nil { pendingVersion = change }
                return
            }
            await checkServer()
        }
    }

    /// One foreground listener per active account. Keep the original 5s
    /// fallback on legacy servers and while the stream is offline.
    func monitorServer() async {
        guard let key = monitorKey, let session = server else { return }
        let generation = UUID()
        monitorID = generation
        lastFrame = nil
        pendingVersion = nil
        defer {
            if monitorID == generation { monitorID = nil; lastFrame = nil; pendingVersion = nil }
        }
        await withTaskGroup(of: Void.self) { group in
            if key.events {
                group.addTask { await self.listen(session, generation: generation) }
            }
            while !Task.isCancelled, monitorKey == key, monitorID == generation {
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                guard monitorKey == key, monitorID == generation else { break }
                if let lastFrame, Date().timeIntervalSince(lastFrame) < 35,
                   let fetchedAt, Date().timeIntervalSince(fetchedAt) < 120, syncIssue == nil { continue }
                await checkServer()
            }
            group.cancelAll()
        }
    }

    private func listen(_ session: ServerSession, generation: UUID) async {
        var retry = 1
        while !Task.isCancelled, foreground, server?.id == session.id, monitorID == generation {
            do {
                try await session.events { [weak self] change in
                    guard let self, self.foreground, self.server?.id == session.id, self.monitorID == generation else { return }
                    self.lastFrame = Date()
                    if let change {
                        self.pendingVersion = change
                        self.resumeCheck()
                    }
                }
            } catch is ServerSession.AccessDenied {
                guard server?.id == session.id, monitorID == generation else { return }
                deniedSession = session.id
                resumeCheck()
                return
            } catch { /* Poll until the next authenticated stream opens. */ }
            guard !Task.isCancelled, monitorID == generation, server?.id == session.id else { return }
            if lastFrame != nil { retry = 1 }
            lastFrame = nil
            do { try await Task.sleep(for: .seconds(retry)) } catch { return }
            retry = min(60, retry * 2)
        }
    }

    func sceneChanged(_ phase: ScenePhase) {
        foreground = phase == .active
        #if os(iOS)
        if phase == .background {
            // Let the last accepted snapshot finish its atomic write if the
            // user leaves immediately after saving. Never cache a draft.
            let task = UIApplication.shared.beginBackgroundTask(withName: "Save Ledger Snapshot")
            Task {
                await cache.flush()
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            }
        }
        #endif
        if foreground { updateCalendarDay() }
        if foreground && active && isServer { Task { await checkServer() } }
    }

    func updateCalendarDay() {
        guard active, book.today != BookDate.key() else { return }
        let selected = month == book.homeMonth ? BookDate.currentMonth : month
        book.selectMonth(selected)
    }

    var shouldAutoConnect: Bool {
        !active && !autoConnectAttempted && !suppressAutoConnect && ServerSession.remembered
    }

    func attemptAutoConnect() async {
        guard !active, !busy, !autoConnectAttempted, !suppressAutoConnect else { return }
        autoConnectAttempted = true
        autoConnecting = true
        startupError = nil
        defer { autoConnecting = false }
        guard let saved = ServerSession.savedConnection else { return }
        do {
            try await openServer(address: saved.address, token: saved.token, restoring: true, allowPreview: true)
        } catch {
            startupError = error.localizedDescription
        }
    }

    func openServer(address: String, token: String, replacing: Bool = false, restoring: Bool = false, allowPreview: Bool = false) async throws {
        guard !busy, (!active || replacing) else { return }
        busy = true
        defer { busy = false }
        let start = Date()
        var connection = try ServerSession(address: address, token: token)
        if cache.file != ServerBookCache.shared.file {
            connection.pendingDirectory = cache.file.deletingLastPathComponent().appendingPathComponent("pending", isDirectory: true)
        }
        let session: ServerSession
        let snapshot: ServerBook
        let reused: Bool
        let payments: ServerBook.Payments
        let preview = restoring && allowPreview ? await cache.preview(connection, month: BookDate.currentMonth) : nil
        if let preview {
            var local = connection
            local.identity = .init(username: preview.username, kind: "read", admin: false)
            (session, snapshot, reused, payments) = (local, preview.book, true, .init())
        } else {
            (session, snapshot, reused, payments) = try await ServerBook.open(connection, month: BookDate.currentMonth,
                cache: restoring && !allowPreview ? cache : nil, includePayments: true)
        }
        let prepare = Date()
        let preferences = DisplayPreferences.load(session)
        let state = try await preferences.applying(to: snapshot.state)
        try Task.checkCancellation()
        receipt = nil
        receiptAccountID = nil
        pendingVersion = nil
        conflictSession = nil
        deniedSession = nil
        server = session
        if preview != nil { prepareIndex() }
        serverSnapshot = snapshot
        let localTime = snapshot.decodeTime + Date().timeIntervalSince(prepare)
        openTiming = (reused ? "Cache" : snapshot.verification.rawValue) + String(format: " · Network %.2f s, processing %.2f s",
            max(0, prepare.timeIntervalSince(start) - snapshot.decodeTime), localTime)
        writeTiming = ""
        lastRefresh = nil
        previewDate = preview?.savedAt
        previewVersion = preview?.book.version
        serverVersion = preview == nil ? snapshot.version : nil
        if preview != nil { openTiming = "Snapshot shown " + Self.elapsed(start) }
        serverHost = session.baseURL.host
        budgets = preferences.budgets ?? [:]
        budgetNotice = nil
        customCategories = preferences.customCategories ?? [:]
        paymentMethods = preferences.syncedPaymentMethods?.names ?? preferences.paymentMethods ?? []
        paymentVersion = preferences.syncedPaymentMethods?.version
        paymentIssue = nil
        isServer = true
        isDemo = false
        book = state
        syncIssue = nil
        startupError = nil
        clearFilter()
        fetchedAt = preview == nil ? Date() : nil
        if replacing {
            sheet = nil
            resetNavigation()
        }
        if preview != nil {
            active = true
            // The auto-connect view disappears now, cancelling its .task.
            // Verification must outlive that view.
            Task { await checkServer() }
            return
        }
        if payments.failed {
            paymentIssue = "Payment methods are not synced; please pull to refresh and retry."
        } else {
            await syncPaymentMethods(payments.value, session: session)
        }
        active = true
        prepareIndex()
        if !restoring && !ServerSession.remember(address: session.baseURL.absoluteString, token: session.token) {
            notice = "Connected this time, but the system Keychain could not save the token; please reconnect next time you open the app."
            cache.clear()
        } else {
            cache.save(snapshot, for: session)
        }
    }

    /// A confirmed mutation must not be submitted again just because the
    /// subsequent read failed. Old detail/filter IDs expire on every rebuild.
    private func finishServerWrite(_ session: ServerSession, saved: [String: Any]? = nil, archive: ServerSession.Archive? = nil) async -> String {
        serverVersion = nil
        clearFilter()
        defer { if case .detail = sheet { sheet = nil } }
        do {
            let fresh = try await ServerBook.download(session, month: month, archive: archive, previous: serverSnapshot)
            let state = try await DisplayPreferences.load(session).applying(to: fresh.state)
            cache.save(fresh, for: session)
            let prior = book
            book = state
            serverSnapshot = fresh
            serverVersion = fresh.version
            if fresh.receiptsVersion != session.receiptsVersion { server?.receiptsVersion = fresh.receiptsVersion }
            prepareIndex()
            fetchedAt = Date()
            syncIssue = nil
            if let saved, !ServerSession.confirmed(saved, before: prior.rows, after: state.rows) {
                let message = "The server accepted the request, but the entry type, amount, or count could not be verified. Please check the server entries and do not resubmit."
                syncIssue = message
                notice = message
                return "Entry Pending Verification"
            }
            return (archive == nil ? ServerBook.Verification.reloaded : fresh.verification).rawValue
        } catch {
            let message = "The server confirmed the write, but refreshing failed. Please refresh and check the entries first, and do not resubmit."
            syncIssue = message
            notice = message
            return "Refresh Failed"
        }
    }

    func refresh() async {
        if isDemo { book.selectMonth(month); return }
        await checkServer(manual: true)
    }

    private func verifyPreview(_ session: ServerSession) async {
        guard !checking, let version = previewVersion, let username = session.identity?.username else { return }
        checking = true
        defer { checking = false }
        let start = Date()
        func current() -> Bool {
            server?.id == session.id && previewing && !busy && !Task.isCancelled
        }
        do {
            var verified = try await ServerBook.verify(session, username: username, version: version,
                count: book.rows.count, base: serverSnapshot?.syncBase)
            guard current() else { return }
            var mode = "Verify"
            if !verified.unchanged {
                let fresh = try await ServerBook.download(verified.session, month: BookDate.currentMonth,
                    archive: verified.archive, previous: serverSnapshot, incremental: verified.incremental)
                verified.session.receiptsVersion = fresh.receiptsVersion ?? verified.session.receiptsVersion
                mode = fresh.verification.rawValue
                let preferences = DisplayPreferences.load(verified.session)
                let state = try await preferences.applying(to: fresh.state)
                guard current() else { return }
                if case .detail = sheet { sheet = nil }
                clearFilter()
                cache.save(fresh, for: verified.session)
                serverSnapshot = fresh
                book = state
                serverVersion = fresh.version
            } else {
                serverVersion = version
                updateCalendarDay()
            }
            server = verified.session
            previewDate = nil
            previewVersion = nil
            syncIssue = nil
            fetchedAt = Date()
            openTiming += ", background " + mode + " " + Self.elapsed(start)
            prepareIndex()
            await syncPaymentMethods(verified.paymentMethods, session: verified.session)
        } catch is ServerSession.AccessDenied {
            guard current() else { return }
            invalidateConnection()
        } catch {
            guard current() else { return }
            syncIssue = error.localizedDescription
        }
    }

    private func invalidateConnection() {
        cache.clear()
        ServerSession.clearMode()
        exitBook()
        startupError = ServerSession.AccessDenied().localizedDescription
    }

    // A pull refresh can supersede a slow version check. Its new snapshot
    // invalidates any older download, even when the server version is unchanged.
    func checkServer(manual: Bool = false) async {
        guard let session = server, !busy, foreground else { return }
        if previewing { await verifyPreview(session); return }
        guard (manual || !checking), sheet == nil else { return }
        if conflictSession == session.id { conflictSession = nil }
        let selected = month == String(book.today.prefix(7)) ? BookDate.currentMonth : month
        let snapshot = snapshotID
        let expectedVersion = serverVersion
        let expectedPayments = paymentVersion
        func stillCurrent() -> Bool {
            snapshot == snapshotID && server?.id == session.id && serverVersion == expectedVersion && paymentVersion == expectedPayments &&
                foreground && sheet == nil && (manual || !busy)
        }
        if manual { busy = true } else { checking = true }
        defer { if manual { busy = false } else { checking = false } }
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let base = expectedVersion != nil && expectedVersion == serverSnapshot?.version ? serverSnapshot?.syncBase : nil
            let (meta, archive) = try await session.checkBook(base: base)
            guard stillCurrent(), !Task.isCancelled else { return }
            var updated = session
            if let identity = meta.identity {
                guard identity.username == session.identity?.username else { throw ServerSession.AccessDenied() }
                updated.identity = identity
            }
            updated.binaryReceipts = meta.capabilities?.receipt_binary == true
            updated.receiptsVersion = meta.receipts_version
            updated.atomicReplace = meta.capabilities?.atomic_replace == true
            updated.supportsEvents = meta.capabilities?.sse == true
            let invalidIndex = updated.identity?.kind != session.identity?.kind || updated.receiptsVersion != session.receiptsVersion
            let changed = archive != nil || meta.hasChanges(since: serverVersion,
                count: book.rows.count, receipts: base?.receipts)
            var mode = "No Changes"
            if invalidIndex || updated.identity?.admin != session.identity?.admin ||
               updated.binaryReceipts != session.binaryReceipts || updated.atomicReplace != session.atomicReplace ||
               updated.supportsEvents != session.supportsEvents {
                server = updated
                if invalidIndex {
                    indexTask?.cancel()
                    indexTask = nil
                    indexGeneration = UUID()
                    if !changed { prepareIndex() }
                }
            }
            if changed {
                let fresh = try await ServerBook.download(updated, month: selected, archive: archive, previous: serverSnapshot,
                    incremental: meta.capabilities?.delta == true && serverVersion != nil && serverVersion != meta.version)
                let state = try await DisplayPreferences.load(session).applying(to: fresh.state)
                guard stillCurrent(), !Task.isCancelled else { return }
                mode = fresh.verification.rawValue
                cache.save(fresh, for: session)
                if fresh.version != serverVersion || state.revision != book.revision { clearFilter() }
                serverSnapshot = fresh
                serverVersion = fresh.version
                if let receipts = fresh.receiptsVersion, receipts != updated.receiptsVersion { server?.receiptsVersion = receipts }
                prepareIndex()
                book = state
            } else if book.today != BookDate.key() {
                book.selectMonth(selected)
            }
            if syncIssue != nil { syncIssue = nil }
            lastRefresh = (mode, Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
            fetchedAt = Date()
            await syncPaymentMethods(meta.paymentMethods, session: updated)
        } catch {
            guard stillCurrent(), !Task.isCancelled else { return }
            if error is ServerSession.AccessDenied {
                if manual { busy = false }
                invalidateConnection()
                return
            }
            if syncIssue != error.localizedDescription { syncIssue = error.localizedDescription }
            if manual { notice = error.localizedDescription }
        }
    }

    private func update(_ operation: (inout BookState) throws -> Void) async throws {
        guard !busy, active else { throw BookError("The ledger is not writable right now; please try again later.") }
        guard isDemo else { throw BookError("The server does not support this operation yet.") }
        var proposed = book
        try operation(&proposed)
        book = proposed
    }

    private func acceptPaymentMethods(_ list: ServerSession.PaymentList, session: ServerSession) throws {
        var preferences = DisplayPreferences.load(session)
        // Keep pre-upgrade names pending until a writable connection can merge them.
        if session.identity?.kind != "read" { preferences.paymentMethods = nil }
        preferences.syncedPaymentMethods = list
        try preferences.save(session)
        if paymentMethods != list.names { paymentMethods = list.names }
        if paymentVersion != list.version { paymentVersion = list.version }
        if paymentIssue != nil { paymentIssue = nil }
    }

    private func syncPaymentMethods(_ remote: ServerSession.PaymentList?, session: ServerSession) async {
        guard var list = remote else {
            if paymentVersion != nil { paymentIssue = "The server is not providing payment methods yet; please refresh later." }
            else if paymentIssue != nil { paymentIssue = nil }
            return
        }
        if paymentVersion == list.version, paymentMethods == list.names, paymentIssue == nil,
           readOnly || DisplayPreferences.load(session).paymentMethods == nil { return }
        do {
            if !readOnly, let local = DisplayPreferences.load(session).paymentMethods {
                var merged = list.names
                for name in PaymentMethod.visibleCustomNames(local) where !merged.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                    merged.append(try PaymentMethod.checkedName(name, excluding: merged))
                }
                if merged != list.names {
                    let wasBusy = busy
                    busy = true
                    defer { busy = wasBusy }
                    list = try await session.putPaymentMethods(merged, version: list.version)
                }
            }
            try acceptPaymentMethods(list, session: session)
        } catch {
            paymentIssue = "Frequently used payment methods have not been merged yet; the local list was kept. Will retry when online."
        }
    }

    func savePaymentMethods(_ names: [String]) async throws {
        guard active, !busy, !readOnly else { throw BookError("Please connect a writable ledger before editing.") }
        if let paymentIssue { throw BookError(paymentIssue) }
        guard names != paymentMethods else { return }
        guard names.count <= 500 else { throw BookError("At most 500 custom payment methods can be saved.") }
        guard let server else { paymentMethods = names; return }
        guard let version = paymentVersion else {
            var preferences = DisplayPreferences.load(server)
            preferences.paymentMethods = names
            try preferences.save(server)
            paymentMethods = names
            return
        }
        busy = true
        defer { busy = false }
        do {
            let saved = try await server.putPaymentMethods(names, version: version)
            try acceptPaymentMethods(saved, session: server)
        } catch let conflict as ServerSession.PaymentConflict {
            try acceptPaymentMethods(conflict.current, session: server)
            if names != conflict.current.names {
                throw BookError("Another device changed the payment methods; the list has been updated. Please check and retry.")
            }
        }
    }

    func saveCategory(_ name: String, emoji: String, kind: String) throws {
        guard !previewing else { throw BookError("Please verify the ledger online before editing.") }
        var updated = customCategories
        updated[kind, default: [:]][name] = emoji
        if let server {
            var preferences = DisplayPreferences.load(server)
            preferences.customCategories = updated
            try preferences.save(server)
        }
        customCategories = updated
    }

    func categoryEmoji(_ category: String, kind: String) -> String? {
        customCategories[kind == "refund" ? "expense" : kind]?[category]
    }

    func setBudget(month: String, currency: String, category: String, amount: String?) throws {
        guard !previewing else { throw BookError("Please verify the ledger online before setting a budget.") }
        let key = month + "/" + currency
        var updated = budgets
        updated[key, default: [:]][category] = amount
        if updated[key]?.isEmpty == true { updated[key] = nil }
        if let server {
            var preferences = DisplayPreferences.load(server)
            preferences.budgets = updated
            try preferences.save(server)
        }
        budgets = updated
        budgetNotice = nil
    }

    func saveTransaction(_ item: [String:Any], original: Data? = nil) async throws {
        let before = book
        if isServer { try await serverSaveTransaction(item, original: original) }
        else { try await update { try $0.put(item) } }
        guard let date = item["date"] as? String, before.base == book.base else { return }
        let month = String(date.prefix(7)), code = book.base
        guard let limits = budgets[month + "/" + code] else { return }
        let prior = before.homePeriod(month)
        let current = book.homePeriod(month)
        let messages = limits.keys.sorted().compactMap { name -> String? in
            guard let limit = limits[name] else { return nil }
            let state = current.warning(name, limit)
            guard state > prior.warning(name, limit) else { return nil }
            return (name.isEmpty ? "Whole Month" : name) + (state == 2 ? " Over Budget" : " Budget usage reached 80%")
        }
        if !messages.isEmpty { budgetNotice = month + " " + code + " · " + messages.joined(separator: ", ") }
    }

    // MARK: - Server-mode writes

    private static func currentTime() -> String {
        let p = BookDate.calendar.dateComponents([.hour, .minute], from: Date())
        return String(format: "%02d:%02d", p.hour ?? 0, p.minute ?? 0)
    }

    private func serverSaveTransaction(_ item: [String: Any], original: Data?) async throws {
        guard let session = server else { throw BookError("The server is not connected.") }
        guard !readOnly else { throw BookError("This is a read-only connection.") }
        guard serverVersion != nil else { throw BookError("Please close the editor and refresh the server ledger first.") }
        guard !busy, active else { throw BookError("The ledger is not writable right now; please try again later.") }
        busy = true
        defer { busy = false }
        do {
            let started = Date()
            let archive: ServerSession.Archive?
            if let existing = item["id"] {
                guard let existingID = existing as? Int, let old = book.rows.first(where: { $0.id == existingID }) else {
                    throw BookError("The original entry no longer exists; please close the editor and refresh.")
                }
                archive = try await serverEdit(session, item: item, old: old)
            } else {
                var index: ServerSession.Index?
                if item["kind"] as? String == "refund", let parent = item["refund_of"] as? Int,
                   book.rows.first(where: { $0.id == parent })?.sid?.wireValue == nil {
                    index = try await sharedIndex(session)
                }
                let payload = try ServerSession.entryPayload(item, time: Self.currentTime(), book: book,
                                                            index: index, version: serverVersion)
                archive = try await session.saveEntry(payload, baseVersion: serverVersion, original: original)
            }
            let network = Self.elapsed(started)
            let readStart = Date()
            let mode = await finishServerWrite(session, saved: item, archive: archive)
            writeTiming = "Submit & receive " + network + ", " + mode + " " + Self.elapsed(readStart)
        } catch let error as ServerSession.UnconfirmedWrite {
            // The CSV may have been appended before the server's rebuild failed.
            // Block a second submission from this editor until a fresh read.
            serverVersion = nil
            syncIssue = error.localizedDescription
            throw error
        } catch {
            if error is ServerSession.VersionConflict {
                serverVersion = nil
                conflictSession = session.id
                prepareIndex()
            }
            if error is ServerSession.AccessDenied { busy = false; invalidateConnection() }
            else { syncIssue = error.localizedDescription }
            throw error
        }
    }

    private func serverEdit(_ session: ServerSession, item: [String: Any], old: LedgerRow) async throws -> ServerSession.Archive? {
        let sameType = item["kind"] as? String == old.kind &&
            (old.kind != "refund" || old.refund_of == item["refund_of"] as? Int)
        let index = sameType || session.atomicReplace ? try await currentIndex(session) : try await session.index()
        let entry = try index.checkedEntry(for: old, version: serverVersion)
        let payload = try ServerSession.entryPayload(item, time: entry.time, book: book, index: index, version: serverVersion)
        guard let newTotal = (payload["total"] as? NSDecimalNumber)?.decimalValue,
              let newDate = payload["date"] as? String, let merchant = payload["merchant"] as? String
        else { throw BookError("Please check the amount.") }
        func matches(_ candidate: ServerSession.IndexEntry) -> Bool {
            newDate == candidate.date && entry.time == candidate.time &&
                merchant == candidate.merchant && newTotal == candidate.total
        }
        guard matches(entry) || !index.hasDuplicate(excluding: old.id, date: newDate, time: entry.time,
                                                   merchant: merchant, total: newTotal) else {
            throw BookError("The edited record duplicates an existing entry; the original record was kept.")
        }
        // PUT keeps the stable ID and refund links through one rebuild. Never
        // fall through to a delete after a failed or ambiguous PUT.
        if sameType, let sid = entry.sid, sid.wireValue != nil {
            let changes = try ServerSession.editPayload(payload, old: old, sid: sid, version: index.version)
            return try await session.saveEntry(changes, editing: sid, baseVersion: index.version)
        }
        if session.atomicReplace, let sid = entry.sid, let stable = sid.wireValue {
            var replacement = payload
            replacement["sid"] = stable
            replacement["version"] = index.version
            replacement["replace"] = true
            return try await session.saveEntry(replacement, editing: sid, baseVersion: index.version)
        }
        guard !["transfer", "adjustment"].contains(old.kind) else { throw BookError("Missing a stable ID; cannot edit safely.") }
        guard (entry.receipt_count ?? 0) == 0 else {
            throw BookError("This entry has a linked receipt; its type cannot be changed by replacing the entry.")
        }
        // Legacy indexes without stable IDs and changes of transaction type
        // still require the original version-checked replacement procedure.
        let sameKey = matches(entry)
        if sameKey {
            var restore: [String: Any] = ["kind": old.kind, "date": entry.date, "merchant": entry.merchant,
                                          "category": old.category, "amount": old.amount, "currency": old.currency,
                                          "note": old.note]
            restore["refund_of"] = old.refund_of
            let originalPayload = try ServerSession.entryPayload(restore, time: entry.time, book: book,
                                                                 index: index, version: serverVersion)
            let deletion = try await session.deleteEntry(id: old.id, version: index.version)
            do {
                _ = try await session.postEntry(payload)
            } catch let error as ServerSession.UnconfirmedWrite {
                // A failed rebuild can still leave the new CSV row on disk.
                // A stale index is not proof that it is safe to post again.
                throw error
            } catch {
                // The replacement failed after the original was deleted:
                // put the original back before reporting the failure.
                let saveError = error
                do {
                    let current = try await session.index()
                    guard current.count == index.count - 1, !current.entries.values.contains(where: matches),
                          deletion.version == nil || deletion.version == current.version else {
                        throw BookError("Could not confirm the server's current state.")
                    }
                    _ = try await session.postEntry(originalPayload)
                } catch {
                    serverVersion = nil
                    throw BookError("Save failed, and restoration of the original record could not be confirmed. Please refresh, check the server entries, and retry.")
                }
                serverVersion = nil
                throw BookError("Edit failed; the original record was resubmitted. Please close the details and refresh. Reason: \(saveError.localizedDescription)")
            }
        } else {
            let insertion = try await session.postEntry(payload)
            do {
                let updated = try await session.index()
                guard updated.entries.values.contains(where: matches) else { throw BookError("The new record was not found.") }
                let id = try updated.originalID(entry, after: insertion, previousCount: index.count)
                _ = try await session.deleteEntry(id: id, version: updated.version)
            } catch {
                serverVersion = nil
                throw BookError("Could not confirm the replacement of the old record with the new one. Please close the details and refresh; do not resubmit.")
            }
        }
        return nil
    }

    private func serverDeleteTransaction(_ row: LedgerRow) async throws {
        guard let session = server else { throw BookError("The server is not connected.") }
        guard !busy, active else { throw BookError("The ledger is not writable right now; please try again later.") }
        busy = true
        defer { busy = false }
        do {
            let started = Date()
            let index = try await currentIndex(session)
            let entry = try index.checkedEntry(for: row, version: serverVersion)
            var target: [String: Any] = ["version": index.version]
            if let sid = entry.sid?.wireValue { target["sid"] = sid } else { target["id"] = row.id }
            let archive = try await session.saveEntry(target, editing: entry.sid, baseVersion: index.version, deleting: true)
            let mode = await finishServerWrite(session, archive: archive)
            writeTiming = "Delete · " + mode + " " + Self.elapsed(started)
        } catch let error as ServerSession.UnconfirmedWrite {
            serverVersion = nil
            syncIssue = error.localizedDescription
            throw error
        } catch {
            if error is ServerSession.VersionConflict {
                serverVersion = nil
                conflictSession = session.id
                prepareIndex()
            }
            if error is ServerSession.AccessDenied { busy = false; invalidateConnection() }
            else { syncIssue = error.localizedDescription }
            throw error
        }
    }

    func receiptDuplicate(_ receipt: ReceiptDraft, accountID: Int) -> Bool {
        book.rows.contains { row in
            (!receipt.fingerprint.isEmpty && row.note.contains("[screenshot:\(receipt.fingerprint)]")) ||
            (row.account_id == accountID && row.date == receipt.date && row.currency == receipt.currency &&
             decimal(row.amount) == decimal(receipt.amount) && merchantKey(row.merchant) == merchantKey(receipt.merchant))
        }
    }

    func receiveScreenshot(_ data: Data, accountName: String?, automatically: Bool) async throws -> String {
        guard !busy, sheet == nil else { throw BookError("Please finish the current edit before running screenshot bookkeeping.") }
        if !active {
            if let saved = ServerSession.savedConnection {
                try await openServer(address: saved.address, token: saved.token, restoring: true)
            } else { throw BookError("Please connect the server ledger first.") }
        }
        guard active, !isDemo else { throw BookError("Please connect the server ledger first.") }
        await checkServer()
        guard active, !previewing else { throw BookError("Please verify the ledger online first.") }
        let snapshot = snapshotID
        let result = try await ReceiptRecognizer.recognize(data, today: BookDate.key())
        guard active, !isDemo, !busy, sheet == nil, snapshotID == snapshot else { throw BookError("The ledger state has changed; please run screenshot bookkeeping again.") }
        let accounts = book.accounts.filter { !$0.historical && $0.name == accountName }
        let account = accounts.count == 1 ? accounts.first : nil
        if let account, receiptDuplicate(result, accountID: account.id) { throw BookError("This screenshot, or a same-day entry with the same amount and merchant, is already in the ledger; please check the entries first.") }
        if automatically, syncIssue == nil, !checking, result.canAutoSave, let account, account.currency == result.currency {
            let category = book.rules?.first { merchantKey($0.merchant) == merchantKey(result.merchant) }?.category ?? result.category
            try await saveTransaction(["kind": result.kind, "date": result.date, "account_id": account.id,
                "amount": result.amount, "currency": result.currency, "merchant": result.merchant,
                "category": category, "note": result.note], original: result.original)
            if isServer, let issue = syncIssue { return issue }
            return "Recorded: \(result.merchant), \(result.currency) \(result.amount)."
        }
        receipt = result
        receiptAccountID = account?.id
        sheet = .entry
        return "Screenshot recognized; please review and save it in Shizhang."
    }

    func exportBook() async throws -> Data {
        guard active, !busy, !previewing else { throw BookError("Please verify the ledger online before exporting.") }
        if isDemo { return try DriveCodec.archive(book) }
        guard let session = server else { throw BookError("The server is not connected.") }
        let data = try await session.ledger().data
        guard active, server?.id == session.id else { throw BookError("The ledger has switched; please export again.") }
        return data
    }

    func importBook(_ preview: BackupPreview) async throws {
        guard active, isDemo, !busy, book.revision == preview.expectedRevision else { throw BookError("Cannot overwrite the server ledger.") }
        book = try DriveCodec(data: preview.data).state(month: month)
        clearFilter()
    }

    func saveAccount(_ item: [String:Any]) async throws { try await update { try $0.createAccount(item) } }
    func changeBase(_ code: String) async throws {
        guard code != book.base else { return }
        if let server {
            guard active, !busy, !previewing else { throw BookError("The ledger is updating.") }
            var preferences = DisplayPreferences.load(server)
            var proposed = book
            try proposed.changeBase(code)
            preferences.base = proposed.base
            try preferences.save(server)
            book = proposed
        } else {
            try await update { try $0.changeBase(code) }
        }
        clearFilter()
    }

    func saveRate(_ rate: BookRate) async throws {
        guard let server else { try await update { try $0.saveRate(rate) }; return }
        guard active, !busy, !previewing else { throw BookError("The ledger is updating.") }
        var proposed = book
        try proposed.saveRate(rate)
        var preferences = DisplayPreferences.load(server)
        var local = rate
        local.id = nil
        preferences.rates.removeAll { $0.date == rate.date && $0.currency == rate.currency && $0.base == rate.base }
        preferences.rates.append(local)
        try preferences.save(server)
        book = proposed
        clearFilter()
    }
    func deleteTransaction(_ row: LedgerRow) async throws {
        guard !readOnly else { throw BookError("This is a read-only connection.") }
        guard isServer || row.sources?.isEmpty != false else { throw BookError("Please undo the import batch for this entry first.") }
        guard !book.rows.contains(where: { $0.refund_of == row.id }) else {
            throw BookError("This expense has linked refunds; please handle the refunds first.")
        }
        if isServer { try await serverDeleteTransaction(row); return }
        try await update { try $0.remove(row.id) }
    }

    func exitBook(forget: Bool = false) {
        guard !busy else { return }
        if forget, let server {
            DisplayPreferences.clear(server)
            ServerSession.forget()
            cache.clear()
        }
        pendingVersion = nil
        conflictSession = nil
        deniedSession = nil
        monitorID = nil
        sheet = nil
        receipt = nil
        receiptAccountID = nil
        clearFilter()
        server = nil
        previewDate = nil
        previewVersion = nil
        prepareIndex()
        serverSnapshot = nil
        serverVersion = nil
        serverHost = nil
        customCategories = [:]
        paymentMethods = []
        paymentVersion = nil
        paymentIssue = nil
        isServer = false
        syncIssue = nil
        budgets = [:]
        budgetNotice = nil
        book = .empty()
        lastRefresh = nil
        fetchedAt = nil
        resetNavigation()
        hidden = false
        active = false
        isDemo = false
        suppressAutoConnect = true
        notice = nil
    }
}

// Keyed by server and canonical username. The original owner keeps existing preferences.
private struct DisplayPreferences: Codable {
    var budgets: [String: [String: String]]?
    var base: String?
    var rates: [BookRate] = []
    var customCategories: [String: [String: String]]?
    var paymentMethods: [String]?
    var syncedPaymentMethods: ServerSession.PaymentList?
    private static func key(_ session: ServerSession) -> String {
        let address = "ledger.display." + session.baseURL.absoluteString
        guard let user = session.identity?.username else { return address + ".legacy" }
        return user == "admin" ? address : address + "#" + user
    }
    static func load(_ session: ServerSession) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(session)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save(_ session: ServerSession) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.key(session))
    }
    static func clear(_ session: ServerSession) {
        UserDefaults.standard.removeObject(forKey: key(session))
    }
    func applying(to state: BookState) async throws -> BookState {
        var book = state
        try apply(to: &book)
        return book
    }

    private func apply(to book: inout BookState) throws {
        guard !rates.isEmpty || base != nil else { return }
        // Server rate IDs can change after a rebuild. Merge by pair and day,
        // then recalculate once, regardless of how many rates have been saved.
        var combined = book.rates ?? []
        var next = combined.compactMap(\.id).max() ?? 0
        for var rate in rates {
            if let i = combined.firstIndex(where: { $0.date == rate.date && $0.currency == rate.currency && $0.base == rate.base }) {
                rate.id = combined[i].id
                combined[i] = rate
            } else {
                next += 1
                rate.id = next
                combined.append(rate)
            }
        }
        book.rates = combined
        if let base, base != book.base { try book.changeBase(base) }
        else if !rates.isEmpty { book.restoreDerivedFields(month: book.report.month) }
    }
}
