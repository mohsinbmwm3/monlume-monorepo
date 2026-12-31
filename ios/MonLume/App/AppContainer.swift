import Foundation

/// Composition root. Real protocol implementations are chosen here; tests build their own with fakes.
@MainActor
final class AppContainer {
    let store: AppStore
    let session: SessionCoordinator
    /// nil unless an approved backend is configured; the app is fully usable without it.
    let sync: SyncService?
    let importer: StatementImporter
    let gmail: GmailImporter

    init(store: AppStore, session: SessionCoordinator, sync: SyncService? = nil, gmail: GmailImporter? = nil) {
        self.store = store; self.session = session; self.sync = sync; importer = StatementImporter(store: store)
        self.gmail = gmail ?? GmailImporter(store: store, access: nil, gmail: nil)
    }

    static func live() -> AppContainer {
        ExportFile.sweep()
        let plain = FileRepository()
        let vaultDir = ProtectedFileStore.appSupport("MonLume/Vault")
        let markers = ProtectedFileStore.appSupport("MonLume")
        let vaultID = AppConfig.vaultID
        let keyring: VaultKeyManager = VaultKeyManager(keychain: SystemKeychainStore())
        let session = VaultSession(vaultID: vaultID, keys: keyring, auth: SystemDeviceAuthentication())
        let useVault = PlaintextMigrator.activeStore(in: markers) == "vault"
        // When the vault is active the plaintext store is NOT loaded as the working store.
        let store = AppStore(repo: useVault ? LockedRepository() : plain)
        let coordinator = SessionCoordinator(
            store: store, vault: session, plain: plain, markerStore: markers,
            makeEncryptedRepository: { ring in
                EncryptedFinanceRepository(
                    store: EncryptedRecordStore(files: vaultDir, vaultID: vaultID, keyring: ring), keyring: ring)
            })
        return AppContainer(store: store, session: coordinator, sync: SyncFactory.make(store: store), gmail: GmailFactory.make(store: store))
    }
}

/// Placeholder used while the vault is locked: reads fail closed, writes are refused. Never replaces real data.
struct LockedRepository: FinanceRepository {
    func load() -> LoadOutcome { .failed(StoreFailure(kind: .locked, detail: "Unlock MonLume to read your data.")) }
    func save(_ state: PersistedState) throws { throw StoreFailure(kind: .locked, detail: "locked") }
    func setAsideUnreadable() throws -> String { throw StoreFailure(kind: .locked, detail: "locked") }
    func wipe() throws { throw StoreFailure(kind: .locked, detail: "locked") }
}
