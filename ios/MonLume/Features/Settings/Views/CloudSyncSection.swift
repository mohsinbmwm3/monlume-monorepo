import SwiftUI

/// Settings → Cloud sync. Everything is opt-in; the app works fully without it.
struct CloudSyncSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.syncService) private var sync
    @State private var showConsent = false
    @State private var acknowledged = false
    @State private var confirmWipe = false
    @State private var confirmDelete = false
    @State private var errorText: String?

    var body: some View {
        if let sync {
            content(sync)
                .sheet(isPresented: $showConsent) { Consent(sync: sync, acknowledged: $acknowledged) { showConsent = false } }
        } else {
            Text("Cloud sync isn't available in this build yet. Your data stays on this device.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder private func content(_ sync: SyncService) -> some View {
        if store.isDemo {
            Text("Demo data is fictional and is never uploaded. Add your own data to use cloud sync.").font(.footnote).foregroundStyle(Theme.secondaryText)
        } else {
            switch sync.phase {
            case .off:
                Text("Sync is off. MonLume works fully offline. Turning sync on stores your records on MonLume's servers, where they are readable by the service (not end-to-end encrypted).")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Turn on cloud sync…") { acknowledged = false; showConsent = true }
            case .needsUploadDecision:
                Text("Sync is on. Choose what to do with the data already on this device. Nothing is uploaded until you decide.").font(.footnote)
                Button("Upload the data on this device") { sync.approveInitialUpload(true); sync.syncNow() }
                Button("Download only, keep my local data private") { sync.approveInitialUpload(false); sync.syncNow() }
            default:
                status(sync)
            }
            if let errorText { Text(errorText).font(.footnote).foregroundStyle(Theme.negative) }
        }
    }

    @ViewBuilder private func status(_ sync: SyncService) -> some View {
        let m = sync.meta
        LabeledContent("Status", value: label(sync.phase))
        if let p = sync.progress { Text(p).font(.footnote).foregroundStyle(Theme.secondaryText) }
        LabeledContent("Waiting to upload", value: "\(m?.pendingCount ?? 0)")
        if let last = m?.lastSyncAt { LabeledContent("Last synced", value: last.formatted(date: .abbreviated, time: .shortened)) }
        if let e = m?.lastError { Text(e).font(.footnote).foregroundStyle(Theme.negative) }
        if let rejected = m?.rejected, !rejected.isEmpty {
            Text("\(rejected.count) change(s) were rejected by the server and won't be retried: \(Set(rejected.compactMap(\.rejectedCode)).sorted().joined(separator: ", ")).")
                .font(.footnote).foregroundStyle(Theme.warning)
        }
        Button(sync.isBusy ? "Syncing…" : "Sync now") { sync.syncNow() }.disabled(sync.isBusy)
        if sync.isBusy { Button("Cancel", role: .destructive) { sync.cancel() } }
        ForEach(m?.conflicts ?? []) { c in conflictRow(sync, c) }
        Button("Turn off cloud sync") { run { try await sync.withdrawConsent() } }
        Button("Delete my cloud copy…", role: .destructive) { confirmWipe = true }
        Button("Delete my account…", role: .destructive) { confirmDelete = true }
            .confirmationDialog("Delete the copy of your data stored in the cloud?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Delete cloud copy", role: .destructive) { run { try await sync.wipeCloud() } }
            } message: { Text("Your data on this device is not affected. You may be asked to sign in again.") }
            .confirmationDialog("Delete your MonLume account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) { run { try await sync.deleteAccount() } }
            } message: { Text("Cloud access is frozen immediately and your cloud data is removed. Your data on this device is kept. You will be asked to sign in again.") }
    }

    private func conflictRow(_ sync: SyncService, _ c: SyncMetadata.Conflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Conflict: \(c.key)", systemImage: "exclamationmark.triangle").font(.footnote.weight(.semibold)).foregroundStyle(Theme.warning)
            Text(c.serverDeleted ? "This record was deleted or reset in the cloud." : "This record changed on another device.").font(.footnote)
            HStack {
                Button("Keep mine") { sync.resolve(c.id, .keepMine); sync.syncNow() }
                Button("Keep cloud version") { sync.resolve(c.id, .keepServer) }
            }.buttonStyle(.bordered)
        }
    }

    private func label(_ p: SyncPhase) -> String {
        switch p {
        case .off: return "Off"
        case .needsUploadDecision: return "Choose what to upload"
        case .idle: return "Up to date"
        case .syncing(let s): return s
        case .failed(let f): return f.message
        case .blocked(.conflicts(let n)): return "\(n) conflict(s) to resolve"
        case .blocked(.accountMismatch): return "Signed in to a different account"
        case .blocked(.wipePending): return "Cloud copy is being deleted"
        case .blocked(.demoData): return "Demo data isn't uploaded"
        case .blocked(.locked): return "Unlock MonLume to sync"
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        errorText = nil
        Task { do { try await work() } catch { errorText = (error as? APIError)?.userMessage ?? "That didn't work. Try again." } }
    }
}

extension CloudSyncSection {
    /// The consent sheet is presented by SettingsView's sheet modifier below.
    struct Consent: View {
        let sync: SyncService
        @Binding var acknowledged: Bool
        var onDone: () -> Void
        var body: some View {
            NavigationStack {
                Form {
                    Section("Before you turn on cloud sync") {
                        Text("Your records are stored on MonLume's servers so you can use them on other devices. They are encrypted in transit and at rest, but they are readable by the service. They are not end-to-end encrypted.").font(.footnote)
                        Text("Demo data is never uploaded. You choose next whether to upload the data already on this device. You can turn sync off, and delete your cloud copy, at any time.").font(.footnote)
                        Toggle("I understand and agree", isOn: $acknowledged)
                    }
                    Section { Button("Turn on cloud sync") { Task { try? await sync.enableSync(acknowledgingServerReadable: acknowledged); onDone() } }.disabled(!acknowledged) }
                }
                .navigationTitle("Cloud sync").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone() } } }
            }
        }
    }
}
