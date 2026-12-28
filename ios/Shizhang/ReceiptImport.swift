import SwiftUI
import PhotosUI

struct ReceiptImportSheet: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.dismiss) private var dismiss
    @State private var photo: PhotosPickerItem?
    @State private var accountID: Int
    @State private var automatic = false
    @State private var recognizing = false
    @State private var error: String?
    let accept: (ReceiptDraft, Int, Bool) -> Void

    init(accountID: Int, accept: @escaping (ReceiptDraft, Int, Bool) -> Void) {
        _accountID = State(initialValue: accountID)
        self.accept = accept
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "viewfinder").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
                        Text("Turn a Screenshot into an Entry").font(.title2.bold())
                        Text("Choose a payment details screenshot from WeChat, Alipay, or a bank card. The amount, merchant, and date are recognized on your phone.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 20)
                    if !store.isServer {
                        Picker("Post to Account", selection: $accountID) {
                            ForEach(store.book.accounts) { Text("\($0.name) · \($0.currency)").tag($0.id) }
                        }
                    }
                    Toggle("Auto-post Clear Bills", isOn: $automatic)
                } footer: {
                    Text("Auto-posting applies only to expenses with a clear amount, currency, date, merchant, and payment status. Anything else fills a draft first; possible duplicates need checking.")
                }
                Section {
                    PhotosPicker(selection: $photo, matching: .images) {
                        HStack {
                            Label(recognizing ? "Recognizing…" : "Choose Payment Screenshot", systemImage: "photo.on.rectangle")
                            Spacer()
                            if recognizing { ProgressView() }
                        }.frame(minHeight: 44)
                    }.disabled(recognizing)
                } footer: {
                    Text("Apple Vision recognizes on device. When saving to the server ledger, the original image is uploaded with the entry and can be viewed later in the entry details.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .disabled(recognizing)
            .navigationTitle("Screenshot Bookkeeping").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(recognizing) } }
        }
        .interactiveDismissDisabled(recognizing)
        .task(id: photo) {
            guard let photo else { return }
            recognizing = true
            defer { recognizing = false }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw BookError("The image has not downloaded; please download it in Photos and retry.") }
                let draft = try await ReceiptRecognizer.recognize(data, today: BookDate.key())
                try Task.checkCancellation()
                accept(draft, accountID, automatic)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct ReceiptReview: View {
    let receipt: ReceiptDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The original receipt image is saved together with the entry.").font(.caption).foregroundStyle(.secondary)
            Label(receipt.canAutoSave ? "Recognized on Device" : "Recognition Complete; Please Review", systemImage: "checkmark.viewfinder")
                .font(.subheadline.weight(.semibold))
            ForEach(receipt.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            DisclosureGroup("View Recognized Text") {
                Text(receipt.evidence).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 20))
    }
}
