@testable import MonLume

/// An in-memory store that can pretend to be the encrypted vault, or to fail.
final class MemoryRepository: FinanceRepository {
    var saved: PersistedState?, fails = false, encrypted = true
    var encryptsAtRest: Bool { encrypted }
    func load() -> LoadOutcome { saved.map(LoadOutcome.loaded) ?? .empty }
    func save(_ state: PersistedState) throws { if fails { throw StoreFailure(kind: .unreadable, detail: "test") }; saved = state }
    func setAsideUnreadable() throws -> String { "" }
    func wipe() throws { saved = nil }

    static func store(encrypted: Bool = true) -> (AppStore, MemoryRepository) {
        let r = MemoryRepository(); r.encrypted = encrypted
        let s = AppStore(repo: r); s.hasOnboarded = true
        return (s, r)
    }
}
