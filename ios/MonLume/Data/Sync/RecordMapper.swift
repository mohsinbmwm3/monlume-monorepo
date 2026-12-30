import Foundation

/// Bidirectional mapping between the app's `FinanceData` and backend wire records.
///
/// Rules (see docs/sync-integration-matrix.md):
///  - iOS-owned fields are written from the domain; fields iOS doesn't model (status, linkedEntryId, installments, flows,
///    limit groups, issuer, ...) are carried over from the last server copy so an edit never erases them.
///  - Records iOS has no domain model for (extra bank accounts, balance history, non-card loans, corrections) are kept
///    verbatim in `SyncMetadata.remoteOnly` and never changed or deleted by this app.
///  - Money is exact Int64 minor units. Dates are IST calendar dates (time of day is not part of the wire format).
///  - Ids must satisfy the backend's opaque-id rule; a record that can't be expressed is reported, never altered.
enum RecordMapper {
    static let cashAccountID = "acct-cash", cashBalanceID = "bal-cash", planID = "plan"
    static func snapshotID(forCard id: String) -> String { "snap-" + id }
    static func valuationID(forHolding id: String) -> String { "val-" + id }

    struct Output {
        var records: [String: WireRecord] = [:]        // keyed by "kind/id"
        var unsyncable: [String] = []                  // domain ids that can't be expressed on the wire
    }

    static func key(_ kind: RecordKind, _ id: String) -> String { "\(kind.rawValue)/\(id)" }
    static func split(_ key: String) -> (RecordKind, String)? {
        guard let slash = key.firstIndex(of: "/"), let k = RecordKind(rawValue: String(key[..<slash])) else { return nil }
        return (k, String(key[key.index(after: slash)...]))
    }

    private static func ms(_ m: Money) -> MinorString { MinorString(m) }
    private static func d(_ date: Date) -> APIDate { APIDate(date: date) }
    private static func ts(_ date: Date) -> APITimestamp {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let raw = f.string(from: date)
        return APITimestamp(raw: raw, date: date)
    }

    // MARK: Domain → wire

    /// `prior` holds the last server copy of each record (for fields iOS doesn't own); `asOf` gives the timestamp to put on
    /// snapshot-type records whose content changed (unchanged ones keep their previous timestamp, so nothing churns).
    static func toWire(_ data: FinanceData, prior: [String: WireRecord], now: Date) -> Output {
        var out = Output()
        func add(_ kind: RecordKind, _ id: String, _ rec: WireRecord) { out.records[key(kind, id)] = rec }
        func ok(_ id: String) -> Bool { if OpaqueID.isValid(id) { return true }; out.unsyncable.append(id); return false }

        // Cash: one account + one ledger balance snapshot.
        if data.cash != .zero || prior[key(.balanceSnapshot, cashBalanceID)] != nil {
            var acct = BankAccountData(institutionName: "On this device", displayName: "Cash and bank balance", lastFour: nil, currency: "INR", accountType: "other")
            if case .bankAccount(let p)? = prior[key(.bankAccount, cashAccountID)] { acct = p }
            add(.bankAccount, cashAccountID, .bankAccount(acct))
            var bal = BalanceSnapshotData(accountId: cashAccountID, balanceMinor: ms(data.cash), currency: "INR", balanceType: "ledger",
                                          asOf: ts(now), provenance: .manual, sourceRef: nil)
            if case .balanceSnapshot(let p)? = prior[key(.balanceSnapshot, cashBalanceID)] {
                bal = p; bal.balanceMinor = ms(data.cash)
                if p.balanceMinor != bal.balanceMinor { bal.asOf = ts(now) }
            }
            add(.balanceSnapshot, cashBalanceID, .balanceSnapshot(bal))
        }

        for c in data.cards where ok(c.id) {
            var card = CreditCardData(name: c.name, issuer: nil, maskedSuffix: nil, currency: "INR", limitGroupId: nil)
            if case .creditCard(let p)? = prior[key(.creditCard, c.id)] { card = p; card.name = c.name }
            add(.creditCard, c.id, .creditCard(card))
            let sid = snapshotID(forCard: c.id)
            var snap = CardSnapshotData(cardId: c.id, currency: "INR", creditLimitMinor: c.limit.map(ms), remainingBilledMinor: ms(c.remainingBilled),
                                        postedUnbilledMinor: ms(c.postedUnbilled), futureEmiPrincipalMinor: ms(c.futureEMIPrincipal),
                                        pendingMinor: ms(c.pending), issuerStatedOutstandingMinor: nil, statementDate: nil,
                                        dueDate: c.dueDate.map(d), asOf: ts(now), provenance: c.provenance, sourceRef: nil)
            if case .cardSnapshot(let p)? = prior[key(.cardSnapshot, sid)] {
                let keepAsOf = p.asOf
                snap.issuerStatedOutstandingMinor = p.issuerStatedOutstandingMinor; snap.statementDate = p.statementDate; snap.sourceRef = p.sourceRef
                snap.asOf = keepAsOf
                if snap != p { snap.asOf = ts(now) }
            }
            add(.cardSnapshot, sid, .cardSnapshot(snap))
        }

        for e in data.entries where ok(e.id) {
            var t = CardTransactionData(cardId: e.cardID, date: d(e.date), title: e.title, amountMinor: ms(e.amount), kind: e.kind,
                                        category: e.category, sourceId: e.sourceID.isEmpty ? nil : e.sourceID, currency: "INR",
                                        provenance: e.provenance, status: nil, paidOn: nil, linkedEntryId: nil)
            if case .cardTransaction(let p)? = prior[key(.cardTransaction, e.id)] { t.status = p.status; t.paidOn = p.paidOn; t.linkedEntryId = p.linkedEntryId }
            add(.cardTransaction, e.id, .cardTransaction(t))
        }

        for s in data.sources where ok(s.id) {
            var doc = SourceDocumentData(title: s.title, statementDate: d(s.statementDate), note: s.note, contentSha256: nil, pageCount: nil)
            if case .sourceDocument(let p)? = prior[key(.sourceDocument, s.id)] { doc.contentSha256 = p.contentSha256; doc.pageCount = p.pageCount }
            add(.sourceDocument, s.id, .sourceDocument(doc))
        }

        for st in data.statements where ok(st.id) {
            let lines = st.lines.map { l in
                StatementLineData(id: l.id, statementId: st.id, cardId: l.cardID, date: d(l.date), title: l.title, amountMinor: ms(l.amount),
                                  direction: l.direction, category: l.category, provenance: l.provenance, sourceRef: l.sourceRef,
                                  linkedLineId: l.linkedLineID)
            }
            add(.statement, st.id, .statement(StatementData(cardId: st.cardID, currency: "INR", periodStart: d(st.periodStart), periodEnd: d(st.periodEnd),
                                                            dueDate: st.dueDate.map(d), openingMinor: ms(st.openingBalance),
                                                            printedClosingMinor: ms(st.printedClosingBalance), sourceId: st.sourceID,
                                                            provenance: st.provenance, lines: lines)))
        }

        for p in data.emiPlans where ok(p.id) {
            var loan = LoanData(name: p.name, lenderName: nil, cardId: p.cardID, currency: "INR", remainingPrincipalMinor: ms(p.remainingPrincipal),
                                annualRateBps: Int((p.annualRatePercent * 100).rounded()), monthsRemaining: p.monthsRemaining,
                                closureQuoteMinor: p.closureQuote.map(ms), closureQuoteDate: nil, status: "active", installments: nil, asOf: nil,
                                provenance: p.provenance)
            if case .loan(let prev)? = prior[key(.loan, p.id)] {
                loan.lenderName = prev.lenderName; loan.closureQuoteDate = prev.closureQuoteDate; loan.status = prev.status
                loan.installments = prev.installments; loan.asOf = prev.asOf
            }
            add(.loan, p.id, .loan(loan))
        }

        for h in data.holdings where ok(h.id) {
            var hold = InvestmentHoldingData(name: h.name, assetClass: h.assetClass, currency: "INR", costMinor: ms(h.cost), flows: nil, flowsComplete: nil, provenance: h.provenance)
            if case .investmentHolding(let prev)? = prior[key(.investmentHolding, h.id)] { hold.flows = prev.flows; hold.flowsComplete = prev.flowsComplete }
            add(.investmentHolding, h.id, .investmentHolding(hold))
            let vid = valuationID(forHolding: h.id)
            var val = ValuationSnapshotData(holdingId: h.id, valueMinor: ms(h.value), currency: "INR", asOf: ts(h.valuationDate), provenance: h.provenance, sourceRef: nil)
            if case .valuationSnapshot(let prev)? = prior[key(.valuationSnapshot, vid)] { val.sourceRef = prev.sourceRef }
            add(.valuationSnapshot, vid, .valuationSnapshot(val))
        }

        for g in data.goals where ok(g.id) {
            add(.goal, g.id, .goal(GoalData(title: g.title, currency: "INR", targetMinor: ms(g.target), allocatedMinor: ms(g.allocated), targetDate: g.targetDate.map(d))))
        }
        for n in data.snapshots where ok(n.id) {
            add(.netWorthSnapshot, n.id, .netWorthSnapshot(NetWorthSnapshotData(date: d(n.date), currency: "INR", cashMinor: ms(n.cash), portfolioMinor: ms(n.portfolio),
                                                                                portfolioCostMinor: ms(n.portfolioCost), cardExposureMinor: ms(n.cardExposure), provenance: n.provenance)))
        }
        let pl = data.plan
        add(.planAssumptions, planID, .planAssumptions(PlanAssumptionsData(currency: "INR", monthlyNetSalaryMinor: ms(pl.monthlyNetSalary),
            monthlyNonCardExpensesMinor: ms(pl.monthlyNonCardExpenses), cashReserveMinor: ms(pl.cashReserve), oneTimeBonusMinor: ms(pl.oneTimeBonus),
            includeBonus: pl.includeBonus, months: pl.months)))
        return out
    }

    // MARK: Wire → domain

    /// Applies server records to `data`. Returns the keys that were kept as remote-only because iOS has no model for them.
    /// Domain collections are rebuilt from `records` (the full mirror of live server records); local-only data
    /// (anything not on the server yet) must be merged by the caller via the outbox, not here.
    @discardableResult
    static func apply(_ records: [String: WireRecord], to data: inout FinanceData) -> [String] {
        var remoteOnly: [String] = []
        func date(_ a: APIDate) -> Date { a.date }
        var cards: [CardAccount] = [], entries: [LedgerEntry] = [], sources: [SourceDocument] = [], statements: [Statement] = []
        var emis: [EMIPlan] = [], holdings: [Holding] = [], goals: [Goal] = [], snaps: [NetWorthSnapshot] = []
        var latestSnap: [String: CardSnapshotData] = [:], latestVal: [String: ValuationSnapshotData] = [:]
        var cashRecord: BalanceSnapshotData?

        for (k, rec) in records {
            guard let (_, id) = split(k) else { continue }
            switch rec {
            case .cardSnapshot(let s):
                if let cur = latestSnap[s.cardId], cur.asOf.date >= s.asOf.date { break }
                latestSnap[s.cardId] = s
            case .valuationSnapshot(let v):
                if let cur = latestVal[v.holdingId], cur.asOf.date >= v.asOf.date { break }
                latestVal[v.holdingId] = v
            case .balanceSnapshot(let b):
                if id == cashBalanceID { cashRecord = b } else { remoteOnly.append(k) }
            case .bankAccount: if id != cashAccountID { remoteOnly.append(k) }
            case .creditCard: break
            case .cardTransaction(let t):
                entries.append(LedgerEntry(id: id, cardID: t.cardId, date: date(t.date), title: t.title, amount: t.amountMinor.money, kind: t.kind,
                                           category: t.category ?? "other", sourceID: t.sourceId ?? "", provenance: t.provenance))
            case .sourceDocument(let s):
                sources.append(SourceDocument(id: id, title: s.title, statementDate: date(s.statementDate), note: s.note ?? ""))
            case .statement(let s):
                let lines = s.lines.map { l in
                    StatementLine(id: l.id, statementID: id, cardID: l.cardId, date: date(l.date), title: l.title, amount: l.amountMinor.money,
                                  direction: l.direction, category: l.category, provenance: l.provenance, sourceRef: l.sourceRef ?? "", linkedLineID: l.linkedLineId)
                }
                statements.append(Statement(id: id, cardID: s.cardId, periodStart: date(s.periodStart), periodEnd: date(s.periodEnd), dueDate: s.dueDate.map(date),
                                            openingBalance: s.openingMinor.money, printedClosingBalance: s.printedClosingMinor.money, sourceID: s.sourceId,
                                            provenance: s.provenance, lines: lines))
            case .correction: remoteOnly.append(k)
            case .loan(let l):
                if let cardID = l.cardId {
                    emis.append(EMIPlan(id: id, cardID: cardID, name: l.name, remainingPrincipal: l.remainingPrincipalMinor.money,
                                        annualRatePercent: Double(l.annualRateBps ?? 0) / 100, monthsRemaining: l.monthsRemaining ?? 0,
                                        closureQuote: l.closureQuoteMinor?.money, provenance: l.provenance))
                } else { remoteOnly.append(k) }
            case .investmentHolding: break
            case .goal(let g):
                goals.append(Goal(id: id, title: g.title, target: g.targetMinor.money, allocated: g.allocatedMinor?.money ?? .zero, targetDate: g.targetDate.map(date)))
            case .netWorthSnapshot(let n):
                snaps.append(NetWorthSnapshot(id: id, date: date(n.date), cash: n.cashMinor.money, portfolio: n.portfolioMinor.money,
                                              portfolioCost: n.portfolioCostMinor.money, cardExposure: n.cardExposureMinor.money, provenance: n.provenance))
            case .planAssumptions(let p):
                if id == planID {
                    data.plan = PlanAssumptions(monthlyNetSalary: p.monthlyNetSalaryMinor.money, monthlyNonCardExpenses: p.monthlyNonCardExpensesMinor.money,
                                                cashReserve: p.cashReserveMinor.money, oneTimeBonus: p.oneTimeBonusMinor.money, includeBonus: p.includeBonus, months: p.months)
                } else { remoteOnly.append(k) }
            }
        }
        // Cards and holdings combine identity records with their latest snapshot/valuation.
        for (k, rec) in records {
            guard let (_, id) = split(k) else { continue }
            if case .creditCard(let c) = rec {
                let s = latestSnap[id]
                cards.append(CardAccount(id: id, name: c.name, limit: s?.creditLimitMinor?.money,
                                         remainingBilled: s?.remainingBilledMinor?.money ?? .zero, postedUnbilled: s?.postedUnbilledMinor?.money ?? .zero,
                                         futureEMIPrincipal: s?.futureEmiPrincipalMinor?.money ?? .zero, pending: s?.pendingMinor?.money ?? .zero,
                                         dueDate: s?.dueDate.map(date), provenance: s?.provenance ?? .unknown))
            }
            if case .investmentHolding(let h) = rec {
                let v = latestVal[id]
                holdings.append(Holding(id: id, name: h.name, assetClass: h.assetClass, cost: h.costMinor?.money ?? .zero,
                                        value: v?.valueMinor.money ?? .zero, valuationDate: v?.asOf.date ?? Date(timeIntervalSince1970: 0), provenance: v?.provenance ?? h.provenance))
            }
        }
        if let c = cashRecord { data.cash = c.balanceMinor.money }
        func byID<T: Identifiable>(_ a: [T]) -> [T] where T.ID == String { a.sorted { $0.id < $1.id } }
        data.cards = byID(cards); data.entries = byID(entries); data.sources = byID(sources); data.statements = byID(statements)
        data.emiPlans = byID(emis); data.holdings = byID(holdings); data.goals = byID(goals); data.snapshots = byID(snaps)
        return remoteOnly.sorted()
    }

    // MARK: Hashing

    /// Canonical bytes of a record for change detection. Snapshot timestamps are excluded so an unchanged record never looks edited.
    static func canonicalBytes(_ rec: WireRecord, includeAsOf: Bool = false) throws -> Data {
        var r = rec
        if !includeAsOf {
            let epoch = APITimestamp(raw: "1970-01-01T00:00:00.000Z", date: Date(timeIntervalSince1970: 0))
            switch rec {
            case .balanceSnapshot(var x): x.asOf = epoch; r = .balanceSnapshot(x)
            case .cardSnapshot(var x): x.asOf = epoch; r = .cardSnapshot(x)
            case .valuationSnapshot(var x): x.asOf = epoch; r = .valuationSnapshot(x)
            default: break
            }
        }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try enc.encode(WireRecordPayload(record: r))
    }
}

extension APITimestamp {
    /// For records the app creates (not decoded from the server).
    init(raw: String, date: Date) { self.raw = raw; self.date = date }
}
