import Foundation

/// Sets the server's statement check beside this device's own. Both run the same rules on what should be the same statements, so any
/// difference means the copies differ, and it is shown rather than settled by picking one.
enum CloudReconciliation {
    enum Outcome: Equatable {
        case agrees
        case differs([Field])
        case onlyOnDevice
        case onlyInCloud
    }
    enum Field: String, Equatable, CaseIterable {
        case status, printedClosing, computedClosing, closingDifference, openingDifference, gap, totals, estimates
        var label: String {
            switch self {
            case .status: "result"
            case .printedClosing: "printed closing"
            case .computedClosing: "computed closing"
            case .closingDifference: "difference"
            case .openingDifference: "opening balance"
            case .gap: "missing months"
            case .totals: "category totals"
            case .estimates: "estimated lines"
            }
        }
    }
    struct Row: Identifiable, Equatable {
        var id: String { statementID }
        var statementID: String
        var cardID: String
        var outcome: Outcome
    }

    static func compare(local: [Reconciliation.Result], server: [ReconciliationDTO.Result]) -> [Row] {
        let theirs = Dictionary(server.map { ($0.statementId, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = Set(local.map(\.statementID))
        var rows = local.map { l -> Row in
            guard let s = theirs[l.statementID] else { return Row(statementID: l.statementID, cardID: l.cardID, outcome: .onlyOnDevice) }
            let d = differences(l, s)
            return Row(statementID: l.statementID, cardID: l.cardID, outcome: d.isEmpty ? .agrees : .differs(d))
        }
        rows += server.filter { !mine.contains($0.statementId) }.map { Row(statementID: $0.statementId, cardID: $0.cardId, outcome: .onlyInCloud) }
        return rows
    }

    private static func differences(_ l: Reconciliation.Result, _ s: ReconciliationDTO.Result) -> [Field] {
        var out: [Field] = []
        if l.status.rawValue != s.status { out.append(.status) }
        if l.printedClosing != s.printedClosingMinor.money { out.append(.printedClosing) }
        if l.totals.computedClosing != s.computedClosingMinor.money { out.append(.computedClosing) }
        if l.closingDifference != s.differenceMinor.money { out.append(.closingDifference) }
        if l.openingDifference != s.openingDifferenceMinor?.money { out.append(.openingDifference) }
        if l.missingMonthsBefore != s.missingMonthsBefore || l.gapDifference != s.gapDifferenceMinor?.money { out.append(.gap) }
        let t = l.totals, u = s.totals
        let mine = [t.purchases, t.payments, t.refunds, t.interest, t.fees, t.taxes, t.reversals, t.emiConversions, t.emiInstalments, t.adjustmentsDebit, t.adjustmentsCredit]
        let theirs = [u.purchasesMinor, u.paymentsMinor, u.refundsMinor, u.interestMinor, u.feesMinor, u.taxesMinor, u.reversalsMinor, u.emiConversionsMinor,
                      u.emiInstalmentsMinor, u.adjustmentsDebitMinor, u.adjustmentsCreditMinor].map(\.money)
        if mine != theirs { out.append(.totals) }
        if l.estimatedLineCount != s.estimatedLineCount { out.append(.estimates) }
        return out
    }
}
