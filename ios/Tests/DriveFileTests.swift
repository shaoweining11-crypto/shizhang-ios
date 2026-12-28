import Foundation

// Standalone macOS test. Deliberately never calls remember, restore, linked or
// unlink, so the test cannot read or write the user's real folder authorization.
@main struct DriveFileTests {
    private struct TestFailure: Error { let message: String }
    private static func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
    private static func refuses(_ label: String, _ action: () throws -> Void) throws {
        do { try action() }
        catch is BookError { return }
        throw TestFailure(message: "Expected refusal: " + label)
    }

    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error); exit(1) }
    }

    private static func exercise() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appending(path: "DriveFileTests-" + UUID().uuidString, directoryHint: .isDirectory)
        let parent = temp.appending(path: "Ledger", directoryHint: .isDirectory)
        let directory = parent.appending(path: "Shizhang Data", directoryHint: .isDirectory)
        let file = directory.appending(path: "Personal Ledger.json")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let first = try DriveFile(folder: parent)
        let second = try DriveFile(folder: directory)
        let original = Data(#"{"synthetic":1}"#.utf8)
        let updated = Data(#"{"synthetic":2}"#.utf8)
        try refuses("wrong folder") { _ = try DriveFile(folder: temp) }
        try refuses("missing") { _ = try first.read() }
        try refuses("missing target") { try second.replace(with: updated, expected: original) }
        try check(!fm.fileExists(atPath: file.path), "Created a missing book")
        try original.write(to: file)
        try check(try second.read() == original, "Reading the direct folder")
        try first.replace(with: updated, expected: original)
        try check(try second.read() == updated, "Reading after an atomic replacement")
        try refuses("same-length stale input") { try second.replace(with: original, expected: original) }
        try refuses("empty update") { try first.replace(with: Data(), expected: updated) }
        try check(try first.read() == updated, "Lost a newer version")
        for duplicate in ["Personal Ledger 2.json", "Personal Ledger (Conflict Copy).JSON", ".Personal Ledger.json.icloud", ".Personal Ledger 2.json.icloud"] {
            let path = directory.appending(path: duplicate)
            try original.write(to: path)
            try refuses(duplicate) { _ = try first.read() }
            try refuses(duplicate) { try second.replace(with: original, expected: updated) }
            try check(try Data(contentsOf: file) == updated, "Overwrote a conflicted file")
            try fm.removeItem(at: path)
        }
        try Data().write(to: file)
        try refuses("empty read") { _ = try first.read() }
        let sparse = try FileHandle(forWritingTo: file)
        try sparse.truncate(atOffset: 128 * 1024 * 1024 + 1)
        try sparse.close()
        try refuses("oversized read") { _ = try first.read() }
        try refuses("oversized existing file") { try second.replace(with: updated, expected: original) }
        try fm.removeItem(at: file)
        let unrelated = temp.appending(path: "unrelated.json")
        try original.write(to: unrelated)
        try fm.createSymbolicLink(at: file, withDestinationURL: unrelated)
        try refuses("file symlink") { _ = try first.read() }
        try refuses("write through file symlink") { try first.replace(with: updated, expected: original) }
        try check(try Data(contentsOf: unrelated) == original, "Touched a file outside the selection")
        try fm.removeItem(at: file)
        try original.write(to: file)
        let moved = temp.appending(path: "moved", directoryHint: .isDirectory)
        try fm.moveItem(at: directory, to: moved)
        try fm.createSymbolicLink(at: directory, withDestinationURL: moved)
        try refuses("directory symlink") { _ = try first.read() }
        try refuses("selected symlink") { try second.replace(with: updated, expected: original) }
        try fm.removeItem(at: directory)
        try fm.moveItem(at: moved, to: directory)
        try check(try first.read() == original, "Overwrote a symlink destination")

        let winners = await withTaskGroup(of: Data?.self, returning: [Data].self) { group in
            for i in 0..<8 {
                group.addTask {
                    let value = Data("{\"writer\":\(i)}".utf8)
                    do {
                        try (i.isMultiple(of: 2) ? first : second).replace(with: value, expected: original)
                        return value
                    } catch { return nil }
                }
            }
            var saved: [Data] = []
            for await value in group { if let value { saved.append(value) } }
            return saved
        }
        try check(winners.count == 1, "Concurrent saves accepted \(winners.count) writers")
        try check(try first.read() == winners[0], "Final bytes do not match the winning writer")
        try check(try fm.contentsOfDirectory(atPath: directory.path) == ["Personal Ledger.json"], "Left temporary files behind")
        print("PASS  DriveFile accepted one of eight concurrent writers and protected missing, empty, oversized, stale, conflicted and linked files")
    }
}
