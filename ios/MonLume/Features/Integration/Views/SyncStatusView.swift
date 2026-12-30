import SwiftUI

/// What a dashboard says about cloud sync. Pure, so every state can be checked without a screen.
struct SyncStatusSummary: Equatable {
    enum Tone: Equatable { case quiet, progress, attention, problem }
    var text: String
    var symbol: String
    var tone: Tone

    /// nil when there is nothing to say: sync isn't in use, so the app is simply local.
    static func make(phase: SyncPhase, pending: Int, rejected: Int, lastSyncAt: Date?) -> SyncStatusSummary? {
        switch phase {
        case .off, .blocked(.demoData), .blocked(.locked): return nil
        case .syncing(let step): return .init(text: step, symbol: "arrow.triangle.2.circlepath", tone: .progress)
        case .needsUploadDecision: return .init(text: "Choose what to upload in Settings", symbol: "questionmark.circle", tone: .attention)
        case .blocked(.conflicts(let n)): return .init(text: n == 1 ? "1 change needs your decision" : "\(n) changes need your decision", symbol: "exclamationmark.triangle", tone: .attention)
        case .blocked(.accountMismatch): return .init(text: "Signed in to a different account", symbol: "person.crop.circle.badge.exclamationmark", tone: .problem)
        case .blocked(.wipePending): return .init(text: "Cloud copy is being deleted", symbol: "trash", tone: .quiet)
        case .blocked(.withdrawalPending): return .init(text: "Sync is off here. The server hasn't been told yet", symbol: "icloud.slash", tone: .attention)
        case .failed(.offline):
            return .init(text: pending > 0 ? "Offline. \(changes(pending)) waiting" : "Offline. Showing this device's data", symbol: "wifi.slash", tone: .attention)
        case .failed(let f): return .init(text: f.message, symbol: "exclamationmark.icloud", tone: .problem)
        case .idle:
            if rejected > 0 { return .init(text: "\(changes(rejected)) couldn't be synced", symbol: "exclamationmark.icloud", tone: .problem) }
            if pending > 0 { return .init(text: "\(changes(pending)) waiting to upload", symbol: "icloud.and.arrow.up", tone: .attention) }
            guard let lastSyncAt else { return .init(text: "Not synced yet", symbol: "icloud", tone: .quiet) }
            return .init(text: "Synced \(lastSyncAt.formatted(date: .omitted, time: .shortened))", symbol: "checkmark.icloud", tone: .quiet)
        }
    }
    private static func changes(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }
}

/// One quiet line at the top of Home, Cards and Wealth. Shows nothing when sync isn't in use. Tapping it syncs or retries.
struct SyncStatusView: View {
    @Environment(\.syncService) private var sync
    @Environment(AppStore.self) private var store

    var body: some View {
        if let sync, !store.isDemo,
           let s = SyncStatusSummary.make(phase: sync.phase, pending: sync.meta?.pendingCount ?? 0, rejected: sync.meta?.rejected.count ?? 0, lastSyncAt: sync.meta?.lastSyncAt) {
            Button { sync.syncNow() } label: {
                HStack(spacing: 8) {
                    if s.tone == .progress { ProgressView().controlSize(.small) } else { Image(systemName: s.symbol).accessibilityHidden(true) }
                    Text(s.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .font(.footnote.weight(.medium)).foregroundStyle(color(s.tone))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(sync.isBusy)
            .accessibilityLabel("Cloud sync: \(s.text)").accessibilityHint("Syncs now")
            .accessibilityIdentifier("sync-status")
        }
    }
    private func color(_ t: SyncStatusSummary.Tone) -> Color {
        switch t {
        case .quiet, .progress: Theme.secondaryText
        case .attention: Theme.warning
        case .problem: Theme.negative
        }
    }
}

/// Compares the uploaded statements' server-side check with the one on this device.
struct CloudReconciliationSection: View {
    var cardID: String?
    @Environment(\.syncService) private var sync
    @Environment(AppStore.self) private var store
    @State private var rows: [CloudReconciliation.Row]?
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        if let sync, sync.meta?.enabled == true, !store.isDemo {
            VStack(alignment: .leading, spacing: 10) {
                FPSectionHeader(title: "Cloud check")
                Text("Compares the check above with the same check run on your uploaded statements.").font(.footnote).foregroundStyle(Theme.secondaryText)
                if let rows { result(rows) }
                if let errorText { Text(errorText).font(.footnote).foregroundStyle(Theme.negative) }
                Button { load(sync) } label: { if loading { ProgressView() } else { Text(rows == nil ? "Compare with cloud" : "Compare again") } }
                    .buttonStyle(.bordered).disabled(loading)
            }
            .fpCard()
        }
    }

    @ViewBuilder private func result(_ rows: [CloudReconciliation.Row]) -> some View {
        let issues = rows.filter { $0.outcome != .agrees }
        if rows.isEmpty { Text("There are no statements to compare.").font(.footnote) }
        else if issues.isEmpty { Label("All \(rows.count) match", systemImage: "checkmark.seal").font(.subheadline).foregroundStyle(Theme.positive) }
        ForEach(issues) { r in
            Label { Text("\(name(r)): \(text(r.outcome))").font(.footnote) } icon: { Image(systemName: "exclamationmark.triangle") }.foregroundStyle(Theme.warning)
        }
    }
    private func name(_ r: CloudReconciliation.Row) -> String {
        store.data.statements.first { $0.id == r.statementID }.map { $0.periodEnd.formatted(.dateTime.month(.wide).year()) } ?? "Statement not on this device"
    }
    private func text(_ o: CloudReconciliation.Outcome) -> String {
        switch o {
        case .agrees: "matches"
        case .differs(let f): "differs in \(f.map(\.label).joined(separator: ", "))"
        case .onlyOnDevice: "not in the cloud yet"
        case .onlyInCloud: "only in the cloud. Sync to download it"
        }
    }
    private func load(_ sync: SyncService) {
        loading = true; errorText = nil
        Task {
            do { rows = try await sync.reconcileWithCloud(cardID: cardID) } catch { errorText = CloudSyncSection.message(for: error) }
            loading = false
        }
    }
}
