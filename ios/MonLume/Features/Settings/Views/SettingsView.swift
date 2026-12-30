import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(SessionCoordinator.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @State private var confirmDelete = false
    @State private var exportURL: URL?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { AboutView() } label: {
                        HStack(spacing: 12) {
                            Image("BrandIcon").resizable().scaledToFit().frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Brand.name).font(.headline)
                                Text(Brand.tagline).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                }
                Section("Appearance") {
                    Picker("Theme", selection: Binding(get: { store.prefs.appearance }, set: { var p = store.prefs; p.appearance = $0; store.setPrefs(p) })) {
                        ForEach(AppearanceChoice.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Hide balances", isOn: Binding(get: { store.prefs.hideBalances }, set: { var p = store.prefs; p.hideBalances = $0; store.setPrefs(p) }))
                }
                Section("Data") {
                    LabeledContent("Mode", value: store.isDemo ? "Demo data" : "Your data")
                    LabeledContent("Currency", value: "INR (₹)")
                    LabeledContent("Storage", value: "This device only")
                    if let url = exportURL {
                        ShareLink("Share export file", item: url)
                        Button("Discard export file", role: .destructive) { discardExport() }
                    } else {
                        Button("Prepare export as JSON") { prepareExport() }
                    }
                    if let exportError { Text(exportError).font(.footnote).foregroundStyle(Theme.negative) }
                    Button("Reset demo data", role: .destructive) { confirmReset = true }
                    Button("Delete all data", role: .destructive) { confirmDelete = true }
                }
                Section("Cloud sync") { CloudSyncSection() }
                Section("Security") {
                    LabeledContent("Encrypted vault", value: vaultStatus)
                    if session.phase == .unlocked {
                        Button("Lock now") { Task { await session.lock(); dismiss() } }
                    }
                    if !AppConfig.realDataEntryEnabled && !session.usesVault {
                        Text("Real data entry is off until the vault recovery policy is approved. Demo data is fictional.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    if let e = store.saveError { Text(e).font(.footnote).foregroundStyle(Theme.negative) }
                }
                Section("Privacy") {
                    Text("MonLume works offline. No account, no cloud sync, and no bank connection is configured. Nothing leaves this device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("AI assistant", value: "Local demo assistant")
                }
                #if DEBUG
                Section("Developer") {
                    NavigationLink("Local backend (synthetic data)") { BackendIntegrationDebugView() }
                }
                #endif
                Section("Planned") {
                    Text("PDF statement import, CSV import, reminders and cloud sync are not built yet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { discardExport(); dismiss() } } }
            .onDisappear { discardExport() }
            .confirmationDialog("Replace all data with the original demo data?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset demo data", role: .destructive) { store.resetDemo() }
            }
            .confirmationDialog("Delete everything stored on this device?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete all data", role: .destructive) { dismiss(); store.deleteAllData() }
            }
        }
    }

    /// Writes the export only when asked, with Data Protection, and removes it when the sheet closes.
    private var vaultStatus: String {
        switch session.phase {
        case .plain: AppConfig.realDataEntryEnabled ? "Not set up" : "Off (demo only)"
        case .needsSetup: "Not set up"
        case .locked: "Locked"
        case .unlocking: "Unlocking"
        case .unlocked: "Unlocked"
        case .unavailable: "Unavailable"
        case .keyMissing: "Key missing"
        case .failed: "Needs attention"
        }
    }

    private func prepareExport() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try enc.encode(store.data)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("monlume-export-\(UUID().uuidString).json")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            exportURL = url; exportError = nil
        } catch { exportError = "The export file couldn't be created." }
    }

    private func discardExport() {
        if let url = exportURL { try? FileManager.default.removeItem(at: url) }
        exportURL = nil
    }
}
