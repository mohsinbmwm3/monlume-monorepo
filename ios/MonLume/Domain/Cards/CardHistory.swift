import Foundation

/// Month-by-month history of cards, calculated from stored statements each time and never saved. A missing month is shown as missing:
/// no balance is carried forward or interpolated.
enum CardHistory {
    struct Month: Identifiable, Equatable {
        var id: String
        /// Statement date, or for a missing one the same day of the month it should have had.
        var date: Date
        var statement: Statement?
        var result: Reconciliation.Result?
        var isMissing: Bool { statement == nil }
        var totals: Reconciliation.StatementTotals? { result?.totals }
        /// Closing balance over the limit printed on the same statement. nil when no limit was printed: today's limit may not be the one that applied then.
        var utilisation: Double? {
            guard let s = statement, let l = s.creditLimit, l.paise > 0 else { return nil }
            return Double(max(s.printedClosingBalance.paise, 0)) / Double(l.paise)
        }
    }

    /// The last `count` months up to the newest statement, oldest first. Months before the first statement aren't listed: nothing says the card existed.
    static func months(card id: String, statements: [Statement], count: Int = 6) -> [Month] {
        let own = statements.filter { $0.cardID == id }.sorted { ($0.periodEnd, $0.id) < ($1.periodEnd, $1.id) }
        guard let newest = own.last else { return [] }
        let results = Dictionary(uniqueKeysWithValues: Reconciliation.reconcile(own).map { ($0.statementID, $0) })
        var out: [Month] = []
        for s in own {
            let missing = results[s.id]?.missingMonthsBefore ?? 0
            for back in stride(from: missing, to: 0, by: -1) {
                let d = Reconciliation.calendar.date(byAdding: .month, value: -back, to: s.periodEnd) ?? s.periodEnd
                out.append(Month(id: "missing-\(s.id)-\(back)", date: d))
            }
            out.append(Month(id: s.id, date: s.periodEnd, statement: s, result: results[s.id]))
        }
        let first = newest.monthIndex - count + 1
        return out.filter { index($0.date) >= first }
    }

    static func index(_ d: Date) -> Int {
        let c = Reconciliation.calendar.dateComponents([.year, .month], from: d)
        return c.year! * 12 + c.month!
    }

    /// A newer statement should exist by now: a month and five days have passed.
    static func isNewerExpected(after s: Statement, now: Date) -> Bool {
        guard let d = Reconciliation.calendar.date(byAdding: DateComponents(month: 1, day: 5), to: s.periodEnd) else { return false }
        return now > d
    }

    // MARK: All cards together

    struct Point: Identifiable, Equatable {
        var id: Int { monthIndex }
        var monthIndex: Int
        var month: Date
        /// Sum of the closing balances on that month's statements.
        var owed: Money
        var netCharges: Money
        var spending: Money
        var payments: Money
        /// Cards with statements before or after this month, but none in it. The sum leaves them out.
        var missingCards: [String]
        var isPartial: Bool { !missingCards.isEmpty }
    }

    /// One point per calendar month. A card counts as missing in any month of the window without a statement, so a card imported later can't look like new debt.
    static func trend(statements: [Statement], cardID: String? = nil, count: Int = 6) -> [Point] {
        let all = statements.filter { cardID == nil || $0.cardID == cardID }
        guard let last = all.map(\.monthIndex).max(), let first = all.map(\.monthIndex).min() else { return [] }
        let cards = Set(all.map(\.cardID)).sorted()
        // An entry on two overlapping statements is spent once.
        let kept = Dictionary(grouping: Reconciliation.deduplicate(all).kept) { index($0.statementDate) }
        return (max(first, last - count + 1)...last).map { m in
            let here = all.filter { $0.monthIndex == m }, lines = (kept[m] ?? []).map(\.line)
            func sum(_ p: (StatementLine) -> Bool) -> Money { lines.filter(p).map(\.amount).total() }
            let owed = cards.compactMap { c in here.filter { $0.cardID == c }.max { $0.periodEnd < $1.periodEnd }?.printedClosingBalance }.total()
            let reversed = sum { $0.category.chargeGroup == .reversals }
            return Point(monthIndex: m, month: Reconciliation.calendar.date(from: DateComponents(year: (m - 1) / 12, month: (m - 1) % 12 + 1, day: 1))!, owed: owed,
                         netCharges: sum { [.interest, .fees, .taxes].contains($0.category.chargeGroup) } - reversed,
                         spending: sum { $0.category == .purchase } - sum { $0.category == .refund }, payments: sum { $0.category == .payment },
                         missingCards: cards.filter { c in !here.contains { $0.cardID == c } })
        }
    }

    /// Change between the first and last complete months. nil without two of them: comparing different sets of cards would mislead.
    static func change(_ points: [Point]) -> (from: Point, to: Point, difference: Money)? {
        let whole = points.filter { !$0.isPartial }
        guard let a = whole.first, let b = whole.last, a.monthIndex != b.monthIndex else { return nil }
        return (a, b, b.owed - a.owed)
    }

    // MARK: Three different balances

    /// What is known about one card's balance, kept apart because they answer different questions.
    struct Balances: Equatable {
        /// Printed on the newest statement. True on that date and not after.
        var statement: (amount: Money, asOf: Date)?
        /// Billed plus unbilled as recorded here now. Never live.
        var estimated: Money
        /// Reported by a connected provider. nil unless one supplied it.
        var provider: (amount: Money, asOf: Date?)?
        static func == (a: Self, b: Self) -> Bool {
            a.estimated == b.estimated && a.statement?.amount == b.statement?.amount && a.statement?.asOf == b.statement?.asOf && a.provider?.amount == b.provider?.amount && a.provider?.asOf == b.provider?.asOf
        }
    }
    static func balances(_ c: CardAccount, statements: [Statement], origin: BalanceOrigin) -> Balances {
        let newest = statements.filter { $0.cardID == c.id }.max { ($0.periodEnd, $0.id) < ($1.periodEnd, $1.id) }
        return Balances(statement: newest.map { ($0.printedClosingBalance, $0.periodEnd) }, estimated: c.remainingBilled + c.postedUnbilled,
                        provider: origin.kind == .provider ? (origin.amount, origin.asOf) : nil)
    }

    // MARK: EMIs seen on statements

    /// An EMI recognised from instalment lines such as "PHONE EMI 3/12". The principal left isn't printed, so it isn't guessed.
    struct Instalments: Identifiable, Equatable {
        var id: String
        var title: String
        var billed: Int                 // number printed on the newest line
        var total: Int
        var amount: Money               // principal part on the newest line
        var lastBilled: Date
        var remaining: Int { total - billed }
    }
    static func instalments(card id: String, statements: [Statement]) -> [Instalments] {
        var newest: [String: Instalments] = [:]
        for l in statements.filter({ $0.cardID == id }).flatMap(\.lines).sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) }) where l.category == .emiInstalment {
            guard let n = LineClassifier.instalment(l.title, l.category) else { continue }
            let title = LineClassifier.withoutInstalment(l.title), key = "\(title.lowercased())|\(n.total)"
            if let have = newest[key], have.billed > n.number { continue }
            newest[key] = Instalments(id: key, title: title, billed: n.number, total: n.total, amount: l.amount, lastBilled: l.date)
        }
        return newest.values.sorted { ($0.title, $0.total) < ($1.title, $1.total) }
    }
}
