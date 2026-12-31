import Foundation

/// Maps the app state to and from vault records. Persistence models are separate from domain models; payloads are
/// encoded deterministically (sorted keys) so unchanged records produce identical bytes and aren't re-encrypted.
enum StateRecordMapper {
    private struct Meta: Codable {
        var hasOnboarded: Bool, isDemo: Bool
        var asOf: Date, cash: Money
        var plan: PlanAssumptions
        var prefs: Preferences
        var origins: [String: BalanceOrigin]?        // absent in vaults written before imports existed
        var mail: MailScanState?                     // absent unless Gmail is connected
    }

    private static func encoder() -> JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }

    enum Kind {
        static let meta = "meta", card = "card", entry = "entry", statement = "statement", holding = "holding"
        static let goal = "goal", emi = "emiplan", snapshot = "snapshot", source = "source", sync = "syncmeta"
        static let account = "account", balance = "balance", transaction = "banktxn", importRecord = "import"
    }

    static func records(from s: PersistedState) throws -> [RecordPayload] {
        let enc = encoder()
        func rec<T: Encodable>(_ kind: String, _ id: String, _ v: T) throws -> RecordPayload {
            RecordPayload(kind: kind, id: id, data: try enc.encode(v))
        }
        var out: [RecordPayload] = []
        out.append(try rec(Kind.meta, "meta", Meta(hasOnboarded: s.hasOnboarded, isDemo: s.isDemo, asOf: s.data.asOf,
                                                   cash: s.data.cash, plan: s.data.plan, prefs: s.prefs, origins: s.data.origins.isEmpty ? nil : s.data.origins, mail: s.mail)))
        for x in s.data.cards { out.append(try rec(Kind.card, x.id, x)) }
        for x in s.data.entries { out.append(try rec(Kind.entry, x.id, x)) }
        for x in s.data.statements { out.append(try rec(Kind.statement, x.id, x)) }
        for x in s.data.holdings { out.append(try rec(Kind.holding, x.id, x)) }
        for x in s.data.goals { out.append(try rec(Kind.goal, x.id, x)) }
        for x in s.data.emiPlans { out.append(try rec(Kind.emi, x.id, x)) }
        for x in s.data.snapshots { out.append(try rec(Kind.snapshot, x.id, x)) }
        for x in s.data.sources { out.append(try rec(Kind.source, x.id, x)) }
        for x in s.data.bankAccounts { out.append(try rec(Kind.account, x.id, x)) }
        for x in s.data.balances { out.append(try rec(Kind.balance, x.id, x)) }
        for x in s.data.bankTransactions { out.append(try rec(Kind.transaction, x.id, x)) }
        for x in s.data.imports { out.append(try rec(Kind.importRecord, x.id, x)) }
        if let sync = s.sync { out.append(try rec(Kind.sync, "sync", sync)) }   // same commit as the data it describes
        return out
    }

    /// Throws on any record that can't be decoded or an unknown kind. Never drops or guesses.
    static func state(from records: [RecordPayload]) throws -> PersistedState {
        let dec = JSONDecoder()
        func all<T: Decodable>(_ kind: String, _ t: T.Type) throws -> [T] {
            try records.filter { $0.kind == kind }.map { try dec.decode(T.self, from: $0.data) }
        }
        let known: Set<String> = [Kind.meta, Kind.card, Kind.entry, Kind.statement, Kind.holding, Kind.goal, Kind.emi, Kind.snapshot, Kind.source, Kind.sync,
                                  Kind.account, Kind.balance, Kind.transaction, Kind.importRecord]
        guard records.allSatisfy({ known.contains($0.kind) }),
              let metaRec = records.first(where: { $0.kind == Kind.meta }) else { throw RecordStoreError.corrupt }
        let meta = try dec.decode(Meta.self, from: metaRec.data)
        var data = FinanceData.empty
        data.asOf = meta.asOf; data.cash = meta.cash; data.plan = meta.plan; data.origins = meta.origins ?? [:]
        data.cards = try all(Kind.card, CardAccount.self)
        data.entries = try all(Kind.entry, LedgerEntry.self)
        data.statements = try all(Kind.statement, Statement.self)
        data.holdings = try all(Kind.holding, Holding.self)
        data.goals = try all(Kind.goal, Goal.self)
        data.emiPlans = try all(Kind.emi, EMIPlan.self)
        data.snapshots = try all(Kind.snapshot, NetWorthSnapshot.self)
        data.sources = try all(Kind.source, SourceDocument.self)
        data.bankAccounts = try all(Kind.account, BankAccount.self)
        data.balances = try all(Kind.balance, AccountBalance.self)
        data.bankTransactions = try all(Kind.transaction, BankTransaction.self)
        data.imports = try all(Kind.importRecord, ImportRecord.self)
        let sync = try records.first(where: { $0.kind == Kind.sync }).map { try dec.decode(SyncMetadata.self, from: $0.data) }
        return PersistedState(hasOnboarded: meta.hasOnboarded, isDemo: meta.isDemo, data: data, prefs: meta.prefs, sync: sync, mail: meta.mail)
    }
}
