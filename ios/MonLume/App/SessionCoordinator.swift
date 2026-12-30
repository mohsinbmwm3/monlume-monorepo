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
        } else {
            phase = .needsSetup
        }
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
        phase = .unlocking
        let created = await vault.createVault(storeIsEmpty: true, reason: "Create your MonLume vault")
        guard created == .unlocked else { apply(created, vault: vault, makeRepo: makeRepo); return }
        let encrypted = makeRepo(vault.keyring)
        do {
            if case .loaded = plain.load() {
                _ = try PlaintextMigrator(source: plain, destination: encrypted, activeMarker: markerStore).run()
            } else {
                // Nothing to copy: start an empty encrypted store and mark it active.
                try encrypted.save(PersistedState(hasOnboarded: true, isDemo: false, data: .empty, prefs: Preferences()))
                try markerStore.write(try JSONEncoder().encode(PlaintextMigrator.Marker(
                    active: "vault", fingerprint: MigrationFingerprint(PersistedState(hasOnboarded: true, isDemo: false, data: .empty, prefs: Preferences())),
                    migratedAt: Date())), name: PlaintextMigrator.markerName)
            }
            guard store.attach(encrypted) else { phase = .failed("The new vault couldn't be read back."); return }
            phase = .unlocked
        } catch {
            phase = .failed("Vault setup stopped before completing. Your existing data was not changed.")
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
        switch new {
        case .active:
            shielded = false
            if phase == .locked { await unlock() }
        case .inactive:
            shielded = !store.isDemo || phase != .plain
        case .background:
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
