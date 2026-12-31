import Foundation

/// Bidirectional mapping between the app's `FinanceData` and backend wire records.
///
/// Rules (see docs/sync-integration-matrix.md):
///  - iOS-owned fields are written from the domain; fields iOS doesn't model (status, linkedEntryId, installments, flows,
///    limit groups, issuer, ...) are carried over from the last server copy so an edit never erases them.
///  - Records iOS has no domain model for (non-card loans, corrections, other currencies, older card positions) are kept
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
        /// Keys whose content came from Gmail. They are in `records`, for merging on this device, but must not be uploaded.
        var held: Set<String> = []

        /// What may go to the server. A held record already there keeps the server's copy, so holding it doesn't read as a deletion.
        func uploadable(prior: [String: WireRecord]) -> [String: WireRecord] {
            var out = records
            for k in held { out[k] = prior[k] }
            return out
        }
    }

    /// What may be sent beyond the records every server accepts.
    struct Options: Equatable { var bankTransactions = false, statementDetails = false }

    /// The contract's list. Anything else would be refused.
    private static let documentProviders: Set = ["manual-import", "gmail"]

    static func key(_ kind: RecordKind, _ id: String) -> String { "\(kind.rawValue)/\(id)" }
    static func split(_ key: String) -> (RecordKind, String)? {
        guard let slash = key.firstIndex(of: "/"), let k = RecordKind(rawValue: String(key[..<slash])) else { return nil }
        return (k, String(key[key.index(after: slash)...]))
    }

    private static func ms(_ m: Money) -> MinorString { MinorString(m) }
    private static func d(_ date: Date) -> APIDate { APIDate(date: date) }
    private static func ts(_ date: Date) -> APITimestamp { APITimestamp(date: date) }
    /// The app has no "unknown" for these amounts and shows zero. If the server's copy says unknown and the app still shows zero,
    /// it stays unknown: an absent amount is never turned into a real zero.
    private static func keepUnknown(_ m: Money, _ prior: MinorString?) -> MinorString? { prior == nil && m == .zero ? nil : ms(m) }
    /// The app's totals are INR only. Records in another currency are preserved untouched and never added to them.
    private static func isINR(_ c: String?) -> Bool { c == nil || c == "INR" }

    // MARK: Current position records

    /// A card's position (and a holding's value) is its most recent snapshot, whichever client created it. Older ones are history.
    static func latestCardSnapshots(_ records: [String: WireRecord]) -> [String: (id: String, data: CardSnapshotData)] {
        var out: [String: (id: String, data: CardSnapshotData)] = [:]
        for (k, r) in records {
            guard case .cardSnapshot(let s) = r, isINR(s.currency), let (_, id) = split(k) else { continue }
            if let cur = out[s.cardId], (cur.data.asOf.date, cur.id) > (s.asOf.date, id) { continue }
            out[s.cardId] = (id, s)
        }
        return out
    }
    static func latestValuations(_ records: [String: WireRecord]) -> [String: (id: String, data: ValuationSnapshotData)] {
        var out: [String: (id: String, data: ValuationSnapshotData)] = [:]
        for (k, r) in records {
            guard case .valuationSnapshot(let v) = r, isINR(v.currency), let (_, id) = split(k) else { continue }
            if let cur = out[v.holdingId], (cur.data.asOf.date, cur.id) > (v.asOf.date, id) { continue }
            out[v.holdingId] = (id, v)
        }
        return out
    }

    // MARK: Domain → wire

    /// `prior` holds the last server copy of each record (for fields iOS doesn't own). Snapshot-type records whose content changed get
    /// `now` as their timestamp; unchanged ones keep theirs, so nothing churns. `tombstones` are ids that must never be reused.
    static func toWire(_ data: FinanceData, prior: [String: WireRecord], tombstones: Set<String> = [], now: Date, options: Options = Options()) -> Output {
        var out = Output()
        func add(_ kind: RecordKind, _ id: String, _ rec: WireRecord) { out.records[key(kind, id)] = rec }
        func ok(_ id: String) -> Bool { if OpaqueID.isValid(id) { return true }; out.unsyncable.append(id); return false }
        func fresh(_ kind: RecordKind, _ base: String) -> String {
            var id = base, n = 2
            while tombstones.contains(key(kind, id)) { id = "\(base)-\(n)"; n += 1 }
            return id
        }
        let positions = latestCardSnapshots(prior), valuations = latestValuations(prior)

        // Cash: one account + one ledger balance snapshot.
        let priorAccount = prior[key(.bankAccount, cashAccountID)], priorBalance = prior[key(.balanceSnapshot, cashBalanceID)]
        if data.cash != .zero || priorAccount != nil || priorBalance != nil {
            var acct = BankAccountData(institutionName: "On this device", displayName: "Cash and bank balance", lastFour: nil, currency: "INR", accountType: "other")
            if case .bankAccount(let p)? = priorAccount { acct = p }
            add(.bankAccount, cashAccountID, .bankAccount(acct))
        }
        if data.cash != .zero || priorBalance != nil {
            var bal = BalanceSnapshotData(accountId: cashAccountID, balanceMinor: ms(data.cash), currency: "INR", balanceType: "ledger",
                                          asOf: ts(now), provenance: .manual, sourceRef: nil)
            if case .balanceSnapshot(let p)? = priorBalance {
                bal = p; bal.balanceMinor = ms(data.cash)
                if p.balanceMinor != bal.balanceMinor { bal.asOf = ts(now) }
            }
            add(.balanceSnapshot, cashBalanceID, .balanceSnapshot(bal))
        }

        for a in data.bankAccounts where ok(a.id) {
            var acct = BankAccountData(institutionName: a.institution, displayName: a.name, lastFour: a.lastFour, currency: "INR", accountType: a.type)
            if case .bankAccount(let p)? = prior[key(.bankAccount, a.id)] { acct.currency = p.currency; if p.accountType == nil, a.type == "savings" { acct.accountType = nil } }
            add(.bankAccount, a.id, .bankAccount(acct))
        }
        for b in data.balances where ok(b.id) {
            var bal = BalanceSnapshotData(accountId: b.accountID, balanceMinor: ms(b.amount), currency: "INR", balanceType: b.isAvailable ? "available" : "ledger",
                                          asOf: ts(b.asOf), provenance: b.provenance, sourceRef: b.sourceID.isEmpty ? nil : b.sourceID)
            if case .balanceSnapshot(let p)? = prior[key(.balanceSnapshot, b.id)] {
                bal.currency = p.currency
                if APITimestamp.milliseconds(p.asOf.date) == APITimestamp.milliseconds(b.asOf) { bal.asOf = p.asOf }
            }
            add(.balanceSnapshot, b.id, .balanceSnapshot(bal))
        }

        // One that is already in the cloud stays managed even if the option is off here: leaving it out would read as a deletion.
        for t in data.bankTransactions where (options.bankTransactions || prior[key(.bankTransaction, t.id)] != nil) && ok(t.id) {
            var txn = BankTransactionData(accountId: t.accountID, date: d(t.date), title: t.title, amountMinor: ms(t.amount), direction: t.direction, category: t.category,
                                          balanceAfterMinor: t.balanceAfter.map(ms), sourceId: t.sourceID.isEmpty ? nil : t.sourceID, currency: "INR", provenance: t.provenance)
            if case .bankTransaction(let p)? = prior[key(.bankTransaction, t.id)] { txn.currency = p.currency; if p.category == nil, t.category == "other" { txn.category = nil } }
            add(.bankTransaction, t.id, .bankTransaction(txn))
        }

        for c in data.cards where ok(c.id) {
            var card = CreditCardData(name: c.name, issuer: nil, maskedSuffix: nil, currency: "INR", limitGroupId: nil)
            var known = false
            if case .creditCard(let p)? = prior[key(.creditCard, c.id)] { card = p; card.name = c.name; known = true }
            card.issuer = c.issuer?.label ?? card.issuer; card.maskedSuffix = c.lastFour ?? card.maskedSuffix
            add(.creditCard, c.id, .creditCard(card))

            var snap = CardSnapshotData(cardId: c.id, currency: "INR", creditLimitMinor: c.limit.map(ms), remainingBilledMinor: ms(c.remainingBilled),
                                        postedUnbilledMinor: ms(c.postedUnbilled), futureEmiPrincipalMinor: ms(c.futureEMIPrincipal),
                                        pendingMinor: ms(c.pending), issuerStatedOutstandingMinor: nil, statementDate: nil,
                                        dueDate: c.dueDate.map(d), asOf: ts(now), provenance: c.provenance, sourceRef: nil)
            if let (sid, p) = positions[c.id] {
                snap.currency = p.currency
                snap.remainingBilledMinor = keepUnknown(c.remainingBilled, p.remainingBilledMinor)
                snap.postedUnbilledMinor = keepUnknown(c.postedUnbilled, p.postedUnbilledMinor)
                snap.futureEmiPrincipalMinor = keepUnknown(c.futureEMIPrincipal, p.futureEmiPrincipalMinor)
                snap.pendingMinor = keepUnknown(c.pending, p.pendingMinor)
                snap.issuerStatedOutstandingMinor = p.issuerStatedOutstandingMinor; snap.statementDate = p.statementDate; snap.sourceRef = p.sourceRef
                snap.asOf = p.asOf
                if snap != p { snap.asOf = ts(now) }
                add(.cardSnapshot, sid, .cardSnapshot(snap))
            } else {
                // A card the server knows but has no position for stays that way until someone enters one.
                let untouched = known && c.limit == nil && c.exposure == .zero && c.pending == .zero && c.dueDate == nil && c.provenance == .unknown
                let sid = fresh(.cardSnapshot, snapshotID(forCard: c.id))
                if !untouched, ok(sid) { add(.cardSnapshot, sid, .cardSnapshot(snap)) }
            }
        }

        for e in data.entries where ok(e.id) {
            var t = CardTransactionData(cardId: e.cardID, date: d(e.date), title: e.title, amountMinor: ms(e.amount), kind: e.kind,
                                        category: e.category, sourceId: e.sourceID.isEmpty ? nil : e.sourceID, currency: "INR",
                                        provenance: e.provenance, status: nil, paidOn: nil, linkedEntryId: nil)
            if case .cardTransaction(let p)? = prior[key(.cardTransaction, e.id)] { t.currency = p.currency; t.status = p.status; t.paidOn = p.paidOn; t.linkedEntryId = p.linkedEntryId }
            add(.cardTransaction, e.id, .cardTransaction(t))
        }

        for s in data.sources where ok(s.id) {
            var doc = SourceDocumentData(title: s.title, statementDate: d(s.statementDate), note: s.note, contentSha256: s.contentSHA256, pageCount: nil)
            if case .sourceDocument(let p)? = prior[key(.sourceDocument, s.id)] { 
                // Source data can't be edited once it is there.
                doc.contentSha256 = p.contentSha256; doc.pageCount = p.pageCount; doc.provider = p.provider; doc.importedAt = p.importedAt
            } else if options.statementDetails, let r = data.imports.first(where: { $0.id == s.id }) { doc.provider = Self.documentProviders.contains(r.providerID) ? r.providerID : nil; doc.importedAt = ts(r.importedAt) }
            add(.sourceDocument, s.id, .sourceDocument(doc))
        }

        for st in data.statements where ok(st.id) {
            let lines = st.lines.map { l in
                StatementLineData(id: l.id, statementId: st.id, cardId: l.cardID, date: d(l.date), title: l.title, amountMinor: ms(l.amount),
                                  direction: l.direction, category: l.category, provenance: l.provenance, sourceRef: l.sourceRef,
                                  linkedLineId: l.linkedLineID)
            }
            var stored = StatementData(cardId: st.cardID, currency: "INR", periodStart: d(st.periodStart), periodEnd: d(st.periodEnd),
                                                            dueDate: st.dueDate.map(d), openingMinor: ms(st.openingBalance),
                                                            printedClosingMinor: ms(st.printedClosingBalance), sourceId: st.sourceID,
                                                            provenance: st.provenance, lines: lines)
            if case .statement(let p)? = prior[key(.statement, st.id)] {
                stored.minimumDueMinor = p.minimumDueMinor; stored.creditLimitMinor = p.creditLimitMinor; stored.availableLimitMinor = p.availableLimitMinor
            } else if options.statementDetails {
                stored.minimumDueMinor = st.minimumDue.map(ms); stored.creditLimitMinor = st.creditLimit.map(ms); stored.availableLimitMinor = st.availableLimit.map(ms)
            }
            add(.statement, st.id, .statement(stored))
        }

        for p in data.emiPlans where ok(p.id) {
            var loan = LoanData(name: p.name, lenderName: nil, cardId: p.cardID, currency: "INR", remainingPrincipalMinor: ms(p.remainingPrincipal),
                                annualRateBps: Int((p.annualRatePercent * 100).rounded()), monthsRemaining: p.monthsRemaining,
                                closureQuoteMinor: p.closureQuote.map(ms), closureQuoteDate: nil, status: "active", installments: nil, asOf: nil,
                                provenance: p.provenance)
            if case .loan(let prev)? = prior[key(.loan, p.id)] {
                loan.currency = prev.currency
                loan.lenderName = prev.lenderName; loan.closureQuoteDate = prev.closureQuoteDate; loan.status = prev.status
                loan.installments = prev.installments; loan.asOf = prev.asOf
                if prev.annualRateBps == nil, loan.annualRateBps == 0 { loan.annualRateBps = nil }              // unknown stays unknown
                if prev.monthsRemaining == nil, loan.monthsRemaining == 0 { loan.monthsRemaining = nil }
            }
            add(.loan, p.id, .loan(loan))
        }

        for h in data.holdings where ok(h.id) {
            var hold = InvestmentHoldingData(name: h.name, assetClass: h.assetClass, currency: "INR", costMinor: ms(h.cost), flows: nil, flowsComplete: nil, provenance: h.provenance)
            var known = false
            if case .investmentHolding(let prev)? = prior[key(.investmentHolding, h.id)] {
                // The app shows the valuation's provenance, so the holding's own provenance is left as the server has it.
                hold = prev; hold.name = h.name; hold.assetClass = h.assetClass; hold.costMinor = keepUnknown(h.cost, prev.costMinor); known = true
            }
            add(.investmentHolding, h.id, .investmentHolding(hold))
            var val = ValuationSnapshotData(holdingId: h.id, valueMinor: ms(h.value), currency: "INR", asOf: ts(h.valuationDate), provenance: h.provenance, sourceRef: nil)
            if let (vid, prev) = valuations[h.id] {
                val.currency = prev.currency; val.sourceRef = prev.sourceRef
                if APITimestamp.milliseconds(prev.asOf.date) == APITimestamp.milliseconds(h.valuationDate) { val.asOf = prev.asOf }
                add(.valuationSnapshot, vid, .valuationSnapshot(val))
            } else {
                let untouched = known && h.value == .zero && h.valuationDate == neverValued
                let vid = fresh(.valuationSnapshot, valuationID(forHolding: h.id))
                if !untouched, ok(vid) { add(.valuationSnapshot, vid, .valuationSnapshot(val)) }
            }
        }

        for g in data.goals where ok(g.id) {
            add(.goal, g.id, .goal(GoalData(title: g.title, currency: "INR", targetMinor: ms(g.target), allocatedMinor: ms(g.allocated), targetDate: g.targetDate.map(d))))
        }
        for n in data.snapshots where ok(n.id) {
            add(.netWorthSnapshot, n.id, .netWorthSnapshot(NetWorthSnapshotData(date: d(n.date), currency: "INR", cashMinor: ms(n.cash), portfolioMinor: ms(n.portfolio),
                                                                                portfolioCostMinor: ms(n.portfolioCost), cardExposureMinor: ms(n.cardExposure), provenance: n.provenance)))
        }
        // A plan nobody has filled in isn't data: uploading it would collide with the real plan from another device.
        let pl = data.plan
        if pl != FinanceData.empty.plan || prior[key(.planAssumptions, planID)] != nil {
            add(.planAssumptions, planID, .planAssumptions(PlanAssumptionsData(currency: "INR", monthlyNetSalaryMinor: ms(pl.monthlyNetSalary),
                monthlyNonCardExpensesMinor: ms(pl.monthlyNonCardExpenses), cashReserveMinor: ms(pl.cashReserve), oneTimeBonusMinor: ms(pl.oneTimeBonus),
                includeBonus: pl.includeBonus, months: pl.months)))
        }
        out.held = heldKeys(data, out.records)
        return out
    }

    // MARK: Records from Gmail stay on this device

    /// Everything that carries figures read from a Gmail attachment. Google's rules on keeping such data on a server haven't been settled for this
    /// app (docs/DATA-SOURCES.md), so there is deliberately no setting that uploads it.
    private static func heldKeys(_ data: FinanceData, _ records: [String: WireRecord]) -> Set<String> {
        let gmail = data.imports.filter { $0.providerID == "gmail" }
        guard let first = gmail.map(\.importedAt).min() else { return [] }
        let ids = Set(gmail.map(\.id)), others = data.imports.filter { $0.providerID != "gmail" }
        // Known only because of Gmail. Once a file is imported for the same card or account, its name and digits are known from that too.
        let cards = Set(gmail.filter { g in g.createdCard && !others.contains { $0.cardID == g.cardID } }.compactMap(\.cardID))
        let accounts = Set(gmail.filter { g in g.createdAccount && !others.contains { $0.accountID == g.accountID } }.compactMap(\.accountID))
        // Balance, limit and due date last came from Gmail.
        let positions = Set(data.cards.map(\.id).filter { id in data.imports.last { $0.cardID == id && $0.appliedCard != nil }.map { ids.contains($0.id) } ?? false })
        let cash = gmail.contains { $0.appliedCash != nil }
        var held = Set<String>()
        for (k, r) in records {
            let hold: Bool
            switch r {
            case .sourceDocument: hold = split(k).map { ids.contains($0.1) } ?? true
            case .statement(let x): hold = ids.contains(x.sourceId) || cards.contains(x.cardId)
            case .cardTransaction(let x): hold = x.sourceId.map(ids.contains) ?? false || cards.contains(x.cardId)
            case .bankTransaction(let x): hold = x.sourceId.map(ids.contains) ?? false || accounts.contains(x.accountId)
            case .balanceSnapshot(let x): hold = x.sourceRef.map(ids.contains) ?? false || accounts.contains(x.accountId) || (cash && x.accountId == cashAccountID)
            case .cardSnapshot(let x): hold = positions.contains(x.cardId) || cards.contains(x.cardId)
            case .creditCard: hold = split(k).map { cards.contains($0.1) } ?? true
            case .bankAccount: hold = split(k).map { accounts.contains($0.1) } ?? true
            case .loan(let x): hold = x.cardId.map(cards.contains) ?? false
            case .netWorthSnapshot(let x): hold = x.date.date > first.addingTimeInterval(-86_400)      // a total that includes them
            default: hold = false
            }
            if hold { held.insert(k) }
        }
        return held
    }

    // MARK: Wire → domain

    static let neverValued = Date(timeIntervalSince1970: 0)

    /// Applies server records to `data`. Returns the keys that were kept as remote-only because iOS has no model for them: extra bank
    /// accounts, older snapshots, non-card loans, corrections, and anything in a currency other than INR.
    /// Domain collections are rebuilt from `records` (the full mirror of live server records); local-only data
    /// (anything not on the server yet) must be merged by the caller via the outbox, not here.
    @discardableResult
    static func apply(_ records: [String: WireRecord], deleted: Set<String> = [], to data: inout FinanceData) -> [String] {
        var remoteOnly: [String] = []
        func date(_ a: APIDate) -> Date { a.date }
        var cards: [CardAccount] = [], entries: [LedgerEntry] = [], sources: [SourceDocument] = [], statements: [Statement] = []
        var emis: [EMIPlan] = [], holdings: [Holding] = [], goals: [Goal] = [], snaps: [NetWorthSnapshot] = []
        var bankTransactions: [BankTransaction] = []
        var cashRecord: BalanceSnapshotData?, accounts: [BankAccount] = [], balances: [AccountBalance] = []
        let positions = latestCardSnapshots(records), valuations = latestValuations(records)
        func foreignCard(_ id: String) -> Bool { if case .creditCard(let c)? = records[key(.creditCard, id)] { return !isINR(c.currency) }; return false }
        func modelledCard(_ id: String) -> Bool { records[key(.creditCard, id)] != nil && !foreignCard(id) }
        func modelledAccount(_ id: String) -> Bool { if id != cashAccountID, case .bankAccount(let a)? = records[key(.bankAccount, id)] { return isINR(a.currency) }; return false }
        func modelledHolding(_ id: String) -> Bool { if case .investmentHolding(let h)? = records[key(.investmentHolding, id)] { return isINR(h.currency) }; return false }

        for (k, rec) in records {
            guard let (_, id) = split(k) else { continue }
            switch rec {
            case .creditCard(let c):
                guard isINR(c.currency) else { remoteOnly.append(k); break }
                let s = positions[id]?.data
                cards.append(CardAccount(id: id, name: c.name, limit: s?.creditLimitMinor?.money,
                                         remainingBilled: s?.remainingBilledMinor?.money ?? .zero, postedUnbilled: s?.postedUnbilledMinor?.money ?? .zero,
                                         futureEMIPrincipal: s?.futureEmiPrincipalMinor?.money ?? .zero, pending: s?.pendingMinor?.money ?? .zero,
                                         dueDate: s?.dueDate.map(date), provenance: s?.provenance ?? .unknown,
                                         issuer: Issuer.allCases.first { $0.label == c.issuer } ?? data.cards.first { $0.id == id }?.issuer, lastFour: c.maskedSuffix))
            case .cardSnapshot(let s):
                if positions[s.cardId]?.id != id || !modelledCard(s.cardId) { remoteOnly.append(k) }
            case .investmentHolding(let h):
                guard isINR(h.currency) else { remoteOnly.append(k); break }
                let v = valuations[id]?.data
                holdings.append(Holding(id: id, name: h.name, assetClass: h.assetClass, cost: h.costMinor?.money ?? .zero,
                                        value: v?.valueMinor.money ?? .zero, valuationDate: v?.asOf.date ?? neverValued, provenance: v?.provenance ?? h.provenance))
            case .valuationSnapshot(let v):
                if valuations[v.holdingId]?.id != id || !modelledHolding(v.holdingId) { remoteOnly.append(k) }
            case .balanceSnapshot(let b):
                if id == cashBalanceID, isINR(b.currency) { cashRecord = b }
                else if isINR(b.currency), modelledAccount(b.accountId) {
                    let known = data.balances.first { $0.id == id }
                    balances.append(AccountBalance(id: id, accountID: b.accountId, asOf: b.asOf.date, amount: b.balanceMinor.money, provenance: b.provenance, sourceID: b.sourceRef ?? "",
                                                   isAvailable: b.balanceType == "available", adjustment: known?.amount == b.balanceMinor.money ? known?.adjustment : nil))
                } else { remoteOnly.append(k) }
            case .bankTransaction(let t):
                guard isINR(t.currency), modelledAccount(t.accountId) else { remoteOnly.append(k); break }
                bankTransactions.append(BankTransaction(id: id, accountID: t.accountId, date: date(t.date), title: t.title, amount: t.amountMinor.money, direction: t.direction,
                                                        category: t.category ?? "other", balanceAfter: t.balanceAfterMinor?.money, sourceID: t.sourceId ?? "", provenance: t.provenance))
            case .bankAccount(let a):
                if modelledAccount(id) { accounts.append(BankAccount(id: id, institution: a.institutionName, name: a.displayName, lastFour: a.lastFour, type: a.accountType ?? "savings")) }
                else if id != cashAccountID { remoteOnly.append(k) }
            case .cardTransaction(let t):
                guard isINR(t.currency), !foreignCard(t.cardId) else { remoteOnly.append(k); break }
                entries.append(LedgerEntry(id: id, cardID: t.cardId, date: date(t.date), title: t.title, amount: t.amountMinor.money, kind: t.kind,
                                           category: t.category ?? "other", sourceID: t.sourceId ?? "", provenance: t.provenance))
            case .sourceDocument(let s):
                sources.append(SourceDocument(id: id, title: s.title, statementDate: date(s.statementDate), note: s.note ?? "", contentSHA256: s.contentSha256 ?? data.sources.first { $0.id == id }?.contentSHA256))
            case .statement(let s):
                guard isINR(s.currency), !foreignCard(s.cardId) else { remoteOnly.append(k); break }
                let lines = s.lines.map { l in
                    StatementLine(id: l.id, statementID: id, cardID: l.cardId, date: date(l.date), title: l.title, amount: l.amountMinor.money,
                                  direction: l.direction, category: l.category, provenance: l.provenance, sourceRef: l.sourceRef ?? "", linkedLineID: l.linkedLineId)
                }
                let local = data.statements.first { $0.id == id }           // has the details if the server was too old for them
                statements.append(Statement(id: id, cardID: s.cardId, periodStart: date(s.periodStart), periodEnd: date(s.periodEnd), dueDate: s.dueDate.map(date),
                                            openingBalance: s.openingMinor.money, printedClosingBalance: s.printedClosingMinor.money, sourceID: s.sourceId,
                                            provenance: s.provenance, lines: lines, minimumDue: s.minimumDueMinor?.money ?? local?.minimumDue,
                                            creditLimit: s.creditLimitMinor?.money ?? local?.creditLimit, availableLimit: s.availableLimitMinor?.money ?? local?.availableLimit))
            case .correction: remoteOnly.append(k)
            case .loan(let l):
                if let cardID = l.cardId, isINR(l.currency), !foreignCard(cardID) {
                    emis.append(EMIPlan(id: id, cardID: cardID, name: l.name, remainingPrincipal: l.remainingPrincipalMinor.money,
                                        annualRatePercent: Double(l.annualRateBps ?? 0) / 100, monthsRemaining: l.monthsRemaining ?? 0,
                                        closureQuote: l.closureQuoteMinor?.money, provenance: l.provenance))
                } else { remoteOnly.append(k) }
            case .goal(let g):
                guard isINR(g.currency) else { remoteOnly.append(k); break }
                goals.append(Goal(id: id, title: g.title, target: g.targetMinor.money, allocated: g.allocatedMinor?.money ?? .zero, targetDate: g.targetDate.map(date)))
            case .netWorthSnapshot(let n):
                guard isINR(n.currency) else { remoteOnly.append(k); break }
                snaps.append(NetWorthSnapshot(id: id, date: date(n.date), cash: n.cashMinor.money, portfolio: n.portfolioMinor.money,
                                              portfolioCost: n.portfolioCostMinor.money, cardExposure: n.cardExposureMinor.money, provenance: n.provenance))
            case .planAssumptions(let p):
                if id == planID, isINR(p.currency) {
                    data.plan = PlanAssumptions(monthlyNetSalary: p.monthlyNetSalaryMinor.money, monthlyNonCardExpenses: p.monthlyNonCardExpensesMinor.money,
                                                cashReserve: p.cashReserveMinor.money, oneTimeBonus: p.oneTimeBonusMinor.money, includeBonus: p.includeBonus, months: p.months)
                } else { remoteOnly.append(k) }
            }
        }
        if let c = cashRecord { data.cash = c.balanceMinor.money }
        // What was already on screen keeps its order; new records follow by id.
        func ordered<T: Identifiable>(_ new: [T], like old: [T]) -> [T] where T.ID == String {
            let rank = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            return new.sorted { (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $1.id) }
        }
        data.cards = ordered(cards, like: data.cards); data.entries = ordered(entries, like: data.entries)
        data.sources = ordered(sources, like: data.sources); data.statements = ordered(statements, like: data.statements)
        data.emiPlans = ordered(emis, like: data.emiPlans); data.holdings = ordered(holdings, like: data.holdings)
        data.goals = ordered(goals, like: data.goals); data.snapshots = ordered(snaps, like: data.snapshots)
        data.bankAccounts = ordered(accounts, like: data.bankAccounts); data.balances = ordered(balances, like: data.balances)
        // Ones that were never sent stay as they are; they go when their account does. One deleted on another device goes here too.
        data.bankTransactions.removeAll { t in !accounts.contains { $0.id == t.accountID } || records[key(.bankTransaction, t.id)] != nil || deleted.contains(key(.bankTransaction, t.id)) }
        data.bankTransactions += bankTransactions.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        return remoteOnly.sorted()
    }

    // MARK: Hashing

    /// Bytes stored and sent for a record: sorted keys, absent optionals omitted.
    static func canonicalBytes(_ rec: WireRecord) throws -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try enc.encode(WireRecordPayload(record: rec))
    }

    /// Content identity for change detection. Position timestamps are excluded so an unchanged record never looks edited, a valuation's
    /// date is compared as an instant, and fields the server fills with defaults compare equal to those defaults.
    static func hash(_ rec: WireRecord) -> String? {
        let epoch = APITimestamp(date: neverValued)
        var r = rec
        switch rec {
        case .bankAccount(var x): x.currency = x.currency ?? "INR"; x.accountType = x.accountType ?? "savings"; r = .bankAccount(x)
        case .balanceSnapshot(var x): x.asOf = epoch; x.currency = x.currency ?? "INR"; r = .balanceSnapshot(x)
        case .bankTransaction(var x): x.currency = x.currency ?? "INR"; x.category = x.category ?? "other"; r = .bankTransaction(x)
        case .creditCard(var x): x.currency = x.currency ?? "INR"; r = .creditCard(x)
        case .cardSnapshot(var x): x.asOf = epoch; x.currency = x.currency ?? "INR"; r = .cardSnapshot(x)
        case .cardTransaction(var x): x.currency = x.currency ?? "INR"; x.category = x.category ?? "other"; r = .cardTransaction(x)
        case .sourceDocument(var x): x.note = x.note ?? ""; r = .sourceDocument(x)
        case .statement(var x):
            x.currency = x.currency ?? "INR"
            for i in x.lines.indices { x.lines[i].sourceRef = x.lines[i].sourceRef ?? "" }
            r = .statement(x)
        case .correction(var x): x.createdBy = x.createdBy ?? "user"; r = .correction(x)
        case .loan(var x): x.currency = x.currency ?? "INR"; x.status = x.status ?? "active"; r = .loan(x)
        case .investmentHolding(var x): x.currency = x.currency ?? "INR"; r = .investmentHolding(x)
        case .valuationSnapshot(var x): x.asOf = APITimestamp(date: x.asOf.date); x.currency = x.currency ?? "INR"; r = .valuationSnapshot(x)
        case .goal(var x): x.currency = x.currency ?? "INR"; x.allocatedMinor = x.allocatedMinor ?? MinorString(0); r = .goal(x)
        case .netWorthSnapshot(var x): x.currency = x.currency ?? "INR"; r = .netWorthSnapshot(x)
        case .planAssumptions(var x): x.currency = x.currency ?? "INR"; r = .planAssumptions(x)
        }
        return (try? canonicalBytes(r)).map { Hashing.sha256Hex($0) }
    }
}

extension FinanceData {
    /// Gives a record a new id and repoints everything that refers to it. Used when the cloud copy was deleted (its id can't be reused)
    /// and the user chose to keep theirs. Returns false for kinds whose id isn't stored in the app's data.
    mutating func renameRecord(_ kind: RecordKind, from old: String, to new: String, mint: () -> String) -> Bool {
        switch kind {
        case .creditCard:
            guard let i = cards.firstIndex(where: { $0.id == old }) else { return false }
            cards[i].id = new
            for j in entries.indices where entries[j].cardID == old { entries[j].cardID = new }
            for j in emiPlans.indices where emiPlans[j].cardID == old { emiPlans[j].cardID = new }
            // Statements can't be edited on the server, so ones that move to the new card become new records too.
            for j in statements.indices where statements[j].cardID == old {
                statements[j].cardID = new
                for l in statements[j].lines.indices { statements[j].lines[l].cardID = new }
                _ = renameRecord(.statement, from: statements[j].id, to: mint(), mint: mint)
            }
        case .statement:
            guard let i = statements.firstIndex(where: { $0.id == old }) else { return false }
            statements[i].id = new
            for l in statements[i].lines.indices { statements[i].lines[l].statementID = new }
        case .cardTransaction:
            guard let i = entries.firstIndex(where: { $0.id == old }) else { return false }
            entries[i].id = new
        case .sourceDocument:
            guard let i = sources.firstIndex(where: { $0.id == old }) else { return false }
            sources[i].id = new
            for j in entries.indices where entries[j].sourceID == old { entries[j].sourceID = new }
        case .loan:
            guard let i = emiPlans.firstIndex(where: { $0.id == old }) else { return false }
            emiPlans[i].id = new
        case .investmentHolding:
            guard let i = holdings.firstIndex(where: { $0.id == old }) else { return false }
            holdings[i].id = new
        case .goal:
            guard let i = goals.firstIndex(where: { $0.id == old }) else { return false }
            goals[i].id = new
        case .netWorthSnapshot:
            guard let i = snapshots.firstIndex(where: { $0.id == old }) else { return false }
            snapshots[i].id = new
        case .bankAccount:
            guard let i = bankAccounts.firstIndex(where: { $0.id == old }) else { return false }
            bankAccounts[i].id = new
            for j in balances.indices where balances[j].accountID == old { balances[j].accountID = new }
            for j in bankTransactions.indices where bankTransactions[j].accountID == old { bankTransactions[j].accountID = new }
        case .balanceSnapshot:
            guard let i = balances.firstIndex(where: { $0.id == old }) else { return false }
            balances[i].id = new
        case .bankTransaction:
            guard let i = bankTransactions.firstIndex(where: { $0.id == old }) else { return false }
            bankTransactions[i].id = new
        case .cardSnapshot, .valuationSnapshot, .correction, .planAssumptions: return false
        }
        return true
    }
}
