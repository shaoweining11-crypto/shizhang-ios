import SwiftUI

struct BrandLogo: View {
    let size: CGFloat
    var body: some View {
        Image("Brand").resizable().scaledToFit().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct Secrets: Decodable, Identifiable {
    var id: String { "issued" }
    let full, read, invite: String?
    let number: Int?
}

struct SecretView: View {
    let keys: Secrets
    let done: String
    let finish: () -> Void
    @State private var copied = ""

    private func secret(_ title: String, _ value: String) -> some View {
        Section(title) {
            Text(value).font(.body.monospaced()).privacySensitive()
            Button {
                UIPasteboard.general.setItems([["public.utf8-plain-text": value]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = title
            } label: {
                Label(copied == title ? "Copied" : "Copy", systemImage: copied == title ? "checkmark" : "doc.on.doc")
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Label("Shown only this once; please save it somewhere safe first. The clipboard is cleared automatically two minutes after copying.", systemImage: "lock.shield")
                    .font(.callout)
                if let value = keys.invite { secret("Invite Code #\(keys.number ?? 0) · Single Use", value) }
                if let value = keys.full { secret("Full Token · Read/Write", value) }
                if let value = keys.read { secret("Read-only Token", value) }
                Button(done, action: finish).frame(maxWidth: .infinity)
            }.navigationTitle(keys.invite == nil ? "Save Token" : "New Invite Code")
        }.interactiveDismissDisabled()
    }
}

private func timestamp(_ value: String?) -> String {
    guard let value, let date = ISO8601DateFormatter().date(from: value) else { return "None Yet" }
    return date.formatted(date: .numeric, time: .shortened)
}

struct TokenSettings: View {
    let session: ServerSession
    var target: String? = nil
    @EnvironmentObject private var store: BookStore
    @State private var kind = ""
    @State private var busy = false
    @State private var keys: Secrets?
    @State private var issue = ""

    var body: some View {
        List {
            Section {
                Button("Reset Full Token", role: .destructive) { kind = "full" }
                Button("Reset Read-only Token", role: .destructive) { kind = "read" }
            } header: {
                Text(target ?? session.identity?.username ?? "")
            } footer: {
                Text("After a reset, the corresponding old token stops working immediately. Other devices need the new token pasted in or a password login.")
            }
            if busy { ProgressView() }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        }
        .disabled(busy)
        .navigationTitle(target == nil ? "My Tokens" : "Reset Tokens")
        .navigationBarBackButtonHidden(busy)
        .confirmationDialog(kind == "full" ? "Reset the full token?" : "Reset the read-only token?",
            isPresented: Binding(get: { !kind.isEmpty }, set: { if !$0 { kind = "" } }), titleVisibility: .visible) {
            Button("Confirm Reset", role: .destructive) { rotate(kind) }
        }
        .sheet(item: $keys) { values in
            SecretView(keys: values, done: "Saved") {
                keys = nil
                if let newToken = values.full, session.identity?.kind == "full",
                   target == nil || target == session.identity?.username, store.server?.id == session.id {
                    Task {
                        do {
                            try await store.openServer(address: session.baseURL.absoluteString,
                                                       token: newToken, replacing: true)
                        } catch { store.notice = "The token has been reset; please reconnect with the new token." }
                    }
                }
            }
        }
    }

    private func rotate(_ type: String) {
        busy = true
        issue = ""
        Task {
            defer { busy = false }
            do {
                var body = ["kind": type]
                body["username"] = target
                let raw = try await session.account(target == nil ? "rotate" : "admin/rotate", body)
                keys = try JSONDecoder().decode(Secrets.self, from: raw)
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct ManagedUser: Decodable, Identifiable {
    var id: String { username }
    let username, created: String
    let active, backup, failed: String?
    let count: Int
    let enabled: Bool
}
private struct Invitation: Decodable, Identifiable {
    let id: Int
    let created, state: String
    let used_by: String?
}
private struct Dashboard: Decodable {
    let users: [ManagedUser]
    let invites: [Invitation]
}

struct AdminConsole: View {
    let session: ServerSession
    @State private var data: Dashboard?
    @State private var busy = false
    @State private var message = ""
    @State private var revoke: Int?
    @State private var code: Secrets?

    var body: some View {
        List {
            if busy { ProgressView("Processing…") }
            if !message.isEmpty { Text(message).font(.callout) }
            Section {
                Button { run("invite") } label: { Label("Generate Invite Code", systemImage: "ticket") }
                Button { run("backup") } label: { Label("Full Backup", systemImage: "externaldrive") }
            }
            if let data {
                Section("Users · \(data.users.count)") {
                    ForEach(data.users) { user in
                        NavigationLink {
                            UserControls(session: session, user: user)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(user.username).font(.headline)
                                    Spacer()
                                    Text(user.enabled ? "\(user.count)" : "Disabled · \(user.count)")
                                        .foregroundStyle(user.enabled ? Color.secondary : Color.red)
                                }
                                Text("Registered  " + timestamp(user.created))
                                Text("Active  " + timestamp(user.active))
                                Text("Backup  " + timestamp(user.backup))
                                if let failure = user.failed {
                                    Text("Backup Failed  " + timestamp(failure)).foregroundStyle(.red)
                                }
                            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                        }.accessibilityIdentifier("member-" + user.username)
                    }
                }
                Section("Invite Codes") {
                    if data.invites.isEmpty { Text("No invite codes generated yet").foregroundStyle(.secondary) }
                    ForEach(data.invites) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("#\(item.id)  " + (item.used_by.map { "Used · " + $0 } ??
                                      (item.state == "valid" ? "Available" : "Revoked")))
                                Text(timestamp(item.created)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.state == "valid" {
                                Button("Revoke", role: .destructive) { revoke = item.id }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }.navigationTitle("Admin Console")
            .disabled(busy)
            .navigationBarBackButtonHidden(busy)
            .onAppear { run("dashboard") }
            .toolbar { Button("Refresh") { run("dashboard") }.disabled(busy) }
            .confirmationDialog("Revoke invite code #\(revoke ?? 0)?",
                isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }), titleVisibility: .visible) {
                Button("Confirm Revoke", role: .destructive) { if let revoke { run("revoke", ["id": revoke]) } }
            }
            .sheet(item: $code) { issued in
                SecretView(keys: issued, done: "Saved") { code = nil; run("dashboard") }
            }
    }

    private func run(_ action: String, _ body: [String: Any] = [:]) {
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                var raw = try await session.account("admin/" + action, body)
                if action == "invite" {
                    code = try JSONDecoder().decode(Secrets.self, from: raw)
                    return
                }
                if action == "revoke" { raw = try await session.account("admin/dashboard", [:]) }
                let result = try JSONDecoder().decode(Dashboard.self, from: raw)
                data = result
                if action == "backup" {
                    message = result.users.contains { $0.failed != nil } ? "Some backups failed; please check the user list." : "All ledgers backed up."
                }
            } catch { message = error.localizedDescription }
        }
    }
}

private struct UserControls: View {
    let session: ServerSession
    let user: ManagedUser
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: BookStore
    @State private var password = ""
    @State private var busy = false
    @State private var action = ""
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                NavigationLink("View Ledger") { AdminLedger(session: session, username: user.username) }
                NavigationLink("Reset Tokens") { TokenSettings(session: session, target: user.username) }
            }
            Section {
                SecureField("New Password (at least 8 characters)", text: $password).textContentType(.newPassword)
                Button("Reset Password") { action = "password" }.disabled(password.count < 8)
            } footer: { Text("Resetting signs out that user's password login sessions. Existing full and read-only tokens can be reset separately.") }
            if user.username != session.identity?.username {
                Section {
                    Button(user.enabled ? "Disable Account" : "Enable Account", role: user.enabled ? .destructive : nil) {
                        action = user.enabled ? "disable" : "enable"
                    }
                } footer: { Text("Disabling revokes all tokens and login sessions; the ledger is kept. After enabling, the user must log in again.") }
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message) }
        }.disabled(busy).navigationTitle(user.username)
            .confirmationDialog("Confirm for " + user.username + (action == "password" ? ": reset password?" :
                action == "disable" ? ": disable account?" : ": enable account?"),
                isPresented: Binding(get: { !action.isEmpty }, set: { if !$0 { action = "" } }), titleVisibility: .visible) {
                Button("Confirm", role: .destructive) { perform(action) }
            }
    }

    private func perform(_ operation: String) {
        busy = true
        Task {
            defer { busy = false }
            do {
                var body = ["username": user.username]
                if operation == "password" { body["password"] = password }
                _ = try await session.account("admin/" + operation, body)
                password = ""
                if operation != "password" { dismiss() }
                else if session.identity?.username == user.username && session.identity?.kind == "session" {
                    if store.server?.id == session.id { store.exitBook(forget: true) }
                } else { message = "Password has been reset." }
            } catch { message = error.localizedDescription }
        }
    }
}

private struct AdminLedger: View {
    let session: ServerSession
    let username: String
    @State private var rows: [LedgerRow]?
    @State private var issue = ""
    @State private var search = ""
    private let types = ["expense": "Expense", "income": "Income", "refund": "Refund",
                         "transfer": "Transfer", "adjustment": "Balance Adjustment"]

    var body: some View {
        List {
            if let rows {
                if rows.isEmpty { Text("No Transactions") }
                ForEach(rows.filter { search.isEmpty || [$0.displayName, $0.date, $0.note, $0.category]
                    .joined().localizedCaseInsensitiveContains(search) }) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.displayName).font(.headline)
                            Spacer()
                            Text(row.amount + " " + row.currency).monospacedDigit()
                        }
                        Text([row.date, types[row.kind] ?? row.kind, row.category, row.account_name].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        if !row.payment.name.isEmpty { Label(row.payment.name, systemImage: "creditcard").font(.subheadline) }
                        if !row.payment.note.isEmpty { Text(row.payment.note).font(.subheadline) }
                    }
                }
            } else if issue.isEmpty { ProgressView() }
            else { Text(issue).foregroundStyle(.red) }
        }
        .navigationTitle(username + " · Read-only")
        .searchable(text: $search, prompt: "Date, merchant, category, or note")
        .task {
            do {
                let raw = try await session.account("admin/ledger", ["username": username])
                rows = try await Task.detached {
                    try DriveCodec(data: raw).state(month: BookDate.currentMonth).rows.sorted { $0.date > $1.date }
                }.value
            } catch { issue = error.localizedDescription }
        }
    }
}
