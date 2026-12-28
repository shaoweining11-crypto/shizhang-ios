// Archived folder support is excluded from the app.
#if LEGACY_DRIVE_TESTS
import Foundation

/// A selection refers to one desktop-compatible file. All encoding, hash checks
/// and file coordination run away from the main actor.
struct DriveSession: Sendable {
    let file: DriveFile
    let version: Data

    static func open(folder: URL?, month: String) throws -> (DriveSession, BookState) {
        let file = try folder.map { try DriveFile(folder: $0) } ?? DriveFile.restore()
        let data = try file.read()
        let book = try DriveCodec(data: data).state(month: month)
        if folder != nil { try file.remember() }
        return (DriveSession(file: file, version: data), book)
    }

    func reload(month: String) throws -> (DriveSession, BookState)? {
        let next = try file.read()
        guard next != version else { return nil }
        let verified = try DriveCodec(data: next).state(month: month)
        return (DriveSession(file: file, version: next), verified)
    }

    func save(_ book: BookState) throws -> (DriveSession, BookState) {
        var archive = try DriveCodec(data: version)
        let raw = try archive.encode(book)
        let verified = try DriveCodec(data: raw).state(month: book.report.month)
        guard verified.rows.count == book.rows.count, verified.base == book.base,
              verified.accounts.map({ decimal($0.balance) }) == book.accounts.map({ decimal($0.balance) }) else {
            throw BookError("The pre-save balance check failed; nothing was written to iCloud.")
        }
        try file.replace(with: raw, expected: version)
        return (DriveSession(file: file, version: raw), verified)
    }
}

#endif
