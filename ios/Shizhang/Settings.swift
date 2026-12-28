import SwiftUI

struct SettingsScreen: View {
    @EnvironmentObject private var store: BookStore
    @State private var leaving = false
    var body: some View {
        List {
            Section {
                if store.isDemo {
                    Label("Sample Ledger", systemImage: "wallet.bifold")
                } else if store.isServer {
                    Label("Server Ledger", systemImage: "server.rack")
                    if let host = store.serverHost {
                        LabeledContent("Server", value: host)
                    }
                    if let version = store.serverVersion {
                        LabeledContent("Ledger Version", value: version)
                    }
                    if !store.openTiming.isEmpty { LabeledContent("This Connection", value: store.openTiming) }
                    if !store.writeTiming.isEmpty { LabeledContent("Last Saved", value: store.writeTiming) }
                    if let timing = store.refreshTiming { LabeledContent("Last Refreshed", value: timing) }
                    if let fetched = store.fetchedAt {
                        LabeledContent("Last Checked") { Text(fetched, format: .dateTime.month().day().hour().minute().second()) }
                    }
                    Button { Task { await store.refresh() } } label: {
                        HStack {
                            Label("Check for Ledger Updates", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if store.busy { ProgressView() }
                        }
                    }.disabled(store.busy)
                }
            } footer: {
                if store.isDemo { Text("Sample changes are kept only for this session.") }
                else {
                    if let issue = store.syncIssue { Text(issue).foregroundStyle(.red) }
                    else if store.server?.supportsEvents == true {
                        Text("Syncs automatically when a change notification arrives in the foreground. Checks periodically while offline; pull down on the home screen to refresh immediately.")
                    } else { Text("Checks for updates every 5 seconds in the foreground; pull down on the home screen to refresh immediately.") }
                }
            }
            Section {
                if let session = store.server, let identity = session.identity {
                    LabeledContent("Current Account", value: identity.username)
                    if identity.admin {
                        NavigationLink {
                            AdminConsole(session: session)
                        } label: {
                            Label("Admin Console", systemImage: "person.badge.shield.checkmark")
                        }.accessibilityIdentifier("admin-console")
                    }
                    if identity.kind != "read" {
                        NavigationLink {
                            TokenSettings(session: session)
                        } label: {
                            Label("My Tokens", systemImage: "key")
                        }
                    } else if !store.previewing {
                        Label("Read-only Connection", systemImage: "eye")
                    }
                }
                Button { store.sheet = .source } label: {
                    Label("Server Connection Settings", systemImage: "server.rack")
                }.disabled(store.busy)
            }
            Section {
                Button { store.sheet = .currency } label: {
                    HStack {
                        Text("Base Currency")
                        Spacer()
                        Text(currencyName(store.book.base) + " · " + store.book.base).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { store.sheet = .rates } label: {
                    HStack {
                        Text("Exchange Rates")
                        Spacer()
                        Text("Online lookup and history").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            } footer: {
                Text("The base currency and supplementary rates are stored on this device; original entries keep their bookkeeping currency.")
            }
            .disabled(store.previewing)
            Section("Quick Entry") {
                NavigationLink(value: BookRoute.paymentMethods) {
                    Label("Payment Methods", systemImage: "creditcard")
                }.accessibilityIdentifier("payment-settings")
                Button { store.sheet = .ai } label: {
                    Label("AI API & Permissions", systemImage: "point.3.connected.trianglepath.dotted")
                }
                Button { store.sheet = .shortcuts } label: {
                    Label("Shortcuts Template", systemImage: "square.stack.3d.up")
                }
                Label("On-device recognition; uploads the original receipt image when saving", systemImage: "checkmark.shield")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            BookDataSection().disabled(store.previewing)
            Section {
                Toggle(isOn: $store.hidden) { Label("Hide Amounts", systemImage: "eye.slash") }
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            }
            Section {
                Button(store.isDemo ? "Exit Sample Ledger" : "Close Ledger", role: .destructive) { leaving = true }
                    .disabled(store.busy)
            }
        }
        .navigationTitle("Settings")
        .toolbar(.hidden, for: .tabBar)
        .confirmationDialog(store.isDemo ? "Exiting clears this session's sample changes" : "Close the current ledger", isPresented: $leaving, titleVisibility: .visible) {
            Button(store.isDemo ? "Exit Sample" : "Close and Keep Server Configuration") { store.exitBook() }
            if store.isServer {
                Button("Remove Local Connection Configuration", role: .destructive) { store.exitBook(forget: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct PaymentMethodsScreen: View {
    @EnvironmentObject private var store: BookStore
    @State private var editor = PaymentNameEditor()
    @State private var issue: String?
    @State private var pending: [String]?

    var body: some View {
        List {
            Section {
                Label(PaymentMethod.cash, systemImage: "banknote")
                ForEach(pending ?? PaymentMethod.visibleCustomNames(store.paymentMethods), id: \.self) { name in
                    Button {
                        editor.open(name)
                    } label: {
                        Label(name, systemImage: "creditcard")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Tap to rename, touch and hold to drag and reorder")
                }
                .onMove { indices, destination in
                    update { $0.move(fromOffsets: indices, toOffset: destination) }
                }
                .onDelete { indices in
                    update { $0.remove(atOffsets: indices) }
                }
                Button { editor.open() } label: {
                    Label("Add a Bank Card or Custom Method", systemImage: "plus.circle")
                }.accessibilityIdentifier("payment-add")
            } footer: {
                Text(store.paymentStatus + "Touch and hold to drag and reorder, tap to rename, swipe left to delete. Saved entries keep their original names.")
            }
        }
        .disabled(store.readOnly || store.busy)
        .navigationTitle("Payment Methods")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PaymentNameAlert(editor: $editor, issue: $issue))
        .alert("Cannot Edit Payment Method", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(issue ?? "") }
    }

    private func update(_ change: (inout [String]) -> Void) {
        guard pending == nil, !store.busy else { return }
        let original = store.paymentMethods
        var names = PaymentMethod.visibleCustomNames(original)
        change(&names)
        // List needs the new order before the drag callback returns. Keep the
        // preview local to this screen until the server confirms the edit.
        pending = names
        Task {
            defer { pending = nil }
            guard store.paymentMethods == original else { issue = "The payment methods have changed; please try again."; return }
            do { try await store.savePaymentMethods(PaymentMethod.preservingCash(in: names, original: original)) }
            catch { issue = error.localizedDescription }
        }
    }
}
