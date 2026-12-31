import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(SessionCoordinator.self) private var session
    @Environment(StatementImporter.self) private var importer
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @State private var confirmDelete = false
    @State private var exportURL: URL?
    @State private var cloudExportURL: URL?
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
                    LabeledContent("Storage", value: syncing ? "This device and cloud" : "This device only")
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
                Section("Statements and accounts") { NavigationLink("Data sources") { DataSourcesView() }; NavigationLink("Backup") { BackupView() } }
                Section("Cloud sync") { CloudSyncSection(exportURL: $cloudExportURL) }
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
                    Text(PrivacySummary.text(syncing: syncing, gmail: store.mail != nil))
                        .font(.footnote).foregroundStyle(.secondary)
                    LabeledContent("AI assistant", value: "Local demo assistant")
                }
                #if DEBUG
                Section("Developer") {
                    NavigationLink("Local backend (synthetic data)") { BackendIntegrationDebugView() }
                }
                #endif
                Section("Planned") {
                    Text("Reminders and automatic bank connections are not built yet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { discardExport(); dismiss() } } }
            .onDisappear { discardExport(); ExportFile.discard(cloudExportURL); cloudExportURL = nil }
            .confirmationDialog("Replace all data with the original demo data?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset demo data", role: .destructive) { store.resetDemo() }
            }
            .confirmationDialog("Delete everything stored on this device?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete all data", role: .destructive) { dismiss(); store.deleteAllData() }
            }
        }
        // On the stack itself, so it shows from any page inside it.
        .sheet(isPresented: Binding { importer.isPresented && importer.insideSettings } set: { if !$0 { importer.isPresented = false } }) { ImportSheet() }
    }

    private var syncing: Bool { store.sync?.enabled == true }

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

    /// Writes the export only when asked, with Data Protection, and removes it when the sheet closes.
    private func prepareExport() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try enc.encode(store.data)
            exportURL = try ExportFile.write(data, prefix: "monlume-export"); exportError = nil
        } catch { exportError = "The export file couldn't be created." }
    }

    private func discardExport() {
        ExportFile.discard(exportURL)
        exportURL = nil
    }
}

/// One place that says where data goes, so it can't fall behind what is switched on.
enum PrivacySummary {
    static func text(syncing: Bool, gmail: Bool) -> String {
        let cloud = syncing ? "Cloud sync is on: your records are also stored on MonLume's servers, where the service can read them."
                            : "Cloud sync is off, so your records stay on this device."
        let mail = gmail ? " Gmail is connected: this device asks Google for statement emails directly. What you import from them stays on this device." : ""
        return cloud + mail + " No bank connection is configured." + (syncing || gmail ? "" : " Nothing leaves this device.")
    }
}
