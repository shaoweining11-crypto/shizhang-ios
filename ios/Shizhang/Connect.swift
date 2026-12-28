import SwiftUI

struct ConnectScreen: View {
    @EnvironmentObject private var store: BookStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    var inSettings = false
    @State private var address: String = {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-test-account-ui") { return "http://127.0.0.1:18897" }
        #endif
        return ServerSession.savedAddress
    }()
    @State private var token = ""
    @State private var serverError: String?

    @State private var mode = 0
    @State private var username = ""
    @State private var password = ""
    @State private var invite = ""
    @State private var working = false
    @State private var issued: Secrets?

    private var canReuseToken: Bool {
        address.trimmingCharacters(in: .whitespacesAndNewlines) == ServerSession.savedAddress &&
            ServerSession.savedToken != nil
    }
    private var tokenLengthHint: String? {
        let cleaned = ServerSession.normalizeToken(token)
        guard !cleaned.isEmpty, cleaned.count != ServerSession.expectedTokenLength else { return nil }
        return "Currently \(cleaned.count) characters; expected \(ServerSession.expectedTokenLength) (it may not have been pasted in full)"
    }

    var body: some View {
        if inSettings {
            NavigationStack {
                scrollContent
                    .navigationTitle("Server Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { dismiss() }.disabled(store.busy || working)
                        }
                    }
            }
            .interactiveDismissDisabled(store.busy || working)
        } else {
            scrollContent
        }
    }

    private var scrollContent: some View {
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !inSettings {
                        Spacer(minLength: 36)
                        VStack(alignment: .leading, spacing: 12) {
                            BrandLogo(size: 76).padding(.bottom, 6)
                            Text("Shizhang").font(.system(size: 42, weight: .bold))
                            Text("Connect to your personal ledger.")
                                .font(.headline.weight(.regular)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 18)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Server Ledger", systemImage: "server.rack").font(.headline)
                        Text("Entries and deletions are written straight back to the server. After a successful connection, the app opens your ledger automatically next time.")
                            .font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
                        TextField("Server Address", text: $address)
                            .textFieldStyle(.roundedBorder).keyboardType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Picker("Connection Method", selection: $mode) {
                            Text("Token").tag(0)
                            Text("Log In").tag(1)
                            Text("Register with Invite Code").tag(2)
                        }.pickerStyle(.segmented).onChange(of: mode) { _, _ in serverError = nil }
                        if mode == 0 {
                            SecureField(canReuseToken ? "Token saved; leave empty to keep it" : "Server Token (43 characters)", text: $token)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onChange(of: token) { _, next in
                                    let cleaned = ServerSession.normalizeToken(next)
                                    if cleaned != next { token = cleaned }
                                }
                            if let tokenLengthHint {
                                Label(tokenLengthHint, systemImage: "exclamationmark.circle")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        } else {
                            Group {
                                TextField("Username", text: $username).textContentType(.username)
                                SecureField("Password (at least 8 characters)", text: $password)
                                    .textContentType(mode == 2 ? .newPassword : .password)
                                if mode == 2 {
                                    TextField("One-time Invite Code", text: $invite)
                                    Text("Usernames may use 3–32 letters, digits, or underscores.").font(.caption).foregroundStyle(.secondary)
                                }
                            }.textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                        }
                        if let displayError = serverError ?? (!inSettings ? store.startupError : nil) {
                            Text(displayError).font(.subheadline).foregroundStyle(.red)
                        }
                        Button {
                            if mode == 0 { connectServer() } else { authenticate() }
                        } label: {
                            HStack {
                                if store.busy || working { ProgressView().tint(.white) }
                                Text(mode == 2 ? "Register and Create Ledger" : mode == 1 ? "Log In to Ledger" : inSettings && store.isServer ? "Save and Reconnect to Server" : "Connect to Server Ledger")
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .glassAction(prominent: true).controlSize(.large).buttonBorderShape(.capsule)
                    }
                    .padding(21).frame(maxWidth: .infinity, alignment: .leading)
                    .glassPanel(radius: 25)
                    .disabled(store.busy || working)

                    Text("The token is stored in this device's Keychain. Changing the server address requires entering it again.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 25).padding(.vertical, inSettings ? 18 : 0).padding(.bottom, 24)
                .frame(maxWidth: 480, minHeight: inSettings ? nil : space.size.height)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(item: $issued) { keys in
            SecretView(keys: keys, done: "Saved; opening ledger") {
                token = keys.full ?? ""
                mode = 0
                issued = nil
                connectServer()
            }
        }
        .background {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                Image("Crystal").resizable().scaledToFill()
                    .opacity(scheme == .dark ? 0.2 : 0.65)
            }.ignoresSafeArea()
        }
    }

    private func authenticate() {
        working = true
        serverError = nil
        Task {
            defer { working = false }
            do {
                var fields = ["username": username.trimmingCharacters(in: .whitespacesAndNewlines),
                              "password": password]
                if mode == 2 { fields["invite"] = invite.trimmingCharacters(in: .whitespacesAndNewlines) }
                let data = try await ServerSession.accountRequest(address: address,
                    action: mode == 2 ? "register" : "login", body: fields)
                password = ""
                if mode == 2 {
                    invite = ""
                    issued = try JSONDecoder().decode(Secrets.self, from: data)
                } else {
                    struct Login: Decodable { let session: String }
                    let key = try JSONDecoder().decode(Login.self, from: data).session
                    try await store.openServer(address: address, token: key, replacing: inSettings)
                    if inSettings { dismiss() }
                }
            } catch { serverError = error.localizedDescription }
        }
    }

    private func connectServer() {
        serverError = nil
        let cleaned = ServerSession.normalizeToken(token)
        let target = address
        let reuse = cleaned.isEmpty && canReuseToken
        let credential = reuse ? (ServerSession.savedToken ?? "") : cleaned
        Task {
            do {
                try await store.openServer(address: target, token: credential, replacing: inSettings)
                if inSettings { dismiss() }
            } catch { self.serverError = error.localizedDescription }
        }
    }
}

struct AutoConnectingScreen: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 18) {
            BrandLogo(size: 88)
            Text("Shizhang").font(.system(size: 32, weight: .bold))
            ProgressView().controlSize(.regular).padding(.top, 6)
            Text("Connecting to the server ledger…").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                Image("Crystal").resizable().scaledToFill()
                    .opacity(scheme == .dark ? 0.2 : 0.65)
            }.ignoresSafeArea()
        }
    }
}
