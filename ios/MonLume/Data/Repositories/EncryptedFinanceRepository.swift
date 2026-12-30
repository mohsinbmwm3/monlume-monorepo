import Foundation

/// FinanceRepository backed by the encrypted record store. Requires an unlocked vault. Every failure is reported as
/// a `StoreFailure`; none of them resets, regenerates or replaces data.
struct EncryptedFinanceRepository: FinanceRepository {
    let store: EncryptedRecordStore
    let keyring: VaultKeyring

    func load() -> LoadOutcome {
        guard keyring.isUnlocked else { return .failed(StoreFailure(kind: .locked, detail: "Unlock MonLume to read your data.")) }
        do {
            guard store.hasData else { return .empty }
            return .loaded(try StateRecordMapper.state(from: try store.loadAll()))
        } catch RecordStoreError.locked {
            return .failed(StoreFailure(kind: .locked, detail: "Unlock MonLume to read your data."))
        } catch RecordStoreError.keyUnavailable {
            return .failed(StoreFailure(kind: .keyMissing, detail: "A key needed to read this data isn't available on this device."))
        } catch RecordStoreError.io {
            return .failed(StoreFailure(kind: .unreadable, detail: "The vault files couldn't be read. Try again after unlocking the device."))
        } catch {
            return .failed(StoreFailure(kind: .corrupt, detail: "The encrypted data failed verification."))
        }
    }

    func save(_ state: PersistedState) throws {
        try store.commit(try StateRecordMapper.records(from: state))
    }

    func setAsideUnreadable() throws -> String {
        let stamp = String(Int(Date().timeIntervalSince1970))
        let name = try store.files.setAside(EncryptedRecordStore.manifestName, suffix: "unreadable-\(stamp)")
        return name
    }

    func wipe() throws {
        for n in try store.files.list() where n.hasSuffix(".mlrec") { try store.files.remove(n) }
    }
}
