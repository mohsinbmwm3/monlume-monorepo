import Foundation

/// One coherent, fictional fixture. As-of 30 Dec 2026. Every figure on screen derives from this.
enum DemoSeed {
    static func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = 12
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return cal.date(from: c)!
    }

    static func make() -> FinanceData {
        let R = Money.rupees
        let cards = [
            CardAccount(id: "card-aurora", name: "Aurora Card", limit: R(450_000), remainingBilled: R(110_000), postedUnbilled: R(14_000), futureEMIPrincipal: R(45_000), pending: R(2_400), dueDate: date(2027, 1, 8), provenance: .demo),
            CardAccount(id: "card-atlas", name: "Atlas Card", limit: R(500_000), remainingBilled: R(42_000), postedUnbilled: R(9_000), futureEMIPrincipal: R(20_000), pending: .zero, dueDate: date(2027, 1, 14), provenance: .demo),
            CardAccount(id: "card-horizon", name: "Horizon Card", limit: R(360_000), remainingBilled: R(38_000), postedUnbilled: R(10_000), futureEMIPrincipal: R(281_000), pending: R(1_100), dueDate: date(2027, 1, 20), provenance: .demo),
            CardAccount(id: "card-orbit", name: "Orbit Card", limit: R(250_000), remainingBilled: R(44_900), postedUnbilled: R(10_100), futureEMIPrincipal: R(48_000), pending: .zero, dueDate: date(2027, 1, 24), provenance: .demo),
        ]

        let sources = [
            SourceDocument(id: "src-aurora-1226", title: "Aurora Card statement, Dec 2026", statementDate: date(2026, 12, 18), note: "Demo statement. Fictional issuer."),
            SourceDocument(id: "src-atlas-1226", title: "Atlas Card statement, Dec 2026", statementDate: date(2026, 12, 20), note: "Demo statement. Fictional issuer."),
            SourceDocument(id: "src-horizon-1226", title: "Horizon Card statement, Dec 2026", statementDate: date(2026, 12, 22), note: "Demo statement. Fictional issuer."),
            SourceDocument(id: "src-orbit-1226", title: "Orbit Card statement, Dec 2026", statementDate: date(2026, 12, 25), note: "Demo statement. Fictional issuer."),
        ]

        let older: [(String, String, Int, Int, Int)] = [   // card name, id stem, month, day, ...
            ("Aurora", "aurora", 10, 18, 0), ("Aurora", "aurora", 11, 18, 0), ("Atlas", "atlas", 10, 20, 0),
            ("Horizon", "horizon", 10, 22, 0), ("Horizon", "horizon", 11, 22, 0), ("Orbit", "orbit", 10, 25, 0), ("Orbit", "orbit", 11, 25, 0)]
        let olderSources = older.map { n, stem, m, d, _ in
            SourceDocument(id: "src-\(stem)-\(String(format: "%02d", m))26", title: "\(n) Card statement, \(m == 10 ? "Oct" : "Nov") 2026",
                           statementDate: date(2026, m, d), note: "Demo statement. Fictional issuer.")
        }
        func e(_ id: String, _ card: String, _ d: Date, _ title: String, _ amt: Int64, _ kind: EntryKind, _ cat: String, _ src: String) -> LedgerEntry {
            LedgerEntry(id: id, cardID: card, date: d, title: title, amount: R(amt), kind: kind, category: cat, sourceID: src, provenance: .demo)
        }
        let entries: [LedgerEntry] = [
            // Interest: 6200 + 5440 + 3900 + 2300 = 17,840
            e("tx-i1", "card-horizon", date(2026, 12, 22), "Finance charge, revolving + EMI", 6_200, .interest, "Finance", "src-horizon-1226"),
            e("tx-i2", "card-aurora", date(2026, 12, 18), "Finance charge", 5_440, .interest, "Finance", "src-aurora-1226"),
            e("tx-i3", "card-orbit", date(2026, 12, 25), "Finance charge", 3_900, .interest, "Finance", "src-orbit-1226"),
            e("tx-i4", "card-atlas", date(2026, 12, 20), "Finance charge", 2_300, .interest, "Finance", "src-atlas-1226"),
            // Fees: 3800 + 3000 = 6,800
            e("tx-f1", "card-horizon", date(2026, 12, 3), "EMI processing fee", 3_800, .fee, "Fees", "src-horizon-1226"),
            e("tx-f2", "card-aurora", date(2026, 11, 28), "EMI processing fee", 3_000, .fee, "Fees", "src-aurora-1226"),
            // Taxes: 2760 + 2200 = 4,960
            e("tx-t1", "card-horizon", date(2026, 12, 22), "GST on charges", 2_760, .tax, "Tax", "src-horizon-1226"),
            e("tx-t2", "card-aurora", date(2026, 12, 18), "GST on charges", 2_200, .tax, "Tax", "src-aurora-1226"),
            // Reversal: 1,140, linked to tx-f1 (partial fee refund)
            e("tx-r1", "card-horizon", date(2026, 12, 15), "Fee reversal, linked to EMI processing fee", 1_140, .reversal, "Fees", "src-horizon-1226"),
            // Non-charge activity (not part of the audit)
            e("tx-p1", "card-aurora", date(2026, 12, 12), "Electronics store", 45_000, .emiConversion, "Shopping", "src-aurora-1226"),
            e("tx-p2", "card-atlas", date(2026, 12, 9), "Grocery delivery", 9_000, .purchase, "Groceries", "src-atlas-1226"),
            e("tx-p3", "card-orbit", date(2026, 12, 11), "Airline", 10_100, .purchase, "Travel", "src-orbit-1226"),
            e("tx-p4", "card-aurora", date(2026, 12, 14), "Bill payment from bank", 30_000, .payment, "Transfer", "src-aurora-1226"),
            e("tx-p5", "card-horizon", date(2026, 12, 19), "Marketplace refund", 4_200, .refund, "Shopping", "src-horizon-1226"),
        ]

        let plans = [
            EMIPlan(id: "emi-aurora", cardID: "card-aurora", name: "Laptop EMI", remainingPrincipal: R(45_000), annualRatePercent: 15, monthsRemaining: 9, closureQuote: nil, provenance: .estimated),
            EMIPlan(id: "emi-atlas", cardID: "card-atlas", name: "Appliance EMI", remainingPrincipal: R(20_000), annualRatePercent: 0, monthsRemaining: 5, closureQuote: nil, provenance: .estimated),
            EMIPlan(id: "emi-horizon", cardID: "card-horizon", name: "Vehicle EMI", remainingPrincipal: R(281_000), annualRatePercent: 24, monthsRemaining: 12, closureQuote: nil, provenance: .estimated),
            EMIPlan(id: "emi-orbit", cardID: "card-orbit", name: "Phone EMI", remainingPrincipal: R(48_000), annualRatePercent: 18, monthsRemaining: 10, closureQuote: nil, provenance: .estimated),
        ]

        let v = date(2026, 12, 30)
        let holdings = [
            Holding(id: "h-index", name: "Demo Index Fund", assetClass: "Equity", cost: R(880_000), value: R(1_100_000), valuationDate: v, provenance: .demo),
            Holding(id: "h-flexi", name: "Demo Flexi Cap Fund", assetClass: "Equity", cost: R(600_000), value: R(700_000), valuationDate: v, provenance: .demo),
            Holding(id: "h-gold", name: "Demo Gold ETF", assetClass: "Gold", cost: R(220_000), value: R(275_000), valuationDate: v, provenance: .demo),
            Holding(id: "h-debt", name: "Demo Short-term Debt Fund", assetClass: "Debt", cost: R(400_000), value: R(400_000), valuationDate: v, provenance: .demo),
        ]

        let goals = [
            Goal(id: "g-emergency", title: "Emergency fund", target: R(300_000), allocated: R(150_000), targetDate: date(2027, 6, 30)),
            Goal(id: "g-debtfree", title: "Card debt-free", target: R(672_000), allocated: R(0), targetDate: date(2027, 3, 31)),
        ]

        return FinanceData(
            asOf: v, cash: R(285_000), cards: cards, entries: entries, sources: olderSources + sources, emiPlans: plans,
            holdings: holdings, goals: goals,
            plan: PlanAssumptions(monthlyNetSalary: R(212_000), monthlyNonCardExpenses: R(100_000), cashReserve: R(150_000),
                                  oneTimeBonus: R(300_000), includeBonus: true, months: 3),
            snapshots: snapshots(), statements: statements())
    }

    /// Fictional month-end history, Jul to Nov 2026. The Dec 30 point is never stored: it is computed live from
    /// current balances, so it always ties to the seed (net worth ₹20,88,000, portfolio ₹24,75,000, cost ₹21,00,000).
    static func snapshots() -> [NetWorthSnapshot] {
        let R = Money.rupees
        // month-end, cash, portfolio value, portfolio cost, card exposure (all ₹, illustrative)
        let rows: [(Int, Int, Int64, Int64, Int64, Int64)] = [
            (2026, 6, 320_000, 2_180_000, 2_000_000, 540_000),
            (2026, 7, 312_000, 2_215_000, 2_020_000, 585_000),
            (2026, 8, 305_000, 2_290_000, 2_040_000, 610_000),
            (2026, 9, 298_000, 2_330_000, 2_060_000, 640_000),
            (2026, 10, 292_000, 2_400_000, 2_080_000, 655_000),
            (2026, 11, 288_000, 2_440_000, 2_090_000, 664_000),
        ]
        let lastDay: [Int: Int] = [6: 30, 7: 31, 8: 31, 9: 30, 10: 31, 11: 30]
        return rows.map { y, m, cash, port, cost, exp in
            NetWorthSnapshot(id: "snap-\(y)-\(m)", date: date(y, m, lastDay[m]!), cash: R(cash), portfolio: R(port),
                             portfolioCost: R(cost), cardExposure: R(exp), provenance: .demo)
        }
    }
}
