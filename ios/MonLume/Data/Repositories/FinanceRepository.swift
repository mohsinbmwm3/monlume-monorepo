import Foundation

struct PersistedState: Codable {
    var hasOnboarded: Bool
    var isDemo: Bool
    var data: FinanceData
    var prefs: Preferences
    /// Cloud-sync bookkeeping (consent, cursor, outbox, mirror). nil until the user turns sync on. Optional so older saved state still decodes.
    var sync: SyncMetadata? = nil
    /// What was already looked at in Gmail. nil until Gmail is connected.
    var mail: MailScanState? = nil
}

/// Why a store couldn't be read. The app never replaces or resets a store because of one of these.
struct StoreFailure: Error, Equatable {
    enum Kind: String { case corrupt, unreadable, locked, keyMissing, unsupportedVersion, migrationPending }
    var kind: Kind
    var detail: String
    var title: String {
        switch kind {
        case .corrupt: "Saved data can't be read"
        case .unreadable: "Saved data is unavailable"
        case .locked: "MonLume is locked"
        case .keyMissing: "Encryption key not found"
        case .unsupportedVersion: "Saved data is from a newer version"
        case .migrationPending: "Data migration needed"
        }
    }
}

enum LoadOutcome {
    case empty
    case loaded(PersistedState)
    case failed(StoreFailure)
}

/// Replaceable data source. Implementations must never discard existing data on a failed read.
protocol FinanceRepository {
    func load() -> LoadOutcome
    func save(_ state: PersistedState) throws
    /// Moves unreadable data aside (never deletes it) so a fresh store can start. Returns the kept file's description.
    func setAsideUnreadable() throws -> String
    func wipe() throws
    /// True only for the encrypted vault. Cloud sync refuses to run on anything else, so its outbox and mirror are never plaintext.
    var encryptsAtRest: Bool { get }
}
extension FinanceRepository { var encryptsAtRest: Bool { false } }

/// Plaintext JSON store for the fictional demo data and for development. Real financial data belongs in the vault.
struct FileRepository: FinanceRepository {
    var store: ProtectedFileStore = .appSupport("MonLume")
    var fileName = "monlume-state.json"
    /// Pre-rename file. Read if the current file doesn't exist; never modified or deleted.
    var legacyFileName: String? = "finpilot-state.json"

    /// Convenience for tests: a store in a temporary directory.
    init(url: URL, legacyURL: URL? = nil) {
        store = ProtectedFileStore(directory: url.deletingLastPathComponent())
        fileName = url.lastPathComponent
        legacyFileName = legacyURL?.lastPathComponent
    }
    init() {}

    func load() -> LoadOutcome {
        for name in [fileName] + (legacyFileName.map { [$0] } ?? []) {
            do {
                guard let data = try store.read(name) else { continue }
                do { return .loaded(try JSONDecoder().decode(PersistedState.self, from: data)) }
                catch { return .failed(StoreFailure(kind: .corrupt, detail: "\(name) couldn't be decoded.")) }
            } catch {
                return .failed(StoreFailure(kind: .unreadable, detail: "\(name) couldn't be read. If the device was just unlocked or restored, try again."))
            }
        }
        return .empty
    }

    func save(_ state: PersistedState) throws {
        try store.write(try JSONEncoder().encode(state), name: fileName)
    }

    func setAsideUnreadable() throws -> String {
        let stamp = String(Int(Date().timeIntervalSince1970))
        for name in [fileName] + (legacyFileName.map { [$0] } ?? []) where store.exists(name) {
            return try store.setAside(name, suffix: "unreadable-\(stamp)")
        }
        return "nothing to set aside"
    }

    func wipe() throws { try store.remove(fileName) }
}

struct MemoryRepository: FinanceRepository {
    func load() -> LoadOutcome { .empty }
    func save(_ state: PersistedState) throws {}
    func setAsideUnreadable() throws -> String { "nothing to set aside" }
    func wipe() throws {}
}
