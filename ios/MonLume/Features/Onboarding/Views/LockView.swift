import SwiftUI

/// Shown while the vault is locked or unavailable. Offers unlock or an honest explanation; never a silent reset.
struct LockView: View {
    @Environment(SessionCoordinator.self) private var session
    @Environment(AppStore.self) private var store
    @State private var confirmStartFresh = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            MonLumeWordmark()
            VStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                Text(message).font(.body).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            Spacer()
            VStack(spacing: 12) {
                switch session.phase {
                case .locked, .unavailable, .failed:
                    Button { Task { await session.unlock() } } label: { Label("Unlock", systemImage: "faceid").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                case .unlocking:
                    ProgressView()
                case .keyMissing:
                    Button("Set unreadable data aside and start fresh…", role: .destructive) { confirmStartFresh = true }
                        .buttonStyle(.bordered)
                default: EmptyView()
                }
            }
            .padding(24).frame(maxWidth: 480)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .confirmationDialog("Your encrypted data stays on this device but can't be read without its key. Starting fresh keeps the encrypted files aside; it does not delete them.",
                            isPresented: $confirmStartFresh, titleVisibility: .visible) {
            Button("Start fresh, keep old files aside", role: .destructive) { store.startFreshKeepingUnreadable() }
        }
    }

    private var title: String {
        switch session.phase {
        case .keyMissing: "Encryption key not found"
        case .unavailable: "Unlock isn't available"
        case .failed: "Something needs attention"
        default: "MonLume is locked"
        }
    }
    private var message: String {
        switch session.phase {
        case .keyMissing: "This device has encrypted MonLume data but no key for it. This can happen after a device change or restore. MonLume will never create a new key over existing data."
        case .unavailable(let m), .failed(let m): m
        default: "Use Face ID, Touch ID or your device passcode to see your finances."
        }
    }
}

/// Shown when the saved data can't be read. Nothing is overwritten while this is showing.
struct StoreRecoveryView: View {
    @Environment(AppStore.self) private var store
    @State private var confirmStartFresh = false
    @State private var note: String?

    var body: some View {
        let failure = store.storeFailure
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "exclamationmark.shield").font(.system(size: 44)).foregroundStyle(Theme.warning)
            Text(failure?.title ?? "Saved data can't be read").font(.title3.weight(.semibold))
            Text((failure?.detail ?? "") + " MonLume hasn't changed or deleted anything.")
                .foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).padding(.horizontal, 32)
            if let note { Text(note).font(.footnote).foregroundStyle(Theme.secondaryText) }
            Spacer()
            VStack(spacing: 12) {
                Button { if !store.retryLoad() { note = "Still unreadable." } } label: { Text("Try again").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Keep the unreadable file aside and start fresh…", role: .destructive) { confirmStartFresh = true }
                    .buttonStyle(.bordered)
            }
            .padding(24).frame(maxWidth: 480)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas.ignoresSafeArea())
        .confirmationDialog("The unreadable file is renamed and kept in MonLume's storage, not deleted. A new empty store starts.",
                            isPresented: $confirmStartFresh, titleVisibility: .visible) {
            Button("Start fresh", role: .destructive) { note = store.startFreshKeepingUnreadable().map { "Kept: \($0)" } }
        }
    }
}

/// First-run vault setup for real data. Explains the device-only key and its recovery limits before creating anything.
struct VaultSetupView: View {
    @Environment(SessionCoordinator.self) private var session
    @State private var acknowledged = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MonLumeWordmark(markSize: 36, font: .title2.weight(.semibold))
                Text("Set up your encrypted vault").font(.title2.weight(.semibold))
                Text("MonLume encrypts your financial records on this device using a key stored in the iOS Keychain. Using it needs Face ID, Touch ID or your device passcode.")
                Label("The key stays on this device. If you lose or reset the device, or restore it onto a new one, the data can only be recovered from a backup you made in Settings, with its passphrase. Backups aren't automatic.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
                Toggle("I understand the recovery limits", isOn: $acknowledged)
                Button { Task { await session.setUpVault(acknowledgedRecoveryRisk: acknowledged) } } label: {
                    Text("Create vault").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!acknowledged)
                if let m = session.lastMessage { Text(m).font(.footnote).foregroundStyle(Theme.secondaryText) }
                if case .failed(let m) = session.phase { Text(m).font(.footnote).foregroundStyle(Theme.negative) }
                if case .unavailable(let m) = session.phase { Text(m).font(.footnote).foregroundStyle(Theme.negative) }
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas.ignoresSafeArea())
    }
}
