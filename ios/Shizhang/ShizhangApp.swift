import SwiftUI

@main
struct ShizhangApp: App {
    @StateObject private var store = BookStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if store.active {
                    BookRoot()
                } else if store.autoConnecting || store.shouldAutoConnect {
                    AutoConnectingScreen()
                        .task { await store.attemptAutoConnect() }
                } else { ConnectScreen() }
            }
            .environmentObject(store)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .onChange(of: phase) { _, next in store.sceneChanged(next) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                store.updateCalendarDay()
            }
            .alert("Shizhang", isPresented: Binding(get: { store.notice != nil && store.sheet == nil },
                                                 set: { if !$0 { store.notice = nil } })) {
                Button("OK") { store.notice = nil }
            } message: { Text(store.notice ?? "") }
            .background(PrivacyCurtain(covered: phase != .active && !store.isDemo))
            #if DEBUG
            .preferredColorScheme(store.isDemo && ProcessInfo.processInfo.arguments.contains("-demo-dark") ? .dark : nil)
            #endif
        }
    }
}

// Cover the entire UIWindow, including any presented editor, during task switching.
private struct PrivacyCurtain: UIViewRepresentable {
    let covered: Bool
    final class Anchor: UIView {
        let curtain = UIView()
        var covered = false { didSet { update() } }
        override func didMoveToWindow() { super.didMoveToWindow(); update() }
        func update() {
            guard let window, covered else { curtain.removeFromSuperview(); return }
            curtain.backgroundColor = .systemBackground
            curtain.frame = window.bounds
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(curtain)
        }
    }
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) { view.covered = covered }
}

struct BookRoot: View {
    @State private var keyboardVisible = false
    @State private var homeSearch = HomeSearch.idle
    @EnvironmentObject private var store: BookStore

    var body: some View {
        TabView(selection: $store.tab) {
            page(.wallet, path: $store.walletPath) { WalletScreen(search: $homeSearch) }
            page(.stats, path: $store.statsPath) { StatisticsScreen() }
            NavigationStack {
                LedgerScreen().safeAreaPadding(.bottom, bottomInset)
            }
                .id(store.server?.id)
                .toolbar(.hidden, for: .tabBar)
                .tabItem { Label(BookTab.ledger.rawValue, systemImage: BookTab.ledger.icon) }
                .tag(BookTab.ledger)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = store.budgetNotice, !store.hidden {
                    Label(message, systemImage: "bell.badge").font(.subheadline)
                        .padding(10).glassPanel(radius: 16).allowsHitTesting(false)
                        .task(id: message) {
                            try? await Task.sleep(for: .seconds(5))
                            if !Task.isCancelled && store.budgetNotice == message { store.budgetNotice = nil }
                        }
                }
                if let saved = store.previewDate {
                Button { Task { await store.refresh() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: store.syncIssue == nil ? "arrow.triangle.2.circlepath" : "icloud.slash")
                        Text("Read-only Snapshot")
                        Text(saved, format: .dateTime.month().day().hour().minute())
                        Text(store.syncIssue == nil ? "Verifying…" : "Tap to Retry")
                    }
                    .font(.caption).padding(.vertical, 6).frame(maxWidth: .infinity)
                    .background(.thinMaterial)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("snapshot-status")
            }
        }
        .overlay(alignment: .bottom) {
            if !keyboardVisible { BookBar() }
        }
        .allowsHitTesting(homeSearch != .typing)
        .accessibilityHidden(homeSearch == .typing)
        .overlay {
            if homeSearch == .typing { HomeSearchPrompt(search: $homeSearch) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .task(id: store.monitorKey) { await store.monitorServer() }
        .sheet(item: $store.sheet) { sheet in
            Group {
                switch sheet {
                case .entry: TransactionEditor()
                case .edit(let row): TransactionEditor(existing: row)
                case .account: AccountEditor()
                case .detail(let row): LedgerDetail(row: row)
                case .currency: BaseCurrencySheet(current: store.book.base)
                case .rates: RateNavigation()
                case .shortcuts: ShortcutGuide()
                case .ai: AISettingsSheet()
                case .source: ConnectScreen(inSettings: true)
                }
            }
            .privacySensitive()
        }
    }

    // TabView can consume an outer safe-area inset. Reserve the bar's height
    // inside each screen so the final row scrolls above the floating controls.
    private var bottomInset: CGFloat { keyboardVisible ? 0 : BookBar.height }

    private func page<Content: View>(_ tab: BookTab, path: Binding<[BookRoute]>,
                                     @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: path) {
            content()
                .safeAreaPadding(.bottom, bottomInset)
                .navigationDestination(for: BookRoute.self) { route in
                    switch route {
                    case .ledger(let scope): LedgerScreen(scope: scope).safeAreaPadding(.bottom, bottomInset)
                    case .settings: SettingsScreen().safeAreaPadding(.bottom, bottomInset)
                    case .paymentMethods: PaymentMethodsScreen().safeAreaPadding(.bottom, bottomInset)
                    case .books: BooksScreen().safeAreaPadding(.bottom, bottomInset)
                    }
                }
        }
        .toolbar(.hidden, for: .tabBar)
        .tabItem { Label(tab.rawValue, systemImage: tab.icon) }
        .tag(tab)
    }
}

private struct BookBar: View {
    static let entrySize: CGFloat = 68
    static let verticalPadding: CGFloat = 6
    static let height = entrySize + 2 * verticalPadding

    @EnvironmentObject private var store: BookStore

    var body: some View {
        HStack(spacing: 14) {
            if #available(iOS 26, *) {
                // Account for the floating bar's outer margins, keeping its
                // visible capsule centered alongside the separate entry button.
                SystemBookTabs(store: store, selection: store.tab)
                    .padding(.horizontal, -20)
                    .frame(maxWidth: 248).frame(height: 62)
                    .offset(y: 10)
            } else {
                SystemBookTabs(store: store, selection: store.tab)
                    .frame(maxWidth: 248).frame(height: 49)
            }
            NewEntryButton()
        }
        .padding(.horizontal, 14).padding(.vertical, Self.verticalPadding)
    }
}

// The native tab bar owns the glass, tracking gesture and selection animation.
// Keep the entry action separate so it never becomes a navigation destination.
private struct SystemBookTabs: UIViewRepresentable {
    let store: BookStore
    let selection: BookTab

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> UITabBar {
        let bar = UITabBar()
        bar.items = BookTab.allCases.enumerated().map { index, tab in
            UITabBarItem(title: tab.rawValue, image: UIImage(systemName: tab.icon), tag: index)
        }
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UITabBar, context: Context) {
        guard let index = BookTab.allCases.firstIndex(of: selection),
              bar.selectedItem?.tag != index else { return }
        bar.selectedItem = bar.items?[index]
    }

    @MainActor final class Coordinator: NSObject, UITabBarDelegate {
        let store: BookStore
        init(store: BookStore) { self.store = store }

        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            let tab = BookTab.allCases[item.tag]
            if store.tab != tab {
                store.tab = tab
            } else if tab == .wallet {
                store.walletPath = []
            } else if tab == .stats {
                store.statsPath = []
            }
        }
    }
}

private struct NewEntryButton: View {
    @EnvironmentObject private var store: BookStore

    var body: some View {
        Button { store.newEntry() } label: {
            Image(systemName: "plus")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: BookBar.entrySize, height: BookBar.entrySize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(EntryGlass())
        .disabled(store.busy || store.previewing)
        .accessibilityLabel(!store.isServer && store.book.accounts.isEmpty ? "New Account" : "Add Entry")
        .accessibilityIdentifier("new-entry")
    }
}

private struct EntryGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.clear.tint(.black.opacity(0.82)).interactive(), in: Circle())
        } else {
            content.background(.black, in: Circle())
        }
    }
}
