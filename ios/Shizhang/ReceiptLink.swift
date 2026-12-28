import SwiftUI

struct ReceiptLink: View {
    @EnvironmentObject private var store: BookStore
    let row: LedgerRow
    @State private var entry: ServerSession.IndexEntry?
    @State private var showing = false
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let entry, let count = entry.receipt_count, count > 0,
               case .text(let sid) = entry.sid, let session = store.server {
                Button { showing = true } label: {
                    Label("View Receipt Screenshot", systemImage: "photo.on.rectangle").frame(minHeight: 44)
                }
                .sheet(isPresented: $showing) {
                    ReceiptViewer(session: session, sid: sid, count: count)
                }
            } else if failed {
                Button("Failed to read the receipt index; tap to retry") { retry += 1 }
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: retry) {
            failed = false
            do { entry = try await store.receiptEntry(row) }
            catch { failed = !Task.isCancelled }
        }
    }
}

private struct ReceiptViewer: View {
    @Environment(\.dismiss) private var dismiss
    let session: ServerSession
    let sid: String
    let count: Int
    @State private var number = 0
    @State private var image: Image?
    @State private var failed = false
    @State private var zoom = false
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { geometry in
                        ScrollView([.horizontal, .vertical]) {
                            let factor: CGFloat = zoom ? 2.5 : 1
                            image.resizable().scaledToFit()
                                .frame(width: geometry.size.width * factor, height: geometry.size.height * factor)
                                .onTapGesture(count: 2) { zoom.toggle() }
                        }
                    }
                } else if failed {
                    Button("Cannot open the original image; retry") { retry += 1 }
                } else {
                    ProgressView("Loading Original Image…")
                }
            }
            .navigationTitle(count > 1 ? "Receipt Screenshot \(number + 1)/\(count)" : "Receipt Screenshot")
            .toolbar {
                if count > 1 {
                    ToolbarItemGroup(placement: .automatic) {
                        Button("Previous", systemImage: "chevron.left") { number -= 1 }.disabled(number == 0)
                        Button("Next", systemImage: "chevron.right") { number += 1 }.disabled(number == count - 1)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(zoom ? "Zoom Out" : "Zoom In", systemImage: zoom ? "minus.magnifyingglass" : "plus.magnifyingglass") { zoom.toggle() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: [number, retry]) {
                image = nil
                failed = false
                zoom = false
                do {
                    let data = try await session.receiptImage(sid: sid, number: number)
                    try Task.checkCancellation()
                    #if os(iOS)
                    image = UIImage(data: data).map { Image(uiImage: $0) }
                    #else
                    image = NSImage(data: data).map { Image(nsImage: $0) }
                    #endif
                    failed = image == nil
                } catch { failed = !Task.isCancelled }
            }
        }
        .privacySensitive()
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 490, minHeight: 480, idealHeight: 680)
        #endif
    }
}
