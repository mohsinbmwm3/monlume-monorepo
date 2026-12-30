import Foundation
import SwiftUI
import Observation

/// App lock and vault lifecycle for the UI. Presentation state only; keys live in `VaultSession` / `VaultKeyring`.
@Observable @MainActor
final class SessionCoordinator {
    enum Phase: Equatable {
        case plain                  // demo or vault not enabled: no lock
        case needsSetup             // vault enabled but not created yet
        case locked
        case unlocking
        case unlocked
        case unavailable(String)
        case keyMissing
        case failed(String)
    }

    private(set) var phase: Phase = .plain
    /// True while the app is inactive/backgrounded; the UI covers itself so app-switcher snapshots show nothing sensitive.
    var shielded = false
    private(set) var lastMessage: String?
    /// One automatic prompt per launch or return from background. Cancelling it leaves the Unlock button, not another prompt.
    @ObservationIgnored private var promptDue = true
    @ObservationIgnored private var sceneActive = false

    private let store: AppStore
    private let vault: VaultSession?
    private let makeEncryptedRepository: ((VaultKeyring) -> FinanceRepository)?
    private let plain: FinanceRepository
    private let markerStore: ProtectedFileStore

    init(store: AppStore, vault: VaultSession?, plain: FinanceRepository, markerStore: ProtectedFileStore,
         makeEncryptedRepository: ((VaultKeyring) -> FinanceRepository)?) {
        self.store = store; self.vault = vault; self.plain = plain; self.markerStore = markerStore
        self.makeEncryptedRepository = makeEncryptedRepository
    }

    var usesVault: Bool { vault != nil && PlaintextMigrator.activeStore(in: markerStore) == "vault" }

    /// Decide the starting phase. Never creates keys and never touches data.
    func start() async {
        guard let vault, AppConfig.realDataEntryEnabled || usesVault else { phase = .plain; return }
        if usesVault {
            let state = await vault.refresh()
            phase = state == .noVault ? .keyMissing : .locked      // marker says vault, but no key metadata: recovery needed
            if phase == .locked { store.clearForLock(StoreFailure(kind: .locked, detail: "Unlock MonLume to read your data.")) }
            if phase == .keyMissing { store.clearForLock(StoreFailure(kind: .keyMissing, detail: "This device has no key for the saved vault.")) }
            await promptIfDue()          // the scene may have become active before this finished
        } else {
            phase = .needsSetup
        }
    }

    private func promptIfDue() async {
        guard sceneActive, promptDue, phase == .locked else { return }
        promptDue = false
        await unlock()
    }

    func unlock() async {
        guard let vault, let makeRepo = makeEncryptedRepository else { return }
        phase = .unlocking
        let state = await vault.unlock(reason: "Unlock MonLume to see your finances", hasEncryptedData: true)
        apply(state, vault: vault, makeRepo: makeRepo)
    }

    /// First-time setup: creates the key, copies existing plaintext data into the vault (source kept), verifies, switches.
    /// `acknowledgedRecoveryRisk` must be true: the key is device-only, and losing the device or resetting it can make
    /// the data unrecoverable unless a recovery export exists.
    func setUpVault(acknowledgedRecoveryRisk: Bool) async {
        guard acknowledgedRecoveryRisk, let vault, let makeRepo = makeEncryptedRepository else {
            lastMessage = "Please confirm you understand the recovery limits first."; return
        }
        phase = .unlocking; lastMessage = nil
        // iOS keeps Keychain items when an app is deleted, so a key can already exist here. It is used, never replaced.
        let opened = await vault.refresh() == .noVault
            ? await vault.createVault(storeIsEmpty: true, reason: "Create your MonLume vault")
            : await vault.unlock(reason: "Finish setting up your MonLume vault", hasEncryptedData: false)
        guard opened == .unlocked else { setupStopped(Self.explain(opened)); return }
        let encrypted = makeRepo(vault.keyring)
        do {
            switch encrypted.load() {
            case .failed: throw MigrationError.destinationVerificationFailed("existing vault unreadable")
            case .loaded(let existing): try activate(existing)          // a vault that was never marked active: keep what's in it
            case .empty:
                if case .loaded = plain.load() {
                    _ = try PlaintextMigrator(source: plain, destination: encrypted, activeMarker: markerStore).run()
                } else {
                    // Nothing to copy: start an empty encrypted store and mark it active.
                    let empty = PersistedState(hasOnboarded: true, isDemo: false, data: .empty, prefs: Preferences())
                    try encrypted.save(empty); try activate(empty)
                }
            }
            guard usesVault, store.attach(encrypted) else { throw MigrationError.destinationVerificationFailed("read-back failed") }
            phase = .unlocked
        } catch {
            await vault.lock()
            setupStopped("Vault setup stopped before completing. Your existing data was not changed.")
        }
    }

    /// Unfinished setup always stays on the setup screen. Any other phase would open the app on the unencrypted store.
    private func setupStopped(_ message: String) { lastMessage = message; phase = .needsSetup }

    private func activate(_ s: PersistedState) throws {
        try markerStore.write(try JSONEncoder().encode(PlaintextMigrator.Marker(active: "vault", fingerprint: MigrationFingerprint(s), migratedAt: Date())),
                              name: PlaintextMigrator.markerName)
    }

    private static func explain(_ s: VaultState) -> String {
        switch s {
        case .unavailable(let m), .failed(let m): return m
        case .keyMissing, .noVault, .corrupt, .migrationPending: return "The vault key on this device couldn't be used."
        case .locked, .unlocked: return "Vault setup needs Face ID, Touch ID or your passcode. Nothing was changed."
        }
    }

    func lock() async {
        guard let vault else { return }
        await vault.lock()
        store.clearForLock(StoreFailure(kind: .locked, detail: "Unlock MonLume to read your data."))
        phase = .locked
    }

    /// Scene transitions. Default policy: lock immediately when the app leaves the foreground.
    func scenePhaseChanged(_ new: ScenePhase) async {
        sceneActive = new == .active
        switch new {
        case .active:
            shielded = false
            await promptIfDue()
        case .inactive:
            shielded = !store.isDemo || phase != .plain
        case .background:
            promptDue = true
            shielded = !store.isDemo || phase != .plain
            if phase == .unlocked { await lock() }
        @unknown default: break
        }
    }

    private func apply(_ state: VaultState, vault: VaultSession, makeRepo: (VaultKeyring) -> FinanceRepository) {
        switch state {
        case .unlocked:
            if store.attach(makeRepo(vault.keyring)) { phase = .unlocked }
            else { phase = .failed(store.storeFailure?.detail ?? "Your data couldn't be read.") }
        case .locked, .noVault: phase = .locked
        case .unavailable(let m): phase = .unavailable(m)
        case .keyMissing: phase = .keyMissing
        case .corrupt, .migrationPending: phase = .failed("The vault needs attention.")
        case .failed(let m): phase = .failed(m)
        }
    }
}
