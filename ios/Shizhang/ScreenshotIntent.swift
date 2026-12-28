import AppIntents
import SwiftUI

struct RecognizeScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "Recognize Screenshot Entry"
    static var description = IntentDescription("Recognize a payment screenshot on device; the original image is saved to the connected server when posting.")
    static var openAppWhenRun = true

    @Parameter(title: "Payment Screenshot") var screenshot: IntentFile
    @Parameter(title: "Account Name", description: "Exactly the same as the account name in Shizhang; leave empty to open a draft.") var accountName: String?
    @Parameter(title: "Auto-post Clear Bills", default: false) var automatically: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Recognize \(\.$screenshot) as a bill") {
            \.$accountName
            \.$automatically
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await BookStore.shared.receiveScreenshot(screenshot.data, accountName: accountName, automatically: automatically)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct OpenEntryIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Entry"
    static var description = IntentDescription("Open Shizhang's amount keypad.")
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        let store = BookStore.shared
        guard !store.busy, store.sheet == nil else { throw BookError("Please finish the current edit first.") }
        if !store.active {
            if let saved = ServerSession.savedConnection {
                try await store.openServer(address: saved.address, token: saved.token, restoring: true)
            } else { throw BookError("Please connect the server ledger first.") }
        }
        store.newEntry()
        return .result()
    }
}

struct ShizhangShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenEntryIntent(), phrases: ["Add an entry with \(.applicationName)"], shortTitle: "Add Entry", systemImageName: "plus.circle")
        AppShortcut(intent: RecognizeScreenshotIntent(), phrases: ["Recognize a screenshot with \(.applicationName)"], shortTitle: "Screenshot Bookkeeping", systemImageName: "viewfinder")
    }
}

struct ShortcutGuide: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("After Paying, Post in One Tap", systemImage: "square.stack.3d.up.fill").font(.headline)
                    Text("Create a new shortcut named \"Screenshot Bookkeeping\" in Shortcuts and add the two actions below in order.")
                }
                Section("1 · Take a Screenshot") {
                    Text("Search for the system action \"Take Screenshot\" and add it. Stay on the payment details page when running.")
                }
                Section("2 · Recognize Screenshot Entry") {
                    Text("Search for \"Shizhang\" and choose \"Recognize Screenshot Entry\".")
                    LabeledContent("Payment Screenshot", value: "The screenshot from the previous step")
                    LabeledContent("Account Name", value: "Enter the full account name from Shizhang")
                    LabeledContent("Auto-post Clear Bills", value: "Enable as needed")
                }
                Section("Or Share from Photos") {
                    Text("Create a new shortcut, turn on \"Show in Share Sheet\", and set the input type to \"Images\". Add \"Recognize Screenshot Entry\" and set the payment screenshot to \"Shortcut Input\".")
                }
                Section {
                    Text("Bind the shortcut to the Action Button or to \"Accessibility → Touch → Back Tap\". Running it opens Shizhang. Ambiguous results stay in a draft, and running the same screenshot again prompts a check.")
                    Text("Recognition happens on device; when saving, the original receipt image is uploaded to the ledger server. Only clear expenses can be auto-posted; please review everything else manually.")
                }
            }
            .navigationTitle("Shortcuts Template").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
