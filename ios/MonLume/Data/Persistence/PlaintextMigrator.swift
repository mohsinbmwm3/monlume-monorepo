import Foundation

/// Everything compared before a migration is declared complete. Exact integers only.
struct MigrationFingerprint: Codable, Equatable {
    var cards: Int, entries: Int, statements: Int, statementLines: Int, holdings: Int, goals: Int, emiPlans: Int, snapshots: Int, sources: Int
    var cashPaise: Int64, exposurePaise: Int64, portfolioValuePaise: Int64, netChargesPaise: Int64
    var isDemo: Bool

    init(_ s: PersistedState) {
        let d = s.data
        cards = d.cards.count; entries = d.entries.count; statements = d.statements.count
        statementLines = d.statements.map(\.lines.count).reduce(0, +)
        holdings = d.holdings.count; goals = d.goals.count; emiPlans = d.emiPlans.count
        snapshots = d.snapshots.count; sources = d.sources.count
        cashPaise = d.cash.paise
        exposurePaise = Calculators.totalExposure(d.cards).paise
        portfolioValuePaise = Calculators.portfolio(d.holdings).value.paise
        netChargesPaise = Reconciliation.costOfCredit(statements: d.statements, cards: d.cards, period: Reconciliation.PeriodFilter()).charges.net.paise
        isDemo = s.isDemo
    }
}

struct MigrationReport: Equatable {
    var fingerprint: MigrationFingerprint
    var sourceRetained: Bool
    var recordsWritten: Int
}

enum MigrationError: Error, Equatable {
    case sourceUnreadable
    case nothingToMigrate
    case destinationVerificationFailed(String)
    case writeFailed
}

/// Copies a plaintext store into the encrypted vault. The source is never modified or deleted: it remains the
/// recovery path until the owner approves removing it. The new store counts as active only after the copy has been
/// read back, decrypted and compared with the source (counts and exact aggregates). Rerunning after an interruption
/// is safe: the destination is only valid once its manifest exists, and the copy is idempotent.
struct PlaintextMigrator {
    let source: FinanceRepository
    let destination: FinanceRepository
    let activeMarker: ProtectedFileStore
    static let markerName = "active-store.json"

    struct Marker: Codable { var active: String; var fingerprint: MigrationFingerprint; var migratedAt: Date }

    func run() throws -> MigrationReport {
        let original: PersistedState
        switch source.load() {
        case .loaded(let s): original = s
        case .empty: throw MigrationError.nothingToMigrate
        case .failed: throw MigrationError.sourceUnreadable
        }
        let expected = MigrationFingerprint(original)
        do { try destination.save(original) } catch { throw MigrationError.writeFailed }
        // Read back through the full decrypt path and compare.
        guard case .loaded(let copy) = destination.load() else { throw MigrationError.destinationVerificationFailed("read-back failed") }
        let actual = MigrationFingerprint(copy)
        guard actual == expected else { throw MigrationError.destinationVerificationFailed("fingerprint mismatch") }
        let marker = Marker(active: "vault", fingerprint: expected, migratedAt: Date())
        do { try activeMarker.write(try JSONEncoder().encode(marker), name: Self.markerName) } catch { throw MigrationError.writeFailed }
        return MigrationReport(fingerprint: expected, sourceRetained: true, recordsWritten: (try? StateRecordMapper.records(from: original).count) ?? 0)
    }

    static func activeStore(in dir: ProtectedFileStore) -> String? {
        guard let d = try? dir.read(markerName), let m = try? JSONDecoder().decode(Marker.self, from: d) else { return nil }
        return m.active
    }
}
