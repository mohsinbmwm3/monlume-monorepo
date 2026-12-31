import Foundation

/// An account's history, calculated from its stored balances and transactions.
enum BankHistory {
    /// The stretch between two statement balances, and whether the transactions in it explain the change.
    struct Check: Identifiable, Equatable {
        var id: String { to.id }
        var from: AccountBalance
        var to: AccountBalance
        var moneyIn: Money
        var moneyOut: Money
        /// Closing balance minus what the earlier balance and the transactions add up to. Zero when they agree.
        var unexplained: Money
        var isReconciled: Bool { unexplained == .zero }
    }

    /// Balances printed on statements or reported by a provider. Ones calculated here, or read from a message in the middle of a day, can't be used to check anything.
    static func statementBalances(_ account: String, _ d: FinanceData) -> [AccountBalance] {
        d.balances.filter { $0.accountID == account && $0.adjustment == nil && $0.provenance != .estimated && $0.provenance != .manual && !$0.sourceID.hasPrefix(MessagePlanner.prefix) }
            .sorted { ($0.asOf, $0.id) < ($1.asOf, $1.id) }
    }

    /// Oldest first. A difference means a statement in between is missing or some rows weren't read.
    static func checks(_ account: String, _ d: FinanceData) -> [Check] {
        let points = statementBalances(account, d), rows = d.bankTransactions.filter { $0.accountID == account }
        let day = { (x: Date) in Reconciliation.calendar.startOfDay(for: x) }
        return zip(points, points.dropFirst()).map { a, b in
            let within = rows.filter { t in
                let on = day(t.date)
                if on > day(b.asOf) || on < day(a.asOf) { return false }
                // A statement's balance is as of its last row, so rows from later that day arrive with the next one.
                if on == day(a.asOf) { return t.sourceID == b.sourceID && a.sourceID != b.sourceID }
                return true
            }
            let i = within.filter { $0.direction == .credit }.map(\.amount).total(), o = within.filter { $0.direction == .debit }.map(\.amount).total()
            return Check(from: a, to: b, moneyIn: i, moneyOut: o, unexplained: b.amount - (a.amount + i - o))
        }
    }

    struct Month: Identifiable, Equatable {
        var id: Int
        var start: Date
        var moneyIn: Money
        var moneyOut: Money
        var transactions: [BankTransaction]
    }

    /// Newest month first, newest transaction first within it. Transfers between the user's own accounts are not recognised, so money in isn't income.
    static func months(_ account: String, _ d: FinanceData, matching search: String = "") -> [Month] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let rows = d.bankTransactions.enumerated().filter { $0.element.accountID == account && (q.isEmpty || $0.element.title.localizedCaseInsensitiveContains(q) || $0.element.category.localizedCaseInsensitiveContains(q)) }
        return Dictionary(grouping: rows) { CardHistory.index($0.element.date) }.map { m, items in
            // Rows of one day keep the statement's order.
            let sorted = items.sorted { ($0.element.date, $0.offset) > ($1.element.date, $1.offset) }.map(\.element)
            func sum(_ x: LineDirection) -> Money { sorted.filter { $0.direction == x }.map(\.amount).total() }
            return Month(id: m, start: Reconciliation.calendar.date(from: DateComponents(year: (m - 1) / 12, month: (m - 1) % 12 + 1, day: 1))!, moneyIn: sum(.credit), moneyOut: sum(.debit), transactions: sorted)
        }.sorted { $0.id > $1.id }
    }
}
