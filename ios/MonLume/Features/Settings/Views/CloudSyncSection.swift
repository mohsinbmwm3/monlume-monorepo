import SwiftUI

/// Settings → Cloud sync. Everything is opt-in; the app works fully without it.
struct CloudSyncSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.syncService) private var sync
    @State private var showConsent = false
    @State private var acknowledged = false
    @State private var confirmWipe = false
    @State private var confirmDelete = false
    @State private var confirmUnlink = false
    @State private var working = false
    /// Owned by the settings screen, which removes the file when it closes (rows come and go while scrolling).
    @Binding var exportURL: URL?
    @State private var errorText: String?

    var body: some View {
        if let sync {
            content(sync)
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
                if store.encryptsAtRest {
                    // On this one row: a sheet on the whole group would be attached to every row, and then none of them presents.
                    Button("Turn on cloud sync…") { acknowledged = false; showConsent = true }
                        .sheet(isPresented: $showConsent) { Consent(sync: sync, acknowledged: $acknowledged) { showConsent = false } }
                } else { Text("Set up the encrypted vault first. Cloud sync only runs on encrypted data.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                if sync.meta?.accountID != nil { unlinkButton(sync) }
            case .needsUploadDecision:
                Text("Sync is on. Choose what to do with the data already on this device. Nothing is uploaded until you decide.").font(.footnote)
                Button("Upload the data on this device") { sync.approveInitialUpload(true); sync.syncNow() }
                Button("Download only, keep my local data private") { sync.approveInitialUpload(false); sync.syncNow() }
                if let e = sync.meta?.lastError { Text(e).font(.footnote).foregroundStyle(Theme.warning) }
                Button("Turn off cloud sync") { run { try await sync.withdrawConsent() } }
            case .blocked(.wipePending), .blocked(.withdrawalPending):
                LabeledContent("Status", value: label(sync.phase))
                Button("Check again") { sync.syncNow() }.disabled(sync.isBusy)
                unlinkButton(sync)
            case .blocked(.accountMismatch):
                Text("You're signed in to a different account than the one this device syncs with. Nothing was changed in either.").font(.footnote)
                unlinkButton(sync)
            default:
                status(sync)
            }
            if let errorText { Text(errorText).font(.footnote).foregroundStyle(Theme.negative) }
        }
    }

    @ViewBuilder private func status(_ sync: SyncService) -> some View {
        let m = sync.meta
        LabeledContent("Status", value: label(sync.phase))
        LabeledContent("Waiting to upload", value: "\(m?.pendingCount ?? 0)")
        if let last = m?.lastSyncAt { LabeledContent("Last synced", value: last.formatted(date: .abbreviated, time: .shortened)) }
        if let e = m?.lastError { Text(e).font(.footnote).foregroundStyle(Theme.negative) }
        if let rejected = m?.rejected, !rejected.isEmpty {
            Text("\(rejected.count) change(s) were rejected by the server and won't be retried until you edit them: \(Set(rejected.compactMap(\.rejectedCode)).sorted().joined(separator: ", ")).")
                .font(.footnote).foregroundStyle(Theme.warning)
        }
        if let n = m?.unsyncable.count, n > 0 { Text("\(n) record(s) can't be stored in the cloud and stay only on this device.").font(.footnote).foregroundStyle(Theme.warning) }
        if let n = m?.heldFromGmail { Text("\(n) record\(n == 1 ? "" : "s") from Gmail stay\(n == 1 ? "s" : "") only on this device. Use Backup to protect them.").font(.footnote).foregroundStyle(Theme.secondaryText) }
        if sync.canSignIn, [SyncPhase.failed(.notSignedIn), .failed(.signInAgain)].contains(sync.phase) { Button("Sign in") { run { try await sync.signIn(); sync.syncNow() } } }
        Button(sync.isBusy ? "Syncing…" : "Sync now") { sync.syncNow() }.disabled(sync.isBusy)
        if sync.isBusy { Button("Cancel", role: .destructive) { sync.cancel() } }
        if sync.canIncludeBankTransactions, m?.initialUploadApproved == true, !store.data.bankTransactions.isEmpty || m?.includesBankTransactions == true {
            Toggle("Include bank transactions", isOn: Binding { m?.includesBankTransactions == true } set: { sync.includeBankTransactions($0) })
            Text("Off by default. The service can read what it stores. Turning this off stops further uploads but doesn't remove earlier ones.").font(.footnote).foregroundStyle(Theme.secondaryText)
        }
        ForEach(m?.conflicts ?? []) { c in conflictRow(sync, c) }
        if let url = exportURL {
            ShareLink("Share cloud export", item: url)
            Button("Discard cloud export", role: .destructive) { discardExport() }
        } else {
            Button(working ? "Working…" : "Export my cloud data") { run { exportURL = try ExportFile.write(try await sync.exportCloudData().json(), prefix: "monlume-cloud-export") } }.disabled(working)
        }
        Button("Turn off cloud sync") { run { try await sync.withdrawConsent() } }
        unlinkButton(sync)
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
            Label("Conflict: \(title(c))", systemImage: "exclamationmark.triangle").font(.footnote.weight(.semibold)).foregroundStyle(Theme.warning)
            Text(c.serverDeleted ? "This record was deleted or reset in the cloud." : "This record changed on another device.").font(.footnote)
            HStack {
                if c.canKeepMine { Button("Keep mine") { sync.resolve(c.id, .keepMine); sync.syncNow() } }
                Button(c.serverDeleted ? "Delete here too" : "Keep cloud version") { sync.resolve(c.id, .keepServer); sync.syncNow() }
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
        case .blocked(.withdrawalPending): return "Off here. The server hasn't been told yet"
        case .blocked(.wipePending): return "Cloud copy is being deleted"
        case .blocked(.demoData): return "Demo data isn't uploaded"
        case .blocked(.locked): return "Unlock MonLume to sync"
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        errorText = nil; working = true
        Task { do { try await work() } catch { errorText = Self.message(for: error) }; working = false }
    }

    private func discardExport() { ExportFile.discard(exportURL); exportURL = nil }

    private func unlinkButton(_ sync: SyncService) -> some View {
        Button("Use a different account…") { confirmUnlink = true }
            .confirmationDialog("Stop using this account on this device?", isPresented: $confirmUnlink, titleVisibility: .visible) {
                Button("Unlink account") { run { try await sync.unlinkAccount() } }
            } message: { Text("Changes not uploaded yet won't reach the cloud. The records on this device stay here, and the cloud copy stays in the old account. If you turn sync on with another account, you choose whether to upload them there.") }
    }

    /// The record's own name when the conflicting content has one, never a raw id.
    private func title(_ c: SyncMetadata.Conflict) -> String {
        guard let (kind, _) = RecordMapper.split(c.key) else { return "record" }
        switch (c.mine ?? c.server).flatMap({ try? WireRecord.decode(kind: kind, json: $0) }) {
        case .creditCard(let x)?: return x.name
        case .cardSnapshot(let x)?: return "\(store.data.cards.first { $0.id == x.cardId }?.name ?? "Card") balances"
        case .cardTransaction(let x)?: return x.title
        case .bankTransaction(let x)?: return x.title
        case .sourceDocument(let x)?: return x.title
        case .statement(let x)?: return "Statement ending \(x.periodEnd.string)"
        case .loan(let x)?: return x.name
        case .investmentHolding(let x)?: return x.name
        case .valuationSnapshot(let x)?: return "\(store.data.holdings.first { $0.id == x.holdingId }?.name ?? "Holding") value"
        case .goal(let x)?: return x.title
        case .netWorthSnapshot(let x)?: return "Net worth on \(x.date.string)"
        case .planAssumptions?: return "Plan"
        case .bankAccount?, .balanceSnapshot?: return "Cash balance"
        case .correction?: return "Correction"
        case nil: return "Deleted record"
        }
    }

    static func message(for error: Error) -> String {
        if let e = error as? APIError { return e.userMessage }
        if let e = error as? SyncServiceError { return e.userMessage }
        if let e = error as? OAuthError { return e == .cancelled ? "Sign-in was cancelled." : "Sign-in didn't work. Try again." }
        return "That didn't work. Try again."
    }
}

extension CloudSyncSection {
    /// The consent sheet is presented by SettingsView's sheet modifier below.
    struct Consent: View {
        let sync: SyncService
        @Binding var acknowledged: Bool
        var onDone: () -> Void
        @State private var working = false
        @State private var errorText: String?
        var body: some View {
            NavigationStack {
                Form {
                    Section("Before you turn on cloud sync") {
                        Text("Your records are stored on MonLume's servers so you can use them on other devices. They are encrypted in transit and at rest, but they are readable by the service. They are not end-to-end encrypted.").font(.footnote)
                        Text("Demo data is never uploaded. You choose next whether to upload the data already on this device. You can turn sync off, and delete your cloud copy, at any time.").font(.footnote)
                        Toggle("I understand and agree", isOn: $acknowledged)
                    }
                    Section {
                        Button(working ? "Turning on…" : "Turn on cloud sync") {
                            working = true; errorText = nil
                            Task {
                                do { try await sync.enableSync(acknowledgingServerReadable: acknowledged); onDone() } catch { errorText = CloudSyncSection.message(for: error) }
                                working = false
                            }
                        }.disabled(!acknowledged || working)
                        if let errorText { Text(errorText).font(.footnote).foregroundStyle(Theme.negative) }
                    }
                }
                .navigationTitle("Cloud sync").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone() } } }
            }
        }
    }
}
