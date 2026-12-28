// Archived folder support is excluded from the app.
#if LEGACY_DRIVE_TESTS
import CryptoKit
import Foundation
import Security

/// An existing document selected in Files. Only the directory bookmark is stored
/// locally. The caller validates the archive before remembering it or editing it.
struct DriveFile: Sendable {
    enum AuthorizationStatus {
        case unlinked
        case valid
        case expired
    }

    private let folder: URL
    private static let name = "Personal Ledger.json"
    private static let limit = 128 * 1024 * 1024
    private static let everLinkedService = "com.example.shizhang.drive"
    private static let everLinkedAccount = "everLinked"
    private static let everLinkedDefaultsKey = "drive.everLinked"
    private static let permission = BookError("Access to the ledger folder has expired or is not permitted. Please re-select the \"Ledger\" or \"Shizhang Data\" folder in iCloud Drive in Files.")
    private static let missing = BookError("Cannot find \"Shizhang Data/Personal Ledger.json\". Please check the selected folder and download the existing ledger in Files.")
    private static let conflict = BookError("An iCloud ledger conflict was detected. Please review the versions on your Mac, resolve the conflict, and reopen.")
    private static let changed = BookError("The ledger was changed elsewhere. Please refresh and review the entries before saving.")
    private static let incomplete = BookError("The ledger has not fully downloaded. Please download Personal Ledger in Files and retry after iCloud sync completes.")
    private static let oversized = BookError("The ledger exceeds 128 MiB. Please back it up and tidy it on your Mac first.")
    private static let bookmark = URL.applicationSupportDirectory
        .appending(path: "DriveAuthorization", directoryHint: .isDirectory)
        .appending(path: "Folder.bookmark")

    private var directory: URL {
        folder.lastPathComponent == "Shizhang Data" ? folder : folder.appending(path: "Shizhang Data", directoryHint: .isDirectory)
    }

    init(folder: URL) throws {
        guard folder.isFileURL, ["Ledger", "Shizhang Data"].contains(folder.lastPathComponent) else {
            throw BookError("Please choose the \"Ledger\" folder in iCloud Drive, or the \"Shizhang Data\" folder inside it.")
        }
        // Keep the URL as delivered by the document picker, including its security scope.
        self.folder = folder
    }

    static var linked: Bool { FileManager.default.fileExists(atPath: bookmark.path) }

    /// Tracks whether this device has previously linked an iCloud folder, kept in
    /// Keychain so a certificate re-sign or reinstall can reassure the user that
    /// their data is intact and only needs folder authorization again.
    static var everLinked: Bool {
        if linked { return true }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: everLinkedService,
            kSecAttrAccount as String: everLinkedAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            return String(decoding: data, as: UTF8.self) == "1"
        }
        query.removeAll()
        return UserDefaults.standard.bool(forKey: everLinkedDefaultsKey)
    }

    private static func setEverLinked(_ value: Bool) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: everLinkedService,
            kSecAttrAccount as String: everLinkedAccount
        ]
        if value {
            let changes: [String: Any] = [
                kSecValueData as String: Data("1".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
            if updated == errSecItemNotFound {
                SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil)
            }
            UserDefaults.standard.set(true, forKey: everLinkedDefaultsKey)
        } else {
            SecItemDelete(query as CFDictionary)
            UserDefaults.standard.removeObject(forKey: everLinkedDefaultsKey)
        }
    }

    /// Lightweight check used by the connection UI to detect a stale or revoked
    /// bookmark before asking the user for Face ID.
    static var authorizationStatus: AuthorizationStatus {
        guard linked else { return everLinked ? .expired : .unlinked }
        do {
            let restored = try restore()
            #if os(iOS)
            let ok = restored.folder.startAccessingSecurityScopedResource()
            if ok { restored.folder.stopAccessingSecurityScopedResource() }
            return ok ? .valid : .expired
            #else
            return .valid
            #endif
        } catch {
            return .expired
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        (error as? BookError)?.message == permission.message
    }

    static func unlink() throws {
        do { try FileManager.default.removeItem(at: bookmark) }
        catch CocoaError.fileNoSuchFile { }
        catch { throw BookError("Cannot remove the local folder authorization; please unlock and retry.") }
        setEverLinked(false)
    }

    static func restore() throws -> DriveFile {
        do {
            let data = try Data(contentsOf: bookmark)
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutImplicitStartAccessing],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale else { throw permission }
            return try DriveFile(folder: url)
        } catch { throw permission }
    }

    func remember() throws {
        let data = try scoped {
            do { return try folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
            catch { throw Self.permission }
        }
        do {
            var parent = Self.bookmark.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try parent.setResourceValues(flags)
            #if os(iOS)
            try data.write(to: Self.bookmark, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: Self.bookmark, options: .atomic)
            #endif
            Self.setEverLinked(true)
        } catch { throw BookError("Cannot save the local folder authorization. Please check available space, unlock, and retry.") }
    }

    private func scoped<T>(_ body: () throws -> T) throws -> T {
        let accessed = folder.startAccessingSecurityScopedResource()
        #if os(iOS)
        guard accessed else { throw Self.permission }
        #endif
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    func read() throws -> Data {
        try coordinated(writing: false) { url in
            var data = Data()
            try Self.chunks(at: url) { data.append($0) }
            return data
        }
    }

    func replace(with data: Data, expected: Data) throws {
        guard !data.isEmpty, !expected.isEmpty else { throw Self.incomplete }
        guard data.count <= Self.limit, expected.count <= Self.limit else { throw Self.oversized }
        let previous = SHA256.hash(data: expected)
        try coordinated(writing: true) { url in
            guard try Self.digest(at: url) == previous else { throw Self.changed }
            guard data != expected else { return }
            // Prepare the replacement beside the document so the final switch stays
            // on one volume. A second comparison also catches non-coordinated edits.
            let temporary = url.deletingLastPathComponent().appending(path: ".writing-" + UUID().uuidString)
            try data.write(to: temporary, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try checkDirectory()
            guard try Self.digest(at: url) == previous else { throw Self.changed }
            do {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } catch {
                throw BookError("Could not confirm the iCloud write; please refresh and review the entries before continuing.")
            }
        }
    }

    // One coordinator per operation. The digest and the replacement must share
    // the same exclusive access, including for requests from this process.
    private func coordinated<T>(writing: Bool, _ body: (URL) throws -> T) throws -> T {
        try scoped {
            do {
                let url = directory.appending(path: Self.name, directoryHint: .notDirectory)
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var failure: NSError?
                var result: Result<T, Error>?
                func access(_ granted: URL) {
                    result = Result {
                        guard granted.standardizedFileURL.path == url.standardizedFileURL.path else { throw Self.changed }
                        try checkDirectory()
                        return try body(granted)
                    }
                }
                if writing {
                    // This updates one document. Ask presenters to flush pending edits
                    // rather than announcing deletion of the existing document.
                    coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &failure, byAccessor: access)
                } else {
                    coordinator.coordinate(readingItemAt: url, options: [], error: &failure, byAccessor: access)
                }
                if let failure { throw failure }
                guard let result else { throw Self.permission }
                return try result.get()
            } catch let error as BookError { throw error }
            catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { throw Self.missing }
            catch CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission { throw Self.permission }
            catch CocoaError.fileWriteOutOfSpace { throw BookError("Not enough space to save the ledger; please check available space on iPhone and iCloud.") }
            catch { throw BookError("Cannot access the iCloud ledger. Please make sure the file is downloaded, or re-select the ledger folder.") }
        }
    }

    private func checkDirectory() throws {
        for var url in [folder, directory] {
            url.removeAllCachedResourceValues()
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw Self.missing }
        }
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var exists = false
        for child in items {
            let name = child.lastPathComponent
            if name == Self.name { exists = true; continue }
            if name == "." + Self.name + ".icloud" { throw Self.incomplete }
            let plain = name.hasPrefix(".") ? String(name.dropFirst()) : name
            if plain.hasPrefix("Personal Ledger") && (plain.lowercased().hasSuffix(".json") || plain.lowercased().hasSuffix(".json.icloud")) {
                throw Self.conflict
            }
        }
        guard exists else { throw Self.missing }
    }

    private static func digest(at url: URL) throws -> SHA256.Digest {
        var hash = SHA256()
        try chunks(at: url) { hash.update(data: $0) }
        return hash.finalize()
    }

    private static func chunks(at url: URL, _ consume: (Data) -> Void) throws {
        var file = url
        file.removeAllCachedResourceValues()
        let info = try file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .linkCountKey,
            .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemDownloadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey
        ])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.linkCount ?? 1) == 1 else { throw missing }
        guard info.ubiquitousItemHasUnresolvedConflicts != true,
              NSFileVersion.unresolvedConflictVersionsOfItem(at: file)?.isEmpty != false else { throw conflict }
        guard info.ubiquitousItemIsDownloading != true, info.ubiquitousItemDownloadingError == nil,
              info.ubiquitousItemDownloadingStatus.map({ $0 == .current }) ?? true,
              let size = info.fileSize, size > 0 else { throw incomplete }
        guard size <= limit else { throw oversized }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var remaining = size
        while remaining > 0 {
            guard let block = try handle.read(upToCount: min(remaining, 1024 * 1024)), !block.isEmpty else { throw incomplete }
            consume(block)
            remaining -= block.count
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false else { throw changed }
    }
}

#endif
