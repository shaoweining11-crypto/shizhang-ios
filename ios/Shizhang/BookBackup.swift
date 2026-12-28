import Foundation

struct BackupPreview: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    let accounts: Int
    let transactions: Int
    let base: String
    let expectedRevision: String

    static func read(_ url: URL, revision: String, month: String) throws -> BackupPreview {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var failure: NSError?
        var result: Result<BackupPreview, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { granted in
            result = Result {
                let info = try granted.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard info.isRegularFile == true, let size = info.fileSize, size > 0, size <= 128 * 1024 * 1024 else {
                    throw BookError("Please choose a complete Shizhang JSON ledger of 128 MiB or less.")
                }
                let data = try Data(contentsOf: granted, options: .mappedIfSafe)
                let book = try DriveCodec(data: data).state(month: month)
                return BackupPreview(data: data, accounts: book.accounts.count, transactions: book.rows.count,
                                     base: book.base, expectedRevision: revision)
            }
        }
        if let failure { throw failure }
        guard let result else { throw BookError("Cannot read the backup file.") }
        return try result.get()
    }
}

enum BookRecovery {
    static var url: URL { URL.applicationSupportDirectory.appending(path: "BookRecovery/Pre-recovery Ledger.json") }
    static func save(_ data: Data, to url: URL = url) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}

#if LEGACY_DRIVE_TESTS
extension DriveSession {
    func restoring(_ data: Data, month: String, recoveryURL: URL = BookRecovery.url) throws -> (DriveSession, BookState) {
        let verified = try DriveCodec(data: data).state(month: month)
        // A corrupt backup or failed recovery copy leaves the live book untouched.
        guard try file.read() == version else { throw BookError("The ledger has changed; please refresh and import again.") }
        try BookRecovery.save(version, to: recoveryURL)
        try file.replace(with: data, expected: version)
        return (DriveSession(file: file, version: data), verified)
    }
}

#endif
