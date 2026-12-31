import SwiftUI

@main
struct MonLumeApp: App {
    @State private var container = AppContainer.live()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            AppRoot()
                .environment(container.store)
                .environment(container.session)
                .environment(container.importer)
                .environment(container.gmail)
                .environment(\.syncService, container.sync)
                .tint(Theme.accent)
                .preferredColorScheme(scheme)
                .overlay { if container.session.shielded { PrivacyShield() } }
                .task { await container.session.start() }
                .onChange(of: scenePhase, initial: true) { _, new in Task { await container.session.scenePhaseChanged(new) }; if new != .active { container.sync?.cancel() }; if new == .background { container.importer.discard(); container.gmail.leave() } }
                .onOpenURL { url in Task { await container.importer.receive(url, unlocked: container.session.phase == .unlocked) } }
                .onChange(of: container.session.phase) { _, new in if new == .unlocked { container.sync?.syncNow(); Task { await container.importer.resumePending(); await container.gmail.removeStrayAccess() } } else if new == .locked { container.gmail.clear() } }
                .onChange(of: container.store.hasOnboarded) { _, on in if !on { Task { await container.gmail.removeStrayAccess() } } }
        }
    }

    private var scheme: ColorScheme? {
        switch container.store.prefs.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct AppRoot: View {
    @Environment(AppStore.self) private var store
    @Environment(SessionCoordinator.self) private var session

    var body: some View {
        if let failure = store.storeFailure {
            // Locked vault, missing key, or unreadable data: never fall through to a fresh-looking app.
            if failure.kind == .locked || failure.kind == .keyMissing || session.phase == .unlocking { LockView() }
            else { StoreRecoveryView() }
        } else if store.hasOnboarded && !store.isDemo && (session.phase == .needsSetup || session.phase == .unlocking) {
            VaultSetupView()
        } else if store.hasOnboarded {
            MainTabs()
        } else {
            WelcomeView()
        }
    }
}

struct MainTabs: View {
    @State private var router = AppRouter()
    @Environment(StatementImporter.self) private var importer

    var body: some View {
        TabView(selection: $router.tab) {
            NavigationStack { HomeView() }
                .tabItem { Label("Home", systemImage: "house") }.tag(AppTab.home)
            NavigationStack { CardsView() }
                .tabItem { Label("Cards", systemImage: "creditcard") }.tag(AppTab.cards)
            NavigationStack { WealthView() }
                .tabItem { Label("Wealth", systemImage: "chart.pie") }.tag(AppTab.wealth)
            NavigationStack { PlanView() }
                .tabItem { Label("Plan", systemImage: "calendar") }.tag(AppTab.plan)
            NavigationStack { FinAIView() }
                .tabItem { Label("Fin AI", systemImage: "sparkles") }.tag(AppTab.ai)
        }
        .environment(router)
        .modifier(AdaptiveTabs())
        .sheet(isPresented: Binding { importer.isPresented && !importer.insideSettings } set: { if !$0 { importer.isPresented = false } }) { ImportSheet() }
    }
}

/// Adaptive sidebar/tab bar on iPadOS 18+; standard tab bar on iOS 17.
struct AdaptiveTabs: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.tabViewStyle(.sidebarAdaptable) } else { content }
    }
}

/// Shared overflow menu: settings, appearance, privacy, export, help.
struct OverflowMenu: ToolbarContent {
    @Binding var showSettings: Bool
    @Environment(AppStore.self) private var store
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { DemoBanner() }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { var p = store.prefs; p.hideBalances.toggle(); store.setPrefs(p) } label: {
                    Label(store.prefs.hideBalances ? "Show balances" : "Hide balances", systemImage: store.prefs.hideBalances ? "eye" : "eye.slash")
                }
                Button { showSettings = true } label: { Label("Settings and privacy", systemImage: "gearshape") }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }
}
