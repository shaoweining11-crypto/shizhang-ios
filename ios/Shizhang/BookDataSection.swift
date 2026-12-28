import SwiftUI
import UniformTypeIdentifiers

struct BookDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BookError("Cannot read the ledger.") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BookDataSection: View {
    @EnvironmentObject private var store: BookStore
    @State private var importing = false
    @State private var exporting = false
    @State private var working = false
    @State private var document: BookDocument?
    @State private var preview: BackupPreview?
    @State private var error: String?
    @State private var exportName = ""
    @State private var recoveryExists = FileManager.default.fileExists(atPath: BookRecovery.url.path)

    var body: some View {
        Section {
            Button { export() } label: { Label(store.isServer ? "Export Ledger Snapshot" : "Export Full Ledger", systemImage: "square.and.arrow.up") }
            if !store.isServer {
                Button { importing = true } label: { Label("Import Ledger", systemImage: "square.and.arrow.down") }
                if recoveryExists && !store.isDemo {
                    Button { export(recovery: true) } label: { Label("Export Pre-recovery Copy", systemImage: "clock.arrow.circlepath") }
                }
            }
            if working { ProgressView("Processing Ledger…") }
        } header: { Text("Data") } footer: {
            if store.isServer {
                Text("Export a full JSON snapshot (plaintext) of the current server ledger for backup or checking against your Mac. Server mode does not support direct overwrite import.")
            } else {
                Text("The full JSON is interchangeable with the Mac and includes accounts, entries, sources, categories, and rates. Importing replaces the current ledger; the most recent pre-recovery copy is kept automatically beforehand. Exported files are plaintext.")
            }
        }
        .disabled(working || store.busy)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: exportName) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                working = true
                let revision = store.book.revision, month = store.month
                Task {
                    defer { working = false }
                    do { preview = try await Task.detached { try BackupPreview.read(url, revision: revision, month: month) }.value }
                    catch { self.error = error.localizedDescription }
                }
            } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $preview, onDismiss: { recoveryExists = FileManager.default.fileExists(atPath: BookRecovery.url.path) }) { item in
            RestoreBookSheet(preview: item).environmentObject(store)
        }
        .alert("Could Not Complete", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }
    private func export(recovery: Bool = false) {
        working = true
        Task {
            defer { working = false }
            do {
                let data: Data
                if recovery { data = try Data(contentsOf: BookRecovery.url) }
                else { data = try await store.exportBook() }
                document = BookDocument(data: data)
                exportName = "Shizhang-\(recovery ? "Pre-recovery Copy" : store.isDemo ? "Sample Ledger" : "Full Ledger")-\(BookDate.key())"
                exporting = true
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RestoreBookSheet: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    let preview: BackupPreview
    @State private var confirmed = false
    @State private var working = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("About to Import") {
                    LabeledContent("Accounts", value: "\(preview.accounts)")
                    LabeledContent("Transactions", value: "\(preview.transactions)")
                    LabeledContent("Base Currency", value: preview.base)
                    Label("Format, checksum, and bookkeeping links verified", systemImage: "checkmark.shield")
                }
                Section {
                    Toggle("Replace All Data in the Current Ledger", isOn: $confirmed)
                } footer: {
                    Text("This only replaces the sample data and will not change the server ledger.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Review Ledger").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", role: .destructive) {
                        working = true
                        Task {
                            do { try await store.importBook(preview); dismiss() }
                            catch { self.error = error.localizedDescription; working = false }
                        }
                    }.disabled(!confirmed || working || store.busy)
                }
            }
            .disabled(working)
        }.interactiveDismissDisabled(working)
    }
}
