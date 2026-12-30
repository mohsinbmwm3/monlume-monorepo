import Foundation

/// Statement reconciliation and the Cost of Credit engine. Pure and deterministic; the rules are specified in
/// contracts/API_CONTRACT.md and cross-checked against contracts/fixtures by tests.
///
/// Principles:
///  - Original printed totals are never overwritten. MonLume's computed figures sit beside them.
///  - Payments are never allocated to principal or interest. A payment is a credit on the statement, nothing more.
///  - A discrepancy or a missing statement is reported, never smoothed over.
enum Reconciliation {

    /// Fixed calendar so month and quarter boundaries don't shift with the device time zone.
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }()

    // MARK: Statement totals

    struct StatementTotals: Equatable {
        var opening: Money
        var purchases = Money.zero
        var payments = Money.zero
        var refunds = Money.zero
        var interest = Money.zero
        var fees = Money.zero
        var taxes = Money.zero
        var reversals = Money.zero
        var emiConversions = Money.zero          // credit: purchase moved out of the billed balance into future EMI principal
        var emiInstalments = Money.zero          // debit: billed instalment principal
        var adjustmentsDebit = Money.zero
        var adjustmentsCredit = Money.zero
        var totalDebits = Money.zero
        var totalCredits = Money.zero
        /// opening + debits − credits
        var computedClosing: Money { opening + totalDebits - totalCredits }
        /// Interest + fees + taxes − reversals for this statement. Billed, not necessarily paid.
        var netCharges: Money { interest + fees + taxes - reversals }
    }

    static func totals(for s: Statement) -> StatementTotals {
        var t = StatementTotals(opening: s.openingBalance)
        for l in s.lines {
            switch l.category {
            case .purchase: t.purchases += l.amount
            case .payment: t.payments += l.amount
            case .refund: t.refunds += l.amount
            case .financeInterest: t.interest += l.amount
            case .lateFee, .emiProcessingFee, .annualFee, .forexMarkup, .otherFee: t.fees += l.amount
            case .gst: t.taxes += l.amount
            case .reversal: t.reversals += l.amount
            case .emiConversion: t.emiConversions += l.amount
            case .emiInstalment: t.emiInstalments += l.amount
            case .adjustment:
                if l.direction == .debit { t.adjustmentsDebit += l.amount } else { t.adjustmentsCredit += l.amount }
            }
            if l.direction == .debit { t.totalDebits += l.amount } else { t.totalCredits += l.amount }
        }
        return t
    }

    // MARK: Reconciliation

    enum Status: String, Codable {
        case reconciled, mismatch, missingStatement, continuityBreak, estimated
        /// Highest-priority problem first.
        var label: String {
            switch self {
            case .reconciled: "Reconciled"
            case .mismatch: "Totals don't match"
            case .missingStatement: "Statement missing"
            case .continuityBreak: "Opening ≠ previous closing"
            case .estimated: "Contains estimates"
            }
        }
        var symbol: String {
            switch self {
            case .reconciled: "checkmark.seal.fill"
            case .mismatch: "exclamationmark.triangle.fill"
            case .missingStatement: "calendar.badge.exclamationmark"
            case .continuityBreak: "link.badge.plus"
            case .estimated: "questionmark.circle.fill"
            }
        }
        var needsReview: Bool { self != .reconciled }
    }

    struct Result: Identifiable, Equatable {
        var id: String { statementID }
        var statementID: String
        var cardID: String
        var totals: StatementTotals
        var printedClosing: Money
        /// printed − computed. Non-zero means the listed lines don't explain the printed closing balance.
        var closingDifference: Money
        /// opening − previous printed closing, only when the previous month's statement is present.
        var openingDifference: Money?
        var missingMonthsBefore: Int
        /// opening − previous printed closing across a gap: activity in missing statements that cannot be attributed.
        var gapDifference: Money?
        var estimatedLineCount: Int
        var status: Status
        var issues: [String]
    }

    /// Reconciles each card's statements in date order.
    static func reconcile(_ statements: [Statement]) -> [Result] {
        var results: [Result] = []
        for (_, group) in Dictionary(grouping: statements, by: \.cardID) {
            let sorted = group.sorted { $0.periodEnd < $1.periodEnd }
            var prev: Statement?
            for s in sorted {
                let t = totals(for: s)
                let diff = s.printedClosingBalance - t.computedClosing
                var missing = 0
                var openingDiff: Money?
                var gapDiff: Money?
                if let prev {
                    missing = max(s.monthIndex - prev.monthIndex - 1, 0)
                    let od = s.openingBalance - prev.printedClosingBalance
                    if missing == 0 { openingDiff = od } else { gapDiff = od }
                }
                let est = s.lines.filter { $0.provenance == .estimated || $0.provenance == .unknown }.count
                var issues: [String] = []
                if diff.paise != 0 {
                    issues.append("Printed closing balance differs from the listed lines by \(MoneyFormat.fullString(diff)). Some lines may be missing or mis-read.")
                }
                if missing > 0 {
                    issues.append("\(missing) earlier statement\(missing == 1 ? "" : "s") missing. The opening balance differs from the last known closing by \(MoneyFormat.fullString(gapDiff ?? .zero)), which can't be attributed to any evidence.")
                }
                if let od = openingDiff, od.paise != 0 {
                    issues.append("Opening balance differs from the previous statement's closing by \(MoneyFormat.fullString(od)).")
                }
                if est > 0 { issues.append("\(est) line\(est == 1 ? " is" : "s are") estimated rather than verified.") }
                let status: Status =
                    diff.paise != 0 ? .mismatch :
                    missing > 0 ? .missingStatement :
                    (openingDiff?.paise ?? 0) != 0 ? .continuityBreak :
                    est > 0 ? .estimated : .reconciled
                results.append(Result(statementID: s.id, cardID: s.cardID, totals: t, printedClosing: s.printedClosingBalance,
                                      closingDifference: diff, openingDifference: openingDiff, missingMonthsBefore: missing,
                                      gapDifference: gapDiff, estimatedLineCount: est, status: status, issues: issues))
                prev = s
            }
        }
        return results.sorted { ($0.cardID, $0.statementID) < ($1.cardID, $1.statementID) }
    }

    // MARK: De-duplication

    struct DedupeResult {
        var kept: [(line: StatementLine, statementDate: Date)]
        var duplicates: [StatementLine]
    }

    /// Collapses the same transaction appearing on two different statements (overlapping exports, re-imports).
    /// Identical lines inside ONE statement are legitimate and kept. Opening balances are not lines, so a balance
    /// carried forward is never counted twice. EMI conversions are a credit against the original purchase, and the
    /// purchase is the only spend, so a converted purchase is not counted again.
    static func deduplicate(_ statements: [Statement]) -> DedupeResult {
        var seen: [String: String] = [:]
        var kept: [(StatementLine, Date)] = []
        var dups: [StatementLine] = []
        for s in statements.sorted(by: { ($0.periodEnd, $0.id) < ($1.periodEnd, $1.id) }) {
            for l in s.lines {
                let key = l.dedupeKey
                if let first = seen[key], first != s.id { dups.append(l) }
                else { seen[key] = s.id; kept.append((l, s.periodEnd)) }
            }
        }
        return DedupeResult(kept: kept.map { (line: $0.0, statementDate: $0.1) }, duplicates: dups)
    }

    // MARK: Period filters

    struct PeriodFilter: Equatable {
        enum Kind: String, CaseIterable, Identifiable {
            case month = "Month", quarter = "Quarter", year = "Year", lifetime = "Lifetime", custom = "Custom"
            var id: String { rawValue }
        }
        var kind: Kind = .lifetime
        var anchor: Date = Date()
        var customStart: Date = Date()
        var customEnd: Date = Date()

        /// Half-open [start, end). nil = lifetime.
        var interval: DateInterval? {
            let cal = Reconciliation.calendar
            switch kind {
            case .lifetime: return nil
            case .month:
                guard let s = cal.dateInterval(of: .month, for: anchor) else { return nil }
                return s
            case .quarter:
                let c = cal.dateComponents([.year, .month], from: anchor)
                let qStartMonth = ((c.month! - 1) / 3) * 3 + 1
                guard let s = cal.date(from: DateComponents(year: c.year, month: qStartMonth, day: 1)),
                      let e = cal.date(byAdding: .month, value: 3, to: s) else { return nil }
                return DateInterval(start: s, end: e)
            case .year: return cal.dateInterval(of: .year, for: anchor)
            case .custom:
                let s = cal.startOfDay(for: min(customStart, customEnd))
                guard let e = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(customStart, customEnd))) else { return nil }
                return DateInterval(start: s, end: e)
            }
        }
        func contains(_ d: Date) -> Bool {
            guard let i = interval else { return true }
            return d >= i.start && d < i.end
        }
        var label: String {
            let cal = Reconciliation.calendar
            switch kind {
            case .lifetime: return "Lifetime"
            case .month: return anchor.formatted(.dateTime.month(.wide).year())
            case .quarter:
                let c = cal.dateComponents([.year, .month], from: anchor)
                return "Q\(((c.month! - 1) / 3) + 1) \(c.year!)"
            case .year: return String(cal.component(.year, from: anchor))
            case .custom: return "\(min(customStart, customEnd).short) to \(max(customStart, customEnd).short)"
            }
        }
        /// Moves the anchor one period earlier (-1) or later (+1). No-op for lifetime and custom.
        func shifted(_ n: Int) -> PeriodFilter {
            var f = self
            let cal = Reconciliation.calendar
            switch kind {
            case .month: f.anchor = cal.date(byAdding: .month, value: n, to: anchor) ?? anchor
            case .quarter: f.anchor = cal.date(byAdding: .month, value: 3 * n, to: anchor) ?? anchor
            case .year: f.anchor = cal.date(byAdding: .year, value: n, to: anchor) ?? anchor
            default: break
            }
            return f
        }
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case month = "Month", quarter = "Quarter", year = "Year"
        var id: String { rawValue }
        func bucketStart(_ d: Date) -> Date {
            let cal = Reconciliation.calendar
            let c = cal.dateComponents([.year, .month], from: d)
            switch self {
            case .month: return cal.date(from: DateComponents(year: c.year, month: c.month, day: 1))!
            case .quarter: return cal.date(from: DateComponents(year: c.year, month: ((c.month! - 1) / 3) * 3 + 1, day: 1))!
            case .year: return cal.date(from: DateComponents(year: c.year, month: 1, day: 1))!
            }
        }
        func label(_ start: Date) -> String {
            let cal = Reconciliation.calendar
            let c = cal.dateComponents([.year, .month], from: start)
            switch self {
            case .month: return start.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
            case .quarter: return "Q\(((c.month! - 1) / 3) + 1) \(String(c.year! % 100))"
            case .year: return String(c.year!)
            }
        }
    }

    // MARK: Cost of credit

    struct CategoryCost: Identifiable, Equatable {
        var id: String { category.rawValue }
        var category: StatementCategory
        var amount: Money        // positive; reversals are reported as a positive amount that reduces the net
        var count: Int
    }
    struct CardCost: Identifiable, Equatable {
        var id: String { cardID }
        var cardID: String
        var interest: Money, fees: Money, taxes: Money, reversals: Money
        var net: Money { interest + fees + taxes - reversals }
    }
    struct BucketCost: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
        var label: String
        var interest: Money, fees: Money, taxes: Money, reversals: Money
        var net: Money { interest + fees + taxes - reversals }
    }

    struct CostOfCredit: Equatable {
        // Billed charges
        var charges: Calculators.AuditSummary
        // Kept separate on purpose: these four are different things.
        var confirmedPayments: Money        // payment credits that appear on statements
        var outstanding: Money              // latest printed statement closing per card in scope
        var futureEMIPrincipal: Money       // not yet billed; from card records
        var purchases: Money                // spend; excludes EMI conversions and instalments
        var byCard: [CardCost]
        var byCategory: [CategoryCost]
        var byBucket: [BucketCost]
        var duplicatesExcluded: Int
        var statementCount: Int
        var needsReviewCount: Int
        var missingStatementCount: Int
        var estimatedLineCount: Int
    }

    /// Aggregates billed charges over statements whose statement date falls in `period`.
    /// Charges are attributed to the statement that billed them, not to the transaction date.
    static func costOfCredit(statements: [Statement], cards: [CardAccount], period: PeriodFilter,
                             cardID: String? = nil, grouping: Grouping = .month) -> CostOfCredit {
        let scoped = statements.filter { cardID == nil || $0.cardID == cardID }
        let dedupe = deduplicate(scoped)
        let inPeriod = dedupe.kept.filter { period.contains($0.statementDate) }

        func sum(_ pred: (StatementLine) -> Bool) -> Money { inPeriod.filter { pred($0.line) }.map(\.line.amount).total() }
        let charges = Calculators.AuditSummary(
            interest: sum { $0.category.chargeGroup == .interest }, fees: sum { $0.category.chargeGroup == .fees },
            taxes: sum { $0.category.chargeGroup == .taxes }, reversals: sum { $0.category.chargeGroup == .reversals })

        // Ties are ordered by id: rows with equal amounts must not swap between renders.
        let byCard: [CardCost] = Dictionary(grouping: inPeriod.filter { $0.line.category.isCharge }, by: \.line.cardID).map { id, items -> CardCost in
            func s(_ g: ChargeGroup) -> Money { items.filter { $0.line.category.chargeGroup == g }.map(\.line.amount).total() }
            return CardCost(cardID: id, interest: s(.interest), fees: s(.fees), taxes: s(.taxes), reversals: s(.reversals))
        }.sorted { (a: CardCost, b: CardCost) -> Bool in a.net == b.net ? a.cardID < b.cardID : a.net > b.net }

        let byCategory: [CategoryCost] = Dictionary(grouping: inPeriod.filter { $0.line.category.isCharge }, by: \.line.category).map { c, items -> CategoryCost in
            CategoryCost(category: c, amount: items.map(\.line.amount).total(), count: items.count)
        }.sorted { (a: CategoryCost, b: CategoryCost) -> Bool in a.amount == b.amount ? a.category.rawValue < b.category.rawValue : a.amount > b.amount }

        let buckets = Dictionary(grouping: inPeriod.filter { $0.line.category.isCharge }, by: { grouping.bucketStart($0.statementDate) })
            .map { start, items -> BucketCost in
                func s(_ g: ChargeGroup) -> Money { items.filter { $0.line.category.chargeGroup == g }.map(\.line.amount).total() }
                return BucketCost(start: start, label: grouping.label(start), interest: s(.interest), fees: s(.fees), taxes: s(.taxes), reversals: s(.reversals))
            }.sorted { $0.start < $1.start }

        let inScope = scoped.filter { period.contains($0.periodEnd) }
        let results = reconcile(inScope.isEmpty ? [] : scoped).filter { r in inScope.contains { $0.id == r.statementID } }
        let latestClosings = Dictionary(grouping: scoped, by: \.cardID).values.compactMap { $0.max { $0.periodEnd < $1.periodEnd }?.printedClosingBalance }
        let future = cards.filter { cardID == nil || $0.id == cardID }.map(\.futureEMIPrincipal).total()

        return CostOfCredit(
            charges: charges,
            confirmedPayments: sum { $0.category == .payment },
            outstanding: latestClosings.total(),
            futureEMIPrincipal: future,
            purchases: sum { $0.category == .purchase },
            byCard: byCard, byCategory: byCategory, byBucket: buckets,
            duplicatesExcluded: dedupe.duplicates.count,
            statementCount: inScope.count,
            needsReviewCount: results.filter { $0.status.needsReview }.count,
            missingStatementCount: results.map(\.missingMonthsBefore).reduce(0, +),
            estimatedLineCount: results.map(\.estimatedLineCount).reduce(0, +))
    }
}
