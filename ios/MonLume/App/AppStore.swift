import Foundation
import Observation

@Observable
final class AppStore {
    var hasOnboarded: Bool
    var isDemo: Bool
    var data: FinanceData
    var prefs: Preferences

    /// Set when the store couldn't be read. While set, nothing is saved, so unreadable data is never overwritten.
    var storeFailure: StoreFailure?
    /// Last save error, surfaced in the UI rather than ignored.
    var saveError: String?
    /// Cloud-sync bookkeeping, persisted in the same commit as `data`. nil until the user turns sync on.
    var sync: SyncMetadata?
    /// Gmail bookkeeping, or nil when Gmail isn't connected.
    var mail: MailScanState?

    @ObservationIgnored private var repo: FinanceRepository
    var encryptsAtRest: Bool { repo.encryptsAtRest }

    init(repo: FinanceRepository = FileRepository()) {
        self.repo = repo
        hasOnboarded = false; isDemo = false; data = .empty; prefs = Preferences()
        switch repo.load() {
        case .empty: break
        case .failed(let f): storeFailure = f
        case .loaded(let s):
            hasOnboarded = s.hasOnboarded; isDemo = s.isDemo; data = s.data; prefs = s.prefs; sync = s.sync; mail = s.mail
            // Demo state saved before history existed: add the fictional demo snapshots.
            if isDemo && data.snapshots.isEmpty { data.snapshots = DemoSeed.snapshots() }
            if isDemo && data.statements.isEmpty {
                let seed = DemoSeed.make()
                data.statements = seed.statements
                data.sources = seed.sources.filter { src in !data.sources.contains { $0.id == src.id } } + data.sources
            }
            if !isDemo { data.asOf = Date() }      // real data is "as of now"; demo stays fixed
        }
    }

    /// Persists the current state. Refuses while the store is in a failed state, and reports (never hides) errors.
    /// Returns false when nothing was written, so sync never treats an unsaved step as durable.
    @discardableResult
    func save() -> Bool {
        guard storeFailure == nil else { return false }
        do {
            if var meta = sync, !isDemo { SyncCapture.capture(data: data, meta: &meta); sync = meta }   // outbox entry and data change commit together
            try repo.save(PersistedState(hasOnboarded: hasOnboarded, isDemo: isDemo, data: data, prefs: prefs, sync: sync, mail: mail))
            saveError = nil
            return true
        } catch {
            saveError = "Your latest change couldn't be saved. It's still on screen, but may be lost if the app closes."
            return false
        }
    }

    /// Switches to another repository (for example the encrypted vault after unlock) and loads from it.
    /// Returns false, leaving `storeFailure` set, if it can't be read.
    @discardableResult
    func attach(_ repository: FinanceRepository) -> Bool {
        repo = repository
        return retryLoad()
    }

    /// Drops all in-memory financial data and blocks saving. Persisted data is untouched. Used on lock.
    func clearForLock(_ failure: StoreFailure) {
        data = .empty; hasOnboarded = true; isDemo = false; prefs = Preferences(); sync = nil; mail = nil
        storeFailure = failure
    }

    /// After an unreadable store: re-read it (e.g. after the device is unlocked).
    func retryLoad() -> Bool {
        switch repo.load() {
        case .failed(let f): storeFailure = f; return false
        case .empty: storeFailure = nil; return true
        case .loaded(let s):
            hasOnboarded = s.hasOnboarded; isDemo = s.isDemo; data = s.data; prefs = s.prefs; sync = s.sync; mail = s.mail; storeFailure = nil
            return true
        }
    }

    /// Explicit user choice after an unreadable store: the unreadable file is kept aside (never deleted) and a new,
    /// empty store starts. Returns a description of what was kept.
    @discardableResult
    func startFreshKeepingUnreadable() -> String? {
        do {
            let kept = try repo.setAsideUnreadable()
            storeFailure = nil; hasOnboarded = false; isDemo = false; data = .empty; prefs = Preferences(); sync = nil; mail = nil
            return kept
        } catch {
            saveError = "The unreadable data couldn't be moved aside, so nothing was changed."
            return nil
        }
    }

    // MARK: Lifecycle

    // Replacing the whole data set also unlinks sync: otherwise the next capture would read "everything is gone" as deletions to
    // send to the cloud.
    func startDemo() { sync = nil; mail = nil; data = DemoSeed.make(); isDemo = true; hasOnboarded = true; save() }
    func startEmpty() { sync = nil; mail = nil; data = .empty; data.asOf = Date(); isDemo = false; hasOnboarded = true; save() }
    func resetDemo() { sync = nil; mail = nil; data = DemoSeed.make(); isDemo = true; save() }
    func deleteAllData() {
        do { try repo.wipe() } catch { saveError = "Stored data couldn't be removed. Nothing was changed."; return }
        data = .empty; isDemo = false; hasOnboarded = false; prefs = Preferences(); sync = nil; mail = nil; storeFailure = nil
    }

    // MARK: Mutations (each one persists; views re-derive everything from `data`)

    @discardableResult
    func recordPayment(_ amount: Money, cardID: String, from accountID: String? = nil, date: Date = Date()) -> Bool {
        let oldCash = data.cash
        guard Calculators.applyPayment(amount, toCard: cardID, from: accountID, date: date, in: &data) else { return false }
        if let c = card(cardID) { stamp(BalanceOrigin.key(card: cardID), .calculated, c.remainingBilled, asOf: date) }
        if data.cash != oldCash { stamp(BalanceOrigin.cashKey, .calculated, data.cash, asOf: date) }
        data.entries.insert(LedgerEntry(id: UUID().uuidString, cardID: cardID, date: date, title: "Payment recorded by you",
                                        amount: amount, kind: .payment, category: "Transfer", sourceID: "manual",
                                        provenance: .manual), at: 0)
        save(); return true
    }

    func updateCard(_ card: CardAccount) {
        guard let i = data.cards.firstIndex(where: { $0.id == card.id }) else { return }
        var c = card; if c.provenance == .demo { c.provenance = .manual }
        data.cards[i] = c; stamp(BalanceOrigin.key(card: c.id), .manual, c.remainingBilled); save()
    }

    func addCard(name: String, limit: Money?, billed: Money) {
        let id = UUID().uuidString
        stamp(BalanceOrigin.key(card: id), .manual, billed)
        data.cards.append(CardAccount(id: id, name: name, limit: limit, remainingBilled: billed,
                                      postedUnbilled: .zero, futureEMIPrincipal: .zero, pending: .zero,
                                      dueDate: nil, provenance: .manual))
        save()
    }

    func setClosureQuote(planID: String, quote: Money?) {
        guard let i = data.emiPlans.firstIndex(where: { $0.id == planID }) else { return }
        data.emiPlans[i].closureQuote = quote
        data.emiPlans[i].provenance = quote == nil ? .estimated : .manual
        save()
    }

    func updateHolding(id: String, value: Money, date: Date) {
        guard let i = data.holdings.firstIndex(where: { $0.id == id }) else { return }
        data.holdings[i].value = value; data.holdings[i].valuationDate = date; data.holdings[i].provenance = .manual
        save()
    }

    func addHolding(name: String, assetClass: String, cost: Money, value: Money) {
        data.holdings.append(Holding(id: UUID().uuidString, name: name, assetClass: assetClass, cost: cost, value: value,
                                     valuationDate: Date(), provenance: .manual))
        save()
    }

    /// Stores today's balances as a dated snapshot (replacing one from the same day).
    func saveSnapshot(date: Date = Date()) {
        let p = Calculators.portfolio(data.holdings)
        let cal = Calendar.current
        data.snapshots.removeAll { cal.isDate($0.date, inSameDayAs: date) }
        data.snapshots.append(NetWorthSnapshot(id: UUID().uuidString, date: date, cash: data.totalCash, portfolio: p.value,
                                               portfolioCost: p.cost, cardExposure: exposure, provenance: .manual))
        if !isDemo { data.asOf = date }     // demo keeps its fixed as-of date
        save()
    }

    func updateCash(_ cash: Money) { data.cash = cash; stamp(BalanceOrigin.cashKey, .manual, cash); save() }
    func updatePlan(_ plan: PlanAssumptions) { data.plan = plan; save() }
    func updateGoal(_ goal: Goal) {
        if let i = data.goals.firstIndex(where: { $0.id == goal.id }) { data.goals[i] = goal } else { data.goals.append(goal) }
        save()
    }
    func recategorise(entryID: String, category: String) {
        guard let i = data.entries.firstIndex(where: { $0.id == entryID }) else { return }
        data.entries[i].category = category; data.entries[i].provenance = .manual; save()
    }
    func setPrefs(_ p: Preferences) { prefs = p; save() }

    // MARK: Imports

    /// Imported data is real, so it is only accepted into an encrypted store that isn't showing the demo.
    var canImport: Bool { encryptsAtRest && !isDemo && storeFailure == nil }

    /// Runs one change to the data and keeps it only if it could be saved: a failed import leaves nothing behind, on screen or on disk.
    func commit<T>(_ change: (inout FinanceData) throws -> T) throws -> T {
        guard canImport else { throw ImportStoreError.needsVault }
        let before = data, beforeSync = sync
        var next = data
        let result = try change(&next)
        data = next
        guard save() else { data = before; sync = beforeSync; throw ImportStoreError.notSaved }
        return result
    }
    /// Replaces everything with a backup, or changes nothing. Sync is unlinked, as for any whole replacement: what the backup doesn't have
    /// must not reach the cloud as deletions.
    func restore(_ a: BackupArchive) throws {
        guard canImport else { throw ImportStoreError.needsVault }
        let before = (data, prefs, sync)
        data = a.data; prefs = a.prefs; sync = nil
        guard save() else { (data, prefs, sync) = before; throw ImportStoreError.notSaved }
    }
    func undoImport(_ id: String) throws { _ = try commit { ImportPlanner.undo(id, in: &$0) } }

    private func stamp(_ key: String, _ kind: BalanceOrigin.Kind, _ amount: Money, asOf: Date = Date()) {
        data.origins[key] = BalanceOrigin(kind: kind, amount: amount, asOf: asOf, updatedAt: Date(), sourceID: nil)
    }
    /// Where a card's billed balance came from. Falls back to the record's own provenance when nothing newer is known, for example after another
    /// device changed it.
    func origin(card c: CardAccount) -> BalanceOrigin {
        if let o = data.origins[BalanceOrigin.key(card: c.id)], o.amount == c.remainingBilled { return o }
        return BalanceOrigin(kind: sync?.enabled == true && c.provenance != .demo ? .synced : Self.kind(c.provenance), amount: c.remainingBilled)
    }
    var cashOrigin: BalanceOrigin {
        if let o = data.origins[BalanceOrigin.cashKey], o.amount == data.cash { return o }
        return BalanceOrigin(kind: isDemo ? .demo : sync?.enabled == true ? .synced : .manual, amount: data.cash)
    }
    func origin(balance b: AccountBalance) -> BalanceOrigin {
        let record = data.imports.first { $0.id == b.sourceID }
        return BalanceOrigin(kind: b.adjustment != nil || b.provenance == .estimated ? .calculated : record != nil ? (record!.providerID == MessagePlanner.providerID ? .message : record!.providerID == AccountAggregatorProvider.id ? .provider : .imported) : sync?.enabled == true ? .synced : Self.kind(b.provenance),
                             amount: b.amount, asOf: b.asOf, updatedAt: record?.importedAt, sourceID: b.sourceID)
    }
    private static func kind(_ p: Provenance) -> BalanceOrigin.Kind {
        switch p { case .demo: .demo; case .verified: .imported; case .manual: .manual; case .estimated: .calculated; case .unknown: .unknown }
    }

    // MARK: Display (single choke point for the hide-balances preference)

    static let mask = "₹ ••••••"
    /// Text for an amount, masked when balances are hidden. Use this in any string interpolation.
    func display(_ m: Money, _ style: MoneyStyle = .full) -> String {
        if prefs.hideBalances { return Self.mask }
        return style == .full ? MoneyFormat.fullString(m) : MoneyFormat.abbreviatedString(m)
    }
    /// VoiceOver text for an amount.
    func spoken(_ m: Money) -> String { prefs.hideBalances ? "Balance hidden" : MoneyFormat.fullString(m) }

    // MARK: Derived

    func costOfCredit(period: Reconciliation.PeriodFilter = Reconciliation.PeriodFilter(), cardID: String? = nil,
                      grouping: Reconciliation.Grouping = .month) -> Reconciliation.CostOfCredit {
        Reconciliation.costOfCredit(statements: data.statements, cards: data.cards, period: period, cardID: cardID, grouping: grouping)
    }

    var exposure: Money { Calculators.totalExposure(data.cards) }
    var netWorth: Calculators.NetWorth { Calculators.netWorth(data) }
    var portfolio: Calculators.PortfolioSummary { Calculators.portfolio(data.holdings) }
    var funding: Calculators.Funding { Calculators.funding(cash: data.totalCash, exposure: exposure, plan: data.plan) }
    var isEmpty: Bool { data.cards.isEmpty && data.holdings.isEmpty && data.bankAccounts.isEmpty && data.cash == .zero }
    func card(_ id: String) -> CardAccount? { data.cards.first { $0.id == id } }
    func source(_ id: String) -> SourceDocument? { data.sources.first { $0.id == id } }
}

enum ImportStoreError: Error, Equatable {
    case needsVault, notSaved
    var userMessage: String {
        switch self {
        case .needsVault: "Set up the encrypted vault first. Statements are only stored encrypted."
        case .notSaved: "The import couldn't be saved, so nothing was changed. Try again."
        }
    }
}
